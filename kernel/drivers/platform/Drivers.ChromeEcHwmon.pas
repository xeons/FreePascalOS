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
  cros-ec-hwmon: the Framework embedded controller's fans and
  temperatures as a hardware monitor (Linux's drivers/hwmon/
  cros_ec_hwmon.c) named "cros_ec" on the hwmon cell's node, while the
  cell's driver runs: a fan per fan the memory map lists (fanN_input in
  RPM, fanN_fault when it reads as stalled or in error), a temperature
  per sensor present (tempN_input, its label the sensor's name the
  controller gave, tempN_fault when it is in error). The readings are
  Drivers.FrameworkEc's last poll of the memory map: no command here.
}
unit Drivers.ChromeEcHwmon;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

procedure AttachChromeEcHwmon(Node: PDeviceNode);
procedure DetachChromeEcHwmon;

implementation

uses
  Drivers.ChromeEcCommands,
  Drivers.FrameworkEc,
  Io.HardwareMonitorChannels,
  Io.HardwareMonitors;

var
  Monitor: PHardwareMonitor;
  FanChannels: array[0..EcFanEntries - 1] of LongInt;
  TemperatureChannels: array[0..EcTemperatureEntries + EcTemperatureEntriesB - 1] of LongInt;

procedure Refresh(Watched: PHardwareMonitor);
var
  State: TFrameworkEcState;
  Index: LongInt;
begin
  GetFrameworkEcState(State);
  for Index := 0 to State.Sensors.FanCount - 1 do
    if (Index <= High(FanChannels)) and (FanChannels[Index] >= 0) then
      SetHwmonReading(Watched, FanChannels[Index], State.Sensors.FanRpm[Index], not State.Sensors.FanStalled[Index]);
  for Index := 0 to State.Sensors.TemperatureCount - 1 do
    if (Index <= High(TemperatureChannels)) and (TemperatureChannels[Index] >= 0) then
      SetHwmonReading(Watched, TemperatureChannels[Index], State.Sensors.MilliCelsius[Index],
        State.Sensors.MilliCelsius[Index] <> Low(LongInt));
end;

procedure AttachChromeEcHwmon(Node: PDeviceNode);
var
  State: TFrameworkEcState;
  Index: LongInt;
begin
  if Monitor <> nil then
    DetachChromeEcHwmon;
  GetFrameworkEcState(State);
  Monitor := RegisterHardwareMonitor(Node, 'cros_ec', @Refresh, nil);
  if Monitor = nil then
    Exit;
  for Index := 0 to High(FanChannels) do
    FanChannels[Index] := -1;
  for Index := 0 to High(TemperatureChannels) do
    TemperatureChannels[Index] := -1;
  for Index := 0 to State.Sensors.FanCount - 1 do
    if Index <= High(FanChannels) then
      FanChannels[Index] := AddHwmonSensor(Monitor, HwmonFan, nil);
  for Index := 0 to State.Sensors.TemperatureCount - 1 do
    if (Index <= High(TemperatureChannels)) and State.Sensors.Present[Index] then
      TemperatureChannels[Index] := AddHwmonSensor(Monitor, HwmonTemperature, @State.SensorNames[Index][0]);
  Refresh(Monitor);
end;

procedure DetachChromeEcHwmon;
begin
  if Monitor = nil then
    Exit;
  UnregisterHardwareMonitor(Monitor);
  Monitor := nil;
end;

end.
