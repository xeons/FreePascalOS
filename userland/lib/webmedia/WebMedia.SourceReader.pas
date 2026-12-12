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
  A player's packets from a MediaSource's track buffers: the packet
  source WebMedia.Player plays when the element's source is a
  MediaSource.

  Open waits until there is a SourceBuffer and every one has had its
  init segment (HAVE_METADATA, 3.5.7); the tracks are then the first
  video and the first audio track buffer, in the order of the buffers.
  Packets go in decode order across the tracks (the earliest decode
  time first), as microseconds; with no frame after the reading
  position the source waits (PacketWait) unless endOfStream() was
  called (PacketEnd). A seek moves every track to its random access
  point for the target, waiting while the target is not buffered; a
  target in a gap before the end of what is buffered waits also after
  endOfStream() (YouTube's player seeks back into a gap of an ended
  source, then appends there: ending the reading stalled it).
}
unit WebMedia.SourceReader;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Packets,
  Web.Media.Backend,
  WebMedia.PacketSources,
  WebMedia.TrackBuffers,
  WebMedia.MediaSources;

type
  TSourcePacketSource = class(TMediaPacketSource)
  private
    FSource: TNativeMediaSource;
    FBuffers: array of TTrackBuffer;
    function Ready: Boolean;
    function SeekAwaitsData: Boolean;
    procedure TakeTracks;
  public
    { Source is not owned. }
    constructor Create(Source: TNativeMediaSource);
    procedure Open; override;
    function TrackCount: Integer; override;
    function Track(Index: Integer): TMediaTrack; override;
    function ReadPacket(out Packet: TMediaPacket): TPacketReadResult; override;
    function SeekTo(Microseconds: Int64): Boolean; override;
    function Duration: Double; override;
    function Buffered(ReadStart, ReadEnd: Int64): TMediaTimeRanges; override;
    function Seekable: TMediaTimeRanges; override;
    function Complete: Boolean; override;
    procedure Abort; override;
  end;

implementation

uses
  Math,
  WebMedia.SegmentParsers;

constructor TSourcePacketSource.Create(Source: TNativeMediaSource);
begin
  inherited Create;
  FSource := Source;
end;

{ Under the lock. }
function TSourcePacketSource.Ready: Boolean;
var
  Index: Integer;
begin
  Result := FSource.BufferCount > 0;
  for Index := 0 to FSource.BufferCount - 1 do
    if not FSource.Buffer(Index).HasInitSegment then
      Exit(False);
end;

procedure TSourcePacketSource.TakeTracks;
var
  Index: Integer;
  Video, Audio: TTrackBuffer;
begin
  Video := nil;
  Audio := nil;
  for Index := 0 to FSource.BufferCount - 1 do
  begin
    if Video = nil then
      Video := FSource.Buffer(Index).VideoBuffer;
    if Audio = nil then
      Audio := FSource.Buffer(Index).AudioBuffer;
  end;
  FBuffers := nil;
  if Video <> nil then
  begin
    SetLength(FBuffers, Length(FBuffers) + 1);
    FBuffers[High(FBuffers)] := Video;
  end;
  if Audio <> nil then
  begin
    SetLength(FBuffers, Length(FBuffers) + 1);
    FBuffers[High(FBuffers)] := Audio;
  end;
  for Index := 0 to High(FBuffers) do
    FBuffers[Index].Track.Index := Index;
end;

procedure TSourcePacketSource.Open;
begin
  repeat
    EnterCriticalSection(FSource.Shared.Lock);
    try
      if FSource.Shared.Aborted then
        raise EInOutError.Create('the media source was detached');
      if Ready then
      begin
        TakeTracks;
        Exit;
      end;
    finally
      LeaveCriticalSection(FSource.Shared.Lock);
    end;
    RTLEventWaitFor(FSource.Shared.Changed, 100);
  until False;
end;

