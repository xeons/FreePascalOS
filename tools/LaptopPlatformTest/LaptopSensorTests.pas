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
  The ambient light sensor: the Framework Laptop 16's sensor hub
  (FRMW0003, 32AC:001B) report descriptor as its boot log dumped it,
  parsed into the sensor's fields; its feature report turned on and
  off; inputs decoded to lux; and automatic brightness's curve,
  smoothing, dead band, steps and the user's offset.
}
unit LaptopSensorTests;

{$mode objfpc}{$H+}

interface

procedure TestSensors;

implementation

uses
  SysUtils,
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  AmbientBrightness,
  LaptopTestChecks;

const
  { \_SB_.I2CA.ECSH's report descriptor (296 bytes). }
  FrameworkSensorHubDescriptor: array[0..295] of Byte = (
    $05, $20, $09, $41, $A1, $00, $85, $03, $05, $20, $0A, $09, $03, $15, $00, $25,
    $02, $75, $08, $95, $01, $A1, $02, $0A, $30, $08, $0A, $31, $08, $0A, $32, $08,
    $B1, $00, $C0, $0A, $16, $03, $15, $00, $25, $05, $75, $08, $95, $01, $A1, $02,
    $0A, $40, $08, $0A, $41, $08, $0A, $42, $08, $0A, $43, $08, $0A, $44, $08, $0A,
    $45, $08, $B1, $00, $C0, $0A, $19, $03, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $50, $08, $0A, $51, $08, $0A, $52, $08, $0A, $53, $08, $0A, $54,
    $08, $0A, $55, $08, $B1, $00, $C0, $0A, $01, $02, $15, $00, $25, $06, $75, $08,
    $95, $01, $A1, $02, $0A, $00, $08, $0A, $01, $08, $0A, $02, $08, $0A, $03, $08,
    $0A, $04, $08, $0A, $05, $08, $0A, $06, $08, $B1, $00, $C0, $0A, $0E, $03, $15,
    $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $E4, $15, $00, $26, $10, $27, $75, $10, $95, $01, $55, $0E, $B1, $02, $0A, $D1,
    $24, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $34, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $05, $20,
    $0A, $01, $02, $15, $00, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $00, $08,
    $0A, $01, $08, $0A, $02, $08, $0A, $03, $08, $0A, $04, $08, $0A, $05, $08, $0A,
    $06, $08, $81, $00, $C0, $0A, $02, $02, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $10, $08, $0A, $11, $08, $0A, $12, $08, $0A, $13, $08, $0A, $14,
    $08, $0A, $15, $08, $81, $00, $C0, $0A, $D1, $04, $15, $00, $26, $FF, $FF, $55,
    $00, $75, $10, $95, $01, $81, $02, $C0);

procedure TestSensorFields(constref Sensor: TAmbientLightSensor);
begin
  Check(Sensor.Found, 'the ambient light sensor is found');
  CheckNumber(Sensor.ReportId, 3, 'its report id');
  Check(Sensor.UsesReportIds, 'report ids are used');
  CheckNumber(Sensor.FeatureBytes, 14, 'feature report bytes');
  CheckNumber(Sensor.InputBytes, 4, 'input report bytes');
  Check(Sensor.ConnectionType.Present and Sensor.ConnectionType.IsArray, 'connection type: a named array');
  CheckNumber(Sensor.ConnectionType.FirstSelector, $0830, 'connection type''s first selector');
  CheckNumber(Sensor.ReportingState.Field.BitOffset, 8, 'reporting state at bit 8');
  CheckNumber(Sensor.ReportingState.FirstSelector, ReportingStateNoEvents, 'reporting state''s first selector');
  CheckNumber(Sensor.PowerState.Field.BitOffset, 16, 'power state at bit 16');
  CheckNumber(Sensor.PowerState.FirstSelector, PowerStateUndefined, 'power state''s first selector');
  CheckNumber(Sensor.FeatureSensorState.Field.BitOffset, 24, 'feature sensor state at bit 24');
  Check(Sensor.ReportInterval.Present and not Sensor.ReportInterval.IsArray, 'report interval: a value');
  CheckNumber(Sensor.ReportInterval.Field.BitOffset, 32, 'report interval at bit 32');
  CheckNumber(Sensor.ReportInterval.Field.BitSize, 32, 'report interval: 32 bits');
  CheckNumber(Sensor.Sensitivity.Field.BitOffset, 64, 'sensitivity at bit 64');
  CheckNumber(Sensor.Sensitivity.Field.UnitExponent, -2, 'sensitivity in hundredths');
  CheckNumber(Sensor.Maximum.Field.BitOffset, 80, 'maximum at bit 80');
  CheckNumber(Sensor.Minimum.Field.BitOffset, 96, 'minimum at bit 96');
  CheckNumber(Sensor.InputSensorState.Field.BitOffset, 0, 'input sensor state at bit 0');
  CheckNumber(Sensor.InputEvent.Field.BitOffset, 8, 'input event at bit 8');
  CheckNumber(Sensor.Illuminance.Field.BitOffset, 16, 'illuminance at bit 16');
  CheckNumber(Sensor.Illuminance.Field.BitSize, 16, 'illuminance: 16 bits');
  CheckNumber(Sensor.Illuminance.Field.UnitExponent, 0, 'illuminance in lux');
  CheckNumber(SelectorValue(Sensor.PowerState, PowerStateFullPower), 1, 'D0 full power is value 1');
  CheckNumber(SelectorValue(Sensor.PowerState, PowerStatePowerOff), 5, 'D4 power off is value 5');
  CheckNumber(SelectorValue(Sensor.ReportingState, ReportingStateAllEvents), 1, 'all events is value 1');
  CheckNumber(SelectorValue(Sensor.ReportingState, $0846), -1, 'a selector past the range has no value');
  { What Linux writes (hid_sensor_parse_common_attributes forces the
    minimum to 1): the index plus 1, past the maximum for D4. }
  CheckNumber(OneBasedSelectorValue(Sensor.PowerState, PowerStateFullPower), 2, 'Linux''s D0 full power is 2');
  CheckNumber(OneBasedSelectorValue(Sensor.PowerState, PowerStatePowerOff), 6, 'Linux''s D4 power off is 6');
  CheckNumber(OneBasedSelectorValue(Sensor.ReportingState, ReportingStateAllEvents), 2, 'Linux''s all events is 2');
  CheckNumber(SelectorOfValue(Sensor.InputSensorState, 1), SensorStateReady, 'state value 1 is ready');
end;

procedure TestFeatureReport(constref Sensor: TAmbientLightSensor);
var
  Report: array[0..13] of Byte;
  Index: Integer;
begin
  { As the hub answered it: integrated, no events, D4 off, ready,
    interval 0. }
  for Index := 0 to High(Report) do
    Report[Index] := 0;
  Report[0] := 0;
  Report[2] := 5;
  Report[3] := 1;
  Check(PrepareSensorFeature(Sensor, @Report[0], SizeOf(Report), True, 100), 'turning on changes the report');
  CheckNumber(Report[1], 2, 'reporting state: all events (index 1 plus 1, as Linux)');
  CheckNumber(Report[2], 2, 'power state: D0 (index 1 plus 1, as Linux)');
  CheckNumber(Report[4] or (Report[5] shl 8), 100, 'interval: 100 ms');
  CheckNumber(Report[3], 1, 'the sensor state byte is left alone');
  Check(PrepareSensorFeature(Sensor, @Report[0], SizeOf(Report), False, 0), 'turning off changes the report');
  CheckNumber(Report[1], 1, 'reporting state: no events (index 0 plus 1)');
  CheckNumber(Report[2], 6, 'power state: D4 (index 5 plus 1, past the maximum as Linux writes it)');
  CheckNumber(Report[4], 100, 'turning off keeps the interval');
end;

procedure TestInputs(constref Sensor: TAmbientLightSensor);
var
  Input: array[0..3] of Byte;
  MilliLux: LongWord;
  State: Word;
begin
  { Ready, data updated, 345 lux. }
  Input[0] := 1;
  Input[1] := 3;
  Input[2] := $59;
  Input[3] := $01;
  Check(DecodeIlluminance(Sensor, @Input[0], 4, MilliLux, State), 'an input decodes');
  CheckNumber(MilliLux, 345000, '345 lux');
  CheckNumber(State, SensorStateReady, 'the sensor is ready');
  Input[2] := $FF;
  Input[3] := $FF;
  DecodeIlluminance(Sensor, @Input[0], 4, MilliLux, State);
  CheckNumber(MilliLux, 65535000, 'the field is unsigned (65535 lux)');
  Check(not DecodeIlluminance(Sensor, @Input[0], 3, MilliLux, State), 'a short input is refused');
  CheckNumber(ScaledThousandths(1234, -2), 12340, 'exponent -2: 12.34');
  CheckNumber(ScaledThousandths(7, 1), 70000, 'exponent 1: 70');
end;

procedure TestNoSensor;
const
  Mouse: array[0..23] of Byte = ($05, $01, $09, $02, $A1, $01, $09, $01, $A1, $00, $05, $09, $19, $01, $29,
    $03, $15, $00, $25, $01, $95, $03, $75, $01);
var
  Table: PHidFieldTable;
  Sensor: TAmbientLightSensor;
begin
  New(Table);
  BuildHidFieldTable(@Mouse[0], SizeOf(Mouse), Table^);
  Check(not FindAmbientLightSensor(Table^, Sensor), 'a mouse has no light sensor');
  Dispose(Table);
end;

procedure TestAutomaticBrightness;
var
  State: TAmbientBrightness;
  Level: LongWord;
  Moved: Boolean;
  Round: Integer;
begin
  CheckNumber(CurveLevel(0), 50, 'darkness: 5%');
  CheckNumber(CurveLevel(200000), 500, 'an office: 50%');
  CheckNumber(CurveLevel(125000), 400, 'between points: a straight line');
  CheckNumber(CurveLevel(10000000), 1000, 'daylight: full');
  ResetAmbientBrightness(State);
  Check(TakeAmbientReading(State, 200000, Level), 'the first reading sets the level');
  CheckNumber(Level, 500, 'at once');
  Check(not TakeAmbientReading(State, 230000, Level), 'a small change is not followed');
  Moved := False;
  for Round := 1 to 40 do
    if TakeAmbientReading(State, 3000000, Level) then
    begin
      Check(Level <= 1000, 'never above full');
      Moved := True;
    end;
  Check(Moved, 'a big change is followed');
  Check(State.Applied >= 1000 - AmbientDeadBand, Format('it gets near in steps (%d)', [State.Applied]));
  ResetAmbientBrightness(State);
  TakeAmbientReading(State, 200000, Level);
  Check(TakeAmbientReading(State, 3000000, Level), 'a jump moves');
  CheckNumber(Level, 550, 'by one step of 5%');
  NoteUserLevel(State, 300);
  Check(State.Offset < 0, 'the user''s darker choice is kept as an offset');
  ResetAmbientBrightness(State);
  TakeAmbientReading(State, 0, Level);
  NoteUserLevel(State, 0);
  for Round := 1 to 5 do
    TakeAmbientReading(State, 0, Level);
  Check(State.Applied >= AmbientLowestLevel, 'never below the lowest level');
end;

procedure TestSensors;
var
  Table: PHidFieldTable;
  Sensor: TAmbientLightSensor;
begin
  New(Table);
  Check(BuildHidFieldTable(@FrameworkSensorHubDescriptor[0], SizeOf(FrameworkSensorHubDescriptor), Table^),
    'the sensor hub descriptor parses');
  Check(FindAmbientLightSensor(Table^, Sensor), 'the sensor hub has an ambient light sensor');
  TestSensorFields(Sensor);
  TestFeatureReport(Sensor);
  TestInputs(Sensor);
  Dispose(Table);
  TestNoSensor;
  TestAutomaticBrightness;
end;

end.
