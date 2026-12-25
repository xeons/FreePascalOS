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
  A module copy's lifetime (migration phase 7, docs/architecture/
  driver-framework-recovery.md, "Hot swap" and "As built (phase 7)"):
  the bookkeeping of unloading and swapping, kept apart from the kernel
  so that the host test (make module-unload-host-test) runs it as it is.

  - A copy's states, as Linux's MODULE_STATE_* (include/linux/module.h)
    with two of the design's own: live; replacing (a swap moves its
    devices to another copy); going (being unloaded: no new reference,
    its code and data still there); kept (unloaded, but something still
    points into it, so its memory stays, never reused: "correctness
    beats freeing memory"); hung (left behind by recovery while a call
    into it never returned: its code stays mapped for that call).
  - Its references, Linux's module refcount (kernel/module/main.c:
    try_module_get fails once a module is not live, module_put): taken
    by kernel code that calls into a module outside a device's life.
  - The decision whether a copy may be unloaded, reloaded or rolled
    back now, in delete_module's order: not there; used by another
    module (a library module its dependents link against: EWOULDBLOCK);
    not live (already going: EBUSY); then the design's refusals: the
    system volume (an unload only: a reload holds its requests), a node
    whose driver cannot stop, references held (try_stop_module without
    force), and during system sleep a change waits for the resume.
  - What a value found by the reference scan points at in a copy
    (Modules.References): a routine's start (a routine pointer: a
    registration left behind), its data, its heap arena, or the middle
    of its code (a return address: not a reference outside a stack).
}
unit Modules.Lifetime;

{$mode objfpc}

interface

