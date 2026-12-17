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

  Locking: OperationLock serializes every change of the table, so the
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
  FileSystem.MountNamespaces;

procedure InitializeMounts;

{ Mounts Child (a volume on the list) on the directory at the kernel
  path Path, in the caller's namespace. StatusInUse if Child is mounted
  in this namespace already, something is mounted on the directory, or
  it is the root of a mount; StatusInvalidPath if the directory is on
  Child or reached through it; StatusNoSpace if the table is full. }
function MountAtDirectory(Child: PVolume; Path: PChar): TFileSystemStatus;
{ Shows the folder at SourcePath on the directory at TargetPath too
  (mount --bind); with Recursive the mounts inside it come along
  (--rbind). StatusInvalidPath for an unbindable source. }
function BindAtDirectory(SourcePath, TargetPath: PChar; Recursive: Boolean): TFileSystemStatus;
{ Unmounts what is mounted at Path (a mount point or /volumes/NAME; see
  above). StatusInvalidPath if Path is no mount's root; StatusInUse
  while something is mounted inside it, or (not Force) while the volume
  is busy. Volume gets the volume mounted there. }
function UnmountAtPath(Path: PChar; Force: Boolean; out Volume: PVolume): TFileSystemStatus;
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
  FileSystem.MountViews,
  FileSystem.Files,
  FileSystem.Volumes,
  FileSystem.Watches,
  Debug.Output;

type
  { What a new record is made of; the references and trails in it pass
    to the record (or are given back if it cannot be made). }
  TRecordParts = record
    Kind: TMountKind;
    Namespace: PMountNamespace;
    Parent: PVolume;
    ParentMount: PMountRecord;
    MountPointNode: PNode;
    MountPointTrail: PNodeTrail;
    Child: PVolume;
    RootNode: PNode;
    RootTrail: PNodeTrail;
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    IsUnbindable: Boolean;
  end;

var
  OperationLock: TMutex;

procedure TakeDownNamespace(Namespace: PMountNamespace); forward;

procedure InitializeMounts;
begin
  InitializeMountNamespaces;
  InitializeMountViews;
  InitializeMutex(OperationLock);
  SetNamespaceEndHook(@TakeDownNamespace);
end;

{ --- Reports ----------------------------------------------------------- }

procedure ReportMount(MountRecord: PMountRecord);
var
  Description: TMountDescription;
begin
  LockMountRecords;
  DescribeRecordLocked(MountRecord, Description);
  UnlockMountRecords;
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Description.Child^.Name[0]);
  if Description.Kind = MountKindBind then
  begin
    DebugWrite(Description.Root);
    DebugWrite(': bound at /');
  end
  else
    DebugWrite(': mounted at /');
  DebugWrite(@Description.Top^.Name[0]);
  DebugWriteLine(@Description.MountPoint[0]);
  DebugEndMessage;
end;

