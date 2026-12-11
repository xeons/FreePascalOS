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
  The WebM byte stream format (W3C's "WebM Byte Stream Format"): an init
  segment is the EBML header, the Segment's header (its size, known or
  not, is passed over) and the Info and Tracks elements; a media segment
  is a Cluster, of known or unknown size (one of unknown size ends at
  the next top-level element). Cues, SeekHead, Tags, Chapters, Void and
  the like are skipped, also as they arrive.

  A cluster's children are taken one whole element at a time: its
  Timestamp is kept, its SimpleBlocks and BlockGroups gathered, and at
  the end of each append (and of the cluster) what was gathered is read
  by libmedia's Matroska demuxer, in a small file of its own (the init
  segment, a cluster of unknown size with the timestamp, the blocks), so
  laces, durations, codec delays and DiscardPadding come out as when a
  file plays.
}
unit WebMedia.WebmSegments;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  WebMedia.SegmentParsers;

type
  TWebmSegmentParser = class(TSegmentParser)
  private
    FEbmlHeader: TBytes;
    FInfo: TBytes;
    FHaveInit: Boolean;
    { The init segment as a file: EBML header, Segment of unknown size,
      Info, Tracks. }
    FPrefix: TBytes;
    FInCluster: Boolean;
    { Where the cluster ends (in Consumed bytes); -1: unknown size. }
    FClusterEnd: Int64;
    FClusterTimestamp: TBytes;
    FBlocks: TBytes;
    FBlocksCount: Integer;
    procedure TakeInit(const TracksElement: TBytes);
    procedure FlushBlocks;
    procedure LeaveCluster;
    procedure AddBlock(Count: Integer);
  protected
    function ParseStep: Boolean; override;
    procedure EndOfInput; override;
    procedure ResetState; override;
  end;

implementation

uses
  Classes,
  Media.Errors,
  Media.Packets,
  Media.Demuxers,
  Media.Matroska;

const
  IdEbml = $1A45DFA3;
  IdSegment = $18538067;
  IdInfo = $1549A966;
  IdTracks = $1654AE6B;
  IdCluster = $1F43B675;
  IdCues = $1C53BB6B;
  IdSeekHead = $114D9B74;
  IdTags = $1254C367;
  IdChapters = $1043A770;
  IdAttachments = $1941A469;
  IdClusterTimestamp = $E7;
  IdSimpleBlock = $A3;
  IdBlockGroup = $A0;
  UnknownSize = -1;
  { A Segment of unknown size: its ID and an 8-byte size of all ones. }
  UnknownSegmentHeader: array[0..11] of Byte = ($18, $53, $80, $67, $01, $FF, $FF, $FF, $FF, $FF, $FF, $FF);
  UnknownClusterHeader: array[0..11] of Byte = ($1F, $43, $B6, $75, $01, $FF, $FF, $FF, $FF, $FF, $FF, $FF);
  { A minimal EBML header (DocType webm) when the stream gave none. }
  DefaultEbmlHeader: array[0..23] of Byte = ($1A, $45, $DF, $A3, $93, $42, $82, $84, $77, $65, $62, $6D,
    $42, $87, $81, $04, $42, $85, $81, $02, $EC, $80, $EC, $80);

function IsTopLevelId(Id: LongWord): Boolean;
begin
  Result := (Id = IdEbml) or (Id = IdSegment) or (Id = IdInfo) or (Id = IdTracks) or (Id = IdCluster) or
    (Id = IdCues) or (Id = IdSeekHead) or (Id = IdTags) or (Id = IdChapters) or (Id = IdAttachments);
end;

{ An element header at Data[0..Count): False when not wholly there. }
function ReadHeader(Data: PByte; Count: Integer; out Id: LongWord; out Size: Int64;
  out HeaderLength: Integer): Boolean;
var
  First: Byte;
  Length, Index: Integer;
  AllOnes: Boolean;
begin
  Result := False;
  Id := 0;
  Size := 0;
  HeaderLength := 0;
  if Count < 1 then
    Exit;
  First := Data[0];
  if First = 0 then
    MediaFail('invalid EBML ID');
  Length := 1;
  while (First and ($80 shr (Length - 1))) = 0 do
    Inc(Length);
  if Length > 4 then
    MediaFail('invalid EBML ID');
  if Count < Length + 1 then
    Exit;
  Id := First;
  for Index := 1 to Length - 1 do
    Id := (Id shl 8) or Data[Index];
  First := Data[Length];
  if First = 0 then
    MediaFail('invalid EBML size');
  HeaderLength := 1;
  while (First and ($80 shr (HeaderLength - 1))) = 0 do
    Inc(HeaderLength);
  if Count < Length + HeaderLength then
    Exit;
  Size := First and ($FF shr HeaderLength);
  AllOnes := Size = ($FF shr HeaderLength);
  for Index := 1 to HeaderLength - 1 do
  begin
    if Data[Length + Index] <> $FF then
      AllOnes := False;
    Size := (Size shl 8) or Data[Length + Index];
  end;
  if AllOnes then
    Size := UnknownSize;
  HeaderLength := Length + HeaderLength;
  Result := True;
end;

function JoinBytes(const Parts: array of TBytes): TBytes;
var
  Index, Total, At: Integer;
begin
  Total := 0;
  for Index := 0 to High(Parts) do
    Inc(Total, Length(Parts[Index]));
  Result := nil;
  SetLength(Result, Total);
  At := 0;
  for Index := 0 to High(Parts) do
    if Length(Parts[Index]) > 0 then
    begin
      Move(Parts[Index][0], Result[At], Length(Parts[Index]));
      Inc(At, Length(Parts[Index]));
    end;
