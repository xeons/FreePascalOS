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
  The SD host of Realtek's USB card readers, its commands and data
  (Linux's drivers/mmc/host/rtsx_usb_sdmmc.c):

  - a command without data (sd_send_cmd_get_rsp): SD_CMD0-4 hold the
    command, SD_CFG2 its response type, SD_TRANSFER started in
    SD_TM_CMD_RSP mode and checked for end and idle; the response read
    back from SD_CMD0-4 (an R2's 16 bytes from the ping-pong buffer)
    with SD_STAT1 for its CRC7 error; R1b given the command's
    busy_timeout, 3 s without one. CMD11 forces the clock to toggle
    first. Its error as Linux gives it: the USB transfer's (a timeout
    ETIMEDOUT, else EIO), SD_TRANSFER_ERR EIO, the start bits or CRC7
    EILSEQ;
  - blocks of 512 bytes (sd_rw_multi): the command first, then the
    block count, the ring buffer, the DMA count (MC_DMA_TC0-3) and
    direction, SD_TRANSFER in SD_TM_AUTO_READ_3 or _WRITE_3; the data on
    the bulk pipe (10 s), the end status (2 s); CMD18 and CMD25 end with
    CMD12 (R1 after a read, R1b after a write: block.c's stop) and the
    FIFO flushed;
  - a short read or write (sd_normal_rw: CMD6's 64 bytes, ACMD51's 8,
    MMC's extended CSD) through the ping-pong buffer, the command sent
    with it (SD_TM_NORMAL_READ, SD_TM_AUTO_WRITE_2; 200 ms), the initial
    clock divider off for a read;
  - tuning (sd_tuning_rx): TX phase 1, then the 16 RX phases tried three
    times with CMD19 (SD_TM_AUTO_TUNING, 64 bytes), the phases that
    passed every time, the middle of the longest run.

  A failed command has the SD part's errors cleared (sd_clear_error:
  CARD_STOP, the DMA and state machine errors). Callers hold the chip's
  lock.
}
unit Drivers.RtsxUsb.SdCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host,
  Drivers.RtsxUsb.Chip;

type
  { Linux's power_mode: MMC_POWER_OFF, _UP, _ON. }
  TRtsxPowerMode = (RtsxPowerOff, RtsxPowerUp, RtsxPowerOn);

  PRtsxSdHost = ^TRtsxSdHost;
  TRtsxSdHost = record
    Chip: PRtsxUsbChip;
    SscDepth: Byte;
    ClockHertz: LongWord;
    VpClock: Boolean;
    DoubleClock: Boolean;
    { The driver stops (host_removal): every request fails. }
    HostRemoval: Boolean;
    CardExist: Boolean;
    InitialMode: Boolean;
    DdrMode: Boolean;
    PowerMode: TRtsxPowerMode;
    { MS_OCP_NOW and MS_OCP_EVER as the last card detect read them. }
    OcpStatus: Word;
    { A request timed out with no card set up (suppress_cd): the card
      counts as gone until its card detect goes low. }
    SuppressCardDetect: Boolean;
    { The last failed command's error (cmd->error). }
    LastError: TMmcError;
    { A card is set up on the host (mmc->card), the reader's to say. }
    CardInUse: Boolean;
  end;

{ sd_send_cmd_get_rsp (BusyTimeout: R1b's, 0 the default). }
function SdSendCommand(Host: PRtsxSdHost; Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  BusyTimeout: LongWord; out Response: array of LongWord): Boolean;
{ sd_rw_multi (the command sent already). }
function SdTransferBlocks(Host: PRtsxSdHost; IsRead: Boolean; BlockCount: LongWord; Buffer: PByte): Boolean;
{ sd_normal_rw: the command with one block of BlockSize bytes. }
function SdTransferShort(Host: PRtsxSdHost; var Command: TMmcCommand): Boolean;
{ sd_clear_error. }
procedure ClearSdError(Host: PRtsxSdHost);
{ sd_tuning_rx with MMC_SEND_TUNING_BLOCK. }
function SdTuneReceive(Host: PRtsxSdHost): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Scheduler,
  Drivers.Mmc.Commands,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands;

const
  { SD_SWITCH_VOLTAGE, MMC_SEND_TUNING_BLOCK. }
  SdSwitchVoltage = 11;
  MmcSendTuningBlock = 19;
  { The busy wait of R1b without the request's busy_timeout. }
  BusyTimeoutMilliseconds = 3000;
  TuningBlockBytes = $40;

procedure ClearSdError(Host: PRtsxSdHost);
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  Ep0WriteChipRegister(Chip, RegisterCardStop, SdStop or SdClearError, SdStop or SdClearError);
  ClearDmaError(Chip);
  ClearStateMachineError(Chip);
end;

function ResponseTypeCode(ResponseType: TMmcResponseType): Byte;
begin
  case ResponseType of
    MmcResponseR1, MmcResponseR6, MmcResponseR7:
      Result := SdResponseTypeR1;
    MmcResponseR1b:
      Result := SdResponseTypeR1b;
    MmcResponseR2:
      Result := SdResponseTypeR2;
    MmcResponseR3:
      Result := SdResponseTypeR3;
  else
    Result := SdResponseTypeR0;
  end;
end;

{ SD_CMD0-4: the command and its argument. }
procedure AddCommandBytes(Chip: PRtsxUsbChip; Opcode: Byte; Argument: LongWord);
begin
  AddChipCommand(Chip, CommandWrite, RegisterSdCmd0, $FF, Opcode or $40);
  AddChipCommand(Chip, CommandWrite, RegisterSdCmd1, $FF, Byte(Argument shr 24));
  AddChipCommand(Chip, CommandWrite, RegisterSdCmd2, $FF, Byte(Argument shr 16));
  AddChipCommand(Chip, CommandWrite, RegisterSdCmd3, $FF, Byte(Argument shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterSdCmd4, $FF, Byte(Argument));
end;

{ The error of a failed USB transfer. }
function TransportError(Chip: PRtsxUsbChip): TMmcError;
begin
  if Chip^.LastTimedOut then
    Result := MmcErrorTimedOut
  else
    Result := MmcErrorIo;
end;

function SdSendCommand(Host: PRtsxSdHost; Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  BusyTimeout: LongWord; out Response: array of LongWord): Boolean;
var
  Chip: PRtsxUsbChip;
  Code: Byte;
  Timeout: LongWord;
  Address: Word;
  Index: Integer;
begin
  Chip := Host^.Chip;
  for Index := 0 to High(Response) do
    Response[Index] := 0;
  Code := ResponseTypeCode(ResponseType);
  Timeout := 100;
  if Code = SdResponseTypeR1b then
  begin
    Timeout := BusyTimeout;
    if Timeout = 0 then
      Timeout := BusyTimeoutMilliseconds;
  end;
  Host^.LastError := MmcErrorNone;
  if Opcode = SdSwitchVoltage then
    if not WriteChipRegister(Chip, RegisterSdBusStat, SdClockToggleEnable or SdClockForceStop, SdClockToggleEnable) then
    begin
      Host^.LastError := TransportError(Chip);
      Exit(False);
    end;
  BeginCommands(Chip);
  AddCommandBytes(Chip, Opcode, Argument);
  AddChipCommand(Chip, CommandWrite, RegisterSdCfg2, $FF, Code);
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourcePingPongBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterSdTransfer, $FF, SdTmCommandResponse or SdTransferStart);
  AddChipCommand(Chip, CommandCheck, RegisterSdTransfer, SdTransferEnd or SdStateIdle, SdTransferEnd or SdStateIdle);
  if Code = SdResponseTypeR2 then
  begin
    { The ping-pong buffer. }
    for Address := PingPongBuffer2 to PingPongBuffer2 + 15 do
      AddChipCommand(Chip, CommandRead, Address, 0, 0);
  end
  else if Code <> SdResponseTypeR0 then
    for Address := RegisterSdCmd0 to RegisterSdCmd4 do
      AddChipCommand(Chip, CommandRead, Address, 0, 0);
  AddChipCommand(Chip, CommandRead, RegisterSdStat1, 0, 0);
  if not SendCommands(Chip, ModeCommandsResponse, 100) then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  if not GetResponse(Chip, SdResponseLength(Code), Timeout) then
  begin
    Host^.LastError := TransportError(Chip);
    ClearSdError(Host);
    Exit(False);
  end;
  if (Chip^.Response[0] and SdTransferError) <> 0 then
  begin
    Host^.LastError := MmcErrorIo;
    ClearSdError(Host);
    Exit(False);
  end;
  Result := ParseSdResponse(@Chip^.Response[0], Code, Response) = SdResponseOk;
  if not Result then
    Host^.LastError := MmcErrorIllegalSequence;
end;

function SdTransferBlocks(Host: PRtsxSdHost; IsRead: Boolean; BlockCount: LongWord; Buffer: PByte): Boolean;
var
  Chip: PRtsxUsbChip;
  Config2: Byte;
  TransferMode: Byte;
  Flag: Byte;
  DataLength: LongWord;
begin
  Chip := Host^.Chip;
  DataLength := BlockCount * SdBlockSize;
  if IsRead then
  begin
    Config2 := SdCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdCheckCrc7 or SdResponseLength0;
    TransferMode := SdTmAutoRead3;
  end
  else
  begin
    Config2 := SdNoCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdNoCheckCrc7 or SdResponseLength0;
    TransferMode := SdTmAutoWrite3;
  end;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountLow, $FF, $00);
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountHigh, $FF, $02);
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountLow, $FF, Byte(BlockCount));
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountHigh, $FF, Byte(BlockCount shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourceRingBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc3, $FF, Byte(DataLength shr 24));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc2, $FF, Byte(DataLength shr 16));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc1, $FF, Byte(DataLength shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc0, $FF, Byte(DataLength));
  if IsRead then
  begin
    Flag := ModeCommandsDataInResponse;
    AddChipCommand(Chip, CommandWrite, RegisterMcDmaControl, $03 or DmaPackSizeMask,
      DmaDirectionFromCard or DmaEnable or Dma512);
  end
  else
  begin
    Flag := ModeCommandsDataOutResponse;
    AddChipCommand(Chip, CommandWrite, RegisterMcDmaControl, $03 or DmaPackSizeMask,
      DmaDirectionToCard or DmaEnable or Dma512);
  end;
  AddChipCommand(Chip, CommandWrite, RegisterSdCfg2, $FF, Config2);
  AddChipCommand(Chip, CommandWrite, RegisterSdTransfer, $FF, TransferMode or SdTransferStart);
  AddChipCommand(Chip, CommandCheck, RegisterSdTransfer, SdTransferEnd, SdTransferEnd);
  Host^.LastError := MmcErrorNone;
  if not SendCommands(Chip, Flag, 100) then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  if not TransferChipData(Chip, IsRead, Buffer, DataLength, 10000) then
  begin
    Host^.LastError := TransportError(Chip);
    ClearSdError(Host);
    Exit(False);
  end;
  Result := GetResponse(Chip, 1, 2000);
  if not Result then
    Host^.LastError := TransportError(Chip)
  else if (Chip^.Response[0] and SdTransferError) <> 0 then
  begin
    { Linux (7.3.7) neither looks at the end status's transfer error nor
      at what sd_rw_multi returns, so a failed transfer counts as done:
      here it fails the request (EIO), as the card's data is not what
      was asked for. }
    Host^.LastError := MmcErrorIo;
    ClearSdError(Host);
    Result := False;
  end;
end;

{ sd_read_data (Command nil: no command, SD_TM_AUTO_READ_3). }
function SdReadData(Host: PRtsxSdHost; Command: PMmcCommand; ByteCount: Word; Buffer: PByte;
  TimeoutMilliseconds: LongWord): Boolean;
var
  Chip: PRtsxUsbChip;
  TransferMode: Byte;
  Address: Word;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  if Command <> nil then
  begin
    if Command^.Opcode = MmcSendTuningBlock then
      TransferMode := SdTmAutoTuning
    else
      TransferMode := SdTmNormalRead;
    AddCommandBytes(Chip, Command^.Opcode, Command^.Argument);
  end
  else
    TransferMode := SdTmAutoRead3;
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountLow, $FF, Byte(ByteCount));
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountHigh, $FF, Byte(ByteCount shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountLow, $FF, 1);
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountHigh, $FF, 0);
  AddChipCommand(Chip, CommandWrite, RegisterSdCfg2, $FF,
    SdCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdCheckCrc7 or SdResponseLength6);
  if TransferMode <> SdTmAutoTuning then
    AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourcePingPongBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterSdTransfer, $FF, TransferMode or SdTransferStart);
  AddChipCommand(Chip, CommandCheck, RegisterSdTransfer, SdTransferEnd, SdTransferEnd);
  if Command <> nil then
    for Address := RegisterSdCmd1 to RegisterSdCmd4 do
      AddChipCommand(Chip, CommandRead, Address, 0, 0);
  Host^.LastError := MmcErrorNone;
  if not SendCommands(Chip, ModeCommandsResponse, TimeoutMilliseconds) then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  if Command <> nil then
    Result := GetResponse(Chip, 5, TimeoutMilliseconds)
  else
    Result := GetResponse(Chip, 1, TimeoutMilliseconds);
  if not Result then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  if (Chip^.Response[0] and SdTransferError) <> 0 then
  begin
    Host^.LastError := MmcErrorIo;
    Exit(False);
  end;
  if Command <> nil then
    Command^.Response[0] := BigEndian32(@Chip^.Response[1]);
  if (Buffer = nil) or (ByteCount = 0) then
    Exit(True);
  { The even part, then an odd last byte. }
  if not ReadPingPongBuffer(Chip, Buffer, ByteCount - (ByteCount mod 2)) then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  if (ByteCount mod 2) <> 0 then
    Result := ReadChipRegister(Chip, PingPongBuffer2 + ByteCount, Buffer[ByteCount - 1]);
  if not Result then
    Host^.LastError := TransportError(Chip);
