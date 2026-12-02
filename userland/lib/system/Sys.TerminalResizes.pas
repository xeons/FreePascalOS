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
  Hearing that the terminal was resized, for a full-screen program that
  lays itself out again (what SIGWINCH tells a Unix program): the
  handler runs on the runtime's notification thread (Sys.NotificationThread)
  with the new size, whenever the terminal's window changes size while
  the program is in its foreground group. It usually just notes the size
  for the program's own loop, or wakes it (an event among the handles
  it waits for).

  One handler at a time; it goes together with Sys.Termination's
  handlers, which use the same thread.
}
unit Sys.TerminalResizes;

{$mode objfpc}

interface

type
  TTerminalResizeHandler = procedure(Rows, Columns: LongInt);

{ Calls Handler with the new size whenever the terminal is resized; nil
  stops it. False if the notification thread could not start. }
function SetTerminalResizeHandler(Handler: TTerminalResizeHandler): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Notifications,
  Sys.NotificationThread;

var
  CurrentHandler: TTerminalResizeHandler = nil;

procedure HearResize(const Notification: TAbiNotification);
var
  Handler: TTerminalResizeHandler;
begin
  Handler := CurrentHandler;
  if Assigned(Handler) then
    Handler(LongInt(Notification.Value shr 16), LongInt(Notification.Value and $FFFF));
end;

function SetTerminalResizeHandler(Handler: TTerminalResizeHandler): Boolean;
begin
  CurrentHandler := Handler;
  if not Assigned(Handler) then
  begin
    LeaveNotifications(NotifyTerminalResized);
    Exit(True);
  end;
  Result := RouteNotifications(NotificationTerminalResized, @HearResize);
  if Result then
    TakeNotifications(NotifyTerminalResized);
end;

end.
