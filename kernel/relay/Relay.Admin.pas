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
  /dev/relays (root only, mode 0600): the relays' kernel state for the
  drivers command and the Device Manager (CallControlHandleWithData,
  ControlRelay*): the list with each relay's state and counters,
  tracing on and off, reading the trace ring, ending a host on purpose
  (drivers restart), fault injection (drivers inject) and enabling a
  device marked failed. The worker does the restart and the enabling;
  these requests only ask. Also the driver index (ControlRelayListDrivers),
  a dual-mode driver's mode (ControlRelaySetMode, "NAME:user" or
  "NAME:kernel" in the command's Rules) and the interrupt to event
  latencies (ControlRelayLatency, ControlRelayLatencyClear).
}
unit Relay.Admin;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

procedure CreateRelayAdminDevice;

type
  TGpioSimulatorPull = function(var Line: TAbiRelayGpioSimulator): LongInt;

{ The GPIO simulator's line pulls for the tests (ControlRelayGpioSimulator),
  set by its driver (Drivers.GpioSimulator) when it registers. }
procedure SetGpioSimulatorPull(Pull: TGpioSimulatorPull);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Events,
  Io.Manager,
  Relay.Types,
  Relay.Options,
  Relay.Registry,
  Relay.BusRing,
  Relay.UsbStreams,
  Relay.Index,
  Io.EventLatency,
  Relay.Trace;

var
  GpioSimulatorPull: TGpioSimulatorPull;

procedure SetGpioSimulatorPull(Pull: TGpioSimulatorPull);
begin
  GpioSimulatorPull := Pull;
end;

type
  PAbiDriverIndexList = ^TAbiDriverIndexList;
  PAbiEventLatencyList = ^TAbiEventLatencyList;

function StateOf(Relay: PRelay): LongWord;
begin
  case Relay^.Phase of
    PhaseWaitingForService: Result := RelayStateWaitingForService;
    PhaseRunning, PhaseProgram: Result := RelayStateRunning;
    PhaseRestartDelay: Result := RelayStateRecovering;
    PhaseFailed: Result := RelayStateFailed;
    PhaseRemoved: Result := RelayStateRemoved;
    PhaseWaitingForDriver: Result := RelayStateWaitingForDriver;
  else
    Result := RelayStateStarting;
  end;
end;

procedure DescribeRelay(Relay: PRelay; out Status: TAbiRelayStatus);
begin
  FillMemory(@Status, SizeOf(Status), 0);
  Status.RelayId := Relay^.Id;
  Status.State := StateOf(Relay);
  Status.Generation := Relay^.Generation;
  Status.Restarts := Relay^.Restarts;
  Status.HostProcessId := Relay^.HostProcessId;
  Status.Submitted := Relay^.Counters.Submitted;
  Status.Completed := Relay^.Counters.Completed;
  Status.Cancelled := Relay^.Counters.Cancelled;
  Status.Abandoned := Relay^.Counters.Abandoned;
  Status.Replayed := Relay^.Counters.Replayed;
  Status.Violations := Relay^.Counters.Violations;
  Status.DeadlinesMissed := Relay^.Counters.DeadlinesMissed;
  Status.Interrupts := Relay^.Counters.Interrupts;
  Status.TraceOn := Ord(Relay^.Trace.IsOn);
  CopyText(@Status.DriverName[0], @Relay^.DriverName[0], DriverNameLength);
  CopyText(@Status.DeviceName[0], @Relay^.DeviceName[0], DriverNameLength);
  CopyText(@Status.Rules[0], @Relay^.Rules[0], RelayRulesLength);
  Status.NodeId := Relay^.NodeId;
  Status.BusKind := Relay^.BusKind;
  Status.DualMode := Ord(Relay^.DualMode);
  if Relay^.BusKind = DriverBusUsbInterface then
  begin
    ReadBusCounters(Relay, Status.Transfers, Status.TransfersFailed, Status.ReportsDropped);
    ReadStreamCounters(Relay, Status.IsochronousPackets, Status.IsochronousPacketsLost);
  end
  else if Relay^.BusKind <> DriverBusResources then
    ReadBusCounters(Relay, Status.Transfers, Status.TransfersFailed, Status.ReportsDropped);
  Status.GrantKinds := Relay^.GrantKinds;
  Status.Refused := Relay^.Refused;
  Status.GpioCalls := Relay^.GpioCalls;
  Status.AcpiEvaluations := Relay^.AcpiEvaluations;
  Status.AcpiRefused := Relay^.AcpiRefused;
  Status.Notifications := Relay^.Notifications;
