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
  RFCOMM (L2CAP PSM 3): one session (multiplexer) per link, data link
  connections (DLCs) on it for server channels, as Linux's
  net/bluetooth/rfcomm/core.c does them: SABM and UA on DLCI 0 open the
  session; PN (parameter negotiation: frame size 127, credit based
  flow control with 7 credits, priority 7), SABM and UA open a DLC,
  then each side sends MSC (modem status: RTC, RTR, DV); DISC closes,
  DM refuses. The session's starter sets C/R in its commands and UIH
  frames, the other side in its responses; a server channel's DLCI
  has the direction bit of the side that did not start the session.
  With credit based flow control every UIH frame costs a credit; we
  give the peer more when it has two or fewer left.

  The multiplexer's other commands are answered (RPN, RLS, Test,
  flow on/off; NSC for any other). The Bluetooth service is the user,
  through /dev/rfcomm (Bluetooth.RfcommDevice): its hands-free gateway
  opens a DLC to the headset's channel, or takes one to our gateway's.
}
unit Bluetooth.Rfcomm;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

const
  { Linux's RFCOMM_DEFAULT_MTU and RFCOMM_DEFAULT_CREDITS. }
  RfcommDefaultFrame = 127;
  RfcommDefaultCredits = 7;
  RfcommPendingBytes = 1024;

type
  PRfcommChannel = ^TRfcommChannel;

  TRfcommHandlers = record
    Opened: procedure(Channel: PRfcommChannel);
    Received: procedure(Channel: PRfcommChannel; Data: PByte; Length: LongWord);
    { Refused or closed; the channel is free after this. }
    Closed: procedure(Channel: PRfcommChannel);
  end;
  PRfcommHandlers = ^TRfcommHandlers;

  TRfcommChannelState = (
    RfcommChannelFree,
    { Outgoing: waiting for the session, then for PN's answer, then UA. }
    RfcommChannelWaitSession,
    RfcommChannelWaitParameters,
    RfcommChannelWaitAcknowledge,
    { Incoming: PN answered, SABM awaited. }
    RfcommChannelNegotiated,
    RfcommChannelOpen,
    RfcommChannelWaitDisconnect);

  TRfcommChannel = record
    State: TRfcommChannelState;
    Session: Pointer;
    Connection: PConnection;
    Dlci: Byte;
    ServerChannel: Byte;
    Outgoing: Boolean;
    MaximumFrame: Word;
    CreditsInUse: Boolean;
    TransmitCredits: LongWord;
    ReceiveCredits: LongWord;
    Handlers: PRfcommHandlers;
    Context: Pointer;
    Pending: array[0..RfcommPendingBytes - 1] of Byte;
    PendingLength: LongWord;
  end;

  { An incoming DLC for the server's channel: set Handlers and Context
    and return True to take it. }
  TRfcommAccept = function(Channel: PRfcommChannel): Boolean;

procedure StartRfcomm;
procedure RegisterRfcommServer(ServerChannel: Byte; Accept: TRfcommAccept);
procedure RemoveRfcommServer(ServerChannel: Byte);
{ Opens a DLC to the peer's server channel (the session first if
  there is none). nil if there is no room. }
function OpenRfcommChannel(Connection: PConnection; ServerChannel: Byte; Handlers: PRfcommHandlers;
  Context: Pointer): PRfcommChannel;
{ Sends DISC; Closed follows (the handlers are not called if Context
  is cleared first). }
procedure CloseRfcommChannel(Channel: PRfcommChannel);
{ Sends Data (kept while there are no credits); False if it does not
  fit. }
function SendRfcomm(Channel: PRfcommChannel; Data: PByte; Length: LongWord): Boolean;
procedure StopRfcommOnConnection(Connection: PConnection);

implementation

uses
  Runtime.Memory,
  Bluetooth.Definitions,
  Bluetooth.L2cap,
  Bluetooth.RfcommFrames,
  Debug.Output;

const
  MaximumSessions = 4;
  MaximumChannels = 8;
  MaximumServers = 4;
  { The frame size we offer and the room a frame takes. }
  FrameBufferBytes = RfcommDefaultFrame + RfcommFrameOverhead + 8;

type
  PRfcommSession = ^TRfcommSession;
  TRfcommSession = record
    InUse: Boolean;
    Connection: PConnection;
    L2cap: PL2capChannel;
    Initiator: Boolean;
    { SABM and UA on DLCI 0 done. }
    Open: Boolean;
  end;

  TRfcommServer = record
    ServerChannel: Byte;
    Accept: TRfcommAccept;
  end;

var
  Sessions: array[0..MaximumSessions - 1] of TRfcommSession;
  Channels: array[0..MaximumChannels - 1] of TRfcommChannel;
  Servers: array[0..MaximumServers - 1] of TRfcommServer;
  ServerCount: Integer;
  L2capHandlers: TChannelHandlers;
  FrameBuffer: array[0..FrameBufferBytes + RfcommPendingBytes - 1] of Byte;

procedure WriteRfcomm(Text: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('RFCOMM ');
  DebugWrite(Text);
  DebugWriteDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Sending ------------------------------------------------------------------- }

procedure SendFrame(Session: PRfcommSession; Dlci: Byte; CommandResponse: Boolean; Control: Byte;
  PollFinal: Boolean; HasCredits: Boolean; Credits: Byte; Data: PByte; Length: LongWord);
var
  FrameLength: LongWord;
begin
  if (Session^.L2cap = nil) or (Length > RfcommPendingBytes) then
    Exit;
  FrameLength := BuildRfcommFrame(@FrameBuffer[0], Dlci, CommandResponse, Control, PollFinal, HasCredits, Credits,
    Data, Length);
  SendOnChannel(Session^.L2cap, @FrameBuffer[0], FrameLength);
end;

{ SABM and DISC are commands (C/R of the starter), UA and DM responses. }
procedure SendCommandFrame(Session: PRfcommSession; Dlci, Control: Byte);
begin
  SendFrame(Session, Dlci, Session^.Initiator, Control, True, False, 0, nil, 0);
end;

procedure SendResponseFrame(Session: PRfcommSession; Dlci, Control: Byte);
begin
  SendFrame(Session, Dlci, not Session^.Initiator, Control, True, False, 0, nil, 0);
end;

procedure SendMultiplexer(Session: PRfcommSession; CommandType: Byte; IsCommand: Boolean; Values: PByte;
  Length: LongWord);
var
  Payload: array[0..31] of Byte;
  PayloadLength: LongWord;
begin
  if Length > 24 then
    Exit;
  PayloadLength := BuildRfcommCommand(@Payload[0], CommandType, IsCommand, Values, Length);
  SendFrame(Session, 0, Session^.Initiator, RfcommUih, False, False, 0, @Payload[0], PayloadLength);
end;

procedure SendParameters(Session: PRfcommSession; Channel: PRfcommChannel; IsCommand: Boolean; FlowControl: Byte);
var
  Parameters: TRfcommParameters;
  Values: array[0..7] of Byte;
begin
  Parameters.Dlci := Channel^.Dlci;
  Parameters.FlowControl := FlowControl;
  Parameters.Priority := 7;
  Parameters.MaximumFrame := Channel^.MaximumFrame;
  Parameters.Credits := 0;
  if FlowControl <> 0 then
    Parameters.Credits := RfcommDefaultCredits;
  BuildRfcommParameters(Parameters, @Values[0]);
  SendMultiplexer(Session, RfcommParameterNegotiation, IsCommand, @Values[0], 8);
end;

procedure SendModemStatus(Session: PRfcommSession; Dlci: Byte; IsCommand: Boolean; Signals: Byte);
var
  Values: array[0..1] of Byte;
begin
  Values[0] := (Dlci shl 2) or 3;
  Values[1] := Signals;
  SendMultiplexer(Session, RfcommModemStatus, IsCommand, @Values[0], 2);
end;

procedure GiveCredits(Channel: PRfcommChannel);
var
  Given: Byte;
begin
  Given := RfcommDefaultCredits - Channel^.ReceiveCredits;
  if Given = 0 then
    Exit;
  Channel^.ReceiveCredits := RfcommDefaultCredits;
  SendFrame(PRfcommSession(Channel^.Session), Channel^.Dlci, PRfcommSession(Channel^.Session)^.Initiator,
    RfcommUih, True, True, Given, nil, 0);
end;

{ Sends what is pending as far as frames and credits go. }
procedure FlushChannel(Channel: PRfcommChannel);
var
  Session: PRfcommSession;
  Part: LongWord;
begin
  Session := PRfcommSession(Channel^.Session);
  while (Channel^.PendingLength > 0) and (not Channel^.CreditsInUse or (Channel^.TransmitCredits > 0)) do
  begin
    Part := Channel^.PendingLength;
    if Part > Channel^.MaximumFrame then
      Part := Channel^.MaximumFrame;
    SendFrame(Session, Channel^.Dlci, Session^.Initiator, RfcommUih, False, False, 0, @Channel^.Pending[0], Part);
    if Channel^.CreditsInUse then
      Dec(Channel^.TransmitCredits);
    Move(Channel^.Pending[Part], Channel^.Pending[0], Channel^.PendingLength - Part);
    Dec(Channel^.PendingLength, Part);
  end;
end;

function SendRfcomm(Channel: PRfcommChannel; Data: PByte; Length: LongWord): Boolean;
begin
  Result := False;
  if (Channel = nil) or (Channel^.State <> RfcommChannelOpen) or
     (Channel^.PendingLength + Length > RfcommPendingBytes) then
    Exit;
  Move(Data^, Channel^.Pending[Channel^.PendingLength], Length);
  Inc(Channel^.PendingLength, Length);
  FlushChannel(Channel);
  Result := True;
end;

{ --- Channels and sessions ---------------------------------------------------- }

function SessionFor(Connection: PConnection): PRfcommSession;
var
  Index: Integer;
begin
  for Index := 0 to MaximumSessions - 1 do
    if Sessions[Index].InUse and (Sessions[Index].Connection = Connection) then
      Exit(@Sessions[Index]);
  Result := nil;
end;

function SessionOfL2cap(L2cap: PL2capChannel): PRfcommSession;
begin
  Result := PRfcommSession(L2cap^.Context);
end;

function NewSession(Connection: PConnection; Initiator: Boolean): PRfcommSession;
var
  Index: Integer;
begin
  for Index := 0 to MaximumSessions - 1 do
    if not Sessions[Index].InUse then
    begin
      ZeroMemory(@Sessions[Index], SizeOf(TRfcommSession));
      Sessions[Index].InUse := True;
      Sessions[Index].Connection := Connection;
      Sessions[Index].Initiator := Initiator;
      Exit(@Sessions[Index]);
    end;
  Result := nil;
end;

function ChannelFor(Session: PRfcommSession; Dlci: Byte): PRfcommChannel;
var
  Index: Integer;
begin
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> RfcommChannelFree) and (Channels[Index].Session = Session) and
       (Channels[Index].Dlci = Dlci) then
      Exit(@Channels[Index]);
  Result := nil;
