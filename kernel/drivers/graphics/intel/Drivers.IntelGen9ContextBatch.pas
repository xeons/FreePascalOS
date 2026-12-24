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

  The batch follows Linux's drivers/gpu/drm/i915/gt/intel_lrc.c
  (gen9_init_indirectctx_bb, gen8_emit_flush_coherentl3_wa, emit_lri,
  lrc_init_wa_ctx) with the values of gt/intel_gt_regs.h and
  gt/intel_gpu_commands.h:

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
  Gen9's indirect context batch (docs/architecture/intel-graphics-gen9.md,
  "The GT"): a short batch the render engine runs each time it restores a
  context, before the context's own commands. It flushes the coherent L3
  lines (WaFlushCoherentL3CacheLinesAtContextSwitch: GEN8_L3SQCREG4 saved
  to a scratch dword, the flush bit set, a DC flush, the register loaded
  back), clears the shared local memory (WaClearSlmSpaceAtContextSwitch:
  an L3 flush with a post-sync write), sets three chicken bits
  (WaDisableGatherAtSetShaderCommonSlice and the provoking vertex fixes)
  and, with pooled EUs, the media pool state (WaMediaPoolStateCmdInWABB).
  Arbitration is off while it runs. Padded with MI_NOOP to a cache line,
  with no MI_BATCH_BUFFER_END: the context register gives its length.
  Pure: tested on the host.
}
unit Drivers.IntelGen9ContextBatch;

{$mode objfpc}

interface

const
  { The longest the batch gets, in dwords. }
  Gen9IndirectContextBatchMaximumDwords = 64;
  { Where in the GT's scratch the L3 workaround keeps GEN8_L3SQCREG4
    (INTEL_GT_SCRATCH_FIELD_COHERENTL3_WA). }
  Gen9CoherentL3ScratchOffset = 256;

{ Writes the batch to Batch (at least the maximum long); ScratchAddress
  is the GGTT address of the dword the L3 workaround saves the register
  to. The result is its length in bytes (a multiple of 64). }
function BuildGen9IndirectContextBatch(Batch: PLongWord; ScratchAddress: LongWord; PooledEu: Boolean): LongWord;

implementation

uses
  Drivers.IntelEngineRegisters;

const
  Gen8L3SqcReg4 = $B118;
  Gen8LqscFlushCoherentLines = 1 shl 21;
  CommonSliceChicken2 = $7014;
  Gen9DisableGatherAtSetShaderCommonSlice = 1 shl 12;
  FfSliceChicken = $2088;
  FfSliceChickenClProvokingVertexFix = 1 shl 1;
  ThreeDChicken3 = $2090;
  ThreeDChickenSfProvokingVertexFix = 1 shl 12;
  MiStoreRegisterMemGen8 = ($24 shl 23) or 2;
  MiLoadRegisterMemGen8 = ($29 shl 23) or 2;
  MiSrmLrmGlobalGtt = 1 shl 22;
  Gen9MediaPoolState = (3 shl 29) or (2 shl 27) or (5 shl 16) or 4;
  Gen9MediaPoolEnable = LongWord(1) shl 31;
  Gen9MediaPoolConfiguration = $00777000;
  CachelineDwords = 16;

function BuildGen9IndirectContextBatch(Batch: PLongWord; ScratchAddress: LongWord; PooledEu: Boolean): LongWord;
var
  Count: LongWord;

  procedure Emit(Value: LongWord);
  begin
    Batch[Count] := Value;
    Inc(Count);
  end;

  procedure EmitPipeControl(Flags, Address: LongWord);
  begin
    Emit(PipeControlCommand or (6 - 2));
    Emit(Flags);
    Emit(Address);
    Emit(0);
    Emit(0);
    Emit(0);
  end;

begin
  Count := 0;
  Emit(MiArbOnOff);
  { WaFlushCoherentL3CacheLinesAtContextSwitch. }
  Emit(MiStoreRegisterMemGen8 or MiSrmLrmGlobalGtt);
  Emit(Gen8L3SqcReg4);
  Emit(ScratchAddress);
  Emit(0);
  Emit(MiLoadRegisterImmediate(1));
  Emit(Gen8L3SqcReg4);
  Emit($40400000 or Gen8LqscFlushCoherentLines);
  EmitPipeControl(PipeControlCsStall or PipeControlDcFlushEnable, 0);
  Emit(MiLoadRegisterMemGen8 or MiSrmLrmGlobalGtt);
  Emit(Gen8L3SqcReg4);
  Emit(ScratchAddress);
  Emit(0);
  { WaClearSlmSpaceAtContextSwitch. }
  EmitPipeControl(PipeControlFlushL3 or PipeControlStoreDataIndex or PipeControlCsStall or PipeControlQwordWrite,
    ContextScratchOffset);
  { emit_lri of the three chicken bits (masked). }
  Emit(MiLoadRegisterImmediate(3));
  Emit(CommonSliceChicken2);
  Emit(Gen9DisableGatherAtSetShaderCommonSlice shl 16);
  Emit(FfSliceChicken);
  Emit((FfSliceChickenClProvokingVertexFix shl 16) or FfSliceChickenClProvokingVertexFix);
  Emit(ThreeDChicken3);
  Emit((ThreeDChickenSfProvokingVertexFix shl 16) or ThreeDChickenSfProvokingVertexFix);
  Emit(MiNoop);
  { WaMediaPoolStateCmdInWABB: the 3x6 configuration (the hardware
    ignores a fused-off subslice's bits). }
  if PooledEu then
  begin
    Emit(Gen9MediaPoolState);
    Emit(Gen9MediaPoolEnable);
    Emit(Gen9MediaPoolConfiguration);
    Emit(0);
    Emit(0);
    Emit(0);
  end;
  Emit(MiArbOnOff or MiArbEnable);
  while (Count mod CachelineDwords) <> 0 do
    Emit(MiNoop);
  Result := Count * 4;
end;

end.
