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
  SD memory cards (Linux's drivers/mmc/core/sd.c, sd_ops.c and
  mmc_ops.c, mmc_attach_sd and mmc_sd_init_card): bringing up the card
  on an mmc host (Drivers.Mmc.Host), as the SD Physical Layer
  specification has it:

    CMD0, CMD8 (mmc_rescan_try_freq's go idle and interface condition)
    ACMD41 with no voltages: the card's OCR; its voltages cut to the
           host's (mmc_select_voltage, a power cycle where the host has
           MMC_CAP2_FULL_PWR_CYCLE)
    mmc_sd_get_cid: CMD0, CMD8 (an answer with the check pattern: SD
           2.00 or later, CCS and HO2T offered), S18R when the host has
           a UHS-I mode, XPC when it gives more than 150 mA, ACMD41
           until ready; S18A answered: CMD11 and the 1.8 V switch
           (Drivers.Mmc.Voltage), tried again ten times after a switch
           that did not take, without S18R after one that failed; CMD2
    CMD3 (RCA), CMD9 (CSD: capacity, TRAN_SPEED's clock, command
           classes), CMD7, CMD16
    mmc_sd_setup_card: ACMD51 (SCR, mmc_decode_scr), CMD6 mode 0
           (mmc_read_switch: high speed, and for SD 3.0 cards the UHS-I
           bus speeds, driver types and current limits)
    a card still at 1.8 V from before (its UHS-I bits set while the
           host signals at 3.3 V): the host switched and the UHS-I set
           up, or a power cycle and the whole again
    UHS-I (S18A and a UHS-I host): Drivers.Mmc.SdUhs (4-bit, current
           limit, bus speed, tuning)
    else   CMD6 high speed (mmc_sd_switch_hs) and its timing, the clock
           (the high speed one, else TRAN_SPEED's), ACMD6 for 4 bits

  SDIO, SD status (ACMD13), the extension registers and the cache are
  not read. MMC and eMMC cards (the same TMmcCard, IsMmc) are
  Drivers.Mmc.MmcCard's; which one a slot holds is Drivers.Mmc.Rescan's
  to find.
}
unit Drivers.Mmc.SdCard;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Mmc.SdSwitch;

