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
  What Intel's Dynamic Platform and Thermal Framework devices give, as
  Linux 7.3.7 reads it (drivers/thermal/intel/int340x_thermal):
  - INT3400's IDSP: a package of 16-byte buffers, the policies the
    platform has, matched against int3400_thermal_uuids (any element
    that is no 16-byte buffer makes the whole list invalid);
  - _TRT, the thermal relationships ("RRNNNNNN": source, target,
    influence, sample period, four reserved) and _ART, the active ones
    (a revision, then "RRNNNNNNNNNNN": source, target, weight, the
    highest fan level at _AC0 to _AC9); an entry that does not match is
    left out ("is invalid, ignored"), the rest kept;
  - PPCC, the processor's power limits (a revision, then up to two
    packages of six integers: index, minimum and maximum in mW, the
    shortest and longest time window, the step);
  - the trip temperatures' range (acpi_trip_temp: 2180 to 4480 tenths
    of a kelvin, anything else is an invalid trip).
  Pure, over the interpreter's values (tools/AcpiPowerTest).
}
unit Firmware.DptfTables;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlValues,
  Firmware.AmlNamespace;

const
  Int3400UuidCount = 10;
  { int3400_thermal_uuids, in Linux's order (bit N of the bitmap). }
  Int3400Uuids: array[0..Int3400UuidCount - 1] of PChar = (
    '3A95C389-E4B8-4629-A526-C52C88626BAE',
    '42A441D6-AE6A-462b-A84B-4A8CE79027D3',
    '97C68AE7-15FA-499c-B8C9-5DA81D606E0A',
    '63BE270F-1C11-48FD-A6F7-3AF253FF3E2D',
    '5349962F-71E6-431D-9AE8-0A635B710AEE',
    '9E04115A-AE87-4D1C-9500-0F3E340BFE75',
    'F5A35014-C209-46A4-993A-EB56DE7530A1',
    '6ED722A7-9240-48A5-B479-31EEF723D7CF',
    '16CAF1B7-DD38-40ED-B1C1-1B8A1913D531',
    'BE84BABF-C4D4-403D-B495-3128FD44dAC1');
  Int3400UuidNames: array[0..Int3400UuidCount - 1] of PChar = ('active', 'passive_1', 'critical',
    'adaptive_performance', 'emergency_call_mode', 'passive_2', 'power_boss', 'virtual_sensor', 'cooling_mode',
    'hardware_duty_cycling');

  MaximumRelations = 32;
  TripMinimumDeciKelvin = 2180;
  TripMaximumDeciKelvin = 4480;
  MaximumPowerLimits = 2;

type
  TThermalRelation = record
    Source: PAmlNode;
    Target: PAmlNode;
    Influence: QWord;
    SamplePeriod: QWord;
  end;

  TActiveRelation = record
    Source: PAmlNode;
    Target: PAmlNode;
    Weight: QWord;
    MaximumLevels: array[0..9] of QWord;
  end;

  TThermalRelations = record
    Count: Integer;
    Ignored: Integer;
    Items: array[0..MaximumRelations - 1] of TThermalRelation;
  end;

  TActiveRelations = record
    Count: Integer;
    Ignored: Integer;
    Items: array[0..MaximumRelations - 1] of TActiveRelation;
  end;

  TProcessorPowerLimit = record
    Index: LongWord;
    MinimumMilliwatts: LongWord;
    MaximumMilliwatts: LongWord;
    ShortestMicroseconds: LongWord;
    LongestMicroseconds: LongWord;
    StepMilliwatts: LongWord;
  end;

  TProcessorPowerLimits = record
    Count: Integer;
    Limits: array[0..MaximumPowerLimits - 1] of TProcessorPowerLimit;
  end;

{ The bitmap of IDSP's known policies; False if IDSP is no package or an
  element is not a 16-byte buffer. }
function ParsePlatformPolicies(const Value: TAmlValue; out Bitmap: LongWord): Boolean;
{ The policy a 16-byte UUID is (little-endian first three fields, as
  guid_parse), or -1. }
function Int3400UuidIndex(Bytes: PByte): Integer;
{ False if _TRT is no package. Scope: where relative names are looked
  up (the INT3400 device). }
function ParseThermalRelations(const Value: TAmlValue; Scope: PAmlNode; out Relations: TThermalRelations): Boolean;
function ParseActiveRelations(const Value: TAmlValue; Scope: PAmlNode; out Relations: TActiveRelations): Boolean;
{ False if PPCC is no package, is empty, or a limit is not six integers. }
function ParseProcessorPowerLimits(const Value: TAmlValue; out Limits: TProcessorPowerLimits): Boolean;
function TripDeciKelvinIsValid(DeciKelvin: QWord): Boolean;

implementation

uses
  Firmware.WmiGuidBlocks;

function Int3400UuidIndex(Bytes: PByte): Integer;
var
  Index, Position: Integer;
  Guid: TWmiGuid;
  Same: Boolean;
begin
  for Index := 0 to Int3400UuidCount - 1 do
  begin
    if not ParseWmiGuid(Int3400Uuids[Index], Guid) then
      Continue;
    Same := True;
    for Position := 0 to 15 do
      if Guid[Position] <> Bytes[Position] then
        Same := False;
    if Same then
      Exit(Index);
  end;
  Result := -1;
end;

function ParsePlatformPolicies(const Value: TAmlValue; out Bitmap: LongWord): Boolean;
var
  Index: LongWord;
  Found: Integer;
begin
  Bitmap := 0;
  Result := False;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) then
    Exit;
  Index := 0;
  while Index < Value.Package^.Count do
  begin
    if (Value.Package^.Elements[Index].Kind <> AmlBuffer) or (ValueLength(Value.Package^.Elements[Index]) <> 16) then
    begin
      Bitmap := 0;
      Exit;
    end;
    Found := Int3400UuidIndex(ValueData(Value.Package^.Elements[Index]));
    if Found >= 0 then
      Bitmap := Bitmap or (LongWord(1) shl Found);
    Inc(Index);
  end;
  Result := True;
