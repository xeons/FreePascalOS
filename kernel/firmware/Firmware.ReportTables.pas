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
  The firmware's tables as the hardware report reads them: every ACPI
  table (those the root table lists, then the DSDT and the FACS the
  FADT points at, which it does not list) and the SMBIOS entry point
  with its structure table.

  Everything lies in memory the firmware keeps for good, reached
  through the physical memory window, and is only read. A length that
  makes no sense (shorter than a header, longer than any firmware
  table) makes a table missing rather than a read off into the void.
}
unit Firmware.ReportTables;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

{ ACPI table Index (from 0) and its length; nil past the end. }
function ReportedAcpiTable(Index: LongInt; out Length: QWord): PByte;

{ The SMBIOS entry point (Header) and the structure table; nil when the
  firmware has none or it does not look right. }
function ReportedSmbiosTable(out Header: TAbiSmbiosTables): PByte;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Firmware.Acpi,
  Firmware.BootFacts;

const
  AcpiHeaderBytes = 36;
  FacsMinimumBytes = 64;
  MaximumTableBytes = 16 * 1024 * 1024;
  FadtFirmwareControlOffset = 36;
  FadtDsdtOffset = 40;
  FadtExtendedFirmwareControlOffset = 132;
  FadtExtendedDsdtOffset = 140;

  Smbios3Anchor = '_SM3_';
  Smbios3LengthOffset = 6;
  Smbios3TableLengthOffset = 12;
  Smbios3TableAddressOffset = 16;
  Smbios2Anchor = '_SM_';
  Smbios2LengthOffset = 5;
  Smbios2TableLengthOffset = 22;
  Smbios2TableAddressOffset = 24;
  MaximumSmbiosTableBytes = 1024 * 1024;

{ The table at Physical if its signature and length look right. }
function TableAt(Physical: QWord; Signature: PChar; MinimumLength: QWord): PByte;
var
  Length: QWord;
begin
  Result := nil;
  if Physical = 0 then
    Exit;
  Result := PByte(PhysicalToVirtual(Physical));
  Length := PLongWord(Result + 4)^;
  if not MemoryIsEqual(Result, Signature, 4) or (Length < MinimumLength) or (Length > MaximumTableBytes) then
    Result := nil;
end;

{ A 32-bit pointer of the FADT, or its 64-bit form where the FADT is
  long enough and has one. }
function FadtPointer(Fadt: PByte; Offset32, Offset64: LongWord): QWord;
begin
  Result := 0;
  if PAcpiTableHeader(Fadt)^.Length >= Offset64 + 8 then
    Result := PQWord(Fadt + Offset64)^;
  if (Result = 0) and (PAcpiTableHeader(Fadt)^.Length >= Offset32 + 4) then
    Result := PLongWord(Fadt + Offset32)^;
end;

{ The tables the FADT points at: 0 the DSDT, 1 the FACS (those there). }
function FadtTable(Index: LongInt): PByte;
var
  Fadt: PByte;
  Found: array[0..1] of PByte;
  Count: LongInt;
  Table: PByte;
begin
  Result := nil;
  Fadt := PByte(FindAcpiTable('FACP', 0));
  if Fadt = nil then
    Exit;
  Count := 0;
  Table := TableAt(FadtPointer(Fadt, FadtDsdtOffset, FadtExtendedDsdtOffset), 'DSDT', AcpiHeaderBytes);
  if Table <> nil then
  begin
    Found[Count] := Table;
    Inc(Count);
  end;
  Table := TableAt(FadtPointer(Fadt, FadtFirmwareControlOffset, FadtExtendedFirmwareControlOffset), 'FACS',
    FacsMinimumBytes);
  if Table <> nil then
  begin
    Found[Count] := Table;
    Inc(Count);
  end;
  if Index < Count then
    Result := Found[Index];
end;

function ReportedAcpiTable(Index: LongInt; out Length: QWord): PByte;
var
  Header: PAcpiTableHeader;
begin
  Length := 0;
  Result := nil;
  if Index < 0 then
    Exit;
  if Index < AcpiRootTableCount then
  begin
    Header := AcpiRootTableAt(Index);
    if (Header^.Length < AcpiHeaderBytes) or (Header^.Length > MaximumTableBytes) then
      Exit;
    Result := PByte(Header);
  end
  else
    Result := FadtTable(Index - AcpiRootTableCount);
  if Result <> nil then
    Length := PLongWord(Result + 4)^;
end;

function ReportedSmbiosTable(out Header: TAbiSmbiosTables): PByte;
var
  EntryPhysical: QWord;
  Entry: PByte;
begin
  Result := nil;
  ZeroMemory(@Header, SizeOf(Header));
  EntryPhysical := KeptSmbiosEntryPoint;
  if EntryPhysical = 0 then
    Exit;
  Entry := PByte(PhysicalToVirtual(EntryPhysical));
  if MemoryIsEqual(Entry, PChar(Smbios3Anchor), 5) then
  begin
    Header.EntryPointLength := Entry[Smbios3LengthOffset];
    Header.TableLength := PLongWord(Entry + Smbios3TableLengthOffset)^;
    Header.TablePhysical := PQWord(Entry + Smbios3TableAddressOffset)^;
  end
  else if MemoryIsEqual(Entry, PChar(Smbios2Anchor), 4) then
  begin
    Header.EntryPointLength := Entry[Smbios2LengthOffset];
    Header.TableLength := PWord(Entry + Smbios2TableLengthOffset)^;
    Header.TablePhysical := PLongWord(Entry + Smbios2TableAddressOffset)^;
  end
  else
    Exit;
  if (Header.EntryPointLength = 0) or (Header.EntryPointLength > SmbiosEntryPointCapacity) or
     (Header.TableLength = 0) or (Header.TableLength > MaximumSmbiosTableBytes) or (Header.TablePhysical = 0) then
    Exit;
  CopyMemory(@Header.EntryPoint[0], Entry, Header.EntryPointLength);
  Result := PByte(PhysicalToVirtual(Header.TablePhysical));
end;

end.
