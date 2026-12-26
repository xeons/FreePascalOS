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
  Last known good (docs/architecture/driver-framework.md, "Kernel options
  and the boot menu"; migration phase 8): which module was being started
  when the machine last stopped (a crash, a hang, a driver that powered
  it off, the power lost), so the next boot can name it and, with
  driver.last-known-good=on, leave it out for that one boot.

  The record is a file of 64 bytes, written in place and put on the disk
  (SyncFile: the block cache's lines and a flush of the disk; an ext4
  journal commit) before each module the boot pass or the module thread
  loads, and again once their devices are bound:

    starting wifi-intel      the module is loading and its devices
                             starting
    settled                  nothing is starting

  Where: /var/lib/drivers/last-start on the system volume, the volume
  this module came from; on a live system (the installer image, whose
  system volume writes to memory) the medium's EFI system partition,
  \FreePascalOS\logs\last-start, beside its boot logs (Io.BootLogFile).
  A system volume on the RAM disk (a network boot) keeps none: it is
  gone at the next reset. Not covered: the boot set's modules, linked
  before any volume can be written (the boot menu's "Disable a
  driver..." is for them).

  A file written in place, rather than a firmware variable: the record
  changes a few dozen times a boot, which a variable store's flash
  should not take, and the system volume is already written then (the
  boot log commits every second). Windows keeps its boot status in a
  file too (bootstat.dat).

  At the boot pass, before any module loads, OpenLastKnownGood reads
  what the last boot left: "starting NAME" names the module. The record
  is then written "settled", so a module left out once is tried again
  at the boot after.
}
unit Modules.LastKnownGood;

{$mode objfpc}
{$pointermath on}

interface

const
  LastKnownGoodNameLength = 48;

{ Opens the record (once, at the boot pass, the system volume chosen):
  Name gets the module the last boot was starting when it stopped, ''
  when none was (or there is no record). }
procedure OpenLastKnownGood(Name: PChar; Capacity: PtrUInt);
{ Name is about to load: written and on the disk when this returns. }
procedure RecordModuleStarting(Name: PChar);
{ What was starting is started (its devices bound). }
procedure RecordModulesSettled;
{ driver.last-known-good=on: the module named is left out this boot. }
function LastKnownGoodDisables: Boolean;
{ Where the record is kept ('' if nowhere). }
function LastKnownGoodPath: PChar;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Options,
  FileSystem.Types,
  FileSystem.Files,
  FileSystem.Volumes,
  Processes.Paths,
  Io.LiveMedium,
  Io.TextBuffers,
  Debug.Output;

const
  RecordBytes = 64;
  StartingWord: PChar = 'starting ';
  SettledWord = 'settled';
  OptionName = 'driver.last-known-good';
  PathCapacity = 256;
  SystemDirectories: array[0..2] of PChar = ('var', 'lib', 'drivers');
  BootPartitionDirectories: array[0..1] of PChar = ('FreePascalOS', 'logs');
  RecordName = 'last-start';

var
  Lock: TMutex;
  LockReady: Boolean;
  RecordFile: POpenFile;
  RecordPath: array[0..PathCapacity - 1] of Char;
  { What the record says now, so the same is not written twice. }
  Current: array[0..RecordBytes - 1] of Char;

procedure Say(Text: PChar; Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Text);
  if Detail <> nil then
    DebugWrite(Detail);
  DebugWriteLine('');
  DebugEndMessage;
end;

function LastKnownGoodDisables: Boolean;
var
  Value: array[0..15] of Char;
begin
  if GetKernelOptionValue(OptionName, @Value[0], SizeOf(Value)) then
    Result := TextIsEqual(@Value[0], 'on') or TextIsEqual(@Value[0], '1') or TextIsEqual(@Value[0], 'yes')
  else
    Result := KernelOptionIsSet(OptionName);
end;

function LastKnownGoodPath: PChar;
begin
  Result := @RecordPath[0];
end;

{ The live medium's EFI system partition (Io.LiveMedium lets it past
  the memory overlay); False if there is none. }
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

{ The record's path, its folders made; False if there is nowhere to
  keep it. }
function PreparePath: Boolean;
var
  VolumeName: array[0..VolumeNameLength - 1] of Char;
  OnRamDisk: Boolean;
  Volume: PVolume;
  OnBootPartition: Boolean;
  Index: Integer;
  Count: Integer;
