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
  Termination handlers: a program hears that it is asked to end - Ctrl-C
  on its terminal (an interrupt), kill or the system (terminate), its
  terminal going away (a hang-up) - and tidies up before it ends: writes
  out what it must, removes its run files, tells its children, then ends
  with a status of its own (Halt, which runs the unit finalizations and
  flushes the output).

  Handlers run on the runtime's notification thread
  (Sys.NotificationThread), never in the middle of another thread's
  work, so they may do anything a thread may: take locks, write files,
  wait. The newest handler of a kind runs first; one that returns True
  dealt with the request (the program carries on, or it arranged its own
  end), one that returns False passes it to the next. When none dealt
  with it the program ends with the request's usual status (130 for an
  interrupt, 143 to terminate, 129 for a hang-up), through Halt.

  A kind with no handler is left to the system, which ends the program
  at once with that status, as for any program. The system stays in
  charge either way: a forced end (kill -9, the task manager's End now,
  CallTerminateProcess) ends the program whatever its handlers do, and a
  handler that has not returned within the grace period
  (EndRequestGraceMilliseconds) does not keep the next request for the
  program (a second Ctrl-C, a second kill) from ending it at once.

  The same requests on other systems: SIGINT, SIGTERM and SIGHUP handlers
  (fpSignal) on Unix, SetConsoleCtrlHandler's CTRL_C_EVENT,
  CTRL_CLOSE_EVENT and CTRL_SHUTDOWN_EVENT on Windows; the handler there
  runs on a thread of its own too, and returns True when it handled the
  event. A program with a wait loop of its own (a message loop, a
  shell's prompt) can instead take the notifications itself
  (Sys.Notifications), but not both.
}
unit Sys.Termination;

{$mode objfpc}

interface

