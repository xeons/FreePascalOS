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
  TrueType font files for embedding: one face's tables (of a single
  font or a collection), its PostScript name and bounding box, and a
  subset that keeps only the glyphs a document shows.

  The subset keeps every glyph id where it was, so text written with the
  original ids (Identity CIDToGIDMap) needs no renumbering: the outlines
  of glyphs not used (and not parts of a used composite glyph) are
  emptied, loca is written again in the long format, and only the
  tables a PDF consumer reads are kept (head, hhea, maxp, hmtx, the
  hinting programs and cvt, OS/2, glyf and loca). The checksums and
  head's checkSumAdjustment are those of the new file.
}
unit Pdf.WriterFontFiles;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.FontData;

type
  TSfntTableRecord = record
    Tag: string;
    Offset: LongWord;
    Length: LongWord;
  end;

  TSfntFace = record
    Data: TBytes;
    Version: LongWord;
    Tables: array of TSfntTableRecord;
  end;

{ Face FaceIndex of the font file in Data; False if it is not one. }
function ReadSfntFace(const Data: TBytes; FaceIndex: LongInt; out Face: TSfntFace): Boolean;
function FindSfntTable(constref Face: TSfntFace; const Tag: string; out Table: TFontTable): Boolean;
{ The name table's PostScript name (name 6), with only the characters a
  PDF name keeps well; '' without one. }
function SfntPostScriptName(constref Face: TSfntFace): string;
{ head's xMin, yMin, xMax, yMax in font units. }
function SfntBoundingBox(constref Face: TSfntFace; out XMin, YMin, XMax, YMax: LongInt): Boolean;
{ A TrueType (glyf) font with only the glyphs Used marks (glyph 0 and
  the parts of composite glyphs are added); nil if the face has no
  glyf outlines or its tables are broken. }
function SubsetTrueTypeFont(constref Face: TSfntFace; const Used: array of Boolean): TBytes;

implementation

uses
  Font.TrueType;

function ReadSfntFace(const Data: TBytes; FaceIndex: LongInt; out Face: TSfntFace): Boolean;
var
  Whole, Record_: TFontTable;
  Start: QWord;
  Count, Index: LongInt;
begin
  Result := False;
  Face := Default(TSfntFace);
  if not FaceDirectoryOffset(Data, FaceIndex, Start) then
    Exit;
  Whole := FontTableAt(Data, 0, Length(Data));
  if not Has(Whole, Start, 12) then
    Exit;
  Face.Data := Data;
  Face.Version := ReadUnsigned32(Whole, Start);
  Count := ReadUnsigned16(Whole, Start + 4);
  if not Has(Whole, Start + 12, QWord(Count) * 16) then
    Exit;
  SetLength(Face.Tables, Count);
  for Index := 0 to Count - 1 do
  begin
    Record_ := TablePart(Whole, Start + 12 + QWord(Index) * 16);
    Face.Tables[Index].Tag := ReadTag(Record_, 0);
    Face.Tables[Index].Offset := ReadUnsigned32(Record_, 8);
    Face.Tables[Index].Length := ReadUnsigned32(Record_, 12);
    if not Has(Whole, Face.Tables[Index].Offset, Face.Tables[Index].Length) then
      Exit;
  end;
  Result := True;
end;

function FindSfntTable(constref Face: TSfntFace; const Tag: string; out Table: TFontTable): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Face.Tables) do
    if Face.Tables[Index].Tag = Tag then
    begin
      Table := FontTableAt(Face.Data, Face.Tables[Index].Offset, Face.Tables[Index].Length);
      Exit(Table.Present);
    end;
  Table := MissingTable;
  Result := False;
end;

function SfntPostScriptName(constref Face: TSfntFace): string;
var
  Names: TFontTable;
  Count, Index, Platform, NameId, Length_, Offset, Strings, Step, Position: LongInt;
  Character: LongWord;
  Name: string;
