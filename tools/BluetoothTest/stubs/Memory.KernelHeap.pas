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

{ Host stand-in for the kernel heap (BluetoothTest). }
unit Memory.KernelHeap;

{$mode objfpc}

interface

function AllocateKernelMemory(ByteCount: QWord): Pointer;
function AllocateZeroedKernelMemory(ByteCount: QWord): Pointer;
procedure FreeKernelMemory(Block: Pointer);

implementation

function AllocateKernelMemory(ByteCount: QWord): Pointer;
begin
  Result := GetMem(ByteCount);
end;

function AllocateZeroedKernelMemory(ByteCount: QWord): Pointer;
begin
  Result := AllocMem(ByteCount);
end;

procedure FreeKernelMemory(Block: Pointer);
begin
  FreeMem(Block);
end;

end.
