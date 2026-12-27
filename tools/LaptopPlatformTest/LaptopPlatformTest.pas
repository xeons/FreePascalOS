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
  Host test of a laptop's platform pieces that need no hardware:
  - the ChromeOS EC's host commands (Drivers.ChromeEcCommands): a
    request's header and checksum byte for byte (HELLO, the charge
    limit), responses checked (version, length, checksum), the memory
    map's battery, temperatures, fans and lid decoded from a map laid
    out as a Framework Laptop 16's;
  - the LPC transport (Drivers.ChromeEcLpc) against a played controller:
    the request lands at 800h, DAh at 204h, the answer is read after the
    busy bits clear; a controller that never answers times out within
    its second; a corrupted answer, an error result and a too long one
    are refused; the memory map is read at the base given;
  - the backlight's levels (BacklightLevels): _BCL lists sorted and
    deduplicated without their two defaults, the system's scale spread
    over them both ways, the brightness keys' steps (never down to
    black), 16-bit levels;
  - suspend to idle's pieces (LaptopStandbyTests): the LPS0 _DSM calls'
    order, the AMD PMC mailbox against a played one;
  - the ambient light sensor (LaptopSensorTests): the Framework Laptop
    16's sensor hub report descriptor, its feature and input reports,
    automatic brightness;
  - motion sensors (LaptopMotionTests): a HID sensor hub's
    accelerometer, its scale and mount matrix, the screen's orientation
    and the hinge angle;
  - USB-C and keyboard lights (LaptopPeripheralTests): the EC's power
    delivery and keyboard backlight commands, QMK's VIA reports.
  Prints each failure and exits 1 if there was one.
}
program LaptopPlatformTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Drivers.ChromeEcCommands,
  Drivers.ChromeEcLpc,
  BacklightLevels,
  LaptopTestChecks,
  LaptopStandbyTests,
  LaptopSensorTests,
  LaptopMotionTests,
  LaptopPeripheralTests,
  LaptopMsiEcTests,
  LaptopAccelerometerTests,
  Drivers.ChromeEcCells;


{ --- Host commands ------------------------------------------------------------------ }

procedure TestRequests;
var
  Parameters: array[0..3] of Byte;
  Packet: array[0..EcHostPacketSize - 1] of Byte;
  Length: LongWord;
begin
  EncodeHello(@Parameters[0]);
  Length := BuildHostRequest(EcCommandHello, 0, @Parameters[0], 4, @Packet[0]);
  CheckNumber(Length, 12, 'HELLO request length');
  CheckNumber(Packet[0], 3, 'struct version 3');
  CheckNumber(Packet[2], 1, 'command low byte');
  CheckNumber(Packet[3], 0, 'command high byte');
  CheckNumber(Packet[6], 4, 'parameter length');
  CheckNumber(Packet[8], $D0, 'HELLO input, first byte (little-endian)');
  CheckNumber(Packet[11], $A0, 'HELLO input, last byte');
  CheckNumber(ByteSum(@Packet[0], Length), 0, 'the request sums to zero');
  { 3 + 1 + 4 + D0h + C0h + B0h + A0h = 2E8h: the checksum is 18h. }
  CheckNumber(Packet[1], $18, 'HELLO checksum byte');
  EncodeChargeLimit(EcChargeLimitSet, 80, 0, @Parameters[0]);
  Length := BuildHostRequest(EcCommandChargeLimitControl, 0, @Parameters[0], 3, @Packet[0]);
  CheckNumber(Length, 11, 'charge limit request length');
  CheckNumber(Packet[2], $03, 'charge limit command low byte (3E03h)');
  CheckNumber(Packet[3], $3E, 'charge limit command high byte');
  CheckNumber(Packet[8], EcChargeLimitSet, 'mode: set');
  CheckNumber(Packet[9], 80, 'maximum 80%');
  CheckNumber(ByteSum(@Packet[0], Length), 0, 'charge limit request sums to zero');
  CheckNumber(BuildHostRequest(1, 0, @Packet[0], EcMaximumParameters + 1, @Packet[0]), 0,
    'parameters past the packet are refused');
end;

