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
  The firmware's configuration tables for firmware updates, for the
  kernel (Boot.FirmwareResources): the runtime services it supports
  (EFI_RT_PROPERTIES_TABLE: Linux 7.3.7's efi_config_parse_tables
  narrows efi.runtime_supported_mask by it), and the ESRT, checked as
  efi_esrt_init checks it against the memory map and copied into boot
  data pages that stay the kernel's.
}
unit Loader.FirmwareResources;

{$mode objfpc}

interface

uses
  Boot.Information;

procedure RecordFirmwareResources(var BootInformation: TBootInformation);

implementation

uses
  Uefi.Base,
  Uefi.SystemTable,
  Runtime.Memory,
  Boot.FirmwareResources,
  Loader.Firmware,
  Loader.Memory,
  Loader.MemoryMap;

type
  { EFI_RT_PROPERTIES_TABLE. }
  TRuntimePropertiesTable = packed record
    Version: Word;
    Length: Word;
    RuntimeServicesSupported: LongWord;
  end;
  PRuntimePropertiesTable = ^TRuntimePropertiesTable;

{ efi_esrt_init: the memory map entry must be runtime memory or one of
  these kinds. }
function KeepsTable(MemoryType: LongWord; Attribute: QWord): Boolean;
begin
  Result := ((Attribute and EfiMemoryRuntime) <> 0) or (MemoryType = EfiBootServicesData) or
    (MemoryType = EfiRuntimeServicesData) or (MemoryType = EfiAcpiReclaimMemory) or
    (MemoryType = EfiAcpiMemoryNvs);
end;

procedure RecordEsrt(var BootInformation: TBootInformation);
var
  Table: Pointer;
  MemoryType: LongWord;
  Attribute, EntryEnd, Available, Size, Detail: QWord;
  Copy: TEfiPhysicalAddress;
begin
  Table := FindConfigurationTable(SystemResourceTableGuid);
  if Table = nil then
    Exit;
  BootInformation.EsrtOriginal := QWord(Table);
  Available := 0;
  if FindFirmwareMemoryEntry(QWord(Table), MemoryType, Attribute, EntryEnd) and KeepsTable(MemoryType, Attribute) then
    Available := EntryEnd - QWord(Table);
  BootInformation.EsrtState := CheckEsrtHeader(PEsrtHeader(Table)^, Available, Size, Detail);
  BootInformation.EsrtDetail := Detail;
  if BootInformation.EsrtState <> EsrtStateCopied then
    Exit;
  Copy := AllocateLoaderPages(PagesNeededFor(Size), LoaderMemoryTypeBootData);
  if Copy = 0 then
  begin
    BootInformation.EsrtState := EsrtStateCopyFailed;
    Exit;
  end;
  CopyMemory(Pointer(Copy), Table, Size);
  BootInformation.EsrtCopy := Copy;
  BootInformation.EsrtSize := Size;
end;

procedure RecordFirmwareResources(var BootInformation: TBootInformation);
var
  Properties: PRuntimePropertiesTable;
begin
  BootInformation.FirmwareRuntimeSupported := RuntimeSupportedAll;
  Properties := PRuntimePropertiesTable(FindConfigurationTable(RuntimePropertiesTableGuid));
  if Properties <> nil then
    BootInformation.FirmwareRuntimeSupported := RuntimeSupportedAll and Properties^.RuntimeServicesSupported;
  BootInformation.EsrtState := EsrtStateAbsent;
  BootInformation.EsrtDetail := 0;
  BootInformation.EsrtOriginal := 0;
  BootInformation.EsrtCopy := 0;
  BootInformation.EsrtSize := 0;
  RecordEsrt(BootInformation);
end;

end.
