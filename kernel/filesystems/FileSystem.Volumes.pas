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
  File system drivers and mounted volumes.

  Drivers register themselves here. At startup MountAllVolumes offers
  every block device to each driver in turn; the first one whose Probe
  accepts the device mounts it. A whole disk is only considered when it
  has no partitions (a "superfloppy" without a partition table).

  Each volume appears in the file namespace as a directory under the
  root, named after its block device: /disk1p2, /disk0p1 and so on.
  Memory volumes (tmpfs, FileSystem.Memory) have no device and are
  named tmpfs1, tmpfs2, ... (MountMemoryVolume). The system volume is
  also found by the name "system" (an alias that is not listed), so
  /system is a stable path for it whatever its disk is called. A volume
  may further be mounted on a directory of another (FileSystem.Mounts).

  Disks plugged in later (USB disks) are mounted the same way by
  MountVolumesOfDisk (Io.DiskArrival), and their volumes taken away by
  RemoveVolumesOfDisk when they are unplugged: off the list, marked gone
  (FileSystem.Files: operations on them fail from then on), and
  watchers told (FileSystem.Watches). A gone volume's record is never
  freed: open files, named pipes and image sections may still name it,
  and none of them must ever mistake a later volume for it.

  A volume is mounted read-write when its driver implements the write
  routines, its device accepts writes, the driver did not ask for
  read-only (for example because of unknown on-disk features), the
  kernel option "read-only-volumes" is not set, the mount options
  (FileSystem.MountOptions) do not say "ro" and, for a format read-only
  by default (NTFS), the write policy allows writing it
  (FileSystem.WritePolicy). Without that such a volume is held
  read-only: an explicit "rw" is refused, and allowing writing later
  (SetFileSystemWritePolicy) remounts it writable.

  Unmounted volumes leave the list (FileSystem.Mounts.UnmountVolume);
  one whose files are still open lingers until they are closed, and
  its device cannot be mounted again meanwhile.
}
unit FileSystem.Volumes;

{$mode objfpc}

interface

uses
  Io.BlockDevice,
  FileSystem.MountOptions,
  FileSystem.Types;

const
  MaximumFileSystemDrivers = 8;
  MaximumVolumes = 32;
  { The name the system volume is also found by. }
  SystemVolumeAlias = 'system';

procedure InitializeFileSystems;
procedure RegisterFileSystemDriver(Driver: PFileSystemDriver);

procedure MountAllVolumes;

{ Tries every driver on Device. Returns the new volume or nil. }
function MountVolume(Device: PBlockDevice): PVolume;
{ The same with mount options (read-only, noexec, owners, ...). }
function MountVolumeWithOptions(Device: PBlockDevice; const Options: TMountOptions): PVolume;
{ The same, saying why nothing was mounted (StatusReadOnly: writing was
  asked for, on a format the write policy keeps read-only). }
function MountVolumeReporting(Device: PBlockDevice; const Options: TMountOptions;
  out Status: TFileSystemStatus): PVolume;
{ A new memory volume (tmpfs) with Options (size=, mode=, ...); nil if
  memory ran out or the list is full. }
function MountMemoryVolume(const Options: TMountOptions): PVolume;
{ A new volume of a driver without a block device (a shared folder's:
  FileSystem.NineP, FileSystem.Fuse), named NamePrefix and a number
  (9p1, virtiofs1, ...). MountData is in Volume^.DriverData when the
  driver's Mount runs, which replaces it. nil (with the driver's
  Status) if it would not mount or the list is full. }
function MountVirtualVolume(Driver: PFileSystemDriver; NamePrefix: PChar; const Options: TMountOptions;
  MountData: Pointer; out Status: TFileSystemStatus): PVolume;
{ Applies new options to a mounted volume: noexec, nosuid, discard and
  the owners of formats without them at once; "ro" writes the volume
  back and makes it read-only. A read-only volume stays read-only
  (unmount and mount it again), which Options^.ReadOnly then says. }
