{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A player's pictures: decoded frames (libmedia's TVideoDecodeAhead)
  shown on the media clock, each turned into an image of the video's
  size (Media.VideoScaling) on this thread, not the page's.

  Three images: the one being made, the latest made (swapped in under
  the lock with the frame version bumped) and the page thread's
  (CurrentFrame swaps the latest in), so neither side waits for the
  other's copy. libmedia's frame scheduler decides each frame: wait,
  show or drop (late, with the next one due).

  After a seek the frame shown is the last one at or before the target
  (earlier ones from the key frame on are dropped), shown even while
  paused; so is the first frame after opening. A video nobody sees
  (Visible cleared) makes no images: its frames are kept unconverted,
  the latest only, and CurrentFrame converts it when asked (a canvas
  drawing the video).
}
unit WebMedia.Presenter;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Image.Model,
  Media.Frames,
  Media.Packets,
  Media.FrameScheduling,
  Media.VideoScaling,
  Media.VideoDecodeAhead,
  WebMedia.Clock;

type
  { True when the packets have run out for now without the stream
    being at its end (a MediaSource waiting for appends). }
  TMediaInputWaiting = function: Boolean of object;

  TMediaPresenter = class(TThread)
  private
    FSource: TVideoDecodeAhead;
    FClock: TMediaClock;
    FScheduler: TFrameScheduler;
    FScaler: TVideoScaler;
    FPageScaler: TVideoScaler;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FBack, FReady, FFront: TImage;
    FReadyVersion, FFrontVersion: LongWord;
    FVisible: Boolean;
    FUnconverted: TVideoFrame;
    FHasUnconverted: Boolean;
    FWaitingForFlush: Boolean;
    FSeekTarget: Int64;
    FFirstPending: Boolean;
    FSeekDone: Boolean;
    FIdleSeen: Boolean;
    FEnded: Boolean;
    FStarving: Boolean;
    FHolding: Boolean;
    FHeld: TDecodedVideo;
    FWidth, FHeight: LongInt;
    FLastTime: Int64;
    FPresented, FDropped: Int64;
    FInputWaiting: TMediaInputWaiting;
    function TakeItem(out Item: TDecodedVideo; Milliseconds: LongInt): Boolean;
    procedure Hold(const Item: TDecodedVideo);
    procedure Show(const Item: TDecodedVideo);
    procedure Convert(const Frame: TVideoFrame; Scaler: TVideoScaler; var Target: TImage);
    procedure Step;
  protected
    procedure Execute; override;
  public
    constructor Create(Source: TVideoDecodeAhead; Clock: TMediaClock);
    destructor Destroy; override;
    procedure Stop;
    procedure BeginSeek(Target: Int64);
    procedure SetVisible(Value: Boolean);
    { Bumped by each new image. }
    function FrameVersion: LongWord;
    { Page thread: the latest image (owned here), nil before the first. }
    function CurrentFrame: TImage;
    { The first frame after the last seek (or the start) was shown. }
    function SeekDone: Boolean;
    { A frame is waiting to be shown, or the end came. }
    function HasNextFrame: Boolean;
    function Starving: Boolean;
    function Ended: Boolean;
    { The size of the pictures (0 before the first). }
    procedure PictureSize(out Width, Height: LongInt);
    procedure Counts(out Presented, Dropped: Int64);
    { Lets go of the images it can make again. }
    procedure ReleaseMemory;
    { Lets a seek land on the last frame there is when the input waits
      (set before the thread runs its first seek). }
    property InputWaiting: TMediaInputWaiting read FInputWaiting write FInputWaiting;
  end;

implementation

uses
  Math,
  Media.PacketQueues;

constructor TMediaPresenter.Create(Source: TVideoDecodeAhead; Clock: TMediaClock);
begin
  FSource := Source;
  FClock := Clock;
  FScheduler := TFrameScheduler.Create;
  FScaler := TVideoScaler.Create;
  FPageScaler := TVideoScaler.Create;
  FVisible := True;
  FFirstPending := True;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  inherited Create(False);
