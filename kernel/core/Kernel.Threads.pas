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
  The scheduler's view of a thread.

  A TThreadControlBlock holds exactly what the kernel core needs to run,
  suspend and resume a thread: its saved stack pointer, its stack, its
  scheduling state and the list links used by run queues, wait queues and
  timers. Higher level information (owning process, object name, handles)
  lives in the thread object of the process manager, which embeds one of
  these records.
}
unit Kernel.Threads;

{$mode objfpc}
{$pointermath on}

interface

uses
  Runtime.LinkedList,
  Kernel.Arch.ContextSwitch,
  Kernel.ProcessorSets,
  Kernel.SchedulingGroups;

const
  { Thunked kernel calls a thread keeps (ProtectionKeys.s's limit). }
  KernelCallStackDepth = 32;
  IdlePriority = 0;
  LowestThreadPriority = 1;
  DefaultThreadPriority = 8;
  HighestThreadPriority = 31;
  PriorityCount = 32;

  ThreadNameLength = 32;

  { A mask of the first 64 processors (SetThreadAffinity) that allows
    every processor. }
  AllProcessors = High(QWord);

  { The floating point and SIMD register image (x86-64: XSAVE's, or
    FXSAVE's on processors without it; AArch64: V0-V31, FPCR, FPSR),
    which needs 64-byte alignment; the field holds 63 spare bytes to
    align it in. }
  FpuStateSize = ArchFpuStateSize;

type
  TThreadState = (
    ThreadStateInitialized,
    ThreadStateReady,
    ThreadStateRunning,
    ThreadStateWaiting,
    ThreadStateTerminated
  );

  { How a wait ended. }
  TWaitResult = (
    WaitSignaled,
    WaitTimedOut,
    { An alertable wait was cut short by AlertThread. }
    WaitAlerted
  );

  TThreadStartRoutine = procedure(Context: Pointer);

  PThreadControlBlock = ^TThreadControlBlock;

  { A thread waiting on an event is linked into the event's waiters by a
    wait block, one per event it waits on (Kernel.Events), so it can wait
    on several at once; the blocks live on its stack for the wait. Link
    comes first: a waiter list entry is the block. }
  { The kernel calls a module made through the protection key thunks
    and not returned from yet (Kernel.Arch.ProtectionKeys,
    ProtectionKeys.s, which reach it at a fixed offset known at start):
    each one's return address and the module's rights to give back. }
  TKernelCallEntry = record
    ReturnAddress: QWord;
    Rights: QWord;
  end;
  TKernelCallStack = record
    Depth: QWord;
    Entries: array[0..KernelCallStackDepth - 1] of TKernelCallEntry;
  end;

  PWaitBlock = ^TWaitBlock;
  TWaitBlock = record
    Link: TListEntry;
    Thread: PThreadControlBlock;
    { Which of the thread's events this is, and the event (a PEvent). }
    Index: LongInt;
    Event: Pointer;
    IsLinked: Boolean;
  end;

  TThreadControlBlock = record
    { Stack pointer saved by the context switch while not running. }
    SavedStackPointer: QWord;

    StackBase: QWord;
    StackTop: QWord;

    { Physical address of the top level page table the thread runs on:
      the kernel's for kernel threads, its process's for user threads. }
    AddressSpaceRoot: QWord;

    { The user thread pointer (the FS base on x86-64), loaded whenever
      the thread is switched to. Zero for kernel threads. }
    UserThreadPointer: QWord;

    State: TThreadState;
    { The priority the thread is queued and run at, and the one it was
      given (SetThreadPriority): Priority is above BasePriority while a
      boost lasts (Kernel.PriorityBoosts). }
    Priority: LongWord;
    BasePriority: LongWord;
    { Since when (clock nanoseconds) the thread is ready without
      running, for the starvation boost; and whether it has that boost,
      which lasts one time slice. }
    ReadySince: QWord;
    StarvationBoosted: Boolean;
    { Priority inheritance (Kernel.PriorityInheritance), dispatcher
      lock: the highest priority of the threads waiting for a lock it
      owns (0 for none), below which its current priority never falls;
      the contended locks it owns; and the lock it waits for, if any,
      so an inherited priority passes along a chain of owners. }
    InheritedPriority: LongWord;
    OwnedInheritanceLocks: TListEntry;
    BlockingInheritanceLock: Pointer;
    { Its quality of service (Kernel.ThreadQos): the kind of core and
      clock it wants, its timer slack. Set by its process. }
    Qos: LongWord;
    { Its real-time policy (Kernel.RealTimePolicy: Policy*) and, under
      the deadline policy, its runtime, relative deadline and period,
      the budget left in this period, the absolute deadline (also its
      place in its queue: the nearest first) and whether it waits for
      its next period. Dispatcher lock for changes; the budget its
      processor's lock. }
    SchedulingPolicy: LongWord;
    DeadlineRuntime: QWord;
    DeadlineRelative: QWord;
    DeadlinePeriod: QWord;
    DeadlineBudget: Int64;
    AbsoluteDeadline: QWord;
    DeadlineThrottled: Boolean;
    { Nanoseconds run, for the order among threads of its priority
      (Kernel.VirtualTime); its queue's processor lock. }
    VirtualRuntime: QWord;
    { The process's threads, for fair share (Kernel.SchedulingGroups);
      nil for kernel threads. }
    SchedulingGroup: PSchedulingGroup;

    { The processors the thread may run on (Kernel.ReadyQueues). }
    AffinityMask: TProcessorSet;
    { Where it last ran (it prefers to go back there, its data may still
      be in that cache), and whose run queue it is in while ready. }
    LastProcessorIndex: LongWord;
    QueuedProcessorIndex: LongWord;
    { When it last stopped running there (clock nanoseconds), for its
      cache warmth (Kernel.PlacementPolicy). }
    LastRanUntil: QWord;
    { How busy it has been lately (0 .. 1024) and since when that counts
      its current run or pause, for the processor's clock
      (Kernel.ProcessorPerformance); its processor's lock. }
    Utilisation: LongWord;
    UtilisationStamp: QWord;

    { Links the thread into a run queue, a wait queue, or the list of
      terminated threads. A thread is on at most one of these at a time. }
    SchedulerLink: TListEntry;

    { Links the thread into the sleep queue of the processor it began a
      timed wait on (SleepProcessorIndex), ordered by WakeUpTime (in
      clock nanoseconds). }
    TimerLink: TListEntry;
    WakeUpTime: QWord;
    { How long after WakeUpTime the wait may end, to end with others
      (Kernel.TimerSlack). }
    WakeUpSlack: QWord;
    SleepProcessorIndex: LongWord;

    { Where a waiting thread is linked, so whatever ends the wait (a
      signal, the timeout or an alert) can take it off both queues. }
    IsOnWaitList: Boolean;
    { The wait blocks of a wait on events, and which one ended it. A wait
      for all of them (WaitsForAll) ends only when every one is signaled
      at the same time. }
    WaitBlocks: PWaitBlock;
    WaitBlockCount: LongInt;
    SatisfiedWaitIndex: LongInt;
    WaitsForAll: Boolean;
    IsOnSleepQueue: Boolean;
    WaitIsAlertable: Boolean;
    WaitResult: TWaitResult;
    { Set by AlertThread: from then on alertable waits end at once. Used
      to get the threads of a process being ended or stopped out of their
      waits; only a stopped thread clears it (ClearCurrentThreadAlert). }
    AlertPending: Boolean;

    { Clock ticks spent running (the hang dump shows them). }
    RunTicks: QWord;
    { Time spent running, in clock nanoseconds: charged at every switch
      away from the thread, so it is exact rather than counted in ticks
      (Kernel.ProcessorTime). }
    RunNanoseconds: QWord;
    { The clock ticks that found the thread in user mode and in the
      kernel: how its run time divides between the two. }
    UserTicks: QWord;
    KernelTicks: QWord;
    { Switches away from it: because it waited or ended (voluntary), or
      because another thread took the processor while it could still
      run (involuntary: its slice ended, a more important thread came,
      it yielded). Its processor's lock. }
    VoluntarySwitches: QWord;
    InvoluntarySwitches: QWord;
    { Its tick is never deferred while it runs alone (dynamic tick): a
      processor-time timer of its process counts its time
      (Kernel.Scheduler.SetThreadNeedsClockTick). }
    NeedsClockTick: Boolean;

    { Inside a routine copying to or from user memory, whose faults on
      user addresses are survivable (Kernel.Arch.UserCopy). }
    UserCopyActive: Boolean;

    { The thread's floating point and SSE registers while it does not
      run (see FpuStateArea). }
    FpuState: array[0..FpuStateSize + 63] of Byte;
    { Its debug registers (a debugger's watchpoints), loaded while it
      runs if they enable any (Kernel.Scheduler). }
    DebugRegisters: TArchDebugRegisters;

    StartRoutine: TThreadStartRoutine;
    StartContext: Pointer;

    ThreadId: QWord;
    Name: array[0..ThreadNameLength - 1] of Char;

    { The thread object that embeds this block, if any. }
    Owner: Pointer;

    { The mutexes (PEvent, kind EventKindMutex) the thread owns, linked
      by their NextOwned; nil for none. Given up as abandoned when the
      thread ends (Kernel.MutexEvents). Dispatcher lock. }
    OwnedMutexes: Pointer;

    { The resource ledger's owner of what the thread takes
      (Kernel.LedgerOwners): the device node it works for, 0 for the
      kernel. A kernel thread inherits its creator's. }
    LedgerOwner: LongWord;

    { Kernel mutexes (Kernel.Mutex) and shared locks (Kernel.SharedLocks)
      it holds, each acquisition counted:
      a fault is survived at a recovery point only with no more held
      than when the point was entered (Kernel.RecoveryPoints). }
    HeldKernelMutexes: LongInt;
    { Spin locks it took with AcquireSpinLock or AcquireSpinLockAtLevel
      and has not released (Kernel.SpinLock; the AtCurrentLevel forms,
      which the scheduler hands across switches, are not counted): a
      fault is survived only with as many as at the point. }
    HeldSpinLocks: LongInt;
    { The innermost recovery point it runs under, nil for none
      (Kernel.RecoveryPoints). }
    RecoveryPoint: Pointer;
    { Supervisor protection keys: the module's calls into the kernel
      (unused without them). }
    KernelCalls: TKernelCallStack;
  end;

{ The 64-byte aligned register image inside Thread^.FpuState (XSAVE
  needs 64, FXSAVE 16). }
function FpuStateArea(Thread: PThreadControlBlock): Pointer;

function ThreadFromSchedulerLink(Entry: PListEntry): PThreadControlBlock;
function ThreadFromTimerLink(Entry: PListEntry): PThreadControlBlock;

function ThreadStateName(State: TThreadState): PChar;
{ Takes the thread's wait blocks off their events' lists (dispatcher
  lock held). }
procedure UnlinkWaitBlocksLocked(Thread: PThreadControlBlock);

implementation

procedure UnlinkWaitBlocksLocked(Thread: PThreadControlBlock);
var
  Index: LongInt;
  Block: PWaitBlock;
begin
  for Index := 0 to Thread^.WaitBlockCount - 1 do
  begin
    Block := Thread^.WaitBlocks + Index;
    if Block^.IsLinked then
    begin
      RemoveListEntry(@Block^.Link);
      Block^.IsLinked := False;
    end;
  end;
  Thread^.WaitBlockCount := 0;
  Thread^.WaitBlocks := nil;
end;

function FpuStateArea(Thread: PThreadControlBlock): Pointer;
begin
  Result := Pointer((PtrUInt(@Thread^.FpuState[0]) + 63) and not PtrUInt(63));
end;

function ThreadFromSchedulerLink(Entry: PListEntry): PThreadControlBlock;
begin
  Result := PThreadControlBlock(ContainingRecord(Entry,
    FieldOffset(PThreadControlBlock(nil)^.SchedulerLink)));
end;

function ThreadFromTimerLink(Entry: PListEntry): PThreadControlBlock;
begin
  Result := PThreadControlBlock(ContainingRecord(Entry,
    FieldOffset(PThreadControlBlock(nil)^.TimerLink)));
end;

function ThreadStateName(State: TThreadState): PChar;
begin
  case State of
    ThreadStateInitialized: Result := 'initialized';
    ThreadStateReady: Result := 'ready';
    ThreadStateRunning: Result := 'running';
    ThreadStateWaiting: Result := 'waiting';
    ThreadStateTerminated: Result := 'terminated';
  else
    Result := 'unknown';
  end;
end;

end.
