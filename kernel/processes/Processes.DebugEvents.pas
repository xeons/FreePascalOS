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
  Debug events: what the threads of a debugged process tell its
  debugger, and how they are held for it.

  A thread with something to report - its start, a library loaded, a
  breakpoint, a single step, a processor exception, a requested break,
  its program's own debug output, its end - reports it itself, at a
  point where its user registers are saved and stable: it waits until
  no other thread of its process is reporting (one event of a process's
  threads is pending at a time), holds the process, queues the event on
  the port (Processes.DebugPorts) and waits for the debugger's answer.
  Holding the process alerts its other threads, which wait at their
  next safe point (HoldThreadForDebugger: a system call or interrupt on
  its way back to the program) until nothing holds it any more; a system
  call they were waiting in runs again afterwards, as after a stop. So
  while an event is pending the debugger sees every thread still, reads
  and changes their registers (each held thread's user frame,
  TThreadDebugState.UserFrame or its system call frame) and memory.

  A thread's start is reported before it runs any code: its first entry
  into user mode is made from a frame the debugger can change. The first
  thread of a process started under a debugger reports the process
  start and then each library already loaded; libraries loaded later
  are reported by the thread that loaded them. The process's end is
  queued by its last thread with nobody waiting, and the process leaves
  the port.

  A process being ended does not wait for its debugger: its threads give
  up waiting for answers and holds, so a debugger that ends its debuggee
  (or goes away) never leaves it stuck.
}
unit Processes.DebugEvents;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame,
  Processes.Process;

{ Installs the debug trap handler (Kernel.Arch.Exceptions). }
procedure InitializeDebugEvents;

{ The safe point: if the current process is held for its debugger (or a
  break was asked for), waits until it is let go. Frame is the thread's
  user frame (nil in a system call, whose frame is known). PassiveLevel,
  interrupts enabled. }
procedure HoldThreadForDebugger(Frame: PTrapFrame);
{ Cheap tests: should the current thread come to HoldThreadForDebugger
  (on the interrupt return path), and was a system call cut short to
  hold it (so it is made again)? }
function CurrentThreadMayBeHeld: Boolean;
function CurrentThreadHoldIsPending: Boolean;
{ Is the current process held for its debugger now (or a break asked
  for), so a thread let go from a suspension must wait again? }
function CurrentDebugHoldIsDue: Boolean;

{ A debugged thread's first entry into user mode: reports its start (or
  the process's, with its libraries, for the first thread) and gives
  the registers it starts with, maybe changed by the debugger. False if
  the process has no debugger. }
function ReportThreadStart(EntryPoint, StackPointer, Argument: QWord; out Context: TAbiContext): Boolean;
{ The current thread ends (not the last one, the process not ending). }
procedure ReportThreadExit(ExitCode: LongInt);
{ The last thread of Process ends it: the debugger hears of the end and
  the process leaves the port. }
procedure ReportProcessExit(Process: PProcess; ExitCode: LongInt);
{ The current thread loaded libraries: those from module FirstIndex on. }
procedure ReportModulesLoaded(FirstIndex: Integer);
{ The module count of Process now (its lock taken). }
function ModuleCountOf(Process: PProcess): Integer;
{ Fills Event's Address, Size, LoadBias, EntryPoint and Path with module
  Index of Process (its lock taken); False if there is no such module. }
function DescribeProcessModule(Process: PProcess; Index: Integer; var Event: TAbiDebugEvent): Boolean;

{ A processor exception of the current thread, before the program's
  dispatcher sees it (FirstChance) or when nothing would take it: True
  if the debugger handled it (the thread goes on with Frame, maybe
  changed). Called with interrupts disabled; returns with them
  disabled. }
function ReportException(Frame: PTrapFrame; FaultAddress: QWord; FirstChance: Boolean): Boolean;
{ At the end of a system call whose instruction was single stepped (the
  trace flag set): the step ends there. }
procedure ReportSystemCallStep(Frame: PTrapFrame);

{ CallWriteDebugOutput. }
function PerformWriteDebugOutput(TextAddress, Length: QWord): Int64;

{ The thread's user registers while it is held, or in a system call;
  nil while it runs its program. }
function UserFrameOfThread(Thread: Pointer): PTrapFrame;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.Arch.Exceptions,
  Kernel.Threads,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.PriorityLevel,
  Objects.Manager,
  Processes.Thread,
  Processes.Paths,
  Processes.ImageLoader,
  Processes.DebugPorts,
  Processes.ThreadControl,
  Processes.Arch.DebugContext,
  Processes.Arch.UserContext;

