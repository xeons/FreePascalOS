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
  Where a module's sections go in its block of the module area
  (docs/architecture/module-loader.md, "Layout"), as Linux's
  layout_sections does it (kernel/module/main.c): the sections the file
  allocates (SHF_ALLOC) in three regions, each starting on a page of
  its own so that each can be mapped with its own permissions:

    code            executable sections, then the architecture's
                    branch veneers                      read, execute
    read-only data  the other sections that are not written, then the
                    architecture's address table (GOT)  read only
    data            written sections, those with bytes first, then
                    those without (.bss)                read, write

  Within a region the sections keep the file's order, each at its own
  alignment. The file's other sections (symbols, strings, relocations,
  the manifest and the signature) are read in place and never copied.

  Plain Pascal: make module-loader-host-test runs it.
}
unit Modules.Layout;

{$mode objfpc}
{$pointermath on}

interface

uses
  Modules.ElfImage;

const
  ModuleLayoutPageSize = 4096;
  { A section the module does not keep in memory. }
  ModuleSectionNotPlaced = QWord($FFFFFFFFFFFFFFFF);
  ModuleVeneerSize = 16;
  ModuleAddressSlotSize = 8;

type
  TModuleRegion = (ModuleRegionCode, ModuleRegionReadOnly, ModuleRegionData);

  TModuleLayout = record
    { Page aligned offsets of the regions from the block's start, and
      their sizes rounded up to whole pages (a region may be empty). }
    RegionOffset: array[TModuleRegion] of QWord;
    RegionSize: array[TModuleRegion] of QWord;
    TotalSize: QWord;
    { The architecture's extras: veneers at the end of the code, the
      address table at the end of the read-only data. }
    VeneerOffset: QWord;
    VeneerCount: LongWord;
    AddressTableOffset: QWord;
    AddressTableCount: LongWord;
  end;

{ Places Image's allocated sections: SectionOffsets (SectionCount
  entries, the caller's) receives each section's offset from the block's
  start, or ModuleSectionNotPlaced. False if a section's alignment is
  more than a page, a section is both writable and executable, or the
  sizes make the block too large. }
function LayOutModule(constref Image: TModuleImage; SectionOffsets: PQWord; VeneerCount,
  AddressTableCount: LongWord; out Layout: TModuleLayout): Boolean;
{ The region a placed section is in. }
function SectionRegion(constref Section: TElfSectionHeader): TModuleRegion;
function SectionIsPlaced(constref Section: TElfSectionHeader): Boolean;

implementation

uses
  Runtime.Memory;

const
  { No module is larger than this (the whole module area is 1 GiB). }
  MaximumModuleBytes = QWord(256) * 1024 * 1024;

function AlignUp(Value, Alignment: QWord): QWord;
begin
  if Alignment <= 1 then
    Exit(Value);
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

function SectionIsPlaced(constref Section: TElfSectionHeader): Boolean;
begin
  Result := ((Section.Flags and ElfSectionFlagAllocate) <> 0) and
    ((Section.SectionType = ElfSectionProgramBits) or (Section.SectionType = ElfSectionNoBits));
end;

function SectionRegion(constref Section: TElfSectionHeader): TModuleRegion;
begin
  if (Section.Flags and ElfSectionFlagExecute) <> 0 then
    Result := ModuleRegionCode
  else if (Section.Flags and ElfSectionFlagWrite) <> 0 then
    Result := ModuleRegionData
  else
    Result := ModuleRegionReadOnly;
end;

{ Places the sections of Region (for data: with bytes when WithBytes,
  else those without) after Cursor. }
function PlaceSections(constref Image: TModuleImage; SectionOffsets: PQWord; Region: TModuleRegion;
  WithBytes: Boolean; var Cursor: QWord): Boolean;
var
  Index: LongInt;
  Section: PElfSectionHeader;
begin
  Result := False;
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := ModuleSection(Image, LongWord(Index));
    if not SectionIsPlaced(Section^) or (SectionRegion(Section^) <> Region) then
      Continue;
    if (Region = ModuleRegionData) and ((Section^.SectionType <> ElfSectionNoBits) <> WithBytes) then
      Continue;
    if Section^.Alignment > ModuleLayoutPageSize then
      Exit;
    { Linux's module_enforce_rwx_sections: a section both written and
      executed has no region (no page is both). }
    if ((Section^.Flags and ElfSectionFlagWrite) <> 0) and ((Section^.Flags and ElfSectionFlagExecute) <> 0) then
      Exit;
    if Section^.Size > MaximumModuleBytes then
      Exit;
    Cursor := AlignUp(Cursor, Section^.Alignment);
    SectionOffsets[Index] := Cursor;
    Cursor := Cursor + Section^.Size;
    if Cursor > MaximumModuleBytes then
      Exit;
  end;
  Result := True;
end;

function LayOutModule(constref Image: TModuleImage; SectionOffsets: PQWord; VeneerCount,
  AddressTableCount: LongWord; out Layout: TModuleLayout): Boolean;
var
  Index: LongInt;
  Cursor: QWord;
  Start: QWord;
begin
  Result := False;
  ZeroMemory(@Layout, SizeOf(Layout));
  for Index := 0 to LongInt(Image.SectionCount) - 1 do
    SectionOffsets[Index] := ModuleSectionNotPlaced;

  Cursor := 0;
  Layout.RegionOffset[ModuleRegionCode] := 0;
  if not PlaceSections(Image, SectionOffsets, ModuleRegionCode, True, Cursor) then
    Exit;
  if VeneerCount > 0 then
  begin
    Cursor := AlignUp(Cursor, ModuleVeneerSize);
    Layout.VeneerOffset := Cursor;
    Layout.VeneerCount := VeneerCount;
    Cursor := Cursor + QWord(VeneerCount) * ModuleVeneerSize;
  end;
  Layout.RegionSize[ModuleRegionCode] := AlignUp(Cursor, ModuleLayoutPageSize);

  Start := Layout.RegionSize[ModuleRegionCode];
  Cursor := Start;
  Layout.RegionOffset[ModuleRegionReadOnly] := Start;
  if not PlaceSections(Image, SectionOffsets, ModuleRegionReadOnly, True, Cursor) then
    Exit;
  if AddressTableCount > 0 then
  begin
    Cursor := AlignUp(Cursor, ModuleAddressSlotSize);
    Layout.AddressTableOffset := Cursor;
    Layout.AddressTableCount := AddressTableCount;
    Cursor := Cursor + QWord(AddressTableCount) * ModuleAddressSlotSize;
  end;
  Layout.RegionSize[ModuleRegionReadOnly] := AlignUp(Cursor, ModuleLayoutPageSize) - Start;

  Start := Start + Layout.RegionSize[ModuleRegionReadOnly];
  Cursor := Start;
  Layout.RegionOffset[ModuleRegionData] := Start;
  if not PlaceSections(Image, SectionOffsets, ModuleRegionData, True, Cursor) then
    Exit;
  if not PlaceSections(Image, SectionOffsets, ModuleRegionData, False, Cursor) then
    Exit;
  Layout.RegionSize[ModuleRegionData] := AlignUp(Cursor, ModuleLayoutPageSize) - Start;
  Layout.TotalSize := Start + Layout.RegionSize[ModuleRegionData];
  Result := Layout.TotalSize <= MaximumModuleBytes;
end;

end.
