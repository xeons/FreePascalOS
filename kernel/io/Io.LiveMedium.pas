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
  never written.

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
  LiveModeOption = 'live';

{ The kernel option live was given. }
function LiveModeEnabled: Boolean;
{ True if Device holds an ext volume labelled FPOSLIVE. }
function DeviceHoldsLiveVolume(Device: PBlockDevice): Boolean;
{ In live mode: gives the live volume its memory overlay. }
procedure PrepareLiveMedium;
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
  Memory.KernelHeap,
  Debug.Output;

const
  SuperblockOffset = 1024;
  SuperblockBytes = 1024;
  ExtMagicOffset = $38;
  ExtMagic = $EF53;
  ExtLabelOffset = $78;
  ExtLabelLength = 16;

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
    if not BlockDeviceIsPartition(Device) and DiskHasPartitions(Device) then
      Continue;
    if not DeviceHoldsLiveVolume(Device) then
      Continue;
    Report(Device, ': the live volume');
    { The whole disk: its other partitions are not written either. }
    while Device^.Parent <> nil do
      Device := Device^.Parent;
    if AttachMemoryOverlay(Device) then
      Report(Device, ': the live medium; its writes go to memory')
    else
      Report(Device, ': the live medium, but no memory overlay could be made');
  end;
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
