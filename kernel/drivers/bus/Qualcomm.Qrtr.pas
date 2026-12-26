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
  The IPC router (Linux 7.3.7's net/qrtr: af_qrtr.c, ns.c and mhi.c,
  GPL-2.0) for one remote node behind one endpoint (the Wi-Fi chip's
  IPCR channels on MHI), with the name service and the QMI client
  layer (drivers/soc/qcom/qmi_interface.c: lookups, transactions,
  indication handlers) folded in:

  - qrtr_node_enqueue's version 1 header (32 bytes, the payload padded
    to 4), HELLO first (nothing else goes before it), the flow control
    (confirm_rx on the 5th pending packet, -EAGAIN at 10 until
    RESUME_TX);
  - qrtr_endpoint_post's checks for version 1 and 2 headers, the node
    id taken from the first packet, NEW_SERVER's node, RESUME_TX, the
    RESUME_TX sent back for a packet with confirm_rx;
  - the name service's server table from NEW_SERVER, DEL_SERVER and
    BYE, reported to the lookup (qmi_add_lookup's instance is version
    | instance << 8);
  - qmi_send_request and the response matched by transaction id
    (idr_alloc_cyclic from 0), indications by type and message id.

  Pure: the owner sends through Transmit and calls QrtrPost with what
  the endpoint received.
}
unit Qualcomm.Qrtr;

{$mode objfpc}
{$pointermath on}

interface

uses
  Qualcomm.QmiEncoding;

const
  QrtrNodeBroadcast = $FFFFFFFF;
  QrtrPortControl = $FFFFFFFE;
  QrtrPortControlLegacy = $FFFF;
  QrtrEndpointNodeAuto = $FFFFFFFF;
  QrtrLocalNode = 1;
  QrtrProtocolVersion1 = 1;
  QrtrProtocolVersion2 = 3;
  QrtrFlagsConfirmReceive = 1;
  QrtrTransmitFlowHigh = 10;
  QrtrTransmitFlowLow = 5;
  QrtrFirstEphemeralPort = $4000;
  { enum qrtr_pkt_type. }
  QrtrTypeData = 1;
  QrtrTypeHello = 2;
  QrtrTypeBye = 3;
  QrtrTypeNewServer = 4;
  QrtrTypeDelServer = 5;
  QrtrTypeDelClient = 6;
  QrtrTypeResumeTransmit = 7;
  QrtrTypeExit = 8;
  QrtrTypePing = 9;
  QrtrTypeNewLookup = 10;
  QrtrTypeDelLookup = 11;
  QrtrHeaderV1Size = 32;
  QrtrHeaderV2Size = 16;
  QrtrControlPacketSize = 20;
  QrtrMaximumPacket = 8192;
  QrtrMaximumServers = 16;
  QrtrMaximumTransactions = 8;
  QrtrErrorInvalid = -22;
  QrtrErrorTryAgain = -11;
  QrtrErrorNoDevice = -19;
  QrtrErrorTimedOut = -110;

