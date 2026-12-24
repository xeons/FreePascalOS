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
  The SD host of Realtek's USB card readers as an mmc host (Linux's
  drivers/mmc/host/rtsx_usb_sdmmc.c, rtsx_usb_sdmmc_ops):

  - Request (sdmmc_request): refused without a card or after an over
    current (ENOMEDIUM); no data: the command alone; 512-byte blocks
    (not MMC's extended CSD) or CMD18/CMD25: the command, the blocks,
    then CMD12 and the FIFO flushed; else the short transfer. A failed
    request looks at the card detect again (sdmmc_get_cd); one that
    timed out while no card is set up (mmc->card) has the card counted
    as absent until it is taken out (suppress_cd), so a card that does
    not answer is not brought up again and again.
  - SetIos (sdmmc_set_ios): the power mode (power up: card select, share
    mode, the SD clock, the pull controls of the package, partial power,
    0.8-1 ms, full power with the SSC powered down, 20 ms, the SSC on,
    the LDO and the output; then the clock toggled for the 74 cycles
    until power on; power off the other way, the pulls released), the
    bus width (SD_CFG1), the timing (sd_set_timing), the SSC depth and
    double clock of the timing, and the clock (rtsx_usb_switch_clock; at
    1 MHz or less the initial mode, about 234 kHz). The core's power up
    is mmc_power_up's two steps here: MMC_POWER_UP at clock 0, the
    signalling at 3.3 V (mmc_set_initial_signal_voltage), 10 ms,
    MMC_POWER_ON at the identification clock, 10 ms.
  - CardDetect (sdmmc_get_cd): the card status's SD bit; its OCP bits
    kept, cleared (OCPCTL) when there is no card. ReadOnly: its write
    protect bit.
  - SwitchSignalVoltage, CardBusy, ExecuteTuning: UHS-I's 1.8 V switch
    (sdmmc_switch_voltage), the DAT lines (sdmmc_card_busy) and the RX
    phase tuning (sdmmc_execute_tuning: none in DDR50).
  - The light "mmcN::" (rtsx_usb_led_control): CARD_GPIO, not while the
    card is powered off.

  The limits are rtsx_usb_init_host's: 250 kHz to 208 MHz, 3.2-3.4 V and
  1.65-1.95 V, 4-bit data, SD and MMC high speed, UHS-I SDR12, SDR25
  and SDR50 (not SDR104 or DDR50), a full power cycle, 400 mA at 3.3 V
  and 800 mA at 1.8 V, requests of up to 512 KiB.
}
unit Drivers.RtsxUsb.SdHost;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.RtsxUsb.SdCommands;

