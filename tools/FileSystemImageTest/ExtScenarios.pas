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
  Work for FileSystemImageTest that drives one ext feature hard, named
  in the manifest as "scenario-NAME":

    htree         adds thousands of names to an indexed directory (leaf
                  and index node splits, a second index level) and to a
                  new one (which becomes indexed), renames and removes
                  some, and checks every name is found or gone
    deep-extents  writes a file in thousands of separate extents (an
                  extent tree three levels deep), reads it back, cuts it
                  short and checks it again
    orphans       removes files while they are open: some are closed,
                  the others are left for the next mount to free (as
                  after a crash), in the orphan file or on the list
    journal       the image's journal holds a transaction debugfs wrote
                  (it rewrote /replayed): the mount must have replayed it.
                  Then files are written, and the last commit is left in
                  the log as if the machine stopped: e2fsck must replay
                  that log (written in the journal's checksum format)
                  to the same files
    fast-commits  the journal held fast commits (make-images.py made
                  them; e2fsck replays them the same way): a hard link
                  added, a file unlinked, a file and a folder created, a
                  file cut short. Then a file is written in the new
                  folder
    casefold      case-insensitive folders (utf8-12.1, strict): names found
                  in other cases and normalization forms, in a small
                  folder and an indexed one; names added (one that is
                  not UTF-8 refused),
                  removed by another case, a new folder inheriting the
                  flag; the plain folder stays case-sensitive
    bigalloc      (ExtAllocationScenarios) files sharing clusters
    quota         (ExtQuotaScenarios) limits of users and projects
    encryption    (ExtEncryptionScenarios) an encrypted folder with and
                  without its key
    inline        reads files and folders kept in their inodes (inline
                  data, in the block array and in the system.data
                  attribute), then changes each so it moves to blocks
    failed-write  a write past a file's end that runs out of space part
                  of the way: it fails, the size stays, and the blocks it
                  took come back (the file owns nothing past its end;
                  found by fsstress)

  Each runs through the driver's entry points only; failures go into
  the outcome (as a status, or StatusCorrupted when the volume answers
  wrongly), and the test then runs e2fsck on the image.
}
unit ExtScenarios;

{$mode objfpc}
{$modeswitch arrayoperators}
{$H+}

interface

uses
  ImageHarness;

{ The scenario called Name, nil if there is none. }
function FindExtScenario(const Name: string): TImageScenario;

implementation

uses
  SysUtils,
  Classes,
  Process,
  Kernel.WallClock,
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.Ext,
  ExtAllocationScenarios,
  ExtQuotaScenarios,
  ExtEncryptionScenarios;

procedure Note(var Outcome: TImageOutcome; Status: TFileSystemStatus);
begin
  NoteOutcomeStatus(Outcome, Status);
end;

{ A wrong answer from the volume counts as corruption. }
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

function CreateFile(Volume: PVolume; Directory: PNode; const Name: string; var Outcome: TImageOutcome): Boolean;
var
  Created: PNode;
  Status: TFileSystemStatus;
begin
  Status := Volume^.Driver^.CreateNode(Directory, PChar(Name), NodeKindFile, nil, Created);
  Note(Outcome, Status);
  Result := Status = StatusSuccess;
  if Result then
    Volume^.Driver^.ReleaseNode(Created);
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

{ --- htree ---------------------------------------------------------------- }

function ManyName(Index: Integer): string;
begin
  Result := Format('entry-%.5d-with-a-name-long-enough-to-fill-blocks', [Index]);
end;

{ Fills Directory with Count names, then removes every third, renames
  every seventh (half within it, half to the root), and checks each. }
procedure ExerciseIndexedDirectory(Volume: PVolume; Directory: PNode; Count: Integer; const Tag: string;
  var Outcome: TImageOutcome);
var
  Root: PNode;
  Index: Integer;
  Name: string;
