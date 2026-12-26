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
  MMC and eMMC cards (Linux's drivers/mmc/core/mmc.c and mmc_ops.c,
  mmc_attach_mmc and mmc_init_card), as JEDEC's eMMC standard has it:

    CMD1   operating condition (mmc_send_op_cond): asked with 0 first,
           then again with the voltages chosen (mmc_select_voltage: the
           highest the card and the host share, and the one below it)
           and sector mode offered, every 4 ms until the card is ready
           (1 s at most); bit 30 of the answer: sector addressed
    CMD0   first, as mmc_init_card goes back to idle
    CMD2   its identification (CID)
    CMD3   the relative address the host gives it (1)
    CMD9   its specific data (CSD: MMCA version, TRAN_SPEED, the size)
    CMD7   select it
    CMD8   the extended CSD (MMCA version 4 and later): revision, card
           type, sector count (the size of a card over 2 GiB)
    CMD6   switches (with CMD13 for the switch error after each):
           ERASE_GROUP_DEF on (revision 3 and later), the user area
           (PART_CONFIG's access bits cleared, if a boot partition was
           left selected), high speed (HS_TIMING, mmc_select_hs, where
           the card type and the host have it), then the bus width
           (mmc_select_bus_width: 8 bits, then 4, then 1, the first
           whose extended CSD read again matches the one read on one
           bit, mmc_compare_ext_csds)
    CMD16  512-byte blocks (byte addressed cards)
  The clock: 52 or 26 MHz in high speed (hs_max_dtr), else the CSD's
  TRAN_SPEED (mmc_set_bus_speed). Not done: HS200 and HS400 (they need
  tuning and 1.8 V signalling), DDR52 (mmc_select_hs_ddr), the cache,
  HPI, power-off notification and command queueing.
}
unit Drivers.Mmc.MmcCard;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard;

{ Brings up the MMC or eMMC on the powered host (MmcPowerUp). False if
  it does not answer as one should; Failure then names the step. }
