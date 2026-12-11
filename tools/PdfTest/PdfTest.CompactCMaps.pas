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
  Checks of compact CMaps (Pdf.CompactCMaps, Pdf.CompactCMapWriter).

  CMaps written here (a base with every kind of mapping and a vertical
  one using it; a ToUnicode map with arrays, ligatures, surrogate pairs
  and ranges incremented across a byte) are compiled as tools/CMapCompile
  does and must answer every lookup as their text does; runs of single
  mappings fold; broken and mutated compact files are refused or read
  without harm.

  Then, when make pdf-test compiled the predefined CMaps (the download
  of make pdf-cmaps, or poppler-data's), every compiled CMap is compared
  with its text: every code of 1 and 2 bytes, and for longer codes every
  range's ends and random codes, through CidOf, UnicodeOf and NextCode.
  PDF_TEST_COMPILED_CMAPS names the compiled folder and
  PDF_TEST_CMAP_SOURCES the text folders. With them, files/
  cjk-predefined.pdf (Japanese, Chinese and Korean lines through
  predefined CMaps without ToUnicode) and PDF.js's mixedfonts.pdf (in
  ~/Downloads/sources/pdfjs-samples, when there) must give their text.
}
unit PdfTest.CompactCMaps;

{$mode objfpc}
{$H+}

interface

