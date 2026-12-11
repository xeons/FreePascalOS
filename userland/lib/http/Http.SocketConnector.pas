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
  The system's connector: the host looked up (Sys.HostLookup: numeric
  addresses without DNS, IPv6 first when this machine can reach it),
  non-blocking TCP connects raced over the addresses within one timeout
  (Http.SocketAttempts, Http.ConnectionRace: RFC 8305's staggered
  attempts), and for https TLS over the winner (Http.SocketTransports)
  offering "h2" when HTTP/2 is allowed. The observer hears each step.
  The settings' ConnectAbort (a canceled fetch) stops each step at once:
  the lookup and the race look at it between short waits, and the
  handshake's socket is shut down (HttpCanceled).

  Through a proxy: TLS to the origin over the CONNECT tunnel's socket,
  or over the TLS to an https:// proxy (THttpLayeredTlsTransport).

  CreateSystemClient makes a client with this connector and the
  system's clock.

  FreePascalOS only.
}
unit Http.SocketConnector;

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
  THttpSocketConnector = class(THttpConnector)
  public
    function Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings; Observer: THttpClientObserver;
      out Transport: THttpTransport): THttpResult; override;
    function SupportsProxies: Boolean; override;
    function SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord; constref Settings: THttpClientSettings;
      Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult; override;
  end;

function SystemUnixTime: Int64;
function CreateSystemClient(constref Settings: THttpClientSettings): THttpClient;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.AddressText,
  Sys.Errors,
  Sys.HostLookup,
  Sys.HostNames,
  Sys.InternetAddresses,
  Sys.Sockets,
  Sys.Time,
  Http.ConnectAborts,
  Http.SocketAttempts,
  Http.SocketTransports;

function SystemUnixTime: Int64;
begin
  Result := Int64(CurrentTime);
end;

function CreateSystemClient(constref Settings: THttpClientSettings): THttpClient;
begin
  Result := THttpClient.Create(Settings, THttpSocketConnector.Create, True);
  Result.Clock := @SystemUnixTime;
end;

function ResolveUrlHost(const Host: string; Observer: THttpClientObserver; Abort: THttpConnectAbort;
  out Addresses: TInternetAddressArray): THttpResult;
var
  Error: LongInt;
  Numeric: TInternetAddress;
  IsName: Boolean;
  Texts: array of string;
  Index: Integer;
begin
  IsName := not TextToAddress(Host, Numeric);
  if IsName then
    Observer.LookingUp(Host);
  if Abort <> nil then
    Error := ResolveHost(Host, HostFamilyAny, Abort.CanceledFlag, Addresses)
  else
    Error := ResolveHost(Host, HostFamilyAny, Addresses);
  if ConnectAborted(Abort) then
    Exit(HttpFailure(HttpCanceled, 'canceled'));
  if (Error = ErrorNone) and (Length(Addresses) = 0) then
    Error := ErrorNotFound;
  if Error <> ErrorNone then
  begin
    if IsName then
      Observer.LookUpFailed(Host, ErrorMessage(Error));
    Exit(HttpFailure(HttpLookupFailed, 'unable to resolve host address', Error));
  end;
  if IsName then
  begin
    Texts := nil;
    SetLength(Texts, Length(Addresses));
    for Index := 0 to High(Addresses) do
      Texts[Index] := AddressToText(Addresses[Index]);
    Observer.LookedUp(Host, Texts);
  end;
  Result := HttpOk;
end;

{ TLS over Transport, which the settings' ConnectAbort shuts down if the
  fetch is canceled meanwhile. }
function HandshakeWatched(Transport: THttpTransport; const Host: string; Port: Word;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver): THttpResult;
var
  Abort: THttpConnectAbort;
begin
  Abort := Settings.ConnectAbort;
  if Abort <> nil then
    Abort.Watch(Transport);
  try
    if Transport is THttpSocketTransport then
      Result := THttpSocketTransport(Transport).StartTls(Host, Port, Settings, Observer)
    else
      Result := THttpLayeredTlsTransport(Transport).StartTls(Host, Port, Settings, Observer);
  finally
    if Abort <> nil then
      Abort.Unwatch;
  end;
  if ConnectAborted(Abort) then
    Result := HttpFailure(HttpCanceled, 'canceled');
end;

function THttpSocketConnector.Connect(constref Url: TUrlRecord; constref Settings: THttpClientSettings;
  Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Addresses: TInternetAddressArray;
  Reached: TInternetAddress;
  Host: string;
  Port: Word;
  Socket: Int64;
  Secure: THttpSocketTransport;
begin
  Transport := nil;
  Host := HostNameOf(Url);
  Port := UrlEffectivePort(Url);
  Result := ResolveUrlHost(Host, Observer, Settings.ConnectAbort, Addresses);
  if not HttpSucceeded(Result) then
    Exit;
  Result := ConnectToAddresses(Host, Addresses, Port, Settings, Observer, Socket, Reached);
  if not HttpSucceeded(Result) then
    Exit;
  Secure := THttpSocketTransport.Create(Socket, Settings.TimeoutMilliseconds);
  if Reached.Family = AddressFamilyIPv6 then
    Secure.PeerAddressFamily := HostFamilyIpv6
  else
    Secure.PeerAddressFamily := HostFamilyIpv4;
  if Url.Scheme = 'https' then
  begin
    Result := HandshakeWatched(Secure, Host, Port, Settings, Observer);
    if not HttpSucceeded(Result) then
    begin
      Secure.Free;
      Exit;
    end;
  end;
  Transport := Secure;
  Result := HttpOk;
end;

function THttpSocketConnector.SupportsProxies: Boolean;
begin
  Result := True;
end;

function THttpSocketConnector.SecureTunnel(Tunnel: THttpTransport; constref Url: TUrlRecord;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Transport: THttpTransport): THttpResult;
var
  Layered: THttpLayeredTlsTransport;
begin
  Transport := nil;
  if (Tunnel is THttpSocketTransport) and not THttpSocketTransport(Tunnel).IsSecure then
  begin
    Result := HandshakeWatched(Tunnel, HostNameOf(Url), UrlEffectivePort(Url), Settings, Observer);
    if HttpSucceeded(Result) then
      Transport := Tunnel
    else
      Tunnel.Free;
    Exit;
  end;
  Layered := THttpLayeredTlsTransport.Create(Tunnel);
  Result := HandshakeWatched(Layered, HostNameOf(Url), UrlEffectivePort(Url), Settings, Observer);
  if HttpSucceeded(Result) then
    Transport := Layered
  else
    Layered.Free;
end;

end.
