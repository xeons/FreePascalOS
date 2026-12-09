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
  The demuxing thread of a player: reads the file's packets and puts
  those of the chosen audio and video tracks in their queues
  (Media.PacketQueues), for the decoding threads.

  It reads ahead while neither queue is full; a full queue waits for its
  decoder unless the other queue is running dry (a file whose tracks are
  far apart is still read). Seek, from any thread, is done by the thread
  itself between packets: the demuxer moves, both queues are emptied and
  get a flush marker, and reading goes on from there. At the end each
  queue gets an end marker and the thread waits for a seek or to stop.
  A damaged part of the file (an EMediaError from the demuxer) ends it
  the same way. A subtitle track's packets (text, a few) go to a third
  queue when one is given (SelectSubtitleTrack), never waiting for it.
}
unit Media.DemuxThread;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Packets,
  Media.Demuxers,
  Media.PacketQueues;

type
  TMediaDemuxThread = class(TThread)
  private
    FDemuxer: TMediaDemuxer;
    FAudioQueue, FVideoQueue: TMediaPacketQueue;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FAudioTrack, FVideoTrack: LongInt;
    FSubtitleQueue: TMediaPacketQueue;
    FSubtitleTrack: LongInt;
    FSeekWanted: Boolean;
    FSeekTarget: Int64;
    FSeekCount: LongInt;
    FSeekFailures: LongInt;
    FEnded: Boolean;
    FReadErrors: LongInt;
    FPacketsRead: Int64;
    function TakeSeek(out Target: Int64): Boolean;
    function MustWait: Boolean;
    procedure DoSeek(Target: Int64);
    procedure Route(const Packet: TMediaPacket);
  protected
    procedure Execute; override;
  public
    { Track indices of Demuxer, -1 for none; the queues may be nil when
      their track is. The thread starts at once. }
    constructor Create(Demuxer: TMediaDemuxer; AudioQueue, VideoQueue: TMediaPacketQueue;
      AudioTrack, VideoTrack: LongInt; SubtitleTrack: LongInt = -1; SubtitleQueue: TMediaPacketQueue = nil);
    destructor Destroy; override;
    { Asks for a move to Microseconds; done before the next packet. }
    procedure Seek(Microseconds: Int64);
    { Another audio track (its packets from now on; a seek follows to
      start it where playback is). }
    procedure SelectAudioTrack(Index: LongInt);
    { Subtitle packets of track Index go to Target from now on (-1 or a
      nil queue: none). }
    procedure SelectSubtitleTrack(Index: LongInt; Target: TMediaPacketQueue);
    { Ends the thread (the queues are aborted by their owner). }
    procedure Stop;
    property Ended: Boolean read FEnded;
    { Seeks done, and those the container could not do. }
    property SeekCount: LongInt read FSeekCount;
    property SeekFailures: LongInt read FSeekFailures;
    property ReadErrors: LongInt read FReadErrors;
    property PacketsRead: Int64 read FPacketsRead;
  end;

implementation

uses
  Media.Errors;

const
  { A queue holding fewer packets than this is running dry. }
  StarvingCount = 3;

constructor TMediaDemuxThread.Create(Demuxer: TMediaDemuxer; AudioQueue, VideoQueue: TMediaPacketQueue;
  AudioTrack, VideoTrack: LongInt; SubtitleTrack: LongInt; SubtitleQueue: TMediaPacketQueue);
begin
  FDemuxer := Demuxer;
  FAudioQueue := AudioQueue;
  FVideoQueue := VideoQueue;
  FAudioTrack := AudioTrack;
  FVideoTrack := VideoTrack;
  FSubtitleTrack := SubtitleTrack;
  FSubtitleQueue := SubtitleQueue;
  if FSubtitleQueue = nil then
    FSubtitleTrack := -1;
  if FAudioQueue = nil then
    FAudioTrack := -1;
  if FVideoQueue = nil then
    FVideoTrack := -1;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  inherited Create(False);
