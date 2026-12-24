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
  The engines' pure parts: the logical ring context's register state laid
  out from Linux's compact tables (the registers at the dwords Linux's
  CTX_* indices name), its first values, the context descriptor, and
  the commands of a job (even dword counts, the batch start's address,
  the breadcrumb's seqno and GGTT address, the context workarounds).
}
unit EngineTests;

{$mode objfpc}

interface

procedure RunEngineTests;

implementation

uses
  SysUtils,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextImage,
  Drivers.IntelWorkaroundCommands,
  IntelTestSupport;

procedure CheckLayout(EngineClass: TIntelEngineClass; Base: LongWord; const Name: string);
var
  State: TRegisterState;
begin
  LayOutRegisterState(State, EngineClass, Base);
  CheckNumber(State[1], MiLoadRegisterImmediate(13) or MiLriForcePosted or MiLriCsMmio, Name + ': the first LRI');
  CheckNumber(State[ContextControl - 1], Base + $244, Name + ': CONTEXT_CONTROL');
  CheckNumber(State[ContextRingHead - 1], Base + $34, Name + ': RING_HEAD');
  CheckNumber(State[ContextRingTail - 1], Base + $30, Name + ': RING_TAIL');
  CheckNumber(State[ContextRingStart - 1], Base + $38, Name + ': RING_START');
  CheckNumber(State[ContextRingControl - 1], Base + $3C, Name + ': RING_CTL');
  CheckNumber(State[ContextBatchState - 1], Base + $110, Name + ': BB_STATE');
  CheckNumber(State[ContextTimestamp - 1], Base + $3A8, Name + ': CTX_TIMESTAMP');
  CheckNumber(State[ContextPdp0High - 1], Base + $274, Name + ': PDP0_UDW');
  CheckNumber(State[ContextPdp0Low - 1], Base + $270, Name + ': PDP0_LDW');
end;

