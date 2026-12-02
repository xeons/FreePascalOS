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
  Which proxy a request goes through, if any.

  A client's proxy settings come from the environment (the default),
  are given (a proxy for http:// and one for https:// requests and the
  hosts that go direct), or are off. The environment is read as curl
  reads it, the lower case name first:

    http://   http_proxy, HTTP_PROXY, then all_proxy, ALL_PROXY
    https://  https_proxy, HTTPS_PROXY, then all_proxy, ALL_PROXY
    direct    no_proxy, NO_PROXY (Http.ProxyBypass)

  An empty variable counts as unset.

  A proxy is a URL: "http://[user:password@]host[:port]" or https://
  for TLS to the proxy itself; without a scheme it is http://, and
  without a port 1080 for http:// (curl's default) and 443 for https://.
  The user and password are percent-decoded and sent as Basic
  Proxy-Authorization. Other schemes (socks5://) are refused
  (HttpProxyFailed).

  Plain Pascal (the RTL only), checked on the host by tools/HttpTest.
}
unit Http.Proxies;

{$mode objfpc}
{$H+}

interface

uses
  Http.Results,
  Url.Records;

const
  DefaultHttpProxyPort = 1080;

type
  THttpProxyMode = (
    { The variables above, read for each new connection. }
    HttpProxyFromEnvironment,
    { HttpProxy, HttpsProxy and NoProxy as given. }
    HttpProxyManual,
    { Every request goes direct. }
    HttpProxyOff);

  THttpProxySettings = record
    Mode: THttpProxyMode;
    { HttpProxyManual: the proxy for http:// and for https:// requests;
      '' sends those direct. }
    HttpProxy: string;
    HttpsProxy: string;
    { HttpProxyManual: the hosts that go direct. }
    NoProxy: string;
  end;

  { A proxy a request goes through. }
  THttpProxy = record
    { http or https, the host and the port (credentials removed). }
    Url: TUrlRecord;
    HasCredentials: Boolean;
    User: string;
    Password: string;
    { "http://host:port" (with the credentials' user when there are
      some, so connections with other credentials are not shared). }
    Key: string;
  end;

  THttpEnvironmentLookup = function(const Name: string): string;

