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
  Work for FileSystemImageTest that drives the NTFS driver, named in the
  manifest as "scenario-NAME":

    ntfs-index     fills a new folder and the root with hundreds of long
                   names (index blocks split, the root moves into a
                   block, a second level), renames some (within the
                   folder and to the root), removes every third, then
                   all of the folder and the folder (blocks freed, the
                   root a leaf again), checking every name each time
    ntfs-data      a file growing out of its record (resident to
                   clusters), written past its end and past its
                   initialized size (the gap reads zeros), cut short and
                   lengthened; times and the read-only attribute set
    ntfs-features  reads what make-images.py put on the image: an LZNT1
                   compressed file, a sparse one, links (symbolic,
                   relative and absolute, a junction, a WSL one), an
                   "encrypted" file (refused), a folder with a DOS name
                   (listed once), a file with named streams; writing the
                   compressed and the sparse file is refused

  The test then checks the image with "ntfs-tool.py check" and lists it
  with ntfs-3g's ntfsls.
}
unit NtfsScenarios;

{$mode objfpc}
{$H+}
{$modeswitch arrayoperators}

interface

uses
  ImageHarness;

{ The scenario called Name, nil if there is none. }
function FindNtfsScenario(const Name: string): TImageScenario;

implementation

uses
  SysUtils,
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

function CreateNode(Volume: PVolume; Directory: PNode; const Name: string; Kind: TNodeKind;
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

function ReadAll(Volume: PVolume; Node: PNode; out Data: TBytes): TFileSystemStatus;
var
  BytesRead: QWord;
begin
  SetLength(Data, Node^.Information.SizeInBytes);
  BytesRead := 0;
  Result := StatusSuccess;
  if Length(Data) > 0 then
    Result := Volume^.Driver^.ReadFile(Node, 0, @Data[0], Length(Data), BytesRead);
  if (Result = StatusSuccess) and (BytesRead <> QWord(Length(Data))) then
    Result := StatusCorrupted;
end;

{ --- ntfs-index ------------------------------------------------------- }

function ManyName(Index: Integer): string;
begin
  Result := Format('entry-%.5d-with-a-name-long-enough-to-fill-index-blocks', [Index]);
end;

procedure ExerciseFolder(Volume: PVolume; Directory: PNode; Count: Integer; const Tag: string;
  var Outcome: TImageOutcome);
var
  Root: PNode;
  Index: Integer;
  Node: PNode;
  Before: Integer;
begin
  Root := Volume^.RootNode;
  Before := CountEntries(Volume, Directory, Outcome);
  for Index := 0 to Count - 1 do
  begin
    { Every other name in reverse, so entries go in at both ends. }
    if Odd(Index) then
      Node := CreateNode(Volume, Directory, ManyName(Count - Index), NodeKindFile, Outcome)
    else
      Node := CreateNode(Volume, Directory, ManyName(Index), NodeKindFile, Outcome);
    if Node = nil then
      Exit;
    Volume^.Driver^.ReleaseNode(Node);
  end;
  Expect(Outcome, CountEntries(Volume, Directory, Outcome) = Before + Count, Tag + ': listing misses names');
  Index := 0;
  while Index < Count do
  begin
    if not RemoveName(Volume, Directory, ManyName(Index), Outcome) and NameExists(Volume, Directory, ManyName(Index)) then
      Exit;
    Inc(Index, 3);
  end;
  Index := 1;
  while Index < Count do
  begin
    if (Index mod 3 <> 0) and NameExists(Volume, Directory, ManyName(Index)) then
    begin
      if Odd(Index) then
        RenameName(Volume, Directory, ManyName(Index), Root, Tag + '-moved-' + IntToStr(Index), Outcome)
      else
        RenameName(Volume, Directory, ManyName(Index), Directory, 'renamed-' + ManyName(Index), Outcome);
    end;
    Inc(Index, 7);
  end;
  for Index := 0 to Count - 1 do
    Expect(Outcome, NameExists(Volume, Directory, ManyName(Index)) =
      ((Index mod 3 <> 0) and (Index mod 7 <> 1)), Tag + ': ' + ManyName(Index) + ' wrongly there or gone');
  Index := 1;
  while Index < Count do
  begin
    if Index mod 3 <> 0 then
    begin
      if Odd(Index) then
        Expect(Outcome, NameExists(Volume, Root, Tag + '-moved-' + IntToStr(Index)), Tag + ': moved name not found')
      else
        Expect(Outcome, NameExists(Volume, Directory, 'renamed-' + ManyName(Index)),
          Tag + ': renamed name not found');
    end;
    Inc(Index, 7);
  end;
end;

procedure IndexScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Root: PNode;
  Folder: PNode;
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
  Names: array of string;
  Status: TFileSystemStatus;
  Index: Integer;
begin
  Driver := Volume^.Driver;
  Root := Volume^.RootNode;
  Folder := CreateNode(Volume, Root, 'many', NodeKindDirectory, Outcome);
  if Folder = nil then
    Exit;
  ExerciseFolder(Volume, Folder, 700, 'many', Outcome);
  ExerciseFolder(Volume, Root, 200, 'root', Outcome);
  { Empty the folder, then remove it. }
  Names := nil;
  FillChar(Cursor, SizeOf(Cursor), 0);
  repeat
    Status := Driver^.ReadDirectory(Folder, Cursor, Entry);
    if Status = StatusSuccess then
      Names := Names + [string(PChar(@Entry.Name[0]))];
  until Status <> StatusSuccess;
  for Index := 0 to High(Names) do
    RemoveName(Volume, Folder, Names[Index], Outcome);
  Expect(Outcome, CountEntries(Volume, Folder, Outcome) = 0, 'many: not empty after removing everything');
  Driver^.ReleaseNode(Folder);
  RemoveName(Volume, Root, 'many', Outcome);
  Expect(Outcome, not NameExists(Volume, Root, 'many'), 'many: still there');
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- ntfs-data -------------------------------------------------------- }

