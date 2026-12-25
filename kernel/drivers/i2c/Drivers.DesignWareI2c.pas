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
  Synopsys DesignWare I2C controllers as AMD's fusion controller hub has
  them (ACPI AMDI0010, AMD0010: the buses a Ryzen laptop's touchpad and
  touch screen sit on), as bus masters.

  Binding only maps the registers and registers the bus (Io.I2cBuses);
  nothing is written until a device on the bus asks for it (PrepareI2cBus
  from a driver's thread): then the controller is powered up (_PS0),
  checked (its component type), its FIFO depths read, and set up as a
  master with seven-bit addresses and repeated starts at the speed the
  device's I2cSerialBus asks for: the SCL counts from the firmware's
  SSCN, FMCN or FPCN method if it has one, else worked out from the
  controller's clock (Drivers.DesignWareI2cTiming): 150 MHz on AMDI0010
  (Zen 2 onwards, Phoenix included), 133 MHz on the older AMD0010, the
  clocks Linux's ACPI platform data gives them. Its interrupt is
  connected if it has one (transfers wait on it; without it they poll:
  Drivers.DesignWareI2cTransfers).

  The driver ("designware-i2c") binds the ACPI nodes of AMDI0010,
  AMD0010 and AMDI0019 (Linux's dw_i2c_acpi_match, cut to AMD's), from
  the device manager once the I/O system runs. AMDI0019 (the buses some
  Cezanne and Mendocino designs share with the platform security
  processor, which arbitrates through a mailbox) is declined, saying
  so: that arbitration is not done here. Phoenix's touchpad bus is an
  AMDI0010. Registering a bus makes the nodes of the devices on it
  (Io.I2cBusNodes).

  The controller itself is Drivers.DesignWareI2cCore's (Linux's
  i2c-designware-core, this unit being i2c-designware-platform). Intel's
  LPSS controllers are PCI functions (Drivers.IntelLpssI2c): they
  register through the core's RegisterDesignWareController with their
  platform's clock and line timing, and a prepare hook of their own that takes the
  function out of reset first.

  Stopping (docs/architecture/stop-and-start.md; Linux's
  i2c_dw_remove): the devices on the bus stop first (they are below the
  controller's node), then the bus is unregistered (their nodes
  removed: Io.I2cBuses.UnregisterI2cBus), the controller disabled with
  its interrupts masked, its interrupt disconnected; the removal frees
  the record and unmaps the registers. Started again, the bus is
  registered as at boot and its devices get new nodes. The interrupt
  is connected as the controller's node (the first device's thread
  prepares the bus), so it is never counted as that device's.
}
unit Drivers.DesignWareI2c;

{$mode objfpc}
{$pointermath on}

interface

