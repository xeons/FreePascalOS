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
  (gen12_emit_flush_rcs, gen12_emit_flush_xcs, gen12_emit_aux_table_inv,
  gen8_emit_bb_start, gen12_emit_fini_breadcrumb_rcs/_xcs,
  gen8_emit_wa_tail), the self tests' blits and writes follow
  gt/intel_migrate.c (emit_clear, emit_copy) and gt/intel_gpu_commands.h:

  Copyright 2014 Intel Corporation
  Copyright 2020 Intel Corporation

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
  What the driver writes into a context's ring for one job (docs/architecture/intel-graphics.md,
  "GT: memory, engines, submission"): the caches invalidated (and the
  AUX table's translations), the batch started in the context's PPGTT,
  the caches flushed and the job's sequence number written to the
  engine's status page through the GGTT, a user interrupt, and two
  padding dwords so the tail always moves; and the boot self tests'
  commands (a store through the PPGTT, a PIPE_CONTROL post-sync write, a
  blitter fill and copy). Every sequence has a fixed
  size, so the ring's room is known before writing. A writer marked Gen9
  gets Gen8's forms (Drivers.IntelGen8RingCommands). Pure: tested on the
  host.
}
unit Drivers.IntelRingCommands;

{$mode objfpc}

interface

type
  TIntelEngineClass = (IntelRenderClass, IntelCopyClass, IntelVideoClass, IntelVideoEnhancementClass);

  { Dwords written into a buffer, Count of them so far. }
  TRingWriter = record
    Dwords: PLongWord;
    Count: LongWord;
    Capacity: LongWord;
    Overflowed: Boolean;
    { The commands are for a Gen9 engine (Drivers.IntelGen8RingCommands'
      forms; set after BeginRingWriter). }
    Gen9: Boolean;
  end;

const
  { The most a job's commands take (dwords). }
  MaximumJobDwords = 64;

procedure BeginRingWriter(out Writer: TRingWriter; Dwords: PLongWord; Capacity: LongWord);
procedure EmitDword(var Writer: TRingWriter; Value: LongWord);
{ Caches and TLBs invalidated before a batch (with the AUX table's when
  AuxRegister is not 0). }
procedure EmitInvalidate(var Writer: TRingWriter; EngineClass: TIntelEngineClass; AuxRegister: LongWord);
{ The render engine's EMIT_BARRIER (gen12_emit_flush_rcs with
  EMIT_FLUSH | EMIT_INVALIDATE; gen8_emit_flush_rcs's full flush on
  Gen9): caches flushed to memory, then invalidated. }
procedure EmitRenderBarrier(var Writer: TRingWriter; AuxRegister: LongWord);
{ MI_BATCH_BUFFER_START of a batch at Address in the PPGTT. }
procedure EmitBatchStart(var Writer: TRingWriter; Address: QWord);
{ The end of a job: caches flushed, Seqno written at GGTT address
  SeqnoAddress, a user interrupt, the preemption busy-wait on the dword
  at GGTT address PreemptAddress (0: none); then the padding. }