{ Mmc's operations and limits for Host (InitializeMmcHost is the
  caller's). }
procedure SetUpRtsxSdMmcHost(Host: PRtsxSdHost; Mmc: PMmcHost);
{ The light's setter (Io.Lights): Context the host. }
function SetRtsxSdLight(Context: Pointer; Brightness: LongWord): Boolean;

implementation

uses
  Kernel.Mutex,
  Kernel.Scheduler,
  Drivers.Mmc.Commands,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands,
  Drivers.RtsxUsb.Chip;

const
  { mmc_power_up's power_delay_ms. }
  PowerDelayMilliseconds = 10;
  InitialModeHertz = 1000000;
  InitialClockHertz = 30000000 div 128;

{ --- Card detect ------------------------------------------------------------- }

{ sdmmc_get_cd with the chip's lock held. }
function DetectCard(Host: PRtsxSdHost): Boolean;
var
  Chip: PRtsxUsbChip;
  Status: Word;
begin
  Chip := Host^.Chip;
  Result := False;
  if GetCardStatus(Chip, Status) then
  begin
    Host^.OcpStatus := (Status shr 4) and $03;
    if (Status and StatusSdCard) = 0 then
      Host^.SuppressCardDetect := False
    else if not Host^.SuppressCardDetect then
    begin
      Host^.CardExist := True;
      Exit(True);
    end;
  end;
  if (Host^.OcpStatus and (MsOcpNow or MsOcpEver)) <> 0 then
  begin
    WriteChipRegister(Chip, RegisterOcpControl, MsOcpClear, MsOcpClear);
    Host^.OcpStatus := 0;
  end;
  Host^.CardExist := False;
end;

function RtsxCardDetect(Context: Pointer): Boolean;
var
  Host: PRtsxSdHost;
begin
  Host := PRtsxSdHost(Context);
  if Host^.HostRemoval then
    Exit(False);
  AcquireMutex(Host^.Chip^.Lock);
  Result := DetectCard(Host);
  ReleaseMutex(Host^.Chip^.Lock);
end;

function RtsxReadOnly(Context: Pointer): Boolean;
var
  Host: PRtsxSdHost;
  Status: Word;
  Read: Boolean;
begin
  Host := PRtsxSdHost(Context);
  if Host^.HostRemoval then
    Exit(False);
  AcquireMutex(Host^.Chip^.Lock);
  Read := GetCardStatus(Host^.Chip, Status);
  ReleaseMutex(Host^.Chip^.Lock);
  { A failed look is not read only. }
  Result := Read and ((Status and StatusSdWriteProtect) <> 0);
end;

{ --- Requests ---------------------------------------------------------------- }

function IsMultipleBlockOpcode(Opcode: Byte): Boolean;
begin
  Result := (Opcode = MmcReadMultipleBlocks) or (Opcode = MmcWriteMultipleBlocks);
end;

{ The command with its blocks, then CMD12 for a multiple block one. }
function RunBlockRequest(Host: PRtsxSdHost; var Command: TMmcCommand): Boolean;
var
  Data: PMmcData;
  Stop: array[0..3] of LongWord;
  StopType: TMmcResponseType;
begin
  Data := Command.Data;
  if not SdSendCommand(Host, Command.Opcode, Command.Argument, Command.ResponseType, Command.BusyTimeoutMilliseconds,
    Command.Response) then
  begin
    Command.Error := Host^.LastError;
    Exit(False);
  end;
  Result := SdTransferBlocks(Host, Data^.IsRead, Data^.BlockCount, Data^.Buffer);
  if not Result then
    Command.Error := Host^.LastError;
  if IsMultipleBlockOpcode(Command.Opcode) then
  begin
    if Data^.IsRead then
      StopType := MmcResponseR1
    else
      StopType := MmcResponseR1b;
    if not SdSendCommand(Host, MmcStopTransmission, 0, StopType, 0, Stop) and Result then
    begin
      Command.Error := Host^.LastError;
      Result := False;
    end;
    WriteChipRegister(Host^.Chip, RegisterMcFifoControl, FifoFlush, FifoFlush);
  end;
end;

function RtsxRequest(Context: Pointer; var Command: TMmcCommand): Boolean;
var
  Host: PRtsxSdHost;
  DataSize: LongWord;
begin
  Host := PRtsxSdHost(Context);
  Command.Error := MmcErrorNoMedium;
  if Host^.HostRemoval then
    Exit(False);
  Result := False;
  if Host^.CardExist and ((Host^.OcpStatus and (MsOcpNow or MsOcpEver)) = 0) then
  begin
    AcquireMutex(Host^.Chip^.Lock);
    DataSize := 0;
    if Command.Data <> nil then
      DataSize := Command.Data^.BlockCount * Command.Data^.BlockSize;
    if DataSize = 0 then
      Result := SdSendCommand(Host, Command.Opcode, Command.Argument, Command.ResponseType,
        Command.BusyTimeoutMilliseconds, Command.Response)
    else if (((DataSize mod SdBlockSize) = 0) and (Command.Opcode <> MmcSendExtendedCsd)) or
            IsMultipleBlockOpcode(Command.Opcode) then
      Result := RunBlockRequest(Host, Command)
    else
      Result := SdTransferShort(Host, Command);
    if Result then
      Command.Error := MmcErrorNone
    else if (DataSize = 0) or (Command.Error = MmcErrorNoMedium) then
      Command.Error := Host^.LastError;
    ReleaseMutex(Host^.Chip^.Lock);
  end;
  if Result then
    Exit;
  { The card's presence looked at again: a removal is seen sooner. }
  if not Host^.CardInUse and (Command.Error = MmcErrorTimedOut) then
    Host^.SuppressCardDetect := True;
  RtsxCardDetect(Host);
end;

{ --- The bus ----------------------------------------------------------------- }

procedure PullControl(Chip: PRtsxUsbChip; Enable: Boolean);
var
  Table: TPullControlTable;
  Index: Integer;
begin
  Table := SdPullControl(Chip^.Package, Enable);
  BeginCommands(Chip);
  for Index := 0 to High(Table) do
    AddChipCommand(Chip, CommandWrite, Word(RegisterCardPullControl1 + Index), $FF, Table[Index]);
end;

{ sd_power_on. }
function PowerOnCard(Host: PRtsxSdHost): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  if (Host^.OcpStatus and (MsOcpNow or MsOcpEver)) <> 0 then
    Exit(False);
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardSelect, $07, SdModuleSelect);
  AddChipCommand(Chip, CommandWrite, RegisterCardShareMode, CardShareMask, CardShareSd);
  AddChipCommand(Chip, CommandWrite, RegisterCardClockEnable, SdClockEnable, SdClockEnable);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  PullControl(Chip, True);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  if not WriteChipRegister(Chip, RegisterCardPowerControl, PowerMask, PartialPowerOn) then
    Exit(False);
  SleepMilliseconds(1);
  { After an over current the card power would not come back without
    the SSC powered down a moment. }
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask, PowerOn);
  AddChipCommand(Chip, CommandWrite, RegisterFpdControl, SscPowerMask, SscPowerDown);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  SleepMilliseconds(20);
  WriteChipRegister(Chip, RegisterFpdControl, SscPowerMask, SscPowerOn);
  SleepMilliseconds(1);
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, Ldo3318PowerMask, LdoOn);
  AddChipCommand(Chip, CommandWrite, RegisterCardOutputEnable, SdOutputEnable, SdOutputEnable);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

{ sd_power_off. }
function PowerOffCard(Host: PRtsxSdHost): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardClockEnable, SdClockEnable, 0);
  AddChipCommand(Chip, CommandWrite, RegisterCardOutputEnable, SdOutputEnable, 0);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask, PowerOff);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask or Ldo3318PowerMask, PowerOff or LdoSuspend);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  PullControl(Chip, False);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

