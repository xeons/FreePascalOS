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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The SD/MMC slot of the Realtek PCI card reader (Linux 7.3.7's
  drivers/mmc/host/rtsx_pci_sdmmc.c) as a host of the MMC/SD core
  (Drivers.Mmc.Host's TMmcHost, built into libdriver):

    commands (sd_send_cmd_get_rsp): the command, its response type and
      the response read back from SD_CMD0-4, or for an R2 the 16 bytes
      of the ping-pong buffer, with the start bits and CRC7 checked
    short data (sd_normal_rw: SCR, SD status, switch status): one block
      through the ping-pong buffer
    block reads and writes (sd_rw_multi: CMD17/18, CMD24/25): ADMA from
      a 32-bit DMA bounce buffer of max_req_size (512 KiB), then CMD12
      for a multiple-block one (the stop mmc_blk sends: R1 after a
      read, R1b after a write)
    the bus (sdmmc_set_ios): width, power (the card powered and its
      74 clocks sent, then their stop), timing and the SSC clock with
      its depth, the initial mode under 1 MHz
    the card detect and write-protect switch, the 1.8 V switch, the
      busy lines, and the tuning: the TX phase from the chip's table,
      the RX phase found over 32 sample points three times
      (sd_tuning_rx), DDR50's from the table

  The host's capabilities are realtek_init_host's and init_extra_caps':
  4-bit, SD/MMC high speed, SDR12/25 and the chip's SDR50/SDR104, 8-bit
  for the RTS5209, no MMC where the chip says so, no write protect for
  Lenovo's RTS522A 0x504a. SD Express (the RTS5261 and RTS5264 moving a
  card to PCIe, sdmmc_init_sd_express) is done only when the chip's
  factory test mode asks for it, as Linux; the core offers no SD
  Express of its own (MMC_CAP2_SD_EXP), so such cards run as SD; nor
  MMC DDR52 (EXTRA_CAPS_MMC_HSDDR's MMC_CAP_1_8V_DDR), nor SDIO, which
  Linux turns off here too (MMC_CAP2_NO_SDIO).
}
unit RtsxPci.Sdmmc;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.PciBus,
  Drivers.Mmc.Host,
  RtsxPci.Pcr;

