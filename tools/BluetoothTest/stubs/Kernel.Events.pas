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

{ Host stand-in for kernel events (BluetoothTest): one thread, so a
  wait on an event nobody signalled lasts its whole timeout, which moves
  the made-up clock (Kernel.Clock) on. }
unit Kernel.Events;

{$mode objfpc}

interface

type
  TEventKind = (EventKindNotification, EventKindSynchronization, EventKindSemaphore, EventKindMutex);
  TWaitResult = (WaitSignaled, WaitTimedOut, WaitAlerted);

  TEvent = record
    Kind: TEventKind;
    Signaled: Boolean;
  end;

procedure InitializeEvent(out Event: TEvent; Kind: TEventKind; InitiallySignaled: Boolean);
procedure SignalEvent(var Event: TEvent);
procedure ResetEvent(var Event: TEvent);
function WaitForEventWithOptions(var Event: TEvent; TimeoutMilliseconds: QWord; Alertable: Boolean): TWaitResult;

implementation

uses
  Kernel.Clock;

procedure InitializeEvent(out Event: TEvent; Kind: TEventKind; InitiallySignaled: Boolean);
begin
  Event.Kind := Kind;
  Event.Signaled := InitiallySignaled;
end;

procedure SignalEvent(var Event: TEvent);
begin
  Event.Signaled := True;
end;

procedure ResetEvent(var Event: TEvent);
begin
  Event.Signaled := False;
end;

function WaitForEventWithOptions(var Event: TEvent; TimeoutMilliseconds: QWord; Alertable: Boolean): TWaitResult;
begin
  if Event.Signaled then
  begin
    if Event.Kind = EventKindSynchronization then
      Event.Signaled := False;
    Exit(WaitSignaled);
  end;
  Inc(FakeUptimeMilliseconds, TimeoutMilliseconds);
  Result := WaitTimedOut;
end;

end.
