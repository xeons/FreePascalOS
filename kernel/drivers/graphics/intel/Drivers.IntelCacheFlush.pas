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
  Processor cache lines written back to memory for the Intel display
  (docs/architecture/intel-graphics.md, "Display"): the display engine does not snoop the
  processor's caches, so what the processor drew through a cached
  mapping is flushed (CLFLUSH, every 64-byte line) before it is shown.
  Any mapping of the same memory flushes it: the kernel's physical
  window is used. x86-64 only, as the Intel GPU is.
}
unit Drivers.IntelCacheFlush;

{$mode objfpc}
{$asmmode intel}

interface

uses
  Graphics.Types;

{ Writes back and invalidates Length bytes at Address. }
procedure FlushCacheRange(Address: Pointer; Length: QWord);
{ wmb() (SFENCE: write-combined stores drained), rmb() (LFENCE) and
  mb() (MFENCE). }
procedure StoreFence;
procedure LoadFence;
procedure FullMemoryFence;
{ The same for Length bytes from byte Offset of a buffer object (its
  pages need not be contiguous). }
procedure FlushBufferRange(Buffer: PGraphicsBufferObject; Offset, Length: QWord);
{ The rectangle (X1, Y1)-(X2, Y2) of a framebuffer's first plane; the
  whole of it when Clips is nil. }
procedure FlushFramebufferClips(Framebuffer: PKmsFramebuffer; Clips: Pointer; ClipCount: LongWord);

implementation

uses
  Abi.Graphics,
  Memory.Layout,
  Graphics.BufferObjects;

const
  CacheLineBytes = 64;
  BytesPerPixel = 4;

procedure FlushLine(Address: Pointer); assembler; nostackframe;
asm
  clflush [rdi]
end;

procedure FenceMemory; assembler; nostackframe;
asm
  mfence
end;

procedure StoreFence; assembler; nostackframe;
asm
  sfence
end;

procedure LoadFence; assembler; nostackframe;
asm
  lfence
end;

procedure FullMemoryFence;
begin
  FenceMemory;
end;

procedure FlushCacheRange(Address: Pointer; Length: QWord);
var
  Line: PtrUInt;
  Last: PtrUInt;
begin
  if Length = 0 then
    Exit;
  Line := PtrUInt(Address) and not PtrUInt(CacheLineBytes - 1);
  Last := PtrUInt(Address) + Length - 1;
  { drm_clflush_virt_range: CLFLUSH is ordered only by a full fence, so
    the stores before it are fenced first, and the flushes after. }
  FenceMemory;
  while Line <= Last do
  begin
    FlushLine(Pointer(Line));
    Line := Line + CacheLineBytes;
  end;
  FenceMemory;
end;

procedure FlushBufferRange(Buffer: PGraphicsBufferObject; Offset, Length: QWord);
var
  Chunk: QWord;
begin
  if (Buffer = nil) or (Offset >= Buffer^.Size) then
    Exit;
  if Length > Buffer^.Size - Offset then
    Length := Buffer^.Size - Offset;
  while Length > 0 do
  begin
    Chunk := PageSize - (Offset and (PageSize - 1));
    if Chunk > Length then
      Chunk := Length;
    FlushCacheRange(BufferKernelAddress(Buffer, Offset), Chunk);
    Offset := Offset + Chunk;
    Length := Length - Chunk;
  end;
end;

procedure FlushFramebufferClips(Framebuffer: PKmsFramebuffer; Clips: Pointer; ClipCount: LongWord);
var
  Buffer: PGraphicsBufferObject;
  Clip: PDrmModeRect;
  Index: LongWord;
  X1, Y1, X2, Y2: LongInt;
  Row: LongInt;
  Pitch: QWord;
begin
  if Framebuffer = nil then
    Exit;
  Buffer := Framebuffer^.Buffers[0];
  Pitch := Framebuffer^.Pitches[0];
  if Clips = nil then
  begin
    FlushBufferRange(Buffer, Framebuffer^.Offsets[0], Pitch * Framebuffer^.Height);
    Exit;
  end;
  Clip := PDrmModeRect(Clips);
  for Index := 1 to ClipCount do
  begin
    X1 := Clip^.X1;
    Y1 := Clip^.Y1;
    X2 := Clip^.X2;
    Y2 := Clip^.Y2;
    if X1 < 0 then
      X1 := 0;
    if Y1 < 0 then
      Y1 := 0;
    if X2 > LongInt(Framebuffer^.Width) then
      X2 := Framebuffer^.Width;
    if Y2 > LongInt(Framebuffer^.Height) then
      Y2 := Framebuffer^.Height;
    if (X2 > X1) and (Y2 > Y1) then
      for Row := Y1 to Y2 - 1 do
        FlushBufferRange(Buffer, Framebuffer^.Offsets[0] + QWord(Row) * Pitch + QWord(X1) * BytesPerPixel,
          QWord(X2 - X1) * BytesPerPixel);
    Inc(Clip);
  end;
end;

end.