procedure EmitBreadcrumb(var Writer: TRingWriter; EngineClass: TIntelEngineClass; SeqnoAddress, Seqno: LongWord;
  PreemptAddress: LongWord);
{ A dword stored at a GGTT address (the self test). }
procedure EmitStoreDword(var Writer: TRingWriter; Address, Value: LongWord);
{ MI_STORE_DATA_IMM of a dword at an address in the context's PPGTT. }
procedure EmitStoreDwordPpgtt(var Writer: TRingWriter; Address: QWord; Value: LongWord);
{ PIPE_CONTROL with a command-streamer stall and a post-sync write of
  Value (a qword write, high half 0) at Address (8-aligned) in the PPGTT. }
procedure EmitPipeControlWrite(var Writer: TRingWriter; Address: QWord; Value: LongWord);
{ XY_COLOR_BLT: Width x Height pixels of 32 bits at Address (rows Pitch
  bytes apart) set to Color. }
procedure EmitColorBlit(var Writer: TRingWriter; Address: QWord; Pitch, Width, Height, Color: LongWord);
{ XY_SRC_COPY_BLT: Width x Height pixels of 32 bits copied from Source to
  Destination, both with rows Pitch bytes apart. }
procedure EmitSourceCopyBlit(var Writer: TRingWriter; Destination, Source: QWord; Pitch, Width, Height: LongWord);
{ MI_FLUSH_DW without a write: the blitter's and video engines' writes
  made visible before the next command reads them. }
procedure EmitFlush(var Writer: TRingWriter);

implementation

uses
  Drivers.IntelEngineRegisters,
  Drivers.IntelGen8RingCommands;

procedure BeginRingWriter(out Writer: TRingWriter; Dwords: PLongWord; Capacity: LongWord);
begin
  Writer.Dwords := Dwords;
  Writer.Count := 0;
  Writer.Capacity := Capacity;
  Writer.Overflowed := False;
  Writer.Gen9 := False;
end;

procedure EmitDword(var Writer: TRingWriter; Value: LongWord);
begin
  if Writer.Count >= Writer.Capacity then
  begin
    Writer.Overflowed := True;
    Exit;
  end;
  Writer.Dwords[Writer.Count] := Value;
  Inc(Writer.Count);
end;

{ PIPE_CONTROL of six dwords. }
procedure EmitPipeControl(var Writer: TRingWriter; Group0, Group1, Address, Value: LongWord);
begin
  EmitDword(Writer, PipeControlCommand or (6 - 2) or Group0);
  EmitDword(Writer, Group1);
  EmitDword(Writer, Address);
  EmitDword(Writer, 0);
  EmitDword(Writer, Value);
  EmitDword(Writer, 0);
end;

{ MI_ARB_CHECK with the pre-parser switch: the pre-parser may not run
  past a TLB invalidation. }
function PreparserDisable(Disable: Boolean): LongWord;
begin
  Result := MiArbCheck or (1 shl 8) or LongWord(Ord(Disable));
end;

procedure EmitAuxInvalidate(var Writer: TRingWriter; AuxRegister: LongWord);
begin
  if AuxRegister = 0 then
    Exit;
  EmitDword(Writer, MiLoadRegisterImmediate(1) or MiLriMmioRemap);
  EmitDword(Writer, AuxRegister);
  EmitDword(Writer, AuxInvalidate);
  { Wait until the register reads back 0: the invalidation is done. }
  EmitDword(Writer, MiSemaphoreWaitToken or MiSemaphoreRegisterPoll or MiSemaphorePoll or MiSemaphoreSadEqualSdd);
  EmitDword(Writer, 0);
  EmitDword(Writer, AuxRegister);
  EmitDword(Writer, 0);
  EmitDword(Writer, 0);
end;

{ gen12_emit_flush_rcs's flush PIPE_CONTROL (with FLUSH_L3 for
  EMIT_FLUSH before 12.70; TGL has no MTL dummy PIPE_CONTROL). }
procedure EmitRenderFlushControl(var Writer: TRingWriter; FlushL3: Boolean);
var
  Flags: LongWord;
begin
  Flags := PipeControlTileCacheFlush or PipeControlRenderTargetCacheFlush or PipeControlDepthCacheFlush or
    PipeControlDepthStall or PipeControlDcFlushEnable or PipeControlFlushEnable or PipeControlStoreDataIndex or
    PipeControlQwordWrite or PipeControlCsStall;
  if FlushL3 then
    Flags := Flags or PipeControlFlushL3;
  EmitPipeControl(Writer, PipeControl0HdcPipelineFlush, Flags, ContextScratchOffset, 0);
end;

procedure EmitInvalidatePart(var Writer: TRingWriter; EngineClass: TIntelEngineClass; AuxRegister: LongWord);
var
  Flags: LongWord;
