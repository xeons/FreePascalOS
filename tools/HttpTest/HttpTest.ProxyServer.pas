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
  A small HTTP proxy for the proxy tests, in a thread, on one pipe
  transport:

  - when it was given credentials, a request without the matching
    Proxy-Authorization gets 407 and the connection closes;
  - CONNECT to a host whose name starts with "refused." gets 403;
    any other CONNECT gets 200, and the connection then belongs to a
    test origin server (HttpTest.Http2Server for names starting with
    "h2.", HttpTest.Http1Server otherwise) as if the tunnel led there;
  - any other request (a forward proxy's absolute-form target) gets
    "via proxy TARGET #N", N counting the requests on the connection.

  It notes every request line and Proxy-Authorization it saw.
}
unit HttpTest.ProxyServer;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Http.Transports;

type
  TProxyTestServer = class(TThread)
  private
    FTransport: THttpTransport;
    FRequiredAuthorization: string;
    FRequestLines: TStringList;
    FAuthorizations: TStringList;
    FLock: TRTLCriticalSection;
    function ReadHead(out Head: string): Boolean;
    procedure Reply(const Text: string);
    procedure Note(const RequestLine, Authorization: string);
    procedure RunTunnel(const Authority: string);
  protected
    procedure Execute; override;
  public
    { RequiredAuthorization '': no credentials needed. }
    constructor Create(Transport: THttpTransport; const RequiredAuthorization: string);
    destructor Destroy; override;
    function RequestLine(Index: Integer): string;
    function AuthorizationSent(Index: Integer): string;
    function RequestCount: Integer;
  end;

implementation

uses
  HttpTest.Http1Server,
  HttpTest.Http2Server;

constructor TProxyTestServer.Create(Transport: THttpTransport; const RequiredAuthorization: string);
begin
  FTransport := Transport;
  FRequiredAuthorization := RequiredAuthorization;
  FRequestLines := TStringList.Create;
  FAuthorizations := TStringList.Create;
  InitCriticalSection(FLock);
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TProxyTestServer.Destroy;
begin
  FRequestLines.Free;
  FAuthorizations.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

{ Byte by byte, so nothing after the head is taken from what a tunnel's
  origin server reads next. }
function TProxyTestServer.ReadHead(out Head: string): Boolean;
var
  Character: Char;
begin
  Head := '';
  repeat
    if FTransport.Read(@Character, 1) <> 1 then
      Exit(False);
    Head := Head + Character;
  until (Length(Head) >= 4) and (Copy(Head, Length(Head) - 3, 4) = #13#10#13#10);
  Result := True;
end;

procedure TProxyTestServer.Reply(const Text: string);
begin
  FTransport.Write(PChar(Text), Length(Text));
end;

procedure TProxyTestServer.Note(const RequestLine, Authorization: string);
begin
  EnterCriticalSection(FLock);
  FRequestLines.Add(RequestLine);
  FAuthorizations.Add(Authorization);
  LeaveCriticalSection(FLock);
end;

procedure TProxyTestServer.RunTunnel(const Authority: string);
var
  Origin: TThread;
begin
  if Copy(Authority, 1, 8) = 'refused.' then
  begin
    Reply('HTTP/1.1 403 Forbidden'#13#10'Content-Length: 0'#13#10'Connection: close'#13#10#13#10);
    Exit;
  end;
  Reply('HTTP/1.1 200 Connection established'#13#10#13#10);
  if Copy(Authority, 1, 3) = 'h2.' then
    Origin := THttp2TestServer.Create(FTransport)
  else
    Origin := THttp1TestServer.Create(FTransport);
  Origin.WaitFor;
  Origin.Free;
end;

procedure TProxyTestServer.Execute;
var
  Head, Line, Method, Target, Authorization, Body: string;
  Parts: TStringArray;
  Count: Integer;
begin
  Count := 0;
  while ReadHead(Head) do
  begin
    Line := Copy(Head, 1, Pos(#13#10, Head) - 1);
    Parts := Line.Split([' ']);
    if Length(Parts) < 3 then
      Break;
    Method := Parts[0];
    Target := Parts[1];
    Authorization := HeadField(Head, 'Proxy-Authorization');
    Note(Line, Authorization);
    if (FRequiredAuthorization <> '') and (Authorization <> FRequiredAuthorization) then
    begin
      Reply('HTTP/1.1 407 Proxy Authentication Required'#13#10'Proxy-Authenticate: Basic realm="test"'#13#10 +
        'Content-Length: 0'#13#10'Connection: close'#13#10#13#10);
      Break;
    end;
    if Method = 'CONNECT' then
    begin
      RunTunnel(Target);
      Break;
    end;
    Inc(Count);
    Body := 'via proxy ' + Target + ' #' + IntToStr(Count);
    Reply('HTTP/1.1 200 OK'#13#10'Content-Length: ' + IntToStr(Length(Body)) + #13#10#13#10 + Body);
  end;
  FTransport.Close;
end;

function TProxyTestServer.RequestLine(Index: Integer): string;
begin
  EnterCriticalSection(FLock);
  Result := '';
  if (Index >= 0) and (Index < FRequestLines.Count) then
    Result := FRequestLines[Index];
  LeaveCriticalSection(FLock);
end;

function TProxyTestServer.AuthorizationSent(Index: Integer): string;
begin
  EnterCriticalSection(FLock);
  Result := '';
  if (Index >= 0) and (Index < FAuthorizations.Count) then
    Result := FAuthorizations[Index];
  LeaveCriticalSection(FLock);
end;

function TProxyTestServer.RequestCount: Integer;
begin
  EnterCriticalSection(FLock);
  Result := FRequestLines.Count;
  LeaveCriticalSection(FLock);
end;

end.
