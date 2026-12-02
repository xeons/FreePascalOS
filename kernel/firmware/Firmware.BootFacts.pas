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
  What the boot information said about the machine, kept for the
  hardware report (CallReadHardwareData) after the boot data pages have
  gone back to the allocator (Memory.BootDataReclaim): the firmware's
  memory map, the framebuffer its graphics output left (with the
  display's EDID) and where its SMBIOS tables are.
}
unit Firmware.BootFacts;

{$mode objfpc}

interface

uses
  Boot.Information;

{ Copies what is kept; called once, before the boot data is given back. }
procedure KeepBootFacts(const BootInformation: TBootInformation);

function KeptMemoryRegionCount: LongInt;
{ Region Index (from 0) of the firmware's memory map; False past the end. }
function KeptMemoryRegion(Index: LongInt; out Region: TMemoryRegion): Boolean;
{ Whether [PhysicalStart, PhysicalStart + Length) lies inside one region
  of kind Kind. }
function RangeIsInMemoryRegionOfKind(PhysicalStart, Length: QWord; Kind: LongWord): Boolean;

{ Whether [PhysicalStart, PhysicalStart + Length) touches any region of
  the memory map (RAM, firmware memory, the firmware's flash): device
  registers lie outside all of them. }
function RangeTouchesMemoryMap(PhysicalStart, Length: QWord): Boolean;

{ The framebuffer as the firmware left it (all zero if there was none). }
function KeptFirmwareFramebuffer: TFramebufferInformation;

{ The physical address of the SMBIOS entry point, or 0. }
function KeptSmbiosEntryPoint: QWord;

implementation

uses
  Runtime.Memory;

const
  PageBytes = 4096;

var
  MemoryRegions: array[0..MaximumMemoryRegions - 1] of TMemoryRegion;
  MemoryRegionCount: LongInt;
  FirmwareFramebuffer: TFramebufferInformation;
  SmbiosEntryPoint: QWord;

procedure KeepBootFacts(const BootInformation: TBootInformation);
begin
  MemoryRegionCount := BootInformation.MemoryRegionCount;
  if MemoryRegionCount > MaximumMemoryRegions then
    MemoryRegionCount := MaximumMemoryRegions;
  CopyMemory(@MemoryRegions[0], @BootInformation.MemoryRegions[0], MemoryRegionCount * SizeOf(TMemoryRegion));
  FirmwareFramebuffer := BootInformation.Framebuffer;
  SmbiosEntryPoint := BootInformation.SmbiosEntryPoint;
end;

function KeptMemoryRegionCount: LongInt;
begin
  Result := MemoryRegionCount;
end;

function KeptMemoryRegion(Index: LongInt; out Region: TMemoryRegion): Boolean;
begin
  Result := (Index >= 0) and (Index < MemoryRegionCount);
  if Result then
    Region := MemoryRegions[Index];
end;

function RangeIsInMemoryRegionOfKind(PhysicalStart, Length: QWord; Kind: LongWord): Boolean;
var
  Index: LongInt;
  RegionEnd: QWord;
begin
  Result := False;
  if PhysicalStart + Length < PhysicalStart then
    Exit;
  for Index := 0 to MemoryRegionCount - 1 do
  begin
    if MemoryRegions[Index].Kind <> Kind then
      Continue;
    RegionEnd := MemoryRegions[Index].PhysicalStart + MemoryRegions[Index].PageCount * PageBytes;
    if (PhysicalStart >= MemoryRegions[Index].PhysicalStart) and (PhysicalStart + Length <= RegionEnd) then
      Exit(True);
  end;
end;

function RangeTouchesMemoryMap(PhysicalStart, Length: QWord): Boolean;
var
  Index: LongInt;
  RegionEnd: QWord;
begin
  Result := True;
  if PhysicalStart + Length < PhysicalStart then
    Exit;
  for Index := 0 to MemoryRegionCount - 1 do
  begin
    RegionEnd := MemoryRegions[Index].PhysicalStart + MemoryRegions[Index].PageCount * PageBytes;
    if (PhysicalStart < RegionEnd) and (MemoryRegions[Index].PhysicalStart < PhysicalStart + Length) then
      Exit(True);
  end;
  Result := False;
end;

function KeptFirmwareFramebuffer: TFramebufferInformation;
begin
  Result := FirmwareFramebuffer;
end;

function KeptSmbiosEntryPoint: QWord;
begin
  Result := SmbiosEntryPoint;
end;

end.
