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

  The workarounds, the register whitelist and the MOCS tables are Linux's
  for Tiger Lake and Alder Lake-P, from drivers/gpu/drm/i915/gt/
  intel_workarounds.c (gen12_gt_workarounds_init, the Tiger Lake and
  Alder Lake-P entries of general_render_compute_wa_init,
  gen12_ctx_workarounds_init, tgl_whitelist_build, wa_14011060649,
  engine_fake_wa_init, add_render_compute_tuning_settings), intel_mocs.c
  (tgl_mocs_table, gen12_mocs_table, as __init_mocs_table and
  init_l3cc_table expand them) and intel_ggtt.c (tgl_setup_private_ppat):

  Copyright 2014-2018 Intel Corporation
  Copyright 2015 Intel Corporation
  Copyright 2020 Intel Corporation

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
  The Gen12 GT's workarounds (docs/architecture/intel-graphics.md, "GT"): the GT-wide ones
  written once with the GT awake, the render engine's after it starts,
  the registers user batches may write or read (RING_FORCE_TO_NONPRIV),
  the context ones (Drivers.IntelWorkaroundCommands), and the memory object
  control state tables (MOCS: the caching an index in a surface state
  means; global registers on Gen12, plus the L3 control pairs). The
  lists are the stable ones for Tiger Lake and Alder Lake-P; stepping
  specific ones (early silicon) are left out. Gen9 LP's are
  Drivers.IntelGen9Workarounds'.
}
unit Drivers.IntelWorkarounds;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ The GT-wide workarounds (the engines described: the video boxes'
  clock gating is among them). }
procedure ApplyGtWorkarounds(Gpu: PIntelGpu);
procedure ProgramMocs(Gpu: PIntelGpu);
{ The private PAT: index 0 write-back, 1 write-combining, 2 write-through,
  3 uncached, 4-7 write-back (what Drivers.IntelGttEntries' indices
  mean). }
