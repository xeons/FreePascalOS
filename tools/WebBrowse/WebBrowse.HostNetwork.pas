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
  libhttp on the Linux host: a connector that looks names up with the C
  library (getaddrinfo: IPv6 and IPv4, /etc/hosts), connects over TCP
  within the timeout, and for https runs libtls over the socket with the
  host's roots (/etc/ssl/certs/ca-certificates.crt) and session
  resumption, offering "h2" when HTTP/2 is allowed. Reads wait at most
  the timeout (poll); Shutdown wakes a blocked read.

  The host counterpart of Http.SocketConnector and
  Http.SocketTransports, for tools/WebBrowse.

  Two host-only settings exist for a local test server (wpt serve,
  tools/WptRun), never in the system's build: names mapped to an
  address without a lookup (web-platform.test and its subdomains are
  127.0.0.1, with no change to /etc/hosts), and extra certificate
  authorities trusted beside the host's roots (WPT's test CA).
}
unit WebBrowse.HostNetwork;

{$mode objfpc}
{$H+}

interface

uses
  Http.Client,
  Http.Connectors,
  Http.Observers,
  Http.Results,
  Http.Transports,
  Url.Records;

type
  THostConnector = class(THttpConnector)
  public
    function Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings; Observer: THttpClientObserver;
      out Transport: THttpTransport): THttpResult; override;
  end;

{ DOMAIN and every name under it connect to ADDRESS (a numeric IPv4 or
  IPv6 address) without a lookup. }
procedure MapHostToAddress(const Domain, Address: string);
{ The PEM certificates in FileName are trusted as roots too. }
procedure TrustCertificateFile(const FileName: string);

