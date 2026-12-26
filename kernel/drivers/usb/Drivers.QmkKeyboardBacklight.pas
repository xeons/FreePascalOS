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
  The backlight of a QMK keyboard: the Framework Laptop 16's keyboard,
  numpad and macropad modules (vendor 32AC), through the VIA protocol on
  their raw HID interface (Drivers.QmkVia says the bytes).

  The driver "qmk-backlight" matches the HID interfaces of vendor 32AC
  and comes before the HID driver among equals (Io.Startup registers
  it first; a declined interface goes on to "hid"): one whose report
  descriptor is QMK's raw HID
  collection (usage page FF60h, usage 61h) with an interrupt IN and an
  interrupt OUT endpoint is taken. The protocol version is asked, then
  the brightness of the RGB matrix, the LED matrix and the backlight
  channels in turn: the first that answers is the module's light,
  registered with Io.KeyboardBacklight:
    [kbd-light] QMK keyboard 32AC:0012: VIA protocol 12, RGB matrix
    brightness 39%
  A module that answers none (no lighting) is logged and left alone.

  A request goes out on the OUT endpoint and its answer comes on the IN
  endpoint (100 ms at most); one at a time, from threads. Levels set are
  not saved in the module (no VIA save command): the system settings
  give the level again at each start. Nothing else of VIA is ever sent.
}
unit Drivers.QmkKeyboardBacklight;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UsbCore,
  Drivers.UsbDescriptors;

{ Registers the driver (before the HID driver). }
procedure RegisterQmkBacklightDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Mutex,
  Memory.KernelHeap,
  Abi.SystemCalls,
  Io.KeyboardBacklight,
  Relay.Index,
  Relay.UsbDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbInterfaces,
  Drivers.QmkVia,
  Debug.Output;

const
  QmkDriverName = 'qmk-backlight';

const
  FrameworkVendorId = $32AC;
  AnswerMilliseconds = 100;
  RequestGetDescriptor = 6;
  StandardFromInterface = $81;
  UsbDescriptorHidReport = $22;
  MaximumDescriptor = 1024;
  Channels: array[0..2] of Byte = (ViaChannelRgbMatrix, ViaChannelLedMatrix, ViaChannelBacklight);

type
  PQmkLight = ^TQmkLight;
  TQmkLight = record
    Usb: PUsbDevice;
    InAddress: Byte;
    OutAddress: Byte;
    Channel: Byte;
    Turn: TMutex;
    AnswerArrived: TEvent;
    Answer: TQmkRawReport;
    Name: array[0..47] of Char;
  end;

