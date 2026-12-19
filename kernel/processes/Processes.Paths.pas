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
  Paths as user programs see them.

  The kernel's file namespace has the mounted volumes at its root
  (/disk1p2/...). User programs instead see a Unix style tree: "/" is the
  root of the system volume (the one holding /bin and /lib), and every
  volume is also reachable as /volumes/<name>. Relative paths start at the
  process's current directory.

  The system volume is the one named by the kernel option "root=", else
  the one on the GPT partition whose unique GUID the option
  "rootpartition=" gives (what an installed system's boot volume says:
  Io.PartitionGuids), else the first volume labelled FPOSROOT, preferring
  one on the RAM disk (a network boot's system image, Drivers.RamDisk) to
  those on disks. A rootpartition= naming no volume is reported and the
  label decides.

  A process may have its own root directory (chroot): its paths are then
  taken relative to that directory, and ".." never leads above it.
  Symbolic links with absolute targets are resolved by the file system and
  still start at the volume's root.
}
unit Processes.Paths;

{$mode objfpc}
{$pointermath on}

interface

uses
  Processes.Process;

const
  SystemVolumeLabel = 'FPOSROOT';
  VolumesDirectoryName = 'volumes';

{ Picks the system volume. Returns False if there is none. }
function SelectSystemVolume: Boolean;
function SystemVolumeName: PChar;
{ The label of the volume looked for: the live volume's (FPOSLIVE) on a
  live system, else FPOSROOT. For the messages of the wait for it. }
function WantedSystemVolumeLabel: PChar;
{ Finds the volume SelectSystemVolume would pick without picking it:
  its name into Name (VolumeNameLength characters), and whether it lies
  on the RAM disk. For those that must not change the choice (the boot
  log, which looks before the first program starts). }
function LocateSystemVolume(Name: PChar; out OnRamDisk: Boolean): Boolean;