type
  TTerminationKind = (
    { Ctrl-C on the program's terminal. }
    TerminationInterrupt,
    { kill, the task manager, a service being stopped, the shutdown,
      logging off. }
    TerminationTerminate,
    { The program's terminal went away (its window closed). }
    TerminationHangUp);
  TTerminationKinds = set of TTerminationKind;

  TTerminationRequest = record
    Kind: TTerminationKind;
    { The EndReason* it came with (TerminationTerminate has four). }
    Reason: LongWord;
    { The process that asked; 0 for the system (a terminal, the
      shutdown). }
    SenderProcessId: QWord;
  end;

  { True if it dealt with the request; False passes it on. }
  TTerminationHandler = function(const Request: TTerminationRequest): Boolean;
  TTerminationMethod = function(const Request: TTerminationRequest): Boolean of object;

const
  AllTerminationKinds = [Low(TTerminationKind)..High(TTerminationKind)];
  { How many handlers may be added at once. }
  TerminationHandlerCapacity = 32;

{ Adds a handler for the requests of Kinds; False if there are too many
  or the notification thread could not start (the requests are then
  left to the system). }
function AddTerminationHandler(Handler: TTerminationHandler;
  Kinds: TTerminationKinds = AllTerminationKinds): Boolean; overload;
function AddTerminationHandler(Handler: TTerminationMethod;
  Kinds: TTerminationKinds = AllTerminationKinds): Boolean; overload;
{ The same for the requests of the reasons in ReasonMask (NotifyEnd*
  bits), finer than kinds. }
function AddEndReasonHandler(Handler: TTerminationHandler; ReasonMask: LongWord): Boolean;
{ Removes the handler (every time it was added); a kind left without a
  handler goes back to the system. }
procedure RemoveTerminationHandler(Handler: TTerminationHandler); overload;
procedure RemoveTerminationHandler(Handler: TTerminationMethod); overload;

{ The kind of a request for Reason (EndReason*). }
function TerminationKindOf(Reason: LongWord): TTerminationKind;
{ The NotifyEnd* bits of the reasons of Kinds. }
function EndReasonMaskOf(Kinds: TTerminationKinds): LongWord;
{ "interrupt", "terminate", "hang-up". }
function TerminationKindName(Kind: TTerminationKind): PChar;

implementation

uses
  Abi.SystemCalls,
  Sys.Locks,
  Sys.Notifications,
  Sys.NotificationThread;

type
  THandlerEntry = record
    { Notify* bits of the reasons it takes; 0 for a free place. }
    ReasonMask: LongWord;
    Plain: TTerminationHandler;
    Method: TTerminationMethod;
  end;
  THandlerTable = array[0..TerminationHandlerCapacity - 1] of THandlerEntry;

var
  Handlers: THandlerTable;
  HandlersLock: TLock;

function TerminationKindOf(Reason: LongWord): TTerminationKind;
begin
  case Reason of
    EndReasonInterrupt: Result := TerminationInterrupt;
    EndReasonHangUp: Result := TerminationHangUp;
  else
    Result := TerminationTerminate;
  end;
end;

function EndReasonMaskOf(Kinds: TTerminationKinds): LongWord;
begin
  Result := 0;
  if TerminationInterrupt in Kinds then
    Result := Result or NotifyEndInterrupt;
  if TerminationTerminate in Kinds then
    Result := Result or NotifyEndRequests;
  if TerminationHangUp in Kinds then
    Result := Result or NotifyEndHangUp;
end;

function TerminationKindName(Kind: TTerminationKind): PChar;
begin
  case Kind of
    TerminationInterrupt: Result := 'interrupt';
    TerminationTerminate: Result := 'terminate';
  else
    Result := 'hang-up';
  end;
end;

{ Every reason some handler takes. HandlersLock held. }
function TakenReasonsLocked: LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(Handlers) do
    Result := Result or Handlers[Index].ReasonMask;
end;

{ Tells the system what the handlers take now, given what they took
  before. HandlersLock held. }
procedure TakeReasonsLocked(Before: LongWord);
var
  After: LongWord;
begin
  After := TakenReasonsLocked;
  if (After and not Before) <> 0 then
    TakeNotifications(After and not Before);
  if (Before and not After) <> 0 then
    LeaveNotifications(Before and not After);
end;

{ Runs the handlers for Request, newest first, until one deals with it. }
function RunHandlers(const Request: TTerminationRequest; ReasonBit: LongWord): Boolean;
var
  Snapshot: THandlerTable;
  Index: LongInt;
begin
  AcquireLock(HandlersLock);
  Snapshot := Handlers;
  ReleaseLock(HandlersLock);
  for Index := High(Snapshot) downto 0 do
  begin
    if (Snapshot[Index].ReasonMask and ReasonBit) = 0 then
      Continue;
    if Assigned(Snapshot[Index].Plain) and Snapshot[Index].Plain(Request) then
      Exit(True);
    if Assigned(Snapshot[Index].Method) and Snapshot[Index].Method(Request) then
      Exit(True);
  end;
  Result := False;
end;

procedure HearEndRequest(const Notification: TAbiNotification);
var
  Request: TTerminationRequest;
begin
  Request.Kind := TerminationKindOf(Notification.Reason);
  Request.Reason := Notification.Reason;
  Request.SenderProcessId := Notification.SenderProcessId;
  if not RunHandlers(Request, LongWord(1) shl Notification.Reason) then
    Halt(EndStatusOf(Notification.Reason));
end;

function AddEntry(const Entry: THandlerEntry): Boolean;
var
  Index: LongInt;
  Before: LongWord;
begin
  if Entry.ReasonMask = 0 then
    Exit(False);
  if not RouteNotifications(NotificationEndRequested, @HearEndRequest) then
    Exit(False);
  Result := False;
  AcquireLock(HandlersLock);
  Before := TakenReasonsLocked;
  { The handlers are kept together in the order they came (the
    newest, last, runs first): the first free place ends them. }
  for Index := 0 to High(Handlers) do
    if Handlers[Index].ReasonMask = 0 then
    begin
      Handlers[Index] := Entry;
      Result := True;
      Break;
    end;
  if Result then
    TakeReasonsLocked(Before);
  ReleaseLock(HandlersLock);
end;

function AddEndReasonHandler(Handler: TTerminationHandler; ReasonMask: LongWord): Boolean;
var
  Entry: THandlerEntry;
begin
  Entry.ReasonMask := ReasonMask and (NotifyEndRequests or NotifyEndHangUp or NotifyEndInterrupt);
  Entry.Plain := Handler;
  Entry.Method := nil;
  Result := Assigned(Handler) and AddEntry(Entry);
end;

function AddTerminationHandler(Handler: TTerminationHandler; Kinds: TTerminationKinds): Boolean;
begin
  Result := AddEndReasonHandler(Handler, EndReasonMaskOf(Kinds));
end;

function AddTerminationHandler(Handler: TTerminationMethod; Kinds: TTerminationKinds): Boolean;
var
  Entry: THandlerEntry;
begin
  Entry.ReasonMask := EndReasonMaskOf(Kinds);
  Entry.Plain := nil;
  Entry.Method := Handler;
  Result := Assigned(Handler) and AddEntry(Entry);
end;

{ Removes the entries Matches picks, closing the gaps so the order of
  the rest stays as it was. }
type
  TEntryMatch = function(const Entry: THandlerEntry; Data: Pointer): Boolean;

procedure RemoveEntries(Matches: TEntryMatch; Data: Pointer);
var
  Index: LongInt;
  Kept: LongInt;
  Before: LongWord;
begin
  AcquireLock(HandlersLock);
  Before := TakenReasonsLocked;
  Kept := 0;
  for Index := 0 to High(Handlers) do
    if (Handlers[Index].ReasonMask <> 0) and not Matches(Handlers[Index], Data) then
    begin
      Handlers[Kept] := Handlers[Index];
      Inc(Kept);
    end;
  for Index := Kept to High(Handlers) do
    Handlers[Index].ReasonMask := 0;
  TakeReasonsLocked(Before);
  ReleaseLock(HandlersLock);
end;

function IsPlainHandler(const Entry: THandlerEntry; Data: Pointer): Boolean;
begin
  Result := Pointer(Entry.Plain) = Data;
end;

function IsMethodHandler(const Entry: THandlerEntry; Data: Pointer): Boolean;
begin
  Result := (TMethod(Entry.Method).Code = PMethod(Data)^.Code) and
    (TMethod(Entry.Method).Data = PMethod(Data)^.Data);
end;

procedure RemoveTerminationHandler(Handler: TTerminationHandler);
begin
  RemoveEntries(@IsPlainHandler, Pointer(Handler));
end;

procedure RemoveTerminationHandler(Handler: TTerminationMethod);
var
  Wanted: TMethod;
begin
  Wanted := TMethod(Handler);
  RemoveEntries(@IsMethodHandler, @Wanted);
end;

end.
