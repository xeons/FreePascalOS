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
  Memory overlays of block devices: where the writes to a device go when
  they must not reach it (the live system's volume: kernel option live,
  Io.LiveMedium).

  An overlay keeps whole chunks of OverlayChunkBytes (a page) of the
  device's contents, those written since it was attached, in pages from
  the physical page allocator reached through the physical memory
  window. They are found through a three-level radix map (each level a
  page of 512 entries: 512 GiB of device). A chunk once taken stays
  until the system stops: what was written reads back, and the device
  below never sees it.

  This unit only keeps the chunks (FindOverlayChunk, AddOverlayChunk);
  Io.BlockDevice reads and writes through them, copying a chunk up from
  the device before a write that covers only part of it. Its mutex
  (LockOverlay) keeps writes and copies whole; lookups take it too.
  Everything here runs at PassiveLevel.
}
unit Io.BlockOverlay;

{$mode objfpc}

interface

uses
  Kernel.Mutex;

const
  OverlayChunkBytes = 4096;
  OverlayEntriesPerLevel = 512;
  OverlayLevelShift = 9;

type
  POverlayLevel = ^TOverlayLevel;
  TOverlayLevel = array[0..OverlayEntriesPerLevel - 1] of Pointer;

  TBlockOverlay = record
    Lock: TMutex;
    Root: POverlayLevel;
    { Chunks held, and the pages of the map. }
    ChunkCount: QWord;
    MapPageCount: QWord;
    { A chunk could not be had (out of memory); said once. }
    RanOut: Boolean;
  end;
  PBlockOverlay = ^TBlockOverlay;

{ A new, empty overlay; nil without memory. }
function CreateBlockOverlay: PBlockOverlay;
procedure LockOverlay(Overlay: PBlockOverlay);
procedure UnlockOverlay(Overlay: PBlockOverlay);
{ The chunk's data (OverlayChunkBytes), nil if it was never written. }
function FindOverlayChunk(Overlay: PBlockOverlay; Chunk: QWord): Pointer;
{ A new zeroed chunk put in the map (the caller fills it); nil without
  memory or past the map's reach. The caller holds the lock. }
function AddOverlayChunk(Overlay: PBlockOverlay; Chunk: QWord): Pointer;
{ The bytes the overlay holds (chunks and map). }
function OverlayBytesUsed(Overlay: PBlockOverlay): QWord;

implementation

uses
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap;

const
  LevelMask = OverlayEntriesPerLevel - 1;
  { Three levels of 512 entries. }
  ChunkLimit = QWord(1) shl (3 * OverlayLevelShift);

function NewPage: Pointer;
var
  Physical: TPhysicalAddress;
begin
  Physical := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if Physical = 0 then
    Exit(nil);
  Result := PhysicalToVirtual(Physical);
end;

function CreateBlockOverlay: PBlockOverlay;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TBlockOverlay));
  if Result = nil then
    Exit;
  InitializeMutex(Result^.Lock);
  Result^.Root := NewPage;
  if Result^.Root = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.MapPageCount := 1;
end;

procedure LockOverlay(Overlay: PBlockOverlay);
begin
  AcquireMutex(Overlay^.Lock);
end;

procedure UnlockOverlay(Overlay: PBlockOverlay);
begin
  ReleaseMutex(Overlay^.Lock);
end;

function LevelIndex(Chunk: QWord; Level: Integer): Integer;
begin
  Result := Integer((Chunk shr (OverlayLevelShift * (2 - Level))) and LevelMask);
end;

function FindOverlayChunk(Overlay: PBlockOverlay; Chunk: QWord): Pointer;
var
  Node: POverlayLevel;
  Level: Integer;
begin
  if Chunk >= ChunkLimit then
    Exit(nil);
  LockOverlay(Overlay);
  Node := Overlay^.Root;
  for Level := 0 to 1 do
  begin
    Node := POverlayLevel(Node^[LevelIndex(Chunk, Level)]);
    if Node = nil then
      Break;
  end;
  if Node = nil then
    Result := nil
  else
    Result := Node^[LevelIndex(Chunk, 2)];
  UnlockOverlay(Overlay);
end;

function AddOverlayChunk(Overlay: PBlockOverlay; Chunk: QWord): Pointer;
var
  Node: POverlayLevel;
  Next: POverlayLevel;
  Level: Integer;
begin
  Result := nil;
  if Chunk >= ChunkLimit then
    Exit;
  Node := Overlay^.Root;
  for Level := 0 to 1 do
  begin
    Next := POverlayLevel(Node^[LevelIndex(Chunk, Level)]);
    if Next = nil then
    begin
      Next := NewPage;
      if Next = nil then
        Exit;
      Node^[LevelIndex(Chunk, Level)] := Next;
      Inc(Overlay^.MapPageCount);
    end;
    Node := Next;
  end;
  Result := Node^[LevelIndex(Chunk, 2)];
  if Result <> nil then
    Exit;
  Result := NewPage;
  if Result = nil then
    Exit;
  Node^[LevelIndex(Chunk, 2)] := Result;
  Inc(Overlay^.ChunkCount);
end;

function OverlayBytesUsed(Overlay: PBlockOverlay): QWord;
begin
  Result := (Overlay^.ChunkCount + Overlay^.MapPageCount) * OverlayChunkBytes;
end;

end.
