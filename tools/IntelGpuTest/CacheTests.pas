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
  The caching rules (Drivers.IntelCacheRules) against Linux 7.3.7's
  values: cache levels to PAT indices and PPGTT bits on Gen9 LP and
  Gen12, the coherency each gives, the domain transitions and when a
  CLFLUSH happens, the scanout rule, SET/GET_CACHING and the mmap types.
}
unit CacheTests;

{$mode objfpc}

interface

procedure RunCacheTests;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Drivers.IntelGttEntries,
  Drivers.IntelCacheRules,
  IntelTestSupport;

var
  Gen9: TIntelCachePlatform;
  Gen12: TIntelCachePlatform;

procedure TestPatAndEntries;
begin
  { LEGACY_CACHELEVEL and TGL_CACHELEVEL. }
  CheckNumber(IntelPatIndexOfLevel(Gen9, IntelCacheNone), 0, 'Gen9 LP: I915_CACHE_NONE is PAT index 0');
  CheckNumber(IntelPatIndexOfLevel(Gen9, IntelCacheLlc), 1, 'Gen9 LP: I915_CACHE_LLC is PAT index 1');
  CheckNumber(IntelPatIndexOfLevel(Gen9, IntelCacheL3Llc), 2, 'Gen9 LP: I915_CACHE_L3_LLC is PAT index 2');
  CheckNumber(IntelPatIndexOfLevel(Gen9, IntelCacheWriteThrough), 3, 'Gen9 LP: I915_CACHE_WT is PAT index 3');
  CheckNumber(IntelPatIndexOfLevel(Gen12, IntelCacheNone), 3, 'Gen12: I915_CACHE_NONE is PAT index 3');
  CheckNumber(IntelPatIndexOfLevel(Gen12, IntelCacheLlc), 0, 'Gen12: I915_CACHE_LLC is PAT index 0');
  CheckNumber(IntelPatIndexOfLevel(Gen12, IntelCacheL3Llc), 0, 'Gen12: I915_CACHE_L3_LLC is PAT index 0');
  CheckNumber(IntelPatIndexOfLevel(Gen12, IntelCacheWriteThrough), 2, 'Gen12: I915_CACHE_WT is PAT index 2');
  { gen8_pte_encode: NONE PWT|PCD (private PAT entry 3, uncached on
    BXT/GLK), WT PCD (entry 2, uncached), the rest PAT (entry 4,
    snooped). }
  CheckNumber(IntelPpgttCacheBits(Gen9, 0), $18, 'gen8_pte_encode: uncached is PPAT_UNCACHED (bits 3, 4)');
  CheckNumber(IntelPpgttCacheBits(Gen9, 1), $80, 'gen8_pte_encode: LLC is PPAT_CACHED (bit 7)');
  CheckNumber(IntelPpgttCacheBits(Gen9, 2), $80, 'gen8_pte_encode: L3+LLC is PPAT_CACHED');
  CheckNumber(IntelPpgttCacheBits(Gen9, 3), $10, 'gen8_pte_encode: WT is PPAT_DISPLAY_ELLC (bit 4)');
  CheckNumber(IntelPpgttCacheBits(Gen12, 0), 0, 'gen12_pte_encode: PAT 0 no bits');
  CheckNumber(IntelPpgttCacheBits(Gen12, 3), $18, 'gen12_pte_encode: PAT 3 bits 3, 4');
  CheckNumber(IntelPpgttCacheBits(Gen12, 2), $10, 'gen12_pte_encode: PAT 2 bit 4');
  CheckNumber(EncodePpgttEntryWithBits($123000, IntelPpgttCacheBits(Gen9, 0), False), $12301B,
    'a Gen9 LP uncached PPGTT entry');
  CheckNumber(EncodePpgttEntryWithBits($123000, IntelPpgttCacheBits(Gen9, 1), True), $123081,
    'a Gen9 LP snooped read-only entry');
  CheckNumber(EncodePpgttEntryWithBits($123000, IntelPpgttCacheBits(Gen12, 0), False),
    EncodePpgttEntry($123000, 0, False), 'Gen12 write-back as before');
  { gen8_init_scratch: the scratch PTE read-only where has_read_only. }
  Check(IntelPpgttHasReadOnly(Gen9), 'Gen9 LP: PPGTT has_read_only (scratch page read-only)');
  Check(not IntelPpgttHasReadOnly(Gen12), 'Gen12: no PPGTT has_read_only (scratch page writable)');
  CheckNumber(EncodePpgttEntryWithBits($123000, IntelPpgttCacheBits(Gen9, 0), IntelPpgttHasReadOnly(Gen9)), $123019,
    'gen8_init_scratch: the Gen9 LP scratch PTE (uncached, read-only)');
  { gen8_pde_encode: LLC no bits, NONE PWT|PCD (the scratch tables). }
  CheckNumber(EncodePageDirectoryEntry($5000), $5003, 'a page directory entry (cached)');
  CheckNumber(EncodeUncachedDirectoryEntry($5000), $501B, 'a scratch directory entry (uncached)');
