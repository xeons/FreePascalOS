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
  The IPC router (Qualcomm.Qrtr) against Linux's net/qrtr: the header
  and control packet layouts and the constants against gcc's for
  Linux's own definitions (WirelessTest.QualcommLayouts.inc), and a
  conversation with a modelled remote node: HELLO first, the server's
  arrival, a QMI request and its response by transaction id, an
  indication, confirm_rx and RESUME_TX in both directions, the flow
  control's limit, BYE.
}
unit WirelessTest.QualcommQrtr;

{$mode objfpc}{$H+}

interface

procedure TestQualcommQrtr;

implementation

uses
  SysUtils,
  TestChecks,
  Qualcomm.QmiEncoding,
  Qualcomm.Qrtr,
  QualcommWireless.QmiMessages;

{$I WirelessTest.QualcommLayouts.inc}

type
  TModel = record
    Sent: array[0..31] of TBytes;
    SentCount: Integer;
    Arrived, Departed: Integer;
    ServerNode, ServerPort: LongWord;
    Indications: Integer;
    LastIndication: LongWord;
    Refuse: Boolean;
  end;
  PModel = ^TModel;

var
  Model: TModel;
  Router: TQrtrRouter;
  IndicationSpace: array[0..4095] of Byte;

function ModelTransmit(Context: Pointer; Data: PByte; Length: LongWord): Integer;
var
  Item: PModel;
begin
  Item := PModel(Context);
  if Item^.Refuse then
    Exit(-11);
  SetLength(Item^.Sent[Item^.SentCount mod 32], Length);
  Move(Data^, Item^.Sent[Item^.SentCount mod 32][0], Length);
  Inc(Item^.SentCount);
  Result := 0;
end;

procedure ModelServerChanged(Context: Pointer; Arrived: Boolean; const Server: TQrtrServer);
begin
  if Arrived then
  begin
    Inc(PModel(Context)^.Arrived);
    PModel(Context)^.ServerNode := Server.Node;
    PModel(Context)^.ServerPort := Server.Port;
  end
  else
    Inc(PModel(Context)^.Departed);
end;

procedure ModelIndication(Context: Pointer; MessageId: LongWord; Message: Pointer);
begin
  Inc(PModel(Context)^.Indications);
  PModel(Context)^.LastIndication := MessageId;
end;

function LastSent: TBytes;
begin
  Result := Model.Sent[(Model.SentCount - 1) mod 32];
end;

function Packet(PacketType, SourceNode, SourcePort, DestinationNode, DestinationPort: LongWord;
  const Payload: TBytes; ConfirmReceive: Boolean = False): TBytes;
var
  Header: TQrtrHeaderV1;
  Padded: Integer;
begin
  Result := nil;
  QrtrBuildHeader(Header, PacketType, SourceNode, SourcePort, DestinationNode, DestinationPort, Length(Payload),
    ConfirmReceive);
  Padded := (Length(Payload) + 3) and not 3;
  SetLength(Result, SizeOf(Header) + Padded);
  FillChar(Result[0], Length(Result), 0);
  Move(Header, Result[0], SizeOf(Header));
  if Length(Payload) > 0 then
    Move(Payload[0], Result[SizeOf(Header)], Length(Payload));
end;

function Control(Command, A, B, C, D: LongWord): TBytes;
var
  Item: TQrtrControlPacket;
begin
  Result := nil;
  FillChar(Item, SizeOf(Item), 0);
  Item.Command := Command;
  Item.Service := A;
  Item.Instance := B;
  Item.Node := C;
  Item.Port := D;
  SetLength(Result, SizeOf(Item));
  Move(Item, Result[0], SizeOf(Item));
end;

function Post(const Data: TBytes): Integer;
begin
  Result := QrtrPost(Router, @Data[0], Length(Data));
end;

procedure TestLayouts;
var
  V1: TQrtrHeaderV1;
  V2: TQrtrHeaderV2;
  C: TQrtrControlPacket;
