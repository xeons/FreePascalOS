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
  DisplayPort MST sideband messages and bandwidth arithmetic, translated
  from Linux 7.3.7's drm_dp_mst_topology.c and drm_dp_helper.c (MIT):
  the header and body CRCs (drm_dp_msg_header_crc4, poly 0x13 over
  nibbles; drm_dp_msg_data_crc4, poly 0xD5 over bytes), the header
  encoding with the relative address (RAD), the request bodies
  (drm_dp_encode_sideband_req), the up reply, the reply and up request
  parsers, a 48-byte chunk of a message (process_single_tx_qlock) and the
  receive side's assembly of chunks (drm_dp_sideband_msg_set_header,
  drm_dp_sideband_append_payload); PBN for a mode (drm_dp_calc_pbn_mode
  with drm_dp_bw_overhead), the VC payload bandwidth of a time slot
  (drm_dp_get_vc_payload_bw), the slot counts of a link encoding
  (drm_dp_mst_update_slots) and the slots a PBN takes
  (drm_dp_atomic_find_time_slots).

  Pure: the topology manager (Graphics.DpMstTopology) sends what this
  builds over AUX; make dp-mst-test checks it.
}
unit Graphics.DpMstMessages;

{$mode objfpc}

interface

const
  { DPCD (drm_dp.h). }
  DpcdMstmCapability = $021;
  DpMstCapable = $01;
  DpSingleStreamSidebandMessage = $02;
  DpcdGuid = $030;
  DpcdMstmControl = $111;
  DpMstEnable = $01;
  DpUpRequestEnable = $02;
  DpUpstreamIsSource = $04;
  DpcdPayloadAllocateSet = $1C0;
  DpcdPayloadTableUpdateStatus = $2C0;
  DpPayloadTableUpdated = $01;
  DpPayloadActHandled = $02;
  DpcdSidebandDownRequest = $1000;
  DpcdSidebandUpReply = $1200;
  DpcdSidebandDownReply = $1400;
  DpcdSidebandUpRequest = $1600;
  DpcdSinkCountEsi = $2002;
  DpcdDeviceServiceIrqVectorEsi0 = $2003;
  DpDownReplyMessageReady = $10;
  DpUpRequestMessageReady = $20;

  { Request types. }
  DpGetMessageTransactionVersion = $00;
  DpLinkAddress = $01;
  DpConnectionStatusNotify = $02;
  DpEnumPathResources = $10;
  DpAllocatePayload = $11;
  DpQueryPayload = $12;
  DpResourceStatusNotify = $13;
  DpClearPayloadIdTable = $14;
  DpRemoteDpcdRead = $20;
  DpRemoteDpcdWrite = $21;
  DpRemoteI2cRead = $22;
  DpRemoteI2cWrite = $23;
  DpPowerUpPhy = $24;
  DpPowerDownPhy = $25;
  DpSinkEventNotify = $30;
  DpQueryStreamEncryptionStatus = $38;
  DpSidebandReplyAck = 0;
  DpSidebandReplyNak = 1;
  { NAK reasons. }
  DpNakWriteFailure = $01;
  DpNakInvalidRead = $02;
  DpNakCrcFailure = $03;
  DpNakBadParameter = $04;
  DpNakDefer = $05;
  DpNakLinkFailure = $06;
  DpNakNoResources = $07;
  DpNakDpcdFail = $08;
  DpNakI2cNak = $09;
  DpNakAllocateFail = $0A;
  { Peer device types. }
  DpPeerDeviceNone = 0;
  DpPeerDeviceSourceOrSst = 1;
  DpPeerDeviceMstBranching = 2;
  DpPeerDeviceSstSink = 3;
  DpPeerDeviceDpLegacyConverter = 4;

  DpMaximumSdpStreams = 16;
  DpRemoteI2cReadMaximumTransactions = 4;
  DpSidebandChunkBytes = 48;
  DpSidebandMessageBytes = 256;
  DpMaximumLinkAddressPorts = 16;

  { drm_dp_bw_overhead's flags. }
  DpOverheadMst = $01;
  DpOverheadUhbr = $02;
  DpOverheadSscReferenceClock = $04;
  DpOverheadFec = $08;
  { DP_CAP_ANSI_128B132B. }
  DpCapAnsi128b132b = $02;

type
  TDpGuid = array[0..15] of Byte;

  TDpSidebandHeader = record
    Lct: Byte;
    Lcr: Byte;
    Rad: array[0..7] of Byte;
    Broadcast: Boolean;
    PathMessage: Boolean;
    MessageLength: Byte;
    Somt: Boolean;
    Eomt: Boolean;
    SequenceNumber: Byte;
  end;

  TDpI2cTransaction = record
    DeviceId: Byte;
    ByteCount: Byte;
    Bytes: PByte;
    NoStopBit: Boolean;
    TransactionDelay: Byte;
  end;

  { drm_dp_sideband_msg_req_body: the fields of the type in use. }
  TDpSidebandRequest = record
    RequestType: Byte;
    PortNumber: Byte;
    { ALLOCATE_PAYLOAD, QUERY_PAYLOAD. }
    Vcpi: Byte;
    Pbn: Word;
    SdpStreamCount: Byte;
    SdpStreamSinks: array[0..DpMaximumSdpStreams - 1] of Byte;
    { REMOTE_DPCD_READ / WRITE. }
    DpcdAddress: LongWord;
    ByteCount: Byte;
    Bytes: PByte;
    { REMOTE_I2C_READ / WRITE. }
    TransactionCount: Byte;
    Transactions: array[0..DpRemoteI2cReadMaximumTransactions - 1] of TDpI2cTransaction;
    ReadDeviceId: Byte;
    ReadByteCount: Byte;
    WriteDeviceId: Byte;
    { QUERY_STREAM_ENC_STATUS. }
    StreamId: Byte;
    ClientId: array[0..6] of Byte;
    StreamEvent: Byte;
    ValidStreamEvent: Boolean;
    StreamBehavior: Byte;
    ValidStreamBehavior: Boolean;
  end;

  TDpLinkAddressPort = record
    InputPort: Boolean;
    PeerDeviceType: Byte;
    PortNumber: Byte;
    MessageCapable: Boolean;
    DisplayPortPlugged: Boolean;
    LegacyPlugged: Boolean;
    DpcdRevision: Byte;
    PeerGuid: TDpGuid;
    SdpStreams: Byte;
    SdpStreamSinks: Byte;
  end;

  { drm_dp_sideband_msg_reply_body. }
  TDpSidebandReply = record
    ReplyType: Byte;
    RequestType: Byte;
    { NAK. }
    NakGuid: TDpGuid;
    NakReason: Byte;
    NakData: Byte;
    { LINK_ADDRESS. }
    Guid: TDpGuid;
    PortCount: Byte;
    Ports: array[0..DpMaximumLinkAddressPorts - 1] of TDpLinkAddressPort;
    { The others. }
    PortNumber: Byte;
    ByteCount: Byte;
    Bytes: array[0..255] of Byte;
    FecCapable: Boolean;
    FullPayloadBandwidth: Word;
    AvailablePayloadBandwidth: Word;
    Vcpi: Byte;
    AllocatedPbn: Word;
    { QUERY_STREAM_ENC_STATUS. }
    StreamId: Byte;
    ReplySigned: Boolean;
    Hdcp1xPresent: Boolean;
    Hdcp2xPresent: Boolean;
    QueryCapablePresent: Boolean;
    LegacyPresent: Boolean;
    UnauthorizablePresent: Boolean;
    AuthenticationCompleted: Boolean;
    EncryptionEnabled: Boolean;
    RepeaterPresent: Boolean;
    EncryptionState: Byte;
  end;

  { An up request: CONNECTION_STATUS_NOTIFY or RESOURCE_STATUS_NOTIFY. }
  TDpUpRequest = record
    RequestType: Byte;
    PortNumber: Byte;
    Guid: TDpGuid;
    LegacyPlugged: Boolean;
    DisplayPortPlugged: Boolean;
    MessageCapable: Boolean;
    InputPort: Boolean;
    PeerDeviceType: Byte;
    AvailablePbn: Word;
  end;

  { A message to send, as drm_dp_sideband_msg_tx. }
  TDpSidebandTransmit = record
    Message: array[0..DpSidebandMessageBytes - 1] of Byte;
    Length: LongInt;
    Offset: LongInt;
    PathMessage: Boolean;
    { The destination branch. }
    Lct: Byte;
    Rad: array[0..7] of Byte;
  end;

  { drm_dp_sideband_msg_rx. }
  TDpSidebandReceive = record
    Chunk: array[0..DpSidebandChunkBytes - 1] of Byte;
    Message: array[0..DpSidebandMessageBytes - 1] of Byte;
    ChunkIndex: Byte;
    ChunkLength: Byte;
    ChunkHeaderLength: Byte;
    Length: LongInt;
    HaveSomt: Boolean;
    HaveEomt: Boolean;
    InitialHeader: TDpSidebandHeader;
  end;

function DpHeaderCrc4(Data: PByte; NibbleCount: LongInt): Byte;
function DpDataCrc4(Data: PByte; ByteCount: LongInt): Byte;
function DpSidebandHeaderSize(Lct: Byte): LongInt;
{ The header's bytes into Buffer (its CRC in the last nibble); the length. }
function EncodeDpSidebandHeader(constref Header: TDpSidebandHeader; Buffer: PByte): LongInt;
function DecodeDpSidebandHeader(out Header: TDpSidebandHeader; Buffer: PByte; BufferLength: LongInt;
  out HeaderLength: Byte): Boolean;
procedure EncodeDpSidebandRequest(constref Request: TDpSidebandRequest; var Transmit: TDpSidebandTransmit);
{ drm_dp_decode_sideband_req: False (EINVAL, ENOMEM) when it can't. The
  bytes of DPCD and I2C writes point into Transmit. }
function DecodeDpSidebandRequest(constref Transmit: TDpSidebandTransmit; out Request: TDpSidebandRequest): Boolean;
{ An ACK up reply to a request type. }
procedure EncodeDpUpReply(RequestType: Byte; var Transmit: TDpSidebandTransmit);
{ The requests the manager sends (build_*). }
procedure BuildDpLinkAddress(var Transmit: TDpSidebandTransmit);
procedure BuildDpClearPayloadIdTable(var Transmit: TDpSidebandTransmit);
procedure BuildDpEnumPathResources(var Transmit: TDpSidebandTransmit; PortNumber: Byte);
procedure BuildDpAllocatePayload(var Transmit: TDpSidebandTransmit; PortNumber, Vcpi: Byte; Pbn: Word;
  SdpStreams: Byte);
procedure BuildDpPowerUpDownPhy(var Transmit: TDpSidebandTransmit; PortNumber: Byte; PowerUp: Boolean);
procedure BuildDpDpcdRead(var Transmit: TDpSidebandTransmit; PortNumber: Byte; Offset: LongWord; Count: Byte);
procedure BuildDpDpcdWrite(var Transmit: TDpSidebandTransmit; PortNumber: Byte; Offset: LongWord; Count: Byte;
  Bytes: PByte);
{ set_hdr_from_dst_qlock and one chunk of process_single_tx_qlock: the
  chunk's bytes into Chunk (up to 48), the length; Transmit.Offset moves
  on. Done says the message is all sent. }
function NextDpSidebandChunk(var Transmit: TDpSidebandTransmit; Chunk: PByte; out Done: Boolean): LongInt;
procedure ResetDpSidebandReceive(out Receive: TDpSidebandReceive);
function SetDpSidebandReceiveHeader(var Receive: TDpSidebandReceive; constref Header: TDpSidebandHeader;
  HeaderLength: Byte): Boolean;
function AppendDpSidebandPayload(var Receive: TDpSidebandReceive; Data: PByte; Length: LongInt): Boolean;
function ParseDpSidebandReply(constref Receive: TDpSidebandReceive; out Reply: TDpSidebandReply): Boolean;
function ParseDpUpRequest(constref Receive: TDpSidebandReceive; out Request: TDpUpRequest): Boolean;

{ drm_dp_calculate_rad: the child branch's RAD behind a port; its LCT. }
function DpCalculateRad(ParentLct: Byte; constref ParentRad: array of Byte; PortNumber: Byte;
  out Rad: array of Byte): Byte;
function DpUfpNumberAtLct(Lct: Byte; constref Rad: array of Byte): Byte;
function DpIsEndDevice(PeerDeviceType: Byte; MessageCapable: Boolean): Boolean;

function DpBandwidthOverhead(LaneCount, Hactive, DscSliceCount, BppX16: LongInt; Flags: LongWord): LongInt;
function DpChannelCodingEfficiency(IsUhbr: Boolean): LongInt;
function DpIsUhbrRate(LinkRate: LongInt): Boolean;
function DpCalculatePbnMode(Clock, BppX16: LongInt): LongInt;
{ 20.12 fixed point. }
function DpVcPayloadBandwidth(LinkRate, LaneCount: LongInt): LongWord;
procedure DpMstUpdateSlots(LinkEncodingCapability: Byte; out TotalSlots, StartSlot: LongInt);
{ DIV_ROUND_UP(dfixed_const(pbn), pbn_div.full). }
function DpTimeSlotsForPbn(Pbn: LongInt; PbnDivider: LongWord): LongInt;

implementation

uses
  Runtime.Memory;

function DpHeaderCrc4(Data: PByte; NibbleCount: LongInt): Byte;
var
  BitMask: Byte;
  BitShift: LongInt;
  Index: LongInt;
  Bits: LongInt;
  Remainder: Byte;
begin
  BitMask := $80;
  BitShift := 7;
  Index := 0;
  Bits := NibbleCount * 4;
  Remainder := 0;
  while Bits <> 0 do
  begin
    Dec(Bits);
    Remainder := Byte(Remainder shl 1);
    Remainder := Remainder or ((Data[Index] and BitMask) shr BitShift);
    BitMask := BitMask shr 1;
    Dec(BitShift);
    if BitMask = 0 then
    begin
      BitMask := $80;
      BitShift := 7;
      Inc(Index);
    end;
    if (Remainder and $10) = $10 then
      Remainder := Remainder xor $13;
  end;
  Bits := 4;
  while Bits <> 0 do
  begin
    Dec(Bits);
    Remainder := Byte(Remainder shl 1);
    if (Remainder and $10) <> 0 then
      Remainder := Remainder xor $13;
  end;
  Result := Remainder;
end;

function DpDataCrc4(Data: PByte; ByteCount: LongInt): Byte;
var
  BitMask: Byte;
  BitShift: LongInt;
  Index: LongInt;
  Bits: LongInt;
  Remainder: Word;
begin
  BitMask := $80;
  BitShift := 7;
  Index := 0;
  Bits := ByteCount * 8;
  Remainder := 0;
  while Bits <> 0 do
  begin
    Dec(Bits);
    Remainder := Word(Remainder shl 1);
    Remainder := Remainder or ((Data[Index] and BitMask) shr BitShift);
    BitMask := BitMask shr 1;
    Dec(BitShift);
    if BitMask = 0 then
    begin
      BitMask := $80;
      BitShift := 7;
      Inc(Index);
    end;
    if (Remainder and $100) = $100 then
      Remainder := Remainder xor $D5;
  end;
  Bits := 8;
  while Bits <> 0 do
  begin
    Dec(Bits);
    Remainder := Word(Remainder shl 1);
    if (Remainder and $100) <> 0 then
      Remainder := Remainder xor $D5;
  end;
  Result := Remainder and $FF;
end;

function DpSidebandHeaderSize(Lct: Byte): LongInt;
begin
  Result := 3 + Lct div 2;
end;

function EncodeDpSidebandHeader(constref Header: TDpSidebandHeader; Buffer: PByte): LongInt;
var
  Index: LongInt;
  RadIndex: LongInt;
  Crc: Byte;
begin
  Index := 0;
  Buffer[Index] := ((Header.Lct and $F) shl 4) or (Header.Lcr and $F);
  Inc(Index);
  for RadIndex := 0 to LongInt(Header.Lct div 2) - 1 do
  begin
    Buffer[Index] := Header.Rad[RadIndex];
    Inc(Index);
  end;
  Buffer[Index] := (Byte(Ord(Header.Broadcast)) shl 7) or (Byte(Ord(Header.PathMessage)) shl 6) or
    (Header.MessageLength and $3F);
  Inc(Index);
  Buffer[Index] := (Byte(Ord(Header.Somt)) shl 7) or (Byte(Ord(Header.Eomt)) shl 6) or
    ((Header.SequenceNumber and 1) shl 4);
  Inc(Index);
  Crc := DpHeaderCrc4(Buffer, Index * 2 - 1);
  Buffer[Index - 1] := Buffer[Index - 1] or (Crc and $F);
  Result := Index;
end;

function DecodeDpSidebandHeader(out Header: TDpSidebandHeader; Buffer: PByte; BufferLength: LongInt;
  out HeaderLength: Byte): Boolean;
var
  Length: LongInt;
  Crc: Byte;
  Index: LongInt;
  RadIndex: LongInt;
begin
  ZeroMemory(@Header, SizeOf(Header));
  HeaderLength := 0;
  if Buffer[0] = 0 then
    Exit(False);
  Length := 3 + ((Buffer[0] and $F0) shr 4) div 2;
  if Length > BufferLength then
    Exit(False);
  Crc := DpHeaderCrc4(Buffer, Length * 2 - 1);
  if (Crc and $F) <> (Buffer[Length - 1] and $F) then
    Exit(False);
  Header.Lct := (Buffer[0] and $F0) shr 4;
  Header.Lcr := Buffer[0] and $F;
  Index := 1;
  for RadIndex := 0 to LongInt(Header.Lct div 2) - 1 do
  begin
    Header.Rad[RadIndex] := Buffer[Index];
    Inc(Index);
  end;
  Header.Broadcast := ((Buffer[Index] shr 7) and 1) <> 0;
  Header.PathMessage := ((Buffer[Index] shr 6) and 1) <> 0;
  Header.MessageLength := Buffer[Index] and $3F;
  { At least the body CRC. }
  if Header.MessageLength < 1 then
    Exit(False);
  Inc(Index);
  Header.Somt := ((Buffer[Index] shr 7) and 1) <> 0;
  Header.Eomt := ((Buffer[Index] shr 6) and 1) <> 0;
  Header.SequenceNumber := (Buffer[Index] shr 4) and 1;
  Inc(Index);
  HeaderLength := Index;
  Result := True;
end;

procedure PutByte(var Transmit: TDpSidebandTransmit; var Index: LongInt; Value: Byte);
begin
  if Index <= High(Transmit.Message) then
    Transmit.Message[Index] := Value;
  Inc(Index);
end;

procedure PutBytes(var Transmit: TDpSidebandTransmit; var Index: LongInt; Bytes: PByte; Count: LongInt);
var
  Position: LongInt;
begin
  for Position := 0 to Count - 1 do
    PutByte(Transmit, Index, Bytes[Position]);
end;

procedure EncodeDpSidebandRequest(constref Request: TDpSidebandRequest; var Transmit: TDpSidebandTransmit);
var
  Index: LongInt;
  Stream: LongInt;
  Value: Byte;
begin
  Index := 0;
  PutByte(Transmit, Index, Request.RequestType and $7F);
  case Request.RequestType of
    DpEnumPathResources, DpPowerDownPhy, DpPowerUpPhy:
      PutByte(Transmit, Index, (Request.PortNumber and $F) shl 4);
    DpAllocatePayload:
      begin
        PutByte(Transmit, Index, ((Request.PortNumber and $F) shl 4) or (Request.SdpStreamCount and $F));
        PutByte(Transmit, Index, Request.Vcpi and $7F);
        PutByte(Transmit, Index, Request.Pbn shr 8);
        PutByte(Transmit, Index, Request.Pbn and $FF);
        for Stream := 0 to LongInt(Request.SdpStreamCount div 2) - 1 do
          PutByte(Transmit, Index, ((Request.SdpStreamSinks[Stream * 2] and $F) shl 4) or
            (Request.SdpStreamSinks[Stream * 2 + 1] and $F));
        if (Request.SdpStreamCount and 1) <> 0 then
          PutByte(Transmit, Index, (Request.SdpStreamSinks[Request.SdpStreamCount - 1] and $F) shl 4);
      end;
    DpQueryPayload:
      begin
        PutByte(Transmit, Index, (Request.PortNumber and $F) shl 4);
        PutByte(Transmit, Index, Request.Vcpi and $7F);
      end;
    DpRemoteDpcdRead, DpRemoteDpcdWrite:
      begin
        PutByte(Transmit, Index, ((Request.PortNumber and $F) shl 4) or
          (((Request.DpcdAddress and $F0000) shr 16) and $F));
        PutByte(Transmit, Index, (Request.DpcdAddress and $FF00) shr 8);
        PutByte(Transmit, Index, Request.DpcdAddress and $FF);
        PutByte(Transmit, Index, Request.ByteCount);
        if Request.RequestType = DpRemoteDpcdWrite then
          PutBytes(Transmit, Index, Request.Bytes, Request.ByteCount);
      end;
    DpRemoteI2cRead:
      begin
        PutByte(Transmit, Index, ((Request.PortNumber and $F) shl 4) or (Request.TransactionCount and $3));
        for Stream := 0 to LongInt(Request.TransactionCount and $3) - 1 do
        begin
          PutByte(Transmit, Index, Request.Transactions[Stream].DeviceId and $7F);
          PutByte(Transmit, Index, Request.Transactions[Stream].ByteCount);
          PutBytes(Transmit, Index, Request.Transactions[Stream].Bytes, Request.Transactions[Stream].ByteCount);
          PutByte(Transmit, Index, ((Byte(Ord(Request.Transactions[Stream].NoStopBit)) and 1) shl 4) or
            (Request.Transactions[Stream].TransactionDelay and $F));
        end;
        PutByte(Transmit, Index, Request.ReadDeviceId and $7F);
        PutByte(Transmit, Index, Request.ReadByteCount);
      end;
    DpRemoteI2cWrite:
      begin
        PutByte(Transmit, Index, (Request.PortNumber and $F) shl 4);
        PutByte(Transmit, Index, Request.WriteDeviceId and $7F);
        PutByte(Transmit, Index, Request.ByteCount);
        PutBytes(Transmit, Index, Request.Bytes, Request.ByteCount);
      end;
    DpQueryStreamEncryptionStatus:
      begin
        PutByte(Transmit, Index, Request.StreamId);
        PutBytes(Transmit, Index, @Request.ClientId[0], SizeOf(Request.ClientId));
        Value := Request.StreamEvent and $3;
        if Request.ValidStreamEvent then
          Value := Value or $04;
        Value := Value or ((Request.StreamBehavior and $3) shl 3);
        if Request.ValidStreamBehavior then
          Value := Value or $20;
        PutByte(Transmit, Index, Value);
      end;
  end;
  Transmit.Length := Index;
end;

function DecodeDpSidebandRequest(constref Transmit: TDpSidebandTransmit; out Request: TDpSidebandRequest): Boolean;
var
  Buffer: PByte;
  Index: LongInt;
  Stream: LongInt;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Buffer := @Transmit.Message[0];
  Request.RequestType := Buffer[0] and $7F;
  Index := 1;
  Result := True;
  case Request.RequestType of
    DpEnumPathResources, DpPowerDownPhy, DpPowerUpPhy:
      Request.PortNumber := (Buffer[Index] shr 4) and $F;
    DpAllocatePayload:
      begin
        Request.SdpStreamCount := Buffer[Index] and $F;
        Request.PortNumber := (Buffer[Index] shr 4) and $F;
        Inc(Index);
        Request.Vcpi := Buffer[Index] and $7F;
        Inc(Index);
        Request.Pbn := Word(Buffer[Index] shl 8) or Buffer[Index + 1];
        Inc(Index, 2);
        for Stream := 0 to LongInt(Request.SdpStreamCount div 2) - 1 do
        begin
          Request.SdpStreamSinks[Stream * 2] := (Buffer[Index] shr 4) and $F;
          Request.SdpStreamSinks[Stream * 2 + 1] := Buffer[Index] and $F;
          Inc(Index);
        end;
        if (Request.SdpStreamCount and 1) <> 0 then
          Request.SdpStreamSinks[Request.SdpStreamCount - 1] := (Buffer[Index] shr 4) and $F;
      end;
    DpQueryPayload:
      begin
        Request.PortNumber := (Buffer[Index] shr 4) and $F;
        Inc(Index);
        Request.Vcpi := Buffer[Index] and $7F;
      end;
    DpRemoteDpcdRead, DpRemoteDpcdWrite:
      begin
        Request.PortNumber := (Buffer[Index] shr 4) and $F;
        Request.DpcdAddress := LongWord(Buffer[Index] and $F) shl 16;
        Inc(Index);
        Request.DpcdAddress := Request.DpcdAddress or (LongWord(Buffer[Index]) shl 8);
        Inc(Index);
        Request.DpcdAddress := Request.DpcdAddress or Buffer[Index];
        Inc(Index);
        Request.ByteCount := Buffer[Index];
        Inc(Index);
        if Request.RequestType = DpRemoteDpcdWrite then
          Request.Bytes := @Buffer[Index];
      end;
    DpRemoteI2cRead:
      begin
        Request.PortNumber := (Buffer[Index] shr 4) and $F;
        Request.TransactionCount := Buffer[Index] and $3;
        Inc(Index);
        for Stream := 0 to LongInt(Request.TransactionCount) - 1 do
        begin
          Request.Transactions[Stream].DeviceId := Buffer[Index] and $7F;
          Inc(Index);
          Request.Transactions[Stream].ByteCount := Buffer[Index];
          Inc(Index);
          Request.Transactions[Stream].Bytes := @Buffer[Index];
          Inc(Index, Request.Transactions[Stream].ByteCount);
          Request.Transactions[Stream].NoStopBit := ((Buffer[Index] shr 4) and 1) <> 0;
          Request.Transactions[Stream].TransactionDelay := Buffer[Index] and $F;
          Inc(Index);
        end;
        Request.ReadDeviceId := Buffer[Index] and $7F;
        Inc(Index);
        Request.ReadByteCount := Buffer[Index];
      end;
    DpRemoteI2cWrite:
      begin
        Request.PortNumber := (Buffer[Index] shr 4) and $F;
        Inc(Index);
        Request.WriteDeviceId := Buffer[Index] and $7F;
        Inc(Index);
        Request.ByteCount := Buffer[Index];
        Inc(Index);
        Request.Bytes := @Buffer[Index];
      end;
    DpQueryStreamEncryptionStatus:
      begin
        Request.StreamId := Buffer[Index];
        Inc(Index);
        CopyMemory(@Request.ClientId[0], @Buffer[Index], SizeOf(Request.ClientId));
        Inc(Index, SizeOf(Request.ClientId));
        Request.StreamEvent := Buffer[Index] and $3;
        Request.ValidStreamEvent := (Buffer[Index] and $04) <> 0;
        Request.StreamBehavior := (Buffer[Index] shr 3) and $3;
        Request.ValidStreamBehavior := (Buffer[Index] and $20) <> 0;
      end;
  end;
end;

procedure EncodeDpUpReply(RequestType: Byte; var Transmit: TDpSidebandTransmit);
begin
  { (reply_type & 1) << 7 | req_type, reply_type ACK. }
  Transmit.Message[0] := (DpSidebandReplyAck shl 7) or (RequestType and $7F);
  Transmit.Length := 1;
end;

procedure BuildDpLinkAddress(var Transmit: TDpSidebandTransmit);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpLinkAddress;
  EncodeDpSidebandRequest(Request, Transmit);
end;

procedure BuildDpClearPayloadIdTable(var Transmit: TDpSidebandTransmit);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpClearPayloadIdTable;
  EncodeDpSidebandRequest(Request, Transmit);
  Transmit.PathMessage := True;
end;

procedure BuildDpEnumPathResources(var Transmit: TDpSidebandTransmit; PortNumber: Byte);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpEnumPathResources;
  Request.PortNumber := PortNumber;
  EncodeDpSidebandRequest(Request, Transmit);
  Transmit.PathMessage := True;
end;

procedure BuildDpAllocatePayload(var Transmit: TDpSidebandTransmit; PortNumber, Vcpi: Byte; Pbn: Word;
  SdpStreams: Byte);
var
  Request: TDpSidebandRequest;
  Stream: LongInt;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpAllocatePayload;
  Request.PortNumber := PortNumber;
  Request.Vcpi := Vcpi;
  Request.Pbn := Pbn;
  if SdpStreams > DpMaximumSdpStreams then
    SdpStreams := DpMaximumSdpStreams;
  Request.SdpStreamCount := SdpStreams;
  { drm_dp_payload_send_msg: sinks[i] = i. }
  for Stream := 0 to LongInt(SdpStreams) - 1 do
    Request.SdpStreamSinks[Stream] := Stream;
  EncodeDpSidebandRequest(Request, Transmit);
  Transmit.PathMessage := True;
end;

procedure BuildDpPowerUpDownPhy(var Transmit: TDpSidebandTransmit; PortNumber: Byte; PowerUp: Boolean);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  if PowerUp then
    Request.RequestType := DpPowerUpPhy
  else
    Request.RequestType := DpPowerDownPhy;
  Request.PortNumber := PortNumber;
  EncodeDpSidebandRequest(Request, Transmit);
  Transmit.PathMessage := True;
end;

procedure BuildDpDpcdRead(var Transmit: TDpSidebandTransmit; PortNumber: Byte; Offset: LongWord; Count: Byte);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpRemoteDpcdRead;
  Request.PortNumber := PortNumber;
  Request.DpcdAddress := Offset;
  Request.ByteCount := Count;
  EncodeDpSidebandRequest(Request, Transmit);
end;

procedure BuildDpDpcdWrite(var Transmit: TDpSidebandTransmit; PortNumber: Byte; Offset: LongWord; Count: Byte;
  Bytes: PByte);
var
  Request: TDpSidebandRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpRemoteDpcdWrite;
  Request.PortNumber := PortNumber;
  Request.DpcdAddress := Offset;
  Request.ByteCount := Count;
  Request.Bytes := Bytes;
  EncodeDpSidebandRequest(Request, Transmit);
end;

function NextDpSidebandChunk(var Transmit: TDpSidebandTransmit; Chunk: PByte; out Done: Boolean): LongInt;
var
  Header: TDpSidebandHeader;
  RequestType: Byte;
  Left: LongInt;
  Space: LongInt;
  ToSend: LongInt;
  Index: LongInt;
begin
  ZeroMemory(@Header, SizeOf(Header));
  { set_hdr_from_dst_qlock. }
  RequestType := Transmit.Message[0] and $7F;
  Header.Broadcast := (RequestType = DpConnectionStatusNotify) or (RequestType = DpResourceStatusNotify) or
    (RequestType = DpClearPayloadIdTable);
  Header.PathMessage := Transmit.PathMessage;
  if Header.Broadcast then
  begin
    Header.Lct := 1;
    Header.Lcr := 6;
  end
  else
  begin
    Header.Lct := Transmit.Lct;
    Header.Lcr := Transmit.Lct - 1;
  end;
  CopyMemory(@Header.Rad[0], @Transmit.Rad[0], Header.Lct div 2);
  Left := Transmit.Length - Transmit.Offset;
  Space := DpSidebandChunkBytes - 1 - DpSidebandHeaderSize(Header.Lct);
  ToSend := Left;
  if ToSend > Space then
    ToSend := Space;
  Header.Somt := Left = Transmit.Length;
  Header.Eomt := Space >= Left;
  Header.MessageLength := ToSend + 1;
  Index := EncodeDpSidebandHeader(Header, Chunk);
  CopyMemory(@Chunk[Index], @Transmit.Message[Transmit.Offset], ToSend);
  Chunk[Index + ToSend] := DpDataCrc4(@Chunk[Index], ToSend);
  Result := Index + ToSend + 1;
  Inc(Transmit.Offset, ToSend);
  Done := Transmit.Offset = Transmit.Length;
end;

procedure ResetDpSidebandReceive(out Receive: TDpSidebandReceive);
begin
  ZeroMemory(@Receive, SizeOf(Receive));
end;

function SetDpSidebandReceiveHeader(var Receive: TDpSidebandReceive; constref Header: TDpSidebandHeader;
  HeaderLength: Byte): Boolean;
begin
  { Out of order, or part of a failed transaction. }
  if not Header.Somt and not Receive.HaveSomt then
    Exit(False);
  Receive.ChunkIndex := 0;
  Receive.ChunkLength := Header.MessageLength;
  Receive.ChunkHeaderLength := HeaderLength;
  if Header.Somt and Receive.HaveSomt then
    Exit(False);
  if Header.Somt then
  begin
    Receive.InitialHeader := Header;
    Receive.HaveSomt := True;
  end;
  if Header.Eomt then
    Receive.HaveEomt := True;
  Result := True;
end;

function AppendDpSidebandPayload(var Receive: TDpSidebandReceive; Data: PByte; Length: LongInt): Boolean;
begin
  if (Receive.ChunkLength = 0) or (Receive.ChunkLength > SizeOf(Receive.Chunk)) or
     (Receive.ChunkIndex + Length > SizeOf(Receive.Chunk)) then
    Exit(False);
  CopyMemory(@Receive.Chunk[Receive.ChunkIndex], Data, Length);
  Inc(Receive.ChunkIndex, Length);
  if Receive.ChunkIndex >= Receive.ChunkLength then
  begin
    { A wrong CRC is only logged by Linux; the chunk is kept. }
    if Receive.Length + Receive.ChunkLength - 1 > SizeOf(Receive.Message) then
      Exit(False);
    CopyMemory(@Receive.Message[Receive.Length], @Receive.Chunk[0], Receive.ChunkLength - 1);
    Inc(Receive.Length, Receive.ChunkLength - 1);
  end;
  Result := True;
end;

function ParseLinkAddress(constref Receive: TDpSidebandReceive; var Reply: TDpSidebandReply): Boolean;
var
  Index: LongInt;
  PortIndex: LongInt;
  Port: ^TDpLinkAddressPort;
begin
  Result := False;
  Index := 1;
  CopyMemory(@Reply.Guid[0], @Receive.Message[Index], 16);
  Inc(Index, 16);
  Reply.PortCount := Receive.Message[Index] and $F;
  Inc(Index);
  if Index > Receive.Length then
    Exit;
  for PortIndex := 0 to LongInt(Reply.PortCount) - 1 do
  begin
    Port := @Reply.Ports[PortIndex];
    if (Receive.Message[Index] and $80) <> 0 then
      Port^.InputPort := True;
    Port^.PeerDeviceType := (Receive.Message[Index] shr 4) and $7;
    Port^.PortNumber := Receive.Message[Index] and $F;
    Inc(Index);
    if Index > Receive.Length then
      Exit;
    Port^.MessageCapable := ((Receive.Message[Index] shr 7) and 1) <> 0;
    Port^.DisplayPortPlugged := ((Receive.Message[Index] shr 6) and 1) <> 0;
    if not Port^.InputPort then
      Port^.LegacyPlugged := ((Receive.Message[Index] shr 5) and 1) <> 0;
    Inc(Index);
    if Index > Receive.Length then
      Exit;
    if not Port^.InputPort then
    begin
      Port^.DpcdRevision := Receive.Message[Index];
      Inc(Index);
      if Index > Receive.Length then
        Exit;
      CopyMemory(@Port^.PeerGuid[0], @Receive.Message[Index], 16);
      Inc(Index, 16);
      if Index > Receive.Length then
        Exit;
      Port^.SdpStreams := (Receive.Message[Index] shr 4) and $F;
      Port^.SdpStreamSinks := Receive.Message[Index] and $F;
      Inc(Index);
    end;
    if Index > Receive.Length then
      Exit;
  end;
  Result := True;
end;

function ParseBytesAck(constref Receive: TDpSidebandReceive; var Reply: TDpSidebandReply): Boolean;
var
  Index: LongInt;
begin
  Index := 1;
  Reply.PortNumber := Receive.Message[Index] and $F;
  Inc(Index);
  if Index > Receive.Length then
    Exit(False);
  Reply.ByteCount := Receive.Message[Index];
  Inc(Index);
  if Index + Reply.ByteCount > Receive.Length then
    Exit(False);
  CopyMemory(@Reply.Bytes[0], @Receive.Message[Index], Reply.ByteCount);
  Result := True;
end;

function ParseDpSidebandReply(constref Receive: TDpSidebandReceive; out Reply: TDpSidebandReply): Boolean;
var
  Message: PByte;
begin
  ZeroMemory(@Reply, SizeOf(Reply));
  Message := @Receive.Message[0];
  Reply.ReplyType := (Message[0] and $80) shr 7;
  Reply.RequestType := Message[0] and $7F;
  if Reply.ReplyType = DpSidebandReplyNak then
  begin
    CopyMemory(@Reply.NakGuid[0], @Message[1], 16);
    Reply.NakReason := Message[17];
    Reply.NakData := Message[18];
    Exit(False);
  end;
  case Reply.RequestType of
    DpLinkAddress:
      Result := ParseLinkAddress(Receive, Reply);
    DpQueryPayload:
      begin
        Reply.PortNumber := (Message[1] shr 4) and $F;
        Result := 2 + 2 <= Receive.Length;
        if Result then
          Reply.AllocatedPbn := Word(Message[2] shl 8) or Message[3];
      end;
    DpRemoteDpcdRead, DpRemoteI2cRead:
      Result := ParseBytesAck(Receive, Reply);
    DpRemoteDpcdWrite:
      begin
        Reply.PortNumber := Message[1] and $F;
        Result := 2 <= Receive.Length;
      end;
    DpRemoteI2cWrite, DpClearPayloadIdTable:
      Result := True;
    DpEnumPathResources:
      begin
        Reply.PortNumber := (Message[1] shr 4) and $F;
        Reply.FecCapable := (Message[1] and 1) <> 0;
        Result := (2 + 2 <= Receive.Length) and (4 + 2 <= Receive.Length);
        if 2 + 2 <= Receive.Length then
          Reply.FullPayloadBandwidth := Word(Message[2] shl 8) or Message[3];
        if Result then
          Reply.AvailablePayloadBandwidth := Word(Message[4] shl 8) or Message[5];
      end;
    DpAllocatePayload:
      begin
        Reply.PortNumber := (Message[1] shr 4) and $F;
        Result := False;
        if 2 > Receive.Length then
          Exit;
        Reply.Vcpi := Message[2];
        if 3 + 2 > Receive.Length then
          Exit;
        Reply.AllocatedPbn := Word(Message[3] shl 8) or Message[4];
        Result := True;
      end;
    DpPowerDownPhy, DpPowerUpPhy:
      begin
        Reply.PortNumber := (Message[1] shr 4) and $F;
        Result := 2 <= Receive.Length;
      end;
    DpQueryStreamEncryptionStatus:
      begin
        Reply.StreamId := Message[3];
        Reply.ReplySigned := (Message[2] and $01) <> 0;
        Reply.Hdcp1xPresent := (Message[2] and $10) <> 0;
        Reply.Hdcp2xPresent := (Message[2] and $08) <> 0;
        Reply.QueryCapablePresent := (Message[2] and $20) <> 0;
        Reply.LegacyPresent := (Message[2] and $40) <> 0;
        Reply.UnauthorizablePresent := (Message[2] and $80) <> 0;
        Reply.AuthenticationCompleted := (Message[1] and $08) <> 0;
        Reply.EncryptionEnabled := (Message[1] and $10) <> 0;
        Reply.RepeaterPresent := (Message[1] and $20) <> 0;
        Reply.EncryptionState := (Message[1] and $C0) shr 6;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

function ParseDpUpRequest(constref Receive: TDpSidebandReceive; out Request: TDpUpRequest): Boolean;
var
  Message: PByte;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Message := @Receive.Message[0];
  Request.RequestType := Message[0] and $7F;
  Result := False;
  case Request.RequestType of
    DpConnectionStatusNotify:
      begin
        Request.PortNumber := (Message[1] and $F0) shr 4;
        if 2 > Receive.Length then
          Exit;
        CopyMemory(@Request.Guid[0], @Message[2], 16);
        if 18 > Receive.Length then
          Exit;
        Request.LegacyPlugged := ((Message[18] shr 6) and 1) <> 0;
        Request.DisplayPortPlugged := ((Message[18] shr 5) and 1) <> 0;
        Request.MessageCapable := ((Message[18] shr 4) and 1) <> 0;
        Request.InputPort := ((Message[18] shr 3) and 1) <> 0;
        Request.PeerDeviceType := Message[18] and $7;
        Result := True;
      end;
    DpResourceStatusNotify:
      begin
        Request.PortNumber := (Message[1] and $F0) shr 4;
        if 2 > Receive.Length then
          Exit;
        CopyMemory(@Request.Guid[0], @Message[2], 16);
        if 18 > Receive.Length then
          Exit;
        Request.AvailablePbn := Word(Message[18] shl 8) or Message[19];
        Result := True;
      end;
  end;
end;

function DpCalculateRad(ParentLct: Byte; constref ParentRad: array of Byte; PortNumber: Byte;
  out Rad: array of Byte): Byte;
var
  Shift: LongInt;
  Index: LongInt;
  Position: LongInt;
begin
  for Position := 0 to High(Rad) do
    Rad[Position] := 0;
  Shift := 4;
  Index := (ParentLct - 1) div 2;
  if ParentLct > 1 then
  begin
    for Position := 0 to Index do
      Rad[Position] := ParentRad[Position];
    if (ParentLct mod 2) <> 0 then
      Shift := 4
    else
      Shift := 0;
  end
  else
    Rad[0] := 0;
  Rad[Index] := Rad[Index] or Byte(PortNumber shl Shift);
  Result := ParentLct + 1;
end;

function DpUfpNumberAtLct(Lct: Byte; constref Rad: array of Byte): Byte;
var
  Index: LongInt;
  Shift: LongInt;
begin
  if Lct <= 1 then
    Exit(0);
  Index := Lct div 2 - 1;
  if (Lct mod 2) <> 0 then
    Shift := 0
  else
    Shift := 4;
  Result := (Rad[Index] shr Shift) and $F;
end;

function DpIsEndDevice(PeerDeviceType: Byte; MessageCapable: Boolean): Boolean;
begin
  case PeerDeviceType of
    DpPeerDeviceDpLegacyConverter, DpPeerDeviceSstSink:
      Result := True;
    DpPeerDeviceMstBranching:
      Result := not MessageCapable;
  else
    Result := True;
  end;
end;

function DivRoundUp(Numerator, Denominator: QWord): QWord;
begin
  Result := (Numerator + Denominator - 1) div Denominator;
end;

function DpBandwidthOverhead(LaneCount, Hactive, DscSliceCount, BppX16: LongInt; Flags: LongWord): LongInt;
var
  SymbolSize: LongInt;
  IsMst: Boolean;
  Overhead: LongWord;
  SliceCount: LongInt;
  SlicePixels: LongInt;
  Cycles: LongInt;
  Align: LongInt;
  EndOfChunkCycles: LongInt;
  SymbolCycles: LongInt;
begin
  if (LaneCount = 0) or (Hactive = 0) or (BppX16 = 0) then
    Exit(0);
  if (Flags and DpOverheadUhbr) <> 0 then
    SymbolSize := 32
  else
    SymbolSize := 8;
  IsMst := (Flags and DpOverheadMst) <> 0;
  Overhead := 1000000;
  if (Flags and DpOverheadSscReferenceClock) <> 0 then
    Inc(Overhead, 6000);
  if (Flags and DpOverheadFec) <> 0 then
    Inc(Overhead, 24016);
  { drm_dp_link_symbol_cycles. }
  SliceCount := DscSliceCount;
  if SliceCount = 0 then
    SliceCount := 1;
  SlicePixels := LongInt(DivRoundUp(Hactive, SliceCount));
  Cycles := LongInt(DivRoundUp(QWord(SlicePixels) * QWord(BppX16), 16 * SymbolSize * LaneCount));
  if IsMst then
    Align := 4 div LaneCount
  else
    Align := 1;
  if Align > 1 then
    Cycles := ((Cycles + Align - 1) div Align) * Align;
  EndOfChunkCycles := 0;
  if DscSliceCount <> 0 then
  begin
    if IsMst then
      EndOfChunkCycles := 4 div LaneCount
    else
      EndOfChunkCycles := 1;
  end;
  SymbolCycles := SliceCount * (Cycles + EndOfChunkCycles);
  Result := LongInt(DivRoundUp(QWord(LongWord(SymbolCycles * SymbolSize * LaneCount)) * QWord(Overhead * 16),
    QWord(Hactive) * QWord(BppX16)));
end;

function DpChannelCodingEfficiency(IsUhbr: Boolean): LongInt;
begin
  if IsUhbr then
    Result := 967100
  else
    Result := 800000;
end;

function DpIsUhbrRate(LinkRate: LongInt): Boolean;
begin
  Result := LinkRate >= 1000000;
end;

function DpCalculatePbnMode(Clock, BppX16: LongInt): LongInt;
var
  Overhead: LongInt;
begin
  Overhead := DpBandwidthOverhead(4, 4096, 0, BppX16, DpOverheadMst or DpOverheadSscReferenceClock);
  Result := LongInt(DivRoundUp(QWord(LongWord(Clock * BppX16)) * QWord(LongWord(64 * Overhead) shr 4),
    QWord(1000000) * 8 * 54 * 1000));
end;

function DpVcPayloadBandwidth(LinkRate, LaneCount: LongInt): LongWord;
begin
  Result := LongWord(QWord(LongWord(LinkRate * LaneCount)) * QWord(DpChannelCodingEfficiency(DpIsUhbrRate(LinkRate)))
    div ((QWord(1000000) * 8 * 5400) shr 12));
end;

procedure DpMstUpdateSlots(LinkEncodingCapability: Byte; out TotalSlots, StartSlot: LongInt);
begin
  if LinkEncodingCapability = DpCapAnsi128b132b then
  begin
    TotalSlots := 64;
    StartSlot := 0;
  end
  else
  begin
    TotalSlots := 63;
    StartSlot := 1;
  end;
end;

function DpTimeSlotsForPbn(Pbn: LongInt; PbnDivider: LongWord): LongInt;
begin
  if PbnDivider = 0 then
    Exit(0);
  Result := LongInt(DivRoundUp(QWord(Pbn) shl 12, PbnDivider));
end;

end.
