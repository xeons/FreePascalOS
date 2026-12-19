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
  What the scenarios of the Apple file systems (HfsPlusScenarios,
  ApfsScenarios) share: looking paths up, reading files whole, checking
  what they hold, and the contents make-images.py gives the files of
  their images.
}
unit AppleScenarioSupport;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ImageHarness,
  FileSystem.Types;

procedure Note(var Outcome: TImageOutcome; Status: TFileSystemStatus);
{ Counts a failed expectation (What says which) as corruption. }
procedure Expect(var Outcome: TImageOutcome; Condition: Boolean; const What: string);
function Lookup(Volume: PVolume; Directory: PNode; const Name: string; out Found: PNode): TFileSystemStatus;
function NameExists(Volume: PVolume; Directory: PNode; const Name: string): Boolean;
{ Looks a path ('a/b/c') up from the root. }
function OpenPath(Volume: PVolume; const Path: string; out Node: PNode): TFileSystemStatus;
function ReadAll(Volume: PVolume; Node: PNode; out Data: TBytes): TFileSystemStatus;
function SameBytes(const First, Second: TBytes): Boolean;
function TextBytes(const Text: string): TBytes;
procedure ExpectContent(Volume: PVolume; const Path: string; const Expected: TBytes; var Outcome: TImageOutcome);
procedure ExpectLink(Volume: PVolume; const Path, Target: string; var Outcome: TImageOutcome);
{ The text make-images.py puts in the compressed files. }
function CompressibleText(Length: Integer): TBytes;
{ The text whose LZFSE stream the reference encoder made. }
function LzfseSampleText: TBytes;
{ Bytes (Index * 7) mod 251, as make-images.py writes frag.bin. }
function SpreadPattern(Length: Integer): TBytes;
function CountEntries(Volume: PVolume; Directory: PNode; var Outcome: TImageOutcome): Integer;
function Listed(Volume: PVolume; Directory: PNode; const Name: string): Boolean;

implementation

uses
  Math;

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

end.
