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
  drivers - the user-mode drivers' relays (/dev/relays, root only)

  ID is a relay's number, its device's name or its driver's name.

  drivers [list]                   every relay: its device, driver, state,
                                   generation, restarts, host process and
                                   request counters
  drivers trace ID on|off          turns the relay's trace ring on or off
  drivers trace ID show            prints what the trace ring holds
  drivers restart ID               ends the driver's host on purpose; the
                                   relay starts a new one (not counted as
                                   a failure)
  drivers inject ID RULES          fault injection, as driver.inject=
                                   (crash-every=S, hang-at=MESSAGE,
                                   request-fail=N, interrupt-lose=N,
                                   interrupt-spurious=N; clear or ""
                                   clears)
  drivers enable ID                starts a device marked failed again

  Exit status 1 on an error. The subcommands are those of the Device
  Manager design's drivers command (driver-framework-device-manager.md,
  "The command line"), which takes this one's place with /dev/devices.
}
program drivers;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel;

const
  RelaysPath = '/dev/relays';

var
  Relays: Int64;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'drivers: ', Text);
  Halt(1);
end;

function Call(Code: QWord; Data: Pointer; Bytes: QWord; Direction: LongWord): Int64;
begin
  Result := KernelControlHandleWithData(Relays, Code, Data, Bytes, Direction);
end;

function StateName(State: LongWord): string;
begin
  case State of
    RelayStateWaitingForService: Result := 'waiting for the service';
    RelayStateStarting: Result := 'starting';
    RelayStateRunning: Result := 'running';
    RelayStateRecovering: Result := 'recovering';
    RelayStateFailed: Result := 'failed';
  else
    Result := 'unknown';
  end;
end;

procedure List;
var
  Relay: TAbiRelayList;
  Index: LongInt;
  Status: ^TAbiRelayStatus;
  Result: Int64;
begin
  Relay := Default(TAbiRelayList);
  Result := Call(ControlRelayList, @Relay, SizeOf(Relay), ControlDataOut);
  if Result < 0 then
    Fail(Format('cannot list the relays (error %d)', [-Result]));
  if Relay.Count = 0 then
  begin
    WriteLn('no user-mode drivers');
    Exit;
  end;
  for Index := 0 to LongInt(Relay.Count) - 1 do
  begin
    Status := @Relay.Relays[Index];
    WriteLn(Format('%d  /dev/%s  driver %s  %s  generation %d  restarts %d  host %d%s',
      [Status^.RelayId, StrPas(@Status^.DeviceName[0]), StrPas(@Status^.DriverName[0]), StateName(Status^.State),
      Status^.Generation, Status^.Restarts, Status^.HostProcessId, BoolToStr(Status^.TraceOn <> 0, '  traced', '')]));
    WriteLn(Format('   requests %d submitted, %d completed, %d cancelled, %d abandoned, %d replayed, ' +
      '%d past deadline; %d violations, %d interrupts',
      [Status^.Submitted, Status^.Completed, Status^.Cancelled, Status^.Abandoned, Status^.Replayed,
      Status^.DeadlinesMissed, Status^.Violations, Status^.Interrupts]));
    if Status^.Rules[0] <> #0 then
      WriteLn('   injecting ', StrPas(@Status^.Rules[0]));
  end;
end;

function TraceKindName(Kind: LongWord): string;
begin
  case Kind of
    RelayTraceControlSent: Result := 'sent';
    RelayTraceControlAnswered: Result := 'received';
    RelayTraceRequestSubmitted: Result := 'submitted';
    RelayTraceRequestCompleted: Result := 'completed';
    RelayTraceInterruptDelivered: Result := 'interrupt';
    RelayTraceInterruptAcknowledged: Result := 'acknowledged';
    RelayTraceGrantCall: Result := 'grant';
    RelayTraceFailure: Result := 'failure';
    RelayTraceRestart: Result := 'restart';
    RelayTraceViolation: Result := 'violation';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

procedure ShowTrace(Id: LongWord);
var
  Read: TAbiRelayTraceRead;
  Index: LongInt;
  Entry: ^TAbiRelayTraceEntry;
  Result: Int64;
  Next: LongWord;
