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
  HID sensors (the HID Usage Tables' Sensors page, 20h, as the HID Sensor
  Usages document 1.1 lays it out): finding an ambient light sensor's
  fields in a report descriptor already turned into a field table
  (Drivers.HidFieldTable), and reading and writing them.

  A sensor is a collection whose usage is the sensor's type (41h:
  ambient light). In it:
  - its properties, in a feature report: the reporting state (316h:
    which events it sends, selectors 840h-845h), the power state (319h:
    D0 full power 851h ... D4 off 855h), the sensor state (201h), the
    report interval (30Eh, milliseconds), and the data field's
    sensitivity, maximum and minimum (the data usage with a modifier
    in its top four bits: E000h change sensitivity in percent relative,
    2000h maximum, 3000h minimum);
  - its data, in an input report: the sensor state, the event (202h),
    and the illuminance (4D1h, lux scaled by the field's unit exponent).
  A property with selectors is a named array: a logical collection
  (A1 02) named by the property, holding the selector usages, and one
  array field whose value is the chosen selector's index plus the
  field's logical minimum. A plain property or datum is a variable
  field with its own usage.

  Turning a sensor on (as Linux's hid-sensor-hub and Windows' sensor
  class driver do): the feature report read, the power state set to D0
  and the reporting state to "all events", the interval set, written
  back; off: reporting "no events", power D4.

  The Framework Laptop 16's sensor hub (FRMW0003, 32AC:001B over I2C,
  in its embedded controller) has one: report 3, feature: connection
  type, reporting state, power state, sensor state, interval (32 bits),
  sensitivity, maximum, minimum; input: sensor state, event,
  illuminance (16 bits, lux).

  Plain Pascal (host tested by tools/LaptopPlatformTest with that
  descriptor).
}
unit Drivers.HidSensors;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable;

const
  HidPageSensor = $20;

  { Sensor types (collections). }
  SensorTypeAmbientLight = $41;

  { Properties. }
  SensorPropertyConnectionType = $0309;
  SensorPropertyReportInterval = $030E;
  SensorPropertyReportingState = $0316;
  SensorPropertyPowerState = $0319;
  SensorPropertySensorState = $0201;
  SensorPropertySensorEvent = $0202;

  { Data. }
  SensorDataIlluminance = $04D1;

  { Modifiers (the top four bits of a data usage). }
  SensorModifierMask = $F000;
  SensorModifierMaximum = $2000;
  SensorModifierMinimum = $3000;
  SensorModifierSensitivityRelative = $E000;

  { Selectors. }
  ReportingStateNoEvents = $0840;
  ReportingStateAllEvents = $0841;
  PowerStateUndefined = $0850;
  PowerStateFullPower = $0851;
  PowerStatePowerOff = $0855;
  SensorStateUndefined = $0800;
  SensorStateReady = $0801;
  SensorStateError = $0806;

type
  { One property or datum: its field, and for a named array the usage
    of its first selector (index 0). }
  TSensorField = record
    Present: Boolean;
    IsArray: Boolean;
    FirstSelector: Word;
    Field: THidFieldInfo;
  end;

  TAmbientLightSensor = record
    Found: Boolean;
    ReportId: Byte;
    UsesReportIds: Boolean;
    { Bytes of the feature and input reports, without the id. }
    FeatureBytes: LongWord;
    InputBytes: LongWord;
    ConnectionType: TSensorField;
    ReportingState: TSensorField;
    PowerState: TSensorField;
    FeatureSensorState: TSensorField;
    ReportInterval: TSensorField;
    Sensitivity: TSensorField;
    Maximum: TSensorField;
    Minimum: TSensorField;
    InputSensorState: TSensorField;
    InputEvent: TSensorField;
    Illuminance: TSensorField;
  end;

{ Looks for an ambient light sensor's collection and its fields; False
  if there is none or it has no illuminance input. }
function FindAmbientLightSensor(constref Table: THidFieldTable; out Sensor: TAmbientLightSensor): Boolean;

