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
  TCP for sockets: listen, accept, connect, send, receive, shut down
  and close, under the network lock.

  Sending copies into the connection's send buffer (growing it, or
  waiting for room unless the socket does not wait) and lets TcpOutput
  send what the windows allow. Receiving takes from the receive buffer
  (which may grow, Network.TcpBuffers), and tells the peer when reading
  opened the window by two segments or more. A connection takes its
  socket's options (no delay, time to live, keep-alives, buffer sizes)
  when it is made and whenever they change; connect offers window
  scaling, SACK and timestamps. Closing
  the socket hands the connection over: with unread data it is reset
  (RFC 2525), otherwise it sends its FIN and finishes on its own; a
  listener resets the connections still waiting to be accepted.
}
unit Network.TcpSockets;

{$mode objfpc}

interface

uses
  Network.Addresses,
  Network.Sockets;

procedure DescribeTcpReadiness(Socket: PSocket; out IsReadable, IsWritable: Boolean);
{ The socket is being deleted. }
procedure CloseTcpSocket(Socket: PSocket);
{ SO_LINGER with time: before the last handle of Socket goes, sends the
  FIN and waits (up to the linger time) until everything sent was
  acknowledged. Call at passive level, holding nothing. }
procedure LingerBeforeLastClose(Socket: PSocket);
function ListenOnTcpSocket(Socket: PSocket; Backlog: LongWord): LongInt;
{ NewSocket belongs to Owner, the process accepting. }
function AcceptOnTcpSocket(Socket: PSocket; constref Owner: TSocketOwner; out NewSocket: PSocket): LongInt;
function ConnectTcpSocket(Socket: PSocket; constref Destination: TNetworkEndpoint): LongInt;
function SendOnTcpSocket(Socket: PSocket; Data: PByte; Length: LongWord; Flags: LongWord): Int64;
function ReceiveOnTcpSocket(Socket: PSocket; Data: PByte; Length: LongWord; Flags: LongWord): Int64;
function ShutdownTcpSocket(Socket: PSocket; How: LongWord): LongInt;
{ Bytes waiting to be read. }
function TcpReadableBytes(Socket: PSocket): LongWord;
{ The peer of a connected socket; False if it has none. }
function TcpPeer(Socket: PSocket; out Peer: TNetworkEndpoint): Boolean;
{ The error the connection ended with (reported once); ErrorNone if
  none. }
function TakeTcpError(Socket: PSocket): LongInt;
{ Passes changed options (no delay, time to live, keep-alives, buffer
  sizes) to the connection. }
procedure ApplyTcpOptions(Socket: PSocket);
{ SocketOptionReceiveBuffer, SocketOptionSendBuffer,
  SocketOptionTcpFeatures and SocketOptionTcpRetransmissions. }
