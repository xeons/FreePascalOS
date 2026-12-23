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
  The Framework embedded controller's functions as sub-nodes of its ACPI
  node (FRMWC004 or GOOG0004, driver cros-ec-lpc), as Linux's
  cros_ec_dev makes MFD cells (Drivers.ChromeEcCells): hwmon,
  charge-control, keyboard-leds, usbpd-charger below the controller,
  each bound to a driver of Linux's cell name (cros-ec-hwmon,
  cros-charge-control, cros-keyboard-leds, cros-usbpd-charger). A cell's
  driver lets its function answer (Drivers.FrameworkEc's and
  Drivers.FrameworkUsbPorts' gates): stopping cros-ec-hwmon stops fan
  control and the sensors' readings, and nothing else.

  The cells are made when the platform thread found the controller
  (CreateChromeEcCells after StartFrameworkEc) and again each time
  cros-ec-lpc starts (its nodes come back, Io.SubFunctions); stopping
  cros-ec-lpc stops its cells first, then releases the controller.
}
unit Drivers.ChromeEcCellDrivers;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

procedure RegisterChromeEcCellDrivers;
{ Makes the cells of the controller below Node (the cros-ec-lpc node);
  nothing if no controller was found. }
procedure CreateChromeEcCells(Node: PDeviceNode);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.DeviceMatching,
  Io.DeviceManager,
  Drivers.ChromeEcCells,
  Drivers.ChromeEcUsbPdCharger,
  Drivers.ChromeEcHwmon,
  Drivers.ChromeEcTypec,
  Drivers.ChromeEcLeds,
  Io.PowerSupplyProperties,
  Io.PowerSupplies,
  Io.PlatformDevices,
  Drivers.FrameworkEc;

type
  PCellInterface = ^TCellInterface;
  TCellInterface = record
    Cell: TEcCell;
  end;

var
  ChargeControl: TPowerSupplyExtension;
  Interfaces: array[TEcCell] of TCellInterface;
  Descriptions: array[TEcCell] of TDriverDescription;
  Matches: array[TEcCell, 0..1] of TDeviceMatch;

procedure CreateChromeEcCells(Node: PDeviceNode);
var
  Cell: TEcCell;
  Cells: TEcCells;
  Identity: TSubFunctionIdentity;
begin
  if (Node = nil) or not FrameworkEcWasFound then
    Exit;
  Cells := FrameworkEcCells;
  for Cell := Low(TEcCell) to High(TEcCell) do
  begin
    if not (Cell in Cells) then
      Continue;
    ZeroMemory(@Identity, SizeOf(Identity));
    CopyText(@Identity.Name[0], EcCellFunction(Cell), SizeOf(Identity.Name));
    Interfaces[Cell].Cell := Cell;
    CreateSubFunctionNode(Node, EcCellInstance(Cell), Identity, EcCellName(Cell), @Interfaces[Cell]);
  end;
end;

procedure DescribeCell(Node: PDeviceNode; Cell: TEcCell);
var
  State: TFrameworkEcState;
begin
  GetFrameworkEcState(State);
  case Cell of
    EcCellHwmon:
      SetNodeIntegerProperty(Node, 'ec.temperature-sensors', State.Sensors.TemperatureCount);
    EcCellChargeControl:
      if State.HasChargeLimit then
        SetNodeIntegerProperty(Node, 'ec.charge-limit', State.ChargeLimitPercent);
  end;
end;

{ cros-charge-control: the battery's end threshold, Linux's
  charge_control_end_threshold, on every battery (the ACPI one). }
procedure ReadChargeControl(Extension: PPowerSupplyExtension; var Values: TPowerSupplyValues);
var
  State: TFrameworkEcState;
begin
  GetFrameworkEcState(State);
  if State.HasChargeLimit then
    SetPowerValue(Values, PowerChargeControlEndThreshold, State.ChargeLimitPercent);
end;

