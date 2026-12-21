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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Named scheduling groups (the kernel's Kernel.GroupRegistry): groups of
  processes, and groups of groups, with a weight among their siblings
  and a hard cap of processor time per period. Changing them is for
  root; anyone may list them.
}
unit Sys.SchedulingGroups;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TSchedulingGroupArray = array of TAbiSchedulingGroup;

{ Each returns 0 (CreateSchedulingGroup: the new id) or minus an Abi
  error. Quota 0: no cap; Period 0: 100 ms. }
function CreateSchedulingGroup(const Name: string; ParentId: LongWord = 0): Int64;
function DeleteSchedulingGroup(Id: LongWord): Int64;
function SetSchedulingGroupLimits(Id, Weight: LongWord; QuotaNanoseconds, PeriodNanoseconds: QWord): Int64;
function MoveToSchedulingGroup(ProcessId: QWord; Id: LongWord): Int64;
function ListSchedulingGroups: TSchedulingGroupArray;
{ The id of the group named Name, or 0. }
function FindSchedulingGroup(const Name: string): LongWord;

implementation

function CreateSchedulingGroup(const Name: string; ParentId: LongWord): Int64;
begin
  Result := SystemCall(CallCreateSchedulingGroup, QWord(PChar(Name)), ParentId, 0, 0, 0, 0);
end;

function DeleteSchedulingGroup(Id: LongWord): Int64;
begin
  Result := SystemCall(CallDeleteSchedulingGroup, Id, 0, 0, 0, 0, 0);
end;

function SetSchedulingGroupLimits(Id, Weight: LongWord; QuotaNanoseconds, PeriodNanoseconds: QWord): Int64;
begin
  Result := SystemCall(CallSetSchedulingGroupLimits, Id, Weight, QuotaNanoseconds, PeriodNanoseconds, 0, 0);
end;

function MoveToSchedulingGroup(ProcessId: QWord; Id: LongWord): Int64;
begin
  Result := SystemCall(CallMoveToSchedulingGroup, ProcessId, Id, 0, 0, 0, 0);
end;

function ListSchedulingGroups: TSchedulingGroupArray;
const
  Most = 64;
var
  Count: Int64;
begin
  Result := nil;
  SetLength(Result, Most);
  Count := SystemCall(CallListSchedulingGroups, QWord(@Result[0]), Most, 0, 0, 0, 0);
  if Count < 0 then
    Count := 0;
  if Count > Most then
    Count := Most;
  SetLength(Result, Count);
end;

function FindSchedulingGroup(const Name: string): LongWord;
var
  Groups: TSchedulingGroupArray;
  Index: Integer;
begin
  Result := 0;
  Groups := ListSchedulingGroups;
  for Index := 0 to High(Groups) do
    if StrPas(@Groups[Index].Name[0]) = Name then
      Exit(Groups[Index].Id);
end;

end.
