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
  Where the input switches stand (InputSwitch*: the lid, the adapter,
  tablet mode, the dock), for /dev/events (Io.InputEvents): each
  switch's last value and the device (input source) that set it, told
  to a new reader as evdev's EVIOCGSW tells the state at open, and
  forgotten when that device goes. A device going while a switch of it
  is on (tablet mode 1) is as Linux's clients take a switch device that
  vanished: the switch off, so the reader gets a last event of 0
  (ForgetSwitchSource says which).

  Plain Pascal, no locks of its own (the caller's lock keeps it; any
  level): host tested by tools/LaptopPlatformTest.
}
unit Io.SwitchStates;

{$mode objfpc}

interface

const
  SwitchStateCodes = 8;

type
  TSwitchStates = record
    { -1: never set (or forgotten). }
    Values: array[0..SwitchStateCodes - 1] of LongInt;
    Sources: array[0..SwitchStateCodes - 1] of Word;
  end;

procedure InitializeSwitchStates(out States: TSwitchStates);
{ Switch Code set to Value by Source; codes past the table ignored. }
procedure NoteSwitch(var States: TSwitchStates; Code: LongWord; Source: Word; Value: LongInt);
{ Its last value, -1 if none. }
function SwitchValue(constref States: TSwitchStates; Code: LongWord): LongInt;
function SwitchSource(constref States: TSwitchStates; Code: LongWord): Word;
{ Source is gone: its switches are forgotten. The result has bit Code
  set for each of them that was on (not 0): the reader is to hear it
  turned off. }
function ForgetSwitchSource(var States: TSwitchStates; Source: Word): LongWord;

implementation

procedure InitializeSwitchStates(out States: TSwitchStates);
var
  Code: LongWord;
begin
  for Code := 0 to SwitchStateCodes - 1 do
  begin
    States.Values[Code] := -1;
    States.Sources[Code] := 0;
  end;
end;

procedure NoteSwitch(var States: TSwitchStates; Code: LongWord; Source: Word; Value: LongInt);
begin
  if Code >= SwitchStateCodes then
    Exit;
  States.Sources[Code] := Source;
  States.Values[Code] := Value;
end;

function SwitchValue(constref States: TSwitchStates; Code: LongWord): LongInt;
begin
  if Code >= SwitchStateCodes then
    Exit(-1);
  Result := States.Values[Code];
end;

function SwitchSource(constref States: TSwitchStates; Code: LongWord): Word;
begin
  if Code >= SwitchStateCodes then
    Exit(0);
  Result := States.Sources[Code];
end;

function ForgetSwitchSource(var States: TSwitchStates; Source: Word): LongWord;
var
  Code: LongWord;
begin
  Result := 0;
  for Code := 0 to SwitchStateCodes - 1 do
    if (States.Values[Code] >= 0) and (States.Sources[Code] = Source) then
    begin
      if States.Values[Code] <> 0 then
        Result := Result or (LongWord(1) shl Code);
      States.Values[Code] := -1;
    end;
end;

end.
