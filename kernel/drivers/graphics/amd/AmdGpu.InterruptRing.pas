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
  The arithmetic of the AMD GPU's interrupt handler ring (IH; docs/
  Graphics.md, "Interrupts"): a power-of-two ring of 32-byte entries the
  IH writes and the driver reads, both pointers in bytes; the write
  pointer's overflow bit (the IH caught up with the reader: entries were
  overwritten), from which the reader restarts at the oldest entry not
  overwritten; and an entry's fields (client, source, ring, VMID, PASID,
  timestamp, the source's data). Pure, tested on the host.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_ih.c
  (amdgpu_ih_decode_iv_helper) and navi10_ih.c (navi10_ih_get_wptr),
  which carry this notice:

  Copyright 2014 Advanced Micro Devices, Inc.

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
unit AmdGpu.InterruptRing;

{$mode objfpc}

interface

const
  AmdInterruptEntryBytes = 32;
  { IH_RB_WPTR's overflow bit. }
  AmdInterruptWriteOverflow = $00000001;

  { Interrupt clients (soc15_ih_clientid.h) the driver handles. }
  AmdInterruptClientGrbmCp = $14;
  AmdInterruptClientDcn = $04;
  AmdInterruptClientSdma0 = $08;
  AmdInterruptClientSdma1 = $09;
  AmdInterruptClientVmc = $12;
  AmdInterruptClientUtcl2 = $1B;
  AmdInterruptClientMp0 = $1E;
  AmdInterruptClientMp1 = $1F;
  AmdInterruptClientIh = $00;

type
  { One entry (amdgpu_iv_entry). }
  TAmdInterruptEntry = record
    Client: Byte;
    Source: Byte;
    Ring: Byte;
    Vmid: Byte;
    VmidFromSource: Boolean;
    Timestamp: QWord;
    TimestampFromSource: Boolean;
    Pasid: Word;
    Node: Byte;
    Data: array[0..3] of LongWord;
  end;

{ Whether Bytes is a ring size the IH takes: a power of two from 4 KiB
  to 256 KiB (IH_RB_CNTL's RB_SIZE is log2 of the dwords). }
function InterruptRingSizeIsValid(Bytes: LongWord): Boolean;
{ RB_SIZE's value for a ring of Bytes. }
function InterruptRingSizeField(Bytes: LongWord): LongWord;

{ The write pointer read from the write-back word or the register, made
  into a byte offset; Overflowed tells whether the IH wrapped onto
  unread entries, and then RestartAt is where reading restarts (the
  entry after the write pointer: the oldest one not overwritten). }
procedure ReadInterruptWritePointer(WritePointerWord: LongWord; RingBytes: LongWord; out WriteOffset: LongWord;
  out Overflowed: Boolean; out RestartAt: LongWord);

{ The entries waiting between ReadOffset and WriteOffset. }
function InterruptEntriesPending(ReadOffset, WriteOffset, RingBytes: LongWord): LongWord;

{ Decodes the entry at ReadOffset of Ring (RingBytes long) and returns
  the next read offset. }
function DecodeInterruptEntry(Ring: PLongWord; RingBytes: LongWord; ReadOffset: LongWord;
  out Entry: TAmdInterruptEntry): LongWord;

implementation

function InterruptRingSizeIsValid(Bytes: LongWord): Boolean;
begin
  Result := (Bytes >= 4096) and (Bytes <= 256 * 1024) and ((Bytes and (Bytes - 1)) = 0);
end;

function InterruptRingSizeField(Bytes: LongWord): LongWord;
var
  Dwords: LongWord;
begin
  Result := 0;
  Dwords := Bytes div 4;
  while Dwords > 1 do
  begin
    Dwords := Dwords shr 1;
    Inc(Result);
  end;
end;

procedure ReadInterruptWritePointer(WritePointerWord: LongWord; RingBytes: LongWord; out WriteOffset: LongWord;
  out Overflowed: Boolean; out RestartAt: LongWord);
var
  Mask: LongWord;
  Pointer_: LongWord;
begin
  Mask := RingBytes - 1;
  Overflowed := (WritePointerWord and AmdInterruptWriteOverflow) <> 0;
  Pointer_ := WritePointerWord and not AmdInterruptWriteOverflow;
  WriteOffset := Pointer_ and Mask;
  if Overflowed then
    RestartAt := (Pointer_ + AmdInterruptEntryBytes) and Mask
  else
    RestartAt := 0;
end;

function InterruptEntriesPending(ReadOffset, WriteOffset, RingBytes: LongWord): LongWord;
begin
  Result := ((WriteOffset - ReadOffset) and (RingBytes - 1)) div AmdInterruptEntryBytes;
end;

function DecodeInterruptEntry(Ring: PLongWord; RingBytes: LongWord; ReadOffset: LongWord;
  out Entry: TAmdInterruptEntry): LongWord;
var
  Index: LongWord;
  Words: array[0..7] of LongWord;
  Word_: LongWord;
begin
  Index := (ReadOffset and (RingBytes - 1)) div 4;
  for Word_ := 0 to 7 do
    Words[Word_] := Ring[Index + Word_];
  Entry.Client := Words[0] and $FF;
  Entry.Source := (Words[0] shr 8) and $FF;
  Entry.Ring := (Words[0] shr 16) and $FF;
  Entry.Vmid := (Words[0] shr 24) and $F;
  Entry.VmidFromSource := (Words[0] shr 31) <> 0;
  Entry.Timestamp := Words[1] or (QWord(Words[2] and $FFFF) shl 32);
  Entry.TimestampFromSource := (Words[2] shr 31) <> 0;
  Entry.Pasid := Words[3] and $FFFF;
  Entry.Node := (Words[3] shr 16) and $FF;
  Entry.Data[0] := Words[4];
  Entry.Data[1] := Words[5];
  Entry.Data[2] := Words[6];
  Entry.Data[3] := Words[7];
  Result := (ReadOffset + AmdInterruptEntryBytes) and (RingBytes - 1);
end;

end.
