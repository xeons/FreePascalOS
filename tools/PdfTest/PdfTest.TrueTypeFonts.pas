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
}

{
  Checks of libpdf's TrueType and OpenType font programs
  (Pdf.TrueTypeFonts).

  The system's fonts: every glyph of DejaVu Sans, Liberation Sans and
  Droid Sans Fallback (TrueType) and of Nimbus Sans (OpenType CFF) must
  draw and advance exactly as libfont's own Font.TrueType draws it, and
  every character libfont maps must map to the same glyph; a sample of
  Noto Sans CJK's collection (CID-keyed CFF in a ttcf) likewise. The
  fixtures of fonts/ (make-truetype-fixtures.py: DejaVu Sans subsets
  with tables missing, wrong counts, Macintosh and symbol maps, every
  cmap format, a broken cmap, a collection) check the lenient paths.
  Then the fixtures are mutated, deterministically, and each variant
  loaded and used whole: nothing may crash or hang.
}
unit PdfTest.TrueTypeFonts;

{$mode objfpc}
{$H+}

interface

procedure RunTrueTypeChecks(const DataFolder, FontFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Font.Outlines,
  Font.TrueType,
  Pdf.FontPrograms,
  Pdf.CffFonts,
  Pdf.Type1Fonts,
  Pdf.Encodings,
  Pdf.TrueTypeFonts,
  TestChecks;

var
  RandomState: LongWord = 2463534242;

function NextRandom(Limit: LongWord): LongWord;
begin
  RandomState := RandomState xor (RandomState shl 13);
  RandomState := RandomState xor (RandomState shr 17);
  RandomState := RandomState xor (RandomState shl 5);
  if Limit = 0 then
    Result := 0
  else
    Result := RandomState mod Limit;
end;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

function SameOutline(const First, Second: TGlyphOutline): Boolean;
var
  Index: LongInt;
begin
  Result := (First.PointCount = Second.PointCount) and (First.ContourCount = Second.ContourCount);
  if not Result then
    Exit;
  for Index := 0 to First.PointCount - 1 do
    if (Abs(First.Points[Index].X - Second.Points[Index].X) > 1E-6) or
       (Abs(First.Points[Index].Y - Second.Points[Index].Y) > 1E-6) or
       (First.Points[Index].OnCurve <> Second.Points[Index].OnCurve) or
       (First.Points[Index].Cubic <> Second.Points[Index].Cubic) then
      Exit(False);
  for Index := 0 to First.ContourCount - 1 do
    if First.ContourEnds[Index] <> Second.ContourEnds[Index] then
      Exit(False);
end;

{ Every Step-th glyph of a system font against libfont's reading. }
procedure CompareWithLibfont(const Path: string; Step: LongInt; ExpectCff: Boolean);
var
  Data: TBytes;
  Reference: TTrueTypeFont;
  Font: TTrueTypeFontProgram;
  Glyph: LongInt;
  Mine: TGlyphOutline;
  Theirs: TGlyphOutline;
  MineGood, TheirsGood: Boolean;
  OutlineMismatches: LongInt;
  AdvanceMismatches: LongInt;
  MapMismatches: LongInt;
  Index: LongInt;
  Title: string;
  Scale: Double;
begin
  Title := ExtractFileName(Path);
  Data := ReadFileBytes(Path);
  if Data = nil then
  begin
    WriteLn('note: ', Path, ' not found; skipped');
    Exit;
  end;
  Reference := LoadTrueTypeFont(Data, 0);
  Font := TTrueTypeFontProgram.Load(Data);
  try
    Check(Reference <> nil, Title + ': libfont loads it');
    Check(Font <> nil, Title + ': loads');
    if (Reference = nil) or (Font = nil) then
      Exit;
    Check(Font.IsCff = ExpectCff, Title + ': outline kind');
    Check(Font.GlyphCount = LongInt(Reference.GlyphCount), Title + ': glyph count');
    if not ExpectCff then
      Check(Abs(Font.FontMatrix[0] - 1 / Reference.UnitsPerEm) < 1E-12, Title + ': FontMatrix is 1/unitsPerEm');
    { hmtx advances in the units of the outlines. }
    Scale := 1 / (Reference.UnitsPerEm * Font.FontMatrix[0]);
    OutlineMismatches := 0;
    AdvanceMismatches := 0;
    Glyph := 0;
    while Glyph < Font.GlyphCount do
    begin
      MineGood := Font.GlyphOutline(Glyph, Mine);
      TheirsGood := Reference.LoadOutline(Glyph, Theirs);
      if (MineGood <> TheirsGood) or (MineGood and not SameOutline(Mine, Theirs)) then
        Inc(OutlineMismatches);
      if Abs(Font.GlyphAdvance(Glyph) - Reference.AdvanceUnits(Glyph) * Scale) > 1E-6 then
        Inc(AdvanceMismatches);
      Inc(Glyph, Step);
    end;
    Check(OutlineMismatches = 0, Title + ': outlines as libfont''s (' + IntToStr(OutlineMismatches) + ' differ)');
    Check(AdvanceMismatches = 0, Title + ': advances as libfont''s (' + IntToStr(AdvanceMismatches) + ' differ)');
    MapMismatches := 0;
    Index := 0;
    while Index <= High(Reference.Mappings) do
    begin
      if Font.GlyphForCharacter(CharacterMapUnicode, Reference.Mappings[Index].CodePoint) <>
         LongInt(Reference.Mappings[Index].Glyph) then
        Inc(MapMismatches);
      Inc(Index, Step);
    end;
    Check(Font.HasCharacterMap(CharacterMapUnicode), Title + ': has a Unicode map');
    Check(MapMismatches = 0, Title + ': Unicode map as libfont''s (' + IntToStr(MapMismatches) + ' differ)');
  finally
    Font.Free;
    Reference.Free;
  end;
end;

{ Glyph names of the post table (or the CFF charset): each name that
  stands for a character the font maps names that character's glyph. }
procedure CheckNames(const Path: string);
var
  Data: TBytes;
  Font: TTrueTypeFontProgram;
  Reference: TTrueTypeFont;
  Index: LongInt;
  Named: LongInt;
  Agreeing: LongInt;
  RoundTrips: LongInt;
  Glyph: LongInt;
  Name: string;
  Title: string;
begin
  Title := ExtractFileName(Path);
  Data := ReadFileBytes(Path);
  if Data = nil then
    Exit;
  Font := TTrueTypeFontProgram.Load(Data);
  Reference := LoadTrueTypeFont(Data, 0);
  try
    if (Font = nil) or (Reference = nil) then
      Exit;
    Named := 0;
    Agreeing := 0;
    RoundTrips := 0;
    for Index := 0 to High(Reference.Mappings) do
    begin
      if Reference.Mappings[Index].CodePoint > $2FFF then
        Break;
      Glyph := Reference.Mappings[Index].Glyph;
      Name := Font.GlyphName(Glyph);
      if Name = '' then
        Continue;
      Inc(Named);
      if GlyphNameToUnicode(Name) = Reference.Mappings[Index].CodePoint then
        Inc(Agreeing);
      if Font.GlyphForName(Name) = Glyph then
        Inc(RoundTrips);
    end;
    Check(Named > 100, Title + ': glyph names (' + IntToStr(Named) + ')');
    Check(Agreeing * 10 >= Named * 9, Title + ': names agree with the cmap (' + IntToStr(Agreeing) + '/' +
      IntToStr(Named) + ')');
    Check(RoundTrips * 10 >= Named * 9, Title + ': names find their glyphs');
    Check((Font.GlyphName(0) = '.notdef') and (Font.GlyphForName('.notdef') = 0), Title + ': .notdef');
    Check(Font.GlyphForName('A') = Font.GlyphForCharacter(CharacterMapUnicode, $41), Title + ': A by name');
    Check(Font.GlyphForName('no-such-glyph') = -1, Title + ': unknown name');
  finally
    Font.Free;
    Reference.Free;
  end;
end;

{ The outline and advance of a fixture glyph against DejaVu Sans's for
  the same character. }
function SameAsDejaVu(Font: TPdfFontProgram; Glyph: LongInt; Reference: TTrueTypeFont; CodePoint: LongWord): Boolean;
var
  Mine: TGlyphOutline;
  Theirs: TGlyphOutline;
begin
  Result := Font.GlyphOutline(Glyph, Mine) and Reference.LoadOutline(Reference.GlyphOf(CodePoint), Theirs) and
    SameOutline(Mine, Theirs) and (Abs(Font.GlyphAdvance(Glyph) - Reference.AdvanceUnits(Reference.GlyphOf(CodePoint))) < 1E-9);
end;

procedure CheckMinimal(Font: TTrueTypeFontProgram; Reference: TTrueTypeFont; const Title: string);
begin
  Check(Font <> nil, Title + ': loads');
  if Font = nil then
    Exit;
  Check(Font.GlyphCount = 8, Title + ': glyph count from loca');
  Check(Abs(Font.FontMatrix[0] - 1 / 2048) < 1E-12, Title + ': FontMatrix from head');
  Check(Font.HasCharacterMap(CharacterMapSymbol) and not Font.HasCharacterMap(CharacterMapUnicode) and
    not Font.HasCharacterMap(CharacterMapMacRoman), Title + ': only a symbol map');
  Check((Font.GlyphForCharacter(CharacterMapSymbol, $F041) = 1) and
    (Font.GlyphForCharacter(CharacterMapSymbol, $F06F) = 6), Title + ': symbol map at U+F0xx');
  Check(Font.GlyphForCharacter(CharacterMapSymbol, $41) = -1, Title + ': symbol map looked up as given');
  Check(Font.GlyphForCharacter(CharacterMapUnicode, $41) = -1, Title + ': no Unicode map');
  Check((Font.GlyphName(1) = '') and (Font.GlyphForName('A') = -1), Title + ': no names without post');
  Check(SameAsDejaVu(Font, 1, Reference, $41) and SameAsDejaVu(Font, 6, Reference, $6F),
    Title + ': outlines and advances as DejaVu Sans''s (no hhea)');
  Check(not Font.IsCff and not Font.IsCidKeyed, Title + ': TrueType outlines');
end;

procedure CheckMacintosh(Font: TTrueTypeFontProgram; Reference: TTrueTypeFont; const Title: string);
begin
  Check(Font <> nil, Title + ': loads');
  if Font = nil then
    Exit;
  Check(Font.GlyphCount = 8, Title + ': glyph count from loca, not maxp''s 300');
  Check(Abs(Font.FontMatrix[0] - 0.001) < 1E-12, Title + ': no head, 1000 units');
  Check((Font.GlyphForCharacter(CharacterMapMacRoman, $41) = 1) and
    (Font.GlyphForCharacter(CharacterMapMacRoman, $6F) = 6) and
    (Font.GlyphForCharacter(CharacterMapMacRoman, $44) = -1), Title + ': (1,0) format 0');
  Check((Font.GlyphForCharacter(CharacterMapUnicode, $42) = 2) and
    (Font.GlyphForCharacter(CharacterMapUnicode, $44) = -1), Title + ': (3,1) format 6');
  Check((Font.GlyphForName('o.alt') = 6) and (Font.GlyphForName('A') = 1) and (Font.GlyphName(6) = 'o.alt') and
    (Font.GlyphName(7) = 'space'), Title + ': post format 2 names');
  Check(SameAsDejaVu(Font, 2, Reference, $42), Title + ': long loca guessed without head');
end;

procedure CheckFixtures(const FontsFolder: string; Reference: TTrueTypeFont);
var
  Font: TTrueTypeFontProgram;
  Data: TBytes;
  Title: string;
begin
  Font := TTrueTypeFontProgram.Load(ReadFileBytes(FontsFolder + 'subset-minimal.ttf'));
  CheckMinimal(Font, Reference, 'subset-minimal.ttf');
  Font.Free;
  Font := TTrueTypeFontProgram.Load(ReadFileBytes(FontsFolder + 'subset-macintosh.ttf'));
  CheckMacintosh(Font, Reference, 'subset-macintosh.ttf');
  Font.Free;

  Title := 'subset-formats.ttf';
  Font := TTrueTypeFontProgram.Load(ReadFileBytes(FontsFolder + Title));
  Check(Font <> nil, Title + ': loads');
  if Font <> nil then
  begin
    Check((Font.GlyphForCharacter(CharacterMapUnicode, $1F600) = 1) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $1F602) = 3) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $1F603) = -1), Title + ': format 12');
    Check((Font.GlyphForCharacter(CharacterMapUnicode, $20000) = 4) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $20010) = 4), Title + ': format 13');
    Check((Font.GlyphForCharacter(CharacterMapUnicode, $10400) = 5) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $10401) = 6), Title + ': format 10');
    Check((Font.GlyphForCharacter(CharacterMapUnicode, $41) = 1) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $8141) = 3) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $8143) = 7) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $8142) = -1) and
      (Font.GlyphForCharacter(CharacterMapUnicode, $81) = -1), Title + ': format 2, one and two bytes');
    Check((Font.GlyphName(1) = 'A') and (Font.GlyphName(7) = 'space') and (Font.GlyphForName('o') = 6),
      Title + ': post format 2.5');
    Check(Abs(Font.GlyphAdvance(5) - Font.GlyphAdvance(1)) < 1E-9, Title + ': glyphs past hmtx share the last advance');
    Font.Free;
  end;

  Title := 'subset-broken-cmap.ttf';
  Font := TTrueTypeFontProgram.Load(ReadFileBytes(FontsFolder + Title));
  Check((Font <> nil) and (Font.GlyphForCharacter(CharacterMapUnicode, $43) = 3) and
    (Font.GlyphForCharacter(CharacterMapUnicode, $6F) = 6) and
    (Font.GlyphForCharacter(CharacterMapUnicode, $20) = 7) and
    (Font.GlyphForCharacter(CharacterMapUnicode, $44) = -1), Title + ': unsorted format 4, length 0, a lost subtable');
  Font.Free;

  Title := 'subset-collection.ttc';
  Data := ReadFileBytes(FontsFolder + Title);
  Font := TTrueTypeFontProgram.Load(Data);
  CheckMacintosh(Font, Reference, Title + ' face 0');
  Font.Free;
  Font := TTrueTypeFontProgram.Load(Data, 1);
  CheckMinimal(Font, Reference, Title + ' face 1');
  Font.Free;
  Check(TTrueTypeFontProgram.Load(Data, 2) = nil, Title + ': no face 2');
  Check(TTrueTypeFontProgram.Load(nil) = nil, 'TrueType: empty data refused');