begin
  Check(SizeOf(TQrtrHeaderV1) = QcomSize_qrtr_hdr_v1, 'qrtr: sizeof(struct qrtr_hdr_v1)');
  Check((PtrUInt(@V1.PacketType) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_type) and
    (PtrUInt(@V1.SourceNode) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_src_node_id) and
    (PtrUInt(@V1.SourcePort) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_src_port_id) and
    (PtrUInt(@V1.ConfirmReceive) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_confirm_rx) and
    (PtrUInt(@V1.Size) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_size) and
    (PtrUInt(@V1.DestinationNode) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_dst_node_id) and
    (PtrUInt(@V1.DestinationPort) - PtrUInt(@V1) = QcomAt_qrtr_hdr_v1_dst_port_id), 'qrtr: struct qrtr_hdr_v1 fields');
  Check(SizeOf(TQrtrHeaderV2) = QcomSize_qrtr_hdr_v2, 'qrtr: sizeof(struct qrtr_hdr_v2)');
  Check((PtrUInt(@V2.PacketType) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_type) and
    (PtrUInt(@V2.Flags) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_flags) and
    (PtrUInt(@V2.OptionLength) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_optlen) and
    (PtrUInt(@V2.Size) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_size) and
    (PtrUInt(@V2.SourceNode) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_src_node_id) and
    (PtrUInt(@V2.SourcePort) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_src_port_id) and
    (PtrUInt(@V2.DestinationNode) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_dst_node_id) and
    (PtrUInt(@V2.DestinationPort) - PtrUInt(@V2) = QcomAt_qrtr_hdr_v2_dst_port_id), 'qrtr: struct qrtr_hdr_v2 fields');
  Check(SizeOf(TQrtrControlPacket) = QcomSize_qrtr_ctrl_pkt, 'qrtr: sizeof(struct qrtr_ctrl_pkt)');
  Check((PtrUInt(@C.Service) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_server_service) and
    (PtrUInt(@C.Instance) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_server_instance) and
    (PtrUInt(@C.Node) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_server_node) and
    (PtrUInt(@C.Port) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_server_port) and
    (PtrUInt(@C.ClientNode) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_client_node) and
    (PtrUInt(@C.ClientPort) - PtrUInt(@C) = QcomAt_qrtr_ctrl_pkt_client_port), 'qrtr: struct qrtr_ctrl_pkt fields');
  Check((QrtrNodeBroadcast = QcomValue_QRTR_NODE_BCAST) and (QrtrPortControl = QcomValue_QRTR_PORT_CTRL) and
    (QrtrPortControlLegacy = QcomValue_QRTR_PORT_CTRL_LEGACY) and
    (QrtrProtocolVersion1 = QcomValue_QRTR_PROTO_VER_1) and (QrtrProtocolVersion2 = QcomValue_QRTR_PROTO_VER_2) and
    (QrtrFirstEphemeralPort = QcomValue_QRTR_MIN_EPH_SOCKET) and
    (QrtrFlagsConfirmReceive = QcomValue_QRTR_FLAGS_CONFIRM_RX) and
    (QrtrTransmitFlowHigh = QcomValue_QRTR_TX_FLOW_HIGH) and (QrtrTransmitFlowLow = QcomValue_QRTR_TX_FLOW_LOW) and
    (LongInt(QrtrEndpointNodeAuto) = QcomValue_QRTR_EP_NID_AUTO), 'qrtr: constants are Linux''s');
  Check((QrtrTypeData = QcomValue_QRTR_TYPE_DATA) and (QrtrTypeHello = QcomValue_QRTR_TYPE_HELLO) and
    (QrtrTypeBye = QcomValue_QRTR_TYPE_BYE) and (QrtrTypeNewServer = QcomValue_QRTR_TYPE_NEW_SERVER) and
    (QrtrTypeDelServer = QcomValue_QRTR_TYPE_DEL_SERVER) and (QrtrTypeDelClient = QcomValue_QRTR_TYPE_DEL_CLIENT) and
    (QrtrTypeResumeTransmit = QcomValue_QRTR_TYPE_RESUME_TX) and (QrtrTypeExit = QcomValue_QRTR_TYPE_EXIT) and
    (QrtrTypePing = QcomValue_QRTR_TYPE_PING) and (QrtrTypeNewLookup = QcomValue_QRTR_TYPE_NEW_LOOKUP) and
    (QrtrTypeDelLookup = QcomValue_QRTR_TYPE_DEL_LOOKUP), 'qrtr: packet types are Linux''s');
end;

const
  RemoteNode = 7;
  RemotePort = 3;
  Handlers: array[0..0] of TQmiHandler = (
    (MessageType: QmiIndication; MessageId: QmiWlfwFwReadyIndV01;
      Elements: @QmiWlanfwFwReadyIndMsgV01Elements[0]; DecodedSize: SizeOf(TQmiWlanfwFwReadyIndMsgV01)));

procedure TestConversation;
var
  Sent, Message: TBytes;
  Request: TQmiWlanfwHostCapReqMsgV01;
  Response: TQmiWlanfwHostCapRespMsgV01;
  Transaction: PQmiTransaction;
  Index, Status: Integer;
  Payload: TBytes;
  ResumeCount: Integer;