end;

procedure TestCoherency;
var
  State: TIntelCacheState;
  Actions: TIntelCacheActions;
begin
  FillChar(State, SizeOf(State), 0);
  { shmem_object_init: no LLC, uncached, not coherent: flushed when its
    pages come, then in the CPU read domain only. }
  InitializeIntelCacheState(State, Gen9, Actions);
  CheckNumber(State.PatIndex, 0, 'a new Gen9 LP object is uncached');
  CheckNumber(State.CacheCoherent, 0, 'an uncached object without an LLC is not coherent');
  Check(CacheActionClflush in Actions, 'a new uncached object is flushed when its pages come');
  Check(not State.CacheDirty, 'and is clean after');
  CheckNumber(State.WriteDomain, 0, 'the flush leaves no write domain');
  CheckNumber(State.ReadDomains, I915GemDomainCpu, 'the CPU read domain stays');
  InitializeIntelCacheState(State, Gen12, Actions);
  CheckNumber(State.PatIndex, 0, 'a new Gen12 object is LLC (PAT 0)');
  CheckNumber(State.CacheCoherent, IntelCoherentForRead or IntelCoherentForWrite, 'LLC: coherent both ways');
  Check(Actions = [], 'a new LLC object needs no flush');
  CheckNumber(State.WriteDomain, I915GemDomainCpu, 'a new LLC object is in the CPU write domain');
  SetIntelCacheCoherency(State, Gen12, IntelCacheNone);
  CheckNumber(State.CacheCoherent, IntelCoherentForRead, 'uncached with an LLC: coherent for reads');
  Check(State.CacheDirty, 'and dirty (not coherent for writes)');
  SetIntelCacheCoherency(State, Gen9, IntelCacheLlc);
  CheckNumber(State.CacheCoherent, 3, 'snooped on Gen9 LP: coherent both ways');
  Check(not State.CacheDirty, 'and clean');
end;

procedure TestDomains;
var
  State: TIntelCacheState;
  Actions: TIntelCacheActions;
  Skip: Boolean;
