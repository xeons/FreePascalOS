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
  L2CAP channels (Core volume 3 part A): the fixed channels
  (signalling, ATT, the security manager) of every link, the
  connection-oriented channels in basic mode on BR/EDR links (HID's in
  the kernel; SDP, AVDTP, AVCTP and the rest for the Bluetooth service
  through /dev/l2cap, Bluetooth.L2capDevice), and LE credit based
  channels (Bluetooth.LeCredits) on LE links, as Linux's l2cap_core.c.

  Opening one (either side): Connection Request and Response, then each
  side sends a Configure Request (ours gives our MTU) that the other
  answers; the channel is open once both are done. A channel's security
  level (Linux's BT_SECURITY_*: SDP and low need nothing, medium an
  encrypted link, high an encrypted and authenticated one) is met
  first: ours waits before the request goes, theirs is answered
  "pending, authentication" meanwhile (Bluetooth.Pairing secures the
  link). An LE credit based channel is one LE Credit Based Connection
  Request and Response (l2cap_le_connect, l2cap_le_connect_req), its
  security checked as smp_sufficient_security does, refused with
  "insufficient encryption" or "authentication" rather than waited
  for.

  Profiles open channels (OpenL2capChannel) or take them
  (RegisterL2capServer) and are called back when one opened, carried a
  frame, or closed. A channel that does not open within 15 s is closed.

  Under the stack's lock.
}
unit Bluetooth.L2cap;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections,
  Bluetooth.LeCredits;

