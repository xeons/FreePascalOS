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
  The ext quota scenario (see ExtScenarios), on a volume make-images.py
  gave these limits:

    user 2000   64 KiB and 8 inodes hard, 32 KiB and 4 inodes soft,
                100 seconds of grace; it owns /limited (an inode, a block)
    project 7   32 KiB hard; /project hands it down

  Files are created as user 2000 (the creation hook says so): writing
  stops at the hard limit, a soft limit is let past until its grace time
  is over (the stand-in clock moves on), files past the inode limit are
  refused, cut-short files and files given to root make room again. In
  /project new files get project 7 and its limit, and names move in or
  out only within the project. e2fsck then checks every use was counted.
}
unit ExtQuotaScenarios;

{$mode objfpc}
{$H+}

interface

uses
  FileSystem.Types,
  ImageHarness;

procedure QuotaScenario(Volume: PVolume; var Outcome: TImageOutcome);

implementation

uses
  SysUtils,
  Kernel.Clock,
  FileSystem.Security;

const
  LimitedUser = 2000;
  KiB = 1024;
  GraceSeconds = 100;

var
  CreatingUser: LongWord = 0;

function CreateAs(out OwnerId, GroupId, Mask: LongWord): Boolean;
begin
  OwnerId := CreatingUser;
  GroupId := CreatingUser;
  Mask := $12;
  Result := True;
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

function CreateIn(Volume: PVolume; Directory: PNode; const Name: string; out Node: PNode): TFileSystemStatus;
begin
  Node := nil;
  Result := Volume^.Driver^.CreateNode(Directory, PChar(Name), NodeKindFile, nil, Node);
  if Result <> StatusSuccess then
    Node := nil;
end;

{ Writes Bytes at Offset; the status of the write. }
function WriteBytes(Volume: PVolume; Node: PNode; Offset, Bytes: QWord): TFileSystemStatus;
var
  Buffer: array of Byte;
  Written: QWord;
begin
  SetLength(Buffer, Bytes);
  FillChar(Buffer[0], Bytes, $5A);
  Result := Volume^.Driver^.WriteFile(Node, Offset, @Buffer[0], Bytes, Written);
end;

{ Appends a KiB at a time until a write is refused; how many went in. }
function WriteUntilRefused(Volume: PVolume; Node: PNode; Limit: Integer; out Status: TFileSystemStatus): Integer;
begin
  Result := 0;
  Status := StatusSuccess;
  while Result < Limit do
  begin
    Status := WriteBytes(Volume, Node, Node^.Information.SizeInBytes, KiB);
    if Status <> StatusSuccess then
      Exit;
    Inc(Result);
  end;
end;

procedure SpaceLimits(Volume: PVolume; Limited: PNode; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Status: TFileSystemStatus;
  Written: Integer;
begin
  Driver := Volume^.Driver;
  NoteOutcomeStatus(Outcome, CreateIn(Volume, Limited, 'big', Node));
  if Node = nil then
    Exit;
  { 1 KiB in use already (the folder): 63 more reach the hard limit. }
  Written := WriteUntilRefused(Volume, Node, 200, Status);
  Expect(Outcome, Status = StatusNoSpace, Format('past the hard limit: %s', [FileSystemStatusText(Status)]));
  Expect(Outcome, Written = 63, Format('%d KiB written under a 64 KiB limit, 63 expected', [Written]));
  { Back under the soft limit, then past it again: let through until the
    grace time is over. }
  NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, 16 * KiB));
  Expect(Outcome, WriteBytes(Volume, Node, 16 * KiB, 24 * KiB) = StatusSuccess, 'refused past the soft limit');
  StandInClockAdvance := StandInClockAdvance + GraceSeconds + 1;
  Status := WriteBytes(Volume, Node, 40 * KiB, KiB);
  Expect(Outcome, Status = StatusNoSpace, Format('past the soft limit after its grace: %s',
    [FileSystemStatusText(Status)]));
  { Under it again: the grace time stops, and starts afresh. }
  NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, 8 * KiB));
  Expect(Outcome, WriteBytes(Volume, Node, 8 * KiB, 30 * KiB) = StatusSuccess,
    'refused past the soft limit after going under it');
  Driver^.ReleaseNode(Node);
end;

