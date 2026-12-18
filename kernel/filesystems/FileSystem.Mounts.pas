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
  Mounting, bind mounts, propagation, namespaces and unmounting.

  Every volume is in the list of volumes (FileSystem.Volumes, the
  namespace root /volumes); it may also be mounted on a directory, such
  as a memory volume on the system volume's /tmp or a USB disk on
  /mnt/usb, and a folder may be shown on another directory too (a bind
  mount). The records are in FileSystem.MountTable, read through
  FileSystem.MountViews; each belongs to a mount namespace
  (FileSystem.MountNamespaces). A record holds a reference to its mount
  point's node, so the directory can be neither removed nor renamed
  (FileSystem.Files), and a bind mount one to the folder it shows.

  Propagation follows Linux: a mount made or taken away inside a shared
  mount happens in its peers and slaves too (each copy a bind of the
  same volume's root where the volume is mounted already in that
  namespace). A bind mount of a shared mount is its peer, of a slave a
  slave of the same master; a namespace copy keeps every record's
  propagation, so shared mounts are peers across namespaces.

  Unmounting a mount point takes its record away (and the copies
  propagation made of it). When it was the volume's own mount and the
  volume has no other mount anywhere, the volume itself goes, as before
  namespaces: written back, taken off the list and marked gone (an
  unplugged disk's volumes go the same way, FileSystem.Files.
  MarkVolumeGone); open files of a forced unmount fail from then on and
  the driver data goes when the last of them is closed. Unmounting
  /volumes/NAME takes the volume away with all its mounts (refused
  while it is mounted elsewhere, unless forced). The system volume is
  never unmounted.

  Locking: the operation lock (FileSystem.MountRecords) serializes every change of the table, so the
  records cannot go while one is made; the volume locks and the record
  lock (FileSystem.MountViews) are taken inside it, never the other way
  round. A record is entered and taken out with the parent volume's
  lock held, so path resolution (which looks mounts up with it held)
  never sees one half made.
}
unit FileSystem.Mounts;

{$mode objfpc}

interface

uses
  FileSystem.Types,
  FileSystem.MountTable,
  FileSystem.MountNamespaces,
  FileSystem.MountViews;

procedure InitializeMounts;

{ Mounts Child (a volume on the list) on the directory at the kernel
  path Path, in the caller's namespace; on the root of a mount, the new
  one is stacked on it. StatusInUse if Child is mounted in this
  namespace already, or the directory is the root of the namespace (or
  of a volume mounted nowhere); StatusInvalidPath if the directory is
  on Child or reached through it; StatusNoSpace if the table is full. }
function MountAtDirectory(Child: PVolume; Path: PChar): TFileSystemStatus;
{ Shows the folder at SourcePath on the directory at TargetPath too
  (mount --bind), with the per-mount Flags (MountFlag*); with Recursive
  the mounts inside it come along (--rbind). StatusInvalidPath for an
  unbindable source. }
function BindAtDirectory(SourcePath, TargetPath: PChar; Recursive: Boolean; Flags: LongWord): TFileSystemStatus;
{ Unmounts what is mounted at Path (a mount point or /volumes/NAME; see
  above). StatusInvalidPath if Path is no mount's root; StatusInUse
  while something is mounted inside it, or (not Force) while the volume
  is busy. Lazy takes the mount and everything mounted inside it away
  at once, busy or not, and a volume left mounted nowhere goes when it
  is no longer in use (umount -l). Volume gets the volume mounted
  there. }
