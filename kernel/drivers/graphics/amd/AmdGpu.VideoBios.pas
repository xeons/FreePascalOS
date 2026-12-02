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
  Fetching an AMD GPU's video BIOS (docs/Graphics.md, "The video BIOS"):
  first the image the firmware ran, which UEFI firmware leaves in ACPI's
  VFCT table, then the PCI expansion ROM; the image must be an ATOM BIOS
  (AmdGpu.AtomTables checks it and reads its tables). The order is
  Linux's amdgpu_get_bios for a discrete card on a UEFI machine
  (drivers/gpu/drm/amd/amdgpu/amdgpu_bios.c: amdgpu_acpi_vfct_bios, then
  amdgpu_read_bios through the ROM BAR); reading it from VRAM and the
  platform ROM are left out (integrated GPUs and old machines).
}
unit AmdGpu.VideoBios;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

{ Sets Gpu^.Bios (kernel memory), Gpu^.Atom and Gpu^.HasAtom; logs where
  it came from or why there is none. Quiet: no log lines. }
function FetchVideoBios(Gpu: PAmdGpu; Quiet: Boolean): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output,
  Firmware.Acpi,
  Io.Pci,
  Io.PciExpansionRom,
  AmdGpu.AtomTables,
  AmdGpu.Log;

const
  { Video BIOS images are 64 KiB to 1 MiB. }
  MaximumBiosBytes = 2 * 1024 * 1024;

function FindVfctTable: PAcpiTableHeader;
var
  Index: Integer;
  Table: PAcpiTableHeader;
begin
  Result := FindAcpiTable('VFCT', 0);
  if Result <> nil then
    Exit;
  { Linux takes the table whatever its checksum; so does this. }
  for Index := 0 to AcpiRootTableCount - 1 do
  begin
    Table := AcpiRootTableAt(Index);
    if (Table <> nil) and (Table^.Signature[0] = 'V') and (Table^.Signature[1] = 'F') and
       (Table^.Signature[2] = 'C') and (Table^.Signature[3] = 'T') then
      Exit(Table);
  end;
end;

function TakeImage(Gpu: PAmdGpu; Image: PByte; Bytes: LongWord): Boolean;
var
  Copy: PByte;
begin
  Result := False;
  if (Bytes = 0) or (Bytes > MaximumBiosBytes) or (CheckAtomBios(Image, Bytes) <> AtomBiosParsed) then
    Exit;
  Copy := AllocateKernelMemory(Bytes);
  if Copy = nil then
    Exit;
  CopyMemory(Copy, Image, Bytes);
  Gpu^.Bios := Copy;
  Gpu^.BiosBytes := Bytes;
  Result := True;
end;

function FromVfct(Gpu: PAmdGpu): Boolean;
var
  Table: PAcpiTableHeader;
  ImageOffset: LongWord;
  ImageLength: LongWord;
  BusMatched: Boolean;
begin
  Result := False;
  Table := FindVfctTable;
  if Table = nil then
    Exit;
  if not FindVfctImage(PByte(Table), Table^.Length, Gpu^.Pci^.Bus, Gpu^.Pci^.Device, Gpu^.Pci^.FunctionNumber,
    Gpu^.Pci^.VendorId, Gpu^.Pci^.DeviceId, ImageOffset, ImageLength, BusMatched) then
    Exit;
  Result := TakeImage(Gpu, PByte(Table) + ImageOffset, ImageLength);
  if Result and not BusMatched then
    AmdLog(Gpu, 'the VFCT names another bus number for this card (buses renumbered); its image taken anyway');
end;

function PciIndexOf(Pci: PPciDevice): Integer;
var
  Index: Integer;
begin
  for Index := 0 to PciDeviceCount - 1 do
    if PciDeviceAt(Index) = Pci then
      Exit(Index);
  Result := -1;
end;

function FromExpansionRom(Gpu: PAmdGpu): Boolean;
var
  Index: Integer;
  Header: array[0..511] of Byte;
  Copied: QWord;
  RomBytes: Int64;
  Image: PByte;
  ImageBytes: LongWord;
