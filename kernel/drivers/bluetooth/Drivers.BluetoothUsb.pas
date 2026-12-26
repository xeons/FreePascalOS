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
  Bluetooth controllers on USB (the Bluetooth Core specification's USB
  transport, volume 4 part B): interface 0 of class E0h/01h/01h has an
  interrupt IN endpoint for HCI events, and a bulk IN and a bulk OUT
  endpoint for ACL data; interface 1's isochronous endpoints carry SCO
  audio (Drivers.BluetoothUsbSco: btusb's alternate settings).

  HCI commands go in class requests to the device (bmRequestType 20h,
  bRequest 0); ACL packets on the bulk OUT endpoint. What comes in is a
  byte stream on each endpoint that Drivers.BluetoothUsbFrames cuts
  into packets, queued for the controller's thread.

  Intel's bootloader (Intel controllers before their firmware is
  loaded) differs: Secure Send commands (FC09h) go on the bulk OUT
  endpoint, the answers come on the bulk IN endpoint as events, and
  Intel Reset (FC01h) is answered by the transport itself (a Command
  Complete queued as it is sent), as btusb does.

  Which devices are driven, as btusb's tables say
  (IntelBluetooth.Rules): those of the Bluetooth class (the device's or
  the interface's), with the Intel ids and their quirk flags taken to
  IntelBluetooth.Setup; any other Intel device with a Bluetooth
  interface is left alone. btusb's Qualcomm ROME ids (BTUSB_QCA_ROME:
  QCA6174 and QCA9377 cards, e.g. 04CA:3015) get the rampatch and NVM
  download of QualcommBluetooth.Setup.

  A command not answered in time has the controller reset (hdev->reset
  of btusb's Intel devices): the platform's ACPI reset method if the
  setup set one, otherwise a reset of the USB device, after which the
  whole setup runs again.

  The driver stops (docs/architecture/stop-and-start.md) as the device
  goes: the transport sends nothing more, the controller's thread ends
  (its connections dropped) and is waited for; the controller record is
  taken again by the next start (CreateBluetoothController).

  The log says what was found:

    [bluetooth] Port 1-5: Intel AX210 (8087:0032), events 81, ACL 82/02
}
unit Drivers.BluetoothUsb;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterUsbBluetoothDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.LedgerOwners,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.BluetoothUsbFrames,
  Drivers.BluetoothUsbSco,
  Bluetooth.Packets,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Thread,
  IntelBluetooth.Rules,
  IntelBluetooth.Setup,
  QualcommBluetooth.Rules,
  QualcommBluetooth.Setup,
  Debug.Output;

