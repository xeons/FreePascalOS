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
  Helpers for backing runs of kernel virtual pages with physical memory.
}
unit Memory.PageMapping;

{$mode objfpc}
{$pointermath on}

interface

uses
  Memory.PhysicalPages;

{ Maps PageCount freshly allocated, zeroed physical pages starting at
  StartAddress. On failure every page mapped so far is released again and
  False is returned. }
function MapNewPages(StartAddress: QWord; PageCount: QWord; Usage: TPageUsage;
  Attributes: LongWord): Boolean;

{ Unmaps PageCount pages starting at StartAddress and frees the physical
  pages behind them. Pages that are not mapped are skipped. }
procedure UnmapAndFreePages(StartAddress: QWord; PageCount: QWord);

{ Maps the PageCount pages whose physical addresses Pages holds at
  consecutive kernel addresses, write-back and writable (Linux's vmap):
  their start, or nil if there was no room. The pages stay the
  caller's. }
function MapPhysicalPageList(Pages: PQWord; PageCount: QWord): Pointer;
{ Undoes MapPhysicalPageList; the pages are not freed. }
procedure UnmapPhysicalPageList(Address: Pointer; PageCount: QWord);

implementation

uses
  Memory.Layout,
  Memory.VirtualRanges,
  Memory.Arch.PageTables;

function MapNewPages(StartAddress: QWord; PageCount: QWord; Usage: TPageUsage;
  Attributes: LongWord): Boolean;
var
  PageIndex: QWord;
  PhysicalAddress: QWord;
begin
  PageIndex := 0;
  while PageIndex < PageCount do
  begin
    PhysicalAddress := AllocateZeroedPhysicalPage(Usage);
    if PhysicalAddress = 0 then
    begin
      UnmapAndFreePages(StartAddress, PageIndex);
      Exit(False);
    end;

    if not MapKernelPage(StartAddress + PageIndex * PageSize, PhysicalAddress, Attributes) then
    begin
      FreePhysicalPage(PhysicalAddress);
      UnmapAndFreePages(StartAddress, PageIndex);
      Exit(False);
    end;

    Inc(PageIndex);
  end;
  Result := True;
end;

procedure UnmapAndFreePages(StartAddress: QWord; PageCount: QWord);
var
  PageIndex: QWord;
  RunLength: LongWord;
  RunIndex: Integer;
  PhysicalPages: TPhysicalPageRun;
begin
  PageIndex := 0;
  while PageIndex < PageCount do
  begin
    RunLength := MaximumPagesPerRun;
    if PageCount - PageIndex < RunLength then
      RunLength := LongWord(PageCount - PageIndex);
    UnmapKernelPageRun(StartAddress + PageIndex * PageSize, RunLength, PhysicalPages);
    for RunIndex := 0 to RunLength - 1 do
      if PhysicalPages[RunIndex] <> 0 then
        FreePhysicalPage(PhysicalPages[RunIndex]);
    PageIndex := PageIndex + RunLength;
  end;
end;

procedure UnmapPageListRun(StartAddress: QWord; PageCount: QWord);
var
  PageIndex: QWord;
  RunLength: LongWord;
  PhysicalPages: TPhysicalPageRun;
begin
  PageIndex := 0;
  while PageIndex < PageCount do
  begin
    RunLength := MaximumPagesPerRun;
    if PageCount - PageIndex < RunLength then
      RunLength := LongWord(PageCount - PageIndex);
    UnmapKernelPageRun(StartAddress + PageIndex * PageSize, RunLength, PhysicalPages);
    PageIndex := PageIndex + RunLength;
  end;
end;

function MapPhysicalPageList(Pages: PQWord; PageCount: QWord): Pointer;
var
  VirtualStart, PageIndex: QWord;
begin
  Result := nil;
  if PageCount = 0 then
    Exit;
  VirtualStart := AllocateVirtualRange(PageCount);
  if VirtualStart = 0 then
    Exit;
  PageIndex := 0;
  while PageIndex < PageCount do
  begin
    if not MapKernelPage(VirtualStart + PageIndex * PageSize, Pages[PageIndex], MappingWritable) then
    begin
      UnmapPageListRun(VirtualStart, PageIndex);
      FreeVirtualRange(VirtualStart, PageCount);
      Exit;
    end;
    Inc(PageIndex);
  end;
  Result := Pointer(VirtualStart);
end;

procedure UnmapPhysicalPageList(Address: Pointer; PageCount: QWord);
begin
  if (Address = nil) or (PageCount = 0) then
    Exit;
  UnmapPageListRun(QWord(Address), PageCount);
  FreeVirtualRange(QWord(Address), PageCount);
end;

end.