{ A response with Data and result Code, its checksum right. }
function MakeResponse(Code: Word; Data: PByte; Length: Word; Packet: PByte): LongWord;
var
  Index: Integer;
begin
  Packet[0] := 3;
  Packet[1] := 0;
  Packet[2] := Byte(Code);
  Packet[3] := Byte(Code shr 8);
  Packet[4] := Byte(Length);
  Packet[5] := Byte(Length shr 8);
  Packet[6] := 0;
  Packet[7] := 0;
  for Index := 0 to Length - 1 do
    Packet[8 + Index] := Data[Index];
  Result := 8 + Length;
  Packet[1] := Byte(-ByteSum(Packet, Result));
end;

procedure TestResponses;
var
  Packet: array[0..EcHostPacketSize - 1] of Byte;
  Data: array[0..3] of Byte;
  Header: TEcResponseHeader;
  Value: LongWord;
begin
  Value := EcHelloInput + EcHelloAddend;
  Move(Value, Data, 4);
  MakeResponse(0, @Data[0], 4, @Packet[0]);
  CheckNumber(CheckHostResponse(@Packet[0], 4), EcResponseValid, 'a right response checks');
  ReadResponseHeader(@Packet[0], Header);
  CheckNumber(Header.DataLength, 4, 'its length');
  Check(HelloAnswerIsRight(@Packet[8], 4), 'HELLO answer: input + 01020304h');
  Data[0] := Data[0] xor 1;
  Check(not HelloAnswerIsRight(@Data[0], 4), 'a wrong HELLO answer');
  CheckNumber(CheckHostResponse(@Packet[0], 3), EcResponseTooLong, 'longer than the caller''s room');
  Packet[9] := Packet[9] xor $40;
  CheckNumber(CheckHostResponse(@Packet[0], 4), EcResponseBadChecksum, 'a changed byte breaks the checksum');
  Packet[0] := 2;
  CheckNumber(CheckHostResponse(@Packet[0], 4), EcResponseBadVersion, 'struct version 2 is refused');
end;

procedure LayOutMap(out Map: TEcMemoryMap);
const
  Model: PChar = 'FRANGWA';
  Maker: PChar = 'NVT';
var
  Index: Integer;
procedure Put32(Offset: Integer; Value: LongWord);
begin
  Map[Offset] := Byte(Value);
  Map[Offset + 1] := Byte(Value shr 8);
  Map[Offset + 2] := Byte(Value shr 16);
  Map[Offset + 3] := Byte(Value shr 24);
end;
begin
  FillChar(Map, SizeOf(Map), 0);
  for Index := 0 to EcTemperatureEntries - 1 do
    Map[EcMapTemperatures + Index] := EcTemperatureNotPresent;
  for Index := 0 to EcTemperatureEntriesB - 1 do
    Map[EcMapTemperaturesB + Index] := EcTemperatureNotPresent;
  { 318 K (45 C), 323 K (50 C), an error. }
  Map[EcMapTemperatures + 0] := 318 - 200;
  Map[EcMapTemperatures + 1] := 323 - 200;
  Map[EcMapTemperatures + 2] := EcTemperatureError;
  Map[EcMapTemperaturesB + 0] := 300 - 200;
  { Two fans: 2400 rpm, stalled; then none. }
  Map[EcMapFans] := 2400 and $FF;
  Map[EcMapFans + 1] := Byte(2400 shr 8);
  Map[EcMapFans + 2] := $FE;
  Map[EcMapFans + 3] := $FF;
  Map[EcMapFans + 4] := $FF;
  Map[EcMapFans + 5] := $FF;
  Map[EcMapId] := Ord('E');
  Map[EcMapId + 1] := Ord('C');
  Map[EcMapThermalVersion] := 2;
  Map[EcMapBatteryVersion] := 1;
  Map[EcMapSwitchesVersion] := 1;
  Map[EcMapHostCommandFlags] := EcHostCommandFlagVersion3 or 1;
  Map[EcMapSwitches] := EcSwitchLidOpen;
  Put32(EcMapBatteryVoltage, 16890);
  Put32(EcMapBatteryRate, 1250);
  Put32(EcMapBatteryCapacity, 3900);
  Map[EcMapBatteryFlags] := EcBatteryAcPresent or EcBatteryPresent or EcBatteryCharging;
  Put32(EcMapBatteryDesignCapacity, 5491);
  Put32(EcMapBatteryDesignVoltage, 15480);
  Put32(EcMapBatteryLastFull, 5300);
  Put32(EcMapBatteryCycleCount, 42);
  Move(Maker^, Map[EcMapBatteryMaker], 3);
  Move(Model^, Map[EcMapBatteryModel], 7);
  Map[EcMapBatteryType] := Ord('L');
  Map[EcMapBatteryType + 1] := Ord('i');
  Map[EcMapBatteryType + 2] := Ord('P');