begin
  Result := '';
  if not FindSfntTable(Face, 'name', Names) or not Has(Names, 0, 6) then
    Exit;
  Count := ReadUnsigned16(Names, 2);
  Strings := ReadUnsigned16(Names, 4);
  for Index := 0 to Count - 1 do
  begin
    if not Has(Names, 6 + Index * 12, 12) then
      Exit;
    Platform := ReadUnsigned16(Names, 6 + Index * 12);
    NameId := ReadUnsigned16(Names, 6 + Index * 12 + 6);
    Length_ := ReadUnsigned16(Names, 6 + Index * 12 + 8);
    Offset := ReadUnsigned16(Names, 6 + Index * 12 + 10);
    if (NameId <> 6) or ((Platform <> 1) and (Platform <> 3)) or not Has(Names, Strings + Offset, Length_) then
      Continue;
    { Mac Roman is a byte a character, Windows UTF-16BE. }
    if Platform = 3 then
      Step := 2
    else
      Step := 1;
    Name := '';
    Position := 0;
    while Position + Step <= Length_ do
    begin
      if Step = 2 then
        Character := ReadUnsigned16(Names, Strings + Offset + Position)
      else
        Character := ReadByte(Names, Strings + Offset + Position);
      if Character in [Ord('A')..Ord('Z'), Ord('a')..Ord('z'), Ord('0')..Ord('9'), Ord('-'), Ord('_')] then
        Name := Name + Chr(Character);
      Inc(Position, Step);
    end;
    if Name <> '' then
      Exit(Name);
  end;
end;

function SfntBoundingBox(constref Face: TSfntFace; out XMin, YMin, XMax, YMax: LongInt): Boolean;
var
  Head: TFontTable;
begin
  Result := FindSfntTable(Face, 'head', Head) and Has(Head, 36, 8);
  if Result then
  begin
    XMin := ReadSigned16(Head, 36);
    YMin := ReadSigned16(Head, 38);
    XMax := ReadSigned16(Head, 40);
    YMax := ReadSigned16(Head, 42);
  end
  else
  begin
    XMin := 0;
    YMin := 0;
    XMax := 0;
    YMax := 0;
  end;
end;

{ Writing big-endian numbers into a growing byte array. }
type
  TByteWriter = record
    Bytes: TBytes;
    Used: SizeInt;
  end;

procedure EnsureRoom(var Writer: TByteWriter; Count: SizeInt);
begin
  if Writer.Used + Count > Length(Writer.Bytes) then
    SetLength(Writer.Bytes, (Writer.Used + Count) * 2 + 64);
end;

procedure PutUnsigned16(var Writer: TByteWriter; Value: LongWord);
begin
  EnsureRoom(Writer, 2);
  Writer.Bytes[Writer.Used] := (Value shr 8) and $FF;
  Writer.Bytes[Writer.Used + 1] := Value and $FF;
  Inc(Writer.Used, 2);
end;

procedure PutUnsigned32(var Writer: TByteWriter; Value: LongWord);
begin
  PutUnsigned16(Writer, Value shr 16);
  PutUnsigned16(Writer, Value and $FFFF);
end;

procedure PutTable(var Writer: TByteWriter; constref Table: TFontTable);
begin
  if Table.Length = 0 then
    Exit;
  EnsureRoom(Writer, Table.Length);
  Move(Table.Data[Table.Start], Writer.Bytes[Writer.Used], Table.Length);
  Inc(Writer.Used, Table.Length);
end;

procedure PadToFour(var Writer: TByteWriter);
begin
  while (Writer.Used and 3) <> 0 do
  begin
    EnsureRoom(Writer, 1);
    Writer.Bytes[Writer.Used] := 0;
    Inc(Writer.Used);
  end;
end;

procedure SetUnsigned32At(var Bytes: TBytes; Offset: SizeInt; Value: LongWord);
begin
  Bytes[Offset] := Value shr 24;
  Bytes[Offset + 1] := (Value shr 16) and $FF;
  Bytes[Offset + 2] := (Value shr 8) and $FF;
  Bytes[Offset + 3] := Value and $FF;
end;

function Checksum(const Bytes: TBytes; Start, Count: SizeInt): LongWord;
var
  Index: SizeInt;
  Word_: LongWord;
begin
  Result := 0;
  Index := 0;
  while Index < Count do
  begin
    Word_ := LongWord(Bytes[Start + Index]) shl 24;
    if (Index + 1 < Count) then
      Word_ := Word_ or (LongWord(Bytes[Start + Index + 1]) shl 16);
    if (Index + 2 < Count) then
      Word_ := Word_ or (LongWord(Bytes[Start + Index + 2]) shl 8);
    if (Index + 3 < Count) then
      Word_ := Word_ or LongWord(Bytes[Start + Index + 3]);
    {$push}{$q-}{$r-}
    Result := Result + Word_;
    {$pop}
    Inc(Index, 4);
  end;
end;

