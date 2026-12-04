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
  debugtest - checks the process control calls of debuggers
  (Sys.Debugging, calls 280-292)

  debugtest

  Run by coretest. Acts as a debugger of copies of itself:

    * one started under a debug port: its start (before it runs: the
      instruction pointer at its entry point), its libraries, a thread
      it starts and ends, its debug output, a first chance access
      violation its program then catches, a watchpoint (DR0) on a
      variable it writes, a breakpoint (INT3 written over its code, the
      program file's own bytes left alone) where an argument register is
      read and changed, a single step from there with the trace flag
      gone after it, and its end with the status the changed argument
      gave;
    * one that spins: an asynchronous break (the busy thread brought to
      a safe point), suspending and resuming its thread, ending it while
      attached;
    * one blocked in a system call, broken into again and again: each
      break taken by the blocked thread, its sleep going on after each
      (not cut short);
    * one with a spinning thread, a sleeping one and one that writes
      debug output without pause, broken into again and again while
      its output events come and are continued: every break told once,
      none lost behind the output;
    * one attached while it sleeps: the made-up start and library
      events, its registers, and letting it go again;
    * attaching itself, which is refused.

  The copies:

    --debuggee     the program debugged above; ends with Marker(5)
    --spin         spins forever
    --sleep        says "ready" and sleeps
    --block        sleeps in one long system call, over and over
    --busy         spins, sleeps and writes debug output in three threads
    --attach PID   tries to attach PID and says what came of it

  Each check prints a line; the exit status is 1 if any failed.
}
program DebugTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Debugging,
  Sys.Objects,
  Sys.Processes,
  Sys.Streams;

