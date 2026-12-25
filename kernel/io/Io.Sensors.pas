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
  The sensor class: the machine's sensors as Linux's IIO subsystem shows
  them (drivers/iio/industrialio-core.c; the HID sensors' drivers/iio/
  light/hid-sensor-als.c, accel/hid-sensor-accel-3d.c, orientation/
  hid-sensor-incl-3d.c): a device "iio:deviceN" with its name ("als",
  "accel_3d", "incli_3d") and a channel per quantity, each with
  in_<channel>_raw and in_<channel>_scale (the raw value times the scale
  is the quantity in IIO's units: lux, m/s^2, degrees), the reading's
  age, and the sampling frequency in Hz.

  Channels of one type with an axis each ("accel_x", "accel_y",
  "accel_z") share their scale, as IIO's info_mask_shared_by_type has
  it: one in_accel_scale (in_gravity_scale for a gravity vector's
  gravity_x to gravity_z). An accelerometer has its mount matrix
  (in_accel_mount_matrix or in_gravity_mount_matrix, IIO's "1, 0, 0; 0, 1, 0; 0, 0, 1"), this
  kernel's mount_matrix_source (where it came from:
  Io.SensorMountMatrix), and when its place is known a label
  ("accel-base", "accel-display": IIO's label, which iio-sensor-proxy
  reads).

  A driver registers its sensor and channels, then reports raw values
  from its thread (passive level; a spin lock keeps a reading whole).
  The sensor is held across its driver's restart (claimed back with its
  name; the new driver adds its channels again).
}
unit Io.Sensors;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices;

const
  MaximumSensorChannels = 8;
  SensorTextLength = 24;

