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
  USB game controllers: the class driver that takes their interfaces
  and carries their reports and messages (the protocols themselves are
  in kernel/drivers/gamepads).

  It is two drivers. gamepad-vendor has xpad's table (vendor and
  interface class for the Xbox pads) and Sony's pads by vendor and
  product (HID interfaces), and is dual mode: in user mode (the default;
  driver.mode=gamepad-vendor:kernel or drivers mode for the kernel's)
  its probe binds the interface to a relay running the gamepad-vendor
  package (Relay.UsbDevices), which speaks the same protocols with the
  same units. gamepad has every HID interface, kernel mode only (generic
  HID controllers). Registered before the HID driver, they are tried
  first among equals, and take:

  - Xbox 360 pads (FFh/5Dh/01h) and an Xbox 360 Wireless Receiver's
    four pad links (FFh/5Dh/81h; the headset links, 82h, are left);
  - Xbox One and Xbox Series pads (FFh/47h/D0h), interface 0 only (the
    others are the headset's audio);
  - Sony's pads by vendor and product (HID interfaces);
  - any other HID interface whose report descriptor has a joystick, game
    pad or multi-axis controller application collection. A HID interface
    with none (a keyboard, a mouse) is left to the HID driver.

  Each interface needs an interrupt IN endpoint, read over and over
  (each report to Drivers.GamepadHosts at dispatch level), and may have
  an interrupt OUT endpoint, which is opened: Xbox pads take every
  message there; HID pads take their output reports there when they
  have one (as on other systems), and as SET_REPORT requests otherwise.
  Feature reports always go as SET_REPORT and GET_REPORT requests.
}
unit Drivers.UsbGamepads;

{$mode objfpc}
{$pointermath on}

interface

{ Registers the interface driver with the device manager (before the
  HID driver, so game pads are not taken for pointers). }
procedure RegisterUsbGamepadDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols,
  Drivers.GamepadHosts,
  Drivers.PlayStationReports,
  Runtime.Text,
  Relay.Index,
  Relay.UsbDevices,
  Io.Lights,
  Drivers.SteelSeriesWheel,
  Debug.Output;

const
  VendorDriverName = 'gamepad-vendor';
  UsbSubclassNoBootInterface = 0;

const
  RequestGetDescriptor = 6;
  StandardFromInterface = $81;
  ClassRequestToInterface = $21;
  ClassRequestFromInterface = $A1;
  RequestGetReport = $01;
  RequestSetReport = $09;
  ReportTypeOutput = 2;
  ReportTypeFeature = 3;
  MaximumReportDescriptor = 4096;

type
  PUsbGamepad = ^TUsbGamepad;

  { One of an SRW-S1 wheel's lights (the light class's context). }
  PWheelLight = ^TWheelLight;
  TWheelLight = record
    Pad: PUsbGamepad;
    Index: LongInt;
    Light: PLight;
    Name: array[0..95] of Char;
  end;

  TUsbGamepad = record
    Host: TGamepadHost;
    Usb: PUsbDevice;
    InterfaceNumber: Byte;
    { The interrupt OUT endpoint, 0 if none. }
    OutAddress: Byte;
    { An SRW-S1 wheel's lights (steelseries_srws1_data): their state and
      each light, the last "all". }
    IsSrws1: Boolean;
    WheelState: Word;
    WheelLights: array[0..Srws1LightCount] of TWheelLight;
  end;

{ --- Sending (the Gamepads thread, passive level) ---------------------------------- }

function SendOnInterruptOut(Pad: PUsbGamepad; const Message: TGamepadMessage): Boolean;
begin
  Result := (Pad^.OutAddress <> 0) and
    (UsbInterruptOutTransfer(Pad^.Usb, Pad^.OutAddress, @Message.Data[0], Message.Length) = UsbTransferDone);
end;

function SendReportRequest(Pad: PUsbGamepad; const Message: TGamepadMessage; ReportType: Word): Boolean;
var
  Data: array[0..MaximumGamepadMessageBytes - 1] of Byte;
begin
  CopyMemory(@Data[0], @Message.Data[0], Message.Length);
  Result := UsbControlTransfer(Pad^.Usb, ClassRequestToInterface, RequestSetReport,
    (ReportType shl 8) or Message.ReportId, Pad^.InterfaceNumber, @Data[0], Message.Length);
