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
  Gen9 LP's GT as Linux 7.3.7 programs it (docs/architecture/
  intel-graphics-gen9.md, "The GT"). Every expected value is read from
  Linux's sources: __gen9_fw_ranges (intel_uncore.c), gen9_sseu_info_init
  and intel_sseu_make_rpcs (intel_sseu.c), gen9_read_clock_frequency,
  gen8_csb_parse, gen9_xcs/rcs_offsets with lrc_ring_mi_mode,
  lrc_ring_bb_offset, init_common_regs and lrc_setup_indirect_ctx
  (intel_lrc.c), lrc_descriptor, gen8_engine_cs.c's commands,
  gen9_init_indirectctx_bb, chv_setup_private_ppat, broxton_mocs_table,
  the workaround lists of intel_workarounds.c and wa_list_apply,
  gen6_rps_get_freq_caps and intel_gpu_freq, chv_get_stolen_reserved and
  bxt_check_bios_rc6_setup, and gen9_renderstate.c with
  render_state_setup.
}
unit Gen9GtTests;

{$mode objfpc}

interface

procedure RunGen9GtTests;

implementation

uses
  SysUtils,
  Abi.Graphics,
  Drivers.IntelEngineRegisters,
  Drivers.IntelForcewakeRanges,
  Drivers.IntelGtTopology,
  Drivers.IntelContextStatus,
  Drivers.IntelContextImage,
  Drivers.IntelRingCommands,
  Drivers.IntelGen8RingCommands,
  Drivers.IntelWorkaroundCommands,
  Drivers.IntelGen9ContextBatch,
  Drivers.IntelGen9WorkaroundLists,
  Drivers.IntelGen9RenderState,
  Drivers.IntelRpsPolicy,
  Drivers.IntelStolenReserved,
  IntelTestSupport;

procedure RunForcewakeChecks;
const
  R = ForcewakeMaskRender;
  G = ForcewakeMaskGt;
  M = ForcewakeMaskMedia;
  Offsets: array[0..27] of LongWord = ($0, $AFF, $B00, $1FFF, $2000, $26FF, $2700, $3000, $4000, $5200, $8130,
    $8140, $8800, $9400, $A270, $B000, $B480, $C800, $D000, $E000, $12000, $1A000, $22000, $24400, $30000, $3FFFF,
    $40000, $138170);
  Masks: array[0..27] of LongWord = (G, G, 0, 0, R, R, G, R, G, R, M, R, M, R or M, G, R, G, G, M, R, M, M, G, R,
    M, M, 0, 0);
var
  Index: LongInt;
begin
  for Index := 0 to High(Offsets) do
    CheckNumber(Gen9ForcewakeMaskOf(Offsets[Index]), Masks[Index],
      Format('Gen9 forcewake domains of %xh (__gen9_fw_ranges)', [Offsets[Index]]));
end;

procedure RunTopologyChecks;
var
  Topology: TIntelGtTopology;
  Buffer: array[0..63] of Byte;
  Header: ^TDrmI915QueryTopologyInfo;
