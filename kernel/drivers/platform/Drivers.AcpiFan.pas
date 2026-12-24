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
  acpi-fan: ACPI fan devices (PNP0C0B, and Intel's INT3404, INTC1044,
  INTC1048, INTC1063, INTC106A, INTC10A2, INTC10D6, INTC10FE, INTC10F5),
  as Linux 7.3.7's drivers/acpi/fan_core.c, fan_attr.c and fan_hwmon.c.
  A fan with _FST is read; with _FIF, _FPS and _FSL as well it is an
  ACPI 4.0 fan, whose _FIF and _FPS must parse (Firmware.AcpiFanStates)
  and whose speed is set by state through _FSL; any other fan is on or
  off by its power state. With _FST: the Microsoft fan extensions
  (_DSM A7611840-99FE-41AE-A488-35C75926C8EB functions 1 and 2: the
  trip point granularity, then two trip ranges set to start the
  notifications, and a range around each new speed of at least 100 rpm
  each way), the hardware monitor "acpi_fan" (fan1 from _FST's speed;
  power1 from the state's power, for an ACPI 4.0 fan without fine grain
  control whose states give one), Notify 80h re-reading _FST, and the
  node's properties (fan.speed-rpm, fan.fine-grain-control, fan.states,
  fan.stateN as Linux's "control:trip:speed:noise:power", with
  "not-defined"). The cooling device is "Fan" (PNP0C0B) or the node's
  name, run by percent (Power.Cooling): the state for it, or on and off;
  a fan a thermal zone's _ALx already gave is not registered twice, and
  the driver's own goes when it stops (thermal_cooling_device_unregister).
  A fan that is not ACPI 4.0 has its power state brought up to date at
  start ("Failed to set initial power state" fails it) and on resume
  (acpi_device_update_power); resume also starts the trip notifications
  again ("Failed to start Microsoft fan extensions"). Failing to install
  the Notify handler fails the probe, as devm_acpi_install_notify_handler.
}
unit Drivers.AcpiFan;

{$mode objfpc}

interface

procedure RegisterAcpiFanDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiFans,
  Firmware.AcpiFanStates,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Io.TextBuffers,
  Io.HardwareMonitorChannels,
  Io.HardwareMonitors,
  Io.PowerManagement,
  Power.Cooling,
  Debug.Output;

const
  FanStateChanged = $80;
  MinimumTripDistance = 100;
  TextCapacity = 96;
  GranularityFunction = 1;
  SetTripPointsFunction = 2;
  MicrosoftFanUuid: TAcpiUuid = ($40, $18, $61, $A7, $FE, $99, $AE, $41, $A4, $88, $35, $C7, $59, $26, $C8, $EB);

