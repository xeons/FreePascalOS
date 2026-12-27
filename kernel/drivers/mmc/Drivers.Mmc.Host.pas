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
  An mmc host (Linux's drivers/mmc/core/host.c and core.c, include/
  linux/mmc/host.h): what the card side (Drivers.Mmc.SdCard,
  Drivers.Mmc.Block) asks of a host controller's driver, through its
  operations (mmc_host_ops):

    Request    one command, with its data if it has some (several
               blocks end with an automatic CMD12, mrq->stop); the
               response in the command, its error (cmd->error) when it
               failed
    SetIos     the bus as the core wants it (mmc_ios: power, clock,
               width, timing; clock 0 gates it), from the one set before
    CardDetect, ReadOnly   the slot's switches
    HardwareReset  the card's reset line (card_hw_reset; optional, used
               with MmcCapHardwareReset)
    SwitchSignalVoltage, CardBusy, ExecuteTuning
               start_signal_voltage_switch, card_busy, execute_tuning
               (optional): UHS-I's 1.8 V signalling, the DAT lines held
               low, and the sampling point tuning (Drivers.Mmc.Voltage,
               Drivers.Mmc.SdUhs)

  A host with a light trigger (LightTrigger, "mmc0": the light Linux
  names "mmc0::") has it on while a request runs (mmc_request's
  led_trigger_event).

  The core keeps the bus it set (Ios), the signalling level, the supply
  voltage chosen (ios.vdd) and the host's limits; its helpers are
  mmc_power_up / mmc_power_off / mmc_power_cycle, mmc_set_clock (clamped
  to the host's f_max), mmc_set_bus_width, mmc_set_timing,
  mmc_set_signal_voltage, mmc_execute_tuning and mmc_wait_for_cmd.
  Re-tuning (host.c's mmc_retune_*): once a tuning succeeded, a command
  failing with a CRC error (EILSEQ, mmc_request_done) or the host's
  re-tuning period running out (retune_timer) has the next request tune
  again first (mmc_retune at __mmc_start_request); a failed re-tune
  fails that request. Power off ends re-tuning (mmc_retune_disable).
  ClaimHost / ReleaseHost (mmc_claim_host): one user of the host at a
  time (a request, a card coming or going).
}
unit Drivers.Mmc.Host;

{$mode objfpc}

interface

{ The same source is built into libdriver for user-mode hosts (U5's
  card reader, DRIVER_LIBRARY): there Driver.MmcPlatform gives the
  claim, the clock, the sleep and the light. }
uses
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform{$else}Kernel.Mutex{$endif};

const
  { Capabilities (MMC_CAP_*, MMC_CAP2_*). }
  MmcCapFourBitData = LongWord(1) shl 0;
  { SD and MMC high speed (MMC_CAP_SD_HIGHSPEED and MMC_CAP_MMC_HIGHSPEED,
    which sdhci and rtsx_usb_sdmmc set together). }
  MmcCapSdHighSpeed = LongWord(1) shl 1;
  { The card detect switch is not wired (MMC_CAP_NONREMOVABLE here). }
  MmcCapNonRemovable = LongWord(1) shl 2;
  { 8-bit data (MMC_CAP_8_BIT_DATA): eMMC. }
  MmcCapEightBitData = LongWord(1) shl 3;
  { The card's reset line is wired (MMC_CAP_HW_RESET). }
  MmcCapHardwareReset = LongWord(1) shl 4;
  { MMC_CAP2_FULL_PWR_CYCLE: the host can cut the card's power, so the
    voltage chosen comes with a power cycle (mmc_select_voltage). }
  MmcCapFullPowerCycle = LongWord(1) shl 5;
  { MMC_CAP2_NO_MMC: the slot takes SD cards only, so no MMC is tried
    (mmc_rescan_try_freq). }
  MmcCapNoMmc = LongWord(1) shl 6;
  { MMC_CAP2_NO_WRITE_PROTECT: the slot's write-protect switch is not
    wired, so a card is never read only by it (mmc_sd_get_ro). }
  MmcCapNoWriteProtect = LongWord(1) shl 7;
  { The UHS-I bus speed modes (MMC_CAP_UHS_SDR12 .. _DDR50, the same
    bits as Linux's). }
  MmcCapUhsSdr12 = LongWord(1) shl 16;
  MmcCapUhsSdr25 = LongWord(1) shl 17;
  MmcCapUhsSdr50 = LongWord(1) shl 18;
  MmcCapUhsSdr104 = LongWord(1) shl 19;
  MmcCapUhsDdr50 = LongWord(1) shl 20;
  MmcCapUhs = MmcCapUhsSdr12 or MmcCapUhsSdr25 or MmcCapUhsSdr50 or MmcCapUhsSdr104 or MmcCapUhsDdr50;
  { Driver types besides B (MMC_CAP_DRIVER_TYPE_A, _C, _D). }
  MmcCapDriverTypeA = LongWord(1) shl 23;
  MmcCapDriverTypeC = LongWord(1) shl 24;
  MmcCapDriverTypeD = LongWord(1) shl 25;

  MmcIdentificationHertz = 400000;
  MmcDefaultSpeedHertz = 25000000;
  MmcHighSpeedHertz = 50000000;
  { MMC_HIGH_26_MAX_DTR, MMC_HIGH_52_MAX_DTR. }
  MmcHigh26Hertz = 26000000;
  MmcHigh52Hertz = 52000000;

  { The OCR's voltage windows (MMC_VDD_*). }
  MmcVdd165To195 = LongWord($00000080);
  MmcVdd29To30 = LongWord($00020000);
  MmcVdd30To31 = LongWord($00040000);
  MmcVdd32To33 = LongWord($00100000);
  MmcVdd33To34 = LongWord($00200000);

  { The tuning commands (MMC_SEND_TUNING_BLOCK, _HS200). }
  MmcSendTuningBlock = 19;
  MmcSendTuningBlockHs200 = 21;

type
  { The response formats (MMC_RSP_*): R1 and R6 and R7 alike, R1b with
    busy, R2 136 bits, R3 without CRC and index. }
  TMmcResponseType = (MmcResponseNone, MmcResponseR1, MmcResponseR1b, MmcResponseR2, MmcResponseR3,
    MmcResponseR6, MmcResponseR7, MmcResponseR4, MmcResponseR5);

  { Why a command failed (cmd->error): ETIMEDOUT, EILSEQ (a CRC or
    response bit error), EIO, ENOMEDIUM, EINVAL. }
  TMmcError = (MmcErrorNone, MmcErrorTimedOut, MmcErrorIllegalSequence, MmcErrorIo, MmcErrorNoMedium,
    MmcErrorInvalid);

  PMmcData = ^TMmcData;
  TMmcData = record
    IsRead: Boolean;
    BlockSize: LongWord;
    BlockCount: LongWord;
    Buffer: PByte;
    { No CMD12 after several blocks (mrq->stop NULL): SDIO's CMD53. }
    NoStop: Boolean;
  end;

  PMmcCommand = ^TMmcCommand;
  TMmcCommand = record
    Opcode: Byte;
    Argument: LongWord;
    ResponseType: TMmcResponseType;
    { R2: bits 127..8 shifted down by 8 in four words (the CRC
      dropped); else word 0. }
    Response: array[0..3] of LongWord;
    { nil: no data. }
    Data: PMmcData;
    { R1b's busy wait (busy_timeout; 0: the host's default). }
    BusyTimeoutMilliseconds: LongWord;
    { Set by the host when it fails the command (MmcErrorIo if it did
      not say). }
    Error: TMmcError;
  end;

  TMmcPowerMode = (MmcPowerModeOff, MmcPowerModeOn);
  TMmcBusWidth = (MmcBusWidth1, MmcBusWidth4, MmcBusWidth8);
  TMmcTiming = (MmcTimingLegacy, MmcTimingSdHighSpeed, MmcTimingMmcHighSpeed, MmcTimingUhsSdr12,
    MmcTimingUhsSdr25, MmcTimingUhsSdr50, MmcTimingUhsSdr104, MmcTimingUhsDdr50);

  TMmcIos = record
    PowerMode: TMmcPowerMode;
    { The supply voltage, as the OCR bit of its window (ios.vdd: fls(ocr)
      - 1 of mmc_power_up's OCR; 0 when off). }
    Vdd: Integer;
    ClockHertz: LongWord;
    BusWidth: TMmcBusWidth;
    Timing: TMmcTiming;
  end;

  { mmc_pwrseq's steps (pre_power_on, post_power_on, power_off). }
  TMmcPowerSequenceStep = (MmcPowerSequencePrePowerOn, MmcPowerSequencePostPowerOn, MmcPowerSequencePowerOff);

  TMmcHostOperations = record
    Request: function(Context: Pointer; var Command: TMmcCommand): Boolean;
    { False if the bus could not be set so (a clock that did not
      settle, power that did not come up). Actual: the clock it runs. }
    SetIos: function(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
    CardDetect: function(Context: Pointer): Boolean;
    ReadOnly: function(Context: Pointer): Boolean;
    HardwareReset: procedure(Context: Pointer);
    { To 1.8 V signalling (Signal180) or back to 3.3 V. }
    SwitchSignalVoltage: function(Context: Pointer; Signal180: Boolean): Boolean;
    { A DAT line is held low. }
    CardBusy: function(Context: Pointer): Boolean;
    { The tuning for the timing set (Opcode CMD19 or CMD21); the host's
      re-tuning period in seconds (retune_period, 0 none). }
    ExecuteTuning: function(Context: Pointer; Opcode: Byte; out RetunePeriodSeconds: LongWord): Boolean;
  end;

  PMmcHost = ^TMmcHost;
  TMmcHost = record
    Operations: TMmcHostOperations;
    Context: Pointer;
    Capabilities: LongWord;
    MaximumHertz: LongWord;
    { The slowest clock it makes (f_min). }
    MinimumHertz: LongWord;
    { The OCR's voltage windows the host powers cards at (ocr_avail):
      MMC_VDD_32_33 | MMC_VDD_33_34 for 3.3 V, MMC_VDD_29_30 |
      MMC_VDD_30_31 for 3.0 V, MMC_VDD_165_195 for 1.8 V (an eMMC
      host's). mmc_power_up powers at the highest. }
    OcrAvailable: LongWord;
    { The most current it gives at each supply voltage, in mA
      (max_current_330, _300, _180). }
    MaximumCurrent330: LongWord;
    MaximumCurrent300: LongWord;
    MaximumCurrent180: LongWord;
    { The most one request moves (max_req_size). }
    MaximumRequestBytes: LongWord;
    { The bus as set, and the clock it runs at. }
    Ios: TMmcIos;
    ActualHertz: LongWord;
    { The supply voltage's OCR bit (ios.vdd), the signalling at 1.8 V
      (ios.signal_voltage), the identification clock of the last power
      up (f_init). }
    Vdd: Integer;
    Signal180: Boolean;
    InitialHertz: LongWord;
    { Re-tuning (can_retune, need_retune, doing_retune, retune_period
      and its timer). }
    CanRetune: Boolean;
    NeedRetune: Boolean;
    DoingRetune: Boolean;
    TuningOpcode: Byte;
    RetunePeriodSeconds: LongWord;
    RetuneDeadline: QWord;
    Claim: TMutex;
    { The light trigger requests drive ("" none). }
    LightTrigger: array[0..15] of Char;
    { The largest block (max_blk_size) and the most blocks (max_blk_count)
      one request moves; 0: 512 and 65535. }
    MaximumBlockBytes: LongWord;
    MaximumBlockCount: LongWord;
    { SDIO (host->ops->enable_sdio_irq, nil: the core polls): the card's
      interrupt passed on (Enable) or held; the host calls
      SdioInterruptSignal(SdioInterruptContext) at dispatch level when it
      came (sdio_signal_irq), the interrupt held until enabled again
      (ack_sdio_irq). InitializeMmcHost sets these nil. }
    EnableSdioInterrupt: procedure(Context: Pointer; Enable: Boolean);
    SdioInterruptSignal: procedure(Context: Pointer);
    SdioInterruptContext: Pointer;
    { The slot's power sequence (host->pwrseq: mmc-pwrseq-simple's reset
      lines and clock), nil for none. }
    PowerSequence: procedure(Context: Pointer; Step: TMmcPowerSequenceStep);
    PowerSequenceContext: Pointer;
  end;

{ The host's driver fills Operations, Context and the limits first. }
procedure InitializeMmcHost(Host: PMmcHost);
procedure ClaimMmcHost(Host: PMmcHost);
procedure ReleaseMmcHost(Host: PMmcHost);

{ mmc_power_up with f_init InitialHertz (the identification clock) and
  the host's voltages. }
function MmcPowerUp(Host: PMmcHost; InitialHertz: LongWord): Boolean;
procedure MmcPowerOff(Host: PMmcHost);
{ mmc_power_cycle: off, 1 ms, up again at the last f_init with Ocr's
  supply voltage. }
function MmcPowerCycle(Host: PMmcHost; Ocr: LongWord): Boolean;
{ mmc_hw_reset_for_init: the card's reset line pulsed, where the host
  has one (MmcCapHardwareReset). }
procedure MmcHardwareResetForInit(Host: PMmcHost);
function MmcSetClock(Host: PMmcHost; Hertz: LongWord): Boolean;
function MmcSetBusWidth(Host: PMmcHost; Width: TMmcBusWidth): Boolean;
function MmcSetTiming(Host: PMmcHost; Timing: TMmcTiming): Boolean;
{ mmc_set_signal_voltage: True if switched (or the host has no switch). }
function MmcSetSignalVoltage(Host: PMmcHost; Signal180: Boolean): Boolean;
{ mmc_execute_tuning (Opcode CMD19 for SD): re-tuning enabled after it
  succeeded. True also for a host without tuning. }
function MmcExecuteTuning(Host: PMmcHost; Opcode: Byte): Boolean;
{ mmc_select_voltage: the card's OCR cut to the host's windows (two
  bits), with a power cycle for MmcCapFullPowerCycle; 0 if none fits. }
function MmcSelectVoltage(Host: PMmcHost; Ocr: LongWord): LongWord;
{ mmc_host_can_uhs. }
function MmcHostCanUhs(Host: PMmcHost): Boolean;
{ sd_get_host_max_current: the host's current at its supply voltage. }
function MmcHostMaximumCurrent(Host: PMmcHost): LongWord;

{ A command without data; its response in Command. }
function MmcWaitForCommand(Host: PMmcHost; Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  out Command: TMmcCommand): Boolean;
{ A command with BlockCount blocks of BlockSize bytes to or from
  Buffer (at most MaximumRequestBytes). }
function MmcWaitForData(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte): Boolean;
{ The same, with the command (its error) given back. }
function MmcWaitForDataCommand(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte; out Command: TMmcCommand): Boolean;

{ mmc_wait_for_req: a command as the caller built it (its Data, if any,
  the caller's); its error in Command. }
function MmcRunRequest(Host: PMmcHost; var Command: TMmcCommand): Boolean;

function MmcCardIsPresent(Host: PMmcHost): Boolean;
function MmcCardIsReadOnly(Host: PMmcHost): Boolean;

{ fls(Value) - 1: the highest bit set (-1 for 0). }
function HighestBit(Value: LongWord): Integer;

implementation

uses
  Runtime.Memory{$ifndef DRIVER_LIBRARY},
  Kernel.Clock,
  Kernel.Scheduler,
  Io.Lights{$endif};

procedure InitializeMmcHost(Host: PMmcHost);
begin
  InitializeMutex(Host^.Claim);
  ZeroMemory(@Host^.Ios, SizeOf(Host^.Ios));
  Host^.ActualHertz := 0;
  Host^.Vdd := 0;
  Host^.Signal180 := False;
  Host^.CanRetune := False;
  Host^.NeedRetune := False;
  Host^.DoingRetune := False;
  Host^.EnableSdioInterrupt := nil;
  Host^.SdioInterruptSignal := nil;
  Host^.SdioInterruptContext := nil;
  Host^.PowerSequence := nil;
  Host^.PowerSequenceContext := nil;
end;

procedure RunPowerSequence(Host: PMmcHost; Step: TMmcPowerSequenceStep);
begin
  if Assigned(Host^.PowerSequence) then
    Host^.PowerSequence(Host^.PowerSequenceContext, Step);
end;

procedure ClaimMmcHost(Host: PMmcHost);
begin
  AcquireMutex(Host^.Claim);
end;

procedure ReleaseMmcHost(Host: PMmcHost);
begin
  ReleaseMutex(Host^.Claim);
end;

function HighestBit(Value: LongWord): Integer;
begin
  Result := -1;
  while Value <> 0 do
  begin
    Inc(Result);
    Value := Value shr 1;
  end;
end;

function LowestBit(Value: LongWord): Integer;
begin
  if Value = 0 then
    Exit(-1);
  Result := 0;
  while (Value and 1) = 0 do
  begin
    Inc(Result);
    Value := Value shr 1;
  end;
end;

{ mmc_set_ios: the bus becomes Wanted where the host could set it. }
function SetIos(Host: PMmcHost; constref Wanted: TMmcIos): Boolean;
var
  Actual: LongWord;
begin
  Actual := Host^.ActualHertz;
  Result := Host^.Operations.SetIos(Host^.Context, Host^.Ios, Wanted, Actual);
  if Result then
  begin
    Host^.Ios := Wanted;
    Host^.ActualHertz := Actual;
  end;
end;

{ mmc_retune_disable, mmc_retune_clear. }
procedure DisableRetune(Host: PMmcHost);
begin
  Host^.CanRetune := False;
  Host^.NeedRetune := False;
  Host^.RetuneDeadline := 0;
end;

function PowerUpWithOcr(Host: PMmcHost; Ocr: LongWord; InitialHertz: LongWord): Boolean;
var
  Wanted: TMmcIos;
begin
  { mmc_power_up: one bit, legacy timing, 3.3 V signalling (the host's
    power up sets it: mmc_set_initial_signal_voltage), the
    identification clock. }
  Host^.Vdd := HighestBit(Ocr);
  Host^.InitialHertz := InitialHertz;
  Host^.Signal180 := False;
  DisableRetune(Host);
  RunPowerSequence(Host, MmcPowerSequencePrePowerOn);
  Wanted.PowerMode := MmcPowerModeOn;
  Wanted.Vdd := Host^.Vdd;
  Wanted.ClockHertz := InitialHertz;
  Wanted.BusWidth := MmcBusWidth1;
  Wanted.Timing := MmcTimingLegacy;
  Result := SetIos(Host, Wanted);
  RunPowerSequence(Host, MmcPowerSequencePostPowerOn);
end;

function MmcPowerUp(Host: PMmcHost; InitialHertz: LongWord): Boolean;
begin
  Result := PowerUpWithOcr(Host, Host^.OcrAvailable, InitialHertz);
end;

procedure MmcPowerOff(Host: PMmcHost);
var
  Wanted: TMmcIos;
begin
  DisableRetune(Host);
  RunPowerSequence(Host, MmcPowerSequencePowerOff);
  Host^.Vdd := 0;
  Host^.Signal180 := False;
  Wanted.PowerMode := MmcPowerModeOff;
  Wanted.Vdd := 0;
  Wanted.ClockHertz := 0;
  Wanted.BusWidth := MmcBusWidth1;
  Wanted.Timing := MmcTimingLegacy;
  SetIos(Host, Wanted);
  { A short wait before the card can be powered again. }
  SleepMilliseconds(1);
end;

function MmcPowerCycle(Host: PMmcHost; Ocr: LongWord): Boolean;
begin
  MmcPowerOff(Host);
  { At least 1 ms, as the SD specification has it. }
  SleepMilliseconds(1);
  Result := PowerUpWithOcr(Host, Ocr, Host^.InitialHertz);
end;

procedure MmcHardwareResetForInit(Host: PMmcHost);
begin
  if ((Host^.Capabilities and MmcCapHardwareReset) <> 0) and Assigned(Host^.Operations.HardwareReset) then
    Host^.Operations.HardwareReset(Host^.Context);
end;

function MmcSetClock(Host: PMmcHost; Hertz: LongWord): Boolean;
var
  Wanted: TMmcIos;
begin
  if (Host^.MaximumHertz <> 0) and (Hertz > Host^.MaximumHertz) then
    Hertz := Host^.MaximumHertz;
  Wanted := Host^.Ios;
  Wanted.ClockHertz := Hertz;
  Result := SetIos(Host, Wanted);
end;

function MmcSetBusWidth(Host: PMmcHost; Width: TMmcBusWidth): Boolean;
var
  Wanted: TMmcIos;
begin
  Wanted := Host^.Ios;
  Wanted.BusWidth := Width;
  Result := SetIos(Host, Wanted);
end;

function MmcSetTiming(Host: PMmcHost; Timing: TMmcTiming): Boolean;
var
  Wanted: TMmcIos;
begin
  Wanted := Host^.Ios;
  Wanted.Timing := Timing;
  Result := SetIos(Host, Wanted);
end;

function MmcSetSignalVoltage(Host: PMmcHost; Signal180: Boolean): Boolean;
begin
  Result := True;
  if Assigned(Host^.Operations.SwitchSignalVoltage) then
    Result := Host^.Operations.SwitchSignalVoltage(Host^.Context, Signal180);
  if Result then
    Host^.Signal180 := Signal180;
end;

function MmcExecuteTuning(Host: PMmcHost; Opcode: Byte): Boolean;
var
  Period: LongWord;
begin
  if not Assigned(Host^.Operations.ExecuteTuning) then
    Exit(True);
  Period := 0;
  Result := Host^.Operations.ExecuteTuning(Host^.Context, Opcode, Period);
  if not Result then
    Exit;
  { mmc_retune_clear, mmc_retune_enable (the timer at retune_period). }
  Host^.TuningOpcode := Opcode;
  Host^.RetunePeriodSeconds := Period;
  Host^.NeedRetune := False;
  Host^.CanRetune := True;
  if Period <> 0 then
    Host^.RetuneDeadline := UptimeMilliseconds + QWord(Period) * 1000
  else
    Host^.RetuneDeadline := 0;
end;

function MmcSelectVoltage(Host: PMmcHost; Ocr: LongWord): LongWord;
var
  Bit: Integer;
begin
  { Voltages below the defined range are not believed. }
  Ocr := Ocr and not LongWord($7F);
  Ocr := Ocr and Host^.OcrAvailable;
  if Ocr = 0 then
    Exit(0);
  if (Host^.Capabilities and MmcCapFullPowerCycle) <> 0 then
  begin
    Bit := LowestBit(Ocr);
    Ocr := Ocr and (LongWord(3) shl Bit);
    MmcPowerCycle(Host, Ocr);
  end
  else
  begin
    { The highest bit and the one below it (3 << (bit - 1)). }
    Bit := HighestBit(Ocr);
    if Bit > 0 then
      Ocr := Ocr and (LongWord(3) shl (Bit - 1));
  end;
  Result := Ocr;
end;

function MmcHostCanUhs(Host: PMmcHost): Boolean;
begin
  Result := (Host^.Capabilities and MmcCapUhs) <> 0;
end;

function MmcHostMaximumCurrent(Host: PMmcHost): LongWord;
var
  Voltage: LongWord;
begin
  if (Host^.Vdd < 0) or (Host^.Vdd > 31) then
    Exit(0);
  Voltage := LongWord(1) shl Host^.Vdd;
  if Voltage = MmcVdd165To195 then
    Result := Host^.MaximumCurrent180
  else if (Voltage = MmcVdd29To30) or (Voltage = MmcVdd30To31) then
    Result := Host^.MaximumCurrent300
  else if (Voltage = MmcVdd32To33) or (Voltage = MmcVdd33To34) then
    Result := Host^.MaximumCurrent330
  else
    Result := 0;
end;

function IsTuningOpcode(Opcode: Byte): Boolean;
begin
  Result := (Opcode = MmcSendTuningBlock) or (Opcode = MmcSendTuningBlockHs200);
end;

{ mmc_retune before a request: True to go on. }
function RetuneIfNeeded(Host: PMmcHost; var Command: TMmcCommand): Boolean;
begin
  Result := True;
  if not Host^.CanRetune or Host^.DoingRetune or IsTuningOpcode(Command.Opcode) then
    Exit;
  { The re-tuning timer (mmc_retune_timer: mmc_retune_needed). }
  if (Host^.RetuneDeadline <> 0) and (UptimeMilliseconds >= Host^.RetuneDeadline) then
  begin
    Host^.RetuneDeadline := 0;
    Host^.NeedRetune := True;
  end;
  if not Host^.NeedRetune then
    Exit;
  Host^.NeedRetune := False;
  Host^.DoingRetune := True;
  Result := MmcExecuteTuning(Host, Host^.TuningOpcode);
  Host^.DoingRetune := False;
  if not Result then
    Command.Error := MmcErrorIo;
end;

{ mmc_start_request and mmc_request_done (the light trigger, re-tuning
  on a CRC error) around the host's request. }
function RunRequest(Host: PMmcHost; var Command: TMmcCommand): Boolean;
begin
  Command.Error := MmcErrorNone;
  if not RetuneIfNeeded(Host, Command) then
    Exit(False);
  if Host^.LightTrigger[0] <> #0 then
    SetLightTriggerState(@Host^.LightTrigger[0], True);
  Result := Host^.Operations.Request(Host^.Context, Command);
  if Host^.LightTrigger[0] <> #0 then
    SetLightTriggerState(@Host^.LightTrigger[0], False);
  if Result then
    Command.Error := MmcErrorNone
  else if Command.Error = MmcErrorNone then
    Command.Error := MmcErrorIo;
  if (Command.Error = MmcErrorIllegalSequence) and not IsTuningOpcode(Command.Opcode) and Host^.CanRetune then
    Host^.NeedRetune := True;
end;

function MmcWaitForCommand(Host: PMmcHost; Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  out Command: TMmcCommand): Boolean;
begin
  ZeroMemory(@Command, SizeOf(Command));
  Command.Opcode := Opcode;
  Command.Argument := Argument;
  Command.ResponseType := ResponseType;
  Result := RunRequest(Host, Command);
end;

function MmcWaitForDataCommand(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte; out Command: TMmcCommand): Boolean;
var
  Data: TMmcData;
begin
  ZeroMemory(@Command, SizeOf(Command));
  Command.Opcode := Opcode;
  if QWord(BlockCount) * BlockSize > Host^.MaximumRequestBytes then
  begin
    Command.Error := MmcErrorInvalid;
    Exit(False);
  end;
  Data.IsRead := IsRead;
  Data.BlockSize := BlockSize;
  Data.BlockCount := BlockCount;
  Data.Buffer := Buffer;
  Data.NoStop := False;
  Command.Argument := Argument;
  Command.ResponseType := MmcResponseR1;
  Command.Data := @Data;
  Result := RunRequest(Host, Command);
  Command.Data := nil;
end;

function MmcWaitForData(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte): Boolean;
var
  Command: TMmcCommand;
begin
  Result := MmcWaitForDataCommand(Host, Opcode, Argument, IsRead, BlockCount, BlockSize, Buffer, Command);
end;

function MmcRunRequest(Host: PMmcHost; var Command: TMmcCommand): Boolean;
begin
  if (Command.Data <> nil) and (QWord(Command.Data^.BlockCount) * Command.Data^.BlockSize > Host^.MaximumRequestBytes) then
  begin
    Command.Error := MmcErrorInvalid;
    Exit(False);
  end;
  Result := RunRequest(Host, Command);
end;

function MmcCardIsPresent(Host: PMmcHost): Boolean;
begin
  if (Host^.Capabilities and MmcCapNonRemovable) <> 0 then
    Exit(True);
  Result := Host^.Operations.CardDetect(Host^.Context);
end;

function MmcCardIsReadOnly(Host: PMmcHost): Boolean;
begin
  if (Host^.Capabilities and MmcCapNoWriteProtect) <> 0 then
    Exit(False);
  Result := Assigned(Host^.Operations.ReadOnly) and Host^.Operations.ReadOnly(Host^.Context);
end;

end.