procedure RunCompactCMapChecks(const TestFolder, FontFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Pdf.Objects,
  Pdf.Document,
  Pdf.PageTree,
  Pdf.CMaps,
  Pdf.CompactCMaps,
  Pdf.CompactCMapWriter,
  Pdf.TextExtraction,
  Pdf.Raster,
  Pdf.Renderer,
  Pdf.FontSubstitution,
  TestChecks;

const
  BaseCMap =
    '%!PS-Adobe-3.0 Resource-CMap'#10 +
    '/CIDInit /ProcSet findresource begin 12 dict begin begincmap'#10 +
    '/CMapName /Test-Base-H def /CMapType 1 def'#10 +
    '3 begincodespacerange <00> <80> <8140> <9FFC> <A0A0A0> <A1FFFF> endcodespacerange'#10 +
    '3 begincidrange <20> <7e> 1 <8140> <817e> 633 <A0A0A0> <A0A0FF> 20000 endcidrange'#10 +
    '4 begincidchar <8150> 9999 <8180> 50 <8181> 51 <8182> 52 endcidchar'#10 +
    '1 beginnotdefrange <8240> <82fc> 5 endnotdefrange'#10 +
    '1 beginnotdefchar <8300> 6 endnotdefchar'#10 +
    'endcmap CMapName currentdict /CMap defineresource pop end end'#10;

  VerticalCMap =
    '/CIDInit /ProcSet findresource begin 12 dict begin begincmap'#10 +
    '/Test-Base-H usecmap'#10 +
    '/CMapName /Test-Base-V def /WMode 1 def'#10 +
    '2 begincidchar <8141> 7887 <8142> 7888 endcidchar'#10 +
    '1 begincidrange <30> <39> 400 endcidrange'#10 +
    'endcmap end end'#10;

  UnicodeCMap =
    '/CIDInit /ProcSet findresource begin 12 dict begin begincmap'#10 +
    '1 begincodespacerange <0000> <FFFF> endcodespacerange'#10 +
    '6 beginbfchar'#10 +
    '<0001> <0041> <0002> <D83DDE00> <0003> <00660069> <0004> /Aacute'#10 +
    '<0005> <0042> <0006> <0043>'#10 +
    'endbfchar'#10 +
    '4 beginbfrange'#10 +
    '<0010> <0012> <0061>'#10 +
    '<0020> <0022> [<0058> <0059005A> <D835DC00>]'#10 +
    '<00FE> <0101> <00FE>'#10 +
    '<0200> <0203> <0041004200430044FFFE>'#10 +
    'endbfrange'#10 +
    '1 beginbfchar <0011> <2603> endbfchar'#10 +
    'endcmap end end'#10;

var
  RandomState: LongWord = 24680;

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

function ReadBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure WriteBytes(const Path: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Length(Data) > 0 then
      Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end;

function TextBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Length(Text) > 0 then
    Move(Text[1], Result[0], Length(Text));
end;

{ A predefined CMap from Folder. }
function LoadFrom(const Folder, Name: string): TPdfCMap;
var
  Saved: string;
begin
  Saved := CMapDirectory;
  CMapDirectory := Folder;
  try
    Result := LoadPredefinedCMap(Name);
  finally
    CMapDirectory := Saved;
  end;
end;

{ Compiles the text CMap Folder/Name into Output/Name as CMapCompile
  does; the size of the compact file, -1 if it could not. }
function CompileInto(const Folder, Name, Output: string; Compress: Boolean): LongInt;
var
  Saved: string;
  CMap: TPdfCMap;
  Contents: TCompactCMap;
  Compact: TBytes;
begin
  Result := -1;
  Saved := CMapDirectory;
  CMapDirectory := Folder;
  try
    CMap := LoadCMapData(ReadBytes(IncludeTrailingPathDelimiter(Folder) + Name));
  finally
    CMapDirectory := Saved;
  end;
  if CMap = nil then
    Exit;
  try
    CMap.GetCompactContents(Contents);
  finally
    CMap.Free;
  end;
  Compact := EncodeCompactCMap(Contents, Compress);
  WriteBytes(IncludeTrailingPathDelimiter(Output) + Name, Compact);
  Result := Length(Compact);
end;

{ Comparing }

type
  TComparison = record
    Title: string;
    TextMap: TPdfCMap;
    CompactMap: TPdfCMap;
    Mismatches: LongInt;
    Codes: Int64;
  end;

procedure Mismatch(var Comparison: TComparison; const What: string);
begin
  Inc(Comparison.Mismatches);
  if Comparison.Mismatches <= 3 then
    WriteLn(Comparison.Title, ': ', What);
end;

procedure CompareCode(var Comparison: TComparison; Code: LongWord; ByteCount: LongInt; WithText: Boolean);
begin
  Inc(Comparison.Codes);
  if Comparison.TextMap.CidOf(Code, ByteCount) <> Comparison.CompactMap.CidOf(Code, ByteCount) then
    Mismatch(Comparison, Format('CID of %x/%d: %d, compact %d', [Code, ByteCount,
      Comparison.TextMap.CidOf(Code, ByteCount), Comparison.CompactMap.CidOf(Code, ByteCount)]));
  if WithText and (Comparison.TextMap.UnicodeOf(Code, ByteCount) <> Comparison.CompactMap.UnicodeOf(Code, ByteCount)) then
    Mismatch(Comparison, Format('text of %x/%d differs', [Code, ByteCount]));
end;

{ The codes near each end of the text map's own ranges (its parent's
  are compared with the parent). }
procedure CompareRangeEnds(var Comparison: TComparison);
var
  Contents: TCompactCMap;
  Index: LongInt;

  procedure CompareKey(Key: QWord);
  var
    ByteCount: LongInt;
    Code: QWord;
  begin
    ByteCount := Key shr 32;
    Code := Key and $FFFFFFFF;
    if (ByteCount >= 3) and (ByteCount <= 4) then
    begin
      CompareCode(Comparison, Code, ByteCount, True);
      if Code > 0 then
        CompareCode(Comparison, Code - 1, ByteCount, True);
      if (ByteCount = 4) or (Code + 1 < (QWord(1) shl (8 * ByteCount))) then
        CompareCode(Comparison, LongWord(Code + 1), ByteCount, True);
    end;
  end;

begin
  Comparison.TextMap.GetCompactContents(Contents);
  for Index := 0 to High(Contents.Cids) do
  begin
    CompareKey(Contents.Cids[Index].Low);
    CompareKey(Contents.Cids[Index].High);
  end;
  for Index := 0 to High(Contents.Notdefs) do
  begin
    CompareKey(Contents.Notdefs[Index].Low);
    CompareKey(Contents.Notdefs[Index].High);
  end;
  for Index := 0 to High(Contents.Unicodes) do
  begin
    CompareKey(Contents.Unicodes[Index].Low);
    CompareKey(Contents.Unicodes[Index].High);
  end;
end;

{ Splitting strings into codes: random bytes. }
procedure CompareSplitting(var Comparison: TComparison);
var
  Round: LongInt;
  Text: RawByteString;
  Index: LongInt;
  TextPosition, CompactPosition: LongInt;
  TextCode, CompactCode: LongWord;
  TextCount, CompactCount: LongInt;
  TextMore, CompactMore: Boolean;
begin
  for Round := 1 to 64 do
  begin
    SetLength(Text, 48);
    for Index := 1 to Length(Text) do
      Text[Index] := Chr(NextRandom(256));
    TextPosition := 0;
    CompactPosition := 0;
    repeat
      TextMore := Comparison.TextMap.NextCode(Text, TextPosition, TextCode, TextCount);
      CompactMore := Comparison.CompactMap.NextCode(Text, CompactPosition, CompactCode, CompactCount);
      if (TextMore <> CompactMore) or (TextCode <> CompactCode) or (TextCount <> CompactCount) then
      begin
        Mismatch(Comparison, 'codes of a string differ');
        Break;
      end;
    until not TextMore;
  end;
end;

{ Every lookup of two CMaps that should be the same: every code of 1
  and 2 bytes (the text of every third), the ends of every longer range
  and random longer codes, and splitting strings. }
function SameCMaps(TextMap, CompactMap: TPdfCMap; const Title: string): Boolean;
var
  Comparison: TComparison;
  Code: LongWord;
  Round: LongInt;
begin
  Comparison.Title := Title;
  Comparison.TextMap := TextMap;
  Comparison.CompactMap := CompactMap;
  Comparison.Mismatches := 0;
  Comparison.Codes := 0;
  if TextMap.IsVertical <> CompactMap.IsVertical then
    Mismatch(Comparison, 'writing mode differs');
  if TextMap.IsIdentity <> CompactMap.IsIdentity then
    Mismatch(Comparison, 'identity differs');
  for Code := 0 to 255 do
    CompareCode(Comparison, Code, 1, True);
  for Code := 0 to $FFFF do
    CompareCode(Comparison, Code, 2, Code mod 3 = 0);
  CompareRangeEnds(Comparison);
  for Round := 1 to 4000 do
  begin
    CompareCode(Comparison, NextRandom($1000000), 3, True);
    CompareCode(Comparison, (LongWord(NextRandom($10000)) shl 16) or NextRandom($10000), 4, True);
  end;
  CompareSplitting(Comparison);
  Result := Comparison.Mismatches = 0;
end;

{ CMaps written here }

function MakeFolder(const Name: string): string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'pdftest-' + Name + '-' + IntToStr(GetProcessID);
  ForceDirectories(Result);
end;

procedure CheckWrittenCMaps;
const
  Names: array[0..2] of string = ('Test-Base-H', 'Test-Base-V', 'Test-Unicode');
var
  TextFolder, CompactFolder, PlainFolder: string;
  Index: LongInt;
  TextMap, CompactMap, PlainMap: TPdfCMap;
  Sizes: array[0..2] of LongInt;
  Data: TBytes;
  Contents: TCompactCMap;
begin
  TextFolder := MakeFolder('text-cmaps');
  CompactFolder := MakeFolder('compact-cmaps');
  PlainFolder := MakeFolder('plain-cmaps');
  try
    WriteBytes(TextFolder + PathDelim + Names[0], TextBytes(BaseCMap));
    WriteBytes(TextFolder + PathDelim + Names[1], TextBytes(VerticalCMap));
    WriteBytes(TextFolder + PathDelim + Names[2], TextBytes(UnicodeCMap));
    for Index := 0 to High(Names) do
    begin
      Sizes[Index] := CompileInto(TextFolder, Names[Index], CompactFolder, True);
      Check(Sizes[Index] > 0, 'compact CMap: ' + Names[Index] + ' compiles');
      Check(CompileInto(TextFolder, Names[Index], PlainFolder, False) > 0,
        'compact CMap: ' + Names[Index] + ' compiles undeflated');
    end;
    for Index := 0 to High(Names) do
    begin
      TextMap := LoadFrom(TextFolder, Names[Index]);
      CompactMap := LoadFrom(CompactFolder, Names[Index]);
      PlainMap := LoadFrom(PlainFolder, Names[Index]);
      try
        Check((TextMap <> nil) and (CompactMap <> nil) and (PlainMap <> nil), 'compact CMap: ' + Names[Index] + ' loads');
        if (TextMap <> nil) and (CompactMap <> nil) and (PlainMap <> nil) then
        begin
          Check(SameCMaps(TextMap, CompactMap, Names[Index]), 'compact CMap: ' + Names[Index] + ' answers as its text');
          Check(SameCMaps(TextMap, PlainMap, Names[Index] + ' undeflated'),
            'compact CMap: ' + Names[Index] + ' undeflated answers as its text');
        end;
      finally
        TextMap.Free;
        CompactMap.Free;
        PlainMap.Free;
      end;
    end;
    CompactMap := LoadFrom(CompactFolder, Names[1]);
    Check((CompactMap <> nil) and CompactMap.IsVertical and (CompactMap.CidOf($8141, 2) = 7887) and
      (CompactMap.CidOf($8143, 2) = 636) and (CompactMap.CidOf($8250, 2) = 5) and (CompactMap.CidOf($A0A0A1, 3) = 20001),
      'compact CMap: vertical over the horizontal it names');
    CompactMap.Free;
    Data := ReadBytes(CompactFolder + PathDelim + 'Test-Base-V');
    Check(DecodeCompactCMap(Data, Contents) and (Contents.ParentName = 'Test-Base-H') and (Length(Contents.Cids) = 2),
      'compact CMap: usecmap kept as a reference, the cidchars of a run folded');
    Data := ReadBytes(CompactFolder + PathDelim + 'Test-Base-H');
    Check(DecodeCompactCMap(Data, Contents) and (Length(Contents.Cids) = 6),
      'compact CMap: cidchars 50, 51, 52 fold into one range');
    Data := ReadBytes(CompactFolder + PathDelim + 'Test-Unicode');
    Check(DecodeCompactCMap(Data, Contents) and (Length(Contents.Unicodes) = 11),
      'compact CMap: consecutive bfchars fold into one range');
  finally
    for Index := 0 to High(Names) do
    begin
      DeleteFile(TextFolder + PathDelim + Names[Index]);
      DeleteFile(CompactFolder + PathDelim + Names[Index]);
      DeleteFile(PlainFolder + PathDelim + Names[Index]);
    end;
    RemoveDir(TextFolder);
    RemoveDir(CompactFolder);
    RemoveDir(PlainFolder);
  end;
end;

{ Broken compact files }

procedure ExerciseCompact(const Data: TBytes);
var
  Contents: TCompactCMap;
  Folder: string;
  CMap: TPdfCMap;
  Text: RawByteString;
  Position: LongInt;
  Code: LongWord;
  ByteCount: LongInt;
  Index: LongInt;
begin
  if not DecodeCompactCMap(Data, Contents) then
    Exit;
  Folder := MakeFolder('broken-cmaps');
  try
    WriteBytes(Folder + PathDelim + 'Broken', Data);
    CMap := LoadFrom(Folder, 'Broken');
    if CMap = nil then
      Exit;
    try
      SetLength(Text, 32);
      for Index := 1 to Length(Text) do
        Text[Index] := Chr(NextRandom(256));
      Position := 0;
      while CMap.NextCode(Text, Position, Code, ByteCount) do
      begin
        CMap.CidOf(Code, ByteCount);
        CMap.UnicodeOf(Code, ByteCount);
      end;
    finally
      CMap.Free;
    end;
  finally
    DeleteFile(Folder + PathDelim + 'Broken');
    RemoveDir(Folder);
  end;
end;

procedure CheckBrokenCompact;
var
  Source: TCompactCMap;
  CMap: TPdfCMap;
  Good: TBytes;
  Mutant: TBytes;
  Contents: TCompactCMap;
  Cut: LongInt;
  Round: LongInt;
  Edit: LongInt;
  Failures: LongInt;
  Accepted: LongInt;
begin
  CMap := LoadCMapData(TextBytes(UnicodeCMap));
  CMap.GetCompactContents(Source);
  CMap.Free;
  Good := EncodeCompactCMap(Source, False);
  Check(DecodeCompactCMap(Good, Contents), 'broken compact: the good file reads');
  Mutant := Copy(Good, 0, Length(Good));
  Mutant[6] := 2;
  Check(not DecodeCompactCMap(Mutant, Contents), 'broken compact: another version is refused');
  Accepted := 0;
  for Cut := 0 to Length(Good) - 1 do
    if DecodeCompactCMap(Copy(Good, 0, Cut), Contents) then
      Inc(Accepted);
  Check(Accepted = 0, 'broken compact: every truncation is refused');
  Mutant := Copy(Good, 0, Length(Good));
  SetLength(Mutant, Length(Mutant) + 1);
  Check(not DecodeCompactCMap(Mutant, Contents), 'broken compact: bytes after the end are refused');
  Failures := 0;
  for Round := 1 to 3000 do
  begin
    if Round mod 2 = 0 then
      Mutant := Copy(Good, 0, Length(Good))
    else
      Mutant := EncodeCompactCMap(Source, True);
    for Edit := 0 to LongInt(NextRandom(4)) do
      Mutant[CompactCMapHeaderSize + NextRandom(Length(Mutant) - CompactCMapHeaderSize)] := NextRandom(256);
    try
      ExerciseCompact(Mutant);
    except
      on E: Exception do
      begin
        Inc(Failures);
        if Failures < 5 then
          WriteLn('broken compact mutation ', Round, ': ', E.ClassName, ': ', E.Message);
      end;
    end;
  end;
  Check(Failures = 0, 'broken compact: 3000 mutations read without exceptions');
end;

{ The predefined CMaps make pdf-test compiled }

function FolderFiles(const Folder: string): TStringList;
var
  Search: TSearchRec;
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faAnyFile, Search) = 0 then
  begin
    repeat
      if ((Search.Attr and faDirectory) = 0) and (Search.Name[1] <> '.') then
        Result.Add(Search.Name);
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

