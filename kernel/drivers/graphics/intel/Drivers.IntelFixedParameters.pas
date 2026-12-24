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

  The answers follow Linux's drivers/gpu/drm/i915/i915_getparam.c,
  gem/i915_gem_mman.c (i915_gem_mmap_gtt_version), gt/uc/intel_huc.c
  (intel_huc_check_status) and gt/intel_engine_user.c
  (set_scheduler_caps):

  Copyright 2018 Intel Corporation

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
  The GETPARAM answers that do not depend on the hardware found (pure:
  tested on the host): what is always true, what Linux has dropped, the
  versions, the scheduler's capabilities, and what this driver has not
  (HuC, PXP, the GuC's frequency hint).
}
unit Drivers.IntelFixedParameters;

{$mode objfpc}

interface

const
  { I915_SCHEDULER_CAP_*. }
  SchedulerCapabilityEnabled = $01;
  SchedulerCapabilityPriority = $02;
  SchedulerCapabilityPreemption = $04;
  SchedulerCapabilitySemaphores = $08;
  SchedulerCapabilityBusyStats = $10;

{ Known is False for a parameter whose answer is the hardware's; else
  the value or the error (Result) i915_getparam gives on a GPU of
  GraphicsVersion, Preemption when the engines preempt. }
function IntelFixedParameter(Parameter, GraphicsVersion: LongInt; Preemption: Boolean; out Value: LongInt;
  out Known: Boolean): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics;

const
  { i915_gem_mmap_gtt_version: 5, several partial maps of an object. }
  MmapGttVersion = 5;

function IntelFixedParameter(Parameter, GraphicsVersion: LongInt; Preemption: Boolean; out Value: LongInt;
  out Known: Boolean): LongInt;
begin
  Result := ErrorNone;
  Value := 0;
  Known := True;
  case Parameter of
    { Old UMS and DRI1 parameters. }
    I915ParamIrqActive, I915ParamAllowBatchbuffer, I915ParamLastDispatch, I915ParamHasExecConstants:
      Result := ErrorNoDevice;
    { "For the time being all of these are always true." }
    I915ParamMmapVersion, I915ParamHasGem, I915ParamHasPageflipping, I915ParamHasExecbuf2,
    I915ParamHasRelaxedFencing, I915ParamHasCoherentRings, I915ParamHasRelaxedDelta, I915ParamHasGen7SolReset,
    I915ParamHasWaitTimeout, I915ParamHasPrimeVmapFlush, I915ParamHasPinnedBatches, I915ParamHasExecNoReloc,
    I915ParamHasExecHandleLut, I915ParamHasCoherentPhysGtt, I915ParamHasExecSoftpin, I915ParamHasExecAsync,
    I915ParamHasExecFence, I915ParamHasExecCapture, I915ParamHasExecBatchFirst, I915ParamHasExecFenceArray,
    I915ParamHasExecSubmitFence, I915ParamHasExecTimelineFences:
      Value := 1;
    { No overlay from Gen9 on; HAS_WT is HAS_EDRAM (neither the Gen12
      parts nor Gen9 LP have it); no Gen11 or later part, nor Gen9 LP,
      has a coherent GGTT; no resource streamer; secure batches only for
      Gen5 and older; no command parser on these. }
    I915ParamHasOverlay, I915ParamHasWt, I915ParamMmapGttCoherent, I915ParamHasResourceStreamer,
    I915ParamHasSecureBatches, I915ParamCmdParserVersion:
      Value := 0;
    I915ParamMmapGttVersion: Value := MmapGttVersion;
    { All engines schedule by priority, and preempt unless intel.preempt
      is off; no semaphores between engines and no busy statistics. }
    I915ParamHasScheduler:
      begin
        Value := SchedulerCapabilityEnabled or SchedulerCapabilityPriority;
        if Preemption then
          Value := Value or SchedulerCapabilityPreemption;
      end;
    I915ParamHasSemaphores: Value := 0;
    { A full reset and per-engine resets (Linux counts both). }
    I915ParamHasGpuReset: Value := 2;
    { intel_huc_check_status: before Gen12 the HuC is not loaded
      (enable_guc 0: INTEL_UC_FIRMWARE_DISABLED); the Gen12 parts report
      it not authenticated. }
    I915ParamHucStatus:
      if GraphicsVersion < 12 then
        Result := ErrorUnsupported;
    { intel_pxp_get_readiness_status without PXP. }
    I915ParamPxpStatus: Result := ErrorNoDevice;
    { Without GuC submission the answer is a value of -EINVAL. }
    I915ParamHasContextFreqHint: Value := -ErrorInvalidArgument;
  else
    Known := False;
  end;
end;

end.