type
  TSensorChannel = record
    Name: array[0..SensorTextLength - 1] of Char;
    Scale: array[0..SensorTextLength - 1] of Char;
    Raw: Int64;
  end;

  PSensor = ^TSensor;
  TSensor = record
    Device: PClassDevice;
    Name: array[0..SensorTextLength - 1] of Char;
    ChannelCount: LongInt;
    Channels: array[0..MaximumSensorChannels - 1] of TSensorChannel;
    { Readings so far and the last one's time (uptime ms). }
    Readings: QWord;
    LastTime: QWord;
    { Thousandths of a Hz; 0 unknown. }
    SamplingMilliHertz: LongWord;
    { '' when the sensor has none. }
    MountMatrix: array[0..47] of Char;
    MountMatrixSource: array[0..SensorTextLength - 1] of Char;
    LabelText: array[0..SensorTextLength - 1] of Char;
  end;

{ Name: the IIO name ("als"). Passive level. }
function RegisterSensor(Node: PDeviceNode; Name: PChar): PSensor;
procedure UnregisterSensor(Sensor: PSensor);
{ A channel ("illuminance", "accel_x") and its scale as IIO writes it
  ("0.001000"); its index, -1 if full. }
function AddSensorChannel(Sensor: PSensor; Name, Scale: PChar): LongInt;
procedure SetSensorSampling(Sensor: PSensor; MilliHertz: LongWord);
{ The accelerometer's mount matrix (IIO's text) and where it came from. }
procedure SetSensorMountMatrix(Sensor: PSensor; Matrix, Source: PChar);
{ IIO's label ("accel-base", "accel-display"). }
procedure SetSensorLabel(Sensor: PSensor; LabelText: PChar);
{ A reading of one channel; Complete: the last channel of a reading. }
procedure ReportSensorValue(Sensor: PSensor; Channel: LongInt; Raw: Int64; Complete: Boolean);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Clock,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes;

const
  MaximumSensors = 16;

var
  Lock: TMutex;
  ReadingLock: TSpinLock;
  Ready: Boolean;
  Sensors: array[0..MaximumSensors - 1] of PSensor;
  Routines: TClassDeviceRoutines;

procedure CopyReading(Sensor: PSensor; out Copy: TSensor);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(ReadingLock);
  Copy := Sensor^;
  ReleaseSpinLock(ReadingLock, PreviousLevel);
end;

{ The type of a channel with an axis ("accel" of "accel_x"), into
  Kind; False if it has none. }
function ChannelType(Name: PChar; Kind: PChar; Capacity: LongWord): Boolean;
var
  Length: LongWord;
begin
  Result := False;
  Length := 0;
  while Name[Length] <> #0 do
    Inc(Length);
  if (Length < 3) or (Name[Length - 2] <> '_') or not (Name[Length - 1] in ['x', 'y', 'z']) then
    Exit;
  if Length - 2 >= Capacity then
    Exit;
  CopyText(Kind, Name, Length - 1);
  Result := True;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TSensor;
  Index: LongInt;
  Name: array[0..ClassAttributeNameLength - 1] of Char;
  Text: array[0..ClassAttributeTextLength - 1] of Char;
  Kind: array[0..SensorTextLength - 1] of Char;
  Previous: array[0..SensorTextLength - 1] of Char;
  Typed: Boolean;
begin
  CopyReading(PSensor(Device^.ClassData), Copy);
  AddTextAttribute(List, 'name', @Copy.Name[0]);
  if Copy.LabelText[0] <> #0 then
    AddTextAttribute(List, 'label', @Copy.LabelText[0]);
  Previous[0] := #0;
  for Index := 0 to Copy.ChannelCount - 1 do
  begin
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'in_');
    AppendText(@Name[0], SizeOf(Name), @Copy.Channels[Index].Name[0]);
    AppendText(@Name[0], SizeOf(Name), '_raw');
    AddIntegerAttribute(List, @Name[0], Copy.Channels[Index].Raw);
    Typed := ChannelType(@Copy.Channels[Index].Name[0], @Kind[0], SizeOf(Kind));
    { The type's scale once, with its first axis. }
    if Typed and TextIsEqual(@Kind[0], @Previous[0]) then
      Continue;
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'in_');
    if Typed then
    begin
      AppendText(@Name[0], SizeOf(Name), @Kind[0]);
      CopyText(@Previous[0], @Kind[0], SizeOf(Previous));
    end
    else
      AppendText(@Name[0], SizeOf(Name), @Copy.Channels[Index].Name[0]);
    AppendText(@Name[0], SizeOf(Name), '_scale');
    AddTextAttribute(List, @Name[0], @Copy.Channels[Index].Scale[0]);
  end;
  if Copy.MountMatrix[0] <> #0 then
  begin
    { Named for the axes' type, as IIO's IIO_SHARED_BY_TYPE mount
      matrix: in_accel_mount_matrix, in_gravity_mount_matrix. }
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'in_');
    if Previous[0] <> #0 then
      AppendText(@Name[0], SizeOf(Name), @Previous[0])
    else
      AppendText(@Name[0], SizeOf(Name), 'accel');
    AppendText(@Name[0], SizeOf(Name), '_mount_matrix');
    AddTextAttribute(List, @Name[0], @Copy.MountMatrix[0]);
    AddTextAttribute(List, 'mount_matrix_source', @Copy.MountMatrixSource[0]);
  end;
  if Copy.SamplingMilliHertz <> 0 then
  begin
    Text[0] := #0;
    AppendDecimalText(@Text[0], SizeOf(Text), Copy.SamplingMilliHertz div 1000);
    AppendText(@Text[0], SizeOf(Text), '.');
    if Copy.SamplingMilliHertz mod 1000 < 100 then
      AppendText(@Text[0], SizeOf(Text), '0');
    if Copy.SamplingMilliHertz mod 1000 < 10 then
      AppendText(@Text[0], SizeOf(Text), '0');
    AppendDecimalText(@Text[0], SizeOf(Text), Copy.SamplingMilliHertz mod 1000);
    AddNamedAttribute(List, 'sampling_frequency', Copy.SamplingMilliHertz, @Text[0]);
  end;
  AddIntegerAttribute(List, 'readings', Int64(Copy.Readings));
  if Copy.Readings > 0 then
    AddIntegerAttribute(List, 'reading_age_ms', Int64(UptimeMilliseconds - Copy.LastTime));
end;

procedure Release(Device: PClassDevice);
var
  Index: LongInt;
begin
  AcquireMutex(Lock);
  for Index := 0 to MaximumSensors - 1 do
    if Sensors[Index] = PSensor(Device^.ClassData) then
      Sensors[Index] := nil;
  ReleaseMutex(Lock);
  FreeKernelMemory(Device^.ClassData);
end;

procedure EnsureReady;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  InitializeSpinLock(ReadingLock);
  Routines.Describe := @Describe;
  Routines.Release := @Release;
  Ready := True;
end;

