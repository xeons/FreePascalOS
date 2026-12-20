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
  Telling programs that a surface is no longer read (EventSurfaceReleased).

  A program showing a surface of a pair (Windowing.SurfacePairs) waits
  for this answer before it paints in the other one, so it must not be
  lost the way other events are when a program's queue is full (it was
  busy painting while the pointer moved): the answer that did not fit
  is kept, the newest one per program (each answers every request up to
  its number), and sent again every few milliseconds
  (SurfaceReleaseWaitTime for the server's wait) until it fits.
}
unit Server.SurfaceReleases;

{$mode objfpc}

interface

uses
  Server.Clients;

{ Tells Client that its requests up to Number showing a surface are
  carried out (Window: the window of the last). }
procedure SendSurfaceRelease(Client: TClient; Window, Number: LongWord);
{ Sends again the answers that did not fit. }
procedure ResendSurfaceReleases;
{ How long the server may wait before sending them again: InfiniteWait
  when none is waiting. }
function SurfaceReleaseWaitTime: Int64;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Windowing.Protocol;

const
  ResendInterval = 4;

function TrySend(Client: TClient; Window, Number: LongWord): Boolean;
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventSurfaceReleased, Window);
  Message.Code := Number;
  Result := SendMessage(Client.Channel, @Message, SizeOf(Message), []) = ErrorNone;
end;

procedure SendSurfaceRelease(Client: TClient; Window, Number: LongWord);
begin
  if TrySend(Client, Window, Number) then
    Client.UnsentSurfaceRelease := 0
  else
  begin
    Client.UnsentSurfaceRelease := Number;
    Client.UnsentSurfaceWindow := Window;
  end;
end;

procedure ResendSurfaceReleases;
var
  Index: LongInt;
  Client: TClient;
begin
  for Index := 0 to ClientCount - 1 do
  begin
    Client := Clients[Index];
    if (Client.UnsentSurfaceRelease <> 0) and TrySend(Client, Client.UnsentSurfaceWindow, Client.UnsentSurfaceRelease) then
      Client.UnsentSurfaceRelease := 0;
  end;
end;

function SurfaceReleaseWaitTime: Int64;
var
  Index: LongInt;
begin
  for Index := 0 to ClientCount - 1 do
    if Clients[Index].UnsentSurfaceRelease <> 0 then
      Exit(ResendInterval);
  Result := InfiniteWait;
end;

end.