end;

destructor TMediaDemuxThread.Destroy;
begin
  Stop;
  WaitFor;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TMediaDemuxThread.Stop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

procedure TMediaDemuxThread.Seek(Microseconds: Int64);
begin
  EnterCriticalSection(FLock);
  FSeekWanted := True;
  if Microseconds < 0 then
    Microseconds := 0;
  FSeekTarget := Microseconds;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TMediaDemuxThread.SelectAudioTrack(Index: LongInt);
begin
  EnterCriticalSection(FLock);
  if FAudioQueue <> nil then
    FAudioTrack := Index;
  LeaveCriticalSection(FLock);
end;

procedure TMediaDemuxThread.SelectSubtitleTrack(Index: LongInt; Target: TMediaPacketQueue);
begin
  EnterCriticalSection(FLock);
  if Target = nil then
    Index := -1;
  FSubtitleQueue := Target;
  FSubtitleTrack := Index;
  LeaveCriticalSection(FLock);
end;

function TMediaDemuxThread.TakeSeek(out Target: Int64): Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FSeekWanted;
  Target := FSeekTarget;
  FSeekWanted := False;
  LeaveCriticalSection(FLock);
end;

function TMediaDemuxThread.MustWait: Boolean;
var
  AudioFull, VideoFull, AudioStarving, VideoStarving: Boolean;
begin
  AudioFull := (FAudioTrack >= 0) and FAudioQueue.Full;
  VideoFull := (FVideoTrack >= 0) and FVideoQueue.Full;
  AudioStarving := (FAudioTrack >= 0) and (FAudioQueue.Count < StarvingCount);
  VideoStarving := (FVideoTrack >= 0) and (FVideoQueue.Count < StarvingCount);
  Result := (AudioFull and not VideoStarving) or (VideoFull and not AudioStarving);
end;

procedure TMediaDemuxThread.DoSeek(Target: Int64);
var
  Moved: Boolean;
begin
  try
    Moved := FDemuxer.SeekTo(Target);
  except
    on EMediaError do
      Moved := False;
  end;
  Inc(FSeekCount);
  if not Moved then
    Inc(FSeekFailures);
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
  if FSubtitleQueue <> nil then
    FSubtitleQueue.PutMarker(QueuedFlush);
  LeaveCriticalSection(FLock);
  FEnded := False;
end;

procedure TMediaDemuxThread.Route(const Packet: TMediaPacket);
begin
  if (Packet.TrackIndex = FAudioTrack) and (FAudioTrack >= 0) then
    FAudioQueue.Put(Packet, False)
  else if (Packet.TrackIndex = FVideoTrack) and (FVideoTrack >= 0) then
    FVideoQueue.Put(Packet, False)
  else if Packet.TrackIndex = FSubtitleTrack then
  begin
    EnterCriticalSection(FLock);
    if (FSubtitleQueue <> nil) and (Packet.TrackIndex = FSubtitleTrack) then
      FSubtitleQueue.Put(Packet, False);
    LeaveCriticalSection(FLock);
  end;
end;

procedure TMediaDemuxThread.Execute;
var
  Target: Int64;
  Packet: TMediaPacket;
  Read: Boolean;
begin
  while not Terminated do
  begin
    if TakeSeek(Target) then
      DoSeek(Target);
    if FEnded or MustWait then
    begin
      RTLEventWaitFor(FWake, 10);
      Continue;
    end;
    try
      Read := FDemuxer.ReadPacket(Packet);
    except
      on EMediaError do
      begin
        Inc(FReadErrors);
        Read := False;
      end;
    end;
    if not Read then
    begin
      if FAudioQueue <> nil then
        FAudioQueue.PutMarker(QueuedEnd);
      if FVideoQueue <> nil then
        FVideoQueue.PutMarker(QueuedEnd);
      FEnded := True;
      Continue;
    end;
    Inc(FPacketsRead);
    Route(Packet);
  end;
end;

end.
