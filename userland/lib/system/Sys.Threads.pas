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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Threads.

  Every thread of a process shares its memory, handles and libraries and
  has its own stack, threadvars and thread-local storage. A thread runs
  a routine with one pointer argument; the routine's result becomes the
  thread's exit code, which WaitForThread reports.

  How a process ends with several threads:

    * Halt, or the main block returning, ends the whole process (other
      threads are stopped by the kernel); unit finalization and the
      output flush run in the thread that ended it,
    * ExitThread (or a thread routine returning) ends only that thread;
      if it was the last one, the process ends with its exit code, but
      without unit finalization or the output flush, so the main thread
      should wait for the others and end the process normally,
    * a thread that crashes (an access violation, ...) raises the runtime
      error in that thread; uncaught, it ends the whole process (with
      runtime error 216 for an access violation).

  Threads are started through the runtime's thread manager (BeginThread
  in System), which gives each its threadvars, heap and exception state;
  TThread (Classes) works the same way.

  Locks for shared data are in Sys.Locks. The heap (Sys.Memory) may be
  used from every thread; buffered text output (Sys.Text) is not
  synchronized and should be written by one thread at a time.
}
unit Sys.Threads;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  { Runs in the new thread; the result is its exit code. }
  TThreadRoutine = function(Argument: Pointer): LongInt;

{ Starts a thread running Routine(Argument) with a stack of StackSize
  bytes (0 for the default of 1 MiB). Returns a thread handle (close it
  with CloseThreadHandle) or a negative error code. }
function CreateThread(Routine: TThreadRoutine; Argument: Pointer; StackSize: QWord = 0): Int64;

{ Waits for the thread to end (TimeoutMilliseconds < 0 waits as long as
  it takes). Returns 0 and the exit code, or a negative error code
  (-ErrorTimedOut, -ErrorBadHandle, ...). }
function WaitForThread(Handle: Int64; TimeoutMilliseconds: Int64; out ExitCode: LongInt): Int64;

{ Closing a thread handle does not affect the thread. }
function CloseThreadHandle(Handle: Int64): Int64;

{ Ends the calling thread. }
procedure ExitThread(ExitCode: LongInt); noreturn;

{ The id of the calling thread, or of the thread behind a handle. }
function GetCurrentThreadId: QWord;
function GetThreadId(Handle: Int64): Int64;

{ Gives up the rest of the time slice. }
procedure YieldThread;

type
  { One thread of a process (ListThreads). }
  TThreadDetails = record
    ThreadId: QWord;
    Name: string;
    { ThreadDetails* in Abi.SystemCalls. }
    State: LongWord;
    Priority: LongWord;
    LastProcessor: LongWord;
    ProcessorNanoseconds: QWord;
  end;
  TThreadDetailsList = array of TThreadDetails;

{ Names a thread of this process (by id; CurrentThreadHandle for the
  calling thread) for hang reports, ps -L and the task manager: at most
  31 characters are kept, an empty name means the process's name.
  Returns 0 or a negative error code. TThread.NameThreadForDebugging
  does the same. }
function SetThreadName(const Name: string; ThreadId: Int64 = -1): Int64;
{ The kind of work a thread of this process does (ThreadQos*: Interactive,
  Responsive, Default, Utility, Background, Maintenance): its priority
  within the process's class, the core and clock it wants, its timer
  slack. Handle: a thread handle, CurrentThreadHandle, or
  EveryThreadHandle for every thread. New threads take their creator's.
  0 or minus an Abi error. }
