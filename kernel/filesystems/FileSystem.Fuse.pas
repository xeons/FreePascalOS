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
  virtio-fs's file system (Linux 7.3.7's fs/fuse/virtio_fs.c mount
  side and fs/fuse's dir.c, file.c, readdir.c, xattr.c and inode.c): a
  volume on a FUSE session (FileSystem.FuseClient) over the channel a
  virtio-fs device offers under its tag (Drivers.VirtioFs), mounted
  with `mount -t virtiofs TAG DIRECTORY`.

  - Options as virtio_fs_parse_param: only dax, dax=always, dax=never
    and dax=inode; anything else is "Unknown parameter" (EINVAL). With
    no DAX window, dax and dax=always fail as Linux's ("dax can't be
    enabled as filesystem device does not support it").
  - virtio_fs_get_tree: a tag no device has is "tag <TAG> not found"
    (EINVAL). Linux shares one superblock between mounts of a tag; here
    a second mount is refused (EBUSY).
  - Nodes are FUSE node ids with their lookup counts (fuse_iget): a
    lookup of a node the VFS already holds adds its count to the held
    node and takes the attributes it brought, so FORGET goes once, with
    the whole count, when the node leaves the cache (evict). The root
    (FUSE_ROOT_ID) is never forgotten.
  - Files are opened lazily (FUSE_OPEN O_RDWR, else what the file
    allows) and released with the node, as the VFS has no open and
    close calls for drivers; a created file keeps CREATE's handle.
    FLUSH goes with each sync and the release. Directories are opened
    with OPENDIR and listed with FUSE_READDIR (parse_dirfile's checks:
    a name of 1 to FUSE_NAME_MAX bytes without '/', EIO otherwise).
  - Reads and writes are min(max_read or max_write, max_pages pages) a
    request; writes are written through (no writeback cache, which is
    not asked for) and the attributes taken again after them.
  - Attribute timeouts are not kept: every lookup brings the server's
    attributes (the VFS looks up each name of a path).
}
unit FileSystem.Fuse;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.MountOptions,
  FileSystem.Types;

const
  VirtioFsTypeName = 'virtiofs';

function FuseFileSystemDriver: PFileSystemDriver;

{ mount -t virtiofs TAG: claims the tag's channel and mounts it.
  Error: 0 or an errno (EINVAL for a tag no device has, EBUSY for one
  mounted already). }
function MountVirtioFsVolume(Tag, DriverOptions: PChar; const Options: TMountOptions;
  out Error: LongInt): PVolume;

{ The requests a virtiofs volume's session sent and the FORGETs among
  them (for the tests). }
function FuseRequestCount(Volume: PVolume): QWord;
function FuseForgetCount(Volume: PVolume): QWord;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Runtime.Time,
  Memory.KernelHeap,
  Io.BlockDevice,
  FileSystem.FuseProtocol,
  FileSystem.FuseClient,
  FileSystem.TransportChannels,
  FileSystem.Volumes,
  Debug.Output;

const
  SymbolicLinkCapacity = 4096;
  BlockUnitBytes = 512;
  DirectoryBufferBytes = 8 * 4096;

