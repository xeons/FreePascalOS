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
  Checks of libpdf's font program readers: bare CFF (Pdf.CffFonts) and
  Type 1 (Pdf.Type1Fonts).

  The hand-made fixtures in fonts/ (made by fonts/make-font-fixtures.py)
  have known outlines, advances, names, encodings and CIDs; the URW
  fonts of the system's font folder give real CFF programs (their CFF
  tables), whose every glyph must match what libfont's own OpenType
  reader draws; and fonts/nimbus-sans-subset.t1, a Type 1 subset of the
  same family, must match its OpenType counterpart glyph for glyph.
  Then every font is mutated (bytes flipped, cut short, the decrypted
  Type 1 text changed and encrypted again), deterministically, and each
  variant loaded with all its glyphs drawn: nothing may crash or hang.
}
unit PdfTest.FontPrograms;

{$mode objfpc}
{$H+}

interface

procedure RunFontProgramChecks(const DataFolder, FontFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Font.Outlines,
  Font.TrueType,
  Pdf.FontPrograms,
  Pdf.CffFonts,
  Pdf.Type1Files,
  Pdf.Type1Fonts,
  TestChecks;

type
  TExpectedPoint = record
    X: Double;
    Y: Double;
    Cubic: Boolean;
  end;

var
  RandomState: LongWord;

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

function BigEndian32(const Data: TBytes; Position: LongInt): LongWord;
begin
  Result := (LongWord(Data[Position]) shl 24) or (LongWord(Data[Position + 1]) shl 16) or
    (LongWord(Data[Position + 2]) shl 8) or Data[Position + 3];
end;

{ The "CFF " table of an OpenType font (the first face of a collection). }
function ExtractCffTable(const Data: TBytes): TBytes;
var
  Directory: LongInt;
  TableCount: LongInt;
  Index: LongInt;
  Entry: LongInt;
  Offset: LongWord;
  Size: LongWord;
begin
  Result := nil;
  if Length(Data) < 16 then
    Exit;
  Directory := 0;
  if (Data[0] = Ord('t')) and (Data[1] = Ord('t')) and (Data[2] = Ord('c')) and (Data[3] = Ord('f')) then
    Directory := BigEndian32(Data, 12);
  if Directory + 12 > Length(Data) then
    Exit;
  TableCount := (Data[Directory + 4] shl 8) or Data[Directory + 5];
  for Index := 0 to TableCount - 1 do
  begin
    Entry := Directory + 12 + 16 * Index;
    if Entry + 16 > Length(Data) then
      Exit;
    if (Data[Entry] = Ord('C')) and (Data[Entry + 1] = Ord('F')) and (Data[Entry + 2] = Ord('F')) and
       (Data[Entry + 3] = Ord(' ')) then
    begin
      Offset := BigEndian32(Data, Entry + 8);
      Size := BigEndian32(Data, Entry + 12);
      if QWord(Offset) + Size > QWord(Length(Data)) then
        Exit;
      SetLength(Result, Size);
      Move(Data[Offset], Result[0], Size);
      Exit;
    end;
  end;
end;

function Near(A, B: Double): Boolean;
begin
  Result := Abs(A - B) < 0.01;
end;

function ExpectPoint(X, Y: Double; Cubic: Boolean = False): TExpectedPoint;
begin
  Result.X := X;
  Result.Y := Y;
  Result.Cubic := Cubic;
end;

{ Whether Glyph draws exactly Points (in one contour per ContourCount)
  and advances Advance. }
procedure CheckGlyph(Font: TPdfFontProgram; const GlyphName: string; Glyph: LongInt;
  const Points: array of TExpectedPoint; ContourCount: LongInt; Advance: Double; const Title: string);
var
  Outline: TGlyphOutline;
  Index: LongInt;
  Same: Boolean;
begin
  Same := Font.GlyphOutline(Glyph, Outline) and (Outline.PointCount = Length(Points)) and
    (Outline.ContourCount = ContourCount);
  if Same then
    for Index := 0 to High(Points) do
      if not Near(Outline.Points[Index].X, Points[Index].X) or not Near(Outline.Points[Index].Y, Points[Index].Y) or
         (Outline.Points[Index].Cubic <> Points[Index].Cubic) then
        Same := False;
  Check(Same, Title + ': ' + GlyphName + ' outline');
  Check(Near(Font.GlyphAdvance(Glyph), Advance), Title + ': ' + GlyphName + ' advance');
end;

function SameMatrix(const Matrix: TFontMatrix; A, B, C, D, E, F: Double): Boolean;
begin
  Result := (Abs(Matrix[0] - A) < 1E-9) and (Abs(Matrix[1] - B) < 1E-9) and (Abs(Matrix[2] - C) < 1E-9) and
    (Abs(Matrix[3] - D) < 1E-9) and (Abs(Matrix[4] - E) < 1E-9) and (Abs(Matrix[5] - F) < 1E-9);
end;

procedure CheckHandmadeType1(const Data: TBytes; const Title: string);
var
  Font: TType1FontProgram;
  Outline: TGlyphOutline;
begin
  Font := TType1FontProgram.Load(Data);
  Check(Font <> nil, Title + ': loads');
  if Font = nil then
    Exit;
  try
    Check(Font.GlyphCount = 11, Title + ': glyph count');
    Check(Font.GlyphName(0) = '.notdef', Title + ': .notdef is glyph 0');
    Check(SameMatrix(Font.FontMatrix, 0.001, 0, 0.0002, 0.001, 0, 0), Title + ': FontMatrix');
    Check((Font.BuiltInCodeName(65) = 'A') and (Font.BuiltInCodeName(194) = 'acute') and
      (Font.BuiltInCodeName(197) = 'Aacute') and (Font.BuiltInCodeName(70) = 'flexglyph') and
      (Font.BuiltInCodeName(66) = 'hintrep') and (Font.BuiltInCodeName(67) = ''), Title + ': encoding names');
    Check((Font.GlyphForBuiltInCode(65) = Font.GlyphForName('A')) and (Font.GlyphForName('A') > 0) and
      (Font.GlyphForBuiltInCode(67) = -1) and (Font.GlyphForName('nothing') = -1), Title + ': encoding glyphs');
    CheckGlyph(Font, 'A', Font.GlyphForName('A'),
      [ExpectPoint(0, 0), ExpectPoint(300, 700), ExpectPoint(600, 0)], 1, 600, Title);
    CheckGlyph(Font, 'Aacute (seac)', Font.GlyphForName('Aacute'),
      [ExpectPoint(0, 0), ExpectPoint(300, 700), ExpectPoint(600, 0),
       ExpectPoint(300, 700), ExpectPoint(400, 850), ExpectPoint(450, 820)], 2, 600, Title);
    CheckGlyph(Font, 'flexglyph (flex)', Font.GlyphForName('flexglyph'),
      [ExpectPoint(100, 0), ExpectPoint(100, 200), ExpectPoint(150, 220, True), ExpectPoint(200, 240, True),
       ExpectPoint(300, 240), ExpectPoint(400, 240, True), ExpectPoint(450, 220, True), ExpectPoint(500, 200),
       ExpectPoint(500, 0)], 1, 700, Title);
    CheckGlyph(Font, 'hintrep (hint replacement)', Font.GlyphForName('hintrep'),
      [ExpectPoint(50, 50), ExpectPoint(150, 50), ExpectPoint(150, 150), ExpectPoint(50, 150)], 1, 400, Title);
    CheckGlyph(Font, 'divglyph (div)', Font.GlyphForName('divglyph'),
      [ExpectPoint(0, 0), ExpectPoint(1000 / 3, 0), ExpectPoint(1000 / 3, 100), ExpectPoint(1000 / 3 + 100, 100)],
      1, 1000 / 3, Title);
    CheckGlyph(Font, 'sbwglyph (sbw)', Font.GlyphForName('sbwglyph'),
      [ExpectPoint(10, 20), ExpectPoint(60, 20), ExpectPoint(60, 70)], 1, 450, Title);
    CheckGlyph(Font, 'curves', Font.GlyphForName('curves'),
      [ExpectPoint(0, 0), ExpectPoint(0, 100, True), ExpectPoint(50, 200, True), ExpectPoint(150, 200),
       ExpectPoint(250, 200, True), ExpectPoint(300, 100, True), ExpectPoint(300, 0)], 1, 500, Title);
    Check(not Font.GlyphOutline(Font.GlyphForName('deep'), Outline) and (Outline.PointCount = 0),
      Title + ': endless subroutine nesting refused');
    Check(not Font.GlyphOutline(Font.GlyphForName('broken'), Outline), Title + ': missing operands refused');
    Check(not Font.GlyphOutline(Font.GlyphCount, Outline) and not Font.GlyphOutline(-1, Outline),
      Title + ': glyphs out of range refused');
  finally
    Font.Free;
  end;
end;

procedure CheckHandmadeCff(const Data: TBytes);
const
  Title = 'handmade.cff';
var
  Font: TCffFontProgram;
begin
  Font := TCffFontProgram.Load(Data);
  Check(Font <> nil, Title + ': loads');
  if Font = nil then
    Exit;
  try
    Check((Font.GlyphCount = 7) and not Font.IsCidKeyed, Title + ': glyph count');
    Check(SameMatrix(Font.FontMatrix, 0.0005, 0, 0.0001, 0.0005, 0, 0), Title + ': FontMatrix');
    Check((Font.GlyphName(0) = '.notdef') and (Font.GlyphName(1) = 'A') and (Font.GlyphName(2) = 'acute') and
      (Font.GlyphName(3) = 'Aacute') and (Font.GlyphName(4) = 'space') and (Font.GlyphName(5) = 'myglyph') and
      (Font.GlyphName(6) = 'square'), Title + ': charset names (standard and String INDEX)');
    Check((Font.GlyphForName('square') = 6) and (Font.GlyphForName('Aacute') = 3) and
      (Font.GlyphForName('B') = -1), Title + ': glyphs by name');
    Check((Font.GlyphForBuiltInCode(65) = 1) and (Font.GlyphForBuiltInCode(194) = 2) and
      (Font.GlyphForBuiltInCode(195) = 3) and (Font.GlyphForBuiltInCode(32) = 4) and
      (Font.GlyphForBuiltInCode(66) = -1), Title + ': encoding format 1');
    Check((Font.GlyphForBuiltInCode(100) = 6) and (Font.GlyphForBuiltInCode(101) = 1) and
      (Font.BuiltInCodeName(100) = 'square') and (Font.BuiltInCodeName(195) = 'Aacute'),
      Title + ': encoding supplements');
    Check(Font.GlyphForCid(1) = -1, Title + ': no CIDs');
    CheckGlyph(Font, '.notdef', 0, [], 0, 300, Title);
    CheckGlyph(Font, 'A', 1, [ExpectPoint(0, 0), ExpectPoint(300, 700), ExpectPoint(600, 0)], 1, 600, Title);
    CheckGlyph(Font, 'Aacute (endchar seac)', 3,
      [ExpectPoint(0, 0), ExpectPoint(300, 700), ExpectPoint(600, 0),
       ExpectPoint(300, 700), ExpectPoint(400, 850), ExpectPoint(450, 820)], 2, 600, Title);
    CheckGlyph(Font, 'myglyph', 5,
      [ExpectPoint(50, 50), ExpectPoint(150, 50, True), ExpectPoint(250, 150, True), ExpectPoint(250, 250)],
      1, 300, Title);
    CheckGlyph(Font, 'square (local and global subroutines)', 6,
      [ExpectPoint(100, 100), ExpectPoint(500, 100), ExpectPoint(500, 500), ExpectPoint(100, 500)], 1, 700, Title);
  finally
    Font.Free;
  end;
end;

procedure CheckHandmadeCidCff(const Data: TBytes);
const
  Title = 'handmade-cid.cff';
var
  Font: TCffFontProgram;
begin
  Font := TCffFontProgram.Load(Data);
  Check(Font <> nil, Title + ': loads');
  if Font = nil then
    Exit;
  try
    Check(Font.IsCidKeyed and (Font.GlyphCount = 4), Title + ': CID-keyed');
    Check(SameMatrix(Font.FontMatrix, 0.001, 0, 0, 0.001, 0, 0), Title + ': FontMatrix from font DICT 0');
    Check((Font.GlyphForCid(0) = 0) and (Font.GlyphForCid(100) = 1) and (Font.GlyphForCid(101) = 2) and
      (Font.GlyphForCid(5000) = 3) and (Font.GlyphForCid(102) = -1) and (Font.GlyphForCid(-5) = -1),
      Title + ': charset format 2 CIDs');
    Check((Font.GlyphForName('A') = -1) and (Font.GlyphName(1) = ''), Title + ': no names');
    CheckGlyph(Font, 'CID 100', 1,
      [ExpectPoint(0, 0), ExpectPoint(500, 0), ExpectPoint(500, 500), ExpectPoint(0, 500)], 1, 1000, Title);
    CheckGlyph(Font, 'CID 101', 2, [ExpectPoint(10, 10), ExpectPoint(110, 110), ExpectPoint(10, 110)], 1, 800, Title);
    CheckGlyph(Font, 'CID 5000 (font DICT 1, its own FontMatrix)', 3,
      [ExpectPoint(0, 0), ExpectPoint(200, 0), ExpectPoint(200, 200), ExpectPoint(0, 200)], 1, 1000, Title);
  finally
    Font.Free;
  end;
end;

function SameOutline(const A, B: TGlyphOutline): Boolean;
var
  Index: LongInt;
begin
  Result := (A.PointCount = B.PointCount) and (A.ContourCount = B.ContourCount);
  if Result then
    for Index := 0 to A.PointCount - 1 do
      if (Abs(A.Points[Index].X - B.Points[Index].X) > 1E-6) or (Abs(A.Points[Index].Y - B.Points[Index].Y) > 1E-6) or
         (A.Points[Index].OnCurve <> B.Points[Index].OnCurve) or (A.Points[Index].Cubic <> B.Points[Index].Cubic) then
        Exit(False);
end;

{ Every Step-th glyph of the font's CFF table against libfont's reader of
  the whole OpenType font. }
procedure CheckAgainstOpenType(const Path: string; Step: LongInt; out Cff: TBytes);
var
  Data: TBytes;
  Font: TCffFontProgram;
  OpenType: TTrueTypeFont;
  Glyph: LongInt;
  Ours: TGlyphOutline;
  Theirs: TGlyphOutline;
  OutlineDifferences: LongInt;
  AdvanceDifferences: LongInt;
  Title: string;
begin
  Title := ExtractFileName(Path);
  Data := ReadFileBytes(Path);
  Cff := ExtractCffTable(Data);
  Check(Length(Cff) > 0, Title + ': has a CFF table');
  if Length(Cff) = 0 then
    Exit;
  Font := TCffFontProgram.Load(Cff);
  OpenType := LoadTrueTypeFont(Data);
  try
    Check((Font <> nil) and (OpenType <> nil), Title + ': loads');
    if (Font = nil) or (OpenType = nil) then
      Exit;
    Check(Font.GlyphCount = LongInt(OpenType.GlyphCount), Title + ': glyph count');
    OutlineDifferences := 0;
    AdvanceDifferences := 0;
    Glyph := 0;
    while Glyph < Font.GlyphCount do
    begin
      if (Font.GlyphOutline(Glyph, Ours) <> OpenType.LoadOutline(Glyph, Theirs)) or not SameOutline(Ours, Theirs) then
        Inc(OutlineDifferences);
      if not Font.IsCidKeyed and (Abs(Font.GlyphAdvance(Glyph) - OpenType.AdvanceUnits(Glyph)) > 0.5) then
        Inc(AdvanceDifferences);
      Inc(Glyph, Step);
    end;
    Check(OutlineDifferences = 0, Title + ': outlines match libfont''s OpenType reader');
    Check(AdvanceDifferences = 0, Title + ': charstring widths match hmtx');
    if not Font.IsCidKeyed then
    begin
      Check((Font.GlyphName(34) = 'A') and (Font.GlyphForName('A') = 34) and (Font.GlyphForName('Aacute') > 0),
        Title + ': glyph names');
      Check((Font.BuiltInCodeName(65) = 'A') and (Font.GlyphForBuiltInCode(65) = 34) and
        (Font.BuiltInCodeName(225) = 'AE') and (Font.BuiltInCodeName(251) = 'germandbls'),
        Title + ': Standard encoding');
      Check(SameMatrix(Font.FontMatrix, 0.001, 0, 0, 0.001, 0, 0), Title + ': FontMatrix');
    end
    else
      Check((Font.GlyphForCid(0) = 0) and (Font.GlyphForCid(1) >= 0), Title + ': CIDs');
  finally
    Font.Free;
    OpenType.Free;
  end;
end;

{ The Type 1 subset against the same family's OpenType font, by name. }
procedure CheckNimbusSubset(const Data: TBytes; const OpenTypePath: string);
const
  Title = 'nimbus-sans-subset.t1';
var
  Font: TType1FontProgram;
  Cff: TCffFontProgram;
  Glyph: LongInt;
  Other: LongInt;
  Ours: TGlyphOutline;
  Theirs: TGlyphOutline;
  Differences: LongInt;
begin
  Font := TType1FontProgram.Load(Data);
  Cff := TCffFontProgram.Load(ExtractCffTable(ReadFileBytes(OpenTypePath)));
  try
    Check((Font <> nil) and (Cff <> nil), Title + ': loads');
    if (Font = nil) or (Cff = nil) then
      Exit;
    Check(Font.GlyphCount = 18, Title + ': glyph count');
    Check((Font.BuiltInCodeName(65) = 'A') and (Font.BuiltInCodeName(167) = 'section') and
      (Font.GlyphForBuiltInCode(66) = Font.GlyphForName('B')) and (Font.GlyphForBuiltInCode(67) = -1),
      Title + ': StandardEncoding');
    Differences := 0;
    for Glyph := 0 to Font.GlyphCount - 1 do
    begin
      Other := Cff.GlyphForName(Font.GlyphName(Glyph));
      if (Other < 0) or not Font.GlyphOutline(Glyph, Ours) or not Cff.GlyphOutline(Other, Theirs) or
         not SameOutline(Ours, Theirs) or (Abs(Font.GlyphAdvance(Glyph) - Cff.GlyphAdvance(Other)) > 1E-6) then
        Inc(Differences);
    end;
    Check(Differences = 0, Title + ': every glyph matches the OpenType font''s');
  finally
    Font.Free;
    Cff.Free;
  end;
end;

{ Loads Data as a font program and draws every glyph. }
function Exercise(const Data: TBytes; IsCff: Boolean; Length1: LongInt): Boolean;
var
  Font: TPdfFontProgram;
  Glyph: LongInt;
  Code: LongInt;
  Outline: TGlyphOutline;
begin
  if IsCff then
    Font := TCffFontProgram.Load(Data)
  else
    Font := TType1FontProgram.Load(Data, Length1);
  Result := Font <> nil;
  if Font = nil then
    Exit;
  try
    for Glyph := 0 to Font.GlyphCount - 1 do
    begin
      Font.GlyphOutline(Glyph, Outline);
      Font.GlyphAdvance(Glyph);
      Font.GlyphName(Glyph);
    end;
    for Code := 0 to 255 do
    begin
      Font.GlyphForBuiltInCode(Code);
      Font.BuiltInCodeName(Code);
      Font.GlyphForCid(Code * 37);
    end;
  finally
    Font.Free;
  end;
end;

function Encrypt(const Plain: TBytes; Key: Word): TBytes;
var
  Index: LongInt;
  R: Word;
begin
  Result := nil;
  SetLength(Result, Length(Plain) + 4);
  R := Key;
  for Index := 0 to High(Result) do
  begin
    if Index < 4 then
      Result[Index] := 0 xor (R shr 8)
    else
      Result[Index] := Plain[Index - 4] xor (R shr 8);
    R := Word((Result[Index] + R) * 52845 + 22719);
  end;
end;

function Mutated(const Data: TBytes): TBytes;
var
  Flips: LongInt;
  Index: LongInt;
begin
  Result := Copy(Data, 0, Length(Data));
  if Length(Result) = 0 then
    Exit;
  case NextRandom(4) of
    0: SetLength(Result, NextRandom(Length(Result)));
    1:
      begin
        Flips := 1 + NextRandom(8);
        for Index := 1 to Flips do
          Result[NextRandom(Length(Result))] := NextRandom(256);
      end;
    2:
      { Numbers grown huge or negative: a byte set to an extreme. }
      for Index := 1 to 1 + NextRandom(4) do
        if NextRandom(2) = 0 then
          Result[NextRandom(Length(Result))] := 255
        else
          Result[NextRandom(Length(Result))] := 0;
  else
    for Index := 1 to 1 + NextRandom(3) do
      Result[NextRandom(Length(Result))] := Result[NextRandom(Length(Result))];
  end;
end;

procedure FuzzFont(const Data: TBytes; IsCff: Boolean; Variants: LongInt; const Title: string);
var
  Variant: LongInt;
  ClearText: TBytes;
  PrivatePart: TBytes;
  Rebuilt: TBytes;
  Encrypted: TBytes;
  Crashes: LongInt;
  LoadedCount: LongInt;
  Loaded: Boolean;
begin
  if Length(Data) = 0 then
    Exit;
  RandomState := 2463534242 xor LongWord(Length(Data));
  Crashes := 0;
  LoadedCount := 0;
  if not IsCff then
    SplitType1Program(Data, 0, ClearText, PrivatePart);
  for Variant := 1 to Variants do
  begin
    try
      if IsCff or (Variant mod 2 = 0) or (Length(PrivatePart) = 0) then
        Loaded := Exercise(Mutated(Data), IsCff, LongInt(NextRandom(Length(Data))))
      else
      begin
        { The decrypted text changed, then encrypted again. }
        Encrypted := Encrypt(Mutated(PrivatePart), EexecKey);
        Rebuilt := nil;
        SetLength(Rebuilt, Length(ClearText) + Length(Encrypted));
        if Length(ClearText) > 0 then
          Move(ClearText[0], Rebuilt[0], Length(ClearText));
        if Length(Encrypted) > 0 then
          Move(Encrypted[0], Rebuilt[Length(ClearText)], Length(Encrypted));
        Loaded := Exercise(Rebuilt, False, 0);
      end;
      if Loaded then
        Inc(LoadedCount);
    except
      on Error: Exception do
      begin
        Inc(Crashes);
        if Crashes <= 3 then
          WriteLn('     ', Title, ' variant ', Variant, ': ', Error.ClassName, ': ', Error.Message);
      end;
    end;
  end;
  Check(Crashes = 0, Title + ': ' + IntToStr(Variants) + ' mutated variants (' + IntToStr(LoadedCount) +
    ' still loading) without crashing');
end;

procedure RunFontProgramChecks(const DataFolder, FontFolder: string);
var
  Fixtures: string;
  HandmadePfa: TBytes;
  HandmadePfb: TBytes;
  HandmadeCff: TBytes;
  HandmadeCid: TBytes;
  NimbusSubset: TBytes;
  RomanCff: TBytes;
  CjkCff: TBytes;
begin
  Fixtures := IncludeTrailingPathDelimiter(DataFolder) + 'fonts' + PathDelim;
  HandmadePfa := ReadFileBytes(Fixtures + 'handmade-type1.pfa');
  HandmadePfb := ReadFileBytes(Fixtures + 'handmade-type1.pfb');
  HandmadeCff := ReadFileBytes(Fixtures + 'handmade.cff');
  HandmadeCid := ReadFileBytes(Fixtures + 'handmade-cid.cff');
  NimbusSubset := ReadFileBytes(Fixtures + 'nimbus-sans-subset.t1');
  Check((Length(HandmadePfa) > 0) and (Length(HandmadePfb) > 0) and (Length(HandmadeCff) > 0) and
    (Length(HandmadeCid) > 0) and (Length(NimbusSubset) > 0), 'font program fixtures present');

  CheckHandmadeType1(HandmadePfa, 'handmade-type1.pfa (hexadecimal eexec)');
  CheckHandmadeType1(HandmadePfb, 'handmade-type1.pfb (PFB segments, lenIV -1)');
  CheckHandmadeCff(HandmadeCff);
  CheckHandmadeCidCff(HandmadeCid);
  Check(TType1FontProgram.Load(nil) = nil, 'empty Type 1 program refused');
  Check(TCffFontProgram.Load(nil) = nil, 'empty CFF program refused');
  Check(TType1FontProgram.Load(HandmadeCff) = nil, 'CFF data refused as Type 1');
  Check(TCffFontProgram.Load(HandmadePfa) = nil, 'Type 1 data refused as CFF');

  CheckAgainstOpenType(IncludeTrailingPathDelimiter(FontFolder) + 'nimbus-roman/NimbusRoman-Regular.otf', 1,
    RomanCff);
  CheckAgainstOpenType(IncludeTrailingPathDelimiter(FontFolder) + 'noto-sans-cjk/NotoSansCJK-Regular.ttc', 97,
    CjkCff);
  CheckNimbusSubset(NimbusSubset, IncludeTrailingPathDelimiter(FontFolder) + 'nimbus-sans/NimbusSans-Regular.otf');

  FuzzFont(HandmadePfa, False, 400, 'handmade-type1.pfa');
  FuzzFont(HandmadePfb, False, 400, 'handmade-type1.pfb');
  FuzzFont(NimbusSubset, False, 300, 'nimbus-sans-subset.t1');
  FuzzFont(HandmadeCff, True, 400, 'handmade.cff');
  FuzzFont(HandmadeCid, True, 400, 'handmade-cid.cff');
  FuzzFont(RomanCff, True, 60, 'NimbusRoman-Regular CFF');
end;

end.
