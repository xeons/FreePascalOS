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
  The pure parts of SD's CMD6 (SWITCH_FUNC) and the SCR as Linux's
  drivers/mmc/core/sd.c and sd_ops.c use them, host tested
  (tools/RtsxUsbTest):

  - the argument (mmc_sd_switch): mode in bit 31 (0 check, 1 set), the
    six function groups in nibbles 0-23 left at Fh (no change) but the
    one chosen; group 0 is the bus speed (access mode), 2 the driver
    strength, 3 the current limit (7.3.7's numbering);
  - the 64-byte switch status, big-endian: what the card offers
    (mmc_read_switch: byte 13 the bus speed modes, 9 the driver types,
    6-7 the current limits) and what a set chose (byte 16's low nibble
    for the bus speed, 15's low and high nibbles for driver strength
    and current limit);
  - sd_update_bus_speed_mode's choice from the host's MMC_CAP_UHS_* and
    the card's modes, sd_set_bus_speed_mode's timing and clock for it,
    sd_set_current_limit's limit from the host's current and the card's;
  - the SCR (mmc_decode_scr): structure, specification versions (with
    the 3.0 and 4.0 bits), bus widths, the erased byte, CMD support.
}
unit Drivers.Mmc.SdSwitch;

{$mode objfpc}
{$pointermath on}

interface