end;

function AskForFeatureReport(Pad: PUsbGamepad; const Message: TGamepadMessage): Boolean;
var
  Answer: array[0..MaximumGamepadMessageBytes - 1] of Byte;
begin
  Result := UsbControlTransfer(Pad^.Usb, ClassRequestFromInterface, RequestGetReport,
    (ReportTypeFeature shl 8) or Message.ReportId, Pad^.InterfaceNumber, @Answer[0], Message.Length);
end;

function SendUsbMessage(Host: PGamepadHost; const Message: TGamepadMessage): Boolean;
var
  Pad: PUsbGamepad;
begin
  Pad := PUsbGamepad(Host^.Transport);
  if Pad^.Usb^.IsGone then
    Exit(False);
  case Message.Transport of
    GamepadSendInterrupt:
      Result := SendOnInterruptOut(Pad, Message);
    GamepadSendOutputReport:
      if Pad^.OutAddress <> 0 then
        Result := SendOnInterruptOut(Pad, Message)
      else
        Result := SendReportRequest(Pad, Message, ReportTypeOutput);
    GamepadSendFeatureReport:
      Result := SendReportRequest(Pad, Message, ReportTypeFeature);
    GamepadGetFeatureReport:
      Result := AskForFeatureReport(Pad, Message);
  else
    Result := False;
  end;
end;

{ --- Reports, removal, resume ---------------------------------------------------- }

