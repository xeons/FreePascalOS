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
  Physical memory allocation for the loader, built on firmware services.

  While boot services are active the firmware identity maps memory, so a
  physical address returned here can be used directly as a pointer.

  The firmware only ever sees the standard EfiLoaderData type, as from
  Linux's EFI stub and the BSD loaders: some AMI firmware (the Asus
  E210MA's) hangs in ExitBootServices once memory carries one of the
  types reserved for OS loaders (0x80000000 and up). What a block holds
  (the kernel image, boot data, page tables, the RAM disk) is kept here
  instead, in the loader's ranges, and put into the kernel's memory map
  by Loader.MemoryMap.
}
unit Loader.Memory;

{$mode objfpc}

interface

uses
  Uefi.Base;

const
  LoaderPageSize = 4096;

{ Allocates zeroed, page aligned physical memory tagged with MemoryType.
  Returns zero when the firmware cannot satisfy the request. }
function AllocateLoaderPages(PageCount: QWord; MemoryType: LongWord): TEfiPhysicalAddress;

{ Allocates temporary memory that the kernel may reuse after boot. }
function AllocateTemporaryBuffer(ByteCount: QWord): Pointer;
procedure FreeTemporaryBuffer(Buffer: Pointer);

{ Gives back pages from AllocateLoaderPages. }
procedure FreeLoaderPages(PhysicalAddress: TEfiPhysicalAddress; PageCount: QWord);

function PagesNeededFor(ByteCount: QWord): QWord;

type
  { A block of the loader's own memory and what it holds (one of the
    LoaderMemoryType values). }
  TLoaderRange = record
    PhysicalStart: QWord;
    PageCount: QWord;
    MemoryType: LongWord;
  end;
  PLoaderRange = ^TLoaderRange;

function LoaderRangeCount: LongWord;
function LoaderRangeAt(Index: LongWord): PLoaderRange;

implementation

uses
  Runtime.Memory,
  Loader.Firmware;

function PagesNeededFor(ByteCount: QWord): QWord;
begin
  Result := (ByteCount + LoaderPageSize - 1) div LoaderPageSize;
end;

const
  { Neighbouring blocks of one kind share a range, so this is far more
    than a boot needs (the page tables come one page at a time, mostly
    next to each other). }
  MaximumLoaderRanges = 256;

var
  LoaderRanges: array[0..MaximumLoaderRanges - 1] of TLoaderRange;
  LoaderRangesUsed: LongWord = 0;

function LoaderRangeCount: LongWord;
begin
  Result := LoaderRangesUsed;
end;

function LoaderRangeAt(Index: LongWord): PLoaderRange;
begin
  Result := @LoaderRanges[Index];
end;

function IsLoaderMemoryType(MemoryType: LongWord): Boolean;
begin
  Result := MemoryType >= LongWord($80000000);
end;

{ Adds a block to the ranges, joined to a neighbour of the same kind
  when it touches one. False when there is no room. }
function NoteLoaderRange(PhysicalStart, PageCount: QWord; MemoryType: LongWord): Boolean;
var
  Index: LongWord;
  Range: PLoaderRange;
  RangeEnd: QWord;
begin
  Index := 0;
  while Index < LoaderRangesUsed do
  begin
    Range := @LoaderRanges[Index];
    Inc(Index);
    if Range^.MemoryType <> MemoryType then
      Continue;
    RangeEnd := Range^.PhysicalStart + Range^.PageCount * LoaderPageSize;
    if RangeEnd = PhysicalStart then
    begin
      Range^.PageCount := Range^.PageCount + PageCount;
      Exit(True);
    end;
    if PhysicalStart + PageCount * LoaderPageSize = Range^.PhysicalStart then
    begin
      Range^.PhysicalStart := PhysicalStart;
      Range^.PageCount := Range^.PageCount + PageCount;
      Exit(True);
    end;
  end;
  if LoaderRangesUsed >= MaximumLoaderRanges then
    Exit(False);
  Range := @LoaderRanges[LoaderRangesUsed];
  Range^.PhysicalStart := PhysicalStart;
  Range^.PageCount := PageCount;
  Range^.MemoryType := MemoryType;
  Inc(LoaderRangesUsed);
  Result := True;
