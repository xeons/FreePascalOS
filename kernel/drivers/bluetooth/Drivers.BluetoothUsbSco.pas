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
  SCO over a USB Bluetooth controller's isochronous interface (the
  interface after the HCI one), as btusb drives it: when the voice
  links change (hdev->notify), the interface's alternate setting is
  chosen (Drivers.BluetoothUsbIsochronous), set with SET_INTERFACE,
  and its isochronous IN and OUT endpoints opened as two streams of the
  xHCI driver; no link left closes them and goes back to setting 0.

  IN: frames of the endpoint's size, twenty queued (btusb keeps two
  URBs of ten); what arrives is put together into SCO packets for the
  controller's thread, a packet whose handle is no link's dropped.
  OUT: each packet sent is cut into frames of the endpoint's size, or
  on alternate 6 sent whole after six or seven empty frames in turn
  (one packet every 7.5 ms); nothing is queued while nothing is sent.

  The streams' routines run at dispatch level under the xHCI event
  lock; the links' handles and the outgoing queue are under this
  unit's own spin lock.
}
unit Drivers.BluetoothUsbSco;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Io.Dma,
  Drivers.Xhci,
  Drivers.BluetoothUsbIsochronous,
  Bluetooth.Controller;

const
  ScoInSlots = 20;
  ScoInSlotBytes = 64;
  ScoOutSlots = 8;
  ScoOutSlotBytes = 512;

