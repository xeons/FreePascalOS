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
  Work for FileSystemImageTest that drives the HFS+ driver, named in the
  manifest as "scenario-NAME" (the images are made by make-images.py
  with scripts/hfsplus-tool.py):

    hfsplus-features   reads what the image holds: files compressed the
                       Mac's ways (zlib, LZVN, LZFSE, stored; in the
                       attribute or the resource fork), a file in many
                       extents (some in the extents overflow file), hard
                       links (one node, three links), symbolic links,
                       names looked up in another case and composed
                       (café), a name with a ':' (stored as '/'), owners
                       and modes; the private folder is not listed;
                       writing a compressed file is refused
    hfsplus-case-sensitive  the same names on a case-sensitive HFSX
                       volume: another case is another name
    hfsplus-tree       hundreds of names added, renamed and removed (the
                       catalog splits and shrinks), two files grown in
                       turns (many extents, overflow records), cut short
                       and removed
    hfsplus-links      hard links made (a file becomes an inode), removed
                       one by one, a file removed while open and let go,
                       symbolic links, attributes
    hfsplus-replayed   the journal held the last change (a file made); it
                       is there

  The test then checks the image with "hfsplus-tool.py check" and, where
  it is installed, fsck_hfs.
}
unit HfsPlusScenarios;

{$mode objfpc}
{$H+}
{$modeswitch arrayoperators}

interface

uses
  SysUtils,
  ImageHarness;

{ The scenario called Name, nil if there is none. }
function FindHfsPlusScenario(const Name: string): TImageScenario;

{ The text make-images.py puts in the compressed files. }
function CompressibleText(Length: Integer): TBytes;

implementation

uses
  Math,
  FileSystem.Types;

procedure Note(var Outcome: TImageOutcome; Status: TFileSystemStatus);
begin
  NoteOutcomeStatus(Outcome, Status);
end;

procedure Expect(var Outcome: TImageOutcome; Condition: Boolean; const What: string);
begin
  if Condition then
    Exit;
  WriteLn('  scenario: ', What);
  NoteOutcomeStatus(Outcome, StatusCorrupted);
end;

function Lookup(Volume: PVolume; Directory: PNode; const Name: string; out Found: PNode): TFileSystemStatus;
begin
  Result := Volume^.Driver^.Lookup(Directory, PChar(Name), Found);
end;

function NameExists(Volume: PVolume; Directory: PNode; const Name: string): Boolean;
var
  Found: PNode;
begin
  Result := Lookup(Volume, Directory, Name, Found) = StatusSuccess;
  if Result then
    Volume^.Driver^.ReleaseNode(Found);
end;

function OpenPath(Volume: PVolume; const Path: string; out Node: PNode): TFileSystemStatus;
var
  Parts: TStringArray;
  Directory: PNode;
  Index: Integer;
begin
  Parts := Path.Split('/');
  Directory := Volume^.RootNode;
  Node := nil;
  Result := StatusSuccess;
  for Index := 0 to High(Parts) do
  begin
    Result := Lookup(Volume, Directory, Parts[Index], Node);
    if Directory <> Volume^.RootNode then
      Volume^.Driver^.ReleaseNode(Directory);
    if Result <> StatusSuccess then
      Exit;
    Directory := Node;
  end;
end;

function ReadAll(Volume: PVolume; Node: PNode; out Data: TBytes): TFileSystemStatus;
var
  BytesRead: QWord;
begin
  Data := nil;
  SetLength(Data, Node^.Information.SizeInBytes);
  BytesRead := 0;
  Result := StatusSuccess;
  if Length(Data) > 0 then
    Result := Volume^.Driver^.ReadFile(Node, 0, @Data[0], Length(Data), BytesRead);
  if (Result = StatusSuccess) and (BytesRead <> QWord(Length(Data))) then
    Result := StatusCorrupted;
end;

function SameBytes(const First, Second: TBytes): Boolean;
begin
  Result := (Length(First) = Length(Second)) and ((Length(First) = 0) or CompareMem(@First[0], @Second[0],
    Length(First)));