const
  MaximumChannels = 24;
  { The MTU we take (frames of up to this much come). }
  LocalMtu = 1024;
  { Modes (Linux's L2CAP_MODE_BASIC, L2CAP_MODE_LE_FLOWCTL). }
  ChannelModeBasic = $00;
  ChannelModeLeFlowControl = $80;
  { Security levels (BT_SECURITY_*). }
  ChannelSecuritySdp = 0;
  ChannelSecurityLow = 1;
  ChannelSecurityMedium = 2;
  ChannelSecurityHigh = 3;

type
  PL2capChannel = ^TL2capChannel;

  TChannelHandlers = record
    Opened: procedure(Channel: PL2capChannel);
    Received: procedure(Channel: PL2capChannel; Data: PByte; Length: LongWord);
    { Closed (refused, timed out, disconnected); the channel is free
      after this. }
    Closed: procedure(Channel: PL2capChannel);
  end;
  PChannelHandlers = ^TChannelHandlers;

  TChannelState = (
    ChannelFree,
    ChannelWaitSecurity,
    ChannelWaitConnectResponse,
    ChannelConfiguring,
    ChannelOpen,
    ChannelWaitDisconnect);

  TL2capChannel = record
    State: TChannelState;
    Connection: PConnection;
    Psm: Word;
    LocalChannel: Word;
    RemoteChannel: Word;
    Outgoing: Boolean;
    { Ours answered with success / theirs answered by us. }
    LocalConfigured: Boolean;
    RemoteConfigured: Boolean;
    RemoteMtu: Word;
    { An incoming request left pending until the link is secure. }
    PendingIdentifier: Byte;
    StartedTime: QWord;
    Handlers: PChannelHandlers;
    Context: Pointer;
    { ChannelMode*, ChannelSecurity*, the MTU we take. }
    Mode: Byte;
    Security: LongWord;
    ReceiveMtu: Word;
    { LE credit based (Mode ChannelModeLeFlowControl): the credits and
      the SDU being put together (ReceiveMtu bytes, allocated). }
    Flow: TLeFlowControl;
    { Why it closed: the peer's refusal (an L2CAP result), or 0. }
    CloseStatus: Word;
  end;

  { An incoming channel for the server's PSM: set Handlers and Context
    and return True to take it. }
  TL2capAccept = function(Channel: PL2capChannel): Boolean;

  { An ATT frame (the fixed channel 4 of an LE link). }
  TAttributeFrameHandler = procedure(Connection: PConnection; Data: PByte; Length: LongWord);

  TLinkGoneHandler = procedure(Connection: PConnection);

var
  { Bluetooth.L2capDevice's: ATT frames for the service, and links that
    went (their ATT channels with them). }
  AttributeFrameHandler: TAttributeFrameHandler;
  LinkGoneHandler: TLinkGoneHandler;

procedure RegisterL2capServer(Psm: Word; Accept: TL2capAccept);
{ A server for BR/EDR (Le False) or LE credit based channels. False if
  the PSM is taken or there is no room. }
function AddL2capServer(Psm: Word; Le: Boolean; Accept: TL2capAccept): Boolean;
procedure RemoveL2capServer(Psm: Word; Le: Boolean);
function L2capServerExists(Psm: Word; Le: Boolean): Boolean;
function OpenL2capChannel(Connection: PConnection; Psm: Word; Handlers: PChannelHandlers;
  Context: Pointer): PL2capChannel;
{ With a mode (LE credit based on an LE link), a security level and our
  MTU (0: LocalMtu). }
function OpenL2capChannelWith(Connection: PConnection; Psm: Word; Mode: Byte; Security: LongWord;
  ReceiveMtu: Word; Handlers: PChannelHandlers; Context: Pointer): PL2capChannel;
{ An LE credit based channel: K-frames this SDU needs, and whether the
  credits are there. }
function ChannelCanSend(Channel: PL2capChannel; Length: LongWord): Boolean;
function SendAttributeFrame(Connection: PConnection; Data: PByte; Length: LongWord): Boolean;
procedure CloseL2capChannel(Channel: PL2capChannel);
function SendOnChannel(Channel: PL2capChannel; Data: PByte; Length: LongWord): Boolean;
{ A whole L2CAP frame (header first) came on the link. }
procedure HandleL2capFrame(Connection: PConnection; Frame: PByte; Length: LongWord);
{ The link became encrypted, or securing it failed: waiting channels go
  on, or are refused. }
procedure ConnectionSecurityChanged(Connection: PConnection; Secure: Boolean);
procedure CloseConnectionChannels(Connection: PConnection);
procedure CheckL2capTimeouts;
function ChannelIsOpen(Channel: PL2capChannel): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Packets,
  Bluetooth.L2capSignals,
  Bluetooth.Pairing,
  Bluetooth.Smp,
  Debug.Output;

const
  MaximumServers = 16;
  ChannelTimeoutMilliseconds = 15000;
  { LE signalling (l2cap.h). }
  SignalLeConnectionRequest = $14;
  SignalLeConnectionResponse = $15;
  SignalLeFlowControlCredit = $16;
  { L2CAP_CR_LE_*. }
  LeSuccess = $0000;
  LeBadPsm = $0002;
  LeNoResources = $0004;
  LeAuthentication = $0005;
  LeEncryption = $0008;
  LeInvalidSourceChannel = $0009;
  LeSourceChannelInUse = $000A;
  LeUnacceptableParameters = $000B;
  { L2CAP_CID_DYN_START, L2CAP_CID_LE_DYN_END. }
  LeLastDynamicChannel = $007F;

type
  TServer = record
    Psm: Word;
    Le: Boolean;
    Accept: TL2capAccept;
  end;

var
  Channels: array[0..MaximumChannels - 1] of TL2capChannel;
  Servers: array[0..MaximumServers - 1] of TServer;
  ServerCount: Integer;
  NextLocalChannel: Word = L2capFirstDynamicChannel;
  SignalBuffer: array[0..127] of Byte;

function L2capServerExists(Psm: Word; Le: Boolean): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to ServerCount - 1 do
    if (Servers[Index].Psm = Psm) and (Servers[Index].Le = Le) then
      Exit(True);
  Result := False;
end;

function AddL2capServer(Psm: Word; Le: Boolean; Accept: TL2capAccept): Boolean;
begin
  Result := (ServerCount < MaximumServers) and not L2capServerExists(Psm, Le);
  if not Result then
    Exit;
  Servers[ServerCount].Psm := Psm;
  Servers[ServerCount].Le := Le;
  Servers[ServerCount].Accept := Accept;
  Inc(ServerCount);
end;

procedure RegisterL2capServer(Psm: Word; Accept: TL2capAccept);
begin
  AddL2capServer(Psm, False, Accept);
end;

procedure RemoveL2capServer(Psm: Word; Le: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to ServerCount - 1 do
    if (Servers[Index].Psm = Psm) and (Servers[Index].Le = Le) then
    begin
      Servers[Index] := Servers[ServerCount - 1];
      Dec(ServerCount);
      Exit;
    end;
end;

{ smp_sufficient_security / l2cap_chan_check_security: what the
  channel's level needs of the link. }
function SecuritySatisfied(Channel: PL2capChannel): Boolean;
var
  Connection: PConnection;
begin
  Connection := Channel^.Connection;
  case Channel^.Security of
    ChannelSecuritySdp, ChannelSecurityLow:
      Result := True;
    ChannelSecurityMedium:
      Result := Connection^.Encrypted;
  else
    Result := Connection^.Encrypted and (Connection^.Authenticated or Connection^.IsLe);
  end;
end;

function ChannelIsOpen(Channel: PL2capChannel): Boolean;
begin
  Result := (Channel <> nil) and (Channel^.State = ChannelOpen);
end;

function AllocateChannel(Connection: PConnection; Psm: Word): PL2capChannel;
var
  Index, Attempt: Integer;
  InUse: Boolean;
begin
  Result := nil;
  for Index := 0 to MaximumChannels - 1 do
    if Channels[Index].State = ChannelFree then
    begin
      Result := @Channels[Index];
      Break;
    end;
  if Result = nil then
    Exit;
  ZeroMemory(@Result^, SizeOf(TL2capChannel));
  Result^.Connection := Connection;
  Result^.Psm := Psm;
  Result^.RemoteMtu := L2capDefaultMtu;
  Result^.StartedTime := UptimeMilliseconds;
  Result^.Mode := ChannelModeBasic;
  Result^.ReceiveMtu := LocalMtu;
  if Psm = PsmSdp then
    Result^.Security := ChannelSecuritySdp
  else
    Result^.Security := ChannelSecurityMedium;
  { A local channel id not in use (LE ones from 40h to 7Fh). }
  for Attempt := 0 to 255 do
  begin
    Inc(NextLocalChannel);
    if (NextLocalChannel < L2capFirstDynamicChannel) or
       (Connection^.IsLe and (NextLocalChannel > LeLastDynamicChannel)) then
      NextLocalChannel := L2capFirstDynamicChannel;
    InUse := False;
    for Index := 0 to MaximumChannels - 1 do
      if (Channels[Index].State <> ChannelFree) and (Channels[Index].LocalChannel = NextLocalChannel) then
        InUse := True;
    if not InUse then
      Break;
  end;
  Result^.LocalChannel := NextLocalChannel;
  Result^.State := ChannelWaitSecurity;
end;

function FindByLocal(Connection: PConnection; LocalChannel: Word): PL2capChannel;
var
  Index: Integer;
begin
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> ChannelFree) and (Channels[Index].Connection = Connection) and
       (Channels[Index].LocalChannel = LocalChannel) then
      Exit(@Channels[Index]);
  Result := nil;
end;

procedure SendSignal(Connection: PConnection; var Writer: TPacketWriter);
begin
  if Writer.Failed or (Writer.Length = 0) then
    Exit;
  if Connection^.IsLe then
    SendL2capFrame(Connection, L2capLeSignallingChannel, Writer.Data, Writer.Length)
  else
    SendL2capFrame(Connection, L2capSignallingChannel, Writer.Data, Writer.Length);
end;

{ The channel is finished: its owner hears, then it is free. }
procedure ReleaseSduBuffer(Channel: PL2capChannel);
begin
  if Channel^.Flow.Sdu <> nil then
    FreeKernelMemory(Channel^.Flow.Sdu);
  Channel^.Flow.Sdu := nil;
end;

procedure FreeChannel(Channel: PL2capChannel);
var
  Handlers: PChannelHandlers;
begin
  Handlers := Channel^.Handlers;
  Channel^.Handlers := nil;
  if (Handlers <> nil) and Assigned(Handlers^.Closed) then
    Handlers^.Closed(Channel);
  ReleaseSduBuffer(Channel);
  Channel^.State := ChannelFree;
end;

{ LE credit based: the flow control set up with our MTU and the link's. }
function StartChannelFlow(Channel: PL2capChannel): Boolean;
var
  Buffer: PByte;
begin
  Buffer := AllocateKernelMemory(Channel^.ReceiveMtu);
  Result := Buffer <> nil;
  if Result then
    StartLeFlowControl(Channel^.Flow, Channel^.ReceiveMtu, AclFragmentLimit(True), Buffer);
end;

procedure SendLeConnectionRequest(Channel: PL2capChannel);
var
  Writer: TPacketWriter;
  Start: LongWord;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  Channel^.PendingIdentifier := NextSignalIdentifier(Channel^.Connection);
  Start := BeginSignal(Writer, SignalLeConnectionRequest, Channel^.PendingIdentifier);
  PutWord(Writer, Channel^.Psm);
  PutWord(Writer, Channel^.LocalChannel);
  PutWord(Writer, Channel^.Flow.LocalMtu);
  PutWord(Writer, Channel^.Flow.LocalMps);
  PutWord(Writer, Channel^.Flow.ReceiveCredits);
  EndSignal(Writer, Start);
  Channel^.State := ChannelWaitConnectResponse;
  Channel^.StartedTime := UptimeMilliseconds;
  SendSignal(Channel^.Connection, Writer);
end;

{ l2cap_chan_le_send_credits. }
procedure ReturnLeCredits(Channel: PL2capChannel);
var
  Writer: TPacketWriter;
  Start: LongWord;
  Credits: Word;
begin
  Credits := LeCreditsToReturn(Channel^.Flow);
  if Credits = 0 then
    Exit;
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  Start := BeginSignal(Writer, SignalLeFlowControlCredit, NextSignalIdentifier(Channel^.Connection));
  PutWord(Writer, Channel^.LocalChannel);
  PutWord(Writer, Credits);
  EndSignal(Writer, Start);
  SendSignal(Channel^.Connection, Writer);
end;

procedure SendConnectionRequest(Channel: PL2capChannel);
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  Channel^.PendingIdentifier := NextSignalIdentifier(Channel^.Connection);
  PutConnectionRequest(Writer, Channel^.PendingIdentifier, Channel^.Psm, Channel^.LocalChannel);
  Channel^.State := ChannelWaitConnectResponse;
  Channel^.StartedTime := UptimeMilliseconds;
  SendSignal(Channel^.Connection, Writer);
end;

procedure SendConfigureRequest(Channel: PL2capChannel);
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  PutConfigureRequest(Writer, NextSignalIdentifier(Channel^.Connection), Channel^.RemoteChannel, LocalMtu);
  SendSignal(Channel^.Connection, Writer);
end;

procedure CheckOpened(Channel: PL2capChannel);
begin
  if (Channel^.State = ChannelConfiguring) and Channel^.LocalConfigured and Channel^.RemoteConfigured then
  begin
    Channel^.State := ChannelOpen;
    if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Opened) then
      Channel^.Handlers^.Opened(Channel);
  end;
end;

{ Answers an incoming connection request and starts configuring. }
procedure AcceptIncoming(Channel: PL2capChannel; Identifier: Byte);
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  PutConnectionResponse(Writer, Identifier, Channel^.LocalChannel, Channel^.RemoteChannel, ConnectionSuccess,
    ConnectionStatusNone);
  SendSignal(Channel^.Connection, Writer);
  Channel^.State := ChannelConfiguring;
  Channel^.StartedTime := UptimeMilliseconds;
  SendConfigureRequest(Channel);
end;

procedure SendOpenRequest(Channel: PL2capChannel);
begin
  if Channel^.Mode = ChannelModeLeFlowControl then
    SendLeConnectionRequest(Channel)
  else
    SendConnectionRequest(Channel);
end;

function OpenL2capChannelWith(Connection: PConnection; Psm: Word; Mode: Byte; Security: LongWord;
  ReceiveMtu: Word; Handlers: PChannelHandlers; Context: Pointer): PL2capChannel;
begin
  Result := nil;
  if (Mode = ChannelModeLeFlowControl) <> Connection^.IsLe then
    Exit;
  Result := AllocateChannel(Connection, Psm);
  if Result = nil then
    Exit;
  Result^.Outgoing := True;
  Result^.Handlers := Handlers;
  Result^.Context := Context;
  Result^.Mode := Mode;
  Result^.Security := Security;
  if (ReceiveMtu <> 0) and (ReceiveMtu <= LocalMtu) then
    Result^.ReceiveMtu := ReceiveMtu;
  if (Mode = ChannelModeLeFlowControl) and not StartChannelFlow(Result) then
  begin
    Result^.State := ChannelFree;
    Exit(nil);
  end;
  if not SecuritySatisfied(Result) then
  begin
    Result^.State := ChannelWaitSecurity;
    SecureConnection(Connection);
  end
  else
    SendOpenRequest(Result);
end;

function OpenL2capChannel(Connection: PConnection; Psm: Word; Handlers: PChannelHandlers;
  Context: Pointer): PL2capChannel;
var
  Security: LongWord;
begin
  if Psm = PsmSdp then
    Security := ChannelSecuritySdp
  else
    Security := ChannelSecurityMedium;
  Result := OpenL2capChannelWith(Connection, Psm, ChannelModeBasic, Security, 0, Handlers, Context);
end;

procedure SendDisconnect(Channel: PL2capChannel);
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  PutDisconnectionRequest(Writer, NextSignalIdentifier(Channel^.Connection), Channel^.RemoteChannel,
    Channel^.LocalChannel);
  SendSignal(Channel^.Connection, Writer);
end;

procedure CloseL2capChannel(Channel: PL2capChannel);
begin
  if (Channel = nil) or (Channel^.State = ChannelFree) then
    Exit;
  Channel^.Handlers := nil;
  if Channel^.State in [ChannelConfiguring, ChannelOpen] then
  begin
    SendDisconnect(Channel);
    Channel^.State := ChannelWaitDisconnect;
    Channel^.StartedTime := UptimeMilliseconds;
  end
  else
    Channel^.State := ChannelFree;
end;

function ChannelCanSend(Channel: PL2capChannel; Length: LongWord): Boolean;
begin
  Result := (Channel <> nil) and (Channel^.State = ChannelOpen);
  if Result and (Channel^.Mode = ChannelModeLeFlowControl) then
    Result := (Length <= Channel^.Flow.RemoteMtu) and
      (LeFramesForSdu(Channel^.Flow, Length) <= Channel^.Flow.TransmitCredits);
end;

{ l2cap_segment_le_sdu: one K-frame a credit. }
function SendLeSdu(Channel: PL2capChannel; Data: PByte; Length: LongWord): Boolean;
var
  Frames, FrameLength: LongWord;
  Index: LongInt;
  Frame: array[0..LocalMtu + LeSduLengthSize - 1] of Byte;
begin
  Result := False;
  if not ChannelCanSend(Channel, Length) or (Channel^.Flow.RemoteMps > SizeOf(Frame)) then
    Exit;
  Frames := LeFramesForSdu(Channel^.Flow, Length);
  if Frames = 0 then
    Exit;
  for Index := 0 to LongInt(Frames) - 1 do
  begin
    FrameLength := BuildLeFrame(Channel^.Flow, Data, Length, Index, @Frame[0]);
    if not SendL2capFrame(Channel^.Connection, Channel^.RemoteChannel, @Frame[0], FrameLength) then
      Exit;
    Dec(Channel^.Flow.TransmitCredits);
  end;
  Result := True;
end;

function SendOnChannel(Channel: PL2capChannel; Data: PByte; Length: LongWord): Boolean;
begin
  if (Channel <> nil) and (Channel^.Mode = ChannelModeLeFlowControl) then
    Exit(SendLeSdu(Channel, Data, Length));
  Result := (Channel <> nil) and (Channel^.State = ChannelOpen) and (Length <= Channel^.RemoteMtu) and
    SendL2capFrame(Channel^.Connection, Channel^.RemoteChannel, Data, Length);
end;

function SendAttributeFrame(Connection: PConnection; Data: PByte; Length: LongWord): Boolean;
begin
  Result := (Connection <> nil) and Connection^.IsLe and
    SendL2capFrame(Connection, L2capAttributeChannel, Data, Length);
end;

{ --- Incoming signals ----------------------------------------------------------- }

procedure HandleConnectionRequest(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  Psm, RemoteChannel: Word;
  Index: Integer;
  Channel: PL2capChannel;
  Taken: Boolean;
begin
  if Signal.Length < 4 then
    Exit;
  Psm := ReadWordAt(Signal.Data);
  RemoteChannel := ReadWordAt(Signal.Data + 2);
  Channel := AllocateChannel(Connection, Psm);
  Taken := False;
  if Channel <> nil then
  begin
    Channel^.RemoteChannel := RemoteChannel;
    for Index := 0 to ServerCount - 1 do
      if (Servers[Index].Psm = Psm) and not Servers[Index].Le then
      begin
        Taken := Servers[Index].Accept(Channel);
        Break;
      end;
  end;
  if not Taken then
  begin
    if Channel <> nil then
      Channel^.State := ChannelFree;
    PutConnectionResponse(Writer, Signal.Identifier, 0, RemoteChannel, ConnectionRefusedPsm, ConnectionStatusNone);
    Exit;
  end;
  if not SecuritySatisfied(Channel) then
  begin
    Channel^.State := ChannelWaitSecurity;
    Channel^.PendingIdentifier := Signal.Identifier;
    PutConnectionResponse(Writer, Signal.Identifier, Channel^.LocalChannel, RemoteChannel, ConnectionPending,
      ConnectionStatusAuthentication);
    SecureConnection(Connection);
    Exit;
  end;
  PutConnectionResponse(Writer, Signal.Identifier, Channel^.LocalChannel, RemoteChannel, ConnectionSuccess,
    ConnectionStatusNone);
  Channel^.State := ChannelConfiguring;
  Channel^.StartedTime := UptimeMilliseconds;
  PutConfigureRequest(Writer, NextSignalIdentifier(Connection), RemoteChannel, LocalMtu);
end;

procedure WriteRefusal(Channel: PL2capChannel; ResultCode: Word);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('channel for PSM ');
  DebugWriteHex(Channel^.Psm, 4);
  DebugWrite(' refused, result ');
  DebugWriteDecimal(ResultCode);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure HandleConnectionResponse(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  RemoteChannel, LocalChannel, ResultCode: Word;
  Channel: PL2capChannel;
begin
  if Signal.Length < 8 then
    Exit;
  RemoteChannel := ReadWordAt(Signal.Data);
  LocalChannel := ReadWordAt(Signal.Data + 2);
  ResultCode := ReadWordAt(Signal.Data + 4);
  Channel := FindByLocal(Connection, LocalChannel);
  if (Channel = nil) or (Channel^.State <> ChannelWaitConnectResponse) then
    Exit;
  case ResultCode of
    ConnectionSuccess:
      begin
        Channel^.RemoteChannel := RemoteChannel;
        Channel^.State := ChannelConfiguring;
        Channel^.StartedTime := UptimeMilliseconds;
        PutConfigureRequest(Writer, NextSignalIdentifier(Connection), RemoteChannel, LocalMtu);
      end;
    ConnectionPending:
      Channel^.StartedTime := UptimeMilliseconds;
  else
    WriteRefusal(Channel, ResultCode);
    Channel^.CloseStatus := ResultCode;
    FreeChannel(Channel);
  end;
end;

procedure HandleConfigureRequest(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  LocalChannel, Flags: Word;
  Channel: PL2capChannel;
  Options: TConfigureOptions;
  Reply: array[0..10] of Byte;
begin
  if Signal.Length < 4 then
    Exit;
  LocalChannel := ReadWordAt(Signal.Data);
  Flags := ReadWordAt(Signal.Data + 2);
  Channel := FindByLocal(Connection, LocalChannel);
  if (Channel = nil) or not (Channel^.State in [ChannelConfiguring, ChannelOpen]) then
  begin
    PutCommandReject(Writer, Signal.Identifier, RejectInvalidChannel);
    Exit;
  end;
  ParseConfigureOptions(Signal.Data + 4, Signal.Length - 4, Options);
  if Options.HasRetransmission and (Options.Mode <> 0) then
  begin
    { Only basic mode: say which. }
    Reply[0] := OptionRetransmission;
    Reply[1] := 9;
    ZeroMemory(@Reply[2], 9);
    PutConfigureResponse(Writer, Signal.Identifier, Channel^.RemoteChannel, ConfigureUnacceptable, @Reply[0], 11);
    Exit;
  end;
  if Options.HasUnknown then
  begin
    Reply[0] := Options.UnknownType;
    PutConfigureResponse(Writer, Signal.Identifier, Channel^.RemoteChannel, ConfigureUnknownOptions, @Reply[0], 1);
    Exit;
  end;
  if Options.HasMtu then
    Channel^.RemoteMtu := Options.Mtu;
  PutConfigureResponse(Writer, Signal.Identifier, Channel^.RemoteChannel, ConfigureSuccess, nil, 0);
  { Continuation flag: more requests follow. }
  if (Flags and 1) = 0 then
    Channel^.RemoteConfigured := True;
end;

procedure HandleConfigureResponse(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  LocalChannel, ResultCode: Word;
  Channel: PL2capChannel;
begin
  if Signal.Length < 6 then
    Exit;
  LocalChannel := ReadWordAt(Signal.Data);
  ResultCode := ReadWordAt(Signal.Data + 4);
  Channel := FindByLocal(Connection, LocalChannel);
  if (Channel = nil) or (Channel^.State <> ChannelConfiguring) then
    Exit;
  if ResultCode = ConfigureSuccess then
    Channel^.LocalConfigured := True
  else if ResultCode = ConfigureUnacceptable then
    { They want another MTU: ask for the default. }
    PutConfigureRequest(Writer, NextSignalIdentifier(Connection), Channel^.RemoteChannel, 0)
  else if ResultCode <> 4 then
    { 4 is pending: wait. }
    CloseL2capChannel(Channel);
end;

procedure HandleDisconnectionRequest(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  LocalChannel, RemoteChannel: Word;
  Channel: PL2capChannel;
begin
  if Signal.Length < 4 then
    Exit;
  LocalChannel := ReadWordAt(Signal.Data);
  RemoteChannel := ReadWordAt(Signal.Data + 2);
  Channel := FindByLocal(Connection, LocalChannel);
  if Channel = nil then
  begin
    PutCommandReject(Writer, Signal.Identifier, RejectInvalidChannel);
    Exit;
  end;
  PutDisconnectionResponse(Writer, Signal.Identifier, LocalChannel, RemoteChannel);
  FreeChannel(Channel);
end;

procedure HandleDisconnectionResponse(Connection: PConnection; const Signal: TSignal);
var
  Channel: PL2capChannel;
begin
  if Signal.Length < 4 then
    Exit;
  Channel := FindByLocal(Connection, ReadWordAt(Signal.Data + 2));
  if Channel <> nil then
    FreeChannel(Channel);
end;

procedure HandleCommandReject(Connection: PConnection; const Signal: TSignal);
var
  Index: Integer;
begin
  { A request of ours they could not take: the channel waiting for it
    goes. }
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State = ChannelWaitConnectResponse) and (Channels[Index].Connection = Connection) and
       (Channels[Index].PendingIdentifier = Signal.Identifier) then
      FreeChannel(@Channels[Index]);
end;

{ A peripheral asks for other connection parameters: taken as they
  are (the controller is asked to use them). }
procedure AnswerParameterUpdate(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  Parameters: array[0..13] of Byte;
begin
  if Signal.Length < 8 then
    Exit;
  PutParameterUpdateResponse(Writer, Signal.Identifier, 0);
  WriteWordAt(@Parameters[0], Connection^.Handle);
  CopyMemory(@Parameters[2], Signal.Data, 8);
  { Minimum and maximum connection event lengths. }
  WriteWordAt(@Parameters[10], 0);
  WriteWordAt(@Parameters[12], 0);
  QueueCommand(OpLeConnectionUpdate, @Parameters[0], 14);
end;

{ --- LE credit based channels ---------------------------------------------------- }

procedure PutLeConnectionResponse(var Writer: TPacketWriter; Identifier: Byte; Channel: PL2capChannel;
  ResultCode: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalLeConnectionResponse, Identifier);
  if (Channel <> nil) and (ResultCode = LeSuccess) then
  begin
    PutWord(Writer, Channel^.LocalChannel);
    PutWord(Writer, Channel^.Flow.LocalMtu);
    PutWord(Writer, Channel^.Flow.LocalMps);
    PutWord(Writer, Channel^.Flow.ReceiveCredits);
  end
  else
  begin
    PutWord(Writer, 0);
    PutWord(Writer, 0);
    PutWord(Writer, 0);
    PutWord(Writer, 0);
  end;
  PutWord(Writer, ResultCode);
  EndSignal(Writer, Start);
end;

function ChannelByRemote(Connection: PConnection; RemoteChannel: Word): PL2capChannel;
var
  Index: Integer;
begin
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> ChannelFree) and (Channels[Index].Connection = Connection) and
       (Channels[Index].RemoteChannel = RemoteChannel) then
      Exit(@Channels[Index]);
  Result := nil;
end;

{ K-frames smaller than the peer's MPS are allowed: ours fit our
  frame buffer. }
procedure ClampRemoteMps(Channel: PL2capChannel);
begin
  if Channel^.Flow.RemoteMps > LocalMtu then
    Channel^.Flow.RemoteMps := LocalMtu;
end;

{ l2cap_le_connect_req. }
procedure HandleLeConnectionRequest(Connection: PConnection; const Signal: TSignal; var Writer: TPacketWriter);
var
  Psm, RemoteChannel, Mtu, Mps, Credits, ResultCode: Word;
  Index: Integer;
  Channel: PL2capChannel;
  Taken: Boolean;
begin
  if Signal.Length < 10 then
    Exit;
  Psm := ReadWordAt(Signal.Data);
  RemoteChannel := ReadWordAt(Signal.Data + 2);
  Mtu := ReadWordAt(Signal.Data + 4);
  Mps := ReadWordAt(Signal.Data + 6);
  Credits := ReadWordAt(Signal.Data + 8);
  if (Mtu < LeMinimumMtu) or (Mps < LeMinimumMtu) then
  begin
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, LeUnacceptableParameters);
    Exit;
  end;
  if not L2capServerExists(Psm, True) then
  begin
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, LeBadPsm);
    Exit;
  end;
  if (RemoteChannel < L2capFirstDynamicChannel) or (RemoteChannel > LeLastDynamicChannel) then
  begin
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, LeInvalidSourceChannel);
    Exit;
  end;
  if ChannelByRemote(Connection, RemoteChannel) <> nil then
  begin
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, LeSourceChannelInUse);
    Exit;
  end;
  Channel := AllocateChannel(Connection, Psm);
  if Channel = nil then
  begin
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, LeNoResources);
    Exit;
  end;
  Channel^.Mode := ChannelModeLeFlowControl;
  Channel^.RemoteChannel := RemoteChannel;
  Taken := False;
  for Index := 0 to ServerCount - 1 do
    if (Servers[Index].Psm = Psm) and Servers[Index].Le then
    begin
      Taken := Servers[Index].Accept(Channel);
      Break;
    end;
  ResultCode := LeSuccess;
  if not Taken then
    ResultCode := LeBadPsm
  else if not SecuritySatisfied(Channel) then
  begin
    if Channel^.Security = ChannelSecurityMedium then
      ResultCode := LeEncryption
    else
      ResultCode := LeAuthentication;
  end
  else if not StartChannelFlow(Channel) then
    ResultCode := LeNoResources
  else
  begin
    TakeLeRemoteParameters(Channel^.Flow, Mtu, Mps, Credits);
    ClampRemoteMps(Channel);
  end;
  if ResultCode <> LeSuccess then
  begin
    Channel^.Handlers := nil;
    ReleaseSduBuffer(Channel);
    Channel^.State := ChannelFree;
    PutLeConnectionResponse(Writer, Signal.Identifier, nil, ResultCode);
    Exit;
  end;
  PutLeConnectionResponse(Writer, Signal.Identifier, Channel, LeSuccess);
  Channel^.State := ChannelOpen;
  if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Opened) then
    Channel^.Handlers^.Opened(Channel);
end;

{ l2cap_le_connect_rsp. }
procedure HandleLeConnectionResponse(Connection: PConnection; const Signal: TSignal);
var
  RemoteChannel, Mtu, Mps, Credits, ResultCode: Word;
  Index: Integer;
  Channel: PL2capChannel;
begin
  if Signal.Length < 10 then
    Exit;
  RemoteChannel := ReadWordAt(Signal.Data);
  Mtu := ReadWordAt(Signal.Data + 2);
  Mps := ReadWordAt(Signal.Data + 4);
  Credits := ReadWordAt(Signal.Data + 6);
  ResultCode := ReadWordAt(Signal.Data + 8);
  Channel := nil;
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State = ChannelWaitConnectResponse) and (Channels[Index].Connection = Connection) and
       (Channels[Index].Mode = ChannelModeLeFlowControl) and
       (Channels[Index].PendingIdentifier = Signal.Identifier) then
      Channel := @Channels[Index];
  if Channel = nil then
    Exit;
  if (ResultCode = LeSuccess) and ((RemoteChannel < L2capFirstDynamicChannel) or
     (RemoteChannel > LeLastDynamicChannel) or (ChannelByRemote(Connection, RemoteChannel) <> nil) or
     not TakeLeRemoteParameters(Channel^.Flow, Mtu, Mps, Credits)) then
    ResultCode := LeUnacceptableParameters;
  if ResultCode <> LeSuccess then
  begin
    WriteRefusal(Channel, ResultCode);
    Channel^.CloseStatus := ResultCode;
    FreeChannel(Channel);
    Exit;
  end;
  ClampRemoteMps(Channel);
  Channel^.RemoteChannel := RemoteChannel;
  Channel^.State := ChannelOpen;
  if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Opened) then
    Channel^.Handlers^.Opened(Channel);