end;

{ sd_write_data with the command (SD_TM_AUTO_WRITE_2). }
function SdWriteData(Host: PRtsxSdHost; var Command: TMmcCommand; ByteCount: Word; Buffer: PByte;
  TimeoutMilliseconds: LongWord): Boolean;
var
  Chip: PRtsxUsbChip;
  Address: Word;
begin
  Chip := Host^.Chip;
  Host^.LastError := MmcErrorNone;
  if (Buffer <> nil) and (ByteCount <> 0) then
    if not WritePingPongBuffer(Chip, Buffer, ByteCount) then
    begin
      Host^.LastError := TransportError(Chip);
      Exit(False);
    end;
  BeginCommands(Chip);
  AddCommandBytes(Chip, Command.Opcode, Command.Argument);
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountLow, $FF, Byte(ByteCount));
  AddChipCommand(Chip, CommandWrite, RegisterSdByteCountHigh, $FF, Byte(ByteCount shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountLow, $FF, 1);
  AddChipCommand(Chip, CommandWrite, RegisterSdBlockCountHigh, $FF, 0);
  AddChipCommand(Chip, CommandWrite, RegisterSdCfg2, $FF,
    SdCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdCheckCrc7 or SdResponseLength6);
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourcePingPongBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterSdTransfer, $FF, SdTmAutoWrite2 or SdTransferStart);
  AddChipCommand(Chip, CommandCheck, RegisterSdTransfer, SdTransferEnd, SdTransferEnd);
  for Address := RegisterSdCmd1 to RegisterSdCmd4 do
    AddChipCommand(Chip, CommandRead, Address, 0, 0);
  if not SendCommands(Chip, ModeCommandsResponse, TimeoutMilliseconds) or
     not GetResponse(Chip, 5, TimeoutMilliseconds) then
  begin
    Host^.LastError := TransportError(Chip);
    Exit(False);
  end;
  Command.Response[0] := BigEndian32(@Chip^.Response[1]);
  Result := True;
