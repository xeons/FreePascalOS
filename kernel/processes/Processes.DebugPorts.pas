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
  Debug ports: where the processes a debugger controls report to it.

  A debug port is an object (handles of HandleKindDebugPort). Processes
  are attached to it - at their start (ProcessUnderDebugger) or later
  (CallAttachDebugPort) - and each holds a reference to it while
  attached; the port lists them. What happens to an attached process
  becomes a debug event entry in the port's queue, in order, which the
  debugger takes (CallWaitForDebugEvent) and continues
  (CallContinueDebugEvent).

  An entry most often has a thread of the process waiting for its answer
  (Processes.DebugEvents); one made up by an attach, and the process's
  end, have none. Every entry but the end holds the process: while one
  is pending its threads wait at their safe points, so the debugger sees
  them all still. Continuing the entry lets the process go once nothing
  else holds it.

  When the port's last handle closes, its processes are let go
  (detached), or ended if the port was made with DebugPortEndOnClose;
  that breaks the references between port and processes, and the port
  goes when its last reference does.

  One spin lock, the debug lock, guards every port's queue and process
  list, the processes' Debug.Port, their hold counts and the entries,
  and the threads' AlertedForHold with the alert it goes with. The
  thread list lock and the dispatcher lock are taken after it.
}
unit Processes.DebugPorts;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Runtime.LinkedList,
  Kernel.Events,
  Kernel.PriorityLevel,
  Objects.Manager,
  Processes.Process,
  Processes.Thread;

type
  PDebugEventEntry = ^TDebugEventEntry;
  TDebugEventEntry = record
    Link: TListEntry;
    { The process it is about (referenced). }
    Process: PProcess;
    Event: TAbiDebugEvent;
    { Given to the debugger, and answered. }
    Taken: Boolean;
    Continued: Boolean;
    Disposition: LongWord;
    { A thread waits for the answer (Answered) and frees the entry;
      otherwise it is freed when continued. }
    HasWaiter: Boolean;
    Answered: TEvent;
    { It counts in the process's HoldCount while pending. }
    HoldsProcess: Boolean;
  end;

  PDebugPort = ^TDebugPort;
  TDebugPort = record
    Flags: LongWord;
    { Entries in the order they came (TDebugEventEntry.Link). }
    Entries: TListEntry;
    { Signaled while an entry waits to be taken. }
    EventsWaiting: TEvent;
    { The attached processes (TProcess.Debug.PortLink). }
    Processes: TListEntry;
    { Its last handle closed: nothing attaches any more. }
    IsClosed: Boolean;
  end;

var
  DebugPortObjectType: TObjectType;

procedure InitializeDebugPorts;
function CreateDebugPort(Flags: LongWord): PDebugPort;

function AcquireDebugLock: TPriorityLevel;
procedure ReleaseDebugLock(PreviousLevel: TPriorityLevel);

{ A quick look, without the lock. }
function ProcessIsDebugged(Process: PProcess): Boolean;
{ The port Process is attached to, referenced; nil for none. }
function ReferenceProcessDebugPort(Process: PProcess): PDebugPort;
{ The attached process with this id, referenced; nil if Port has none. }
function ReferenceAttachedProcess(Port: PDebugPort; ProcessId: QWord): PProcess;
{ The thread with this id of a process attached to Port, referenced
  (and its process, not referenced); nil if there is none. }
function ReferenceAttachedThread(Port: PDebugPort; ThreadId: QWord; out Process: PProcess): PThread;

{ Attaches Process to Port: ErrorBusy if it has a port, ErrorNotFound if
  Port is closed or the process ended. }
function AttachProcess(Port: PDebugPort; Process: PProcess): LongInt;
{ Lets Process go: its pending entries are answered (exceptions not
  handled) or dropped, and its reference to the port goes. Nothing if
  it is not attached to Port (nil: to any port). }
procedure DetachProcess(Process: PProcess; Port: PDebugPort);

{ Holding: each pending entry holds its process once. HoldProcess
  alerts the threads, so they come to their safe points. }
procedure HoldProcess(Process: PProcess);
procedure ReleaseProcess(Process: PProcess);
{ Alerts the threads of Process to come to their safe points (a break
  was asked for). }
procedure AlertThreadsForHold(Process: PProcess);

{ A new entry for Process (referenced) with the event's kind, process
  and thread filled in; nil if memory ran out. }
function NewEventEntry(Process: PProcess; Kind: LongWord; ThreadId: QWord): PDebugEventEntry;
procedure FreeEventEntry(Entry: PDebugEventEntry);
{ Puts Entry at the end of the queue of the port Process is attached to,
  if it is still Port; False otherwise (the entry is not queued). An
  entry that holds the process must have held it already. }
function QueueEventEntry(Port: PDebugPort; Entry: PDebugEventEntry): Boolean;
{ Takes Entry off its port's queue if it was not continued (its waiter
  gave up); True if it had been continued. }
