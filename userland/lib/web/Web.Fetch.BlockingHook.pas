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
    VerdictRedirect  it is answered by RedirectUrl instead, a data: URL
                     of a neutered resource (uBO's "$redirect=").

  nil (the default): nothing is blocked.
}
unit Web.Fetch.BlockingHook;

{$mode objfpc}
{$H+}

interface

uses
  Web.Fetch.Requests;

type
  TRequestVerdict = (VerdictAllow, VerdictBlock, VerdictRedirect);

  TContentBlockingHook = class
  public
    { Request about to go out (its current URL is the one to judge).
      IsWebSocket: a WebSocket's handshake (its URL has a ws: or wss:
      scheme). }
    function JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
      virtual; abstract;
  end;

var
  ContentBlockingHook: TContentBlockingHook;

{ The hook's verdict, VerdictAllow without a hook. }
function JudgeRequestForBlocking(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;

implementation

function JudgeRequestForBlocking(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
begin
  RedirectUrl := '';
  if ContentBlockingHook = nil then
    Exit(VerdictAllow);
  Result := ContentBlockingHook.JudgeRequest(Request, IsWebSocket, RedirectUrl);
end;

end.
