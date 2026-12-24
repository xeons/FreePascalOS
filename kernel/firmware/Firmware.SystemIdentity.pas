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
  The machine as SMBIOS names it, for the drivers' DMI checks (Linux's
  dmi_check_system with DMI_SYS_VENDOR, DMI_PRODUCT_NAME and
  DMI_CHASSIS_TYPE): read once from the reported table, at passive
  level. DMI_MATCH is a substring match, DMI_EXACT_MATCH a whole one.
}
unit Firmware.SystemIdentity;

{$mode objfpc}

interface

const
  ChassisConvertible = 31;
  ChassisDetachable = 32;

type
  TSystemIdentity = record
    Known: Boolean;
    Vendor: array[0..63] of Char;
    Product: array[0..63] of Char;
    Version: array[0..63] of Char;
    { The low 7 bits of type 3's type byte; 0 if none. }
    ChassisType: Byte;
  end;

{ False if there is no SMBIOS table. }
function ReadSystemIdentity(out Identity: TSystemIdentity): Boolean;
{ Part occurs in Text (DMI_MATCH). }
function TextContains(Text, Part: PChar): Boolean;
{ Text is Whole (DMI_EXACT_MATCH). }
function TextIsExactly(Text, Whole: PChar): Boolean;
{ Linux's dmi_check_system for one entry: the vendor and product (and
  version, when not nil) found in the system's strings, exactly when
  Exact; nil parts are not checked. }
function SystemMatches(constref Identity: TSystemIdentity; Vendor, Product, Version: PChar; Exact: Boolean): Boolean;

implementation

uses
  Abi.SystemCalls,
  Firmware.SmbiosStrings,
  Firmware.ReportTables;

function TextContains(Text, Part: PChar): Boolean;
var
  Start, Index: Integer;
begin
  Result := False;
  if (Text = nil) or (Part = nil) then
    Exit;
  if Part[0] = #0 then
    Exit(True);
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
end;

function TextIsExactly(Text, Whole: PChar): Boolean;
var
  Index: Integer;
begin
  if (Text = nil) or (Whole = nil) then
    Exit(False);
  Index := 0;
  while (Whole[Index] <> #0) and (Text[Index] = Whole[Index]) do
    Inc(Index);
  Result := (Whole[Index] = #0) and (Text[Index] = #0);
end;

function PartMatches(Text, Part: PChar; Exact: Boolean): Boolean;
begin
  if Part = nil then
    Exit(True);
  if Exact then
    Result := TextIsExactly(Text, Part)
  else
    Result := TextContains(Text, Part);
end;

function SystemMatches(constref Identity: TSystemIdentity; Vendor, Product, Version: PChar; Exact: Boolean): Boolean;
begin
  Result := Identity.Known and PartMatches(@Identity.Vendor[0], Vendor, Exact) and
    PartMatches(@Identity.Product[0], Product, Exact) and PartMatches(@Identity.Version[0], Version, Exact);
end;

function ReadSystemIdentity(out Identity: TSystemIdentity): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Chassis: Byte;
begin
  Identity.Known := False;
  Identity.Vendor[0] := #0;
  Identity.Product[0] := #0;
  Identity.Version[0] := #0;
  Identity.ChassisType := 0;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit(False);
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField, @Identity.Vendor[0],
    SizeOf(Identity.Vendor));
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosProductNameField, @Identity.Product[0],
    SizeOf(Identity.Product));
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosProductVersionField, @Identity.Version[0],
    SizeOf(Identity.Version));
  if FindSmbiosByte(Table, Header.TableLength, SmbiosTypeChassis, SmbiosChassisTypeField, Chassis) then
    Identity.ChassisType := Chassis and $7F;
  Identity.Known := True;
  Result := True;
end;

end.
