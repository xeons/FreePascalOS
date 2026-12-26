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
  MSI laptops' embedded controller maps (Linux 7.3.7's msi-ec.c and
  msi-ec.h): the firmware version at A0h (12 bytes, with its date at ACh
  and time at B4h), and for each firmware version Linux knows the
  configuration of its EC memory - all 15 of them, every field as Linux
  has it (MsiEcAddressUnknown, MSI_EC_ADDR_UNKNOWN and _UNSUPP both
  FF01h, where Linux does not know or the model lacks it): battery charge
  control, webcam, Fn/Win swap, cooler boost, shift and fan modes, super
  battery, the processor's and graphics' temperatures and fan speeds,
  the mute LEDs, the keyboard backlight.

  Linux 7.3.7 uses only the charge control of the configuration found:
  charge_control_start_threshold and charge_control_end_threshold on
  every battery, both kept at the same address (the start threshold is
  the end one less 10, by their offsets). A value outside the range
  (80h when no limit was set) reads as the range's top; a threshold
  written must land in the range. A firmware version not in the table
  is refused, saying whether it was a version at all (isgraph).

  No hardware here: the host test (tools/LaptopPlatformTest) checks it
  against msi-ec.c's tables.
}
unit Drivers.MsiEcConfigurations;

{$mode objfpc}

interface

const
  MsiEcAddressUnknown = $FF01;
  MsiEcFirmwareVersionAddress = $A0;
  MsiEcFirmwareDateAddress = $AC;
  MsiEcFirmwareTimeAddress = $B4;
  MsiEcFirmwareVersionLength = 12;
  MsiEcFirmwareDateLength = 8;
  MsiEcFirmwareTimeLength = 8;
  MsiEcConfigurationCount = 15;
  MsiEcFirmwareCount = 31;

type
  TMsiEcMode = record
    Name: PChar;
    Value: LongInt;
  end;

  TMsiEcChargeControl = record
    Address: LongInt;
    OffsetStart: LongInt;
    OffsetEnd: LongInt;
    RangeMinimum: LongInt;
    RangeMaximum: LongInt;
  end;

  TMsiEcWebcam = record
    Address: LongInt;
    BlockAddress: LongInt;
    Bit: LongInt;
  end;

  TMsiEcBitSwitch = record
    Address: LongInt;
    Bit: LongInt;
  end;

  TMsiEcModeSwitch = record
    Address: LongInt;
    Modes: array[0..4] of TMsiEcMode;
  end;

  TMsiEcSuperBattery = record
    Address: LongInt;
    Mask: LongInt;
  end;

  TMsiEcProcessor = record
    RealtimeTemperatureAddress: LongInt;
    RealtimeFanSpeedAddress: LongInt;
    RealtimeFanSpeedBaseMinimum: LongInt;
    RealtimeFanSpeedBaseMaximum: LongInt;
    BasicFanSpeedAddress: LongInt;
    BasicFanSpeedBaseMinimum: LongInt;
    BasicFanSpeedBaseMaximum: LongInt;
  end;

  TMsiEcGraphics = record
    RealtimeTemperatureAddress: LongInt;
    RealtimeFanSpeedAddress: LongInt;
  end;

  TMsiEcLeds = record
    MicrophoneMuteAddress: LongInt;
    MuteAddress: LongInt;
    Bit: LongInt;
  end;

  TMsiEcKeyboardBacklight = record
    ModeAddress: LongInt;
    Modes: array[0..1] of LongInt;
    MaximumMode: LongInt;
    StateAddress: LongInt;
    StateBaseValue: LongInt;
    MaximumState: LongInt;
  end;

  PMsiEcConfiguration = ^TMsiEcConfiguration;
  TMsiEcConfiguration = record
    ChargeControl: TMsiEcChargeControl;
    Webcam: TMsiEcWebcam;
    FnWinSwap: TMsiEcBitSwitch;
    CoolerBoost: TMsiEcBitSwitch;
    ShiftMode: TMsiEcModeSwitch;
    SuperBattery: TMsiEcSuperBattery;
    FanMode: TMsiEcModeSwitch;
    Cpu: TMsiEcProcessor;
    Gpu: TMsiEcGraphics;
    Leds: TMsiEcLeds;
    KeyboardBacklight: TMsiEcKeyboardBacklight;
  end;

  TMsiEcFirmware = record
    Firmware: PChar;
    Configuration: Integer;
  end;

  TMsiEcLookup = (
    MsiEcFound,
    { Not a version: a byte that is no printable character (isgraph). }
    MsiEcNoValidVersion,
    MsiEcUnsupportedVersion);

{ load_configuration: the configuration of the firmware version Version
  (MsiEcFirmwareVersionLength bytes as read). }
function FindMsiEcConfiguration(Version: PChar; out Index: Integer): TMsiEcLookup;
function MsiEcConfiguration(Index: Integer): PMsiEcConfiguration;
{ The table's firmware versions (CONFn's allowed_fw, in order). }
function MsiEcFirmware(Index: Integer): TMsiEcFirmware;
{ charge_control_threshold_show: the percentage the EC's byte Value
  says for Offset (OffsetStart or OffsetEnd). }