end;

procedure TestMemoryMap;
var
  Map: TEcMemoryMap;
  Battery: TEcBattery;
  Sensors: TEcSensors;
  LidKnown: Boolean;
  Value: LongInt;
begin
  LayOutMap(Map);
  Check(MemoryMapHasSignature(Map), 'the "EC" signature');
  Check(MemoryMapOffersProtocol3(Map), 'host command protocol 3 offered');
  DecodeMemoryMapBattery(Map, Battery);
  Check(Battery.Present and Battery.AcPresent and Battery.Charging and not Battery.Discharging, 'battery flags');
  CheckNumber(Battery.Voltage, 16890, 'battery voltage');
  CheckNumber(Battery.Rate, 1250, 'battery rate');
  CheckNumber(Battery.RemainingCapacity, 3900, 'remaining capacity');
  CheckNumber(Battery.DesignCapacity, 5491, 'design capacity');
  CheckNumber(Battery.LastFullCapacity, 5300, 'last full charge');
  CheckNumber(Battery.CycleCount, 42, 'cycle count');
  Check(StrPas(PChar(@Battery.Model[0])) = 'FRANGWA', 'battery model text');
  Check(StrPas(PChar(@Battery.Chemistry[0])) = 'LiP', 'battery chemistry text');
  DecodeMemoryMapSensors(Map, Sensors);
  CheckNumber(Sensors.TemperatureCount, 24, 'thermal version 2: both banks');
  Check(Sensors.Present[0] and Sensors.Present[1] and Sensors.Present[2] and not Sensors.Present[3],
    'present sensors');
  CheckNumber(Sensors.MilliCelsius[0], 44850, '318 K');
  CheckNumber(Sensors.MilliCelsius[1], 49850, '323 K');
  CheckNumber(Sensors.MilliCelsius[2], Low(LongInt), 'a sensor in error has no temperature');
  CheckNumber(Sensors.MilliCelsius[16], 26850, 'the second bank''s first sensor');
  CheckNumber(Sensors.FanCount, 2, 'fans until FFFFh');
  CheckNumber(Sensors.FanRpm[0], 2400, 'fan 0 rpm');
  Check(Sensors.FanStalled[1] and (Sensors.FanRpm[1] = 0), 'fan 1 stalled');
  Check(MemoryMapLidOpen(Map, LidKnown) and LidKnown, 'lid open');
  Map[EcMapSwitches] := 0;
  Check(not MemoryMapLidOpen(Map, LidKnown) and LidKnown, 'lid closed');
  Map[EcMapBatteryFlags] := EcBatteryAcPresent;
  DecodeMemoryMapBattery(Map, Battery);
  Check(not Battery.Present and Battery.AcPresent and (Battery.CycleCount = 0), 'no battery: no figures');
  Map[EcMapThermalVersion] := 1;
  DecodeMemoryMapSensors(Map, Sensors);
  CheckNumber(Sensors.TemperatureCount, 16, 'thermal version 1: one bank');
  Check(not DecodeTemperature(EcTemperatureNotCalibrated, Value), 'not calibrated');
  Check(DecodeTemperature(0, Value) and (Value = -73150), '200 K');
end;

procedure TestVersion;
var
  Data: array[0..99] of Byte;
  Version: TEcVersion;
  Text: AnsiString;