procedure ChangeVolumeOptions(Volume: PVolume; var Options: TMountOptions);
{ Remounting: Options applied as ChangeVolumeOptions does, read-only
  switched either way. Read-only is refused (StatusInUse) while files
  are open for writing on the volume, and the volume is written back
  and flushed first; writable only for a volume the driver and device
  can write (StatusReadOnly) whose driver readies it again
  (PrepareForWriting; virtual volumes need nothing; otherwise
  StatusUnsupported). }
function RemountVolume(Volume: PVolume; var Options: TMountOptions): TFileSystemStatus;

{ Sets whether the format whose driver is called Name may be written
  (FileSystem.WritePolicy); allowing it remounts the volumes held
  read-only for it writable. StatusNotFound if no driver read-only by
  default has that name. }
function SetFileSystemWritePolicy(Name: PChar; Allowed: Boolean): TFileSystemStatus;

{ Takes Volume off the list; False if it was not on it. }
function RemoveVolumeFromList(Volume: PVolume): Boolean;
{ Keeps an unmounted volume whose files are still open in mind, so its
  device is not mounted twice. }
procedure RememberLingeringVolume(Volume: PVolume);
{ The volume on the list that lives on Device, or nil. }
function FindVolumeByDevice(Device: PBlockDevice): PVolume;
{ True if an unmounted volume of Device still has files open. }
function DeviceHasLingeringVolume(Device: PBlockDevice): Boolean;

{ The system volume (Processes.Paths picks it), or nil. }
procedure SetSystemVolume(Volume: PVolume);
function SystemVolume: PVolume;

{ Mounts the volumes of a disk that arrived after startup: every
  partition, or the whole disk if it has none. Returns how many. }
function MountVolumesOfDisk(Disk: PBlockDevice): Integer;
{ Takes away every volume on Disk and its partitions (the disk is
  gone). }
procedure RemoveVolumesOfDisk(Disk: PBlockDevice);

function VolumeCount: Integer;
function VolumeAt(Index: Integer): PVolume;
function FindVolumeByName(Name: PChar): PVolume;

{ Waits up to TimeoutMilliseconds for a volume to be mounted; True if
  one was meanwhile. For whoever waits for a volume that is not there
  yet (the system volume on a USB disk). It wakes one waiter: with more
  than one, the others should wait for short times and look again. }
function WaitForVolumeArrival(TimeoutMilliseconds: QWord): Boolean;

implementation

uses
  Runtime.Text,
  Runtime.LinkedList,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.SharedLocks,
  Kernel.Options,
  FileSystem.Files,
  FileSystem.Mounts,
  FileSystem.Watches,
  Io.BlockCache,
  Io.LiveMedium,
  FileSystem.Fat,
  FileSystem.ExFat,
  FileSystem.Ext,
  FileSystem.Ntfs,
  FileSystem.HfsPlus,
  FileSystem.Apfs,
  FileSystem.WritePolicy,
  FileSystem.Discards,
  FileSystem.Memory,
  FileSystem.TransportChannels,
  Debug.Output;

