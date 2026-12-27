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
  An SDHCI slot as an mmc host (Linux's sdhci.c's sdhci_ops): the mmc
  core's requests become the slot's commands (the response type as
  SDHCI's response and check bits), its bus settings the slot's power,
  clock, width and timing (sdhci_set_ios), the card detect and write
  protect switches its present state. The host's capabilities: 4-bit
  data, SD and MMC high speed where the controller says it has it (or
  clocks at 50 MHz without its bit, QuirkNoHighSpeedBit), non-removable
  without card detect; f_max the base clock, f_min the base clock over
  the largest divider (2046 from version 3.00, else 256), ocr_avail the
  bus power's voltage window, the largest request the bounce buffer.
  The slot's driver adds what its kind of slot has (8-bit data, the
  reset line, non-removable: an Intel eMMC, Drivers.Sdhci.PciSlots).
  UHS-I (capabilities, signal voltage, card busy, timings, tuning) is
  Drivers.Sdhci.Uhs's. A failed command's error as sdhci_cmd_irq and
  sdhci_data_irq give it: a timeout ETIMEDOUT, a CRC, end bit or index
  error EILSEQ, the rest EIO.
}
unit Drivers.Sdhci.MmcOperations;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Sdhci.Host;

{ After InitializeHost: Mmc's operations and limits for the slot
  (InitializeMmcHost is the caller's). }
procedure SetUpSdhciMmcHost(Sdhci: PSdhciHost; Mmc: PMmcHost);
type
  TSdhciSdioSignal = procedure(Context: Pointer);
{ An SDIO slot, its interrupt connected (or polled): the card's interrupt
  goes to Signal(SignalContext) at dispatch level (sdio_signal_irq). }
procedure SetUpSdhciSdio(Sdhci: PSdhciHost; Mmc: PMmcHost; Signal: TSdhciSdioSignal; SignalContext: Pointer);

implementation

uses
  Drivers.Sdhci.Registers,
  Drivers.Sdhci.CardPower,
  Drivers.Sdhci.Commands,
  Drivers.Sdhci.Uhs,
  Drivers.Sdhci.IntelDsm;

function BusLines(Width: TMmcBusWidth): Integer;
begin
  case Width of
    MmcBusWidth8: Result := 8;
    MmcBusWidth4: Result := 4;
  else
    Result := 1;
  end;
end;

function ResponseFlags(ResponseType: TMmcResponseType): Word;
begin
  case ResponseType of
    MmcResponseR1, MmcResponseR5, MmcResponseR6, MmcResponseR7:
      Result := CommandResponse48 or CommandCrcCheck or CommandIndexCheck;
    MmcResponseR1b:
      Result := CommandResponse48Busy or CommandCrcCheck or CommandIndexCheck;
    MmcResponseR2:
      Result := CommandResponse136 or CommandCrcCheck;
    MmcResponseR3, MmcResponseR4:
      Result := CommandResponse48;
  else
    Result := CommandResponseNone;
  end;
end;

function ErrorOfStatus(Status: LongWord): TMmcError;
begin
  if (Status and (ErrorCommandTimeout or ErrorDataTimeout)) <> 0 then
    Result := MmcErrorTimedOut
  else if (Status and (ErrorCommandCrc or ErrorCommandEndBit or ErrorCommandIndex or ErrorDataCrc or
          ErrorDataEndBit)) <> 0 then
    Result := MmcErrorIllegalSequence
  else
    Result := MmcErrorIo;
end;

function SdhciRequest(Context: Pointer; var Command: TMmcCommand): Boolean;
var
  Host: PSdhciHost;
  Index: Integer;
begin
  Host := PSdhciHost(Context);
  if Command.Data <> nil then
    Result := RunDataCommand(Host, Command.Opcode, Command.Argument, Command.Data^.IsRead, Command.Data^.BlockCount,
      Command.Data^.BlockSize, Command.Data^.Buffer, not Command.Data^.NoStop)
  else
    Result := RunCommand(Host, Command.Opcode, Command.Argument, ResponseFlags(Command.ResponseType));
  for Index := 0 to 3 do
    Command.Response[Index] := Host^.Response[Index];
  if not Result then
    Command.Error := ErrorOfStatus(Host^.LastError);
end;

function SdhciSetIos(Context: Pointer; constref Previous, Wanted: TMmcIos; out ActualHertz: LongWord): Boolean;
var
  Host: PSdhciHost;
begin
  Host := PSdhciHost(Context);
  Result := True;
  if Wanted.PowerMode = MmcPowerModeOff then
  begin
    PowerDownCard(Host);
    ActualHertz := 0;
    Exit;
  end;
  if Previous.PowerMode = MmcPowerModeOff then
  begin
    { Bus power at ios.vdd, 3.3 V signalling, one bit, legacy timing,
      the identification clock. }
    Result := PowerUpCard(Host, Wanted.Vdd);
    Host^.Timing := Ord(MmcTimingLegacy);
    { mmc_set_initial_signal_voltage: Intel's _DSM hears of 3.3 V. }
    NotifyIntelSignalVoltage(Host, False);
    if Result and (Wanted.ClockHertz <> MmcIdentificationHertz) then
      Result := SetCardClock(Host, Wanted.ClockHertz);
    if Result and (Wanted.BusWidth <> MmcBusWidth1) then
      SetBusWidth(Host, BusLines(Wanted.BusWidth));
    if Result and (Wanted.Timing <> MmcTimingLegacy) then
      SetSdhciTiming(Host, Wanted.Timing);
    ActualHertz := Host^.ClockHertz;
    Exit;
  end;
  { sdhci_set_power: a new supply voltage while powered. }
  if (Wanted.Vdd <> Previous.Vdd) and (BusPowerOfVdd(Wanted.Vdd) <> 0) then
    SetBusPower(Host, Wanted.Vdd);
  if Wanted.BusWidth <> Previous.BusWidth then
    SetBusWidth(Host, BusLines(Wanted.BusWidth));
  { The clock before the timing (sdhci_set_ios's order). }
  if Wanted.ClockHertz <> Previous.ClockHertz then
    Result := SetCardClock(Host, Wanted.ClockHertz);
  if Wanted.Timing <> Previous.Timing then
    SetSdhciTiming(Host, Wanted.Timing);
  ActualHertz := Host^.ClockHertz;
end;

function SdhciCardDetect(Context: Pointer): Boolean;
begin
  Result := CardIsInserted(PSdhciHost(Context));
end;

function SdhciReadOnly(Context: Pointer): Boolean;
begin
  Result := CardIsWriteProtected(PSdhciHost(Context));
end;

procedure SdhciHardwareReset(Context: Pointer);
begin
  ResetCardByLine(PSdhciHost(Context));
end;

procedure SdhciEnableSdio(Context: Pointer; Enable: Boolean);
begin
  SdhciEnableSdioInterrupt(PSdhciHost(Context), Enable);
end;

procedure SetUpSdhciSdio(Sdhci: PSdhciHost; Mmc: PMmcHost; Signal: TSdhciSdioSignal; SignalContext: Pointer);
begin
  Sdhci^.SdioSignal := Signal;
  Sdhci^.SdioContext := SignalContext;
  if Sdhci^.UsesInterrupts then
    Mmc^.EnableSdioInterrupt := @SdhciEnableSdio
  else
    Mmc^.EnableSdioInterrupt := nil;
end;

procedure SetUpSdhciMmcHost(Sdhci: PSdhciHost; Mmc: PMmcHost);
var
  BlockCode: LongWord;
begin
  Mmc^.Operations.Request := @SdhciRequest;
  Mmc^.Operations.SetIos := @SdhciSetIos;
  Mmc^.Operations.CardDetect := @SdhciCardDetect;
  Mmc^.Operations.ReadOnly := @SdhciReadOnly;
  if (Sdhci^.Quirks.Flags and QuirkIntelHardwareReset) <> 0 then
    Mmc^.Operations.HardwareReset := @SdhciHardwareReset
  else
    Mmc^.Operations.HardwareReset := nil;
  Mmc^.Operations.SwitchSignalVoltage := nil;
  Mmc^.Operations.CardBusy := nil;
  Mmc^.Operations.ExecuteTuning := nil;
  Mmc^.LightTrigger[0] := #0;
  Mmc^.Context := Sdhci;
  Mmc^.Capabilities := MmcCapFourBitData;
  if ((Sdhci^.Capabilities and CapabilityHighSpeed) <> 0) or ((Sdhci^.Quirks.Flags and QuirkNoHighSpeedBit) <> 0) then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapSdHighSpeed;
  if (Sdhci^.Quirks.Flags and QuirkBrokenCardDetect) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapNonRemovable;
  Mmc^.MaximumHertz := Sdhci^.BaseClockHertz;
  if Sdhci^.Version >= SpecificationVersion300 then
    Mmc^.MinimumHertz := Sdhci^.BaseClockHertz div 2046
  else
    Mmc^.MinimumHertz := Sdhci^.BaseClockHertz div 256;
  { ocr_avail: every voltage the capabilities name. }
  Mmc^.OcrAvailable := SlotVoltageWindows(Sdhci);
  Mmc^.MaximumRequestBytes := SdhciBounceBytes;
  { max_blk_size (a reserved 3 read as 512) and max_blk_count. }
  BlockCode := (Sdhci^.Capabilities shr CapabilityMaximumBlockShift) and CapabilityMaximumBlockMask;
  if BlockCode >= 3 then
    BlockCode := 0;
  Mmc^.MaximumBlockBytes := LongWord(512) shl BlockCode;
  Mmc^.MaximumBlockCount := 65535;
  SetUpSdhciUhs(Sdhci, Mmc);
end;

end.
