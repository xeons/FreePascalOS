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
  Device addresses (IOVAs) of one translation domain: which pages of
  the domain's address space are given out, and finding free runs.

  The space is a sorted list of taken page runs, each either allocated
  (a mapping's) or reserved (never handed out: the interrupt message
  window, PCI host bridge windows a device's DMA would never reach the
  IOMMU through, reserved regions the firmware maps one to one, page
  0). Runs are found top-down below a limit, as Linux's allocator does
  (drivers/iommu/iova.c, behaviour only): the highest free run that
  fits, so 32-bit devices and the low addresses peer-to-peer windows
  sit in stay free longest. A run can be aligned (a multiple of a
  power of two pages) and kept inside a boundary (never crossing a
  multiple of another power of two), which is how a device's own
  limits (xHCI's 64 KiB lines) and size-aligned allocations (a run of
  N pages aligned to N rounded up to a power of two, which keeps
  page-selective invalidations small) are met.

  The list grows by a routine the owner supplies (the kernel's takes
  pages from the physical allocator, usable under a spin lock; the
  host test's uses the heap). Nothing here locks: the domain's lock
  covers it.

  Plain Pascal (host test tools/IommuLogicTest).
}
unit Io.IovaAllocator;

{$mode objfpc}
{$pointermath on}

interface

type
  TIovaRun = record
    FirstPage: QWord;
    LastPage: QWord;
    Reserved: Boolean;
  end;
  PIovaRun = ^TIovaRun;

  { Storage for at least NewCapacity runs, the Count runs at Old copied
    to its start (Old freed; nil for the first one); nil if out of
    memory. }
  TIovaGrowRoutine = function(Old: PIovaRun; Count, OldCapacity, NewCapacity: LongInt): PIovaRun;
  TIovaReleaseRoutine = procedure(Runs: PIovaRun; Capacity: LongInt);

  TIovaSpace = record
    Runs: PIovaRun;
    Count: LongInt;
    Capacity: LongInt;
    { Pages [LowestPage, HighestPage] may be given out. }
    LowestPage: QWord;
    HighestPage: QWord;
    Grow: TIovaGrowRoutine;
    Release: TIovaReleaseRoutine;
    AllocatedPages: QWord;
    AllocationCount: QWord;
    Failures: QWord;
  end;

procedure InitializeIovaSpace(out Space: TIovaSpace; LowestPage, HighestPage: QWord; Grow: TIovaGrowRoutine;
  Release: TIovaReleaseRoutine);
procedure ReleaseIovaSpace(var Space: TIovaSpace);
{ Pages [FirstPage, LastPage] are never given out (joined with any
  reservation they touch). False if they overlap an allocation or the
  list cannot grow. }
function ReserveIovaPages(var Space: TIovaSpace; FirstPage, LastPage: QWord): Boolean;
{ The highest free run of PageCount pages at or below LimitPage whose
  first page is a multiple of AlignmentPages (a power of two; 0 or 1:
  any) and that does not cross a multiple of BoundaryPages (a power of
  two; 0: none). False if there is none. }
function AllocateIovaPages(var Space: TIovaSpace; PageCount, AlignmentPages, BoundaryPages, LimitPage: QWord;
  out FirstPage: QWord): Boolean;
{ Gives back the allocation that starts at FirstPage and is PageCount
  pages long; False (and nothing changed) if there is no such
  allocation. }
function FreeIovaPages(var Space: TIovaSpace; FirstPage, PageCount: QWord): Boolean;
{ Whether Page is inside an allocation (not a reservation). }
function IovaPageIsAllocated(constref Space: TIovaSpace; Page: QWord): Boolean;
{ The smallest power of two at least PageCount (size alignment). }
function IovaSizeAlignment(PageCount: QWord): QWord;

implementation

uses
  Runtime.Memory;

procedure InitializeIovaSpace(out Space: TIovaSpace; LowestPage, HighestPage: QWord; Grow: TIovaGrowRoutine;
  Release: TIovaReleaseRoutine);
begin
  ZeroMemory(@Space, SizeOf(Space));
  Space.LowestPage := LowestPage;
  Space.HighestPage := HighestPage;
  Space.Grow := Grow;
  Space.Release := Release;