function SetChargeControl(Extension: PPowerSupplyExtension; Prop: TPowerSupplyProperty; Value: Int64): LongInt;
begin
  if Prop <> PowerChargeControlEndThreshold then
    Exit(ErrorNotPermitted);
  Result := SetFrameworkChargeLimit(LongWord(Value));
end;

{ What a cell's function gives the classes while its driver runs. }
procedure PublishCell(Node: PDeviceNode; Cell: TEcCell; Running: Boolean);
begin
  case Cell of
    EcCellHwmon:
      if Running then
        AttachChromeEcHwmon(Node)
      else
        DetachChromeEcHwmon;
    EcCellLeds:
      if Running then
        AttachChromeEcLeds(Node)
      else
        DetachChromeEcLeds;
    EcCellUsbPdCharger:
      if Running then
      begin
        AttachUsbPdChargers(Node);
        { Linux's cros_ec_typec binds only to the firmware's GOOG0014
          device; without it (the Framework laptops) the ports are
          ucsi_acpi's (USBC000, Drivers.UcsiAcpi). }
        if FindPlatformDevice('GOOG0014', 0) >= 0 then
          AttachChromeEcTypec(Node);
      end
      else
      begin
        DetachChromeEcTypec;
        DetachUsbPdChargers;
      end;
    EcCellChargeControl:
      if Running then
      begin
        ChargeControl.Name := 'cros-charge-control';
        ChargeControl.Writable := [PowerChargeControlEndThreshold];
        ChargeControl.Read := @ReadChargeControl;
        ChargeControl.Setter := @SetChargeControl;
        RegisterPowerSupplyExtension(@ChargeControl);
      end
      else
        UnregisterPowerSupplyExtension(@ChargeControl);
  end;
end;

function StartCell(Node: PDeviceNode): TDeviceStartStatus;
var
  Interface_: PCellInterface;
begin
  Interface_ := PCellInterface(SubFunctionInterface(Node));
  if (Interface_ = nil) or not FrameworkEcIsPresent then
  begin
    SetNodeReason(Node, 'its embedded controller''s driver (cros-ec-lpc) is not running');
    Exit(DeviceStartFailed);
  end;
  Node^.DriverContext := Interface_;
  SetEcCellRunning(Interface_^.Cell, True);
  DescribeCell(Node, Interface_^.Cell);
  PublishCell(Node, Interface_^.Cell, True);
  Result := DeviceStartOk;
end;

function StopCell(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  PublishCell(Node, PCellInterface(Node^.DriverContext)^.Cell, False);
  SetEcCellRunning(PCellInterface(Node^.DriverContext)^.Cell, False);
  Result := True;
end;

procedure RemoveCell(Node: PDeviceNode);
begin
  Node^.DriverContext := nil;
end;

function DriverName(Cell: TEcCell): PChar;
begin
  case Cell of
    EcCellHwmon: Result := 'cros-ec-hwmon';
    EcCellChargeControl: Result := 'cros-charge-control';
    EcCellKeyboardLeds: Result := 'cros-keyboard-leds';
    EcCellLeds: Result := 'cros-ec-led';
  else
    Result := 'cros-usbpd-charger';
  end;
end;

procedure RegisterChromeEcCellDrivers;
var
  Cell: TEcCell;
begin
  for Cell := Low(TEcCell) to High(TEcCell) do
  begin
    Matches[Cell, 0] := SubFunctionNameMatch(DeviceBusSubFunction, EcCellFunction(Cell), 0, nil);
    Matches[Cell, 1] := EndOfMatches;
    RegisterBusDriver(Descriptions[Cell], DeviceBusSubFunction, DriverName(Cell), @Matches[Cell, 0],
      DeviceServiceBuses, @StartCell);
    Descriptions[Cell].StopDevice := @StopCell;
    Descriptions[Cell].RemoveDevice := @RemoveCell;
  end;
end;

end.
