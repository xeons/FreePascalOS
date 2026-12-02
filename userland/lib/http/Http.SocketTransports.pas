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
  A transport over a connected TCP socket, with TLS for https (libtls's
  TTlsSocketSession: the system's roots or a trust file, ALPN "h2" and
  "http/1.1" or "http/1.1" alone, the session ticket cache keyed by
  host and port). Reads wait at most the timeout (the socket's wait,
  or libtls's), Shutdown ends the socket so a blocked read returns.

  THttpLayeredTlsTransport runs TLS over another transport: to an
  https:// origin through a tunnel of an https:// proxy, so TLS inside
  the proxy's TLS.

  FreePascalOS only (sockets and TLS sessions).
}
unit Http.SocketTransports;

{$mode objfpc}
{$H+}

interface

uses
  Tls.Sessions,
  Http.Observers,
  Http.Results,
  Http.Transports;

type
  THttpSocketTransport = class(THttpTransport)
  private
    FSocket: Int64;
    FSession: TTlsSocketSession;
  public
    { Takes over a connected socket. }
    constructor Create(Socket: Int64; Timeout: Int64);
    destructor Destroy; override;
    { TLS over the socket. A certificate failure is HttpCertificateFailed. }
    function StartTls(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver): THttpResult;
    function Read(Buffer: Pointer; Count: PtrUInt): Int64; override;
    function Write(Buffer: Pointer; Count: PtrUInt): Boolean; override;
    procedure Shutdown; override;
    procedure Close; override;
    { TLS runs on it. }
    function IsSecure: Boolean;
  end;

  THttpLayeredTlsTransport = class(THttpTransport)
  private
    FInner: THttpTransport;
    FSession: TTlsSocketSession;
  public
    { Takes over the inner transport. }
    constructor Create(Inner: THttpTransport);
    destructor Destroy; override;
    function StartTls(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver): THttpResult;
    function Read(Buffer: Pointer; Count: PtrUInt): Int64; override;
    function Write(Buffer: Pointer; Count: PtrUInt): Boolean; override;
    procedure Shutdown; override;
    procedure Close; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Sockets,
  Tls.Errors,
  Tls.Certificates,
  Tls.CertificateSummaries,
  Tls.Connections,
  Tls.Transport,
  Http.ConnectionSecurity;

function TlsVersionName(Version: Word): string;
begin
  case Version of
    $0304: Result := 'TLS 1.3';
    $0303: Result := 'TLS 1.2';
    $0302: Result := 'TLS 1.1';
    $0301: Result := 'TLS 1.0';
  else
    Result := 'TLS';
  end;
end;

{ What the handshake that just succeeded was (Http.ConnectionSecurity). }
procedure NoteConnectionSecurity(Session: TTlsSocketSession; const ServerName: string; Port: Word);
var
  Info: THttpConnectionSecurity;
  Connection: PTlsConnection;
  Index, Count: Integer;
  IssuerSent: Boolean;
begin
  Connection := Session.Connection;
  if Connection = nil then
    Exit;
  Info := Default(THttpConnectionSecurity);
  Info.Secure := True;
  Info.Host := ServerName;
  Info.Port := Port;
  Info.Protocol := TlsVersionName(Connection^.Version);
  if Session.Client <> nil then
    Info.Cipher := Session.Client.CipherSuiteName;
  Count := Length(Connection^.ServerCertificates);
  IssuerSent := Connection^.ServerIssuer = nil;
  SetLength(Info.Chain, Count);
  for Index := 0 to Count - 1 do
  begin
    Info.Chain[Index] := SummarizeCertificate(Connection^.ServerCertificates[Index]^);
    if Connection^.ServerCertificates[Index] = Connection^.ServerIssuer then
      IssuerSent := True;
  end;
  if not IssuerSent then
  begin
    SetLength(Info.Chain, Count + 1);
    Info.Chain[Count] := SummarizeCertificate(Connection^.ServerIssuer^);
  end;
  RecordConnectionSecurity(Info);
end;

const
  TimeoutText = 'Connection timed out';

{ A session set up as the settings say, not opened yet. }
function NewSession(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
  TimeoutMilliseconds: Int64): TTlsSocketSession;
