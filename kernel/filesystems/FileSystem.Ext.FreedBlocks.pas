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
  The blocks the running journal transaction freed.

  File data is written in place at once, while the transaction that
  freed a block is committed only later. A block freed in the running
  transaction and handed out again as file data would get its new
  contents on the disk while, after a crash, the committed state still
  has it belong to its old file (or, metadata, have older copies in the
  log replayed over it). So the allocator passes over these blocks until
  the transaction commits (as jbd2's committed bitmaps do).

  The set is a sorted array of disjoint ranges: frees mostly come in
  runs (a file's extents), which merge.
}
unit FileSystem.Ext.FreedBlocks;

{$mode objfpc}
{$pointermath on}

interface

type
  PFreedRange = ^TFreedRange;
  TFreedRange = record
    First: QWord;
    { Past the last block. }
    Finish: QWord;
  end;

  TFreedBlocks = record
    Ranges: PFreedRange;
    Count: LongWord;
    Capacity: LongWord;
  end;

{ Adds [First, First + Count); False if memory is short (nothing added). }
function AddFreedBlocks(var Freed: TFreedBlocks; First, Count: QWord): Boolean;
function FreedBlocksContain(const Freed: TFreedBlocks; Block: QWord): Boolean;
{ Empties the set (the transaction committed or was dropped). }
procedure ClearFreedBlocks(var Freed: TFreedBlocks);
procedure ReleaseFreedBlocks(var Freed: TFreedBlocks);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap;

const
  InitialCapacity = 64;

{ The index of the first range starting after Block (Count if none). }
function FirstRangeAfter(const Freed: TFreedBlocks; Block: QWord): LongWord;
var
  Lower: LongWord;
  Upper: LongWord;
  Middle: LongWord;
begin
  Lower := 0;
  Upper := Freed.Count;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if Freed.Ranges[Middle].First > Block then
      Upper := Middle
    else
      Lower := Middle + 1;
  end;
  Result := Lower;
end;

function FreedBlocksContain(const Freed: TFreedBlocks; Block: QWord): Boolean;
var
  Index: LongWord;
begin
  if Freed.Count = 0 then
    Exit(False);
  Index := FirstRangeAfter(Freed, Block);
  Result := (Index > 0) and (Block < Freed.Ranges[Index - 1].Finish);
end;

function Grow(var Freed: TFreedBlocks): Boolean;
var
  Capacity: LongWord;
  Grown: PFreedRange;
begin
  Capacity := Freed.Capacity * 2;
  if Capacity < InitialCapacity then
    Capacity := InitialCapacity;
  Grown := PFreedRange(AllocateKernelMemory(Capacity * SizeOf(TFreedRange)));
  if Grown = nil then
    Exit(False);
  if Freed.Count > 0 then
    CopyMemory(Grown, Freed.Ranges, Freed.Count * SizeOf(TFreedRange));
  FreeKernelMemory(Freed.Ranges);
  Freed.Ranges := Grown;
  Freed.Capacity := Capacity;
  Result := True;
end;

function AddFreedBlocks(var Freed: TFreedBlocks; First, Count: QWord): Boolean;
var
  Merged: TFreedRange;
  Start: LongWord;
  Stop: LongWord;
  Index: LongWord;
begin
  if Count = 0 then
    Exit(True);
  Merged.First := First;
  Merged.Finish := First + Count;
  { Start: the first range the new one touches or would go before. }
  Start := FirstRangeAfter(Freed, First);
  if (Start > 0) and (Freed.Ranges[Start - 1].Finish >= First) then
    Dec(Start);
  Stop := Start;
  while (Stop < Freed.Count) and (Freed.Ranges[Stop].First <= Merged.Finish) do
  begin
    if Freed.Ranges[Stop].First < Merged.First then
      Merged.First := Freed.Ranges[Stop].First;
    if Freed.Ranges[Stop].Finish > Merged.Finish then
      Merged.Finish := Freed.Ranges[Stop].Finish;
    Inc(Stop);
  end;
  if Stop = Start then
  begin
    { Touches none: inserted at Start. }
    if (Freed.Count = Freed.Capacity) and not Grow(Freed) then
      Exit(False);
    Index := Freed.Count;
    while Index > Start do
    begin
      Freed.Ranges[Index] := Freed.Ranges[Index - 1];
      Dec(Index);
    end;
    Freed.Ranges[Start] := Merged;
    Inc(Freed.Count);
    Exit(True);
  end;
  { Replaces the ranges [Start, Stop). }
  Freed.Ranges[Start] := Merged;
  if Stop > Start + 1 then
  begin
    Index := Start + 1;
    while Stop < Freed.Count do
    begin
      Freed.Ranges[Index] := Freed.Ranges[Stop];
      Inc(Index);
      Inc(Stop);
    end;
    Freed.Count := Index;
  end;
  Result := True;
end;

procedure ClearFreedBlocks(var Freed: TFreedBlocks);
begin
  Freed.Count := 0;
end;

procedure ReleaseFreedBlocks(var Freed: TFreedBlocks);
begin
  FreeKernelMemory(Freed.Ranges);
  Freed.Ranges := nil;
  Freed.Count := 0;
  Freed.Capacity := 0;
end;

end.
