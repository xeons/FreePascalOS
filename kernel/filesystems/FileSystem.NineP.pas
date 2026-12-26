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
  9p, the Plan 9 shared folder file system (Linux 7.3.7's fs/9p: v9fs.c,
  vfs_super.c, vfs_inode_dotl.c, vfs_file.c, vfs_dir.c, vfs_addr.c,
  xattr.c, fid.c, cache.c) over the 9P2000.L client
  (FileSystem.NinePClient) and a transport channel named by its mount
  tag (FileSystem.TransportChannels; Drivers.Virtio9p's for virtio).

    mount -t 9p -o trans=virtio,version=9p2000.L,msize=262144 TAG DIR

  The options are v9fs_param_spec's: trans (virtio), version (only
  9p2000.L), msize, cache (none, readahead, mmap, loose, fscache or a
  number, get_cache_mode), access (user, any, client or a uid), uname,
  aname, noxattr, directio, ignoreqv, posixacl, locktimeout,
  negtimeout, dfltuid, dfltgid, afid, debug, nodevmap, cachetag and
  the fd, tcp and rdma transports' (accepted, unused); unknown options
  are ignored, as v9fs_parse_param ignores them ("traditionally 9p has
  ignored unknown mount options").

  Nodes and fids: each node holds the fid walked to it (fid.c's dentry
  fids: Twalk of one name from the directory's fid, then Tgetattr of
  P9_STATS_ALL, as v9fs_vfs_lookup and v9fs_inode_from_fid_dotl). The
  VFS has no open or close for drivers, so a node opens its own fids
  when it is first read or written (a clone of its fid, Tlopen
  O_RDWR|O_LARGEFILE, or O_RDONLY / O_WRONLY when the server refuses
  that) and clunks every fid when the node is let go. A file made with
  Tlcreate keeps the create's open fid, as v9fs_vfs_atomic_open_dotl
  assigns it to the file. The node number is the qid's path (QID2INO).

  Attributes: Tgetattr's st_mode, uid, gid, nlink, size, blocks (in 512
  byte units) and the four times. Tsetattr's valid bits are
  v9fs_mapped_iattr_valid's (P9_ATTR_*): chmod and chown with
  P9_ATTR_CTIME, a size change with P9_ATTR_MTIME|P9_ATTR_CTIME (as
  do_truncate), explicit times with P9_ATTR_ATIME_SET /
  P9_ATTR_MTIME_SET, "now" without them; uid and gid not changed are
  INVALID_UID and INVALID_GID.

  Cache modes (v9fs.h's cache bits), as far as this VFS expresses them:
  the VFS looks every name up again (it keeps no names), so without
  CACHE_META (none, readahead, mmap) a node already in use takes the
  attributes the new lookup brought (UpdateCachedNode), and after a
  write its attributes are read again; with it (loose, fscache) the
  attributes are the node's own until it is let go, and writes only
  move its size. With CACHE_FILE (all but none), reads go through a
  read-ahead buffer of maxdata bytes (vfs_super.c's ra_pages =
  maxdata >> PAGE_SHIFT) unless directio, or the qid's version is 0
  without ignoreqv (a synthetic file "never cached"); the buffer is
  dropped on a write, a size change and when the qid's version or the
  size changed at a lookup. There is no page cache here, so writes go
  straight to the server in every mode (cache=loose's write-back
  happens at once) and shared mappings work in every mode (Linux
  refuses writable shared mappings without CACHE_WRITEBACK).

  Access: one attach per mount (v9fs_session_init's: uname, aname, and
  n_uname INVALID_UID, or the uid of access=UID), and every request
  goes through its fids; the VFS checks permissions on the client, as
  access=client (9P2000.L's default) does. Linux's per-user attaches
  for access=user and access=client are not made.

  Extended attributes (xattr.c): Txattrwalk with the name (an empty
  name lists them), reading the attribute fid; setting clones the
  node's fid, Txattrcreate, writes the value and clunks it (the clunk
  commits); removal is a set of nothing with XATTR_REPLACE, as
  __vfs_removexattr. noxattr turns them off.
}
unit FileSystem.NineP;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.MountOptions,
  FileSystem.Types;

const
  NinePTypeName = '9p';

  { enum p9_cache_bits. }
  NineCacheNone = $00;
  NineCacheFile = $01;
  NineCacheMeta = $02;
  NineCacheWriteback = $04;
  NineCacheLoose = $08;
  NineCacheFscache = $80;
  { enum p9_cache_shortcuts. }
  NineCacheShortcutNone = $00;
  NineCacheShortcutReadahead = $01;
  NineCacheShortcutMmap = $05;
  NineCacheShortcutLoose = $0F;
  NineCacheShortcutFscache = $8F;

  { enum p9_session_flags. }
  NineFlagProto2000L = $02;
  NineFlagAccessSingle = $04;
  NineFlagAccessUser = $08;
  NineFlagAccessClient = $10;
  NineFlagPosixAcl = $20;
  NineFlagNoXattr = $40;
  NineFlagIgnoreQidVersion = $80;
  NineFlagDirectIo = $100;
  NineFlagSync = $200;
  NineFlagNegativeTimeoutSet = $400;
  NineFlagAccessMask = NineFlagAccessSingle or NineFlagAccessUser or NineFlagAccessClient;

type
  { What a 9p mount was asked for. }
  TNinePMountOptions = record
    Transport: array[0..15] of Char;
    MessageSize: LongWord;
    Cache: LongWord;
    Flags: LongWord;
    AccessUid: LongWord;
    UserName: array[0..255] of Char;
    AttachName: array[0..255] of Char;
    DefaultUid: LongWord;
    DefaultGid: LongWord;
    LockTimeoutSeconds: LongWord;
  end;

function NinePFileSystemDriver: PFileSystemDriver;

{ Reads the 9p options of Text (comma separated: what the generic
  mount options left), with Linux's defaults first. False (and
  ErrorText names the option) for a value Linux refuses. }
function ParseNinePOptions(Text: PChar; out Options: TNinePMountOptions; ErrorText: PChar;
  ErrorCapacity: Integer): Boolean;

{ Mounts the share whose channel is named Tag with the 9p options
  DriverOptions; Error is an errno (ENOENT: no such tag, EBUSY: its
  channel is in use, EINVAL: a bad option, EREMOTEIO: the server's
  version). }
function MountNinePVolume(Tag, DriverOptions: PChar; const Options: TMountOptions;
  out Error: LongInt): PVolume;

{ The cache mode's name, as Linux's show_options would write it. }
function NineCacheModeText(Cache: LongWord): PChar;

