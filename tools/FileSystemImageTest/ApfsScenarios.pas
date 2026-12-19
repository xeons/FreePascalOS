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
  Work for FileSystemImageTest that reads APFS volumes, named in the
  manifest as "read-scenario-NAME" (the images are made by
  make-images.py with scripts/apfs-tool.py; the driver only reads):

    apfs-features      files compressed the Mac's ways (zlib, LZVN,
                       LZFSE, stored; in the attribute or the resource
                       fork), a sparse file (holes read as zeros), a
                       clone, a file in many extents, hard links (one
                       node, three links), symbolic links, owners and
                       modes, names in another case and another
                       normalization (case-insensitive volume), a
                       directory of hundreds of names (a tree of several
                       levels), the volume's name
    apfs-case-sensitive  the same names on a case-sensitive volume:
                       another case is another name, another
                       normalization the same name
    apfs-unhashed      a volume sensitive to both (names kept without
                       hashes): either is another name
    apfs-volumes       of three volumes, the encrypted one is passed over
                       and the data volume mounted
}
unit ApfsScenarios;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ImageHarness;

{ The scenario called Name, nil if there is none. }
function FindApfsScenario(const Name: string): TImageScenario;

implementation

uses
  FileSystem.Types,
  AppleScenarioSupport;

const
  ComposedCafe = 'caf'#$C3#$A9'.txt';
  DecomposedCafe = 'cafe'#$CC#$81'.txt';

{ Bytes as make-images.py writes sparse.bin: sixteen blocks, every
  fourth from the second a hole. }
function SparsePattern: TBytes;
var
  Block: Integer;
begin
  Result := nil;
  SetLength(Result, 16 * 4096);
  for Block := 0 to 15 do
    if Block mod 4 = 1 then
      FillChar(Result[Block * 4096], 4096, 0)
    else
      FillChar(Result[Block * 4096], 4096, 1 + Block mod 7);
end;

function Zeros(Length: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Length);
  if Length > 0 then
    FillChar(Result[0], Length, 0);
end;

function ClonePattern: TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, 50000);
  for Index := 0 to High(Result) do
    Result[Index] := Byte((Index * 13) mod 256);
end;

procedure ExpectNameFound(Volume: PVolume; const Name: string; Wanted: Boolean; var Outcome: TImageOutcome);
const
  Verdicts: array[Boolean] of string = ('found', 'not found');
begin
  Expect(Outcome, NameExists(Volume, Volume^.RootNode, Name) = Wanted,
    Format('%s is wrongly %s', [Name, Verdicts[Wanted]]));
end;

procedure ExpectCount(Volume: PVolume; const Path: string; Wanted: Integer; var Outcome: TImageOutcome);
var
  Node: PNode;
  Count: Integer;
begin
  if Path = '' then
    Count := CountEntries(Volume, Volume^.RootNode, Outcome)
  else if OpenPath(Volume, Path, Node) = StatusSuccess then
  begin
    Count := CountEntries(Volume, Node, Outcome);
    Volume^.Driver^.ReleaseNode(Node);
  end
  else
    Count := -1;
  Expect(Outcome, Count = Wanted, Format('"%s" lists %d names, not %d', [Path, Count, Wanted]));
end;

procedure ReadOffsets(Volume: PVolume; var Outcome: TImageOutcome);
var
  Node: PNode;
  Buffer: array[0..99] of Byte;
  BytesRead: QWord;
  Expected: TBytes;
