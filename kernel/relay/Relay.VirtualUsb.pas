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
  Virtual USB interfaces for the tests of the user-mode USB drivers
  (driver.test=usb-virtual; make usb-user-mode-driver-test): QEMU has
  no QMK keyboard and no Xbox pad, so these stand in for them behind a
  TRelayUsbBackend, bound to relays running the real packages
  (qmk-backlight, gamepad-vendor) exactly as Relay.UsbDevices binds a
  real interface. Everything else (the bus ring, the policy, the class
  parts, the recovery) is what a real device gets.

    - A Framework 16 keyboard module's raw HID interface (32AC:0012,
      interface 1, 03/00/00, endpoints 83h interrupt IN and 04h
      interrupt OUT, 32 bytes): its report descriptor is QMK's raw HID
      collection, and it answers VIA as QMK does (protocol version 12,
      the RGB matrix channel's brightness, which it keeps; anything else
      FFh, id_unhandled). Set values are counted.
    - An Xbox 360 pad (045E:028E, FFh/5Dh/01h, endpoints 81h interrupt
      IN and 02h interrupt OUT, 32 bytes): once its reports are started
      it sends one every ReportMilliseconds, button A held every other
      one and the left stick swinging, as a pad being played. Rumble and
      LED messages are counted.

  Their reports come from a kernel thread at passive level (a real
  controller's come at dispatch level): the bus ring takes them the
  same way.
}
unit Relay.VirtualUsb;

{$mode objfpc}
{$pointermath on}

interface

{ Makes the virtual devices and their relays when driver.test names
  usb-virtual. }
procedure StartVirtualUsbDevicesIfAsked;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Scheduler,
  Processes.Thread,
  Relay.Types,
  Relay.Devices,
  Relay.Index,
  Drivers.QmkVia,
  Relay.VirtualCamera,
  Relay.VirtualPrinter,
  Relay.VirtualFingerprint,
  Debug.Output;

const
  ReportMilliseconds = 20;
  KeyboardProduct = $0012;
  ProtocolVersion = 12;
  RawDescriptor: array[0..33] of Byte = (
    $06, $60, $FF, { usage page FF60h }
    $09, $61,      { usage 61h }
    $A1, $01,      { application collection }
    $09, $62, $15, $00, $26, $FF, $00, $95, $20, $75, $08, $81, $02, { input: 32 bytes }
    $09, $63, $15, $00, $26, $FF, $00, $95, $20, $75, $08, $91, $02, { output: 32 bytes }
    $C0);

type
  TVirtualKind = (VirtualKeyboard, VirtualPad);

  PVirtualDevice = ^TVirtualDevice;
  TVirtualDevice = record
    Kind: TVirtualKind;
    Handler: TRelayReportHandler;
    HandlerContext: Pointer;
    InEndpoint: Byte;
    OutEndpoint: Byte;
    Brightness: Byte;
    SetsTaken: LongWord;
    MessagesTaken: LongWord;
    ReportCount: LongWord;
  end;

var
  Keyboard: TVirtualDevice;
  Pad: TVirtualDevice;

procedure Describe(Context: Pointer; var Description: TAbiGrantUsbDescription);
var
  Device: PVirtualDevice;
begin
  Device := PVirtualDevice(Context);
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  Description.Speed := 2;
  Description.EndpointCount := 2;
  Description.Endpoints[0].Address := Device^.InEndpoint;
  Description.Endpoints[0].Attributes := 3;
  Description.Endpoints[0].MaximumPacket := 32;
  Description.Endpoints[0].Interval := 1;
  Description.Endpoints[1].Address := Device^.OutEndpoint;
  Description.Endpoints[1].Attributes := 3;
  Description.Endpoints[1].MaximumPacket := 32;
  Description.Endpoints[1].Interval := 1;
  if Device^.Kind = VirtualKeyboard then
  begin
    Description.Vendor := $32AC;
    Description.Product := KeyboardProduct;
    Description.Release := $0100;
    Description.InterfaceNumber := 1;
    Description.InterfaceClass := 3;
    Description.HidReportLength := SizeOf(RawDescriptor);
    Description.Location[0] := 'v';
    Description.Location[1] := '1';
  end
  else
  begin
    Description.Vendor := $045E;
    Description.Product := $028E;
    Description.Release := $0114;
    Description.DeviceClass := $FF;
    Description.DeviceSubclass := $FF;
    Description.DeviceProtocol := $FF;
    Description.InterfaceClass := $FF;
    Description.InterfaceSubclass := $5D;
    Description.InterfaceProtocol := $01;
    Description.Location[0] := 'v';
    Description.Location[1] := '2';
  end;
end;

