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
  The USB network framings (Drivers.UsbNetFraming) and the configuration
  choice (ChooseUsbConfiguration), on the byte layouts of Linux's
  cdc_ether.c, rndis_host.c, cdc_ncm.c and usb_choose_configuration:
  a CDC ECM function's descriptors (QEMU's usb-net, CDC configuration),
  RNDIS messages and batched packets, NCM's sizes from an RTL8156's
  NTB parameters and a block built and taken apart in NTB16 and NTB32.
}
unit UsbNetTests;

{$mode objfpc}
{$pointermath on}

interface

procedure TestUsbNet;

implementation

uses
  Drivers.UsbDescriptors,
  Drivers.UsbNetFraming,
  UsbTestChecks;

const
  { A CDC ECM configuration: control interface 0 (02/06/00) with the
    header, union (0 -> 1) and Ethernet (iMACAddress 3, 1514 bytes)
    descriptors and its notification endpoint; data interface 1 with
    setting 0 empty and setting 1's bulk pair. }
  EcmConfiguration: array[0..79] of Byte = (
    9, 2, 80, 0, 2, 1, 0, $C0, 50,
    9, 4, 0, 0, 1, $02, $06, $00, 0,
    5, $24, $00, $10, $01,
    5, $24, $06, 0, 1,
    13, $24, $0F, 3, 0, 0, 0, 0, $EA, $05, 0, 0, 0,
    7, 5, $81, 3, 16, 0, 32,
    9, 4, 1, 0, 0, $0A, 0, 0, 0,
    9, 4, 1, 1, 2, $0A, 0, 0, 0,
    7, 5, $82, 2, 0, 2, 0,
    7, 5, $02, 2, 0, 2, 0);

var
  Received: array[0..7] of LongWord;
  ReceivedFirst: array[0..7] of Byte;
  ReceivedCount: Integer;

procedure Collect(Context: Pointer; Frame: PByte; Length: LongWord);
begin
  if ReceivedCount <= High(Received) then
  begin
    Received[ReceivedCount] := Length;
    ReceivedFirst[ReceivedCount] := Frame[0];
  end;
  Inc(ReceivedCount);
end;

procedure TestDescriptors;
var
  Settings: array[0..7] of TUsbNetSetting;
  Count: Integer;
  Endpoints: TUsbNetEndpoints;
  Header: TCdcHeader;
  Duplicate: array[0..35] of Byte;
  Offset, Length: LongWord;
  Address: array[0..5] of Byte;
begin
  Count := ScanUsbNetSettings(@EcmConfiguration[0], SizeOf(EcmConfiguration), 1, Settings);
  CheckNumber(Count, 2, 'the data interface has two settings');
  Check(ChooseUsbNetEndpoints(Settings, Count, Endpoints), 'usbnet_get_endpoints finds the bulk pair');
  CheckNumber(Endpoints.Alternate, 1, 'in setting 1');
  CheckNumber(Endpoints.BulkIn.Address, $82, 'bulk IN 82');
  CheckNumber(Endpoints.BulkOut.Address, $02, 'bulk OUT 02');
  CheckNumber(Endpoints.BulkOut.MaximumPacket, 512, 'of 512 bytes');
  Check(not Endpoints.Status.Present, 'no status endpoint on the data interface');
  Count := ScanUsbNetSettings(@EcmConfiguration[0], SizeOf(EcmConfiguration), 0, Settings);
  CheckNumber(Count, 1, 'the control interface has one setting');
  CheckNumber(Settings[0].ExtraLength, 23, 'its class descriptors are its extra');
  CheckNumber(Settings[0].EndpointCount, 1, 'and one endpoint');
  Check(not ChooseUsbNetEndpoints(Settings, Count, Endpoints), 'the control interface has no bulk pair');
  ParseCdcHeader(@EcmConfiguration[Settings[0].ExtraOffset], Settings[0].ExtraLength, Header);
  Check(Header.HasHeader and Header.HasUnion and Header.HasEthernet, 'header, union and Ethernet descriptors');
  CheckNumber(Header.Master, 0, 'union master 0');
  CheckNumber(Header.Slave, 1, 'union slave 1');
  CheckNumber(Header.MacStringIndex, 3, 'iMACAddress 3');
  CheckNumber(Header.MaximumSegment, 1514, 'wMaxSegmentSize 1514');
  { A second Ethernet descriptor is not tolerated (-EINVAL). }
  Move(EcmConfiguration[18], Duplicate[0], 23);
  Move(EcmConfiguration[28], Duplicate[23], 13);
  ParseCdcHeader(@Duplicate[0], 36, Header);
  Check(not Header.HasUnion and not Header.HasEthernet, 'a duplicate Ethernet descriptor drops the parse');
  ConfigurationExtra(@EcmConfiguration[0], SizeOf(EcmConfiguration), Offset, Length);
  CheckNumber(Length, 0, 'no configuration extra');
  Check(ParseMacAddressText('525400123456', Address), 'the MAC string parses');
  CheckNumber(Address[0], $52, 'its first byte');
  CheckNumber(Address[5], $56, 'its last byte');
  Check(not ParseMacAddressText('52540012345', Address), 'eleven digits do not');
  Check(not ParseMacAddressText('52540012345G', Address), 'nor a letter past F');
end;

procedure TestUsbNetRules;
var
  ZeroLength: Boolean;
begin
  CheckNumber(CdcPacketFilter(False, False, 0), $0C, 'CDC filter: directed and broadcast');
  CheckNumber(CdcPacketFilter(True, False, 0), $0D, 'promiscuous');
  CheckNumber(CdcPacketFilter(False, False, 2), $0E, 'multicast addresses: all multicast');
  CheckNumber(UsbNetTransmitLength(100, 512, 0, ZeroLength), 100, 'a short transfer as it is');
  CheckNumber(UsbNetTransmitLength(512, 512, 0, ZeroLength), 513, 'a full packet gets a pad byte');
  Check(not ZeroLength, 'and no zero length packet');
  CheckNumber(UsbNetTransmitLength(1024, 512, UsbNetFlagSendZlp, ZeroLength), 1024, 'FLAG_SEND_ZLP: no pad');
  Check(ZeroLength, 'but a zero length packet');
  CheckNumber(UsbNetTransmitLength(1024, 512, UsbNetFlagMultiPacket, ZeroLength), 1024, 'MULTI_PACKET: no pad');
  Check(not ZeroLength, 'nor a zero length packet');
  CheckNumber(RndisReceiveSize(1558, 512), 2048, 'RNDIS rx_urb_size at high speed');
  CheckNumber(RndisReceiveSize(1558, 64), 1600, 'and at full speed');
end;

procedure TestConfigurationChoice;
var
  Choices: array[0..2] of TUsbConfigurationChoice;

  procedure SetChoice(Index: Integer; Value, InterfaceClass, Subclass, Protocol: Byte);
  begin
    Choices[Index].Value := Value;
    Choices[Index].HasInterface := True;
    Choices[Index].InterfaceClass := InterfaceClass;
    Choices[Index].Subclass := Subclass;
    Choices[Index].Protocol := Protocol;
  end;

begin
  FillChar(Choices, SizeOf(Choices), 0);
  { QEMU's usb-net: RNDIS (2) first, CDC Ethernet (1) second. }
  SetChoice(0, 2, $02, $02, $FF);
  SetChoice(1, 1, $02, $06, $00);
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 1, 'a class configuration after a first RNDIS one');
  CheckNumber(ChooseUsbConfiguration(0, Choices, 1), 0, 'an RNDIS one alone');
  SetChoice(0, 1, $02, $06, $00);
  SetChoice(1, 2, $02, $02, $FF);
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 0, 'the first class configuration');
  SetChoice(0, 1, $FF, 0, 0);
  SetChoice(1, 2, $02, $06, $00);
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 1, 'a class configuration over a vendor one');
  CheckNumber(ChooseUsbConfiguration($FF, Choices, 2), 0, 'a vendor device: its first');
  SetChoice(0, 1, $01, $01, $20);
  SetChoice(1, 2, $01, $01, $30);
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 1, 'audio: the UAC3 configuration');
  SetChoice(1, 2, $01, $01, $20);
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 0, 'audio without UAC3: the first');
end;

