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

  The command sequences follow Linux's
  drivers/gpu/drm/i915/gt/gen8_engine_cs.c and gen8_engine_cs.h
  (gen8_emit_flush_rcs, gen8_emit_flush_xcs, gen8_emit_bb_start,
  gen8_emit_fini_breadcrumb_rcs/_xcs, emit_preempt_busywait,
  gen8_emit_wa_tail):

  Copyright 2014 Intel Corporation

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
  The Gen9 forms of the commands around a job (docs/architecture/
  intel-graphics-gen9.md, "The GT"): no pre-parser to stop and no AUX
  table; the render engine's invalidation is a PIPE_CONTROL preceded by
  a null one (Gen9's VF cache invalidation wants it), the others' an
  MI_FLUSH_DW storing to the context's scratch; the breadcrumb flushes
  the render caches and writes the seqno through the GGTT with a qword
  PIPE_CONTROL (MI_FLUSH_DW elsewhere), then the user interrupt and
  Gen8's MI_SEMAPHORE_WAIT busy-wait on the preemption dword. Called by
  Drivers.IntelRingCommands for a writer marked Gen9. Pure: tested on the
  host.
}
unit Drivers.IntelGen8RingCommands;

{$mode objfpc}

interface

uses
  Drivers.IntelRingCommands;

{ gen8_emit_flush_rcs / _xcs with EMIT_INVALIDATE (Flush: and
  EMIT_FLUSH, the barrier around the context workarounds). }
procedure EmitGen8Flush(var Writer: TRingWriter; EngineClass: TIntelEngineClass; Flush: Boolean);
procedure EmitGen8Breadcrumb(var Writer: TRingWriter; EngineClass: TIntelEngineClass; SeqnoAddress, Seqno: LongWord;
  PreemptAddress: LongWord);
{ gen8_emit_bb_start of a secure batch (I915_DISPATCH_SECURE: in the
  GGTT, privileged). }
procedure EmitGen8SecureBatchStart(var Writer: TRingWriter; Address: LongWord);

implementation

uses
  Drivers.IntelEngineRegisters;

procedure EmitPipeControl(var Writer: TRingWriter; Flags, Address: LongWord);
begin
  { gen8_emit_pipe_control: six dwords, the rest zero. }
  EmitDword(Writer, PipeControlCommand or (6 - 2));
  EmitDword(Writer, Flags);
  EmitDword(Writer, Address);
  EmitDword(Writer, 0);
  EmitDword(Writer, 0);
  EmitDword(Writer, 0);
end;

procedure EmitGen8Flush(var Writer: TRingWriter; EngineClass: TIntelEngineClass; Flush: Boolean);
var
  Flags: LongWord;
begin
  if EngineClass = IntelRenderClass then
  begin
    Flags := PipeControlCsStall;
    if Flush then
      Flags := Flags or PipeControlRenderTargetCacheFlush or PipeControlDepthCacheFlush or PipeControlDcFlushEnable or
        PipeControlFlushEnable;
    Flags := Flags or PipeControlTlbInvalidate or PipeControlInstructionCacheInvalidate or
      PipeControlTextureCacheInvalidate or PipeControlVfCacheInvalidate or PipeControlConstantCacheInvalidate or
      PipeControlStateCacheInvalidate or PipeControlQwordWrite or PipeControlStoreDataIndex;
    { Gen9: a null PIPE_CONTROL before VF_CACHE_INVALIDATE. }
    EmitPipeControl(Writer, 0, 0);
    EmitPipeControl(Writer, Flags, ContextScratchOffset);
    Exit;
  end;
  Flags := MiFlushDwGen8 or MiFlushDwStoreIndex or MiFlushDwOperationStoreDword or MiInvalidateTlb;
  if EngineClass = IntelVideoClass then
    Flags := Flags or MiInvalidateBsd;
  EmitDword(Writer, Flags);
  EmitDword(Writer, ContextScratchOffset);
  EmitDword(Writer, 0);
  EmitDword(Writer, 0);
end;

procedure EmitGen8Breadcrumb(var Writer: TRingWriter; EngineClass: TIntelEngineClass; SeqnoAddress, Seqno: LongWord;
  PreemptAddress: LongWord);
begin
  if EngineClass = IntelRenderClass then
  begin
    EmitPipeControl(Writer, PipeControlCsStall or PipeControlTlbInvalidate or PipeControlRenderTargetCacheFlush or
      PipeControlDepthCacheFlush or PipeControlDcFlushEnable, 0);
    { gen8_emit_ggtt_write_rcs: a qword post-sync write through the
      GGTT. }
    EmitDword(Writer, PipeControlCommand or (6 - 2));
    EmitDword(Writer, PipeControlFlushEnable or PipeControlCsStall or PipeControlGlobalGtt or PipeControlQwordWrite);
    EmitDword(Writer, SeqnoAddress);
    EmitDword(Writer, 0);
    EmitDword(Writer, Seqno);
    EmitDword(Writer, 0);
  end
  else
  begin
    { gen8_emit_ggtt_write. }
    EmitDword(Writer, MiFlushDwGen8 or MiFlushDwOperationStoreDword);
    EmitDword(Writer, SeqnoAddress or MiFlushDwUseGtt);
    EmitDword(Writer, 0);
    EmitDword(Writer, Seqno);
  end;
  EmitDword(Writer, MiUserInterrupt);
  EmitDword(Writer, MiArbOnOff or MiArbEnable);
  if PreemptAddress <> 0 then
  begin
    EmitDword(Writer, MiArbCheck);
    EmitDword(Writer, MiSemaphoreWait or MiSemaphoreGlobalGtt or MiSemaphorePoll or MiSemaphoreSadEqualSdd);
    EmitDword(Writer, 0);
    EmitDword(Writer, PreemptAddress);
    EmitDword(Writer, 0);
    EmitDword(Writer, MiNoop);
  end;
  EmitDword(Writer, MiArbCheck);
  EmitDword(Writer, MiNoop);
end;

procedure EmitGen8SecureBatchStart(var Writer: TRingWriter; Address: LongWord);
begin
  EmitDword(Writer, MiArbOnOff or MiArbEnable);
  EmitDword(Writer, MiBatchBufferStartGen8);
  EmitDword(Writer, Address);
  EmitDword(Writer, 0);
  EmitDword(Writer, MiArbOnOff);
  EmitDword(Writer, MiNoop);
end;

end.