const
  ProgramPath = '/bin/debugtest';
  EventTimeout = 10000;
  { What the breakpoint changes Marker's argument to: Marker doubles it,
    and the copy ends with that status. }
  ChangedArgument = 21;
{$ifdef CPUAARCH64}
  { BRK #0; the PC stays at it. No single steps or watchpoints are
    given to debuggers on AArch64. }
  BreakpointInstruction = $D4200000;
  BreakpointSize = 4;
  PcAfterBreakpoint = 0;
  CanStep: Boolean = False;
{$else}
  BreakpointInstruction = $CC;
  BreakpointSize = 1;
  PcAfterBreakpoint = 1;
  CanStep: Boolean = True;
{$endif}
  TraceFlag = QWord($100);
  { DR7: DR0 enabled locally, for writes, four bytes. }
  WatchControl = QWord($1) or (QWord(1) shl 16) or (QWord(3) shl 18);
  DebuggeeText = 'hello, debugger';

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteString(StandardOutput, Format('debugtest: pass: %s'#10, [PChar(Name)]))
  else
  begin
    WriteString(StandardOutput, Format('debugtest: FAIL: %s'#10, [PChar(Name)]));
    Inc(Failures);
  end;
  FlushStream(StandardOutput);
end;

procedure Note(const Text: string);
begin
  WriteString(StandardOutput, Format('debugtest: %s'#10, [PChar(Text)]));
  FlushStream(StandardOutput);
end;

{ --- The copies --------------------------------------------------------- }

var
  WatchedValue: LongInt = 0;
  SpinCounter: QWord = 0;
  { How often --block's long sleep came back. }
  BlockReturns: QWord = 0;

function Marker(Value: LongInt): LongInt;
begin
  Result := Value * 2;
end;

function ThreadBody(Argument: Pointer): PtrInt;
begin
  Result := PtrInt(PtrUInt(Argument)) + 1;
end;

procedure RunDebuggee;
var
  Thread: TThreadID;
  Caught: Boolean;
begin
  Thread := BeginThread(@ThreadBody, Pointer(1));
  WaitForThreadTerminate(Thread, 0);
  CloseThread(Thread);
  WriteDebugOutput(DebuggeeText);
  Caught := False;
  try
    PLongInt(PtrUInt(16))^ := 1;
  except
    on EAccessViolation do
      Caught := True;
  end;
  if not Caught then
    Halt(3);
  WatchedValue := 7;
  Halt(Marker(5));
end;

procedure RunSpinner;
begin
  repeat
    Inc(SpinCounter);
  until False;
end;

procedure RunSleeper;
begin
  WriteString(StandardOutput, 'ready'#10);
  FlushStream(StandardOutput);
  repeat
    SleepMilliseconds(100);
  until False;
end;

procedure RunBlocker;
begin
  repeat
    SleepMilliseconds(600000);
    Inc(BlockReturns);
  until False;
end;

function SpinBody(Argument: Pointer): PtrInt;
begin
  repeat
    Inc(SpinCounter);
  until False;
  Result := 0;
end;

function SleepBody(Argument: Pointer): PtrInt;
begin
  repeat
    SleepMilliseconds(600000);
  until False;
  Result := 0;
end;

function OutputBody(Argument: Pointer): PtrInt;
begin
  repeat
    WriteDebugOutput('busy');
  until False;
  Result := 0;
end;

procedure RunBusy;
var
  Spinner: TThreadID;
begin
  Spinner := BeginThread(@SpinBody, nil);
  BeginThread(@SleepBody, nil);
  BeginThread(@OutputBody, nil);
  { The spinner never ends: a wait that comes back was cut short by a
    break or hold, which the program must never see. }
  WaitForThreadTerminate(Spinner, 0);
  Halt(3);
end;

procedure RunAttacher;
var
  Port: Int64;
begin
  Port := CreateDebugPort(0);
  case AttachDebugPort(Port, StrToQWordDef(ParamStr(2), 0)) of
    ErrorNone: WriteString(StandardOutput, 'attached'#10);
    ErrorNotPermitted: WriteString(StandardOutput, 'not permitted'#10);
    ErrorNoSuchProcess: WriteString(StandardOutput, 'no such process'#10);
  else
    WriteString(StandardOutput, 'refused'#10);
  end;
  FlushStream(StandardOutput);
  Halt(0);
end;

{ --- Helpers ---------------------------------------------------------------- }

{ This program's load bias: the same file's copies are at their own. }
function OwnLoadBias: QWord;
var
  Details: TAbiModuleDetails;
begin
  FillChar(Details, SizeOf(Details), 0);
  SystemCall(CallGetModuleDetails, 0, QWord(@Details), 0, 0, 0, 0);
  Result := Details.Base;
end;

{ Where Address of this program lies in a copy loaded at Bias. }
function InCopy(Address: Pointer; Bias: QWord): QWord;
begin
  Result := QWord(Address) - OwnLoadBias + Bias;
end;

function StartCopy(Port: Int64; const Option: string; UnderDebugger: Boolean): Int64;
var
  Arguments: array[0..2] of PChar;
  Options: TProcessOptions;
begin
  Arguments[0] := ProgramPath;
  Arguments[1] := PChar(Option);
  Arguments[2] := nil;
  DefaultProcessOptions(Options);
  if UnderDebugger then
    Result := StartProgramUnderDebugger(ProgramPath, @Arguments[0], Options, Port)
  else
    Result := StartProgram(ProgramPath, @Arguments[0], Options);
end;

{ The instruction (BreakpointSize bytes) at Address. }
function ReadInstruction(Port: Int64; ProcessId, Address: QWord; out Value: LongWord): Boolean;
begin
  Value := 0;
  Result := ReadProcessMemory(Port, ProcessId, Address, @Value, BreakpointSize) = BreakpointSize;
end;

function WriteInstruction(Port: Int64; ProcessId, Address: QWord; Value: LongWord): Boolean;
begin
  Result := WriteProcessMemory(Port, ProcessId, Address, @Value, BreakpointSize) = BreakpointSize;
end;

function OwnInstruction(Address: Pointer): LongWord;
begin
  Result := 0;
  Move(Address^, Result, BreakpointSize);
end;

function InstructionPointer(const Context: TDebugContext): QWord;
begin
{$ifdef CPUAARCH64}
  Result := Context.Registers.Pc;
{$else}
  Result := Context.Registers.Rip;
{$endif}
end;

function FirstArgument(const Context: TDebugContext): QWord;
begin
{$ifdef CPUAARCH64}
  Result := Context.Registers.X[0];
{$else}
  Result := Context.Registers.Rdi;
{$endif}
end;

{ Back at Address with Argument as the first argument, stepping one
  instruction where single steps are given. }
procedure Redirect(var Context: TDebugContext; Address, Argument: QWord);
begin
  Context.Parts := DebugContextRegisters;
{$ifdef CPUAARCH64}
  Context.Registers.Pc := Address;
  Context.Registers.X[0] := Argument;
{$else}
  Context.Registers.Rip := Address;
  Context.Registers.Rdi := Argument;
  Context.Registers.Rflags := Context.Registers.Rflags or TraceFlag;
{$endif}
end;

function IsStepping(const Context: TDebugContext): Boolean;
begin
{$ifdef CPUAARCH64}
  Result := False;
{$else}
  Result := (Context.Registers.Rflags and TraceFlag) <> 0;
{$endif}
end;

function KindName(Kind: LongWord): string;
begin
  case Kind of
    DebugEventProcessStarted: Result := 'process started';
    DebugEventThreadStarted: Result := 'thread started';
    DebugEventThreadExited: Result := 'thread exited';
    DebugEventProcessExited: Result := 'process exited';
    DebugEventModuleLoaded: Result := 'module loaded';
    DebugEventBreakpoint: Result := 'breakpoint';
    DebugEventSingleStep: Result := 'single step';
    DebugEventException: Result := 'exception';
    DebugEventBreakRequested: Result := 'break requested';
    DebugEventOutput: Result := 'output';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

{ --- The debugged copy ------------------------------------------------------ }

procedure TestDebuggedProgram;
var
  Port: Int64;
  Process: Int64;
  ProcessId: QWord;
  Event: TDebugEvent;
  Context: TDebugContext;
  Bias: QWord;
  MarkerAddress: QWord;
  OriginalInstruction: LongWord;
  ReadBack: LongWord;
  MainThreadId: QWord;
  Stepping: Boolean;
  SawStart, SawLibrary, SawThread, SawThreadEnd, SawOutput, SawException, SawWatch, SawBreakpoint,
    SawStep, SawEnd: Boolean;
  Text: array[0..63] of Char;
  Value: LongInt;
  Error: LongInt;
  Status: LongInt;
  Disposition: LongWord;
begin
  Port := CreateDebugPort(DebugPortEndOnClose);
  Check('a debug port is made', Port >= 0);
  Check('attaching itself is refused', AttachDebugPort(Port, QWord(CurrentProcessId)) = ErrorInvalidArgument);
  Process := StartCopy(Port, '--debuggee', True);
  Check('a program is started under it', Process >= 0);
  if Process < 0 then
    Exit;
  ProcessId := QWord(ProcessIdOf(Process));
  Bias := 0;
  MarkerAddress := 0;
  OriginalInstruction := 0;
  MainThreadId := 0;
  Stepping := False;
  SawStart := False; SawLibrary := False; SawThread := False; SawThreadEnd := False; SawOutput := False;
  SawException := False; SawWatch := False; SawBreakpoint := False; SawStep := False; SawEnd := False;
  repeat
    Error := WaitForDebugEvent(Port, Event, EventTimeout);
    if Error <> ErrorNone then
    begin
      Check(Format('an event came (error %d)', [Error]), False);
      Break;
    end;
    Disposition := DebugContinueHandled;
    case Event.Kind of
      DebugEventProcessStarted:
        begin
          SawStart := True;
          MainThreadId := Event.ThreadId;
          Bias := Event.LoadBias;
          Check('the start names the process', Event.ProcessId = ProcessId);
          Check('the start names the program', Pos('debugtest', StrPas(@Event.Path[0])) > 0);
          Check('the start is not made up', (Event.Flags and DebugEventSynthetic) = 0);
          Check('the thread is held at its first instruction',
            (GetThreadContext(Port, MainThreadId, Context) = ErrorNone) and
            (InstructionPointer(Context) = Event.EntryPoint));
          MarkerAddress := InCopy(@Marker, Bias);
          Check('its code is read', ReadInstruction(Port, ProcessId, MarkerAddress, OriginalInstruction) and
            (OriginalInstruction = OwnInstruction(@Marker)));
          Check('a breakpoint is written over its code', WriteInstruction(Port, ProcessId, MarkerAddress,
            BreakpointInstruction) and ReadInstruction(Port, ProcessId, MarkerAddress, ReadBack) and
            (ReadBack = BreakpointInstruction));
          Check('the program file is left alone', OwnInstruction(@Marker) = OriginalInstruction);
          if CanStep then
          begin
            { A watchpoint on the variable it writes. }
            Context.Parts := DebugContextDebugRegisters;
            Context.DebugRegisters[0] := InCopy(@WatchedValue, Bias);
            Context.DebugRegisters[7] := WatchControl;
            Check('a watchpoint is set', SetThreadContext(Port, MainThreadId, Context) = ErrorNone);
            Context.DebugRegisters[0] := QWord($FFFF800000000000);
            Check('a watchpoint on the kernel is refused',
              SetThreadContext(Port, MainThreadId, Context) = ErrorInvalidArgument);
          end
          else
            SawWatch := True;
        end;
      DebugEventModuleLoaded:
        if Pos('libsystem.so', StrPas(@Event.Path[0])) > 0 then
        begin
          SawLibrary := True;
          Check('the library has an image', (Event.Address <> 0) and (Event.Size > 0));
        end;
      DebugEventThreadStarted:
        begin
          SawThread := True;
          Check('the thread is another one', Event.ThreadId <> MainThreadId);
        end;
      DebugEventThreadExited:
        SawThreadEnd := True;
      DebugEventOutput:
        begin
          SawOutput := True;
          FillChar(Text, SizeOf(Text), 0);
          Check('the debug output is read', (Event.Size = Length(DebuggeeText)) and
            (ReadProcessMemory(Port, ProcessId, Event.Address, @Text[0], Event.Size) = Int64(Event.Size)) and
            (StrPas(@Text[0]) = DebuggeeText));
        end;
      DebugEventException:
        begin
          SawException := True;
          Check('a first chance access violation', ((Event.Flags and DebugEventFirstChance) <> 0) and
            (Event.ExceptionCode = ExceptionAccessViolation) and (Event.FaultAddress = 16) and
            (Event.ExceptionAccess = AccessKindWrite));
          { The program's own handler takes it. }
          Disposition := DebugContinueNotHandled;
        end;
      DebugEventSingleStep:
        if Stepping then
        begin
          SawStep := True;
          Stepping := False;
          Check('the step ended past the breakpoint', (Event.Address > MarkerAddress) and
            (Event.Address < MarkerAddress + 16));
          Check('and the trace flag is gone', (GetThreadContext(Port, Event.ThreadId, Context) = ErrorNone) and
            not IsStepping(Context));
        end
        else
        begin
          SawWatch := True;
          Check('the watchpoint matched', (Event.DebugStatus and 1) <> 0);
          Value := 0;
          Check('after the write', (ReadProcessMemory(Port, ProcessId, InCopy(@WatchedValue, Bias), @Value,
            SizeOf(Value)) = SizeOf(Value)) and (Value = 7));
          GetThreadContext(Port, Event.ThreadId, Context);
          Context.Parts := DebugContextDebugRegisters;
          FillChar(Context.DebugRegisters, SizeOf(Context.DebugRegisters), 0);
          SetThreadContext(Port, Event.ThreadId, Context);
        end;
      DebugEventBreakpoint:
        begin
          SawBreakpoint := True;
          Check('the breakpoint is at Marker', Event.Address = MarkerAddress);
          Check('its registers are read', GetThreadContext(Port, Event.ThreadId, Context) = ErrorNone);
          Check('the instruction pointer as the processor left it',
            InstructionPointer(Context) = MarkerAddress + PcAfterBreakpoint);
          Check('the argument is in its register', LongInt(FirstArgument(Context)) = 5);
          { Back to the instruction, with the original code, a changed
            argument and one step. }
          WriteInstruction(Port, ProcessId, MarkerAddress, OriginalInstruction);
          Redirect(Context, MarkerAddress, ChangedArgument);
          Check('its registers are changed', SetThreadContext(Port, Event.ThreadId, Context) = ErrorNone);
          Stepping := CanStep;
          if not CanStep then
            SawStep := True;
        end;
      DebugEventProcessExited:
        begin
          SawEnd := True;
          Check(Format('it ended with the changed argument''s status (%d)', [Event.ExitCode]),
            Event.ExitCode = 2 * ChangedArgument);
        end;
    else
      Note('unexpected ' + KindName(Event.Kind));
    end;
    ContinueDebugEvent(Port, Event.ThreadId, Disposition);
  until SawEnd;
  Check('its start was told', SawStart);
  Check('its library was told', SawLibrary);
  Check('its thread was told', SawThread and SawThreadEnd);
  Check('its output was told', SawOutput);
  Check('its exception was told', SawException);
  Check('its watchpoint was told', SawWatch);
  Check('its breakpoint was told', SawBreakpoint);
  Check('its step was told', SawStep);
  Status := WaitForProgram(Process);
  Check('and it ended', Status = 2 * ChangedArgument);
  CloseHandle(Process);
  CloseHandle(Port);
end;

{ Continues events until Kind comes (True) or none came in time. }
function ContinueUntil(Port: Int64; Kind: LongWord; out Event: TDebugEvent; Milliseconds: Int64): Boolean;
begin
  repeat
    if WaitForDebugEvent(Port, Event, Milliseconds) <> ErrorNone then
      Exit(False);
    if Event.Kind = Kind then
      Exit(True);
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  until False;
end;

{ --- A break, suspension and an end -------------------------------------------- }

procedure TestBreak;
var
  Port: Int64;
  Process: Int64;
  ProcessId: QWord;
  Event: TDebugEvent;
  Context: TDebugContext;
  MainThreadId: QWord;
  Bias: QWord;
  First, Second: QWord;
begin
  Port := CreateDebugPort(DebugPortEndOnClose);
  Process := StartCopy(Port, '--spin', True);
  if Process < 0 then
  begin
    Check('a spinning program is started', False);
    Exit;
  end;
  ProcessId := QWord(ProcessIdOf(Process));
  Check('its start is told', ContinueUntil(Port, DebugEventProcessStarted, Event, EventTimeout));
  MainThreadId := Event.ThreadId;
  Bias := Event.LoadBias;
  ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  { Its libraries, then it runs. }
  while WaitForDebugEvent(Port, Event, 300) = ErrorNone do
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  Check('a break is asked for', BreakProcess(Port, ProcessId) = ErrorNone);
  Check('the busy thread breaks', ContinueUntil(Port, DebugEventBreakRequested, Event, EventTimeout) and
    (Event.ThreadId = MainThreadId));
  Check('where it spins', (GetThreadContext(Port, MainThreadId, Context) = ErrorNone) and
    (InstructionPointer(Context) = Event.Address));
  First := 0;
  Second := 1;
  ReadProcessMemory(Port, ProcessId, InCopy(@SpinCounter, Bias), @First, SizeOf(First));
  SleepMilliseconds(50);
  ReadProcessMemory(Port, ProcessId, InCopy(@SpinCounter, Bias), @Second, SizeOf(Second));
  Check('and stays still while held', (First = Second) and (First > 0));
  Check('its thread is suspended', SuspendDebuggedThread(Port, MainThreadId) = 0);
  ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  SleepMilliseconds(50);
  ReadProcessMemory(Port, ProcessId, InCopy(@SpinCounter, Bias), @Second, SizeOf(Second));
  Check('and stays still when the process goes on', First = Second);
  Check('then resumed', ResumeDebuggedThread(Port, MainThreadId) = 1);
  SleepMilliseconds(50);
  ReadProcessMemory(Port, ProcessId, InCopy(@SpinCounter, Bias), @Second, SizeOf(Second));
  Check('and runs again', Second > First);
  Check('it is ended while attached', TerminateProgram(ProcessId, 77) = ErrorNone);
  Check('its end is told', ContinueUntil(Port, DebugEventProcessExited, Event, EventTimeout) and
    (Event.ExitCode = 77));
  ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  Check('it ended', WaitForProgram(Process) = 77);
  CloseHandle(Process);
  CloseHandle(Port);
end;

{ --- Breaks again and again ------------------------------------------------------ }

const
  BreakRounds = 25;

{ Starts a copy under a new port and continues its start and libraries;
  -1 if it did not start. }
function StartRunningCopy(const Option: string; out Port: Int64; out ProcessId, MainThreadId, Bias: QWord): Int64;
var
  Event: TDebugEvent;
  Count: Integer;
begin
  Port := CreateDebugPort(DebugPortEndOnClose);
  Result := StartCopy(Port, Option, True);
  MainThreadId := 0;
  Bias := 0;
  ProcessId := 0;
  if Result < 0 then
    Exit;
  ProcessId := QWord(ProcessIdOf(Result));
  if ContinueUntil(Port, DebugEventProcessStarted, Event, EventTimeout) then
  begin
    MainThreadId := Event.ThreadId;
    Bias := Event.LoadBias;
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  end;
  { Its libraries and threads (a copy that writes output never goes
    quiet). }
  for Count := 1 to 100 do
  begin
    if WaitForDebugEvent(Port, Event, 300) <> ErrorNone then
      Break;
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  end;
end;

procedure EndRunningCopy(Port, Process: Int64; ProcessId: QWord);
var
  Event: TDebugEvent;
  Status: LongInt;
begin
  TerminateProgram(ProcessId, 77);
  Check('it is ended', ContinueUntil(Port, DebugEventProcessExited, Event, EventTimeout) and
    (Event.ExitCode = 77));
  ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  Status := WaitForProgram(Process);
  Check(Format('and it ended (%d)', [Status]), Status = 77);
  CloseHandle(Process);
  CloseHandle(Port);
end;

{ A thread in a blocking system call: alerted out of its wait, it takes
  the break, and its call runs again when the process goes on. }
procedure TestBreakInBlockingCall;
var
  Port, Process: Int64;
  ProcessId, MainThreadId, Bias, Returns: QWord;
  Event: TDebugEvent;
  Round, Broken: Integer;
  Context: TDebugContext;
  RegistersRead: Boolean;
begin
  Process := StartRunningCopy('--block', Port, ProcessId, MainThreadId, Bias);
  if (Process < 0) or (MainThreadId = 0) then
  begin
    Check('a blocked program is started', False);
    Exit;
  end;
  Broken := 0;
  RegistersRead := True;
  for Round := 1 to BreakRounds do
  begin
    if BreakProcess(Port, ProcessId) <> ErrorNone then
      Break;
    if not ContinueUntil(Port, DebugEventBreakRequested, Event, EventTimeout) or
       (Event.ThreadId <> MainThreadId) then
      Break;
    Inc(Broken);
    if (GetThreadContext(Port, Event.ThreadId, Context) <> ErrorNone) or (InstructionPointer(Context) = 0) then
      RegistersRead := False;
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
    { Now and then at once, now and then once it waits again. }
    if Odd(Round) then
      SleepMilliseconds(20);
  end;
  Check(Format('a thread blocked in a system call breaks every time (%d of %d)', [Broken, BreakRounds]),
    Broken = BreakRounds);
  Check('its registers are read at each break', RegistersRead);
  Returns := 1;
  ReadProcessMemory(Port, ProcessId, InCopy(@BlockReturns, Bias), @Returns, SizeOf(Returns));
  Check(Format('its sleep goes on after each break (came back %d times)', [Returns]), Returns = 0);
  EndRunningCopy(Port, Process, ProcessId);
end;

{ Breaks asked for while other events come and go: every one told,
  once, by a thread of the process. }
procedure TestBreaksAmongEvents;
var
  Port, Process: Int64;
  ProcessId, MainThreadId, Bias: QWord;
  Event: TDebugEvent;
  Round, Broken, Outputs, Extra: Integer;
  TookBreak, PendingAsked: Boolean;
begin
  Process := StartRunningCopy('--busy', Port, ProcessId, MainThreadId, Bias);
  if (Process < 0) or (MainThreadId = 0) then
  begin
    Check('a busy program is started', False);
    Exit;
  end;
  Broken := 0;
  Outputs := 0;
  Extra := 0;
  PendingAsked := True;
  for Round := 1 to BreakRounds do
  begin
    if Odd(Round) then
    begin
      { Asked for while an output event is taken and not continued: the
        thread that takes it waits for that one to be answered. }
      if not ContinueUntil(Port, DebugEventOutput, Event, EventTimeout) then
      begin
        PendingAsked := False;
        Break;
      end;
      Inc(Outputs);
      if BreakProcess(Port, ProcessId) <> ErrorNone then
        Break;
      ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
    end
    else if BreakProcess(Port, ProcessId) <> ErrorNone then
      Break;
    TookBreak := False;
    repeat
      if WaitForDebugEvent(Port, Event, EventTimeout) <> ErrorNone then
        Break;
      case Event.Kind of
        DebugEventBreakRequested: TookBreak := True;
        DebugEventOutput: Inc(Outputs);
      end;
      ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
    until TookBreak;
    if not TookBreak then
      Break;
    Inc(Broken);
    { A second break would come before the next output. }
    if (WaitForDebugEvent(Port, Event, EventTimeout) = ErrorNone) then
    begin
      if Event.Kind = DebugEventBreakRequested then
        Inc(Extra)
      else if Event.Kind = DebugEventOutput then
        Inc(Outputs);
      ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
    end;
  end;
  Check(Format('breaks among its output events are each told (%d of %d)', [Broken, BreakRounds]),
    Broken = BreakRounds);
  Check('half of them asked for while an output event was pending', PendingAsked);
  Check(Format('and its output went on between them (%d events)', [Outputs]), Outputs >= BreakRounds);
  Check(Format('no break is told twice (%d more)', [Extra]), Extra = 0);
  EndRunningCopy(Port, Process, ProcessId);
end;

{ --- Attaching a running program -------------------------------------------------- }

procedure TestAttach;
var
  Port: Int64;
  Process: Int64;
  ProcessId: QWord;
  Event: TDebugEvent;
  Context: TDebugContext;
  MainThreadId: QWord;
  Libraries: Integer;
  ReadHandle, WriteHandle: Int64;
  Options: TProcessOptions;
  Arguments: array[0..2] of PChar;
  Buffer: array[0..15] of Char;
begin
  CreatePipe(ReadHandle, WriteHandle);
  DefaultProcessOptions(Options);
  Options.OutputHandle := WriteHandle;
  Arguments[0] := ProgramPath;
  Arguments[1] := '--sleep';
  Arguments[2] := nil;
  Process := StartProgram(ProgramPath, @Arguments[0], Options);
  CloseHandle(WriteHandle);
  if Process < 0 then
  begin
    Check('a sleeping program is started', False);
    Exit;
  end;
  KernelRead(ReadHandle, @Buffer[0], SizeOf(Buffer));
  ProcessId := QWord(ProcessIdOf(Process));
  Port := CreateDebugPort(0);
  Check('it is attached', AttachDebugPort(Port, ProcessId) = ErrorNone);
  Check('a second debugger is refused', AttachDebugPort(CreateDebugPort(0), ProcessId) = ErrorBusy);
  Check('its start is made up', (WaitForDebugEvent(Port, Event, EventTimeout) = ErrorNone) and
    (Event.Kind = DebugEventProcessStarted) and ((Event.Flags and DebugEventSynthetic) <> 0));
  MainThreadId := Event.ThreadId;
  Check('its registers are read while held', GetThreadContext(Port, MainThreadId, Context) = ErrorNone);
  ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  Libraries := 0;
  while WaitForDebugEvent(Port, Event, 300) = ErrorNone do
  begin
    if Event.Kind = DebugEventModuleLoaded then
      Inc(Libraries);
    ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
  end;
  Check('its libraries are made up', Libraries > 0);
  Check('it is let go', DetachDebugPort(Port, ProcessId) = ErrorNone);
  Check('and no longer reachable', ReadProcessMemory(Port, ProcessId, OwnLoadBias, @Buffer[0], 1) < 0);
  TerminateProgram(ProcessId, 15);
  Check('it runs on and ends', WaitForProgram(Process) = 15);
  CloseHandle(ReadHandle);
  CloseHandle(Process);
  CloseHandle(Port);
end;

begin
  if ParamStr(1) = '--debuggee' then
    RunDebuggee;
  if ParamStr(1) = '--spin' then
    RunSpinner;
  if ParamStr(1) = '--sleep' then
    RunSleeper;
  if ParamStr(1) = '--attach' then
    RunAttacher;
  if ParamStr(1) = '--block' then
    RunBlocker;
  if ParamStr(1) = '--busy' then
    RunBusy;

  TestDebuggedProgram;
  TestBreak;
  TestBreakInBlockingCall;
  TestBreaksAmongEvents;
  TestAttach;
  WriteString(StandardOutput, Format('debugtest: %d checks, %d failed'#10, [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
  Halt(0);
end.
