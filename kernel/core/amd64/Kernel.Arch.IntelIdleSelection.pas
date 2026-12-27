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
  From an Intel model's idle state table (Kernel.Arch.IntelIdleModels)
  and what the processor and firmware report, the idle states to use,
  as Linux's intel_idle chooses them. Pure: the CPUID values, MSR
  values and the firmware's _CST hints come in (TIntelIdleFacts, read
  by Kernel.Arch.IntelIdleHardware), the states go out; built by the
  host test too (tools/IntelIdleTest).

  First the model's update (TIntelIdleUpdate) changes a copy of its
  table. Then each entry is taken, in order, unless:
  - maxcstate=N is set and its C-state number (from its name: C7s is 7)
    is past N;
  - it is marked unusable;
  - its hint is C1's (00h): state 0, HLT, is C1 here;
  - CPUID leaf 5 lists no sub-states for its C-state
    (intel_idle_verify_cstate);
  - the model checks its table against the firmware's _CST, _CST lists
    states (every one of them entered through MWAIT, as
    intel_idle_cst_usable wants) and none with its hint, and it is not
    always enabled (intel_idle_off_by_default). Without such a _CST
    nothing is left out for this;
  - it is C3 or deeper by its hint (C-state field 2 or more), and the
    kernel's clock stops there (no invariant time stamp counter and no
    HPET clock). Linux marks the counter unstable there and moves to
    another clock; here the state is not used.
  A state deeper than C1 by its hint stops the local APIC timer where
  the processor has no ARAT (intel_idle_state_needs_timer_stop).
}
unit Kernel.Arch.IntelIdleSelection;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.IdleStateDefinitions,
  Kernel.Arch.IntelIdleDefinitions;

const
  MaximumFirmwareHints = 8;

type
  { What the processor reports, as far as the selection and the
    model's update need it. }
  TIntelIdleFacts = record
    { CPUID 5 EDX: four bits of sub-state count per MWAIT C-state. }
    SubStates: LongWord;
    { maxcstate=. }
    LimitSet: Boolean;
    Limit: QWord;
    ClockRunsInDeepIdle: Boolean;
    { CPUID 6 EAX bit 2 (ARAT). }
    TimerKeepsRunning: Boolean;
    { Packages online (Ivy Town). }
    PackageCount: LongWord;
    { MSR_PKG_CST_CONFIG_CONTROL (E2h), read for the models whose update
      looks at it. }
    PackageCStateControl: QWord;
    { CPUID 7 EBX bit 2 and MSR_IA32_FEAT_CTL (3Ah), Sky Lake S/H. }
    SgxPresent: Boolean;
    FeatureControl: QWord;
    { MSR_PKGC6_IRTL to MSR_PKGC10_IRTL, Goldmont. }
    ResponseLimits: array[0..4] of QWord;
  end;

  { The MWAIT hints of the firmware's _CST, where it may be checked
    against (Count 0: nothing to check against). }
  TIntelIdleFirmwareHints = record
    Count: Integer;
    Hints: array[0..MaximumFirmwareHints - 1] of LongWord;
  end;

{ An Interrupt Response Time Limit MSR's value in microseconds (0: not
  set): ten bits of count, three of unit (1 ns to 32 ms). }
function IrtlToMicroseconds(Value: QWord): QWord;

