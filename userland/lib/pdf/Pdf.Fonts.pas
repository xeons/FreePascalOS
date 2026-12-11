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
  PDF fonts (ISO 32000-1, 9.5 to 9.10): what a string shows.

  A font turns the bytes of a string into glyphs: each with its code,
  the glyph of the font program that draws it, its width (text space
  units, so 0.5 for a glyph 500 units wide), whether it is the single
  byte 32 (word spacing applies) and the Unicode text it stands for.

  Simple fonts (Type1, MMType1, TrueType) read one byte a code and find
  glyphs through the encoding (9.6.6): Type 1 and CFF programs by glyph
  name, TrueType programs through their character maps. Type0 fonts
  read codes through their CMap, codes become CIDs and CIDs glyphs
  (CIDToGIDMap for TrueType, the charset for CFF). Type3 fonts draw
  each glyph with a content stream from CharProcs (the renderer runs
  it).

  Fonts without a program use a substitute (Pdf.FontSubstitution),
  each glyph scaled across so its width is what the PDF says. Text
  comes from ToUnicode first, then glyph names, then a CID collection's
  Unicode map.

  Glyph outlines are cached as paths in glyph space (TGlyphPath, the
  program's units with the font matrix applied, so 1 is the text size).
}
unit Pdf.Fonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  SyncObjs,
  Drawing.Paths,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Encodings,
  Pdf.FontPrograms,
  Pdf.CMaps;