function WithdrawEventEntry(Entry: PDebugEventEntry): Boolean;

{ CallWaitForDebugEvent: Event is the next entry's event. ErrorNone,
  ErrorTimedOut or ErrorInterrupted. }
function TakeDebugEvent(Port: PDebugPort; TimeoutMilliseconds: QWord; out Event: TAbiDebugEvent): LongInt;
{ CallContinueDebugEvent. ErrorNone, or ErrorNotFound if no taken entry
  of that thread waits. }
function ContinueDebugEvent(Port: PDebugPort; ThreadId: QWord; Disposition: LongWord): LongInt;

{ The last handle of Port closed. }
procedure CloseDebugPort(Port: PDebugPort);

implementation

uses
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.Threads,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Processes.Termination;

const
  { The status of a process ended because its debugger went away (as by
    SIGKILL). }
  EndedWithDebuggerStatus = 137;

var
  DebugLock: TSpinLock;

function AcquireDebugLock: TPriorityLevel;
begin
  Result := AcquireSpinLock(DebugLock);
end;

procedure ReleaseDebugLock(PreviousLevel: TPriorityLevel);
begin
  ReleaseSpinLock(DebugLock, PreviousLevel);
end;

function EntryOfLink(Link: PListEntry): PDebugEventEntry;
begin
  Result := PDebugEventEntry(ContainingRecord(Link, FieldOffset(PDebugEventEntry(nil)^.Link)));
end;

function ProcessOfPortLink(Link: PListEntry): PProcess;
begin
  Result := PProcess(ContainingRecord(Link, FieldOffset(PProcess(nil)^.Debug.PortLink)));
end;

procedure DeleteDebugPort(ObjectBody: Pointer);
var
  Port: PDebugPort;
  Link: PListEntry;
begin
  Port := PDebugPort(ObjectBody);
  { Normally empty by now (CloseDebugPort); a port that never had a
    handle may still hold made-up entries. }
  repeat
    Link := RemoveHeadEntry(Port^.Entries);
    if Link <> nil then
      FreeEventEntry(EntryOfLink(Link));
  until Link = nil;
end;

procedure InitializeDebugPorts;
begin
  InitializeSpinLock(DebugLock);
  RegisterObjectType(DebugPortObjectType, 'DebugPort', SizeOf(TDebugPort), @DeleteDebugPort);
end;

function CreateDebugPort(Flags: LongWord): PDebugPort;
begin
  Result := PDebugPort(CreateObject(DebugPortObjectType, nil));
  if Result = nil then
    Exit;
  Result^.Flags := Flags;
  InitializeListHead(Result^.Entries);
  InitializeEvent(Result^.EventsWaiting, EventKindNotification, False);
  InitializeListHead(Result^.Processes);
  Result^.IsClosed := False;
end;

function ProcessIsDebugged(Process: PProcess): Boolean;
begin
  Result := (Process <> nil) and (Process^.Debug.Port <> nil);
end;

