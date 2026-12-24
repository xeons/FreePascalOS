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
  The UHS-I card set up (Linux's drivers/mmc/core/sd.c,
  mmc_sd_init_uhs_card), once the card and host signal at 1.8 V:

    ACMD6 for the 4-bit bus (UHS-I has no 1-bit mode), the host to 4
    bits; the bus speed chosen (sd_update_bus_speed_mode: SDR104, DDR50,
    SDR50, SDR25, SDR12 as host and card both have them); the driver
    strength (sd_select_driver_type: the host's select_drive_strength,
    which neither of our hosts has, so type B stays and no switch
    goes); the current limit (sd_set_current_limit: CMD6 group 3 for
    SDR50, SDR104 and DDR50, 400, 600 or 800 mA as host and card allow);
    the bus speed (sd_set_bus_speed_mode: CMD6 group 0, then the timing
    and its clock, unless the card chose otherwise); then the tuning
    (mmc_sd_use_tuning: SDR50 and SDR104 always, DDR50 too with its
    failure forgiven). A card without the switch command class does
    none of it.

  Also mmc_sd_switch and mmc_app_cmd for Drivers.Mmc.SdCard.
}
unit Drivers.Mmc.SdUhs;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Mmc.SdSwitch;

const
  { CCC_SWITCH in the CSD's command classes. }
  CommandClassSwitch = 1 shl 10;

type
  TSdUhsResult = record
    { The card's sd_bus_speed and the timing set (MmcTimingLegacy if
      the card did not take it). }
    BusSpeed: Integer;
    Timing: TMmcTiming;
    { What failed (nil: nothing). }
    Failure: PChar;
  end;

