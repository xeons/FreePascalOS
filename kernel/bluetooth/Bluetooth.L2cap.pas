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
  L2CAP channels (Core volume 3 part A), basic mode only: the fixed
  channels (signalling, ATT, the security manager) of every link, and
  the connection-oriented channels profiles open by PSM (SDP, HID
  control and interrupt, AVDTP).

  Opening one (either side): Connection Request and Response, then each
  side sends a Configure Request (ours gives our MTU) that the other
  answers; the channel is open once both are done. A PSM that needs
  security (everything but SDP) waits for the link to be encrypted
  (Bluetooth.Pairing asks for it): ours before the request goes, theirs
  answered "pending, authentication" meanwhile.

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
  Bluetooth.Connections;

const
  MaximumChannels = 24;
  { The MTU we take (frames of up to this much come). }
  LocalMtu = 1024;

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
  end;

  { An incoming channel for the server's PSM: set Handlers and Context
    and return True to take it. }
  TL2capAccept = function(Channel: PL2capChannel): Boolean;

procedure RegisterL2capServer(Psm: Word; Accept: TL2capAccept);
function OpenL2capChannel(Connection: PConnection; Psm: Word; Handlers: PChannelHandlers;
  Context: Pointer): PL2capChannel;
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
  Kernel.Clock,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Packets,
  Bluetooth.L2capSignals,
  Bluetooth.Pairing,
  Bluetooth.Smp,
  Bluetooth.ProfileDrivers,
  Debug.Output;

const
  MaximumServers = 8;
  ChannelTimeoutMilliseconds = 15000;

type
  TServer = record
    Psm: Word;
    Accept: TL2capAccept;
  end;

var
  Channels: array[0..MaximumChannels - 1] of TL2capChannel;
  Servers: array[0..MaximumServers - 1] of TServer;
  ServerCount: Integer;
  NextLocalChannel: Word = L2capFirstDynamicChannel;
  SignalBuffer: array[0..127] of Byte;

procedure RegisterL2capServer(Psm: Word; Accept: TL2capAccept);
begin
  if ServerCount = MaximumServers then
    Exit;
  Servers[ServerCount].Psm := Psm;
  Servers[ServerCount].Accept := Accept;
  Inc(ServerCount);
end;

function NeedsSecurity(Psm: Word): Boolean;
begin
  Result := Psm <> PsmSdp;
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
  { A local channel id not in use. }
  for Attempt := 0 to 255 do
  begin
    Inc(NextLocalChannel);
    if NextLocalChannel < L2capFirstDynamicChannel then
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
procedure FreeChannel(Channel: PL2capChannel);
var
  Handlers: PChannelHandlers;
begin
  Handlers := Channel^.Handlers;
  Channel^.Handlers := nil;
  if (Handlers <> nil) and Assigned(Handlers^.Closed) then
    Handlers^.Closed(Channel);
  Channel^.State := ChannelFree;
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

function OpenL2capChannel(Connection: PConnection; Psm: Word; Handlers: PChannelHandlers;
  Context: Pointer): PL2capChannel;
begin
  Result := AllocateChannel(Connection, Psm);
  if Result = nil then
    Exit;
  Result^.Outgoing := True;
  Result^.Handlers := Handlers;
  Result^.Context := Context;
  if NeedsSecurity(Psm) and not Connection^.Encrypted then
  begin
    Result^.State := ChannelWaitSecurity;
    SecureConnection(Connection);
  end
  else
    SendConnectionRequest(Result);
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

function SendOnChannel(Channel: PL2capChannel; Data: PByte; Length: LongWord): Boolean;
begin
  Result := (Channel <> nil) and (Channel^.State = ChannelOpen) and (Length <= Channel^.RemoteMtu) and
    SendL2capFrame(Channel^.Connection, Channel^.RemoteChannel, Data, Length);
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
      if Servers[Index].Psm = Psm then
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
  if NeedsSecurity(Psm) and not Connection^.Encrypted then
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
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('channel for PSM ');
    DebugWriteHex(Channel^.Psm, 4);
    DebugWrite(' refused, result ');
    DebugWriteDecimal(ResultCode);
    DebugWriteLine('');
    DebugEndMessage;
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
      if Assigned(HidProfile.HandleAttributeFrame) then
        HidProfile.HandleAttributeFrame(Connection, Frame, PayloadLength);
    L2capSecurityManagerChannel:
      HandleSmpFrame(Connection, Frame, PayloadLength);
  else
    for Index := 0 to MaximumChannels - 1 do
    begin
      Channel := @Channels[Index];
      if (Channel^.State = ChannelOpen) and (Channel^.Connection = Connection) and
         (Channel^.LocalChannel = ChannelId) then
      begin
        if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Received) then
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
      if Secure then
        SendConnectionRequest(Channel)
      else
        FreeChannel(Channel);
      Continue;
    end;
    StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
    if Secure then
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