type
  TDebugAnswer = (AnswerNoDebugger, AnswerHandled, AnswerNotHandled);

function UserFrameOfThread(Thread: Pointer): PTrapFrame;
begin
  Result := PTrapFrame(PThread(Thread)^.Debug.UserFrame);
  if Result = nil then
    Result := PTrapFrame(PThread(Thread)^.SystemCallFrame);
end;

{ The thread must not wait for its debugger: its process is being ended
  (or it is asked to end, unless it is reporting its own end). }
function MustNotWait(Thread: PThread; ReportingExit: Boolean): Boolean;
begin
  Result := Thread^.Process^.TerminationRequested or (Thread^.ExitRequested and not ReportingExit);
end;

{ --- One reporter at a time ------------------------------------------- }

function EnterReporting(Process: PProcess; Thread: PThread; ReportingExit: Boolean): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  repeat
    PreviousLevel := AcquireDebugLock;
    if not Process^.Debug.ReporterBusy then
    begin
      Process^.Debug.ReporterBusy := True;
      ReleaseDebugLock(PreviousLevel);
      Exit(True);
    end;
    ResetEvent(Process^.Debug.ReporterFreeEvent);
    ReleaseDebugLock(PreviousLevel);
    { Held meanwhile: its registers do not change while it waits. }
    Thread^.Debug.IsHeld := True;
    ClearCurrentThreadAlert;
    if MustNotWait(Thread, ReportingExit) then
    begin
      Thread^.Debug.IsHeld := False;
      Exit(False);
    end;
    WaitForEventWithOptions(Process^.Debug.ReporterFreeEvent, InfiniteTimeout, True);
    Thread^.Debug.IsHeld := False;
  until False;
end;

procedure LeaveReporting(Process: PProcess);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  Process^.Debug.ReporterBusy := False;
  SignalEvent(Process^.Debug.ReporterFreeEvent);
  ReleaseDebugLock(PreviousLevel);
end;

{ --- Reporting ---------------------------------------------------------- }

