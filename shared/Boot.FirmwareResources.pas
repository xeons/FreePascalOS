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
  What the loader passes on of the firmware's configuration tables for
  firmware updates (Linux 7.3.7's drivers/firmware/efi/esrt.c and
  efi.c's EFI_RT_PROPERTIES_TABLE): the ESRT (EFI System Resource
  Table: the firmware components a capsule can update, their versions
  and the last attempt's status) and the runtime services the firmware
  says it supports.

  CheckEsrtHeader is efi_esrt_init's checks: the table's header must lie
  in one memory map entry of a kind the kernel keeps (runtime, boot
  services data, runtime services data, ACPI reclaimable or NVS), be
  version 1, hold at most 128 entries, and fit with its entries in that
  entry. The loader copies a table that passes into boot data pages
  (boot services data is reused once the kernel runs: Linux reserves
  it, efi_mem_reserve), and the kernel reads the copy
  (Firmware.SystemResources).
}
unit Boot.FirmwareResources;

{$mode objfpc}

interface

const
  { EFI_RT_SUPPORTED_*: EFI_RT_PROPERTIES_TABLE's mask (UEFI 2.10,
    4.6.2). Without the table: all of them. }
  RuntimeSupportedGetTime = $0001;
  RuntimeSupportedSetTime = $0002;
  RuntimeSupportedGetWakeupTime = $0004;
  RuntimeSupportedSetWakeupTime = $0008;
  RuntimeSupportedGetVariable = $0010;
  RuntimeSupportedGetNextVariableName = $0020;
  RuntimeSupportedSetVariable = $0040;
  RuntimeSupportedSetVirtualAddressMap = $0080;
  RuntimeSupportedConvertPointer = $0100;
  RuntimeSupportedGetNextHighMonotonicCount = $0200;
  RuntimeSupportedResetSystem = $0400;
  RuntimeSupportedUpdateCapsule = $0800;
  RuntimeSupportedQueryCapsuleCapabilities = $1000;
  RuntimeSupportedQueryVariableInfo = $2000;
  RuntimeSupportedAll = $3FFF;

  { ESRT_FIRMWARE_RESOURCE_VERSION: the only version there is. }
  EsrtFirmwareResourceVersion = 1;
  { esrt.c's limit: "128 should be pretty excessive". }
  EsrtMaximumEntries = 128;

  { What the loader found (TBootInformation.EsrtState). EsrtDetail is
    the value the kernel's message gives: the version, the count, or the
    sizes. }
  EsrtStateAbsent = 0;
  EsrtStateCopied = 1;
  EsrtStateNotInMemoryMap = 2;
  EsrtStateHeaderDoesNotFit = 3;
  EsrtStateUnsupportedVersion = 4;
  EsrtStateOnlyHeader = 5;
  EsrtStateTooManyEntries = 6;
  EsrtStateEntriesDoNotFit = 7;
  EsrtStateCopyFailed = 8;

  { The ESRT's type: EFI_SYSTEM_RESOURCE_TYPE. }
  EsrtTypeUnknown = 0;
  EsrtTypeSystemFirmware = 1;
  EsrtTypeDeviceFirmware = 2;
  EsrtTypeUefiDriver = 3;

  { EFI_CAPSULE_HEADER's flags (UEFI 2.10, 8.5.3). }
  CapsulePersistAcrossReset = $00010000;
  CapsulePopulateSystemTable = $00020000;
  CapsuleInitiateReset = $00040000;

type
  TEsrtGuid = array[0..15] of Byte;

  { struct efi_system_resource_table. }
  TEsrtHeader = packed record
    ResourceCount: LongWord;
    ResourceCountMaximum: LongWord;
    ResourceVersion: QWord;
  end;
  PEsrtHeader = ^TEsrtHeader;

  { struct efi_system_resource_entry_v1. }
  TEsrtEntry = packed record
    FirmwareClass: TEsrtGuid;
    FirmwareType: LongWord;
    FirmwareVersion: LongWord;
    LowestSupportedVersion: LongWord;
    CapsuleFlags: LongWord;
    LastAttemptVersion: LongWord;
    LastAttemptStatus: LongWord;
  end;
  PEsrtEntry = ^TEsrtEntry;

{ efi_esrt_init's checks on Header, Available bytes from it to the end
  of its memory map entry (0: not in the memory map, or in an entry of
  another kind). Returns an EsrtState; Size is the table's with its
  entries when it is EsrtStateCopied, Detail the message's value. }
function CheckEsrtHeader(const Header: TEsrtHeader; Available: QWord; out Size, Detail: QWord): LongWord;

implementation

function CheckEsrtHeader(const Header: TEsrtHeader; Available: QWord; out Size, Detail: QWord): LongWord;
var
  EntriesSize: QWord;
begin
  Size := 0;
  Detail := 0;
  if Available = 0 then
    Exit(EsrtStateNotInMemoryMap);
  if Available < SizeOf(TEsrtHeader) then
  begin
    Detail := Available;
    Exit(EsrtStateHeaderDoesNotFit);
  end;
  if Header.ResourceVersion <> EsrtFirmwareResourceVersion then
  begin
    Detail := Header.ResourceVersion;
    Exit(EsrtStateUnsupportedVersion);
  end;
  if (Header.ResourceCount > 0) and (Available - SizeOf(TEsrtHeader) < SizeOf(TEsrtEntry)) then
  begin
    Detail := Available - SizeOf(TEsrtHeader);
    Exit(EsrtStateOnlyHeader);
  end;
  if Header.ResourceCount > EsrtMaximumEntries then
  begin
    Detail := Header.ResourceCount;
    Exit(EsrtStateTooManyEntries);
  end;
  EntriesSize := QWord(Header.ResourceCount) * SizeOf(TEsrtEntry);
  if Available < SizeOf(TEsrtHeader) + EntriesSize then
  begin
    Detail := Available;
    Exit(EsrtStateEntriesDoNotFit);
  end;
  Size := SizeOf(TEsrtHeader) + EntriesSize;
  Result := EsrtStateCopied;
end;

end.