end;

{ l2cap_le_credits: the peer's channel id is our remote one. }
procedure HandleLeCredits(Connection: PConnection; const Signal: TSignal);
var
  Channel: PL2capChannel;
begin
  if Signal.Length < 4 then
    Exit;
  Channel := ChannelByRemote(Connection, ReadWordAt(Signal.Data));
  if (Channel = nil) or (Channel^.State <> ChannelOpen) or (Channel^.Mode <> ChannelModeLeFlowControl) then
    Exit;
  if not AddLeCredits(Channel^.Flow, ReadWordAt(Signal.Data + 2)) then
  begin
    SendDisconnect(Channel);
    Channel^.State := ChannelWaitDisconnect;
    Channel^.StartedTime := UptimeMilliseconds;
    Exit;
  end;
  { Senders waiting for credits may go on. }
  if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Received) then
    Channel^.Handlers^.Received(Channel, nil, 0);
end;

procedure HandleLeData(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  ReturnCredits: Boolean;
begin
  case TakeLeFrame(Channel^.Flow, Data, Length, ReturnCredits) of
    LeReceiveSdu:
      if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Received) then
        Channel^.Handlers^.Received(Channel, Channel^.Flow.Sdu, Channel^.Flow.SduLength);
    LeReceiveFailed:
      begin
        SendDisconnect(Channel);
        Channel^.State := ChannelWaitDisconnect;
        Channel^.StartedTime := UptimeMilliseconds;
        Exit;
      end;
  end;
  if ReturnCredits and (Channel^.State = ChannelOpen) then
    ReturnLeCredits(Channel);
