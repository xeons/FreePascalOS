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
  The boot log: the kernel log kept in a file on the system volume, for
  machines without a serial port (a laptop, a desktop booted from a USB
  stick), so what happened can be read after the next boot or on
  another machine.

    bootlog=off   no file
    bootlog=N     keep the logs of the last N boots (default 10)

  Each boot writes /var/log/boot-N.log, N one more than the newest one
  there, and removes those older than the last N; boot-latest.log is a
  symbolic link to it. A system thread waits until the system volume is
  there (USB disks come a moment after the drivers start), writes
  everything the kernel logged from its first line (Debug.LogRing keeps
  it), and from then on, every second, what is new, each time asking the
  volume to put it on the disk (an ext4 journal commit). Lines are
  "[UPTIME] TEXT", the uptime in seconds.

  FlushBootLogFile asks for it at once and waits until it is on the
  disk: for a driver about to do something that may hang the machine
  (Drivers.GraphicsOptions), and for the shutdown, which calls
  FinishBootLogFile before writing the caches out.

  After a panic nothing can be written: the disk drivers need interrupts
  and locks a panic cannot count on. The file then has everything up to
  at most a second before; the screen keeps the panic's message (with
  panicreset=0) and the network log (netlog=) sends it to another
  machine. A system volume on the RAM disk (a network boot) is not
  written: it is gone at the next reset. A live system's volume (the
  installer image) writes to memory only, so its logs go to the
  medium's EFI system partition instead, which Io.LiveMedium lets past
  the memory overlay: \FreePascalOS\logs\boot-N.log there (no link: a
  FAT volume has none). The test runs (test-exit) have
  no boot log unless bootlog= asks for one.

  Beside each boot-N.log the same thread writes user-N.log, with the
  same N: what the log service kept (Io.UserLog, Io.UserLogFile), at
  the same moments. Removing old logs removes both.
}
unit Io.BootLogFile;

{$mode objfpc}
{$pointermath on}

interface

{ Starts the boot log thread, unless the options say no. }
procedure StartBootLogFile;

{ Asks for everything logged so far to be written to the file and waits
  for it at most TimeoutMilliseconds. False if there is no boot log or
  it did not finish in time. }
function FlushBootLogFile(TimeoutMilliseconds: QWord): Boolean;

{ Waits, at most TimeoutMilliseconds, until the file is open and being
  written (True), or until there will be none (False: not wanted, or
  it could not be made; or no system volume came yet). For a driver about to
  try something that may stop the machine early in the boot, before
  USB storage has brought the system volume: with the file open, the
  log of the attempt reaches the disk. }
function WaitForBootLogFile(TimeoutMilliseconds: QWord): Boolean;

