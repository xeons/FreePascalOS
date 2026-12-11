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
  A SourceBuffer's native side (Media Source Extensions 3.5): the
  segment parser of its byte stream format, the init segment received
  algorithm (the first one makes a track buffer for the first audio and
  the first video track; later ones must have the same kinds), and the
  coded frame processing algorithm (3.5.8) over the track buffers:
  timestampOffset, 'segments' and 'sequence' modes with the group start
  and end timestamps, discontinuities (a decode time going back or
  jumping more than two frames on), the append window, waiting for a
  random access point, and overlapping frames replaced. remove() and
  coded frame eviction work on the track buffers too.

  The page thread calls; a player's reading thread reads the track
  buffers, so the frames change under the media source's shared lock
  (TSourceShared), and every change signals its event.
}
unit WebMedia.SourceBuffers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Media.Packets,
  Web.Media.Backend,
  WebMedia.SegmentParsers,
  WebMedia.TrackBuffers;

type
  { What a media source's buffers and its player share. }
  TSourceShared = class
  public
    Lock: TRTLCriticalSection;
    Changed: PRTLEvent;
    { Seconds: NaN until known, Infinity for a stream without end. }
    Duration: Double;
    Ended: Boolean;
    Aborted: Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure Signal;
  end;

  TNativeSourceBuffer = class(TMediaSourceBufferHandle)
  private
    FShared: TSourceShared;
    FParser: TSegmentParser;
    FSeenInits: Integer;
    FAudio, FVideo: TTrackBuffer;
    { The init segment's track each takes (-1: none). }
    FAudioTrack, FVideoTrack: Integer;
    FTimestampOffset: Int64;
    FWindowStart, FWindowEnd: Double;
    FSequence: Boolean;
    FGroupStart, FGroupEnd: Int64;
    FHasGroupStart: Boolean;
    FQuota: Int64;
    procedure InitSegmentReceived;
    procedure ProcessFrames(const Frames: TSegmentFrames);
    procedure ProcessFrame(Buffer: TTrackBuffer; Frame: TSegmentFrame);
    procedure ResetTrackVariables;
    function HighestEnd: Int64;
    procedure FillDurations(var Frames: TSegmentFrames);
  public
    { Parser is owned. }
    constructor Create(Shared: TSourceShared; Parser: TSegmentParser; AudioOnly: Boolean);
    destructor Destroy; override;
    function Append(Data: Pointer; Count: PtrUInt; out Error: string): Boolean; override;
    procedure Remove(StartTime, EndTime: Double); override;
    procedure ResetParser; override;
    function Buffered: TMediaTimeRanges; override;
    procedure SetTimestampOffset(Seconds: Double); override;
    function TimestampOffset: Double; override;
    function HighestPresentationStart: Double; override;
    procedure SetAppendWindow(StartTime, EndTime: Double); override;
    procedure SetSequenceMode(Value: Boolean); override;
    function HasInitSegment: Boolean; override;
    function HasAudio: Boolean; override;
    function HasVideo: Boolean; override;
    function BufferedBytes: Int64; override;
    function EvictCodedFrames(Position: Double; NewBytes: Int64): Boolean; override;
    { Under the shared lock: the buffered ranges with the last one of each
      track run on to HighestEnd when the source has ended. }
    function BufferedLocked(Ended: Boolean): TMediaTimeRanges;
    { The highest presentation end of its frames, seconds (0: none). }
    function HighestEndSeconds: Double;
    { The SourceBuffer was removed: its track buffers stop reading. }
    procedure Retire;
    property AudioBuffer: TTrackBuffer read FAudio;
    property VideoBuffer: TTrackBuffer read FVideo;
  end;

implementation

uses
  Math,
  Media.Errors;

const
  { Bytes a buffer may hold (Chrome's quotas). }
  VideoQuota = 150 * 1024 * 1024;
  AudioQuota = 12 * 1024 * 1024;

function SecondsToMicroseconds(Seconds: Double): Int64;
begin
  if IsInfinite(Seconds) then
  begin
    if Seconds > 0 then
      Exit(High(Int64) div 2);
    Exit(-(High(Int64) div 2));
  end;
  Result := Round(Seconds * 1000000);
end;

{ TSourceShared }

constructor TSourceShared.Create;
begin
  inherited Create;
  InitCriticalSection(Lock);
  Changed := RTLEventCreate;
  Duration := NaN;
end;

destructor TSourceShared.Destroy;
begin
  RTLEventDestroy(Changed);
  DoneCriticalSection(Lock);
  inherited Destroy;
end;

procedure TSourceShared.Signal;
begin
  RTLEventSetEvent(Changed);
end;

{ TNativeSourceBuffer }

constructor TNativeSourceBuffer.Create(Shared: TSourceShared; Parser: TSegmentParser; AudioOnly: Boolean);
begin
  inherited Create;
  FShared := Shared;
  FParser := Parser;
  FAudioTrack := -1;
  FVideoTrack := -1;
  FWindowStart := 0;
  FWindowEnd := Infinity;
  if AudioOnly then
    FQuota := AudioQuota
  else
    FQuota := VideoQuota;
end;

destructor TNativeSourceBuffer.Destroy;
begin
  FParser.Free;
  FAudio.Free;
  FVideo.Free;
  inherited Destroy;
end;

procedure TNativeSourceBuffer.ResetTrackVariables;
  procedure ResetOne(Buffer: TTrackBuffer);
  begin
    if Buffer = nil then
      Exit;
    Buffer.HasLastDecode := False;
    Buffer.LastFrameDuration := 0;
    Buffer.HasHighestEnd := False;
    Buffer.NeedRandomAccessPoint := True;
  end;
begin
  ResetOne(FAudio);
  ResetOne(FVideo);
end;

{ 3.5.7: the first init segment makes the track buffers; later ones
  must bring the same kinds of track. }
procedure TNativeSourceBuffer.InitSegmentReceived;
var
  Index, AudioIndex, VideoIndex: Integer;
  Track: TMediaTrack;
  Seconds: Double;
begin
  AudioIndex := -1;
  VideoIndex := -1;
  for Index := 0 to FParser.TrackCount - 1 do
  begin
    Track := FParser.Tracks[Index];
    if (Track.Kind = mkAudio) and (AudioIndex < 0) then
      AudioIndex := Index
    else if (Track.Kind = mkVideo) and (VideoIndex < 0) then
      VideoIndex := Index;
  end;
  if (AudioIndex < 0) and (VideoIndex < 0) then
    MediaFail('an init segment without audio or video');
  EnterCriticalSection(FShared.Lock);
  try
    if FSeenInits = 0 then
    begin
      if AudioIndex >= 0 then
        FAudio := TTrackBuffer.Create(FParser.Tracks[AudioIndex]);
      if VideoIndex >= 0 then
        FVideo := TTrackBuffer.Create(FParser.Tracks[VideoIndex]);
      { The first init segment of the source gives the duration. }
      if IsNan(FShared.Duration) then
      begin
        Seconds := Infinity;
        if FParser.InitDuration > 0 then
          Seconds := FParser.InitDuration / 1000000;
        FShared.Duration := Seconds;
      end;
    end
    else
    begin
      if ((AudioIndex >= 0) <> (FAudio <> nil)) or ((VideoIndex >= 0) <> (FVideo <> nil)) then
        MediaFail('an init segment with other tracks than the first');
      ResetTrackVariables;
    end;
    FAudioTrack := AudioIndex;
    FVideoTrack := VideoIndex;
    FSeenInits := FParser.InitCount;
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
end;

{ Frames without a duration (video SimpleBlocks) last until the next
  frame of their track. }
procedure TNativeSourceBuffer.FillDurations(var Frames: TSegmentFrames);
var
  Index, Next: Integer;
begin
  for Index := 0 to High(Frames) do
  begin
    if Frames[Index].Duration > 0 then
      Continue;
    Next := Index + 1;
    while (Next <= High(Frames)) and (Frames[Next].TrackIndex <> Frames[Index].TrackIndex) do
      Inc(Next);
    if (Next <= High(Frames)) and (Frames[Next].DecodeTime > Frames[Index].DecodeTime) then
      Frames[Index].Duration := Frames[Next].DecodeTime - Frames[Index].DecodeTime;
  end;
end;

{ 3.5.8, for one coded frame (its times already in microseconds). }
procedure TNativeSourceBuffer.ProcessFrame(Buffer: TTrackBuffer; Frame: TSegmentFrame);
var
  PresentationTime, DecodeTime, FrameDuration, FrameEnd, Threshold: Int64;
begin
  FrameDuration := Buffer.DurationFor(Frame);
  repeat
    if FSequence and FHasGroupStart then
    begin
      FTimestampOffset := FGroupStart - Frame.PresentationTime;
      FGroupEnd := FGroupStart;
      ResetTrackVariables;
      FHasGroupStart := False;
    end;
    PresentationTime := Frame.PresentationTime + FTimestampOffset;
    DecodeTime := Frame.DecodeTime + FTimestampOffset;
    Threshold := 2 * Max(Buffer.LastFrameDuration, FrameDuration);
    if Buffer.HasLastDecode and ((DecodeTime < Buffer.LastDecodeTime) or
       (DecodeTime - Buffer.LastDecodeTime > Threshold)) then
    begin
      if FSequence then
      begin
        FGroupStart := FGroupEnd;
        FHasGroupStart := True;
      end
      else
        FGroupEnd := PresentationTime;
      ResetTrackVariables;
      Continue;
    end;
    Break;
  until False;
  FrameEnd := PresentationTime + FrameDuration;
  if (PresentationTime < SecondsToMicroseconds(FWindowStart)) or
     (FrameEnd > SecondsToMicroseconds(FWindowEnd)) then
  begin
    Buffer.NeedRandomAccessPoint := True;
    Exit;
  end;
  if Buffer.NeedRandomAccessPoint then
  begin
    if not Frame.KeyFrame then
      Exit;
    Buffer.NeedRandomAccessPoint := False;
  end;
  if not Buffer.HasHighestEnd then
    Buffer.RemovePresentationRange(PresentationTime, FrameEnd)
  else if Buffer.HighestEndTime <= PresentationTime then
    Buffer.RemovePresentationRange(Buffer.HighestEndTime, FrameEnd);
  Frame.PresentationTime := PresentationTime;
  Frame.DecodeTime := DecodeTime;
  Frame.Duration := FrameDuration;
  Buffer.Add(Frame);
  Buffer.LastDecodeTime := DecodeTime;
  Buffer.LastFrameDuration := FrameDuration;
  Buffer.HasLastDecode := True;
  if not Buffer.HasHighestEnd or (FrameEnd > Buffer.HighestEndTime) then
    Buffer.HighestEndTime := FrameEnd;
  Buffer.HasHighestEnd := True;
  if FrameEnd > FGroupEnd then
    FGroupEnd := FrameEnd;
end;

function TNativeSourceBuffer.HighestEnd: Int64;
begin
  Result := 0;
  if (FAudio <> nil) and FAudio.HasHighestEnd then
    Result := Max(Result, FAudio.HighestEndTime);
  if (FVideo <> nil) and FVideo.HasHighestEnd then
    Result := Max(Result, FVideo.HighestEndTime);
end;

procedure TNativeSourceBuffer.ProcessFrames(const Frames: TSegmentFrames);
var
  Index: Integer;
  Buffer: TTrackBuffer;
  GroupEnd: Double;
begin
  EnterCriticalSection(FShared.Lock);
  try
    for Index := 0 to High(Frames) do
    begin
      if Frames[Index].TrackIndex = FAudioTrack then
        Buffer := FAudio
      else if Frames[Index].TrackIndex = FVideoTrack then
        Buffer := FVideo
      else
        Continue;
      ProcessFrame(Buffer, Frames[Index]);
    end;
    { Media past the duration lengthens it. }
    GroupEnd := FGroupEnd / 1000000;
    if (Length(Frames) > 0) and (IsNan(FShared.Duration) or
       (not IsInfinite(FShared.Duration) and (GroupEnd > FShared.Duration))) then
      FShared.Duration := GroupEnd;
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  FShared.Signal;
end;

function TNativeSourceBuffer.Append(Data: Pointer; Count: PtrUInt; out Error: string): Boolean;
var
  Frames: TSegmentFrames;
begin
  Error := '';
  Result := True;
  try
    FParser.Append(Data, Count);
    if FParser.InitCount <> FSeenInits then
      InitSegmentReceived;
    Frames := FParser.TakeFrames;
    FillDurations(Frames);
    if (Length(Frames) > 0) and (FSeenInits = 0) then
      MediaFail('a media segment before the init segment');
    ProcessFrames(Frames);
  except
    on Failure: EMediaError do
    begin
      Error := Failure.Message;
      Result := False;
    end;
  end;
  FShared.Signal;
end;

procedure TNativeSourceBuffer.Remove(StartTime, EndTime: Double);
var
  StartAt, EndAt: Int64;
begin
  StartAt := SecondsToMicroseconds(StartTime);
  EndAt := SecondsToMicroseconds(EndTime);
  EnterCriticalSection(FShared.Lock);
  try
    if FAudio <> nil then
      FAudio.RemoveForRange(StartAt, EndAt);
    if FVideo <> nil then
      FVideo.RemoveForRange(StartAt, EndAt);
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  FShared.Signal;
end;

procedure TNativeSourceBuffer.ResetParser;
begin
  FParser.Reset;
  EnterCriticalSection(FShared.Lock);
  try
    if FSequence then
    begin
      FGroupStart := FGroupEnd;
      FHasGroupStart := True;
    end;
    ResetTrackVariables;
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
end;

function TNativeSourceBuffer.BufferedLocked(Ended: Boolean): TMediaTimeRanges;
var
  Lists: array of TMediaTimeRanges;
  Highest: Double;
  Index: Integer;
begin
  Result := nil;
  Lists := nil;
  if FAudio <> nil then
  begin
    SetLength(Lists, Length(Lists) + 1);
    Lists[High(Lists)] := FAudio.Ranges;
  end;
  if FVideo <> nil then
  begin
    SetLength(Lists, Length(Lists) + 1);
    Lists[High(Lists)] := FVideo.Ranges;
  end;
  if Length(Lists) = 0 then
    Exit;
  if Ended then
  begin
    Highest := HighestEnd / 1000000;
    for Index := 0 to High(Lists) do
      if Length(Lists[Index]) > 0 then
        Lists[Index][High(Lists[Index])].EndTime := Max(Lists[Index][High(Lists[Index])].EndTime, Highest);
  end;
  Result := Lists[0];
  for Index := 1 to High(Lists) do
    Result := IntersectTimeRanges(Result, Lists[Index]);
end;

function TNativeSourceBuffer.Buffered: TMediaTimeRanges;
begin
  EnterCriticalSection(FShared.Lock);
  try
    Result := BufferedLocked(FShared.Ended);
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
end;

function TNativeSourceBuffer.HighestEndSeconds: Double;
begin
  Result := HighestEnd / 1000000;
end;

procedure TNativeSourceBuffer.SetTimestampOffset(Seconds: Double);
begin
  FTimestampOffset := SecondsToMicroseconds(Seconds);
  if FSequence then
  begin
    FGroupStart := FTimestampOffset;
    FHasGroupStart := True;
  end;
end;

function TNativeSourceBuffer.HighestPresentationStart: Double;
var
  Highest: Int64;
begin
  Highest := -1;
  EnterCriticalSection(FShared.Lock);
  try
    if FAudio <> nil then
      Highest := Max(Highest, FAudio.HighestPresentationStart);
    if FVideo <> nil then
      Highest := Max(Highest, FVideo.HighestPresentationStart);
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  if Highest < 0 then
    Result := 0
  else
    Result := Highest / 1000000;
end;

function TNativeSourceBuffer.TimestampOffset: Double;
begin
  Result := FTimestampOffset / 1000000;
end;

procedure TNativeSourceBuffer.SetAppendWindow(StartTime, EndTime: Double);
begin
  FWindowStart := StartTime;
  FWindowEnd := EndTime;
end;

procedure TNativeSourceBuffer.SetSequenceMode(Value: Boolean);
begin
  if Value and not FSequence then
  begin
    FGroupStart := FGroupEnd;
    FHasGroupStart := True;
  end;
  FSequence := Value;
end;

function TNativeSourceBuffer.HasInitSegment: Boolean;
begin
  Result := FSeenInits > 0;
end;

function TNativeSourceBuffer.HasAudio: Boolean;
begin
  Result := FAudio <> nil;
end;

function TNativeSourceBuffer.HasVideo: Boolean;
begin
  Result := FVideo <> nil;
end;

function TNativeSourceBuffer.BufferedBytes: Int64;
begin
  EnterCriticalSection(FShared.Lock);
  Result := 0;
  if FAudio <> nil then
    Inc(Result, FAudio.Bytes);
  if FVideo <> nil then
    Inc(Result, FVideo.Bytes);
  LeaveCriticalSection(FShared.Lock);
end;

{ 3.5.13: room for NewBytes, freeing what is far from Position. }
function TNativeSourceBuffer.EvictCodedFrames(Position: Double; NewBytes: Int64): Boolean;
var
  Excess: Int64;
  Microseconds: Int64;
begin
  Excess := BufferedBytes + NewBytes - FQuota;
  if Excess <= 0 then
    Exit(True);
  Microseconds := SecondsToMicroseconds(Position);
  EnterCriticalSection(FShared.Lock);
  try
    if FVideo <> nil then
      Dec(Excess, FVideo.Evict(Microseconds, Excess));
    if (Excess > 0) and (FAudio <> nil) then
      Dec(Excess, FAudio.Evict(Microseconds, Excess));
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  FShared.Signal;
  Result := Excess <= 0;
end;

procedure TNativeSourceBuffer.Retire;
begin
  EnterCriticalSection(FShared.Lock);
  if FAudio <> nil then
    FAudio.Retired := True;
  if FVideo <> nil then
    FVideo.Retired := True;
  LeaveCriticalSection(FShared.Lock);
  FShared.Signal;
end;

end.
