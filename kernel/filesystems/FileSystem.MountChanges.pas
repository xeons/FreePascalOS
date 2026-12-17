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
  Changing a mount in place: its per-mount flags (mount -o
  remount,bind,ro) and where it is (mount --move).

  Per-mount flags (FileSystem.MountTable, MountFlag*) make what is seen
  through one mount read-only, or keep programs on it from starting or
  their set-id bits from counting, the volume left alone. Paths take
  the flags of the mount they last crossed (FileSystem.MountViews);
  open files keep those they were opened with. A mount is made
  read-only only while no file of its volume is open for writing (the
  count is the volume's: which mount a file was opened through is not
  kept), checked with the volume's lock held, the lock an open holds
  from crossing into the volume until it counts itself a writer.

  Moving a mount re-keys its record: the mounts inside it hang from it,
  not from paths, so they come along. As Linux does, a mount cannot be
  moved inside itself; moves out of or into a shared mount, which
  Linux propagates, are refused here.
}
unit FileSystem.MountChanges;

{$mode objfpc}

interface

uses
  FileSystem.Types;

{ The mount whose root Path is (a volume's own mount or a bind mount)
  takes Flags (MountFlag*) for its own. StatusInvalidPath if Path is no
  mount's root; StatusInUse making it read-only while a file of its
  volume is open for writing. }
function ChangeMountFlags(Path: PChar; Flags: LongWord): TFileSystemStatus;
{ Moves the mount whose root SourcePath is to the directory TargetPath
  (stacked on it if that is the root of a mount). StatusInvalidPath if
  SourcePath is no mount's root, TargetPath is inside the mount, or
  either side lies in a shared mount; StatusInUse if TargetPath is the
  root of the namespace. }
function MoveMount(SourcePath, TargetPath: PChar): TFileSystemStatus;

implementation

uses
  Kernel.Mutex,
  FileSystem.NodeTrails,
  FileSystem.MountTable,
  FileSystem.MountNamespaces,
  FileSystem.MountViews,
  FileSystem.MountRecords,
  FileSystem.Mounts,
  FileSystem.Files,
  FileSystem.Watches;

const
  KnownFlags = MountFlagReadOnly or MountFlagNoExecute or MountFlagNoSetId;

{ The volume and view whose root Path is; StatusInvalidPath for a path
  inside one. }
function ResolveMountRoot(Path: PChar; out Volume: PVolume; out View: TMountView): TFileSystemStatus;
var
  Trail: PNodeTrail;
  Node: PNode;
begin
  Volume := nil;
  Trail := AllocateTrail;
  if Trail = nil then
    Exit(StatusOutOfMemory);
  Result := ResolveNodeForMount(Path, Volume, View, Node, Trail);
  if Result = StatusSuccess then
  begin
    if Trail^.Depth - 1 <> ViewRootIndex(View.Mount) then
      Result := StatusInvalidPath;
    ReleaseNodeOfVolume(Volume, Node);
  end;
  FreeTrail(Trail);
end;

function ChangeMountFlags(Path: PChar; Flags: LongWord): TFileSystemStatus;
var
  Volume: PVolume;
  View: TMountView;
  Namespace: PMountNamespace;
  Target: PMountRecord;
begin
  if (Flags and not LongWord(KnownFlags)) <> 0 then
    Exit(StatusInvalidPath);
  Result := ResolveMountRoot(Path, Volume, View);
  if Result <> StatusSuccess then
    Exit;
  Namespace := CurrentMountNamespace;
  LockMountOperations;
  AcquireMutex(Volume^.Lock);
  LockMountRecords;
  Target := nil;
  if not ViewIsCurrent(View) then
    Result := StatusVolumeGone
  else
  begin
    Target := MountOfViewRoot(Namespace, Volume, View);
    if Target = nil then
      Result := StatusInvalidPath
    else if ((Flags and MountFlagReadOnly) <> 0) and ((Target^.Flags and MountFlagReadOnly) = 0) and
            (Volume^.OpenWriters > 0) then
      Result := StatusInUse
    else
      Target^.Flags := Flags;
  end;
  UnlockMountRecords;
  ReleaseMutex(Volume^.Lock);
  UnlockMountOperations;
end;

{ Checks a move of the mount whose root (SourceVolume, SourceView) is to
  the directory TargetNode of (TargetParent, TargetView), and gives the
  record to move. Record lock held. }
function CheckMove(Namespace: PMountNamespace; SourceVolume: PVolume; const SourceView: TMountView;
  TargetParent: PVolume; const TargetView: TMountView; TargetNode: PNode; TargetIsViewRoot: Boolean;
  out Moved: PMountRecord): TFileSystemStatus;
var
  Container: PMountRecord;
begin
  Moved := nil;
  if not ViewIsCurrent(SourceView) or not ViewIsCurrent(TargetView) then
    Exit(StatusVolumeGone);
  Moved := MountOfViewRoot(Namespace, SourceVolume, SourceView);
  if Moved = nil then
    Exit(StatusInvalidPath);
  Container := ContainingRecord(MountRecords, Namespace, Moved^.Parent, Moved^.ParentMount);
  if (Container <> nil) and (Container^.PeerGroup <> 0) then
    Exit(StatusInvalidPath);
  Container := ContainingRecord(MountRecords, Namespace, TargetParent, TargetView.Mount);
  if (Container <> nil) and (Container^.PeerGroup <> 0) then
    Exit(StatusInvalidPath);
  if IsInsideMount(MountRecords, Namespace, TargetParent, TargetView.Mount, Moved) then
    Exit(StatusInvalidPath);
  if TargetIsViewRoot and not MayMountOnViewRoot(Namespace, TargetParent, TargetView) then
    Exit(StatusInUse);
  if FindMountAt(MountRecords, Namespace, TargetParent, TargetView.Mount,
     TargetNode^.Information.NodeNumber) <> nil then
    Exit(StatusInUse);
  Result := StatusSuccess;
end;

{ Tells the watches below Moved's mount point that it leaves.
  Operation lock held. }
procedure ReportLeaving(Namespace: PMountNamespace; Moved: PMountRecord);
var
  WatchTrail: PNodeTrail;
begin
  WatchTrail := AllocateTrail;
  if WatchTrail = nil then
    Exit;
  LockMountRecords;
  CopyTrail(PNodeTrail(Moved^.MountPointTrail), WatchTrail);
  UnlockMountRecords;
  ReportMountDeparture(Namespace, PVolume(Moved^.Parent), WatchTrail);
  FreeTrail(WatchTrail);
end;

{ Re-keys Moved to the new mount point (whose node reference and trail
  pass to it). Operation lock held. }
function Rekey(Moved: PMountRecord; TargetParent: PVolume; TargetView: PMountRecord; TargetNode: PNode;
  TargetTrail: PNodeTrail): TFileSystemStatus;
var
  OldParent: PVolume;
  OldNode: PNode;
  OldTrail: PNodeTrail;
begin
  { Counted on the new parent first: resolution there may find it as
    soon as the record changes. }
  AcquireMutex(TargetParent^.Lock);
  if TargetParent^.IsGone then
  begin
    ReleaseMutex(TargetParent^.Lock);
    Exit(StatusVolumeGone);
  end;
  Inc(TargetParent^.MountsOnVolume);
  ReleaseMutex(TargetParent^.Lock);

  OldParent := PVolume(Moved^.Parent);
  AcquireMutex(OldParent^.Lock);
  LockMountRecords;
  OldNode := PNode(Moved^.MountPointNode);
  OldTrail := PNodeTrail(Moved^.MountPointTrail);
  Moved^.Parent := TargetParent;
  Moved^.ParentMount := TargetView;
  Moved^.MountPointNode := TargetNode;
  Moved^.MountPointNumber := TargetNode^.Information.NodeNumber;
  Moved^.MountPointTrail := TargetTrail;
  UnlockMountRecords;
  Dec(OldParent^.MountsOnVolume);
  ReleaseMutex(OldParent^.Lock);

  ReleaseNodeOfVolume(OldParent, OldNode);
  FreeTrail(OldTrail);
  Result := StatusSuccess;
end;

function MoveMount(SourcePath, TargetPath: PChar): TFileSystemStatus;
var
  SourceVolume: PVolume;
  SourceView: TMountView;
  TargetParent: PVolume;
  TargetView: TMountView;
  TargetNode: PNode;
  TargetTrail: PNodeTrail;
  TargetIsViewRoot: Boolean;
  Namespace: PMountNamespace;
  Moved: PMountRecord;
begin
  Result := ResolveMountRoot(SourcePath, SourceVolume, SourceView);
  if Result <> StatusSuccess then
    Exit;
  TargetTrail := AllocateTrail;
  if TargetTrail = nil then
    Exit(StatusOutOfMemory);
  Result := ResolveDirectoryForMount(TargetPath, TargetParent, TargetView, TargetNode, TargetTrail);
  if Result <> StatusSuccess then
  begin
    FreeTrail(TargetTrail);
    Exit;
  end;
  TargetIsViewRoot := TargetTrail^.Depth - 1 = ViewRootIndex(TargetView.Mount);

  Namespace := CurrentMountNamespace;
  LockMountOperations;
  LockMountRecords;
  Result := CheckMove(Namespace, SourceVolume, SourceView, TargetParent, TargetView, TargetNode,
    TargetIsViewRoot, Moved);
  UnlockMountRecords;
  if Result = StatusSuccess then
  begin
    ReportLeaving(Namespace, Moved);
    Result := Rekey(Moved, TargetParent, TargetView.Mount, TargetNode, TargetTrail);
  end;
  if Result = StatusSuccess then
    ReportMount(Moved)
  else
  begin
    ReleaseNodeOfVolume(TargetParent, TargetNode);
    FreeTrail(TargetTrail);
  end;
  UnlockMountOperations;
end;

end.
