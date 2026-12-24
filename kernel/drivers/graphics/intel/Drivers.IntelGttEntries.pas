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

  The entry formats follow Linux's drivers/gpu/drm/i915/gt/intel_ggtt.c,
  gt/gen8_ppgtt.c and gt/intel_gtt.h:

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
  The Gen12 translation table entries (docs/architecture/intel-graphics.md, "GT: memory,
  engines, submission"):

  - a GGTT entry is the page's address (bits 45:12) with the present bit;
    its caching is the GGTT's (PAT index 0);
  - a PPGTT entry adds the writable bit and the PAT index in bits 3, 4
    and 7 (Gen12; before Gen12 the cache level picks the bits,
    Drivers.IntelCacheRules); a page directory entry at any level is
    the next table's address, present and writable, cached, and the
    scratch tables' uncached;
  - a 48-bit address splits into four 9-bit table indices above the
    page offset (level 3, the PML4, at bits 47:39).

  Gen12's private PAT (i915's TGL_CACHELEVEL): index 0 write-back
  (through the LLC), 1 write-combining, 2 write-through, 3 uncached.
  Pure: tested on the host.
}
unit Drivers.IntelGttEntries;

{$mode objfpc}

interface

const
  GttPageSize = 4096;
  GttPageShift = 12;
  GttEntriesPerTable = 512;
  { PAT indices. }
  IntelPatWriteBack = 0;
  IntelPatWriteCombining = 1;
  IntelPatWriteThrough = 2;
  IntelPatUncached = 3;

  GttEntryPresent = QWord(1) shl 0;
  GttEntryWritable = QWord(1) shl 1;
  GttEntryPat0 = QWord(1) shl 3;
  GttEntryPat1 = QWord(1) shl 4;
  GttEntryPat2 = QWord(1) shl 7;
  GgttEntryAddressMask = QWord($00003FFFFFFFF000);

function EncodeGgttEntry(Physical: QWord): QWord;
function GgttEntryAddress(Entry: QWord): QWord;
function GgttEntryIsPresent(Entry: QWord): Boolean;
{ A PPGTT page entry for Physical with PAT index Pat; ReadOnly clears the
  writable bit. }
function EncodePpgttEntry(Physical: QWord; Pat: LongWord; ReadOnly: Boolean): QWord;
{ The same with the caching bits given (Drivers.IntelCacheRules'
  IntelPpgttCacheBits: gen8_pte_encode or gen12_pte_encode). }
function EncodePpgttEntryWithBits(Physical, CacheBits: QWord; ReadOnly: Boolean): QWord;
{ A page directory entry (any level above the page tables):
  gen8_pde_encode for I915_CACHE_LLC (PPAT_CACHED_PDE, no bits). }
function EncodePageDirectoryEntry(Physical: QWord): QWord;
{ gen8_pde_encode for I915_CACHE_NONE (PPAT_UNCACHED): the scratch
  tables' entries. }
function EncodeUncachedDirectoryEntry(Physical: QWord): QWord;
{ The index of GPU address Address in the table of Level (0: the page
  table, 3: the PML4). }
function PpgttTableIndex(Address: QWord; Level: LongInt): LongWord;

implementation

function EncodeGgttEntry(Physical: QWord): QWord;
begin
  Result := (Physical and GgttEntryAddressMask) or GttEntryPresent;
end;

function GgttEntryAddress(Entry: QWord): QWord;
begin
  Result := Entry and GgttEntryAddressMask;
end;

function GgttEntryIsPresent(Entry: QWord): Boolean;
begin
  Result := (Entry and GttEntryPresent) <> 0;
end;

function EncodePpgttEntry(Physical: QWord; Pat: LongWord; ReadOnly: Boolean): QWord;
begin
  Result := (Physical and GgttEntryAddressMask) or GttEntryPresent;
  if not ReadOnly then
    Result := Result or GttEntryWritable;
  if (Pat and 1) <> 0 then
    Result := Result or GttEntryPat0;
  if (Pat and 2) <> 0 then
    Result := Result or GttEntryPat1;
  if (Pat and 4) <> 0 then
    Result := Result or GttEntryPat2;
end;

function EncodePpgttEntryWithBits(Physical, CacheBits: QWord; ReadOnly: Boolean): QWord;
begin
  Result := (Physical and GgttEntryAddressMask) or GttEntryPresent or CacheBits;
  if not ReadOnly then
    Result := Result or GttEntryWritable;
end;

function EncodeUncachedDirectoryEntry(Physical: QWord): QWord;
begin
  Result := EncodePageDirectoryEntry(Physical) or GttEntryPat0 or GttEntryPat1;
end;

function EncodePageDirectoryEntry(Physical: QWord): QWord;
begin
  Result := (Physical and GgttEntryAddressMask) or GttEntryPresent or GttEntryWritable;
end;

function PpgttTableIndex(Address: QWord; Level: LongInt): LongWord;
begin
  Result := LongWord((Address shr (GttPageShift + 9 * Level)) and (GttEntriesPerTable - 1));
end;

end.