end;

procedure HandleSignals(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Reader: TPacketReader;
  Signal: TSignal;
  Writer: TPacketWriter;
  Answer: array[0..255] of Byte;
  Index: Integer;
begin
  StartReader(Reader, Data, Length);
  while TakeSignal(Reader, Signal) do
  begin
    StartWriter(Writer, @Answer[0], SizeOf(Answer));
    case Signal.Code of
      SignalConnectionRequest:
        HandleConnectionRequest(Connection, Signal, Writer);
      SignalConnectionResponse:
        HandleConnectionResponse(Connection, Signal, Writer);
      SignalConfigureRequest:
        HandleConfigureRequest(Connection, Signal, Writer);
      SignalConfigureResponse:
        HandleConfigureResponse(Connection, Signal, Writer);
      SignalDisconnectionRequest:
        HandleDisconnectionRequest(Connection, Signal, Writer);
      SignalDisconnectionResponse:
        HandleDisconnectionResponse(Connection, Signal);
      SignalEchoRequest:
        begin
          PutByte(Writer, SignalEchoResponse);
          PutByte(Writer, Signal.Identifier);
          PutWord(Writer, 0);
        end;
      SignalInformationRequest:
        if Signal.Length >= 2 then
          PutInformationResponse(Writer, Signal.Identifier, ReadWordAt(Signal.Data));
      SignalConnectionParameterUpdateRequest:
        if Connection^.IsLe then
          AnswerParameterUpdate(Connection, Signal, Writer);
      SignalCommandReject:
        HandleCommandReject(Connection, Signal);
      SignalLeConnectionRequest:
        if Connection^.IsLe then
          HandleLeConnectionRequest(Connection, Signal, Writer)
        else
          PutCommandReject(Writer, Signal.Identifier, RejectNotUnderstood);
      SignalLeConnectionResponse:
        if Connection^.IsLe then
          HandleLeConnectionResponse(Connection, Signal);
      SignalLeFlowControlCredit:
        if Connection^.IsLe then
          HandleLeCredits(Connection, Signal);
      SignalEchoResponse, SignalInformationResponse, SignalConnectionParameterUpdateResponse:
        ;
    else
      PutCommandReject(Writer, Signal.Identifier, RejectNotUnderstood);
    end;
    SendSignal(Connection, Writer);
    { Configuring may have finished on either side. }
    for Index := 0 to MaximumChannels - 1 do
      if (Channels[Index].State = ChannelConfiguring) and (Channels[Index].Connection = Connection) then
        CheckOpened(@Channels[Index]);
    if Connection^.IsLe then
      Break;
  end;
end;

procedure HandleL2capFrame(Connection: PConnection; Frame: PByte; Length: LongWord);
var
  PayloadLength, ChannelId: Word;
  Index: Integer;
  Channel: PL2capChannel;
begin
  if Length < L2capHeaderLength then
    Exit;
  PayloadLength := ReadWordAt(Frame);
  ChannelId := ReadWordAt(Frame + 2);
  if PayloadLength + L2capHeaderLength > Length then
    Exit;
  Inc(Frame, L2capHeaderLength);
  case ChannelId of
    L2capSignallingChannel, L2capLeSignallingChannel:
      HandleSignals(Connection, Frame, PayloadLength);
    L2capAttributeChannel:
      if Connection^.IsLe and Assigned(AttributeFrameHandler) then
        AttributeFrameHandler(Connection, Frame, PayloadLength);
    L2capSecurityManagerChannel:
      HandleSmpFrame(Connection, Frame, PayloadLength);
  else
    for Index := 0 to MaximumChannels - 1 do
    begin
      Channel := @Channels[Index];
      if (Channel^.State = ChannelOpen) and (Channel^.Connection = Connection) and
         (Channel^.LocalChannel = ChannelId) then
      begin
        if Channel^.Mode = ChannelModeLeFlowControl then
          HandleLeData(Channel, Frame, PayloadLength)
        else if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Received) then
          Channel^.Handlers^.Received(Channel, Frame, PayloadLength);
        Break;
      end;
    end;
  end;
