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
  The module loader's test module (make module-loader-qemu-test,
  docs/architecture/module-loader.md, "Tests"): its entry says it ran
  and what its initialized data and a table of addresses into its own
  code read after the relocations, so the test sees the module's
  data, read-only data and code were each placed and relocated.
}
unit Drivers.ModuleTest;

{$mode objfpc}

interface

procedure StartModuleTest;

implementation

uses
  Debug.Output;

type
  TModuleTestRoutine = function(Value: LongWord): LongWord;

function AddOne(Value: LongWord): LongWord;
begin
  Result := Value + 1;
end;

function TimesTwo(Value: LongWord): LongWord;
begin
  Result := Value * 2;
end;

const
  Routines: array[0..1] of TModuleTestRoutine = (@AddOne, @TimesTwo);
  Greeting: PChar = 'module-test: the entry ran';

var
  Counter: LongWord = 20;

procedure StartModuleTest;
var
  Index: LongInt;
begin
  for Index := 0 to High(Routines) do
    Counter := Routines[Index](Counter);
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Greeting);
  DebugWrite(', its data reads ');
  DebugWriteDecimal(Counter);
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