function MsiEcThresholdShown(constref Control: TMsiEcChargeControl; Offset: LongInt; Value: Byte): LongInt;
{ charge_control_threshold_store: the byte to write for Percent, False
  if it lands outside the range (-EINVAL; Percent as kstrtou8 takes
  it: 0 to 255, the byte sum wrapping as Linux's u8 does). }
function MsiEcThresholdStored(constref Control: TMsiEcChargeControl; Offset: LongInt; Percent: LongInt;
  out Value: Byte): Boolean;

implementation

const
  Configurations: array[0..MsiEcConfigurationCount - 1] of TMsiEcConfiguration = (
    { CONF0 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: 0);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'basic'; Value: $4D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: $89; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2B; MuteAddress: $2C; Bit: 2);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $F3; StateBaseValue: $80; MaximumState: 3)),
    { CONF1 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: 0);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'basic'; Value: $4D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: $89; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2B; MuteAddress: $2C; Bit: 2);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $F3; StateBaseValue: $80; MaximumState: 3)),
    { CONF2 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: $EB; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'basic'; Value: $4D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: $89; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2C; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF3 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: $EB; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'basic'; Value: $4D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $C9; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: $89; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2B; MuteAddress: $2C; Bit: 1);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF4 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: MsiEcAddressUnknown; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: MsiEcAddressUnknown; MuteAddress: MsiEcAddressUnknown; Bit: 1);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: MsiEcAddressUnknown; StateBaseValue: $80; MaximumState: 3)),
    { CONF5 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: $2B; MuteAddress: $2C; Bit: 2);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: MsiEcAddressUnknown; StateBaseValue: $80; MaximumState: 3)),
    { CONF6 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: MsiEcAddressUnknown; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0)));
      SuperBattery: (Address: $D5; Mask: $F);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $C9; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: MsiEcAddressUnknown; MuteAddress: MsiEcAddressUnknown; Bit: 2);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: MsiEcAddressUnknown; StateBaseValue: $80; MaximumState: 3)),
    { CONF7 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: MsiEcAddressUnknown; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $C9; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: MsiEcAddressUnknown; MuteAddress: $2C; Bit: 2);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: $F3; StateBaseValue: $80; MaximumState: 3)),
    { CONF8 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: MsiEcAddressUnknown; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: $EB; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'basic'; Value: $4D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: MsiEcAddressUnknown; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: MsiEcAddressUnknown; StateBaseValue: $80; MaximumState: 3)),
    { CONF9 } (
      ChargeControl: (Address: $EF; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $BF; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $F2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $F4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $0; RealtimeFanSpeedBaseMaximum: $96; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: $2B; MuteAddress: $2C; Bit: 2);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: $F3; StateBaseValue: $80; MaximumState: 3)),
    { CONF10 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: MsiEcAddressUnknown; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0)));
      SuperBattery: (Address: $E5; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2C; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF11 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: MsiEcAddressUnknown; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: $EB; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $4D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: MsiEcAddressUnknown; RealtimeFanSpeedBaseMinimum: 0; RealtimeFanSpeedBaseMaximum: 0; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: 0; BasicFanSpeedBaseMaximum: 0);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: MsiEcAddressUnknown);
      Leds: (MicrophoneMuteAddress: $2C; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: (0, 0); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF12 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'sport'; Value: $C0), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $19; RealtimeFanSpeedBaseMaximum: $37; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: MsiEcAddressUnknown; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: MsiEcAddressUnknown; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF13 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: MsiEcAddressUnknown; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $0; RealtimeFanSpeedBaseMaximum: $96; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2C; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: $2C; Modes: ($0, $8); MaximumMode: 1; StateAddress: $D3; StateBaseValue: $80; MaximumState: 3)),
    { CONF14 } (
      ChargeControl: (Address: $D7; OffsetStart: $8A; OffsetEnd: $80; RangeMinimum: $8A; RangeMaximum: $E4);
      Webcam: (Address: $2E; BlockAddress: $2F; Bit: 1);
      FnWinSwap: (Address: $E8; Bit: 4);
      CoolerBoost: (Address: $98; Bit: 7);
      ShiftMode: (Address: $D2; Modes: ((Name: 'eco'; Value: $C2), (Name: 'comfort'; Value: $C1), (Name: 'turbo'; Value: $C4), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      SuperBattery: (Address: $EB; Mask: $F);
      FanMode: (Address: $D4; Modes: ((Name: 'auto'; Value: $D), (Name: 'silent'; Value: $1D), (Name: 'advanced'; Value: $8D), (Name: nil; Value: 0), (Name: nil; Value: 0)));
      Cpu: (RealtimeTemperatureAddress: $68; RealtimeFanSpeedAddress: $71; RealtimeFanSpeedBaseMinimum: $0; RealtimeFanSpeedBaseMaximum: $96; BasicFanSpeedAddress: MsiEcAddressUnknown; BasicFanSpeedBaseMinimum: $0; BasicFanSpeedBaseMaximum: $F);
      Gpu: (RealtimeTemperatureAddress: $80; RealtimeFanSpeedAddress: $89);
      Leds: (MicrophoneMuteAddress: $2C; MuteAddress: $2D; Bit: 1);
      KeyboardBacklight: (ModeAddress: MsiEcAddressUnknown; Modes: ($0, $8); MaximumMode: 1; StateAddress: MsiEcAddressUnknown; StateBaseValue: $80; MaximumState: 3))
  );

  Firmwares: array[0..MsiEcFirmwareCount - 1] of TMsiEcFirmware = (
    (Firmware: '14C1EMS1.012'; Configuration: 0),
    (Firmware: '14C1EMS1.101'; Configuration: 0),
    (Firmware: '14C1EMS1.102'; Configuration: 0),
    (Firmware: '17F2EMS1.103'; Configuration: 1),
    (Firmware: '17F2EMS1.104'; Configuration: 1),
    (Firmware: '17F2EMS1.106'; Configuration: 1),
    (Firmware: '17F2EMS1.107'; Configuration: 1),
    (Firmware: '1552EMS1.118'; Configuration: 2),
    (Firmware: '1592EMS1.111'; Configuration: 3),
    (Firmware: '16V4EMS1.114'; Configuration: 4),
    (Firmware: '158LEMS1.103'; Configuration: 5),
    (Firmware: '158LEMS1.105'; Configuration: 5),
    (Firmware: '158LEMS1.106'; Configuration: 5),
    (Firmware: '1542EMS1.102'; Configuration: 6),
    (Firmware: '1542EMS1.104'; Configuration: 6),
    (Firmware: '17FKEMS1.108'; Configuration: 7),
    (Firmware: '17FKEMS1.109'; Configuration: 7),
    (Firmware: '17FKEMS1.10A'; Configuration: 7),
    (Firmware: '14F1EMS1.115'; Configuration: 8),
    (Firmware: '14JKEMS1.104'; Configuration: 9),
    (Firmware: '1582EMS1.107'; Configuration: 10),
    (Firmware: '1583EMS1.109'; Configuration: 10),
    (Firmware: '16S6EMS1.111'; Configuration: 11),
    (Firmware: '1552EMS1.115'; Configuration: 11),
    (Firmware: '16R6EMS1.104'; Configuration: 12),
    (Firmware: '1594EMS1.109'; Configuration: 13),
    (Firmware: '17L1EMS1.107'; Configuration: 13),
    (Firmware: '1824EMS1.108'; Configuration: 14),
    (Firmware: '182LIMS1.108'; Configuration: 14),
    (Firmware: '182LIMS1.111'; Configuration: 14),
    (Firmware: '182KIMS1.113'; Configuration: 14)
  );

function SameVersion(Version, Firmware: PChar): Boolean;
var
  Index: Integer;
begin
  { match_string against the version read: the table's string and the
    buffer (zero-terminated after its 12 bytes) the same. }
  Index := 0;
  while (Firmware[Index] <> #0) and (Index < MsiEcFirmwareVersionLength) and (Version[Index] = Firmware[Index]) do
    Inc(Index);
  Result := (Firmware[Index] = #0) and ((Index = MsiEcFirmwareVersionLength) or (Version[Index] = #0));
end;

function FindMsiEcConfiguration(Version: PChar; out Index: Integer): TMsiEcLookup;
var
  Entry: Integer;
  Position: Integer;
begin
  Index := -1;
  for Entry := 0 to MsiEcFirmwareCount - 1 do
    if SameVersion(Version, Firmwares[Entry].Firmware) then
    begin
      Index := Firmwares[Entry].Configuration;
      Exit(MsiEcFound);
    end;
  for Position := 0 to MsiEcFirmwareVersionLength - 1 do
    if (Version[Position] <= ' ') or (Version[Position] > '~') then
      Exit(MsiEcNoValidVersion);
  Result := MsiEcUnsupportedVersion;
end;

function MsiEcConfiguration(Index: Integer): PMsiEcConfiguration;
begin
  if (Index < 0) or (Index >= MsiEcConfigurationCount) then
    Exit(nil);
  Result := @Configurations[Index];
end;

function MsiEcFirmware(Index: Integer): TMsiEcFirmware;
begin
  Result := Firmwares[Index];
end;

function MsiEcThresholdShown(constref Control: TMsiEcChargeControl; Offset: LongInt; Value: Byte): LongInt;
var
  Shown: LongInt;
begin
  Shown := Value;
  if (Shown < Control.RangeMinimum) or (Shown > Control.RangeMaximum) then
    Shown := Control.RangeMaximum;
  Result := Shown - Offset;
end;

function MsiEcThresholdStored(constref Control: TMsiEcChargeControl; Offset: LongInt; Percent: LongInt;
  out Value: Byte): Boolean;
begin
  Value := 0;
  if (Percent < 0) or (Percent > 255) then
    Exit(False);
  { u8 wdata += offset. }
  Value := Byte((Percent + Offset) and $FF);
  Result := (Value >= Control.RangeMinimum) and (Value <= Control.RangeMaximum);
end;

end.
