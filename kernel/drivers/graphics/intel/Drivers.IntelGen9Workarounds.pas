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

  The workaround lists follow Linux's drivers/gpu/drm/i915/gt/
  intel_workarounds.c (gen9_gt_workarounds_init, gen9_wa_init_mcr,
  rcs_engine_wa_init, gen9_whitelist_build, glk_whitelist_build,
  wa_list_apply, intel_engine_apply_whitelist), i915/intel_clock_gating.c
  (bxt_init_clock_gating), gt/intel_ggtt.c (chv_setup_private_ppat) and
  gt/intel_mocs.c (broxton_mocs_table, intel_mocs_init,
  intel_mocs_init_engine), with the values of gt/intel_gt_regs.h:

  Copyright 2014-2018 Intel Corporation
  Copyright 2015 Intel Corporation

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
  Gen9 LP's GT workarounds (docs/architecture/intel-graphics-gen9.md, "The
  GT"), as Linux applies them to Broxton and Gemini Lake: the GT-wide list
  (the MCR selector pointed at the first enabled slice and subslice, the
  GAM TLB kill logic and HDC invalidation off; on Broxton the SDE and HDC
  request clock gating off), the render engine's list, the registers user
  batches may write on the render engine (none elsewhere), Cherryview's
  private PAT (snooped indices 0 and 4-7, uncached 1-3), and the MOCS
  tables: one per engine on Gen9, the render engine's L3 control pairs.

  A register with bits to clear is read, changed and written only when it
  changes (wa_list_apply); a masked one is written as is. The lists are
  Linux's merged and sorted results.
}
unit Drivers.IntelGen9Workarounds;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

type
  TGen9Workaround = record
    Offset: LongWord;
    Clear: LongWord;
    SetBits: LongWord;
  end;

const
  { The render engine's list (rcs_engine_wa_init, Gemini Lake; Broxton
    adds FF_SLICE_CS_CHICKEN2). }
  Gen9RenderWorkaroundCount = 6;
  Gen9RenderWorkarounds: array[0..Gen9RenderWorkaroundCount - 1] of TGen9Workaround = (
    { WaContextSwitchWithConcurrentTLBInvalidate: GEN9_CSFE_CHICKEN1_RCS. }
    (Offset: $20D4; Clear: 0; SetBits: $00040004),
    { GEN7_FF_SLICE_CS_CHICKEN1: GEN9_FFSC_PERCTX_PREEMPT_CTRL. }
    (Offset: $20E0; Clear: 0; SetBits: $40004000),
    { Disable atomics in L3: GEN9_SCRATCH_LNCF1. }
    (Offset: $B008; Clear: $00000001; SetBits: 0),
    { WaProgramL3SqcReg1DefaultForPerf: GEN8_L3SQCREG1 credits 62/2. }
    (Offset: $B100; Clear: $00FFC000; SetBits: $00F84000),
    { WaOCLCoherentLineFlush and the non-IA atomics off: GEN8_L3SQCREG4. }
    (Offset: $B118; Clear: $00600000; SetBits: $00200000),
    { WaEnableLbsSlaRetryTimerDecrement, EVICTION_PERF_FIX off:
      BDW_SCRATCH1. }
    (Offset: $B11C; Clear: $00000104; SetBits: $00000004));
  { WaDisablePooledEuLoadBalancingFix:bxt. }
  BroxtonFfSliceCsChicken2: TGen9Workaround = (Offset: $20E4; Clear: 0; SetBits: $04000400);
  { gen9_whitelist_build, sorted: GEN9_CTX_PREEMPT_REG, GEN8_CS_CHICKEN1,
    COMMON_SLICE_CHICKEN2, GEN8_HDC_CHICKEN1; Gemini Lake adds
    GEN9_SLICE_COMMON_ECO_CHICKEN1. }
  Gen9Whitelist: array[0..3] of LongWord = ($2248, $2580, $7014, $7304);
  GeminiLakeWhitelistExtra = $731C;
  { chv_setup_private_ppat. }
  Gen9PrivatePatLow = $00000040;
  Gen9PrivatePatHigh = $40404040;
  { broxton_mocs_table: 0 uncached, 1 the PTE's caching, 2 cached in L3;
    the rest take entry 1 (I915_MOCS_PTE). }
  BroxtonMocsControl: array[0..2] of LongWord = ($00000009, $00000030, $00000039);
  BroxtonMocsL3: array[0..2] of LongWord = ($0010, $0030, $0030);
  BroxtonUnusedMocsEntry = 1;
  Gen9MocsEntries = 64;

