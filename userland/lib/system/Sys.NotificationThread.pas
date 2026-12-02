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
  The notification thread: one thread of the runtime that waits for the
  program's notifications and hands each to the routine its kind is
  routed to, for the units that run handlers on it (Sys.Termination for
  end requests, Sys.TerminalResizes for the terminal's size).

  It starts the first time a kind is routed and runs until the program
  ends. It takes every notification of the program, so a program that
  uses it does not read its notifications itself; a kind routed nowhere
  is dropped. An end request is taken holding its answer back and
  answered once its routine returned: a routine that hangs leaves it
  unanswered, and the system ends the program at the next request after
  the grace period (Sys.Notifications).

  What the program takes from the system (TakeNotifications) stays the
  business of the units routing kinds here.
}
unit Sys.NotificationThread;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

type
  TNotificationRoutine = procedure(const Notification: TAbiNotification);

{ Hands the notifications of Kind (Notification*) to Routine (nil: drops
  them), starting the thread if it has not started yet. False if it
  could not start. }
function RouteNotifications(Kind: LongWord; Routine: TNotificationRoutine): Boolean;

implementation

uses
  Sys.Locks,
  Sys.Notifications,
  Sys.Threads;

const
  HighestRoutedKind = NotificationProcessEndedForMemory;

var
  Routines: array[NotificationEndRequested..HighestRoutedKind] of TNotificationRoutine;
  StartLock: TLock;
  ThreadStarted: Boolean = False;

function RoutineOf(Kind: LongWord): TNotificationRoutine;
begin
  Result := nil;
  if (Kind >= Low(Routines)) and (Kind <= High(Routines)) then
    Result := Routines[Kind];
end;

function WaitForNotifications(Argument: Pointer): LongInt;
var
  Notification: TAbiNotification;
  Routine: TNotificationRoutine;
begin
  SetThreadName('notifications');
  repeat
    if not WaitForNotification(Notification, InfiniteWait, True) then
      Continue;
    Routine := RoutineOf(Notification.Kind);
    if Assigned(Routine) then
      Routine(Notification);
    if Notification.Kind = NotificationEndRequested then
      AnswerEndRequest;
  until False;
  Result := 0;
end;

function StartThreadLocked: Boolean;
var
  Thread: Int64;
begin
  if ThreadStarted then
    Exit(True);
  Thread := CreateThread(@WaitForNotifications, nil);
  if Thread < 0 then
    Exit(False);
  CloseThreadHandle(Thread);
  ThreadStarted := True;
  Result := True;
end;

function RouteNotifications(Kind: LongWord; Routine: TNotificationRoutine): Boolean;
begin
  if (Kind < Low(Routines)) or (Kind > High(Routines)) then
    Exit(False);
  AcquireLock(StartLock);
  Routines[Kind] := Routine;
  Result := StartThreadLocked;
  ReleaseLock(StartLock);
end;

end.
