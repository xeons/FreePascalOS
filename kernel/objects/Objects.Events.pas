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
  Event objects: events (Kernel.Events) that programs create, set, reset
  and wait on through handles.

  A manual reset event stays signaled until reset and releases every
  waiter (a notification event); an automatic reset event releases one
  waiter and resets itself (a synchronization event).

  A kernel part waiting on an event a program sets may give it a set
  routine: run in the setting thread, at passive level, before the
  event is set, so that what the event announces is taken at once,
  without waking the waiter first (a relay takes its driver's
  completions in the host's own call: Relay.Requests). The waiter is
  woken all the same, for whatever else it does.
}
unit Objects.Events;

{$mode objfpc}

interface

uses
  Kernel.Events;

type
  TEventSetRoutine = procedure(Context: Pointer);

  PEventObject = ^TEventObject;
  TEventObject = record
    Event: TEvent;
    { nil for none. Context is set once, before the routine, and kept;
      the routine may be taken away at any time (a setter that read it
      just before still runs it: it must cope). }
    SetRoutine: TEventSetRoutine;
    SetContext: Pointer;
  end;

procedure InitializeEventObjects;
{ A new event object with one reference (the caller's); nil if memory
  ran out. }
function CreateEventObject(ManualReset, Signaled: Boolean): PEventObject;

implementation

uses
  Abi.SystemCalls,
  Objects.Manager;

var
  EventObjectType: TObjectType;

procedure InitializeEventObjects;
begin
  RegisterObjectType(EventObjectType, 'Event', SizeOf(TEventObject), nil);
  SetObjectTypeOpenKind(EventObjectType, HandleKindEvent);
end;

function CreateEventObject(ManualReset, Signaled: Boolean): PEventObject;
begin
  Result := PEventObject(CreateObject(EventObjectType, nil));
  if Result = nil then
    Exit;
  Result^.SetRoutine := nil;
  Result^.SetContext := nil;
  if ManualReset then
    InitializeEvent(Result^.Event, EventKindNotification, Signaled)
  else
    InitializeEvent(Result^.Event, EventKindSynchronization, Signaled);
end;

end.