function ReferenceProcessDebugPort(Process: PProcess): PDebugPort;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := nil;
  if Process^.Debug.Port = nil then
    Exit;
  PreviousLevel := AcquireDebugLock;
  Result := PDebugPort(Process^.Debug.Port);
  if Result <> nil then
    ReferenceObject(Result);
  ReleaseDebugLock(PreviousLevel);
end;

function FindAttachedLocked(Port: PDebugPort; ProcessId: QWord): PProcess;
var
  Link: PListEntry;
begin
  Link := Port^.Processes.Next;
  while Link <> @Port^.Processes do
  begin
    Result := ProcessOfPortLink(Link);
    if Result^.ProcessId = ProcessId then
      Exit;
    Link := Link^.Next;
  end;
  Result := nil;
end;

function ReferenceAttachedProcess(Port: PDebugPort; ProcessId: QWord): PProcess;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  Result := FindAttachedLocked(Port, ProcessId);
  if Result <> nil then
    ReferenceObject(Result);
  ReleaseDebugLock(PreviousLevel);
end;

type
  TThreadSearch = record
    ThreadId: QWord;
    Found: PThread;
  end;
  PThreadSearch = ^TThreadSearch;

procedure MatchThread(Thread: PThread; Context: Pointer);
var
  Search: PThreadSearch;
begin
  Search := PThreadSearch(Context);
  if (Search^.Found = nil) and Thread^.IsUserThread and
     (Thread^.ControlBlock.ThreadId = Search^.ThreadId) then
  begin
    ReferenceObject(Thread);
    Search^.Found := Thread;
  end;
end;

function ReferenceAttachedThread(Port: PDebugPort; ThreadId: QWord; out Process: PProcess): PThread;
var
  PreviousLevel: TPriorityLevel;
  Link: PListEntry;
  Search: TThreadSearch;
begin
  Search.ThreadId := ThreadId;
  Search.Found := nil;
  Process := nil;
  { The thread list lock is a spin lock too, always taken after this
    one. }
  PreviousLevel := AcquireDebugLock;
  Link := Port^.Processes.Next;
  while (Link <> @Port^.Processes) and (Search.Found = nil) do
  begin
    VisitProcessThreads(ProcessOfPortLink(Link), @MatchThread, @Search);
    if Search.Found <> nil then
      Process := ProcessOfPortLink(Link);
    Link := Link^.Next;
  end;
  ReleaseDebugLock(PreviousLevel);
  Result := Search.Found;
end;

{ --- Attaching ---------------------------------------------------------- }

function AttachProcess(Port: PDebugPort; Process: PProcess): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  if Port^.IsClosed or Process^.HasExited then
    Result := ErrorNotFound
  else if Process^.Debug.Port <> nil then
    Result := ErrorBusy
  else
  begin
    ReferenceObject(Port);
    Process^.Debug.Port := Port;
    InsertAtTail(Port^.Processes, @Process^.Debug.PortLink);
    Result := ErrorNone;
  end;
  ReleaseDebugLock(PreviousLevel);
end;

{ The answer a detach gives a pending entry. }
function DetachDisposition(Entry: PDebugEventEntry): LongWord;
begin
  if Entry^.Event.Kind = DebugEventException then
    Result := DebugContinueNotHandled
  else
    Result := DebugContinueHandled;
end;

procedure DetachProcess(Process: PProcess; Port: PDebugPort);
var
  PreviousLevel: TPriorityLevel;
  Link: PListEntry;
  Next: PListEntry;
  Entry: PDebugEventEntry;
  Dropped: TListEntry;
  Attached: PDebugPort;
