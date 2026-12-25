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
  Processors and their data blocks.

  Each processor has a TProcessor block with what is private to it: the
  thread it runs, its idle thread, the scheduler's per-processor state,
  its descriptor tables and the stacks the system call entry uses. A
  processor reaches its own block through CurrentProcessor (on x86-64
  through the GS base, see Kernel.Arch.ProcessorBlock).

  Code running at PassiveLevel may be moved to another processor at any
  moment, so a block may only be used at DispatchLevel or above (or with
  interrupts off); CurrentThread is the exception, being read in one step.

  The boot processor's block is static, so it exists before the kernel
  heap. The blocks of the other processors are allocated as they start
  (Kernel.Arch.ProcessorStartup). A new block is filled in and put in
  the table before the count of started processors is raised, with a
  release store, and ProcessorTotal reads the count with an acquire
  load: whoever sees the count sees the block (AArch64 orders neither
  by itself). IsOnline likewise is set only after everything the block
  needs to run threads is in place.
}
unit Kernel.Processors;

{$mode objfpc}

interface

uses
  Runtime.LinkedList,
  Kernel.ProcessorSets,
  Kernel.SpinLock,
  Kernel.Threads,
  Kernel.Arch.DescriptorTables,
  Kernel.Arch.Suspend;

const
  MaximumProcessors = Kernel.ProcessorSets.MaximumProcessors;
  { TProcessor.StartClaim. }
  ProcessorStartPending = 0;
  ProcessorStartJoined = 1;
  ProcessorStartAbandoned = 2;
  { Idle states a processor may know (Kernel.IdleStates). }
  MaximumIdleStates = 8;