begin
  FillChar(Data, SizeOf(Data), 0);
  Text := 'lotus_v3.0.3-4a2f';
  Move(Text[1], Data[0], Length(Text));
  Text := 'lotus_v3.0.4-9e11';
  Move(Text[1], Data[32], Length(Text));
  Data[96] := 2;
  DecodeVersion(@Data[0], SizeOf(Data), Version);
  Check(StrPas(PChar(@Version.ReadOnlyVersion[0])) = 'lotus_v3.0.3-4a2f', 'read-only version');
  Check(StrPas(PChar(@Version.ReadWriteVersion[0])) = 'lotus_v3.0.4-9e11', 'read-write version');
  CheckNumber(Version.CurrentImage, 2, 'running image');
end;

{ --- The LPC transport against a played controller ------------------------------------- }

type
  TPlayedMode = (PlayAnswer, PlaySilent, PlayCorrupt, PlayError, PlayLong);

var
  Ports: array[0..$FFF] of Byte;
  Mode: TPlayedMode;
  Clock: QWord;
  Writes: Integer;
  BusyReads: Integer;

function PlayedRead(Port: Word): Byte;
begin
  if Port = EcPortHostCommand then
  begin
    if Mode = PlaySilent then
      Exit(EcStatusProcessing);
    { Busy for two looks, then done. }
    if BusyReads < 2 then
    begin
      Inc(BusyReads);
      Exit(EcStatusProcessing);
    end;
    Exit(0);
  end;
  Result := Ports[Port];
end;

{ The controller: a command byte at 204h answers what waits at 800h. }
procedure PlayedWrite(Port: Word; Value: Byte);
var
  Header: TEcResponseHeader;
  Request: array[0..EcHostPacketSize - 1] of Byte;
  Answer: array[0..7] of Byte;
  Command: Word;
  Input: LongWord;
  Length: LongWord;
begin
  Inc(Writes);
  Ports[Port] := Value;
  if (Port <> EcPortHostCommand) or (Value <> EcCommandProtocol3) then
    Exit;
  BusyReads := 0;
  Move(Ports[EcPortHostPacket], Request, SizeOf(Request));
  if ByteSum(@Request[0], 8 + Request[6]) <> 0 then
  begin
    Ports[EcPortHostData] := EcResultInvalidChecksum;
    Exit;
  end;
  Command := Request[2] or (Word(Request[3]) shl 8);
  ReadResponseHeader(@Request[0], Header);
  Input := Request[8] or (LongWord(Request[9]) shl 8) or (LongWord(Request[10]) shl 16) or
    (LongWord(Request[11]) shl 24);
  Input := Input + EcHelloAddend;
  Move(Input, Answer, 4);
  case Mode of
    PlayError:
      begin
        MakeResponse(EcResultInvalidCommand, nil, 0, @Ports[EcPortHostPacket]);
        Ports[EcPortHostData] := EcResultInvalidCommand;
      end;
    PlayLong:
      begin
        MakeResponse(0, @Answer[0], 4, @Ports[EcPortHostPacket]);
        Ports[EcPortHostPacket + 4] := 200;
        Ports[EcPortHostData] := 0;
      end;
  else
    begin
      if Command = EcCommandHello then
        Length := MakeResponse(0, @Answer[0], 4, @Ports[EcPortHostPacket])
      else
        Length := MakeResponse(0, nil, 0, @Ports[EcPortHostPacket]);
      if Mode = PlayCorrupt then
        Ports[EcPortHostPacket + Length - 1] := Ports[EcPortHostPacket + Length - 1] xor $10;
      Ports[EcPortHostData] := 0;
    end;
  end;
end;

procedure PlayedSleep(Milliseconds: LongWord);
begin
  Clock := Clock + Milliseconds;
end;

procedure PlayedStall(Microseconds: LongWord);
begin
end;

function PlayedNow: QWord;
begin
  Result := Clock;
end;

procedure TestTransport;
var
  Played: TEcPorts;
  Parameters: array[0..3] of Byte;
  Answer: array[0..15] of Byte;
  Length: LongWord;
  Code: LongInt;
  Map: TEcMemoryMap;
  Read: TEcMemoryMap;
