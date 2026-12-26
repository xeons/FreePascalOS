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
  Paths, open files and file operations.

  Paths are absolute and use '/' as separator. The first component names
  a mounted volume and the rest is resolved by that volume's driver:

    /                       the root: lists the mounted volumes
    /disk1p2                root directory of volume disk1p2
    /disk1p2/docs/readme    a file on it

  "." and ".." are resolved textually before the lookup starts. Symbolic
  links are followed (up to MaximumSymbolicLinkDepth deep); an absolute
  link target is taken relative to the root of the link's own volume,
  or, on a volume mounted at a directory, of the volume at the top of
  its chain of mounts.

  Mount points
    A volume may be mounted on a directory of another (FileSystem.Mounts).
    Resolution recognizes the directory by its node number and goes on
    at the mounted volume's root, moving the operation's lock from one
    volume to the other (never holding two). A symbolic link is resolved
    afresh from the top volume's root with the mount point's path in
    front, so ".." in a link target leads out of a mounted volume as
    the textual ".." of a path does. Operations that work on two names
    at once (rename, hard links) find both volumes first and refuse
    with StatusCrossesVolumes if they differ; a mount point itself
    cannot be removed or renamed (StatusInUse).

  Node cache
    Every node handed out by a driver passes through InternNode, which
    makes sure there is only one node per file (keyed by its NodeNumber)
    and counts references to it. Two opens of the same file therefore see
    each other's writes and size changes. A node is given back to its
    driver when its last reference is released.

  Locking
    Every operation holds the lock of the volume it works on for its whole
    duration, which also protects that volume's node cache.

  An open file is an object of type "File" holding a reference to its node
  and the current position. Closing it gives up its advisory lock, if it
  holds one, and drops the reference.

  Changes
    Every change is reported to the watches (FileSystem.Watches) once it
    worked, with the trail of the folder it happened in (the nodes the
    path went through, FileSystem.NodeTrails). Name changes build a
    trail only while some watch exists; an open file on a writable
    volume always keeps the trail of its node, since a watch made later
    must still hear of its writes. A write is reported in the folder the
    file was opened in, under the name it was opened by.

  Volumes going away
    A volume whose disk was unplugged is marked gone (FileSystem.Volumes):
    every operation on it fails with StatusVolumeGone, except closing.
    Its driver data is given back once the last node besides the root
    is released (FinishGoneVolume).
}
unit FileSystem.Files;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  FileSystem.Types,
  FileSystem.NodeTrails,
  FileSystem.MountViews,
  FileSystem.Watches;

const
  MaximumPathBytes = KernelPathCapacity;
  MaximumSymbolicLinkDepth = 8;
  MaximumNameLengthInBytes = 255;

  { Open flags. }
  OpenForReading = $01;
  OpenForWriting = $02;
  OpenCreate = $04;     { create the file if it does not exist }
  OpenExclusive = $08;  { with OpenCreate: fail if the file exists }
  OpenTruncate = $10;   { discard existing contents }
  OpenAppend = $20;     { every write goes to the end of the file }
  { With OpenForReading: the caller needs execute permission on the file
    instead of read permission, and the kernel reads it on its own
    authority. Only for loading a program the caller may run but not
    read (mode 0711): the open file never reaches the caller, and the
    open call of programs never passes it (Processes.FileCalls). }
  OpenForExecution = $10000;

