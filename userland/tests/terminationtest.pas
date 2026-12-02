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
  terminationtest - checks termination handlers (Sys.Termination)

  terminationtest

  Run by coretest. Starts copies of itself and asks them to end: one
  with a handler tidies up (removes its run file) and ends with its own
  status; one without ends at once (143), as does one asked for a kind
  it has no handler for (129); a forced end ends one with a handler
  without running it (137); a handler that hangs neither keeps a forced
  end from ending its program nor a second request after the grace
  period (143), while a second request within it does nothing; a
  handler that carries on answers, so a later request is a new one; a
  handler that passes the request on lets the program end with the
  usual status; a handler of an object; a handler removed again; and,
  on a pseudo-terminal, Ctrl-C and the hang-up taken by handlers and a
  new size heard by a resize handler.

  The copies (the options below) say "ready" once their handler is in:

    --handle KINDS STATUS FILE   makes FILE (its run file); a handler of
                                 KINDS (i: interrupt, t: terminate, h:
                                 hang-up) says "cleanup KIND REASON",
                                 removes FILE and ends with STATUS
    --method STATUS              a handler of an object for terminate
                                 says "method REASON", ends with STATUS
    --hang                       the handler says "hanging" and never
                                 returns
    --carry-on                   the handler says "carried on N" and
                                 returns True
    --pass                       the handler says "passed" and returns
                                 False
    --removed                    adds a handler and removes it again
    --plain                      no handler
    --resize                     a resize handler says "resized ROWS
                                 COLUMNS" and ends the program

  Each check prints a line; the exit status is 1 if any failed.
}
program TerminationTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Kernel,
  Sys.Notifications,
  Sys.Objects,
  Sys.Processes,
  Sys.PseudoTerminals,
  Sys.Streams,
  Sys.TerminalResizes,
  Sys.Termination,
  Sys.Time;

