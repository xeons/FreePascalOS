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
  System calls for named scheduling groups (Kernel.GroupRegistry):
  creating and removing them, their weights and hard caps, putting
  processes in them (root only), and listing them (anyone).
}
unit Processes.GroupCalls;

{$mode objfpc}

interface

function PerformCreateSchedulingGroup(NameAddress, ParentId: QWord): Int64;
function PerformDeleteSchedulingGroup(GroupId: QWord): Int64;
function PerformSetSchedulingGroupLimits(GroupId, Weight, Quota, Period: QWord): Int64;
function PerformMoveToSchedulingGroup(ProcessId, GroupId: QWord): Int64;
function PerformListSchedulingGroups(Address, Capacity: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.GroupRegistry,
  Objects.Manager,
  Processes.Process,
  Processes.Thread,
  Processes.SecurityCalls,
  Processes.UserAccess;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

function PerformCreateSchedulingGroup(NameAddress, ParentId: QWord): Int64;
var
  Name: array[0..GroupNameCapacity - 1] of Char;
  Error: LongInt;
  Id: LongWord;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  if CopyStringFromUser(NameAddress, @Name[0], GroupNameCapacity) < 0 then
    Exit(Failure(ErrorBadAddress));
  Id := CreateNamedGroup(@Name[0], LongWord(ParentId), Error);
  if Id = 0 then
    Exit(Failure(Error));
  Result := Id;
end;

function PerformDeleteSchedulingGroup(GroupId: QWord): Int64;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Result := Failure(DeleteNamedGroup(LongWord(GroupId)));
end;

function PerformSetSchedulingGroupLimits(GroupId, Weight, Quota, Period: QWord): Int64;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  if Weight > High(LongWord) then
    Exit(Failure(ErrorInvalidArgument));
  Result := Failure(SetNamedGroupLimits(LongWord(GroupId), LongWord(Weight), Quota, Period));
end;

function PerformMoveToSchedulingGroup(ProcessId, GroupId: QWord): Int64;
var
  Target: PProcess;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Target := ReferenceProcess(ProcessId);
  if Target = nil then
    Exit(Failure(ErrorNoSuchProcess));
  Result := Failure(MoveIntoNamedGroup(@Target^.SchedulingGroup, LongWord(GroupId)));
  DereferenceObject(Target);
end;

function PerformListSchedulingGroups(Address, Capacity: QWord): Int64;
var
  Records: PAbiSchedulingGroup;
  Information: TNamedGroupInformation;
  Count, Index: LongWord;
  Now: QWord;
begin
  if Capacity > MaximumNamedGroups then
    Capacity := MaximumNamedGroups;
  Records := nil;
  if Capacity > 0 then
  begin
    Records := PAbiSchedulingGroup(AllocateZeroedKernelMemory(Capacity * SizeOf(TAbiSchedulingGroup)));
    if Records = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  Now := ClockNanoseconds;
  Count := 0;
  Index := 0;
  while DescribeNamedGroup(Index, Now, Information) do
  begin
    if Count < Capacity then
    begin
      Records[Count].Id := Information.Id;
      Records[Count].ParentId := Information.ParentId;
      Records[Count].Weight := Information.Weight;
      Records[Count].Members := Information.Members;
      Records[Count].Children := Information.Children;
      Records[Count].Throttled := Ord(Information.Throttled);
      Records[Count].QuotaNanoseconds := Information.QuotaNanoseconds;
      Records[Count].PeriodNanoseconds := Information.PeriodNanoseconds;
      Records[Count].ThrottleCount := Information.ThrottleCount;
      Records[Count].UsedThousandths := Information.UsedThousandths;
      CopyText(@Records[Count].Name[0], @Information.Name[0], SizeOf(Records[Count].Name));
    end;
    Inc(Count);
    Inc(Index);
  end;
  Result := Count;
  if (Records <> nil) and (Count > 0) then
  begin
    if Count > Capacity then
      Count := Capacity;
    if CopyToUser(Address, Records, Count * SizeOf(TAbiSchedulingGroup)) <> ErrorNone then
      Result := Failure(ErrorBadAddress);
  end;
  if Records <> nil then
    FreeKernelMemory(Records);
end;

end.