begin
  { Gemini Lake's UHD 600: two subslices of six EUs (subslice 2 fused
    off; its EU byte must be ignored). }
  DecodeGen9LowPowerTopology((1 shl 25) or (4 shl 20), $FFC0C0, Topology);
  CheckNumber(Topology.SliceMask, 1, 'GLK 2x6: slice mask (GEN8_F2_S_ENA)');
  CheckNumber(Topology.SubsliceMask, 3, 'GLK 2x6: subslice mask (GEN9_F2_SS_DIS)');
  CheckNumber(Topology.SubsliceCount, 2, 'GLK 2x6: subslices');
  CheckNumber(Topology.EuTotal, 12, 'GLK 2x6: EUs');
  CheckNumber(Topology.EuPerSubslice, 6, 'GLK 2x6: EUs per subslice (DIV_ROUND_UP)');
  CheckNumber(Topology.SubsliceEuMasks[0], $3F, 'GLK 2x6: subslice 0''s EUs');
  CheckNumber(Topology.SubsliceEuMasks[2], 0, 'GLK 2x6: the fused subslice has none');
  Check(Topology.HasSubslicePowerGating and Topology.HasEuPowerGating, 'GLK 2x6: subslice and EU power gating');
  Check(not Topology.HasPooledEu, 'GLK 2x6: no pooled EUs');
  CheckNumber(Topology.MinEuInPool, 0, 'GLK 2x6: min_eu_in_pool 0');
  CheckNumber(Gen9RenderPowerClockState(Topology), $80000A88,
    'GLK 2x6: RPCS enable, 2 subslices, EUs 8/8 (intel_sseu_make_rpcs)');
  CheckNumber(TopologyQueryBytes(Topology), 16 + 1 + 1 + 3, 'GLK 2x6: topology answer (1 slice, 3x1 EU bytes)');
  BuildTopologyQuery(Topology, @Buffer[0]);
  Header := @Buffer[0];
  CheckNumber(Header^.MaxSlices, 1, 'GLK topology: max_slices');
  CheckNumber(Header^.MaxSubslices, 3, 'GLK topology: max_subslices');
  CheckNumber(Header^.MaxEusPerSubslice, 8, 'GLK topology: max_eus_per_subslice');
  CheckNumber(Header^.SubsliceOffset, 1, 'GLK topology: subslice_offset');
  CheckNumber(Header^.EuOffset, 2, 'GLK topology: eu_offset');
  CheckNumber(Header^.EuStride, 1, 'GLK topology: eu_stride');
  CheckNumber(Buffer[16], 1, 'GLK topology: the slice byte');
  CheckNumber(Buffer[17], 3, 'GLK topology: the subslice byte');
  CheckNumber(Buffer[18], $3F, 'GLK topology: subslice 0''s EU byte');
  CheckNumber(Buffer[20], 0, 'GLK topology: subslice 2''s EU byte');
  { Apollo Lake's HD 505: three subslices of six, pooled. }
  DecodeGen9LowPowerTopology(1 shl 25, $C0C0C0, Topology);
  CheckNumber(Topology.SubsliceMask, 7, 'APL 3x6: subslice mask');
  CheckNumber(Topology.EuTotal, 18, 'APL 3x6: EUs');
  Check(Topology.HasPooledEu, 'APL 3x6: pooled EUs');
  CheckNumber(Topology.MinEuInPool, 9, 'APL 3x6: min_eu_in_pool');
  CheckNumber(Gen9RenderPowerClockState(Topology), $80000B88, 'APL 3x6: RPCS with 3 subslices');
  { Timestamps. }
  CheckNumber(DecodeGen9TimestampFrequency(6, 0), 19200000, 'Gen9 LP timestamps: 19.2 MHz crystal, shift 3');
  CheckNumber(DecodeGen9TimestampFrequency(0, 0), 2400000, 'Gen9 LP timestamps: crystal >> 3');
  CheckNumber(DecodeGen9TimestampFrequency(1, 18 or (4 shl 12)), 19200000,
    'Gen9 timestamps from TIMESTAMP_OVERRIDE (19 MHz + 1/5)');
  { The MCR selector (gen9_wa_init_mcr). }
  CheckNumber(Gen9McrSelector(1, 7), 0, 'MCR: slice 0, subslice 0');
  CheckNumber(Gen9McrSelector(1, 6), $01000000, 'MCR: subslice 0 fused off, subslice 1');
end;

{ A Gen8 CSB entry: the status, the context id in the upper dword. }
function Gen8Entry(Status, ContextId: LongWord): QWord;
begin
  Result := (QWord(ContextId shl 5) shl 32) or Status;
end;

procedure RunCsbChecks;
var
  Ports: TExeclistPorts;
begin
  Check(Gen8CsbIsPromotion(Gen8Entry($1, 5)), 'gen8 CSB: idle to active promotes');
  Check(Gen8CsbIsPromotion(Gen8Entry($8002, 5)), 'gen8 CSB: preempted (lite restore) promotes');
  Check(not Gen8CsbIsPromotion(Gen8Entry($14, 5)), 'gen8 CSB: element switch and complete is a completion');
  Check(not Gen8CsbIsPromotion(Gen8Entry($18, 5)), 'gen8 CSB: active to idle is a completion');
  CheckNumber(Gen8CsbContextId(Gen8Entry($1, 1234)), 1234, 'gen8 CSB: the context id');
  ResetExeclistPorts(Ports);
  NoteExeclistSubmission(Ports, [5, 6], 2);
  Check(ApplyCsbEntry(Ports, Gen8Entry($1, 5), True) = CsbPromoted, 'gen8 CSB: the pair taken');
  CheckNumber(ActiveExeclistContext(Ports), 5, 'gen8 CSB: port 0 active');
  Check(ApplyCsbEntry(Ports, Gen8Entry($14, 5), True) = CsbCompleted, 'gen8 CSB: port 0 done');
  CheckNumber(ActiveExeclistContext(Ports), 6, 'gen8 CSB: port 1 active');
  Check(ApplyCsbEntry(Ports, Gen8Entry($18, 6), True) = CsbCompleted, 'gen8 CSB: port 1 done');
  Check(ExeclistPortsIdle(Ports), 'gen8 CSB: idle');
end;

procedure RunContextImageChecks;
var
  State: TRegisterState;
  Descriptor: QWord;
begin
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase, True);
  CheckNumber(State[1], $1100101B, 'gen9 rcs image: LRI(14, POSTED) without CS_MMIO');
  CheckNumber(State[ContextControl - 1], RenderEngineBase + $244, 'gen9 rcs image: CONTEXT_CONTROL');
  CheckNumber(State[ContextRingTail - 1], RenderEngineBase + $30, 'gen9 rcs image: RING_TAIL');
  CheckNumber(State[$1A], RenderEngineBase + $1C4, 'gen9 rcs image: RCS_INDIRECT_CTX at 1Ah');
  CheckNumber(State[$1C], RenderEngineBase + $1C8, 'gen9 rcs image: RCS_INDIRECT_CTX_OFFSET at 1Ch');
  CheckNumber(State[ContextTimestamp - 1], RenderEngineBase + $3A8, 'gen9 rcs image: CTX_TIMESTAMP');
  CheckNumber(State[ContextPdp0Low - 1], RenderEngineBase + $270, 'gen9 rcs image: PDP0_LDW');
  CheckNumber(State[$41], $11000001, 'gen9 rcs image: LRI(1) not posted for R_PWR_CLK_STATE');
  CheckNumber(State[$42], RenderEngineBase + $C8, 'gen9 rcs image: R_PWR_CLK_STATE');
  CheckNumber(State[$51], $11001057, 'gen9 rcs image: LRI(44, POSTED)');
  CheckNumber(State[Gen9ContextMiMode], RenderEngineBase + $9C, 'gen9 image: RING_MI_MODE at 54h (lrc_ring_mi_mode)');
  CheckNumber(State[Gen9ContextBatchOffset], RenderEngineBase + $158, 'gen9 image: RING_BB_OFFSET at 64h');
  CheckNumber(State[$68], RenderEngineBase + $600, 'gen9 image: GPR0 at 68h (lrc_ring_gpr0)');
  CheckNumber(State[$A6], RenderEngineBase + $67C, 'gen9 image: the last GPR');
  CheckNumber(State[$A8], RenderEngineBase + $68, 'gen9 image: the register after the GPRs');
  CheckNumber(State[$AA], $05000000, 'gen9 image: closed with MI_BATCH_BUFFER_END (no BIT(0))');
  LayOutRegisterState(State, IntelCopyClass, CopyEngineBase, True);
  CheckNumber(State[$41], $11001001, 'gen9 bcs image: LRI(1, POSTED)');
  CheckNumber(State[$42], CopyEngineBase + $200, 'gen9 bcs image: REG16(0x200)');
  CheckNumber(State[$AA], $05000000, 'gen9 bcs image: closed');
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase, True);
  InitializeRegisterState(State, $12345000, 32768, $ABCDE000, True, True);
  CheckNumber(State[ContextControl], $000F0009, 'gen9: restore inhibited, save inhibit and RS context cleared');
  CheckNumber(State[Gen9ContextMiMode + 1] shr 16, StopRing, 'gen9: STOP_RING cleared at 55h');
  InitializeRegisterState(State, $12345000, 32768, 0, False, True);
  CheckNumber(State[ContextControl], $000F0008, 'gen9: a restored context');
  SetIndirectContextBatch(State, $00ABC000, 192);
  CheckNumber(State[$1B], $00ABC003, 'gen9: the indirect context batch and its cache lines');
  CheckNumber(State[$1D], $980, 'gen9: GEN9_CTX_RCS_INDIRECT_CTX_OFFSET_DEFAULT << 6');
  Descriptor := Gen9ContextDescriptor($00456000, 5);
  CheckNumber(LongWord(Descriptor), $00456119, 'gen9 descriptor: valid, privileged, 64-bit legacy');
  CheckNumber(Descriptor shr 37, 5, 'gen9 descriptor: the context id at bit 37, no class or instance');
