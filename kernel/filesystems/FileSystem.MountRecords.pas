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
  The plumbing of the mount table for FileSystem.Mounts and
  FileSystem.MountChanges: the operation lock that serializes every
  change of the table, records made of their parts and taken out again
  (with the node references and trails they hold), and the reports.

  Locking: the operation lock is taken first; the volume locks and the
  record lock (FileSystem.MountViews) inside it, never the other way
  round. A record is entered and taken out with the parent volume's
  lock held, so path resolution (which looks mounts up with it held)
  never sees one half made.
}
unit FileSystem.MountRecords;

{$mode objfpc}

interface

uses
  FileSystem.Types,
  FileSystem.NodeTrails,
  FileSystem.MountTable,
  FileSystem.MountNamespaces,
  FileSystem.MountViews;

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
    Flags: LongWord;
  end;

  { Picks records for DetachSelected. Record lock held. }
  TRecordSelector = function(MountRecord: PMountRecord; Context: Pointer): Boolean;

procedure InitializeMountRecords;
procedure LockMountOperations;
procedure UnlockMountOperations;

procedure ReportMount(MountRecord: PMountRecord);
procedure ReportUnmount(Volume: PVolume; Forced: Boolean);
{ A lazy unmount: the volume goes when it is no longer in use. }
procedure ReportLazyUnmount(Volume: PVolume);

procedure ReferenceNodeOfVolume(Volume: PVolume; Node: PNode);
{ A copy of Trail (nil if Trail is nil or memory ran out). }
function DuplicateTrail(Trail: PNodeTrail): PNodeTrail;
{ Gives back what Parts holds. }
procedure ReleaseParts(var Parts: TRecordParts);

{ Enters a record made of Parts (operation lock held); nil, with Parts
  given back, if the table is full or the parent volume went away. }
function InsertRecord(var Parts: TRecordParts): PMountRecord;
{ Takes a record out (operation lock held): watches below its mount
  point hear of it, then its nodes are given back. }
procedure DetachRecord(MountRecord: PMountRecord);
{ Records hang from MountRecord: mounts through a bind mount, or on a
  volume's own view where MountRecord is its primary mount. Record lock
  held. }
function HasDependents(MountRecord: PMountRecord): Boolean;
{ Detaches every record Selected picks (operation lock held), those
  hanging from others first. }
procedure DetachSelected(Selected: TRecordSelector; Context: Pointer);
function SelectChildOf(MountRecord: PMountRecord; Context: Pointer): Boolean;
function SelectParentOrChildOf(MountRecord: PMountRecord; Context: Pointer): Boolean;
function SelectNamespace(MountRecord: PMountRecord; Context: Pointer): Boolean;

{ The view a record gives: a bind mount's own, a volume's own (nil). }
function ViewOf(MountRecord: PMountRecord): PMountRecord;
{ True if View still names the record it was noted with. Record lock
  held. }
function ViewIsCurrent(const View: TMountView): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  FileSystem.Files,
  FileSystem.Watches,
  Debug.Output;

var
  OperationLock: TMutex;

procedure InitializeMountRecords;
begin
  InitializeMutex(OperationLock);
end;

procedure LockMountOperations;
begin
  AcquireMutex(OperationLock);
end;

procedure UnlockMountOperations;
begin
  ReleaseMutex(OperationLock);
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

procedure ReportLazyUnmount(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWriteLine(': unmounted lazily, goes when no longer in use');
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
    Result^.Flags := Parts.Flags;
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

{ The view a record gives: a bind mount's own, a volume's own (nil). }
function ViewOf(MountRecord: PMountRecord): PMountRecord;
begin
  if MountRecord^.Kind = MountKindBind then
    Result := MountRecord
  else
    Result := nil;
end;

{ True if View still names the record it was noted with. Record lock
  held. }
function ViewIsCurrent(const View: TMountView): Boolean;
begin
  Result := (View.Mount = nil) or (View.Mount^.InUse and (View.Mount^.Generation = View.Generation));
end;

end.