end;

function ArrayBytes(const Source: array of Byte): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Source));
  Move(Source[0], Result[0], Length(Source));
end;

procedure TWebmSegmentParser.ResetState;
begin
  { After abort() a cluster starts again from its header. }
  FInCluster := False;
  FBlocks := nil;
  FBlocksCount := 0;
  FClusterTimestamp := nil;
end;

{ Opens the init segment as a file: its tracks become the parser's. }
procedure TWebmSegmentParser.TakeInit(const TracksElement: TBytes);
var
  Stream: TBytesStream;
  Demuxer: TMatroskaDemuxer;
  Index: Integer;
  Header: TBytes;
begin
  Header := FEbmlHeader;
  if Header = nil then
    Header := ArrayBytes(DefaultEbmlHeader);
  FPrefix := JoinBytes([Header, ArrayBytes(UnknownSegmentHeader), FInfo, TracksElement]);
  Stream := TBytesStream.Create(FPrefix);
  Demuxer := TMatroskaDemuxer.Create(Stream, True);
  try
    Demuxer.Open;
    BeginInitTracks;
    for Index := 0 to Demuxer.TrackCount - 1 do
      TakeInitTrack(Demuxer.Tracks[Index]);
    EndInitTracks;
    InitDuration := Demuxer.Duration;
  finally
    Demuxer.Free;
  end;
  FHaveInit := True;
end;

procedure TWebmSegmentParser.AddBlock(Count: Integer);
begin
  if FBlocksCount + Count > Length(FBlocks) then
    SetLength(FBlocks, FBlocksCount + Count + (FBlocksCount + Count) div 2);
  Move(Pending^, FBlocks[FBlocksCount], Count);
  Inc(FBlocksCount, Count);
end;

{ The blocks gathered, read as a cluster of a file. }
procedure TWebmSegmentParser.FlushBlocks;
var
  Stream: TBytesStream;
  Demuxer: TMatroskaDemuxer;
  Packet: TMediaPacket;
begin
  if FBlocksCount = 0 then
    Exit;
  Stream := TBytesStream.Create(JoinBytes([FPrefix, ArrayBytes(UnknownClusterHeader), FClusterTimestamp,
    Copy(FBlocks, 0, FBlocksCount)]));
  FBlocksCount := 0;
  Demuxer := TMatroskaDemuxer.Create(Stream, True);
  try
    Demuxer.Open;
    while Demuxer.ReadPacket(Packet) do
      if Packet.TrackIndex < TrackCount then
        AddPacket(Tracks[Packet.TrackIndex], Packet);
  finally
    Demuxer.Free;
  end;
  if Length(FBlocks) > 4 * 1024 * 1024 then
    FBlocks := nil;
end;

procedure TWebmSegmentParser.LeaveCluster;
begin
  FlushBlocks;
  FInCluster := False;
  FClusterTimestamp := nil;
end;

procedure TWebmSegmentParser.EndOfInput;
begin
  FlushBlocks;
end;

function TWebmSegmentParser.ParseStep: Boolean;
var
  Id: LongWord;
  Size, Whole: Int64;
  HeaderLength: Integer;
begin
  Result := False;
  if FInCluster and (FClusterEnd >= 0) and (Consumed >= FClusterEnd) then
    LeaveCluster;
  if not ReadHeader(Pending, PendingCount, Id, Size, HeaderLength) then
    Exit;
  if FInCluster and IsTopLevelId(Id) then
  begin
    LeaveCluster;
    Exit(True);
  end;
  if (Id = IdSegment) and not FInCluster then
  begin
    { Entered whatever its size: its children follow at this level. }
    Consume(HeaderLength);
    Exit(True);
  end;
  if Id = IdCluster then
  begin
    if not FHaveInit then
      MediaFail('a media segment before the init segment');
    Consume(HeaderLength);
    FInCluster := True;
    FClusterTimestamp := nil;
    if Size = UnknownSize then
      FClusterEnd := -1
    else
      FClusterEnd := Consumed + Size;
    Exit(True);
  end;
  if Size = UnknownSize then
    MediaFail('an element of unknown size');
  Whole := HeaderLength + Size;
  if FInCluster and (FClusterEnd >= 0) and (Consumed + Whole > FClusterEnd) then
    MediaFail('an element runs past its cluster');
  { Skipped elements need not be there whole. }
  if not FInCluster and not ((Id = IdEbml) or (Id = IdInfo) or (Id = IdTracks)) then
  begin
    Consume(HeaderLength);
    SkipBytes(Size);
    Exit(True);
  end;
  if FInCluster and not ((Id = IdClusterTimestamp) or (Id = IdSimpleBlock) or (Id = IdBlockGroup)) then
  begin
    Consume(HeaderLength);
    SkipBytes(Size);
    Exit(True);
  end;
  if PendingCount < Whole then
    Exit;
  case Id of
    IdEbml: FEbmlHeader := PendingBytes(0, Whole);
    IdInfo: FInfo := PendingBytes(0, Whole);
    IdTracks: TakeInit(PendingBytes(0, Whole));
    IdClusterTimestamp:
      begin
        FlushBlocks;
        FClusterTimestamp := PendingBytes(0, Whole);
      end;
    IdSimpleBlock, IdBlockGroup: AddBlock(Whole);
  end;
  Consume(Whole);
  Result := True;
end;

end.