{ The shutdown's last flush. }
procedure FinishBootLogFile;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Options,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.Threads,
  Memory.KernelHeap,
  FileSystem.Types,
  FileSystem.Files,
  Processes.Thread,
  Processes.Paths,
  FileSystem.Volumes,
  Io.BlockDevice,
  Io.LiveMedium,
  Io.BootLogOptions,
  Io.UserLogFile,
  Debug.Output,
  Debug.LogRing;

const
  { Where the logs go on the system volume, and on a live medium's EFI
    system partition. }
  SystemLogDirectory: array[0..1] of PChar = ('var', 'log');
  BootPartitionLogDirectory: array[0..1] of PChar = ('FreePascalOS', 'logs');
  LogNamePrefix = 'boot-';
  LogNameSuffix = '.log';
  LatestLinkName = 'boot-latest.log';
  { How often new lines go to the disk, and how long to look for the
    system volume (USB storage may take a few seconds). }
  WriteIntervalMilliseconds = 1000;
  VolumeSearchIntervalMilliseconds = 250;
  FlushPollMilliseconds = 10;
  WaitPollMilliseconds = 50;
  FinishTimeoutMilliseconds = 2000;
  { A boot that logs this much is not kept any further. }
  MaximumFileBytes = QWord(64) * 1024 * 1024;
  StagingBytes = 64 * 1024;
  { Room for one line as written: "[" uptime "] " text LF. }
  FormattedLineCapacity = LogLineCapacity + 32;
  NanosecondsPerSecond = 1000000000;
  NanosecondsPerMicrosecond = 1000;
  BootLogThreadPriority = DefaultThreadPriority + 1;
  PathCapacity = 256;

  FullNote: PChar = '[bootlog] the file is full: the rest of this boot''s log is not kept'#10;

type
  TPath = array[0..PathCapacity - 1] of Char;

var
  { Set once the file is open and the thread writes it. }
  IsWriting: Boolean;
  { Set once the thread is running and until it gives up looking for
    the volume or making the file. }
  IsStarting: Boolean;
  WakeEvent: TEvent;
  LogFile: POpenFile;
  { The sequence number of the next line to write, and those on the
    disk (everything before FlushedSequence). }
  NextToWrite: LongWord = 1;
  FlushedSequence: LongWord = 1;
  BytesWritten: QWord;
  Staging: PChar;
  StagingLength: PtrUInt;
  KeptLogs: QWord = DefaultKeptBootLogs;
  FilePath: TPath;
  UserFilePath: TPath;
  { The user log is written while this is set. }
  WritingUserLog: Boolean;

procedure Say(Text: PChar; Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bootlog');
  DebugWrite(Text);
  DebugWriteLine(Detail);
  DebugEndMessage;
end;

procedure AppendText(var Path: TPath; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(@Path[0]);
  CopyText(@Path[Length], Text, PathCapacity - Length);
end;

{ The number in "PREFIX-N.log" (Prefix "boot-" or "user-"), or 0 for
  any other name. }
function LogNumberWithPrefix(Name: PChar; Prefix: PChar): QWord;
var
  Index: PtrUInt;
begin
  Result := 0;
  if not MemoryIsEqual(Name, Prefix, TextLength(Prefix)) then
    Exit;
  Index := TextLength(Prefix);
  if not (Name[Index] in ['1'..'9']) then
    Exit;
  while Name[Index] in ['0'..'9'] do
  begin
    Result := Result * 10 + QWord(Ord(Name[Index]) - Ord('0'));
    Inc(Index);
  end;
  if not TextIsEqual(@Name[Index], LogNameSuffix) then
    Result := 0;
end;

{ The number of a boot log or a user log. }
function AnyLogNumberOf(Name: PChar): QWord;
begin
  Result := LogNumberWithPrefix(Name, LogNamePrefix);
  if Result = 0 then
    Result := LogNumberWithPrefix(Name, UserLogNamePrefix);
end;

procedure MakePrefixedLogPath(const Directory: TPath; Prefix: PChar; Number: QWord; out Path: TPath);
var
  Digits: TNumberText;
begin
  Path := Directory;
  AppendText(Path, '/');
  AppendText(Path, Prefix);
  AppendText(Path, FormatDecimal(Number, Digits));
  AppendText(Path, LogNameSuffix);
end;

procedure MakeLogPath(const Directory: TPath; Number: QWord; out Path: TPath);
var
  Digits: TNumberText;
begin
  Path := Directory;
  AppendText(Path, '/' + LogNamePrefix);
  AppendText(Path, FormatDecimal(Number, Digits));
  AppendText(Path, LogNameSuffix);
end;

{ The newest boot or user log's number in Directory (0: none). }
function NewestLogNumber(const Directory: TPath): QWord;
var
  OpenedDirectory: POpenFile;
  Entry: TDirectoryEntry;
  Number: QWord;
begin
  Result := 0;
  if OpenPath(@Directory[0], OpenedDirectory) <> StatusSuccess then
    Exit;
  while ReadDirectoryEntry(OpenedDirectory, Entry) = StatusSuccess do
  begin
    Number := AnyLogNumberOf(@Entry.Name[0]);
    if Number > Result then
      Result := Number;
  end;
  CloseFile(OpenedDirectory);
end;

{ Removes the logs (boot and user) older than the KeptLogs - 1 before
  Newest. }
procedure RemoveOldLogs(const Directory: TPath; Newest: QWord);
var
  OpenedDirectory: POpenFile;
  Entry: TDirectoryEntry;
  Number: QWord;
  Path: TPath;
begin
  if OpenPath(@Directory[0], OpenedDirectory) <> StatusSuccess then
    Exit;
  while ReadDirectoryEntry(OpenedDirectory, Entry) = StatusSuccess do
  begin
    Number := AnyLogNumberOf(@Entry.Name[0]);
    if (Number > 0) and (Number + KeptLogs <= Newest) then
    begin
      CopyText(@Path[0], @Directory[0], PathCapacity);
      AppendText(Path, '/');
      AppendText(Path, @Entry.Name[0]);
      RemovePath(@Path[0]);
    end;
  end;
  CloseFile(OpenedDirectory);
end;

{ The log directory on the volume, made if missing. }
function PrepareDirectory(VolumeName: PChar; OnBootPartition: Boolean; out Directory: TPath): Boolean;
var
  Information: TNodeInformation;
  Index: Integer;
begin
  Directory[0] := '/';
  CopyText(@Directory[1], VolumeName, PathCapacity - 1);
  for Index := 0 to High(SystemLogDirectory) do
  begin
    AppendText(Directory, '/');
    if OnBootPartition then
      AppendText(Directory, BootPartitionLogDirectory[Index])
    else
      AppendText(Directory, SystemLogDirectory[Index]);
    CreateDirectory(@Directory[0]);
  end;
  Result := GetPathInformation(@Directory[0], Information) = StatusSuccess;
end;

{ Opens a new log file; False if the volume would not have it. }
function OpenNewLogFile(VolumeName: PChar; OnBootPartition: Boolean): Boolean;
var
  Directory: TPath;
  LinkPath: TPath;
  Digits: TNumberText;
  LinkTarget: TPath;
  Number: QWord;
begin
  Result := False;
  if not PrepareDirectory(VolumeName, OnBootPartition, Directory) then
    Exit;
  Number := NewestLogNumber(Directory) + 1;
  RemoveOldLogs(Directory, Number);
  MakeLogPath(Directory, Number, FilePath);
  if OpenFile(@FilePath[0], OpenForWriting or OpenCreate or OpenTruncate, LogFile) <> StatusSuccess then
    Exit;
  Result := True;
  MakePrefixedLogPath(Directory, UserLogNamePrefix, Number, UserFilePath);
  WritingUserLog := OpenUserLogFile(@UserFilePath[0]);
  if OnBootPartition then
    Exit;
  { The link names the file beside it, so it works wherever the volume
    is mounted (on another machine too). }
  LinkPath := Directory;
  AppendText(LinkPath, '/' + LatestLinkName);
  RemovePath(@LinkPath[0]);
  LinkTarget[0] := #0;
  AppendText(LinkTarget, LogNamePrefix);
  AppendText(LinkTarget, FormatDecimal(Number, Digits));
  AppendText(LinkTarget, LogNameSuffix);
  CreateSymbolicLink(@LinkPath[0], @LinkTarget[0]);
end;

{ "[    12.345678] TEXT" and a line feed, unless the next slot continues
  it; returns the length. }
function FormatLine(constref Line: TLogLine; EndsLine: Boolean; Text: PChar): PtrUInt;
var
  Digits: TNumberText;
  Seconds: PChar;
  Length: PtrUInt;
  Padding: PtrUInt;
begin
  Length := 0;
  if not Line.Continued then
  begin
    Seconds := FormatDecimal(Line.UptimeNanoseconds div NanosecondsPerSecond, Digits);
    Text[Length] := '[';
    Inc(Length);
    for Padding := TextLength(Seconds) to 4 do
    begin
      Text[Length] := ' ';
      Inc(Length);
    end;
    CopyText(@Text[Length], Seconds, FormattedLineCapacity - Length);
    Inc(Length, TextLength(Seconds));
    Text[Length] := '.';
    Inc(Length);
    CopyText(@Text[Length], FormatUnsigned((Line.UptimeNanoseconds mod NanosecondsPerSecond) div
      NanosecondsPerMicrosecond, 10, 6, Digits), FormattedLineCapacity - Length);
    Inc(Length, 6);
    Text[Length] := ']';
    Text[Length + 1] := ' ';
    Inc(Length, 2);
  end;
  CopyMemory(@Text[Length], @Line.Text[0], Line.Length);
  Inc(Length, Line.Length);
  if EndsLine then
  begin
    Text[Length] := #10;
    Inc(Length);
  end;
  Result := Length;
end;

{ Writes what is staged; False if the file would not take it. }
function WriteStaged: Boolean;
var
  Written: QWord;
begin
  Result := True;
  if StagingLength = 0 then
    Exit;
  Result := (WriteToFile(LogFile, Staging, StagingLength, Written) = StatusSuccess) and (Written = StagingLength);
  Inc(BytesWritten, StagingLength);
  StagingLength := 0;
end;

procedure StageText(Text: PChar; Length: PtrUInt);
begin
  if StagingLength + Length > StagingBytes then
    WriteStaged;
  CopyMemory(@Staging[StagingLength], Text, Length);
  Inc(StagingLength, Length);
end;

{ Whether line Line is the last part of its line: the next one has
  started and is not its continuation. A full slot whose next part has
  not been finished yet waits for the next round. }
function LineIsComplete(constref Line: TLogLine; out EndsLine: Boolean): Boolean;
var
  Next: TLogLine;
begin
  EndsLine := True;
  Result := True;
  if Line.Length < LogLineCapacity then
    Exit;
  if ReadLogLine(Line.Sequence + 1, Next) then
    EndsLine := not Next.Continued
  else
    Result := False;
end;

{ Writes the lines not written yet and puts them on the disk; False when
  the file can take no more. }
function WriteNewLines: Boolean;
var
  Line: TLogLine;
  Formatted: array[0..FormattedLineCapacity - 1] of Char;
  EndsLine: Boolean;
  Wrote: Boolean;
  Gap: array[0..63] of Char;
  Digits: TNumberText;
begin
  Result := True;
  Wrote := False;
  while (BytesWritten + StagingLength < MaximumFileBytes) and ReadLogLine(NextToWrite, Line) do
  begin
    if not LineIsComplete(Line, EndsLine) then
      Break;
    if Line.Sequence > NextToWrite then
    begin
      CopyText(@Gap[0], '[bootlog] lines lost here: ', SizeOf(Gap));
      CopyText(@Gap[TextLength(@Gap[0])], FormatDecimal(Line.Sequence - NextToWrite, Digits), 16);
      CopyText(@Gap[TextLength(@Gap[0])], #10, 2);
      StageText(@Gap[0], TextLength(@Gap[0]));
    end;
    StageText(@Formatted[0], FormatLine(Line, EndsLine, @Formatted[0]));
    NextToWrite := Line.Sequence + 1;
    Wrote := True;
  end;
  if BytesWritten + StagingLength >= MaximumFileBytes then
  begin
    StageText(FullNote, TextLength(FullNote));
    Result := False;
  end;
  if not WriteStaged then
    Exit(False);
  if Wrote then
    SyncFile(LogFile, True);
  FlushedSequence := NextToWrite;
  if WritingUserLog then
    WritingUserLog := WriteNewUserLogLines;
end;

{ Waits for the system volume, with no end: as the first program does
  (Processes.SystemVolumeWait), a USB stick that comes late is still
  waited for, and the log of how late it came is then on it. }
procedure WaitForSystemVolume(Name: PChar; out OnRamDisk: Boolean);
begin
  while not LocateSystemVolume(Name, OnRamDisk) do
    SleepMilliseconds(VolumeSearchIntervalMilliseconds);
end;

{ The system volume is a live system's, whose writes go to memory. }
function VolumeIsLive(Name: PChar): Boolean;
var
  Volume: PVolume;
begin
  Volume := FindVolumeByName(Name);
  Result := (Volume <> nil) and BlockDeviceIsLiveMedium(Volume^.Device);
end;

{ The live medium's EFI system partition, mounted (Io.LiveMedium lets
  it past the overlay); False if there is none. }
function FindLiveBootVolume(Name: PChar): Boolean;
var
  Index: Integer;
  Volume: PVolume;
begin
  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if (Volume <> nil) and BlockDeviceKeepsLiveBootLogs(Volume^.Device) then
    begin
      CopyText(Name, @Volume^.Name[0], VolumeNameLength);
      Exit(True);
    end;
  end;
  Result := False;
end;

procedure RunBootLogFile(Context: Pointer);
var
  VolumeName: array[0..VolumeNameLength - 1] of Char;
  OnRamDisk: Boolean;
  OnBootPartition: Boolean;
begin
  WaitForSystemVolume(@VolumeName[0], OnRamDisk);
  if OnRamDisk then
  begin
    Say('not kept: the system volume is the RAM disk, gone at the next reset', '');
    IsStarting := False;
    Exit;
  end;
  OnBootPartition := VolumeIsLive(@VolumeName[0]);
  if OnBootPartition and not FindLiveBootVolume(@VolumeName[0]) then
  begin
    Say('not kept: the system volume is the live one (writes go to memory) and the medium''s EFI system ' +
      'partition cannot be written', '');
    IsStarting := False;
    Exit;
  end;
  Staging := PChar(AllocateKernelMemory(StagingBytes));
  if (Staging = nil) or not OpenNewLogFile(@VolumeName[0], OnBootPartition) then
  begin
    Say('not kept: could not make a log file on /', @VolumeName[0]);
    IsStarting := False;
    Exit;
  end;
  Say('writing the kernel log to ', @FilePath[0]);
  if WritingUserLog then
    Say('writing the user log to ', @UserFilePath[0])
  else
    Say('no user log: could not make ', @UserFilePath[0]);
  IsWriting := True;
  IsStarting := False;
  while WriteNewLines do
    WaitForEventWithOptions(WakeEvent, WriteIntervalMilliseconds, False);
  { The file is full or the volume went away: the lines stay in memory
    and on the other outputs. }
  IsWriting := False;
  Say('stopped writing ', @FilePath[0]);
end;

procedure StartBootLogFile;
begin
  if not BootLogIsWanted(KeptLogs) then
    Exit;
  InitializeEvent(WakeEvent, EventKindSynchronization, False);
  IsStarting := True;
  if CreateSystemThread(@RunBootLogFile, nil, BootLogThreadPriority, 'BootLog', False) = nil then
  begin
    IsStarting := False;
    Say('not kept: could not start its thread', '');
  end;
end;

function WaitForBootLogFile(TimeoutMilliseconds: QWord): Boolean;
var
  Waited: QWord;
begin
  Waited := 0;
  while IsStarting and not IsWriting and (Waited < TimeoutMilliseconds) do
  begin
    SleepMilliseconds(WaitPollMilliseconds);
    Inc(Waited, WaitPollMilliseconds);
  end;
  Result := IsWriting;
end;

function FlushBootLogFile(TimeoutMilliseconds: QWord): Boolean;
var
  Wanted: LongWord;
  Waited: QWord;
begin
  Result := False;
  if not IsWriting then
    Exit;
  Wanted := NextLogSequence;
  SignalEvent(WakeEvent);
  Waited := 0;
  while IsWriting and (LongInt(FlushedSequence - Wanted) < 0) do
  begin
    if Waited >= TimeoutMilliseconds then
      Exit;
    SleepMilliseconds(FlushPollMilliseconds);
    Inc(Waited, FlushPollMilliseconds);
  end;
  Result := IsWriting;
end;

procedure FinishBootLogFile;
begin
  FlushBootLogFile(FinishTimeoutMilliseconds);
end;

end.
