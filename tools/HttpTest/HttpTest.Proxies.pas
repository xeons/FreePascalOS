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
  Proxies: NO_PROXY matching (a table), proxy URLs and the environment
  variables read as curl reads them, then the client through the test
  proxy (HttpTest.ProxyServer) over pipes - http:// forwarded with the
  absolute-form target, https:// through CONNECT (TLS stood in for: the
  connector notes the name TLS would check), HTTP/2 in the tunnel,
  pooling per proxy, Basic credentials, 407, a refused CONNECT, Alt-Svc
  ignored, and NO_PROXY and turned-off proxies going direct.
}
unit HttpTest.Proxies;

{$mode objfpc}
{$H+}

interface

procedure TestProxies;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  HttpTest.Http1Server,
  HttpTest.Pipes,
  HttpTest.ProxyServer,
  Http.BodySinks,
  Http.Client,
  Http.Connectors,
  Http.Digest,
  Http.Messages,
  Http.Observers,
  Http.Proxies,
  Http.ProxyBypass,
  Http.ProxyTunnels,
  Http.Results,
  Http.Routes,
  Http.Transports,
  Url.Parser,
  Url.Records;

type
  { What TLS to the origin would run over: the tunnel itself, with the
    protocol ALPN would have chosen. }
  TTunnelTlsStandIn = class(THttpTransport)
  private
    FInner: THttpTransport;
  public
    constructor Create(Inner: THttpTransport; const Protocol: string);
    destructor Destroy; override;
    function Read(Buffer: Pointer; Count: PtrUInt): Int64; override;
    function Write(Buffer: Pointer; Count: PtrUInt): Boolean; override;
    procedure Shutdown; override;
    procedure Close; override;
  end;

  TProxyTestConnector = class(THttpConnector)
  private
    FLock: TRTLCriticalSection;
    FPairs: TList;
    FThreads: TList;
    FProxies: TList;
    FDirectConnects: Integer;
    FTlsNames: TStringList;
    FProxyKeys: TStringList;
    procedure Keep(Pair: TPipePair; Thread: TThread);
  public
    { The credentials the proxy wants ('' none). }
    RequiredAuthorization: string;
    constructor Create;
    destructor Destroy; override;
    function Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings; Observer: THttpClientObserver;
      out Transport: THttpTransport): THttpResult; override;
    function SupportsProxies: Boolean; override;
    function ConnectToProxy(constref Proxy: THttpProxy; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult; override;
    function SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult; override;
    function ProxyConnects: Integer;
    { The proxy server of the Index-th proxy connection. }
    function Proxy(Index: Integer): TProxyTestServer;
    property DirectConnects: Integer read FDirectConnects;
    { The names TLS to origins would have checked, in order. }
    property TlsNames: TStringList read FTlsNames;
    property ProxyKeys: TStringList read FProxyKeys;
  end;

{ TTunnelTlsStandIn }

constructor TTunnelTlsStandIn.Create(Inner: THttpTransport; const Protocol: string);
begin
  inherited Create;
  FInner := Inner;
  FNegotiatedProtocol := Protocol;
  FTimeoutMilliseconds := Inner.TimeoutMilliseconds;
end;

destructor TTunnelTlsStandIn.Destroy;
begin
  FInner.Free;
  inherited Destroy;
end;

function TTunnelTlsStandIn.Read(Buffer: Pointer; Count: PtrUInt): Int64;
begin
  Result := FInner.Read(Buffer, Count);
  if Result < 0 then
    SetFailure(FInner.Failure, FInner.ErrorCode, FInner.ErrorText);
end;

function TTunnelTlsStandIn.Write(Buffer: Pointer; Count: PtrUInt): Boolean;
begin
  Result := FInner.Write(Buffer, Count);
end;

procedure TTunnelTlsStandIn.Shutdown;
begin
  FInner.Shutdown;
end;

procedure TTunnelTlsStandIn.Close;
begin
  FInner.Close;
end;

{ TProxyTestConnector }

constructor TProxyTestConnector.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FPairs := TList.Create;
  FThreads := TList.Create;
  FProxies := TList.Create;
  FTlsNames := TStringList.Create;
  FProxyKeys := TStringList.Create;
end;

destructor TProxyTestConnector.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FThreads.Count - 1 do
  begin
    TThread(FThreads[Index]).WaitFor;
    TThread(FThreads[Index]).Free;
  end;
  for Index := 0 to FPairs.Count - 1 do
    TPipePair(FPairs[Index]).Free;
  FThreads.Free;
  FPairs.Free;
  FProxies.Free;
  FTlsNames.Free;
  FProxyKeys.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TProxyTestConnector.Keep(Pair: TPipePair; Thread: TThread);
begin
  EnterCriticalSection(FLock);
  FPairs.Add(Pair);
  FThreads.Add(Thread);
  LeaveCriticalSection(FLock);
end;

function TProxyTestConnector.Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Pair: TPipePair;
begin
  Pair := TPipePair.Create('http/1.1');
  Keep(Pair, THttp1TestServer.Create(Pair.Server));
  InterlockedIncrement(FDirectConnects);
  Transport := Pair.Client;
  Result := HttpOk;
end;

function TProxyTestConnector.SupportsProxies: Boolean;
begin
  Result := True;
end;

function TProxyTestConnector.ConnectToProxy(constref Proxy: THttpProxy; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Pair: TPipePair;
  Server: TProxyTestServer;
begin
  Pair := TPipePair.Create('');
  Server := TProxyTestServer.Create(Pair.Server, RequiredAuthorization);
  Keep(Pair, Server);
  EnterCriticalSection(FLock);
  FProxies.Add(Server);
  FProxyKeys.Add(Proxy.Key);
  LeaveCriticalSection(FLock);
  Transport := Pair.Client;
  Result := HttpOk;
end;

function TProxyTestConnector.SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Protocol: string;
begin
  EnterCriticalSection(FLock);
  FTlsNames.Add(HostNameOf(Url));
  LeaveCriticalSection(FLock);
  Protocol := 'http/1.1';
  if Settings.AllowHttp2 and (Copy(Url.Host.Name, 1, 3) = 'h2.') then
    Protocol := 'h2';
  Transport := TTunnelTlsStandIn.Create(Tunnel, Protocol);
  Result := HttpOk;
end;

function TProxyTestConnector.ProxyConnects: Integer;
begin
  EnterCriticalSection(FLock);
  Result := FProxies.Count;
  LeaveCriticalSection(FLock);
end;

function TProxyTestConnector.Proxy(Index: Integer): TProxyTestServer;
begin
  EnterCriticalSection(FLock);
  Result := TProxyTestServer(FProxies[Index]);
  LeaveCriticalSection(FLock);
end;

{ ---- tables ---- }

function UrlOf(const Text: string): TUrlRecord;
begin
  if not ParseUrl(Text, Result) then
    raise Exception.Create('bad test URL ' + Text);
end;

procedure CheckBypass(const NoProxy, UrlText: string; Expected: Boolean);
begin
  Check(ProxyBypassed(NoProxy, UrlOf(UrlText)) = Expected,
    Format('no_proxy "%s" for %s: %s', [NoProxy, UrlText, BoolToStr(Expected, 'direct', 'proxied')]));
end;

procedure TestBypassTable;
begin
  CheckBypass('', 'http://example.com/', False);
  CheckBypass('*', 'http://example.com/', True);
  CheckBypass('*', 'https://[::1]/', True);
  CheckBypass('example.com', 'http://example.com/', True);
  CheckBypass('example.com', 'http://www.example.com/', True);
  CheckBypass('example.com', 'http://notexample.com/', False);
  CheckBypass('example.com', 'http://example.com.evil.test/', False);
  CheckBypass('.example.com', 'http://example.com/', True);
  CheckBypass('.example.com', 'http://a.b.example.com/', True);
  CheckBypass('EXAMPLE.com.', 'http://www.Example.COM/', True);
  CheckBypass('example.com', 'http://example.com./', True);
  CheckBypass('foo.test, example.com', 'http://example.com/', True);
  CheckBypass('foo.test,  bar.test', 'http://example.com/', False);
  CheckBypass('foo.test example.com', 'http://example.com/', True);
  CheckBypass('localhost,127.0.0.1', 'http://127.0.0.1:8080/', True);
  CheckBypass('localhost,127.0.0.1', 'http://localhost/', True);
  CheckBypass('127.0.0.1', 'http://127.0.0.2/', False);
  CheckBypass('192.168.0.0/16', 'http://192.168.44.3/', True);
  CheckBypass('192.168.0.0/16', 'http://192.169.0.1/', False);
  CheckBypass('10.0.0.0/8', 'https://10.255.0.1/', True);
  CheckBypass('0.0.0.0/0', 'http://8.8.8.8/', True);
  CheckBypass('10.0.0.0/8', 'http://ten.test/', False);
  CheckBypass('::1', 'http://[::1]/', True);
  CheckBypass('[::1]', 'http://[::1]:8080/', True);
  CheckBypass('fe80::/10', 'http://[fe80::1:2]/', True);
  CheckBypass('fe80::/10', 'http://[fec0::1]/', False);
  CheckBypass('2001:db8::/32', 'http://[2001:db8:1::5]/', True);
  CheckBypass('::1', 'http://127.0.0.1/', False);
  CheckBypass('example.com:8080', 'http://example.com:8080/', True);
  CheckBypass('example.com:8080', 'http://example.com/', False);
  CheckBypass('example.com:443', 'https://www.example.com/', True);
  CheckBypass('[::1]:8080', 'http://[::1]:8080/', True);
  CheckBypass('[::1]:8080', 'http://[::1]:8081/', False);
  CheckBypass('127.0.0.1:80', 'http://127.0.0.1/', True);
  CheckBypass('10.0.0.0/33, example.com:x', 'http://10.0.0.1/', False);
end;

var
  FakeEnvironment: TStringList;

function FakeLookup(const Name: string): string;
begin
  Result := FakeEnvironment.Values[Name];
end;

procedure TestProxyUrls;
var
  Proxy: THttpProxy;
  Outcome: THttpResult;
  Settings: THttpProxySettings;
  Proxied: Boolean;
begin
  Outcome := ParseProxy('proxy.test:3128', Proxy);
  Check(HttpSucceeded(Outcome) and (Proxy.Url.Scheme = 'http') and (UrlEffectivePort(Proxy.Url) = 3128) and
    not Proxy.HasCredentials and (Proxy.Key = 'http://proxy.test:3128'), 'proxy: host:port is http://');
  Outcome := ParseProxy('http://proxy.test', Proxy);
  Check(HttpSucceeded(Outcome) and (UrlEffectivePort(Proxy.Url) = 1080), 'proxy: http:// without a port is 1080');
  Outcome := ParseProxy('http://proxy.test:80/', Proxy);
  Check(HttpSucceeded(Outcome) and (UrlEffectivePort(Proxy.Url) = 80), 'proxy: an explicit :80 stays');
  Outcome := ParseProxy('https://secure.test', Proxy);
  Check(HttpSucceeded(Outcome) and (Proxy.Url.Scheme = 'https') and (UrlEffectivePort(Proxy.Url) = 443),
    'proxy: https:// without a port is 443');
  Outcome := ParseProxy('http://us%3Aer:p%40ss%20w@proxy.test:8080', Proxy);
  Check(HttpSucceeded(Outcome) and Proxy.HasCredentials and (Proxy.User = 'us:er') and (Proxy.Password = 'p@ss w') and
    (Proxy.Url.Username = '') and (ProxyAuthorizationOf(Proxy) = BasicAuthorization('us:er', 'p@ss w')),
    'proxy: credentials percent-decoded and taken out of the URL');
  Outcome := ParseProxy('socks5://proxy.test:1080', Proxy);
  Check(Outcome.Code = HttpProxyFailed, 'proxy: socks5:// refused');

  FakeEnvironment := TStringList.Create;
  FakeEnvironment.CaseSensitive := True;
  try
    FakeEnvironment.Values['HTTP_PROXY'] := 'upper.test:1';
    FakeEnvironment.Values['http_proxy'] := 'lower.test:2';
    FakeEnvironment.Values['ALL_PROXY'] := 'all.test:3';
    FakeEnvironment.Values['NO_PROXY'] := 'skip.test';
    Settings := ReadEnvironmentProxySettings(@FakeLookup);
    Check((Settings.Mode = HttpProxyManual) and (Settings.HttpProxy = 'lower.test:2') and
      (Settings.HttpsProxy = 'all.test:3') and (Settings.NoProxy = 'skip.test'),
      'proxy environment: lower case first, all_proxy for the rest, NO_PROXY');
    FakeEnvironment.Values['http_proxy'] := '';
    FakeEnvironment.Values['HTTPS_PROXY'] := 'secure.test:4';
    FakeEnvironment.Values['no_proxy'] := 'lower-skip.test';
    Settings := ReadEnvironmentProxySettings(@FakeLookup);
    Check((Settings.HttpProxy = 'upper.test:1') and (Settings.HttpsProxy = 'secure.test:4') and
      (Settings.NoProxy = 'lower-skip.test'), 'proxy environment: upper case when the lower is unset, no_proxy first');
  finally
    FreeAndNil(FakeEnvironment);
  end;

  Settings := ManualProxySettings('proxy.test:3128', '', 'local.test');
  Outcome := ChooseProxy(Settings, UrlOf('http://a.test/'), Proxy, Proxied);
  Check(HttpSucceeded(Outcome) and Proxied and (Proxy.Key = 'http://proxy.test:3128'), 'proxy: chosen for http://');
  Outcome := ChooseProxy(Settings, UrlOf('https://a.test/'), Proxy, Proxied);
  Check(HttpSucceeded(Outcome) and not Proxied, 'proxy: none for https:// when only http_proxy is set');
  Outcome := ChooseProxy(Settings, UrlOf('http://www.local.test/'), Proxy, Proxied);
  Check(HttpSucceeded(Outcome) and not Proxied, 'proxy: NO_PROXY goes direct');
  Outcome := ChooseProxy(NoProxySettings, UrlOf('http://a.test/'), Proxy, Proxied);
  Check(HttpSucceeded(Outcome) and not Proxied, 'proxy: turned off');

  Check(TunnelAuthorityOf(UrlOf('https://[::1]/')) = '[::1]:443', 'proxy: CONNECT names an IPv6 host in brackets');
  Check(TunnelAuthorityOf(UrlOf('https://Example.com:8443/x')) = 'example.com:8443', 'proxy: CONNECT host:port');
  Check(AbsoluteTargetOf(UrlOf('http://u:p@h.test:8080/p?q#f')) = 'http://h.test:8080/p?q',
    'proxy: the absolute-form target without credentials or fragment');
end;

{ ---- the client through the test proxy ---- }

function MakeRequest(const Method, Text: string): THttpRequest;
begin
  if not THttpRequest.FromText(Method, Text, Result) then
    raise Exception.Create('bad test URL ' + Text);
end;

{ The content, or "FAILED: text" with the outcome. }
function FetchThrough(Client: THttpClient; const Text: string; out Outcome: THttpResult; out Status: Integer;
  out Version: Integer): string;
var
  Request: THttpRequest;
  Response: THttpResponse;
  Sink: THttpMemorySink;
begin
  Status := 0;
  Version := 0;
  Request := MakeRequest('GET', Text);
  Sink := THttpMemorySink.Create;
  try
    Outcome := Client.Fetch(Request, Sink, Response);
    if Response <> nil then
    begin
      Status := Response.Status;
      Version := Response.Version;
      Response.Free;
    end;
    if HttpSucceeded(Outcome) then
      Result := Sink.Text
    else
      Result := 'FAILED: ' + Outcome.Text;
  finally
    Sink.Free;
    Request.Free;
  end;
end;

function GetThrough(Client: THttpClient; const Text: string): string;
var
  Outcome: THttpResult;
  Status, Version: Integer;
begin
  Result := FetchThrough(Client, Text, Outcome, Status, Version);
end;

function NewProxiedClient(Connector: TProxyTestConnector; const ProxyText: string): THttpClient;
begin
  Result := THttpClient.Create(DefaultClientSettings, Connector, False);
  Result.Proxy := ManualProxySettings(ProxyText, ProxyText, 'direct.test, 127.0.0.0/8');
end;

procedure TestForwardAndTunnel;
var
  Connector: TProxyTestConnector;
  Client: THttpClient;
  Outcome: THttpResult;
  Status, Version: Integer;
  Body: string;
begin
  Connector := TProxyTestConnector.Create;
  Client := NewProxiedClient(Connector, 'http://proxy.test:3128');
  try
    Check(GetThrough(Client, 'http://plain.test/a?b=1') = 'via proxy http://plain.test/a?b=1 #1',
      'proxy: http:// forwarded with the absolute-form target');
    Check(GetThrough(Client, 'http://plain.test/next') = 'via proxy http://plain.test/next #2',
      'proxy: the connection to the proxy kept');
    Check((Connector.ProxyConnects = 1) and (Connector.Proxy(0).AuthorizationSent(0) = ''),
      'proxy: one connection, no credentials sent');
    Check(GetThrough(Client, 'https://one.test/hello') = 'hello', 'proxy: https:// through a CONNECT tunnel');
    Check((Connector.ProxyConnects = 2) and (Connector.Proxy(1).RequestLine(0) = 'CONNECT one.test:443 HTTP/1.1'),
      'proxy: CONNECT host:port HTTP/1.1');
    Check((Connector.TlsNames.Count = 1) and (Connector.TlsNames[0] = 'one.test'),
      'proxy: TLS checks the origin''s name, not the proxy''s');
    Check(GetThrough(Client, 'https://one.test/count') = '2', 'proxy: the tunnel kept for the next request');
    Check(Connector.ProxyConnects = 2, 'proxy: no new tunnel for a kept one');
    Body := FetchThrough(Client, 'https://h2.test/hello', Outcome, Status, Version);
    Check((Body = 'hello') and (Version = 20), 'proxy: HTTP/2 inside the tunnel');
    GetThrough(Client, 'https://one.test/alt-svc');
    Check(Length(Client.AltServices.ServicesOf('https://one.test:443', RuntimeUnixTime)) = 0,
      'proxy: Alt-Svc not learned through a proxy');
    Body := FetchThrough(Client, 'https://refused.test/', Outcome, Status, Version);
    Check((Outcome.Code = HttpProxyFailed) and (Outcome.ErrorCode = 403) and (Pos('403 Forbidden', Outcome.Text) > 0) and
      (Pos('refused.test:443', Outcome.Text) > 0), 'proxy: a refused CONNECT says the status and reason');
    Check(GetThrough(Client, 'http://direct.test/hello') = 'hello', 'proxy: NO_PROXY host goes direct');
    Check(GetThrough(Client, 'http://127.0.0.1/hello') = 'hello', 'proxy: NO_PROXY range goes direct');
    Check(Connector.DirectConnects = 2, 'proxy: direct connections for NO_PROXY');
    Client.Proxy := ManualProxySettings('http://other.test:8080', 'http://other.test:8080', '');
    Check(GetThrough(Client, 'https://one.test/count') = '1', 'proxy: another proxy gets connections of its own');
    Check((Connector.ProxyKeys.Count >= 1) and
      (Connector.ProxyKeys[Connector.ProxyKeys.Count - 1] = 'http://other.test:8080'), 'proxy: the proxy asked for');
    Client.Proxy := NoProxySettings;
    Check(GetThrough(Client, 'http://plain.test/hello') = 'hello', 'proxy: turned off, requests go direct');
  finally
    Client.Free;
    Connector.Free;
  end;
end;

procedure TestProxyCredentials;
var
  Connector: TProxyTestConnector;
  Client: THttpClient;
  Outcome: THttpResult;
  Status, Version: Integer;
  Expected: string;
begin
  Expected := BasicAuthorization('user', 'p@ss');
  Connector := TProxyTestConnector.Create;
  Connector.RequiredAuthorization := Expected;
  Client := NewProxiedClient(Connector, 'http://user:p%40ss@proxy.test:3128');
  try
    Check(GetThrough(Client, 'https://one.test/hello') = 'hello', 'proxy auth: CONNECT with Basic credentials');
    Check(Connector.Proxy(0).AuthorizationSent(0) = Expected, 'proxy auth: Proxy-Authorization on CONNECT');
    Check(Pos('via proxy http://plain.test/x', GetThrough(Client, 'http://plain.test/x')) = 1,
      'proxy auth: a forwarded request with credentials');
    Check(Connector.Proxy(1).AuthorizationSent(0) = Expected, 'proxy auth: Proxy-Authorization on a forwarded request');
    Client.Proxy := ManualProxySettings('http://proxy.test:3128', 'http://proxy.test:3128', '');
    FetchThrough(Client, 'https://two.test/hello', Outcome, Status, Version);
    Check((Outcome.Code = HttpProxyFailed) and (Outcome.ErrorCode = 407) and
      (Pos('requires authentication', Outcome.Text) > 0) and (Pos('407 Proxy Authentication Required', Outcome.Text) > 0),
      'proxy auth: 407 to CONNECT without credentials');
    FetchThrough(Client, 'http://plain.test/y', Outcome, Status, Version);
    Check(HttpSucceeded(Outcome) and (Status = 407), 'proxy auth: a forwarded request''s 407 is the response');
    Client.Proxy := ManualProxySettings('', 'http://user:wrong@proxy.test:3128', '');
    FetchThrough(Client, 'https://two.test/hello', Outcome, Status, Version);
    Check((Outcome.Code = HttpProxyFailed) and (Outcome.ErrorCode = 407) and
      (Pos('refused the credentials', Outcome.Text) > 0), 'proxy auth: 407 to CONNECT with wrong credentials');
    Client.Proxy := ManualProxySettings('', 'socks5://proxy.test:1080', '');
    FetchThrough(Client, 'https://two.test/hello', Outcome, Status, Version);
    Check(Outcome.Code = HttpProxyFailed, 'proxy: an unsupported proxy scheme fails the request');
  finally
    Client.Free;
    Connector.Free;
  end;
end;

procedure TestProxies;
begin
  TestBypassTable;
  TestProxyUrls;
  TestForwardAndTunnel;
  TestProxyCredentials;
end;

end.
