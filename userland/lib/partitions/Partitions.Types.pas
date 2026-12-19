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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The kinds of partition the tools know by name.

  Each has a short name to type ("efi", "linux", "swap", "basic-data",
  ...), a description, its GPT type GUID, the four-digit code gdisk and
  sgdisk use for it (EF00, 8300, ...) and, where there is one, its MBR
  type byte. FindPartitionType takes any of these spellings, or a GUID
  or MBR byte not in the table ("0x83", "83" on MBR, a GUID on GPT).
}
unit Partitions.Types;

{$mode objfpc}
{$H+}

interface

uses
  Partitions.Guids;

type
  TPartitionType = record
    ShortName: string;
    Description: string;
    GptGuid: TPartitionGuid;
    { gdisk's code; 0 for none. }
    GdiskCode: Word;
    { 0 for none: the type has no MBR equivalent. }
    MbrType: Byte;
  end;

function PartitionTypeCount: Integer;
function PartitionTypeAt(Index: Integer): TPartitionType;

{ By short name, gdisk code ("ef00"), GUID text or MBR byte ("0x0c",
  "c" or "0c"): True and the type (a GUID or byte not in the table
  gives a type with that GUID or byte and an empty name). }
function FindPartitionType(const Text: string; out PartitionType: TPartitionType): Boolean;
{ The description of a GPT type, or its GUID as text if unknown. }
function DescribeGptType(constref Guid: TPartitionGuid): string;
{ The short name of a GPT type, or its GUID as text. }
function ShortNameOfGptType(constref Guid: TPartitionGuid): string;
function DescribeMbrType(MbrType: Byte): string;

const
  { MBR type bytes the code itself needs. }
  MbrTypeEmpty = $00;
  MbrTypeExtendedChs = $05;
  MbrTypeExtendedLba = $0F;
  MbrTypeExtendedLinux = $85;
  MbrTypeGptProtective = $EE;

function MbrTypeIsExtended(MbrType: Byte): Boolean;

implementation

uses
  SysUtils;

type
  TTypeRow = record
    ShortName: string;
    Description: string;
    Guid: string;
    GdiskCode: Word;
    MbrType: Byte;
  end;

const
  TypeRows: array[0..19] of TTypeRow = (
    (ShortName: 'efi'; Description: 'EFI system'; Guid: 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'; GdiskCode: $EF00; MbrType: $EF),
    (ShortName: 'bios-boot'; Description: 'BIOS boot'; Guid: '21686148-6449-6E6F-744E-656564454649'; GdiskCode: $EF02; MbrType: 0),
    (ShortName: 'linux'; Description: 'Linux filesystem'; Guid: '0FC63DAF-8483-4772-8E79-3D69D8477DE4'; GdiskCode: $8300; MbrType: $83),
    (ShortName: 'swap'; Description: 'Linux swap'; Guid: '0657FD6D-A4AB-43C4-84E5-0933C84B4F4F'; GdiskCode: $8200; MbrType: $82),
    (ShortName: 'linux-root-x86-64'; Description: 'Linux root (x86-64)'; Guid: '4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709'; GdiskCode: $8304; MbrType: 0),
    (ShortName: 'linux-root-arm64'; Description: 'Linux root (ARM64)'; Guid: 'B921B045-1DF0-41C3-AF44-4C6F280D3FAE'; GdiskCode: $8305; MbrType: 0),
    (ShortName: 'linux-home'; Description: 'Linux home'; Guid: '933AC7E1-2EB4-4F13-B844-0E14E2AEF915'; GdiskCode: $8302; MbrType: 0),
    (ShortName: 'linux-extended-boot'; Description: 'Linux extended boot'; Guid: 'BC13C2FF-59E6-4262-A352-B275FD6F7172'; GdiskCode: $EA00; MbrType: $EA),
    (ShortName: 'linux-lvm'; Description: 'Linux LVM'; Guid: 'E6D6D379-F507-44C2-A23C-238F2A3DF928'; GdiskCode: $8E00; MbrType: $8E),
    (ShortName: 'linux-raid'; Description: 'Linux RAID'; Guid: 'A19D880F-05FC-4D3B-A006-743F0F84911E'; GdiskCode: $FD00; MbrType: $FD),
    (ShortName: 'basic-data'; Description: 'Microsoft basic data'; Guid: 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'; GdiskCode: $0700; MbrType: $07),
    { FAT and exFAT volumes are basic data on GPT; on MBR they have
      bytes of their own. }
    (ShortName: 'fat32'; Description: 'FAT32 (basic data)'; Guid: 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'; GdiskCode: 0; MbrType: $0C),
    (ShortName: 'fat16'; Description: 'FAT16 (basic data)'; Guid: 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'; GdiskCode: 0; MbrType: $0E),
    (ShortName: 'exfat'; Description: 'exFAT (basic data)'; Guid: 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'; GdiskCode: 0; MbrType: $07),
    (ShortName: 'microsoft-reserved'; Description: 'Microsoft reserved'; Guid: 'E3C9E316-0B5C-4DB8-817D-F92DF00215AE'; GdiskCode: $0C01; MbrType: 0),
    (ShortName: 'windows-recovery'; Description: 'Windows recovery environment'; Guid: 'DE94BBA4-06D1-4D40-A16A-BFD50179D6AC'; GdiskCode: $2700; MbrType: $27),
    (ShortName: 'apple-hfs'; Description: 'Apple HFS/HFS+'; Guid: '48465300-0000-11AA-AA11-00306543ECAC'; GdiskCode: $AF00; MbrType: $AF),
    (ShortName: 'apple-apfs'; Description: 'Apple APFS'; Guid: '7C3457EF-0000-11AA-AA11-00306543ECAC'; GdiskCode: $AF0A; MbrType: 0),
    (ShortName: 'freebsd-ufs'; Description: 'FreeBSD UFS'; Guid: '516E7CB6-6ECF-11D6-8FF8-00022D09712B'; GdiskCode: $A503; MbrType: 0),
    (ShortName: 'linux-server-data'; Description: 'Linux server data'; Guid: '3B8F8425-20E0-4F3B-907F-1A25A76F98E8'; GdiskCode: $8306; MbrType: 0)
  );

  { MBR bytes with names but no row of their own above. }
  MbrOnlyNames: array[0..6] of record
    MbrType: Byte;
    Description: string;
  end = (
    (MbrType: $01; Description: 'FAT12'),
    (MbrType: $04; Description: 'FAT16 <32M'),
    (MbrType: $06; Description: 'FAT16'),
    (MbrType: $0B; Description: 'FAT32 (CHS)'),
    (MbrType: MbrTypeExtendedChs; Description: 'Extended'),
    (MbrType: MbrTypeExtendedLba; Description: 'Extended (LBA)'),
    (MbrType: MbrTypeGptProtective; Description: 'GPT protective')
  );

function PartitionTypeCount: Integer;
begin
  Result := Length(TypeRows);
end;

function PartitionTypeAt(Index: Integer): TPartitionType;
begin
  Result := Default(TPartitionType);
  if (Index < 0) or (Index > High(TypeRows)) then
    Exit;
  Result.ShortName := TypeRows[Index].ShortName;
  Result.Description := TypeRows[Index].Description;
  Result.GptGuid := GuidOf(TypeRows[Index].Guid);
  Result.GdiskCode := TypeRows[Index].GdiskCode;
  Result.MbrType := TypeRows[Index].MbrType;
end;

{ The hexadecimal number of Text ("0x" before it allowed) and how many
  digits it has. }
function ParseHex(const Text: string; out Value: LongWord; out DigitCount: Integer): Boolean;
var
  Digits: string;
begin
  Digits := Text;
  if (Length(Digits) > 2) and (LowerCase(Copy(Digits, 1, 2)) = '0x') then
    Delete(Digits, 1, 2);
  DigitCount := Length(Digits);
  Result := (Digits <> '') and (DigitCount <= 4) and TryStrToDWord('$' + Digits, Value);
end;

function FindPartitionType(const Text: string; out PartitionType: TPartitionType): Boolean;
var
  Index: Integer;
  Wanted: string;
  Value: LongWord;
  DigitCount: Integer;
  Guid: TPartitionGuid;
begin
  PartitionType := Default(TPartitionType);
  Wanted := LowerCase(Trim(Text));
  for Index := 0 to High(TypeRows) do
    if TypeRows[Index].ShortName = Wanted then
    begin
      PartitionType := PartitionTypeAt(Index);
      Exit(True);
    end;
  if TextToGuid(Wanted, Guid) then
  begin
    for Index := 0 to High(TypeRows) do
      if GuidsAreEqual(GuidOf(TypeRows[Index].Guid), Guid) and (TypeRows[Index].GdiskCode <> 0) then
      begin
        PartitionType := PartitionTypeAt(Index);
        Exit(True);
      end;
    PartitionType.GptGuid := Guid;
    PartitionType.Description := GuidToText(Guid);
    Exit(True);
  end;
  if not ParseHex(Wanted, Value, DigitCount) then
    Exit(False);
  { Four digits: gdisk's code; one or two: an MBR byte. }
  if DigitCount = 4 then
  begin
    for Index := 0 to High(TypeRows) do
      if TypeRows[Index].GdiskCode = Value then
      begin
        PartitionType := PartitionTypeAt(Index);
        Exit(True);
      end;
    Exit(False);
  end;
  if (DigitCount > 2) or (Value = MbrTypeEmpty) then
    Exit(False);
  for Index := 0 to High(TypeRows) do
    if TypeRows[Index].MbrType = Value then
    begin
      PartitionType := PartitionTypeAt(Index);
      Exit(True);
    end;
  PartitionType.MbrType := Byte(Value);
  PartitionType.Description := DescribeMbrType(Byte(Value));
  Result := True;
end;

function FindRowOfGuid(constref Guid: TPartitionGuid): Integer;
var
  Index: Integer;
begin
  { The first row of a GUID is its main name (basic-data before fat32). }
  for Index := 0 to High(TypeRows) do
    if GuidsAreEqual(GuidOf(TypeRows[Index].Guid), Guid) then
      Exit(Index);
  Result := -1;
end;

function DescribeGptType(constref Guid: TPartitionGuid): string;
var
  Row: Integer;
begin
  Row := FindRowOfGuid(Guid);
  if Row >= 0 then
    Result := TypeRows[Row].Description
  else
    Result := GuidToText(Guid);
end;

function ShortNameOfGptType(constref Guid: TPartitionGuid): string;
var
  Row: Integer;
begin
  Row := FindRowOfGuid(Guid);
  if Row >= 0 then
    Result := TypeRows[Row].ShortName
  else
    Result := GuidToText(Guid);
end;

function DescribeMbrType(MbrType: Byte): string;
var
  Index: Integer;
begin
  for Index := 0 to High(TypeRows) do
    if (TypeRows[Index].MbrType = MbrType) and (MbrType <> 0) then
      Exit(TypeRows[Index].Description);
  for Index := 0 to High(MbrOnlyNames) do
    if MbrOnlyNames[Index].MbrType = MbrType then
      Exit(MbrOnlyNames[Index].Description);
  if MbrType = MbrTypeEmpty then
    Result := 'Empty'
  else
    Result := 'Type ' + IntToHex(MbrType, 2);
end;

function MbrTypeIsExtended(MbrType: Byte): Boolean;
begin
  Result := (MbrType = MbrTypeExtendedChs) or (MbrType = MbrTypeExtendedLba) or (MbrType = MbrTypeExtendedLinux);
end;

end.
