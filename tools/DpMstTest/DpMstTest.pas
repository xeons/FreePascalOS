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
  DisplayPort MST (Graphics.DpMstMessages, Graphics.DpMstTopology)
  against Linux 7.3.7: the kunit cases of drm_dp_mst_helper_test.c
  (drm_dp_calc_pbn_mode, drm_dp_get_vc_payload_bw, the sideband request
  encode / decode round trips), header and body CRCs checked against an
  independent bitwise CRC (polynomials 0x13 and 0x1D5), and the manager
  against a model hub behind a model AUX: MST on, the probe (CLEAR_
  PAYLOAD_ID_TABLE, LINK_ADDRESS down two levels, ENUM_PATH_RESOURCES,
  a GUID written to a branch without one), an EDID read in several
  chunks, remote DPCD, the payload table (part 1, ACT, part 2, removal)
  and a CONNECTION_STATUS_NOTIFY with its up ACK; the atomic state
  (Graphics.DpMstAtomic: time slots found and released, the bandwidth
  of the path and the payload limits), the connectors of the topology
  (Graphics.DpMstConnectors: made, named and removed as ports come and
  go, their status) and the manager's suspend and resume.
}
program DpMstTest;

{$mode objfpc}

uses
  Graphics.DpMstMessages,
  Graphics.DpMstTopology,
  Graphics.DpMstAtomic,
  Graphics.DpMstConnectors;

var
  Checks: LongInt;
  Failures: LongInt;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name);
  end;
end;

procedure CheckValue(Actual, Expected: Int64; const Name: string);
begin
  Inc(Checks);
  if Actual <> Expected then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name, ': got ', Actual, ', expected ', Expected);
  end;
end;

function FixedPoint(Integer, Fraction: LongInt): LongWord;
begin
  { fp_init: int * 4096 + frac * 4096 / 100000. }
  Result := LongWord(Integer) * 4096 + LongWord(Int64(Fraction) * 4096 div 100000);
end;

procedure TestArithmetic;
const
  Rates: array[0..8] of LongInt = (2000000, 1350000, 1000000, 810000, 540000, 270000, 162000, 0, 0);
  Expected: array[0..6, 0..2, 0..1] of LongInt = (
    ((179, 9259), (89, 54629), (44, 77314)),
    ((120, 88750), (60, 44375), (30, 22187)),
    ((89, 54629), (44, 77314), (22, 38657)),
    ((60, 0), (30, 0), (15, 0)),
    ((40, 0), (20, 0), (10, 0)),
    ((20, 0), (10, 0), (5, 0)),
    ((12, 0), (6, 0), (3, 0)));
  Lanes: array[0..2] of LongInt = (4, 2, 1);
var
  Rate: LongInt;
  Lane: LongInt;
  Total: LongInt;
  Start: LongInt;
begin
  CheckValue(DpCalculatePbnMode(154000, 30 shl 4), 689, 'PBN 154000 kHz 30 bpp');
  CheckValue(DpCalculatePbnMode(234000, 30 shl 4), 1047, 'PBN 234000 kHz 30 bpp');
  CheckValue(DpCalculatePbnMode(297000, 24 shl 4), 1063, 'PBN 297000 kHz 24 bpp');
  CheckValue(DpCalculatePbnMode(332880, 24 shl 4), 1191, 'PBN 332880 kHz 24 bpp');
  CheckValue(DpCalculatePbnMode(324540, 24 shl 4), 1161, 'PBN 324540 kHz 24 bpp');
  for Rate := 0 to 6 do
    for Lane := 0 to 2 do
      CheckValue(DpVcPayloadBandwidth(Rates[Rate], Lanes[Lane]), FixedPoint(Expected[Rate, Lane, 0],
        Expected[Rate, Lane, 1]), 'VC payload bandwidth');
  CheckValue(DpBandwidthOverhead(4, 4096, 0, 24 shl 4, DpOverheadMst or DpOverheadSscReferenceClock), 1006000,
    'overhead MST + SSC, 4 lanes');
  CheckValue(DpBandwidthOverhead(4, 4096, 0, 24 shl 4, DpOverheadFec), 1024016, 'overhead FEC');
  CheckValue(DpBandwidthOverhead(0, 4096, 0, 24 shl 4, 0), 0, 'overhead of nothing');
  DpMstUpdateSlots(DpCapAnsi128b132b, Total, Start);
  Check((Total = 64) and (Start = 0), '128b/132b: 64 slots from 0');
  DpMstUpdateSlots(1, Total, Start);
  Check((Total = 63) and (Start = 1), '8b/10b: 63 slots from 1');
  { 1063 PBN on HBR2 x4 (pbn_div 40.0): 27 slots. }
  CheckValue(DpTimeSlotsForPbn(1063, DpVcPayloadBandwidth(540000, 4)), 27, 'slots for 1063 PBN on HBR2 x4');
  CheckValue(DpTimeSlotsForPbn(1047, DpVcPayloadBandwidth(810000, 4)), 18, 'slots for 1047 PBN on HBR3 x4');
end;

procedure TestCrcAndHeaders;
var
  Header: TDpSidebandHeader;
  Decoded: TDpSidebandHeader;
  Buffer: array[0..15] of Byte;
  Length: LongInt;
  HeaderLength: Byte;
  Data: array[0..6] of Byte;
  Rad: array[0..7] of Byte;
  ChildRad: array[0..7] of Byte;