begin
  Result := False;
  RecordPath[0] := #0;
  if not LocateSystemVolume(@VolumeName[0], OnRamDisk) then
    Exit;
  if OnRamDisk then
  begin
    Say('last known good: none kept, the system volume is the RAM disk', nil);
    Exit;
  end;
  Volume := FindVolumeByName(@VolumeName[0]);
  OnBootPartition := (Volume <> nil) and BlockDeviceIsLiveMedium(Volume^.Device);
  if OnBootPartition and not FindLiveBootVolume(@VolumeName[0]) then
  begin
    Say('last known good: none kept, the live system''s volume writes to memory', nil);
    Exit;
  end;
  RecordPath[0] := '/';
  CopyText(@RecordPath[1], @VolumeName[0], PathCapacity - 1);
  if OnBootPartition then
    Count := Length(BootPartitionDirectories)
  else
    Count := Length(SystemDirectories);
  for Index := 0 to Count - 1 do
  begin
    AppendText(@RecordPath[0], PathCapacity, '/');
    if OnBootPartition then
      AppendText(@RecordPath[0], PathCapacity, BootPartitionDirectories[Index])
    else
      AppendText(@RecordPath[0], PathCapacity, SystemDirectories[Index]);
    CreateDirectory(@RecordPath[0]);
  end;
  AppendText(@RecordPath[0], PathCapacity, '/' + RecordName);
  Result := True;
end;

{ Writes Text, padded with spaces, at the record's start and waits until
  it is on the disk (the lock held). }
procedure WriteRecord(Text: PChar);
var
  Buffer: array[0..RecordBytes - 1] of Char;
  Written: QWord;
begin
  if RecordFile = nil then
    Exit;
  FillMemory(@Buffer[0], RecordBytes, Ord(' '));
  CopyMemory(@Buffer[0], Text, TextLength(Text));
  Buffer[RecordBytes - 1] := #10;
  if MemoryIsEqual(@Buffer[0], @Current[0], RecordBytes) then
    Exit;
  if (WriteToFileAtPosition(RecordFile, 0, @Buffer[0], RecordBytes, Written) <> StatusSuccess) or
     (Written <> RecordBytes) or (SyncFile(RecordFile, True) <> StatusSuccess) then
  begin
    Say('last known good: the record could not be written, ', @RecordPath[0]);
    CloseFile(RecordFile);
    RecordFile := nil;
    Exit;
  end;
  CopyMemory(@Current[0], @Buffer[0], RecordBytes);
end;

{ The module "starting NAME" in Contents names, into Name. }
procedure ParseRecord(Contents: PChar; Size: QWord; Name: PChar; Capacity: PtrUInt);
var
  Index: PtrUInt;
  Length: PtrUInt;
begin
  Name[0] := #0;
  Length := TextLength(StartingWord);
  if (Size <= Length) or not MemoryIsEqual(Contents, StartingWord, Length) then
    Exit;
  Index := 0;
  while (Length + Index < Size) and (Index + 1 < Capacity) and
        (Contents[Length + Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.']) do
  begin
    Name[Index] := Contents[Length + Index];
    Inc(Index);
  end;
  Name[Index] := #0;
end;

procedure OpenLastKnownGood(Name: PChar; Capacity: PtrUInt);
var
  Contents: array[0..RecordBytes] of Char;
  Got: QWord;
begin
  Name[0] := #0;
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
  AcquireMutex(Lock);
  if (RecordFile = nil) and PreparePath then
  begin
    if OpenFile(@RecordPath[0], OpenForReading or OpenForWriting or OpenCreate, RecordFile) <> StatusSuccess then
    begin
      RecordFile := nil;
      Say('last known good: cannot make ', @RecordPath[0]);
    end
    else
    begin
      FillMemory(@Contents[0], SizeOf(Contents), 0);
      if (ReadFromFileAtPosition(RecordFile, 0, @Contents[0], RecordBytes, Got) = StatusSuccess) and (Got > 0) then
      begin
        ParseRecord(@Contents[0], Got, Name, Capacity);
        CopyMemory(@Current[0], @Contents[0], Got);
      end;
      WriteRecord(SettledWord);
    end;
  end;
  ReleaseMutex(Lock);
end;

procedure RecordModuleStarting(Name: PChar);
var
  Text: array[0..RecordBytes - 1] of Char;
begin
  if not LockReady or (Name = nil) then
    Exit;
  CopyText(@Text[0], StartingWord, SizeOf(Text));
  AppendText(@Text[0], RecordBytes - 1, Name);
  AcquireMutex(Lock);
  WriteRecord(@Text[0]);
  ReleaseMutex(Lock);
end;

procedure RecordModulesSettled;
begin
  if not LockReady then
    Exit;
  AcquireMutex(Lock);
  WriteRecord(SettledWord);
  ReleaseMutex(Lock);
end;

end.