begin
  FillChar(Model, SizeOf(Model), 0);
  QrtrInitialize(Router, @Model, @ModelTransmit, @ModelServerChanged);
  QmiSetHandlers(Router, @Handlers[0], 1, @ModelIndication, @IndicationSpace, SizeOf(IndicationSpace));
  { Nothing before HELLO. }
  QmiConnect(Router, RemoteNode, RemotePort);
  FillChar(Request, SizeOf(Request), 0);
  Transaction := QmiTransactionInitialize(Router, @QmiWlanfwHostCapRespMsgV01Elements[0], @Response);
  Check(QmiSendRequest(Router, Transaction, QmiWlanfwHostCapReqV01, QmiWlanfwHostCapReqMsgV01MaxLen,
    @QmiWlanfwHostCapReqMsgV01Elements[0], @Request) = QrtrErrorTryAgain, 'qrtr: no data goes before HELLO');
  QmiTransactionCancel(Router, Transaction);
  Router.Connected := False;
  Check((QrtrSayHello(Router) = 0) and (Model.SentCount = 1), 'qrtr: HELLO sent');
  Sent := LastSent;
  Check(BytesToHex(@Sent[0], Length(Sent)) =
    '01000000' + '02000000' + '01000000' + 'feffffff' + '00000000' + '14000000' + 'ffffffff' + 'feffffff' +
    '02000000' + '00000000000000000000000000000000',
    'qrtr: HELLO is a version 1 header from node 1''s control port with a 20-byte control packet');
  { The remote's HELLO names its node. }
  Check(Post(Packet(QrtrTypeHello, RemoteNode, QrtrPortControl, QrtrLocalNode, QrtrPortControl,
    Control(QrtrTypeHello, 0, 0, 0, 0))) = 0, 'qrtr: remote HELLO accepted');
  Check(Router.RemoteNode = RemoteNode, 'qrtr: the node id comes from the first packet');
  { qmi_add_lookup(WLFW 0x45, version 1, instance 1) and the server. }
  QmiAddLookup(Router, QmiServiceWlanFirmware, Ath11kQmiWlfwServiceVersV01, Ath11kQmiWlfwServiceInsIdV01Qca6390);
  Check(Router.LookupInstance = $101, 'qrtr: the lookup''s instance is version | instance << 8');
  Check(Post(Packet(QrtrTypeNewServer, RemoteNode, QrtrPortControl, QrtrNodeBroadcast, QrtrPortControl,
    Control(QrtrTypeNewServer, $45, $102, RemoteNode, 9))) = 0, 'qrtr: NEW_SERVER of another instance accepted');
  Check(Model.Arrived = 0, 'qrtr: another instance does not match the lookup');
  Check(Post(Packet(QrtrTypeNewServer, RemoteNode, QrtrPortControl, QrtrNodeBroadcast, QrtrPortControl,
    Control(QrtrTypeNewServer, $45, $101, RemoteNode, RemotePort))) = 0, 'qrtr: NEW_SERVER accepted');
  Check((Model.Arrived = 1) and (Model.ServerNode = RemoteNode) and (Model.ServerPort = RemotePort),
    'qrtr: the WLFW server reported with its node and port');
  QmiConnect(Router, Model.ServerNode, Model.ServerPort);
  { A request and its response. }
  Request.NumClientsValid := 1;
  Request.NumClients := 1;
  Transaction := QmiTransactionInitialize(Router, @QmiWlanfwHostCapRespMsgV01Elements[0], @Response);
  Check(Transaction^.Id = 1, 'qrtr: transaction ids count on');
  Status := QmiSendRequest(Router, Transaction, QmiWlanfwHostCapReqV01, QmiWlanfwHostCapReqMsgV01MaxLen,
    @QmiWlanfwHostCapReqMsgV01Elements[0], @Request);
  Sent := LastSent;
  Check((Status = 0) and (PQrtrHeaderV1(@Sent[0])^.PacketType = QrtrTypeData) and
    (PQrtrHeaderV1(@Sent[0])^.SourcePort = QrtrFirstEphemeralPort) and
    (PQrtrHeaderV1(@Sent[0])^.DestinationNode = RemoteNode) and
    (PQrtrHeaderV1(@Sent[0])^.DestinationPort = RemotePort) and (PQrtrHeaderV1(@Sent[0])^.Size = 14) and
    (BytesToHex(@Sent[32], 14) = '00010034000700' + '10040001000000'), 'qrtr: the host capability request');
  FillChar(Response, SizeOf(Response), 0);
  Payload := HexToBytes('02010034000700' + '02040001003000');
  Check(Post(Packet(QrtrTypeData, RemoteNode, RemotePort, QrtrLocalNode, QrtrFirstEphemeralPort, Payload)) = 0,
    'qrtr: the response accepted');
  Check(Transaction^.Completed and (Transaction^.Result >= 0) and (Response.Resp.Result = 1) and
    (Response.Resp.Error = $30), 'qrtr: the response matched by transaction id and decoded');
  QmiTransactionCancel(Router, Transaction);
  { An indication with confirm_rx asks for RESUME_TX back. }
  Index := Model.SentCount;
  Payload := HexToBytes('04050021000000');
  Check(Post(Packet(QrtrTypeData, RemoteNode, RemotePort, QrtrLocalNode, QrtrFirstEphemeralPort, Payload,
    True)) = 0, 'qrtr: an indication accepted');
  Check((Model.Indications = 1) and (Model.LastIndication = QmiWlfwFwReadyIndV01), 'qrtr: FW_READY_IND handled');
  Sent := LastSent;
  Check((Model.SentCount = Index + 1) and (PQrtrHeaderV1(@Sent[0])^.PacketType = QrtrTypeResumeTransmit) and
    (PQrtrHeaderV1(@Sent[0])^.SourcePort = QrtrFirstEphemeralPort) and
    (PQrtrHeaderV1(@Sent[0])^.DestinationNode = RemoteNode) and
    (PQrtrHeaderV1(@Sent[0])^.DestinationPort = RemotePort) and
    (PQrtrControlPacket(@Sent[32])^.ClientNode = QrtrLocalNode) and
    (PQrtrControlPacket(@Sent[32])^.ClientPort = QrtrFirstEphemeralPort), 'qrtr: RESUME_TX sent for confirm_rx');
  { The flow control: confirm_rx on the 5th, refused at 10 until RESUME_TX. }
  Router.FlowPending := 0;
  ResumeCount := 0;
  for Index := 1 to 12 do
  begin
    Transaction := QmiTransactionInitialize(Router, nil, nil);
    Status := QmiSendRequest(Router, Transaction, QmiWlanfwHostCapReqV01, QmiWlanfwHostCapReqMsgV01MaxLen,
      @QmiWlanfwHostCapReqMsgV01Elements[0], @Request);
    QmiTransactionCancel(Router, Transaction);
    Sent := LastSent;
    if (Status = 0) and (PQrtrHeaderV1(@Sent[0])^.ConfirmReceive <> 0) then
      Inc(ResumeCount);
    if Index <= 10 then
      Check(Status = 0, 'qrtr: data packet ' + IntToStr(Index) + ' sent')
    else
      Check(Status = QrtrErrorTryAgain, 'qrtr: data packet ' + IntToStr(Index) + ' waits for RESUME_TX');
  end;
  Check(ResumeCount = 1, 'qrtr: confirm_rx set once, on the 5th pending packet');
  Message := Control(QrtrTypeResumeTransmit, RemoteNode, RemotePort, 0, 0);
  Check(Post(Packet(QrtrTypeResumeTransmit, RemoteNode, RemotePort, QrtrLocalNode, QrtrFirstEphemeralPort,
    Message)) = 0, 'qrtr: RESUME_TX accepted');
  Transaction := QmiTransactionInitialize(Router, nil, nil);
  Check(QmiSendRequest(Router, Transaction, QmiWlanfwHostCapReqV01, QmiWlanfwHostCapReqMsgV01MaxLen,
    @QmiWlanfwHostCapReqMsgV01Elements[0], @Request) = 0, 'qrtr: RESUME_TX lets data go again');
  QmiTransactionCancel(Router, Transaction);
  { Bad packets. }
  Message := Packet(QrtrTypeData, RemoteNode, RemotePort, QrtrLocalNode, QrtrFirstEphemeralPort, Payload);
  SetLength(Message, Length(Message) - 4);
  Check(Post(Message) = QrtrErrorInvalid, 'qrtr: a packet shorter than its size is refused');
  Message := Packet(QrtrTypeHello, RemoteNode, RemotePort, QrtrLocalNode, QrtrFirstEphemeralPort,
    Control(QrtrTypeHello, 0, 0, 0, 0));
  Check(Post(Message) = QrtrErrorInvalid, 'qrtr: a control packet to a data port is refused');
  { A version 2 header. }
  SetLength(Message, 16 + 8);
  FillChar(Message[0], Length(Message), 0);
  Message[0] := QrtrProtocolVersion2;
  Message[1] := QrtrTypeData;
  Message[4] := 7;
  PWord(@Message[8])^ := RemoteNode;
  PWord(@Message[10])^ := RemotePort;
  PWord(@Message[12])^ := QrtrLocalNode;
  PWord(@Message[14])^ := QrtrFirstEphemeralPort;
  Move(Payload[0], Message[16], 7);
  Check(Post(Message) = 0, 'qrtr: a version 2 packet accepted');
  Check(Model.Indications = 2, 'qrtr: the version 2 indication handled');
  { BYE drops the remote's servers. }
  Check(Post(Packet(QrtrTypeBye, RemoteNode, QrtrPortControl, QrtrLocalNode, QrtrPortControl,
    Control(QrtrTypeBye, 0, 0, 0, 0))) = 0, 'qrtr: BYE accepted');
  Check((Model.Departed = 1) and not Router.Connected, 'qrtr: BYE removes the server and the connection');
end;

procedure TestQualcommQrtr;
begin
  TestLayouts;
  TestConversation;
end;

end.