procedure TestRndis;
var
  Buffer: array[0..1100] of Byte;
  Length: LongWord;
  Filter: array[0..3] of Byte;
  Offset, AnswerLength: LongWord;
  Batch: array[0..299] of Byte;
  Position: Integer;
begin
  FillChar(Buffer, SizeOf(Buffer), $AA);
  Length := BuildRndisInit(@Buffer[0], 7, 2048);
  CheckNumber(Length, 24, 'RNDIS_MSG_INIT is 24 bytes');
  CheckNumber(ReadLe32(@Buffer[0]), 2, 'its type');
  CheckNumber(ReadLe32(@Buffer[4]), 24, 'its length');
  CheckNumber(ReadLe32(@Buffer[8]), 7, 'its request id');
  CheckNumber(ReadLe32(@Buffer[12]), 1, 'version 1');
  CheckNumber(ReadLe32(@Buffer[16]), 0, '.0');
  CheckNumber(ReadLe32(@Buffer[20]), 2048, 'the receive size');
  Length := BuildRndisQuery(@Buffer[0], 8, RndisOidPhysicalMedium, 4);
  CheckNumber(Length, 32, 'a query with 4 bytes of payload');
  CheckNumber(ReadLe32(@Buffer[12]), $00010202, 'OID_GEN_PHYSICAL_MEDIUM');
  CheckNumber(ReadLe32(@Buffer[16]), 4, 'its in length');
  CheckNumber(ReadLe32(@Buffer[20]), 20, 'its offset');
  CheckNumber(Buffer[28], 0, 'the payload zeroed');
  WriteLe32(@Filter[0], RndisDefaultFilter);
  Length := BuildRndisSet(@Buffer[0], 9, RndisOidCurrentPacketFilter, @Filter[0], 4);
  CheckNumber(Length, 32, 'the filter set');
  CheckNumber(ReadLe32(@Buffer[4]), 32, 'msg_len 4 + 28');
  CheckNumber(ReadLe32(@Buffer[20]), 20, 'offset sizeof - 8');
  CheckNumber(ReadLe32(@Buffer[28]), $2D, 'RNDIS_DEFAULT_FILTER');
  CheckNumber(BuildRndisHalt(@Buffer[0]), 12, 'a halt is 12 bytes');
  { Replies. }
  FillChar(Buffer, SizeOf(Buffer), 0);
  WriteLe32(@Buffer[0], RndisMessageInit or RndisMessageCompletion);
  WriteLe32(@Buffer[4], 52);
  WriteLe32(@Buffer[8], 7);
  CheckNumber(CheckRndisReply(@Buffer[0], 52, RndisMessageInit, 7), 1, 'INIT_C with success');
  CheckNumber(CheckRndisReply(@Buffer[0], 52, RndisMessageInit, 6), 0, 'another id: polled again');
  WriteLe32(@Buffer[12], $C0000001);
  CheckNumber(CheckRndisReply(@Buffer[0], 52, RndisMessageInit, 7), -1, 'a failure status');
  WriteLe32(@Buffer[0], RndisMessageIndicate);
  CheckNumber(CheckRndisReply(@Buffer[0], 52, RndisMessageInit, 7), 0, 'an indication: polled again');
  WriteLe32(@Buffer[0], RndisMessageQuery or RndisMessageCompletion);
  WriteLe32(@Buffer[16], 6);
  WriteLe32(@Buffer[20], 16);
  Check(RndisQueryAnswer(@Buffer[0], Offset, AnswerLength), 'a query reply');
  CheckNumber(Offset, 24, 'the answer counts from request_id');
  CheckNumber(AnswerLength, 6, 'of 6 bytes');
  WriteLe32(@Buffer[20], 1020);
  Check(not RndisQueryAnswer(@Buffer[0], Offset, AnswerLength), 'an answer past the buffer');
  { Data: two packets batched, then one. }
  FillChar(Batch, SizeOf(Batch), 0);
  BuildRndisDataHeader(@Batch[0], 60);
  Batch[44] := $11;
  Position := 44 + 60;
  BuildRndisDataHeader(@Batch[Position], 70);
  Batch[Position + 44] := $22;
  CheckNumber(ReadLe32(@Batch[8]), 36, 'data_offset 36');
  CheckNumber(ReadLe32(@Batch[4]), 104, 'msg_len 44 + 60');
  ReceivedCount := 0;
  Check(TakeRndisPackets(@Batch[0], Position + 44 + 70, @Collect, nil), 'a batch taken');
  CheckNumber(ReceivedCount, 2, 'two frames');
  CheckNumber(Received[0], 60, 'the first of 60 bytes');
  CheckNumber(ReceivedFirst[0], $11, 'its data');
  CheckNumber(Received[1], 70, 'the second of 70');
  CheckNumber(ReceivedFirst[1], $22, 'its data');
  ReceivedCount := 0;
  Check(TakeRndisPackets(@Batch[0], 104, @Collect, nil), 'a single packet');
  CheckNumber(ReceivedCount, 1, 'one frame');
  ReceivedCount := 0;
  WriteLe32(@Batch[0], RndisMessageIndicate);
  Check(not TakeRndisPackets(@Batch[0], 104, @Collect, nil), 'not a packet message');
  CheckNumber(ReceivedCount, 0, 'nothing delivered');
  Check(not TakeRndisPackets(@Batch[0], 40, @Collect, nil), 'shorter than the hard header');