type
  TPdfFontKind = (FontKindType1, FontKindTrueType, FontKindType3, FontKindType0);

  TPdfGlyph = record
    Code: LongWord;
    ByteCount: LongInt;
    { The program's glyph (-1 if none); for Type 3 the code. }
    Glyph: LongInt;
    { Horizontal advance in text space units (vertical fonts: Height). }
    Width: Double;
    { Vertical writing: the advance (negative goes down) and the origin
      offset, text space units. }
    Height: Double;
    OriginX: Double;
    OriginY: Double;
    IsSpace: Boolean;
    Text: string;
  end;

  { A glyph's outline in glyph space, closed contours. }
  TGlyphPath = record
    Path: TPath;
    Valid: Boolean;
  end;
  PGlyphPath = ^TGlyphPath;

  TPdfFont = class
  private
    FDocument: TPdfDocument;
    FDictionary: TPdfObject;
    FKind: TPdfFontKind;
    FBaseName: string;
    FProgram: TPdfFontProgram;
    FOwnsProgram: Boolean;
    FSubstituted: Boolean;
    FSymbolic: Boolean;
    { Simple fonts. }
    FEncoding: TEncodingNames;
    FHasEncoding: Boolean;
    FGlyphOfCode: array[0..255] of LongInt;
    FWidths: array[0..255] of Double;
    FHasWidth: array[0..255] of Boolean;
    FMissingWidth: Double;
    { Type 0. }
    FCMap: TPdfCMap;
    FToUnicode: TPdfCMap;
    FCidUnicode: TPdfCMap;
    FCidToGlyph: array of Word;
    FIdentityCidToGlyph: Boolean;
    FCidWidths: array of record
      First, Last: LongInt;
      Width: Double;
    end;
    FDefaultWidth: Double;
    FVertical: Boolean;
    FDefaultVerticalY, FDefaultVerticalAdvance: Double;
    FCidVertical: array of record
      First, Last: LongInt;
      Advance, OriginX, OriginY: Double;
    end;
    FSubstituteUnicode: Boolean;
    { Type 3. }
    FFontMatrix: TPdfMatrix;
    FCharProcs: TPdfObject;
    FResources: TPdfObject;
    FGlyphMatrix: TPdfMatrix;
    FPaths: array of PGlyphPath;
    FLock: TCriticalSection;
    procedure LoadSimple;
    procedure LoadType0;
    procedure LoadType3;
    function LoadEmbeddedProgram(Descriptor: TPdfObject): TPdfFontProgram;
    procedure LoadSubstitute(Descriptor: TPdfObject; CidKeyed: Boolean);
    procedure ReadEncoding;
    procedure ReadSimpleWidths;
    procedure ReadCidWidths(Descendant: TPdfObject);
    procedure ResolveSimpleGlyphs;
    function TrueTypeGlyphOfCode(Code: LongInt): LongInt;
    function CidOfCode(Code: LongWord; ByteCount: LongInt): LongInt;
    function GlyphOfCid(Cid: LongInt): LongInt;
    function CidWidth(Cid: LongInt): Double;
    procedure CidVerticalMetrics(Cid: LongInt; Width: Double; var Glyph: TPdfGlyph);
    function SimpleText(Code: LongInt): string;
    function SubstituteScale(Glyph: LongInt; Width: Double): Double;
  public
    constructor Create(Document: TPdfDocument; Dictionary: TPdfObject);
    destructor Destroy; override;
    { The next glyph of Text from Position (0-based); False at the end. }
    function NextGlyph(const Text: RawByteString; var Position: LongInt; out Glyph: TPdfGlyph): Boolean;
    { The outline of a glyph in glyph space (nil if it has none). The
      path stays valid as long as the font. HorizontalScale stretches
      substitutes to the PDF's widths. }
    function GlyphPath(Glyph: LongInt; out HorizontalScale: Double; Width: Double): PGlyphPath;
    { Type 3: the glyph procedure for a code (nil if none). }
    function CharProc(Code: LongInt): TPdfObject;
    property Kind: TPdfFontKind read FKind;
    property BaseName: string read FBaseName;
    property FontProgram: TPdfFontProgram read FProgram;
    property Substituted: Boolean read FSubstituted;
    property Vertical: Boolean read FVertical;
    { Type 3: glyph space to text space, and the resources. }
    property FontMatrix: TPdfMatrix read FFontMatrix;
    property Resources: TPdfObject read FResources;
    property Dictionary: TPdfObject read FDictionary;
  end;

  { The fonts of a document, loaded once each and shared; thread-safe. }
  TPdfFontCache = class
  private
    FDocument: TPdfDocument;
    FFonts: TList;
    FLock: TCriticalSection;
  public
    constructor Create(Document: TPdfDocument);
    destructor Destroy; override;
    function FontFor(Dictionary: TPdfObject): TPdfFont;
  end;

implementation

uses
  Math,
  Font.Outlines,
  Pdf.CffFonts,
  Pdf.Type1Fonts,
  Pdf.TrueTypeFonts,
  Pdf.FontSubstitution,
  Pdf.TextStrings;

const
  MaximumGlyphs = 65536;
  FlagFixedPitch = 1;
  FlagSerif = 2;
  FlagSymbolic = 4;
  FlagItalic = 64;
  FlagForceBold = 1 shl 18;

function ByteText(const Value: TPdfObject): TBytes;
begin
  Result := nil;
  if (Value = nil) or (Value.Kind <> PdfString) then
    Exit;
  SetLength(Result, Length(Value.Text));
  if Length(Result) > 0 then
    Move(Value.Text[1], Result[0], Length(Result));
end;

constructor TPdfFont.Create(Document: TPdfDocument; Dictionary: TPdfObject);
var
  Subtype: string;
  Code: LongInt;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FDocument := Document;
  FDictionary := Dictionary;
  FFontMatrix := PdfMatrix(0.001, 0, 0, 0.001, 0, 0);
  FGlyphMatrix := FFontMatrix;
  for Code := 0 to 255 do
    FGlyphOfCode[Code] := -1;
  FBaseName := StripSubsetTag(Document.GetName(Dictionary, 'BaseFont'));
  Subtype := Document.GetName(Dictionary, 'Subtype');
  try
    if Subtype = 'Type0' then
      LoadType0
    else if Subtype = 'Type3' then
      LoadType3
    else
      LoadSimple;
  except
    on Exception do
      ;
  end;
end;

destructor TPdfFont.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPaths) do
    if FPaths[Index] <> nil then
      Dispose(FPaths[Index]);
  if FOwnsProgram then
    FProgram.Free;
  FCMap.Free;
  FToUnicode.Free;
  FLock.Free;
  inherited Destroy;
end;

function TPdfFont.LoadEmbeddedProgram(Descriptor: TPdfObject): TPdfFontProgram;
var
  Stream: TPdfObject;
  Data: TBytes;
  Subtype: string;
begin
  Result := nil;
  if Descriptor = nil then
    Exit;
  Stream := FDocument.Get(Descriptor, 'FontFile');
  if (Stream <> nil) and (Stream.Kind = PdfStream) then
  begin
    Data := FDocument.StreamData(Stream);
    Result := TType1FontProgram.Load(Data, FDocument.GetInteger(Stream, 'Length1', 0),
      FDocument.GetInteger(Stream, 'Length2', 0));
    if Result = nil then
      Result := TCffFontProgram.Load(Data);
    Exit;
  end;
  Stream := FDocument.Get(Descriptor, 'FontFile2');
  if (Stream <> nil) and (Stream.Kind = PdfStream) then
  begin
    Data := FDocument.StreamData(Stream);
    Result := TTrueTypeFontProgram.Load(Data);
    if Result = nil then
      Result := TCffFontProgram.Load(Data);
    Exit;
  end;
  Stream := FDocument.Get(Descriptor, 'FontFile3');
  if (Stream <> nil) and (Stream.Kind = PdfStream) then
  begin
    Data := FDocument.StreamData(Stream);
    Subtype := FDocument.GetName(Stream, 'Subtype');
    if Subtype = 'OpenType' then
      Result := TTrueTypeFontProgram.Load(Data)
    else
      Result := TCffFontProgram.Load(Data);
    if Result = nil then
      Result := TTrueTypeFontProgram.Load(Data);
    if Result = nil then
      Result := TType1FontProgram.Load(Data);
  end;
end;

procedure TPdfFont.LoadSubstitute(Descriptor: TPdfObject; CidKeyed: Boolean);
var
  Style: TSubstituteStyle;
  Flags: Int64;
  SubstituteKind: TSubstituteKind;
  Standard: string;
begin
  FillChar(Style, SizeOf(Style), 0);
  Flags := 0;
  if Descriptor <> nil then
  begin
    Flags := FDocument.GetInteger(Descriptor, 'Flags', 0);
    Style.FixedPitch := (Flags and FlagFixedPitch) <> 0;
    Style.Serif := (Flags and FlagSerif) <> 0;
    Style.Italic := ((Flags and FlagItalic) <> 0) or (FDocument.GetNumber(Descriptor, 'ItalicAngle', 0) <> 0);
    Style.Bold := ((Flags and FlagForceBold) <> 0) or (FDocument.GetNumber(Descriptor, 'FontWeight', 400) >= 600);
    Style.Symbolic := (Flags and FlagSymbolic) <> 0;
  end;
  Standard := StandardFontName(FBaseName);
  if Standard <> '' then
  begin
    FillChar(Style, SizeOf(Style), 0);
    StyleFromName(Standard, Style);
    SubstituteKind := SubstituteKindOf(Standard, Style);
  end
  else
  begin
    StyleFromName(FBaseName, Style);
    SubstituteKind := SubstituteKindOf(FBaseName, Style);
  end;
  if CidKeyed then
    SubstituteKind := SubstituteCjk;
  FProgram := SubstituteProgram(SubstituteKind, Style.Bold, Style.Italic);
  FOwnsProgram := False;
  FSubstituted := True;
  if SubstituteKind in [SubstituteSymbol, SubstituteDingbats] then
    FSymbolic := True;
end;

procedure TPdfFont.ReadEncoding;
var
  EncodingObject, Differences, Item: TPdfObject;
  Base: PEncodingNames;
  Index, Code: LongInt;
  Standard: string;
begin
  { The base: the program's own encoding for symbolic and embedded
    Type 1 fonts, StandardEncoding otherwise. }
  Standard := StandardFontName(FBaseName);
  if Standard = 'Symbol' then
    FEncoding := SymbolEncodingNames
  else if Standard = 'ZapfDingbats' then
    FEncoding := ZapfDingbatsEncodingNames
  else if (FProgram <> nil) and not FSubstituted and (FKind = FontKindType1) then
  begin
    for Code := 0 to 255 do
      FEncoding[Code] := FProgram.BuiltInCodeName(Code);
    FHasEncoding := True;
    for Code := 0 to 255 do
      if FEncoding[Code] <> '' then
        Break
      else if Code = 255 then
        FEncoding := StandardEncodingNames;
  end
  else if FSymbolic and (FKind = FontKindType1) and (FProgram <> nil) then
  begin
    for Code := 0 to 255 do
      FEncoding[Code] := FProgram.BuiltInCodeName(Code);
  end
  else
    FEncoding := StandardEncodingNames;
  EncodingObject := FDocument.Get(FDictionary, 'Encoding');
  if EncodingObject = nil then
    Exit;
  FHasEncoding := True;
  if EncodingObject.Kind = PdfName then
  begin
    Base := EncodingNamed(EncodingObject.Text);
    if Base <> nil then
      FEncoding := Base^;
    Exit;
  end;
  if not EncodingObject.IsDictionaryLike then
    Exit;
  Base := EncodingNamed(FDocument.GetName(EncodingObject, 'BaseEncoding'));
  if Base <> nil then
    FEncoding := Base^
  else if FSubstituted and not FSymbolic and (FKind <> FontKindType3) then
    FEncoding := StandardEncodingNames;
  Differences := FDocument.GetArray(EncodingObject, 'Differences');
  if Differences = nil then
    Exit;
  Code := 0;
  for Index := 0 to Differences.Count - 1 do
  begin
    Item := FDocument.ArrayItem(Differences, Index);
    if Item = nil then
      Continue;
    if Item.Kind = PdfNumber then
      Code := Trunc(Item.NumberValue)
    else if Item.Kind = PdfName then
    begin
      if (Code >= 0) and (Code <= 255) then
        FEncoding[Code] := Item.Text;
      Inc(Code);
    end;
  end;
end;

procedure TPdfFont.ReadSimpleWidths;
var
  Widths, Descriptor: TPdfObject;
  First, Index, Code: LongInt;
  Scale: Double;
begin
  Descriptor := FDocument.GetDictionary(FDictionary, 'FontDescriptor');
  FMissingWidth := 0;
  if Descriptor <> nil then
    FMissingWidth := FDocument.GetNumber(Descriptor, 'MissingWidth', 0);
  if FKind = FontKindType3 then
    Scale := 1
  else
    Scale := 0.001;
  FMissingWidth := FMissingWidth * Scale;
  Widths := FDocument.GetArray(FDictionary, 'Widths');
  if Widths = nil then
    Exit;
  First := FDocument.GetInteger(FDictionary, 'FirstChar', 0);
  for Index := 0 to Widths.Count - 1 do
  begin
    Code := First + Index;
    if (Code < 0) or (Code > 255) then
      Continue;
    FWidths[Code] := FDocument.ArrayNumber(Widths, Index, 0) * Scale;
    FHasWidth[Code] := True;
  end;
end;

function TPdfFont.TrueTypeGlyphOfCode(Code: LongInt): LongInt;
var
  Name: string;
  Unicode: LongWord;
  MacCode: LongInt;
begin
  Result := -1;
  if FProgram = nil then
    Exit;
  Name := '';
  if FHasEncoding or not FSymbolic then
    Name := FEncoding[Code];
  { Symbolic fonts, or no encoding: the (3,0) or (1,0) map by code. }
  if (FSymbolic or not FHasEncoding) and FProgram.HasCharacterMap(CharacterMapSymbol) then
  begin
    Result := FProgram.GlyphForCharacter(CharacterMapSymbol, Code);
    if Result <= 0 then
      Result := FProgram.GlyphForCharacter(CharacterMapSymbol, $F000 + Code);
    if Result <= 0 then
      Result := FProgram.GlyphForCharacter(CharacterMapSymbol, $F100 + Code);
    if Result <= 0 then
      Result := FProgram.GlyphForCharacter(CharacterMapSymbol, $F200 + Code);
    if Result > 0 then
      Exit;
  end;
  if (Name <> '') and FProgram.HasCharacterMap(CharacterMapUnicode) then
  begin
    Unicode := GlyphNameToUnicode(Name);
    if Unicode <> 0 then
    begin
      Result := FProgram.GlyphForCharacter(CharacterMapUnicode, Unicode);
      if Result > 0 then
        Exit;
    end;
  end;
  if (Name = '') and FProgram.HasCharacterMap(CharacterMapUnicode) and not FSymbolic then
  begin
    Result := FProgram.GlyphForCharacter(CharacterMapUnicode, Code);
    if Result > 0 then
      Exit;
  end;
  if FProgram.HasCharacterMap(CharacterMapMacRoman) then
  begin
    MacCode := Code;
    if Name <> '' then
    begin
      MacCode := CodeOfName(MacRomanEncodingNames, Name);
      if MacCode < 0 then
        MacCode := Code;
    end;
    Result := FProgram.GlyphForCharacter(CharacterMapMacRoman, MacCode);
    if Result > 0 then
      Exit;
  end;
  if Name <> '' then
  begin
    Result := FProgram.GlyphForName(Name);
    if Result > 0 then
      Exit;
  end;
  if FProgram.HasCharacterMap(CharacterMapUnicode) then
  begin
    Result := FProgram.GlyphForCharacter(CharacterMapUnicode, Code);
    if Result > 0 then
      Exit;
  end;
  if FProgram.HasCharacterMap(CharacterMapSymbol) then
  begin
    Result := FProgram.GlyphForCharacter(CharacterMapSymbol, $F000 + Code);
    if Result > 0 then
      Exit;
  end;
  { No usable map at all: codes are glyph indices. }
  if not FProgram.HasCharacterMap(CharacterMapUnicode) and not FProgram.HasCharacterMap(CharacterMapSymbol) and
    not FProgram.HasCharacterMap(CharacterMapMacRoman) and (Code < FProgram.GlyphCount) then
    Result := Code
  else
    Result := -1;
end;

procedure TPdfFont.ResolveSimpleGlyphs;
var
  Code: LongInt;
  Name: string;
  Unicode: LongWord;
begin
  if FProgram = nil then
    Exit;
  for Code := 0 to 255 do
  begin
    if (FKind = FontKindTrueType) and not FSubstituted then
    begin
      FGlyphOfCode[Code] := TrueTypeGlyphOfCode(Code);
      Continue;
    end;
    Name := FEncoding[Code];
    FGlyphOfCode[Code] := -1;
    if Name <> '' then
      FGlyphOfCode[Code] := FProgram.GlyphForName(Name);
    if (FGlyphOfCode[Code] <= 0) and not FHasEncoding then
      FGlyphOfCode[Code] := FProgram.GlyphForBuiltInCode(Code);
    if (FGlyphOfCode[Code] <= 0) and (Name <> '') and FProgram.HasCharacterMap(CharacterMapUnicode) then
    begin
      Unicode := GlyphNameToUnicode(Name);
      if Unicode <> 0 then
        FGlyphOfCode[Code] := FProgram.GlyphForCharacter(CharacterMapUnicode, Unicode);
    end;
    if (FGlyphOfCode[Code] <= 0) and (FKind = FontKindTrueType) then
      FGlyphOfCode[Code] := TrueTypeGlyphOfCode(Code);
    if FGlyphOfCode[Code] = 0 then
      FGlyphOfCode[Code] := -1;
  end;
end;

procedure TPdfFont.LoadSimple;
var
  Descriptor, ToUnicodeObject: TPdfObject;
  Subtype: string;
  Flags: Int64;
  Code: LongInt;
begin
  Subtype := FDocument.GetName(FDictionary, 'Subtype');
  if Subtype = 'TrueType' then
    FKind := FontKindTrueType
  else
    FKind := FontKindType1;
  Descriptor := FDocument.GetDictionary(FDictionary, 'FontDescriptor');
  Flags := 0;
  if Descriptor <> nil then
    Flags := FDocument.GetInteger(Descriptor, 'Flags', 0);
  FSymbolic := (Flags and FlagSymbolic) <> 0;
  FProgram := LoadEmbeddedProgram(Descriptor);
  FOwnsProgram := FProgram <> nil;
  if FProgram = nil then
    LoadSubstitute(Descriptor, False)
  else if FProgram is TTrueTypeFontProgram then
  begin
    if TTrueTypeFontProgram(FProgram).IsCff then
      FKind := FontKindType1
    else
      FKind := FontKindTrueType;
  end
  else
    FKind := FontKindType1;
  ReadEncoding;
  ReadSimpleWidths;
  ResolveSimpleGlyphs;
  if FProgram <> nil then
    for Code := 0 to 255 do
      if not FHasWidth[Code] and (FGlyphOfCode[Code] >= 0) and (FDocument.GetArray(FDictionary, 'Widths') = nil) then
      begin
        FWidths[Code] := FProgram.GlyphAdvance(FGlyphOfCode[Code]) * FProgram.FontMatrix[0];
        FHasWidth[Code] := True;
      end;
  ToUnicodeObject := FDocument.Get(FDictionary, 'ToUnicode');
  if ToUnicodeObject <> nil then
    FToUnicode := LoadCMap(FDocument, ToUnicodeObject);
end;

procedure TPdfFont.LoadType3;
var
  Code: LongInt;
  ToUnicodeObject: TPdfObject;
begin
  FKind := FontKindType3;
  FFontMatrix := FDocument.GetMatrix(FDictionary, 'FontMatrix');
  if not IsFiniteMatrix(FFontMatrix) or ((FFontMatrix.A = 0) and (FFontMatrix.B = 0)) then
    FFontMatrix := PdfMatrix(0.001, 0, 0, 0.001, 0, 0);
  FCharProcs := FDocument.GetDictionary(FDictionary, 'CharProcs');
  FResources := FDocument.GetDictionary(FDictionary, 'Resources');
  for Code := 0 to 255 do
    FEncoding[Code] := '';
  ReadEncoding;
  ReadSimpleWidths;
  { Widths are in glyph space. }
  for Code := 0 to 255 do
    FWidths[Code] := FWidths[Code] * FFontMatrix.A;
  FMissingWidth := FMissingWidth * FFontMatrix.A;
  ToUnicodeObject := FDocument.Get(FDictionary, 'ToUnicode');
  if ToUnicodeObject <> nil then
    FToUnicode := LoadCMap(FDocument, ToUnicodeObject);
end;

procedure TPdfFont.ReadCidWidths(Descendant: TPdfObject);
var
  Widths, Item, Inner: TPdfObject;
  Index, Inside, First, Count: LongInt;
  VerticalWidths: TPdfObject;
  Defaults: TPdfObject;
begin
  FDefaultWidth := FDocument.GetNumber(Descendant, 'DW', 1000) * 0.001;
  Widths := FDocument.GetArray(Descendant, 'W');
  Count := 0;
  if Widths <> nil then
  begin
    Index := 0;
    while (Index + 1 < Widths.Count) and (Count < 1000000) do
    begin
      First := Trunc(FDocument.ArrayNumber(Widths, Index, 0));
      Item := FDocument.ArrayItem(Widths, Index + 1);
      if Item = nil then
        Break;
      if Item.Kind = PdfArray then
      begin
        for Inside := 0 to Item.Count - 1 do
        begin
          SetLength(FCidWidths, Count + 1);
          FCidWidths[Count].First := First + Inside;
          FCidWidths[Count].Last := First + Inside;
          FCidWidths[Count].Width := FDocument.ArrayNumber(Item, Inside, 0) * 0.001;
          Inc(Count);
        end;
        Inc(Index, 2);
      end
      else
      begin
        if Index + 2 >= Widths.Count then
          Break;
        SetLength(FCidWidths, Count + 1);
        FCidWidths[Count].First := First;
        FCidWidths[Count].Last := Trunc(FDocument.ArrayNumber(Widths, Index + 1, 0));
        FCidWidths[Count].Width := FDocument.ArrayNumber(Widths, Index + 2, 0) * 0.001;
        Inc(Count);
        Inc(Index, 3);
      end;
    end;
  end;
  FDefaultVerticalY := 0.88;
  FDefaultVerticalAdvance := -1;
  Defaults := FDocument.GetArray(Descendant, 'DW2');
  if (Defaults <> nil) and (Defaults.Count >= 2) then
  begin
    FDefaultVerticalY := FDocument.ArrayNumber(Defaults, 0, 880) * 0.001;
    FDefaultVerticalAdvance := FDocument.ArrayNumber(Defaults, 1, -1000) * 0.001;
  end;
  VerticalWidths := FDocument.GetArray(Descendant, 'W2');
  if VerticalWidths = nil then
    Exit;
  Count := 0;
  Index := 0;
  while (Index + 1 < VerticalWidths.Count) and (Count < 1000000) do
  begin
    First := Trunc(FDocument.ArrayNumber(VerticalWidths, Index, 0));
    Inner := FDocument.ArrayItem(VerticalWidths, Index + 1);
    if Inner = nil then
      Break;
    if Inner.Kind = PdfArray then
    begin
      Inside := 0;
      while Inside + 2 < Inner.Count do
      begin
        SetLength(FCidVertical, Count + 1);
        FCidVertical[Count].First := First + Inside div 3;
        FCidVertical[Count].Last := First + Inside div 3;
        FCidVertical[Count].Advance := FDocument.ArrayNumber(Inner, Inside, -1000) * 0.001;
        FCidVertical[Count].OriginX := FDocument.ArrayNumber(Inner, Inside + 1, 0) * 0.001;
        FCidVertical[Count].OriginY := FDocument.ArrayNumber(Inner, Inside + 2, 0) * 0.001;
        Inc(Count);
        Inc(Inside, 3);
      end;
      Inc(Index, 2);
    end
    else
    begin
      if Index + 4 >= VerticalWidths.Count then
        Break;
      SetLength(FCidVertical, Count + 1);
      FCidVertical[Count].First := First;
      FCidVertical[Count].Last := Trunc(FDocument.ArrayNumber(VerticalWidths, Index + 1, 0));
      FCidVertical[Count].Advance := FDocument.ArrayNumber(VerticalWidths, Index + 2, -1000) * 0.001;
      FCidVertical[Count].OriginX := FDocument.ArrayNumber(VerticalWidths, Index + 3, 0) * 0.001;
      FCidVertical[Count].OriginY := FDocument.ArrayNumber(VerticalWidths, Index + 4, 0) * 0.001;
      Inc(Count);
      Inc(Index, 5);
    end;
  end;
end;

procedure TPdfFont.LoadType0;
var
  Descendants, Descendant, Descriptor, Map, SystemInfo, ToUnicodeObject: TPdfObject;
  Data: TBytes;
  Index: LongInt;
  Registry, Ordering: string;
begin
  FKind := FontKindType0;
  FCMap := LoadCMap(FDocument, FDocument.Get(FDictionary, 'Encoding'));
  if FCMap = nil then
    FCMap := LoadPredefinedCMap('Identity-H');
  FVertical := (FCMap <> nil) and FCMap.IsVertical;
  Descendants := FDocument.GetArray(FDictionary, 'DescendantFonts');
  Descendant := nil;
  if (Descendants <> nil) and (Descendants.Count > 0) then
    Descendant := FDocument.ArrayItem(Descendants, 0)
  else
    Descendant := FDocument.GetDictionary(FDictionary, 'DescendantFonts');
  if (Descendant = nil) or not Descendant.IsDictionaryLike then
  begin
    FDefaultWidth := 1;
    Exit;
  end;
  ReadCidWidths(Descendant);
  Descriptor := FDocument.GetDictionary(Descendant, 'FontDescriptor');
  FProgram := LoadEmbeddedProgram(Descriptor);
  FOwnsProgram := FProgram <> nil;
  Registry := '';
  Ordering := '';
  SystemInfo := FDocument.GetDictionary(Descendant, 'CIDSystemInfo');
  if SystemInfo <> nil then
  begin
    Registry := FDocument.GetString(SystemInfo, 'Registry');
    Ordering := FDocument.GetString(SystemInfo, 'Ordering');
  end;
  if FProgram = nil then
  begin
    if (Ordering = 'Japan1') or (Ordering = 'GB1') or (Ordering = 'CNS1') or (Ordering = 'Korea1') or
      (Ordering = 'KR') then
    begin
      LoadSubstitute(Descriptor, True);
      FSubstituteUnicode := True;
    end
    else
    begin
      LoadSubstitute(Descriptor, False);
      FSubstituteUnicode := True;
    end;
  end;
  if (Registry <> '') and (Ordering <> '') and (Ordering <> 'Identity') then
    FCidUnicode := CidToUnicodeMap(Registry, Ordering);
  if (FProgram <> nil) and not FSubstituted and not FProgram.IsCidKeyed then
  begin
    { CIDToGIDMap (TrueType descendants). }
    Map := FDocument.Get(Descendant, 'CIDToGIDMap');
    FIdentityCidToGlyph := True;
    if (Map <> nil) and (Map.Kind = PdfStream) then
    begin
      Data := FDocument.StreamData(Map);
      SetLength(FCidToGlyph, Min(Length(Data) div 2, MaximumGlyphs));
      for Index := 0 to High(FCidToGlyph) do
        FCidToGlyph[Index] := Data[2 * Index] shl 8 or Data[2 * Index + 1];
      FIdentityCidToGlyph := False;
    end;
  end;
  ToUnicodeObject := FDocument.Get(FDictionary, 'ToUnicode');
  if ToUnicodeObject <> nil then
    FToUnicode := LoadCMap(FDocument, ToUnicodeObject);
end;

function TPdfFont.CidOfCode(Code: LongWord; ByteCount: LongInt): LongInt;
begin
  if FCMap <> nil then
    Result := FCMap.CidOf(Code, ByteCount)
  else
    Result := Code;
  if Result < 0 then
    Result := 0;
end;

function TPdfFont.GlyphOfCid(Cid: LongInt): LongInt;
var
  Text: string;
  CodePoint: LongWord;
begin
  Result := -1;
  if FProgram = nil then
    Exit;
  if FSubstituteUnicode then
  begin
    { No program: the collection's Unicode map, then the substitute's
      character map. }
    Text := '';
    if FCidUnicode <> nil then
      Text := FCidUnicode.UnicodeOf(Cid, 2);
    if Text = '' then
      Exit;
    CodePoint := Utf8FirstCodePoint(Text);
    Result := FProgram.GlyphForCharacter(CharacterMapUnicode, CodePoint);
    Exit;
  end;
  if FProgram.IsCidKeyed then
    Exit(FProgram.GlyphForCid(Cid));
  if FIdentityCidToGlyph then
    Result := Cid
  else if (Cid >= 0) and (Cid < Length(FCidToGlyph)) then
    Result := FCidToGlyph[Cid]
  else
    Result := 0;
end;

function TPdfFont.CidWidth(Cid: LongInt): Double;
var
  Index: LongInt;
begin
  for Index := 0 to High(FCidWidths) do
    if (Cid >= FCidWidths[Index].First) and (Cid <= FCidWidths[Index].Last) then
      Exit(FCidWidths[Index].Width);
  Result := FDefaultWidth;
end;

procedure TPdfFont.CidVerticalMetrics(Cid: LongInt; Width: Double; var Glyph: TPdfGlyph);
var
  Index: LongInt;
begin
  Glyph.Height := FDefaultVerticalAdvance;
  Glyph.OriginX := Width / 2;
  Glyph.OriginY := FDefaultVerticalY;
  for Index := 0 to High(FCidVertical) do
    if (Cid >= FCidVertical[Index].First) and (Cid <= FCidVertical[Index].Last) then
    begin
      Glyph.Height := FCidVertical[Index].Advance;
      Glyph.OriginX := FCidVertical[Index].OriginX;
      Glyph.OriginY := FCidVertical[Index].OriginY;
      Exit;
    end;
end;

function TPdfFont.SimpleText(Code: LongInt): string;
var
  Unicode: LongWord;
  Name: string;
begin
  Result := '';
  Name := FEncoding[Code];
  if (Name = '') and (FProgram <> nil) and (FGlyphOfCode[Code] >= 0) then
    Name := FProgram.GlyphName(FGlyphOfCode[Code]);
  if Name <> '' then
  begin
    Unicode := GlyphNameToUnicode(Name);
    if Unicode <> 0 then
      Exit(CodePointToUtf8(Unicode));
    { Names like g12 or cid12 say nothing; Gnn/nn: try the code. }
  end;
  if (Name = '') and (Code >= 32) and (Code < 127) and not FSymbolic then
    Result := Chr(Code)
  else if FSymbolic and (Code >= 32) and (Code < 127) and (Name = '') then
    Result := Chr(Code);
end;

function TPdfFont.NextGlyph(const Text: RawByteString; var Position: LongInt; out Glyph: TPdfGlyph): Boolean;
var
  Code: LongWord;
  ByteCount, Cid: LongInt;
begin
  FillChar(Glyph, SizeOf(Glyph), 0);
  Glyph.Text := '';
  if Position >= Length(Text) then
    Exit(False);
  if FKind = FontKindType0 then
  begin
    if (FCMap = nil) or not FCMap.NextCode(Text, Position, Code, ByteCount) then
    begin
      Code := Ord(Text[Position + 1]);
      ByteCount := 1;
      Inc(Position);
    end;
    Glyph.Code := Code;
    Glyph.ByteCount := ByteCount;
    Cid := CidOfCode(Code, ByteCount);
    Glyph.Glyph := GlyphOfCid(Cid);
    Glyph.Width := CidWidth(Cid);
    if FVertical then
      CidVerticalMetrics(Cid, Glyph.Width, Glyph);
    Glyph.IsSpace := (ByteCount = 1) and (Code = 32);
    if FToUnicode <> nil then
      Glyph.Text := FToUnicode.UnicodeOf(Code, ByteCount);
    if (Glyph.Text = '') and (FCidUnicode <> nil) then
      Glyph.Text := FCidUnicode.UnicodeOf(Cid, 2);
    if FSubstituteUnicode and (Glyph.Glyph <= 0) and (Glyph.Text <> '') and (FProgram <> nil) then
      Glyph.Glyph := FProgram.GlyphForCharacter(CharacterMapUnicode, Utf8FirstCodePoint(Glyph.Text));
    Exit(True);
  end;
  Code := Ord(Text[Position + 1]);
  Inc(Position);
  Glyph.Code := Code;
  Glyph.ByteCount := 1;
  Glyph.IsSpace := Code = 32;
  if FKind = FontKindType3 then
    Glyph.Glyph := Code
  else
    Glyph.Glyph := FGlyphOfCode[Code];
  if FHasWidth[Code] then
    Glyph.Width := FWidths[Code]
  else
    Glyph.Width := FMissingWidth;
  if FToUnicode <> nil then
    Glyph.Text := FToUnicode.UnicodeOf(Code, 1);
  if Glyph.Text = '' then
    Glyph.Text := SimpleText(Code);
  Result := True;
end;

function TPdfFont.SubstituteScale(Glyph: LongInt; Width: Double): Double;
var
  Advance: Double;
begin
  Result := 1;
  if not FSubstituted or (FProgram = nil) or (Width <= 0) or FSymbolic then
    Exit;
  Advance := FProgram.GlyphAdvance(Glyph) * FProgram.FontMatrix[0];
  if Advance <= 0.01 then
    Exit;
  Result := Width / Advance;
  if (Result > 0.98) and (Result < 1.02) then
    Result := 1;
  if Result < 0.5 then
    Result := 0.5;
  if Result > 1.5 then
    Result := 1.5;
end;

function TPdfFont.GlyphPath(Glyph: LongInt; out HorizontalScale: Double; Width: Double): PGlyphPath;
var
  Outline: TGlyphOutline;
  Entry: PGlyphPath;
  Matrix: TFontMatrix;
  Contour, First, Last: LongInt;

  procedure Place(const OutlinePoint: TOutlinePoint; out X, Y: Double);
  begin
    X := Matrix[0] * OutlinePoint.X + Matrix[2] * OutlinePoint.Y + Matrix[4];
    Y := Matrix[1] * OutlinePoint.X + Matrix[3] * OutlinePoint.Y + Matrix[5];
  end;

  procedure AddContour(var Path: TPath; First, Last: LongInt);
  var
    X, Y, X1, Y1, X2, Y2, StartX, StartY: Double;
    Start, Count, Step, Current: LongInt;
    P, Q: TOutlinePoint;
  begin
    Count := Last - First + 1;
    if Count < 2 then
      Exit;
    { Start on a point on the curve (or between two quadratic controls). }
    Start := -1;
    for Step := 0 to Count - 1 do
      if Outline.Points[First + Step].OnCurve then
      begin
        Start := First + Step;
        Break;
      end;
    if Start < 0 then
    begin
      P := Outline.Points[First];
      Q := Outline.Points[First + 1];
      Place(P, X1, Y1);
      Place(Q, X2, Y2);
      StartX := (X1 + X2) / 2;
      StartY := (Y1 + Y2) / 2;
      Start := First;
      PathMoveTo(Path, StartX, StartY);
      Step := 0;
    end
    else
    begin
      Place(Outline.Points[Start], StartX, StartY);
      PathMoveTo(Path, StartX, StartY);
      Step := 1;
      Start := Start;
    end;
    Current := Step;
    while Current <= Count do
    begin
      P := Outline.Points[First + (Start - First + Current) mod Count];
      if P.OnCurve then
      begin
        Place(P, X, Y);
        PathLineTo(Path, X, Y);
        Inc(Current);
      end
      else if P.Cubic then
      begin
        Place(P, X1, Y1);
        Place(Outline.Points[First + (Start - First + Current + 1) mod Count], X2, Y2);
        Place(Outline.Points[First + (Start - First + Current + 2) mod Count], X, Y);
        PathCubicTo(Path, X1, Y1, X2, Y2, X, Y);
        Inc(Current, 3);
      end
      else
      begin
        Place(P, X1, Y1);
        Q := Outline.Points[First + (Start - First + Current + 1) mod Count];
        Place(Q, X, Y);
        if Q.OnCurve then
        begin
          PathQuadraticTo(Path, X1, Y1, X, Y);
          Inc(Current, 2);
        end
        else
        begin
          PathQuadraticTo(Path, X1, Y1, (X1 + X) / 2, (Y1 + Y) / 2);
          Inc(Current);
        end;
      end;
      if Current > Count + 2 then
        Break;
    end;
    PathClose(Path);
  end;

begin
  Result := nil;
  HorizontalScale := 1;
  if (FProgram = nil) or (Glyph < 0) or (Glyph >= MaximumGlyphs) then
    Exit;
  HorizontalScale := SubstituteScale(Glyph, Width);
  FLock.Enter;
  try
    if Glyph >= Length(FPaths) then
      SetLength(FPaths, Min(MaximumGlyphs, Max(Glyph + 1, 2 * Length(FPaths))));
    Entry := FPaths[Glyph];
    if Entry = nil then
    begin
      New(Entry);
      BeginPath(Entry^.Path);
      Entry^.Valid := False;
      FPaths[Glyph] := Entry;
      Matrix := FProgram.FontMatrix;
      try
        if FProgram.GlyphOutline(Glyph, Outline) then
        begin
          First := 0;
          for Contour := 0 to Outline.ContourCount - 1 do
          begin
            Last := Outline.ContourEnds[Contour];
            if (Last >= Outline.PointCount) or (Last < First) then
              Break;
            AddContour(Entry^.Path, First, Last);
            First := Last + 1;
          end;
          Entry^.Valid := Entry^.Path.Count > 0;
        end;
      except
        on Exception do
          Entry^.Valid := False;
      end;
    end;
    if Entry^.Valid then
      Result := Entry;
  finally
    FLock.Leave;
  end;
end;

function TPdfFont.CharProc(Code: LongInt): TPdfObject;
var
  Name: string;
begin
  Result := nil;
  if (FCharProcs = nil) or (Code < 0) or (Code > 255) then
    Exit;
  Name := FEncoding[Code];
  if Name = '' then
    Exit;
  Result := FDocument.Get(FCharProcs, Name);
  if (Result <> nil) and (Result.Kind <> PdfStream) then
    Result := nil;
end;

constructor TPdfFontCache.Create(Document: TPdfDocument);
begin
  inherited Create;
  FDocument := Document;
  FFonts := TList.Create;
  FLock := TCriticalSection.Create;
end;

destructor TPdfFontCache.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FFonts.Count - 1 do
    TPdfFont(FFonts[Index]).Free;
  FFonts.Free;
  FLock.Free;
  inherited Destroy;
end;

function TPdfFontCache.FontFor(Dictionary: TPdfObject): TPdfFont;
var
  Index: LongInt;
begin
  Result := nil;
  if (Dictionary = nil) or not Dictionary.IsDictionaryLike then
    Exit;
  FLock.Enter;
  try
    for Index := 0 to FFonts.Count - 1 do
      if TPdfFont(FFonts[Index]).Dictionary = Dictionary then
        Exit(TPdfFont(FFonts[Index]));
    if FFonts.Count >= 4096 then
      Exit;
    Result := TPdfFont.Create(FDocument, Dictionary);
    FFonts.Add(Result);
  finally
    FLock.Leave;
  end;
end;

end.
