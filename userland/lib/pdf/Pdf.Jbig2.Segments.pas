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
  JBIG2 segments (ITU-T T.88, 7.2 and 7.4.1): the segment header (its
  number, type, the segments it refers to, the page it belongs to and
  the length of its data) and what a decoded segment leaves for later
  ones: exported symbols, patterns, a Huffman table, an intermediate
  region, retained statistics.

  A segment's data may be of unknown length only for an immediate
  generic region; its end is then found by the end marker and row count
  that close such data (7.2.7).
}
unit Pdf.Jbig2.Segments;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.Huffman;

const
  SegmentSymbolDictionary = 0;
  SegmentIntermediateText = 4;
  SegmentImmediateText = 6;
  SegmentImmediateLosslessText = 7;
  SegmentPatternDictionary = 16;
  SegmentIntermediateHalftone = 20;
  SegmentImmediateHalftone = 22;
  SegmentImmediateLosslessHalftone = 23;
  SegmentIntermediateGeneric = 36;
  SegmentImmediateGeneric = 38;
  SegmentImmediateLosslessGeneric = 39;
  SegmentIntermediateRefinement = 40;
  SegmentImmediateRefinement = 42;
  SegmentImmediateLosslessRefinement = 43;
  SegmentPageInformation = 48;
  SegmentEndOfPage = 49;
  SegmentEndOfStripe = 50;
  SegmentEndOfFile = 51;
  SegmentProfiles = 52;
  SegmentTables = 53;
  SegmentExtension = 62;

  MostReferredSegments = 1 shl 16;
  UnknownLength = High(LongWord);

type
  TJbig2RegionInfo = record
    Width: LongWord;
    Height: LongWord;
    X: LongWord;
    Y: LongWord;
    Combination: TJbig2Combination;
  end;

  TJbig2Segment = record
    Number: LongWord;
    Kind: LongInt;
    Page: LongWord;
    ReferredTo: array of LongWord;
    DataStart: SizeInt;
    DataFinish: SizeInt;
    { The header gave no data length (an immediate generic region whose
      data ends with an end marker and a row count). }
    UnknownDataLength: Boolean;
    { Which stream the data is in (the globals or the page's). }
    Data: PByte;
    { What decoding left. }
    HasSymbols: Boolean;
    Symbols: TJbig2BitmapList;
    HasPatterns: Boolean;
    Patterns: TJbig2BitmapList;
    HasTable: Boolean;
    Table: TJbig2HuffmanTable;
    HasRegion: Boolean;
    Region: TJbig2Bitmap;
    RegionInfo: TJbig2RegionInfo;
    { Retained statistics of a symbol dictionary. }
    GenericContexts: TBytes;
    RefinementContexts: TBytes;
  end;
  PJbig2Segment = ^TJbig2Segment;

{ Reads a segment header from Reader (the data follows it, unless the
  stream keeps headers and data apart). False at the end of the data. }
function ReadSegmentHeader(var Reader: TJbig2Reader; out Segment: TJbig2Segment; out DataLength: LongWord): Boolean;
{ For an immediate generic region of unknown length whose data starts
  at Start: the length up to and including the row count. }
function FindUnknownLength(Data: PByte; Start, Finish: SizeInt): SizeInt;
{ The region segment information field (7.4.1). }
function ReadRegionInfo(var Reader: TJbig2Reader): TJbig2RegionInfo;
function CombinationOf(Value: LongInt): TJbig2Combination;

implementation

function CombinationOf(Value: LongInt): TJbig2Combination;
begin
  case Value of
    0: Result := CombineOr;
    1: Result := CombineAnd;
    2: Result := CombineXor;
    3: Result := CombineXnor;
  else
    Result := CombineReplace;
  end;
end;

function ReadSegmentHeader(var Reader: TJbig2Reader; out Segment: TJbig2Segment; out DataLength: LongWord): Boolean;
var
  Flags, CountByte: Byte;
  Count, Index: LongWord;
  RetainBytes: LongWord;
begin
  Segment := Default(TJbig2Segment);
  DataLength := 0;
  if BytesLeft(Reader) < 11 then
    Exit(False);
  Segment.Number := ReadLongWord(Reader);
  Flags := ReadByte(Reader);
  Segment.Kind := Flags and $3F;
  CountByte := ReadByte(Reader);
  Count := CountByte shr 5;
  if Count = 7 then
  begin
    Dec(Reader.Position);
    Count := ReadLongWord(Reader) and $1FFFFFFF;
    if Count > MostReferredSegments then
      Jbig2Fail('too many referred-to segments');
    RetainBytes := (Count + 8) div 8;
    SkipBytes(Reader, RetainBytes);
  end
  else if Count > 4 then
    Jbig2Fail('bad referred-to segment count');
  SetLength(Segment.ReferredTo, Count);
  Index := 0;
  while Index < Count do
  begin
    if Segment.Number <= 256 then
      Segment.ReferredTo[Index] := ReadByte(Reader)
    else if Segment.Number <= 65536 then
      Segment.ReferredTo[Index] := ReadWord(Reader)
    else
      Segment.ReferredTo[Index] := ReadLongWord(Reader);
    Inc(Index);
  end;
  if (Flags and $40) <> 0 then
    Segment.Page := ReadLongWord(Reader)
  else
    Segment.Page := ReadByte(Reader);
  DataLength := ReadLongWord(Reader);
  Result := True;
end;

function FindUnknownLength(Data: PByte; Start, Finish: SizeInt): SizeInt;
var
  Mmr: Boolean;
  Position: SizeInt;
begin
  { Region information (17 bytes), then the flags. }
  if Finish - Start < 18 then
    Jbig2Fail('data ends early');
  Mmr := (Data[Start + 17] and 1) <> 0;
  Position := Start + 18;
  while Position + 6 <= Finish do
  begin
    if Mmr then
    begin
      if (Data[Position] = 0) and (Data[Position + 1] = 0) then
        Exit(Position + 6 - Start);
    end
    else if (Data[Position] = $FF) and (Data[Position + 1] = $AC) then
      Exit(Position + 6 - Start);
    Inc(Position);
  end;
  Result := Finish - Start;
end;

function ReadRegionInfo(var Reader: TJbig2Reader): TJbig2RegionInfo;
begin
  Result.Width := ReadLongWord(Reader);
  Result.Height := ReadLongWord(Reader);
  Result.X := ReadLongWord(Reader);
  Result.Y := ReadLongWord(Reader);
  Result.Combination := CombinationOf(ReadByte(Reader) and 7);
end;

end.