procedure ReportUnmount(Volume: PVolume; Forced: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  if Forced then
    DebugWriteLine(': unmounted (forced)')
  else
    DebugWriteLine(': unmounted');
  DebugEndMessage;
end;

{ --- Nodes and trails ---------------------------------------------------- }

procedure ReferenceNodeOfVolume(Volume: PVolume; Node: PNode);
begin
  AcquireMutex(Volume^.Lock);
  Inc(Node^.ReferenceCount);
  ReleaseMutex(Volume^.Lock);
end;

function DuplicateTrail(Trail: PNodeTrail): PNodeTrail;
begin
  Result := nil;
  if Trail = nil then
    Exit;
  Result := AllocateTrail;
  if Result <> nil then
    CopyTrail(Trail, Result);
end;

{ A trail of just Volume's root. }
function RootTrailOf(Volume: PVolume): PNodeTrail;
begin
  Result := AllocateTrail;
  if Result <> nil then
    StartTrail(Result, Volume^.RootNode^.Information.NodeNumber);
end;

{ Gives back what Parts holds. }
procedure ReleaseParts(var Parts: TRecordParts);
begin
  if Parts.MountPointNode <> nil then
    ReleaseNodeOfVolume(Parts.Parent, Parts.MountPointNode);
  if Parts.RootNode <> nil then
    ReleaseNodeOfVolume(Parts.Child, Parts.RootNode);
  FreeTrail(Parts.MountPointTrail);
  FreeTrail(Parts.RootTrail);
  Parts.MountPointNode := nil;
  Parts.RootNode := nil;
  Parts.MountPointTrail := nil;
  Parts.RootTrail := nil;
end;

{ --- Records ----------------------------------------------------------- }

{ Enters a record made of Parts (OperationLock held); nil, with Parts
  given back, if the table is full or the parent volume went away. }
function InsertRecord(var Parts: TRecordParts): PMountRecord;
var
  ParentLocked: Boolean;
begin
  Result := nil;
  ParentLocked := Parts.Kind <> MountKindTop;
  if ParentLocked then
  begin
    AcquireMutex(Parts.Parent^.Lock);
    if Parts.Parent^.IsGone then
    begin
      ReleaseMutex(Parts.Parent^.Lock);
      ReleaseParts(Parts);
      Exit;
    end;
  end;
  LockMountRecords;
  Result := NewMountRecord(MountRecords, Parts.Kind, Parts.Namespace);
  if Result <> nil then
  begin
    Result^.Parent := Parts.Parent;
    Result^.ParentMount := Parts.ParentMount;
    Result^.MountPointNode := Parts.MountPointNode;
    if Parts.MountPointNode <> nil then
      Result^.MountPointNumber := Parts.MountPointNode^.Information.NodeNumber;
    Result^.MountPointTrail := Parts.MountPointTrail;
    Result^.Child := Parts.Child;
    Result^.RootNode := Parts.RootNode;
    if Parts.RootNode <> nil then
      Result^.RootNumber := Parts.RootNode^.Information.NodeNumber;
    Result^.RootTrail := Parts.RootTrail;
    Result^.PeerGroup := Parts.PeerGroup;
    Result^.MasterGroup := Parts.MasterGroup;
    Result^.IsUnbindable := Parts.IsUnbindable;
  end;
  UnlockMountRecords;
  if ParentLocked then
  begin
    if Result <> nil then
      Inc(Parts.Parent^.MountsOnVolume);
    ReleaseMutex(Parts.Parent^.Lock);
  end;
  if Result = nil then
    ReleaseParts(Parts)
  else if Parts.Kind <> MountKindTop then
    ReportMount(Result);
end;

{ Takes a record out (OperationLock held): watches below its mount
  point hear of it, then its nodes are given back. }
procedure DetachRecord(MountRecord: PMountRecord);
var
  Parts: TRecordParts;
  WatchTrail: PNodeTrail;
  Namespace: PMountNamespace;
begin
  FillMemory(@Parts, SizeOf(Parts), 0);
  Parts.Kind := MountRecord^.Kind;
  Parts.Parent := PVolume(MountRecord^.Parent);
  Parts.Child := PVolume(MountRecord^.Child);
  Namespace := PMountNamespace(MountRecord^.Namespace);

  if Parts.Kind <> MountKindTop then
  begin
    WatchTrail := AllocateTrail;
    if WatchTrail <> nil then
    begin
      LockMountRecords;
      CopyTrail(PNodeTrail(MountRecord^.MountPointTrail), WatchTrail);
      UnlockMountRecords;
      ReportMountDeparture(Namespace, Parts.Parent, WatchTrail);
      FreeTrail(WatchTrail);
    end;
    AcquireMutex(Parts.Parent^.Lock);
  end;
  LockMountRecords;
  Parts.MountPointNode := PNode(MountRecord^.MountPointNode);
  Parts.MountPointTrail := PNodeTrail(MountRecord^.MountPointTrail);
  Parts.RootNode := PNode(MountRecord^.RootNode);
  Parts.RootTrail := PNodeTrail(MountRecord^.RootTrail);
  RemoveMount(MountRecords, MountRecord);
  UnlockMountRecords;
  if Parts.Kind <> MountKindTop then
  begin
    Dec(Parts.Parent^.MountsOnVolume);
    ReleaseMutex(Parts.Parent^.Lock);
  end;
  { Out of the table first: a path resolution between the two can no
    longer enter the bind's folder (FileSystem.MountViews). }
  ReleaseParts(Parts);
end;

{ The records whose view hangs from MountRecord: mounts through a bind
  mount, or on a volume's own view where MountRecord is its primary
  mount. Record lock held. }
function HasDependents(MountRecord: PMountRecord): Boolean;
var
  Index: Integer;
  Other: PMountRecord;
begin
  for Index := 0 to MaximumMounts - 1 do
  begin
    Other := @MountRecords.Records[Index];
    if not Other^.InUse or (Other = MountRecord) or (Other^.Kind = MountKindTop) or
       (Other^.Namespace <> MountRecord^.Namespace) then
      Continue;
    if Other^.ParentMount = MountRecord then
      Exit(True);
    if (MountRecord^.Kind <> MountKindBind) and (Other^.ParentMount = nil) and
       (Other^.Parent = MountRecord^.Child) then
      Exit(True);
  end;
  Result := False;
end;

type
  { Picks records for DetachSelected. Record lock held. }
  TRecordSelector = function(MountRecord: PMountRecord; Context: Pointer): Boolean;

{ Detaches every record Selected picks (OperationLock held), those
  hanging from others first. The selections used are closed: what
  hangs from a selected record is selected too. }
procedure DetachSelected(Selected: TRecordSelector; Context: Pointer);
var
  Index: Integer;
  Candidate: PMountRecord;
  Found: PMountRecord;
  Fallback: PMountRecord;
begin
  repeat
    Found := nil;
    Fallback := nil;
    LockMountRecords;
    for Index := 0 to MaximumMounts - 1 do
    begin
      Candidate := @MountRecords.Records[Index];
      if not Candidate^.InUse or not Selected(Candidate, Context) then
        Continue;
      if Fallback = nil then
        Fallback := Candidate;
      if not HasDependents(Candidate) then
      begin
        Found := Candidate;
        Break;
      end;
    end;
    UnlockMountRecords;
    if Found = nil then
      Found := Fallback;
    if Found <> nil then
      DetachRecord(Found);
  until Found = nil;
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

{ The view a record gives: a bind mount's own, a volume's own (nil). }
function ViewOf(MountRecord: PMountRecord): PMountRecord;
begin
  if MountRecord^.Kind = MountKindBind then
    Result := MountRecord
  else
    Result := nil;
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
  (OperationLock held). }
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

{ True if View still names the record it was noted with. Record lock
  held. }
function ViewIsCurrent(const View: TMountView): Boolean;
begin
  Result := (View.Mount = nil) or (View.Mount^.InUse and (View.Mount^.Generation = View.Generation));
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
  Namespace := CurrentMountNamespace;
  Parts.Kind := MountKindVolume;
  Parts.Namespace := Namespace;
  Parts.ParentMount := View.Mount;
  Parts.MountPointTrail := Trail;
  Parts.Child := Child;

  AcquireMutex(OperationLock);
  LockMountRecords;
  Container := nil;
  if Child^.IsGone then
    Result := StatusVolumeGone
  else if not ViewIsCurrent(View) then
    Result := StatusVolumeGone
  else if FindPrimaryMount(MountRecords, Namespace, Child) <> nil then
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
  ReleaseMutex(OperationLock);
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
  them (rbind). Unbindable mounts are left out. OperationLock held. }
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

function BindAtDirectory(SourcePath, TargetPath: PChar; Recursive: Boolean): TFileSystemStatus;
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
begin
  FillMemory(@Parts, SizeOf(Parts), 0);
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
      Result := ResolveDirectoryForMount(TargetPath, Parts.Parent, TargetView, Parts.MountPointNode, TargetTrail);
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
  RootNumber := Parts.RootNode^.Information.NodeNumber;

  AcquireMutex(OperationLock);
  LockMountRecords;
  Container := nil;
  SourceRecord := ContainingRecord(MountRecords, Namespace, Parts.Child, SourceView.Mount);
  if not ViewIsCurrent(SourceView) or not ViewIsCurrent(TargetView) then
    Result := StatusVolumeGone
  else if (SourceRecord <> nil) and SourceRecord^.IsUnbindable then
    Result := StatusInvalidPath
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
  ReleaseMutex(OperationLock);
end;

{ --- Unmounting ------------------------------------------------------------ }

function SelectChildOf(MountRecord: PMountRecord; Context: Pointer): Boolean;
begin
  Result := MountRecord^.Child = Context;
end;

function SelectParentOrChildOf(MountRecord: PMountRecord; Context: Pointer): Boolean;
begin
  Result := (MountRecord^.Child = Context) or
    ((MountRecord^.Kind <> MountKindTop) and (MountRecord^.Parent = Context));
end;

function SelectNamespace(MountRecord: PMountRecord; Context: Pointer): Boolean;
begin
  Result := MountRecord^.Namespace = Context;
end;

{ UnmountVolume with OperationLock held. }
function UnmountVolumeLocked(Volume: PVolume; Force: Boolean): TFileSystemStatus;
var
  Busy: Boolean;
  MountsOn: Integer;
begin
  if Volume = SystemVolume then
    Exit(StatusInUse);
  { Mounts on the volume are made and undone under OperationLock, so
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
  AcquireMutex(OperationLock);
  Result := UnmountVolumeLocked(Volume, Force);
  ReleaseMutex(OperationLock);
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

function UnmountAtPath(Path: PChar; Force: Boolean; out Volume: PVolume): TFileSystemStatus;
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
  AcquireMutex(OperationLock);
  LockMountRecords;
  Target := nil;
  Remaining := 0;
  Victims.Count := 0;
  if not ViewIsCurrent(View) then
    Result := StatusVolumeGone
  else
  begin
    if View.Mount <> nil then
      Target := View.Mount
    else
      Target := FindPrimaryMount(MountRecords, Namespace, Volume);
    if (Target <> nil) and HasDependents(Target) then
      Result := StatusInUse
    else if Target <> nil then
    begin
      PlanUnmountPropagation(Target, Victims);
      { Records that show the volume when these are gone. }
      Remaining := CountMountsOf(MountRecords, Volume) - 1 - Victims.Count;
    end;
  end;
  UnlockMountRecords;

  if Result = StatusSuccess then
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
  ReleaseMutex(OperationLock);
end;

procedure ForgetMountsOfVolume(Volume: PVolume);
begin
  AcquireMutex(OperationLock);
  DetachSelected(@SelectParentOrChildOf, Volume);
  ReleaseMutex(OperationLock);
end;

{ --- Propagation changes ------------------------------------------------------- }

{ The record a propagation change at the root of (Volume, View) is made
  to; for a volume mounted nowhere its top record, made if need be.
  OperationLock held. }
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
  AcquireMutex(OperationLock);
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
  ReleaseMutex(OperationLock);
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
  AcquireMutex(OperationLock);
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
  ReleaseMutex(OperationLock);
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
  AcquireMutex(OperationLock);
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
  ReleaseMutex(OperationLock);
end;

end.
