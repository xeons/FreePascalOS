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
  Named scheduling groups: groups processes are put in, and groups in
  groups (a session, a user, a service, any other name), each with a
  weight and a hard cap (Kernel.GroupLimits, Kernel.SchedulingGroups).
  At most MaximumNamedGroups, each with an id (1, 2, ...), a name and a
  parent (0: the top), at most MaximumNamedGroupDepth deep.

  The table is changed under RegistryLock (a spin lock, at dispatch
  level, taken before any group's lock); a slot is reused only once its
  group is empty: no process (Members) and no group (Children) in it,
  so the scheduler may follow parent pointers without the lock.
}
unit Kernel.GroupRegistry;

{$mode objfpc}

interface

uses
  Kernel.SchedulingGroups;

const
  MaximumNamedGroups = 64;
  MaximumNamedGroupDepth = 8;
  GroupNameCapacity = 32;

type
  TNamedGroupInformation = record
    Id: LongWord;
    ParentId: LongWord;
    Name: array[0..GroupNameCapacity - 1] of Char;
    Weight: LongWord;
    QuotaNanoseconds: QWord;
    PeriodNanoseconds: QWord;
    { Processes and groups directly in it. }
    Members: LongWord;
    Children: LongWord;
    ThrottleCount: QWord;
    Throttled: Boolean;
    UsedThousandths: QWord;
  end;

procedure InitializeGroupRegistry;
{ A new group Name in ParentId (0: the top): its id, or 0 with Error set
  (ErrorExists, ErrorTooManyHandles: the table is full, ErrorNotFound,
  ErrorInvalidArgument: too deep or a bad name). }