var
  Drivers: array[0..MaximumFileSystemDrivers - 1] of PFileSystemDriver;
  DriverCount: Integer;
  Volumes: array[0..MaximumVolumes - 1] of PVolume;
  MountedVolumeCount: Integer;
  { Held shared to look volumes up (every path does), exclusively to
    change the list. }
  VolumeListLock: TSharedLock;
  { The last number given to a volume (TVolume.Number); volumes are
    mounted at boot and by the disk arrival thread, so it is counted
    atomically. }
  LastVolumeNumber: Int64;
  { The last number in a memory volume's name (tmpfs1, ...). }
  LastMemoryVolumeNumber: Int64;
  { The same for other volumes without a device (9p1, virtiofs1, ...). }
  LastVirtualVolumeNumber: Int64;
  TheSystemVolume: PVolume;
  { Signaled when a volume is listed (WaitForVolumeArrival). }
  VolumeArrived: TEvent;
  LingeringVolumes: array[0..MaximumVolumes - 1] of PVolume;

procedure RegisterFileSystemDriver(Driver: PFileSystemDriver);
begin
  if DriverCount < MaximumFileSystemDrivers then
  begin
    Drivers[DriverCount] := Driver;
    Inc(DriverCount);
  end;
end;

procedure InitializeFileSystems;
begin
  DriverCount := 0;
  MountedVolumeCount := 0;
  InitializeSharedLock(VolumeListLock);
  InitializeEvent(VolumeArrived, EventKindSynchronization, False);
  InitializeBlockCache;
  InitializeVolumeDiscards;
  InitializeMounts;
  InitializeWritePolicy;
  InitializeTransportChannels;

  RegisterFileSystemDriver(FatFileSystemDriver);
  RegisterFileSystemDriver(ExFatFileSystemDriver);
  RegisterFileSystemDriver(ExtFileSystemDriver);
  RegisterFileSystemDriver(NtfsFileSystemDriver);
  RegisterFileSystemDriver(HfsPlusFileSystemDriver);
  RegisterFileSystemDriver(ApfsFileSystemDriver);
end;

procedure ReportMountedVolume(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': ');
  DebugWrite(@Volume^.TypeName[0]);
  if Volume^.VolumeLabel[0] <> #0 then
  begin
    DebugWrite(' "');
    DebugWrite(@Volume^.VolumeLabel[0]);
    DebugWrite('"');
  end;
  if Volume^.TotalBytes <> 0 then
  begin
    DebugWrite(', ');
    DebugWriteSize(Volume^.TotalBytes);
  end;
  if Volume^.IsReadOnly then
    DebugWrite(', mounted read-only at /')
  else
    DebugWrite(', mounted read-write at /');
  DebugWriteLine(@Volume^.Name[0]);
  if Volume^.UsedBackupBootSector then
  begin
    DebugWriteTag('fs');
    DebugWrite(@Volume^.Name[0]);
    if Volume^.IsReadOnly then
      DebugWriteLine(': the main boot sector is damaged; mounted from the backup copy (read-only: not repaired)')
    else
      DebugWriteLine(': the main boot sector is damaged; mounted from the backup copy, which was written over it');
  end;
  DebugEndMessage;
end;

procedure ReportMountFailure(Device: PBlockDevice; Driver: PFileSystemDriver;
  Status: TFileSystemStatus);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(': looks like ');
  DebugWrite(Driver^.Name);
  DebugWrite(' but could not be mounted (');
  DebugWrite(FileSystemStatusText(Status));
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ A fresh volume record for Driver. }
function NewVolume(Driver: PFileSystemDriver; Device: PBlockDevice; const Options: TMountOptions): PVolume;
begin
  Result := PVolume(AllocateZeroedKernelMemory(SizeOf(TVolume)));
  if Result = nil then
    Exit;
  Result^.Device := Device;
  Result^.Driver := Driver;
  Result^.Options := Options;
  Result^.CanWrite := DriverSupportsWriting(Driver) and
    ((Device = nil) or not BlockDeviceIsReadOnly(Device)) and not KernelOptionIsSet('read-only-volumes');
  Result^.IsReadOnly := not Result^.CanWrite or Options.ReadOnly;
  { Held read-only by the write policy: as if mounted "ro", so that the
    driver mounts it read-only and it can be made writable later. }
  if not Result^.IsReadOnly and not WritingAllowed(Driver) then
  begin
    Result^.IsReadOnly := True;
    Result^.Options.ReadOnly := True;
    Result^.HeldReadOnlyByPolicy := True;
  end;
  InitializeMutex(Result^.Lock);
  InitializeListHead(Result^.NodeCache);
  Result^.Number := LongWord(AtomicIncrement(LastVolumeNumber));
end;

{ Puts a volume the driver mounted on the list and tells everyone. }
function ListVolume(Volume: PVolume): PVolume;
var
  Listed: Boolean;
