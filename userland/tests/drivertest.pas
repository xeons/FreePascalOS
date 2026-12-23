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
  drivertest: user-mode drivers in a running system (make
  user-mode-driver-test, with driver.test=on): the relay test device
  (/dev/relaytest) driven by /lib/drivers/relaytest/relaytest.so in a confined
  /bin/driverhost.

    - completion: echo, data written then read, a read held until an
      interrupt brings data, a delay;
    - deadlines: a delay longer than the request deadline is failed by
      the driver itself with ErrorTimedOut; a stalled request is failed
      by the relay and the driver restarted as hung;
    - cancel: a child holding a request is ended; the request is
      cancelled in the driver and the child ends at once;
    - crash and restart: the driver crashes on purpose; the request
      that crashed it and the handle survive, the generation goes up,
      the restart record keeps the interrupt count; under crash-every
      injection every echo of a busy loop still gets its answer;
    - permissions: the driver's sandbox refuses everything it tries
      (RelayTest.Probes); an ordinary user can open neither /dev/relays
      nor keep a connection to the driver service's port;
    - latency: the echo round trip, mean, median and 99th percentile.

  drivertest hold and drivertest unprivileged are its children.
  "drivertest: all N checks passed" at the end, exit status 1 on any
  failure.
}
program drivertest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Objects,
  Sys.Processes,
  Sys.Time;

const
  TestDevicePath = '/dev/relaytest';
  RelaysPath = '/dev/relays';
  LatencyRounds = 2000;

var
  Passed: LongInt = 0;
  Failed: LongInt = 0;

procedure Check(Condition: Boolean; const Name: string);
begin
  if Condition then
  begin
    Inc(Passed);
    WriteLn('drivertest: ok   ', Name);
  end
  else
  begin
    Inc(Failed);
    WriteLn('drivertest: FAIL ', Name);
  end;
end;

function OpenTestDevice: Int64;
begin
  Result := KernelOpen(TestDevicePath, OpenRead or OpenWrite);
end;

function Control(Handle: Int64; Code: LongWord; Argument: QWord): Int64;
begin
  Result := KernelControlHandle(Handle, Code, Argument);
end;

function Statistics(Handle: Int64): TAbiRelayClassStatistics;
begin
  Result := Default(TAbiRelayClassStatistics);
  KernelControlHandleWithData(Handle, ControlRelayClassStatistics, @Result, SizeOf(Result), ControlDataOut);
end;

function WaitForRunning(Handle: Int64; Milliseconds: QWord): Boolean;
var
  GiveUpAt: QWord;
begin
  GiveUpAt := UptimeMilliseconds + Milliseconds;
  repeat
    if Statistics(Handle).State = RelayStateRunning then
      Exit(True);
    SleepMilliseconds(20);
  until UptimeMilliseconds > GiveUpAt;
  Result := False;
end;

function WaitForGeneration(Handle: Int64; Generation: LongWord; Milliseconds: QWord): Boolean;
var
  GiveUpAt: QWord;
  Now: TAbiRelayClassStatistics;
begin
  GiveUpAt := UptimeMilliseconds + Milliseconds;
  repeat
    Now := Statistics(Handle);
    if (Now.Generation >= Generation) and (Now.State = RelayStateRunning) then
      Exit(True);
    SleepMilliseconds(20);
  until UptimeMilliseconds > GiveUpAt;
  Result := False;
end;

type
  THeldRead = class(TThread)
  public
    Device: Int64;
    Bytes: Int64;
    Data: array[0..15] of Byte;
    procedure Execute; override;
  end;

procedure THeldRead.Execute;
begin
  Bytes := KernelRead(Device, @Data[0], SizeOf(Data));
end;

procedure CheckCompletion(Handle: Int64);
var
  Text: string;
  Buffer: array[0..63] of Char;
  Bytes: Int64;
  Reader: THeldRead;
  Value: LongWord;
  Started: QWord;