function CreateNamedGroup(Name: PChar; ParentId: LongWord; out Error: LongInt): LongWord;
{ ErrorBusy while something is in it. }
function DeleteNamedGroup(Id: LongWord): LongInt;
function SetNamedGroupLimits(Id, Weight: LongWord; Quota, Period: QWord): LongInt;
{ The id of the group named Name, or 0. }
function FindNamedGroup(Name: PChar): LongWord;
{ Puts Group (a process's) into named group Id (0: the top). }
function MoveIntoNamedGroup(Group: PSchedulingGroup; Id: LongWord): LongInt;
{ A process's group goes away: out of its named group. }
procedure LeaveNamedGroup(Group: PSchedulingGroup);
{ The named group Group is in (0: none). }
function NamedGroupIdOf(Group: PSchedulingGroup): LongWord;
{ The Index'th group in use (from 0); False past the end. }
function DescribeNamedGroup(Index: LongWord; Now: QWord; out Information: TNamedGroupInformation): Boolean;
{ When the first throttled group's period ends (High(QWord): none). }
function EarliestThrottleEnd(Now: QWord): QWord;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.GroupLimits;

type
  TNamedGroup = record
    Group: TSchedulingGroup;
    InUse: Boolean;
    Id: LongWord;
    ParentId: LongWord;
    Name: array[0..GroupNameCapacity - 1] of Char;
    Members: LongWord;
    Children: LongWord;
  end;
  PNamedGroup = ^TNamedGroup;

var
  Groups: array[0..MaximumNamedGroups - 1] of TNamedGroup;
  RegistryLock: TSpinLock;

procedure InitializeGroupRegistry;
var
  Index: Integer;
begin
  InitializeSpinLock(RegistryLock);
  for Index := 0 to MaximumNamedGroups - 1 do
  begin
    Groups[Index].InUse := False;
    Groups[Index].Id := Index + 1;
  end;
end;

{ RegistryLock held. }
function SlotOf(Id: LongWord): PNamedGroup;
begin
  if (Id = 0) or (Id > MaximumNamedGroups) or not Groups[Id - 1].InUse then
    Exit(nil);
  Result := @Groups[Id - 1];
end;

function SlotOfGroup(Group: PSchedulingGroup): PNamedGroup;
var
  Index: Integer;
begin
  for Index := 0 to MaximumNamedGroups - 1 do
    if Groups[Index].InUse and (@Groups[Index].Group = Group) then
      Exit(@Groups[Index]);
  Result := nil;
end;

function DepthOf(Id: LongWord): Integer;
var
  Slot: PNamedGroup;
begin
  Result := 0;
  Slot := SlotOf(Id);
  while (Slot <> nil) and (Result <= MaximumNamedGroupDepth) do
  begin
    Inc(Result);
    Slot := SlotOf(Slot^.ParentId);
  end;
end;

function FindLocked(Name: PChar): LongWord;
var
  Index: Integer;
begin
  for Index := 0 to MaximumNamedGroups - 1 do
    if Groups[Index].InUse and TextIsEqual(@Groups[Index].Name[0], Name) then
      Exit(Groups[Index].Id);
  Result := 0;
end;

{ The weights of the groups in ParentId, kept where the scheduler reads
  them. }
procedure AddWeight(ParentId: LongWord; Delta: LongInt);
var
  Parent: PNamedGroup;
begin
  Parent := SlotOf(ParentId);
  if Parent = nil then
    TopGroupWeights := LongWord(LongInt(TopGroupWeights) + Delta)
  else
    Parent^.Group.ChildWeights := LongWord(LongInt(Parent^.Group.ChildWeights) + Delta);
end;

function CreateNamedGroup(Name: PChar; ParentId: LongWord; out Error: LongInt): LongWord;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Slot: PNamedGroup;
  Parent: PNamedGroup;
begin
  Result := 0;
  Error := ErrorNone;
  if (Name = nil) or (Name[0] = #0) or (TextLength(Name) >= GroupNameCapacity) then
  begin
    Error := ErrorInvalidArgument;
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Parent := SlotOf(ParentId);
  if (ParentId <> 0) and (Parent = nil) then
    Error := ErrorNotFound
  else if FindLocked(Name) <> 0 then
    Error := ErrorExists
  else if DepthOf(ParentId) >= MaximumNamedGroupDepth then
    Error := ErrorInvalidArgument
  else
  begin
    Error := ErrorTooManyHandles;
    for Index := 0 to MaximumNamedGroups - 1 do
      if not Groups[Index].InUse then
      begin
        Slot := @Groups[Index];
        InitializeSchedulingGroup(Slot^.Group);
        if Parent <> nil then
          Slot^.Group.Parent := @Parent^.Group;
        Slot^.ParentId := ParentId;
        CopyText(@Slot^.Name[0], Name, GroupNameCapacity);
        Slot^.Members := 0;
        Slot^.Children := 0;
        Slot^.InUse := True;
        if Parent <> nil then
          Inc(Parent^.Children);
        AddWeight(ParentId, Slot^.Group.Weight);
        Result := Slot^.Id;
        Error := ErrorNone;
        Break;
      end;
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function DeleteNamedGroup(Id: LongWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Slot: PNamedGroup;
  Parent: PNamedGroup;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Slot := SlotOf(Id);
  if Slot = nil then
    Result := ErrorNotFound
  else if (Slot^.Members <> 0) or (Slot^.Children <> 0) then
    Result := ErrorBusy
  else
  begin
    AddWeight(Slot^.ParentId, -LongInt(Slot^.Group.Weight));
    Parent := SlotOf(Slot^.ParentId);
    if Parent <> nil then
      Dec(Parent^.Children);
    Slot^.InUse := False;
    Result := ErrorNone;
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function SetNamedGroupLimits(Id, Weight: LongWord; Quota, Period: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  GroupLevel: TPriorityLevel;
  Slot: PNamedGroup;
begin
  if Period = 0 then
    Period := DefaultGroupPeriod;
  if not GroupLimitsValid(Weight, Quota, Period) then
    Exit(ErrorInvalidArgument);
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Slot := SlotOf(Id);
  if Slot = nil then
    Result := ErrorNotFound
  else
  begin
    AddWeight(Slot^.ParentId, LongInt(Weight) - LongInt(Slot^.Group.Weight));
    Slot^.Group.Weight := Weight;
    GroupLevel := AcquireSpinLock(Slot^.Group.Lock);
    Slot^.Group.QuotaNanoseconds := Quota;
    Slot^.Group.PeriodNanoseconds := Period;
    Slot^.Group.PeriodStart := 0;
    Slot^.Group.UsedInPeriod := 0;
    Slot^.Group.ThrottledUntil := 0;
    ReleaseSpinLock(Slot^.Group.Lock, GroupLevel);
    Result := ErrorNone;
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function FindNamedGroup(Name: PChar): LongWord;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := FindLocked(Name);
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function MoveIntoNamedGroup(Group: PSchedulingGroup; Id: LongWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Target, Old: PNamedGroup;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Target := SlotOf(Id);
  if (Id <> 0) and (Target = nil) then
    Result := ErrorNotFound
  else
  begin
    if Group^.Parent <> nil then
    begin
      Old := SlotOfGroup(Group^.Parent);
      if (Old <> nil) and (Old^.Members > 0) then
        Dec(Old^.Members);
    end;
    if Target = nil then
      Group^.Parent := nil
    else
    begin
      Inc(Target^.Members);
      Group^.Parent := @Target^.Group;
    end;
    Result := ErrorNone;
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

procedure LeaveNamedGroup(Group: PSchedulingGroup);
begin
  if Group^.Parent <> nil then
    MoveIntoNamedGroup(Group, 0);
end;

function NamedGroupIdOf(Group: PSchedulingGroup): LongWord;
var
  PreviousLevel: TPriorityLevel;
  Slot: PNamedGroup;
begin
  Result := 0;
  if Group^.Parent = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Slot := SlotOfGroup(Group^.Parent);
  if Slot <> nil then
    Result := Slot^.Id;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function DescribeNamedGroup(Index: LongWord; Now: QWord; out Information: TNamedGroupInformation): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongWord;
  Seen: LongWord;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Result := False;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Seen := 0;
  for Slot := 0 to MaximumNamedGroups - 1 do
  begin
    if not Groups[Slot].InUse then
      Continue;
    if Seen = Index then
    begin
      Information.Id := Groups[Slot].Id;
      Information.ParentId := Groups[Slot].ParentId;
      CopyText(@Information.Name[0], @Groups[Slot].Name[0], GroupNameCapacity);
      Information.Weight := Groups[Slot].Group.Weight;
      Information.QuotaNanoseconds := Groups[Slot].Group.QuotaNanoseconds;
      Information.PeriodNanoseconds := Groups[Slot].Group.PeriodNanoseconds;
      Information.Members := Groups[Slot].Members;
      Information.Children := Groups[Slot].Children;
      Information.ThrottleCount := Groups[Slot].Group.ThrottleCount;
      Information.Throttled := Groups[Slot].Group.ThrottledUntil > Now;
      Information.UsedThousandths := SchedulingGroupProcessorsUsed(@Groups[Slot].Group, Now);
      Result := True;
      Break;
    end;
    Inc(Seen);
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function EarliestThrottleEnd(Now: QWord): QWord;
var
  Index: Integer;
  Until_: QWord;
begin
  Result := High(QWord);
  for Index := 0 to MaximumNamedGroups - 1 do
    if Groups[Index].InUse then
    begin
      Until_ := Groups[Index].Group.ThrottledUntil;
      if (Until_ > Now) and (Until_ < Result) then
        Result := Until_;
    end;
end;

end.
