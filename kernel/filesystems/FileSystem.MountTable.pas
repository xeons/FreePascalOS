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
  The mount table: which volume (or which folder of one) is mounted on
  which directory, in which mount namespace, and how mounts pass on to
  one another.

  Records
    A record mounts Child on a directory: the node MountPointNumber of
    the volume Parent, as seen through ParentMount - the bind mount the
    path came through (nil: the volume's own view, which /volumes/NAME
    and the volume's own mount both show). Kinds:

      MountKindVolume  Child's own mount: what was there is replaced by
                       Child's root. A volume has at most one in each
                       namespace (its primary mount).
      MountKindBind    a folder of Child (RootNode, possibly its root)
                       shown on the directory, a view of its own
                       (mounts made through it are its own).
      MountKindTop     no mount point: carries the propagation of a
                       volume mounted nowhere (the system volume's "/").

    So path resolution looks up (Parent, ParentMount, node number) in
    the caller's namespace, and the same folder reached through two
    bind mounts holds different mounts (Linux's model).

  Propagation (shared, slave, private, unbindable)
    A shared record has a peer group (PeerGroup <> 0); a slave record
    has a master group (MasterGroup <> 0) it receives from; a record may
    be both; an unbindable record is private and may not be bound
    elsewhere. A mount made or taken away on a directory inside a shared
    record happens too on the same directory inside each of its peers,
    their slaves, the slaves' peers and so on (PropagationTargets).

  Per-mount flags
    A record may make what is seen through it read-only, keep programs
    on it from starting or ignore their set-id bits (Flags), whatever
    the volume's own options are; paths take the flags of the record
    they last crossed (FileSystem.MountViews).

  Stacked mounts
    A mount may be made on the root of another (its mount point is that
    root, in that mount's view): it covers the one below until it is
    unmounted, as on Linux.

  The volumes, nodes, namespaces and trails are opaque pointers here and
  the table does no locking (FileSystem.Mounts does), so the host tests
  build it.
}
unit FileSystem.MountTable;

{$mode objfpc}

interface

const
  MaximumMounts = 64;
  MaximumMountPathBytes = 1024;

  { TMountRecord.Flags }
  MountFlagReadOnly = $01;
  MountFlagNoExecute = $02;
  MountFlagNoSetId = $04;

type
  TMountKind = (MountKindVolume, MountKindBind, MountKindTop);

  PMountRecord = ^TMountRecord;
  TMountRecord = record
    InUse: Boolean;
    Kind: TMountKind;
    { Counted up whenever the record is taken out, so a holder of an old
      pointer can tell it was reused. }
    Generation: QWord;
    Namespace: Pointer;
    { The volume holding the mount point, the view it is in (nil: the
      volume's own), the mount point's node (referenced) and number,
      and its trail from Parent's root (a saved trail, followed through
      renames). Unused for MountKindTop. }
    Parent: Pointer;
    ParentMount: PMountRecord;
    MountPointNode: Pointer;
    MountPointNumber: QWord;
    MountPointTrail: Pointer;
    { The volume mounted, and for a bind mount the folder of it shown
      (referenced), its number and its trail from Child's root. }
    Child: Pointer;
    RootNode: Pointer;
    RootNumber: QWord;
    RootTrail: Pointer;
    { Propagation (see above). }
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    IsUnbindable: Boolean;
    { Per-mount flags (MountFlag*, see above). }
    Flags: LongWord;
    { Files open for writing that were opened through this mount (the
      record last crossed on their path): MountFlagReadOnly is refused
      while there are any. }
    OpenWriters: LongInt;
  end;

  TMountTable = record
    Records: array[0..MaximumMounts - 1] of TMountRecord;
    LastGeneration: QWord;
    LastGroup: LongWord;
  end;

  TMountRecordList = record
    Count: Integer;
    Items: array[0..MaximumMounts - 1] of PMountRecord;
  end;

  TPropagationChange = (PropagationMakeShared, PropagationMakeSlave, PropagationMakePrivate,
    PropagationMakeUnbindable);

procedure InitializeMountTable(out Table: TMountTable);

{ A free record, marked in use with a new generation and the rest
  zeroed; nil if the table is full. }
function NewMountRecord(var Table: TMountTable; Kind: TMountKind; Namespace: Pointer): PMountRecord;
procedure RemoveMount(var Table: TMountTable; MountRecord: PMountRecord);

{ The record mounted on node NodeNumber of Parent seen through
  ParentMount, in Namespace; nil if none. }
function FindMountAt(var Table: TMountTable; Namespace, Parent: Pointer; ParentMount: PMountRecord;
  NodeNumber: QWord): PMountRecord;
{ Volume's own mount (MountKindVolume) in Namespace, or nil. }
function FindPrimaryMount(var Table: TMountTable; Namespace, Volume: Pointer): PMountRecord;
{ Volume's MountKindTop record in Namespace, or nil. }
function FindTopRecord(var Table: TMountTable; Namespace, Volume: Pointer): PMountRecord;
{ The record whose propagation a mount on (Volume, ViewMount) follows:
  the bind mount itself, else Volume's primary mount, else its top
  record; nil when there is none (private). }
function ContainingRecord(var Table: TMountTable; Namespace, Volume: Pointer;
  ViewMount: PMountRecord): PMountRecord;

{ The volume at the top of the chain of mounts above (Volume, ViewMount)
  in Namespace: the volume mounted nowhere where its path starts. }
function TopVolumeOf(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord): Pointer;
{ True if (Volume, ViewMount) is Ancestor, or is reached through a
  mount on a directory of Ancestor's (in Namespace). }
function IsMountedBelow(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord;
  Ancestor: Pointer): Boolean;

{ True if (Volume, ViewMount) is reached through MountRecord: the view
  is MountRecord's own, or hangs from a mount inside it (in Namespace). }
function IsInsideMount(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord;
  MountRecord: PMountRecord): Boolean;

{ Records (of any namespace) whose mount point is on Volume / that
  mount Volume (as Child). }
function CountMountsOn(var Table: TMountTable; Volume: Pointer): Integer;
function CountMountsOf(var Table: TMountTable; Volume: Pointer): Integer;
{ Records in the view MountRecord gives (its ParentMount is it). }
function CountMountsThrough(var Table: TMountTable; MountRecord: PMountRecord): Integer;
{ The Index-th record in use of Namespace (from 0), MountKindTop left
  out; nil after the last. }
function MountAt(var Table: TMountTable; Namespace: Pointer; Index: Integer): PMountRecord;

{ A new peer group number. }
function NewPeerGroup(var Table: TMountTable): LongWord;
{ Applies a propagation change to one record (Linux's rules: a slave of
  a private mount stays private; a shared mount made a slave receives
  from its former peers). }
procedure ChangePropagation(var Table: TMountTable; MountRecord: PMountRecord; Change: TPropagationChange);
{ The records a mount made inside Source passes on to: Source's peers,
  their slaves, the slaves' peers, and so on (Source itself left out).
  Nothing when Source is not shared. }
procedure PropagationTargets(var Table: TMountTable; Source: PMountRecord; out Targets: TMountRecordList);
{ The group a copy made at Target gets from a new mount in group
  NewGroup made at Source: a peer of Source gives a peer (PeerGroup
  NewGroup), a slave a slave (MasterGroup NewGroup). }
procedure PropagatedGroups(var Table: TMountTable; Source, Target: PMountRecord; NewGroup: LongWord;
  out PeerGroup, MasterGroup: LongWord);

{ Destination := Base + "/" + Tail, with no doubled separator; False if
  it does not fit. }
function JoinMountPath(Base, Tail, Destination: PChar; Capacity: Integer): Boolean;

implementation

function TextLengthOf(Text: PChar): Integer;
begin
  Result := 0;
  if Text = nil then
    Exit;
  while Text[Result] <> #0 do
    Inc(Result);
end;

procedure ClearRecord(var MountRecord: TMountRecord);
var
  Bytes: PByte;
  Index: PtrUInt;
begin
  { No runtime here (the host tests build this unit too). }
  Bytes := PByte(@MountRecord);
  for Index := 1 to SizeOf(MountRecord) do
  begin
    Bytes^ := 0;
    Inc(Bytes);
  end;
end;

procedure InitializeMountTable(out Table: TMountTable);
var
  Index: Integer;
begin
  for Index := 0 to MaximumMounts - 1 do
    ClearRecord(Table.Records[Index]);
  Table.LastGeneration := 0;
  Table.LastGroup := 0;
end;

function NewMountRecord(var Table: TMountTable; Kind: TMountKind; Namespace: Pointer): PMountRecord;
var
  Index: Integer;
begin
  for Index := 0 to MaximumMounts - 1 do
    if not Table.Records[Index].InUse then
    begin
      Result := @Table.Records[Index];
      ClearRecord(Result^);
      Inc(Table.LastGeneration);
      Result^.Generation := Table.LastGeneration;
      Result^.InUse := True;
      Result^.Kind := Kind;
      Result^.Namespace := Namespace;
      Exit;
    end;
  Result := nil;
end;

procedure RemoveMount(var Table: TMountTable; MountRecord: PMountRecord);
begin
  ClearRecord(MountRecord^);
  Inc(Table.LastGeneration);
  MountRecord^.Generation := Table.LastGeneration;
end;

function FindMountAt(var Table: TMountTable; Namespace, Parent: Pointer; ParentMount: PMountRecord;
  NodeNumber: QWord): PMountRecord;
var
  Index: Integer;
begin
  for Index := 0 to MaximumMounts - 1 do
  begin
    Result := @Table.Records[Index];
    if Result^.InUse and (Result^.Kind <> MountKindTop) and (Result^.Namespace = Namespace) and
       (Result^.Parent = Parent) and (Result^.ParentMount = ParentMount) and
       (Result^.MountPointNumber = NodeNumber) then
      Exit;
  end;
  Result := nil;
end;

function FindRecordOfKind(var Table: TMountTable; Namespace, Volume: Pointer; Kind: TMountKind): PMountRecord;
var
  Index: Integer;
begin
  for Index := 0 to MaximumMounts - 1 do
  begin
    Result := @Table.Records[Index];
    if Result^.InUse and (Result^.Kind = Kind) and (Result^.Namespace = Namespace) and
       (Result^.Child = Volume) then
      Exit;
  end;
  Result := nil;
end;

function FindPrimaryMount(var Table: TMountTable; Namespace, Volume: Pointer): PMountRecord;
begin
  Result := FindRecordOfKind(Table, Namespace, Volume, MountKindVolume);
end;

function FindTopRecord(var Table: TMountTable; Namespace, Volume: Pointer): PMountRecord;
begin
  Result := FindRecordOfKind(Table, Namespace, Volume, MountKindTop);
end;

function ContainingRecord(var Table: TMountTable; Namespace, Volume: Pointer;
  ViewMount: PMountRecord): PMountRecord;
begin
  if ViewMount <> nil then
    Exit(ViewMount);
  Result := FindPrimaryMount(Table, Namespace, Volume);
  if Result = nil then
    Result := FindTopRecord(Table, Namespace, Volume);
end;

{ The record (Volume, ViewMount) hangs from: the bind mount, or the
  volume's primary mount; nil at the top. }
function MountAbove(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord): PMountRecord;
begin
  if ViewMount <> nil then
    Result := ViewMount
  else
    Result := FindPrimaryMount(Table, Namespace, Volume);
end;

function TopVolumeOf(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord): Pointer;
var
  Above: PMountRecord;
  Steps: Integer;
begin
  Result := Volume;
  Steps := 0;
  Above := MountAbove(Table, Namespace, Volume, ViewMount);
  while (Above <> nil) and (Steps <= MaximumMounts) do
  begin
    Result := Above^.Parent;
    Above := MountAbove(Table, Namespace, Above^.Parent, Above^.ParentMount);
    Inc(Steps);
  end;
end;

function IsMountedBelow(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord;
  Ancestor: Pointer): Boolean;
var
  Above: PMountRecord;
  Steps: Integer;
begin
  if Volume = Ancestor then
    Exit(True);
  Steps := 0;
  Above := MountAbove(Table, Namespace, Volume, ViewMount);
  while (Above <> nil) and (Steps <= MaximumMounts) do
  begin
    if Above^.Parent = Ancestor then
      Exit(True);
    Above := MountAbove(Table, Namespace, Above^.Parent, Above^.ParentMount);
    Inc(Steps);
  end;
  Result := False;
end;

function IsInsideMount(var Table: TMountTable; Namespace, Volume: Pointer; ViewMount: PMountRecord;
  MountRecord: PMountRecord): Boolean;
var
  Above: PMountRecord;
  Steps: Integer;
begin
  Steps := 0;
  Above := MountAbove(Table, Namespace, Volume, ViewMount);
  while (Above <> nil) and (Steps <= MaximumMounts) do
  begin
    if Above = MountRecord then
      Exit(True);
    Above := MountAbove(Table, Namespace, Above^.Parent, Above^.ParentMount);
    Inc(Steps);
  end;
  Result := False;
end;

function CountMountsOn(var Table: TMountTable; Volume: Pointer): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumMounts - 1 do
    if Table.Records[Index].InUse and (Table.Records[Index].Kind <> MountKindTop) and
       (Table.Records[Index].Parent = Volume) then
      Inc(Result);
end;

function CountMountsOf(var Table: TMountTable; Volume: Pointer): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumMounts - 1 do
    if Table.Records[Index].InUse and (Table.Records[Index].Kind <> MountKindTop) and
       (Table.Records[Index].Child = Volume) then
      Inc(Result);
end;

function CountMountsThrough(var Table: TMountTable; MountRecord: PMountRecord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumMounts - 1 do
    if Table.Records[Index].InUse and (Table.Records[Index].Kind <> MountKindTop) and
       (Table.Records[Index].ParentMount = MountRecord) then
      Inc(Result);
end;

function MountAt(var Table: TMountTable; Namespace: Pointer; Index: Integer): PMountRecord;
var
  RecordIndex: Integer;
  Seen: Integer;
begin
  Seen := 0;
  for RecordIndex := 0 to MaximumMounts - 1 do
  begin
    Result := @Table.Records[RecordIndex];
    if Result^.InUse and (Result^.Kind <> MountKindTop) and (Result^.Namespace = Namespace) then
    begin
      if Seen = Index then
        Exit;
      Inc(Seen);
    end;
  end;
  Result := nil;
end;

function NewPeerGroup(var Table: TMountTable): LongWord;
begin
  Inc(Table.LastGroup);
  if Table.LastGroup = 0 then
    Inc(Table.LastGroup);
  Result := Table.LastGroup;
end;

procedure ChangePropagation(var Table: TMountTable; MountRecord: PMountRecord; Change: TPropagationChange);
begin
  case Change of
    PropagationMakeShared:
      begin
        if MountRecord^.PeerGroup = 0 then
          MountRecord^.PeerGroup := NewPeerGroup(Table);
        MountRecord^.IsUnbindable := False;
      end;
    PropagationMakeSlave:
      begin
        { A shared mount receives from its former peers from now on; a
          slave stays one (of its master); a private one stays private. }
        if MountRecord^.PeerGroup <> 0 then
          MountRecord^.MasterGroup := MountRecord^.PeerGroup;
        MountRecord^.PeerGroup := 0;
      end;
    PropagationMakePrivate:
      begin
        MountRecord^.PeerGroup := 0;
        MountRecord^.MasterGroup := 0;
        MountRecord^.IsUnbindable := False;
      end;
    PropagationMakeUnbindable:
      begin
        MountRecord^.PeerGroup := 0;
        MountRecord^.MasterGroup := 0;
        MountRecord^.IsUnbindable := True;
      end;
  end;
end;

function ListHolds(const List: TMountRecordList; MountRecord: PMountRecord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    if List.Items[Index] = MountRecord then
      Exit(True);
  Result := False;
end;

procedure AddToList(var List: TMountRecordList; MountRecord: PMountRecord);
begin
  if (List.Count < MaximumMounts) and not ListHolds(List, MountRecord) then
  begin
    List.Items[List.Count] := MountRecord;
    Inc(List.Count);
  end;
end;

procedure PropagationTargets(var Table: TMountTable; Source: PMountRecord; out Targets: TMountRecordList);
var
  Groups: array[0..MaximumMounts - 1] of LongWord;
  GroupCount: Integer;
  GroupIndex: Integer;
  Index: Integer;
  Candidate: PMountRecord;
  KnownGroup: Boolean;
  Known: Integer;
begin
  Targets.Count := 0;
  if (Source = nil) or (Source^.PeerGroup = 0) then
    Exit;
  { Breadth first over the groups that receive: Source's own, then the
    peer groups of every slave of a group already reached. }
  Groups[0] := Source^.PeerGroup;
  GroupCount := 1;
  GroupIndex := 0;
  while GroupIndex < GroupCount do
  begin
    for Index := 0 to MaximumMounts - 1 do
    begin
      Candidate := @Table.Records[Index];
      if not Candidate^.InUse or (Candidate = Source) then
        Continue;
      if (Candidate^.PeerGroup = Groups[GroupIndex]) or (Candidate^.MasterGroup = Groups[GroupIndex]) then
      begin
        AddToList(Targets, Candidate);
        if (Candidate^.MasterGroup = Groups[GroupIndex]) and (Candidate^.PeerGroup <> 0) then
        begin
          KnownGroup := False;
          for Known := 0 to GroupCount - 1 do
            if Groups[Known] = Candidate^.PeerGroup then
              KnownGroup := True;
          if not KnownGroup and (GroupCount < MaximumMounts) then
          begin
            Groups[GroupCount] := Candidate^.PeerGroup;
            Inc(GroupCount);
          end;
        end;
      end;
    end;
    Inc(GroupIndex);
  end;
end;

procedure PropagatedGroups(var Table: TMountTable; Source, Target: PMountRecord; NewGroup: LongWord;
  out PeerGroup, MasterGroup: LongWord);
begin
  PeerGroup := 0;
  MasterGroup := 0;
  if NewGroup = 0 then
    Exit;
  if (Source <> nil) and (Target^.PeerGroup <> 0) and (Target^.PeerGroup = Source^.PeerGroup) then
    PeerGroup := NewGroup
  else
    MasterGroup := NewGroup;
end;

function JoinMountPath(Base, Tail, Destination: PChar; Capacity: Integer): Boolean;
var
  BaseLength: Integer;
  Position: Integer;
  Index: Integer;
begin
  Result := False;
  if Capacity <= 0 then
    Exit;
  BaseLength := TextLengthOf(Base);
  while (BaseLength > 0) and (Base[BaseLength - 1] = '/') do
    Dec(BaseLength);
  if Tail <> nil then
    while Tail^ = '/' do
      Inc(Tail);
  if BaseLength + 1 + TextLengthOf(Tail) + 1 > Capacity then
    Exit;
  Position := 0;
  for Index := 0 to BaseLength - 1 do
  begin
    Destination[Position] := Base[Index];
    Inc(Position);
  end;
  Destination[Position] := '/';
  Inc(Position);
  Index := 0;
  while (Tail <> nil) and (Tail[Index] <> #0) do
  begin
    Destination[Position] := Tail[Index];
    Inc(Position);
    Inc(Index);
  end;
  { "/" alone, not "/" plus nothing plus a separator. }
  if (Position > 1) and (Destination[Position - 1] = '/') then
    Dec(Position);
  Destination[Position] := #0;
  Result := True;
end;

end.
