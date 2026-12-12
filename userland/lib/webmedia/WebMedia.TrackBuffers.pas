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
  A Media Source Extensions track buffer: one track's coded frames in
  decode order (times in microseconds), with the coded frame processing
  algorithm's variables (last decode timestamp, last frame duration,
  highest end timestamp, need random access point), the removal of
  frames by presentation time with the frames that depend on them (up
  to the next random access point), the buffered ranges, eviction, and
  a player's reading position.

  Reading goes in decode order from the last frame given. A seek waits
  until the target is buffered, then starts at the last random access
  point at or before it. Frames removed after the reading position (a
  quality switch overwrote them) make reading go on from the next key
  frame, so a decoder never gets a frame whose references it lacks.

  Not thread safe: the media source's lock guards every call.
}
unit WebMedia.TrackBuffers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Media.Packets,
  Web.Media.Backend,
  WebMedia.SegmentParsers;

type
  TTrackBuffer = class
  private
    FFrames: array of TSegmentFrame;
    FCount: Integer;
    FBytes: Int64;
    FRanges: TMediaTimeRanges;
    FRangesValid: Boolean;
    FTypicalDuration: Int64;
    FTrack: TMediaTrack;
    function InsertPosition(DecodeTime: Int64): Integer;
    function FirstAfterDecodeTime(DecodeTime: Int64): Integer;
    procedure RemoveMarked(var Marked: array of Boolean);
    function SeekStart(Target, PreRoll: Int64): Integer;
    function RangesContain(Time: Int64): Boolean;
  public
    { The coded frame processing algorithm's variables. }
    LastDecodeTime, LastFrameDuration: Int64;
    HasLastDecode: Boolean;
    HighestEndTime: Int64;
    HasHighestEnd: Boolean;
    NeedRandomAccessPoint: Boolean;
    { The SourceBuffer that had it was removed: reading ends. }
    Retired: Boolean;
    { Reading. }
    ReadDecodeTime: Int64;
    ReadStarted: Boolean;
    ReadNeedsKey: Boolean;
    SeekPending: Boolean;
    SeekTarget: Int64;
    { Track: what the track is (copied; times become microseconds). }
    constructor Create(Track: TMediaTrack);
    destructor Destroy; override;
    procedure Add(const Frame: TSegmentFrame);
    { Frames presented in [StartTime, EndTime), and those depending on
      them. }
    procedure RemovePresentationRange(StartTime, EndTime: Int64);
    { remove()'s step for this track: the end moves on to the next
      random access point at or after EndTime (else the end of the
      buffer). }
    procedure RemoveForRange(StartTime, EndTime: Int64);
    { Frees about Wanted bytes: whole groups of pictures before Position
      first, then from the end down to after Position. }
    function Evict(Position, Wanted: Int64): Int64;
    function Ranges: TMediaTimeRanges;
    { The latest presentation time of a frame (-1 with none). }
    function HighestPresentationStart: Int64;
    { A frame's duration when it was not given (the last one seen). }
    function DurationFor(const Frame: TSegmentFrame): Int64;
    { Reading: the next frame in decode order (False: none yet). }
    function PeekNext(out Index: Integer): Boolean;
    function Take(Index: Integer): TSegmentFrame;
    function DecodeTimeOf(Index: Integer): Int64;
    procedure Seek(Target: Int64);
    { A seek waits for its target to be appended: the target is before
      the end of what is buffered (a gap the page may fill), so reading
      has not ended even when endOfStream() was called (the page appends
      again after a seek). }
    function SeekAwaitsData: Boolean;
    property Track: TMediaTrack read FTrack;
    property Count: Integer read FCount;
    property Bytes: Int64 read FBytes;
  end;

implementation

uses
  Math;

const
  { A key frame this close after a seek target starts playing there when
    the target itself is not buffered. }
  SeekSlack = 1000000;

constructor TTrackBuffer.Create(Track: TMediaTrack);
begin
  inherited Create;
  FTrack := CopyMediaTrack(Track);
  FTrack.TimeBase := MakeTimeBase(1, 1000000);
  if Track.Duration >= 0 then
    FTrack.Duration := Track.ToMicroseconds(Track.Duration);
  NeedRandomAccessPoint := True;
end;

destructor TTrackBuffer.Destroy;
begin
  FTrack.Free;
  inherited Destroy;
end;

function TTrackBuffer.DurationFor(const Frame: TSegmentFrame): Int64;
begin
  Result := Frame.Duration;
  if Result <= 0 then
    Result := FTypicalDuration;
  if Result <= 0 then
  begin
    if FTrack.Kind = mkAudio then
      Result := 20000
    else
      Result := 33333;
  end;
end;

function TTrackBuffer.InsertPosition(DecodeTime: Int64): Integer;
var
  Low, High, Middle: Integer;
begin
  if (FCount = 0) or (FFrames[FCount - 1].DecodeTime <= DecodeTime) then
    Exit(FCount);
  Low := 0;
  High := FCount;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if FFrames[Middle].DecodeTime <= DecodeTime then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

function TTrackBuffer.FirstAfterDecodeTime(DecodeTime: Int64): Integer;
begin
  Result := InsertPosition(DecodeTime);
end;

procedure TTrackBuffer.Add(const Frame: TSegmentFrame);
var
  Position: Integer;
begin
  Position := InsertPosition(Frame.DecodeTime);
  if FCount >= Length(FFrames) then
    SetLength(FFrames, FCount + FCount div 2 + 64);
  if Position < FCount then
  begin
    Move(FFrames[Position], FFrames[Position + 1], (FCount - Position) * SizeOf(TSegmentFrame));
    { The moved slot's array reference now lives one further on. }
    Pointer(FFrames[Position].Data) := nil;
  end;
  FFrames[Position] := Frame;
  Inc(FCount);
  Inc(FBytes, Length(Frame.Data));
  if Frame.Duration > 0 then
    FTypicalDuration := Frame.Duration;
  FRangesValid := False;
end;

procedure TTrackBuffer.RemoveMarked(var Marked: array of Boolean);
var
  Index, Kept: Integer;
  Dropping, Any: Boolean;
begin
  { Frames after a removed one up to the next random access point
    depend on it. }
  Dropping := False;
  Any := False;
  for Index := 0 to FCount - 1 do
    if Marked[Index] then
    begin
      Dropping := True;
      Any := True;
    end
    else if Dropping then
    begin
      if FFrames[Index].KeyFrame then
        Dropping := False
      else
        Marked[Index] := True;
    end;
  if not Any then
    Exit;
  Kept := 0;
  for Index := 0 to FCount - 1 do
  begin
    if Marked[Index] then
    begin
      Dec(FBytes, Length(FFrames[Index].Data));
      if ReadStarted and (FFrames[Index].DecodeTime > ReadDecodeTime) then
        ReadNeedsKey := True;
      FFrames[Index].Data := nil;
      Continue;
    end;
    if Kept <> Index then
    begin
      FFrames[Kept] := FFrames[Index];
      FFrames[Index].Data := nil;
    end;
    Inc(Kept);
  end;
  FCount := Kept;
  FRangesValid := False;
end;

procedure TTrackBuffer.RemovePresentationRange(StartTime, EndTime: Int64);
var
  Marked: array of Boolean;
  Index: Integer;
  Any: Boolean;
begin
  if (FCount = 0) or (EndTime <= StartTime) then
    Exit;
  Marked := nil;
  SetLength(Marked, FCount);
  Any := False;
  for Index := 0 to FCount - 1 do
    if (FFrames[Index].PresentationTime >= StartTime) and (FFrames[Index].PresentationTime < EndTime) then
    begin
      Marked[Index] := True;
      Any := True;
    end;
  if Any then
    RemoveMarked(Marked);
end;

procedure TTrackBuffer.RemoveForRange(StartTime, EndTime: Int64);
var
  Index: Integer;
  RemoveEnd: Int64;
begin
  RemoveEnd := High(Int64);
  for Index := 0 to FCount - 1 do
    if FFrames[Index].KeyFrame and (FFrames[Index].PresentationTime >= EndTime) and
       (FFrames[Index].PresentationTime < RemoveEnd) then
      RemoveEnd := FFrames[Index].PresentationTime;
  RemovePresentationRange(StartTime, RemoveEnd);
end;

function TTrackBuffer.Evict(Position, Wanted: Int64): Int64;
var
  Before: Int64;
  Index, GroupEnd: Integer;
  Marked: array of Boolean;
begin
  Before := FBytes;
  if FCount = 0 then
    Exit(0);
  Marked := nil;
  SetLength(Marked, FCount);
  { Whole groups (a key frame and what follows up to the next) that end
    before Position, from the start. }
  Index := 0;
  while (Index < FCount) and (Before - FBytes < Wanted) do
  begin
    GroupEnd := Index + 1;
    while (GroupEnd < FCount) and not FFrames[GroupEnd].KeyFrame do
      Inc(GroupEnd);
    if FFrames[GroupEnd - 1].PresentationTime + DurationFor(FFrames[GroupEnd - 1]) >= Position then
      Break;
    while Index < GroupEnd do
    begin
      Marked[Index] := True;
      Dec(FBytes, Length(FFrames[Index].Data));
      Inc(Index);
    end;
  end;
  { Then groups from the end that start well after Position. }
  Index := FCount - 1;
  while (Index > 0) and (Before - FBytes < Wanted) do
  begin
    GroupEnd := Index;
    while (Index > 0) and not FFrames[Index].KeyFrame do
      Dec(Index);
    if (FFrames[Index].PresentationTime <= Position + 10000000) or Marked[Index] then
      Break;
    while GroupEnd >= Index do
    begin
      Marked[GroupEnd] := True;
      Dec(FBytes, Length(FFrames[GroupEnd].Data));
      Dec(GroupEnd);
    end;
    Dec(Index);
  end;
  { RemoveMarked counts the bytes again. }
  Inc(FBytes, Before - FBytes);
  RemoveMarked(Marked);
  Result := Before - FBytes;
end;

function TTrackBuffer.HighestPresentationStart: Int64;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to FCount - 1 do
    if FFrames[Index].PresentationTime > Result then
      Result := FFrames[Index].PresentationTime;
end;

function TTrackBuffer.Ranges: TMediaTimeRanges;
type
  TSpan = record
    StartTime, EndTime: Int64;
  end;
var
  Spans: array of TSpan;
  Index, Inner, RangeCount: Integer;
  Swap: TSpan;
  Slack: Int64;
begin
  if FRangesValid then
    Exit(Copy(FRanges));
  Spans := nil;
  SetLength(Spans, FCount);
  for Index := 0 to FCount - 1 do
  begin
    Spans[Index].StartTime := FFrames[Index].PresentationTime;
    Spans[Index].EndTime := FFrames[Index].PresentationTime + DurationFor(FFrames[Index]);
  end;
  { Insertion sort: decode order is nearly presentation order. }
  for Index := 1 to FCount - 1 do
  begin
    Swap := Spans[Index];
    Inner := Index - 1;
    while (Inner >= 0) and (Spans[Inner].StartTime > Swap.StartTime) do
    begin
      Spans[Inner + 1] := Spans[Inner];
      Dec(Inner);
    end;
    Spans[Inner + 1] := Swap;
  end;
  { Gaps shorter than a frame are not gaps. }
  Slack := FTypicalDuration;
  if Slack <= 0 then
    Slack := 1000;
  FRanges := nil;
  SetLength(FRanges, FCount);
  RangeCount := 0;
  for Index := 0 to FCount - 1 do
  begin
    if (RangeCount > 0) and (Spans[Index].StartTime / 1000000 <= FRanges[RangeCount - 1].EndTime + Slack / 1000000) then
    begin
      FRanges[RangeCount - 1].EndTime := Max(FRanges[RangeCount - 1].EndTime, Spans[Index].EndTime / 1000000);
      Continue;
    end;
    FRanges[RangeCount].StartTime := Spans[Index].StartTime / 1000000;
    FRanges[RangeCount].EndTime := Spans[Index].EndTime / 1000000;
    Inc(RangeCount);
  end;
  SetLength(FRanges, RangeCount);
  FRangesValid := True;
  Result := Copy(FRanges);
end;

function TTrackBuffer.RangesContain(Time: Int64): Boolean;
var
  List: TMediaTimeRanges;
  Index: Integer;
  Seconds: Double;
begin
  List := Ranges;
  Seconds := Time / 1000000;
  for Index := 0 to High(List) do
    if (Seconds >= List[Index].StartTime) and (Seconds < List[Index].EndTime) then
      Exit(True);
  Result := False;
end;

{ Where playing from Target starts: the last random access point at or
  before it (PreRoll earlier for audio), once Target is buffered; else a
  key frame just after it; -1 while neither is there. }
function TTrackBuffer.SeekStart(Target, PreRoll: Int64): Integer;
var
  Index, Best, After: Integer;
begin
  Best := -1;
  After := -1;
  for Index := 0 to FCount - 1 do
  begin
    if not FFrames[Index].KeyFrame then
      Continue;
    if FFrames[Index].PresentationTime <= Target - PreRoll then
    begin
      if (Best < 0) or (FFrames[Index].PresentationTime > FFrames[Best].PresentationTime) then
        Best := Index;
    end
    else if (FFrames[Index].PresentationTime > Target) and (FFrames[Index].PresentationTime <= Target + SeekSlack) then
    begin
      if (After < 0) or (FFrames[Index].PresentationTime < FFrames[After].PresentationTime) then
        After := Index;
    end;
  end;
  { An audio target within the pre-roll of the start. }
  if (Best < 0) and (PreRoll > 0) then
    for Index := 0 to FCount - 1 do
      if FFrames[Index].PresentationTime <= Target then
        if (Best < 0) or (FFrames[Index].PresentationTime < FFrames[Best].PresentationTime) then
          Best := Index;
  if (Best >= 0) and RangesContain(Target) then
    Exit(Best);
  if After >= 0 then
    Exit(After);
  Result := -1;
end;

procedure TTrackBuffer.Seek(Target: Int64);
begin
  SeekPending := True;
  SeekTarget := Target;
end;

function TTrackBuffer.SeekAwaitsData: Boolean;
var
  List: TMediaTimeRanges;
begin
  Result := False;
  if not SeekPending or Retired then
    Exit;
  List := Ranges;
  Result := (Length(List) > 0) and (SeekTarget / 1000000 < List[High(List)].EndTime);
end;

function TTrackBuffer.PeekNext(out Index: Integer): Boolean;
var
  Start: Integer;
begin
  Index := -1;
  Result := False;
  if Retired then
    Exit;
  if SeekPending then
  begin
    if FTrack.Kind = mkAudio then
      Start := SeekStart(SeekTarget, FTrack.SeekPreRoll)
    else
      Start := SeekStart(SeekTarget, 0);
    if Start < 0 then
      Exit;
    SeekPending := False;
    ReadStarted := True;
    ReadNeedsKey := False;
    ReadDecodeTime := FFrames[Start].DecodeTime - 1;
  end;
  if ReadStarted then
    Index := FirstAfterDecodeTime(ReadDecodeTime)
  else
    Index := 0;
  if ReadNeedsKey then
    while (Index < FCount) and not FFrames[Index].KeyFrame do
      Inc(Index);
  Result := Index < FCount;
end;

function TTrackBuffer.DecodeTimeOf(Index: Integer): Int64;
begin
  Result := FFrames[Index].DecodeTime;
end;

function TTrackBuffer.Take(Index: Integer): TSegmentFrame;
begin
  Result := FFrames[Index];
  Result.Duration := DurationFor(Result);
  ReadDecodeTime := Result.DecodeTime;
  ReadStarted := True;
  ReadNeedsKey := False;
end;

end.