{ wa_list_apply's step: the value written to a register holding Old
  (and whether it is written). }
function Gen9WorkaroundValue(const Workaround: TGen9Workaround; Old: LongWord; out Write: Boolean): LongWord;
{ The MCR selector's value for the first enabled slice and subslice
  (gen9_wa_init_mcr), with the mask it replaces. }
function Gen9McrSelector(SliceMask, SubsliceMask: LongWord): LongWord;
{ An engine's MOCS table entry and the render engine's L3 control pair
  (two entries per register) as intel_mocs.c writes them. }
function Gen9MocsControl(Index: LongWord): LongWord;
function Gen9L3ControlPair(Index: LongWord): LongWord;

procedure ApplyGen9GtWorkarounds(Gpu: PIntelGpu);
procedure ProgramGen9PrivatePat(Gpu: PIntelGpu);
{ intel_mocs_init: the L3 control pairs (the engines' tables come with
  each engine's start). }
procedure ProgramGen9Mocs(Gpu: PIntelGpu);
{ intel_mocs_init_engine: the engine's table; the L3 pairs on render. }
procedure ProgramGen9EngineMocs(Gpu: PIntelGpu; Engine: PIntelEngine);
{ The engine's workarounds and whitelist. }
procedure ApplyGen9EngineWorkarounds(Gpu: PIntelGpu; Engine: PIntelEngine);

implementation

uses
  Drivers.IntelPlatforms,
  Drivers.IntelMmio,
  Drivers.IntelRingCommands;

const
  Gen8McrSelector = $FDC;
  Gen8McrSliceShift = 26;
  Gen8McrSubsliceShift = 24;
  Gen8McrSliceMask = $3 shl Gen8McrSliceShift;
  Gen8McrSubsliceMask = $3 shl Gen8McrSubsliceShift;
  GamEcoCheck = $4090;
  { BDW_DISABLE_HDC_INVALIDATION, ECOCHK_DIS_TLB. }
  GamEcoCheckBits = (1 shl 25) or (1 shl 8);
  Gen8UnitClockGateControl6 = $9430;
  Gen8SdeUnitClockGateDisable = 1 shl 14;
  Gen8HdcUnitClockGateDisableHdcRequest = 1 shl 28;
  Gen8PrivatePatLowRegister = $40E0;
  Gen8PrivatePatHighRegister = $40E4;
  Gen9L3CacheControl = $B020;
  RingForceToNonPrivileged = $4D0;
  RingNonPrivilegedSlots = 12;
  RingNoPid = $94;

function LowestBit(Mask: LongWord): LongWord;
begin
  Result := 0;
  while (Result < 31) and ((Mask and (LongWord(1) shl Result)) = 0) do
    Inc(Result);
end;

function Gen9WorkaroundValue(const Workaround: TGen9Workaround; Old: LongWord; out Write: Boolean): LongWord;
begin
  if Workaround.Clear = 0 then
    Old := 0;
  Result := (Old and not Workaround.Clear) or Workaround.SetBits;
  Write := (Result <> Old) or (Workaround.Clear = 0);
end;

function Gen9McrSelector(SliceMask, SubsliceMask: LongWord): LongWord;
begin
  Result := ((LowestBit(SliceMask) shl Gen8McrSliceShift) and Gen8McrSliceMask) or
    ((LowestBit(SubsliceMask) shl Gen8McrSubsliceShift) and Gen8McrSubsliceMask);
end;

function Gen9MocsControl(Index: LongWord): LongWord;
begin
  if Index <= High(BroxtonMocsControl) then
    Result := BroxtonMocsControl[Index]
  else
    Result := BroxtonMocsControl[BroxtonUnusedMocsEntry];
end;

function L3Of(Index: LongWord): LongWord;
begin
  if Index <= High(BroxtonMocsL3) then
    Result := BroxtonMocsL3[Index]
  else
    Result := BroxtonMocsL3[BroxtonUnusedMocsEntry];
end;

function Gen9L3ControlPair(Index: LongWord): LongWord;
begin
  Result := L3Of(2 * Index) or (L3Of(2 * Index + 1) shl 16);
end;

procedure Apply(Gpu: PIntelGpu; const Workaround: TGen9Workaround);
var
  Old: LongWord;
  Value: LongWord;
  Write: Boolean;
begin
  Old := 0;
  if Workaround.Clear <> 0 then
    Old := IntelRead32(Gpu^.Mmio, Workaround.Offset);
  Value := Gen9WorkaroundValue(Workaround, Old, Write);
  if Write then
    IntelWrite32(Gpu^.Mmio, Workaround.Offset, Value);
end;

procedure ApplyGen9GtWorkarounds(Gpu: PIntelGpu);
var
  Workaround: TGen9Workaround;
begin
  { Sorted by offset, as the list is. }
  Workaround.Offset := Gen8McrSelector;
  Workaround.Clear := Gen8McrSliceMask or Gen8McrSubsliceMask;
  Workaround.SetBits := Gen9McrSelector(Gpu^.Topology.SliceMask, Gpu^.Topology.SubsliceMask);
  Apply(Gpu, Workaround);
  Workaround.Offset := GamEcoCheck;
  Workaround.Clear := GamEcoCheckBits;
  Workaround.SetBits := GamEcoCheckBits;
  Apply(Gpu, Workaround);
  { bxt_init_clock_gating (Gemini Lake's is display only). }
  if Gpu^.Facts.Platform = IntelPlatformBroxton then
    IntelWrite32(Gpu^.Mmio, Gen8UnitClockGateControl6, IntelRead32(Gpu^.Mmio, Gen8UnitClockGateControl6) or
      Gen8SdeUnitClockGateDisable or Gen8HdcUnitClockGateDisableHdcRequest);
end;

procedure ProgramGen9PrivatePat(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, Gen8PrivatePatLowRegister, Gen9PrivatePatLow);
  IntelWrite32(Gpu^.Mmio, Gen8PrivatePatHighRegister, Gen9PrivatePatHigh);
end;

procedure ProgramL3Control(Gpu: PIntelGpu);
var
  Index: LongWord;
begin
  for Index := 0 to Gen9MocsEntries div 2 - 1 do
    IntelWrite32(Gpu^.Mmio, Gen9L3CacheControl + Index * 4, Gen9L3ControlPair(Index));
end;

procedure ProgramGen9Mocs(Gpu: PIntelGpu);
begin
  ProgramL3Control(Gpu);
end;

{ mocs_offset: __GEN9_RCS0_MOCS0 and the others. }
function EngineMocsBase(Engine: PIntelEngine): LongWord;
begin
  case Engine^.EngineClass of
    IntelRenderClass: Result := $C800;
    IntelVideoClass: Result := $C900 + Engine^.Instance * $100;
    IntelVideoEnhancementClass: Result := $CB00;
  else
    Result := $CC00;
  end;
end;

procedure ProgramGen9EngineMocs(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  Index: LongWord;
  Base: LongWord;
begin
  Base := EngineMocsBase(Engine);
  for Index := 0 to Gen9MocsEntries - 1 do
    IntelWrite32(Gpu^.Mmio, Base + Index * 4, Gen9MocsControl(Index));
  if Engine^.EngineClass = IntelRenderClass then
    ProgramL3Control(Gpu);
end;

procedure ApplyGen9EngineWorkarounds(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  Index: LongInt;
  Slot: LongWord;
  Count: LongWord;
begin
  { xcs_engine_wa_init and the whitelist have nothing for Gen9 LP's
    other engines: their slots are left alone. }
  if Engine^.EngineClass <> IntelRenderClass then
    Exit;
  for Index := 0 to 1 do
    Apply(Gpu, Gen9RenderWorkarounds[Index]);
  if Gpu^.Facts.Platform = IntelPlatformBroxton then
    Apply(Gpu, BroxtonFfSliceCsChicken2);
  for Index := 2 to Gen9RenderWorkaroundCount - 1 do
    Apply(Gpu, Gen9RenderWorkarounds[Index]);
  Count := 0;
  for Index := 0 to High(Gen9Whitelist) do
  begin
    IntelWrite32(Gpu^.Mmio, Engine^.Base + RingForceToNonPrivileged + Count * 4, Gen9Whitelist[Index]);
    Inc(Count);
  end;
  if Gpu^.Facts.Platform = IntelPlatformGeminiLake then
  begin
    IntelWrite32(Gpu^.Mmio, Engine^.Base + RingForceToNonPrivileged + Count * 4, GeminiLakeWhitelistExtra);
    Inc(Count);
  end;
  for Slot := Count to RingNonPrivilegedSlots - 1 do
    IntelWrite32(Gpu^.Mmio, Engine^.Base + RingForceToNonPrivileged + Slot * 4, Engine^.Base + RingNoPid);
end;

end.