end;

procedure ReleaseIovaSpace(var Space: TIovaSpace);
begin
  if (Space.Runs <> nil) and Assigned(Space.Release) then
    Space.Release(Space.Runs, Space.Capacity);
  Space.Runs := nil;
  Space.Count := 0;
  Space.Capacity := 0;
  Space.AllocatedPages := 0;
end;

function IovaSizeAlignment(PageCount: QWord): QWord;
begin
  Result := 1;
  while (Result < PageCount) and (Result < (QWord(1) shl 62)) do
    Result := Result shl 1;
end;

function EnsureRoom(var Space: TIovaSpace): Boolean;
var
  NewCapacity: LongInt;
  NewRuns: PIovaRun;
begin
  if Space.Count < Space.Capacity then
    Exit(True);
  if Space.Capacity = 0 then
    NewCapacity := 64
  else
    NewCapacity := Space.Capacity * 2;
  if not Assigned(Space.Grow) then
    Exit(False);
  NewRuns := Space.Grow(Space.Runs, Space.Count, Space.Capacity, NewCapacity);
  if NewRuns = nil then
    Exit(False);
  Space.Runs := NewRuns;
  Space.Capacity := NewCapacity;
  Result := True;
end;

{ The index of the first run whose first page is above Page (Count if
  none). }
function FirstRunAbove(constref Space: TIovaSpace; Page: QWord): LongInt;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := Space.Count;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if Space.Runs[Middle].FirstPage <= Page then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

procedure InsertRun(var Space: TIovaSpace; Index: LongInt; FirstPage, LastPage: QWord; Reserved: Boolean);
begin
  if Index < Space.Count then
    MoveMemory(@Space.Runs[Index + 1], @Space.Runs[Index], (Space.Count - Index) * SizeOf(TIovaRun));
  Space.Runs[Index].FirstPage := FirstPage;
  Space.Runs[Index].LastPage := LastPage;
  Space.Runs[Index].Reserved := Reserved;
  Inc(Space.Count);
end;

procedure RemoveRun(var Space: TIovaSpace; Index: LongInt);
begin
  if Index < Space.Count - 1 then
    MoveMemory(@Space.Runs[Index], @Space.Runs[Index + 1], (Space.Count - Index - 1) * SizeOf(TIovaRun));
  Dec(Space.Count);
end;

function ReserveIovaPages(var Space: TIovaSpace; FirstPage, LastPage: QWord): Boolean;
var
  Index: LongInt;
  Low: QWord;
  High: QWord;
begin
  Result := False;
  if LastPage < FirstPage then
    Exit;
  Low := FirstPage;
  High := LastPage;
  { Reservations it touches are joined into it; allocations refuse. }
  Index := FirstRunAbove(Space, High);
  while Index > 0 do
  begin
    if Space.Runs[Index - 1].LastPage < Low then
    begin
      if (Low = 0) or (Space.Runs[Index - 1].LastPage < Low - 1) or not Space.Runs[Index - 1].Reserved then
        Break;
    end;
    if not Space.Runs[Index - 1].Reserved then
      Exit;
    if Space.Runs[Index - 1].FirstPage < Low then
      Low := Space.Runs[Index - 1].FirstPage;
    if Space.Runs[Index - 1].LastPage > High then
      High := Space.Runs[Index - 1].LastPage;
    RemoveRun(Space, Index - 1);
    Dec(Index);
  end;
  { A reservation that starts right after it. }
  if (Index < Space.Count) and Space.Runs[Index].Reserved and (Space.Runs[Index].FirstPage - 1 = High) then
  begin
    High := Space.Runs[Index].LastPage;
    RemoveRun(Space, Index);
  end;
  if not EnsureRoom(Space) then
    Exit;
  InsertRun(Space, Index, Low, High, True);
  Result := True;
end;

{ The highest start in [GapLow, GapHigh] for PageCount pages meeting
  the alignment and boundary; False if none fits. }
function PlaceInGap(GapLow, GapHigh, PageCount, AlignmentPages, BoundaryPages: QWord; out Start: QWord): Boolean;
var
  Last: QWord;
  BoundaryStart: QWord;
