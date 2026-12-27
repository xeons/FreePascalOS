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
  UHS-I's signal voltage switch (Linux's drivers/mmc/core/core.c,
  mmc_set_uhs_voltage and mmc_host_set_uhs_voltage), for an SD card
  that accepted 1.8 V signalling (S18A in its ACMD41 answer):

    CMD11 (SD_SWITCH_VOLTAGE, R1); an R1 error bit fails it (no power
    cycle); 1 ms, then the card must hold DAT[0:3] low (card_busy);
    the clock gated (ios.clock 0), the host's signalling to 1.8 V, the
    clock kept gated 10 ms (the specification asks 5), then given back;
    1 ms, and the card must have let DAT[0:3] go high.

  A switch that did not take (the card not busy after CMD11, the host
  not switching, the lines still low) is "try again" (EAGAIN) after a
  power cycle at the OCR given; CMD11 itself failing is a plain failure,
  also after a power cycle. Without a host voltage switch there is no
  UHS-I (EPERM); without a busy check the switch is not verified.
}
unit Drivers.Mmc.Voltage;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host;

type
  TUhsVoltageResult = (UhsVoltageSwitched, UhsVoltageTryAgain, UhsVoltageFailed);

{ mmc_set_uhs_voltage; Ocr the power cycle's (mmc_sd_get_cid's pocr). }
function MmcSetUhsVoltage(Host: PMmcHost; Ocr: LongWord): TUhsVoltageResult;
{ mmc_host_set_uhs_voltage: the host to 1.8 V with the clock gated. }
function MmcHostSetUhsVoltage(Host: PMmcHost): Boolean;

implementation

uses
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform{$else}Kernel.Scheduler{$endif};

const
  SdSwitchVoltage = 11;
  { R1_ERROR: the card's general error bit. }
  R1Error = LongWord(1) shl 19;
  ClockGatedMilliseconds = 10;

function MmcHostSetUhsVoltage(Host: PMmcHost): Boolean;
var
  Clock: LongWord;
begin
  { The clock gated for the switch (at least 5 ms, as the SD
    specification has it). }
  Clock := Host^.Ios.ClockHertz;
  MmcSetClock(Host, 0);
  if not MmcSetSignalVoltage(Host, True) then
    Exit(False);
  SleepMilliseconds(ClockGatedMilliseconds);
  MmcSetClock(Host, Clock);
  Result := True;
end;

function CardIsBusy(Host: PMmcHost): Boolean;
begin
  Result := Host^.Operations.CardBusy(Host^.Context);
end;

function MmcSetUhsVoltage(Host: PMmcHost; Ocr: LongWord): TUhsVoltageResult;
var
  Command: TMmcCommand;
  HasBusy: Boolean;
begin
  if not Assigned(Host^.Operations.SwitchSignalVoltage) then
    Exit(UhsVoltageFailed);
  HasBusy := Assigned(Host^.Operations.CardBusy);
  Result := UhsVoltageSwitched;
  if not MmcWaitForCommand(Host, SdSwitchVoltage, 0, MmcResponseR1, Command) then
    Result := UhsVoltageFailed
  else
  begin
    if (Command.Response[0] and R1Error) <> 0 then
      Exit(UhsVoltageFailed);
    { The card drives CMD and DAT[0:3] low right after CMD11's
      response; 1 ms to be sure. }
    SleepMilliseconds(1);
    if HasBusy and not CardIsBusy(Host) then
      Result := UhsVoltageTryAgain
    else if not MmcHostSetUhsVoltage(Host) then
      { CMD11 went: a power cycle is needed anyway. }
      Result := UhsVoltageTryAgain
    else
    begin
      { At least 1 ms; a card that did not switch holds DAT[0:3] low. }
      SleepMilliseconds(1);
      if HasBusy and CardIsBusy(Host) then
        Result := UhsVoltageTryAgain;
    end;
  end;
  if Result <> UhsVoltageSwitched then
    MmcPowerCycle(Host, Ocr);
end;

end.
