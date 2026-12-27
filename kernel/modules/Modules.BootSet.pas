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
  The boot set (docs/architecture/boot-set.md): the modules the UEFI
  loader read from the ESP with the kernel (Loader.BootSet), linked
  before the buses make their nodes, so the drivers the system volume
  and the first input need (storage, USB, PS/2) are there before any
  disk is, as Linux's initramfs modules and NT's boot-start drivers.

  RecordBootSet (phase 0) keeps what the loader passed: the modules,
  in the boot-set file's order, each read or not, and the pages their
  files are in. LinkBootSet (InitializeBuses, before the input stage)
  links each with the module loader, which checks its signature as any
  module's; their entries wait for their start stages (Io.
  DriverStartup), so a boot module registers its drivers and starts
  where the built-in one did. Then the files' pages go back to the
  allocator.

  What does not link is said, with why: a boot-set file the loader did
  not find, a module missing from the boot volume, one that is no
  module, one the module loader refused (a bad signature, another
  kernel's interface), one built into this kernel (BUILTIN=), one
  driver.disable= names. The kernel also knows the boot set its build
  made (ExpectedBootSetText, written by scripts/build-modules.py), so a
  module the file does not name is said too. When no system volume
  comes, Processes.SystemVolumeWait writes these again with the
  storage it saw (WriteBootSetProblems), so the screen says which
  driver is missing rather than the boot hanging silently.

  A boot module that did not link is loaded from /lib/modules by the
  boot pass when one of its devices is there (Modules.Requests), as a
  module the initramfs lacks is loaded by udev once the root is
  mounted: a damaged copy on the ESP costs nothing when the system
  volume is reachable without it.

    driver.builtin-only   the boot set is not linked
    driver.disable=NAMES  nor the modules named
}
unit Modules.BootSet;

{$mode objfpc}
{$pointermath on}

interface

uses
  Boot.Information;

{ Phase 0: the boot set the loader passed, before the boot information
  is given back. }
