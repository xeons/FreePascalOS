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
  SteelSeries HID devices, as Linux 7.3.7's drivers/hid/hid-steelseries.c
  (the MSI RGB controllers) and hid-steelseries-arctis.c (the Arctis
  headsets' battery), through the USB core's control path and an
  interrupt IN pipe; the bytes are Drivers.SteelSeriesReports'. The
  SRW-S1 wheel is a game controller: its report descriptor fixup and its
  lights are the game pad driver's (Drivers.UsbGamepads with
  Drivers.SteelSeriesWheel).

  The driver "steelseries" matches the HID interfaces of the products of
  both Linux tables (a product rule, tried before the HID driver's
  fallback); an interface it does not want it declines, and the HID
  driver takes it, as Linux's drivers hand those to hid_hw_start's
  generic path:

  - MSI RGB (1038:1122 the keyboard's, 1038:1161 the light bar's): on
    the machines of Linux's DMI table and on interface 0 only, a
    multicolor light (red, green, blue; brightness 0 to 255, intensities
    255) named steelseries::kbd_backlight or steelseries::lightbar,
    whose every change sends the 524-byte report as a class SET_REPORT
    (wValue 0300h, interface 0). Elsewhere declined ("MSI RGB quirk not
    applicable"). The interface's report descriptor is read first: one
    with keyboard or pointer reports is left to the HID driver (Linux
    would drive both; these controllers carry the vendor collection
    only).
  - Arctis: the model's status interface (sync_interface) is taken: its
    reports are parsed (raw_event), a battery "steelseries_headset_
    battery_SERIAL" (scope device) registered, and the status requested
    100 ms after the start, then every 3 s for a model without an event
    interface; a model with one (async_interface, the Nova models'
    interface 5) has that interface taken too, its reports parsed into
    the same headset's status, and the status asked for again when it
    says the headset connected. Other interfaces are declined.

  Requests are made by a thread per headset; the light's report is sent
  from the lights class's call (passive level, under its lock).
  usb_set_wireless_status has no counterpart here (no wireless status
  attribute on USB interfaces).
}
unit Drivers.UsbSteelSeries;

{$mode objfpc}
{$pointermath on}

interface

{ Registers the driver (before the HID driver). }
procedure RegisterSteelSeriesDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Processes.Thread,
  Kernel.Threads,
  Memory.KernelHeap,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Io.Lights,
  Io.LightColors,
  Io.PowerSupplies,
  Io.PowerSupplyProperties,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Drivers.HidReports,
  Drivers.SteelSeriesReports,
  Debug.Output;