end;

function SdTransferShort(Host: PRtsxSdHost; var Command: TMmcCommand): Boolean;
var
  Data: PMmcData;
begin
  Data := Command.Data;
  if Data^.IsRead then
  begin
    if Host^.InitialMode then
      WriteChipRegister(Host^.Chip, RegisterSdCfg1, SdClockDivideMask, SdClockDivide0);
    Result := SdReadData(Host, @Command, Word(Data^.BlockSize), Data^.Buffer, 200);
    if Host^.InitialMode then
      WriteChipRegister(Host^.Chip, RegisterSdCfg1, SdClockDivideMask, SdClockDivide128);
  end
  else
    Result := SdWriteData(Host, Command, Word(Data^.BlockSize), Data^.Buffer, 200);
end;

{ sd_change_phase: TX (SD_VPCLK0_CTL) or RX (SD_VPCLK1_CTL). }
function SdChangePhase(Host: PRtsxSdHost; SamplePoint: Byte; Transmit: Boolean): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterClockDivider, ClockChange, ClockChange);
  if Transmit then
    AddChipCommand(Chip, CommandWrite, RegisterSdVpClock0Control, $0F, SamplePoint)
  else
    AddChipCommand(Chip, CommandWrite, RegisterSdVpClock1Control, $0F, SamplePoint);
  AddChipCommand(Chip, CommandWrite, RegisterSdVpClock0Control, PhaseNotReset, 0);
  AddChipCommand(Chip, CommandWrite, RegisterSdVpClock0Control, PhaseNotReset, PhaseNotReset);
  AddChipCommand(Chip, CommandWrite, RegisterClockDivider, ClockChange, 0);
  AddChipCommand(Chip, CommandWrite, RegisterSdCfg1, SdAsyncFifoReset, 0);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

