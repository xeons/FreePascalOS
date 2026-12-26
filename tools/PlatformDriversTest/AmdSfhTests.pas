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
  AMD's sensor fusion hub (Drivers.AmdSfhCore, Drivers.AmdSfhDescriptors):
  the command words of the MP2 (V1, V2) and SFH 1.1 as Linux's
  bitfields pack them, the responses, the sensor lists, the firmware's
  floats (amd_sfh_float_to_int, its values taken from the reference
  compiled on the host), the reports' sizes, and each sensor's
  descriptor read by the HID sensor hub's own parser (Drivers.HidSensors)
  with the reports the hub builds decoded through it.
}
unit AmdSfhTests;

{$mode objfpc}{$H+}

interface

procedure RunAmdSfhTests;

implementation

uses
  SysUtils,
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Drivers.AmdSfhCore,
  Drivers.AmdSfhDescriptors,
  PlatformTestChecks;

procedure TestCommands;
begin
  CheckNumber(Sfh11Command(SfhCommandEnableSensor, Sfh11LightIndex), $00010014, 'sfh1.1 start als');
  CheckNumber(Sfh11Command(SfhCommandDisableSensor, Sfh11PresenceIndex), $00010025, 'sfh1.1 stop hpd');
  CheckNumber(Sfh11Command(SfhCommandDisableSensor, $F), $0000002F, 'sfh1.1 stop all');
  CheckNumber(Mp2V2Command(SfhCommandEnableSensor, Mp2LightIndex, 200, True, Mp2MemoryUseC2pRegister), Int64($C8139011),
    'v2 start als');
  CheckNumber(Mp2V2Command(SfhCommandDisableSensor, Mp2AccelerometerIndex, 0, True, 0), $00001012, 'v2 stop accel');
  CheckNumber(Mp2V2Command(SfhCommandStopAllSensors, 0, 0, True, 0), $00000018, 'v2 stop all');
  CheckNumber(Mp2Command(SfhCommandEnableSensor, Mp2MagnetometerIndex, 200), $00C80201, 'v1 start mag');
  CheckNumber(Mp2CommandParameter, $00000041, 'v1 parameter');
end;

procedure TestResponses;
begin
  { 1.1: response 0, sensor 4, command 1. }
  Check(Sfh11ResponseMatches($00001400, Sfh11LightIndex, SfhCommandEnableSensor), 'sfh1.1 als enabled');
  Check(not Sfh11ResponseMatches($00001401, Sfh11LightIndex, SfhCommandEnableSensor), 'sfh1.1 error code');
  Check(not Sfh11ResponseMatches($00002400, Sfh11LightIndex, SfhCommandEnableSensor), 'sfh1.1 other command');
  Check(not Sfh11ResponseMatches($00001300, Sfh11LightIndex, SfhCommandEnableSensor), 'sfh1.1 other sensor');
  Check(Sfh11ResponseMatches($00001300, $FF, SfhCommandEnableSensor), 'sfh1.1 any sensor');
  { V2: response 4 (enabled) of sensor 19, status 0. }
  Check(Mp2V2ResponseMatches($00130040, Mp2LightIndex, SensorEnabled), 'v2 als enabled');
  Check(not Mp2V2ResponseMatches($00130041, Mp2LightIndex, SensorEnabled), 'v2 status bits');
  Check(not Mp2V2ResponseMatches($00120040, Mp2LightIndex, SensorEnabled), 'v2 other sensor');
  CheckNumber(Mp2V2ResponseCode($00000050), SensorDisabled, 'v2 code');
end;

procedure TestSensorLists;
var
  Sensors: array[0..15] of Byte;
  Count: LongInt;
