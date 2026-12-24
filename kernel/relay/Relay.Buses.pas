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
  The relay's buses: what a bus's side of the relay (USB's, in
  kernel/drivers/usb: Relay.UsbDevices, Relay.UsbRaw, Relay.Rematching)
  registers, so the relay's core (Relay.Devices, Relay.Service,
  Relay.I2cDevices) names none of it.

  - The USB bus: the Device Manager's binding queries and /dev/usb raw
    access made with /dev/relays, a user-mode only driver's description
    when the driver service registers it, rematching (started with the
    service, asked again when the index is complete).
  - Relays by node: each bus that binds nodes to relays (USB, I2C) adds
    its lookup; RelayOfNode asks them in the order they were added.

  Registered before the relay's start (InitializeUserModeDrivers): USB's
  from the built-in table, I2C's as its bindings are first made.
}
unit Relay.Buses;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types,
  Relay.Index;

type
  TRelayUsbOperations = record
    { With /dev/relays (Relay.Devices.InitializeUserModeDrivers): the
      binding queries, then (after the service and the admin device)
      the raw access device. }
    InstallBindingQueries: procedure;
    CreateRawDevice: procedure;
    { A user-mode only USB driver the driver service registered. }
    RegisterUserModeDriver: procedure(Driver: PIndexedDriver);
    { With the relay service's start; again when the index is complete. }
    StartRematching: procedure;
    AskForRematching: procedure;
  end;

  TRelayNodeLookup = function(NodeId: QWord): PRelay;

procedure RegisterRelayUsbBus(constref Operations: TRelayUsbOperations);
{ The relay core's side (all nil without a USB bus). }
function RelayUsbBus: TRelayUsbOperations;

{ A bus's relays by node. At most MaximumNodeLookups; once each. }
procedure AddRelayNodeLookup(Lookup: TRelayNodeLookup);
{ The relay bound to node NodeId on any bus, nil if none. }
function RelayOfNode(NodeId: QWord): PRelay;
{ The Device Manager's queries (Io.DeviceQueries' DescribeUserModeBinding):
  the user-mode part of node NodeId's binding. }
procedure DescribeRelayBinding(NodeId: QWord; var Binding: TAbiDeviceBinding);

implementation

uses
  Runtime.Atomic;

const
  MaximumNodeLookups = 4;

var
  UsbBus: TRelayUsbOperations;
  Lookups: array[0..MaximumNodeLookups - 1] of TRelayNodeLookup;
  LookupCount: LongInt;

procedure RegisterRelayUsbBus(constref Operations: TRelayUsbOperations);
begin
  UsbBus := Operations;
end;

function RelayUsbBus: TRelayUsbOperations;
begin
  Result := UsbBus;
end;

procedure AddRelayNodeLookup(Lookup: TRelayNodeLookup);
begin
  if LookupCount < MaximumNodeLookups then
  begin
    Lookups[LookupCount] := Lookup;
    { Published after the slot is filled: readers look only below it. }
    FullMemoryBarrier;
    Inc(LookupCount);
  end;
end;

function RelayOfNode(NodeId: QWord): PRelay;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to LookupCount - 1 do
  begin
    Result := Lookups[Index](NodeId);
    if Result <> nil then
      Exit;
  end;
end;

procedure DescribeRelayBinding(NodeId: QWord; var Binding: TAbiDeviceBinding);
var
  Relay: PRelay;
begin
  Relay := RelayOfNode(NodeId);
  if Relay = nil then
    Exit;
  Binding.DriverMode := DeviceDriverModeUser;
  Binding.RelayId := Relay^.Id;
  case Relay^.Phase of
    PhaseRunning, PhaseProgram: Binding.RelayState := RelayStateRunning;
    PhaseRestartDelay: Binding.RelayState := RelayStateRecovering;
    PhaseFailed: Binding.RelayState := RelayStateFailed;
    PhaseRemoved: Binding.RelayState := RelayStateRemoved;
    PhaseWaitingForDriver: Binding.RelayState := RelayStateWaitingForDriver;
    PhaseWaitingForService: Binding.RelayState := RelayStateWaitingForService;
  else
    Binding.RelayState := RelayStateStarting;
  end;
  Binding.Restarts := Relay^.Restarts;
  Binding.HostProcessId := Relay^.HostProcessId;
  Binding.GrantKinds := Relay^.GrantKinds;
  if Relay^.Phase = PhaseProgram then
    Binding.HostProcessId := Relay^.ProgramProcessId;
end;

end.
