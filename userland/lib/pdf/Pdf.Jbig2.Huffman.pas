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
  Huffman tables of JBIG2 (ITU-T T.88, Annex B): each table line is a
  prefix code followed by RANGELEN bits of offset into a range of
  values; a table may have a lower range line (values counting down
  from its low end), an upper range line and an out-of-band line.

  Codes are assigned from the prefix lengths by the canonical procedure
  of B.3, which assigns the codes of one length consecutively in line
  order; decoding therefore needs, for each length, its first code and
  its lines in order. The fifteen standard tables (B.5) are kept as
  their lines; tables in code table segments (B.2) are parsed. Symbol
  ID tables of text regions are tables too: one line a symbol, with no
  range bits, the value being the symbol's index.
}
unit Pdf.Jbig2.Huffman;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers;

type
  TJbig2LineKind = (LineNormal, LineLower, LineUpper, LineOutOfBand);

  TJbig2HuffmanLine = record
    PrefixLength: LongInt;
    RangeLength: LongInt;
    RangeLow: Int64;
    Kind: TJbig2LineKind;
  end;

  TJbig2HuffmanTable = record
    Lines: array of TJbig2HuffmanLine;
    { For each prefix length: the first code and where its lines start
      in Order (the indexes of the lines sorted by length, stably). }
    FirstCode: array[0..32] of Int64;
    FirstOrder: array[0..33] of LongInt;
    Order: array of LongInt;
    Ready: Boolean;
  end;

const
  MostPrefixLength = 32;
  MostTableLines = 1 shl 20;