begin
  { mp2_acs 0x00888072: V2, accel gyro mag op? (bits >> 4). }
  Count := Mp2SensorList((Mp2AccelerometerEnable or Mp2MagnetometerEnable or Mp2LightEnable or Mp2PresenceEnable or
    Mp2OperatingModeEnable) shl 4 or AmdV2Status, -1, @Sensors[0]);
  CheckNumber(Count, 5, 'mp2 count');
  CheckNumber(Sensors[0], Mp2AccelerometerIndex, 'mp2 first');
  CheckNumber(Sensors[1], Mp2MagnetometerIndex, 'mp2 second');
  CheckNumber(Sensors[2], Mp2OperatingModeIndex, 'mp2 op before als');
  CheckNumber(Sensors[3], Mp2LightIndex, 'mp2 als before hpd');
  CheckNumber(Sensors[4], Mp2PresenceIndex, 'mp2 hpd');
  Count := Mp2SensorList($FFFFFFFF, Mp2AccelerometerEnable or Mp2MagnetometerEnable, @Sensors[0]);
  CheckNumber(Count, 2, 'mp2 mask override');
  { SFH 1.1: accel, als, hpd and an index past HPD (ignored). }
  Count := Sfh11SensorList((1 shl 0) or (1 shl 3) or (1 shl 4) or (1 shl 5) or (1 shl 9), @Sensors[0]);
  CheckNumber(Count, 4, 'sfh1.1 count');
  CheckNumber(Sensors[1], Sfh11SraIndex, 'sfh1.1 sra');
  CheckNumber(Sensors[3], Sfh11PresenceIndex, 'sfh1.1 hpd');
  Check(Sfh11KindOf(Sfh11LightIndex) = SfhLight, 'sfh1.1 kind');
  Check(Sfh11KindOf(Sfh11SraIndex) = SfhOther, 'sfh1.1 sra kind');
  Check(Mp2KindOf(Mp2ColorIndex) = SfhLight, 'mp2 acs is a light');
  CheckNumber(SensorReportId(SfhCompass), 3, 'compass id');
end;

procedure TestFloats;
begin
  CheckNumber(SfhFloatToInteger($3F800000), 1, 'float 1.0');
  CheckNumber(SfhFloatToInteger($40200000), 3, 'float 2.5');
  CheckNumber(SfhFloatToInteger($BF19999A), -1, 'float -0.6');
  CheckNumber(SfhFloatToInteger($3ECCCCCD), 0, 'float 0.4');
  CheckNumber(SfhFloatToInteger($42F6E979), 123, 'float 123.456');
  CheckNumber(SfhFloatToInteger($4E6E6B28), 1000000000, 'float 1e9');
  CheckNumber(SfhFloatToInteger($C11CF5C3), -10, 'float -9.81');
  CheckNumber(SfhFloatToInteger($3F000000), 1, 'float 0.5');
  CheckNumber(SfhFloatToInteger($43AF6000), 351, 'float 350.75');
  CheckNumber(SfhFloatToInteger($3A83126F), 0, 'float 1e-3');
  CheckNumber(SfhFloatToInteger($C0200000), -3, 'float -2.5');
  CheckNumber(SfhFloatToInteger(0), 0, 'float 0');
end;

procedure TestReportSizes;
var
  Report: TSfhReport;
  Reading: TSfhReading;
begin
  FillChar(Reading, SizeOf(Reading), 0);
  CheckNumber(BuildSfhFeatureReport(SfhAccelerometer, 1, Report), 15, 'accel feature');
  CheckNumber(Report[1], 1, 'connection type');
  CheckNumber(Report[2], $41, 'reporting state');
  CheckNumber(Report[3], $51, 'power state');
  CheckNumber(Report[4], 5, 'sensor state');
  CheckNumber(Report[5], $50, 'interval');
  CheckNumber(Report[9], $7F, 'sensitivity');
  CheckNumber(Report[11], $80, 'maximum');
  CheckNumber(Report[13], $7F, 'minimum');
  CheckNumber(BuildSfhFeatureReport(SfhCompass, 3, Report), 21, 'mag feature');
  CheckNumber(BuildSfhFeatureReport(SfhLight, 4, Report), 15, 'als feature');
  CheckNumber(BuildSfhFeatureReport(SfhPresence, 5, Report), 9, 'hpd feature');
  CheckNumber(BuildSfhInputReport(SfhAccelerometer, 1, Reading, Report), 15, 'accel input');
  CheckNumber(Report[1], 2, 'input state');
  CheckNumber(Report[2], 4, 'input event');
  CheckNumber(BuildSfhInputReport(SfhGyroscope, 2, Reading, Report), 15, 'gyro input');
  CheckNumber(BuildSfhInputReport(SfhCompass, 3, Reading, Report), 19, 'mag input');
  CheckNumber(BuildSfhInputReport(SfhLight, 4, Reading, Report), 19, 'als input');
  CheckNumber(BuildSfhInputReport(SfhPresence, 5, Reading, Report), 4, 'hpd input');
