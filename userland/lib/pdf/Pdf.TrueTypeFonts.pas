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
  TrueType and OpenType font programs as PDF files embed them
  (FontFile2, FontFile3 with /Subtype /OpenType), and installed font
  files standing in for fonts that are not embedded.

  What PDF writers embed is often a subset with tables missing (name,
  OS/2, post, hhea, even cmap), lengths and counts that are wrong, a
  version number nobody knows. So unlike libfont's Font.TrueType, which
  refuses a system font that is not whole, this takes what it can: a
  table reaching past the file is cut at its end, the glyph count is
  loca's when maxp is missing or disagrees, loca's offsets are clamped
  to glyf (a glyph whose data is out of order is empty), unitsPerEm is
  1000 when head is missing or absurd, glyphs past hmtx share its last
  advance. Only a font with neither loca and glyf nor a CFF table is
  refused. A collection (ttcf) gives one face, the first by default.

  TrueType outlines come from libfont (Font.GlyphData), placed so their
  left edge falls at hmtx's left side bearing as Font.TrueType places
  them. An OpenType font with a CFF table ('OTTO') hands its outlines,
  glyph names, CIDs and FontMatrix to a TCffFontProgram over the CFF
  table; its advances still come from hmtx (in CFF units).

  Character maps (Pdf.TrueTypeCharacterMaps): CharacterMapUnicode uses
  the Windows Unicode subtables (3,10) and (3,1) and the Unicode
  platform's (0,x), the first that maps the code; CharacterMapSymbol
  the Windows symbol subtable (3,0), looked up as the code is given
  (the caller tries the $F000, $F100 and $F200 ranges of 9.6.6.4);
  CharacterMapMacRoman the Macintosh Roman one (1,0). Glyph names come
  from the post table (Pdf.TrueTypeGlyphNames), then the CFF charset.
}
unit Pdf.TrueTypeFonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.FontData,
  Font.Outlines,
  Font.GlyphData,
  Pdf.FontPrograms,
  Pdf.CffFonts,
  Pdf.TrueTypeCharacterMaps,
  Pdf.TrueTypeGlyphNames;

const
  MaximumSystemFontFileSize = 128 * 1024 * 1024;

type
  TTrueTypeTables = record
    Head: TFontTable;
    Hhea: TFontTable;
    Maxp: TFontTable;
    Hmtx: TFontTable;
    Loca: TFontTable;
    Glyf: TFontTable;
    Cmap: TFontTable;
    Post: TFontTable;
    Cff: TFontTable;
  end;

  TTrueTypeFontProgram = class(TPdfFontProgram)
  private
    FData: TBytes;
    FLoaded: Boolean;
    FTables: TTrueTypeTables;
    FCff: TCffFontProgram;
    FLocaData: TBytes;
    FLocations: TGlyphLocations;
    FGlyphCount: LongInt;
    FUnitsPerEm: LongInt;
    FAdvanceCount: LongWord;
    FUnicodeMaps: array of TCharacterMapSubtable;
    FSymbolMap: TCharacterMapSubtable;
    FMacRomanMap: TCharacterMapSubtable;
    FNames: TTrueTypeGlyphNames;
    function Open(FaceIndex: LongInt): Boolean;
    function OpenGlyphOutlines: Boolean;
    function OpenCffOutlines: Boolean;
    procedure ReadHeader;
    procedure ReadMetrics;
    procedure FindCharacterMaps;
    function HmtxAdvance(Glyph: LongInt; out Advance: LongWord): Boolean;
    function LeftSideBearing(Glyph: LongInt; out Bearing: LongInt): Boolean;
  public
    constructor Create(const Data: TBytes; FaceIndex: LongInt = 0);
    destructor Destroy; override;
    { The program in Data (face FaceIndex of a collection), or nil if it
      is broken beyond use. }
    class function Load(const Data: TBytes; FaceIndex: LongInt = 0): TTrueTypeFontProgram;
    function GlyphCount: LongInt; override;
    function GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean; override;
    function GlyphAdvance(Glyph: LongInt): Double; override;
    function GlyphForName(const Name: string): LongInt; override;
    function GlyphName(Glyph: LongInt): string; override;
    function GlyphForBuiltInCode(Code: LongInt): LongInt; override;
    function BuiltInCodeName(Code: LongInt): string; override;
    function GlyphForCid(Cid: LongInt): LongInt; override;
    function IsCidKeyed: Boolean; override;
    function GlyphForCharacter(Kind: TCharacterMapKind; Code: LongWord): LongInt; override;
    function HasCharacterMap(Kind: TCharacterMapKind): Boolean; override;
    { Whether the outlines come from a CFF table ('OTTO'): such a program
      is named like a Type 1 one. }
    function IsCff: Boolean;
    property Loaded: Boolean read FLoaded;
    property UnitsPerEm: LongInt read FUnitsPerEm;
  end;

