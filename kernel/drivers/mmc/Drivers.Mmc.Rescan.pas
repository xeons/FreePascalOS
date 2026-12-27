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
  Finding the card in a slot (Linux's drivers/mmc/core/core.c,
  mmc_rescan and mmc_rescan_try_freq): the bus powered up at an
  identification clock (f_init), the card's reset line pulsed where the
  host has one (mmc_hw_reset_for_init), then an SD memory card tried
  (Drivers.Mmc.SdCard), then an MMC or eMMC (Drivers.Mmc.MmcCard). A
  host that takes SDIO cards (MmcAttachAnyCard with a card record)
  has an SDIO card tried first, as Linux does: sdio_reset (CMD52 to
  the CCCR's ABORT), CMD0, CMD8 (mmc_send_if_cond, its answer not
  needed), then mmc_attach_sdio (Drivers.Mmc.Sdio). If none answers
  the bus is powered off and the next clock is tried: 400, 300, 200 and
  100 kHz (core.c's freqs), those above the host's f_max skipped (the
  last one then at f_max), none below its f_min, and the round ends
  with the first at or below f_min.

  When to look is the slot driver's, as mmc_rescan has it: a
  non-removable slot (an eMMC, MMC_CAP_NONREMOVABLE) is looked at once
  when the host starts ("Failed to initialize a non-removable card" if
  nothing answered) and never again; a removable one again on each card
  detect change (Drivers.Sdhci).
}
unit Drivers.Mmc.Rescan;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard,
  Drivers.Mmc.Sdio;

type
  { Why each kind of card did not come up (nil: not tried). }
  TMmcAttachFailure = record
    Power: PChar;
    Sd: PChar;
    Mmc: PChar;
    Sdio: PChar;
  end;

{ mmc_rescan's round on a host claimed and holding no card. True if a
  card came up (powered, its bus set); else the host is powered off and
  Failure says why, of the last clock tried. }
function MmcAttachCard(Host: PMmcHost; out Card: TMmcCard; out Failure: TMmcAttachFailure): Boolean;
{ The same with SDIO tried first when Sdio is not nil; IsSdio: the card
  that came up is the SDIO card in Sdio^. }
function MmcAttachAnyCard(Host: PMmcHost; out Card: TMmcCard; Sdio: PSdioCard; out IsSdio: Boolean;
  out Failure: TMmcAttachFailure): Boolean;

implementation

uses
  Drivers.Mmc.Commands,
  Drivers.Mmc.MmcCard;

const
  InitialFrequencies: array[0..3] of LongWord = (400000, 300000, 200000, 100000);

{ mmc_rescan_try_freq. }
function TryFrequency(Host: PMmcHost; Hertz: LongWord; out Card: TMmcCard; Sdio: PSdioCard; var IsSdio: Boolean;
  var Failure: TMmcAttachFailure): Boolean;
var
  Command: TMmcCommand;
  Argument: LongWord;
begin
  Result := False;
  Failure.Power := nil;
  Failure.Sd := nil;
  Failure.Mmc := nil;
  Failure.Sdio := nil;
  if not MmcPowerUp(Host, Hertz) then
    Failure.Power := 'the bus did not power up or its clock did not settle'
  else
  begin
    MmcHardwareResetForInit(Host);
    if Sdio <> nil then
    begin
      SdioReset(Host);
      MmcWaitForCommand(Host, MmcGoIdleState, 0, MmcResponseNone, Command);
      Argument := $AA;
      if (Host^.OcrAvailable and LongWord($FF8000)) <> 0 then
        Argument := Argument or $100;
      MmcWaitForCommand(Host, SdSendInterfaceCondition, Argument, MmcResponseR7, Command);
      if MmcAttachSdio(Host, Sdio, Failure.Sdio) = SdioOk then
      begin
        IsSdio := True;
        Exit(True);
      end;
    end;
    if MmcAttachSd(Host, Card, Failure.Sd) then
      Exit(True);
    if ((Host^.Capabilities and MmcCapNoMmc) = 0) and MmcAttachMmc(Host, Card, Failure.Mmc) then
      Exit(True);
  end;
  MmcPowerOff(Host);
end;

function MmcAttachCard(Host: PMmcHost; out Card: TMmcCard; out Failure: TMmcAttachFailure): Boolean;
var
  IsSdio: Boolean;
begin
  Result := MmcAttachAnyCard(Host, Card, nil, IsSdio, Failure);
end;

function MmcAttachAnyCard(Host: PMmcHost; out Card: TMmcCard; Sdio: PSdioCard; out IsSdio: Boolean;
  out Failure: TMmcAttachFailure): Boolean;
var
  Index: Integer;
  Hertz: LongWord;
begin
  Result := False;
  IsSdio := False;
  Failure.Power := nil;
  Failure.Sd := nil;
  Failure.Mmc := nil;
  Failure.Sdio := nil;
  for Index := 0 to High(InitialFrequencies) do
  begin
    Hertz := InitialFrequencies[Index];
    if (Host^.MaximumHertz <> 0) and (Hertz > Host^.MaximumHertz) then
    begin
      if Index < High(InitialFrequencies) then
        Continue;
      Hertz := Host^.MaximumHertz;
    end;
    if Hertz < Host^.MinimumHertz then
      Hertz := Host^.MinimumHertz;
    if TryFrequency(Host, Hertz, Card, Sdio, IsSdio, Failure) then
      Exit(True);
    if InitialFrequencies[Index] <= Host^.MinimumHertz then
      Break;
  end;
end;

end.