end;

procedure TestReadings;
var
  Data: array[0..63] of Byte;
  Words: array[0..7] of LongWord;
  Reading: TSfhReading;
begin
  FillChar(Data, SizeOf(Data), 0);
  { The common data (16 bytes), then x, y, z: -9.81, 2.5, 350.75. }
  PLongWord(@Data[16])^ := $C11CF5C3;
  PLongWord(@Data[20])^ := $40200000;
  PLongWord(@Data[24])^ := $43AF6000;
  PLongWord(@Data[28])^ := 250;
  Sfh11Reading(SfhAccelerometer, @Data[0], False, 0, Reading);
  CheckNumber(Reading.Values[0], 0, 'accel x /100');
  CheckNumber(Reading.Values[2], 3, 'accel z /100');
  Sfh11Reading(SfhCompass, @Data[0], False, 0, Reading);
  CheckNumber(Reading.Values[3], 2, 'mag accuracy');
  { lux 350.75, the color values only with the feature. }
  PLongWord(@Data[16])^ := $43AF6000;
  PLongWord(@Data[20])^ := 5000;
  Sfh11Reading(SfhLight, @Data[0], False, 0, Reading);
  CheckNumber(Reading.Values[0], 351, 'lux');
  CheckNumber(Reading.Values[1], 0, 'no color');
  Sfh11Reading(SfhLight, @Data[0], True, 0, Reading);
  CheckNumber(Reading.Values[1], 5000, 'color temperature');
  Sfh11Reading(SfhPresence, nil, False, $02000000, Reading);
  CheckNumber(Reading.HumanPresence, 2, 'presence');
  Words[0] := LongWord(-9810);
  Words[1] := 2500;
  Words[2] := 400;
  Words[3] := 70000;
  Mp2Reading(SfhAccelerometer, Mp2AccelerometerIndex, @Words[0], -1, Reading);
  CheckNumber(Reading.Values[0], -9, 'mp2 accel x');
  CheckNumber(Reading.Values[2], 0, 'mp2 accel z');
  Mp2Reading(SfhCompass, Mp2MagnetometerIndex, @Words[0], -1, Reading);
  CheckNumber(Reading.Values[3], 4, 'mp2 accuracy (u16)');
  Mp2Reading(SfhLight, Mp2LightIndex, @Words[0], $18123, Reading);
  CheckNumber(Reading.Values[0], $0123, 'mp2 v2 lux register');
  Mp2Reading(SfhLight, Mp2ColorIndex, @Words[0], -1, Reading);
  CheckNumber(Reading.Values[1], 2500, 'mp2 acs color');
  Mp2Reading(SfhPresence, Mp2PresenceIndex, @Words[0], $05000000, Reading);
  CheckNumber(Reading.HumanPresence, 5, 'mp2 presence');
end;

procedure TestDescriptors;
var
  Table: THidFieldTable;
  List: THidSensorCollections;
  Light: TAmbientLightSensor;
  Accelerometer: TAccelerometerSensor;
  Report: TSfhReport;
  Reading: TSfhReading;
  Length: LongWord;
  MilliLux: LongWord;
  State: Word;
  Values: TAccelerationValues;
  Index: Integer;