begin
  EmitDword(Writer, PreparserDisable(True));
  if EngineClass = IntelRenderClass then
  begin
    Flags := PipeControlCommandCacheInvalidate or PipeControlTlbInvalidate or
      PipeControlInstructionCacheInvalidate or PipeControlTextureCacheInvalidate or
      PipeControlVfCacheInvalidate or PipeControlConstantCacheInvalidate or PipeControlStateCacheInvalidate or
      PipeControlStoreDataIndex or PipeControlQwordWrite or PipeControlCsStall;
    EmitPipeControl(Writer, 0, Flags, ContextScratchOffset, 0);
  end
  else
  begin
    Flags := MiFlushDwGen8 or MiFlushDwStoreIndex or MiFlushDwOperationStoreDword or MiInvalidateTlb;
    if EngineClass = IntelVideoClass then
      Flags := Flags or MiInvalidateBsd;
    EmitDword(Writer, Flags);
    EmitDword(Writer, ContextScratchOffset);
    EmitDword(Writer, 0);
    EmitDword(Writer, 0);
  end;
  EmitAuxInvalidate(Writer, AuxRegister);
  EmitDword(Writer, PreparserDisable(False));
end;

procedure EmitInvalidate(var Writer: TRingWriter; EngineClass: TIntelEngineClass; AuxRegister: LongWord);
begin
  if Writer.Gen9 then
  begin
    EmitGen8Flush(Writer, EngineClass, False);
    Exit;
  end;
  { gen12_emit_flush_rcs: the AUX table's invalidation needs memory
    traffic quiesced first (gen12_needs_ccs_aux_inv), so the flush
    PIPE_CONTROL goes first even for EMIT_INVALIDATE alone. }
  if (EngineClass = IntelRenderClass) and (AuxRegister <> 0) then
    EmitRenderFlushControl(Writer, False);
  EmitInvalidatePart(Writer, EngineClass, AuxRegister);
end;

procedure EmitRenderBarrier(var Writer: TRingWriter; AuxRegister: LongWord);
begin
  if Writer.Gen9 then
  begin
    EmitGen8Flush(Writer, IntelRenderClass, True);
    Exit;
  end;
  EmitRenderFlushControl(Writer, True);
  EmitInvalidatePart(Writer, IntelRenderClass, AuxRegister);
end;

procedure EmitBatchStart(var Writer: TRingWriter; Address: QWord);
begin
  EmitDword(Writer, MiArbOnOff or MiArbEnable);
  EmitDword(Writer, MiBatchBufferStartGen8 or MiBatchBufferPpgtt);
  EmitDword(Writer, LongWord(Address));
  EmitDword(Writer, LongWord(Address shr 32));
  EmitDword(Writer, MiArbOnOff);
  EmitDword(Writer, MiNoop);
end;

procedure EmitBreadcrumb(var Writer: TRingWriter; EngineClass: TIntelEngineClass; SeqnoAddress, Seqno: LongWord;
  PreemptAddress: LongWord);
var
  Flags: LongWord;
