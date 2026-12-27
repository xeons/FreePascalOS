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

  The lists and tables follow Linux's drivers/gpu/drm/i915/gt/
  intel_workarounds.c (gen9_gt_workarounds_init, gen9_wa_init_mcr,
  rcs_engine_wa_init, gen9_whitelist_build, glk_whitelist_build,
  wa_list_apply), gt/intel_ggtt.c (chv_setup_private_ppat) and
  gt/intel_mocs.c (broxton_mocs_table, get_entry_control, get_entry_l3cc,
  l3cc_combine), with the values of gt/intel_gt_regs.h:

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
  Gen9 LP's workaround lists and memory tables as values
  (docs/architecture/intel-graphics-gen9.md, "The GT"): Linux's merged and
  sorted render engine list, the whitelist, Cherryview's private PAT, the
  MOCS table and its L3 control pairs, the MCR selector's value and
  wa_list_apply's read-modify-write rule. Drivers.IntelGen9Workarounds
  writes them. Pure: tested on the host.
}
unit Drivers.IntelGen9WorkaroundLists;

{$mode objfpc}

interface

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

const
  Gen8McrSliceMask = $3 shl 26;
  Gen8McrSubsliceMask = $3 shl 24;

implementation

const
  Gen8McrSliceShift = 26;
  Gen8McrSubsliceShift = 24;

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

end.