{ Times the first load of Name from the compiled folder and from the
  text folder that has it. }
procedure CheckLoadingSpeed(const CompiledFolder: string; const SourceFolders: TStringArray; const Name: string);
var
  SourceFolder: string;
  Folder: string;
  Start: QWord;
  CompactTime, TextTime: QWord;
  CMap: TPdfCMap;
  Saved: string;
begin
  SourceFolder := '';
  for Folder in SourceFolders do
    if (Folder <> '') and FileExists(IncludeTrailingPathDelimiter(Folder) + Name) then
      SourceFolder := Folder;
  if (SourceFolder = '') or not FileExists(IncludeTrailingPathDelimiter(CompiledFolder) + Name) then
    Exit;
  Saved := CMapDirectory;
  try
    CMapDirectory := CompiledFolder;
    Start := GetTickCount64;
    CMap := LoadPredefinedCMap(Name);
    CompactTime := GetTickCount64 - Start;
    Check(CMap <> nil, 'compiled CMaps: ' + Name + ' loads');
    CMap.Free;
    CMapDirectory := SourceFolder;
    Start := GetTickCount64;
    CMap := LoadPredefinedCMap(Name);
    TextTime := GetTickCount64 - Start;
    CMap.Free;
  finally
    CMapDirectory := Saved;
  end;
  WriteLn('note: ', Name, ' loads in ', CompactTime, ' ms compact, ', TextTime, ' ms from its text');
  Check(CompactTime < 200, 'compiled CMaps: ' + Name + ' loads quickly');
