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
  Common types of the file system layer.

  The virtual file system (VFS) sits between callers, who work with paths
  and file objects, and file system drivers, which understand one on-disk
  format each. A driver describes itself with a TFileSystemDriver record
  of routines; the VFS calls those routines with nodes and volumes.

  Nodes
    A node is a file, directory or symbolic link on a mounted volume. A
    driver allocates nodes in Lookup and CreateNode (and for the root at
    mount time) and frees them in ReleaseNode. Drivers usually allocate a
    larger record that starts with a TNode and holds format specific data
    after it.

    The VFS keeps one node per file in use (the node cache) and counts
    references to it, so every open of a file shares the same node. A
    driver must therefore give each node a NodeNumber that identifies the
    file uniquely within the volume for as long as the node exists, and
    update it if a rename changes the identity.

  Writing
    The write routines are optional; a driver without them only mounts
    read-only. The VFS calls every driver routine with the volume's lock
    held, so drivers need no locking of their own.

  Names
    Names passed to and returned by drivers are UTF-8, without a path
    separator. Whether lookups ignore case is up to the driver (FAT and
    exFAT do, ext does not).

  Status
    Every driver routine reports a TFileSystemStatus.
}
unit FileSystem.Types;

{$mode objfpc}

interface

uses
  Runtime.Time,
  Runtime.LinkedList,
  Kernel.Mutex,
  Io.BlockDevice,
  FileSystem.MountOptions;

