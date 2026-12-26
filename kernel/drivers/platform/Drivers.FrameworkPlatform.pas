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
  The Framework laptops' platform side: the embedded controller
  (Drivers.FrameworkEc) with its cells (Drivers.ChromeEcCellDrivers) and
  the USB-C ports (Drivers.FrameworkUsbPorts) as the platform thread's
  controller (Power.PlatformProviders). The thread starts it, polls it
  every few seconds, takes its lid switch where ACPI has no lid, and
  asks it for the platform state; the power calls take its battery.
  Registered from the built-in table (RegisterFrameworkPlatform); on
  other machines StartFrameworkEc finds nothing and every answer is
  "none".
}
unit Drivers.FrameworkPlatform;

{$mode objfpc}

interface

{ Io.BuiltinDrivers. }
procedure RegisterFrameworkPlatform;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.DeviceNodes,
  Power.PlatformProviders,
  Drivers.FrameworkEc,
  Drivers.FrameworkUsbPorts,
  Drivers.ChromeEcCellDrivers;

var
  { The Framework controller's ACPI node (cros-ec-lpc's), for its cells. }
  ChromeEcNode: PDeviceNode;

procedure StartController(AcpiDeviceFound: Boolean);
begin
  if StartFrameworkEc(AcpiDeviceFound) then
    CreateChromeEcCells(ChromeEcNode);
  StartFrameworkUsbPorts;
end;

procedure PollController;
begin
  PollFrameworkEc;
  PollFrameworkUsbPorts;
end;

{ cros-ec-lpc stops (its cells stopped before): nothing touches the
  controller until it starts again. }
procedure StopController;
begin
  ReleaseFrameworkEc;
end;

{ At boot the platform thread looks for the controller (StartController)
  and makes its cells; after a stop the cells come back here. }
procedure ControllerStarted(Node: PDeviceNode);
begin
  ChromeEcNode := Node;
  if (Node^.StopCount > 0) and RetakeFrameworkEc then
    CreateChromeEcCells(Node);
end;

