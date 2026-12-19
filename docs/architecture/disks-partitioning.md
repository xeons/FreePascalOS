# Disks and partitioning

<!-- summary: Whole disks from user mode (Sys.Disks, disk control requests, re-reading a table), libpartitions (GPT, MBR), the partition command -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Disks from user mode

Every disk and partition is a block device in `/dev` (`disk1`,
`disk1p2`; `Drivers.DiskDevices`, see "Devices" in [io.md](io.md)),
`rw-------` for root, so only administrators open one. A program reads
and writes it at any byte offset and length with `pread`/`pwrite`
(`CallReadAt`, `CallWriteAt`) or `read`/`write` after a seek: whole,
aligned blocks go to the driver directly (up to 1 MiB a request), a
partial block through a one-block buffer. Around the block cache: a
read writes back what the cache holds of the disk first, a write drops
what the cache holds of the range (of the device, its disk if it is a
partition, and the partitions over it if it is a disk). `fsync` on the
device (`CallSyncHandle`) sends the driver a flush request
(`IoFunctionFlush`), so the data is on the medium when it returns.

**Mounted volumes.** A write that reaches into a mounted volume is
refused with `ErrorBusy`: through the volume's own partition device,
through the whole disk at sectors of a mounted partition
(`Io.DiskUse.RangeTouchesMountedVolume`), or anywhere on a disk that
holds a volume without a partition table. Writes elsewhere on a disk in
use go through, so a partition table (sector 0, the GPT headers and
entries) can be rewritten while another partition is mounted; the
kernel goes on using its old partitions until the table is read again.

**Control requests** (`shared/Abi.Disks.inc`, codes from 600, sent with
`CallControlHandle`; `Drivers.DiskDeviceControl`):

- `ControlDiskGetInformation` (600, data out: `TAbiDiskInformation`):
  the device's name, the model the controller reports, the parent disk
  of a partition, the sector size and count, the first sector of a
  partition on its disk and its number, a GPT partition's unique GUID
  (`PartitionGuid`, as stored, with `DiskFlagPartitionGuid`; the
  kernel keeps it on the partition device from the scan), and flags:
  partition, removable, read-only, discard, in use (it or one of its
  partitions holds a mounted volume). Any open handle may ask, even one opened
  with no access (open flags 0).
- `ControlDiskRescanPartitions` (601, the handle opened for writing):
  reads the disk's partition table again (`Io.PartitionRescan`). It is
  refused with `ErrorBusy` while a volume on the disk is mounted or a
  partition device is open, and with `ErrorInvalidArgument` on a
  partition. The old partitions are marked removed (their I/O fails at
  once), dropped from the block cache, `/dev`, the object namespace and
  the list of block devices; the table is read as at boot, the new
  partitions get device objects and their volumes are mounted, as for a
  disk that arrives. It returns the number of partitions found. The
  dropped partition objects stay allocated, as for a removed disk,
  since a driver or the cache may still hold their addresses. One rescan
  runs at a time.

**Sys.Disks** (libsystem) wraps them for programs (and for the mkfs
tools, which write file systems through it):

- `ListDisks(out Disks; WholeDisksOnly)`: the disks and partitions in
  `/dev` with their `TDiskInformation` (`Name`, `Path`, `Model`,
  `ParentName`, `SectorSize`, `SectorCount`, `SizeInBytes`,
  `FirstSectorOnDisk`, `PartitionNumber`, `IsPartition`, `IsRemovable`,
  `IsReadOnly`, `CanDiscard`, `IsInUse`), in number order (`disk1`,
  `disk1p1`, `disk1p2`, `disk2`); the ones that cannot be opened (all of
  them, for a user who is not root) are left out.
  `GetDiskInformation(Name, out Information)` describes one,
  `ListPartitionsOf(DiskName, out Partitions)` a disk's partitions.
