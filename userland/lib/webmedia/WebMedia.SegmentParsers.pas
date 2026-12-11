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
  Media Source Extensions' segment parser loop (section 3.5.1): the
  bytes a SourceBuffer is given become init segments (the tracks) and
  coded frames, whatever pieces they arrive in. A parser keeps what it
  could not use yet (an element or box not wholly there) for the next
  append; Reset is abort()'s: what is pending goes and the next bytes
  start an init segment or a media segment.

  The byte stream formats (WebMedia.WebmSegments, WebMedia.Mp4Segments)
  find the top-level units and let libmedia's demuxers read the frames
  of each, so a frame's times, duration, key flag and trims are what
  playing the same file would give. Times here are microseconds.
}
unit WebMedia.SegmentParsers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Contnrs,
  Media.Packets;

type
  TSegmentFrame = record
    { The track in the last init segment's list. }
    TrackIndex: Integer;
    PresentationTime, DecodeTime, Duration: Int64;
    KeyFrame: Boolean;
    TrimStart, TrimEnd: Integer;
    Data: TBytes;
  end;
  TSegmentFrames = array of TSegmentFrame;

  TSegmentParser = class
  private
    FBuffer: TBytes;
    FStart, FEnd: Integer;
    FTracks: TObjectList;
    FInitCount: Integer;
    FFrames: TSegmentFrames;
    FFrameCount: Integer;
    FSkip: Int64;
    FConsumed: Int64;
    function GetTrack(Index: Integer): TMediaTrack;
    function GetTrackCount: Integer;
  protected
    { The bytes not yet used: Pending^[0..PendingCount - 1]. }
    function Pending: PByte;
    function PendingCount: Integer;
    function PendingBytes(Offset, Count: Integer): TBytes;
    procedure Consume(Count: Integer);
    { Passes over Count bytes, now or as they arrive. }
    procedure SkipBytes(Count: Int64);
    { The tracks of a new init segment (copies of Tracks' entries). }
    procedure TakeInitTracks(Source: TObjectList); overload;
    procedure TakeInitTrack(Track: TMediaTrack);
    procedure BeginInitTracks;
    procedure EndInitTracks;
    { A frame of a packet of Track (its times in Track's time base). }
    procedure AddPacket(Track: TMediaTrack; const Packet: TMediaPacket);
    { One step over the pending bytes: False when it needs more. Raises
      EMediaError for bytes that are not the format. }
    function ParseStep: Boolean; virtual; abstract;
    { Called after the steps of an append (frames held back go out). }
    procedure EndOfInput; virtual;
    procedure ResetState; virtual;
    { Bytes consumed since the parser began (for element ends). }
    property Consumed: Int64 read FConsumed;
  public
    constructor Create;
    destructor Destroy; override;
    { Parses Data; raises EMediaError when it is not a valid byte stream
      of the format (the append error algorithm follows). }
    procedure Append(Data: Pointer; Count: PtrUInt);
    { The frames parsed since the last call. }
    function TakeFrames: TSegmentFrames;
    { abort(): the pending bytes go. }
    procedure Reset;
    { Init segments parsed so far. }
    property InitCount: Integer read FInitCount;
  public
    { The last init segment's duration in microseconds; -1: not given. }
    InitDuration: Int64;
    property Tracks[Index: Integer]: TMediaTrack read GetTrack;
    property TrackCount: Integer read GetTrackCount;
  end;

{ A copy of Track's description (not its time base's meaning: the same
  values). }
function CopyMediaTrack(Track: TMediaTrack): TMediaTrack;

implementation

uses
  Media.Errors;

const
  { One append is at most this much; a unit larger than this pending is
    refused (a broken size). }
  MaximumPendingBytes = 256 * 1024 * 1024;

function CopyMediaTrack(Track: TMediaTrack): TMediaTrack;
var
  Index: Integer;
begin
  Result := TMediaTrack.Create;
  Result.Index := Track.Index;
  Result.ContainerId := Track.ContainerId;
  Result.Kind := Track.Kind;
  Result.Codec := Track.Codec;
  Result.CodecName := Track.CodecName;
  for Index := 0 to High(Track.Headers) do
    Result.AddHeader(Copy(Track.Headers[Index]));
  Result.TimeBase := Track.TimeBase;
  Result.Duration := Track.Duration;
  Result.SampleRate := Track.SampleRate;
  Result.Channels := Track.Channels;
  Result.BitsPerSample := Track.BitsPerSample;
  Result.PcmFloat := Track.PcmFloat;
  Result.PcmBigEndian := Track.PcmBigEndian;
  Result.CodecDelay := Track.CodecDelay;
  Result.SeekPreRoll := Track.SeekPreRoll;
  Result.Width := Track.Width;
  Result.Height := Track.Height;
  Result.DisplayWidth := Track.DisplayWidth;
  Result.DisplayHeight := Track.DisplayHeight;
  Result.FrameRateNumerator := Track.FrameRateNumerator;
  Result.FrameRateDenominator := Track.FrameRateDenominator;
  Result.Language := Track.Language;
  Result.Name := Track.Name;
  Result.DefaultTrack := Track.DefaultTrack;
end;

constructor TSegmentParser.Create;
begin
  inherited Create;
  FTracks := TObjectList.Create(True);
  InitDuration := -1;
end;

destructor TSegmentParser.Destroy;
begin
  FTracks.Free;
  inherited Destroy;
end;

function TSegmentParser.GetTrack(Index: Integer): TMediaTrack;
begin
  Result := TMediaTrack(FTracks[Index]);
end;

function TSegmentParser.GetTrackCount: Integer;
begin
  Result := FTracks.Count;
end;

function TSegmentParser.Pending: PByte;
begin
  if FEnd > FStart then
    Result := @FBuffer[FStart]
  else
    Result := nil;
end;

function TSegmentParser.PendingCount: Integer;
begin
  Result := FEnd - FStart;
end;

function TSegmentParser.PendingBytes(Offset, Count: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  if Count > 0 then
    Move(FBuffer[FStart + Offset], Result[0], Count);
end;

procedure TSegmentParser.Consume(Count: Integer);
begin
  Inc(FStart, Count);
  Inc(FConsumed, Count);
end;

procedure TSegmentParser.SkipBytes(Count: Int64);
begin
  FSkip := Count;
end;

procedure TSegmentParser.BeginInitTracks;
begin
  FTracks.Clear;
end;

procedure TSegmentParser.EndInitTracks;
begin
  Inc(FInitCount);
end;

procedure TSegmentParser.TakeInitTrack(Track: TMediaTrack);
begin
  FTracks.Add(CopyMediaTrack(Track));
end;

procedure TSegmentParser.TakeInitTracks(Source: TObjectList);
var
  Index: Integer;
begin
  BeginInitTracks;
  for Index := 0 to Source.Count - 1 do
    TakeInitTrack(TMediaTrack(Source[Index]));
  EndInitTracks;
end;

procedure TSegmentParser.AddPacket(Track: TMediaTrack; const Packet: TMediaPacket);
var
  Frame: TSegmentFrame;
begin
  Frame.TrackIndex := Track.Index;
  Frame.PresentationTime := Track.ToMicroseconds(Packet.PresentationTime);
  Frame.DecodeTime := Track.ToMicroseconds(Packet.DecodeTime);
  if Frame.DecodeTime = NoTimestamp then
    Frame.DecodeTime := Frame.PresentationTime;
  if Frame.PresentationTime = NoTimestamp then
    MediaFail('a coded frame without a timestamp');
  Frame.Duration := 0;
  if Packet.Duration > 0 then
    Frame.Duration := Track.ToMicroseconds(Packet.Duration);
  Frame.KeyFrame := Packet.KeyFrame or (Track.Kind = mkAudio);
  Frame.TrimStart := Packet.TrimStart;
  Frame.TrimEnd := Packet.TrimEnd;
  Frame.Data := Packet.Data;
  if FFrameCount >= Length(FFrames) then
    SetLength(FFrames, FFrameCount + FFrameCount div 2 + 64);
  FFrames[FFrameCount] := Frame;
  Inc(FFrameCount);
end;

procedure TSegmentParser.EndOfInput;
begin
end;

procedure TSegmentParser.ResetState;
begin
end;

procedure TSegmentParser.Append(Data: Pointer; Count: PtrUInt);
var
  Step: Int64;
begin
  if (Count > MaximumPendingBytes) or (FEnd - FStart + Int64(Count) > MaximumPendingBytes) then
    MediaFail('segment data too large');
  { The bytes in front are used: move what is left down. }
  if FStart > 0 then
  begin
    if FEnd > FStart then
      Move(FBuffer[FStart], FBuffer[0], FEnd - FStart);
    Dec(FEnd, FStart);
    FStart := 0;
  end;
  if FEnd + Int64(Count) > Length(FBuffer) then
    SetLength(FBuffer, FEnd + Count + (FEnd + Count) div 4);
  if Count > 0 then
    Move(Data^, FBuffer[FEnd], Count);
  Inc(FEnd, Count);
  repeat
    if FSkip > 0 then
    begin
      Step := FSkip;
      if Step > FEnd - FStart then
        Step := FEnd - FStart;
      Consume(Step);
      Dec(FSkip, Step);
      if FSkip > 0 then
        Break;
    end;
  until not ParseStep;
  EndOfInput;
  { Nothing pending: the buffer need not stay big. }
  if (FStart = FEnd) and (Length(FBuffer) > 1024 * 1024) then
  begin
    FBuffer := nil;
    FStart := 0;
    FEnd := 0;
  end;
end;

function TSegmentParser.TakeFrames: TSegmentFrames;
begin
  Result := Copy(FFrames, 0, FFrameCount);
  FFrames := nil;
  FFrameCount := 0;
end;

procedure TSegmentParser.Reset;
begin
  FBuffer := nil;
  FStart := 0;
  FEnd := 0;
  FSkip := 0;
  FFrames := nil;
  FFrameCount := 0;
  ResetState;
end;

end.