begin
  Check(Control(Handle, ControlRelayTestEcho, 41) = 42, 'echo answers 42 to 41');
  Text := 'through the ring';
  Bytes := KernelWrite(Handle, @Text[1], Length(Text));
  Check(Bytes = Length(Text), 'a write is taken whole');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Bytes := KernelRead(Handle, @Buffer[0], SizeOf(Buffer));
  Check((Bytes = Length(Text)) and (StrPas(@Buffer[0]) = Text), 'the read gives the written bytes back');
  Reader := THeldRead.Create(True);
  Reader.Device := Handle;
  Reader.FreeOnTerminate := False;
  Reader.Start;
  SleepMilliseconds(200);
  Check(not Reader.Finished, 'a read without data is held by the driver');
  Check(Control(Handle, ControlRelayTestRaise, $1234ABCD) >= 0, 'the interrupt line is raised');
  Started := UptimeMilliseconds;
  while not Reader.Finished and (UptimeMilliseconds - Started < 2000) do
    SleepMilliseconds(5);
  Check(Reader.Finished, 'the held read completes after the interrupt');
  Reader.WaitFor;
  Move(Reader.Data[0], Value, 4);
  Check((Reader.Bytes = 4) and (Value = $1234ABCD), 'the read brings the raised value');
  Reader.Free;
  Check(Control(Handle, ControlRelayTestRecord, 0) >= 1, 'the driver counted the interrupt');
  Started := UptimeMilliseconds;
  Check(Control(Handle, ControlRelayTestDelay, 300) = 0, 'a delay of 300 ms completes');
  Check(UptimeMilliseconds - Started >= 290, 'and takes its time');
end;

procedure CheckDeadlines(Handle: Int64);
var
  Before: TAbiRelayClassStatistics;
  Started: QWord;
  Result: Int64;
begin
  Before := Statistics(Handle);
  Started := UptimeMilliseconds;
  Result := Control(Handle, ControlRelayTestDelay, 20000);
  Check(Result = -ErrorTimedOut, 'a delay past the deadline fails with ErrorTimedOut');
  Check(UptimeMilliseconds - Started < 5000, 'before the deadline is long gone');
  Check(Statistics(Handle).Generation = Before.Generation, 'a driver that keeps deadlines is not restarted');
  Started := UptimeMilliseconds;
  Result := Control(Handle, ControlRelayTestStall, 20000);
  Check(Result = -ErrorTimedOut, 'a stalled request is failed by the relay with ErrorTimedOut');
  Check(UptimeMilliseconds - Started < 6000, 'at its deadline');
  Check(WaitForGeneration(Handle, Before.Generation + 1, 15000), 'the hung driver is restarted');
  Check(Statistics(Handle).Abandoned > Before.Abandoned, 'the stalled request counts as abandoned');
end;

procedure CheckCancel(Handle: Int64);
var
  Options: TProcessOptions;
  Arguments: array[0..2] of PChar;
  Child: Int64;
  ExitCode: LongInt;
  Before: TAbiRelayClassStatistics;
  Started: QWord;
begin
  Before := Statistics(Handle);
  DefaultProcessOptions(Options);
  Arguments[0] := 'drivertest';
  Arguments[1] := 'hold';
  Arguments[2] := nil;
  Child := StartProgram('/bin/drivertest', @Arguments[0], Options);
  Check(Child >= 0, 'a child holding a request starts');
  if Child < 0 then
    Exit;
  SleepMilliseconds(500);
  Check(WaitForProgramWithTimeout(Child, 0, ExitCode) = ErrorTimedOut, 'the child waits on its request');
  Started := UptimeMilliseconds;
  TerminateProgram(ProcessIdOf(Child), 137);
  Check(WaitForProgramWithTimeout(Child, 3000, ExitCode) = ErrorNone, 'the child ends when it is ended');
  Check(UptimeMilliseconds - Started < 1500, 'at once: the driver took the cancel');
  CloseHandle(Child);
  SleepMilliseconds(100);
  Check(Statistics(Handle).Cancelled > Before.Cancelled, 'the driver completed the request as cancelled');
  Check(Statistics(Handle).Generation = Before.Generation, 'a cancel restarts nothing');
end;

procedure CheckCrash(Handle: Int64);
var
  Before: TAbiRelayClassStatistics;
  Counted: Int64;
