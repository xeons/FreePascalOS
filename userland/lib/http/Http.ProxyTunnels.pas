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
  A tunnel through an HTTP proxy (RFC 9110 section 9.3.6): over the
  transport to the proxy goes

    CONNECT host:port HTTP/1.1
    Host: host:port
    User-Agent: ...
    Proxy-Authorization: Basic ...     (when the proxy URL had them)

  and a 2xx answer makes the transport a byte stream to the origin (TLS
  to the origin runs over it next). Any other answer is HttpProxyFailed
  with the status as ErrorCode and the status and reason in the text:
  407 says whether credentials were missing or refused. Interim 1xx
  answers are skipped.

  Plain Pascal over Http.Transports, checked on the host by
  tools/HttpTest (a proxy over in-memory pipes).
}
unit Http.ProxyTunnels;

{$mode objfpc}
{$H+}

interface

uses
  Http.Proxies,
  Http.Results,
  Http.Transports,
  Url.Records;

{ "host:port" as CONNECT names it (an IPv6 address in brackets, the
  port always). }
function TunnelAuthorityOf(constref Url: TUrlRecord): string;
{ Asks the proxy at the other end of Transport for a tunnel to the
  URL's origin; on success the transport carries the tunnel. }
function OpenProxyTunnel(Transport: THttpTransport; constref Url: TUrlRecord; constref Proxy: THttpProxy;
  const UserAgent: string): THttpResult;

implementation

uses
  SysUtils,
  Http.ResponseHeads;

const
  LineEnd = #13#10;
  { A CONNECT answer is a few lines; anything longer is not a proxy. }
  MaximumTunnelHeadLength = 16 * 1024;

function TunnelAuthorityOf(constref Url: TUrlRecord): string;
begin
  Result := SerializeHost(Url.Host) + ':' + IntToStr(UrlEffectivePort(Url));
end;

function TransportFailure(Transport: THttpTransport; Code: THttpResultCode; const Context: string): THttpResult;
begin
  if Transport.Failure = TransportFailureTimeout then
    Result := HttpFailure(HttpTimedOut, 'the proxy did not answer in time', Transport.ErrorCode)
  else
    Result := HttpFailure(Code, Context + ': ' + Transport.ErrorText, Transport.ErrorCode);
end;

function SendConnect(Transport: THttpTransport; constref Url: TUrlRecord; constref Proxy: THttpProxy;
  const UserAgent: string): THttpResult;
var
  Request, Authority, Authorization: string;
begin
  Authority := TunnelAuthorityOf(Url);
  Request := 'CONNECT ' + Authority + ' HTTP/1.1' + LineEnd + 'Host: ' + Authority + LineEnd;
  if UserAgent <> '' then
    Request := Request + 'User-Agent: ' + UserAgent + LineEnd;
  Authorization := ProxyAuthorizationOf(Proxy);
  if Authorization <> '' then
    Request := Request + 'Proxy-Authorization: ' + Authorization + LineEnd;
  Request := Request + LineEnd;
  if not Transport.Write(PChar(Request), Length(Request)) then
    Exit(TransportFailure(Transport, HttpSendFailed, 'cannot send CONNECT to the proxy'));
  Result := HttpOk;
end;

{ One answer head; the bytes after it stay in Pending (after a 2xx a
  proxy must send nothing before the client speaks in the tunnel). }
function ReceiveTunnelHead(Transport: THttpTransport; var Pending: string; out Head: string): THttpResult;
var
  Buffer: array[0..4095] of Char;
  Count: Int64;
  HeadEnd: PtrUInt;
  Piece: string;
begin
  while True do
  begin
    if Pending <> '' then
    begin
      HeadEnd := FindHeadEnd(PChar(Pending), Length(Pending));
      if HeadEnd > 0 then
      begin
        Head := Copy(Pending, 1, HeadEnd);
        Delete(Pending, 1, HeadEnd);
        Exit(HttpOk);
      end;
    end;
    if Length(Pending) > MaximumTunnelHeadLength then
      Exit(HttpFailure(HttpHeadTooLarge, 'the proxy''s answer to CONNECT is too large'));
    Count := Transport.Read(@Buffer[0], SizeOf(Buffer));
    if Count < 0 then
      Exit(TransportFailure(Transport, HttpReadFailed, 'reading the proxy''s answer to CONNECT failed'));
    if Count = 0 then
      Exit(HttpFailure(HttpNoResponse, 'the proxy closed the connection without answering CONNECT'));
    SetString(Piece, PChar(@Buffer[0]), Count);
    Pending := Pending + Piece;
  end;
end;

function RefusalOf(constref Url: TUrlRecord; constref Proxy: THttpProxy; constref Head: THttpResponseHead): THttpResult;
var
  Status: string;
begin
  Status := IntToStr(Head.StatusCode);
  if Head.Reason <> '' then
    Status := Status + ' ' + Head.Reason;
  if Head.StatusCode = 407 then
  begin
    if Proxy.HasCredentials then
      Result := HttpFailure(HttpProxyFailed, 'the proxy refused the credentials (' + Status + ')', Head.StatusCode)
    else
      Result := HttpFailure(HttpProxyFailed, 'the proxy requires authentication (' + Status + ')', Head.StatusCode);
  end
  else
    Result := HttpFailure(HttpProxyFailed, 'the proxy refused the tunnel to ' + TunnelAuthorityOf(Url) + ' (' +
      Status + ')', Head.StatusCode);
end;

function OpenProxyTunnel(Transport: THttpTransport; constref Url: TUrlRecord; constref Proxy: THttpProxy;
  const UserAgent: string): THttpResult;
var
  Pending, Text: string;
  Head: THttpResponseHead;
begin
  Result := SendConnect(Transport, Url, Proxy, UserAgent);
  if not HttpSucceeded(Result) then
    Exit;
  Pending := '';
  repeat
    Result := ReceiveTunnelHead(Transport, Pending, Text);
    if not HttpSucceeded(Result) then
      Exit;
    { A refusal's head may name codings this client does not undo: only
      the status matters here. }
    if (ParseResponseHead(Text, Head) = HeadMalformed) or (Head.StatusCode < 100) then
      Exit(HttpFailure(HttpMalformedResponse, 'the proxy sent a malformed answer to CONNECT'));
  until Head.StatusCode >= 200;
  if Head.StatusCode >= 300 then
    Exit(RefusalOf(Url, Proxy, Head));
  if Pending <> '' then
    Exit(HttpFailure(HttpProtocolError, 'the proxy sent data before the tunnel was used'));
  Result := HttpOk;
end;

end.