type
  PProcessor = ^TProcessor;
  TProcessor = record
    { --- Fixed layout (Kernel.Arch.ProcessorBlock offsets) --- }
    Self: PProcessor;
    RunningThread: PThreadControlBlock;
    { Kernel stack the system call entry switches to (the running
      thread's), and where it parks the user stack pointer meanwhile. }
    SystemCallStack: QWord;
    UserStackScratch: QWord;
    { The processor's priority level (its low byte; Kernel.Arch.
      PriorityLevel on x86-64, where CR8 only masks). }
    PriorityLevel: QWord;
    { The supervisor protection key rights (IA32_PKRS) the running code
      has, written before the register (Kernel.Arch.ProtectionKeys;
      always 0 without them). }
    ProtectionKeyRights: QWord;

    { --- Everything else --- }
    { Interrupts that came in at or below the processor's level (a
      hypervisor that brought back an old CR8 let them through), one bit
      per vector, raised again once the level is below theirs
      (Kernel.Interrupts). Interrupts disabled while used. }
    HeldInterrupts: array[0..3] of QWord;
    { 0 for the boot processor, then in the order they started. }
    Index: LongWord;
    { The interrupt controller's id, used to send it interrupts. }
    ApicId: LongWord;
    IsOnline: Boolean;
    { Taken out of scheduling at run time (Kernel.Scheduler.
      SetProcessorSchedulable): it runs no threads and holds no timers,
      but stays online for interrupts and TLB shootdowns. }
    SchedulingOffline: Boolean;
    IdleThread: PThreadControlBlock;
    { 1 once the running thread's time slice is over: set by the clock
      interrupt, read and cleared in one atomic exchange by the dispatch
      interrupt (Kernel.Scheduler). }
    QuantumHasExpired: PtrUInt;
    { When the running thread's time slice ends (clock nanoseconds),
      measured, not counted in ticks (Kernel.Scheduler); its lock. }
    SliceEndTime: QWord;
    { The real-time safety net (Kernel.RealTimePolicy): the second being
      counted, the real-time threads' time in it, and whether they have
      had their share of it. Its lock. }
    RealTimeWindowStart: QWord;
    RealTimeUsed: QWord;
    RealTimeThrottled: Boolean;
    { Until when the running thread's time is counted for the safety net
      and a deadline budget (clock nanoseconds). }
    RealTimeAccountedUntil: QWord;
    { Its clock (Kernel.Clock): when its next 10 ms tick is due
      (High(QWord): the tick is stopped, while it idles) and when its
      clock interrupt is set to come (High(QWord): not set), in clock
      nanoseconds. }
    NextTickTime: QWord;
    ClockInterruptTime: QWord;
    { Dynamic tick (Kernel.Clock): while the running thread is alone on
      the processor (nothing in its queues) the tick waits until this
      time (a residual tick a second later); 0 while it is not
      deferred. Changed by the processor itself, under its scheduling
      lock with interrupts off; read by others under that lock. }
    TickDeferredUntil: QWord;
    { How often the tick was deferred so. }
    TickDeferralCount: QWord;
    { Whether the last clock interrupt found the processor in user mode:
      the ticks a deferral skipped are charged to that mode when the
      deferral timed no crossings (below). }
    LastTickInUserMode: Boolean;
    { While the tick is deferred, the running thread's crossings between
      user mode and the kernel are timed (Kernel.ProcessorTime): since
      when it is in the mode it is in (DeferredSplitMark,
      DeferredInUserMode) and how long it spent in each so far. The
      ticks the deferral skips are split by these times. }
    DeferredSplitMark: QWord;
    DeferredUserNanoseconds: QWord;
    DeferredKernelNanoseconds: QWord;
    DeferredInUserMode: Boolean;
    { How many clock interrupts it took (its tick stops while it idles,
      so an idle processor takes few), and how often it entered each of
      the idle states (Kernel.IdleStates). }
    ClockInterruptCount: QWord;
    { Of those, the ones that found a tick, a timer or a wake-up due
      (several may be due at once; the rest came early or for the
      longest wait). }
    TickInterruptCount: QWord;
    TimerInterruptCount: QWord;
    WakeUpInterruptCount: QWord;
    { The ones that came before the time the clock interrupt was set for:
      one that was already waiting when its time was moved on (the
      processor went idle again with the tick it had been set for not
      taken yet), or a timer that runs a little fast (a hypervisor's). }
    EarlyClockInterruptCount: QWord;
    { How late its clock interrupts came, in all: the time from when one
      was set for to when it ran. The timer's own lateness (an emulator
      whose main loop polled on through it, a long stretch with
      interrupts off), which a sleep cannot end before; a lost wake-up
      is a clock set for later, which shows as none. }
    ClockInterruptLateNanoseconds: QWord;
    IdleStateEntries: array[0..MaximumIdleStates - 1] of QWord;
    { The timers set on it (Kernel.Timers), ordered by due time, the lock
      that protects them (taken with interrupts disabled) and the first
      due time (High(QWord): none). }
    TimerQueue: TListEntry;
    TimerQueueLock: TSpinLock;
    NextTimerDueTime: QWord;
    { The threads that began a wait with a timeout on it (Kernel.Scheduler,
      under the dispatcher lock), ordered by wake-up time, and the first
      wake-up time (High(QWord): none). }
    SleepQueue: TListEntry;
    NextWakeUpTime: QWord;
    { The address space this processor has loaded (TLB shootdowns are
      only sent where it matters). }
    ActiveAddressSpace: QWord;
    { Requests from other processors (Kernel.InterProcessor): 1 while
      it answers them (0 while frozen for suspend to RAM), and 1 while a
      TLB shootdown waits for it. }
    AnswersRequests: PtrUInt;
    ShootdownPending: PtrUInt;
    { Processor time (Kernel.ProcessorTime), in clock nanoseconds:
      since when the running thread runs, and the time spent idle (in
      the idle thread) and busy so far. Changed at every switch, under
      the processor's scheduling lock (Kernel.ReadyQueues). }
    RunningSince: QWord;
    IdleNanoseconds: QWord;
    BusyNanoseconds: QWord;
    { Where the clock interrupt last found the processor (for the hang
      dump: a processor stuck in a loop shows where). }
    InterruptedAddress: QWord;
    { The top of the kernel stack it was interrupted on (nothing if it
      was in user mode): with the address, a rough call chain. }
    InterruptedStack: array[0..31] of QWord;
    InterruptedStackWords: LongWord;
    { The double fault, NMI and machine check stacks (a secondary
      processor's; the boot processor's are static). }
    InterruptStackArea: Pointer;
    DescriptorTables: TProcessorDescriptorTables;
    { Start-up (Kernel.SecondaryProcessors): ProcessorStartPending until
      the processor claims its block on arrival (ProcessorStartJoined)
      or the boot processor gives up on it (ProcessorStartAbandoned):
      one compare-and-exchange each, so a late arrival knows to stop. }
    StartClaim: PtrUInt;
    { Suspend to RAM (Kernel.ProcessorPower): where it is in freezing
      (FreezeState*, changed only by compare-and-exchange or by the one
      side that owns the state it is in), and the state it froze in. }
    FreezeState: PtrUInt;
    SuspendContext: TArchSuspendContext;
  end;

{ Sets up the boot processor's block. The caller makes it current
  (ArchSetProcessorBlock) once the descriptor tables are loaded. }
function InitializeBootProcessorBlock(ApicId: LongWord): PProcessor;
{ A zeroed block for the next processor to start, or nil. }
function AllocateProcessorBlock(ApicId: LongWord): PProcessor;
{ Called by a processor once it can run threads. }
procedure MarkProcessorOnline(Processor: PProcessor);

function CurrentProcessor: PProcessor;
function CurrentProcessorIndex: LongWord;
{ Like CurrentProcessorIndex, but also usable before the boot processor's
  block is in place (then 0). }
function CurrentProcessorIndexOrZero: LongWord;
{ Called once the boot processor's block is current. }
procedure MarkProcessorBlocksReady;
{ Whether the processor blocks are in place (CurrentProcessor works). }
function ProcessorBlocksAreReady: Boolean;
{ Processors that have been started (online or about to be). }
function ProcessorTotal: LongWord;
function OnlineProcessorCount: LongWord;
{ The processors online now and taking threads (a moment's copy). }
function OnlineProcessorSet: TProcessorSet;
{ Takes Processor out of the scheduling set or puts it back (one caller
  at a time: the scheduler's offlining). }
procedure SetProcessorSchedulingOffline(Processor: PProcessor; Offline: Boolean);
{ nil past the end. }
function ProcessorByIndex(Index: LongWord): PProcessor;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Arch.ProcessorBlock;

var
  BootProcessorBlock: TProcessor;
  Processors: array[0..MaximumProcessors - 1] of PProcessor;
  { Raised (AtomicStore) only once the new block is in the table. }
  ProcessorsStarted: PtrUInt = 0;
  ProcessorsOnline: Int64 = 0;
  { Changed only as a processor comes online (word by word: a reader
    may miss one coming online at that moment). }
  OnlineProcessors: TProcessorSet;
  BlocksAreReady: Boolean = False;

function InitializeBootProcessorBlock(ApicId: LongWord): PProcessor;
begin
  ZeroMemory(@BootProcessorBlock, SizeOf(BootProcessorBlock));
  BootProcessorBlock.Self := @BootProcessorBlock;
  BootProcessorBlock.Index := 0;
  BootProcessorBlock.ApicId := ApicId;
  Processors[0] := @BootProcessorBlock;
  ProcessorsStarted := 1;
  Result := @BootProcessorBlock;
end;

function AllocateProcessorBlock(ApicId: LongWord): PProcessor;
begin
  if ProcessorsStarted >= MaximumProcessors then
    Exit(nil);
  Result := PProcessor(AllocateZeroedKernelMemory(SizeOf(TProcessor)));
  if Result = nil then
    Exit;
  Result^.Self := Result;
  Result^.Index := LongWord(ProcessorsStarted);
  Result^.ApicId := ApicId;
  Processors[ProcessorsStarted] := Result;
  FullMemoryBarrier;
  AtomicStore(ProcessorsStarted, ProcessorsStarted + 1);
end;

procedure MarkProcessorOnline(Processor: PProcessor);
begin
  { Its interrupt controller is set up by now. }
  AtomicStore(Processor^.AnswersRequests, 1);
  { Its idle thread, scheduling state and clock are set up before it is
    seen online. }
  FullMemoryBarrier;
  Processor^.IsOnline := True;
  IncludeProcessor(OnlineProcessors, Processor^.Index);
  AtomicIncrement(ProcessorsOnline);
end;

function CurrentProcessor: PProcessor;
begin
  Result := PProcessor(ArchCurrentProcessorBlock);
end;

function CurrentProcessorIndex: LongWord;
begin
  Result := CurrentProcessor^.Index;
end;

function ProcessorBlocksAreReady: Boolean;
begin
  Result := BlocksAreReady;
end;

function CurrentProcessorIndexOrZero: LongWord;
begin
  if BlocksAreReady then
    Result := CurrentProcessor^.Index
  else
    Result := 0;
end;

procedure MarkProcessorBlocksReady;
begin
  BlocksAreReady := True;
  StartSpinLockAccounting;
end;

function ProcessorTotal: LongWord;
begin
  Result := LongWord(AtomicLoad(ProcessorsStarted));
end;

function OnlineProcessorCount: LongWord;
begin
  Result := LongWord(AtomicFetchAndAdd(ProcessorsOnline, 0));
end;

function OnlineProcessorSet: TProcessorSet;
begin
  Result := OnlineProcessors;
end;

procedure SetProcessorSchedulingOffline(Processor: PProcessor; Offline: Boolean);
begin
  Processor^.SchedulingOffline := Offline;
  if Offline then
    ExcludeProcessor(OnlineProcessors, Processor^.Index)
  else
    IncludeProcessor(OnlineProcessors, Processor^.Index);
  FullMemoryBarrier;
end;

function ProcessorByIndex(Index: LongWord): PProcessor;
begin
  if Index >= ProcessorTotal then
    Exit(nil);
  Result := Processors[Index];
end;

end.