const
  ProgramPath = '/bin/terminationtest';
  RunFilePath = 'terminationtest.run';
  ChildTimeout = 10000;
  { Long enough for a child that is not going to end to have ended. }
  StillRunningMilliseconds = 500;
  StatusOutright = 137;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteString(StandardOutput, Format('terminationtest: pass: %s'#10, [PChar(Name)]))
  else
  begin
    WriteString(StandardOutput, Format('terminationtest: FAIL: %s'#10, [PChar(Name)]));
    Inc(Failures);
  end;
  FlushStream(StandardOutput);
end;

procedure Note(const Text: string);
begin
  WriteString(StandardOutput, Format('terminationtest: %s'#10, [PChar(Text)]));
  FlushStream(StandardOutput);
end;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, Format('%s'#10, [PChar(Text)]));
  FlushStream(StandardOutput);
end;

{ --- The copies ------------------------------------------------------- }

var
  CarriedOn: LongInt = 0;

procedure SleepForever;
begin
  repeat
    SleepMilliseconds(1000);
  until False;
end;

function KindsOf(const Letters: string): TTerminationKinds;
begin
  Result := [];
  if Pos('i', Letters) > 0 then
    Include(Result, TerminationInterrupt);
  if Pos('t', Letters) > 0 then
    Include(Result, TerminationTerminate);
  if Pos('h', Letters) > 0 then
    Include(Result, TerminationHangUp);
end;

function CleanUpAndEnd(const Request: TTerminationRequest): Boolean;
begin
  Say(Format('cleanup %s %s', [TerminationKindName(Request.Kind), EndReasonName(Request.Reason)]));
  RemovePath(PChar(ParamStr(4)));
  Halt(StrToIntDef(ParamStr(3), 0));
  Result := True;
end;

function HangForever(const Request: TTerminationRequest): Boolean;
begin
  Say('hanging');
  SleepForever;
  Result := True;
end;

function CarryOn(const Request: TTerminationRequest): Boolean;
begin
  Inc(CarriedOn);
  Say(Format('carried on %d', [CarriedOn]));
  Result := True;
end;

function PassOn(const Request: TTerminationRequest): Boolean;
begin
  Say('passed');
  Result := False;
end;

procedure SayResized(Rows, Columns: LongInt);
begin
  Say(Format('resized %d %d', [Rows, Columns]));
  Halt(0);
end;

type
  TTidyObject = class
    Status: LongInt;
    function EndRequested(const Request: TTerminationRequest): Boolean;
  end;

function TTidyObject.EndRequested(const Request: TTerminationRequest): Boolean;
begin
  Say('method ' + EndReasonName(Request.Reason));
  Halt(Status);
  Result := True;
end;

procedure RunHandlingCopy;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(ParamStr(4)), OpenWrite or OpenCreate or OpenTruncate);
  if Handle >= 0 then
    CloseFile(Handle);
  AddTerminationHandler(@CleanUpAndEnd, KindsOf(ParamStr(2)));
  Say('ready');
  SleepForever;
end;

procedure RunMethodCopy;
var
  Tidy: TTidyObject;
begin
  Tidy := TTidyObject.Create;
  Tidy.Status := StrToIntDef(ParamStr(2), 0);
  AddTerminationHandler(@Tidy.EndRequested, [TerminationTerminate]);
  Say('ready');
  SleepForever;
end;

procedure RunCopyWith(Handler: TTerminationHandler);
begin
  AddTerminationHandler(Handler, AllTerminationKinds);
  Say('ready');
  SleepForever;
end;

procedure RunRemovedCopy;
begin
  AddTerminationHandler(@CarryOn);
  RemoveTerminationHandler(@CarryOn);
  if TakenNotifications = 0 then
    Say('ready');
  SleepForever;
end;

procedure RunResizeCopy;
begin
  SetTerminalResizeHandler(@SayResized);
  Say('ready');
  SleepMilliseconds(ChildTimeout);
  Halt(99);
end;

{ --- Starting copies and reading what they say ------------------------ }

var
  ChildOutput: Int64 = NoHandle;
  ChildOutputWriteEnd: Int64 = NoHandle;
  ChildSaid: string = '';

procedure OpenChildOutput;
begin
  CreatePipe(ChildOutput, ChildOutputWriteEnd);
  ChildSaid := '';
end;

procedure CloseChildOutput;
begin
  CloseFile(ChildOutput);
  CloseFile(ChildOutputWriteEnd);
  ChildOutput := NoHandle;
  ChildOutputWriteEnd := NoHandle;
end;

{ Reads from Handle into ChildSaid until Part was said; False after
  ChildTimeout. }
function WaitUntilSaid(Handle: Int64; const Part: string): Boolean;
var
  Buffer: array[0..511] of Char;
  Got: Int64;
  Deadline: QWord;
  Text: string;
begin
  Deadline := UptimeMilliseconds + ChildTimeout;
  while Pos(Part, ChildSaid) = 0 do
  begin
    if UptimeMilliseconds > Deadline then
      Exit(False);
    if WaitForHandle(Handle, 100) <> ErrorNone then
      Continue;
    Got := ReadFile(Handle, @Buffer[0], SizeOf(Buffer));
    if Got <= 0 then
      Exit(Pos(Part, ChildSaid) > 0);
    SetString(Text, PChar(@Buffer[0]), Got);
    ChildSaid := ChildSaid + Text;
  end;
  Result := True;
end;

function StartCopy(const Arguments: array of string): Int64;
var
  Values: array[0..7] of PChar;
  Index: LongInt;
  Options: TProcessOptions;
begin
  Values[0] := ProgramPath;
  for Index := 0 to High(Arguments) do
    Values[Index + 1] := PChar(Arguments[Index]);
  Values[Length(Arguments) + 1] := nil;
  DefaultProcessOptions(Options);
  Options.OutputHandle := ChildOutputWriteEnd;
  Result := StartProgram(ProgramPath, @Values[0], Options);
end;

{ Starts a copy and waits until it is ready; -1 if it did not get there. }
function StartReadyCopy(const Arguments: array of string): Int64;
begin
  OpenChildOutput;
  Result := StartCopy(Arguments);
  if (Result >= 0) and not WaitUntilSaid(ChildOutput, 'ready') then
  begin
    Note('not ready: ' + ChildSaid);
    TerminateProgram(QWord(ProcessIdOf(Result)), StatusOutright);
  end;
end;

function StatusOf(Child: Int64): LongInt;
begin
  if WaitForProgramWithTimeout(Child, ChildTimeout, Result) <> ErrorNone then
    Result := -1;
  CloseHandle(Child);
end;

function StillRunning(Child: Int64): Boolean;
var
  Status: LongInt;
begin
  Result := WaitForProgramWithTimeout(Child, StillRunningMilliseconds, Status) = ErrorTimedOut;
end;

procedure Ask(Child: Int64; Reason: LongWord);
begin
  AskProcessToEnd(QWord(ProcessIdOf(Child)), Reason);
end;

procedure EndOutright(Child: Int64);
begin
  TerminateProgram(QWord(ProcessIdOf(Child)), StatusOutright);
end;

{ --- The checks --------------------------------------------------------- }

procedure TestHandledRequest;
var
  Child: Int64;
begin
  Child := StartReadyCopy(['--handle', 't', '42', RunFilePath]);
  Check('a program with a handler made its run file', PathExists(RunFilePath));
  Ask(Child, EndReasonAsked);
  Check('asked to end, it ends with its own status', StatusOf(Child) = 42);
  Check('its handler heard the kind and the reason', WaitUntilSaid(ChildOutput, 'cleanup terminate asked'));
  Check('and removed the run file', not PathExists(RunFilePath));
  CloseChildOutput;
end;

procedure TestNoHandler;
var
  Child: Int64;
  Started: QWord;
begin
  Child := StartReadyCopy(['--plain']);
  Started := UptimeMilliseconds;
  Ask(Child, EndReasonAsked);
  Check('a program without a handler ends at once (143)', (StatusOf(Child) = EndStatusRequested) and
    (UptimeMilliseconds - Started < EndRequestGraceMilliseconds));
  CloseChildOutput;

  Child := StartReadyCopy(['--handle', 'i', '42', RunFilePath]);
  Ask(Child, EndReasonHangUp);
  Check('a kind without a handler is left to the system (129)', StatusOf(Child) = EndStatusHangUp);
  Check('the handler of another kind did not run', Pos('cleanup', ChildSaid) = 0);
  RemovePath(RunFilePath);
  CloseChildOutput;

  Child := StartReadyCopy(['--removed']);
  Ask(Child, EndReasonAsked);
  Check('a handler removed again leaves the requests to the system', StatusOf(Child) = EndStatusRequested);
  CloseChildOutput;
end;

procedure TestForcedEnd;
var
  Child: Int64;
begin
  Child := StartReadyCopy(['--handle', 't', '42', RunFilePath]);
  EndOutright(Child);
  Check('a forced end ends a program with a handler at once', StatusOf(Child) = StatusOutright);
  Check('without running the handler', PathExists(RunFilePath) and (Pos('cleanup', ChildSaid) = 0));
  RemovePath(RunFilePath);
  CloseChildOutput;
end;

procedure TestHungHandler;
var
  Child: Int64;
begin
  Child := StartReadyCopy(['--hang']);
  Ask(Child, EndReasonAsked);
  Check('a handler that hangs is running', WaitUntilSaid(ChildOutput, 'hanging') and StillRunning(Child));
  Ask(Child, EndReasonAsked);
  Check('a second request within the grace period does not end it', StillRunning(Child));
  EndOutright(Child);
  Check('it does not keep a forced end from ending its program', StatusOf(Child) = StatusOutright);
  CloseChildOutput;

  Child := StartReadyCopy(['--hang']);
  Ask(Child, EndReasonInterrupt);
  WaitUntilSaid(ChildOutput, 'hanging');
  SleepMilliseconds(EndRequestGraceMilliseconds + StillRunningMilliseconds);
  Ask(Child, EndReasonInterrupt);
  Check('a second request after the grace period ends it at once (130)', StatusOf(Child) = EndStatusInterrupted);
  CloseChildOutput;
end;

procedure TestCarryingOn;
var
  Child: Int64;
begin
  Child := StartReadyCopy(['--carry-on']);
  Ask(Child, EndReasonAsked);
  Check('a handler may carry on', WaitUntilSaid(ChildOutput, 'carried on 1') and StillRunning(Child));
  SleepMilliseconds(EndRequestGraceMilliseconds + StillRunningMilliseconds);
  Ask(Child, EndReasonAsked);
  Check('having answered, a later request is a new one', WaitUntilSaid(ChildOutput, 'carried on 2') and
    StillRunning(Child));
  EndOutright(Child);
  StatusOf(Child);
  CloseChildOutput;

  Child := StartReadyCopy(['--pass']);
  Ask(Child, EndReasonServiceStop);
  Check('a request no handler dealt with ends the program with its status', StatusOf(Child) = EndStatusRequested);
  Check('after the handler passed it on', WaitUntilSaid(ChildOutput, 'passed'));
  CloseChildOutput;

  Child := StartReadyCopy(['--method', '44']);
  Ask(Child, EndReasonShutdown);
  Check('a handler of an object', (StatusOf(Child) = 44) and WaitUntilSaid(ChildOutput, 'method shutdown'));
  CloseChildOutput;
end;

procedure TestTerminal;
var
  Terminal: TAbiPseudoTerminal;
  Arguments: array[0..5] of PChar;
  Child: Int64;
  Interrupt: Char;
begin
  if CreatePseudoTerminal(25, 80, Terminal) <> ErrorNone then
  begin
    Check('a pseudo-terminal', False);
    Exit;
  end;
  ChildSaid := '';
  Arguments[0] := ProgramPath;
  Arguments[1] := '--handle';
  Arguments[2] := 'i';
  Arguments[3] := '42';
  Arguments[4] := RunFilePath;
  Arguments[5] := nil;
  Child := StartOnTerminal(ProgramPath, @Arguments[0], Terminal.TerminalHandle);
  WaitUntilSaid(Terminal.OutputHandle, 'ready');
  Interrupt := #3;
  WriteFile(Terminal.InputHandle, @Interrupt, 1);
  Check('Ctrl-C taken by a handler, the program ends with its own status', StatusOf(Child) = 42);
  Check('the handler heard the interrupt', WaitUntilSaid(Terminal.OutputHandle, 'cleanup interrupt interrupt'));

  ChildSaid := '';
  Arguments[1] := '--resize';
  Arguments[2] := nil;
  Child := StartOnTerminal(ProgramPath, @Arguments[0], Terminal.TerminalHandle);
  WaitUntilSaid(Terminal.OutputHandle, 'ready');
  KernelControlHandle(Terminal.InputHandle, ControlSetConsoleSize, (30 shl 16) or 100);
  Check('a resize handler hears the new size', (StatusOf(Child) = 0) and
    WaitUntilSaid(Terminal.OutputHandle, 'resized 30 100'));

  ChildSaid := '';
  Arguments[1] := '--handle';
  Arguments[2] := 'h';
  Arguments[3] := '43';
  Child := StartOnTerminal(ProgramPath, @Arguments[0], Terminal.TerminalHandle);
  WaitUntilSaid(Terminal.OutputHandle, 'ready');
  CloseHandle(Terminal.TerminalHandle);
  CloseHandle(Terminal.InputHandle);
  CloseHandle(Terminal.OutputHandle);
  Check('the hang-up taken by a handler, the program ends with its own status', StatusOf(Child) = 43);
  Check('and the handler removed the run file', not PathExists(RunFilePath));
end;

begin
  if ParamStr(1) = '--handle' then
    RunHandlingCopy;
  if ParamStr(1) = '--method' then
    RunMethodCopy;
  if ParamStr(1) = '--hang' then
    RunCopyWith(@HangForever);
  if ParamStr(1) = '--carry-on' then
    RunCopyWith(@CarryOn);
  if ParamStr(1) = '--pass' then
    RunCopyWith(@PassOn);
  if ParamStr(1) = '--removed' then
    RunRemovedCopy;
  if ParamStr(1) = '--plain' then
  begin
    Say('ready');
    SleepForever;
  end;
  if ParamStr(1) = '--resize' then
    RunResizeCopy;

  TestHandledRequest;
  TestNoHandler;
  TestForcedEnd;
  TestHungHandler;
  TestCarryingOn;
  TestTerminal;
  WriteString(StandardOutput, Format('terminationtest: %d checks, %d failed'#10, [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
  Halt(0);
end.