function GlyphOffset(constref Loca: TFontTable; LongFormat: Boolean; Glyph: LongWord): QWord;
begin
  if LongFormat then
    Result := ReadUnsigned32(Loca, QWord(Glyph) * 4)
  else
    Result := QWord(ReadUnsigned16(Loca, QWord(Glyph) * 2)) * 2;
end;

{ Marks the components of the composite glyphs marked, until no more
  are added. }
procedure AddComponents(var Keep: array of Boolean; constref Glyf, Loca: TFontTable; LongFormat: Boolean);
const
  ArgumentsAreWords = $0001;
  HasScale = $0008;
  MoreComponents = $0020;
  HasXYScale = $0040;
  HasTwoByTwo = $0080;
var
  Added: Boolean;
  Glyph, Component, Flags: LongWord;
  Start, Finish, Position: QWord;
  Rounds: LongInt;
begin
  Rounds := 0;
  repeat
    Added := False;
    for Glyph := 0 to High(Keep) do
    begin
      if not Keep[Glyph] then
        Continue;
      Start := GlyphOffset(Loca, LongFormat, Glyph);
      Finish := GlyphOffset(Loca, LongFormat, Glyph + 1);
      if (Finish <= Start + 10) or not Has(Glyf, Start, Finish - Start) or (ReadSigned16(Glyf, Start) >= 0) then
        Continue;
      Position := Start + 10;
      repeat
        if Position + 4 > Finish then
          Break;
        Flags := ReadUnsigned16(Glyf, Position);
        Component := ReadUnsigned16(Glyf, Position + 2);
        Inc(Position, 4);
        if (Flags and ArgumentsAreWords) <> 0 then
          Inc(Position, 4)
        else
          Inc(Position, 2);
        if (Flags and HasScale) <> 0 then
          Inc(Position, 2)
        else if (Flags and HasXYScale) <> 0 then
          Inc(Position, 4)
        else if (Flags and HasTwoByTwo) <> 0 then
          Inc(Position, 8);
        if (Component <= LongWord(High(Keep))) and not Keep[Component] then
        begin
          Keep[Component] := True;
          Added := True;
        end;
      until (Flags and MoreComponents) = 0;
    end;
    Inc(Rounds);
  until not Added or (Rounds > 16);
end;

function SubsetTrueTypeFont(constref Face: TSfntFace; const Used: array of Boolean): TBytes;
const
  KeptTags: array[0..7] of string = ('OS/2', 'cvt ', 'fpgm', 'hhea', 'hmtx', 'maxp', 'prep', 'gasp');
type
  TOutputTable = record
    Tag: string;
    Data: TFontTable;
    Own: TBytes;
  end;
var
  Head, Maxp, Loca, Glyf, Table: TFontTable;
  GlyphCount, Glyph: LongWord;
  LongFormat: Boolean;
  Keep: array of Boolean;
  NewGlyf, NewLoca, Output: TByteWriter;
  Start, Finish: QWord;
  Tables: array of TOutputTable;
  Index, Other, Count, SearchRange, Selector: LongInt;
  Swap: TOutputTable;
  HeadBytes: TBytes;
  Offsets: array of SizeInt;
  HeadAt, TableLength: SizeInt;

  procedure AddOutput(const Tag: string; constref Data: TFontTable; const Own: TBytes);
  begin
    SetLength(Tables, Length(Tables) + 1);
    Tables[High(Tables)].Tag := Tag;
    Tables[High(Tables)].Data := Data;
    Tables[High(Tables)].Own := Own;
  end;