procedure ProgramPrivatePat(Gpu: PIntelGpu);
{ The engine's workarounds and whitelist (after it started). }
procedure ApplyEngineWorkarounds(Gpu: PIntelGpu; Engine: PIntelEngine);

implementation

uses
  Drivers.IntelPlatforms,
  Drivers.IntelGtIdentity,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelWorkaroundCommands,
  Drivers.IntelGen9Workarounds;

const
  { GT. }
  Gen10DfrRatioEnableAndChicken = $9550;
  DfrDisable = 1 shl 9;
  Gen7MiscControl = $9424;
  Gen12DopClockGateRenderEnable = 1 shl 1;
  { Render engine. }
  Gen9CsDebugMode1 = $20EC;
  FfDopClockGateDisable = 1 shl 1;
  Gen8RowChicken2 = $E4F4;
  Gen12DisableEarlyRead = 1 shl 14;
  Gen12PushConstantDereferenceHoldDisable = 1 shl 8;
  Gen7FfThreadMode = $20A0;
  Gen12FfTessellationDopGateDisable = 1 shl 19;
  Gen10SamplerMode = $E18C;
  EnableSmallPl = 1 shl 15;
  Gen11IndirectStateBaseAddressOverride = 1 shl 0;
  Gen8GArbControl = $B004;
  Gen12BusHashControlBitExclude = 1 shl 7;
  { RING_CMD_CCTL: the MOCS index the command streamer uses for its own
    reads and writes (the uncached entry, 3, as table indices << 1). }
  CommandCacheControlMocsMask = $3FFF;
  UncachedMocsIndex = 3;
  CommandCacheControlUncached = ((UncachedMocsIndex shl 1) shl 7) or (UncachedMocsIndex shl 1);
  { The video boxes' clock gating (VDBOX_CGCTL3F10). }
  VideoBoxClockGateControl = $3F10;
  IecpUnitClockGateDisable = 1 shl 22;
  Gen9RowChicken4 = $E48C;
  Gen12DisableTdlPush = 1 shl 9;
  RingPsmiControl = $50;
  Gen12WaitForEventPowerDownDisable = 1 shl 7;
  Gen8RcSemaphoreIdleMessageDisable = 1 shl 12;
  { Whitelist. }
  RingForceToNonPrivileged = $4D0;
  RingNonPrivilegedSlots = 12;
  RingNoPid = $94;
  NonPrivilegedReadAccess = 1 shl 28;
  NonPrivilegedRange4 = 1 shl 0;
  PsInvocationCount = $2348;
  Gen7CommonSliceChicken1 = $7010;
  RingContextTimestamp = $3A8;
  { MOCS. }
  Gen12GlobalMocs = $4000;
  Gen9L3CacheControl = $B020;

  TigerLakeMocs: array[0..63] of LongWord = (
    $00000000, $00000000, $00000037, $00000005, $00000005, $00000037, $00000017, $00000017,
    $00000027, $00000027, $00000077, $00000077, $00000057, $00000057, $00000067, $00000067,
    $00004005, $00004005, $00060037, $00000737, $00000337, $00000137, $000003B7, $000007B7,
    $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000,
    $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000,
    $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000, $00000000,
    $00000037, $00000005, $00000037, $00000005, $00000000, $00000000, $00000000, $00000000,
    $00000000, $00000000, $00000000, $00000000, $00000037, $00000005, $00000037, $00000037);
  TigerLakeL3: array[0..31] of LongWord = (
    $00100010, $00100030, $00100030, $00300010, $00300010, $00300010, $00300010, $00300010,
    $00300010, $00300030, $00300030, $00300030, $00100010, $00100010, $00100010, $00100010,
    $00100010, $00100010, $00100010, $00100010, $00100010, $00100010, $00100010, $00100010,
    $00300030, $00100010, $00100010, $00100010, $00100010, $00100010, $00300010, $00100010);
  Gen12Mocs: array[0..63] of LongWord = (
    $00000037, $00000037, $00000037, $00000005, $00000005, $00000037, $00000017, $00000017,
    $00000027, $00000027, $00000077, $00000077, $00000057, $00000057, $00000067, $00000067,
    $00004005, $00004005, $00060037, $00000737, $00000337, $00000137, $000003B7, $000007B7,
    $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037,
    $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037,
    $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037, $00000037,
    $00000037, $00000005, $00000037, $00000005, $00000037, $00000037, $00000037, $00000037,
    $00000037, $00000037, $00000037, $00000037, $00000037, $00000005, $00000037, $00000037);
  Gen12L3: array[0..31] of LongWord = (
    $00300030, $00100030, $00100030, $00300010, $00300010, $00300010, $00300010, $00300010,
    $00300010, $00300030, $00300030, $00300030, $00300030, $00300030, $00300030, $00300030,
    $00300030, $00300030, $00300030, $00300030, $00300030, $00300030, $00300030, $00300030,
    $00300030, $00100010, $00300030, $00300030, $00300030, $00300030, $00300010, $00100010);

procedure SetBits(Gpu: PIntelGpu; Offset, Bits: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Offset, IntelRead32(Gpu^.Mmio, Offset) or Bits);
end;

procedure ClearBits(Gpu: PIntelGpu; Offset, Bits: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Offset, IntelRead32(Gpu^.Mmio, Offset) and not Bits);
end;

procedure ApplyGtWorkarounds(Gpu: PIntelGpu);
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
  begin
    ApplyGen9GtWorkarounds(Gpu);
    Exit;
  end;
  { Wa_14011060649: the even video boxes' IECP clock gating off. }
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    SetBits(Gpu, Video0EngineBase + VideoBoxClockGateControl, IecpUnitClockGateDisable);
  if (Gpu^.EngineMask and IntelEngineVideo2) <> 0 then
    SetBits(Gpu, Video2EngineBase + VideoBoxClockGateControl, IecpUnitClockGateDisable);
  { Wa_14011059788 }
  SetBits(Gpu, Gen10DfrRatioEnableAndChicken, DfrDisable);
  { Wa_14015795083: the render DOP clock gating off (the firmware may
    have locked the register: then it stays). }
  ClearBits(Gpu, Gen7MiscControl, Gen12DopClockGateRenderEnable);
end;

procedure ProgramPrivatePat(Gpu: PIntelGpu);
const
  Pat: array[0..Gen12PatIndexCount - 1] of LongWord = (Gen8PatWriteBack, Gen8PatWriteCombining,
    Gen8PatWriteThrough, Gen8PatUncached, Gen8PatWriteBack, Gen8PatWriteBack, Gen8PatWriteBack, Gen8PatWriteBack);
var
  Index: LongInt;
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
  begin
    ProgramGen9PrivatePat(Gpu);
    Exit;
  end;
  for Index := 0 to Gen12PatIndexCount - 1 do
    IntelWrite32(Gpu^.Mmio, Gen12PatIndexBase + LongWord(Index) * 4, Pat[Index]);
end;

procedure ProgramMocs(Gpu: PIntelGpu);
var
  Index: LongInt;
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
  begin
    ProgramGen9Mocs(Gpu);
    Exit;
  end;
  for Index := 0 to 63 do
    if Gpu^.Facts.Platform = IntelPlatformTigerLake then
      IntelWrite32(Gpu^.Mmio, Gen12GlobalMocs + LongWord(Index) * 4, TigerLakeMocs[Index])
    else
      IntelWrite32(Gpu^.Mmio, Gen12GlobalMocs + LongWord(Index) * 4, Gen12Mocs[Index]);
  for Index := 0 to 31 do
    if Gpu^.Facts.Platform = IntelPlatformTigerLake then
      IntelWrite32(Gpu^.Mmio, Gen9L3CacheControl + LongWord(Index) * 4, TigerLakeL3[Index])
    else
      IntelWrite32(Gpu^.Mmio, Gen9L3CacheControl + LongWord(Index) * 4, Gen12L3[Index]);
end;

procedure Whitelist(Gpu: PIntelGpu; Engine: PIntelEngine; const Entries: array of LongWord);
var
  Slot: LongInt;
begin
  for Slot := 0 to RingNonPrivilegedSlots - 1 do
    if Slot <= High(Entries) then
      IntelWrite32(Gpu^.Mmio, Engine^.Base + RingForceToNonPrivileged + LongWord(Slot) * 4, Entries[Slot])
    else
      IntelWrite32(Gpu^.Mmio, Engine^.Base + RingForceToNonPrivileged + LongWord(Slot) * 4,
        Engine^.Base + RingNoPid);
end;

procedure ApplyEngineWorkarounds(Gpu: PIntelGpu; Engine: PIntelEngine);
begin
  if Engine^.Gen9 then
  begin
    ApplyGen9EngineWorkarounds(Gpu, Engine);
    Exit;
  end;
  { engine_fake_wa_init: the command streamer's own accesses uncached. }
  IntelWrite32(Gpu^.Mmio, Engine^.Base + RingCommandCacheControl,
    (CommandCacheControlMocsMask shl 16) or CommandCacheControlUncached);
  if Engine^.EngineClass <> IntelRenderClass then
  begin
    Whitelist(Gpu, Engine, [(Engine^.Base + RingContextTimestamp) or NonPrivilegedReadAccess]);
    Exit;
  end;
  IntelWrite32(Gpu^.Mmio, Gen9CsDebugMode1, MaskedBitEnable(FfDopClockGateDisable));
  IntelWrite32(Gpu^.Mmio, Gen8RowChicken2, MaskedBitEnable(Gen12DisableEarlyRead or
    Gen12PushConstantDereferenceHoldDisable));
  SetBits(Gpu, Gen7FfThreadMode, Gen12FfTessellationDopGateDisable);
  { Wa_1406941453; and border colours of bindless samplers relative to the
    dynamic state base (BSpec 46052, Mesa relies on it). }
  IntelWrite32(Gpu^.Mmio, Gen10SamplerMode, MaskedBitEnable(EnableSmallPl or Gen11IndirectStateBaseAddressOverride));
  { The bus hash tuning of Gen12 (before 12.55). }
  ClearBits(Gpu, Gen8GArbControl, Gen12BusHashControlBitExclude);
  IntelWrite32(Gpu^.Mmio, Gen9RowChicken4, MaskedBitEnable(Gen12DisableTdlPush));
  IntelWrite32(Gpu^.Mmio, RenderEngineBase + RingPsmiControl,
    MaskedBitEnable(Gen12WaitForEventPowerDownDisable or Gen8RcSemaphoreIdleMessageDisable));
  Whitelist(Gpu, Engine, [PsInvocationCount or NonPrivilegedReadAccess or NonPrivilegedRange4,
    Gen7CommonSliceChicken1, HizChicken, Gen11CommonSliceChicken3]);
end;

end.