{ The tables of face FaceIndex, leniently (see above); False if Data is
  no font with outlines. }
function ReadTrueTypeTables(const Data: TBytes; FaceIndex: LongInt; out Tables: TTrueTypeTables): Boolean;
{ An installed font file (TrueType, OpenType or a collection's first
  face, bare CFF, Type 1 as PFA or PFB) as a font program to stand in
  for one a PDF does not embed; nil if it cannot be read. }
function LoadSystemFontProgram(const Path: string): TPdfFontProgram;

implementation

uses
  Classes,
  Pdf.Type1Fonts;

const
  CollectionTag = $74746366; { "ttcf" }
  MaximumTables = 512;
  MaximumFaces = 4096;
  MaximumGlyphs = 65536;
  MinimumUnitsPerEm = 16;
  MaximumUnitsPerEm = 16384;
  DefaultUnitsPerEm = 1000;
  HeadSize = 54;

{ Tables }

function FaceBase(const Whole: TFontTable; FaceIndex: LongInt; out Base: QWord): Boolean;
begin
  Base := 0;
  Result := Has(Whole, 0, 12);
  if not Result or (ReadUnsigned32(Whole, 0) <> CollectionTag) then
    Exit;
  Result := (FaceIndex >= 0) and (FaceIndex < MaximumFaces) and (QWord(FaceIndex) < ReadUnsigned32(Whole, 8)) and
    Has(Whole, 12 + 4 * QWord(FaceIndex), 4);
  if Result then
    Base := ReadUnsigned32(Whole, 12 + 4 * QWord(FaceIndex));
end;

procedure ClearTables(out Tables: TTrueTypeTables);
begin
  Tables.Head := MissingTable;
  Tables.Hhea := MissingTable;
  Tables.Maxp := MissingTable;
  Tables.Hmtx := MissingTable;
  Tables.Loca := MissingTable;
  Tables.Glyf := MissingTable;
  Tables.Cmap := MissingTable;
  Tables.Post := MissingTable;
  Tables.Cff := MissingTable;
end;

procedure KeepFirst(var Slot: TFontTable; const Table: TFontTable);
begin
  if not Slot.Present then
    Slot := Table;
end;

function ReadTrueTypeTables(const Data: TBytes; FaceIndex: LongInt; out Tables: TTrueTypeTables): Boolean;
var
  Whole: TFontTable;
  Base: QWord;
  TableCount: LongWord;
  Index: LongWord;
  Entry: QWord;
  Offset: QWord;
  Size: QWord;
  Tag: string;
  Table: TFontTable;