{ Assigns the codes (B.3); EJbig2Error for a prefix longer than 32 bits. }
procedure PrepareHuffmanTable(var Table: TJbig2HuffmanTable);
{ Standard table B.Number (1 to 15). }
function StandardHuffmanTable(Number: LongInt): TJbig2HuffmanTable;
{ The table in a code table segment's data (B.2). }
function ParseHuffmanTable(Data: PByte; Start, Finish: SizeInt): TJbig2HuffmanTable;
{ Decodes a value; False if it is the out-of-band value. }
function DecodeHuffman(var Reader: TJbig2BitReader; constref Table: TJbig2HuffmanTable; out Value: Int64): Boolean;
{ A value that may not be out of band. }
function DecodeHuffmanValue(var Reader: TJbig2BitReader; constref Table: TJbig2HuffmanTable): Int64;

implementation

type
  TStandardLine = record
    PrefixLength: Byte;
    RangeLength: Byte;
    RangeLow: LongInt;
    Kind: TJbig2LineKind;
  end;

const
  N = LineNormal;
  L = LineLower;
  U = LineUpper;
  O = LineOutOfBand;

  { All the standard tables' lines, one table after another, each in the
    order B.3 assigns codes in: normal lines, lower, upper, out-of-band. }
  StandardLines: array[0..183] of TStandardLine = (
    { B.1 }
    (PrefixLength: 1; RangeLength: 4; RangeLow: 0; Kind: N), (PrefixLength: 2; RangeLength: 8; RangeLow: 16; Kind: N),
    (PrefixLength: 3; RangeLength: 16; RangeLow: 272; Kind: N), (PrefixLength: 3; RangeLength: 32; RangeLow: 65808; Kind: U),
    { B.2 }
    (PrefixLength: 1; RangeLength: 0; RangeLow: 0; Kind: N), (PrefixLength: 2; RangeLength: 0; RangeLow: 1; Kind: N),
    (PrefixLength: 3; RangeLength: 0; RangeLow: 2; Kind: N), (PrefixLength: 4; RangeLength: 3; RangeLow: 3; Kind: N),
    (PrefixLength: 5; RangeLength: 6; RangeLow: 11; Kind: N), (PrefixLength: 6; RangeLength: 32; RangeLow: 75; Kind: U),
    (PrefixLength: 6; RangeLength: 0; RangeLow: 0; Kind: O),
    { B.3 }
    (PrefixLength: 8; RangeLength: 8; RangeLow: -256; Kind: N), (PrefixLength: 1; RangeLength: 0; RangeLow: 0; Kind: N),
    (PrefixLength: 2; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 3; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 4; RangeLength: 3; RangeLow: 3; Kind: N), (PrefixLength: 5; RangeLength: 6; RangeLow: 11; Kind: N),
    (PrefixLength: 8; RangeLength: 32; RangeLow: -257; Kind: L), (PrefixLength: 7; RangeLength: 32; RangeLow: 75; Kind: U),
    (PrefixLength: 6; RangeLength: 0; RangeLow: 0; Kind: O),
    { B.4 }
    (PrefixLength: 1; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 2; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 3; RangeLength: 0; RangeLow: 3; Kind: N), (PrefixLength: 4; RangeLength: 3; RangeLow: 4; Kind: N),
    (PrefixLength: 5; RangeLength: 6; RangeLow: 12; Kind: N), (PrefixLength: 5; RangeLength: 32; RangeLow: 76; Kind: U),
    { B.5 }
    (PrefixLength: 7; RangeLength: 8; RangeLow: -255; Kind: N), (PrefixLength: 1; RangeLength: 0; RangeLow: 1; Kind: N),
    (PrefixLength: 2; RangeLength: 0; RangeLow: 2; Kind: N), (PrefixLength: 3; RangeLength: 0; RangeLow: 3; Kind: N),
    (PrefixLength: 4; RangeLength: 3; RangeLow: 4; Kind: N), (PrefixLength: 5; RangeLength: 6; RangeLow: 12; Kind: N),
    (PrefixLength: 7; RangeLength: 32; RangeLow: -256; Kind: L), (PrefixLength: 6; RangeLength: 32; RangeLow: 76; Kind: U),
    { B.6 }
    (PrefixLength: 5; RangeLength: 10; RangeLow: -2048; Kind: N), (PrefixLength: 4; RangeLength: 9; RangeLow: -1024; Kind: N),
    (PrefixLength: 4; RangeLength: 8; RangeLow: -512; Kind: N), (PrefixLength: 4; RangeLength: 7; RangeLow: -256; Kind: N),
    (PrefixLength: 5; RangeLength: 6; RangeLow: -128; Kind: N), (PrefixLength: 5; RangeLength: 5; RangeLow: -64; Kind: N),
    (PrefixLength: 4; RangeLength: 5; RangeLow: -32; Kind: N), (PrefixLength: 2; RangeLength: 7; RangeLow: 0; Kind: N),
    (PrefixLength: 3; RangeLength: 7; RangeLow: 128; Kind: N), (PrefixLength: 3; RangeLength: 8; RangeLow: 256; Kind: N),
    (PrefixLength: 4; RangeLength: 9; RangeLow: 512; Kind: N), (PrefixLength: 4; RangeLength: 10; RangeLow: 1024; Kind: N),
    (PrefixLength: 6; RangeLength: 32; RangeLow: -2049; Kind: L), (PrefixLength: 6; RangeLength: 32; RangeLow: 2048; Kind: U),
    { B.7 }
    (PrefixLength: 4; RangeLength: 9; RangeLow: -1024; Kind: N), (PrefixLength: 3; RangeLength: 8; RangeLow: -512; Kind: N),
    (PrefixLength: 4; RangeLength: 7; RangeLow: -256; Kind: N), (PrefixLength: 5; RangeLength: 6; RangeLow: -128; Kind: N),
    (PrefixLength: 5; RangeLength: 5; RangeLow: -64; Kind: N), (PrefixLength: 4; RangeLength: 5; RangeLow: -32; Kind: N),
    (PrefixLength: 4; RangeLength: 5; RangeLow: 0; Kind: N), (PrefixLength: 5; RangeLength: 5; RangeLow: 32; Kind: N),
    (PrefixLength: 5; RangeLength: 6; RangeLow: 64; Kind: N), (PrefixLength: 4; RangeLength: 7; RangeLow: 128; Kind: N),
    (PrefixLength: 3; RangeLength: 8; RangeLow: 256; Kind: N), (PrefixLength: 3; RangeLength: 9; RangeLow: 512; Kind: N),
    (PrefixLength: 3; RangeLength: 10; RangeLow: 1024; Kind: N),
    (PrefixLength: 5; RangeLength: 32; RangeLow: -1025; Kind: L), (PrefixLength: 5; RangeLength: 32; RangeLow: 2048; Kind: U),
    { B.8 }
    (PrefixLength: 8; RangeLength: 3; RangeLow: -15; Kind: N), (PrefixLength: 9; RangeLength: 1; RangeLow: -7; Kind: N),
    (PrefixLength: 8; RangeLength: 1; RangeLow: -5; Kind: N), (PrefixLength: 9; RangeLength: 0; RangeLow: -3; Kind: N),
    (PrefixLength: 7; RangeLength: 0; RangeLow: -2; Kind: N), (PrefixLength: 4; RangeLength: 0; RangeLow: -1; Kind: N),
    (PrefixLength: 2; RangeLength: 1; RangeLow: 0; Kind: N), (PrefixLength: 5; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 6; RangeLength: 0; RangeLow: 3; Kind: N), (PrefixLength: 3; RangeLength: 4; RangeLow: 4; Kind: N),
    (PrefixLength: 6; RangeLength: 1; RangeLow: 20; Kind: N), (PrefixLength: 4; RangeLength: 4; RangeLow: 22; Kind: N),
    (PrefixLength: 4; RangeLength: 5; RangeLow: 38; Kind: N), (PrefixLength: 5; RangeLength: 6; RangeLow: 70; Kind: N),
    (PrefixLength: 5; RangeLength: 7; RangeLow: 134; Kind: N), (PrefixLength: 6; RangeLength: 7; RangeLow: 262; Kind: N),
    (PrefixLength: 7; RangeLength: 8; RangeLow: 390; Kind: N), (PrefixLength: 6; RangeLength: 10; RangeLow: 646; Kind: N),
    (PrefixLength: 9; RangeLength: 32; RangeLow: -16; Kind: L), (PrefixLength: 9; RangeLength: 32; RangeLow: 1670; Kind: U),
    (PrefixLength: 2; RangeLength: 0; RangeLow: 0; Kind: O),
    { B.9 }
    (PrefixLength: 8; RangeLength: 4; RangeLow: -31; Kind: N), (PrefixLength: 9; RangeLength: 2; RangeLow: -15; Kind: N),
    (PrefixLength: 8; RangeLength: 2; RangeLow: -11; Kind: N), (PrefixLength: 9; RangeLength: 1; RangeLow: -7; Kind: N),
    (PrefixLength: 7; RangeLength: 1; RangeLow: -5; Kind: N), (PrefixLength: 4; RangeLength: 1; RangeLow: -3; Kind: N),
    (PrefixLength: 3; RangeLength: 1; RangeLow: -1; Kind: N), (PrefixLength: 3; RangeLength: 1; RangeLow: 1; Kind: N),
    (PrefixLength: 5; RangeLength: 1; RangeLow: 3; Kind: N), (PrefixLength: 6; RangeLength: 1; RangeLow: 5; Kind: N),
    (PrefixLength: 3; RangeLength: 5; RangeLow: 7; Kind: N), (PrefixLength: 6; RangeLength: 2; RangeLow: 39; Kind: N),
    (PrefixLength: 4; RangeLength: 5; RangeLow: 43; Kind: N), (PrefixLength: 4; RangeLength: 6; RangeLow: 75; Kind: N),
    (PrefixLength: 5; RangeLength: 7; RangeLow: 139; Kind: N), (PrefixLength: 5; RangeLength: 8; RangeLow: 267; Kind: N),
    (PrefixLength: 6; RangeLength: 8; RangeLow: 523; Kind: N), (PrefixLength: 7; RangeLength: 9; RangeLow: 779; Kind: N),
    (PrefixLength: 6; RangeLength: 11; RangeLow: 1291; Kind: N),
    (PrefixLength: 9; RangeLength: 32; RangeLow: -32; Kind: L), (PrefixLength: 9; RangeLength: 32; RangeLow: 3339; Kind: U),
    (PrefixLength: 2; RangeLength: 0; RangeLow: 0; Kind: O),
    { B.10 }
    (PrefixLength: 7; RangeLength: 4; RangeLow: -21; Kind: N), (PrefixLength: 8; RangeLength: 0; RangeLow: -5; Kind: N),
    (PrefixLength: 7; RangeLength: 0; RangeLow: -4; Kind: N), (PrefixLength: 5; RangeLength: 0; RangeLow: -3; Kind: N),
    (PrefixLength: 2; RangeLength: 2; RangeLow: -2; Kind: N), (PrefixLength: 5; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 6; RangeLength: 0; RangeLow: 3; Kind: N), (PrefixLength: 7; RangeLength: 0; RangeLow: 4; Kind: N),
    (PrefixLength: 8; RangeLength: 0; RangeLow: 5; Kind: N), (PrefixLength: 2; RangeLength: 6; RangeLow: 6; Kind: N),
    (PrefixLength: 5; RangeLength: 5; RangeLow: 70; Kind: N), (PrefixLength: 6; RangeLength: 5; RangeLow: 102; Kind: N),
    (PrefixLength: 6; RangeLength: 6; RangeLow: 134; Kind: N), (PrefixLength: 6; RangeLength: 7; RangeLow: 198; Kind: N),
    (PrefixLength: 6; RangeLength: 8; RangeLow: 326; Kind: N), (PrefixLength: 6; RangeLength: 9; RangeLow: 582; Kind: N),
    (PrefixLength: 6; RangeLength: 10; RangeLow: 1094; Kind: N), (PrefixLength: 7; RangeLength: 11; RangeLow: 2118; Kind: N),
    (PrefixLength: 8; RangeLength: 32; RangeLow: -22; Kind: L), (PrefixLength: 8; RangeLength: 32; RangeLow: 4166; Kind: U),
    (PrefixLength: 2; RangeLength: 0; RangeLow: 0; Kind: O),
    { B.11 }
    (PrefixLength: 1; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 2; RangeLength: 1; RangeLow: 2; Kind: N),
    (PrefixLength: 4; RangeLength: 0; RangeLow: 4; Kind: N), (PrefixLength: 4; RangeLength: 1; RangeLow: 5; Kind: N),
    (PrefixLength: 5; RangeLength: 1; RangeLow: 7; Kind: N), (PrefixLength: 5; RangeLength: 2; RangeLow: 9; Kind: N),
    (PrefixLength: 6; RangeLength: 2; RangeLow: 13; Kind: N), (PrefixLength: 7; RangeLength: 2; RangeLow: 17; Kind: N),
    (PrefixLength: 7; RangeLength: 3; RangeLow: 21; Kind: N), (PrefixLength: 7; RangeLength: 4; RangeLow: 29; Kind: N),
    (PrefixLength: 7; RangeLength: 5; RangeLow: 45; Kind: N), (PrefixLength: 7; RangeLength: 6; RangeLow: 77; Kind: N),
    (PrefixLength: 7; RangeLength: 32; RangeLow: 141; Kind: U),
    { B.12 }
    (PrefixLength: 1; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 2; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 3; RangeLength: 1; RangeLow: 3; Kind: N), (PrefixLength: 5; RangeLength: 0; RangeLow: 5; Kind: N),
    (PrefixLength: 5; RangeLength: 1; RangeLow: 6; Kind: N), (PrefixLength: 6; RangeLength: 1; RangeLow: 8; Kind: N),
    (PrefixLength: 7; RangeLength: 0; RangeLow: 10; Kind: N), (PrefixLength: 7; RangeLength: 1; RangeLow: 11; Kind: N),
    (PrefixLength: 7; RangeLength: 2; RangeLow: 13; Kind: N), (PrefixLength: 7; RangeLength: 3; RangeLow: 17; Kind: N),
    (PrefixLength: 7; RangeLength: 4; RangeLow: 25; Kind: N), (PrefixLength: 8; RangeLength: 5; RangeLow: 41; Kind: N),
    (PrefixLength: 8; RangeLength: 32; RangeLow: 73; Kind: U),
    { B.13 }
    (PrefixLength: 1; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 3; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 4; RangeLength: 0; RangeLow: 3; Kind: N), (PrefixLength: 5; RangeLength: 0; RangeLow: 4; Kind: N),
    (PrefixLength: 4; RangeLength: 1; RangeLow: 5; Kind: N), (PrefixLength: 3; RangeLength: 3; RangeLow: 7; Kind: N),
    (PrefixLength: 6; RangeLength: 1; RangeLow: 15; Kind: N), (PrefixLength: 6; RangeLength: 2; RangeLow: 17; Kind: N),
    (PrefixLength: 6; RangeLength: 3; RangeLow: 21; Kind: N), (PrefixLength: 6; RangeLength: 4; RangeLow: 29; Kind: N),
    (PrefixLength: 6; RangeLength: 5; RangeLow: 45; Kind: N), (PrefixLength: 7; RangeLength: 6; RangeLow: 77; Kind: N),
    (PrefixLength: 7; RangeLength: 32; RangeLow: 141; Kind: U),
    { B.14 }
    (PrefixLength: 3; RangeLength: 0; RangeLow: -2; Kind: N), (PrefixLength: 3; RangeLength: 0; RangeLow: -1; Kind: N),
    (PrefixLength: 1; RangeLength: 0; RangeLow: 0; Kind: N), (PrefixLength: 3; RangeLength: 0; RangeLow: 1; Kind: N),
    (PrefixLength: 3; RangeLength: 0; RangeLow: 2; Kind: N),
    { B.15 }
    (PrefixLength: 7; RangeLength: 4; RangeLow: -24; Kind: N), (PrefixLength: 6; RangeLength: 2; RangeLow: -8; Kind: N),
    (PrefixLength: 5; RangeLength: 1; RangeLow: -4; Kind: N), (PrefixLength: 4; RangeLength: 0; RangeLow: -2; Kind: N),
    (PrefixLength: 3; RangeLength: 0; RangeLow: -1; Kind: N), (PrefixLength: 1; RangeLength: 0; RangeLow: 0; Kind: N),
    (PrefixLength: 3; RangeLength: 0; RangeLow: 1; Kind: N), (PrefixLength: 4; RangeLength: 0; RangeLow: 2; Kind: N),
    (PrefixLength: 5; RangeLength: 1; RangeLow: 3; Kind: N), (PrefixLength: 6; RangeLength: 2; RangeLow: 5; Kind: N),
    (PrefixLength: 7; RangeLength: 4; RangeLow: 9; Kind: N),
    (PrefixLength: 7; RangeLength: 32; RangeLow: -25; Kind: L), (PrefixLength: 7; RangeLength: 32; RangeLow: 25; Kind: U));

  { Where each standard table's lines start in StandardLines. }
  StandardStarts: array[1..16] of LongInt = (0, 4, 11, 20, 26, 34, 48, 63, 84, 106, 127, 140, 153, 166, 171, 184);

var
  StandardTables: array[1..15] of TJbig2HuffmanTable;

procedure PrepareHuffmanTable(var Table: TJbig2HuffmanTable);
var
  Counts, Cursors: array[0..MostPrefixLength] of LongInt;
  Index, Length_: LongInt;
  Code: Int64;
begin
  FillChar(Counts, SizeOf(Counts), 0);
  for Index := 0 to High(Table.Lines) do
  begin
    Length_ := Table.Lines[Index].PrefixLength;
    if (Length_ < 0) or (Length_ > MostPrefixLength) or (Table.Lines[Index].RangeLength < 0) or
      (Table.Lines[Index].RangeLength > 32) then
      Jbig2Fail('bad Huffman table');
    Inc(Counts[Length_]);
  end;
  { Lines of length 0 have no code. }
  Counts[0] := 0;
  Table.FirstOrder[0] := 0;
  Table.FirstOrder[1] := 0;
  for Length_ := 1 to MostPrefixLength do
    Table.FirstOrder[Length_ + 1] := Table.FirstOrder[Length_] + Counts[Length_];
  Table.Order := nil;
  SetLength(Table.Order, Table.FirstOrder[MostPrefixLength + 1]);
  for Length_ := 0 to MostPrefixLength do
    Cursors[Length_] := Table.FirstOrder[Length_];
  for Index := 0 to High(Table.Lines) do
  begin
    Length_ := Table.Lines[Index].PrefixLength;
    if Length_ > 0 then
    begin
      Table.Order[Cursors[Length_]] := Index;
      Inc(Cursors[Length_]);
    end;
  end;
  Code := 0;
  Table.FirstCode[0] := 0;
  for Length_ := 1 to MostPrefixLength do
  begin
    Code := (Code + Counts[Length_ - 1]) * 2;
    { Past 2^33 no code of this length can be read anyway. }
    if Code > (Int64(1) shl 34) then
      Code := Int64(1) shl 34;
    Table.FirstCode[Length_] := Code;
  end;
  Table.Ready := True;
end;

function StandardHuffmanTable(Number: LongInt): TJbig2HuffmanTable;
begin
  if (Number < 1) or (Number > 15) then
    Jbig2Fail('no such standard table');
  Result := StandardTables[Number];
end;

procedure MakeStandardTables;
var
  Number, Index: LongInt;
  Table: TJbig2HuffmanTable;
begin
  for Number := 1 to 15 do
  begin
    Table := Default(TJbig2HuffmanTable);
    SetLength(Table.Lines, StandardStarts[Number + 1] - StandardStarts[Number]);
    for Index := 0 to High(Table.Lines) do
    begin
      Table.Lines[Index].PrefixLength := StandardLines[StandardStarts[Number] + Index].PrefixLength;
      Table.Lines[Index].RangeLength := StandardLines[StandardStarts[Number] + Index].RangeLength;
      Table.Lines[Index].RangeLow := StandardLines[StandardStarts[Number] + Index].RangeLow;
      Table.Lines[Index].Kind := StandardLines[StandardStarts[Number] + Index].Kind;
    end;
    PrepareHuffmanTable(Table);
    StandardTables[Number] := Table;
  end;
end;

function ParseHuffmanTable(Data: PByte; Start, Finish: SizeInt): TJbig2HuffmanTable;
var
  Reader: TJbig2Reader;
  Bits: TJbig2BitReader;
  Flags: Byte;
  HasOutOfBand: Boolean;
  PrefixBits, RangeBits, Count: LongInt;
  Low, High_, Current: Int64;

  procedure AddLine(PrefixLength, RangeLength: LongInt; RangeLow: Int64; Kind: TJbig2LineKind);
  begin
    if Count >= MostTableLines then
      Jbig2Fail('Huffman table too large');
    if Count > System.High(Result.Lines) then
      SetLength(Result.Lines, Count * 2 + 8);
    Result.Lines[Count].PrefixLength := PrefixLength;
    Result.Lines[Count].RangeLength := RangeLength;
    Result.Lines[Count].RangeLow := RangeLow;
    Result.Lines[Count].Kind := Kind;
    Inc(Count);
  end;

var
  PrefixLength, RangeLength: LongInt;
begin
  Result := Default(TJbig2HuffmanTable);
  StartReader(Reader, Data, Start, Finish);
  Flags := ReadByte(Reader);
  HasOutOfBand := (Flags and 1) <> 0;
  PrefixBits := ((Flags shr 1) and 7) + 1;
  RangeBits := ((Flags shr 4) and 7) + 1;
  Low := ReadLongInt(Reader);
  High_ := ReadLongInt(Reader);
  if Low >= High_ then
    Jbig2Fail('bad Huffman table range');
  StartBitReader(Bits, Data, Reader.Position, Finish);
  Count := 0;
  Current := Low;
  repeat
    PrefixLength := ReadBits(Bits, PrefixBits);
    RangeLength := ReadBits(Bits, RangeBits);
    if RangeLength > 32 then
      Jbig2Fail('bad Huffman table line');
    AddLine(PrefixLength, RangeLength, Current, LineNormal);
    Current := Current + (Int64(1) shl RangeLength);
  until Current >= High_;
  AddLine(ReadBits(Bits, PrefixBits), 32, Low - 1, LineLower);
  AddLine(ReadBits(Bits, PrefixBits), 32, High_, LineUpper);
  if HasOutOfBand then
    AddLine(ReadBits(Bits, PrefixBits), 0, 0, LineOutOfBand);
  SetLength(Result.Lines, Count);
  PrepareHuffmanTable(Result);
end;

function DecodeHuffman(var Reader: TJbig2BitReader; constref Table: TJbig2HuffmanTable; out Value: Int64): Boolean;
var
  Code, Offset: Int64;
  Length_, Index: LongInt;
  Line: ^TJbig2HuffmanLine;
begin
  if not Table.Ready then
    Jbig2Fail('missing Huffman table');
  Code := 0;
  for Length_ := 1 to MostPrefixLength do
  begin
    Code := (Code shl 1) or ReadBit(Reader);
    Index := Table.FirstOrder[Length_ + 1] - Table.FirstOrder[Length_];
    if (Index > 0) and (Code >= Table.FirstCode[Length_]) and (Code - Table.FirstCode[Length_] < Index) then
    begin
      Line := @Table.Lines[Table.Order[Table.FirstOrder[Length_] + (Code - Table.FirstCode[Length_])]];
      if Line^.Kind = LineOutOfBand then
      begin
        Value := 0;
        Exit(False);
      end;
      Offset := ReadBits(Reader, Line^.RangeLength);
      if Line^.Kind = LineLower then
        Value := Line^.RangeLow - Offset
      else
        Value := Line^.RangeLow + Offset;
      Exit(True);
    end;
  end;
  Jbig2Fail('bad Huffman code');
  Result := False;
end;

function DecodeHuffmanValue(var Reader: TJbig2BitReader; constref Table: TJbig2HuffmanTable): Int64;
begin
  if not DecodeHuffman(Reader, Table, Result) then
    Jbig2Fail('unexpected out-of-band value');
end;

initialization
  MakeStandardTables;
end.