begin
  if OpenPath(Volume, 'sparse.bin', Node) <> StatusSuccess then
  begin
    Expect(Outcome, False, 'sparse.bin is not found');
    Exit;
  end;
  Expected := SparsePattern;
  { Across a hole's end. }
  Note(Outcome, Volume^.Driver^.ReadFile(Node, 2 * 4096 - 50, @Buffer[0], 100, BytesRead));
  Expect(Outcome, (BytesRead = 100) and CompareMem(@Buffer[0], @Expected[2 * 4096 - 50], 100),
    'sparse.bin reads wrong across a hole');
  { Past the end. }
  Note(Outcome, Volume^.Driver^.ReadFile(Node, Length(Expected) + 10, @Buffer[0], 100, BytesRead));
  Expect(Outcome, BytesRead = 0, 'sparse.bin reads past its end');
  Volume^.Driver^.ReleaseNode(Node);
end;

procedure ReadFeatures(Volume: PVolume; var Outcome: TImageOutcome);
const
  Compressed: array[0..6] of string = ('zlib-inline.txt', 'zlib-rsrc.txt', 'lzvn-inline.txt', 'lzvn-rsrc.txt',
    'lzfse-rsrc.txt', 'raw-inline.txt', 'raw-rsrc.txt');
var
  Driver: PFileSystemDriver;
  Node, Other: PNode;
  Index: Integer;
  Size: Integer;
begin
  Driver := Volume^.Driver;
  Expect(Outcome, string(PChar(@Volume^.VolumeLabel[0])) = 'Data', 'the volume is called ' +
    PChar(@Volume^.VolumeLabel[0]));
  Expect(Outcome, string(PChar(@Volume^.TypeName[0])) = 'apfs', 'the type is ' + PChar(@Volume^.TypeName[0]));
  ExpectContent(Volume, 'hello.txt', TextBytes('hello'#10), Outcome);
  ExpectContent(Volume, 'docs/deep/deeper/note.txt', TextBytes('deep'#10), Outcome);
  ExpectContent(Volume, 'docs/file123', TextBytes('file 123'#10), Outcome);
  for Index := 0 to High(Compressed) do
  begin
    if Pos('inline', Compressed[Index]) > 0 then
      Size := 30000
    else
      Size := 200000;
    ExpectContent(Volume, 'compressed/' + Compressed[Index], CompressibleText(Size), Outcome);
  end;
  ExpectContent(Volume, 'compressed/sample.txt', LzfseSampleText, Outcome);
  ExpectContent(Volume, 'frag.bin', SpreadPattern(20 * 4096 + 100), Outcome);
  ExpectContent(Volume, 'sparse.bin', SparsePattern, Outcome);
  ExpectContent(Volume, 'original.bin', ClonePattern, Outcome);
  ExpectContent(Volume, 'clone.bin', ClonePattern, Outcome);
  ExpectContent(Volume, 'big.bin', Zeros(300 * 1024), Outcome);
  ReadOffsets(Volume, Outcome);
  ExpectLink(Volume, 'link-to-hello', 'hello.txt', Outcome);
  ExpectLink(Volume, 'dangling', '/nowhere/x', Outcome);
  if (OpenPath(Volume, 'hard1', Node) = StatusSuccess) and (OpenPath(Volume, 'docs/hard2', Other) = StatusSuccess) then
  begin
    Expect(Outcome, Node^.Information.NodeNumber = Other^.Information.NodeNumber, 'hard links differ in node');
    Expect(Outcome, Node^.Information.LinkCount = 3, Format('hard1 has %d links', [Node^.Information.LinkCount]));
    Driver^.ReleaseNode(Node);
    Driver^.ReleaseNode(Other);
    ExpectContent(Volume, 'hard3', TextBytes('shared'#10), Outcome);
  end
  else
    Expect(Outcome, False, 'hard links are not found');
  if OpenPath(Volume, 'mode600.txt', Node) = StatusSuccess then
  begin
    Expect(Outcome, Node^.Information.Mode and $FFF = $180, Format('mode600.txt has mode %o', [Node^.Information.Mode]));
    Expect(Outcome, (Node^.Information.OwnerId = 501) and (Node^.Information.GroupId = 20),
      Format('mode600.txt is owned by %d:%d', [Node^.Information.OwnerId, Node^.Information.GroupId]));
    Expect(Outcome, Node^.Information.ModificationTime > 1600000000, 'mode600.txt has no time');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'mode600.txt is not found');
  ExpectContent(Volume, ComposedCafe, TextBytes('cafe'#10), Outcome);
  ExpectContent(Volume, 'a:b.txt', TextBytes('colon'#10), Outcome);
  Expect(Outcome, Listed(Volume, Volume^.RootNode, 'a:b.txt'), 'a:b.txt is not listed');
  Expect(Outcome, Listed(Volume, Volume^.RootNode, ComposedCafe), 'café.txt is not listed as written');
  ExpectNameFound(Volume, 'missing.txt', False, Outcome);
  ExpectNameFound(Volume, '', False, Outcome);
  ExpectCount(Volume, '', 17, Outcome);
  ExpectCount(Volume, 'docs', 302, Outcome);
  ExpectCount(Volume, 'empty', 0, Outcome);
end;

procedure FeaturesScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  ReadFeatures(Volume, Outcome);
  ExpectNameFound(Volume, 'HELLO.TXT', True, Outcome);
  ExpectNameFound(Volume, 'CAF'#$C3#$89'.TXT', True, Outcome);
  ExpectNameFound(Volume, DecomposedCafe, True, Outcome);
end;

procedure CaseSensitiveScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  ReadFeatures(Volume, Outcome);
  ExpectNameFound(Volume, 'HELLO.TXT', False, Outcome);
  ExpectNameFound(Volume, DecomposedCafe, True, Outcome);
end;

procedure UnhashedScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  ReadFeatures(Volume, Outcome);
  ExpectNameFound(Volume, 'HELLO.TXT', False, Outcome);
  ExpectNameFound(Volume, DecomposedCafe, False, Outcome);
end;

procedure VolumesScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  Expect(Outcome, string(PChar(@Volume^.VolumeLabel[0])) = 'Data', 'the volume mounted is ' +
    PChar(@Volume^.VolumeLabel[0]));
  ExpectContent(Volume, 'data.txt', TextBytes('data'#10), Outcome);
  ExpectNameFound(Volume, 'other.txt', False, Outcome);
  ExpectCount(Volume, '', 1, Outcome);
end;

function FindApfsScenario(const Name: string): TImageScenario;
begin
  if Name = 'apfs-features' then
    Result := @FeaturesScenario
  else if Name = 'apfs-case-sensitive' then
    Result := @CaseSensitiveScenario
  else if Name = 'apfs-unhashed' then
    Result := @UnhashedScenario
  else if Name = 'apfs-volumes' then
    Result := @VolumesScenario
  else
    Result := nil;
end;

end.