begin
  Next := 0;
  repeat
    Read := Default(TAbiRelayTraceRead);
    Read.RelayId := Id;
    Read.Next := Next;
    Result := Call(ControlRelayReadTrace, @Read, SizeOf(Read), ControlDataIn or ControlDataOut);
    if Result < 0 then
      Fail(Format('cannot read the trace of relay %d (error %d)', [Id, -Result]));
    if Read.Lost > 0 then
      WriteLn(Format('(%d entries lost)', [Read.Lost]));
    for Index := 0 to LongInt(Read.Count) - 1 do
    begin
      Entry := @Read.Entries[Index];
      WriteLn(Format('%12.6f  %-12s %4d  request %x  value %d  status %d  length %d',
        [Entry^.Time / 1000000, TraceKindName(Entry^.Kind), Entry^.Detail, Entry^.RequestId, Entry^.Value,
        Entry^.Status, Entry^.Length]));
    end;
    Next := Read.Next;
  until Read.Count = 0;
end;

procedure Command(Code: QWord; Id: LongWord; Value: LongWord; const Rules: string);
var
  Request: TAbiRelayCommand;
  Result: Int64;
begin
  Request := Default(TAbiRelayCommand);
  Request.RelayId := Id;
  Request.Value := Value;
  if Length(Rules) >= RelayRulesLength then
    Fail('the rules are too long');
  StrPLCopy(@Request.Rules[0], Rules, RelayRulesLength - 1);
  Result := Call(Code, @Request, SizeOf(Request), ControlDataIn);
  if Result < 0 then
    Fail(Format('relay %d refused (error %d)', [Id, -Result]));
end;

{ A relay by its id, its device's name (relaytest, /dev/relaytest) or
  its driver's name. }
function RelayId(Position: LongInt): LongWord;
var
  Value: LongInt;
  Name: string;
  Relay: TAbiRelayList;
  Index: LongInt;
begin
  Name := ParamStr(Position);
  if TryStrToInt(Name, Value) then
  begin
    if Value <= 0 then
      Fail('not a relay id: ' + Name);
    Exit(LongWord(Value));
  end;
  if Copy(Name, 1, 5) = '/dev/' then
    Delete(Name, 1, 5);
  Relay := Default(TAbiRelayList);
  if Call(ControlRelayList, @Relay, SizeOf(Relay), ControlDataOut) < 0 then
    Fail('cannot list the relays');
  for Index := 0 to LongInt(Relay.Count) - 1 do
    if (StrPas(@Relay.Relays[Index].DeviceName[0]) = Name) or (StrPas(@Relay.Relays[Index].DriverName[0]) = Name) then
      Exit(Relay.Relays[Index].RelayId);
  Fail('no relay for ' + ParamStr(Position));
  Result := 0;
end;

var
  Verb: string;

begin
  Relays := KernelOpen(RelaysPath, OpenRead or OpenWrite);
  if Relays < 0 then
    Fail(Format('cannot open %s (error %d)', [RelaysPath, -Relays]));
  Verb := ParamStr(1);
  if (Verb = '') or (Verb = 'list') then
    List
  else if (Verb = 'trace') and (ParamCount = 3) and (ParamStr(3) = 'show') then
    ShowTrace(RelayId(2))
  else if (Verb = 'trace') and (ParamCount = 3) and ((ParamStr(3) = 'on') or (ParamStr(3) = 'off')) then
    Command(ControlRelayTrace, RelayId(2), Ord(ParamStr(3) = 'on'), '')
  else if (Verb = 'restart') and (ParamCount = 2) then
    Command(ControlRelayRestart, RelayId(2), 0, '')
  else if (Verb = 'enable') and (ParamCount = 2) then
    Command(ControlRelayEnable, RelayId(2), 0, '')
  else if (Verb = 'inject') and (ParamCount = 3) and (ParamStr(3) = 'clear') then
    Command(ControlRelayInject, RelayId(2), 0, '')
  else if (Verb = 'inject') and (ParamCount = 3) then
    Command(ControlRelayInject, RelayId(2), 0, ParamStr(3))
  else
    Fail('usage: drivers [list] | trace ID on|off|show | restart ID | inject ID RULES|clear | enable ID');
end.