begin
  Root := Volume^.RootNode;
  for Index := 0 to Count - 1 do
    if not CreateFile(Volume, Directory, ManyName(Index), Outcome) then
      Exit;
  for Index := 0 to Count - 1 do
    Expect(Outcome, NameExists(Volume, Directory, ManyName(Index)), 'added name not found: ' + ManyName(Index));
  Index := 0;
  while Index < Count do
  begin
    if not RemoveName(Volume, Directory, ManyName(Index), Outcome) then
      Exit;
    Inc(Index, 3);
  end;
  Index := 1;
  while Index < Count do
  begin
    if (Index mod 3) <> 0 then
    begin
      if (Index mod 2) = 0 then
        Name := 'renamed-' + ManyName(Index)
      else
        Name := 'moved-' + Tag + IntToStr(Index);
      if (Index mod 2) = 0 then
        RenameName(Volume, Directory, ManyName(Index), Directory, Name, Outcome)
      else
        RenameName(Volume, Directory, ManyName(Index), Root, Name, Outcome);
    end;
    Inc(Index, 7);
  end;
  for Index := 0 to Count - 1 do
  begin
    Name := ManyName(Index);
    if (Index mod 3) = 0 then
      Expect(Outcome, not NameExists(Volume, Directory, Name), 'removed name still found: ' + Name)
    else if (Index mod 7) = 1 then
    begin
      Expect(Outcome, not NameExists(Volume, Directory, Name), 'renamed name still found: ' + Name);
      if (Index mod 2) = 0 then
        Expect(Outcome, NameExists(Volume, Directory, 'renamed-' + Name), 'new name not found: renamed-' + Name)
      else
        Expect(Outcome, NameExists(Volume, Root, 'moved-' + Tag + IntToStr(Index)), 'moved name not found');
    end
    else
      Expect(Outcome, NameExists(Volume, Directory, Name), 'name lost: ' + Name);
  end;
end;

procedure HtreeScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Many: PNode;
  Fresh: PNode;
  Status: TFileSystemStatus;
begin
  { "many" was indexed by e2fsck -D when the image was made. }
  Status := Lookup(Volume, Volume^.RootNode, 'many', Many);
  Note(Outcome, Status);
  if Status = StatusSuccess then
  begin
    ExerciseIndexedDirectory(Volume, Many, 3000, 'many-', Outcome);
    Volume^.Driver^.ReleaseNode(Many);
  end;
  { A new directory: linear, then indexed when its block fills. }
  Status := Volume^.Driver^.CreateNode(Volume^.RootNode, 'fresh', NodeKindDirectory, nil, Fresh);
  Note(Outcome, Status);
  if Status = StatusSuccess then
  begin
    ExerciseIndexedDirectory(Volume, Fresh, 2500, 'fresh-', Outcome);
    Volume^.Driver^.ReleaseNode(Fresh);
  end;
  Note(Outcome, Volume^.Driver^.Sync(Volume));
end;

{ --- Deep extent trees ---------------------------------------------------- }

const
  ExtentScenarioBlock = 1024;

procedure FillPattern(var Buffer: array of Byte; Block: Integer);
var
  Index: Integer;
begin
  for Index := 0 to High(Buffer) do
    Buffer[Index] := Byte((Block * 7 + Index) and $FF);
end;

{ Every other block is written, so each written block is its own extent. }
procedure CheckSparseFile(Volume: PVolume; Node: PNode; Blocks: Integer; var Outcome: TImageOutcome);
var
  Buffer: array[0..ExtentScenarioBlock - 1] of Byte;
  Expected: array[0..ExtentScenarioBlock - 1] of Byte;
  Block: Integer;
  BytesRead: QWord;
  Status: TFileSystemStatus;
begin
  Block := 0;
  while Block < Blocks do
  begin
    Status := Volume^.Driver^.ReadFile(Node, QWord(Block) * ExtentScenarioBlock, @Buffer[0], SizeOf(Buffer),
      BytesRead);
    Note(Outcome, Status);
    if Status <> StatusSuccess then
      Exit;
    if (Block mod 2) = 0 then
      FillPattern(Expected, Block)
    else
      FillChar(Expected, SizeOf(Expected), 0);
    if (BytesRead <> SizeOf(Buffer)) or not CompareMem(@Buffer[0], @Expected[0], SizeOf(Buffer)) then
    begin
      Expect(Outcome, False, Format('block %d of the sparse file reads back wrong', [Block]));
      Exit;
    end;
    Inc(Block);
  end;
