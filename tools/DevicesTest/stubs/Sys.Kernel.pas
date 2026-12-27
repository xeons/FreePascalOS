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
  The host test's stand-in for libsystem's Sys.Kernel: only what the
  device pages' units call (Devices.HardwareErrors). There is no kernel
  on the host: every open fails, so the pages say nothing of hardware
  errors.
}
unit Sys.Kernel;

{$mode objfpc}{$H+}

interface

function KernelOpen(Path: PChar; Flags: LongWord): Int64;
function KernelClose(Handle: Int64): Int64;
function KernelControlHandleWithData(Handle: Int64; Request: QWord; Data: Pointer; ByteCount: QWord;
  Direction: LongWord): Int64;

implementation

uses
  Abi.SystemCalls;

function KernelOpen(Path: PChar; Flags: LongWord): Int64;
begin
  Result := -ErrorNotFound;
end;

function KernelClose(Handle: Int64): Int64;
begin
  Result := 0;
end;

function KernelControlHandleWithData(Handle: Int64; Request: QWord; Data: Pointer; ByteCount: QWord;
  Direction: LongWord): Int64;
begin
  Result := -ErrorNotFound;
end;

end.