{ sd_set_power_mode. }
function SetPowerMode(Host: PRtsxSdHost; Mode: TRtsxPowerMode): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  Result := True;
  if Mode = Host^.PowerMode then
    Exit;
  case Mode of
    RtsxPowerOff:
      Result := PowerOffCard(Host);
    RtsxPowerUp:
      begin
        Result := PowerOnCard(Host);
        { At least 74 clocks to the card. }
        WriteChipRegister(Chip, RegisterSdBusStat, SdClockToggleEnable, SdClockToggleEnable);
      end;
    RtsxPowerOn:
      WriteChipRegister(Chip, RegisterSdBusStat, SdClockToggleEnable, $00);
  end;
  Host^.PowerMode := Mode;
end;

procedure SetBusWidth(Host: PRtsxSdHost; Width: TMmcBusWidth);
var
  Value: Byte;
begin
  case Width of
    MmcBusWidth4: Value := SdBusWidth4Bit;
    MmcBusWidth8: Value := SdBusWidth8Bit;
  else
    Value := SdBusWidth1Bit;
  end;
  WriteChipRegister(Host^.Chip, RegisterSdCfg1, $03, Value);
end;

{ sd_set_timing. }
procedure SetTiming(Host: PRtsxSdHost; Timing: TMmcTiming);
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  Host^.DdrMode := False;
  BeginCommands(Chip);
  case Timing of
    MmcTimingUhsSdr104, MmcTimingUhsSdr50:
      begin
        AddChipCommand(Chip, CommandWrite, RegisterSdCfg1, $0C or SdAsyncFifoReset, Sd30Mode or SdAsyncFifoReset);
        AddChipCommand(Chip, CommandWrite, RegisterCardClockSource, $FF,
          CrcVarClock0 or Sd30FixClock or SampleVarClock1);
      end;
    MmcTimingUhsDdr50:
      begin
        Host^.DdrMode := True;
        AddChipCommand(Chip, CommandWrite, RegisterSdCfg1, $0C or SdAsyncFifoReset, SdDdrMode or SdAsyncFifoReset);
        AddChipCommand(Chip, CommandWrite, RegisterCardClockSource, $FF,
          CrcVarClock0 or Sd30FixClock or SampleVarClock1);
        AddChipCommand(Chip, CommandWrite, RegisterSdPushPointControl, DdrVarTxCommandData, DdrVarTxCommandData);
        AddChipCommand(Chip, CommandWrite, RegisterSdSamplePointControl, DdrVarRxData or DdrVarRxCommand,
          DdrVarRxData or DdrVarRxCommand);
      end;
    MmcTimingMmcHighSpeed, MmcTimingSdHighSpeed:
      begin
        AddChipCommand(Chip, CommandWrite, RegisterSdCfg1, $0C, Sd20Mode);
        AddChipCommand(Chip, CommandWrite, RegisterCardClockSource, $FF,
          CrcFixClock or Sd30VarClock0 or SampleVarClock1);
        AddChipCommand(Chip, CommandWrite, RegisterSdPushPointControl, Sd20TxSelectMask, Sd20Tx14Ahead);
        AddChipCommand(Chip, CommandWrite, RegisterSdSamplePointControl, Sd20RxSelectMask, Sd20Rx14Delay);
      end;
  else
    AddChipCommand(Chip, CommandWrite, RegisterSdCfg1, $0C, Sd20Mode);
    AddChipCommand(Chip, CommandWrite, RegisterCardClockSource, $FF,
      CrcFixClock or Sd30VarClock0 or SampleVarClock1);
    AddChipCommand(Chip, CommandWrite, RegisterSdPushPointControl, $FF, 0);
    AddChipCommand(Chip, CommandWrite, RegisterSdSamplePointControl, Sd20RxSelectMask, Sd20RxPositiveEdge);
  end;
  SendCommands(Chip, ModeCommands, 100);
