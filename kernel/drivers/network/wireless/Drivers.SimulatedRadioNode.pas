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
  simulated-radio: a simulated 802.11 radio (Drivers.SimulatedRadio) as
  a device node, for the stop and start test (scripts/
  test-driver-rebind.py's wireless part): the ACPI device FPOS0003 that
  the test's SSDT declares (tools/DriverRebindTest/rebind-devices.asl).
  Each such device is one radio, numbered 8 plus its _UID (its address
  02:00:00:00:09:00 for _UID 0), on the same medium as the simradio
  option's radios and wifisim's access points.

  Its stop is the wireless layer's unregister path
  (Wireless.AdapterRemoval): the station leaves its network, the
  adapter keeps its wlanN without a driver, and the radio goes silent;
  its start registers the radio again and the adapter is taken back.
}
unit Drivers.SimulatedRadioNode;

{$mode objfpc}

interface

procedure RegisterSimulatedRadioNodeDriver;

implementation

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Drivers.SimulatedRadio,
  Debug.Output;

const
  FirstNodeRadioNumber = 8;

function ProbeSimulatedRadio(Device: PPlatformDevice): Boolean;
var
  Node: PDeviceNode;
  Radio: Pointer;
begin
  Result := False;
  Node := PDeviceNode(Device^.DeviceNode);
  if Node = nil then
    Exit;
  Radio := StartNodeRadio(FirstNodeRadioNumber + Integer(Device^.UniqueId and $3F));
  if Radio = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('simulated-radio');
    DebugWrite(@Device^.Path[0]);
    DebugWriteLine(': no radio (the medium is full)');
    DebugEndMessage;
    Exit;
  end;
  Node^.DriverContext := Radio;
  Result := True;
end;

function StopSimulatedRadio(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  StopNodeRadio(Node^.DriverContext);
end;

{ The radio's record stays the medium's: nothing of the node's is left. }
procedure RemoveSimulatedRadio(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if Node <> nil then
    Node^.DriverContext := nil;
end;

const
  SimulatedRadioIds: array[0..1] of PChar = ('FPOS0003', nil);
  SimulatedRadioDriver: TPlatformDriver = (Name: 'simulated-radio'; Ids: @SimulatedRadioIds[0];
    Probe: @ProbeSimulatedRadio);

procedure RegisterSimulatedRadioNodeDriver;
begin
  RegisterAcpiPlatformDriver(SimulatedRadioDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(SimulatedRadioDriver, @StopSimulatedRadio, @RemoveSimulatedRadio, nil, nil);
end;

end.