end;

procedure CheckOpenTypeCff(const FontFolder: string);
var
  Font: TTrueTypeFontProgram;
  Title: string;
begin
  Title := 'NimbusSans-Regular.otf';
  Font := TTrueTypeFontProgram.Load(ReadFileBytes(FontFolder + 'nimbus-sans/' + Title));
  try
    Check((Font <> nil) and Font.IsCff and not Font.IsCidKeyed, Title + ': OTTO with CFF outlines');
    if Font = nil then
      Exit;
    Check(Abs(Font.FontMatrix[0] - 0.001) < 1E-12, Title + ': FontMatrix from the CFF');
    Check((Font.GlyphForName('A') > 0) and (Font.GlyphForName('A') = Font.GlyphForCharacter(CharacterMapUnicode, $41)),
      Title + ': glyph names from the CFF charset');
    Check(Font.GlyphName(Font.GlyphForName('Aacute')) = 'Aacute', Title + ': names round trip');
  finally
    Font.Free;
  end;
end;

procedure CheckCollection(const FontFolder: string);
var
  Path: string;
  Data: TBytes;
  Font: TTrueTypeFontProgram;
begin
  Path := FontFolder + 'noto-sans-cjk/NotoSansCJK-Regular.ttc';
  if not FileExists(Path) then
  begin
    WriteLn('note: ', Path, ' not found; collection checks skipped');
    Exit;
  end;
  CompareWithLibfont(Path, 97, True);
  Data := ReadFileBytes(Path);
  Font := TTrueTypeFontProgram.Load(Data);
  try
    Check((Font <> nil) and Font.IsCidKeyed, 'NotoSansCJK-Regular.ttc: CID-keyed CFF in the first face');
    if Font <> nil then
      Check((Font.GlyphForCid(0) = 0) and (Font.GlyphForCid(1) > 0), 'NotoSansCJK-Regular.ttc: CIDs');
  finally
    Font.Free;
  end;