{ Without an ACPI lid, the controller's lid switch. }
function ReadControllerLid(out Open: Boolean): Boolean;
var
  Ec: TFrameworkEcState;
begin
  Open := False;
  if not FrameworkEcIsPresent then
    Exit(False);
  GetFrameworkEcState(Ec);
  Result := Ec.LidKnown;
  Open := Ec.LidOpen;
end;

procedure AddControllerState(var State: TAbiPlatformState);
var
  Ec: TFrameworkEcState;
  Index: Integer;
  Sensor: Integer;
begin
  GetFrameworkEcState(Ec);
  if not Ec.Present then
    Exit;
  State.Flags := State.Flags or PlatformHasController;
  CopyText(@State.ControllerName[0], 'Framework (ChromeOS EC)', AbiPlatformNameCapacity);
  if Ec.Version.CurrentImage = 1 then
    CopyText(@State.ControllerVersion[0], @Ec.Version.ReadOnlyVersion[0], AbiPlatformNameCapacity)
  else
    CopyText(@State.ControllerVersion[0], @Ec.Version.ReadWriteVersion[0], AbiPlatformNameCapacity);
  if Ec.HasChargeLimit then
  begin
    State.Flags := State.Flags or PlatformHasChargeLimit;
    State.ChargeLimitPercent := Ec.ChargeLimitPercent;
  end;
  if Ec.Battery.Present and not Ec.Battery.Invalid then
  begin
    State.Flags := State.Flags or PlatformHasControllerBattery;
    State.BatteryCycleCount := Ec.Battery.CycleCount;
    State.BatteryDesignCapacity := Ec.Battery.DesignCapacity;
    State.BatteryFullCapacity := Ec.Battery.LastFullCapacity;
    State.BatteryRemainingCapacity := Ec.Battery.RemainingCapacity;
    State.BatteryVoltage := Ec.Battery.Voltage;
    State.BatteryCurrent := LongInt(Ec.Battery.Rate);
    if Ec.Battery.Discharging then
      State.BatteryCurrent := -State.BatteryCurrent;
    if Ec.Battery.Charging then
      State.BatteryState := State.BatteryState or BatteryCharging;
    if Ec.Battery.Discharging then
      State.BatteryState := State.BatteryState or BatteryDischarging;
    if Ec.Battery.Critical then
      State.BatteryState := State.BatteryState or BatteryCritical;
  end;
  if (State.AdapterState = PlatformStateUnknown) and Ec.Battery.Present then
  begin
    State.Flags := State.Flags or PlatformHasAdapter;
    if Ec.Battery.AcPresent then
      State.AdapterState := AdapterOnline
    else
      State.AdapterState := AdapterOffline;
  end;
  State.FanCount := Ec.Sensors.FanCount;
  for Index := 0 to Ec.Sensors.FanCount - 1 do
    if Index < AbiPlatformFanCapacity then
    begin
      State.FanRpm[Index] := Ec.Sensors.FanRpm[Index];
      State.FanDuty[Index] := Ec.FanDuty;
    end;
  if Ec.FanDuty <> EcFanAutomatic then
    State.Flags := State.Flags or PlatformFanManual;
  Sensor := 0;
  for Index := 0 to Ec.Sensors.TemperatureCount - 1 do
    if Ec.Sensors.Present[Index] and (Sensor < AbiPlatformSensorCapacity) then
    begin
      CopyText(@State.Sensors[Sensor].Name[0], @Ec.SensorNames[Index][0], AbiPlatformNameCapacity);
      State.Sensors[Sensor].TemperatureMilliCelsius := Ec.Sensors.MilliCelsius[Index];
      Inc(Sensor);
    end;
  State.SensorCount := Sensor;
end;

function SetControllerFanDuty(Duty: LongWord): LongInt;
begin
  if Duty = PlatformFanAutomatic then
    Result := SetFrameworkFanDuty(EcFanAutomatic)
  else
    Result := SetFrameworkFanDuty(Duty);
end;

{ The embedded controller's battery as battery 0 (Framework laptops),
  False without one. }
function DescribeControllerBattery(out Record_: TAbiBattery): Boolean;
var
  Ec: TFrameworkEcState;
begin
  ZeroMemory(@Record_, SizeOf(Record_));
  GetFrameworkEcState(Ec);
  if not Ec.Present or not Ec.Battery.Present or Ec.Battery.Invalid then
    Exit(False);
  CopyText(@Record_.Name[0], 'embedded controller', AbiBatteryTextCapacity);
  CopyText(@Record_.Model[0], @Ec.Battery.Model[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Serial[0], @Ec.Battery.Serial[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Technology[0], @Ec.Battery.Chemistry[0], AbiBatteryTextCapacity);
  Record_.Present := 1;
  Record_.PowerUnit := BatteryUnitCurrent;
  Record_.DesignCapacity := Ec.Battery.DesignCapacity;
  Record_.FullChargeCapacity := Ec.Battery.LastFullCapacity;
  Record_.RemainingCapacity := Ec.Battery.RemainingCapacity;
  Record_.PresentRate := Ec.Battery.Rate;
  Record_.PresentVoltage := Ec.Battery.Voltage;
  Record_.DesignVoltage := Ec.Battery.DesignVoltage;
  Record_.CycleCount := Ec.Battery.CycleCount;
  if Ec.Battery.Discharging then
    Record_.State := Record_.State or BatteryDischarging;
  if Ec.Battery.Charging then
    Record_.State := Record_.State or BatteryCharging;
  if Ec.Battery.Critical then
    Record_.State := Record_.State or BatteryCritical;
  Record_.Percent := BatteryValueUnknown;
  if Ec.Battery.LastFullCapacity > 0 then
  begin
    Record_.Percent := LongWord(QWord(Ec.Battery.RemainingCapacity) * 100 div Ec.Battery.LastFullCapacity);
    if Record_.Percent > 100 then
      Record_.Percent := 100;
  end;
  Result := True;
end;

{ The controller's cycle count, where it has one. }
function ReadControllerCycleCount(out Count: LongWord): Boolean;
var
  Ec: TFrameworkEcState;
begin
  GetFrameworkEcState(Ec);
  Result := Ec.Present and Ec.Battery.Present and not Ec.Battery.Invalid;
  Count := Ec.Battery.CycleCount;
end;

{ The table registered, handed back at the module's unload. }
procedure FillOperations(out Operations: TPlatformControllerOperations);
begin
  Operations.Start := @StartController;
  Operations.Poll := @PollController;
  Operations.Stop := @StopController;
  Operations.Started := @ControllerStarted;
  Operations.IsPresent := @FrameworkEcIsPresent;
  Operations.ReadLid := @ReadControllerLid;
  Operations.AddState := @AddControllerState;
  Operations.GetUsbCPorts := @GetUsbCPorts;
  Operations.SetChargeLimit := @SetFrameworkChargeLimit;
  Operations.SetFanDuty := @SetControllerFanDuty;
  Operations.DescribeBattery := @DescribeControllerBattery;
  Operations.ReadBatteryCycleCount := @ReadControllerCycleCount;
end;

var
  Registered: Boolean;

procedure RegisterFrameworkPlatform;
var
  Operations: TPlatformControllerOperations;
begin
  FillOperations(Operations);
  RegisterPlatformController(Operations);
  Registered := True;
end;

{ Unloaded (driver-framework-recovery.md, "As built (phase 7)"): the
  platform layer lets go of the table, the platform thread's calls in
  it returned, so no pointer into this module stays behind. }
procedure UnregisterFrameworkPlatform;
var
  Operations: TPlatformControllerOperations;
begin
  if not Registered then
    Exit;
  FillOperations(Operations);
  UnregisterPlatformController(Operations);
  Registered := False;
end;

finalization
  UnregisterFrameworkPlatform;
end.
