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
  The grace period before a module copy's code and data are freed
  (migration phase 7, docs/architecture/driver-framework-recovery.md,
  "As built (phase 7)").

  - WaitForModuleGracePeriod: the calling thread runs once on every
    processor online (Power.EveryProcessor; a processor it did not reach
    is tried again until it does). The kernel does not preempt
    code running at a raised level, so whatever ran there when the wait
    began (an interrupt handler, a deferred call, a timer routine, a
    lock-free reader of the module table: back traces, the arenas'
    lookup) has returned by the time the processor runs this thread:
    Linux's synchronize_rcu (kernel/module/main.c, free_module) on a
    kernel without preemption, where a context switch is a quiescent
    state.
  - ScanStacksForModule: no thread may still be about to return into the
    copy. Threads run at passive level can sleep inside a module routine
    (waiting for an event) or be preempted in it, so every thread of
    every process is looked at: the live part of its kernel stack, from
    its saved stack pointer to its top, and the return addresses of its
    calls through the protection key thunks. A value inside the copy's
    code (a return address, or the interrupted address an interrupt
    frame holds) or at one of its routines' starts keeps it. A thread
    running now on another processor cannot be read: it is tried again
    after a short sleep; a kernel thread still running after
    RunningRetries leaves the scan inconclusive (the copy is kept and
    looked at again later). A user thread still running is taken as
    clean after UserRunningRetries: a call it made into a driver went
    through the device's queue or its rundown, which the unload drained
    before, so it runs its own code or the kernel's.
    Each thread is read under its process's thread list lock (it is not
    freed meanwhile) and between two reads of its switch counts (it did
    not run meanwhile, else read again).
}
unit Modules.GracePeriod;

{$mode objfpc}

interface

uses
  Modules.Lifetime;

procedure WaitForModuleGracePeriod;

type
  TStackScan = record
    { A thread holds a value inside the copy: its id, the value. }
    Found: Boolean;
    ThreadId: QWord;
    ThreadName: array[0..31] of Char;
    Value: QWord;
    Kind: TModuleReferenceKind;
    { Threads that kept running through every retry. }
    StillRunning: LongInt;
    RunningThreadId: QWord;
    Threads: LongInt;
  end;