begin
  InitializeListHead(Dropped);
  PreviousLevel := AcquireDebugLock;
  Attached := PDebugPort(Process^.Debug.Port);
  if (Attached = nil) or ((Port <> nil) and (Attached <> Port)) then
  begin
    ReleaseDebugLock(PreviousLevel);
    Exit;
  end;
  { Its entries: waiters get their answer, the others go. }
  Link := Attached^.Entries.Next;
  while Link <> @Attached^.Entries do
  begin
    Next := Link^.Next;
    Entry := EntryOfLink(Link);
    { Its end stays for the debugger to take: the process leaves the
      port as it ends. }
    if (Entry^.Process = Process) and (Entry^.Event.Kind <> DebugEventProcessExited) then
    begin
      RemoveListEntry(Link);
      Entry^.Continued := True;
      Entry^.Disposition := DetachDisposition(Entry);
      if Entry^.HasWaiter then
        SignalEvent(Entry^.Answered)
      else
        InsertAtTail(Dropped, Link);
    end;
    Link := Next;
  end;
  RemoveListEntry(@Process^.Debug.PortLink);
  InitializeListHead(Process^.Debug.PortLink);
  Process^.Debug.Port := nil;
  Process^.Debug.BreakRequested := False;
  ReleaseDebugLock(PreviousLevel);

  repeat
    Link := RemoveHeadEntry(Dropped);
    if Link <> nil then
    begin
      Entry := EntryOfLink(Link);
      if Entry^.HoldsProcess then
        ReleaseProcess(Process);
      FreeEventEntry(Entry);
    end;
  until Link = nil;
  DereferenceObject(Attached);
end;

{ --- Holding ------------------------------------------------------------- }

{ The debug lock held: a thread forgets the reason and the alert
  together under it too (Processes.DebugEvents.ForgetHoldAlert), so it
  never keeps an alert whose reason it forgot - one that would cut short
  the system call it makes again and reach the program. }
procedure AlertForHold(Thread: PThread; Context: Pointer);
begin
  if not Thread^.IsUserThread then
    Exit;
  Thread^.Debug.AlertedForHold := True;
  AlertThread(@Thread^.ControlBlock);
end;

procedure AlertThreadsForHold(Process: PProcess);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  VisitProcessThreads(Process, @AlertForHold, nil);
  ReleaseDebugLock(PreviousLevel);
end;

procedure HoldProcess(Process: PProcess);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  if Process^.Debug.HoldCount = 0 then
    ResetEvent(Process^.Debug.ReleasedEvent);
  Inc(Process^.Debug.HoldCount);
  VisitProcessThreads(Process, @AlertForHold, nil);
  ReleaseDebugLock(PreviousLevel);
end;

procedure ReleaseProcess(Process: PProcess);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  if Process^.Debug.HoldCount > 0 then
    Dec(Process^.Debug.HoldCount);
  if Process^.Debug.HoldCount = 0 then
    SignalEvent(Process^.Debug.ReleasedEvent);
  ReleaseDebugLock(PreviousLevel);
end;

{ --- Entries ------------------------------------------------------------- }

function NewEventEntry(Process: PProcess; Kind: LongWord; ThreadId: QWord): PDebugEventEntry;
begin
  Result := PDebugEventEntry(AllocateZeroedKernelMemory(SizeOf(TDebugEventEntry)));
  if Result = nil then
    Exit;
  InitializeListHead(Result^.Link);
  ReferenceObject(Process);
  Result^.Process := Process;
  Result^.Event.Kind := Kind;
  Result^.Event.ProcessId := Process^.ProcessId;
  Result^.Event.ThreadId := ThreadId;
  InitializeEvent(Result^.Answered, EventKindNotification, False);
end;

procedure FreeEventEntry(Entry: PDebugEventEntry);
begin
  DereferenceObject(Entry^.Process);
  FreeKernelMemory(Entry);
end;

function QueueEventEntry(Port: PDebugPort; Entry: PDebugEventEntry): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  Result := (Entry^.Process^.Debug.Port = Port) and not Port^.IsClosed;
  if Result then
  begin
    InsertAtTail(Port^.Entries, @Entry^.Link);
    SignalEvent(Port^.EventsWaiting);
  end;
  ReleaseDebugLock(PreviousLevel);
end;

function WithdrawEventEntry(Entry: PDebugEventEntry): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDebugLock;
  Result := Entry^.Continued;
  if not Result then
  begin
    RemoveListEntry(@Entry^.Link);
    InitializeListHead(Entry^.Link);
  end;
  ReleaseDebugLock(PreviousLevel);