{ The requests a 9p volume's session sent (for the self test). }
function NinePRequestCount(Volume: PVolume): QWord;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Runtime.Time,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.TextBuffers,
  FileSystem.NinePProtocol,
  FileSystem.NinePClient,
  FileSystem.TransportChannels,
  FileSystem.Volumes,
  Debug.Output;

const
  { V9FS_DEFUSER, V9FS_DEFANAME, V9FS_DEFUID and V9FS_DEFGID. }
  DefaultUserName = 'nobody';
  DefaultUidValue = $FFFFFFFE;
  { P9_LOCK_TIMEOUT: 30 seconds. }
  DefaultLockTimeoutSeconds = 30;
  NodeNoFid = NineNoFid;
  BlockUnitBytes = 512;
  SymbolicLinkCapacity = 4096;

type
  PNineVolume = ^TNineVolume;
  TNineVolume = record
    Client: PNinePClient;
    Channel: PTransportChannel;
    Options: TNinePMountOptions;
    RootFid: LongWord;
    { v9ses->maxdata: msize - P9_IOHDRSZ. }
    MaximumData: LongWord;
  end;

  PNineNode = ^TNineNode;
  TNineNode = record
    Node: TNode;
    { The fid walked to the node (never opened). }
    Fid: LongWord;
    Qid: TNinePQid;
    { st_mode as the server gave it (with the kind). }
    FullMode: LongWord;
    { Opened fids: for reading and for writing (one fid if O_RDWR was
      allowed), with their iounit. }
    ReadFid: LongWord;
    WriteFid: LongWord;
    IoUnit: LongWord;
    { Read-ahead (CACHE_FILE): Ahead bytes of the file from AheadOffset. }
    AheadData: PByte;
    AheadOffset: QWord;
    AheadBytes: LongWord;
    { A directory's last Treaddir: what came for DirectoryOffset. }
    DirectoryData: PByte;
    DirectoryOffset: QWord;
    DirectoryBytes: LongWord;
    DirectoryValid: Boolean;
  end;

  { What MountNinePVolume hands the driver's Mount. }
  PNineMountRequest = ^TNineMountRequest;
  TNineMountRequest = record
    Channel: PTransportChannel;
    Options: TNinePMountOptions;
    Error: LongInt;
  end;

var
  Driver: TFileSystemDriver;

function NineVolumeOf(Volume: PVolume): PNineVolume; inline;
begin
  Result := PNineVolume(Volume^.DriverData);
end;

function NineNodeOf(Node: PNode): PNineNode; inline;
begin
  Result := PNineNode(Node);
end;

{ --- Errors ---------------------------------------------------------------------- }

function StatusOfError(Error: LongInt): TFileSystemStatus;
begin
  case Error of
    0: Result := StatusSuccess;
    NineErrorNotFound, NineErrorNoData: Result := StatusNotFound;
    NineErrorPermission: Result := StatusNotPermitted;
    NineErrorAccess: Result := StatusAccessDenied;
    NineErrorExists: Result := StatusAlreadyExists;
    NineErrorNotDirectory: Result := StatusNotADirectory;
    NineErrorIsDirectory: Result := StatusIsADirectory;
    NineErrorNotEmpty: Result := StatusDirectoryNotEmpty;
    NineErrorNoSpace, NineErrorQuota, NineErrorFileTooBig, NineErrorRange: Result := StatusNoSpace;
    NineErrorReadOnly: Result := StatusReadOnly;
    NineErrorNameTooLong: Result := StatusNameTooLong;
    NineErrorLoop, NineErrorTooManyLinks: Result := StatusTooManyLinks;
    NineErrorCrossDevice: Result := StatusCrossesVolumes;
    NineErrorNotSupported, NineErrorNotImplemented: Result := StatusUnsupported;
    NineErrorBusy: Result := StatusInUse;
    NineErrorNoMemory: Result := StatusOutOfMemory;
    NineErrorInvalid: Result := StatusInvalidName;
  else
    Result := StatusIoError;
  end;
end;

{ --- Options --------------------------------------------------------------------- }

procedure SetDefaultNinePOptions(out Options: TNinePMountOptions);
begin
  FillMemory(@Options, SizeOf(Options), 0);
  CopyText(@Options.Transport[0], 'virtio', SizeOf(Options.Transport));
  { v9fs_init_fs_context. }
  Options.MessageSize := NineDefaultMessageSize;
  Options.Cache := NineCacheNone;
  CopyText(@Options.UserName[0], DefaultUserName, SizeOf(Options.UserName));
  Options.AttachName[0] := #0;
  Options.AccessUid := NineInvalidId;
  Options.DefaultUid := DefaultUidValue;
  Options.DefaultGid := DefaultUidValue;
  Options.LockTimeoutSeconds := DefaultLockTimeoutSeconds;
  { v9fs_session_init: 9P2000.L means access=client. }
  Options.Flags := NineFlagProto2000L or NineFlagAccessClient;
end;

function ParseNumber(Text: PChar; out Value: QWord): Boolean;
var
  Base: LongWord;
  Digit: LongWord;
begin
  { kstrtouint with base 0: 0x for hexadecimal, a leading 0 octal. }
  Value := 0;
  if (Text = nil) or (Text^ = #0) then
    Exit(False);
  Base := 10;
  if (Text[0] = '0') and ((Text[1] = 'x') or (Text[1] = 'X')) then
  begin
    Base := 16;
    Inc(Text, 2);
    if Text^ = #0 then
      Exit(False);
  end
  else if (Text[0] = '0') and (Text[1] <> #0) then
  begin
    Base := 8;
    Inc(Text);
  end;
  while Text^ <> #0 do
  begin
    case Text^ of
      '0'..'9': Digit := Ord(Text^) - Ord('0');
      'a'..'f': Digit := Ord(Text^) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text^) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if Digit >= Base then
      Exit(False);
    if Value > (High(QWord) - Digit) div Base then
      Exit(False);
    Value := Value * Base + Digit;
    Inc(Text);
  end;
  Result := True;
end;

function ParseDecimal(Text: PChar; out Value: QWord): Boolean;
var
  Digit: LongWord;
begin
  Value := 0;
  if (Text = nil) or (Text^ = #0) then
    Exit(False);
  while Text^ <> #0 do
  begin
    if (Text^ < '0') or (Text^ > '9') then
      Exit(False);
    Digit := Ord(Text^) - Ord('0');
    if Value > (High(QWord) - Digit) div 10 then
      Exit(False);
    Value := Value * 10 + Digit;
    Inc(Text);
  end;
  Result := True;
end;

{ get_cache_mode. }
function CacheModeOf(Text: PChar; out Cache: LongWord): Boolean;
var
  Value: QWord;
begin
  Result := True;
  if TextIsEqual(Text, 'loose') then
    Cache := NineCacheShortcutLoose
  else if TextIsEqual(Text, 'fscache') then
    Cache := NineCacheShortcutFscache
  else if TextIsEqual(Text, 'mmap') then
    Cache := NineCacheShortcutMmap
  else if TextIsEqual(Text, 'readahead') then
    Cache := NineCacheShortcutReadahead
  else if TextIsEqual(Text, 'none') then
    Cache := NineCacheShortcutNone
  else if ParseNumber(Text, Value) and (Value <= $7FFFFFFF) then
    Cache := LongWord(Value)
  else
  begin
    Cache := 0;
    Result := False;
  end;
end;

function NineCacheModeText(Cache: LongWord): PChar;
begin
  case Cache of
    NineCacheShortcutNone: Result := 'none';
    NineCacheShortcutReadahead: Result := 'readahead';
    NineCacheShortcutMmap: Result := 'mmap';
    NineCacheShortcutLoose: Result := 'loose';
    NineCacheShortcutFscache: Result := 'fscache';
  else
    Result := 'custom';
  end;
end;

procedure TakeWord(Text: PChar; var Position: Integer; Name: PChar; NameCapacity: Integer; Value: PChar;
  ValueCapacity: Integer; out HasValue: Boolean);
var
  Length: Integer;
begin
  HasValue := False;
  Length := 0;
  while (Text[Position] <> #0) and (Text[Position] <> ',') and (Text[Position] <> '=') do
  begin
    if Length < NameCapacity - 1 then
    begin
      Name[Length] := Text[Position];
      Inc(Length);
    end;
    Inc(Position);
  end;
  Name[Length] := #0;
  Length := 0;
  if Text[Position] = '=' then
  begin
    HasValue := True;
    Inc(Position);
    while (Text[Position] <> #0) and (Text[Position] <> ',') do
    begin
      if Length < ValueCapacity - 1 then
      begin
        Value[Length] := Text[Position];
        Inc(Length);
      end;
      Inc(Position);
    end;
  end;
  Value[Length] := #0;
  if Text[Position] = ',' then
    Inc(Position);
end;

function ParseNinePOptions(Text: PChar; out Options: TNinePMountOptions; ErrorText: PChar;
  ErrorCapacity: Integer): Boolean;
var
  Position: Integer;
  Name: array[0..31] of Char;
  Value: array[0..255] of Char;
  HasValue: Boolean;
  Number: QWord;
  Cache: LongWord;

  function Refuse: Boolean;
  begin
    CopyText(ErrorText, @Name[0], ErrorCapacity);
    Result := False;
  end;

begin
  SetDefaultNinePOptions(Options);
  if ErrorCapacity > 0 then
    ErrorText[0] := #0;
  Result := True;
  if Text = nil then
    Exit;
  Position := 0;
  while Text[Position] <> #0 do
  begin
    TakeWord(Text, Position, @Name[0], SizeOf(Name), @Value[0], SizeOf(Value), HasValue);
    if Name[0] = #0 then
      Continue;
    if TextIsEqual(@Name[0], 'trans') then
    begin
      if not TransportIsKnown(ChannelKindNineP, @Value[0]) then
      begin
        DebugBeginMessage;
        DebugWriteTag('9p');
        DebugWrite('Could not find request transport: ');
        DebugWriteLine(@Value[0]);
        DebugEndMessage;
        Exit(Refuse);
      end;
      CopyText(@Options.Transport[0], @Value[0], SizeOf(Options.Transport));
    end
    else if TextIsEqual(@Name[0], 'version') then
    begin
      { fsparam_enum: "9p2000", "9p2000.u", "9p2000.L". Only .L is
        spoken here. }
      if not TextIsEqual(@Value[0], '9p2000.L') then
        Exit(Refuse);
    end
    else if TextIsEqual(@Name[0], 'noextend') then
      { Opt_legacy: the legacy protocol, not spoken. }
      Exit(Refuse)
    else if TextIsEqual(@Name[0], 'msize') then
    begin
      if not ParseDecimal(@Value[0], Number) or (Number > $FFFFFFFF) then
        Exit(Refuse);
      if Number < NineMinimumMessageSize then
      begin
        DebugBeginMessage;
        DebugWriteTag('9p');
        DebugWriteLine('msize should be at least 4k');
        DebugEndMessage;
        Exit(Refuse);
      end;
      if Number > $7FFFFFFF then
      begin
        DebugBeginMessage;
        DebugWriteTag('9p');
        DebugWriteLine('msize too big');
        DebugEndMessage;
        Exit(Refuse);
      end;
      Options.MessageSize := LongWord(Number);
    end
    else if TextIsEqual(@Name[0], 'cache') then
    begin
      if not CacheModeOf(@Value[0], Cache) then
      begin
        DebugBeginMessage;
        DebugWriteTag('9p');
        DebugWrite('Unknown Cache mode or invalid value ');
        DebugWriteLine(@Value[0]);
        DebugEndMessage;
        Exit(Refuse);
      end;
      Options.Cache := Cache;
    end
    else if TextIsEqual(@Name[0], 'access') then
    begin
      Options.Flags := Options.Flags and not NineFlagAccessMask;
      if TextIsEqual(@Value[0], 'user') then
        Options.Flags := Options.Flags or NineFlagAccessUser
      else if TextIsEqual(@Value[0], 'any') then
        Options.Flags := Options.Flags or NineFlagAccessMask
      else if TextIsEqual(@Value[0], 'client') then
        Options.Flags := Options.Flags or NineFlagAccessClient
      else
      begin
        Options.Flags := Options.Flags or NineFlagAccessSingle;
        if not ParseDecimal(@Value[0], Number) or (Number >= $FFFFFFFF) then
        begin
          DebugBeginMessage;
          DebugWriteTag('9p');
          DebugWrite('Unknown access argument ');
          DebugWriteLine(@Value[0]);
          DebugEndMessage;
          Exit(Refuse);
        end;
        Options.AccessUid := LongWord(Number);
      end;
    end
    else if TextIsEqual(@Name[0], 'uname') then
      CopyText(@Options.UserName[0], @Value[0], SizeOf(Options.UserName))
    else if TextIsEqual(@Name[0], 'aname') then
      CopyText(@Options.AttachName[0], @Value[0], SizeOf(Options.AttachName))
    else if TextIsEqual(@Name[0], 'noxattr') then
      Options.Flags := Options.Flags or NineFlagNoXattr
    else if TextIsEqual(@Name[0], 'directio') then
      Options.Flags := Options.Flags or NineFlagDirectIo
    else if TextIsEqual(@Name[0], 'ignoreqv') then
      Options.Flags := Options.Flags or NineFlagIgnoreQidVersion
    else if TextIsEqual(@Name[0], 'posixacl') then
      Options.Flags := Options.Flags or NineFlagPosixAcl
    else if TextIsEqual(@Name[0], 'locktimeout') then
    begin
      if not ParseDecimal(@Value[0], Number) or (Number < 1) or (Number > $FFFFFFFF) then
        Exit(Refuse);
      Options.LockTimeoutSeconds := LongWord(Number);
    end
    else if TextIsEqual(@Name[0], 'negtimeout') then
      Options.Flags := Options.Flags or NineFlagNegativeTimeoutSet
    else if TextIsEqual(@Name[0], 'dfltuid') then
    begin
      if not ParseDecimal(@Value[0], Number) or (Number > $FFFFFFFF) then
        Exit(Refuse);
      Options.DefaultUid := LongWord(Number);
    end
    else if TextIsEqual(@Name[0], 'dfltgid') then
    begin
      if not ParseDecimal(@Value[0], Number) or (Number > $FFFFFFFF) then
        Exit(Refuse);
      Options.DefaultGid := LongWord(Number);
    end;
    { source, debug, afid, nodevmap, cachetag and the fd, tcp and rdma
      transports' options are taken and have nothing to do here;
      anything else is ignored, as v9fs_parse_param does. }
  end;
  { v9fs_session_init: ACLs only with access=client. }
  if (Options.Flags and NineFlagAccessMask) <> NineFlagAccessClient then
    Options.Flags := Options.Flags and not NineFlagPosixAcl;
end;

{ The options as mount lists them (v9fs_show_options and
  p9_show_client_options, the ones that differ from the defaults). }
procedure FormatNinePOptions(const Options: TNinePMountOptions; MessageSize: LongWord; Text: PChar;
  Capacity: Integer);
begin
  CopyText(Text, 'trans=', Capacity);
  AppendText(Text, Capacity, @Options.Transport[0]);
  AppendText(Text, Capacity, ',version=9p2000.L');
  if MessageSize <> NineDefaultMessageSize then
  begin
    AppendText(Text, Capacity, ',msize=');
    AppendDecimalText(Text, Capacity, MessageSize);
  end;
  if Options.Cache <> NineCacheNone then
  begin
    AppendText(Text, Capacity, ',cache=');
    AppendText(Text, Capacity, NineCacheModeText(Options.Cache));
  end;
  case Options.Flags and NineFlagAccessMask of
    NineFlagAccessUser: AppendText(Text, Capacity, ',access=user');
    NineFlagAccessMask: AppendText(Text, Capacity, ',access=any');
    NineFlagAccessClient: AppendText(Text, Capacity, ',access=client');
    NineFlagAccessSingle:
    begin
      AppendText(Text, Capacity, ',access=');
      AppendDecimalText(Text, Capacity, Options.AccessUid);
    end;
  end;
  if not TextIsEqual(@Options.UserName[0], DefaultUserName) then
  begin
    AppendText(Text, Capacity, ',uname=');
    AppendText(Text, Capacity, @Options.UserName[0]);
  end;
  if Options.AttachName[0] <> #0 then
  begin
    AppendText(Text, Capacity, ',aname=');
    AppendText(Text, Capacity, @Options.AttachName[0]);
  end;
  if (Options.Flags and NineFlagNoXattr) <> 0 then
    AppendText(Text, Capacity, ',noxattr');
  if (Options.Flags and NineFlagDirectIo) <> 0 then
    AppendText(Text, Capacity, ',directio');
  if (Options.Flags and NineFlagIgnoreQidVersion) <> 0 then
    AppendText(Text, Capacity, ',ignoreqv');
  if (Options.Flags and NineFlagPosixAcl) <> 0 then
    AppendText(Text, Capacity, ',posixacl');
end;

{ --- Nodes ----------------------------------------------------------------------- }

function KindOfMode(Mode: LongWord): TNodeKind;
begin
  case Mode and NineModeTypeMask of
    NineModeRegular: Result := NodeKindFile;
    NineModeDirectory: Result := NodeKindDirectory;
    NineModeSymbolicLink: Result := NodeKindSymbolicLink;
    NineModeFifo: Result := NodeKindFifo;
    NineModeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

{ v9fs_stat2inode_dotl. }
procedure DescribeNode(Node: PNineNode; const Attributes: TNinePAttributes);
var
  Information: TNodeInformation;
begin
  Information := Node^.Node.Information;
  Node^.Qid := Attributes.Qid;
  Node^.FullMode := Attributes.Mode;
  Information.Kind := KindOfMode(Attributes.Mode);
  Information.NodeNumber := Attributes.Qid.Path;
  Information.Mode := Attributes.Mode and $FFF;
  Information.OwnerId := Attributes.Uid;
  Information.GroupId := Attributes.Gid;
  Information.LinkCount := LongWord(Attributes.LinkCount);
  Information.SizeInBytes := Attributes.Size;
  Information.AllocatedBytes := Attributes.Blocks * BlockUnitBytes;
  Information.AccessTime := TUnixTime(Attributes.AccessSeconds);
  Information.AccessNanoseconds := LongWord(Attributes.AccessNanoseconds);
  Information.ModificationTime := TUnixTime(Attributes.ModificationSeconds);
  Information.ModificationNanoseconds := LongWord(Attributes.ModificationNanoseconds);
  Information.ChangeTime := TUnixTime(Attributes.ChangeSeconds);
  Information.ChangeNanoseconds := LongWord(Attributes.ChangeNanoseconds);
  if (Attributes.Valid and NineStatsBtime) <> 0 then
  begin
    Information.BirthTime := TUnixTime(Attributes.BirthSeconds);
    Information.BirthNanoseconds := LongWord(Attributes.BirthNanoseconds);
  end;
  Node^.Node.Information := Information;
end;

function NewNode(Volume: PVolume; Fid: LongWord): PNineNode;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TNineNode));
  if Result = nil then
    Exit;
  Result^.Node.Volume := Volume;
  Result^.Fid := Fid;
  Result^.ReadFid := NodeNoFid;
  Result^.WriteFid := NodeNoFid;
end;

procedure DropReadAhead(Node: PNineNode);
begin
  Node^.AheadBytes := 0;
end;

procedure CloseNodeFids(Data: PNineVolume; Node: PNineNode);
begin
  if Node^.WriteFid <> NodeNoFid then
  begin
    if Node^.WriteFid <> Node^.ReadFid then
      NineClunk(Data^.Client, Node^.WriteFid);
    Node^.WriteFid := NodeNoFid;
  end;
  if Node^.ReadFid <> NodeNoFid then
  begin
    NineClunk(Data^.Client, Node^.ReadFid);
    Node^.ReadFid := NodeNoFid;
  end;
end;

procedure FreeNode(Data: PNineVolume; Node: PNineNode);
begin
  if Node = nil then
    Exit;
  if (Data <> nil) and (Data^.Client <> nil) then
  begin
    CloseNodeFids(Data, Node);
    if Node^.Fid <> NodeNoFid then
      NineClunk(Data^.Client, Node^.Fid);
  end;
  if Node^.AheadData <> nil then
    FreeKernelMemory(Node^.AheadData);
  if Node^.DirectoryData <> nil then
    FreeKernelMemory(Node^.DirectoryData);
  FreeKernelMemory(Node);
end;

function RefreshNode(Data: PNineVolume; Node: PNineNode): LongInt;
var
  Attributes: TNinePAttributes;
begin
  Result := NineGetAttributes(Data^.Client, Node^.Fid, NineStatsAll, Attributes);
  if Result = 0 then
    DescribeNode(Node, Attributes);
end;

{ A node for a fid walked to it: Tgetattr of everything. The fid is the
  node's (clunked with it, also on failure). }
function NodeForFid(Volume: PVolume; Fid: LongWord; out Node: PNineNode): TFileSystemStatus;
var
  Data: PNineVolume;
  Error: LongInt;
begin
  Data := NineVolumeOf(Volume);
  Node := NewNode(Volume, Fid);
  if Node = nil then
  begin
    NineClunk(Data^.Client, Fid);
    Exit(StatusOutOfMemory);
  end;
  Error := RefreshNode(Data, Node);
  if Error <> 0 then
  begin
    FreeNode(Data, Node);
    Node := nil;
    Exit(StatusOfError(Error));
  end;
  Result := StatusSuccess;
end;

{ Opens the node's fids (v9fs_file_open's Tlopen on a clone): O_RDWR
  where the server allows it, else what was asked for. }
function OpenNode(Data: PNineVolume; Node: PNineNode; ForWriting: Boolean): LongInt;
var
  Fid: LongWord;
  Qid: TNinePQid;
  IoUnit: LongWord;
  Flags: LongWord;
begin
  if ForWriting and (Node^.WriteFid <> NodeNoFid) then
    Exit(0);
  if not ForWriting and (Node^.ReadFid <> NodeNoFid) then
    Exit(0);
  if Node^.Node.Information.Kind = NodeKindDirectory then
  begin
    Result := NineClone(Data^.Client, Node^.Fid, Fid);
    if Result <> 0 then
      Exit;
    Result := NineOpen(Data^.Client, Fid, NineOpenReadOnly or NineOpenDirectory or NineOpenLargeFile, Qid,
      IoUnit);
    if Result <> 0 then
    begin
      NineClunk(Data^.Client, Fid);
      Exit;
    end;
    Node^.ReadFid := Fid;
    Node^.IoUnit := IoUnit;
    Exit(0);
  end;
  { Both at once if nothing is open yet. }
  if (Node^.ReadFid = NodeNoFid) and (Node^.WriteFid = NodeNoFid) then
  begin
    Result := NineClone(Data^.Client, Node^.Fid, Fid);
    if Result <> 0 then
      Exit;
    Result := NineOpen(Data^.Client, Fid, NineOpenReadWrite or NineOpenLargeFile, Qid, IoUnit);
    if Result = 0 then
    begin
      Node^.ReadFid := Fid;
      Node^.WriteFid := Fid;
      Node^.IoUnit := IoUnit;
      Exit;
    end;
    NineClunk(Data^.Client, Fid);
  end;
  if ForWriting then
    Flags := NineOpenWriteOnly or NineOpenLargeFile
  else
    Flags := NineOpenReadOnly or NineOpenLargeFile;
  Result := NineClone(Data^.Client, Node^.Fid, Fid);
  if Result <> 0 then
    Exit;
  Result := NineOpen(Data^.Client, Fid, Flags, Qid, IoUnit);
  if Result <> 0 then
  begin
    NineClunk(Data^.Client, Fid);
    Exit;
  end;
  if ForWriting then
    Node^.WriteFid := Fid
  else
    Node^.ReadFid := Fid;
  if (Node^.IoUnit = 0) or ((IoUnit <> 0) and (IoUnit < Node^.IoUnit)) then
    Node^.IoUnit := IoUnit;
end;

{ --- The driver's routines ------------------------------------------------------- }

function NineProbe(Device: PBlockDevice): Boolean;
begin
  Result := False;
end;

function NineMount(Volume: PVolume): TFileSystemStatus;
var
  Request: PNineMountRequest;
  Data: PNineVolume;
  Error: LongInt;
  Qid: TNinePQid;
  Root: PNineNode;
  NumericUser: LongWord;
  Status: TNinePFileSystemStatus;
begin
  Request := PNineMountRequest(Volume^.DriverData);
  Volume^.DriverData := nil;
  Data := AllocateZeroedKernelMemory(SizeOf(TNineVolume));
  if Data = nil then
  begin
    Request^.Error := NineErrorNoMemory;
    Exit(StatusOutOfMemory);
  end;
  Data^.Channel := Request^.Channel;
  Data^.Options := Request^.Options;
  Data^.RootFid := NodeNoFid;
  Error := CreateNinePClient(Data^.Channel, Data^.Options.MessageSize, Data^.Client);
  if Error <> 0 then
  begin
    Request^.Error := Error;
    FreeKernelMemory(Data);
    Exit(StatusOfError(Error));
  end;
  Data^.MaximumData := Data^.Client^.MessageSize - NineIoHeaderBytes;
  { v9fs_session_init: uname and aname, n_uname INVALID_UID; access=UID
    attaches as that user. }
  NumericUser := NineInvalidId;
  if (Data^.Options.Flags and NineFlagAccessMask) = NineFlagAccessSingle then
    NumericUser := Data^.Options.AccessUid;
  Error := NineAttach(Data^.Client, @Data^.Options.UserName[0], @Data^.Options.AttachName[0], NumericUser,
    Data^.RootFid, Qid);
  if Error <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('9p');
    DebugWrite('cannot attach (errno ');
    DebugWriteDecimal(QWord(Error));
    DebugWriteLine(')');
    DebugEndMessage;
    Request^.Error := Error;
    DestroyNinePClient(Data^.Client);
    FreeKernelMemory(Data);
    Exit(StatusOfError(Error));
  end;
  Volume^.DriverData := Data;
  Root := NewNode(Volume, Data^.RootFid);
  if Root = nil then
    Error := NineErrorNoMemory
  else
    Error := RefreshNode(Data, Root);
  if Error <> 0 then
  begin
    if Root <> nil then
      FreeKernelMemory(Root);
    NineClunk(Data^.Client, Data^.RootFid);
    Request^.Error := Error;
    DestroyNinePClient(Data^.Client);
    FreeKernelMemory(Data);
    Volume^.DriverData := nil;
    Exit(StatusOfError(Error));
  end;
  Volume^.RootNode := @Root^.Node;
  CopyText(@Volume^.TypeName[0], NinePTypeName, FileSystemTypeNameLength);
  CopyText(@Volume^.VolumeLabel[0], @Data^.Channel^.Tag[0], VolumeLabelLength);
  CopyText(@Volume^.Source[0], @Data^.Channel^.Tag[0], SizeOf(Volume^.Source));
  if NineStatfs(Data^.Client, Data^.RootFid, Status) = 0 then
    Volume^.TotalBytes := Status.Blocks * Status.BlockSize;
  FormatNinePOptions(Data^.Options, Data^.Client^.MessageSize, @Volume^.DriverOptions[0],
    SizeOf(Volume^.DriverOptions));
  DebugBeginMessage;
  DebugWriteTag('9p');
  DebugWrite(@Data^.Channel^.Tag[0]);
  DebugWrite(': 9P2000.L over ');
  DebugWrite(@Data^.Channel^.Transport[0]);
  DebugWrite(', msize ');
  DebugWriteDecimal(Data^.Client^.MessageSize);
  DebugWrite(', cache ');
  DebugWrite(NineCacheModeText(Data^.Options.Cache));
  DebugWrite(', root qid ');
  DebugWriteHex(Qid.Kind, 2);
  DebugWrite('.');
  DebugWriteHex(Qid.Path, 1);
  DebugWrite('.');
  DebugWriteHex(Qid.Version, 1);
  DebugWriteLine('');
  DebugEndMessage;
  Result := StatusSuccess;
end;

procedure NineUnmount(Volume: PVolume);
var
  Data: PNineVolume;
begin
  Data := NineVolumeOf(Volume);
  if Data <> nil then
  begin
    if Volume^.RootNode <> nil then
    begin
      { The root's fid is the attach's. }
      FreeNode(Data, NineNodeOf(Volume^.RootNode));
      Volume^.RootNode := nil;
    end;
    DestroyNinePClient(Data^.Client);
    ReleaseTransportChannel(Data^.Channel);
    FreeKernelMemory(Data);
  end;
  Volume^.DriverData := nil;
end;

function NineLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Data: PNineVolume;
  Fid: LongWord;
  Qid: TNinePQid;
  Error: LongInt;
  Node: PNineNode;
begin
  Found := nil;
  Data := NineVolumeOf(Directory^.Volume);
  Error := NineWalkName(Data^.Client, NineNodeOf(Directory)^.Fid, Name, Fid, Qid);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  Result := NodeForFid(Directory^.Volume, Fid, Node);
  if Result = StatusSuccess then
    Found := @Node^.Node;
end;

{ Without CACHE_META the attributes a lookup brought are the node's
  (cache=none revalidates); a changed file loses its read-ahead. }
procedure NineUpdateCachedNode(Cached, Fresh: PNode);
var
  Data: PNineVolume;
  Old: PNineNode;
  New: PNineNode;
  Pending: Boolean;
begin
  Data := NineVolumeOf(Cached^.Volume);
  if (Data^.Options.Cache and NineCacheMeta) <> 0 then
    Exit;
  Old := NineNodeOf(Cached);
  New := NineNodeOf(Fresh);
  if (Old^.Qid.Version <> New^.Qid.Version) or
     (Old^.Node.Information.SizeInBytes <> New^.Node.Information.SizeInBytes) or
     (Old^.Node.Information.ModificationTime <> New^.Node.Information.ModificationTime) or
     (Old^.Node.Information.ModificationNanoseconds <> New^.Node.Information.ModificationNanoseconds) then
    DropReadAhead(Old);
  Pending := Old^.Node.RemovalPending;
  Old^.Qid := New^.Qid;
  Old^.FullMode := New^.FullMode;
  Old^.Node.Information := New^.Node.Information;
  Old^.Node.RemovalPending := Pending;
end;

function EntryKindOf(DirectoryType: Byte): TNodeKind;
begin
  case DirectoryType of
    NineDirectoryTypeRegular: Result := NodeKindFile;
    NineDirectoryTypeDirectory: Result := NodeKindDirectory;
    NineDirectoryTypeSymbolicLink: Result := NodeKindSymbolicLink;
    NineDirectoryTypeFifo: Result := NodeKindFifo;
    NineDirectoryTypeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

{ v9fs_dir_readdir_dotl: Cursor.Position is the offset the current
  Treaddir was asked for, Cursor.Extra how far into its reply the
  listing is. The directory keeps its last reply, so a listing walks
  through one Treaddir for each buffer of entries; once a reply is
  used up the next is asked for at its last entry's d_off. }
function NineReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Data: PNineVolume;
  Node: PNineNode;
  Error: LongInt;
  Position: LongWord;
  Item: TNinePDirectoryEntry;
  Capacity: LongWord;
begin
  Data := NineVolumeOf(Directory^.Volume);
  Node := NineNodeOf(Directory);
  Error := OpenNode(Data, Node, False);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  { v9fs_alloc_rdir_buf: msize - P9_IOHDRSZ. }
  Capacity := Data^.MaximumData;
  if Node^.DirectoryData = nil then
  begin
    Node^.DirectoryData := AllocateKernelMemory(Capacity);
    if Node^.DirectoryData = nil then
      Exit(StatusOutOfMemory);
    Node^.DirectoryValid := False;
  end;
  repeat
    if not Node^.DirectoryValid or (Node^.DirectoryOffset <> Cursor.Position) then
    begin
      Node^.DirectoryValid := False;
      Error := FileSystem.NinePClient.NineReadDirectory(Data^.Client, Node^.ReadFid, Node^.IoUnit, Cursor.Position,
        Node^.DirectoryData, Capacity, Node^.DirectoryBytes);
      if Error <> 0 then
        Exit(StatusOfError(Error));
      Node^.DirectoryOffset := Cursor.Position;
      Node^.DirectoryValid := True;
    end;
    { Nothing more came (or the directory shrank under a cached
      reply): the end. }
    if Cursor.Extra >= Node^.DirectoryBytes then
      Exit(StatusEndOfDirectory);
    Position := LongWord(Cursor.Extra);
    if not TakeNineDirectoryEntry(Node^.DirectoryData, Node^.DirectoryBytes, Position, Item) then
      Exit(StatusIoError);
    if Position >= Node^.DirectoryBytes then
    begin
      { The reply is used up: the next call asks at this entry's d_off. }
      Cursor.Position := Item.NextOffset;
      Cursor.Extra := 0;
    end
    else
      Cursor.Extra := Position;
    if ((Item.NameLength = 1) and (Item.Name[0] = '.')) or
       ((Item.NameLength = 2) and (Item.Name[0] = '.') and (Item.Name[1] = '.')) then
      Continue;
    if Item.NameLength >= MaximumNameBytes then
      Continue;
    CopyMemory(@Entry.Name[0], Item.Name, Item.NameLength);
    Entry.Name[Item.NameLength] := #0;
    Entry.Kind := EntryKindOf(Item.Kind);
    Entry.NodeNumber := Item.Qid.Path;
    Exit(StatusSuccess);
  until False;
end;

function MayReadAhead(Data: PNineVolume; Node: PNineNode): Boolean;
begin
  Result := ((Data^.Options.Cache and NineCacheFile) <> 0) and
    ((Data^.Options.Flags and NineFlagDirectIo) = 0) and
    ((Node^.Qid.Version <> 0) or ((Data^.Options.Flags and NineFlagIgnoreQidVersion) <> 0));
end;

function ReadThrough(Data: PNineVolume; Node: PNineNode; Offset: QWord; Buffer: PByte; ByteCount: QWord;
  out BytesRead: QWord): LongInt;
var
  Chunk: LongWord;
  Done: LongWord;
begin
  BytesRead := 0;
  Result := 0;
  while BytesRead < ByteCount do
  begin
    if ByteCount - BytesRead > Data^.MaximumData then
      Chunk := Data^.MaximumData
    else
      Chunk := LongWord(ByteCount - BytesRead);
    Result := NineReadOnce(Data^.Client, Node^.ReadFid, Node^.IoUnit, Offset + BytesRead, Buffer + BytesRead,
      Chunk, Done);
    if (Result <> 0) or (Done = 0) then
      Break;
    Inc(BytesRead, Done);
  end;
end;

function NineReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Data: PNineVolume;
  NineNode: PNineNode;
  Error: LongInt;
  Done: LongWord;
  Taken: QWord;
  Rest: QWord;
begin
  BytesRead := 0;
  Data := NineVolumeOf(Node^.Volume);
  NineNode := NineNodeOf(Node);
  Error := OpenNode(Data, NineNode, False);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  if (ByteCount >= Data^.MaximumData) or not MayReadAhead(Data, NineNode) then
  begin
    Error := ReadThrough(Data, NineNode, Offset, PByte(Buffer), ByteCount, BytesRead);
    Exit(StatusOfError(Error));
  end;
  { CACHE_FILE: small reads come out of a maxdata buffer. }
  if NineNode^.AheadData = nil then
  begin
    NineNode^.AheadData := AllocateKernelMemory(Data^.MaximumData);
    if NineNode^.AheadData = nil then
    begin
      Error := ReadThrough(Data, NineNode, Offset, PByte(Buffer), ByteCount, BytesRead);
      Exit(StatusOfError(Error));
    end;
    NineNode^.AheadBytes := 0;
  end;
  while BytesRead < ByteCount do
  begin
    if (NineNode^.AheadBytes > 0) and (Offset >= NineNode^.AheadOffset) and
       (Offset < NineNode^.AheadOffset + NineNode^.AheadBytes) then
    begin
      Rest := NineNode^.AheadOffset + NineNode^.AheadBytes - Offset;
      Taken := ByteCount - BytesRead;
      if Taken > Rest then
        Taken := Rest;
      CopyMemory(PByte(Buffer) + BytesRead, NineNode^.AheadData + (Offset - NineNode^.AheadOffset), Taken);
      Inc(BytesRead, Taken);
      Inc(Offset, Taken);
      Continue;
    end;
    Error := NineReadOnce(Data^.Client, NineNode^.ReadFid, NineNode^.IoUnit, Offset, NineNode^.AheadData,
      Data^.MaximumData, Done);
    if Error <> 0 then
    begin
      NineNode^.AheadBytes := 0;
      if BytesRead > 0 then
        Exit(StatusSuccess);
      Exit(StatusOfError(Error));
    end;
    NineNode^.AheadOffset := Offset;
    NineNode^.AheadBytes := Done;
    if Done = 0 then
      Break;
  end;
  Result := StatusSuccess;
end;

function NineReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Data: PNineVolume;
  Error: LongInt;
begin
  Data := NineVolumeOf(Node^.Volume);
  if Capacity > SymbolicLinkCapacity then
    Capacity := SymbolicLinkCapacity;
  Error := NineReadLink(Data^.Client, NineNodeOf(Node)^.Fid, Target, LongWord(Capacity));
  Result := StatusOfError(Error);
end;

procedure NineReleaseNode(Node: PNode);
begin
  FreeNode(NineVolumeOf(Node^.Volume), NineNodeOf(Node));
end;

{ v9fs_get_fsgid_for_create: a set-group-id directory's group. }
function GroupForCreate(Directory: PNineNode): LongWord;
begin
  if (Directory^.FullMode and NineModeSetGroupId) <> 0 then
    Result := Directory^.Node.Information.GroupId
  else
    Result := 0;
end;

function NineCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Data: PNineVolume;
  Parent: PNineNode;
  OpenFid: LongWord;
  Fid: LongWord;
  Qid: TNinePQid;
  IoUnit: LongWord;
  Error: LongInt;
  Node: PNineNode;
  Gid: LongWord;
begin
  Created := nil;
  Data := NineVolumeOf(Directory^.Volume);
  Parent := NineNodeOf(Directory);
  Gid := GroupForCreate(Parent);
  OpenFid := NodeNoFid;
  IoUnit := 0;
  case Kind of
    NodeKindFile:
    begin
      { v9fs_vfs_atomic_open_dotl: Tlcreate on a clone of the parent's
        fid, which becomes the new file's open fid. }
      Error := NineClone(Data^.Client, Parent^.Fid, OpenFid);
      if Error = 0 then
      begin
        Error := NineCreate(Data^.Client, OpenFid, Name, NineOpenReadWrite or NineOpenCreate or
          NineOpenLargeFile, NineModeRegular or $1A4, Gid, Qid, IoUnit);
        if Error <> 0 then
        begin
          NineClunk(Data^.Client, OpenFid);
          OpenFid := NodeNoFid;
        end;
      end;
    end;
    NodeKindDirectory:
      { v9fs_vfs_mkdir_dotl: omode | S_IFDIR. }
      Error := NineMakeDirectory(Data^.Client, Parent^.Fid, Name, NineModeDirectory or $1ED, Gid, Qid);
    NodeKindSymbolicLink:
      Error := NineSymbolicLink(Data^.Client, Parent^.Fid, Name, LinkTarget, Gid, Qid);
    NodeKindFifo:
      { v9fs_vfs_mknod_dotl. }
      Error := NineMakeNode(Data^.Client, Parent^.Fid, Name, NineModeFifo or $1A4, 0, 0, Gid, Qid);
    NodeKindSocket:
      Error := NineMakeNode(Data^.Client, Parent^.Fid, Name, NineModeSocket or $1ED, 0, 0, Gid, Qid);
  else
    Exit(StatusUnsupported);
  end;
  if Error <> 0 then
    Exit(StatusOfError(Error));
  DropReadAhead(Parent);
  Parent^.DirectoryValid := False;
  { The new node's own fid, walked as v9fs_vfs_atomic_open_dotl does. }
  Error := NineWalkName(Data^.Client, Parent^.Fid, Name, Fid, Qid);
  if Error <> 0 then
  begin
    NineClunk(Data^.Client, OpenFid);
    Exit(StatusOfError(Error));
  end;
  Result := NodeForFid(Directory^.Volume, Fid, Node);
  if Result <> StatusSuccess then
  begin
    NineClunk(Data^.Client, OpenFid);
    Exit;
  end;
  if OpenFid <> NodeNoFid then
  begin
    Node^.ReadFid := OpenFid;
    Node^.WriteFid := OpenFid;
    Node^.IoUnit := IoUnit;
  end;
  if (Data^.Options.Cache and NineCacheMeta) = 0 then
    RefreshNode(Data, Parent);
  Created := @Node^.Node;
end;

function NineWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Data: PNineVolume;
  NineNode: PNineNode;
  Error: LongInt;
  Chunk: LongWord;
  Done: LongWord;
begin
  BytesWritten := 0;
  Data := NineVolumeOf(Node^.Volume);
  NineNode := NineNodeOf(Node);
  Error := OpenNode(Data, NineNode, True);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  DropReadAhead(NineNode);
  while BytesWritten < ByteCount do
  begin
    if ByteCount - BytesWritten > Data^.MaximumData then
      Chunk := Data^.MaximumData
    else
      Chunk := LongWord(ByteCount - BytesWritten);
    Error := NineWriteOnce(Data^.Client, NineNode^.WriteFid, NineNode^.IoUnit, Offset + BytesWritten,
      PByte(Buffer) + BytesWritten, Chunk, Done);
    if (Error <> 0) or (Done = 0) then
      Break;
    Inc(BytesWritten, Done);
  end;
  if Offset + BytesWritten > Node^.Information.SizeInBytes then
    Node^.Information.SizeInBytes := Offset + BytesWritten;
  if (BytesWritten > 0) and ((Data^.Options.Cache and NineCacheMeta) = 0) then
    RefreshNode(Data, NineNode);
  if (BytesWritten = 0) and (ByteCount > 0) then
  begin
    if Error = 0 then
      Exit(StatusIoError);
    Exit(StatusOfError(Error));
  end;
  Result := StatusSuccess;
end;

function NineSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
var
  Data: PNineVolume;
  Attributes: TNinePSetAttributes;
  Error: LongInt;
begin
  Data := NineVolumeOf(Node^.Volume);
  FillMemory(@Attributes, SizeOf(Attributes), 0);
  Attributes.Valid := NineAttributeSize or NineAttributeMtime or NineAttributeCtime;
  Attributes.Uid := NineInvalidId;
  Attributes.Gid := NineInvalidId;
  Attributes.Size := NewSize;
  Error := FileSystem.NinePClient.NineSetAttributes(Data^.Client, NineNodeOf(Node)^.Fid, Attributes);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  DropReadAhead(NineNodeOf(Node));
  Node^.Information.SizeInBytes := NewSize;
  if (Data^.Options.Cache and NineCacheMeta) = 0 then
    RefreshNode(Data, NineNodeOf(Node));
  Result := StatusSuccess;
end;

function NineRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Data: PNineVolume;
  Flags: LongWord;
  Error: LongInt;
begin
  Data := NineVolumeOf(Directory^.Volume);
  { v9fs_remove: AT_REMOVEDIR for a directory. }
  Flags := 0;
  if Node^.Information.Kind = NodeKindDirectory then
    Flags := NineAtRemoveDirectory;
  Error := NineUnlinkAt(Data^.Client, NineNodeOf(Directory)^.Fid, Name, Flags);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  NineNodeOf(Directory)^.DirectoryValid := False;
  if (Data^.Options.Cache and NineCacheMeta) = 0 then
    RefreshNode(Data, NineNodeOf(Directory));
  Result := StatusSuccess;
end;

function NineRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Data: PNineVolume;
  NineNode: PNineNode;
begin
  Data := NineVolumeOf(Directory^.Volume);
  NineNode := NineNodeOf(Node);
  { The name goes; the file stays reachable through an open fid, so one
    is opened first (a walked fid of a removed file cannot be opened). }
  if (NineNode^.ReadFid = NodeNoFid) and (NineNode^.WriteFid = NodeNoFid) then
    OpenNode(Data, NineNode, False);
  Result := NineRemoveNode(Directory, Name, Node);
  if Result <> StatusSuccess then
    Exit;
  if Node^.Information.LinkCount <= 1 then
  begin
    Node^.RemovalPending := True;
    Node^.Information.LinkCount := 0;
  end
  else
    Dec(Node^.Information.LinkCount);
end;

function NineFinishRemoval(Node: PNode): TFileSystemStatus;
begin
  { The server frees the file when its last fid is clunked. }
  Result := StatusSuccess;
end;

function NineRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
var
  Data: PNineVolume;
  Error: LongInt;
begin
  Data := NineVolumeOf(SourceDirectory^.Volume);
  { v9fs_vfs_rename: Trenameat, Trename where the server lacks it. }
  Error := NineRenameAt(Data^.Client, NineNodeOf(SourceDirectory)^.Fid, SourceName,
    NineNodeOf(TargetDirectory)^.Fid, TargetName);
  if Error = NineErrorNotSupported then
    Error := NineRename(Data^.Client, NineNodeOf(Node)^.Fid, NineNodeOf(TargetDirectory)^.Fid, TargetName);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  NineNodeOf(SourceDirectory)^.DirectoryValid := False;
  NineNodeOf(TargetDirectory)^.DirectoryValid := False;
  if (Data^.Options.Cache and NineCacheMeta) = 0 then
  begin
    RefreshNode(Data, NineNodeOf(Node));
    RefreshNode(Data, NineNodeOf(SourceDirectory));
    if TargetDirectory <> SourceDirectory then
      RefreshNode(Data, NineNodeOf(TargetDirectory));
  end;
  Result := StatusSuccess;
end;

function NineSync(Volume: PVolume): TFileSystemStatus;
begin
  { Nothing is held back: every write went to the server. }
  Result := StatusSuccess;
end;

function NineSyncNode(Node: PNode; DataOnly: Boolean; out DeviceFlushed: Boolean): TFileSystemStatus;
var
  Data: PNineVolume;
  NineNode: PNineNode;
  Fid: LongWord;
begin
  DeviceFlushed := True;
  Data := NineVolumeOf(Node^.Volume);
  NineNode := NineNodeOf(Node);
  { v9fs_file_fsync_dotl: Tfsync on the open fid. }
  Fid := NineNode^.WriteFid;
  if Fid = NodeNoFid then
    Fid := NineNode^.ReadFid;
  if Fid = NodeNoFid then
    Exit(StatusSuccess);
  Result := StatusOfError(NineFsync(Data^.Client, Fid, DataOnly));
end;

function NineSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  Data: PNineVolume;
  Attributes: TNinePSetAttributes;
  Error: LongInt;
begin
  Data := NineVolumeOf(Node^.Volume);
  FillMemory(@Attributes, SizeOf(Attributes), 0);
  Attributes.Uid := NineInvalidId;
  Attributes.Gid := NineInvalidId;
  { notify_change: ATTR_CTIME goes with every change. }
  Attributes.Valid := NineAttributeCtime;
  if (Changes.Fields and AttributeChangeMode) <> 0 then
  begin
    Attributes.Valid := Attributes.Valid or NineAttributeMode;
    Attributes.Mode := (NineNodeOf(Node)^.FullMode and NineModeTypeMask) or (Changes.Mode and $FFF);
  end;
  if (Changes.Fields and AttributeChangeOwner) <> 0 then
  begin
    Attributes.Valid := Attributes.Valid or NineAttributeUid;
    Attributes.Uid := Changes.OwnerId;
  end;
  if (Changes.Fields and AttributeChangeGroup) <> 0 then
  begin
    Attributes.Valid := Attributes.Valid or NineAttributeGid;
    Attributes.Gid := Changes.GroupId;
  end;
  if (Changes.Fields and AttributeChangeAccessTime) <> 0 then
  begin
    Attributes.Valid := Attributes.Valid or NineAttributeAtime;
    if not Changes.TimesAreNow then
    begin
      Attributes.Valid := Attributes.Valid or NineAttributeAtimeSet;
      Attributes.AccessSeconds := QWord(Changes.AccessTime);
      if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
        Attributes.AccessNanoseconds := Changes.AccessNanoseconds;
    end;
  end;
  if (Changes.Fields and AttributeChangeModificationTime) <> 0 then
  begin
    Attributes.Valid := Attributes.Valid or NineAttributeMtime;
    if not Changes.TimesAreNow then
    begin
      Attributes.Valid := Attributes.Valid or NineAttributeMtimeSet;
      Attributes.ModificationSeconds := QWord(Changes.ModificationTime);
      if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
        Attributes.ModificationNanoseconds := Changes.ModificationNanoseconds;
    end;
  end;
  Error := FileSystem.NinePClient.NineSetAttributes(Data^.Client, NineNodeOf(Node)^.Fid, Attributes);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  { The server's view of what changed (ownership may be mapped). }
  Error := RefreshNode(Data, NineNodeOf(Node));
  Result := StatusOfError(Error);
end;

function NineCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Data: PNineVolume;
  Error: LongInt;
begin
  Data := NineVolumeOf(Directory^.Volume);
  { v9fs_vfs_link_dotl: Tlink, then the node's attributes again. }
  Error := NineLink(Data^.Client, NineNodeOf(Directory)^.Fid, NineNodeOf(Node)^.Fid, Name);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  NineNodeOf(Directory)^.DirectoryValid := False;
  RefreshNode(Data, NineNodeOf(Node));
  Result := StatusSuccess;
end;

function NineGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
var
  Data: PNineVolume;
  Status: TNinePFileSystemStatus;
  Error: LongInt;
begin
  FreeBytes := 0;
  Data := NineVolumeOf(Volume);
  Error := NineStatfs(Data^.Client, Data^.RootFid, Status);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  FreeBytes := Status.AvailableBlocks * Status.BlockSize;
  Volume^.TotalBytes := Status.Blocks * Status.BlockSize;
  Result := StatusSuccess;
end;

{ --- Extended attributes (xattr.c) ------------------------------------------------ }

function XattrsAllowed(Data: PNineVolume): Boolean;
begin
  Result := (Data^.Options.Flags and NineFlagNoXattr) = 0;
end;

{ v9fs_fid_xattr_get: Capacity 0 asks for the size. }
function ReadXattr(Data: PNineVolume; Node: PNineNode; Name: PChar; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
var
  Fid: LongWord;
  AttributeSize: QWord;
  Error: LongInt;
  Done: LongWord;
  Total: LongWord;
begin
  Size := 0;
  Error := NineXattrWalk(Data^.Client, Node^.Fid, Name, Fid, AttributeSize);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  Result := StatusSuccess;
  if AttributeSize > $7FFFFFFF then
    Result := StatusNoSpace
  else if AttributeSize > Capacity then
  begin
    { -ERANGE for a buffer too small; 0 asks for the size. }
    if Capacity <> 0 then
      Result := StatusNoSpace;
    Size := LongWord(AttributeSize);
  end
  else
  begin
    Total := 0;
    while Total < AttributeSize do
    begin
      Error := NineReadOnce(Data^.Client, Fid, 0, Total, PByte(Buffer) + Total,
        LongWord(AttributeSize) - Total, Done);
      if (Error <> 0) or (Done = 0) then
        Break;
      Inc(Total, Done);
    end;
    if Error <> 0 then
      Result := StatusOfError(Error);
    Size := Total;
  end;
  NineClunk(Data^.Client, Fid);
end;

function NineGetExtendedAttribute(Node: PNode; Name: PChar; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
var
  Data: PNineVolume;
begin
  Size := 0;
  Data := NineVolumeOf(Node^.Volume);
  if not XattrsAllowed(Data) then
    Exit(StatusUnsupported);
  if (Name = nil) or (Name^ = #0) then
    Exit(StatusInvalidName);
  Result := ReadXattr(Data, NineNodeOf(Node), Name, Buffer, Capacity, Size);
end;

function NineListExtendedAttributes(Node: PNode; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
var
  Data: PNineVolume;
begin
  Size := 0;
  Data := NineVolumeOf(Node^.Volume);
  if not XattrsAllowed(Data) then
    Exit(StatusUnsupported);
  { v9fs_listxattr: the attribute with no name. }
  Result := ReadXattr(Data, NineNodeOf(Node), '', Buffer, Capacity, Size);
end;

{ v9fs_fid_xattr_set: Value nil and Size 0 removes (with XATTR_REPLACE). }
function NineSetExtendedAttribute(Node: PNode; Name: PChar; Value: Pointer; Size: LongWord;
  Flags: LongWord): TFileSystemStatus;
var
  Data: PNineVolume;
  Fid: LongWord;
  Error: LongInt;
  Clunked: LongInt;
  Written: LongWord;
  Done: LongWord;
begin
  Data := NineVolumeOf(Node^.Volume);
  if not XattrsAllowed(Data) then
    Exit(StatusUnsupported);
  if (Name = nil) or (Name^ = #0) then
    Exit(StatusInvalidName);
  Error := NineClone(Data^.Client, NineNodeOf(Node)^.Fid, Fid);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  Error := NineXattrCreate(Data^.Client, Fid, Name, Size, Flags);
  if Error = 0 then
  begin
    Written := 0;
    while Written < Size do
    begin
      Error := NineWriteOnce(Data^.Client, Fid, 0, Written, PByte(Value) + Written, Size - Written, Done);
      if (Error <> 0) or (Done = 0) then
        Break;
      Inc(Written, Done);
    end;
    if (Error = 0) and (Written < Size) then
      Error := NineErrorIo;
  end;
  { The clunk commits the attribute. }
  Clunked := NineClunk(Data^.Client, Fid);
  if Error = 0 then
    Error := Clunked;
  Result := StatusOfError(Error);
end;

{ --- Mounting -------------------------------------------------------------------- }

function NinePRequestCount(Volume: PVolume): QWord;
begin
  Result := 0;
  if (Volume <> nil) and (Volume^.Driver = @Driver) and (NineVolumeOf(Volume) <> nil) then
    Result := NineVolumeOf(Volume)^.Client^.RequestCount;
end;

function NinePFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := NinePTypeName;
  Driver.Probe := @NineProbe;
  Driver.Mount := @NineMount;
  Driver.Unmount := @NineUnmount;
  Driver.Lookup := @NineLookup;
  Driver.ReadDirectory := @NineReadDirectory;
  Driver.ReadFile := @NineReadFile;
  Driver.ReadSymbolicLink := @NineReadSymbolicLink;
  Driver.ReleaseNode := @NineReleaseNode;
  Driver.CreateNode := @NineCreateNode;
  Driver.WriteFile := @NineWriteFile;
  Driver.SetFileSize := @NineSetFileSize;
  Driver.RemoveNode := @NineRemoveNode;
  Driver.RenameNode := @NineRenameNode;
  Driver.Sync := @NineSync;
  Driver.SyncNode := @NineSyncNode;
  Driver.SetAttributes := @NineSetAttributes;
  Driver.CreateHardLink := @NineCreateHardLink;
  Driver.GetFreeSpace := @NineGetFreeSpace;
  Driver.RemoveOpenNode := @NineRemoveOpenNode;
  Driver.FinishRemoval := @NineFinishRemoval;
  Driver.UpdateCachedNode := @NineUpdateCachedNode;
  Driver.GetExtendedAttribute := @NineGetExtendedAttribute;
  Driver.SetExtendedAttribute := @NineSetExtendedAttribute;
  Driver.ListExtendedAttributes := @NineListExtendedAttributes;
  Driver.IsVirtual := True;
  Result := @Driver;
end;

function MountNinePVolume(Tag, DriverOptions: PChar; const Options: TMountOptions;
  out Error: LongInt): PVolume;
var
  Request: PNineMountRequest;
  Refused: array[0..31] of Char;
  ChannelError: LongInt;
  Status: TFileSystemStatus;
begin
  Result := nil;
  if (Tag = nil) or (Tag^ = #0) then
  begin
    Error := NineErrorInvalid;
    Exit;
  end;
  Request := AllocateZeroedKernelMemory(SizeOf(TNineMountRequest));
  if Request = nil then
  begin
    Error := NineErrorNoMemory;
    Exit;
  end;
  if not ParseNinePOptions(DriverOptions, Request^.Options, @Refused[0], SizeOf(Refused)) then
  begin
    FreeKernelMemory(Request);
    Error := NineErrorInvalid;
    Exit;
  end;
  Request^.Channel := ClaimTransportChannel(ChannelKindNineP, Tag, @Request^.Options.Transport[0], ChannelError);
  if Request^.Channel = nil then
  begin
    { p9_virtio_create. }
    DebugBeginMessage;
    DebugWriteTag('9p');
    DebugWrite('no channels available for device ');
    DebugWriteLine(Tag);
    DebugEndMessage;
    FreeKernelMemory(Request);
    Error := ChannelError;
    Exit;
  end;
  Request^.Error := 0;
  Result := MountVirtualVolume(NinePFileSystemDriver, '9p', Options, Request, Status);
  if Result = nil then
  begin
    ReleaseTransportChannel(Request^.Channel);
    Error := Request^.Error;
    if Error = 0 then
      Error := NineErrorIo;
  end
  else
    Error := 0;
  FreeKernelMemory(Request);
end;

end.