type
  PMmcCard = ^TMmcCard;
  TMmcCard = record
    { An MMC or eMMC (Drivers.Mmc.MmcCard), not an SD card. }
    IsMmc: Boolean;
    Rca: LongWord;
    { Addressed by block (SDHC, SDXC) rather than by byte (SDSC). }
    HighCapacity: Boolean;
    { Answered CMD8: specification 2.00 or later. }
    Version2: Boolean;
    BlockCount: QWord;
    Cid: array[0..3] of LongWord;
    Csd: array[0..3] of LongWord;
    Scr: array[0..7] of Byte;
    { Five characters (SD) or six (MMC). }
    ProductName: array[0..6] of Char;
    FourBitBus: Boolean;
    EightBitBus: Boolean;
    { High speed or a UHS-I mode. }
    HighSpeed: Boolean;
    { MMC: the extended CSD's revision (EXT_CSD_REV). }
    ExtendedCsdRevision: Byte;
    { SD: the ACMD41 answer (rocr), the CSD's command classes and clock
      (csd.cmdclass, csd.max_dtr), the switch capabilities, the SCR as
      decoded, the UHS-I bus speed (sd_bus_speed) and the timing set. }
    Ocr: LongWord;
    CommandClasses: LongWord;
    MaximumHertz: LongWord;
    SwitchCaps: TSdSwitchCaps;
    ScrDecoded: TSdScr;
    BusSpeed: Integer;
    Timing: TMmcTiming;
  end;

{ Brings up the card on the powered host (MmcPowerUp). False if it does
  not answer as an SD memory card should; Failure then names the step. }
function MmcAttachSd(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;
{ A CID or CSD as the card sent it, most significant byte first (16
  bytes; the last, CRC and end bit, is not kept and reads 0). }
procedure MmcRegisterBytes(constref Words: array of LongWord; out Bytes: array of Byte);
{ "SDHC", "SDXC", "SDSC" or "MMC". }
function MmcCardKindText(constref Card: TMmcCard): PChar;
{ "high speed", "UHS-I SDR50" and the others; "" for the default
  speed. }
function MmcTimingText(Timing: TMmcTiming): PChar;

implementation

uses
  Runtime.Memory,
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform,{$else}Kernel.Scheduler, Kernel.Clock,{$endif}
  Drivers.Mmc.Commands,
  Drivers.Mmc.Voltage,
  Drivers.Mmc.SdUhs;

const
  { SD_APP_OP_COND_TIMEOUT_MS and _PERIOD_US. }
  ReadyTimeoutMilliseconds = 1000;
  ReadyPollMilliseconds = 10;
  { SDXC: more than 32 GiB. }
  SdxcBlocks = QWord(32) * 1024 * 1024 * 2;
  { The OCR bits (SD_OCR_S18R / SD_ROCR_S18A, SD_OCR_2T, SD_OCR_XPC,
    SD_OCR_CCS). }
  SdOcrSwitch18 = LongWord(1) shl 24;
  SdOcrHo2t = LongWord(1) shl 27;
  SdOcrPowerControl = LongWord(1) shl 28;
  SdOcrCapacity = LongWord(1) shl 30;
  { mmc_sd_get_cid's switch attempts. }
  VoltageSwitchRetries = 10;
  { TRAN_SPEED (tran_exp, tran_mant). }
  TransferExponent: array[0..7] of LongWord = (10000, 100000, 1000000, 10000000, 0, 0, 0, 0);
  TransferMantissa: array[0..15] of Byte = (0, 10, 12, 13, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 70, 80);

{ Bits High..Low of a 136-bit response (CID, CSD) as the card sent them
  (the host keeps bits 127..8 shifted down by 8). }
function ResponseBits(constref Words: array of LongWord; High, Low: Integer): LongWord;
var
  Bit: Integer;
  Position: Integer;
begin
  Result := 0;
  Bit := High;
  while Bit >= Low do
  begin
    Position := Bit - 8;
    Result := (Result shl 1) or ((Words[Position div 32] shr (Position mod 32)) and 1);
    Dec(Bit);
  end;
end;

{ mmc_go_idle (with its 1 ms waits). }
procedure GoIdle(Host: PMmcHost);
var
  Command: TMmcCommand;
begin
  SleepMilliseconds(1);
  MmcWaitForCommand(Host, MmcGoIdleState, 0, MmcResponseNone, Command);
  SleepMilliseconds(1);
end;

{ mmc_send_if_cond: the voltage supplied bit for Ocr's 2.7-3.6 V, the
  check pattern AAh. }
function SendInterfaceCondition(Host: PMmcHost; Ocr: LongWord): Boolean;
var
  Command: TMmcCommand;
  Argument: LongWord;
begin
  Argument := $AA;
  if (Ocr and LongWord($FF8000)) <> 0 then
    Argument := Argument or $100;
  Result := MmcWaitForCommand(Host, SdSendInterfaceCondition, Argument, MmcResponseR7, Command) and
    ((Command.Response[0] and $FF) = $AA);
end;

{ mmc_send_app_op_cond: one ACMD41 for Ocr 0, else until ready. }
function SendApplicationOperatingCondition(Host: PMmcHost; Ocr: LongWord; out Answer: LongWord): Boolean;
var
  Deadline: QWord;
  Command: TMmcCommand;
begin
  Answer := 0;
  Deadline := UptimeMilliseconds + ReadyTimeoutMilliseconds;
  repeat
    if not SdApplicationCommand(Host, 0, SdAppSendOperatingCondition, Ocr, MmcResponseR3, Command) then
      Exit(False);
    Answer := Command.Response[0];
    if (Ocr = 0) or ((Answer and SdOcrReady) <> 0) then
      Exit(True);
    SleepMilliseconds(ReadyPollMilliseconds);
  until UptimeMilliseconds > Deadline;
  Result := False;
end;

{ mmc_sd_get_cid. }
function GetCid(Host: PMmcHost; Ocr: LongWord; var Card: TMmcCard; out Failure: PChar): Boolean;
var
  Retries: Integer;
  PowerOcr: LongWord;
  Command: TMmcCommand;
  Switch: TUhsVoltageResult;
  Index: Integer;
begin
  Result := False;
  Retries := VoltageSwitchRetries;
  PowerOcr := Ocr;
  repeat
    { A card that failed to switch over and over goes on at 3.3 V. }
    if Retries = 0 then
      Ocr := Ocr and not SdOcrSwitch18;
    { The OCR changes: back to idle first. }
    GoIdle(Host);
    Card.Version2 := SendInterfaceCondition(Host, Ocr);
    if Card.Version2 then
      Ocr := Ocr or SdOcrCapacity or SdOcrHo2t;
    if (Retries > 0) and MmcHostCanUhs(Host) then
      Ocr := Ocr or SdOcrSwitch18;
    if MmcHostMaximumCurrent(Host) > 150 then
      Ocr := Ocr or SdOcrPowerControl;
    Failure := 'operating condition (ACMD41): not ready';
    if not SendApplicationOperatingCondition(Host, Ocr, Card.Ocr) then
      Exit;
    { S18A is taken without CCS too, as Linux does (UHS-I for SDSC). }
    if ((Ocr and SdOcrSwitch18) = 0) or ((Card.Ocr and SdOcrSwitch18) = 0) then
      Break;
    Switch := MmcSetUhsVoltage(Host, PowerOcr);
    if Switch = UhsVoltageSwitched then
      Break;
    if Switch = UhsVoltageTryAgain then
      Dec(Retries)
    else
      Retries := 0;
  until False;
  Failure := 'identification (CMD2)';
  if not MmcWaitForCommand(Host, MmcAllSendCid, 0, MmcResponseR2, Command) then
    Exit;
  for Index := 0 to 3 do
    Card.Cid[Index] := Command.Response[Index];
  Result := True;
end;

procedure DecodeCid(var Card: TMmcCard);
var
  Index: Integer;
begin
  for Index := 0 to 4 do
    Card.ProductName[Index] := Char(ResponseBits(Card.Cid, 103 - Index * 8, 96 - Index * 8));
  Card.ProductName[5] := #0;
end;

{ mmc_decode_csd: the capacity in 512-byte blocks (CSD version 1, SDSC,
  or 2), TRAN_SPEED and the command classes. }
procedure DecodeCsd(var Card: TMmcCard);
var
  Size: QWord;
  Multiplier: LongWord;
  ReadBlockLength: LongWord;
begin
  { CSD version 2 (and SDUC's 3): addressed by block
    (mmc_card_set_blockaddr). }
  Card.HighCapacity := ResponseBits(Card.Csd, 127, 126) <> 0;
  if ResponseBits(Card.Csd, 127, 126) = 1 then
    Card.BlockCount := (QWord(ResponseBits(Card.Csd, 69, 48)) + 1) * 1024
  else
  begin
    Size := ResponseBits(Card.Csd, 73, 62);
    Multiplier := ResponseBits(Card.Csd, 49, 47);
    ReadBlockLength := ResponseBits(Card.Csd, 83, 80);
    Card.BlockCount := ((Size + 1) shl (Multiplier + 2 + ReadBlockLength)) div SdBlockSize;
  end;
  Card.MaximumHertz := TransferExponent[ResponseBits(Card.Csd, 98, 96)] *
    TransferMantissa[ResponseBits(Card.Csd, 102, 99)];
  Card.CommandClasses := ResponseBits(Card.Csd, 95, 84);
end;

{ mmc_read_switch: False only for a failure Linux does not forgive. }
function ReadSwitch(Host: PMmcHost; var Card: TMmcCard): Boolean;
var
  Status: array[0..SdSwitchStatusBytes - 1] of Byte;
  Command: TMmcCommand;
begin
  Result := True;
  if Card.ScrDecoded.SpecificationVersion < ScrSpecificationVersion1 then
    Exit;
  { A card without the mandatory switch function. }
  if (Card.CommandClasses and CommandClassSwitch) = 0 then
    Exit;
  { The support bits do not depend on the argument (mode 0). }
  if not SdSwitch(Host, SdSwitchCheck, SdGroupBusSpeed, 0, @Status[0], Command) then
    Exit(Command.Error = MmcErrorInvalid);
  Card.SwitchCaps := ParseSwitchCaps(@Status[0], Card.ScrDecoded.Specification3, 0);
end;

{ mmc_sd_setup_card (first set up): the SCR, the switch capabilities. }
function SetUpCard(Host: PMmcHost; var Card: TMmcCard; out Failure: PChar): Boolean;
var
  Command: TMmcCommand;
begin
  Result := False;
  Failure := 'configuration (ACMD51)';
  if not MmcWaitForCommand(Host, MmcApplicationCommand, Card.Rca shl 16, MmcResponseR1, Command) or
     not MmcWaitForData(Host, SdAppSendScr, 0, True, 1, SdScrBytes, @Card.Scr[0]) then
    Exit;
  Failure := 'configuration (SCR): unknown structure or bus widths';
  if not DecodeScr(@Card.Scr[0], Card.ScrDecoded) then
    Exit;
  Failure := 'switch functions (CMD6)';
  Result := ReadSwitch(Host, Card);
end;

{ mmc_sd_switch_hs: 1 switched, 0 not, -1 failed. }
function SwitchHighSpeed(Host: PMmcHost; constref Card: TMmcCard): Integer;
var
  Status: array[0..SdSwitchStatusBytes - 1] of Byte;
  Command: TMmcCommand;
begin
  Result := 0;
  if (Card.ScrDecoded.SpecificationVersion < ScrSpecificationVersion1) or
     ((Card.CommandClasses and CommandClassSwitch) = 0) or
     ((Host^.Capabilities and MmcCapSdHighSpeed) = 0) or (Card.SwitchCaps.HighSpeedMaximumHertz = 0) then
    Exit;
  if not SdSwitch(Host, SdSwitchSet, SdGroupBusSpeed, SdBusSpeedHigh, @Status[0], Command) then
    Exit(-1);
  if SwitchResult(@Status[0], SdGroupBusSpeed) = SdBusSpeedHigh then
    Result := 1;
end;

{ The default and high speed set up: high speed, the clock, 4 bits. }
function SetUpLegacySpeed(Host: PMmcHost; var Card: TMmcCard; out Failure: PChar): Boolean;
var
  HighSpeed: Integer;
  Command: TMmcCommand;
begin
  Result := False;
  Failure := 'high speed (CMD6)';
  HighSpeed := SwitchHighSpeed(Host, Card);
  if HighSpeed < 0 then
    Exit;
  if HighSpeed > 0 then
  begin
    MmcSetTiming(Host, MmcTimingSdHighSpeed);
    Card.Timing := MmcTimingSdHighSpeed;
    Card.HighSpeed := True;
    MmcSetClock(Host, Card.SwitchCaps.HighSpeedMaximumHertz);
  end
  else
    MmcSetClock(Host, Card.MaximumHertz);
  if ((Host^.Capabilities and MmcCapFourBitData) <> 0) and ((Card.ScrDecoded.BusWidths and ScrBusWidth4) <> 0) then
  begin
    Failure := '4-bit bus (ACMD6)';
    if not SdApplicationCommand(Host, Card.Rca, SdAppSetBusWidth, SdBusWidth4, MmcResponseR1, Command) then
      Exit;
    MmcSetBusWidth(Host, MmcBusWidth4);
    Card.FourBitBus := True;
  end;
  Result := True;
end;

{ The UHS-I set up; the card record follows what the host got. }
function SetUpUhs(Host: PMmcHost; var Card: TMmcCard; out Failure: PChar): Boolean;
var
  Outcome: TSdUhsResult;
begin
  Result := SdInitializeUhsCard(Host, Card.Rca, Card.CommandClasses, Card.SwitchCaps, Card.BusSpeed, Outcome);
  Failure := Outcome.Failure;
  Card.FourBitBus := Host^.Ios.BusWidth = MmcBusWidth4;
  Card.Timing := Host^.Ios.Timing;
  Card.HighSpeed := Card.Timing <> MmcTimingLegacy;
end;

{ mmc_sd_card_using_v18. }
function CardUsesV18(constref Card: TMmcCard): Boolean;
begin
  Result := (Card.SwitchCaps.BusModes and (SdModeUhsSdr50 or SdModeUhsSdr104 or SdModeUhsDdr50)) <> 0;
end;

{ mmc_sd_init_card from the CID to the bus set; Fixup: a card left at
  1.8 V is handled (cleared once that failed). 1 done, 0 failed, -1 the
  whole again. }
function InitializeCard(Host: PMmcHost; Ocr: LongWord; var Card: TMmcCard; Fixup: Boolean;
  out Failure: PChar): Integer;
var
  Index: Integer;
  Command: TMmcCommand;
begin
  Result := 0;
  if not GetCid(Host, Ocr, Card, Failure) then
    Exit;
  DecodeCid(Card);
  Failure := 'relative address (CMD3)';
  if not MmcWaitForCommand(Host, SdSendRelativeAddress, 0, MmcResponseR6, Command) then
    Exit;
  Card.Rca := Command.Response[0] shr 16;
  Failure := 'specific data (CMD9)';
  if not MmcWaitForCommand(Host, MmcSendCsd, Card.Rca shl 16, MmcResponseR2, Command) then
    Exit;
  for Index := 0 to 3 do
    Card.Csd[Index] := Command.Response[Index];
  DecodeCsd(Card);
  Failure := 'select (CMD7)';
  if not MmcWaitForCommand(Host, MmcSelectCard, Card.Rca shl 16, MmcResponseR1b, Command) then
    Exit;
  Failure := 'block length (CMD16)';
  if not MmcWaitForCommand(Host, MmcSetBlockLength, SdBlockSize, MmcResponseR1, Command) then
    Exit;
  if not SetUpCard(Host, Card, Failure) then
    Exit;
  if Fixup and MmcHostCanUhs(Host) and CardUsesV18(Card) and not Host^.Signal180 then
  begin
    if not MmcHostSetUhsVoltage(Host) or not SetUpUhs(Host, Card, Failure) then
    begin
      MmcPowerCycle(Host, Ocr);
      Exit(-1);
    end;
    Exit(1);
  end;
  if ((Card.Ocr and SdOcrSwitch18) <> 0) and MmcHostCanUhs(Host) then
  begin
    if SetUpUhs(Host, Card, Failure) then
      Result := 1;
    Exit;
  end;
  if SetUpLegacySpeed(Host, Card, Failure) then
    Result := 1;
end;

function MmcAttachSd(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;
var
  Ocr: LongWord;
  Command: TMmcCommand;
  Outcome: Integer;
begin
  Result := False;
  ZeroMemory(@Card, SizeOf(Card));
  { mmc_rescan_try_freq: idle, then CMD8 (answered or not). }
  Failure := 'reset (CMD0)';
  if not MmcWaitForCommand(Host, MmcGoIdleState, 0, MmcResponseNone, Command) then
    Exit;
  SendInterfaceCondition(Host, Host^.OcrAvailable);
  Failure := 'operating condition (ACMD41): not an SD memory card';
  if not SendApplicationOperatingCondition(Host, 0, Ocr) then
    Exit;
  { Voltages out of the specification's range are not believed. }
  Ocr := Ocr and not LongWord($7FFF);
  Ocr := MmcSelectVoltage(Host, Ocr);
  Failure := 'no voltage in common (OCR)';
  if Ocr = 0 then
    Exit;
  Outcome := InitializeCard(Host, Ocr, Card, True, Failure);
  if Outcome < 0 then
  begin
    { The card was at 1.8 V and could not be set up so: again at
      3.3 V. }
    ZeroMemory(@Card, SizeOf(Card));
    Outcome := InitializeCard(Host, Ocr, Card, False, Failure);
  end;
  if Outcome <= 0 then
    Exit;
  Failure := 'no blocks';
  Result := Card.BlockCount > 0;
end;

procedure MmcRegisterBytes(constref Words: array of LongWord; out Bytes: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to High(Bytes) do
    Bytes[Index] := 0;
  for Index := 0 to 14 do
    if Index <= High(Bytes) then
      Bytes[Index] := Byte(ResponseBits(Words, 127 - Index * 8, 120 - Index * 8));
end;

function MmcCardKindText(constref Card: TMmcCard): PChar;
begin
  if Card.IsMmc then
    Result := 'MMC'
  else if not Card.HighCapacity then
    Result := 'SDSC'
  else if Card.BlockCount > SdxcBlocks then
    Result := 'SDXC'
  else
    Result := 'SDHC';
end;

function MmcTimingText(Timing: TMmcTiming): PChar;
begin
  case Timing of
    MmcTimingSdHighSpeed, MmcTimingMmcHighSpeed: Result := 'high speed';
    MmcTimingUhsSdr12: Result := 'UHS-I SDR12';
    MmcTimingUhsSdr25: Result := 'UHS-I SDR25';
    MmcTimingUhsSdr50: Result := 'UHS-I SDR50';
    MmcTimingUhsSdr104: Result := 'UHS-I SDR104';
    MmcTimingUhsDdr50: Result := 'UHS-I DDR50';
  else
    Result := '';
  end;
end;

end.