begin
  ClearTables(Tables);
  Result := False;
  Whole := FontTableAt(Data, 0, Length(Data));
  if not FaceBase(Whole, FaceIndex, Base) or not Has(Whole, Base, 12) then
    Exit;
  TableCount := ReadUnsigned16(Whole, Base + 4);
  if TableCount > MaximumTables then
    TableCount := MaximumTables;
  for Index := 1 to TableCount do
  begin
    Entry := Base + 12 + 16 * QWord(Index - 1);
    if not Has(Whole, Entry, 16) then
      Break;
    Tag := ReadTag(Whole, Entry);
    Offset := ReadUnsigned32(Whole, Entry + 8);
    Size := ReadUnsigned32(Whole, Entry + 12);
    if Offset >= QWord(Length(Data)) then
      Continue;
    if Size > QWord(Length(Data)) - Offset then
      Size := QWord(Length(Data)) - Offset;
    Table := FontTableAt(Data, Offset, Size);
    if Tag = 'head' then
      KeepFirst(Tables.Head, Table)
    else if Tag = 'hhea' then
      KeepFirst(Tables.Hhea, Table)
    else if Tag = 'maxp' then
      KeepFirst(Tables.Maxp, Table)
    else if Tag = 'hmtx' then
      KeepFirst(Tables.Hmtx, Table)
    else if Tag = 'loca' then
      KeepFirst(Tables.Loca, Table)
    else if Tag = 'glyf' then
      KeepFirst(Tables.Glyf, Table)
    else if Tag = 'cmap' then
      KeepFirst(Tables.Cmap, Table)
    else if Tag = 'post' then
      KeepFirst(Tables.Post, Table)
    else if Tag = 'CFF ' then
      KeepFirst(Tables.Cff, Table);
  end;
  Result := (Tables.Loca.Present and Tables.Glyf.Present) or Tables.Cff.Present;
end;

{ TTrueTypeFontProgram }

constructor TTrueTypeFontProgram.Create(const Data: TBytes; FaceIndex: LongInt);
begin
  inherited Create;
  FData := Data;
  FSymbolMap.Present := False;
  FMacRomanMap.Present := False;
  try
    FLoaded := Open(FaceIndex);
  except
    on EOutOfMemory do
      FLoaded := False;
  end;
end;

destructor TTrueTypeFontProgram.Destroy;
begin
  FCff.Free;
  FNames.Free;
  inherited Destroy;
end;

class function TTrueTypeFontProgram.Load(const Data: TBytes; FaceIndex: LongInt): TTrueTypeFontProgram;
begin
  Result := TTrueTypeFontProgram.Create(Data, FaceIndex);
  if not Result.Loaded then
    FreeAndNil(Result);
end;

function TTrueTypeFontProgram.Open(FaceIndex: LongInt): Boolean;
begin
  Result := False;
  if not ReadTrueTypeTables(FData, FaceIndex, FTables) then
    Exit;
  ReadHeader;
  if FTables.Loca.Present and FTables.Glyf.Present and OpenGlyphOutlines then
    FFontMatrix := IdentityFontMatrix(1 / FUnitsPerEm)
  else if not OpenCffOutlines then
    Exit;
  ReadMetrics;
  FindCharacterMaps;
  FNames := TTrueTypeGlyphNames.Create(FTables.Post, FGlyphCount);
  Result := True;
end;

procedure TTrueTypeFontProgram.ReadHeader;
begin
  FUnitsPerEm := 0;
  if Has(FTables.Head, 0, HeadSize) then
    FUnitsPerEm := ReadUnsigned16(FTables.Head, 18);
  if (FUnitsPerEm < MinimumUnitsPerEm) or (FUnitsPerEm > MaximumUnitsPerEm) then
    FUnitsPerEm := DefaultUnitsPerEm;
end;

{ Whether loca read with long (or short) offsets rises and stays inside
  glyf: how the format is told when head does not say. }
function LocaLooksRight(const Loca, Glyf: TFontTable; LongOffsets: Boolean): Boolean;
var
  EntrySize: QWord;
  Index: QWord;
  Previous: QWord;
  Offset: QWord;
