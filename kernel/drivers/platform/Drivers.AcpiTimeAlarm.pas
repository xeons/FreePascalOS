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
  The ACPI time and alarm device (ACPI000E), as Linux 7.3.7's
  drivers/acpi/acpi_tad.c drives it: _GCP's capabilities (bit 0 AC
  wake, 1 DC wake, 2 real time, 3 real time in milliseconds, 4 _GWS in
  S4/S5, 5-8 the S4 and S5 wakes), the wake bits dropped without _PRW
  ("Missing _PRW") and DC wake without AC wake; the real time through
  _GRT and _SRT (16 bytes: year, month, day, hour, minute, second,
  valid, milliseconds, time zone, daylight, padding; rejected outside
  1900-9999, a month of 1-12, 23:59:59, a zone of -1440 to 1440 or 2047,
  daylight 0-3; written with valid, milliseconds and padding 0, zone
  2047, no daylight saving) and the alarm through _STV on the AC timer
  and, with DC wake, on the DC timer too (seconds from now, FFFFFFFFh
  off; a DC failure turns the AC timer off again), what fired through
  _GWS and _CWS. Removing it turns the timers off and clears their
  status. The capabilities are the node's tad.capabilities.

  Registered with Io.TimeAlarmDevices as Linux registers its RTC class
  device (only with the real time capability; the alarm only with AC
  wake). Not built: the sysfs attributes (time, ac_alarm, ac_policy,
  ac_status and the DC ones: _TIV, _STP, _TIP have no caller), runtime
  power management of the device.
}
unit Drivers.AcpiTimeAlarm;

{$mode objfpc}

interface

procedure RegisterAcpiTimeAlarmDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Time,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Io.AcpiNamespace,
  Io.TimeAlarmDevices,
  Debug.Output;

const
  CapabilityAcWake = $01;
  CapabilityDcWake = $02;
  CapabilityRealTime = $04;
  AcTimer = 0;
  DcTimer = 1;
  WakeDisabled = $FFFFFFFF;
  ZoneUnspecified = 2047;
  RealTimeBytes = 16;

type
  PTimeAlarm = ^TTimeAlarm;
  TTimeAlarm = record
    Node: PAmlNode;
    Capabilities: LongWord;
    Clock: TTimeAlarmDevice;
  end;

  TTadRealTime = packed record
    Year: Word;
    Month, Day, Hour, Minute, Second, Valid: Byte;
    Milliseconds: Word;
    Zone: SmallInt;
    Daylight: Byte;
    Padding: array[0..2] of Byte;
  end;

{ acpi_tad_rt_is_invalid }
function RealTimeIsInvalid(constref Time: TTadRealTime): Boolean;
begin
  Result := (Time.Year < 1900) or (Time.Year > 9999) or (Time.Month < 1) or (Time.Month > 12) or
    (Time.Hour > 23) or (Time.Minute > 59) or (Time.Second > 59) or (Time.Zone < -1440) or
    ((Time.Zone > 1440) and (Time.Zone <> ZoneUnspecified)) or (Time.Daylight > 3);
end;

