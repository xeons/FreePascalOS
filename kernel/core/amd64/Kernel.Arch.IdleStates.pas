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
  The idle states of an x86-64 processor.

  State 0 is HLT. Deeper ones are entered with MONITOR/MWAIT and a
  C-state hint (C-state in bits 4-7, 0 being C1; sub-state in 0-3), or
  by reading an I/O port. Where they come from, as Linux has it:
  - Intel models with a table of their own (Kernel.Arch.IntelIdleModels,
    Linux's intel_idle values) use it from the start; for the models
    that check it against the firmware (servers, mostly) a state whose
    hint ACPI's _CST does not list is left out once _CST is read
    (Io.AcpiProcessorIdle; unless the state is always enabled). Other
    models' tables ignore _CST. Kernel.Arch.IntelIdleSelection decides.
  - Every other processor (an Intel model without a table, AMD, ...)
    has HLT only until _CST is read, and then the firmware's MWAIT and
    port states (Linux's intel_idle on _CST, or acpi_idle). No states
    are made up from CPUID leaf 5: its sub-state counts tell which
    hints exist, not what their exits cost.

  ACPI's _CST may also list states entered by reading an I/O port (the
  chipset's P_LVLx registers, older machines): read with interrupts
  disabled, the chipset ends the state at the next interrupt, which is
  taken once they are enabled again.

  Deeper states are only used where it is safe:
  - not under a hypervisor (it decides itself what a halt is; QEMU's
    emulation reports MONITOR but its MWAIT does not sleep with several
    processors, and a port read there only exits to it), unless
    idle=mwait (or idle=port for port states) asks for them;
  - C3 and deeper only where the kernel's clock keeps counting in them
    (HalClockRunsInDeepIdle: an invariant time stamp counter, or the
    HPET where the clock was moved to it; a counter that is not
    invariant stops there - Linux's "TSC halts in idle"); C1E and C2
    (hints below 20h) of a model's table are used either way;
  - CPUID 5 states its monitor line size and that interrupts end MWAIT;
    a table's hint is used only where CPUID 5 lists sub-states for its
    C-state (intel_idle_verify_cstate).
  Where the local APIC timer does not keep running in deep states (no
  ARAT, CPUID 6 EAX bit 2) every state deeper than C1 is marked as
  stopping it (IdleStateStopsTimer): the boot processor's clock then
  wakes the processors in them (Kernel.BroadcastTimer).
  idle=halt keeps to HLT; maxcstate=N stops at C(N).

  The model's start-up settings (auto-demotion and C1E promotion off,
  Kernel.Arch.IntelIdleHardware) are made by every processor as it
  starts or wakes (ArchPrepareIdleOnThisProcessor).
}
unit Kernel.Arch.IdleStates;

{$mode objfpc}
{$asmmode intel}

interface

uses
  Kernel.IdleStateDefinitions;

{ Fills States (from index 0) with this processor's idle states;
  returns how many. }
function ArchDiscoverIdleStates(var States: array of TIdleState): Integer;
{ Waits in State until an interrupt, on the processor numbered
  ProcessorIndex. Called with interrupts disabled; they are enabled by
  the wait itself, so one that came since the caller disabled them
  ends it at once (and is taken on return). }
procedure ArchEnterIdleState(constref State: TIdleState; ProcessorIndex: LongWord);
{ The states to use once the firmware listed Listed (its first
  ListedCount; ACPI _CST), into States from index 0 (they follow state
  0): True with their Count to replace states 1 and up, False to keep
  the states there are. PrepareProcessorsAgain: every processor should
  call ArchPrepareIdleOnThisProcessor again (the firmware's states
  brought settings with them). }
function ArchIdleStatesFromFirmware(constref Listed: array of TFirmwareIdleEntry; ListedCount: Integer;
  var States: array of TIdleState; out Count: Integer; out PrepareProcessorsAgain: Boolean): Boolean;
{ The executing processor's own idle settings (MSRs), as it starts or
  wakes, with interrupts disabled. }
procedure ArchPrepareIdleOnThisProcessor;
{ The capabilities to tell the firmware in _PDC/_OSC (Intel's processor
  driver capability bits). }
function ArchProcessorCapabilities: LongWord;

implementation

uses
  Runtime.Text,
  Kernel.ProcessorSets,
  Runtime.Memory,
  Kernel.Arch.Cpu,
  Kernel.Arch.IntelIdleDefinitions,
  Kernel.Arch.IntelIdleSelection,
  Kernel.Arch.IntelIdleHardware,
  Kernel.Options,
  Hal.PortIo,
  Hal.Platform;

const
  CpuidFeatures = 1;
  CpuidMonitorWait = 5;
  CpuidThermalPower = 6;
  FeatureMonitorBit = LongWord(1) shl 3;
  FeatureHypervisorBit = LongWord(1) shl 31;
  MonitorWaitExtensionsBit = 1;
  MonitorWaitInterruptBreakBit = 2;
  AlwaysRunningApicTimerBit = 4;
  { The firmware's MWAIT C-states C2 to C7 (C-state field 1 to 6 of the
    hint: CPUID 5 counts sub-states up to MWAIT C7). }
  DeepestMonitorWaitState = 7;
  NanosecondsPerMicrosecond = 1000;
  { Staying less than this many times the exit latency is not worth the
    trip (the firmware's C2 and deeper, as intel_idle takes _CST). }
  ResidencyFactor = 3;

type
  { One cache line per processor to monitor: nothing writes it, the
    interrupts that end the idle wait (IPIs among them) wake it. }
  TMonitorLine = record
    Words: array[0..7] of QWord;
  end;

var
  MonitorLines: array[0..ProcessorSetWords * 64 - 1] of TMonitorLine;
  MonitorWaitUsable: Boolean = False;
  DeepestAllowed: LongWord = 7;
  TimerKeepsRunning: Boolean = False;
  PortStatesUsable: Boolean = False;
  { The Intel model's entry where its MWAIT states may be used (Linux's
    intel_idle would load), else nil. }
  IntelModel: PIntelIdleModel = nil;
  IntelFacts: TIntelIdleFacts;
  { The model's per-processor settings are made (from the start for a
    model with a table; once _CST gave the states for one without). }
  ProcessorSettingsActive: Boolean = False;

