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
  FillChar and Move as the driver's units use them, over Runtime.Memory
  (the kernel's runtime has no FillChar or Move); the same names on the
  host, where the host test compiles the pure units.
}
unit IntelWireless.Bytes;

{$mode objfpc}

interface

procedure FillChar(var Destination; Count: PtrInt; Value: Byte);
procedure Move(const Source; var Destination; Count: PtrInt);

implementation

uses
  Runtime.Memory;

procedure FillChar(var Destination; Count: PtrInt; Value: Byte);
begin
  if Count > 0 then
    FillMemory(@Destination, Count, Value);
end;

procedure Move(const Source; var Destination; Count: PtrInt);
begin
  if Count > 0 then
    MoveMemory(@Destination, @Source, Count);
end;

end.
