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
  Checks of libpdf's CMaps (Pdf.CMaps).

  Embedded CMaps written here: codespaces of 1- and 2-byte codes with
  full, partial and no matches; cidrange, cidchar and notdefrange with
  a later definition overriding an earlier one; ToUnicode maps with
  bfchar, bfrange incremented across a byte and in the array form,
  surrogate pairs, ligatures, glyph names; usecmap to a name and
  /UseCMap to a stream, chains deeper than allowed. The built-in
  Identity CMaps; predefined ones from poppler-data's folder when the
  host has it (/usr/share/poppler/cMap, skipped otherwise), and a
  folder made here with a collection subfolder. Then broken CMaps and
  mutations of the good ones: nothing may crash or hang.
}
unit PdfTest.CMaps;

{$mode objfpc}
{$H+}

interface

procedure RunCMapChecks(const DataFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Pdf.Objects,
  Pdf.Document,
  Pdf.CMaps,
  TestChecks;

const
  PopplerCMaps = '/usr/share/poppler/cMap';

  EncodingCMap: PChar =
    '%!PS-Adobe-3.0 Resource-CMap'#10 +
    '/CIDInit /ProcSet findresource begin 12 dict begin begincmap'#10 +
    '/CIDSystemInfo 3 dict dup begin /Registry (Test) def /Ordering (Mixed) def /Supplement 0 def end def'#10 +
    '/CMapName /Test-Mixed def /CMapType 1 def'#10 +
    '/WMode 1 def'#10 +
    '2 begincodespacerange <00> <80> <8140> <9FFC> endcodespacerange'#10 +
    '2 begincidrange <20> <7e> 1 <8140> <817e> 633 endcidrange'#10 +
    '1 begincidchar <8150> 9999 endcidchar'#10 +
    '1 beginnotdefrange <8240> <82fc> 5 endnotdefrange'#10 +
    '1 begincidrange (\001) (\002) 7 endcidrange'#10 +
    'endcmap CMapName currentdict /CMap defineresource pop end end'#10;

  UnicodeCMap: PChar =
    '/CIDInit /ProcSet findresource begin 12 dict begin begincmap'#10 +
    '1 begincodespacerange <0000> <FFFF> endcodespacerange'#10 +
    '4 beginbfchar'#10 +
    '<0001> <0041>'#10 +
    '<0002> <D83DDE00>'#10 +
    '<0003> <00660069>'#10 +
    '<0004> /Aacute'#10 +
    'endbfchar'#10 +
    '3 beginbfrange'#10 +
    '<0010> <0012> <0061>'#10 +
    '<0020> <0022> [<0058> <0059005A> <D835DC00>]'#10 +
    '<00FE> <0101> <00FE>'#10 +
    'endbfrange'#10 +
    '1 beginbfchar <0011> <2603> endbfchar'#10 +
    'endcmap end end'#10;

  UseIdentityCMap: PChar =
    '/Identity-H usecmap'#10 +
    '1 begincidchar <0005> 77 endcidchar'#10;

  BrokenCMaps: array[0..13] of string = (
    '',
    'begincodespacerange',
    'begincodespacerange <00> endcodespacerange begincidrange <00> <ff>',
    'begincidrange <0000> <FFFFFFFFFF> 0 <00> <0000> 1 <0000> <00> 2 endcidrange',
    'beginbfrange <0000> <FFFF> [<0041>] <0000> <FFFF> [ [ [ endbfrange',
    'beginbfrange <00000000> <FFFFFFFF> <0041> endbfrange',
    'begincidrange <ff> <00> 5 <00> <ff> -5 <00> <ff> 1e30 endcidrange',
    '/WMode /x def /WMode def def usecmap /Nothing usecmap /../../etc/passwd usecmap',
    'beginbfchar <01> <> <02> () <03> /nosuchglyphname <04> 12 endbfchar',
    '[[[[[[[[[[[[[ <<<<<< >>>> (unterminated',
    'begincodespacerange <0000000000> <ffffffffff> <> <> endcodespacerange',
    'beginnotdefrange <00> <ff> endnotdefrange beginnotdefchar <41> 3 endnotdefchar',
    'beginbfrange <0000> <0005> [<0041> <0042>] endbfrange beginbfchar <0001> <0043> endbfchar',
    '1 begincidrange <0000> <ffff> 0 endcidrange 1 begincidrange <0000> <ffff> 2147483647 endcidrange'
  );

var
  RandomState: LongWord = 12345;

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

function TextToBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Length(Text) > 0 then
    Move(Text[1], Result[0], Length(Text));
end;

function CMapFromText(const Text: string): TPdfCMap;
begin
  Result := LoadCMapData(TextToBytes(Text));
end;

{ The codes NextCode reads from Text, as "code/count" separated by spaces. }
function ReadCodes(CMap: TPdfCMap; const Text: RawByteString): string;
var
  Position: LongInt;
  Code: LongWord;
  ByteCount: LongInt;
begin
  Result := '';
  Position := 0;
  while CMap.NextCode(Text, Position, Code, ByteCount) do
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + IntToHex(Code, 2 * ByteCount) + '/' + IntToStr(ByteCount);
  end;
end;

procedure CheckEncodingCMap;
var
  CMap: TPdfCMap;
begin
  CMap := CMapFromText(EncodingCMap);
  Check(CMap <> nil, 'encoding CMap: loads');
  if CMap = nil then
    Exit;
  try
    Check(ReadCodes(CMap, #$41#$81#$40#$81#$50#$82#$41#$FF) = '41/1 8140/2 8150/2 8241/2 FF/1',
      'encoding CMap: 1- and 2-byte codes, no match is 1 byte');
    Check(ReadCodes(CMap, #$81#$20#$41) = '8120/2 41/1', 'encoding CMap: partial match takes the range''s length');
    Check(ReadCodes(CMap, #$41#$81) = '41/1 81/1', 'encoding CMap: a code cut short by the end');
    Check(CMap.CidOf($41, 1) = $41 - $20 + 1, 'encoding CMap: cidrange of 1-byte codes');
    Check(CMap.CidOf($8140, 2) = 633, 'encoding CMap: cidrange start');
    Check(CMap.CidOf($817E, 2) = 633 + $3E, 'encoding CMap: cidrange end');
    Check(CMap.CidOf($8150, 2) = 9999, 'encoding CMap: a later cidchar overrides');
    Check(CMap.CidOf($8151, 2) = 633 + $11, 'encoding CMap: the range goes on after it');
    Check(CMap.CidOf($8241, 2) = 5, 'encoding CMap: notdefrange');
    Check(CMap.CidOf($9000, 2) = -1, 'encoding CMap: unmapped code');
    Check(CMap.CidOf($41, 2) = -1, 'encoding CMap: same number, other length');
    Check(CMap.CidOf($02, 1) = 8, 'encoding CMap: literal string codes');
    Check(CMap.IsVertical, 'encoding CMap: /WMode 1');
    Check(not CMap.IsIdentity, 'encoding CMap: not identity');
  finally
    CMap.Free;
  end;
end;

procedure CheckUnicodeCMap;
var
  CMap: TPdfCMap;
begin
  CMap := CMapFromText(UnicodeCMap);
  Check(CMap <> nil, 'ToUnicode CMap: loads');
  if CMap = nil then
    Exit;
  try
    Check(CMap.UnicodeOf(1, 2) = 'A', 'ToUnicode: bfchar');
    Check(CMap.UnicodeOf(2, 2) = #$F0#$9F#$98#$80, 'ToUnicode: surrogate pair');
    Check(CMap.UnicodeOf(3, 2) = 'fi', 'ToUnicode: ligature');
    Check(CMap.UnicodeOf(4, 2) = #$C3#$81, 'ToUnicode: glyph name destination');
    Check(CMap.UnicodeOf($10, 2) = 'a', 'ToUnicode: bfrange start');
    Check(CMap.UnicodeOf($11, 2) = #$E2#$98#$83, 'ToUnicode: later bfchar overrides the range');
    Check(CMap.UnicodeOf($12, 2) = 'c', 'ToUnicode: bfrange end');
    Check(CMap.UnicodeOf($13, 2) = '', 'ToUnicode: past the range');
    Check(CMap.UnicodeOf($20, 2) = 'X', 'ToUnicode: array form');
    Check(CMap.UnicodeOf($21, 2) = 'YZ', 'ToUnicode: array form ligature');
    Check(CMap.UnicodeOf($22, 2) = #$F0#$9D#$90#$80, 'ToUnicode: array form surrogates');
    Check(CMap.UnicodeOf($FF, 2) = #$C3#$BF, 'ToUnicode: incremented');
    Check(CMap.UnicodeOf($100, 2) = #$C4#$80, 'ToUnicode: incremented with a carry');
    Check(CMap.UnicodeOf($101, 2) = #$C4#$81, 'ToUnicode: incremented past the carry');
    Check(CMap.UnicodeOf(1, 1) = 'A', 'ToUnicode: a code of another length still found');
    Check(CMap.CidOf(1, 2) = -1, 'ToUnicode: no CIDs');
    Check(not CMap.IsVertical, 'ToUnicode: horizontal');
  finally
    CMap.Free;
  end;
  { cidrange-style unicode map }
  CMap := CMapFromText('1 begincodespacerange <00> <ff> endcodespacerange 1 begincidrange <41> <43> 945 endcidrange');
  try
    Check((CMap <> nil) and (CMap.UnicodeOf($42, 1) = #$CE#$B2), 'ToUnicode: written with cidrange');
  finally
    CMap.Free;
  end;
  { no codespace: codes as long as the mappings' }
  CMap := CMapFromText('beginbfchar <0041> <0042> endbfchar');
  try
    Check((CMap <> nil) and (ReadCodes(CMap, #0#$41#0) = '0041/2 00/1') and (CMap.UnicodeOf($41, 2) = 'B'),
      'ToUnicode: no codespace');
  finally
    CMap.Free;
  end;
end;

procedure CheckIdentity;
var
  CMap: TPdfCMap;
  Name: TPdfObject;
begin
  CMap := LoadPredefinedCMap('Identity-H');
  Check(CMap <> nil, 'Identity-H: built in');
  if CMap <> nil then
  begin
    Check(CMap.IsIdentity and not CMap.IsVertical, 'Identity-H: identity, horizontal');
    Check(ReadCodes(CMap, #$12#$34#$00#$41#$FF) = '1234/2 0041/2 FF/1', 'Identity-H: 2-byte codes');
    Check((CMap.CidOf($1234, 2) = $1234) and (CMap.CidOf(0, 2) = 0), 'Identity-H: CID is the code');
    CMap.Free;
  end;
  Name := MakeName('Identity-V');
  CMap := LoadCMap(nil, Name);
  Check((CMap <> nil) and CMap.IsVertical and CMap.IsIdentity, 'Identity-V: by name object, vertical');
  CMap.Free;
  Name.Free;
  CMap := CMapFromText(UseIdentityCMap);
  Check(CMap <> nil, 'usecmap Identity-H: loads');
  if CMap <> nil then
  begin
    Check((CMap.CidOf(5, 2) = 77) and (CMap.CidOf(6, 2) = 6), 'usecmap Identity-H: own entries first, then the used');
    Check(ReadCodes(CMap, #$00#$05) = '0005/2', 'usecmap Identity-H: shares the codespace');
    CMap.Free;
  end;
end;

function MakeCMapStream(const Text: string): TPdfObject;
begin
  Result := TPdfObject.Create(PdfStream);
  Result.StreamBytes := TextToBytes(Text);
  Result.HasOwnBytes := True;
  Result.StreamLength := Length(Text);
end;

procedure CheckEmbeddedStreams;
var
  Document: TPdfDocument;
  Child: TPdfObject;
  Parent: TPdfObject;
  Chain: TPdfObject;
  Link: TPdfObject;
  CMap: TPdfCMap;
  Index: LongInt;
begin
  Document := TPdfDocument.Create;
  try
    Parent := MakeCMapStream('1 begincodespacerange <00> <ff> endcodespacerange 1 begincidrange <00> <ff> 100 endcidrange');
    Child := MakeCMapStream('1 begincidchar <41> 5 endcidchar');
    Child.SetValue('UseCMap', Parent);
    Child.SetValue('WMode', MakeInteger(1));
    CMap := LoadCMap(Document, Child);
    Check(CMap <> nil, 'embedded stream: loads');
    if CMap <> nil then
    begin
      Check((CMap.CidOf($41, 1) = 5) and (CMap.CidOf($42, 1) = 100 + $42), 'embedded stream: /UseCMap stream');
      Check(ReadCodes(CMap, #$41#$42) = '41/1 42/1', 'embedded stream: the used CMap''s codespace');
      Check(CMap.IsVertical, 'embedded stream: /WMode in its dictionary');
      CMap.Free;
    end;
    Child.Free;
    { A chain deeper than allowed: the deep end is dropped. }
    Chain := MakeCMapStream('1 begincidchar <00> 0 endcidchar');
    for Index := 1 to 20 do
    begin
      Link := MakeCMapStream('1 begincidchar <' + IntToHex(Index, 2) + '> ' + IntToStr(Index) + ' endcidchar');
      Link.SetValue('UseCMap', Chain);
      Chain := Link;
    end;
    CMap := LoadCMap(Document, Chain);
    Check((CMap <> nil) and (CMap.CidOf(20, 1) = 20) and (CMap.CidOf(12, 1) = 12) and (CMap.CidOf(1, 1) = -1),
      'embedded stream: usecmap depth limited');
    CMap.Free;
    Chain.Free;
  finally
    Document.Free;
  end;
end;

procedure CheckPoppler;
var
  Saved: string;
  CMap: TPdfCMap;
  Shared: TPdfCMap;
  Start: QWord;
begin
  if not DirectoryExists(PopplerCMaps) then
  begin
    WriteLn('note: ', PopplerCMaps, ' not found (poppler-data); predefined CMap checks skipped');
    Exit;
  end;
  Saved := CMapDirectory;
  CMapDirectory := PopplerCMaps;
  try
    Start := GetTickCount64;
    CMap := LoadPredefinedCMap('UniJIS-UCS2-H');
    Check(CMap <> nil, 'UniJIS-UCS2-H: loads');
    if CMap <> nil then
    begin
      Check(ReadCodes(CMap, #$30#$42) = '3042/2', 'UniJIS-UCS2-H: codespace');
      Check(CMap.CidOf($3042, 2) = 843, 'UniJIS-UCS2-H: U+3042 is CID 843');
      Check(CMap.CidOf($3001, 2) = 634, 'UniJIS-UCS2-H: U+3001');
      Check(CMap.CidOf($0010, 2) = 1, 'UniJIS-UCS2-H: notdefrange');
      Check(not CMap.IsVertical, 'UniJIS-UCS2-H: horizontal');
      CMap.Free;
    end;
    Check(GetTickCount64 - Start < 5000, 'UniJIS-UCS2-H: parsed in reasonable time');
    CMap := LoadPredefinedCMap('UniJIS-UCS2-V');
    Check((CMap <> nil) and CMap.IsVertical and (CMap.CidOf($3001, 2) = 7887) and (CMap.CidOf($3042, 2) = 843),
      'UniJIS-UCS2-V: vertical forms over the usecmap of -H');
    CMap.Free;
    CMap := LoadPredefinedCMap('90ms-RKSJ-H');
    Check((CMap <> nil) and (ReadCodes(CMap, 'A'#$82#$A0) = '41/1 82A0/2') and (CMap.CidOf($82A0, 2) = 843),
      '90ms-RKSJ-H: Shift-JIS codes');
    CMap.Free;
    Shared := CidToUnicodeMap('Adobe', 'Japan1');
    Check(Shared <> nil, 'CidToUnicodeMap Adobe-Japan1: loads');
    if Shared <> nil then
    begin
      Check(Shared.UnicodeOf(843, 2) = #$E3#$81#$82, 'CidToUnicodeMap Adobe-Japan1: CID 843 is U+3042');
      Check(CidToUnicodeMap('Adobe', 'Japan1') = Shared, 'CidToUnicodeMap: shared');
    end;
    Check(CidToUnicodeMap('Adobe', 'GB1') <> nil, 'CidToUnicodeMap Adobe-GB1');
    Check(CidToUnicodeMap('Adobe', 'KR') <> nil, 'CidToUnicodeMap Adobe-KR');
    Check(CidToUnicodeMap('Adobe', 'Nothing') = nil, 'CidToUnicodeMap: absent collection');
    Check(LoadPredefinedCMap('../cMap/Identity-H2') = nil, 'predefined: unsafe name refused');
  finally
    CMapDirectory := Saved;
  end;
end;

{ A folder made here: one CMap flat, one in a collection subfolder. }
procedure CheckFolderLayouts;
var
  Folder: string;
  Saved: string;
  CMap: TPdfCMap;
  List: TStringList;
begin
  Folder := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'pdftest-cmaps-' + IntToStr(GetProcessID);
  ForceDirectories(Folder + PathDelim + 'Test-Collection');
  List := TStringList.Create;
  Saved := CMapDirectory;
  try
    List.Text := '1 begincodespacerange <00> <ff> endcodespacerange 1 begincidchar <41> 11 endcidchar';
    List.SaveToFile(Folder + PathDelim + 'Flat-H');
    List.Text := '/Flat-H usecmap /WMode 1 def 1 begincidchar <42> 12 endcidchar';
    List.SaveToFile(Folder + PathDelim + 'Test-Collection' + PathDelim + 'Nested-V');
    CMapDirectory := Folder;
    CMap := LoadPredefinedCMap('Flat-H');
    Check((CMap <> nil) and (CMap.CidOf($41, 1) = 11), 'CMap folder: flat file');
    CMap.Free;
    CMap := LoadPredefinedCMap('Nested-V');
    Check((CMap <> nil) and (CMap.CidOf($42, 1) = 12) and (CMap.CidOf($41, 1) = 11) and CMap.IsVertical,
      'CMap folder: collection subfolder, usecmap across folders');
    CMap.Free;
    CMapDirectory := Folder + PathDelim + 'missing';
    Check(LoadPredefinedCMap('Flat-H') = nil, 'CMap folder: absent');
    CMap := LoadPredefinedCMap('Identity-H');
    Check(CMap <> nil, 'CMap folder: Identity without a folder');
    CMap.Free;
  finally
    CMapDirectory := Saved;
    List.Free;
    DeleteFile(Folder + PathDelim + 'Flat-H');
    DeleteFile(Folder + PathDelim + 'Test-Collection' + PathDelim + 'Nested-V');
    RemoveDir(Folder + PathDelim + 'Test-Collection');
    RemoveDir(Folder);
  end;
end;

{ Every lookup on a CMap, with codes and text that need not fit it. }
procedure ExerciseCMap(CMap: TPdfCMap);
var
  Text: RawByteString;
  Index: LongInt;
  Position: LongInt;
  Code: LongWord;
  ByteCount: LongInt;
  Steps: LongInt;
begin
  SetLength(Text, 64);
  for Index := 1 to Length(Text) do
    Text[Index] := Chr(NextRandom(256));
  Position := 0;
  Steps := 0;
  while CMap.NextCode(Text, Position, Code, ByteCount) do
  begin
    CMap.CidOf(Code, ByteCount);
    CMap.UnicodeOf(Code, ByteCount);
    Inc(Steps);
    if Steps > Length(Text) then
      Break;
  end;
  for Index := 0 to 63 do
  begin
    CMap.CidOf(NextRandom($10000), 1 + NextRandom(5));
    CMap.UnicodeOf(NextRandom($10000), NextRandom(6));
  end;
  CMap.IsVertical;
  CMap.IsIdentity;
end;

procedure CheckBroken;
var
  Index: LongInt;
  CMap: TPdfCMap;
  Survived: Boolean;
begin
  Survived := True;
  for Index := 0 to High(BrokenCMaps) do
    try
      CMap := CMapFromText(BrokenCMaps[Index]);
      if CMap <> nil then
        ExerciseCMap(CMap);
      CMap.Free;
    except
      on E: Exception do
      begin
        Survived := False;
        WriteLn('broken CMap ', Index, ': ', E.ClassName, ': ', E.Message);
      end;
    end;
  Check(Survived, 'broken CMaps: no exceptions');
  CMap := CMapFromText(BrokenCMaps[12]);
  Check((CMap <> nil) and (CMap.UnicodeOf(1, 2) = 'C') and (CMap.UnicodeOf(0, 2) = 'A') and
    (CMap.UnicodeOf(2, 2) = ''), 'broken CMaps: a short array maps what it has');
  CMap.Free;
  CMap := CMapFromText(BrokenCMaps[5]);
  Check((CMap <> nil) and (CMap.UnicodeOf(0, 4) = 'A') and (CMap.UnicodeOf($10000, 4) = ''),
    'broken CMaps: bfrange clipped to 65536 codes');
  CMap.Free;
end;

procedure MutateAndLoad(const Source: string; Rounds: LongInt; const Title: string);
var
  Round: LongInt;
  Text: string;
  Edits: LongInt;
  Edit: LongInt;
  Position: LongInt;
  CMap: TPdfCMap;
  Failures: LongInt;
const
  Pieces: array[0..9] of string = ('<', '>', '[', ']', 'begincidrange', 'endbfrange', 'usecmap', '<FFFFFFFF>',
    '99999999999', '/Identity-V');
begin
  Failures := 0;
  for Round := 1 to Rounds do
  begin
    Text := Source;
    Edits := 1 + NextRandom(6);
    for Edit := 1 to Edits do
    begin
      if Length(Text) = 0 then
        Break;
      Position := 1 + NextRandom(Length(Text));
      case NextRandom(4) of
        0: Text[Position] := Chr(NextRandom(256));
        1: Delete(Text, Position, 1 + NextRandom(16));
        2: Insert(Pieces[NextRandom(Length(Pieces))], Text, Position);
        3: SetLength(Text, Position);
      end;
    end;
    try
      CMap := CMapFromText(Text);
      if CMap <> nil then
        ExerciseCMap(CMap);
      CMap.Free;
    except
      on E: Exception do
      begin
        Inc(Failures);
        if Failures < 5 then
          WriteLn(Title, ' mutation ', Round, ': ', E.ClassName, ': ', E.Message, ' at ', BackTraceStrFunc(ExceptAddr));
      end;
    end;
  end;
  Check(Failures = 0, Title + ': ' + IntToStr(Rounds) + ' mutations load without exceptions');
end;

procedure RunCMapChecks(const DataFolder: string);
begin
  CheckEncodingCMap;
  CheckUnicodeCMap;
  CheckIdentity;
  CheckEmbeddedStreams;
  CheckPoppler;
  CheckFolderLayouts;
  CheckBroken;
  MutateAndLoad(EncodingCMap, 3000, 'encoding CMap');
  MutateAndLoad(UnicodeCMap, 3000, 'ToUnicode CMap');
end;

end.