- `TDisk`: `Open(Name, Writable)` ("disk1" or "/dev/disk1"; returns an
  error code: `ErrorAccessDenied` for a user who is not root),
  `ReadAt(Offset, Buffer, Count)` and `WriteAt(Offset, Buffer, Count)`
  (all of it or an error: `ErrorBusy` for a mounted volume's sectors),
  `Flush`, `Refresh` (the information again), `RescanPartitions(out
  Found)`, `Close`; properties `Information`, `Name`, `SectorSize`,
  `SectorCount`, `SizeInBytes`, `Handle`.

## Partition tables

libpartitions (`userland/lib/partitions`, `libpartitions.so`) reads,
checks, changes and writes GPT and MBR partition tables. It is written
for the installer and the partition command, and compiles on the host
too (except `Partitions.DiskSectors`), where `make partition-test`
(`tools/PartitionTest`) runs it.

- `Partitions.Sectors`: `TSectorDevice`, what a table is read from and
  written to (sector size and count, sectors read and written, flush):
  `TMemorySectorDevice` (tests), `TFileSectorDevice` (a disk image
  file), and `Partitions.DiskSectors.TDiskSectorDevice` (a disk of the
  system, through `Sys.Disks`).
- `Partitions.Guids`: GUIDs in the GPT's mixed-endian layout, as text
  and back, random (version 4) ones.
- `Partitions.Types`: the partition types known by name (`efi`,
  `bios-boot`, `linux`, `swap`, `linux-root-x86-64`,
  `linux-root-arm64`, `linux-home`, `basic-data`, `fat32`, `exfat`,
  `microsoft-reserved`, `apple-apfs` and others), with their GPT type
  GUID, gdisk code and MBR byte; `FindPartitionType` takes a name, a
  gdisk code (`ef00`), an MBR byte (`0x83`) or a GUID.
- `Partitions.Tables`: `TPartitionTable`, a table in memory: its kind,
  the usable sectors, the disk GUID or MBR signature, the partitions
  (`TPartitionEntry`: number, first and last sector, type GUID or MBR
  byte, unique GUID, name, attributes, bootable, extended or logical).
  `FreeRegions`, `AddPartition` (a `TNewPartition`: the first free 1 MiB
  boundary and the rest of the region unless a start and size are
  given, the lowest free number unless one is), `DeletePartition`,
  `ResizePartition` (the end moves; `LargestSectorCountOf` is how far it
  can), `RenamePartition`, `ChangeType`, `SetBootable` each return a
  problem in words when refused; `FindProblems` lists overlaps,
  partitions outside the usable area and the like. Partitions are
  aligned to 1 MiB (`AlignmentSectors`). An MBR with an extended
  partition is read (the logical partitions through the EBR chain) but
  not changed (`IsEditable`).
- `Partitions.Gpt`: the protective MBR, the primary header (sector 1)
  and its entries, the backup entries and header (the last sectors),
  with their CRC-32s; reading takes the primary or, when it is damaged,
  the backup (and says so), and recomputes the usable area for the
  disk's size, so a table copied to a larger disk is moved to its end
  when written. Writing writes the backup first, then the primary, then
  the protective MBR, then flushes.
- `Partitions.Mbr`: the four primary entries (CHS fields with the
  255-head, 63-sector geometry), the boot code kept, the GPT signatures
  at sector 1 and at the end cleared so the disk is not read as a GPT.
- `Partitions.TableIo`: `ReadPartitionTable` decides as the kernel does
  (an MBR with a sensible entry and no protective one is an MBR, else a
  GPT is looked for) and returns none, done, damaged (with notes) or
  failed; `NewPartitionTable`, `WritePartitionTable`.
- `Partitions.FileSystems`: what a partition holds, from its first
  sectors (ext2/3/4, FAT12/16/32, exFAT, NTFS, HFS+, APFS, Linux swap),
  and what a resize may do to it (`ResizeAbilityOf`). The system has no
  file system resizer yet, so a grown partition's file system keeps its
  size and shrinking one over a file system cuts it off.

The host test checks the layout for 512- and 4096-byte sectors, both
headers' CRCs, repairing from the backup, a table moved to a larger
disk, editing and its refusals, MBR primary and logical partitions and
the file system probes; with util-linux it compares `sfdisk --dump` of
the tables it writes with what it meant, reads tables `sfdisk` wrote
(GPT with a UTF-8 name, MBR with logical partitions), and runs `sfdisk
--verify` (and `sgdisk -v`, when gptfdisk is installed) on its images.

## The partition command

`partition` (`userland/commands/partition`) works on a disk of the
system (`disk1`, `/dev/disk1`) or a disk image file (any other path,
`--sector-size` for its sectors), with everything on the command line,
so the installer and tests drive it:

```
partition [list]                       the disks and partitions
partition show DISK                    the table, its partitions, their file systems
partition free DISK                    the free regions
partition check DISK                   the table's problems (exit status 1 if any)
partition types                        the partition types known by name
partition create-table DISK gpt|mbr
partition add DISK [-t TYPE] [-s SIZE] [-b START] [-n NAME] [-N NUMBER] [--bootable]
partition delete DISK NUMBER
partition resize DISK NUMBER SIZE|max
partition rename DISK NUMBER NAME
partition set-type DISK NUMBER TYPE
partition bootable DISK NUMBER on|off
partition rescan DISK
```

Sizes are bytes with K, M, G, T (powers of 1024) or sectors with `s`.
`-p` makes the reports tab-separated fields (the usage text names them).
After a change that moves partitions on a disk of the system, the kernel
reads the table again, so `/dev/diskNpM` matches it (`--no-rescan` to
skip); when the disk is in use it says the table was written but the
system keeps its old partitions, and exits with 1. Deleting, resizing or
retyping a partition that is mounted, a new table on a disk in use, and
shrinking a partition over a file system are refused unless `--force`
(the kernel still refuses writes into a mounted volume's sectors).

coretest partitions a blank 64 MiB disk the test scripts give it on the
sixth AHCI port (model `FPOS-SPARE`, on x86-64 and AArch64): a GPT, an
EFI system partition, a root and a swap partition added, the swap one
deleted and the root one grown to the end, `/dev` checked after each
rescan; a user who is not root is refused, as are a write through the
whole disk into a mounted partition, deleting a mounted partition and a
rescan of the system disk. After the run the host checks the image with
`sfdisk --verify` (and `sgdisk -v`) and its partitions with `sfdisk
--dump` (`scripts/check-spare-disk.sh`).

Not done yet: file system resizers (ext4, FAT), writing MBR logical
partitions, hybrid MBRs, and freeing the dropped partition objects.
