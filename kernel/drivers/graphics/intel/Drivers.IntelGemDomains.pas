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

  What each ioctl does follows Linux's drivers/gpu/drm/i915/gem/
  i915_gem_domain.c, i915_gem_mman.c and i915_gem.c (sw_finish):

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
  A buffer object's caching and cache domains, done
  (docs/architecture/intel-graphics-gen9.md, "Caching without an LLC"):
  the rules are Drivers.IntelCacheRules'; this unit waits for the GPU,
  holds the buffer's lock, and flushes the processor's cache lines or
  drains its write buffers as the rules say. SET_DOMAIN, SW_FINISH,
  SET_CACHING, GET_CACHING and GEM_MMAP_OFFSET are here, with the pin
  for display, the execbuffer's flush before a job and its domains
  after, and the mmap of each offset type. Passive level.
}
unit Drivers.IntelGemDomains;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState;

const
  { The fake offsets of a buffer: 0 the dumb buffer's (and the
    framework's), then one per i915 mmap type (TIntelMapType + 1). }
  IntelMapOffsetKinds = 5;

{ A new buffer's cache state (shmem_object_init and the flush of its
  pages when they come). }
procedure InitializeIntelBufferCaching(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
{ i915_gem_object_pin_to_display_plane's caching: uncached (or
  write-through) without an LLC, the buffer marked a framebuffer and its
  processor writes flushed. With an LLC nothing changes (the flips flush
  what they show, Drivers.IntelCacheFlush). }
