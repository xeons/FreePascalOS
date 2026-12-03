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
  The system calls of debuggers (280-291): debug ports, attaching and
  detaching, taking and continuing events, another process's memory,
  its threads' registers, breaks and suspensions. Holding the port is
  the right to all of it: memory and registers are reached through a
  port the process is attached to, and attaching is checked once
  (MayDebugProcess).
}
unit Processes.DebugCalls;

{$mode objfpc}

interface

uses
  Processes.Process;

{ May Caller debug Target? ErrorNone, ErrorInvalidArgument (itself) or
  ErrorNotPermitted: root may debug any program; otherwise the caller
  must be allowed to control it (its parent, or of its user:
  Processes.Security) and it must not run a program its user may not
  read nor with other ids than its user's. }
function MayDebugProcess(Caller, Target: PProcess): LongInt;
{ The debug port behind Handle of the caller, referenced; nil if Handle
  is not a debug port's. }
function ReferenceDebugPortHandle(Handle: Int64): Pointer;

function PerformCreateDebugPort(Flags: QWord): Int64;
function PerformAttachDebugPort(PortHandle: Int64; ProcessId: QWord): Int64;
function PerformDetachDebugPort(PortHandle: Int64; ProcessId: QWord): Int64;
function PerformWaitForDebugEvent(PortHandle: Int64; EventAddress: QWord; Timeout: Int64): Int64;
function PerformContinueDebugEvent(PortHandle: Int64; ThreadId, Disposition: QWord): Int64;
function PerformReadProcessMemory(PortHandle: Int64; ProcessId, Address, BufferAddress, Length: QWord): Int64;
function PerformWriteProcessMemory(PortHandle: Int64; ProcessId, Address, BufferAddress, Length: QWord): Int64;
function PerformGetThreadContext(PortHandle: Int64; ThreadId, ContextAddress: QWord): Int64;
function PerformSetThreadContext(PortHandle: Int64; ThreadId, ContextAddress: QWord): Int64;
function PerformBreakProcess(PortHandle: Int64; ProcessId: QWord): Int64;
function PerformSuspendDebuggedThread(PortHandle: Int64; ThreadId: QWord): Int64;
function PerformResumeDebuggedThread(PortHandle: Int64; ThreadId: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.Layout,
  Memory.KernelHeap,
  Memory.Arch.PageTables,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.Arch.TrapFrame,
  Objects.Manager,
  Processes.Handles,
  Processes.Thread,
  Processes.AddressSpace,
  Processes.Security,
  Processes.UserAccess,
  Processes.UserProcess,
  Processes.ThreadControl,
  Processes.DebugPorts,
  Processes.DebugEvents,
  Processes.Arch.DebugContext;

const
  { How long a thread may take to come to a point where its registers
    can be read or changed. }
  HeldWaitMilliseconds = 1000;
  { Bytes of another process's memory copied at a time. }
  TransferChunkBytes = PageSize;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function MayDebugProcess(Caller, Target: PProcess): LongInt;
begin
  if Caller = Target then
    Exit(ErrorInvalidArgument);
  if not Target^.IsUserProcess then
    Exit(ErrorNotPermitted);
  if Caller^.IsUserProcess and (Caller^.Credentials.EffectiveUserId = RootUserId) then
    Exit(ErrorNone);
  if Target^.ImageUnreadable or CredentialsAreSecure(Target^.Credentials) then
    Exit(ErrorNotPermitted);
  if not MayControlProcess(Caller, Target) then
    Exit(ErrorNotPermitted);
  Result := ErrorNone;
end;

function ReferenceDebugPortHandle(Handle: Int64): Pointer;
var
  Kind: THandleKind;
  ObjectBody: Pointer;
begin
  Result := nil;
  ObjectBody := ReferenceHandleEntry(CurrentProcess^.Handles, Handle, Kind);
  if ObjectBody = nil then
    Exit;
  if Kind = HandleKindDebugPort then
    Result := ObjectBody
  else
    DereferenceObject(ObjectBody);
end;

function PerformCreateDebugPort(Flags: QWord): Int64;
var
  Port: PDebugPort;
begin
  if (Flags and not QWord(DebugPortEndOnClose)) <> 0 then
    Exit(Failure(ErrorInvalidArgument));
  Port := CreateDebugPort(LongWord(Flags));
  if Port = nil then
    Exit(Failure(ErrorOutOfMemory));
  AcquireMutex(CurrentProcess^.Lock);
  Result := InsertHandle(CurrentProcess^.Handles, HandleKindDebugPort, Port, 0);
  ReleaseMutex(CurrentProcess^.Lock);
  DereferenceObject(Port);
  if Result < 0 then
    Result := Failure(ErrorTooManyHandles);
end;

{ --- Attaching ----------------------------------------------------------- }

{ A running user process by id, referenced; nil if none runs. }
function ReferenceRunningProcess(ProcessId: QWord): PProcess;
begin
  LockProcessRegistryShared;
  Result := FindRunningProcessLocked(ProcessId);
  if Result <> nil then
    ReferenceObject(Result);
  UnlockProcessRegistry;
end;

type
  { The threads of a process being attached, for its made-up events. }
  TThreadCollection = record
    Ids: PQWord;
    Count: LongInt;
    Capacity: LongInt;
  end;
  PThreadCollection = ^TThreadCollection;

procedure CollectThread(Thread: PThread; Context: Pointer);
var
  Collection: PThreadCollection;
begin
  Collection := PThreadCollection(Context);
  if not Thread^.IsUserThread then
    Exit;
  Thread^.Debug.StartReported := True;
  if Collection^.Count < Collection^.Capacity then
  begin
    Collection^.Ids[Collection^.Count] := Thread^.ControlBlock.ThreadId;
    Inc(Collection^.Count);
  end;
end;

{ Queues a made-up entry that holds Process; False if memory ran out or
  the process left the port. }
function QueueMadeUpEntry(Port: PDebugPort; Entry: PDebugEventEntry): Boolean;
begin
  Entry^.Event.Flags := DebugEventSynthetic;
  Entry^.HoldsProcess := True;
  HoldProcess(Entry^.Process);
  Result := QueueEventEntry(Port, Entry);
  if not Result then
  begin
    ReleaseProcess(Entry^.Process);
    FreeEventEntry(Entry);
  end;
end;

{ The events a debugger attached to a running process gets: the process
  (with its first thread), its libraries, its other threads. }
procedure QueueAttachEvents(Port: PDebugPort; Process: PProcess);
var
  Collection: TThreadCollection;
  Index: Integer;
  ModuleCount: Integer;
  Entry: PDebugEventEntry;
  MainThreadId: QWord;
begin
  Collection.Capacity := Process^.ThreadCount + 16;
  Collection.Count := 0;
  Collection.Ids := PQWord(AllocateKernelMemory(QWord(Collection.Capacity) * SizeOf(QWord)));
  if Collection.Ids = nil then
    Collection.Capacity := 0;
  VisitProcessThreads(Process, @CollectThread, @Collection);
  MainThreadId := 0;
  if Collection.Count > 0 then
    MainThreadId := Collection.Ids[0];

  Entry := NewEventEntry(Process, DebugEventProcessStarted, MainThreadId);
  if Entry <> nil then
  begin
    DescribeProcessModule(Process, 0, Entry^.Event);
    QueueMadeUpEntry(Port, Entry);
  end;
  ModuleCount := ModuleCountOf(Process);
  for Index := 1 to ModuleCount - 1 do
  begin
    Entry := NewEventEntry(Process, DebugEventModuleLoaded, MainThreadId);
    if Entry = nil then
      Break;
    DescribeProcessModule(Process, Index, Entry^.Event);
    QueueMadeUpEntry(Port, Entry);
  end;
  for Index := 1 to Collection.Count - 1 do
  begin
    Entry := NewEventEntry(Process, DebugEventThreadStarted, Collection.Ids[Index]);
    if Entry = nil then
      Break;
    QueueMadeUpEntry(Port, Entry);
  end;
  if Collection.Ids <> nil then
    FreeKernelMemory(Collection.Ids);
end;

function PerformAttachDebugPort(PortHandle: Int64; ProcessId: QWord): Int64;
var
  Port: PDebugPort;
  Target: PProcess;
  Error: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  Target := ReferenceRunningProcess(ProcessId);
  if Target = nil then
    Error := ErrorNoSuchProcess
  else
    Error := MayDebugProcess(CurrentProcess, Target);
  if Error = ErrorNone then
    Error := AttachProcess(Port, Target);
  if Error = ErrorNone then
  begin
    { Its start is told now, by these made-up events. }
    PreviousLevel := AcquireDebugLock;
    Target^.Debug.StartReported := True;
    ReleaseDebugLock(PreviousLevel);
    QueueAttachEvents(Port, Target);
  end;
  if Target <> nil then
    DereferenceObject(Target);
  DereferenceObject(Port);
  Result := Failure(Error);
end;

procedure StopSteppingHeldThread(Thread: PThread; Context: Pointer);
var
  Frame: PTrapFrame;
begin
  if not Thread^.IsUserThread or not Thread^.Debug.IsHeld then
    Exit;
  Frame := UserFrameOfThread(Thread);
  if Frame <> nil then
    ClearSingleStep(Frame);
  ForgetDebugRegisters(@Thread^.ControlBlock);
end;

function PerformDetachDebugPort(PortHandle: Int64; ProcessId: QWord): Int64;
var
  Port: PDebugPort;
  Process: PProcess;
begin
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  Process := ReferenceAttachedProcess(Port, ProcessId);
  if Process = nil then
    Result := Failure(ErrorNoSuchProcess)
  else
  begin
    VisitProcessThreads(Process, @StopSteppingHeldThread, nil);
    DetachProcess(Process, Port);
    DereferenceObject(Process);
    Result := 0;
  end;
  DereferenceObject(Port);
end;

{ --- Events --------------------------------------------------------------- }

function PerformWaitForDebugEvent(PortHandle: Int64; EventAddress: QWord; Timeout: Int64): Int64;
var
  Port: PDebugPort;
  Event: PAbiDebugEvent;
  KernelTimeout: QWord;
  Error: LongInt;
begin
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  if Timeout < 0 then
    KernelTimeout := InfiniteTimeout
  else
    KernelTimeout := QWord(Timeout);
  { Large for a kernel stack: kept on the heap. }
  Event := PAbiDebugEvent(AllocateZeroedKernelMemory(SizeOf(TAbiDebugEvent)));
  if Event = nil then
    Error := ErrorOutOfMemory
  else
  begin
    Error := TakeDebugEvent(Port, KernelTimeout, Event^);
    if Error = ErrorNone then
      Error := CopyToUser(EventAddress, Event, SizeOf(TAbiDebugEvent));
    FreeKernelMemory(Event);
  end;
  DereferenceObject(Port);
  Result := Failure(Error);
end;

function PerformContinueDebugEvent(PortHandle: Int64; ThreadId, Disposition: QWord): Int64;
var
  Port: PDebugPort;
begin
  if (Disposition <> DebugContinueHandled) and (Disposition <> DebugContinueNotHandled) then
    Exit(Failure(ErrorInvalidArgument));
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Failure(ContinueDebugEvent(Port, ThreadId, LongWord(Disposition)));
  DereferenceObject(Port);
end;

{ --- Memory --------------------------------------------------------------- }

{ Copies Length bytes between the caller's BufferAddress and Address in
  the attached process ProcessId, a chunk at a time; returns how many
  were copied, or an error if none were. }
function TransferProcessMemory(PortHandle: Int64; ProcessId, Address, BufferAddress, Length: QWord;
  Writing: Boolean): Int64;
var
  Port: PDebugPort;
  Process: PProcess;
  Space: PAddressSpace;
  Buffer: Pointer;
  Total: QWord;
  Chunk: QWord;
  Done: QWord;
  Error: LongInt;
begin
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  Process := ReferenceAttachedProcess(Port, ProcessId);
  DereferenceObject(Port);
  if Process = nil then
    Exit(Failure(ErrorNoSuchProcess));
  Space := ReferencePublishedSpace(Process^.AddressSpace);
  DereferenceObject(Process);
  if Space = nil then
    Exit(Failure(ErrorNoSuchProcess));
  Buffer := AllocateKernelMemory(TransferChunkBytes);
  if Buffer = nil then
  begin
    ReleaseAddressSpaceReference(Space);
    Exit(Failure(ErrorOutOfMemory));
  end;

  Total := 0;
  Error := ErrorNone;
  while (Total < Length) and (Error = ErrorNone) do
  begin
    Chunk := Length - Total;
    if Chunk > TransferChunkBytes then
      Chunk := TransferChunkBytes;
    Done := 0;
    if Writing then
    begin
      Error := CopyFromUser(Buffer, BufferAddress + Total, Chunk);
      if Error = ErrorNone then
        Error := WriteIntoProcessCode(Space, Address + Total, Buffer, Chunk, Done);
    end
    else
    begin
      Error := ReadFromAddressSpacePartly(Space, Address + Total, Buffer, Chunk, Done);
      if (Done > 0) and (CopyToUser(BufferAddress + Total, Buffer, Done) <> ErrorNone) then
      begin
        Done := 0;
        Error := ErrorBadAddress;
      end;
    end;
    Total := Total + Done;
  end;
  FreeKernelMemory(Buffer);
  ReleaseAddressSpaceReference(Space);
  if (Total = 0) and (Length > 0) then
    Exit(Failure(ErrorBadAddress));
  Result := Int64(Total);
end;

function PerformReadProcessMemory(PortHandle: Int64; ProcessId, Address, BufferAddress, Length: QWord): Int64;
begin
  Result := TransferProcessMemory(PortHandle, ProcessId, Address, BufferAddress, Length, False);
end;

function PerformWriteProcessMemory(PortHandle: Int64; ProcessId, Address, BufferAddress, Length: QWord): Int64;
begin
  Result := TransferProcessMemory(PortHandle, ProcessId, Address, BufferAddress, Length, True);
end;

{ --- Registers ------------------------------------------------------------ }

{ The user frame of Thread once it is held (or, failing that within the
  time allowed, waiting in a system call); nil if neither. }
function WaitForThreadRegisters(Thread: PThread): PTrapFrame;
var
  Waited: QWord;
begin
  Waited := 0;
  repeat
    if Thread^.Debug.IsHeld then
    begin
      Result := UserFrameOfThread(Thread);
      if Result <> nil then
        Exit;
    end;
    if EventIsSignaled(Thread^.ExitEvent) or (Waited >= HeldWaitMilliseconds) then
      Break;
    SleepMilliseconds(1);
    Inc(Waited);
  until False;
  if EventIsSignaled(Thread^.ExitEvent) then
    Exit(nil);
  Result := PTrapFrame(Thread^.SystemCallFrame);
end;

{ The attached thread ThreadId of the port behind PortHandle,
  referenced; Error says why not. }
function ReferencePortThread(PortHandle: Int64; ThreadId: QWord; out Error: LongInt): PThread;
var
  Port: PDebugPort;
  Process: PProcess;
begin
  Result := nil;
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
  begin
    Error := ErrorBadHandle;
    Exit;
  end;
  Result := ReferenceAttachedThread(Port, ThreadId, Process);
  DereferenceObject(Port);
  if Result = nil then
    Error := ErrorNotFound
  else
    Error := ErrorNone;
end;

function PerformGetThreadContext(PortHandle: Int64; ThreadId, ContextAddress: QWord): Int64;
var
  Thread: PThread;
  Frame: PTrapFrame;
  Context: PAbiDebugContext;
  Error: LongInt;
begin
  Thread := ReferencePortThread(PortHandle, ThreadId, Error);
  if Thread = nil then
    Exit(Failure(Error));
  Context := PAbiDebugContext(AllocateKernelMemory(SizeOf(TAbiDebugContext)));
  if Context = nil then
    Error := ErrorOutOfMemory
  else
  begin
    Frame := WaitForThreadRegisters(Thread);
    if Frame = nil then
      Error := ErrorBusy
    else
    begin
      CaptureDebugContext(@Thread^.ControlBlock, Frame, Context^);
      Error := CopyToUser(ContextAddress, Context, SizeOf(TAbiDebugContext));
    end;
    FreeKernelMemory(Context);
  end;
  DereferenceObject(Thread);
  Result := Failure(Error);
end;

function PerformSetThreadContext(PortHandle: Int64; ThreadId, ContextAddress: QWord): Int64;
var
  Thread: PThread;
  Frame: PTrapFrame;
  Context: PAbiDebugContext;
  Error: LongInt;
begin
  Thread := ReferencePortThread(PortHandle, ThreadId, Error);
  if Thread = nil then
    Exit(Failure(Error));
  Context := PAbiDebugContext(AllocateKernelMemory(SizeOf(TAbiDebugContext)));
  if Context = nil then
    Error := ErrorOutOfMemory
  else
  begin
    Error := CopyFromUser(Context, ContextAddress, SizeOf(TAbiDebugContext));
    if Error = ErrorNone then
    begin
      Frame := WaitForThreadRegisters(Thread);
      if Frame = nil then
        Error := ErrorBusy
      else
        Error := ApplyDebugContext(@Thread^.ControlBlock, Frame, Context^);
    end;
    FreeKernelMemory(Context);
  end;
  DereferenceObject(Thread);
  Result := Failure(Error);
end;

{ --- Breaks and suspensions ------------------------------------------------ }

function PerformBreakProcess(PortHandle: Int64; ProcessId: QWord): Int64;
var
  Port: PDebugPort;
  Process: PProcess;
  PreviousLevel: TPriorityLevel;
begin
  Port := PDebugPort(ReferenceDebugPortHandle(PortHandle));
  if Port = nil then
    Exit(Failure(ErrorBadHandle));
  Process := ReferenceAttachedProcess(Port, ProcessId);
  DereferenceObject(Port);
  if Process = nil then
    Exit(Failure(ErrorNoSuchProcess));
  PreviousLevel := AcquireDebugLock;
  Process^.Debug.BreakRequested := True;
  ReleaseDebugLock(PreviousLevel);
  AlertThreadsForHold(Process);
  DereferenceObject(Process);
  Result := 0;
end;

function PerformSuspendDebuggedThread(PortHandle: Int64; ThreadId: QWord): Int64;
var
  Thread: PThread;
  Error: LongInt;
begin
  Thread := ReferencePortThread(PortHandle, ThreadId, Error);
  if Thread = nil then
    Exit(Failure(Error));
  Result := SuspendThread(Thread);
  DereferenceObject(Thread);
end;

function PerformResumeDebuggedThread(PortHandle: Int64; ThreadId: QWord): Int64;
var
  Thread: PThread;
  Error: LongInt;
begin
  Thread := ReferencePortThread(PortHandle, ThreadId, Error);
  if Thread = nil then
    Exit(Failure(Error));
  Result := ResumeThread(Thread);
  DereferenceObject(Thread);
end;

end.
