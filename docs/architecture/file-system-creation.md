# File system creation

<!-- summary: libformatting and mkfs: ext4, FAT12/16/32 and exFAT made in the system, block targets, identifiers, resize bounds, tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## libformatting

`userland/lib/formatting` (`libformatting.so`) makes file systems: ext4,
FAT12, FAT16, FAT32 and exFAT. It is ordinary userland code over a block
target, so it builds for the host as well (`make formatting-test`), and
the system's drivers (`kernel/filesystems`) are only its readers.

| Unit | What it holds |
| --- | --- |
| `Formatting.Targets` | `TBlockTarget` (read and write at a byte offset, size, sector size, the partition's first sector, `ReadsAsZero`), `TFileBlockTarget` (an image file; a new one is made sparse), `TMemoryBlockTarget`, `EFormatError` |
| `Formatting.DiskTargets` | `TDiskBlockTarget`: a disk or partition through `Sys.Disks` (its sector size, a partition's first sector on the disk; "holds a mounted volume" for the kernel's busy) |
| `Formatting.SectorTargets` | a block target as libpartitions' `TSectorDevice`, for `Partitions.FileSystems`' probe |
| `Formatting.Options` | `TFileSystemKind`, `TFormatOptions` (label, cluster size, zeroing ext4's inode tables, no journal, creation time), `TFormatReport`, the names `mkfs -t` takes |
| `Formatting.Identifiers` | volume UUIDs (version 4) and serial numbers from `/dev/urandom`, the kernel's random source |
| `Formatting.Creation` | `CreateFileSystem(Target, Kind, Options, Report)` |
| `Formatting.Ext4*` | geometry, superblock and descriptors, inodes and folders, the JBD2 journal, the builder |
| `Formatting.FatLayout`, `Formatting.Fat` | FAT geometry and the volume |
| `Formatting.ExFat`, `Formatting.ExFatUpcase` | exFAT and its up-case table |
| `Formatting.BootCode` | the boot sector's stub that says the volume is not bootable |
| `Formatting.Bounds`, `Formatting.Ext4Bounds`, `Formatting.FatBounds`, `Formatting.Resizing` | how far a volume could shrink and grow |
| `Formatting.BlockRuns`, `Formatting.Bytes`, `Formatting.Crc32c` | allocation runs, little and big endian fields, CRC-32C |

A target that reads as zero (a new sparse image) is not written where the
format wants zeros; any other target gets every zero written, so a used
disk comes out the same as a new image (`check-images.py` makes some
images over a pattern to keep this honest).

### ext4

What the kernel's driver reads and writes (`FileSystem.Ext4*`), and what
current e2fsprogs makes by default:

- 4 KiB blocks (1 KiB and 2 KiB with `-c`), at least 1024 blocks; a last
  group under 1024 blocks is left out.
- Features: `has_journal`, `ext_attr`, `dir_index`, `filetype`,
  `extent`, `64bit`, `flex_bg` (16 groups), `sparse_super`, `large_file`,
  `huge_file`, `dir_nlink`, `extra_isize`, `metadata_csum`. No
  `resize_inode`: growing beyond the descriptor blocks already there is
  left to `meta_bg` or a later resize (see the bounds below).
- One inode per 16 KiB, 256-byte inodes with 32 bytes of extra fields,
  5% reserved for root.
- Checksums: CRC-32C seeded from the UUID, over the superblock, the
  group descriptors, the block and inode bitmaps, every inode, folder
  blocks (their 12-byte tail) and extent blocks.
- Groups past the first are `INODE_UNINIT` and `BLOCK_UNINIT` where they
  hold nothing; `itable_unused` is right, so a check trusts it. With `-z`
  (or a target that reads as zero) the inode tables are zeroed and the
  groups say `INODE_ZEROED`.
- The journal (inode 8) is JBD2 version 2 with `64bit` and checksum
  version 3, placed in the middle group as mke2fs does; its size by
  volume size (4 MiB under 128 MiB up to 1 GiB from 128 GiB, never more
  than a quarter of the volume, none under 2048 blocks or with `-J`).
  More than four extents (a journal on a very large volume) get one leaf
  block.
- The root folder (with `.` and `..`) and `lost+found` (16 KiB, so a
  check has room to put entries) are there; inodes 1 to 10 are reserved
  and have valid checksums.

### FAT

`fat` chooses by the cluster count: FAT12 under 4085 clusters, FAT16 under
65525, FAT32 above; `fat12`, `fat16` and `fat32` insist and refuse a size
that cannot have that type's cluster count (a 32 MiB FAT32, say). Cluster
sizes follow the usual defaults by volume size. Two FATs; FAT12 and FAT16
get a 512-entry root folder, FAT32 32 reserved sectors with the FSInfo
sector at 1 and the boot sector's copy at 6, the root folder in cluster 2.
The data region starts on a cluster boundary (the reserved sectors grow to
put it there). The label goes in the boot sector and, when given, in the
root folder; the serial number is random; the hidden sectors field is the
target's first sector.

### exFAT

12-sector boot region and its copy (main and extended boot sectors, OEM
parameters, the boot checksum over the first 11 sectors without the
volume flags and percent-in-use fields), one FAT starting on a cluster
boundary, then the allocation bitmap, the up-case table and the root
folder in clusters of their own, each with its FAT chain. Clusters are
4 KiB up to 256 MiB, 32 KiB up to 32 GiB, 128 KiB above. The up-case table
is compressed (runs of unchanged characters as `FFFF`, count) and made
from FPC's `unicodedata` simple uppercase mappings, with its checksum in
the root folder's entry. Labels are UTF-16, up to 11 characters.

### Resize bounds

`GetResizeBounds(Target)` asks libpartitions' `Partitions.FileSystems`
what the target holds (ext2, ext3 and ext4 are measured alike; NTFS, HFS+,
APFS and the rest are refused by name) and returns a
`TResizeBounds`: the size now, the bytes in use, the least the volume
could shrink to when data may be moved (`MinimumBytes`), the least without
moving anything (`MinimumInPlaceBytes`: whole groups at the end that hold
nothing but their own metadata, or clusters past the last one in use), how
far it grows without new metadata blocks (`MaximumInPlaceBytes`: ext4's
descriptor blocks, FAT's sectors per FAT, exFAT's FAT and bitmap) and the
format's own limit (`MaximumBytes`). FAT and exFAT never shrink below the
cluster count their type needs.

For ext4 the minimum counts the metadata of a whole flex group (its
bitmaps and inode tables stay together in its first group, as resize2fs
reckons) plus slack for extent trees that grow when files move (a
twentieth of the data and 4 MiB, at least one block per inode in use).
`make formatting-test` fills a 1 GiB volume with 120 MiB and has
resize2fs shrink it to that minimum and grow it to the in-place maximum.
`ext4` volumes with `meta_bg` are not measured.

Resizing itself is not done yet (TODO.md, installer).

## mkfs

`userland/commands/administration/mkfs.pas`:

    mkfs -t ext4|fat|fat12|fat16|fat32|exfat [-L LABEL] [-c BYTES] [-s SIZE] [-z] [-J] [-q] TARGET
    mkfs --bounds TARGET

TARGET is a disk or a partition (`disk1`, `disk1p2`, `/dev/disk1p2`),
opened through `Sys.Disks` (`TDiskBlockTarget`), or an image file; `-s`
makes the image when it does not exist. Disks are root's, and the kernel
refuses writes to a disk that holds a mounted volume
(`Drivers.DiskDevices`), so mkfs cannot overwrite a mounted file system:
it says the target holds a mounted volume. On a partition FAT's hidden
sectors and exFAT's partition offset are the partition's first sector.
The system's drivers see the new file system at the next mount
(`mount /dev/disk1p2 /mnt`). Partition tables themselves are libpartitions'
and the `partition` command's.

## Tests

- `make formatting-test`: `FormattingTest units` (CRC-32C, block runs, the
  ext4 and FAT geometry), then `check-images.py`: 24 images from 1.44 MB
  to 200 GiB (sparse) checked by `e2fsck -fn`, `dumpe2fs` (features,
  label), `debugfs` (lost+found, a file written and read back, checked
  again), `fsck.fat -n`, `fatlabel`, `mcopy`, `fsck.exfat -n`,
  `exfatlabel`, and the resize2fs run above. A missing tool is skipped and
  named.
- `make formatting-qemu-test` (`scripts/test-formatting.py`, KVM): a blank
  virtio disk made exFAT, FAT32 and ext4 in turn by mkfs in the system,
  each mounted by the system's driver, written, mounted again and read
  back, mkfs refused while it is mounted; then a GPT made by `partition`
  with FAT32 and ext4 partitions made by mkfs, mounted, written and
  measured; image files made on the system volume; afterwards the host
  checks the partitions (e2fsck on the ext4 one with what the system
  wrote, fsck.fat and the hidden sectors on the FAT32 one) and the image
  files (taken out of the system disk with debugfs).