{ Reports Entry (made for the current thread, which owns it and frees
  it) and waits for the answer, the process held meanwhile. Frame: the
  thread's user registers (nil in a system call). }
function ReportEvent(Entry: PDebugEventEntry; Frame: PTrapFrame): TDebugAnswer;
var
  Process: PProcess;
  Thread: PThread;
  Port: PDebugPort;
  SavedFrame: Pointer;
  ReportingExit: Boolean;
begin
  Process := CurrentProcess;
  Thread := CurrentThreadObject;
  Port := ReferenceProcessDebugPort(Process);
  if Port = nil then
  begin
    FreeEventEntry(Entry);
    Exit(AnswerNoDebugger);
  end;
  ReportingExit := Entry^.Event.Kind = DebugEventThreadExited;
  SavedFrame := Thread^.Debug.UserFrame;
  if Frame <> nil then
    Thread^.Debug.UserFrame := Frame;

  if not EnterReporting(Process, Thread, ReportingExit) then
  begin
    Thread^.Debug.UserFrame := SavedFrame;
    FreeEventEntry(Entry);
    DereferenceObject(Port);
    Exit(AnswerNotHandled);
  end;
  Entry^.HasWaiter := True;
  Entry^.HoldsProcess := True;
  HoldProcess(Process);
  Thread^.Debug.IsHeld := True;
  if QueueEventEntry(Port, Entry) then
  begin
    while not Entry^.Continued and not MustNotWait(Thread, ReportingExit) do
    begin
      { Holding the process alerted this thread too; forget that, so the
        wait blocks. An end request sets its flag before it alerts. }
      ClearCurrentThreadAlert;
      if not Entry^.Continued and not MustNotWait(Thread, ReportingExit) then
        WaitForEventWithOptions(Entry^.Answered, InfiniteTimeout, True);
    end;
    if not WithdrawEventEntry(Entry) then
      Result := AnswerNotHandled
    else if Entry^.Disposition = DebugContinueHandled then
      Result := AnswerHandled
    else
      Result := AnswerNotHandled;
  end
  else
    Result := AnswerNoDebugger;
  Thread^.Debug.IsHeld := False;
  { AlertedForHold stays: a hold's alert that came after the last wait
    above is still pending, and its reason with it (ForgetHoldAlert). }
  ReleaseProcess(Process);
  LeaveReporting(Process);
  Thread^.Debug.UserFrame := SavedFrame;
  FreeEventEntry(Entry);
  DereferenceObject(Port);
end;

{ An entry for the current thread, nil if memory ran out. }
function NewOwnEntry(Kind: LongWord): PDebugEventEntry;
begin
  Result := NewEventEntry(CurrentProcess, Kind, CurrentThreadObject^.ControlBlock.ThreadId);
end;

{ --- Holding at safe points ---------------------------------------------- }

{ Gives up the alert that brought the thread here for a hold, unless
  something else it must act on alerted it too. The reason and the alert
  go together, under the debug lock as they are given
  (Processes.DebugPorts.AlertForHold): an alert left pending with its
  reason forgotten would cut short the system call made again, and
  ErrorInterrupted would reach the program. Elsewhere the alert alone
  is cleared before a wait; the reason left set costs a look here. }
procedure ForgetHoldAlert(Thread: PThread);
var
  Process: PProcess;
  PreviousLevel: TPriorityLevel;
begin
  if not Thread^.Debug.AlertedForHold then
    Exit;
  Process := Thread^.Process;
  PreviousLevel := AcquireDebugLock;
  Thread^.Debug.AlertedForHold := False;
  if not Process^.TerminationRequested and not Process^.StopRequested and (Thread^.SuspendCount = 0) and
     not Thread^.ExitRequested and not Thread^.Posix.AlertedForSignal then
    ClearCurrentThreadAlert;
  ReleaseDebugLock(PreviousLevel);
end;

function CurrentThreadMayBeHeld: Boolean;
var
  Thread: PThread;
  Process: PProcess;
begin
  Thread := CurrentThreadObject;
  if (Thread = nil) or not Thread^.IsUserThread then
    Exit(False);
  Process := Thread^.Process;
  Result := Thread^.Debug.AlertedForHold or (Process^.Debug.HoldCount > 0) or Process^.Debug.BreakRequested;
end;

function CurrentDebugHoldIsDue: Boolean;
var
  Thread: PThread;
  Process: PProcess;
begin
  Thread := CurrentThreadObject;
  if (Thread = nil) or not Thread^.IsUserThread then
    Exit(False);
  Process := Thread^.Process;
  Result := ((Process^.Debug.HoldCount > 0) or Process^.Debug.BreakRequested) and not MustNotWait(Thread, False);
end;

function CurrentThreadHoldIsPending: Boolean;
var
  Thread: PThread;
begin
  Thread := CurrentThreadObject;
  Result := (Thread <> nil) and Thread^.IsUserThread and Thread^.Debug.AlertedForHold and
    not Thread^.Process^.TerminationRequested;
end;

{ CallBreakProcess asked for a break: True if this thread takes it. }
function TakeBreakRequest(Process: PProcess): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  Result := Process^.Debug.BreakRequested;
  Process^.Debug.BreakRequested := False;
  ReleaseDebugLock(PreviousLevel);
end;

procedure HoldThreadForDebugger(Frame: PTrapFrame);
var
  Thread: PThread;
  Process: PProcess;
  SavedFrame: Pointer;
  Entry: PDebugEventEntry;
  Registers: PTrapFrame;
begin
  Thread := CurrentThreadObject;
  if (Thread = nil) or not Thread^.IsUserThread then
    Exit;
  Process := Thread^.Process;
  ForgetHoldAlert(Thread);
  if (Process^.Debug.HoldCount = 0) and not Process^.Debug.BreakRequested then
    Exit;
  SavedFrame := Thread^.Debug.UserFrame;
  if Frame <> nil then
    Thread^.Debug.UserFrame := Frame;

  if Process^.Debug.BreakRequested and TakeBreakRequest(Process) then
  begin
    Entry := NewOwnEntry(DebugEventBreakRequested);
    Registers := UserFrameOfThread(Thread);
    if Entry <> nil then
    begin
      if Registers <> nil then
        Entry^.Event.Address := TrapFrameInstructionPointer(Registers);
      ReportEvent(Entry, nil);
    end;
  end;

  while (Process^.Debug.HoldCount > 0) and not MustNotWait(Thread, False) do
  begin
    Thread^.Debug.IsHeld := True;
    ClearCurrentThreadAlert;
    if (Process^.Debug.HoldCount > 0) and not MustNotWait(Thread, False) then
      WaitForEventWithOptions(Process^.Debug.ReleasedEvent, InfiniteTimeout, True);
  end;
  Thread^.Debug.IsHeld := False;
  { AlertedForHold stays, as in ReportEvent. }
  Thread^.Debug.UserFrame := SavedFrame;
end;

{ --- Starts, ends and libraries ------------------------------------------ }

function ModuleCountOf(Process: PProcess): Integer;
var
  List: PModuleList;
begin
  AcquireMutex(Process^.Lock);
  List := PModuleList(Process^.Modules);
  if List = nil then
    Result := 0
  else
    Result := List^.Count;
  ReleaseMutex(Process^.Lock);
end;

function DescribeProcessModule(Process: PProcess; Index: Integer; var Event: TAbiDebugEvent): Boolean;
var
  List: PModuleList;
  Module: PLoadedModule;
begin
  Result := False;
  AcquireMutex(Process^.Lock);
  List := PModuleList(Process^.Modules);
  if (List <> nil) and (Index >= 0) and (Index < List^.Count) then
  begin
    Module := List^.Modules[Index];
    Event.Address := Module^.ImageStart;
    Event.Size := Module^.Limit - Module^.ImageStart;
    Event.LoadBias := Module^.Base;
    Event.EntryPoint := Module^.EntryPoint;
    if ProcessViewOfKernelPath(Process, @Module^.KernelPath[0], @Event.Path[0], AbiDebugPathCapacity) <> ErrorNone then
      CopyText(@Event.Path[0], @Module^.Name[0], AbiDebugPathCapacity);
    Result := True;
  end;
  ReleaseMutex(Process^.Lock);
end;

procedure ReportModuleRange(FirstIndex, Count: Integer; Frame: PTrapFrame);
var
  Index: Integer;
  Entry: PDebugEventEntry;
begin
  for Index := FirstIndex to Count - 1 do
  begin
    Entry := NewOwnEntry(DebugEventModuleLoaded);
    if Entry = nil then
      Exit;
    if not DescribeProcessModule(CurrentProcess, Index, Entry^.Event) then
    begin
      FreeEventEntry(Entry);
      Exit;
    end;
    if ReportEvent(Entry, Frame) = AnswerNoDebugger then
      Exit;
  end;
end;

function ReportThreadStart(EntryPoint, StackPointer, Argument: QWord; out Context: TAbiContext): Boolean;
var
  Process: PProcess;
  Thread: PThread;
  Frame: TTrapFrame;
  Entry: PDebugEventEntry;
  FirstOfProcess: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Process := CurrentProcess;
  Thread := CurrentThreadObject;
  if not ProcessIsDebugged(Process) or Thread^.Debug.StartReported then
    Exit(False);
  Thread^.Debug.StartReported := True;
  PreviousLevel := AcquireDebugLock;
  FirstOfProcess := not Process^.Debug.StartReported;
  Process^.Debug.StartReported := True;
  ReleaseDebugLock(PreviousLevel);

  PrepareInitialUserFrame(@Frame, EntryPoint, StackPointer, Argument);
  if FirstOfProcess then
  begin
    Entry := NewOwnEntry(DebugEventProcessStarted);
    if (Entry <> nil) and not DescribeProcessModule(Process, 0, Entry^.Event) then
      Entry^.Event.EntryPoint := EntryPoint;
  end
  else
  begin
    Entry := NewOwnEntry(DebugEventThreadStarted);
    if Entry <> nil then
      Entry^.Event.Address := EntryPoint;
  end;
  if Entry = nil then
    Exit(False);
  Result := ReportEvent(Entry, @Frame) <> AnswerNoDebugger;
  if Result and FirstOfProcess then
    ReportModuleRange(1, ModuleCountOf(Process), @Frame);
  { The last answer may have come while another event holds the process
    (or a break was asked for), and the debugger may have suspended the
    thread: it waits here too. }
  repeat
    HoldThreadForDebugger(@Frame);
    Thread^.Debug.UserFrame := @Frame;
    HoldCurrentThreadIfAsked;
    Thread^.Debug.UserFrame := nil;
  until not CurrentDebugHoldIsDue;
  CaptureUserContext(@Frame, Context);
  Result := True;
end;

procedure ReportThreadExit(ExitCode: LongInt);
var
  Entry: PDebugEventEntry;
begin
  if not ProcessIsDebugged(CurrentProcess) then
    Exit;
  Entry := NewOwnEntry(DebugEventThreadExited);
  if Entry = nil then
    Exit;
  Entry^.Event.ExitCode := ExitCode;
  ReportEvent(Entry, nil);
end;

procedure ReportProcessExit(Process: PProcess; ExitCode: LongInt);
var
  Port: PDebugPort;
  Entry: PDebugEventEntry;
begin
  Port := ReferenceProcessDebugPort(Process);
  if Port = nil then
    Exit;
  Entry := NewEventEntry(Process, DebugEventProcessExited, CurrentThreadObject^.ControlBlock.ThreadId);
  if Entry <> nil then
  begin
    Entry^.Event.ExitCode := ExitCode;
    if not QueueEventEntry(Port, Entry) then
      FreeEventEntry(Entry);
  end;
  DetachProcess(Process, Port);
  DereferenceObject(Port);
end;

procedure ReportModulesLoaded(FirstIndex: Integer);
begin
  if ProcessIsDebugged(CurrentProcess) then
    ReportModuleRange(FirstIndex, ModuleCountOf(CurrentProcess), nil);
end;

{ --- Traps and exceptions ------------------------------------------------ }

{ Kernel.Arch.Exceptions' debug trap handler. }
function HandleDebugTrap(Frame: PTrapFrame): Boolean;
var
  Thread: PThread;
  Kind: TDebugTrapKind;
  Address: QWord;
  Status: QWord;
  Entry: PDebugEventEntry;
begin
  Thread := CurrentThreadObject;
  if (Thread = nil) or not Thread^.IsUserThread then
    Exit(False);
  Kind := ClassifyDebugTrap(@Thread^.ControlBlock, Frame, Address, Status);
  if Kind = DebugTrapNone then
    Exit(False);
  if Kind = DebugTrapSingleStep then
    ClearSingleStep(Frame);
  if not ProcessIsDebugged(Thread^.Process) then
  begin
    { A step or watchpoint left over from a debugger that went away goes
      unnoticed; a breakpoint instruction is treated as without one. }
    Exit(Kind = DebugTrapSingleStep);
  end;
  EnableInterrupts;
  if Kind = DebugTrapBreakpoint then
    Entry := NewOwnEntry(DebugEventBreakpoint)
  else
    Entry := NewOwnEntry(DebugEventSingleStep);
  if Entry = nil then
    Result := Kind = DebugTrapSingleStep
  else
  begin
    Entry^.Event.Address := Address;
    Entry^.Event.DebugStatus := Status;
    Result := (ReportEvent(Entry, Frame) <> AnswerNoDebugger) or (Kind = DebugTrapSingleStep);
  end;
  DisableInterrupts;
end;

function ReportException(Frame: PTrapFrame; FaultAddress: QWord; FirstChance: Boolean): Boolean;
var
  Entry: PDebugEventEntry;
  Code: LongWord;
begin
  if not ProcessIsDebugged(CurrentProcess) then
    Exit(False);
  EnableInterrupts;
  Entry := NewOwnEntry(DebugEventException);
  Result := False;
  if Entry <> nil then
  begin
    Code := ExceptionCodeOfFrame(Frame);
    if Code <> 0 then
      Code := RefineExceptionCode(Frame, Code);
    Entry^.Event.ExceptionCode := Code;
    Entry^.Event.Address := TrapFrameInstructionPointer(Frame);
    if FrameIsPageFault(Frame) then
    begin
      Entry^.Event.ExceptionAccess := PageFaultAccessKind(Frame);
      Entry^.Event.FaultAddress := FaultAddress;
    end;
    if FirstChance then
      Entry^.Event.Flags := DebugEventFirstChance;
    Result := ReportEvent(Entry, Frame) = AnswerHandled;
  end;
  DisableInterrupts;
end;

procedure ReportSystemCallStep(Frame: PTrapFrame);
var
  Entry: PDebugEventEntry;
begin
  if not FrameIsSingleStepping(Frame) or not ProcessIsDebugged(CurrentProcess) then
    Exit;
  ClearSingleStep(Frame);
  Entry := NewOwnEntry(DebugEventSingleStep);
  if Entry = nil then
    Exit;
  Entry^.Event.Address := TrapFrameInstructionPointer(Frame);
  ReportEvent(Entry, Frame);
end;

function PerformWriteDebugOutput(TextAddress, Length: QWord): Int64;
var
  Entry: PDebugEventEntry;
begin
  if not ProcessIsDebugged(CurrentProcess) then
    Exit(-Int64(ErrorNotFound));
  Entry := NewOwnEntry(DebugEventOutput);
  if Entry = nil then
    Exit(-Int64(ErrorOutOfMemory));
  Entry^.Event.Address := TextAddress;
  Entry^.Event.Size := Length;
  if ReportEvent(Entry, nil) = AnswerNoDebugger then
    Result := -Int64(ErrorNotFound)
  else
    Result := 0;
end;

procedure InitializeDebugEvents;
begin
  SetUserDebugTrapHandler(@HandleDebugTrap);
end;

end.