{ True if no thread's stack holds a value in Ranges and every thread
  could be read. WaitForUserThreads: a user thread still running is not
  taken as clean (a hung copy: the call that never returned may be a
  program's, running in the driver on its own processor). }
function ScanStacksForModule(constref Ranges: TModuleRanges; out Scan: TStackScan;
  WaitForUserThreads: Boolean = False): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Threads,
  Kernel.Arch.ContextSwitch,
{$ifdef CPUX86_64}
  Kernel.Arch.DescriptorTables,
{$endif}
  Kernel.Scheduler,
  Kernel.Processors,
  Kernel.ProcessorSets,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Processes.Process,
  Processes.Thread,
  Power.EveryProcessor,
  Debug.Output;

const
  MaximumFrames = 256;
{$ifdef CPUX86_64}
  RflagsReservedBit = 2;
  RflagsLimit = QWord(1) shl 22;
{$endif}
  RunningRetries = 50;
  UserRunningRetries = 5;
  RunningRetryMilliseconds = 10;
  { Tries after which a grace period still waiting says so (once). }
  GraceStallAttempts = 100;

{ Runs on the processor it notes (the thread's affinity is that one
  processor's while it runs). }
procedure NoteProcessor(Context: Pointer);
begin
  IncludeProcessor(PProcessorSet(Context)^, CurrentProcessor^.Index);
end;

{ A processor whatever ran there must have left: online and taking
  threads. One taken off scheduling (SetProcessorSchedulable) has given
  its threads, timed waits and interrupts to the others and only idles,
  as Linux's RCU counts an offline processor quiescent. }
function ProcessorNeedsGrace(Index: LongWord): Boolean;
var
  Processor: PProcessor;
begin
  Processor := ProcessorByIndex(Index);
  Result := (Processor <> nil) and Processor^.IsOnline and not Processor^.SchedulingOffline;
end;

{ RunOnEveryProcessor gives up on a processor it does not reach within
  its yields (it runs the routine on the others): the grace period is
  over only once this thread ran on every processor that needs it, so
  the ones missed are tried again, as synchronize_rcu waits for every
  processor's quiescent state however long it takes. }
procedure WaitForModuleGracePeriod;
var
  Visited: TProcessorSet;
  Index: LongWord;
  Missing: LongInt;
  Attempt: LongInt;
begin
  Visited := EmptyProcessorSet;
  Attempt := 0;
  repeat
    RunOnEveryProcessor(@NoteProcessor, @Visited);
    Missing := -1;
    Index := 0;
    while Index < ProcessorTotal do
    begin
      if ProcessorNeedsGrace(Index) and not ProcessorSetHas(Visited, Index) then
      begin
        Missing := LongInt(Index);
        Break;
      end;
      Inc(Index);
    end;
    if Missing < 0 then
      Exit;
    Inc(Attempt);
    if Attempt = GraceStallAttempts then
    begin
      DebugBeginMessage;
      DebugWriteTag('modules');
      DebugWrite('the grace period waits for processor ');
      DebugWriteDecimal(QWord(Missing));
      DebugWriteLine(': this thread does not get to run there');
      DebugEndMessage;
    end;
    SleepMilliseconds(RunningRetryMilliseconds);
  until False;
end;

type
  PScanWork = ^TScanWork;
  TScanWork = record
    Ranges: ^TModuleRanges;
    Scan: ^TStackScan;
    Current: PThreadControlBlock;
    { Threads found running this pass (kernel threads, user threads). }
    Running: LongInt;
    RunningThreadId: QWord;
    UserRunning: LongInt;
    UserRunningThreadId: QWord;
  end;

function SwitchCount(Thread: PThreadControlBlock): QWord; inline;
begin
  Result := Thread^.VoluntarySwitches + Thread^.InvoluntarySwitches;
end;

{ A return address into the copy is real only where a call is still
  under way: on the thread's chain of frames (every routine keeps one,
  the Makefile's -OoNOSTACKFRAME), or as the interrupted address of an
  interrupt frame (amd64: the word above is the kernel's code selector).
  Elsewhere in a live frame it is a value left from an earlier call (an
  uninitialized slot), which keeps nothing. }
function OnFrameChain(Thread: PThreadControlBlock; Value: QWord): Boolean;
var
  ProgramCounter: QWord;
  Frame: QWord;
  Next: QWord;
  Depth: LongInt;
begin
  Result := False;
  ArchSwitchFramePointers(Thread^.SavedStackPointer, ProgramCounter, Frame);
  if ProgramCounter = Value then
    Exit(True);
  Depth := 0;
  { Only frames in the live part of the stack: a frame pointer below the
    saved stack pointer is left from a call that returned. }
  while (Depth < MaximumFrames) and ((Frame and 7) = 0) and (Frame >= Thread^.SavedStackPointer) and
        (Frame >= Thread^.StackBase) and (Frame + 16 <= Thread^.StackTop) do
  begin
    if PQWord(Frame + 8)^ = Value then
      Exit(True);
    Next := PQWord(Frame)^;
    if Next <= Frame then
      Exit;
    Frame := Next;
    Inc(Depth);
  end;
end;

function IsInterruptedAddress(Thread: PThreadControlBlock; Address: QWord): Boolean;
begin
{$ifdef CPUX86_64}
  Result := (Address + 24 <= Thread^.StackTop) and (PQWord(Address + 8)^ = KernelCodeSelector) and
    ((PQWord(Address + 16)^ and RflagsReservedBit) <> 0) and (PQWord(Address + 16)^ < RflagsLimit);
{$else}
  { The exception frame is not told apart here: every such value counts. }
  Result := True;
{$endif}
end;

{$ifdef CPUX86_64}
const
  MaximumInterruptedStacks = 16;

type
  { The stack pointers of the contexts interrupted on a thread's stack
    (each interrupt frame's saved RSP). }
  TInterruptedStacks = record
    Pointers: array[0..MaximumInterruptedStacks - 1] of QWord;
    Count: LongInt;
  end;

procedure FindInterruptedStacks(Thread: PThreadControlBlock; out Stacks: TInterruptedStacks);
var
  Address: QWord;
begin
  Stacks.Count := 0;
  Address := Thread^.SavedStackPointer and not QWord(7);
  while (Address + 40 <= Thread^.StackTop) and (Stacks.Count < MaximumInterruptedStacks) do
  begin
    if IsInterruptedAddress(Thread, Address) then
    begin
      { RIP, CS, RFLAGS, RSP, SS: the interrupted RSP. }
      Stacks.Pointers[Stacks.Count] := PQWord(Address + 24)^;
      Inc(Stacks.Count);
    end;
    Inc(Address, 8);
  end;
end;

{ A return address at the top of an interrupted context's stack is a
  call under way that the frame chain does not show: the context was
  interrupted at a routine's first instruction (before it pushed RBP:
  its return address at [RSP]), after that push (at [RSP + 8]), or after
  its LEAVE before its RET (at [RSP]). RBP then still names the caller's
  frame, whose own return address is the one the chain shows. }
function AtInterruptedStackTop(constref Stacks: TInterruptedStacks; Address: QWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Stacks.Count - 1 do
    if (Address = Stacks.Pointers[Index]) or (Address = Stacks.Pointers[Index] + 8) then
      Exit(True);
  Result := False;
end;
{$endif}

{ A value of the thread's that keeps the copy, False if none. }
function ReadThread(Thread: PThreadControlBlock; constref Ranges: TModuleRanges; out Value: QWord;
  out Kind: TModuleReferenceKind): Boolean;
var
  Address: QWord;
  Index: QWord;
{$ifdef CPUX86_64}
  Interrupted: TInterruptedStacks;
{$endif}
begin
  Result := False;
  Value := 0;
  Kind := ModuleReferenceNone;
  Index := 0;
  while (Index < Thread^.KernelCalls.Depth) and (Index < KernelCallStackDepth) do
  begin
    Kind := ClassifyModuleReference(Ranges, Thread^.KernelCalls.Entries[Index].ReturnAddress);
    if StackValueKeepsModule(Kind) then
    begin
      Value := Thread^.KernelCalls.Entries[Index].ReturnAddress;
      Exit(True);
    end;
    Inc(Index);
  end;
  if (Thread^.StackBase = 0) or (Thread^.SavedStackPointer < Thread^.StackBase) or
     (Thread^.SavedStackPointer >= Thread^.StackTop) then
    Exit;
{$ifdef CPUX86_64}
  FindInterruptedStacks(Thread, Interrupted);
{$endif}
  Address := Thread^.SavedStackPointer and not QWord(7);
  while Address + 8 <= Thread^.StackTop do
  begin
    Kind := ClassifyModuleReference(Ranges, PQWord(Address)^);
    if StackValueKeepsModule(Kind) and
       ((Kind <> ModuleReferenceCode) or OnFrameChain(Thread, PQWord(Address)^) or
        IsInterruptedAddress(Thread, Address)
{$ifdef CPUX86_64}
        or AtInterruptedStackTop(Interrupted, Address)
{$endif}
       ) then
    begin
      Value := PQWord(Address)^;
      Exit(True);
    end;
    Inc(Address, 8);
  end;
  Kind := ModuleReferenceNone;
end;

{ A processor's idle thread runs only the kernel's idle loop (and is
  running whenever its processor is idle). }
function IsIdleThread(Block: PThreadControlBlock): Boolean;
var
  Index: LongWord;
  Processor: PProcessor;
begin
  Index := 0;
  while Index < ProcessorTotal do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and (Processor^.IdleThread = Block) then
      Exit(True);
    Inc(Index);
  end;
  Result := False;
end;

procedure NoteRunning(Work: PScanWork; Thread: PThread);
begin
  if Thread^.IsUserThread then
  begin
    Inc(Work^.UserRunning);
    Work^.UserRunningThreadId := Thread^.ControlBlock.ThreadId;
  end
  else
  begin
    Inc(Work^.Running);
    Work^.RunningThreadId := Thread^.ControlBlock.ThreadId;
  end;
end;

procedure VisitThread(Thread: PThread; Context: Pointer);
var
  Work: PScanWork;
  Block: PThreadControlBlock;
  Before: QWord;
  Value: QWord;
  Kind: TModuleReferenceKind;
  Hit: Boolean;
begin
  Work := PScanWork(Context);
  Block := @Thread^.ControlBlock;
  { An ended thread never runs again (what its stack still holds is
    left from before it ended). }
  if (Block = Work^.Current) or Work^.Scan^.Found or IsIdleThread(Block) or
     (Block^.State = ThreadStateTerminated) then
    Exit;
  Inc(Work^.Scan^.Threads);
  Before := SwitchCount(Block);
  if Block^.State = ThreadStateRunning then
  begin
    NoteRunning(Work, Thread);
    Exit;
  end;
  Hit := ReadThread(Block, Work^.Ranges^, Value, Kind);
  { It ran meanwhile: what was read may be torn. }
  if (SwitchCount(Block) <> Before) or (Block^.State = ThreadStateRunning) then
  begin
    NoteRunning(Work, Thread);
    Exit;
  end;
  if Hit then
  begin
    Work^.Scan^.Found := True;
    Work^.Scan^.ThreadId := Block^.ThreadId;
    CopyMemory(@Work^.Scan^.ThreadName[0], @Block^.Name[0], SizeOf(Work^.Scan^.ThreadName) - 1);
    Work^.Scan^.ThreadName[High(Work^.Scan^.ThreadName)] := #0;
    Work^.Scan^.Value := Value;
    Work^.Scan^.Kind := Kind;
  end;
end;

procedure VisitProcess(Process: PProcess; Context: Pointer);
begin
  if Process <> SystemProcess then
    VisitProcessThreads(Process, @VisitThread, Context);
end;

procedure ScanOnce(var Work: TScanWork);
begin
  Work.Running := 0;
  Work.UserRunning := 0;
  Work.Scan^.Threads := 0;
  VisitProcessThreads(SystemProcess, @VisitThread, @Work);
  LockProcessRegistryShared;
  VisitRunningProcessesLocked(@VisitProcess, @Work);
  UnlockProcessRegistry;
end;

function ScanStacksForModule(constref Ranges: TModuleRanges; out Scan: TStackScan;
  WaitForUserThreads: Boolean): Boolean;
var
  Work: TScanWork;
  Attempt: LongInt;
begin
  ZeroMemory(@Scan, SizeOf(Scan));
  ZeroMemory(@Work, SizeOf(Work));
  Work.Ranges := @Ranges;
  Work.Scan := @Scan;
  Work.Current := CurrentThread;
  Attempt := 0;
  repeat
    ScanOnce(Work);
    if Scan.Found or ((Work.Running = 0) and ((Work.UserRunning = 0) or
       (not WaitForUserThreads and (Attempt >= UserRunningRetries)))) then
      Break;
    { A thread running elsewhere: its turn to sleep or be switched out
      comes soon unless it spins (a user program's loop is not in a
      module; a kernel thread spinning is a hang the watch reports). }
    SleepMilliseconds(RunningRetryMilliseconds);
    Inc(Attempt);
  until Attempt >= RunningRetries;
  Scan.StillRunning := Work.Running;
  Scan.RunningThreadId := Work.RunningThreadId;
  Result := not Scan.Found and (Work.Running = 0);
  if WaitForUserThreads and (Work.UserRunning > 0) then
  begin
    Inc(Scan.StillRunning, Work.UserRunning);
    Scan.RunningThreadId := Work.UserRunningThreadId;
    Result := False;
  end;
end;

end.