end;

destructor TMediaPresenter.Destroy;
begin
  Stop;
  WaitFor;
  FBack.Free;
  FReady.Free;
  FFront.Free;
  FScheduler.Free;
  FScaler.Free;
  FPageScaler.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TMediaPresenter.Stop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

procedure TMediaPresenter.BeginSeek(Target: Int64);
begin
  EnterCriticalSection(FLock);
  FWaitingForFlush := True;
  FSeekTarget := Target;
  FFirstPending := True;
  FSeekDone := False;
  FEnded := False;
  FHolding := False;
  LeaveCriticalSection(FLock);
  FScheduler.Restart;
  RTLEventSetEvent(FWake);
end;

procedure TMediaPresenter.SetVisible(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FVisible := Value;
  LeaveCriticalSection(FLock);
end;

function TMediaPresenter.FrameVersion: LongWord;
begin
  Result := InterlockedCompareExchange(LongInt(FReadyVersion), 0, 0);
end;

function TMediaPresenter.SeekDone: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FSeekDone;
  LeaveCriticalSection(FLock);
end;

function TMediaPresenter.HasNextFrame: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FHolding or FEnded;
  LeaveCriticalSection(FLock);
  if not Result then
    Result := FSource.QueuedCount > 0;
end;

function TMediaPresenter.Starving: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FStarving;
  LeaveCriticalSection(FLock);
end;

function TMediaPresenter.Ended: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FEnded;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPresenter.PictureSize(out Width, Height: LongInt);
begin
  EnterCriticalSection(FLock);
  Width := FWidth;
  Height := FHeight;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPresenter.Counts(out Presented, Dropped: Int64);
begin
  EnterCriticalSection(FLock);
  Presented := FPresented;
  Dropped := FDropped;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPresenter.ReleaseMemory;
begin
  EnterCriticalSection(FLock);
  FreeAndNil(FReady);
  LeaveCriticalSection(FLock);
end;

procedure TMediaPresenter.Convert(const Frame: TVideoFrame; Scaler: TVideoScaler; var Target: TImage);
begin
  if (Frame.Width <= 0) or (Frame.Height <= 0) then
    Exit;
  if (Target <> nil) and ((Target.Width <> Frame.Width) or (Target.Height <> Frame.Height)) then
    FreeAndNil(Target);
  if Target = nil then
    Target := TImage.Create(Frame.Width, Frame.Height);
  Scaler.Convert(Frame, PByte(Target.Pixels), Frame.Width * SizeOf(LongWord), Frame.Width, Frame.Height,
    ScaleBilinear);
end;

function TMediaPresenter.CurrentFrame: TImage;
var
  Pending: TVideoFrame;
  Convert_: Boolean;
begin
  EnterCriticalSection(FLock);
  try
    if (FReady <> nil) and (FReadyVersion <> FFrontVersion) then
    begin
      Result := FFront;
      FFront := FReady;
      FReady := Result;
      FFrontVersion := FReadyVersion;
    end;
    Convert_ := FHasUnconverted;
    Pending := FUnconverted;
    FHasUnconverted := False;
    FUnconverted := Default(TVideoFrame);
  finally
    LeaveCriticalSection(FLock);
  end;
  { Not seen, but asked for: the latest frame made now. }
  if Convert_ then
    Convert(Pending, FPageScaler, FFront);
  Result := FFront;
end;

function TMediaPresenter.TakeItem(out Item: TDecodedVideo; Milliseconds: LongInt): Boolean;
begin
  EnterCriticalSection(FLock);
  if FHolding then
  begin
    Item := FHeld;
    FHolding := False;
    LeaveCriticalSection(FLock);
    Exit(True);
  end;
  LeaveCriticalSection(FLock);
  Result := FSource.Take(Item, Milliseconds);
end;

procedure TMediaPresenter.Hold(const Item: TDecodedVideo);
begin
  EnterCriticalSection(FLock);
  if not FWaitingForFlush then
  begin
    FHeld := Item;
    FHolding := True;
  end;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPresenter.Show(const Item: TDecodedVideo);
var
  Visible, First: Boolean;
  Swap: TImage;
begin
  EnterCriticalSection(FLock);
  Visible := FVisible;
  First := FFirstPending;
  FFirstPending := False;
  FWidth := Item.Frame.Width;
  FHeight := Item.Frame.Height;
  FLastTime := Item.Time;
  Inc(FPresented);
  LeaveCriticalSection(FLock);
  if Visible or First then
  begin
    Convert(Item.Frame, FScaler, FBack);
    EnterCriticalSection(FLock);
    Swap := FReady;
    FReady := FBack;
    FBack := Swap;
    Inc(FReadyVersion);
    FHasUnconverted := False;
    FSeekDone := True;
    LeaveCriticalSection(FLock);
  end
  else
  begin
    EnterCriticalSection(FLock);
    FUnconverted := Item.Frame;
    FHasUnconverted := True;
    FSeekDone := True;
    LeaveCriticalSection(FLock);
  end;
end;

procedure TMediaPresenter.Step;
var
  Item: TDecodedVideo;
  Waiting, First, Playing: Boolean;
  Target, Next, Wait: Int64;
begin
  if not TakeItem(Item, 20) then
  begin
    EnterCriticalSection(FLock);
    FStarving := FClock.Playing and not FEnded and not FWaitingForFlush;
    LeaveCriticalSection(FLock);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FStarving := False;
  Waiting := FWaitingForFlush;
  if Waiting and (Item.Kind = QueuedFlush) then
    FWaitingForFlush := False;
  First := FFirstPending;
  Target := FSeekTarget;
  LeaveCriticalSection(FLock);
  if Waiting or (Item.Kind = QueuedFlush) then
    Exit;
  if Item.Kind = QueuedEnd then
  begin
    EnterCriticalSection(FLock);
    FEnded := True;
    { Nothing to show after a seek past the last frame: done. }
    FSeekDone := True;
    LeaveCriticalSection(FLock);
    Hold(Item);
    RTLEventWaitFor(FWake, 20);
    Exit;
  end;
  if First then
  begin
    { The last frame at or before the target. }
    if (Item.Time <> NoTimestamp) and (Item.Time < Target) then
    begin
      Next := FSource.NextFrameTime;
      if Next = NoTimestamp then
      begin
        { The next frame (or the end) is still being decoded. }
        if FSource.QueuedCount = 0 then
        begin
          { Nothing more until new data comes: this frame is the
            nearest there is (seen idle twice, 5 ms apart). }
          if Assigned(FInputWaiting) and FInputWaiting() and FSource.Idle then
          begin
            if FIdleSeen then
            begin
              FIdleSeen := False;
              Show(Item);
              Exit;
            end;
            FIdleSeen := True;
          end
          else
            FIdleSeen := False;
          Hold(Item);
          RTLEventWaitFor(FWake, 5);
          Exit;
        end;
      end
      else if Next <= Target then
      begin
        EnterCriticalSection(FLock);
        Inc(FDropped);
        LeaveCriticalSection(FLock);
        Exit;
      end;
    end;
    Show(Item);
    Exit;
  end;
  Playing := FClock.Running;
  if not Playing then
  begin
    Hold(Item);
    RTLEventWaitFor(FWake, 20);
    Exit;
  end;
  case FScheduler.Decide(Item.Time, FSource.NextFrameTime, FClock.Now, Wait) of
    FrameWait:
      begin
        Hold(Item);
        RTLEventWaitFor(FWake, Max(1, Min(20, Wait div 1000)));
      end;
    FrameDrop:
      begin
        EnterCriticalSection(FLock);
        Inc(FDropped);
        LeaveCriticalSection(FLock);
      end;
    FramePresent:
      Show(Item);
  end;
end;

procedure TMediaPresenter.Execute;
begin
  while not Terminated do
    Step;
end;

end.
