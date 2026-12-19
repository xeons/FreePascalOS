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

  Binding and invalidation follow Linux's drivers/gpu/drm/i915/gt/intel_ggtt.c
  (gen8_ggtt_insert_entries, gen8_ggtt_invalidate):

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
  The global GTT of an Intel GPU (docs/architecture/intel-graphics.md, "GT: memory, engines,
  submission"): the one address space the display and the engines'
  global state use. Its entries are the upper half of BAR 0, mapped
  uncached; a range allocator hands out GPU addresses (the firmware's
  framebuffer and the GuC's top kept out); binding writes the pages'
  entries, unbinding points them at a scratch page, and both end with
  the GTT's flush. Entries nobody bound are left as the firmware left
  them (the firmware's framebuffer among them) until something is bound
  there. Passive level (the GGTT's mutex).
}
unit Drivers.IntelGgtt;

{$mode objfpc}

interface

uses
  Memory.Layout,
  Graphics.RangeAllocator,
  Drivers.IntelGpuState;

{ Maps the entries and sets the allocator up; False (logged) if BAR 0
  cannot be mapped or the stolen memory says there is no GGTT. }
function InitializeIntelGgtt(Gpu: PIntelGpu; GgttPhysical: QWord): Boolean;
{ Keeps [Start, Start + Size) out of the allocator (the firmware's
  framebuffer while it is shown). }
function KeepFirmwareGgttRange(Gpu: PIntelGpu; Start, Size: QWord): Boolean;
{ Gives the firmware's range back (no plane shows it any more). }
procedure ReleaseFirmwareGgttRange(Gpu: PIntelGpu);
{ Binds PageCount pages at a GPU address aligned to Alignment; Node gets
  the range. False if the GGTT is full. }
function BindIntelGgttPages(Gpu: PIntelGpu; Pages: PPhysicalAddress; PageCount, Alignment: QWord;
  var Node: TRangeNode): Boolean;
procedure UnbindIntelGgtt(Gpu: PIntelGpu; var Node: TRangeNode);
{ The entry for GPU address Address (0 outside the GGTT). }
function ReadIntelGgttEntry(Gpu: PIntelGpu; Address: QWord): QWord;
{ The GTT's write buffer flushed and its translations invalidated. }
procedure InvalidateIntelGgtt(Gpu: PIntelGpu);

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Memory.DeviceMapping,
  Io.Dma,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelGttEntries;

procedure LogFailure(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function InitializeIntelGgtt(Gpu: PIntelGpu; GgttPhysical: QWord): Boolean;
var
  Ggtt: ^TIntelGgtt;
  Span: QWord;
begin
  Result := False;
  Ggtt := @Gpu^.Ggtt;
  if Gpu^.Stolen.GgttEntryBytes = 0 then
  begin
    LogFailure('the firmware gave the GGTT no memory (GGC.GGMS is 0)');
    Exit;
  end;
  Ggtt^.EntryCount := Gpu^.Stolen.GgttEntryBytes div SizeOf(QWord);
  Ggtt^.Entries := PQWord(MapDeviceMemory(GgttPhysical, Gpu^.Stolen.GgttEntryBytes));
  if Ggtt^.Entries = nil then
  begin
    LogFailure('the GGTT''s entries could not be mapped');
    Exit;
  end;
  if not AllocateDmaBuffer(Gpu^.Dma, GttPageSize, DmaShared, Ggtt^.Scratch) then
  begin
    LogFailure('no scratch page for the GGTT');
    Exit;
  end;
  InitializeMutex(Ggtt^.Lock);
  Span := Ggtt^.EntryCount * GttPageSize;
  InitializeRangeAllocator(Ggtt^.Allocator, 0, Span);
  if Span > IntelGgttGucTop then
    ReserveRange(Ggtt^.Allocator, @Ggtt^.GucTop, IntelGgttGucTop, Span - IntelGgttGucTop);
  Result := True;
end;

function KeepFirmwareGgttRange(Gpu: PIntelGpu; Start, Size: QWord): Boolean;
begin
  AcquireMutex(Gpu^.Ggtt.Lock);
  Result := not Gpu^.Ggtt.FirmwareFramebufferKept and
    ReserveRange(Gpu^.Ggtt.Allocator, @Gpu^.Ggtt.FirmwareFramebuffer, Start, Size);
  if Result then
    Gpu^.Ggtt.FirmwareFramebufferKept := True;
  ReleaseMutex(Gpu^.Ggtt.Lock);
end;

procedure InvalidateIntelGgtt(Gpu: PIntelGpu);
begin
  { The uncached write after the entries' writes pushes them out; the
    read makes sure it arrived. }
  IntelWrite32(Gpu^.Mmio, Gen6GraphicsFlushControl, Gen6GraphicsFlushEnable);
  IntelRead32(Gpu^.Mmio, Gen6GraphicsFlushControl);
end;

{ Where the GPU reaches a page (the same address unless a bus window
  moves it). }
function DeviceAddressOf(Gpu: PIntelGpu; Physical: QWord): QWord;
begin
  if not TranslateDmaAddress(Gpu^.Dma, Physical, GttPageSize, Result) then
    Result := Physical;
end;

procedure PointAtScratch(Gpu: PIntelGpu; First, Count: QWord);
var
  Entry: QWord;
  Index: QWord;
begin
  Entry := EncodeGgttEntry(Gpu^.Ggtt.Scratch.DeviceAddress);
  Index := 0;
  while Index < Count do
  begin
    Gpu^.Ggtt.Entries[First + Index] := Entry;
    Inc(Index);
  end;
end;

procedure ReleaseFirmwareGgttRange(Gpu: PIntelGpu);
begin
  AcquireMutex(Gpu^.Ggtt.Lock);
  if Gpu^.Ggtt.FirmwareFramebufferKept then
  begin
    PointAtScratch(Gpu, Gpu^.Ggtt.FirmwareFramebuffer.Start div GttPageSize,
      Gpu^.Ggtt.FirmwareFramebuffer.Size div GttPageSize);
    RemoveRange(Gpu^.Ggtt.Allocator, @Gpu^.Ggtt.FirmwareFramebuffer);
    Gpu^.Ggtt.FirmwareFramebufferKept := False;
    InvalidateIntelGgtt(Gpu);
  end;
  ReleaseMutex(Gpu^.Ggtt.Lock);
end;

function BindIntelGgttPages(Gpu: PIntelGpu; Pages: PPhysicalAddress; PageCount, Alignment: QWord;
  var Node: TRangeNode): Boolean;
var
  Request: TRangeRequest;
  First: QWord;
  Index: QWord;
begin
  SetRangeRequest(Request, PageCount * GttPageSize, Alignment);
  AcquireMutex(Gpu^.Ggtt.Lock);
  Result := InsertRange(Gpu^.Ggtt.Allocator, @Node, Request);
  if Result then
  begin
    First := Node.Start div GttPageSize;
    Index := 0;
    while Index < PageCount do
    begin
      Gpu^.Ggtt.Entries[First + Index] := EncodeGgttEntry(DeviceAddressOf(Gpu, Pages[Index]));
      Inc(Index);
    end;
    InvalidateIntelGgtt(Gpu);
  end;
  ReleaseMutex(Gpu^.Ggtt.Lock);
end;

procedure UnbindIntelGgtt(Gpu: PIntelGpu; var Node: TRangeNode);
begin
  AcquireMutex(Gpu^.Ggtt.Lock);
  if Node.Allocated then
  begin
    PointAtScratch(Gpu, Node.Start div GttPageSize, Node.Size div GttPageSize);
    RemoveRange(Gpu^.Ggtt.Allocator, @Node);
    InvalidateIntelGgtt(Gpu);
  end;
  ReleaseMutex(Gpu^.Ggtt.Lock);
end;

function ReadIntelGgttEntry(Gpu: PIntelGpu; Address: QWord): QWord;
var
  Index: QWord;
begin
  Index := Address div GttPageSize;
  if (Gpu^.Ggtt.Entries = nil) or (Index >= Gpu^.Ggtt.EntryCount) then
    Exit(0);
  Result := Gpu^.Ggtt.Entries[Index];
end;

end.