end;

procedure CompareCompiledCMaps(const CompiledFolder: string; const SourceFolders: TStringArray);
var
  FolderIndex: LongInt;
  Names: TStringList;
  Index: LongInt;
  TextMap, CompactMap: TPdfCMap;
  Compared, Different, Missing: LongInt;
begin
  Compared := 0;
  Different := 0;
  Missing := 0;
  for FolderIndex := 0 to High(SourceFolders) do
  begin
    if SourceFolders[FolderIndex] = '' then
      Continue;
    Names := FolderFiles(SourceFolders[FolderIndex]);
    try
      for Index := 0 to Names.Count - 1 do
      begin
        TextMap := LoadFrom(SourceFolders[FolderIndex], Names[Index]);
        if TextMap = nil then
          Continue;
        CompactMap := LoadFrom(CompiledFolder, Names[Index]);
        try
          if CompactMap = nil then
          begin
            Inc(Missing);
            WriteLn('compiled CMaps: ', Names[Index], ' missing');
          end
          else
          begin
            Inc(Compared);
            if not SameCMaps(TextMap, CompactMap, Names[Index]) then
              Inc(Different);
          end;
        finally
          TextMap.Free;
          CompactMap.Free;
        end;
      end;
    finally
      Names.Free;
    end;
  end;
  WriteLn('note: ', Compared, ' compiled CMaps compared with their text');
  Check(Compared > 100, 'compiled CMaps: the predefined CMaps compared');
  Check((Different = 0) and (Missing = 0), 'compiled CMaps: every one answers as its text');