type
  TModuleCopyState = (ModuleCopyFree, ModuleCopyLive, ModuleCopyReplacing, ModuleCopyGoing, ModuleCopyKept,
    ModuleCopyHung);

  TModuleChange = (ModuleChangeUnload, ModuleChangeReload, ModuleChangeRollback);

  TModuleChangeDecision = (
    ModuleChangeAllowed,
    { System sleep runs: the change waits for the resume. }
    ModuleChangeWaitsForResume,
    ModuleChangeRefused,
    ModuleChangeNotLoaded);

  { What deciding a change needs to know about a copy. }
  TModuleChangeFacts = record
    Change: TModuleChange;
    Loaded: Boolean;
    State: TModuleCopyState;
    Name: PChar;
    { Live copies linking against it (a library module), and the first's
      name. }
    Users: LongInt;
    FirstUser: PChar;
    { References taken (ReferenceModule: Linux's module_refcount). }
    References: LongInt;
    { System sleep runs now. }
    Sleeping: Boolean;
    { A node it drives holds the system volume (its disk's name). }
    SystemVolume: Boolean;
    SystemVolumeDisk: PChar;
    { Nodes it drives whose driver cannot stop, the first's location
      and why. }
    Unstoppable: LongInt;
    FirstUnstoppable: PChar;
    UnstoppableReason: PChar;
    { A rollback's previous image is there. }
    HasPrevious: Boolean;
    { A copy of its own loaded beside it already (a swap not finished). }
    SwapRunning: Boolean;
  end;

function ModuleCopyStateName(State: TModuleCopyState): PChar;
function ModuleChangeName(Change: TModuleChange): PChar;
{ The states a copy may go to from State (anything else is a bug the
  loader refuses). }
function ModuleCopyMayBecome(State, Next: TModuleCopyState): Boolean;
{ Named by its name (its drivers registered, demand loading sees it
  loaded): live, or replacing while its swap runs. }
function ModuleCopyIsListedByName(State: TModuleCopyState): Boolean;
{ Its code and data are mapped and named in back traces. }
function ModuleCopyIsMapped(State: TModuleCopyState): Boolean;

{ try_module_get: one more reference, unless the copy is no longer live
  (going or gone). }
function TryTakeModuleReference(var References: LongInt; State: TModuleCopyState): Boolean;
{ module_put: one fewer (never below zero: False then, a put without a
  get). }
function GiveModuleReference(var References: LongInt): Boolean;

{ Whether Change may run now, and if not why (Reason, Capacity bytes). }
function DecideModuleChange(constref Facts: TModuleChangeFacts; Reason: PChar; Capacity: PtrUInt): TModuleChangeDecision;

type
  TModuleReferenceKind = (
    ModuleReferenceNone,
    { The start of one of its routines: a routine pointer. }
    ModuleReferenceRoutine,
    { Inside its code but not at a routine's start: a return address
      (only a reference on a stack). }
    ModuleReferenceCode,
    { Its read-only data, data and bss, its relocation tables. }
    ModuleReferenceData,
    { The protection key thunks the loader made for it. }
    ModuleReferenceThunk,
    { Its heap arena's window or one of its large blocks. }
    ModuleReferenceArena);

  TModuleRoutineQuery = function(Context: Pointer; Address: QWord): Boolean;

  { Where a copy is. The arena's large blocks are found by Large. }
  TModuleRanges = record
    BlockStart, BlockEnd: QWord;
    CodeStart, CodeEnd: QWord;
    ThunkStart, ThunkEnd: QWord;
    ArenaStart, ArenaEnd: QWord;
    { True if Address is a routine's start (nil: none known, every code
      address is ModuleReferenceCode). }
    RoutineStart: TModuleRoutineQuery;
    RoutineContext: Pointer;
    { Its large blocks' ranges (Count of them), each [First, Limit). }
    LargeFirst: PQWord;
    LargeLimit: PQWord;
    LargeCount: LongInt;
  end;

function ClassifyModuleReference(constref Ranges: TModuleRanges; Value: QWord): TModuleReferenceKind;
{ A value in static data or a heap block keeps the copy: a routine
  pointer, or a pointer into its data, thunks or arena. A return address
  outside a stack is a stale copy (a back trace kept for a report). }
function ValueKeepsModule(Kind: TModuleReferenceKind): Boolean;
{ A value on a thread's stack keeps it: anything inside it, return
  addresses most of all. }
function StackValueKeepsModule(Kind: TModuleReferenceKind): Boolean;
function ModuleReferenceKindName(Kind: TModuleReferenceKind): PChar;

type
  { The grace period's walk over the processors (Modules.GracePeriod):
    each must have run the waiting thread once, so that whatever ran at
    a raised level there when it began (an interrupt handler, a deferred
    call, a timer) has returned. As Linux's synchronize_rcu on a
    non-preemptible kernel, where a context switch is a quiescent state. }
  TGracePeriodWalk = record
    Seen: array[0..255] of Boolean;
    Wanted: array[0..255] of Boolean;
    Count: LongInt;
  end;

procedure BeginGracePeriodWalk(out Walk: TGracePeriodWalk; ProcessorCount: LongInt);
{ Processor Index may not run the waiting thread (offline): it counts as
  passed. }
procedure SkipGracePeriodProcessor(var Walk: TGracePeriodWalk; Index: LongInt);
procedure NoteGracePeriodProcessor(var Walk: TGracePeriodWalk; Index: LongInt);
{ The next processor still to visit, -1 when every one has passed. }
function NextGracePeriodProcessor(constref Walk: TGracePeriodWalk): LongInt;

implementation

procedure Append(Text: PChar; Capacity: PtrUInt; Addition: PChar);
var
  Length: PtrUInt;
begin
  if (Text = nil) or (Capacity = 0) then
    Exit;
  Length := 0;
  while (Length < Capacity - 1) and (Text[Length] <> #0) do
    Inc(Length);
  if Addition = nil then
    Exit;
  while (Length < Capacity - 1) and (Addition^ <> #0) do
  begin
    Text[Length] := Addition^;
    Inc(Length);
    Inc(Addition);
  end;
  Text[Length] := #0;
end;

procedure SetReason(Reason: PChar; Capacity: PtrUInt; Text: PChar);
begin
  if (Reason = nil) or (Capacity = 0) then
    Exit;
  Reason[0] := #0;
  Append(Reason, Capacity, Text);
end;

procedure AppendNumber(Text: PChar; Capacity: PtrUInt; Value: LongInt);
var
  Digits: array[0..15] of Char;
  Position: LongInt;
  Number: LongWord;
begin
  if Value < 0 then
  begin
    Append(Text, Capacity, '-');
    Number := LongWord(-Value);
  end
  else
    Number := LongWord(Value);
  Position := 15;
  Digits[Position] := #0;
  repeat
    Dec(Position);
    Digits[Position] := Char(Ord('0') + Number mod 10);
    Number := Number div 10;
  until Number = 0;
  Append(Text, Capacity, @Digits[Position]);
end;

function ModuleCopyStateName(State: TModuleCopyState): PChar;
begin
  case State of
    ModuleCopyFree: Result := 'free';
    ModuleCopyLive: Result := 'live';
    ModuleCopyReplacing: Result := 'replacing';
    ModuleCopyGoing: Result := 'going';
    ModuleCopyKept: Result := 'kept';
  else
    Result := 'hung';
  end;
end;

function ModuleChangeName(Change: TModuleChange): PChar;
begin
  case Change of
    ModuleChangeUnload: Result := 'unload';
    ModuleChangeReload: Result := 'reload';
  else
    Result := 'rollback';
  end;
end;

function ModuleCopyMayBecome(State, Next: TModuleCopyState): Boolean;
begin
  case State of
    { Loaded. }
    ModuleCopyFree: Result := Next = ModuleCopyLive;
    { A swap begins, an unload begins, or recovery leaves it behind. }
    ModuleCopyLive: Result := Next in [ModuleCopyReplacing, ModuleCopyGoing, ModuleCopyHung];
    { The swap rolled back, or it finished (the copy goes). }
    ModuleCopyReplacing: Result := Next in [ModuleCopyLive, ModuleCopyGoing, ModuleCopyHung];
    { Freed, or kept since something still points into it. }
    ModuleCopyGoing: Result := Next in [ModuleCopyFree, ModuleCopyKept];
    { A kept copy is looked at again: nothing points into it any more. }
    ModuleCopyKept: Result := Next = ModuleCopyFree;
  else
    { A hung copy whose call returned: unloaded as any other. }
    Result := Next in [ModuleCopyGoing, ModuleCopyKept];
  end;
end;

function ModuleCopyIsListedByName(State: TModuleCopyState): Boolean;
begin
  Result := State in [ModuleCopyLive, ModuleCopyReplacing];
end;

function ModuleCopyIsMapped(State: TModuleCopyState): Boolean;
begin
  Result := State <> ModuleCopyFree;
end;

function TryTakeModuleReference(var References: LongInt; State: TModuleCopyState): Boolean;
begin
  Result := State in [ModuleCopyLive, ModuleCopyReplacing];
  if Result then
    Inc(References);
end;

function GiveModuleReference(var References: LongInt): Boolean;
begin
  Result := References > 0;
  if Result then
    Dec(References);
end;

function DecideModuleChange(constref Facts: TModuleChangeFacts; Reason: PChar; Capacity: PtrUInt): TModuleChangeDecision;
begin
  SetReason(Reason, Capacity, '');
  if not Facts.Loaded then
  begin
    SetReason(Reason, Capacity, 'it is not loaded');
    Exit(ModuleChangeNotLoaded);
  end;
  Result := ModuleChangeRefused;
  { delete_module: other modules depend on it (EWOULDBLOCK). }
  if Facts.Users > 0 then
  begin
    SetReason(Reason, Capacity, 'a library module others link against (');
    Append(Reason, Capacity, Facts.FirstUser);
    if Facts.Users > 1 then
    begin
      Append(Reason, Capacity, ' and ');
      AppendNumber(Reason, Capacity, Facts.Users - 1);
      Append(Reason, Capacity, ' more');
    end;
    Append(Reason, Capacity, '): unload them first');
    Exit;
  end;
  { Doing init or already dying (EBUSY). }
  if Facts.SwapRunning or (Facts.State <> ModuleCopyLive) then
  begin
    SetReason(Reason, Capacity, 'it is ');
    if Facts.SwapRunning then
      Append(Reason, Capacity, 'being swapped already')
    else
      Append(Reason, Capacity, ModuleCopyStateName(Facts.State));
    Exit;
  end;
  if (Facts.Change = ModuleChangeRollback) and not Facts.HasPrevious then
  begin
    SetReason(Reason, Capacity, 'there is no previous copy to roll back to');
    Exit;
  end;
  { The design's list: the system volume's driver cannot go; it can be
    replaced, its requests held across the swap. }
  if (Facts.Change = ModuleChangeUnload) and Facts.SystemVolume then
  begin
    SetReason(Reason, Capacity, 'the system volume is on ');
    Append(Reason, Capacity, Facts.SystemVolumeDisk);
    Append(Reason, Capacity, ': reboot to replace this driver, or reload it (its requests are held)');
    Exit;
  end;
  if Facts.Unstoppable > 0 then
  begin
    SetReason(Reason, Capacity, Facts.FirstUnstoppable);
    Append(Reason, Capacity, ': ');
    Append(Reason, Capacity, Facts.UnstoppableReason);
    Exit;
  end;
  { try_stop_module: still in use (EWOULDBLOCK, without force). }
  if Facts.References > 0 then
  begin
    SetReason(Reason, Capacity, 'it is in use (');
    AppendNumber(Reason, Capacity, Facts.References);
    Append(Reason, Capacity, ' references held)');
    Exit;
  end;
  if Facts.Sleeping then
  begin
    SetReason(Reason, Capacity, 'the system is going to sleep: after the resume');
    Exit(ModuleChangeWaitsForResume);
  end;
  Result := ModuleChangeAllowed;
end;

function InRange(Value, First, Limit: QWord): Boolean;
begin
  Result := (First < Limit) and (Value >= First) and (Value < Limit);
end;

function ClassifyModuleReference(constref Ranges: TModuleRanges; Value: QWord): TModuleReferenceKind;
var
  Index: LongInt;
begin
  if InRange(Value, Ranges.CodeStart, Ranges.CodeEnd) then
  begin
    if Assigned(Ranges.RoutineStart) and Ranges.RoutineStart(Ranges.RoutineContext, Value) then
      Exit(ModuleReferenceRoutine);
    Exit(ModuleReferenceCode);
  end;
  if InRange(Value, Ranges.BlockStart, Ranges.BlockEnd) then
    Exit(ModuleReferenceData);
  if InRange(Value, Ranges.ThunkStart, Ranges.ThunkEnd) then
    Exit(ModuleReferenceThunk);
  if InRange(Value, Ranges.ArenaStart, Ranges.ArenaEnd) then
    Exit(ModuleReferenceArena);
  for Index := 0 to Ranges.LargeCount - 1 do
    if InRange(Value, Ranges.LargeFirst[Index], Ranges.LargeLimit[Index]) then
      Exit(ModuleReferenceArena);
  Result := ModuleReferenceNone;
end;

function ValueKeepsModule(Kind: TModuleReferenceKind): Boolean;
begin
  Result := Kind in [ModuleReferenceRoutine, ModuleReferenceData, ModuleReferenceThunk, ModuleReferenceArena];
end;

function StackValueKeepsModule(Kind: TModuleReferenceKind): Boolean;
begin
  Result := Kind <> ModuleReferenceNone;
end;

function ModuleReferenceKindName(Kind: TModuleReferenceKind): PChar;
begin
  case Kind of
    ModuleReferenceNone: Result := 'nothing';
    ModuleReferenceRoutine: Result := 'a routine';
    ModuleReferenceCode: Result := 'its code';
    ModuleReferenceData: Result := 'its data';
    ModuleReferenceThunk: Result := 'its thunks';
  else
    Result := 'its heap';
  end;
end;

procedure BeginGracePeriodWalk(out Walk: TGracePeriodWalk; ProcessorCount: LongInt);
var
  Index: LongInt;
begin
  if ProcessorCount > Length(Walk.Seen) then
    ProcessorCount := Length(Walk.Seen);
  if ProcessorCount < 0 then
    ProcessorCount := 0;
  Walk.Count := ProcessorCount;
  for Index := 0 to High(Walk.Seen) do
  begin
    Walk.Seen[Index] := False;
    Walk.Wanted[Index] := Index < ProcessorCount;
  end;
end;

procedure SkipGracePeriodProcessor(var Walk: TGracePeriodWalk; Index: LongInt);
begin
  if (Index >= 0) and (Index < Walk.Count) then
    Walk.Wanted[Index] := False;
end;

procedure NoteGracePeriodProcessor(var Walk: TGracePeriodWalk; Index: LongInt);
begin
  if (Index >= 0) and (Index < Walk.Count) then
    Walk.Seen[Index] := True;
end;

function NextGracePeriodProcessor(constref Walk: TGracePeriodWalk): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Walk.Count - 1 do
    if Walk.Wanted[Index] and not Walk.Seen[Index] then
      Exit(Index);
  Result := -1;
end;

end.
