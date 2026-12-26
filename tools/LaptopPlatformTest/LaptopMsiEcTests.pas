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
  The MSI EC's tables (Drivers.MsiEcConfigurations) against Linux
  7.3.7's msi-ec.c: every firmware version of the 15 configurations
  (ALLOWED_FW_0 to ALLOWED_FW_14, the expected lists copied from it),
  fields of several configurations, the lookup's three answers
  (found, not a version, not supported) and the charge thresholds'
  arithmetic as charge_control_threshold_show and _store do it.
}
unit LaptopMsiEcTests;

{$mode objfpc}{$H+}

interface

procedure TestMsiEc;

implementation

uses
  SysUtils,
  LaptopTestChecks,
  Drivers.MsiEcConfigurations;

const
  { msi-ec.c's ALLOWED_FW_n lists, with the CONFn each belongs to. }
  ExpectedFirmwares: array[0..30] of record
    Version: string;
    Configuration: Integer;
  end = (
    (Version: '14C1EMS1.012'; Configuration: 0), (Version: '14C1EMS1.101'; Configuration: 0),
    (Version: '14C1EMS1.102'; Configuration: 0),
    (Version: '17F2EMS1.103'; Configuration: 1), (Version: '17F2EMS1.104'; Configuration: 1),
    (Version: '17F2EMS1.106'; Configuration: 1), (Version: '17F2EMS1.107'; Configuration: 1),
    (Version: '1552EMS1.118'; Configuration: 2),
    (Version: '1592EMS1.111'; Configuration: 3),
    (Version: '16V4EMS1.114'; Configuration: 4),
    (Version: '158LEMS1.103'; Configuration: 5), (Version: '158LEMS1.105'; Configuration: 5),
    (Version: '158LEMS1.106'; Configuration: 5),
    (Version: '1542EMS1.102'; Configuration: 6), (Version: '1542EMS1.104'; Configuration: 6),
    (Version: '17FKEMS1.108'; Configuration: 7), (Version: '17FKEMS1.109'; Configuration: 7),
    (Version: '17FKEMS1.10A'; Configuration: 7),
    (Version: '14F1EMS1.115'; Configuration: 8),
    (Version: '14JKEMS1.104'; Configuration: 9),
    (Version: '1582EMS1.107'; Configuration: 10), (Version: '1583EMS1.109'; Configuration: 10),
    (Version: '16S6EMS1.111'; Configuration: 11), (Version: '1552EMS1.115'; Configuration: 11),
    (Version: '16R6EMS1.104'; Configuration: 12),
    (Version: '1594EMS1.109'; Configuration: 13), (Version: '17L1EMS1.107'; Configuration: 13),
    (Version: '1824EMS1.108'; Configuration: 14), (Version: '182LIMS1.108'; Configuration: 14),
    (Version: '182LIMS1.111'; Configuration: 14), (Version: '182KIMS1.113'; Configuration: 14));

  { charge_control.address of CONF0 to CONF14. }
  ExpectedChargeAddresses: array[0..MsiEcConfigurationCount - 1] of LongInt = (
    $EF, $EF, $D7, $D7, $D7, $EF, $EF, $EF, $D7, $EF, $D7, $D7, $D7, $D7, $D7);
  { shift_mode.address and fan_mode.address. }
  ExpectedShiftAddresses: array[0..MsiEcConfigurationCount - 1] of LongInt = (
    $F2, $F2, $F2, $D2, $D2, $F2, $F2, $F2, $D2, $F2, $D2, $D2, $D2, $D2, $D2);
  ExpectedFanModeAddresses: array[0..MsiEcConfigurationCount - 1] of LongInt = (
    $F4, $F4, $D4, $D4, $D4, $F4, $F4, $F4, $D4, $F4, $D4, $D4, $D4, $D4, $D4);

function Lookup(const Version: string; out Index: Integer): TMsiEcLookup;
var
  Buffer: array[0..MsiEcFirmwareVersionLength] of Char;
  Position: Integer;
begin
  for Position := 0 to MsiEcFirmwareVersionLength do
    Buffer[Position] := #0;
  for Position := 1 to Length(Version) do
    if Position <= MsiEcFirmwareVersionLength then
      Buffer[Position - 1] := Version[Position];
  Result := FindMsiEcConfiguration(@Buffer[0], Index);
end;

procedure TestTable;
var
  Entry: Integer;
  Index: Integer;
  Firmware: TMsiEcFirmware;
  Configuration: PMsiEcConfiguration;
begin
  CheckNumber(MsiEcFirmwareCount, Length(ExpectedFirmwares), 'msi-ec: every allowed firmware version');
  for Entry := 0 to High(ExpectedFirmwares) do
  begin
    Firmware := MsiEcFirmware(Entry);
    Check(string(Firmware.Firmware) = ExpectedFirmwares[Entry].Version,
      'msi-ec: firmware ' + ExpectedFirmwares[Entry].Version + ' in its place');
    Check((Lookup(ExpectedFirmwares[Entry].Version, Index) = MsiEcFound) and
      (Index = ExpectedFirmwares[Entry].Configuration),
      'msi-ec: ' + ExpectedFirmwares[Entry].Version + ' finds CONF' + IntToStr(ExpectedFirmwares[Entry].Configuration));
  end;
  for Entry := 0 to MsiEcConfigurationCount - 1 do
  begin
    Configuration := MsiEcConfiguration(Entry);
    CheckNumber(Configuration^.ChargeControl.Address, ExpectedChargeAddresses[Entry],
      Format('msi-ec: CONF%d charge_control.address', [Entry]));
    CheckNumber(Configuration^.ChargeControl.OffsetStart, $8A, Format('msi-ec: CONF%d offset_start', [Entry]));
    CheckNumber(Configuration^.ChargeControl.OffsetEnd, $80, Format('msi-ec: CONF%d offset_end', [Entry]));
    CheckNumber(Configuration^.ChargeControl.RangeMinimum, $8A, Format('msi-ec: CONF%d range_min', [Entry]));
    CheckNumber(Configuration^.ChargeControl.RangeMaximum, $E4, Format('msi-ec: CONF%d range_max', [Entry]));
    CheckNumber(Configuration^.ShiftMode.Address, ExpectedShiftAddresses[Entry],
      Format('msi-ec: CONF%d shift_mode.address', [Entry]));
    CheckNumber(Configuration^.FanMode.Address, ExpectedFanModeAddresses[Entry],
      Format('msi-ec: CONF%d fan_mode.address', [Entry]));
    CheckNumber(Configuration^.CoolerBoost.Address, $98, Format('msi-ec: CONF%d cooler_boost.address', [Entry]));
    CheckNumber(Configuration^.CoolerBoost.Bit, 7, Format('msi-ec: CONF%d cooler_boost.bit', [Entry]));
    CheckNumber(Configuration^.KeyboardBacklight.StateBaseValue, $80, Format('msi-ec: CONF%d state_base_value', [Entry]));
    CheckNumber(Configuration^.KeyboardBacklight.MaximumState, 3, Format('msi-ec: CONF%d max_state', [Entry]));
  end;
  Check(MsiEcConfiguration(MsiEcConfigurationCount) = nil, 'msi-ec: no CONF15');

  { CONF0 whole, as msi-ec.c has it. }
  Configuration := MsiEcConfiguration(0);
  CheckNumber(Configuration^.Webcam.Address, $2E, 'msi-ec: CONF0 webcam.address');
  CheckNumber(Configuration^.Webcam.BlockAddress, $2F, 'msi-ec: CONF0 webcam.block_address');
  CheckNumber(Configuration^.Webcam.Bit, 1, 'msi-ec: CONF0 webcam.bit');
  CheckNumber(Configuration^.FnWinSwap.Address, $BF, 'msi-ec: CONF0 fn_win_swap.address');
  CheckNumber(Configuration^.FnWinSwap.Bit, 4, 'msi-ec: CONF0 fn_win_swap.bit');
  Check(string(Configuration^.ShiftMode.Modes[0].Name) = 'eco', 'msi-ec: CONF0 shift mode 0 eco');
  CheckNumber(Configuration^.ShiftMode.Modes[0].Value, $C2, 'msi-ec: CONF0 eco C2h');
  Check(string(Configuration^.ShiftMode.Modes[1].Name) = 'comfort', 'msi-ec: CONF0 shift mode 1 comfort');
  CheckNumber(Configuration^.ShiftMode.Modes[1].Value, $C1, 'msi-ec: CONF0 comfort C1h');
  Check(string(Configuration^.ShiftMode.Modes[2].Name) = 'sport', 'msi-ec: CONF0 shift mode 2 sport');
  CheckNumber(Configuration^.ShiftMode.Modes[2].Value, $C0, 'msi-ec: CONF0 sport C0h');
  Check(Configuration^.ShiftMode.Modes[3].Name = nil, 'msi-ec: CONF0 three shift modes');
  CheckNumber(Configuration^.SuperBattery.Address, MsiEcAddressUnknown, 'msi-ec: CONF0 super_battery unknown');
  Check(string(Configuration^.FanMode.Modes[0].Name) = 'auto', 'msi-ec: CONF0 fan mode auto');
  CheckNumber(Configuration^.FanMode.Modes[0].Value, $0D, 'msi-ec: CONF0 auto 0Dh');
  CheckNumber(Configuration^.FanMode.Modes[1].Value, $1D, 'msi-ec: CONF0 silent 1Dh');
  CheckNumber(Configuration^.FanMode.Modes[2].Value, $4D, 'msi-ec: CONF0 basic 4Dh');
  CheckNumber(Configuration^.FanMode.Modes[3].Value, $8D, 'msi-ec: CONF0 advanced 8Dh');
  CheckNumber(Configuration^.Cpu.RealtimeTemperatureAddress, $68, 'msi-ec: CONF0 cpu rt_temp_address');
  CheckNumber(Configuration^.Cpu.RealtimeFanSpeedAddress, $71, 'msi-ec: CONF0 cpu rt_fan_speed_address');
  CheckNumber(Configuration^.Cpu.RealtimeFanSpeedBaseMinimum, $19, 'msi-ec: CONF0 cpu rt_fan_speed_base_min');
  CheckNumber(Configuration^.Cpu.RealtimeFanSpeedBaseMaximum, $37, 'msi-ec: CONF0 cpu rt_fan_speed_base_max');
  CheckNumber(Configuration^.Cpu.BasicFanSpeedAddress, $89, 'msi-ec: CONF0 cpu bs_fan_speed_address');
  CheckNumber(Configuration^.Cpu.BasicFanSpeedBaseMaximum, $0F, 'msi-ec: CONF0 cpu bs_fan_speed_base_max');
  CheckNumber(Configuration^.Gpu.RealtimeTemperatureAddress, $80, 'msi-ec: CONF0 gpu rt_temp_address');
  CheckNumber(Configuration^.Gpu.RealtimeFanSpeedAddress, $89, 'msi-ec: CONF0 gpu rt_fan_speed_address');
  CheckNumber(Configuration^.Leds.MicrophoneMuteAddress, $2B, 'msi-ec: CONF0 micmute_led_address');
  CheckNumber(Configuration^.Leds.MuteAddress, $2C, 'msi-ec: CONF0 mute_led_address');
  CheckNumber(Configuration^.Leds.Bit, 2, 'msi-ec: CONF0 leds.bit');
  CheckNumber(Configuration^.KeyboardBacklight.ModeAddress, $2C, 'msi-ec: CONF0 bl_mode_address');
  CheckNumber(Configuration^.KeyboardBacklight.Modes[1], $08, 'msi-ec: CONF0 bl_modes[1]');
  CheckNumber(Configuration^.KeyboardBacklight.StateAddress, $F3, 'msi-ec: CONF0 bl_state_address');
  { CONF11's keyboard modes are empty in msi-ec.c. }
  CheckNumber(MsiEcConfiguration(11)^.KeyboardBacklight.Modes[1], 0, 'msi-ec: CONF11 no bl_modes');
end;

procedure TestLookup;
var
  Index: Integer;
begin
  Check(Lookup('17K4EMS1.108', Index) = MsiEcUnsupportedVersion, 'msi-ec: a version not in the table is refused');
  CheckNumber(Index, -1, 'msi-ec: with no configuration');
  Check(Lookup('14C1EMS1.10', Index) = MsiEcNoValidVersion,
    'msi-ec: a short version (a zero byte, not isgraph) is no valid version');
  Check(Lookup('14C1 MS1.012', Index) = MsiEcNoValidVersion, 'msi-ec: a space is no valid version');
  Check(Lookup('14c1EMS1.012', Index) = MsiEcUnsupportedVersion, 'msi-ec: the lookup is exact (match_string)');
end;

procedure TestThresholds;
var
  Control: TMsiEcChargeControl;
  Value: Byte;
begin
  Control := MsiEcConfiguration(0)^.ChargeControl;
  { The EC's byte E4h: no limit, 100% end and 90% start. }
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetEnd, $E4), 100, 'msi-ec: E4h shows end 100');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetStart, $E4), 90, 'msi-ec: E4h shows start 90');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetEnd, $D0), 80, 'msi-ec: D0h shows end 80');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetStart, $D0), 70, 'msi-ec: D0h shows start 70');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetEnd, $80), 100, 'msi-ec: 80h, out of range, shows the top');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetEnd, $FF), 100, 'msi-ec: FFh shows the top');
  CheckNumber(MsiEcThresholdShown(Control, Control.OffsetEnd, $8A), 10, 'msi-ec: 8Ah shows end 10');
  Check(MsiEcThresholdStored(Control, Control.OffsetEnd, 80, Value) and (Value = $D0), 'msi-ec: end 80 writes D0h');
  Check(MsiEcThresholdStored(Control, Control.OffsetStart, 70, Value) and (Value = $D0), 'msi-ec: start 70 writes D0h');
  Check(MsiEcThresholdStored(Control, Control.OffsetEnd, 100, Value) and (Value = $E4), 'msi-ec: end 100 writes E4h');
  Check(MsiEcThresholdStored(Control, Control.OffsetEnd, 10, Value) and (Value = $8A), 'msi-ec: end 10 writes 8Ah');
  Check(not MsiEcThresholdStored(Control, Control.OffsetEnd, 9, Value), 'msi-ec: end 9 is refused');
  Check(not MsiEcThresholdStored(Control, Control.OffsetEnd, 101, Value), 'msi-ec: end 101 is refused');
  Check(not MsiEcThresholdStored(Control, Control.OffsetStart, 91, Value), 'msi-ec: start 91 is refused');
  Check(MsiEcThresholdStored(Control, Control.OffsetStart, 0, Value) and (Value = $8A),
    'msi-ec: start 0 writes 8Ah (the range''s bottom)');
  { kstrtou8 then u8 arithmetic: 200 + 80h wraps to 48h, out of range. }
  Check(not MsiEcThresholdStored(Control, Control.OffsetEnd, 200, Value), 'msi-ec: a wrapped sum is refused');
  Check(not MsiEcThresholdStored(Control, Control.OffsetEnd, 256, Value), 'msi-ec: 256 is no u8');
end;

procedure TestMsiEc;
begin
  TestTable;
  TestLookup;
  TestThresholds;
end;

end.
