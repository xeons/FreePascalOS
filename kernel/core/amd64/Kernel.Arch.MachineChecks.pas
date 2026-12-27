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
  Machine checks on x86-64 (docs/architecture/hardware-errors.md): the
  banks set up on every processor (Kernel.Arch.MachineCheckBanks), the
  exception (Kernel.Arch.MachineCheckException), the corrected error
  interrupts, and the poll.

  - Interrupts: Intel's CMCI and AMD's threshold interrupt on
    MachineCheckThresholdVector, AMD's deferred error interrupt on
    MachineCheckDeferredVector. The handlers read the banks that have
    the interrupt and queue a deferred call that wakes the hardware
    errors thread.
  - The poll (Linux's mce_timer_fn): every bank without an interrupt,
    on every processor, every 5 minutes; half the time after a poll that
    found something (down to 10 ms), double after one that did not (up
    to 5 minutes); once a second while a bank is in a storm.
  - Records: the hardware errors thread decodes each queued bank
    (Kernel.Arch.MachineCheckDecode) and submits it; a memory error with
    a usable address of an uncorrected or deferred kind retires the page
    (Linux's memory_failure: the page is never handed out again).
}
unit Kernel.Arch.MachineChecks;

{$mode objfpc}

interface

{ The boot processor, after the heap and before interrupts are on. }
procedure InitializeMachineChecks;
{ Each secondary processor as it starts, interrupts off. }
procedure InitializeProcessorMachineChecks;
{ After the hardware errors records and thread exist: the decoder, the
  poller and the boot log's records. }
procedure StartMachineCheckService;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.Arch.Exceptions,
  Kernel.Arch.MachineCheckDecode,
  Kernel.Arch.MachineCheckBanks,
  Kernel.Options,
  Kernel.Arch.MachineCheckException,
  Kernel.Interrupts,
  Kernel.DeferredCalls,
  Hal.InterruptVectors,
  Memory.PhysicalPages,
  Power.EveryProcessor,
  Debug.Output,
  Io.HardwareErrorPending,
  Io.HardwareErrorRecords,
  Io.HardwareErrorService,
  Io.HardwareErrorText;

const
  NanosecondsPerMillisecond = QWord(1000000);
  { Linux's check_interval (5 minutes; mce.interval=SECONDS) and
    HZ/100. }
  DefaultLongestPollMilliseconds = 5 * 60 * 1000;
  ShortestPollMilliseconds = 10;
  StormPollMilliseconds = 1000;

var
  WakeCall: TDeferredCall;
  LongestPollMilliseconds: QWord = DefaultLongestPollMilliseconds;
  PollMilliseconds: QWord = DefaultLongestPollMilliseconds;
  { How many processors found errors in the poll. }
  PollFound: Int64;
  PollDue: QWord;

procedure WakeService(Context: Pointer);
begin
  WakeHardwareErrorService;
end;

procedure HandleThresholdInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  if ReadBanks(BankReadThresholdInterrupt) > 0 then
    QueueDeferredCall(WakeCall);
end;

procedure HandleDeferredInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  if ReadBanks(BankReadDeferredInterrupt) > 0 then
    QueueDeferredCall(WakeCall);
end;

{ The exception's entry (Kernel.Arch.Exceptions): True if the program
  must end. }
function MachineCheckFromException(Frame: PTrapFrame): Boolean;
begin
  Result := HandleMachineCheck(Frame) = MachineCheckEndProgram;
end;

procedure InitializeMachineChecks;
begin
  ReadMachineCheckConfiguration;
  if not MachineCheckConfiguration.Available then
    Exit;
  InitializeDeferredCall(WakeCall, @WakeService, nil);
  SetMachineCheckHandler(@MachineCheckFromException);
  RegisterInterruptHandler(MachineCheckThresholdVector, @HandleThresholdInterrupt, nil);
  RegisterInterruptHandler(MachineCheckDeferredVector, @HandleDeferredInterrupt, nil);
  InitializeProcessorMachineCheckBanks;
end;

procedure InitializeProcessorMachineChecks;
begin
  InitializeProcessorMachineCheckBanks;
end;

{ --- The hardware errors thread's part --- }

{ Linux's memory_failure for uncorrected and deferred memory errors with
  an address: the page goes out of use. }
procedure RetirePageOf(var Entry: TAbiHardwareErrorRecord);
var
  Outcome: TPageRetirement;
begin
  if (Entry.Component <> HardwareErrorComponentMemory) or ((Entry.Flags and HardwareErrorFlagAddressValid) = 0) then
    Exit;
  if (Entry.Severity < HardwareErrorSeverityRecoverable) and ((Entry.Flags and HardwareErrorFlagDeferred) = 0) then
    Exit;
  Outcome := RetirePhysicalPage(Entry.PhysicalAddress);
  case Outcome of
    PageRetiredNow, PageAlreadyRetired:
      begin
        Entry.Flags := Entry.Flags or HardwareErrorFlagPageRetired;
        AddDetail(Entry, 'Action', 'the page was taken out of use');
      end;
    PageRetiredWhenFreed:
      begin
        Entry.Flags := Entry.Flags or HardwareErrorFlagPageRetired;
        AddDetail(Entry, 'Action', 'the page will be taken out of use when freed');
      end;
  end;
end;

function DecodePending(constref Pending: TPendingHardwareError; out Entry: TAbiHardwareErrorRecord): Boolean;
var
  Event: TMachineCheckEvent;
  Flags: QWord;
begin
  ZeroMemory(@Event, SizeOf(Event));
  Flags := Pending.Words[WordFlags];
  Event.Status := Pending.Words[WordStatus];
  Event.Address := Pending.Words[WordAddress];
  Event.Misc := Pending.Words[WordMisc];
  Event.Syndrome := Pending.Words[WordSyndrome];
  Event.InstanceId := Pending.Words[WordInstanceId];
  Event.GlobalStatus := Pending.Words[WordGlobalStatus];
  Event.InstructionPointer := Pending.Words[WordInstructionPointer];
  Event.CodeSegment := Pending.Words[WordCodeSegment];
  Event.Bank := LongWord(Pending.Words[WordBank]);
  Event.ApicId := LongWord(Pending.Words[WordApicId]);
  Event.Processor := Pending.Processor;
  Event.Vendor := MachineCheckConfiguration.Vendor;
  Event.Family := MachineCheckConfiguration.Family;
  Event.Model := MachineCheckConfiguration.Model;
  Event.Stepping := MachineCheckConfiguration.Stepping;
  Event.FromException := (Flags and PendingFromException) <> 0;
  Event.FromDeferredStatus := (Flags and PendingFromDeferredStatus) <> 0;
  Event.PhysicalAddressFlagValid := (Flags and PendingPhysicalAddressFlag) <> 0;
  Event.Context := TMachineCheckContext((Flags shr PendingContextShift) and 3);
  Event.SoftwareRecovery := MachineCheckConfiguration.SoftwareRecovery;
  Event.Scalable := MachineCheckConfiguration.Scalable;
  Event.OverflowRecovery := MachineCheckConfiguration.OverflowRecovery;
  Event.RecoverySupport := MachineCheckConfiguration.RecoverySupport;
  DecodeMachineCheck(Event, Entry);
  if (Flags and PendingStorm) <> 0 then
    Entry.Flags := Entry.Flags or HardwareErrorFlagStorm;
  if (Flags and PendingProcessEnded) <> 0 then
  begin
    Entry.Flags := Entry.Flags or HardwareErrorFlagProcessEnded;
    AddDetail(Entry, 'Action', 'the program that met the error was ended');
  end;
  RetirePageOf(Entry);
  Result := True;
end;

procedure PollThisProcessor(Context: Pointer);
var
  WereEnabled: Boolean;
  Found: LongWord;
begin
  WereEnabled := SaveAndDisableInterrupts;
  Found := ReadBanks(BankReadPoll);
  RestoreInterrupts(WereEnabled);
  if Found > 0 then
    AtomicIncrement(PollFound);
end;

function PollBanks(Now: QWord): QWord;
begin
  { The thread runs every poller when woken: the poll keeps its own
    time, so a wake neither polls early nor stretches the interval. }
  if (PollDue <> 0) and (Now < PollDue) then
    Exit(PollDue);
  PollFound := 0;
  RunOnEveryProcessor(@PollThisProcessor, nil);
  if PollFound > 0 then
  begin
    PollMilliseconds := PollMilliseconds div 2;
    if PollMilliseconds < ShortestPollMilliseconds then
      PollMilliseconds := ShortestPollMilliseconds;
  end
  else
  begin
    PollMilliseconds := PollMilliseconds * 2;
    if PollMilliseconds > LongestPollMilliseconds then
      PollMilliseconds := LongestPollMilliseconds;
  end;
  if MachineCheckStormActive and (PollMilliseconds > StormPollMilliseconds) then
    Result := Now + StormPollMilliseconds * NanosecondsPerMillisecond
  else
    Result := Now + PollMilliseconds * NanosecondsPerMillisecond;
  PollDue := Result;
end;

procedure ContributeSummary(var Summary: TAbiHardwareErrorSummary);
var
  Features: LongWord;
begin
  if not MachineCheckConfiguration.Available then
    Exit;
  Summary.MachineCheckVendor := MachineCheckConfiguration.Vendor;
  Summary.MachineCheckBanks := ProcessorMachineCheckBanks(0);
  Summary.MachineCheckPollMilliseconds := LongWord(PollMilliseconds);
  Features := MachineCheckFeatureAvailable;
  with MachineCheckConfiguration do
  begin
    if (Capability and CapabilityControlPresent) <> 0 then
      Features := Features or MachineCheckFeatureGlobalControl;
    if CorrectedInterrupt then
      Features := Features or MachineCheckFeatureCorrectedInterrupt;
    if SoftwareRecovery then
      Features := Features or MachineCheckFeatureSoftwareRecovery;
    if Local then
      Features := Features or MachineCheckFeatureLocal;
    if Scalable then
      Features := Features or MachineCheckFeatureScalable;
    if (Vendor = MachineCheckVendorAmd) and (ThresholdInterruptCount > 0) then
      Features := Features or MachineCheckFeatureThresholdInterrupt;
    if DeferredInterruptCount > 0 then
      Features := Features or MachineCheckFeatureDeferredInterrupt;
    if RecoverySupport then
      Features := Features or MachineCheckFeatureRecoverySupport;
  end;
  Summary.MachineCheckFeatures := Features;
end;

procedure WriteMachineCheckLine;
begin
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('machine checks: ');
  if MachineCheckConfiguration.Vendor = MachineCheckVendorAmd then
    DebugWrite('AMD')
  else
    DebugWrite('Intel');
  DebugWrite(', ');
  DebugWriteDecimal(ProcessorMachineCheckBanks(0));
  DebugWrite(' banks');
  with MachineCheckConfiguration do
  begin
    if Scalable then DebugWrite(', scalable MCA');
    if CorrectedInterrupt then DebugWrite(', CMCI');
    if Local then DebugWrite(', local machine checks');
    if SoftwareRecovery then DebugWrite(', software recovery');
    if RecoverySupport then DebugWrite(', recovery from uncorrected errors');
    if ThresholdInterruptCount > 0 then
    begin
      DebugWrite(', ');
      DebugWriteDecimal(ThresholdInterruptCount);
      DebugWrite(' with the corrected error interrupt');
    end;
    if DeferredInterruptCount > 0 then
    begin
      DebugWrite(', ');
      DebugWriteDecimal(DeferredInterruptCount);
      DebugWrite(' with the deferred error interrupt');
    end;
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReadPollInterval;
var
  Seconds: QWord;
begin
  if GetKernelOptionNumber('mce.interval', Seconds) and (Seconds > 0) and (Seconds <= 24 * 3600) then
  begin
    LongestPollMilliseconds := Seconds * 1000;
    PollMilliseconds := LongestPollMilliseconds;
  end;
end;

procedure StartMachineCheckService;
begin
  if not MachineCheckConfiguration.Available then
    Exit;
  ReadPollInterval;
  RegisterPendingDecoder(PendingKindMachineCheck, @DecodePending, nil);
  RegisterHardwareErrorPoller(@PollBanks);
  RegisterSummaryContributor(@ContributeSummary);
  WriteMachineCheckLine;
end;

end.
