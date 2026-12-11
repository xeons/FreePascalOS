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
  TrueType character maps as PDF files need them (OpenType
  specification, cmap; ISO 32000-1, 9.6.6.4): one subtable picked by
  platform and encoding, each code looked up in place.

  libfont's Font.CharacterMaps reads a whole Unicode map and refuses a
  broken one, as a system font should be; the subset fonts embedded in
  PDF files have Macintosh and symbol maps, lengths that are wrong,
  segments out of order. Here a subtable is used as far as it can be
  read: its declared length is ignored (the cmap table bounds every
  read), segments are searched in order and then one by one if they
  are not sorted, and a read that falls outside gives no glyph rather
  than refusing the map.

  Formats: 0 (bytes), 2 (high-byte mapping, for 1- and 2-byte codes), 4
  (segments), 6 (a trimmed table), 10 (a trimmed table of 32-bit
  codes), 12 (groups of consecutive glyphs) and 13 (groups of one glyph).
}
unit Pdf.TrueTypeCharacterMaps;

{$mode objfpc}
{$H+}

interface

uses
  Font.FontData;

type
  TCharacterMapSubtable = record
    Table: TFontTable;
    Format: LongWord;
    Present: Boolean;
    { Format 4: whether the end codes rise (a binary search works). }
    SegmentsSorted: Boolean;
  end;

{ The subtable for a platform and encoding (EncodingId -1: any), the
  first of them that has a format read here; Present False if none. }
function FindCharacterMapSubtable(const Cmap: TFontTable; PlatformId, EncodingId: LongInt): TCharacterMapSubtable;
{ The glyph Subtable gives Code; 0 if none. }
function LookUpCharacter(const Subtable: TCharacterMapSubtable; Code: LongWord): LongWord;

implementation

const
  MaximumSubtables = 256;
  MaximumGroups = 1 shl 20;

function IsKnownFormat(Format: LongWord): Boolean;
begin
  Result := Format in [0, 2, 4, 6, 10, 12, 13];
end;

function SubtableFormat(const Part: TFontTable): LongWord;
begin
  Result := $FFFF;
  if Has(Part, 0, 2) then
    Result := ReadUnsigned16(Part, 0);
end;

function CheckSegmentOrder(const Part: TFontTable): Boolean;
var
  SegmentCount: LongWord;
  Segment: LongWord;
  Previous: LongInt;
  EndCode: LongWord;
begin
  Result := False;
  if not Has(Part, 6, 2) then
    Exit;
  SegmentCount := ReadUnsigned16(Part, 6) div 2;
  if not Has(Part, 14, 2 * QWord(SegmentCount)) then
    Exit;
  Previous := -1;
  for Segment := 1 to SegmentCount do
  begin
    EndCode := ReadUnsigned16(Part, 14 + 2 * QWord(Segment - 1));
    if LongInt(EndCode) <= Previous then
      Exit;
    Previous := EndCode;
  end;
  Result := True;
end;

function FindCharacterMapSubtable(const Cmap: TFontTable; PlatformId, EncodingId: LongInt): TCharacterMapSubtable;
var
  Count: LongWord;
  Index: LongWord;
  Entry: QWord;
  Part: TFontTable;
begin
  Result.Table := MissingTable;
  Result.Format := 0;
  Result.Present := False;
  Result.SegmentsSorted := False;
  if not Has(Cmap, 0, 4) then
    Exit;
  Count := ReadUnsigned16(Cmap, 2);
  if Count > MaximumSubtables then
    Count := MaximumSubtables;
  for Index := 1 to Count do
  begin
    Entry := 4 + 8 * QWord(Index - 1);
    if not Has(Cmap, Entry, 8) then
      Exit;
    if (LongInt(ReadUnsigned16(Cmap, Entry)) <> PlatformId) or
       ((EncodingId >= 0) and (LongInt(ReadUnsigned16(Cmap, Entry + 2)) <> EncodingId)) then
      Continue;
    Part := TablePart(Cmap, ReadUnsigned32(Cmap, Entry + 4));
    if not IsKnownFormat(SubtableFormat(Part)) then
      Continue;
    Result.Table := Part;
    Result.Format := SubtableFormat(Part);
    Result.Present := True;
    if Result.Format = 4 then
      Result.SegmentsSorted := CheckSegmentOrder(Part);
    Exit;
  end;
end;

function LookUpFormat0(const Part: TFontTable; Code: LongWord): LongWord;
begin
  Result := 0;
  if (Code < 256) and Has(Part, 6 + QWord(Code), 1) then
    Result := ReadByte(Part, 6 + QWord(Code));
end;

{ Format 2: a high byte whose subheader key is 0 is a code of one byte
  (subheader 0); otherwise its subheader maps the low byte of a
  two-byte code. }