procedure RecordBootSet(const BootInformation: TBootInformation);
{ Links the boot set (once the module loader is up, before the input
  stage), then frees the files' pages. }
procedure LinkBootSet;
{ What of the boot set did not link, if anything (no system volume
  came: Processes.SystemVolumeWait). }
procedure WriteBootSetProblems;
{ True if Name was linked from the boot set. }
function BootSetModuleLinked(Name: PChar): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Memory.Layout,
  Memory.PhysicalPages,
  Kernel.Options,
  Kernel.Clock,
  Modules.Loader,
  Debug.Output;

const
{$i boot-set-modules.inc}
  BuiltinOnlyOption = 'driver.builtin-only';
  DisableOption = 'driver.disable';
  DisableListLength = 256;
  { The loader's and the build's, at most. }
  MaximumEntries = MaximumBootModules * 2;
  MaximumModuleRanges = 64;

type
  TBootSetOutcome = (
    { Not decided yet. }
    OutcomePending,
    OutcomeLinked,
    { The loader did not read it (Loader.BootSet's state says why). }
    OutcomeNotRead,
    { The module loader refused it (LoadStatus). }
    OutcomeRefused,
    OutcomeBuiltIn,
    OutcomeDisabled,
    OutcomeBuiltinOnly,
    { The build's boot set has it, the boot-set file does not name it. }
    OutcomeNotInFile,
    { The loader said it read it, but not into boot module pages. }
    OutcomeOutsidePages,
    { A set written for this machine (BootSetKindMachine) leaves it
      out: not a problem; /lib/modules has it when a device wants it. }
    OutcomeLeftOut);

  TBootSetEntry = record
    Name: array[0..BootModuleNameLength - 1] of Char;
    LoaderState: LongWord;
    FirmwareStatus: LongWord;
    PhysicalBase: QWord;
    SizeInBytes: QWord;
    Outcome: TBootSetOutcome;
    LoadStatus: TModuleLoadStatus;
  end;

  TModuleRange = record
    PhysicalStart: QWord;
    PhysicalEnd: QWord;
  end;

var
  SetState: LongWord;
  SetKind: LongWord;
  SetFileName: array[0..BootSetFileNameLength - 1] of Char;
  Entries: array[0..MaximumEntries - 1] of TBootSetEntry;
  EntryCount: LongInt;
  { How many came from the loader's list (the rest: the build's). }
  LoaderEntryCount: LongInt;
  Ranges: array[0..MaximumModuleRanges - 1] of TModuleRange;
  RangeCount: LongInt;
  Recorded: Boolean;
  { LinkBootSet ran: the files' pages are given back, never read again. }
  SetLinked: Boolean;

procedure SayLine(Text: PChar; Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bootset');
  DebugWrite(Text);
  if Detail <> nil then
    DebugWrite(Detail);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ True if Name is one of the space separated words of List. }
function NameIsInList(List: PChar; Name: PChar; Separator: Char): Boolean;
var
  Position: PtrUInt;
  Length: PtrUInt;
  Matched: PtrUInt;
begin
  Length := TextLength(Name);
  Position := 0;
  while List[Position] <> #0 do
  begin
    while List[Position] = Separator do
      Inc(Position);
    if List[Position] = #0 then
      Break;
    Matched := 0;
    while (Matched < Length) and (List[Position + Matched] = Name[Matched]) do
      Inc(Matched);
    if (Matched = Length) and ((List[Position + Matched] = Separator) or (List[Position + Matched] = #0)) then
      Exit(True);
    while (List[Position] <> Separator) and (List[Position] <> #0) do
      Inc(Position);
  end;
  Result := False;
end;

function FindEntry(Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to EntryCount - 1 do
    if TextIsEqual(@Entries[Index].Name[0], Name) then
      Exit(Index);
  Result := -1;
end;

{ The build's boot set: each module of ExpectedBootSetText the file did
  not name, as an entry of its own. }
procedure AddExpectedModules;
var
  Position: PtrUInt;
  Length: PtrUInt;
  Name: array[0..BootModuleNameLength - 1] of Char;
begin
  Position := 0;
  while ExpectedBootSetText[Position] <> #0 do
  begin
    while ExpectedBootSetText[Position] = ' ' do
      Inc(Position);
    Length := 0;
    while (ExpectedBootSetText[Position + Length] <> ' ') and (ExpectedBootSetText[Position + Length] <> #0) do
      Inc(Length);
    if (Length > 0) and (Length < BootModuleNameLength) and (EntryCount < MaximumEntries) then
    begin
      CopyMemory(@Name[0], @ExpectedBootSetText[Position], Length);
      Name[Length] := #0;
      if FindEntry(@Name[0]) < 0 then
      begin
        ZeroMemory(@Entries[EntryCount], SizeOf(TBootSetEntry));
        CopyText(@Entries[EntryCount].Name[0], @Name[0], BootModuleNameLength);
        if SetKind = BootSetKindMachine then
          Entries[EntryCount].Outcome := OutcomeLeftOut
        else
          Entries[EntryCount].Outcome := OutcomeNotInFile;
        Inc(EntryCount);
      end;
    end;
    Inc(Position, Length);
  end;
end;

procedure RecordBootSet(const BootInformation: TBootInformation);
var
  Index: QWord;
  Module: PBootModule;
  Region: PMemoryRegion;
begin
  Recorded := True;
  SetState := BootInformation.BootSetState;
  SetKind := BootInformation.BootSetKind;
  CopyMemory(@SetFileName[0], @BootInformation.BootSetFileName[0], BootSetFileNameLength);
  SetFileName[BootSetFileNameLength - 1] := #0;
  if SetFileName[0] = #0 then
    CopyText(@SetFileName[0], 'boot-set', BootSetFileNameLength);
  EntryCount := 0;
  Index := 0;
  while (Index < BootInformation.BootModuleCount) and (Index < MaximumBootModules) do
  begin
    Module := @BootInformation.BootModules[Index];
    ZeroMemory(@Entries[EntryCount], SizeOf(TBootSetEntry));
    CopyMemory(@Entries[EntryCount].Name[0], @Module^.Name[0], BootModuleNameLength);
    Entries[EntryCount].Name[BootModuleNameLength - 1] := #0;
    Entries[EntryCount].LoaderState := Module^.State;
    Entries[EntryCount].FirmwareStatus := Module^.FirmwareStatus;
    Entries[EntryCount].PhysicalBase := Module^.PhysicalBase;
    Entries[EntryCount].SizeInBytes := Module^.SizeInBytes;
    Entries[EntryCount].Outcome := OutcomePending;
    Inc(EntryCount);
    Inc(Index);
  end;
  LoaderEntryCount := EntryCount;
  AddExpectedModules;
  { The files' pages, given back once they are linked. }
  RangeCount := 0;
  Index := 0;
  while Index < BootInformation.MemoryRegionCount do
  begin
    Region := @BootInformation.MemoryRegions[Index];
    if (Region^.Kind = MemoryRegionBootModules) and (RangeCount < MaximumModuleRanges) then
    begin
      Ranges[RangeCount].PhysicalStart := Region^.PhysicalStart;
      Ranges[RangeCount].PhysicalEnd := Region^.PhysicalStart + Region^.PageCount * PageSize;
      Inc(RangeCount);
    end;
    Inc(Index);
  end;
end;

{ True if the loader read the boot-set file (all of it, or the modules
  it takes of a longer one). }
function SetFileWasRead: Boolean;
begin
  Result := (SetState = BootSetRead) or (SetState = BootSetTooManyModules);
end;

{ True if Entry's file lies in the boot module pages of the memory
  map, which are the only memory LinkBootSet reads and gives back. }
function FileIsInModulePages(constref Entry: TBootSetEntry): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if (Entry.SizeInBytes = 0) or (Entry.PhysicalBase + Entry.SizeInBytes < Entry.PhysicalBase) then
    Exit;
  for Index := 0 to RangeCount - 1 do
    if (Entry.PhysicalBase >= Ranges[Index].PhysicalStart) and
       (Entry.PhysicalBase + Entry.SizeInBytes <= Ranges[Index].PhysicalEnd) then
      Exit(True);
end;

function LoaderStateText(State: LongWord): PChar;
begin
  case State of
    BootModuleMissing: Result := 'not on the boot volume';
    BootModuleUnreadable: Result := 'the loader could not read it';
    BootModuleNotModule: Result := 'its file is no module of this machine';
    BootModuleNoMemory: Result := 'the loader had no memory for it';
  else
    Result := 'the loader did not read it';
  end;
end;

{ Why Entry is not linked, into Text. }
procedure DescribeOutcome(constref Entry: TBootSetEntry; Text: PChar; Capacity: PtrUInt);
begin
  Text[0] := #0;
  case Entry.Outcome of
    OutcomeLinked: AppendText(Text, Capacity, 'linked');
    OutcomeNotRead:
      begin
        AppendText(Text, Capacity, LoaderStateText(Entry.LoaderState));
        if Entry.LoaderState = BootModuleMissing then
        begin
          AppendText(Text, Capacity, ' (\FreePascalOS\boot\');
          AppendText(Text, Capacity, @Entry.Name[0]);
          AppendText(Text, Capacity, '.fmod)');
        end;
      end;
    OutcomeRefused:
      begin
        AppendText(Text, Capacity, 'refused: ');
        AppendText(Text, Capacity, ModuleLoadStatusText(Entry.LoadStatus));
      end;
    OutcomeBuiltIn: AppendText(Text, Capacity, 'built into this kernel');
    OutcomeDisabled: AppendText(Text, Capacity, 'disabled by driver.disable=');
    OutcomeBuiltinOnly: AppendText(Text, Capacity, 'not linked: driver.builtin-only');
    OutcomeOutsidePages: AppendText(Text, Capacity, 'not linked: the loader did not put it in boot module memory');
    OutcomeLeftOut:
      AppendText(Text, Capacity, 'left out of this machine''s boot set (the boot menu''s generic boot set has it)');
    OutcomeNotInFile:
      if SetFileWasRead then
        AppendText(Text, Capacity, 'not in the boot set the loader read')
      else
        AppendText(Text, Capacity, 'missing: the loader read no boot set');
  else
    AppendText(Text, Capacity, 'not linked');
  end;
end;

function IsProblem(constref Entry: TBootSetEntry): Boolean;
begin
  Result := not (Entry.Outcome in [OutcomeLinked, OutcomeBuiltIn, OutcomeDisabled, OutcomeBuiltinOnly,
    OutcomeLeftOut]);
end;

procedure SayEntry(constref Entry: TBootSetEntry);
var
  Text: array[0..191] of Char;
begin
  DescribeOutcome(Entry, @Text[0], SizeOf(Text));
  DebugBeginMessage;
  DebugWriteTag('bootset');
  DebugWrite(@Entry.Name[0]);
  DebugWrite(': ');
  DebugWriteLine(@Text[0]);
  DebugEndMessage;
end;

procedure FreeModulePages;
var
  Index: LongInt;
  Page: QWord;
  Freed: QWord;
begin
  Freed := 0;
  for Index := 0 to RangeCount - 1 do
  begin
    Page := Ranges[Index].PhysicalStart;
    while Page < Ranges[Index].PhysicalEnd do
    begin
      if PageUsageOf(Page) = PageUsageGeneral then
      begin
        FreePhysicalPage(Page);
        Inc(Freed, PageSize);
      end;
      Inc(Page, PageSize);
    end;
  end;
  RangeCount := 0;
  if Freed > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('bootset');
    DebugWrite('the files'' ');
    DebugWriteDecimal(Freed div 1024);
    DebugWriteLine(' KiB given back');
    DebugEndMessage;
  end;
end;

procedure SayMissingSet(Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bootset');
  DebugWrite(Reason);
  DebugWrite(': this kernel''s boot set is missing (');
  DebugWrite(ExpectedBootSetText);
  DebugWriteLine('), the disks and USB devices its drivers drive have none');
  DebugEndMessage;
end;

procedure SaySetState;
begin
  case SetState of
    BootSetNotFound:
      if ExpectedBootSetText[0] <> #0 then
        SayMissingSet('the loader found no \FreePascalOS\boot\boot-set')
      else
        SayLine('no boot set: every boot module is built into this kernel', nil);
    BootSetUnreadable:
      if ExpectedBootSetText[0] <> #0 then
        SayMissingSet('the loader could not read \FreePascalOS\boot\boot-set')
      else
        SayLine('the loader could not read \FreePascalOS\boot\boot-set; every boot module is built into this ' +
          'kernel', nil);
    BootSetTooManyModules:
      SayLine('the boot set names more modules than the loader takes: the first ones were read', nil);
  end;
end;

procedure LinkBootSet;
var
  Index: LongInt;
  DisableList: array[0..DisableListLength - 1] of Char;
  BuiltinOnly: Boolean;
  Started: QWord;
  Linked: LongInt;
  Problems: LongInt;
  Entry: ^TBootSetEntry;
  Summary: array[0..255] of Char;
  LeftOut: LongInt;
begin
  if not Recorded or SetLinked then
    Exit;
  SetLinked := True;
  Started := UptimeMilliseconds;
  SaySetState;
  if not GetKernelOptionValue(DisableOption, @DisableList[0], SizeOf(DisableList)) then
    DisableList[0] := #0;
  BuiltinOnly := KernelOptionIsSet(BuiltinOnlyOption);
  Linked := 0;
  for Index := 0 to LoaderEntryCount - 1 do
  begin
    Entry := @Entries[Index];
    if NameIsInList(BuiltinModulesText, @Entry^.Name[0], ' ') then
      Entry^.Outcome := OutcomeBuiltIn
    else if Entry^.LoaderState <> BootModuleRead then
      Entry^.Outcome := OutcomeNotRead
    else if BuiltinOnly then
      Entry^.Outcome := OutcomeBuiltinOnly
    else if NameIsInList(@DisableList[0], @Entry^.Name[0], ',') then
      Entry^.Outcome := OutcomeDisabled
    else if not FileIsInModulePages(Entry^) then
      Entry^.Outcome := OutcomeOutsidePages
    else
    begin
      Entry^.LoadStatus := LoadBootSetModule(@Entry^.Name[0], PByte(PhysicalToVirtual(Entry^.PhysicalBase)),
        Entry^.SizeInBytes);
      if (Entry^.LoadStatus = ModuleLoaded) or (Entry^.LoadStatus = ModuleAlreadyLoaded) then
      begin
        Entry^.Outcome := OutcomeLinked;
        Inc(Linked);
      end
      else
        Entry^.Outcome := OutcomeRefused;
    end;
    if Entry^.Outcome <> OutcomeLinked then
      SayEntry(Entry^);
  end;
  Problems := 0;
  LeftOut := 0;
  for Index := 0 to EntryCount - 1 do
  begin
    if Entries[Index].Outcome = OutcomeLeftOut then
      Inc(LeftOut)
    else if (Index >= LoaderEntryCount) and SetFileWasRead then
      SayEntry(Entries[Index]);
    if IsProblem(Entries[Index]) then
      Inc(Problems);
  end;
  if LeftOut > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('bootset');
    DebugWrite('left out of this machine''s boot set:');
    for Index := 0 to EntryCount - 1 do
      if Entries[Index].Outcome = OutcomeLeftOut then
      begin
        DebugWrite(' ');
        DebugWrite(@Entries[Index].Name[0]);
      end;
    DebugWriteLine(' (/lib/modules has them; the boot menu''s generic boot set too)');
    DebugEndMessage;
  end;
  FreeModulePages;
  CopyText(@Summary[0], 'linked ', SizeOf(Summary));
  AppendDecimalText(@Summary[0], SizeOf(Summary), QWord(Linked));
  AppendText(@Summary[0], SizeOf(Summary), ' of the ');
  AppendDecimalText(@Summary[0], SizeOf(Summary), QWord(LoaderEntryCount));
  AppendText(@Summary[0], SizeOf(Summary), ' modules the loader passed in ');
  AppendDecimalText(@Summary[0], SizeOf(Summary), UptimeMilliseconds - Started);
  AppendText(@Summary[0], SizeOf(Summary), ' ms');
  if not TextIsEqual(@SetFileName[0], 'boot-set') then
  begin
    AppendText(@Summary[0], SizeOf(Summary), ' (');
    AppendText(@Summary[0], SizeOf(Summary), @SetFileName[0]);
    AppendText(@Summary[0], SizeOf(Summary), ')');
  end;
  if SetKind = BootSetKindMachine then
  begin
    AppendText(@Summary[0], SizeOf(Summary), '; this machine''s boot set, ');
    AppendDecimalText(@Summary[0], SizeOf(Summary), QWord(LeftOut));
    AppendText(@Summary[0], SizeOf(Summary), ' of the build''s left out');
  end;
  if Problems > 0 then
  begin
    AppendText(@Summary[0], SizeOf(Summary), '; ');
    AppendDecimalText(@Summary[0], SizeOf(Summary), QWord(Problems));
    AppendText(@Summary[0], SizeOf(Summary), ' missing or refused (their devices get no driver unless the ' +
      'system volume''s /lib/modules has them)');
  end;
  SayLine(@Summary[0], nil);
end;

{ True if Entry did not link, for whatever reason: with no system
  volume, a module the options kept out (driver.builtin-only,
  driver.disable=) explains it as well as a missing one. }
function IsNotLinked(constref Entry: TBootSetEntry): Boolean;
begin
  Result := IsProblem(Entry) or (Entry.Outcome in [OutcomeDisabled, OutcomeBuiltinOnly, OutcomeLeftOut]);
end;

procedure WriteBootSetProblems;
var
  Index: LongInt;
  NotLinked: LongInt;
begin
  NotLinked := 0;
  for Index := 0 to EntryCount - 1 do
    if IsNotLinked(Entries[Index]) then
      Inc(NotLinked);
  if (NotLinked = 0) and (SetState = BootSetRead) then
    Exit;
  if SetState <> BootSetRead then
    SaySetState;
  for Index := 0 to EntryCount - 1 do
    if IsNotLinked(Entries[Index]) then
      SayEntry(Entries[Index]);
end;

function BootSetModuleLinked(Name: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := FindEntry(Name);
  Result := (Index >= 0) and (Entries[Index].Outcome = OutcomeLinked);
end;

end.
