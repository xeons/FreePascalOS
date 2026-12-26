# File systems

<!-- summary: Block cache, discard, ext4 journal, NTFS and the write policy, change notification, mounts, tmpfs, FAT/exFAT owners, file times -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## File systems

The VFS (`kernel/filesystems`) has three parts:

- `FileSystem.Types` defines the driver contract: a `TFileSystemDriver`
  record of routines (probe, mount, lookup, read directory, read file, read
  symbolic link, release node) and the node, volume and status types.
- `FileSystem.Volumes` keeps the driver list and the mounted volumes.
- `FileSystem.Files` resolves paths and implements open files (objects of
  type `File`).

Nodes are shared: every node a driver hands out goes through a node cache
(keyed by a per-volume node number), so all opens of one file see the same
size and each other's writes, and a file that is open cannot be removed.
Every driver call holds the volume's lock.

The namespace is a single tree. The root lists the mounted volumes, each a
directory named after its block device: `/disk1p7/docs/readme.txt`. Paths
are absolute; `.` and `..` are resolved textually first. Symbolic links are
followed up to 8 deep, and an absolute link target is resolved from the
root of the link's own volume (for a volume mounted at a directory: of
the volume at the top of its chain of mounts, normally the system
volume, so `/bin/sh` in a link on `/tmp` means the system's). The system
volume is also found by the name `system` (`/system/...` in the kernel,
`/volumes/system/...` for programs), an alias that is not listed.

Drivers (each split into Structures / Volume / Write units plus a main
unit; ext also has Blocks and Directories):

| Driver           | Formats               | Notes                                                  |
|------------------|-----------------------|--------------------------------------------------------|
| `FileSystem.Fat`   | FAT12, FAT16, FAT32 | VFAT long names with generated `~N` short names, NT lower-case flags, all FAT copies kept in sync, FSInfo free count |
| `FileSystem.ExFat` | exFAT               | contiguous ("no FAT chain") and chained files, allocation bitmap, entry set checksums and name hashes, up-case table lookup, volume dirty flag |
| `FileSystem.Ext`   | ext2, ext3, ext4    | block maps and extent trees of any depth, htree indexed directories, 64-bit, flex_bg, META_BG, all metadata checksums, fast and slow symlinks, holes |
| `FileSystem.Ntfs`  | NTFS 3.1            | read-only by default (see "NTFS" below); attribute lists, sparse and LZNT1-compressed streams, B+ tree indexes collated by `$UpCase`, reparse points as links |
| `FileSystem.HfsPlus` | HFS+, HFSX        | read-only by default (see "HFS+ and HFSX" below); catalog, extents overflow and attributes B-trees, hard links, decmpfs compression, journal |
| `FileSystem.Apfs`  | APFS                | reads only (see "APFS" below); one volume of the container, hashed names, sparse, cloned and compressed files |

FAT long names and exFAT names are UTF-16 on disk; `Runtime.Unicode`
converts. Malformed UTF-8 in a name (overlong forms, surrogates, code
points past U+10FFFF, stray or missing continuation bytes) becomes
U+FFFD, so no lone surrogate reaches the disk (`make unicode-test`, on
the host).

Removing a file that is still open removes only its name: the open file
goes on reading and writing, and its storage is freed when it is closed
for the last time (the driver routines `RemoveOpenNode` and
`FinishRemoval`; the node leaves the node cache at once, so a new file
with the same node number is not confused with it). On ext3/ext4 such a
file goes on the orphan list in the superblock in the same transaction,
and mounting frees orphans a crash left behind (`FileSystem.Ext.Orphans`).
The orphan list is linked through the inodes' deletion-time field, so
e2fsck reads a deletion time smaller than the inode count as a link of a
damaged list: a freed inode's deletion time is the wall clock but never
earlier than the inode count or the volume's creation or last write time
(`EarliestDeletionTime`), as the clock starts at zero on machines without
a real-time clock (an AArch64 machine whose firmware does not tell the
time: see `TBootInformation.FirmwareTime`).
Renaming onto an existing name replaces it as on Unix (a file replaces a
file, a directory an empty directory); on ext3/ext4 the removal and the
rename are one transaction (`BeginAtomicChange` / `EndAtomicChange`). In a
directory with the sticky bit (`/tmp`), only the owner of a name, of the
directory or root may remove or replace it.

**Advisory locks** (`FileSystem.Locks`), as flock gives them: a shared
or an exclusive lock on a whole file or directory, asked for with
`CallControlHandle` (`ControlLockFile` with `FileLockShared` or
`FileLockExclusive`, and `FileLockNoWait` not to wait;
`ControlUnlockFile`; `LockFile` and `UnlockFile` in `Sys.Files`). A
lock belongs to the open file - every handle duplicated from it - and
lasts until it is given up or the open file's last handle is closed, so
a program that ends gives its locks up. Any number of shared locks or
one exclusive lock; asking for the other kind first gives up the one
held. Locks only hold back other lock requests, not reads or writes. A
shared lock needs read permission on the node, an exclusive one write
permission, so programs that may only read cannot hold writers up. The
state lives with the node (shared by every open of it through the node
cache), made with the first lock and freed when nobody holds or waits
for one; one mutex covers every lock state. Waiting is alertable (an
ended program stops waiting, `ErrorInterrupted`); each release signals
a synchronization event that wakes one waiter, which looks again; one
let in to a shared lock passes the signal on. The request references
the open file while it runs, since another thread may close the handle
during a long wait. The settings library takes its writers' lock this
way (see "Settings").

### The block cache

**Syncing one file.** Every dirty line carries a tag: whose change
dirtied it (`CachedWriteTagged`). The VFS names the node a driver call
changes (`BeginNodeChange`/`EndNodeChange` in `FileSystem.Types`, the
volume's `ChangeTag`, read by `VolumeWrite`): a file for writes, size
changes and attribute changes, the directory for creating and removing
names, and "shared" for renames and hard links (two directories, or a
directory and an inode). A line dirtied by a second change becomes
shared too. `FlushCachedTag` writes back only the dirty lines of one
tag and the shared ones (those dirty when it began), then flushes the
device; `SyncFile` (CallSyncHandle, fsync and fdatasync) first writes
the file's pages kept by shared writable mappings back to it (the file
sync hook of `Processes.MappedFileChanges`), so one program's fsync
leaves other files' dirty blocks to the background writer. On ext3/4
the driver's `SyncNode` commits the journal's running transaction when
it holds the file's inode, which writes the whole device out (see "The
ext3/ext4 journal"); ext2, FAT and exFAT gain the most. Memory volumes have nothing to write.

**Size.** The block cache (`Io.BlockCache`, 4 KiB lines) starts at its
minimum and takes a new line for a miss, instead of reusing the least
recently used one, while it is below its maximum and twice the low
watermark of memory is free (see "Memory pressure and running out"). By
default the maximum is half the memory free when the cache starts and
the minimum 4 MiB (a sixteenth of the free memory on a machine with very
little, at least 256 KiB); the kernel options `blockcache=MIB`
(maximum), `blockcachemin=MIB` and `blockcacheshare=PERCENT` change
that, and the maximum stays below 90% of the free memory
(`Io.BlockCacheSizing`, checked on the host by `CachePolicyTest`). Under
memory pressure its shrinker gives clean lines back, least recently used
first, down to the minimum; asked hard it writes the dirty ones back
first. Line records come in chunks of 256 (`Io.BlockCacheLines`), a
chunk freed once none of its records holds a page; the hash table is
sized for the maximum. No kernel heap memory is allocated with the cache
lock held, so an allocation that must reclaim never finds the cache
locked by itself. None of the file systems relies on the cache's size:
they hold lines only for the length of a call, and the ext journal keeps
its own copies.

**Pages for mappings.** `PinCachedPage` hands out a line's page itself,
pinned and locked (for file mappings that page in through the cache): a
mapping takes a reference to the physical page, and the cache never
reuses a page someone else holds - such a line gets a fresh page and the
cache drops its own reference.

**Reports.** The kernel shell's `cache` shows the size, its bounds, the
dirty lines, hits and misses with the hit rate, lines grown, given back
and discarded; `CallGetBlockCacheStatistics` (169) gives the same as a
`TAbiBlockCacheStatistics` (with the bytes the file systems queued for
discarding and the disks were told to discard), which `free` and
`sysinfo` ("Disk cache") show.

The block cache writes back:

- **Writes** only dirty a line. Dirty lines reach the disk when
  `FlushCachedDevice` is called (which then also sends the disk a flush),
  when the background writer (the `CacheWriter` thread) finds them dirty
  for more than a second, before their line is reused, or when the
  shrinker needs their memory. Dirty lines are kept on a list in the
  order they became dirty, so the writer looks at no clean line, and a
  flush writes only the lines dirty when it began (never waiting on
  lines dirtied while it runs). A batch is one device's lines in
  ascending order, which is also the order their locks are taken in.
  Everything
  that needs data durable or ordered flushes: the ext journal around its
  commit blocks, exFAT after marking the volume dirty, syncing (including
  before `test-exit`), and raw disk access.
- **Locking.** The cache lock only covers the hash table, the recency list
  and which part of a device each line holds, and is never held across
  I/O. Each line has its own mutex for its data and I/O, so different
  disks (and different lines) are read and written in parallel. A line's
  mutex is only taken while the line is pinned, so choosing a line to
  reuse never waits.
- **Reading ahead.** Read misses on consecutive lines of a device read up
  to 16 more lines in the same request.

### Discarding freed space

When the ext, FAT or exFAT driver frees blocks or clusters it queues their
byte range (`FileSystem.Discards`); ranges are batched per volume, merged
when they touch (`FileSystem.DiscardRanges`, 128 a batch), and sent by
the cache writer each round (about twice a second), when volumes are
synced, and when a batch fills. A block must never be discarded while
the disk could still name it in use after a crash, so a batch goes out
only after the cache was flushed (the metadata that freed it is durable),
and on a journaled ext volume a range waits until the transaction that
freed it has committed (a failed transaction drops it). A block freed
and allocated again before its discard went out must not be discarded:
every allocation cancels its range first, under the volume's discard
lock, which is held while a batch goes out (sending never takes a volume
lock). Before the disk gets a range, the cache forgets the lines lying
wholly inside it, dirty or not. Volumes discard if their disk can and
the kernel option `discard=off` is not given (`TVolume.Discards` is nil
otherwise). A volume going away (unplugged or unmounted) gives its batch
back with its driver data (`DetachVolumeDiscards`), after unmounting
sent what was pending.

