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
  The FUSE protocol (Linux 7.3.7's include/uapi/linux/fuse.h, protocol
  7.46): opcodes, flags and the layouts of the messages the client
  (FileSystem.FuseClient) sends and takes, as packed records the sizes
  of fuse.h's structures (checked by FuseClientTest). Plain Pascal, so
  the host test builds it too.

  A request is a fuse_in_header (len, opcode, unique, nodeid, uid, gid,
  pid, total_extlen) and the operation's arguments; a reply a
  fuse_out_header (len, error as a negative errno, unique) and, without
  an error, the operation's results. All little-endian.
}
unit FileSystem.FuseProtocol;

{$mode objfpc}

interface

const
  { FUSE_KERNEL_VERSION and FUSE_KERNEL_MINOR_VERSION. }
  FuseKernelVersion = 7;
  FuseKernelMinorVersion = 46;
  { FUSE_ROOT_ID. }
  FuseRootId = 1;
  { FUSE_MIN_READ_BUFFER. }
  FuseMinimumReadBuffer = 8192;
  { FUSE_INVALID_UIDGID. }
  FuseInvalidId = $FFFFFFFF;
  { fuse_i.h's FUSE_NAME_LOW_MAX (before FUSE_MAX_PAGES) and
    FUSE_NAME_MAX (PATH_MAX - 1, with more than one page a request). }
  FuseNameLowMaximum = 1024;
  FuseNameMaximum = 4095;
  { fuse_i.h's FUSE_DEFAULT_MAX_PAGES_PER_REQ and inode.c's
    fuse_max_pages_limit. }
  FuseDefaultMaximumPages = 32;
  FuseMaximumPagesLimit = 256;
  { virtio_fs.c's FUSE_HEADER_OVERHEAD (pages of a request's queue
    entries that are not data). }
  FuseHeaderOverhead = 4;
  { XATTR_SIZE_MAX and XATTR_LIST_MAX. }
  FuseXattrSizeMaximum = 65536;
  FuseXattrListMaximum = 65536;
  { ERESTARTSYS: a reply's error must lie between -ERESTARTSYS and 0. }
  FuseRestartSystemCall = 512;

  { enum fuse_opcode. }
  FuseOpcodeLookup = 1;
  FuseOpcodeForget = 2;
  FuseOpcodeGetattr = 3;
  FuseOpcodeSetattr = 4;
  FuseOpcodeReadlink = 5;
  FuseOpcodeSymlink = 6;
  FuseOpcodeMknod = 8;
  FuseOpcodeMkdir = 9;
  FuseOpcodeUnlink = 10;
  FuseOpcodeRmdir = 11;
  FuseOpcodeRename = 12;
  FuseOpcodeLink = 13;
  FuseOpcodeOpen = 14;
  FuseOpcodeRead = 15;
  FuseOpcodeWrite = 16;
  FuseOpcodeStatfs = 17;
  FuseOpcodeRelease = 18;
  FuseOpcodeFsync = 20;
  FuseOpcodeSetxattr = 21;
  FuseOpcodeGetxattr = 22;
  FuseOpcodeListxattr = 23;
  FuseOpcodeRemovexattr = 24;
  FuseOpcodeFlush = 25;
  FuseOpcodeInit = 26;
  FuseOpcodeOpendir = 27;
  FuseOpcodeReaddir = 28;
  FuseOpcodeReleasedir = 29;
  FuseOpcodeFsyncdir = 30;
  FuseOpcodeGetlk = 31;
  FuseOpcodeSetlk = 32;
  FuseOpcodeSetlkw = 33;
  FuseOpcodeAccess = 34;
  FuseOpcodeCreate = 35;
  FuseOpcodeInterrupt = 36;
  FuseOpcodeBmap = 37;
  FuseOpcodeDestroy = 38;
  FuseOpcodeIoctl = 39;
  FuseOpcodePoll = 40;
  FuseOpcodeNotifyReply = 41;
  FuseOpcodeBatchForget = 42;
  FuseOpcodeFallocate = 43;
  FuseOpcodeReaddirplus = 44;
  FuseOpcodeRename2 = 45;
  FuseOpcodeLseek = 46;
  FuseOpcodeCopyFileRange = 47;
  FuseOpcodeSetupmapping = 48;
  FuseOpcodeRemovemapping = 49;
  FuseOpcodeSyncfs = 50;
  FuseOpcodeTmpfile = 51;
  FuseOpcodeStatx = 52;
  FuseOpcodeCopyFileRange64 = 53;

  { FUSE_INIT's flags (bits 32..63 travel in flags2). }
  FuseAsyncRead = QWord(1) shl 0;
  FusePosixLocks = QWord(1) shl 1;
  FuseFileOps = QWord(1) shl 2;
  FuseAtomicOpenTruncate = QWord(1) shl 3;
  FuseExportSupport = QWord(1) shl 4;
  FuseBigWrites = QWord(1) shl 5;
  FuseDontMask = QWord(1) shl 6;
  FuseSpliceWrite = QWord(1) shl 7;
  FuseSpliceMove = QWord(1) shl 8;
  FuseSpliceRead = QWord(1) shl 9;
  FuseFlockLocks = QWord(1) shl 10;
  FuseHasIoctlDirectory = QWord(1) shl 11;
  FuseAutoInvalidateData = QWord(1) shl 12;
  FuseDoReaddirplus = QWord(1) shl 13;
  FuseReaddirplusAuto = QWord(1) shl 14;
  FuseAsyncDirectIo = QWord(1) shl 15;
  FuseWritebackCache = QWord(1) shl 16;
  FuseNoOpenSupport = QWord(1) shl 17;
  FuseParallelDirectoryOperations = QWord(1) shl 18;
  FuseHandleKillPrivileges = QWord(1) shl 19;
  FusePosixAcl = QWord(1) shl 20;
  FuseAbortError = QWord(1) shl 21;
  FuseMaximumPages = QWord(1) shl 22;
  FuseCacheSymlinks = QWord(1) shl 23;
  FuseNoOpendirSupport = QWord(1) shl 24;
  FuseExplicitInvalidateData = QWord(1) shl 25;
  FuseMapAlignment = QWord(1) shl 26;
  FuseSubmounts = QWord(1) shl 27;
  FuseHandleKillPrivilegesV2 = QWord(1) shl 28;
  FuseSetxattrExtended = QWord(1) shl 29;
  FuseInitExtended = QWord(1) shl 30;
  FuseInitReserved = QWord(1) shl 31;
  FuseSecurityContext = QWord(1) shl 32;
  FuseHasInodeDax = QWord(1) shl 33;
  FuseCreateSupplementaryGroup = QWord(1) shl 34;
  FuseHasExpireOnly = QWord(1) shl 35;
  FuseDirectIoAllowMmap = QWord(1) shl 36;
  FusePassthrough = QWord(1) shl 37;
  FuseNoExportSupport = QWord(1) shl 38;
  FuseHasResend = QWord(1) shl 39;
  FuseAllowIdmap = QWord(1) shl 40;
  FuseOverIoUring = QWord(1) shl 41;
  FuseRequestTimeout = QWord(1) shl 42;
  FuseHasIoUringBufferPool = QWord(1) shl 43;

  { FATTR_*: fuse_setattr_in's valid. }
  FuseAttributeMode = 1 shl 0;
  FuseAttributeUid = 1 shl 1;
  FuseAttributeGid = 1 shl 2;
  FuseAttributeSize = 1 shl 3;
  FuseAttributeAtime = 1 shl 4;
  FuseAttributeMtime = 1 shl 5;
  FuseAttributeFileHandle = 1 shl 6;
  FuseAttributeAtimeNow = 1 shl 7;
  FuseAttributeMtimeNow = 1 shl 8;
  FuseAttributeLockOwner = 1 shl 9;
  FuseAttributeCtime = 1 shl 10;
  FuseAttributeKillSuidGid = 1 shl 11;

  { FOPEN_*: fuse_open_out's open_flags. }
  FuseOpenDirectIo = 1 shl 0;
  FuseOpenKeepCache = 1 shl 1;
  FuseOpenNonSeekable = 1 shl 2;
  FuseOpenCacheDirectory = 1 shl 3;
  FuseOpenStream = 1 shl 4;
  FuseOpenNoFlush = 1 shl 5;
  FuseOpenParallelDirectWrites = 1 shl 6;
  FuseOpenPassthrough = 1 shl 7;

  { fuse_release_in's release_flags, getattr, write, fsync. }
  FuseReleaseFlush = 1 shl 0;
  FuseGetattrFileHandle = 1 shl 0;
  FuseWriteCache = 1 shl 0;
  FuseWriteLockOwner = 1 shl 1;
  FuseWriteKillSuidGid = 1 shl 2;
  FuseFsyncDataSync = 1 shl 0;
  { FUSE_ATTR_* (fuse_attr's flags). }
  FuseAttrSubmount = 1 shl 0;
  FuseAttrDax = 1 shl 1;
  { FUSE_SETXATTR_ACL_KILL_SGID. }
  FuseSetxattrAclKillSgid = 1 shl 0;

  { The open flags (Linux's O_* values, as fuse_open_in carries them). }
  FuseOpenReadOnly = $0000;
  FuseOpenWriteOnly = $0001;
  FuseOpenReadWrite = $0002;
  FuseOpenCreate = $0040;
  FuseOpenExclusive = $0080;
  FuseOpenTruncate = $0200;
  FuseOpenAppend = $0400;
  FuseOpenLargeFile = $8000;
  FuseOpenDirectory = $10000;

  { The compat sizes Linux checks short replies and old servers by. }
  FuseCompatibleEntryOutSize = 120;
  FuseCompatibleAttrOutSize = 96;
  FuseCompatibleMknodInSize = 8;
  FuseCompatibleWriteInSize = 24;
  FuseCompatibleStatfsSize = 48;
  FuseCompatibleSetxattrInSize = 8;
  FuseCompatibleInitOutSize = 8;
  FuseCompatible22InitOutSize = 24;

  { The kinds in st_mode, as fuse_attr carries them. }
  FuseModeTypeMask = $F000;
  FuseModeFifo = $1000;
  FuseModeCharacter = $2000;
  FuseModeDirectory = $4000;
  FuseModeBlock = $6000;
  FuseModeRegular = $8000;
  FuseModeSymbolicLink = $A000;
  FuseModeSocket = $C000;
  FuseModeSetGroupId = $400;

  { fuse_dirent's type (DT_*). }
  FuseDirectoryTypeFifo = 1;
  FuseDirectoryTypeCharacter = 2;
  FuseDirectoryTypeDirectory = 4;
  FuseDirectoryTypeBlock = 6;
  FuseDirectoryTypeRegular = 8;
  FuseDirectoryTypeSymbolicLink = 10;
  FuseDirectoryTypeSocket = 12;

  { renameat2's flags (RENAME2). }
  FuseRenameNoReplace = 1;
  FuseRenameExchange = 2;

  { setxattr's flags. }
  FuseXattrCreate = 1;
  FuseXattrReplace = 2;

type
  TFuseInHeader = packed record
    Length: LongWord;
    Opcode: LongWord;
    Unique: QWord;
    NodeId: QWord;
    Uid: LongWord;
    Gid: LongWord;
    Pid: LongWord;
    TotalExtensionLength: Word;
    Padding: Word;
  end;
  PFuseInHeader = ^TFuseInHeader;

  TFuseOutHeader = packed record
    Length: LongWord;
    Error: LongInt;
    Unique: QWord;
  end;
  PFuseOutHeader = ^TFuseOutHeader;

  TFuseAttr = packed record
    Ino: QWord;
    Size: QWord;
    Blocks: QWord;
    Atime: QWord;
    Mtime: QWord;
    Ctime: QWord;
    AtimeNanoseconds: LongWord;
    MtimeNanoseconds: LongWord;
    CtimeNanoseconds: LongWord;
    Mode: LongWord;
    LinkCount: LongWord;
    Uid: LongWord;
    Gid: LongWord;
    Rdev: LongWord;
    BlockSize: LongWord;
    Flags: LongWord;
  end;

  TFuseEntryOut = packed record
    NodeId: QWord;
    Generation: QWord;
    EntryValid: QWord;
    AttrValid: QWord;
    EntryValidNanoseconds: LongWord;
    AttrValidNanoseconds: LongWord;
    Attr: TFuseAttr;
  end;
  PFuseEntryOut = ^TFuseEntryOut;

  TFuseForgetIn = packed record
    LookupCount: QWord;
  end;

  TFuseGetattrIn = packed record
    GetattrFlags: LongWord;
    Dummy: LongWord;
    FileHandle: QWord;
  end;

  TFuseAttrOut = packed record
    AttrValid: QWord;
    AttrValidNanoseconds: LongWord;
    Dummy: LongWord;
    Attr: TFuseAttr;
  end;
  PFuseAttrOut = ^TFuseAttrOut;

  TFuseMknodIn = packed record
    Mode: LongWord;
    Rdev: LongWord;
    Umask: LongWord;
    Padding: LongWord;
  end;

  TFuseMkdirIn = packed record
    Mode: LongWord;
    Umask: LongWord;
  end;

  TFuseRenameIn = packed record
    NewDirectory: QWord;
  end;

  TFuseRename2In = packed record
    NewDirectory: QWord;
    Flags: LongWord;
    Padding: LongWord;
  end;

  TFuseLinkIn = packed record
    OldNodeId: QWord;
  end;

  TFuseSetattrIn = packed record
    Valid: LongWord;
    Padding: LongWord;
    FileHandle: QWord;
    Size: QWord;
    LockOwner: QWord;
    Atime: QWord;
    Mtime: QWord;
    Ctime: QWord;
    AtimeNanoseconds: LongWord;
    MtimeNanoseconds: LongWord;
    CtimeNanoseconds: LongWord;
    Mode: LongWord;
    Unused4: LongWord;
    Uid: LongWord;
    Gid: LongWord;
    Unused5: LongWord;
  end;

  TFuseOpenIn = packed record
    Flags: LongWord;
    OpenFlags: LongWord;
  end;

  TFuseCreateIn = packed record
    Flags: LongWord;
    Mode: LongWord;
    Umask: LongWord;
    OpenFlags: LongWord;
  end;

  TFuseOpenOut = packed record
    FileHandle: QWord;
    OpenFlags: LongWord;
    BackingId: LongInt;
  end;
  PFuseOpenOut = ^TFuseOpenOut;

  TFuseReleaseIn = packed record
    FileHandle: QWord;
    Flags: LongWord;
    ReleaseFlags: LongWord;
    LockOwner: QWord;
  end;

  TFuseFlushIn = packed record
    FileHandle: QWord;
    Unused: LongWord;
    Padding: LongWord;
    LockOwner: QWord;
  end;

  TFuseReadIn = packed record
    FileHandle: QWord;
    Offset: QWord;
    Size: LongWord;
    ReadFlags: LongWord;
    LockOwner: QWord;
    Flags: LongWord;
    Padding: LongWord;
  end;

  TFuseWriteIn = packed record
    FileHandle: QWord;
    Offset: QWord;
    Size: LongWord;
    WriteFlags: LongWord;
    LockOwner: QWord;
    Flags: LongWord;
    Padding: LongWord;
  end;

  TFuseWriteOut = packed record
    Size: LongWord;
    Padding: LongWord;
  end;
  PFuseWriteOut = ^TFuseWriteOut;

  TFuseKstatfs = packed record
    Blocks: QWord;
    FreeBlocks: QWord;
    AvailableBlocks: QWord;
    Files: QWord;
    FreeFiles: QWord;
    BlockSize: LongWord;
    NameLength: LongWord;
    FragmentSize: LongWord;
    Padding: LongWord;
    Spare: array[0..5] of LongWord;
  end;
  PFuseKstatfs = ^TFuseKstatfs;

  TFuseFsyncIn = packed record
    FileHandle: QWord;
    FsyncFlags: LongWord;
    Padding: LongWord;
  end;

  TFuseSetxattrIn = packed record
    Size: LongWord;
    Flags: LongWord;
    SetxattrFlags: LongWord;
    Padding: LongWord;
  end;

  TFuseGetxattrIn = packed record
    Size: LongWord;
    Padding: LongWord;
  end;

  TFuseGetxattrOut = packed record
    Size: LongWord;
    Padding: LongWord;
  end;
  PFuseGetxattrOut = ^TFuseGetxattrOut;

  TFuseInitIn = packed record
    Major: LongWord;
    Minor: LongWord;
    MaximumReadahead: LongWord;
    Flags: LongWord;
    Flags2: LongWord;
    Unused: array[0..10] of LongWord;
  end;
  PFuseInitIn = ^TFuseInitIn;

  TFuseInitOut = packed record
    Major: LongWord;
    Minor: LongWord;
    MaximumReadahead: LongWord;
    Flags: LongWord;
    MaximumBackground: Word;
    CongestionThreshold: Word;
    MaximumWrite: LongWord;
    TimeGranularity: LongWord;
    MaximumPages: Word;
    MapAlignment: Word;
    Flags2: LongWord;
    MaximumStackDepth: LongWord;
    RequestTimeout: Word;
    Unused: array[0..10] of Word;
  end;
  PFuseInitOut = ^TFuseInitOut;

  TFuseSyncfsIn = packed record
    Padding: QWord;
  end;

  TFuseDirent = packed record
    Ino: QWord;
    Offset: QWord;
    NameLength: LongWord;
    Kind: LongWord;
    { The name follows, then padding to 8 bytes. }
  end;
  PFuseDirent = ^TFuseDirent;

const
  { FUSE_NAME_OFFSET. }
  FuseNameOffset = SizeOf(TFuseDirent);

{ FUSE_DIRENT_ALIGN / FUSE_REC_ALIGN. }
function FuseRecordAlign(Value: LongWord): LongWord; inline;
{ FUSE_DIRENT_SIZE of an entry with a name NameLength bytes long. }
function FuseDirentSize(NameLength: LongWord): LongWord; inline;

implementation

function FuseRecordAlign(Value: LongWord): LongWord; inline;
begin
  Result := (Value + 7) and not LongWord(7);
end;

function FuseDirentSize(NameLength: LongWord): LongWord; inline;
begin
  Result := FuseRecordAlign(FuseNameOffset + NameLength);
end;

end.
