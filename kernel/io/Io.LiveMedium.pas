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
  The live system: a system that runs from an installer image without
  changing anything (kernel option live, which the image's boot options
  give).

  Its system volume is the ext4 volume labelled FPOSLIVE
  (LiveVolumeLabel; an installed system's is FPOSROOT, so a machine with
  both finds each where it belongs). Before the volumes are mounted,
  PrepareLiveMedium gives the disk that holds it a memory overlay
  (Io.BlockDevice.AttachMemoryOverlay): everything the live system
  writes to any of its partitions, logs and settings and the user's
  files on the live volume, the FAT's bookkeeping on the EFI system
  partition, goes to memory and is gone when it stops; the medium is
  never written - but for its EFI system partition (the FAT volume
  labelled FPOSBOOT) when the boot log is wanted: that partition is let
  past the overlay (Io.BlockDevice.LetPartitionBypassOverlay), so the
  boot log (Io.BootLogFile) is kept on the medium, \FreePascalOS\logs,
  and survives a reset or power-off (the way to see why a machine
  stopped). A medium that arrives after the boot's first look (a USB
  stick that came late) is prepared the same way before its volumes are
  mounted (Io.DiskArrival).

  The other disks are left alone: at boot and when they are plugged in,
  volumes on disks that cannot be unplugged (the machine's own disks)
  are not mounted (MayMountAutomatically); the mount command still
  mounts one asked for, and the installer partitions and formats the
  disk it is told to. Removable disks (USB sticks) are mounted as
  always. Without the option nothing here changes anything.
}
unit Io.LiveMedium;

{$mode objfpc}

interface

uses
  Io.BlockDevice;

const
  LiveVolumeLabel = 'FPOSLIVE';
  { The EFI system partition of the installer image and the USB image. }
  BootVolumeLabel = 'FPOSBOOT';
  LiveModeOption = 'live';

{ The kernel option live was given. }
function LiveModeEnabled: Boolean;
{ True if Device holds an ext volume labelled FPOSLIVE. }
function DeviceHoldsLiveVolume(Device: PBlockDevice): Boolean;
{ In live mode: gives the live volume its memory overlay. }
procedure PrepareLiveMedium;
{ In live mode, for a disk that arrives later: the same for Disk. }
procedure PrepareLiveDisk(Disk: PBlockDevice);
{ True if Device is the live medium's EFI system partition, written on
  the medium itself (the boot logs go there). }
function BlockDeviceKeepsLiveBootLogs(Device: PBlockDevice): Boolean;
{ Whether the volume on Device is mounted without being asked for (at
  boot, or when its disk arrives). }
function MayMountAutomatically(Device: PBlockDevice): Boolean;
{ True if Device is the live medium (the disk with the overlay) or one of
  its partitions. }
function BlockDeviceIsLiveMedium(Device: PBlockDevice): Boolean;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Kernel.Options,
  Io.BootLogOptions,
  Memory.KernelHeap,
  Debug.Output;

const
  SuperblockOffset = 1024;
  SuperblockBytes = 1024;
  ExtMagicOffset = $38;
  ExtMagic = $EF53;
  ExtLabelOffset = $78;
  ExtLabelLength = 16;
  { A FAT boot sector: the extended boot signature (0x29) and the label
    after it, FAT32's and FAT12/16's places. }
  FatBootSectorBytes = 512;
  FatExtendedSignature = $29;
  Fat32SignatureOffset = $42;
  Fat32LabelOffset = $47;
  Fat16SignatureOffset = $26;
  Fat16LabelOffset = $2B;
  FatLabelLength = 11;

var
  LiveModeChecked: Boolean = False;
  LiveMode: Boolean = False;

function LiveModeEnabled: Boolean;
begin
  if not LiveModeChecked then
  begin
    LiveMode := KernelOptionIsSet(LiveModeOption);
    LiveModeChecked := True;
  end;
  Result := LiveMode;
end;

function DeviceHoldsLiveVolume(Device: PBlockDevice): Boolean;
var
  FirstBlock: QWord;
  Offset: QWord;
  Count: QWord;
  Buffer: PByte;
  Superblock: PByte;
  VolumeLabel: array[0..ExtLabelLength] of Char;
begin
  Result := False;
  if (Device = nil) or (Device^.BlockSize = 0) then
    Exit;
  FirstBlock := SuperblockOffset div Device^.BlockSize;
  Offset := SuperblockOffset mod Device^.BlockSize;
  Count := (Offset + SuperblockBytes + Device^.BlockSize - 1) div Device^.BlockSize;
  if FirstBlock + Count > Device^.BlockCount then
    Exit;
  Buffer := AllocateKernelMemory(Count * Device^.BlockSize);
  if Buffer = nil then
    Exit;
  if ReadBlocks(Device, FirstBlock, LongWord(Count), Buffer) then
  begin
    Superblock := Buffer + Offset;
    if PWord(Superblock + ExtMagicOffset)^ = ExtMagic then
    begin
      CopyMemory(@VolumeLabel[0], Superblock + ExtLabelOffset, ExtLabelLength);
      VolumeLabel[ExtLabelLength] := #0;
      Result := TextIsEqual(@VolumeLabel[0], LiveVolumeLabel);
    end;
  end;
  FreeKernelMemory(Buffer);
end;

