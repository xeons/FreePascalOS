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
  Bringing a HID over I2C device up (Drivers.I2cHid's steps 1, 2, 4 and
  5) and handing its inputs to whoever consumes them: a precision
  touchpad (Drivers.Touchpad) or a pointer (Drivers.UsbPointer).

  A precision touchpad starts as a mouse; it is told to send multi-touch
  reports by its Input Mode feature (3), with surface and button
  reporting switched on, as Windows and Linux's hid-multitouch do; its
  Contact Count Maximum and Pad Type are read first. A device that
  resets on its own (an input of length 0 out of the blue) has forgotten
  that: it is told again, and every finger counts as lifted.

  The report descriptor and the first inputs are written to the log in
  hexadecimal: with the log the only feedback from a real laptop, that
  is what tells a descriptor this driver reads wrongly.
}
unit Drivers.I2cHidSetup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidReports,
  Drivers.UsbPointer,
  Drivers.Touchpad,
  Io.HidFunctions,
  Drivers.I2cHidDevice;

type
  THidConsumers = record
    Touchpad: PTouchpad;
    Pointer: PUsbPointer;
    { A sensor hub: its sensor collections handed to the hid-sensor-hub
      driver (a function sub-node, Io.HidFunctions). }
    SensorHub: PHidFunction;
    Description: THidDescription;
    InputsLogged: LongWord;
    Resets: LongWord;
  end;

{ Steps 1-5; False (logged) if the device cannot be used. }
function BringUpHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers): Boolean;
{ Hands the input just read (Hid^.Input) on; False if it held nothing
  (no more inputs wait). }
