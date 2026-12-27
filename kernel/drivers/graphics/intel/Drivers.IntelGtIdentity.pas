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

  The engine fuses are read as Linux's
  drivers/gpu/drm/i915/gt/intel_engine_cs.c (init_engine_mask) reads them:

  Copyright 2016 Intel Corporation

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
  What the Intel GT is (docs/architecture/intel-graphics.md, "Bring-up order", step 8): its
  dual subslices and EUs, its timestamp frequency and which engines its
  fuses leave (render, copy, video 0 and 2, video enhancement 0 on these
  chips), read with the GT awake and logged. Gen9 LP (Broxton, Gemini
  Lake: bxt_info and glk_info) has render, copy, one video and one video
  enhancement engine, no engine fuses, and its shape in GEN8_FUSE2 and
  GEN9_EU_DISABLE (gen9_sseu_info_init). Only reads.
}
unit Drivers.IntelGtIdentity;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

const
  { Gpu^.EngineMask bits. }
  IntelEngineRender0 = $01;
  IntelEngineCopy0 = $02;
  IntelEngineVideo0 = $04;
  IntelEngineVideo2 = $08;
  IntelEngineVideoEnhancement0 = $10;

{ Reads and logs the GT's identity; False (logged) if the GT would not
  wake. }
function IdentifyIntelGt(Gpu: PIntelGpu): Boolean;

implementation

uses
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelForcewake,
  Drivers.IntelGtTopology;

const
  VideoDisableMask = $FF;
  VideoEnhancementDisableShift = 16;
  VideoEnhancementDisableMask = $F;
  { The engines Linux's tgl_info and adl_p_info list. }
  PlatformEngines = IntelEngineRender0 or IntelEngineCopy0 or IntelEngineVideo0 or IntelEngineVideo2 or
    IntelEngineVideoEnhancement0;
  { GEN9_LP_FEATURES' platform_engine_mask: RCS0, VCS0, BCS0, VECS0. }
  Gen9LowPowerEngines = IntelEngineRender0 or IntelEngineCopy0 or IntelEngineVideo0 or IntelEngineVideoEnhancement0;
  Gen8Fuse2 = $9120;
  Gen9EuDisable0 = $9134;

procedure LogIdentity(Gpu: PIntelGpu);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('GT: ');
  DebugWriteDecimal(Gpu^.Topology.SubsliceCount);
  if Gpu^.Facts.GraphicsVersion < 11 then
    DebugWrite(' subslices (mask 0x')
  else
    DebugWrite(' dual subslices (mask 0x');
  DebugWriteHex(Gpu^.Topology.SubsliceMask, 2);
  DebugWrite('), ');
  DebugWriteDecimal(Gpu^.Topology.EuTotal);
  DebugWrite(' EUs');
  if Gpu^.Topology.HasPooledEu then
  begin
    DebugWrite(' (pooled, at least ');
    DebugWriteDecimal(Gpu^.Topology.MinEuInPool);
    DebugWrite(' in a pool)');
  end;
  DebugWrite(', timestamps at ');
  DebugWriteDecimal(Gpu^.TimestampFrequency);
  DebugWrite(' Hz, engines');
  if (Gpu^.EngineMask and IntelEngineRender0) <> 0 then
    DebugWrite(' rcs0');
  if (Gpu^.EngineMask and IntelEngineCopy0) <> 0 then
    DebugWrite(' bcs0');
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    DebugWrite(' vcs0');
  if (Gpu^.EngineMask and IntelEngineVideo2) <> 0 then
    DebugWrite(' vcs2');
  if (Gpu^.EngineMask and IntelEngineVideoEnhancement0) <> 0 then
    DebugWrite(' vecs0');
  DebugWriteLine(' (not started yet)');
  DebugEndMessage;
end;

function IdentifyGen9Gt(Gpu: PIntelGpu): Boolean;
begin
  Result := AcquireIntelForcewake(Gpu);
  if not Result then
    Exit;
  DecodeGen9LowPowerTopology(IntelRead32(Gpu^.Mmio, Gen8Fuse2), IntelRead32(Gpu^.Mmio, Gen9EuDisable0),
    Gpu^.Topology);
  Gpu^.TimestampFrequency := DecodeGen9TimestampFrequency(IntelRead32(Gpu^.Mmio, CtcMode),
    IntelRead32(Gpu^.Mmio, Gen9TimestampOverride));
  ReleaseIntelForcewake(Gpu);
  Gpu^.EngineMask := Gen9LowPowerEngines;
  Gpu^.GtIdentified := True;
  LogIdentity(Gpu);
end;

function IdentifyIntelGt(Gpu: PIntelGpu): Boolean;
var
  VideoFuses: LongWord;
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
    Exit(IdentifyGen9Gt(Gpu));
  Result := AcquireIntelForcewake(Gpu);
  if not Result then
    Exit;
  DecodeGtTopology(IntelRead32(Gpu^.Mmio, Gen12GtGeometryDssEnable), IntelRead32(Gpu^.Mmio, Gen11EuDisable),
    Gpu^.Topology);
  Gpu^.TimestampFrequency := DecodeTimestampFrequency(IntelRead32(Gpu^.Mmio, Gen11RpmConfig0),
    IntelRead32(Gpu^.Mmio, CtcMode), IntelRead32(Gpu^.Mmio, Gen9TimestampOverride));
  VideoFuses := IntelRead32(Gpu^.Mmio, Gen11GtVideoDisable);
  ReleaseIntelForcewake(Gpu);
  Gpu^.EngineMask := PlatformEngines;
  if (VideoFuses and VideoDisableMask and $01) <> 0 then
    Gpu^.EngineMask := Gpu^.EngineMask and not LongWord(IntelEngineVideo0);
  if (VideoFuses and VideoDisableMask and $04) <> 0 then
    Gpu^.EngineMask := Gpu^.EngineMask and not LongWord(IntelEngineVideo2);
  if ((VideoFuses shr VideoEnhancementDisableShift) and VideoEnhancementDisableMask and $01) <> 0 then
    Gpu^.EngineMask := Gpu^.EngineMask and not LongWord(IntelEngineVideoEnhancement0);
  Gpu^.GtIdentified := True;
  LogIdentity(Gpu);
end;

end.
