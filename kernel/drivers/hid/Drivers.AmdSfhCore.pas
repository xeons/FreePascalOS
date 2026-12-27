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
  AMD's sensor fusion hub (drivers/hid/amd-sfh-hid: amd_sfh_pcie.c,
  amd_sfh_client.c, hid_descriptor/amd_sfh_hid_desc.c,
  sfh1_1/amd_sfh_init.c, amd_sfh_interface.c, amd_sfh_desc.c): what
  needs no hardware. The MP2's command words of each generation (MP2
  before V2, V2, SFH 1.1), their responses, the sensors a hub has, the
  firmware's floats, and the HID feature and input reports each sensor
  gives the HID sensor hub (the reports' layouts are
  amd_sfh_hid_desc.h's, packed).
}
unit Drivers.AmdSfhCore;

{$mode objfpc}
{$packrecords 1}

interface

const
  AmdVendorId = $1022;
  AmdMp2DeviceId = $15E4;
  AmdMp2V11DeviceId = $164A;
  AmdSfhMinimumBarSize = 128 * 1024;
  AmdSfhHidVendor = $1022;
  AmdSfhHidProduct = $0001;
  { BUS_AMD_SFH (uapi/linux/input.h). }
  AmdSfhBus = $20;
  AmdSfhMaximumHidDevices = 7;
  AmdSfhIdleLoopMilliseconds = 200;
  AmdSfhFirmwareMultiplier = 1000;
  AmdSfhIlluminanceMask = $7FFF;

  { Registers (amd_sfh_pcie.h, amd_sfh_common.h). }
  AmdC2pMessage0 = $10500;
  AmdC2pMessage1 = $10504;
  AmdC2pMessage2 = $10508;
  AmdP2cMessage3 = $1068C;
  AmdV2Status = $2;
  SensorDiscoveryStatusMask = $38;
  SensorDiscoveryStatusShift = 3;

  SensorEnabled = 4;
  SensorDisabled = 5;
  { enum cmd_id. }
  SfhCommandNoOp = 0;
  SfhCommandEnableSensor = 1;
  SfhCommandDisableSensor = 2;
  SfhCommandStopAllSensors = 8;

  { The MP2's sensor indexes (enum sensor_idx, HPD_IDX, ACS_IDX). }
  Mp2AccelerometerIndex = 0;
  Mp2GyroscopeIndex = 1;
  Mp2MagnetometerIndex = 2;
  Mp2OperatingModeIndex = 15;
  Mp2PresenceIndex = 16;
  Mp2LightIndex = 19;
  Mp2ColorIndex = 22;
  { Their bits in the active control status (after >> 4). }
  Mp2AccelerometerEnable = 1 shl 0;
  Mp2GyroscopeEnable = 1 shl 1;
  Mp2MagnetometerEnable = 1 shl 2;
  Mp2OperatingModeEnable = 1 shl 15;
  Mp2PresenceEnable = 1 shl 16;
  Mp2LightEnable = 1 shl 19;
  Mp2ColorEnable = 1 shl 22;
  Mp2MemoryUseDram = 0;
  Mp2MemoryUseC2pRegister = 1;

  { SFH 1.1 (sfh1_1/amd_sfh_interface.h: enum sensor_index). }
  Sfh11AccelerometerIndex = 0;
  Sfh11GyroscopeIndex = 1;
  Sfh11MagnetometerIndex = 2;
  Sfh11SraIndex = 3;
  Sfh11LightIndex = 4;
  Sfh11PresenceIndex = 5;
  Sfh11MaximumIndex = 15;
  Sfh11SensorDataSize = 256;
  Sfh11StaticMemory = 1024;
  Sfh11SensorDataOffset = Sfh11StaticMemory;
  Sfh11BaseInfoSize = 96;
  Sfh11MemorySize = 128 * 1024;

  { The sensors' report ids (the descriptors' Report ID items). }
  ReportIdAccelerometer = 1;
  ReportIdGyroscope = 2;
  ReportIdCompass = 3;
  ReportIdLight = 4;
  ReportIdPresence = 5;

