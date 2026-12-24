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

  The checks follow Linux's drivers/gpu/drm/i915/gem/i915_gem_execbuffer.c
  (i915_gem_check_execbuffer, i915_gem_do_execbuffer's SECURE,
  i915_reset_gen7_sol_offsets, eb_validate_vma, eb_add_vma's batch) and
  gt/intel_gtt.h (gen8_canonical_addr):

  Copyright 2008, 2010 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  What execbuffer refuses before it looks at a job's work (pure: tested
  on the host). The request's: illegal flags (the unknown ones, the old
  constants and resource streamer bits), clip rectangles, DR1/DR4 (DR4
  0xFFFFFFFF, UXA's garbage, made 0), an unaligned batch start or
  length, SECURE (ENODEV from Gen11, EPERM before: no secure batches),
  GEN7_SOL_RESET on anything but Gen7. An object's: unknown flags,
  NEEDS_GTT with full PPGTT, an alignment not a power of two, a pinned
  offset not page aligned or not canonical, an unaligned pad. The
  batch's: written (self-modifying), or its range past the object.
}
unit Drivers.IntelExecChecks;

{$mode objfpc}

interface

uses
  Abi.Graphics;

{ i915_gem_check_execbuffer and the SECURE and SOL reset refusals
  (Request.Dr4 is made 0 when UXA's garbage). }
function CheckIntelExecbuffer(var Request: TDrmI915GemExecbuffer2; GraphicsVersion: LongInt): LongInt;
{ eb_validate_vma (FullPpgtt: the context has its own address space). }
function CheckIntelExecObject(constref Entry: TDrmI915GemExecObject2; FullPpgtt: Boolean): LongInt;
{ eb_add_vma's batch checks for an object of Size bytes; Length is the
  batch's (0: to the end of the object). }
function CheckIntelBatch(constref Request: TDrmI915GemExecbuffer2; Written: Boolean; Size: QWord;
  out Length: QWord): LongInt;
{ gen8_canonical_addr: bit 47 copied into bits 48-63. }
function IntelCanonicalAddress(Address: QWord): QWord;

implementation

uses
  Abi.SystemCalls;

const
  { __I915_EXEC_UNKNOWN_FLAGS (-(I915_EXEC_USE_EXTENSIONS << 1)),
    I915_EXEC_CONSTANTS_MASK (3 << 6) and I915_EXEC_RESOURCE_STREAMER. }
  ExecUnknownFlags = not QWord(I915ExecUseExtensions shl 1 - 1);
  ExecConstantsMask = QWord(3) shl 6;
  ExecIllegalFlags = ExecUnknownFlags or ExecConstantsMask or QWord(I915ExecResourceStreamer);
  { __EXEC_OBJECT_UNKNOWN_FLAGS: -(EXEC_OBJECT_CAPTURE << 1). }
  ExecObjectUnknownFlags = not QWord(ExecObjectCapture shl 1 - 1);
  GttPageMask = not QWord($FFF);
  Dr4Garbage = $FFFFFFFF;

function IntelCanonicalAddress(Address: QWord): QWord;
begin
  if (Address and (QWord(1) shl 47)) <> 0 then
    Result := Address or QWord($FFFF000000000000)
  else
    Result := Address and QWord($0000FFFFFFFFFFFF);
end;

function CheckIntelExecbuffer(var Request: TDrmI915GemExecbuffer2; GraphicsVersion: LongInt): LongInt;
begin
  if (Request.Flags and ExecIllegalFlags) <> 0 then
    Exit(ErrorInvalidArgument);
  { Kernel clipping was a DRI1 misfeature. }
  if ((Request.Flags and (I915ExecFenceArray or I915ExecUseExtensions)) = 0) and
     ((Request.NumCliprects <> 0) or (Request.CliprectsPtr <> 0)) then
    Exit(ErrorInvalidArgument);
  if Request.Dr4 = Dr4Garbage then
    Request.Dr4 := 0;
  if (Request.Dr1 <> 0) or (Request.Dr4 <> 0) then
    Exit(ErrorInvalidArgument);
  if ((Request.BatchStartOffset or Request.BatchLen) and 7) <> 0 then
    Exit(ErrorInvalidArgument);
  { i915_gem_do_execbuffer: secure batches are gone from Gen11 and are
    only for Gen5 and older (HAS_SECURE_BATCHES) before; EPERM makes old
    programs fall back. }
  if (Request.Flags and I915ExecSecure) <> 0 then
  begin
    if GraphicsVersion >= 11 then
      Exit(ErrorNoDevice);
    Exit(ErrorNotPermitted);
  end;
  { i915_reset_gen7_sol_offsets: Gen7's render engine only. }
  if ((Request.Flags and I915ExecGen7SolReset) <> 0) and (GraphicsVersion <> 7) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

function CheckIntelExecObject(constref Entry: TDrmI915GemExecObject2; FullPpgtt: Boolean): LongInt;
var
  Invalid: QWord;
begin
  Invalid := ExecObjectUnknownFlags;
  if FullPpgtt then
    Invalid := Invalid or ExecObjectNeedsGtt;
  if (Entry.Flags and Invalid) <> 0 then
    Exit(ErrorInvalidArgument);
  if (Entry.Alignment <> 0) and ((Entry.Alignment and (Entry.Alignment - 1)) <> 0) then
    Exit(ErrorInvalidArgument);
  if ((Entry.Flags and ExecObjectPinned) <> 0) and
     (Entry.Offset <> IntelCanonicalAddress(Entry.Offset and GttPageMask)) then
    Exit(ErrorInvalidArgument);
  { pad_to_size (Rsvd1) was once reserved: only read with the flag. }
  if ((Entry.Flags and ExecObjectPadToSize) <> 0) and ((Entry.Rsvd1 and not GttPageMask) <> 0) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

function CheckIntelBatch(constref Request: TDrmI915GemExecbuffer2; Written: Boolean; Size: QWord;
  out Length: QWord): LongInt;
begin
  Length := 0;
  if Written then
    Exit(ErrorInvalidArgument);
  { range_overflows_t(u64, start, len, size). }
  if (Request.BatchStartOffset >= Size) or (Request.BatchLen > Size - Request.BatchStartOffset) then
    Exit(ErrorInvalidArgument);
  if Request.BatchLen = 0 then
    Length := Size - Request.BatchStartOffset
  else
    Length := Request.BatchLen;
  Result := ErrorNone;
end;

end.