procedure InodeLimits(Volume: PVolume; Limited: PNode; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Status: TFileSystemStatus;
  Index: Integer;
  Changes: TAttributeChanges;
begin
  Driver := Volume^.Driver;
  { /limited and big are two of the 8; the soft limit (4) has its grace
    time running from the first one past it. }
  for Index := 1 to 6 do
  begin
    Status := CreateIn(Volume, Limited, Format('small-%d', [Index]), Node);
    Expect(Outcome, Status = StatusSuccess, Format('inode %d of 8 refused: %s', [Index + 2,
      FileSystemStatusText(Status)]));
    if Node <> nil then
      Driver^.ReleaseNode(Node);
  end;
  Status := CreateIn(Volume, Limited, 'one-too-many', Node);
  Expect(Outcome, Status = StatusNoSpace, Format('a ninth inode: %s', [FileSystemStatusText(Status)]));
  if Node <> nil then
    Driver^.ReleaseNode(Node);
  { Given to root, a file no longer counts. }
  Node := Lookup(Volume, Limited, 'small-1');
  if Node = nil then
  begin
    Expect(Outcome, False, 'small-1 is missing');
    Exit;
  end;
  FillChar(Changes, SizeOf(Changes), 0);
  Changes.Fields := AttributeChangeOwner or AttributeChangeGroup;
  NoteOutcomeStatus(Outcome, Driver^.SetAttributes(Node, Changes));
  Driver^.ReleaseNode(Node);
  { The soft limit's grace is long over: room under the hard limit is
    still refused until the use is under the soft one. }
  StandInClockAdvance := StandInClockAdvance + GraceSeconds + 1;
  Status := CreateIn(Volume, Limited, 'after-grace', Node);
  Expect(Outcome, Status = StatusNoSpace, Format('an inode past the soft limit after its grace: %s',
    [FileSystemStatusText(Status)]));
  if Node <> nil then
    Driver^.ReleaseNode(Node);
  for Index := 2 to 5 do
  begin
    Node := Lookup(Volume, Limited, Format('small-%d', [Index]));
    if Node <> nil then
    begin
      NoteOutcomeStatus(Outcome, Driver^.RemoveNode(Limited, PChar(Format('small-%d', [Index])), Node));
      Driver^.ReleaseNode(Node);
    end;
  end;
  Status := CreateIn(Volume, Limited, 'room-again', Node);
  Expect(Outcome, Status = StatusSuccess, Format('an inode under the soft limit: %s', [FileSystemStatusText(Status)]));
  if Node <> nil then
    Driver^.ReleaseNode(Node);
end;

procedure ProjectLimits(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Project, Node, Outside: PNode;
  Status: TFileSystemStatus;
  Written: Integer;
begin
  Driver := Volume^.Driver;
  Project := Lookup(Volume, Volume^.RootNode, 'project');
  if Project = nil then
  begin
    Expect(Outcome, False, '/project is missing');
    Exit;
  end;
  NoteOutcomeStatus(Outcome, CreateIn(Volume, Project, 'data', Node));
  if Node <> nil then
  begin
    { The folder's block counts (1 KiB of 32). }
    Written := WriteUntilRefused(Volume, Node, 100, Status);
    Expect(Outcome, Status = StatusNoSpace, Format('past the project limit: %s', [FileSystemStatusText(Status)]));
    Expect(Outcome, Written = 31, Format('%d KiB written in a project of 32 KiB, 31 expected', [Written]));
    NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, 4 * KiB));
    { Out of the project is a move between projects, refused like one
      between volumes; files of no project cannot come in either. }
    Status := Driver^.RenameNode(Project, 'data', Node, Volume^.RootNode, 'data-moved');
    Expect(Outcome, Status = StatusSuccess, Format('moving out of the project: %s', [FileSystemStatusText(Status)]));
    if Status = StatusSuccess then
      NoteOutcomeStatus(Outcome, Driver^.RenameNode(Volume^.RootNode, 'data-moved', Node, Project, 'data'));
    Driver^.ReleaseNode(Node);
  end;
  NoteOutcomeStatus(Outcome, CreateIn(Volume, Volume^.RootNode, 'outside', Outside));
  if Outside <> nil then
  begin
    Status := Driver^.RenameNode(Volume^.RootNode, 'outside', Outside, Project, 'outside');
    Expect(Outcome, Status = StatusCrossesVolumes, Format('a file of no project moved into one: %s',
      [FileSystemStatusText(Status)]));
    Driver^.ReleaseNode(Outside);
  end;
  Driver^.ReleaseNode(Project);
end;

procedure QuotaScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Limited: PNode;
begin
  Limited := Lookup(Volume, Volume^.RootNode, 'limited');
  if Limited = nil then
  begin
    Expect(Outcome, False, '/limited is missing');
    Exit;
  end;
  SetFileSecurityHooks(nil, @CreateAs, nil);
  CreatingUser := LimitedUser;
  SpaceLimits(Volume, Limited, Outcome);
  InodeLimits(Volume, Limited, Outcome);
  CreatingUser := 0;
  ProjectLimits(Volume, Outcome);
  SetFileSecurityHooks(nil, nil, nil);
  StandInClockAdvance := 0;
  Volume^.Driver^.ReleaseNode(Limited);
  NoteOutcomeStatus(Outcome, Volume^.Driver^.Sync(Volume));
end;

end.
