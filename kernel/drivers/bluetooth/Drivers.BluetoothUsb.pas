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
  audio (voice calls), which is not driven (the xHCI driver has no
  isochronous IN), so the interface is only claimed.

  HCI commands go in class requests to the device (bmRequestType 20h,
  bRequest 0); ACL packets on the bulk OUT endpoint. What comes in is a
  byte stream on each endpoint that Drivers.BluetoothUsbFrames cuts
  into packets, queued for the controller's thread.

  Intel's bootloader (Intel controllers before their firmware is
  loaded) differs: Secure Send commands (FC09h) go on the bulk OUT
  endpoint, and the answers come on the bulk IN endpoint as events.

  Intel's controllers are recognised by their ids (Intel's own and the
  class triple; IntelBluetooth.Setup loads their firmware); any other
  controller of the class is driven as it comes.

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
  Drivers.Xhci,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Drivers.BluetoothUsbFrames,
  Bluetooth.Packets,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Thread,
  IntelBluetooth.Setup,
  Debug.Output;

const
  ClassWireless = $E0;
  SubclassRadioFrequency = $01;
  ProtocolBluetooth = $01;
  RequestToDevice = $20;
  IntelVendor = $8087;
  SecureSendOpcode = $FC09;
  BulkReadLength = 1024;

type
  PUsbBluetooth = ^TUsbBluetooth;
  TUsbBluetooth = record
    Usb: PUsbDevice;
    Controller: PBluetoothController;
    EventsAddress: Byte;
    AclInAddress: Byte;
    AclOutAddress: Byte;
    InterfaceNumber: Byte;
    { Intel's bootloader: bulk IN carries events. }
    Bootloader: Boolean;
    EventStream: THciStream;
    BulkEventStream: THciStream;
    AclStream: THciStream;
    { A copy for the bulk OUT transfer (the sender's buffer is the
      controller's, but the transfer may not use it directly). }
    OutBuffer: array[0..1031] of Byte;
  end;

function IsIntelBluetooth(Vendor, Product: Word): Boolean;
begin
  { The Intel controllers with the bootloader IntelBluetooth.Setup
    handles: 0025 (9260/9560), 0026 (AX201), 0029 (AX200), 0032 (AX210),
    0033 (AX211), 0035, 0036, 0038 (BE200 and later). }
  Result := (Vendor = IntelVendor) and ((Product = $0025) or (Product = $0026) or (Product = $0029) or
    (Product = $0032) or (Product = $0033) or (Product = $0035) or (Product = $0036) or (Product = $0038) or
    (Product = $0AAA));
end;

function IntelProductName(Product: Word): PChar;
begin
  case Product of
    $0025: Result := 'Intel Wireless-AC 9260/9560';
    $0026: Result := 'Intel AX201';
    $0029: Result := 'Intel AX200';
    $0032: Result := 'Intel AX210';
    $0033: Result := 'Intel AX211';
    $0035, $0036, $0038: Result := 'Intel BE200';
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

function SendCommand(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  if Transport^.Usb^.IsGone then
    Exit(False);
  if Transport^.Bootloader and (Length >= 2) and (ReadWordAt(Packet) = SecureSendOpcode) then
    Exit(SendBulk(Transport, Packet, Length));
  Result := UsbControlTransfer(Transport^.Usb, RequestToDevice, 0, 0, 0, Packet, Length);
end;

function SendAcl(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Result := not Transport^.Usb^.IsGone and SendBulk(Transport, Packet, Length);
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

procedure RemoveBluetooth(Device: PUsbDevice; Context: Pointer);
var
  Transport: PUsbBluetooth;
begin
  Transport := PUsbBluetooth(Context);
  Transport^.Controller^.Gone := True;
  WakeController(Transport^.Controller);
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
  IsIntel: Boolean;
  Index: Integer;
begin
  Result := False;
  Vendor := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Product := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  IsIntel := IsIntelBluetooth(Vendor, Product);
  if not IsIntel and ((UsbInterface^.InterfaceClass <> ClassWireless) or
     (UsbInterface^.Subclass <> SubclassRadioFrequency) or (UsbInterface^.Protocol <> ProtocolBluetooth)) then
    Exit;
  { Interface 0 has the endpoints; 1 (SCO) is claimed with it. }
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
  Transport^.EventsAddress := Events.Address;
  Transport^.AclInAddress := BulkIn.Address;
  Transport^.AclOutAddress := BulkOut.Address;
  Transport^.InterfaceNumber := UsbInterface^.Number;
  StartHciStream(Transport^.EventStream, HciStreamEvents);
  StartHciStream(Transport^.BulkEventStream, HciStreamEvents);
  StartHciStream(Transport^.AclStream, HciStreamAcl);
  if IsIntel then
    Name := IntelProductName(Product)
  else
    Name := 'Bluetooth controller';
  Routines.SendCommand := @SendCommand;
  Routines.SendAcl := @SendAcl;
  Routines.SetBootloaderMode := @SetBootloaderMode;
  Routines.Context := Transport;
  Controller := CreateBluetoothController(Routines, Vendor, Product, Name);
  if Controller = nil then
  begin
    FreeKernelMemory(Transport);
    Exit;
  end;
  Transport^.Controller := Controller;
  if IsIntel then
    UseIntelSetup(Controller);
  if not UsbOpenBulkOut(Usb, BulkOut.Address, BulkOut.MaximumPacket) then
  begin
    WriteProblem(Usb, 'the ACL OUT endpoint could not be opened');
    Exit;
  end;
  Result := True;
  for Index := 0 to Usb^.Interfaces.InterfaceCount - 1 do
    if Usb^.Interfaces.Interfaces[Index].Number = UsbInterface^.Number + 1 then
      UsbClaimInterface(Usb, UsbInterface^.Number + 1);
  WriteFound(Usb, Transport, Name, Vendor, Product);
  UsbAddResumeHandler(Usb, @ResumeBluetooth, Transport);
  UsbAddRemovalHandler(Usb, @RemoveBluetooth, Transport);
  if not UsbStartInterruptIn(Usb, Events.Address, Events.MaximumPacket, Events.Interval, @HandleEvents, Transport) then
    WriteProblem(Usb, 'the event endpoint could not be started');
  if not UsbStartBulkIn(Usb, BulkIn.Address, BulkIn.MaximumPacket, BulkReadLength, @HandleBulkIn, Transport) then
    WriteProblem(Usb, 'the ACL IN endpoint could not be started');
  StartBluetoothThread(Controller);
end;

procedure RegisterUsbBluetoothDriver;
begin
  RegisterUsbClassDriver('bluetooth', @ProbeUsbBluetooth);
end;

end.
