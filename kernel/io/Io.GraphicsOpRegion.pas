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
  Intel integrated graphics' OpRegion, for the hardware report.

  The firmware leaves the graphics device a block of memory, the
  OpRegion, whose physical address it writes into the device's ASLS
  register (configuration offset FCh): 8 KiB starting with the
  signature "IntelGraphicsMem", with the mailboxes the ACPI methods and
  the driver talk through and the video BIOS tables (VBT: the panel,
  the ports, the backlight), which a driver needs where Intel graphics
  have no ROM. From OpRegion 2.0 the VBT may be too large for it and
  lie elsewhere: mailbox 3 then gives its address (RVDA, from 2.1
  relative to the OpRegion) and size (RVDS), and that VBT follows the
  8 KiB in what is read here.

  Only memory the firmware's memory map calls reserved or ACPI
  non-volatile is read (through the physical memory window, as the ACPI
  tables are), so a bad ASLS cannot point the report at a device.
}
unit Io.GraphicsOpRegion;

{$mode objfpc}
{$pointermath on}

interface

{ Copies Count bytes from Offset of function DeviceIndex's OpRegion
  (followed by its separate VBT, if any) into Buffer. Returns the whole
  size, or minus ErrorNotFound when the function is not Intel graphics
  with an OpRegion. }
function ReadGraphicsOpRegion(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Boot.Information,
  Runtime.Memory,
  Memory.Layout,
  Firmware.BootFacts,
  Io.Pci;

const
  IntelVendorId = $8086;
  DisplayClass = $03;
  AslsOffset = $FC;
  OpRegionBytes = 8 * 1024;
  OpRegionSignature = 'IntelGraphicsMem';
  OpRegionMinorVersionOffset = $16;
  OpRegionMajorVersionOffset = $17;
  RvdaOffset = $3BA;
  RvdsOffset = $3C2;
  MaximumVbtBytes = 1024 * 1024;

function IsFirmwareMemory(PhysicalStart, Length: QWord): Boolean;
begin
  Result := RangeIsInMemoryRegionOfKind(PhysicalStart, Length, MemoryRegionReserved) or
    RangeIsInMemoryRegionOfKind(PhysicalStart, Length, MemoryRegionAcpiNonVolatile) or
    RangeIsInMemoryRegionOfKind(PhysicalStart, Length, MemoryRegionAcpiReclaimable);
end;

{ The separate VBT of OpRegion 2.0 and later: its address and size, or
  False. }
function FindSeparateVbt(OpRegion: PByte; OpRegionPhysical: QWord; out Physical, Size: QWord): Boolean;
var
  Major: Byte;
  Minor: Byte;
  Address: QWord;
begin
  Result := False;
  Physical := 0;
  Size := 0;
  Major := OpRegion[OpRegionMajorVersionOffset];
  Minor := OpRegion[OpRegionMinorVersionOffset];
  if Major < 2 then
    Exit;
  Address := PQWord(OpRegion + RvdaOffset)^;
  Size := PLongWord(OpRegion + RvdsOffset)^;
  if (Address = 0) or (Size = 0) or (Size > MaximumVbtBytes) then
    Exit;
  if (Major > 2) or (Minor >= 1) then
    Address := Address + OpRegionPhysical;
  Physical := Address;
  Result := IsFirmwareMemory(Physical, Size);
end;

function ReadGraphicsOpRegion(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
var
  Device: PPciDevice;
  OpRegionPhysical: QWord;
  OpRegion: PByte;
  VbtPhysical: QWord;
  VbtSize: QWord;
  Total: QWord;
  Piece: QWord;
begin
  Copied := 0;
  Result := -Int64(ErrorNotFound);
  if (DeviceIndex < 0) or (DeviceIndex >= PciDeviceCount) then
    Exit;
  Device := PciDeviceAt(DeviceIndex);
  if (Device^.VendorId <> IntelVendorId) or (Device^.ClassCode <> DisplayClass) then
    Exit;
  OpRegionPhysical := PciRead32(Device, AslsOffset);
  if (OpRegionPhysical = 0) or not IsFirmwareMemory(OpRegionPhysical, OpRegionBytes) then
    Exit;
  OpRegion := PByte(PhysicalToVirtual(OpRegionPhysical));
  if not MemoryIsEqual(OpRegion, PChar(OpRegionSignature), Length(OpRegionSignature)) then
    Exit;
  if not FindSeparateVbt(OpRegion, OpRegionPhysical, VbtPhysical, VbtSize) then
    VbtSize := 0;
  Total := OpRegionBytes + VbtSize;
  { The OpRegion's part of the range asked for, then the VBT's. }
  if Offset < OpRegionBytes then
  begin
    Piece := OpRegionBytes - Offset;
    if Piece > Count then
      Piece := Count;
    CopyMemory(Buffer, OpRegion + Offset, Piece);
    Copied := Piece;
  end;
  if (VbtSize > 0) and (Copied < Count) and (Offset + Copied < Total) then
  begin
    Piece := Total - (Offset + Copied);
    if Piece > Count - Copied then
      Piece := Count - Copied;
    CopyMemory(PByte(Buffer) + Copied, PByte(PhysicalToVirtual(VbtPhysical)) + (Offset + Copied - OpRegionBytes),
      Piece);
    Inc(Copied, Piece);
  end;
  Result := Total;
end;

end.