type
  PUsbSco = ^TUsbSco;
  TUsbSco = record
    Usb: PUsbDevice;
    Controller: PBluetoothController;
    InterfaceNumber: Byte;
    Present: Boolean;
    { btusb's BTUSB_USE_ALT3_FOR_WBS (Realtek parts): never ours. }
    UseAlternate3ForWbs: Boolean;
    Alternate: Integer;
    Running: Boolean;
    Endpoints: TScoEndpoints;
    Lock: TSpinLock;
    Handles: TScoHandles;
    Reassembly: TScoReassembly;
    InPage: TDmaBuffer;
    OutPage: TDmaBuffer;
    InSlot: Integer;
    InPacketBytes: LongWord;
    OutPacketBytes: LongWord;
    QueueLengths: array[0..ScoOutSlots - 1] of Word;
    QueueFirst: Integer;
    QueueCount: Integer;
    { The packet at the queue's head, being cut into frames. }
    Frames: TScoFrames;
    FrameIndex: Integer;
    FrameOffset: LongWord;
    Planned: Boolean;
    Alternate6Toggle: Boolean;
    PacketsReceived: QWord;
    PacketsDropped: QWord;
    FramesSent: QWord;
  end;

{ Prepares the SCO side; Present if the device has the interface (and
  btusb would drive it). }
procedure InitializeUsbSco(var Sco: TUsbSco; Usb: PUsbDevice; Controller: PBluetoothController;
  InterfaceNumber: Byte; Present: Boolean);
procedure UsbScoLinksChanged(var Sco: TUsbSco; Count: Integer; AirMode: Byte; VoiceSetting: Word; Handles: PWord);
function UsbSendSco(var Sco: TUsbSco; Packet: PByte; Length: LongWord): Boolean;

implementation

uses
  Kernel.PriorityLevel,
  Drivers.XhciIsochronous,
  Drivers.XhciIsochronousTracking,
  Bluetooth.Definitions,
  Debug.Output;

const
  StandardToInterface = $01;
  RequestSetInterface = 11;

procedure WriteSco(var Sco: TUsbSco; Text: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  WriteUsbDeviceLocation(Sco.Usb);
  DebugWrite(': ');
  DebugWrite(Text);
  DebugWriteDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- IN --------------------------------------------------------------------- }

procedure DeliverSco(Context: Pointer; Packet: PByte; Length: LongWord);
var
  Sco: PUsbSco;
begin
  Sco := PUsbSco(Context);
  Inc(Sco^.PacketsReceived);
  QueueReceivedPacket(Sco^.Controller, HciScoPacket, Packet, Length);
end;

function NextInPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Sco: PUsbSco;
begin
  Sco := PUsbSco(Context);
  Packet.PieceCount := 1;
  Packet.Physical[0] := Sco^.InPage.Physical + QWord(Sco^.InSlot * ScoInSlotBytes);
  Packet.DeviceAddress[0] := Sco^.InPage.DeviceAddress + QWord(Sco^.InSlot * ScoInSlotBytes);
  Packet.Length[0] := Sco^.InPacketBytes;
  Packet.Tag := Sco^.InSlot;
  Sco^.InSlot := (Sco^.InSlot + 1) mod ScoInSlots;
  Result := True;
end;

procedure InPacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Sco: PUsbSco;
  PreviousLevel: TPriorityLevel;
begin
  Sco := PUsbSco(Context);
  if (Status <> IsochronousPacketDone) or (Tag >= ScoInSlots) or (Length = 0) or
     (Length > Sco^.InPacketBytes) then
    Exit;
  PreviousLevel := AcquireSpinLock(Sco^.Lock);
  if not FeedScoReassembly(Sco^.Reassembly, Sco^.Handles, Sco^.InPage.Address + Tag * ScoInSlotBytes, Length,
    @DeliverSco, Sco) then
    Inc(Sco^.PacketsDropped);
  ReleaseSpinLock(Sco^.Lock, PreviousLevel);
end;

{ --- OUT -------------------------------------------------------------------- }

function NextOutPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Sco: PUsbSco;
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
begin
  Sco := PUsbSco(Context);
  Result := False;
  PreviousLevel := AcquireSpinLock(Sco^.Lock);
  if Sco^.QueueCount > 0 then
  begin
    Slot := Sco^.QueueFirst;
    if not Sco^.Planned then
    begin
      PlanScoFrames(Sco^.Alternate = 6, Sco^.Alternate6Toggle, Sco^.QueueLengths[Slot], Sco^.OutPacketBytes,
        Sco^.Frames);
      Sco^.FrameIndex := 0;
      Sco^.FrameOffset := 0;
      Sco^.Planned := True;
    end;
    if Sco^.FrameIndex < Sco^.Frames.Count then
    begin
      Packet.PieceCount := 1;
      Packet.Physical[0] := Sco^.OutPage.Physical + QWord(Slot * ScoOutSlotBytes) + Sco^.FrameOffset;
      Packet.DeviceAddress[0] := Sco^.OutPage.DeviceAddress + QWord(Slot * ScoOutSlotBytes) + Sco^.FrameOffset;
      Packet.Length[0] := Sco^.Frames.Lengths[Sco^.FrameIndex];
      Packet.Tag := 0;
      Inc(Sco^.FrameOffset, Sco^.Frames.Lengths[Sco^.FrameIndex]);
      Inc(Sco^.FrameIndex);
      Result := True;
    end;
    if Sco^.FrameIndex >= Sco^.Frames.Count then
    begin
      { The packet is all queued. }
      Sco^.QueueFirst := (Sco^.QueueFirst + 1) mod ScoOutSlots;
      Dec(Sco^.QueueCount);
      Sco^.Planned := False;
    end;
  end;
  ReleaseSpinLock(Sco^.Lock, PreviousLevel);
end;

procedure OutPacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
begin
  if Status = IsochronousPacketDone then
    Inc(PUsbSco(Context)^.FramesSent);
end;

function UsbSendSco(var Sco: TUsbSco; Packet: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
begin
  Result := False;
  if not Sco.Running or (Length > ScoOutSlotBytes) or Sco.Usb^.IsGone then
    Exit;
  PreviousLevel := AcquireSpinLock(Sco.Lock);
  if Sco.QueueCount < ScoOutSlots then
  begin
    Slot := (Sco.QueueFirst + Sco.QueueCount) mod ScoOutSlots;
    Move(Packet^, Sco.OutPage.Address[Slot * ScoOutSlotBytes], Length);
    Sco.QueueLengths[Slot] := Length;
    Inc(Sco.QueueCount);
    Result := True;
  end;
  ReleaseSpinLock(Sco.Lock, PreviousLevel);
  if Result then
    UsbStartIsochronous(Sco.Usb);
end;

{ --- The alternate setting ------------------------------------------------------ }

procedure StopStreams(var Sco: TUsbSco);
var
  PreviousLevel: TPriorityLevel;
begin
  if Sco.Running then
  begin
    UsbStopIsochronous(Sco.Usb);
    UsbCloseIsochronous(Sco.Usb);
    Sco.Running := False;
  end;
  PreviousLevel := AcquireSpinLock(Sco.Lock);
  ResetScoReassembly(Sco.Reassembly);
  Sco.QueueFirst := 0;
  Sco.QueueCount := 0;
  Sco.Planned := False;
  ReleaseSpinLock(Sco.Lock, PreviousLevel);
end;

function SelectAlternate(var Sco: TUsbSco; Alternate: Integer): Boolean;
var
  InRoutines, OutRoutines: TIsochronousRoutines;
begin
  Result := False;
  if not UsbControlTransfer(Sco.Usb, StandardToInterface, RequestSetInterface, Alternate, Sco.InterfaceNumber,
    nil, 0) then
  begin
    WriteSco(Sco, 'setting interface failed, alternate ', Alternate);
    Exit;
  end;
  Sco.Alternate := Alternate;
  if Alternate = 0 then
    Exit(True);
  if not FindScoEndpoints(Sco.Usb^.Configuration, Sco.Usb^.ConfigurationLength, Sco.InterfaceNumber, Alternate,
    Sco.Endpoints) then
  begin
    WriteSco(Sco, 'invalid SCO descriptors, alternate ', Alternate);
    Exit;
  end;
  Sco.InPacketBytes := Sco.Endpoints.InRawPacket and $7FF;
  Sco.OutPacketBytes := Sco.Endpoints.OutRawPacket and $7FF;
  if (Sco.InPacketBytes = 0) or (Sco.InPacketBytes > ScoInSlotBytes) or (Sco.OutPacketBytes = 0) then
    Exit;
  Sco.InSlot := 0;
  InRoutines.NextPacket := @NextInPacket;
  InRoutines.PacketDone := @InPacketDone;
  OutRoutines.NextPacket := @NextOutPacket;
  OutRoutines.PacketDone := @OutPacketDone;
  if not UsbOpenIsochronousIn(Sco.Usb, Sco.Endpoints.InAddress, Sco.Endpoints.InRawPacket, Sco.Endpoints.InInterval,
    ScoInSlots, 5, InRoutines, @Sco) or
     not UsbOpenIsochronousOut(Sco.Usb, Sco.Endpoints.OutAddress, Sco.OutPacketBytes, Sco.Endpoints.OutInterval,
    OutRoutines, @Sco) then
  begin
    UsbCloseIsochronous(Sco.Usb);
    WriteSco(Sco, 'the controller would not open the SCO endpoints, alternate ', Alternate);
    Exit;
  end;
  Sco.Running := True;
  UsbStartIsochronous(Sco.Usb);
  WriteSco(Sco, 'SCO on isochronous alternate setting ', Alternate);
  Result := True;
end;

procedure UsbScoLinksChanged(var Sco: TUsbSco; Count: Integer; AirMode: Byte; VoiceSetting: Word; Handles: PWord);
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Alternate: Integer;
  HasSix, HasThree: Boolean;
begin
  if not Sco.Present or Sco.Usb^.IsGone then
    Exit;
  PreviousLevel := AcquireSpinLock(Sco.Lock);
  if Count > MaximumScoHandles then
    Count := MaximumScoHandles;
  Sco.Handles.Count := Count;
  for Index := 1 to Count do
    Sco.Handles.Handles[Index - 1] := Handles[Index - 1] and $0FFF;
  ReleaseSpinLock(Sco.Lock, PreviousLevel);
  HasSix := HasScoAlternate(Sco.Usb^.Configuration, Sco.Usb^.ConfigurationLength, Sco.InterfaceNumber, 6);
  HasThree := HasScoAlternate(Sco.Usb^.Configuration, Sco.Usb^.ConfigurationLength, Sco.InterfaceNumber, 3);
  Alternate := ScoAlternateFor(Count, AirMode, VoiceSetting, HasSix, HasThree, Sco.Controller^.ScoMaximumLength,
    Sco.UseAlternate3ForWbs);
  if (Alternate = Sco.Alternate) and (Sco.Running or (Alternate = 0)) then
    Exit;
  StopStreams(Sco);
  if not SelectAlternate(Sco, Alternate) then
    WriteSco(Sco, 'set USB alternate setting failed: ', Alternate);
end;

procedure InitializeUsbSco(var Sco: TUsbSco; Usb: PUsbDevice; Controller: PBluetoothController;
  InterfaceNumber: Byte; Present: Boolean);
begin
  Sco.Usb := Usb;
  Sco.Controller := Controller;
  Sco.InterfaceNumber := InterfaceNumber;
  Sco.Present := Present;
  Sco.UseAlternate3ForWbs := False;
  Sco.Alternate := 0;
  Sco.Running := False;
  InitializeSpinLock(Sco.Lock);
  ResetScoReassembly(Sco.Reassembly);
  Sco.Handles.Count := 0;
  if not Present then
    Exit;
  if not AllocateDmaBuffer(UsbDeviceDma(Usb)^, 4096, DmaShared, Sco.InPage) or
     not AllocateDmaBuffer(UsbDeviceDma(Usb)^, 4096, DmaShared, Sco.OutPage) then
    Sco.Present := False;
end;

end.
