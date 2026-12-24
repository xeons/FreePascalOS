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
  HTTP/1.1 exchanges over a byte transport (Ipp.Transports: a TCP
  connection, or IPP over USB's bulk endpoints through the usb-printer
  driver), as IPP (RFC 8010, section 4) and eSCL use them: a request
  with a Content-Length body, the response's status line, fields and
  body (Content-Length, chunked, or up to the end of the connection).
  Bytes after a response stay for the next one (keep-alive).
}
unit Ipp.Http;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls;

type
  { A byte stream both ways. Read: ErrorNone with bytes, ErrorNone
    with none at the end of the stream, ErrorTimedOut, or another
    error. }
  TByteTransport = class
  public
    function Write(const Data: TBytes): LongInt; virtual; abstract;
    function Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt; virtual; abstract;
    procedure Close; virtual;
  end;

  THttpResponse = record
    Status: LongInt;
    Reason: string;
    { "name: value" lines, names lower-cased. }
    Fields: array of string;
    Body: TBytes;
  end;

  THttpConnection = class
  private
    FTransport: TByteTransport;
    FPending: TBytes;
    FHost: string;
    function Fill(TimeoutMilliseconds: LongInt): LongInt;
    function TakeLine(TimeoutMilliseconds: LongInt; out Line: string): LongInt;
    function TakeBytes(Count: Int64; TimeoutMilliseconds: LongInt; out Bytes: TBytes): LongInt;
  public
    constructor Create(Transport: TByteTransport; const Host: string);
    { Sends the request and reads the response (ErrorNone, or the
      transport's error; ErrorInvalidArgument for a response that is
      not HTTP). }
    function Exchange(const Method, Path: string; const ContentType: string; const Body: TBytes;
      TimeoutMilliseconds: LongInt; out Response: THttpResponse): LongInt;
    function ExchangeWithFields(const Method, Path: string; const ExtraFields: array of string; const ContentType: string;
      const Body: TBytes; TimeoutMilliseconds: LongInt; out Response: THttpResponse): LongInt;
    property Transport: TByteTransport read FTransport;
  end;

  TPrinterUri = record
    Scheme, Host, Path: string;
    Port: Word;
    { ipps, https: over TLS. }
    Secure: Boolean;
  end;