end;

function ListDrivers(var Request: TIoRequest): LongInt;
begin
  if Request.Length < SizeOf(TAbiDriverIndexList) then
    Exit(ErrorInvalidArgument);
  ListIndexedDrivers(PAbiDriverIndexList(Request.Buffer)^);
  Result := ErrorNone;
end;

function ListLatencies(var Request: TIoRequest): LongInt;
begin
  if Request.Length < SizeOf(TAbiEventLatencyList) then
    Exit(ErrorInvalidArgument);
  ReadLatencies(PAbiEventLatencyList(Request.Buffer)^);
  Result := ErrorNone;
end;

function SetMode(var Request: TIoRequest): LongInt;
var
  Command: TAbiRelayCommand;
begin
  if Request.Length < SizeOf(TAbiRelayCommand) then
    Exit(ErrorInvalidArgument);
  CopyMemory(@Command, Request.Buffer, SizeOf(Command));
  Command.Rules[RelayRulesLength - 1] := #0;
  if not SetDriverModeFromText(@Command.Rules[0]) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

function ListRelays(var Request: TIoRequest): LongInt;
var
  List: ^TAbiRelayList;
  Index: LongWord;
begin
  if Request.Length < SizeOf(TAbiRelayList) then
    Exit(ErrorInvalidArgument);
  List := Request.Buffer;
  FillMemory(List, SizeOf(TAbiRelayList), 0);
  Index := 0;
  while (Index < RelayCount) and (Index < RelayMaximumListed) do
  begin
    DescribeRelay(RelayAt(Index), List^.Relays[Index]);
    Inc(Index);
  end;
  List^.Count := Index;
  Result := ErrorNone;
end;

function CommandOf(var Request: TIoRequest; out Command: TAbiRelayCommand; out Relay: PRelay): LongInt;
begin
  Relay := nil;
  if Request.Length < SizeOf(TAbiRelayCommand) then
    Exit(ErrorInvalidArgument);
  CopyMemory(@Command, Request.Buffer, SizeOf(Command));
  Command.Rules[RelayRulesLength - 1] := #0;
  Relay := RelayById(Command.RelayId);
  if Relay = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
end;

function ReadRelayTrace(var Request: TIoRequest): LongInt;
var
  Read: ^TAbiRelayTraceRead;
  Relay: PRelay;
begin
  if Request.Length < SizeOf(TAbiRelayTraceRead) then
    Exit(ErrorInvalidArgument);
  Read := Request.Buffer;
  Relay := RelayById(Read^.RelayId);
  if Relay = nil then
    Exit(ErrorNotFound);
  ReadTrace(Relay^.Trace, Read^);
  Result := ErrorNone;
end;

function DispatchControl(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Command: TAbiRelayCommand;
  Relay: PRelay;
begin
  if Request.Buffer = nil then
    Exit(ErrorInvalidArgument);
  case Request.ControlCode of
    ControlRelayList: Exit(ListRelays(Request));
    ControlRelayReadTrace: Exit(ReadRelayTrace(Request));
    ControlRelayListDrivers: Exit(ListDrivers(Request));
    ControlRelayLatency: Exit(ListLatencies(Request));
    ControlRelaySetMode: Exit(SetMode(Request));
    ControlRelayGpioSimulator:
      begin
        if Request.Length < SizeOf(TAbiRelayGpioSimulator) then
          Exit(ErrorInvalidArgument);
        if not Assigned(GpioSimulatorPull) then
          Exit(ErrorUnsupported);
        Exit(GpioSimulatorPull(PAbiRelayGpioSimulator(Request.Buffer)^));
      end;
    ControlRelayLatencyClear:
      begin
        ClearLatencies;
        Exit(ErrorNone);
      end;
  end;
  Result := CommandOf(Request, Command, Relay);
  if Result <> ErrorNone then
    Exit;
  case Request.ControlCode of
    ControlRelayTrace: SetTraceOn(Relay^.Trace, Command.Value <> 0);
    ControlRelayRestart: Relay^.RestartAsked := True;
    ControlRelayEnable: Relay^.EnableAsked := True;
    ControlRelayInject:
      if not SetInjectionRules(Relay, @Command.Rules[0]) then
        Exit(ErrorInvalidArgument);
  else
    Exit(ErrorUnsupported);
  end;
  SignalEvent(Relay^.Work);
end;

procedure CreateRelayAdminDevice;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionControl] := @DispatchControl;
  CreateDevice(CreateDriver('relays', Dispatch), 'relays', DeviceKindCharacter, $180, 0);
end;

end.