function LookUpFormat2(const Part: TFontTable; Code: LongWord): LongWord;
var
  HighByte: LongWord;
  LowByte: LongWord;
  Key: LongWord;
  Header: QWord;
  FirstCode: LongWord;
  EntryCount: LongWord;
  Delta: LongInt;
  Address: QWord;
begin
  Result := 0;
  if Code > $FFFF then
    Exit;
  if Code < 256 then
  begin
    HighByte := Code;
    if not Has(Part, 6 + 2 * QWord(HighByte), 2) or (ReadUnsigned16(Part, 6 + 2 * QWord(HighByte)) <> 0) then
      Exit;
    Key := 0;
    LowByte := Code;
  end
  else
  begin
    HighByte := Code shr 8;
    LowByte := Code and $FF;
    if not Has(Part, 6 + 2 * QWord(HighByte), 2) then
      Exit;
    Key := ReadUnsigned16(Part, 6 + 2 * QWord(HighByte)) div 8;
    if Key = 0 then
      Exit;
  end;
  Header := 6 + 512 + 8 * QWord(Key);
  if not Has(Part, Header, 8) then
    Exit;
  FirstCode := ReadUnsigned16(Part, Header);
  EntryCount := ReadUnsigned16(Part, Header + 2);
  Delta := ReadSigned16(Part, Header + 4);
  if (LowByte < FirstCode) or (LowByte - FirstCode >= EntryCount) then
    Exit;
  { idRangeOffset counts from its own place in the subheader. }
  Address := Header + 6 + ReadUnsigned16(Part, Header + 6) + 2 * QWord(LowByte - FirstCode);
  if not Has(Part, Address, 2) then
    Exit;
  Result := ReadUnsigned16(Part, Address);
  if Result <> 0 then
    Result := LongWord(LongInt(Result) + Delta) and $FFFF;
end;

{ The glyph segment Segment of a format 4 subtable gives Code, which
  lies within it. }
function SegmentGlyph(const Part: TFontTable; SegmentCount, Segment, Code, StartCode: LongWord): LongWord;
var
  Deltas: QWord;
  RangeOffsets: QWord;
  RangeOffset: LongWord;
  Address: QWord;
begin
  Result := 0;
  Deltas := 16 + 4 * QWord(SegmentCount);
  RangeOffsets := Deltas + 2 * QWord(SegmentCount);
  if not Has(Part, RangeOffsets + 2 * QWord(Segment), 2) then
    Exit;
  RangeOffset := ReadUnsigned16(Part, RangeOffsets + 2 * QWord(Segment));
  if RangeOffset = 0 then
    Exit((Code + ReadUnsigned16(Part, Deltas + 2 * QWord(Segment))) and $FFFF);
  Address := RangeOffsets + 2 * QWord(Segment) + RangeOffset + 2 * QWord(Code - StartCode);
  if not Has(Part, Address, 2) then
    Exit;
  Result := ReadUnsigned16(Part, Address);
  if Result <> 0 then
    Result := (Result + ReadUnsigned16(Part, Deltas + 2 * QWord(Segment))) and $FFFF;
end;

function LookUpFormat4(const Subtable: TCharacterMapSubtable; Code: LongWord): LongWord;
var
  Part: TFontTable;
  SegmentCount: LongWord;
  Lowest: LongInt;
  Highest: LongInt;
  Middle: LongInt;
  Segment: LongWord;
  StartCode: LongWord;
  EndCode: LongWord;
  StartCodes: QWord;
begin
  Result := 0;
  Part := Subtable.Table;
  if (Code > $FFFF) or not Has(Part, 6, 2) then
    Exit;
  SegmentCount := ReadUnsigned16(Part, 6) div 2;
  StartCodes := 16 + 2 * QWord(SegmentCount);
  if Subtable.SegmentsSorted then
  begin
    { The first segment ending at or after Code. }
    Lowest := 0;
    Highest := LongInt(SegmentCount) - 1;
    while Lowest < Highest do
    begin
      Middle := (Lowest + Highest) div 2;
      if ReadUnsigned16(Part, 14 + 2 * QWord(Middle)) < Code then
        Lowest := Middle + 1
      else
        Highest := Middle;
    end;
    if (SegmentCount = 0) or not Has(Part, StartCodes + 2 * QWord(Lowest), 2) then
      Exit;
    StartCode := ReadUnsigned16(Part, StartCodes + 2 * QWord(Lowest));
    EndCode := ReadUnsigned16(Part, 14 + 2 * QWord(Lowest));
    if (Code >= StartCode) and (Code <= EndCode) then
      Result := SegmentGlyph(Part, SegmentCount, Lowest, Code, StartCode);
    Exit;
  end;
  for Segment := 1 to SegmentCount do
  begin
    if not Has(Part, 14 + 2 * QWord(Segment - 1), 2) or not Has(Part, StartCodes + 2 * QWord(Segment - 1), 2) then
      Exit;
    EndCode := ReadUnsigned16(Part, 14 + 2 * QWord(Segment - 1));
    StartCode := ReadUnsigned16(Part, StartCodes + 2 * QWord(Segment - 1));
    if (Code >= StartCode) and (Code <= EndCode) then
    begin
      Result := SegmentGlyph(Part, SegmentCount, Segment - 1, Code, StartCode);
      if Result <> 0 then
        Exit;
    end;
  end;