{ ipp://host[:port]/path, ipps://..., http://host[:port]/path,
  https://... (ipp and ipps on 631, http on 80, https on 443);
  usb://location for a USB printer's. }
function ParsePrinterUri(const Uri: string; out Parsed: TPrinterUri): Boolean;
{ The field's value ('' if absent). }
function HttpField(const Response: THttpResponse; const Name: string): string;
function HttpRequestBytes(const Method, Host, Path: string; const ExtraFields: array of string;
  const ContentType: string; const Body: TBytes): TBytes;

implementation

procedure TByteTransport.Close;
begin
end;

function HttpField(const Response: THttpResponse; const Name: string): string;
var
  Index: LongInt;
  Prefix: string;
begin
  Prefix := LowerCase(Name) + ':';
  for Index := 0 to High(Response.Fields) do
    if Copy(Response.Fields[Index], 1, Length(Prefix)) = Prefix then
      Exit(Trim(Copy(Response.Fields[Index], Length(Prefix) + 1, MaxInt)));
  Result := '';
end;

function HttpRequestBytes(const Method, Host, Path: string; const ExtraFields: array of string;
  const ContentType: string; const Body: TBytes): TBytes;
var
  Head: string;
  Index: LongInt;
begin
  Head := Method + ' ' + Path + ' HTTP/1.1'#13#10'Host: ' + Host + #13#10'User-Agent: FreePascalOS-print/1.0'#13#10;
  for Index := 0 to High(ExtraFields) do
    Head := Head + ExtraFields[Index] + #13#10;
  if ContentType <> '' then
    Head := Head + 'Content-Type: ' + ContentType + #13#10;
  if (Length(Body) > 0) or (Method = 'POST') or (Method = 'PUT') then
    Head := Head + 'Content-Length: ' + IntToStr(Length(Body)) + #13#10;
  Head := Head + #13#10;
  Result := nil;
  SetLength(Result, Length(Head) + Length(Body));
  Move(Head[1], Result[0], Length(Head));
  if Length(Body) > 0 then
    Move(Body[0], Result[Length(Head)], Length(Body));
end;

constructor THttpConnection.Create(Transport: TByteTransport; const Host: string);
begin
  inherited Create;
  FTransport := Transport;
  FHost := Host;
end;

function THttpConnection.Fill(TimeoutMilliseconds: LongInt): LongInt;
var
  Data: TBytes;
begin
  Result := FTransport.Read(65536, TimeoutMilliseconds, Data);
  if Result <> ErrorNone then
    Exit;
  if Length(Data) = 0 then
    Exit(ErrorNotConnected);
  FPending := Concat(FPending, Data);
end;

function THttpConnection.TakeLine(TimeoutMilliseconds: LongInt; out Line: string): LongInt;
var
  Index: LongInt;
begin
  Line := '';
  repeat
    for Index := 0 to Length(FPending) - 2 do
      if (FPending[Index] = 13) and (FPending[Index + 1] = 10) then
      begin
        SetLength(Line, Index);
        if Index > 0 then
          Move(FPending[0], Line[1], Index);
        Delete(FPending, 0, Index + 2);
        Exit(ErrorNone);
      end;
    if Length(FPending) > 65536 then
      Exit(ErrorInvalidArgument);
    Result := Fill(TimeoutMilliseconds);
  until Result <> ErrorNone;
end;

function THttpConnection.TakeBytes(Count: Int64; TimeoutMilliseconds: LongInt; out Bytes: TBytes): LongInt;
begin
  Bytes := nil;
  while Length(FPending) < Count do
  begin
    Result := Fill(TimeoutMilliseconds);
    if Result <> ErrorNone then
      Exit;
  end;
  Bytes := Copy(FPending, 0, Count);
  Delete(FPending, 0, Count);
  Result := ErrorNone;
end;

function THttpConnection.Exchange(const Method, Path: string; const ContentType: string; const Body: TBytes;
  TimeoutMilliseconds: LongInt; out Response: THttpResponse): LongInt;
begin
  Result := ExchangeWithFields(Method, Path, [], ContentType, Body, TimeoutMilliseconds, Response);
end;

function THttpConnection.ExchangeWithFields(const Method, Path: string; const ExtraFields: array of string;
  const ContentType: string; const Body: TBytes; TimeoutMilliseconds: LongInt; out Response: THttpResponse): LongInt;
var
  Line, Encoding: string;
  Space: LongInt;
  Length: Int64;
  Piece: TBytes;
  ChunkSize: Int64;
begin
  Response := Default(THttpResponse);
  Result := FTransport.Write(HttpRequestBytes(Method, FHost, Path, ExtraFields, ContentType, Body));
  if Result <> ErrorNone then
    Exit;
  { The status line; 1xx answers (100 Continue) are skipped. }
  repeat
    Result := TakeLine(TimeoutMilliseconds, Line);
    if Result <> ErrorNone then
      Exit;
    if Line = '' then
      Continue;
    if Copy(Line, 1, 5) <> 'HTTP/' then
      Exit(ErrorInvalidArgument);
    Space := Pos(' ', Line);
    Response.Status := StrToIntDef(Copy(Line, Space + 1, 3), 0);
    Response.Reason := Copy(Line, Space + 5, MaxInt);
    Response.Fields := nil;
    repeat
      Result := TakeLine(TimeoutMilliseconds, Line);
      if Result <> ErrorNone then
        Exit;
      if Line <> '' then
      begin
        Space := Pos(':', Line);
        Insert(LowerCase(Copy(Line, 1, Space - 1)) + ':' + Copy(Line, Space + 1, MaxInt), Response.Fields,
          System.Length(Response.Fields));
      end;
    until Line = '';
  until (Response.Status >= 200) or (Response.Status = 0);
  Encoding := LowerCase(HttpField(Response, 'transfer-encoding'));
  if Pos('chunked', Encoding) > 0 then
  begin
    repeat
      Result := TakeLine(TimeoutMilliseconds, Line);
      if Result <> ErrorNone then
        Exit;
      Space := Pos(';', Line);
      if Space > 0 then
        Line := Copy(Line, 1, Space - 1);
      ChunkSize := StrToInt64Def('$' + Trim(Line), -1);
      if ChunkSize < 0 then
        Exit(ErrorInvalidArgument);
      if ChunkSize > 0 then
      begin
        Result := TakeBytes(ChunkSize, TimeoutMilliseconds, Piece);
        if Result <> ErrorNone then
          Exit;
        Response.Body := Concat(Response.Body, Piece);
      end;
      { The chunk's line end; after the last chunk, the trailer's fields
        up to an empty line. }
      repeat
        Result := TakeLine(TimeoutMilliseconds, Line);
        if Result <> ErrorNone then
          Exit;
      until (ChunkSize > 0) or (Line = '');
    until ChunkSize = 0;
  end
  else if HttpField(Response, 'content-length') <> '' then
  begin
    Length := StrToInt64Def(HttpField(Response, 'content-length'), -1);
    if Length < 0 then
      Exit(ErrorInvalidArgument);
    Result := TakeBytes(Length, TimeoutMilliseconds, Response.Body);
  end
  else if (Response.Status <> 204) and (Response.Status <> 304) and (Method <> 'HEAD') then
  begin
    { Up to the end of the connection. }
    while Fill(TimeoutMilliseconds) = ErrorNone do
      ;
    Response.Body := FPending;
    FPending := nil;
    Result := ErrorNone;
  end;
end;

function ParsePrinterUri(const Uri: string; out Parsed: TPrinterUri): Boolean;
var
  Rest, HostPart: string;
  Slash, Colon: LongInt;
begin
  Parsed := Default(TPrinterUri);
  Colon := Pos('://', Uri);
  Result := Colon > 0;
  if not Result then
    Exit;
  Parsed.Scheme := LowerCase(Copy(Uri, 1, Colon - 1));
  Rest := Copy(Uri, Colon + 3, MaxInt);
  Slash := Pos('/', Rest);
  if Slash = 0 then
  begin
    HostPart := Rest;
    Parsed.Path := '/ipp/print';
  end
  else
  begin
    HostPart := Copy(Rest, 1, Slash - 1);
    Parsed.Path := Copy(Rest, Slash, MaxInt);
  end;
  Parsed.Secure := (Parsed.Scheme = 'ipps') or (Parsed.Scheme = 'https');
  if Parsed.Scheme = 'http' then
    Parsed.Port := 80
  else if Parsed.Scheme = 'https' then
    Parsed.Port := 443
  else
    Parsed.Port := 631;
  if (HostPart <> '') and (HostPart[1] = '[') then
  begin
    Colon := Pos(']', HostPart);
    Parsed.Host := Copy(HostPart, 2, Colon - 2);
    HostPart := Copy(HostPart, Colon + 1, MaxInt);
    if (HostPart <> '') and (HostPart[1] = ':') then
      Parsed.Port := StrToIntDef(Copy(HostPart, 2, MaxInt), Parsed.Port);
  end
  else
  begin
    Colon := Pos(':', HostPart);
    if Colon > 0 then
    begin
      Parsed.Host := Copy(HostPart, 1, Colon - 1);
      Parsed.Port := StrToIntDef(Copy(HostPart, Colon + 1, MaxInt), Parsed.Port);
    end
    else
      Parsed.Host := HostPart;
  end;
  Result := (Parsed.Host <> '') and ((Parsed.Scheme = 'ipp') or (Parsed.Scheme = 'ipps') or (Parsed.Scheme = 'http') or
    (Parsed.Scheme = 'https') or (Parsed.Scheme = 'usb'));
end;

end.
