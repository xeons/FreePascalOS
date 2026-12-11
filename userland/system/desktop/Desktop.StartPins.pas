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
  The programs pinned to the top of the Start menu, as a list of
  commands: pinning one (at a place, as a drop does), unpinning it and
  moving it (dragged along the list). Plain values, checked on the host
  (tools/ShellTest).
}
unit Desktop.StartPins;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

function IndexOfPin(const Pins: TStringArray; const Command: string): LongInt;
{ Command pinned at Place (clamped; the end for -1); one already pinned
  is moved there. }
procedure PinAt(var Pins: TStringArray; const Command: string; Place: LongInt);
procedure Unpin(var Pins: TStringArray; const Command: string);
{ The pin at From put at Destination (the place it ends up in). }
procedure MovePin(var Pins: TStringArray; From, Destination: LongInt);

implementation

function IndexOfPin(const Pins: TStringArray; const Command: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Pins) do
    if Pins[Index] = Command then
      Exit(Index);
  Result := -1;
end;

procedure PinAt(var Pins: TStringArray; const Command: string; Place: LongInt);
var
  Index: LongInt;
begin
  if Command = '' then
    Exit;
  Index := IndexOfPin(Pins, Command);
  if Index >= 0 then
  begin
    MovePin(Pins, Index, Place);
    Exit;
  end;
  if (Place < 0) or (Place > Length(Pins)) then
    Place := Length(Pins);
  Insert(Command, Pins, Place);
end;

procedure Unpin(var Pins: TStringArray; const Command: string);
var
  Index: LongInt;
begin
  Index := IndexOfPin(Pins, Command);
  if Index >= 0 then
    Delete(Pins, Index, 1);
end;

procedure MovePin(var Pins: TStringArray; From, Destination: LongInt);
var
  Command: string;
begin
  if (From < 0) or (From > High(Pins)) then
    Exit;
  if (Destination < 0) or (Destination > High(Pins)) then
    Destination := High(Pins);
  if From = Destination then
    Exit;
  Command := Pins[From];
  Delete(Pins, From, 1);
  Insert(Command, Pins, Destination);
end;

end.