procedure TakeAnswer(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Light: PQmkLight;
  Index: LongWord;
begin
  Light := PQmkLight(Context);
  if Length > QmkRawReportSize then
    Length := QmkRawReportSize;
  for Index := 0 to QmkRawReportSize - 1 do
    if Index < Length then
      Light^.Answer[Index] := Data[Index]
    else
      Light^.Answer[Index] := 0;
  SignalEvent(Light^.AnswerArrived);
end;

{ Sends Request and waits for its answer (in Answer). }
function Ask(Light: PQmkLight; var Request: TQmkRawReport; out Answer: TQmkRawReport): Boolean;
begin
  AcquireMutex(Light^.Turn);
  ResetEvent(Light^.AnswerArrived);
  Result := (UsbInterruptOutTransfer(Light^.Usb, Light^.OutAddress, @Request[0], QmkRawReportSize) = UsbTransferDone) and
    (WaitForEventWithOptions(Light^.AnswerArrived, AnswerMilliseconds, False) = WaitSignaled);
  Answer := Light^.Answer;
  ReleaseMutex(Light^.Turn);
end;

function GetLight(Context: Pointer; out Percent: LongWord): Boolean;
var
  Light: PQmkLight;
  Request: TQmkRawReport;
  Answer: TQmkRawReport;
  Brightness: Byte;
begin
  Light := PQmkLight(Context);
  Percent := 0;
  BuildBrightnessQuery(Light^.Channel, Request);
  Result := Ask(Light, Request, Answer) and DecodeBrightness(Answer, Light^.Channel, Brightness);
  if Result then
    Percent := ViaBrightnessToPercent(Brightness);
end;

function SetLight(Context: Pointer; Percent: LongWord): Boolean;
var
  Light: PQmkLight;
  Request: TQmkRawReport;
  Answer: TQmkRawReport;
begin
  Light := PQmkLight(Context);
  BuildBrightnessSetting(Light^.Channel, PercentToViaBrightness(Percent), Request);
  Result := Ask(Light, Request, Answer) and not IsUnhandledAnswer(Answer);
end;

procedure ResumeLight(Usb: PUsbDevice; Context: Pointer);
begin
  { Power may have gone: the module is at its own saved level again. }
  KeyboardLightLostLevel(Context);
end;

procedure RemoveLight(Usb: PUsbDevice; Context: Pointer);
begin
  RemoveKeyboardLight(Context);
  { The record stays: a request in flight may still look at it. }
end;

{ The driver stops (docs/architecture/stop-and-start.md): the light
  leaves the backlight's list (no request is in flight after: they are
  made under its lock), the record is freed at the removal. In user
  mode the relay's (Relay.UsbDevices). }
function StopLight(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  if IsUsbRelayBinding(Context) then
    Exit(UsbRelayStop(Usb, UsbInterface, Context, Reason));
  RemoveKeyboardLight(Context);
  Result := True;
end;

procedure FreeLight(Usb: PUsbDevice; Context: Pointer);
begin
  if not IsUsbRelayBinding(Context) then
    FreeKernelMemory(Context);
end;

function IsRawHid(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Descriptor: PByte;
  Length: Word;
begin
  Result := False;
  Length := UsbInterface^.HidReportLength;
  if (Length = 0) or (Length > MaximumDescriptor) then
    Exit;
  Descriptor := PByte(AllocateKernelMemory(Length));
  if Descriptor = nil then
    Exit;
  if UsbControlTransfer(Usb, StandardFromInterface, RequestGetDescriptor, Word(UsbDescriptorHidReport) shl 8,
    UsbInterface^.Number, Descriptor, Length) then
    Result := IsQmkRawHidDescriptor(Descriptor, Length);
  FreeKernelMemory(Descriptor);
end;

procedure WriteName(Light: PQmkLight; ProductId: Word);
var
  Hex: TNumberText;
  Length: PtrUInt;
begin
  CopyText(@Light^.Name[0], 'QMK keyboard 32AC:', SizeOf(Light^.Name));
  Length := TextLength(@Light^.Name[0]);
  CopyText(@Light^.Name[Length], FormatHexadecimal(ProductId, 4, Hex), SizeOf(Light^.Name) - Length);
end;

procedure Say(Light: PQmkLight; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('kbd-light');
  DebugWrite(@Light^.Name[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ Takes the interface if it is a Framework module's raw HID interface
  with lighting; False otherwise (the HID driver goes on with it). }
function ProbeQmkRawHid(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  VendorId: Word;
  ProductId: Word;
  InEndpoint: TUsbEndpointInfo;
  OutEndpoint: TUsbEndpointInfo;
  Light: PQmkLight;
  Request: TQmkRawReport;
  Answer: TQmkRawReport;
  Version: Word;
  HasVersion: Boolean;
  Index: Integer;
  Brightness: Byte;
begin
  Result := False;
  VendorId := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  ProductId := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  if (VendorId <> FrameworkVendorId) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, InEndpoint) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, False, OutEndpoint) or
     not IsRawHid(Usb, UsbInterface) then
    Exit;
  { In user mode (driver.mode=, drivers mode) the qmk-backlight
    package drives the interface through a relay. }
  if DualModeDriverRunsInUserMode(QmkDriverName) then
    Exit(BindUsbInterfaceToRelay(Usb, UsbInterface, QmkDriverName, DriverClassKeyboardLight, True));
  Light := PQmkLight(AllocateZeroedKernelMemory(SizeOf(TQmkLight)));
  if Light = nil then
    Exit;
  Light^.Usb := Usb;
  Light^.InAddress := InEndpoint.Address;
  Light^.OutAddress := OutEndpoint.Address;
  InitializeMutex(Light^.Turn);
  InitializeEvent(Light^.AnswerArrived, EventKindNotification, False);
  WriteName(Light, ProductId);
  if not UsbOpenInterruptOut(Usb, OutEndpoint.Address, OutEndpoint.MaximumPacket, OutEndpoint.Interval) or
     not UsbStartInterruptIn(Usb, InEndpoint.Address, InEndpoint.MaximumPacket, InEndpoint.Interval, @TakeAnswer,
       Light) then
  begin
    Say(Light, 'raw HID interface, but its endpoints could not be opened: not used');
    Exit;
  end;
  { Taken from here on: its endpoints are ours. }
  Result := True;
  UsbSetInterfaceContext(Usb, Light);
  BuildProtocolVersionQuery(Request);
  HasVersion := Ask(Light, Request, Answer) and DecodeProtocolVersion(Answer, Version);
  if not HasVersion then
  begin
    Say(Light, 'raw HID interface, but it does not answer VIA: no backlight control');
    Exit;
  end;
  for Index := 0 to High(Channels) do
  begin
    BuildBrightnessQuery(Channels[Index], Request);
    if Ask(Light, Request, Answer) and DecodeBrightness(Answer, Channels[Index], Brightness) then
    begin
      Light^.Channel := Channels[Index];
      DebugBeginMessage;
      DebugWriteTag('kbd-light');
      DebugWrite(@Light^.Name[0]);
      DebugWrite(': VIA protocol ');
      DebugWriteDecimal(Version);
      DebugWrite(', ');
      DebugWrite(ViaChannelName(Light^.Channel));
      DebugWrite(' brightness ');
      DebugWriteDecimal(ViaBrightnessToPercent(Brightness));
      DebugWriteLine('%');
      DebugEndMessage;
      UsbAddResumeHandler(Usb, @ResumeLight, Light);
      UsbAddRemovalHandler(Usb, @RemoveLight, Light);
      RegisterKeyboardLight(@Light^.Name[0], @SetLight, @GetLight, Light, ViaBrightnessToPercent(Brightness));
      Exit;
    end;
  end;
  Say(Light, 'VIA answers, but no lighting channel does (a module without lights)');
end;

var
  QmkMatches: array[0..1] of TDeviceMatch;
  QmkDriver: TDriverDescription;

procedure RegisterQmkBacklightDriver;
begin
  QmkMatches[0] := UsbVendorInterfaceMatch(FrameworkVendorId, UsbClassHid, MatchAny, MatchAny, nil);
  QmkMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(QmkDriver, QmkDriverName, @QmkMatches[0], @ProbeQmkRawHid);
  SetUsbInterfaceDriverStop(QmkDriver, @StopLight, @FreeLight);
  { Dual mode: its user-mode build is the qmk-backlight package, run by
    default. }
  RegisterDualModeDriver(QmkDriverName, DriverClassKeyboardLight, True);
end;

end.
