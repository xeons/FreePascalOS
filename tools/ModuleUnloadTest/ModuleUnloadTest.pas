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
  A module copy's lifetime (kernel/modules/Modules.Lifetime.pas,
  migration phase 7): its states' moves, references as Linux's
  try_module_get and module_put, the decision of an unload, reload or
  rollback in delete_module's order with the design's refusals, and what
  a value found by the reference scan points at.
}
program ModuleUnloadTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Modules.Lifetime;

var
  Failures: Integer;
  Passed: Integer;

procedure Check(Condition: Boolean; const What: string);
begin
  if Condition then
    Inc(Passed)
  else
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What);
  end;
end;

procedure TestStates;
begin
  Check(ModuleCopyMayBecome(ModuleCopyFree, ModuleCopyLive), 'a free slot takes a loaded copy');
  Check(not ModuleCopyMayBecome(ModuleCopyFree, ModuleCopyGoing), 'a free slot does not go');
  Check(ModuleCopyMayBecome(ModuleCopyLive, ModuleCopyGoing), 'live goes (unload)');
  Check(ModuleCopyMayBecome(ModuleCopyLive, ModuleCopyReplacing), 'live is replaced (reload)');
  Check(ModuleCopyMayBecome(ModuleCopyReplacing, ModuleCopyLive), 'a rolled back swap is live again');
  Check(ModuleCopyMayBecome(ModuleCopyReplacing, ModuleCopyHung), 'a copy left by recovery is hung');
  Check(not ModuleCopyMayBecome(ModuleCopyGoing, ModuleCopyLive), 'a going copy never comes back');
  Check(ModuleCopyMayBecome(ModuleCopyGoing, ModuleCopyKept), 'going may be kept');
  Check(ModuleCopyMayBecome(ModuleCopyGoing, ModuleCopyFree), 'going is freed');
  Check(ModuleCopyMayBecome(ModuleCopyKept, ModuleCopyGoing), 'a kept copy is looked at again');
  Check(not ModuleCopyMayBecome(ModuleCopyKept, ModuleCopyLive), 'a kept copy is never used again');
  Check(ModuleCopyMayBecome(ModuleCopyHung, ModuleCopyGoing), 'a hung copy goes once its call returned');
  Check(not ModuleCopyMayBecome(ModuleCopyHung, ModuleCopyLive), 'a hung copy is never live again');
  Check(ModuleCopyIsListedByName(ModuleCopyLive) and ModuleCopyIsListedByName(ModuleCopyReplacing) and
    not ModuleCopyIsListedByName(ModuleCopyKept) and not ModuleCopyIsListedByName(ModuleCopyHung) and
    not ModuleCopyIsListedByName(ModuleCopyGoing), 'only live and replacing copies answer to their name');
  Check(ModuleCopyIsMapped(ModuleCopyKept) and ModuleCopyIsMapped(ModuleCopyHung) and
    not ModuleCopyIsMapped(ModuleCopyFree), 'kept and hung copies stay mapped');
end;

procedure TestReferences;
var
  References: LongInt;
begin
  References := 0;
  Check(TryTakeModuleReference(References, ModuleCopyLive) and (References = 1), 'try_module_get on a live copy');
  Check(TryTakeModuleReference(References, ModuleCopyReplacing) and (References = 2),
    'and on one being replaced (its devices still call it)');
  Check(not TryTakeModuleReference(References, ModuleCopyGoing) and (References = 2),
    'try_module_get fails once it is going (module_is_live)');
  Check(not TryTakeModuleReference(References, ModuleCopyHung), 'and on a hung copy');
  Check(GiveModuleReference(References) and GiveModuleReference(References) and (References = 0), 'module_put');
  Check(not GiveModuleReference(References) and (References = 0),
    'a put without a get never goes below zero (atomic_dec_if_positive)');
end;

function Facts(Change: TModuleChange): TModuleChangeFacts;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Change := Change;
  Result.Loaded := True;
  Result.State := ModuleCopyLive;
  Result.Name := 'virtio-net';
  Result.FirstUser := '';
  Result.SystemVolumeDisk := 'disk0';
  Result.FirstUnstoppable := '';
  Result.UnstoppableReason := '';
end;

procedure TestDecisions;
var
  F: TModuleChangeFacts;
  Reason: array[0..255] of Char;
