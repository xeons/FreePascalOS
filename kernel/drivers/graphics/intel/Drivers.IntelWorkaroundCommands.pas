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

  The context workarounds are Linux's gen12_ctx_workarounds_init,
  gen9_ctx_workarounds_init, bxt_ctx_workarounds_init and
  glk_ctx_workarounds_init (drivers/gpu/drm/i915/gt/intel_workarounds.c),
  written as intel_engine_emit_ctx_wa writes them:

  Copyright 2014-2018 Intel Corporation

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
  The Gen12 render context's workarounds as one MI_LOAD_REGISTER_IMM
  (docs/architecture/intel-graphics.md, "GT"), written at the start of every render
  context's first job: a context starts from the engine's power-on state
  (restore inhibited), so it inherits none. Masked registers get their
  bits with the mask; the others get only the bits set, as Linux writes
  them. Gen9's list (all masked registers, merged and sorted as Linux
  keeps it) and Gen12's are fenced by the render engine's EMIT_BARRIER
  before and after, as intel_engine_emit_ctx_wa.
  Pure: tested on the host.
}
unit Drivers.IntelWorkaroundCommands;

{$mode objfpc}

interface

uses
  Drivers.IntelRingCommands;

const
  HizChicken = $7018;
  Gen11CommonSliceChicken3 = $7304;

{ AuxRegister: the render engine's AUX table invalidation register on
  Gen12 (0: none), for the barriers. }
procedure EmitContextWorkarounds(var Writer: TRingWriter; EngineClass: TIntelEngineClass; Broxton: Boolean = False;
  AuxRegister: LongWord = 0);

const
  Gen9ContextWorkaroundCount = 9;
  { (offset, value) of Gemini Lake's list; Broxton's GEN8_ROW_CHICKEN
    also has STALL_DOP_GATING_DISABLE. }
  Gen9ContextWorkarounds: array[0..Gen9ContextWorkaroundCount * 2 - 1] of LongWord = (
    { GEN8_CS_CHICKEN1: WaDisable3DMidCmdPreemption,
      WaDisableGPGPUMidCmdPreemption (command level). }
    $2580, $00070004,
    { GEN9_WM_CHICKEN3: WaClearHIZ_WM_CHICKEN3. }
    $5588, $02000200,
    { CACHE_MODE_1: Wa4x4STCOptimizationDisable,
      WaDisablePartialResolveInVc. }
    $7004, $00420042,
    { COMMON_SLICE_CHICKEN2: WaToEnableHwFixForPushConstHWBug. }
    $7014, $01000100,
    { HDC_CHICKEN0: WaForceContextSaveRestoreNonCoherent,
      WaForceEnableNonCoherent. }
    $7300, $80308030,
    { HALF_SLICE_CHICKEN2: WaDisableSTUnitPowerOptimization. }
    $E180, $20002000,
    { GEN9_HALF_SLICE_CHICKEN5: WaCcsTlbPrefetchDisable. }
    $E188, $00080000,
    { GEN9_HALF_SLICE_CHICKEN7: WaEnableYV12BugFixInHalfSliceChicken7,
      WaEnableSamplerGPGPUPreemptionSupport. }
    $E194, $00140014,
    { GEN8_ROW_CHICKEN: WaClearFlowControlGpgpuContextSave,
      WaDisablePartialInstShootdown. }
    $E4F0, $81008100);
  BroxtonRowChicken = $81208120;

implementation

uses
  Drivers.IntelEngineRegisters,
  Drivers.IntelGen8RingCommands;

const
  Gen12DisableCpsAwareColorPipe = 1 shl 9;
  Gen8CsChicken1 = $2580;
  PreemptGpgpuLevelMask = $6;
  PreemptGpgpuThreadGroupLevel = $2;
  Gen12FfMode2 = $6604;
  FfMode2Value = LongWord((224 shl 24) or (4 shl 16));
  HzDepthTestLeGeOptimizationDisable = 1 shl 13;
  CommonSliceChicken4 = $7300;
  DisableTdcLoadBalancingCalculation = 1 shl 6;
  Gen8WmChicken2 = $5584;
  WaitOnDepthStallDoneDisable = 1 shl 5;

function Masked(Bits: LongWord): LongWord;
begin
  Result := (Bits shl 16) or Bits;
end;

procedure EmitRegister(var Writer: TRingWriter; Offset, Value: LongWord);
begin
  EmitDword(Writer, Offset);
  EmitDword(Writer, Value);
end;

procedure EmitGen9ContextWorkarounds(var Writer: TRingWriter; Broxton: Boolean);
var
  Index: LongInt;
begin
  EmitRenderBarrier(Writer, 0);
  EmitDword(Writer, MiLoadRegisterImmediate(Gen9ContextWorkaroundCount));
  for Index := 0 to Gen9ContextWorkaroundCount - 1 do
    if Broxton and (Gen9ContextWorkarounds[Index * 2] = $E4F0) then
      EmitRegister(Writer, Gen9ContextWorkarounds[Index * 2], BroxtonRowChicken)
    else
      EmitRegister(Writer, Gen9ContextWorkarounds[Index * 2], Gen9ContextWorkarounds[Index * 2 + 1]);
  EmitDword(Writer, MiNoop);
  EmitRenderBarrier(Writer, 0);
end;

procedure EmitContextWorkarounds(var Writer: TRingWriter; EngineClass: TIntelEngineClass; Broxton: Boolean;
  AuxRegister: LongWord);
const
  Registers = 6;
begin
  if EngineClass <> IntelRenderClass then
    Exit;
  if Writer.Gen9 then
  begin
    EmitGen9ContextWorkarounds(Writer, Broxton);
    Exit;
  end;
  EmitRenderBarrier(Writer, AuxRegister);
  EmitDword(Writer, MiLoadRegisterImmediate(Registers));
  EmitRegister(Writer, Gen11CommonSliceChicken3, Masked(Gen12DisableCpsAwareColorPipe));
  EmitRegister(Writer, Gen8CsChicken1, (PreemptGpgpuLevelMask shl 16) or PreemptGpgpuThreadGroupLevel);
  EmitRegister(Writer, Gen12FfMode2, FfMode2Value);
  EmitRegister(Writer, HizChicken, Masked(HzDepthTestLeGeOptimizationDisable));
  EmitRegister(Writer, CommonSliceChicken4, Masked(DisableTdcLoadBalancingCalculation));
  EmitRegister(Writer, Gen8WmChicken2, WaitOnDepthStallDoneDisable);
  { An even number of dwords: 1 + 12 + this. }
  EmitDword(Writer, MiNoop);
  EmitRenderBarrier(Writer, AuxRegister);
end;

end.