procedure DataScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Root: PNode;
  Node: PNode;
  Pattern: TBytes;
  Data: TBytes;
  Written: QWord;
  Index: Integer;
  Changes: TAttributeChanges;
  Good: Boolean;
begin
  Driver := Volume^.Driver;
  Root := Volume^.RootNode;
  Node := CreateNode(Volume, Root, 'growing.bin', NodeKindFile, Outcome);
  if Node = nil then
    Exit;
  SetLength(Pattern, 200000);
  for Index := 0 to High(Pattern) do
    Pattern[Index] := Byte(Index mod 251);
  { Small: stays in the record. Then out of it. }
  Note(Outcome, Driver^.WriteFile(Node, 0, @Pattern[0], 100, Written));
  Note(Outcome, Driver^.WriteFile(Node, 100, @Pattern[100], 50000, Written));
  { Past the end: the gap reads zeros. }
  Note(Outcome, Driver^.WriteFile(Node, 150000, @Pattern[150000], 50000, Written));
  Note(Outcome, ReadAll(Volume, Node, Data));
  Good := Length(Data) = 200000;
  for Index := 0 to High(Data) do
    if Good and (((Index < 50100) or (Index >= 150000)) and (Data[Index] <> Pattern[Index]) or
       (Index >= 50100) and (Index < 150000) and (Data[Index] <> 0)) then
      Good := False;
  Expect(Outcome, Good, 'growing.bin reads back wrong');
  Note(Outcome, Driver^.SetFileSize(Node, 1234));
  Note(Outcome, Driver^.SetFileSize(Node, 70000));
  Note(Outcome, ReadAll(Volume, Node, Data));
  Good := Length(Data) = 70000;
  for Index := 0 to High(Data) do
    if Good and ((Index < 1234) and (Data[Index] <> Pattern[Index]) or (Index >= 1234) and (Data[Index] <> 0)) then
      Good := False;
  Expect(Outcome, Good, 'growing.bin reads back wrong after cutting and lengthening');
  FillChar(Changes, SizeOf(Changes), 0);
  Changes.Fields := AttributeChangeMode or AttributeChangeModificationTime or AttributeChangeNanoseconds;
  Changes.Mode := $124;
  Changes.ModificationTime := 1700000000;
  Changes.ModificationNanoseconds := 123456700;
  Note(Outcome, Driver^.SetAttributes(Node, Changes));
  Expect(Outcome, (Node^.Information.ModificationTime = 1700000000) and
    (Node^.Information.ModificationNanoseconds = 123456700) and ((Node^.Information.Mode and $92) = 0),
    'growing.bin: times or read-only attribute not kept');
  Driver^.ReleaseNode(Node);
  { A small file that stays in its record. }
  Node := CreateNode(Volume, Root, 'small.txt', NodeKindFile, Outcome);
  if Node <> nil then
  begin
    Note(Outcome, Driver^.WriteFile(Node, 0, PChar('kept in the record'), 18, Written));
    Driver^.ReleaseNode(Node);
  end;
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- ntfs-features ---------------------------------------------------- }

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

