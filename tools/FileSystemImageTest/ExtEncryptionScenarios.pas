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
  The ext encryption scenario (see ExtScenarios), on the volume
  make-images.py encrypted on the host: /secret holds notes.txt (5000
  bytes, byte i is i * 7 + 3), a, a name of 150 bytes, inner/deep.txt
  (2000 bytes, i * 13 + 1) and the links link (to notes.txt) and far;
  /vault is empty, /open holds a file, /plain.txt is not encrypted.

  With the key (the test program adds it first, AddTestEncryptionKey):
  the names and contents decrypt to what the host encrypted; new files,
  folders and links get the folder's policy and read back (partial
  blocks, a hole, a cut); encrypted files move out and back but nothing
  unencrypted moves in; an empty folder takes a policy, a full one
  does not. Without it: the names are no-key names that find their
  files, contents cannot be read nor files created, and a file goes by
  its (long) no-key name. With the key back everything reads again;
  e2fsck then checks what was written.
}
unit ExtEncryptionScenarios;

{$mode objfpc}
{$H+}

interface

uses
  FileSystem.Types,
  ImageHarness;

{ Adds the master key the encrypted test volumes use. }
procedure AddTestEncryptionKey;
procedure EncryptionScenario(Volume: PVolume; var Outcome: TImageOutcome);

implementation

uses
  SysUtils,
  Classes,
  FileSystem.EncryptionKeys;

function LongName: string;
begin
  Result := 'long-' + StringOfChar('n', 145);
end;

function FarTarget: string;
begin
  Result := 'inner/' + StringOfChar('f', 94);
end;

var
  TestIdentifier: TEncryptionKeyIdentifier;

procedure AddTestEncryptionKey;
var
  Key: array[0..63] of Byte;
  Index: Integer;
begin
  for Index := 0 to 63 do
    Key[Index] := Index;
  AddEncryptionKey(@Key[0], 64, TestIdentifier);
end;

procedure Expect(var Outcome: TImageOutcome; Condition: Boolean; const What: string);
begin
  if Condition then
    Exit;
  WriteLn('  scenario: ', What);
  NoteOutcomeStatus(Outcome, StatusCorrupted);
end;

function Lookup(Volume: PVolume; Directory: PNode; const Name: string): PNode;
begin
  if Volume^.Driver^.Lookup(Directory, PChar(Name), Result) <> StatusSuccess then
    Result := nil;
end;

procedure Release(Volume: PVolume; var Node: PNode);
begin
  if Node <> nil then
    Volume^.Driver^.ReleaseNode(Node);
  Node := nil;
end;

function ListNames(Volume: PVolume; Directory: PNode; out Status: TFileSystemStatus): TStringList;
var
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
begin
  Result := TStringList.Create;
  Cursor := Default(TDirectoryCursor);
  repeat
    Status := Volume^.Driver^.ReadDirectory(Directory, Cursor, Entry);
    if Status = StatusSuccess then
      Result.Add(PChar(@Entry.Name[0]));
  until Status <> StatusSuccess;
  if Status = StatusEndOfDirectory then
    Status := StatusSuccess;
end;

function ReadAll(Volume: PVolume; Node: PNode; out Status: TFileSystemStatus): TBytes;
var
  Done: QWord;
begin
  Result := nil;
  SetLength(Result, Node^.Information.SizeInBytes);
  Done := 0;
  Status := StatusSuccess;
  if Length(Result) > 0 then
    Status := Volume^.Driver^.ReadFile(Node, 0, @Result[0], Length(Result), Done);
  if (Status = StatusSuccess) and (Done <> QWord(Length(Result))) then
    Status := StatusIoError;
end;

function Pattern(Size: Integer; Factor, Addend: Integer): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Size);
  for Index := 0 to Size - 1 do
    Result[Index] := Byte(Index * Factor + Addend);
end;

function SameBytes(const First, Second: TBytes): Boolean;
begin
  Result := (Length(First) = Length(Second)) and
    ((Length(First) = 0) or CompareMem(@First[0], @Second[0], Length(First)));
