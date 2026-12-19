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
  How many external pointing devices (USB mice and tablets) are
  connected, told in the input events (InputEventPointerDevices) when it
  changes and when a program takes the input: the display server turns
  the touchpad off while there is one, if the user asked for that. A
  PS/2 mouse is not counted: on a laptop that is the built-in pointing
  device (or the keyboard controller's emulation of one).
}
unit Io.PointerDevices;

{$mode objfpc}

interface

procedure NotePointerDeviceArrived;
procedure NotePointerDeviceGone;
{ Sends the count (the input was just taken). }
procedure AnnouncePointerDevices;
function ExternalPointerDeviceCount: LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Abi.SystemCalls,
  Io.InputEvents;

var
  Count: Int64;

function ExternalPointerDeviceCount: LongInt;
begin
  Result := LongInt(Count);
end;

procedure AnnouncePointerDevices;
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventPointerDevices;
  Event.Code := LongWord(ExternalPointerDeviceCount);
  AddInputEvent(Event);
end;

procedure NotePointerDeviceArrived;
begin
  AtomicIncrement(Count);
  AnnouncePointerDevices;
end;

procedure NotePointerDeviceGone;
begin
  if AtomicDecrement(Count) < 0 then
    AtomicIncrement(Count);
  AnnouncePointerDevices;
end;

end.
