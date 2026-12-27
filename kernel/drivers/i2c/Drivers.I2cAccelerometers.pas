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
  I2C accelerometers the ACPI namespace describes (Linux 7.3.7's
  bmc150_accel_i2c, kxcjk1013 and mxc4005, their ACPI match tables):
  each device gets a thread that waits for the chip's power-up (5 ms
  for bmc150, 20 ms for kxcjk-1013), runs KIOX010A's laptop-mode _DSM,
  sets the chip up (Drivers.AccelerometerChips), and registers it in the
  sensor class as Linux's IIO device: its name (bmc150's chip name,
  "mxc4005", else the ACPI device's name as Linux's dev_name gives it,
  "i2c-KIOX000A:00"), in_accel_x/y/z_raw and in_accel_scale, the
  sampling frequency, the mount matrix (bmc150's BOSC0200 ROTM, else
  ROMS or ROMK with their labels; kxcjk-1013 and mxc4005: ROTM, else
  the "mount-matrix" property; identity otherwise) and the label
  (KIOX010A "accel-display", KIOX020A "accel-base", DUAL250E's). The
  thread then reads the axes every 100 ms.

  A BOSC0200 or DUAL250E device with a second I2cSerialBus has a
  second chip in the base (bmc150_acpi_dual_accel_probe's
  "<HID>:base" client): it is set up and registered too, with ROMK and
  "accel-base"; for DUAL250E the angle _DSM (function 3) is told 270
  then, 100 ms later, 90 degrees so the EC enables the keyboard, at the
  start and a second after each resume.

  Suspend puts each chip to sleep (bmc150 suspend mode, kxcjk-1013
  standby, mxc4005 CONTROL saved) and resume brings it back as Linux's
  system sleep callbacks do. A stop ends the thread, puts the chips to
  sleep and withdraws the sensors.
}
unit Drivers.I2cAccelerometers;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterI2cAccelerometerDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Kernel.Events,
  Kernel.Scheduler,
  Processes.Thread,
  Memory.KernelHeap,
  Firmware.AmlNamespace,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Firmware.AcpiConnections,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiProperties,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Io.I2cBuses,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DeviceTreeBus,
  Kernel.Threads,
  Io.AcpiMatching,
  Io.PowerManagement,
  Io.Sensors,
  Io.SensorMountMatrix,
  Drivers.AccelerometerChips,
  Debug.Output;

const
  PollMilliseconds = 100;
  EndMilliseconds = 2000;
  ThreadStackSize = 128 * 1024;
  ThreadPriority = 12;
  MaximumChips = 2;

  { 7681541e-8827-4239-8d9d-36be7fe12542 }
  Dual250eUuid: TAcpiUuid = ($1E, $54, $81, $76, $27, $88, $39, $42, $8D, $9D, $36, $BE, $7F, $E1, $25, $42);
  Dual250eSetAngleFunction = 3;
  { 1f339696-d475-4e26-8cad-2e9f8e6d7a91 }
  Kiox010aUuid: TAcpiUuid = ($96, $96, $33, $1F, $75, $D4, $26, $4E, $8C, $AD, $2E, $9F, $8E, $6D, $7A, $91);
  Kiox010aSetLaptopMode = 1;

type
  PAccelerometer = ^TAccelerometer;
  PAccelerometerChip = ^TAccelerometerChip;

  TAccelerometerChip = record
    Owner: PAccelerometer;
    Bus: PI2cBus;
    Address: Word;
    Speed: LongWord;
    Base: Boolean;
    Access: TAccelerometerBus;
    State: TAccelerometerState;
    Sensor: PSensor;
    Name: array[0..SensorTextLength - 1] of Char;
    Matrix: array[0..MountMatrixTextLength - 1] of Char;
    MatrixSource: array[0..SensorTextLength - 1] of Char;
    LabelText: array[0..SensorTextLength - 1] of Char;
    Ready: Boolean;
    Failures: LongWord;
  end;

  TAccelerometer = record
    Device: PPlatformDevice;
    Node: PDeviceNode;
    HardwareId: PChar;
    Match: TAccelerometerMatch;
    ChipCount: LongInt;
    Chips: array[0..MaximumChips - 1] of TAccelerometerChip;
    Stopping: Boolean;
    Suspended: Boolean;
    WantSuspend: Boolean;
    WantResume: Boolean;
    KeyboardAngleAfterResume: Boolean;
    Wake: TEvent;
    Answered: TEvent;
    Ended: TEvent;
  end;