end;

function NewChannel(Session: PRfcommSession; Dlci: Byte): PRfcommChannel;
var
  Index: Integer;
begin
  for Index := 0 to MaximumChannels - 1 do
    if Channels[Index].State = RfcommChannelFree then
    begin
      ZeroMemory(@Channels[Index], SizeOf(TRfcommChannel));
      Channels[Index].Session := Session;
      Channels[Index].Connection := Session^.Connection;
      Channels[Index].Dlci := Dlci;
      Channels[Index].ServerChannel := Dlci shr 1;
      Channels[Index].MaximumFrame := RfcommDefaultFrame;
      Exit(@Channels[Index]);
    end;
  Result := nil;
end;

procedure FreeChannel(Channel: PRfcommChannel);
var
  Handlers: PRfcommHandlers;
begin
  Handlers := Channel^.Handlers;
  Channel^.State := RfcommChannelFree;
  if (Handlers <> nil) and (Channel^.Context <> nil) and Assigned(Handlers^.Closed) then
    Handlers^.Closed(Channel);
  Channel^.Handlers := nil;
  Channel^.Context := nil;
end;

function SessionHasChannels(Session: PRfcommSession): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> RfcommChannelFree) and (Channels[Index].Session = Session) then
      Exit(True);
  Result := False;
