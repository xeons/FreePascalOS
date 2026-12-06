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
  The queues of wireless events user mode reads (CallReadWirelessEvent):
  one per adapter, read by the wireless service, and the simulator's,
  read by the simulated access points. A queue holds at most
  EventQueueCapacity events; when it is full the oldest is dropped (and
  counted), so a reader that stopped never holds frames back.

  Each queue has an event object, signaled while events wait: a reader
  waits on it in CallReadWirelessEvent, and WirelessWatchEvents hands out
  handles to it for programs that wait on several things at once.
  Queues are guarded by a spin lock of their own: events are posted at
  passive level by the wireless thread and the system calls, and at
  dispatch level by the simulated radio.
}
unit Wireless.EventQueues;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Objects.Events;

const
  EventQueueCapacity = 48;

type
  { The fields of TAbiWirelessEvent before its data. }
  TWirelessEventHeader = record
    Kind: LongWord;
    AdapterIndex: LongWord;
    Status: LongWord;
    Flags: LongWord;
    Frequency: LongWord;
    SignalDbm: LongInt;
    Bssid: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    DataLength: LongWord;
  end;

  PWirelessEventQueue = ^TWirelessEventQueue;
  TWirelessEventQueue = record
    Lock: TSpinLock;
    Events: PAbiWirelessEvent;
    First: Integer;
    Count: Integer;
    Dropped: QWord;
    { Signaled while Count > 0 (manual reset). }
    Ready: PEventObject;
  end;

{ False if memory ran out. }
function InitializeEventQueue(var Queue: TWirelessEventQueue): Boolean;
{ Adds an event; Data (DataLength bytes, cut to the capacity) after the
  header fields given in Event. }
procedure PostEvent(var Queue: TWirelessEventQueue; const Header: TWirelessEventHeader; Data: PByte;
  DataLength: LongWord);
{ Takes the oldest event into Event; False if there is none. }
function TakeEvent(var Queue: TWirelessEventQueue; out Event: TAbiWirelessEvent): Boolean;
procedure ClearEventQueue(var Queue: TWirelessEventQueue);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Kernel.Events;

function InitializeEventQueue(var Queue: TWirelessEventQueue): Boolean;
begin
  Queue.First := 0;
  Queue.Count := 0;
  Queue.Dropped := 0;
  Queue.Events := PAbiWirelessEvent(AllocateZeroedKernelMemory(EventQueueCapacity * SizeOf(TAbiWirelessEvent)));
  Queue.Ready := CreateEventObject(True, False);
  Result := (Queue.Events <> nil) and (Queue.Ready <> nil);
end;

procedure PostEvent(var Queue: TWirelessEventQueue; const Header: TWirelessEventHeader; Data: PByte;
  DataLength: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Slot: PAbiWirelessEvent;
begin
  if Queue.Events = nil then
    Exit;
  if DataLength > WirelessEventDataCapacity then
    DataLength := WirelessEventDataCapacity;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  if Queue.Count = EventQueueCapacity then
  begin
    Queue.First := (Queue.First + 1) mod EventQueueCapacity;
    Dec(Queue.Count);
    Inc(Queue.Dropped);
  end;
  Slot := @Queue.Events[(Queue.First + Queue.Count) mod EventQueueCapacity];
  CopyMemory(Slot, @Header, WirelessEventHeaderBytes);
  Slot^.DataLength := DataLength;
  if DataLength > 0 then
    CopyMemory(@Slot^.Data[0], Data, DataLength);
  Inc(Queue.Count);
  SignalEvent(Queue.Ready^.Event);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function TakeEvent(var Queue: TWirelessEventQueue; out Event: TAbiWirelessEvent): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: PAbiWirelessEvent;
begin
  Result := False;
  if Queue.Events = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  if Queue.Count > 0 then
  begin
    Slot := @Queue.Events[Queue.First];
    CopyMemory(@Event, Slot, WirelessEventHeaderBytes + Slot^.DataLength);
    Queue.First := (Queue.First + 1) mod EventQueueCapacity;
    Dec(Queue.Count);
    Result := True;
  end;
  if Queue.Count = 0 then
    ResetEvent(Queue.Ready^.Event);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

procedure ClearEventQueue(var Queue: TWirelessEventQueue);
var
  PreviousLevel: TPriorityLevel;
begin
  if Queue.Events = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Queue.First := 0;
  Queue.Count := 0;
  ResetEvent(Queue.Ready^.Event);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

end.