{ The driver's description (Io.BuiltinDrivers). }
procedure RegisterDesignWareI2cDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.DeviceMapping,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Io.AcpiDevicePower,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Drivers.DesignWareI2cTransfers,
  Drivers.DesignWareI2cCore,
  Debug.Output;

const
  NewerAmdClock = 150000;
  OlderAmdClock = 133000;
  { dw_i2c_plat_probe's pm_runtime_set_autosuspend_delay. }
  AutosuspendMilliseconds = 1000;

function ClockOf(Device: PPlatformDevice): LongWord;
begin
  if PlatformDeviceHasId(Device, 'AMD0010') and not PlatformDeviceHasId(Device, 'AMDI0010') then
    Result := OlderAmdClock
  else
    Result := NewerAmdClock;
end;

function ProbeDesignWare(Device: PPlatformDevice): Boolean;
var
  Registers: PByte;
  Start: QWord;
  Length: QWord;
  Timing: TDesignWarePlatformTiming;
  Controller: PDesignWareI2c;
begin
  Result := False;
  if not PlatformMemoryRange(Device, 0, Start, Length) or (Length < $100) then
    Exit;
  Registers := PByte(MapPlatformMemory(Device, 0, Length));
  if Registers = nil then
    Exit;
  FillMemory(@Timing, SizeOf(Timing), 0);
  Timing.ClockKilohertz := ClockOf(Device);
  Controller := RegisterDesignWareController(Device, Device^.DeviceNode, Registers, Start, Timing, nil, nil);
  if Controller = nil then
  begin
    UnmapDeviceMemory(Registers, Length);
    Exit;
  end;
  Controller^.RegistersLength := Length;
  if Device^.DeviceNode <> nil then
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Controller;
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('DesignWare controller ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(@Device^.HardwareId[0]);
  DebugWrite(') at 0x');
  DebugWriteHex(Start, 1);
  DebugWriteLine(': registered, set up when a device on it is used');
  DebugEndMessage;
  Result := True;
end;

var
  Matches: array[0..3] of TDeviceMatch;
  Description: TDriverDescription;

function StartDesignWareNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  if Device = nil then
    Exit(DeviceStartDeclined);
  if AcpiIdentityHasId(Node^.Acpi, 'AMDI0019') then
  begin
    SetNodeReason(Node, 'shared with the security processor, whose bus arbitration is not done');
    Exit(DeviceStartDeclined);
  end;
  if not ProbeDesignWare(Device) then
  begin
    SetNodeReason(Node, 'its registers could not be mapped');
    Exit(DeviceStartFailed);
  end;
  Device^.DriverName := 'designware-i2c';
  SetDevicePowerDelay(Node, AutosuspendMilliseconds);
  DeviceSupportsRuntimePower(Node);
  Result := DeviceStartOk;
end;

{ The ACPI controllers' runtime power (dw_i2c_plat_probe: 1000 ms,
  allowed by default as every platform device is; the ACPI PM domain's
  acpi_subsys_runtime_suspend and _resume around the driver's: the
  companion to the deepest state it allows in S0, and back to D0). }
function SuspendDesignWareNode(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PDesignWareI2c;
  Device: PPlatformDevice;
begin
  Result := RuntimePowerDone;
  Controller := PDesignWareI2c(Node^.DriverContext);
  if Controller = nil then
    Exit;
  SuspendDesignWareController(Controller);
  Device := Controller^.Device;
  if (Device <> nil) and (Device^.Node <> nil) and AcpiDevicePowerManageable(Device^.Node) then
    SetAcpiDevicePower(Device^.Node, ChooseAcpiDeviceState(Device^.Node, AcpiStateD3Cold));
end;

function ResumeDesignWareNode(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PDesignWareI2c;
  Device: PPlatformDevice;
begin
  Result := RuntimePowerDone;
  Controller := PDesignWareI2c(Node^.DriverContext);
  if Controller = nil then
    Exit;
  Device := Controller^.Device;
  if (Device <> nil) and (Device^.Node <> nil) and AcpiDevicePowerManageable(Device^.Node) then
    SetAcpiDevicePower(Device^.Node, AcpiStateD0);
  { A controller that could not be set up again fails its next
    transfers, as a failed i2c_dw_init leaves Linux's: the hold's
    resume is not refused. }
  ResumeDesignWareController(Controller);
end;

function StopDesignWareNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := (Node^.DriverContext = nil) or StopDesignWareController(PDesignWareI2c(Node^.DriverContext));
end;

procedure RemoveDesignWareNode(Node: PDeviceNode);
var
  Controller: PDesignWareI2c;
  Device: PPlatformDevice;
begin
  Controller := PDesignWareI2c(Node^.DriverContext);
  Node^.DriverContext := nil;
  Device := PlatformDeviceOfNode(Node);
  if Device <> nil then
    Device^.DriverName := nil;
  if Controller = nil then
    Exit;
  if Controller^.Registers <> nil then
    UnmapDeviceMemory(Controller^.Registers, Controller^.RegistersLength);
  FreeDesignWareController(Controller);
end;

procedure RegisterDesignWareI2cDriver;
begin
  Matches[0] := AcpiIdMatch(DeviceBusAcpi, 'AMDI0010', nil);
  Matches[1] := AcpiIdMatch(DeviceBusAcpi, 'AMD0010', nil);
  Matches[2] := AcpiIdMatch(DeviceBusAcpi, 'AMDI0019', nil);
  Matches[3] := EndOfMatches;
  RegisterBusDriver(Description, DeviceBusAcpi, 'designware-i2c', @Matches[0], DeviceServiceIoSystem,
    @StartDesignWareNode);
  { docs/architecture/stop-and-start.md }
  Description.StopDevice := @StopDesignWareNode;
  Description.RemoveDevice := @RemoveDesignWareNode;
  Description.RuntimeSuspend := @SuspendDesignWareNode;
  Description.RuntimeResume := @ResumeDesignWareNode;
end;

end.