procedure PrepareIntelBufferForDisplay(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
{ eb_move_to_gpu's flush of a dirty buffer the GPU does not snoop. }
procedure PrepareIntelBufferForGpu(Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
{ _i915_vma_move_to_active's domains for a buffer a job uses. }
procedure MoveIntelBufferToGpu(Intel: PIntelBuffer; Write: Boolean);
{ The driver operation: mmap of a buffer's offset of Kind. }
function MapIntelBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject; Kind: LongWord;
  Inside, Length: QWord; out Physical: QWord; out Pages: Pointer;
  out WriteCombining, Uncached: Boolean): LongInt;

function HandleGemMmapOffset(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSetDomain(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSwFinish(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemGetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Kernel.Mutex,
  Memory.Layout,
  Graphics.Fences,
  Graphics.BufferObjects,
  Graphics.BufferFences,
  Drivers.IntelMmio,
  Drivers.IntelCacheRules,
  Drivers.IntelCacheFlush,
  Drivers.IntelBuffers;

const
  { RING_TAIL(RENDER_RING_BASE): intel_gt_flush_ggtt_writes' posting
    read. }
  RenderRingTail = $2030;

procedure Perform(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Actions: TIntelCacheActions);
begin
  if CacheActionGgttWriteFlush in Actions then
  begin
    StoreFence;
    if not Gpu^.CachePlatform.CoherentGgtt then
      IntelRead32(Gpu^.Mmio, RenderRingTail);
  end;
  if CacheActionWriteBarrier in Actions then
    StoreFence;
  if CacheActionClflush in Actions then
    FlushBufferRange(Buffer, 0, Buffer^.Size);
  if CacheActionMemoryBarrier in Actions then
    FullMemoryFence;
end;

procedure InitializeIntelBufferCaching(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
var
  Actions: TIntelCacheActions;
begin
  InitializeMutex(Intel^.Lock);
  InitializeIntelCacheState(Intel^.Cache, Gpu^.CachePlatform, Actions);
  Perform(Gpu, Buffer, Actions);
end;

{ Every job using the buffer finished (I915_WAIT_ALL), or only its
  writer. }
function WaitForBuffer(Buffer: PGraphicsBufferObject; All: Boolean): LongInt;
begin
  Result := WaitForBufferFences(Buffer, All, FenceDeadlineNever, True);
end;

{ i915_gem_object_set_cache_level: False only if the wait failed. }
function ChangeCacheLevel(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Intel: PIntelBuffer;
  Level: LongWord; out Error: LongInt): Boolean;
begin
  Error := ErrorNone;
  if IntelObjectHasCacheLevel(Intel^.Cache, Gpu^.CachePlatform, Level) then
    Exit(True);
  Error := WaitForBuffer(Buffer, True);
  if Error <> ErrorNone then
    Exit(False);
  AcquireMutex(Intel^.Lock);
  { The bindings take the new PAT index when next bound
    (Drivers.IntelVmBindings). }
  SetIntelCacheLevel(Intel^.Cache, Gpu^.CachePlatform, Level);
  ReleaseMutex(Intel^.Lock);
  Result := True;
end;

procedure PrepareIntelBufferForDisplay(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
var
  Actions: TIntelCacheActions;
  Error: LongInt;
begin
  if Gpu^.CachePlatform.HasLlc then
    Exit;
  ChangeCacheLevel(Gpu, Buffer, Intel, IntelDisplayCacheLevel(Gpu^.CachePlatform), Error);
  Actions := [];
  AcquireMutex(Intel^.Lock);
  Intel^.Cache.IsFramebuffer := True;
  FlushIntelIfDisplay(Intel^.Cache, Actions);
  Perform(Gpu, Buffer, Actions);
  ReleaseMutex(Intel^.Lock);
end;

procedure PrepareIntelBufferForGpu(Buffer: PGraphicsBufferObject; Intel: PIntelBuffer);
var
  Actions: TIntelCacheActions;
begin
  Actions := [];
  AcquireMutex(Intel^.Lock);
  PrepareIntelObjectForGpu(Intel^.Cache, Actions);
  { No register is read for a flush before a job. }
  if CacheActionClflush in Actions then
    FlushBufferRange(Buffer, 0, Buffer^.Size);
  ReleaseMutex(Intel^.Lock);
end;

procedure MoveIntelBufferToGpu(Intel: PIntelBuffer; Write: Boolean);
begin
  AcquireMutex(Intel^.Lock);
  MoveIntelObjectToGpu(Intel^.Cache, Write);
  ReleaseMutex(Intel^.Lock);
end;

function MapIntelBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject; Kind: LongWord;
  Inside, Length: QWord; out Physical: QWord; out Pages: Pointer;
  out WriteCombining, Uncached: Boolean): LongInt;
var
  Gpu: PIntelGpu;
  Intel: PIntelBuffer;
  Caching: TIntelMapCaching;
begin
  Gpu := IntelGpuOf(Device);
  Physical := 0;
  Pages := nil;
  WriteCombining := False;
  Uncached := False;
  Intel := IntelBufferData(Buffer);
  if (Intel = nil) or (Buffer^.Pages = nil) then
    Exit(ErrorOutOfMemory);
  if Kind = 0 then
  begin
    { i915_gem_dumb_mmap_offset: write-combined; with an LLC the pages
      stay cached as before (the flips flush what they show). }
    if Gpu^.CachePlatform.HasLlc then
      Caching := IntelMapCachingWriteBack
    else
      Caching := IntelMapCachingWriteCombining;
  end
  else if Kind - 1 > LongWord(Ord(High(TIntelMapType))) then
    Exit(ErrorInvalidArgument)
  else
  begin
    { Through the aperture the processor sees the pages write-combined
      and linear: a tiled buffer would need a fence register to detile
      it, which is not offered. }
    if (TIntelMapType(Kind - 1) = IntelMapGtt) and (Intel^.Tiling <> I915TilingNone) then
      Exit(ErrorInvalidArgument);
    if TIntelMapType(Kind - 1) = IntelMapGtt then
    begin
      AcquireMutex(Intel^.Lock);
      Result := IntelGttMapAllowed(Intel^.Cache, Gpu^.CachePlatform);
      ReleaseMutex(Intel^.Lock);
      if Result <> ErrorNone then
        Exit;
    end;
    Caching := IntelMapCachingOf(TIntelMapType(Kind - 1));
  end;
  WriteCombining := Caching = IntelMapCachingWriteCombining;
  Uncached := Caching = IntelMapCachingUncached;
  Pages := @Buffer^.Pages[Inside shr PageShift];
  Result := ErrorNone;
end;

function HandleGemMmapOffset(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemMmapOffset;
  Buffer: PGraphicsBufferObject;
  MapType: TIntelMapType;
begin
  Request := Data;
  { i915_user_extensions with no extension known; pad is not checked
    (old programs fill it with garbage). }
  if Request^.Extensions <> 0 then
    Exit(ErrorInvalidArgument);
  Result := IntelMapTypeOf(Request^.Flags, IntelGpuOf(Device)^.ApertureBase <> 0, True, MapType);
  if Result <> ErrorNone then
    Exit;
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Result := IntelMapOffsetAssignable(MapType);
  if Result = ErrorNone then
  begin
    Request^.Offset := BufferMapOffsetOfKind(Buffer, LongWord(Ord(MapType)) + 1);
    if Request^.Offset = 0 then
      Result := ErrorOutOfMemory;
  end;
  DereferenceBufferObject(Buffer);
end;

{ The buffer of a handle and its Intel record (Buffer referenced; nil
  with ErrorNotFound or ErrorOutOfMemory). }
function LookUp(File_: PGraphicsFile; Handle: LongWord; out Buffer: PGraphicsBufferObject;
  out Intel: PIntelBuffer): LongInt;
begin
  Intel := nil;
  Buffer := LookupBufferHandle(File_, Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Intel := IntelBufferData(Buffer);
  if Intel = nil then
  begin
    DereferenceBufferObject(Buffer);
    Buffer := nil;
    Exit(ErrorOutOfMemory);
  end;
  Result := ErrorNone;
end;

function HandleGemSetDomain(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemSetDomain;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
  Skip: Boolean;
  Actions: TIntelCacheActions;
begin
  Request := Data;
  Result := CheckIntelSetDomain(Request^.ReadDomains, Request^.WriteDomain, Skip);
  if (Result <> ErrorNone) or Skip then
    Exit;
  Result := LookUp(File_, Request^.Handle, Buffer, Intel);
  if Result <> ErrorNone then
    Exit;
  { Writing waits for every job using it; reading for the writer. }
  Result := WaitForBuffer(Buffer, Request^.WriteDomain <> 0);
  if Result = ErrorNone then
  begin
    Actions := [];
    AcquireMutex(Intel^.Lock);
    ApplyIntelSetDomain(Intel^.Cache, Request^.ReadDomains, Request^.WriteDomain, Actions);
    Perform(IntelGpuOf(Device), Buffer, Actions);
    ReleaseMutex(Intel^.Lock);
  end;
  DereferenceBufferObject(Buffer);
end;

function HandleGemSwFinish(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemSwFinish;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
  Actions: TIntelCacheActions;
begin
  Request := Data;
  Result := LookUp(File_, Request^.Handle, Buffer, Intel);
  if Result <> ErrorNone then
    Exit;
  { Pinned buffers may be scanout, so flush the cache. }
  Actions := [];
  AcquireMutex(Intel^.Lock);
  FlushIntelIfDisplay(Intel^.Cache, Actions);
  Perform(IntelGpuOf(Device), Buffer, Actions);
  ReleaseMutex(Intel^.Lock);
  DereferenceBufferObject(Buffer);
end;

function HandleGemSetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCaching;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
  Level: LongWord;
  Gpu: PIntelGpu;
begin
  Request := Data;
  Gpu := IntelGpuOf(Device);
  Result := IntelLevelOfCaching(Gpu^.CachePlatform, Request^.Caching, Level);
  if Result <> ErrorNone then
    Exit;
  Result := LookUp(File_, Request^.Handle, Buffer, Intel);
  if Result <> ErrorNone then
    Exit;
  ChangeCacheLevel(Gpu, Buffer, Intel, Level, Result);
  DereferenceBufferObject(Buffer);
end;

function HandleGemGetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCaching;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
begin
  Request := Data;
  Result := LookUp(File_, Request^.Handle, Buffer, Intel);
  if Result <> ErrorNone then
    Exit;
  Request^.Caching := IntelCachingOfState(Intel^.Cache, IntelGpuOf(Device)^.CachePlatform);
  DereferenceBufferObject(Buffer);
end;

end.