`fstrim [-v] MOUNTPOINT...` (`CallTrimVolume`, 168, root only;
`FileSystem.Trim`) discards all of a volume's free space: with the
volume locked, synced and the cache flushed, the driver walks its free
space (`TFileSystemDriver.TrimFreeSpace`: the ext block bitmaps, groups
whose bitmap is still uninitialized left alone; the FAT; the exFAT
allocation bitmap) and every free run goes to the disk.
`scripts/test-memory-pressure.sh` checks that the sparse image files of
an NVMe disk (ext4, batched discards) and a virtio disk (FAT16, fstrim)
attached with `discard=unmap` shrink back after a 24 MiB file was
written and removed.

ext volumes are mounted read-only if they use features the driver
cannot keep consistent (multiple-mount protection, an unknown case
folding encoding, quota files it cannot use), and when fast commits
would have to be replayed on a volume with bigalloc, quotas or
encryption (the replay writes names and blocks the plain way).

**Bigalloc** (ext4's clusters of 2^n blocks, `FileSystem.Ext.Allocation`):
the bitmaps have a bit per cluster, the group descriptors count free
clusters and the superblock free blocks. A file's logical cluster lives
in one physical cluster at the same offset (block `l` of a file is at
`l mod ratio` within its cluster): a new block goes into the cluster its
neighbours already took (`ListClusterOf`), else a fresh cluster is
taken, and `i_blocks` grows by a whole cluster. Each extent tree or
attribute block takes a cluster of its own. A cluster is freed when no
block of the file is left in it (truncation keeps the cluster a kept
block shares). Block-mapped files cannot hold clusters. The superblock
geometry is checked (clusters per group times the ratio is the blocks
per group, a cluster at most 2^16 blocks, the first data block 0, which
puts the group descriptors after block 0 even with 1 KiB blocks). The
`bigalloc` scenario fills and frees files sharing clusters, and e2fsck
checks the result.

**Quotas** (`FileSystem.Ext.QuotaFile`, `FileSystem.Ext.Quota`; ext4's
quota and project features): the user, group and project quota inodes
the superblock names hold the version 2 (revision 1) quota format: a
header, a radix tree four levels deep (a byte of the id per level) of
1 KiB blocks, and data blocks of 72-byte records with the limits and
the use (space in bytes, inodes). Every allocation and free charges the
owner's, group's and project's records (`ChargeNode`, from the block
count changes and inode allocation), creating records as needed, so
e2fsck finds the use it counts. Hard limits are enforced, and soft ones
once their grace time (from the quota file) is over: a write past them
or a new inode fails with `StatusNoSpace` (there is no quota status).
Root is not exempt. Files and folders in a folder with the project
inherit flag get its project; names move into such a folder only from
the same project (`StatusCrossesVolumes`, Linux's EXDEV). Owner and
group changes move the use. The quota files' writes are journaled.
Damaged quota files (header, sizes, tree pointers, free lists) make the
volume read-only or the change `StatusCorrupted`. The `quota` scenario
writes against limits make-images.py put in the files, moving the
stand-in clock past a grace time.

**Encryption** (`FileSystem.Encryption`, `FileSystem.EncryptionKeys`,
`FileSystem.Ext.Encryption`, `FileSystem.Ext.EncryptedNames`; ext4's
encrypt feature with Linux's fscrypt version 2 policies): AES-256-XTS
for contents (the tweak is the logical block number), AES-256-CTS-CBC
for names and link targets (zero IV, names padded with NULs to the
policy's 4-32 bytes and at least 16), and per-file keys derived with
HKDF-SHA512 from the master key and the 16-byte nonce in each inode's
context (the attribute "c" of index 9 in the inode, so inodes larger
than 128 bytes; `FileSystem.Ext.InodeAttributes` reads and adds such
in-inode attributes for this and for inline data). The ciphers are in
`kernel/cryptography` (constant-time AES with a computed S-box, XTS,
CTS-CBC, SHA-256, SHA-512, HMAC, HKDF; `make kernel-crypto-test` checks
them against FIPS 197, IEEE 1619, RFC 3962 and RFC 4231 vectors and
answers from Python's hashlib and openssl). Master keys are added and
removed by root through `CallEncryptionRequest` (321, Abi.Encryption.inc,
`Processes.EncryptionCalls`; one store for the whole system, where
Linux has one per file system); the store keeps the HKDF pseudorandom
key, never the key, and identifiers are derived as Linux does. The same
call lets a folder's owner give an empty folder a policy and anyone read
a policy (`TFileSystemDriver.SetEncryptionPolicy`,
`GetEncryptionPolicy`, `FileSystem.EncryptionPolicies`); the
`encryption` command adds keys and sets policies. New files, folders
and links in an encrypted folder get its policy with a random nonce; an
unencrypted file or one of another policy cannot be moved or linked
in (`StatusCrossesVolumes`). Without its key a folder lists no-key
names (base64url of the ciphertext, or of its first 149 bytes and the
SHA-256 of the rest), which find their files (by hash, or for long ones
by a search of every block) and can be removed; reading, writing and
creating there fail with `StatusAccessDenied` (Linux's ENOKEY). Node
keys are derived on first use and dropped when the key store changes,
so a removed key stops working on the next access, open files
included. Only those modes and no optional flags (direct keys,
inode-number IVs) are supported; folders both encrypted and
case-insensitive are refused, and a block of zeros on disk is taken as
a block just allocated (plain zeros) when part of it is written. The
images are encrypted by `make-images.py` with its own reference
(`fscrypt_reference.py`: hashlib, hmac and the openssl command), and
the `encryption` scenario reads them with the key, writes new files,
folders and links (partial blocks, holes, cuts), sets policies, moves
files, then removes the key and works through no-key names; e2fsck then
checks names, policies and links on a volume with metadata checksums.

**Indexed directories** (htree, `FileSystem.Ext.DirectoryIndex`) are read
and written. The name hashes (`FileSystem.Ext.DirectoryHash`: legacy,
half-MD4 and TEA, signed and unsigned, and SipHash for encrypted
case-folded folders) are checked against `debugfs dx_hash` answers by
`make file-system-image-test`. A name goes into the leaf its hash
selects; a full leaf is split at the middle of its hashes (equal hashes
stay together, the continuation bit marks a split inside a run), a full
index node is split or, when the root is full, the root's entries move
to a new node below it, up to two index levels (three with large_dir).
A folder with one full linear block becomes indexed when the volume has
the dir_index feature, as Linux does. Lookups that find a damaged index
(bad levels, counts, children past the folder, checksums) read the
folder linearly instead; adding or removing a name in such a folder
reports `StatusCorrupted`. Folder blocks are checked against their
checksums (leaf tails and index tails) when read.

**Metadata checksums** (`FileSystem.Ext.Checksums`) are checked on
everything read: a superblock whose checksum is wrong is refused (as
Linux does); a damaged group descriptor makes the volume read-only, and
the inodes of its group `StatusCorrupted`; inodes (but those all zero,
never used), block and inode bitmaps (but those of groups marked never
written), extent tree blocks, folder blocks and extended attribute
blocks with a wrong checksum are `StatusCorrupted`. Allocation passes
over groups whose descriptor or bitmap is damaged.

**Inline data** (`FileSystem.Ext.InlineData`): files and folders kept in
their inode are read, the first 60 bytes from the block array, the rest
from the `system.data` attribute in the inode (folders: the parent's
number, then records in both places). To be changed (written, cut, a
name added or removed) they are moved to a block first, as Linux does
once inline data no longer fits; moving an inline folder elsewhere only
rewrites its parent's number. The attribute area is checked (entries
and values inside the inode, a list that ends, a size the data holds).

**The orphan file** (`FileSystem.Ext.OrphanFile`, ext4's orphan_file,
which mke2fs 1.47 turns on by default): a file removed while open goes
into a free slot of the orphan file (its blocks are arrays of inode
numbers, each with a magic number and a checksum over the inode number,
generation and block number) rather than on the classic list through
the inodes; the superblock carries orphan_present while any slot is
used. At mount both the classic list and the file's slots are settled.
A damaged orphan file (wrong magic or checksum, a block unmapped, a
size that is not whole blocks) is not used, and slots naming reserved
inodes are only cleared. The `orphans` scenario removes open files,
closes some and leaves the rest for the next mount, on volumes with the
file, without it, and on ext3.

**Case-insensitive folders** (`FileSystem.Ext.DirectoryNames`, ext4's
casefold feature): in a folder with the casefold flag, on a volume whose
encoding is utf8-12.1, names match when their foldings are equal, and
the htree hash is that of the folded name. `Runtime.CaseFold` folds as
Linux and e2fsprogs do, with Unicode 12.1 only (the version the on-disk
encoding names): full case folding and canonical decomposition until
nothing changes, Hangul syllables by formula, default ignorable code
points dropped (assigned or not), combining marks in canonical order;
characters newer than 12.1 stay as they are. Its tables
(`Runtime.CaseFoldData`) are written by `scripts/unicode-casefold.py`
from the UCD files `unicode-properties.py` downloads, limited to what
12.1 assigned (case folding, decompositions and combining classes of
those never change). A name that is not UTF-8 matches only itself and
is hashed as it is; with strict encoding it cannot be added there.
Folders made in a casefold folder get the flag. Name lookups take a key
from the heap (`OpenNameKey`), as the folding buffers are too large for
a kernel stack. An unknown encoding leaves the volume read-only. The
hash known answers (`debugfs dx_hash -c -e utf8`) cover lengthening
foldings, decompositions, marks out of order, Hangul, ignorables and a
character newer than 12.1; the `casefold` scenario's result is checked
by e2fsck, which recomputes the folded hashes.

**Allocation** (`FileSystem.Ext.Allocation`): block and inode bitmaps
with their group counters; `ClaimBlocks` and `ClaimInode` mark given
ones in use (fast commit replay), and `InodeIsInUse` reads an inode's
bit.

**Attribute blocks** (`FileSystem.Ext.AttributeBlock`): when an inode is
freed, its extended attribute block loses a reference and is freed with
the last one. The driver writes no attributes of its own.

**Extent trees** (`FileSystem.Ext.ExtentList`) are loaded whole into a
sorted list of extents, changed, and written back as a tree as deep as
the list needs: up to four extents in the inode, then leaves in order
under an index in the inode, then index blocks, up to depth 5. Tree
blocks keep their level where they can and are written only when their
contents change, so appending changes the last leaf and the index above
it; truncating frees leaves and makes the tree shallower again. If the
volume has no room for the tree's own blocks, the data blocks the call
took are given back and the tree is as it was. Reading walks the tree
for each block (binary search per node) and keeps the last extent it
found in the node.

**Damaged disks.** USB sticks are mounted as soon as they arrive, so the
drivers take whatever is on a disk as untrusted: a damaged or hostile
volume may be refused, mounted read-only or answer `StatusCorrupted`,
never more. In particular:

- ext: the superblock's geometry is checked at every mount (also the one
  after a journal replay): blocks of 1 to 64 KiB, block and inode
  bitmaps of one block (blocks and inodes per group at most 8 x the
  block size), the first ordinary inode at least 11, inode and block
  counts that fit the groups and the device. Directory names are at most
  255 bytes (also on volumes without the file type feature, whose name
  length has 16 bits); extent headers hold no more entries than their
  node and no deeper trees, each tree block is exactly one level below
  its parent (so a loop is caught), lies inside the volume and has the
  right checksum, extents are in order, and a tree has no more blocks
  than its inode owns; htree indexes are bounded the same way; bitmap blocks and inode numbers are range
  checked; sizes past the last 32-bit block are refused rather than
  truncated. The orphan list is measured first (tortoise and hare, at
  most 65536 entries) and never names a reserved inode such as the
  journal. Journal recovery looks revoked blocks up in a hash table and
  log blocks by binary search, and refuses journals past 16M blocks.
- FAT: tables too small for the clusters, a FAT32 active table that does
  not exist and cluster counts reaching the FAT32 end-of-chain values are
  refused; a long name part numbered 0 starts no name. exFAT: the boot
  sector's sector and cluster sizes, cluster count, FAT length and the
  cluster heap's end on the device are checked at mount, and so is the
  allocation bitmap's size; contiguous runs are summed in 64 bits and
  files are no larger than the cluster heap.
- Boot sectors: a FAT boot sector is used only if the layout it
  describes holds together; a damaged FAT32 one falls back to the copy
  at the sector `BPB_BkBootSec` names (or sector 6), tried for sector
  sizes from 512 bytes to 4 KiB, which must describe a FAT32 volume
  that fits the device on a device without an ext or exFAT signature
  (`FileSystem.Fat.BootSector`). FAT12 and FAT16 keep no copy and are
  refused. exFAT checks the boot region's checksum (sectors 0-10 against
  sector 11, as Linux does) besides the geometry, and falls back to the
  backup region at sector 12 (`FileSystem.ExFat.BootRegion`). The
  driver sets `TVolume.UsedBackupBootSector`, the mount is logged as
  such, and a volume mounted writable from the copy has the main one
  written back from it; read-only it stays as it is.
- Both: a cluster chain longer than the volume is `StatusCorrupted`, as
  is a FAT folder past 65536 records or an exFAT folder past 256 MiB, so
  a chain that loops without an end marker no longer holds the volume
  lock for ever. exFAT clears its dirty mark only between two cache
  flushes.

`make file-system-image-test` (`tools/FileSystemImageTest`) builds the
three drivers for the host on stand-ins for the block cache, heap, clock
and mutexes, and runs them on disk images `make-images.py` makes with
`mke2fs`, `mkfs.fat`, `mtools` and `mkfs.exfat`: valid ones, copies with
one specific kind of damage each (expected to be refused, read-only or
`StatusCorrupted`; `backup` for a damaged main boot sector: mounted
from the copy, and from the repaired main one the second time), and
copies damaged at random (`--fuzz`, aimed at
the bytes that are not zero, the images' metadata). Each image is
mounted, walked, written to, unmounted and mounted again; the heap
stand-in's guard areas catch writes outside a block, and its count of
blocks leaks; the cache stand-in reports a loop as a hang. Two images
(`ext4-fill.img` with groups of 1024 blocks, `ext2-fill.img`) are also
filled with one file until a write is refused: the free space the
driver reported must all be written (but for the file's block map), and
none be left. Every ext image written by a clean, fills or scenario run
is then checked with `e2fsck -fn` (an image it does not pass is kept as
`after-NAME.img`; `FS_IMAGE_KEEP=1` keeps them all). Scenarios
(`ExtScenarios.pas`) drive one feature hard: `htree` adds thousands of
names to an indexed folder (to two index levels), removes and renames a
part of them, within and across folders; `deep-extents` writes every
other block of a 3000-block file (a tree two levels deep) and truncates
it back; `inline` reads inline files and folders (one of them going on
into the attribute, put together with debugfs) and changes each;
`journal` mounts a volume whose journal holds a transaction debugfs
wrote (plain, v1, v2 and v3 checksums, 32 and 64-bit tags, a fast
commit area, a journal device), then leaves its own last commit in the
log as if the machine stopped, and `e2fsck` must replay that log to the
same files; `fast-commits` mounts a volume with fast commits to replay
(synthesized by `make-images.py`, which first has `e2fsck` replay them
to the expected files, so they are what Linux writes). Crafted images
damage one checksummed structure each, htree roots, extent tree blocks,
inline attribute areas and fast commits (checksums right, contents
hostile or damaged at random); `casefold` looks names up in other cases
and normalization forms in a small and an indexed case-insensitive
folder, adds hundreds (splitting leaves), removes some by another case;
`bigalloc`, `quota` and `encryption` are described with their features
above. An image with `IMAGE.journal` next to it
gets that as a second block device (a journal device; `e2fsck -j`);
`FS_IMAGE_DEBUG=1` shows the drivers' messages.

The ext driver takes blocks from groups mke2fs left with
`BLOCK_UNINIT` (the empty groups at the end of a volume, whose block
bitmaps were never written) by making the bitmap first, as ext4 does:
the bitmaps and inode tables of any group that lie in the group (flex_bg
keeps them in the first groups), and at its start the superblock backup
with the descriptor and reserved descriptor blocks; these must come to
what the descriptor counts as used, or the group is left alone. Before,
such groups counted as free space that could not be written: the system
disk refused writes with 40 MiB still free (five groups of 8192 blocks).

### The ext3/ext4 journal

ext3 and ext4 volumes are written through their journal (JBD2, the file of
inode 8, or a device of its own), in "ordered" mode. The units:
`FileSystem.Ext.Transactions` (calls joining the running transaction,
when it is due, reading and writing through it),
`FileSystem.Ext.RunningTransaction` (its tables),
`FileSystem.Ext.CommitWriting` (committing, checkpointing, resetting the
log, the needs-recovery mark) and `FileSystem.Ext.JournalLog` (the
journal record and its I/O).

- **Transactions.** Every driver call that changes the volume joins the
  running transaction (`FileSystem.Ext` wraps the write entry points in
  `BeginTransaction` / `EndTransaction`). All of the driver's disk
  accesses go through `ExtRead`, `ExtWriteMetadata` and `ExtWriteData`.
  Metadata blocks (inodes, bitmaps, group descriptors, the superblock and
  its free counters, directory, extent and block pointer blocks, symbolic
  link targets) are not written in place: each changed block is copied
  into the transaction (found again through a hash table), and reads see
  the copy. File data is written in place right away.
- **Group commit.** A transaction gathers the calls of a few seconds, as
  jbd2's does, and is committed when one of these comes first:
  - it is older than the commit interval: 5 seconds, or the mount option
    `commit=SECONDS` (up to a day; `mount -o remount,commit=N` changes it).
    The end of a call checks; on a volume nobody writes any more, the
    block cache writer's round (twice a second) commits it
    (`FileSystem.Ext.CommitTimer`, which only tries the volume lock,
    `TryAcquireMutex`, and leaves a busy volume to its running call);
  - at the end of a call it holds three quarters of the blocks or revoke
    records a transaction may hold, or 16384 ranges of freed blocks;
  - fsync or fdatasync of a file whose inode it holds (`SyncNode`): the
    file's data, inode, its name and everything else changed since the
    last commit become durable together;
  - the volume is synced: `sync`, unmounting, remounting
    read-only, shutting down and suspending all reach `Driver.Sync`, whose
    `MarkJournalClean` commits first;
  - the allocator finds no free block but those the transaction freed.
- **Commit.** The blocks go to the log after a descriptor block, followed
  by a revoke block if needed. Then the disk is flushed, the commit block
  written and flushed again; from then on the change survives a crash.
  Those two flushes are all a commit costs: when the journal superblock
  or the needs-recovery mark change (the first commit after the volume
  was clean, a reset log) they are written before the first flush and go
  with it. Then the blocks are written in place through the cache. In
  ordered mode the first flush is also what puts the file data written in
  place on the disk before the commit that makes it part of a file, so a
  committed file never points at stale data. That is also why jbd2's
  `async_commit` (no flush before the commit block, recovery checking the
  transaction's checksum instead) is not used: no checksum covers the
  data. No FUA write is used for the commit block; the disk drivers send
  none.
- **Freed blocks.** File data written in place must never land in a
  block whose free is not committed yet: after a crash the block would
  still belong to its old file, or have an older metadata copy replayed
  over it. So the blocks a transaction frees are kept in a set of ranges
  (`FileSystem.Ext.FreedBlocks`) and the allocator passes over them until
  it commits, as ext3's allocator did with jbd2's committed bitmaps.
- **The log** holds transactions one after another and is reset to its
  start when the next one does not fit. Recovery replays everything since
  the reset, so freeing a block that is in the log adds a revoke record:
  the old metadata copy must not overwrite whatever the block holds now.
  Resetting flushes first (every checkpoint on the disk before the log
  that could replay it is given up). While the log holds anything, the
  superblock carries the needs-recovery feature and the journal
  superblock names the log's start. Syncing or unmounting commits,
  flushes, then empties the journal and clears the mark together and
  flushes again; the kernel syncs every volume before `test-exit` leaves
  the emulator.
- **Recovery** (`FileSystem.Ext.JournalRecovery`) runs when a writable
  volume that needs it is mounted. It makes three passes: scan for the
  last valid commit, collect revoke records, replay the logged blocks.
  The volume is then mounted afresh. A volume mounted read-only is not
  replayed.
- **Formats** (`FileSystem.Ext.JournalFormat`): plain journals and
  journals with v3 checksums (CRC32C on every descriptor, revoke and
  commit block and on every logged block), 32 or 64-bit block numbers, and
  escaped blocks that start with the journal's magic number.
  `FileSystem.Ext.Journal` switches on the revoke feature, and 64-bit
  block numbers on 64-bit volumes, as Linux does. v2 checksums are v3's
  with 16-bit tag checksums (the tags two bytes longer than plain ones);
  v1 checksums are one CRC-32, computed most significant bit first
  (`Crc32BigEndianUpdate` in `Runtime.Checksums`), in each commit block,
  over the transaction's descriptor and logged blocks as logged (a commit
  without one is taken only before the first that has one). All are
  replayed and written. Version 1 superblocks are replayed, but the
  volume stays read-only.
- **Fast commits** (ext4, `FileSystem.Ext.FastCommit`): the journal's
  last blocks (the superblock's count, 256 if none; the first of them
  unused) hold fast commits, and the log wraps before them. A fast commit
  is a run of little-endian tags (head, inode, add range, delete range,
  create, link, unlink, pad, tail), never crossing a block, ending in a
  tail with a CRC32C seeded with zero; only tags of the transaction after
  the last full commit, up to the last good tail, count. Recovery replays
  the log, then, if there are fast commits, leaves the journal and the
  needs-recovery mark alone: the volume is mounted (writable, without its
  journal), `FileSystem.Ext.FastCommitReplay` applies the tags in place,
  the log is closed and the volume mounted afresh. Replay is repeatable:
  an inode tag keeps the extent tree on the disk (a new inode starts with
  an empty one), range tags map and unmap extents (`MapListRange`,
  `UnmapListRange`), names are added or removed only if not already, the
  link count follows, and an inode losing its last name is freed. Blocks
  that range tags map are claimed first, so new tree blocks never come
  from them, and everything the changed inodes map is claimed at the end.
  On a volume that cannot be written the fast commits stay in the
  journal (read-only). The driver writes full commits only, and clears
  the area's first block before writing, so nothing stale is replayed
  later.
- **A journal device** (the superblock names no inode, only the journal's
  UUID): `BlockDeviceAt` is searched for an ext superblock with the
  journal device feature, that UUID and the volume's block size; its
  journal superblock (in the block after the ext superblock) must name
  this volume as its one user. Journal block numbers are then the
  device's, and `ReadJournalBytes`, `WriteJournalBytes` and
  `FlushJournal` (which flushes both devices) reach it. Absent, or
  write protected, the volume stays read-only and is not replayed.
- **Limits.** A transaction holds at most a quarter of the log (at most
  2048 blocks, 8 MiB of copies at 4 KiB). A single call that changes more
  commits part way, so a crash in between can leave it half done (as
  Linux does for long truncates).
- **Speed.** Committing once per call cost two device flushes for every
  file created or written (about 25 ms a file under fsstress); the
  installer's 500 MiB system copy ran at 0.5 MB/s on a QEMU disk whose
  flushes reach the host's disk (over 15 minutes; about 2 minutes with
  QEMU's `cache=unsafe`). With group commit the whole `setup` takes about
  20 seconds on that disk without `cache=unsafe` (see "Tests" in
  installer.md).

The flush is a new I/O request, `IoFunctionFlush`. AHCI sends it as FLUSH
CACHE EXT, and `FlushBlockDevice` sends it to the disk holding a
partition. The disk statistics filter counts flushes.

`make test` builds a GPT test disk (`scripts/make-test-disk.sh`) with one
partition per format and the same files on each. The kernel reads every one
of them (`Kernel.FileSystemTest`), then writes to each one
(`Kernel.FileSystemWriteTest`). The writing only happens with the kernel
option `fstest`, which the main test passes; other boots leave test
volumes alone, since the write test changes them and leaves journaled
ones read-only until the next boot (the simulated crash below).
Afterwards `scripts/verify-test-disk.sh`
checks every partition on the host with the format's own consistency
checker and reads the written files back through independent
implementations.

### NTFS

`FileSystem.Ntfs` (split over `FileSystem.Ntfs.*`, the list in the
main unit) reads NTFS 3.1 as Windows XP to 11 write it, and writes it
when allowed. It follows ntfs-3g (GPL-2.0-or-later) where it does what
Windows does; Linux's ntfs3 and old ntfs drivers (GPL-2.0-only) were
only read for behaviour, never translated.

- **Probing and mounting.** A boot sector with the OEM name `NTFS    `
  and sane geometry (sector size 256-4096, cluster up to 2 MiB, record
  sizes as clusters or 2^-n), whatever the partition type (MBR 0x07, GPT
  basic data), so `/volumes` and automounting find it like the other
  formats. `$MFT`'s own record is read first (its runs map the rest of
  the MFT, through an attribute list if it has one), then `$MFTMirr`
  compared with the first records (a mismatch keeps it read-only),
  `$Volume` (label, version, flags), `$UpCase`, `$Bitmap` and the root.
- **Records.** Every MFT record and index block has its update
  sequence (fixups) checked and undone on read and applied on write.
  Attribute lists (`$ATTRIBUTE_LIST`) gather a file's attributes from
  extension records; a stream may be spread over several extents, each
  with its own run list. Resident and non-resident values, holes
  (sparse runs read as zeros), the initialized size (beyond it zeros)
  and LZNT1 compression (16-cluster units; `FileSystem.Ntfs.Compression`)
  are read.
- **Directories.** `$INDEX_ROOT` and `$INDEX_ALLOCATION` with the
  `$I30` B+ tree, names compared through the volume's `$UpCase` table:
  lookups ignore case (an exact match first), listings skip the DOS 8.3
  duplicates (a name in the DOS name space only) and the system files
  (records below 16: `$MFT`, `$Extend` and the rest).
- **Kinds.** A reparse point that is a link (symbolic links, junctions
  and mount points, WSL symbolic links) is a symbolic link; an absolute
  Windows target (`\??\C:\dir\file`) points into the same volume
  (`/dir/file`). Other reparse points (deduplicated, cloud or WOF files,
  whose data lies elsewhere) are `NodeKindOther` and cannot be read
  (`StatusUnsupported`); encrypted (EFS) files read as
  `StatusAccessDenied`.
- **Owners and times.** As on FAT and exFAT, nodes get the owner and
  permissions of the mount options (`HasNoOwners`), the read-only
  attribute taking the write permissions away; times come from
  `$STANDARD_INFORMATION` in 100 ns units.

**Writing** (only when allowed, below, and only a volume Windows left
clean, `FileSystem.Ntfs.Journal`, as ntfs-3g decides it): the volume is
not marked dirty, `$LogFile`'s newer restart area says it is clean (or
the log is empty) and is not version 2.0 (which Windows writes with
Fast Startup), and `hiberfil.sys` does not start `hibr`. Otherwise it
stays read-only with the reason logged. This driver does not write the
journal: before the first change of a mount the volume is marked dirty
and `$LogFile` emptied (all `$FF`, as ntfs-3g resets it), and `Sync`
marks it clean again, so Windows starts a new log and runs chkdsk only
if the system went down in between. Writing covers creating files and
folders, writing, extending and truncating (resident values move out of
their record when they grow), renaming (a new `$FILE_NAME` and index
entry, the old ones dropped with any DOS name), removing (also while
open) and setting the read-only attribute and times. MFT records come
from the MFT's bitmap (the MFT grows when full), clusters from
`$Bitmap` near the file's last cluster; index entries are added and
removed in the B+ tree with node splits, the root moved out into an
index block when it outgrows the record, and empty leaves taken out
(`FileSystem.Ntfs.IndexEdit`, after ntfs-3g's index.c). New records get
`$STANDARD_INFORMATION` with the volume's default security id, or a
resident security descriptor granting everyone access where the root
has none (volumes made by mkntfs). Not written yet (StatusUnsupported,
see TODO.md): compressed or sparse streams, streams spread over several
extents, symbolic links, hard links.

`make file-system-image-test` builds NTFS images with mkntfs and ntfscp
(ntfs-3g) and `scripts/ntfs-tool.py`, which makes what ntfs-3g cannot
without mounting through FUSE (folders, compressed and sparse files,
reparse points, DOS names, `$LogFile` and `$Volume` states) and checks a
volume afterwards (`check`: the MFT and cluster bitmaps against what the
records use, every index tree sorted and balanced with its entries
matching the records' names). The images cover hundreds of names added,
renamed and removed (index splits), data growing out of a record,
compressed, sparse, encrypted and link files, and dirty, unclean-log,
Fast Startup and hibernated volumes (read-only); after writing, `check`
and `ntfsls` must accept the image. The test disk has an NTFS partition
too: read, held read-only, then written with writing allowed
(`Kernel.FileSystemWriteTest`), and checked on the host with
`ntfs-tool.py check` and `ntfscat`.

### HFS+ and HFSX

`FileSystem.HfsPlus` (split over `FileSystem.HfsPlus.*`) reads HFS+ and
HFSX as Mac OS X 10.0 to macOS 15 write them, and writes them when
allowed (policy name `hfsplus`; type names `hfsplus` and `hfsx`). It is
written from Apple's TN1150 ("HFS Plus Volume Format"); Linux's hfsplus
(GPL-2.0-only) and Apple's hfs and fsck_hfs sources (APSL) were only read
for behaviour, never translated.

- **Mounting.** The volume header at 1024 (signature `H+` or `HX`,
  version 4 or 5) or, inside an HFS wrapper (`BD` with an embedded
  volume), the header of the embedded volume; the alternate header (1024
  before the end) is kept in step when writing.
- **B-trees.** Catalog, extents overflow and attributes files, each a
  B-tree of nodes with descriptors, record offsets and a header node;
  every node read is checked (kind, height, offsets inside the node,
  keys in order). Files' forks map through their eight inline extents
  and then the extents overflow file (`FileSystem.HfsPlus.BTrees`).
- **Names.** UTF-16 on disk, decomposed as TN1150's table says
  (`Runtime.AppleUnicode`); HFS+ and case-insensitive HFSX compare with
  FastUnicodeCompare, case-sensitive HFSX by code units. A `:` in a
  name is stored as `/`, as the Mac's POSIX layer stores it.
- **Kinds.** Files, folders, symbolic links (type `slnk`), file hard
  links (an `hlnk` file pointing at an inode in the private folder
  `\0\0\0\0HFS+ Private Data`) and folder hard links (Time Machine;
  in `.HFS+ Private Directory Data\r`), FIFOs, sockets and devices.
  Owners and modes come from the BSD information; the private folders
  are not listed.
- **Compression.** Files the Mac compressed (`UF_COMPRESSED`) are read
  through `FileSystem.Decmpfs`: the `com.apple.decmpfs` attribute holds
  a header and, for small files, the data; larger ones keep chunks in
  the resource fork (zlib and stored chunks in the Resource Manager
  layout, LZVN and LZFSE behind a table of offsets). zlib
  (`Runtime.Inflate`), LZVN (`Runtime.Lzvn`), LZFSE (`Runtime.Lzfse`,
  translated from Apple's BSD-licensed lzfse) and stored chunks.

**Writing** (only when allowed: `fswrite=hfsplus`,
`FileSystems/HFSPlus/AllowWrite`, `mount --allow-write hfsplus`): create,
write, extend, truncate, rename, remove (also while open: the file moves
to the private folder as `temp<id>`, removed when closed or at the next
writable mount), file hard links, owners, modes and times. Catalog and
attributes records go in with node splits and new roots
(`FileSystem.HfsPlus.BTreeEdit`), space comes from the allocation
bitmap near the file's last block (`FileSystem.HfsPlus.Allocation`),
and extents past the eighth go to the extents overflow file. On a
journaled volume every change is a transaction in the journal
(`FileSystem.HfsPlus.Journal`: block lists with checksums, as TN1150
and the Mac write them) written in place after it is committed; a
journal left with transactions is replayed when mounting (into memory
when the volume is mounted read-only). A writable mount marks the volume
in use; a sync marks it unmounted again once everything is written, and
the next change marks it in use (as NTFS's sync marks its volume clean),
so a system that stops without unmounting leaves it clean. A volume
stays read-only, with the reason logged, when it is locked, was not
unmounted cleanly and has no journal (fsck_hfs is due), has a journal
this driver cannot use (external) or lies in an HFS wrapper. Not written (see TODO.md):
compressed files, folder hard links' removal, map nodes for B-trees
that outgrow their header node.

`make file-system-image-test` builds HFS+ images with
`scripts/hfsplus-tool.py` (written from TN1150: format, populate with
compressed, fragmented, linked files, a journal left to replay, and
`check`), and checks what the driver wrote with `hfsplus-tool.py check`
and, where it is installed (`FSCK_HFS` or the PATH), fsck_hfs from
hfsprogs, which must say the volume "appears to be OK". The test disk
has a journaled HFS+ partition: read, held read-only, then written with
writing allowed, and checked on the host by `hfsplus-tool.py`.

### APFS

`FileSystem.Apfs` reads APFS (type name `apfs`), written from Apple's
"Apple File System Reference"; linux-apfs and apfsprogs (GPL-2.0-only)
were only read for behaviour. It never writes.

- **Container.** Block 0 holds a copy of the container superblock
  (`NXSB`, block size 4-64 KiB); the newest valid one is the copy in the
  checkpoint descriptor area with the highest transaction whose
  Fletcher-64 checksum holds (`FileSystem.Apfs.Structures`). Fusion
  containers and unknown incompatible features are refused. Free space
  comes from the space manager the checkpoint maps.
- **Objects and trees** (`FileSystem.Apfs.Trees`). Every object read
  has its checksum and type checked; B-tree nodes their table of
  contents, keys and values inside the node, and levels going down by
  one. Physical trees name children by block, the file-system tree by
  virtual ids the volume's object map turns into blocks for the
  checkpoint's transaction. Leaves have no sibling links, so a cursor
  keeps its path from the root.
- **Volumes.** A device is one volume to the VFS, so one of the
  container's volumes is mounted: the first data volume (role `DATA`,
  the Mac's user data), else one without a role, else any; encrypted
  volumes (FileVault) are passed over and logged, and a container of
  only encrypted volumes is refused (`StatusAccessDenied`, "unlocking is
  not supported"). The others are logged as not mounted. The volume's
  name is the label.
- **Records** (`FileSystem.Apfs.Records`). Inodes (owner, mode, times to
  the nanosecond, link count, data stream size), directory entries
  keyed by a hash of the normalized name on normalization- or
  case-insensitive volumes (CRC-32C of the NFD, case-folded where
  insensitive, UTF-32 code points; names then compared normalized) or
  by the name itself, file extents (a hole is an extent at block 0, or
  none; clones share extents, which reading need not know) and, on
  sealed volumes, the file extent tree. Symbolic links keep their target
  in the `com.apple.fs.symlink` attribute; hard links are one inode with
  several entries. Compressed files are read through `FileSystem.Decmpfs`
  as on HFS+ (the resource fork is the `com.apple.ResourceFork`
  attribute's stream). Snapshots are not shown.

**Writing is not supported**: copy-on-write trees and object maps, the
space manager, checkpoints and the reaper are not written (see TODO.md).
The driver has no write routines, so its volumes are never writable:
without `fswrite=apfs` a writable mount is refused with the write
policy's message, and with it the volume still mounts read-only and a
writable remount is refused (`StatusReadOnly`).

`make file-system-image-test` builds APFS containers with
`scripts/apfs-tool.py` (written from the reference: a checkpoint, the
space manager, object maps and volumes made from host folders, with
compressed, sparse, cloned and fragmented files, links, extended
attributes, case- or normalization-sensitive names, several volumes,
encrypted ones flagged); apfsck from apfsprogs accepts them, except
LZVN and LZFSE resource forks (which apfsck reads in the Resource
Manager layout) and more volumes than a small container is due. The
reading scenarios (`read-scenario-apfs-*`, `ApfsScenarios`) check what
the driver reads; damaged superblocks, checkpoints, object maps and
tree roots must be refused or reported. The test disk has an APFS
partition: read, writable mounts refused, and on the host it must be
byte for byte as it was made (and pass apfsck where installed).

### Formats read-only by default

Some formats are written by drivers built from documentation and other
implementations rather than their makers' (NTFS, HFS+; APFS is only
read). Their drivers set `TFileSystemDriver.IsReadOnlyByDefault`,
and `FileSystem.WritePolicy` decides whether their volumes may be
written. Writing is allowed by either:

- the kernel option `fswrite=ntfs` (a comma separated list of driver
  names, or `all`), or
- the setting `FileSystems/NTFS/AllowWrite = true` in the system's
  settings (`settings set --system FileSystems/NTFS/AllowWrite true`),
  which the system settings service gives the kernel at start
  (`CallMountVolume` with `MountWritePolicy`, `Sys.Mounts.SetFileSystemWritePolicy`);
  `mount --allow-write ntfs` (or `--deny-write`) does the same until
  the next boot.

Without it a volume of such a format is mounted read-only quietly and
marked `HeldReadOnlyByPolicy` (`FileSystem.Volumes.NewVolume`). Asking
for writing explicitly is refused with `ErrorReadOnly`: `mount -o rw`
(`TMountOptions.ReadWriteRequested`, which `rw` sets and `ro` clears;
the kernel logs the setting and option to use) and remounting
writable; `mount` says how to allow it. When writing is allowed later,
the volumes held read-only for that format are remounted writable at
once (each as far as its driver lets it: an NTFS volume Windows did not
shut down cleanly stays read-only); denying it again leaves mounted
volumes as they are and applies to later mounts.

### Watching for changes

Programs watch folders and files for changes (`FileSystem.Watches`,
`FileSystem.NodeTrails`; `CallCreateWatch`, `CallReadWatch`). A watch is
an object behind a handle of its own kind, ready for
`CallWaitForHandles` while change records wait in it, so a window
program's message loop waits on it like on any handle
(`Windowing.HandleWatches`).

- **What is reported.** The VFS reports every change once it worked,
  whoever made it and whichever driver carried it out, so every file
  system reports the same way: names created (files, folders, links,
  hard links, named pipes), removed and renamed (with both names), file
  contents written or resized (`WatchContents`), and permissions,
  owners and times changed (`WatchAttributes`). Moving a name into a
  watched folder is reported as created, out of it as removed. A watch
  asks for any of the three groups; with `WatchSubtree` a folder's watch
  also reports every folder below it, the names being paths from the
  watched folder (`sub/file`). Records about the watched item itself
  have an empty name: written, attributes, moved (renamed, and the
  watch follows it), removed (the watch ends), and its volume gone (the
  watch ends).
- **Finding the watch.** A watch knows its folder or file by node
  number, not by path: a path may go through a symbolic link, use
  another letter case on FAT and exFAT, or one of several hard links,
  and a folder above may be renamed while it is watched. Every name
  change is reported with the trail of its folder: the node numbers and
  names the path resolution passed through from the volume's root
  (`ResolveInVolume` fills it). A watch finds its node anywhere on the
  trail and takes the names below it for the record. FAT and exFAT
  number nodes by their directory entry, which a rename changes, so a
  rename reports the number before and after, and the watch follows.
  Trails are only built while some watch exists; an open file on a
  writable volume always keeps the trail of its node (a compact copy),
  since its writes are reported in the folder it was opened in, under
  the name it was opened by.
- **The queue.** Up to `MaximumQueuedWatchRecords` (64) records wait;
  when it is full the last place goes to an overflow record, and
  nothing else is queued until the program has read it: it must look
  at the folder again. A write or attribute change repeating the newest
  record waiting (a file written in many pieces) is not queued again.
  `CallReadWatch` moves whole records (`TAbiWatchRecord`: size, kind,
  flags, the name and for renames the old name) into the program's
  buffer and never waits.
- **Permission.** A watch needs read permission on what it watches
  (and search permission on the folders of its path, as any path does).
  A subtree watch reports names in folders below that the watcher could
  not list itself.
- **Across mounts.** A subtree watch also reports changes on what is
  mounted below its folder, as the watch's mount namespace (taken when
  it is made) has it then: volumes mounted after the watch started
  too, and through bind mounts. The name is the path through the mount
  point (`usb/docs/file`; `NameAcrossMounts` walks the records up from
  the changed volume to the watched folder). When a mount below the
  folder is taken away the watch gets `WatchChangeUnmounted` (the name:
  the mount point's path) and goes on.
- **Volumes.** `/volumes` (the namespace root) is the list of volumes: a
  watch on it reports a volume arriving (created) and going away
  (removed), named after it; with `WatchSubtree`, everything on every
  volume. Devices under `/dev` are not files of any volume and are not
  watched (`ErrorUnsupported`).
- **Locking.** One mutex guards every watch; changes are reported with
  the volume's lock held, and watches are made with it held too, so a
  change cannot slip by between resolving the path and watching it.

A watch may belong to a watch group (inotify, `FileSystem.WatchGroups`):
its records then go to the group's queue as Linux's inotify events (see
"Event descriptors (260-269)"); a rename reported to several watches
gives them one cookie, and a name created or removed by a rename carries
`WatchRecordMoved`.

`watchtest` (run by coretest) checks it with a shell making the changes
in another process, on the system volume (ext4) and on the FAT16,
exFAT and ext2 test volumes; `watch` prints the changes of any path and
`volumes -w` the volumes coming and going.

### Mount points

A volume may also be mounted on a directory of another one
(`FileSystem.Mounts`, the records in `FileSystem.MountTable`, read
through `FileSystem.MountViews`): a memory volume on `/tmp`, a USB disk
on `/mnt/usb`. It stays in `/volumes` as well. A folder may be shown on
another directory too (a bind mount), mounts belong to mount namespaces,
and they pass on between mounts as Linux's propagation says.

- **Records.** A record mounts its child on a directory: the volume
  holding the mount point, the view it is seen in (`ParentMount`: the
  bind mount the path came through, nil for the volume's own view,
  which `/volumes/NAME` and the volume's own mount show), the mount
  point's node (referenced, so the folder can be neither removed nor
  renamed: `StatusInUse`, in any namespace) and number, and its trail
  from the volume's root. Kinds: `MountKindVolume` (the child's own
  mount, at most one per namespace), `MountKindBind` (a folder of the
  child, its node referenced and its trail kept, shown there; a view of
  its own: what is mounted through it is not mounted on the folder as
  the volume's own view shows it) and `MountKindTop` (no mount point:
  the propagation of a volume mounted nowhere, such as the system
  volume's `/`). 64 records at most.
- **Paths follow renames.** Mount points and bound folders are kept as
  node trails, not text: a folder renamed above one rewrites the trails
  (`FollowRenameInMounts`, from `RenamePath`; name operations keep
  trails while mounts exist), so the paths made from them (listings,
  symbolic links resolved from the top) are the current ones. Only the
  mount point itself cannot be renamed.
- **Resolution.** `ResolveInVolume` keeps the view along with the
  volume (`var View: TMountView`: the record and its generation). Each
  directory it passes is looked up (only on volumes with
  `MountsOnVolume` > 0) by volume, view and node number in the caller's
  namespace (`FindMountCrossing`, with the parent volume's lock held);
  it goes on at the mounted volume's root or the bind's folder
  (`EnterCrossing`, with the child's lock held, checking the record's
  generation), moving the operation's lock from one volume to the
  other: two volume locks are never held at once. `..` of a path is
  textual, so `/tmp/x/../..` leaves the mounted volume; a symbolic link
  is resolved afresh from the top volume's root with the path of the
  view's root in front of a relative target (`ViewRootPath`), so `..`
  in a link leads out just the same.
- **Two names at once.** Rename and hard links locate both parents first
  (`LocatePath`, `LocateParent`: the volume, the view and the path from
  the view's root) and refuse with `StatusCrossesVolumes`
  (`ErrorCrossVolume`, 18; `mv` copies then) when the volumes or the
  views differ (a bind mount and the folder it shows are two places,
  as on Linux); then they resolve in that view without crossing. A
  folder moved below itself is recognized by the nodes the target's
  parent was found through (its trail, under the volume's lock), so a
  symbolic link in the target's path does not hide it.
- **Mounting** (`MountAtDirectory`) needs a folder with nothing mounted
  on it already in the caller's namespace and view, and the volume not
  mounted elsewhere in the namespace nor above the folder (no cycles);
  mounting a volume where it is mounted already only changes its
  options. **Bind mounts** (`BindAtDirectory`, `mount --bind`) need a
  folder to show and a directory as for mounting; `--rbind` copies the
  mounts inside the folder (and inside those) into the new view
  (`CopySubmounts`). An unbindable source is refused.
- **Stacked mounts.** Mounting (or binding) on the root of a mount
  stacks the new mount on it: its record is keyed by the lower mount's
  volume, view and root number, so `ResolveInVolume` crossing into the
  lower mount finds it and crosses on (a loop, at most `MaximumMounts`
  deep, else `StatusTooManyLinks`). The new mount covers the lower one
  until it is unmounted: unmounting a directory takes the top one, and
  both are listed at the directory. Only a root some record shows can
  be stacked on (`MayMountOnViewRoot`): the root of a volume mounted
  nowhere (seen as `/volumes/NAME`) is refused (`StatusInUse`).
- **Per-mount flags** (`TMountRecord.Flags`: `MountFlagReadOnly`,
  `MountFlagNoExecute`, `MountFlagNoSetId`) belong to one record, not
  to its volume: `mount --bind -o ro` (the bind's options read as these
  flags) and `mount -o remount,bind,ro DIRECTORY` (`ChangeMountFlags`,
  `CallMountVolume` with `MountRemount` and `MountBind`) set them. A
  view carries the flags of the record last crossed (`TMountView.Flags`,
  set by `EnterCrossing`), so `IsReadOnlyThrough` refuses writes (create,
  open for writing, name operations, attribute changes) through a
  read-only mount while the folder stays writable through its other
  views; an open file keeps the flags of its path (`TOpenFile.MountFlags`)
  and `TNodeInformation.VolumeFlags` adds noexec and nosuid from them,
  which `OpenProgramFile` checks; the read-only check reads the
  record's current flags. Making a mount read-only is refused
  (`StatusInUse`) while a file opened through it is open for writing:
  an open file counts in the record its path last crossed
  (`TMountRecord.OpenWriters`, `CountWriterThrough`, in the same hold
  of the volume's lock as the read-only check), as Linux counts a
  mount's writers. Copies made by propagation, `--rbind` and namespace copies
  keep the flags; the volume's own mount at `/` takes none. `nodev`,
  `noatime` and `relatime` have nothing to apply to (no device nodes
  on volumes, reads never move a time) and are accepted and ignored.
- **Moving** (`MoveMount`, `FileSystem.MountChanges`, `CallMountVolume`
  with `MountMove`, `mount --move MOUNT DIRECTORY`) re-keys a record to
  a new mount point with what is mounted inside it (those records are
  keyed by the moved mount's view, so they come along unchanged).
  Refused: a source that is not the root of a mount, a target inside
  the moved mount (`StatusInvalidPath`), a target with something mounted
  on it or a root that cannot be stacked on (`StatusInUse`), and a
  source or target whose containing mount is shared (moves do not
  propagate yet; `StatusInvalidPath`). Watches see the mount leave its
  old place and arrive at the new one.
- **Propagation** (`ChangeMountPropagation`, `mount --make-shared`,
  `--make-slave`, `--make-private`, `--make-unbindable`, the `r` forms
  for the mounts inside too). A shared record has a peer group, a slave
  a master group it receives from. A mount made inside a shared record
  is copied into every view of the same volume that receives from it
  (`PropagationTargets`: its peers, their slaves, the slaves' peers),
  where that view shows the mount point: as the volume's own mount where
  that namespace has none, else as a bind of its root; copies at peers
  are peers of the new mount, at slaves its slaves. Unmounting inside a
  shared record takes the copies away too (those with nothing mounted
  inside). A bind of a shared mount is its peer, of a slave a slave of
  the same master; a namespace copy keeps every record's propagation,
  so shared mounts stay peers across namespaces.
- **Namespaces** (`FileSystem.MountNamespaces`): every record belongs to
  one; the kernel and the first programs use the initial namespace. A
  process holds a reference to its namespace (`TProcess.MountNamespace`,
  inherited by children and forks); `ProcessNewMountNamespace` (a
  `TAbiProcessCreation` flag) starts a program with a copy, and
  `CallMountVolume` with `MountNewNamespace` gives the caller one
  (`unshare -m`); both root only. The latter is refused
  (`ErrorInvalidArgument`) while the process has another thread, as
  Linux refuses `unshare(CLONE_NEWNS)` to a shared fs_struct: the
  others would keep resolving in the old namespace. The VFS asks for the caller's
  namespace through a hook `Processes.MountCalls` installs (kernel
  threads: the initial one). When the last reference goes (the last
  process, and watches made in it) its records are taken away, and a
  memory volume mounted only there goes with it. `/volumes` is the same
  in every namespace.
- **Unmounting** (`UnmountAtPath`, from `CallUnmountVolume`) at the root
  of a mount is refused while something is mounted inside it. A bind
  mount, or a volume mounted elsewhere too (another namespace, a bind of
  it), only loses that record (and the copies propagation made of it).
  Otherwise the volume itself goes (`UnmountVolume`, as for
  `/volumes/NAME`): refused while a node of the volume besides its root
  is in use (an open file or folder, a mount point on it, a bound
  folder) or its root is open, and (`CallUnmountVolume`) while a
  program's current directory is in it, unless forced. The idle check,
  writing the volume back (driver `Sync`, then its pending discards
  are sent) and marking it gone happen in one hold of its lock
  (`RetireVolume`), then the disk is flushed; it is taken off the list
  and every record of it goes, and it is marked gone as an unplugged
  disk's volumes are (below): a forced unmount's open files fail with
  `ErrorNoDevice` from then on, and the driver data goes when the last
  is closed (an open root included: the volume's root node stays until
  no handle names it). Its device cannot be mounted again until then
  (`DeviceHasLingeringVolume`). The system volume is never unmounted. A
  disk unplugged takes its volumes' records, and the mounts on them,
  with it (`ForgetMountsOfVolume`).
- **Lazy unmounting** (`UnmountLazy`, `umount -l`) takes the mount and
  every mount inside it (and their propagated copies) out of the table
  at once, busy or not, inner first. A volume left with no record and
  no mount on it is taken off the list and remembered as lingering
  (`RememberLingeringVolume`), and `RetireVolumeWhenIdle` sets
  `TVolume.RetiresWhenIdle`: it is written back, its discards sent and
  marked gone at once if idle, else when the last node reference other
  than its root goes (`FinishLazyUnmount`, from `ReleaseNodeReference`).
  Its open files work until closed. A lazy unmount of `/volumes/NAME`
  is refused while something is mounted on that volume.
- **Remounting** (`RemountVolume`, `CallMountVolume` with `MountRemount`,
  `mount -o remount,ro DIRECTORY`) applies new options to the volume at
  the root of a mount and switches read-only either way: read-only is
  refused (`ErrorBusy`) while files are open for writing on it
  (`TVolume.OpenWriters`, counted under the volume's lock with the
  read-only check of opening), and the volume is written back and
  flushed first; writable needs a volume its driver and disk can write
  (`CanWrite`; else `ErrorReadOnly`) and a driver that readies it again
  (`TFileSystemDriver.PrepareForWriting`: FAT and exFAT count their
  free clusters and repair a main boot sector mounted from its backup;
  an exFAT volume found dirty stays read-only; ext, if the volume was
  never writable (`TVolume.HasBeenWritable`), replays its journal and
  fast commits, rereads the superblock and the nodes in use, runs the
  writable mount's checks, opens the journal for writing and the quota
  files and settles orphans, as a writable mount would have), memory volumes need
  nothing. The image test checks this on every kind of image
  (`remount-EXPECTATION` manifest lines: the image mounted read-only,
  then made writable and written).
- **Locking.** `FileSystem.Mounts` holds its operation lock around every
  change of the table, taking volume locks inside it; the record lock
  (`FileSystem.MountViews`) is the innermost lock of the file systems,
  taken with a volume's lock or the watch lock held and holding nothing
  else. A record goes in and out with its parent volume's lock held, so
  path resolution never sees one half made, and a bind's folder is let
  go only after its record left the table.
- **Options** (`FileSystem.MountOptions`, kept in `TVolume.Options`):
  `ro`/`rw`, `noexec` (programs on it do not start: `OpenProgramFile`
  sees `TNodeInformation.VolumeFlags`), `nosuid` (set-id bits ignored
  when they start), `discard` (kept for drivers that tell the disk
  which blocks were freed), `uid=`, `gid=`, `umask=`, `fmask=`,
  `dmask=` (below), `size=` and `mode=` (memory volumes), `commit=`
  (seconds between ext3/ext4 journal commits, see "Group commit"), and
  `defaults`, `atime`, `noatime`, `relatime` (ignored). New options on a
  mounted volume apply at once; `ro` writes it back first; a read-only
  volume becomes writable only by remounting (ext replays its journal
  when mounted writable, or then).

The calls (172-175): `CallMountVolume` (a `TAbiMountRequest`: a device
`/dev/disk1p2`, a volume `/volumes/NAME` or `tmpfs`, the folder, the
type, the options; root only; its second argument takes `MountBind`,
`MountRecursive`, `MountRemount`, `MountMake*`, `MountMove` and
`MountNewNamespace`),
`CallUnmountVolume` (the root of a mount or `/volumes/NAME`;
`UnmountForce`, `UnmountLazy`), `CallListMounts` (a `TAbiMountInformation`: name,
device, type, where the caller sees it, the options as `mount` lists
them, the folder shown and the propagation; every volume first, then
the caller's bind mounts) and `CallGetFileTimes` (below); `Sys.Mounts`
wraps them (`MountWithFlags`, `UnmountLazily`, `EnterNewMountNamespace`,
`SeparateMountFlags` for the `-o` words). `mount` lists the mounts
(a bind mount's folder in brackets after its source, `shared:N` and
`master:N` after the options), mounts (`-t`, `-o`, `LABEL=NAME`, `-a`
for `/etc/fstab`, `--bind`, `--rbind`, `-o remount,...`,
`-o remount,bind,ro`, `--move`, `--make-*`), `umount [-f|-l]` unmounts, `unshare -m COMMAND` runs a program in a new
namespace; `df` shows each volume where it is mounted.

**/etc/fstab** (`Sys.MountTable`: `SOURCE DIRECTORY TYPE OPTIONS [DUMP
PASS]`, `#` comments, `LABEL=`, `PARTUUID=` (a GPT partition's unique
GUID, `Sys.Disks.FindPartitionByGuid`; the installer writes these), the
table's own `noauto` and `nofail`)
is mounted by the first service manager before any service starts
(`Services.Mounts`), by coretest, which runs as the first program in
the tests, and by `mount -a` (`Sys.MountAll`: an entry whose folder has
a volume mounted on it already is left alone; `bind` and `rbind` make a
bind mount of the folder in the source field, a propagation word is
applied once the entry is mounted). The system's table
mounts a memory volume on `/tmp` (`mode=1777,size=50%`); before that,
and on a system without the table, `/tmp` is the system volume's own
sticky folder.

### Memory volumes (tmpfs)

`FileSystem.Memory` keeps a volume in RAM: files, folders, symbolic and
hard links, named pipes, owners, permissions and the four times to the
nanosecond (reading does not move the access time). A file's contents
are whole pages from the physical page allocator
(`FileSystem.Memory.Storage`: a page map per file, holes read as zeros),
counted against `size=` (bytes, k, m, g, or a share of the RAM; half by
default; `StatusNoSpace` past it; no file reaches past it either,
holes included, since a page map is as long as its file), and counted
by the kernel as
drivers' memory. Folders are lists of entries with a serial number each,
which a listing's cursor keeps (`FileSystem.Memory.Nodes`). A file's
pages go back when it is shortened, when its last name goes (or, if it
is open, when it is closed for the last time) and when the volume is
unmounted. Memory volumes are made by `MountMemoryVolume`
(`CallMountVolume` with type `tmpfs`), named `tmpfs1`, `tmpfs2`, ...;
the root gets `mode=` (rwxrwxrwt by default).

### Shared folders (9p)

`mount -t 9p TAG DIRECTORY` mounts a host folder a virtio-9p device
offers under its mount tag (QEMU's `-virtfs local,...,mount_tag=TAG`),
speaking 9P2000.L as Linux 7.3.7's `net/9p` and `fs/9p` do. The parts:

- `FileSystem.TransportChannels`: the channels a transport offers, by
  kind (9P now, FUSE next) and tag. A mount claims one (Linux's
  `p9_virtio_create`: "no channels available for device TAG", ENOENT
  for no such tag, EBUSY for one already mounted); the channel's
  `Exchange` sends one request and waits for its reply. In the KPI, so
  a transport can be a module.
- `Drivers.Virtio9p` (module `virtio-9p`, `pci:v1AF4d1049`,
  `pci:v1AF4d1009`, `sub:virtio-mmio.9p`): `p9_virtio_probe` (the
  MOUNT_TAG feature required, the tag from the configuration, at most
  NAME_MAX bytes; maxsize PAGE_SIZE * (VIRTQUEUE_NUM - 3) = 512000);
  each request the request buffer and the reply buffer as one chain.
  The node's property `mount_tag` holds the tag. It refuses to stop
  while its share is mounted, where Linux's `p9_virtio_remove` waits.
- `FileSystem.NinePProtocol` (the messages' formats, as
  `protocol.c`'s), `FileSystem.NinePClient` (`client.c`: Tversion with
  the msize negotiation, "Limiting 'msize'", at least 4096; fids, the
  lowest free one first; one request at a time with tag 0; Rlerror's
  errno; the bogus count checks) and `FileSystem.NineP` (the file
  system: `vfs_*.c`, `v9fs.c`).
- Options, as `v9fs_parse_param` takes them (unknown ones ignored, as
  Linux does): `trans=virtio`, `version=9p2000.L` (the only one),
  `msize=`, `uname=`, `aname=`, `access=user|client|any|UID`
  (`client` by default), `cache=none|readahead|mmap|loose|fscache` or
  a number, `debug=`, `dfltuid=`, `dfltgid=`, `noxattr`, `posixacl`,
  `ignoreqv`, `directio`, `privport`, `locktimeout=`, `afid=`,
  `nodevmap`; `noextend` is refused. The listing writes them back
  (`trans=virtio,msize=...,cache=...`).

Mounting attaches once (uname, aname, n_uname as Linux), so a volume
is one session: the VFS checks permissions on the attributes the
server gives (`access=client`), and a file is created with the
creator's uid and the group of a setgid folder. A node walks to its
own fid; reading and writing open a second fid lazily (O_RDWR, else
the one the file allows) that lives until the node goes, since the VFS
has no open and close calls for drivers. Tlcreate's fid is kept as the
new file's. Removal is Tunlinkat (AT_REMOVEDIR for folders), renames
Trenameat (Trename where the server answers EOPNOTSUPP), truncation
and times Tsetattr, hard links Tlink, sync Tfsync, free space Tstatfs.
Listing reads Treaddir into a buffer of msize - 24 bytes and keeps the
server's offsets in the cursor.

The cache modes, as far as the VFS goes: without CACHE_META every
lookup's Tgetattr updates the node already in the cache (the new
`UpdateCachedNode` call, which the 9p driver gives), so a held node
sees the host's changes; with it (`loose`, `fscache`) the cached
node's attributes are kept until it leaves the cache. CACHE_FILE
(`readahead`, `mmap`, `loose`) reads msize - 24 bytes ahead into the
node, refreshed when the qid's version moves (a version of 0 counts
as unknown, unless `ignoreqv`), dropped on a write. There is no page
cache, so writes are always written through and CACHE_WRITEBACK
changes nothing.

Extended attributes: `GetPathExtendedAttribute`,
`ListPathExtendedAttributes`, `SetPathExtendedAttribute` and
`RemovePathExtendedAttribute` in `FileSystem.Files`, with the driver
calls `GetExtendedAttribute`, `ListExtendedAttributes` and
`SetExtendedAttribute` (a nil value removes). 9p does them as
`v9fs_xattr_get`/`set`: Txattrwalk and reads (the size first), and
Txattrcreate, a write and Tclunk; removal is Txattrcreate with size 0
and XATTR_REPLACE. They are kernel calls only for now (no system calls
yet). `noxattr` turns them off.

Test: `make virtio-9p-qemu-test` (62 checks: the shell's file
operations on q35, a 6 MiB file both ways with checksums on both
sides, the cache modes and extended attributes in the kernel's
`sharedfolder.selftest=TAG` (`Kernel.SharedFolderSelfTest`) against
changes the host makes, a second mount refused, a restart refused
while mounted, microvm over virtio-mmio).

### Shared folders (virtio-fs)

`mount -t virtiofs TAG /path` mounts a virtio-fs device's tag: the
host's virtiofsd (or any vhost-user-fs backend) serves a folder over
FUSE. The pieces follow Linux 7.3.7's `fs/fuse` (`virtio_fs.c`,
`inode.c`, `dir.c`, `file.c`, `readdir.c`, `xattr.c`) and
`uapi/linux/fuse.h` 7.46:

| Unit | What it does |
|---|---|
| `FileSystem.FuseProtocol` | fuse.h's request and reply records, opcodes, INIT flags, the compat sizes (pure) |
| `FileSystem.FuseClient` | a FUSE session: INIT, every request the file system makes, the reply checks (pure apart from the channel and the log) |
| `FileSystem.Fuse` | the `virtiofs` file system: nodes, lookup counts and FORGET, open handles, directories, extended attributes |
| `Drivers.VirtioFs` | the device (module `virtio-fs`, `pci:v1AF4d105A`, `sub:virtio-mmio.fs`): the tag, the hiprio and request queues, a transport channel of kind FUSE |

The device's configuration is a 36-byte tag and `num_request_queues`:
an empty tag or one with a newline is refused (`virtio_fs_read_tag`),
and so is 0 queues. Queue 0 (hiprio) carries FORGET, which has no
reply; queue 1 (`requests.0`) the rest. A request is one chain: the
header and arguments out, the reply header and reply in, the buffers
sized by the queue as `virtio_fs_get_tree` does (`max_pages_limit` is
the queue size less FUSE_HEADER_OVERHEAD, at most 256 pages).

`FUSE_INIT` offers ASYNC_READ, ATOMIC_O_TRUNC, BIG_WRITES, DONT_MASK,
NO_OPEN_SUPPORT, PARALLEL_DIROPS, HANDLE_KILLPRIV(_V2), ABORT_ERROR,
MAX_PAGES, CACHE_SYMLINKS, NO_OPENDIR_SUPPORT, SETXATTR_EXT, INIT_EXT,
HAS_EXPIRE_ONLY and NO_EXPORT_SUPPORT, and takes up what the server
answers of those as `process_init_reply`: max_pages (with name_max
4095 above one page), max_write (at least 4096; 4096 before minor 5),
max_readahead, time_gran; a wrong major or a failed INIT fails the
mount. Replies are checked as `virtio_fs_verify_response` and
`fuse_simple_request` do (the unique, the length, an error with a
body, an error that is no errno), a node id of 0 is ENOENT and the
root's or invalid attributes EIO (`fuse_valid_type`,
`fuse_invalid_attr`). ENOSYS answers turn the operation off as Linux
does (OPEN and OPENDIR with NO_OPEN(DIR)_SUPPORT, FLUSH, FSYNC,
FSYNCDIR, SETXATTR, GETXATTR, LISTXATTR, REMOVEXATTR, CREATE falling
back to MKNOD and OPEN, SYNCFS), and servers before minor 23/9/12
get the old record sizes (`fuse_adjust_compat`).

The VFS node cache keeps one node per FUSE node id: a lookup that
finds it cached moves its lookup count and fresh attributes in
(`UpdateCachedNode`, as `fuse_iget` does); a node leaving the cache is
flushed and released if it was opened and then forgotten with its
count (`fuse_evict_inode`). Options: `dax=never` and `dax=inode`
(nothing is mapped); `dax` and `dax=always` are EINVAL, as on a
kernel without FUSE_DAX.

Deviations: requests go with uid, gid and pid 0 (the VFS checks the
permissions; `default_permissions` is implied); INIT is synchronous
(Linux sends it in the background); the INIT flags taken up are
masked by those offered; attribute and entry timeouts are not kept
(every lookup asks); a second mount of a tag is EBUSY (Linux shares
the superblock); one request queue is used whatever
`num_request_queues` says; READDIR only (no READDIRPLUS), 32 KiB at a
time; no DAX window, no notifications (the notification queue is
not offered), no FUSE passthrough or io_uring.

Test: `make fuse-client-test` (host, 432 checks): the client and the
file system against a scripted FUSE server written from fuse.h (INIT
and its failures, the options, files read and written in max_write
and max_pages pieces, 1000 directory entries over several READDIRs,
renames, links, symlinks, extended attributes with their size
queries, every ENOSYS fallback, a minor-8 server with max_pages 1,
broken replies, FORGET counts and no kernel memory left behind).
QEMU's `vhost-user-fs` needs virtiofsd, which is not installed, so
there is no QEMU test.

### Owners on FAT and exFAT

FAT and exFAT have no owners or permission bits
(`TFileSystemDriver.HasNoOwners`). Every node gets the owner and group of
the mount options (`uid=`, `gid=`; root without them) and rwxrwxrwx less
`fmask=` (files; 0133 by default, so rw-r--r--) or `dmask=` (folders;
0022, rwxr-xr-x); `umask=` sets both (as on Linux, files then get the
execute bits too). The read-only attribute takes a file's write bits
away (not a folder's: Windows marks customized folders read-only), and
chmod without write bits sets it (`FileSystem.OwnerMapping`,
`FileSystem.Security.MapOwnerlessNode`, applied as nodes enter the node
cache and after every attribute change; options changed on a mounted
volume remap the cached nodes). chown and chgrp succeed only to the
owner and group the node shows already. So with `uid=1000`, user 1000
may write there, and without it others may only read.

### File times

`TNodeInformation` has the access, modification and change times and
the time a node was made (birth, 0 where the format does not keep it),
each with nanoseconds. ext reads the extra fields of large inodes
(nanoseconds and two more bits of seconds after each time, `i_crtime`);
FAT has the creation time to 10 ms and the access date; exFAT the
creation and access times and 10 ms steps; memory volumes keep all
four exactly. `TAbiFileInformation` is unchanged (whole seconds);
`CallGetFileTimes` (175) gives a `TAbiFileTimes` for a path or a handle.
`TAbiAttributeChanges` takes nanoseconds with `ChangeFieldNanoseconds`
(two more fields; programs built before pass the shorter record, which
the kernel copies alone without the flag): ext writes them to a large
inode's extra fields (with the two bits of seconds past 2038), memory
volumes keep them; FAT keeps the modification time to 2 seconds (and
the creation time to 10 ms), exFAT the modification and creation times
to 10 ms (its 10 ms field holds the odd second too) and the access time
to 2 seconds; both round down. "Now" times are filled in by the kernel
to the nanosecond, per time (`ChangeFieldAccessTimeIsNow`,
`ChangeFieldModificationTimeIsNow`: the other time may be given or left
alone), so anyone who may write the file may set them. ext stamps the
times it changes itself (writes, new nodes, names added and removed, the
change time of any attribute change) with the wall clock's nanoseconds
too (`FileSystem.Ext.Times`); a time set in whole seconds has none. C
programs: `stat` gives `st_atim`/`st_mtim`/
`st_ctim` from CallGetFileTimes, `utimensat` and `futimens` set them
(`UTIME_NOW`, `UTIME_OMIT`).
`stat` shows the times to the nanosecond and the birth (`%w`, `%W`),
`ls -l --time=atime|ctime|birth` (`-u`, `-c`) shows and sorts by
another time, `touch -a` and `-m` set one of them (`-r` copies another
file's to the nanosecond); `Sys.Files.SetFileTimesPrecisely` (a path,
following links or not) and `SetHandleFileTimes` (an open file) take
each time as unchanged, now or given. `cp -p`, the file manager and
archive extraction (pax fractions of a second) keep nanoseconds.

### Volumes going away

When a disk is unplugged, `FileSystem.Volumes.RemoveVolumesOfDisk` takes
its volumes off the list (they leave `/volumes`), marks each gone
(`MarkVolumeGone`: under the volume's lock, so it waits for the
operation running), and tells the watchers: watches on the volume get
"volume gone" and end, watches on the list of volumes "removed". From
then on every operation on the volume fails with `StatusVolumeGone`
(`ErrorNoDevice`, "No such device"), except closing: open files go on
existing until their programs close them. The driver's data is given
back (its `Unmount`) once no node of the volume besides the root is in
use (`TVolume.NodesInUse`), which may be right away or when the last
open file is closed. The volume record itself is never freed: open
files, named pipes and image sections name volumes by address, and none
of them must take a later volume for it.

The ext3 and ext4 partitions are built needing journal recovery: debugfs
leaves committed transactions in their journals (plain on ext3; v3
checksums and 64-bit block numbers on ext4). These hold a replayed block,
a block logged and then revoked, and an escaped block, which the kernel's
read test checks after the replay at mount. Each write test ends with a
simulated crash (`SimulateCrashAfterNextCommit`): its last rename is
committed but never written in place. The host checks that the rename is
only in the journal, replays it with `e2fsck`, and requires the result to
be clean. That checks the kernel's journal format, revoke records
included, against e2fsprogs. The system disk, written by the user mode
tests, must pass `e2fsck` too.

### The stress test (fsstress)

`make fs-stress-test` (`scripts/test-fs-stress.py`, under KVM) runs
`fsstress` (`userland/tests/fsstress`) on a scratch disk of every
format: ext2, ext4 with and without a journal, FAT12, FAT16, FAT32,
exFAT and NTFS (the kernel started with `fswrite=ntfs`), and a memory
volume. All of them go on AHCI in one machine, but FAT32, whose 4 GiB
file would starve the others, in a second; ext4, exFAT and NTFS again on
virtio-blk, ext2, FAT16 and ext4 without a journal on NVMe.
Afterwards each image is checked on the host: `e2fsck -fn`,
`fsck.fat -n`, `fsck.exfat -n`, `ntfsfix -n` and `ntfs-tool.py check`.
It is not part of `make test`: with `FS_STRESS_SECONDS=30` the whole run
took 21 minutes under KVM (the default 60 s adds about four).

`fsstress run LABEL,... --seconds N --seed N --results DIR` works on
every volume at once (a child per volume; `--serial` one after the
other). On each, threads of the program and of two child processes
(`fsstress worker`) change files at random in four shared folders and
folders they make: create, write at random offsets, append, overwrite,
truncate up and down, rename within and across folders, hard and
symbolic links where the format has them, remove names, make and remove
folders, write through a shared mapping, fsync the file and its folders.
What a file holds is a function of its id, a generation number and the
offset (`FsStress.Content`), so the program keeps no copy of the data:
its model (`FsStress.Model`) is, per file, its names, size and the
generation of each byte range, updated only after the call returned.
Checks run during the workload (a thread reads a file back), on every
file and the folder listings at the end, again after the volume is
unmounted and mounted, and after a reboot: `fsstress verify` reads the
models each process saved on the results volume (another disk), whose
files are written with `.new`, fsync and rename. A failure names the
file, the offset and the expected and found bytes.

The limits are tried while the workload runs (`FsStress.Limits`,
`FsStress.Fill`, `FsStress.SharedFile`): names of 255 bytes in ASCII
and in characters of two, three and four bytes of UTF-8 (one byte more
must give "name too long"; 255 bytes is the system's limit, so the
UTF-16 formats' 255 units are not reached with characters past ASCII),
a file at a path of exactly 1023 bytes, a folder filled until no inode
or entry is left (the root folder of FAT12 and FAT16 too, which cannot
grow), 2000 handles open on one file, a sparse file with data at 1 TiB
(ext; a byte at 1 PiB refused), FAT's largest file (4 GiB - 1; a byte
past it refused), writers on stripes of one file with readers checking
that every word they see is of a generation written there, and the
volume filled until a write is refused. A write refused part of the way
must leave each byte old or new and the size at most where it stopped;
nothing else may change, which the full check then confirms.

`FS_STRESS_ONLY` (formats, `tmpfs`, `crash`), `FS_STRESS_CONTROLLERS`,
`FS_STRESS_SECONDS` (60) and `FS_STRESS_SEED` (printed, to run the same
draw again) narrow a run. The crash part runs `fsstress run FSSCRASH
--crash` on an ext4 volume with a journal: every fsync that returned is
logged on the results disk (`TSyncLog`, a line with a checksum, synced
each time), the machine is killed after `FS_STRESS_CRASH_AFTER` seconds
(20) without warning, and after the reboot (the journal is replayed at
mount) `fsstress verify --crash` reads each file whose fsync returned
and has not been changed since; then `e2fsck -fn` must find the volume
and the results disk clean.

The images are made sparse in `build/amd64/fs-stress/`, with the serial
log of each boot. Bugs found by it: a write that ran out of space past a
file's end left blocks mapped past the end on ext, and on FAT and exFAT
moved the size (the valid length) over a gap that never got clusters or
zeros, so reads failed as damaged; all three now give back what such a
write took (the image test's `failed-write` scenario, on ext4, ext2,
FAT12 and exFAT). Paths of exactly 1023 bytes were refused, and on the
system volume, whose name the kernel puts in front, up to 33 bytes less
(mounttest checks both). It also showed FAT slow under load: a folder
scan read one 32-byte record per cache access and a numeric tail took a
scan per number tried, so a few formats busy at once queued on the
cache's lock; scans now read 16 records at a time and the tails are
settled in one pass (exFAT's scans likewise read 16 entries at a time).