procedure AppendText(Destination, Source: PChar; Capacity: LongWord);
var
  Length: LongWord;
begin
  Length := TextLength(Destination);
  if Length < Capacity then
    CopyText(Destination + Length, Source, Capacity - Length);
end;

procedure Say(Chip: PAccelerometerChip; Text: PChar);
begin
  DebugBeginMessage;
  DebugWrite('[accel] ');
  DebugWrite(@Chip^.Owner^.Device^.Path[0]);
  if Chip^.Base then
    DebugWrite(' (base)');
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Register access ------------------------------------------------------------------------- }

function ChipRead(Context: Pointer; Reg: Byte; out Value: Byte): Boolean;
var
  Chip: PAccelerometerChip;
begin
  Chip := PAccelerometerChip(Context);
  Value := 0;
  Result := I2cTransfer(Chip^.Bus, Chip^.Address, @Reg, 1, @Value, 1) = I2cDone;
end;

function ChipWrite(Context: Pointer; Reg: Byte; Value: Byte): Boolean;
var
  Chip: PAccelerometerChip;
  Data: array[0..1] of Byte;
begin
  Chip := PAccelerometerChip(Context);
  Data[0] := Reg;
  Data[1] := Value;
  Result := I2cTransfer(Chip^.Bus, Chip^.Address, @Data[0], 2, nil, 0) = I2cDone;
end;

function ChipReadRun(Context: Pointer; Reg: Byte; Data: PByte; Count: LongWord): Boolean;
var
  Chip: PAccelerometerChip;
begin
  Chip := PAccelerometerChip(Context);
  Result := I2cTransfer(Chip^.Bus, Chip^.Address, @Reg, 1, Data, Count) = I2cDone;
end;

procedure ChipWait(Context: Pointer; Microseconds: LongWord);
begin
  SleepMilliseconds((Microseconds + 999) div 1000);
end;

{ --- Firmware -------------------------------------------------------------------------------- }

function ElementText(constref Element: TAmlValue; Text: PChar; Capacity: LongWord): Boolean;
var
  Length: LongWord;
  Index: LongWord;
begin
  Result := False;
  Text[0] := #0;
  if Element.Kind <> AmlString then
    Exit;
  Length := ValueLength(Element);
  if Length >= Capacity then
    Length := Capacity - 1;
  Index := 0;
  while Index < Length do
  begin
    Text[Index] := Char(ValueData(Element)[Index]);
    Inc(Index);
  end;
  Text[Length] := #0;
  Result := True;
end;

function HasMethod(Device: PPlatformDevice; Name: PChar): Boolean;
begin
  Result := (Device^.Node <> nil) and (FindChild(PAmlNode(Device^.Node), SegmentOf(Name)) <> nil);
end;

