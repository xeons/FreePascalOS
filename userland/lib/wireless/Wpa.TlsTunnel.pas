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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A TLS connection fed by EAP messages instead of a socket: EAP-TLS,
  PEAP and TTLS (Wpa.EapPeer, Wpa.EapServer) hand it what the peer sent
  and send what it gives back, a message at a time.

  libtls reads from a blocking transport, so the handshake runs on a
  thread of its own: its transport's Receive takes what Push gave and,
  when nothing is left, tells the caller the flight is complete and
  waits for more. Push therefore returns exactly the bytes TLS wants to
  send before it needs the peer again. After the handshake the tunnel's
  records are sealed and opened on the caller's thread (Encrypt,
  Decrypt), the thread idle. The keys EAP needs come from libtls's
  exporter (TLS 1.2, RFC 5705). Both sides: CreateClient, CreateServer.
}
unit Wpa.TlsTunnel;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Classes,
  Tls.Connections,
  Tls.Transport;

type
  TTlsTunnelState = (TunnelNew, TunnelHandshaking, TunnelOpen, TunnelFailed);

  TTlsTunnel = class
  private
    FConnection: PTlsConnection;
    FIsServer: Boolean;
    FLock: TRTLCriticalSection;
    FInbound: TBytes;
    FInboundPosition: Integer;
    FOutbound: TBytes;
    FInputReady: PRTLEvent;
    FIdle: PRTLEvent;
    FWaitingForInput: Boolean;
    FState: TTlsTunnelState;
    FError: string;
    FThread: TThread;
    FQuitting: Boolean;
    FOnCallerThread: Boolean;
    procedure RunHandshake;
    procedure AppendInbound(const Data: TBytes);
    function TakeOutbound: TBytes;
  public
    constructor CreateClient(constref Options: TTlsClientOptions);
    constructor CreateServer(constref Options: TTlsServerOptions);
    destructor Destroy; override;
    { Bytes from the peer (none to start a client's handshake); returns
      what TLS sends before it needs the peer again. }
    function Push(const Data: TBytes): TBytes;
    { After the handshake: application data sealed into records. }
    function Encrypt(const Plain: TBytes): TBytes;
    { After the handshake: whole records from the peer, opened. }
    function Decrypt(const Records: TBytes): TBytes;
    { Keying material (TLS 1.2 PRF of the master secret, Label and both
      randoms). }
    function ExportKeys(const Label_: string; Length: Integer): TBytes;
    property State: TTlsTunnelState read FState;
    property Error: string read FError;
    property Connection: PTlsConnection read FConnection;
  end;

implementation

uses
  Tls.Errors,
  Tls.Client,
  Tls.Server12;

type
  THandshakeThread = class(TThread)
  private
    FTunnel: TTlsTunnel;
  protected
    procedure Execute; override;
  public
    constructor Create(Tunnel: TTlsTunnel);
  end;

constructor THandshakeThread.Create(Tunnel: TTlsTunnel);
begin
  FTunnel := Tunnel;
  inherited Create(False);
end;

procedure THandshakeThread.Execute;
begin
  FTunnel.RunHandshake;
end;

function TunnelSend(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Tunnel: TTlsTunnel;
  Position: Integer;
begin
  Tunnel := TTlsTunnel(Context);
  EnterCriticalSection(Tunnel.FLock);
  Position := System.Length(Tunnel.FOutbound);
  SetLength(Tunnel.FOutbound, Position + Integer(Length));
  if Length > 0 then
    Move(Buffer^, Tunnel.FOutbound[Position], Length);
  LeaveCriticalSection(Tunnel.FLock);
  Result := Length;
end;

function TunnelReceive(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Tunnel: TTlsTunnel;
  Available: Integer;
begin
  Tunnel := TTlsTunnel(Context);
  while True do
  begin
    EnterCriticalSection(Tunnel.FLock);
    if Tunnel.FQuitting then
    begin
      LeaveCriticalSection(Tunnel.FLock);
      Exit(TlsErrorConnectionClosed);
    end;
    Available := System.Length(Tunnel.FInbound) - Tunnel.FInboundPosition;
    if Available > 0 then
    begin
      if PtrUInt(Available) > Length then
        Available := Length;
      Move(Tunnel.FInbound[Tunnel.FInboundPosition], Buffer^, Available);
      Inc(Tunnel.FInboundPosition, Available);
      LeaveCriticalSection(Tunnel.FLock);
      Exit(Available);
    end;
    { Records are opened on the caller's thread only when whole: never
      wait there. }
    if Tunnel.FOnCallerThread then
    begin
      LeaveCriticalSection(Tunnel.FLock);
      Exit(TlsErrorConnectionClosed);
    end;
    { The flight is complete: the caller takes it, and the peer's answer
      comes with the next Push. }
    Tunnel.FWaitingForInput := True;
    LeaveCriticalSection(Tunnel.FLock);
    RTLEventSetEvent(Tunnel.FIdle);
    RTLEventWaitFor(Tunnel.FInputReady);
  end;
end;

function MakeTransport(Tunnel: TTlsTunnel): TTlsTransport;
begin
  Result.Context := Tunnel;
  Result.Send := @TunnelSend;
  Result.Receive := @TunnelReceive;
end;

constructor TTlsTunnel.CreateClient(constref Options: TTlsClientOptions);
var
  Client: TTlsClientOptions;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FInputReady := RTLEventCreate;
  FIdle := RTLEventCreate;
  Client := Options;
  { EAP's keys come from the TLS 1.2 exporter. }
  Client.MaximumVersion := $0303;
  Client.MinimumVersion := $0303;
  if CreateTlsClient(MakeTransport(Self), Client, FConnection) <> TlsErrorNone then
  begin
    FState := TunnelFailed;
    FError := 'the TLS client could not be made';
  end;
end;

constructor TTlsTunnel.CreateServer(constref Options: TTlsServerOptions);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FInputReady := RTLEventCreate;
  FIdle := RTLEventCreate;
  FIsServer := True;
  if CreateTlsServer(MakeTransport(Self), Options, FConnection) <> TlsErrorNone then
  begin
    FState := TunnelFailed;
    FError := 'the TLS server could not be made';
  end;
end;

destructor TTlsTunnel.Destroy;
begin
  if FThread <> nil then
  begin
    EnterCriticalSection(FLock);
    FQuitting := True;
    LeaveCriticalSection(FLock);
    RTLEventSetEvent(FInputReady);
    FThread.WaitFor;
    FThread.Free;
  end;
  if FConnection <> nil then
    FreeTlsClient(FConnection);
  RTLEventDestroy(FInputReady);
  RTLEventDestroy(FIdle);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TTlsTunnel.RunHandshake;
var
  Result_: LongInt;
begin
  if FIsServer then
    Result_ := TlsServerHandshake(FConnection)
  else
    Result_ := TlsHandshake(FConnection);
  EnterCriticalSection(FLock);
  if Result_ = TlsErrorNone then
    FState := TunnelOpen
  else
  begin
    FState := TunnelFailed;
    FError := TlsErrorDescription(FConnection, Result_);
  end;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FIdle);
end;

procedure TTlsTunnel.AppendInbound(const Data: TBytes);
var
  Position: Integer;
begin
  EnterCriticalSection(FLock);
  if FInboundPosition >= System.Length(FInbound) then
  begin
    FInbound := nil;
    FInboundPosition := 0;
  end;
  Position := System.Length(FInbound);
  SetLength(FInbound, Position + System.Length(Data));
  if System.Length(Data) > 0 then
    Move(Data[0], FInbound[Position], System.Length(Data));
  LeaveCriticalSection(FLock);
end;

function TTlsTunnel.TakeOutbound: TBytes;
begin
  EnterCriticalSection(FLock);
  Result := FOutbound;
  FOutbound := nil;
  LeaveCriticalSection(FLock);
end;

function TTlsTunnel.Push(const Data: TBytes): TBytes;
begin
  Result := nil;
  if FState in [TunnelFailed, TunnelOpen] then
    Exit;
  AppendInbound(Data);
  if FState = TunnelNew then
  begin
    FState := TunnelHandshaking;
    FThread := THandshakeThread.Create(Self);
  end
  else
  begin
    EnterCriticalSection(FLock);
    FWaitingForInput := False;
    LeaveCriticalSection(FLock);
    RTLEventSetEvent(FInputReady);
  end;
  { Until the thread needs the peer again or the handshake ended. }
  RTLEventWaitFor(FIdle);
  Result := TakeOutbound;
end;

function TTlsTunnel.Encrypt(const Plain: TBytes): TBytes;
begin
  Result := nil;
  if FState <> TunnelOpen then
    Exit;
  if System.Length(Plain) > 0 then
    TlsWrite(FConnection, @Plain[0], System.Length(Plain));
  Result := TakeOutbound;
end;

function TTlsTunnel.Decrypt(const Records: TBytes): TBytes;
var
  Buffer: array[0..4095] of Byte;
  Count: Int64;
  Position: Integer;
begin
  Result := nil;
  if FState <> TunnelOpen then
    Exit;
  AppendInbound(Records);
  FOnCallerThread := True;
  try
    while (FInboundPosition < System.Length(FInbound)) or (FConnection^.PlainStart < FConnection^.PlainEnd) do
    begin
      Count := TlsRead(FConnection, @Buffer[0], SizeOf(Buffer));
      if Count <= 0 then
        Break;
      Position := System.Length(Result);
      SetLength(Result, Position + Count);
      Move(Buffer[0], Result[Position], Count);
    end;
  finally
    FOnCallerThread := False;
  end;
end;

function TTlsTunnel.ExportKeys(const Label_: string; Length: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Length);
  if not TlsExportKeyingMaterial(FConnection, Label_, nil, 0, False, @Result[0], Length) then
    Result := nil;
end;

end.