end;

procedure CheckSystemFontLoader(const DataFolder, FontFolder: string);
var
  Font: TPdfFontProgram;
begin
  Font := LoadSystemFontProgram(FontFolder + 'dejavu-sans/DejaVuSans.ttf');
  Check((Font <> nil) and (Font is TTrueTypeFontProgram), 'system font: TrueType file');
  Font.Free;
  Font := LoadSystemFontProgram(FontFolder + 'nimbus-sans/NimbusSans-Bold.otf');
  Check((Font <> nil) and (Font is TTrueTypeFontProgram) and TTrueTypeFontProgram(Font).IsCff,
    'system font: OpenType CFF file');
  Font.Free;
  Font := LoadSystemFontProgram(DataFolder + 'fonts/handmade-type1.pfb');
  Check((Font <> nil) and (Font is TType1FontProgram), 'system font: Type 1 file');
  Font.Free;
  Font := LoadSystemFontProgram(DataFolder + 'fonts/handmade.cff');
  Check((Font <> nil) and (Font is TCffFontProgram), 'system font: bare CFF file');
  Font.Free;
  Check(LoadSystemFontProgram(DataFolder + 'fonts/no-such-font.ttf') = nil, 'system font: absent file');
  Check(LoadSystemFontProgram(DataFolder + 'fonts/README') = nil, 'system font: not a font');
