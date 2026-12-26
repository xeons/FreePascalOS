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
  RNDIS hosts (Linux's drivers/net/usb/rndis_host.c): Microsoft's
  Remote NDIS over a CDC ACM-like pair of interfaces (02h/02h/FFh, and
  the wireless controller, ActiveSync and Novatel flavours), as a
  usbnet minidriver: phones tethering, some modems and radios.

  Control messages go as SEND_ENCAPSULATED_COMMAND to the control
  interface and their replies are polled with
  GET_ENCAPSULATED_RESPONSE (rndis_command: up to 10 tries 40 ms apart,
  an INDICATE logged, a KEEPALIVE answered on the way). The bind
  (generic_rndis_bind): the CDC interfaces (usbnet_generic_cdc_bind, the
  status endpoint required), INIT with the receive size (the MTU
  lowered if the device takes less), the physical medium (a wireless
  one refused: that is rndis_wlan's), the permanent address, the packet
  filter. Data: each frame behind a 44-byte header (rndis_tx_fixup), a
  received transfer holding one or more (rndis_rx_fixup).
}
unit Drivers.UsbRndisHost;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterRndisHostDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Scheduler,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Io.NetworkAdapters,
  Drivers.UsbDescriptors,
  Drivers.UsbCore,
  Drivers.UsbInterfaces,
  Drivers.UsbNetFraming,
  Drivers.UsbNet;

const
  DriverName = 'rndis_host';
  RequestTypeClassInterface = $21;
  RequestTypeClassInterfaceIn = $A1;
  ResponseTries = 10;
  ResponseSleepMilliseconds = 40;

procedure WriteStatus(Net: PUsbNet; Status: LongWord);
begin
  case Status of
    RndisStatusMediaConnect: UsbNetWrite(Net, 'rndis media connect');
    RndisStatusMediaDisconnect: UsbNetWrite(Net, 'rndis media disconnect');
  else
    UsbNetWriteNumber(Net, 'rndis indication: ', Status);
  end;
end;

{ rndis_command: Buffer holds the message (RndisControlBufferBytes);
  on success it holds the reply. }
function RndisCommand(Net: PUsbNet; Buffer: PByte): Boolean;
var
  MessageType, RequestId, Master: LongWord;
  Count: Integer;
  Reply: Integer;
  Reply32: array[0..3] of LongWord;
begin
  Result := False;
  MessageType := ReadLe32(@Buffer[0]);
  RequestId := 0;
  if (MessageType <> RndisMessageHalt) and (MessageType <> RndisMessageReset) then
  begin
    Inc(Net^.RequestId);
    if Net^.RequestId = 0 then
      Inc(Net^.RequestId);
    RequestId := Net^.RequestId;
    WriteLe32(@Buffer[8], RequestId);
  end;
  Master := Net^.Cdc.ControlNumber;
  if not UsbControlTransfer(Net^.Usb, RequestTypeClassInterface, CdcSendEncapsulatedCommand, 0, Master, Buffer,
    ReadLe32(@Buffer[4])) then
    Exit;
  if RequestId = 0 then
    Exit(True);
  { RNDIS_DRIVER_DATA_POLL_STATUS's interrupt read first is not made:
    the status endpoint is read once the device is open. }
  for Count := 1 to ResponseTries do
  begin
    ZeroMemory(Buffer, RndisControlBufferBytes);
    if UsbControlTransfer(Net^.Usb, RequestTypeClassInterfaceIn, CdcGetEncapsulatedResponse, 0, Master, Buffer,
      RndisControlBufferBytes) then
    begin
      Reply := CheckRndisReply(Buffer, RndisControlBufferBytes, MessageType, RequestId);
      if Reply = 1 then
        Exit(True);
      if Reply < 0 then
      begin
        UsbNetWriteNumber(Net, 'rndis reply status ', ReadLe32(@Buffer[12]));
        Exit;
      end;
      case ReadLe32(@Buffer[0]) of
        RndisMessageIndicate:
          WriteStatus(Net, ReadLe32(@Buffer[8]));
        RndisMessageKeepalive:
          begin
            Reply32[0] := 0;
            BuildRndisKeepaliveReply(PByte(@Reply32[0]), ReadLe32(@Buffer[8]));
            UsbControlTransfer(Net^.Usb, RequestTypeClassInterface, CdcSendEncapsulatedCommand, 0, Master,
              @Reply32[0], RndisKeepaliveReplyBytes);
          end;
      end;
    end;
    SleepMilliseconds(ResponseSleepMilliseconds);
  end;
  UsbNetWrite(Net, 'rndis response timeout');
end;

{ rndis_query: the answer's place in Buffer, of ExpectedLength bytes
  (0: any). }
function RndisQuery(Net: PUsbNet; Buffer: PByte; Oid, InLength, ExpectedLength: LongWord;
  out Answer: PByte; out AnswerLength: LongWord): Boolean;
var
  Offset: LongWord;
begin
  Answer := nil;
  AnswerLength := 0;
  BuildRndisQuery(Buffer, 0, Oid, InLength);
  Result := RndisCommand(Net, Buffer);
  if not Result then
  begin
    UsbNetWriteNumber(Net, 'RNDIS_MSG_QUERY failed, oid ', Oid);
    Exit;
  end;
  Result := RndisQueryAnswer(Buffer, Offset, AnswerLength) and
    ((ExpectedLength = 0) or (AnswerLength = ExpectedLength));
  if not Result then
  begin
    UsbNetWriteNumber(Net, 'RNDIS_MSG_QUERY invalid response, oid ', Oid);
    Exit;
  end;
  Answer := @Buffer[Offset];
end;

procedure SendHalt(Net: PUsbNet; Buffer: PByte);
begin
  BuildRndisHalt(Buffer);
  RndisCommand(Net, Buffer);
end;

function GenericRndisBind(Net: PUsbNet; Flags: LongWord): Boolean;
var
  Buffer: PByte;
  MaximumTransfer: LongWord;
  Answer: PByte;
  AnswerLength: LongWord;
  Medium: LongWord;
  Filter: array[0..3] of Byte;
begin
  Result := False;
  Buffer := PByte(AllocateZeroedKernelMemory(RndisControlBufferBytes + 64));
  if Buffer = nil then
    Exit;
  if not UsbNetGenericCdcBind(Net) then
  begin
    FreeKernelMemory(Buffer);
    Exit;
  end;
  Inc(Net^.HardHeaderLength, RndisDataHeaderBytes);
  Net^.HardMtu := Net^.Mtu + Net^.HardHeaderLength;
  Net^.MaximumPacket := Net^.Endpoints.BulkOut.MaximumPacket and $7FF;
  if Net^.MaximumPacket = 0 then
  begin
    UsbNetWrite(Net, 'dev->maxpacket can''t be 0');
    FreeKernelMemory(Buffer);
    Exit;
  end;
  Net^.RxUrbSize := RndisReceiveSize(Net^.HardMtu, Net^.MaximumPacket);
  BuildRndisInit(Buffer, 0, Net^.RxUrbSize);
  if not RndisCommand(Net, Buffer) then
  begin
    UsbNetWrite(Net, 'RNDIS init failed');
    FreeKernelMemory(Buffer);
    Exit;
  end;
  MaximumTransfer := ReadLe32(@Buffer[36]);
  if MaximumTransfer < Net^.HardMtu then
  begin
    if MaximumTransfer <= Net^.HardHeaderLength then
    begin
      UsbNetWriteNumber(Net, 'dev can''t take packets of the MTU, max ', MaximumTransfer);
      SendHalt(Net, Buffer);
      FreeKernelMemory(Buffer);
      Exit;
    end;
    UsbNetWriteNumber(Net, 'dev can''t take full packets, adjusting MTU to ', MaximumTransfer - Net^.HardHeaderLength);
    Net^.HardMtu := MaximumTransfer;
    Net^.Mtu := Net^.HardMtu - Net^.HardHeaderLength;
  end;
  { The physical medium: optional. }
  Medium := RndisPhysicalMediumUnspecified;
  if RndisQuery(Net, Buffer, RndisOidPhysicalMedium, 4, 4, Answer, AnswerLength) then
    Medium := ReadLe32(Answer);
  if (((Flags and RndisFlagPhysicalWireless) <> 0) and (Medium <> RndisPhysicalMediumWirelessLan)) or
     (((Flags and RndisFlagPhysicalNotWireless) <> 0) and (Medium = RndisPhysicalMediumWirelessLan)) then
  begin
    UsbNetWrite(Net, 'the physical medium is not the driver''s');
    SendHalt(Net, Buffer);
    FreeKernelMemory(Buffer);
    Exit;
  end;
  if not RndisQuery(Net, Buffer, RndisOidPermanentAddress, 48, EthernetAddressLength, Answer, AnswerLength) then
  begin
    UsbNetWrite(Net, 'rndis get ethaddr failed');
    SendHalt(Net, Buffer);
    FreeKernelMemory(Buffer);
    Exit;
  end;
  CopyMemory(@Net^.Address[0], Answer, EthernetAddressLength);
  { A nonzero filter enables data transfers. }
  WriteLe32(@Filter[0], RndisDefaultFilter);
  BuildRndisSet(Buffer, 0, RndisOidCurrentPacketFilter, @Filter[0], 4);
  if not RndisCommand(Net, Buffer) then
  begin
    UsbNetWrite(Net, 'rndis set packet filter failed');
    SendHalt(Net, Buffer);
    FreeKernelMemory(Buffer);
    Exit;
  end;
  FreeKernelMemory(Buffer);
  Result := True;
end;

function RndisBind(Net: PUsbNet): Boolean;
begin
  Result := GenericRndisBind(Net, RndisFlagPhysicalNotWireless);
end;

function ZteRndisBind(Net: PUsbNet): Boolean;
begin
  Result := RndisBind(Net);
  if Result and ((Net^.Address[0] and $02) <> 0) then
    UsbNetRandomAddress(Net);
end;

procedure RndisUnbind(Net: PUsbNet);
var
  Buffer: PByte;
begin
  Buffer := PByte(AllocateZeroedKernelMemory(RndisControlBufferBytes));
  if Buffer = nil then
    Exit;
  SendHalt(Net, Buffer);
  FreeKernelMemory(Buffer);
end;

{ rndis_status: nothing but a debug line in Linux. }
procedure RndisStatus(Net: PUsbNet; Data: PByte; Length: LongWord);
begin
end;

procedure DeliverPacket(Context: Pointer; Frame: PByte; Length: LongWord);
var
  Net: PUsbNet;
  Index: Integer;
begin
  Net := PUsbNet(Context);
  { usbnet_cdc_zte_rx_fixup for RNDIS_DRIVER_DATA_DST_MAC_FIXUP. }
  if ((Net^.Info^.Data and RndisDataDestinationFixup) <> 0) and (Length >= EthernetHeaderBytes) and
     ((Frame[0] and $02) <> 0) then
    for Index := 0 to 5 do
      Frame[Index] := Net^.Address[Index];
  UsbNetReceive(Net, Frame, Length);
end;

function RndisRxFixup(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
begin
  Result := TakeRndisPackets(Data, Length, @DeliverPacket, Net);
end;

function RndisTxFixup(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
begin
  Taken := 1;
  Result := 0;
  if Frames[0].Length + RndisDataHeaderBytes > Capacity then
    Exit;
  BuildRndisDataHeader(Buffer, Frames[0].Length);
  CopyMemory(@Buffer[RndisDataHeaderBytes], Frames[0].Data, Frames[0].Length);
  Result := RndisDataHeaderBytes + Frames[0].Length;
end;

const
  RndisFlags = UsbNetFlagEther or UsbNetFlagPointToPoint or UsbNetFlagFramingRn or UsbNetFlagNoSetInterface;
  RndisInfo: TUsbNetInfo = (
    Description: 'RNDIS device';
    Flags: RndisFlags;
    Data: 0;
    Bind: @RndisBind; Unbind: @RndisUnbind; Reset: nil; CheckConnect: nil;
    Status: @RndisStatus; LinkReset: nil; RxFixup: @RndisRxFixup; TxFixup: @RndisTxFixup;
    SetRxMode: nil);
  RndisPollStatusInfo: TUsbNetInfo = (
    Description: 'RNDIS device (poll status before control)';
    Flags: RndisFlags;
    Data: RndisDataPollStatus;
    Bind: @RndisBind; Unbind: @RndisUnbind; Reset: nil; CheckConnect: nil;
    Status: @RndisStatus; LinkReset: nil; RxFixup: @RndisRxFixup; TxFixup: @RndisTxFixup;
    SetRxMode: nil);
  ZteRndisInfo: TUsbNetInfo = (
    Description: 'ZTE RNDIS device';
    Flags: RndisFlags;
    Data: RndisDataDestinationFixup;
    Bind: @ZteRndisBind; Unbind: @RndisUnbind; Reset: nil; CheckConnect: nil;
    Status: @RndisStatus; LinkReset: nil; RxFixup: @RndisRxFixup; TxFixup: @RndisTxFixup;
    SetRxMode: nil);
  { rndis_info_lowpower: its manage_power is runtime power's. }
  RndisInfoLowPower: TUsbNetInfo = (
    Description: 'RNDIS device';
    Flags: RndisFlags;
    Data: 0;
    Bind: @RndisBind; Unbind: @RndisUnbind; Reset: nil; CheckConnect: nil;
    Status: @RndisStatus; LinkReset: nil; RxFixup: @RndisRxFixup; TxFixup: @RndisTxFixup;
    SetRxMode: nil);

var
  Matches: array[0..9] of TDeviceMatch;
  Driver: TDriverDescription;

function ProbeRndisHost(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Match: PDeviceMatch;
begin
  Match := UsbNetMatch(Usb, UsbInterface, @Matches[0]);
  Result := (Match <> nil) and UsbNetProbe(Usb, UsbInterface, PUsbNetInfo(Match^.Data), DriverName);
end;

procedure RegisterRndisHostDriver;
begin
  Matches[0] := UsbDeviceInterfaceMatch($1630, $0042, $02, $02, $FF, @RndisPollStatusInfo);
  Matches[1] := UsbVendorInterfaceMatch($238B, $02, $02, $FF, @RndisInfo);
  Matches[2] := UsbVendorInterfaceMatch($19D2, $E0, $01, $03, @ZteRndisInfo);
  Matches[3] := UsbVendorInterfaceMatch($19D2, $02, $02, $FF, @ZteRndisInfo);
  Matches[4] := UsbInterfaceClassMatch($02, $02, $FF, @RndisInfo);
  Matches[5] := UsbDeviceInterfaceMatch($1BC7, $7030, $E0, $01, $03, @RndisInfoLowPower);
  Matches[6] := UsbInterfaceClassMatch($EF, $01, $01, @RndisPollStatusInfo);
  Matches[7] := UsbInterfaceClassMatch($E0, $01, $03, @RndisInfo);
  Matches[8] := UsbInterfaceClassMatch($EF, $04, $01, @RndisInfo);
  Matches[9] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @ProbeRndisHost);
  SetUsbInterfaceDriverStop(Driver, @UsbNetStop, @UsbNetFree);
end;

end.