function MmcAttachMmc(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;

implementation

uses
  Runtime.Memory,
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform,{$else}Kernel.Scheduler, Kernel.Clock,{$endif}
  Drivers.Mmc.Commands,
  Io.MmcCardRegisters;

const
  { MMC_OP_COND_TIMEOUT_MS, MMC_OP_COND_PERIOD_US. }
  OperatingConditionTimeoutMilliseconds = 1000;
  OperatingConditionPeriodMilliseconds = 4;
  { The address mmc_init_card gives the card. }
  MmcCardAddress = 1;
  { CSD_SPEC_VER_4: an extended CSD. }
  CsdSpecificationVersion4 = 4;
  { Bits 6-0 of the OCR: below the defined range. }
  OcrBelowRange = LongWord($7F);
  { Over this many sectors (2 GiB) a card is sector addressed. }
  ByteAddressedSectors = LongWord(2) * 1024 * 1024 * 2;
  { The CSD's TRAN_SPEED (tran_exp, tran_mant). }
  TransferExponents: array[0..7] of LongWord = (10000, 100000, 1000000, 10000000, 0, 0, 0, 0);
  TransferMantissas: array[0..15] of Byte = (0, 10, 12, 13, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 70, 80);
  { The read-only bytes mmc_compare_ext_csds compares (with the four of
    SEC_CNT). }
  ComparedBytes: array[0..20] of Word = (ExtCsdPartitionSupport, ExtCsdErasedMemoryContent, ExtCsdRevision,
    ExtCsdStructure, ExtCsdCardType, ExtCsdSleepAwakeTimeout, ExtCsdHighCapacityWriteProtectGroupSize,
    ExtCsdEraseTimeoutMultiplier, ExtCsdHighCapacityEraseGroupSize, ExtCsdSecureTrimMultiplier,
    ExtCsdSecureEraseMultiplier, ExtCsdSecureFeatureSupport, ExtCsdTrimMultiplier, ExtCsdPowerClass52At195,
    ExtCsdPowerClass26At195, ExtCsdPowerClass52At360, ExtCsdPowerClass26At360, ExtCsdPowerClass200At195,
    ExtCsdPowerClass200At360, ExtCsdPowerClassDdr52At195, ExtCsdPowerClassDdr52At360);

type
  TExtendedCsd = array[0..MmcExtendedCsdBytes - 1] of Byte;

{ mmc_send_op_cond: CMD1 until the card is no longer busy. With
  Argument 0, the first answer's voltages are offered back (with sector
  mode) from then on, as the eMMC standard asks. }
function SendOperatingCondition(Host: PMmcHost; Argument: LongWord; out Ocr: LongWord): Boolean;
var
  Deadline: QWord;
  Command: TMmcCommand;
begin
  Ocr := 0;
  Deadline := UptimeMilliseconds + OperatingConditionTimeoutMilliseconds;
  repeat
    if not MmcWaitForCommand(Host, MmcSendOperatingCondition, Argument, MmcResponseR3, Command) then
      Exit(False);
    if (Command.Response[0] and MmcOcrReady) <> 0 then
    begin
      Ocr := Command.Response[0];
      Exit(True);
    end;
    if Argument = 0 then
      Argument := Command.Response[0] or MmcOcrSectorMode;
    SleepMilliseconds(OperatingConditionPeriodMilliseconds);
  until UptimeMilliseconds > Deadline;
  Result := False;
end;

{ mmc_select_voltage: the highest voltage window card and host share,
  with the one below; 0 if they share none. }
function SelectVoltage(Host: PMmcHost; Ocr: LongWord): LongWord;
var
  Bit: Integer;
begin
  Ocr := Ocr and not OcrBelowRange and Host^.OcrAvailable and not MmcOcrReady and not MmcOcrSectorMode;
  if Ocr = 0 then
    Exit(0);
  Bit := 31;
  while (Ocr and (LongWord(1) shl Bit)) = 0 do
    Dec(Bit);
  Result := Ocr and (LongWord(3) shl (Bit - 1));
end;

function SendStatus(Host: PMmcHost; out Status: LongWord): Boolean;
var
  Command: TMmcCommand;
begin
  Result := MmcWaitForCommand(Host, MmcSendStatus, MmcCardAddress shl 16, MmcResponseR1, Command);
  Status := Command.Response[0];
end;

{ __mmc_switch: one byte of the extended CSD written (CMD6, the busy
  signal waited out by the host), the timing set if one is given, then
  the status checked for a switch error (the timing put back if so). }
function SwitchByte(Host: PMmcHost; Index, Value: Byte; Timing: TMmcTiming; SetTiming: Boolean): Boolean;
var
  Command: TMmcCommand;
  OldTiming: TMmcTiming;
  Status: LongWord;
begin
  OldTiming := Host^.Ios.Timing;
  if not MmcWaitForCommand(Host, MmcSwitch, (LongWord(MmcSwitchWriteByte) shl 24) or (LongWord(Index) shl 16) or
    (LongWord(Value) shl 8) or MmcCommandSetNormal, MmcResponseR1b, Command) then
    Exit(False);
  if SetTiming then
    MmcSetTiming(Host, Timing);
  Result := SendStatus(Host, Status) and ((Status and MmcStatusSwitchError) = 0);
  if not Result and SetTiming then
    MmcSetTiming(Host, OldTiming);
end;

function ReadExtendedCsd(Host: PMmcHost; out ExtendedCsd: TExtendedCsd): Boolean;
begin
  Result := MmcWaitForData(Host, MmcSendExtendedCsd, 0, True, 1, MmcExtendedCsdBytes, @ExtendedCsd[0]);
end;

{ mmc_decode_cid (MMCA versions 2 to 4): the six characters of name. }
procedure DecodeName(var Card: TMmcCard);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Card.ProductName[Index] := Char(SdResponseBits(Card.Cid, 103 - Index * 8, 96 - Index * 8));
  Card.ProductName[6] := #0;
end;

{ The CSD's size in 512-byte blocks (C_SIZE, C_SIZE_MULT, READ_BL_LEN). }
function CsdBlocks(constref Card: TMmcCard): QWord;
var
  Size: QWord;
begin
  Size := QWord(SdResponseBits(Card.Csd, 73, 62)) + 1;
  Result := (Size shl (SdResponseBits(Card.Csd, 49, 47) + 2 + SdResponseBits(Card.Csd, 83, 80))) div SdBlockSize;
end;

{ The CSD's TRAN_SPEED in hertz. }
function CsdMaximumHertz(constref Card: TMmcCard): LongWord;
var
  Speed: LongWord;
begin
  Speed := SdResponseBits(Card.Csd, 103, 96);
  Result := TransferExponents[Speed and 7] * TransferMantissas[(Speed shr 3) and $F];
end;

function SameExtendedCsd(constref First, Second: TExtendedCsd): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(ComparedBytes) do
    if First[ComparedBytes[Index]] <> Second[ComparedBytes[Index]] then
      Exit(False);
  for Index := ExtCsdSectorCount to ExtCsdSectorCount + 3 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := First[ExtCsdPowerClassDdr200At360] = Second[ExtCsdPowerClassDdr200At360];
end;

{ mmc_select_bus_width: 8 bits (if the host has them), then 4, then 1;
  each switched to, the host set so and the extended CSD read again
  compared with the one read on one bit. }
procedure SelectBusWidth(Host: PMmcHost; var Card: TMmcCard; constref OneBitCsd: TExtendedCsd);
const
  CardWidths: array[0..2] of Byte = (ExtCsdBusWidth8, ExtCsdBusWidth4, ExtCsdBusWidth1);
  HostWidths: array[0..2] of TMmcBusWidth = (MmcBusWidth8, MmcBusWidth4, MmcBusWidth1);
var
  Index: Integer;
  Again: TExtendedCsd;
begin
  if (Host^.Capabilities and (MmcCapFourBitData or MmcCapEightBitData)) = 0 then
    Exit;
  if (Host^.Capabilities and MmcCapEightBitData) <> 0 then
    Index := 0
  else
    Index := 1;
  while Index <= High(CardWidths) do
  begin
    if SwitchByte(Host, ExtCsdBusWidth, CardWidths[Index], MmcTimingLegacy, False) then
    begin
      MmcSetBusWidth(Host, HostWidths[Index]);
      if (HostWidths[Index] = MmcBusWidth1) or
         (ReadExtendedCsd(Host, Again) and SameExtendedCsd(OneBitCsd, Again)) then
      begin
        Card.EightBitBus := HostWidths[Index] = MmcBusWidth8;
        Card.FourBitBus := HostWidths[Index] = MmcBusWidth4;
        Exit;
      end;
    end;
    Inc(Index);
  end;
end;

{ mmc_select_timing (high speed only) and mmc_set_bus_speed. }
procedure SelectTiming(Host: PMmcHost; var Card: TMmcCard; constref ExtendedCsd: TExtendedCsd; HasExtendedCsd: Boolean);
var
  CardType: Byte;
  Hertz: LongWord;
begin
  Hertz := CsdMaximumHertz(Card);
  if HasExtendedCsd and ((Host^.Capabilities and MmcCapSdHighSpeed) <> 0) then
  begin
    CardType := ExtendedCsd[ExtCsdCardType];
    if (CardType and (ExtCsdCardTypeHigh26 or ExtCsdCardTypeHigh52)) <> 0 then
    begin
      Card.HighSpeed := SwitchByte(Host, ExtCsdHighSpeedTiming, ExtCsdTimingHighSpeed, MmcTimingMmcHighSpeed, True);
      if Card.HighSpeed then
      begin
        if (CardType and ExtCsdCardTypeHigh52) <> 0 then
          Hertz := MmcHigh52Hertz
        else
          Hertz := MmcHigh26Hertz;
      end;
    end;
  end;
  if Hertz = 0 then
    Hertz := MmcDefaultSpeedHertz;
  MmcSetClock(Host, Hertz);
end;

function MmcAttachMmc(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;
var
  Index: Integer;
  Ocr: LongWord;
  CardOcr: LongWord;
  Command: TMmcCommand;
  ExtendedCsd: TExtendedCsd;
  HasExtendedCsd: Boolean;
  Sectors: LongWord;
begin
  Result := False;
  ZeroMemory(@Card, SizeOf(Card));
  ZeroMemory(@ExtendedCsd[0], SizeOf(ExtendedCsd));
  Card.IsMmc := True;
  Card.Rca := MmcCardAddress;
  Failure := 'operating condition (CMD1): not an MMC, or not ready';
  if not SendOperatingCondition(Host, 0, Ocr) then
    Exit;
  Failure := 'operating condition (CMD1): no voltage the host has';
  Ocr := SelectVoltage(Host, Ocr);
  if Ocr = 0 then
    Exit;
  { mmc_init_card: back to idle, then the voltages and sector mode. }
  MmcWaitForCommand(Host, MmcGoIdleState, 0, MmcResponseNone, Command);
  Failure := 'operating condition (CMD1)';
  if not SendOperatingCondition(Host, Ocr or MmcOcrSectorMode, CardOcr) then
    Exit;
  Failure := 'identification (CMD2)';
  if not MmcWaitForCommand(Host, MmcAllSendCid, 0, MmcResponseR2, Command) then
    Exit;
  for Index := 0 to 3 do
    Card.Cid[Index] := Command.Response[Index];
  Failure := 'relative address (CMD3)';
  if not MmcWaitForCommand(Host, MmcSetRelativeAddress, MmcCardAddress shl 16, MmcResponseR1, Command) then
    Exit;
  Failure := 'specific data (CMD9)';
  if not MmcWaitForCommand(Host, MmcSendCsd, MmcCardAddress shl 16, MmcResponseR2, Command) then
    Exit;
  for Index := 0 to 3 do
    Card.Csd[Index] := Command.Response[Index];
  Failure := 'specific data (CMD9): an unknown CSD structure';
  if SdResponseBits(Card.Csd, 127, 126) = 0 then
    Exit;
  DecodeName(Card);
  Card.BlockCount := CsdBlocks(Card);
  Failure := 'select (CMD7)';
  if not MmcWaitForCommand(Host, MmcSelectCard, MmcCardAddress shl 16, MmcResponseR1b, Command) then
    Exit;
  { mmc_read_ext_csd. }
  HasExtendedCsd := SdResponseBits(Card.Csd, 125, 122) >= CsdSpecificationVersion4;
  Failure := 'extended CSD (CMD8)';
  if HasExtendedCsd and not ReadExtendedCsd(Host, ExtendedCsd) then
    Exit;
  Card.HighCapacity := (CardOcr and MmcOcrSectorMode) <> 0;
  if HasExtendedCsd then
  begin
    Card.ExtendedCsdRevision := ExtendedCsd[ExtCsdRevision];
    if Card.ExtendedCsdRevision >= 2 then
    begin
      Sectors := LongWord(ExtendedCsd[ExtCsdSectorCount]) or (LongWord(ExtendedCsd[ExtCsdSectorCount + 1]) shl 8) or
        (LongWord(ExtendedCsd[ExtCsdSectorCount + 2]) shl 16) or (LongWord(ExtendedCsd[ExtCsdSectorCount + 3]) shl 24);
      if Sectors > ByteAddressedSectors then
        Card.HighCapacity := True;
      if Card.HighCapacity and (Sectors <> 0) then
        Card.BlockCount := Sectors;
    end;
    { ERASE_GROUP_DEF (a switch error is only noted by Linux). }
    if Card.ExtendedCsdRevision >= 3 then
      SwitchByte(Host, ExtCsdEraseGroupDefinition, 1, MmcTimingLegacy, False);
    { The user area, not a boot partition left selected. }
    if (ExtendedCsd[ExtCsdPartitionConfig] and ExtCsdPartitionAccessMask) <> 0 then
    begin
      Failure := 'partition switch (CMD6, PART_CONFIG)';
      if not SwitchByte(Host, ExtCsdPartitionConfig,
        ExtendedCsd[ExtCsdPartitionConfig] and not ExtCsdPartitionAccessMask, MmcTimingLegacy, False) then
        Exit;
    end;
  end;
  SelectTiming(Host, Card, ExtendedCsd, HasExtendedCsd);
  if HasExtendedCsd then
    SelectBusWidth(Host, Card, ExtendedCsd);
  if not Card.HighCapacity then
  begin
    Failure := 'block length (CMD16)';
    if not MmcWaitForCommand(Host, MmcSetBlockLength, SdBlockSize, MmcResponseR1, Command) then
      Exit;
  end;
  Failure := 'no blocks';
  Result := Card.BlockCount > 0;
end;

end.
