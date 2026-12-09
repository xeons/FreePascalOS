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
}

{
  The player's video presenter: a thread that takes decoded frames
  (Media.VideoDecodeAhead), decides against the playback clock when
  each is shown or whether it is dropped (Media.FrameScheduling), and
  converts the ones shown, scaled to the video area, into a picture the
  window paints (Media.VideoScaling).

  Two pictures take turns: the presenter converts into the back one
  while the window paints the front one, then they change places under
  a lock and the window is told (one message at a time: a window that
  is slow to paint is not flooded). The first frame after a seek is
  shown at once (also while paused), and sets the clock when there is no
  audio to set it; a frame step shows the next frame while paused. When
  the window's size or the zoom changes, the last frame is converted
  again. Large pictures are converted by several threads, each a band
  of rows.
}
unit MediaPlayer.Presenter;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Windowing.Messages,
  Drawing.Surfaces,
  Media.Frames,
  Media.Packets,
  Media.FrameScheduling,
  Media.VideoScaling,
  Media.PacketQueues,
  Media.VideoDecodeAhead,
  MediaPlayer.SharedClock,
  MediaPlayer.VideoGeometry;

const
  { Posted to the view: a new picture is ready. }
  MessagePictureReady = MessageUser + 1;

type
  TVideoPresenter = class;

  TBandWorker = class(TThread)
  private
    FPresenter: TVideoPresenter;
    FIndex: LongInt;
    FStart: PRTLEvent;
    { Set with FStart for each picture, cleared when the band is done. }
    FGo: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(Presenter: TVideoPresenter; Index: LongInt);
    destructor Destroy; override;
  end;

  TVideoPresenter = class(TThread)
  private
    FSource: TVideoDecodeAhead;
    FClock: TSharedClock;
    FView: TMessageReceiver;
    FScheduler: TFrameScheduler;
    FScaler: TVideoScaler;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    { The pictures: Front is painted, Back converted into. }
    FFront, FBack: TSurface;
    FFrontBox: TPictureBox;
    FFrontTime: Int64;
    FPicturePosted: Boolean;
    { What the window asks for. }
    FAreaWidth, FAreaHeight: LongInt;
    FFrameMode: TFrameMode;
    FAspect: TAspectOverride;
    FGeometryChanged: Boolean;
    FPlaying: Boolean;
    FStepsWanted: LongInt;
    FSetsClock: Boolean;
    FAfterFlush: Boolean;
    FEnded: Boolean;
    FCurrent: TDecodedVideo;
    FHasCurrent: Boolean;
    FLast: TVideoFrame;
    FHasLast: Boolean;
    FConversionMicroseconds: Int64;
    FConversions: Int64;
    FVideoWidth, FVideoHeight: LongInt;
    { The band workers. }
    FWorkers: array of TBandWorker;
    FBandsLeft: LongInt;
    FBandsDone: PRTLEvent;
    FBandFrame: TVideoFrame;
    procedure Render(const Frame: TVideoFrame; Time: Int64);
    procedure ConvertBand(Index: LongInt);
    procedure BandFinished;
    function TakeNext: Boolean;
  protected
    procedure Execute; override;
  public
    { Track: the video track (its display size and aspect); SetsClock:
      there is no audio, frames set the clock after a seek. }
    constructor Create(Source: TVideoDecodeAhead; Clock: TSharedClock; View: TMessageReceiver; SetsClock: Boolean;
      Threads: LongInt);
    destructor Destroy; override;
    procedure Stop;
    procedure SetPlaying(Value: Boolean);
    { A seek: the next frame (after the flush) is shown at once. }
    procedure BeginSeek;
    { Shows the next frame while paused. }
    procedure StepFrame;
    procedure SetGeometry(AreaWidth, AreaHeight: LongInt; Mode: TFrameMode; Aspect: TAspectOverride);
    procedure SetVideoSize(Width, Height: LongInt);
    { The picture to paint (nil Pixels: none yet); the window holds the
      lock from LockPicture to UnlockPicture. }
    function LockPicture(out Picture: TSurface; out Box: TPictureBox): Boolean;
    procedure UnlockPicture;
    function PictureTime: Int64;
    property Scheduler: TFrameScheduler read FScheduler;
    property Ended: Boolean read FEnded;
    property ConversionMicroseconds: Int64 read FConversionMicroseconds;
    property Conversions: Int64 read FConversions;
  end;

implementation

uses
  Math;

const
  { Pictures larger than this are converted in bands on several threads. }
  BandThreshold = 640 * 360;

constructor TBandWorker.Create(Presenter: TVideoPresenter; Index: LongInt);
begin
  FPresenter := Presenter;
  FIndex := Index;
  FStart := RTLEventCreate;
  inherited Create(False);
end;

destructor TBandWorker.Destroy;
begin
  Terminate;
  RTLEventSetEvent(FStart);
  WaitFor;
  RTLEventDestroy(FStart);
  inherited Destroy;
end;

