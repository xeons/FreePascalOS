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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The requests of CallControlHandle and CallControlHandleWithData on a
  disk or partition device (/dev/disk0, /dev/disk0p1, ...;
  Drivers.DiskDevices). Included at the end of Abi.SystemCalls.inc.
  Sys.Disks wraps them.

  The devices belong to root and are mode 600, so only root opens them.
  Reads and writes may start anywhere and have any length (CallReadAt
  and CallWriteAt take byte offsets); whole sectors at sector offsets
  go to the disk directly, the rest through a buffer of one sector.
  CallSyncHandle on one flushes the disk's write cache.

  A write is refused with ErrorBusy when it would touch a mounted
  volume: on a whole disk, when it overlaps a partition holding a
  mounted volume, or when the disk itself (without partitions) is
  mounted; on a partition, when it or its disk is mounted. Writes
  elsewhere on the disk (its partition table, a partition not mounted)
  are allowed while other partitions stay mounted.
}

const
  { CallControlHandleWithData, ControlDataOut, a TAbiDiskInformation:
    what the device is. Any open. }
  ControlDiskGetInformation = 600;
  { A whole disk opened for writing: drops its partition devices and
    reads its partition table again, so that the partitions it holds now
    appear as diskNpM (in /dev and the block devices) and their volumes
    are mounted under /volumes as at startup. Returns the number of
    partitions found. ErrorBusy while a volume on the disk or one of its
    partitions is mounted, or a partition device is open;
    ErrorInvalidArgument on a partition; ErrorAccessDenied for an open
    without OpenWrite. }
  ControlDiskRescanPartitions = 601;

  { TAbiDiskInformation.Flags. }
  DiskFlagPartition = $01;
  DiskFlagRemovable = $02;
  DiskFlagReadOnly = $04;
  { The disk takes discard requests (TRIM). }
  DiskFlagDiscard = $08;
  { A mounted volume lives on the device (or, for a whole disk, on one
    of its partitions). }
  DiskFlagInUse = $10;
  { A GPT partition: PartitionGuid holds its unique partition GUID. }
  DiskFlagPartitionGuid = $20;
  { The live system's medium (kernel option live) or a partition of it:
    its writes go to memory. An installer does not offer it as a
    target. }
  DiskFlagLiveMedium = $40;

  DiskModelCapacity = 48;

type
  TAbiDiskInformation = record
    { "disk0", "disk0p1". }
    Name: array[0..AbiTextCapacity - 1] of Char;
    { The disk's: what the drive says it is. }
    Model: array[0..DiskModelCapacity - 1] of Char;
    { Partitions: the whole disk's name; empty for a disk. }
    ParentName: array[0..AbiTextCapacity - 1] of Char;
    SectorSize: LongWord;
    Flags: LongWord;
    SectorCount: QWord;
    { Partitions: where it starts on the disk, in sectors, and its
      number (diskNpM's M). }
    FirstSectorOnDisk: QWord;
    PartitionNumber: LongWord;
    Reserved: LongWord;
    { With DiskFlagPartitionGuid: the GPT entry's unique partition GUID,
      16 bytes as the table stores them (the first three fields little
      endian). }
    PartitionGuid: array[0..15] of Byte;
  end;
  PAbiDiskInformation = ^TAbiDiskInformation;