{ iio_read_acpi_mount_matrix: Method's three strings. }
function ReadAcpiMountMatrix(Chip: PAccelerometerChip; Method: PChar): Boolean;
var
  Value: TAmlValue;
  Rows: array[0..2, 0..31] of Char;
  Device: PPlatformDevice;
begin
  Result := False;
  Device := Chip^.Owner^.Device;
  if not HasMethod(Device, Method) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  if EvaluatePath(PAmlNode(Device^.Node), Method, nil, 0, Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package^.Count = 3) and
       ElementText(Value.Package^.Elements[0], @Rows[0][0], SizeOf(Rows[0])) and
       ElementText(Value.Package^.Elements[1], @Rows[1][0], SizeOf(Rows[1])) and
       ElementText(Value.Package^.Elements[2], @Rows[2][0], SizeOf(Rows[2])) and
       MountMatrixFromRows(@Rows[0][0], @Rows[1][0], @Rows[2][0], @Chip^.Matrix[0], SizeOf(Chip^.Matrix)) then
    begin
      CopyText(@Chip^.MatrixSource[0], 'acpi ', SizeOf(Chip^.MatrixSource));
      AppendText(@Chip^.MatrixSource[0], Method, SizeOf(Chip^.MatrixSource));
      Result := True;
    end
    else
      Say(Chip, 'Unknown ACPI mount matrix format');
    ReleaseValue(Value);
  end
  else
    Say(Chip, 'Failed to get ACPI mount matrix');
  UnlockAmlInterpreter;
end;

{ iio_read_mount_matrix: the "mount-matrix" property's nine strings. }
function ReadPropertyMountMatrix(Chip: PAccelerometerChip): Boolean;
var
  Value: TAmlValue;
  Rows: array[0..8, 0..15] of Char;
  Items: array[0..8] of PChar;
  Index: LongInt;
begin
  Result := False;
  if not FindDeviceProperty(Chip^.Owner^.Device^.Properties, 'mount-matrix', Value) or
     (Value.Kind <> AmlPackage) or (Value.Package^.Count <> 9) then
    Exit;
  for Index := 0 to 8 do
  begin
    Items[Index] := @Rows[Index][0];
    if not ElementText(Value.Package^.Elements[Index], @Rows[Index][0], SizeOf(Rows[Index])) then
      Exit;
  end;
  Result := MountMatrixFromStrings(Items, @Chip^.Matrix[0], SizeOf(Chip^.Matrix));
  if Result then
    CopyText(@Chip^.MatrixSource[0], 'acpi mount-matrix', SizeOf(Chip^.MatrixSource));
end;

procedure PlaceChip(Chip: PAccelerometerChip);
var
  Owner: PAccelerometer;
  Found: Boolean;
begin
  Owner := Chip^.Owner;
  CopyText(@Chip^.Matrix[0], IdentityMountMatrixText, SizeOf(Chip^.Matrix));
  CopyText(@Chip^.MatrixSource[0], 'identity', SizeOf(Chip^.MatrixSource));
  CopyText(@Chip^.LabelText[0], Owner^.Match.LabelText, SizeOf(Chip^.LabelText));
  Found := False;
  if Owner^.Match.Family = AccelerometerBmc150 then
  begin
    { bmc150_apply_acpi_orientation }
    if TextIsEqual(Owner^.HardwareId, 'BOSC0200') then
    begin
      if HasMethod(Owner^.Device, 'ROTM') then
        Found := ReadAcpiMountMatrix(Chip, 'ROTM')
      else if Chip^.Base and HasMethod(Owner^.Device, 'ROMK') then
      begin
        CopyText(@Chip^.LabelText[0], 'accel-base', SizeOf(Chip^.LabelText));
        Found := ReadAcpiMountMatrix(Chip, 'ROMK');
      end
      else if not Chip^.Base and HasMethod(Owner^.Device, 'ROMS') then
      begin
        CopyText(@Chip^.LabelText[0], 'accel-display', SizeOf(Chip^.LabelText));
        Found := ReadAcpiMountMatrix(Chip, 'ROMS');
      end;
    end
    else if TextIsEqual(Owner^.HardwareId, 'DUAL250E') then
    begin
      if Chip^.Base then
        CopyText(@Chip^.LabelText[0], 'accel-base', SizeOf(Chip^.LabelText))
      else
        CopyText(@Chip^.LabelText[0], 'accel-display', SizeOf(Chip^.LabelText));
    end;
  end
  else
    Found := ReadAcpiMountMatrix(Chip, 'ROTM');
  if not Found then
    ReadPropertyMountMatrix(Chip);
end;

{ bmc150_acpi_set_angle_dsm: aux0 0, the angle; the rest zero. }
function SetDualAngle(Owner: PAccelerometer; Angle: LongWord): Boolean;
var
  Arguments: array[0..19] of Byte;
  Index: LongInt;
begin
  for Index := 0 to High(Arguments) do
    Arguments[Index] := 0;
  Arguments[4] := Byte(Angle);
  Arguments[5] := Byte(Angle shr 8);
  Result := False;
  if (Owner^.Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  if CheckDeviceFunctions(PAmlNode(Owner^.Device^.Node), Dual250eUuid, 0,
       QWord(1) shl Dual250eSetAngleFunction) then
  begin
    Result := EvaluateDeviceFunctionWithBuffer(PAmlNode(Owner^.Device^.Node), Dual250eUuid, 0,
      Dual250eSetAngleFunction, @Arguments[0], SizeOf(Arguments));
    if not Result then
      DebugWriteLine('[accel] Failed to call DSM to enable keyboard and touchpad');
  end;
  UnlockAmlInterpreter;
end;

{ bmc150_acpi_enable_keyboard }
function EnableDualKeyboard(Owner: PAccelerometer): Boolean;
begin
  Result := SetDualAngle(Owner, 270);
  if not Result then
    Exit;
  SleepMilliseconds(100);
  Result := SetDualAngle(Owner, 90);
end;

{ --- The chips ------------------------------------------------------------------------------- }

function StartChip(Chip: PAccelerometerChip): Boolean;
var
  Owner: PAccelerometer;
  Scale: array[0..SensorTextLength - 1] of Char;
  Micro: LongInt;
begin
  Result := False;
  Owner := Chip^.Owner;
  Chip^.Access.Context := Chip;
  Chip^.Access.ReadRegister := @ChipRead;
  Chip^.Access.WriteRegister := @ChipWrite;
  Chip^.Access.ReadRegisters := @ChipReadRun;
  Chip^.Access.Wait := @ChipWait;
  if not PrepareI2cBus(Chip^.Bus, Chip^.Speed) then
  begin
    Say(Chip, 'FAILED: its I2C controller could not be set up');
    Exit;
  end;
  if not InitializeAccelerometer(Chip^.State, Chip^.Access, Owner^.Match) then
  begin
    DebugBeginMessage;
    DebugWrite('[accel] ');
    DebugWrite(@Owner^.Device^.Path[0]);
    if (Owner^.Match.Family = AccelerometerBmc150) and (Chip^.State.Chip < 0) then
    begin
      DebugWrite(': Invalid chip ');
      DebugWriteHex(Chip^.State.ChipId, 1);
      DebugWriteLine('');
    end
    else
      DebugWriteLine(': FAILED: the chip did not answer its setup');
    DebugEndMessage;
    Exit;
  end;
  { indio_dev->name: bmc150's chip name, "mxc4005", else dev_name. }
  if AccelerometerName(Chip^.State, @Chip^.Name[0]) <> @Chip^.Name[0] then
    CopyText(@Chip^.Name[0], AccelerometerName(Chip^.State, @Chip^.Name[0]), SizeOf(Chip^.Name));
  PlaceChip(Chip);
  Chip^.Sensor := RegisterSensor(Owner^.Node, @Chip^.Name[0]);
  if Chip^.Sensor = nil then
  begin
    Say(Chip, 'FAILED: no sensor');
    Exit;
  end;
  Micro := AccelerometerScaleMicro(Chip^.State);
  if Micro < 0 then
    Micro := 0;
  MicroScaleText(Micro, @Scale[0], SizeOf(Scale));
  AddSensorChannel(Chip^.Sensor, 'accel_x', @Scale[0]);
  AddSensorChannel(Chip^.Sensor, 'accel_y', @Scale[0]);
  AddSensorChannel(Chip^.Sensor, 'accel_z', @Scale[0]);
  SetSensorSampling(Chip^.Sensor, AccelerometerSamplingMilliHertz(Chip^.State));
  SetSensorMountMatrix(Chip^.Sensor, @Chip^.Matrix[0], @Chip^.MatrixSource[0]);
  if Chip^.LabelText[0] <> #0 then
    SetSensorLabel(Chip^.Sensor, @Chip^.LabelText[0]);
  Chip^.Ready := True;
  DebugBeginMessage;
  DebugWrite('[accel] ');
  DebugWrite(@Owner^.Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(Owner^.HardwareId);
  if Chip^.Base then
    DebugWrite(', base');
  DebugWrite('): ');
  DebugWrite(@Chip^.Name[0]);
  DebugWrite(', chip id 0x');
  DebugWriteHex(Chip^.State.ChipId, 2);
  DebugWrite(', scale ');
  DebugWrite(@Scale[0]);
  DebugWrite(', mount matrix from ');
  DebugWrite(@Chip^.MatrixSource[0]);
  if Chip^.LabelText[0] <> #0 then
  begin
    DebugWrite(', ');
    DebugWrite(@Chip^.LabelText[0]);
  end;
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

procedure ReadChip(Chip: PAccelerometerChip);
var
  Reading: TAccelerationReading;
begin
  if not Chip^.Ready then
    Exit;
  if not ReadAcceleration(Chip^.State, Chip^.Access, Reading) then
  begin
    Inc(Chip^.Failures);
    if Chip^.Failures <= 3 then
      Say(Chip, 'failed to read axes');
    Exit;
  end;
  ReportSensorValue(Chip^.Sensor, 0, Reading[0], False);
  ReportSensorValue(Chip^.Sensor, 1, Reading[1], False);
  ReportSensorValue(Chip^.Sensor, 2, Reading[2], True);
end;

procedure RunAccelerometer(Context: Pointer);
var
  Owner: PAccelerometer;
  Index: LongInt;
  Started: LongInt;
  IsDual: Boolean;
begin
  Owner := PAccelerometer(Context);
  IsDual := (Owner^.Match.Family = AccelerometerBmc150) and
    (TextIsEqual(Owner^.HardwareId, 'BOSC0200') or TextIsEqual(Owner^.HardwareId, 'DUAL250E'));
  { The power-up time: bmc150 5 ms, kxcjk-1013 20 ms. }
  if Owner^.Match.Family = AccelerometerKxcjk then
    SleepMilliseconds(20)
  else if Owner^.Match.Family = AccelerometerBmc150 then
    SleepMilliseconds(5);
  if (Owner^.Match.Family = AccelerometerKxcjk) and (Owner^.Match.AcpiType = KionixAcpiKiox010a) and
     (Owner^.Device^.Node <> nil) and AcpiNamespaceIsLoaded then
  begin
    LockAmlInterpreter;
    EvaluateDeviceFunctionStatus(PAmlNode(Owner^.Device^.Node), Kiox010aUuid, 1, Kiox010aSetLaptopMode);
    UnlockAmlInterpreter;
  end;
  Started := 0;
  for Index := 0 to Owner^.ChipCount - 1 do
    if not Owner^.Stopping and StartChip(@Owner^.Chips[Index]) then
      Inc(Started);
  if IsDual and (Owner^.ChipCount > 1) and Owner^.Chips[1].Ready and
     TextIsEqual(Owner^.HardwareId, 'DUAL250E') then
    Owner^.KeyboardAngleAfterResume := EnableDualKeyboard(Owner);
  if Started = 0 then
    SetNodeReason(Owner^.Node, 'the accelerometer did not answer (the log says how)');
  while not Owner^.Stopping do
  begin
    WaitForEventWithOptions(Owner^.Wake, PollMilliseconds, False);
    ResetEvent(Owner^.Wake);
    if Owner^.Stopping then
      Break;
    if Owner^.WantSuspend then
    begin
      Owner^.WantSuspend := False;
      for Index := 0 to Owner^.ChipCount - 1 do
        if Owner^.Chips[Index].Ready then
          SuspendAccelerometer(Owner^.Chips[Index].State, Owner^.Chips[Index].Access);
      Owner^.Suspended := True;
      SignalEvent(Owner^.Answered);
      Continue;
    end;
    if Owner^.WantResume then
    begin
      Owner^.WantResume := False;
      for Index := 0 to Owner^.ChipCount - 1 do
        if Owner^.Chips[Index].Ready then
        begin
          ForgetI2cBusSetup(Owner^.Chips[Index].Bus);
          PrepareI2cBus(Owner^.Chips[Index].Bus, Owner^.Chips[Index].Speed);
          ResumeAccelerometer(Owner^.Chips[Index].State, Owner^.Chips[Index].Access);
        end;
      Owner^.Suspended := False;
      SignalEvent(Owner^.Answered);
      { bmc150_acpi_resume_handler: a second after the resume. }
      if Owner^.KeyboardAngleAfterResume then
      begin
        SleepMilliseconds(1000);
        EnableDualKeyboard(Owner);
      end;
      Continue;
    end;
    if Owner^.Suspended then
      Continue;
    for Index := 0 to Owner^.ChipCount - 1 do
      ReadChip(@Owner^.Chips[Index]);
  end;
  for Index := 0 to Owner^.ChipCount - 1 do
    if Owner^.Chips[Index].Ready then
      SuspendAccelerometer(Owner^.Chips[Index].State, Owner^.Chips[Index].Access);
  SignalEvent(Owner^.Ended);
end;

procedure SuspendHandler(Context: Pointer);
var
  Owner: PAccelerometer;
begin
  Owner := PAccelerometer(Context);
  ResetEvent(Owner^.Answered);
  Owner^.WantSuspend := True;
  SignalEvent(Owner^.Wake);
  WaitForEventWithOptions(Owner^.Answered, 1000, False);
end;

procedure ResumeHandler(Context: Pointer);
var
  Owner: PAccelerometer;
begin
  Owner := PAccelerometer(Context);
  ResetEvent(Owner^.Answered);
  Owner^.WantResume := True;
  SignalEvent(Owner^.Wake);
  WaitForEventWithOptions(Owner^.Answered, 1000, False);
end;

{ --- The driver ------------------------------------------------------------------------------ }

var
  Matches: array[0..AccelerometerAcpiIdCount] of TDeviceMatch;
  Description: TDriverDescription;

function MatchedId(Node: PDeviceNode): PChar;
var
  Index: LongInt;
begin
  for Index := 0 to AccelerometerAcpiIdCount - 1 do
    if AcpiIdentityHasId(Node^.Acpi, AccelerometerAcpiIds[Index]) then
      Exit(AccelerometerAcpiIds[Index]);
  Result := nil;
end;

function AddChip(Owner: PAccelerometer; constref Connection: TAcpiSerialBusConnection; Base: Boolean): Boolean;
var
  Chip: PAccelerometerChip;
begin
  Result := False;
  if Connection.TenBitAddressing or (Owner^.ChipCount >= MaximumChips) then
    Exit;
  Chip := @Owner^.Chips[Owner^.ChipCount];
  Chip^.Owner := Owner;
  Chip^.Base := Base;
  Chip^.Address := Connection.Address;
  Chip^.Speed := Connection.Speed;
  if Chip^.Speed = 0 then
    Chip^.Speed := I2cFastSpeed;
  Chip^.Bus := FindI2cBus(Owner^.Device, @Connection.Source[0]);
  if Chip^.Bus = nil then
    Exit;
  { dev_name: "i2c-<HID>:00" (the base: "i2c-<HID>:base"). }
  CopyText(@Chip^.Name[0], 'i2c-', SizeOf(Chip^.Name));
  AppendText(@Chip^.Name[0], @Owner^.Device^.HardwareId[0], SizeOf(Chip^.Name));
  if Base then
    AppendText(@Chip^.Name[0], ':base', SizeOf(Chip^.Name))
  else
    AppendText(@Chip^.Name[0], ':00', SizeOf(Chip^.Name));
  Inc(Owner^.ChipCount);
  Result := True;
end;

function StartAccelerometerNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Owner: PAccelerometer;
  Index: LongInt;
  Found: LongInt;
  Id: PChar;
begin
  Device := PlatformDeviceOfNode(Node);
  Id := MatchedId(Node);
  if (Device = nil) or (Id = nil) then
    Exit(DeviceStartDeclined);
  Owner := PAccelerometer(AllocateZeroedKernelMemory(SizeOf(TAccelerometer)));
  if Owner = nil then
    Exit(DeviceStartFailed);
  Owner^.Device := Device;
  Owner^.Node := Node;
  Owner^.HardwareId := Id;
  Owner^.Match := MatchAccelerometerId(Id);
  Found := 0;
  for Index := 0 to Device^.Resources.SerialBusCount - 1 do
    if Device^.Resources.SerialBuses[Index].BusType = SerialBusI2c then
    begin
      { The second one only for bmc150's dual devices. }
      if (Found = 1) and not ((Owner^.Match.Family = AccelerometerBmc150) and
         (TextIsEqual(Id, 'BOSC0200') or TextIsEqual(Id, 'DUAL250E'))) then
        Break;
      if Found >= MaximumChips then
        Break;
      AddChip(Owner, Device^.Resources.SerialBuses[Index], Found = 1);
      Inc(Found);
    end;
  if Owner^.ChipCount = 0 then
  begin
    SetNodeReason(Node, 'no I2C connection with a driven controller');
    FreeKernelMemory(Owner);
    Exit(DeviceStartFailed);
  end;
  InitializeEvent(Owner^.Wake, EventKindNotification, False);
  InitializeEvent(Owner^.Answered, EventKindNotification, False);
  InitializeEvent(Owner^.Ended, EventKindNotification, False);
  Node^.DriverContext := Owner;
  if CreateSystemThread(@RunAccelerometer, Owner, ThreadPriority, 'Accelerometer', False, ThreadStackSize) = nil then
  begin
    Node^.DriverContext := nil;
    FreeKernelMemory(Owner);
    Exit(DeviceStartFailed);
  end;
  RegisterPowerHandler('accelerometer', PowerStageDevices, @SuspendHandler, @ResumeHandler, Owner);
  Device^.DriverName := 'i2c-accelerometer';
  Result := DeviceStartOk;
end;

function StopAccelerometerNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Owner: PAccelerometer;
begin
  Owner := PAccelerometer(Node^.DriverContext);
  if Owner = nil then
    Exit(True);
  UnregisterPowerHandlersWith(Owner);
  Owner^.Stopping := True;
  SignalEvent(Owner^.Wake);
  Result := WaitForEventWithOptions(Owner^.Ended, EndMilliseconds, False) = WaitSignaled;
end;

procedure RemoveAccelerometerNode(Node: PDeviceNode);
var
  Owner: PAccelerometer;
  Index: LongInt;
  Device: PPlatformDevice;
begin
  Owner := PAccelerometer(Node^.DriverContext);
  Node^.DriverContext := nil;
  Device := PlatformDeviceOfNode(Node);
  if Device <> nil then
    Device^.DriverName := nil;
  if Owner = nil then
    Exit;
  for Index := 0 to Owner^.ChipCount - 1 do
    if Owner^.Chips[Index].Sensor <> nil then
      UnregisterSensor(Owner^.Chips[Index].Sensor);
  FreeKernelMemory(Owner);
end;

procedure RegisterI2cAccelerometerDriver;
var
  Index: LongInt;
begin
  for Index := 0 to AccelerometerAcpiIdCount - 1 do
    Matches[Index] := AcpiIdMatch(DeviceBusI2c, AccelerometerAcpiIds[Index], nil);
  Matches[AccelerometerAcpiIdCount] := EndOfMatches;
  RegisterBusDriver(Description, DeviceBusI2c, 'i2c-accelerometer', @Matches[0], DeviceServiceIoSystem,
    @StartAccelerometerNode);
  Description.StopDevice := @StopAccelerometerNode;
  Description.RemoveDevice := @RemoveAccelerometerNode;
end;

end.