begin
  Data[0] := $01;
  CheckValue(DpDataCrc4(@Data[0], 1), $D5, 'body CRC of LINK_ADDRESS');
  Data[0] := $14;
  CheckValue(DpDataCrc4(@Data[0], 1), $AC, 'body CRC of CLEAR_PAYLOAD_ID_TABLE');
  Data[0] := $11; Data[1] := $12; Data[2] := $05; Data[3] := $00; Data[4] := $40; Data[5] := $00; Data[6] := $10;
  CheckValue(DpDataCrc4(@Data[0], 7), $96, 'body CRC of seven bytes');
  FillChar(Header, SizeOf(Header), 0);
  Header.Lct := 1;
  Header.MessageLength := 2;
  Header.Somt := True;
  Header.Eomt := True;
  Length := EncodeDpSidebandHeader(Header, @Buffer[0]);
  CheckValue(Length, 3, 'LCT 1 header: 3 bytes');
  CheckValue(Buffer[0], $10, 'LCT/LCR byte');
  CheckValue(Buffer[1], $02, 'length byte');
  CheckValue(Buffer[2], $CB, 'SOMT, EOMT and the header CRC 0xB');
  Header.Lct := 1;
  Header.Lcr := 6;
  Header.Broadcast := True;
  Header.PathMessage := True;
  EncodeDpSidebandHeader(Header, @Buffer[0]);
  CheckValue(Buffer[0], $16, 'broadcast LCT 1 LCR 6');
  CheckValue(Buffer[1], $C2, 'broadcast and path message');
  CheckValue(Buffer[2], $CF, 'broadcast header CRC 0xF');
  FillChar(Header, SizeOf(Header), 0);
  Header.Lct := 2;
  Header.Lcr := 1;
  Header.Rad[0] := $20;
  Header.MessageLength := 2;
  Header.Somt := True;
  Header.Eomt := True;
  Length := EncodeDpSidebandHeader(Header, @Buffer[0]);
  CheckValue(Length, 4, 'LCT 2 header: 4 bytes');
  CheckValue(Buffer[3], $C2, 'LCT 2 header CRC 0x2');
  Check(DecodeDpSidebandHeader(Decoded, @Buffer[0], 16, HeaderLength), 'decoded');
  Check((Decoded.Lct = 2) and (Decoded.Rad[0] = $20) and (HeaderLength = 4) and Decoded.Eomt, 'decoded fields');
  Buffer[3] := Buffer[3] xor 1;
  Check(not DecodeDpSidebandHeader(Decoded, @Buffer[0], 16, HeaderLength), 'a wrong header CRC is refused');
  { RAD. }
  FillChar(Rad, SizeOf(Rad), 0);
  CheckValue(DpCalculateRad(1, Rad, 2, ChildRad), 2, 'behind the primary: LCT 2');
  CheckValue(ChildRad[0], $20, 'RAD port 2 in the high nibble');
  CheckValue(DpCalculateRad(2, ChildRad, 5, Rad), 3, 'LCT 3');
  CheckValue(Rad[0], $25, 'RAD 2.5');
  CheckValue(DpUfpNumberAtLct(2, Rad), 2, 'UFP at LCT 2');
  CheckValue(DpUfpNumberAtLct(3, Rad), 5, 'UFP at LCT 3');
  Check(DpIsEndDevice(DpPeerDeviceSstSink, False) and not DpIsEndDevice(DpPeerDeviceMstBranching, True) and
    DpIsEndDevice(DpPeerDeviceMstBranching, False), 'end devices');
end;

function RoundTrip(constref Request: TDpSidebandRequest; out Decoded: TDpSidebandRequest): Boolean;
var
  Transmit: TDpSidebandTransmit;
begin
  FillChar(Transmit, SizeOf(Transmit), 0);
  EncodeDpSidebandRequest(Request, Transmit);
  Result := DecodeDpSidebandRequest(Transmit, Decoded);
end;

procedure TestRequestRoundTrips;
const
  Data: array[0..2] of Byte = ($FF, $00, $DD);
