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
  The FUSE client (Linux 7.3.7's fs/fuse/dev.c, inode.c, dir.c,
  file.c, readdir.c and xattr.c, the parts a mount of virtio-fs uses):
  a session on a transport channel (FileSystem.TransportChannels, kind
  FUSE), the requests and the checks of their replies. Plain Pascal
  besides the channel, so FuseClientTest drives it against a scripted
  server on the host.

  - A request is one fuse_in_header and its arguments; unique counts
    up by FUSE_REQ_ID_STEP (2) from 2, as fuse_get_unique. The reply is
    checked as virtio_fs_verify_response checks it ("response too
    short", "oh.len mismatch", "oh.unique mismatch", "invalid error
    value", "error response too long", "invalid response length"):
    any of those makes the request -EIO. fuse_adjust_compat's sizes
    for servers older than 7.4, 7.9 and 7.12 are used.
  - FUSE_INIT (fuse_new_init, process_init_reply): 7.46, max_readahead
    of 32 pages (VM_READAHEAD_PAGES), and the flags this client does
    what they ask for (FuseRequestedFlags below; Linux sends more: the
    ones for its page cache, locks, splice, DAX, passthrough, io_uring
    and idmapped mounts). A reply with another major version, or an
    error, fails the session (conn_error). max_write is at least 4096
    (4096 below 7.5), max_pages min(limit, max(max_pages, 1)) with
    FUSE_MAX_PAGES (else 32), name_max FUSE_NAME_MAX past one page,
    time_gran if 1 to 10^9.
  - ENOSYS as Linux takes it: OPEN and OPENDIR (no_open, no_opendir:
    file handle 0), FLUSH, FSYNC, FSYNCDIR and SYNCFS (nothing to do),
    CREATE (no_create: MKNOD and OPEN instead), RENAME2 (EINVAL), LINK
    (EPERM), the xattr calls (EOPNOTSUPP).
  - Requests carry uid, gid and pid 0: the volume is checked by the
    VFS (virtio-fs mounts with default_permissions) and owners are set
    with SETATTR after creation; INIT and DESTROY are nocreds anyway.

  Every routine returns 0 or a positive errno.
}
unit FileSystem.FuseClient;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  FileSystem.FuseProtocol,
  FileSystem.TransportChannels;

const
  FuseErrorPermission = 1;
  FuseErrorNotFound = 2;
  FuseErrorIo = 5;
  FuseErrorNoMemory = 12;
  FuseErrorAccess = 13;
  FuseErrorBusy = 16;
  FuseErrorExists = 17;
  FuseErrorCrossDevice = 18;
  FuseErrorNotDirectory = 20;
  FuseErrorIsDirectory = 21;
  FuseErrorInvalid = 22;
  FuseErrorFileTooBig = 27;
  FuseErrorNoSpace = 28;
  FuseErrorReadOnly = 30;
  FuseErrorTooManyLinks = 31;
  FuseErrorRange = 34;
  FuseErrorNameTooLong = 36;
  FuseErrorNotImplemented = 38;
  FuseErrorNotEmpty = 39;
  FuseErrorLoop = 40;
  FuseErrorNoData = 61;
  FuseErrorProtocol = 71;
  FuseErrorOverflow = 75;
  FuseErrorNotSupported = 95;
  FuseErrorConnectionRefused = 111;
  FuseErrorQuota = 122;

  { The channel's queues: virtio-fs's hiprio (FORGET) and the first
    request queue. }
  FuseQueueHighPriority = 0;
  FuseQueueRequest = 1;

  { What this client asks of the server in FUSE_INIT. }
  FuseRequestedFlags = FuseAsyncRead or FuseAtomicOpenTruncate or FuseBigWrites or FuseDontMask or
    FuseNoOpenSupport or FuseParallelDirectoryOperations or FuseHandleKillPrivileges or FuseAbortError or
    FuseMaximumPages or FuseCacheSymlinks or FuseNoOpendirSupport or FuseHandleKillPrivilegesV2 or
    FuseSetxattrExtended or FuseInitExtended or FuseHasExpireOnly or FuseNoExportSupport;