function RegisterSensor(Node: PDeviceNode; Name: PChar): PSensor;
var
  Fresh: PSensor;
  Device: PClassDevice;
  Claimed: Boolean;
  DeviceName: array[0..ClassDeviceNameLength - 1] of Char;
  PreviousOwner: TLedgerOwner;
  Slot: LongInt;
  Index: LongInt;
  Kept: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateZeroedKernelMemory(SizeOf(TSensor));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit(nil);
  CopyText(@Fresh^.Name[0], Name, SizeOf(Fresh^.Name));
  DeviceName[0] := #0;
  AppendText(@DeviceName[0], SizeOf(DeviceName), 'iio:device');
  AppendDecimalText(@DeviceName[0], SizeOf(DeviceName), NextClassDeviceNumber(DeviceClassSensor, 'iio:device'));
  { A held sensor of this node keeps its name; one that is not held is
    another sensor of the same name (a hub's second accel_3d, as Linux
    has two hid-sensor-accel-3d devices) and gets its own device. }
  AcquireMutex(Lock);
  Slot := -1;
  Kept := False;
  for Index := 0 to MaximumSensors - 1 do
    if not Kept and (Sensors[Index] <> nil) and (Sensors[Index]^.Device <> nil) and
       (Sensors[Index]^.Device^.Node = Pointer(Node)) and TextIsEqual(@Sensors[Index]^.Name[0], Name) and
       ClassDeviceIsHeld(Sensors[Index]^.Device) then
    begin
      CopyText(@DeviceName[0], @Sensors[Index]^.Device^.Name[0], SizeOf(DeviceName));
      Kept := True;
    end
    else if (Slot < 0) and (Sensors[Index] = nil) then
      Slot := Index;
  ReleaseMutex(Lock);
  Device := RegisterClassDevice(Node, DeviceClassSensor, @DeviceName[0], Name, @Routines, Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit(nil);
  end;
  Result := PSensor(Device^.ClassData);
  AcquireMutex(Lock);
  PreviousLevel := AcquireSpinLock(ReadingLock);
  Result^.Device := Device;
  if Claimed then
    Result^.ChannelCount := 0;
  ReleaseSpinLock(ReadingLock, PreviousLevel);
  if not Claimed and (Slot >= 0) then
    Sensors[Slot] := Result;
  ReleaseMutex(Lock);
  if Claimed then
    FreeKernelMemory(Fresh);
end;

procedure UnregisterSensor(Sensor: PSensor);
begin
  if Sensor <> nil then
    UnregisterClassDevice(Sensor^.Device);
end;

function AddSensorChannel(Sensor: PSensor; Name, Scale: PChar): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  if Sensor = nil then
    Exit(-1);
  PreviousLevel := AcquireSpinLock(ReadingLock);
  Result := Sensor^.ChannelCount;
  if Result < MaximumSensorChannels then
  begin
    ZeroMemory(@Sensor^.Channels[Result], SizeOf(TSensorChannel));
    CopyText(@Sensor^.Channels[Result].Name[0], Name, SensorTextLength);
    CopyText(@Sensor^.Channels[Result].Scale[0], Scale, SensorTextLength);
    Inc(Sensor^.ChannelCount);
  end
  else
    Result := -1;
  ReleaseSpinLock(ReadingLock, PreviousLevel);
end;

procedure SetSensorSampling(Sensor: PSensor; MilliHertz: LongWord);
begin
  if Sensor <> nil then
    Sensor^.SamplingMilliHertz := MilliHertz;
end;

procedure SetSensorMountMatrix(Sensor: PSensor; Matrix, Source: PChar);
var
  PreviousLevel: TPriorityLevel;
begin
  if Sensor = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(ReadingLock);
  CopyText(@Sensor^.MountMatrix[0], Matrix, SizeOf(Sensor^.MountMatrix));
  CopyText(@Sensor^.MountMatrixSource[0], Source, SizeOf(Sensor^.MountMatrixSource));
  ReleaseSpinLock(ReadingLock, PreviousLevel);
end;

procedure SetSensorLabel(Sensor: PSensor; LabelText: PChar);
var
  PreviousLevel: TPriorityLevel;
begin
  if Sensor = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(ReadingLock);
  CopyText(@Sensor^.LabelText[0], LabelText, SizeOf(Sensor^.LabelText));
  ReleaseSpinLock(ReadingLock, PreviousLevel);
end;

procedure ReportSensorValue(Sensor: PSensor; Channel: LongInt; Raw: Int64; Complete: Boolean);
var
  PreviousLevel: TPriorityLevel;
begin
  if (Sensor = nil) or (Channel < 0) then
    Exit;
  PreviousLevel := AcquireSpinLock(ReadingLock);
  if Channel < Sensor^.ChannelCount then
    Sensor^.Channels[Channel].Raw := Raw;
  if Complete then
  begin
    Inc(Sensor^.Readings);
    Sensor^.LastTime := UptimeMilliseconds;
  end;
  ReleaseSpinLock(ReadingLock, PreviousLevel);
end;

end.