end;

function TextBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Length(Text) > 0 then
    Move(Text[1], Result[0], Length(Text));
end;

procedure ExpectContent(Volume: PVolume; const Path: string; const Expected: TBytes; var Outcome: TImageOutcome);
var
  Node: PNode;
  Data: TBytes;
  Status: TFileSystemStatus;
begin
  if OpenPath(Volume, Path, Node) <> StatusSuccess then
  begin
    Expect(Outcome, False, Path + ' is not found');
    Exit;
  end;
  Status := ReadAll(Volume, Node, Data);
  Note(Outcome, Status);
  Expect(Outcome, (Status = StatusSuccess) and SameBytes(Data, Expected),
    Format('%s reads back wrong (%d bytes, %d expected)', [Path, Length(Data), Length(Expected)]));
  Volume^.Driver^.ReleaseNode(Node);
end;

procedure ExpectLink(Volume: PVolume; const Path, Target: string; var Outcome: TImageOutcome);
var
  Node: PNode;
  Buffer: array[0..1023] of Char;
begin
  if OpenPath(Volume, Path, Node) <> StatusSuccess then
  begin
    Expect(Outcome, False, Path + ' is not found');
    Exit;
  end;
  Expect(Outcome, Node^.Information.Kind = NodeKindSymbolicLink, Path + ' is not a link');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Note(Outcome, Volume^.Driver^.ReadSymbolicLink(Node, @Buffer[0], SizeOf(Buffer)));
  Expect(Outcome, string(PChar(@Buffer[0])) = Target, Path + ' points to ' + PChar(@Buffer[0]) + ', not ' + Target);
  Volume^.Driver^.ReleaseNode(Node);
end;

function CompressibleText(Length: Integer): TBytes;
var
  Index: Integer;
  Line: string;
begin
  Result := nil;
  SetLength(Result, Length);
  Index := 0;
  while Index < Length do
  begin
    Line := Format('line %d of a file that compresses well', [Index div 40]) + #10;
    Move(Line[1], Result[Index], Min(System.Length(Line), Length - Index));
    Inc(Index, System.Length(Line));
  end;
end;

{ The text whose LZFSE stream the reference encoder made
  (scripts/apple_compression.py). }
function LzfseSampleText: TBytes;
var
  Text: string;
  Index: Integer;
begin
  Text := '';
  for Index := 0 to 1499 do
    Text := Text + Format('Line %d of the LZFSE sample: %s', [Index,
      StringOfChar('abcdefghij'[Index mod 10 + 1], Index mod 7 + 1)]) + #10;
  Result := TextBytes(Text);
end;

{ Bytes (Index * 7) mod 251, as make-images.py writes frag.bin. }
function SpreadPattern(Length: Integer): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length);
  for Index := 0 to Length - 1 do
    Result[Index] := Byte((Index * 7) mod 251);
end;

function CountEntries(Volume: PVolume; Directory: PNode; var Outcome: TImageOutcome): Integer;
var
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
  Status: TFileSystemStatus;
begin
  Result := 0;
  FillChar(Cursor, SizeOf(Cursor), 0);
  repeat
    Status := Volume^.Driver^.ReadDirectory(Directory, Cursor, Entry);
    if Status = StatusSuccess then
      Inc(Result);
  until Status <> StatusSuccess;
  if Status <> StatusEndOfDirectory then
    Note(Outcome, Status);
end;

function Listed(Volume: PVolume; Directory: PNode; const Name: string): Boolean;
var
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
begin
  Result := False;
  FillChar(Cursor, SizeOf(Cursor), 0);
  while Volume^.Driver^.ReadDirectory(Directory, Cursor, Entry) = StatusSuccess do
    if string(PChar(@Entry.Name[0])) = Name then
      Exit(True);
end;

{ --- hfsplus-features ------------------------------------------------- }

