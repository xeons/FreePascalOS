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
  coretemp: the temperature of Intel processors (Linux's drivers/hwmon/
  coretemp.c), the package's sensor: IA32_PACKAGE_THERM_STATUS (1B1h)
  bits 22:16 are degrees below TjMax, which IA32_TEMPERATURE_TARGET
  (1A2h) bits 23:16 give (100 degrees where it says 0, Linux's guess
  for later processors); its bits 15:8 the offset of the target below
  it (temp1_max). Only where CPUID leaf 6 says the package sensor is
  there (EAX bit 6).

  Linux reads each core's sensor on that core too; that needs a call on
  another processor from the reader's thread, which the class's
  describe does not make: the package's reading only, for now.

  There is no device node for it (Linux makes platform device
  coretemp.0): the monitor is the system's.
}
unit Drivers.CoreTemp;

{$mode objfpc}

interface

{ At start, once the buses are up. }
procedure StartCoreTemperatureSensor;

implementation

{$ifdef CPUX86_64}
uses
  Kernel.Arch.Cpu,
  Io.HardwareMonitorChannels,
  Io.HardwareMonitors;

const
  TemperatureTarget = $1A2;
  PackageThermalStatus = $1B1;
  PackageSensorPresent = $40;
  DefaultTjMaxMilliCelsius = 100000;

var
  Monitor: PHardwareMonitor;
  Channel: LongInt;
  TjMax: Int64;

procedure Refresh(Watched: PHardwareMonitor);
var
  Status: QWord;
begin
  Status := ReadModelSpecificRegister(PackageThermalStatus);
  SetHwmonReading(Watched, Channel, TjMax - Int64((Status shr 16) and $7F) * 1000, True);
end;

function IsIntel: Boolean;
var
  Cpuid: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Cpuid);
  { "GenuineIntel": EBX, EDX, ECX. }
  Result := (Cpuid.Ebx = $756E6547) and (Cpuid.Edx = $49656E69) and (Cpuid.Ecx = $6C65746E) and (Cpuid.Eax >= 6);
end;

procedure StartCoreTemperatureSensor;
var
  Cpuid: TCpuidResult;
  Target: QWord;
  Offset: Int64;
begin
  if (Monitor <> nil) or not IsIntel then
    Exit;
  ExecuteCpuid(6, 0, Cpuid);
  if Cpuid.Eax and PackageSensorPresent = 0 then
    Exit;
  Target := ReadModelSpecificRegister(TemperatureTarget);
  TjMax := Int64((Target shr 16) and $FF) * 1000;
  Offset := Int64((Target shr 8) and $FF) * 1000;
  if TjMax = 0 then
  begin
    TjMax := DefaultTjMaxMilliCelsius;
    Offset := 0;
  end;
  Monitor := RegisterHardwareMonitor(nil, 'coretemp', @Refresh, nil);
  if Monitor = nil then
    Exit;
  Channel := AddHwmonSensor(Monitor, HwmonTemperature, 'Package id 0');
  SetHwmonLimits(Monitor, Channel, Offset <> 0, TjMax - Offset, True, TjMax);
  Refresh(Monitor);
end;
{$else}
procedure StartCoreTemperatureSensor;
begin
end;
{$endif}

end.