end;

procedure ExpectContents(Volume: PVolume; Node: PNode; const Expected: TBytes; const What: string;
  var Outcome: TImageOutcome);
var
  Status: TFileSystemStatus;
  Actual: TBytes;
begin
  if Node = nil then
  begin
    Expect(Outcome, False, What + ' is missing');
    Exit;
  end;
  Actual := ReadAll(Volume, Node, Status);
  Expect(Outcome, Status = StatusSuccess, What + ': ' + FileSystemStatusText(Status));
  Expect(Outcome, SameBytes(Actual, Expected), What + ' does not read back as written');
end;

function LinkTarget(Volume: PVolume; Node: PNode; out Status: TFileSystemStatus): string;
var
  Target: array[0..1023] of Char;
begin
  Result := '';
  if Node = nil then
  begin
    Status := StatusNotFound;
    Exit;
  end;
  Status := Volume^.Driver^.ReadSymbolicLink(Node, @Target[0], SizeOf(Target));
  if Status = StatusSuccess then
    Result := PChar(@Target[0]);
end;

function TextBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

procedure ReadWithKey(Volume: PVolume; Secret: PNode; var Outcome: TImageOutcome);
var
  Names, Wanted: TStringList;
  Status: TFileSystemStatus;
  Node, Inner, Deep: PNode;
  Name: string;