end;

function LookUpFormat6(const Part: TFontTable; Code: LongWord): LongWord;
var
  FirstCode: LongWord;
  EntryCount: LongWord;
begin
  Result := 0;
  if not Has(Part, 6, 4) then
    Exit;
  FirstCode := ReadUnsigned16(Part, 6);
  EntryCount := ReadUnsigned16(Part, 8);
  if (Code >= FirstCode) and (Code - FirstCode < EntryCount) and Has(Part, 10 + 2 * QWord(Code - FirstCode), 2) then
    Result := ReadUnsigned16(Part, 10 + 2 * QWord(Code - FirstCode));
end;

function LookUpFormat10(const Part: TFontTable; Code: LongWord): LongWord;
var
  FirstCode: LongWord;
  EntryCount: LongWord;
begin
  Result := 0;
  if not Has(Part, 12, 8) then
    Exit;
  FirstCode := ReadUnsigned32(Part, 12);
  EntryCount := ReadUnsigned32(Part, 16);
  if (Code >= FirstCode) and (Code - FirstCode < EntryCount) and Has(Part, 20 + 2 * QWord(Code - FirstCode), 2) then
    Result := ReadUnsigned16(Part, 20 + 2 * QWord(Code - FirstCode));
end;

{ Formats 12 and 13: groups by first code, searched in order, then one
  by one when they are not sorted. }
function LookUpGroups(const Part: TFontTable; Code: LongWord; Constant: Boolean): LongWord;
var
  GroupCount: LongWord;
  Lowest: LongInt;
  Highest: LongInt;
  Middle: LongInt;
  Group: QWord;
  Index: LongWord;
  FirstCode: LongWord;
  LastCode: LongWord;

  function GroupGlyph(Offset: QWord): LongWord;
  begin
    Result := ReadUnsigned32(Part, Offset + 8);
    if not Constant then
      Result := LongWord((QWord(Result) + (Code - ReadUnsigned32(Part, Offset))) and $FFFFFFFF);
  end;

begin
  Result := 0;
  if not Has(Part, 12, 4) then
    Exit;
  GroupCount := ReadUnsigned32(Part, 12);
  if GroupCount > MaximumGroups then
    GroupCount := MaximumGroups;
  { As many groups as the table holds. }
  if QWord(GroupCount) > (Part.Length - 16) div 12 then
    GroupCount := (Part.Length - 16) div 12;
  if GroupCount = 0 then
    Exit;
  Lowest := 0;
  Highest := LongInt(GroupCount) - 1;
  while Lowest <= Highest do
  begin
    Middle := (Lowest + Highest) div 2;
    Group := 16 + 12 * QWord(Middle);
    FirstCode := ReadUnsigned32(Part, Group);
    LastCode := ReadUnsigned32(Part, Group + 4);
    if Code < FirstCode then
      Highest := Middle - 1
    else if Code > LastCode then
      Lowest := Middle + 1
    else
      Exit(GroupGlyph(Group));
  end;
  for Index := 1 to GroupCount do
  begin
    Group := 16 + 12 * QWord(Index - 1);
    if (Code >= ReadUnsigned32(Part, Group)) and (Code <= ReadUnsigned32(Part, Group + 4)) then
      Exit(GroupGlyph(Group));
  end;
end;

function LookUpCharacter(const Subtable: TCharacterMapSubtable; Code: LongWord): LongWord;
begin
  Result := 0;
  if not Subtable.Present then
    Exit;
  case Subtable.Format of
    0: Result := LookUpFormat0(Subtable.Table, Code);
    2: Result := LookUpFormat2(Subtable.Table, Code);
    4: Result := LookUpFormat4(Subtable, Code);
    6: Result := LookUpFormat6(Subtable.Table, Code);
    10: Result := LookUpFormat10(Subtable.Table, Code);
    12: Result := LookUpGroups(Subtable.Table, Code, False);
    13: Result := LookUpGroups(Subtable.Table, Code, True);
  end;
end;

end.