function UnmountAtPath(Path: PChar; Force, Lazy: Boolean; out Volume: PVolume): TFileSystemStatus;
{ For FileSystem.MountChanges: the record whose root (Volume, View) is
  in Namespace (a bind mount, or the volume's primary mount); nil if
  none. Record lock held. }
function MountOfViewRoot(Namespace: PMountNamespace; Volume: PVolume; const View: TMountView): PMountRecord;
{ The same: a mount may be made on the root of a view only if that view
  is mounted somewhere (it is stacked on that mount). Record lock held. }
function MayMountOnViewRoot(Namespace: PMountNamespace; Volume: PVolume; const View: TMountView): Boolean;
{ The volume whose mount Path is the root of (a mount point, a bind
  mount, /volumes/NAME); StatusInvalidPath for a path inside one. }
function VolumeAtMountRoot(Path: PChar; out Volume: PVolume): TFileSystemStatus;
{ Takes Volume away with all its mounts (see above): StatusInUse while
  busy and not Force. }
function UnmountVolume(Volume: PVolume; Force: Boolean): TFileSystemStatus;
{ Changes the propagation of the mount whose root Path is (and with
  Recursive of every mount inside it). }
function ChangeMountPropagation(Path: PChar; Change: TPropagationChange; Recursive: Boolean): TFileSystemStatus;

{ Volume went away (its disk was unplugged): its mounts are forgotten,
  and so are the mounts on it (those volumes stay on the list). }
procedure ForgetMountsOfVolume(Volume: PVolume);

{ A new namespace with Source's mounts (see above), with one reference;
  nil if memory or the table ran out. }
function CopyMountNamespace(Source: PMountNamespace): PMountNamespace;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  FileSystem.NodeTrails,
  FileSystem.MountRecords,
  FileSystem.Files,
  FileSystem.Volumes,
  FileSystem.Watches,
  Debug.Output;

procedure TakeDownNamespace(Namespace: PMountNamespace); forward;

procedure InitializeMounts;
begin
  InitializeMountNamespaces;
  InitializeMountViews;
  InitializeMountRecords;
  SetNamespaceEndHook(@TakeDownNamespace);
end;

{ --- Propagation ---------------------------------------------------------- }

type
  TPropagationCopy = record
    Target: PMountRecord;
    Namespace: PMountNamespace;
    View: PMountRecord;
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    MakesPrimary: Boolean;
  end;
  TPropagationCopies = record
    Count: Integer;
    Items: array[0..MaximumMounts - 1] of TPropagationCopy;
  end;

{ Where a mount made at New (whose mount point is in Container's view)
  is copied to, and with which propagation. Record lock held. }
procedure PlanPropagation(Container, New: PMountRecord; out Copies: TPropagationCopies);
var
  Targets: TMountRecordList;
  Index: Integer;
  Target: PMountRecord;
  Found: Integer;
  Copy: ^TPropagationCopy;
begin
  Copies.Count := 0;
  PropagationTargets(MountRecords, Container, Targets);
  for Index := 0 to Targets.Count - 1 do
  begin
    Target := Targets.Items[Index];
    { A view of the same volume that shows the mount point (a bind's
      folder must hold it, and not be it). }
    if (Target = New) or (Target^.Child <> New^.Parent) then
      Continue;
    if Target^.Kind = MountKindBind then
    begin
      Found := FindInTrail(PNodeTrail(New^.MountPointTrail), Target^.RootNumber);
      if (Found < 0) or (Found = PNodeTrail(New^.MountPointTrail)^.Depth - 1) then
        Continue;
    end;
    if FindMountAt(MountRecords, Target^.Namespace, New^.Parent, ViewOf(Target), New^.MountPointNumber) <> nil then
      Continue;
    Copy := @Copies.Items[Copies.Count];
    Copy^.Target := Target;
    Copy^.Namespace := PMountNamespace(Target^.Namespace);
    Copy^.View := ViewOf(Target);
    PropagatedGroups(MountRecords, Container, Target, New^.PeerGroup, Copy^.PeerGroup, Copy^.MasterGroup);
    Copy^.MakesPrimary := (New^.Kind = MountKindVolume) and
      (FindPrimaryMount(MountRecords, Target^.Namespace, New^.Child) = nil);
    Inc(Copies.Count);
  end;
end;

{ Makes the copies propagation asks for of New, made inside Container
  (operation lock held). }
procedure PropagateMount(Container, New: PMountRecord);
var
  Copies: TPropagationCopies;
  Index: Integer;
  Parts: TRecordParts;
  SourceRoot: PNode;
  SourceRootTrail: PNodeTrail;
begin
  if (Container = nil) or (Container^.PeerGroup = 0) then
    Exit;
  SourceRootTrail := AllocateTrail;
  if SourceRootTrail = nil then
    Exit;
  LockMountRecords;
  { The new mount and its copies are peers (of the source's group, for
    a bind mount of a shared mount). }
  if New^.PeerGroup = 0 then
    New^.PeerGroup := NewPeerGroup(MountRecords);
  PlanPropagation(Container, New, Copies);
  if New^.Kind = MountKindBind then
  begin
    SourceRoot := PNode(New^.RootNode);
    CopyTrail(PNodeTrail(New^.RootTrail), SourceRootTrail);
  end
  else
  begin
    SourceRoot := PVolume(New^.Child)^.RootNode;
    StartTrail(SourceRootTrail, SourceRoot^.Information.NodeNumber);
  end;
  UnlockMountRecords;

  for Index := 0 to Copies.Count - 1 do
  begin
    FillMemory(@Parts, SizeOf(Parts), 0);
    Parts.Namespace := Copies.Items[Index].Namespace;
    Parts.Parent := PVolume(New^.Parent);
    Parts.ParentMount := Copies.Items[Index].View;
    Parts.Child := PVolume(New^.Child);
    Parts.PeerGroup := Copies.Items[Index].PeerGroup;
    Parts.MasterGroup := Copies.Items[Index].MasterGroup;
    Parts.Flags := New^.Flags;
    if Copies.Items[Index].MakesPrimary then
      Parts.Kind := MountKindVolume
    else
    begin
      Parts.Kind := MountKindBind;
      ReferenceNodeOfVolume(Parts.Child, SourceRoot);
      Parts.RootNode := SourceRoot;
      Parts.RootTrail := DuplicateTrail(SourceRootTrail);
    end;
    ReferenceNodeOfVolume(Parts.Parent, PNode(New^.MountPointNode));
    Parts.MountPointNode := PNode(New^.MountPointNode);
    LockMountRecords;
    Parts.MountPointTrail := DuplicateTrail(PNodeTrail(New^.MountPointTrail));
    UnlockMountRecords;
    if (Parts.MountPointTrail = nil) or ((Parts.Kind = MountKindBind) and (Parts.RootTrail = nil)) then
      ReleaseParts(Parts)
    else
      InsertRecord(Parts);
  end;
  FreeTrail(SourceRootTrail);
end;

{ --- Mounting ------------------------------------------------------------- }

function MountOfViewRoot(Namespace: PMountNamespace; Volume: PVolume; const View: TMountView): PMountRecord;
begin
  if View.Mount <> nil then
    Result := View.Mount
  else
    Result := FindPrimaryMount(MountRecords, Namespace, Volume);
end;

function MayMountOnViewRoot(Namespace: PMountNamespace; Volume: PVolume; const View: TMountView): Boolean;
begin
  Result := MountOfViewRoot(Namespace, Volume, View) <> nil;
end;

{ True if Trail (from Volume's root) ends at the root of View. }
function EndsAtViewRoot(Trail: PNodeTrail; const View: TMountView): Boolean;
begin
  Result := Trail^.Depth - 1 = ViewRootIndex(View.Mount);
end;

{ True if Path is where Child is mounted already in the caller's
  namespace (mount again with other options). }
function IsMountedThereAlready(Child: PVolume; Path: PChar): Boolean;
var
  Trail: PNodeTrail;
  Found: PVolume;
  View: TMountView;
  Node: PNode;
begin
  Result := False;
  Trail := AllocateTrail;
  if Trail = nil then
    Exit;
  if ResolveNodeForMount(Path, Found, View, Node, Trail) = StatusSuccess then
  begin
    Result := (Found = Child) and (View.Mount = nil) and (Node = Child^.RootNode);
    ReleaseNodeOfVolume(Found, Node);
    if Result then
    begin
      LockMountRecords;
      Result := FindPrimaryMount(MountRecords, CurrentMountNamespace, Child) <> nil;
      UnlockMountRecords;
    end;
  end;
  FreeTrail(Trail);
end;

function MountAtDirectory(Child: PVolume; Path: PChar): TFileSystemStatus;
var
  Parts: TRecordParts;
  View: TMountView;
  Trail: PNodeTrail;
  Container: PMountRecord;
  New: PMountRecord;
  Namespace: PMountNamespace;
  IsViewRoot: Boolean;
begin
  if IsMountedThereAlready(Child, Path) then
    Exit(StatusSuccess);
  Trail := AllocateTrail;
  if Trail = nil then
    Exit(StatusOutOfMemory);
  FillMemory(@Parts, SizeOf(Parts), 0);
  Result := ResolveDirectoryForMount(Path, Parts.Parent, View, Parts.MountPointNode, Trail);
  if Result <> StatusSuccess then
  begin
    FreeTrail(Trail);
    Exit;
  end;
  IsViewRoot := EndsAtViewRoot(Trail, View);
  Namespace := CurrentMountNamespace;
  Parts.Kind := MountKindVolume;
  Parts.Namespace := Namespace;
  Parts.ParentMount := View.Mount;
  Parts.MountPointTrail := Trail;
  Parts.Child := Child;

  LockMountOperations;
  LockMountRecords;
  Container := nil;
  if Child^.IsGone then
    Result := StatusVolumeGone
  else if not ViewIsCurrent(View) then
    Result := StatusVolumeGone
  else if FindPrimaryMount(MountRecords, Namespace, Child) <> nil then
    Result := StatusInUse
  else if IsViewRoot and not MayMountOnViewRoot(Namespace, Parts.Parent, View) then
    Result := StatusInUse
  else if IsMountedBelow(MountRecords, Namespace, Parts.Parent, View.Mount, Child) then
    Result := StatusInvalidPath
  else if FindMountAt(MountRecords, Namespace, Parts.Parent, View.Mount,
          Parts.MountPointNode^.Information.NodeNumber) <> nil then
    Result := StatusInUse
  else
    Container := ContainingRecord(MountRecords, Namespace, Parts.Parent, View.Mount);
  UnlockMountRecords;
  if Result = StatusSuccess then
  begin
    New := InsertRecord(Parts);
    if New = nil then
      Result := StatusNoSpace
    else
      PropagateMount(Container, New);
  end
  else
    ReleaseParts(Parts);
  UnlockMountOperations;
end;

{ --- Bind mounts ------------------------------------------------------------ }

{ The node and trail (from Child's root) of what MountRecord shows: a
  bind's folder or the volume's root, with a new node reference; False
  if memory ran out. Record lock not held. }
function TakeShownRoot(MountRecord: PMountRecord; out Node: PNode; out Trail: PNodeTrail): Boolean;
var
  Child: PVolume;
begin
  Child := PVolume(MountRecord^.Child);
  Trail := AllocateTrail;
  if Trail = nil then
  begin
    Node := nil;
    Exit(False);
  end;
  LockMountRecords;
  if MountRecord^.Kind = MountKindBind then
  begin
    Node := PNode(MountRecord^.RootNode);
    CopyTrail(PNodeTrail(MountRecord^.RootTrail), Trail);
  end
  else
  begin
    Node := Child^.RootNode;
    StartTrail(Trail, Node^.Information.NodeNumber);
  end;
  UnlockMountRecords;
  ReferenceNodeOfVolume(Child, Node);
  Result := True;
end;

{ Copies into the view NewView the mounts of Namespace in the view
  (SourceVolume, SourceView) whose mount points lie below the folder
  numbered Below (any, if Below is 0), and recursively those inside
  them (rbind). Unbindable mounts are left out. Operation lock held. }
procedure CopySubmounts(Namespace: PMountNamespace; SourceVolume: PVolume; SourceView: PMountRecord;
  Below: QWord; NewView: PMountRecord; Depth: Integer);
var
  Index: Integer;
  Candidate: PMountRecord;
  Parts: TRecordParts;
  Copy: PMountRecord;
  InnerView: PMountRecord;
  InnerVolume: PVolume;
  Snapshot: TMountRecordList;
begin
  if Depth > MaximumMounts then
    Exit;
  Snapshot.Count := 0;
  LockMountRecords;
  for Index := 0 to MaximumMounts - 1 do
  begin
    Candidate := @MountRecords.Records[Index];
    if Candidate^.InUse and (Candidate^.Kind <> MountKindTop) and (Candidate^.Namespace = Namespace) and
       (Candidate^.Parent = Pointer(SourceVolume)) and (Candidate^.ParentMount = SourceView) and
       not Candidate^.IsUnbindable and
       ((Below = 0) or (FindInTrail(PNodeTrail(Candidate^.MountPointTrail), Below) >= 0)) then
    begin
      Snapshot.Items[Snapshot.Count] := Candidate;
      Inc(Snapshot.Count);
    end;
  end;
  UnlockMountRecords;

  for Index := 0 to Snapshot.Count - 1 do
  begin
    Candidate := Snapshot.Items[Index];
    FillMemory(@Parts, SizeOf(Parts), 0);
    Parts.Kind := MountKindBind;
    Parts.Namespace := Namespace;
    Parts.Parent := SourceVolume;
    Parts.ParentMount := NewView;
    Parts.Child := PVolume(Candidate^.Child);
    Parts.PeerGroup := Candidate^.PeerGroup;
    Parts.MasterGroup := Candidate^.MasterGroup;
    Parts.Flags := Candidate^.Flags;
    ReferenceNodeOfVolume(SourceVolume, PNode(Candidate^.MountPointNode));
    Parts.MountPointNode := PNode(Candidate^.MountPointNode);
    LockMountRecords;
    Parts.MountPointTrail := DuplicateTrail(PNodeTrail(Candidate^.MountPointTrail));
    UnlockMountRecords;
    if not TakeShownRoot(Candidate, Parts.RootNode, Parts.RootTrail) or (Parts.MountPointTrail = nil) then
    begin
      ReleaseParts(Parts);
      Continue;
    end;
    Copy := InsertRecord(Parts);
    if Copy = nil then
      Continue;
    { What is mounted inside the original comes along, in the copy's
      view. }
    InnerVolume := PVolume(Candidate^.Child);
    if Candidate^.Kind = MountKindBind then
      InnerView := Candidate
    else
      InnerView := nil;
    CopySubmounts(Namespace, InnerVolume, InnerView, 0, Copy, Depth + 1);
  end;
end;

function BindAtDirectory(SourcePath, TargetPath: PChar; Recursive: Boolean; Flags: LongWord): TFileSystemStatus;
var
  Parts: TRecordParts;
  SourceView: TMountView;
  TargetView: TMountView;
  SourceTrail: PNodeTrail;
  TargetTrail: PNodeTrail;
  SourceRecord: PMountRecord;
  Container: PMountRecord;
  New: PMountRecord;
  Namespace: PMountNamespace;
  RootNumber: QWord;
  IsViewRoot: Boolean;
begin
  FillMemory(@Parts, SizeOf(Parts), 0);
  IsViewRoot := False;
  SourceTrail := AllocateTrail;
  TargetTrail := AllocateTrail;
  if (SourceTrail = nil) or (TargetTrail = nil) then
  begin
    FreeTrail(SourceTrail);
    FreeTrail(TargetTrail);
    Exit(StatusOutOfMemory);
  end;
  Parts.RootTrail := SourceTrail;
  Parts.MountPointTrail := TargetTrail;
  Result := ResolveNodeForMount(SourcePath, Parts.Child, SourceView, Parts.RootNode, SourceTrail);
  if Result = StatusSuccess then
  begin
    if Parts.RootNode^.Information.Kind <> NodeKindDirectory then
      Result := StatusNotADirectory
    else
    begin
      Result := ResolveDirectoryForMount(TargetPath, Parts.Parent, TargetView, Parts.MountPointNode, TargetTrail);
      if Result = StatusSuccess then
        IsViewRoot := EndsAtViewRoot(TargetTrail, TargetView);
    end;
  end;
  if Result <> StatusSuccess then
  begin
    ReleaseParts(Parts);
    Exit;
  end;

  Namespace := CurrentMountNamespace;
  Parts.Kind := MountKindBind;
  Parts.Namespace := Namespace;
  Parts.ParentMount := TargetView.Mount;
  Parts.Flags := Flags;
  RootNumber := Parts.RootNode^.Information.NodeNumber;

  LockMountOperations;
  LockMountRecords;
  Container := nil;
  SourceRecord := ContainingRecord(MountRecords, Namespace, Parts.Child, SourceView.Mount);
  if not ViewIsCurrent(SourceView) or not ViewIsCurrent(TargetView) then
    Result := StatusVolumeGone
  else if (SourceRecord <> nil) and SourceRecord^.IsUnbindable then
    Result := StatusInvalidPath
  else if IsViewRoot and not MayMountOnViewRoot(Namespace, Parts.Parent, TargetView) then
    Result := StatusInUse
  else if FindMountAt(MountRecords, Namespace, Parts.Parent, TargetView.Mount,
          Parts.MountPointNode^.Information.NodeNumber) <> nil then
    Result := StatusInUse
  else
  begin
    Container := ContainingRecord(MountRecords, Namespace, Parts.Parent, TargetView.Mount);
    { A bind of a shared mount is its peer, of a slave a slave of the
      same master (Linux's rules). }
    if SourceRecord <> nil then
    begin
      Parts.PeerGroup := SourceRecord^.PeerGroup;
      Parts.MasterGroup := SourceRecord^.MasterGroup;
    end;
  end;
  UnlockMountRecords;
  if Result = StatusSuccess then
  begin
    New := InsertRecord(Parts);
    if New = nil then
      Result := StatusNoSpace
    else
    begin
      if Recursive then
        CopySubmounts(Namespace, PVolume(New^.Child), SourceView.Mount, RootNumber, New, 0);
      PropagateMount(Container, New);
    end;
  end
  else
    ReleaseParts(Parts);
  UnlockMountOperations;
end;

{ --- Unmounting ------------------------------------------------------------ }

{ UnmountVolume with Operation lock held. }
function UnmountVolumeLocked(Volume: PVolume; Force: Boolean): TFileSystemStatus;
var
  Busy: Boolean;
  MountsOn: Integer;
begin
  if Volume = SystemVolume then
    Exit(StatusInUse);
  { Mounts on the volume are made and undone under the operation lock, so
    none appears meanwhile. }
  LockMountRecords;
  MountsOn := CountMountsOn(MountRecords, Volume);
  UnlockMountRecords;
  if MountsOn > 0 then
    Exit(StatusInUse);
  { The idle check and marking the volume gone happen in one hold of its
    lock: nothing opened in between slips through. }
  Result := RetireVolume(Volume, Force, Busy);
  if Result <> StatusSuccess then
  begin
    { Gone already (its disk was unplugged): nothing left to do. }
    if Result = StatusVolumeGone then
      Result := StatusSuccess;
    Exit;
  end;
  DetachSelected(@SelectChildOf, Volume);
  if RemoveVolumeFromList(Volume) then
  begin
    RememberLingeringVolume(Volume);
    ReportUnmount(Volume, Busy);
    ReportVolumeDeparture(Volume);
  end;
end;

function UnmountVolume(Volume: PVolume; Force: Boolean): TFileSystemStatus;
begin
  LockMountOperations;
  Result := UnmountVolumeLocked(Volume, Force);
  UnlockMountOperations;
end;

{ The copies propagation made of Removed (still in the table), which go
  with it. Record lock held. }
procedure PlanUnmountPropagation(Removed: PMountRecord; out Victims: TMountRecordList);
var
  Container: PMountRecord;
  Targets: TMountRecordList;
  Index: Integer;
  Candidate: PMountRecord;
begin
  Victims.Count := 0;
  Container := ContainingRecord(MountRecords, Removed^.Namespace, Removed^.Parent, Removed^.ParentMount);
  PropagationTargets(MountRecords, Container, Targets);
  for Index := 0 to Targets.Count - 1 do
  begin
    if Targets.Items[Index]^.Child <> Removed^.Parent then
      Continue;
    Candidate := FindMountAt(MountRecords, Targets.Items[Index]^.Namespace, Removed^.Parent,
      ViewOf(Targets.Items[Index]), Removed^.MountPointNumber);
    if (Candidate <> nil) and (Candidate <> Removed) and (Candidate^.Child = Removed^.Child) and
       not HasDependents(Candidate) and (Victims.Count < MaximumMounts) then
    begin
      Victims.Items[Victims.Count] := Candidate;
      Inc(Victims.Count);
    end;
  end;
end;

function VolumeAtMountRoot(Path: PChar; out Volume: PVolume): TFileSystemStatus;
var
  Trail: PNodeTrail;
  View: TMountView;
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

type
  PMountRecordList = ^TMountRecordList;

procedure CollectInside(MountRecord: PMountRecord; var List: TMountRecordList; Depth: Integer); forward;

function SelectListed(MountRecord: PMountRecord; Context: Pointer): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to PMountRecordList(Context)^.Count - 1 do
    if PMountRecordList(Context)^.Items[Index] = MountRecord then
      Exit(True);
  Result := False;
end;

procedure AddToList(var List: TMountRecordList; MountRecord: PMountRecord);
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    if List.Items[Index] = MountRecord then
      Exit;
  if List.Count < MaximumMounts then
  begin
    List.Items[List.Count] := MountRecord;
    Inc(List.Count);
  end;
end;

{ Takes Volume off the list and retires it, now or once it is idle.
  Operation lock held. }
procedure RetireLazily(Volume: PVolume);
begin
  if not RemoveVolumeFromList(Volume) then
    Exit;
  RememberLingeringVolume(Volume);
  ReportVolumeDeparture(Volume);
  if RetireVolumeWhenIdle(Volume) then
    ReportUnmount(Volume, False)
  else
    ReportLazyUnmount(Volume);
end;

{ umount -l: Target (nil: every mount of Volume, for /volumes/NAME, which
  is refused while something is mounted on Volume) goes with what is
  mounted inside it and the copies propagation made of it, busy or not;
  each volume left mounted nowhere, with nothing mounted on it, goes
  when it is no longer in use. Operation lock held. }
function UnmountLazily(Volume: PVolume; Target: PMountRecord): TFileSystemStatus;
var
  Gone: TMountRecordList;
  Victims: TMountRecordList;
  Volumes: array[0..MaximumMounts - 1] of PVolume;
  VolumeCountFound: Integer;
  Index: Integer;
  Search: Integer;
  Child: PVolume;
  Known: Boolean;
  Retires: Boolean;
begin
  if Volume = SystemVolume then
    Exit(StatusInUse);
  Gone.Count := 0;
  VolumeCountFound := 0;
  LockMountRecords;
  if Target = nil then
  begin
    if CountMountsOn(MountRecords, Volume) > 0 then
    begin
      UnlockMountRecords;
      Exit(StatusInUse);
    end;
    for Index := 0 to MaximumMounts - 1 do
      if MountRecords.Records[Index].InUse and (MountRecords.Records[Index].Child = Pointer(Volume)) then
        AddToList(Gone, @MountRecords.Records[Index]);
    Volumes[0] := Volume;
    VolumeCountFound := 1;
  end
  else
  begin
    PlanUnmountPropagation(Target, Victims);
    AddToList(Gone, Target);
    CollectInside(Target, Gone, 0);
    for Index := 0 to Victims.Count - 1 do
      AddToList(Gone, Victims.Items[Index]);
    { The volumes that may be left mounted nowhere. }
    for Index := 0 to Gone.Count - 1 do
    begin
      if Gone.Items[Index]^.Kind <> MountKindVolume then
        Continue;
      Child := PVolume(Gone.Items[Index]^.Child);
      Known := False;
      for Search := 0 to VolumeCountFound - 1 do
        if Volumes[Search] = Child then
          Known := True;
      if not Known then
      begin
        Volumes[VolumeCountFound] := Child;
        Inc(VolumeCountFound);
      end;
    end;
  end;
  UnlockMountRecords;

  DetachSelected(@SelectListed, @Gone);
  for Index := 0 to VolumeCountFound - 1 do
  begin
    Child := Volumes[Index];
    LockMountRecords;
    Retires := (Child <> SystemVolume) and (CountMountsOf(MountRecords, Child) = 0) and
      (CountMountsOn(MountRecords, Child) = 0);
    UnlockMountRecords;
    if Retires then
      RetireLazily(Child);
  end;
  Result := StatusSuccess;
end;

function UnmountAtPath(Path: PChar; Force, Lazy: Boolean; out Volume: PVolume): TFileSystemStatus;
var
  Trail: PNodeTrail;
  View: TMountView;
  Node: PNode;
  IsViewRoot: Boolean;
  Namespace: PMountNamespace;
  Target: PMountRecord;
  Victims: TMountRecordList;
  Remaining: Integer;
  Index: Integer;
  Container: PMountRecord;
begin
  Volume := nil;
  Trail := AllocateTrail;
  if Trail = nil then
    Exit(StatusOutOfMemory);
  Result := ResolveNodeForMount(Path, Volume, View, Node, Trail);
  if Result = StatusSuccess then
  begin
    IsViewRoot := Trail^.Depth - 1 = ViewRootIndex(View.Mount);
    ReleaseNodeOfVolume(Volume, Node);
    if not IsViewRoot then
      Result := StatusInvalidPath; { only the root of a mount names it }
  end;
  FreeTrail(Trail);
  if Result <> StatusSuccess then
    Exit;

  Namespace := CurrentMountNamespace;
  LockMountOperations;
  LockMountRecords;
  Target := nil;
  Remaining := 0;
  Victims.Count := 0;
  if not ViewIsCurrent(View) then
    Result := StatusVolumeGone
  else
  begin
    Target := MountOfViewRoot(Namespace, Volume, View);
    { A lazy unmount takes what is inside along (UnmountLazily). }
    if not Lazy and (Target <> nil) and HasDependents(Target) then
      Result := StatusInUse
    else if not Lazy and (Target <> nil) then
    begin
      PlanUnmountPropagation(Target, Victims);
      { Records that show the volume when these are gone. }
      Remaining := CountMountsOf(MountRecords, Volume) - 1 - Victims.Count;
    end;
  end;
  UnlockMountRecords;

  if (Result = StatusSuccess) and Lazy then
    Result := UnmountLazily(Volume, Target)
  else if Result = StatusSuccess then
  begin
    if Target = nil then
      { /volumes/NAME: the volume goes. }
      Result := UnmountVolumeLocked(Volume, Force)
    else if (Target^.Kind = MountKindVolume) and (Remaining <= 0) then
    begin
      { The volume's last mount: the copies propagation made (which
        hold its root) go first, then the volume; if it is busy, they
        are made again. }
      for Index := 0 to Victims.Count - 1 do
        DetachRecord(Victims.Items[Index]);
      Result := UnmountVolumeLocked(Volume, Force);
      if (Result <> StatusSuccess) and (Victims.Count > 0) then
      begin
        LockMountRecords;
        Container := ContainingRecord(MountRecords, Namespace, Target^.Parent, Target^.ParentMount);
        UnlockMountRecords;
        PropagateMount(Container, Target);
      end;
    end
    else
    begin
      for Index := 0 to Victims.Count - 1 do
        DetachRecord(Victims.Items[Index]);
      DetachRecord(Target);
    end;
  end;
  UnlockMountOperations;
end;

procedure ForgetMountsOfVolume(Volume: PVolume);
begin
  LockMountOperations;
  DetachSelected(@SelectParentOrChildOf, Volume);
  UnlockMountOperations;
end;

{ --- Propagation changes ------------------------------------------------------- }

{ The record a propagation change at the root of (Volume, View) is made
  to; for a volume mounted nowhere its top record, made if need be.
  Operation lock held. }
function RecordForPropagation(Namespace: PMountNamespace; Volume: PVolume; const View: TMountView): PMountRecord;
var
  Parts: TRecordParts;
begin
  LockMountRecords;
  Result := ContainingRecord(MountRecords, Namespace, Volume, View.Mount);
  UnlockMountRecords;
  if Result <> nil then
    Exit;
  FillMemory(@Parts, SizeOf(Parts), 0);
  Parts.Kind := MountKindTop;
  Parts.Namespace := Namespace;
  Parts.Child := Volume;
  Result := InsertRecord(Parts);
end;

{ Every record in the view MountRecord gives (and inside those). Record
  lock held. }
procedure CollectInside(MountRecord: PMountRecord; var List: TMountRecordList; Depth: Integer);
var
  Index: Integer;
  Other: PMountRecord;
begin
  if Depth > MaximumMounts then
    Exit;
  for Index := 0 to MaximumMounts - 1 do
  begin
    Other := @MountRecords.Records[Index];
    if not Other^.InUse or (Other = MountRecord) or (Other^.Kind = MountKindTop) or
       (Other^.Namespace <> MountRecord^.Namespace) then
      Continue;
    if (Other^.ParentMount = MountRecord) or
       ((MountRecord^.Kind <> MountKindBind) and (Other^.ParentMount = nil) and
        (Other^.Parent = MountRecord^.Child)) then
      if List.Count < MaximumMounts then
      begin
        List.Items[List.Count] := Other;
        Inc(List.Count);
        CollectInside(Other, List, Depth + 1);
      end;
  end;
end;

function ChangeMountPropagation(Path: PChar; Change: TPropagationChange; Recursive: Boolean): TFileSystemStatus;
var
  Trail: PNodeTrail;
  Volume: PVolume;
  View: TMountView;
  Node: PNode;
  IsViewRoot: Boolean;
  Namespace: PMountNamespace;
  Target: PMountRecord;
  List: TMountRecordList;
  Index: Integer;
begin
  Trail := AllocateTrail;
  if Trail = nil then
    Exit(StatusOutOfMemory);
  Result := ResolveNodeForMount(Path, Volume, View, Node, Trail);
  if Result = StatusSuccess then
  begin
    IsViewRoot := Trail^.Depth - 1 = ViewRootIndex(View.Mount);
    ReleaseNodeOfVolume(Volume, Node);
    if not IsViewRoot then
      Result := StatusInvalidPath;
  end;
  FreeTrail(Trail);
  if Result <> StatusSuccess then
    Exit;

  Namespace := CurrentMountNamespace;
  LockMountOperations;
  Target := RecordForPropagation(Namespace, Volume, View);
  if Target = nil then
    Result := StatusNoSpace
  else
  begin
    LockMountRecords;
    List.Count := 1;
    List.Items[0] := Target;
    if Recursive then
      CollectInside(Target, List, 0);
    for Index := 0 to List.Count - 1 do
      ChangePropagation(MountRecords, List.Items[Index], Change);
    UnlockMountRecords;
  end;
  UnlockMountOperations;
end;

{ --- Namespaces ------------------------------------------------------------ }

function CopyMountNamespace(Source: PMountNamespace): PMountNamespace;
var
  Originals: TMountRecordList;
  Copies: array[0..MaximumMounts - 1] of PMountRecord;
  Index: Integer;
  Search: Integer;
  Original: PMountRecord;
  Parts: TRecordParts;
  Failed: Boolean;
begin
  Result := NewMountNamespace;
  if Result = nil then
    Exit;
  LockMountOperations;
  { Parents before what hangs from them: the table is searched in
    rounds, a record being taken once its view's record is copied. }
  Originals.Count := 0;
  LockMountRecords;
  for Index := 0 to MaximumMounts - 1 do
  begin
    Original := @MountRecords.Records[Index];
    if Original^.InUse and (Original^.Namespace = Pointer(Source)) then
    begin
      Originals.Items[Originals.Count] := Original;
      Inc(Originals.Count);
    end;
  end;
  UnlockMountRecords;

  Failed := False;
  for Index := 0 to Originals.Count - 1 do
    Copies[Index] := nil;
  for Index := 0 to Originals.Count - 1 do
  begin
    Original := Originals.Items[Index];
    FillMemory(@Parts, SizeOf(Parts), 0);
    Parts.Kind := Original^.Kind;
    Parts.Namespace := Result;
    Parts.Parent := PVolume(Original^.Parent);
    Parts.Child := PVolume(Original^.Child);
    Parts.PeerGroup := Original^.PeerGroup;
    Parts.MasterGroup := Original^.MasterGroup;
    Parts.IsUnbindable := Original^.IsUnbindable;
    Parts.Flags := Original^.Flags;
    if Original^.Kind <> MountKindTop then
    begin
      ReferenceNodeOfVolume(Parts.Parent, PNode(Original^.MountPointNode));
      Parts.MountPointNode := PNode(Original^.MountPointNode);
    end;
    if Original^.Kind = MountKindBind then
    begin
      ReferenceNodeOfVolume(Parts.Child, PNode(Original^.RootNode));
      Parts.RootNode := PNode(Original^.RootNode);
    end;
    LockMountRecords;
    if Original^.Kind <> MountKindTop then
      Parts.MountPointTrail := DuplicateTrail(PNodeTrail(Original^.MountPointTrail));
    if Original^.Kind = MountKindBind then
      Parts.RootTrail := DuplicateTrail(PNodeTrail(Original^.RootTrail));
    UnlockMountRecords;
    if ((Original^.Kind <> MountKindTop) and (Parts.MountPointTrail = nil)) or
       ((Original^.Kind = MountKindBind) and (Parts.RootTrail = nil)) then
    begin
      ReleaseParts(Parts);
      Failed := True;
      Break;
    end;
    { The view hangs from the copy of the original's view; the view
      records are patched below, once all copies exist. }
    Parts.ParentMount := Original^.ParentMount;
    Copies[Index] := InsertRecord(Parts);
    if Copies[Index] = nil then
    begin
      Failed := True;
      Break;
    end;
  end;

  if not Failed then
  begin
    LockMountRecords;
    for Index := 0 to Originals.Count - 1 do
      if Copies[Index]^.ParentMount <> nil then
        for Search := 0 to Originals.Count - 1 do
          if Copies[Index]^.ParentMount = Originals.Items[Search] then
          begin
            Copies[Index]^.ParentMount := Copies[Search];
            Break;
          end;
    UnlockMountRecords;
  end;
  UnlockMountOperations;
  if Failed then
  begin
    ReleaseMountNamespace(Result);
    Result := nil;
  end;
end;

procedure TakeDownNamespace(Namespace: PMountNamespace);
var
  Index: Integer;
  Child: PVolume;
  Orphans: array[0..MaximumMounts - 1] of PVolume;
  OrphanCount: Integer;
begin
  LockMountOperations;
  { Memory volumes mounted only here go with it (as a tmpfs does when
    its last mount goes on Linux). }
  OrphanCount := 0;
  LockMountRecords;
  for Index := 0 to MaximumMounts - 1 do
    if MountRecords.Records[Index].InUse and (MountRecords.Records[Index].Namespace = Pointer(Namespace)) and
       (MountRecords.Records[Index].Kind = MountKindVolume) then
    begin
      Child := PVolume(MountRecords.Records[Index].Child);
      if Child^.Driver^.IsVirtual and (CountMountsOf(MountRecords, Child) = 1) then
      begin
        Orphans[OrphanCount] := Child;
        Inc(OrphanCount);
      end;
    end;
  UnlockMountRecords;
  DetachSelected(@SelectNamespace, Namespace);
  for Index := 0 to OrphanCount - 1 do
    UnmountVolumeLocked(Orphans[Index], True);
  UnlockMountOperations;
end;

end.
