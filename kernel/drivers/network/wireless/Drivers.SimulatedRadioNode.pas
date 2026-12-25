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

  Its 'firmware' health reporter (driver-framework-recovery.md, "Health
  reporters") is the recovery test's (scripts/test-recovery.py): fired
  by driver.inject=simulated-radio:report=firmware, its recovery takes
  the radio off the medium and puts it back, as a firmware restart
  does, the station joining again; a second report inside its grace
  period goes on to the device's recovery.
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
  Runtime.Text,
  Io.TextBuffers,
  Io.HealthReporters,
  Debug.Output;

const
  FirstNodeRadioNumber = 8;
  { A grace period long enough that the test's second report falls in
    it. }
  FirmwareGraceMilliseconds = 60000;

function RadioNumberOf(Node: PDeviceNode): Integer;
var
  Device: PPlatformDevice;
begin
  Device := PPlatformDevice(Node^.BusDevice);
  Result := FirstNodeRadioNumber;
  if Device <> nil then
    Result := FirstNodeRadioNumber + Integer(Device^.UniqueId and $3F);
end;

procedure DiagnoseRadio(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
var
  Number: TNumberText;
begin
  CopyText(Text, 'radio ', Capacity);
  AppendText(Text, Capacity, FormatDecimal(RadioNumberOf(Node), Number));
  if Node^.DriverContext <> nil then
    AppendText(Text, Capacity, ' on the medium')
  else
    AppendText(Text, Capacity, ' off the medium');
end;

procedure DumpRadio(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
begin
  DiagnoseRadio(Node, Context, Text, Capacity);
  AppendText(Text, Capacity, ' (a simulated radio has no firmware to dump)');
end;

{ The restart: off the medium and back, the wireless layer told as of a
  firmware restart by the radio's unregister and register. }
function RecoverRadio(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;
begin
  if Node^.DriverContext <> nil then
    StopNodeRadio(Node^.DriverContext);
  Node^.DriverContext := StartNodeRadio(RadioNumberOf(Node));
  Result := Node^.DriverContext <> nil;
end;

const
  FirmwareReporter: THealthReporterDescription = (Name: 'firmware'; Diagnose: @DiagnoseRadio; Dump: @DumpRadio;
    Recover: @RecoverRadio; GraceMilliseconds: FirmwareGraceMilliseconds; BurstMilliseconds: 0);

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
  RegisterHealthReporter(Node, FirmwareReporter, nil);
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
