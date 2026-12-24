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
  Drivers.IntelGen9WorkaroundLists'.
}
unit Drivers.IntelGen9Workarounds;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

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
  Drivers.IntelRingCommands,
  Drivers.IntelGen9WorkaroundLists;

const
  Gen8McrSelector = $FDC;
  GamEcoCheck = $4090;
  { BDW_DISABLE_HDC_INVALIDATION, ECOCHK_DIS_TLB. }
  GamEcoCheckBits = (1 shl 25) or (1 shl 8);
  Gen8UnitClockGateControl6 = $9430;
  Gen8SdeUnitClockGateDisable = 1 shl 14;
  Gen8HdcUnitClockGateDisableHdcRequest = 1 shl 28;
  { gtt_write_workarounds: GEN8_L3_LRA_1_GPGPU with
    GEN9_L3_LRA_1_GPGPU_DEFAULT_VALUE_BXT (WaIncreaseDefaultTLBEntries),
    GEN8_GAMW_ECO_DEV_RW_IA's GAMW_ECO_ENABLE_64K_IPS_FIELD (64K pages,
    up to Gen10) and HSW_GTT_CACHE_EN's GTT_CACHE_EN_ALL
    (WaGttCachingOffByDefault; no 2M pages on Gen9 LP). }
  Gen8L3LraGpgpu = $4DD4;
  Gen9LowPowerL3LraGpgpuDefault = $5FF101FF;
  Gen8GamwEcoDevice = $4080;
  GamwEcoEnable64kIps = $F;
  GttCacheEnable = $4024;
  GttCacheEnableAll = LongWord($F0007FFF);
  Gen8PrivatePatLowRegister = $40E0;
  Gen8PrivatePatHighRegister = $40E4;
  Gen9L3CacheControl = $B020;
  RingForceToNonPrivileged = $4D0;
  RingNonPrivilegedSlots = 12;
  RingNoPid = $94;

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
  { i915_ppgtt_init_hw's gtt_write_workarounds (at load, after a reset,
    after a resume). }
  if Gpu^.Facts.IsGen9LowPower then
  begin
    IntelWrite32(Gpu^.Mmio, Gen8L3LraGpgpu, Gen9LowPowerL3LraGpgpuDefault);
    IntelWrite32(Gpu^.Mmio, Gen8GamwEcoDevice, IntelRead32(Gpu^.Mmio, Gen8GamwEcoDevice) or GamwEcoEnable64kIps);
    IntelWrite32(Gpu^.Mmio, GttCacheEnable, GttCacheEnableAll);
  end;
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
  for Index := 0 to Gen9MocsEntries div 2 - 1 do { unsigned-loop: Gen9MocsEntries is the constant 64 }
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
  for Index := 0 to Gen9MocsEntries - 1 do { unsigned-loop: Gen9MocsEntries is the constant 64 }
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
