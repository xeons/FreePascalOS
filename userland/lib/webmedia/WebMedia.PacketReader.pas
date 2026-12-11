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
  A player's reading thread: the packets of its audio and video tracks
  from a packet source into libmedia's packet queues (bounded: it waits
  while a queue is full, unless the other one runs dry), as libmedia's
  demux thread does, with what a web page needs besides:

  - a source with nothing yet (MSE between appends) is asked again
    shortly instead of ending the queues;
  - seeks come from any thread and are done between packets (queues
    emptied, flush markers);
  - KeyFramesOnly (a video nobody sees) drops video packets that are
    not key frames; when it is cleared, dropping goes on to the next key
    frame, so the decoder never gets a frame whose references it lacks;
  - it keeps where reading started (the last seek) and the time of the
    last packet read, for the buffered ranges;
  - a source that keeps failing (EMediaError) ends with Failed set.
}
unit WebMedia.PacketReader;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Packets,
  Media.PacketQueues,
  WebMedia.PacketSources;

type
  TMediaPacketReader = class(TThread)
  private
    FSource: TMediaPacketSource;
    FAudioQueue, FVideoQueue: TMediaPacketQueue;
    FAudioTrack, FVideoTrack: LongInt;
    FAudioTimeBase, FVideoTimeBase: TMediaTrack;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FSeekWanted: Boolean;
    FSeekTarget: Int64;
    FKeyFramesOnly: Boolean;
    FDroppingToKey: Boolean;
    FEnded: Boolean;
    FWaiting: Boolean;
    FFailed: Boolean;
    FFailure: string;
    FReadErrors: LongInt;
    FReadStart, FReadEnd: Int64;
    function TakeSeek(out Target: Int64): Boolean;
    function MustWait: Boolean;
    procedure DoSeek(Target: Int64);
    procedure Route(const Packet: TMediaPacket);
    procedure NoteTime(const Packet: TMediaPacket);
  protected
    procedure Execute; override;
  public
    { Track indices (-1: none; its queue may then be nil). Starts at
      once. }
    constructor Create(Source: TMediaPacketSource; AudioQueue, VideoQueue: TMediaPacketQueue;
      AudioTrack, VideoTrack: LongInt);
    destructor Destroy; override;
    procedure Seek(Microseconds: Int64);
    procedure SetKeyFramesOnly(Value: Boolean);
    procedure Stop;
    { Reading ended (the end markers went into the queues). }
    function Ended: Boolean;
    { The source has nothing yet (MSE). }
    function Waiting: Boolean;
    function Failed(out Message: string): Boolean;
    procedure ReadSpan(out StartTime, EndTime: Int64);
  end;

implementation

uses
  Media.Errors;

const
  StarvingCount = 3;
  { A source failing this often in a row is given up. }
  MaximumReadErrors = 50;

constructor TMediaPacketReader.Create(Source: TMediaPacketSource; AudioQueue, VideoQueue: TMediaPacketQueue;
  AudioTrack, VideoTrack: LongInt);
begin
  FSource := Source;
  FAudioQueue := AudioQueue;
  FVideoQueue := VideoQueue;
  FAudioTrack := AudioTrack;
  FVideoTrack := VideoTrack;
  if FAudioQueue = nil then
    FAudioTrack := -1;
  if FVideoQueue = nil then
    FVideoTrack := -1;
  if FAudioTrack >= 0 then
    FAudioTimeBase := Source.Track(FAudioTrack);
  if FVideoTrack >= 0 then
    FVideoTimeBase := Source.Track(FVideoTrack);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  inherited Create(False);
end;

destructor TMediaPacketReader.Destroy;
begin
  Stop;
  WaitFor;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TMediaPacketReader.Stop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

