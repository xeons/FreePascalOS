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
  Where the content blocker meets the fetch layer: main fetch asks
  ContentBlockingHook about every request after the Content Security
  Policy's check (and again for each redirect, as main fetch runs again),
  and so does a WebSocket's handshake. The hook (WebView.ContentBlocking,
  over libcontentblocking) answers at once on the asking thread:

    VerdictAllow     the request goes on;
    VerdictBlock     it fails as a network error (a blocked image or
                     frame is then collapsed by its loader);
    VerdictLargeMedia  (responses) an image or media over the
                     "no-large-media" limit: a network error whose
                     element shows a placeholder that loads it on a
                     click;
    VerdictRedirect  it goes to RedirectUrl instead: a data: URL of a
                     neutered resource (uBO's "$redirect="), or the URL
                     without tracking parameters ("$removeparam"...).

  Then, when the final response's headers are in (HandleFinalHead),
  JudgeResponse may change them in place (a Content-Security-Policy or
  Permissions-Policy added, headers removed), block the response
  ("$header=": a network error) or give a body filter: the fetcher then
  holds the body back, hands it all to the filter, and delivers what
  the filter makes of it (HTML filters, "$replace=").

  nil (the default): nothing is blocked.
}
unit Web.Fetch.BlockingHook;

{$mode objfpc}
{$H+}

interface

uses
  Http.HeaderFields,
  Web.Fetch.Requests;

const
  { How a network error the content blocker made begins. }
  ContentBlockerErrorText = 'blocked by the content blocker';
  LargeMediaErrorText = 'large media held back by the content blocker';

type
  TRequestVerdict = (VerdictAllow, VerdictBlock, VerdictRedirect, VerdictLargeMedia);

  { Gets a response's whole body, then gives the body to deliver. }
  TResponseBodyFilter = class
  private
    FBody: string;
    FLength: SizeInt;
  protected
    { The bytes so far (BodyLength of them). }
    function TakeBody: string;
  public
    procedure Append(Data: Pointer; Count: PtrUInt);
    { The body to deliver (on the page thread, at the end of the body). }
    function Finish: string; virtual; abstract;
  end;

  TContentBlockingHook = class
  public
    { Request about to go out (its current URL is the one to judge).
      IsWebSocket: a WebSocket's handshake (its URL has a ws: or wss:
      scheme). }
    function JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
      virtual; abstract;
    { The final response's Headers (changed in place); BodyFilter nil
      when the body goes as it is. The default allows it unchanged. }
    function JudgeResponse(Request: TFetchRequest; Headers: THttpHeaders; out BodyFilter: TResponseBodyFilter):
      TRequestVerdict; virtual;
  end;

var
  ContentBlockingHook: TContentBlockingHook;

{ The hook's verdict, VerdictAllow without a hook. }
function JudgeRequestForBlocking(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
function JudgeResponseForBlocking(Request: TFetchRequest; Headers: THttpHeaders;
  out BodyFilter: TResponseBodyFilter): TRequestVerdict;
{ A network error's text says the content blocker made it. }
function IsContentBlockerError(const ErrorText: string): Boolean;
{ ... that it held back a large image or media. }
function IsLargeMediaError(const ErrorText: string): Boolean;

implementation

function IsContentBlockerError(const ErrorText: string): Boolean;
begin
  Result := Copy(ErrorText, 1, Length(ContentBlockerErrorText)) = ContentBlockerErrorText;
end;

function IsLargeMediaError(const ErrorText: string): Boolean;
begin
  Result := Copy(ErrorText, 1, Length(LargeMediaErrorText)) = LargeMediaErrorText;
end;

procedure TResponseBodyFilter.Append(Data: Pointer; Count: PtrUInt);
begin
  if Count = 0 then
    Exit;
  if FLength + SizeInt(Count) > Length(FBody) then
    if Length(FBody) * 2 > FLength + SizeInt(Count) then
      SetLength(FBody, Length(FBody) * 2)
    else
      SetLength(FBody, FLength + SizeInt(Count) + 65536);
  Move(Data^, FBody[FLength + 1], Count);
  Inc(FLength, Count);
end;

function TResponseBodyFilter.TakeBody: string;
begin
  SetLength(FBody, FLength);
  Result := FBody;
  FBody := '';
  FLength := 0;
end;

function TContentBlockingHook.JudgeResponse(Request: TFetchRequest; Headers: THttpHeaders;
  out BodyFilter: TResponseBodyFilter): TRequestVerdict;
begin
  BodyFilter := nil;
  Result := VerdictAllow;
end;

function JudgeResponseForBlocking(Request: TFetchRequest; Headers: THttpHeaders;
  out BodyFilter: TResponseBodyFilter): TRequestVerdict;
begin
  BodyFilter := nil;
  if ContentBlockingHook = nil then
    Exit(VerdictAllow);
  Result := ContentBlockingHook.JudgeResponse(Request, Headers, BodyFilter);
end;

function JudgeRequestForBlocking(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
begin
  RedirectUrl := '';
  if ContentBlockingHook = nil then
    Exit(VerdictAllow);
  Result := ContentBlockingHook.JudgeRequest(Request, IsWebSocket, RedirectUrl);
end;

end.