end;

procedure RunCommandChecks;
var
  Buffer: array[0..127] of LongWord;
  Writer: TRingWriter;
begin
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8Flush(Writer, IntelRenderClass, False);
  CheckNumber(Writer.Count, 12, 'gen9 render invalidate: a null PIPE_CONTROL, then the invalidation');
  CheckNumber(Buffer[0], $7A000004, 'GFX_OP_PIPE_CONTROL(6)');
  CheckNumber(Buffer[1], 0, 'the null PIPE_CONTROL''s flags');
  CheckNumber(Buffer[7], $00344C1C, 'gen8_emit_flush_rcs EMIT_INVALIDATE flags');
  CheckNumber(Buffer[8], $D0, 'LRC_PPHWSP_SCRATCH_ADDR');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8Flush(Writer, IntelVideoClass, False);
  CheckNumber(Buffer[0], $13244082, 'gen8_emit_flush_xcs: MI_FLUSH_DW+1, store index, TLB and BSD invalidate');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8Flush(Writer, IntelCopyClass, False);
  CheckNumber(Buffer[0], $13244002, 'gen8_emit_flush_xcs on the copy engine');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8Breadcrumb(Writer, IntelRenderClass, $00800200, 77, $00801C8);
  CheckNumber(Writer.Count, 22, 'gen8 render breadcrumb with the busy-wait');
  CheckNumber(Buffer[1], $00141021, 'gen8_emit_fini_breadcrumb_rcs: the flush');
  CheckNumber(Buffer[7], $01104080, 'gen8_emit_ggtt_write_rcs flags');
  CheckNumber(Buffer[8], $00800200, 'the seqno address');
  CheckNumber(Buffer[10], 77, 'the seqno');
  CheckNumber(Buffer[12], MiUserInterrupt, 'MI_USER_INTERRUPT');
  CheckNumber(Buffer[15], $0E40C002, 'gen8 MI_SEMAPHORE_WAIT: GGTT, poll, SAD_EQ_SDD');
  CheckNumber(Buffer[17], $00801C8, 'the preemption dword');
  CheckNumber(Buffer[20], MiArbCheck, 'gen8_emit_wa_tail');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8Breadcrumb(Writer, IntelCopyClass, $00800200, 9, 0);
  CheckNumber(Writer.Count, 8, 'gen8 xcs breadcrumb without the busy-wait');
  CheckNumber(Buffer[0], $13004002, 'gen8_emit_ggtt_write: MI_FLUSH_DW+1 | OP_STOREDW');
  CheckNumber(Buffer[1], $00800204, 'the address with MI_FLUSH_DW_USE_GTT');
  CheckNumber(Buffer[3], 9, 'the xcs seqno');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitGen8SecureBatchStart(Writer, $00200000);
  CheckNumber(Buffer[1], $18800001, 'a secure batch: MI_BATCH_BUFFER_START_GEN8 without BIT(8)');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  Writer.Gen9 := True;
  EmitContextWorkarounds(Writer, IntelRenderClass);
  CheckNumber(Writer.Count, 44, 'gen9 context workarounds: barrier, LRI(9), barrier');
  CheckNumber(Buffer[12], $11000011, 'gen9 context workarounds: MI_LOAD_REGISTER_IMM(9)');
  CheckNumber(Buffer[13], $2580, 'GEN8_CS_CHICKEN1 first (sorted)');
  CheckNumber(Buffer[14], $00070004, 'GEN8_CS_CHICKEN1: 3D and GPGPU mid-command preemption off');
  CheckNumber(Buffer[16], $02000200, 'GEN9_WM_CHICKEN3');
  CheckNumber(Buffer[18], $00420042, 'CACHE_MODE_1');
  CheckNumber(Buffer[20], $01000100, 'COMMON_SLICE_CHICKEN2');
  CheckNumber(Buffer[22], $80308030, 'HDC_CHICKEN0');
  CheckNumber(Buffer[24], $20002000, 'HALF_SLICE_CHICKEN2');
  CheckNumber(Buffer[26], $00080000, 'GEN9_HALF_SLICE_CHICKEN5: CCS TLB prefetch off');
  CheckNumber(Buffer[28], $00140014, 'GEN9_HALF_SLICE_CHICKEN7');
  CheckNumber(Buffer[29], $E4F0, 'GEN8_ROW_CHICKEN last');
  CheckNumber(Buffer[30], $81008100, 'GEN8_ROW_CHICKEN on Gemini Lake');
  CheckNumber(Buffer[31], MiNoop, 'the LRI''s MI_NOOP');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  Writer.Gen9 := True;
  EmitContextWorkarounds(Writer, IntelRenderClass, True);
  CheckNumber(Buffer[30], $81208120, 'GEN8_ROW_CHICKEN on Broxton (STALL_DOP_GATING_DISABLE)');
