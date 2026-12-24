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

  The offsets, fields and command encodings are those of Linux's
  drivers/gpu/drm/i915/gt/intel_engine_regs.h, intel_gpu_commands.h,
  intel_lrc.h, intel_lrc_reg.h, intel_gt_regs.h and i915_reg.h:

  Copyright 2003-2018 Intel Corporation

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
  The Gen12 engines' registers (each at its engine's base; Gen9's where
  they differ), the command
  streamer's instructions the driver writes into rings, the logical ring
  context's layout and the hardware status page's slots (docs/architecture/intel-graphics.md,
  "GT: memory, engines, submission"). Pure constants.
}
unit Drivers.IntelEngineRegisters;

{$mode objfpc}

interface

const
  { --- Engine bases ------------------------------------------------------------ }

  RenderEngineBase = $02000;
  CopyEngineBase = $22000;
  Video0EngineBase = $1C0000;
  Video2EngineBase = $1D0000;
  VideoEnhancement0EngineBase = $1C8000;
  { Gen9: GEN6_BSD_RING_BASE and VEBOX_RING_BASE (render and copy are
    where Gen12's are). }
  Gen9Video0EngineBase = $12000;
  Gen9VideoEnhancement0EngineBase = $1A000;

  { --- Per-engine registers (added to the base) ------------------------------------ }

  RingTail = $30;
  RingHead = $34;
  RingStart = $38;
  RingControl = $3C;
  RingInstructionParser = $68;
  RingInstructionDone = $6C;
  RingActiveHead = $74;
  RingStatusPageAddress = $80;
  RingStatusPageMask = $98;
  RingMiMode = $9C;
  RingInterruptMask = $A8;
  RingErrorIdentity = $B0;
  RingErrorMask = $B4;
  RingErrorStatus = $B8;
  RingResetControl = $D0;
  RingCommandCacheControl = $C4;
  RingBatchAddress = $140;
  RingExeclistStatusLow = $234;
  RingExeclistStatusHigh = $238;
  RingContextControl = $244;
  RingModeGen7 = $29C;
  RingTimestamp = $358;
  RingContextStatusBuffer = $370;
  RingContextStatusPointer = $3A0;
  RingExeclistSubmitQueue = $510;
  RingExeclistControl = $550;
  { Gen9: the execlist submit port (RING_ELSP), the second half of
    Gen11's status buffer (GEN11_EXECLISTS_STATUS_BUF2). }
  RingExeclistSubmitPort = $230;
  RingContextStatusBuffer2 = $3C0;

  RingValid = $1;
  StopRing = $100;
  ModeIdle = $200;
  Gen11DisableLegacyMode = $8;
  { Gen9's RING_MODE_GEN7: GFX_RUN_LIST_ENABLE. }
  GfxRunListEnable = $8000;
  ExeclistControlLoad = $1;
  ResetControlRequest = $1;
  ResetControlReady = $2;
  ResetControlCatastrophicError = $4;
  ErrorInstruction = $1;

  { GDRST: the reset domains. }
  Gen6GraphicsResetDomains = $941C;
  Gen11ResetFull = $1;
  Gen11ResetRender = $2;
  Gen11ResetCopy = $4;
  Gen11ResetVideo0 = $20;
  Gen11ResetVideo2 = $80;
  Gen11ResetVideoEnhancement0 = $2000;
  { Gen9 (get_reset_domain below Gen11): GEN6_GRDOM_*. }
  Gen6ResetRender = $2;
  Gen6ResetMedia = $4;
  Gen6ResetCopy = $8;
  Gen6ResetVideoEnhancement = $10;

  { The AUX table invalidation registers of each engine (TGL/ADL scan
    and render compressed surfaces through it). }
  Gen12RenderAuxInvalidate = $4208;
  Gen12CopyAuxInvalidate = $4248;
  Gen12Video0AuxInvalidate = $4218;
  Gen12Video2AuxInvalidate = $4298;
  Gen12VideoEnhancement0AuxInvalidate = $4238;
  AuxInvalidate = $1;

  { --- Instructions -------------------------------------------------------------- }

  MiNoop = $00000000;
  MiUserInterrupt = $02 shl 23;
  MiArbCheck = $05 shl 23;
  MiArbOnOff = $08 shl 23;
  MiArbEnable = $1;
  MiBatchBufferEnd = $0A shl 23;
  MiSemaphoreWaitToken = ($1C shl 23) or 3;
  { Gen8 to Gen11: MI_SEMAPHORE_WAIT of four dwords. }
  MiSemaphoreWait = ($1C shl 23) or 2;
  MiSemaphoreRegisterPoll = $10000;
  MiSemaphorePoll = $8000;
  MiSemaphoreGlobalGtt = $400000;
  MiSemaphoreSadEqualSdd = 4 shl 12;
  MiStoreDwordImmediate = ($20 shl 23) or 2;
  MiUseGgtt = $400000;
  MiLoadRegisterImmediateOpcode = $22 shl 23;
  MiLriForcePosted = $1000;
  MiLriCsMmio = $80000;
  MiLriMmioRemap = $20000;
  MiFlushDw = ($26 shl 23) or 1;
  { The four-dword form (Linux's MI_FLUSH_DW + 1). }
  MiFlushDwGen8 = MiFlushDw + 1;
  MiFlushDwStoreIndex = $200000;
  MiFlushDwOperationStoreDword = $4000;
  MiFlushDwUseGtt = $4;
  MiInvalidateTlb = $40000;
  MiInvalidateBsd = $80;
  MiStoreDwordImmediatePpgtt = ($20 shl 23) or 2;
  MiBatchBufferStartGen8 = ($31 shl 23) or 1;
  { Bit 8 of the batch start: the batch is in the PPGTT (non-secure). }
  MiBatchBufferPpgtt = $100;

  { The blitter (Gen8 to Gen12 forms, intel_gpu_commands.h): a rectangle
    filled with a colour, a rectangle copied; BR13 carries the depth, the
    raster operation and the pitch. }
  XyColorBlit = (2 shl 29) or ($50 shl 22);
  XySourceCopyBlit = (2 shl 29) or ($53 shl 22);
  BlitWriteRgba = (1 shl 21) or (1 shl 20);
  BlitDepth32 = 3 shl 24;
  BlitRopColorCopy = $F0 shl 16;
  BlitRopSourceCopy = $CC shl 16;

  PipeControlCommand = (3 shl 29) or (3 shl 27) or (2 shl 24);
  { The second dword's flags. }
  PipeControlCommandCacheInvalidate = 1 shl 29;
  PipeControlTileCacheFlush = 1 shl 28;
  PipeControlFlushL3 = 1 shl 27;
  PipeControlGlobalGtt = 1 shl 24;
  PipeControlStoreDataIndex = 1 shl 21;
  PipeControlCsStall = 1 shl 20;
  PipeControlTlbInvalidate = 1 shl 18;
  PipeControlQwordWrite = 1 shl 14;
  PipeControlDepthStall = 1 shl 13;
  PipeControlRenderTargetCacheFlush = 1 shl 12;
  PipeControlInstructionCacheInvalidate = 1 shl 11;
  PipeControlTextureCacheInvalidate = 1 shl 10;
  PipeControlFlushEnable = 1 shl 7;
  PipeControlDcFlushEnable = 1 shl 5;
  PipeControlVfCacheInvalidate = 1 shl 4;
  PipeControlConstantCacheInvalidate = 1 shl 3;
  PipeControlStateCacheInvalidate = 1 shl 2;
  PipeControlDepthCacheFlush = 1 shl 0;
  { The first dword's: HDC pipeline flush (Gen12). }
  PipeControl0HdcPipelineFlush = 1 shl 9;

  { --- The logical ring context --------------------------------------------------- }

  { Dword indices in the register state page (after the per-process
    status page). }
  ContextControl = $03;
  ContextRingHead = $05;
  ContextRingTail = $07;
  ContextRingStart = $09;
  ContextRingControl = $0B;
  ContextBatchState = $11;
  ContextTimestamp = $23;
  ContextPdp0High = $31;
  ContextPdp0Low = $33;
  { R_PWR_CLK_STATE (RPCS) in the render context: slices kept powered. }
  ContextRenderPowerClockState = $43;
  { Gen12: RING_MI_MODE's pair, and the batch offset's. }
  ContextMiMode = $60;
  ContextBatchOffset = $70;
  { Gen9 (lrc_ring_mi_mode, lrc_ring_bb_offset, lrc_ring_indirect_ptr
    and _offset; GEN9_CTX_RCS_INDIRECT_CTX_OFFSET_DEFAULT). }
  Gen9ContextMiMode = $54;
  Gen9ContextBatchOffset = $64;
  Gen9ContextIndirectPointer = $1A;
  Gen9ContextIndirectOffset = $1C;
  Gen9IndirectContextOffsetDefault = $26;

  { RPCS (intel_sseu_make_rpcs): enabled, the slice count given (Gen11+
    at bit 12); Gen12's single slice. }
  RpcsEnable = LongWord(1) shl 31;
  RpcsSliceCountEnable = 1 shl 18;
  Gen11RpcsSliceCountShift = 12;
  Gen12RenderPowerClockState = RpcsEnable or RpcsSliceCountEnable or (1 shl Gen11RpcsSliceCountShift);
  { The image's end when it is laid out by the driver (set_offsets'
    close): MI_BATCH_BUFFER_END with bit 0 (Gen11+). }
  ContextImageEnd = MiBatchBufferEnd or 1;

  ContextControlRestoreInhibit = $1;
  ContextControlRsContextEnable = $2;
  ContextControlSaveInhibit = $4;
  ContextControlInhibitSyncSwitch = $8;

  { The descriptor's low dword. }
  ContextDescriptorValid = $1;
  ContextDescriptorForceRestore = $4;
  ContextDescriptorPrivilege = $100;
  ContextDescriptorAddressingShift = 3;
  ContextLegacy64Bit = 3;
  { The high dword: the software context id (bits 37-47 of the whole) and
    the engine instance and class (48-53, 61-63). }
  ContextIdShift = 37 - 32;
  ContextEngineInstanceShift = 48 - 32;
  ContextEngineClassShift = 61 - 32;

  { Context image sizes, the per-process status page included. }
  RenderContextPages = 14;
  OtherContextPages = 2;
  { GEN9_LR_CONTEXT_RENDER_SIZE (the others are 2 pages too). }
  Gen9RenderContextPages = 22;

  { --- The hardware status page (dword indices) ----------------------------------- }

  StatusPageCsbFirst = $10;
  StatusPageCsbWrite = $2F;
  Gen11CsbEntries = 12;
  { Gen8 to Gen10: I915_HWS_CSB_WRITE_INDEX, GEN8_CSB_ENTRIES. }
  Gen8StatusPageCsbWrite = $1F;
  Gen8CsbEntries = 6;
  { Where the driver's breadcrumbs (the seqno of the last finished job)
    and the self test write (byte offsets: 8-aligned, bit 5 clear as
    MI_FLUSH_DW wants). }
  StatusPageSeqnoOffset = $200;
  StatusPageSelfTestOffset = $240;
  { The preemption busy-wait's dword (I915_GEM_HWS_PREEMPT, dword 32h). }
  StatusPagePreemptOffset = $32 * 4;
  { The scratch dword flushes write to (the per-process status page's,
    in each context: Linux's LRC_PPHWSP_SCRATCH_ADDR). }
  ContextScratchOffset = $34 * 4;

function MiLoadRegisterImmediate(Count: LongWord): LongWord;

implementation

function MiLoadRegisterImmediate(Count: LongWord): LongWord;
begin
  Result := MiLoadRegisterImmediateOpcode or (2 * Count - 1);
end;

end.
