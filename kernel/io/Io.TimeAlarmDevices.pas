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
  Clocks with an alarm other than the battery backed clock the HAL
  reads (Hal.RealTimeClock): the ACPI time and alarm device
  (Drivers.AcpiTimeAlarm), as Linux 7.3.7 registers it as an RTC class
  device. One is used, the first registered with the alarm, and only
  where the HAL's clock has no alarm (the FADT says there is no CMOS
  clock; no PL031) or the kernel option wake_alarm=tad asks for it: it
  is then what Linux's rtc0 would be, the wake alarm (Io.AcpiWake, whose
  wake device for it is armed whatever its own setting) and, if it
  keeps the time, the clock the wall clock is set from when it registers
  (hctosys) and written when the wall clock is set (as systohc).

  Its time is in the hardware clock's offset (Kernel.WallClock's
  CallHardwareClockOffset), as the CMOS clock's is. ReadTime and
  WriteTime are called without the interpreter's lock (they take it),
  SetAlarm and AlarmFired with it (the sleep path holds it).
}
unit Io.TimeAlarmDevices;

{$mode objfpc}

interface

uses
  Runtime.Time;

type
  TTimeAlarmRoutines = record
    ReadTime: function(Context: Pointer; out Time: TUnixTime): Boolean;
    WriteTime: function(Context: Pointer; Time: TUnixTime): Boolean;
    { Seconds from now, 0: off. }
    SetAlarm: function(Context: Pointer; Seconds: LongWord): Boolean;
    { Whether the alarm went off (and woke the machine) since it was set. }
    AlarmFired: function(Context: Pointer): Boolean;
  end;

  PTimeAlarmDevice = ^TTimeAlarmDevice;
  TTimeAlarmDevice = record
    Routines: TTimeAlarmRoutines;
    Context: Pointer;
    Name: PChar;
    { Its namespace node (a PAmlNode): the wake device armed with it. }
    AmlNode: Pointer;
    KeepsTime: Boolean;
    HasAlarm: Boolean;
  end;

procedure RegisterTimeAlarmDevice(Device: PTimeAlarmDevice);
procedure UnregisterTimeAlarmDevice(Device: PTimeAlarmDevice);
{ The device the wake alarm goes to, nil for the HAL's clock. }
function WakeAlarmDevice: PTimeAlarmDevice;

implementation

uses
  Hal.RealTimeClock,
  Kernel.Options,
  Kernel.WallClock,
  Debug.Output;

var
  Current: PTimeAlarmDevice = nil;
  StepRoutineAdded: Boolean = False;
  Setting: Boolean = False;

function TakesOver: Boolean;
var
  Value: array[0..15] of Char;
begin
  Result := RealTimeClockAlarmIsAbsent;
  if GetKernelOptionValue('wake_alarm', @Value[0], SizeOf(Value)) and (Value[0] = 't') and (Value[1] = 'a') and
    (Value[2] = 'd') and (Value[3] = #0) then
    Result := True;
end;

{ systohc: the wall clock set, the device's time written. }
procedure WallClockStepped;
var
  Device: PTimeAlarmDevice;
  Offset: Int64;
  Given, IsReading: Boolean;
begin
  Device := Current;
  if Setting or (Device = nil) or not Device^.KeepsTime then
    Exit;
  ReadHardwareClockOffset(Offset, Given, IsReading);
  Device^.Routines.WriteTime(Device^.Context, WallClockSeconds + Offset);
end;

procedure RegisterTimeAlarmDevice(Device: PTimeAlarmDevice);
var
  Time: TUnixTime;
  Offset: Int64;
  Given, IsReading: Boolean;
begin
  if (Current <> nil) or not TakesOver then
    Exit;
  Current := Device;
  DebugBeginMessage;
  DebugWriteTag('clock');
  DebugWrite(Device^.Name);
  DebugWriteLine(' is the clock with the wake alarm');
  DebugEndMessage;
  if not Device^.KeepsTime then
    Exit;
  if not StepRoutineAdded then
  begin
    AddWallClockStepRoutine(@WallClockStepped);
    StepRoutineAdded := True;
  end;
  if Device^.Routines.ReadTime(Device^.Context, Time) then
  begin
    ReadHardwareClockOffset(Offset, Given, IsReading);
    Setting := True;
    StepWallClockTo(Time - Offset);
    Setting := False;
  end;
end;

procedure UnregisterTimeAlarmDevice(Device: PTimeAlarmDevice);
begin
  if Current = Device then
    Current := nil;
end;

function WakeAlarmDevice: PTimeAlarmDevice;
begin
  Result := Current;
  if (Result <> nil) and not Result^.HasAlarm then
    Result := nil;
end;

end.