end;

procedure DeepExtentsScenario(Volume: PVolume; var Outcome: TImageOutcome);
const
  { 1500 extents: more than a tree of depth 1 holds with 1 KiB blocks
    (4 x 84). }
  WrittenBlocks = 3000;
  ShortBlocks = 400;
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Buffer: array[0..ExtentScenarioBlock - 1] of Byte;
  Block: Integer;
  Written: QWord;
  Status: TFileSystemStatus;
begin
  Driver := Volume^.Driver;
  Status := Driver^.CreateNode(Volume^.RootNode, 'sparse.bin', NodeKindFile, nil, Node);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Exit;
  Block := 0;
  while Block < WrittenBlocks do
  begin
    FillPattern(Buffer, Block);
    Status := Driver^.WriteFile(Node, QWord(Block) * ExtentScenarioBlock, @Buffer[0], SizeOf(Buffer), Written);
    Note(Outcome, Status);
    if Status <> StatusSuccess then
      Break;
    Inc(Block, 2);
  end;
  CheckSparseFile(Volume, Node, WrittenBlocks - 1, Outcome);
  { Writing stamps the stand-in clock's time to the nanosecond. }
  Expect(Outcome, (Node^.Information.ModificationNanoseconds = StandInNanoseconds) and
    (Node^.Information.ChangeNanoseconds = StandInNanoseconds) and
    (Node^.Information.BirthNanoseconds = StandInNanoseconds), 'times lost their nanoseconds');
  { Cut short: the tree shrinks again. }
  Note(Outcome, Driver^.SetFileSize(Node, QWord(ShortBlocks) * ExtentScenarioBlock));
  CheckSparseFile(Volume, Node, ShortBlocks, Outcome);
  Driver^.ReleaseNode(Node);
  { A second file kept deep for e2fsck, and one grown and removed. }
  Status := Driver^.CreateNode(Volume^.RootNode, 'deep.bin', NodeKindFile, nil, Node);
  Note(Outcome, Status);
  if Status = StatusSuccess then
  begin
    Block := 0;
    while Block < WrittenBlocks do
    begin
      FillPattern(Buffer, Block);
      Note(Outcome, Driver^.WriteFile(Node, QWord(Block) * ExtentScenarioBlock, @Buffer[0], SizeOf(Buffer),
        Written));
      Inc(Block, 2);
    end;
    CheckSparseFile(Volume, Node, WrittenBlocks - 1, Outcome);
    Driver^.ReleaseNode(Node);
  end;
  Status := Driver^.CreateNode(Volume^.RootNode, 'gone.bin', NodeKindFile, nil, Node);
  Note(Outcome, Status);
  if Status = StatusSuccess then
  begin
    Block := 0;
    while Block < WrittenBlocks do
    begin
      FillPattern(Buffer, Block);
      Note(Outcome, Driver^.WriteFile(Node, QWord(Block) * ExtentScenarioBlock, @Buffer[0], SizeOf(Buffer),
        Written));
      Inc(Block, 2);
    end;
    Note(Outcome, Driver^.RemoveNode(Volume^.RootNode, 'gone.bin', Node));
    Driver^.ReleaseNode(Node);
  end;
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- A write that runs out of space ---------------------------------------- }

procedure FailedWriteScenario(Volume: PVolume; var Outcome: TImageOutcome);
const
  FailingBlocks = 8;
var
  Driver: PFileSystemDriver;
  Grown, Filler: PNode;
  Buffer: array[0..FailingBlocks * ExtentScenarioBlock - 1] of Byte;
  Written, FillerSize: QWord;
  Status: TFileSystemStatus;