{ Unix seconds now (the client's clock). }
function HostUnixTime: Int64;
function CreateHostClient(constref Settings: THttpClientSettings): THttpClient;

implementation

uses
  SysUtils,
  Classes,
  DateUtils,
  BaseUnix,
  Unix,
  Sockets,
  cnetdb,
  Http.ConnectionRace,
  Tls.Client,
  Tls.Connections,
  Tls.Errors,
  Tls.SystemTrust,
  Tls.Transport,
  Tls.TrustStore;

type
  THostSocketContext = record
    Handle: LongInt;
    TimeoutMilliseconds: Int64;
  end;
  PHostSocketContext = ^THostSocketContext;

  THostSocketTransport = class(THttpTransport)
  private
    FContext: THostSocketContext;
    FConnection: PTlsConnection;
  public
    constructor Create(Handle: LongInt; Timeout: Int64);
    destructor Destroy; override;
    function StartTls(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver): THttpResult;
    function Read(Buffer: Pointer; Count: PtrUInt): Int64; override;
    function Write(Buffer: Pointer; Count: PtrUInt): Boolean; override;
    procedure Shutdown; override;
    procedure Close; override;
  end;

  THostMapping = record
    Domain: string;
    Address: string;
  end;

var
  TrustLock: TRTLCriticalSection;
  SharedTrustStore: PTlsTrustStore = nil;
  TrustLoaded: Boolean = False;
  ExtraTrustFiles: array of string;
  HostMappings: array of THostMapping;

procedure MapHostToAddress(const Domain, Address: string);
begin
  SetLength(HostMappings, Length(HostMappings) + 1);
  HostMappings[High(HostMappings)].Domain := LowerCase(Domain);
  HostMappings[High(HostMappings)].Address := Address;
end;

procedure TrustCertificateFile(const FileName: string);
begin
  SetLength(ExtraTrustFiles, Length(ExtraTrustFiles) + 1);
  ExtraTrustFiles[High(ExtraTrustFiles)] := FileName;
end;

{ The address a mapped name connects to, or the name itself. }
function MappedHost(const Host: string): string;
var
  Index: Integer;
  Name, Domain: string;
begin
  Name := LowerCase(Host);
  for Index := 0 to High(HostMappings) do
  begin
    Domain := HostMappings[Index].Domain;
    if (Name = Domain) or ((Length(Name) > Length(Domain)) and
      (Copy(Name, Length(Name) - Length(Domain), MaxInt) = '.' + Domain)) then
      Exit(HostMappings[Index].Address);
  end;
  Result := Host;
end;

procedure LoadExtraTrust;
var
  Index: Integer;
  Lines: TStringList;
begin
  for Index := 0 to High(ExtraTrustFiles) do
  begin
    if SharedTrustStore = nil then
      SharedTrustStore := CreateTrustStore;
    Lines := TStringList.Create;
    try
      try
        Lines.LoadFromFile(ExtraTrustFiles[Index]);
        if AddPemCertificates(SharedTrustStore, Lines.Text) <= 0 then
          WriteLn(StdErr, 'no certificates in ', ExtraTrustFiles[Index]);
      except
        on Error: Exception do
          WriteLn(StdErr, 'cannot read ', ExtraTrustFiles[Index], ': ', Error.Message);
      end;
    finally
      Lines.Free;
    end;
  end;
end;

function HostUnixTime: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

function CreateHostClient(constref Settings: THttpClientSettings): THttpClient;
begin
  Result := THttpClient.Create(Settings, THostConnector.Create, True);
  Result.Clock := @HostUnixTime;
end;

function HostTrustStore: PTlsTrustStore;
begin
  EnterCriticalSection(TrustLock);
  try
    if not TrustLoaded then
    begin
      TrustLoaded := True;
      if LoadSystemTrustStore(SharedTrustStore) <> TlsErrorNone then
        SharedTrustStore := nil;
      LoadExtraTrust;
    end;
    Result := SharedTrustStore;
  finally
    LeaveCriticalSection(TrustLock);
  end;
end;

{ Waits until the socket can be read (Events POLLIN) or written; False on
  a timeout or failure. }
function WaitForHostSocket(Handle: LongInt; Events: SmallInt; TimeoutMilliseconds: Int64): Boolean;
var
  Poll: TPollFd;
  Timeout: LongInt;
  Status: LongInt;
begin
  Poll.fd := Handle;
  Poll.events := Events;
  Poll.revents := 0;
  if TimeoutMilliseconds <= 0 then
    Timeout := -1
  else
    Timeout := LongInt(TimeoutMilliseconds);
  repeat
    Status := fpPoll(@Poll, 1, Timeout);
  until (Status >= 0) or (fpgeterrno <> ESysEINTR);
  Result := Status > 0;
end;

function SendOnHostSocket(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Done: PtrUInt;
  Sent: ssize_t;
begin
  Done := 0;
  while Done < Length do
  begin
    Sent := fpSend(PHostSocketContext(Context)^.Handle, Buffer + Done, Length - Done, MSG_NOSIGNAL);
    if Sent <= 0 then
    begin
      if (Sent < 0) and (fpgeterrno = ESysEINTR) then
        Continue;
      Exit(TlsErrorTransportFailed);
    end;
    Done := Done + PtrUInt(Sent);
  end;
  Result := Length;
end;

function ReceiveOnHostSocket(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Received: ssize_t;
begin
  if not WaitForHostSocket(PHostSocketContext(Context)^.Handle, POLLIN, PHostSocketContext(Context)^.TimeoutMilliseconds) then
    Exit(TlsErrorTimedOut);
  repeat
    Received := fpRecv(PHostSocketContext(Context)^.Handle, Buffer, Length, 0);
  until (Received >= 0) or (fpgeterrno <> ESysEINTR);
  if Received < 0 then
    Exit(TlsErrorTransportFailed);
  Result := Received;
end;

constructor THostSocketTransport.Create(Handle: LongInt; Timeout: Int64);
begin
  inherited Create;
  FContext.Handle := Handle;
  FContext.TimeoutMilliseconds := Timeout;
  FTimeoutMilliseconds := Timeout;
end;

destructor THostSocketTransport.Destroy;
begin
  Close;
  inherited Destroy;
end;

function THostSocketTransport.StartTls(const ServerName: string; Port: Word; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver): THttpResult;
var
  Transport: TTlsTransport;
  Options: TTlsClientOptions;
  Error, Ignored: LongInt;
begin
  Transport.Context := @FContext;
  Transport.Send := @SendOnHostSocket;
  Transport.Receive := @ReceiveOnHostSocket;
  Options := Default(TTlsClientOptions);
  Options.ServerName := ServerName;
  Options.TrustStore := HostTrustStore;
  Options.VerifyCertificates := Settings.VerifyCertificates and (Options.TrustStore <> nil);
  Options.VerificationTime := HostUnixTime;
  if Settings.AllowHttp2 then
    Options.ApplicationProtocol := 'h2,http/1.1'
  else
    Options.ApplicationProtocol := 'http/1.1';
  Options.CipherSuites := Settings.CipherSuites;
  Options.SessionCacheKey := LowerCase(ServerName) + ':' + IntToStr(Port);
  Error := CreateTlsClient(Transport, Options, FConnection);
  if Error = TlsErrorNone then
    Error := TlsHandshake(FConnection);
  if Error <> TlsErrorNone then
  begin
    if TlsErrorIsCertificateError(Error) then
      Exit(HttpFailure(HttpCertificateFailed, TlsErrorDescription(FConnection, Error), Error));
    if Error = TlsErrorTimedOut then
      Exit(HttpFailure(HttpTimedOut, TlsErrorDescription(FConnection, Error), Error));
    Exit(HttpFailure(HttpTlsFailed, TlsErrorDescription(FConnection, Error), Error));
  end;
  Ignored := TlsIgnoredCertificateError(FConnection);
  if (Ignored <> TlsErrorNone) and (Observer <> nil) then
    Observer.CertificateNotVerified(ServerName, TlsErrorDescription(FConnection, Ignored));
  FNegotiatedProtocol := TlsSelectedProtocol(FConnection);
  Result := HttpOk;
end;

function THostSocketTransport.Read(Buffer: Pointer; Count: PtrUInt): Int64;
begin
  if FContext.Handle < 0 then
    Exit(0);
  FContext.TimeoutMilliseconds := FTimeoutMilliseconds;
  if FConnection <> nil then
  begin
    Result := TlsRead(FConnection, Buffer, Count);
    if Result < 0 then
    begin
      if Result = TlsErrorTimedOut then
        SetFailure(TransportFailureTimeout, LongInt(Result), 'Connection timed out')
      else
        SetFailure(TransportFailureTls, LongInt(Result), TlsErrorDescription(FConnection, LongInt(Result)));
      Result := -1;
    end;
    Exit;
  end;
  Result := ReceiveOnHostSocket(@FContext, Buffer, Count);
  if Result < 0 then
  begin
    if Result = TlsErrorTimedOut then
      SetFailure(TransportFailureTimeout, LongInt(Result), 'Connection timed out')
    else
      SetFailure(TransportFailureTransfer, fpgeterrno, 'receive failed');
    Result := -1;
  end;
end;

function THostSocketTransport.Write(Buffer: Pointer; Count: PtrUInt): Boolean;
begin
  if FContext.Handle < 0 then
  begin
    SetFailure(TransportFailureClosed, 0, 'the connection is closed');
    Exit(False);
  end;
  if FConnection <> nil then
    Result := TlsWrite(FConnection, Buffer, Count) = Int64(Count)
  else
    Result := SendOnHostSocket(@FContext, Buffer, Count) = Int64(Count);
  if not Result then
    SetFailure(TransportFailureTransfer, 0, 'send failed');
end;

procedure THostSocketTransport.Shutdown;
begin
  if FContext.Handle >= 0 then
    fpShutdown(FContext.Handle, 2);
end;

procedure THostSocketTransport.Close;
begin
  if FConnection <> nil then
  begin
    FContext.TimeoutMilliseconds := 1000;
    TlsClose(FConnection);
    FreeTlsClient(FConnection);
  end;
  if FContext.Handle >= 0 then
    CloseSocket(FContext.Handle);
  FContext.Handle := -1;
end;

function AddressText(Info: PAddrInfo): string;
begin
  if Info^.ai_family = AF_INET6 then
    Result := NetAddrToStr6(PInetSockAddr6(Info^.ai_addr)^.sin6_addr)
  else
    Result := NetAddrToStr(PInetSockAddr(Info^.ai_addr)^.sin_addr);
end;

{ The host's sockets under Http.ConnectionRace, as Http.SocketAttempts
  does it on FreePascalOS. }
type
  THostConnectRace = class(TConnectionRaceDriver)
  public
    Infos: array of PAddrInfo;
    Order: TAddressOrder;
    Handles: array of LongInt;
    Host: string;
    Port: Word;
    Observer: THttpClientObserver;
    function StartAttempt(Index: Integer): Boolean; override;
    function PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState; override;
    procedure AbandonAttempt(Index: Integer); override;
    function NowMilliseconds: Int64; override;
  end;

function THostConnectRace.StartAttempt(Index: Integer): Boolean;
var
  Info: PAddrInfo;
  Handle: LongInt;
begin
  Info := Infos[Order[Index]];
  if Observer <> nil then
    Observer.Connecting(Host, AddressText(Info), Port);
  Handle := fpSocket(Info^.ai_family, SOCK_STREAM, 0);
  Handles[Index] := Handle;
  Result := False;
  if Handle >= 0 then
  begin
    fpFcntl(Handle, F_SETFL, fpFcntl(Handle, F_GETFL) or O_NONBLOCK);
    Result := (fpConnect(Handle, Info^.ai_addr, Info^.ai_addrlen) = 0) or (fpgeterrno = ESysEINPROGRESS);
  end;
  if not Result then
  begin
    AbandonAttempt(Index);
    if Observer <> nil then
      Observer.ConnectFailed('cannot connect');
  end;
end;

function THostConnectRace.PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState;
var
  Poll: TPollFd;
  Timeout, Status, Pending: LongInt;
  Size: TSockLen;
begin
  Poll.fd := Handles[Index];
  Poll.events := POLLOUT;
  Poll.revents := 0;
  if WaitMilliseconds > High(LongInt) then
    Timeout := -1
  else
    Timeout := LongInt(WaitMilliseconds);
  repeat
    Status := fpPoll(@Poll, 1, Timeout);
  until (Status >= 0) or (fpgeterrno <> ESysEINTR);
  if Status = 0 then
    Exit(AttemptPending);
  Pending := 0;
  Size := SizeOf(Pending);
  if (Status > 0) and (fpGetSockOpt(Handles[Index], SOL_SOCKET, SO_ERROR, @Pending, @Size) = 0) and
     (Pending = 0) then
    Exit(AttemptConnected);
  AbandonAttempt(Index);
  if Observer <> nil then
    Observer.ConnectFailed('cannot connect');
  Result := AttemptFailed;
end;

procedure THostConnectRace.AbandonAttempt(Index: Integer);
begin
  if Handles[Index] >= 0 then
    CloseSocket(Handles[Index]);
  Handles[Index] := -1;
end;

function THostConnectRace.NowMilliseconds: Int64;
begin
  Result := Int64(GetTickCount64);
end;


function THostConnector.Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Host: string;
  Port: Word;
  Hints: TAddrInfo;
  List, Info: PAddrInfo;
  Status: LongInt;
  Handle: LongInt;
  Texts: array of string;
  Secure: THostSocketTransport;
  Race: THostConnectRace;
  Families: TAddressFamilyList;
  Outcome: TConnectionRaceOutcome;
  Winner: Integer;
begin
  Transport := nil;
  Host := HostNameOf(Url);
  Port := UrlEffectivePort(Url);
  Hints := Default(TAddrInfo);
  Hints.ai_family := AF_UNSPEC;
  Hints.ai_socktype := SOCK_STREAM;
  List := nil;
  if Observer <> nil then
    Observer.LookingUp(Host);
  Status := getaddrinfo(PChar(MappedHost(Host)), PChar(IntToStr(Port)), @Hints, @List);
  if (Status <> 0) or (List = nil) then
  begin
    if Observer <> nil then
      Observer.LookUpFailed(Host, gai_strerror(Status));
    Exit(HttpFailure(HttpLookupFailed, 'unable to resolve host address ' + Host));
  end;
  try
    Texts := nil;
    Info := List;
    while Info <> nil do
    begin
      SetLength(Texts, Length(Texts) + 1);
      Texts[High(Texts)] := AddressText(Info);
      Info := Info^.ai_next;
    end;
    if Observer <> nil then
      Observer.LookedUp(Host, Texts);
    Race := THostConnectRace.Create;
    try
      Race.Host := Host;
      Race.Port := Port;
      Race.Observer := Observer;
      Families := nil;
      Info := List;
      while Info <> nil do
      begin
        SetLength(Race.Infos, Length(Race.Infos) + 1);
        Race.Infos[High(Race.Infos)] := Info;
        SetLength(Families, Length(Families) + 1);
        Families[High(Families)] := Info^.ai_family;
        Info := Info^.ai_next;
      end;
      Race.Order := InterleaveAddressFamilies(Families);
      SetLength(Race.Handles, Length(Race.Infos));
      Outcome := RaceConnections(Race, Length(Race.Infos), Settings.TimeoutMilliseconds,
        DefaultAttemptDelayMilliseconds, Winner);
      Handle := -1;
      if Outcome = RaceConnected then
      begin
        Handle := Race.Handles[Winner];
        fpFcntl(Handle, F_SETFL, fpFcntl(Handle, F_GETFL) and not O_NONBLOCK);
      end;
    finally
      Race.Free;
    end;
  finally
    freeaddrinfo(List);
  end;
  if Outcome = RaceTimedOut then
    Exit(HttpFailure(HttpTimedOut, 'connecting to ' + Host + ' timed out'));
  if Handle < 0 then
    Exit(HttpFailure(HttpConnectFailed, 'cannot connect to ' + Host));
  if Observer <> nil then
    Observer.Connected;
  Secure := THostSocketTransport.Create(Handle, Settings.TimeoutMilliseconds);
  if Url.Scheme = 'https' then
  begin
    Result := Secure.StartTls(Host, Port, Settings, Observer);
    if not HttpSucceeded(Result) then
    begin
      Secure.Free;
      Exit;
    end;
  end;
  Transport := Secure;
  Result := HttpOk;
end;

initialization
  InitCriticalSection(TrustLock);
finalization
  DoneCriticalSection(TrustLock);
end.