function TSourcePacketSource.TrackCount: Integer;
begin
  Result := Length(FBuffers);
end;

function TSourcePacketSource.Track(Index: Integer): TMediaTrack;
begin
  Result := FBuffers[Index].Track;
end;

{ Under the shared lock: a track's seek target is in a gap of what is
  buffered (the page appends there next). }
function TSourcePacketSource.SeekAwaitsData: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FBuffers) do
    if FBuffers[Index].SeekAwaitsData then
      Exit(True);
  Result := False;
end;

function TSourcePacketSource.ReadPacket(out Packet: TMediaPacket): TPacketReadResult;
var
  Index, FrameIndex, Best, BestFrame: Integer;
  BestTime, Time: Int64;
  Frame: TSegmentFrame;
begin
  Packet := NewPacket(0);
  EnterCriticalSection(FSource.Shared.Lock);
  try
    Best := -1;
    BestFrame := -1;
    BestTime := 0;
    for Index := 0 to High(FBuffers) do
      if FBuffers[Index].PeekNext(FrameIndex) then
      begin
        Time := FBuffers[Index].DecodeTimeOf(FrameIndex);
        if (Best < 0) or (Time < BestTime) then
        begin
          Best := Index;
          BestFrame := FrameIndex;
          BestTime := Time;
        end;
      end;
    if Best < 0 then
    begin
      if FSource.Shared.Ended and not SeekAwaitsData then
        Exit(PacketEnd);
      Exit(PacketWait);
    end;
    Frame := FBuffers[Best].Take(BestFrame);
    Packet := NewPacket(Best);
    Packet.Data := Frame.Data;
    Packet.PresentationTime := Frame.PresentationTime;
    Packet.DecodeTime := Frame.DecodeTime;
    Packet.Duration := Frame.Duration;
    Packet.KeyFrame := Frame.KeyFrame;
    Packet.TrimStart := Frame.TrimStart;
    Packet.TrimEnd := Frame.TrimEnd;
    Result := PacketRead;
  finally
    LeaveCriticalSection(FSource.Shared.Lock);
  end;
end;

function TSourcePacketSource.SeekTo(Microseconds: Int64): Boolean;
var
  Index: Integer;
begin
  EnterCriticalSection(FSource.Shared.Lock);
  try
    for Index := 0 to High(FBuffers) do
      FBuffers[Index].Seek(Microseconds);
  finally
    LeaveCriticalSection(FSource.Shared.Lock);
  end;
  Result := True;
end;

function TSourcePacketSource.Duration: Double;
begin
  Result := FSource.Duration;
end;

function TSourcePacketSource.Buffered(ReadStart, ReadEnd: Int64): TMediaTimeRanges;
begin
  Result := FSource.Buffered;
end;

function TSourcePacketSource.Seekable: TMediaTimeRanges;
var
  Total: Double;
  Ranges: TMediaTimeRanges;
begin
  Result := nil;
  Total := Duration;
  if IsNan(Total) then
    Exit;
  if not IsInfinite(Total) then
  begin
    SetLength(Result, 1);
    Result[0].StartTime := 0;
    Result[0].EndTime := Total;
    Exit;
  end;
  Ranges := FSource.Buffered;
  if Length(Ranges) = 0 then
    Exit;
  SetLength(Result, 1);
  Result[0].StartTime := Ranges[0].StartTime;
  Result[0].EndTime := Ranges[High(Ranges)].EndTime;
end;

function TSourcePacketSource.Complete: Boolean;
begin
  EnterCriticalSection(FSource.Shared.Lock);
  Result := FSource.Shared.Ended;
  LeaveCriticalSection(FSource.Shared.Lock);
end;

procedure TSourcePacketSource.Abort;
begin
  EnterCriticalSection(FSource.Shared.Lock);
  FSource.Shared.Aborted := True;
  LeaveCriticalSection(FSource.Shared.Lock);
  FSource.Shared.Signal;
end;

end.