begin
  Result := False;
  Index := PciIndexOf(Gpu^.Pci);
  if Index < 0 then
    Exit;
  RomBytes := ReadPciExpansionRom(Index, 0, @Header[0], SizeOf(Header), Copied);
  if (RomBytes <= 0) or (Copied < SizeOf(Header)) then
    Exit;
  { The image says its own size; read that much (the BAR may decode more). }
  ImageBytes := AtomImageSize(@Header[0], SizeOf(Header));
  if (ImageBytes = 0) or (ImageBytes > RomBytes) then
    ImageBytes := LongWord(RomBytes);
  if ImageBytes > MaximumBiosBytes then
    Exit;
  Image := AllocateKernelMemory(ImageBytes);
  if Image = nil then
    Exit;
  if (ReadPciExpansionRom(Index, 0, Image, ImageBytes, Copied) > 0) and (Copied = ImageBytes) then
    Result := TakeImage(Gpu, Image, ImageBytes);
  FreeKernelMemory(Image);
end;

procedure LogBios(Gpu: PAmdGpu);
begin
  AmdLogBegin(Gpu);
  DebugWrite('video BIOS from ');
  if Gpu^.BiosFromVfct then
    DebugWrite('the ACPI VFCT')
  else
    DebugWrite('the expansion ROM');
  DebugWrite(', ');
  DebugWriteDecimal(Gpu^.BiosBytes div 1024);
  DebugWrite(' KiB: part number "');
  AmdWriteText(@Gpu^.Atom.PartNumber[0], AtomStringLength);
  DebugWrite('", version "');
  AmdWriteText(@Gpu^.Atom.Version[0], AtomVersionLength);
  DebugWrite('", subsystem ');
  DebugWriteHex(Gpu^.Atom.SubsystemVendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Gpu^.Atom.SubsystemId, 4);
  DebugWriteLine('');
  AmdLogEnd;
  if Gpu^.Atom.HasFirmwareInfo then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('firmware information: revision 0x');
    DebugWriteHex(Gpu^.Atom.FirmwareRevision, 8);
    DebugWrite(', boot clocks ');
    DebugWriteDecimal(Gpu^.Atom.BootEngineClock10Khz div 100);
    DebugWrite(' MHz engine, ');
    DebugWriteDecimal(Gpu^.Atom.BootMemoryClock10Khz div 100);
    DebugWrite(' MHz memory, capabilities 0x');
    DebugWriteHex(Gpu^.Atom.FirmwareCapability, 8);
    if (Gpu^.Atom.FirmwareCapability and AtomFirmwareCapPosted) <> 0 then
      DebugWrite(' (posted)');
    DebugWriteLine('');
    AmdLogEnd;
  end;
  if Gpu^.Atom.HasVramUsage then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('VRAM the firmware keeps: ');
    DebugWriteDecimal(Gpu^.Atom.FirmwareRegionKib);
    DebugWrite(' KiB at ');
    DebugWriteDecimal(Gpu^.Atom.FirmwareRegionStartKib and $3FFFFFFF);
    DebugWrite(' KiB; for the driver ');
    DebugWriteDecimal(Gpu^.Atom.DriverRegionKib);
    DebugWriteLine(' KiB');
    AmdLogEnd;
  end;
end;

function FetchVideoBios(Gpu: PAmdGpu; Quiet: Boolean): Boolean;
begin
  Gpu^.BiosFromVfct := FromVfct(Gpu);
  Result := Gpu^.BiosFromVfct or FromExpansionRom(Gpu);
  if not Result then
  begin
    if not Quiet then
      AmdLog(Gpu, 'no ATOM video BIOS in the VFCT or the expansion ROM; going on without it');
    Exit;
  end;
  Gpu^.HasAtom := ParseAtomBios(Gpu^.Bios, Gpu^.BiosBytes, Gpu^.Atom) = AtomBiosParsed;
  if not Quiet then
    LogBios(Gpu);
end;

end.