procedure HandleReport(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
begin
  TakeHostReport(@PUsbGamepad(Context)^.Host, Data, Length);
end;

{ Unplugged: the host stops and gives up its place, then the record is
  freed (its reports stopped with the device's slot). }
procedure UnregisterWheelLights(Pad: PUsbGamepad); forward;

procedure RemoveUsbGamepad(Usb: PUsbDevice; Context: Pointer);
begin
  UnregisterWheelLights(PUsbGamepad(Context));
  StopGamepadHost(@PUsbGamepad(Context)^.Host);
  UnregisterGamepadHost(@PUsbGamepad(Context)^.Host);
  FreeKernelMemory(Context);
end;

{ The driver stops (docs/architecture/stop-and-start.md): as an unplug,
  the record kept for the removal; a pad in user mode is its relay's
  (Relay.UsbDevices). The game controller's place goes: the next start
  registers it again. }
function StopUsbGamepad(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  if IsUsbRelayBinding(Context) then
    Exit(UsbRelayStop(Usb, UsbInterface, Context, Reason));
  UnregisterWheelLights(PUsbGamepad(Context));
  StopGamepadHost(@PUsbGamepad(Context)^.Host);
  UnregisterGamepadHost(@PUsbGamepad(Context)^.Host);
  Result := True;
end;

procedure FreeUsbGamepad(Usb: PUsbDevice; Context: Pointer);
begin
  if not IsUsbRelayBinding(Context) then
    FreeKernelMemory(Context);
end;

procedure ResumeUsbGamepad(Usb: PUsbDevice; Context: Pointer);
begin
  RestartGamepadHost(@PUsbGamepad(Context)^.Host);
end;

{ --- Taking an interface ----------------------------------------------------------- }

function ReadReportDescriptor(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; out Length: Word): PByte;
begin
  Result := nil;
  Length := UsbInterface^.HidReportLength;
  if (Length = 0) or (Length > MaximumReportDescriptor) then
    Exit;
  Result := PByte(AllocateKernelMemory(Length));
  if Result = nil then
    Exit;
  if not UsbControlTransfer(Usb, StandardFromInterface, RequestGetDescriptor, Word(UsbDescriptorHidReport) shl 8,
       UsbInterface^.Number, Result, Length) then
  begin
    FreeKernelMemory(Result);
    Result := nil;
  end;
end;

procedure WriteTaken(Usb: PUsbDevice; Number: Byte; const Device: TGamepadDevice; HasOut: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': interface ');
  DebugWriteDecimal(Number);
  DebugWrite(': game controller, ');
  DebugWrite(@Device.Name[0]);
  if not HasOut then
    DebugWrite(', no interrupt OUT endpoint');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteFixup(Usb: PUsbDevice; Number: Byte);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': interface ');
  DebugWriteDecimal(Number);
  DebugWriteLine(': Fixing up Steelseries SRW-S1 report descriptor');
  DebugEndMessage;
end;

{ --- The SRW-S1 wheel's lights (hid-steelseries.c) ----------------------------- }

{ steelseries_srws1_set_leds: its output report (on the interrupt OUT
  endpoint if it has one, else as SET_REPORT: hid_hw_request). }
function SendWheelLights(Pad: PUsbGamepad): Boolean;
var
  Report: TSrws1OutputReport;
  Message: TGamepadMessage;
begin
  BuildSrws1LightsReport(Pad^.WheelState, Report);
  ZeroMemory(@Message, SizeOf(Message));
  Message.Transport := GamepadSendOutputReport;
  Message.ReportId := 0;
  Message.Length := Srws1OutputReportLength;
  CopyMemory(@Message.Data[0], @Report[0], Srws1OutputReportLength);
  Result := SendUsbMessage(@Pad^.Host, Message);
end;

function SetWheelLight(Context: Pointer; Brightness: LongWord): Boolean;
var
  Entry: PWheelLight;
begin
  Entry := PWheelLight(Context);
  Result := True;
  if SetSrws1Light(Entry^.Pad^.WheelState, Entry^.Index, Brightness <> 0) then
    Result := SendWheelLights(Entry^.Pad);
end;

{ steelseries_srws1_probe's lights: all off, then "all" and each one
  (max brightness 1) named by the wheel's serial number. }
procedure RegisterWheelLights(Pad: PUsbGamepad);
var
  Serial: array[0..63] of Char;
  Index: LongInt;
  Order: LongInt;
begin
  Pad^.IsSrws1 := True;
  Pad^.WheelState := 0;
  SendWheelLights(Pad);
  UsbString(Pad^.Usb, Pad^.Usb^.DeviceDescriptor[16], @Serial[0], SizeOf(Serial));
  { "all" first, then each (as Linux registers them). }
  for Order := 0 to Srws1LightCount do
  begin
    Index := (Order + Srws1LightCount) mod (Srws1LightCount + 1);
    Pad^.WheelLights[Index].Pad := Pad;
    Pad^.WheelLights[Index].Index := Index;
    Srws1LightName(@Serial[0], Index, @Pad^.WheelLights[Index].Name[0], SizeOf(Pad^.WheelLights[Index].Name));
    Pad^.WheelLights[Index].Light := RegisterLight(Pad^.Usb^.ProbingNode, @Pad^.WheelLights[Index].Name[0], 1, 0,
      nil, @SetWheelLight, @Pad^.WheelLights[Index]);
    if Pad^.WheelLights[Index].Light = nil then
    begin
      { Linux lets the driver go on without its lights. }
      DebugWriteLine('[usb] failed to register an SRW-S1 light');
      Break;
    end;
  end;
end;

procedure UnregisterWheelLights(Pad: PUsbGamepad);
var
  Index: LongInt;
begin
  if not Pad^.IsSrws1 then
    Exit;
  for Index := 0 to Srws1LightCount do
    if Pad^.WheelLights[Index].Light <> nil then
    begin
      UnregisterLight(Pad^.WheelLights[Index].Light);
      Pad^.WheelLights[Index].Light := nil;
    end;
end;

{ Sets up the device's protocol (reading a HID interface's report
  descriptor); False if the interface is no game controller. }
function PrepareDevice(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Protocol: Word;
  out Device: TGamepadDevice): Boolean;
var
  Vendor: Word;
  Product: Word;
  Version: Word;
  Descriptor: PByte;
  DescriptorLength: Word;
begin
  Vendor := Word(Usb^.DeviceDescriptor[8]) or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Product := Word(Usb^.DeviceDescriptor[10]) or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Version := Word(Usb^.DeviceDescriptor[12]) or (Word(Usb^.DeviceDescriptor[13]) shl 8);
  Descriptor := nil;
  DescriptorLength := 0;
  if Protocol = GamepadProtocolHid then
  begin
    Descriptor := ReadReportDescriptor(Usb, UsbInterface, DescriptorLength);
    if Descriptor = nil then
      Exit(False);
  end;
  { steelseries_srws1_report_fixup: the wheel's dials as Generic
    Desktop axes. }
  if (Vendor = Srws1VendorId) and (Product = Srws1ProductId) and
     Srws1DescriptorNeedsFixup(Descriptor, DescriptorLength) then
  begin
    WriteFixup(Usb, UsbInterface^.Number);
    Result := StartGamepadDevice(Device, Protocol, GamepadBusUsb, Vendor, Product, Version, nil,
      Srws1FixedDescriptor, Srws1FixedDescriptorLength);
    FreeKernelMemory(Descriptor);
    Exit;
  end;
  Result := StartGamepadDevice(Device, Protocol, GamepadBusUsb, Vendor, Product, Version, nil, Descriptor,
    DescriptorLength);
  if Descriptor <> nil then
    FreeKernelMemory(Descriptor);
end;

function IsVendorDriver(Usb: PUsbDevice): Boolean;
begin
  Result := (Usb^.ProbingDriver <> nil) and TextIsEqual(Usb^.ProbingDriver, VendorDriverName);
end;

function ProbeUsbGamepad(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Protocol: Word;
  InEndpoint: TUsbEndpointInfo;
  OutEndpoint: TUsbEndpointInfo;
  Device: TGamepadDevice;
  Pad: PUsbGamepad;
  Vendor: Word;
  Product: Word;
begin
  Result := False;
  Vendor := Word(Usb^.DeviceDescriptor[8]) or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Product := Word(Usb^.DeviceDescriptor[10]) or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Protocol := GamepadProtocolForInterface(UsbInterface^.InterfaceClass, UsbInterface^.Subclass,
    UsbInterface^.Protocol, Vendor, Product);
  if Protocol = 0 then
    Exit;
  if (Protocol = GamepadProtocolXboxOne) and (UsbInterface^.Number <> 0) then
    Exit;
  if not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, InEndpoint) then
    Exit;
  { gamepad-vendor's pads in user mode: the package drives them. }
  if IsVendorDriver(Usb) and (Protocol <> GamepadProtocolHid) and
     DualModeDriverRunsInUserMode(VendorDriverName) then
    Exit(BindUsbInterfaceToRelay(Usb, UsbInterface, VendorDriverName, DriverClassGamepad, True));
  if not PrepareDevice(Usb, UsbInterface, Protocol, Device) then
    Exit;
  Pad := PUsbGamepad(AllocateZeroedKernelMemory(SizeOf(TUsbGamepad)));
  if Pad = nil then
    Exit;
  Pad^.Usb := Usb;
  Pad^.InterfaceNumber := UsbInterface^.Number;
  if FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, False, OutEndpoint) and
     UsbOpenInterruptOut(Usb, OutEndpoint.Address, OutEndpoint.MaximumPacket, OutEndpoint.Interval) then
    Pad^.OutAddress := OutEndpoint.Address;
  if not StartGamepadHost(@Pad^.Host, Device, @SendUsbMessage, Pad) then
  begin
    { No room for another controller: the interface is left (the pad's
      memory too: its endpoint may have been opened). }
    DebugWriteLine('[usb] too many game controllers');
    Exit;
  end;
  Result := True;
  WriteTaken(Usb, UsbInterface^.Number, Device, Pad^.OutAddress <> 0);
  UsbAddResumeHandler(Usb, @ResumeUsbGamepad, Pad);
  UsbAddRemovalHandler(Usb, @RemoveUsbGamepad, Pad);
  UsbSetInterfaceContext(Usb, Pad);
  if not UsbStartInterruptIn(Usb, InEndpoint.Address, InEndpoint.MaximumPacket, InEndpoint.Interval, @HandleReport,
       Pad) then
    DebugWriteLine('[usb] a game controller''s interrupt IN endpoint could not be started');
  if (Vendor = Srws1VendorId) and (Product = Srws1ProductId) and (Protocol = GamepadProtocolHid) then
    RegisterWheelLights(Pad);
end;

const
  { xpad's vendors of Xbox 360 style pads (XPAD_XBOX360_VENDOR) and of
    Xbox One style pads (XPAD_XBOXONE_VENDOR), Linux 6.18: the devices'
    own class is vendor specific, so their interfaces match only with
    the vendor named (Io.UsbMatching). }
  Xbox360Vendors: array[0..50] of Word = (
    $0079, $0351, $03EB, $03F0, $044F, $045E, $046D, $0502, $056E, $06A3, $0738, $07FF, $0B05, $0C12, $0DB0,
    $0E6F, $0F0D, $1038, $11C9, $11FF, $1209, $12AB, $1430, $146B, $1532, $15E4, $162E, $1689, $16D0, $17EF,
    $1949, $1A86, $1BAD, $1EE9, $20BC, $20D6, $2345, $24C6, $2563, $260D, $2993, $2C22, $2DC8, $2F24, $31E3,
    $3285, $3507, $3537, $3651, $37D7, $413D);
  XboxOneVendors: array[0..17] of Word = (
    $03F0, $044F, $045E, $0738, $0B05, $0E6F, $0F0D, $10F5, $1532, $20D6, $24C6, $294B, $2DC8, $2E24, $2E95,
    $3285, $3537, $366C);

  SonyProducts: array[0..5] of Word = (
    ProductDualShock3, ProductDualShock4, ProductDualShock4Second, ProductDualShock4Adapter, ProductDualSense,
    ProductDualSenseEdge);

var
  VendorMatches: array[0..High(Xbox360Vendors) * 2 + High(XboxOneVendors) + High(SonyProducts) + 4] of TDeviceMatch;
  VendorDriver: TDriverDescription;
  GamepadMatches: array[0..1] of TDeviceMatch;
  GamepadDriver: TDriverDescription;

{ gamepad-vendor: xpad's table (both Xbox 360 protocols a vendor, the
  Xbox One protocol) and Sony's pads (hid-sony, hid-playstation); then
  gamepad: every HID interface (hid-generic's game pads: the probe reads
  the report descriptor and leaves what is no game controller to the
  HID driver). }
procedure RegisterUsbGamepadDriver;
var
  Count: Integer;
  Index: Integer;
begin
  InitializeGamepadHosts;
  Count := 0;
  for Index := 0 to High(Xbox360Vendors) do
  begin
    VendorMatches[Count] := UsbVendorInterfaceMatch(Xbox360Vendors[Index], UsbClassVendorSpecific,
      UsbSubclassXbox360, UsbProtocolXbox360Wired, nil);
    VendorMatches[Count + 1] := UsbVendorInterfaceMatch(Xbox360Vendors[Index], UsbClassVendorSpecific,
      UsbSubclassXbox360, UsbProtocolXbox360Wireless, nil);
    Inc(Count, 2);
  end;
  for Index := 0 to High(XboxOneVendors) do
  begin
    VendorMatches[Count] := UsbVendorInterfaceMatch(XboxOneVendors[Index], UsbClassVendorSpecific,
      UsbSubclassXboxOne, UsbProtocolXboxOne, nil);
    Inc(Count);
  end;
  for Index := 0 to High(SonyProducts) do
  begin
    VendorMatches[Count] := UsbDeviceInterfaceMatch(VendorSony, SonyProducts[Index], UsbClassHid, MatchAny,
      MatchAny, nil);
    Inc(Count);
  end;
  VendorMatches[Count] := EndOfMatches;
  RegisterUsbInterfaceDriver(VendorDriver, VendorDriverName, @VendorMatches[0], @ProbeUsbGamepad);
  SetUsbInterfaceDriverStop(VendorDriver, @StopUsbGamepad, @FreeUsbGamepad);
  RegisterDualModeDriver(VendorDriverName, DriverClassGamepad, True);
  { A HID game pad: a HID interface that is no boot keyboard or mouse
    (subclass 0; a boot interface is subclass 1, and no boot protocol
    is a game pad's). The probe reads its report descriptor and
    declines what is no controller, which the HID driver then takes. }
  GamepadMatches[0] := UsbInterfaceClassMatch(UsbClassHid, UsbSubclassNoBootInterface, MatchAny, nil);
  GamepadMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(GamepadDriver, 'gamepad', @GamepadMatches[0], @ProbeUsbGamepad);
  SetUsbInterfaceDriverStop(GamepadDriver, @StopUsbGamepad, @FreeUsbGamepad);
end;

end.