type
  TSfhSensorKind = (SfhAccelerometer, SfhGyroscope, SfhCompass, SfhLight, SfhPresence, SfhOther);

  TSfhCommonFeature = record
    ReportId: Byte;
    ConnectionType: Byte;
    ReportState: Byte;
    PowerState: Byte;
    SensorState: Byte;
    ReportInterval: LongWord;
  end;

  TSfhCommonInput = record
    ReportId: Byte;
    SensorState: Byte;
    EventType: Byte;
  end;

  TSfhSensitivityFeature = record
    Common: TSfhCommonFeature;
    ChangeSensitivity: Word;
    SensitivityMaximum: SmallInt;
    SensitivityMinimum: SmallInt;
  end;

  TSfhCompassFeature = record
    Common: TSfhCommonFeature;
    HeadingChangeSensitivity: Word;
    HeadingMinimum: SmallInt;
    HeadingMaximum: SmallInt;
    FluxChangeSensitivity: Word;
    FluxMinimum: SmallInt;
    FluxMaximum: SmallInt;
  end;

  TSfhThreeAxisInput = record
    Common: TSfhCommonInput;
    X: LongInt;
    Y: LongInt;
    Z: LongInt;
  end;

  TSfhCompassInput = record
    Common: TSfhCommonInput;
    X: LongInt;
    Y: LongInt;
    Z: LongInt;
    Accuracy: LongInt;
  end;

  TSfhLightInput = record
    Common: TSfhCommonInput;
    Illuminance: LongInt;
    ColorTemperature: LongInt;
    ChromaticityX: LongInt;
    ChromaticityY: LongInt;
  end;

  TSfhPresenceInput = record
    Common: TSfhCommonInput;
    HumanPresence: Byte;
  end;

  { What a sensor's input report is made of. }
  TSfhReading = record
    Values: array[0..3] of LongInt;
    HumanPresence: Byte;
  end;

const
  SfhReportCapacity = 32;

type
  TSfhReport = array[0..SfhReportCapacity - 1] of Byte;

{ The MP2's (V1 and V2) sensors from its active control status, or a
  mask (amd_sfh.sensor_mask, a DMI override; -1 none). }
function Mp2SensorList(ActiveControl: LongWord; MaskOverride: LongInt; Sensors: PByte): LongInt;
{ SFH 1.1's from its base information's sensor list (bits 0 .. 15). }
function Sfh11SensorList(SensorBits: LongWord; Sensors: PByte): LongInt;
function Mp2KindOf(Index: Byte): TSfhSensorKind;
function Sfh11KindOf(Index: Byte): TSfhSensorKind;
function SensorReportId(Kind: TSfhSensorKind): Byte;
function SensorKindName(Kind: TSfhSensorKind): PChar;
{ The command words. }
function Mp2Command(Command, Sensor: Byte; Period: Word): LongWord;
function Mp2CommandParameter: LongWord;
function Mp2V2Command(Command, Sensor: Byte; Period: Byte; InterruptDisable: Boolean; MemoryType: Byte): LongWord;
function Sfh11Command(Command, Sensor: Byte): LongWord;
{ Whether a response answers: V2's wait for Status (SensorEnabled,
  SensorDisabled) of Sensor ($FF any); 1.1's for Command of Sensor. }
function Mp2V2ResponseMatches(Response: LongWord; Sensor: Byte; Status: LongWord): Boolean;
function Mp2V2ResponseCode(Response: LongWord): LongWord;
function Sfh11ResponseMatches(Response: LongWord; Sensor: Byte; Command: LongWord): Boolean;
{ amd_sfh_float_to_int. }
function SfhFloatToInteger(Value: LongWord): LongInt;
{ The feature report of Kind with ReportId: its length. }
function BuildSfhFeatureReport(Kind: TSfhSensorKind; ReportId: Byte; out Report: TSfhReport): LongWord;
function BuildSfhInputReport(Kind: TSfhSensorKind; ReportId: Byte; constref Reading: TSfhReading;
  out Report: TSfhReport): LongWord;
{ Readings: the MP2's from its DMA buffer's words (V2's light from
  C2P_MSG5 when LightRegister >= 0), SFH 1.1's from the sensor's
  record in the firmware's memory. }
procedure Mp2Reading(Kind: TSfhSensorKind; Index: Byte; Words: PLongWord; LightRegister: Int64;
  out Reading: TSfhReading);
procedure Sfh11Reading(Kind: TSfhSensorKind; Data: PByte; ColorFeature: Boolean; PresenceRegister: LongWord;
  out Reading: TSfhReading);

implementation

uses
  Runtime.Memory;

const
  ReportingStateAllEvents = $41;
  PowerStateD0FullPower = $51;
  DefaultReportInterval = $50;
  DefaultMinimum = $7F;
  DefaultMaximum = $80;
  DefaultSensitivity = $7F;
  ConnectionPcIntegrated = $01;
  SensorStateReady = $02;
  SensorStateInitializing = $05;
  EventDataUpdated = $04;
  { struct sfh_common_data: timestamp, intr_cnt, the state word. }
  Sfh11CommonDataSize = 16;

function Mp2SensorList(ActiveControl: LongWord; MaskOverride: LongInt; Sensors: PByte): LongInt;
var
  Active: LongWord;
begin
  if MaskOverride >= 0 then
    Active := LongWord(MaskOverride)
  else
    Active := ActiveControl shr 4;
  Result := 0;
  if (Active and Mp2AccelerometerEnable) <> 0 then begin Sensors[Result] := Mp2AccelerometerIndex; Inc(Result); end;
  if (Active and Mp2GyroscopeEnable) <> 0 then begin Sensors[Result] := Mp2GyroscopeIndex; Inc(Result); end;
  if (Active and Mp2MagnetometerEnable) <> 0 then begin Sensors[Result] := Mp2MagnetometerIndex; Inc(Result); end;
  if (Active and Mp2OperatingModeEnable) <> 0 then begin Sensors[Result] := Mp2OperatingModeIndex; Inc(Result); end;
  if (Active and Mp2LightEnable) <> 0 then begin Sensors[Result] := Mp2LightIndex; Inc(Result); end;
  if (Active and Mp2PresenceEnable) <> 0 then begin Sensors[Result] := Mp2PresenceIndex; Inc(Result); end;
  if (Active and Mp2ColorEnable) <> 0 then begin Sensors[Result] := Mp2ColorIndex; Inc(Result); end;
end;

function Sfh11SensorList(SensorBits: LongWord; Sensors: PByte): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Sfh11MaximumIndex - 1 do
    case Index of
      Sfh11AccelerometerIndex, Sfh11GyroscopeIndex, Sfh11MagnetometerIndex, Sfh11SraIndex, Sfh11LightIndex,
      Sfh11PresenceIndex:
        if (SensorBits and (LongWord(1) shl Index)) <> 0 then
        begin
          Sensors[Result] := Index;
          Inc(Result);
        end;
    end;
end;

function Mp2KindOf(Index: Byte): TSfhSensorKind;
begin
  case Index of
    Mp2AccelerometerIndex: Result := SfhAccelerometer;
    Mp2GyroscopeIndex: Result := SfhGyroscope;
    Mp2MagnetometerIndex: Result := SfhCompass;
    Mp2LightIndex, Mp2ColorIndex: Result := SfhLight;
    Mp2PresenceIndex: Result := SfhPresence;
  else
    Result := SfhOther;
  end;
end;

function Sfh11KindOf(Index: Byte): TSfhSensorKind;
begin
  case Index of
    Sfh11AccelerometerIndex: Result := SfhAccelerometer;
    Sfh11GyroscopeIndex: Result := SfhGyroscope;
    Sfh11MagnetometerIndex: Result := SfhCompass;
    Sfh11LightIndex: Result := SfhLight;
    Sfh11PresenceIndex: Result := SfhPresence;
  else
    Result := SfhOther;
  end;
end;

function SensorReportId(Kind: TSfhSensorKind): Byte;
begin
  case Kind of
    SfhAccelerometer: Result := ReportIdAccelerometer;
    SfhGyroscope: Result := ReportIdGyroscope;
    SfhCompass: Result := ReportIdCompass;
    SfhLight: Result := ReportIdLight;
    SfhPresence: Result := ReportIdPresence;
  else
    Result := 0;
  end;
end;

function SensorKindName(Kind: TSfhSensorKind): PChar;
begin
  case Kind of
    SfhAccelerometer: Result := 'accelerometer';
    SfhGyroscope: Result := 'gyroscope';
    SfhCompass: Result := 'magnetometer';
    SfhLight: Result := 'ALS';
    SfhPresence: Result := 'HPD';
  else
    Result := 'unknown sensor type';
  end;
end;

function Mp2Command(Command, Sensor: Byte; Period: Word): LongWord;
begin
  { union sfh_cmd_base's s: cmd_id 8, sensor_id 8, period 16. }
  Result := LongWord(Command) or (LongWord(Sensor) shl 8) or (LongWord(Period) shl 16);
end;

function Mp2CommandParameter: LongWord;
begin
  { buf_layout 1, buf_length 16. }
  Result := 1 or (16 shl 2);
end;

function Mp2V2Command(Command, Sensor: Byte; Period: Byte; InterruptDisable: Boolean; MemoryType: Byte): LongWord;
begin
  { cmd_v2: cmd_id 4, intr_disable 1, rsvd 3, length 7, mem_type 1,
    sensor_id 8, period 8; the length is 16 (stop all: 0). }
  Result := (LongWord(Command) and $F) or (LongWord(Ord(InterruptDisable)) shl 4) or
    (LongWord(MemoryType and 1) shl 15) or (LongWord(Sensor) shl 16) or (LongWord(Period) shl 24);
  if Command <> SfhCommandStopAllSensors then
    Result := Result or (LongWord(16) shl 8);
end;

function Sfh11Command(Command, Sensor: Byte): LongWord;
begin
  { sensor_id 4, cmd_id 4, sub_cmd_id 8, sub_cmd_value 12, rsvd 3,
    intr_disable 1 (0). Stop all: sensor 0xf and no sub-command value. }
  Result := (LongWord(Sensor) and $F) or ((LongWord(Command) and $F) shl 4);
  if Sensor <> $F then
    Result := Result or (LongWord(1) shl 16);
end;

function Mp2V2ResponseMatches(Response: LongWord; Sensor: Byte; Status: LongWord): Boolean;
begin
  { response_v2: status 2, out_in_c2p 1, rsvd 1, response 4, sub_cmd 8,
    sensor_id 6. }
  Result := (((Response shr 4) and $F) = Status) and ((Response and 3) = 0) and
    ((Sensor = $FF) or (((Response shr 16) and $3F) = Sensor));
end;

function Mp2V2ResponseCode(Response: LongWord): LongWord;
begin
  Result := (Response shr 4) and $F;
end;

function Sfh11ResponseMatches(Response: LongWord; Sensor: Byte; Command: LongWord): Boolean;
begin
  { response 8, sensor_id 4, cmd_id 4. }
  Result := ((Response and $FF) = 0) and (((Response shr 12) and $F) = Command) and
    ((Sensor = $FF) or (((Response shr 8) and $F) = Sensor));
end;

function SfhFloatToInteger(Value: LongWord): LongInt;
var
  Fraction, Shift, Mantissa, Sign, Exponent, ZeroPrefix: LongInt;
  Whole: LongWord;
begin
  {$push}{$R-}{$Q-}
  Mantissa := LongInt(Value and $7FFFFF);
  if (Value and $80000000) <> 0 then
    Sign := -1
  else
    Sign := 1;
  Exponent := LongInt((Value and $7FFFFFFF) shr 23);
  if (Exponent = 0) and (Mantissa = 0) then
    Exit(0);
  Dec(Exponent, 127);
  if Exponent < 0 then
  begin
    Exponent := -Exponent;
    if Exponent >= 32 then
      Exit(0);
    ZeroPrefix := LongInt(((QWord($800000 + Mantissa) * 100) shr 23) shr Exponent);
    if ZeroPrefix >= 50 then
      Exit(Sign)
    else
      Exit(0);
  end;
  Shift := 23 - Exponent;
  if (Shift >= 32) or (Shift <= -32) then
    Exit(0);
  if Shift < 0 then
  begin
    Shift := -Shift;
    Whole := (LongWord(1) shl Exponent) + (LongWord(Mantissa) shl Shift);
    Shift := 0;
  end
  else
    Whole := (LongWord(1) shl Exponent) + (LongWord(Mantissa) shr Shift);
  if Shift = 0 then
    Fraction := 0
  else
    Fraction := Mantissa and LongInt((LongWord(1) shl Shift) - 1);
  { int arithmetic, as the reference's. }
  if (((Fraction * 100) shr Shift) >= 50) then
    Result := Sign * LongInt(Whole + 1)
  else
    Result := Sign * LongInt(Whole);
  {$pop}
end;

procedure CommonFeature(var Common: TSfhCommonFeature; ReportId: Byte);
begin
  Common.ReportId := ReportId;
  Common.ConnectionType := ConnectionPcIntegrated;
  Common.ReportState := ReportingStateAllEvents;
  Common.PowerState := PowerStateD0FullPower;
  Common.SensorState := SensorStateInitializing;
  Common.ReportInterval := DefaultReportInterval;
end;

procedure CommonInput(var Common: TSfhCommonInput; ReportId: Byte);
begin
  Common.ReportId := ReportId;
  Common.SensorState := SensorStateReady;
  Common.EventType := EventDataUpdated;
end;

function BuildSfhFeatureReport(Kind: TSfhSensorKind; ReportId: Byte; out Report: TSfhReport): LongWord;
var
  Sensitivity: TSfhSensitivityFeature;
  Compass: TSfhCompassFeature;
  Common: TSfhCommonFeature;
begin
  FillMemory(@Report, SizeOf(Report), 0);
  Result := 0;
  case Kind of
    SfhAccelerometer, SfhGyroscope, SfhLight:
      begin
        FillMemory(@Sensitivity, SizeOf(Sensitivity), 0);
        CommonFeature(Sensitivity.Common, ReportId);
        Sensitivity.ChangeSensitivity := DefaultSensitivity;
        Sensitivity.SensitivityMinimum := DefaultMinimum;
        Sensitivity.SensitivityMaximum := DefaultMaximum;
        CopyMemory(@Report[0], @Sensitivity, SizeOf(Sensitivity));
        Result := SizeOf(Sensitivity);
      end;
    SfhCompass:
      begin
        FillMemory(@Compass, SizeOf(Compass), 0);
        CommonFeature(Compass.Common, ReportId);
        Compass.HeadingChangeSensitivity := DefaultSensitivity;
        Compass.HeadingMinimum := DefaultMinimum;
        Compass.HeadingMaximum := DefaultMaximum;
        Compass.FluxChangeSensitivity := DefaultMinimum;
        Compass.FluxMinimum := DefaultMinimum;
        Compass.FluxMaximum := DefaultMaximum;
        CopyMemory(@Report[0], @Compass, SizeOf(Compass));
        Result := SizeOf(Compass);
      end;
    SfhPresence:
      begin
        FillMemory(@Common, SizeOf(Common), 0);
        CommonFeature(Common, ReportId);
        CopyMemory(@Report[0], @Common, SizeOf(Common));
        Result := SizeOf(Common);
      end;
  end;
end;

function BuildSfhInputReport(Kind: TSfhSensorKind; ReportId: Byte; constref Reading: TSfhReading;
  out Report: TSfhReport): LongWord;
var
  Axes: TSfhThreeAxisInput;
  Compass: TSfhCompassInput;
  Light: TSfhLightInput;
  Presence: TSfhPresenceInput;
begin
  FillMemory(@Report, SizeOf(Report), 0);
  Result := 0;
  case Kind of
    SfhAccelerometer, SfhGyroscope:
      begin
        CommonInput(Axes.Common, ReportId);
        Axes.X := Reading.Values[0];
        Axes.Y := Reading.Values[1];
        Axes.Z := Reading.Values[2];
        CopyMemory(@Report[0], @Axes, SizeOf(Axes));
        Result := SizeOf(Axes);
      end;
    SfhCompass:
      begin
        CommonInput(Compass.Common, ReportId);
        Compass.X := Reading.Values[0];
        Compass.Y := Reading.Values[1];
        Compass.Z := Reading.Values[2];
        Compass.Accuracy := Reading.Values[3];
        CopyMemory(@Report[0], @Compass, SizeOf(Compass));
        Result := SizeOf(Compass);
      end;
    SfhLight:
      begin
        CommonInput(Light.Common, ReportId);
        Light.Illuminance := Reading.Values[0];
        Light.ColorTemperature := Reading.Values[1];
        Light.ChromaticityX := Reading.Values[2];
        Light.ChromaticityY := Reading.Values[3];
        CopyMemory(@Report[0], @Light, SizeOf(Light));
        Result := SizeOf(Light);
      end;
    SfhPresence:
      begin
        CommonInput(Presence.Common, ReportId);
        Presence.HumanPresence := Reading.HumanPresence;
        CopyMemory(@Report[0], @Presence, SizeOf(Presence));
        Result := SizeOf(Presence);
      end;
  end;
end;

procedure Mp2Reading(Kind: TSfhSensorKind; Index: Byte; Words: PLongWord; LightRegister: Int64;
  out Reading: TSfhReading);
begin
  FillMemory(@Reading, SizeOf(Reading), 0);
  case Kind of
    SfhAccelerometer, SfhGyroscope:
      begin
        Reading.Values[0] := LongInt(Words[0]) div AmdSfhFirmwareMultiplier;
        Reading.Values[1] := LongInt(Words[1]) div AmdSfhFirmwareMultiplier;
        Reading.Values[2] := LongInt(Words[2]) div AmdSfhFirmwareMultiplier;
      end;
    SfhCompass:
      begin
        Reading.Values[0] := LongInt(Words[0]) div AmdSfhFirmwareMultiplier;
        Reading.Values[1] := LongInt(Words[1]) div AmdSfhFirmwareMultiplier;
        Reading.Values[2] := LongInt(Words[2]) div AmdSfhFirmwareMultiplier;
        { (u16) then the int division. }
        Reading.Values[3] := LongInt(Word(Words[3])) div AmdSfhFirmwareMultiplier;
      end;
    SfhLight:
      begin
        if LightRegister >= 0 then
          Reading.Values[0] := LongInt(LongWord(LightRegister) and AmdSfhIlluminanceMask)
        else
          Reading.Values[0] := LongInt(Words[0]) div AmdSfhFirmwareMultiplier;
        if Index = Mp2ColorIndex then
        begin
          Reading.Values[1] := LongInt(Words[1]);
          Reading.Values[2] := LongInt(Words[2]);
          Reading.Values[3] := LongInt(Words[3]);
        end;
      end;
    SfhPresence:
      { hpd_status's human_presence_actual: bits 24 .. 27. }
      Reading.HumanPresence := (LongWord(LightRegister) shr 24) and $F;
  end;
end;

procedure Sfh11Reading(Kind: TSfhSensorKind; Data: PByte; ColorFeature: Boolean; PresenceRegister: LongWord;
  out Reading: TSfhReading);
var
  Words: PLongWord;
begin
  FillMemory(@Reading, SizeOf(Reading), 0);
  Words := nil;
  if Data <> nil then
    Words := PLongWord(Data + Sfh11CommonDataSize);
  case Kind of
    SfhAccelerometer, SfhCompass:
      begin
        Reading.Values[0] := SfhFloatToInteger(Words[0]) div 100;
        Reading.Values[1] := SfhFloatToInteger(Words[1]) div 100;
        Reading.Values[2] := SfhFloatToInteger(Words[2]) div 100;
        if Kind = SfhCompass then
          Reading.Values[3] := LongInt(Words[3] div 100);
      end;
    SfhGyroscope:
      begin
        Reading.Values[0] := SfhFloatToInteger(Words[0]) div 1000;
        Reading.Values[1] := SfhFloatToInteger(Words[1]) div 1000;
        Reading.Values[2] := SfhFloatToInteger(Words[2]) div 1000;
      end;
    SfhLight:
      begin
        Reading.Values[0] := SfhFloatToInteger(Words[0]);
        if ColorFeature then
        begin
          Reading.Values[1] := LongInt(Words[1]);
          Reading.Values[2] := SfhFloatToInteger(Words[2]);
          Reading.Values[3] := SfhFloatToInteger(Words[3]);
        end;
      end;
    SfhPresence:
      { sfh1_1's hpd_status: presence in bits 24 .. 25. }
      Reading.HumanPresence := (PresenceRegister shr 24) and 3;
  end;
end;

end.