end;

{ Takes freed pages out of the ranges: a range loses its start, its
  end or its middle (then it becomes two). }
procedure ForgetLoaderRange(PhysicalStart, PageCount: QWord);
var
  Index: LongWord;
  Range: PLoaderRange;
  RangeEnd: QWord;
  FreedEnd: QWord;
begin
  FreedEnd := PhysicalStart + PageCount * LoaderPageSize;
  Index := 0;
  while Index < LoaderRangesUsed do
  begin
    Range := @LoaderRanges[Index];
    RangeEnd := Range^.PhysicalStart + Range^.PageCount * LoaderPageSize;
    if (PhysicalStart >= Range^.PhysicalStart) and (FreedEnd <= RangeEnd) then
    begin
      if (PhysicalStart = Range^.PhysicalStart) and (FreedEnd = RangeEnd) then
      begin
        Dec(LoaderRangesUsed);
        LoaderRanges[Index] := LoaderRanges[LoaderRangesUsed];
      end
      else if PhysicalStart = Range^.PhysicalStart then
      begin
        Range^.PhysicalStart := FreedEnd;
        Range^.PageCount := (RangeEnd - FreedEnd) div LoaderPageSize;
      end
      else
      begin
        Range^.PageCount := (PhysicalStart - Range^.PhysicalStart) div LoaderPageSize;
        if (FreedEnd < RangeEnd) and (LoaderRangesUsed < MaximumLoaderRanges) then
        begin
          LoaderRanges[LoaderRangesUsed].PhysicalStart := FreedEnd;
          LoaderRanges[LoaderRangesUsed].PageCount := (RangeEnd - FreedEnd) div LoaderPageSize;
          LoaderRanges[LoaderRangesUsed].MemoryType := Range^.MemoryType;
          Inc(LoaderRangesUsed);
        end;
      end;
      Exit;
    end;
    Inc(Index);
  end;
end;

function AllocateLoaderPages(PageCount: QWord; MemoryType: LongWord): TEfiPhysicalAddress;
var
  Status: TEfiStatus;
  PhysicalAddress: TEfiPhysicalAddress;
  FirmwareType: LongWord;
begin
  PhysicalAddress := 0;
  FirmwareType := MemoryType;
  if IsLoaderMemoryType(MemoryType) then
    FirmwareType := EfiLoaderData;
  Status := FirmwareBootServices^.AllocatePages(EfiAllocateAnyPages, FirmwareType,
    PageCount, @PhysicalAddress);
  if EfiIsError(Status) then
    Exit(0);
  if IsLoaderMemoryType(MemoryType) and not NoteLoaderRange(PhysicalAddress, PageCount, MemoryType) then
  begin
    FirmwareBootServices^.FreePages(PhysicalAddress, PageCount);
    Exit(0);
  end;

  ZeroMemory(Pointer(PhysicalAddress), PageCount * LoaderPageSize);
  Result := PhysicalAddress;
end;

function AllocateTemporaryBuffer(ByteCount: QWord): Pointer;
var
  Status: TEfiStatus;
  Buffer: Pointer;
begin
  Buffer := nil;
  Status := FirmwareBootServices^.AllocatePool(EfiLoaderData, ByteCount, @Buffer);
  if EfiIsError(Status) then
    Exit(nil);
  Result := Buffer;
end;

procedure FreeLoaderPages(PhysicalAddress: TEfiPhysicalAddress; PageCount: QWord);
begin
  ForgetLoaderRange(PhysicalAddress, PageCount);
  FirmwareBootServices^.FreePages(PhysicalAddress, PageCount);
end;

procedure FreeTemporaryBuffer(Buffer: Pointer);
begin
  if Buffer <> nil then
    FirmwareBootServices^.FreePool(Buffer);
end;

end.