{ Called with interrupts disabled: STI takes effect only after the next
  instruction, so MWAIT starts before any interrupt can be taken, and a
  pending one ends it. }
procedure EnableInterruptsMonitorAndWait(Address: Pointer; Hint: LongWord); assembler; nostackframe;
asm
  mov rax, rdi
  xor ecx, ecx
  xor edx, edx
  { monitor rax, ecx, edx }
  db $0F, $01, $C8
  mov eax, esi
  xor ecx, ecx
  sti
  { mwait eax, ecx }
  db $0F, $01, $C9
end;

function OptionIs(Name, Value: PChar): Boolean;
var
  Text: array[0..15] of Char;
begin
  Result := GetKernelOptionValue(Name, @Text[0], SizeOf(Text)) and TextIsEqual(@Text[0], Value);
end;

{ "Cn (ACPI)" or "Cn (port)": n the C-state number of a firmware state. }
procedure NameFirmwareState(var State: TIdleState; Number: LongWord; Kind: PChar);
var
  Position: Integer;
begin
  ZeroMemory(@State.Name[0], IdleStateNameCapacity);
  State.Name[0] := 'C';
  State.Name[1] := Char(Ord('0') + Number);
  State.Name[2] := ' ';
  State.Name[3] := '(';
  Position := 4;
  while (Kind^ <> #0) and (Position < IdleStateNameCapacity - 2) do
  begin
    State.Name[Position] := Kind^;
    Inc(Kind);
    Inc(Position);
  end;
  State.Name[Position] := ')';
end;

{ MONITOR/MWAIT may be used at all: told, with interrupts as break
  events, and not under a hypervisor (unless idle=mwait). Which states
  the clock allows is decided per state. }
function DecideMonitorWait: Boolean;
var
  Registers: TCpuidResult;
  Hypervisor: Boolean;
begin
  Result := False;
  if OptionIs('idle', 'halt') then
    Exit;
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax < CpuidThermalPower then
    Exit;
  ExecuteCpuid(CpuidFeatures, 0, Registers);
  if (Registers.Ecx and FeatureMonitorBit) = 0 then
    Exit;
  Hypervisor := (Registers.Ecx and FeatureHypervisorBit) <> 0;
  if Hypervisor and not OptionIs('idle', 'mwait') then
    Exit;
  ExecuteCpuid(CpuidMonitorWait, 0, Registers);
  if (Registers.Eax and $FFFF) = 0 then
    Exit;
  if (Registers.Ecx and (MonitorWaitExtensionsBit or MonitorWaitInterruptBreakBit)) <>
     (MonitorWaitExtensionsBit or MonitorWaitInterruptBreakBit) then
    Exit;
  Result := True;
end;

{ Things the deeper states need to know, whichever way they come. }
procedure ExamineProcessor;
var
  Registers: TCpuidResult;
  Hypervisor: Boolean;
begin
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax >= CpuidThermalPower then
  begin
    ExecuteCpuid(CpuidThermalPower, 0, Registers);
    TimerKeepsRunning := (Registers.Eax and AlwaysRunningApicTimerBit) <> 0;
  end;
  ExecuteCpuid(CpuidFeatures, 0, Registers);
  Hypervisor := (Registers.Ecx and FeatureHypervisorBit) <> 0;
  PortStatesUsable := not OptionIs('idle', 'halt') and HalClockRunsInDeepIdle and
    (not Hypervisor or OptionIs('idle', 'port'));
end;

function TimerFlags: LongWord;
begin
  if TimerKeepsRunning then
    Result := 0
  else
    Result := IdleStateStopsTimer;
end;

function ArchProcessorCapabilities: LongWord;
const
  CapabilityPerformanceFixedHardware = $0001;
  CapabilityHaltC1 = $0002;
  CapabilityMultiprocessorC1 = $0008;
  CapabilityMultiprocessorC2C3 = $0010;
  CapabilitySoftwareCoordinatedP = $0020;
  CapabilitySoftwareCoordinatedC = $0040;
  CapabilityC1FixedHardware = $0100;
  CapabilityC2C3FixedHardware = $0200;
begin
  Result := CapabilityPerformanceFixedHardware or CapabilityHaltC1 or CapabilityMultiprocessorC1 or
    CapabilityMultiprocessorC2C3 or CapabilitySoftwareCoordinatedP or CapabilitySoftwareCoordinatedC;
  if MonitorWaitUsable then
    Result := Result or CapabilityC1FixedHardware or CapabilityC2C3FixedHardware;
end;

{ What the selection needs to know of this processor, besides the
  model's MSRs. }
procedure GatherFacts(SubStates: LongWord);
begin
  ZeroMemory(@IntelFacts, SizeOf(IntelFacts));
  IntelFacts.SubStates := SubStates;
  IntelFacts.LimitSet := GetKernelOptionNumber('maxcstate', IntelFacts.Limit);
  IntelFacts.ClockRunsInDeepIdle := HalClockRunsInDeepIdle;
  IntelFacts.TimerKeepsRunning := TimerKeepsRunning;
  IntelFacts.PackageCount := 1;
  ReadIntelIdleModelFacts(IntelModel^, IntelFacts);
end;

function ModelHasTable: Boolean;
begin
  Result := (IntelModel <> nil) and (IntelModel^.Processor^.Entries <> nil);
end;

procedure ArchPrepareIdleOnThisProcessor;
begin
  if ProcessorSettingsActive then
    ApplyIntelIdleProcessorSettings(IntelModel^.Processor^);
end;

function ArchDiscoverIdleStates(var States: array of TIdleState): Integer;
var
  Registers: TCpuidResult;
  Limit: QWord;
  NoHints: TIntelIdleFirmwareHints;
begin
  ZeroMemory(@States[0], SizeOf(TIdleState));
  CopyText(@States[0].Name[0], 'C1 (HLT)', IdleStateNameCapacity);
  States[0].Method := IdleMethodHalt;
  States[0].ExitLatencyNanoseconds := NanosecondsPerMicrosecond;
  Result := 1;

  ExamineProcessor;
  DeepestAllowed := DeepestMonitorWaitState;
  if GetKernelOptionNumber('maxcstate', Limit) and (Limit < DeepestAllowed) then
    DeepestAllowed := LongWord(Limit);
  MonitorWaitUsable := DecideMonitorWait;
  if not MonitorWaitUsable then
    Exit;

  IntelModel := FindThisIntelIdleModel;
  if IntelModel = nil then
    { HLT until the firmware's _CST, if any. }
    Exit;
  ExecuteCpuid(CpuidMonitorWait, 0, Registers);
  GatherFacts(Registers.Edx);
  ApplyIntelIdleStartSettings(IntelModel^);
  if not ModelHasTable then
    Exit;
  { Until _CST is read (and for good where the model does not check
    against it, or the firmware has none): the whole table, as
    intel_idle without ACPI C-state information. }
  ZeroMemory(@NoHints, SizeOf(NoHints));
  Result := Result + SelectIntelIdleStates(IntelModel^, IntelFacts, NoHints, States[1..High(States)]);
  ProcessorSettingsActive := True;
  ArchPrepareIdleOnThisProcessor;
end;

procedure ArchEnterIdleState(constref State: TIdleState; ProcessorIndex: LongWord);
begin
  case State.Method of
    IdleMethodMonitorWait:
      EnableInterruptsMonitorAndWait(@MonitorLines[ProcessorIndex and High(MonitorLines)], State.Parameter);
    IdleMethodPortRead:
      begin
        { The read enters the state; an interrupt (still pending, as
          they are disabled) ends it. }
        ReadPortByte(Word(State.Parameter));
        EnableInterrupts;
      end;
  else
    EnableInterruptsAndHalt;
  end;
end;

function PortStateFromFirmware(CStateType, Port, LatencyMicroseconds: LongWord; out State: TIdleState): Boolean;
begin
  Result := PortStatesUsable and (CStateType >= 2) and (CStateType <= DeepestAllowed) and (Port <= $FFFF);
  if not Result then
    Exit;
  NameFirmwareState(State, CStateType, 'port');
  State.Method := IdleMethodPortRead;
  State.Parameter := Port;
  State.Flags := TimerFlags;
  State.ExitLatencyNanoseconds := QWord(LatencyMicroseconds) * NanosecondsPerMicrosecond;
  State.TargetResidencyNanoseconds := State.ExitLatencyNanoseconds * ResidencyFactor;
end;

{ One firmware state as one of ours (C2 and deeper: C1 is HLT); False
  if it may not be used. A state of C-state type 2 or deeper stops a
  counter that is not invariant (Linux marks it unstable), so they need
  the clock to keep running. }
function StateFromFirmware(constref Listed: TFirmwareIdleEntry; out State: TIdleState): Boolean;
const
  TlbFlushingType = 3;
var
  Number: LongWord;
begin
  ZeroMemory(@State, SizeOf(State));
  if Listed.Entry = FirmwareIdleEntryPortRead then
    Exit(PortStateFromFirmware(Listed.CStateType, Listed.Parameter, Listed.LatencyMicroseconds, State));
  Number := ((Listed.Parameter shr 4) and $F) + 1;
  Result := MonitorWaitUsable and HalClockRunsInDeepIdle and (Listed.CStateType >= 2) and (Number >= 2) and
    (Number <= DeepestAllowed);
  if not Result then
    Exit;
  NameFirmwareState(State, Number, 'ACPI');
  State.Method := IdleMethodMonitorWait;
  State.Parameter := Listed.Parameter;
  State.Flags := TimerFlags;
  if Listed.CStateType >= TlbFlushingType then
    State.Flags := State.Flags or IdleStateFlushesTlb;
  State.ExitLatencyNanoseconds := QWord(Listed.LatencyMicroseconds) * NanosecondsPerMicrosecond;
  State.TargetResidencyNanoseconds := State.ExitLatencyNanoseconds * ResidencyFactor;
end;

function ArchIdleStatesFromFirmware(constref Listed: array of TFirmwareIdleEntry; ListedCount: Integer;
  var States: array of TIdleState; out Count: Integer; out PrepareProcessorsAgain: Boolean): Boolean;
var
  Hints: TIntelIdleFirmwareHints;
  Index: Integer;
begin
  Count := 0;
  PrepareProcessorsAgain := False;
  if ModelHasTable then
  begin
    { The table stays; _CST only leaves states out, for the models that
      check against it. }
    if (IntelModel^.Processor^.Attributes and IntelIdleChecksFirmware) = 0 then
      Exit(False);
    { Ivy Town's table follows the packages, all known by now. }
    ReadIntelIdleModelFacts(IntelModel^, IntelFacts);
    CollectFirmwareHints(Listed, ListedCount, IntelFacts, Hints);
    Count := SelectIntelIdleStates(IntelModel^, IntelFacts, Hints, States);
    Exit(True);
  end;
  { A listed model without a table (Tremont): intel_idle takes _CST
    where every state in it is entered with MWAIT, and makes the
    model's settings then. }
  if (IntelModel <> nil) and not ProcessorSettingsActive and
     FirmwareStatesAllMonitorWait(Listed, ListedCount, IntelFacts) then
  begin
    ProcessorSettingsActive := True;
    PrepareProcessorsAgain := True;
  end;
  for Index := 0 to ListedCount - 1 do
  begin
    if (Index > High(Listed)) or (Count > High(States)) then
      Break;
    if StateFromFirmware(Listed[Index], States[Count]) then
      Inc(Count);
  end;
  Result := Count > 0;
end;

end.