begin
  CheckNumber(SizeOf(AmdSfhAccelerometerDescriptor), 345, 'accel descriptor');
  CheckNumber(SizeOf(AmdSfhGyroscopeDescriptor), 345, 'gyro descriptor');
  CheckNumber(SizeOf(AmdSfhCompassDescriptor), 414, 'compass descriptor');
  CheckNumber(SizeOf(AmdSfhLightDescriptor), 364, 'als descriptor');
  CheckNumber(SizeOf(AmdSfhPresenceDescriptor), 245, 'hpd descriptor');

  Check(BuildHidFieldTable(@AmdSfhLightDescriptor[0], SizeOf(AmdSfhLightDescriptor), Table), 'als parses');
  Check(FindAmbientLightSensor(Table, Light), 'als found by the hub');
  CheckNumber(Light.ReportId, ReportIdLight, 'als report id');
  Check(Light.UsesReportIds, 'als numbered');
  Length := BuildSfhFeatureReport(SfhLight, ReportIdLight, Report);
  CheckNumber(Light.FeatureBytes + 1, Length, 'als feature length matches the descriptor');
  FillChar(Reading, SizeOf(Reading), 0);
  Reading.Values[0] := 351;
  Length := BuildSfhInputReport(SfhLight, ReportIdLight, Reading, Report);
  Check(Light.InputBytes + 1 <= Length, 'als input covers the descriptor');
  Check(DecodeIlluminance(Light, @Report[1], Length - 1, MilliLux, State), 'als decodes');
  { The descriptor's unit exponent is -1 (0x0F): Linux's scale is 0.1
    too, so 351 reads as 35.1 lux there as here. }
  CheckNumber(MilliLux, 35100, 'als millilux');
  { HID_USAGE_SENSOR_STATE_READY_ENUM (2) with the states counted from
    0: "not available", which the hub's consumers ignore as Linux's. }
  CheckText(StrPas(SensorStateName(State)), 'not available', 'als state as sent');

  Check(BuildHidFieldTable(@AmdSfhAccelerometerDescriptor[0], SizeOf(AmdSfhAccelerometerDescriptor), Table),
    'accel parses');
  Check(ListHidSensorCollections(Table, List) >= 1, 'accel collection');
  Index := 0;
  while (Index < List.Count) and (List.Items[Index].Usage <> SensorTypeAccelerometer3D) do
    Inc(Index);
  Check(Index < List.Count, 'accel listed');
  if Index < List.Count then
  begin
    Check(FindAccelerometer(Table, List.Items[Index].Collection, Accelerometer), 'accel found by the hub');
    CheckNumber(BuildSfhFeatureReport(SfhAccelerometer, ReportIdAccelerometer, Report),
      Accelerometer.Common.FeatureBytes + 1, 'accel feature length matches the descriptor');
    Reading.Values[0] := -9;
    Reading.Values[1] := 1;
    Reading.Values[2] := 0;
    Length := BuildSfhInputReport(SfhAccelerometer, ReportIdAccelerometer, Reading, Report);
    CheckNumber(Accelerometer.Common.InputBytes + 1, Length, 'accel input length matches the descriptor');
    Check(DecodeAcceleration(Accelerometer, @Report[1], Length - 1, Values, State), 'accel decodes');
    CheckNumber(Values[0], -9, 'accel x decoded');
    CheckNumber(Values[1], 1, 'accel y decoded');
  end;
  Check(BuildHidFieldTable(@AmdSfhGyroscopeDescriptor[0], SizeOf(AmdSfhGyroscopeDescriptor), Table), 'gyro parses');
  Check(BuildHidFieldTable(@AmdSfhCompassDescriptor[0], SizeOf(AmdSfhCompassDescriptor), Table), 'compass parses');
  Check(BuildHidFieldTable(@AmdSfhPresenceDescriptor[0], SizeOf(AmdSfhPresenceDescriptor), Table), 'hpd parses');
end;

procedure RunAmdSfhTests;
begin
  TestCommands;
  TestResponses;
  TestSensorLists;
  TestFloats;
  TestReportSizes;
  TestReadings;
  TestDescriptors;
end;

end.
