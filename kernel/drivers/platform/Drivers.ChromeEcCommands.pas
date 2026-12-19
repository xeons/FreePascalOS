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

  The command numbers, the LPC addresses and the memory map's layout are
  those of the Chromium OS embedded controller's host interface
  (include/ec_commands.h, Copyright The ChromiumOS Authors, BSD-3-Clause,
  and Framework's fork of it); the charge limit command is Framework's.
}

{
  The ChromeOS embedded controller's host interface, as the Framework
  laptops' controllers speak it (Framework's fork of the Chromium EC):
  what goes over the wire, with nothing of the wire itself
  (Drivers.ChromeEcLpc moves it).

  Host commands, protocol version 3: a request is an 8-byte header
  (struct version 3, a checksum making the whole request's bytes add up
  to zero, the command, its version, the length of the parameters) and
  the parameters; the response is an 8-byte header (struct version 3, a
  checksum over the whole response, the result code, the data's length)
  and the data. BuildHostRequest and CheckHostResponse do both.

  The memory map: 255 bytes the controller keeps up to date for the host
  to read at any time (no command): temperatures (offset 00h, 16
  sensors, and 18h, 8 more: kelvin - 200, FFh not present), fan speeds
  (10h, four 16-bit RPMs, FFFFh no fan), the "EC" signature (20h), what
  the host interface offers (27h: protocol 3), the lid switch (30h), and
  the battery (40h on: voltage, rate, remaining and design capacity,
  last full charge, cycle count, flags, and maker, model, serial and
  chemistry texts of 8 bytes). DecodeMemoryMapBattery and
  DecodeMemoryMapSensors read them.

  Plain Pascal (the host test tools/LaptopPlatformTest checks every
  byte).
}
unit Drivers.ChromeEcCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  { LPC I/O ports (Framework's NPCX controllers: the memory map at E00h,
    not at the usual 900h). }
  EcPortHostData = $200;
  EcPortHostCommand = $204;
  EcPortHostPacket = $800;
  EcHostPacketSize = $100;
  EcPortMemoryMapStandard = $900;
  EcPortMemoryMapFramework = $E00;
  EcMemoryMapSize = 255;

  { The status register (EcPortHostCommand read). }
  EcStatusFromHost = $02;
  EcStatusProcessing = $04;
  EcStatusBusyMask = EcStatusFromHost or EcStatusProcessing;
  { Written to EcPortHostCommand: a version 3 packet waits at EcPortHostPacket. }
  EcCommandProtocol3 = $DA;

  EcHostRequestVersion = 3;
  EcHostResponseVersion = 3;
  EcHostHeaderSize = 8;
  EcMaximumParameters = EcHostPacketSize - EcHostHeaderSize;

  { Memory map offsets. }
  EcMapTemperatures = $00;
  EcMapFans = $10;
  EcMapTemperaturesB = $18;
  EcMapId = $20;
  EcMapThermalVersion = $23;
  EcMapBatteryVersion = $24;
  EcMapSwitchesVersion = $25;
  EcMapHostCommandFlags = $27;
  EcMapSwitches = $30;
  EcMapBatteryVoltage = $40;
  EcMapBatteryRate = $44;
  EcMapBatteryCapacity = $48;
  EcMapBatteryFlags = $4C;
  EcMapBatteryCount = $4D;
  EcMapBatteryIndex = $4E;
  EcMapBatteryDesignCapacity = $50;
  EcMapBatteryDesignVoltage = $54;
  EcMapBatteryLastFull = $58;
  EcMapBatteryCycleCount = $5C;
  EcMapBatteryMaker = $60;
  EcMapBatteryModel = $68;
  EcMapBatterySerial = $70;
  EcMapBatteryType = $78;
  EcMapTextLength = 8;

  EcHostCommandFlagVersion3 = $02;
  EcSwitchLidOpen = $01;

  EcBatteryAcPresent = $01;
  EcBatteryPresent = $02;
  EcBatteryDischarging = $04;
  EcBatteryCharging = $08;
  EcBatteryCritical = $10;
  EcBatteryInvalidData = $20;

  EcTemperatureEntries = 16;
  EcTemperatureEntriesB = 8;
  EcTemperatureNotPresent = $FF;
  EcTemperatureError = $FE;
  EcTemperatureNotPowered = $FD;
  EcTemperatureNotCalibrated = $FC;
  EcTemperatureOffset = 200;
  EcFanEntries = 4;
  EcFanNotPresent = $FFFF;
  EcFanStalled = $FFFE;

  { Commands. }
  EcCommandHello = $0001;
  EcCommandGetVersion = $0002;
  EcCommandGetProtocolInfo = $000B;
  EcCommandSetFanDuty = $0024;
  EcCommandAutomaticFanControl = $0052;
  EcCommandTemperatureSensorInfo = $0070;
  { Framework's: the battery's charge limit. }
  EcCommandChargeLimitControl = $3E03;

  EcHelloInput = $A0B0C0D0;
  EcHelloAddend = $01020304;

  { Charge limit modes (EcCommandChargeLimitControl). }
  EcChargeLimitDisable = $01;
  EcChargeLimitSet = $02;
  EcChargeLimitGet = $08;

  { Result codes. }
  EcResultSuccess = 0;
  EcResultInvalidCommand = 1;
  EcResultError = 2;
  EcResultInvalidParameter = 3;
  EcResultAccessDenied = 4;
  EcResultInvalidResponse = 5;
  EcResultInvalidVersion = 6;
  EcResultInvalidChecksum = 7;
  EcResultInProgress = 8;
  EcResultUnavailable = 9;
  EcResultTimeout = 10;
  EcResultOverflow = 11;
  EcResultBusy = 16;

  { What CheckHostResponse finds besides the controller's own codes. }
  EcResponseValid = 0;
  EcResponseBadVersion = 1;
  EcResponseTooLong = 2;
  EcResponseBadChecksum = 3;

  EcVersionTextLength = 32;
  EcSensorNameLength = 32;

type
  TEcMemoryMap = array[0..EcMemoryMapSize - 1] of Byte;

  TEcResponseHeader = record
    Version: Byte;
    Result: Word;
    DataLength: Word;
  end;

  TEcBatteryText = array[0..EcMapTextLength] of Char;

  TEcBattery = record
    Present: Boolean;
    { The figures are not to be trusted (the controller says so). }
    Invalid: Boolean;
    AcPresent: Boolean;
    Charging: Boolean;
    Discharging: Boolean;
    Critical: Boolean;
    { Millivolts, milliamperes (unsigned: Charging and Discharging say
      which way), milliampere-hours. }
    Voltage: LongWord;
    Rate: LongWord;
    RemainingCapacity: LongWord;
    DesignCapacity: LongWord;
    DesignVoltage: LongWord;
    LastFullCapacity: LongWord;
    CycleCount: LongWord;
    Maker: TEcBatteryText;
    Model: TEcBatteryText;
    Serial: TEcBatteryText;
    Chemistry: TEcBatteryText;
  end;

  TEcSensors = record
    { Thousandths of a degree Celsius; Low(LongInt) for a sensor not
      readable (present but in error, not powered, not calibrated). }
    TemperatureCount: Integer;
    Present: array[0..EcTemperatureEntries + EcTemperatureEntriesB - 1] of Boolean;
    MilliCelsius: array[0..EcTemperatureEntries + EcTemperatureEntriesB - 1] of LongInt;
    FanCount: Integer;
    FanRpm: array[0..EcFanEntries - 1] of LongWord;
    FanStalled: array[0..EcFanEntries - 1] of Boolean;
  end;

  TEcVersion = record
    ReadOnlyVersion: array[0..EcVersionTextLength] of Char;
    ReadWriteVersion: array[0..EcVersionTextLength] of Char;
    { 1: the read-only image runs, 2: the read-write one. }
    CurrentImage: LongWord;
  end;

{ The request for Command (version Version) with Parameters into Packet
  (at least EcHostHeaderSize + ParameterLength bytes); returns its
  length, 0 if the parameters are too long. }
function BuildHostRequest(Command: Word; Version: Byte; Parameters: PByte; ParameterLength: LongWord;
  Packet: PByte): LongWord;
{ The response header in Header (8 bytes). }
procedure ReadResponseHeader(Header: PByte; out Response: TEcResponseHeader);
{ Checks a whole response (header and Response.DataLength bytes of data
  in Packet), with room for Capacity bytes of data: EcResponse*. }
function CheckHostResponse(Packet: PByte; Capacity: LongWord): Integer;
{ The sum of Count bytes (a checksum's). }
function ByteSum(Data: PByte; Count: LongWord): Byte;

function MemoryMapHasSignature(const Map: TEcMemoryMap): Boolean;
function MemoryMapOffersProtocol3(const Map: TEcMemoryMap): Boolean;
procedure DecodeMemoryMapBattery(const Map: TEcMemoryMap; out Battery: TEcBattery);
procedure DecodeMemoryMapSensors(const Map: TEcMemoryMap; out Sensors: TEcSensors);
{ The lid switch: True if open (LidKnown False when the map has no
  switches). }
function MemoryMapLidOpen(const Map: TEcMemoryMap; out LidKnown: Boolean): Boolean;
{ A temperature byte as thousandths of a degree Celsius; False when the
  sensor is absent or unreadable. }
function DecodeTemperature(Raw: Byte; out MilliCelsius: LongInt): Boolean;

{ Parameters and answers of the commands used. }
procedure EncodeHello(Parameters: PByte);
function HelloAnswerIsRight(Data: PByte; Length: LongWord): Boolean;
procedure DecodeVersion(Data: PByte; Length: LongWord; out Version: TEcVersion);
{ Framework's charge limit: Mode EcChargeLimit*, the most and least
  percent; 3 bytes. }
procedure EncodeChargeLimit(Mode, MaximumPercent, MinimumPercent: Byte; Parameters: PByte);
function DecodeChargeLimit(Data: PByte; Length: LongWord; out MaximumPercent, MinimumPercent: Byte): Boolean;
{ The fan duty (version 0, every fan): 4 bytes. }
procedure EncodeFanDuty(Percent: LongWord; Parameters: PByte);
{ A sensor's name from EcCommandTemperatureSensorInfo's answer. }
procedure DecodeSensorName(Data: PByte; Length: LongWord; Name: PChar; Capacity: Integer);
{ The result code's name for the log. }
function EcResultName(Code: LongWord): PChar;

implementation

uses
  Runtime.Memory;

function ByteSum(Data: PByte; Count: LongWord): Byte;
var
  Index: LongWord;
begin
  Result := 0;
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
    Result := Byte(Result + Data[Index]);
end;

function BuildHostRequest(Command: Word; Version: Byte; Parameters: PByte; ParameterLength: LongWord;
  Packet: PByte): LongWord;
var
  Index: LongWord;
begin
  if ParameterLength > EcMaximumParameters then
    Exit(0);
  Packet[0] := EcHostRequestVersion;
  Packet[1] := 0;
  Packet[2] := Byte(Command);
  Packet[3] := Byte(Command shr 8);
  Packet[4] := Version;
  Packet[5] := 0;
  Packet[6] := Byte(ParameterLength);
  Packet[7] := Byte(ParameterLength shr 8);
  if ParameterLength > 0 then
    for Index := 0 to ParameterLength - 1 do
      Packet[EcHostHeaderSize + Index] := Parameters[Index];
  Result := EcHostHeaderSize + ParameterLength;
  Packet[1] := Byte(-ByteSum(Packet, Result));
end;

procedure ReadResponseHeader(Header: PByte; out Response: TEcResponseHeader);
begin
  Response.Version := Header[0];
  Response.Result := Header[2] or (Word(Header[3]) shl 8);
  Response.DataLength := Header[4] or (Word(Header[5]) shl 8);
end;

function CheckHostResponse(Packet: PByte; Capacity: LongWord): Integer;
var
  Header: TEcResponseHeader;
begin
  ReadResponseHeader(Packet, Header);
  if Header.Version <> EcHostResponseVersion then
    Exit(EcResponseBadVersion);
  if (Header.DataLength > Capacity) or (Header.DataLength > EcHostPacketSize - EcHostHeaderSize) then
    Exit(EcResponseTooLong);
  if ByteSum(Packet, EcHostHeaderSize + Header.DataLength) <> 0 then
    Exit(EcResponseBadChecksum);
  Result := EcResponseValid;
end;

function MapLongWord(const Map: TEcMemoryMap; Offset: Integer): LongWord;
begin
  Result := Map[Offset] or (LongWord(Map[Offset + 1]) shl 8) or (LongWord(Map[Offset + 2]) shl 16) or
    (LongWord(Map[Offset + 3]) shl 24);
end;

function MapWord(const Map: TEcMemoryMap; Offset: Integer): Word;
begin
  Result := Map[Offset] or (Word(Map[Offset + 1]) shl 8);
end;

procedure MapText(const Map: TEcMemoryMap; Offset: Integer; out Text: TEcBatteryText);
var
  Index: Integer;
  Value: Byte;
begin
  ZeroMemory(@Text, SizeOf(Text));
  for Index := 0 to EcMapTextLength - 1 do
  begin
    Value := Map[Offset + Index];
    if Value = 0 then
      Break;
    if (Value >= 32) and (Value < 127) then
      Text[Index] := Char(Value)
    else
      Text[Index] := '?';
  end;
end;

function MemoryMapHasSignature(const Map: TEcMemoryMap): Boolean;
begin
  Result := (Map[EcMapId] = Ord('E')) and (Map[EcMapId + 1] = Ord('C'));
end;

function MemoryMapOffersProtocol3(const Map: TEcMemoryMap): Boolean;
begin
  Result := (Map[EcMapHostCommandFlags] and EcHostCommandFlagVersion3) <> 0;
end;

procedure DecodeMemoryMapBattery(const Map: TEcMemoryMap; out Battery: TEcBattery);
var
  Flags: Byte;
begin
  ZeroMemory(@Battery, SizeOf(Battery));
  { Version 0: the controller has no battery fields. }
  if Map[EcMapBatteryVersion] = 0 then
    Exit;
  Flags := Map[EcMapBatteryFlags];
  Battery.AcPresent := (Flags and EcBatteryAcPresent) <> 0;
  Battery.Present := (Flags and EcBatteryPresent) <> 0;
  Battery.Discharging := (Flags and EcBatteryDischarging) <> 0;
  Battery.Charging := (Flags and EcBatteryCharging) <> 0;
  Battery.Critical := (Flags and EcBatteryCritical) <> 0;
  Battery.Invalid := (Flags and EcBatteryInvalidData) <> 0;
  if not Battery.Present then
    Exit;
  Battery.Voltage := MapLongWord(Map, EcMapBatteryVoltage);
  Battery.Rate := MapLongWord(Map, EcMapBatteryRate);
  Battery.RemainingCapacity := MapLongWord(Map, EcMapBatteryCapacity);
  Battery.DesignCapacity := MapLongWord(Map, EcMapBatteryDesignCapacity);
  Battery.DesignVoltage := MapLongWord(Map, EcMapBatteryDesignVoltage);
  Battery.LastFullCapacity := MapLongWord(Map, EcMapBatteryLastFull);
  Battery.CycleCount := MapLongWord(Map, EcMapBatteryCycleCount);
  MapText(Map, EcMapBatteryMaker, Battery.Maker);
  MapText(Map, EcMapBatteryModel, Battery.Model);
  MapText(Map, EcMapBatterySerial, Battery.Serial);
  MapText(Map, EcMapBatteryType, Battery.Chemistry);
end;

function DecodeTemperature(Raw: Byte; out MilliCelsius: LongInt): Boolean;
begin
  MilliCelsius := Low(LongInt);
  if Raw >= EcTemperatureNotCalibrated then
    Exit(False);
  { Kelvin less 200: 0 is 200 K (-73.15 C). }
  MilliCelsius := (LongInt(Raw) + EcTemperatureOffset) * 1000 - 273150;
  Result := True;
end;

procedure DecodeMemoryMapSensors(const Map: TEcMemoryMap; out Sensors: TEcSensors);
var
  Index: Integer;
  Raw: Byte;
  Speed: Word;
begin
  ZeroMemory(@Sensors, SizeOf(Sensors));
  Sensors.TemperatureCount := EcTemperatureEntries;
  { The second bank from thermal version 2 on. }
  if Map[EcMapThermalVersion] >= 2 then
    Sensors.TemperatureCount := EcTemperatureEntries + EcTemperatureEntriesB;
  if Map[EcMapThermalVersion] = 0 then
    Sensors.TemperatureCount := 0;
  for Index := 0 to Sensors.TemperatureCount - 1 do
  begin
    if Index < EcTemperatureEntries then
      Raw := Map[EcMapTemperatures + Index]
    else
      Raw := Map[EcMapTemperaturesB + Index - EcTemperatureEntries];
    Sensors.Present[Index] := Raw <> EcTemperatureNotPresent;
    DecodeTemperature(Raw, Sensors.MilliCelsius[Index]);
  end;
  for Index := 0 to EcFanEntries - 1 do
  begin
    Speed := MapWord(Map, EcMapFans + Index * 2);
    if Speed = EcFanNotPresent then
      Break;
    Sensors.FanStalled[Sensors.FanCount] := Speed = EcFanStalled;
    if Speed = EcFanStalled then
      Speed := 0;
    Sensors.FanRpm[Sensors.FanCount] := Speed;
    Inc(Sensors.FanCount);
  end;
end;

function MemoryMapLidOpen(const Map: TEcMemoryMap; out LidKnown: Boolean): Boolean;
begin
  LidKnown := Map[EcMapSwitchesVersion] <> 0;
  Result := LidKnown and ((Map[EcMapSwitches] and EcSwitchLidOpen) <> 0);
end;

procedure EncodeHello(Parameters: PByte);
var
  Value: LongWord;
begin
  Value := EcHelloInput;
  Parameters[0] := Byte(Value);
  Parameters[1] := Byte(Value shr 8);
  Parameters[2] := Byte(Value shr 16);
  Parameters[3] := Byte(Value shr 24);
end;

function HelloAnswerIsRight(Data: PByte; Length: LongWord): Boolean;
var
  Value: LongWord;
begin
  if Length < 4 then
    Exit(False);
  Value := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
  Result := Value = LongWord(EcHelloInput + EcHelloAddend);
end;

procedure CopyText(Data: PByte; Length: LongWord; Offset, Count: LongWord; Text: PChar; Capacity: Integer);
var
  Index: LongWord;
  Value: Byte;
  Written: Integer;
begin
  Written := 0;
  if Capacity <= 0 then
    Exit;
  Index := 0;
  while (Index < Count) and (Offset + Index < Length) and (Written < Capacity - 1) do
  begin
    Value := Data[Offset + Index];
    if Value = 0 then
      Break;
    if (Value >= 32) and (Value < 127) then
      Text[Written] := Char(Value)
    else
      Text[Written] := '?';
    Inc(Written);
    Inc(Index);
  end;
  Text[Written] := #0;
end;

procedure DecodeVersion(Data: PByte; Length: LongWord; out Version: TEcVersion);
const
  CurrentImageOffset = 96;
begin
  ZeroMemory(@Version, SizeOf(Version));
  CopyText(Data, Length, 0, EcVersionTextLength, @Version.ReadOnlyVersion[0], SizeOf(Version.ReadOnlyVersion));
  CopyText(Data, Length, EcVersionTextLength, EcVersionTextLength, @Version.ReadWriteVersion[0],
    SizeOf(Version.ReadWriteVersion));
  if Length >= CurrentImageOffset + 4 then
    Version.CurrentImage := Data[CurrentImageOffset] or (LongWord(Data[CurrentImageOffset + 1]) shl 8) or
      (LongWord(Data[CurrentImageOffset + 2]) shl 16) or (LongWord(Data[CurrentImageOffset + 3]) shl 24);
end;

procedure EncodeChargeLimit(Mode, MaximumPercent, MinimumPercent: Byte; Parameters: PByte);
begin
  Parameters[0] := Mode;
  Parameters[1] := MaximumPercent;
  Parameters[2] := MinimumPercent;
end;

function DecodeChargeLimit(Data: PByte; Length: LongWord; out MaximumPercent, MinimumPercent: Byte): Boolean;
begin
  MaximumPercent := 0;
  MinimumPercent := 0;
  if Length < 2 then
    Exit(False);
  MaximumPercent := Data[0];
  MinimumPercent := Data[1];
  Result := True;
end;

procedure EncodeFanDuty(Percent: LongWord; Parameters: PByte);
begin
  Parameters[0] := Byte(Percent);
  Parameters[1] := Byte(Percent shr 8);
  Parameters[2] := Byte(Percent shr 16);
  Parameters[3] := Byte(Percent shr 24);
end;

procedure DecodeSensorName(Data: PByte; Length: LongWord; Name: PChar; Capacity: Integer);
begin
  CopyText(Data, Length, 0, EcSensorNameLength, Name, Capacity);
end;

function EcResultName(Code: LongWord): PChar;
begin
  case Code of
    EcResultSuccess: Result := 'success';
    EcResultInvalidCommand: Result := 'invalid command';
    EcResultError: Result := 'error';
    EcResultInvalidParameter: Result := 'invalid parameter';
    EcResultAccessDenied: Result := 'access denied';
    EcResultInvalidResponse: Result := 'invalid response';
    EcResultInvalidVersion: Result := 'invalid version';
    EcResultInvalidChecksum: Result := 'invalid checksum';
    EcResultInProgress: Result := 'in progress';
    EcResultUnavailable: Result := 'unavailable';
    EcResultTimeout: Result := 'timeout';
    EcResultOverflow: Result := 'overflow';
    EcResultBusy: Result := 'busy';
  else
    Result := 'unknown result';
  end;
end;

end.