type
  { struct qrtr_hdr_v1. }
  TQrtrHeaderV1 = packed record
    Version: LongWord;
    PacketType: LongWord;
    SourceNode: LongWord;
    SourcePort: LongWord;
    ConfirmReceive: LongWord;
    Size: LongWord;
    DestinationNode: LongWord;
    DestinationPort: LongWord;
  end;
  PQrtrHeaderV1 = ^TQrtrHeaderV1;

  { struct qrtr_hdr_v2. }
  TQrtrHeaderV2 = packed record
    Version: Byte;
    PacketType: Byte;
    Flags: Byte;
    OptionLength: Byte;
    Size: LongWord;
    SourceNode: Word;
    SourcePort: Word;
    DestinationNode: Word;
    DestinationPort: Word;
  end;
  PQrtrHeaderV2 = ^TQrtrHeaderV2;

  { struct qrtr_ctrl_pkt: the command, then server or client. }
  TQrtrControlPacket = packed record
    Command: LongWord;
    case Integer of
      0: (Service, Instance, Node, Port: LongWord);
      1: (ClientNode, ClientPort: LongWord);
  end;
  PQrtrControlPacket = ^TQrtrControlPacket;

  TQrtrServer = record
    Used: Boolean;
    Service: LongWord;
    Instance: LongWord;
    Node: LongWord;
    Port: LongWord;
  end;

  { struct qmi_msg_handler. }
  TQmiIndicationRoutine = procedure(Context: Pointer; MessageId: LongWord; Message: Pointer);
  TQmiHandler = record
    MessageType: LongWord;
    MessageId: LongWord;
    Elements: PQmiElementInfo;
    DecodedSize: LongWord;
  end;
  PQmiHandler = ^TQmiHandler;

  { struct qmi_txn. }
  TQmiTransaction = record
    Used: Boolean;
    Id: LongWord;
    Elements: PQmiElementInfo;
    Destination: Pointer;
    Completed: Boolean;
    Result: Integer;
  end;
  PQmiTransaction = ^TQmiTransaction;

  TQrtrTransmit = function(Context: Pointer; Data: PByte; Length: LongWord): Integer;
  TQrtrServerChange = procedure(Context: Pointer; Arrived: Boolean; const Server: TQrtrServer);

  TQrtrRouter = record
    Context: Pointer;
    Transmit: TQrtrTransmit;
    ServerChanged: TQrtrServerChange;
    Indication: TQmiIndicationRoutine;
    RemoteNode: LongWord;
    HelloSent: Boolean;
    HelloReceived: Boolean;
    Servers: array[0..QrtrMaximumServers - 1] of TQrtrServer;
    { The QMI client: one socket, one lookup, one server it talks to. }
    Port: LongWord;
    LookupService: LongWord;
    LookupInstance: LongWord;
    HaveLookup: Boolean;
    ServerNode: LongWord;
    ServerPort: LongWord;
    Connected: Boolean;
    FlowPending: LongWord;
    FlowFailed: Boolean;
    NextTransaction: LongWord;
    Transactions: array[0..QrtrMaximumTransactions - 1] of TQmiTransaction;
    Handlers: PQmiHandler;
    HandlerCount: Integer;
    IndicationBuffer: Pointer;
    IndicationBufferSize: LongWord;
    InvalidPackets: LongWord;
    Packet: array[0..QrtrMaximumPacket + QrtrHeaderV1Size - 1] of Byte;
  end;
  PQrtrRouter = ^TQrtrRouter;

procedure QrtrInitialize(var Router: TQrtrRouter; Context: Pointer; Transmit: TQrtrTransmit;
  ServerChanged: TQrtrServerChange);
{ qrtr_hello_work's first half: HELLO to the endpoint. }
function QrtrSayHello(var Router: TQrtrRouter): Integer;
{ qrtr_endpoint_post. }
function QrtrPost(var Router: TQrtrRouter; Data: PByte; Length: LongWord): Integer;
{ qmi_handle_init's handlers (the buffer holds the largest decoded
  indication) and qmi_add_lookup (service, version, instance). }
procedure QmiSetHandlers(var Router: TQrtrRouter; Handlers: PQmiHandler; Count: Integer;
  Indication: TQmiIndicationRoutine; Buffer: Pointer; BufferSize: LongWord);