end;

procedure RunBatchChecks;
var
  Page: array[0..1023] of LongWord;
  Bytes: LongWord;
  State: TGen9RenderState;
begin
  Bytes := BuildGen9IndirectContextBatch(@Page[0], $00011100, False);
  CheckNumber(Bytes, 192, 'gen9_init_indirectctx_bb: three cache lines');
  CheckNumber(Page[0], $04000000, 'MI_ARB_ON_OFF | MI_ARB_DISABLE');
  CheckNumber(Page[1], $12400002, 'MI_STORE_REGISTER_MEM_GEN8 | MI_SRM_LRM_GLOBAL_GTT');
  CheckNumber(Page[2], $B118, 'GEN8_L3SQCREG4');
  CheckNumber(Page[3], $00011100, 'the scratch dword');
  CheckNumber(Page[7], $40600000, '0x40400000 | GEN8_LQSC_FLUSH_COHERENT_LINES');
  CheckNumber(Page[9], $00100020, 'CS stall and DC flush');
  CheckNumber(Page[14], $14C00002, 'MI_LOAD_REGISTER_MEM_GEN8 | MI_SRM_LRM_GLOBAL_GTT');
  CheckNumber(Page[19], $08304000, 'WaClearSlmSpaceAtContextSwitch flags');
  CheckNumber(Page[20], $D0, 'its scratch write');
  CheckNumber(Page[24], $11000005, 'emit_lri of 3');
  CheckNumber(Page[26], $10000000, 'COMMON_SLICE_CHICKEN2: gather at set shader off');
  CheckNumber(Page[28], $00020002, 'FF_SLICE_CHICKEN: CL provoking vertex fix');
  CheckNumber(Page[30], $10001000, '_3D_CHICKEN3: SF provoking vertex fix');
  CheckNumber(Page[32], $04000001, 'MI_ARB_ON_OFF | MI_ARB_ENABLE');
  Bytes := BuildGen9IndirectContextBatch(@Page[0], $00011100, True);
  CheckNumber(Page[32], $70050004, 'GEN9_MEDIA_POOL_STATE with pooled EUs');
  CheckNumber(Page[34], $00777000, 'the 3x6 pool configuration');
  CheckNumber(Page[38], $04000001, 'arbitration back on after it');
  CheckNumber(Bytes, 192, 'still three cache lines');
  Check(BuildGen9RenderState(@Page[0], $00200000, False, State), 'gen9 render state laid out');
  CheckNumber(State.BatchBytes, 960 * 4, 'gen9_null_state_batch: 960 dwords');
  CheckNumber(State.AuxiliaryOffset, 960 * 4, 'the auxiliary batch after the cache-line padding');
  CheckNumber(State.AuxiliaryBytes, 8, 'without pooled EUs only MI_BATCH_BUFFER_END (8 aligned)');
  CheckNumber(Page[0], $7A000004, 'the null state''s first dword');
  CheckNumber(Page[490], $00200001, 'relocation at 7A8h: the batch''s address added');
  CheckNumber(Page[491], 0, 'its upper dword');
  CheckNumber(Page[499], $00200001, 'relocation at 7CCh');
  CheckNumber(Page[960], $05000000, 'MI_BATCH_BUFFER_END');
  Check(BuildGen9RenderState(@Page[0], $00200000, True, State), 'gen9 render state with pooled EUs');
  CheckNumber(Page[960], $70050004, 'the media pool state in the auxiliary batch');
  CheckNumber(State.AuxiliaryBytes, 32, 'seven dwords aligned to 8 bytes');