end;

{ "R": a reference to a named object (a node or a name to look up). }
function ReferenceNode(const Value: TAmlValue; Scope: PAmlNode): PAmlNode;
begin
  case Value.Kind of
    AmlNodeReference:
      Result := PAmlNode(Value.Node);
    AmlNamePath:
      begin
        if Value.Node <> nil then
          Scope := PAmlNode(Value.Node);
        Result := LookupNameString(Scope, Value.Bytes^.Data, Value.Bytes^.Length);
      end;
  else
    Result := nil;
  end;
end;

{ One entry of References references then Numbers integers. }
function ReadEntry(const Entry: TAmlValue; Scope: PAmlNode; Nodes: PPointer; Numbers: PQWord;
  NumberCount: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Entry.Kind <> AmlPackage) or (Entry.Package = nil) or (Entry.Package^.Count < LongWord(2 + NumberCount)) then
    Exit;
  for Index := 0 to 1 do
  begin
    Nodes[Index] := ReferenceNode(Entry.Package^.Elements[Index], Scope);
    if Nodes[Index] = nil then
      Exit;
  end;
  for Index := 0 to NumberCount - 1 do
  begin
    if Entry.Package^.Elements[2 + Index].Kind <> AmlInteger then
      Exit;
    Numbers[Index] := Entry.Package^.Elements[2 + Index].Integer;
  end;
  Result := True;
end;

function ParseThermalRelations(const Value: TAmlValue; Scope: PAmlNode; out Relations: TThermalRelations): Boolean;
var
  Index: LongWord;
  Nodes: array[0..1] of Pointer;
  Numbers: array[0..5] of QWord;
begin
  Relations.Count := 0;
  Relations.Ignored := 0;
  Result := (Value.Kind = AmlPackage) and (Value.Package <> nil);
  if not Result then
    Exit;
  Index := 0;
  while Index < Value.Package^.Count do
  begin
    if not ReadEntry(Value.Package^.Elements[Index], Scope, @Nodes[0], @Numbers[0], 6) then
      Inc(Relations.Ignored)
    else if Relations.Count < MaximumRelations then
    begin
      Relations.Items[Relations.Count].Source := PAmlNode(Nodes[0]);
      Relations.Items[Relations.Count].Target := PAmlNode(Nodes[1]);
      Relations.Items[Relations.Count].Influence := Numbers[0];
      Relations.Items[Relations.Count].SamplePeriod := Numbers[1];
      Inc(Relations.Count);
    end;
    Inc(Index);
  end;
end;

function ParseActiveRelations(const Value: TAmlValue; Scope: PAmlNode; out Relations: TActiveRelations): Boolean;
var
  Index: LongWord;
  Level: Integer;
  Nodes: array[0..1] of Pointer;
  Numbers: array[0..10] of QWord;
begin
  Relations.Count := 0;
  Relations.Ignored := 0;
  Result := (Value.Kind = AmlPackage) and (Value.Package <> nil);
  if not Result then
    Exit;
  { Element 0 is _ART's revision. }
  Index := 1;
  while Index < Value.Package^.Count do
  begin
    if not ReadEntry(Value.Package^.Elements[Index], Scope, @Nodes[0], @Numbers[0], 11) then
      Inc(Relations.Ignored)
    else if Relations.Count < MaximumRelations then
    begin
      Relations.Items[Relations.Count].Source := PAmlNode(Nodes[0]);
      Relations.Items[Relations.Count].Target := PAmlNode(Nodes[1]);
      Relations.Items[Relations.Count].Weight := Numbers[0];
      for Level := 0 to 9 do
        Relations.Items[Relations.Count].MaximumLevels[Level] := Numbers[1 + Level];
      Inc(Relations.Count);
    end;
    Inc(Index);
  end;
end;

function ParseProcessorPowerLimits(const Value: TAmlValue; out Limits: TProcessorPowerLimits): Boolean;
var
  Index, Field: Integer;
  Element: ^TAmlValue;
  Numbers: array[0..5] of LongWord;
begin
  Limits.Count := 0;
  Result := False;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) or (Value.Package^.Count = 0) then
    Exit;
  Index := 0;
  while (Index < Integer(Value.Package^.Count) - 1) and (Index < MaximumPowerLimits) do
  begin
    Element := @Value.Package^.Elements[Index + 1];
    if (Element^.Kind <> AmlPackage) or (Element^.Package = nil) or (Element^.Package^.Count <> 6) then
      Exit;
    { Linux takes the six as integers (u32 fields). }
    for Field := 0 to 5 do
      Numbers[Field] := LongWord(Element^.Package^.Elements[Field].Integer);
    Limits.Limits[Index].Index := Numbers[0];
    Limits.Limits[Index].MinimumMilliwatts := Numbers[1];
    Limits.Limits[Index].MaximumMilliwatts := Numbers[2];
    Limits.Limits[Index].ShortestMicroseconds := Numbers[3];
    Limits.Limits[Index].LongestMicroseconds := Numbers[4];
    Limits.Limits[Index].StepMilliwatts := Numbers[5];
    Inc(Limits.Count);
    Inc(Index);
  end;
  Result := True;
end;

function TripDeciKelvinIsValid(DeciKelvin: QWord): Boolean;
begin
  Result := (DeciKelvin >= TripMinimumDeciKelvin) and (DeciKelvin <= TripMaximumDeciKelvin);
end;

end.