var
  Request: TDpSidebandRequest;
  Decoded: TDpSidebandRequest;
  Transmit: TDpSidebandTransmit;
  Index: LongInt;
  Same: Boolean;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpEnumPathResources;
  Request.PortNumber := $F;
  Check(RoundTrip(Request, Decoded) and (Decoded.PortNumber = $F), 'ENUM_PATH_RESOURCES port 0xf');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpPowerUpPhy;
  Request.PortNumber := $F;
  Check(RoundTrip(Request, Decoded) and (Decoded.PortNumber = $F) and (Decoded.RequestType = DpPowerUpPhy),
    'POWER_UP_PHY');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpAllocatePayload;
  Request.PortNumber := $F;
  Request.Vcpi := $7F;
  Request.Pbn := $FFFF;
  Request.SdpStreamCount := 3;
  for Index := 0 to 2 do
    Request.SdpStreamSinks[Index] := Index + 1;
  Check(RoundTrip(Request, Decoded) and (Decoded.Vcpi = $7F) and (Decoded.Pbn = $FFFF) and (Decoded.PortNumber = $F)
    and (Decoded.SdpStreamCount = 3) and (Decoded.SdpStreamSinks[2] = 3), 'ALLOCATE_PAYLOAD, odd SDP sinks');
  FillChar(Transmit, SizeOf(Transmit), 0);
  EncodeDpSidebandRequest(Request, Transmit);
  CheckValue(Transmit.Length, 7, 'ALLOCATE_PAYLOAD with three sinks: 7 bytes');
  CheckValue(Transmit.Message[1], $F3, 'port and SDP stream count');
  CheckValue(Transmit.Message[5], $12, 'sinks 1 and 2 packed');
  CheckValue(Transmit.Message[6], $30, 'the odd sink');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpQueryPayload;
  Request.PortNumber := $F;
  Request.Vcpi := $7F;
  Check(RoundTrip(Request, Decoded) and (Decoded.Vcpi = $7F) and (Decoded.PortNumber = $F), 'QUERY_PAYLOAD');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpRemoteDpcdRead;
  Request.PortNumber := $F;
  Request.DpcdAddress := $FEDCB;
  Request.ByteCount := 255;
  Check(RoundTrip(Request, Decoded) and (Decoded.DpcdAddress = $FEDCB) and (Decoded.ByteCount = 255),
    'REMOTE_DPCD_READ 0xfedcb');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpRemoteDpcdWrite;
  Request.PortNumber := $F;
  Request.DpcdAddress := $FEDCB;
  Request.ByteCount := 3;
  Request.Bytes := @Data[0];
  Check(RoundTrip(Request, Decoded) and (Decoded.DpcdAddress = $FEDCB) and (Decoded.ByteCount = 3) and
    (Decoded.Bytes[2] = $DD), 'REMOTE_DPCD_WRITE');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpRemoteI2cRead;
  Request.PortNumber := $F;
  Request.ReadDeviceId := $7F;
  Request.ReadByteCount := 255;
  Request.TransactionCount := 3;
  for Index := 0 to 2 do
  begin
    Request.Transactions[Index].DeviceId := $7F - Index;
    Request.Transactions[Index].ByteCount := 3;
    Request.Transactions[Index].Bytes := @Data[0];
    Request.Transactions[Index].TransactionDelay := $F - Index;
  end;
  Request.Transactions[1].NoStopBit := True;
  Same := RoundTrip(Request, Decoded) and (Decoded.TransactionCount = 3) and (Decoded.ReadDeviceId = $7F) and
    (Decoded.ReadByteCount = 255);
  for Index := 0 to 2 do
    Same := Same and (Decoded.Transactions[Index].DeviceId = $7F - Index) and
      (Decoded.Transactions[Index].TransactionDelay = $F - Index) and (Decoded.Transactions[Index].Bytes[0] = $FF) and
      (Decoded.Transactions[Index].NoStopBit = (Index = 1));
  Check(Same, 'REMOTE_I2C_READ with three transactions');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpRemoteI2cWrite;
  Request.PortNumber := $F;
  Request.WriteDeviceId := $7F;
  Request.ByteCount := 3;
  Request.Bytes := @Data[0];
  Check(RoundTrip(Request, Decoded) and (Decoded.WriteDeviceId = $7F) and (Decoded.Bytes[1] = 0),
    'REMOTE_I2C_WRITE');
  FillChar(Request, SizeOf(Request), 0);
  Request.RequestType := DpQueryStreamEncryptionStatus;
  Request.StreamId := 1;
  Request.ClientId[0] := $4F; Request.ClientId[1] := $7F; Request.ClientId[2] := $B4; Request.ClientId[3] := $00;
  Request.ClientId[4] := $8C; Request.ClientId[5] := $0D; Request.ClientId[6] := $67;
  Request.StreamEvent := 3;
  Request.ValidStreamBehavior := True;
  Request.StreamBehavior := 3;
  Check(RoundTrip(Request, Decoded) and (Decoded.ClientId[6] = $67) and (Decoded.StreamEvent = 3) and
    Decoded.ValidStreamBehavior and (Decoded.StreamBehavior = 3) and not Decoded.ValidStreamEvent,
    'QUERY_STREAM_ENC_STATUS');
end;

{ --- A model hub ----------------------------------------------------- }

type
  TModelPort = record
    Number: Byte;
    Input: Boolean;
    PeerType: Byte;
    MessageCapable: Boolean;
    Plugged: Boolean;
    FullPbn: Word;
    AvailablePbn: Word;
    SdpStreams: Byte;
    Dpcd: array[0..15] of Byte;
  end;

  TModelBranch = record
    Guid: TDpGuid;
    PortCount: LongInt;
    Ports: array[0..3] of TModelPort;
  end;

var
  Branches: array[0..1] of TModelBranch;
  Dpcd: array[0..$2FFF] of Byte;
  RequestChunk: array[0..63] of Byte;
  RequestChunkLength: LongInt;
  RequestMessage: TDpSidebandReceive;
  ReplyChunks: array[0..15, 0..DpSidebandChunkBytes - 1] of Byte;
  ReplyChunkCount: LongInt;
  UpChunkPending: Boolean;
  UpReplies: LongInt;
  LastUpReplyType: Byte;
  Requests: array[0..63] of Byte;
  RequestCount: LongInt;
  PayloadTable: array[0..63] of Byte;
  AllocatePayloads: LongInt;
  LastAllocatePbn: Word;
  HotplugNotes: LongInt;
  NakNextAllocate: Boolean;
  Edid: array[0..127] of Byte;
  BranchGuidWritten: Boolean;

procedure PresentReplyChunk;
begin
  if ReplyChunkCount > 0 then
  begin
    Move(ReplyChunks[0], Dpcd[DpcdSidebandDownReply], DpSidebandChunkBytes);
    Dpcd[DpcdDeviceServiceIrqVectorEsi0] := Dpcd[DpcdDeviceServiceIrqVectorEsi0] or DpDownReplyMessageReady;
  end;
end;

procedure QueueMessage(var Transmit: TDpSidebandTransmit; Up: Boolean);
var
  Done: Boolean;
  Chunk: array[0..DpSidebandChunkBytes - 1] of Byte;
begin
  Transmit.Offset := 0;
  repeat
    FillChar(Chunk, SizeOf(Chunk), 0);
    NextDpSidebandChunk(Transmit, @Chunk[0], Done);
    if Up then
    begin
      Move(Chunk, Dpcd[DpcdSidebandUpRequest], DpSidebandChunkBytes);
      Dpcd[DpcdDeviceServiceIrqVectorEsi0] := Dpcd[DpcdDeviceServiceIrqVectorEsi0] or DpUpRequestMessageReady;
      UpChunkPending := True;
    end
    else
    begin
      Move(Chunk, ReplyChunks[ReplyChunkCount], DpSidebandChunkBytes);
      Inc(ReplyChunkCount);
    end;
  until Done;
end;

procedure PutReply(var Transmit: TDpSidebandTransmit; var Index: LongInt; Value: Byte);
begin
  Transmit.Message[Index] := Value;
  Inc(Index);
end;

procedure AnswerRequest(constref Header: TDpSidebandHeader);
var
  Transmit: TDpSidebandTransmit;
  Request: TDpSidebandRequest;
  Branch: LongInt;
  Index: LongInt;
  PortIndex: LongInt;
  Port: ^TModelPort;
  Position: LongInt;