end;

procedure RunTableChecks;
var
  Write: Boolean;
  Workaround: TGen9Workaround;
begin
  CheckNumber(Gen9PrivatePatLow, $00000040, 'chv_setup_private_ppat: index 0 snooped');
  CheckNumber(Gen9PrivatePatHigh, $40404040, 'chv_setup_private_ppat: indices 4-7 snooped');
  CheckNumber(Gen9MocsControl(0), $09, 'broxton MOCS 0: uncached');
  CheckNumber(Gen9MocsControl(1), $30, 'broxton MOCS 1: the PTE''s caching, LRU 3');
  CheckNumber(Gen9MocsControl(2), $39, 'broxton MOCS 2: cached');
  CheckNumber(Gen9MocsControl(63), $30, 'unused MOCS entries take I915_MOCS_PTE''s');
  CheckNumber(Gen9L3ControlPair(0), $00300010, 'LNCFCMOCS0: uncached and WB');
  CheckNumber(Gen9L3ControlPair(1), $00300030, 'LNCFCMOCS1');
  CheckNumber(Gen9L3ControlPair(31), $00300030, 'LNCFCMOCS31');
  CheckNumber(Gen9RenderWorkarounds[0].Offset, $20D4, 'render list sorted: GEN9_CSFE_CHICKEN1_RCS first');
  CheckNumber(Gen9RenderWorkarounds[3].SetBits, $00F84000, 'GEN8_L3SQCREG1: 62 general and 2 high priority credits');
  CheckNumber(Gen9RenderWorkarounds[4].Clear, $00600000, 'GEN8_L3SQCREG4: the flush and the atomics bits merged');
  CheckNumber(Gen9RenderWorkarounds[5].Clear, $00000104, 'BDW_SCRATCH1 merged');
  CheckNumber(Gen9WorkaroundValue(Gen9RenderWorkarounds[3], $12345678, Write), $12F85678, 'wa_list_apply: clear, set');
  Check(Write, 'wa_list_apply: a changed register is written');
  Gen9WorkaroundValue(Gen9RenderWorkarounds[3], $12F87678, Write);
  Check(not Write, 'wa_list_apply: an unchanged register is not');
  Workaround := Gen9RenderWorkarounds[0];
  CheckNumber(Gen9WorkaroundValue(Workaround, $FFFFFFFF, Write), $00040004, 'a masked register is written as set');
  Check(Write, 'a masked register is always written');
  CheckNumber(Gen9Whitelist[0], $2248, 'whitelist: GEN9_CTX_PREEMPT_REG');
  CheckNumber(Gen9Whitelist[3], $7304, 'whitelist: GEN8_HDC_CHICKEN1');
  CheckNumber(GeminiLakeWhitelistExtra, $731C, 'whitelist: GEN9_SLICE_COMMON_ECO_CHICKEN1 on Gemini Lake');