end;

procedure TestNcm(Prefer32: Boolean);
var
  Parameters: array[0..27] of Byte;
  State: TNcmState;
  Format: Integer;
  Frame1: array[0..59] of Byte;
  Frame2: array[0..99] of Byte;
  Frames: array[0..1] of TNcmFrame;
  Block: array[0..16999] of Byte;
  Length: LongWord;
  Taken: Integer;
  Flags: LongWord;
  What: string;
begin
  if Prefer32 then
  begin
    Flags := NcmFlagPreferNtb32;
    What := 'NTB32: ';
  end
  else
  begin
    Flags := 0;
    What := 'NTB16: ';
  end;
  { An RTL8156's NTB parameters: both formats, 32 KiB each way,
    divisor 4, alignment 4, no datagram limit. }
  FillChar(Parameters, SizeOf(Parameters), 0);
  WriteLe16(@Parameters[0], 28);
  WriteLe16(@Parameters[2], NcmNtb16Supported or NcmNtb32Supported);
  WriteLe32(@Parameters[4], 32768);
  WriteLe16(@Parameters[8], 4);
  WriteLe16(@Parameters[12], 4);
  WriteLe32(@Parameters[16], 32768);
  WriteLe16(@Parameters[20], 4);
  WriteLe16(@Parameters[22], 0);
  WriteLe16(@Parameters[24], 4);
  WriteLe16(@Parameters[26], 0);
  Format := StartNcmState(State, @Parameters[0], Flags, False);
  if Prefer32 then
  begin
    CheckNumber(Format, NcmNtb32Format, What + 'SET_NTB_FORMAT 32');
    CheckNumber(State.MaximumNdpSize, 16 + 41 * 8, What + 'the NDP for 40 datagrams');
  end
  else
  begin
    CheckNumber(Format, NcmNtb16Format, What + 'SET_NTB_FORMAT 16');
    CheckNumber(State.MaximumNdpSize, 8 + 41 * 4, What + 'the NDP for 40 datagrams');
  end;
  CheckNumber(State.TxMaximumDatagrams, 40, What + 'wNtbOutMaxDatagrams 0 means 40');
  SetUpNcmSizes(State, 512, 1514);
  CheckNumber(State.RxMaximum, 16384, What + 'rx_max: the 16 KiB default');
  CheckNumber(State.TxMaximum, 16385, What + 'tx_max: 16 KiB and a pad byte (a packet multiple)');
  CheckNumber(State.MinimumTxPacket, 16385 - 3 * 512, What + 'min_tx_pkt: three packets short');
  CheckNumber(State.TxRemainder, 2, What + 'the remainder after the Ethernet header');
  CheckNumber(State.TxModulus, 4, What + 'the divisor');
  CheckNumber(State.MaximumDatagramSize, 1514, What + 'the datagram size');
  FillChar(Frame1, SizeOf(Frame1), $31);
  FillChar(Frame2, SizeOf(Frame2), $32);
  Frames[0].Data := @Frame1[0];
  Frames[0].Length := SizeOf(Frame1);
  Frames[1].Data := @Frame2[0];
  Frames[1].Length := SizeOf(Frame2);
  Length := BuildNcmBlock(State, @Block[0], Frames, 2, 512, 0, Taken);
  CheckNumber(Taken, 2, What + 'both frames in the block');
  if Prefer32 then
  begin
    CheckNumber(ReadLe32(@Block[0]), NcmNth32Signature, What + 'ncmh');
    CheckNumber(ReadLe32(@Block[12]), 16, What + 'the NDP after the header');
    CheckNumber(ReadLe32(@Block[16]), NcmNdp32NoCrcSignature, What + 'ncm0');
    CheckNumber(ReadLe16(@Block[20]), 16 + 3 * 8, What + 'its length: two entries and the end');
    { NDP 16..360, the first frame aligned to 4n + 2. }
    CheckNumber(ReadLe32(@Block[32]), 362, What + 'the first datagram''s index');
    CheckNumber(ReadLe32(@Block[36]), 60, What + 'its length');
    CheckNumber(ReadLe32(@Block[40]), 426, What + 'the second''s index');
    CheckNumber(Length, 526, What + 'the block''s length');
    CheckNumber(ReadLe32(@Block[8]), Length, What + 'dwBlockLength');
  end
  else
  begin
    CheckNumber(ReadLe32(@Block[0]), NcmNth16Signature, What + 'NCMH');
    CheckNumber(ReadLe16(@Block[4]), 12, What + 'wHeaderLength');
    CheckNumber(ReadLe16(@Block[10]), 12, What + 'the NDP after the header');
    CheckNumber(ReadLe32(@Block[12]), NcmNdp16NoCrcSignature, What + 'NCM0');
    CheckNumber(ReadLe16(@Block[16]), 8 + 3 * 4, What + 'its length: two entries and the end');
    CheckNumber(ReadLe16(@Block[20]), 186, What + 'the first datagram''s index');
    CheckNumber(ReadLe16(@Block[22]), 60, What + 'its length');
    CheckNumber(ReadLe16(@Block[24]), 250, What + 'the second''s index');
    CheckNumber(ReadLe16(@Block[26]), 100, What + 'its length');
    CheckNumber(ReadLe16(@Block[28]), 0, What + 'the end entry');
    CheckNumber(Length, 350, What + 'the block''s length (not padded under min_tx_pkt)');
    CheckNumber(ReadLe16(@Block[8]), Length, What + 'wBlockLength');
  end;
  CheckNumber(State.TxSequence, 1, What + 'the sequence counted');
  ReceivedCount := 0;
  Check(TakeNcmBlock(State, @Block[0], Length, @Collect, nil), What + 'the block taken apart');
  CheckNumber(ReceivedCount, 2, What + 'two datagrams');
  CheckNumber(Received[0], 60, What + 'the first');
  CheckNumber(ReceivedFirst[0], $31, What + 'its data');
  CheckNumber(Received[1], 100, What + 'the second');
  CheckNumber(ReceivedFirst[1], $32, What + 'its data');
  Block[0] := 0;
  Check(not TakeNcmBlock(State, @Block[0], Length, @Collect, nil), What + 'a bad signature');
