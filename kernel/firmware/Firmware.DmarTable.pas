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
  The ACPI DMAR table (Intel VT-d specification, chapter 8) read into
  plain records:
  - the remapping units (DRHD): register base, segment, the size of
    the register set, whether the unit covers every device of its
    segment not claimed by another (INCLUDE_PCI_ALL), and its device
    scopes;
  - reserved memory regions (RMRR): memory the devices in their scope
    keep reaching one to one (a USB controller's legacy keyboard
    emulation, the integrated GPU's stolen memory);
  - root ports whose devices may use address translation services
    (ATSR), the units' proximity domains (RHSA), ACPI namespace devices
    (ANDD: the name of an ACPI device a scope's enumeration id stands
    for), and SoC integrated address translation caches (SATC);
  - the header's host address width and flags: interrupt remapping
    supported, x2APIC opt-out, and the DMA control opt-in (the
    firmware protected DMA before the operating system ran: what
    Windows calls Kernel DMA Protection).

  A device scope names a device by its start bus and a path of
  (device, function) pairs through bridges, which only the PCI
  topology resolves; the records keep the path.

  Plain Pascal (host test tools/IommuTableTest).
}
unit Firmware.DmarTable;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumDmarUnits = 8;
  MaximumDmarReservedRegions = 16;
  MaximumDmarRootPortGroups = 8;
  MaximumDmarScopes = 64;
  MaximumDmarNamespaceDevices = 16;
  MaximumDmarScopePath = 8;
  DmarNamespaceNameLength = 48;

  { The header's flags. }
  DmarFlagInterruptRemapping = $01;
  DmarFlagX2ApicOptOut = $02;
  DmarFlagDmaControlOptIn = $04;

  { DRHD flags. }
  DmarUnitIncludesAll = $01;
  { ATSR flags. }
  DmarRootPortsAll = $01;
  { SATC flags. }
  DmarSatcRequired = $01;

  { Device scope kinds. }
  DmarScopeEndpoint = 1;
  DmarScopeBridge = 2;
  DmarScopeIoApic = 3;
  DmarScopeHpet = 4;
  DmarScopeNamespace = 5;

type
  TDmarOwnerKind = (DmarOwnerUnit, DmarOwnerReservedRegion, DmarOwnerRootPorts, DmarOwnerSatc);

  TDmarScope = record
    OwnerKind: TDmarOwnerKind;
    OwnerIndex: Integer;
    Kind: Byte;
    { The I/O APIC id, HPET number or ANDD device number. }
    EnumerationId: Byte;
    StartBus: Byte;
    PathLength: Integer;
    { (device shl 3) or function, from the start bus down. }
    Path: array[0..MaximumDmarScopePath - 1] of Byte;
  end;

  TDmarUnit = record
    Flags: Byte;
    { The register set is 2^RegisterSizeField pages (0 in tables before
      VT-d 2.3: one page). }
    RegisterSizeField: Byte;
    Segment: Word;
    RegisterBase: QWord;
    { From the RHSA, -1 if none. }
    ProximityDomain: LongInt;
  end;

  TDmarReservedRegion = record
    Segment: Word;
    Base: QWord;
    { The last byte (inclusive). }
    Limit: QWord;
  end;

  TDmarRootPortGroup = record
    Flags: Byte;
    Segment: Word;
  end;

  TDmarSatc = record
    Flags: Byte;
    Segment: Word;
  end;

  TDmarNamespaceDevice = record
    DeviceNumber: Byte;
    Name: array[0..DmarNamespaceNameLength - 1] of Char;
  end;

  TDmarInformation = record
    HostAddressWidth: Integer;
    Flags: Byte;
    UnitCount: Integer;
    Units: array[0..MaximumDmarUnits - 1] of TDmarUnit;
    ReservedRegionCount: Integer;
    ReservedRegions: array[0..MaximumDmarReservedRegions - 1] of TDmarReservedRegion;
    RootPortGroupCount: Integer;
    RootPortGroups: array[0..MaximumDmarRootPortGroups - 1] of TDmarRootPortGroup;
    SatcCount: Integer;
    Satcs: array[0..MaximumDmarRootPortGroups - 1] of TDmarSatc;
    ScopeCount: Integer;
    Scopes: array[0..MaximumDmarScopes - 1] of TDmarScope;
    NamespaceDeviceCount: Integer;
    NamespaceDevices: array[0..MaximumDmarNamespaceDevices - 1] of TDmarNamespaceDevice;
    Dropped: Integer;
  end;

type
  PDmarInformation = ^TDmarInformation;

function ParseDmar(Table: PByte; Length: LongWord; out Information: TDmarInformation): Boolean;
{ The source id (bus, device, function) the I/O APIC (Kind
  DmarScopeIoApic) or HPET with this enumeration id has, or -1. }
function DmarSpecialSourceId(constref Information: TDmarInformation; Kind, EnumerationId: Byte): LongInt;

implementation

uses
  Runtime.Memory;

const
  HeaderLength = 48;
  WidthOffset = 36;
  FlagsOffset = 37;
  StructureUnit = 0;
  StructureReservedRegion = 1;
  StructureRootPorts = 2;
  StructureProximity = 3;
  StructureNamespace = 4;
  StructureSatc = 5;

function Read16(Address: PByte): Word;
begin
  Result := Word(Address[0]) or (Word(Address[1]) shl 8);
end;

function Read32(Address: PByte): LongWord;
begin
  Result := LongWord(Read16(Address)) or (LongWord(Read16(Address + 2)) shl 16);
end;

function Read64(Address: PByte): QWord;
begin
  Result := QWord(Read32(Address)) or (QWord(Read32(Address + 4)) shl 32);
end;

procedure ReadScopes(var Information: TDmarInformation; OwnerKind: TDmarOwnerKind; OwnerIndex: Integer;
  Structure: PByte; Start, Length: LongWord);
var
  Offset: LongWord;
  ScopeLength: Byte;
  Scope: ^TDmarScope;
  Step: Integer;
begin
  Offset := Start;
  while Offset + 6 <= Length do
  begin
    ScopeLength := Structure[Offset + 1];
    if (ScopeLength < 6) or (Offset + ScopeLength > Length) then
    begin
      Inc(Information.Dropped);
      Exit;
    end;
    if Information.ScopeCount < MaximumDmarScopes then
    begin
      Scope := @Information.Scopes[Information.ScopeCount];
      Scope^.OwnerKind := OwnerKind;
      Scope^.OwnerIndex := OwnerIndex;
      Scope^.Kind := Structure[Offset];
      Scope^.EnumerationId := Structure[Offset + 4];
      Scope^.StartBus := Structure[Offset + 5];
      Scope^.PathLength := 0;
      Step := 0;
      while (6 + Step * 2 + 1 < ScopeLength) and (Scope^.PathLength < MaximumDmarScopePath) do
      begin
        Scope^.Path[Scope^.PathLength] := (Structure[Offset + 6 + Step * 2] shl 3) or
          (Structure[Offset + 7 + Step * 2] and 7);
        Inc(Scope^.PathLength);
        Inc(Step);
      end;
      Inc(Information.ScopeCount);
    end
    else
      Inc(Information.Dropped);
    Offset := Offset + ScopeLength;
  end;
end;

procedure ReadUnit(var Information: TDmarInformation; Structure: PByte; Length: Word);
var
  TheUnit: ^TDmarUnit;
begin
  if Information.UnitCount >= MaximumDmarUnits then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  TheUnit := @Information.Units[Information.UnitCount];
  TheUnit^.Flags := Structure[4];
  TheUnit^.RegisterSizeField := Structure[5] and $0F;
  TheUnit^.Segment := Read16(Structure + 6);
  TheUnit^.RegisterBase := Read64(Structure + 8);
  TheUnit^.ProximityDomain := -1;
  ReadScopes(Information, DmarOwnerUnit, Information.UnitCount, Structure, 16, Length);
  Inc(Information.UnitCount);
end;

procedure ReadReservedRegion(var Information: TDmarInformation; Structure: PByte; Length: Word);
var
  Region: ^TDmarReservedRegion;
begin
  if Information.ReservedRegionCount >= MaximumDmarReservedRegions then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Region := @Information.ReservedRegions[Information.ReservedRegionCount];
  Region^.Segment := Read16(Structure + 6);
  Region^.Base := Read64(Structure + 8);
  Region^.Limit := Read64(Structure + 16);
  ReadScopes(Information, DmarOwnerReservedRegion, Information.ReservedRegionCount, Structure, 24, Length);
  Inc(Information.ReservedRegionCount);
end;

procedure ReadRootPorts(var Information: TDmarInformation; Structure: PByte; Length: Word);
begin
  if Information.RootPortGroupCount >= MaximumDmarRootPortGroups then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Information.RootPortGroups[Information.RootPortGroupCount].Flags := Structure[4];
  Information.RootPortGroups[Information.RootPortGroupCount].Segment := Read16(Structure + 6);
  ReadScopes(Information, DmarOwnerRootPorts, Information.RootPortGroupCount, Structure, 8, Length);
  Inc(Information.RootPortGroupCount);
end;

procedure ReadSatc(var Information: TDmarInformation; Structure: PByte; Length: Word);
begin
  if Information.SatcCount >= MaximumDmarRootPortGroups then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Information.Satcs[Information.SatcCount].Flags := Structure[4];
  Information.Satcs[Information.SatcCount].Segment := Read16(Structure + 6);
  ReadScopes(Information, DmarOwnerSatc, Information.SatcCount, Structure, 8, Length);
  Inc(Information.SatcCount);
end;

procedure ReadProximity(var Information: TDmarInformation; Structure: PByte);
var
  Base: QWord;
  Index: Integer;
begin
  Base := Read64(Structure + 8);
  for Index := 0 to Information.UnitCount - 1 do
    if Information.Units[Index].RegisterBase = Base then
      Information.Units[Index].ProximityDomain := LongInt(Read32(Structure + 16));
end;

procedure ReadNamespaceDevice(var Information: TDmarInformation; Structure: PByte; Length: Word);
var
  Device: ^TDmarNamespaceDevice;
  Index: Integer;
begin
  if Information.NamespaceDeviceCount >= MaximumDmarNamespaceDevices then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Device := @Information.NamespaceDevices[Information.NamespaceDeviceCount];
  Device^.DeviceNumber := Structure[7];
  Index := 0;
  while (8 + Index < Length) and (Index < DmarNamespaceNameLength - 1) and (Structure[8 + Index] <> 0) do
  begin
    Device^.Name[Index] := Char(Structure[8 + Index]);
    Inc(Index);
  end;
  Device^.Name[Index] := #0;
  Inc(Information.NamespaceDeviceCount);
end;

function ParseDmar(Table: PByte; Length: LongWord; out Information: TDmarInformation): Boolean;
var
  Offset: LongWord;
  StructureType: Word;
  StructureLength: Word;
  Structure: PByte;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Result := False;
  if (Table = nil) or (Length < HeaderLength) then
    Exit;
  Information.HostAddressWidth := Table[WidthOffset] + 1;
  Information.Flags := Table[FlagsOffset];
  Offset := HeaderLength;
  while Offset + 4 <= Length do
  begin
    Structure := Table + Offset;
    StructureType := Read16(Structure);
    StructureLength := Read16(Structure + 2);
    if (StructureLength < 4) or (Offset + StructureLength > Length) then
      Break;
    case StructureType of
      StructureUnit:
        if StructureLength >= 16 then
          ReadUnit(Information, Structure, StructureLength);
      StructureReservedRegion:
        if StructureLength >= 24 then
          ReadReservedRegion(Information, Structure, StructureLength);
      StructureRootPorts:
        if StructureLength >= 8 then
          ReadRootPorts(Information, Structure, StructureLength);
      StructureProximity:
        if StructureLength >= 20 then
          ReadProximity(Information, Structure);
      StructureNamespace:
        if StructureLength >= 8 then
          ReadNamespaceDevice(Information, Structure, StructureLength);
      StructureSatc:
        if StructureLength >= 8 then
          ReadSatc(Information, Structure, StructureLength);
    end;
    Offset := Offset + StructureLength;
  end;
  Result := Information.UnitCount > 0;
end;

function DmarSpecialSourceId(constref Information: TDmarInformation; Kind, EnumerationId: Byte): LongInt;
var
  Index: Integer;
  Scope: ^TDmarScope;
begin
  Result := -1;
  for Index := 0 to Information.ScopeCount - 1 do
  begin
    Scope := @Information.Scopes[Index];
    if (Scope^.OwnerKind = DmarOwnerUnit) and (Scope^.Kind = Kind) and (Scope^.EnumerationId = EnumerationId) and
       (Scope^.PathLength > 0) then
      Exit((LongInt(Scope^.StartBus) shl 8) or Scope^.Path[Scope^.PathLength - 1]);
  end;
end;

end.