type
  POpenFile = ^TOpenFile;
  TOpenFile = record
    { nil for the root directory, which lists volumes. }
    Volume: PVolume;
    Node: PNode;
    Flags: LongWord;
    Position: QWord;
    Cursor: TDirectoryCursor;
    { The advisory lock this open file holds (FileSystem.Locks). }
    HeldLock: TFileLockKind;
    { The trail of Node as it was opened (nil on the root and on
      read-only volumes), for reporting its changes. }
    Trail: PSavedTrail;
    { Counted in Volume^.OpenWriters (opened for writing), and in the
      OpenWriters of WriterView's record last crossed. }
    CountsAsWriter: Boolean;
    WriterView: TMountView;
    { The per-mount flags of the view it was opened through
      (FileSystem.MountTable, MountFlag*). }
    MountFlags: LongWord;
  end;

procedure InitializeFileObjects;

const
  { The most hooks of each kind. }
  MaximumFileChangeHooks = 4;
  { A change's Length when everything from its Offset on may have
    changed (the file was resized). }
  FileChangeToEnd = High(QWord);

type
  { Told after the contents of a file changed (written to, resized):
    Length bytes from Offset (Length FileChangeToEnd: the file was
    resized), so copies of it elsewhere (image sections, mapped file
    pages) can be dropped or brought up to date. Called without the
    volume's lock. }
  TFileChangedHook = procedure(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
  { Told just before the contents of a file change, with the volume's
    lock held (so the change waits for it): Length bytes from Offset
    (FileChangeToEnd: everything from Offset on, a resize) are about to
    change, so what must keep the old contents (copy on write mappings
    of the file) reads that range now. The hook may read the file (the
    lock is recursive), nothing else. }
  TFileChangingHook = procedure(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
  { Told right after the contents of a file changed, with the volume's
    lock still held (so nobody reads the file before copies of it are
    brought up to date): the same range as TFileChangedHook. The hook
    may read the file, nothing else. }
  TFileWrittenHook = procedure(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
  { Asked by read() (ReadFromFile, with the volume's lock held) for a
    file whose node has mapped files (TNode.MappedFileCount): copies
    the bytes from Offset on that lie in pages held in memory, up to
    ByteCount (never past the file's end), into Buffer, and says how
    many it copied (Copied, from Offset) and how many bytes after them
    are not in memory (Gap: read those from the file system, then ask
    again). }
  TResidentFileReader = procedure(Volume: PVolume; Node: PNode; Offset: QWord; Buffer: Pointer;
    ByteCount: QWord; out Copied, Gap: QWord);
  { Told before a volume is written back (SyncVolume; nil for every
    volume, SyncAllVolumes), without its lock: pages of its files kept
    elsewhere (shared writable file mappings) are written to the files
    first. }
  TVolumeSyncHook = procedure(Volume: PVolume);
  { Told after a file lost a name (removed, or replaced by a rename onto
    its name), without the volume's lock: what keeps the file open only
    to have it at hand later (the image section cache) lets it go, so a
    file left without names is freed once its last real user closes it,
    as on Unix. The hook may close files. }
  TFileRemovedHook = procedure(Volume: PVolume; NodeNumber: QWord);
  { Told before one file is written back (SyncFile), without the
    volume's lock: its pages kept elsewhere (shared writable mappings)
    are written to it first. }
  TFileSyncHook = procedure(Volume: PVolume; NodeNumber: QWord);

procedure AddFileSyncHook(Hook: TFileSyncHook);
procedure AddFileChangedHook(Hook: TFileChangedHook);
procedure AddFileChangingHook(Hook: TFileChangingHook);
procedure AddFileWrittenHook(Hook: TFileWrittenHook);
procedure AddFileRemovedHook(Hook: TFileRemovedHook);
procedure AddVolumeSyncHook(Hook: TVolumeSyncHook);
procedure SetResidentFileReader(Reader: TResidentFileReader);

{ Called by the volume manager after a successful mount. }
procedure RegisterRootNode(Volume: PVolume);

function OpenFile(Path: PChar; Flags: LongWord; out OpenedFile: POpenFile): TFileSystemStatus;
{ Opens for reading only. }
function OpenPath(Path: PChar; out OpenedFile: POpenFile): TFileSystemStatus;
procedure CloseFile(OpenedFile: POpenFile);

function ReadFromFile(OpenedFile: POpenFile; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
{ pread and pwrite: like ReadFromFile and WriteToFile at Offset, the
  file's position left alone (an appending open file writes at Offset
  too). Each runs under the volume's lock, so it is atomic towards the
  other calls on the file. }
function ReadFromFileAtPosition(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
function WriteToFileAtPosition(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
{ fsync: the file's pages in shared writable mappings are written to it
  (TFileSyncHook), then the block cache writes back the lines the
  file's changes dirtied (tagged with it, see BeginNodeChange) and those
  shared with other changes, and flushes the disk. Other files' dirty
  blocks stay for the background writer. DataOnly (fdatasync) does the
  same at present. }
function SyncFile(OpenedFile: POpenFile; DataOnly: Boolean): TFileSystemStatus;
{ Reads at Offset what the file system holds (never from mapped file
  pages, see TResidentFileReader), leaving the file's position alone
  (several readers of one open file: mapped file pages). }
function ReadFromFileAt(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
{ A new open file for reading of the same file as OpenedFile, with a
  position, lock and trail of its own (what keeps a mapped file
  readable after the program closed its handle). }
function DuplicateOpenFileForReading(OpenedFile: POpenFile; out Copy: POpenFile): TFileSystemStatus;
{ The same for reading and writing; OpenedFile must be open for writing
  (what writes a shared writable mapping's pages back after the program
  closed its handle). StatusReadOnly otherwise. }
function DuplicateOpenFileForWriting(OpenedFile: POpenFile; out Copy: POpenFile): TFileSystemStatus;
{ Writes at Offset, leaving the file's position alone, only what lies
  before the file's end: never makes the file longer (writing back
  mapped pages of a file that may have been cut short meanwhile). }
function WriteToFileWithinSize(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
{ Counts a mapped file more (Delta 1) or less (-1) on the node of
  OpenedFile (TNode.MappedFileCount). }
procedure ChangeMappedFileCount(OpenedFile: POpenFile; Delta: LongInt);
function WriteToFile(OpenedFile: POpenFile; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
function ChangeFileSize(OpenedFile: POpenFile; NewSize: QWord): TFileSystemStatus;
procedure SetFilePosition(OpenedFile: POpenFile; Position: QWord);
function GetFilePosition(OpenedFile: POpenFile): QWord;

function ReadDirectoryEntry(OpenedFile: POpenFile; out Entry: TDirectoryEntry): TFileSystemStatus;

function GetFileInformation(OpenedFile: POpenFile; out Information: TNodeInformation): TFileSystemStatus;
{ True once the file OpenedFile is open on has lost its last name (it
  is freed when its last open file closes). }
function FileWasRemoved(OpenedFile: POpenFile): Boolean;
function GetPathInformation(Path: PChar; out Information: TNodeInformation): TFileSystemStatus;
{ Like GetPathInformation, but describes a final symbolic link itself. }
function GetLinkInformation(Path: PChar; out Information: TNodeInformation): TFileSystemStatus;
{ GetPathInformation or GetLinkInformation. }
function DescribePath(Path: PChar; FollowFinalLink: Boolean;
  out Information: TNodeInformation): TFileSystemStatus;
{ Copies the target of the symbolic link at Path (not followed). }
function ReadSymbolicLinkTarget(Path: PChar; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;

function CreateDirectory(Path: PChar): TFileSystemStatus;
function CreateSymbolicLink(Path: PChar; Target: PChar): TFileSystemStatus;
{ Creates a named pipe. }
function CreateFifo(Path: PChar): TFileSystemStatus;
{ Creates the node a local socket is bound to (FAT and exFAT have
  none: StatusUnsupported). }
function CreateSocketNode(Path: PChar): TFileSystemStatus;
{ Removes a file, symbolic link or empty directory. }
function RemovePath(Path: PChar): TFileSystemStatus;
{ Moves or renames within one volume (StatusCrossesVolumes otherwise). }
function RenamePath(SourcePath: PChar; TargetPath: PChar): TFileSystemStatus;

{ Writes summary information of every writable volume to disk. }
{ Changes permissions, owner, group or times, if the caller may
  (FileSystem.Security.MayChangeAttributes, asked about the node changed
  with the volume's lock held). FollowLinks selects whether a final
  symbolic link is changed or what it points to. }
function SetPathAttributes(Path: PChar; FollowLinks: Boolean;
  const Changes: TAttributeChanges): TFileSystemStatus;
{ The same for the node of an open file. }
function SetFileAttributes(OpenedFile: POpenFile; const Changes: TAttributeChanges): TFileSystemStatus;

{ Extended attributes of the node at Path (FollowLinks: of what a final
  symbolic link points at), through the driver's routines (see
  TFileSystemDriver.GetExtendedAttribute): StatusUnsupported where the
  driver has none. For the kernel's own callers: no permission is
  checked here. }
function GetPathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar; Buffer: Pointer;
  Capacity: LongWord; out Size: LongWord): TFileSystemStatus;
function ListPathExtendedAttributes(Path: PChar; FollowLinks: Boolean; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
function SetPathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar; Value: Pointer;
  Size: LongWord; Flags: LongWord): TFileSystemStatus;
function RemovePathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar): TFileSystemStatus;

{ Gives the file at ExistingPath the further name NewPath (same volume). }
function CreateHardLink(ExistingPath: PChar; NewPath: PChar): TFileSystemStatus;

{ False if the volume's driver cannot tell. }
function GetVolumeFreeSpace(Volume: PVolume; out FreeBytes: QWord): Boolean;

{ Makes a watch (FileSystem.Watches) on the folder or file at Path ("/"
  is the list of volumes), for a caller who may read it. Flags are Abi
  Watch* flags. }
function WatchPath(Path: PChar; Flags: LongWord; out Watch: PWatch): TFileSystemStatus;
{ The same for a watch group (FileSystem.WatchGroups): adds a member
  watching Path for the GroupWatch* events of Mask, or changes the mask
  of the one watching it already; Descriptor is its watch descriptor.
  GroupWatchDontFollow leaves a final symbolic link alone,
  GroupWatchOnlyDirectory refuses anything but a folder. }
function WatchPathForGroup(Path: PChar; Group: Pointer; Mask: LongWord; out Descriptor: LongInt): TFileSystemStatus;

{ Marks Volume gone (FileSystem.Volumes takes it off its list first):
  waits for the operation running on it, fails every later one, and
  gives its driver data back as soon as no node of it is in use. }
procedure MarkVolumeGone(Volume: PVolume);
{ Unmounting: in one hold of the volume's lock, checks that the volume is
  idle (see VolumeIsBusy; WasBusy says whether it was), refusing with
  StatusInUse unless Force, writes it back and marks it gone - so nothing
  can be opened between the check and the end. StatusVolumeGone if it
  went away already. }
function RetireVolume(Volume: PVolume; Force: Boolean; out WasBusy: Boolean): TFileSystemStatus;
{ A lazy unmount (FileSystem.Mounts took the volume's mounts away and
  off the list): retires the volume now if it is idle (True), else marks
  it to be retired, as RetireVolume does, when its last node in use is
  let go (its open files and folders go on working until then). }
function RetireVolumeWhenIdle(Volume: PVolume): Boolean;

procedure SyncAllVolumes;

{ --- For the mount table (FileSystem.Mounts) and the system calls --- }

{ Resolves Path (following links, crossing mount points) and returns the
  volume it ends on, the view of it the path came through (a bind
  mount's, or the volume's own) and its path there from the view's
  root, normalized ("/a/b"; "" for the root). No lock is held on
  return. }
function LocatePath(Path: PChar; FollowFinalLink: Boolean; out Volume: PVolume; out View: TMountView;
  RelativePath: PChar; Capacity: PtrUInt): TFileSystemStatus;
{ The directory at Path, for mounting on it: its volume, the view the
  path came through, its node (one reference for the caller, to give
  back with ReleaseNodeOfVolume) and its trail from the volume's root
  (refused at the root of a view: StatusInUse). }
function ResolveDirectoryForMount(Path: PChar; out Volume: PVolume; out View: TMountView; out Node: PNode;
  Trail: PNodeTrail): TFileSystemStatus;
{ The node at Path, for a bind mount of it or unmounting at it: its
  volume, the view, the node (one reference for the caller) and its
  trail from the volume's root. }
function ResolveNodeForMount(Path: PChar; out Volume: PVolume; out View: TMountView; out Node: PNode;
  Trail: PNodeTrail): TFileSystemStatus;
procedure ReleaseNodeOfVolume(Volume: PVolume; Node: PNode);
{ True while a node of Volume besides its root is in use, or its root
  is open. }
function VolumeIsBusy(Volume: PVolume): Boolean;
{ Writes what the driver keeps in memory to the disk and flushes it. }
function SyncVolume(Volume: PVolume): TFileSystemStatus;
{ Gives every node of a volume without owners in the node cache the
  owner and mode of its mount options again (they changed). Volume
  lock held. }
procedure RemapOwnerlessNodes(Volume: PVolume);

implementation

uses
  FileSystem.RecordLocks,
  Runtime.Memory,
  Runtime.Text,
  Runtime.LinkedList,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Objects.Manager,

  Io.BlockCache,
  FileSystem.Discards,
  FileSystem.Volumes,
  FileSystem.Mounts,
  FileSystem.Security,
  FileSystem.Locks,
  FileSystem.WatchGroups,
  FileSystem.MountTable;

const
  MaximumComponents = 128;

type
  { A path split into components. The component texts point into Text,
    where the separators have been replaced by terminators. }
  TSplitPath = record
    Text: array[0..MaximumPathBytes - 1] of Char;
    Components: array[0..MaximumComponents - 1] of PChar;
    ComponentCount: Integer;
  end;
  PSplitPath = ^TSplitPath;

  { A resolved "parent directory plus final name", used by operations
    that create or remove names. }
  TParentAndName = record
    Volume: PVolume;
    Parent: PNode;
    { The trail of Parent, when the change is to be reported. }
    Trail: PNodeTrail;
    Name: array[0..MaximumNameLengthInBytes] of Char;
  end;
  PParentAndName = ^TParentAndName;

var
  FileObjectType: TObjectType;

{ --- Node cache ------------------------------------------------------ }

function NodeFromCacheLink(Entry: PListEntry): PNode;
begin
  Result := PNode(Runtime.LinkedList.ContainingRecord(Entry, FieldOffset(PNode(nil)^.CacheLink)));
end;

{ Returns the cached node for Fresh's file if there is one (releasing
  Fresh), otherwise enters Fresh into the cache. Either way the caller
  owns one reference to the result. }
function InternNode(Volume: PVolume; Fresh: PNode): PNode;
var
  Entry: PListEntry;
  Cached: PNode;
begin
  Entry := Volume^.NodeCache.Next;
  while Entry <> @Volume^.NodeCache do
  begin
    Cached := NodeFromCacheLink(Entry);
    if Cached^.Information.NodeNumber = Fresh^.Information.NodeNumber then
    begin
      if Assigned(Volume^.Driver^.UpdateCachedNode) then
        Volume^.Driver^.UpdateCachedNode(Cached, Fresh);
      Volume^.Driver^.ReleaseNode(Fresh);
      Inc(Cached^.ReferenceCount);
      Exit(Cached);
    end;
    Entry := Entry^.Next;
  end;

  Fresh^.ReferenceCount := 1;
  MapOwnerlessNode(Fresh, True);
  InsertAtTail(Volume^.NodeCache, @Fresh^.CacheLink);
  Inc(Volume^.NodesInUse);
  Result := Fresh;
end;

procedure ReferenceNode(Node: PNode);
begin
  Inc(Node^.ReferenceCount);
end;

{ Gives a gone volume's driver data back once no node besides the root
  is in use any more, and the root itself is not open (its only
  reference is the volume's own). Volume lock held. }
procedure FinishGoneVolume(Volume: PVolume);
begin
  if not Volume^.IsGone or Volume^.IsUnmounted or (Volume^.NodesInUse > 0) or
     (Volume^.RootNode^.ReferenceCount > 1) then
    Exit;
  RemoveListEntry(@Volume^.RootNode^.CacheLink);
  if Assigned(Volume^.Driver^.Unmount) then
    Volume^.Driver^.Unmount(Volume);
  { Its batch of freed ranges goes with the driver data (the record
    itself stays, see TVolume.IsGone). }
  DetachVolumeDiscards(Volume);
  Volume^.IsUnmounted := True;
end;

function VolumeIsBusyLocked(Volume: PVolume): Boolean; forward;
procedure RetireIdleVolumeLocked(Volume: PVolume); forward;

{ A volume unmounted lazily goes once nothing of it is in use. Volume
  lock held. }
procedure FinishLazyUnmount(Volume: PVolume);
begin
  if Volume^.RetiresWhenIdle and not Volume^.IsGone and not VolumeIsBusyLocked(Volume) then
    RetireIdleVolumeLocked(Volume);
end;

{ Called with the volume lock held. A node removed while it was open
  gives its storage back with its last reference. }
procedure ReleaseNodeReference(Volume: PVolume; Node: PNode);
begin
  if Node = nil then
    Exit;
  if Node = Volume^.RootNode then
  begin
    { The volume keeps the root's last reference; the driver frees the
      root when the volume is unmounted. Once a gone volume's root is no
      longer open, that may happen now. }
    if Node^.ReferenceCount > 1 then
      Dec(Node^.ReferenceCount);
    FinishLazyUnmount(Volume);
    FinishGoneVolume(Volume);
    Exit;
  end;
  Dec(Node^.ReferenceCount);
  if Node^.ReferenceCount <= 0 then
  begin
    RemoveListEntry(@Node^.CacheLink);
    { On a volume that became read-only meanwhile the storage stays
      allocated (ext keeps it on its orphan list, freed when mounted). }
    if Node^.RemovalPending and not Volume^.IsReadOnly then
      Volume^.Driver^.FinishRemoval(Node);
    Volume^.Driver^.ReleaseNode(Node);
    Dec(Volume^.NodesInUse);
    FinishLazyUnmount(Volume);
    FinishGoneVolume(Volume);
  end;
end;

{ Takes the volume's lock for an operation, unless the volume is gone. }
function LockVolume(Volume: PVolume): TFileSystemStatus;
begin
  AcquireMutex(Volume^.Lock);
  if Volume^.IsGone then
  begin
    ReleaseMutex(Volume^.Lock);
    Exit(StatusVolumeGone);
  end;
  Result := StatusSuccess;
end;

{ Takes a node that lost its last name out of the cache, so that a new
  file that gets the same node number is not mixed up with it. }
procedure ForgetRemovedNode(Node: PNode);
begin
  RemoveListEntry(@Node^.CacheLink);
  InitializeListHead(Node^.CacheLink);
end;

procedure RegisterRootNode(Volume: PVolume);
begin
  { The volume itself keeps this reference for as long as it is mounted. }
  Volume^.RootNode^.ReferenceCount := 1;
  MapOwnerlessNode(Volume^.RootNode, True);
  InsertAtTail(Volume^.NodeCache, @Volume^.RootNode^.CacheLink);
end;

{ Moves an operation's lock from Volume to Next when a path leads from
  one to the other (no two volume locks are ever held at once). On
  return Next's lock is held and Volume is Next, also when it fails
  because Next went away. Without Crossing, leaving Volume is refused
  (StatusCrossesVolumes, Volume's lock still held). }
function SwitchVolume(var Volume: PVolume; Next: PVolume; Crossing: Boolean): TFileSystemStatus;
begin
  if Next <> Volume then
  begin
    if not Crossing then
      Exit(StatusCrossesVolumes);
    ReleaseMutex(Volume^.Lock);
    AcquireMutex(Next^.Lock);
    Volume := Next;
  end;
  if Volume^.IsGone then
    Exit(StatusVolumeGone);
  Result := StatusSuccess;
end;

{ True if something is mounted on Node as View shows it (Crossing then
  tells what). Volume lock held. }
function MountCrossingOn(Volume: PVolume; const View: TMountView; Node: PNode;
  out MountCrossing: TMountCrossing): Boolean;
begin
  Result := False;
  MountCrossing.MountRecord := nil;
  if (Volume^.MountsOnVolume = 0) or (Node^.Information.Kind <> NodeKindDirectory) then
    Exit;
  Result := FindMountCrossing(Volume, View, Node^.Information.NodeNumber, MountCrossing);
end;

function LookupAndIntern(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Fresh: PNode;
begin
  Found := nil;
  Result := Directory^.Volume^.Driver^.Lookup(Directory, Name, Fresh);
  if Result = StatusSuccess then
    Found := InternNode(Directory^.Volume, Fresh);
end;

{ --- Path splitting -------------------------------------------------- }

{ Splits Path at '/' and resolves "." and ".." textually. Leading '/'
  characters are ignored, so the result is always relative to some root. }
function SplitPath(Path: PChar; Split: PSplitPath): TFileSystemStatus;
var
  Position: PtrUInt;
  ComponentStart: PChar;
begin
  if TextLength(Path) >= MaximumPathBytes then
    Exit(StatusNameTooLong);
  CopyText(@Split^.Text[0], Path, MaximumPathBytes);
  Split^.ComponentCount := 0;

  Position := 0;
  while Split^.Text[Position] <> #0 do
  begin
    while Split^.Text[Position] = '/' do
    begin
      Split^.Text[Position] := #0;
      Inc(Position);
    end;
    if Split^.Text[Position] = #0 then
      Break;

    ComponentStart := @Split^.Text[Position];
    while (Split^.Text[Position] <> '/') and (Split^.Text[Position] <> #0) do
      Inc(Position);
    if Split^.Text[Position] = '/' then
    begin
      Split^.Text[Position] := #0;
      Inc(Position);
    end;

    if TextIsEqual(ComponentStart, '.') then
      Continue;
    if TextIsEqual(ComponentStart, '..') then
    begin
      if Split^.ComponentCount > 0 then
        Dec(Split^.ComponentCount);
      Continue;
    end;

    if Split^.ComponentCount >= MaximumComponents then
      Exit(StatusNameTooLong);
    Split^.Components[Split^.ComponentCount] := ComponentStart;
    Inc(Split^.ComponentCount);
  end;
  Result := StatusSuccess;
end;

procedure AppendComponent(Destination: PChar; Component: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  if Length + 1 < MaximumPathBytes then
  begin
    Destination[Length] := '/';
    Destination[Length + 1] := #0;
  end;
  Length := TextLength(Destination);
  CopyText(Destination + Length, Component, MaximumPathBytes - Length);
end;

{ --- Resolution within a volume (volume lock held) -------------------- }

function ResolveInVolume(var Volume: PVolume; var View: TMountView; RelativePath: PChar; FollowFinalLink: Boolean;
  Depth: Integer; Trail: PNodeTrail; Crossing: Boolean; out Found: PNode): TFileSystemStatus; forward;

{ Builds the path that results from replacing component LinkIndex of
  Split by the target of LinkNode (whose reference this gives back;
  the components from FirstIndex on are those on Volume),
  and resolves it from the root of the volume at the top of Volume's
  chain of mounts: a relative target with Volume's own mount point path
  in front, so ".." may lead out of a mounted volume. }
function FollowLink(var Volume: PVolume; var View: TMountView; LinkNode: PNode; Split: PSplitPath; FirstIndex, LinkIndex: Integer;
  FollowFinalLink: Boolean; Depth: Integer; Trail: PNodeTrail; Crossing: Boolean;
  out Found: PNode): TFileSystemStatus;
var
  Target: PChar;
  NewPath: PChar;
  ComponentIndex: Integer;
  TopVolume: PVolume;
begin
  Found := nil;
  Target := nil;
  NewPath := nil;
  if Depth >= MaximumSymbolicLinkDepth then
    Result := StatusTooManyLinks
  else if not Assigned(Volume^.Driver^.ReadSymbolicLink) then
    Result := StatusUnsupported
  else
  begin
    Target := PChar(AllocateKernelMemory(MaximumPathBytes));
    NewPath := PChar(AllocateKernelMemory(MaximumPathBytes));
    if (Target = nil) or (NewPath = nil) then
      Result := StatusOutOfMemory
    else
      Result := Volume^.Driver^.ReadSymbolicLink(LinkNode, Target, MaximumPathBytes);
  end;
  ReleaseNodeReference(Volume, LinkNode);

  if Result = StatusSuccess then
  begin
    { The root of the view Volume is seen through, from the top. }
    if not ViewRootPath(Volume, View.Mount, TopVolume, NewPath, MaximumPathBytes) then
      Result := StatusNameTooLong;
  end;
  if Result = StatusSuccess then
  begin
    { A relative target is resolved from the directory holding the link. }
    if Target[0] = '/' then
      NewPath[0] := #0
    else
    begin
      for ComponentIndex := FirstIndex to LinkIndex - 1 do
        AppendComponent(NewPath, Split^.Components[ComponentIndex]);
    end;
    AppendComponent(NewPath, Target);
    for ComponentIndex := LinkIndex + 1 to Split^.ComponentCount - 1 do
      AppendComponent(NewPath, Split^.Components[ComponentIndex]);

    { The path is resolved afresh from the root (of a volume mounted
      nowhere: its own view), and so is the trail. }
    Result := SwitchVolume(Volume, TopVolume, Crossing);
    if Result = StatusSuccess then
    begin
      View := OwnView;
      Result := ResolveInVolume(Volume, View, NewPath, FollowFinalLink, Depth + 1, Trail, Crossing, Found);
    end;
  end;

  FreeKernelMemory(Target);
  FreeKernelMemory(NewPath);
end;

{ Resolves RelativePath from the root of View (the volume's root, or a
  bind mount's folder), going on into what is mounted on directories it
  passes (Volume and View then name the volume and view Found is in;
  that volume's lock is held instead, see SwitchVolume). Trail (if not
  nil) receives the nodes passed through on that volume from its root,
  ending with Found. }
function ResolveInVolume(var Volume: PVolume; var View: TMountView; RelativePath: PChar; FollowFinalLink: Boolean;
  Depth: Integer; Trail: PNodeTrail; Crossing: Boolean; out Found: PNode): TFileSystemStatus;
var
  Split: PSplitPath;
  Node: PNode;
  NextNode: PNode;
  MountCrossing: TMountCrossing;
  ComponentIndex: Integer;
  { The first component looked up on Volume (after a mount point). }
  FirstIndex: Integer;
  IsFinalComponent: Boolean;
  StackDepth: Integer;
begin
  Found := nil;
  Split := PSplitPath(AllocateKernelMemory(SizeOf(TSplitPath)));
  if Split = nil then
    Exit(StatusOutOfMemory);

  Result := SplitPath(RelativePath, Split);
  Node := StartAtView(Volume, View, Trail);
  if Node = nil then
  begin
    { The bind mount the path was found through is gone. }
    FreeKernelMemory(Split);
    Exit(StatusVolumeGone);
  end;
  ComponentIndex := 0;
  FirstIndex := 0;

  while (Result = StatusSuccess) and (ComponentIndex < Split^.ComponentCount) do
  begin
    if Node^.Information.Kind <> NodeKindDirectory then
    begin
      Result := StatusNotADirectory;
      Break;
    end;
    if not MayAccess(Node^.Information, AccessExecute) then
    begin
      Result := StatusAccessDenied;
      Break;
    end;

    Result := LookupAndIntern(Node, Split^.Components[ComponentIndex], NextNode);
    ReleaseNodeReference(Volume, Node);
    Node := nil;
    if Result <> StatusSuccess then
      Break;

    IsFinalComponent := ComponentIndex = Split^.ComponentCount - 1;
    if (NextNode^.Information.Kind = NodeKindSymbolicLink) and
       ((not IsFinalComponent) or FollowFinalLink) then
    begin
      Result := FollowLink(Volume, View, NextNode, Split, FirstIndex, ComponentIndex, FollowFinalLink, Depth,
        Trail, Crossing, Node);
      FreeKernelMemory(Split);
      if Result = StatusSuccess then
        Found := Node;
      Exit;
    end;

    Node := NextNode;
    Inc(ComponentIndex);
    if MountCrossingOn(Volume, View, Node, MountCrossing) then
    begin
      { A mount point: go on at the root of what is mounted there (a
        volume's root, or a bind mount's folder). }
      if not Crossing then
      begin
        Result := StatusCrossesVolumes;
        Break;
      end;
      { A mount stacked on the root entered covers it in turn. }
      StackDepth := 0;
      repeat
        ReleaseNodeReference(Volume, Node);
        Node := nil;
        Result := SwitchVolume(Volume, MountCrossing.Child, True);
        if Result <> StatusSuccess then
          Break;
        Node := EnterCrossing(MountCrossing, Trail, View);
        if Node = nil then
        begin
          Result := StatusVolumeGone; { unmounted meanwhile }
          Break;
        end;
        Inc(StackDepth);
        if StackDepth > MaximumMounts then
        begin
          Result := StatusTooManyLinks;
          Break;
        end;
      until not MountCrossingOn(Volume, View, Node, MountCrossing);
      if Result <> StatusSuccess then
        Break;
      FirstIndex := ComponentIndex;
      Continue;
    end;
    if Trail <> nil then
      ExtendTrail(Trail, Node^.Information.NodeNumber, Split^.Components[ComponentIndex - 1]);
  end;

  FreeKernelMemory(Split);
  if Result = StatusSuccess then
    Found := Node
  else
    ReleaseNodeReference(Volume, Node);
end;

{ ResolveInVolume from the root of Volume's own view (a path from the
  list of volumes, /NAME/...). }
function ResolveFromVolumeRoot(var Volume: PVolume; RelativePath: PChar; FollowFinalLink: Boolean;
  Trail: PNodeTrail; out Found: PNode): TFileSystemStatus;
var
  View: TMountView;
begin
  View := OwnView;
  Result := ResolveInVolume(Volume, View, RelativePath, FollowFinalLink, 0, Trail, True, Found);
end;

{ ResolveFromVolumeRoot, telling the view Found is seen in too. }
function ResolveFromVolumeRootInView(var Volume: PVolume; out View: TMountView; RelativePath: PChar;
  FollowFinalLink: Boolean; Trail: PNodeTrail; out Found: PNode): TFileSystemStatus;
begin
  View := OwnView;
  Result := ResolveInVolume(Volume, View, RelativePath, FollowFinalLink, 0, Trail, True, Found);
end;

{ Nothing seen through View on Volume may change. }
function IsReadOnlyThrough(Volume: PVolume; const View: TMountView): Boolean;
begin
  Result := Volume^.IsReadOnly or ViewIsReadOnly(View);
end;

{ Splits off the volume name (the first component) of an absolute path.
  Volume is nil for the root itself. RemainingPath points into Path. }
function SelectVolume(Path: PChar; out Volume: PVolume; out RemainingPath: PChar): TFileSystemStatus;
var
  VolumeName: array[0..VolumeNameLength - 1] of Char;
  NameLength: PtrUInt;
begin
  Volume := nil;
  RemainingPath := nil;
  if (Path = nil) or (Path^ <> '/') then
    Exit(StatusInvalidPath);

  while Path^ = '/' do
    Inc(Path);
  if Path^ = #0 then
    Exit(StatusSuccess);

  NameLength := 0;
  while (Path[NameLength] <> '/') and (Path[NameLength] <> #0) do
  begin
    if NameLength + 1 >= VolumeNameLength then
      Exit(StatusNotFound);
    VolumeName[NameLength] := Path[NameLength];
    Inc(NameLength);
  end;
  VolumeName[NameLength] := #0;

  Volume := FindVolumeByName(@VolumeName[0]);
  if Volume = nil then
    Exit(StatusNotFound);
  RemainingPath := Path + NameLength;
  Result := StatusSuccess;
end;

function NameIsValid(Name: PChar): Boolean;
var
  Length: PtrUInt;
begin
  Length := TextLength(Name);
  Result := (Length > 0) and (Length <= MaximumNameLengthInBytes) and
    not TextIsEqual(Name, '.') and not TextIsEqual(Name, '..');
end;

{ Changing the names in a directory needs write and search permission. }
function MayChangeDirectory(Directory: PNode): Boolean;
begin
  Result := MayAccess(Directory^.Information, AccessWrite or AccessExecute);
end;

{ Resolves everything but the last component of RemainingPath (with the
  volume lock held; Volume becomes the volume the parent is on, see
  ResolveInVolume). The last component becomes Target^.Name. }
function ResolveParent(var Volume: PVolume; var View: TMountView; RemainingPath: PChar; Target: PParentAndName;
  Crossing: Boolean): TFileSystemStatus;
var
  Split: PSplitPath;
  ParentPath: array[0..MaximumPathBytes - 1] of Char;
  ComponentIndex: Integer;
begin
  Target^.Volume := Volume;
  Target^.Parent := nil;
  Split := PSplitPath(AllocateKernelMemory(SizeOf(TSplitPath)));
  if Split = nil then
    Exit(StatusOutOfMemory);

  Result := SplitPath(RemainingPath, Split);
  if (Result = StatusSuccess) and (Split^.ComponentCount = 0) then
    Result := StatusInvalidPath; { a volume root has no parent }

  if Result = StatusSuccess then
  begin
    ParentPath[0] := #0;
    for ComponentIndex := 0 to Split^.ComponentCount - 2 do
      AppendComponent(@ParentPath[0], Split^.Components[ComponentIndex]);

    if TextLength(Split^.Components[Split^.ComponentCount - 1]) > MaximumNameLengthInBytes then
      Result := StatusNameTooLong
    else
    begin
      CopyText(@Target^.Name[0], Split^.Components[Split^.ComponentCount - 1],
        MaximumNameLengthInBytes + 1);
      if not NameIsValid(@Target^.Name[0]) then
        Result := StatusInvalidName;
    end;
  end;
  FreeKernelMemory(Split);

  if Result <> StatusSuccess then
    Exit;

  Result := ResolveInVolume(Volume, View, @ParentPath[0], True, 0, Target^.Trail, Crossing, Target^.Parent);
  Target^.Volume := Volume;
  if (Result = StatusSuccess) and (Target^.Parent^.Information.Kind <> NodeKindDirectory) then
  begin
    ReleaseNodeReference(Volume, Target^.Parent);
    Target^.Parent := nil;
    Result := StatusNotADirectory;
  end;
  { Looking the name up searches the parent. }
  if (Result = StatusSuccess) and not MayAccess(Target^.Parent^.Information, AccessExecute) then
  begin
    ReleaseNodeReference(Volume, Target^.Parent);
    Target^.Parent := nil;
    Result := StatusAccessDenied;
  end;
end;

{ --- Open files ------------------------------------------------------ }

procedure DeleteOpenFile(ObjectBody: Pointer);
var
  OpenedFile: POpenFile;
  Volume: PVolume;
begin
  OpenedFile := POpenFile(ObjectBody);
  UnlockOpenFile(OpenedFile);
  Volume := OpenedFile^.Volume;
  if Volume <> nil then
  begin
    { Also on a volume that is gone: the node must be given back. }
    AcquireMutex(Volume^.Lock);
    if OpenedFile^.CountsAsWriter then
    begin
      Dec(Volume^.OpenWriters);
      UncountWriterThrough(OpenedFile^.WriterView);
    end;
    ReleaseNodeReference(Volume, OpenedFile^.Node);
    ReleaseMutex(Volume^.Lock);
  end;
  FreeKernelMemory(OpenedFile^.Trail);
end;

{ --- Reporting changes ------------------------------------------------- }

function IsDirectoryNode(Node: PNode): Boolean;
begin
  Result := Node^.Information.Kind = NodeKindDirectory;
end;

{ A change to the name Target^.Name in Target^.Parent, about Node. }
procedure ReportNameChange(Target: PParentAndName; Kind: Word; Node: PNode);
var
  Report: TChangeReport;
begin
  if Target^.Trail = nil then
    Exit;
  ZeroMemory(@Report, SizeOf(Report));
  Report.Volume := Target^.Volume;
  Report.Kind := Kind;
  Report.IsDirectory := IsDirectoryNode(Node);
  Report.ParentTrail := Target^.Trail;
  Report.Name := @Target^.Name[0];
  Report.NodeNumber := Node^.Information.NodeNumber;
  ReportChange(Report);
end;

{ A change to Node itself, whose trail (ending with Node) is Trail; the
  trail is shortened to its folder's on the way. }
procedure ReportNodeChange(Volume: PVolume; Trail: PNodeTrail; Kind: Word; Node: PNode);
var
  Report: TChangeReport;
  Name: array[0..MaximumNameLengthInBytes] of Char;
begin
  ZeroMemory(@Report, SizeOf(Report));
  CopyLastTrailName(Trail, @Name[0], SizeOf(Name));
  ShortenTrail(Trail);
  Report.Volume := Volume;
  Report.Kind := Kind;
  Report.IsDirectory := IsDirectoryNode(Node);
  Report.ParentTrail := Trail;
  Report.Name := @Name[0];
  Report.NodeNumber := Node^.Information.NodeNumber;
  ReportChange(Report);
end;

{ A change to the node of an open file, reported with the trail it was
  opened by. }
procedure ReportOpenFileChange(OpenedFile: POpenFile; Kind: Word);
var
  Trail: PNodeTrail;
begin
  if (OpenedFile^.Trail = nil) or not WatchesExist then
    Exit;
  Trail := AllocateTrail;
  if Trail = nil then
    Exit;
  RestoreTrail(OpenedFile^.Trail, Trail);
  ReportNodeChange(OpenedFile^.Volume, Trail, Kind, OpenedFile^.Node);
  FreeTrail(Trail);
end;

{ A trail for a name change, while watches exist (volume lock held, so
  no watch on the volume can be made meanwhile) or mounts do (a rename
  above a mount point rewrites its trail, FollowRenameInMounts); nil
  otherwise or if memory ran out (then the change is not reported). }
function TrailForReporting: PNodeTrail;
begin
  Result := nil;
  if WatchesExist or MountTrailsExist then
    Result := AllocateTrail;
end;

procedure InitializeFileObjects;
begin
  RegisterObjectType(FileObjectType, 'File', SizeOf(TOpenFile), @DeleteOpenFile);
  InitializeFileLocks;
  InitializeRecordLocks;
end;

function WantsWriteAccess(Flags: LongWord): Boolean;
begin
  Result := (Flags and (OpenForWriting or OpenCreate or OpenTruncate or OpenAppend)) <> 0;
end;

{ Finds or creates the file for OpenFile. Volume lock held (Volume
  becomes the volume the file is on). Trail (if not nil) receives the
  trail of the node. }
function ResolveForOpen(var Volume: PVolume; out View: TMountView; RemainingPath: PChar; Flags: LongWord;
  Trail: PNodeTrail; out Node: PNode; out WasCreated: Boolean): TFileSystemStatus;
var
  Target: PParentAndName;
  Created: PNode;
  StartVolume: PVolume;
  MountCrossing: TMountCrossing;
begin
  Node := nil;
  WasCreated := False;
  View := OwnView;
  if (Flags and OpenCreate) = 0 then
    Exit(ResolveInVolume(Volume, View, RemainingPath, True, 0, Trail, True, Node));
  StartVolume := Volume;

  Target := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  if Target = nil then
    Exit(StatusOutOfMemory);

  Target^.Trail := Trail;
  Result := ResolveParent(Volume, View, RemainingPath, Target, True);
  if Result = StatusSuccess then
  begin
    Result := LookupAndIntern(Target^.Parent, @Target^.Name[0], Node);
    if Result = StatusSuccess then
    begin
      if (Flags and OpenExclusive) <> 0 then
      begin
        ReleaseNodeReference(Volume, Node);
        Node := nil;
        Result := StatusAlreadyExists;
      end
      else if (Node^.Information.Kind = NodeKindSymbolicLink) or MountCrossingOn(Volume, View, Node, MountCrossing) then
      begin
        { Open what the link points at, or the root of what is mounted
          there: the path again from where it started. }
        ReleaseNodeReference(Volume, Target^.Parent);
        Target^.Parent := nil;
        ReleaseNodeReference(Volume, Node);
        Node := nil;
        Result := SwitchVolume(Volume, StartVolume, True);
        View := OwnView;
        if Result = StatusSuccess then
          Result := ResolveInVolume(Volume, View, RemainingPath, True, 0, Trail, True, Node);
      end
      else if Trail <> nil then
        ExtendTrail(Trail, Node^.Information.NodeNumber, @Target^.Name[0]);
    end
    else if Result = StatusNotFound then
    begin
      if IsReadOnlyThrough(Volume, View) then
        Result := StatusReadOnly
      else if not MayChangeDirectory(Target^.Parent) then
        Result := StatusAccessDenied
      else
      begin
        BeginNodeChange(Volume, Target^.Parent);
        Result := Volume^.Driver^.CreateNode(Target^.Parent, @Target^.Name[0], NodeKindFile, nil, Created);
        EndNodeChange(Volume);
        if Result = StatusSuccess then
        begin
          Node := InternNode(Volume, Created);
          ApplyCreationAttributes(Node, DefaultFileMode, True);
          WasCreated := True;
          if (Trail <> nil) and WatchesExist then
            ReportNameChange(Target, WatchChangeCreated, Node);
          if Trail <> nil then
            ExtendTrail(Trail, Node^.Information.NodeNumber, @Target^.Name[0]);
        end;
      end;
    end;
    ReleaseNodeReference(Volume, Target^.Parent);
  end;

  FreeKernelMemory(Target);
end;

{ The permissions an open with Flags needs on an existing node. }
function AccessForFlags(Flags: LongWord): LongWord;
begin
  Result := 0;
  if (Flags and OpenForExecution) <> 0 then
    Result := Result or AccessExecute
  else if (Flags and OpenForReading) <> 0 then
    Result := Result or AccessRead;
  if WantsWriteAccess(Flags) then
    Result := Result or AccessWrite;
end;

var
  FileChangedHooks: array[0..MaximumFileChangeHooks - 1] of TFileChangedHook;
  FileChangedHookCount: Integer = 0;
  FileChangingHooks: array[0..MaximumFileChangeHooks - 1] of TFileChangingHook;
  FileChangingHookCount: Integer = 0;
  FileRemovedHooks: array[0..MaximumFileChangeHooks - 1] of TFileRemovedHook;
  FileRemovedHookCount: Integer = 0;
  FileWrittenHooks: array[0..MaximumFileChangeHooks - 1] of TFileWrittenHook;
  FileWrittenHookCount: Integer = 0;
  VolumeSyncHooks: array[0..MaximumFileChangeHooks - 1] of TVolumeSyncHook;
  VolumeSyncHookCount: Integer = 0;
  FileSyncHooks: array[0..MaximumFileChangeHooks - 1] of TFileSyncHook;
  FileSyncHookCount: Integer = 0;
  ResidentFileReader: TResidentFileReader = nil;

procedure AddFileSyncHook(Hook: TFileSyncHook);
begin
  if FileSyncHookCount >= MaximumFileChangeHooks then
    Exit;
  FileSyncHooks[FileSyncHookCount] := Hook;
  Inc(FileSyncHookCount);
end;

{ Caller holds no volume lock. }
procedure CallFileSyncHooks(Volume: PVolume; NodeNumber: QWord);
var
  Index: Integer;
begin
  for Index := 0 to FileSyncHookCount - 1 do
    FileSyncHooks[Index](Volume, NodeNumber);
end;

procedure AddFileWrittenHook(Hook: TFileWrittenHook);
begin
  if FileWrittenHookCount >= MaximumFileChangeHooks then
    Exit;
  FileWrittenHooks[FileWrittenHookCount] := Hook;
  Inc(FileWrittenHookCount);
end;

{ Caller holds the volume's lock. }
procedure CallFileWrittenHooks(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
var
  Index: Integer;
begin
  for Index := 0 to FileWrittenHookCount - 1 do
    FileWrittenHooks[Index](Volume, NodeNumber, Offset, Length);
end;

procedure AddVolumeSyncHook(Hook: TVolumeSyncHook);
begin
  if VolumeSyncHookCount >= MaximumFileChangeHooks then
    Exit;
  VolumeSyncHooks[VolumeSyncHookCount] := Hook;
  Inc(VolumeSyncHookCount);
end;

{ Caller holds no volume lock. }
procedure CallVolumeSyncHooks(Volume: PVolume);
var
  Index: Integer;
begin
  for Index := 0 to VolumeSyncHookCount - 1 do
    VolumeSyncHooks[Index](Volume);
end;

procedure SetResidentFileReader(Reader: TResidentFileReader);
begin
  ResidentFileReader := Reader;
end;

procedure AddFileChangedHook(Hook: TFileChangedHook);
begin
  if FileChangedHookCount >= MaximumFileChangeHooks then
    Exit;
  FileChangedHooks[FileChangedHookCount] := Hook;
  Inc(FileChangedHookCount);
end;

procedure AddFileChangingHook(Hook: TFileChangingHook);
begin
  if FileChangingHookCount >= MaximumFileChangeHooks then
    Exit;
  FileChangingHooks[FileChangingHookCount] := Hook;
  Inc(FileChangingHookCount);
end;

procedure CallFileChangedHooks(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
var
  Index: Integer;
begin
  for Index := 0 to FileChangedHookCount - 1 do
    FileChangedHooks[Index](Volume, NodeNumber, Offset, Length);
end;

procedure AddFileRemovedHook(Hook: TFileRemovedHook);
begin
  if FileRemovedHookCount >= MaximumFileChangeHooks then
    Exit;
  FileRemovedHooks[FileRemovedHookCount] := Hook;
  Inc(FileRemovedHookCount);
end;

{ Caller holds no volume lock. }
procedure CallFileRemovedHooks(Volume: PVolume; NodeNumber: QWord);
var
  Index: Integer;
begin
  for Index := 0 to FileRemovedHookCount - 1 do
    FileRemovedHooks[Index](Volume, NodeNumber);
end;

{ Caller holds the volume's lock. }
procedure CallFileChangingHooks(Volume: PVolume; NodeNumber: QWord; Offset, Length: QWord);
var
  Index: Integer;
begin
  for Index := 0 to FileChangingHookCount - 1 do
    FileChangingHooks[Index](Volume, NodeNumber, Offset, Length);
end;

function OpenFile(Path: PChar; Flags: LongWord; out OpenedFile: POpenFile): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
  WasCreated: Boolean;
  Trail: PNodeTrail;
  SavedTrail: PSavedTrail;
  View: TMountView;
begin
  OpenedFile := nil;
  Node := nil;
  SavedTrail := nil;
  View := OwnView;
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;

  if Volume = nil then
  begin
    if WantsWriteAccess(Flags) then
      Exit(StatusReadOnly);
  end
  else
  begin
    Trail := AllocateTrail;
    if Trail = nil then
      Exit(StatusOutOfMemory);
    Result := LockVolume(Volume);
    if Result <> StatusSuccess then
    begin
      FreeTrail(Trail);
      Exit;
    end;
    Result := ResolveForOpen(Volume, View, RemainingPath, Flags, Trail, Node, WasCreated);
    { Nothing on a read-only volume changes, so there is nothing to
      report about the file. }
    if Volume^.IsReadOnly then
    begin
      FreeTrail(Trail);
      Trail := nil;
    end;
    if (Result = StatusSuccess) and WantsWriteAccess(Flags) and
       (Node^.Information.Kind = NodeKindDirectory) then
      Result := StatusIsADirectory;
    if (Result = StatusSuccess) and WantsWriteAccess(Flags) and IsReadOnlyThrough(Volume, View) then
      Result := StatusReadOnly;
    { The creator of a file may open it whatever mode it got. }
    if (Result = StatusSuccess) and not WasCreated and
       not MayAccess(Node^.Information, AccessForFlags(Flags)) then
      Result := StatusAccessDenied;
    if (Result = StatusSuccess) and ((Flags and OpenTruncate) <> 0) and
       (Node^.Information.SizeInBytes <> 0) then
    begin
      CallFileChangingHooks(Volume, Node^.Information.NodeNumber, 0, FileChangeToEnd);
      BeginNodeChange(Volume, Node);
      Result := Volume^.Driver^.SetFileSize(Node, 0);
      EndNodeChange(Volume);
      CallFileWrittenHooks(Volume, Node^.Information.NodeNumber, 0, FileChangeToEnd);
      if (Result = StatusSuccess) and (Trail <> nil) and WatchesExist then
      begin
        SavedTrail := SaveTrail(Trail);
        ReportNodeChange(Volume, Trail, WatchChangeWritten, Node);
      end;
    end;
    if (Result = StatusSuccess) and (Trail <> nil) and (SavedTrail = nil) then
    begin
      SavedTrail := SaveTrail(Trail);
      if SavedTrail = nil then
        Result := StatusOutOfMemory;
    end;
    if (Result <> StatusSuccess) and (Node <> nil) then
    begin
      ReleaseNodeReference(Volume, Node);
      Node := nil;
    end;
    { In the same hold of the lock as the read-only check: a remount
      read-only sees it. }
    if (Result = StatusSuccess) and WantsWriteAccess(Flags) then
    begin
      Inc(Volume^.OpenWriters);
      CountWriterThrough(View);
    end;
    ReleaseMutex(Volume^.Lock);
    FreeTrail(Trail);
    if Result <> StatusSuccess then
    begin
      FreeKernelMemory(SavedTrail);
      Exit;
    end;
    if (Flags and OpenTruncate) <> 0 then
      CallFileChangedHooks(Volume, Node^.Information.NodeNumber, 0, FileChangeToEnd);
  end;

  OpenedFile := POpenFile(CreateObject(FileObjectType, nil));
  if OpenedFile = nil then
  begin
    if Volume <> nil then
    begin
      AcquireMutex(Volume^.Lock);
      if WantsWriteAccess(Flags) then
      begin
        Dec(Volume^.OpenWriters);
        UncountWriterThrough(View);
      end;
      ReleaseNodeReference(Volume, Node);
      ReleaseMutex(Volume^.Lock);
    end;
    FreeKernelMemory(SavedTrail);
    Exit(StatusOutOfMemory);
  end;

  OpenedFile^.CountsAsWriter := (Volume <> nil) and WantsWriteAccess(Flags);
  OpenedFile^.MountFlags := View.Flags;
  OpenedFile^.WriterView := View;
  OpenedFile^.Volume := Volume;
  OpenedFile^.Node := Node;
  OpenedFile^.Flags := Flags;
  OpenedFile^.Position := 0;
  OpenedFile^.Trail := SavedTrail;
end;

function OpenPath(Path: PChar; out OpenedFile: POpenFile): TFileSystemStatus;
begin
  Result := OpenFile(Path, OpenForReading, OpenedFile);
end;

procedure CloseFile(OpenedFile: POpenFile);
begin
  if OpenedFile <> nil then
    DereferenceObject(OpenedFile);
end;

function IsRootDirectory(OpenedFile: POpenFile): Boolean;
begin
  Result := OpenedFile^.Volume = nil;
end;

{ A read of a file with mapped files: the pages they hold in memory are
  copied from there (they may hold what a shared writable mapping wrote
  and nobody wrote back yet), the rest is read from the file system.
  Volume lock held. }
function ReadThroughMappedPages(Volume: PVolume; Node: PNode; Offset: QWord; Buffer: Pointer;
  ByteCount: QWord; out BytesRead: QWord): TFileSystemStatus;
var
  Target: PByte;
  Copied: QWord;
  Gap: QWord;
  FromDriver: QWord;
begin
  BytesRead := 0;
  Target := PByte(Buffer);
  Result := StatusSuccess;
  while ByteCount > 0 do
  begin
    ResidentFileReader(Volume, Node, Offset, Target, ByteCount, Copied, Gap);
    if Copied > ByteCount then
      Copied := ByteCount;
    Target := Target + Copied;
    Offset := Offset + Copied;
    ByteCount := ByteCount - Copied;
    BytesRead := BytesRead + Copied;
    if (ByteCount = 0) or (Gap = 0) then
      Break;
    if Gap > ByteCount then
      Gap := ByteCount;
    FromDriver := 0;
    Result := Volume^.Driver^.ReadFile(Node, Offset, Target, Gap, FromDriver);
    if Result <> StatusSuccess then
      Break;
    Target := Target + FromDriver;
    Offset := Offset + FromDriver;
    ByteCount := ByteCount - FromDriver;
    BytesRead := BytesRead + FromDriver;
    { The end of the file. }
    if FromDriver < Gap then
      Break;
  end;
  if (Result <> StatusSuccess) and (BytesRead > 0) then
    Result := StatusSuccess;
end;

{ Reads at Offset, through the pages mapped files hold. Volume lock
  held. }
function ReadNodeLocked(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  Volume := OpenedFile^.Volume;
  if (OpenedFile^.Node^.MappedFileCount > 0) and Assigned(ResidentFileReader) then
    Result := ReadThroughMappedPages(Volume, OpenedFile^.Node, Offset, Buffer, ByteCount, BytesRead)
  else
    Result := Volume^.Driver^.ReadFile(OpenedFile^.Node, Offset, Buffer, ByteCount, BytesRead);
end;

function ReadFromFile(OpenedFile: POpenFile; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  BytesRead := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);

  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ReadNodeLocked(OpenedFile, OpenedFile^.Position, Buffer, ByteCount, BytesRead);
  if Result = StatusSuccess then
    OpenedFile^.Position := OpenedFile^.Position + BytesRead;
  ReleaseMutex(Volume^.Lock);
end;

function ReadFromFileAtPosition(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  BytesRead := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);
  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ReadNodeLocked(OpenedFile, Offset, Buffer, ByteCount, BytesRead);
  ReleaseMutex(Volume^.Lock);
end;

function ReadFromFileAt(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  BytesRead := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);
  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := Volume^.Driver^.ReadFile(OpenedFile^.Node, Offset, Buffer, ByteCount, BytesRead);
  ReleaseMutex(Volume^.Lock);
end;

function DuplicateOpenFileForReading(OpenedFile: POpenFile; out Copy: POpenFile): TFileSystemStatus;
var
  Volume: PVolume;
begin
  Copy := nil;
  if IsRootDirectory(OpenedFile) then
    Exit(StatusIsADirectory);
  Copy := POpenFile(CreateObject(FileObjectType, nil));
  if Copy = nil then
    Exit(StatusOutOfMemory);
  Volume := OpenedFile^.Volume;
  { The copy holds a node reference of its own (given back when it is
    deleted, like any open file's). }
  AcquireMutex(Volume^.Lock);
  Inc(OpenedFile^.Node^.ReferenceCount);
  ReleaseMutex(Volume^.Lock);
  Copy^.Volume := Volume;
  Copy^.MountFlags := OpenedFile^.MountFlags;
  Copy^.WriterView := OpenedFile^.WriterView;
  Copy^.Node := OpenedFile^.Node;
  Copy^.Flags := OpenForReading;
  Copy^.Position := 0;
  Copy^.Trail := nil;
  Result := StatusSuccess;
end;

procedure NoteFileChanged(OpenedFile: POpenFile; Offset, Length: QWord);
begin
  CallFileChangedHooks(OpenedFile^.Volume, OpenedFile^.Node^.Information.NodeNumber, Offset, Length);
  ReportOpenFileChange(OpenedFile, WatchChangeWritten);
end;

{ A copy of a saved trail; nil if memory ran out. }
function CopySavedTrail(Saved: PSavedTrail): PSavedTrail;
var
  Trail: PNodeTrail;
begin
  Result := nil;
  Trail := AllocateTrail;
  if Trail = nil then
    Exit;
  RestoreTrail(Saved, Trail);
  Result := SaveTrail(Trail);
  FreeTrail(Trail);
end;

function DuplicateOpenFileForWriting(OpenedFile: POpenFile; out Copy: POpenFile): TFileSystemStatus;
begin
  Copy := nil;
  if IsRootDirectory(OpenedFile) or not WantsWriteAccess(OpenedFile^.Flags) then
    Exit(StatusReadOnly);
  Result := DuplicateOpenFileForReading(OpenedFile, Copy);
  if Result <> StatusSuccess then
    Exit;
  Copy^.Flags := OpenForReading or OpenForWriting;
  AcquireMutex(Copy^.Volume^.Lock);
  Inc(Copy^.Volume^.OpenWriters);
  CountWriterThrough(Copy^.WriterView);
  ReleaseMutex(Copy^.Volume^.Lock);
  Copy^.CountsAsWriter := True;
  { Watches hear of its writes as of the original's. }
  if OpenedFile^.Trail <> nil then
    Copy^.Trail := CopySavedTrail(OpenedFile^.Trail);
end;

procedure ChangeMappedFileCount(OpenedFile: POpenFile; Delta: LongInt);
begin
  if IsRootDirectory(OpenedFile) then
    Exit;
  AcquireMutex(OpenedFile^.Volume^.Lock);
  OpenedFile^.Node^.MappedFileCount := OpenedFile^.Node^.MappedFileCount + Delta;
  ReleaseMutex(OpenedFile^.Volume^.Lock);
end;

{ Writes at WriteOffset (the file grows as needed), telling the hooks.
  Volume lock held. }
function WriteNodeLocked(OpenedFile: POpenFile; WriteOffset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  Volume := OpenedFile^.Volume;
  CallFileChangingHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, WriteOffset, ByteCount);
  BeginNodeChange(Volume, OpenedFile^.Node);
  Result := Volume^.Driver^.WriteFile(OpenedFile^.Node, WriteOffset, Buffer, ByteCount, BytesWritten);
  EndNodeChange(Volume);
  if BytesWritten > 0 then
    CallFileWrittenHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, WriteOffset, BytesWritten);
end;

function WriteToFile(OpenedFile: POpenFile; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  WriteOffset: QWord;
begin
  BytesWritten := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);
  if not WantsWriteAccess(OpenedFile^.Flags) then
    Exit(StatusReadOnly);
  if ByteCount = 0 then
    Exit(StatusSuccess);

  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  if (OpenedFile^.Flags and OpenAppend) <> 0 then
    OpenedFile^.Position := OpenedFile^.Node^.Information.SizeInBytes;
  WriteOffset := OpenedFile^.Position;
  Result := WriteNodeLocked(OpenedFile, WriteOffset, Buffer, ByteCount, BytesWritten);
  OpenedFile^.Position := OpenedFile^.Position + BytesWritten;
  ReleaseMutex(Volume^.Lock);
  if BytesWritten > 0 then
    NoteFileChanged(OpenedFile, WriteOffset, BytesWritten);
end;

function WriteToFileAtPosition(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Volume: PVolume;
begin
  BytesWritten := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);
  if not WantsWriteAccess(OpenedFile^.Flags) then
    Exit(StatusReadOnly);
  if ByteCount = 0 then
    Exit(StatusSuccess);
  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := WriteNodeLocked(OpenedFile, Offset, Buffer, ByteCount, BytesWritten);
  ReleaseMutex(Volume^.Lock);
  if BytesWritten > 0 then
    NoteFileChanged(OpenedFile, Offset, BytesWritten);
end;

function WriteToFileWithinSize(OpenedFile: POpenFile; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  Size: QWord;
begin
  BytesWritten := 0;
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind <> NodeKindFile) then
    Exit(StatusIsADirectory);
  if not WantsWriteAccess(OpenedFile^.Flags) then
    Exit(StatusReadOnly);
  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Size := OpenedFile^.Node^.Information.SizeInBytes;
  if Offset >= Size then
    ByteCount := 0
  else if ByteCount > Size - Offset then
    ByteCount := Size - Offset;
  if ByteCount > 0 then
  begin
    CallFileChangingHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, Offset, ByteCount);
    BeginNodeChange(Volume, OpenedFile^.Node);
    Result := Volume^.Driver^.WriteFile(OpenedFile^.Node, Offset, Buffer, ByteCount, BytesWritten);
    EndNodeChange(Volume);
    if BytesWritten > 0 then
      CallFileWrittenHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, Offset, BytesWritten);
  end;
  ReleaseMutex(Volume^.Lock);
  if BytesWritten > 0 then
    NoteFileChanged(OpenedFile, Offset, BytesWritten);
end;

function ChangeFileSize(OpenedFile: POpenFile; NewSize: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  ChangeStart: QWord;
begin
  if IsRootDirectory(OpenedFile) or (OpenedFile^.Node^.Information.Kind <> NodeKindFile) then
    Exit(StatusIsADirectory);
  if not WantsWriteAccess(OpenedFile^.Flags) then
    Exit(StatusReadOnly);

  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  { What lies before the shorter of the two sizes stays. }
  ChangeStart := OpenedFile^.Node^.Information.SizeInBytes;
  if NewSize < ChangeStart then
    ChangeStart := NewSize;
  CallFileChangingHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, ChangeStart, FileChangeToEnd);
  BeginNodeChange(Volume, OpenedFile^.Node);
  Result := Volume^.Driver^.SetFileSize(OpenedFile^.Node, NewSize);
  EndNodeChange(Volume);
  CallFileWrittenHooks(Volume, OpenedFile^.Node^.Information.NodeNumber, ChangeStart, FileChangeToEnd);
  ReleaseMutex(Volume^.Lock);
  NoteFileChanged(OpenedFile, 0, FileChangeToEnd);
end;

procedure SetFilePosition(OpenedFile: POpenFile; Position: QWord);
begin
  OpenedFile^.Position := Position;
end;

function GetFilePosition(OpenedFile: POpenFile): QWord;
begin
  Result := OpenedFile^.Position;
end;

function ReadRootDirectoryEntry(OpenedFile: POpenFile; out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Volume: PVolume;
begin
  Volume := VolumeAt(Integer(OpenedFile^.Cursor.Position));
  if Volume = nil then
    Exit(StatusEndOfDirectory);
  Inc(OpenedFile^.Cursor.Position);

  CopyText(@Entry.Name[0], @Volume^.Name[0], MaximumNameBytes);
  Entry.Kind := NodeKindDirectory;
  Entry.NodeNumber := 0;
  Result := StatusSuccess;
end;

function ReadDirectoryEntry(OpenedFile: POpenFile; out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Volume: PVolume;
begin
  if IsRootDirectory(OpenedFile) then
    Exit(ReadRootDirectoryEntry(OpenedFile, Entry));
  if OpenedFile^.Node^.Information.Kind <> NodeKindDirectory then
    Exit(StatusNotADirectory);

  Volume := OpenedFile^.Volume;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := Volume^.Driver^.ReadDirectory(OpenedFile^.Node, OpenedFile^.Cursor, Entry);
  ReleaseMutex(Volume^.Lock);
end;

procedure DescribeRootDirectory(out Information: TNodeInformation);
begin
  ZeroMemory(@Information, SizeOf(Information));
  Information.Kind := NodeKindDirectory;
  Information.LinkCount := 1;
end;

{ What file information tells about the volume a node is on. }
procedure AddVolumeDetails(Volume: PVolume; MountFlags: LongWord; var Information: TNodeInformation);
begin
  Information.VolumeNumber := Volume^.Number;
  Information.VolumeFlags := 0;
  if Volume^.Options.NoExecute or ((MountFlags and MountFlagNoExecute) <> 0) then
    Information.VolumeFlags := Information.VolumeFlags or VolumeFlagNoExecute;
  if Volume^.Options.NoSetId or ((MountFlags and MountFlagNoSetId) <> 0) then
    Information.VolumeFlags := Information.VolumeFlags or VolumeFlagNoSetId;
end;

function FileWasRemoved(OpenedFile: POpenFile): Boolean;
begin
  Result := (OpenedFile <> nil) and (OpenedFile^.Node <> nil) and OpenedFile^.Node^.RemovalPending;
end;

function GetFileInformation(OpenedFile: POpenFile; out Information: TNodeInformation): TFileSystemStatus;
begin
  if IsRootDirectory(OpenedFile) then
    DescribeRootDirectory(Information)
  else
  begin
    { The node's information stays readable on a gone volume. }
    AcquireMutex(OpenedFile^.Volume^.Lock);
    Information := OpenedFile^.Node^.Information;
    AddVolumeDetails(OpenedFile^.Volume, OpenedFile^.MountFlags, Information);
    ReleaseMutex(OpenedFile^.Volume^.Lock);
  end;
  Result := StatusSuccess;
end;

function DescribePath(Path: PChar; FollowFinalLink: Boolean;
  out Information: TNodeInformation): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
  View: TMountView;
begin
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
  begin
    DescribeRootDirectory(Information);
    Exit;
  end;

  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ResolveFromVolumeRootInView(Volume, View, RemainingPath, FollowFinalLink, nil, Node);
  if Result = StatusSuccess then
  begin
    Information := Node^.Information;
    AddVolumeDetails(Volume, View.Flags, Information);
    ReleaseNodeReference(Volume, Node);
  end;
  ReleaseMutex(Volume^.Lock);
end;

function GetPathInformation(Path: PChar; out Information: TNodeInformation): TFileSystemStatus;
begin
  Result := DescribePath(Path, True, Information);
end;

function GetLinkInformation(Path: PChar; out Information: TNodeInformation): TFileSystemStatus;
begin
  Result := DescribePath(Path, False, Information);
end;

function ReadSymbolicLinkTarget(Path: PChar; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
begin
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
    Exit(StatusInvalidPath);

  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ResolveFromVolumeRoot(Volume, RemainingPath, False, nil, Node);
  if Result = StatusSuccess then
  begin
    if Node^.Information.Kind <> NodeKindSymbolicLink then
      Result := StatusInvalidPath
    else if not Assigned(Volume^.Driver^.ReadSymbolicLink) then
      Result := StatusUnsupported
    else
      Result := Volume^.Driver^.ReadSymbolicLink(Node, Target, Capacity);
    ReleaseNodeReference(Volume, Node);
  end;
  ReleaseMutex(Volume^.Lock);
end;

{ --- Namespace changes ----------------------------------------------- }

{ Prepares a name changing operation: takes the lock of the volume the
  parent directory is on and resolves the parent, which must be on a
  writable volume. On success the caller must call FinishNameOperation. }
function BeginNameOperation(Path: PChar; Target: PParentAndName): TFileSystemStatus;
var
  Volume: PVolume;
  View: TMountView;
  RemainingPath: PChar;
begin
  View := OwnView;
  Target^.Volume := nil;
  Target^.Parent := nil;
  Target^.Trail := nil;
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
    Exit(StatusInvalidPath);

  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Target^.Trail := TrailForReporting;
  Result := ResolveParent(Volume, View, RemainingPath, Target, True);
  if (Result = StatusSuccess) and IsReadOnlyThrough(Volume, View) then
  begin
    ReleaseNodeReference(Volume, Target^.Parent);
    Target^.Parent := nil;
    Result := StatusReadOnly;
  end;
  if Result <> StatusSuccess then
  begin
    FreeTrail(Target^.Trail);
    Target^.Trail := nil;
    ReleaseMutex(Volume^.Lock);
  end;
end;

{ Like BeginNameOperation for a path already located on Volume (its
  path from the root of View, LocateParent), not leaving the volume. }
function BeginLocatedNameOperation(Volume: PVolume; View: TMountView; RelativePath: PChar;
  Target: PParentAndName): TFileSystemStatus;
begin
  Target^.Volume := Volume;
  Target^.Parent := nil;
  Target^.Trail := nil;
  if IsReadOnlyThrough(Volume, View) then
    Exit(StatusReadOnly);
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Target^.Trail := TrailForReporting;
  Result := ResolveParent(Volume, View, RelativePath, Target, False);
  if Result <> StatusSuccess then
  begin
    FreeTrail(Target^.Trail);
    Target^.Trail := nil;
    ReleaseMutex(Volume^.Lock);
  end;
end;

{ True if something is mounted on Node, in any namespace or view.
  Volume lock held. }
function IsMountPoint(Volume: PVolume; Node: PNode): Boolean;
begin
  Result := (Node <> nil) and (Volume^.MountsOnVolume > 0) and
    IsMountPointNode(Volume, Node^.Information.NodeNumber);
end;

procedure FinishNameOperation(Target: PParentAndName);
begin
  ReleaseNodeReference(Target^.Volume, Target^.Parent);
  ReleaseMutex(Target^.Volume^.Lock);
  FreeTrail(Target^.Trail);
  Target^.Trail := nil;
end;

function CreateNamedNode(Path: PChar; Kind: TNodeKind; LinkTarget: PChar): TFileSystemStatus;
var
  Target: PParentAndName;
  Existing: PNode;
  Created: PNode;
  Information: TNodeInformation;
begin
  Target := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  if Target = nil then
    Exit(StatusOutOfMemory);

  Result := BeginNameOperation(Path, Target);
  { The list of volumes and a volume's root have no parent to create
    them in, but they exist: mkdir -p and the like walk through them. }
  if (Result = StatusInvalidPath) and (GetLinkInformation(Path, Information) = StatusSuccess) then
    Result := StatusAlreadyExists
  else if Result = StatusSuccess then
  begin
    Result := LookupAndIntern(Target^.Parent, @Target^.Name[0], Existing);
    if Result = StatusSuccess then
    begin
      ReleaseNodeReference(Target^.Volume, Existing);
      Result := StatusAlreadyExists;
    end
    else if Result = StatusNotFound then
    begin
      if not MayChangeDirectory(Target^.Parent) then
        Result := StatusAccessDenied
      else
      begin
        BeginNodeChange(Target^.Volume, Target^.Parent);
        Result := Target^.Volume^.Driver^.CreateNode(Target^.Parent, @Target^.Name[0], Kind,
          LinkTarget, Created);
        EndNodeChange(Target^.Volume);
      end;
      if Result = StatusSuccess then
      begin
        Created := InternNode(Target^.Volume, Created);
        { Symbolic links keep rwxrwxrwx; their target's mode matters. }
        case Kind of
          NodeKindDirectory: ApplyCreationAttributes(Created, DefaultDirectoryMode, True);
          NodeKindSymbolicLink: ApplyCreationAttributes(Created, SymbolicLinkMode, False);
        else
          ApplyCreationAttributes(Created, DefaultFileMode, True);
        end;
        ReportNameChange(Target, WatchChangeCreated, Created);
        ReleaseNodeReference(Target^.Volume, Created);
      end;
    end;
    FinishNameOperation(Target);
  end;

  FreeKernelMemory(Target);
end;

function CreateDirectory(Path: PChar): TFileSystemStatus;
begin
  Result := CreateNamedNode(Path, NodeKindDirectory, nil);
end;

function CreateFifo(Path: PChar): TFileSystemStatus;
begin
  Result := CreateNamedNode(Path, NodeKindFifo, nil);
end;

function CreateSocketNode(Path: PChar): TFileSystemStatus;
begin
  Result := CreateNamedNode(Path, NodeKindSocket, nil);
end;

function CreateSymbolicLink(Path: PChar; Target: PChar): TFileSystemStatus;
begin
  if (Target = nil) or (Target^ = #0) or (TextLength(Target) >= MaximumPathBytes) then
    Exit(StatusInvalidPath);
  Result := CreateNamedNode(Path, NodeKindSymbolicLink, Target);
end;

{ Removes the name Name of Node in Parent, which the caller has looked
  up (holding one reference). A file that is open elsewhere keeps
  working until it is closed, if the driver supports that. }
function RemoveName(Volume: PVolume; Parent: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  if not MayChangeDirectory(Parent) or not MayRemoveFromDirectory(Parent, Node) then
    Exit(StatusAccessDenied);
  if IsMountPoint(Volume, Node) then
    Exit(StatusInUse);
  if Node^.ReferenceCount <= 1 then
  begin
    BeginNodeChange(Volume, Parent);
    Result := Volume^.Driver^.RemoveNode(Parent, Name, Node);
    EndNodeChange(Volume);
    Exit;
  end;
  if (Node^.Information.Kind = NodeKindDirectory) or not Assigned(Volume^.Driver^.RemoveOpenNode) then
    Exit(StatusInUse);
  BeginNodeChange(Volume, Parent);
  Result := Volume^.Driver^.RemoveOpenNode(Parent, Name, Node);
  EndNodeChange(Volume);
  if (Result = StatusSuccess) and Node^.RemovalPending then
    ForgetRemovedNode(Node);
end;

function RemovePath(Path: PChar): TFileSystemStatus;
var
  Target: PParentAndName;
  Node: PNode;
  RemovedVolume: PVolume;
  RemovedNodeNumber: QWord;
begin
  Target := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  if Target = nil then
    Exit(StatusOutOfMemory);

  RemovedVolume := nil;
  RemovedNodeNumber := 0;
  Result := BeginNameOperation(Path, Target);
  if Result = StatusSuccess then
  begin
    Result := LookupAndIntern(Target^.Parent, @Target^.Name[0], Node);
    if Result = StatusSuccess then
    begin
      Result := RemoveName(Target^.Volume, Target^.Parent, @Target^.Name[0], Node);
      if Result = StatusSuccess then
      begin
        ReportNameChange(Target, WatchChangeRemoved, Node);
        if Node^.Information.Kind = NodeKindFile then
        begin
          RemovedVolume := Target^.Volume;
          RemovedNodeNumber := Node^.Information.NodeNumber;
        end;
      end;
      ReleaseNodeReference(Target^.Volume, Node);
    end;
    FinishNameOperation(Target);
  end;
  if RemovedVolume <> nil then
    CallFileRemovedHooks(RemovedVolume, RemovedNodeNumber);

  FreeKernelMemory(Target);
end;

{ Renames Node onto the name of Existing, which goes (as on Unix: a file
  replaces a file, a directory an empty directory). On journaled formats
  both happen in one change. }
function ReplaceByRename(Source, Target: PParentAndName; Node, Existing: PNode): TFileSystemStatus;
var
  Volume: PVolume;
  EndStatus: TFileSystemStatus;
begin
  Volume := Source^.Volume;
  if (Node^.Information.Kind = NodeKindDirectory) and (Existing^.Information.Kind <> NodeKindDirectory) then
    Exit(StatusNotADirectory);
  if (Node^.Information.Kind <> NodeKindDirectory) and (Existing^.Information.Kind = NodeKindDirectory) then
    Exit(StatusIsADirectory);
  if Assigned(Volume^.Driver^.BeginAtomicChange) then
    Volume^.Driver^.BeginAtomicChange(Volume);
  Result := RemoveName(Volume, Target^.Parent, @Target^.Name[0], Existing);
  if Result = StatusSuccess then
  begin
    ReportNameChange(Target, WatchChangeRemoved, Existing);
    BeginSharedChange(Volume);
    Result := Volume^.Driver^.RenameNode(Source^.Parent, @Source^.Name[0], Node, Target^.Parent,
      @Target^.Name[0]);
    EndNodeChange(Volume);
  end;
  if Assigned(Volume^.Driver^.EndAtomicChange) then
  begin
    EndStatus := Volume^.Driver^.EndAtomicChange(Volume);
    if Result = StatusSuccess then
      Result := EndStatus;
  end;
end;

{ Reports a rename that worked: Node went from Source to Target, and
  was numbered OldNodeNumber before. }
procedure ReportRename(Source, Target: PParentAndName; Node: PNode; OldNodeNumber: QWord);
var
  Report: TChangeReport;
begin
  if (Source^.Trail = nil) or (Target^.Trail = nil) then
    Exit;
  ZeroMemory(@Report, SizeOf(Report));
  Report.Volume := Source^.Volume;
  Report.Kind := WatchChangeRenamed;
  Report.IsDirectory := IsDirectoryNode(Node);
  Report.ParentTrail := Source^.Trail;
  Report.Name := @Source^.Name[0];
  Report.NodeNumber := OldNodeNumber;
  Report.TargetTrail := Target^.Trail;
  Report.TargetName := @Target^.Name[0];
  Report.NewNodeNumber := Node^.Information.NodeNumber;
  ReportChange(Report);
end;

{ The volume and view the parent of Path is in, and Path from that
  view's root (its parent located, its last name kept): what rename and
  hard links compare and resolve. }
function LocateParent(Path: PChar; out Volume: PVolume; out View: TMountView; RelativePath: PChar): TFileSystemStatus;
var
  Split: PSplitPath;
  ParentPath: PChar;
  Name: PChar;
  ComponentIndex: Integer;
begin
  Volume := nil;
  View := OwnView;
  RelativePath[0] := #0;
  Split := PSplitPath(AllocateKernelMemory(SizeOf(TSplitPath)));
  ParentPath := PChar(AllocateKernelMemory(MaximumPathBytes));
  if (Split = nil) or (ParentPath = nil) then
  begin
    FreeKernelMemory(Split);
    FreeKernelMemory(ParentPath);
    Exit(StatusOutOfMemory);
  end;
  Result := SplitPath(Path, Split);
  { The first component names a volume, whose root has no parent. }
  if (Result = StatusSuccess) and (Split^.ComponentCount < 2) then
    Result := StatusInvalidPath;
  if Result = StatusSuccess then
  begin
    ParentPath[0] := #0;
    for ComponentIndex := 0 to Split^.ComponentCount - 2 do
      AppendComponent(ParentPath, Split^.Components[ComponentIndex]);
    Name := Split^.Components[Split^.ComponentCount - 1];
    Result := LocatePath(ParentPath, True, Volume, View, RelativePath, MaximumPathBytes);
    if Result = StatusSuccess then
      AppendComponent(RelativePath, Name);
  end;
  FreeKernelMemory(Split);
  FreeKernelMemory(ParentPath);
end;

function RenamePath(SourcePath: PChar; TargetPath: PChar): TFileSystemStatus;
var
  Source: PParentAndName;
  Target: PParentAndName;
  SourceVolume: PVolume;
  TargetVolume: PVolume;
  SourceView: TMountView;
  TargetView: TMountView;
  SourceLocation: PChar;
  TargetLocation: PChar;
  Node: PNode;
  Existing: PNode;
  OldNodeNumber: QWord;
  ReplacedVolume: PVolume;
  ReplacedNodeNumber: QWord;
begin
  ReplacedVolume := nil;
  ReplacedNodeNumber := 0;
  Source := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  Target := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  SourceLocation := PChar(AllocateKernelMemory(MaximumPathBytes));
  TargetLocation := PChar(AllocateKernelMemory(MaximumPathBytes));
  if (Source = nil) or (Target = nil) or (SourceLocation = nil) or (TargetLocation = nil) then
  begin
    FreeKernelMemory(Source);
    FreeKernelMemory(Target);
    FreeKernelMemory(SourceLocation);
    FreeKernelMemory(TargetLocation);
    Exit(StatusOutOfMemory);
  end;

  { Both names are found first: a rename cannot move between volumes
    (that means copying), mount points included, nor between two views
    of one (bind mounts), as on Linux. }
  Result := LocateParent(SourcePath, SourceVolume, SourceView, SourceLocation);
  if Result = StatusSuccess then
    Result := LocateParent(TargetPath, TargetVolume, TargetView, TargetLocation);
  if (Result = StatusSuccess) and ((SourceVolume <> TargetVolume) or (SourceView.Mount <> TargetView.Mount)) then
    Result := StatusCrossesVolumes;
  if Result = StatusSuccess then
    Result := BeginLocatedNameOperation(SourceVolume, SourceView, SourceLocation, Source);
  if Result = StatusSuccess then
  begin
    { The target's trail is always kept: the directories its parent was
      found through, under this hold of the lock, are what the loop check
      below looks at. }
    Target^.Trail := AllocateTrail;
    if Target^.Trail = nil then
      Result := StatusOutOfMemory
    else
      Result := ResolveParent(SourceVolume, TargetView, TargetLocation, Target, False);

    if Result = StatusSuccess then
    begin
      Result := LookupAndIntern(Source^.Parent, @Source^.Name[0], Node);
      if Result = StatusSuccess then
      begin
        OldNodeNumber := Node^.Information.NodeNumber;
        Existing := nil;
        if LookupAndIntern(Target^.Parent, @Target^.Name[0], Existing) <> StatusSuccess then
          Existing := nil;

        if not MayChangeDirectory(Source^.Parent) or not MayChangeDirectory(Target^.Parent) or
           not MayRemoveFromDirectory(Source^.Parent, Node) then
          Result := StatusAccessDenied
        else if IsMountPoint(Source^.Volume, Node) or IsMountPoint(Source^.Volume, Existing) then
          Result := StatusInUse
        else if (Existing = Node) and TextIsEqual(@Source^.Name[0], @Target^.Name[0]) then
          Result := StatusSuccess { renaming something onto itself }
        else if (Node^.Information.Kind = NodeKindDirectory) and
                (FindInTrail(Target^.Trail, Node^.Information.NodeNumber) >= 0) then
          { The target's parent is the directory itself or lies below
            it (found through the nodes, so a symbolic link in the
            target's path changes nothing). }
          Result := StatusInvalidPath
        else
        begin
          if (Existing <> nil) and (Existing <> Node) then
          begin
            Result := ReplaceByRename(Source, Target, Node, Existing);
            if (Result = StatusSuccess) and (Existing^.Information.Kind = NodeKindFile) then
            begin
              ReplacedVolume := Source^.Volume;
              ReplacedNodeNumber := Existing^.Information.NodeNumber;
            end;
          end
          else
            { Includes changing only the letter case of a name on file
              systems that ignore case, where the lookup above finds Node. }
          begin
            BeginSharedChange(Source^.Volume);
            Result := Source^.Volume^.Driver^.RenameNode(Source^.Parent, @Source^.Name[0], Node,
              Target^.Parent, @Target^.Name[0]);
            EndNodeChange(Source^.Volume);
          end;
          if Result = StatusSuccess then
          begin
            ReportRename(Source, Target, Node, OldNodeNumber);
            { Mount points and bind mounts below a folder move with it. }
            if Node^.Information.Kind = NodeKindDirectory then
              FollowRenameInMounts(Source^.Volume, Source^.Trail, OldNodeNumber, Target^.Trail, @Target^.Name[0],
                Node^.Information.NodeNumber);
          end;
        end;
        if Existing <> nil then
          ReleaseNodeReference(Source^.Volume, Existing);
        ReleaseNodeReference(Source^.Volume, Node);
      end;
      ReleaseNodeReference(Source^.Volume, Target^.Parent);
    end;
    FreeTrail(Target^.Trail);
    FinishNameOperation(Source);
  end;
  { The file a rename replaced lost its name. }
  if ReplacedVolume <> nil then
    CallFileRemovedHooks(ReplacedVolume, ReplacedNodeNumber);

  FreeKernelMemory(Source);
  FreeKernelMemory(Target);
  FreeKernelMemory(SourceLocation);
  FreeKernelMemory(TargetLocation);
end;

{ Changes the attributes of Node; on formats without owners, owners are
  filtered (FilterOwnerlessChanges) and the made-up owner and mode put
  back afterwards. Volume lock held. }
function ChangeNodeAttributes(Volume: PVolume; Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  Filtered: TAttributeChanges;
begin
  Result := FilterOwnerlessChanges(Node, Changes, Filtered);
  if Result <> StatusSuccess then
    Exit;
  if Filtered.Fields = 0 then
    Exit(StatusSuccess);
  BeginNodeChange(Volume, Node);
  Result := Volume^.Driver^.SetAttributes(Node, Filtered);
  EndNodeChange(Volume);
  if Result = StatusSuccess then
    MapOwnerlessNode(Node, (Filtered.Fields and AttributeChangeMode) <> 0);
end;

function SetPathAttributes(Path: PChar; FollowLinks: Boolean;
  const Changes: TAttributeChanges): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
  Trail: PNodeTrail;
  View: TMountView;
begin
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
    Exit(StatusUnsupported); { the namespace root is not a real directory }

  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Trail := TrailForReporting;
  Result := ResolveFromVolumeRootInView(Volume, View, RemainingPath, FollowLinks, Trail, Node);
  if Result = StatusSuccess then
  begin
    if IsReadOnlyThrough(Volume, View) then
      Result := StatusReadOnly
    else if not Assigned(Volume^.Driver^.SetAttributes) then
      Result := StatusUnsupported
    else
    begin
      { Checked on the node just resolved, with the lock still held: a
        symbolic link swapped after a check made apart would otherwise
        aim the change at someone else's file. }
      Result := MayChangeAttributes(Node^.Information, Changes);
      if Result = StatusSuccess then
        Result := ChangeNodeAttributes(Volume, Node, Changes);
    end;
    if (Result = StatusSuccess) and (Trail <> nil) then
      ReportNodeChange(Volume, Trail, WatchChangeAttributes, Node);
    ReleaseNodeReference(Volume, Node);
  end;
  ReleaseMutex(Volume^.Lock);
  FreeTrail(Trail);
end;

function SetFileAttributes(OpenedFile: POpenFile; const Changes: TAttributeChanges): TFileSystemStatus;
var
  Volume: PVolume;
begin
  Volume := OpenedFile^.Volume;
  if Volume = nil then
    Exit(StatusUnsupported);
  if Volume^.IsReadOnly or ((OpenedFile^.MountFlags and MountFlagReadOnly) <> 0) then
    Exit(StatusReadOnly);
  if not Assigned(Volume^.Driver^.SetAttributes) then
    Exit(StatusUnsupported);
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := MayChangeAttributes(OpenedFile^.Node^.Information, Changes);
  if Result = StatusSuccess then
    Result := ChangeNodeAttributes(Volume, OpenedFile^.Node, Changes);
  ReleaseMutex(Volume^.Lock);
  if Result = StatusSuccess then
    ReportOpenFileChange(OpenedFile, WatchChangeAttributes);
end;

function CreateHardLink(ExistingPath: PChar; NewPath: PChar): TFileSystemStatus;
var
  Target: PParentAndName;
  ExistingVolume: PVolume;
  NewVolume: PVolume;
  ExistingView: TMountView;
  NewView: TMountView;
  ExistingLocation: PChar;
  NewLocation: PChar;
  Node: PNode;
  Occupant: PNode;
begin
  Target := PParentAndName(AllocateKernelMemory(SizeOf(TParentAndName)));
  ExistingLocation := PChar(AllocateKernelMemory(MaximumPathBytes));
  NewLocation := PChar(AllocateKernelMemory(MaximumPathBytes));
  if (Target = nil) or (ExistingLocation = nil) or (NewLocation = nil) then
  begin
    FreeKernelMemory(Target);
    FreeKernelMemory(ExistingLocation);
    FreeKernelMemory(NewLocation);
    Exit(StatusOutOfMemory);
  end;
  { Links cannot cross volumes, mount points included, nor views. }
  Result := LocateParent(ExistingPath, ExistingVolume, ExistingView, ExistingLocation);
  if Result = StatusInvalidPath then
    Result := StatusIsADirectory; { a volume's root }
  if Result = StatusSuccess then
    Result := LocateParent(NewPath, NewVolume, NewView, NewLocation);
  if (Result = StatusSuccess) and ((NewVolume <> ExistingVolume) or (NewView.Mount <> ExistingView.Mount)) then
    Result := StatusCrossesVolumes;
  if Result = StatusSuccess then
    Result := BeginLocatedNameOperation(NewVolume, NewView, NewLocation, Target);
  if Result = StatusSuccess then
  begin
    if not Assigned(Target^.Volume^.Driver^.CreateHardLink) then
      Result := StatusUnsupported
    else
    begin
      Result := ResolveInVolume(ExistingVolume, ExistingView, ExistingLocation, False, 0, nil, False, Node);
      if Result = StatusSuccess then
      begin
        if Node^.Information.Kind = NodeKindDirectory then
          Result := StatusIsADirectory
        else if not MayChangeDirectory(Target^.Parent) then
          Result := StatusAccessDenied
        else if LookupAndIntern(Target^.Parent, @Target^.Name[0], Occupant) = StatusSuccess then
        begin
          ReleaseNodeReference(Target^.Volume, Occupant);
          Result := StatusAlreadyExists;
        end
        else
        begin
          BeginSharedChange(Target^.Volume);
          Result := Target^.Volume^.Driver^.CreateHardLink(Target^.Parent, @Target^.Name[0], Node);
          EndNodeChange(Target^.Volume);
          if Result = StatusSuccess then
            ReportNameChange(Target, WatchChangeCreated, Node);
        end;
        ReleaseNodeReference(ExistingVolume, Node);
      end;
    end;
    FinishNameOperation(Target);
  end;
  FreeKernelMemory(Target);
  FreeKernelMemory(ExistingLocation);
  FreeKernelMemory(NewLocation);
end;

function GetVolumeFreeSpace(Volume: PVolume; out FreeBytes: QWord): Boolean;
begin
  FreeBytes := 0;
  if not Assigned(Volume^.Driver^.GetFreeSpace) then
    Exit(False);
  if LockVolume(Volume) <> StatusSuccess then
    Exit(False);
  Result := Volume^.Driver^.GetFreeSpace(Volume, FreeBytes) = StatusSuccess;
  ReleaseMutex(Volume^.Lock);
end;

{ The watch for WatchPath on a node: read permission on it. Volume lock
  held. }
function WatchNode(Volume: PVolume; Node: PNode; Flags: LongWord; out Watch: PWatch): TFileSystemStatus;
begin
  Watch := nil;
  if not MayAccess(Node^.Information, AccessRead) then
    Exit(StatusAccessDenied);
  Watch := CreateWatch(Volume, Node^.Information.NodeNumber, IsDirectoryNode(Node), Flags);
  if Watch = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
end;

function WatchPath(Path: PChar; Flags: LongWord; out Watch: PWatch): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
begin
  Watch := nil;
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
  begin
    { The list of volumes is there for everyone to see. }
    Watch := CreateWatch(nil, 0, True, Flags);
    if Watch = nil then
      Exit(StatusOutOfMemory);
    Exit(StatusSuccess);
  end;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ResolveFromVolumeRoot(Volume, RemainingPath, True, nil, Node);
  if Result = StatusSuccess then
  begin
    Result := WatchNode(Volume, Node, Flags, Watch);
    ReleaseNodeReference(Volume, Node);
  end;
  ReleaseMutex(Volume^.Lock);
end;

{ The member for WatchPathForGroup on a node (volume lock held). }
function AddNodeToGroup(Volume: PVolume; Node: PNode; Group: Pointer; Mask: LongWord;
  out Descriptor: LongInt): TFileSystemStatus;
begin
  Descriptor := -1;
  if not MayAccess(Node^.Information, AccessRead) then
    Exit(StatusAccessDenied);
  if ((Mask and GroupWatchOnlyDirectory) <> 0) and not IsDirectoryNode(Node) then
    Exit(StatusNotADirectory);
  Descriptor := AddGroupWatch(PWatchGroup(Group), Volume, Node^.Information.NodeNumber, IsDirectoryNode(Node),
    Mask and not QWord(GroupWatchOnlyDirectory or GroupWatchDontFollow));
  if Descriptor = -ErrorExists then
    Exit(StatusAlreadyExists);
  if Descriptor < 0 then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
end;

function WatchPathForGroup(Path: PChar; Group: Pointer; Mask: LongWord; out Descriptor: LongInt): TFileSystemStatus;
var
  Volume: PVolume;
  RemainingPath: PChar;
  Node: PNode;
begin
  Descriptor := -1;
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
  begin
    Descriptor := AddGroupWatch(PWatchGroup(Group), nil, 0, True,
      Mask and not QWord(GroupWatchOnlyDirectory or GroupWatchDontFollow));
    if Descriptor < 0 then
      Exit(StatusOutOfMemory);
    Exit(StatusSuccess);
  end;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ResolveFromVolumeRoot(Volume, RemainingPath, (Mask and GroupWatchDontFollow) = 0, nil, Node);
  if Result = StatusSuccess then
  begin
    Result := AddNodeToGroup(Volume, Node, Group, Mask, Descriptor);
    ReleaseNodeReference(Volume, Node);
  end;
  ReleaseMutex(Volume^.Lock);
end;

{ Volume lock held. }
procedure MarkVolumeGoneLocked(Volume: PVolume);
begin
  Volume^.IsGone := True;
  { Nothing is written back to a disk that is not there; ext keeps
    nodes removed while open on its orphan list, which this skips. }
  Volume^.IsReadOnly := True;
  FinishGoneVolume(Volume);
end;

procedure MarkVolumeGone(Volume: PVolume);
begin
  AcquireMutex(Volume^.Lock);
  MarkVolumeGoneLocked(Volume);
  ReleaseMutex(Volume^.Lock);
end;

{ Volume lock held. }
function VolumeIsBusyLocked(Volume: PVolume): Boolean;
begin
  Result := (Volume^.NodesInUse > 0) or
    ((Volume^.RootNode <> nil) and (Volume^.RootNode^.ReferenceCount > 1));
end;

{ Writes Volume back and marks it gone (it is idle or forced). Volume
  lock held. }
procedure RetireIdleVolumeLocked(Volume: PVolume);
begin
  Volume^.RetiresWhenIdle := False;
  { Written back while it is still there: a gone volume writes nothing. }
  if not Volume^.IsReadOnly and Assigned(Volume^.Driver^.Sync) then
    Volume^.Driver^.Sync(Volume);
  { What it freed goes to the disk too (a gone volume's batch is
    dropped): SendVolumeDiscards flushes the cache first. }
  SendVolumeDiscards(Volume);
  MarkVolumeGoneLocked(Volume);
end;

function RetireVolumeWhenIdle(Volume: PVolume): Boolean;
begin
  if LockVolume(Volume) <> StatusSuccess then
    Exit(True); { gone already }
  Result := not VolumeIsBusyLocked(Volume);
  if Result then
    RetireIdleVolumeLocked(Volume)
  else
    Volume^.RetiresWhenIdle := True;
  ReleaseMutex(Volume^.Lock);
  if Result and (Volume^.Device <> nil) then
    FlushCachedDevice(Volume^.Device);
end;

function RetireVolume(Volume: PVolume; Force: Boolean; out WasBusy: Boolean): TFileSystemStatus;
begin
  WasBusy := False;
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  WasBusy := VolumeIsBusyLocked(Volume);
  if WasBusy and not Force then
  begin
    ReleaseMutex(Volume^.Lock);
    Exit(StatusInUse);
  end;
  RetireIdleVolumeLocked(Volume);
  ReleaseMutex(Volume^.Lock);
  { What the driver wrote is in the cache; it goes to the disk now. }
  if Volume^.Device <> nil then
    FlushCachedDevice(Volume^.Device);
end;

procedure SyncAllVolumes;
var
  Index: Integer;
  Volume: PVolume;
begin
  CallVolumeSyncHooks(nil);
  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if (Volume = nil) or Volume^.IsReadOnly then
      Continue;
    if LockVolume(Volume) <> StatusSuccess then
      Continue;
    Volume^.Driver^.Sync(Volume);
    ReleaseMutex(Volume^.Lock);
  end;
  { Everything written so far reaches the disks; then what the volumes
    freed is discarded. }
  FlushAllCachedDevices;
  SendAllVolumeDiscards;
end;

{ --- For the mount table and the system calls ------------------------- }

{ Resolves Path and keeps the node, the view and the trail. Volume lock
  held on success (of the returned Volume). }
function ResolveWithTrail(Path: PChar; FollowFinalLink: Boolean; out Volume: PVolume; out View: TMountView;
  out Node: PNode; Trail: PNodeTrail): TFileSystemStatus;
var
  RemainingPath: PChar;
begin
  Node := nil;
  View := OwnView;
  Result := SelectVolume(Path, Volume, RemainingPath);
  if Result <> StatusSuccess then
    Exit;
  if Volume = nil then
    Exit(StatusInvalidPath); { the list of volumes is on no volume }
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := ResolveInVolume(Volume, View, RemainingPath, FollowFinalLink, 0, Trail, True, Node);
  if Result <> StatusSuccess then
    ReleaseMutex(Volume^.Lock);
end;

function LocatePath(Path: PChar; FollowFinalLink: Boolean; out Volume: PVolume; out View: TMountView;
  RelativePath: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Trail: PNodeTrail;
  Node: PNode;
begin
  RelativePath[0] := #0;
  View := OwnView;
  Trail := AllocateTrail;
  if Trail = nil then
  begin
    Volume := nil;
    Exit(StatusOutOfMemory);
  end;
  Result := ResolveWithTrail(Path, FollowFinalLink, Volume, View, Node, Trail);
  if Result = StatusSuccess then
  begin
    { The trail runs from the volume's root; the path from the view's. }
    CopyTrailPathBelow(Trail, ViewRootIndex(View.Mount), RelativePath, Capacity);
    if (RelativePath[0] <> #0) and (TextLength(RelativePath) + 2 <= Capacity) then
    begin
      MoveMemory(RelativePath + 1, RelativePath, TextLength(RelativePath) + 1);
      RelativePath[0] := '/';
    end;
    ReleaseNodeReference(Volume, Node);
    ReleaseMutex(Volume^.Lock);
  end;
  FreeTrail(Trail);
end;

type
  TExtendedAttributeOperation = (AttributeGet, AttributeList, AttributeSet, AttributeRemove);

function ExtendedAttributeOperation(Operation: TExtendedAttributeOperation; Path: PChar; FollowLinks: Boolean;
  Name: PChar; Buffer: Pointer; Capacity: LongWord; Flags: LongWord; out Size: LongWord): TFileSystemStatus;
var
  Volume: PVolume;
  View: TMountView;
  Node: PNode;
  Driver: PFileSystemDriver;
begin
  Size := 0;
  Result := ResolveWithTrail(Path, FollowLinks, Volume, View, Node, nil);
  if Result <> StatusSuccess then
    Exit;
  Driver := Volume^.Driver;
  if (Operation in [AttributeSet, AttributeRemove]) and (Volume^.IsReadOnly or IsReadOnlyThrough(Volume, View)) then
    Result := StatusReadOnly
  else
    case Operation of
      AttributeGet:
        if Assigned(Driver^.GetExtendedAttribute) then
          Result := Driver^.GetExtendedAttribute(Node, Name, Buffer, Capacity, Size)
        else
          Result := StatusUnsupported;
      AttributeList:
        if Assigned(Driver^.ListExtendedAttributes) then
          Result := Driver^.ListExtendedAttributes(Node, Buffer, Capacity, Size)
        else
          Result := StatusUnsupported;
      AttributeSet:
        if Assigned(Driver^.SetExtendedAttribute) then
          Result := Driver^.SetExtendedAttribute(Node, Name, Buffer, Capacity, Flags)
        else
          Result := StatusUnsupported;
      AttributeRemove:
        if Assigned(Driver^.SetExtendedAttribute) then
          Result := Driver^.SetExtendedAttribute(Node, Name, nil, 0, ExtendedAttributeReplace)
        else
          Result := StatusUnsupported;
    end;
  ReleaseNodeReference(Volume, Node);
  ReleaseMutex(Volume^.Lock);
end;

function GetPathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar; Buffer: Pointer;
  Capacity: LongWord; out Size: LongWord): TFileSystemStatus;
begin
  Result := ExtendedAttributeOperation(AttributeGet, Path, FollowLinks, Name, Buffer, Capacity, 0, Size);
end;

function ListPathExtendedAttributes(Path: PChar; FollowLinks: Boolean; Buffer: Pointer; Capacity: LongWord;
  out Size: LongWord): TFileSystemStatus;
begin
  Result := ExtendedAttributeOperation(AttributeList, Path, FollowLinks, nil, Buffer, Capacity, 0, Size);
end;

function SetPathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar; Value: Pointer;
  Size: LongWord; Flags: LongWord): TFileSystemStatus;
var
  Ignored: LongWord;
begin
  Result := ExtendedAttributeOperation(AttributeSet, Path, FollowLinks, Name, Value, Size, Flags, Ignored);
end;

function RemovePathExtendedAttribute(Path: PChar; FollowLinks: Boolean; Name: PChar): TFileSystemStatus;
var
  Ignored: LongWord;
begin
  Result := ExtendedAttributeOperation(AttributeRemove, Path, FollowLinks, Name, nil, 0, 0, Ignored);
end;

function ResolveNodeForMount(Path: PChar; out Volume: PVolume; out View: TMountView; out Node: PNode;
  Trail: PNodeTrail): TFileSystemStatus;
begin
  Result := ResolveWithTrail(Path, True, Volume, View, Node, Trail);
  if Result = StatusSuccess then
    ReleaseMutex(Volume^.Lock);
end;

function ResolveDirectoryForMount(Path: PChar; out Volume: PVolume; out View: TMountView; out Node: PNode;
  Trail: PNodeTrail): TFileSystemStatus;
begin
  Result := ResolveWithTrail(Path, True, Volume, View, Node, Trail);
  if Result <> StatusSuccess then
    Exit;
  { The root of a mount may be mounted on too (stacked, see
    FileSystem.Mounts). }
  if Node^.Information.Kind <> NodeKindDirectory then
    Result := StatusNotADirectory;
  if Result <> StatusSuccess then
  begin
    ReleaseNodeReference(Volume, Node);
    Node := nil;
  end;
  ReleaseMutex(Volume^.Lock);
end;

procedure ReleaseNodeOfVolume(Volume: PVolume; Node: PNode);
begin
  AcquireMutex(Volume^.Lock);
  ReleaseNodeReference(Volume, Node);
  ReleaseMutex(Volume^.Lock);
end;

function VolumeIsBusy(Volume: PVolume): Boolean;
begin
  AcquireMutex(Volume^.Lock);
  Result := VolumeIsBusyLocked(Volume);
  ReleaseMutex(Volume^.Lock);
end;

function SyncVolume(Volume: PVolume): TFileSystemStatus;
begin
  CallVolumeSyncHooks(Volume);
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  if not Volume^.IsReadOnly and Assigned(Volume^.Driver^.Sync) then
    Result := Volume^.Driver^.Sync(Volume);
  ReleaseMutex(Volume^.Lock);
  if (Volume^.Device <> nil) and not FlushCachedDevice(Volume^.Device) and (Result = StatusSuccess) then
    Result := StatusIoError;
end;

function SyncFile(OpenedFile: POpenFile; DataOnly: Boolean): TFileSystemStatus;
var
  Volume: PVolume;
  Tag: QWord;
  DeviceFlushed: Boolean;
begin
  if IsRootDirectory(OpenedFile) then
    Exit(StatusSuccess);
  Volume := OpenedFile^.Volume;
  CallFileSyncHooks(Volume, OpenedFile^.Node^.Information.NodeNumber);
  { The volume lock is taken to see the volume is still there and for
    the driver's part (a journal commit); what the file's changes
    dirtied in the cache is written after it, and a change made while
    the lines are written back is not part of this sync. }
  Result := LockVolume(Volume);
  if Result <> StatusSuccess then
    Exit;
  Tag := NodeChangeTag(OpenedFile^.Node);
  DeviceFlushed := False;
  if not Volume^.IsReadOnly and Assigned(Volume^.Driver^.SyncNode) then
    Result := Volume^.Driver^.SyncNode(OpenedFile^.Node, DataOnly, DeviceFlushed);
  ReleaseMutex(Volume^.Lock);
  { Memory volumes keep everything where it is. }
  if (Result <> StatusSuccess) or DeviceFlushed or (Volume^.Device = nil) then
    Exit;
  if not FlushCachedTag(Volume^.Device, Tag) then
    Result := StatusIoError;
end;

procedure RemapOwnerlessNodes(Volume: PVolume);
var
  Entry: PListEntry;
begin
  Entry := Volume^.NodeCache.Next;
  while Entry <> @Volume^.NodeCache do
  begin
    MapOwnerlessNode(NodeFromCacheLink(Entry), False);
    Entry := Entry^.Next;
  end;
end;

end.
