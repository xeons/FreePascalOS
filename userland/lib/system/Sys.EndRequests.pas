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
  A handler for end requests, for programs with no loop of their own
  to wait in (a service that sleeps, computes or blocks in reads):
  HandleEndRequests takes the requests of a mask (Sys.Notifications)
  and calls the handler for each on the runtime's notification thread.
  The handler tidies up - writes out what it must, tells its children -
  and usually ends the program (Halt, which runs the unit finalizations
  and flushes the output in that thread); if it returns, the program
  carries on.

  This is the older, single-handler form of Sys.Termination, which it
  goes through; new programs use AddTerminationHandler there. A program
  with its own wait (a message loop, the shell's prompt) includes
  NotificationsHandle in that wait instead.
}
unit Sys.EndRequests;

{$mode objfpc}

interface

type
  { Reason: EndReason*; SenderProcessId: who asked (0: the system). }
  TEndRequestHandler = procedure(Reason: LongWord; SenderProcessId: QWord);

{ Takes the end requests of Mask (NotifyEnd* bits) and calls Handler for
  each from the notification thread. False if the thread could not
  start (the requests are then left to the system). Called once. }
function HandleEndRequests(Handler: TEndRequestHandler; Mask: LongWord): Boolean;

implementation

uses
  Sys.Termination;

var
  CurrentHandler: TEndRequestHandler = nil;

function CallCurrentHandler(const Request: TTerminationRequest): Boolean;
begin
  CurrentHandler(Request.Reason, Request.SenderProcessId);
  Result := True;
end;

function HandleEndRequests(Handler: TEndRequestHandler; Mask: LongWord): Boolean;
begin
  CurrentHandler := Handler;
  Result := AddEndReasonHandler(@CallCurrentHandler, Mask);
end;

end.
