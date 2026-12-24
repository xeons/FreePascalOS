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

  The rules follow Linux's drivers/gpu/drm/i915/gem/i915_gem_domain.c
  (flush_write_domain, i915_gem_cpu_write_needs_clflush,
  gpu_write_needs_clflush, i915_gem_object_set_to_wc/gtt/cpu_domain,
  i915_gem_set_domain_ioctl, i915_gem_object_set_cache_level,
  i915_gem_get/set_caching_ioctl, __i915_gem_object_flush_for_display),
  gem/i915_gem_object.c (i915_gem_object_set_cache_coherency,
  i915_gem_object_has_cache_level), gem/i915_gem_clflush.c
  (i915_gem_clflush_object), gem/i915_gem_object.h (__start_cpu_write),
  gem/i915_gem_mman.c (i915_gem_mmap_offset_ioctl, i915_gem_object_mmap),
  gem/i915_gem_shmem.c (shmem_object_init), gem/i915_gem_pages.c
  (__i915_gem_object_set_pages), gem/i915_gem_execbuffer.c
  (eb_move_to_gpu), i915_vma.c (_i915_vma_move_to_active),
  gt/gen8_ppgtt.c (gen8_pte_encode, gen12_pte_encode) and i915_pci.c
  (LEGACY_CACHELEVEL, TGL_CACHELEVEL):

  Copyright 2014-2016 Intel Corporation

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
  A buffer object's caching and cache domains, the pure part
  (docs/architecture/intel-graphics-gen9.md, "Caching without an LLC"):
  the cache level (none, LLC, L3+LLC, write-through) as a PAT index and
  PPGTT entry bits, the coherency it gives, the read and write domains
  and when the processor's cache lines must be flushed (CLFLUSH) on a
  domain change, the scanout rule, and what each mmap type maps as. The
  state changes return what to do (TIntelCacheActions); the caller
  (Drivers.IntelGemDomains) does it. Tested on the host.
}
unit Drivers.IntelCacheRules;

{$mode objfpc}

interface