begin
  Driver := Volume^.Driver;
  FillChar(Buffer, SizeOf(Buffer), $A5);
  Status := Driver^.CreateNode(Volume^.RootNode, 'grown.bin', NodeKindFile, nil, Grown);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Exit;
  Note(Outcome, Driver^.WriteFile(Grown, 0, @Buffer[0], ExtentScenarioBlock, Written));
  Status := Driver^.CreateNode(Volume^.RootNode, 'filler.bin', NodeKindFile, nil, Filler);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
  begin
    Driver^.ReleaseNode(Grown);
    Exit;
  end;
  { Every block taken. }
  FillerSize := 0;
  repeat
    Status := Driver^.WriteFile(Filler, FillerSize, @Buffer[0], ExtentScenarioBlock, Written);
    if Status = StatusSuccess then
      Inc(FillerSize, ExtentScenarioBlock);
  until Status <> StatusSuccess;
  Expect(Outcome, Status = StatusNoSpace, 'filling the volume: ' + FileSystemStatusText(Status));
  { Two blocks free again; a write of eight past the end, a block after
    it, takes them and fails. }
  Note(Outcome, Driver^.SetFileSize(Filler, FillerSize - 2 * ExtentScenarioBlock));
  Status := Driver^.WriteFile(Grown, 2 * ExtentScenarioBlock, @Buffer[0], SizeOf(Buffer), Written);
  Expect(Outcome, Status = StatusNoSpace, 'a write past the free space: ' + FileSystemStatusText(Status));
  Expect(Outcome, Grown^.Information.SizeInBytes = ExtentScenarioBlock,
    Format('the failed write left the size at %d', [Grown^.Information.SizeInBytes]));
  { What the file holds still reads (FAT grew the size over the gap the
    write never had clusters for: reads failed as damaged). }
  FillChar(Buffer, SizeOf(Buffer), 0);
  Status := Driver^.ReadFile(Grown, 0, @Buffer[0], ExtentScenarioBlock, Written);
  Expect(Outcome, (Status = StatusSuccess) and (Written = ExtentScenarioBlock) and (Buffer[0] = $A5) and
    (Buffer[ExtentScenarioBlock - 1] = $A5), 'reading the file after the failed write: ' +
    FileSystemStatusText(Status));
  FillChar(Buffer, SizeOf(Buffer), $A5);
  { What it took is free again (for another file; e2fsck then finds
    no block of grown.bin past its end). }
  Status := Driver^.WriteFile(Filler, FillerSize - 2 * ExtentScenarioBlock, @Buffer[0], 2 * ExtentScenarioBlock,
    Written);
  Expect(Outcome, Status = StatusSuccess, 'two blocks after the failed write: ' + FileSystemStatusText(Status));
  Driver^.ReleaseNode(Filler);
  Driver^.ReleaseNode(Grown);
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- Inline data ----------------------------------------------------------- }

function ReadText(Volume: PVolume; Node: PNode; Size: Integer; var Outcome: TImageOutcome): string;
var
  BytesRead: QWord;
begin
  SetLength(Result, Size);
  if Size = 0 then
    Exit;
  Note(Outcome, Volume^.Driver^.ReadFile(Node, 0, @Result[1], Size, BytesRead));
  SetLength(Result, BytesRead);
end;

{ The file at Path (names separated by "/") reads Expected. }
procedure ExpectContents(Volume: PVolume; const Path, Expected: string; var Outcome: TImageOutcome);
var
  Parts: TStringArray;
  Directory, Found: PNode;
  Index: Integer;
  Status: TFileSystemStatus;
begin
  Parts := Path.Split('/');
  Directory := Volume^.RootNode;
  for Index := 0 to High(Parts) do
  begin
    Status := Lookup(Volume, Directory, Parts[Index], Found);
    if Directory <> Volume^.RootNode then
      Volume^.Driver^.ReleaseNode(Directory);
    Expect(Outcome, Status = StatusSuccess, Path + ' is not found');
    if Status <> StatusSuccess then
      Exit;
    Directory := Found;
  end;
  Expect(Outcome, ReadText(Volume, Found, Length(Expected) + 16, Outcome) = Expected, Path + ' reads back wrong');
  Volume^.Driver^.ReleaseNode(Found);
end;

procedure ExpectNames(Volume: PVolume; const Folder: string; const Names: array of string;
  var Outcome: TImageOutcome);
var
  Directory: PNode;
  Index: Integer;