{ The interpreter's lock held: Method(Timer[, Value]) as an integer. }
function EvaluateTimer(Alarm: PTimeAlarm; Method: PChar; Timer: LongWord; HasValue: Boolean; Value: LongWord;
  out Number: QWord): Boolean;
var
  Arguments: array[0..1] of TAmlValue;
  Count: Integer;
  Output: TAmlValue;
begin
  Number := 0;
  Arguments[0] := MakeInteger(Timer);
  Count := 1;
  if HasValue then
  begin
    Arguments[1] := MakeInteger(Value);
    Count := 2;
  end;
  Result := EvaluatePath(Alarm^.Node, Method, @Arguments[0], Count, Output);
  if Result then
  begin
    Result := Output.Kind = AmlInteger;
    if Result then
      Number := Output.Integer;
    ReleaseValue(Output);
  end;
  ReleaseValue(Arguments[0]);
  if HasValue then
    ReleaseValue(Arguments[1]);
end;

{ __acpi_tad_wake_set: a nonzero result fails too. }
function WakeSet(Alarm: PTimeAlarm; Timer, Value: LongWord): Boolean;
var
  Number: QWord;
begin
  Result := EvaluateTimer(Alarm, '_STV', Timer, True, Value, Number) and (Number = 0);
end;

function ClearStatus(Alarm: PTimeAlarm; Timer: LongWord): Boolean;
var
  Number: QWord;
begin
  Result := EvaluateTimer(Alarm, '_CWS', Timer, False, 0, Number) and (Number = 0);
end;

function ReadTad(Context: Pointer; out Time: TUnixTime): Boolean;
var
  Alarm: PTimeAlarm;
  Output: TAmlValue;
  Reading: TTadRealTime;
begin
  Alarm := PTimeAlarm(Context);
  Time := 0;
  Result := False;
  LockAmlInterpreter;
  if EvaluatePath(Alarm^.Node, '_GRT', nil, 0, Output) then
  begin
    if (Output.Kind = AmlBuffer) and (ValueLength(Output) = RealTimeBytes) then
    begin
      CopyMemory(@Reading, ValueData(Output), RealTimeBytes);
      Result := (Reading.Valid <> 0) and not RealTimeIsInvalid(Reading);
    end;
    ReleaseValue(Output);
  end;
  UnlockAmlInterpreter;
  if Result then
    Time := CalendarToUnixTime(Reading.Year, Reading.Month, Reading.Day, Reading.Hour, Reading.Minute,
      Reading.Second);
end;

function WriteTad(Context: Pointer; Time: TUnixTime): Boolean;
var
  Alarm: PTimeAlarm;
  Setting: TTadRealTime;
  Year, Month, Day, Hour, Minute, Second: LongInt;
  Argument, Output: TAmlValue;
begin
  Alarm := PTimeAlarm(Context);
  UnixTimeToCalendar(Time, Year, Month, Day, Hour, Minute, Second);
  ZeroMemory(@Setting, SizeOf(Setting));
  if (Year < 1900) or (Year > 9999) then
    Exit(False);
  Setting.Year := Word(Year);
  Setting.Month := Byte(Month);
  Setting.Day := Byte(Day);
  Setting.Hour := Byte(Hour);
  Setting.Minute := Byte(Minute);
  Setting.Second := Byte(Second);
  Setting.Zone := ZoneUnspecified;
  if RealTimeIsInvalid(Setting) then
    Exit(False);
  Result := False;
  Argument := MakeBufferFrom(@Setting, RealTimeBytes);
  LockAmlInterpreter;
  if EvaluatePath(Alarm^.Node, '_SRT', @Argument, 1, Output) then
  begin
    Result := (Output.Kind = AmlInteger) and (Output.Integer = 0);
    ReleaseValue(Output);
  end;
  UnlockAmlInterpreter;
  ReleaseValue(Argument);
end;

{ acpi_tad_rtc_set_alarm, with the interpreter's lock held. }
function SetTadAlarm(Context: Pointer; Seconds: LongWord): Boolean;
var
  Alarm: PTimeAlarm;
  Value: LongWord;
  Enabled: Boolean;
begin
  Alarm := PTimeAlarm(Context);
  Enabled := Seconds <> 0;
  Value := WakeDisabled;
  if Enabled then
    Value := Seconds;
  if not WakeSet(Alarm, AcTimer, Value) and Enabled then
    Exit(False);
  if (Alarm^.Capabilities and CapabilityDcWake) <> 0 then
    if not WakeSet(Alarm, DcTimer, Value) and Enabled then
    begin
      WakeSet(Alarm, AcTimer, WakeDisabled);
      Exit(False);
    end;
  Result := True;
end;

{ _GWS: bit 0 the timer expired, bit 1 it woke the machine; cleared. }
function TadAlarmFired(Context: Pointer): Boolean;
var
  Alarm: PTimeAlarm;
  Status: QWord;
begin
  Alarm := PTimeAlarm(Context);
  Result := EvaluateTimer(Alarm, '_GWS', AcTimer, False, 0, Status) and ((Status and 3) <> 0);
  ClearStatus(Alarm, AcTimer);
  if (Alarm^.Capabilities and CapabilityDcWake) <> 0 then
  begin
    if EvaluateTimer(Alarm, '_GWS', DcTimer, False, 0, Status) and ((Status and 3) <> 0) then
      Result := True;
    ClearStatus(Alarm, DcTimer);
  end;
end;

function HasMethod(Node: PAmlNode; Name: PChar): Boolean;
var
  Child: PAmlNode;
begin
  Child := FindChild(Node, SegmentOf(Name));
  Result := (Child <> nil) and (Child^.Kind = NodeMethod);
end;

function StartTimeAlarm(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Alarm: PTimeAlarm;
  Output: TAmlValue;
  Capabilities: QWord;
  Got, HasWake: Boolean;
begin
  Device := PlatformDeviceOfNode(Node);
  if (Device = nil) or (Device^.Node = nil) then
    Exit(DeviceStartDeclined);
  Capabilities := 0;
  LockAmlInterpreter;
  Got := EvaluatePath(PAmlNode(Device^.Node), '_GCP', nil, 0, Output);
  if Got then
  begin
    Got := Output.Kind = AmlInteger;
    if Got then
      Capabilities := Output.Integer;
    ReleaseValue(Output);
  end;
  { acpi_has_method: any object of that name. }
  HasWake := FindChild(PAmlNode(Device^.Node), SegmentOf('_PRW')) <> nil;
  UnlockAmlInterpreter;
  if not Got then
  begin
    { -ENODEV: declined, as Linux's probe. }
    SetNodeReason(Node, 'Unable to get capabilities');
    Exit(DeviceStartDeclined);
  end;
  if not HasWake then
  begin
    DebugBeginMessage;
    DebugWriteTag('acpi-tad');
    DebugWriteLine('Missing _PRW');
    DebugEndMessage;
    Capabilities := Capabilities and not QWord(CapabilityAcWake or CapabilityDcWake);
  end;
  if (Capabilities and CapabilityAcWake) = 0 then
    Capabilities := Capabilities and not QWord(CapabilityDcWake);
  Alarm := AllocateZeroedKernelMemory(SizeOf(TTimeAlarm));
  if Alarm = nil then
    Exit(DeviceStartFailed);
  Alarm^.Node := PAmlNode(Device^.Node);
  Alarm^.Capabilities := LongWord(Capabilities);
  Node^.DriverContext := Alarm;
  LockDeviceTree;
  SetNodeIntegerProperty(Node, 'tad.capabilities', Alarm^.Capabilities);
  UnlockDeviceTree;
  DebugBeginMessage;
  DebugWriteTag('acpi-tad');
  DebugWrite('time and alarm device, capabilities 0x');
  DebugWriteHex(Alarm^.Capabilities, 3);
  DebugWriteLine('');
  DebugEndMessage;
  if (Alarm^.Capabilities and CapabilityRealTime) <> 0 then
  begin
    Alarm^.Clock.Routines.ReadTime := @ReadTad;
    Alarm^.Clock.Routines.WriteTime := @WriteTad;
    Alarm^.Clock.Routines.SetAlarm := @SetTadAlarm;
    Alarm^.Clock.Routines.AlarmFired := @TadAlarmFired;
    Alarm^.Clock.Context := Alarm;
    Alarm^.Clock.Name := 'the ACPI time and alarm device';
    Alarm^.Clock.AmlNode := Alarm^.Node;
    Alarm^.Clock.KeepsTime := True;
    Alarm^.Clock.HasAlarm := (Alarm^.Capabilities and CapabilityAcWake) <> 0;
    RegisterTimeAlarmDevice(@Alarm^.Clock);
  end;
  Result := DeviceStartOk;
end;

function StopTimeAlarm(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

{ acpi_tad_remove }
procedure RemoveTimeAlarm(Node: PDeviceNode);
var
  Alarm: PTimeAlarm;
begin
  Alarm := PTimeAlarm(Node^.DriverContext);
  if Alarm = nil then
    Exit;
  UnregisterTimeAlarmDevice(@Alarm^.Clock);
  LockAmlInterpreter;
  if (Alarm^.Capabilities and CapabilityAcWake) <> 0 then
  begin
    WakeSet(Alarm, AcTimer, WakeDisabled);
    ClearStatus(Alarm, AcTimer);
  end;
  if (Alarm^.Capabilities and CapabilityDcWake) <> 0 then
  begin
    WakeSet(Alarm, DcTimer, WakeDisabled);
    ClearStatus(Alarm, DcTimer);
  end;
  UnlockAmlInterpreter;
  Node^.DriverContext := nil;
  FreeKernelMemory(Alarm);
end;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;

procedure RegisterAcpiTimeAlarmDriver;
begin
  Matches[0] := AcpiIdMatch(DeviceBusAcpi, 'ACPI000E', nil);
  Matches[1] := EndOfMatches;
  RegisterBusDriver(Description, DeviceBusAcpi, 'acpi-tad', @Matches[0], DeviceServiceIoSystem, @StartTimeAlarm);
  Description.StopDevice := @StopTimeAlarm;
  Description.RemoveDevice := @RemoveTimeAlarm;
end;

end.
