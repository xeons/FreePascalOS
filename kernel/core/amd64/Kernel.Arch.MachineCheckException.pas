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
  The machine check exception (#MC, vector 18), Linux's do_machine_check
  in behaviour.

  It interrupts anything - a spin lock's holder, the heap, the scheduler
  - so it takes no lock, signals nothing, allocates nothing and writes no
  log line; what it found goes into Io.HardwareErrorPending for the
  hardware errors thread. Its stack is its own (the IST); one that came
  from a program was moved to the thread's kernel stack by the entry
  code (Kernel.Arch.InterruptEntry), so ending the thread is safe.

  1. Each bank with a valid error is graded (Linux's severity rules,
     Kernel.Arch.MachineCheckDecode); corrected and not signaled ones
     are left to the poll and the interrupts.
  2. Intel broadcasts a machine check to every processor unless it is
     local (MCG_STATUS.LMCES): they all meet here, the first to arrive
     leads, each tells the worst it saw, and they wait for each other
     at most a second (Linux's monarch_timeout). AMD's are local.
  3. If the worst is a panic: the leader decodes every processor's
     errors, writes them, has the record kept (ERST, if the firmware
     has it: SetMachineCheckRecordKeeper) and panics; the others stop.
  4. Otherwise the banks are cleared, MCG_STATUS too, and: an error in
     a program that must not go on ends its thread (the caller passes it
     to the program's exception handling, which ends the process); a
     data load error while a system call copied from or to a program
     makes the copy fail (Linux's MCE_IN_KERNEL_COPYIN); the page is
     retired by the hardware errors thread.
}
unit Kernel.Arch.MachineCheckException;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame;

type
  TMachineCheckOutcome = (MachineCheckResume, MachineCheckEndProgram);
  { Keeps a fatal record where the next boot finds it (ERST). Called on
    the panic path: no lock, no heap. }
  TMachineCheckRecordKeeper = procedure(constref Entry: TAbiHardwareErrorRecord);

function HandleMachineCheck(Frame: PTrapFrame): TMachineCheckOutcome;
procedure SetMachineCheckRecordKeeper(Keeper: TMachineCheckRecordKeeper);

const
  PanicHardwareError = $0D;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Hal.LocalApic,
  Kernel.Arch.Cpu,
  Kernel.Arch.UserCopy,
  Kernel.Arch.MachineCheckDecode,
  Kernel.Arch.MachineCheckBanks,
  Kernel.Processors,
  Kernel.Panic,
  Debug.Output,
  Io.HardwareErrorPending,
  Io.HardwareErrorText;

const
  MaximumEventsPerProcessor = 4;
  { Linux's monarch_timeout is a second; counted in time stamp ticks of
    a 4 GHz processor at most (slower ones wait longer, never shorter). }
  MeetingTimeoutTicks = QWord(4000000000);

type
  TProcessorEvents = record
    Count: LongWord;
    Worst: TMachineCheckSeverity;
    Events: array[0..MaximumEventsPerProcessor - 1] of TMachineCheckEvent;
  end;

var
  Saved: array[0..MaximumProcessors - 1] of TProcessorEvents;
  { The meeting (step 2). }
  Arrived: Int64 = 0;
  Departed: Int64 = 0;
  WorstOfAll: PtrUInt = 0;
  Leader: PtrUInt = PtrUInt(-1);
  { One decoded record for the panic (only the leader writes it). }
  PanicRecord: TAbiHardwareErrorRecord;
  RecordKeeper: TMachineCheckRecordKeeper = nil;

procedure SetMachineCheckRecordKeeper(Keeper: TMachineCheckRecordKeeper);
begin
  RecordKeeper := Keeper;
end;

procedure RaiseWorst(Severity: TMachineCheckSeverity);
var
  Seen: PtrUInt;
begin
  repeat
    Seen := AtomicLoad(WorstOfAll);
    if Seen >= PtrUInt(Ord(Severity)) then
      Exit;
  until AtomicCompareExchange(WorstOfAll, PtrUInt(Ord(Severity)), Seen) = Seen;
end;

function ContextOf(Frame: PTrapFrame; GlobalStatus: QWord): TMachineCheckContext;
begin
  if (Frame^.Cs and 3) = 3 then
    Exit(ContextUser);
  if (GlobalStatus and (GlobalRestartIpValid or GlobalErrorIpValid)) <>
     (GlobalRestartIpValid or GlobalErrorIpValid) then
    Exit(ContextKernel);
  if FrameIsInUserCopy(Frame) then
    Exit(ContextKernelRecoverable);
  Result := ContextKernel;
end;

{ Step 1 for this processor: its banks graded into its Saved slot. }
procedure GatherBanks(Frame: PTrapFrame; GlobalStatus: QWord; var Own: TProcessorEvents);
var
  Bank: LongWord;
  Count: LongWord;
  Status: QWord;
  Event: TMachineCheckEvent;
  Severity: TMachineCheckSeverity;
  Message: PChar;
  State: PBankState;
begin
  Own.Count := 0;
  Own.Worst := SeverityNone;
  Count := CurrentBankCount;
  for Bank := 1 to Count do
  begin
    Status := ReadModelSpecificRegister(BankStatusRegister(Bank - 1));
    if (Status and StatusValid) = 0 then
      Continue;
    State := CurrentBankState(Bank - 1);
    ZeroMemory(@Event, SizeOf(Event));
    Event.Status := Status;
    Event.GlobalStatus := GlobalStatus;
    Event.Bank := Bank - 1;
    Event.Processor := CurrentProcessorIndexOrZero;
    Event.ApicId := LocalApicId;
    Event.Vendor := MachineCheckConfiguration.Vendor;
    Event.Family := MachineCheckConfiguration.Family;
    Event.Model := MachineCheckConfiguration.Model;
    Event.Stepping := MachineCheckConfiguration.Stepping;
    Event.FromException := True;
    Event.SoftwareRecovery := MachineCheckConfiguration.SoftwareRecovery;
    Event.Scalable := MachineCheckConfiguration.Scalable;
    Event.OverflowRecovery := MachineCheckConfiguration.OverflowRecovery;
    Event.RecoverySupport := MachineCheckConfiguration.RecoverySupport;
    if (GlobalStatus and (GlobalRestartIpValid or GlobalErrorIpValid)) <> 0 then
    begin
      Event.InstructionPointer := Frame^.Rip;
      Event.CodeSegment := Frame^.Cs;
    end
    else if MachineCheckConfiguration.ZenFetchQuirk and (Bank - 1 = 1) and ((Status and StatusPoison) <> 0) then
      { Linux's quirk_zen_ifu: the context is good, the IP is not. }
      Event.CodeSegment := Frame^.Cs;
    Event.Context := ContextOf(Frame, GlobalStatus);
    if State <> nil then
    begin
      Event.InstanceId := State^.InstanceId;
      Event.PhysicalAddressFlagValid := State^.PhysicalAddressFlag;
    end;
    Severity := GradeMachineCheck(Event, Message);
    { Corrected and unsignaled errors stay for the poll and CMCI. }
    if (Severity = SeverityKeep) or (Severity = SeverityNone) then
      Continue;
    if (Status and StatusMiscValid) <> 0 then
      Event.Misc := ReadModelSpecificRegister(BankMiscRegister(Bank - 1));
    if (Status and StatusAddressValid) <> 0 then
      Event.Address := ReadModelSpecificRegister(BankAddressRegister(Bank - 1));
    if MachineCheckConfiguration.Scalable and ((Status and StatusSyndromeValid) <> 0) then
      Event.Syndrome := ReadModelSpecificRegister(SmcaRegister(Bank - 1, 6));
    if Severity > Own.Worst then
      Own.Worst := Severity;
    if Own.Count < MaximumEventsPerProcessor then
    begin
      Own.Events[Own.Count] := Event;
      Inc(Own.Count);
    end;
  end;
end;

{ Step 2: all processors in (or the timeout); this one's place. }
function Meet(Total: LongWord): Int64;
var
  Start: QWord;
begin
  Result := AtomicIncrement(Arrived);
  Start := ReadTimeStampCounter;
  while (AtomicLoad(PtrUInt(Arrived)) < Total) and (ReadTimeStampCounter - Start < MeetingTimeoutTicks) do
    CpuRelax;
end;

procedure Part(Total: LongWord);
var
  Start: QWord;
begin
  { The last to leave resets the meeting for the next machine check. }
  if AtomicIncrement(Departed) >= Arrived then
  begin
    AtomicStore(WorstOfAll, 0);
    AtomicStore(Leader, PtrUInt(-1));
    Departed := 0;
    Arrived := 0;
    Exit;
  end;
  Start := ReadTimeStampCounter;
  while (AtomicLoad(PtrUInt(Arrived)) <> 0) and (ReadTimeStampCounter - Start < MeetingTimeoutTicks) do
    CpuRelax;
end;

procedure StopHere; noreturn;
begin
  while True do
  begin
    DisableInterrupts;
    HaltProcessor;
  end;
end;

{ Step 3, the leader. }
procedure PanicForMachineCheck(Message: PChar); noreturn;
var
  Index: LongWord;
  EventIndex: LongWord;
  First: Boolean;
begin
  BeginKernelPanic(PanicHardwareError, 'fatal hardware error (machine check)');
  First := True;
  for Index := 0 to MaximumProcessors - 1 do
    for EventIndex := 1 to Saved[Index].Count do
    begin
      DecodeMachineCheck(Saved[Index].Events[EventIndex - 1], PanicRecord);
      PanicRecord.Flags := PanicRecord.Flags or HardwareErrorFlagPanicked;
      DebugWrite('  ');
      DebugWrite(@PanicRecord.Location[0]);
      DebugWrite(': ');
      DebugWriteLine(@PanicRecord.Summary[0]);
      DebugWrite(@PanicRecord.Details[0]);
      DebugWriteLine('');
      { The worst one is kept for the next boot. }
      if First and (PanicRecord.Severity = HardwareErrorSeverityFatal) and Assigned(RecordKeeper) then
      begin
        RecordKeeper(PanicRecord);
        DebugWriteLine('  (kept in the firmware''s error record store for the next boot)');
        First := False;
      end;
    end;
  if Message <> nil then
  begin
    DebugWrite('  ');
    DebugWriteLine(Message);
  end;
  FinishKernelPanic;
end;

procedure QueueEvents(constref Own: TProcessorEvents; ProcessEnded: Boolean);
var
  Index: LongWord;
  Pending: TPendingHardwareError;
  Flags: QWord;
begin
  for Index := 1 to Own.Count do
    with Own.Events[Index - 1] do
    begin
      ZeroMemory(@Pending, SizeOf(Pending));
      Pending.Kind := PendingKindMachineCheck;
      Pending.Processor := Processor;
      Pending.TimeNanoseconds := 0;
      Pending.Words[WordStatus] := Status;
      Pending.Words[WordAddress] := Address;
      Pending.Words[WordMisc] := Misc;
      Pending.Words[WordSyndrome] := Syndrome;
      Pending.Words[WordInstanceId] := InstanceId;
      Pending.Words[WordGlobalStatus] := GlobalStatus;
      Pending.Words[WordInstructionPointer] := InstructionPointer;
      Pending.Words[WordCodeSegment] := CodeSegment;
      Pending.Words[WordBank] := Bank;
      Pending.Words[WordApicId] := ApicId;
      Flags := PendingFromException or (QWord(Ord(Context)) shl PendingContextShift);
      if PhysicalAddressFlagValid then
        Flags := Flags or PendingPhysicalAddressFlag;
      if ProcessEnded then
        Flags := Flags or PendingProcessEnded;
      Pending.Words[WordFlags] := Flags;
      PutPendingHardwareError(Pending);
    end;
end;

function HandleMachineCheck(Frame: PTrapFrame): TMachineCheckOutcome;
var
  GlobalStatus: QWord;
  Meeting: Boolean;
  Place: Int64;
  Total: LongWord;
  Own: ^TProcessorEvents;
  Index: LongWord;
  Worst: TMachineCheckSeverity;
  Ending: Boolean;
  Message: PChar;
begin
  Result := MachineCheckResume;
  if not MachineCheckConfiguration.Available or (CurrentBankCount = 0) then
  begin
    BeginKernelPanic(PanicHardwareError, 'machine check before the banks were set up');
    FinishKernelPanic;
  end;
  GlobalStatus := ReadModelSpecificRegister(MsrGlobalStatus);
  Index := CurrentProcessorIndexOrZero;
  if Index >= MaximumProcessors then
    Index := 0;
  Own := @Saved[Index];
  GatherBanks(Frame, GlobalStatus, Own^);

  Total := OnlineProcessorCount;
  Meeting := MachineCheckConfiguration.Broadcast and (Total > 1) and
    not (MachineCheckConfiguration.Local and ((GlobalStatus and GlobalLocal) <> 0));
  if Meeting then
  begin
    RaiseWorst(Own^.Worst);
    Place := Meet(Total);
    if Place = 1 then
      AtomicStore(Leader, Index);
    Worst := TMachineCheckSeverity(AtomicLoad(WorstOfAll));
  end
  else
  begin
    Place := 1;
    Worst := Own^.Worst;
  end;

  if Worst >= SeverityPanic then
  begin
    if Place = 1 then
    begin
      Message := nil;
      if Meeting and (AtomicLoad(PtrUInt(Arrived)) < Total) then
        Message := 'not every processor came to the machine check handler in time';
      PanicForMachineCheck(Message);
    end;
    StopHere;
  end;

  { A restart is impossible without RIPV: a program must end; the kernel
    can't go on (graded a panic above, except in a program). }
  Ending := (Own^.Worst >= SeverityUncorrected) and (Own^.Count > 0) and
    (Own^.Events[0].Context = ContextUser);
  if ((GlobalStatus and GlobalRestartIpValid) = 0) and ((Frame^.Cs and 3) = 3) and (Own^.Count > 0) then
    Ending := True;
  if (Own^.Worst = SeverityActionRequired) and (Own^.Count > 0) and
     (Own^.Events[0].Context = ContextKernelRecoverable) then
    if not RecoverFromUserCopyFault(Frame, 0) then
    begin
      Saved[Index].Worst := SeverityPanic;
      PanicForMachineCheck('a recoverable error in the kernel could not be recovered');
    end;

  for Index := 1 to Own^.Count do
    ClearBank(Own^.Events[Index - 1].Bank, Own^.Events[Index - 1].Status, False);
  QueueEvents(Own^, Ending);
  Own^.Count := 0;
  if Meeting then
    Part(Total);
  WriteModelSpecificRegister(MsrGlobalStatus, 0);
  if Ending then
    Result := MachineCheckEndProgram;
end;

end.