begin
  FillChar(Transmit, SizeOf(Transmit), 0);
  Move(RequestMessage.Message, Transmit.Message, RequestMessage.Length);
  Transmit.Length := RequestMessage.Length;
  DecodeDpSidebandRequest(Transmit, Request);
  if RequestCount <= High(Requests) then
    Requests[RequestCount] := Request.RequestType;
  Inc(RequestCount);
  if Header.Lct >= 2 then
    Branch := 1
  else
    Branch := 0;
  Port := nil;
  for PortIndex := 0 to Branches[Branch].PortCount - 1 do
    if Branches[Branch].Ports[PortIndex].Number = Request.PortNumber then
      Port := @Branches[Branch].Ports[PortIndex];
  FillChar(Transmit, SizeOf(Transmit), 0);
  Transmit.Lct := Header.Lct;
  Transmit.Rad := Header.Rad;
  Index := 0;
  PutReply(Transmit, Index, Request.RequestType);
  case Request.RequestType of
    DpLinkAddress:
      begin
        for Position := 0 to 15 do
          PutReply(Transmit, Index, Branches[Branch].Guid[Position]);
        PutReply(Transmit, Index, Branches[Branch].PortCount);
        for PortIndex := 0 to Branches[Branch].PortCount - 1 do
        begin
          Port := @Branches[Branch].Ports[PortIndex];
          PutReply(Transmit, Index, (Byte(Ord(Port^.Input)) shl 7) or (Port^.PeerType shl 4) or Port^.Number);
          PutReply(Transmit, Index, (Byte(Ord(Port^.MessageCapable)) shl 7) or (Byte(Ord(Port^.Plugged)) shl 6));
          if not Port^.Input then
          begin
            PutReply(Transmit, Index, $12);
            for Position := 0 to 15 do
              PutReply(Transmit, Index, 0);
            PutReply(Transmit, Index, (Port^.SdpStreams shl 4) or 1);
          end;
        end;
      end;
    DpEnumPathResources:
      begin
        PutReply(Transmit, Index, (Request.PortNumber shl 4) or 1);
        PutReply(Transmit, Index, Port^.FullPbn shr 8);
        PutReply(Transmit, Index, Port^.FullPbn and $FF);
        PutReply(Transmit, Index, Port^.AvailablePbn shr 8);
        PutReply(Transmit, Index, Port^.AvailablePbn and $FF);
      end;
    DpAllocatePayload:
      begin
        Inc(AllocatePayloads);
        LastAllocatePbn := Request.Pbn;
        if NakNextAllocate then
        begin
          NakNextAllocate := False;
          Index := 0;
          PutReply(Transmit, Index, $80 or DpAllocatePayload);
          for Position := 0 to 15 do
            PutReply(Transmit, Index, Branches[Branch].Guid[Position]);
          PutReply(Transmit, Index, DpNakNoResources);
          PutReply(Transmit, Index, 0);
        end
        else
        begin
          PutReply(Transmit, Index, Request.PortNumber shl 4);
          PutReply(Transmit, Index, Request.Vcpi);
          PutReply(Transmit, Index, Request.Pbn shr 8);
          PutReply(Transmit, Index, Request.Pbn and $FF);
        end;
      end;
    DpRemoteDpcdRead:
      begin
        PutReply(Transmit, Index, Request.PortNumber);
        PutReply(Transmit, Index, Request.ByteCount);
        for Position := 0 to Request.ByteCount - 1 do
          PutReply(Transmit, Index, Port^.Dpcd[(Request.DpcdAddress + LongWord(Position)) and 15]);
      end;
    DpRemoteDpcdWrite:
      begin
        if Request.DpcdAddress = DpcdGuid then
          BranchGuidWritten := True;
        PutReply(Transmit, Index, Request.PortNumber);
      end;
    DpRemoteI2cRead:
      begin
        PutReply(Transmit, Index, Request.PortNumber);
        PutReply(Transmit, Index, Request.ReadByteCount);
        for Position := 0 to Request.ReadByteCount - 1 do
          PutReply(Transmit, Index, Edid[Position and 127]);
      end;
  end;
  Transmit.Length := Index;
  QueueMessage(Transmit, False);
  PresentReplyChunk;
end;

procedure TakeRequestBytes(Address: LongWord; Buffer: PByte; Count: LongInt);
var
  Header: TDpSidebandHeader;
  HeaderLength: Byte;
  Total: LongInt;
begin
  if Address = DpcdSidebandDownRequest then
    RequestChunkLength := 0;
  Move(Buffer^, RequestChunk[RequestChunkLength], Count);
  Inc(RequestChunkLength, Count);
  if not DecodeDpSidebandHeader(Header, @RequestChunk[0], RequestChunkLength, HeaderLength) then
    Exit;
  Total := HeaderLength + Header.MessageLength;
  if RequestChunkLength < Total then
    Exit;
  Check(DpDataCrc4(@RequestChunk[HeaderLength], Header.MessageLength - 1) = RequestChunk[Total - 1],
    'the request chunk''s body CRC');
  if Header.Somt then
    ResetDpSidebandReceive(RequestMessage);
  SetDpSidebandReceiveHeader(RequestMessage, Header, HeaderLength);
  AppendDpSidebandPayload(RequestMessage, @RequestChunk[HeaderLength], Header.MessageLength);
  if Header.Eomt then
    AnswerRequest(RequestMessage.InitialHeader);
end;

var
  AuxFails: Boolean;

