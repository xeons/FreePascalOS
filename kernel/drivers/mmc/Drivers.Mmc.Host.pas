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
               response in the command
    SetIos     the bus as the core wants it (mmc_ios: power, clock,
               width, timing), from the one set before
    CardDetect, ReadOnly   the slot's switches
    HardwareReset  the card's reset line (card_hw_reset; optional, used
               with MmcCapHardwareReset)
    SwitchSignalVoltage, CardBusy, ExecuteTuning
               start_signal_voltage_switch, card_busy, execute_tuning
               (optional; for UHS-I, which the core does not use yet:
               a host that has them, Drivers.RtsxUsb.SdHost, offers
               them)

  A host with a light trigger (LightTrigger, "mmc0": the light Linux
  names "mmc0::") has it on while a request runs (mmc_request's
  led_trigger_event).

  The core keeps the bus it set (Ios) and the host's limits; its
  helpers are mmc_power_up / mmc_power_off, mmc_set_clock (clamped to
  the host's f_max), mmc_set_bus_width, mmc_set_timing and
  mmc_wait_for_cmd. ClaimHost / ReleaseHost (mmc_claim_host): one user
  of the host at a time (a request, a card coming or going).
}
unit Drivers.Mmc.Host;

{$mode objfpc}

interface

uses
  Kernel.Mutex;

const
  { Capabilities (MMC_CAP_*). }
  MmcCapFourBitData = LongWord(1) shl 0;
  { SD and MMC high speed (MMC_CAP_SD_HIGHSPEED and MMC_CAP_MMC_HIGHSPEED,
    which sdhci sets together). }
  MmcCapSdHighSpeed = LongWord(1) shl 1;
  { The card detect switch is not wired (MMC_CAP_NONREMOVABLE here). }
  MmcCapNonRemovable = LongWord(1) shl 2;
  { 8-bit data (MMC_CAP_8_BIT_DATA): eMMC. }
  MmcCapEightBitData = LongWord(1) shl 3;
  { The card's reset line is wired (MMC_CAP_HW_RESET). }
  MmcCapHardwareReset = LongWord(1) shl 4;

  MmcIdentificationHertz = 400000;
  MmcDefaultSpeedHertz = 25000000;
  MmcHighSpeedHertz = 50000000;
  { MMC_HIGH_26_MAX_DTR, MMC_HIGH_52_MAX_DTR. }
  MmcHigh26Hertz = 26000000;
  MmcHigh52Hertz = 52000000;

type
  { The response formats (MMC_RSP_*): R1 and R6 and R7 alike, R1b with
    busy, R2 136 bits, R3 without CRC and index. }
  TMmcResponseType = (MmcResponseNone, MmcResponseR1, MmcResponseR1b, MmcResponseR2, MmcResponseR3,
    MmcResponseR6, MmcResponseR7);

  PMmcData = ^TMmcData;
  TMmcData = record
    IsRead: Boolean;
    BlockSize: LongWord;
    BlockCount: LongWord;
    Buffer: PByte;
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
  end;

  TMmcPowerMode = (MmcPowerModeOff, MmcPowerModeOn);
  TMmcBusWidth = (MmcBusWidth1, MmcBusWidth4, MmcBusWidth8);
  { The UHS-I timings are not set by the core yet (it stays at 3.3 V). }
  TMmcTiming = (MmcTimingLegacy, MmcTimingSdHighSpeed, MmcTimingMmcHighSpeed, MmcTimingUhsSdr12,
    MmcTimingUhsSdr25, MmcTimingUhsSdr50, MmcTimingUhsSdr104, MmcTimingUhsDdr50);

  TMmcIos = record
    PowerMode: TMmcPowerMode;
    ClockHertz: LongWord;
    BusWidth: TMmcBusWidth;
    Timing: TMmcTiming;
  end;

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
    ExecuteTuning: function(Context: Pointer; Opcode: Byte): Boolean;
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
      MMC_VDD_32_33 | MMC_VDD_33_34 for 3.3 V. }
    OcrAvailable: LongWord;
    { The most one request moves (max_req_size). }
    MaximumRequestBytes: LongWord;
    { The bus as set, and the clock it runs at. }
    Ios: TMmcIos;
    ActualHertz: LongWord;
    Claim: TMutex;
    { The light trigger requests drive ("" none). }
    LightTrigger: array[0..15] of Char;
  end;

