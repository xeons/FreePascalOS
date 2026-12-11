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
  A MediaSource's native side while it is attached to a media element:
  its SourceBuffers (WebMedia.SourceBuffers, a segment parser for the
  type each was made for), the duration, endOfStream and the buffered
  ranges (3.1: the intersection of every buffer's, the last ones run
  on to the highest end once ended). A removed SourceBuffer is kept,
  retired, until the source goes, since a player may be reading its
  track buffers.
}
unit WebMedia.MediaSources;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Web.Media.Backend,
  WebMedia.SourceBuffers;

type
  TNativeMediaSource = class(TMediaSourceHandle)
  private
    FShared: TSourceShared;
    FBuffers: TList;
    FRetired: TList;
  public
    constructor Create;
    destructor Destroy; override;
    function AddSourceBuffer(const MimeType: string): TMediaSourceBufferHandle; override;
    procedure RemoveSourceBuffer(Buffer: TMediaSourceBufferHandle); override;
    procedure SetDuration(Seconds: Double); override;
    function Duration: Double; override;
    procedure EndOfStream; override;
    procedure Reopen; override;
    function Buffered: TMediaTimeRanges; override;
    { Under the shared lock. }
    function BufferedLocked: TMediaTimeRanges;
    function BufferCount: Integer;
    function Buffer(Index: Integer): TNativeSourceBuffer;
    property Shared: TSourceShared read FShared;
  end;

implementation

uses
  Math,
  WebMedia.MimeTypes,
  WebMedia.SegmentParsers,
  WebMedia.WebmSegments,
  WebMedia.Mp4Segments;

constructor TNativeMediaSource.Create;
begin
  inherited Create;
  FShared := TSourceShared.Create;
  FBuffers := TList.Create;
  FRetired := TList.Create;
end;

destructor TNativeMediaSource.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FBuffers.Count - 1 do
    TObject(FBuffers[Index]).Free;
  for Index := 0 to FRetired.Count - 1 do
    TObject(FRetired[Index]).Free;
  FBuffers.Free;
  FRetired.Free;
  FShared.Free;
  inherited Destroy;
end;

function TNativeMediaSource.AddSourceBuffer(const MimeType: string): TMediaSourceBufferHandle;
var
  Parsed: TParsedMediaType;
  Parser: TSegmentParser;
  Added: TNativeSourceBuffer;
begin
  Result := nil;
  Parsed := ParseMediaType(MimeType);
  { Without codecs the init segment says which (the decoders then
    refuse what they do not know). }
  if Parsed.HasCodecs and not MediaSourceTypeSupported(MimeType) then
    Exit;
  if Parsed.Container = ContainerWebm then
    Parser := TWebmSegmentParser.Create
  else if Parsed.Container = ContainerMp4 then
    Parser := TMp4SegmentParser.Create
  else
    Exit;
  Added := TNativeSourceBuffer.Create(FShared, Parser, Parsed.IsAudioOnly);
  EnterCriticalSection(FShared.Lock);
  FBuffers.Add(Added);
  LeaveCriticalSection(FShared.Lock);
  FShared.Signal;
  Result := Added;
end;

procedure TNativeMediaSource.RemoveSourceBuffer(Buffer: TMediaSourceBufferHandle);
begin
  EnterCriticalSection(FShared.Lock);
  try
    if FBuffers.IndexOf(Buffer) < 0 then
      Exit;
    FBuffers.Remove(Buffer);
    FRetired.Add(Buffer);
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  TNativeSourceBuffer(Buffer).Retire;
end;

procedure TNativeMediaSource.SetDuration(Seconds: Double);
begin
  EnterCriticalSection(FShared.Lock);
  FShared.Duration := Seconds;
  LeaveCriticalSection(FShared.Lock);
  FShared.Signal;
end;

function TNativeMediaSource.Duration: Double;
begin
  EnterCriticalSection(FShared.Lock);
  Result := FShared.Duration;
  LeaveCriticalSection(FShared.Lock);
end;

{ endOfStream() without an error: the duration becomes the highest end
  of what is buffered, playback ends there. }
procedure TNativeMediaSource.EndOfStream;
var
  Index: Integer;
  Highest: Double;
begin
  EnterCriticalSection(FShared.Lock);
  try
    FShared.Ended := True;
    Highest := 0;
    for Index := 0 to FBuffers.Count - 1 do
      Highest := Max(Highest, TNativeSourceBuffer(FBuffers[Index]).HighestEndSeconds);
    { The duration becomes the highest end time buffered (0 with
      nothing buffered). }
    FShared.Duration := Highest;
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
  FShared.Signal;
end;

procedure TNativeMediaSource.Reopen;
begin
  EnterCriticalSection(FShared.Lock);
  FShared.Ended := False;
  LeaveCriticalSection(FShared.Lock);
  FShared.Signal;
end;

function TNativeMediaSource.BufferedLocked: TMediaTimeRanges;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to FBuffers.Count - 1 do
    if Index = 0 then
      Result := TNativeSourceBuffer(FBuffers[Index]).BufferedLocked(FShared.Ended)
    else
      Result := IntersectTimeRanges(Result, TNativeSourceBuffer(FBuffers[Index]).BufferedLocked(FShared.Ended));
end;

function TNativeMediaSource.Buffered: TMediaTimeRanges;
begin
  EnterCriticalSection(FShared.Lock);
  try
    Result := BufferedLocked;
  finally
    LeaveCriticalSection(FShared.Lock);
  end;
end;

function TNativeMediaSource.BufferCount: Integer;
begin
  Result := FBuffers.Count;
end;

function TNativeMediaSource.Buffer(Index: Integer): TNativeSourceBuffer;
begin
  Result := TNativeSourceBuffer(FBuffers[Index]);
end;

end.