begin
  Result := False;
  if LongOffsets then
    EntrySize := 4
  else
    EntrySize := 2;
  if (Loca.Length < 2 * EntrySize) or (Loca.Length mod EntrySize <> 0) then
    Exit;
  Previous := 0;
  for Index := 0 to Loca.Length div EntrySize - 1 do { unsigned-loop: Loca.Length >= 2 * EntrySize (checked above) }
  begin
    if LongOffsets then
      Offset := ReadUnsigned32(Loca, 4 * Index)
    else
      Offset := 2 * QWord(ReadUnsigned16(Loca, 2 * Index));
    if (Offset < Previous) or (Offset > Glyf.Length) then
      Exit;
    Previous := Offset;
  end;
  Result := True;
end;

{ loca, copied as long offsets clamped to glyf: the glyph count is
  loca's (maxp's when that is smaller but still there is no glyph past
  loca's end). }
function TTrueTypeFontProgram.OpenGlyphOutlines: Boolean;
var
  LocaFormat: LongInt;
  MaxpCount: LongInt;
  LongOffsets: Boolean;
  EntryCount: QWord;
  Glyph: LongInt;
  Offset: QWord;
begin
  Result := False;
  LocaFormat := -1;
  if Has(FTables.Head, 0, HeadSize) then
    LocaFormat := ReadSigned16(FTables.Head, 50);
  MaxpCount := 0;
  if Has(FTables.Maxp, 0, 6) then
    MaxpCount := ReadUnsigned16(FTables.Maxp, 4);
  if LocaFormat in [0, 1] then
    LongOffsets := LocaFormat = 1
  else if LocaLooksRight(FTables.Loca, FTables.Glyf, True) <> LocaLooksRight(FTables.Loca, FTables.Glyf, False) then
    LongOffsets := LocaLooksRight(FTables.Loca, FTables.Glyf, True)
  else
    LongOffsets := (MaxpCount > 0) and (FTables.Loca.Length div 4 = QWord(MaxpCount) + 1);
  if LongOffsets then
    EntryCount := FTables.Loca.Length div 4
  else
    EntryCount := FTables.Loca.Length div 2;
  if EntryCount < 2 then
    Exit;
  FGlyphCount := EntryCount - 1;
  if FGlyphCount > MaximumGlyphs then
    FGlyphCount := MaximumGlyphs;
  SetLength(FLocaData, 4 * (FGlyphCount + 1));
  for Glyph := 0 to FGlyphCount do
  begin
    if LongOffsets then
      Offset := ReadUnsigned32(FTables.Loca, 4 * QWord(Glyph))
    else
      Offset := 2 * QWord(ReadUnsigned16(FTables.Loca, 2 * QWord(Glyph)));
    if Offset > FTables.Glyf.Length then
      Offset := FTables.Glyf.Length;
    FLocaData[4 * Glyph] := (Offset shr 24) and $FF;
    FLocaData[4 * Glyph + 1] := (Offset shr 16) and $FF;
    FLocaData[4 * Glyph + 2] := (Offset shr 8) and $FF;
    FLocaData[4 * Glyph + 3] := Offset and $FF;
  end;
  FLocations.Glyf := FTables.Glyf;
  FLocations.Loca := FontTableAt(FLocaData, 0, Length(FLocaData));
  FLocations.LongOffsets := True;
  FLocations.GlyphCount := FGlyphCount;
  Result := True;
end;

function TTrueTypeFontProgram.OpenCffOutlines: Boolean;
var
  Bytes: TBytes;
begin
  Result := False;
  if not FTables.Cff.Present or (FTables.Cff.Length = 0) then
    Exit;
  SetLength(Bytes, FTables.Cff.Length);
  Move(FData[FTables.Cff.Start], Bytes[0], FTables.Cff.Length);
  FCff := TCffFontProgram.Load(Bytes);
  if FCff = nil then
    Exit;
  FGlyphCount := FCff.GlyphCount;
  FFontMatrix := FCff.FontMatrix;
  Result := True;
end;

procedure TTrueTypeFontProgram.ReadMetrics;
var
  Available: QWord;
begin
  Available := FTables.Hmtx.Length div 4;
  if Has(FTables.Hhea, 0, 36) then
    FAdvanceCount := ReadUnsigned16(FTables.Hhea, 34)
  else
    FAdvanceCount := Available;
  if FAdvanceCount > Available then
    FAdvanceCount := Available;
  if FAdvanceCount > LongWord(FGlyphCount) then
    FAdvanceCount := FGlyphCount;
end;

procedure TTrueTypeFontProgram.FindCharacterMaps;
const
  UnicodeOrder: array[0..5, 0..1] of LongInt = ((3, 10), (0, 6), (0, 4), (3, 1), (0, 3), (0, -1));
var
  Index: LongInt;
  Subtable: TCharacterMapSubtable;
begin
  FUnicodeMaps := nil;
  for Index := 0 to High(UnicodeOrder) do
  begin
    Subtable := FindCharacterMapSubtable(FTables.Cmap, UnicodeOrder[Index, 0], UnicodeOrder[Index, 1]);
    if Subtable.Present then
    begin
      SetLength(FUnicodeMaps, Length(FUnicodeMaps) + 1);
      FUnicodeMaps[High(FUnicodeMaps)] := Subtable;
    end;
  end;
  FSymbolMap := FindCharacterMapSubtable(FTables.Cmap, 3, 0);
  FMacRomanMap := FindCharacterMapSubtable(FTables.Cmap, 1, 0);
end;

function TTrueTypeFontProgram.HmtxAdvance(Glyph: LongInt; out Advance: LongWord): Boolean;
begin
  Advance := 0;
  Result := (FAdvanceCount > 0) and (Glyph >= 0) and (Glyph < FGlyphCount);
  if not Result then
    Exit;
  if LongWord(Glyph) >= FAdvanceCount then
    Glyph := FAdvanceCount - 1;
  Advance := ReadUnsigned16(FTables.Hmtx, 4 * QWord(Glyph));
end;

function TTrueTypeFontProgram.LeftSideBearing(Glyph: LongInt; out Bearing: LongInt): Boolean;
var
  Offset: QWord;
begin
  Bearing := 0;
  if (FAdvanceCount = 0) or (Glyph < 0) then
    Exit(False);
  if LongWord(Glyph) < FAdvanceCount then
    Offset := 4 * QWord(Glyph) + 2
  else
    Offset := 4 * QWord(FAdvanceCount) + 2 * QWord(LongWord(Glyph) - FAdvanceCount);
  Result := Has(FTables.Hmtx, Offset, 2);
  if Result then
    Bearing := ReadSigned16(FTables.Hmtx, Offset);
end;

function TTrueTypeFontProgram.GlyphCount: LongInt;
begin
  Result := FGlyphCount;
end;

function TTrueTypeFontProgram.GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean;
var
  BoxLeft: LongInt;
  Bearing: LongInt;
  Shift: LongInt;
  Index: LongInt;
begin
  if FCff <> nil then
    Exit(FCff.GlyphOutline(Glyph, Outline));
  ClearOutline(Outline);
  if (Glyph < 0) or (Glyph >= FGlyphCount) then
    Exit(False);
  Result := ReadGlyphOutline(FLocations, Glyph, Outline);
  if not Result or not ReadGlyphBoxLeft(FLocations, Glyph, BoxLeft) or not LeftSideBearing(Glyph, Bearing) then
    Exit;
  Shift := Bearing - BoxLeft;
  if Shift <> 0 then
    for Index := 0 to Outline.PointCount - 1 do
      Outline.Points[Index].X := Outline.Points[Index].X + Shift;
end;

function TTrueTypeFontProgram.GlyphAdvance(Glyph: LongInt): Double;
var
  Advance: LongWord;
begin
  if not HmtxAdvance(Glyph, Advance) then
  begin
    if FCff <> nil then
      Exit(FCff.GlyphAdvance(Glyph));
    Exit(0);
  end;
  Result := Advance;
  { An OpenType CFF program's outlines are in CFF units, hmtx in the em's. }
  if (FCff <> nil) and (Abs(FFontMatrix[0]) > 1E-12) then
    Result := Advance / FUnitsPerEm / FFontMatrix[0];
end;

function TTrueTypeFontProgram.GlyphForName(const Name: string): LongInt;
begin
  Result := FNames.GlyphForName(Name);
  if (Result < 0) and (FCff <> nil) then
    Result := FCff.GlyphForName(Name);
  if Result >= FGlyphCount then
    Result := -1;
end;

function TTrueTypeFontProgram.GlyphName(Glyph: LongInt): string;
begin
  Result := FNames.GlyphName(Glyph);
  if (Result = '') and (FCff <> nil) then
    Result := FCff.GlyphName(Glyph);
end;

function TTrueTypeFontProgram.GlyphForBuiltInCode(Code: LongInt): LongInt;
begin
  if FCff <> nil then
    Result := FCff.GlyphForBuiltInCode(Code)
  else
    Result := -1;
end;

function TTrueTypeFontProgram.BuiltInCodeName(Code: LongInt): string;
begin
  if FCff <> nil then
    Result := FCff.BuiltInCodeName(Code)
  else
    Result := '';
end;

function TTrueTypeFontProgram.GlyphForCid(Cid: LongInt): LongInt;
begin
  if FCff <> nil then
    Result := FCff.GlyphForCid(Cid)
  else
    Result := -1;
end;

function TTrueTypeFontProgram.IsCidKeyed: Boolean;
begin
  Result := (FCff <> nil) and FCff.IsCidKeyed;
end;

function TTrueTypeFontProgram.GlyphForCharacter(Kind: TCharacterMapKind; Code: LongWord): LongInt;
var
  Index: LongInt;
  Glyph: LongWord;
begin
  Glyph := 0;
  case Kind of
    CharacterMapUnicode:
      for Index := 0 to High(FUnicodeMaps) do
      begin
        Glyph := LookUpCharacter(FUnicodeMaps[Index], Code);
        if Glyph <> 0 then
          Break;
      end;
    CharacterMapSymbol:
      Glyph := LookUpCharacter(FSymbolMap, Code);
    CharacterMapMacRoman:
      Glyph := LookUpCharacter(FMacRomanMap, Code);
  end;
  if (Glyph = 0) or (Glyph >= LongWord(FGlyphCount)) then
    Result := -1
  else
    Result := Glyph;
end;

function TTrueTypeFontProgram.HasCharacterMap(Kind: TCharacterMapKind): Boolean;
begin
  case Kind of
    CharacterMapUnicode: Result := Length(FUnicodeMaps) > 0;
    CharacterMapSymbol: Result := FSymbolMap.Present;
    CharacterMapMacRoman: Result := FMacRomanMap.Present;
  else
    Result := False;
  end;
end;

function TTrueTypeFontProgram.IsCff: Boolean;
begin
  Result := FCff <> nil;
end;

{ System fonts }

function ReadFontFile(const Path: string): TBytes;
var
  Stream: TFileStream;
  Size: Int64;
begin
  Result := nil;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      Size := Stream.Size;
      if (Size <= 0) or (Size > MaximumSystemFontFileSize) then
        Exit;
      SetLength(Result, Size);
      Stream.ReadBuffer(Result[0], Size);
    finally
      Stream.Free;
    end;
  except
    Result := nil;
  end;
end;

function LoadSystemFontProgram(const Path: string): TPdfFontProgram;
var
  Data: TBytes;
  Version: LongWord;
begin
  Result := nil;
  Data := ReadFontFile(Path);
  if Length(Data) < 4 then
    Exit;
  Version := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
  case Version of
    $00010000, $74727565 { true }, $4F54544F { OTTO }, CollectionTag:
      Result := TTrueTypeFontProgram.Load(Data);
  else
    if (Data[0] = Ord('%')) and (Data[1] = Ord('!')) or (Data[0] = $80) then
      Result := TType1FontProgram.Load(Data)
    else if Data[0] = 1 then
      Result := TCffFontProgram.Load(Data);
  end;
end;

end.