const
  { enum i915_cache_level. }
  IntelCacheNone = 0;
  IntelCacheLlc = 1;
  IntelCacheL3Llc = 2;
  IntelCacheWriteThrough = 3;

  { obj->cache_coherent. }
  IntelCoherentForRead = 1;
  IntelCoherentForWrite = 2;

  { I915_GEM_GPU_DOMAINS: render, sampler, command, instruction, vertex. }
  IntelGpuDomains = $00000002 or $00000004 or $00000008 or $00000010 or $00000020;

  { x86 page attribute bits a gen8 PPGTT entry reuses (gt/intel_gtt.h). }
  PageWriteThroughBit = QWord(1) shl 3;
  PageCacheDisableBit = QWord(1) shl 4;
  PageAttributeBit = QWord(1) shl 7;
  { PPAT_UNCACHED, PPAT_CACHED, PPAT_DISPLAY_ELLC. }
  PpatUncached = PageWriteThroughBit or PageCacheDisableBit;
  PpatCached = PageAttributeBit;
  PpatDisplayEllc = PageCacheDisableBit;
  { Every domain bit (flush_write_domain's ~domain). }
  EveryDomain = LongWord($FFFFFFFF);

type
  { What decides the rules. }
  TIntelCachePlatform = record
    GraphicsVersion: LongWord;
    HasLlc: Boolean;
    HasSnoop: Boolean;
    { HAS_WT: eDRAM (neither Gen9 LP nor Tiger Lake has it). }
    HasWriteThrough: Boolean;
    { has_coherent_ggtt. }
    CoherentGgtt: Boolean;
  end;

  { An object's state (struct drm_i915_gem_object's fields). }
  TIntelCacheState = record
    { The cache level and its PAT index (never set by programs here:
      I915_GEM_CREATE_EXT_SET_PAT is refused before Xe_LPG). }
    Level: LongWord;
    PatIndex: LongWord;
    CacheCoherent: LongWord;
    CacheDirty: Boolean;
    ReadDomains: LongWord;
    WriteDomain: LongWord;
    { i915_gem_object_is_framebuffer: a plane may show it. }
    IsFramebuffer: Boolean;
    { A GGTT binding was written through (i915_vma_set_ggtt_write). }
    GgttWrite: Boolean;
  end;

  TIntelCacheAction = (
    { CLFLUSH every line of the object (drm_clflush_sg). }
    CacheActionClflush,
    { wmb(): the write-combining buffers drained. }
    CacheActionWriteBarrier,
    { mb(). }
    CacheActionMemoryBarrier,
    { intel_gt_flush_ggtt_writes: wmb, and without a coherent GGTT a
      posting read of the render ring's tail. }
    CacheActionGgttWriteFlush);
  TIntelCacheActions = set of TIntelCacheAction;

  { enum i915_mmap_type. }
  TIntelMapType = (IntelMapGtt, IntelMapWriteCombining, IntelMapWriteBack, IntelMapUncached, IntelMapFixed);
  { The processor's mapping. }
  TIntelMapCaching = (IntelMapCachingWriteBack, IntelMapCachingWriteCombining, IntelMapCachingUncached);

{ The platform of a graphics version and whether it has an LLC. }
function IntelCachePlatformOf(GraphicsVersion: LongWord; HasLlc: Boolean): TIntelCachePlatform;
{ i915_gem_get_pat_index: LEGACY_CACHELEVEL before Gen12 (the level
  itself), TGL_CACHELEVEL on Gen12. }
function IntelPatIndexOfLevel(const Platform: TIntelCachePlatform; Level: LongWord): LongWord;
{ The PPGTT entry's caching bits for PatIndex: gen8_pte_encode before
  Gen12, gen12_pte_encode from Gen12. }
function IntelPpgttCacheBits(const Platform: TIntelCachePlatform; PatIndex: LongWord): QWord;
{ gen8_ppgtt_create's vm->has_read_only (!IS_GRAPHICS_VER(11, 12)):
  read-only PPGTT entries, the scratch page's among them
  (gen8_init_scratch). }
function IntelPpgttHasReadOnly(const Platform: TIntelCachePlatform): Boolean;
{ i915_gem_object_has_cache_level. }
function IntelObjectHasCacheLevel(const State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord): Boolean;
{ i915_gem_object_set_cache_coherency. }
procedure SetIntelCacheCoherency(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord);
{ shmem_object_init: CPU domains, LLC with an LLC else uncached; then
  __i915_gem_object_set_pages: a dirty object is flushed when its pages
  come (Actions gets the flush). }
procedure InitializeIntelCacheState(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  out Actions: TIntelCacheActions);
{ i915_gem_cpu_write_needs_clflush. }
function IntelCpuWriteNeedsClflush(const State: TIntelCacheState): Boolean;
{ i915_gem_clflush_object (system memory pages, never discrete): True
  if the object was flushed. }
function ClflushIntelObject(var State: TIntelCacheState; Force: Boolean; var Actions: TIntelCacheActions): Boolean;
{ flush_write_domain. }
procedure FlushIntelWriteDomain(var State: TIntelCacheState; FlushDomains: LongWord;
  var Actions: TIntelCacheActions);
{ i915_gem_object_set_to_wc_domain, _gtt_domain, _cpu_domain (after the
  wait, which the caller does). }
procedure SetIntelWcDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
procedure SetIntelGttDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
procedure SetIntelCpuDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
{ i915_gem_set_domain_ioctl's checks: 0 or an Abi error (EINVAL); Skip
  when there is nothing to do (no read domains). }
function CheckIntelSetDomain(ReadDomains, WriteDomain: LongWord; out Skip: Boolean): LongInt;
{ i915_gem_set_domain_ioctl after the wait. }
procedure ApplyIntelSetDomain(var State: TIntelCacheState; ReadDomains, WriteDomain: LongWord;
  var Actions: TIntelCacheActions);
{ __i915_gem_object_flush_for_display; i915_gem_object_flush_if_display
  does it only for a framebuffer (sw_finish, the pin for display). }
procedure FlushIntelForDisplay(var State: TIntelCacheState; var Actions: TIntelCacheActions);
procedure FlushIntelIfDisplay(var State: TIntelCacheState; var Actions: TIntelCacheActions);
{ i915_gem_object_set_cache_level after the wait: False if the object
  had the level already (nothing changes); else the new coherency,
  cache_dirty set, and the bindings take the new PAT when rebound. }
function SetIntelCacheLevel(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord): Boolean;
{ The level a pin for display sets: write-through with eDRAM, else none. }
function IntelDisplayCacheLevel(const Platform: TIntelCachePlatform): LongWord;
{ i915_gem_set_caching_ioctl's choice: 0 and Level, or an Abi error
  (ENODEV, EINVAL). }
function IntelLevelOfCaching(const Platform: TIntelCachePlatform; Caching: LongWord; out Level: LongWord): LongInt;
{ i915_gem_get_caching_ioctl's answer. }
function IntelCachingOfState(const State: TIntelCacheState; const Platform: TIntelCachePlatform): LongWord;
{ eb_move_to_gpu before the job: the flush a dirty object that the GPU
  does not read coherently needs. }
procedure PrepareIntelObjectForGpu(var State: TIntelCacheState; var Actions: TIntelCacheActions);
{ _i915_vma_move_to_active's domains. }
procedure MoveIntelObjectToGpu(var State: TIntelCacheState; Write: Boolean);
{ i915_gem_mmap_offset_ioctl's type: 0 or an Abi error (ENODEV without
  the aperture or PAT, EINVAL). }
function IntelMapTypeOf(Flags: QWord; HasAperture, PatEnabled: Boolean; out MapType: TIntelMapType): LongInt;
{ __assign_mmap_offset for a system memory object, after the handle was
  looked up: ENODEV for FIXED (only objects with their own mmap_offset,
  discrete memory, take it). }
function IntelMapOffsetAssignable(MapType: TIntelMapType): LongInt;
{ vm_fault_gtt: snoopable pages are not coherent through the GTT, so
  without an LLC only an uncached (NONE) object maps there; EFAULT
  (SIGBUS in Linux) otherwise. }
function IntelGttMapAllowed(const State: TIntelCacheState; const Platform: TIntelCachePlatform): LongInt;
{ i915_gem_object_mmap's page protection: WC and GTT write-combining, UC
  uncached, WB cached. }
function IntelMapCachingOf(MapType: TIntelMapType): TIntelMapCaching;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics;

function IntelCachePlatformOf(GraphicsVersion: LongWord; HasLlc: Boolean): TIntelCachePlatform;
begin
  Result.GraphicsVersion := GraphicsVersion;
  Result.HasLlc := HasLlc;
  { GEN9_LP_FEATURES and GEN12_FEATURES: has_snoop. }
  Result.HasSnoop := True;
  Result.HasWriteThrough := False;
  { GEN9_LP_FEATURES: has_coherent_ggtt false; the LLC parts true. }
  Result.CoherentGgtt := HasLlc;
end;

function IntelPatIndexOfLevel(const Platform: TIntelCachePlatform; Level: LongWord): LongWord;
const
  TigerLakeCacheLevels: array[IntelCacheNone..IntelCacheWriteThrough] of LongWord = (3, 0, 0, 2);
begin
  if Level > IntelCacheWriteThrough then
    Level := IntelCacheNone;
  if Platform.GraphicsVersion >= 12 then
    Result := TigerLakeCacheLevels[Level]
  else
    Result := Level;
end;

function IntelPpgttHasReadOnly(const Platform: TIntelCachePlatform): Boolean;
begin
  Result := (Platform.GraphicsVersion < 11) or (Platform.GraphicsVersion > 12);
end;

function IntelPpgttCacheBits(const Platform: TIntelCachePlatform; PatIndex: LongWord): QWord;
begin
  if Platform.GraphicsVersion >= 12 then
  begin
    Result := 0;
    if (PatIndex and 1) <> 0 then
      Result := Result or PageWriteThroughBit;
    if (PatIndex and 2) <> 0 then
      Result := Result or PageCacheDisableBit;
    if (PatIndex and 4) <> 0 then
      Result := Result or PageAttributeBit;
    Exit;
  end;
  case PatIndex of
    IntelCacheNone: Result := PpatUncached;
    IntelCacheWriteThrough: Result := PpatDisplayEllc;
  else
    Result := PpatCached;
  end;
end;

function IntelObjectHasCacheLevel(const State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord): Boolean;
begin
  Result := State.PatIndex = IntelPatIndexOfLevel(Platform, Level);
end;

procedure SetIntelCacheCoherency(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord);
begin
  State.Level := Level;
  State.PatIndex := IntelPatIndexOfLevel(Platform, Level);
  if Level <> IntelCacheNone then
    State.CacheCoherent := IntelCoherentForRead or IntelCoherentForWrite
  else if Platform.HasLlc then
    State.CacheCoherent := IntelCoherentForRead
  else
    State.CacheCoherent := 0;
  State.CacheDirty := (State.CacheCoherent and IntelCoherentForWrite) = 0;
end;

procedure InitializeIntelCacheState(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  out Actions: TIntelCacheActions);
begin
  Actions := [];
  State.IsFramebuffer := False;
  State.GgttWrite := False;
  State.WriteDomain := I915GemDomainCpu;
  State.ReadDomains := I915GemDomainCpu;
  if Platform.HasLlc then
    SetIntelCacheCoherency(State, Platform, IntelCacheLlc)
  else
    SetIntelCacheCoherency(State, Platform, IntelCacheNone);
  { The pages come with the object: "make the pages coherent with the
    GPU (flushing any swapin)". }
  if State.CacheDirty then
  begin
    State.WriteDomain := 0;
    Include(Actions, CacheActionClflush);
    State.CacheDirty := False;
  end;
end;

function IntelCpuWriteNeedsClflush(const State: TIntelCacheState): Boolean;
begin
  if State.CacheDirty then
    Exit(False);
  if (State.CacheCoherent and IntelCoherentForWrite) = 0 then
    Exit(True);
  { Currently in use by the display engine? Keep flushed. }
  Result := State.IsFramebuffer;
end;

function ClflushIntelObject(var State: TIntelCacheState; Force: Boolean; var Actions: TIntelCacheActions): Boolean;
begin
  { The GPU snoops the processor's caches for this object. }
  if not Force and ((State.CacheCoherent and IntelCoherentForRead) <> 0) then
    Exit(False);
  Include(Actions, CacheActionClflush);
  State.CacheDirty := False;
  Result := True;
end;

function GpuWriteNeedsClflush(const State: TIntelCacheState): Boolean;
begin
  { Not for uncached or write-through objects. }
  Result := (State.Level <> IntelCacheNone) and (State.Level <> IntelCacheWriteThrough);
end;

procedure FlushIntelWriteDomain(var State: TIntelCacheState; FlushDomains: LongWord;
  var Actions: TIntelCacheActions);
begin
  if (State.WriteDomain and FlushDomains) = 0 then
    Exit;
  case State.WriteDomain of
    I915GemDomainGtt:
      begin
        if State.GgttWrite then
          Include(Actions, CacheActionGgttWriteFlush);
        State.GgttWrite := False;
      end;
    I915GemDomainWc:
      Include(Actions, CacheActionWriteBarrier);
    I915GemDomainCpu:
      ClflushIntelObject(State, False, Actions);
    I915GemDomainRender:
      if GpuWriteNeedsClflush(State) then
        State.CacheDirty := True;
  end;
  State.WriteDomain := 0;
end;

procedure StartCpuWrite(var State: TIntelCacheState);
begin
  State.ReadDomains := I915GemDomainCpu;
  State.WriteDomain := I915GemDomainCpu;
  if IntelCpuWriteNeedsClflush(State) then
    State.CacheDirty := True;
end;

procedure SetIntelWcDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
begin
  if State.WriteDomain = I915GemDomainWc then
    Exit;
  FlushIntelWriteDomain(State, EveryDomain xor I915GemDomainWc, Actions);
  if (State.ReadDomains and I915GemDomainWc) = 0 then
    Include(Actions, CacheActionMemoryBarrier);
  State.ReadDomains := State.ReadDomains or I915GemDomainWc;
  if Write then
  begin
    State.ReadDomains := I915GemDomainWc;
    State.WriteDomain := I915GemDomainWc;
  end;
end;

procedure SetIntelGttDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
begin
  if State.WriteDomain = I915GemDomainGtt then
    Exit;
  FlushIntelWriteDomain(State, EveryDomain xor I915GemDomainGtt, Actions);
  if (State.ReadDomains and I915GemDomainGtt) = 0 then
    Include(Actions, CacheActionMemoryBarrier);
  State.ReadDomains := State.ReadDomains or I915GemDomainGtt;
  if Write then
  begin
    State.ReadDomains := I915GemDomainGtt;
    State.WriteDomain := I915GemDomainGtt;
    State.GgttWrite := True;
  end;
end;

procedure SetIntelCpuDomain(var State: TIntelCacheState; Write: Boolean; var Actions: TIntelCacheActions);
begin
  FlushIntelWriteDomain(State, EveryDomain xor I915GemDomainCpu, Actions);
  { Flush the CPU cache if it's still invalid. }
  if (State.ReadDomains and I915GemDomainCpu) = 0 then
  begin
    ClflushIntelObject(State, False, Actions);
    State.ReadDomains := State.ReadDomains or I915GemDomainCpu;
  end;
  if Write then
    StartCpuWrite(State);
end;

function CheckIntelSetDomain(ReadDomains, WriteDomain: LongWord; out Skip: Boolean): LongInt;
begin
  Skip := False;
  if ((WriteDomain or ReadDomains) and IntelGpuDomains) <> 0 then
    Exit(ErrorInvalidArgument);
  if (WriteDomain <> 0) and (ReadDomains <> WriteDomain) then
    Exit(ErrorInvalidArgument);
  Skip := ReadDomains = 0;
  Result := ErrorNone;
end;

procedure ApplyIntelSetDomain(var State: TIntelCacheState; ReadDomains, WriteDomain: LongWord;
  var Actions: TIntelCacheActions);
begin
  { Already in the asked-for write domain (and so only its read domain). }
  if State.WriteDomain = ReadDomains then
    Exit;
  if (ReadDomains and I915GemDomainWc) <> 0 then
    SetIntelWcDomain(State, WriteDomain <> 0, Actions)
  else if (ReadDomains and I915GemDomainGtt) <> 0 then
    SetIntelGttDomain(State, WriteDomain <> 0, Actions)
  else
    SetIntelCpuDomain(State, WriteDomain <> 0, Actions);
end;

procedure FlushIntelForDisplay(var State: TIntelCacheState; var Actions: TIntelCacheActions);
begin
  { The CPU domain is flushed by hand, forced, for the display. }
  FlushIntelWriteDomain(State, EveryDomain xor I915GemDomainCpu, Actions);
  if State.CacheDirty then
    ClflushIntelObject(State, True, Actions);
  State.WriteDomain := 0;
end;

procedure FlushIntelIfDisplay(var State: TIntelCacheState; var Actions: TIntelCacheActions);
begin
  if State.IsFramebuffer then
    FlushIntelForDisplay(State, Actions);
end;

function SetIntelCacheLevel(var State: TIntelCacheState; const Platform: TIntelCachePlatform;
  Level: LongWord): Boolean;
begin
  if IntelObjectHasCacheLevel(State, Platform, Level) then
    Exit(False);
  SetIntelCacheCoherency(State, Platform, Level);
  { Always invalidate stale cache lines. }
  State.CacheDirty := True;
  Result := True;
end;

function IntelDisplayCacheLevel(const Platform: TIntelCachePlatform): LongWord;
begin
  if Platform.HasWriteThrough then
    Result := IntelCacheWriteThrough
  else
    Result := IntelCacheNone;
end;

function IntelLevelOfCaching(const Platform: TIntelCachePlatform; Caching: LongWord; out Level: LongWord): LongInt;
begin
  Level := IntelCacheNone;
  Result := ErrorNone;
  case Caching of
    I915CachingNone:
      Level := IntelCacheNone;
    I915CachingCached:
      begin
        if not Platform.HasLlc and not Platform.HasSnoop then
          Exit(ErrorNoDevice);
        Level := IntelCacheLlc;
      end;
    I915CachingDisplay:
      Level := IntelDisplayCacheLevel(Platform);
  else
    Result := ErrorInvalidArgument;
  end;
end;

function IntelCachingOfState(const State: TIntelCacheState; const Platform: TIntelCachePlatform): LongWord;
begin
  if IntelObjectHasCacheLevel(State, Platform, IntelCacheLlc) or
     IntelObjectHasCacheLevel(State, Platform, IntelCacheL3Llc) then
    Result := I915CachingCached
  else if IntelObjectHasCacheLevel(State, Platform, IntelCacheWriteThrough) then
    Result := I915CachingDisplay
  else
    Result := I915CachingNone;
end;

procedure PrepareIntelObjectForGpu(var State: TIntelCacheState; var Actions: TIntelCacheActions);
begin
  if State.CacheDirty and ((State.CacheCoherent and IntelCoherentForRead) = 0) then
    ClflushIntelObject(State, False, Actions);
end;

procedure MoveIntelObjectToGpu(var State: TIntelCacheState; Write: Boolean);
begin
  if Write then
  begin
    State.WriteDomain := I915GemDomainRender;
    State.ReadDomains := 0;
  end
  else
    State.WriteDomain := 0;
  State.ReadDomains := State.ReadDomains or IntelGpuDomains;
end;

function IntelMapTypeOf(Flags: QWord; HasAperture, PatEnabled: Boolean; out MapType: TIntelMapType): LongInt;
begin
  MapType := IntelMapWriteBack;
  Result := ErrorNone;
  { A case, not "in [...]": a set test of a 64-bit value looks at its
    low 32 bits only. }
  case Flags of
    I915MmapOffsetGtt:
      begin
        if not HasAperture then
          Exit(ErrorNoDevice);
        MapType := IntelMapGtt;
      end;
    I915MmapOffsetWc:
      begin
        if not PatEnabled then
          Exit(ErrorNoDevice);
        MapType := IntelMapWriteCombining;
      end;
    I915MmapOffsetWb:
      MapType := IntelMapWriteBack;
    I915MmapOffsetUc:
      begin
        if not PatEnabled then
          Exit(ErrorNoDevice);
        MapType := IntelMapUncached;
      end;
    { Refused after the lookup (IntelMapOffsetAssignable). }
    I915MmapOffsetFixed:
      MapType := IntelMapFixed;
  else
    Result := ErrorInvalidArgument;
  end;
end;

function IntelMapOffsetAssignable(MapType: TIntelMapType): LongInt;
begin
  if MapType = IntelMapFixed then
    Result := ErrorNoDevice
  else
    Result := ErrorNone;
end;

function IntelGttMapAllowed(const State: TIntelCacheState; const Platform: TIntelCachePlatform): LongInt;
begin
  if IntelObjectHasCacheLevel(State, Platform, IntelCacheNone) or Platform.HasLlc then
    Result := ErrorNone
  else
    Result := ErrorBadAddress;
end;

function IntelMapCachingOf(MapType: TIntelMapType): TIntelMapCaching;
begin
  case MapType of
    IntelMapGtt, IntelMapWriteCombining: Result := IntelMapCachingWriteCombining;
    IntelMapUncached: Result := IntelMapCachingUncached;
  else
    Result := IntelMapCachingWriteBack;
  end;
end;

end.
