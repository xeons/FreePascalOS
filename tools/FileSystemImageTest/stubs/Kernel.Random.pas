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

{ Host stand-in for the kernel's random numbers (FileSystemImageTest):
  a fixed sequence, so runs repeat. }
unit Kernel.Random;

{$mode objfpc}

interface

procedure FillRandom(Buffer: PByte; Length: QWord);

implementation

var
  State: QWord = $1E3779B97F4A7C15;

procedure FillRandom(Buffer: PByte; Length: QWord);
var
  Index: QWord;
begin
  if Length = 0 then
    Exit;
  for Index := 0 to Length - 1 do
  begin
    State := State xor (State shl 13);
    State := State xor (State shr 7);
    State := State xor (State shl 17);
    Buffer[Index] := Byte(State shr 24);
  end;
end;

end.