{ Turns a user path (absolute or relative to Process's current directory)
  into a normalized absolute user path, resolving "." and "..".
  Returns 0 or an Abi error code. }
function NormalizeUserPath(Process: PProcess; UserPath: PChar; Normalized: PChar;
  Capacity: PtrUInt): LongInt;

{ Turns a user path into the kernel's form, ready for the VFS. }
function TranslateUserPath(Process: PProcess; UserPath: PChar; KernelPath: PChar;
  Capacity: PtrUInt): LongInt;

{ The user path as seen from the real root, taking the process's root
  directory into account. }
function UnrootedUserPath(Process: PProcess; UserPath: PChar; Unrooted: PChar;
  Capacity: PtrUInt): LongInt;

{ The kernel path of a file in the system volume, e.g. "/lib/libsystem.so". }
procedure SystemVolumePath(SystemRelativePath: PChar; KernelPath: PChar; Capacity: PtrUInt);
{ A kernel path as Process names it: on the system volume the path
  from its root, elsewhere under /volumes, and inside the process's root
  directory relative to it. ErrorNotFound if the process cannot reach
  it (outside its root directory). }
function ProcessViewOfKernelPath(Process: PProcess; KernelPath: PChar; UserPath: PChar;
  Capacity: PtrUInt): LongInt;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Options,
  FileSystem.Types,
  FileSystem.Volumes,
  Io.PartitionGuids,
  Io.LiveMedium,
  Debug.Output,
  Drivers.RamDisk;

const
  MaximumComponents = 128;

var
  SystemVolume: array[0..VolumeNameLength - 1] of Char;

function FindSystemVolume: Boolean; forward;

var
  RootPartitionProblemReported: Boolean;

procedure ReportRootPartitionProblem(Problem, GuidText: PChar);
begin
  if RootPartitionProblemReported then
    Exit;
  RootPartitionProblemReported := True;
  DebugWriteTag('paths');
  DebugWrite(Problem);
  DebugWrite(GuidText);
  DebugWriteLine('; the system volume is the one labelled ' + SystemVolumeLabel);
end;

function SelectSystemVolume: Boolean;
begin
  Result := FindSystemVolume;
  if Result then
    SetSystemVolume(FindVolumeByName(@SystemVolume[0]));
end;

{ The volume on the partition rootpartition= names; nil when the option
  is not given or names none (said once). }
function VolumeOnRootPartition: PVolume;
const
  GuidTextCapacity = 40;
var
  GuidText: array[0..GuidTextCapacity - 1] of Char;
  Guid: TPartitionGuidBytes;
  Index: Integer;
  Volume: PVolume;
begin
  Result := nil;
  if not GetKernelOptionValue('rootpartition', @GuidText[0], GuidTextCapacity) then
    Exit;
  if not ParsePartitionGuidText(@GuidText[0], Guid) then
  begin
    ReportRootPartitionProblem('rootpartition= is not a partition GUID: ', @GuidText[0]);
    Exit;
  end;
  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if DeviceHasPartitionGuid(Volume^.Device, Guid) then
      Exit(Volume);
  end;
  ReportRootPartitionProblem('no volume on the partition rootpartition= names: ', @GuidText[0]);
end;

function LocateSystemVolume(Name: PChar; out OnRamDisk: Boolean): Boolean;
var
  RequestedName: array[0..VolumeNameLength - 1] of Char;
  Index: Integer;
  Volume: PVolume;
begin
  OnRamDisk := False;
  Name[0] := #0;
  if GetKernelOptionValue('root', @RequestedName[0], VolumeNameLength) then
  begin
    Volume := FindVolumeByName(@RequestedName[0]);
    if Volume <> nil then
    begin
      CopyText(Name, @RequestedName[0], VolumeNameLength);
      OnRamDisk := IsRamDiskDevice(Volume^.Device);
      Exit(True);
    end;
  end;

  { A live system runs from its own volume (Io.LiveMedium). }
  if LiveModeEnabled then
    for Index := 0 to VolumeCount - 1 do
    begin
      Volume := VolumeAt(Index);
      if TextIsEqual(@Volume^.VolumeLabel[0], LiveVolumeLabel) then
      begin
        CopyText(Name, @Volume^.Name[0], VolumeNameLength);
        Exit(True);
      end;
    end;

  Volume := VolumeOnRootPartition;
  if Volume <> nil then
  begin
    CopyText(Name, @Volume^.Name[0], VolumeNameLength);
    OnRamDisk := IsRamDiskDevice(Volume^.Device);
    Exit(True);
  end;

  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if TextIsEqual(@Volume^.VolumeLabel[0], SystemVolumeLabel) and IsRamDiskDevice(Volume^.Device) then
    begin
      CopyText(Name, @Volume^.Name[0], VolumeNameLength);
      OnRamDisk := True;
      Exit(True);
    end;
  end;

  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if TextIsEqual(@Volume^.VolumeLabel[0], SystemVolumeLabel) then
    begin
      CopyText(Name, @Volume^.Name[0], VolumeNameLength);
      Exit(True);
    end;
  end;
  Result := False;
end;

function FindSystemVolume: Boolean;
var
  Name: array[0..VolumeNameLength - 1] of Char;
  OnRamDisk: Boolean;
begin
  SystemVolume[0] := #0;
  Result := LocateSystemVolume(@Name[0], OnRamDisk);
  if Result then
    CopyText(@SystemVolume[0], @Name[0], VolumeNameLength);
end;

function WantedSystemVolumeLabel: PChar;
begin
  if LiveModeEnabled then
    Result := LiveVolumeLabel
  else
    Result := SystemVolumeLabel;
end;

function SystemVolumeName: PChar;
begin
  Result := @SystemVolume[0];
end;

procedure AppendText(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  CopyText(Destination + Length, Text, Capacity - Length);
end;

function NormalizeUserPath(Process: PProcess; UserPath: PChar; Normalized: PChar;
  Capacity: PtrUInt): LongInt;
var
  Combined: PChar;
  Components: array[0..MaximumComponents - 1] of PChar;
  ComponentCount: Integer;
  Position: PtrUInt;
  Start: PChar;
  Index: Integer;
  Needed: PtrUInt;
begin
  if (UserPath = nil) or (UserPath^ = #0) then
    Exit(ErrorNotFound);
  Combined := PChar(AllocateKernelMemory(2 * ProcessPathCapacity));
  if Combined = nil then
    Exit(ErrorOutOfMemory);

  Combined[0] := #0;
  if UserPath^ <> '/' then
  begin
    AppendText(Combined, 2 * ProcessPathCapacity, @Process^.CurrentDirectory[0]);
    AppendText(Combined, 2 * ProcessPathCapacity, '/');
  end;
  if TextLength(Combined) + TextLength(UserPath) >= 2 * ProcessPathCapacity then
  begin
    FreeKernelMemory(Combined);
    Exit(ErrorNameTooLong);
  end;
  AppendText(Combined, 2 * ProcessPathCapacity, UserPath);

  { Split in place at '/', dropping "." and resolving "..". }
  ComponentCount := 0;
  Position := 0;
  Result := ErrorNone;
  while Combined[Position] <> #0 do
  begin
    while Combined[Position] = '/' do
    begin
      Combined[Position] := #0;
      Inc(Position);
    end;
    if Combined[Position] = #0 then
      Break;
    Start := @Combined[Position];
    while (Combined[Position] <> '/') and (Combined[Position] <> #0) do
      Inc(Position);
    if Combined[Position] = '/' then
    begin
      Combined[Position] := #0;
      Inc(Position);
    end;

    if TextIsEqual(Start, '.') then
      Continue;
    if TextIsEqual(Start, '..') then
    begin
      if ComponentCount > 0 then
        Dec(ComponentCount);
      Continue;
    end;
    if ComponentCount >= MaximumComponents then
    begin
      Result := ErrorNameTooLong;
      Break;
    end;
    Components[ComponentCount] := Start;
    Inc(ComponentCount);
  end;

  if Result = ErrorNone then
  begin
    { The length is counted first: a path that fills the buffer exactly
      (Capacity - 1 bytes and the terminator) fits, a longer one is
      refused rather than cut. }
    Needed := 1;
    for Index := 0 to ComponentCount - 1 do
      Inc(Needed, 1 + TextLength(Components[Index]));
    if ComponentCount > 0 then
      Dec(Needed);
    if Needed + 1 > Capacity then
      Result := ErrorNameTooLong
    else
    begin
      Normalized[0] := #0;
      for Index := 0 to ComponentCount - 1 do
      begin
        AppendText(Normalized, Capacity, '/');
        AppendText(Normalized, Capacity, Components[Index]);
      end;
      if ComponentCount = 0 then
        CopyText(Normalized, '/', Capacity);
    end;
  end;
  FreeKernelMemory(Combined);
end;

function UnrootedUserPath(Process: PProcess; UserPath: PChar; Unrooted: PChar;
  Capacity: PtrUInt): LongInt;
var
  Normalized: array[0..ProcessPathCapacity - 1] of Char;
begin
  Result := NormalizeUserPath(Process, UserPath, @Normalized[0], ProcessPathCapacity);
  if Result <> ErrorNone then
    Exit;
  if TextIsEqual(@Process^.RootDirectory[0], '/') then
  begin
    CopyText(Unrooted, @Normalized[0], Capacity);
    Exit;
  end;
  if TextLength(@Process^.RootDirectory[0]) + TextLength(@Normalized[0]) + 1 > Capacity then
    Exit(ErrorNameTooLong);
  CopyText(Unrooted, @Process^.RootDirectory[0], Capacity);
  if not TextIsEqual(@Normalized[0], '/') then
    AppendText(Unrooted, Capacity, @Normalized[0]);
end;

function TranslateUserPath(Process: PProcess; UserPath: PChar; KernelPath: PChar;
  Capacity: PtrUInt): LongInt;
var
  Normalized: array[0..ProcessPathCapacity - 1] of Char;
  PrefixLength: PtrUInt;
begin
  Result := UnrootedUserPath(Process, UserPath, @Normalized[0], ProcessPathCapacity);
  if Result <> ErrorNone then
    Exit;

  { "/volumes" and "/volumes/<name>/..." lead into the kernel namespace. }
  PrefixLength := TextLength('/' + VolumesDirectoryName);
  if MemoryIsEqual(@Normalized[0], PChar('/' + VolumesDirectoryName), PrefixLength) and
     ((Normalized[PrefixLength] = #0) or (Normalized[PrefixLength] = '/')) then
  begin
    if Normalized[PrefixLength] = #0 then
      CopyText(KernelPath, '/', Capacity)
    else
      CopyText(KernelPath, @Normalized[PrefixLength], Capacity);
    Exit(ErrorNone);
  end;

  if SystemVolume[0] = #0 then
    Exit(ErrorNotFound);
  if 1 + TextLength(@SystemVolume[0]) + TextLength(@Normalized[0]) + 1 > Capacity then
    Exit(ErrorNameTooLong);
  KernelPath[0] := #0;
  AppendText(KernelPath, Capacity, '/');
  AppendText(KernelPath, Capacity, @SystemVolume[0]);
  if not TextIsEqual(@Normalized[0], '/') then
    AppendText(KernelPath, Capacity, @Normalized[0]);
end;

function ProcessViewOfKernelPath(Process: PProcess; KernelPath: PChar; UserPath: PChar;
  Capacity: PtrUInt): LongInt;
var
  Unrooted: array[0..ProcessPathCapacity - 1] of Char;
  VolumeLength, RootLength: PtrUInt;
begin
  Result := ErrorNone;
  Unrooted[0] := #0;
  VolumeLength := TextLength(@SystemVolume[0]);
  if (SystemVolume[0] <> #0) and (KernelPath[0] = '/') and
     MemoryIsEqual(@KernelPath[1], @SystemVolume[0], VolumeLength) and
     ((KernelPath[VolumeLength + 1] = #0) or (KernelPath[VolumeLength + 1] = '/')) then
  begin
    if KernelPath[VolumeLength + 1] = #0 then
      AppendText(@Unrooted[0], ProcessPathCapacity, '/')
    else
      AppendText(@Unrooted[0], ProcessPathCapacity, @KernelPath[VolumeLength + 1]);
  end
  else
  begin
    AppendText(@Unrooted[0], ProcessPathCapacity, '/' + VolumesDirectoryName);
    AppendText(@Unrooted[0], ProcessPathCapacity, KernelPath);
  end;
  if TextIsEqual(@Process^.RootDirectory[0], '/') then
    CopyText(UserPath, @Unrooted[0], Capacity)
  else
  begin
    RootLength := TextLength(@Process^.RootDirectory[0]);
    if not MemoryIsEqual(@Unrooted[0], @Process^.RootDirectory[0], RootLength) or
       ((Unrooted[RootLength] <> '/') and (Unrooted[RootLength] <> #0)) then
      Exit(ErrorNotFound);
    if Unrooted[RootLength] = #0 then
      CopyText(UserPath, '/', Capacity)
    else
      CopyText(UserPath, @Unrooted[RootLength], Capacity);
  end;
  if TextLength(UserPath) + 1 >= Capacity then
    Result := ErrorNameTooLong;
end;

procedure SystemVolumePath(SystemRelativePath: PChar; KernelPath: PChar; Capacity: PtrUInt);
begin
  KernelPath[0] := #0;
  AppendText(KernelPath, Capacity, '/');
  AppendText(KernelPath, Capacity, @SystemVolume[0]);
  AppendText(KernelPath, Capacity, SystemRelativePath);
end;

end.