end;

procedure CheckCidToUnicodeMaps(const CompiledFolder: string);
var
  Saved: string;
  Map: TPdfCMap;
  Ordering: string;
const
  Orderings: array[0..4] of string = ('Japan1', 'GB1', 'CNS1', 'Korea1', 'KR');
begin
  Saved := CMapDirectory;
  CMapDirectory := CompiledFolder;
  try
    for Ordering in Orderings do
    begin
      Map := CidToUnicodeMap('Adobe', Ordering);
      Check((Map <> nil) and (Map.UnicodeOf(34, 2) = 'A') and (Map.UnicodeOf(1, 2) = ' '),
        'compiled CMaps: Adobe-' + Ordering + '-UCS2 gives CIDs their text');
    end;
    Map := CidToUnicodeMap('Adobe', 'Japan1');
    Check((Map <> nil) and (Map.UnicodeOf(843, 2) = #$E3#$81#$82) and (Map.UnicodeOf(7887, 2) = #$E3#$80#$81),
      'compiled CMaps: Adobe-Japan1-UCS2: U+3042, and U+3001 for its vertical form');
  finally
    CMapDirectory := Saved;
  end;
end;

{ Text of a page, without the spaces and line breaks extraction puts
  between pieces. }
function PageTextWithoutSpaces(const Path: string): string;
var
  Document: TPdfDocument;
  Text: TPdfPageText;
  Whole: string;
  Index: LongInt;
begin
  Result := '';
  Document := TPdfDocument.Create;
  try
    if (Document.OpenFile(Path) <> OpenSucceeded) or (Document.PageCount = 0) then
      Exit;
    Text := ExtractPageText(Document, Document.Pages[0]);
    try
      Whole := Text.Text;
      for Index := 1 to Length(Whole) do
        if not (Whole[Index] in [' ', #10, #13, #9]) then
          Result := Result + Whole[Index];
    finally
      Text.Free;
    end;
  finally
    Document.Free;
  end;
end;

{ Dark pixels of the page drawn at 72 DPI between Left and Right, Top and
  Bottom (pixels from the top left). }
function DarkPixels(const Path: string; Left, Top, Right, Bottom: LongInt): LongInt;
var
  Document: TPdfDocument;
  Raster: TPdfRaster;
  X, Y: LongInt;
begin
  Result := 0;
  Document := TPdfDocument.Create;
  try
    if (Document.OpenFile(Path) <> OpenSucceeded) or (Document.PageCount = 0) then
      Exit;
    Raster := RenderPageToRaster(Document, Document.Pages[0], 1, 0);
    if Raster = nil then
      Exit;
    try
      for Y := Top to Bottom - 1 do
        for X := Left to Right - 1 do
          if (X < Raster.Width) and (Y < Raster.Height) and ((Raster.Pixels[Y * Raster.Width + X] and $FF) < 128) then
            Inc(Result);
    finally
      Raster.Free;
    end;
  finally
    Document.Free;
  end;
end;

procedure CheckCjkDocuments(const TestFolder, FontFolder, CompiledFolder: string);
const
  CjkLines: array[0..4] of string = (
    '日本語のテキストPDF', '縦書き、漢字', '中文文本', '繁體中文', '한국어텍스트');
  MixedFonts = '~/Downloads/sources/pdfjs-samples/mixedfonts.pdf';
  Alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
var
  Saved: string;
  Text: string;
  Line: string;
  MixedPath: string;
  Dark: LongInt;
begin
  Saved := CMapDirectory;
  CMapDirectory := CompiledFolder;
  FontDirectory := FontFolder;
  try
    Text := PageTextWithoutSpaces(TestFolder + 'files/cjk-predefined.pdf');
    for Line in CjkLines do
      Check(Pos(Line, Text) > 0, 'cjk-predefined.pdf: ' + Line);
    for Line in CjkLines do
      if Pos(Line, Text) = 0 then
      begin
        WriteLn('cjk-predefined.pdf gave: ', Text);
        Break;
      end;
    { The vertical line runs down from (10, 140) in PDF units, centred on
      x = 10: left of x = 10, where the other lines start, only it draws. }
    Dark := DarkPixels(TestFolder + 'files/cjk-predefined.pdf', 2, 58, 9, 154);
    WriteLn('note: ', Dark, ' dark pixels left of the horizontal lines');
    Check(Dark > 40, 'cjk-predefined.pdf: the vertical line drawn down from its origin');
    MixedPath := StringReplace(MixedFonts, '~', GetEnvironmentVariable('HOME'), []);
    if FileExists(MixedPath) then
    begin
      { The alphabet three times: the core, TrueType and CID-0 fonts'. }
      Text := StringReplace(PageTextWithoutSpaces(MixedPath), Alphabet, '@', [rfReplaceAll]);
      Check(Length(Text) - Length(StringReplace(Text, '@', '', [rfReplaceAll])) = 3,
        'mixedfonts.pdf: the CID-0 line through UniJIS-UTF16-H');
    end
    else
      WriteLn('note: ', MixedPath, ' not found; PDF.js''s mixedfonts.pdf check skipped');
  finally
    CMapDirectory := Saved;
  end;
end;

procedure RunCompactCMapChecks(const TestFolder, FontFolder: string);
var
  CompiledFolder: string;
  SourceFolders: TStringArray;
begin
  CheckWrittenCMaps;
  CheckBrokenCompact;
  CompiledFolder := GetEnvironmentVariable('PDF_TEST_COMPILED_CMAPS');
  SourceFolders := GetEnvironmentVariable('PDF_TEST_CMAP_SOURCES').Split([' ']);
  if (CompiledFolder = '') or not DirectoryExists(CompiledFolder) or
     not FileExists(IncludeTrailingPathDelimiter(CompiledFolder) + 'UniJIS-UTF16-H') then
  begin
    WriteLn('note: no compiled predefined CMaps (make pdf-cmaps downloads them); their checks skipped');
    Exit;
  end;
  CheckLoadingSpeed(CompiledFolder, SourceFolders, 'UniJIS-UTF32-H');
  CheckLoadingSpeed(CompiledFolder, SourceFolders, 'UniCNS-UTF8-H');
  CompareCompiledCMaps(CompiledFolder, SourceFolders);
  CheckCidToUnicodeMaps(CompiledFolder);
  CheckCjkDocuments(TestFolder, FontFolder, CompiledFolder);
end;

end.