end;

procedure TestNcmPadding;
var
  Parameters: array[0..27] of Byte;
  State: TNcmState;
  Frames: array[0..15] of TNcmFrame;
  Frame: array[0..1513] of Byte;
  Block: array[0..16999] of Byte;
  Index, Taken: Integer;
  Length: LongWord;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  WriteLe16(@Parameters[2], NcmNtb16Supported);
  WriteLe32(@Parameters[4], 16384);
  WriteLe32(@Parameters[16], 16384);
  StartNcmState(State, @Parameters[0], 0, False);
  SetUpNcmSizes(State, 512, 1514);
  CheckNumber(State.TxMaximum, 16384, 'dwNtbOutMaxSize itself: no pad byte');
  FillChar(Frame, SizeOf(Frame), 1);
  for Index := 0 to High(Frames) do
  begin
    Frames[Index].Data := @Frame[0];
    Frames[Index].Length := SizeOf(Frame);
  end;
  Length := BuildNcmBlock(State, @Block[0], Frames, 16, 512, 0, Taken);
  CheckNumber(Taken, 10, 'ten full frames fit 16 KiB');
  CheckNumber(Length, 16384, 'past min_tx_pkt: padded to the full block');
  Length := BuildNcmBlock(State, @Block[0], Frames, 16, 512, UsbNetFlagSendZlp, Taken);
  Check(Length < 16384, 'FLAG_SEND_ZLP: not padded');
end;

procedure TestUsbNet;
begin
  TestDescriptors;
  TestUsbNetRules;
  TestConfigurationChoice;
  TestRndis;
  TestNcm(False);
  TestNcm(True);
  TestNcmPadding;
end;

end.