function DispatchHidInput(Hid: PI2cHidDevice; var Consumers: THidConsumers): Boolean;
{ Around a suspend: the device's power (SET_POWER sleep, a sensor off),
  and back (the bus set up again, power on, a touchpad's mode, a sensor
  on). On the device's thread. }
procedure PutHidDeviceToSleep(Hid: PI2cHidDevice; var Consumers: THidConsumers);
procedure WakeHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers);
{ Every finger lifted and every button let go (the input class hold of
  a stop). On the device's thread. }
procedure ReleaseHidInputs(var Consumers: THidConsumers);
{ Its driver stops (Linux's i2c_hid_core_remove): its inputs let go of,
  the touchpad parked, the pointer and light sensor given back, the
  device put to sleep. On the device's thread. }
procedure ShutDownHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.DriverRecords,
  Abi.SystemCalls,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiProperties,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Io.PlatformConnections,
  Io.I2cBuses,
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Io.SensorMountMatrix,
  Drivers.HidDigitizer,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Io.DeviceNodes,
  Io.SubFunctions,
  Io.SubFunctionMatching,
  Drivers.I2cHidProtocol,
  Debug.Output;

const
  ResetMilliseconds = 1000;
  PolledResetMilliseconds = 100;
  LoggedInputs = 3;
  HexBytesPerLine = 32;
  MaximumLoggedInputBytes = 64;
  FeatureCapacity = 64;

procedure Say(Hid: PI2cHidDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayFailure(Hid: PI2cHidDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(': FAILED: ');
  DebugWrite(Text);
  DebugWrite(' (');
  DebugWrite(I2cResultText(Hid^.LastResult));
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ Bytes as hexadecimal lines, Title on the first. }
procedure WriteHexLines(Hid: PI2cHidDevice; Title: PChar; Data: PByte; Length: LongWord);
var
  Position: LongWord;
  Index: LongWord;
begin
  Position := 0;
  repeat
    DebugBeginMessage;
    DebugWriteTag('i2c-hid');
    if Position = 0 then
    begin
      DebugWrite(Title);
      DebugWrite(' (');
      DebugWriteDecimal(Length);
      DebugWrite(' bytes):');
    end
    else
      DebugWrite('  ');
    Index := 0;
    while (Index < HexBytesPerLine) and (Position + Index < Length) do
    begin
      DebugWrite(' ');
      DebugWriteHex(Data[Position + Index], 2);
      Inc(Index);
    end;
    DebugWriteLine('');
    DebugEndMessage;
    Inc(Position, HexBytesPerLine);
  until Position >= Length;
end;

{ --- Steps ----------------------------------------------------------------------- }

function FindDescriptorRegister(Hid: PI2cHidDevice): Boolean;
var
  Number: QWord;
begin
  Result := False;
  if (Hid^.Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Result := HidDescriptorRegister(PAmlNode(Hid^.Device^.Node), Hid^.DescriptorRegister);
  UnlockAmlInterpreter;
  { Some firmware says it in _DSD instead. }
  if not Result and DevicePropertyInteger(Hid^.Device^.Properties, 'hid-descr-addr', Number) and
     (Number <= $FFFF) then
  begin
    Hid^.DescriptorRegister := Word(Number);
    Result := True;
  end;
end;

procedure ReportDescriptor(Hid: PI2cHidDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(': HID descriptor at 0x');
  DebugWriteHex(Hid^.DescriptorRegister, 4);
  DebugWrite(': device ');
  DebugWriteHex(Hid^.Descriptor.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Hid^.Descriptor.ProductId, 4);
  DebugWrite(' version ');
  DebugWriteHex(Hid^.Descriptor.VersionId, 4);
  DebugWrite(', report descriptor ');
  DebugWriteDecimal(Hid^.Descriptor.ReportDescriptorLength);
  DebugWrite(' bytes at 0x');
  DebugWriteHex(Hid^.Descriptor.ReportDescriptorRegister, 4);
  DebugWrite(', input 0x');
  DebugWriteHex(Hid^.Descriptor.InputRegister, 4);
  DebugWrite(' (');
  DebugWriteDecimal(Hid^.Descriptor.MaximumInputLength);
  DebugWrite(' bytes), command 0x');
  DebugWriteHex(Hid^.Descriptor.CommandRegister, 4);
  DebugWrite(', data 0x');
  DebugWriteHex(Hid^.Descriptor.DataRegister, 4);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ Resets the device and waits for it to say it is done. }
procedure ResetDevice(Hid: PI2cHidDevice);
var
  Deadline: QWord;
  Payload: PByte;
  PayloadLength: LongWord;
  Waited: QWord;
  Attended: Boolean;
begin
  if not SetHidPower(Hid, HidI2cPowerOn) then
    SayFailure(Hid, 'power on');
  ResetEvent(Hid^.Attended);
  if not SendHidReset(Hid) then
  begin
    SayFailure(Hid, 'reset');
    Exit;
  end;
  if Hid^.Attention = AttentionPolled then
  begin
    SleepMilliseconds(PolledResetMilliseconds);
    ReadHidInput(Hid);
  end
  else
  begin
    Deadline := ResetMilliseconds;
    Waited := 0;
    Attended := False;
    repeat
      WaitForEventWithOptions(Hid^.Attended, 10, False);
      ResetEvent(Hid^.Attended);
      Inc(Waited, 10);
      { A level interrupt's device is read when it fired (Linux waits
        for the reset's interrupt), and the line unmasked after. }
      if Hid^.Attention = AttentionLevelInterrupt then
      begin
        if not HidAttentionAsserted(Hid) then
          Continue;
        Attended := True;
        if ReadHidInput(Hid) and
           (DecodeInput(@Hid^.Input[0], Hid^.InputLength, Payload, PayloadLength) = HidI2cInputReset) then
          Break;
        RearmHidAttention(Hid);
      end
      else if ReadHidInput(Hid) and
         (DecodeInput(@Hid^.Input[0], Hid^.InputLength, Payload, PayloadLength) = HidI2cInputReset) then
        Break;
    until Waited >= Deadline;
    RearmHidAttention(Hid);
    if (Hid^.Attention = AttentionLevelInterrupt) and not Attended then
    begin
      { The line never fired: read by polling instead (the reset's
        answer read now). }
      DisconnectHidAttention(Hid);
      Say(Hid, 'its level interrupt did not fire for the reset: read every 10 ms instead');
      ReadHidInput(Hid);
    end
    else if Waited >= Deadline then
      Say(Hid, 'the device did not say its reset finished within a second; going on');
  end;
  if not HidI2cPowerOnAfterReset(Hid^.Descriptor.VendorId) then
    Say(Hid, 'ELAN: not powered on again after the reset (Linux''s i2c-hid quirk)')
  else if not SetHidPower(Hid, HidI2cPowerOn) then
    SayFailure(Hid, 'power on after the reset');
end;

{ The feature reports a precision touchpad is set up with. }
procedure ReadTouchpadFeatures(Hid: PI2cHidDevice; constref Layout: TTouchpadLayout; out PadType: LongInt;
  out ContactCountMaximum: LongInt);
var
  Report: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
begin
  PadType := PadTypeUnknown;
  ContactCountMaximum := 0;
  if not Layout.ContactCountMaximum.Present then
    Exit;
  Length := GetHidReport(Hid, HidI2cReportFeature, Layout.ContactCountMaximum.ReportId, @Report[0],
    SizeOf(Report));
  if Length = 0 then
  begin
    SayFailure(Hid, 'reading the touchpad''s contact count maximum');
    Exit;
  end;
  ContactCountMaximum := ReadFeatureValue(Layout, Layout.ContactCountMaximum, @Report[0], Length, 0);
  if Layout.PadType.Present and (Layout.PadType.ReportId = Layout.ContactCountMaximum.ReportId) then
    PadType := ReadFeatureValue(Layout, Layout.PadType, @Report[0], Length, PadTypeUnknown);
end;

function SetFeature(Hid: PI2cHidDevice; constref Layout: TTouchpadLayout; constref Feature: TTouchpadFeature;
  Value: LongInt; constref Also: TTouchpadFeature; AlsoValue: LongInt): Boolean;
var
  Report: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
  Start: LongWord;
begin
  Result := False;
  Length := BuildFeatureReport(Layout, Feature, Value, @Report[0], SizeOf(Report));
  if Length = 0 then
    Exit;
  { A second feature in the same report (surface and button switches). }
  if Also.Present and (Also.ReportId = Feature.ReportId) then
  begin
    Start := 0;
    if Layout.UsesReportIds then
      Start := 1;
    WriteFieldValue(Also.Field, @Report[Start], Length - Start, AlsoValue);
  end;
  Result := SetHidReport(Hid, HidI2cReportFeature, Feature.ReportId, @Report[0], Length);
end;

{ Multi-touch reports, surface and buttons on. }
procedure SetTouchpadMode(Hid: PI2cHidDevice; constref Layout: TTouchpadLayout);
var
  NoFeature: TTouchpadFeature;
  ModeSet: Boolean;
begin
  FillMemory(@NoFeature, SizeOf(NoFeature), 0);
  { Set before the message is begun: a message holds the log's lock at
    the highest level, where the I2C transfer may not wait. }
  ModeSet := Layout.InputMode.Present and
    SetFeature(Hid, Layout, Layout.InputMode, InputModeMultiTouch, NoFeature, 0);
  DebugBeginMessage;
  DebugWriteTag('touchpad');
  DebugWrite(@Hid^.Device^.Path[0]);
  if not Layout.InputMode.Present then
    DebugWriteLine(': no Input Mode feature: the device is taken as it reports')
  else if ModeSet then
  begin
    DebugWrite(': input mode set to multi-touch (feature report ');
    DebugWriteDecimal(Layout.InputMode.ReportId);
    DebugWriteLine(')');
  end
  else
  begin
    DebugWrite(': FAILED: setting input mode (');
    DebugWrite(I2cResultText(Hid^.LastResult));
    DebugWriteLine(')');
  end;
  DebugEndMessage;
  if Layout.SurfaceSwitch.Present then
  begin
    if not SetFeature(Hid, Layout, Layout.SurfaceSwitch, 1, Layout.ButtonSwitch, 1) then
      SayFailure(Hid, 'switching surface and button reporting on');
  end
  else if Layout.ButtonSwitch.Present then
    SetFeature(Hid, Layout, Layout.ButtonSwitch, 1, NoFeature, 0);
end;

procedure TakeTouchpad(Hid: PI2cHidDevice; constref Layout: TTouchpadLayout; var Consumers: THidConsumers);
var
  PadType: LongInt;
  ContactCountMaximum: LongInt;
begin
  ReadTouchpadFeatures(Hid, Layout, PadType, ContactCountMaximum);
  SetTouchpadMode(Hid, Layout);
  Consumers.Touchpad := CreateTouchpad(Layout, PadType, ContactCountMaximum, @Hid^.Device^.Path[0]);
end;

{ --- The sensor hub's collections -------------------------------------------------- }

function HubGetReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
begin
  Result := GetHidReport(PI2cHidDevice(Context), Kind, Id, Buffer, Capacity);
end;

function HubSetReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Length: LongWord): Boolean;
begin
  Result := SetHidReport(PI2cHidDevice(Context), Kind, Id, Buffer, Length);
end;

{ A string element's text, cut to Capacity - 1 characters; False if it
  is no string. }
function ElementText(constref Element: TAmlValue; Text: PChar; Capacity: LongWord): Boolean;
var
  Length: LongWord;
  Index: LongInt;
begin
  Result := False;
  Text[0] := #0;
  if Element.Kind <> AmlString then
    Exit;
  Length := ValueLength(Element);
  if Length >= Capacity then
    Length := Capacity - 1;
  for Index := 0 to Length - 1 do
    Text[Index] := Char(ValueData(Element)[Index]);
  Text[Length] := #0;
  Result := True;
end;

{ The accelerometer's mount matrix from the device's firmware, as
  Linux's IIO reads it: the "mount-matrix" device property (nine
  strings, iio_read_mount_matrix), else the ROTM method (three strings,
  iio_read_acpi_mount_matrix). }
procedure ReadFirmwareMountMatrix(Hid: PI2cHidDevice; Fn: PHidFunction);
var
  Value: TAmlValue;
  Rows: array[0..8, 0..15] of Char;
  Items: array[0..8] of PChar;
  Index: LongWord;
  Found: Boolean;
begin
  Found := False;
  if FindDeviceProperty(Hid^.Device^.Properties, 'mount-matrix', Value) and (Value.Kind = AmlPackage) and
     (Value.Package^.Count = 9) then
  begin
    Found := True;
    for Index := 0 to 8 do
    begin
      Items[Index] := @Rows[Index][0];
      if not ElementText(Value.Package^.Elements[Index], @Rows[Index][0], SizeOf(Rows[Index])) then
        Found := False;
    end;
    if Found and MountMatrixFromStrings(Items, @Fn^.FirmwareMountMatrix[0], SizeOf(Fn^.FirmwareMountMatrix)) then
      CopyText(@Fn^.FirmwareMountMatrixSource[0], 'acpi mount-matrix', SizeOf(Fn^.FirmwareMountMatrixSource))
    else
      Found := False;
  end;
  if Found or (Hid^.Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  if EvaluatePath(PAmlNode(Hid^.Device^.Node), 'ROTM', nil, 0, Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package^.Count = 3) and
       ElementText(Value.Package^.Elements[0], @Rows[0][0], SizeOf(Rows[0])) and
       ElementText(Value.Package^.Elements[1], @Rows[1][0], SizeOf(Rows[1])) and
       ElementText(Value.Package^.Elements[2], @Rows[2][0], SizeOf(Rows[2])) and
       MountMatrixFromRows(@Rows[0][0], @Rows[1][0], @Rows[2][0], @Fn^.FirmwareMountMatrix[0],
         SizeOf(Fn^.FirmwareMountMatrix)) then
      CopyText(@Fn^.FirmwareMountMatrixSource[0], 'acpi ROTM', SizeOf(Fn^.FirmwareMountMatrixSource));
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

{ The hub's sensors in the log, each with the driver Linux would give
  it (hid-sensor-hub's HID-SENSOR-<usage> cells). }
procedure SayHubSensors(Hid: PI2cHidDevice; constref Table: THidFieldTable);
var
  List: THidSensorCollections;
  Index: Integer;
  Accelerometer: TAccelerometerSensor;
  Light: TAmbientLightSensor;
  Usage: Word;
begin
  ListHidSensorCollections(Table, List);
  for Index := 0 to List.Count - 1 do
  begin
    Usage := List.Items[Index].Usage;
    DebugBeginMessage;
    DebugWriteTag('i2c-hid');
    DebugWrite(@Hid^.Device^.Path[0]);
    DebugWrite(': sensor HID-SENSOR-20');
    DebugWriteHex(Usage, 4);
    DebugWrite(' (');
    if List.Items[Index].Kind = HidCollectionPhysical then
      DebugWrite('physical')
    else
      DebugWrite('application');
    DebugWrite(' collection ');
    DebugWriteDecimal(List.Items[Index].Collection);
    DebugWrite('): ');
    if FindAccelerometer(Table, List.Items[Index].Collection, Accelerometer) then
    begin
      DebugWrite(SensorIioName(Usage));
      DebugWrite(', report ');
      DebugWriteDecimal(Accelerometer.Common.ReportId);
    end
    else if (Usage = SensorTypeAmbientLight) and FindAmbientLightSensor(Table, Light) then
    begin
      DebugWrite('als, report ');
      DebugWriteDecimal(Light.ReportId);
    end
    else if Usage = SensorTypeOtherCustom then
      DebugWrite('a custom sensor: Linux''s hid-sensor-custom (raw fields, no IIO device); not used')
    else if Usage = SensorTypeCollection then
      DebugWrite('the hub''s collection')
    else
      DebugWrite('not used');
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

{ A function sub-node for the sensor collections (the whole device: a
  sensor hub is nothing else), as Linux's i2c-hid hands the device to
  hid-sensor-hub. }
function MakeSensorHub(Hid: PI2cHidDevice; Descriptor: PByte; Length: LongWord;
  constref Table: THidFieldTable): PHidFunction;
var
  Fn: PHidFunction;
  Identity: TSubFunctionIdentity;
  Index: LongInt;
  NameText: PChar;
begin
  Result := nil;
  Fn := PHidFunction(AllocateZeroedKernelMemory(SizeOf(THidFunction)));
  if Fn = nil then
    Exit;
  Fn^.Descriptor := PByte(AllocateKernelMemory(Length));
  if Fn^.Descriptor = nil then
  begin
    FreeKernelMemory(Fn);
    Exit;
  end;
  CopyMemory(Fn^.Descriptor, Descriptor, Length);
  InitializeHidFunction(Fn^);
  Fn^.DescriptorLength := Length;
  Fn^.Context := Hid;
  Fn^.GetReport := @HubGetReport;
  Fn^.SetReport := @HubSetReport;
  Fn^.BusType := HidBusI2c;
  Fn^.Vendor := Hid^.Descriptor.VendorId;
  Fn^.Product := Hid^.Descriptor.ProductId;
  Fn^.Version := Hid^.Descriptor.VersionId;
  Fn^.NumberedReports := Table.UsesReportIds;
  Fn^.Application := (LongWord(HidPageSensor) shl 16) or 1;
  Fn^.MaximumInput := Hid^.Descriptor.MaximumInputLength;
  for Index := 0 to Table.FieldCount - 1 do
    AddHidFunctionReportId(Fn^, Table.Fields[Index].ReportId);
  CopyText(@Fn^.Location[0], @Hid^.Device^.Path[0], SizeOf(Fn^.Location));
  ReadFirmwareMountMatrix(Hid, Fn);
  FillMemory(@Identity, SizeOf(Identity), 0);
  NameText := HidSensorHubFunction;
  CopyText(@Identity.Name[0], NameText, SizeOf(Identity.Name));
  if CreateSubFunctionNode(PDeviceNode(Hid^.Node), 'sensor-hub', Identity, 'HID sensor hub', Fn) = nil then
  begin
    FreeKernelMemory(Fn^.Descriptor);
    FreeKernelMemory(Fn);
    Exit;
  end;
  Result := Fn;
end;

procedure FreeSensorHub(var Fn: PHidFunction);
begin
  if Fn = nil then
    Exit;
  SetHidInputSink(Fn, nil, nil);
  FreeKernelMemory(Fn^.Descriptor);
  FreeKernelMemory(Fn);
  Fn := nil;
end;

{ The report descriptor read and parsed; its consumers made. }
function TakeReportDescriptor(Hid: PI2cHidDevice; var Consumers: THidConsumers): Boolean;
var
  Descriptor: PByte;
  Length: LongWord;
  Table: PHidFieldTable;
  Layout: PTouchpadLayout;
  TableBuilt: Boolean;
begin
  Result := False;
  Descriptor := PByte(AllocateKernelMemory(MaximumReportDescriptor));
  Table := PHidFieldTable(AllocateKernelMemory(SizeOf(THidFieldTable)));
  Layout := PTouchpadLayout(AllocateKernelMemory(SizeOf(TTouchpadLayout)));
  if (Descriptor <> nil) and (Table <> nil) and (Layout <> nil) then
  begin
    Length := ReadReportDescriptor(Hid, Descriptor, MaximumReportDescriptor);
    if Length = 0 then
      SayFailure(Hid, 'reading the report descriptor')
    else
    begin
      WriteHexLines(Hid, 'report descriptor', Descriptor, Length);
      AddDriverRecord(DriverRecordI2cHidReportDescriptor, @Hid^.Device^.Path[0], nil, Descriptor, Length);
      ParseHidDescription(Descriptor, Length, Consumers.Description);
      TableBuilt := BuildHidFieldTable(Descriptor, Length, Table^);
      if TableBuilt and FindTouchpadLayout(Table^, Layout^) then
        TakeTouchpad(Hid, Layout^, Consumers)
      else if Consumers.Description.HasPointer then
        Consumers.Pointer := CreateUsbPointer(Consumers.Description.PointerLayout)
      else
      begin
        if TableBuilt then
          SayHubSensors(Hid, Table^);
        if TableBuilt and HasDrivenHidSensor(Table^) then
          Consumers.SensorHub := MakeSensorHub(Hid, Descriptor, Length, Table^);
        if Consumers.SensorHub <> nil then
          Say(Hid, 'a sensor hub: its collections are hid-sensor-hub''s')
        else
          Say(Hid, 'neither a touchpad, a pointer nor a sensor driven here: not used');
      end;
      Result := (Consumers.Touchpad <> nil) or (Consumers.Pointer <> nil) or (Consumers.SensorHub <> nil);
    end;
  end;
  if Descriptor <> nil then
    FreeKernelMemory(Descriptor);
  if Table <> nil then
    FreeKernelMemory(Table);
  if Layout <> nil then
    FreeKernelMemory(Layout);
end;

function BringUpHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers): Boolean;
begin
  Result := False;
  if not PrepareI2cBus(Hid^.Bus, Hid^.Speed) then
  begin
    Say(Hid, 'FAILED: its I2C controller could not be set up');
    Exit;
  end;
  if not PowerUpPlatformDevice(Hid^.Device) then
    Say(Hid, 'its _PS0 failed; going on');
  if not FindDescriptorRegister(Hid) then
  begin
    Say(Hid, 'FAILED: _DSM does not say where the HID descriptor is');
    Exit;
  end;
  if not ReadHidDescriptor(Hid) then
  begin
    DebugBeginMessage;
    DebugWriteTag('i2c-hid');
    DebugWrite(@Hid^.Device^.Path[0]);
    DebugWrite(': FAILED: reading the HID descriptor at 0x');
    DebugWriteHex(Hid^.DescriptorRegister, 4);
    DebugWrite(' (');
    DebugWrite(I2cResultText(Hid^.LastResult));
    DebugWrite(', length ');
    DebugWriteDecimal(Hid^.Descriptor.DescriptorLength);
    DebugWrite(', version 0x');
    DebugWriteHex(Hid^.Descriptor.Version, 4);
    DebugWriteLine(')');
    DebugEndMessage;
    Exit;
  end;
  ReportDescriptor(Hid);
  ConnectHidAttention(Hid);
  ResetDevice(Hid);
  Result := TakeReportDescriptor(Hid, Consumers);
end;

{ --- Inputs ---------------------------------------------------------------------- }

procedure DeviceWasReset(Hid: PI2cHidDevice; var Consumers: THidConsumers);
begin
  Inc(Consumers.Resets);
  if Consumers.Resets <= 3 then
    Say(Hid, 'the device reset itself: setting it up again');
  if Consumers.Touchpad <> nil then
  begin
    ReleaseTouchpadContacts(Consumers.Touchpad);
    SetTouchpadMode(Hid, Consumers.Touchpad^.Assembler.Layout);
  end;
end;

function DispatchHidInput(Hid: PI2cHidDevice; var Consumers: THidConsumers): Boolean;
var
  Payload: PByte;
  PayloadLength: LongWord;
  Logged: LongWord;
begin
  Result := False;
  case DecodeInput(@Hid^.Input[0], Hid^.InputLength, Payload, PayloadLength) of
    HidI2cInputReset:
      begin
        { Polled devices answer 0 when they have nothing. }
        if Hid^.Attention <> AttentionPolled then
          DeviceWasReset(Hid, Consumers);
        Exit;
      end;
    HidI2cInputNothing, HidI2cInputDamaged:
      Exit;
  end;
  if Consumers.InputsLogged < LoggedInputs then
  begin
    Inc(Consumers.InputsLogged);
    Logged := PayloadLength;
    if Logged > MaximumLoggedInputBytes then
      Logged := MaximumLoggedInputBytes;
    WriteHexLines(Hid, 'input', Payload, Logged);
  end;
  if (Consumers.Touchpad <> nil) and
     ((not Consumers.Touchpad^.Assembler.Layout.UsesReportIds) or
      (Payload[0] = Consumers.Touchpad^.Assembler.Layout.Input.ReportId)) then
    HandleTouchpadReport(Consumers.Touchpad, Payload, PayloadLength)
  else if (Consumers.Pointer <> nil) and
     (HidTargetPointer in HidReportTargets(Consumers.Description, Payload, PayloadLength)) then
    HandleUsbPointerReport(Consumers.Pointer, Payload, PayloadLength)
  else if (Consumers.SensorHub <> nil) and HidFunctionTakesReport(Consumers.SensorHub^, Payload, PayloadLength) then
    DeliverHidInput(Consumers.SensorHub, Payload, PayloadLength);
  Result := True;
end;

{ --- Suspend ------------------------------------------------------------------------ }

procedure PutHidDeviceToSleep(Hid: PI2cHidDevice; var Consumers: THidConsumers);
begin
  TellHidFunctionPower(Consumers.SensorHub, False);
  if Consumers.Touchpad <> nil then
    ReleaseTouchpadContacts(Consumers.Touchpad);
  if not SetHidPower(Hid, HidI2cPowerSleep) then
    SayFailure(Hid, 'power to sleep');
end;

procedure WakeHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers);
begin
  { Suspend to RAM reset the controller; deep idle states may have too. }
  ForgetI2cBusSetup(Hid^.Bus);
  if not PrepareI2cBus(Hid^.Bus, Hid^.Speed) then
  begin
    Say(Hid, 'FAILED: its I2C controller could not be set up again after the suspend');
    Exit;
  end;
  if not SetHidPower(Hid, HidI2cPowerOn) then
    SayFailure(Hid, 'power on after the suspend');
  if Consumers.Touchpad <> nil then
    SetTouchpadMode(Hid, Consumers.Touchpad^.Assembler.Layout);
  TellHidFunctionPower(Consumers.SensorHub, True);
end;

procedure ReleaseHidInputs(var Consumers: THidConsumers);
begin
  if Consumers.Touchpad <> nil then
    ReleaseTouchpadContacts(Consumers.Touchpad);
  if Consumers.Pointer <> nil then
    ResetUsbPointer(Consumers.Pointer);
end;

procedure ShutDownHidDevice(Hid: PI2cHidDevice; var Consumers: THidConsumers);
begin
  { Its sub-node's driver stopped before this one. }
  FreeSensorHub(Consumers.SensorHub);
  if Consumers.Touchpad <> nil then
  begin
    ParkTouchpad(Consumers.Touchpad);
    Consumers.Touchpad := nil;
  end;
  if Consumers.Pointer <> nil then
  begin
    StopUsbPointer(Consumers.Pointer);
    Consumers.Pointer := nil;
  end;
  if not SetHidPower(Hid, HidI2cPowerSleep) then
    SayFailure(Hid, 'power to sleep as its driver stops');
end;

end.