function SetThreadQos(Qos: LongWord; Handle: Int64 = -1): Int64;
function GetThreadQos(Handle: Int64 = -1): Int64;
{ A real-time policy for a thread of this process (SchedulingPolicy*):
  Normal, FirstInFirstOut or RoundRobin at Priority 16-30, or Deadline
  with its runtime, deadline and period in nanoseconds. Root, or up to
  the process's real-time allowance. 0 or minus an Abi error. }
function SetThreadScheduling(Policy, Priority: LongWord; Runtime: QWord = 0; Deadline: QWord = 0;
  Period: QWord = 0; Handle: Int64 = -1): Int64;
function GetThreadScheduling(out Scheduling: TAbiThreadScheduling; Handle: Int64 = -1): Int64;
{ The highest real-time priority ProcessId's threads may take (root). }
function SetRealTimeAllowance(ProcessId: QWord; Highest: LongWord): Int64;

type
  TThreadSchedulingList = array of TAbiThreadSchedulingDetails;

{ How each thread of ProcessId (0: this one) is scheduled: its policy,
  quality of service, priorities, processor, affinity, times and
  context switches. 0 or minus an Abi error (-ErrorNotFound: no such
  process). }
function ListThreadScheduling(ProcessId: QWord; out Threads: TThreadSchedulingList): Int64;
{ SetThreadQos and SetThreadScheduling for thread ThreadId of another
  process (AllThreadsOfProcess: every thread of it): root, or a process
  of the caller's user, real-time policies within its allowance. 0 or
  minus an Abi error. }
function SetProcessThreadQos(ProcessId, ThreadId: QWord; Qos: LongWord): Int64;
function SetProcessThreadScheduling(ProcessId, ThreadId: QWord; Policy, Priority: LongWord; Runtime: QWord = 0;
  Deadline: QWord = 0; Period: QWord = 0): Int64;

{ The threads of process ProcessId (0: this one). Returns 0 or a
  negative error code (-ErrorNotFound if there is no such process). }
function ListThreads(ProcessId: QWord; out Threads: TThreadDetailsList): Int64;

{ "running", "ready", "waiting", "suspended" or "exiting". }
function ThreadStateText(State: LongWord): string;

implementation

uses
  Sys.Memory;

type
  TThreadStart = record
    Routine: TThreadRoutine;
    Argument: Pointer;
  end;
  PThreadStart = ^TThreadStart;

procedure ExitThread(ExitCode: LongInt);
begin
  EndThread(DWord(ExitCode));
  { EndThread does not return. }
  while True do ;
end;

{ Runs in the new thread (from BeginThread). }
function ThreadEntry(Parameter: Pointer): PtrInt;
var
  Start: PThreadStart;
  Routine: TThreadRoutine;
  Argument: Pointer;
begin
  Start := PThreadStart(Parameter);
  Routine := Start^.Routine;
  Argument := Start^.Argument;
  FreeMemory(Start);
  Result := Routine(Argument);
end;

function CreateThread(Routine: TThreadRoutine; Argument: Pointer; StackSize: QWord): Int64;
var
  Start: PThreadStart;
  ThreadId: TThreadID;
  Handle: TThreadID;
begin
  Start := PThreadStart(AllocateMemory(SizeOf(TThreadStart)));
  if Start = nil then
    Exit(-ErrorOutOfMemory);
  Start^.Routine := Routine;
  Start^.Argument := Argument;
  Handle := BeginThread(nil, StackSize, @ThreadEntry, Start, 0, ThreadId);
  if Handle = 0 then
  begin
    FreeMemory(Start);
    Exit(-GetLastSystemError);
  end;
  Result := Int64(Handle);
end;

function WaitForThread(Handle: Int64; TimeoutMilliseconds: Int64; out ExitCode: LongInt): Int64;
begin
  ExitCode := 0;
  Result := SystemCall(CallWaitForThread, QWord(Handle), QWord(TimeoutMilliseconds), QWord(@ExitCode),
    0, 0, 0);
end;

function CloseThreadHandle(Handle: Int64): Int64;
begin
  Result := SystemCall(CallClose, QWord(Handle), 0, 0, 0, 0, 0);
end;

function GetCurrentThreadId: QWord;
begin
  Result := CurrentThreadId;
end;

function GetThreadId(Handle: Int64): Int64;
begin
  Result := SystemCall(CallGetThreadId, QWord(Handle), 0, 0, 0, 0, 0);
end;

procedure YieldThread;
begin
  SystemCall(CallSleep, 0, 0, 0, 0, 0, 0);
end;

function SetThreadQos(Qos: LongWord; Handle: Int64): Int64;
begin
  Result := SystemCall(CallSetThreadQos, QWord(Handle), Qos, 0, 0, 0, 0);
end;

function GetThreadQos(Handle: Int64): Int64;
begin
  Result := SystemCall(CallGetThreadQos, QWord(Handle), 0, 0, 0, 0, 0);
end;

function SetThreadScheduling(Policy, Priority: LongWord; Runtime: QWord; Deadline: QWord; Period: QWord;
  Handle: Int64): Int64;
var
  Parameters: TAbiDeadlineParameters;
begin
  Parameters.RuntimeNanoseconds := Runtime;
  Parameters.DeadlineNanoseconds := Deadline;
  Parameters.PeriodNanoseconds := Period;
  Result := SystemCall(CallSetThreadScheduling, QWord(Handle), Policy, Priority, QWord(@Parameters), 0, 0);
end;

function GetThreadScheduling(out Scheduling: TAbiThreadScheduling; Handle: Int64): Int64;
begin
  FillChar(Scheduling, SizeOf(Scheduling), 0);
  Result := SystemCall(CallGetThreadScheduling, QWord(Handle), QWord(@Scheduling), 0, 0, 0, 0);
end;

function SetRealTimeAllowance(ProcessId: QWord; Highest: LongWord): Int64;
begin
  Result := SystemCall(CallSetRealTimeAllowance, ProcessId, Highest, 0, 0, 0, 0);
end;

function ListThreadScheduling(ProcessId: QWord; out Threads: TThreadSchedulingList): Int64;
var
  Capacity: Int64;
  Count: Int64;
begin
  Capacity := 32;
  repeat
    SetLength(Threads, Capacity);
    Count := SystemCall(CallListThreadScheduling, ProcessId, QWord(@Threads[0]), QWord(Capacity), 0, 0, 0);
    if Count < 0 then
    begin
      SetLength(Threads, 0);
      Exit(Count);
    end;
    if Count <= Capacity then
      Break;
    Capacity := Count + 8;
  until False;
  SetLength(Threads, Count);
  Result := 0;
end;

function SetProcessThreadQos(ProcessId, ThreadId: QWord; Qos: LongWord): Int64;
begin
  Result := SystemCall(CallSetProcessThreadQos, ProcessId, ThreadId, Qos, 0, 0, 0);
end;

function SetProcessThreadScheduling(ProcessId, ThreadId: QWord; Policy, Priority: LongWord; Runtime: QWord;
  Deadline: QWord; Period: QWord): Int64;
var
  Parameters: TAbiDeadlineParameters;
begin
  Parameters.RuntimeNanoseconds := Runtime;
  Parameters.DeadlineNanoseconds := Deadline;
  Parameters.PeriodNanoseconds := Period;
  Result := SystemCall(CallSetProcessThreadScheduling, ProcessId, ThreadId, Policy, Priority, QWord(@Parameters), 0);
end;

function SetThreadName(const Name: string; ThreadId: Int64): Int64;
begin
  Result := SystemCall(CallSetThreadName, QWord(ThreadId), QWord(PChar(Name)), 0, 0, 0, 0);
end;

function ListThreads(ProcessId: QWord; out Threads: TThreadDetailsList): Int64;
var
  Records: array of TAbiThreadDetails;
  Count: Int64;
  Index: Integer;
begin
  Threads := nil;
  Records := nil;
  SetLength(Records, 16);
  repeat
    Count := SystemCall(CallListThreads, ProcessId, QWord(PtrUInt(@Records[0])), QWord(Length(Records)),
      0, 0, 0);
    if Count < 0 then
      Exit(Count);
    if Count <= Length(Records) then
      Break;
    SetLength(Records, Count + 8);
  until False;

  SetLength(Threads, Count);
  for Index := 0 to Count - 1 do
  begin
    Threads[Index].ThreadId := Records[Index].ThreadId;
    Threads[Index].Name := PChar(@Records[Index].Name[0]);
    Threads[Index].State := Records[Index].State;
    Threads[Index].Priority := Records[Index].Priority;
    Threads[Index].LastProcessor := Records[Index].LastProcessor;
    Threads[Index].ProcessorNanoseconds := Records[Index].ProcessorNanoseconds;
  end;
  Result := 0;
end;

function ThreadStateText(State: LongWord): string;
begin
  case State of
    ThreadDetailsRunning: Result := 'running';
    ThreadDetailsReady: Result := 'ready';
    ThreadDetailsWaiting: Result := 'waiting';
    ThreadDetailsSuspended: Result := 'suspended';
  else
    Result := 'exiting';
  end;
end;

end.