end;

{ Every DLC of the session closed, the session forgotten (its L2CAP
  channel closed unless it is already gone). }
procedure EndSession(Session: PRfcommSession; CloseL2cap: Boolean);
var
  Index: Integer;
  L2cap: PL2capChannel;
begin
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State <> RfcommChannelFree) and (Channels[Index].Session = Session) then
      FreeChannel(@Channels[Index]);
  L2cap := Session^.L2cap;
  Session^.L2cap := nil;
  Session^.InUse := False;
  if L2cap <> nil then
  begin
    L2cap^.Context := nil;
    if CloseL2cap then
      CloseL2capChannel(L2cap);
  end;
end;

procedure ChannelOpened(Channel: PRfcommChannel);
var
  Session: PRfcommSession;
begin
  Session := PRfcommSession(Channel^.Session);
  Channel^.State := RfcommChannelOpen;
  Channel^.ReceiveCredits := RfcommDefaultCredits;
  SendModemStatus(Session, Channel^.Dlci, True, RfcommModemSignals);
  WriteRfcomm('channel open: ', Channel^.ServerChannel);
  if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Opened) then
    Channel^.Handlers^.Opened(Channel);
end;

{ The session is up: outgoing DLCs waiting for it negotiate. }
procedure SessionOpened(Session: PRfcommSession);
var
  Index: Integer;