end;

{ The first entry not taken yet, nil for none. The debug lock held. }
function FirstUntakenLocked(Port: PDebugPort): PDebugEventEntry;
var
  Link: PListEntry;
begin
  Link := Port^.Entries.Next;
  while Link <> @Port^.Entries do
  begin
    Result := EntryOfLink(Link);
    if not Result^.Taken then
      Exit;
    Link := Link^.Next;
  end;
  Result := nil;
end;

function TakeDebugEvent(Port: PDebugPort; TimeoutMilliseconds: QWord; out Event: TAbiDebugEvent): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Entry: PDebugEventEntry;
begin
  repeat
    PreviousLevel := AcquireDebugLock;
    Entry := FirstUntakenLocked(Port);
    if Entry <> nil then
    begin
      Entry^.Taken := True;
      Event := Entry^.Event;
    end
    else
      ResetEvent(Port^.EventsWaiting);
    ReleaseDebugLock(PreviousLevel);
    if Entry <> nil then
      Exit(ErrorNone);
    case WaitForEventWithOptions(Port^.EventsWaiting, TimeoutMilliseconds, True) of
      WaitSignaled: ;
      WaitTimedOut: Exit(ErrorTimedOut);
    else
      Exit(ErrorInterrupted);
    end;
  until False;
end;

function ContinueDebugEvent(Port: PDebugPort; ThreadId: QWord; Disposition: LongWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Link: PListEntry;
  Entry: PDebugEventEntry;
  Found: PDebugEventEntry;
  FoundHasWaiter: Boolean;
begin
  Found := nil;
  FoundHasWaiter := False;
  PreviousLevel := AcquireDebugLock;
  Link := Port^.Entries.Next;
  while (Link <> @Port^.Entries) and (Found = nil) do
  begin
    Entry := EntryOfLink(Link);
    if Entry^.Taken and not Entry^.Continued and (Entry^.Event.ThreadId = ThreadId) then
      Found := Entry;
    Link := Link^.Next;
  end;
  if Found <> nil then
  begin
    RemoveListEntry(@Found^.Link);
    InitializeListHead(Found^.Link);
    Found^.Continued := True;
    Found^.Disposition := Disposition;
    { An entry with a waiter is the waiter's from here: it may see
      Continued, free the entry and go on before the lock is let go, so
      nothing of it is read after that. }
    FoundHasWaiter := Found^.HasWaiter;
    if FoundHasWaiter then
      SignalEvent(Found^.Answered);
  end;
  ReleaseDebugLock(PreviousLevel);
  if Found = nil then
    Exit(ErrorNotFound);
  if not FoundHasWaiter then
  begin
    if Found^.HoldsProcess then
      ReleaseProcess(Found^.Process);
    FreeEventEntry(Found);
  end;
  Result := ErrorNone;
end;

{ --- Closing ------------------------------------------------------------- }

procedure CloseDebugPort(Port: PDebugPort);
var
  PreviousLevel: TPriorityLevel;
  Process: PProcess;
  EndProcesses: Boolean;
begin
  PreviousLevel := AcquireDebugLock;
  Port^.IsClosed := True;
  ReleaseDebugLock(PreviousLevel);
  EndProcesses := (Port^.Flags and DebugPortEndOnClose) <> 0;
  repeat
    PreviousLevel := AcquireDebugLock;
    Process := nil;
    if not ListIsEmpty(Port^.Processes) then
    begin
      Process := ProcessOfPortLink(Port^.Processes.Next);
      ReferenceObject(Process);
    end;
    ReleaseDebugLock(PreviousLevel);
    if Process <> nil then
    begin
      if EndProcesses then
      begin
        LockProcessRegistry;
        if not Process^.HasExited then
          RequestProcessTerminationLocked(Process, EndedWithDebuggerStatus);
        UnlockProcessRegistry;
      end;
      DetachProcess(Process, Port);
      DereferenceObject(Process);
    end;
  until Process = nil;
end;

end.