procedure ReadFeatures(Volume: PVolume; CaseSensitive: Boolean; var Outcome: TImageOutcome);
const
  Compressed: array[0..6] of string = ('zlib-inline.txt', 'zlib-rsrc.txt', 'lzvn-inline.txt', 'lzvn-rsrc.txt',
    'lzfse-rsrc.txt', 'raw-inline.txt', 'raw-rsrc.txt');
var
  Driver: PFileSystemDriver;
  Node, Other: PNode;
  Index: Integer;
  Size: Integer;
  Data: TBytes;
  Written: QWord;
begin
  Driver := Volume^.Driver;
  ExpectContent(Volume, 'hello.txt', TextBytes('hello'#10), Outcome);
  ExpectContent(Volume, 'docs/deep/deeper/note.txt', TextBytes('deep'#10), Outcome);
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
  ExpectLink(Volume, 'link-to-hello', 'hello.txt', Outcome);
  ExpectLink(Volume, 'dangling', '/nowhere/x', Outcome);
  { Hard links: one node, three names. }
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
  { Owners and modes of the BSD information. }
  if OpenPath(Volume, 'mode600.txt', Node) = StatusSuccess then
  begin
    Expect(Outcome, Node^.Information.Mode and $FFF = $180, Format('mode600.txt has mode %o', [Node^.Information.Mode]));
    Expect(Outcome, (Node^.Information.OwnerId = 501) and (Node^.Information.GroupId = 20),
      Format('mode600.txt is owned by %d:%d', [Node^.Information.OwnerId, Node^.Information.GroupId]));
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'mode600.txt is not found');
  { Names: composed, ':' and another case. }
  ExpectContent(Volume, 'caf'#$C3#$A9'.txt', TextBytes('cafe'#10), Outcome);
  ExpectContent(Volume, 'a:b.txt', TextBytes('colon'#10), Outcome);
  Expect(Outcome, Listed(Volume, Volume^.RootNode, 'a:b.txt'), 'a:b.txt is not listed');
  Expect(Outcome, NameExists(Volume, Volume^.RootNode, 'HELLO.TXT') = not CaseSensitive,
    'HELLO.TXT found wrongly or not found');
  Expect(Outcome, not Listed(Volume, Volume^.RootNode, ''), 'an empty name is listed');
  Expect(Outcome, CountEntries(Volume, Volume^.RootNode, Outcome) = 13,
    Format('the root lists %d names', [CountEntries(Volume, Volume^.RootNode, Outcome)]));
  if OpenPath(Volume, 'docs', Node) = StatusSuccess then
  begin
    Expect(Outcome, CountEntries(Volume, Node, Outcome) = 302,
      Format('docs lists %d names', [CountEntries(Volume, Node, Outcome)]));
    Driver^.ReleaseNode(Node);
  end;
  { Writing a compressed file is refused. }
  if OpenPath(Volume, 'compressed/zlib-rsrc.txt', Node) = StatusSuccess then
  begin
    Data := TextBytes('x');
    Expect(Outcome, Driver^.WriteFile(Node, 0, @Data[0], 1, Written) = StatusUnsupported,
      'writing a compressed file is not refused');
    Driver^.ReleaseNode(Node);
  end;
end;

procedure FeaturesScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  ReadFeatures(Volume, False, Outcome);
  Note(Outcome, Volume^.Driver^.Sync(Volume));
end;

procedure CaseSensitiveScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Node: PNode;
begin
  ReadFeatures(Volume, True, Outcome);
  { Another case is another name. }
  Note(Outcome, Volume^.Driver^.CreateNode(Volume^.RootNode, 'HELLO.TXT', NodeKindFile, nil, Node));
  if Node <> nil then
    Volume^.Driver^.ReleaseNode(Node);
  Expect(Outcome, NameExists(Volume, Volume^.RootNode, 'hello.txt') and
    NameExists(Volume, Volume^.RootNode, 'HELLO.TXT'), 'hello.txt and HELLO.TXT are not both there');
  Note(Outcome, Volume^.Driver^.Sync(Volume));
end;

{ --- hfsplus-tree ------------------------------------------------------ }

function ManyName(Index: Integer): string;
begin
  Result := Format('entry-%.5d-with-a-name-long-enough-to-fill-catalog-nodes', [Index]);
end;

function CreateFile(Volume: PVolume; Directory: PNode; const Name: string; Kind: TNodeKind;
  var Outcome: TImageOutcome): PNode;
var
  Status: TFileSystemStatus;
begin
  Status := Volume^.Driver^.CreateNode(Directory, PChar(Name), Kind, nil, Result);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Result := nil;
end;

function RemoveName(Volume: PVolume; Directory: PNode; const Name: string; var Outcome: TImageOutcome): Boolean;
var
  Found: PNode;
  Status: TFileSystemStatus;
begin
  Status := Lookup(Volume, Directory, Name, Found);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Exit(False);
  Status := Volume^.Driver^.RemoveNode(Directory, PChar(Name), Found);
  Note(Outcome, Status);
  Volume^.Driver^.ReleaseNode(Found);
  Result := Status = StatusSuccess;
end;

function RenameName(Volume: PVolume; Source: PNode; const SourceName: string; Target: PNode;
  const TargetName: string; var Outcome: TImageOutcome): Boolean;
var
  Found: PNode;
  Status: TFileSystemStatus;
begin
  Status := Lookup(Volume, Source, SourceName, Found);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Exit(False);
  Status := Volume^.Driver^.RenameNode(Source, PChar(SourceName), Found, Target, PChar(TargetName));
  Note(Outcome, Status);
  Volume^.Driver^.ReleaseNode(Found);
  Result := Status = StatusSuccess;
end;

procedure ExerciseNames(Volume: PVolume; Directory: PNode; Count: Integer; var Outcome: TImageOutcome);
var
  Index: Integer;
  Node: PNode;
  Before: Integer;
begin
  Before := CountEntries(Volume, Directory, Outcome);
  for Index := 0 to Count - 1 do
  begin
    if Odd(Index) then
      Node := CreateFile(Volume, Directory, ManyName(Count - Index), NodeKindFile, Outcome)
    else
      Node := CreateFile(Volume, Directory, ManyName(Index), NodeKindDirectory, Outcome);
    if Node = nil then
      Exit;
    Volume^.Driver^.ReleaseNode(Node);
  end;
  Expect(Outcome, CountEntries(Volume, Directory, Outcome) = Before + Count, 'listing misses names');
  Index := 0;
  while Index < Count do
  begin
    RemoveName(Volume, Directory, ManyName(Index), Outcome);
    Inc(Index, 3);
  end;
  Index := 1;
  while Index < Count do
  begin
    if Index mod 3 <> 0 then
      RenameName(Volume, Directory, ManyName(Index), Volume^.RootNode, 'moved-' + IntToStr(Index), Outcome);
    Inc(Index, 7);
  end;
  for Index := 0 to Count - 1 do
    Expect(Outcome, NameExists(Volume, Directory, ManyName(Index)) = ((Index mod 3 <> 0) and (Index mod 7 <> 1)),
      ManyName(Index) + ' wrongly there or gone');
  Index := 1;
  while Index < Count do
  begin
    if Index mod 3 <> 0 then
    begin
      Expect(Outcome, NameExists(Volume, Volume^.RootNode, 'moved-' + IntToStr(Index)), 'moved name not found');
      RemoveName(Volume, Volume^.RootNode, 'moved-' + IntToStr(Index), Outcome);
    end;
    Inc(Index, 7);
  end;
end;

procedure TreeScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Folder: PNode;
  First, Second: PNode;
  Chunk, Data, Expected: TBytes;
  Written: QWord;
  Index: Integer;
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
  Names: array of string;
begin
  Driver := Volume^.Driver;
  Folder := CreateFile(Volume, Volume^.RootNode, 'many', NodeKindDirectory, Outcome);
  if Folder = nil then
    Exit;
  ExerciseNames(Volume, Folder, 600, Outcome);
  ExerciseNames(Volume, Volume^.RootNode, 150, Outcome);
  { Everything left in the folder goes, then the folder. }
  Names := nil;
  FillChar(Cursor, SizeOf(Cursor), 0);
  while Driver^.ReadDirectory(Folder, Cursor, Entry) = StatusSuccess do
    Names := Names + [string(PChar(@Entry.Name[0]))];
  for Index := 0 to High(Names) do
    RemoveName(Volume, Folder, Names[Index], Outcome);
  Expect(Outcome, CountEntries(Volume, Folder, Outcome) = 0, 'many is not empty');
  Driver^.ReleaseNode(Folder);
  RemoveName(Volume, Volume^.RootNode, 'many', Outcome);
  { Two files grown in turns: many extents each, then cut short. }
  First := CreateFile(Volume, Volume^.RootNode, 'grown-1.bin', NodeKindFile, Outcome);
  Second := CreateFile(Volume, Volume^.RootNode, 'grown-2.bin', NodeKindFile, Outcome);
  if (First = nil) or (Second = nil) then
    Exit;
  Chunk := SpreadPattern(4096);
  Expected := nil;
  for Index := 0 to 39 do
  begin
    Note(Outcome, Driver^.WriteFile(First, QWord(Index) * 4096, @Chunk[0], 4096, Written));
    Note(Outcome, Driver^.WriteFile(Second, QWord(Index) * 4096, @Chunk[0], 4096, Written));
    Expected := Expected + Chunk;
  end;
  Note(Outcome, ReadAll(Volume, First, Data));
  Expect(Outcome, SameBytes(Data, Expected), 'grown-1.bin reads back wrong');
  Note(Outcome, Driver^.SetFileSize(First, 10000));
  Note(Outcome, ReadAll(Volume, First, Data));
  Expect(Outcome, SameBytes(Data, Copy(Expected, 0, 10000)), 'grown-1.bin cut short reads back wrong');
  { Lengthened: the new part reads zeros. }
  Note(Outcome, Driver^.SetFileSize(First, 20000));
  Note(Outcome, ReadAll(Volume, First, Data));
  Expect(Outcome, (Length(Data) = 20000) and (Data[9999] = Expected[9999]) and (Data[10000] = 0) and
    (Data[19999] = 0), 'grown-1.bin lengthened reads back wrong');
  { Written past the end: the gap reads zeros. }
  Note(Outcome, Driver^.WriteFile(First, 100000, @Chunk[0], 100, Written));
  Note(Outcome, ReadAll(Volume, First, Data));
  Expect(Outcome, (Length(Data) = 100100) and (Data[50000] = 0) and (Data[100001] = Chunk[1]),
    'grown-1.bin written past its end reads back wrong');
  Driver^.ReleaseNode(First);
  Driver^.ReleaseNode(Second);
  RemoveName(Volume, Volume^.RootNode, 'grown-1.bin', Outcome);
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- hfsplus-links ------------------------------------------------------ }

procedure LinksScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Root: PNode;
  Node, Other: PNode;
  Data: TBytes;
  Written: QWord;
  Changes: TAttributeChanges;
  Status: TFileSystemStatus;
begin
  Driver := Volume^.Driver;
  Root := Volume^.RootNode;
  Node := CreateFile(Volume, Root, 'original.txt', NodeKindFile, Outcome);
  if Node = nil then
    Exit;
  Data := TextBytes('linked content'#10);
  Note(Outcome, Driver^.WriteFile(Node, 0, @Data[0], Length(Data), Written));
  Note(Outcome, Driver^.CreateHardLink(Root, 'second.txt', Node));
  Note(Outcome, Driver^.CreateHardLink(Root, 'third.txt', Node));
  Expect(Outcome, Node^.Information.LinkCount = 3, Format('original.txt has %d links', [Node^.Information.LinkCount]));
  if OpenPath(Volume, 'third.txt', Other) = StatusSuccess then
  begin
    Expect(Outcome, Other^.Information.NodeNumber = Node^.Information.NodeNumber, 'third.txt is another node');
    Driver^.ReleaseNode(Other);
  end
  else
    Expect(Outcome, False, 'third.txt is not found');
  Driver^.ReleaseNode(Node);
  ExpectContent(Volume, 'second.txt', Data, Outcome);
  RemoveName(Volume, Root, 'original.txt', Outcome);
  ExpectContent(Volume, 'third.txt', Data, Outcome);
  RemoveName(Volume, Root, 'third.txt', Outcome);
  ExpectContent(Volume, 'second.txt', Data, Outcome);
  { An existing link of the image goes too. }
  RemoveName(Volume, Root, 'hard3', Outcome);
  ExpectContent(Volume, 'hard1', TextBytes('shared'#10), Outcome);
  { Removed while open: readable until let go. }
  if OpenPath(Volume, 'second.txt', Node) = StatusSuccess then
  begin
    Status := Driver^.RemoveOpenNode(Root, 'second.txt', Node);
    Note(Outcome, Status);
    Expect(Outcome, not NameExists(Volume, Root, 'second.txt'), 'second.txt is still there');
    Note(Outcome, ReadAll(Volume, Node, Data));
    Expect(Outcome, SameBytes(Data, TextBytes('linked content'#10)), 'second.txt reads back wrong while open');
    if Node^.RemovalPending then
      Note(Outcome, Driver^.FinishRemoval(Node));
    Driver^.ReleaseNode(Node);
  end;
  if OpenPath(Volume, 'hello.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, Driver^.RemoveOpenNode(Root, 'hello.txt', Node));
    Expect(Outcome, Node^.RemovalPending, 'hello.txt not pending removal');
    Note(Outcome, ReadAll(Volume, Node, Data));
    Expect(Outcome, SameBytes(Data, TextBytes('hello'#10)), 'hello.txt reads back wrong while open');
    Note(Outcome, Driver^.FinishRemoval(Node));
    Driver^.ReleaseNode(Node);
  end;
  { Symbolic links and attributes. }
  Status := Driver^.CreateNode(Root, 'new-link', NodeKindSymbolicLink, '/some/where', Node);
  Note(Outcome, Status);
  if Status = StatusSuccess then
    Driver^.ReleaseNode(Node);
  ExpectLink(Volume, 'new-link', '/some/where', Outcome);
  if OpenPath(Volume, 'docs', Node) = StatusSuccess then
  begin
    Changes := Default(TAttributeChanges);
    Changes.Fields := AttributeChangeMode or AttributeChangeOwner or AttributeChangeGroup or
      AttributeChangeModificationTime;
    Changes.Mode := $1C0;
    Changes.OwnerId := 1234;
    Changes.GroupId := 99;
    Changes.ModificationTime := 1700000000;
    Note(Outcome, Driver^.SetAttributes(Node, Changes));
    Driver^.ReleaseNode(Node);
    if OpenPath(Volume, 'docs', Node) = StatusSuccess then
    begin
      Expect(Outcome, (Node^.Information.Mode and $FFF = $1C0) and (Node^.Information.OwnerId = 1234) and
        (Node^.Information.GroupId = 99) and (Node^.Information.ModificationTime = 1700000000),
        'docs attributes not kept');
      Driver^.ReleaseNode(Node);
    end;
  end;
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- hfsplus-replayed ------------------------------------------------------ }

procedure ReplayedScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  ExpectContent(Volume, 'replayed/after-crash.txt', TextBytes('made before the crash'#10), Outcome);
  ExpectContent(Volume, 'hello.txt', TextBytes('hello'#10), Outcome);
  Note(Outcome, Volume^.Driver^.Sync(Volume));
end;

function FindHfsPlusScenario(const Name: string): TImageScenario;
begin
  if Name = 'hfsplus-features' then
    Result := @FeaturesScenario
  else if Name = 'hfsplus-case-sensitive' then
    Result := @CaseSensitiveScenario
  else if Name = 'hfsplus-tree' then
    Result := @TreeScenario
  else if Name = 'hfsplus-links' then
    Result := @LinksScenario
  else if Name = 'hfsplus-replayed' then
    Result := @ReplayedScenario
  else
    Result := nil;
end;

end.