begin
  Session^.Open := True;
  for Index := 0 to MaximumChannels - 1 do
    if (Channels[Index].State = RfcommChannelWaitSession) and (Channels[Index].Session = Session) then
    begin
      Channels[Index].State := RfcommChannelWaitParameters;
      SendParameters(Session, @Channels[Index], True, RfcommCreditsRequest);
    end;
end;

function FindServer(ServerChannel: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to ServerCount - 1 do
    if Servers[Index].ServerChannel = ServerChannel then
      Exit(Index);
  Result := -1;
end;

{ --- The multiplexer's commands ------------------------------------------------ }

procedure HandleParameters(Session: PRfcommSession; const Command: TRfcommCommand);
var
  Parameters: TRfcommParameters;
  Channel: PRfcommChannel;
begin
  if not ParseRfcommParameters(Command.Data, Command.Length, Parameters) then
    Exit;
  Channel := ChannelFor(Session, Parameters.Dlci);
  if Command.IsCommand then
  begin
    if Channel = nil then
    begin
      if FindServer(Parameters.Dlci shr 1) < 0 then
      begin
        SendResponseFrame(Session, Parameters.Dlci, RfcommDm);
        Exit;
      end;
      Channel := NewChannel(Session, Parameters.Dlci);
      if Channel = nil then
      begin
        SendResponseFrame(Session, Parameters.Dlci, RfcommDm);
        Exit;
      end;
      Channel^.State := RfcommChannelNegotiated;
    end;
    if (Parameters.MaximumFrame <> 0) and (Parameters.MaximumFrame < Channel^.MaximumFrame) then
      Channel^.MaximumFrame := Parameters.MaximumFrame;
    Channel^.CreditsInUse := Parameters.FlowControl = RfcommCreditsRequest;
    if Channel^.CreditsInUse then
    begin
      Channel^.TransmitCredits := Parameters.Credits;
      SendParameters(Session, Channel, False, RfcommCreditsGranted);
    end
    else
      SendParameters(Session, Channel, False, 0);
    Exit;
  end;
  { The answer to our PN. }
  if (Channel = nil) or (Channel^.State <> RfcommChannelWaitParameters) then
    Exit;
  if (Parameters.MaximumFrame <> 0) and (Parameters.MaximumFrame < Channel^.MaximumFrame) then
    Channel^.MaximumFrame := Parameters.MaximumFrame;
  Channel^.CreditsInUse := Parameters.FlowControl = RfcommCreditsGranted;
  if Channel^.CreditsInUse then
    Channel^.TransmitCredits := Parameters.Credits;
  Channel^.State := RfcommChannelWaitAcknowledge;
  SendCommandFrame(Session, Channel^.Dlci, RfcommSabm);
end;

procedure HandleMultiplexer(Session: PRfcommSession; Data: PByte; Length: LongWord);
var
  Command: TRfcommCommand;
  TypeByte: Byte;
begin
  if not ParseRfcommCommand(Data, Length, Command) then
    Exit;
  case Command.CommandType of
    RfcommParameterNegotiation:
      HandleParameters(Session, Command);
    RfcommModemStatus:
      if Command.IsCommand and (Command.Length >= 2) then
        SendMultiplexer(Session, RfcommModemStatus, False, Command.Data, Command.Length);
    RfcommRemotePortNegotiation, RfcommRemoteLineStatus, RfcommTest:
      if Command.IsCommand then
        SendMultiplexer(Session, Command.CommandType, False, Command.Data, Command.Length);
    RfcommFlowOn, RfcommFlowOff:
      if Command.IsCommand then
        SendMultiplexer(Session, Command.CommandType, False, nil, 0);
    RfcommNotSupported:
      ;
  else
    if Command.IsCommand then
    begin
      TypeByte := Data[0];
      SendMultiplexer(Session, RfcommNotSupported, False, @TypeByte, 1);
    end;
  end;
end;

{ --- Frames ------------------------------------------------------------------ }

procedure HandleSabm(Session: PRfcommSession; Dlci: Byte);
var
  Channel: PRfcommChannel;
  Server: Integer;
begin
  if Dlci = 0 then
  begin
    SendResponseFrame(Session, 0, RfcommUa);
    Session^.Open := True;
    Exit;
  end;
  Channel := ChannelFor(Session, Dlci);
  Server := FindServer(Dlci shr 1);
  if (Server < 0) or ((Channel <> nil) and (Channel^.State <> RfcommChannelNegotiated)) then
  begin
    SendResponseFrame(Session, Dlci, RfcommDm);
    Exit;
  end;
  if Channel = nil then
  begin
    { No PN first: the defaults, no credits. }
    Channel := NewChannel(Session, Dlci);
    if Channel = nil then
    begin
      SendResponseFrame(Session, Dlci, RfcommDm);
      Exit;
    end;
  end;
  if not Servers[Server].Accept(Channel) then
  begin
    Channel^.Handlers := nil;
    Channel^.State := RfcommChannelFree;
    SendResponseFrame(Session, Dlci, RfcommDm);
    Exit;
  end;
  SendResponseFrame(Session, Dlci, RfcommUa);
  ChannelOpened(Channel);
end;

procedure HandleAcknowledge(Session: PRfcommSession; Dlci: Byte);
var
  Channel: PRfcommChannel;
begin
  if Dlci = 0 then
  begin
    if Session^.Initiator and not Session^.Open then
      SessionOpened(Session)
    else if not SessionHasChannels(Session) then
      EndSession(Session, True);
    Exit;
  end;
  Channel := ChannelFor(Session, Dlci);
  if Channel = nil then
    Exit;
  case Channel^.State of
    RfcommChannelWaitAcknowledge:
      ChannelOpened(Channel);
    RfcommChannelWaitDisconnect:
      begin
        FreeChannel(Channel);
        { The last DLC gone: the session ends, as Linux's does. }
        if Session^.Initiator and not SessionHasChannels(Session) then
          SendCommandFrame(Session, 0, RfcommDisc);
      end;
  end;
end;

procedure HandleData(Session: PRfcommSession; const Frame: TRfcommFrame);
var
  Channel: PRfcommChannel;
begin
  if Frame.Dlci = 0 then
  begin
    HandleMultiplexer(Session, Frame.Data, Frame.Length);
    Exit;
  end;
  Channel := ChannelFor(Session, Frame.Dlci);
  if (Channel = nil) or (Channel^.State <> RfcommChannelOpen) then
    Exit;
  if Channel^.CreditsInUse and Frame.PollFinal then
  begin
    Inc(Channel^.TransmitCredits, Frame.Credits);
    FlushChannel(Channel);
  end;
  if Frame.Length = 0 then
    Exit;
  if Channel^.CreditsInUse then
  begin
    if Channel^.ReceiveCredits > 0 then
      Dec(Channel^.ReceiveCredits);
    if Channel^.ReceiveCredits <= 2 then
      GiveCredits(Channel);
  end;
  if (Channel^.Handlers <> nil) and Assigned(Channel^.Handlers^.Received) then
    Channel^.Handlers^.Received(Channel, Frame.Data, Frame.Length);
end;

procedure L2capReceived(L2cap: PL2capChannel; Data: PByte; Length: LongWord);
var
  Session: PRfcommSession;
  Frame: TRfcommFrame;
  Channel: PRfcommChannel;
begin
  Session := SessionOfL2cap(L2cap);
  if Session = nil then
    Exit;
  if not ParseRfcommFrame(Data, Length, True, Frame) then
    Exit;
  { A P/F UIH carries credits only on a DLC that uses them. }
  if (Frame.Control = RfcommUih) and Frame.PollFinal and (Frame.Dlci <> 0) then
  begin
    Channel := ChannelFor(Session, Frame.Dlci);
    if (Channel = nil) or not Channel^.CreditsInUse then
      ParseRfcommFrame(Data, Length, False, Frame);
  end;
  case Frame.Control of
    RfcommSabm:
      HandleSabm(Session, Frame.Dlci);
    RfcommUa:
      HandleAcknowledge(Session, Frame.Dlci);
    RfcommDm:
      begin
        Channel := ChannelFor(Session, Frame.Dlci);
        if Channel <> nil then
          FreeChannel(Channel);
      end;
    RfcommDisc:
      begin
        SendResponseFrame(Session, Frame.Dlci, RfcommUa);
        if Frame.Dlci = 0 then
          EndSession(Session, False)
        else
        begin
          Channel := ChannelFor(Session, Frame.Dlci);
          if Channel <> nil then
            FreeChannel(Channel);
        end;
      end;
    RfcommUih:
      HandleData(Session, Frame);
  end;
end;

procedure L2capOpened(L2cap: PL2capChannel);
var
  Session: PRfcommSession;
begin
  Session := SessionOfL2cap(L2cap);
  if (Session <> nil) and Session^.Initiator then
    SendCommandFrame(Session, 0, RfcommSabm);
end;

procedure L2capClosed(L2cap: PL2capChannel);
var
  Session: PRfcommSession;
begin
  Session := SessionOfL2cap(L2cap);
  if Session = nil then
    Exit;
  Session^.L2cap := nil;
  EndSession(Session, False);
end;

function AcceptRfcomm(L2cap: PL2capChannel): Boolean;
var
  Session: PRfcommSession;
begin
  Result := False;
  if SessionFor(L2cap^.Connection) <> nil then
    Exit;
  Session := NewSession(L2cap^.Connection, False);
  if Session = nil then
    Exit;
  Session^.L2cap := L2cap;
  L2cap^.Handlers := @L2capHandlers;
  L2cap^.Context := Session;
  Result := True;
end;

procedure StartRfcomm;
begin
  L2capHandlers.Opened := @L2capOpened;
  L2capHandlers.Received := @L2capReceived;
  L2capHandlers.Closed := @L2capClosed;
  RegisterL2capServer(PsmRfcomm, @AcceptRfcomm);
end;

procedure RemoveRfcommServer(ServerChannel: Byte);
var
  Index: Integer;
begin
  Index := FindServer(ServerChannel);
  if Index < 0 then
    Exit;
  Servers[Index] := Servers[ServerCount - 1];
  Dec(ServerCount);
end;

procedure RegisterRfcommServer(ServerChannel: Byte; Accept: TRfcommAccept);
begin
  if (ServerCount >= MaximumServers) or (FindServer(ServerChannel) >= 0) then
    Exit;
  Servers[ServerCount].ServerChannel := ServerChannel;
  Servers[ServerCount].Accept := Accept;
  Inc(ServerCount);
end;

function OpenRfcommChannel(Connection: PConnection; ServerChannel: Byte; Handlers: PRfcommHandlers;
  Context: Pointer): PRfcommChannel;
var
  Session: PRfcommSession;
begin
  Result := nil;
  Session := SessionFor(Connection);
  if Session = nil then
  begin
    Session := NewSession(Connection, True);
    if Session = nil then
      Exit;
    Session^.L2cap := OpenL2capChannel(Connection, PsmRfcomm, @L2capHandlers, Session);
    if Session^.L2cap = nil then
    begin
      Session^.InUse := False;
      Exit;
    end;
  end;
  Result := NewChannel(Session, RfcommDlci(ServerChannel, Session^.Initiator));
  if Result = nil then
    Exit;
  Result^.Outgoing := True;
  Result^.Handlers := Handlers;
  Result^.Context := Context;
  if Session^.Open then
  begin
    Result^.State := RfcommChannelWaitParameters;
    SendParameters(Session, Result, True, RfcommCreditsRequest);
  end
  else
    Result^.State := RfcommChannelWaitSession;
end;

procedure CloseRfcommChannel(Channel: PRfcommChannel);
var
  Session: PRfcommSession;
begin
  if (Channel = nil) or (Channel^.State = RfcommChannelFree) then
    Exit;
  Session := PRfcommSession(Channel^.Session);
  if Channel^.State in [RfcommChannelOpen, RfcommChannelWaitAcknowledge] then
  begin
    Channel^.State := RfcommChannelWaitDisconnect;
    SendCommandFrame(Session, Channel^.Dlci, RfcommDisc);
  end
  else
    FreeChannel(Channel);
end;

procedure StopRfcommOnConnection(Connection: PConnection);
var
  Session: PRfcommSession;
begin
  Session := SessionFor(Connection);
  if Session <> nil then
    { The link is going: its L2CAP channels go with it. }
    EndSession(Session, False);
end;

end.
