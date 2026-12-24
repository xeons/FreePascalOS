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
  mmc_ops.c): bringing up the card on an mmc host (Drivers.Mmc.Host),
  as the SD Physical Layer specification has it:

    CMD0   to the idle state (mmc_go_idle)
    CMD8   interface condition (2.7-3.6 V, check pattern 1AAh;
           mmc_send_if_cond): answered by cards of version 2.00 and
           later, which may be high capacity
    ACMD41 (CMD55 + CMD41) until the card is ready, offering high
           capacity to version 2 cards (mmc_send_app_op_cond); the
           answer's CCS bit says whether it is SDHC/SDXC (addressed by
           block) or SDSC (by byte)
    CMD2   its identification (CID: maker, product name, serial)
    CMD3   its relative address (RCA)
    CMD9   its specific data (CSD: the capacity)
    CMD7   select it (to the transfer state)
    CMD16  512-byte blocks (for SDSC cards)
    ACMD51 its configuration (SCR: the bus widths and specification
           version it has)
    ACMD6  a 4-bit bus, if card and host have one (mmc_app_set_bus_width)
    CMD6   high speed (function group 1, function 1; mmc_sd_switch_hs),
           if the card has CMD6 (specification 1.10 and later) and the
           host has MMC_CAP_SD_HIGHSPEED: the SD high speed timing at
           50 MHz; else 25 MHz
  The bus stays at 3.3 V signalling: UHS-I modes (1.8 V) are not used.
  MMC and eMMC cards (the same TMmcCard, IsMmc) are Drivers.Mmc.MmcCard's;
  which one a slot holds is Drivers.Mmc.Rescan's to find.
}
unit Drivers.Mmc.SdCard;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host;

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
    HighSpeed: Boolean;
    { MMC: the extended CSD's revision (EXT_CSD_REV). }
    ExtendedCsdRevision: Byte;
  end;

{ Brings up the card on the powered host (MmcPowerUp). False if it does
  not answer as an SD memory card should; Failure then names the step. }
function MmcAttachSd(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;
{ A CID or CSD as the card sent it, most significant byte first (16
  bytes; the last, CRC and end bit, is not kept and reads 0). }
procedure MmcRegisterBytes(constref Words: array of LongWord; out Bytes: array of Byte);
{ "SDHC", "SDXC", "SDSC" or "MMC". }
function MmcCardKindText(constref Card: TMmcCard): PChar;

implementation

uses
  Runtime.Memory,
  Kernel.Scheduler,
  Kernel.Clock,
  Drivers.Mmc.Commands;

const
  ReadyTimeoutMilliseconds = 1000;
  { SDXC: more than 32 GiB. }
  SdxcBlocks = QWord(32) * 1024 * 1024 * 2;
  ScrFourBitBus = $04;
  { The SCR's specification version: 1.10 and later have CMD6. }
  ScrVersion110 = 1;
  { In the switch status (big-endian, 512 bits), bits 379-376: what
    function group 1 chose. }
  GroupOneResultByte = 16;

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

{ mmc_wait_for_app_cmd: CMD55 to the card, then the command. }
function ApplicationCommand(Host: PMmcHost; constref Card: TMmcCard; Opcode: Byte; Argument: LongWord;
  ResponseType: TMmcResponseType; out Command: TMmcCommand): Boolean;
begin
  Result := MmcWaitForCommand(Host, MmcApplicationCommand, Card.Rca shl 16, MmcResponseR1, Command) and
    MmcWaitForCommand(Host, Opcode, Argument, ResponseType, Command);
end;

function SendApplicationOperatingCondition(Host: PMmcHost; var Card: TMmcCard): Boolean;
var
  Argument: LongWord;
  Deadline: QWord;
  Command: TMmcCommand;
begin
  Argument := SdOcrVoltages;
  if Card.Version2 then
    Argument := Argument or SdOcrHighCapacity;
  Deadline := UptimeMilliseconds + ReadyTimeoutMilliseconds;
  repeat
    if not ApplicationCommand(Host, Card, SdAppSendOperatingCondition, Argument, MmcResponseR3, Command) then
      Exit(False);
    if (Command.Response[0] and SdOcrReady) <> 0 then
    begin
      Card.HighCapacity := (Command.Response[0] and SdOcrHighCapacity) <> 0;
      Exit(True);
    end;
    SleepMilliseconds(10);
  until UptimeMilliseconds > Deadline;
  Result := False;
end;

procedure DecodeCid(var Card: TMmcCard);
var
  Index: Integer;
begin
  for Index := 0 to 4 do
    Card.ProductName[Index] := Char(ResponseBits(Card.Cid, 103 - Index * 8, 96 - Index * 8));
  Card.ProductName[5] := #0;
end;

{ The capacity in 512-byte blocks, from CSD version 1 (SDSC) or 2. }
procedure DecodeCsd(var Card: TMmcCard);
var
  Size: QWord;
  Multiplier: LongWord;
  ReadBlockLength: LongWord;
begin
  if ResponseBits(Card.Csd, 127, 126) = 1 then
    Card.BlockCount := (QWord(ResponseBits(Card.Csd, 69, 48)) + 1) * 1024
  else
  begin
    Size := ResponseBits(Card.Csd, 73, 62);
    Multiplier := ResponseBits(Card.Csd, 49, 47);
    ReadBlockLength := ResponseBits(Card.Csd, 83, 80);
    Card.BlockCount := ((Size + 1) shl (Multiplier + 2 + ReadBlockLength)) div SdBlockSize;
  end;
end;

{ ACMD6 for a 4-bit bus, where the SCR says the card has one and the
  host has MMC_CAP_4_BIT_DATA. }
procedure ChooseBusWidth(Host: PMmcHost; var Card: TMmcCard);
var
  Command: TMmcCommand;
begin
  if ((Host^.Capabilities and MmcCapFourBitData) <> 0) and ((Card.Scr[1] and ScrFourBitBus) <> 0) and
     ApplicationCommand(Host, Card, SdAppSetBusWidth, SdBusWidth4, MmcResponseR1, Command) then
    Card.FourBitBus := MmcSetBusWidth(Host, MmcBusWidth4);
end;

{ mmc_sd_switch_hs, then the timing and clock. }
procedure ChooseSpeed(Host: PMmcHost; var Card: TMmcCard);
var
  Status: array[0..SdSwitchStatusBytes - 1] of Byte;
begin
  if ((Host^.Capabilities and MmcCapSdHighSpeed) <> 0) and ((Card.Scr[0] and $F) >= ScrVersion110) and
     MmcWaitForData(Host, SdSwitchFunction, SdSwitchHighSpeedArgument, True, 1, SdSwitchStatusBytes, @Status[0]) and
     ((Status[GroupOneResultByte] and $F) = 1) then
  begin
    MmcSetTiming(Host, MmcTimingSdHighSpeed);
    Card.HighSpeed := MmcSetClock(Host, MmcHighSpeedHertz);
    if Card.HighSpeed then
      Exit;
  end;
  MmcSetClock(Host, MmcDefaultSpeedHertz);
end;

function MmcAttachSd(Host: PMmcHost; out Card: TMmcCard; out Failure: PChar): Boolean;
var
  Index: Integer;
  Command: TMmcCommand;
begin
  Result := False;
  ZeroMemory(@Card, SizeOf(Card));
  Failure := 'reset (CMD0)';
  if not MmcWaitForCommand(Host, MmcGoIdleState, 0, MmcResponseNone, Command) then
    Exit;
  { Version 1 cards do not answer CMD8. }
  Card.Version2 := MmcWaitForCommand(Host, SdSendInterfaceCondition, SdInterfaceConditionArgument, MmcResponseR7,
    Command);
  Failure := 'interface condition (CMD8)';
  if Card.Version2 and ((Command.Response[0] and $FFF) <> SdInterfaceConditionArgument) then
    Exit;
  Failure := 'operating condition (ACMD41): not an SD memory card, or not ready';
  if not SendApplicationOperatingCondition(Host, Card) then
    Exit;
  Failure := 'identification (CMD2)';
  if not MmcWaitForCommand(Host, MmcAllSendCid, 0, MmcResponseR2, Command) then
    Exit;
  for Index := 0 to 3 do
    Card.Cid[Index] := Command.Response[Index];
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
  { The SCR; a card that cannot give it is taken as 1-bit, version 1.0. }
  if not MmcWaitForCommand(Host, MmcApplicationCommand, Card.Rca shl 16, MmcResponseR1, Command) or
     not MmcWaitForData(Host, SdAppSendScr, 0, True, 1, SdScrBytes, @Card.Scr[0]) then
    ZeroMemory(@Card.Scr[0], SdScrBytes);
  ChooseBusWidth(Host, Card);
  ChooseSpeed(Host, Card);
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

end.