end;

{ sdmmc_set_ios with Power as the power mode; chip's lock held. }
function ApplyIos(Host: PRtsxSdHost; Power: TRtsxPowerMode; ClockHertz: LongWord; Width: TMmcBusWidth;
  Timing: TMmcTiming; out ActualHertz: LongWord): Boolean;
begin
  Result := SetPowerMode(Host, Power);
  SetBusWidth(Host, Width);
  SetTiming(Host, Timing);
  Host^.VpClock := False;
  Host^.DoubleClock := True;
  case Timing of
    MmcTimingUhsSdr104, MmcTimingUhsSdr50:
      begin
        Host^.SscDepth := SscDepth2M;
        Host^.VpClock := True;
        Host^.DoubleClock := False;
      end;
    MmcTimingUhsDdr50, MmcTimingUhsSdr25:
      Host^.SscDepth := SscDepth1M;
  else
    Host^.SscDepth := SscDepth512K;
  end;
  Host^.InitialMode := ClockHertz <= InitialModeHertz;
  Host^.ClockHertz := ClockHertz;
  if not SwitchChipClock(Host^.Chip, ClockHertz, Host^.SscDepth, Host^.InitialMode, Host^.DoubleClock,
    Host^.VpClock) then
    Result := False;
  if ClockHertz = 0 then
    ActualHertz := 0
  else if Host^.InitialMode then
    ActualHertz := InitialClockHertz
  else
    ActualHertz := (ClockHertz div 1000000) * 1000000;
end;

function RtsxSwitchSignalVoltage(Context: Pointer; Signal180: Boolean): Boolean; forward;

function RtsxSetIos(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
var
  Host: PRtsxSdHost;
  Lock: PMutex;
begin
  Host := PRtsxSdHost(Context);
  Lock := @Host^.Chip^.Lock;
  ActualHertz := 0;
  { As sdmmc_set_ios, also after host_removal (mmc_remove_host powers
    the card off). }
  if Wanted.PowerMode = MmcPowerModeOff then
  begin
    AcquireMutex(Lock^);
    Result := ApplyIos(Host, RtsxPowerOff, 0, MmcBusWidth1, MmcTimingLegacy, ActualHertz);
    ReleaseMutex(Lock^);
    Exit;
  end;
  if Host^.PowerMode = RtsxPowerOff then
  begin
    { mmc_power_up: MMC_POWER_UP at the clock left (none), then
      MMC_POWER_ON at the identification clock. }
    AcquireMutex(Lock^);
    Result := ApplyIos(Host, RtsxPowerUp, 0, MmcBusWidth1, MmcTimingLegacy, ActualHertz);
    ReleaseMutex(Lock^);
    { mmc_set_initial_signal_voltage: 3.3 V (its failure only warned
      of in Linux). }
    RtsxSwitchSignalVoltage(Host, False);
    SleepMilliseconds(PowerDelayMilliseconds);
    if not Result then
      Exit;
    AcquireMutex(Lock^);
    Result := ApplyIos(Host, RtsxPowerOn, Wanted.ClockHertz, Wanted.BusWidth, Wanted.Timing, ActualHertz);
    ReleaseMutex(Lock^);
    SleepMilliseconds(PowerDelayMilliseconds);
    Exit;
  end;
  AcquireMutex(Lock^);
  Result := ApplyIos(Host, RtsxPowerOn, Wanted.ClockHertz, Wanted.BusWidth, Wanted.Timing, ActualHertz);
  ReleaseMutex(Lock^);
end;

{ --- UHS-I ------------------------------------------------------------------- }

{ sdmmc_switch_voltage (1.2 V is refused). }
function RtsxSwitchSignalVoltage(Context: Pointer; Signal180: Boolean): Boolean;
var
  Host: PRtsxSdHost;
  Chip: PRtsxUsbChip;
begin
  Host := PRtsxSdHost(Context);
  Chip := Host^.Chip;
  if Host^.HostRemoval then
    Exit(False);
  AcquireMutex(Chip^.Lock);
  Result := CardIsExclusive(Chip, RtsxSdCard);
  if Result then
  begin
    { The core checks the busy lines; the forced clock stops here. }
    BeginCommands(Chip);
    if not Signal180 then
    begin
      AddChipCommand(Chip, CommandWrite, RegisterSdPadControl, SdIoUsing1V8, SdIoUsing3V3);
      AddChipCommand(Chip, CommandWrite, RegisterLdoPowerConfig, TuneSd18Mask, TuneSd18At3V3);
    end
    else
    begin
      AddChipCommand(Chip, CommandWrite, RegisterSdBusStat, SdClockToggleEnable or SdClockForceStop, SdClockForceStop);
      AddChipCommand(Chip, CommandWrite, RegisterSdPadControl, SdIoUsing1V8, SdIoUsing1V8);
      AddChipCommand(Chip, CommandWrite, RegisterLdoPowerConfig, TuneSd18Mask, TuneSd18At1V8);
    end;
    Result := SendCommands(Chip, ModeCommands, 100);
  end;
  ReleaseMutex(Chip^.Lock);
end;

{ sdmmc_card_busy: a DAT line low with the clock toggling 1 ms. }
function RtsxCardBusy(Context: Pointer): Boolean;
var
  Host: PRtsxSdHost;
  Chip: PRtsxUsbChip;
  Status: Byte;
  Read: Boolean;
  Mask: Byte;
begin
  Host := PRtsxSdHost(Context);
  Chip := Host^.Chip;
  Mask := SdDat3Status or SdDat2Status or SdDat1Status or SdDat0Status;
  Status := Mask;
  AcquireMutex(Chip^.Lock);
  Read := WriteChipRegister(Chip, RegisterSdBusStat, SdClockToggleEnable or SdClockForceStop, SdClockToggleEnable);
  if Read then
  begin
    SleepMilliseconds(1);
    Read := ReadChipRegister(Chip, RegisterSdBusStat, Status) and
      WriteChipRegister(Chip, RegisterSdBusStat, SdClockToggleEnable or SdClockForceStop, 0);
  end;
  ReleaseMutex(Chip^.Lock);
  Result := Read and ((Status and Mask) <> Mask);
end;

{ sdmmc_execute_tuning: none for DDR50; no re-tuning timer. }
function RtsxExecuteTuning(Context: Pointer; Opcode: Byte; out RetunePeriodSeconds: LongWord): Boolean;
var
  Host: PRtsxSdHost;
begin
  Host := PRtsxSdHost(Context);
  RetunePeriodSeconds := 0;
  if Host^.HostRemoval then
    Exit(False);
  AcquireMutex(Host^.Chip^.Lock);
  Result := Host^.DdrMode or SdTuneReceive(Host);
  ReleaseMutex(Host^.Chip^.Lock);
end;

function SetRtsxSdLight(Context: Pointer; Brightness: LongWord): Boolean;
var
  Host: PRtsxSdHost;
begin
  Host := PRtsxSdHost(Context);
  Result := True;
  if Host^.HostRemoval then
    Exit;
  AcquireMutex(Host^.Chip^.Lock);
  if Host^.PowerMode <> RtsxPowerOff then
  begin
    if Brightness = 0 then
      Result := TurnOffChipLed(Host^.Chip)
    else
      Result := TurnOnChipLed(Host^.Chip);
  end;
  ReleaseMutex(Host^.Chip^.Lock);
end;

procedure SetUpRtsxSdMmcHost(Host: PRtsxSdHost; Mmc: PMmcHost);
begin
  Host^.PowerMode := RtsxPowerOff;
  Host^.OcpStatus := 0;
  Host^.SuppressCardDetect := False;
  Host^.CardInUse := False;
  Mmc^.Operations.Request := @RtsxRequest;
  Mmc^.Operations.SetIos := @RtsxSetIos;
  Mmc^.Operations.CardDetect := @RtsxCardDetect;
  Mmc^.Operations.ReadOnly := @RtsxReadOnly;
  Mmc^.Operations.HardwareReset := nil;
  Mmc^.Operations.SwitchSignalVoltage := @RtsxSwitchSignalVoltage;
  Mmc^.Operations.CardBusy := @RtsxCardBusy;
  Mmc^.Operations.ExecuteTuning := @RtsxExecuteTuning;
  Mmc^.Context := Host;
  Mmc^.Capabilities := MmcCapFourBitData or MmcCapSdHighSpeed or MmcCapUhsSdr12 or MmcCapUhsSdr25 or
    MmcCapUhsSdr50 or MmcCapFullPowerCycle;
  Mmc^.MaximumCurrent330 := 400;
  Mmc^.MaximumCurrent300 := 0;
  Mmc^.MaximumCurrent180 := 800;
  Mmc^.MinimumHertz := 250000;
  Mmc^.MaximumHertz := 208000000;
  { MMC_VDD_32_33 | MMC_VDD_33_34 | MMC_VDD_165_195. }
  Mmc^.OcrAvailable := LongWord($00300000) or LongWord($00000080);
  Mmc^.MaximumRequestBytes := 524288;
end;

end.