end;

{ Every use of a program, whatever it holds. }
procedure ExerciseProgram(Font: TPdfFontProgram);
var
  Glyph: LongInt;
  Outline: TGlyphOutline;
  Code: LongInt;
  Kind: TCharacterMapKind;
  Limit: LongInt;
begin
  Limit := Font.GlyphCount;
  if Limit > 2000 then
    Limit := 2000;
  for Glyph := -1 to Limit do
  begin
    Font.GlyphOutline(Glyph, Outline);
    Font.GlyphAdvance(Glyph);
    Font.GlyphForName(Font.GlyphName(Glyph));
  end;
  for Kind := Low(TCharacterMapKind) to High(TCharacterMapKind) do
  begin
    Font.HasCharacterMap(Kind);
    for Code := 0 to 300 do
      Font.GlyphForCharacter(Kind, Code);
    Font.GlyphForCharacter(Kind, NextRandom($FFFFFFFF));
    Font.GlyphForCharacter(Kind, $8100 + NextRandom(256));
    Font.GlyphForCharacter(Kind, $1F600 + NextRandom(32));
  end;
  for Code := 0 to 255 do
  begin
    Font.GlyphForBuiltInCode(Code);
    Font.GlyphForCid(Code);
  end;
end;

procedure WriteBig16(var Data: TBytes; Position: LongInt; Value: Word);
begin
  if Position + 1 < Length(Data) then
  begin
    Data[Position] := Value shr 8;
    Data[Position + 1] := Value and $FF;
  end;