begin
  Names := ListNames(Volume, Secret, Status);
  Expect(Outcome, Status = StatusSuccess, 'listing /secret: ' + FileSystemStatusText(Status));
  Wanted := TStringList.Create;
  Wanted.CommaText := 'notes.txt,a,inner,link,far';
  Wanted.Add(LongName);
  for Name in Wanted do
    Expect(Outcome, Names.IndexOf(Name) >= 0, Format('/secret lists no %s (it lists %s)', [Name, Names.CommaText]));
  Wanted.Free;
  Expect(Outcome, Names.Count = 6, Format('/secret lists %d names, 6 expected', [Names.Count]));
  Names.Free;

  Node := Lookup(Volume, Secret, 'notes.txt');
  ExpectContents(Volume, Node, Pattern(5000, 7, 3), '/secret/notes.txt', Outcome);
  Release(Volume, Node);
  Node := Lookup(Volume, Secret, LongName);
  ExpectContents(Volume, Node, TextBytes('long'), '/secret/' + LongName, Outcome);
  Release(Volume, Node);
  Inner := Lookup(Volume, Secret, 'inner');
  Deep := nil;
  if Inner <> nil then
    Deep := Lookup(Volume, Inner, 'deep.txt');
  ExpectContents(Volume, Deep, Pattern(2000, 13, 1), '/secret/inner/deep.txt', Outcome);
  Release(Volume, Deep);
  Release(Volume, Inner);
  Node := Lookup(Volume, Secret, 'link');
  Expect(Outcome, LinkTarget(Volume, Node, Status) = 'notes.txt', 'link: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
  Node := Lookup(Volume, Secret, 'far');
  Expect(Outcome, LinkTarget(Volume, Node, Status) = FarTarget, 'far: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
end;

function SamePolicyAs(const Policy: TEncryptionPolicy; const Identifier: TEncryptionKeyIdentifier): Boolean;
begin
  Result := (Policy.Version = 2) and (Policy.ContentsMode = 1) and (Policy.NamesMode = 4) and
    CompareMem(@Policy.KeyIdentifier[0], @Identifier[0], SizeOf(Identifier));
end;

procedure WriteWithKey(Volume: PVolume; Secret: PNode; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node, Made, Inside: PNode;
  Expected: TBytes;
  Written: QWord;
  Status: TFileSystemStatus;
  Policy: TEncryptionPolicy;
  LongTarget: string;
begin
  Driver := Volume^.Driver;
  Status := Driver^.CreateNode(Secret, 'new.txt', NodeKindFile, nil, Node);
  Expect(Outcome, Status = StatusSuccess, 'creating /secret/new.txt: ' + FileSystemStatusText(Status));
  if Status <> StatusSuccess then
    Exit;
  { Partial blocks, a cut in the middle of a block, then a write past a
    hole. }
  Expected := Pattern(3000, 5, 11);
  NoteOutcomeStatus(Outcome, Driver^.WriteFile(Node, 0, @Expected[0], 3000, Written));
  FillChar(Expected[1000], 600, $EE);
  NoteOutcomeStatus(Outcome, Driver^.WriteFile(Node, 1000, @Expected[1000], 600, Written));
  NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, 2500));
  SetLength(Expected, 6004);
  FillChar(Expected[2500], 3500, 0);
  Move(PChar('abcd')^, Expected[6000], 4);
  NoteOutcomeStatus(Outcome, Driver^.WriteFile(Node, 6000, @Expected[6000], 4, Written));
  ExpectContents(Volume, Node, Expected, '/secret/new.txt', Outcome);
  Status := Driver^.GetEncryptionPolicy(Node, Policy);
  Expect(Outcome, (Status = StatusSuccess) and SamePolicyAs(Policy, TestIdentifier),
    'new.txt has not the folder''s policy: ' + FileSystemStatusText(Status));
  Release(Volume, Node);

  Status := Driver^.CreateNode(Secret, 'made', NodeKindDirectory, nil, Made);
  Expect(Outcome, Status = StatusSuccess, 'creating /secret/made: ' + FileSystemStatusText(Status));
  if Made <> nil then
  begin
    Status := Driver^.CreateNode(Made, 'x', NodeKindFile, nil, Inside);
    Expect(Outcome, Status = StatusSuccess, 'creating /secret/made/x: ' + FileSystemStatusText(Status));
    if Inside <> nil then
    begin
      NoteOutcomeStatus(Outcome, Driver^.WriteFile(Inside, 0, PChar('x'), 1, Written));
      Release(Volume, Inside);
    end;
    Inside := Lookup(Volume, Made, 'x');
    ExpectContents(Volume, Inside, TextBytes('x'), '/secret/made/x', Outcome);
    Release(Volume, Inside);
    Release(Volume, Made);
  end;

  Status := Driver^.CreateNode(Secret, 'newlink', NodeKindSymbolicLink, 'new.txt', Node);
  Expect(Outcome, Status = StatusSuccess, 'creating /secret/newlink: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
  LongTarget := StringOfChar('t', 120);
  Status := Driver^.CreateNode(Secret, 'newfar', NodeKindSymbolicLink, PChar(LongTarget), Node);
  Expect(Outcome, Status = StatusSuccess, 'creating /secret/newfar: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
  Node := Lookup(Volume, Secret, 'newlink');
  Expect(Outcome, LinkTarget(Volume, Node, Status) = 'new.txt', 'newlink: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
  Node := Lookup(Volume, Secret, 'newfar');
  Expect(Outcome, LinkTarget(Volume, Node, Status) = LongTarget, 'newfar: ' + FileSystemStatusText(Status));
  Release(Volume, Node);
end;

procedure MovesAndPolicies(Volume: PVolume; Secret: PNode; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Root: PNode;
  Node, Plain, Vault, Open, Empty: PNode;
  Status: TFileSystemStatus;
  Policy, Other: TEncryptionPolicy;
  Written: QWord;
begin
  Driver := Volume^.Driver;
  Root := Volume^.RootNode;
  { Out to a plain folder and back. }
  Node := Lookup(Volume, Secret, 'a');
  if Node <> nil then
  begin
    Status := Driver^.RenameNode(Secret, 'a', Node, Root, 'a-moved');
    Expect(Outcome, Status = StatusSuccess, 'moving a out: ' + FileSystemStatusText(Status));
    Status := Driver^.RenameNode(Root, 'a-moved', Node, Secret, 'a');
    Expect(Outcome, Status = StatusSuccess, 'moving a back: ' + FileSystemStatusText(Status));
    Release(Volume, Node);
  end;
  Node := Lookup(Volume, Secret, 'a');
  ExpectContents(Volume, Node, TextBytes('tiny'), '/secret/a after its moves', Outcome);
  Release(Volume, Node);
  { Nothing unencrypted comes in. }
  Plain := Lookup(Volume, Root, 'plain.txt');
  if Plain <> nil then
  begin
    Status := Driver^.RenameNode(Root, 'plain.txt', Plain, Secret, 'plain.txt');
    Expect(Outcome, Status = StatusCrossesVolumes, 'a plain file moved in: ' + FileSystemStatusText(Status));
    Status := Driver^.CreateHardLink(Secret, 'plain-link', Plain);
    Expect(Outcome, Status = StatusCrossesVolumes, 'a plain file linked in: ' + FileSystemStatusText(Status));
    Status := Driver^.GetEncryptionPolicy(Plain, Policy);
    Expect(Outcome, Status = StatusNotFound, 'plain.txt has a policy: ' + FileSystemStatusText(Status));
    Release(Volume, Plain);
  end
  else
    Expect(Outcome, False, '/plain.txt is missing');

  { Policies on folders. }
  Status := Driver^.GetEncryptionPolicy(Secret, Policy);
  Expect(Outcome, (Status = StatusSuccess) and SamePolicyAs(Policy, TestIdentifier),
    '/secret''s policy: ' + FileSystemStatusText(Status));
  Vault := Lookup(Volume, Root, 'vault');
  if Vault <> nil then
  begin
    Status := Driver^.SetEncryptionPolicy(Vault, Policy);
    Expect(Outcome, Status = StatusSuccess, 'a policy for /vault: ' + FileSystemStatusText(Status));
    Status := Driver^.SetEncryptionPolicy(Vault, Policy);
    Expect(Outcome, Status = StatusSuccess, 'the same policy again: ' + FileSystemStatusText(Status));
    Other := Policy;
    Other.KeyIdentifier[0] := Other.KeyIdentifier[0] xor 1;
    Status := Driver^.SetEncryptionPolicy(Vault, Other);
    Expect(Outcome, Status = StatusAlreadyExists, 'another policy for /vault: ' + FileSystemStatusText(Status));
    Status := Driver^.CreateNode(Vault, 'kept.txt', NodeKindFile, nil, Node);
    Expect(Outcome, Status = StatusSuccess, 'creating /vault/kept.txt: ' + FileSystemStatusText(Status));
    if Node <> nil then
    begin
      NoteOutcomeStatus(Outcome, Driver^.WriteFile(Node, 0, PChar('kept'), 4, Written));
      Release(Volume, Node);
    end;
    Node := Lookup(Volume, Vault, 'kept.txt');
    ExpectContents(Volume, Node, TextBytes('kept'), '/vault/kept.txt', Outcome);
    Release(Volume, Node);
    Release(Volume, Vault);
  end;
  Open := Lookup(Volume, Root, 'open');
  if Open <> nil then
  begin
    Status := Driver^.SetEncryptionPolicy(Open, Policy);
    Expect(Outcome, Status = StatusDirectoryNotEmpty, 'a policy for a full folder: ' + FileSystemStatusText(Status));
    Release(Volume, Open);
  end;
  Status := Driver^.CreateNode(Root, 'empty', NodeKindDirectory, nil, Empty);
  if Empty <> nil then
  begin
    Status := Driver^.SetEncryptionPolicy(Empty, Other);
    Expect(Outcome, Status = StatusAccessDenied, 'a policy whose key is missing: ' + FileSystemStatusText(Status));
    Release(Volume, Empty);
  end;
end;

procedure WithoutKey(Volume: PVolume; Secret: PNode; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Names: TStringList;
  Status: TFileSystemStatus;
  Index: Integer;
  Node, Kept: PNode;
  Buffer: array[0..15] of Byte;
  Done: QWord;
  Longest: string;
  Count: Integer;
begin
  Driver := Volume^.Driver;
  Kept := Lookup(Volume, Secret, 'notes.txt');
  Expect(Outcome, RemoveEncryptionKey(TestIdentifier) = StatusSuccess, 'removing the key');
  { A file looked up with the key cannot be read once it is gone. }
  if Kept <> nil then
  begin
    Status := Driver^.ReadFile(Kept, 0, @Buffer[0], 16, Done);
    Expect(Outcome, Status = StatusAccessDenied, 'read after the key went: ' + FileSystemStatusText(Status));
    Release(Volume, Kept);
  end;

  Names := ListNames(Volume, Secret, Status);
  Expect(Outcome, Status = StatusSuccess, 'listing /secret without the key: ' + FileSystemStatusText(Status));
  Count := Names.Count;
  Expect(Outcome, Count = 10, Format('/secret lists %d names without the key, 10 expected', [Count]));
  Expect(Outcome, (Names.IndexOf('notes.txt') < 0) and (Names.IndexOf('a') < 0), 'plain names without the key');
  Longest := '';
  for Index := 0 to Names.Count - 1 do
  begin
    Node := Lookup(Volume, Secret, Names[Index]);
    Expect(Outcome, Node <> nil, 'no-key name not found: ' + Names[Index]);
    if Node = nil then
      Continue;
    if Node^.Information.Kind = NodeKindFile then
    begin
      Status := Driver^.ReadFile(Node, 0, @Buffer[0], 16, Done);
      Expect(Outcome, Status = StatusAccessDenied, 'read without the key: ' + FileSystemStatusText(Status));
    end
    else if Node^.Information.Kind = NodeKindSymbolicLink then
    begin
      LinkTarget(Volume, Node, Status);
      Expect(Outcome, Status = StatusSuccess, 'link without the key: ' + FileSystemStatusText(Status));
    end;
    if Length(Names[Index]) > Length(Longest) then
      Longest := Names[Index];
    Release(Volume, Node);
  end;
  Names.Free;
  Status := Driver^.CreateNode(Secret, 'refused', NodeKindFile, nil, Node);
  Expect(Outcome, Status = StatusAccessDenied, 'created without the key: ' + FileSystemStatusText(Status));
  if Node <> nil then
    Release(Volume, Node);

  { The long name's no-key form holds only a digest of its end. }
  Expect(Outcome, Length(Longest) > 200, 'no long no-key name: ' + Longest);
  Node := Lookup(Volume, Secret, Longest);
  if Node <> nil then
  begin
    Status := Driver^.RemoveNode(Secret, PChar(Longest), Node);
    Expect(Outcome, Status = StatusSuccess, 'removing by a long no-key name: ' + FileSystemStatusText(Status));
    Release(Volume, Node);
  end;
  Names := ListNames(Volume, Secret, Status);
  Expect(Outcome, Names.Count = Count - 1, 'the long name is still listed');
  Names.Free;
end;

procedure EncryptionScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Secret: PNode;
  Names: TStringList;
  Status: TFileSystemStatus;
  Node: PNode;
begin
  Secret := Lookup(Volume, Volume^.RootNode, 'secret');
  if Secret = nil then
  begin
    Expect(Outcome, False, '/secret is missing');
    Exit;
  end;
  ReadWithKey(Volume, Secret, Outcome);
  WriteWithKey(Volume, Secret, Outcome);
  MovesAndPolicies(Volume, Secret, Outcome);
  WithoutKey(Volume, Secret, Outcome);

  AddTestEncryptionKey;
  Names := ListNames(Volume, Secret, Status);
  Expect(Outcome, (Names.IndexOf('notes.txt') >= 0) and (Names.IndexOf('new.txt') >= 0) and
    (Names.IndexOf(LongName) < 0), 'names with the key back: ' + Names.CommaText);
  Names.Free;
  Node := Lookup(Volume, Secret, 'notes.txt');
  ExpectContents(Volume, Node, Pattern(5000, 7, 3), '/secret/notes.txt with the key back', Outcome);
  Release(Volume, Node);
  Release(Volume, Secret);
  NoteOutcomeStatus(Outcome, Volume^.Driver^.Sync(Volume));
end;

end.
