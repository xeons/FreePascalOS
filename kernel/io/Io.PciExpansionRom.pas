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
  Reading a PCI function's expansion ROM (a graphics card's video BIOS)
  for the hardware report.

  Only a ROM the firmware gave an address is read, on a function whose
  memory decoding is on: the ROM BAR's enable bit is set for the copy
  and the BAR written back as it was afterwards, as Linux does for its
  sysfs "rom" file. A ROM without an address is left alone (giving it
  one would mean finding room in the bridges' windows). Firmware that
  sized a ROM BAR without assigning it often leaves the sizing pattern
  there (FFFC0000h for 256 KiB: the system firmware's flash), so an
  address that is the BAR's own size mask, or that touches anything the
  memory map describes, counts as none: decoding the ROM there would
  shadow the firmware or RAM. On UEFI
  machines AMD's video BIOS is also in the ACPI VFCT table, and Intel's
  integrated graphics have no ROM BAR at all (their video BIOS tables
  are in the OpRegion, Io.GraphicsOpRegion).

  The ROM is read 32 bits at a time (some devices answer nothing else)
  through an uncached mapping. Callers serialize (the hardware data
  calls hold one lock).
}
unit Io.PciExpansionRom;

{$mode objfpc}
{$pointermath on}

interface

{ Copies Count bytes of function DeviceIndex's ROM from Offset into
  Buffer (kernel memory), as far as the ROM goes. Returns the ROM's size
  (what its BAR decodes), or minus ErrorNotFound when the function has
  no readable ROM, or minus ErrorOutOfMemory. }
function ReadPciExpansionRom(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Memory.DeviceMapping,
  Firmware.BootFacts,
  Io.Pci,
  Io.PciSizes;

const
  HeaderTypeMask = $7F;
  HeaderTypeNormal = 0;
  RomBarOffset = $30;
  RomAddressMask = $FFFFF800;
  RomEnable = $1;
  { No video BIOS is larger; a BAR that claims more is not trusted. }
  MaximumRomBytes = 16 * 1024 * 1024;
  RomSignature = $AA55;

procedure CopyAligned(Source: PLongWord; Offset: QWord; Destination: PByte; Count: QWord);
var
  Word32: LongWord;
  Index: QWord;
begin
  Index := 0;
  while Index < Count do
  begin
    Word32 := Source[(Offset + Index) div 4];
    Destination[Index] := Byte(Word32 shr (((Offset + Index) mod 4) * 8));
    Inc(Index);
  end;
end;

function ReadPciExpansionRom(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
var
  Device: PPciDevice;
  RomSize: QWord;
  OriginalBar: LongWord;
  Physical: QWord;
  Mapping: PLongWord;
begin
  Copied := 0;
  Result := -Int64(ErrorNotFound);
  if (DeviceIndex < 0) or (DeviceIndex >= PciDeviceCount) then
    Exit;
  Device := PciDeviceAt(DeviceIndex);
  RomSize := RecordedPciRomSize(DeviceIndex);
  if (RomSize = 0) or (RomSize > MaximumRomBytes) or ((Device^.HeaderType and HeaderTypeMask) <> HeaderTypeNormal) then
    Exit;
  OriginalBar := PciRead32(Device, RomBarOffset);
  if ((OriginalBar and RomAddressMask) = 0) or
     ((OriginalBar and RomAddressMask) = (LongWord(not (RomSize - 1)) and RomAddressMask)) or
     ((PciRead16(Device, PciConfigurationCommand) and PciCommandMemorySpace) = 0) then
    Exit;
  Physical := TranslateBusAddress(Device^.Segment, OriginalBar and RomAddressMask);
  if RangeTouchesMemoryMap(Physical, RomSize) then
    Exit;
  Mapping := PLongWord(MapDeviceMemory(Physical, RomSize));
  if Mapping = nil then
    Exit(-Int64(ErrorOutOfMemory));
  PciWrite32(Device, RomBarOffset, OriginalBar or RomEnable);
  if Word(Mapping[0]) = RomSignature then
  begin
    if Offset < RomSize then
    begin
      Copied := Count;
      if Copied > RomSize - Offset then
        Copied := RomSize - Offset;
      CopyAligned(Mapping, Offset, PByte(Buffer), Copied);
    end;
    Result := RomSize;
  end;
  PciWrite32(Device, RomBarOffset, OriginalBar);
  UnmapDeviceMemory(Mapping, RomSize);
end;

end.