type
  PFuseVolume = ^TFuseVolume;
  TFuseVolume = record
    Session: PFuseSession;
    Channel: PTransportChannel;
  end;

  PFuseNode = ^TFuseNode;
  TFuseNode = record
    Node: TNode;
    NodeId: QWord;
    Generation: QWord;
    { nlookup: what FORGET gives back. }
    LookupCount: QWord;
    FullMode: LongWord;
    { The open file (FUSE_OPEN, OPENDIR or CREATE). }
    Opened: Boolean;
    FileHandle: QWord;
    OpenFlags: LongWord;
    Flags: LongWord;
    { A directory's last READDIR: what came for DirectoryOffset. }
    DirectoryData: PByte;
    DirectoryOffset: QWord;
    DirectoryBytes: LongWord;
    DirectoryValid: Boolean;
  end;

  PFuseMountRequest = ^TFuseMountRequest;
  TFuseMountRequest = record
    Channel: PTransportChannel;
    Error: LongInt;
  end;

var
  Driver: TFileSystemDriver;

function FuseVolumeOf(Volume: PVolume): PFuseVolume; inline;
begin
  Result := PFuseVolume(Volume^.DriverData);
end;

function FuseNodeOf(Node: PNode): PFuseNode; inline;
begin
  Result := PFuseNode(Node);
end;

function SessionOf(Node: PNode): PFuseSession; inline;
begin
  Result := PFuseVolume(Node^.Volume^.DriverData)^.Session;
end;

function StatusOfError(Error: LongInt): TFileSystemStatus;
begin
  case Error of
    0: Result := StatusSuccess;
    FuseErrorNotFound, FuseErrorNoData: Result := StatusNotFound;
    FuseErrorPermission: Result := StatusNotPermitted;
    FuseErrorAccess: Result := StatusAccessDenied;
    FuseErrorExists: Result := StatusAlreadyExists;
    FuseErrorNotDirectory: Result := StatusNotADirectory;
    FuseErrorIsDirectory: Result := StatusIsADirectory;
    FuseErrorNotEmpty: Result := StatusDirectoryNotEmpty;
    FuseErrorNoSpace, FuseErrorQuota, FuseErrorFileTooBig, FuseErrorRange: Result := StatusNoSpace;
    FuseErrorReadOnly: Result := StatusReadOnly;
    FuseErrorNameTooLong: Result := StatusNameTooLong;
    FuseErrorLoop, FuseErrorTooManyLinks: Result := StatusTooManyLinks;
    FuseErrorCrossDevice: Result := StatusCrossesVolumes;
    FuseErrorNotSupported, FuseErrorNotImplemented: Result := StatusUnsupported;
    FuseErrorBusy: Result := StatusInUse;
    FuseErrorNoMemory: Result := StatusOutOfMemory;
    FuseErrorInvalid: Result := StatusInvalidName;
  else
    Result := StatusIoError;
  end;
end;

{ --- Nodes ----------------------------------------------------------------------- }

function KindOfMode(Mode: LongWord): TNodeKind;
begin
  case Mode and FuseModeTypeMask of
    FuseModeRegular: Result := NodeKindFile;
    FuseModeDirectory: Result := NodeKindDirectory;
    FuseModeSymbolicLink: Result := NodeKindSymbolicLink;
    FuseModeFifo: Result := NodeKindFifo;
    FuseModeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

{ fuse_fill_attr / fuse_change_attributes_common. }
procedure DescribeNode(Node: PFuseNode; const Attributes: TFuseAttr);
var
  Information: TNodeInformation;
  Pending: Boolean;
begin
  Information := Node^.Node.Information;
  Pending := Node^.Node.RemovalPending;
  Node^.FullMode := Attributes.Mode;
  Information.Kind := KindOfMode(Attributes.Mode);
  Information.NodeNumber := Attributes.Ino;
  Information.Mode := Attributes.Mode and $FFF;
  Information.OwnerId := Attributes.Uid;
  Information.GroupId := Attributes.Gid;
  Information.LinkCount := Attributes.LinkCount;
  Information.SizeInBytes := Attributes.Size;
  Information.AllocatedBytes := Attributes.Blocks * BlockUnitBytes;
  Information.AccessTime := TUnixTime(Attributes.Atime);
  Information.AccessNanoseconds := Attributes.AtimeNanoseconds;
  Information.ModificationTime := TUnixTime(Attributes.Mtime);
  Information.ModificationNanoseconds := Attributes.MtimeNanoseconds;
  Information.ChangeTime := TUnixTime(Attributes.Ctime);
  Information.ChangeNanoseconds := Attributes.CtimeNanoseconds;
  Node^.Node.Information := Information;
  Node^.Node.RemovalPending := Pending;
end;

function NewNode(Volume: PVolume; const Entry: TFuseEntryOut): PFuseNode;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TFuseNode));
  if Result = nil then
    Exit;
  Result^.Node.Volume := Volume;
  Result^.NodeId := Entry.NodeId;
  Result^.Generation := Entry.Generation;
  Result^.LookupCount := 1;
  DescribeNode(Result, Entry.Attr);
end;

procedure CloseNode(Session: PFuseSession; Node: PFuseNode);
var
  Directory: Boolean;
begin
  if not Node^.Opened then
    Exit;
  Directory := Node^.Node.Information.Kind = NodeKindDirectory;
  { fuse_flush at close, then the release. }
  if not Directory then
    FuseFlush(Session, Node^.NodeId, Node^.FileHandle);
  FuseReleaseNode(Session, Node^.NodeId, Node^.FileHandle, Node^.Flags, Directory);
  Node^.Opened := False;
end;