{ The self tests' commands against i915's encodings (intel_migrate.c's
  emit_clear and emit_copy for Gen8-12, gen8_engine_cs.c's PIPE_CONTROL,
  intel_gpu_commands.h's MI_STORE_DATA_IMM). }
procedure RunSelfTestCommandTests;
var
  Buffer: array[0..63] of LongWord;
  Writer: TRingWriter;
  State: TRegisterState;
begin
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitColorBlit(Writer, QWord($100001000), 4096, 1024, 1, $5A17C0DE);
  CheckNumber(Writer.Count, 7, 'XY_COLOR_BLT is 7 dwords');
  CheckNumber(Buffer[0], $54300005, 'XY_COLOR_BLT_CMD | BLT_WRITE_RGBA | (7 - 2)');
  CheckNumber(Buffer[1], $03F01000, 'BLT_DEPTH_32 | BLT_ROP_COLOR_COPY | pitch');
  CheckNumber(Buffer[3], $00010400, 'the fill''s bottom right (1 row of 1024)');
  CheckNumber(Buffer[4], $00001000, 'the fill''s low address');
  CheckNumber(Buffer[5], $1, 'the fill''s high address');
  CheckNumber(Buffer[6], $5A17C0DE, 'the fill''s colour');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitSourceCopyBlit(Writer, QWord($100003000), QWord($100001000), 4096, 1024, 1);
  CheckNumber(Writer.Count, 10, 'XY_SRC_COPY_BLT is 10 dwords');
  CheckNumber(Buffer[0], $54F00008, 'XY_SRC_COPY_BLT_CMD | BLT_WRITE_RGBA | (10 - 2)');
  CheckNumber(Buffer[1], $03CC1000, 'BLT_DEPTH_32 | BLT_ROP_SRC_COPY | pitch');
  CheckNumber(Buffer[4], $00003000, 'the copy''s destination');
  CheckNumber(Buffer[7], 4096, 'the source''s pitch');
  CheckNumber(Buffer[8], $00001000, 'the copy''s source');
  CheckNumber(Buffer[9], $1, 'the source''s high address');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitPipeControlWrite(Writer, QWord($100000004), $B0A710AD);
  CheckNumber(Buffer[0], $7A000004, 'GFX_OP_PIPE_CONTROL(6)');
  CheckNumber(Buffer[1], $00104000, 'PIPE_CONTROL_CS_STALL | PIPE_CONTROL_QW_WRITE, PPGTT');
  CheckNumber(Buffer[2], $00000000, 'the post-sync address qword aligned');
  CheckNumber(Buffer[3], $1, 'the post-sync address''s high half');
  CheckNumber(Buffer[4], $B0A710AD, 'the post-sync value');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitStoreDwordPpgtt(Writer, QWord($100000040), 7);
  CheckNumber(Buffer[0], $10000002, 'MI_STORE_DATA_IMM | MI_MEM_VIRTUAL off (PPGTT), 4 dwords');
  CheckNumber(Buffer[1], $40, 'the store''s address');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitFlush(Writer);
  CheckNumber(Buffer[0], $13000001, 'MI_FLUSH_DW');
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase);
  CheckNumber(State[ContextRenderPowerClockState - 1], RenderEngineBase + $C8, 'R_PWR_CLK_STATE in the render image');
  SetRenderPowerClockState(State);
  CheckNumber(State[ContextRenderPowerClockState], $80041000, 'RPCS: enabled, one slice (intel_sseu_make_rpcs)');
  CheckNumber(State[$B9], ContextImageEnd, 'the render image closed after its last LRI (set_offsets)');
  CheckNumber(ContextImageEnd, $05000001, 'MI_BATCH_BUFFER_END | BIT(0)');
  LayOutRegisterState(State, IntelCopyClass, CopyEngineBase);
  CheckNumber(State[$34], ContextImageEnd, 'the copy image closed after its last LRI');
end;

procedure RunEngineTests;
var
  State: TRegisterState;
  Descriptor: QWord;
  Buffer: array[0..127] of LongWord;
  Writer: TRingWriter;
  Index: LongInt;
  Found: Boolean;
begin
  CheckLayout(IntelRenderClass, RenderEngineBase, 'rcs0');
  CheckLayout(IntelCopyClass, CopyEngineBase, 'bcs0');
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase);
  CheckNumber(State[ContextMiMode], RenderEngineBase + $9C, 'rcs0: RING_MI_MODE at Gen12''s dword 60h');
  CheckNumber(State[ContextBatchOffset], RenderEngineBase + $158, 'rcs0: RING_BB_OFFSET at dword 70h');
  InitializeRegisterState(State, $12345000, 32768, QWord($ABCDE000) or (QWord($12) shl 32), True);
  CheckNumber(State[ContextRingStart], $12345000, 'the ring''s start');
  CheckNumber(State[ContextRingControl], (32768 - 4096) or 1, 'the ring''s control: size and valid');
  CheckNumber(State[ContextPdp0Low], $ABCDE000, 'the PML4''s low half');
  CheckNumber(State[ContextPdp0High], $12, 'the PML4''s high half');
  CheckNumber(State[ContextControl], $00090009, 'restore inhibited, synchronous switches inhibited');
  CheckNumber(State[ContextMiMode + 1] shr 16, StopRing, 'STOP_RING cleared (masked)');
  InitializeRegisterState(State, $12345000, 32768, 0, False);
  CheckNumber(State[ContextControl], $00090008, 'a restored context');
  Descriptor := ContextDescriptor($00456000, 5, IntelRenderClass, 0);
  CheckNumber(LongWord(Descriptor), $00456000 or $119, 'the descriptor''s low half (valid, privileged, 64-bit legacy)');
  CheckNumber(Descriptor shr 37, 5, 'the descriptor''s context id');
  Descriptor := ContextDescriptor($00456000, 7, IntelCopyClass, 0);
  CheckNumber(Descriptor shr 61, 3, 'the copy engine''s class in the descriptor');
  { A render job. }
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitInvalidate(Writer, IntelRenderClass, Gen12RenderAuxInvalidate);
  CheckNumber(Writer.Count, 6 + 16, 'the render invalidation with the AUX table''s (after the flush it needs)');
  EmitBatchStart(Writer, QWord($0000000123456000));
  CheckNumber(Writer.Count, 28, 'the batch start');
  CheckNumber(Buffer[23], MiBatchBufferStartGen8 or MiBatchBufferPpgtt, 'MI_BATCH_BUFFER_START in the PPGTT');
  CheckNumber(Buffer[24], $23456000, 'the batch''s low address');
  CheckNumber(Buffer[25], $1, 'the batch''s high address');
  EmitBreadcrumb(Writer, IntelRenderClass, $00800200, 77, 0);
  CheckNumber(Writer.Count, 44, 'the render breadcrumb');
  CheckNumber(Buffer[36], $00800200, 'the breadcrumb''s GGTT address');
  CheckNumber(Buffer[38], 77, 'the breadcrumb''s seqno');
  CheckNumber(Buffer[40], MiUserInterrupt, 'the user interrupt');
  Check(not Writer.Overflowed, 'no overflow');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitInvalidate(Writer, IntelCopyClass, Gen12CopyAuxInvalidate);
  EmitBreadcrumb(Writer, IntelCopyClass, $00800200, 9, 0);
  CheckNumber(Writer.Count, 14 + 12, 'a copy job''s commands');
  CheckNumber(Buffer[14 + 5], $00800200 or MiFlushDwUseGtt, 'the copy breadcrumb''s address');
  BeginRingWriter(Writer, @Buffer[0], 4);
  EmitBreadcrumb(Writer, IntelRenderClass, 0, 0, 0);
  Check(Writer.Overflowed and (Writer.Count = 4), 'a full writer stops');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitContextWorkarounds(Writer, IntelRenderClass);
  CheckNumber(Writer.Count and 1, 0, 'the context workarounds are an even number of dwords');
  Found := False;
  for Index := 0 to LongInt(Writer.Count) - 2 do
    if (Buffer[Index] = $6604) and (Buffer[Index + 1] = $E0040000) then
      Found := True;
  Check(Found, 'FF_MODE2''s timers among the context workarounds');
  { intel_engine_emit_ctx_wa: EMIT_BARRIER before and after (the flush
    PIPE_CONTROL with HDC and L3 flushes, then the invalidation with the
    pre-parser off and the AUX table's). }
  CheckNumber(Writer.Count, 2 * (6 + 1 + 6 + 1) + 14, 'Gen12: the workarounds between two barriers');
  CheckNumber(Buffer[0], $7A000004 or (1 shl 9), 'the first barrier''s flush: PIPE_CONTROL with HDC_PIPELINE_FLUSH');
  Check((Buffer[1] and (1 shl 27)) <> 0, 'and FLUSH_L3 (EMIT_FLUSH before 12.70)');
  CheckNumber(Buffer[14], $11000000 or 11, 'the LRI after the barrier');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitContextWorkarounds(Writer, IntelRenderClass, False, $4208);
  CheckNumber(Writer.Count, 2 * (6 + 1 + 6 + 8 + 1) + 14, 'with the AUX table''s invalidation in each barrier');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitInvalidate(Writer, IntelRenderClass, $4208);
  CheckNumber(Writer.Count, 6 + 1 + 6 + 8 + 1, 'gen12_needs_ccs_aux_inv: the flush PIPE_CONTROL before the invalidation');
  Check((Buffer[1] and (1 shl 27)) = 0, 'without FLUSH_L3 (EMIT_INVALIDATE alone)');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitContextWorkarounds(Writer, IntelCopyClass);
  CheckNumber(Writer.Count, 0, 'no context workarounds for the copy engine');
  RunSelfTestCommandTests;
end;

end.