const
  DriverName = 'steelseries';
  RequestGetDescriptor = 6;
  RequestSetReport = $09;
  StandardFromInterface = $81;
  ClassRequestToInterface = $21;
  MaximumReportDescriptor = 4096;
  NameCapacity = 128;
  { What a stopping headset's thread is given to end. }
  EndMilliseconds = 6000;
  ThreadPriority = 12;

type
  PMsiRgbLight = ^TMsiRgbLight;
  TMsiRgbLight = record
    Usb: PUsbDevice;
    Product: Word;
    Light: PLight;
    { rgb_lock with rgb_buf. }
    Turn: TMutex;
    Report: TMsiRgbReport;
  end;

  PArctisHeadset = ^TArctisHeadset;
  TArctisHeadset = record
    { kref: the status interface's and the event interface's. }
    References: Int64;
    Usb: PUsbDevice;
    Model: TArctisModel;
    Node: PDeviceNode;
    Battery: PPowerSupply;
    BatteryName: array[0..63] of Char;
    Name: array[0..NameCapacity - 1] of Char;
    { The status, under Lock (raw_event's spin lock). }
    Lock: TSpinLock;
    Status: TArctisStatus;
    Removed: Boolean;
    { The thread's: woken for a change or a request now. }
    Wake: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
    RequestNow: Boolean;
    Changed: Boolean;
  end;

  TInterfaceRole = (RoleMsiRgb, RoleArctisSync, RoleArctisAsync);

  { What an interface's driver context is. }
  PSteelSeriesInterface = ^TSteelSeriesInterface;
  TSteelSeriesInterface = record
    Role: TInterfaceRole;
    Light: PMsiRgbLight;
    Headset: PArctisHeadset;
  end;

var
  HeadsetNumber: Int64 = 0;

{ --- Strings -------------------------------------------------------------------- }

procedure AppendText(Destination, Source: PChar; Capacity: LongWord);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  if Length + 1 >= Capacity then
    Exit;
  CopyText(Destination + Length, Source, Capacity - Length);
end;

function VendorOf(Usb: PUsbDevice): Word;
begin
  Result := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
end;

function ProductOf(Usb: PUsbDevice): Word;
begin
  Result := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
end;

{ usbhid_probe's hid->name: the maker's and the product's strings, a
  space between, or "HID vvvv:pppp". }
procedure ReadHidName(Usb: PUsbDevice; Name: PChar; Capacity: LongWord);
var
  Part: array[0..NameCapacity - 1] of Char;
  Hex: TNumberText;
begin
  Name[0] := #0;
  if UsbString(Usb, Usb^.DeviceDescriptor[14], @Part[0], SizeOf(Part)) then
    AppendText(Name, @Part[0], Capacity);
  if UsbString(Usb, Usb^.DeviceDescriptor[15], @Part[0], SizeOf(Part)) then
  begin
    if Name[0] <> #0 then
      AppendText(Name, ' ', Capacity);
    AppendText(Name, @Part[0], Capacity);
  end;
  if Name[0] = #0 then
  begin
    AppendText(Name, 'HID ', Capacity);
    AppendText(Name, FormatHexadecimal(VendorOf(Usb), 4, Hex), Capacity);
    AppendText(Name, ':', Capacity);
    AppendText(Name, FormatHexadecimal(ProductOf(Usb), 4, Hex), Capacity);
  end;
end;

procedure Say(Usb: PUsbDevice; Number: Byte; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': interface ');
  DebugWriteDecimal(Number);
  DebugWrite(': steelseries: ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ Unplugged: as a stop, then the record freed (its reports stopped with
  the device). }
procedure RemoveSteelSeries(Usb: PUsbDevice; Context: Pointer); forward;

{ --- MSI RGB -------------------------------------------------------------------- }

{ DMI_MATCH of Field (type 1 or 2) against nothing: its text. }
procedure ReadDmiText(StructureType: Byte; Field: Integer; Text: PChar; Capacity: LongInt);
var
  Header: TAbiSmbiosTables;
  Table: PByte;
begin
  Text[0] := #0;
  Table := ReportedSmbiosTable(Header);
  if Table <> nil then
    FindSmbiosString(Table, Header.TableLength, StructureType, Field, Text, Capacity);
end;

{ dmi_check_system(steelseries_msi_rgb_dmi_table). }
function MsiRgbMachine: Boolean;
var
  Vendor: array[0..63] of Char;
  Product: array[0..63] of Char;
  Board: array[0..63] of Char;
begin
  ReadDmiText(SmbiosTypeSystem, SmbiosManufacturerField, @Vendor[0], SizeOf(Vendor));
  ReadDmiText(SmbiosTypeSystem, SmbiosProductNameField, @Product[0], SizeOf(Product));
  ReadDmiText(SmbiosTypeBoard, SmbiosProductNameField, @Board[0], SizeOf(Board));
  Result := MsiRgbDmiMatches(@Vendor[0], @Product[0], @Board[0]);
end;

{ steelseries_msi_rgb_set_blocking. }
function SetMsiRgbColors(Context: Pointer; constref Components: TLightComponents): Boolean;
var
  Rgb: PMsiRgbLight;
begin
  Rgb := PMsiRgbLight(Context);
  if Rgb^.Usb^.IsGone then
    Exit(False);
  AcquireMutex(Rgb^.Turn);
  BuildMsiRgbReport(Rgb^.Product, Byte(Components[0]), Byte(Components[1]), Byte(Components[2]), Rgb^.Report);
  Result := UsbControlTransfer(Rgb^.Usb, ClassRequestToInterface, RequestSetReport, MsiRgbValue, 0,
    @Rgb^.Report[0], MsiRgbReportLength);
  ReleaseMutex(Rgb^.Turn);
end;

{ The descriptor has a keyboard or pointer the HID driver would drive. }
function HasInputReports(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Descriptor: PByte;
  Length: Word;
  Description: THidDescription;
begin
  Result := False;
  Length := UsbInterface^.HidReportLength;
  if (Length = 0) or (Length > MaximumReportDescriptor) then
    Exit;
  Descriptor := PByte(AllocateKernelMemory(Length));
  if Descriptor = nil then
    Exit;
  if UsbControlTransfer(Usb, StandardFromInterface, RequestGetDescriptor, Word(UsbDescriptorHidReport) shl 8,
       UsbInterface^.Number, Descriptor, Length) and ParseHidDescription(Descriptor, Length, Description) then
    Result := Description.HasKeyboard or Description.HasPointer;
  FreeKernelMemory(Descriptor);
end;

function ProbeMsiRgb(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Entry: PSteelSeriesInterface;
  Rgb: PMsiRgbLight;
  Description: TLightDescription;
begin
  Result := False;
  if not MsiRgbMachine or (UsbInterface^.Number <> 0) then
  begin
    Say(Usb, UsbInterface^.Number, 'MSI RGB quirk not applicable, using generic HID path');
    Exit;
  end;
  if HasInputReports(Usb, UsbInterface) then
  begin
    Say(Usb, UsbInterface^.Number, 'MSI RGB controller with keyboard or pointer reports: left to the HID driver');
    Exit;
  end;
  Entry := PSteelSeriesInterface(AllocateZeroedKernelMemory(SizeOf(TSteelSeriesInterface)));
  Rgb := PMsiRgbLight(AllocateZeroedKernelMemory(SizeOf(TMsiRgbLight)));
  if (Entry = nil) or (Rgb = nil) then
  begin
    if Entry <> nil then
      FreeKernelMemory(Entry);
    if Rgb <> nil then
      FreeKernelMemory(Rgb);
    Exit;
  end;
  Rgb^.Usb := Usb;
  Rgb^.Product := ProductOf(Usb);
  InitializeMutex(Rgb^.Turn);
  ZeroMemory(@Description, SizeOf(Description));
  Description.Name := MsiRgbLightName(Rgb^.Product);
  Description.MaxBrightness := MsiRgbMaxBrightness;
  Description.Brightness := 0;
  Description.Context := Rgb;
  Description.ColorCount := 3;
  Description.Colors[0] := LightColorRed;
  Description.Colors[1] := LightColorGreen;
  Description.Colors[2] := LightColorBlue;
  Description.Intensities[0] := 255;
  Description.Intensities[1] := 255;
  Description.Intensities[2] := 255;
  Description.ColorSetter := @SetMsiRgbColors;
  Rgb^.Light := RegisterLightWith(Usb^.ProbingNode, Description);
  Entry^.Role := RoleMsiRgb;
  Entry^.Light := Rgb;
  if Rgb^.Light = nil then
    { Linux goes on without RGB support (the interface stays bound). }
    Say(Usb, UsbInterface^.Number, 'Failed to register MSI RGB LEDs, continuing without RGB support')
  else
    Say(Usb, UsbInterface^.Number, Description.Name);
  UsbAddRemovalHandler(Usb, @RemoveSteelSeries, Entry);
  UsbSetInterfaceContext(Usb, Entry);
  Result := True;
end;

{ --- Arctis --------------------------------------------------------------------- }

procedure ReleaseHeadset(Headset: PArctisHeadset);
begin
  if AtomicDecrement(Headset^.References) = 0 then
    FreeKernelMemory(Headset);
end;

{ steelseries_send_output_report: a class SET_REPORT of the output
  report (usbhid_set_raw_report: report number 0 not sent). }
function SendOutputReport(Headset: PArctisHeadset; constref Request: TArctisRequest): Boolean;
var
  Raw: TRawReportRequest;
  Data: array[0..ArctisMaximumRequestBytes - 1] of Byte;
begin
  Raw := RawOutputReportRequest(Request.Data[0], Request.Length);
  CopyMemory(@Data[0], @Request.Data[Raw.Skip], Raw.Length);
  Result := UsbControlTransfer(Headset^.Usb, ClassRequestToInterface, RequestSetReport, Raw.Value,
    Headset^.Model.SyncInterface, @Data[0], Raw.Length);
end;

{ request_status: each request; the 7 2018's battery request only after
  its connection request went. }
procedure RequestStatus(Headset: PArctisHeadset);
var
  Index: LongInt;
begin
  for Index := 0 to Headset^.Model.RequestCount - 1 do
    if Headset^.Usb^.IsGone or not SendOutputReport(Headset, Headset^.Model.Requests[Index]) then
      Exit;
end;

procedure UpdateBattery(Headset: PArctisHeadset);
var
  Values: TPowerSupplyValues;
  Status: TArctisStatus;
  PreviousLevel: TPriorityLevel;
begin
  if Headset^.Battery = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Headset^.Lock);
  Status := Headset^.Status;
  ReleaseSpinLock(Headset^.Lock, PreviousLevel);
  ClearPowerSupplyValues(Values);
  CopyText(@Values.ModelName[0], ArctisModelName(@Headset^.Name[0]), SizeOf(Values.ModelName));
  CopyText(@Values.Manufacturer[0], 'SteelSeries', SizeOf(Values.Manufacturer));
  SetPowerValue(Values, PowerPresent, 1);
  SetPowerValue(Values, PowerStatus, ArctisSupplyStatus(Status));
  SetPowerValue(Values, PowerScope, PowerSupplyScopeDevice);
  SetPowerValue(Values, PowerCapacity, Status.Capacity);
  SetPowerValue(Values, PowerCapacityLevel, ArctisCapacityLevel(Status.Capacity));
  UpdatePowerSupply(Headset^.Battery, Values);
end;

{ steelseries_status_timer_work_handler, and the battery's updates
  (power_supply_changed) at passive level. }
procedure RunHeadset(Context: Pointer);
var
  Headset: PArctisHeadset;
  Timeout: QWord;
  Polls: Boolean;
  Due: Boolean;
begin
  Headset := PArctisHeadset(Context);
  Polls := Headset^.Model.AsyncInterface = 0;
  Timeout := ArctisFirstStatusMilliseconds;
  while not Headset^.Stopping do
  begin
    Due := WaitForEventWithOptions(Headset^.Wake, Timeout, False) <> WaitSignaled;
    ResetEvent(Headset^.Wake);
    if Headset^.Stopping then
      Break;
    if Due or Headset^.RequestNow then
    begin
      Headset^.RequestNow := False;
      RequestStatus(Headset);
      { Async devices push their status themselves: polled once. }
      if Polls then
        Timeout := ArctisStatusPollMilliseconds
      else
        Timeout := InfiniteTimeout;
    end;
    if Headset^.Changed then
    begin
      Headset^.Changed := False;
      UpdateBattery(Headset);
    end;
  end;
  SignalEvent(Headset^.Ended);
end;

{ steelseries_arctis_raw_event (dispatch level): the status parsed; a
  change wakes the thread, and the event interface saying the headset
  connected asks for the status at once. }
procedure TakeHeadsetReport(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Entry: PSteelSeriesInterface;
  Headset: PArctisHeadset;
  Old: TArctisStatus;
  PreviousLevel: TPriorityLevel;
  Wake: Boolean;
begin
  Entry := PSteelSeriesInterface(Context);
  Headset := Entry^.Headset;
  Wake := False;
  PreviousLevel := AcquireSpinLock(Headset^.Lock);
  if not Headset^.Removed then
  begin
    Old := Headset^.Status;
    ParseArctisStatus(Headset^.Model.Parser, Data, Length, Headset^.Status);
    if Headset^.Status.Connected <> Old.Connected then
    begin
      if Headset^.Status.Connected and (Headset^.Model.AsyncInterface <> 0) and (Entry^.Role = RoleArctisAsync) then
        Headset^.RequestNow := True;
      Wake := True;
    end;
    if (Headset^.Status.Capacity <> Old.Capacity) or (Headset^.Status.Charging <> Old.Charging) then
      Wake := True;
    if Wake then
      Headset^.Changed := True;
  end;
  ReleaseSpinLock(Headset^.Lock, PreviousLevel);
  if Wake then
    SignalEvent(Headset^.Wake);
end;

procedure WriteBatteryName(Headset: PArctisHeadset; Usb: PUsbDevice);
var
  Serial: array[0..63] of Char;
  Hex: TNumberText;
  Number: LongInt;
begin
  Headset^.BatteryName[0] := #0;
  AppendText(@Headset^.BatteryName[0], 'steelseries_headset_battery_', SizeOf(Headset^.BatteryName));
  if UsbString(Usb, Usb^.DeviceDescriptor[16], @Serial[0], SizeOf(Serial)) then
    AppendText(@Headset^.BatteryName[0], @Serial[0], SizeOf(Headset^.BatteryName))
  else
  begin
    { dev_name of the hid_device: bus 0003, vendor, product, number. }
    Number := AtomicIncrement(HeadsetNumber);
    AppendText(@Headset^.BatteryName[0], '0003:', SizeOf(Headset^.BatteryName));
    AppendText(@Headset^.BatteryName[0], FormatHexadecimal(VendorOf(Usb), 4, Hex), SizeOf(Headset^.BatteryName));
    AppendText(@Headset^.BatteryName[0], ':', SizeOf(Headset^.BatteryName));
    AppendText(@Headset^.BatteryName[0], FormatHexadecimal(ProductOf(Usb), 4, Hex), SizeOf(Headset^.BatteryName));
    AppendText(@Headset^.BatteryName[0], '.', SizeOf(Headset^.BatteryName));
    AppendText(@Headset^.BatteryName[0], FormatHexadecimal(Number, 4, Hex), SizeOf(Headset^.BatteryName));
  end;
end;

function OpenReports(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Entry: PSteelSeriesInterface): Boolean;
var
  Endpoint: TUsbEndpointInfo;
begin
  Result := FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Endpoint) and
    UsbStartInterruptIn(Usb, Endpoint.Address, Endpoint.MaximumPacket, Endpoint.Interval, @TakeHeadsetReport, Entry);
end;

function ProbeArctisSync(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; constref Model: TArctisModel): Boolean;
var
  Entry: PSteelSeriesInterface;
  Headset: PArctisHeadset;
  Description: TPowerSupplyDescription;
begin
  Result := False;
  Entry := PSteelSeriesInterface(AllocateZeroedKernelMemory(SizeOf(TSteelSeriesInterface)));
  Headset := PArctisHeadset(AllocateZeroedKernelMemory(SizeOf(TArctisHeadset)));
  if (Entry = nil) or (Headset = nil) then
  begin
    if Entry <> nil then
      FreeKernelMemory(Entry);
    if Headset <> nil then
      FreeKernelMemory(Headset);
    Exit;
  end;
  Headset^.References := 1;
  Headset^.Usb := Usb;
  Headset^.Model := Model;
  Headset^.Node := Usb^.ProbingNode;
  InitializeSpinLock(Headset^.Lock);
  InitializeEvent(Headset^.Wake, EventKindNotification, False);
  InitializeEvent(Headset^.Ended, EventKindNotification, False);
  ReadHidName(Usb, @Headset^.Name[0], SizeOf(Headset^.Name));
  StartArctisStatus(Headset^.Status);
  Entry^.Role := RoleArctisSync;
  Entry^.Headset := Headset;
  if not OpenReports(Usb, UsbInterface, Entry) then
  begin
    Say(Usb, UsbInterface^.Number, 'the headset''s interrupt IN endpoint could not be started');
    FreeKernelMemory(Entry);
    FreeKernelMemory(Headset);
    Exit;
  end;
  WriteBatteryName(Headset, Usb);
  ZeroMemory(@Description, SizeOf(Description));
  Description.Name := @Headset^.BatteryName[0];
  Description.SupplyType := PowerSupplyTypeBattery;
  Description.Context := Headset;
  Headset^.Battery := RegisterPowerSupply(Headset^.Node, Description);
  if Headset^.Battery = nil then
    Say(Usb, UsbInterface^.Number, 'Failed to register battery')
  else
  begin
    Headset^.Changed := True;
    Say(Usb, UsbInterface^.Number, @Headset^.BatteryName[0]);
  end;
  if CreateSystemThread(@RunHeadset, Headset, ThreadPriority, 'SteelSeriesHeadset', False) = nil then
  begin
    Say(Usb, UsbInterface^.Number, 'no thread for the headset''s status');
    SignalEvent(Headset^.Ended);
  end;
  UsbAddRemovalHandler(Usb, @RemoveSteelSeries, Entry);
  UsbSetInterfaceContext(Usb, Entry);
  Result := True;
end;

{ The status interface's headset (steelseries_get_sibling_sd), with a
  reference taken; nil if it has none yet. }
function SiblingHeadset(Usb: PUsbDevice; Number: Byte): PArctisHeadset;
var
  Index: LongInt;
  Node: PDeviceNode;
  Entry: PSteelSeriesInterface;
begin
  Result := nil;
  for Index := 0 to Usb^.Interfaces.InterfaceCount - 1 do
    if (Usb^.Interfaces.Interfaces[Index].Number = Number) and
       (Usb^.Interfaces.Interfaces[Index].InterfaceClass = UsbClassHid) and
       (Usb^.InterfaceDrivers[Index] <> nil) and TextIsEqual(Usb^.InterfaceDrivers[Index], DriverName) then
    begin
      Node := Usb^.InterfaceNodes[Index];
      if Node = nil then
        Exit;
      Entry := PSteelSeriesInterface(Node^.DriverContext);
      if (Entry = nil) or (Entry^.Role <> RoleArctisSync) then
        Exit;
      AtomicIncrement(Entry^.Headset^.References);
      Exit(Entry^.Headset);
    end;
end;

function ProbeArctisAsync(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; constref Model: TArctisModel): Boolean;
var
  Entry: PSteelSeriesInterface;
  Headset: PArctisHeadset;
begin
  Result := False;
  Headset := SiblingHeadset(Usb, Model.SyncInterface);
  if Headset = nil then
  begin
    { Linux defers the probe; here the interfaces come in order, so the
      status interface was not taken. }
    Say(Usb, UsbInterface^.Number, 'the headset''s status interface is not driven: event interface left alone');
    Exit;
  end;
  Entry := PSteelSeriesInterface(AllocateZeroedKernelMemory(SizeOf(TSteelSeriesInterface)));
  if Entry = nil then
  begin
    ReleaseHeadset(Headset);
    Exit;
  end;
  Entry^.Role := RoleArctisAsync;
  Entry^.Headset := Headset;
  if not OpenReports(Usb, UsbInterface, Entry) then
  begin
    Say(Usb, UsbInterface^.Number, 'the headset''s event endpoint could not be started');
    FreeKernelMemory(Entry);
    ReleaseHeadset(Headset);
    Exit;
  end;
  UsbAddRemovalHandler(Usb, @RemoveSteelSeries, Entry);
  UsbSetInterfaceContext(Usb, Entry);
  Result := True;
end;

function ProbeArctis(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Model: TArctisModel;
begin
  Result := False;
  if not FindArctisModel(ProductOf(Usb), Model) then
    Exit;
  { Non-vendor or unknown interfaces go to the HID driver. }
  if UsbInterface^.Number = Model.SyncInterface then
    Result := ProbeArctisSync(Usb, UsbInterface, Model)
  else if (Model.AsyncInterface <> 0) and (UsbInterface^.Number = Model.AsyncInterface) then
    Result := ProbeArctisAsync(Usb, UsbInterface, Model);
end;

{ --- The driver ------------------------------------------------------------------ }

function ProbeSteelSeries(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
begin
  Result := False;
  if (VendorOf(Usb) <> SteelSeriesVendorId) or (UsbInterface^.InterfaceClass <> UsbClassHid) then
    Exit;
  if IsMsiRgbProduct(ProductOf(Usb)) then
    Result := ProbeMsiRgb(Usb, UsbInterface)
  else
    Result := ProbeArctis(Usb, UsbInterface);
end;

{ The status interface's headset stops (steelseries_arctis_remove):
  removed, its thread ended, its battery unregistered. }
function StopHeadset(Headset: PArctisHeadset): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Battery: PPowerSupply;
begin
  PreviousLevel := AcquireSpinLock(Headset^.Lock);
  Headset^.Removed := True;
  Battery := Headset^.Battery;
  Headset^.Battery := nil;
  ReleaseSpinLock(Headset^.Lock, PreviousLevel);
  Headset^.Stopping := True;
  SignalEvent(Headset^.Wake);
  Result := WaitForEventWithOptions(Headset^.Ended, EndMilliseconds, False) = WaitSignaled;
  if Battery <> nil then
    UnregisterPowerSupply(Battery);
end;

function StopSteelSeries(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Entry: PSteelSeriesInterface;
begin
  Entry := PSteelSeriesInterface(Context);
  Result := True;
  case Entry^.Role of
    RoleMsiRgb:
      if Entry^.Light^.Light <> nil then
      begin
        UnregisterLight(Entry^.Light^.Light);
        Entry^.Light^.Light := nil;
      end;
    RoleArctisSync:
      Result := StopHeadset(Entry^.Headset);
  end;
end;

procedure FreeSteelSeries(Usb: PUsbDevice; Context: Pointer);
var
  Entry: PSteelSeriesInterface;
begin
  Entry := PSteelSeriesInterface(Context);
  case Entry^.Role of
    RoleMsiRgb:
      FreeKernelMemory(Entry^.Light);
    RoleArctisSync, RoleArctisAsync:
      ReleaseHeadset(Entry^.Headset);
  end;
  FreeKernelMemory(Entry);
end;

procedure RemoveSteelSeries(Usb: PUsbDevice; Context: Pointer);
begin
  StopSteelSeries(Usb, nil, Context, DeviceStopUnbind);
  FreeSteelSeries(Usb, Context);
end;


const
  Products: array[0..18] of Word = (
    SteelSeriesMsiKlc, SteelSeriesMsiAlc,
    SteelSeriesArctis1X, SteelSeriesArctis72018, SteelSeriesArctis9, SteelSeriesArctisNova5X,
    SteelSeriesArctisNova7, SteelSeriesArctisNova7X, SteelSeriesArctisNova7X2, SteelSeriesArctisNova7Diablo,
    SteelSeriesArctisNova7Wow, SteelSeriesArctisNova72026, SteelSeriesArctisNova7P2026,
    SteelSeriesArctisNova7X2026, SteelSeriesArctisNova7Diablo2026, SteelSeriesArctisNova7Gen2,
    SteelSeriesArctisNova7XGen2, SteelSeriesArctisNova7XGen22, SteelSeriesArctisNova7XGen23);

var
  Matches: array[0..High(Products) + 1] of TDeviceMatch;
  Driver: TDriverDescription;

procedure RegisterSteelSeriesDriver;
var
  Index: LongInt;
begin
  for Index := 0 to High(Products) do
    Matches[Index] := UsbDeviceInterfaceMatch(SteelSeriesVendorId, Products[Index], UsbClassHid, MatchAny, MatchAny,
      nil);
  Matches[High(Products) + 1] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @ProbeSteelSeries);
  SetUsbInterfaceDriverStop(Driver, @StopSteelSeries, @FreeSteelSeries);
end;

end.