end;

procedure RunPowerChecks;
var
  Rps: TIntelRps;
  Base: QWord;
  Size: QWord;
begin
  DecodeGen9LowPowerRpsCaps(($2D shl 16) or ($12 shl 8) or $06, Rps);
  CheckNumber(Rps.Rp0, 45, 'BXT_RP_STATE_CAP: RP0 from bits 23:16, unscaled');
  CheckNumber(Rps.Rp1, 18, 'RP1 from bits 15:8');
  CheckNumber(Rps.Rpn, 6, 'RPn from bits 7:0');
  CheckNumber(RpsMegahertz(Rps.Rp0), 750, 'intel_gpu_freq: 45 x 50 / 3');
  CheckNumber(RpsMegahertz(Rps.Rpn), 100, 'RPn in MHz');
  CheckNumber(RpsRequest(Rps.Rp1), $09000000, 'GEN9_FREQUENCY(RP1) for GEN6_RC_VIDEO_FREQ');
  Check(DecodeGen9StolenReserved($7B800181, Base, Size), 'GEN6_STOLEN_RESERVED enabled');
  CheckNumber(Base, $7B800000, 'reserved base (bits 31:20)');
  CheckNumber(Size, 8 * 1024 * 1024, 'reserved size 8M (bits 8:7 = 3)');
  Check(not DecodeGen9StolenReserved($7B800180, Base, Size), 'not enabled: no reserved area');
  Check(Gen9Rc6ContextPlaced($7BF00000, $7B800000, 8 * 1024 * 1024), 'RC6 context inside the reserved area');
  Check(not Gen9Rc6ContextPlaced($7BFFF000, $7B800000, 8 * 1024 * 1024), 'RC6 context page past its end');
  Check(not Gen9Rc6ContextPlaced($7B000000, $7B800000, 8 * 1024 * 1024), 'RC6 context below it');
  Check(not Gen9Rc6ContextPlaced($7B800000, $7B800000, 0), 'no reserved area');
end;

procedure RunGen9GtTests;
begin
  RunForcewakeChecks;
  RunTopologyChecks;
  RunCsbChecks;
  RunContextImageChecks;
  RunCommandChecks;
  RunBatchChecks;
  RunTableChecks;
  RunPowerChecks;
end;

end.
