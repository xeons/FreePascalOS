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
  What the engine's media elements need from a media library, without
  depending on one: libweb plays no media itself. A program whose pages
  play media registers a backend (libwebmedia's WebMedia.Backend does it
  when the program uses WebMedia.Contents); without one canPlayType
  answers "" and every source fails as unsupported.

  - TMediaInputStream: the bytes of a resource (HTTP with range
    requests, Web.Media.Resources, or memory), read by the player's own
    threads; reads wait for data, Abort ends every wait for good.
  - TWebMediaPlayer: one element's playback. Its threads call Notify
    (any thread) whenever its snapshot changed; the element reads the
    snapshot on the page thread. Times are seconds.
  - TMediaSourceHandle and TMediaSourceBufferHandle: Media Source
    Extensions' MediaSource and SourceBuffer, whose appended bytes
    become coded frames in track buffers a player reads.
}
unit Web.Media.Backend;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Image.Model;

type
  TMediaSupport = (MediaSupportNone, MediaSupportMaybe, MediaSupportProbably);

  TMediaTimeRange = record
    StartTime, EndTime: Double;
  end;
  TMediaTimeRanges = array of TMediaTimeRange;

  { The HTML Standard's readyState values. }
  TMediaReadiness = (ReadyNothing, ReadyMetadata, ReadyCurrentData, ReadyFutureData, ReadyEnoughData);

  { MediaError codes (0: none). }
  TMediaErrorCode = (MediaErrorNone, MediaErrorAborted, MediaErrorNetwork, MediaErrorDecode,
    MediaErrorUnsupported);

  TMediaPlayerSnapshot = record
    Readiness: TMediaReadiness;
    { NaN until known; Infinity for an unbounded stream. }
    Duration: Double;
    { The current playback position. }
    Position: Double;
    VideoWidth, VideoHeight: LongInt;
    HasAudio, HasVideo: Boolean;
    { The last seek asked for is still being done. }
    Seeking: Boolean;
    { Seeks completed so far (a 'seeked' per new one). }
    SeeksDone: LongInt;
    { Playing forward reached the end of the media. }
    Ended: Boolean;
    { The resource is fetched entirely (or the source has ended). }
    Complete: Boolean;
    { Playing, but waiting for data. }
    Stalled: Boolean;
    Error: TMediaErrorCode;
    ErrorMessage: string;
    { Bumped by each new picture. }
    FrameVersion: LongWord;
    Buffered: TMediaTimeRanges;
    Seekable: TMediaTimeRanges;
    { Frames presented and dropped (getVideoPlaybackQuality). }
    FramesPresented, FramesDropped: Int64;
  end;

  TMediaInputStream = class(TStream)
  public
    { Ends every wait for good: reads then fail. Any thread. }
    procedure Abort; virtual; abstract;
    { Bytes known to be there from the start without a gap, and whether
      the whole resource has arrived (for buffered ranges). }
    function ContiguousBytes: Int64; virtual; abstract;
    function Complete: Boolean; virtual; abstract;
    { The resource could not be fetched (a network error, an HTTP error
      status): reads fail; the message says why. }
    function Failed(out Message: string): Boolean; virtual; abstract;
  end;

  TWebMediaPlayer = class;
  { Any thread: the player's snapshot changed. }
  TMediaPlayerNotify = procedure(Player: TWebMediaPlayer) of object;

  TWebMediaPlayer = class
  private
    FNotify: TMediaPlayerNotify;
  protected
    procedure Changed;
  public
    constructor Create(Notify: TMediaPlayerNotify);
    procedure Play; virtual; abstract;
    procedure Pause; virtual; abstract;
    { Moves to Seconds; Fast lets it land on the key frame before. }
    procedure Seek(Seconds: Double; Fast: Boolean); virtual; abstract;
    { Volume 0..1. }
    procedure SetVolume(Volume: Double; Muted: Boolean); virtual; abstract;
    procedure SetRate(Rate: Double); virtual; abstract;
    { Whether its pictures are seen (off screen or in a hidden document:
      pictures are not converted, video decoding may skip to key frames). }
    procedure SetVisible(Visible: Boolean); virtual; abstract;
    { Lets go of memory it can make again (decoded frames, read-ahead):
      memory pressure, or the element is hidden and paused. }
    procedure ReleaseMemory; virtual; abstract;
    function Snapshot: TMediaPlayerSnapshot; virtual; abstract;
    { Bumped by each new picture (cheap: the layout asks every frame). }
    function FrameVersion: LongWord; virtual; abstract;
    { The picture now (owned by the player, valid until the next call on
      the page thread); nil without one. }
    function CurrentFrame: TImage; virtual; abstract;
    property Notify: TMediaPlayerNotify read FNotify write FNotify;
  end;

  TMediaSourceBufferHandle = class
  public
    { Parses Data (the segment parser loop): False with Error when it is
      not a valid byte stream of the buffer's type. }
    function Append(Data: Pointer; Count: PtrUInt; out Error: string): Boolean; virtual; abstract;
    { Coded frames presented in [StartTime, EndTime) go. }
    procedure Remove(StartTime, EndTime: Double); virtual; abstract;
    { abort(): the segment parser starts again at an init segment or a
      media segment. }
    procedure ResetParser; virtual; abstract;
    function Buffered: TMediaTimeRanges; virtual; abstract;
    procedure SetTimestampOffset(Seconds: Double); virtual; abstract;
    function TimestampOffset: Double; virtual; abstract;
    procedure SetAppendWindow(StartTime, EndTime: Double); virtual; abstract;
    { 'sequence' mode: frames follow each other whatever their times. }
    procedure SetSequenceMode(Value: Boolean); virtual; abstract;
    { The first init segment was parsed; its tracks: }
    function HasInitSegment: Boolean; virtual; abstract;
    function HasAudio: Boolean; virtual; abstract;
    function HasVideo: Boolean; virtual; abstract;
    { Bytes the buffer holds (for QuotaExceededError). }
    function BufferedBytes: Int64; virtual; abstract;
    { The coded frame eviction algorithm before an append of NewBytes,
      playback being at Position: False when there is still no room
      (QuotaExceededError). }
    function EvictCodedFrames(Position: Double; NewBytes: Int64): Boolean; virtual;
    { The latest presentation time of a buffered frame, seconds (0 with
      none): a MediaSource's duration may not go below it. }
    function HighestPresentationStart: Double; virtual;
  end;

  TMediaSourceHandle = class
  public
    { nil when Type is not supported. }
    function AddSourceBuffer(const MimeType: string): TMediaSourceBufferHandle; virtual; abstract;
    procedure RemoveSourceBuffer(Buffer: TMediaSourceBufferHandle); virtual; abstract;
    { NaN: not known. }
    procedure SetDuration(Seconds: Double); virtual; abstract;
    function Duration: Double; virtual; abstract;
    { endOfStream(): no more data (playback ends at the buffered end). }
    procedure EndOfStream; virtual; abstract;
    { An append after endOfStream opens the stream again. }
    procedure Reopen; virtual; abstract;
    function Buffered: TMediaTimeRanges; virtual; abstract;
  end;

  TWebMediaBackend = class
  public
    { canPlayType's answer for a MIME type with its parameters. }
    function CanPlayType(const MimeType: string): TMediaSupport; virtual; abstract;
    { MediaSource.isTypeSupported. }
    function IsSourceTypeSupported(const MimeType: string): Boolean; virtual; abstract;
    { A player of Input (which it owns), paused at the start. }
    function CreatePlayer(Input: TMediaInputStream; Notify: TMediaPlayerNotify): TWebMediaPlayer; virtual; abstract;
    function CreateMediaSource: TMediaSourceHandle; virtual; abstract;
    { A player of Source's track buffers (Source is not owned). }
    function CreateSourcePlayer(Source: TMediaSourceHandle; Notify: TMediaPlayerNotify): TWebMediaPlayer;
      virtual; abstract;
  end;

var
  { The registered backend (nil: no media playback). }
  MediaBackend: TWebMediaBackend = nil;

procedure RegisterMediaBackend(Backend: TWebMediaBackend);

{ The ranges in order with overlaps and touching ones joined. }
function NormalizeTimeRanges(const Ranges: TMediaTimeRanges): TMediaTimeRanges;
{ The ranges of both lists that overlap (MSE's buffered of a source). }
function IntersectTimeRanges(const First, Second: TMediaTimeRanges): TMediaTimeRanges;

implementation

uses
  Math;

constructor TWebMediaPlayer.Create(Notify: TMediaPlayerNotify);
begin
  inherited Create;
  FNotify := Notify;
end;

procedure TWebMediaPlayer.Changed;
begin
  if Assigned(FNotify) then
    FNotify(Self);
end;

function TMediaSourceBufferHandle.HighestPresentationStart: Double;
begin
  Result := 0;
end;

function TMediaSourceBufferHandle.EvictCodedFrames(Position: Double; NewBytes: Int64): Boolean;
begin
  Result := True;
end;

procedure RegisterMediaBackend(Backend: TWebMediaBackend);
begin
  MediaBackend := Backend;
end;

function NormalizeTimeRanges(const Ranges: TMediaTimeRanges): TMediaTimeRanges;
var
  Sorted: TMediaTimeRanges;
  Index, Inner, Count: Integer;
  Swap: TMediaTimeRange;
begin
  Sorted := Copy(Ranges);
  { Insertion sort: the lists are short. }
  for Index := 1 to High(Sorted) do
  begin
    Swap := Sorted[Index];
    Inner := Index - 1;
    while (Inner >= 0) and (Sorted[Inner].StartTime > Swap.StartTime) do
    begin
      Sorted[Inner + 1] := Sorted[Inner];
      Dec(Inner);
    end;
    Sorted[Inner + 1] := Swap;
  end;
  Result := nil;
  SetLength(Result, Length(Sorted));
  Count := 0;
  for Index := 0 to High(Sorted) do
  begin
    if Sorted[Index].EndTime <= Sorted[Index].StartTime then
      Continue;
    if (Count > 0) and (Sorted[Index].StartTime <= Result[Count - 1].EndTime) then
    begin
      Result[Count - 1].EndTime := Max(Result[Count - 1].EndTime, Sorted[Index].EndTime);
      Continue;
    end;
    Result[Count] := Sorted[Index];
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function IntersectTimeRanges(const First, Second: TMediaTimeRanges): TMediaTimeRanges;
var
  A, B: TMediaTimeRanges;
  IndexA, IndexB, Count: Integer;
  StartTime, EndTime: Double;
begin
  A := NormalizeTimeRanges(First);
  B := NormalizeTimeRanges(Second);
  Result := nil;
  SetLength(Result, Length(A) + Length(B));
  Count := 0;
  IndexA := 0;
  IndexB := 0;
  while (IndexA < Length(A)) and (IndexB < Length(B)) do
  begin
    StartTime := Max(A[IndexA].StartTime, B[IndexB].StartTime);
    EndTime := Min(A[IndexA].EndTime, B[IndexB].EndTime);
    if EndTime > StartTime then
    begin
      Result[Count].StartTime := StartTime;
      Result[Count].EndTime := EndTime;
      Inc(Count);
    end;
    if A[IndexA].EndTime < B[IndexB].EndTime then
      Inc(IndexA)
    else
      Inc(IndexB);
  end;
  SetLength(Result, Count);
end;

end.