{ Proxy settings that read the environment. }
function EnvironmentProxySettings: THttpProxySettings;
{ Proxy settings that use these proxies ('' none). }
function ManualProxySettings(const HttpProxy, HttpsProxy, NoProxy: string): THttpProxySettings;
{ No proxy. }
function NoProxySettings: THttpProxySettings;
{ The environment's settings as manual ones, read through Lookup (the
  process's environment when nil). }
function ReadEnvironmentProxySettings(Lookup: THttpEnvironmentLookup = nil): THttpProxySettings;
{ "proxy.example:3128", "http://user:pa%40ss@proxy:3128",
  "https://proxy". }
function ParseProxy(const Text: string; out Proxy: THttpProxy): THttpResult;
{ The proxy for an http:// or https:// URL: Proxied False goes direct.
  A proxy setting that cannot be used is a failure. }
function ChooseProxy(constref Settings: THttpProxySettings; constref Url: TUrlRecord; out Proxy: THttpProxy;
  out Proxied: Boolean): THttpResult;
{ "Basic ..." for a proxy with credentials, '' otherwise. }
function ProxyAuthorizationOf(constref Proxy: THttpProxy): string;

implementation

uses
  SysUtils,
  Http.Digest,
  Http.ProxyBypass,
  Url.Parser,
  Url.PercentEncoding;

function ProcessEnvironment(const Name: string): string;
begin
  Result := GetEnvironmentVariable(Name);
end;

function EnvironmentProxySettings: THttpProxySettings;
begin
  Result := Default(THttpProxySettings);
  Result.Mode := HttpProxyFromEnvironment;
end;

function ManualProxySettings(const HttpProxy, HttpsProxy, NoProxy: string): THttpProxySettings;
begin
  Result := Default(THttpProxySettings);
  Result.Mode := HttpProxyManual;
  Result.HttpProxy := HttpProxy;
  Result.HttpsProxy := HttpsProxy;
  Result.NoProxy := NoProxy;
end;

function NoProxySettings: THttpProxySettings;
begin
  Result := Default(THttpProxySettings);
  Result.Mode := HttpProxyOff;
end;

function ReadEnvironmentProxySettings(Lookup: THttpEnvironmentLookup): THttpProxySettings;

  { The first of the names that is set and not empty. }
  function FirstSet(const Names: array of string): string;
  var
    Name: string;
  begin
    for Name in Names do
    begin
      Result := Lookup(Name);
      if Result <> '' then
        Exit;
    end;
    Result := '';
  end;

begin
  if Lookup = nil then
    Lookup := @ProcessEnvironment;
  Result := ManualProxySettings(
    FirstSet(['http_proxy', 'HTTP_PROXY', 'all_proxy', 'ALL_PROXY']),
    FirstSet(['https_proxy', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY']),
    FirstSet(['no_proxy', 'NO_PROXY']));
end;

{ Whether the authority of "scheme://authority/..." names a port (the
  URL parser drops a port that is the scheme's default, so ":80" would
  otherwise look the same as no port). }
function AuthorityHasPort(const Text: string): Boolean;
var
  Authority: string;
  Start, Stop, Index: Integer;
begin
  Start := Pos('://', Text) + 3;
  Stop := Start;
  while (Stop <= Length(Text)) and not (Text[Stop] in ['/', '?', '#']) do
    Inc(Stop);
  Authority := Copy(Text, Start, Stop - Start);
  for Index := Length(Authority) downto 1 do
    if Authority[Index] = '@' then
    begin
      Delete(Authority, 1, Index);
      Break;
    end;
  Index := Length(Authority);
  while (Index > 0) and (Authority[Index] in ['0'..'9']) do
    Dec(Index);
  Result := (Index > 0) and (Index < Length(Authority)) and (Authority[Index] = ':');
end;

function ParseProxy(const Text: string; out Proxy: THttpProxy): THttpResult;
var
  Full: string;
begin
  Proxy := Default(THttpProxy);
  Full := Trim(Text);
  if Pos('://', Full) = 0 then
    Full := 'http://' + Full;
  if not ParseUrl(Full, Proxy.Url) or (Proxy.Url.Host.Kind in [UrlHostNull, UrlHostEmpty]) then
    Exit(HttpFailure(HttpProxyFailed, 'the proxy "' + Text + '" is not a URL'));
  if (Proxy.Url.Scheme <> 'http') and (Proxy.Url.Scheme <> 'https') then
    Exit(HttpFailure(HttpProxyFailed, 'proxies of the scheme ' + Proxy.Url.Scheme + ' are not supported'));
  if (Proxy.Url.Scheme = 'http') and not AuthorityHasPort(Full) then
    Proxy.Url.Port := DefaultHttpProxyPort;
  Proxy.HasCredentials := (Proxy.Url.Username <> '') or (Proxy.Url.Password <> '');
  Proxy.User := PercentDecode(Proxy.Url.Username);
  Proxy.Password := PercentDecode(Proxy.Url.Password);
  Proxy.Url.Username := '';
  Proxy.Url.Password := '';
  Proxy.Url.Path := '/';
  Proxy.Url.HasQuery := False;
  Proxy.Url.Query := '';
  Proxy.Url.HasFragment := False;
  Proxy.Url.Fragment := '';
  Proxy.Key := Proxy.Url.Scheme + '://';
  if Proxy.HasCredentials then
    Proxy.Key := Proxy.Key + Proxy.User + '@';
  Proxy.Key := Proxy.Key + SerializeHost(Proxy.Url.Host) + ':' + IntToStr(UrlEffectivePort(Proxy.Url));
  Result := HttpOk;
end;

function ChooseProxy(constref Settings: THttpProxySettings; constref Url: TUrlRecord; out Proxy: THttpProxy;
  out Proxied: Boolean): THttpResult;
var
  Manual: THttpProxySettings;
  Text: string;
begin
  Proxy := Default(THttpProxy);
  Proxied := False;
  case Settings.Mode of
    HttpProxyOff:
      Exit(HttpOk);
    HttpProxyFromEnvironment:
      Manual := ReadEnvironmentProxySettings;
  else
    Manual := Settings;
  end;
  if Url.Scheme = 'https' then
    Text := Trim(Manual.HttpsProxy)
  else if Url.Scheme = 'http' then
    Text := Trim(Manual.HttpProxy)
  else
    Text := '';
  if (Text = '') or ProxyBypassed(Manual.NoProxy, Url) then
    Exit(HttpOk);
  Result := ParseProxy(Text, Proxy);
  Proxied := HttpSucceeded(Result);
end;

function ProxyAuthorizationOf(constref Proxy: THttpProxy): string;
begin
  if Proxy.HasCredentials then
    Result := BasicAuthorization(Proxy.User, Proxy.Password)
  else
    Result := '';
end;

end.
