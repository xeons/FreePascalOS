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
  LPAT, the raw-to-temperature table of ACPI devices whose _TMP gives a
  raw reading (Intel's INT340x zones), as Linux 7.3.7's acpi_lpat.c:
  a package of an even count, at least 4, of integers in pairs
  (temperature, raw) (the temperature in tenths of a degree Celsius on
  these devices); a raw reading is the line between the two neighbouring
  pairs it lies between (either order), in integer arithmetic as Linux
  does it.
}
unit Firmware.AcpiLpat;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlValues;

const
  MaximumLpatPairs = 64;

type
  TAcpiLpatPair = record
    Temperature: LongInt;
    Raw: LongInt;
  end;

  TAcpiLpatTable = record
    Count: Integer;
    Pairs: array[0..MaximumLpatPairs - 1] of TAcpiLpatPair;
  end;

{ acpi_lpat_get_conversion_table from LPAT's value: False if it is not
  such a package (or longer than the table holds). }
function ParseAcpiLpat(const Value: TAmlValue; out Table: TAcpiLpatTable): Boolean;
{ acpi_lpat_raw_to_temp: False (Linux's -ENOENT) when Raw lies outside
  the table. }
function AcpiLpatRawToTemperature(constref Table: TAcpiLpatTable; Raw: LongInt; out Temperature: LongInt): Boolean;
{ acpi_lpat_temp_to_raw. }
function AcpiLpatTemperatureToRaw(constref Table: TAcpiLpatTable; Temperature: LongInt; out Raw: LongInt): Boolean;

implementation

function ParseAcpiLpat(const Value: TAmlValue; out Table: TAcpiLpatTable): Boolean;
var
  Index: LongWord;
  Count: LongWord;
  Element: PAmlValue;
begin
  Table.Count := 0;
  Result := False;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) then
    Exit;
  Count := Value.Package^.Count;
  if (Count mod 2 <> 0) or (Count < 4) or (Count div 2 > MaximumLpatPairs) then
    Exit;
  Index := 0;
  while Index < Count do
  begin
    Element := @Value.Package^.Elements[Index];
    if Element^.Kind <> AmlInteger then
      Exit;
    if Index mod 2 = 0 then
      Table.Pairs[Index div 2].Temperature := LongInt(Int64(Element^.Integer))
    else
      Table.Pairs[Index div 2].Raw := LongInt(Int64(Element^.Integer));
    Inc(Index);
  end;
  Table.Count := Count div 2;
  Result := True;
end;

function AcpiLpatRawToTemperature(constref Table: TAcpiLpatTable; Raw: LongInt; out Temperature: LongInt): Boolean;
var
  Index: Integer;
  DeltaTemperature, DeltaRaw: Int64;
begin
  Temperature := 0;
  Result := False;
  Index := 0;
  while Index < Table.Count - 1 do
  begin
    if ((Raw >= Table.Pairs[Index].Raw) and (Raw <= Table.Pairs[Index + 1].Raw)) or
       ((Raw <= Table.Pairs[Index].Raw) and (Raw >= Table.Pairs[Index + 1].Raw)) then
      Break;
    Inc(Index);
  end;
  if Index >= Table.Count - 1 then
    Exit;
  DeltaTemperature := Int64(Table.Pairs[Index + 1].Temperature) - Table.Pairs[Index].Temperature;
  DeltaRaw := Int64(Table.Pairs[Index + 1].Raw) - Table.Pairs[Index].Raw;
  if DeltaRaw = 0 then
  begin
    Temperature := Table.Pairs[Index].Temperature;
    Exit(True);
  end;
  { C's division truncates toward zero, as Pascal's div. }
  Temperature := LongInt(Table.Pairs[Index].Temperature + (Int64(Raw) - Table.Pairs[Index].Raw) *
    DeltaTemperature div DeltaRaw);
  Result := True;
end;

function AcpiLpatTemperatureToRaw(constref Table: TAcpiLpatTable; Temperature: LongInt; out Raw: LongInt): Boolean;
var
  Index: Integer;
  DeltaTemperature, DeltaRaw: Int64;
begin
  Raw := 0;
  Result := False;
  Index := 0;
  while Index < Table.Count - 1 do
  begin
    if (Temperature >= Table.Pairs[Index].Temperature) and (Temperature <= Table.Pairs[Index + 1].Temperature) then
      Break;
    Inc(Index);
  end;
  if Index >= Table.Count - 1 then
    Exit;
  DeltaTemperature := Int64(Table.Pairs[Index + 1].Temperature) - Table.Pairs[Index].Temperature;
  DeltaRaw := Int64(Table.Pairs[Index + 1].Raw) - Table.Pairs[Index].Raw;
  if DeltaTemperature = 0 then
  begin
    Raw := Table.Pairs[Index].Raw;
    Exit(True);
  end;
  Raw := LongInt(Table.Pairs[Index].Raw + (Int64(Temperature) - Table.Pairs[Index].Temperature) * DeltaRaw div
    DeltaTemperature);
  Result := True;
end;

end.