begin
  Result := nil;
  if not FindSfntTable(Face, 'head', Head) or not Has(Head, 0, 54) or not FindSfntTable(Face, 'maxp', Maxp) or
     not Has(Maxp, 0, 6) or not FindSfntTable(Face, 'loca', Loca) or not FindSfntTable(Face, 'glyf', Glyf) then
    Exit;
  GlyphCount := ReadUnsigned16(Maxp, 4);
  LongFormat := ReadSigned16(Head, 50) = 1;
  if GlyphCount = 0 then
    Exit;
  if (LongFormat and not Has(Loca, 0, QWord(GlyphCount + 1) * 4)) or
     (not LongFormat and not Has(Loca, 0, QWord(GlyphCount + 1) * 2)) then
    Exit;
  Keep := nil;
  SetLength(Keep, GlyphCount);
  for Glyph := 0 to GlyphCount - 1 do
    Keep[Glyph] := (Glyph = 0) or ((Glyph <= LongWord(High(Used))) and Used[Glyph]);
  AddComponents(Keep, Glyf, Loca, LongFormat);

  NewGlyf := Default(TByteWriter);
  NewLoca := Default(TByteWriter);
  for Glyph := 0 to GlyphCount - 1 do
  begin
    PutUnsigned32(NewLoca, NewGlyf.Used);
    if not Keep[Glyph] then
      Continue;
    Start := GlyphOffset(Loca, LongFormat, Glyph);
    Finish := GlyphOffset(Loca, LongFormat, Glyph + 1);
    if (Finish > Start) and Has(Glyf, Start, Finish - Start) then
    begin
      PutTable(NewGlyf, FontTableAt(Glyf.Data, Glyf.Start + Start, Finish - Start));
      PadToFour(NewGlyf);
    end;
  end;
  PutUnsigned32(NewLoca, NewGlyf.Used);
  SetLength(NewGlyf.Bytes, NewGlyf.Used);
  SetLength(NewLoca.Bytes, NewLoca.Used);

  { head: the long loca format, the adjustment worked out at the end. }
  HeadBytes := nil;
  SetLength(HeadBytes, Head.Length);
  Move(Head.Data[Head.Start], HeadBytes[0], Head.Length);
  SetUnsigned32At(HeadBytes, 8, 0);
  HeadBytes[50] := 0;
  HeadBytes[51] := 1;

  Tables := nil;
  AddOutput('head', MissingTable, HeadBytes);
  AddOutput('glyf', MissingTable, NewGlyf.Bytes);
  AddOutput('loca', MissingTable, NewLoca.Bytes);
  for Index := 0 to High(KeptTags) do
    if FindSfntTable(Face, KeptTags[Index], Table) then
      AddOutput(KeptTags[Index], Table, nil);
  { The directory is sorted by tag. }
  for Index := 1 to High(Tables) do
    for Other := Index downto 1 do
      if Tables[Other].Tag < Tables[Other - 1].Tag then
      begin
        Swap := Tables[Other];
        Tables[Other] := Tables[Other - 1];
        Tables[Other - 1] := Swap;
      end;

  Count := Length(Tables);
  SearchRange := 1;
  Selector := 0;
  while SearchRange * 2 <= Count do
  begin
    SearchRange := SearchRange * 2;
    Inc(Selector);
  end;
  Output := Default(TByteWriter);
  PutUnsigned32(Output, $00010000);
  PutUnsigned16(Output, Count);
  PutUnsigned16(Output, SearchRange * 16);
  PutUnsigned16(Output, Selector);
  PutUnsigned16(Output, Count * 16 - SearchRange * 16);
  { The records are filled in once the tables are placed. }
  for Index := 0 to Count * 4 - 1 do
    PutUnsigned32(Output, 0);
  Offsets := nil;
  SetLength(Offsets, Count);
  HeadAt := 0;
  for Index := 0 to Count - 1 do
  begin
    Offsets[Index] := Output.Used;
    if Tables[Index].Tag = 'head' then
      HeadAt := Output.Used;
    if Tables[Index].Own <> nil then
      PutTable(Output, FontTableAt(Tables[Index].Own, 0, Length(Tables[Index].Own)))
    else
      PutTable(Output, Tables[Index].Data);
    PadToFour(Output);
  end;
  SetLength(Output.Bytes, Output.Used);
  for Index := 0 to Count - 1 do
  begin
    if Tables[Index].Own <> nil then
      TableLength := Length(Tables[Index].Own)
    else
      TableLength := Tables[Index].Data.Length;
    Output.Bytes[12 + Index * 16] := Ord(Tables[Index].Tag[1]);
    Output.Bytes[13 + Index * 16] := Ord(Tables[Index].Tag[2]);
    Output.Bytes[14 + Index * 16] := Ord(Tables[Index].Tag[3]);
    Output.Bytes[15 + Index * 16] := Ord(Tables[Index].Tag[4]);
    SetUnsigned32At(Output.Bytes, 16 + Index * 16, Checksum(Output.Bytes, Offsets[Index], TableLength));
    SetUnsigned32At(Output.Bytes, 20 + Index * 16, Offsets[Index]);
    SetUnsigned32At(Output.Bytes, 24 + Index * 16, TableLength);
  end;
  {$push}{$q-}{$r-}
  SetUnsigned32At(Output.Bytes, HeadAt + 8, $B1B0AFBA - Checksum(Output.Bytes, 0, Output.Used));
  {$pop}
  Result := Output.Bytes;
end;

end.