begin
  Counted := Control(Handle, ControlRelayTestRecord, 0);
  Before := Statistics(Handle);
  Check(Control(Handle, ControlRelayTestCrash, 0) = 0, 'the request that crashed the driver completes');
  Check(Statistics(Handle).Generation = Before.Generation + 1, 'the generation went up');
  Check(Statistics(Handle).Restarts > Before.Restarts, 'the relay counts the restart');
  Check(Control(Handle, ControlRelayTestEcho, 7) = 8, 'the handle works across the restart');
  Check(Control(Handle, ControlRelayTestRecord, 0) = Counted, 'the restart record kept the interrupt count');
end;

function RelayIdOfTestDevice(Relays: Int64): LongWord;
var
  List: TAbiRelayList;
  Index: LongInt;
begin
  Result := 0;
  List := Default(TAbiRelayList);
  if KernelControlHandleWithData(Relays, ControlRelayList, @List, SizeOf(List), ControlDataOut) < 0 then
    Exit;
  for Index := 0 to LongInt(List.Count) - 1 do
    if StrPas(@List.Relays[Index].DeviceName[0]) = 'relaytest' then
      Exit(List.Relays[Index].RelayId);
end;

function Inject(Relays: Int64; Id: LongWord; const Rules: string): Boolean;
var
  Command: TAbiRelayCommand;
begin
  Command := Default(TAbiRelayCommand);
  Command.RelayId := Id;
  StrPLCopy(@Command.Rules[0], Rules, RelayRulesLength - 1);
  Result := KernelControlHandleWithData(Relays, ControlRelayInject, @Command, SizeOf(Command), ControlDataIn) >= 0;
end;

procedure CheckCrashEvery(Handle: Int64);
var
  Relays: Int64;
  Id: LongWord;
  Before: TAbiRelayClassStatistics;
  Started: QWord;
  Rounds: LongInt;
  Wrong: LongInt;
begin
  Relays := KernelOpen(RelaysPath, OpenRead or OpenWrite);
  Check(Relays >= 0, 'root opens /dev/relays');
  if Relays < 0 then
    Exit;
  Id := RelayIdOfTestDevice(Relays);
  Check(Id <> 0, '/dev/relays lists the test device');
  Before := Statistics(Handle);
  Check(Inject(Relays, Id, 'crash-every=1'), 'crash-every=1 is injected');
  Started := UptimeMilliseconds;
  Rounds := 0;
  Wrong := 0;
  while UptimeMilliseconds - Started < 5000 do
  begin
    if Control(Handle, ControlRelayTestEcho, Rounds) <> Rounds + 1 then
      Inc(Wrong);
    Inc(Rounds);
  end;
  Check(Inject(Relays, Id, ''), 'the injection is cleared');
  Check(Wrong = 0, Format('every one of %d echoes was answered across the crashes (%d wrong)', [Rounds, Wrong]));
  Check(Statistics(Handle).Generation >= Before.Generation + 3, Format('the driver crashed and came back (%d times)',
    [Statistics(Handle).Generation - Before.Generation]));
  Check(WaitForRunning(Handle, 10000), 'it runs again');
  Check(Statistics(Handle).State <> RelayStateFailed, 'injected crashes do not mark the device failed');
  CloseHandle(Relays);
end;

procedure CheckPermissions(Handle: Int64);
var
  Options: TProcessOptions;
  Identity: TAbiProcessIdentity;
  Arguments: array[0..2] of PChar;
  Child: Int64;
  ExitCode: LongInt;
begin
  Check(Control(Handle, ControlRelayTestProbe, 0) = RelayProbeAll,
    Format('the host''s sandbox refuses everything probed (%x of %x)',
    [Control(Handle, ControlRelayTestProbe, 0), RelayProbeAll]));
  DefaultProcessOptions(Options);
  Identity := Default(TAbiProcessIdentity);
  Identity.UserId := 65534;
  Identity.GroupId := 65534;
  Options.Identity := @Identity;
  Arguments[0] := 'drivertest';
  Arguments[1] := 'unprivileged';
  Arguments[2] := nil;
  Child := StartProgram('/bin/drivertest', @Arguments[0], Options);
  Check(Child >= 0, 'a child as nobody starts');
  if Child < 0 then
    Exit;
  Check(WaitForProgramWithTimeout(Child, 10000, ExitCode) = ErrorNone, 'it ends');
  Check(ExitCode = 0, Format('nobody cannot open /dev/relays nor keep the drivers port (%d)', [ExitCode]));
  CloseHandle(Child);