function TextPattern(Length: Integer): TBytes;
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

procedure FeaturesScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Data: TBytes;
  Expected: TBytes;
  Written: QWord;
  Good: Boolean;
  Index: Integer;
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
  Status: TFileSystemStatus;
  Seen: Integer;
begin
  Driver := Volume^.Driver;
  { Compressed: read back; writing refused. }
  if OpenPath(Volume, 'compressed.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, ReadAll(Volume, Node, Data));
    Expected := TextPattern(200000);
    Expect(Outcome, (Length(Data) = Length(Expected)) and CompareMem(@Data[0], @Expected[0], Length(Data)),
      'compressed.txt reads back wrong');
    Expect(Outcome, Driver^.WriteFile(Node, 0, @Data[0], 10, Written) = StatusUnsupported,
      'compressed.txt: writing not refused');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'compressed.txt is not found');
  { Sparse: holes read as zeros. }
  if OpenPath(Volume, 'sparse.bin', Node) = StatusSuccess then
  begin
    Note(Outcome, ReadAll(Volume, Node, Data));
    Good := Length(Data) = 16 * 4096;
    for Index := 0 to High(Data) do
      if Good and (((Index div 4096) mod 4 = 1) and (Data[Index] <> 0) or
         ((Index div 4096) mod 4 <> 1) and (Data[Index] <> Byte(1 + Index mod 7))) then
        Good := False;
    Expect(Outcome, Good, 'sparse.bin reads back wrong');
    Expect(Outcome, Node^.Information.AllocatedBytes < 16 * 4096, 'sparse.bin: holes take space');
    Expect(Outcome, Driver^.SetFileSize(Node, 10) = StatusUnsupported, 'sparse.bin: writing not refused');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'sparse.bin is not found');
  ExpectLink(Volume, 'link-relative', 'hello.txt', Outcome);
  ExpectLink(Volume, 'link-absolute', '/docs/nested/deep.txt', Outcome);
  ExpectLink(Volume, 'junction', '/docs', Outcome);
  ExpectLink(Volume, 'link-wsl', '../hello.txt', Outcome);
  if OpenPath(Volume, 'secret.txt', Node) = StatusSuccess then
  begin
    SetLength(Data, 16);
    Expect(Outcome, Driver^.ReadFile(Node, 0, @Data[0], 16, Written) = StatusAccessDenied,
      'secret.txt (encrypted) is not refused');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'secret.txt is not found');
  { The folder with a DOS name is listed once, by its long name. }
  Seen := 0;
  FillChar(Cursor, SizeOf(Cursor), 0);
  repeat
    Status := Driver^.ReadDirectory(Volume^.RootNode, Cursor, Entry);
    if Status = StatusSuccess then
    begin
      if string(PChar(@Entry.Name[0])) = 'Long folder name' then
        Inc(Seen);
      Expect(Outcome, string(PChar(@Entry.Name[0])) <> 'LONGFO~1', 'the DOS name is listed');
    end;
  until Status <> StatusSuccess;
  Expect(Outcome, Seen = 1, 'Long folder name is listed ' + IntToStr(Seen) + ' times');
  Expect(Outcome, NameExists(Volume, Volume^.RootNode, 'long FOLDER name'), 'a name in another case is not found');
  if OpenPath(Volume, 'streams.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, ReadAll(Volume, Node, Data));
    Expect(Outcome, (Length(Data) = 12) and CompareMem(@Data[0], PChar('main stream'#10), 12),
      'streams.txt reads back wrong');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'streams.txt is not found');
  Note(Outcome, Driver^.Sync(Volume));
end;

function FindNtfsScenario(const Name: string): TImageScenario;
begin
  if Name = 'ntfs-index' then
    Result := @IndexScenario
  else if Name = 'ntfs-data' then
    Result := @DataScenario
  else if Name = 'ntfs-features' then
    Result := @FeaturesScenario
  else
    Result := nil;
end;

end.