const
  ClassWireless = $E0;
  SubclassRadioFrequency = $01;
  ProtocolBluetooth = $01;
  RequestToDevice = $20;
  SecureSendOpcode = $FC09;
  IntelResetOpcode = $FC01;
  { HCI_MAX_FRAME_SIZE. }
  BulkReadLength = 1028;
  { How long a stop waits for the controller's thread to end: every
    wait of the thread ends on Gone (its command and setup waits, the
    firmware file's), and the transport sends nothing once stopped, so
    it ends at once unless it is inside an ACPI reset method or a
    firmware load answering within its second. }
  ThreadEndMilliseconds = 8000;

type
  PUsbBluetooth = ^TUsbBluetooth;
  TUsbBluetooth = record
    Usb: PUsbDevice;
    Controller: PBluetoothController;
    EventsAddress: Byte;
    EventsPacket: Word;
    EventsInterval: Byte;
    AclInAddress: Byte;
    AclInPacket: Word;
    AclOutAddress: Byte;
    InterfaceNumber: Byte;
    { Intel's bootloader: bulk IN carries events. }
    Bootloader: Boolean;
    IsIntel: Boolean;
    EventStream: THciStream;
    BulkEventStream: THciStream;
    AclStream: THciStream;
    { A copy for the bulk OUT transfer (the sender's buffer is the
      controller's, but the transfer may not use it directly). }
    OutBuffer: array[0..1031] of Byte;
    Sco: TUsbSco;
    { The driver stopped: nothing is sent. }
    Stopped: Boolean;
  end;

function IntelProductName(Product: Word): PChar;
begin
  case Product of
    $0025: Result := 'Intel Wireless-AC 9260/9560';
    $0026: Result := 'Intel AX201';
    $0029: Result := 'Intel AX200';
    $0032: Result := 'Intel AX210';
    $0033: Result := 'Intel AX211';
    $0035, $0036, $0037, $0038, $0039, $0040: Result := 'Intel BE200';
  else
    Result := 'Intel Bluetooth';
  end;
end;

procedure DeliverPacket(Context: Pointer; Kind: THciStreamKind; Packet: PByte; Length: LongWord);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Kind = HciStreamEvents then
    QueueReceivedPacket(Transport^.Controller, HciEventPacket, Packet, Length)
  else
    QueueReceivedPacket(Transport^.Controller, HciAclPacket, Packet, Length);
end;

procedure HandleEvents(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  FeedHciStream(Transport^.EventStream, Data, Length, @DeliverPacket, Transport);
end;

procedure HandleBulkIn(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Transport^.Bootloader then
    FeedHciStream(Transport^.BulkEventStream, Data, Length, @DeliverPacket, Transport)
  else
  begin
    Inc(Transport^.Controller^.AclReceived);
    FeedHciStream(Transport^.AclStream, Data, Length, @DeliverPacket, Transport);
  end;
end;

function SendBulk(Transport: PUsbBluetooth; Packet: PByte; Length: LongWord): Boolean;
var
  Transferred: LongWord;
begin
  if Length > SizeOf(Transport^.OutBuffer) then
    Exit(False);
  CopyMemory(@Transport^.OutBuffer[0], Packet, Length);
  Result := (UsbBulkTransfer(Transport^.Usb, Transport^.AclOutAddress, @Transport^.OutBuffer[0], Length,
    Transferred) = UsbTransferDone) and (Transferred = Length);
end;

procedure InjectCommandComplete(Transport: PUsbBluetooth; Opcode: Word);
var
  Event: array[0..5] of Byte;
begin
  Event[0] := EventCommandComplete;
  Event[1] := 4;
  Event[2] := 1;
  Event[3] := Byte(Opcode);
  Event[4] := Byte(Opcode shr 8);
  Event[5] := 0;
  QueueReceivedPacket(Transport^.Controller, HciEventPacket, @Event[0], SizeOf(Event));
end;

function SendCommand(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Transport^.Usb^.IsGone or Transport^.Stopped then
    Exit(False);
  if Transport^.Bootloader and (Length >= 2) then
  begin
    if ReadWordAt(Packet) = SecureSendOpcode then
      Exit(SendBulk(Transport, Packet, Length));
    { The bootloader resets without answering Intel Reset. }
    if ReadWordAt(Packet) = IntelResetOpcode then
      InjectCommandComplete(Transport, IntelResetOpcode);
  end;
  Result := UsbControlTransfer(Transport^.Usb, RequestToDevice, 0, 0, 0, Packet, Length);
end;

function SendAcl(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Result := not Transport^.Usb^.IsGone and not Transport^.Stopped and SendBulk(Transport, Packet, Length);
end;

function SendSco(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
begin
  Result := not PUsbBluetooth(Context)^.Stopped and UsbSendSco(PUsbBluetooth(Context)^.Sco, Packet, Length);
end;

procedure ScoLinksChanged(Context: Pointer; Count: Integer; AirMode: Byte; VoiceSetting: Word; Handles: PWord);
begin
  UsbScoLinksChanged(PUsbBluetooth(Context)^.Sco, Count, AirMode, VoiceSetting, Handles);
end;

procedure SetBootloaderMode(Context: Pointer; Enabled: Boolean);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Transport^.Bootloader := Enabled;
  ResetHciStream(Transport^.BulkEventStream);
  ResetHciStream(Transport^.AclStream);
end;

procedure WriteProblem(Usb: PUsbDevice; What: PChar); forward;

{ The event and ACL IN reads. }
procedure StartEndpoints(Transport: PUsbBluetooth);
begin
  if not UsbStartInterruptIn(Transport^.Usb, Transport^.EventsAddress, Transport^.EventsPacket,
    Transport^.EventsInterval, @HandleEvents, Transport) then
    WriteProblem(Transport^.Usb, 'the event endpoint could not be started');
  if not UsbStartBulkIn(Transport^.Usb, Transport^.AclInAddress, Transport^.AclInPacket, BulkReadLength,
    @HandleBulkIn, Transport) then
    WriteProblem(Transport^.Usb, 'the ACL IN endpoint could not be started');
end;

procedure ResumeBluetooth(Device: PUsbDevice; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  ResetHciStream(Transport^.EventStream);
  ResetHciStream(Transport^.BulkEventStream);
  ResetHciStream(Transport^.AclStream);
  { Power was off: the firmware has to be loaded again. }
  Transport^.Controller^.NeedsSetup := True;
  WakeController(Transport^.Controller);
end;

{ hdev->reset (btusb_intel_reset): the ACPI method, else a reset of
  the USB device; then everything is set up again, as after the new
  probe that follows a reset in Linux. }
procedure ResetController(Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Transport^.Usb^.IsGone then
    Exit;
  if Transport^.IsIntel and ResetIntelThroughAcpi(Transport^.Controller) then
    Exit;
  WriteProblem(Transport^.Usb, 'Resetting usb device.');
  if not UsbResetDevice(Transport^.Usb) then
    Exit;
  StartEndpoints(Transport);
  ResumeBluetooth(Transport^.Usb, Transport);
end;

procedure RemoveBluetooth(Device: PUsbDevice; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Transport^.Controller^.Gone := True;
  WakeController(Transport^.Controller);
end;

{ The driver stops: as an unplug, and the thread waited for (it calls
  the transport until it ends). }
function StopBluetooth(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Transport^.Stopped := True;
  RemoveBluetooth(Usb, Transport);
  WaitForEventWithOptions(Transport^.Controller^.Ended, ThreadEndMilliseconds, False);
  Result := True;
end;

{ Freed once the thread ended; else (stuck) it stays, the kernel's. }
procedure FreeBluetooth(Usb: PUsbDevice; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Transport^.Controller^.ThreadDone then
    FreeKernelMemory(Transport)
  else
    SetKernelMemoryOwner(Transport, LedgerOwnerKernel);
end;

procedure WriteFound(Usb: PUsbDevice; Transport: PUsbBluetooth; Name: PChar; Vendor, Product: Word);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': ');
  DebugWrite(Name);
  DebugWrite(' (');
  DebugWriteHex(Vendor, 4);
  DebugWrite(':');
  DebugWriteHex(Product, 4);
  DebugWrite('), events ');
  DebugWriteHex(Transport^.EventsAddress, 2);
  DebugWrite(', ACL ');
  DebugWriteHex(Transport^.AclInAddress, 2);
  DebugWrite('/');
  DebugWriteHex(Transport^.AclOutAddress, 2);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteProblem(Usb: PUsbDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function ProbeUsbBluetooth(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Vendor, Product: Word;
  Events, BulkIn, BulkOut: TUsbEndpointInfo;
  Transport: PUsbBluetooth;
  Routines: TBluetoothTransport;
  Controller: PBluetoothController;
  Name: PChar;
  Flags: LongWord;
  Match: TUsbBluetoothMatch;
  Index: Integer;
  HasIsochronous: Boolean;
begin
  Result := False;
  Vendor := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Product := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Match := MatchUsbBluetooth(Vendor, Product, Usb^.DeviceDescriptor[4], Usb^.DeviceDescriptor[5],
    Usb^.DeviceDescriptor[6], UsbInterface^.InterfaceClass, UsbInterface^.Subclass, UsbInterface^.Protocol, Flags);
  if Match = UsbBluetoothNotMatched then
    Exit;
  if Match = UsbBluetoothIgnored then
  begin
    WriteProblem(Usb, 'an Intel Bluetooth device btusb leaves alone');
    Exit;
  end;
  { The endpoints are the interface's first interrupt IN, bulk IN and
    bulk OUT; the next interface (SCO) is claimed with it. }
  if not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Events) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferBulk, True, BulkIn) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferBulk, False, BulkOut) then
    Exit;
  if BluetoothController <> nil then
  begin
    WriteProblem(Usb, 'a second Bluetooth controller is not driven');
    Exit;
  end;
  Transport := PUsbBluetooth(AllocateZeroedKernelMemory(SizeOf(TUsbBluetooth)));
  if Transport = nil then
    Exit;
  Transport^.Usb := Usb;
  Transport^.IsIntel := Match = UsbBluetoothIntel;
  Transport^.EventsAddress := Events.Address;
  Transport^.EventsPacket := Events.MaximumPacket;
  Transport^.EventsInterval := Events.Interval;
  Transport^.AclInAddress := BulkIn.Address;
  Transport^.AclInPacket := BulkIn.MaximumPacket;
  Transport^.AclOutAddress := BulkOut.Address;
  Transport^.InterfaceNumber := UsbInterface^.Number;
  StartHciStream(Transport^.EventStream, HciStreamEvents);
  StartHciStream(Transport^.BulkEventStream, HciStreamEvents);
  StartHciStream(Transport^.AclStream, HciStreamAcl);
  if Transport^.IsIntel then
    Name := IntelProductName(Product)
  else
    Name := 'Bluetooth controller';
  ZeroMemory(@Routines, SizeOf(Routines));
  Routines.SendCommand := @SendCommand;
  Routines.SendAcl := @SendAcl;
  Routines.SetBootloaderMode := @SetBootloaderMode;
  Routines.Reset := @ResetController;
  Routines.SendSco := @SendSco;
  Routines.ScoLinksChanged := @ScoLinksChanged;
  Routines.Context := Transport;
  Controller := CreateBluetoothController(Routines, Vendor, Product, Name);
  if Controller = nil then
  begin
    FreeKernelMemory(Transport);
    Exit;
  end;
  Transport^.Controller := Controller;
  { The interface being probed: its radio switch's node. }
  Controller^.Node := Usb^.ProbingNode;
  if Transport^.IsIntel then
    UseIntelSetup(Controller, Flags, Usb)
  else if IsQcaRomeDevice(Vendor, Product) then
    UseQualcommSetup(Controller, Usb);
  if not UsbOpenBulkOut(Usb, BulkOut.Address, BulkOut.MaximumPacket) then
  begin
    WriteProblem(Usb, 'the ACL OUT endpoint could not be opened');
    Exit;
  end;
  Result := True;
  HasIsochronous := False;
  if (Flags and IntelUsbBrokenIsochronous) = 0 then
    for Index := 0 to Usb^.Interfaces.InterfaceCount - 1 do
      if Usb^.Interfaces.Interfaces[Index].Number = UsbInterface^.Number + 1 then
        HasIsochronous := UsbClaimInterface(Usb, UsbInterface^.Number + 1);
  InitializeUsbSco(Transport^.Sco, Usb, Controller, UsbInterface^.Number + 1, HasIsochronous);
  WriteFound(Usb, Transport, Name, Vendor, Product);
  UsbAddResumeHandler(Usb, @ResumeBluetooth, Transport);
  UsbAddRemovalHandler(Usb, @RemoveBluetooth, Transport);
  UsbSetInterfaceContext(Usb, Transport);
  StartEndpoints(Transport);
  StartBluetoothThread(Controller);
end;

var
  BluetoothMatches: array[0..3] of TDeviceMatch;
  BluetoothDriver: TDriverDescription;

{ btusb's: Intel's RAM bootloader by its id (left alone by the probe),
  a Bluetooth device by its class, a Bluetooth interface (the Intel
  ids' quirks are the probe's, IntelBluetooth.Rules). }
procedure RegisterUsbBluetoothDriver;
begin
  BluetoothMatches[0] := UsbDeviceMatch(IntelVendorId, $0A5A, nil);
  BluetoothMatches[1] := UsbDeviceClassMatch($E0, $01, $01, nil);
  BluetoothMatches[2] := UsbInterfaceClassMatch($E0, $01, $01, nil);
  BluetoothMatches[3] := EndOfMatches;
  RegisterUsbInterfaceDriver(BluetoothDriver, 'bluetooth', @BluetoothMatches[0], @ProbeUsbBluetooth);
  SetUsbInterfaceDriverStop(BluetoothDriver, @StopBluetooth, @FreeBluetooth);
end;

end.