{ A named array's value for Selector (index plus logical minimum), -1 if
  the field has no such selector. }
function SelectorValue(constref Item: TSensorField; Selector: Word): LongInt;
{ The selector a named array's value stands for (0: none). }
function SelectorOfValue(constref Item: TSensorField; Value: LongInt): Word;

{ Changes a feature report (Report: its bytes after the id, Length) to
  turn the sensor on (full power, all events, IntervalMilliseconds when
  not 0) or off (no events, power off). False if it has no power or
  reporting state to set. }
function PrepareSensorFeature(constref Sensor: TAmbientLightSensor; Report: PByte; Length: LongWord;
  TurnOn: Boolean; IntervalMilliseconds: LongWord): Boolean;

{ Reads an input report (Report: its bytes after the id): the
  illuminance in thousandths of a lux (the field's unit exponent
  applied), and the sensor's state (a selector, SensorStateUndefined if
  it has no state field). False if the report is too short. }
function DecodeIlluminance(constref Sensor: TAmbientLightSensor; Report: PByte; Length: LongWord;
  out MilliLux: LongWord; out State: Word): Boolean;
{ A field's value scaled by its unit exponent, in thousandths. }
function ScaledThousandths(Raw: Int64; Exponent: ShortInt): Int64;
{ The name of a sensor state selector ("ready", "error", ...). }
function SensorStateName(State: Word): PChar;

implementation

{ Plain units (host tests too): no runtime fill routine. }
procedure ClearBytes(Target: Pointer; Count: PtrUInt);
var
  Index: PtrUInt;
begin
  for Index := 1 to Count do
    PByte(Target)[Index - 1] := 0;
end;


const
  PageShift = 16;

function SensorUsage(Usage: LongWord): LongWord;
begin
  Result := (LongWord(HidPageSensor) shl PageShift) or Usage;
end;

{ The usage of the named array's collection Field sits in, if that is
  a logical collection on the sensor page (0: none). }
function NamedArrayUsage(constref Table: THidFieldTable; constref Field: THidFieldInfo): LongWord;
var
  Collection: Integer;
begin
  Result := 0;
  Collection := Field.Collection;
  if (Collection < 0) or (Collection >= Table.CollectionCount) then
    Exit;
  if Table.Collections[Collection].Kind <> HidCollectionLogical then
    Exit;
  if (Table.Collections[Collection].Usage shr PageShift) <> HidPageSensor then
    Exit;
  Result := Table.Collections[Collection].Usage and $FFFF;
end;

procedure TakeField(var Item: TSensorField; constref Field: THidFieldInfo; IsArray: Boolean);
begin
  if Item.Present then
    Exit;
  Item.Present := True;
  Item.IsArray := IsArray;
  Item.Field := Field;
  if IsArray then
    Item.FirstSelector := Word(Field.Usage and $FFFF)
  else
    Item.FirstSelector := 0;
end;

procedure TakeFeature(var Sensor: TAmbientLightSensor; constref Table: THidFieldTable; constref Field: THidFieldInfo);
var
  Named: LongWord;
  Usage: LongWord;
begin
  if (Field.Flags and HidFieldVariable) = 0 then
  begin
    Named := NamedArrayUsage(Table, Field);
    case Named of
      SensorPropertyConnectionType: TakeField(Sensor.ConnectionType, Field, True);
      SensorPropertyReportingState: TakeField(Sensor.ReportingState, Field, True);
      SensorPropertyPowerState: TakeField(Sensor.PowerState, Field, True);
      SensorPropertySensorState: TakeField(Sensor.FeatureSensorState, Field, True);
    end;
    Exit;
  end;
  if (Field.Usage shr PageShift) <> HidPageSensor then
    Exit;
  Usage := Field.Usage and $FFFF;
  case Usage of
    SensorPropertyReportInterval: TakeField(Sensor.ReportInterval, Field, False);
    SensorModifierSensitivityRelative or SensorDataIlluminance: TakeField(Sensor.Sensitivity, Field, False);
    SensorModifierMaximum or SensorDataIlluminance: TakeField(Sensor.Maximum, Field, False);
    SensorModifierMinimum or SensorDataIlluminance: TakeField(Sensor.Minimum, Field, False);
  end;
end;

procedure TakeInput(var Sensor: TAmbientLightSensor; constref Table: THidFieldTable; constref Field: THidFieldInfo);
begin
  if (Field.Flags and HidFieldVariable) = 0 then
  begin
    case NamedArrayUsage(Table, Field) of
      SensorPropertySensorState: TakeField(Sensor.InputSensorState, Field, True);
      SensorPropertySensorEvent: TakeField(Sensor.InputEvent, Field, True);
    end;
    Exit;
  end;
  if Field.Usage = SensorUsage(SensorDataIlluminance) then
    TakeField(Sensor.Illuminance, Field, False);
end;

function FindAmbientLightSensor(constref Table: THidFieldTable; out Sensor: TAmbientLightSensor): Boolean;
var
  Index: Integer;
  SensorCollection: Integer;
  Found: Integer;
begin
  ClearBytes(@Sensor, SizeOf(Sensor));
  Found := NoCollection;
  for Index := 0 to Table.CollectionCount - 1 do
    if Table.Collections[Index].Usage = SensorUsage(SensorTypeAmbientLight) then
    begin
      Found := Index;
      Break;
    end;
  if Found = NoCollection then
    Exit(False);
  for Index := 0 to Table.FieldCount - 1 do
  begin
    SensorCollection := Table.Fields[Index].Collection;
    if (SensorCollection = NoCollection) or not CollectionIsWithin(Table, SensorCollection, Found) then
      Continue;
    case Table.Fields[Index].Kind of
      HidFeatureReport: TakeFeature(Sensor, Table, Table.Fields[Index]);
      HidInputReport: TakeInput(Sensor, Table, Table.Fields[Index]);
    end;
  end;
  if not Sensor.Illuminance.Present then
    Exit(False);
  Sensor.Found := True;
  Sensor.ReportId := Sensor.Illuminance.Field.ReportId;
  Sensor.UsesReportIds := Table.UsesReportIds;
  Sensor.InputBytes := HidReportBytes(Table, HidInputReport, Sensor.ReportId);
  if Sensor.PowerState.Present then
    Sensor.FeatureBytes := HidReportBytes(Table, HidFeatureReport, Sensor.PowerState.Field.ReportId)
  else if Sensor.ReportingState.Present then
    Sensor.FeatureBytes := HidReportBytes(Table, HidFeatureReport, Sensor.ReportingState.Field.ReportId);
  Result := True;
end;

function SelectorValue(constref Item: TSensorField; Selector: Word): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if not Item.Present or not Item.IsArray or (Selector < Item.FirstSelector) then
    Exit;
  Index := LongInt(Selector) - LongInt(Item.FirstSelector);
  if Int64(Index) + Item.Field.LogicalMinimum > Item.Field.LogicalMaximum then
    Exit;
  Result := Index + Item.Field.LogicalMinimum;
end;

function SelectorOfValue(constref Item: TSensorField; Value: LongInt): Word;
begin
  Result := 0;
  if not Item.Present or not Item.IsArray then
    Exit;
  if (Value < Item.Field.LogicalMinimum) or (Value > Item.Field.LogicalMaximum) then
    Exit;
  Result := Word(LongInt(Item.FirstSelector) + Value - Item.Field.LogicalMinimum);
end;

{ Milliseconds in the interval field's unit: the property is in
  milliseconds with exponent 0; another exponent scales it. }
function IntervalFieldValue(constref Item: TSensorField; Milliseconds: LongWord): Int64;
var
  Exponent: Integer;
begin
  Result := Milliseconds;
  Exponent := Item.Field.UnitExponent;
  while Exponent > 0 do
  begin
    Result := Result div 10;
    Dec(Exponent);
  end;
  while Exponent < 0 do
  begin
    Result := Result * 10;
    Inc(Exponent);
  end;
  if (Item.Field.LogicalMaximum > Item.Field.LogicalMinimum) and (Result > Item.Field.LogicalMaximum) then
    Result := Item.Field.LogicalMaximum;
  if Result < Item.Field.LogicalMinimum then
    Result := Item.Field.LogicalMinimum;
end;

function PrepareSensorFeature(constref Sensor: TAmbientLightSensor; Report: PByte; Length: LongWord;
  TurnOn: Boolean; IntervalMilliseconds: LongWord): Boolean;
var
  Value: LongInt;
begin
  Result := False;
  if not Sensor.Found then
    Exit;
  if TurnOn then
    Value := SelectorValue(Sensor.PowerState, PowerStateFullPower)
  else
    Value := SelectorValue(Sensor.PowerState, PowerStatePowerOff);
  if Value >= 0 then
  begin
    WriteFieldValue(Sensor.PowerState.Field, Report, Length, Value);
    Result := True;
  end;
  if TurnOn then
    Value := SelectorValue(Sensor.ReportingState, ReportingStateAllEvents)
  else
    Value := SelectorValue(Sensor.ReportingState, ReportingStateNoEvents);
  if Value >= 0 then
  begin
    WriteFieldValue(Sensor.ReportingState.Field, Report, Length, Value);
    Result := True;
  end;
  if TurnOn and (IntervalMilliseconds <> 0) and Sensor.ReportInterval.Present then
    WriteFieldValue(Sensor.ReportInterval.Field, Report, Length,
      LongInt(IntervalFieldValue(Sensor.ReportInterval, IntervalMilliseconds)));
end;

function ScaledThousandths(Raw: Int64; Exponent: ShortInt): Int64;
var
  Steps: Integer;
begin
  Result := Raw * 1000;
  Steps := Exponent;
  while Steps > 0 do
  begin
    Result := Result * 10;
    Dec(Steps);
  end;
  while Steps < 0 do
  begin
    Result := Result div 10;
    Inc(Steps);
  end;
end;

{ Whether the report holds the whole field. }
function FieldFits(constref Field: THidFieldInfo; Length: LongWord): Boolean;
begin
  Result := (QWord(Field.BitOffset) + Field.BitSize + 7) div 8 <= Length;
end;

function DecodeIlluminance(constref Sensor: TAmbientLightSensor; Report: PByte; Length: LongWord;
  out MilliLux: LongWord; out State: Word): Boolean;
var
  Raw: Int64;
  Scaled: Int64;
begin
  MilliLux := 0;
  State := SensorStateUndefined;
  Result := False;
  if not Sensor.Found or not FieldFits(Sensor.Illuminance.Field, Length) then
    Exit;
  Raw := ReadFieldValue(Sensor.Illuminance.Field, Report, Length);
  { Unsigned where the minimum is not negative. }
  if (Sensor.Illuminance.Field.LogicalMinimum >= 0) and (Raw < 0) then
    Raw := Raw and ((Int64(1) shl Sensor.Illuminance.Field.BitSize) - 1);
  Scaled := ScaledThousandths(Raw, Sensor.Illuminance.Field.UnitExponent);
  if Scaled < 0 then
    Scaled := 0;
  if Scaled > High(LongWord) then
    Scaled := High(LongWord);
  MilliLux := LongWord(Scaled);
  if Sensor.InputSensorState.Present and FieldFits(Sensor.InputSensorState.Field, Length) then
    State := SelectorOfValue(Sensor.InputSensorState,
      ReadFieldValue(Sensor.InputSensorState.Field, Report, Length));
  if State = 0 then
    State := SensorStateUndefined;
  Result := True;
end;

function SensorStateName(State: Word): PChar;
begin
  case State of
    $0800: Result := 'undefined';
    $0801: Result := 'ready';
    $0802: Result := 'not available';
    $0803: Result := 'no data';
    $0804: Result := 'initializing';
    $0805: Result := 'access denied';
    $0806: Result := 'error';
  else
    Result := 'unknown';
  end;
end;

end.