function ModelRead(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
begin
  if AuxFails then
    Exit(-5);
  Move(Dpcd[Address], Buffer^, Count);
  Result := Count;
end;

function ModelWrite(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
var
  Header: TDpSidebandHeader;
  HeaderLength: Byte;
  Receive: TDpSidebandReceive;
begin
  Result := Count;
  if (Address >= DpcdSidebandDownRequest) and (Address < DpcdSidebandDownRequest + $200) then
  begin
    TakeRequestBytes(Address, Buffer, Count);
    Exit;
  end;
  if (Address >= DpcdSidebandUpReply) and (Address < DpcdSidebandUpReply + $200) then
  begin
    if (Address = DpcdSidebandUpReply) and DecodeDpSidebandHeader(Header, Buffer, Count, HeaderLength) then
    begin
      ResetDpSidebandReceive(Receive);
      Inc(UpReplies);
      LastUpReplyType := Buffer[HeaderLength];
    end;
    Exit;
  end;
  case Address of
    DpcdDeviceServiceIrqVectorEsi0:
      begin
        if (Buffer[0] and DpDownReplyMessageReady) <> 0 then
        begin
          Dpcd[Address] := Dpcd[Address] and not DpDownReplyMessageReady;
          if ReplyChunkCount > 0 then
          begin
            Move(ReplyChunks[1], ReplyChunks[0], SizeOf(ReplyChunks[0]) * (ReplyChunkCount - 1));
            Dec(ReplyChunkCount);
          end;
          PresentReplyChunk;
        end;
        if (Buffer[0] and DpUpRequestMessageReady) <> 0 then
        begin
          Dpcd[Address] := Dpcd[Address] and not DpUpRequestMessageReady;
          UpChunkPending := False;
        end;
      end;
    DpcdPayloadTableUpdateStatus:
      if (Buffer[0] and DpPayloadTableUpdated) <> 0 then
        Dpcd[Address] := 0;
    DpcdPayloadAllocateSet:
      begin
        { VCPI, start, count: the table's slots, then UPDATED and ACT. }
        if Buffer[2] = $3F then
          FillChar(PayloadTable, SizeOf(PayloadTable), 0)
        else
          FillChar(PayloadTable[Buffer[1]], Buffer[2], Buffer[0]);
        Dpcd[DpcdPayloadTableUpdateStatus] := DpPayloadTableUpdated or DpPayloadActHandled;
      end;
  else
    Move(Buffer^, Dpcd[Address], Count);
  end;
end;

procedure ModelSleep(Context: Pointer; Milliseconds: LongWord);
begin
end;

procedure ModelHotplug(Context: Pointer);
begin
  Inc(HotplugNotes);
end;

procedure SetUpHub;
var
  Index: LongInt;
begin
  FillChar(Dpcd, SizeOf(Dpcd), 0);
  FillChar(Branches, SizeOf(Branches), 0);
  Dpcd[0] := $12;
  Dpcd[DpcdMstmCapability] := DpMstCapable;
  for Index := 0 to 15 do
    Branches[0].Guid[Index] := $A0 + Index;
  Branches[0].PortCount := 4;
  Branches[0].Ports[0].Number := 0;
  Branches[0].Ports[0].Input := True;
  Branches[0].Ports[0].PeerType := DpPeerDeviceSourceOrSst;
  Branches[0].Ports[1].Number := 1;
  Branches[0].Ports[1].PeerType := DpPeerDeviceSstSink;
  Branches[0].Ports[1].Plugged := True;
  Branches[0].Ports[1].FullPbn := 2560;
  Branches[0].Ports[1].AvailablePbn := 2560;
  Branches[0].Ports[1].SdpStreams := 1;
  Branches[0].Ports[1].Dpcd[0] := $14;
  Branches[0].Ports[2].Number := 2;
  Branches[0].Ports[2].PeerType := DpPeerDeviceMstBranching;
  Branches[0].Ports[2].MessageCapable := True;
  Branches[0].Ports[2].Plugged := True;
  Branches[0].Ports[2].FullPbn := 2560;
  Branches[0].Ports[3].Number := 3;
  Branches[0].Ports[3].PeerType := DpPeerDeviceNone;
  { The second hub: no GUID (the manager writes one). }
  Branches[1].PortCount := 3;
  Branches[1].Ports[0].Number := 0;
  Branches[1].Ports[0].Input := True;
  Branches[1].Ports[0].PeerType := DpPeerDeviceSourceOrSst;
  Branches[1].Ports[1].Number := 1;
  Branches[1].Ports[1].PeerType := DpPeerDeviceSstSink;
  Branches[1].Ports[1].Plugged := True;
  Branches[1].Ports[1].FullPbn := 1280;
  Branches[1].Ports[1].SdpStreams := 2;
  Branches[1].Ports[2].Number := 2;
  Branches[1].Ports[2].PeerType := DpPeerDeviceDpLegacyConverter;
  Branches[1].Ports[2].Plugged := True;
  Branches[1].Ports[2].FullPbn := 1280;
  for Index := 0 to 127 do
    Edid[Index] := Index;
  Edid[0] := 0; Edid[1] := $FF; Edid[2] := $FF; Edid[3] := $FF; Edid[4] := $FF; Edid[5] := $FF; Edid[6] := $FF;
  Edid[7] := 0;
  ReplyChunkCount := 0;
  RequestCount := 0;
  UpReplies := 0;
  AllocatePayloads := 0;
  HotplugNotes := 0;
  BranchGuidWritten := False;
end;

var
  Manager: TDpMstManager;

procedure TestManager;
var
  Aux: TDpMstAux;
  Port: PDpMstPort;
  Child: PDpMstBranch;
  SinkBranches: array[0..7] of LongInt;
  SinkPorts: array[0..7] of Byte;
  Count: LongInt;
  Block: array[0..127] of Byte;
  Bytes: array[0..3] of Byte;
  First: PDpMstPayload;
  Second: PDpMstPayload;
  Transmit: TDpSidebandTransmit;
  Index: LongInt;
  ChildIndex: LongInt;
begin
  SetUpHub;
  Aux.Context := nil;
  Aux.Read := @ModelRead;
  Aux.Write := @ModelWrite;
  Aux.Sleep := @ModelSleep;
  Aux.Hotplug := @ModelHotplug;
  InitializeDpMstManager(@Manager, Aux);
  CheckValue(DpReadMstCapability(@Manager), 1, 'MSTM_CAP: MST');
  CheckValue(DpMstSetMst(@Manager, True), 0, 'MST on');
  CheckValue(Dpcd[DpcdMstmControl], 7, 'MSTM_CTRL: MST_EN, UP_REQ_EN, UPSTREAM_IS_SRC');
  Check(Manager.ProbeWanted, 'a probe queued');
  Check(DpMstProbe(@Manager), 'the probe finds a topology');
  CheckValue(Requests[0], DpClearPayloadIdTable, 'first CLEAR_PAYLOAD_ID_TABLE');
  CheckValue(Requests[1], DpLinkAddress, 'then LINK_ADDRESS');
  CheckValue(Requests[2], DpEnumPathResources, 'ENUM_PATH_RESOURCES for the sink');
  Port := DpMstFindPort(@Manager, 0, 1);
  Check((Port <> nil) and (Port^.FullPbn = 2560) and Port^.FecCapable and Port^.HasI2c, 'port 1: a sink, 2560 PBN');
  Port := DpMstFindPort(@Manager, 0, 2);
  Check((Port <> nil) and (Port^.Branch <> DpMstNoBranch), 'port 2: a branch behind it');
  ChildIndex := Port^.Branch;
  Child := DpMstBranchOf(@Manager, ChildIndex);
  Check((Child <> nil) and (Child^.Lct = 2) and (Child^.Rad[0] = $20) and Child^.LinkAddressSent,
    'the second hub at LCT 2, RAD 2, probed');
  Check(BranchGuidWritten and (Manager.GuidsWritten = 1), 'a GUID written to the hub without one');
  Check((Child^.Guid[6] and $F0) = $40, 'a version 4 GUID');
  Port := DpMstFindPort(@Manager, 0, 3);
  Check((Port <> nil) and not Port^.DisplayPortPlugged and (Port^.FullPbn = 0), 'port 3: nothing plugged');
  Port := DpMstFindPort(@Manager, 0, 0);
  Check((Port <> nil) and Port^.Input, 'port 0: the input');
  Count := DpMstListSinks(@Manager, SinkBranches, SinkPorts);
  CheckValue(Count, 3, 'three sinks');
  Check((SinkBranches[0] = 0) and (SinkPorts[0] = 1), 'the first sink on the primary');
  CheckValue(HotplugNotes, 1, 'one hotplug note');
  { The EDID of the sink on the second hub: 131 bytes in four chunks. }
  CheckValue(DpMstReadEdidBlock(@Manager, ChildIndex, 1, 0, @Block[0]), 128, 'EDID block read');
  Check((Block[1] = $FF) and (Block[127] = 127), 'the EDID bytes');
  CheckValue(DpMstRemoteDpcdRead(@Manager, 0, 1, 0, @Bytes[0], 1), 1, 'remote DPCD read');
  CheckValue(Bytes[0], $14, 'the sink''s DPCD revision');
  { Payloads on HBR2 x4: 1063 PBN, 27 slots from slot 1. }
  DpMstSetLink(@Manager, 540000, 4, 1);
  First := DpMstAllocatePayload(@Manager, 0, 1, 1063);
  Check((First <> nil) and (First^.Vcpi = 1) and (First^.TimeSlots = 27), 'payload 1: VCPI 1, 27 slots');
  CheckValue(DpMstAddPayloadPart1(@Manager, First), 0, 'part 1');
  CheckValue(First^.VcStartSlot, 1, 'from slot 1');
  Check((PayloadTable[1] = 1) and (PayloadTable[27] = 1) and (PayloadTable[28] = 0), 'the hub''s table');
  CheckValue(DpMstCheckActStatus(@Manager), 0, 'ACT handled');
  CheckValue(DpMstAddPayloadPart2(@Manager, First), 0, 'part 2');
  Check((First^.Status = DpPayloadAllocationRemote) and (LastAllocatePbn = 1063), 'ALLOCATE_PAYLOAD with the PBN');
  Index := 0;
  while (Index < 6) and (DpMstAllocatePayload(@Manager, 0, 1, 0) <> nil) do
    Inc(Index);
  CheckValue(Index, 0, 'no payload of 0 PBN');
  Second := DpMstAllocatePayload(@Manager, ChildIndex, 1, 1047);
  Check((Second <> nil) and (Second^.Vcpi = 2) and (Second^.TimeSlots = 27), 'payload 2: VCPI 2');
  DpMstAddPayloadPart1(@Manager, Second);
  CheckValue(Second^.VcStartSlot, 28, 'from slot 28');
  NakNextAllocate := True;
  Check(DpMstAddPayloadPart2(@Manager, Second) = DpMstErrorInvalid, 'a NAK fails part 2');
  CheckValue(Manager.LastNakReason, DpNakNoResources, 'NAK reason kept');
  Check(DpMstAllocatePayload(@Manager, 0, 1, 1063) = nil, 'a third does not fit (81 of 63 slots)');
  { Remove the first: the second moves down. }
  DpMstRemovePayloadPart1(@Manager, First);
  CheckValue(LastAllocatePbn, 0, 'removal: ALLOCATE_PAYLOAD with PBN 0');
  Check(PayloadTable[1] = 1, 'the table entry cleared by count 0 (as the hub keeps it)');
  DpMstRemovePayloadPart2(@Manager, First);
  CheckValue(Second^.VcStartSlot, 1, 'the second payload now starts at 1');
  CheckValue(Manager.NextStartSlot, 28, 'next start slot');
  DpMstReleasePayload(@Manager, First);
  { CONNECTION_STATUS_NOTIFY: the sink on port 1 unplugged. }
  FillChar(Transmit, SizeOf(Transmit), 0);
  Transmit.Message[0] := DpConnectionStatusNotify;
  Transmit.Message[1] := 1 shl 4;
  for Index := 0 to 15 do
    Transmit.Message[2 + Index] := Branches[0].Guid[Index];
  Transmit.Message[18] := DpPeerDeviceSstSink;
  Transmit.Length := 19;
  Transmit.Lct := 1;
  QueueMessage(Transmit, True);
  HotplugNotes := 0;
  Check(DpMstPollEsi(@Manager), 'the up request handled');
  CheckValue(UpReplies, 1, 'an up ACK sent');
  CheckValue(LastUpReplyType, DpConnectionStatusNotify, 'the ACK of CSN');
  Port := DpMstFindPort(@Manager, 0, 1);
  Check(not Port^.DisplayPortPlugged and (Port^.FullPbn = 0), 'port 1 unplugged');
  CheckValue(HotplugNotes, 1, 'hotplug noted');
  CheckValue(DpMstListSinks(@Manager, SinkBranches, SinkPorts), 2, 'two sinks left');
  CheckValue(DpMstSetMst(@Manager, False), 0, 'MST off');
  CheckValue(Dpcd[DpcdMstmControl], 0, 'MSTM_CTRL cleared');
  Check(DpMstBranchOf(@Manager, 0) = nil, 'the topology gone');
end;

procedure SendConnectionStatus(PortNumber, PeerType: Byte);
var
  Transmit: TDpSidebandTransmit;
  Index: LongInt;
begin
  FillChar(Transmit, SizeOf(Transmit), 0);
  Transmit.Message[0] := DpConnectionStatusNotify;
  Transmit.Message[1] := PortNumber shl 4;
  for Index := 0 to 15 do
    Transmit.Message[2 + Index] := Branches[0].Guid[Index];
  Transmit.Message[18] := PeerType;
  Transmit.Length := 19;
  Transmit.Lct := 1;
  QueueMessage(Transmit, True);
  DpMstPollEsi(@Manager);
end;

function PathOf(constref Entry: TDpMstConnector): string;
begin
  Result := PChar(@Entry.Path[0]);
end;

function EntryWithPath(constref Table: TDpMstConnectorTable; const Path: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to DpMstMaximumConnectors - 1 do
    if Table.Entries[Index].InUse and (PathOf(Table.Entries[Index]) = Path) then
      Exit(Index);
  Result := -1;
end;

procedure TestAtomicConnectorsAndResume;
var
  Aux: TDpMstAux;
  State: TDpMstAtomicState;
  Table: TDpMstConnectorTable;
  Removed: array[0..15] of LongInt;
  RemovedCount: LongInt;
  Added: LongInt;
  FailingBranch: LongInt;
  FailingPort: Byte;
  Child: LongInt;
  Entry: LongInt;
  Index: LongInt;
  Requests0: LongInt;
  AllSent: Boolean;
  Rad: array[0..7] of Byte;
  Path: array[0..47] of Char;
begin
  SetUpHub;
  AuxFails := False;
  Aux.Context := nil;
  Aux.Read := @ModelRead;
  Aux.Write := @ModelWrite;
  Aux.Sleep := @ModelSleep;
  Aux.Hotplug := @ModelHotplug;
  InitializeDpMstManager(@Manager, Aux);
  DpMstSetMst(@Manager, True);
  DpMstProbe(@Manager);
  Child := DpMstFindPort(@Manager, 0, 2)^.Branch;
  { build_mst_prop_path. }
  FillChar(Rad, SizeOf(Rad), 0);
  Rad[0] := $21;
  DpMstBuildPath(77, 3, Rad, 4, Path);
  Check(PChar(@Path[0]) = 'mst:77-2-1-4', 'path of port 4 at LCT 3, RAD 2-1');
  { The connectors: one a port that is not an input. }
  InitializeDpMstConnectors(Table, 77);
  Check(DpMstSyncConnectors(@Manager, Table, Added, Removed, RemovedCount), 'the first sync changes the table');
  CheckValue(Added, 5, 'five output ports: three on the primary, two on the second hub');
  CheckValue(RemovedCount, 0, 'none removed');
  Check(EntryWithPath(Table, 'mst:77-1') >= 0, 'mst:77-1');
  Check(EntryWithPath(Table, 'mst:77-3') >= 0, 'mst:77-3 (nothing plugged, still a connector)');
  Check(EntryWithPath(Table, 'mst:77-2-1') >= 0, 'mst:77-2-1');
  Check(EntryWithPath(Table, 'mst:77-0') < 0, 'no connector for the input');
  Check(Table.Entries[EntryWithPath(Table, 'mst:77-1')].Connected, 'a sink: connected');
  Check(not Table.Entries[EntryWithPath(Table, 'mst:77-2')].Connected, 'a branch with sideband messages: not');
  Check(not Table.Entries[EntryWithPath(Table, 'mst:77-3')].Connected, 'no device: not');
  Check(Table.Entries[EntryWithPath(Table, 'mst:77-2-1')].Connected, 'the second hub''s sink: connected');
  Check(Table.Entries[EntryWithPath(Table, 'mst:77-2-2')].Connected =
    DpMstFindPort(@Manager, Child, 2)^.LegacyPlugged, 'a legacy converter: as its LDPS');
  for Index := 0 to DpMstMaximumConnectors - 1 do
    Table.Entries[Index].Slot := Index + 100;
  Check(not DpMstSyncConnectors(@Manager, Table, Added, Removed, RemovedCount), 'a second sync changes nothing');
  { The atomic state: HBR2 x4, 40 PBN a slot, 63 slots. }
  DpMstSetLink(@Manager, 540000, 4, 1);
  DpMstBeginAtomicState(@Manager, State);
  CheckValue(State.PbnDivider, 40 shl 12, 'pbn_div of HBR2 x4');
  CheckValue(State.TotalSlots, 63, '63 slots (8b/10b)');
  CheckValue(DpMstAtomicFindTimeSlots(State, 0, 1, 0, 1063), 27, '1063 PBN: 27 slots');
  CheckValue(State.PendingCrtcMask, 1, 'the CRTC pending');
  CheckValue(DpMstAtomicFindTimeSlots(State, Child, 1, 1, 1000), 25, '1000 PBN: 25 slots');
  CheckValue(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort), 0, 'the check passes');
  CheckValue(DpMstAtomicPayloadOf(State, 0, 1)^.Vcpi, 1, 'VCPI 1');
  CheckValue(DpMstAtomicPayloadOf(State, Child, 1)^.Vcpi, 2, 'VCPI 2');
  CheckValue(DpMstAtomicCheck(@Manager, State, 1, FailingBranch, FailingPort), DpMstErrorInvalid,
    'two payloads with max_payloads 1: -EINVAL');
  { The second hub's sink has 1280 PBN. }
  DpMstAtomicFindTimeSlots(State, Child, 1, 1, 1300);
  CheckValue(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort), DpMstErrorNoSpace,
    '1300 PBN on a 1280 PBN port: -ENOSPC');
  Check((FailingBranch = Child) and (FailingPort = 1), 'the failing port named');
  DpMstAtomicFindTimeSlots(State, Child, 1, 1, 1000);
  { Released: PBN 0, the VCPI's bit free; no allocation again in one state. }
  CheckValue(DpMstAtomicReleaseTimeSlots(State, 0, 1, 0, -1, True, True), 0, 'release');
  Check(DpMstAtomicPayloadOf(State, 0, 1)^.Delete and (DpMstAtomicPayloadOf(State, 0, 1)^.Pbn = 0),
    'the payload to delete');
  CheckValue(State.PayloadMask, 2, 'VCPI 1 free');
  CheckValue(DpMstAtomicFindTimeSlots(State, 0, 1, 0, 500), DpMstErrorInvalid, 'no allocation after a release');
  CheckValue(DpMstAtomicReleaseTimeSlots(State, Child, 1, 1, 1, False, False), 0, 'no modeset: nothing released');
  Check(not DpMstAtomicPayloadOf(State, Child, 1)^.Delete, 'the payload kept');
  { Slots run out on HBR x1 (5 PBN a slot... 1000 PBN wants 200). }
  DpMstBeginAtomicState(@Manager, State);
  DpMstAtomicSetLink(State, 162000, 1, 1);
  Check(DpMstAtomicFindTimeSlots(State, 0, 1, 0, 1000) > 63, 'RBR x1: more slots than the link has');
  CheckValue(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort), DpMstErrorNoSpace,
    'not enough time slots: -ENOSPC');
  { The sink on port 1 unplugged: still a connector, not connected; a
    payload there has no PBN to use. }
  SendConnectionStatus(1, DpPeerDeviceSstSink);
  Check(DpMstSyncConnectors(@Manager, Table, Added, Removed, RemovedCount), 'the sync after a CSN');
  Check(not Table.Entries[EntryWithPath(Table, 'mst:77-1')].Connected, 'mst:77-1 disconnected');
  CheckValue(RemovedCount, 0, 'its connector stays');
  DpMstBeginAtomicState(@Manager, State);
  DpMstAtomicSetLink(State, 540000, 4, 1);
  DpMstAtomicFindTimeSlots(State, 0, 1, 0, 500);
  CheckValue(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort), DpMstErrorInvalid,
    'a payload on a port without PBN: -EINVAL');
  { Suspend and resume. }
  DpMstSuspend(@Manager);
  CheckValue(Dpcd[DpcdMstmControl], DpMstEnable or DpUpstreamIsSource, 'suspend: MSTM_CTRL without UP_REQ_EN');
  Check(not Manager.Branches[0].LinkAddressSent and not Manager.Branches[Child].LinkAddressSent,
    'suspend: every LINK_ADDRESS to send again');
  { The hub forgot its GUID. }
  FillChar(Dpcd[DpcdGuid], 16, 0);
  Requests0 := RequestCount;
  CheckValue(DpMstResume(@Manager), 0, 'resume');
  CheckValue(Dpcd[DpcdMstmControl], 7, 'resume: MSTM_CTRL with UP_REQ_EN');
  Check(Dpcd[DpcdGuid + 6] and $F0 = $40, 'resume: a GUID written to the hub that forgot it');
  Check(RequestCount > Requests0, 'resume: the topology probed again');
  AllSent := True;
  for Index := 0 to DpMstMaximumBranches - 1 do
    if Manager.Branches[Index].InUse and not Manager.Branches[Index].LinkAddressSent then
      AllSent := False;
  Check(AllSent, 'resume: every branch probed');
  AuxFails := True;
  CheckValue(DpMstResume(@Manager), -1, 'resume with the hub gone (undocked)');
  AuxFails := False;
  { The second hub unplugged: its ports' connectors go. }
  SendConnectionStatus(2, DpPeerDeviceNone);
  DpMstSyncConnectors(@Manager, Table, Added, Removed, RemovedCount);
  CheckValue(RemovedCount, 2, 'the second hub''s two connectors removed');
  Entry := EntryWithPath(Table, 'mst:77-2-1');
  Check(Entry < 0, 'mst:77-2-1 gone');
  Check((Removed[0] >= 100) and (Removed[1] >= 100), 'their slots given back');
  Check(EntryWithPath(Table, 'mst:77-2') >= 0, 'the port itself keeps its connector');
  { MST off: every connector goes. }
  DpMstSetMst(@Manager, False);
  DpMstSyncConnectors(@Manager, Table, Added, Removed, RemovedCount);
  CheckValue(RemovedCount, 3, 'MST off: the rest removed');
  CheckValue(Table.Count, 0, 'the table empty');
end;

begin
  TestArithmetic;
  TestCrcAndHeaders;
  TestRequestRoundTrips;
  TestManager;
  TestAtomicConnectorsAndResume;
  WriteLn('dp-mst-test: ', Checks - Failures, ' of ', Checks, ' checks passed');
  if Failures > 0 then
    Halt(1);
end.