function QmiAddLookup(var Router: TQrtrRouter; Service, Version, Instance: LongWord): Integer;
{ kernel_connect to the server the lookup found. }
procedure QmiConnect(var Router: TQrtrRouter; Node, Port: LongWord);
{ qmi_txn_init: a transaction whose response decodes into Destination. }
function QmiTransactionInitialize(var Router: TQrtrRouter; Elements: PQmiElementInfo; Destination: Pointer): PQmiTransaction;
procedure QmiTransactionCancel(var Router: TQrtrRouter; Transaction: PQmiTransaction);
{ qmi_send_request to the connected server; MaximumLength is the
  message's *_MAX_LEN. }
function QmiSendRequest(var Router: TQrtrRouter; Transaction: PQmiTransaction; MessageId, MaximumLength: LongWord;
  Elements: PQmiElementInfo; Structure: Pointer): Integer;
{ For the host test and the log: the header of a version 1 packet. }
procedure QrtrBuildHeader(var Header: TQrtrHeaderV1; PacketType, SourceNode, SourcePort, DestinationNode,
  DestinationPort, Size: LongWord; ConfirmReceive: Boolean);

implementation

uses
  Runtime.Memory;

procedure QrtrInitialize(var Router: TQrtrRouter; Context: Pointer; Transmit: TQrtrTransmit;
  ServerChanged: TQrtrServerChange);
begin
  ZeroMemory(@Router, SizeOf(Router));
  Router.Context := Context;
  Router.Transmit := Transmit;
  Router.ServerChanged := ServerChanged;
  Router.RemoteNode := QrtrEndpointNodeAuto;
  Router.Port := QrtrFirstEphemeralPort;
end;

procedure QrtrBuildHeader(var Header: TQrtrHeaderV1; PacketType, SourceNode, SourcePort, DestinationNode,
  DestinationPort, Size: LongWord; ConfirmReceive: Boolean);
begin
  Header.Version := QrtrProtocolVersion1;
  Header.PacketType := PacketType;
  Header.SourceNode := SourceNode;
  Header.SourcePort := SourcePort;
  Header.ConfirmReceive := Ord(ConfirmReceive);
  Header.Size := Size;
  Header.DestinationNode := DestinationNode;
  Header.DestinationPort := DestinationPort;
end;

{ qrtr_node_enqueue. }
function Enqueue(var Router: TQrtrRouter; PacketType, SourceNode, SourcePort, DestinationNode,
  DestinationPort: LongWord; Payload: PByte; Length: LongWord): Integer;
var
  ConfirmReceive: Boolean;
  Padded: LongWord;
begin
  if not Router.HelloSent and (PacketType <> QrtrTypeHello) then
    Exit(QrtrErrorTryAgain);
  if Length > QrtrMaximumPacket then
    Exit(QrtrErrorInvalid);
  { qrtr_tx_wait: data only. }
  ConfirmReceive := False;
  if PacketType = QrtrTypeData then
  begin
    if Router.FlowFailed then
    begin
      Router.FlowFailed := False;
      ConfirmReceive := True;
    end
    else
    begin
      if Router.FlowPending >= QrtrTransmitFlowHigh then
        Exit(QrtrErrorTryAgain);
      Inc(Router.FlowPending);
      ConfirmReceive := Router.FlowPending = QrtrTransmitFlowLow;
    end;
  end;
  if DestinationPort = QrtrPortControl then
    DestinationNode := Router.RemoteNode;
  QrtrBuildHeader(PQrtrHeaderV1(@Router.Packet[0])^, PacketType, SourceNode, SourcePort, DestinationNode,
    DestinationPort, Length, ConfirmReceive);
  Padded := (Length + 3) and not LongWord(3);
  ZeroMemory(@Router.Packet[QrtrHeaderV1Size], Padded);
  if Length > 0 then
    CopyMemory(@Router.Packet[QrtrHeaderV1Size], Payload, Length);
  Result := Router.Transmit(Router.Context, @Router.Packet[0], QrtrHeaderV1Size + Padded);
  if (Result = 0) and (PacketType = QrtrTypeHello) then
    Router.HelloSent := True;
  if (Result <> 0) and ConfirmReceive then
    Router.FlowFailed := True;
end;

function SendControl(var Router: TQrtrRouter; SourcePort, DestinationNode, DestinationPort: LongWord;
  const Packet: TQrtrControlPacket): Integer;
begin
  Result := Enqueue(Router, Packet.Command, QrtrLocalNode, SourcePort, DestinationNode, DestinationPort,
    @Packet, SizeOf(Packet));
end;

function QrtrSayHello(var Router: TQrtrRouter): Integer;
var
  Packet: TQrtrControlPacket;
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Command := QrtrTypeHello;
  Result := SendControl(Router, QrtrPortControl, Router.RemoteNode, QrtrPortControl, Packet);
end;

function LookupMatches(const Router: TQrtrRouter; const Server: TQrtrServer): Boolean;
begin
  Result := Router.HaveLookup and (Server.Service = Router.LookupService) and
    ((Router.LookupInstance = 0) or (Router.LookupInstance = Server.Instance));
end;

procedure ServerNew(var Router: TQrtrRouter; Service, Instance, Node, Port: LongWord);
var
  Index, Free: Integer;
begin
  Free := -1;
  for Index := 0 to QrtrMaximumServers - 1 do
    if Router.Servers[Index].Used and (Router.Servers[Index].Node = Node) and
      (Router.Servers[Index].Port = Port) then
    begin
      { server_add replaces a server on the same node and port. }
      Free := Index;
      Break;
    end
    else if not Router.Servers[Index].Used and (Free < 0) then
      Free := Index;
  if Free < 0 then
    Exit;
  Router.Servers[Free].Used := True;
  Router.Servers[Free].Service := Service;
  Router.Servers[Free].Instance := Instance;
  Router.Servers[Free].Node := Node;
  Router.Servers[Free].Port := Port;
  if LookupMatches(Router, Router.Servers[Free]) and Assigned(Router.ServerChanged) then
    Router.ServerChanged(Router.Context, True, Router.Servers[Free]);
end;

procedure ServerDelete(var Router: TQrtrRouter; Index: Integer);
var
  Server: TQrtrServer;
begin
  Server := Router.Servers[Index];
  Router.Servers[Index].Used := False;
  if Router.Connected and (Server.Node = Router.ServerNode) and (Server.Port = Router.ServerPort) then
    Router.Connected := False;
  if LookupMatches(Router, Server) and Assigned(Router.ServerChanged) then
    Router.ServerChanged(Router.Context, False, Server);
end;

procedure HandleControl(var Router: TQrtrRouter; SourceNode: LongWord; Packet: PQrtrControlPacket; Size: LongWord);
var
  Index: Integer;
begin
  case Packet^.Command of
    QrtrTypeHello:
      Router.HelloReceived := True;
    QrtrTypeNewServer:
      { ctrl_cmd_new_server: a port 0 is the sender's own. }
      if Packet^.Port <> 0 then
        ServerNew(Router, Packet^.Service, Packet^.Instance, Packet^.Node, Packet^.Port)
      else
        ServerNew(Router, Packet^.Service, Packet^.Instance, Packet^.Node, SourceNode);
    QrtrTypeDelServer:
      for Index := 0 to QrtrMaximumServers - 1 do
        if Router.Servers[Index].Used and (Router.Servers[Index].Node = Packet^.Node) and
          (Router.Servers[Index].Port = Packet^.Port) then
          ServerDelete(Router, Index);
    QrtrTypeBye:
      for Index := 0 to QrtrMaximumServers - 1 do
        if Router.Servers[Index].Used and (Router.Servers[Index].Node = SourceNode) then
          ServerDelete(Router, Index);
    QrtrTypeDelClient:
      { A remote client went away: QMI's qmi_recv_del_client only matters
        to a QMI service, which the host is not. }
      ;
  end;
end;

{ qmi_handle_message. }
procedure HandleQmi(var Router: TQrtrRouter; Data: PByte; Length: LongWord);
var
  Header: PQmiHeader;
  Index: Integer;
  Handler: PQmiHandler;
  Transaction: PQmiTransaction;
begin
  if Length < QmiHeaderSize then
    Exit;
  Header := PQmiHeader(Data);
  if Header^.MessageType = QmiResponse then
  begin
    for Index := 0 to QrtrMaximumTransactions - 1 do
    begin
      Transaction := @Router.Transactions[Index];
      if Transaction^.Used and (Transaction^.Id = Header^.TransactionId) and not Transaction^.Completed then
      begin
        if (Transaction^.Destination <> nil) and (Transaction^.Elements <> nil) then
          Transaction^.Result := QmiDecodeMessage(Data, Length, Transaction^.Elements, Transaction^.Destination)
        else
          Transaction^.Result := 0;
        Transaction^.Completed := True;
        Exit;
      end;
    end;
    Exit;
  end;
  for Index := 0 to Router.HandlerCount - 1 do
  begin
    Handler := @Router.Handlers[Index];
    if (Handler^.MessageType = Header^.MessageType) and (Handler^.MessageId = Header^.MessageId) then
    begin
      if Handler^.DecodedSize > Router.IndicationBufferSize then
        Exit;
      ZeroMemory(Router.IndicationBuffer, Handler^.DecodedSize);
      if QmiDecodeMessage(Data, Length, Handler^.Elements, Router.IndicationBuffer) >= 0 then
        if Assigned(Router.Indication) then
          Router.Indication(Router.Context, Header^.MessageId, Router.IndicationBuffer);
      Exit;
    end;
  end;
end;

{ qrtr_send_resume_tx. }
procedure SendResumeTransmit(var Router: TQrtrRouter; SourceNode, SourcePort, DestinationNode, DestinationPort: LongWord);
var
  Packet: TQrtrControlPacket;
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Command := QrtrTypeResumeTransmit;
  Packet.ClientNode := DestinationNode;
  Packet.ClientPort := DestinationPort;
  Enqueue(Router, QrtrTypeResumeTransmit, DestinationNode, DestinationPort, SourceNode, SourcePort, @Packet,
    SizeOf(Packet));
end;

function QrtrPost(var Router: TQrtrRouter; Data: PByte; Length: LongWord): Integer;
var
  PacketType, SourceNode, SourcePort, DestinationNode, DestinationPort, Size, HeaderLength: LongWord;
  ConfirmReceive: Boolean;
  V1: PQrtrHeaderV1;
  V2: PQrtrHeaderV2;
  Payload: PByte;
begin
  if (Length = 0) or ((Length and 3) <> 0) then
  begin
    Inc(Router.InvalidPackets);
    Exit(QrtrErrorInvalid);
  end;
  case Data[0] of
    QrtrProtocolVersion1:
      begin
        if Length < SizeOf(TQrtrHeaderV1) then
          Exit(QrtrErrorInvalid);
        V1 := PQrtrHeaderV1(Data);
        HeaderLength := SizeOf(TQrtrHeaderV1);
        PacketType := V1^.PacketType;
        SourceNode := V1^.SourceNode;
        SourcePort := V1^.SourcePort;
        ConfirmReceive := V1^.ConfirmReceive <> 0;
        DestinationNode := V1^.DestinationNode;
        DestinationPort := V1^.DestinationPort;
        Size := V1^.Size;
      end;
    QrtrProtocolVersion2:
      begin
        if Length < SizeOf(TQrtrHeaderV2) then
          Exit(QrtrErrorInvalid);
        V2 := PQrtrHeaderV2(Data);
        HeaderLength := SizeOf(TQrtrHeaderV2) + V2^.OptionLength;
        PacketType := V2^.PacketType;
        ConfirmReceive := (V2^.Flags and QrtrFlagsConfirmReceive) <> 0;
        SourceNode := V2^.SourceNode;
        SourcePort := V2^.SourcePort;
        DestinationNode := V2^.DestinationNode;
        DestinationPort := V2^.DestinationPort;
        if SourcePort = $FFFE then
          SourcePort := QrtrPortControl;
        if DestinationPort = $FFFE then
          DestinationPort := QrtrPortControl;
        Size := V2^.Size;
      end;
  else
    Inc(Router.InvalidPackets);
    Exit(QrtrErrorInvalid);
  end;
  if DestinationPort = QrtrPortControlLegacy then
    DestinationPort := QrtrPortControl;
  if (Size = 0) or (Size > Length) or (Length <> ((Size + 3) and not LongWord(3)) + HeaderLength) then
  begin
    Inc(Router.InvalidPackets);
    Exit(QrtrErrorInvalid);
  end;
  if ((PacketType = QrtrTypeNewServer) or (PacketType = QrtrTypeResumeTransmit)) and
    (Size < SizeOf(TQrtrControlPacket)) then
    Exit(QrtrErrorInvalid);
  if (DestinationPort <> QrtrPortControl) and (PacketType <> QrtrTypeData) and
    (PacketType <> QrtrTypeResumeTransmit) then
    Exit(QrtrErrorInvalid);
  Payload := Data + HeaderLength;
  { qrtr_node_assign: the node id from the first packet. }
  if (Router.RemoteNode = QrtrEndpointNodeAuto) and (SourceNode <> QrtrEndpointNodeAuto) then
    Router.RemoteNode := SourceNode;
  if PacketType = QrtrTypeResumeTransmit then
  begin
    { qrtr_tx_resume: the flow to that client. }
    if (PQrtrControlPacket(Payload)^.ClientNode = Router.ServerNode) and
      (PQrtrControlPacket(Payload)^.ClientPort = Router.ServerPort) then
    begin
      Router.FlowPending := 0;
      Router.FlowFailed := False;
    end;
    Exit(0);
  end;
  if DestinationPort = QrtrPortControl then
  begin
    if Size >= 4 then
      HandleControl(Router, SourceNode, PQrtrControlPacket(Payload), Size);
    Exit(0);
  end;
  if DestinationPort <> Router.Port then
    Exit(QrtrErrorNoDevice);
  { qrtr_recvmsg: a confirm_rx asks for RESUME_TX once read. }
  HandleQmi(Router, Payload, Size);
  if ConfirmReceive then
    SendResumeTransmit(Router, SourceNode, SourcePort, DestinationNode, DestinationPort);
  Result := 0;
end;

procedure QmiSetHandlers(var Router: TQrtrRouter; Handlers: PQmiHandler; Count: Integer;
  Indication: TQmiIndicationRoutine; Buffer: Pointer; BufferSize: LongWord);
begin
  Router.Handlers := Handlers;
  Router.HandlerCount := Count;
  Router.Indication := Indication;
  Router.IndicationBuffer := Buffer;
  Router.IndicationBufferSize := BufferSize;
end;

function QmiAddLookup(var Router: TQrtrRouter; Service, Version, Instance: LongWord): Integer;
var
  Packet: TQrtrControlPacket;
  Index: Integer;
begin
  Router.LookupService := Service;
  Router.LookupInstance := Version or (Instance shl 8);
  Router.HaveLookup := True;
  { qmi_send_new_lookup goes to the local name service, which answers
    with the servers it knows. }
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Command := QrtrTypeNewLookup;
  Packet.Service := Service;
  Packet.Instance := Router.LookupInstance;
  for Index := 0 to QrtrMaximumServers - 1 do
    if Router.Servers[Index].Used and LookupMatches(Router, Router.Servers[Index]) and
      Assigned(Router.ServerChanged) then
      Router.ServerChanged(Router.Context, True, Router.Servers[Index]);
  Result := 0;
end;

procedure QmiConnect(var Router: TQrtrRouter; Node, Port: LongWord);
begin
  Router.ServerNode := Node;
  Router.ServerPort := Port;
  Router.Connected := True;
  Router.FlowPending := 0;
  Router.FlowFailed := False;
end;

function QmiTransactionInitialize(var Router: TQrtrRouter; Elements: PQmiElementInfo; Destination: Pointer): PQmiTransaction;
var
  Index: Integer;
begin
  for Index := 0 to QrtrMaximumTransactions - 1 do
    if not Router.Transactions[Index].Used then
    begin
      Result := @Router.Transactions[Index];
      Result^.Used := True;
      Result^.Id := Router.NextTransaction;
      Router.NextTransaction := (Router.NextTransaction + 1) mod $FFFF;
      Result^.Elements := Elements;
      Result^.Destination := Destination;
      Result^.Completed := False;
      Result^.Result := 0;
      Exit;
    end;
  Result := nil;
end;

procedure QmiTransactionCancel(var Router: TQrtrRouter; Transaction: PQmiTransaction);
begin
  if Transaction <> nil then
    Transaction^.Used := False;
end;

function QmiSendRequest(var Router: TQrtrRouter; Transaction: PQmiTransaction; MessageId, MaximumLength: LongWord;
  Elements: PQmiElementInfo; Structure: Pointer): Integer;
var
  Message: array[0..QrtrMaximumPacket - 1] of Byte;
  Length: Integer;
begin
  if not Router.Connected then
    Exit(QrtrErrorNoDevice);
  if MaximumLength + QmiHeaderSize > SizeOf(Message) then
    Exit(QrtrErrorInvalid);
  Length := QmiEncodeMessage(QmiRequest, MessageId, Transaction^.Id, Elements, Structure, @Message[0],
    MaximumLength + QmiHeaderSize);
  if Length < 0 then
    Exit(Length);
  Result := Enqueue(Router, QrtrTypeData, QrtrLocalNode, Router.Port, Router.ServerNode, Router.ServerPort,
    @Message[0], Length);
end;

end.