begin
  FillChar(State, SizeOf(State), 0);
  InitializeIntelCacheState(State, Gen9, Actions);
  { Uncached: CPU writes through a WB map need a flush at the next GPU
    or display use. }
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, I915GemDomainCpu, Actions);
  Check(Actions = [], 'set_domain(CPU, CPU) on a CPU-read object: no flush yet');
  Check(State.CacheDirty, '__start_cpu_write marks an uncached object dirty');
  CheckNumber(State.WriteDomain, I915GemDomainCpu, 'the CPU write domain');
  Actions := [];
  PrepareIntelObjectForGpu(State, Actions);
  Check(CacheActionClflush in Actions, 'eb_move_to_gpu flushes a dirty uncached object');
  Check(not State.CacheDirty, 'clean after');
  MoveIntelObjectToGpu(State, True);
  CheckNumber(State.WriteDomain, I915GemDomainRender, 'a job writing it: the render domain');
  CheckNumber(State.ReadDomains, IntelGpuDomains, 'and only the GPU read domains');
  { Back to the CPU: an uncached object is invalidated (clflush). }
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, 0, Actions);
  Check(CacheActionClflush in Actions, 'set_domain(CPU) after the GPU wrote: CLFLUSH to invalidate');
  Check(not State.CacheDirty, 'uncached GPU writes leave nothing dirty');
  CheckNumber(State.ReadDomains, IntelGpuDomains or I915GemDomainCpu, 'the CPU read domain added');
  CheckNumber(State.WriteDomain, 0, 'no write domain');
  { The same again: already in the CPU read domain, nothing to do. }
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, 0, Actions);
  Check(Actions = [], 'set_domain(CPU) twice: nothing the second time');
  { WC: a write barrier when leaving it, a full barrier entering. }
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainWc, I915GemDomainWc, Actions);
  Check(Actions = [CacheActionMemoryBarrier], 'into the WC domain: mb()');
  CheckNumber(State.WriteDomain, I915GemDomainWc, 'the WC write domain');
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainWc, I915GemDomainWc, Actions);
  Check(Actions = [], 'set_domain(WC, WC) again: a no-op');
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainGtt, 0, Actions);
  Check(Actions = [CacheActionWriteBarrier, CacheActionMemoryBarrier], 'WC to GTT: wmb() then mb()');
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainGtt, I915GemDomainGtt, Actions);
  Check(State.GgttWrite, 'GTT writes mark the GGTT binding written');
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, 0, Actions);
  Check(CacheActionGgttWriteFlush in Actions, 'leaving the GTT write domain flushes GGTT writes');
  Check(CacheActionClflush in Actions, 'and invalidates the uncached object''s lines');
  { A snooped object: the GPU reads coherently, no CLFLUSH. }
  SetIntelCacheLevel(State, Gen9, IntelCacheLlc);
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, I915GemDomainCpu, Actions);
  Check(not (CacheActionClflush in Actions), 'a snooped object moves to the CPU without a flush');
  Actions := [];
  PrepareIntelObjectForGpu(State, Actions);
  Check(Actions = [], 'and goes to the GPU without one');
  MoveIntelObjectToGpu(State, True);
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, 0, Actions);
  Check(not (CacheActionClflush in Actions), 'snooped GPU writes need no flush to be read');
  Check(State.CacheDirty, 'but leave the object dirty (gpu_write_needs_clflush)');
  { set_domain's checks. }
  CheckNumber(CheckIntelSetDomain(I915GemDomainRender, 0, Skip), ErrorInvalidArgument,
    'set_domain refuses GPU domains');
  CheckNumber(CheckIntelSetDomain(I915GemDomainCpu or I915GemDomainGtt, I915GemDomainCpu, Skip),
    ErrorInvalidArgument, 'a write domain must be the only read domain');
  CheckNumber(CheckIntelSetDomain(0, 0, Skip), ErrorNone, 'no domains is accepted');
  Check(Skip, 'and does nothing');
end;

procedure TestScanoutAndCaching;
var
  State: TIntelCacheState;
  Actions: TIntelCacheActions;
  Level: LongWord;
begin
  FillChar(State, SizeOf(State), 0);
  InitializeIntelCacheState(State, Gen9, Actions);
  SetIntelCacheLevel(State, Gen9, IntelCacheLlc);
  CheckNumber(IntelDisplayCacheLevel(Gen9), IntelCacheNone, 'no eDRAM: scanout buffers are uncached');
  Check(SetIntelCacheLevel(State, Gen9, IntelDisplayCacheLevel(Gen9)), 'the pin for display changes the level');
  Check(not SetIntelCacheLevel(State, Gen9, IntelCacheNone), 'a second time it does not');
  State.IsFramebuffer := True;
  Actions := [];
  FlushIntelIfDisplay(State, Actions);
  Check(CacheActionClflush in Actions, 'the pin flushes stale lines (cache_dirty, forced)');
  Check(not State.CacheDirty, 'clean after the flush for display');
  Actions := [];
  ApplyIntelSetDomain(State, I915GemDomainCpu, I915GemDomainCpu, Actions);
  Actions := [];
  FlushIntelIfDisplay(State, Actions);
  Check(CacheActionClflush in Actions, 'sw_finish flushes CPU writes to a framebuffer');
  { A snooped framebuffer with an LLC stays flushed too. }
  InitializeIntelCacheState(State, Gen12, Actions);
  State.IsFramebuffer := True;
  Check(IntelCpuWriteNeedsClflush(State), 'CPU writes to a framebuffer need a flush even when coherent');
  State.IsFramebuffer := False;
  Check(not IntelCpuWriteNeedsClflush(State), 'not otherwise on an LLC');
  { set_caching. }
  CheckNumber(IntelLevelOfCaching(Gen9, I915CachingNone, Level), ErrorNone, 'I915_CACHING_NONE');
  CheckNumber(Level, IntelCacheNone, 'is I915_CACHE_NONE');
  CheckNumber(IntelLevelOfCaching(Gen9, I915CachingCached, Level), ErrorNone, 'I915_CACHING_CACHED with snooping');
  CheckNumber(Level, IntelCacheLlc, 'is I915_CACHE_LLC');
  IntelLevelOfCaching(Gen9, I915CachingDisplay, Level);
  CheckNumber(Level, IntelCacheNone, 'I915_CACHING_DISPLAY without eDRAM is I915_CACHE_NONE');
  CheckNumber(IntelLevelOfCaching(Gen9, 3, Level), ErrorInvalidArgument, 'an unknown caching mode');
  SetIntelCacheCoherency(State, Gen9, IntelCacheL3Llc);
  CheckNumber(IntelCachingOfState(State, Gen9), I915CachingCached, 'get_caching: L3+LLC is cached');
  SetIntelCacheCoherency(State, Gen9, IntelCacheWriteThrough);
  CheckNumber(IntelCachingOfState(State, Gen9), I915CachingDisplay, 'get_caching: WT is display');
  SetIntelCacheCoherency(State, Gen12, IntelCacheNone);
  CheckNumber(IntelCachingOfState(State, Gen12), I915CachingNone, 'get_caching: Gen12 PAT 3 is none');
end;

procedure TestMapTypes;
var
  MapType: TIntelMapType;
begin
  CheckNumber(IntelMapTypeOf(I915MmapOffsetGtt, True, True, MapType), ErrorNone, 'GTT with the aperture');
  Check(IntelMapCachingOf(MapType) = IntelMapCachingWriteCombining, 'GTT maps write-combined');
  CheckNumber(IntelMapTypeOf(I915MmapOffsetGtt, False, True, MapType), ErrorNoDevice, 'GTT without the aperture');
  IntelMapTypeOf(I915MmapOffsetWc, True, True, MapType);
  Check(IntelMapCachingOf(MapType) = IntelMapCachingWriteCombining, 'WC maps write-combined');
  CheckNumber(IntelMapTypeOf(I915MmapOffsetWc, True, False, MapType), ErrorNoDevice, 'WC needs PAT');
  IntelMapTypeOf(I915MmapOffsetWb, True, True, MapType);
  Check(IntelMapCachingOf(MapType) = IntelMapCachingWriteBack, 'WB maps cached');
  IntelMapTypeOf(I915MmapOffsetUc, True, True, MapType);
  Check(IntelMapCachingOf(MapType) = IntelMapCachingUncached, 'UC maps uncached');
  { i915_gem_mmap_offset_ioctl takes FIXED; __assign_mmap_offset refuses
    it after the lookup (a bad handle is ENOENT first). }
  CheckNumber(IntelMapTypeOf(I915MmapOffsetFixed, True, True, MapType), ErrorNone, 'FIXED is a known type');
  CheckNumber(IntelMapOffsetAssignable(MapType), ErrorNoDevice, 'FIXED is for discrete memory');
  IntelMapTypeOf(I915MmapOffsetWb, True, True, MapType);
  CheckNumber(IntelMapOffsetAssignable(MapType), ErrorNone, 'WB is assigned on system memory');
  CheckNumber(IntelMapTypeOf(5, True, True, MapType), ErrorInvalidArgument, 'an unknown type');
  CheckNumber(IntelMapTypeOf(QWord(1) shl 32 or 1, True, True, MapType), ErrorInvalidArgument,
    'high flag bits are not ignored');
end;

{ vm_fault_gtt: !(has_cache_level(NONE) || HAS_LLC) is -EFAULT. }
procedure TestGttMapSnoop;
var
  State: TIntelCacheState;
  Actions: TIntelCacheActions;
begin
  InitializeIntelCacheState(State, Gen9, Actions);
  CheckNumber(IntelGttMapAllowed(State, Gen9), ErrorNone, 'GTT map: an uncached object without an LLC');
  SetIntelCacheLevel(State, Gen9, IntelCacheLlc);
  CheckNumber(IntelGttMapAllowed(State, Gen9), ErrorBadAddress, 'GTT map: a snooped object without an LLC is EFAULT');
  InitializeIntelCacheState(State, Gen12, Actions);
  SetIntelCacheLevel(State, Gen12, IntelCacheLlc);
  CheckNumber(IntelGttMapAllowed(State, Gen12), ErrorNone, 'GTT map: any level with an LLC');
end;

procedure RunCacheTests;
begin
  Gen9 := IntelCachePlatformOf(9, False);
  Gen12 := IntelCachePlatformOf(12, True);
  TestPatAndEntries;
  TestCoherency;
  TestDomains;
  TestScanoutAndCaching;
  TestMapTypes;
  TestGttMapSnoop;
end;

end.