type
  { MMC_POWER_OFF, MMC_POWER_UP, MMC_POWER_ON. }
  TRtsxSdPowerState = (RtsxSdPowerOff, RtsxSdPowerUp, RtsxSdPowerOn);

  TRtsxSdmmcHost = class
  private
    FPcr: TRtsxPcr;
    FMmc: TMmcHost;
    FBounce: TPciDmaBuffer;
    FHasBounce: Boolean;
    function GetMmc: PMmcHost;
    procedure ClearError;
    function CardInterruptSays: Boolean;
    procedure AddCommandBytes(Opcode: Byte; Argument: LongWord);
    procedure AddDataLength(Blocks, BlockSize: Word);
    procedure EnableInitialMode;
    procedure DisableInitialMode;
    function ReadLongData(var Command: TMmcCommand): LongInt;
    function WriteLongData(var Command: TMmcCommand): LongInt;
    function ReadWriteMulti(var Command: TMmcCommand): LongInt;
    procedure NormalReadWrite(var Command: TMmcCommand);
    function ChangePhase(SamplePoint: Byte; Rx: Boolean): LongInt;
    procedure WaitDataIdle;
    function TuningRxCommand(Opcode, SamplePoint: Byte): LongInt;
    function TuningPhase(Opcode: Byte; out PhaseMap: LongWord): LongInt;
    function TuningRx(Opcode: Byte): LongInt;
    function SetBusWidth(Width: TMmcBusWidth): LongInt;
    function PowerOn(State: TRtsxSdPowerState): LongInt;
    function PowerOff: LongInt;
    function SetTiming(Timing: TMmcTiming): LongInt;
  public
    { realtek_pci_sdmmc's state. }
    SscDepth: Byte;
    Clock: LongWord;
    Vpclk: Boolean;
    DoubleClock: Boolean;
    Eject: Boolean;
    InitialMode: Boolean;
    PrevPowerState: TRtsxSdPowerState;
    { Counters, for the tests. }
    Requests: LongWord;
    TuningRuns: LongWord;
    constructor Create(Pcr: TRtsxPcr);
    destructor Destroy; override;
    { rtsx_pci_sdmmc_drv_probe: the bounce buffer, realtek_init_host. }
    function Start: LongInt;
    { rtsx_pci_sdmmc_drv_remove: no more requests (eject). }
    procedure Remove;
    { sd_send_cmd_get_rsp. }
    procedure SendCommandGetResponse(var Command: TMmcCommand);
    { sd_read_data and sd_write_data (Buffer nil: none). }
    function ReadData(var Command: TMmcCommand; ByteCount: Word; Buffer: PByte; BufferLength: LongInt;
      TimeoutMilliseconds: LongInt): LongInt;
    function WriteData(var Command: TMmcCommand; ByteCount: Word; Buffer: PByte; BufferLength: LongInt;
      TimeoutMilliseconds: LongInt): LongInt;
    { sd_request. }
    function Request(var Command: TMmcCommand): Boolean;
    { sdmmc_set_ios with one mmc_ios. }
    procedure ApplyIos(State: TRtsxSdPowerState; ClockHertz: LongWord; Width: TMmcBusWidth; Timing: TMmcTiming);
    function SwitchVoltage(Signal180: Boolean): LongInt;
    function CardBusy: Boolean;
    function ExecuteTuning(Opcode: Byte): LongInt;
    function GetReadOnly: LongInt;
    function GetCardDetect: Boolean;
    { sdmmc_init_sd_express. }
    function InitSdExpress: LongInt;
    property Pcr: TRtsxPcr read FPcr;
    property Mmc: PMmcHost read GetMmc;
  end;

{ sd_search_final_phase over a 32-bit phase map (0xFF: none). }
function RtsxSearchFinalPhase(PhaseMap: LongWord): Byte;
{ A Linux error number (negative) as the core's. }
function RtsxMmcError(Status: LongInt): TMmcError;

implementation

uses
  Driver.MmcPlatform,
  Drivers.Mmc.Commands,
  RtsxPci.Registers,
  RtsxPci.Rts5261Registers,
  RtsxPci.Rts5264Registers,
  RtsxPci.Rts5260Registers;

const
  { SD_SWITCH_VOLTAGE, SD_IO_RW_EXTENDED (include/linux/mmc/sd.h,
    sdio.h). }
  SdSwitchVoltageOpcode = 11;
  SdIoRwExtended = 53;
  { max_req_size, and mmc->ios.power_delay_ms. }
  RtsxSdMaximumRequestBytes = 524288;
  RtsxSdPowerDelayMilliseconds = 5;
  { PCI_VENDOR_ID_LENOVO. }
  LenovoVendorId = $17AA;
  { PCI_EXP_LNKCTL2 and its target link speed. }
  PciExpressLinkControl2 = $30;
  PciExpressLinkControl2Speed = $000F;
  PciExpressLinkControl2Speed2500 = $0001;
  PciExpressLinkControl2Speed5000 = $0002;

function RtsxMmcError(Status: LongInt): TMmcError;
begin
  if Status >= 0 then
    Result := MmcErrorNone
  else if Status = -ErrorTimedOut then
    Result := MmcErrorTimedOut
  else if Status = RtsxIllegalSequence then
    Result := MmcErrorIllegalSequence
  else if Status = -ErrorNoDevice then
    Result := MmcErrorNoMedium
  else if Status = -ErrorInvalidArgument then
    Result := MmcErrorInvalid
  else
    Result := MmcErrorIo;
end;

{ sd_response_type: R1, R6 and R7 alike (the same flags in Linux). }
function SdResponseType(ResponseType: TMmcResponseType): Byte;
begin
  case ResponseType of
    MmcResponseNone:
      Result := SdRspTypeR0;
    MmcResponseR1, MmcResponseR6, MmcResponseR7:
      Result := SdRspTypeR1;
    MmcResponseR1b:
      Result := SdRspTypeR1b;
    MmcResponseR2:
      Result := SdRspTypeR2;
    MmcResponseR3:
      Result := SdRspTypeR3;
  else
    Result := SdRspTypeR0;
  end;
end;

function SdStatusIndex(ResponseType: Byte): LongInt;
begin
  if ResponseType = SdRspTypeR0 then
    Result := 0
  else if ResponseType = SdRspTypeR2 then
    Result := 16
  else
    Result := 5;
end;

function BigEndian32(Bytes: PByte): LongWord;
begin
  Result := (LongWord(Bytes[0]) shl 24) or (LongWord(Bytes[1]) shl 16) or (LongWord(Bytes[2]) shl 8) or
    LongWord(Bytes[3]);
end;

{ mmc_op_multi. }
function IsMultipleBlockOpcode(Opcode: Byte): Boolean;
begin
  Result := (Opcode = MmcReadMultipleBlocks) or (Opcode = MmcWriteMultipleBlocks);
end;

{ sd_rw_cmd. }
function IsReadWriteCommand(Opcode: Byte): Boolean;
begin
  Result := IsMultipleBlockOpcode(Opcode) or (Opcode = MmcReadSingleBlock) or (Opcode = MmcWriteBlock);
end;

{ test_phase_bit and sd_get_phase_len. }
function PhaseLength(PhaseMap: LongWord; StartBit: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to RtsxPhaseMax - 1 do
    if (PhaseMap and (LongWord(1) shl ((StartBit + LongWord(Index)) mod RtsxPhaseMax))) = 0 then
      Exit(Index);
  Result := RtsxPhaseMax;
end;

function RtsxSearchFinalPhase(PhaseMap: LongWord): Byte;
var
  Start, Len, StartFinal, LenFinal: LongInt;
begin
  Result := $FF;
  if PhaseMap = 0 then
    Exit;
  Start := 0;
  StartFinal := 0;
  LenFinal := 0;
  while Start < RtsxPhaseMax do
  begin
    Len := PhaseLength(PhaseMap, LongWord(Start));
    if LenFinal < Len then
    begin
      StartFinal := Start;
      LenFinal := Len;
    end;
    if Len <> 0 then
      Inc(Start, Len)
    else
      Inc(Start);
  end;
  Result := Byte((StartFinal + LenFinal div 2) mod RtsxPhaseMax);
end;

{ --- The host's operations --------------------------------------------------- }

function HostOf(Context: Pointer): TRtsxSdmmcHost; inline;
begin
  Result := TRtsxSdmmcHost(Context);
end;

function SdmmcRequest(Context: Pointer; var Command: TMmcCommand): Boolean;
begin
  Result := HostOf(Context).Request(Command);
end;

function SdmmcSetIos(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
var
  Host: TRtsxSdmmcHost;
begin
  Host := HostOf(Context);
  ActualHertz := Wanted.ClockHertz;
  Result := True;
  if Wanted.PowerMode = MmcPowerModeOff then
  begin
    { mmc_power_off: clock 0, one bit, legacy. }
    Host.ApplyIos(RtsxSdPowerOff, 0, MmcBusWidth1, MmcTimingLegacy);
    ActualHertz := 0;
    Exit;
  end;
  if Host.PrevPowerState = RtsxSdPowerOff then
  begin
    { mmc_power_up: MMC_POWER_UP at the clock left (0) with the initial
      state, the signalling at 3.3 V (mmc_set_initial_signal_voltage),
      power_delay_ms, then MMC_POWER_ON at f_init, power_delay_ms. }
    Host.ApplyIos(RtsxSdPowerUp, 0, MmcBusWidth1, MmcTimingLegacy);
    Host.SwitchVoltage(False);
    SleepMilliseconds(RtsxSdPowerDelayMilliseconds);
    Host.ApplyIos(RtsxSdPowerOn, Wanted.ClockHertz, Wanted.BusWidth, Wanted.Timing);
    SleepMilliseconds(RtsxSdPowerDelayMilliseconds);
    Exit;
  end;
  Host.ApplyIos(RtsxSdPowerOn, Wanted.ClockHertz, Wanted.BusWidth, Wanted.Timing);
end;

function SdmmcCardDetect(Context: Pointer): Boolean;
begin
  Result := HostOf(Context).GetCardDetect;
end;

function SdmmcReadOnly(Context: Pointer): Boolean;
begin
  { mmc_sd_get_ro: an error (no medium) reads as writable. }
  Result := HostOf(Context).GetReadOnly > 0;
end;

function SdmmcSwitchSignalVoltage(Context: Pointer; Signal180: Boolean): Boolean;
begin
  Result := HostOf(Context).SwitchVoltage(Signal180) = 0;
end;

function SdmmcCardBusy(Context: Pointer): Boolean;
begin
  Result := HostOf(Context).CardBusy;
end;

function SdmmcExecuteTuning(Context: Pointer; Opcode: Byte; out RetunePeriodSeconds: LongWord): Boolean;
begin
  { No re-tuning timer (retune_period unset). }
  RetunePeriodSeconds := 0;
  Result := HostOf(Context).ExecuteTuning(Opcode) = 0;
end;

{ --- TRtsxSdmmcHost ---------------------------------------------------------- }

constructor TRtsxSdmmcHost.Create(Pcr: TRtsxPcr);
begin
  inherited Create;
  FPcr := Pcr;
  PrevPowerState := RtsxSdPowerOff;
end;

destructor TRtsxSdmmcHost.Destroy;
begin
  if FHasBounce then
    FPcr.Bus.FreeDma(FBounce);
  inherited Destroy;
end;

function TRtsxSdmmcHost.GetMmc: PMmcHost;
begin
  Result := @FMmc;
end;

function TRtsxSdmmcHost.Start: LongInt;
var
  Status: LongInt;
begin
  Status := FPcr.Bus.AllocateDma(RtsxSdMaximumRequestBytes, GrantDma32Bit, FBounce);
  if Status <> ErrorNone then
    Exit(-Status);
  FHasBounce := True;
  InitializeMmcHost(@FMmc);
  FMmc.Context := Self;
  FMmc.Operations.Request := @SdmmcRequest;
  FMmc.Operations.SetIos := @SdmmcSetIos;
  FMmc.Operations.CardDetect := @SdmmcCardDetect;
  FMmc.Operations.ReadOnly := @SdmmcReadOnly;
  FMmc.Operations.HardwareReset := nil;
  FMmc.Operations.SwitchSignalVoltage := @SdmmcSwitchSignalVoltage;
  FMmc.Operations.CardBusy := @SdmmcCardBusy;
  FMmc.Operations.ExecuteTuning := @SdmmcExecuteTuning;
  { realtek_init_host. }
  FMmc.MinimumHertz := 250000;
  FMmc.MaximumHertz := 208000000;
  FMmc.OcrAvailable := MmcVdd32To33 or MmcVdd33To34 or MmcVdd165To195;
  FMmc.Capabilities := MmcCapFourBitData or MmcCapSdHighSpeed or MmcCapUhsSdr12 or MmcCapUhsSdr25 or
    MmcCapFullPowerCycle;
  if (FPcr.DeviceId = $522A) and (FPcr.SubsystemVendorId = LenovoVendorId) and (FPcr.SubsystemDeviceId = $504A) then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapNoWriteProtect;
  FMmc.MaximumCurrent330 := 400;
  FMmc.MaximumCurrent300 := 0;
  FMmc.MaximumCurrent180 := 800;
  { init_extra_caps. }
  if (FPcr.ExtraCaps and ExtraCapsSdSdr50) <> 0 then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapUhsSdr50;
  if (FPcr.ExtraCaps and ExtraCapsSdSdr104) <> 0 then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapUhsSdr104;
  if (FPcr.ExtraCaps and ExtraCapsSdDdr50) <> 0 then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapUhsDdr50;
  if (FPcr.ExtraCaps and ExtraCapsMmc8bit) <> 0 then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapEightBitData;
  if (FPcr.ExtraCaps and ExtraCapsNoMmc) <> 0 then
    FMmc.Capabilities := FMmc.Capabilities or MmcCapNoMmc;
  FMmc.MaximumRequestBytes := RtsxSdMaximumRequestBytes;
  Result := 0;
end;

procedure TRtsxSdmmcHost.Remove;
begin
  Eject := True;
end;

procedure TRtsxSdmmcHost.ClearError;
begin
  FPcr.WriteRegister(CardStop, SdStop or SdClrErr, SdStop or SdClrErr);
end;

function TRtsxSdmmcHost.CardInterruptSays: Boolean;
begin
  { sd_get_cd_int. }
  Result := (FPcr.ReadL(RtsxBipr) and SdExist) <> 0;
end;

procedure TRtsxSdmmcHost.AddCommandBytes(Opcode: Byte; Argument: LongWord);
begin
  { sd_cmd_set_sd_cmd. }
  FPcr.AddCmd(WriteRegCmd, SdCmd0, $FF, SdCmdStart or Opcode);
  FPcr.WriteBe32(SdCmd1, Argument);
end;

procedure TRtsxSdmmcHost.AddDataLength(Blocks, BlockSize: Word);
begin
  { sd_cmd_set_data_len. }
  FPcr.AddCmd(WriteRegCmd, SdBlockCntL, $FF, Byte(Blocks));
  FPcr.AddCmd(WriteRegCmd, SdBlockCntH, $FF, Byte(Blocks shr 8));
  FPcr.AddCmd(WriteRegCmd, SdByteCntL, $FF, Byte(BlockSize));
  FPcr.AddCmd(WriteRegCmd, SdByteCntH, $FF, Byte(BlockSize shr 8));
end;

procedure TRtsxSdmmcHost.SendCommandGetResponse(var Command: TMmcCommand);
var
  Status: LongInt;
  Timeout: LongInt;
  Index: LongInt;
  Response: PByte;
  Bytes: array[0..15] of Byte;
  ResponseType: Byte;
  StatusIndex: LongInt;
  ClockToggled: Boolean;
begin
  for Index := 0 to 3 do
    Command.Response[Index] := 0;
  Status := 0;
  Timeout := 100;
  ClockToggled := False;
  ResponseType := SdResponseType(Command.ResponseType);
  StatusIndex := SdStatusIndex(ResponseType);
  if ResponseType = SdRspTypeR1b then
  begin
    if Command.BusyTimeoutMilliseconds <> 0 then
      Timeout := LongInt(Command.BusyTimeoutMilliseconds)
    else
      Timeout := 3000;
  end;
  if Command.Opcode = SdSwitchVoltageOpcode then
  begin
    Status := FPcr.WriteRegister(SdBusStat, $FF, SdClkToggleEn);
    if Status < 0 then
    begin
      Command.Error := RtsxMmcError(Status);
      Exit;
    end;
    ClockToggled := True;
  end;
  FPcr.InitCmd;
  AddCommandBytes(Command.Opcode, Command.Argument);
  FPcr.AddCmd(WriteRegCmd, SdCfg2, $FF, ResponseType);
  FPcr.AddCmd(WriteRegCmd, CardDataSource, $01, PingpongBuffer);
  FPcr.AddCmd(WriteRegCmd, SdTransfer, $FF, SdTmCmdRsp or SdTransferStart);
  FPcr.AddCmd(CheckRegCmd, SdTransfer, SdTransferEnd or SdStatIdle, SdTransferEnd or SdStatIdle);
  if ResponseType = SdRspTypeR2 then
  begin
    { Read data from ping-pong buffer. }
    for Index := PpbufBase2 to PpbufBase2 + 15 do
      FPcr.AddCmd(ReadRegCmd, Word(Index), 0, 0);
  end
  else if ResponseType <> SdRspTypeR0 then
  begin
    { Read data from SD_CMDx registers. }
    for Index := SdCmd0 to SdCmd4 do
      FPcr.AddCmd(ReadRegCmd, Word(Index), 0, 0);
  end;
  FPcr.AddCmd(ReadRegCmd, SdStat1, 0, 0);
  Status := FPcr.SendCmd(Timeout);
  if Status < 0 then
  begin
    ClearError;
  end
  else if ResponseType <> SdRspTypeR0 then
  begin
    { Eliminate returned value of CHECK_REG_CMD. }
    Response := FPcr.GetCmdData + 1;
    if (Response[0] and $C0) <> 0 then
      { Check (Start,Transmission) bit of Response. }
      Status := RtsxIllegalSequence
    else if ((ResponseType and SdNoCheckCrc7) = 0) and ((Response[StatusIndex] and SdCrc7Err) <> 0) then
      { Check CRC7. }
      Status := RtsxIllegalSequence
    else if ResponseType = SdRspTypeR2 then
    begin
      { Response[1..15] are the register's bits 127-8 (the controller
        keeps the last byte, CRC7 and the end bit, to itself); the core
        keeps them in four words from bit 8 up. }
      for Index := 0 to 14 do
        Bytes[Index] := Response[15 - Index];
      Bytes[15] := 0;
      for Index := 0 to 3 do
        Command.Response[Index] := LongWord(Bytes[Index * 4]) or (LongWord(Bytes[Index * 4 + 1]) shl 8) or
          (LongWord(Bytes[Index * 4 + 2]) shl 16) or (LongWord(Bytes[Index * 4 + 3]) shl 24);
    end
    else
      Command.Response[0] := BigEndian32(Response + 1);
  end;
  Command.Error := RtsxMmcError(Status);
  if (Status < 0) and ClockToggled then
    FPcr.WriteRegister(SdBusStat, SdClkToggleEn or SdClkForceStop, 0);
end;

function TRtsxSdmmcHost.ReadData(var Command: TMmcCommand; ByteCount: Word; Buffer: PByte;
  BufferLength: LongInt; TimeoutMilliseconds: LongInt): LongInt;
var
  TransferMode: Byte;
begin
  if Buffer = nil then
    BufferLength := 0;
  if Command.Opcode = MmcSendTuningBlock then
    TransferMode := SdTmAutoTuning
  else
    TransferMode := SdTmNormalRead;
  FPcr.InitCmd;
  AddCommandBytes(Command.Opcode, Command.Argument);
  AddDataLength(1, ByteCount);
  FPcr.AddCmd(WriteRegCmd, SdCfg2, $FF, SdCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdCheckCrc7 or
    SdRspLen6);
  if TransferMode <> SdTmAutoTuning then
    FPcr.AddCmd(WriteRegCmd, CardDataSource, $01, PingpongBuffer);
  FPcr.AddCmd(WriteRegCmd, SdTransfer, $FF, TransferMode or SdTransferStart);
  FPcr.AddCmd(CheckRegCmd, SdTransfer, SdTransferEnd, SdTransferEnd);
  Result := FPcr.SendCmd(TimeoutMilliseconds);
  if Result < 0 then
    Exit;
  if (Buffer <> nil) and (BufferLength <> 0) then
  begin
    Result := FPcr.ReadPpbuf(Buffer, BufferLength);
    if Result < 0 then
      Exit;
  end;
  Result := 0;
end;

function TRtsxSdmmcHost.WriteData(var Command: TMmcCommand; ByteCount: Word; Buffer: PByte;
  BufferLength: LongInt; TimeoutMilliseconds: LongInt): LongInt;
begin
  if Buffer = nil then
    BufferLength := 0;
  SendCommandGetResponse(Command);
  if Command.Error <> MmcErrorNone then
    Exit(-ErrorIo);
  if (Buffer <> nil) and (BufferLength <> 0) then
  begin
    Result := FPcr.WritePpbuf(Buffer, BufferLength);
    if Result < 0 then
      Exit;
  end;
  FPcr.InitCmd;
  AddDataLength(1, ByteCount);
  FPcr.AddCmd(WriteRegCmd, SdCfg2, $FF, SdCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdCheckCrc7 or
    SdRspLen0);
  FPcr.AddCmd(WriteRegCmd, SdTransfer, $FF, SdTransferStart or SdTmAutoWrite3);
  FPcr.AddCmd(CheckRegCmd, SdTransfer, SdTransferEnd, SdTransferEnd);
  Result := FPcr.SendCmd(TimeoutMilliseconds);
  if Result < 0 then
    Exit;
  Result := 0;
end;

function CardIsUhs(constref Mmc: TMmcHost): Boolean;
begin
  { mmc_card_uhs: the bus timing SDR12 to DDR50. }
  Result := Mmc.Ios.Timing in [MmcTimingUhsSdr12, MmcTimingUhsSdr25, MmcTimingUhsSdr50, MmcTimingUhsSdr104,
    MmcTimingUhsDdr50];
end;

function TRtsxSdmmcHost.ReadLongData(var Command: TMmcCommand): LongInt;
var
  Config2: Byte;
  DataLength: LongWord;
  ResponseType: Byte;
begin
  Config2 := 0;
  DataLength := Command.Data^.BlockSize * Command.Data^.BlockCount;
  ResponseType := SdResponseType(Command.ResponseType);
  if not CardIsUhs(FMmc) then
    Config2 := Config2 or SdNoCheckWaitCrcTo;
  FPcr.InitCmd;
  AddCommandBytes(Command.Opcode, Command.Argument);
  AddDataLength(Word(Command.Data^.BlockCount), Word(Command.Data^.BlockSize));
  FPcr.AddCmd(WriteRegCmd, Irqstat0, DmaDoneInt, DmaDoneInt);
  FPcr.AddCmd(WriteRegCmd, Dmatc3, $FF, Byte(DataLength shr 24));
  FPcr.AddCmd(WriteRegCmd, Dmatc2, $FF, Byte(DataLength shr 16));
  FPcr.AddCmd(WriteRegCmd, Dmatc1, $FF, Byte(DataLength shr 8));
  FPcr.AddCmd(WriteRegCmd, Dmatc0, $FF, Byte(DataLength));
  FPcr.AddCmd(WriteRegCmd, Dmactl, $03 or DmaPackSizeMask, DmaDirFromCard or DmaEn or Dma512);
  FPcr.AddCmd(WriteRegCmd, CardDataSource, $01, RingBuffer);
  FPcr.AddCmd(WriteRegCmd, SdCfg2, $FF, Config2 or ResponseType);
  FPcr.AddCmd(WriteRegCmd, SdTransfer, $FF, SdTransferStart or SdTmAutoRead2);
  FPcr.AddCmd(CheckRegCmd, SdTransfer, SdTransferEnd, SdTransferEnd);
  FPcr.SendCmdNoWait;
  Result := FPcr.DmaTransfer(FBounce.DeviceAddress, DataLength, True, 10000);
  if Result < 0 then
  begin
    ClearError;
    Exit;
  end;
  { dma_unmap_sg: the bounce buffer's blocks to the caller. }
  Move(PByte(FBounce.Address)^, Command.Data^.Buffer^, DataLength);
  Result := 0;
end;

function TRtsxSdmmcHost.WriteLongData(var Command: TMmcCommand): LongInt;
var
  Config2: Byte;
  DataLength: LongWord;
begin
  DataLength := Command.Data^.BlockSize * Command.Data^.BlockCount;
  { dma_map_sg: the caller's blocks into the bounce buffer. }
  Move(Command.Data^.Buffer^, PByte(FBounce.Address)^, DataLength);
  SendCommandGetResponse(Command);
  if Command.Error <> MmcErrorNone then
    Exit(-ErrorIo);
  Config2 := SdNoCalculateCrc7 or SdCheckCrc16 or SdNoWaitBusyEnd or SdNoCheckCrc7 or SdRspLen0;
  if not CardIsUhs(FMmc) then
    Config2 := Config2 or SdNoCheckWaitCrcTo;
  FPcr.InitCmd;
  AddDataLength(Word(Command.Data^.BlockCount), Word(Command.Data^.BlockSize));
  FPcr.AddCmd(WriteRegCmd, Irqstat0, DmaDoneInt, DmaDoneInt);
  FPcr.AddCmd(WriteRegCmd, Dmatc3, $FF, Byte(DataLength shr 24));
  FPcr.AddCmd(WriteRegCmd, Dmatc2, $FF, Byte(DataLength shr 16));
  FPcr.AddCmd(WriteRegCmd, Dmatc1, $FF, Byte(DataLength shr 8));
  FPcr.AddCmd(WriteRegCmd, Dmatc0, $FF, Byte(DataLength));
  FPcr.AddCmd(WriteRegCmd, Dmactl, $03 or DmaPackSizeMask, DmaDirToCard or DmaEn or Dma512);
  FPcr.AddCmd(WriteRegCmd, CardDataSource, $01, RingBuffer);
  FPcr.AddCmd(WriteRegCmd, SdCfg2, $FF, Config2);
  FPcr.AddCmd(WriteRegCmd, SdTransfer, $FF, SdTransferStart or SdTmAutoWrite3);
  FPcr.AddCmd(CheckRegCmd, SdTransfer, SdTransferEnd, SdTransferEnd);
  FPcr.SendCmdNoWait;
  Result := FPcr.DmaTransfer(FBounce.DeviceAddress, DataLength, False, 10000);
  if Result < 0 then
  begin
    ClearError;
    Exit;
  end;
  Result := 0;
end;

procedure TRtsxSdmmcHost.EnableInitialMode;
begin
  FPcr.WriteRegister(SdCfg1, SdClkDivideMask, SdClkDivide128);
end;

procedure TRtsxSdmmcHost.DisableInitialMode;
begin
  FPcr.WriteRegister(SdCfg1, SdClkDivideMask, SdClkDivide0);
end;

function TRtsxSdmmcHost.ReadWriteMulti(var Command: TMmcCommand): LongInt;
begin
  if Command.Data^.IsRead then
  begin
    if InitialMode then
      DisableInitialMode;
    Result := ReadLongData(Command);
    if InitialMode then
      EnableInitialMode;
    Exit;
  end;
  Result := WriteLongData(Command);
end;

procedure TRtsxSdmmcHost.NormalReadWrite(var Command: TMmcCommand);
var
  Buffer: array of Byte;
  BlockSize: LongWord;
  Status: LongInt;
begin
  BlockSize := Command.Data^.BlockSize;
  SetLength(Buffer, BlockSize);
  FillChar(Buffer[0], BlockSize, 0);
  if Command.Data^.IsRead then
  begin
    if InitialMode then
      DisableInitialMode;
    Status := ReadData(Command, Word(BlockSize), @Buffer[0], LongInt(BlockSize), 200);
    if InitialMode then
      EnableInitialMode;
    { sg_copy_from_buffer. }
    Move(Buffer[0], Command.Data^.Buffer^, BlockSize);
  end
  else
  begin
    { sg_copy_to_buffer. }
    Move(Command.Data^.Buffer^, Buffer[0], BlockSize);
    Status := WriteData(Command, Word(BlockSize), @Buffer[0], LongInt(BlockSize), 200);
  end;
  if (Status < 0) and (Command.Error = MmcErrorNone) then
    Command.Error := RtsxMmcError(Status)
  else if Status >= 0 then
    Command.Error := MmcErrorNone;
end;

function TRtsxSdmmcHost.ChangePhase(SamplePoint: Byte; Rx: Boolean): LongInt;
var
  PhaseControl: Word;
begin
  FPcr.WriteRegister(ClkCtl, ChangeClk, ChangeClk);
  if Rx then
  begin
    PhaseControl := SdVprxCtl;
    FPcr.WriteRegister(SdVprxCtl, PhaseSelectMask, SamplePoint);
  end
  else
  begin
    PhaseControl := SdVptxCtl;
    FPcr.WriteRegister(SdVptxCtl, PhaseSelectMask, SamplePoint);
  end;
  FPcr.WriteRegister(PhaseControl, PhaseNotReset, 0);
  FPcr.WriteRegister(PhaseControl, PhaseNotReset, PhaseNotReset);
  FPcr.WriteRegister(ClkCtl, ChangeClk, 0);
  FPcr.WriteRegister(SdCfg1, SdAsyncFifoNotRst, 0);
  Result := 0;
end;

procedure TRtsxSdmmcHost.WaitDataIdle;
var
  Index: LongInt;
  Value: Byte;
begin
  Value := 0;
  for Index := 0 to 99 do
  begin
    FPcr.ReadRegister(SdDataState, Value);
    if (Value and SdDataIdle) <> 0 then
      Exit;
    FPcr.Delay(100);
  end;
end;

function TRtsxSdmmcHost.TuningRxCommand(Opcode, SamplePoint: Byte): LongInt;
var
  Command: TMmcCommand;
begin
  ChangePhase(SamplePoint, True);
  FPcr.WriteRegister(SdCfg3, SdRsp80clkTimeoutEn, SdRsp80clkTimeoutEn);
  Command := Default(TMmcCommand);
  Command.Opcode := Opcode;
  Result := ReadData(Command, $40, nil, 0, 100);
  if Result < 0 then
  begin
    { Wait till SD DATA IDLE. }
    WaitDataIdle;
    ClearError;
    FPcr.WriteRegister(SdCfg3, SdRsp80clkTimeoutEn, 0);
    Exit;
  end;
  FPcr.WriteRegister(SdCfg3, SdRsp80clkTimeoutEn, 0);
  Result := 0;
end;

function TRtsxSdmmcHost.TuningPhase(Opcode: Byte; out PhaseMap: LongWord): LongInt;
var
  Index: LongInt;
begin
  PhaseMap := 0;
  for Index := 0 to RtsxPhaseMax - 1 do
    if TuningRxCommand(Opcode, Byte(Index)) = 0 then
      PhaseMap := PhaseMap or (LongWord(1) shl Index);
  Result := 0;
end;

function TRtsxSdmmcHost.TuningRx(Opcode: Byte): LongInt;
var
  RawPhaseMap: array[0..RxTuningCnt - 1] of LongWord;
  PhaseMap: LongWord;
  FinalPhase: Byte;
  Index: LongInt;
begin
  Inc(TuningRuns);
  for Index := 0 to RxTuningCnt - 1 do
    RawPhaseMap[Index] := 0;
  for Index := 0 to RxTuningCnt - 1 do
  begin
    Result := TuningPhase(Opcode, RawPhaseMap[Index]);
    if Result < 0 then
      Exit;
    if RawPhaseMap[Index] = 0 then
      Break;
  end;
  PhaseMap := $FFFFFFFF;
  for Index := 0 to RxTuningCnt - 1 do
    PhaseMap := PhaseMap and RawPhaseMap[Index];
  if PhaseMap = 0 then
    Exit(-ErrorInvalidArgument);
  FinalPhase := RtsxSearchFinalPhase(PhaseMap);
  if FinalPhase = $FF then
    Exit(-ErrorInvalidArgument);
  Result := ChangePhase(FinalPhase, True);
  if Result < 0 then
    Exit;
  Result := 0;
end;

function TRtsxSdmmcHost.Request(var Command: TMmcCommand): Boolean;
var
  Status: LongInt;
  DataSize: LongWord;
  Stop: TMmcCommand;
begin
  Inc(Requests);
  if Eject or not CardInterruptSays then
  begin
    Command.Error := MmcErrorNoMedium;
    Exit(False);
  end;
  Status := FPcr.CardExclusiveCheck(RtsxSdCard);
  if Status <> 0 then
  begin
    Command.Error := RtsxMmcError(Status);
    Exit(False);
  end;
  FPcr.StartRun;
  FPcr.SwitchClock(Clock, SscDepth, InitialMode, DoubleClock, Vpclk);
  FPcr.WriteRegister(CardSelect, $07, SdModSel);
  FPcr.WriteRegister(CardShareMode, CardShareMask, CardShare48Sd);
  DataSize := 0;
  if Command.Data <> nil then
    DataSize := Command.Data^.BlockCount * Command.Data^.BlockSize;
  if DataSize = 0 then
    SendCommandGetResponse(Command)
  else if DataSize > RtsxSdMaximumRequestBytes then
    Command.Error := MmcErrorInvalid
  else if IsReadWriteCommand(Command.Opcode) or
    ((Command.Opcode = SdIoRwExtended) and (Command.Data^.BlockSize = 512)) then
  begin
    Status := ReadWriteMulti(Command);
    if Status < 0 then
    begin
      if Command.Error = MmcErrorNone then
        Command.Error := RtsxMmcError(Status);
    end
    else
      Command.Error := MmcErrorNone;
    if IsMultipleBlockOpcode(Command.Opcode) then
    begin
      { mrq->stop: mmc_blk's CMD12, R1 after a read, R1b after a write. }
      Stop := Default(TMmcCommand);
      Stop.Opcode := MmcStopTransmission;
      if Command.Data^.IsRead then
        Stop.ResponseType := MmcResponseR1
      else
        Stop.ResponseType := MmcResponseR1b;
      SendCommandGetResponse(Stop);
      if (Stop.Error <> MmcErrorNone) and (Command.Error = MmcErrorNone) then
        Command.Error := Stop.Error;
    end;
  end
  else
    NormalReadWrite(Command);
  FPcr.MarkBusy;
  Result := Command.Error = MmcErrorNone;
end;

function TRtsxSdmmcHost.SetBusWidth(Width: TMmcBusWidth): LongInt;
const
  Widths: array[TMmcBusWidth] of Byte = (SdBusWidth1bit, SdBusWidth4bit, SdBusWidth8bit);
begin
  Result := FPcr.WriteRegister(SdCfg1, $03, Widths[Width]);
end;

function TRtsxSdmmcHost.PowerOn(State: TRtsxSdPowerState): LongInt;
var
  Value: LongWord;
  TestMode: Byte;
begin
  if PrevPowerState = RtsxSdPowerOn then
    Exit(0);
  if PrevPowerState = RtsxSdPowerUp then
  begin
    FPcr.WriteRegister(SdBusStat, SdClkToggleEn, 0);
    PrevPowerState := State;
    Exit(0);
  end;
  { msleep(100). }
  FPcr.Delay(100000);
  FPcr.InitCmd;
  FPcr.AddCmd(WriteRegCmd, CardSelect, $07, SdModSel);
  FPcr.AddCmd(WriteRegCmd, CardShareMode, CardShareMask, CardShare48Sd);
  FPcr.AddCmd(WriteRegCmd, CardClkEn, SdClkEn, SdClkEn);
  Result := FPcr.SendCmd(100);
  if Result < 0 then
    Exit;
  Result := FPcr.CardPullCtlEnable(RtsxSdCard);
  if Result < 0 then
    Exit;
  Result := FPcr.CardPowerOn(RtsxSdCard);
  if Result < 0 then
    Exit;
  FPcr.Delay(1000);
  Result := FPcr.WriteRegister(CardOe, SdOutputEn, SdOutputEn);
  if Result < 0 then
    Exit;
  { Send at least 74 clocks. }
  FPcr.WriteRegister(SdBusStat, SdClkToggleEn, SdClkToggleEn);
  if (FPcr.DeviceId = RtsxPid5261) or (FPcr.DeviceId = RtsxPid5264) then
  begin
    { If test mode is set switch to SD Express mandatorily, this is
      only for factory testing. }
    TestMode := 0;
    FPcr.ReadRegister(Rts5261FwCfgInfo0, TestMode);
    if (TestMode and Rts5261FwExpressTestMask) <> 0 then
    begin
      InitSdExpress;
      Exit(0);
    end;
    { The hardware reads the write-protect switch when resuming, and
      picks the legacy interface if it is set: SD Express off. }
    Value := FPcr.ReadL(RtsxBipr);
    if (Value and SdWriteProtect) <> 0 then
      FPcr.ExtraCaps := FPcr.ExtraCaps and not LongWord(ExtraCapsSdExpress);
  end;
  PrevPowerState := State;
  Result := 0;
end;

function TRtsxSdmmcHost.PowerOff: LongInt;
begin
  PrevPowerState := RtsxSdPowerOff;
  FPcr.InitCmd;
  FPcr.AddCmd(WriteRegCmd, CardClkEn, SdClkEn, 0);
  FPcr.AddCmd(WriteRegCmd, CardOe, SdOutputEn, 0);
  Result := FPcr.SendCmd(100);
  if Result < 0 then
    Exit;
  Result := FPcr.CardPowerOff(RtsxSdCard);
  if Result < 0 then
    Exit;
  Result := FPcr.CardPullCtlDisable(RtsxSdCard);
end;

function TRtsxSdmmcHost.SetTiming(Timing: TMmcTiming): LongInt;
begin
  FPcr.InitCmd;
  case Timing of
    MmcTimingUhsSdr104, MmcTimingUhsSdr50:
      begin
        FPcr.AddCmd(WriteRegCmd, SdCfg1, $0C or SdAsyncFifoNotRst, Sd30Mode or SdAsyncFifoNotRst);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
        FPcr.AddCmd(WriteRegCmd, CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, 0);
      end;
    MmcTimingUhsDdr50:
      begin
        FPcr.AddCmd(WriteRegCmd, SdCfg1, $0C or SdAsyncFifoNotRst, SdDdrMode or SdAsyncFifoNotRst);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
        FPcr.AddCmd(WriteRegCmd, CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, 0);
        FPcr.AddCmd(WriteRegCmd, SdPushPointCtl, DdrVarTxCmdDat, DdrVarTxCmdDat);
        FPcr.AddCmd(WriteRegCmd, SdSamplePointCtl, DdrVarRxDat or DdrVarRxCmd, DdrVarRxDat or DdrVarRxCmd);
      end;
    MmcTimingMmcHighSpeed, MmcTimingSdHighSpeed:
      begin
        FPcr.AddCmd(WriteRegCmd, SdCfg1, $0C, Sd20Mode);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
        FPcr.AddCmd(WriteRegCmd, CardClkSource, $FF, CrcFixClk or Sd30VarClk0 or SampleVarClk1);
        FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, 0);
        FPcr.AddCmd(WriteRegCmd, SdPushPointCtl, Sd20TxSelMask, Sd20Tx14Ahead);
        FPcr.AddCmd(WriteRegCmd, SdSamplePointCtl, Sd20RxSelMask, Sd20Rx14Delay);
      end;
  else
    begin
      FPcr.AddCmd(WriteRegCmd, SdCfg1, $0C, Sd20Mode);
      FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
      FPcr.AddCmd(WriteRegCmd, CardClkSource, $FF, CrcFixClk or Sd30VarClk0 or SampleVarClk1);
      FPcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, 0);
      FPcr.AddCmd(WriteRegCmd, SdPushPointCtl, $FF, 0);
      FPcr.AddCmd(WriteRegCmd, SdSamplePointCtl, Sd20RxSelMask, Sd20RxPosEdge);
    end;
  end;
  Result := FPcr.SendCmd(100);
end;

procedure TRtsxSdmmcHost.ApplyIos(State: TRtsxSdPowerState; ClockHertz: LongWord; Width: TMmcBusWidth;
  Timing: TMmcTiming);
begin
  if Eject then
    Exit;
  if FPcr.CardExclusiveCheck(RtsxSdCard) <> 0 then
    Exit;
  FPcr.StartRun;
  SetBusWidth(Width);
  if State = RtsxSdPowerOff then
    PowerOff
  else
    PowerOn(State);
  SetTiming(Timing);
  Vpclk := False;
  DoubleClock := True;
  case Timing of
    MmcTimingUhsSdr104, MmcTimingUhsSdr50:
      begin
        SscDepth := RtsxSscDepth2m;
        Vpclk := True;
        DoubleClock := False;
      end;
    MmcTimingUhsDdr50, MmcTimingUhsSdr25:
      SscDepth := RtsxSscDepth1m;
  else
    SscDepth := RtsxSscDepth500k;
  end;
  InitialMode := ClockHertz <= 1000000;
  Clock := ClockHertz;
  FPcr.SwitchClock(ClockHertz, SscDepth, InitialMode, DoubleClock, Vpclk);
  FPcr.MarkBusy;
end;

function TRtsxSdmmcHost.GetReadOnly: LongInt;
begin
  if Eject then
    Exit(-ErrorNoDevice);
  FPcr.StartRun;
  { Check SD mechanical write-protect switch. }
  Result := 0;
  if (FPcr.ReadL(RtsxBipr) and SdWriteProtect) <> 0 then
    Result := 1;
  FPcr.MarkBusy;
end;

function TRtsxSdmmcHost.GetCardDetect: Boolean;
begin
  if Eject then
    Exit(False);
  FPcr.StartRun;
  { Check SD card detect. }
  Result := (FPcr.CardExistNow and SdExist) <> 0;
  FPcr.MarkBusy;
end;

function TRtsxSdmmcHost.SwitchVoltage(Signal180: Boolean): LongInt;
var
  Voltage: Byte;
begin
  if Eject then
    Exit(-ErrorNoDevice);
  Result := FPcr.CardExclusiveCheck(RtsxSdCard);
  if Result <> 0 then
    Exit;
  FPcr.StartRun;
  if Signal180 then
    Voltage := Output1v8
  else
    Voltage := Output3v3;
  Result := 0;
  if Voltage = Output1v8 then
    { Stop toggle SD clock. }
    Result := FPcr.WriteRegister(SdBusStat, $FF, SdClkForceStop);
  if Result >= 0 then
    Result := FPcr.SwitchOutputVoltage(Voltage);
  { Stop toggle SD clock in idle. }
  if Result < 0 then
    FPcr.WriteRegister(SdBusStat, SdClkToggleEn or SdClkForceStop, 0);
  FPcr.MarkBusy;
  if Result > 0 then
    Result := 0;
end;

function TRtsxSdmmcHost.CardBusy: Boolean;
var
  Status: LongInt;
  Value: Byte;
  Mask: Byte;
begin
  Mask := SdDat3Status or SdDat2Status or SdDat1Status or SdDat0Status;
  Value := 0;
  FPcr.StartRun;
  Status := FPcr.WriteRegister(SdBusStat, SdClkToggleEn or SdClkForceStop, SdClkToggleEn);
  if Status = 0 then
  begin
    FPcr.Delay(1000);
    Status := FPcr.ReadRegister(SdBusStat, Value);
    if Status = 0 then
      Status := FPcr.WriteRegister(SdBusStat, SdClkToggleEn or SdClkForceStop, 0);
  end;
  FPcr.MarkBusy;
  { An error reads as busy (its non-zero return). }
  if Status <> 0 then
    Exit(True);
  { Check if any pin between dat[0:3] is low. }
  Result := (Value and Mask) <> Mask;
end;

function TRtsxSdmmcHost.ExecuteTuning(Opcode: Byte): LongInt;
begin
  if Eject then
    Exit(-ErrorNoDevice);
  Result := FPcr.CardExclusiveCheck(RtsxSdCard);
  if Result <> 0 then
    Exit;
  FPcr.StartRun;
  { Set initial TX phase. }
  case FMmc.Ios.Timing of
    MmcTimingUhsSdr104:
      Result := ChangePhase(Sdr104Phase(FPcr.TxInitialPhase), False);
    MmcTimingUhsSdr50:
      Result := ChangePhase(Sdr50Phase(FPcr.TxInitialPhase), False);
    MmcTimingUhsDdr50:
      Result := ChangePhase(Ddr50Phase(FPcr.TxInitialPhase), False);
  else
    Result := 0;
  end;
  if Result = 0 then
  begin
    { Tuning RX phase. }
    if (FMmc.Ios.Timing = MmcTimingUhsSdr104) or (FMmc.Ios.Timing = MmcTimingUhsSdr50) then
      Result := TuningRx(Opcode)
    else if FMmc.Ios.Timing = MmcTimingUhsDdr50 then
      Result := ChangePhase(Ddr50Phase(FPcr.RxInitialPhase), True);
  end;
  FPcr.MarkBusy;
end;

function TRtsxSdmmcHost.InitSdExpress: LongInt;
var
  RelinkTime: LongWord;
begin
  if FPcr.DeviceId = RtsxPid5264 then
  begin
    FPcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl2, PciExpressLinkControl2Speed,
      PciExpressLinkControl2Speed2500);
    FPcr.WriteConfigByte($80E, $02);
    FPcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl2, PciExpressLinkControl2Speed,
      PciExpressLinkControl2Speed5000);
  end;
  { Set relink_time for changing to PCIe card. }
  RelinkTime := $8FFF;
  FPcr.WriteRegister($FF01, $FF, Byte(RelinkTime));
  FPcr.WriteRegister($FF02, $FF, Byte(RelinkTime shr 8));
  FPcr.WriteRegister($FF03, $01, Byte(RelinkTime shr 16));
  FPcr.WriteRegister(Petxcfg, $80, $80);
  FPcr.WriteRegister(LdoVccCfg0, Rts5261Ldo1OcpThdMask, FPcr.Option.Sd800mAOcpThd);
  if Assigned(FPcr.Ops.DisableAutoBlink) then
    FPcr.Ops.DisableAutoBlink(FPcr);
  if FPcr.DeviceId = RtsxPid5264 then
  begin
    FPcr.WriteRegister(Rts5264AutoloadCfg2, Rts5264ChipRstNSel, Rts5264ChipRstNSel);
    FPcr.WriteRegister(GpioCtl, $02, $00);
  end;
  { For PCIe/NVMe mode can't enter delink issue. }
  FPcr.HwParam.InterruptEn := FPcr.HwParam.InterruptEn and not LongWord(SdIntEn);
  FPcr.WriteL(RtsxBier, FPcr.HwParam.InterruptEn);
  FPcr.WriteRegister(Rts5260AutoloadCfg4, Rts5261AuxClk16mEn, Rts5261AuxClk16mEn);
  FPcr.WriteRegister(Rts5261FwCfg0, Rts5261FwEnterExpress, Rts5261FwEnterExpress);
  FPcr.WriteRegister(Rts5261FwCfg1, Rts5261McuClockGating, Rts5261McuClockGating);
  FPcr.WriteRegister(Rts5261FwCfg1, Rts5261McuBusSelMask or Rts5261McuClockSelMask or Rts5261DriverEnableFw,
    Rts5261McuClockSel16m or Rts5261DriverEnableFw);
  Eject := True;
  Result := 0;
end;

end.