{ mmc_app_cmd and the command (CMD55 to the card at Rca first). }
function SdApplicationCommand(Host: PMmcHost; Rca: LongWord; Opcode: Byte; Argument: LongWord;
  ResponseType: TMmcResponseType; out Command: TMmcCommand): Boolean;
{ mmc_sd_switch: CMD6's 64-byte status into Status. }
function SdSwitch(Host: PMmcHost; Mode: Boolean; Group: Integer; Value: Byte; Status: PByte;
  out Command: TMmcCommand): Boolean;
{ mmc_sd_init_uhs_card; False if it failed (the card's set up then
  fails, as in Linux). }
function SdInitializeUhsCard(Host: PMmcHost; Rca: LongWord; CommandClasses: LongWord;
  constref Caps: TSdSwitchCaps; var BusSpeed: Integer; out Outcome: TSdUhsResult): Boolean;

implementation

const
  SdSwitchFunction = 6;
  MmcApplicationCommand = 55;
  SdAppSetBusWidth = 6;
  { SD_BUS_WIDTH_4 (ACMD6's argument). }
  SdBusWidth4Argument = 2;
  SwitchStatusBytes = 64;

function SdApplicationCommand(Host: PMmcHost; Rca: LongWord; Opcode: Byte; Argument: LongWord;
  ResponseType: TMmcResponseType; out Command: TMmcCommand): Boolean;
begin
  Result := MmcWaitForCommand(Host, MmcApplicationCommand, Rca shl 16, MmcResponseR1, Command) and
    MmcWaitForCommand(Host, Opcode, Argument, ResponseType, Command);
end;

function SdSwitch(Host: PMmcHost; Mode: Boolean; Group: Integer; Value: Byte; Status: PByte;
  out Command: TMmcCommand): Boolean;
begin
  Result := MmcWaitForDataCommand(Host, SdSwitchFunction, SdSwitchArgument(Mode, Group, Value), True, 1,
    SwitchStatusBytes, Status, Command);
end;

function TimingOf(Index: Integer): TMmcTiming;
begin
  case Index of
    3: Result := MmcTimingUhsSdr12;
    4: Result := MmcTimingUhsSdr25;
    5: Result := MmcTimingUhsSdr50;
    6: Result := MmcTimingUhsSdr104;
    7: Result := MmcTimingUhsDdr50;
  else
    Result := MmcTimingLegacy;
  end;
end;

{ sd_set_current_limit. }
function SetCurrentLimit(Host: PMmcHost; BusSpeed: Integer; constref Caps: TSdSwitchCaps; Status: PByte): Boolean;
var
  Limit: Integer;
  Command: TMmcCommand;
begin
  Result := True;
  Limit := ChooseCurrentLimit(BusSpeed, MmcHostMaximumCurrent(Host), Caps.CurrentLimits);
  if Limit = SdCurrentLimit200 then
    Exit;
  { A card that chose another limit is only warned of in Linux. }
  Result := SdSwitch(Host, SdSwitchSet, SdGroupCurrentLimit, Byte(Limit), Status, Command);
end;

{ sd_set_bus_speed_mode. }
function SetBusSpeedMode(Host: PMmcHost; BusSpeed: Integer; Status: PByte; var Outcome: TSdUhsResult): Boolean;
var
  Setting: TSdBusSpeedSetting;
  Command: TMmcCommand;
begin
  Result := True;
  Setting := BusSpeedSetting(BusSpeed);
  if not Setting.Valid then
    Exit;
  if not SdSwitch(Host, SdSwitchSet, SdGroupBusSpeed, Byte(BusSpeed), Status, Command) then
    Exit(False);
  if SwitchResult(Status, SdGroupBusSpeed) <> BusSpeed then
    Exit;
  Outcome.Timing := TimingOf(Setting.TimingIndex);
  MmcSetTiming(Host, Outcome.Timing);
  MmcSetClock(Host, Setting.MaximumHertz);
end;

function SdInitializeUhsCard(Host: PMmcHost; Rca: LongWord; CommandClasses: LongWord;
  constref Caps: TSdSwitchCaps; var BusSpeed: Integer; out Outcome: TSdUhsResult): Boolean;
var
  Status: array[0..SwitchStatusBytes - 1] of Byte;
  Command: TMmcCommand;
begin
  Outcome.BusSpeed := BusSpeed;
  Outcome.Timing := MmcTimingLegacy;
  Outcome.Failure := nil;
  if (CommandClasses and CommandClassSwitch) = 0 then
    Exit(True);
  Result := False;
  Outcome.Failure := 'UHS-I 4-bit bus (ACMD6)';
  if not SdApplicationCommand(Host, Rca, SdAppSetBusWidth, SdBusWidth4Argument, MmcResponseR1, Command) then
    Exit;
  MmcSetBusWidth(Host, MmcBusWidth4);
  if MmcHostCanUhs(Host) then
    BusSpeed := ChooseBusSpeed(Host^.Capabilities, Caps.BusModes, BusSpeed)
  else
    BusSpeed := SdBusSpeedSdr12;
  Outcome.BusSpeed := BusSpeed;
  { sd_select_driver_type: no host here selects a drive strength. }
  Outcome.Failure := 'UHS-I current limit (CMD6)';
  if not SetCurrentLimit(Host, BusSpeed, Caps, @Status[0]) then
    Exit;
  Outcome.Failure := 'UHS-I bus speed (CMD6)';
  if not SetBusSpeedMode(Host, BusSpeed, @Status[0], Outcome) then
    Exit;
  case Host^.Ios.Timing of
    MmcTimingUhsSdr50, MmcTimingUhsSdr104:
      begin
        Outcome.Failure := 'UHS-I tuning (CMD19)';
        if not MmcExecuteTuning(Host, MmcSendTuningBlock) then
          Exit;
      end;
    MmcTimingUhsDdr50:
      { CMD19 is defined for DDR50 too from version 3.01; its failure
        is forgiven. }
      MmcExecuteTuning(Host, MmcSendTuningBlock);
  end;
  Outcome.Failure := nil;
  Result := True;
end;

end.