type
  PFuseSession = ^TFuseSession;
  TFuseSession = record
    Channel: PTransportChannel;
    Lock: TMutex;
    NextUnique: QWord;
    Initialized: Boolean;
    ConnectionError: Boolean;
    { From FUSE_INIT's reply. }
    Major: LongWord;
    Minor: LongWord;
    Flags: QWord;
    MaximumWrite: LongWord;
    MaximumRead: LongWord;
    MaximumPages: LongWord;
    MaximumPagesLimit: LongWord;
    MaximumReadahead: LongWord;
    NameMaximum: LongWord;
    TimeGranularity: LongWord;
    { fc->no_* after an ENOSYS. }
    NoOpen: Boolean;
    NoOpendir: Boolean;
    NoFlush: Boolean;
    NoFsync: Boolean;
    NoFsyncdir: Boolean;
    NoCreate: Boolean;
    NoRename2: Boolean;
    NoLink: Boolean;
    NoSetxattr: Boolean;
    NoGetxattr: Boolean;
    NoListxattr: Boolean;
    NoRemovexattr: Boolean;
    SyncFileSystem: Boolean;
    RequestCount: QWord;
    ForgetCount: QWord;
    { The last refused reply's reason (for the test). }
    LastProblem: PChar;
  end;

  TFuseArgument = record
    Data: Pointer;
    Size: LongWord;
  end;

{ Opens the channel with its largest buffers and sends FUSE_INIT. }
function CreateFuseSession(Channel: PTransportChannel; out Session: PFuseSession): LongInt;
{ FUSE_DESTROY (if initialized), then frees the session (the channel
  is closed when it is released). }
procedure DestroyFuseSession(Session: PFuseSession);
{ The most data one READ or WRITE carries. }
function FuseReadSize(Session: PFuseSession): LongWord;
function FuseWriteSize(Session: PFuseSession): LongWord;

{ One request and its reply (the general call; the routines below use
  it). Output and OutputSize: the reply's arguments; Variable: the last
  may be shorter (out_argvar), OutputBytes is how long it came. }
function FuseCall(Session: PFuseSession; Opcode: LongWord; NodeId: QWord; const Arguments: array of TFuseArgument;
  Output: Pointer; OutputSize: LongWord; Variable: Boolean; out OutputBytes: LongWord): LongInt;

function FuseLookup(Session: PFuseSession; Parent: QWord; Name: PChar; out Entry: TFuseEntryOut): LongInt;
{ FORGET on the high-priority queue (no reply). }
procedure FuseForgetNode(Session: PFuseSession; NodeId, LookupCount: QWord);
function FuseGetAttributes(Session: PFuseSession; NodeId: QWord; HasFileHandle: Boolean; FileHandle: QWord;
  out Attributes: TFuseAttrOut): LongInt;
function FuseSetAttributes(Session: PFuseSession; NodeId: QWord; const Changes: TFuseSetattrIn;
  out Attributes: TFuseAttrOut): LongInt;
function FuseReadLink(Session: PFuseSession; NodeId: QWord; Target: PChar; Capacity: LongWord): LongInt;
function FuseMakeNode(Session: PFuseSession; Parent: QWord; Name: PChar; Mode, Device: LongWord;
  out Entry: TFuseEntryOut): LongInt;
function FuseMakeDirectory(Session: PFuseSession; Parent: QWord; Name: PChar; Mode: LongWord;
  out Entry: TFuseEntryOut): LongInt;
function FuseSymbolicLink(Session: PFuseSession; Parent: QWord; Name, Target: PChar;
  out Entry: TFuseEntryOut): LongInt;
function FuseLink(Session: PFuseSession; NodeId, NewParent: QWord; NewName: PChar;
  out Entry: TFuseEntryOut): LongInt;
function FuseUnlink(Session: PFuseSession; Parent: QWord; Name: PChar): LongInt;
function FuseRemoveDirectory(Session: PFuseSession; Parent: QWord; Name: PChar): LongInt;
{ RENAME, or RENAME2 with Flags. }
function FuseRename(Session: PFuseSession; Parent: QWord; Name: PChar; NewParent: QWord; NewName: PChar;
  Flags: LongWord): LongInt;
{ OPEN or OPENDIR; with no_open (no_opendir) FileHandle is 0. }
function FuseOpenNode(Session: PFuseSession; NodeId: QWord; Flags: LongWord; Directory: Boolean;
  out FileHandle: QWord; out OpenFlags: LongWord): LongInt;
procedure FuseReleaseNode(Session: PFuseSession; NodeId, FileHandle: QWord; Flags: LongWord; Directory: Boolean);
{ CREATE (O_CREAT with Flags); ENOSYS once no_create is set. }
function FuseCreate(Session: PFuseSession; Parent: QWord; Name: PChar; Flags, Mode: LongWord;
  out Entry: TFuseEntryOut; out Opened: TFuseOpenOut): LongInt;
function FuseRead(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer; Count: LongWord;
  Flags: LongWord; out Done: LongWord): LongInt;
function FuseWrite(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer; Count: LongWord;
  Flags: LongWord; out Done: LongWord): LongInt;
function FuseReadDirectory(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
function FuseStatfs(Session: PFuseSession; NodeId: QWord; out Status: TFuseKstatfs): LongInt;
function FuseFlush(Session: PFuseSession; NodeId, FileHandle: QWord): LongInt;
function FuseFsync(Session: PFuseSession; NodeId, FileHandle: QWord; DataOnly, Directory: Boolean): LongInt;
function FuseSyncFileSystem(Session: PFuseSession): LongInt;
function FuseSetXattr(Session: PFuseSession; NodeId: QWord; Name: PChar; Value: Pointer; Size, Flags: LongWord): LongInt;
{ Capacity 0 asks for the size (into Size). }
function FuseGetXattr(Session: PFuseSession; NodeId: QWord; Name: PChar; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): LongInt;
function FuseListXattr(Session: PFuseSession; NodeId: QWord; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): LongInt;
function FuseRemoveXattr(Session: PFuseSession; NodeId: QWord; Name: PChar): LongInt;

{ fuse_invalid_attr: a kind Linux knows and a size up to LLONG_MAX. }
function FuseAttributesAreInvalid(const Attributes: TFuseAttr): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Debug.Output;

const
  PageBytes = 4096;
  { VM_READAHEAD_PAGES: 128 KiB. }
  ReadaheadBytes = 32 * PageBytes;
  { fuse_readdir_uncached's buffer: clamp(count, PAGE_SIZE, max_pages
    pages), for a getdents buffer of 32 KiB. }
  DirectoryBufferBytes = 8 * PageBytes;
  { fuse_readlink_folio: PAGE_SIZE - 1. }
  LinkCapacity = PageBytes - 1;
  { The request's header page (FUSE_HEADER_OVERHEAD's share). }
  HeaderAllowance = PageBytes;

procedure Warn(Text: PChar; Value, Other: QWord; Two: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('virtio-fs');
  DebugWrite(Text);
  DebugWrite(' (');
  DebugWriteDecimal(Value);
  if Two then
  begin
    DebugWrite(' != ');
    DebugWriteDecimal(Other);
  end;
  DebugWriteLine(')');
  DebugEndMessage;
end;

function FuseAttributesAreInvalid(const Attributes: TFuseAttr): Boolean;
begin
  case Attributes.Mode and FuseModeTypeMask of
    FuseModeRegular, FuseModeDirectory, FuseModeSymbolicLink, FuseModeCharacter, FuseModeBlock, FuseModeFifo,
    FuseModeSocket: Result := Attributes.Size > QWord(High(Int64));
  else
    Result := True;
  end;
end;

{ invalid_nodeid. }
function NodeIdIsInvalid(NodeId: QWord): Boolean;
begin
  Result := (NodeId = 0) or (NodeId = FuseRootId);
end;

{ virtio_fs_verify_response. }
function ReplyIsValid(Session: PFuseSession; Header: PFuseOutHeader; Length: LongWord; Unique: QWord;
  Expected: LongWord; Variable: Boolean; VariableSize: LongWord): Boolean;
begin
  Result := False;
  if Length < SizeOf(TFuseOutHeader) then
  begin
    Session^.LastProblem := 'response too short';
    Warn('response too short', Length, 0, False);
    Exit;
  end;
  if Header^.Length <> Length then
  begin
    Session^.LastProblem := 'oh.len mismatch';
    Warn('oh.len mismatch', Header^.Length, Length, True);
    Exit;
  end;
  if Header^.Unique <> Unique then
  begin
    Session^.LastProblem := 'oh.unique mismatch';
    Warn('oh.unique mismatch', Header^.Unique, Unique, True);
    Exit;
  end;
  if (Header^.Error <= -FuseRestartSystemCall) or (Header^.Error > 0) then
  begin
    Session^.LastProblem := 'invalid error value';
    Warn('invalid error value', QWord(Int64(Header^.Error)), 0, False);
    Exit;
  end;
  if Header^.Error <> 0 then
  begin
    if Length <> SizeOf(TFuseOutHeader) then
    begin
      Session^.LastProblem := 'error response too long';
      Warn('error response too long', Length, 0, False);
      Exit;
    end;
    Exit(True);
  end;
  Expected := Expected + SizeOf(TFuseOutHeader);
  if (Length > Expected) or ((Length < Expected) and (not Variable or (Expected - Length > VariableSize))) then
  begin
    Session^.LastProblem := 'invalid response length';
    Warn('invalid response length', Length, Expected, True);
    Exit;
  end;
  Result := True;
end;

{ __fuse_simple_request through the channel. }
function Send(Session: PFuseSession; Opcode: LongWord; NodeId: QWord; const Arguments: array of TFuseArgument;
  Output: Pointer; OutputSize: LongWord; Variable: Boolean; Force: Boolean; out OutputBytes: LongWord): LongInt;
var
  Channel: PTransportChannel;
  Header: PFuseInHeader;
  Total: LongWord;
  Index: Integer;
  ReplyBytes: LongWord;
  Unique: QWord;
  Reply: PFuseOutHeader;
begin
  OutputBytes := 0;
  if not Force and Session^.ConnectionError then
    Exit(FuseErrorConnectionRefused);
  Channel := Session^.Channel;
  Total := SizeOf(TFuseInHeader);
  for Index := 0 to High(Arguments) do
    Inc(Total, Arguments[Index].Size);
  if (Total > Channel^.BufferBytes) or (OutputSize + SizeOf(TFuseOutHeader) > Channel^.BufferBytes) then
    Exit(FuseErrorInvalid);
  AcquireMutex(Session^.Lock);
  { fuse_get_unique: FUSE_REQ_ID_STEP. }
  Inc(Session^.NextUnique, 2);
  Unique := Session^.NextUnique;
  Header := PFuseInHeader(Channel^.Request);
  FillMemory(Header, SizeOf(TFuseInHeader), 0);
  Header^.Length := Total;
  Header^.Opcode := Opcode;
  Header^.Unique := Unique;
  Header^.NodeId := NodeId;
  Total := SizeOf(TFuseInHeader);
  for Index := 0 to High(Arguments) do
  begin
    if Arguments[Index].Size > 0 then
      CopyMemory(PByte(Channel^.Request) + Total, Arguments[Index].Data, Arguments[Index].Size);
    Inc(Total, Arguments[Index].Size);
  end;
  Inc(Session^.RequestCount);
  if not Channel^.Exchange(Channel, FuseQueueRequest, Total, OutputSize + SizeOf(TFuseOutHeader), ReplyBytes) then
  begin
    ReleaseMutex(Session^.Lock);
    Exit(FuseErrorIo);
  end;
  Reply := PFuseOutHeader(Channel^.Reply);
  if not ReplyIsValid(Session, Reply, ReplyBytes, Unique, OutputSize, Variable, OutputSize) then
    Result := FuseErrorIo
  else if Reply^.Error <> 0 then
    Result := -Reply^.Error
  else
  begin
    Result := 0;
    OutputBytes := ReplyBytes - SizeOf(TFuseOutHeader);
    if OutputBytes > 0 then
      CopyMemory(Output, PByte(Channel^.Reply) + SizeOf(TFuseOutHeader), OutputBytes);
    { Short fixed replies (out_argvar: the rest of init_out zeroed). }
    if OutputBytes < OutputSize then
      FillMemory(PByte(Output) + OutputBytes, OutputSize - OutputBytes, 0);
  end;
  ReleaseMutex(Session^.Lock);
end;

function FuseCall(Session: PFuseSession; Opcode: LongWord; NodeId: QWord; const Arguments: array of TFuseArgument;
  Output: Pointer; OutputSize: LongWord; Variable: Boolean; out OutputBytes: LongWord): LongInt;
begin
  Result := Send(Session, Opcode, NodeId, Arguments, Output, OutputSize, Variable, False, OutputBytes);
end;

function Argument(Data: Pointer; Size: LongWord): TFuseArgument;
begin
  Result.Data := Data;
  Result.Size := Size;
end;

function NameArgument(Name: PChar): TFuseArgument;
begin
  Result.Data := Name;
  Result.Size := TextLength(Name) + 1;
end;

{ fuse_adjust_compat's reply sizes. }
function EntrySize(Session: PFuseSession): LongWord;
begin
  if Session^.Minor < 9 then
    Result := FuseCompatibleEntryOutSize
  else
    Result := SizeOf(TFuseEntryOut);
end;

function AttributeSize(Session: PFuseSession): LongWord;
begin
  if Session^.Minor < 9 then
    Result := FuseCompatibleAttrOutSize
  else
    Result := SizeOf(TFuseAttrOut);
end;

function NameIsTooLong(Session: PFuseSession; Name: PChar): Boolean;
begin
  Result := TextLength(Name) > Session^.NameMaximum;
end;

{ --- The session ------------------------------------------------------------------ }

function FuseReadSize(Session: PFuseSession): LongWord;
begin
  { fuse_direct_io / readahead: min(max_read, max_pages pages). }
  Result := Session^.MaximumPages * PageBytes;
  if Session^.MaximumRead < Result then
    Result := Session^.MaximumRead;
end;

function FuseWriteSize(Session: PFuseSession): LongWord;
begin
  { fuse_send_write_pages / fuse_direct_io: min(max_write, max_pages pages). }
  Result := Session^.MaximumPages * PageBytes;
  if Session^.MaximumWrite < Result then
    Result := Session^.MaximumWrite;
end;

{ fuse_new_init and process_init_reply. }
function Initialize(Session: PFuseSession): LongInt;
var
  Request: TFuseInitIn;
  Reply: TFuseInitOut;
  Bytes: LongWord;
  Flags: QWord;
  Pages: LongWord;
begin
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Major := FuseKernelVersion;
  Request.Minor := FuseKernelMinorVersion;
  Request.MaximumReadahead := ReadaheadBytes;
  Request.Flags := LongWord(FuseRequestedFlags and $FFFFFFFF);
  Request.Flags2 := LongWord(FuseRequestedFlags shr 32);
  { args.force, nocreds; out_argvar: a short reply is zeroed. }
  Result := Send(Session, FuseOpcodeInit, 0, [Argument(@Request, SizeOf(Request))], @Reply, SizeOf(Reply), True, True,
    Bytes);
  if (Result = 0) and (Reply.Major <> FuseKernelVersion) then
    Result := FuseErrorProtocol;
  if Result <> 0 then
  begin
    { conn_error: every later request is refused. }
    Session^.ConnectionError := True;
    DebugBeginMessage;
    DebugWriteTag('virtio-fs');
    DebugWrite('FUSE_INIT failed (errno ');
    DebugWriteDecimal(QWord(Result));
    DebugWrite(', server major ');
    DebugWriteDecimal(Reply.Major);
    DebugWriteLine(')');
    DebugEndMessage;
    Exit;
  end;
  Session^.Major := Reply.Major;
  Session^.Minor := Reply.Minor;
  Flags := 0;
  if Reply.Minor >= 6 then
  begin
    Flags := Reply.Flags;
    if (Flags and FuseInitExtended) <> 0 then
      Flags := Flags or (QWord(Reply.Flags2) shl 32);
    { The server may only take up what was offered. }
    Flags := Flags and FuseRequestedFlags;
    Session^.MaximumReadahead := Reply.MaximumReadahead;
    if (Flags and FuseMaximumPages) <> 0 then
    begin
      Pages := Reply.MaximumPages;
      if Pages < 1 then
        Pages := 1;
      if Pages > Session^.MaximumPagesLimit then
        Pages := Session^.MaximumPagesLimit;
      Session^.MaximumPages := Pages;
      { PATH_MAX names might need two pages for ops like rename. }
      if Session^.MaximumPages > 1 then
        Session^.NameMaximum := FuseNameMaximum;
    end;
    if (Reply.TimeGranularity <> 0) and (Reply.TimeGranularity <= 1000000000) then
      Session^.TimeGranularity := Reply.TimeGranularity;
  end
  else
    Session^.MaximumReadahead := Session^.MaximumRead;
  Session^.Flags := Flags;
  if Reply.Minor < 5 then
    Session^.MaximumWrite := 4096
  else
    Session^.MaximumWrite := Reply.MaximumWrite;
  if Session^.MaximumWrite < 4096 then
    Session^.MaximumWrite := 4096;
  Session^.Initialized := True;
  Result := 0;
end;

function CreateFuseSession(Channel: PTransportChannel; out Session: PFuseSession): LongInt;
var
  Pages: LongWord;
begin
  Session := AllocateZeroedKernelMemory(SizeOf(TFuseSession));
  if Session = nil then
    Exit(FuseErrorNoMemory);
  InitializeMutex(Session^.Lock);
  Session^.Channel := Channel;
  Session^.MaximumPages := FuseDefaultMaximumPages;
  { virtio_fs_get_tree: max_pages_limit min(fuse_max_pages_limit,
    queue size - FUSE_HEADER_OVERHEAD); the channel gives its buffer
    as (queue size - FUSE_HEADER_OVERHEAD) pages and a header page. }
  Pages := 0;
  if Channel^.MaximumMessageSize > HeaderAllowance then
    Pages := (Channel^.MaximumMessageSize - HeaderAllowance) div PageBytes;
  if Pages > FuseMaximumPagesLimit then
    Pages := FuseMaximumPagesLimit;
  if Pages = 0 then
  begin
    FreeKernelMemory(Session);
    Session := nil;
    Exit(FuseErrorInvalid);
  end;
  Session^.MaximumPagesLimit := Pages;
  if Session^.MaximumPages > Pages then
    Session^.MaximumPages := Pages;
  { virtio_fs_ctx_set_defaults: max_read UINT_MAX (at least 4096). }
  Session^.MaximumRead := $FFFFFFFF;
  Session^.NameMaximum := FuseNameLowMaximum;
  Session^.TimeGranularity := 1;
  Session^.SyncFileSystem := True;
  if not Channel^.Open(Channel, Pages * PageBytes + HeaderAllowance) or
     (Channel^.BufferBytes < Pages * PageBytes + HeaderAllowance) then
  begin
    FreeKernelMemory(Session);
    Session := nil;
    Exit(FuseErrorNoMemory);
  end;
  Result := Initialize(Session);
  if Result <> 0 then
  begin
    { The channel's buffers go when the mount gives it back. }
    FreeKernelMemory(Session);
    Session := nil;
  end;
end;

procedure DestroyFuseSession(Session: PFuseSession);
var
  Bytes: LongWord;
begin
  if Session = nil then
    Exit;
  { fuse_send_destroy: force, nocreds, if the connection came up. }
  if Session^.Initialized then
    Send(Session, FuseOpcodeDestroy, 0, [], nil, 0, False, True, Bytes);
  FreeKernelMemory(Session);
end;

{ --- Names and nodes ------------------------------------------------------------- }

function FuseLookup(Session: PFuseSession; Parent: QWord; Name: PChar; out Entry: TFuseEntryOut): LongInt;
var
  Bytes: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  if NameIsTooLong(Session, Name) then
    Exit(FuseErrorNameTooLong);
  Result := FuseCall(Session, FuseOpcodeLookup, Parent, [NameArgument(Name)], @Entry, EntrySize(Session), False, Bytes);
  if Result <> 0 then
    Exit;
  { A zero nodeid is ENOENT with a valid timeout. }
  if Entry.NodeId = 0 then
    Exit(FuseErrorNotFound);
  if FuseAttributesAreInvalid(Entry.Attr) then
  begin
    { The server counted a lookup: give it back. }
    FuseForgetNode(Session, Entry.NodeId, 1);
    Exit(FuseErrorIo);
  end;
  { "root generation should be zero". }
  if Entry.NodeId = FuseRootId then
    Entry.Generation := 0;
end;

procedure FuseForgetNode(Session: PFuseSession; NodeId, LookupCount: QWord);
var
  Channel: PTransportChannel;
  Header: PFuseInHeader;
  Forget: TFuseForgetIn;
  ReplyBytes: LongWord;
begin
  if (NodeId = 0) or (LookupCount = 0) or Session^.ConnectionError then
    Exit;
  Channel := Session^.Channel;
  AcquireMutex(Session^.Lock);
  Inc(Session^.NextUnique, 2);
  { virtio_fs_send_forget: header and fuse_forget_in, no reply. }
  Header := PFuseInHeader(Channel^.Request);
  FillMemory(Header, SizeOf(TFuseInHeader), 0);
  Header^.Length := SizeOf(TFuseInHeader) + SizeOf(TFuseForgetIn);
  Header^.Opcode := FuseOpcodeForget;
  Header^.Unique := Session^.NextUnique;
  Header^.NodeId := NodeId;
  Forget.LookupCount := LookupCount;
  CopyMemory(PByte(Channel^.Request) + SizeOf(TFuseInHeader), @Forget, SizeOf(Forget));
  Inc(Session^.ForgetCount);
  Channel^.Exchange(Channel, FuseQueueHighPriority, Header^.Length, 0, ReplyBytes);
  ReleaseMutex(Session^.Lock);
end;

function FuseGetAttributes(Session: PFuseSession; NodeId: QWord; HasFileHandle: Boolean; FileHandle: QWord;
  out Attributes: TFuseAttrOut): LongInt;
var
  Request: TFuseGetattrIn;
  Bytes: LongWord;
begin
  FillMemory(@Attributes, SizeOf(Attributes), 0);
  FillMemory(@Request, SizeOf(Request), 0);
  if HasFileHandle then
  begin
    Request.GetattrFlags := FuseGetattrFileHandle;
    Request.FileHandle := FileHandle;
  end;
  Result := FuseCall(Session, FuseOpcodeGetattr, NodeId, [Argument(@Request, SizeOf(Request))], @Attributes,
    AttributeSize(Session), False, Bytes);
  if (Result = 0) and FuseAttributesAreInvalid(Attributes.Attr) then
    Result := FuseErrorIo;
end;

function FuseSetAttributes(Session: PFuseSession; NodeId: QWord; const Changes: TFuseSetattrIn;
  out Attributes: TFuseAttrOut): LongInt;
var
  Bytes: LongWord;
begin
  FillMemory(@Attributes, SizeOf(Attributes), 0);
  Result := FuseCall(Session, FuseOpcodeSetattr, NodeId, [Argument(@Changes, SizeOf(Changes))], @Attributes,
    AttributeSize(Session), False, Bytes);
  if (Result = 0) and FuseAttributesAreInvalid(Attributes.Attr) then
    Result := FuseErrorIo;
end;

function FuseReadLink(Session: PFuseSession; NodeId: QWord; Target: PChar; Capacity: LongWord): LongInt;
var
  Buffer: PChar;
  Bytes: LongWord;
begin
  if Capacity = 0 then
    Exit(FuseErrorRange);
  Buffer := AllocateKernelMemory(LinkCapacity + 1);
  if Buffer = nil then
    Exit(FuseErrorNoMemory);
  Result := FuseCall(Session, FuseOpcodeReadlink, NodeId, [], Buffer, LinkCapacity, True, Bytes);
  if Result = 0 then
  begin
    if Bytes >= Capacity then
      Result := FuseErrorNameTooLong
    else
    begin
      CopyMemory(Target, Buffer, Bytes);
      Target[Bytes] := #0;
    end;
  end;
  FreeKernelMemory(Buffer);
end;

{ create_new_entry's checks: a node id that is not 0 or the root's,
  valid attributes, the kind asked for. }
function CheckNewEntry(Session: PFuseSession; Status: LongInt; var Entry: TFuseEntryOut; Mode: LongWord): LongInt;
begin
  if Status <> 0 then
    Exit(Status);
  if NodeIdIsInvalid(Entry.NodeId) or FuseAttributesAreInvalid(Entry.Attr) or
     (((Entry.Attr.Mode xor Mode) and FuseModeTypeMask) <> 0) then
  begin
    if Entry.NodeId <> 0 then
      FuseForgetNode(Session, Entry.NodeId, 1);
    Exit(FuseErrorIo);
  end;
  Result := 0;
end;

function FuseMakeNode(Session: PFuseSession; Parent: QWord; Name: PChar; Mode, Device: LongWord;
  out Entry: TFuseEntryOut): LongInt;
var
  Request: TFuseMknodIn;
  Size: LongWord;
  Bytes: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  FillMemory(@Request, SizeOf(Request), 0);
  { FUSE_DONT_MASK: the mode is the final one, umask 0. }
  Request.Mode := Mode;
  Request.Rdev := Device;
  Size := SizeOf(Request);
  if Session^.Minor < 12 then
    Size := FuseCompatibleMknodInSize;
  Result := FuseCall(Session, FuseOpcodeMknod, Parent, [Argument(@Request, Size), NameArgument(Name)], @Entry,
    EntrySize(Session), False, Bytes);
  Result := CheckNewEntry(Session, Result, Entry, Mode);
end;

function FuseMakeDirectory(Session: PFuseSession; Parent: QWord; Name: PChar; Mode: LongWord;
  out Entry: TFuseEntryOut): LongInt;
var
  Request: TFuseMkdirIn;
  Bytes: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  Request.Mode := Mode;
  Request.Umask := 0;
  Result := FuseCall(Session, FuseOpcodeMkdir, Parent, [Argument(@Request, SizeOf(Request)), NameArgument(Name)], @Entry,
    EntrySize(Session), False, Bytes);
  Result := CheckNewEntry(Session, Result, Entry, FuseModeDirectory);
end;

function FuseSymbolicLink(Session: PFuseSession; Parent: QWord; Name, Target: PChar;
  out Entry: TFuseEntryOut): LongInt;
var
  Bytes: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  Result := FuseCall(Session, FuseOpcodeSymlink, Parent, [NameArgument(Name), NameArgument(Target)], @Entry,
    EntrySize(Session), False, Bytes);
  Result := CheckNewEntry(Session, Result, Entry, FuseModeSymbolicLink);
end;

function FuseLink(Session: PFuseSession; NodeId, NewParent: QWord; NewName: PChar;
  out Entry: TFuseEntryOut): LongInt;
var
  Request: TFuseLinkIn;
  Bytes: LongWord;
  Mode: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  if Session^.NoLink then
    Exit(FuseErrorPermission);
  Request.OldNodeId := NodeId;
  Result := FuseCall(Session, FuseOpcodeLink, NewParent, [Argument(@Request, SizeOf(Request)), NameArgument(NewName)],
    @Entry, EntrySize(Session), False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoLink := True;
    Exit(FuseErrorPermission);
  end;
  { The kind is the linked node's: the server's reply sets it. }
  Mode := Entry.Attr.Mode;
  Result := CheckNewEntry(Session, Result, Entry, Mode);
  if (Result = 0) and ((Entry.Attr.Mode and FuseModeTypeMask) = FuseModeDirectory) then
  begin
    FuseForgetNode(Session, Entry.NodeId, 1);
    Result := FuseErrorIo;
  end;
end;

function FuseUnlink(Session: PFuseSession; Parent: QWord; Name: PChar): LongInt;
var
  Bytes: LongWord;
begin
  Result := FuseCall(Session, FuseOpcodeUnlink, Parent, [NameArgument(Name)], nil, 0, False, Bytes);
end;

function FuseRemoveDirectory(Session: PFuseSession; Parent: QWord; Name: PChar): LongInt;
var
  Bytes: LongWord;
begin
  Result := FuseCall(Session, FuseOpcodeRmdir, Parent, [NameArgument(Name)], nil, 0, False, Bytes);
end;

function FuseRename(Session: PFuseSession; Parent: QWord; Name: PChar; NewParent: QWord; NewName: PChar;
  Flags: LongWord): LongInt;
var
  Plain: TFuseRenameIn;
  Extended: TFuseRename2In;
  Bytes: LongWord;
begin
  if Flags <> 0 then
  begin
    { fuse_rename2: RENAME2 from 7.23, EINVAL once the server said
      ENOSYS. }
    if Session^.NoRename2 or (Session^.Minor < 23) then
      Exit(FuseErrorInvalid);
    FillMemory(@Extended, SizeOf(Extended), 0);
    Extended.NewDirectory := NewParent;
    Extended.Flags := Flags;
    Result := FuseCall(Session, FuseOpcodeRename2, Parent, [Argument(@Extended, SizeOf(Extended)), NameArgument(Name),
      NameArgument(NewName)], nil, 0, False, Bytes);
    if Result = FuseErrorNotImplemented then
    begin
      Session^.NoRename2 := True;
      Result := FuseErrorInvalid;
    end;
    Exit;
  end;
  Plain.NewDirectory := NewParent;
  Result := FuseCall(Session, FuseOpcodeRename, Parent, [Argument(@Plain, SizeOf(Plain)), NameArgument(Name),
    NameArgument(NewName)], nil, 0, False, Bytes);
end;

{ --- Open files ------------------------------------------------------------------- }

function FuseOpenNode(Session: PFuseSession; NodeId: QWord; Flags: LongWord; Directory: Boolean;
  out FileHandle: QWord; out OpenFlags: LongWord): LongInt;
var
  Request: TFuseOpenIn;
  Reply: TFuseOpenOut;
  Bytes: LongWord;
  Opcode: LongWord;
begin
  FileHandle := 0;
  { fuse_file_open's default for no-open. }
  OpenFlags := FuseOpenKeepCache;
  if Directory then
    OpenFlags := OpenFlags or FuseOpenCacheDirectory;
  if (Directory and Session^.NoOpendir) or (not Directory and Session^.NoOpen) then
    Exit(0);
  FillMemory(@Request, SizeOf(Request), 0);
  { fuse_send_open: O_CREAT, O_EXCL and O_NOCTTY are not the server's;
    O_TRUNC only with atomic_o_trunc. }
  Request.Flags := Flags and not LongWord(FuseOpenCreate or FuseOpenExclusive or $100);
  if (Session^.Flags and FuseAtomicOpenTruncate) = 0 then
    Request.Flags := Request.Flags and not LongWord(FuseOpenTruncate);
  Opcode := FuseOpcodeOpen;
  if Directory then
    Opcode := FuseOpcodeOpendir;
  Result := FuseCall(Session, Opcode, NodeId, [Argument(@Request, SizeOf(Request))], @Reply, SizeOf(Reply), False,
    Bytes);
  if Result = 0 then
  begin
    FileHandle := Reply.FileHandle;
    OpenFlags := Reply.OpenFlags;
  end
  else if Result = FuseErrorNotImplemented then
  begin
    if Directory then
      Session^.NoOpendir := True
    else
      Session^.NoOpen := True;
    Result := 0;
  end;
  if Directory then
    OpenFlags := OpenFlags and not LongWord(FuseOpenDirectIo);
end;

procedure FuseReleaseNode(Session: PFuseSession; NodeId, FileHandle: QWord; Flags: LongWord; Directory: Boolean);
var
  Request: TFuseReleaseIn;
  Bytes: LongWord;
  Opcode: LongWord;
begin
  { fuse_file_put: nothing to release without open (opendir). }
  if (Directory and Session^.NoOpendir) or (not Directory and Session^.NoOpen) then
    Exit;
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  Request.Flags := Flags;
  Opcode := FuseOpcodeRelease;
  if Directory then
    Opcode := FuseOpcodeReleasedir;
  FuseCall(Session, Opcode, NodeId, [Argument(@Request, SizeOf(Request))], nil, 0, False, Bytes);
end;

function FuseCreate(Session: PFuseSession; Parent: QWord; Name: PChar; Flags, Mode: LongWord;
  out Entry: TFuseEntryOut; out Opened: TFuseOpenOut): LongInt;
type
  TCreateReply = packed record
    Entry: TFuseEntryOut;
    Open: TFuseOpenOut;
  end;
var
  Request: TFuseCreateIn;
  Reply: TCreateReply;
  Bytes: LongWord;
  Size: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  FillMemory(@Opened, SizeOf(Opened), 0);
  if Session^.NoCreate then
    Exit(FuseErrorNotImplemented);
  if NameIsTooLong(Session, Name) then
    Exit(FuseErrorNameTooLong);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Flags := (Flags or FuseOpenCreate) and not LongWord($100);
  Request.Mode := Mode;
  Request.Umask := 0;
  Size := SizeOf(Request);
  { fuse_adjust_compat: fuse_open_in's size before 7.12. }
  if Session^.Minor < 12 then
    Size := SizeOf(TFuseOpenIn);
  FillMemory(@Reply, SizeOf(Reply), 0);
  Result := FuseCall(Session, FuseOpcodeCreate, Parent, [Argument(@Request, Size), NameArgument(Name)], @Reply,
    SizeOf(Reply), False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoCreate := True;
    Exit;
  end;
  if Result <> 0 then
    Exit;
  Entry := Reply.Entry;
  Opened := Reply.Open;
  if ((Entry.Attr.Mode and FuseModeTypeMask) <> FuseModeRegular) or NodeIdIsInvalid(Entry.NodeId) or
     FuseAttributesAreInvalid(Entry.Attr) then
  begin
    { fuse_create_open: the file handle and the lookup go back. }
    FuseReleaseNode(Session, Entry.NodeId, Opened.FileHandle, Request.Flags, False);
    if Entry.NodeId <> 0 then
      FuseForgetNode(Session, Entry.NodeId, 1);
    Exit(FuseErrorIo);
  end;
end;

function FuseRead(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer; Count: LongWord;
  Flags: LongWord; out Done: LongWord): LongInt;
var
  Request: TFuseReadIn;
begin
  Done := 0;
  if Count > FuseReadSize(Session) then
    Count := FuseReadSize(Session);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  Request.Offset := Offset;
  Request.Size := Count;
  Request.Flags := Flags;
  Result := FuseCall(Session, FuseOpcodeRead, NodeId, [Argument(@Request, SizeOf(Request))], Buffer, Count, True, Done);
end;

function FuseWrite(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer; Count: LongWord;
  Flags: LongWord; out Done: LongWord): LongInt;
var
  Request: TFuseWriteIn;
  Reply: TFuseWriteOut;
  Size: LongWord;
  Bytes: LongWord;
begin
  Done := 0;
  if Count > FuseWriteSize(Session) then
    Count := FuseWriteSize(Session);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  Request.Offset := Offset;
  Request.Size := Count;
  Request.Flags := Flags;
  Size := SizeOf(Request);
  if Session^.Minor < 9 then
    Size := FuseCompatibleWriteInSize;
  Result := FuseCall(Session, FuseOpcodeWrite, NodeId, [Argument(@Request, Size), Argument(Buffer, Count)], @Reply,
    SizeOf(Reply), False, Bytes);
  if Result <> 0 then
    Exit;
  { fuse_send_write: a server claiming more than was sent. }
  if Reply.Size > Count then
    Exit(FuseErrorIo);
  Done := Reply.Size;
end;

{ parse_dirfile's checks happen in the file system (it walks the
  entries); this is the request. }
function FuseReadDirectory(Session: PFuseSession; NodeId, FileHandle, Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
var
  Request: TFuseReadIn;
begin
  Done := 0;
  if Count > DirectoryBufferBytes then
    Count := DirectoryBufferBytes;
  if Count > Session^.MaximumPages * PageBytes then
    Count := Session^.MaximumPages * PageBytes;
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  Request.Offset := Offset;
  Request.Size := Count;
  Request.Flags := FuseOpenDirectory or FuseOpenLargeFile;
  Result := FuseCall(Session, FuseOpcodeReaddir, NodeId, [Argument(@Request, SizeOf(Request))], Buffer, Count, True,
    Done);
end;

function FuseStatfs(Session: PFuseSession; NodeId: QWord; out Status: TFuseKstatfs): LongInt;
var
  Size: LongWord;
  Bytes: LongWord;
begin
  FillMemory(@Status, SizeOf(Status), 0);
  Size := SizeOf(Status);
  if Session^.Minor < 4 then
    Size := FuseCompatibleStatfsSize;
  Result := FuseCall(Session, FuseOpcodeStatfs, NodeId, [], @Status, Size, False, Bytes);
end;

function FuseFlush(Session: PFuseSession; NodeId, FileHandle: QWord): LongInt;
var
  Request: TFuseFlushIn;
  Bytes: LongWord;
begin
  if Session^.NoFlush then
    Exit(0);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  Result := FuseCall(Session, FuseOpcodeFlush, NodeId, [Argument(@Request, SizeOf(Request))], nil, 0, False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoFlush := True;
    Result := 0;
  end;
end;

function FuseFsync(Session: PFuseSession; NodeId, FileHandle: QWord; DataOnly, Directory: Boolean): LongInt;
var
  Request: TFuseFsyncIn;
  Bytes: LongWord;
  Opcode: LongWord;
begin
  if (Directory and Session^.NoFsyncdir) or (not Directory and Session^.NoFsync) then
    Exit(0);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.FileHandle := FileHandle;
  if DataOnly then
    Request.FsyncFlags := FuseFsyncDataSync;
  Opcode := FuseOpcodeFsync;
  if Directory then
    Opcode := FuseOpcodeFsyncdir;
  Result := FuseCall(Session, Opcode, NodeId, [Argument(@Request, SizeOf(Request))], nil, 0, False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    if Directory then
      Session^.NoFsyncdir := True
    else
      Session^.NoFsync := True;
    Result := 0;
  end;
end;

function FuseSyncFileSystem(Session: PFuseSession): LongInt;
var
  Request: TFuseSyncfsIn;
  Bytes: LongWord;
begin
  { fuse_sync_fs: only with sync_fs (virtio-fs sets it). }
  if not Session^.SyncFileSystem then
    Exit(0);
  Request.Padding := 0;
  Result := FuseCall(Session, FuseOpcodeSyncfs, FuseRootId, [Argument(@Request, SizeOf(Request))], nil, 0, False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.SyncFileSystem := False;
    Result := 0;
  end;
end;

{ --- Extended attributes (xattr.c) ------------------------------------------------ }

function FuseSetXattr(Session: PFuseSession; NodeId: QWord; Name: PChar; Value: Pointer; Size, Flags: LongWord): LongInt;
var
  Request: TFuseSetxattrIn;
  RequestSize: LongWord;
  Bytes: LongWord;
begin
  if Session^.NoSetxattr then
    Exit(FuseErrorNotSupported);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Size := Size;
  Request.Flags := Flags;
  RequestSize := FuseCompatibleSetxattrInSize;
  if (Session^.Flags and FuseSetxattrExtended) <> 0 then
    RequestSize := SizeOf(Request);
  Result := FuseCall(Session, FuseOpcodeSetxattr, NodeId, [Argument(@Request, RequestSize), NameArgument(Name),
    Argument(Value, Size)], nil, 0, False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoSetxattr := True;
    Result := FuseErrorNotSupported;
  end;
end;

function FuseGetXattr(Session: PFuseSession; NodeId: QWord; Name: PChar; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): LongInt;
var
  Request: TFuseGetxattrIn;
  Reply: TFuseGetxattrOut;
  Bytes: LongWord;
begin
  Size := 0;
  if Session^.NoGetxattr then
    Exit(FuseErrorNotSupported);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Size := Capacity;
  if Capacity <> 0 then
    Result := FuseCall(Session, FuseOpcodeGetxattr, NodeId, [Argument(@Request, SizeOf(Request)), NameArgument(Name)],
      Buffer, Capacity, True, Size)
  else
  begin
    Result := FuseCall(Session, FuseOpcodeGetxattr, NodeId, [Argument(@Request, SizeOf(Request)), NameArgument(Name)],
      @Reply, SizeOf(Reply), False, Bytes);
    if Result = 0 then
    begin
      Size := Reply.Size;
      if Size > FuseXattrSizeMaximum then
        Size := FuseXattrSizeMaximum;
    end;
  end;
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoGetxattr := True;
    Result := FuseErrorNotSupported;
  end;
end;

{ fuse_verify_xattr_list: names of at least one byte, each ended. }
function ListIsValid(List: PChar; Size: LongWord): Boolean;
var
  Position: LongWord;
  Length: LongWord;
begin
  Position := 0;
  while Position < Size do
  begin
    Length := 0;
    while (Position + Length < Size) and (List[Position + Length] <> #0) do
      Inc(Length);
    if (Length = 0) or (Position + Length >= Size) then
      Exit(False);
    Inc(Position, Length + 1);
  end;
  Result := True;
end;

function FuseListXattr(Session: PFuseSession; NodeId: QWord; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): LongInt;
var
  Request: TFuseGetxattrIn;
  Reply: TFuseGetxattrOut;
  Bytes: LongWord;
begin
  Size := 0;
  if Session^.NoListxattr then
    Exit(FuseErrorNotSupported);
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Size := Capacity;
  if Capacity <> 0 then
  begin
    Result := FuseCall(Session, FuseOpcodeListxattr, NodeId, [Argument(@Request, SizeOf(Request))], Buffer, Capacity,
      True, Size);
    if (Result = 0) and (Size > 0) and not ListIsValid(PChar(Buffer), Size) then
      Result := FuseErrorIo;
  end
  else
  begin
    Result := FuseCall(Session, FuseOpcodeListxattr, NodeId, [Argument(@Request, SizeOf(Request))], @Reply, SizeOf(Reply),
      False, Bytes);
    if Result = 0 then
    begin
      Size := Reply.Size;
      if Size > FuseXattrListMaximum then
        Size := FuseXattrListMaximum;
    end;
  end;
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoListxattr := True;
    Result := FuseErrorNotSupported;
  end;
end;

function FuseRemoveXattr(Session: PFuseSession; NodeId: QWord; Name: PChar): LongInt;
var
  Bytes: LongWord;
begin
  if Session^.NoRemovexattr then
    Exit(FuseErrorNotSupported);
  Result := FuseCall(Session, FuseOpcodeRemovexattr, NodeId, [NameArgument(Name)], nil, 0, False, Bytes);
  if Result = FuseErrorNotImplemented then
  begin
    Session^.NoRemovexattr := True;
    Result := FuseErrorNotSupported;
  end;
end;

end.