{ The host's driver fills Operations, Context and the limits first. }
procedure InitializeMmcHost(Host: PMmcHost);
procedure ClaimMmcHost(Host: PMmcHost);
procedure ReleaseMmcHost(Host: PMmcHost);

{ mmc_power_up with f_init InitialHertz (the identification clock). }
function MmcPowerUp(Host: PMmcHost; InitialHertz: LongWord): Boolean;
procedure MmcPowerOff(Host: PMmcHost);
{ mmc_hw_reset_for_init: the card's reset line pulsed, where the host
  has one (MmcCapHardwareReset). }
procedure MmcHardwareResetForInit(Host: PMmcHost);
function MmcSetClock(Host: PMmcHost; Hertz: LongWord): Boolean;
function MmcSetBusWidth(Host: PMmcHost; Width: TMmcBusWidth): Boolean;
function MmcSetTiming(Host: PMmcHost; Timing: TMmcTiming): Boolean;

{ A command without data; its response in Command. }
function MmcWaitForCommand(Host: PMmcHost; Opcode: Byte; Argument: LongWord; ResponseType: TMmcResponseType;
  out Command: TMmcCommand): Boolean;
{ A command with BlockCount blocks of BlockSize bytes to or from
  Buffer (at most MaximumRequestBytes). }
function MmcWaitForData(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte): Boolean;

function MmcCardIsPresent(Host: PMmcHost): Boolean;
function MmcCardIsReadOnly(Host: PMmcHost): Boolean;

implementation

uses
  Runtime.Memory,
  Io.Lights;

procedure InitializeMmcHost(Host: PMmcHost);
begin
  InitializeMutex(Host^.Claim);
  ZeroMemory(@Host^.Ios, SizeOf(Host^.Ios));
  Host^.ActualHertz := 0;
end;

procedure ClaimMmcHost(Host: PMmcHost);
begin
  AcquireMutex(Host^.Claim);
end;

procedure ReleaseMmcHost(Host: PMmcHost);
begin
  ReleaseMutex(Host^.Claim);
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

function MmcPowerUp(Host: PMmcHost; InitialHertz: LongWord): Boolean;
var
  Wanted: TMmcIos;
begin
  { mmc_power_up: one bit, legacy timing, the identification clock. }
  Wanted.PowerMode := MmcPowerModeOn;
  Wanted.ClockHertz := InitialHertz;
  Wanted.BusWidth := MmcBusWidth1;
  Wanted.Timing := MmcTimingLegacy;
  Result := SetIos(Host, Wanted);
end;

procedure MmcPowerOff(Host: PMmcHost);
var
  Wanted: TMmcIos;
begin
  Wanted.PowerMode := MmcPowerModeOff;
  Wanted.ClockHertz := 0;
  Wanted.BusWidth := MmcBusWidth1;
  Wanted.Timing := MmcTimingLegacy;
  SetIos(Host, Wanted);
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

{ mmc_start_request and mmc_request_done's light trigger around the
  host's request. }
function RunRequest(Host: PMmcHost; var Command: TMmcCommand): Boolean;
begin
  if Host^.LightTrigger[0] <> #0 then
    SetLightTriggerState(@Host^.LightTrigger[0], True);
  Result := Host^.Operations.Request(Host^.Context, Command);
  if Host^.LightTrigger[0] <> #0 then
    SetLightTriggerState(@Host^.LightTrigger[0], False);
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

function MmcWaitForData(Host: PMmcHost; Opcode: Byte; Argument: LongWord; IsRead: Boolean;
  BlockCount, BlockSize: LongWord; Buffer: PByte): Boolean;
var
  Command: TMmcCommand;
  Data: TMmcData;
begin
  if QWord(BlockCount) * BlockSize > Host^.MaximumRequestBytes then
    Exit(False);
  ZeroMemory(@Command, SizeOf(Command));
  Data.IsRead := IsRead;
  Data.BlockSize := BlockSize;
  Data.BlockCount := BlockCount;
  Data.Buffer := Buffer;
  Command.Opcode := Opcode;
  Command.Argument := Argument;
  Command.ResponseType := MmcResponseR1;
  Command.Data := @Data;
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
  Result := Assigned(Host^.Operations.ReadOnly) and Host^.Operations.ReadOnly(Host^.Context);
end;

end.
