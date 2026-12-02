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
  A process's notification queue: what the system has to tell the
  process (an end request, its terminal's new size), waiting until the
  process reads it.

  The process waits on the queue among its other handles (the
  pseudo-handle NotificationsHandle in CallWaitForHandles), so a
  program's message loop or a shell's prompt hears of a notification
  without polling and without being interrupted at an arbitrary point,
  as a Unix signal would interrupt it. ReadyEvent is a notification
  event kept signaled exactly while something waits, under the queue's
  lock, so a waiter can never miss one or wake for nothing.

  A notification of the same kind and reason as one still waiting is
  merged into it (the newer sender and value win: a terminal's latest
  size), so the queue never holds more than one of each, and a sender
  never has to wait for room or lose what it says.

  Selected holds the Notify* bits the process takes itself; what it does
  not select never reaches the queue (Processes.EndRequests acts for
  it).

  An end request is outstanding from the moment it is queued until the
  process answers it: by taking it, or, when a handler thread takes it
  holding the answer back, by CallAnswerEndRequest once its handlers
  returned. One left outstanding past the grace period means the
  program is not dealing with it (its loop is stuck, a handler hangs):
  PostEndRequest then refuses the next one, and the process is ended
  instead (Processes.EndRequests).
}
unit Processes.NotificationQueue;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Kernel.Events;

const
  { One of each end reason and the terminal's size, with room to spare. }
  NotificationQueueCapacity = 16;

type
  TNotificationQueue = record
    Lock: TSpinLock;
    Entries: array[0..NotificationQueueCapacity - 1] of TAbiNotification;
    Count: LongInt;
    { Signaled while Count > 0. }
    ReadyEvent: TEvent;
    { Notify* bits: what the process takes itself. }
    Selected: LongWord;
    { An end request was queued (at EndRequestQueuedAt, uptime
      milliseconds) and not yet answered. }
    EndRequestOutstanding: Boolean;
    EndRequestQueuedAt: QWord;
  end;
  PNotificationQueue = ^TNotificationQueue;

procedure InitializeNotificationQueue(out Queue: TNotificationQueue);
{ Adds a notification (merged into a waiting one of the same kind and
  reason). Any level up to DispatchLevel. }
procedure PostNotification(var Queue: TNotificationQueue; Kind, Reason: LongWord; SenderProcessId, Value: QWord);
{ Queues an end request for Reason (Now: UptimeMilliseconds), unless
  one has been outstanding for GraceMilliseconds or more: then nothing
  is queued and the result is False. }
function PostEndRequest(var Queue: TNotificationQueue; Reason: LongWord; SenderProcessId: QWord;
  Now, GraceMilliseconds: QWord): Boolean;
{ Takes the oldest notification; False if none waits. An end request
  taken stays outstanding until AnswerEndRequests. }
function TakeNotification(var Queue: TNotificationQueue; out Notification: TAbiNotification): Boolean;
{ The end requests taken so far are answered: the process lives on and
  heard them. Now: UptimeMilliseconds. }
procedure AnswerEndRequests(var Queue: TNotificationQueue; Now: QWord);
{ Sets what the process takes itself; returns what it took before. }
function SelectNotifications(var Queue: TNotificationQueue; Mask: LongWord): LongWord;
{ True if the process takes the notifications of bit NotifyBit (Notify*)
  itself. }
function NotificationIsSelected(var Queue: TNotificationQueue; NotifyBit: LongWord): Boolean;

implementation

uses
  Kernel.PriorityLevel;

procedure InitializeNotificationQueue(out Queue: TNotificationQueue);
begin
  InitializeSpinLock(Queue.Lock);
  Queue.Count := 0;
  Queue.Selected := 0;
  Queue.EndRequestOutstanding := False;
  Queue.EndRequestQueuedAt := 0;
  InitializeEvent(Queue.ReadyEvent, EventKindNotification, False);
end;

{ The place of a waiting notification of the same kind and reason; -1
  for none. }
function IndexOfSameLocked(var Queue: TNotificationQueue; Kind, Reason: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Queue.Count - 1 do
    if (Queue.Entries[Index].Kind = Kind) and (Queue.Entries[Index].Reason = Reason) then
      Exit(Index);
  Result := -1;
end;

{ Whether an end request still waits in the queue. }
function HoldsEndRequestLocked(var Queue: TNotificationQueue): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Queue.Count - 1 do
    if Queue.Entries[Index].Kind = NotificationEndRequested then
      Exit(True);
  Result := False;
end;

{ An end request was answered: the next one still queued (if any) is
  outstanding from now on. }
procedure AnswerEndRequestLocked(var Queue: TNotificationQueue; Now: QWord);
begin
  Queue.EndRequestOutstanding := HoldsEndRequestLocked(Queue);
  Queue.EndRequestQueuedAt := Now;
end;

procedure PostNotificationLocked(var Queue: TNotificationQueue; Kind, Reason: LongWord;
  SenderProcessId, Value: QWord);
var
  Index: LongInt;
begin
  Index := IndexOfSameLocked(Queue, Kind, Reason);
  if (Index < 0) and (Queue.Count < NotificationQueueCapacity) then
  begin
    Index := Queue.Count;
    Inc(Queue.Count);
    Queue.Entries[Index].Kind := Kind;
    Queue.Entries[Index].Reason := Reason;
  end;
  if Index >= 0 then
  begin
    Queue.Entries[Index].SenderProcessId := SenderProcessId;
    Queue.Entries[Index].Value := Value;
    SignalEvent(Queue.ReadyEvent);
  end;
end;

procedure PostNotification(var Queue: TNotificationQueue; Kind, Reason: LongWord; SenderProcessId, Value: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  PostNotificationLocked(Queue, Kind, Reason, SenderProcessId, Value);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function PostEndRequest(var Queue: TNotificationQueue; Reason: LongWord; SenderProcessId: QWord;
  Now, GraceMilliseconds: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Result := not Queue.EndRequestOutstanding or (Now - Queue.EndRequestQueuedAt < GraceMilliseconds);
  if Result then
  begin
    if not Queue.EndRequestOutstanding then
    begin
      Queue.EndRequestOutstanding := True;
      Queue.EndRequestQueuedAt := Now;
    end;
    PostNotificationLocked(Queue, NotificationEndRequested, Reason, SenderProcessId, 0);
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

procedure AnswerEndRequests(var Queue: TNotificationQueue; Now: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  AnswerEndRequestLocked(Queue, Now);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function TakeNotification(var Queue: TNotificationQueue; out Notification: TAbiNotification): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Result := Queue.Count > 0;
  if Result then
  begin
    Notification := Queue.Entries[0];
    for Index := 1 to Queue.Count - 1 do
      Queue.Entries[Index - 1] := Queue.Entries[Index];
    Dec(Queue.Count);
    if Queue.Count = 0 then
      ResetEvent(Queue.ReadyEvent);
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function SelectNotifications(var Queue: TNotificationQueue; Mask: LongWord): LongWord;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Result := Queue.Selected;
  Queue.Selected := Mask;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function NotificationIsSelected(var Queue: TNotificationQueue; NotifyBit: LongWord): Boolean;
begin
  Result := (Queue.Selected and NotifyBit) <> 0;
end;

end.