begin
  if Writer.Gen9 then
  begin
    EmitGen8Breadcrumb(Writer, EngineClass, SeqnoAddress, Seqno, PreemptAddress);
    Exit;
  end;
  if EngineClass = IntelRenderClass then
  begin
    Flags := PipeControlCsStall or PipeControlTlbInvalidate or PipeControlTileCacheFlush or
      PipeControlRenderTargetCacheFlush or PipeControlDepthCacheFlush or PipeControlDcFlushEnable or
      PipeControlFlushEnable or PipeControlFlushL3 or PipeControlDepthStall;
    EmitPipeControl(Writer, PipeControl0HdcPipelineFlush, Flags, 0, 0);
    EmitPipeControl(Writer, 0, PipeControlFlushEnable or PipeControlCsStall or PipeControlQwordWrite or
      PipeControlGlobalGtt, SeqnoAddress, Seqno);
  end
  else
  begin
    { A stalling flush, then the store (__gen8_emit_flush_dw and
      gen8_emit_ggtt_write: MI_FLUSH_DW + 1, four dwords each). }
    EmitDword(Writer, MiFlushDwGen8);
    EmitDword(Writer, 0);
    EmitDword(Writer, 0);
    EmitDword(Writer, 0);
    EmitDword(Writer, MiFlushDwGen8 or MiFlushDwOperationStoreDword);
    EmitDword(Writer, SeqnoAddress or MiFlushDwUseGtt);
    EmitDword(Writer, 0);
    EmitDword(Writer, Seqno);
  end;
  EmitDword(Writer, MiUserInterrupt);
  EmitDword(Writer, MiArbOnOff or MiArbEnable);
  { gen12_emit_preempt_busywait: an arbitration point, then a wait while
    the engine's preemption dword is not 0 (the driver sets it while a
    preemption is under way, so the engine stops at a request's end). }
  if PreemptAddress <> 0 then
  begin
    EmitDword(Writer, MiArbCheck);
    EmitDword(Writer, MiSemaphoreWaitToken or MiSemaphoreGlobalGtt or MiSemaphorePoll or MiSemaphoreSadEqualSdd);
    EmitDword(Writer, 0);
    EmitDword(Writer, PreemptAddress);
    EmitDword(Writer, 0);
    EmitDword(Writer, 0);
  end;
  { The padding: a preemption point and a no-op. }
  EmitDword(Writer, MiArbCheck);
  EmitDword(Writer, MiNoop);
end;

procedure EmitStoreDword(var Writer: TRingWriter; Address, Value: LongWord);
begin
  EmitDword(Writer, MiStoreDwordImmediate or MiUseGgtt);
  EmitDword(Writer, Address);
  EmitDword(Writer, 0);
  EmitDword(Writer, Value);
end;

procedure EmitStoreDwordPpgtt(var Writer: TRingWriter; Address: QWord; Value: LongWord);
begin
  EmitDword(Writer, MiStoreDwordImmediatePpgtt);
  EmitDword(Writer, LongWord(Address));
  EmitDword(Writer, LongWord(Address shr 32));
  EmitDword(Writer, Value);
end;

procedure EmitPipeControlWrite(var Writer: TRingWriter; Address: QWord; Value: LongWord);
begin
  EmitDword(Writer, PipeControlCommand or (6 - 2));
  EmitDword(Writer, PipeControlCsStall or PipeControlQwordWrite);
  EmitDword(Writer, LongWord(Address) and not LongWord(7));
  EmitDword(Writer, LongWord(Address shr 32));
  EmitDword(Writer, Value);
  EmitDword(Writer, 0);
end;

procedure EmitColorBlit(var Writer: TRingWriter; Address: QWord; Pitch, Width, Height, Color: LongWord);
begin
  EmitDword(Writer, XyColorBlit or BlitWriteRgba or (7 - 2));
  EmitDword(Writer, BlitDepth32 or BlitRopColorCopy or (Pitch and $FFFF));
  EmitDword(Writer, 0);
  EmitDword(Writer, (Height shl 16) or (Width and $FFFF));
  EmitDword(Writer, LongWord(Address));
  EmitDword(Writer, LongWord(Address shr 32));
  EmitDword(Writer, Color);
end;

procedure EmitSourceCopyBlit(var Writer: TRingWriter; Destination, Source: QWord; Pitch, Width, Height: LongWord);
begin
  EmitDword(Writer, XySourceCopyBlit or BlitWriteRgba or (10 - 2));
  EmitDword(Writer, BlitDepth32 or BlitRopSourceCopy or (Pitch and $FFFF));
  EmitDword(Writer, 0);
  EmitDword(Writer, (Height shl 16) or (Width and $FFFF));
  EmitDword(Writer, LongWord(Destination));
  EmitDword(Writer, LongWord(Destination shr 32));
  EmitDword(Writer, 0);
  EmitDword(Writer, Pitch and $FFFF);
  EmitDword(Writer, LongWord(Source));
  EmitDword(Writer, LongWord(Source shr 32));
end;

procedure EmitFlush(var Writer: TRingWriter);
begin
  { intel_migrate.c's i915_flush_dw (three dwords), then a no-op. }
  EmitDword(Writer, MiFlushDw);
  EmitDword(Writer, 0);
  EmitDword(Writer, 0);
  EmitDword(Writer, MiNoop);
end;

end.