procedure FreeNode(Data: PFuseVolume; Node: PFuseNode);
begin
  if Node = nil then
    Exit;
  if (Data <> nil) and (Data^.Session <> nil) then
  begin
    CloseNode(Data^.Session, Node);
    { fuse_evict_inode: FORGET with nlookup (never the root's). }
    if (Node^.NodeId <> FuseRootId) and (Node^.LookupCount > 0) then
      FuseForgetNode(Data^.Session, Node^.NodeId, Node^.LookupCount);
  end;
  if Node^.DirectoryData <> nil then
    FreeKernelMemory(Node^.DirectoryData);
  FreeKernelMemory(Node);
end;

function RefreshNode(Session: PFuseSession; Node: PFuseNode): LongInt;
var
  Attributes: TFuseAttrOut;
begin
  Result := FuseGetAttributes(Session, Node^.NodeId, Node^.Opened and
    (Node^.Node.Information.Kind <> NodeKindDirectory), Node^.FileHandle, Attributes);
  if Result <> 0 then
    Exit;
  { fuse_change_attributes: a node that changed kind is bad. }
  if ((Attributes.Attr.Mode xor Node^.FullMode) and FuseModeTypeMask) <> 0 then
    Exit(FuseErrorIo);
  DescribeNode(Node, Attributes.Attr);
end;

{ fuse_open_common: O_RDWR where the file allows it, else what was
  asked for. }
function OpenNode(Session: PFuseSession; Node: PFuseNode; ForWriting: Boolean): LongInt;
var
  Directory: Boolean;
  Flags: LongWord;
begin
  Directory := Node^.Node.Information.Kind = NodeKindDirectory;
  if Node^.Opened then
  begin
    if Directory or ((Node^.Flags and 3) = FuseOpenReadWrite) then
      Exit(0);
    if ForWriting = ((Node^.Flags and 3) = FuseOpenWriteOnly) then
      Exit(0);
    { Open the other way: the old handle goes. }
    CloseNode(Session, Node);
  end;
  if Directory then
    Flags := FuseOpenReadOnly or FuseOpenDirectory or FuseOpenLargeFile
  else
    Flags := FuseOpenReadWrite or FuseOpenLargeFile;
  Result := FuseOpenNode(Session, Node^.NodeId, Flags, Directory, Node^.FileHandle, Node^.OpenFlags);
  if (Result <> 0) and not Directory then
  begin
    if ForWriting then
      Flags := FuseOpenWriteOnly or FuseOpenLargeFile
    else
      Flags := FuseOpenReadOnly or FuseOpenLargeFile;
    Result := FuseOpenNode(Session, Node^.NodeId, Flags, False, Node^.FileHandle, Node^.OpenFlags);
  end;
  if Result <> 0 then
    Exit;
  Node^.Flags := Flags;
  Node^.Opened := True;
end;

{ --- Options --------------------------------------------------------------------- }

function ParseOptions(Text: PChar): LongInt;
var
  Position: Integer;
  Start: Integer;
  Word: array[0..63] of Char;
  Length: Integer;
begin
  Result := 0;
  if Text = nil then
    Exit;
  Position := 0;
  while Text[Position] <> #0 do
  begin
    Start := Position;
    while (Text[Position] <> #0) and (Text[Position] <> ',') do
      Inc(Position);
    Length := Position - Start;
    if Text[Position] = ',' then
      Inc(Position);
    if Length = 0 then
      Continue;
    if Length >= SizeOf(Word) then
      Exit(FuseErrorInvalid);
    CopyMemory(@Word[0], Text + Start, Length);
    Word[Length] := #0;
    if TextIsEqual(@Word[0], 'dax=never') or TextIsEqual(@Word[0], 'dax=inode') then
      Continue;
    if TextIsEqual(@Word[0], 'dax') or TextIsEqual(@Word[0], 'dax=always') then
    begin
      DebugBeginMessage;
      DebugWriteTag('virtio-fs');
      DebugWriteLine('dax can''t be enabled as filesystem device does not support it.');
      DebugEndMessage;
      Exit(FuseErrorInvalid);
    end;
    DebugBeginMessage;
    DebugWriteTag('virtiofs');
    DebugWrite('Unknown parameter ''');
    DebugWrite(@Word[0]);
    DebugWriteLine('''');
    DebugEndMessage;
    Exit(FuseErrorInvalid);
  end;
end;

{ --- The driver's routines ------------------------------------------------------- }

function FuseProbe(Device: PBlockDevice): Boolean;
begin
  Result := False;
end;

function FuseMount(Volume: PVolume): TFileSystemStatus;
var
  Request: PFuseMountRequest;
  Data: PFuseVolume;
  Error: LongInt;
  Root: PFuseNode;
  Entry: TFuseEntryOut;
  Attributes: TFuseAttrOut;
  Status: TFuseKstatfs;
begin
  Request := PFuseMountRequest(Volume^.DriverData);
  Volume^.DriverData := nil;
  Data := AllocateZeroedKernelMemory(SizeOf(TFuseVolume));
  if Data = nil then
  begin
    Request^.Error := FuseErrorNoMemory;
    Exit(StatusOutOfMemory);
  end;
  Data^.Channel := Request^.Channel;
  Error := CreateFuseSession(Data^.Channel, Data^.Session);
  if Error <> 0 then
  begin
    Request^.Error := Error;
    FreeKernelMemory(Data);
    Exit(StatusOfError(Error));
  end;
  { fuse_get_root_inode: FUSE_ROOT_ID; its attributes asked for now. }
  Error := FuseGetAttributes(Data^.Session, FuseRootId, False, 0, Attributes);
  if (Error = 0) and ((Attributes.Attr.Mode and FuseModeTypeMask) <> FuseModeDirectory) then
    Error := FuseErrorIo;
  if Error <> 0 then
  begin
    Request^.Error := Error;
    DestroyFuseSession(Data^.Session);
    FreeKernelMemory(Data);
    Exit(StatusOfError(Error));
  end;
  FillMemory(@Entry, SizeOf(Entry), 0);
  Entry.NodeId := FuseRootId;
  Entry.Attr := Attributes.Attr;
  Volume^.DriverData := Data;
  Root := NewNode(Volume, Entry);
  if Root = nil then
  begin
    Request^.Error := FuseErrorNoMemory;
    DestroyFuseSession(Data^.Session);
    FreeKernelMemory(Data);
    Volume^.DriverData := nil;
    Exit(StatusOutOfMemory);
  end;
  Root^.LookupCount := 0;
  Volume^.RootNode := @Root^.Node;
  CopyText(@Volume^.TypeName[0], VirtioFsTypeName, FileSystemTypeNameLength);
  CopyText(@Volume^.VolumeLabel[0], @Data^.Channel^.Tag[0], VolumeLabelLength);
  CopyText(@Volume^.Source[0], @Data^.Channel^.Tag[0], SizeOf(Volume^.Source));
  if FuseStatfs(Data^.Session, FuseRootId, Status) = 0 then
    Volume^.TotalBytes := Status.Blocks * Status.FragmentSize;
  DebugBeginMessage;
  DebugWriteTag('virtio-fs');
  DebugWrite(@Data^.Channel^.Tag[0]);
  DebugWrite(': FUSE ');
  DebugWriteDecimal(Data^.Session^.Major);
  DebugWrite('.');
  DebugWriteDecimal(Data^.Session^.Minor);
  DebugWrite(', max_write ');
  DebugWriteDecimal(Data^.Session^.MaximumWrite);
  DebugWrite(', max_pages ');
  DebugWriteDecimal(Data^.Session^.MaximumPages);
  DebugWrite(', flags ');
  DebugWriteHex(Data^.Session^.Flags, 1);
  DebugWriteLine('');
  DebugEndMessage;
  Result := StatusSuccess;
end;

procedure FuseUnmount(Volume: PVolume);
var
  Data: PFuseVolume;
begin
  Data := FuseVolumeOf(Volume);
  if Data <> nil then
  begin
    if Volume^.RootNode <> nil then
    begin
      FreeNode(Data, FuseNodeOf(Volume^.RootNode));
      Volume^.RootNode := nil;
    end;
    { fuse_conn_destroy: FUSE_DESTROY. }
    DestroyFuseSession(Data^.Session);
    ReleaseTransportChannel(Data^.Channel);
    FreeKernelMemory(Data);
  end;
  Volume^.DriverData := nil;
end;

function FuseLookupNode(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Entry: TFuseEntryOut;
  Error: LongInt;
  Node: PFuseNode;
begin
  Found := nil;
  Error := FuseLookup(SessionOf(Directory), FuseNodeOf(Directory)^.NodeId, Name, Entry);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  Node := NewNode(Directory^.Volume, Entry);
  if Node = nil then
  begin
    FuseForgetNode(SessionOf(Directory), Entry.NodeId, 1);
    Exit(StatusOutOfMemory);
  end;
  Found := @Node^.Node;
  Result := StatusSuccess;
end;

{ fuse_iget on a node already held: nlookup++ and the new attributes. }
procedure FuseUpdateCachedNode(Cached, Fresh: PNode);
var
  Old: PFuseNode;
  New: PFuseNode;
begin
  Old := FuseNodeOf(Cached);
  New := FuseNodeOf(Fresh);
  if (Old^.NodeId <> New^.NodeId) or (Old^.Generation <> New^.Generation) then
    Exit;
  if ((Old^.FullMode xor New^.FullMode) and FuseModeTypeMask) <> 0 then
    Exit;
  Inc(Old^.LookupCount, New^.LookupCount);
  New^.LookupCount := 0;
  Old^.FullMode := New^.FullMode;
  Old^.Node.Information := New^.Node.Information;
  Old^.Node.RemovalPending := False;
end;

function EntryKindOf(Kind: LongWord): TNodeKind;
begin
  case Kind of
    FuseDirectoryTypeRegular: Result := NodeKindFile;
    FuseDirectoryTypeDirectory: Result := NodeKindDirectory;
    FuseDirectoryTypeSymbolicLink: Result := NodeKindSymbolicLink;
    FuseDirectoryTypeFifo: Result := NodeKindFifo;
    FuseDirectoryTypeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

{ fuse_readdir_uncached and parse_dirfile: Cursor.Position is the
  offset the current READDIR asked for, Cursor.Extra how far into its
  reply the listing is. }
function FuseReadDirectoryEntries(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Session: PFuseSession;
  Node: PFuseNode;
  Error: LongInt;
  Dirent: PFuseDirent;
  Rest: LongWord;
  RecordLength: LongWord;
  Name: PChar;
  Index: LongWord;
begin
  Session := SessionOf(Directory);
  Node := FuseNodeOf(Directory);
  Error := OpenNode(Session, Node, False);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  if Node^.DirectoryData = nil then
  begin
    Node^.DirectoryData := AllocateKernelMemory(DirectoryBufferBytes);
    if Node^.DirectoryData = nil then
      Exit(StatusOutOfMemory);
    Node^.DirectoryValid := False;
  end;
  repeat
    if not Node^.DirectoryValid or (Node^.DirectoryOffset <> Cursor.Position) then
    begin
      Node^.DirectoryValid := False;
      Error := FuseReadDirectory(Session, Node^.NodeId, Node^.FileHandle, Cursor.Position, Node^.DirectoryData,
        DirectoryBufferBytes, Node^.DirectoryBytes);
      if Error <> 0 then
        Exit(StatusOfError(Error));
      Node^.DirectoryOffset := Cursor.Position;
      Node^.DirectoryValid := True;
    end;
    if Cursor.Extra + FuseNameOffset > Node^.DirectoryBytes then
      Exit(StatusEndOfDirectory);
    Dirent := PFuseDirent(Node^.DirectoryData + Cursor.Extra);
    Rest := Node^.DirectoryBytes - LongWord(Cursor.Extra);
    if (Dirent^.NameLength = 0) or (Dirent^.NameLength > FuseNameMaximum) then
      Exit(StatusIoError);
    RecordLength := FuseDirentSize(Dirent^.NameLength);
    { A cut entry ends this reply (the next READDIR starts at it). }
    if RecordLength > Rest then
    begin
      if Cursor.Extra = 0 then
        Exit(StatusEndOfDirectory);
      Node^.DirectoryValid := False;
      Cursor.Extra := 0;
      Continue;
    end;
    Name := PChar(Dirent) + FuseNameOffset;
    for Index := 0 to Dirent^.NameLength - 1 do { unsigned-loop: NameLength is not 0 (checked above) }
      if Name[Index] = '/' then
        Exit(StatusIoError);
    if RecordLength >= Rest then
    begin
      { The reply is used up: the next asks at this entry's off. }
      Cursor.Position := Dirent^.Offset;
      Cursor.Extra := 0;
    end
    else
      Cursor.Extra := Cursor.Extra + RecordLength;
    if ((Dirent^.NameLength = 1) and (Name[0] = '.')) or
       ((Dirent^.NameLength = 2) and (Name[0] = '.') and (Name[1] = '.')) then
      Continue;
    if Dirent^.NameLength >= MaximumNameBytes then
      Continue;
    CopyMemory(@Entry.Name[0], Name, Dirent^.NameLength);
    Entry.Name[Dirent^.NameLength] := #0;
    Entry.Kind := EntryKindOf(Dirent^.Kind);
    Entry.NodeNumber := Dirent^.Ino;
    Exit(StatusSuccess);
  until False;
end;

function FuseReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Session: PFuseSession;
  FuseNode: PFuseNode;
  Error: LongInt;
  Chunk: LongWord;
  Done: LongWord;
begin
  BytesRead := 0;
  Session := SessionOf(Node);
  FuseNode := FuseNodeOf(Node);
  Error := OpenNode(Session, FuseNode, False);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  while BytesRead < ByteCount do
  begin
    if ByteCount - BytesRead > FuseReadSize(Session) then
      Chunk := FuseReadSize(Session)
    else
      Chunk := LongWord(ByteCount - BytesRead);
    Error := FuseRead(Session, FuseNode^.NodeId, FuseNode^.FileHandle, Offset + BytesRead,
      PByte(Buffer) + BytesRead, Chunk, FuseNode^.Flags, Done);
    if (Error <> 0) or (Done = 0) then
      Break;
    Inc(BytesRead, Done);
    { A short read is the end of the file. }
    if Done < Chunk then
      Break;
  end;
  if (Error <> 0) and (BytesRead = 0) then
    Exit(StatusOfError(Error));
  Result := StatusSuccess;
end;

function FuseReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
begin
  if Capacity > SymbolicLinkCapacity then
    Capacity := SymbolicLinkCapacity;
  Result := StatusOfError(FuseReadLink(SessionOf(Node), FuseNodeOf(Node)^.NodeId, Target, LongWord(Capacity)));
end;

procedure FuseReleaseVfsNode(Node: PNode);
begin
  FreeNode(FuseVolumeOf(Node^.Volume), FuseNodeOf(Node));
end;

procedure DirectoryChanged(Session: PFuseSession; Directory: PFuseNode);
begin
  Directory^.DirectoryValid := False;
  RefreshNode(Session, Directory);
end;

function FuseCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Session: PFuseSession;
  Parent: PFuseNode;
  Entry: TFuseEntryOut;
  Opened: TFuseOpenOut;
  Error: LongInt;
  Node: PFuseNode;
  HasHandle: Boolean;
  Flags: LongWord;
begin
  Created := nil;
  Session := SessionOf(Directory);
  Parent := FuseNodeOf(Directory);
  HasHandle := False;
  Flags := FuseOpenReadWrite or FuseOpenExclusive or FuseOpenLargeFile;
  case Kind of
    NodeKindFile:
    begin
      { fuse_atomic_open: CREATE; MKNOD (and OPEN later) once the
        server said ENOSYS. }
      Error := FuseCreate(Session, Parent^.NodeId, Name, Flags, FuseModeRegular or $1A4, Entry, Opened);
      if Error = 0 then
        HasHandle := True
      else if Error = FuseErrorNotImplemented then
        Error := FuseMakeNode(Session, Parent^.NodeId, Name, FuseModeRegular or $1A4, 0, Entry);
    end;
    NodeKindDirectory:
      Error := FuseMakeDirectory(Session, Parent^.NodeId, Name, FuseModeDirectory or $1ED, Entry);
    NodeKindSymbolicLink:
      Error := FuseSymbolicLink(Session, Parent^.NodeId, Name, LinkTarget, Entry);
    NodeKindFifo:
      Error := FuseMakeNode(Session, Parent^.NodeId, Name, FuseModeFifo or $1A4, 0, Entry);
    NodeKindSocket:
      Error := FuseMakeNode(Session, Parent^.NodeId, Name, FuseModeSocket or $1ED, 0, Entry);
  else
    Exit(StatusUnsupported);
  end;
  if Error <> 0 then
    Exit(StatusOfError(Error));
  Node := NewNode(Directory^.Volume, Entry);
  if Node = nil then
  begin
    if HasHandle then
      FuseReleaseNode(Session, Entry.NodeId, Opened.FileHandle, Flags, False);
    FuseForgetNode(Session, Entry.NodeId, 1);
    Exit(StatusOutOfMemory);
  end;
  if HasHandle then
  begin
    Node^.Opened := True;
    Node^.FileHandle := Opened.FileHandle;
    Node^.OpenFlags := Opened.OpenFlags;
    Node^.Flags := FuseOpenReadWrite or FuseOpenLargeFile;
  end;
  DirectoryChanged(Session, Parent);
  Created := @Node^.Node;
  Result := StatusSuccess;
end;

function FuseWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Session: PFuseSession;
  FuseNode: PFuseNode;
  Error: LongInt;
  Chunk: LongWord;
  Done: LongWord;
begin
  BytesWritten := 0;
  Session := SessionOf(Node);
  FuseNode := FuseNodeOf(Node);
  Error := OpenNode(Session, FuseNode, True);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  while BytesWritten < ByteCount do
  begin
    if ByteCount - BytesWritten > FuseWriteSize(Session) then
      Chunk := FuseWriteSize(Session)
    else
      Chunk := LongWord(ByteCount - BytesWritten);
    Error := FuseWrite(Session, FuseNode^.NodeId, FuseNode^.FileHandle, Offset + BytesWritten,
      PByte(Buffer) + BytesWritten, Chunk, FuseNode^.Flags, Done);
    if (Error <> 0) or (Done = 0) then
      Break;
    Inc(BytesWritten, Done);
  end;
  { fuse_write_update_attr, then the server's view. }
  if Offset + BytesWritten > Node^.Information.SizeInBytes then
    Node^.Information.SizeInBytes := Offset + BytesWritten;
  if BytesWritten > 0 then
    RefreshNode(Session, FuseNode);
  if (BytesWritten = 0) and (ByteCount > 0) then
  begin
    if Error = 0 then
      Exit(StatusIoError);
    Exit(StatusOfError(Error));
  end;
  Result := StatusSuccess;
end;

function SetNodeAttributes(Node: PFuseNode; var Changes: TFuseSetattrIn): LongInt;
var
  Session: PFuseSession;
  Attributes: TFuseAttrOut;
begin
  Session := SessionOf(@Node^.Node);
  { fuse_do_setattr: FATTR_FH with an open file. }
  if Node^.Opened and (Node^.Node.Information.Kind <> NodeKindDirectory) then
  begin
    Changes.Valid := Changes.Valid or FuseAttributeFileHandle;
    Changes.FileHandle := Node^.FileHandle;
  end;
  Result := FuseSetAttributes(Session, Node^.NodeId, Changes, Attributes);
  if Result <> 0 then
    Exit;
  if ((Attributes.Attr.Mode xor Node^.FullMode) and FuseModeTypeMask) <> 0 then
    Exit(FuseErrorIo);
  DescribeNode(Node, Attributes.Attr);
end;

function FuseSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
var
  Changes: TFuseSetattrIn;
begin
  FillMemory(@Changes, SizeOf(Changes), 0);
  Changes.Valid := FuseAttributeSize;
  Changes.Size := NewSize;
  Result := StatusOfError(SetNodeAttributes(FuseNodeOf(Node), Changes));
end;

function FuseRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Session: PFuseSession;
  Error: LongInt;
begin
  Session := SessionOf(Directory);
  if Node^.Information.Kind = NodeKindDirectory then
    Error := FuseRemoveDirectory(Session, FuseNodeOf(Directory)^.NodeId, Name)
  else
    Error := FuseUnlink(Session, FuseNodeOf(Directory)^.NodeId, Name);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  DirectoryChanged(Session, FuseNodeOf(Directory));
  Result := StatusSuccess;
end;

function FuseRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  { The server keeps the node for its node id until FORGET. }
  Result := FuseRemoveNode(Directory, Name, Node);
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

function FuseFinishRemoval(Node: PNode): TFileSystemStatus;
begin
  Result := StatusSuccess;
end;

function FuseRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
var
  Session: PFuseSession;
  Error: LongInt;
begin
  Session := SessionOf(SourceDirectory);
  Error := FuseRename(Session, FuseNodeOf(SourceDirectory)^.NodeId, SourceName, FuseNodeOf(TargetDirectory)^.NodeId,
    TargetName, 0);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  DirectoryChanged(Session, FuseNodeOf(SourceDirectory));
  if TargetDirectory <> SourceDirectory then
    DirectoryChanged(Session, FuseNodeOf(TargetDirectory));
  RefreshNode(Session, FuseNodeOf(Node));
  Result := StatusSuccess;
end;

function FuseSync(Volume: PVolume): TFileSystemStatus;
begin
  { fuse_sync_fs: FUSE_SYNCFS (writes went through already). }
  Result := StatusOfError(FuseSyncFileSystem(FuseVolumeOf(Volume)^.Session));
end;

function FuseSyncNode(Node: PNode; DataOnly: Boolean; out DeviceFlushed: Boolean): TFileSystemStatus;
var
  Session: PFuseSession;
  FuseNode: PFuseNode;
  Directory: Boolean;
  Error: LongInt;
begin
  DeviceFlushed := True;
  Session := SessionOf(Node);
  FuseNode := FuseNodeOf(Node);
  if not FuseNode^.Opened then
    Exit(StatusSuccess);
  Directory := Node^.Information.Kind = NodeKindDirectory;
  Error := FuseFsync(Session, FuseNode^.NodeId, FuseNode^.FileHandle, DataOnly, Directory);
  Result := StatusOfError(Error);
end;

function FuseSetNodeAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  Request: TFuseSetattrIn;
  FuseNode: PFuseNode;
begin
  FuseNode := FuseNodeOf(Node);
  FillMemory(@Request, SizeOf(Request), 0);
  { iattr_to_fattr. }
  if (Changes.Fields and AttributeChangeMode) <> 0 then
  begin
    Request.Valid := Request.Valid or FuseAttributeMode;
    Request.Mode := (FuseNode^.FullMode and FuseModeTypeMask) or (Changes.Mode and $FFF);
  end;
  if (Changes.Fields and AttributeChangeOwner) <> 0 then
  begin
    Request.Valid := Request.Valid or FuseAttributeUid;
    Request.Uid := Changes.OwnerId;
  end;
  if (Changes.Fields and AttributeChangeGroup) <> 0 then
  begin
    Request.Valid := Request.Valid or FuseAttributeGid;
    Request.Gid := Changes.GroupId;
  end;
  if (Changes.Fields and AttributeChangeAccessTime) <> 0 then
  begin
    Request.Valid := Request.Valid or FuseAttributeAtime;
    if Changes.TimesAreNow then
      Request.Valid := Request.Valid or FuseAttributeAtimeNow
    else
    begin
      Request.Atime := QWord(Changes.AccessTime);
      if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
        Request.AtimeNanoseconds := Changes.AccessNanoseconds;
    end;
  end;
  if (Changes.Fields and AttributeChangeModificationTime) <> 0 then
  begin
    Request.Valid := Request.Valid or FuseAttributeMtime;
    if Changes.TimesAreNow then
      Request.Valid := Request.Valid or FuseAttributeMtimeNow
    else
    begin
      Request.Mtime := QWord(Changes.ModificationTime);
      if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
        Request.MtimeNanoseconds := Changes.ModificationNanoseconds;
    end;
  end;
  if Request.Valid = 0 then
    Exit(StatusSuccess);
  Result := StatusOfError(SetNodeAttributes(FuseNode, Request));
end;

function FuseCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Session: PFuseSession;
  Entry: TFuseEntryOut;
  Error: LongInt;
  FuseNode: PFuseNode;
begin
  Session := SessionOf(Directory);
  FuseNode := FuseNodeOf(Node);
  Error := FuseLink(Session, FuseNode^.NodeId, FuseNodeOf(Directory)^.NodeId, Name, Entry);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  { The link's lookup is the node's own (fuse_link: the same inode). }
  if Entry.NodeId = FuseNode^.NodeId then
  begin
    Inc(FuseNode^.LookupCount);
    DescribeNode(FuseNode, Entry.Attr);
  end
  else
    FuseForgetNode(Session, Entry.NodeId, 1);
  DirectoryChanged(Session, FuseNodeOf(Directory));
  Result := StatusSuccess;
end;

function FuseGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
var
  Status: TFuseKstatfs;
  Error: LongInt;
begin
  FreeBytes := 0;
  Error := FuseStatfs(FuseVolumeOf(Volume)^.Session, FuseRootId, Status);
  if Error <> 0 then
    Exit(StatusOfError(Error));
  { convert_fuse_statfs: blocks of frsize. }
  FreeBytes := Status.AvailableBlocks * Status.FragmentSize;
  Volume^.TotalBytes := Status.Blocks * Status.FragmentSize;
  Result := StatusSuccess;
end;

function FuseGetExtendedAttribute(Node: PNode; Name: PChar; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
var
  Error: LongInt;
begin
  Size := 0;
  if (Name = nil) or (Name^ = #0) then
    Exit(StatusInvalidName);
  Error := FuseGetXattr(SessionOf(Node), FuseNodeOf(Node)^.NodeId, Name, Buffer, Capacity, Size);
  Result := StatusOfError(Error);
end;

function FuseListExtendedAttributes(Node: PNode; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
begin
  Result := StatusOfError(FuseListXattr(SessionOf(Node), FuseNodeOf(Node)^.NodeId, Buffer, Capacity, Size));
end;

{ Value nil and Size 0: REMOVEXATTR. }
function FuseSetExtendedAttribute(Node: PNode; Name: PChar; Value: Pointer; Size: LongWord;
  Flags: LongWord): TFileSystemStatus;
var
  Error: LongInt;
  FuseFlags: LongWord;
begin
  if (Name = nil) or (Name^ = #0) then
    Exit(StatusInvalidName);
  if Value = nil then
    Error := FuseRemoveXattr(SessionOf(Node), FuseNodeOf(Node)^.NodeId, Name)
  else
  begin
    FuseFlags := 0;
    if (Flags and ExtendedAttributeCreate) <> 0 then
      FuseFlags := FuseFlags or FuseXattrCreate;
    if (Flags and ExtendedAttributeReplace) <> 0 then
      FuseFlags := FuseFlags or FuseXattrReplace;
    Error := FuseSetXattr(SessionOf(Node), FuseNodeOf(Node)^.NodeId, Name, Value, Size, FuseFlags);
  end;
  { fuse_setxattr / fuse_removexattr: the ctime moved. }
  if Error = 0 then
    RefreshNode(SessionOf(Node), FuseNodeOf(Node));
  Result := StatusOfError(Error);
end;

{ --- Mounting -------------------------------------------------------------------- }

function FuseRequestCount(Volume: PVolume): QWord;
begin
  Result := 0;
  if (Volume <> nil) and (Volume^.Driver = @Driver) and (FuseVolumeOf(Volume) <> nil) then
    Result := FuseVolumeOf(Volume)^.Session^.RequestCount;
end;

function FuseForgetCount(Volume: PVolume): QWord;
begin
  Result := 0;
  if (Volume <> nil) and (Volume^.Driver = @Driver) and (FuseVolumeOf(Volume) <> nil) then
    Result := FuseVolumeOf(Volume)^.Session^.ForgetCount;
end;

function FuseFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := VirtioFsTypeName;
  Driver.Probe := @FuseProbe;
  Driver.Mount := @FuseMount;
  Driver.Unmount := @FuseUnmount;
  Driver.Lookup := @FuseLookupNode;
  Driver.ReadDirectory := @FuseReadDirectoryEntries;
  Driver.ReadFile := @FuseReadFile;
  Driver.ReadSymbolicLink := @FuseReadSymbolicLink;
  Driver.ReleaseNode := @FuseReleaseVfsNode;
  Driver.CreateNode := @FuseCreateNode;
  Driver.WriteFile := @FuseWriteFile;
  Driver.SetFileSize := @FuseSetFileSize;
  Driver.RemoveNode := @FuseRemoveNode;
  Driver.RenameNode := @FuseRenameNode;
  Driver.Sync := @FuseSync;
  Driver.SyncNode := @FuseSyncNode;
  Driver.SetAttributes := @FuseSetNodeAttributes;
  Driver.CreateHardLink := @FuseCreateHardLink;
  Driver.GetFreeSpace := @FuseGetFreeSpace;
  Driver.RemoveOpenNode := @FuseRemoveOpenNode;
  Driver.FinishRemoval := @FuseFinishRemoval;
  Driver.UpdateCachedNode := @FuseUpdateCachedNode;
  Driver.GetExtendedAttribute := @FuseGetExtendedAttribute;
  Driver.SetExtendedAttribute := @FuseSetExtendedAttribute;
  Driver.ListExtendedAttributes := @FuseListExtendedAttributes;
  Driver.IsVirtual := True;
  Result := @Driver;
end;

function MountVirtioFsVolume(Tag, DriverOptions: PChar; const Options: TMountOptions;
  out Error: LongInt): PVolume;
var
  Request: TFuseMountRequest;
  ChannelError: LongInt;
  Status: TFileSystemStatus;
begin
  Result := nil;
  if (Tag = nil) or (Tag^ = #0) then
  begin
    { "No source specified". }
    Error := FuseErrorInvalid;
    Exit;
  end;
  Error := ParseOptions(DriverOptions);
  if Error <> 0 then
    Exit;
  Request.Channel := ClaimTransportChannel(ChannelKindFuse, Tag, 'virtio', ChannelError);
  if Request.Channel = nil then
  begin
    if ChannelError = FuseErrorBusy then
      Error := FuseErrorBusy
    else
    begin
      DebugBeginMessage;
      DebugWriteTag('virtio-fs');
      DebugWrite('tag <');
      DebugWrite(Tag);
      DebugWriteLine('> not found');
      DebugEndMessage;
      Error := FuseErrorInvalid;
    end;
    Exit;
  end;
  Request.Error := 0;
  Result := MountVirtualVolume(FuseFileSystemDriver, 'virtiofs', Options, @Request, Status);
  if Result = nil then
  begin
    ReleaseTransportChannel(Request.Channel);
    Error := Request.Error;
    if Error = 0 then
      Error := FuseErrorIo;
  end
  else
    Error := 0;
end;

end.