begin
  { A driver that chose read-only cannot be made writable later. }
  if Volume^.IsReadOnly and not Volume^.Options.ReadOnly then
    Volume^.CanWrite := False;
  Volume^.Options.ReadOnly := Volume^.IsReadOnly;
  Volume^.HasBeenWritable := not Volume^.IsReadOnly;
  RegisterRootNode(Volume);
  AttachVolumeDiscards(Volume);

  AcquireSharedLockExclusive(VolumeListLock);
  Listed := MountedVolumeCount < MaximumVolumes;
  if Listed then
  begin
    Volumes[MountedVolumeCount] := Volume;
    Inc(MountedVolumeCount);
  end;
  ReleaseSharedLock(VolumeListLock);

  ReportMountedVolume(Volume);
  ReportVolumeArrival(Volume);
  if Listed then
    SignalEvent(VolumeArrived);
  Result := Volume;
end;

function WaitForVolumeArrival(TimeoutMilliseconds: QWord): Boolean;
begin
  Result := WaitForEventWithOptions(VolumeArrived, TimeoutMilliseconds, False) = WaitSignaled;
end;

procedure ReportWritingRefused(Device: PBlockDevice; Driver: PFileSystemDriver);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(': ');
  DebugWrite(Driver^.Name);
  DebugWrite(' is mounted read-only unless writing it is allowed (setting FileSystems/');
  DebugWrite(Driver^.Name);
  DebugWriteLine('/AllowWrite, or the kernel option fswrite=)');
  DebugEndMessage;
end;

function MountVolumeReporting(Device: PBlockDevice; const Options: TMountOptions;
  out Status: TFileSystemStatus): PVolume;
var
  DriverIndex: Integer;
  Driver: PFileSystemDriver;
  Volume: PVolume;
begin
  Result := nil;
  Status := StatusUnsupported;
  for DriverIndex := 0 to DriverCount - 1 do
  begin
    Driver := Drivers[DriverIndex];
    if Driver^.IsVirtual or not Driver^.Probe(Device) then
      Continue;
    if Options.ReadWriteRequested and not Options.ReadOnly and not WritingAllowed(Driver) then
    begin
      ReportWritingRefused(Device, Driver);
      Status := StatusReadOnly;
      Exit;
    end;

    Volume := NewVolume(Driver, Device, Options);
    if Volume = nil then
    begin
      Status := StatusOutOfMemory;
      Exit;
    end;
    CopyText(@Volume^.Name[0], @Device^.Name[0], VolumeNameLength);

    Status := Driver^.Mount(Volume);
    if Status <> StatusSuccess then
    begin
      ReportMountFailure(Device, Driver, Status);
      FreeKernelMemory(Volume);
      Continue;
    end;
    Exit(ListVolume(Volume));
  end;
end;

function MountVolumeWithOptions(Device: PBlockDevice; const Options: TMountOptions): PVolume;
var
  Status: TFileSystemStatus;
begin
  Result := MountVolumeReporting(Device, Options, Status);
end;

function MountVolume(Device: PBlockDevice): PVolume;
var
  Options: TMountOptions;
begin
  SetDefaultMountOptions(Options);
  Result := MountVolumeWithOptions(Device, Options);
end;

procedure AppendNumber(Text: PChar; Capacity: Integer; Value: QWord);
var
  Digits: array[0..23] of Char;
  Count: Integer;
  Length: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  Length := TextLength(Text);
  while (Count > 0) and (Length + 1 < Capacity) do
  begin
    Dec(Count);
    Text[Length] := Digits[Count];
    Inc(Length);
  end;
  Text[Length] := #0;
end;

function MountMemoryVolume(const Options: TMountOptions): PVolume;
var
  Volume: PVolume;
  Status: TFileSystemStatus;
begin
  Result := nil;
  Volume := NewVolume(MemoryFileSystemDriver, nil, Options);
  if Volume = nil then
    Exit;
  CopyText(@Volume^.Name[0], 'tmpfs', VolumeNameLength);
  AppendNumber(@Volume^.Name[0], VolumeNameLength, QWord(AtomicIncrement(LastMemoryVolumeNumber)));
  Status := Volume^.Driver^.Mount(Volume);
  if Status <> StatusSuccess then
  begin
    FreeKernelMemory(Volume);
    Exit;
  end;
  Result := ListVolume(Volume);
end;