begin
  Played.ReadPort := @PlayedRead;
  Played.WritePort := @PlayedWrite;
  Played.Sleep := @PlayedSleep;
  Played.Stall := @PlayedStall;
  Played.Now := @PlayedNow;
  Played.MemoryMapBase := EcPortMemoryMapFramework;
  FillChar(Ports, SizeOf(Ports), 0);
  Mode := PlayAnswer;
  Writes := 0;
  EncodeHello(@Parameters[0]);
  Code := SendEcCommand(Played, EcCommandHello, 0, @Parameters[0], 4, @Answer[0], SizeOf(Answer), Length);
  CheckNumber(Code, EcResultSuccess, 'HELLO over LPC');
  CheckNumber(Length, 4, 'HELLO answer length');
  Check(HelloAnswerIsRight(@Answer[0], Length), 'HELLO answer');
  CheckNumber(Writes, 13, '12 request bytes and the command byte written');
  CheckNumber(Ports[EcPortHostCommand], EcCommandProtocol3, 'DAh at the command port');
  Mode := PlaySilent;
  Clock := 0;
  Code := SendEcCommand(Played, EcCommandHello, 0, @Parameters[0], 4, @Answer[0], SizeOf(Answer), Length);
  CheckNumber(Code, EcTransferTimedOut, 'a silent controller times out');
  Check((Clock >= EcWaitMilliseconds) and (Clock <= EcWaitMilliseconds + 2), 'after about a second');
  Mode := PlayCorrupt;
  Code := SendEcCommand(Played, EcCommandHello, 0, @Parameters[0], 4, @Answer[0], SizeOf(Answer), Length);
  CheckNumber(Code, EcTransferBadResponse, 'a corrupted answer is refused');
  Mode := PlayError;
  Code := SendEcCommand(Played, EcCommandChargeLimitControl, 0, @Parameters[0], 3, @Answer[0], SizeOf(Answer), Length);
  CheckNumber(Code, EcResultInvalidCommand, 'the controller''s error comes back');
  Mode := PlayLong;
  Code := SendEcCommand(Played, EcCommandHello, 0, @Parameters[0], 4, @Answer[0], 4, Length);
  Check(Code <> EcResultSuccess, 'an answer longer than the room is refused');
  { The memory map at E00h. }
  LayOutMap(Map);
  Move(Map, Ports[EcPortMemoryMapFramework], SizeOf(Map));
  ReadWholeEcMemoryMap(Played, Read);
  Check(CompareMem(@Read[0], @Map[0], SizeOf(Map)), 'the memory map read at E00h');
  Played.MemoryMapBase := EcPortMemoryMapStandard;
  ReadWholeEcMemoryMap(Played, Read);
  Check(not MemoryMapHasSignature(Read), 'nothing at 900h');
end;

{ --- Backlight levels -------------------------------------------------------------------- }

{ The controller's functions as Linux's cros_ec_dev cells. }
procedure TestEcCells;
var
  Features: TEcFeatures;
  Cells: TEcCells;
begin
  Features[0] := 0;
  Features[1] := 0;
  Check(EcCellsOf(Features, False, False) = [EcCellHwmon], 'EC cells: an old controller gets the hwmon cell only');
  Check(EcCellsOf(Features, False, True) = [EcCellHwmon, EcCellChargeControl],
    'EC cells: a Framework charge limit without features: charge-control');
  { A Framework 16's answer: PWM_KEYB (3) off, CHARGER (16), USB_PD
    (22), PWM_FAN (2), THERMAL (10), BATTERY (17); UCSI_PPM (54) in the
    second word off. }
  Features[0] := (1 shl 2) or (1 shl 10) or (1 shl 16) or (1 shl 17) or (1 shl 22);
  Cells := EcCellsOf(Features, True, False);
  Check(Cells = [EcCellHwmon, EcCellChargeControl, EcCellUsbPdCharger],
    'EC cells: hwmon, charge-control and usbpd-charger by the feature bits');
  Features[0] := Features[0] or (1 shl EcFeaturePwmKeyboard);
  Check(EcCellKeyboardLeds in EcCellsOf(Features, True, False), 'EC cells: keyboard-leds with PWM_KEYB');
  Features[0] := Features[0] or (1 shl EcFeatureLed);
  Check(EcCellLeds in EcCellsOf(Features, True, False), 'EC cells: led with LED');
  Check(StrPas(EcCellFunction(EcCellLeds)) = 'cros-ec.led', 'EC cells: the lights'' function');
  Features[1] := 1 shl (EcFeatureUcsiPpm - 32);
  Check(EcHasFeature(Features, EcFeatureUcsiPpm) and not EcHasFeature(Features, 55), 'EC cells: a second-word feature');
  Check(not EcHasFeature(Features, 64), 'EC cells: no feature past 63');
  Check(StrPas(EcCellFunction(EcCellHwmon)) = 'cros-ec.hwmon', 'EC cells: the hwmon function''s name');
  Check(StrPas(EcCellInstance(EcCellUsbPdCharger)) = 'usbpd-charger', 'EC cells: the USB-C cell''s place');