function Control(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
var
  Device: PVirtualDevice;
  Length: LongWord;
begin
  Device := PVirtualDevice(Context);
  Moved := 0;
  Length := Word(Setup shr 48);
  { GET_DESCRIPTOR (report) from the interface. }
  if (Device^.Kind = VirtualKeyboard) and (Byte(Setup) = $81) and (Byte(Setup shr 8) = 6) and
     (Word(Setup shr 16) = $2200) then
  begin
    if Length > SizeOf(RawDescriptor) then
      Length := SizeOf(RawDescriptor);
    CopyMemory(Buffer, @RawDescriptor[0], Length);
    Moved := Length;
    Exit(ErrorNone);
  end;
  Result := ErrorBusy;
end;

procedure SendReport(Device: PVirtualDevice; Data: PByte; Length: LongWord);
begin
  if Assigned(Device^.Handler) then
    Device^.Handler(Device^.HandlerContext, Device^.InEndpoint, Data, Length);
end;

{ QMK's answer to a VIA command: the same 32 bytes, the answer over
  them. }
procedure AnswerVia(Device: PVirtualDevice; Data: PByte; Length: LongWord);
var
  Answer: TQmkRawReport;
begin
  FillMemory(@Answer[0], SizeOf(Answer), 0);
  if Length > SizeOf(Answer) then
    Length := SizeOf(Answer);
  CopyMemory(@Answer[0], Data, Length);
  case Answer[0] of
    ViaGetProtocolVersion:
      begin
        Answer[1] := 0;
        Answer[2] := ProtocolVersion;
      end;
    ViaCustomGetValue:
      if (Answer[1] = ViaChannelRgbMatrix) and (Answer[2] = ViaValueBrightness) then
        Answer[3] := Device^.Brightness
      else
        Answer[0] := ViaUnhandled;
    ViaCustomSetValue:
      if (Answer[1] = ViaChannelRgbMatrix) and (Answer[2] = ViaValueBrightness) then
      begin
        Device^.Brightness := Answer[3];
        Inc(Device^.SetsTaken);
      end
      else
        Answer[0] := ViaUnhandled;
  else
    Answer[0] := ViaUnhandled;
  end;
  SendReport(Device, @Answer[0], SizeOf(Answer));
end;

function InterruptOut(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord): LongInt;
var
  Device: PVirtualDevice;
begin
  Device := PVirtualDevice(Context);
  if Endpoint <> Device^.OutEndpoint then
    Exit(ErrorInvalidArgument);
  if Device^.Kind = VirtualKeyboard then
    AnswerVia(Device, Buffer, Length)
  else
    Inc(Device^.MessagesTaken);
  Result := ErrorNone;
end;

function Bulk(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord; out Moved: LongWord): LongInt;
begin
  Moved := 0;
  Result := ErrorUnsupported;
end;

function ClearHalt(Context: Pointer; Endpoint: Byte): LongInt;
begin
  Result := ErrorNone;
end;

function StartReports(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
var
  Device: PVirtualDevice;
begin
  Device := PVirtualDevice(Context);
  if Endpoint <> Device^.InEndpoint then
    Exit(ErrorInvalidArgument);
  Device^.HandlerContext := HandlerContext;
  Device^.Handler := Handler;
  Result := ErrorNone;
end;

function IsGone(Context: Pointer): Boolean;
begin
  Result := False;
end;

{ The pad's reports, as an Xbox 360 pad's 20-byte input report. }
procedure PadThread(Context: Pointer);
var
  Report: array[0..19] of Byte;
  Event: TEvent;
  Stick: SmallInt;
begin
  InitializeEvent(Event, EventKindSynchronization, False);
  repeat
    WaitForEventWithOptions(Event, ReportMilliseconds, False);
    if not Assigned(Pad.Handler) then
      Continue;
    Inc(Pad.ReportCount);
    FillMemory(@Report[0], SizeOf(Report), 0);
    Report[0] := 0;
    Report[1] := SizeOf(Report);
    if (Pad.ReportCount and 1) <> 0 then
      Report[3] := $10;
    Stick := SmallInt((Pad.ReportCount mod 64) * 1000 - 32000);
    Report[6] := Byte(Stick);
    Report[7] := Byte(Word(Stick) shr 8);
    SendReport(@Pad, @Report[0], SizeOf(Report));
  until False;
end;

procedure Bind(var Device: TVirtualDevice; Kind: TVirtualKind; DriverName, Identifier: PChar; ClassKind: LongWord);
var
  Setup: TRelaySetup;
begin
  FillMemory(@Device, SizeOf(Device), 0);
  Device.Kind := Kind;
  if Kind = VirtualKeyboard then
  begin
    Device.InEndpoint := $83;
    Device.OutEndpoint := $04;
    Device.Brightness := 128;
  end
  else
  begin
    Device.InEndpoint := $81;
    Device.OutEndpoint := $02;
  end;
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  Setup.Identifier := Identifier;
  Setup.BusKind := DriverBusUsbInterface;
  Setup.ClassKind := ClassKind;
  Setup.DualMode := True;
  Setup.WaitForDriver := not DriverIsInstalled(DriverName);
  Setup.Usb.Context := @Device;
  Setup.Usb.Describe := @Describe;
  Setup.Usb.Control := @Control;
  Setup.Usb.InterruptOut := @InterruptOut;
  Setup.Usb.Bulk := @Bulk;
  Setup.Usb.ClearHalt := @ClearHalt;
  Setup.Usb.StartReports := @StartReports;
  Setup.Usb.IsGone := @IsGone;
  if CreateRelayFromSetup(Setup) = nil then
    DebugWriteLine('[relay] a virtual USB device''s relay could not be made');
end;

procedure StartVirtualUsbDevicesIfAsked;
begin
  StartVirtualPrinterIfAsked;
  StartVirtualFingerprintIfAsked;
  if not DriverTestOptionHas('usb-virtual') then
    Exit;
  Bind(Keyboard, VirtualKeyboard, 'qmk-backlight', 'usb:virtual-qmk-keyboard', DriverClassKeyboardLight);
  Bind(Pad, VirtualPad, 'gamepad-vendor', 'usb:virtual-xbox360-pad', DriverClassGamepad);
  CreateSystemThread(@PadThread, nil, 12, 'VirtualPad', False);
  StartVirtualCameraIfAsked;
end;

end.