procedure Report(Device: PBlockDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('live');
  DebugWrite(@Device^.Name[0]);
  DebugWriteLine(What);
  DebugEndMessage;
end;

function DiskHasPartitions(Disk: PBlockDevice): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to BlockDeviceCount - 1 do
    if BlockDeviceAt(Index)^.Parent = Disk then
      Exit(True);
  Result := False;
end;

{ The FAT boot sector's label, without its padding, is FPOSBOOT. }
function FatLabelIs(BootSector: PByte; SignatureOffset, LabelOffset: Integer): Boolean;
var
  VolumeLabel: array[0..FatLabelLength] of Char;
  Length: Integer;
begin
  Result := False;
  if BootSector[SignatureOffset] <> FatExtendedSignature then
    Exit;
  CopyMemory(@VolumeLabel[0], BootSector + LabelOffset, FatLabelLength);
  Length := FatLabelLength;
  while (Length > 0) and (VolumeLabel[Length - 1] = ' ') do
    Dec(Length);
  VolumeLabel[Length] := #0;
  Result := TextIsEqual(@VolumeLabel[0], BootVolumeLabel);
end;

{ True if Device holds a FAT volume labelled FPOSBOOT. }
function DeviceHoldsBootVolume(Device: PBlockDevice): Boolean;
var
  Buffer: PByte;
  Count: LongWord;
begin
  Result := False;
  if (Device = nil) or (Device^.BlockSize = 0) or (Device^.BlockSize > 4096) then
    Exit;
  Count := (FatBootSectorBytes + Device^.BlockSize - 1) div Device^.BlockSize;
  if Count > Device^.BlockCount then
    Exit;
  Buffer := AllocateKernelMemory(Count * Device^.BlockSize);
  if Buffer = nil then
    Exit;
  if ReadBlocks(Device, 0, Count, Buffer) and (Buffer[510] = $55) and (Buffer[511] = $AA) then
    Result := FatLabelIs(Buffer, Fat32SignatureOffset, Fat32LabelOffset) or
      FatLabelIs(Buffer, Fat16SignatureOffset, Fat16LabelOffset);
  FreeKernelMemory(Buffer);
end;

{ The partition of Disk that holds the live volume, Disk itself if it
  holds it unpartitioned, else nil. }
function LiveVolumeOn(Disk: PBlockDevice): PBlockDevice;
var
  Index: Integer;
  Device: PBlockDevice;
begin
  if not DiskHasPartitions(Disk) then
  begin
    if DeviceHoldsLiveVolume(Disk) then
      Exit(Disk);
    Exit(nil);
  end;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and (Device^.Parent = Disk) and DeviceHoldsLiveVolume(Device) then
      Exit(Device);
  end;
  Result := nil;
end;

{ The live medium's EFI system partition goes to the medium itself when
  there is a boot log to keep. }
procedure LetBootPartitionPast(Disk: PBlockDevice);
var
  Index: Integer;
  Device: PBlockDevice;
  KeptLogs: QWord;
begin
  if not BootLogIsWanted(KeptLogs) then
    Exit;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device = nil) or (Device^.Parent <> Disk) or not DeviceHoldsBootVolume(Device) then
      Continue;
    if LetPartitionBypassOverlay(Device) then
      Report(Device, ': the EFI system partition; written on the medium (it keeps the boot logs)')
    else
      Report(Device, ': the EFI system partition, but the medium is write-protected: no boot logs kept');
    Exit;
  end;
end;

procedure PrepareLiveDisk(Disk: PBlockDevice);
var
  LiveVolume: PBlockDevice;
begin
  if not LiveModeEnabled or (Disk = nil) or BlockDeviceIsPartition(Disk) or BlockDeviceHasOverlay(Disk) then
    Exit;
  LiveVolume := LiveVolumeOn(Disk);
  if LiveVolume = nil then
    Exit;
  Report(LiveVolume, ': the live volume');
  { The whole disk: its other partitions are not written either. }
  if not AttachMemoryOverlay(Disk) then
  begin
    Report(Disk, ': the live medium, but no memory overlay could be made');
    Exit;
  end;
  Report(Disk, ': the live medium; its writes go to memory');
  LetBootPartitionPast(Disk);
end;

procedure PrepareLiveMedium;
var
  Index: Integer;
  Device: PBlockDevice;
begin
  if not LiveModeEnabled then
    Exit;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and not BlockDeviceIsPartition(Device) then
      PrepareLiveDisk(Device);
  end;
end;

function BlockDeviceKeepsLiveBootLogs(Device: PBlockDevice): Boolean;
begin
  Result := (Device <> nil) and Device^.BypassesOverlay;
end;

function MayMountAutomatically(Device: PBlockDevice): Boolean;
begin
  if not LiveModeEnabled then
    Exit(True);
  if BlockDeviceIsLiveMedium(Device) or BlockDeviceIsRemovable(Device) then
    Exit(True);
  Report(Device, ': not mounted (a live system leaves the machine''s disks alone)');
  Result := False;
end;

function BlockDeviceIsLiveMedium(Device: PBlockDevice): Boolean;
begin
  while Device <> nil do
  begin
    if BlockDeviceHasOverlay(Device) then
      Exit(True);
    Device := Device^.Parent;
  end;
  Result := False;
end;

end.