type
  PAcpiFan = ^TAcpiFan;
  TAcpiFan = record
    Device: PPlatformDevice;
    Node: PAmlNode;
    DeviceNode: PDeviceNode;
    HasStatus: Boolean;
    Acpi4: Boolean;
    Information: TAcpiFanInformation;
    States: TAcpiFanStates;
    TripGranularity: LongWord;
    Monitor: PHardwareMonitor;
    FanChannel: LongInt;
    PowerChannel: LongInt;
    Notified: Boolean;
    { Ours to unregister; -1 when none (a zone's or none). }
    CoolingNumber: Integer;
  end;

function HasMethod(Node: PAmlNode; Name: PChar): Boolean;
var
  Child: PAmlNode;
begin
  Child := FindChild(Node, SegmentOf(Name));
  Result := (Child <> nil) and (Child^.Kind = NodeMethod);
end;

{ acpi_fan_get_fst. }
function ReadStatus(Fan: PAcpiFan; out Status: TAcpiFanStatus): Boolean;
var
  Value: TAmlValue;
begin
  Status.Revision := 0;
  Status.Control := 0;
  Status.Speed := 0;
  LockAmlInterpreter;
  Result := EvaluatePath(Fan^.Node, '_FST', nil, 0, Value);
  if Result then
  begin
    Result := ParseFanStatus(Value, Status);
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

function ReadPackage(Fan: PAcpiFan; Name: PChar; out Value: TAmlValue): Boolean;
begin
  Result := EvaluatePath(Fan^.Node, Name, nil, 0, Value) and (Value.Kind = AmlPackage);
end;

{ acpi_fan_get_fif and acpi_fan_get_fps. }
function ReadAcpi4Objects(Fan: PAcpiFan): Boolean;
var
  Value: TAmlValue;
begin
  LockAmlInterpreter;
  Result := ReadPackage(Fan, '_FIF', Value) and ParseFanInformation(Value, Fan^.Information);
  ReleaseValue(Value);
  if not Result then
  begin
    UnlockAmlInterpreter;
    DebugWriteLine('[acpi-fan] Invalid _FIF data');
    Exit;
  end;
  Result := ReadPackage(Fan, '_FPS', Value) and ParseFanStates(Value, Fan^.States);
  ReleaseValue(Value);
  UnlockAmlInterpreter;
  if not Result then
    DebugWriteLine('[acpi-fan] Invalid _FPS data');
end;

{ --- The Microsoft fan extensions ------------------------------------------------ }

function SetTripPoints(Fan: PAcpiFan; Upper, Lower: QWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Index: Integer;
begin
  LockAmlInterpreter;
  Method := FindChild(Fan^.Node, SegmentOf('_DSM'));
  Result := Method <> nil;
  if Result then
  begin
    Arguments[0] := MakeBufferFrom(@MicrosoftFanUuid[0], SizeOf(MicrosoftFanUuid));
    Arguments[1] := MakeInteger(0);
    Arguments[2] := MakeInteger(SetTripPointsFunction);
    Arguments[3] := MakePackage(2);
    if Arguments[3].Package <> nil then
    begin
      Arguments[3].Package^.Elements[0] := MakeInteger(Lower);
      Arguments[3].Package^.Elements[1] := MakeInteger(Upper);
    end;
    if EvaluateNode(Method, @Arguments[0], 4, Value) then
      ReleaseValue(Value);
    for Index := 0 to 3 do
      ReleaseValue(Arguments[Index]);
  end;
  UnlockAmlInterpreter;
end;

{ acpi_fan_dsm_init: False only for a granularity past 32 bits or a
  function 1 that gives no integer. }
function StartExtensions(Fan: PAcpiFan): Boolean;
var
  Functions, Granularity: QWord;
  Known: Boolean;
begin
  Result := True;
  LockAmlInterpreter;
  Known := EvaluateDeviceFunction(Fan^.Node, MicrosoftFanUuid, 0, 0, Functions);
  UnlockAmlInterpreter;
  if not Known or ((Functions and 1) = 0) or
     ((Functions and ((1 shl GranularityFunction) or (1 shl SetTripPointsFunction))) <>
      ((1 shl GranularityFunction) or (1 shl SetTripPointsFunction))) then
    Exit;
  DebugWriteLine('[acpi-fan] Using Microsoft fan extensions');
  LockAmlInterpreter;
  Known := EvaluateDeviceFunction(Fan^.Node, MicrosoftFanUuid, 0, GranularityFunction, Granularity);
  UnlockAmlInterpreter;
  if not Known or (Granularity > High(LongWord)) then
    Exit(False);
  Fan^.TripGranularity := LongWord(Granularity);
end;

{ acpi_fan_dsm_start: two ranges apart, so the speed is outside one. }
procedure StartTripNotifications(Fan: PAcpiFan);
begin
  if Fan^.TripGranularity = 0 then
    Exit;
  SetTripPoints(Fan, Fan^.TripGranularity, 0);
  SetTripPoints(Fan, QWord(Fan^.TripGranularity) * 3, QWord(Fan^.TripGranularity) * 2);
end;

procedure UpdateTripPoints(Fan: PAcpiFan; constref Status: TAcpiFanStatus);
var
  Upper, Lower, Granularity: QWord;
begin
  if Fan^.TripGranularity = 0 then
    Exit;
  if not FanValueIsGiven(Status.Speed) then
  begin
    DebugWriteLine('[acpi-fan] Failed to update trip points: -22');
    Exit;
  end;
  Granularity := Fan^.TripGranularity;
  Upper := ((Status.Speed + MinimumTripDistance + Granularity - 1) div Granularity) * Granularity;
  if Status.Speed <= MinimumTripDistance then
    Lower := 0
  else
  begin
    Lower := Status.Speed - MinimumTripDistance;
    Lower := Lower - Lower mod Granularity;
  end;
  SetTripPoints(Fan, Upper, Lower);
end;

{ --- What it shows ------------------------------------------------------------------- }

function StateOf(Fan: PAcpiFan; Control: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Fan^.States.Count - 1 do
    if Fan^.States.States[Index].Control = Control then
      Exit(Index);
  Result := -1;
end;

procedure RefreshFan(Monitor: PHardwareMonitor);
var
  Fan: PAcpiFan;
  Status: TAcpiFanStatus;
  Known: Boolean;
  State: Integer;
begin
  Fan := PAcpiFan(Monitor^.Context);
  Known := ReadStatus(Fan, Status);
  SetHwmonReading(Monitor, Fan^.FanChannel, Int64(Status.Speed), Known and FanValueIsGiven(Status.Speed));
  State := -1;
  if Known and Fan^.Acpi4 and not Fan^.Information.FineGrain then
    State := StateOf(Fan, Status.Control);
  if Fan^.PowerChannel >= 0 then
  begin
    if (State >= 0) and FanValueIsGiven(Fan^.States.States[State].Power) then
      { mW to the monitor's microwatts. }
      SetHwmonReading(Monitor, Fan^.PowerChannel, Int64(Fan^.States.States[State].Power) * 1000, True)
    else
      SetHwmonReading(Monitor, Fan^.PowerChannel, 0, False);
  end;
  if (Fan^.DeviceNode <> nil) and Known then
  begin
    SetNodeIntegerProperty(Fan^.DeviceNode, 'fan.speed-rpm', Int64(Status.Speed));
    if State >= 0 then
      SetNodeIntegerProperty(Fan^.DeviceNode, 'fan.target-rpm', Int64(Fan^.States.States[State].Speed));
  end;
end;

procedure AppendField(Text: PChar; Value: QWord; Given: Boolean; Scale: QWord; Last: Boolean);
begin
  if Given then
    AppendDecimalText(Text, TextCapacity, Value * Scale)
  else
    AppendText(Text, TextCapacity, 'not-defined');
  if not Last then
    AppendText(Text, TextCapacity, ':');
end;

{ fan_attr.c's stateN. }
procedure PublishStates(Fan: PAcpiFan);
var
  Index: Integer;
  Name: array[0..23] of Char;
  Text: array[0..TextCapacity - 1] of Char;
  State: ^TAcpiFanState;
begin
  if Fan^.DeviceNode = nil then
    Exit;
  SetNodeIntegerProperty(Fan^.DeviceNode, 'fan.acpi4', Ord(Fan^.Acpi4));
  if not Fan^.Acpi4 then
    Exit;
  SetNodeIntegerProperty(Fan^.DeviceNode, 'fan.fine-grain-control', Ord(Fan^.Information.FineGrain));
  SetNodeIntegerProperty(Fan^.DeviceNode, 'fan.states', Fan^.States.Count);
  for Index := 0 to Fan^.States.Count - 1 do
  begin
    State := @Fan^.States.States[Index];
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'fan.state');
    AppendDecimalText(@Name[0], SizeOf(Name), Index);
    Text[0] := #0;
    AppendField(@Text[0], State^.Control, (State^.Control <> FanValueNotGiven) and (State^.Control <= 100), 1, False);
    AppendField(@Text[0], State^.TripPoint, (State^.TripPoint <> FanValueNotGiven) and (State^.TripPoint <= 9), 1,
      False);
    AppendField(@Text[0], State^.Speed, State^.Speed <> FanValueNotGiven, 1, False);
    AppendField(@Text[0], State^.NoiseLevel, State^.NoiseLevel <> FanValueNotGiven, 100, False);
    AppendField(@Text[0], State^.Power, State^.Power <> FanValueNotGiven, 1, True);
    SetNodeTextProperty(Fan^.DeviceNode, @Name[0], @Text[0]);
  end;
end;

procedure CreateMonitor(Fan: PAcpiFan);
var
  Index: Integer;
  PowerGiven: Boolean;
begin
  Fan^.FanChannel := -1;
  Fan^.PowerChannel := -1;
  Fan^.Monitor := RegisterHardwareMonitor(Fan^.DeviceNode, 'acpi_fan', @RefreshFan, Fan);
  if Fan^.Monitor = nil then
    Exit;
  Fan^.FanChannel := AddHwmonSensor(Fan^.Monitor, HwmonFan, nil);
  PowerGiven := False;
  if Fan^.Acpi4 and not Fan^.Information.FineGrain then
    for Index := 0 to Fan^.States.Count - 1 do
      if FanValueIsGiven(Fan^.States.States[Index].Power) then
        PowerGiven := True;
  if PowerGiven then
    Fan^.PowerChannel := AddHwmonSensor(Fan^.Monitor, HwmonPower, nil);
end;

{ --- Notify and cooling ------------------------------------------------------------------ }

procedure NoteFan(Context: Pointer; Value: LongWord);
var
  Fan: PAcpiFan;
  Status: TAcpiFanStatus;
begin
  Fan := PAcpiFan(Context);
  if Value <> FanStateChanged then
    Exit;
  if not ReadStatus(Fan, Status) then
    DebugWriteLine('[acpi-fan] Error retrieving current fan status')
  else
    UpdateTripPoints(Fan, Status);
  if Fan^.Monitor <> nil then
    RefreshFan(Fan^.Monitor);
end;

function SetFanSpeed(Context: Pointer; Percent: LongWord): Boolean;
begin
  LockAmlInterpreter;
  Result := SetAcpiFanPercent(PAmlNode(Context), Percent);
  UnlockAmlInterpreter;
end;

procedure RegisterCooling(Fan: PAcpiFan);
var
  Name: array[0..7] of Char;
begin
  Fan^.CoolingNumber := -1;
  if FindCoolingDevice(Fan^.Node) >= 0 then
    Exit;
  if TextIsEqual(@Fan^.Device^.HardwareId[0], 'PNP0C0B') then
    CopyText(@Name[0], 'Fan', SizeOf(Name))
  else
  begin
    { acpi_device_bid: the node's own name. }
    Move(Fan^.Node^.Name, Name[0], 4);
    Name[4] := #0;
  end;
  Fan^.CoolingNumber := RegisterCoolingDevice(@Name[0], CoolingAcpiDevice, @SetFanSpeed, Fan^.Node);
end;

function UpdatePower(Fan: PAcpiFan): Boolean;
begin
  LockAmlInterpreter;
  Result := UpdateAcpiFanPower(Fan^.Node);
  UnlockAmlInterpreter;
end;

{ acpi_fan_resume. }
procedure ResumeFan(Context: Pointer);
var
  Fan: PAcpiFan;
begin
  Fan := PAcpiFan(Context);
  if Fan^.HasStatus then
    StartTripNotifications(Fan);
  if not Fan^.Acpi4 and not UpdatePower(Fan) then
    DebugWriteLine('[acpi-fan] Error updating fan power state');
end;

procedure SayFan(Fan: PAcpiFan);
begin
  DebugBeginMessage;
  DebugWriteTag('acpi-fan');
  DebugWrite(@Fan^.Device^.Path[0]);
  if Fan^.Acpi4 then
  begin
    DebugWrite(': ACPI 4.0 fan, ');
    if Fan^.Information.FineGrain then
    begin
      DebugWrite('fine grain control in steps of ');
      DebugWriteDecimal(Fan^.Information.StepSize);
    end
    else
    begin
      DebugWriteDecimal(Fan^.States.Count);
      DebugWrite(' performance states');
    end;
  end
  else if Fan^.HasStatus then
    DebugWrite(': fan with _FST, on and off by its power state')
  else
    DebugWrite(': fan on and off by its power state');
  if Fan^.TripGranularity <> 0 then
  begin
    DebugWrite(', speed trip points every ');
    DebugWriteDecimal(Fan^.TripGranularity);
    DebugWrite(' rpm');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The driver ---------------------------------------------------------------------------- }

function ProbeFan(Device: PPlatformDevice): Boolean;
var
  Fan: PAcpiFan;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  Fan := AllocateZeroedKernelMemory(SizeOf(TAcpiFan));
  if Fan = nil then
    Exit;
  Fan^.Device := Device;
  Fan^.Node := PAmlNode(Device^.Node);
  Fan^.DeviceNode := PDeviceNode(Device^.DeviceNode);
  Fan^.FanChannel := -1;
  Fan^.PowerChannel := -1;
  LockAmlInterpreter;
  Fan^.HasStatus := HasMethod(Fan^.Node, '_FST');
  Fan^.Acpi4 := Fan^.HasStatus and IsAcpi4Fan(Fan^.Node);
  UnlockAmlInterpreter;
  if Fan^.Acpi4 and not ReadAcpi4Objects(Fan) then
  begin
    FreeKernelMemory(Fan);
    Exit;
  end;
  if Fan^.HasStatus then
  begin
    if not StartExtensions(Fan) then
    begin
      FreeKernelMemory(Fan);
      Exit;
    end;
    CreateMonitor(Fan);
    Fan^.Notified := InstallAcpiDeviceNotify(Fan^.Node, @NoteFan, Fan);
    if not Fan^.Notified then
    begin
      if Fan^.Monitor <> nil then
        UnregisterHardwareMonitor(Fan^.Monitor);
      FreeKernelMemory(Fan);
      Exit;
    end;
    StartTripNotifications(Fan);
  end;
  if not Fan^.Acpi4 and not UpdatePower(Fan) then
  begin
    DebugWriteLine('[acpi-fan] Failed to set initial power state');
    if Fan^.Notified then
      RemoveAcpiDeviceNotify(Fan^.Node);
    if Fan^.Monitor <> nil then
      UnregisterHardwareMonitor(Fan^.Monitor);
    FreeKernelMemory(Fan);
    Exit;
  end;
  PublishStates(Fan);
  RegisterCooling(Fan);
  RegisterPowerHandler('acpi-fan', PowerStageDevices, nil, @ResumeFan, Fan);
  if Fan^.DeviceNode <> nil then
    Fan^.DeviceNode^.DriverContext := Fan;
  SayFan(Fan);
  Result := True;
end;

function StopFan(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Fan: PAcpiFan;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  Fan := PAcpiFan(Node^.DriverContext);
  if Fan^.Notified then
    RemoveAcpiDeviceNotify(Fan^.Node);
  Fan^.Notified := False;
  if Fan^.Monitor <> nil then
    UnregisterHardwareMonitor(Fan^.Monitor);
  Fan^.Monitor := nil;
  UnregisterPowerHandlersWith(Fan);
  if Fan^.CoolingNumber >= 0 then
    UnregisterCoolingDevice(Fan^.CoolingNumber);
  Fan^.CoolingNumber := -1;
end;

procedure RemoveFan(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    FreeKernelMemory(Node^.DriverContext);
    Node^.DriverContext := nil;
  end;
end;

const
  FanIds: array[0..10] of PChar = ('INT3404', 'INTC1044', 'INTC1048', 'INTC1063', 'INTC106A', 'INTC10A2',
    'INTC10D6', 'INTC10FE', 'INTC10F5', 'PNP0C0B', nil);
  FanDriver: TPlatformDriver = (Name: 'acpi-fan'; Ids: @FanIds[0]; Probe: @ProbeFan);

procedure RegisterAcpiFanDriver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(FanDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(FanDriver, @StopFan, @RemoveFan, nil, nil);
end;

end.