begin
  Result := False;
  Start := 0;
  if (GapHigh < GapLow) or (GapHigh - GapLow + 1 < PageCount) then
    Exit;
  Start := GapHigh - PageCount + 1;
  if AlignmentPages > 1 then
    Start := Start and not (AlignmentPages - 1);
  if Start < GapLow then
    Exit;
  if BoundaryPages > 0 then
  begin
    if PageCount > BoundaryPages then
      Exit;
    Last := Start + PageCount - 1;
    if (Start div BoundaryPages) <> (Last div BoundaryPages) then
    begin
      { Moved down to end just below the boundary it crossed. }
      BoundaryStart := Last and not (BoundaryPages - 1);
      if BoundaryStart < PageCount then
        Exit;
      Start := BoundaryStart - PageCount;
      if AlignmentPages > 1 then
        Start := Start and not (AlignmentPages - 1);
      if Start < GapLow then
        Exit;
    end;
  end;
  Result := True;
end;

function AllocateIovaPages(var Space: TIovaSpace; PageCount, AlignmentPages, BoundaryPages, LimitPage: QWord;
  out FirstPage: QWord): Boolean;
var
  Index: LongInt;
  GapHigh: QWord;
  GapLow: QWord;
  Top: QWord;
  Start: QWord;
begin
  Result := False;
  FirstPage := 0;
  if (PageCount = 0) or ((AlignmentPages > 1) and ((AlignmentPages and (AlignmentPages - 1)) <> 0)) or
     ((BoundaryPages > 1) and ((BoundaryPages and (BoundaryPages - 1)) <> 0)) then
    Exit;
  Top := Space.HighestPage;
  if LimitPage < Top then
    Top := LimitPage;
  if Top < Space.LowestPage then
  begin
    Inc(Space.Failures);
    Exit;
  end;
  if not EnsureRoom(Space) then
  begin
    Inc(Space.Failures);
    Exit;
  end;
  { Gaps from the top down: above run Index - 1 and below run Index. }
  Index := FirstRunAbove(Space, Top);
  GapHigh := Top;
  repeat
    if Index > 0 then
    begin
      if Space.Runs[Index - 1].LastPage >= GapHigh then
      begin
        { The run covers the top of this gap: the next gap is below it. }
        if Space.Runs[Index - 1].FirstPage <= Space.LowestPage then
          Break;
        GapHigh := Space.Runs[Index - 1].FirstPage - 1;
        Dec(Index);
        Continue;
      end;
      GapLow := Space.Runs[Index - 1].LastPage + 1;
    end
    else
      GapLow := Space.LowestPage;
    if GapLow < Space.LowestPage then
      GapLow := Space.LowestPage;
    if PlaceInGap(GapLow, GapHigh, PageCount, AlignmentPages, BoundaryPages, Start) then
    begin
      InsertRun(Space, Index, Start, Start + PageCount - 1, False);
      Space.AllocatedPages := Space.AllocatedPages + PageCount;
      Inc(Space.AllocationCount);
      FirstPage := Start;
      Exit(True);
    end;
    if Index = 0 then
      Break;
    if Space.Runs[Index - 1].FirstPage <= Space.LowestPage then
      Break;
    GapHigh := Space.Runs[Index - 1].FirstPage - 1;
    Dec(Index);
  until False;
  Inc(Space.Failures);
end;

function FreeIovaPages(var Space: TIovaSpace; FirstPage, PageCount: QWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if PageCount = 0 then
    Exit;
  Index := FirstRunAbove(Space, FirstPage) - 1;
  if (Index < 0) or (Space.Runs[Index].FirstPage <> FirstPage) or Space.Runs[Index].Reserved or
     (Space.Runs[Index].LastPage - Space.Runs[Index].FirstPage + 1 <> PageCount) then
    Exit;
  RemoveRun(Space, Index);
  Space.AllocatedPages := Space.AllocatedPages - PageCount;
  Result := True;
end;

function IovaPageIsAllocated(constref Space: TIovaSpace; Page: QWord): Boolean;
var
  Index: LongInt;
begin
  Index := FirstRunAbove(Space, Page) - 1;
  Result := (Index >= 0) and (Page <= Space.Runs[Index].LastPage) and not Space.Runs[Index].Reserved;
end;

end.
