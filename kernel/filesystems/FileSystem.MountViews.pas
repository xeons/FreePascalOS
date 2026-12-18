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
  The mount table as path resolution, watches and listings read it.

  The table (FileSystem.MountTable) lives here with the record lock that
  guards it, the innermost lock of the file systems: it is taken with a
  volume's lock or the watch lock held, and nothing is taken while it is
  held. FileSystem.Mounts makes and takes down records (holding its own
  operation lock around the whole of one).

  Mount points and bind roots are kept as node trails from their
  volume's root (FileSystem.NodeTrails), not as text: a rename of a
  folder above one rewrites the trails (FollowRenameInMounts), so paths
  made from them (ViewRootPath, DescribeMount) are always the current
  ones.

  Path resolution goes through a mount in two steps: FindMountCrossing
  (the parent volume's lock held) notes the record and its generation;
  EnterCrossing (the mounted volume's lock held) checks the record is
  still the same and takes a reference to the node to go on at. A bind
  mount's folder is let go with the mounted volume's lock held, after
  the record left the table, so it cannot go in between.
}
unit FileSystem.MountViews;

{$mode objfpc}

interface

uses
  FileSystem.Types,
  FileSystem.NodeTrails,
  FileSystem.MountTable,
  FileSystem.MountNamespaces;

type
  { Which view of a volume a path is in: Mount is the bind mount it came
    through (nil: the volume's own view), Generation the record's when it
    was noted, so a view of a record taken out meanwhile is told apart.
    Flags are the per-mount flags of the record the path last crossed
    (a volume's own mount or a bind mount; 0 from /volumes/NAME),
    Crossed that record (nil if none) and CrossedGeneration its
    generation. }
  TMountView = record
    Mount: PMountRecord;
    Generation: QWord;
    Flags: LongWord;
    Crossed: PMountRecord;
    CrossedGeneration: QWord;
  end;

  TMountCrossing = record
    MountRecord: PMountRecord;
    Generation: QWord;
    Child: PVolume;
  end;

  PMountDescription = ^TMountDescription;
  TMountDescription = record
    Child: PVolume;
    { The volume where the mount point's path starts. }
    Top: PVolume;
    Kind: TMountKind;
    { The mount point's path from Top's root ("/tmp"); "" for a volume
      mounted nowhere. }
    MountPoint: array[0..MaximumMountPathBytes - 1] of Char;
    { The folder of Child shown there ("/" for its root). }
    Root: array[0..MaximumMountPathBytes - 1] of Char;
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    IsUnbindable: Boolean;
    Flags: LongWord;
  end;

var
  { Guarded by the record lock. }
  MountRecords: TMountTable;

procedure InitializeMountViews;
{ The volume's own view. }
function OwnView: TMountView;
{ What is seen through View may not be changed (MountFlagReadOnly): the
  flags the record last crossed has now (they may have changed since
  the path was resolved), else those noted. Takes the record lock. }
function ViewIsReadOnly(const View: TMountView): Boolean;
procedure LockMountRecords;
procedure UnlockMountRecords;
{ A file opened for writing through View counts in the record last
  crossed (TMountRecord.OpenWriters); Uncount gives it back, not at all
  if the record went meanwhile. Take the record lock: call with no lock
  or a volume's lock held. }
procedure CountWriterThrough(const View: TMountView);
procedure UncountWriterThrough(const View: TMountView);

{ Path resolution, Parent's lock held: the mount on node NodeNumber of
  Parent seen through View, in the caller's namespace. }
function FindMountCrossing(Parent: PVolume; const View: TMountView; NodeNumber: QWord;
  out Crossing: TMountCrossing): Boolean;
{ With Crossing.Child's lock held: the node to go on at (with a
  reference for the caller) and the view from there on; nil if the
  mount went away meanwhile. Trail (if not nil) starts afresh at the
  node, from Child's root. }
function EnterCrossing(const Crossing: TMountCrossing; Trail: PNodeTrail; out View: TMountView): PNode;
{ With Volume's lock held: the root of View on Volume (with a reference
  for the caller); nil if the bind mount went away. Trail (if not nil)
  gets the root's trail from Volume's root. }
function StartAtView(Volume: PVolume; const View: TMountView; Trail: PNodeTrail): PNode;

{ The index in trails from the volume's root of the view's own root: 0
  for a volume's own view, the bind root's entry for a bind mount. }
function ViewRootIndex(View: PMountRecord): Integer;
{ The path (from Top's root, "" at it) of the root of the view (Volume,
  View) in the caller's namespace, and the volume at the top. False if
  it does not fit Capacity. }
function ViewRootPath(Volume: PVolume; View: PMountRecord; out Top: PVolume; Path: PChar;
  Capacity: PtrUInt): Boolean;

{ A mount (in any namespace) has its mount point at node NodeNumber of
  Volume: the folder can be neither removed nor renamed. }
function IsMountPointNode(Volume: PVolume; NodeNumber: QWord): Boolean;
{ Mount records exist: name changes keep their trails then. }
function MountTrailsExist: Boolean;
{ A folder of Volume was renamed: it was numbered OldNumber in the
  folder SourceParent ends at, and is now NewNumber, named TargetName
  in the folder TargetParent ends at. Mount points and bind roots below
  it follow. Volume's lock held. }
procedure FollowRenameInMounts(Volume: PVolume; SourceParent: PNodeTrail; OldNumber: QWord;
  TargetParent: PNodeTrail; TargetName: PChar; NewNumber: QWord);

{ For watches (the watch lock held): the path from the folder
  WatchNodeNumber of WatchVolume down to Name in the folder Trail ends
  at on Volume, through the mounts of Namespace below that folder
  ("usb/docs/file"); False if no mount leads there from it. }
function NameAcrossMounts(Namespace: PMountNamespace; WatchVolume: PVolume; WatchNodeNumber: QWord;
  Volume: PVolume; Trail: PNodeTrail; Name: PChar; RelativeName: PChar; Capacity: PtrUInt): Boolean;

{ The Index-th mount of Namespace (MountKindTop left out). }
function DescribeMount(Namespace: PMountNamespace; Index: Integer; out Description: TMountDescription): Boolean;
{ Volume's own mount in Namespace (its primary mount, else its top
  record, which only carries propagation); False if neither. }
function DescribeVolumeMount(Namespace: PMountNamespace; Volume: PVolume;
  out Description: TMountDescription): Boolean;
{ With the record lock held: fills Description from MountRecord. }
procedure DescribeRecordLocked(MountRecord: PMountRecord; out Description: TMountDescription);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex;

const
  { How many mounts a watch looks up through. }
  MaximumWatchMountDepth = 8;

var
  RecordLock: TMutex;

procedure InitializeMountViews;
begin
  InitializeMountTable(MountRecords);
  InitializeMutex(RecordLock);
end;

function OwnView: TMountView;
begin
  Result.Mount := nil;
  Result.Generation := 0;
  Result.Flags := 0;
  Result.Crossed := nil;
  Result.CrossedGeneration := 0;
end;

function ViewIsReadOnly(const View: TMountView): Boolean;
var
  Flags: LongWord;
begin
  Flags := View.Flags;
  if View.Crossed <> nil then
  begin
    LockMountRecords;
    if View.Crossed^.InUse and (View.Crossed^.Generation = View.CrossedGeneration) then
      Flags := View.Crossed^.Flags;
    UnlockMountRecords;
  end;
  Result := (Flags and MountFlagReadOnly) <> 0;
end;

procedure LockMountRecords;
begin
  AcquireMutex(RecordLock);
end;

procedure UnlockMountRecords;
begin
  ReleaseMutex(RecordLock);
end;

procedure ChangeWritersThrough(const View: TMountView; Delta: LongInt);
var
  MountRecord: PMountRecord;
begin
  MountRecord := View.Crossed;
  if MountRecord = nil then
    Exit;
  LockMountRecords;
  if MountRecord^.InUse and (MountRecord^.Generation = View.CrossedGeneration) then
    Inc(MountRecord^.OpenWriters, Delta);
  UnlockMountRecords;
end;

procedure CountWriterThrough(const View: TMountView);
begin
  ChangeWritersThrough(View, 1);
end;

procedure UncountWriterThrough(const View: TMountView);
begin
  ChangeWritersThrough(View, -1);
end;

function FindMountCrossing(Parent: PVolume; const View: TMountView; NodeNumber: QWord;
  out Crossing: TMountCrossing): Boolean;
var
  MountRecord: PMountRecord;
begin
  LockMountRecords;
  MountRecord := FindMountAt(MountRecords, CurrentMountNamespace, Parent, View.Mount, NodeNumber);
  Result := MountRecord <> nil;
  if Result then
  begin
    Crossing.MountRecord := MountRecord;
    Crossing.Generation := MountRecord^.Generation;
    Crossing.Child := PVolume(MountRecord^.Child);
  end
  else
    FillMemory(@Crossing, SizeOf(Crossing), 0);
  UnlockMountRecords;
end;

function EnterCrossing(const Crossing: TMountCrossing; Trail: PNodeTrail; out View: TMountView): PNode;
var
  MountRecord: PMountRecord;
begin
  Result := nil;
  View := OwnView;
  MountRecord := Crossing.MountRecord;
  LockMountRecords;
  if MountRecord^.InUse and (MountRecord^.Generation = Crossing.Generation) then
  begin
    View.Flags := MountRecord^.Flags;
    View.Crossed := MountRecord;
    View.CrossedGeneration := MountRecord^.Generation;
    if MountRecord^.Kind = MountKindBind then
    begin
      Result := PNode(MountRecord^.RootNode);
      View.Mount := MountRecord;
      View.Generation := MountRecord^.Generation;
      if Trail <> nil then
        CopyTrail(PNodeTrail(MountRecord^.RootTrail), Trail);
    end
    else
    begin
      Result := Crossing.Child^.RootNode;
      if (Result <> nil) and (Trail <> nil) then
        StartTrail(Trail, Result^.Information.NodeNumber);
    end;
    { The node cache's count, kept under the volume's lock (held). }
    if Result <> nil then
      Inc(Result^.ReferenceCount);
  end;
  UnlockMountRecords;
end;

function StartAtView(Volume: PVolume; const View: TMountView; Trail: PNodeTrail): PNode;
var
  MountRecord: PMountRecord;
begin
  MountRecord := View.Mount;
  if MountRecord = nil then
  begin
    Result := Volume^.RootNode;
    if Trail <> nil then
      StartTrail(Trail, Result^.Information.NodeNumber);
    Inc(Result^.ReferenceCount);
    Exit;
  end;
  Result := nil;
  LockMountRecords;
  if MountRecord^.InUse and (MountRecord^.Generation = View.Generation) and
     (MountRecord^.Child = Pointer(Volume)) then
  begin
    Result := PNode(MountRecord^.RootNode);
    if Trail <> nil then
      CopyTrail(PNodeTrail(MountRecord^.RootTrail), Trail);
    Inc(Result^.ReferenceCount);
  end;
  UnlockMountRecords;
end;

{ Record lock held. }
function ViewRootIndexLocked(View: PMountRecord): Integer;
begin
  Result := 0;
  if (View <> nil) and (View^.RootTrail <> nil) then
    Result := PNodeTrail(View^.RootTrail)^.Depth - 1;
end;

function ViewRootIndex(View: PMountRecord): Integer;
begin
  LockMountRecords;
  Result := ViewRootIndexLocked(View);
  UnlockMountRecords;
end;

{ The record a view hangs from: the bind mount, else the volume's own
  mount; nil at the top. Record lock held. }
function RecordAbove(Namespace: PMountNamespace; Volume: Pointer; View: PMountRecord): PMountRecord;
begin
  if View <> nil then
    Result := View
  else
    Result := FindPrimaryMount(MountRecords, Namespace, Volume);
end;

procedure AppendPathPart(Path: PChar; Capacity: PtrUInt; Part: PChar; var Fits: Boolean);
var
  Length: PtrUInt;
  PartLength: PtrUInt;
begin
  if Part^ = #0 then
    Exit;
  Length := TextLength(Path);
  PartLength := TextLength(Part);
  if Length + 1 + PartLength + 1 > Capacity then
  begin
    Fits := False;
    Exit;
  end;
  Path[Length] := '/';
  CopyMemory(@Path[Length + 1], Part, PartLength);
  Path[Length + 1 + PartLength] := #0;
end;

{ The path of View's root as Namespace sees it. Record lock held. }
function ViewRootPathLocked(Namespace: PMountNamespace; Volume: PVolume; View: PMountRecord; out Top: PVolume;
  Path: PChar; Capacity: PtrUInt): Boolean;
var
  Chain: array[0..MaximumMounts] of PMountRecord;
  ChainLength: Integer;
  Above: PMountRecord;
  Index: Integer;
  Part: array[0..MaximumMountPathBytes - 1] of Char;
begin
  Result := True;
  Path[0] := #0;
  Top := Volume;
  ChainLength := 0;
  Above := RecordAbove(Namespace, Volume, View);
  while (Above <> nil) and (ChainLength <= MaximumMounts) do
  begin
    Chain[ChainLength] := Above;
    Inc(ChainLength);
    Top := PVolume(Above^.Parent);
    Above := RecordAbove(Namespace, Above^.Parent, Above^.ParentMount);
  end;
  if Above <> nil then
    Exit(False); { a loop }
  for Index := ChainLength - 1 downto 0 do
  begin
    CopyTrailPathBelow(PNodeTrail(Chain[Index]^.MountPointTrail), ViewRootIndexLocked(Chain[Index]^.ParentMount),
      @Part[0], SizeOf(Part));
    AppendPathPart(Path, Capacity, @Part[0], Result);
  end;
end;

function ViewRootPath(Volume: PVolume; View: PMountRecord; out Top: PVolume; Path: PChar;
  Capacity: PtrUInt): Boolean;
begin
  LockMountRecords;
  Result := ViewRootPathLocked(CurrentMountNamespace, Volume, View, Top, Path, Capacity);
  UnlockMountRecords;
end;

function IsMountPointNode(Volume: PVolume; NodeNumber: QWord): Boolean;
var
  Index: Integer;
  MountRecord: PMountRecord;
begin
  Result := False;
  LockMountRecords;
  for Index := 0 to MaximumMounts - 1 do
  begin
    MountRecord := @MountRecords.Records[Index];
    if MountRecord^.InUse and (MountRecord^.Kind <> MountKindTop) and (MountRecord^.Parent = Pointer(Volume)) and
       (MountRecord^.MountPointNumber = NodeNumber) then
    begin
      Result := True;
      Break;
    end;
  end;
  UnlockMountRecords;
end;

function MountTrailsExist: Boolean;
var
  Index: Integer;
begin
  { Read without the lock: a hint, like WatchesExist. }
  for Index := 0 to MaximumMounts - 1 do
    if MountRecords.Records[Index].InUse then
      Exit(True);
  Result := False;
end;

{ Rewrites Trail if it passes the renamed folder. Record lock held. }
procedure RebaseIfThrough(Trail: PNodeTrail; OldNumber: QWord; TargetParent: PNodeTrail; TargetName: PChar;
  NewNumber: QWord; Scratch: PNodeTrail);
var
  Index: Integer;
begin
  if Trail = nil then
    Exit;
  Index := FindInTrail(Trail, OldNumber);
  { Entry 0 is the volume's root, which is never renamed. }
  if Index < 1 then
    Exit;
  if RebaseTrail(Trail, Index, TargetParent, NewNumber, TargetName, Scratch) then
    CopyTrail(Scratch, Trail);
end;

procedure FollowRenameInMounts(Volume: PVolume; SourceParent: PNodeTrail; OldNumber: QWord;
  TargetParent: PNodeTrail; TargetName: PChar; NewNumber: QWord);
var
  Scratch: PNodeTrail;
  Index: Integer;
  MountRecord: PMountRecord;
begin
  if (SourceParent = nil) or (TargetParent = nil) then
    Exit;
  Scratch := AllocateTrail;
  if Scratch = nil then
    Exit;
  LockMountRecords;
  for Index := 0 to MaximumMounts - 1 do
  begin
    MountRecord := @MountRecords.Records[Index];
    if not MountRecord^.InUse then
      Continue;
    if (MountRecord^.Kind <> MountKindTop) and (MountRecord^.Parent = Pointer(Volume)) then
      RebaseIfThrough(PNodeTrail(MountRecord^.MountPointTrail), OldNumber, TargetParent, TargetName, NewNumber,
        Scratch);
    if (MountRecord^.Kind = MountKindBind) and (MountRecord^.Child = Pointer(Volume)) then
    begin
      RebaseIfThrough(PNodeTrail(MountRecord^.RootTrail), OldNumber, TargetParent, TargetName, NewNumber, Scratch);
      { Formats that number a folder by its entry renumber it. }
      if MountRecord^.RootNumber = OldNumber then
        MountRecord^.RootNumber := NewNumber;
    end;
  end;
  UnlockMountRecords;
  FreeTrail(Scratch);
end;

{ Record lock held: see NameAcrossMounts. Tail is the path below the
  folder Trail ends at (the name, or a path through mounts below). }
function ReachWatchedFolder(Namespace: PMountNamespace; WatchVolume: PVolume; WatchNodeNumber: QWord;
  Volume: PVolume; Trail: PNodeTrail; Tail: PChar; RelativeName: PChar; Capacity: PtrUInt;
  Depth: Integer): Boolean;
var
  Index: Integer;
  Found: Integer;
  MountRecord: PMountRecord;
  Below: PChar;
  NewTail: PChar;
  Fits: Boolean;
begin
  Result := False;
  if Volume = WatchVolume then
  begin
    Found := FindInTrail(Trail, WatchNodeNumber);
    if Found >= 0 then
    begin
      CopyTrailPathBelow(Trail, Found, RelativeName, Capacity);
      if RelativeName[0] = #0 then
        CopyText(RelativeName, Tail, Capacity)
      else
      begin
        Fits := True;
        AppendPathPart(RelativeName, Capacity, Tail, Fits);
      end;
      Exit(True);
    end;
  end;
  if Depth >= MaximumWatchMountDepth then
    Exit;
  Below := PChar(AllocateKernelMemory(Capacity));
  NewTail := PChar(AllocateKernelMemory(Capacity));
  if (Below <> nil) and (NewTail <> nil) then
    for Index := 0 to MaximumMounts - 1 do
    begin
      MountRecord := @MountRecords.Records[Index];
      if not MountRecord^.InUse or (MountRecord^.Kind = MountKindTop) or
         (MountRecord^.Namespace <> Namespace) or (MountRecord^.Child <> Pointer(Volume)) then
        Continue;
      { What of Volume the mount shows: all of it, or a bind's folder
        (which the change must lie in). }
      Found := 0;
      if MountRecord^.Kind = MountKindBind then
        Found := FindInTrail(Trail, MountRecord^.RootNumber);
      if Found < 0 then
        Continue;
      CopyTrailPathBelow(Trail, Found, Below, Capacity);
      CopyText(NewTail, Below, Capacity);
      if NewTail[0] = #0 then
        CopyText(NewTail, Tail, Capacity)
      else
      begin
        Fits := True;
        AppendPathPart(NewTail, Capacity, Tail, Fits);
        if not Fits then
          Continue;
      end;
      { The mount point stands for the mounted root: the path goes on
        below it. }
      if ReachWatchedFolder(Namespace, WatchVolume, WatchNodeNumber, PVolume(MountRecord^.Parent),
        PNodeTrail(MountRecord^.MountPointTrail), NewTail, RelativeName, Capacity, Depth + 1) then
      begin
        Result := True;
        Break;
      end;
    end;
  FreeKernelMemory(Below);
  FreeKernelMemory(NewTail);
end;

function NameAcrossMounts(Namespace: PMountNamespace; WatchVolume: PVolume; WatchNodeNumber: QWord;
  Volume: PVolume; Trail: PNodeTrail; Name: PChar; RelativeName: PChar; Capacity: PtrUInt): Boolean;
begin
  RelativeName[0] := #0;
  if Namespace = nil then
    Exit(False);
  LockMountRecords;
  Result := ReachWatchedFolder(Namespace, WatchVolume, WatchNodeNumber, Volume, Trail, Name, RelativeName,
    Capacity, 0);
  UnlockMountRecords;
end;

procedure DescribeRecordLocked(MountRecord: PMountRecord; out Description: TMountDescription);
var
  Top: PVolume;
begin
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Child := PVolume(MountRecord^.Child);
  Description.Kind := MountRecord^.Kind;
  Description.PeerGroup := MountRecord^.PeerGroup;
  Description.MasterGroup := MountRecord^.MasterGroup;
  Description.IsUnbindable := MountRecord^.IsUnbindable;
  Description.Flags := MountRecord^.Flags;
  Description.Top := Description.Child;
  if MountRecord^.Kind = MountKindBind then
    ViewRootPathLocked(PMountNamespace(MountRecord^.Namespace), Description.Child, MountRecord, Top,
      @Description.MountPoint[0], MaximumMountPathBytes)
  else if MountRecord^.Kind = MountKindVolume then
    ViewRootPathLocked(PMountNamespace(MountRecord^.Namespace), Description.Child, nil, Top,
      @Description.MountPoint[0], MaximumMountPathBytes)
  else
    Top := Description.Child;
  Description.Top := Top;
  Description.Root[0] := '/';
  Description.Root[1] := #0;
  if (MountRecord^.Kind = MountKindBind) and (MountRecord^.RootTrail <> nil) then
  begin
    CopyTrailPathBelow(PNodeTrail(MountRecord^.RootTrail), 0, @Description.Root[1], MaximumMountPathBytes - 1);
  end;
end;

function DescribeMount(Namespace: PMountNamespace; Index: Integer; out Description: TMountDescription): Boolean;
var
  MountRecord: PMountRecord;
begin
  LockMountRecords;
  MountRecord := MountAt(MountRecords, Namespace, Index);
  Result := MountRecord <> nil;
  if Result then
    DescribeRecordLocked(MountRecord, Description)
  else
    FillMemory(@Description, SizeOf(Description), 0);
  UnlockMountRecords;
end;

function DescribeVolumeMount(Namespace: PMountNamespace; Volume: PVolume;
  out Description: TMountDescription): Boolean;
var
  MountRecord: PMountRecord;
begin
  LockMountRecords;
  MountRecord := FindPrimaryMount(MountRecords, Namespace, Volume);
  if MountRecord = nil then
    MountRecord := FindTopRecord(MountRecords, Namespace, Volume);
  Result := MountRecord <> nil;
  if Result then
    DescribeRecordLocked(MountRecord, Description)
  else
    FillMemory(@Description, SizeOf(Description), 0);
  UnlockMountRecords;
end;

end.