{ The C-state number in an entry's name ("C6SP" is 6, "C10" is 10). }
function IntelIdleStateNumber(Name: PChar): LongWord;

{ Whether CPUID leaf 5 (SubStates, its EDX) lists sub-states for the
  hint's C-state. }
function IntelIdleHintIsSupported(Hint, SubStates: LongWord): Boolean;

{ The model's table with its update applied, into Entries; returns
  the count (0: the model has no table). }
function PrepareIntelIdleEntries(constref Model: TIntelIdleModel; constref Facts: TIntelIdleFacts;
  var Entries: array of TIntelIdleEntry): Integer;

{ Whether the firmware's _CST states (the first Count of Listed) may be
  checked against: all of them, as far as maxcstate= reaches, entered
  through MWAIT. }
function FirmwareStatesAllMonitorWait(constref Listed: array of TFirmwareIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts): Boolean;

{ The firmware's hints, where FirmwareStatesAllMonitorWait; else none. }
procedure CollectFirmwareHints(constref Listed: array of TFirmwareIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts; out Hints: TIntelIdleFirmwareHints);

{ Whether Hint is among the firmware's (ignoring the sub-state for an
  entry with IntelIdlePartialHintMatch). }
function FirmwareListsHint(EntryFlags, Hint: LongWord; constref Hints: TIntelIdleFirmwareHints): Boolean;

{ The model's states to use, into States from index 0; returns how
  many (up to Length(States)). }
function SelectIntelIdleStates(constref Model: TIntelIdleModel; constref Facts: TIntelIdleFacts;
  constref Hints: TIntelIdleFirmwareHints; var States: array of TIdleState): Integer;

implementation

uses
  Runtime.Memory,
  Kernel.Arch.IntelIdleServerTables;

const
  NanosecondsPerMicrosecond = 1000;
  SubStateMask = $F;
  { Every bit of a hint but its sub-state. }
  AllButSubState = LongWord($FFFFFFF0);
  CStateMask = $F;
  { Sky Lake S/H: CPUID 5's sub-states of MWAIT C7 (C10) and the
    package limit that allows PC10. }
  C10SubStates = LongWord($F) shl 28;
  PackageLimitMask = $F;
  PackageLimitC10 = 8;
  SgxEnabledBit = QWord(1) shl 18;
  { Sky Lake Xeon and later: the package limit field's values below
    PC6 (0: none, 1: PC2). }
  ServerPackageLimitMask = $7;
  ServerPackageLimitC6 = 2;
  { States whose clock stops: C-state field of the hint 2 or more. }
  DeepestClockSafeCState = 1;
  { The deepest maxcstate= at which Sky Lake S/H's update is not made
    (C7: PC10 is not reachable). }
  SkylakeDesktopLimit = 7;

function IrtlToMicroseconds(Value: QWord): QWord;
const
  UnitNanoseconds: array[0..7] of QWord = (1, 32, 1024, 32768, 1048576, 33554432, 0, 0);
begin
  if Value = 0 then
    Exit(0);
  Result := (Value and $3FF) * UnitNanoseconds[(Value shr 10) and 7] div NanosecondsPerMicrosecond;
end;

function IntelIdleStateNumber(Name: PChar): LongWord;
begin
  Result := 0;
  if (Name = nil) or (Name^ <> 'C') then
    Exit;
  Inc(Name);
  while (Name^ >= '0') and (Name^ <= '9') do
  begin
    Result := Result * 10 + LongWord(Ord(Name^) - Ord('0'));
    Inc(Name);
  end;
end;

{ The hint's MWAIT C-state field (0 is C1). }
function HintCState(Hint: LongWord): LongWord;
begin
  Result := (Hint shr 4) and CStateMask;
end;

function IntelIdleHintIsSupported(Hint, SubStates: LongWord): Boolean;
var
  CState: LongWord;
begin
  CState := (HintCState(Hint) + 1) and CStateMask;
  Result := ((SubStates shr (CState * 4)) and SubStateMask) <> 0;
end;

{ Linux's skx_is_pc6_disabled: the package C-state limit stops short
  of PC6. }
function PackageC6IsOff(constref Facts: TIntelIdleFacts): Boolean;
begin
  Result := (Facts.PackageCStateControl and ServerPackageLimitMask) < ServerPackageLimitC6;
end;

procedure CopyTable(Source: PIntelIdleEntry; Count: LongWord; var Entries: array of TIntelIdleEntry;
  out Copied: Integer);
var
  Index: Integer;
begin
  Copied := 0;
  for Index := 0 to Integer(Count) - 1 do
  begin
    if Index > High(Entries) then
      Break;
    Entries[Index] := Source[Index];
    Inc(Copied);
  end;
end;

procedure SetFigures(var Entries: array of TIntelIdleEntry; Count, Index: Integer;
  ExitMicroseconds, ResidencyMicroseconds: QWord);
begin
  if Index >= Count then
    Exit;
  Entries[Index].ExitMicroseconds := LongWord(ExitMicroseconds);
  Entries[Index].ResidencyMicroseconds := LongWord(ResidencyMicroseconds);
end;

procedure MarkUnusable(var Entries: array of TIntelIdleEntry; Count, Index: Integer);
begin
  if Index < Count then
    Entries[Index].Flags := Entries[Index].Flags or IntelIdleUnusable;
end;

{ Goldmont: table entries 2 to 6 (C6, C7s, C8, C9, C10) take their
  package C-state's IRTL figure where it is set. }
procedure ApplyResponseLimits(var Entries: array of TIntelIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts);
const
  FirstEntry = 2;
var
  Index: Integer;
  Microseconds: QWord;
begin
  for Index := Low(Facts.ResponseLimits) to High(Facts.ResponseLimits) do
  begin
    Microseconds := IrtlToMicroseconds(Facts.ResponseLimits[Index]);
    if Microseconds <> 0 then
      SetFigures(Entries, Count, FirstEntry + Index, Microseconds, Microseconds);
  end;
end;

{ Sky Lake S/H: C8 and C9 (entries 5 and 6) are left out where PC10 is
  reachable (not cut off by maxcstate=, listed by CPUID 5, the package
  limit) and SGX is not enabled. }
procedure ApplySkylakeDesktop(var Entries: array of TIntelIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts);
begin
  if Facts.LimitSet and (Facts.Limit <= SkylakeDesktopLimit) then
    Exit;
  if (Facts.SubStates and C10SubStates) = 0 then
    Exit;
  if (Facts.PackageCStateControl and PackageLimitMask) <> PackageLimitC10 then
    Exit;
  if Facts.SgxPresent and ((Facts.FeatureControl and SgxEnabledBit) <> 0) then
    Exit;
  MarkUnusable(Entries, Count, 5);
  MarkUnusable(Entries, Count, 6);
end;

{ Where PC6 is off, the last state (there only to reach PC6, marked by
  its partial hint match) is the same as the one before it. }
procedure DropPackageC6Redundant(var Entries: array of TIntelIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts);
begin
  if not PackageC6IsOff(Facts) or (Count < 2) then
    Exit;
  if (Entries[Count - 1].Flags and IntelIdlePartialHintMatch) = 0 then
    Exit;
  MarkUnusable(Entries, Count, Count - 1);
end;

function PrepareIntelIdleEntries(constref Model: TIntelIdleModel; constref Facts: TIntelIdleFacts;
  var Entries: array of TIntelIdleEntry): Integer;
var
  Source: PIntelIdleEntry;
  SourceCount: LongWord;
begin
  Result := 0;
  if (Model.Processor = nil) or (Model.Processor^.Entries = nil) then
    Exit;
  Source := Model.Processor^.Entries;
  SourceCount := Model.Processor^.Count;
  if Model.Update = IntelIdleIvyTownPackages then
    if Facts.PackageCount > 4 then
    begin
      Source := @IvyTownEightPackageStates[0];
      SourceCount := Length(IvyTownEightPackageStates);
    end
    else if Facts.PackageCount > 2 then
    begin
      Source := @IvyTownFourPackageStates[0];
      SourceCount := Length(IvyTownFourPackageStates);
    end;
  CopyTable(Source, SourceCount, Entries, Result);
  case Model.Update of
    IntelIdleBroxtonResponseLimits:
      ApplyResponseLimits(Entries, Result, Facts);
    IntelIdleSkylakeDesktop:
      ApplySkylakeDesktop(Entries, Result, Facts);
    IntelIdleSkylakeServer:
      if PackageC6IsOff(Facts) then
        SetFigures(Entries, Result, 2, 92, 276);
    IntelIdleSapphireRapids:
      if PackageC6IsOff(Facts) then
        SetFigures(Entries, Result, 2, 190, 600);
    IntelIdlePackageC6Redundant:
      DropPackageC6Redundant(Entries, Result, Facts);
  else
    ;
  end;
end;

function FirmwareStatesAllMonitorWait(constref Listed: array of TFirmwareIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts): Boolean;
var
  Index: Integer;
begin
  Result := Count > 0;
  for Index := 0 to Count - 1 do
  begin
    if Index > High(Listed) then
      Break;
    if Facts.LimitSet and (Listed[Index].CStateType > Facts.Limit) then
      Continue;
    if Listed[Index].Entry <> FirmwareIdleEntryMonitorWait then
      Exit(False);
  end;
end;

procedure CollectFirmwareHints(constref Listed: array of TFirmwareIdleEntry; Count: Integer;
  constref Facts: TIntelIdleFacts; out Hints: TIntelIdleFirmwareHints);
var
  Index: Integer;
begin
  ZeroMemory(@Hints, SizeOf(Hints));
  if not FirmwareStatesAllMonitorWait(Listed, Count, Facts) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if (Index > High(Listed)) or (Hints.Count >= MaximumFirmwareHints) then
      Break;
    if Listed[Index].Entry <> FirmwareIdleEntryMonitorWait then
      Continue;
    Hints.Hints[Hints.Count] := Listed[Index].Parameter;
    Inc(Hints.Count);
  end;
end;

function FirmwareListsHint(EntryFlags, Hint: LongWord; constref Hints: TIntelIdleFirmwareHints): Boolean;
var
  Index: Integer;
  Mask: LongWord;
begin
  Mask := High(LongWord);
  if (EntryFlags and IntelIdlePartialHintMatch) <> 0 then
    Mask := AllButSubState;
  for Index := 0 to Hints.Count - 1 do
    if (Hints.Hints[Index] and Mask) = (Hint and Mask) then
      Exit(True);
  Result := False;
end;

function EntryIsTaken(constref Entry: TIntelIdleEntry; constref Model: TIntelIdleModel;
  constref Facts: TIntelIdleFacts; constref Hints: TIntelIdleFirmwareHints): Boolean;
begin
  Result := False;
  if Facts.LimitSet and (IntelIdleStateNumber(Entry.Name) > Facts.Limit) then
    Exit;
  if (Entry.Flags and IntelIdleUnusable) <> 0 then
    Exit;
  if Entry.Hint = 0 then
    Exit;
  if not IntelIdleHintIsSupported(Entry.Hint, Facts.SubStates) then
    Exit;
  if ((Model.Processor^.Attributes and IntelIdleChecksFirmware) <> 0) and (Hints.Count > 0) and
     ((Entry.Flags and IntelIdleAlwaysEnabled) = 0) and not FirmwareListsHint(Entry.Flags, Entry.Hint, Hints) then
    Exit;
  if (HintCState(Entry.Hint) > DeepestClockSafeCState) and not Facts.ClockRunsInDeepIdle then
    Exit;
  Result := True;
end;

{ Appends Text to the name at Position, keeping its terminating zero. }
procedure AppendName(var State: TIdleState; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < IdleStateNameCapacity - 1) do
  begin
    State.Name[Position] := Text^;
    Inc(Text);
    Inc(Position);
  end;
end;

procedure DescribeState(constref Entry: TIntelIdleEntry; constref Facts: TIntelIdleFacts; out State: TIdleState);
var
  Position: Integer;
begin
  ZeroMemory(@State, SizeOf(State));
  Position := 0;
  AppendName(State, Position, Entry.Name);
  AppendName(State, Position, ' (MWAIT)');
  State.Method := IdleMethodMonitorWait;
  State.Parameter := Entry.Hint;
  if not Facts.TimerKeepsRunning and (HintCState(Entry.Hint) <> 0) then
    State.Flags := State.Flags or IdleStateStopsTimer;
  if (Entry.Flags and IntelIdleFlushesTlb) <> 0 then
    State.Flags := State.Flags or IdleStateFlushesTlb;
  State.ExitLatencyNanoseconds := QWord(Entry.ExitMicroseconds) * NanosecondsPerMicrosecond;
  State.TargetResidencyNanoseconds := QWord(Entry.ResidencyMicroseconds) * NanosecondsPerMicrosecond;
end;

function SelectIntelIdleStates(constref Model: TIntelIdleModel; constref Facts: TIntelIdleFacts;
  constref Hints: TIntelIdleFirmwareHints; var States: array of TIdleState): Integer;
var
  Entries: array[0..MaximumIntelIdleEntries - 1] of TIntelIdleEntry;
  Count: Integer;
  Index: Integer;
begin
  Result := 0;
  Count := PrepareIntelIdleEntries(Model, Facts, Entries);
  for Index := 0 to Count - 1 do
  begin
    if Result > High(States) then
      Break;
    if not EntryIsTaken(Entries[Index], Model, Facts, Hints) then
      Continue;
    DescribeState(Entries[Index], Facts, States[Result]);
    Inc(Result);
  end;
end;

end.
