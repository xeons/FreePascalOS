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
  The floating point and vector registers of a thread that is sent into
  its exception or signal dispatcher.

  The dispatcher and the handler it calls are ordinary code that uses
  those registers (a memcpy, a printf), and the interrupted code may be
  anywhere - in the middle of a loop that keeps values in XMM or V
  registers, or a Java method a safepoint stops. So, as on other
  systems, the kernel writes the registers' image on the user stack
  beside the record (the record's FloatingPointState names it), and the
  way back (CallReturnFromSignal, CallContinueWithState) loads them from
  there, possibly changed by the handler.

  The registers are live in the processor while the thread runs in the
  kernel (they are saved and loaded at every thread switch,
  Kernel.Scheduler), so the image is taken from the processor and put
  back into it.
}
unit Processes.FloatingPointRecords;

{$mode objfpc}

interface

const
  { The image's alignment on the user stack (the size of a cache line;
    FXSAVE needs 16). }
  FloatingPointStateAlignment = 64;

{ Where the image goes below Top: AbiFloatingPointStateSize bytes,
  aligned. }
function FloatingPointStateAddressBelow(Top: QWord): QWord;

{ Writes the calling thread's floating point and vector registers at
  Address. ErrorNone, or the copy's error. Needs interrupts enabled (the
  stack page may have to be brought in). }
function WriteFloatingPointState(Address: QWord): LongInt;

{ Loads the calling thread's floating point and vector registers from
  the image at Address (nothing for 0). Control and status bits the
  processor does not have are cleared first. }
function LoadFloatingPointState(Address: QWord): LongInt;

implementation

uses
  Abi.SystemCalls,
  Kernel.Arch.ContextSwitch,
  Processes.Arch.UserContext,
  Processes.UserAccess;

type
  { An image in kernel memory, aligned for FXSAVE and FXRSTOR. }
  TFloatingPointBuffer = record
    Bytes: array[0..AbiFloatingPointStateSize + FloatingPointStateAlignment - 1] of Byte;
  end;

function AlignedImage(var Buffer: TFloatingPointBuffer): Pointer;
begin
  Result := Pointer((PtrUInt(@Buffer.Bytes[0]) + FloatingPointStateAlignment - 1) and
    not PtrUInt(FloatingPointStateAlignment - 1));
end;

function FloatingPointStateAddressBelow(Top: QWord): QWord;
begin
  Result := (Top - AbiFloatingPointStateSize) and not QWord(FloatingPointStateAlignment - 1);
end;

function WriteFloatingPointState(Address: QWord): LongInt;
var
  Buffer: TFloatingPointBuffer;
  Image: Pointer;
begin
  Image := AlignedImage(Buffer);
  ArchSaveFpuState(Image);
  Result := CopyToUser(Address, Image, AbiFloatingPointStateSize);
end;

function LoadFloatingPointState(Address: QWord): LongInt;
var
  Buffer: TFloatingPointBuffer;
  Image: Pointer;
begin
  if Address = 0 then
    Exit(ErrorNone);
  Image := AlignedImage(Buffer);
  Result := CopyFromUser(Image, Address, AbiFloatingPointStateSize);
  if Result <> ErrorNone then
    Exit;
  SanitizeFloatingPointState(Image);
  ArchRestoreFpuState(Image);
end;

end.