end;

procedure MeasureLatency(Handle: Int64);
var
  Times: array of QWord;
  Index: LongInt;
  Started: QWord;
  Total: QWord;
  Wrong: LongInt;
  Swap: QWord;
  Sorted: Boolean;
  Gap: LongInt;
begin
  SetLength(Times, LatencyRounds);
  Total := 0;
  Wrong := 0;
  for Index := 0 to LatencyRounds - 1 do
  begin
    Started := MonotonicNanoseconds;
    if Control(Handle, ControlRelayTestEcho, Index) <> Index + 1 then
      Inc(Wrong);
    Times[Index] := MonotonicNanoseconds - Started;
    Inc(Total, Times[Index]);
  end;
  Gap := LatencyRounds;
  repeat
    Gap := (Gap * 10) div 13;
    if Gap < 1 then
      Gap := 1;
    Sorted := True;
    for Index := 0 to LatencyRounds - 1 - Gap do
      if Times[Index] > Times[Index + Gap] then
      begin
        Swap := Times[Index];
        Times[Index] := Times[Index + Gap];
        Times[Index + Gap] := Swap;
        Sorted := False;
      end;
  until (Gap = 1) and Sorted;
  Check(Wrong = 0, Format('%d echo round trips answered', [LatencyRounds]));
  WriteLn(Format('drivertest: latency echo round trip: mean %d us, median %d us, p99 %d us, best %d us (%d requests)',
    [Total div LatencyRounds div 1000, Times[LatencyRounds div 2] div 1000,
    Times[(LatencyRounds * 99) div 100] div 1000, Times[0] div 1000, LatencyRounds]));
end;

{ drivertest hold: holds a request until ended. }
procedure HoldForever;
var
  Handle: Int64;
begin
  Handle := OpenTestDevice;
  if Handle < 0 then
    Halt(2);
  Control(Handle, ControlRelayTestHold, 0);
  Halt(3);
end;

{ drivertest unprivileged: 0 when everything was refused. }
procedure TryUnprivileged;
var
  Handle: Int64;
  Channel: Int64;
  Buffer: array[0..63] of Byte;
  Length: QWord;
  Handles: array[0..3] of Int64;
  HandleCount: QWord;
  Code: LongInt;
  Status: LongInt;
begin
  Code := 0;
  Handle := KernelOpen(RelaysPath, OpenRead or OpenWrite);
  if Handle >= 0 then
    Code := Code or 1;
  Handle := KernelOpen(RelaysPath, OpenRead);
  if Handle >= 0 then
    Code := Code or 2;
  Channel := ConnectPort(DriverServicePortName);
  if Channel >= 0 then
  begin
    Status := WaitForMessage(Channel, @Buffer[0], SizeOf(Buffer), Length, Handles, HandleCount, 2000);
    { Only root's connection is kept: this one is closed. }
    if Status <> ErrorBrokenPipe then
      Code := Code or 4;
  end;
  Halt(Code);
end;

var
  Handle: Int64;

begin
  if ParamStr(1) = 'hold' then
    HoldForever;
  if ParamStr(1) = 'unprivileged' then
    TryUnprivileged;
  Handle := OpenTestDevice;
  Check(Handle >= 0, 'opens ' + TestDevicePath);
  if Handle < 0 then
  begin
    WriteLn('drivertest: no test device (boot with driver.test=on)');
    Halt(1);
  end;
  Check(WaitForRunning(Handle, 30000), 'the test driver runs in its host');
  if Failed = 0 then
  begin
    CheckCompletion(Handle);
    CheckCancel(Handle);
    CheckDeadlines(Handle);
    CheckCrash(Handle);
    CheckPermissions(Handle);
    CheckCrashEvery(Handle);
    MeasureLatency(Handle);
  end;
  CloseHandle(Handle);
  if Failed = 0 then
    WriteLn(Format('drivertest: all %d checks passed', [Passed]))
  else
  begin
    WriteLn(Format('drivertest: %d of %d checks failed', [Failed, Passed + Failed]));
    Halt(1);
  end;
end.
