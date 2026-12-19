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
  Disks and partitions as devices: /dev/disk0, /dev/disk0p1, ...

  Every block device (Io.BlockDevice) gets a block device object of the
  same name, readable and writable by root only. Reads and writes may
  start anywhere and have any length: the whole blocks of a request go
  to the disk directly, a block cut at either end through a buffer of
  one block. A write that would touch a mounted volume is refused
  (Io.DiskUse): the file system would not know about the change. So a
  disk's partition table, or a partition that is not mounted, can be
  written while the disk's other partitions stay mounted.

  Blocks are read from the device itself, past the block cache; the
  cache is written back first, and what it holds of the range written
  is dropped afterwards.

  A flush request flushes the disk's write cache (CallSyncHandle). The
  control requests (Abi.Disks.inc) are in Drivers.DiskDeviceControl.
}
unit Drivers.DiskDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Io.BlockDevice;

{ Creates a device for every block device there is (after partitions
  were scanned). }
procedure InitializeDiskDevices;
{ For a disk that arrived later: devices for it and its partitions. }
procedure CreateDiskDevicesOf(Disk: PBlockDevice);
{ Devices for the partitions of Disk that have none yet (after its
  table was read again). }
procedure CreatePartitionDevicesOf(Disk: PBlockDevice);
{ For a disk that was unplugged: its devices and its partitions' leave
  /dev. }
procedure UnlistDiskDevicesOf(Disk: PBlockDevice);
{ The device of one block device leaves /dev (a partition a rescan
  dropped). }
procedure UnlistDiskDevice(Device: PBlockDevice);
{ True if a program has the device of Device open. }
function DiskDeviceIsOpen(Device: PBlockDevice): Boolean;

function BlockDeviceOf(Device: PDeviceObject): PBlockDevice;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Io.BlockCache,
  Io.DiskUse,
  Drivers.DiskDeviceControl;

const
  { The most bytes one read or write of whole blocks asks for. }
  LargestDirectTransfer = 1024 * 1024;

function BlockDeviceOf(Device: PDeviceObject): PBlockDevice;
begin
  Result := PBlockDevice(Device^.Extension);
end;

{ The part of [Offset, Offset + Length) inside the device. }
function ClampLength(Device: PDeviceObject; Offset, Length: QWord): QWord;
begin
  if Offset >= Device^.SizeInBytes then
    Exit(0);
  Result := Length;
  if Result > Device^.SizeInBytes - Offset then
    Result := Device^.SizeInBytes - Offset;
end;

{ How many bytes from Position the next piece moves: up to the end of a
  block that Position cuts, or whole blocks (at most
  LargestDirectTransfer) when it starts one. }
function PieceLength(Disk: PBlockDevice; Position, Remaining: QWord; out WholeBlocks: Boolean): QWord;
var
  WithinBlock: QWord;
begin
  WithinBlock := Position mod Disk^.BlockSize;
  WholeBlocks := (WithinBlock = 0) and (Remaining >= Disk^.BlockSize);
  if WholeBlocks then
  begin
    Result := Remaining - Remaining mod Disk^.BlockSize;
    if Result > LargestDirectTransfer - LargestDirectTransfer mod Disk^.BlockSize then
      Result := LargestDirectTransfer - LargestDirectTransfer mod Disk^.BlockSize;
    Exit;
  end;
  Result := Disk^.BlockSize - WithinBlock;
  if Result > Remaining then
    Result := Remaining;
end;

function ReadDiskDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PBlockDevice;
  Block: PByte;
  Total: QWord;
  Remaining: QWord;
  Position: QWord;
  Piece: QWord;
  WholeBlocks: Boolean;
  Done: Boolean;
begin
  Disk := BlockDeviceOf(Device);
  Remaining := ClampLength(Device, Request.Offset, Request.Length);
  Block := PByte(AllocateKernelMemory(Disk^.BlockSize));
  if Block = nil then
    Exit(ErrorOutOfMemory);
  { The device is read around the block cache, which may hold changes
    to it (through its partitions too) not yet written back. }
  FlushAllCachedDevices;
  Result := ErrorNone;
  Total := 0;
  Position := Request.Offset;
  while Remaining > 0 do
  begin
    Piece := PieceLength(Disk, Position, Remaining, WholeBlocks);
    if WholeBlocks then
      Done := ReadBlocks(Disk, Position div Disk^.BlockSize, LongWord(Piece div Disk^.BlockSize),
        PByte(Request.Buffer) + Total)
    else
    begin
      Done := ReadBlocks(Disk, Position div Disk^.BlockSize, 1, Block);
      if Done then
        CopyMemory(PByte(Request.Buffer) + Total, Block + Position mod Disk^.BlockSize, Piece);
    end;
    if not Done then
    begin
      if Total = 0 then
        Result := ErrorIo;
      Break;
    end;
    Total := Total + Piece;
    Position := Position + Piece;
    Remaining := Remaining - Piece;
  end;
  FreeKernelMemory(Block);
  Request.Information := Int64(Total);
end;

