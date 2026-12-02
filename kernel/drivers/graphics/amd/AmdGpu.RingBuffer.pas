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
  The arithmetic of an AMD GPU command ring (the PSP's, the CP's gfx and
  compute rings, SDMA's, MES's): a power-of-two ring of dwords, a write
  pointer that counts on (64 bits: what the doorbell and the write-back
  word are given on these chips) and the engine's read pointer, which it
  reports wrapped; the room left (one dword always stays free, so a full
  ring is not mistaken for an empty one); the NOP padding a submission
  ends with so that the next starts aligned (the CP fetches in 8-dword
  blocks: align_mask). Pure, tested on the host.

  After Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_ring.c (amdgpu_ring_alloc,
  amdgpu_ring_commit, amdgpu_ring_write's wrap), which carries this
  notice:

  Copyright 2008 Advanced Micro Devices, Inc.
  Copyright 2008 Red Hat Inc.
  Copyright 2009 Jerome Glisse.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.RingBuffer;

{$mode objfpc}

interface

type
  TAmdRingState = record
    { Dwords, a power of two. }
    SizeDwords: LongWord;
    { A submission ends on a multiple of AlignMask + 1 dwords. }
    AlignMask: LongWord;
    { Dwords written and read since the ring started. }
    WritePointer: QWord;
    ReadPointer: QWord;
  end;

procedure InitializeRingState(out Ring: TAmdRingState; SizeDwords, AlignMask: LongWord);
{ The dwords that may be written now. }
function RingRoom(constref Ring: TAmdRingState): LongWord;
function RingFits(constref Ring: TAmdRingState; Dwords: LongWord): Boolean;
{ Dwords were written (the write pointer moves on). }
procedure RingAdvance(var Ring: TAmdRingState; Dwords: LongWord);
{ The engine read Dwords more. }
procedure RingConsumed(var Ring: TAmdRingState; Dwords: LongWord);
{ The engine's read pointer as it reports it (dwords, wrapped at any
  power of two at least the ring's size): the 64-bit read pointer is
  worked out from the write pointer. }
procedure RingSetHardwareReadPointer(var Ring: TAmdRingState; HardwareReadPointer: LongWord);
{ The NOPs that align the write pointer. }
function RingPaddingToAlign(constref Ring: TAmdRingState): LongWord;
{ The index into the ring of a pointer. }
function RingSlot(constref Ring: TAmdRingState; Pointer_: QWord): LongWord;

implementation

procedure InitializeRingState(out Ring: TAmdRingState; SizeDwords, AlignMask: LongWord);
begin
  Ring.SizeDwords := SizeDwords;
  Ring.AlignMask := AlignMask;
  Ring.WritePointer := 0;
  Ring.ReadPointer := 0;
end;

function RingRoom(constref Ring: TAmdRingState): LongWord;
var
  Used: QWord;
begin
  Used := Ring.WritePointer - Ring.ReadPointer;
  if Used >= Ring.SizeDwords then
    Exit(0);
  Result := Ring.SizeDwords - 1 - LongWord(Used);
end;

function RingFits(constref Ring: TAmdRingState; Dwords: LongWord): Boolean;
begin
  Result := Dwords <= RingRoom(Ring);
end;

procedure RingAdvance(var Ring: TAmdRingState; Dwords: LongWord);
begin
  Ring.WritePointer := Ring.WritePointer + Dwords;
end;

procedure RingConsumed(var Ring: TAmdRingState; Dwords: LongWord);
begin
  Ring.ReadPointer := Ring.ReadPointer + Dwords;
  if Ring.ReadPointer > Ring.WritePointer then
    Ring.ReadPointer := Ring.WritePointer;
end;

procedure RingSetHardwareReadPointer(var Ring: TAmdRingState; HardwareReadPointer: LongWord);
var
  Behind: LongWord;
begin
  { How far the engine is behind the writer, within the ring. }
  Behind := (LongWord(Ring.WritePointer) - HardwareReadPointer) and (Ring.SizeDwords - 1);
  Ring.ReadPointer := Ring.WritePointer - Behind;
end;

function RingPaddingToAlign(constref Ring: TAmdRingState): LongWord;
begin
  Result := (Ring.AlignMask + 1 - (LongWord(Ring.WritePointer) and Ring.AlignMask)) and Ring.AlignMask;
end;

function RingSlot(constref Ring: TAmdRingState; Pointer_: QWord): LongWord;
begin
  Result := LongWord(Pointer_) and (Ring.SizeDwords - 1);
end;

end.
