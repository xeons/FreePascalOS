{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The FreePascalOS part of TSimpleIPCServer and TSimpleIPCClient
    (fcl-process), on the kernel's local sockets: the server listens on
    a stream socket named after its ServerID in the abstract namespace
    ("fpc-simpleipc/ID", with "-PID" for a server that is not Global),
    or at the path ServerID names when it starts with "/". A client
    connects, writes each message (its header and data) and stays
    connected until it disconnects; the server takes the connections
    and reads whole messages from them. An abstract name goes away with
    the socket, so a server that died leaves nothing behind. Part of the
    FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

uses
  Math, Abi.SystemCalls, Sys.Objects, Sys.Sockets, Sys.LocalSockets, Sys.Processes;

ResourceString
  SErrFailedToCreateSocket = 'Failed to create the IPC socket %s (error %d)';
  SErrFailedToConnect = 'Failed to connect to the IPC server %s (error %d)';

const
  IPCNamePrefix = 'fpc-simpleipc/';
  IPCListenBacklog = 16;

{ The socket name of a server: a path as it is, else a name in the
  abstract namespace. }
function IPCSocketName(const ID : String) : TAbiLocalSocketName;
begin
  if (ID <> '') and (ID[1] = '/') then
    Result := MakeLocalSocketName(ID)
  else
    Result := MakeLocalSocketName(IPCNamePrefix + ID, True);
end;

{ ---------------------------------------------------------------------
    TLocalSocketClientComm
  ---------------------------------------------------------------------}

Type
  TLocalSocketClientComm = Class(TIPCClientComm)
  Private
    FServerName : String;
    FSocket : Int64;
    FStream : THandleStream;
  Public
    Constructor Create(AOwner : TSimpleIPCClient); override;
    Destructor Destroy; override;
    Procedure Connect; override;
    Procedure Disconnect; override;
    Procedure SendMessage(MsgType : TMessageType; AStream : TStream); override;
    Function  ServerRunning : Boolean; override;
  end;

constructor TLocalSocketClientComm.Create(AOwner : TSimpleIPCClient);
begin
  inherited Create(AOwner);
  FSocket := -1;
  FServerName := Owner.ServerID;
  if Owner.ServerInstance <> '' then
    FServerName := FServerName + '-' + Owner.ServerInstance;
end;

destructor TLocalSocketClientComm.Destroy;
begin
  Disconnect;
  inherited Destroy;
end;

procedure TLocalSocketClientComm.Connect;
var
  Error : LongInt;
begin
  Disconnect;
  FSocket := CreateLocalSocket(LocalSocketStream, 0);
  if FSocket < 0 then
    DoError(SErrFailedToCreateSocket, [FServerName, -FSocket]);
  Error := ConnectLocalSocket(FSocket, IPCSocketName(FServerName));
  if Error <> ErrorNone then
    begin
    CloseSocket(FSocket);
    FSocket := -1;
    if Error = ErrorConnectionRefused then
      DoError(SErrServerNotActive, [Owner.ServerID])
    else
      DoError(SErrFailedToConnect, [FServerName, Error]);
    end;
  FStream := THandleStream.Create(THandle(FSocket));
end;

procedure TLocalSocketClientComm.Disconnect;
begin
  FreeAndNil(FStream);
  if FSocket >= 0 then
    begin
    CloseSocket(FSocket);
    FSocket := -1;
    end;
end;

procedure TLocalSocketClientComm.SendMessage(MsgType : TMessageType; AStream : TStream);
var
  Header : TMsgHeader;
begin
  Header.Version := MsgVersion;
  Header.MsgType := MsgType;
  Header.MsgLen := AStream.Size;
  FStream.WriteBuffer(Header, SizeOf(Header));
  FStream.CopyFrom(AStream, 0);
end;

{ A server runs if its socket takes a connection. }
function TLocalSocketClientComm.ServerRunning : Boolean;
var
  Probe : Int64;
begin
  Probe := CreateLocalSocket(LocalSocketStream, 0);
  Result := (Probe >= 0) and (ConnectLocalSocket(Probe, IPCSocketName(FServerName)) = ErrorNone);
  if Probe >= 0 then
    CloseSocket(Probe);
end;

{ ---------------------------------------------------------------------
    TLocalSocketServerComm
  ---------------------------------------------------------------------}

Type
  TLocalSocketServerComm = Class(TIPCServerComm)
  Private
    FServerName : String;
    FListener : Int64;
    { The clients connected, and a stream on each. }
    FConnections : array of Int64;
    FStreams : array of THandleStream;
    procedure AcceptConnection;
    procedure DropConnection(Index : Integer);
    function ReadFrom(Index : Integer) : Boolean;
  Public
    Constructor Create(AOwner : TSimpleIPCServer); override;
    Destructor Destroy; override;
    Procedure StartServer; override;
    Procedure StopServer; override;
    Function  PeekMessage(Timeout : Integer) : Boolean; override;
    Procedure ReadMessage; override;
    Function GetInstanceID : String; override;
  end;

constructor TLocalSocketServerComm.Create(AOwner : TSimpleIPCServer);
begin
  inherited Create(AOwner);
  FListener := -1;
  FServerName := Owner.ServerID;
  if not Owner.Global then
    FServerName := FServerName + '-' + GetInstanceID;
end;

destructor TLocalSocketServerComm.Destroy;
begin
  StopServer;
  inherited Destroy;
end;

procedure TLocalSocketServerComm.StartServer;
var
  Error : LongInt;
begin
  FListener := CreateLocalSocket(LocalSocketStream, 0);
  if FListener < 0 then
    DoError(SErrFailedToCreateSocket, [FServerName, -FListener]);
  Error := BindLocalSocket(FListener, IPCSocketName(FServerName));
  if Error = ErrorNone then
    Error := ListenOnSocket(FListener, IPCListenBacklog);
  if Error <> ErrorNone then
    begin
    CloseSocket(FListener);
    FListener := -1;
    DoError(SErrFailedToCreateSocket, [FServerName, Error]);
    end;
end;

procedure TLocalSocketServerComm.StopServer;
begin
  while Length(FConnections) > 0 do
    DropConnection(High(FConnections));
  if FListener >= 0 then
    begin
    CloseSocket(FListener);
    FListener := -1;
    { A path is a socket node in the file system, which stays. }
    if (FServerName <> '') and (FServerName[1] = '/') then
      DeleteFile(FServerName);
    end;
end;

procedure TLocalSocketServerComm.AcceptConnection;
var
  Peer : TAbiSocketAddress;
  Connection : Int64;
  Count : Integer;
begin
  Connection := AcceptOnSocket(FListener, Peer);
  if Connection < 0 then
    Exit;
  Count := Length(FConnections);
  SetLength(FConnections, Count + 1);
  SetLength(FStreams, Count + 1);
  FConnections[Count] := Connection;
  FStreams[Count] := THandleStream.Create(THandle(Connection));
end;

procedure TLocalSocketServerComm.DropConnection(Index : Integer);
var
  Last : Integer;
begin
  FStreams[Index].Free;
  CloseSocket(FConnections[Index]);
  Last := High(FConnections);
  FConnections[Index] := FConnections[Last];
  FStreams[Index] := FStreams[Last];
  SetLength(FConnections, Last);
  SetLength(FStreams, Last);
end;

{ Reads one message from connection Index into the queue; False (and
  the connection dropped) when the client has gone. }
function TLocalSocketServerComm.ReadFrom(Index : Integer) : Boolean;
var
  Header : TMsgHeader;
begin
  Result := FStreams[Index].Read(Header, SizeOf(Header)) = SizeOf(Header);
  if Result then
    PushMessage(Header, FStreams[Index])
  else
    DropConnection(Index);
end;

{ Waits up to Timeout milliseconds (negative: no limit) for a message
  from a client, taking new connections and noticing clients that have
  gone on the way; a message that comes is read into the queue at once.
  True when one was. }
function TLocalSocketServerComm.PeekMessage(Timeout : Integer) : Boolean;
var
  Handles : array of Int64;
  Index : Integer;
  Signaled : Int64;
  Deadline : QWord;
  WaitTime : Int64;
begin
  Result := False;
  if FListener < 0 then
    Exit;
  Deadline := GetTickCount64 + QWord(Max(Timeout, 0));
  repeat
    if Timeout < 0 then
      WaitTime := InfiniteWait
    else if GetTickCount64 >= Deadline then
      WaitTime := 0
    else
      WaitTime := Deadline - GetTickCount64;
    SetLength(Handles, Length(FConnections) + 1);
    Handles[0] := FListener;
    for Index := 0 to High(FConnections) do
      Handles[Index + 1] := FConnections[Index];
    Signaled := WaitForHandles(Handles, WaitTime);
    if Signaled < 0 then
      Exit;
    if Signaled = 0 then
      AcceptConnection
    else if ReadFrom(Signaled - 1) then
      Exit(True);
  until False;
end;

{ PeekMessage has read what came. }
procedure TLocalSocketServerComm.ReadMessage;
begin
end;

function TLocalSocketServerComm.GetInstanceID : String;
begin
  Result := IntToStr(CurrentProcessId);
end;

{ ---------------------------------------------------------------------
    Set TSimpleIPCClient / TSimpleIPCServer defaults.
  ---------------------------------------------------------------------}

function TSimpleIPCServer.CommClass : TIPCServerCommClass;
begin
  if DefaultIPCServerClass <> Nil then
    Result := DefaultIPCServerClass
  else
    Result := TLocalSocketServerComm;
end;

function TSimpleIPCClient.CommClass : TIPCClientCommClass;
begin
  if DefaultIPCClientClass <> Nil then
    Result := DefaultIPCClientClass
  else
    Result := TLocalSocketClientComm;
end;