begin
  Result := TTlsSocketSession.Create;
  Result.ServerName := ServerName;
  Result.Port := Port;
  Result.VerifyCertificates := Settings.VerifyCertificates;
  if Settings.HasTrustFile then
    Result.TrustFile := Settings.TrustFile;
  Result.TimeoutMilliseconds := TimeoutMilliseconds;
  if Settings.AllowHttp2 then
    Result.ApplicationProtocol := 'h2,http/1.1'
  else
    Result.ApplicationProtocol := 'http/1.1';
  Result.CipherSuites := Settings.CipherSuites;
end;

{ What the handshake's Error means; after a success the protocol ALPN
  chose and the connection noted (Http.ConnectionSecurity). }
function HandshakeOutcome(Session: TTlsSocketSession; Error: LongInt; const ServerName: string; Port: Word;
  Observer: THttpClientObserver; out NegotiatedProtocol: string): THttpResult;
var
  Ignored: LongInt;
begin
  NegotiatedProtocol := '';
  if Error <> TlsErrorNone then
  begin
    if TlsErrorIsCertificateError(Error) then
      Exit(HttpFailure(HttpCertificateFailed, Session.DescribeError(Error), Error));
    if Error = TlsErrorTimedOut then
      Exit(HttpFailure(HttpTimedOut, Session.DescribeError(Error), Error));
    Exit(HttpFailure(HttpTlsFailed, Session.DescribeError(Error), Error));
  end;
  Ignored := Session.IgnoredCertificateError;
  if (Ignored <> TlsErrorNone) and (Observer <> nil) then
    Observer.CertificateNotVerified(ServerName, Session.DescribeError(Ignored));
  if Session.Client <> nil then
    NegotiatedProtocol := Session.Client.SelectedProtocol;
  NoteConnectionSecurity(Session, ServerName, Port);
  Result := HttpOk;
end;