end;

procedure MutateAndLoad(const Source: TBytes; Rounds: LongInt; const Title: string);
const
  Extremes: array[0..5] of Word = (0, 1, $7FFF, $8000, $FFFF, $FFFE);
var
  Round: LongInt;
  Data: TBytes;
  Edits: LongInt;
  Edit: LongInt;
  Position: LongInt;
  Font: TTrueTypeFontProgram;
  Failures: LongInt;
  LoadedCount: LongInt;
begin
  if Length(Source) < 16 then
    Exit;
  Failures := 0;
  LoadedCount := 0;
  for Round := 1 to Rounds do
  begin
    Data := Copy(Source);
    Edits := 1 + NextRandom(8);
    for Edit := 1 to Edits do
    begin
      { Mostly the directory and the small tables at the start. }
      if NextRandom(2) = 0 then
        Position := NextRandom(256)
      else
        Position := NextRandom(Length(Data));
      if Position >= Length(Data) then
        Continue;
      case NextRandom(4) of
        0: Data[Position] := NextRandom(256);
        1: WriteBig16(Data, Position, Extremes[NextRandom(Length(Extremes))]);
        2: WriteBig16(Data, Position, NextRandom($10000));
        3: if NextRandom(8) = 0 then
             SetLength(Data, Position + 1);
      end;
    end;
    try
      Font := TTrueTypeFontProgram.Load(Data, NextRandom(2) * NextRandom(2));
      if Font <> nil then
      begin
        Inc(LoadedCount);
        ExerciseProgram(Font);
      end;
      Font.Free;
    except
      on E: Exception do
      begin
        Inc(Failures);
        if Failures < 5 then
          WriteLn(Title, ' mutation ', Round, ': ', E.ClassName, ': ', E.Message, ' at ', BackTraceStrFunc(ExceptAddr));
      end;
    end;
  end;
  Check(Failures = 0, Title + ': ' + IntToStr(Rounds) + ' mutations (' + IntToStr(LoadedCount) +
    ' loaded) without exceptions');