begin
  F := Facts(ModuleChangeUnload);
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeAllowed, 'an idle module unloads');

  F.Loaded := False;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeNotLoaded, 'not loaded: ENOENT');

  F := Facts(ModuleChangeUnload);
  F.Users := 2;
  F.FirstUser := 'usb-hid';
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('usb-hid and 1 more', StrPas(@Reason[0])) > 0), 'a library in use is refused, its users named');
  F.Change := ModuleChangeReload;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused,
    'and is not swapped either (its users link against its addresses)');

  F := Facts(ModuleChangeUnload);
  F.State := ModuleCopyGoing;
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('going', StrPas(@Reason[0])) > 0), 'already going: EBUSY');
  F := Facts(ModuleChangeReload);
  F.SwapRunning := True;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused, 'one swap at a time');

  F := Facts(ModuleChangeUnload);
  F.NoExit := True;
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('no undo', StrPas(@Reason[0])) > 0), 'entries without a driver: an init without an exit (EBUSY)');
  F.Change := ModuleChangeReload;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused, 'and no swap of it either');

  F := Facts(ModuleChangeUnload);
  F.SystemVolume := True;
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('disk0', StrPas(@Reason[0])) > 0) and (Pos('reload', StrPas(@Reason[0])) > 0),
    'the system volume''s driver is not unloaded, and the reason says to reload it');
  F.Change := ModuleChangeReload;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeAllowed,
    'it is reloaded (its requests are held)');

  F := Facts(ModuleChangeReload);
  F.Unstoppable := 1;
  F.FirstUnstoppable := '0000:00:03.0';
  F.UnstoppableReason := 'its driver cannot stop yet';
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('0000:00:03.0', StrPas(@Reason[0])) > 0), 'a driver that cannot stop is refused, its device named');

  F := Facts(ModuleChangeUnload);
  F.References := 3;
  Check((DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused) and
    (Pos('3 references', StrPas(@Reason[0])) > 0), 'references held: try_stop_module refuses (EWOULDBLOCK)');

  F := Facts(ModuleChangeRollback);
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused,
    'no rollback without a previous copy');
  F.HasPrevious := True;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeAllowed, 'a rollback with one');

  F := Facts(ModuleChangeReload);
  F.Sleeping := True;
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeWaitsForResume,
    'during system sleep a change waits for the resume');
  F.Users := 1;
  F.FirstUser := 'x';
  Check(DecideModuleChange(F, @Reason[0], SizeOf(Reason)) = ModuleChangeRefused,
    'a refusal is said at once, sleeping or not');
end;

function RoutineAt(Context: Pointer; Address: QWord): Boolean;
begin
  Result := (Address = $1000) or (Address = $1400);
end;

procedure TestClassify;
var
  Ranges: TModuleRanges;
  First: array[0..1] of QWord;
  Limit: array[0..1] of QWord;
begin
  FillChar(Ranges, SizeOf(Ranges), 0);
  Ranges.BlockStart := $1000;
  Ranges.BlockEnd := $9000;
  Ranges.CodeStart := $1000;
  Ranges.CodeEnd := $5000;
  Ranges.ThunkStart := $A000;
  Ranges.ThunkEnd := $B000;
  Ranges.ArenaStart := $100000;
  Ranges.ArenaEnd := $200000;
  Ranges.RoutineStart := @RoutineAt;
  First[0] := $300000;
  Limit[0] := $302000;
  Ranges.LargeFirst := @First[0];
  Ranges.LargeLimit := @Limit[0];
  Ranges.LargeCount := 1;
  Check(ClassifyModuleReference(Ranges, $1400) = ModuleReferenceRoutine, 'a routine''s start');
  Check(ClassifyModuleReference(Ranges, $1404) = ModuleReferenceCode, 'inside a routine: a return address');
  Check(ClassifyModuleReference(Ranges, $6000) = ModuleReferenceData, 'its data');
  Check(ClassifyModuleReference(Ranges, $A010) = ModuleReferenceThunk, 'its thunks');
  Check(ClassifyModuleReference(Ranges, $180000) = ModuleReferenceArena, 'its heap arena');
  Check(ClassifyModuleReference(Ranges, $301000) = ModuleReferenceArena, 'one of its large blocks');
  Check(ClassifyModuleReference(Ranges, $9000) = ModuleReferenceNone, 'just past its block');
  Check(ClassifyModuleReference(Ranges, 0) = ModuleReferenceNone, 'nil');
  Check(ValueKeepsModule(ModuleReferenceRoutine) and ValueKeepsModule(ModuleReferenceData) and
    ValueKeepsModule(ModuleReferenceArena) and ValueKeepsModule(ModuleReferenceThunk) and
    not ValueKeepsModule(ModuleReferenceCode), 'in data and heaps: routine and data pointers keep it, '
    + 'a return address kept for a report does not');
  Check(StackValueKeepsModule(ModuleReferenceCode) and not StackValueKeepsModule(ModuleReferenceNone),
    'on a stack a return address keeps it');
  Ranges.RoutineStart := nil;
  Check(ClassifyModuleReference(Ranges, $1400) = ModuleReferenceCode,
    'without its symbols no address counts as a routine''s start');
end;

begin
  Failures := 0;
  Passed := 0;
  TestStates;
  TestReferences;
  TestDecisions;
  TestClassify;
  WriteLn(Format('module-unload-host-test: %d passed, %d failed', [Passed, Failures]));
  if Failures > 0 then
    Halt(1);
end.