const
  { A 255 character name can take up to three bytes per character in
    UTF-8; one more byte for the terminator. }
  MaximumNameBytes = 768;

  VolumeNameLength = 32;

  { The longest path a program may give, with its terminator, and the
    longest the kernel takes: a program's path on the system volume gets
    "/" and the volume's name in front of it. }
  UserPathCapacity = 1024;
  KernelPathCapacity = UserPathCapacity + 1 + VolumeNameLength;
  FileSystemTypeNameLength = 16;
  VolumeLabelLength = 64;

const
  AttributeChangeMode = $01;
  AttributeChangeOwner = $02;
  AttributeChangeGroup = $04;
  AttributeChangeModificationTime = $08;
  AttributeChangeAccessTime = $10;
  { ModificationNanoseconds and AccessNanoseconds count (drivers that
    keep nanoseconds store them; the others round down). }
  AttributeChangeNanoseconds = $40;

  { TFileSystemDriver.SetExtendedAttribute's flags (XATTR_CREATE and
    XATTR_REPLACE). }
  ExtendedAttributeCreate = 1;
  ExtendedAttributeReplace = 2;

  { The longest source (a shared folder's mount tag) and driver option
    text a volume keeps for listing. }
  VolumeSourceLength = 256;
  VolumeDriverOptionsLength = 256;

  { TNodeInformation.VolumeFlags }
  VolumeFlagNoExecute = $01;
  VolumeFlagNoSetId = $02;

type
  TFileSystemStatus = (
    StatusSuccess,
    StatusNotFound,
    StatusNotADirectory,
    StatusIsADirectory,
    StatusEndOfDirectory,
    StatusInvalidPath,
    StatusNameTooLong,
    StatusTooManyLinks,
    StatusIoError,
    StatusCorrupted,
    StatusUnsupported,
    StatusOutOfMemory,
    StatusReadOnly,
    StatusAlreadyExists,
    StatusDirectoryNotEmpty,
    StatusNoSpace,
    StatusInUse,
    StatusInvalidName,
    StatusAccessDenied,
    { The volume went away (its disk was unplugged, or it was
      unmounted). }
    StatusVolumeGone,
    { The operation would join two volumes (a rename or a hard link
      from one to another). }
    StatusCrossesVolumes,
    { Only the owner (or root) may make this change (chmod, chown). }
    StatusNotPermitted
  );

  { The advisory lock an open file holds (FileSystem.Locks). }
  TFileLockKind = (LockKindNone, LockKindShared, LockKindExclusive);

  TNodeKind = (
    NodeKindFile,
    NodeKindDirectory,
    NodeKindSymbolicLink,
    NodeKindOther,
    { A named pipe. }
    NodeKindFifo,
    { The name a local socket is bound to (Io.LocalSocketNames). }
    NodeKindSocket
  );

  TFileName = array[0..MaximumNameBytes - 1] of Char;

  TNodeInformation = record
    Kind: TNodeKind;
    SizeInBytes: QWord;
    { Inode number, first cluster or similar; unique within a volume. }
    NodeNumber: QWord;
    LinkCount: LongWord;
    { Unix style permission bits where the format has them, else zero. }
    Mode: LongWord;
    { Numeric owner and group; zero on formats without them. }
    OwnerId: LongWord;
    GroupId: LongWord;
    ModificationTime: TUnixTime;
    AccessTime: TUnixTime;
    { When the node's information last changed. }
    ChangeTime: TUnixTime;
    { When the node was made; 0 where the format does not keep it. }
    BirthTime: TUnixTime;
    { The parts of a second of the four times, where the format keeps
      them (0 otherwise). }
    ModificationNanoseconds: LongWord;
    AccessNanoseconds: LongWord;
    ChangeNanoseconds: LongWord;
    BirthNanoseconds: LongWord;
    { Space the node takes up on the volume. }
    AllocatedBytes: QWord;
    { The volume's Number: filled in when the information is described
      to a caller (drivers leave it alone). }
    VolumeNumber: LongWord;
    { The volume's mount options that matter to callers
      (VolumeFlagNoExecute, VolumeFlagNoSetId): filled in like
      VolumeNumber. }
    VolumeFlags: LongWord;
  end;

  { Which fields of TAttributeChanges apply. }
  TAttributeChanges = record
    Fields: LongWord;
    Mode: LongWord;
    OwnerId: LongWord;
    GroupId: LongWord;
    ModificationTime: TUnixTime;
    AccessTime: TUnixTime;
    { With AttributeChangeNanoseconds (0-999999999). }
    ModificationNanoseconds: LongWord;
    AccessNanoseconds: LongWord;
    { The caller asked for the times to be set to now (touch): anyone who
      may write the file may do that, not only its owner. Drivers ignore
      it. }
    TimesAreNow: Boolean;
  end;

  { The identifier of an encryption master key (FileSystem.EncryptionKeys). }
  TEncryptionKeyIdentifier = array[0..15] of Byte;

  { The encryption policy of a folder or file (FileSystem.Encryption):
    the layout of Linux's fscrypt version 2 policy, and of
    TAbiEncryptionPolicy. }
  TEncryptionPolicy = packed record
    Version: Byte;
    ContentsMode: Byte;
    NamesMode: Byte;
    Flags: Byte;
    LogDataUnitSize: Byte;
    Reserved: array[0..2] of Byte;
    KeyIdentifier: TEncryptionKeyIdentifier;
  end;

  PVolume = ^TVolume;
  PNode = ^TNode;
  PFileSystemDriver = ^TFileSystemDriver;

  TNode = record
    Volume: PVolume;
    Information: TNodeInformation;
    { Owned by the VFS node cache; drivers leave these alone. }
    ReferenceCount: LongInt;
    CacheLink: TListEntry;
    { Set by RemoveOpenNode when the node lost its last name while open:
      its storage is freed (FinishRemoval) when the last reference goes. }
    RemovalPending: Boolean;
    { Advisory locks held on the file (FileSystem.Locks), nil while
      nobody holds or waits for one. Drivers hand nodes out zeroed. }
    LockState: Pointer;
    { POSIX record locks (FileSystem.RecordLocks), nil while there are
      none and nobody waits for one. }
    RecordLockState: Pointer;
    { On formats without owners (TFileSystemDriver.HasNoOwners): the
      driver reported the read-only attribute, which the permissions
      made up from the mount options keep (FileSystem.Security). }
    HasReadOnlyAttribute: Boolean;
    { Mapped files of this file (Processes.MappedFiles) holding pages
      of it in memory: read() asks them for resident pages first while
      this is not 0. Kept by the VFS under the volume's lock. }
    MappedFileCount: LongInt;
  end;

  { Position within a directory listing. Its meaning belongs to the
    driver; the VFS only zeroes it before the first call. }
  TDirectoryCursor = record
    Position: QWord;
    Extra: QWord;
  end;

  TDirectoryEntry = record
    Name: TFileName;
    Kind: TNodeKind;
    NodeNumber: QWord;
  end;

  TFileSystemDriver = record
    Name: PChar;

    { Returns True if Device holds this file system. Must not change
      anything on the device. }
    Probe: function(Device: PBlockDevice): Boolean;

    { Fills in Volume^.RootNode, DriverData, TypeName and Label. }
    Mount: function(Volume: PVolume): TFileSystemStatus;
    Unmount: procedure(Volume: PVolume);

    Lookup: function(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;

    { Returns the next entry and advances Cursor, or StatusEndOfDirectory.
      "." and ".." are not reported. }
    ReadDirectory: function(Directory: PNode; var Cursor: TDirectoryCursor;
      out Entry: TDirectoryEntry): TFileSystemStatus;

    { Reads up to ByteCount bytes at Offset. Reading at or past the end of
      the file succeeds with BytesRead = 0. }
    ReadFile: function(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
      out BytesRead: QWord): TFileSystemStatus;

    { Optional: copies a symbolic link's target into Target. }
    ReadSymbolicLink: function(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;

    ReleaseNode: procedure(Node: PNode);

    { --- Optional write support --- }

    { Creates a file, directory or symbolic link (with target LinkTarget)
      named Name in Directory. The VFS has checked that Name is free. }
    CreateNode: function(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
      out Created: PNode): TFileSystemStatus;

    { Writes ByteCount bytes at Offset, growing the file as needed. A gap
      between the old end of the file and Offset reads back as zeros. }
    WriteFile: function(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
      out BytesWritten: QWord): TFileSystemStatus;

    { Shortens (releasing space) or lengthens (with zeros) a file. }
    SetFileSize: function(Node: PNode; NewSize: QWord): TFileSystemStatus;

    { Removes Node, which is named Name in Directory. Directories must be
      empty. The VFS guarantees nobody else is using Node. }
    RemoveNode: function(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;

    { Moves Node (named SourceName in SourceDirectory) to TargetName in
      TargetDirectory. The VFS has checked that TargetName is free and
      that a directory is not moved into itself. }
    RenameNode: function(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
      TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;

    { Brings on-disk summary information (free space counters and the
      like) up to date. }
    Sync: function(Volume: PVolume): TFileSystemStatus;
    { Optional: makes what the driver keeps of Node's changes outside the
      cache durable, for fsync (DataOnly: fdatasync) - a journaled
      format commits the transaction holding them. DeviceFlushed: every
      dirty cache line of the device was written and the device flushed
      on the way, so the caller need not. Volume lock held. }
    SyncNode: function(Node: PNode; DataOnly: Boolean; out DeviceFlushed: Boolean): TFileSystemStatus;

    { Optional: changes permissions, owner, group or times of Node. A
      format that cannot store a requested change returns
      StatusUnsupported. }
    SetAttributes: function(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;

    { Optional: gives Node (not a directory) a further name, Name in
      Directory. The VFS has checked that Name is free. }
    CreateHardLink: function(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;

    { Optional: the space available for new data. }
    GetFreeSpace: function(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;

    { Optional: removes the name Name of Node (not a directory), which is
      still open. Reading and writing it go on working; if that was its
      last name the driver sets Node^.RemovalPending and keeps the
      storage until FinishRemoval. Without it, open files cannot be
      removed (and not replaced by a rename). }
    RemoveOpenNode: function(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
    { Frees the storage of a node removed while open, when it is closed
      for the last time (before ReleaseNode). }
    FinishRemoval: function(Node: PNode): TFileSystemStatus;

    { Optional: the driver calls between these reach the disk as one
      change (journaled formats), such as removing a file and renaming
      another onto its name. }
    BeginAtomicChange: procedure(Volume: PVolume);
    EndAtomicChange: function(Volume: PVolume): TFileSystemStatus;

    { Optional: discards every free block or cluster of the volume
      (fstrim) through FileSystem.Discards.TrimFreeRange, adding what
      the disk took to Discarded. The volume lock is held and the cache
      flushed. }
    TrimFreeSpace: function(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;
    { Optional: readies a volume mounted read-only on request for
      writing (remount rw), doing what mounting writable does (free
      counts, repairs, journal); StatusReadOnly if it must stay
      read-only. Volume lock held. Without it only virtual volumes are
      made writable again. }
    PrepareForWriting: function(Volume: PVolume): TFileSystemStatus;
    { Optional: encrypted folders (FileSystem.Encryption). Set gives an
      empty folder a policy (StatusAlreadyExists if it has another one;
      StatusAccessDenied without its key); Get reads the policy of a
      folder or file (StatusNotFound if it is not encrypted). }
    SetEncryptionPolicy: function(Node: PNode; const Policy: TEncryptionPolicy): TFileSystemStatus;
    GetEncryptionPolicy: function(Node: PNode; out Policy: TEncryptionPolicy): TFileSystemStatus;
    { Optional: a node in use (Cached) was looked up again and the driver
      made Fresh for it (which the VFS lets go next). A driver whose files
      change behind its back (a shared folder's) brings Cached up to date
      from Fresh; drivers of formats only this system writes leave it
      unset. Volume lock held. }
    UpdateCachedNode: procedure(Cached, Fresh: PNode);
    { Optional: extended attributes (Linux's getxattr, setxattr,
      listxattr and removexattr). Get copies the value of Name into
      Buffer; Capacity 0 asks only for its Size; StatusNotFound if Node
      has no such attribute, StatusNoSpace if Buffer is too small. List
      writes the names, each terminated, the same way. Set gives Name
      the Size bytes at Value (Flags: ExtendedAttributeCreate fails if
      it exists, ExtendedAttributeReplace if it does not); Value nil
      and Size 0 with ExtendedAttributeReplace removes it. }
    GetExtendedAttribute: function(Node: PNode; Name: PChar; Buffer: Pointer; Capacity: LongWord;
      out Size: LongWord): TFileSystemStatus;
    SetExtendedAttribute: function(Node: PNode; Name: PChar; Value: Pointer; Size: LongWord;
      Flags: LongWord): TFileSystemStatus;
    ListExtendedAttributes: function(Node: PNode; Buffer: Pointer; Capacity: LongWord;
      out Size: LongWord): TFileSystemStatus;
    { The format has no owners and no permission bits (FAT, exFAT): the
      VFS makes them up from the mount options (uid, gid, umask, fmask,
      dmask), keeping the driver's read-only attribute. }
    HasNoOwners: Boolean;
    { The driver can write the format, but writing it is risky enough
      (formats of other systems known only from their behaviour, such as
      NTFS) that its volumes are mounted read-only unless the write
      policy allows it (FileSystem.WritePolicy). }
    IsReadOnlyByDefault: Boolean;
    { The format lives in memory, not on a block device (tmpfs): its
      volumes are made by FileSystem.Volumes.MountMemoryVolume, never
      probed. }
    IsVirtual: Boolean;
  end;

  TVolume = record
    Name: array[0..VolumeNameLength - 1] of Char;
    Device: PBlockDevice;
    Driver: PFileSystemDriver;
    { Detected format, for example 'fat32' or 'ext4'. }
    TypeName: array[0..FileSystemTypeNameLength - 1] of Char;
    VolumeLabel: array[0..VolumeLabelLength - 1] of Char;
    RootNode: PNode;
    DriverData: Pointer;
    TotalBytes: QWord;
    IsReadOnly: Boolean;
    { Serializes every driver call on this volume. }
    Lock: TMutex;
    { Nodes currently in use, see "Nodes" above. }
    NodeCache: TListEntry;
    { Set (under Lock) when the volume went away: every operation on it
      fails with StatusVolumeGone from then on. The record itself is
      kept for good, since open files and other kernel tables may still
      name it; the driver's data is given back (Unmount) once the last
      node other than the root is released, which IsUnmounted records. }
    IsGone: Boolean;
    IsUnmounted: Boolean;
    { Nodes in the node cache besides the root, and nodes removed while
      open (out of the cache, still held). }
    NodesInUse: LongInt;
    { Unique since the system started (1, 2, ...): what file information
      reports as the volume a node is on. }
    Number: LongWord;
    { Freed ranges waiting to be discarded (FileSystem.Discards); nil
      when the volume does not discard. }
    Discards: Pointer;
    { How it was mounted (FileSystem.MountOptions): read-only, noexec,
      nosuid, discard, and the owners and masks of formats without
      owners. }
    Options: TMountOptions;
    { The driver and device allow writing: a volume mounted read-only on
      request may be made writable again. }
    CanWrite: Boolean;
    { How many mounts (of any namespace, volumes or bind mounts) have
      their mount point on a directory of this one (FileSystem.Mounts);
      path resolution only looks for mount points while there are any.
      Changed with Lock held. }
    MountsOnVolume: LongInt;
    { Files open for writing on the volume (FileSystem.Files): a remount
      read-only is refused while there are any. Changed with Lock held. }
    OpenWriters: LongInt;
    { Set by the driver when the main boot sector was damaged and the
      volume was mounted from its backup copy (FAT32, exFAT); a writable
      volume then has its main copy repaired. }
    UsedBackupBootSector: Boolean;
    { Set by the VFS once the volume was writable in this mount (mounted
      or remounted so): a driver's PrepareForWriting then has nothing
      left over from before the mount to settle (ext: its journal and
      orphans). }
    HasBeenWritable: Boolean;
    { Read-only only because its format is read-only by default and
      writing it is not allowed (FileSystem.WritePolicy): allowing it
      makes the volume writable. }
    HeldReadOnlyByPolicy: Boolean;
    { Unmounted lazily while in use (FileSystem.Mounts): no longer on the
      list or mounted anywhere, it is retired when its last node in use
      is let go (FileSystem.Files). Changed with Lock held. }
    RetiresWhenIdle: Boolean;
    { What mount lists as the source of a volume without a device (a
      shared folder's mount tag), and the driver's own options as it
      lists them ("trans=virtio,version=9p2000.L,..."); empty for the
      others. }
    Source: array[0..VolumeSourceLength - 1] of Char;
    DriverOptions: array[0..VolumeDriverOptionsLength - 1] of Char;
    { The node whose change the driver is making (its block cache tag,
      see BeginNodeChange), so that syncing that file later writes back
      only the blocks it dirtied. Changed with Lock held. }
    ChangeTag: QWord;
  end;

function FileSystemStatusText(Status: TFileSystemStatus): PChar;
function NodeKindText(Kind: TNodeKind): PChar;

{ Reads ByteCount bytes at ByteOffset of the volume's device through the
  block cache. }
function VolumeRead(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord;
  Buffer: Pointer): Boolean;
function VolumeWrite(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord;
  Buffer: Pointer): Boolean;
function VolumeWriteZeros(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord): Boolean;

function DriverSupportsWriting(Driver: PFileSystemDriver): Boolean;

{ The blocks the driver writes until EndNodeChange belong to Node (the
  volume's lock held): the block cache tags their lines with it
  (Io.BlockCache), and CallSyncHandle writes back only those. A change
  of two directories at once (a rename) uses BeginSharedChange: its
  blocks go with any file's sync. }
procedure BeginNodeChange(Volume: PVolume; Node: PNode);
procedure BeginSharedChange(Volume: PVolume);
procedure EndNodeChange(Volume: PVolume);
{ The cache tag of Node's blocks. }
function NodeChangeTag(Node: PNode): QWord;

implementation

uses
  Io.BlockCache;

function FileSystemStatusText(Status: TFileSystemStatus): PChar;
begin
  case Status of
    StatusSuccess: Result := 'success';
    StatusNotFound: Result := 'not found';
    StatusNotADirectory: Result := 'not a directory';
    StatusIsADirectory: Result := 'is a directory';
    StatusEndOfDirectory: Result := 'end of directory';
    StatusInvalidPath: Result := 'invalid path';
    StatusNameTooLong: Result := 'name too long';
    StatusTooManyLinks: Result := 'too many symbolic links';
    StatusIoError: Result := 'I/O error';
    StatusCorrupted: Result := 'file system is corrupted';
    StatusUnsupported: Result := 'unsupported';
    StatusOutOfMemory: Result := 'out of memory';
    StatusReadOnly: Result := 'read-only';
    StatusAlreadyExists: Result := 'already exists';
    StatusDirectoryNotEmpty: Result := 'directory not empty';
    StatusNoSpace: Result := 'no space left on volume';
    StatusInUse: Result := 'in use';
    StatusInvalidName: Result := 'invalid name';
    StatusAccessDenied: Result := 'access denied';
    StatusVolumeGone: Result := 'volume gone';
    StatusCrossesVolumes: Result := 'crosses volumes';
    StatusNotPermitted: Result := 'not permitted';
  else
    Result := 'unknown status';
  end;
end;

function NodeKindText(Kind: TNodeKind): PChar;
begin
  case Kind of
    NodeKindFile: Result := 'file';
    NodeKindDirectory: Result := 'directory';
    NodeKindSymbolicLink: Result := 'symlink';
    NodeKindFifo: Result := 'fifo';
    NodeKindSocket: Result := 'socket';
  else
    Result := 'other';
  end;
end;

function VolumeRead(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord;
  Buffer: Pointer): Boolean;
begin
  Result := CachedRead(Volume^.Device, ByteOffset, ByteCount, Buffer);
end;

function VolumeWrite(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord;
  Buffer: Pointer): Boolean;
begin
  Result := CachedWriteTagged(Volume^.Device, ByteOffset, ByteCount, Buffer, Volume^.ChangeTag);
end;

function VolumeWriteZeros(Volume: PVolume; ByteOffset: QWord; ByteCount: QWord): Boolean;
begin
  Result := CachedWriteTagged(Volume^.Device, ByteOffset, ByteCount, nil, Volume^.ChangeTag);
end;

function NodeChangeTag(Node: PNode): QWord;
begin
  { 0 is no tag, and the cache's shared tag is High(QWord). }
  Result := (Node^.Information.NodeNumber + 1) and (High(QWord) shr 1);
  if Result = CacheTagNone then
    Result := 1;
end;

procedure BeginNodeChange(Volume: PVolume; Node: PNode);
begin
  Volume^.ChangeTag := NodeChangeTag(Node);
end;

procedure BeginSharedChange(Volume: PVolume);
begin
  Volume^.ChangeTag := CacheTagShared;
end;

procedure EndNodeChange(Volume: PVolume);
begin
  Volume^.ChangeTag := CacheTagNone;
end;

function DriverSupportsWriting(Driver: PFileSystemDriver): Boolean;
begin
  Result := Assigned(Driver^.CreateNode) and Assigned(Driver^.WriteFile) and
    Assigned(Driver^.SetFileSize) and Assigned(Driver^.RemoveNode) and
    Assigned(Driver^.RenameNode) and Assigned(Driver^.Sync);
end;

end.