function MountVirtualVolume(Driver: PFileSystemDriver; NamePrefix: PChar; const Options: TMountOptions;
  MountData: Pointer; out Status: TFileSystemStatus): PVolume;
var
  Volume: PVolume;
begin
  Result := nil;
  Status := StatusOutOfMemory;
  Volume := NewVolume(Driver, nil, Options);
  if Volume = nil then
    Exit;
  CopyText(@Volume^.Name[0], NamePrefix, VolumeNameLength);
  AppendNumber(@Volume^.Name[0], VolumeNameLength, QWord(AtomicIncrement(LastVirtualVolumeNumber)));
  Volume^.DriverData := MountData;
  Status := Volume^.Driver^.Mount(Volume);
  if Status <> StatusSuccess then
  begin
    FreeKernelMemory(Volume);
    Exit;
  end;
  Result := ListVolume(Volume);
end;

procedure ChangeVolumeOptions(Volume: PVolume; var Options: TMountOptions);
var
  BecomesReadOnly: Boolean;
begin
  AcquireMutex(Volume^.Lock);
  { Written back in the same hold of the lock that makes it read-only:
    a change made in between would otherwise never reach the driver's
    on-disk summaries (free counts, the clean mark). }
  BecomesReadOnly := Options.ReadOnly and not Volume^.IsReadOnly;
  if BecomesReadOnly and not Volume^.IsGone and Assigned(Volume^.Driver^.Sync) then
    Volume^.Driver^.Sync(Volume);
  if Options.ReadOnly then
    Volume^.IsReadOnly := True;
  Options.ReadOnly := Volume^.IsReadOnly;
  { What a memory volume was made with stays. }
  Options.SizeLimitBytes := Volume^.Options.SizeLimitBytes;
  Options.SizePercent := Volume^.Options.SizePercent;
  Options.RootMode := Volume^.Options.RootMode;
  Volume^.Options := Options;
  if Volume^.Driver^.HasNoOwners then
    RemapOwnerlessNodes(Volume);
  ReleaseMutex(Volume^.Lock);
  if BecomesReadOnly and (Volume^.Device <> nil) then
    FlushCachedDevice(Volume^.Device);
end;