begin
  if Lookup(Volume, Volume^.RootNode, Folder, Directory) <> StatusSuccess then
  begin
    Expect(Outcome, False, Folder + ' is not found');
    Exit;
  end;
  for Index := 0 to High(Names) do
    Expect(Outcome, NameExists(Volume, Directory, Names[Index]), Folder + '/' + Names[Index] + ' is not found');
  Volume^.Driver^.ReleaseNode(Directory);
end;

procedure InlineScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node, Mixed, Sub: PNode;
  Written: QWord;
  Tail: string;
begin
  Driver := Volume^.Driver;
  { Reading: data in the block array and past it, folders likewise. }
  ExpectContents(Volume, 'small.txt', 'short file', Outcome);
  ExpectContents(Volume, 'medium.txt', StringOfChar('m', 100), Outcome);
  ExpectNames(Volume, 'mixed', ['x1', 'y1', 'y2', 'y3'], Outcome);
  ExpectNames(Volume, 'sub', ['f1', 'f2', 'f3'], Outcome);
  ExpectContents(Volume, 'mixed/y3', 'hi'#10, Outcome);

  { Changing: each moves to blocks first. }
  Tail := 'and a tail';
  if Lookup(Volume, Volume^.RootNode, 'medium.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, Driver^.WriteFile(Node, 100, @Tail[1], Length(Tail), Written));
    Driver^.ReleaseNode(Node);
  end;
  ExpectContents(Volume, 'medium.txt', StringOfChar('m', 100) + Tail, Outcome);
  if Lookup(Volume, Volume^.RootNode, 'small.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, Driver^.SetFileSize(Node, 5));
    Driver^.ReleaseNode(Node);
  end;
  ExpectContents(Volume, 'small.txt', 'short', Outcome);
  if Lookup(Volume, Volume^.RootNode, 'mixed', Mixed) = StatusSuccess then
  begin
    CreateFile(Volume, Mixed, 'a-new-name', Outcome);
    { An inline folder moved: its parent changes in its inode. }
    RenameName(Volume, Volume^.RootNode, 'keep', Mixed, 'kept', Outcome);
    Driver^.ReleaseNode(Mixed);
  end;
  ExpectNames(Volume, 'mixed', ['x1', 'y1', 'y2', 'y3', 'a-new-name', 'kept'], Outcome);
  if Lookup(Volume, Volume^.RootNode, 'sub', Sub) = StatusSuccess then
  begin
    RemoveName(Volume, Sub, 'f1', Outcome);
    Expect(Outcome, not NameExists(Volume, Sub, 'f1'), 'sub/f1 is still there');
    Driver^.ReleaseNode(Sub);
  end;
  ExpectNames(Volume, 'sub', ['f2', 'f3'], Outcome);
  { Removing an inline file gives back nothing but its inode. }
  if Lookup(Volume, Volume^.RootNode, 'tiny.txt', Node) = StatusSuccess then
  begin
    Note(Outcome, Driver^.RemoveNode(Volume^.RootNode, 'tiny.txt', Node));
    Driver^.ReleaseNode(Node);
  end;
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- Orphans ---------------------------------------------------------------- }

procedure OrphansScenario(Volume: PVolume; var Outcome: TImageOutcome);
const
  FileCount = 12;
  ClosedCount = 5;
var
  Driver: PFileSystemDriver;
  Nodes: array[0..FileCount - 1] of PNode;
  Index: Integer;
  Name: string;
  Data: string;
  Written: QWord;
begin
  Driver := Volume^.Driver;
  Data := StringOfChar('o', 3000);
  for Index := 0 to FileCount - 1 do
  begin
    Name := 'orphan-' + IntToStr(Index);
    Nodes[Index] := nil;
    if not CreateFile(Volume, Volume^.RootNode, Name, Outcome) or
       (Lookup(Volume, Volume^.RootNode, Name, Nodes[Index]) <> StatusSuccess) then
      Continue;
    Note(Outcome, Driver^.WriteFile(Nodes[Index], 0, @Data[1], Length(Data), Written));
    Note(Outcome, Driver^.RemoveOpenNode(Volume^.RootNode, PChar(Name), Nodes[Index]));
    Expect(Outcome, not NameExists(Volume, Volume^.RootNode, Name), Name + ' is still there');
  end;
  { The open files still read. }
  if Nodes[FileCount - 1] <> nil then
    Expect(Outcome, ReadText(Volume, Nodes[FileCount - 1], 3000, Outcome) = Data, 'an open orphan reads back wrong');
  { Some are closed; the rest stay orphans on the disk, freed when the
    volume is mounted again. }
  for Index := 0 to FileCount - 1 do
    if Nodes[Index] <> nil then
    begin
      if Index < ClosedCount then
        Note(Outcome, Driver^.FinishRemoval(Nodes[Index]));
      Driver^.ReleaseNode(Nodes[Index]);
    end;
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- Journal ------------------------------------------------------------------ }

const
  ReplayedPattern = 'REPLAYED-FROM-THE-JOURNAL'#10;
  JournaledText = 'written through the journal'#10;
  CrashText = 'this commit is only in the log'#10;

function WriteNewFile(Volume: PVolume; const Name, Text: string; var Outcome: TImageOutcome): Boolean;
var
  Node: PNode;
  Written: QWord;
  Status: TFileSystemStatus;
begin
  Status := Volume^.Driver^.CreateNode(Volume^.RootNode, PChar(Name), NodeKindFile, nil, Node);
  Note(Outcome, Status);
  if Status <> StatusSuccess then
    Exit(False);
  Status := Volume^.Driver^.WriteFile(Node, 0, @Text[1], Length(Text), Written);
  Note(Outcome, Status);
  Volume^.Driver^.ReleaseNode(Node);
  Result := Status = StatusSuccess;
end;

{ e2fsck replays the log of a copy of the volume as it is now; the
  files must then read Expected. }
procedure SaveDevice(Device: PBlockDevice; const Path: string);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Stream.WriteBuffer(Device^.Image^, BlockDeviceSizeInBytes(Device));
  finally
    Stream.Free;
  end;
end;

procedure CheckReplayByE2fsck(Volume: PVolume; const Names, Expected: array of string; var Outcome: TImageOutcome);
var
  Path, JournalPath: string;
  Output: string;
  ExitStatus: Integer;
  Index: Integer;
  JournalOption: array of string;
begin
  Path := ExtractFilePath(ExpandFileName(ParamStr(ParamCount))) + 'journal-crash.img';
  SaveDevice(Volume^.Device, Path);
  { A journal on its own device (the harness lists it second). }
  JournalPath := '';
  JournalOption := nil;
  if BlockDeviceCount > 1 then
  begin
    JournalPath := Path + '.journal';
    SaveDevice(BlockDeviceAt(1), JournalPath);
    JournalOption := ['-j', JournalPath];
  end;
  RunCommandInDir('', 'e2fsck', JournalOption + ['-fy', Path], Output, ExitStatus, [poStderrToOutPut]);
  Expect(Outcome, ExitStatus in [0, 1], 'e2fsck -fy fails on the crashed volume: ' + Output);
  RunCommandInDir('', 'e2fsck', JournalOption + ['-fn', Path], Output, ExitStatus, [poStderrToOutPut]);
  Expect(Outcome, ExitStatus = 0, 'the crashed volume is not clean after e2fsck replayed it: ' + Output);
  for Index := 0 to High(Names) do
  begin
    RunCommandInDir('', 'debugfs', ['-R', 'cat /' + Names[Index], Path], Output, ExitStatus, []);
    Expect(Outcome, Output = Expected[Index], Names[Index] + ' reads ' + Output + ' after e2fsck replayed the log');
  end;
  DeleteFile(Path);
  if JournalPath <> '' then
    DeleteFile(JournalPath);
end;

procedure JournalScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  { The transaction debugfs left in the log was replayed at mount. }
  ExpectContents(Volume, 'replayed', Copy(ReplayedPattern + ReplayedPattern, 1, 39), Outcome);
  WriteNewFile(Volume, 'journaled.txt', JournaledText, Outcome);
  WriteNewFile(Volume, 'to-be-renamed.txt', CrashText, Outcome);
  Note(Outcome, Volume^.Driver^.Sync(Volume));
  { The rename is committed to the log, never written in place. }
  Expect(Outcome, SimulateCrashAfterNextCommit(Volume), 'the volume has no journal being written');
  RenameName(Volume, Volume^.RootNode, 'to-be-renamed.txt', Volume^.RootNode, 'renamed-in-the-log.txt', Outcome);
  CheckReplayByE2fsck(Volume, ['journaled.txt', 'renamed-in-the-log.txt'], [JournaledText, CrashText], Outcome);
end;

{ --- Fast commits ------------------------------------------------------------ }

procedure FastCommitScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node, Folder: PNode;
  Written: QWord;
  Text: string;
begin
  Driver := Volume^.Driver;
  ExpectContents(Volume, 'a.txt', 'alpha'#10, Outcome);
  ExpectContents(Volume, 'a-link.txt', 'alpha'#10, Outcome);
  ExpectContents(Volume, 'fast.txt', 'created by a fast commit'#10, Outcome);
  ExpectContents(Volume, 'folder/inner.txt', 'inner'#10, Outcome);
  Expect(Outcome, not NameExists(Volume, Volume^.RootNode, 'gone.txt'), 'gone.txt is still there');
  if Lookup(Volume, Volume^.RootNode, 'a.txt', Node) = StatusSuccess then
  begin
    Expect(Outcome, Node^.Information.LinkCount = 2, 'a.txt does not have two links');
    Driver^.ReleaseNode(Node);
  end;
  if Lookup(Volume, Volume^.RootNode, 'big.bin', Node) = StatusSuccess then
  begin
    Expect(Outcome, Node^.Information.SizeInBytes = 4096, 'big.bin is not cut to 4096 bytes');
    Driver^.ReleaseNode(Node);
  end
  else
    Expect(Outcome, False, 'big.bin is not found');
  if Lookup(Volume, Volume^.RootNode, 'fast-folder', Folder) <> StatusSuccess then
  begin
    Expect(Outcome, False, 'fast-folder is not found');
    Exit;
  end;
  Expect(Outcome, Folder^.Information.Kind = NodeKindDirectory, 'fast-folder is not a folder');
  Text := 'written in the new folder'#10;
  Node := nil;
  Note(Outcome, Driver^.CreateNode(Folder, 'new.txt', NodeKindFile, nil, Node));
  if Node <> nil then
  begin
    Note(Outcome, Driver^.WriteFile(Node, 0, @Text[1], Length(Text), Written));
    Driver^.ReleaseNode(Node);
  end;
  Driver^.ReleaseNode(Folder);
  ExpectContents(Volume, 'fast-folder/new.txt', Text, Outcome);
  Note(Outcome, Driver^.Sync(Volume));
end;

{ --- Case-insensitive folders ------------------------------------------------- }

function CreateFileIn(Volume: PVolume; Directory: PNode; const Name: string): TFileSystemStatus;
var
  Node: PNode;
begin
  Node := nil;
  Result := Volume^.Driver^.CreateNode(Directory, PChar(Name), NodeKindFile, nil, Node);
  if Node <> nil then
    Volume^.Driver^.ReleaseNode(Node);
end;

{ The names Directory lists, as stored. }
function ListedNames(Volume: PVolume; Directory: PNode): TStringList;
var
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := True;
  FillChar(Cursor, SizeOf(Cursor), 0);
  while Volume^.Driver^.ReadDirectory(Directory, Cursor, Entry) = StatusSuccess do
    Result.Add(PChar(@Entry.Name[0]));
end;

procedure CaseFoldScenario(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Many, Sub: PNode;
  Index: Integer;
  Status: TFileSystemStatus;
  Removed: PNode;
  Names: TStringList;
begin
  Driver := Volume^.Driver;
  ExpectContents(Volume, 'folded/readme.txt', 'readme'#10, Outcome);
  ExpectContents(Volume, 'folded/STRASSE.TXT', 'street'#10, Outcome);
  { Decomposed, and in capitals. }
  ExpectContents(Volume, 'folded/A'#$CC#$8A'NGSTRO'#$CC#$88'M', 'unit'#10, Outcome);
  ExpectContents(Volume, 'plain/Case.txt', 'case'#10, Outcome);
  Expect(Outcome, not NameExists(Volume, Volume^.RootNode, 'PLAIN'), 'the root folder ignores case');
  if Lookup(Volume, Volume^.RootNode, 'folded-many', Many) <> StatusSuccess then
  begin
    Expect(Outcome, False, 'folded-many is not found');
    Exit;
  end;
  for Index := 0 to 599 do
    if Index mod 7 = 0 then
      Expect(Outcome, NameExists(Volume, Many, Format('name-%.4d.txt', [Index])),
        Format('name-%.4d.txt is not found', [Index]));
  { New names, enough to split leaves; then each in another case. }
  for Index := 0 to 399 do
    Note(Outcome, CreateFileIn(Volume, Many, Format('Added-%.4d-'#$C3#$84'.dat', [Index])));
  for Index := 0 to 399 do
    if Index mod 5 = 0 then
      Expect(Outcome, NameExists(Volume, Many, Format('ADDED-%.4d-a'#$CC#$88'.DAT', [Index])),
        Format('added-%.4d is not found in capitals', [Index]));
  { What the VFS looks up before it creates: the name is taken. }
  Expect(Outcome, NameExists(Volume, Many, 'NAME-0001.txt'), 'NAME-0001.txt is not taken');
  Status := CreateFileIn(Volume, Many, 'bad-'#$FF'.txt');
  Expect(Outcome, Status = StatusInvalidName, 'a name that is not UTF-8 is added on a strict volume');
  for Index := 0 to 99 do
    if Lookup(Volume, Many, Format('NAME-%.4d.TXT', [Index * 3]), Removed) = StatusSuccess then
    begin
      Note(Outcome, Driver^.RemoveNode(Many, PChar(Format('name-%.4d.txt', [Index * 3])), Removed));
      Driver^.ReleaseNode(Removed);
    end
    else
      Expect(Outcome, False, Format('NAME-%.4d.TXT is not found', [Index * 3]));
  Expect(Outcome, not NameExists(Volume, Many, 'Name-0003.TXT'), 'a removed name is still found');
  Driver^.ReleaseNode(Many);

  if Lookup(Volume, Volume^.RootNode, 'folded', Many) = StatusSuccess then
  begin
    { A rename that changes only case keeps one name, the new one. }
    RenameName(Volume, Many, 'readme.txt', Many, 'README.TXT', Outcome);
    Names := ListedNames(Volume, Many);
    Expect(Outcome, (Names.IndexOf('README.TXT') >= 0) and (Names.IndexOf('ReadMe.TXT') < 0) and
      (Names.Count = 3), 'after a rename to capitals folded lists ' + Names.CommaText);
    Names.Free;
    Sub := nil;
    Note(Outcome, Driver^.CreateNode(Many, 'Inner', NodeKindDirectory, nil, Sub));
    if Sub <> nil then
    begin
      Note(Outcome, CreateFileIn(Volume, Sub, 'Deep.Txt'));
      Driver^.ReleaseNode(Sub);
    end;
    Driver^.ReleaseNode(Many);
  end;
  Expect(Outcome, NameExists(Volume, Volume^.RootNode, 'folded'), 'folded is not found');
  ExpectContents(Volume, 'folded/INNER/deep.txt', '', Outcome);
  Note(Outcome, Driver^.Sync(Volume));
end;

function FindExtScenario(const Name: string): TImageScenario;
begin
  if Name = 'casefold' then
    Exit(@CaseFoldScenario);
  if Name = 'bigalloc' then
    Exit(@BigAllocationScenario);
  if Name = 'quota' then
    Exit(@QuotaScenario);
  if Name = 'encryption' then
    Exit(@EncryptionScenario);
  if Name = 'fast-commits' then
    Exit(@FastCommitScenario);
  if Name = 'journal' then
    Exit(@JournalScenario);
  if Name = 'orphans' then
    Exit(@OrphansScenario);
  if Name = 'inline' then
    Exit(@InlineScenario);
  if Name = 'failed-write' then
    Exit(@FailedWriteScenario);
  if Name = 'htree' then
    Result := @HtreeScenario
  else if Name = 'deep-extents' then
    Result := @DeepExtentsScenario
  else
    Result := nil;
end;

end.