const
  { mmc_sd_switch's mode (SD_SWITCH_CHECK, SD_SWITCH_SET). }
  SdSwitchCheck = False;
  SdSwitchSet = True;
  { The function groups (7.3.7's mmc_sd_switch group argument). }
  SdGroupBusSpeed = 0;
  SdGroupDriverStrength = 2;
  SdGroupCurrentLimit = 3;

  { Bus speeds (UHS_*_BUS_SPEED, HIGH_SPEED_BUS_SPEED) and their bits in
    the card's modes (SD_MODE_*). }
  SdBusSpeedSdr12 = 0;
  SdBusSpeedHigh = 1;
  SdBusSpeedSdr25 = 1;
  SdBusSpeedSdr50 = 2;
  SdBusSpeedSdr104 = 3;
  SdBusSpeedDdr50 = 4;
  SdModeHighSpeed = 1 shl SdBusSpeedHigh;
  SdModeUhsSdr12 = 1 shl SdBusSpeedSdr12;
  SdModeUhsSdr25 = 1 shl SdBusSpeedSdr25;
  SdModeUhsSdr50 = 1 shl SdBusSpeedSdr50;
  SdModeUhsSdr104 = 1 shl SdBusSpeedSdr104;
  SdModeUhsDdr50 = 1 shl SdBusSpeedDdr50;

  { Driver types (SD_DRIVER_TYPE_*). }
  SdDriverTypeB = $01;
  SdDriverTypeA = $02;
  SdDriverTypeC = $04;
  SdDriverTypeD = $08;

  { Current limits (SD_SET_CURRENT_LIMIT_*) and the card's bits for them
    (SD_MAX_CURRENT_*). }
  SdCurrentLimit200 = 0;
  SdCurrentLimit400 = 1;
  SdCurrentLimit600 = 2;
  SdCurrentLimit800 = 3;
  SdMaximumCurrent200 = 1 shl SdCurrentLimit200;
  SdMaximumCurrent400 = 1 shl SdCurrentLimit400;
  SdMaximumCurrent600 = 1 shl SdCurrentLimit600;
  SdMaximumCurrent800 = 1 shl SdCurrentLimit800;

  { Clocks (HIGH_SPEED_MAX_DTR, UHS_*_MAX_DTR). }
  SdHighSpeedMaximumHertz = 50000000;
  SdUhsSdr104MaximumHertz = 208000000;
  SdUhsSdr50MaximumHertz = 100000000;
  SdUhsDdr50MaximumHertz = 50000000;
  SdUhsSdr25MaximumHertz = 50000000;
  SdUhsSdr12MaximumHertz = 25000000;

  { The host's UHS-I capabilities, as Drivers.Mmc.Host's MmcCapUhs* (and
    Linux's MMC_CAP_UHS_*). }
  SwitchCapUhsSdr12 = LongWord(1) shl 16;
  SwitchCapUhsSdr25 = LongWord(1) shl 17;
  SwitchCapUhsSdr50 = LongWord(1) shl 18;
  SwitchCapUhsSdr104 = LongWord(1) shl 19;
  SwitchCapUhsDdr50 = LongWord(1) shl 20;

  { SCR_SPEC_VER_*. }
  ScrSpecificationVersion0 = 0;
  ScrSpecificationVersion1 = 1;
  ScrSpecificationVersion2 = 2;
  { SD_SCR_BUS_WIDTH_1, _4. }
  ScrBusWidth1 = 1 shl 0;
  ScrBusWidth4 = 1 shl 2;

type
  { What mmc_read_switch keeps (card->sw_caps). }
  TSdSwitchCaps = record
    HighSpeedMaximumHertz: LongWord;
    BusModes: Byte;
    DriverTypes: Byte;
    CurrentLimits: Word;
  end;

  { The SCR as mmc_decode_scr reads it (card->scr). }
  TSdScr = record
    Structure: Byte;
    SpecificationVersion: Byte;
    BusWidths: Byte;
    Specification3: Boolean;
    Specification4: Boolean;
    SpecificationX: Byte;
    Commands: Byte;
    ErasedByte: Byte;
  end;

  { A bus speed's timing (as Drivers.Mmc.Host's TMmcTiming: 3 SDR12, 4
    SDR25, 5 SDR50, 6 SDR104, 7 DDR50) and clock. }
  TSdBusSpeedSetting = record
    Valid: Boolean;
    TimingIndex: Integer;
    MaximumHertz: LongWord;
  end;

{ mmc_sd_switch's argument. }
function SdSwitchArgument(Mode: Boolean; Group: Integer; Value: Byte): LongWord;
{ mmc_read_switch over a mode 0 status (Specification3: the SCR's
  sda_spec3; the high speed clock MaximumHighSpeedHertz, 0 the default). }
function ParseSwitchCaps(Status: PByte; Specification3: Boolean; MaximumHighSpeedHertz: LongWord): TSdSwitchCaps;
{ What a set chose: the bus speed (group 0), driver strength (2) or
  current limit (3). }
function SwitchResult(Status: PByte; Group: Integer): Byte;
{ sd_update_bus_speed_mode: the bus speed for the host's capabilities
  and the card's modes (Current: the card's sd_bus_speed so far, kept
  when nothing matches). }
function ChooseBusSpeed(HostCaps: LongWord; CardModes: Byte; Current: Integer): Integer;
{ sd_set_bus_speed_mode's timing and clock. }
function BusSpeedSetting(BusSpeed: Integer): TSdBusSpeedSetting;
{ sd_set_current_limit's limit (SdCurrentLimit200: no switch). }
function ChooseCurrentLimit(BusSpeed: Integer; HostMaximumCurrent: LongWord; CardLimits: Word): Integer;
{ mmc_decode_scr over the SCR's 8 bytes (most significant first); False
  for a structure other than 0 or bus widths without 1 and 4 bits. }
function DecodeScr(Scr: PByte; out Decoded: TSdScr): Boolean;

implementation

function SdSwitchArgument(Mode: Boolean; Group: Integer; Value: Byte): LongWord;
begin
  Value := Value and $F;
  Result := LongWord($00FFFFFF);
  if Mode then
    Result := Result or (LongWord(1) shl 31);
  Result := Result and not (LongWord($F) shl (Group * 4));
  Result := Result or (LongWord(Value) shl (Group * 4));
end;

function ParseSwitchCaps(Status: PByte; Specification3: Boolean; MaximumHighSpeedHertz: LongWord): TSdSwitchCaps;
begin
  Result.HighSpeedMaximumHertz := 0;
  Result.BusModes := 0;
  Result.DriverTypes := 0;
  Result.CurrentLimits := 0;
  if (Status[13] and SdModeHighSpeed) <> 0 then
  begin
    if MaximumHighSpeedHertz <> 0 then
      Result.HighSpeedMaximumHertz := MaximumHighSpeedHertz
    else
      Result.HighSpeedMaximumHertz := SdHighSpeedMaximumHertz;
  end;
  if Specification3 then
  begin
    Result.BusModes := Status[13];
    Result.DriverTypes := Status[9];
    Result.CurrentLimits := Word(Status[7]) or (Word(Status[6]) shl 8);
  end;
end;

function SwitchResult(Status: PByte; Group: Integer): Byte;
begin
  case Group of
    SdGroupBusSpeed: Result := Status[16] and $F;
    SdGroupDriverStrength: Result := Status[15] and $F;
    SdGroupCurrentLimit: Result := (Status[15] shr 4) and $F;
  else
    Result := $F;
  end;
end;

function ChooseBusSpeed(HostCaps: LongWord; CardModes: Byte; Current: Integer): Integer;
begin
  Result := Current;
  if ((HostCaps and SwitchCapUhsSdr104) <> 0) and ((CardModes and SdModeUhsSdr104) <> 0) then
    Result := SdBusSpeedSdr104
  else if ((HostCaps and SwitchCapUhsDdr50) <> 0) and ((CardModes and SdModeUhsDdr50) <> 0) then
    Result := SdBusSpeedDdr50
  else if ((HostCaps and (SwitchCapUhsSdr104 or SwitchCapUhsSdr50)) <> 0) and
          ((CardModes and SdModeUhsSdr50) <> 0) then
    Result := SdBusSpeedSdr50
  else if ((HostCaps and (SwitchCapUhsSdr104 or SwitchCapUhsSdr50 or SwitchCapUhsSdr25)) <> 0) and
          ((CardModes and SdModeUhsSdr25) <> 0) then
    Result := SdBusSpeedSdr25
  else if ((HostCaps and (SwitchCapUhsSdr104 or SwitchCapUhsSdr50 or SwitchCapUhsSdr25 or
            SwitchCapUhsSdr12)) <> 0) and ((CardModes and SdModeUhsSdr12) <> 0) then
    Result := SdBusSpeedSdr12;
end;

function BusSpeedSetting(BusSpeed: Integer): TSdBusSpeedSetting;
begin
  Result.Valid := True;
  case BusSpeed of
    SdBusSpeedSdr104:
      begin
        Result.TimingIndex := 6;
        Result.MaximumHertz := SdUhsSdr104MaximumHertz;
      end;
    SdBusSpeedDdr50:
      begin
        Result.TimingIndex := 7;
        Result.MaximumHertz := SdUhsDdr50MaximumHertz;
      end;
    SdBusSpeedSdr50:
      begin
        Result.TimingIndex := 5;
        Result.MaximumHertz := SdUhsSdr50MaximumHertz;
      end;
    SdBusSpeedSdr25:
      begin
        Result.TimingIndex := 4;
        Result.MaximumHertz := SdUhsSdr25MaximumHertz;
      end;
    SdBusSpeedSdr12:
      begin
        Result.TimingIndex := 3;
        Result.MaximumHertz := SdUhsSdr12MaximumHertz;
      end;
  else
    Result.Valid := False;
    Result.TimingIndex := 0;
    Result.MaximumHertz := 0;
  end;
end;

function ChooseCurrentLimit(BusSpeed: Integer; HostMaximumCurrent: LongWord; CardLimits: Word): Integer;
begin
  Result := SdCurrentLimit200;
  { Only SDR50, SDR104 and DDR50 define a current limit switch. }
  if (BusSpeed <> SdBusSpeedSdr50) and (BusSpeed <> SdBusSpeedSdr104) and (BusSpeed <> SdBusSpeedDdr50) then
    Exit;
  if (HostMaximumCurrent >= 800) and ((CardLimits and SdMaximumCurrent800) <> 0) then
    Result := SdCurrentLimit800
  else if (HostMaximumCurrent >= 600) and ((CardLimits and SdMaximumCurrent600) <> 0) then
    Result := SdCurrentLimit600
  else if (HostMaximumCurrent >= 400) and ((CardLimits and SdMaximumCurrent400) <> 0) then
    Result := SdCurrentLimit400;
end;

{ Bits High..Low of the SCR's 64 (bit 63 the top of byte 0). }
function ScrBits(Scr: PByte; High, Low: Integer): LongWord;
var
  Bit: Integer;
  Position: Integer;
begin
  Result := 0;
  for Bit := High downto Low do
  begin
    Position := 63 - Bit;
    Result := (Result shl 1) or ((Scr[Position div 8] shr (7 - Position mod 8)) and 1);
  end;
end;

function DecodeScr(Scr: PByte; out Decoded: TSdScr): Boolean;
begin
  Decoded.Structure := ScrBits(Scr, 63, 60);
  Decoded.SpecificationVersion := ScrBits(Scr, 59, 56);
  Decoded.BusWidths := ScrBits(Scr, 51, 48);
  Decoded.Specification3 := False;
  Decoded.Specification4 := False;
  Decoded.SpecificationX := 0;
  Decoded.Commands := 0;
  if Decoded.SpecificationVersion = ScrSpecificationVersion2 then
    Decoded.Specification3 := ScrBits(Scr, 47, 47) <> 0;
  if Decoded.Specification3 then
  begin
    Decoded.Specification4 := ScrBits(Scr, 42, 42) <> 0;
    Decoded.SpecificationX := ScrBits(Scr, 41, 38);
  end;
  if ScrBits(Scr, 55, 55) <> 0 then
    Decoded.ErasedByte := $FF
  else
    Decoded.ErasedByte := 0;
  if Decoded.Specification4 then
    Decoded.Commands := ScrBits(Scr, 35, 32)
  else if Decoded.Specification3 then
    Decoded.Commands := ScrBits(Scr, 33, 32);
  Result := (Decoded.Structure = 0) and ((Decoded.BusWidths and ScrBusWidth1) <> 0) and
    ((Decoded.BusWidths and ScrBusWidth4) <> 0);
end;

end.