{ Drops what the block cache holds of the bytes written: of Disk, and
  of the devices the write overlapped (the disk's partitions, or a
  partition's disk). None of them holds a mounted volume. }
procedure ForgetCachedRange(Disk: PBlockDevice; Offset, Length: QWord);
var
  Index: Integer;
  Other: PBlockDevice;
  FirstBlock: QWord;
  EndBlock: QWord;
begin
  InvalidateCachedDevice(Disk);
  if Disk^.Parent <> nil then
  begin
    InvalidateCachedDevice(Disk^.Parent);
    Exit;
  end;
  FirstBlock := Offset div Disk^.BlockSize;
  EndBlock := (Offset + Length + Disk^.BlockSize - 1) div Disk^.BlockSize;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Other := BlockDeviceAt(Index);
    if (Other <> nil) and (Other^.Parent = Disk) and (Other^.FirstBlockOnParent < EndBlock) and
       (FirstBlock < Other^.FirstBlockOnParent + Other^.BlockCount) then
      InvalidateCachedDevice(Other);
  end;
end;

function WriteDiskDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PBlockDevice;
  Block: PByte;
  Total: QWord;
  Remaining: QWord;
  Position: QWord;
  BlockNumber: QWord;
  Piece: QWord;
  WholeBlocks: Boolean;
  Done: Boolean;
begin
  Disk := BlockDeviceOf(Device);
  if BlockDeviceIsReadOnly(Disk) then
    Exit(ErrorReadOnly);
  Remaining := ClampLength(Device, Request.Offset, Request.Length);
  if (Remaining = 0) and (Request.Length > 0) then
    Exit(ErrorNoSpace);
  if (Remaining > 0) and RangeTouchesMountedVolume(Disk, Request.Offset div Disk^.BlockSize,
     (Request.Offset + Remaining + Disk^.BlockSize - 1) div Disk^.BlockSize - Request.Offset div Disk^.BlockSize) then
    Exit(ErrorBusy);
  Block := PByte(AllocateKernelMemory(Disk^.BlockSize));
  if Block = nil then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
  Total := 0;
  Position := Request.Offset;
  while Remaining > 0 do
  begin
    BlockNumber := Position div Disk^.BlockSize;
    Piece := PieceLength(Disk, Position, Remaining, WholeBlocks);
    if WholeBlocks then
      Done := WriteBlocks(Disk, BlockNumber, LongWord(Piece div Disk^.BlockSize), PByte(Request.Buffer) + Total)
    else
    begin
      { A partial block keeps the rest of its old contents. }
      Done := ReadBlocks(Disk, BlockNumber, 1, Block);
      if Done then
      begin
        CopyMemory(Block + Position mod Disk^.BlockSize, PByte(Request.Buffer) + Total, Piece);
        Done := WriteBlocks(Disk, BlockNumber, 1, Block);
      end;
    end;
    if not Done then
      Break;
    Total := Total + Piece;
    Position := Position + Piece;
    Remaining := Remaining - Piece;
  end;
  FreeKernelMemory(Block);
  ForgetCachedRange(Disk, Request.Offset, Total);
  if (Total = 0) and (Remaining > 0) then
    Result := ErrorIo;
  Request.Information := Int64(Total);
end;

function FlushDiskDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if FlushBlockDevice(BlockDeviceOf(Device)) then
    Result := ErrorNone
  else
    Result := ErrorIo;
end;

var
  DiskDriver: PDriverObject;

const
  OwnerReadWrite = $180; { rw------- }

procedure CreateDiskDevice(Disk: PBlockDevice);
var
  Device: PDeviceObject;
begin
  Device := CreateDevice(DiskDriver, @Disk^.Name[0], DeviceKindBlock, OwnerReadWrite, 0);
  if Device = nil then
    Exit;
  Device^.Extension := Disk;
  Device^.SizeInBytes := BlockDeviceSizeInBytes(Disk);
end;

procedure InitializeDiskDevices;
var
  Dispatch: TDispatchTable;
  Index: Integer;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @ReadDiskDevice;
  Dispatch[IoFunctionWrite] := @WriteDiskDevice;
  Dispatch[IoFunctionFlush] := @FlushDiskDevice;
  Dispatch[IoFunctionControl] := @ControlDiskDevice;
  DiskDriver := CreateDriver('disk', Dispatch);
  for Index := 0 to BlockDeviceCount - 1 do
    CreateDiskDevice(BlockDeviceAt(Index));
end;

{ The listed device of Device, or nil. }
function FindDiskDevice(Device: PBlockDevice): PDeviceObject;
var
  Index: Integer;
  Candidate: PDeviceObject;
begin
  for Index := 0 to DeviceCount - 1 do
  begin
    Candidate := DeviceAt(Index);
    if (Candidate <> nil) and (Candidate^.Driver = DiskDriver) and (BlockDeviceOf(Candidate) = Device) then
      Exit(Candidate);
  end;
  Result := nil;
end;

procedure CreatePartitionDevicesOf(Disk: PBlockDevice);
var
  Index: Integer;
  Device: PBlockDevice;
begin
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and (Device^.Parent = Disk) and (FindDiskDevice(Device) = nil) then
      CreateDiskDevice(Device);
  end;
end;

procedure CreateDiskDevicesOf(Disk: PBlockDevice);
begin
  CreateDiskDevice(Disk);
  CreatePartitionDevicesOf(Disk);
end;

procedure UnlistDiskDevicesOf(Disk: PBlockDevice);
var
  Index: Integer;
  Device: PDeviceObject;
  Candidate: PBlockDevice;
begin
  Index := 0;
  while Index < DeviceCount do
  begin
    Device := DeviceAt(Index);
    Inc(Index);
    if (Device = nil) or (Device^.Driver <> DiskDriver) then
      Continue;
    Candidate := BlockDeviceOf(Device);
    if (Candidate = Disk) or (Candidate^.Parent = Disk) then
    begin
      UnlistDevice(Device);
      { The list closed up over it. }
      Dec(Index);
    end;
  end;
end;

procedure UnlistDiskDevice(Device: PBlockDevice);
var
  Listed: PDeviceObject;
begin
  Listed := FindDiskDevice(Device);
  if Listed <> nil then
    UnlistDevice(Listed);
end;

function DiskDeviceIsOpen(Device: PBlockDevice): Boolean;
var
  Listed: PDeviceObject;
begin
  Listed := FindDiskDevice(Device);
  Result := (Listed <> nil) and (Listed^.OpenCount > 0);
end;

end.
