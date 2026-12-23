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
  Mapping of device registers (memory mapped I/O) into kernel space.

  Device memory must not be cached, so it is mapped separately into the
  kernel dynamic region with caching disabled rather than being used
  through the (write-back cached) physical memory window.
}
unit Memory.DeviceMapping;

{$mode objfpc}

interface

uses
  Memory.Layout;

{ Maps SizeInBytes of device memory starting at PhysicalAddress, which
  need not be page aligned. Returns nil if address space ran out. }
function MapDeviceMemory(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;

{ The same, write-combining: for a framebuffer, whose writes are
  gathered into bursts. Through the physical memory window, or with the
  memory type the firmware gives the range (an MTRR makes a graphics
  card's memory uncached), a framebuffer is written a few hundred
  megabytes a second at best; write-combining lets the processor write
  it at the bus's speed. }
function MapDeviceMemoryWriteCombined(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;

{ The same, write-back cached (Linux's memremap MEMREMAP_WB): for RAM a
  device shares with its firmware rather than registers (the UCSI
  mailbox, which ACPI's _DSM fills). Never for real MMIO. }
function MapMemoryWriteBack(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;
{ Undoes MapDeviceMemory, MapDeviceMemoryWriteCombined and
  MapMemoryWriteBack. Pass the
  same size that was mapped. }
procedure UnmapDeviceMemory(Address: Pointer; SizeInBytes: QWord);

implementation

uses
  Abi.SystemCalls,
  Memory.VirtualRanges,
  Memory.Arch.PageTables,
  Io.ResourceLedger;

{ The physical pages belong to the device, so they are only unmapped,
  never freed. }
procedure UnmapPages(VirtualStart: QWord; PageCount: QWord);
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
    UnmapKernelPageRun(VirtualStart + PageIndex * PageSize, RunLength, PhysicalPages);
    PageIndex := PageIndex + RunLength;
  end;
end;

function MapDeviceRange(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord; Attributes: LongWord): Pointer;
var
  FirstPage: TPhysicalAddress;
  OffsetInPage: QWord;
  PageCount: QWord;
  VirtualStart: QWord;
  PageIndex: QWord;
begin
  if SizeInBytes = 0 then
    Exit(nil);

  FirstPage := RoundDownToPage(PhysicalAddress);
  OffsetInPage := PhysicalAddress - FirstPage;
  PageCount := PagesForBytes(OffsetInPage + SizeInBytes);

  VirtualStart := AllocateVirtualRange(PageCount);
  if VirtualStart = 0 then
    Exit(nil);

  PageIndex := 0;
  while PageIndex < PageCount do
  begin
    if not MapKernelPage(VirtualStart + PageIndex * PageSize, FirstPage + PageIndex * PageSize,
      Attributes) then
    begin
      UnmapPages(VirtualStart, PageIndex);
      FreeVirtualRange(VirtualStart, PageCount);
      Exit(nil);
    end;
    Inc(PageIndex);
  end;

  Result := Pointer(VirtualStart + OffsetInPage);
end;

{ The resource ledger's: the mapping is its taker's (the device whose
  driver maps it). }
function MapDeviceMemory(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;
begin
  Result := MapDeviceRange(PhysicalAddress, SizeInBytes, MappingWritable or MappingUncached);
  if Result <> nil then
    LedgerTake(DeviceLedgerDeviceMemory, PtrUInt(Result), SizeInBytes, nil);
end;

function MapDeviceMemoryWriteCombined(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;
begin
  Result := MapDeviceRange(PhysicalAddress, SizeInBytes, MappingWritable or MappingWriteCombining or MappingDevice);
  if Result <> nil then
    LedgerTake(DeviceLedgerDeviceMemory, PtrUInt(Result), SizeInBytes, nil);
end;

function MapMemoryWriteBack(PhysicalAddress: TPhysicalAddress; SizeInBytes: QWord): Pointer;
begin
  Result := MapDeviceRange(PhysicalAddress, SizeInBytes, MappingWritable);
  if Result <> nil then
    LedgerTake(DeviceLedgerDeviceMemory, PtrUInt(Result), SizeInBytes, nil);
end;

procedure UnmapDeviceMemory(Address: Pointer; SizeInBytes: QWord);
var
  VirtualStart: QWord;
  OffsetInPage: QWord;
  PageCount: QWord;
begin
  if (Address = nil) or (SizeInBytes = 0) then
    Exit;
  LedgerGive(DeviceLedgerDeviceMemory, PtrUInt(Address));

  VirtualStart := RoundDownToPage(QWord(Address));
  OffsetInPage := QWord(Address) - VirtualStart;
  PageCount := PagesForBytes(OffsetInPage + SizeInBytes);

  UnmapPages(VirtualStart, PageCount);
  FreeVirtualRange(VirtualStart, PageCount);
end;

end.