end;

procedure ConnectionSecurityChanged(Connection: PConnection; Secure: Boolean);
var
  Index: Integer;
  Channel: PL2capChannel;
  Writer: TPacketWriter;
begin
  for Index := 0 to MaximumChannels - 1 do
  begin
    Channel := @Channels[Index];
    if (Channel^.State <> ChannelWaitSecurity) or (Channel^.Connection <> Connection) then
      Continue;
    if Channel^.Outgoing then
    begin
      if Secure and SecuritySatisfied(Channel) then
        SendOpenRequest(Channel)
      else
      begin
        Channel^.CloseStatus := ConnectionRefusedSecurity;
        FreeChannel(Channel);
      end;
      Continue;
    end;
    StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
    if Secure and SecuritySatisfied(Channel) then
      AcceptIncoming(Channel, Channel^.PendingIdentifier)
    else
    begin
      PutConnectionResponse(Writer, Channel^.PendingIdentifier, 0, Channel^.RemoteChannel,
        ConnectionRefusedSecurity, ConnectionStatusNone);
      SendSignal(Connection, Writer);
      FreeChannel(Channel);
    end;
  end;
end;

procedure CloseConnectionChannels(Connection: PConnection);
var
  Index: Integer;
begin
  if Assigned(LinkGoneHandler) then
    LinkGoneHandler(Connection);
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> ChannelFree) and (Channels[Index].Connection = Connection) then
      FreeChannel(@Channels[Index]);
end;

procedure CheckL2capTimeouts;
var
  Index: Integer;
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State in [ChannelWaitConnectResponse, ChannelConfiguring, ChannelWaitDisconnect]) and
       (Now - Channels[Index].StartedTime > ChannelTimeoutMilliseconds) then
    begin
      if Channels[Index].State = ChannelConfiguring then
        SendDisconnect(@Channels[Index]);
      FreeChannel(@Channels[Index]);
    end
    else if (Channels[Index].State = ChannelWaitSecurity) and
       (Now - Channels[Index].StartedTime > 4 * ChannelTimeoutMilliseconds) then
      FreeChannel(@Channels[Index]);
end;

end.