function TcpOptionValue(Socket: PSocket; Option: LongWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.LinkedList,
  Network.Core,
  Network.ByteRings,
  Network.Interfaces,
  Network.IpOutput,
  Network.Ports,
  Network.TcpTypes,
  Network.TcpConnections,
  Network.TcpSegments,
  Network.TcpStates,
  Network.TcpOutput,
  Network.TcpKeepAlive,
  Network.TcpBuffers,
  Network.TcpWindows,
  Network.UnpredictableNumbers,
  Network.Statistics,
  Kernel.Clock,
  Kernel.Scheduler;

function ConnectionOf(Socket: PSocket): PTcpConnection;
begin
  Result := PTcpConnection(Socket^.Connection);
end;

function Minimum(First, Second: LongWord): LongWord;
begin
  if First < Second then
    Result := First
  else
    Result := Second;
end;

{ The socket's options onto its connection. }
procedure CopySocketOptions(Socket: PSocket; Connection: PTcpConnection);
begin
  Connection^.BoundInterface := Socket^.BoundInterface;
  Connection^.TimeToLive := Socket^.TimeToLive;
  Connection^.TrafficClass := Socket^.TrafficClass;
  Connection^.NoDelay := Socket^.NoDelay;
  Connection^.KeepAlive := Socket^.KeepAlive;
  Connection^.KeepAliveIdleSeconds := Socket^.KeepAliveIdleSeconds;
  Connection^.KeepAliveIntervalSeconds := Socket^.KeepAliveIntervalSeconds;
  Connection^.KeepAliveCount := Socket^.KeepAliveCount;
  Connection^.RequestedReceiveBuffer := Socket^.RequestedReceiveBuffer;
  Connection^.RequestedSendBuffer := Socket^.RequestedSendBuffer;
  Connection^.DropEvery := Socket^.DropEvery;
end;

procedure DescribeTcpReadiness(Socket: PSocket; out IsReadable, IsWritable: Boolean);
var
  Connection: PTcpConnection;
  HasError: Boolean;
begin
  Connection := ConnectionOf(Socket);
  HasError := Socket^.PendingError <> ErrorNone;
  if Connection = nil then
  begin
    IsReadable := HasError or Socket^.ReceiveIsShut;
    IsWritable := HasError;
    Exit;
  end;
  if Connection^.State = TcpListen then
  begin
    IsReadable := (Connection^.AcceptQueueCount > 0) or HasError;
    IsWritable := False;
    Exit;
  end;
  HasError := HasError or (Connection^.Error <> ErrorNone);
  IsReadable := (Connection^.ReceiveBuffer.Count > 0) or Connection^.FinReceived or
    (Connection^.State = TcpClosed) or HasError or Socket^.ReceiveIsShut;
  IsWritable := (StateCanSend(Connection^.State) and not Socket^.SendIsShut and
    (ByteRingFreeSpace(Connection^.SendBuffer) > 0)) or (Connection^.State = TcpClosed) or HasError;
end;

{ The error the connection ended with, reported once. }
function TakeConnectionError(Socket: PSocket; Connection: PTcpConnection): LongInt;
begin
  Result := Connection^.Error;
  Connection^.Error := ErrorNone;
  if Result = ErrorNone then
    Result := Socket^.PendingError;
  Socket^.PendingError := ErrorNone;
  UpdateSocketReadiness(Socket);
end;

{ Where the data in the send buffer starts in sequence space. }
function DataStart(Connection: PTcpConnection): LongWord;
begin
  if Connection^.State in [TcpSynSent, TcpSynReceived] then
    Result := SequenceAdd(Connection^.InitialSendSequence, 1)
  else
    Result := Connection^.SendUnacknowledged;
end;

procedure QueueFin(Connection: PTcpConnection);
begin
  if Connection^.FinQueued then
    Exit;
  Connection^.FinQueued := True;
  Connection^.FinSequence := SequenceAdd(DataStart(Connection), Connection^.SendBuffer.Count);
end;

{ Resets every child of a listener that is going away. }
procedure ResetChildren(Listener: PTcpConnection);
var
  Connection: PTcpConnection;
  Next: PTcpConnection;
begin
  Connection := FirstTcpConnection;
  while Connection <> nil do
  begin
    Next := NextTcpConnection(Connection);
    if (Connection^.Listener = Listener) and (Connection^.Socket = nil) then
      CloseTcpConnection(Connection, ErrorNone, True);
    Connection := Next;
  end;
end;

procedure CloseTcpSocket(Socket: PSocket);
var
  Connection: PTcpConnection;
begin
  Connection := ConnectionOf(Socket);
  if Connection = nil then
    Exit;
  Connection^.Socket := nil;
  Socket^.Connection := nil;
  case Connection^.State of
    TcpListen:
      begin
        ResetChildren(Connection);
        FreeTcpConnection(Connection);
      end;
    TcpClosed, TcpSynSent:
      CloseTcpConnection(Connection, ErrorNone, False);
    TcpSynReceived, TcpEstablished, TcpCloseWait:
      { Unread data, or SO_LINGER with no time: a reset (RFC 2525 2.17). }
      if (Connection^.ReceiveBuffer.Count > 0) or (Socket^.LingerSeconds = 0) then
        CloseTcpConnection(Connection, ErrorNone, True)
      else
      begin
        QueueFin(Connection);
        if Connection^.State = TcpCloseWait then
          EnterTcpState(Connection, TcpLastAck)
        else
          EnterTcpState(Connection, TcpFinWait1);
        TcpOutput(Connection);
      end;
    TcpFinWait2:
      begin
        Connection^.CloseDeadline := NetworkNow + OrphanFinWaitNanoseconds;
        RequestNetworkWakeAt(Connection^.CloseDeadline);
      end;
  end;
end;

{ Everything sent, the FIN with it, was acknowledged - or the connection
  is gone. }
function SendingIsDone(Connection: PTcpConnection): Boolean;
begin
  Result := (Connection = nil) or (Connection^.Error <> ErrorNone) or
    (Connection^.State in [TcpClosed, TcpFinWait2, TcpTimeWait, TcpListen, TcpSynSent]);
end;

procedure LingerBeforeLastClose(Socket: PSocket);
var
  Deadline: QWord;
  Done: Boolean;
begin
  if (Socket^.Protocol <> SocketProtocolTcp) or (Socket^.LingerSeconds <= 0) then
    Exit;
  Deadline := ClockNanoseconds + QWord(Socket^.LingerSeconds) * 1000000000;
  LockNetwork;
  if (ConnectionOf(Socket) <> nil) and not SendingIsDone(ConnectionOf(Socket)) then
    ShutdownTcpSocket(Socket, SocketShutdownSend);
  Done := SendingIsDone(ConnectionOf(Socket));
  UnlockNetwork;
  while not Done and (ClockNanoseconds < Deadline) do
  begin
    SleepMilliseconds(5);
    LockNetwork;
    Done := SendingIsDone(ConnectionOf(Socket));
    UnlockNetwork;
  end;
end;

{ A socket that listens or connects (to Remote; nil when listening)
  without having bound gets a port. }
function BindImplicitly(Socket: PSocket; Remote: PNetworkEndpoint): LongInt;
var
  Port: Word;
begin
  if Socket^.IsBound then
    Exit(ErrorNone);
  Port := ChooseDynamicPort(Socket, Socket^.Local, Remote);
  if Port = 0 then
    Exit(ErrorAddressInUse);
  Socket^.Local.Port := Port;
  Socket^.IsBound := True;
  Result := ErrorNone;
end;

function ListenOnTcpSocket(Socket: PSocket; Backlog: LongWord): LongInt;
var
  Connection: PTcpConnection;
begin
  if (Backlog = 0) or (Backlog > MaximumListenBacklog) then
    Backlog := MaximumListenBacklog;
  Connection := ConnectionOf(Socket);
  if Connection <> nil then
  begin
    if Connection^.State <> TcpListen then
      Exit(ErrorInvalidArgument);
    Connection^.Backlog := Backlog;
    Exit(ErrorNone);
  end;
  Result := BindImplicitly(Socket, nil);
  if Result <> ErrorNone then
    Exit;
  { Two sockets may share a port while neither listens (with
    SocketOptionReuseAddress); only one of them may listen on it. }
  if not PortIsFree(Socket, Socket^.Local, Socket^.Local.Port, True) then
    Exit(ErrorAddressInUse);
  Connection := CreateTcpConnection;
  if Connection = nil then
    Exit(ErrorOutOfMemory);
  Connection^.Local := Socket^.Local;
  CopySocketOptions(Socket, Connection);
  Connection^.Backlog := Backlog;
  Connection^.State := TcpListen;
  Connection^.Socket := Socket;
  Socket^.Connection := Connection;
  UpdateSocketReadiness(Socket);
end;

{ Gives the first connection waiting on Listener a socket of its own. }
function TakeAcceptedConnection(Socket: PSocket; Listener: PTcpConnection; constref Owner: TSocketOwner;
  out NewSocket: PSocket): LongInt;
var
  Child: PTcpConnection;
begin
  Child := PTcpConnection(ContainingRecord(Listener^.AcceptQueue.Next, FieldOffset(PTcpConnection(nil)^.AcceptLink)));
  NewSocket := AllocateSocket(Socket^.Family, Socket^.Kind, SocketProtocolTcp, Owner);
  if NewSocket = nil then
    Exit(ErrorOutOfMemory);
  RemoveListEntry(@Child^.AcceptLink);
  Dec(Listener^.AcceptQueueCount);
  Dec(Listener^.ChildCount);
  Child^.Listener := nil;
  NewSocket^.IsBound := True;
  NewSocket^.Local := Child^.Local;
  NewSocket^.IsConnected := True;
  NewSocket^.Peer := Child^.Remote;
  NewSocket^.TimeToLive := Socket^.TimeToLive;
  NewSocket^.TrafficClass := Socket^.TrafficClass;
  NewSocket^.LingerSeconds := Socket^.LingerSeconds;
  NewSocket^.NoDelay := Socket^.NoDelay;
  NewSocket^.BoundInterface := Socket^.BoundInterface;
  NewSocket^.KeepAlive := Socket^.KeepAlive;
  NewSocket^.KeepAliveIdleSeconds := Socket^.KeepAliveIdleSeconds;
  NewSocket^.KeepAliveIntervalSeconds := Socket^.KeepAliveIntervalSeconds;
  NewSocket^.KeepAliveCount := Socket^.KeepAliveCount;
  NewSocket^.RequestedReceiveBuffer := Socket^.RequestedReceiveBuffer;
  NewSocket^.RequestedSendBuffer := Socket^.RequestedSendBuffer;
  NewSocket^.DropEvery := Socket^.DropEvery;
  NewSocket^.Connection := Child;
  Child^.Socket := NewSocket;
  UpdateSocketReadiness(NewSocket);
  UpdateSocketReadiness(Socket);
  Result := ErrorNone;
end;

function AcceptOnTcpSocket(Socket: PSocket; constref Owner: TSocketOwner; out NewSocket: PSocket): LongInt;
var
  Listener: PTcpConnection;
  Deadline: QWord;
begin
  NewSocket := nil;
  Listener := ConnectionOf(Socket);
  if (Listener = nil) or (Listener^.State <> TcpListen) then
    Exit(ErrorInvalidArgument);
  Deadline := SocketWaitDeadline(Socket^.ReceiveTimeout);
  repeat
    { The socket may have been closed by another thread meanwhile. }
    if Socket^.Connection <> Listener then
      Exit(ErrorBadHandle);
    if Listener^.AcceptQueueCount > 0 then
      Exit(TakeAcceptedConnection(Socket, Listener, Owner, NewSocket));
    Result := TakePendingError(Socket);
    if Result <> ErrorNone then
      Exit;
    if Socket^.NonBlocking then
      Exit(ErrorWouldBlock);
    Result := WaitOnSocket(@Socket^.Readable, Deadline);
  until Result <> ErrorNone;
end;

function ConnectTcpSocket(Socket: PSocket; constref Destination: TNetworkEndpoint): LongInt;
var
  Connection: PTcpConnection;
  Remote: TNetworkEndpoint;
  Source: TNetworkEndpoint;
  Deadline: QWord;
begin
  Connection := ConnectionOf(Socket);
  if Connection <> nil then
  begin
    case Connection^.State of
      TcpSynSent, TcpSynReceived: Exit(ErrorAlreadyInProgress);
      TcpListen: Exit(ErrorInvalidArgument);
      TcpClosed:
        begin
          { An attempt that failed: a new one may be made. }
          Connection^.Socket := nil;
          Socket^.Connection := nil;
          FreeTcpConnection(Connection);
        end;
    else
      Exit(ErrorAlreadyConnected);
    end;
  end;
  Remote := Destination;
  if EndpointIsUnspecified(Remote) then
    Remote := LoopbackEndpoint(Remote.Family, Remote.Port);
  if Remote.Port = 0 then
    Exit(ErrorConnectionRefused);
  Result := ChooseSourceAddress(Remote, Socket^.BoundInterface, Source);
  if Result <> ErrorNone then
    Exit;
  if EndpointIsUnspecified(Socket^.Local) then
  begin
    Source.Port := Socket^.Local.Port;
    Socket^.Local := Source;
  end;
  Result := BindImplicitly(Socket, @Remote);
  if Result <> ErrorNone then
    Exit;
  if FindTcpConnection(Socket^.Local, Remote) <> nil then
    Exit(ErrorAddressInUse);

  Connection := CreateTcpConnection;
  if Connection = nil then
    Exit(ErrorOutOfMemory);
  CopySocketOptions(Socket, Connection);
  if not CreateConnectionBuffers(Connection) then
  begin
    FreeTcpConnection(Connection);
    Exit(ErrorOutOfMemory);
  end;
  Connection^.Local := Socket^.Local;
  Connection^.Remote := Remote;
  { Offered in the SYN; the answer decides. }
  Connection^.WindowScaling := True;
  Connection^.SackPermitted := True;
  Connection^.Timestamps := True;
  Connection^.MaximumSegment := OwnMaximumSegment(Remote, Socket^.BoundInterface);
  Connection^.InitialSendSequence := InitialSequenceFor(Connection^.Local, Connection^.Remote);
  Connection^.TimestampOffset := TimestampOffsetFor(Connection^.Local, Connection^.Remote);
  Connection^.SendUnacknowledged := Connection^.InitialSendSequence;
  Connection^.SendNext := Connection^.InitialSendSequence;
  Connection^.SendMaximum := Connection^.InitialSendSequence;
  Connection^.State := TcpSynSent;
  Inc(NetworkStatistics.Tcp.ActiveOpens);
  Connection^.Socket := Socket;
  Socket^.Connection := Connection;
  Socket^.Peer := Remote;
  TcpOutput(Connection);
  UpdateSocketReadiness(Socket);

  if Socket^.NonBlocking then
    Exit(ErrorInProgress);
  Deadline := SocketWaitDeadline(Socket^.SendTimeout);
  while Connection^.State in [TcpSynSent, TcpSynReceived] do
  begin
    Result := WaitOnSocket(@Socket^.Writable, Deadline);
    if Socket^.Connection <> Connection then
      Exit(ErrorBadHandle);
    if Result = ErrorWouldBlock then
      Exit(ErrorInProgress);
    if Result <> ErrorNone then
      Exit;
  end;
  if Connection^.State = TcpClosed then
  begin
    Result := TakeConnectionError(Socket, Connection);
    if Result = ErrorNone then
      Result := ErrorConnectionRefused;
    Exit;
  end;
  Socket^.IsConnected := True;
  Result := ErrorNone;
end;

{ Why a connection cannot take data now; ErrorNone if it can. }
function SendRefusal(Socket: PSocket; Connection: PTcpConnection): LongInt;
begin
  if Connection^.State = TcpClosed then
  begin
    Result := TakeConnectionError(Socket, Connection);
    if Result = ErrorNone then
      Result := ErrorBrokenPipe;
    Exit;
  end;
  if Socket^.SendIsShut or Connection^.FinQueued then
    Exit(ErrorBrokenPipe);
  Result := ErrorNone;
end;

function SendOnTcpSocket(Socket: PSocket; Data: PByte; Length: LongWord; Flags: LongWord): Int64;
var
  Connection: PTcpConnection;
  Total: LongWord;
  Written: LongWord;
  Error: LongInt;
  Deadline: QWord;
  MayWait: Boolean;
begin
  Connection := ConnectionOf(Socket);
  if (Connection = nil) or (Connection^.State = TcpListen) then
    Exit(-ErrorNotConnected);
  MayWait := not Socket^.NonBlocking and ((Flags and SocketFlagDontWait) = 0);
  Deadline := SocketWaitDeadline(Socket^.SendTimeout);
  Total := 0;
  while Total < Length do
  begin
    if Socket^.Connection <> Connection then
      Break;
    Error := SendRefusal(Socket, Connection);
    if Error <> ErrorNone then
    begin
      if Total > 0 then
        Break;
      Exit(-Error);
    end;
    if StateCanSend(Connection^.State) and (ByteRingFreeSpace(Connection^.SendBuffer) = 0) then
      GrowSendBuffer(Connection);
    if StateCanSend(Connection^.State) and (ByteRingFreeSpace(Connection^.SendBuffer) > 0) then
    begin
      Written := AppendToByteRing(Connection^.SendBuffer, Data + Total, Length - Total);
      Total := Total + Written;
      TcpOutput(Connection);
      UpdateSocketReadiness(Socket);
      Continue;
    end;
    { No room yet, or still connecting. }
    if not MayWait then
    begin
      if Total > 0 then
        Break;
      Exit(-ErrorWouldBlock);
    end;
    Error := WaitOnSocket(@Socket^.Writable, Deadline);
    if Error <> ErrorNone then
    begin
      if Total > 0 then
        Break;
      Exit(-Error);
    end;
  end;
  Result := Total;
end;

{ After reading: tells the peer when its window opened noticeably. }
procedure UpdateWindowAfterRead(Connection: PTcpConnection);
var
  NewEdge: LongWord;
begin
  if not StateCanReceive(Connection^.State) then
    Exit;
  NewEdge := SequenceAdd(Connection^.ReceiveNext, ReceiveBufferRoom(Connection));
  if SequenceAfterOrEqual(NewEdge, SequenceAdd(Connection^.AdvertisedEdge, 2 * Connection^.MaximumSegment)) or
     ((Connection^.AdvertisedEdge = Connection^.ReceiveNext) and SequenceAfter(NewEdge, Connection^.AdvertisedEdge)) then
    SendAckNow(Connection);
end;

function ReceiveOnTcpSocket(Socket: PSocket; Data: PByte; Length: LongWord; Flags: LongWord): Int64;
var
  Connection: PTcpConnection;
  Count: LongWord;
  Error: LongInt;
  Deadline: QWord;
begin
  Connection := ConnectionOf(Socket);
  if (Connection = nil) or (Connection^.State = TcpListen) then
    Exit(-ErrorNotConnected);
  Deadline := SocketWaitDeadline(Socket^.ReceiveTimeout);
  repeat
    if Socket^.Connection <> Connection then
      Exit(-ErrorBadHandle);
    if Connection^.ReceiveBuffer.Count > 0 then
    begin
      Count := Minimum(Length, Connection^.ReceiveBuffer.Count);
      CopyFromByteRing(Connection^.ReceiveBuffer, 0, Data, Count);
      if (Flags and SocketFlagPeek) = 0 then
      begin
        DiscardFromByteRing(Connection^.ReceiveBuffer, Count);
        NoteBytesRead(Connection, Count);
        UpdateWindowAfterRead(Connection);
      end;
      UpdateSocketReadiness(Socket);
      Exit(Count);
    end;
    if (Connection^.Error <> ErrorNone) or (Socket^.PendingError <> ErrorNone) then
      Exit(-TakeConnectionError(Socket, Connection));
    if Connection^.FinReceived or Socket^.ReceiveIsShut or (Connection^.State = TcpClosed) then
      Exit(0);
    if Socket^.NonBlocking or ((Flags and SocketFlagDontWait) <> 0) then
      Exit(-ErrorWouldBlock);
    Error := WaitOnSocket(@Socket^.Readable, Deadline);
  until Error <> ErrorNone;
  Result := -Error;
end;

function ShutdownTcpSocket(Socket: PSocket; How: LongWord): LongInt;
var
  Connection: PTcpConnection;
begin
  Connection := ConnectionOf(Socket);
  if (Connection = nil) or (Connection^.State in [TcpListen, TcpSynSent, TcpClosed]) then
    Exit(ErrorNotConnected);
  if (How and SocketShutdownReceive) <> 0 then
    Socket^.ReceiveIsShut := True;
  if ((How and SocketShutdownSend) <> 0) and not Socket^.SendIsShut then
  begin
    Socket^.SendIsShut := True;
    if StateCanSend(Connection^.State) or (Connection^.State = TcpSynReceived) then
    begin
      QueueFin(Connection);
      if Connection^.State = TcpCloseWait then
        EnterTcpState(Connection, TcpLastAck)
      else
        EnterTcpState(Connection, TcpFinWait1);
      TcpOutput(Connection);
    end;
  end;
  UpdateSocketReadiness(Socket);
  Result := ErrorNone;
end;

function TcpReadableBytes(Socket: PSocket): LongWord;
var
  Connection: PTcpConnection;
begin
  Connection := ConnectionOf(Socket);
  if (Connection = nil) or (Connection^.State = TcpListen) then
    Exit(0);
  Result := Connection^.ReceiveBuffer.Count;
end;

function TcpPeer(Socket: PSocket; out Peer: TNetworkEndpoint): Boolean;
var
  Connection: PTcpConnection;
begin
  Peer := UnspecifiedEndpoint(Socket^.Family);
  Connection := ConnectionOf(Socket);
  Result := (Connection <> nil) and Connection^.WasEstablished;
  if Result then
    Peer := Connection^.Remote;
end;

function TakeTcpError(Socket: PSocket): LongInt;
var
  Connection: PTcpConnection;
begin
  Connection := ConnectionOf(Socket);
  if (Connection = nil) or (Connection^.Error = ErrorNone) then
    Exit(ErrorNone);
  Result := TakeConnectionError(Socket, Connection);
end;

procedure ApplyTcpOptions(Socket: PSocket);
var
  Connection: PTcpConnection;
  KeepAliveChanged: Boolean;
begin
  Connection := ConnectionOf(Socket);
  if Connection = nil then
    Exit;
  KeepAliveChanged := (Connection^.KeepAlive <> Socket^.KeepAlive) or
    (Connection^.KeepAliveIdleSeconds <> Socket^.KeepAliveIdleSeconds);
  CopySocketOptions(Socket, Connection);
  ApplyRequestedBuffers(Connection);
  if KeepAliveChanged then
    ArmKeepAlive(Connection);
  if Connection^.NoDelay then
    TcpOutput(Connection);
  UpdateSocketReadiness(Socket);
end;

function TcpOptionValue(Socket: PSocket; Option: LongWord): Int64;
var
  Connection: PTcpConnection;
begin
  Result := 0;
  Connection := ConnectionOf(Socket);
  case Option of
    SocketOptionReceiveBuffer:
      if (Connection <> nil) and (Connection^.ReceiveBuffer.Data <> nil) then
        Result := Connection^.ReceiveBuffer.Capacity
      else if Socket^.RequestedReceiveBuffer <> 0 then
        Result := Socket^.RequestedReceiveBuffer
      else
        Result := InitialReceiveBufferBytes;
    SocketOptionSendBuffer:
      if (Connection <> nil) and (Connection^.SendBuffer.Data <> nil) then
        Result := Connection^.SendBuffer.Capacity
      else if Socket^.RequestedSendBuffer <> 0 then
        Result := Socket^.RequestedSendBuffer
      else
        Result := InitialSendBufferBytes;
    SocketOptionTcpFeatures:
      if (Connection <> nil) and not (Connection^.State in [TcpListen, TcpSynSent]) then
      begin
        if Connection^.WindowScaling then
          Result := Result or TcpFeatureWindowScaling;
        if Connection^.SackPermitted then
          Result := Result or TcpFeatureSack;
        if Connection^.Timestamps then
          Result := Result or TcpFeatureTimestamps;
      end;
    SocketOptionTcpRetransmissions:
      if Connection <> nil then
        Result := Connection^.RetransmittedSegments;
  end;
end;

end.
