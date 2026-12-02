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
  How a client gets a transport to an origin: a connector. The system's
  (Http.SocketConnector) looks the host up, connects over TCP and runs
  TLS for https, offering "h2" by ALPN when HTTP/2 is allowed; the host
  test's joins pipes to a server thread. A connector may be called
  from several threads at once.

  Connections that do not run over such a transport (HTTP/3 over QUIC)
  come from the connection factories registered in Http.AltServices.

  Through a proxy the client asks the connector for a connection to the
  proxy (ConnectToProxy: Connect to the proxy's URL, TLS to it for an
  https:// proxy, HTTP/1.1 only) and, once a CONNECT tunnel stands, for
  TLS to the origin inside it (SecureTunnel). A connector that does not
  reach a network (a test's pipes) says so by SupportsProxies, and its
  client ignores proxy settings.

  Plain Pascal (the RTL only), checked on the host by tools/HttpTest.
}
unit Http.Connectors;

{$mode objfpc}
{$H+}

interface

uses
  Http.Observers,
  Http.Proxies,
  Http.Results,
  Http.Transports,
  Url.Records;

type
  THttpConnector = class
  public
    { A transport to the URL's origin (its NegotiatedProtocol says
      whether HTTP/2 was chosen); the failure otherwise. }
    function Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings; Observer: THttpClientObserver;
      out Transport: THttpTransport): THttpResult; virtual; abstract;
    { The client applies proxy settings (False unless overridden). }
    function SupportsProxies: Boolean; virtual;
    { A transport to the proxy itself. }
    function ConnectToProxy(constref Proxy: THttpProxy; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult; virtual;
    { TLS to the URL's origin (its name for SNI and the certificate
      check) over a tunnel, offering "h2" when HTTP/2 is allowed. Takes
      over Tunnel: it is part of Transport, or freed on a failure. }
    function SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult; virtual;
  end;

{ "https://host:port" }
function OriginKeyOf(constref Url: TUrlRecord): string;
{ The host as the Host field and :authority write it, the port when not
  the scheme's default. }
function AuthorityOf(constref Url: TUrlRecord): string;
{ The host to look up or show: an IPv6 address without brackets. }
function HostNameOf(constref Url: TUrlRecord): string;

implementation

uses
  SysUtils;

function THttpConnector.SupportsProxies: Boolean;
begin
  Result := False;
end;

function THttpConnector.ConnectToProxy(constref Proxy: THttpProxy; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  ProxySettings: THttpClientSettings;
begin
  ProxySettings := Settings;
  ProxySettings.AllowHttp2 := False;
  Result := Connect(Proxy.Url, ProxySettings, Observer, Transport);
end;

function THttpConnector.SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
begin
  Tunnel.Free;
  Transport := nil;
  Result := HttpFailure(HttpTlsFailed, 'this connector cannot run TLS through a proxy');
end;

function OriginKeyOf(constref Url: TUrlRecord): string;
begin
  Result := Url.Scheme + '://' + SerializeHost(Url.Host) + ':' + IntToStr(UrlEffectivePort(Url));
end;

function AuthorityOf(constref Url: TUrlRecord): string;
begin
  Result := SerializeHost(Url.Host);
  if Url.Port <> UrlPortNull then
    Result := Result + ':' + IntToStr(Url.Port);
end;

function HostNameOf(constref Url: TUrlRecord): string;
begin
  Result := SerializeHost(Url.Host);
  if Url.Host.Kind = UrlHostIpv6 then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

end.