procedure TBandWorker.Execute;
begin
  while not Terminated do
  begin
    RTLEventWaitFor(FStart, 100);
    if Terminated then
      Break;
    if FGo then
    begin
      FGo := False;
      FPresenter.ConvertBand(FIndex + 1);
      FPresenter.BandFinished;
    end;
  end;
end;

constructor TVideoPresenter.Create(Source: TVideoDecodeAhead; Clock: TSharedClock; View: TMessageReceiver;
  SetsClock: Boolean; Threads: LongInt);
var
  Index: LongInt;
begin
  FSource := Source;
  FClock := Clock;
  FView := View;
  FSetsClock := SetsClock;
  FScheduler := TFrameScheduler.Create;
  FScaler := TVideoScaler.Create;
  FFrameMode := FrameFit;
  FAfterFlush := True;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FBandsDone := RTLEventCreate;
  inherited Create(True);
  SetLength(FWorkers, Max(0, Min(Threads, 8) - 1));
  for Index := 0 to High(FWorkers) do
    FWorkers[Index] := TBandWorker.Create(Self, Index);
  Start;
end;

destructor TVideoPresenter.Destroy;
var
  Index: LongInt;
begin
  Stop;
  WaitFor;
  for Index := 0 to High(FWorkers) do
    FWorkers[Index].Free;
  FreeSurface(FFront);
  FreeSurface(FBack);
  FScheduler.Free;
  FScaler.Free;
  RTLEventDestroy(FWake);
  RTLEventDestroy(FBandsDone);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TVideoPresenter.Stop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

