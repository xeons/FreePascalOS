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
  How a request reaches its origin:

    direct   the connector's connection to the origin;
    forward  an http:// request through a proxy: HTTP/1.1 to the proxy
             with the URL as the request target (absolute-form) and
             Proxy-Authorization;
    tunnel   an https:// request (or any WebSocket) through a proxy: a
             CONNECT tunnel, then TLS to the origin inside it, where
             ALPN may choose HTTP/2 as on a direct connection.

  Connections are pooled by the route's key, so a connection through
  one proxy is never used for another proxy or for a direct request.
  Alternative services (HTTP/3) are only for direct routes.

  Plain Pascal over a connector, checked on the host by tools/HttpTest.
}
unit Http.Routes;

{$mode objfpc}
{$H+}

interface

uses
  Http.Connectors,
  Http.Observers,
  Http.Proxies,
  Http.Results,
  Http.Transports,
  Url.Records;

type
  THttpRouteKind = (RouteDirect, RouteForward, RouteTunnel);

  THttpRoute = record
    Kind: THttpRouteKind;
    { Not for direct routes. }
    Proxy: THttpProxy;
    { The origin's key ("https://host:443"), and " via " the proxy's. }
    Key: string;
  end;

{ The route for an http:// or https:// URL under the proxy settings
  (always direct when the connector does not support proxies).
  TunnelAlways: a tunnel even for http:// (a WebSocket's own stream). }
function ChooseRoute(Connector: THttpConnector; constref Proxies: THttpProxySettings; constref Url: TUrlRecord;
  TunnelAlways: Boolean; out Route: THttpRoute): THttpResult;
{ A transport along the route: to the origin (with TLS for https), or
  to the proxy for a forward route. }
function OpenRoute(Connector: THttpConnector; constref Route: THttpRoute; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
{ The request target a forward proxy is sent: the URL without its
  credentials and fragment. }
function AbsoluteTargetOf(constref Url: TUrlRecord): string;

implementation

uses
  Http.ProxyTunnels;

function ChooseRoute(Connector: THttpConnector; constref Proxies: THttpProxySettings; constref Url: TUrlRecord;
  TunnelAlways: Boolean; out Route: THttpRoute): THttpResult;
var
  Proxied: Boolean;
begin
  Route := Default(THttpRoute);
  Route.Kind := RouteDirect;
  Route.Key := OriginKeyOf(Url);
  if not Connector.SupportsProxies then
    Exit(HttpOk);
  Result := ChooseProxy(Proxies, Url, Route.Proxy, Proxied);
  if not HttpSucceeded(Result) or not Proxied then
    Exit;
  if (Url.Scheme = 'https') or TunnelAlways then
    Route.Kind := RouteTunnel
  else
    Route.Kind := RouteForward;
  Route.Key := Route.Key + ' via ' + Route.Proxy.Key;
end;

function OpenTunnel(Connector: THttpConnector; constref Route: THttpRoute; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Tunnel: THttpTransport;
begin
  Transport := nil;
  Result := Connector.ConnectToProxy(Route.Proxy, Settings, Observer, Tunnel);
  if not HttpSucceeded(Result) then
    Exit;
  Result := OpenProxyTunnel(Tunnel, Url, Route.Proxy, Settings.UserAgent);
  if not HttpSucceeded(Result) then
  begin
    Tunnel.Free;
    Exit;
  end;
  if Url.Scheme = 'https' then
    Result := Connector.SecureTunnel(Tunnel, Url, Settings, Observer, Transport)
  else
    Transport := Tunnel;
end;

function OpenRoute(Connector: THttpConnector; constref Route: THttpRoute; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
begin
  case Route.Kind of
    RouteForward:
      Result := Connector.ConnectToProxy(Route.Proxy, Settings, Observer, Transport);
    RouteTunnel:
      Result := OpenTunnel(Connector, Route, Url, Settings, Observer, Transport);
  else
    Result := Connector.Connect(Url, Settings, Observer, Transport);
  end;
end;

function AbsoluteTargetOf(constref Url: TUrlRecord): string;
var
  Bare: TUrlRecord;
begin
  Bare := Url;
  Bare.Username := '';
  Bare.Password := '';
  Result := SerializeUrl(Bare, True);
end;

end.