{ sd_wait_data_idle: up to 100 looks at SD_DATA_STATE. }
procedure SdWaitDataIdle(Host: PRtsxSdHost);
var
  Attempt: Integer;
  Value: Byte;
begin
  for Attempt := 1 to 100 do
  begin
    Ep0ReadChipRegister(Host^.Chip, RegisterSdDataState, Value);
    if (Value and SdDataIdle) <> 0 then
      Exit;
    SleepMilliseconds(1);
  end;
end;

{ sd_tuning_rx_cmd. }
function SdTuningCommand(Host: PRtsxSdHost; SamplePoint: Byte): Boolean;
var
  Command: TMmcCommand;
begin
  if not SdChangePhase(Host, SamplePoint, False) then
    Exit(False);
  ZeroMemory(@Command, SizeOf(Command));
  Command.Opcode := MmcSendTuningBlock;
  Result := SdReadData(Host, @Command, TuningBlockBytes, nil, 100);
  if not Result then
  begin
    SdWaitDataIdle(Host);
    ClearSdError(Host);
  end;
end;

{ sd_tuning_phase: phases 15 down to 0. }
function SdTuningPhaseMap(Host: PRtsxSdHost): Word;
var
  Phase: Integer;
begin
  Result := 0;
  for Phase := MaximumPhase downto 0 do
    if SdTuningCommand(Host, Byte(Phase)) then
      Result := Result or Word(1 shl Phase);
end;

function SdTuneReceive(Host: PRtsxSdHost): Boolean;
var
  RawMaps: array[0..RxTuningCount - 1] of Word;
  PhaseMap: Word;
  Index: Integer;
  FinalPhase: Byte;
begin
  { A fixed TX phase. }
  if not SdChangePhase(Host, $01, True) then
    Exit(False);
  for Index := 0 to RxTuningCount - 1 do
    RawMaps[Index] := 0;
  for Index := 0 to RxTuningCount - 1 do
  begin
    RawMaps[Index] := SdTuningPhaseMap(Host);
    if RawMaps[Index] = 0 then
      Break;
  end;
  PhaseMap := $FFFF;
  for Index := 0 to RxTuningCount - 1 do
    PhaseMap := PhaseMap and RawMaps[Index];
  if PhaseMap = 0 then
    Exit(False);
  FinalPhase := SearchFinalPhase(PhaseMap);
  if FinalPhase = NoPhase then
    Exit(False);
  Result := SdChangePhase(Host, FinalPhase, False);
end;

end.