procedure TVideoPresenter.SetPlaying(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FPlaying := Value;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TVideoPresenter.BeginSeek;
begin
  EnterCriticalSection(FLock);
  FAfterFlush := True;
  FHasCurrent := False;
  FEnded := False;
  FStepsWanted := 0;
  LeaveCriticalSection(FLock);
  FScheduler.Restart;
  RTLEventSetEvent(FWake);
end;

procedure TVideoPresenter.StepFrame;
begin
  EnterCriticalSection(FLock);
  Inc(FStepsWanted);
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TVideoPresenter.SetGeometry(AreaWidth, AreaHeight: LongInt; Mode: TFrameMode; Aspect: TAspectOverride);
begin
  EnterCriticalSection(FLock);
  if (AreaWidth <> FAreaWidth) or (AreaHeight <> FAreaHeight) or (Mode <> FFrameMode) or (Aspect <> FAspect) then
  begin
    FAreaWidth := AreaWidth;
    FAreaHeight := AreaHeight;
    FFrameMode := Mode;
    FAspect := Aspect;
    FGeometryChanged := True;
  end;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TVideoPresenter.SetVideoSize(Width, Height: LongInt);
begin
  EnterCriticalSection(FLock);
  FVideoWidth := Width;
  FVideoHeight := Height;
  LeaveCriticalSection(FLock);
end;

function TVideoPresenter.LockPicture(out Picture: TSurface; out Box: TPictureBox): Boolean;
begin
  EnterCriticalSection(FLock);
  Picture := FFront;
  Box := FFrontBox;
  FPicturePosted := False;
  Result := FFront.Pixels <> nil;
end;

procedure TVideoPresenter.UnlockPicture;
begin
  LeaveCriticalSection(FLock);
end;

function TVideoPresenter.PictureTime: Int64;
begin
  EnterCriticalSection(FLock);
  Result := FFrontTime;
  LeaveCriticalSection(FLock);
end;

procedure TVideoPresenter.ConvertBand(Index: LongInt);
var
  Bands, First, Last: LongInt;
begin
  Bands := Length(FWorkers) + 1;
  First := FScaler.VisibleHeight * Index div Bands;
  Last := FScaler.VisibleHeight * (Index + 1) div Bands;
  if Last > First then
    FScaler.ConvertRows(FBandFrame, PByte(SurfaceLine(FBack, First)), FBack.Stride * 4, First, Last - First);
end;

procedure TVideoPresenter.BandFinished;
begin
  if InterLockedDecrement(FBandsLeft) = 0 then
    RTLEventSetEvent(FBandsDone);
end;

procedure TVideoPresenter.Render(const Frame: TVideoFrame; Time: Int64);
var
  AreaWidth, AreaHeight, VideoWidth, VideoHeight: LongInt;
  Mode: TFrameMode;
  Aspect: TAspectOverride;
  Box: TPictureBox;
  VisibleLeft, VisibleTop, VisibleWidth, VisibleHeight, Index: LongInt;
  Swap: TSurface;
  Started: Int64;
  Post: Boolean;
begin
  EnterCriticalSection(FLock);
  AreaWidth := FAreaWidth;
  AreaHeight := FAreaHeight;
  Mode := FFrameMode;
  Aspect := FAspect;
  VideoWidth := FVideoWidth;
  VideoHeight := FVideoHeight;
  FGeometryChanged := False;
  LeaveCriticalSection(FLock);
  FLast := Frame;
  FHasLast := True;
  if (AreaWidth <= 0) or (AreaHeight <= 0) then
    Exit;
  if (VideoWidth <= 0) or (VideoHeight <= 0) then
  begin
    VideoWidth := Frame.Width;
    VideoHeight := Frame.Height;
  end;
  Box := PlacePicture(AreaWidth, AreaHeight, VideoWidth, VideoHeight,
    PictureAspect(VideoWidth, VideoHeight, VideoWidth, VideoHeight, Aspect), Mode);
  if (Box.Width <= 0) or (Box.Height <= 0) then
    Exit;
  { Only the part inside the area is made. }
  VisibleLeft := Max(0, -Box.Left);
  VisibleTop := Max(0, -Box.Top);
  VisibleWidth := Min(Box.Width - VisibleLeft, AreaWidth - Max(0, Box.Left));
  VisibleHeight := Min(Box.Height - VisibleTop, AreaHeight - Max(0, Box.Top));
  if (VisibleWidth <= 0) or (VisibleHeight <= 0) then
    Exit;
  if (FBack.Width <> VisibleWidth) or (FBack.Height <> VisibleHeight) then
  begin
    FreeSurface(FBack);
    if not CreateSurface(FBack, VisibleWidth, VisibleHeight, $FF000000) then
      Exit;
  end;
  Started := TSharedClock.SystemNow;
  FScaler.Prepare(Frame, Box.Width, Box.Height, ScaleBilinear, VisibleLeft, VisibleTop, VisibleWidth, VisibleHeight);
  if (Length(FWorkers) > 0) and (VisibleWidth * VisibleHeight >= BandThreshold) and not FScaler.ConvertsWhole then
  begin
    FBandFrame := Frame;
    FBandsLeft := Length(FWorkers);
    for Index := 0 to High(FWorkers) do
    begin
      FWorkers[Index].FGo := True;
      RTLEventSetEvent(FWorkers[Index].FStart);
    end;
    ConvertBand(0);
    while FBandsLeft > 0 do
      RTLEventWaitFor(FBandsDone, 50);
    FBandFrame := Default(TVideoFrame);
  end
  else
    FScaler.ConvertRows(Frame, PByte(FBack.Pixels), FBack.Stride * 4, 0, VisibleHeight);
  Inc(FConversionMicroseconds, TSharedClock.SystemNow - Started);
  Inc(FConversions);
  EnterCriticalSection(FLock);
  Swap := FFront;
  FFront := FBack;
  FBack := Swap;
  FFrontBox.Left := Box.Left + VisibleLeft;
  FFrontBox.Top := Box.Top + VisibleTop;
  FFrontBox.Width := VisibleWidth;
  FFrontBox.Height := VisibleHeight;
  FFrontTime := Time;
  Post := not FPicturePosted;
  FPicturePosted := True;
  LeaveCriticalSection(FLock);
  if Post then
    PostMessage(FView, MessagePictureReady);
end;

function TVideoPresenter.TakeNext: Boolean;
begin
  Result := FHasCurrent;
  if Result then
    Exit;
  FHasCurrent := FSource.Take(FCurrent, 10);
  Result := FHasCurrent;
end;

procedure TVideoPresenter.Execute;
var
  Playing, AfterFlush, Redraw: Boolean;
  Steps: LongInt;
  Wait: Int64;
  Decision: TFrameDecision;
begin
  while not Terminated do
  begin
    EnterCriticalSection(FLock);
    Redraw := FGeometryChanged and FHasLast;
    LeaveCriticalSection(FLock);
    if Redraw then
      Render(FLast, PictureTime);
    if not TakeNext then
      Continue;
    case FCurrent.Kind of
      QueuedFlush:
        begin
          FHasCurrent := False;
          EnterCriticalSection(FLock);
          FAfterFlush := True;
          LeaveCriticalSection(FLock);
          Continue;
        end;
      QueuedEnd:
        begin
          FHasCurrent := False;
          FEnded := True;
          Continue;
        end;
    end;
    EnterCriticalSection(FLock);
    Playing := FPlaying;
    AfterFlush := FAfterFlush;
    Steps := FStepsWanted;
    LeaveCriticalSection(FLock);
    if AfterFlush or (Steps > 0) then
    begin
      EnterCriticalSection(FLock);
      FAfterFlush := False;
      if (Steps > 0) and not AfterFlush then
        Dec(FStepsWanted);
      LeaveCriticalSection(FLock);
      if (FSetsClock or (Steps > 0)) and (FCurrent.Time <> NoTimestamp) then
        FClock.Synchronize(FCurrent.Time);
      Render(FCurrent.Frame, FCurrent.Time);
      FHasCurrent := False;
      Continue;
    end;
    if not Playing then
    begin
      RTLEventWaitFor(FWake, 20);
      Continue;
    end;
    Decision := FScheduler.Decide(FCurrent.Time, FSource.NextFrameTime, FClock.Now, Wait);
    case Decision of
      FrameWait:
        RTLEventWaitFor(FWake, Max(1, Wait div 1000));
      FramePresent:
        begin
          Render(FCurrent.Frame, FCurrent.Time);
          FHasCurrent := False;
        end;
      FrameDrop:
        FHasCurrent := False;
    end;
  end;
end;

end.
