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

  A 3D accelerometer (73h, and the gravity vector, 7Bh, which Linux's
  hid-sensor-accel-3d drives alike) has the same properties and its
  three axes as data (453h-455h, acceleration 452h with modifiers for
  its sensitivity). The hub's collections are listed as Linux's
  hid-sensor-hub does (sensor_hub_probe): every physical or application
  collection on the sensor page is one sensor, named HID-SENSOR-<usage>
  for its driver. The Acer Spin SP111-31's hub (MSFT1234, 6243:0001
  over I2C) has a 3D accelerometer (a physical collection, report 1:
  axes of 16 bits, unit exponent -3, no unit: g) and a custom sensor
  (E1h, report 2) Linux leaves to hid-sensor-custom.

  Plain Pascal (host tested by tools/LaptopPlatformTest with that
  descriptor and synthetic ones).
}
unit Drivers.HidSensors;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable;

const
  HidPageSensor = $20;

  { Sensor types (collections), as Linux's hid-sensor-ids.h has them. }
  SensorTypeCollection = $01;
  SensorTypeAmbientLight = $41;
  SensorTypeAccelerometer3D = $73;
  SensorTypeGravityVector = $7B;
  { HID-SENSOR-2000e1: hid-sensor-custom's. }
  SensorTypeOtherCustom = $E1;

  { Properties (HID_USAGE_SENSOR_PROP_*). }
  SensorPropertySensitivityAbsolute = $030F;
  SensorPropertySensitivityRelativePercent = $0311;
  SensorPropertyReportLatency = $031B;

  { Acceleration data (HID_USAGE_SENSOR_DATA_ACCELERATION and the
    axes). }
  SensorDataAcceleration = $0452;
  SensorDataAccelerationX = $0453;
  SensorDataAccelerationY = $0454;
  SensorDataAccelerationZ = $0455;

  { The modifier of absolute change sensitivity
    (HID_USAGE_SENSOR_DATA_MOD_CHANGE_SENSITIVITY_ABS). }
  SensorModifierSensitivityAbsolute = $1000;

  { Units (the Unit item's value, HID_USAGE_SENSOR_UNITS_*). }
  SensorUnitsNotSpecified = $00;
  SensorUnitsMetersPerSecondSquared = $11E0;
  SensorUnitsG = $1A;
  SensorUnitsMillisecond = $19;
  SensorUnitsSecond = $0110;

  MaximumHidSensors = 16;
  AccelerometerAxes = 3;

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

  { One sensor of a hub: its collection (physical or application, on
    the sensor page) and its type. }
  THidSensorCollection = record
    Usage: Word;
    Collection: Integer;
    Kind: Byte;
  end;

  THidSensorCollections = record
    Count: Integer;
    Items: array[0..MaximumHidSensors - 1] of THidSensorCollection;
  end;

  { The properties every sensor has (Linux's struct hid_sensor_common),
    in its feature report, and its state and event in its input. }
  TSensorCommonFields = record
    ReportId: Byte;
    UsesReportIds: Boolean;
    FeatureId: Byte;
    FeatureBytes: LongWord;
    InputBytes: LongWord;
    ConnectionType: TSensorField;
    ReportingState: TSensorField;
    PowerState: TSensorField;
    FeatureSensorState: TSensorField;
    ReportInterval: TSensorField;
    { Absolute (in the data's unit) and relative (percent). }
    SensitivityAbsolute: TSensorField;
    SensitivityRelative: TSensorField;
    ReportLatency: TSensorField;
    InputSensorState: TSensorField;
    InputEvent: TSensorField;
  end;

  TAccelerometerSensor = record
    Found: Boolean;
    { SensorTypeAccelerometer3D or SensorTypeGravityVector. }
    Usage: Word;
    Collection: Integer;
    Common: TSensorCommonFields;
    Axes: array[0..AccelerometerAxes - 1] of TSensorField;
    { in_accel_scale (IIO_VAL_INT_PLUS_NANO): Whole + Nano / 10^9 m/s^2
      a raw step. }
    ScaleWhole: LongInt;
    ScaleNano: LongInt;
  end;

  TAccelerationValues = array[0..AccelerometerAxes - 1] of LongInt;

{ Every sensor collection of the descriptor, in order (Linux's
  sensor_hub_probe: each physical or application collection, the hub's
  own 200001h collection included); its count. }
function ListHidSensorCollections(constref Table: THidFieldTable; out List: THidSensorCollections): Integer;
{ Whether the descriptor has a sensor this driver takes: an ambient
  light sensor or an accelerometer. }
function HasDrivenHidSensor(constref Table: THidFieldTable): Boolean;
{ Linux's names: the IIO device's ("als", "accel_3d", "gravity"), and
  for others the hub's cell name's type ("custom" for E1h); '' if none. }
function SensorIioName(Usage: Word): PChar;
{ An accelerometer's channel for Axis (0 x, 1 y, 2 z) as Linux's IIO
  names it: "accel_x" (IIO_ACCEL) for a 3D accelerometer, "gravity_x"
  (IIO_GRAVITY) for a gravity vector (hid-sensor-accel-3d's
  gravity_channels), so sysfs has in_gravity_x_raw and in_gravity_scale. }
function SensorAxisName(Usage: Word; Axis: Integer): PChar;

{ The accelerometer of collection Collection (one ListHidSensorCollections
  gave); False if it has no axis. }
function FindAccelerometer(constref Table: THidFieldTable; Collection: Integer;
  out Sensor: TAccelerometerSensor): Boolean;
{ The common properties of the sensor in Collection (Linux's
  hid_sensor_parse_common_attributes), with the sensitivity of
  SensitivityData when the sensor has no plain one. }
procedure FindCommonFields(constref Table: THidFieldTable; Collection: Integer; SensitivityData: Word;
  out Common: TSensorCommonFields);
{ As PrepareSensorFeature, for any sensor, the power and reporting
  states written as Linux's _hid_sensor_power_state writes them
  (OneBasedSelectorValue). }
function PrepareCommonFeature(constref Common: TSensorCommonFields; Report: PByte; Length: LongWord;
  TurnOn: Boolean; IntervalMilliseconds: LongWord): Boolean;
{ An input report's axes (raw, sign extended), and the sensor's state. }
function DecodeAcceleration(constref Sensor: TAccelerometerSensor; Report: PByte; Length: LongWord;
  out Values: TAccelerationValues; out State: Word): Boolean;
{ hid_sensor_format_scale: the scale of a sensor's datum with Units and
  Exponent (the unit_conversion table for SensorUsage, adjusted by the
  exponent); 1.0 when the table has no entry. }
procedure HidSensorScale(SensorUsage: Word; Units: LongWord; Exponent: ShortInt; out Whole, Nano: LongInt);
{ IIO_VAL_INT_PLUS_NANO as sysfs writes it ("0.009806650"). }
procedure FormatScaleNano(Whole, Nano: LongInt; Text: PChar; Capacity: LongWord);
{ A sensitivity's value (VTF: its size and unit exponent) as micro
  units: convert_from_vtf_format, the whole part times a million plus
  the micro part. }
function SensitivityMicro(constref Item: TSensorField; Raw: LongWord): Int64;

{ Looks for an ambient light sensor's collection and its fields; False
  if there is none or it has no illuminance input. }
function FindAmbientLightSensor(constref Table: THidFieldTable; out Sensor: TAmbientLightSensor): Boolean;

{ A named array's value for Selector (index plus logical minimum), -1 if
  the field has no such selector. }
function SelectorValue(constref Item: TSensorField; Selector: Word): LongInt;
{ The selector a named array's value stands for (0: none). }
function SelectorOfValue(constref Item: TSensorField; Value: LongInt): Word;
{ The value Linux writes for a power or reporting state selector: its
  index plus 1, whatever the field's logical minimum
  (hid_sensor_parse_common_attributes forces the minimum to 1: hubs
  made for Windows count them from 1), even past the field's logical
  maximum (hid_set_field checks no range for an unsigned field; a hub
  of six power states from 0 gets 6 for D4). -1 if the field has no
  such selector. }
function OneBasedSelectorValue(constref Item: TSensorField; Selector: Word): LongInt;

{ Changes a feature report (Report: its bytes after the id, Length) to
  turn the sensor on (full power, all events, IntervalMilliseconds when
  not 0) or off (no events, power off). False if it has no power or
  reporting state to set. The states are written as Linux writes them
  for every sensor (OneBasedSelectorValue: the index plus 1). }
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

function OneBasedSelectorValue(constref Item: TSensorField; Selector: Word): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if not Item.Present or not Item.IsArray or (Selector < Item.FirstSelector) then
    Exit;
  Index := LongInt(Selector) - LongInt(Item.FirstSelector);
  Result := Index + 1;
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

{ Power and reporting state on (D0, all events) or off (D4, no
  events), and the interval when turning on and not 0 (Linux's
  _hid_sensor_power_state; its interval is written apart, only once a
  client set one). }
function PrepareFeatureFields(constref PowerState, ReportingState, ReportInterval: TSensorField; Report: PByte;
  Length: LongWord; TurnOn: Boolean; IntervalMilliseconds: LongWord; OneBased: Boolean): Boolean;

  function ValueOf(constref Item: TSensorField; Selector: Word): LongInt;
  begin
    if OneBased then
      Result := OneBasedSelectorValue(Item, Selector)
    else
      Result := SelectorValue(Item, Selector);
  end;

var
  Value: LongInt;
begin
  Result := False;
  if TurnOn then
    Value := ValueOf(PowerState, PowerStateFullPower)
  else
    Value := ValueOf(PowerState, PowerStatePowerOff);
  if Value >= 0 then
  begin
    WriteFieldValue(PowerState.Field, Report, Length, Value);
    Result := True;
  end;
  if TurnOn then
    Value := ValueOf(ReportingState, ReportingStateAllEvents)
  else
    Value := ValueOf(ReportingState, ReportingStateNoEvents);
  if Value >= 0 then
  begin
    WriteFieldValue(ReportingState.Field, Report, Length, Value);
    Result := True;
  end;
  if TurnOn and (IntervalMilliseconds <> 0) and ReportInterval.Present then
    WriteFieldValue(ReportInterval.Field, Report, Length,
      LongInt(IntervalFieldValue(ReportInterval, IntervalMilliseconds)));
end;

function PrepareSensorFeature(constref Sensor: TAmbientLightSensor; Report: PByte; Length: LongWord;
  TurnOn: Boolean; IntervalMilliseconds: LongWord): Boolean;
begin
  Result := Sensor.Found and PrepareFeatureFields(Sensor.PowerState, Sensor.ReportingState, Sensor.ReportInterval,
    Report, Length, TurnOn, IntervalMilliseconds, True);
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

{ --- Every sensor of a hub ---------------------------------------------------- }

function ListHidSensorCollections(constref Table: THidFieldTable; out List: THidSensorCollections): Integer;
var
  Index: Integer;
  Kind: Byte;
begin
  ClearBytes(@List, SizeOf(List));
  for Index := 0 to Table.CollectionCount - 1 do
  begin
    Kind := Table.Collections[Index].Kind;
    if (Kind <> HidCollectionPhysical) and (Kind <> HidCollectionApplication) then
      Continue;
    if (Table.Collections[Index].Usage shr PageShift) <> HidPageSensor then
      Continue;
    if List.Count > High(List.Items) then
      Break;
    List.Items[List.Count].Usage := Word(Table.Collections[Index].Usage and $FFFF);
    List.Items[List.Count].Collection := Index;
    List.Items[List.Count].Kind := Kind;
    Inc(List.Count);
  end;
  Result := List.Count;
end;

function HasDrivenHidSensor(constref Table: THidFieldTable): Boolean;
var
  List: THidSensorCollections;
  Light: TAmbientLightSensor;
  Accelerometer: TAccelerometerSensor;
  Index: Integer;
begin
  if FindAmbientLightSensor(Table, Light) then
    Exit(True);
  ListHidSensorCollections(Table, List);
  for Index := 0 to List.Count - 1 do
    if FindAccelerometer(Table, List.Items[Index].Collection, Accelerometer) then
      Exit(True);
  Result := False;
end;

function SensorIioName(Usage: Word): PChar;
begin
  case Usage of
    SensorTypeAmbientLight: Result := 'als';
    SensorTypeAccelerometer3D: Result := 'accel_3d';
    SensorTypeGravityVector: Result := 'gravity';
    SensorTypeOtherCustom: Result := 'custom';
  else
    Result := '';
  end;
end;

function SensorAxisName(Usage: Word; Axis: Integer): PChar;
const
  AccelerationNames: array[0..AccelerometerAxes - 1] of PChar = ('accel_x', 'accel_y', 'accel_z');
  GravityNames: array[0..AccelerometerAxes - 1] of PChar = ('gravity_x', 'gravity_y', 'gravity_z');
begin
  if (Axis < 0) or (Axis >= AccelerometerAxes) then
    Exit('');
  if Usage = SensorTypeGravityVector then
    Result := GravityNames[Axis]
  else
    Result := AccelerationNames[Axis];
end;

{ Whether field Index is in the sensor collection Collection. }
function FieldInSensor(constref Table: THidFieldTable; Index, Collection: Integer): Boolean;
var
  Own: Integer;
begin
  Own := Table.Fields[Index].Collection;
  Result := (Own <> NoCollection) and CollectionIsWithin(Table, Own, Collection);
end;

{ A feature or input property: a named array (the logical collection's
  usage, Linux's field->logical) or a variable field with the usage. }
function FindProperty(constref Table: THidFieldTable; Collection: Integer; Kind: THidReportKind; Usage: Word;
  var Item: TSensorField): Boolean;
var
  Index: Integer;
  Field: THidFieldInfo;
begin
  Result := False;
  for Index := 0 to Table.FieldCount - 1 do
  begin
    if (Table.Fields[Index].Kind <> Kind) or not FieldInSensor(Table, Index, Collection) then
      Continue;
    Field := Table.Fields[Index];
    if (Field.Flags and HidFieldVariable) = 0 then
    begin
      if NamedArrayUsage(Table, Field) = Usage then
      begin
        TakeField(Item, Field, True);
        Exit(True);
      end;
    end
    else if Field.Usage = SensorUsage(Usage) then
    begin
      TakeField(Item, Field, False);
      Exit(True);
    end;
  end;
end;

procedure FindCommonFields(constref Table: THidFieldTable; Collection: Integer; SensitivityData: Word;
  out Common: TSensorCommonFields);
begin
  ClearBytes(@Common, SizeOf(Common));
  Common.UsesReportIds := Table.UsesReportIds;
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertyReportInterval, Common.ReportInterval);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertyReportingState, Common.ReportingState);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertyPowerState, Common.PowerState);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertyConnectionType, Common.ConnectionType);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertySensorState, Common.FeatureSensorState);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertySensitivityAbsolute, Common.SensitivityAbsolute);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertySensitivityRelativePercent,
    Common.SensitivityRelative);
  { No plain sensitivity: the data field's, by its modifier. }
  if (SensitivityData <> 0) and not Common.SensitivityAbsolute.Present then
    FindProperty(Table, Collection, HidFeatureReport, SensorModifierSensitivityAbsolute or SensitivityData,
      Common.SensitivityAbsolute);
  if (SensitivityData <> 0) and not Common.SensitivityRelative.Present then
    FindProperty(Table, Collection, HidFeatureReport, SensorModifierSensitivityRelative or SensitivityData,
      Common.SensitivityRelative);
  FindProperty(Table, Collection, HidFeatureReport, SensorPropertyReportLatency, Common.ReportLatency);
  FindProperty(Table, Collection, HidInputReport, SensorPropertySensorState, Common.InputSensorState);
  FindProperty(Table, Collection, HidInputReport, SensorPropertySensorEvent, Common.InputEvent);
  if Common.PowerState.Present then
    Common.FeatureId := Common.PowerState.Field.ReportId
  else if Common.ReportingState.Present then
    Common.FeatureId := Common.ReportingState.Field.ReportId;
  if Common.PowerState.Present or Common.ReportingState.Present then
    Common.FeatureBytes := HidReportBytes(Table, HidFeatureReport, Common.FeatureId);
end;

function FindAccelerometer(constref Table: THidFieldTable; Collection: Integer;
  out Sensor: TAccelerometerSensor): Boolean;
var
  Usage: Word;
  Axis: Integer;
begin
  ClearBytes(@Sensor, SizeOf(Sensor));
  Result := False;
  if (Collection < 0) or (Collection >= Table.CollectionCount) then
    Exit;
  if (Table.Collections[Collection].Usage shr PageShift) <> HidPageSensor then
    Exit;
  Usage := Word(Table.Collections[Collection].Usage and $FFFF);
  if (Usage <> SensorTypeAccelerometer3D) and (Usage <> SensorTypeGravityVector) then
    Exit;
  for Axis := 0 to AccelerometerAxes - 1 do
    if not FindProperty(Table, Collection, HidInputReport, SensorDataAccelerationX + Axis, Sensor.Axes[Axis]) then
      Exit;
  FindCommonFields(Table, Collection, SensorDataAcceleration, Sensor.Common);
  Sensor.Usage := Usage;
  Sensor.Collection := Collection;
  Sensor.Common.ReportId := Sensor.Axes[0].Field.ReportId;
  Sensor.Common.InputBytes := HidReportBytes(Table, HidInputReport, Sensor.Common.ReportId);
  if Sensor.Common.FeatureId = 0 then
    Sensor.Common.FeatureId := Sensor.Common.ReportId;
  HidSensorScale(Usage, Sensor.Axes[0].Field.UnitCode, Sensor.Axes[0].Field.UnitExponent, Sensor.ScaleWhole,
    Sensor.ScaleNano);
  Sensor.Found := True;
  Result := True;
end;

function PrepareCommonFeature(constref Common: TSensorCommonFields; Report: PByte; Length: LongWord;
  TurnOn: Boolean; IntervalMilliseconds: LongWord): Boolean;
begin
  Result := PrepareFeatureFields(Common.PowerState, Common.ReportingState, Common.ReportInterval, Report, Length,
    TurnOn, IntervalMilliseconds, True);
end;

function DecodeAcceleration(constref Sensor: TAccelerometerSensor; Report: PByte; Length: LongWord;
  out Values: TAccelerationValues; out State: Word): Boolean;
var
  Axis: Integer;
begin
  for Axis := 0 to AccelerometerAxes - 1 do
    Values[Axis] := 0;
  State := SensorStateUndefined;
  Result := False;
  if not Sensor.Found then
    Exit;
  for Axis := 0 to AccelerometerAxes - 1 do
    if not FieldFits(Sensor.Axes[Axis].Field, Length) then
      Exit;
  for Axis := 0 to AccelerometerAxes - 1 do
    Values[Axis] := ReadFieldValue(Sensor.Axes[Axis].Field, Report, Length);
  if Sensor.Common.InputSensorState.Present and FieldFits(Sensor.Common.InputSensorState.Field, Length) then
    State := SelectorOfValue(Sensor.Common.InputSensorState,
      ReadFieldValue(Sensor.Common.InputSensorState.Field, Report, Length));
  if State = 0 then
    State := SensorStateUndefined;
  Result := True;
end;

{ --- Scales (drivers/iio/common/hid-sensors/hid-sensor-attributes.c) --------- }

type
  TUnitConversion = record
    Usage: Word;
    Units: LongWord;
    ScaleWhole: LongInt;
    ScaleNano: LongInt;
  end;

const
  { The entries of unit_conversion for the sensors driven here. }
  UnitConversions: array[0..7] of TUnitConversion = (
    (Usage: SensorTypeAccelerometer3D; Units: SensorUnitsNotSpecified; ScaleWhole: 9; ScaleNano: 806650000),
    (Usage: SensorTypeAccelerometer3D; Units: SensorUnitsMetersPerSecondSquared; ScaleWhole: 1; ScaleNano: 0),
    (Usage: SensorTypeAccelerometer3D; Units: SensorUnitsG; ScaleWhole: 9; ScaleNano: 806650000),
    (Usage: SensorTypeGravityVector; Units: SensorUnitsNotSpecified; ScaleWhole: 9; ScaleNano: 806650000),
    (Usage: SensorTypeGravityVector; Units: SensorUnitsMetersPerSecondSquared; ScaleWhole: 1; ScaleNano: 0),
    (Usage: SensorTypeGravityVector; Units: SensorUnitsG; ScaleWhole: 9; ScaleNano: 806650000),
    (Usage: SensorTypeAmbientLight; Units: SensorUnitsNotSpecified; ScaleWhole: 1; ScaleNano: 0),
    (Usage: SensorTypeAmbientLight; Units: $01; ScaleWhole: 1; ScaleNano: 0));

function PowerOfTen(Exponent: Integer): LongInt;
begin
  Result := 1;
  while Exponent > 0 do
  begin
    Result := Result * 10;
    Dec(Exponent);
  end;
end;

{ adjust_exponent_nano. }
procedure AdjustExponentNano(out Value0, Value1: LongInt; Scale0, Scale1: LongInt; Exponent: Integer);
var
  Divisor: LongInt;
  Step: Integer;
  Digit: LongInt;
  Sum: LongInt;
  Remainder: LongInt;
begin
  if Exponent > 0 then
  begin
    Value0 := Scale0 * PowerOfTen(Exponent);
    Sum := 0;
    if Exponent > 9 then
    begin
      Value1 := 0;
      Exit;
    end;
    for Step := 0 to Exponent - 1 do
    begin
      Divisor := PowerOfTen(8 - Step);
      Digit := Scale1 div Divisor;
      Sum := Sum + PowerOfTen(Exponent - 1 - Step) * Digit;
      Scale1 := Scale1 mod Divisor;
    end;
    Value0 := Value0 + Sum;
    Value1 := Scale1 * PowerOfTen(Exponent);
  end
  else if Exponent < 0 then
  begin
    Exponent := -Exponent;
    if Exponent > 9 then
    begin
      Value0 := 0;
      Value1 := 0;
      Exit;
    end;
    Divisor := PowerOfTen(Exponent);
    Value0 := Scale0 div Divisor;
    Remainder := Scale0 mod Divisor;
    Sum := 0;
    for Step := 0 to 9 - Exponent - 1 do
    begin
      Divisor := PowerOfTen(8 - Step);
      Digit := Scale1 div Divisor;
      Sum := Sum + PowerOfTen(8 - Exponent - Step) * Digit;
      Scale1 := Scale1 mod Divisor;
    end;
    Value1 := Remainder * PowerOfTen(9 - Exponent) + Sum;
  end
  else
  begin
    Value0 := Scale0;
    Value1 := Scale1;
  end;
end;

procedure HidSensorScale(SensorUsage: Word; Units: LongWord; Exponent: ShortInt; out Whole, Nano: LongInt);
var
  Index: Integer;
begin
  Whole := 1;
  Nano := 0;
  for Index := 0 to High(UnitConversions) do
    if (UnitConversions[Index].Usage = SensorUsage) and (UnitConversions[Index].Units = Units) then
    begin
      AdjustExponentNano(Whole, Nano, UnitConversions[Index].ScaleWhole, UnitConversions[Index].ScaleNano,
        Exponent);
      Break;
    end;
end;

procedure AppendChar(Text: PChar; Capacity: LongWord; var Length: LongWord; Character: Char);
begin
  if Length + 1 < Capacity then
  begin
    Text[Length] := Character;
    Inc(Length);
  end;
  Text[Length] := #0;
end;

procedure AppendNumber(Text: PChar; Capacity: LongWord; var Length: LongWord; Value: QWord; Digits: Integer);
var
  Buffer: array[0..23] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Buffer[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until (Value = 0) and (Count >= Digits);
  while Count > 0 do
  begin
    Dec(Count);
    AppendChar(Text, Capacity, Length, Buffer[Count]);
  end;
end;

{ __iio_format_value's IIO_VAL_INT_PLUS_NANO: "-0.%09u" when only the
  fraction is negative, "%d.%09u" otherwise. }
function Magnitude(Value: LongInt): QWord;
begin
  if Value < 0 then
    Result := QWord(-Int64(Value))
  else
    Result := QWord(Value);
end;

procedure FormatScaleNano(Whole, Nano: LongInt; Text: PChar; Capacity: LongWord);
var
  Length: LongWord;
begin
  if Capacity = 0 then
    Exit;
  Length := 0;
  Text[0] := #0;
  if (Whole < 0) or (Nano < 0) then
    AppendChar(Text, Capacity, Length, '-');
  AppendNumber(Text, Capacity, Length, Magnitude(Whole), 1);
  AppendChar(Text, Capacity, Length, '.');
  AppendNumber(Text, Capacity, Length, Magnitude(Nano), 9);
end;

function SensitivityMicro(constref Item: TSensorField; Raw: LongWord): Int64;
var
  Size: Integer;
  Value: Int64;
  Negative: Boolean;
  Exponent: Integer;
  Divisor: Int64;
  Whole: Int64;
  Micro: Int64;
begin
  Result := 0;
  if not Item.Present then
    Exit;
  { convert_from_vtf_format: size in bytes, two's complement. }
  Size := Item.Field.BitSize div 8;
  if (Size <= 0) or (Size > 4) then
    Exit;
  Value := Int64(Raw) and ((Int64(1) shl (Size * 8)) - 1);
  Negative := (Value and (Int64(1) shl (Size * 8 - 1))) <> 0;
  if Negative then
    Value := (Int64(1) shl (Size * 8)) - Value;
  Exponent := Item.Field.UnitExponent;
  if Exponent >= 0 then
  begin
    Whole := Value * PowerOfTen(Exponent);
    Micro := 0;
  end
  else
  begin
    { split_micro_fraction. }
    Divisor := PowerOfTen(-Exponent);
    Whole := Value div Divisor;
    if -Exponent > 6 then
      Micro := (Value mod Divisor) div PowerOfTen(-Exponent - 6)
    else
      Micro := (Value mod Divisor) * PowerOfTen(6 + Exponent);
  end;
  Result := Whole * 1000000 + Micro;
  if Negative then
    Result := -Result;
end;

end.