procedure TMediaPacketReader.Seek(Microseconds: Int64);
begin
  EnterCriticalSection(FLock);
  FSeekWanted := True;
  if Microseconds < 0 then
    Microseconds := 0;
  FSeekTarget := Microseconds;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TMediaPacketReader.SetKeyFramesOnly(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  if FKeyFramesOnly and not Value then
    FDroppingToKey := True;
  FKeyFramesOnly := Value;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketReader.Ended: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FEnded;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketReader.Waiting: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FWaiting;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketReader.Failed(out Message: string): Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FFailed;
  Message := FFailure;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPacketReader.ReadSpan(out StartTime, EndTime: Int64);
begin
  EnterCriticalSection(FLock);
  StartTime := FReadStart;
  EndTime := FReadEnd;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketReader.TakeSeek(out Target: Int64): Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FSeekWanted;
  Target := FSeekTarget;
  FSeekWanted := False;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketReader.MustWait: Boolean;
var
  AudioFull, VideoFull, AudioStarving, VideoStarving: Boolean;
begin
  AudioFull := (FAudioTrack >= 0) and FAudioQueue.Full;
  VideoFull := (FVideoTrack >= 0) and FVideoQueue.Full;
  AudioStarving := (FAudioTrack >= 0) and (FAudioQueue.Count < StarvingCount);
  VideoStarving := (FVideoTrack >= 0) and (FVideoQueue.Count < StarvingCount);
  Result := (AudioFull and not VideoStarving) or (VideoFull and not AudioStarving);
end;

procedure TMediaPacketReader.DoSeek(Target: Int64);
begin
  try
    FSource.SeekTo(Target);
  except
    on EMediaError do ;
    on EInOutError do ;
  end;
  if FAudioQueue <> nil then
  begin
    FAudioQueue.Clear;
    FAudioQueue.PutMarker(QueuedFlush);
  end;
  if FVideoQueue <> nil then
  begin
    FVideoQueue.Clear;
    FVideoQueue.PutMarker(QueuedFlush);
  end;
  EnterCriticalSection(FLock);
  FEnded := False;
  FReadStart := Target;
  FReadEnd := Target;
  FDroppingToKey := False;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPacketReader.NoteTime(const Packet: TMediaPacket);
var
  Track: TMediaTrack;
  EndTime: Int64;
begin
  if Packet.PresentationTime = NoTimestamp then
    Exit;
  if Packet.TrackIndex = FAudioTrack then
    Track := FAudioTimeBase
  else
    Track := FVideoTimeBase;
  if Track = nil then
    Exit;
  EndTime := Track.ToMicroseconds(Packet.PresentationTime);
  if Packet.Duration > 0 then
    Inc(EndTime, Track.ToMicroseconds(Packet.Duration));
  EnterCriticalSection(FLock);
  if EndTime > FReadEnd then
    FReadEnd := EndTime;
  LeaveCriticalSection(FLock);
end;

procedure TMediaPacketReader.Route(const Packet: TMediaPacket);
var
  Drop: Boolean;
begin
  if (Packet.TrackIndex = FAudioTrack) and (FAudioTrack >= 0) then
  begin
    NoteTime(Packet);
    FAudioQueue.Put(Packet, False);
  end
  else if (Packet.TrackIndex = FVideoTrack) and (FVideoTrack >= 0) then
  begin
    NoteTime(Packet);
    EnterCriticalSection(FLock);
    if Packet.KeyFrame then
      FDroppingToKey := False;
    Drop := (FKeyFramesOnly or FDroppingToKey) and not Packet.KeyFrame;
    LeaveCriticalSection(FLock);
    if not Drop then
      FVideoQueue.Put(Packet, False);
  end;
end;

procedure TMediaPacketReader.Execute;
var
  Target: Int64;
  Packet: TMediaPacket;
  Outcome: TPacketReadResult;
  IsEnded: Boolean;
begin
  while not Terminated do
  begin
    if TakeSeek(Target) then
      DoSeek(Target);
    EnterCriticalSection(FLock);
    IsEnded := FEnded or FFailed;
    LeaveCriticalSection(FLock);
    if IsEnded or MustWait then
    begin
      RTLEventWaitFor(FWake, 10);
      Continue;
    end;
    try
      Outcome := FSource.ReadPacket(Packet);
      FReadErrors := 0;
    except
      on Error: EMediaError do
      begin
        Inc(FReadErrors);
        if FReadErrors < MaximumReadErrors then
          Continue;
        EnterCriticalSection(FLock);
        FFailed := True;
        FFailure := Error.Message;
        LeaveCriticalSection(FLock);
        Outcome := PacketEnd;
      end;
      on Error: Exception do
      begin
        if Terminated then
          Break;
        { The input failed (a network error): the end of what there is. }
        EnterCriticalSection(FLock);
        FFailed := True;
        FFailure := Error.Message;
        LeaveCriticalSection(FLock);
        Outcome := PacketEnd;
      end;
    end;
    EnterCriticalSection(FLock);
    FWaiting := Outcome = PacketWait;
    LeaveCriticalSection(FLock);
    case Outcome of
      PacketWait:
        RTLEventWaitFor(FWake, 20);
      PacketEnd:
        begin
          if FAudioQueue <> nil then
            FAudioQueue.PutMarker(QueuedEnd);
          if FVideoQueue <> nil then
            FVideoQueue.PutMarker(QueuedEnd);
          EnterCriticalSection(FLock);
          FEnded := True;
          LeaveCriticalSection(FLock);
        end;
      PacketRead:
        Route(Packet);
    end;
  end;
end;

end.