{ A session read whose failure is a transport's. }
function SessionRead(Session: TTlsSocketSession; Buffer: Pointer; Count: PtrUInt;
  out Failure: THttpTransportFailure; out FailureText: string): Int64;
begin
  Failure := TransportFailureNone;
  FailureText := '';
  Result := Session.Read(Buffer, Count);
  if Result < 0 then
  begin
    if Result = TlsErrorTimedOut then
    begin
      Failure := TransportFailureTimeout;
      FailureText := TimeoutText;
    end
    else
    begin
      Failure := TransportFailureTls;
      FailureText := Session.DescribeError(LongInt(Result));
    end;
  end;
end;

constructor THttpSocketTransport.Create(Socket: Int64; Timeout: Int64);
begin
  inherited Create;
  FSocket := Socket;
  FTimeoutMilliseconds := Timeout;
end;

destructor THttpSocketTransport.Destroy;
begin
  Close;
  inherited Destroy;
end;

function THttpSocketTransport.StartTls(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver): THttpResult;
begin
  FSession := NewSession(ServerName, Port, Settings, FTimeoutMilliseconds);
  Result := HandshakeOutcome(FSession, FSession.Open(FSocket), ServerName, Port, Observer, FNegotiatedProtocol);
end;

function THttpSocketTransport.IsSecure: Boolean;
begin
  Result := FSession <> nil;
end;

function THttpSocketTransport.Read(Buffer: Pointer; Count: PtrUInt): Int64;
var
  Waited: Int64;
  ReadFailure: THttpTransportFailure;
  FailureText: string;
begin
  if FSocket < 0 then
    Exit(0);
  if FSession <> nil then
  begin
    Result := SessionRead(FSession, Buffer, Count, ReadFailure, FailureText);
    if Result < 0 then
    begin
      SetFailure(ReadFailure, LongInt(Result), FailureText);
      Result := -1;
    end;
    Exit;
  end;
  if FTimeoutMilliseconds > 0 then
  begin
    Waited := WaitForSocket(FSocket, SocketReadable, FTimeoutMilliseconds);
    if Waited < 0 then
    begin
      if ErrorCodeOf(Waited) = ErrorTimedOut then
        SetFailure(TransportFailureTimeout, ErrorTimedOut, TimeoutText)
      else
        SetFailure(TransportFailureTransfer, ErrorCodeOf(Waited), ErrorMessage(ErrorCodeOf(Waited)));
      Exit(-1);
    end;
  end;
  Result := ReceiveOnSocket(FSocket, Buffer, Count, 0);
  if Result < 0 then
  begin
    SetFailure(TransportFailureTransfer, ErrorCodeOf(Result), ErrorMessage(ErrorCodeOf(Result)));
    Result := -1;
  end;
end;

function THttpSocketTransport.Write(Buffer: Pointer; Count: PtrUInt): Boolean;
var
  Error: LongInt;
begin
  if FSocket < 0 then
  begin
    SetFailure(TransportFailureClosed, ErrorBadHandle, 'the connection is closed');
    Exit(False);
  end;
  if FSession <> nil then
  begin
    Result := FSession.Write(Buffer, Count) = Int64(Count);
    if not Result then
      SetFailure(TransportFailureTls, TlsErrorTransportFailed, 'the TLS connection failed');
    Exit;
  end;
  Error := SendAll(FSocket, Buffer, Count);
  Result := Error = ErrorNone;
  if not Result then
    SetFailure(TransportFailureTransfer, Error, ErrorMessage(Error));
end;

procedure THttpSocketTransport.Shutdown;
begin
  if FSocket >= 0 then
    ShutdownSocket(FSocket, SocketShutdownBoth);
end;

procedure THttpSocketTransport.Close;
begin
  if FSession <> nil then
  begin
    FSession.Close;
    FreeAndNil(FSession);
  end;
  if FSocket >= 0 then
    CloseSocket(FSocket);
  FSocket := -1;
end;

{ THttpLayeredTlsTransport }

function SendThroughInner(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
begin
  if THttpTransport(Context).Write(Buffer, Length) then
    Result := Length
  else
    Result := TlsErrorTransportFailed;
end;

function ReceiveThroughInner(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Inner: THttpTransport;
begin
  Inner := THttpTransport(Context);
  Result := Inner.Read(Buffer, Length);
  if Result < 0 then
  begin
    if Inner.Failure = TransportFailureTimeout then
      Result := TlsErrorTimedOut
    else
      Result := TlsErrorTransportFailed;
  end;
end;

constructor THttpLayeredTlsTransport.Create(Inner: THttpTransport);
begin
  inherited Create;
  FInner := Inner;
  FTimeoutMilliseconds := Inner.TimeoutMilliseconds;
end;

destructor THttpLayeredTlsTransport.Destroy;
begin
  Close;
  FInner.Free;
  inherited Destroy;
end;

function THttpLayeredTlsTransport.StartTls(const ServerName: string; Port: Word;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver): THttpResult;
var
  Through: TTlsTransport;
begin
  Through.Context := FInner;
  Through.Send := @SendThroughInner;
  Through.Receive := @ReceiveThroughInner;
  FSession := NewSession(ServerName, Port, Settings, FTimeoutMilliseconds);
  Result := HandshakeOutcome(FSession, FSession.OpenOver(Through), ServerName, Port, Observer, FNegotiatedProtocol);
end;

function THttpLayeredTlsTransport.Read(Buffer: Pointer; Count: PtrUInt): Int64;
var
  ReadFailure: THttpTransportFailure;
  FailureText: string;
begin
  if FSession = nil then
    Exit(0);
  Result := SessionRead(FSession, Buffer, Count, ReadFailure, FailureText);
  if Result < 0 then
  begin
    SetFailure(ReadFailure, LongInt(Result), FailureText);
    Result := -1;
  end;
end;

function THttpLayeredTlsTransport.Write(Buffer: Pointer; Count: PtrUInt): Boolean;
begin
  Result := (FSession <> nil) and (FSession.Write(Buffer, Count) = Int64(Count));
  if not Result then
    SetFailure(TransportFailureTls, TlsErrorTransportFailed, 'the TLS connection failed');
end;

procedure THttpLayeredTlsTransport.Shutdown;
begin
  FInner.Shutdown;
end;

procedure THttpLayeredTlsTransport.Close;
begin
  if FSession <> nil then
  begin
    FSession.Close;
    FreeAndNil(FSession);
  end;
  FInner.Close;
end;

end.