end;

procedure TestBacklightLevels;
const
  { _BCL: AC 80, battery 50, then 0-100 by tens, 50 repeated, out of order. }
  List: array[0..13] of LongWord = (80, 50, 0, 10, 20, 30, 40, 50, 60, 70, 100, 90, 80, 50);
var
  Levels: TFirmwareLevels;
begin
  FirmwareLevelsFromList(List, Length(List), Levels);
  CheckNumber(Levels.Count, 11, '_BCL levels without defaults or repeats');
  CheckNumber(Levels.Levels[0], 0, 'lowest level');
  CheckNumber(Levels.Levels[10], 100, 'highest level');
  CheckNumber(Levels.Levels[9], 90, 'sorted');
  CheckNumber(FirmwareLevelOf(Levels, 1000), 100, 'full scale: the highest level');
  CheckNumber(FirmwareLevelOf(Levels, 0), 0, 'zero: the lowest');
  CheckNumber(FirmwareLevelOf(Levels, 500), 50, 'half');
  CheckNumber(FirmwareLevelOf(Levels, 449), 40, 'nearest below');
  CheckNumber(FirmwareLevelOf(Levels, 451), 50, 'nearest above');
  CheckNumber(ScaleLevelOf(Levels, 70), 700, 'level 70 is 70%');
  CheckNumber(ScaleLevelOf(Levels, 73), 700, 'a level not listed: the nearest');
  FirmwareLevelsFromList(List, 2, Levels);
  CheckNumber(Levels.Count, 0, 'only the defaults: no levels');
  CheckNumber(FirmwareLevelOf(Levels, 500), 0, 'no levels: 0');
  CheckNumber(StepBacklightLevel(500, True), 600, 'up a tenth');
  CheckNumber(StepBacklightLevel(550, True), 600, 'up to the next tenth');
  CheckNumber(StepBacklightLevel(1000, True), 1000, 'up stops at full');
  CheckNumber(StepBacklightLevel(550, False), 500, 'down to the tenth below');
  CheckNumber(StepBacklightLevel(500, False), 400, 'down a tenth');
  CheckNumber(StepBacklightLevel(100, False), BacklightLowestKeyLevel, 'down stops above black');
  CheckNumber(StepBacklightLevel(BacklightLowestKeyLevel, False), BacklightLowestKeyLevel, 'and stays');
  CheckNumber(StepBacklightLevel(BacklightLowestKeyLevel, True), 100, 'up from the lowest');
  CheckNumber(SixteenBitLevelOf(1000), $FFFF, '16-bit full');
  CheckNumber(SixteenBitLevelOf(0), 0, '16-bit off');
  CheckNumber(SixteenBitLevelOf(500), $7FFF, '16-bit half');
end;

begin
  TestRequests;
  TestResponses;
  TestMemoryMap;
  TestVersion;
  TestTransport;
  TestBacklightLevels;
  TestEcCells;
  TestStandby;
  TestSensors;
  TestMotionSensors;
  TestPeripherals;
  TestMsiEc;
  TestAccelerometers;
  if Failures > 0 then
  begin
    WriteLn(Format('LAPTOP PLATFORM TEST FAILED: %d of %d checks', [Failures, Checks]));
    Halt(1);
  end;
  WriteLn(Format('LAPTOP PLATFORM TEST PASSED (%d checks)', [Checks]));
end.
