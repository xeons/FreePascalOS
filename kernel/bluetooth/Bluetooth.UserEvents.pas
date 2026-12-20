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
  The events /dev/bluetooth's reader (the Bluetooth service) gets
  (TAbiBluetoothEvent, Abi.Bluetooth.inc): the state changing, devices
  found, questions for the user while pairing, bonds to store,
  connections and profiles coming and going. A ring under a spin lock;
  when the reader falls behind the oldest go (a bond is never among
  them unless 64 more events came since: the service reads at once).
}
unit Bluetooth.UserEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.Events,
  Bluetooth.Definitions;

const
  UserEventSlots = 64;

var
  { Signalled while events wait (the device file's ready event). }
  BluetoothEventsReady: TEvent;

procedure InitializeBluetoothUserEvents;
procedure PostBluetoothEvent(Kind: LongWord; const Address: TBluetoothAddress; AddressType: Byte;
  Status, Value, Flags: LongWord; Text: PChar);
procedure PostBluetoothStateEvent;
procedure PostBluetoothKeyEvent(const Key: TAbiBluetoothKey);
{ Moves up to Capacity events into Buffer; returns how many. }
function TakeBluetoothEvents(Buffer: PAbiBluetoothEvent; Capacity: LongWord): LongWord;
{ Forgets every waiting event (a new reader starts afresh). }
procedure ClearBluetoothEvents;

implementation

uses
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel;

var
  Lock: TSpinLock;
  Ring: array[0..UserEventSlots - 1] of TAbiBluetoothEvent;
  First: LongWord;
  Count: LongWord;
  Dropped: QWord;

procedure InitializeBluetoothUserEvents;
begin
  InitializeSpinLock(Lock);
  InitializeEvent(BluetoothEventsReady, EventKindNotification, False);
end;

procedure Push(const Event: TAbiBluetoothEvent);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Lock);
  if Count = UserEventSlots then
  begin
    First := (First + 1) mod UserEventSlots;
    Dec(Count);
    Inc(Dropped);
  end;
  Ring[(First + Count) mod UserEventSlots] := Event;
  Inc(Count);
  SignalEvent(BluetoothEventsReady);
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure PostBluetoothEvent(Kind: LongWord; const Address: TBluetoothAddress; AddressType: Byte;
  Status, Value, Flags: LongWord; Text: PChar);
var
  Event: TAbiBluetoothEvent;
  Index: Integer;
begin
  ZeroMemory(@Event, SizeOf(Event));
  Event.Kind := Kind;
  Event.Flags := Flags;
  Move(Address[0], Event.Address[0], 6);
  Event.AddressType := AddressType;
  Event.Status := Status;
  Event.Value := Value;
  if Text <> nil then
  begin
    Index := 0;
    while (Text[Index] <> #0) and (Index < BluetoothNameLength - 1) do
    begin
      Event.Text[Index] := Text[Index];
      Inc(Index);
    end;
  end;
  Push(Event);
end;

procedure PostBluetoothStateEvent;
var
  Nowhere: TBluetoothAddress;
begin
  ZeroMemory(@Nowhere, SizeOf(Nowhere));
  PostBluetoothEvent(BluetoothEventState, Nowhere, 0, 0, 0, 0, nil);
end;

procedure PostBluetoothKeyEvent(const Key: TAbiBluetoothKey);
var
  Event: TAbiBluetoothEvent;
begin
  ZeroMemory(@Event, SizeOf(Event));
  Event.Kind := BluetoothEventKeyCreated;
  Move(Key.Address[0], Event.Address[0], 6);
  Event.AddressType := Key.AddressType;
  Event.Key := Key;
  Push(Event);
end;

function TakeBluetoothEvents(Buffer: PAbiBluetoothEvent; Capacity: LongWord): LongWord;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := 0;
  PreviousLevel := AcquireSpinLock(Lock);
  while (Result < Capacity) and (Count > 0) do
  begin
    Buffer[Result] := Ring[First];
    ZeroMemory(@Ring[First], SizeOf(Ring[First]));
    First := (First + 1) mod UserEventSlots;
    Dec(Count);
    Inc(Result);
  end;
  if Count = 0 then
    ResetEvent(BluetoothEventsReady);
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure ClearBluetoothEvents;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Lock);
  ZeroMemory(@Ring, SizeOf(Ring));
  First := 0;
  Count := 0;
  ResetEvent(BluetoothEventsReady);
  ReleaseSpinLock(Lock, PreviousLevel);
end;

end.