procedure ReportRemount(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  if Volume^.IsReadOnly then
    DebugWriteLine(': remounted read-only')
  else
    DebugWriteLine(': remounted writable');
  DebugEndMessage;
end;

function RemountVolume(Volume: PVolume; var Options: TMountOptions): TFileSystemStatus;
var
  BecomesReadOnly: Boolean;
  BecomesWritable: Boolean;
begin
  AcquireMutex(Volume^.Lock);
  if Volume^.IsGone then
  begin
    ReleaseMutex(Volume^.Lock);
    Exit(StatusVolumeGone);
  end;
  BecomesReadOnly := Options.ReadOnly and not Volume^.IsReadOnly;
  BecomesWritable := not Options.ReadOnly and Volume^.IsReadOnly;
  Result := StatusSuccess;
  if BecomesReadOnly and (Volume^.OpenWriters > 0) then
    Result := StatusInUse
  else if BecomesWritable then
  begin
    if not Volume^.CanWrite or (Volume^.HeldReadOnlyByPolicy and not WritingAllowed(Volume^.Driver)) then
      Result := StatusReadOnly
    else if Assigned(Volume^.Driver^.PrepareForWriting) then
      Result := Volume^.Driver^.PrepareForWriting(Volume)
    else if not Volume^.Driver^.IsVirtual then
      Result := StatusUnsupported;
  end;
  if Result <> StatusSuccess then
  begin
    ReleaseMutex(Volume^.Lock);
    Exit;
  end;
  { Written back in the hold of the lock that makes it read-only (see
    ChangeVolumeOptions). }
  if BecomesReadOnly and Assigned(Volume^.Driver^.Sync) then
    Volume^.Driver^.Sync(Volume);
  Volume^.IsReadOnly := Options.ReadOnly;
  if BecomesWritable then
  begin
    Volume^.HasBeenWritable := True;
    Volume^.HeldReadOnlyByPolicy := False;
  end;
  Options.SizeLimitBytes := Volume^.Options.SizeLimitBytes;
  Options.SizePercent := Volume^.Options.SizePercent;
  Options.RootMode := Volume^.Options.RootMode;
  Volume^.Options := Options;
  if Volume^.Driver^.HasNoOwners then
    RemapOwnerlessNodes(Volume);
  ReleaseMutex(Volume^.Lock);
  if BecomesReadOnly then
  begin
    SendVolumeDiscards(Volume);
    if (Volume^.Device <> nil) and not FlushCachedDevice(Volume^.Device) then
      Result := StatusIoError;
  end;
  if BecomesReadOnly or BecomesWritable then
    ReportRemount(Volume);
end;

function DiskHasPartitions(Disk: PBlockDevice): Boolean;
var
  DeviceIndex: Integer;
  Device: PBlockDevice;
begin
  for DeviceIndex := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(DeviceIndex);
    if Device^.Parent = Disk then
      Exit(True);
  end;
  Result := False;
end;

procedure MountAllVolumes;
var
  DeviceIndex: Integer;
  Device: PBlockDevice;
begin
  for DeviceIndex := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(DeviceIndex);
    if (not BlockDeviceIsPartition(Device)) and DiskHasPartitions(Device) then
      Continue;
    if MayMountAutomatically(Device) then
      MountVolume(Device);
  end;
end;

function MountVolumesOfDisk(Disk: PBlockDevice): Integer;
var
  DeviceIndex: Integer;
  Device: PBlockDevice;
begin
  Result := 0;
  if not DiskHasPartitions(Disk) then
  begin
    if MayMountAutomatically(Disk) and (MountVolume(Disk) <> nil) then
      Inc(Result);
    Exit;
  end;
  for DeviceIndex := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(DeviceIndex);
    if (Device <> nil) and (Device^.Parent = Disk) and MayMountAutomatically(Device) and
       (MountVolume(Device) <> nil) then
      Inc(Result);
  end;
end;

procedure ReportRemovedVolume(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWriteLine(': gone (its disk was removed)');
  DebugEndMessage;
end;

function SetFileSystemWritePolicy(Name: PChar; Allowed: Boolean): TFileSystemStatus;
var
  Index: Integer;
  Known: Boolean;
  Held: array[0..MaximumVolumes - 1] of PVolume;
  HeldCount: Integer;
  Options: TMountOptions;
begin
  Known := False;
  for Index := 0 to DriverCount - 1 do
    if Drivers[Index]^.IsReadOnlyByDefault and DriverHasName(Drivers[Index], Name) then
      Known := True;
  if not Known then
    Exit(StatusNotFound);
  SetWritingAllowed(Name, Allowed);
  Result := StatusSuccess;
  if not Allowed then
    Exit;
  { The volumes held read-only for it become writable (each as far as
    its driver lets it: a volume Windows did not shut down cleanly
    stays read-only). }
  HeldCount := 0;
  AcquireSharedLockShared(VolumeListLock);
  for Index := 0 to MountedVolumeCount - 1 do
    if Volumes[Index]^.HeldReadOnlyByPolicy and DriverHasName(Volumes[Index]^.Driver, Name) then
    begin
      Held[HeldCount] := Volumes[Index];
      Inc(HeldCount);
    end;
  ReleaseSharedLock(VolumeListLock);
  for Index := 0 to HeldCount - 1 do
  begin
    Options := Held[Index]^.Options;
    Options.ReadOnly := False;
    RemountVolume(Held[Index], Options);
  end;
end;

function RemoveVolumeFromList(Volume: PVolume): Boolean;
var
  Index: Integer;
  Found: Integer;
begin
  AcquireSharedLockExclusive(VolumeListLock);
  Found := -1;
  for Index := 0 to MountedVolumeCount - 1 do
    if Volumes[Index] = Volume then
      Found := Index;
  if Found >= 0 then
  begin
    for Index := Found to MountedVolumeCount - 2 do
      Volumes[Index] := Volumes[Index + 1];
    Dec(MountedVolumeCount);
    Volumes[MountedVolumeCount] := nil;
  end;
  ReleaseSharedLock(VolumeListLock);
  Result := Found >= 0;
end;

{ The volume on Disk or one of its partitions, or nil. }
function FindVolumeOnDisk(Disk: PBlockDevice): PVolume;
var
  Index: Integer;
  Volume: PVolume;
begin
  AcquireSharedLockShared(VolumeListLock);
  Result := nil;
  for Index := 0 to MountedVolumeCount - 1 do
  begin
    Volume := Volumes[Index];
    if (Volume^.Device <> nil) and ((Volume^.Device = Disk) or (Volume^.Device^.Parent = Disk)) then
    begin
      Result := Volume;
      Break;
    end;
  end;
  ReleaseSharedLock(VolumeListLock);
end;

procedure RemoveVolumesOfDisk(Disk: PBlockDevice);
var
  Volume: PVolume;
begin
  Volume := FindVolumeOnDisk(Disk);
  while Volume <> nil do
  begin
    if RemoveVolumeFromList(Volume) then
    begin
      ForgetMountsOfVolume(Volume);
      MarkVolumeGone(Volume);
      ReportRemovedVolume(Volume);
      ReportVolumeDeparture(Volume);
    end;
    Volume := FindVolumeOnDisk(Disk);
  end;
end;

function VolumeCount: Integer;
begin
  Result := MountedVolumeCount;
end;

function VolumeAt(Index: Integer): PVolume;
begin
  if (Index < 0) or (Index >= MountedVolumeCount) then
    Exit(nil);
  Result := Volumes[Index];
end;

procedure SetSystemVolume(Volume: PVolume);
begin
  TheSystemVolume := Volume;
end;

function SystemVolume: PVolume;
begin
  Result := TheSystemVolume;
end;

function FindVolumeByDevice(Device: PBlockDevice): PVolume;
var
  Index: Integer;
begin
  AcquireSharedLockShared(VolumeListLock);
  Result := nil;
  for Index := 0 to MountedVolumeCount - 1 do
    if Volumes[Index]^.Device = Device then
    begin
      Result := Volumes[Index];
      Break;
    end;
  ReleaseSharedLock(VolumeListLock);
end;

procedure RememberLingeringVolume(Volume: PVolume);
var
  Index: Integer;
  Free: Integer;
begin
  if Volume^.Device = nil then
    Exit;
  AcquireSharedLockExclusive(VolumeListLock);
  Free := -1;
  for Index := 0 to MaximumVolumes - 1 do
    if (LingeringVolumes[Index] = nil) or LingeringVolumes[Index]^.IsUnmounted then
    begin
      LingeringVolumes[Index] := nil;
      if Free < 0 then
        Free := Index;
    end;
  if (Free >= 0) and not Volume^.IsUnmounted then
    LingeringVolumes[Free] := Volume;
  ReleaseSharedLock(VolumeListLock);
end;

function DeviceHasLingeringVolume(Device: PBlockDevice): Boolean;
var
  Index: Integer;
begin
  AcquireSharedLockShared(VolumeListLock);
  Result := False;
  for Index := 0 to MaximumVolumes - 1 do
    if (LingeringVolumes[Index] <> nil) and not LingeringVolumes[Index]^.IsUnmounted and
       (LingeringVolumes[Index]^.Device = Device) then
      Result := True;
  ReleaseSharedLock(VolumeListLock);
end;

function FindVolumeByName(Name: PChar): PVolume;
var
  Index: Integer;
begin
  if (TheSystemVolume <> nil) and TextIsEqual(Name, SystemVolumeAlias) and not TheSystemVolume^.IsGone then
    Exit(TheSystemVolume);
  { Under the lock: the list closes up when a volume goes away. }
  AcquireSharedLockShared(VolumeListLock);
  Result := nil;
  for Index := 0 to MountedVolumeCount - 1 do
  begin
    if TextIsEqual(@Volumes[Index]^.Name[0], Name) then
    begin
      Result := Volumes[Index];
      Break;
    end;
  end;
  ReleaseSharedLock(VolumeListLock);
end;


end.