end;

procedure RunTrueTypeChecks(const DataFolder, FontFolder: string);
var
  Fonts: string;
  FontsFolder: string;
  ReferenceData: TBytes;
  Reference: TTrueTypeFont;
begin
  Fonts := IncludeTrailingPathDelimiter(FontFolder);
  FontsFolder := DataFolder + 'fonts/';
  CompareWithLibfont(Fonts + 'dejavu-sans/DejaVuSans.ttf', 1, False);
  CompareWithLibfont(Fonts + 'liberation-sans/LiberationSans-Regular.ttf', 1, False);
  CompareWithLibfont(Fonts + 'droid-sans-fallback/DroidSansFallback.ttf', 7, False);
  CompareWithLibfont(Fonts + 'nimbus-sans/NimbusSans-Regular.otf', 1, True);
  CompareWithLibfont(Fonts + 'nimbus-sans/NimbusSans-BoldItalic.otf', 1, True);
  CheckNames(Fonts + 'dejavu-sans/DejaVuSans.ttf');
  CheckNames(Fonts + 'liberation-sans/LiberationSans-Regular.ttf');
  CheckNames(Fonts + 'nimbus-sans/NimbusSans-Regular.otf');
  CheckOpenTypeCff(Fonts);
  CheckCollection(Fonts);
  ReferenceData := ReadFileBytes(Fonts + 'dejavu-sans/DejaVuSans.ttf');
  Reference := LoadTrueTypeFont(ReferenceData, 0);
  try
    Check(Reference <> nil, 'DejaVu Sans for the fixtures');
    if Reference <> nil then
      CheckFixtures(FontsFolder, Reference);
  finally
    Reference.Free;
  end;
  CheckSystemFontLoader(DataFolder, Fonts);
  MutateAndLoad(ReadFileBytes(FontsFolder + 'subset-minimal.ttf'), 1500, 'subset-minimal.ttf');
  MutateAndLoad(ReadFileBytes(FontsFolder + 'subset-macintosh.ttf'), 1500, 'subset-macintosh.ttf');
  MutateAndLoad(ReadFileBytes(FontsFolder + 'subset-formats.ttf'), 1500, 'subset-formats.ttf');
  MutateAndLoad(ReadFileBytes(FontsFolder + 'subset-broken-cmap.ttf'), 1000, 'subset-broken-cmap.ttf');
  MutateAndLoad(ReadFileBytes(FontsFolder + 'subset-collection.ttc'), 1000, 'subset-collection.ttc');
  MutateAndLoad(ReadFileBytes(Fonts + 'nimbus-sans/NimbusSans-Regular.otf'), 40, 'NimbusSans-Regular.otf');
end;

end.
