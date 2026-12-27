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
  UHS-I on an SDHCI 3.00 slot (Linux's sdhci.c):

  - capabilities (sdhci_setup_host): capabilities 1's SDR50, SDR104 and
    DDR50 (none with QuirkNoOneEightVolt, SDHCI_QUIRK2_NO_1_8_V); any of
    them gives SDR12 and SDR25, SDR104 gives SDR50; the driver types;
    SDR50's tuning (SDHCI_USE_SDR50_TUNING); the re-tuning timer (2^(n-1)
    seconds, tuning mode 1 only); the maximum current at the slot's bus
    voltage (4 mA a unit); 1.8 V signalling only with a UHS-I mode;
  - the signal voltage switch (sdhci_start_signal_voltage_switch, with
    Intel's _DSM after it: intel_start_signal_voltage_switch): to 3.3 V
    the 1.8 V bit cleared, 5 ms, and it must read clear; to 1.8 V set,
    and it must read set; nothing before version 3.00;
  - card busy (sdhci_card_busy): DAT[0] low in the present state;
  - the timing (sdhci_set_ios, sdhci_set_uhs_signaling): high speed
    enable for SD high speed, SDR25, SDR50, SDR104 and DDR50; from 3.00
    the card clock off while host control 1 changes, driver type B, the
    UHS mode, the card clock back; the preset values are not used (the
    SDHCI_QUIRK2_PRESET_VALUE_BROKEN path, as Intel's slots have it);
  - tuning (sdhci_execute_tuning): SDR104 and DDR50, SDR50 when the
    slot asks for it; Execute Tuning set, only Buffer Read Ready
    enabled; CMD19 with 64-byte blocks and a read transfer, waiting 50
    ms for Buffer Read Ready, 1 ms apart, at most 40 times, until
    Execute Tuning clears; done with Tuned Clock set. A tuning that does
    not finish is abandoned (both bits cleared, the CMD and DAT lines
    reset) and the slot runs on the fixed sampling clock: still
    success, as in Linux.
}
unit Drivers.Sdhci.Uhs;

{$mode objfpc}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Sdhci.Host;

{ The UHS-I capabilities and limits into Mmc, the operations where the
  slot has UHS-I. }
procedure SetUpSdhciUhs(Sdhci: PSdhciHost; Mmc: PMmcHost);
{ The timing as sdhci_set_ios sets it. }
procedure SetSdhciTiming(Host: PSdhciHost; Timing: TMmcTiming);

implementation

uses
  Kernel.Scheduler,
  Drivers.Sdhci.Registers,
  Drivers.Sdhci.CardPower,
  Drivers.Sdhci.Commands,
  Drivers.Sdhci.IntelDsm;

const
  TuningLoopCount = 40;
  TuningBlockBytes = 64;
  TuningWaitMilliseconds = 50;
  { SDHCI_MAKE_BLKSZ's boundary, as for other commands. }
  TuningBlockSize = (TuningBlockBytes and $FFF) or BlockSizeBoundary512K;
  ResponseR1Flags = CommandResponse48 or CommandCrcCheck or CommandIndexCheck;

function SdhciSwitchSignalVoltage(Context: Pointer; Signal180: Boolean): Boolean;
var
  Host: PSdhciHost;
  Control2: Word;
begin
  Host := PSdhciHost(Context);
  if Host^.Version < SpecificationVersion300 then
    Exit(True);
  Control2 := SdhciRead16(Host, SdhciHostControl2);
  if not Signal180 then
  begin
    SdhciWrite16(Host, SdhciHostControl2, Control2 and not HostControl2SignalVoltage18);
    SleepMilliseconds(5);
    Result := (SdhciRead16(Host, SdhciHostControl2) and HostControl2SignalVoltage18) = 0;
  end
  else
  begin
    if (Host^.Quirks.Flags and QuirkNoOneEightVolt) <> 0 then
      Exit(False);
    SdhciWrite16(Host, SdhciHostControl2, Control2 or HostControl2SignalVoltage18);
    Result := (SdhciRead16(Host, SdhciHostControl2) and HostControl2SignalVoltage18) <> 0;
  end;
  if not Result then
    Exit;
  Host^.Signalling180 := Signal180;
  NotifyIntelSignalVoltage(Host, Signal180);
end;

function SdhciCardBusy(Context: Pointer): Boolean;
begin
  Result := (SdhciRead32(PSdhciHost(Context), SdhciPresentState) and PresentData0Level) = 0;
end;

procedure SetSdhciTiming(Host: PSdhciHost; Timing: TMmcTiming);
var
  Control: Byte;
  Clock: Word;
  Control2: Word;
begin
  Host^.Timing := Ord(Timing);
  if (Timing = MmcTimingLegacy) or (Timing = MmcTimingSdHighSpeed) or (Timing = MmcTimingMmcHighSpeed) then
  begin
    { The way it has always been set (Intel's SDR25 for high speed). }
    SetHighSpeedTiming(Host, Timing <> MmcTimingLegacy);
    if Host^.Version >= SpecificationVersion300 then
    begin
      Control2 := SdhciRead16(Host, SdhciHostControl2);
      if ((Host^.Quirks.Flags and QuirkHighSpeedAsSdr25) = 0) and ((Control2 and HostControl2UhsMask) <> 0) then
        SdhciWrite16(Host, SdhciHostControl2, Control2 and not HostControl2UhsMask);
    end;
    Exit;
  end;
  Control := SdhciRead8(Host, SdhciHostControl1);
  if (Host^.Quirks.Flags and QuirkNoHighSpeedBit) = 0 then
  begin
    if Timing = MmcTimingUhsSdr12 then
      Control := Control and not HostControlHighSpeed
    else
      Control := Control or HostControlHighSpeed;
  end;
  if Host^.Version < SpecificationVersion300 then
  begin
    SdhciWrite8(Host, SdhciHostControl1, Control);
    Exit;
  end;
  { No clock glitch while high speed enable changes. }
  Clock := SdhciRead16(Host, SdhciClockControl);
  if (Clock and ClockCardEnable) <> 0 then
    SdhciWrite16(Host, SdhciClockControl, Clock and not ClockCardEnable);
  SdhciWrite8(Host, SdhciHostControl1, Control);
  Control2 := SdhciRead16(Host, SdhciHostControl2) and not (HostControl2DriverTypeMask or HostControl2UhsMask);
  Control2 := Control2 or HostControl2DriverTypeB;
  case Timing of
    MmcTimingUhsSdr12: Control2 := Control2 or HostControl2UhsSdr12;
    MmcTimingUhsSdr25: Control2 := Control2 or HostControl2UhsSdr25;
    MmcTimingUhsSdr50: Control2 := Control2 or HostControl2UhsSdr50;
    MmcTimingUhsSdr104: Control2 := Control2 or HostControl2UhsSdr104;
    MmcTimingUhsDdr50: Control2 := Control2 or HostControl2UhsDdr50;
  end;
  SdhciWrite16(Host, SdhciHostControl2, Control2);
  { The card clock back (sdhci_set_ios: clk |= SDHCI_CLOCK_CARD_EN),
    where it ran. }
  if (Clock and ClockCardEnable) <> 0 then
    SdhciWrite16(Host, SdhciClockControl, SdhciRead16(Host, SdhciClockControl) or ClockCardEnable);
end;

{ sdhci_send_tuning: True when Buffer Read Ready came (tuning_done). }
function SendTuning(Host: PSdhciHost; Opcode: Byte): Boolean;
var
  Command: LongWord;
  Status: LongWord;
begin
  Result := False;
  if not SdhciWaitForLinesFree(Host, PresentCommandInhibit or PresentDataInhibit) then
    Exit;
  SdhciClearStatus(Host);
  SdhciWrite16(Host, SdhciBlockSize, TuningBlockSize);
  Command := (LongWord(Opcode) shl CommandIndexShift) or ResponseR1Flags or CommandDataPresent;
  SdhciWrite32(Host, SdhciArgument, 0);
  SdhciWrite32(Host, SdhciTransferMode, TransferRead or (Command shl 16));
  Status := SdhciWaitForStatus(Host, InterruptBufferReadReady, TuningWaitMilliseconds);
  Result := (Status and InterruptBufferReadReady) <> 0;
end;

procedure EnableInterrupts(Host: PSdhciHost; Mask: LongWord);
begin
  SdhciWrite32(Host, SdhciInterruptStatusEnable, Mask);
  if Host^.UsesInterrupts then
    SdhciWrite32(Host, SdhciInterruptSignalEnable, Mask)
  else
    SdhciWrite32(Host, SdhciInterruptSignalEnable, 0);
end;

procedure ResetTuning(Host: PSdhciHost);
begin
  SdhciWrite16(Host, SdhciHostControl2, SdhciRead16(Host, SdhciHostControl2) and
    not (HostControl2TunedClock or HostControl2ExecuteTuning));
end;

{ __sdhci_execute_tuning. }
procedure RunTuning(Host: PSdhciHost; Opcode: Byte);
var
  Loop: Integer;
  Control2: Word;
begin
  for Loop := 1 to TuningLoopCount do
  begin
    if not SendTuning(Host, Opcode) then
    begin
      { sdhci_abort_tuning (CMD12 only after HS200's CMD21). }
      ResetTuning(Host);
      SdhciResetLines(Host, ResetCommandLine or ResetDataLine);
      Exit;
    end;
    { tuning_delay: 1 ms for CMD19. }
    if Opcode = MmcSendTuningBlock then
      SleepMilliseconds(1);
    Control2 := SdhciRead16(Host, SdhciHostControl2);
    if (Control2 and HostControl2ExecuteTuning) = 0 then
    begin
      if (Control2 and HostControl2TunedClock) <> 0 then
        Exit;
      Break;
    end;
  end;
  ResetTuning(Host);
end;

function SdhciExecuteTuning(Context: Pointer; Opcode: Byte; out RetunePeriodSeconds: LongWord): Boolean;
var
  Host: PSdhciHost;
  Timing: TMmcTiming;
begin
  Host := PSdhciHost(Context);
  RetunePeriodSeconds := 0;
  Result := True;
  Timing := TMmcTiming(Host^.Timing);
  case Timing of
    MmcTimingUhsSdr104, MmcTimingUhsDdr50: ;
    MmcTimingUhsSdr50:
      if not Host^.Sdr50NeedsTuning then
        Exit;
  else
    Exit;
  end;
  RetunePeriodSeconds := Host^.RetuningSeconds;
  { sdhci_start_tuning. }
  SdhciWrite16(Host, SdhciHostControl2, SdhciRead16(Host, SdhciHostControl2) or HostControl2ExecuteTuning);
  EnableInterrupts(Host, InterruptBufferReadReady);
  RunTuning(Host, Opcode);
  { sdhci_end_tuning. }
  SdhciClearStatus(Host);
  EnableInterrupts(Host, SdhciInterruptMask(Host));
end;

procedure SetUpSdhciUhs(Sdhci: PSdhciHost; Mmc: PMmcHost);
var
  Caps1: LongWord;
  Count: LongWord;
  Current: LongWord;
begin
  Mmc^.MaximumCurrent330 := 0;
  Mmc^.MaximumCurrent300 := 0;
  Mmc^.MaximumCurrent180 := 0;
  Current := Sdhci^.MaximumCurrentCaps;
  if (Sdhci^.Capabilities and CapabilityVoltage33) <> 0 then
    Mmc^.MaximumCurrent330 := ((Current shr MaximumCurrent330Shift) and $FF) * MaximumCurrentMultiplier;
  if (Sdhci^.Capabilities and CapabilityVoltage30) <> 0 then
    Mmc^.MaximumCurrent300 := ((Current shr MaximumCurrent300Shift) and $FF) * MaximumCurrentMultiplier;
  if (Sdhci^.Capabilities and CapabilityVoltage18) <> 0 then
    Mmc^.MaximumCurrent180 := ((Current shr MaximumCurrent180Shift) and $FF) * MaximumCurrentMultiplier;

  Caps1 := Sdhci^.Capabilities1;
  if (Sdhci^.Quirks.Flags and QuirkNoOneEightVolt) <> 0 then
    Caps1 := Caps1 and not (Capability1Sdr104 or Capability1Sdr50 or Capability1Ddr50);
  if (Caps1 and (Capability1Sdr104 or Capability1Sdr50 or Capability1Ddr50)) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapUhsSdr12 or MmcCapUhsSdr25;
  if (Caps1 and Capability1Sdr104) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapUhsSdr104 or MmcCapUhsSdr50
  else if (Caps1 and Capability1Sdr50) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapUhsSdr50;
  if (Caps1 and Capability1Ddr50) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapUhsDdr50;
  Sdhci^.Sdr50NeedsTuning := (Caps1 and Capability1Sdr50Tuning) <> 0;
  if (Caps1 and Capability1DriverTypeA) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapDriverTypeA;
  if (Caps1 and Capability1DriverTypeC) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapDriverTypeC;
  if (Caps1 and Capability1DriverTypeD) <> 0 then
    Mmc^.Capabilities := Mmc^.Capabilities or MmcCapDriverTypeD;
  Count := (Caps1 shr Capability1RetuningTimerShift) and Capability1RetuningTimerMask;
  if Count <> 0 then
    Count := LongWord(1) shl (Count - 1);
  Sdhci^.RetuningSeconds := 0;
  if ((Caps1 shr Capability1RetuningModeShift) and Capability1RetuningModeMask) = TuningMode1 then
    Sdhci^.RetuningSeconds := Count;

  Mmc^.Operations.CardBusy := @SdhciCardBusy;
  if MmcHostCanUhs(Mmc) then
  begin
    Mmc^.Operations.SwitchSignalVoltage := @SdhciSwitchSignalVoltage;
    Mmc^.Operations.ExecuteTuning := @SdhciExecuteTuning;
  end
  else
  begin
    { Without SDHCI_SIGNALING_180 a switch to 1.8 V is refused anyway. }
    Mmc^.Operations.SwitchSignalVoltage := nil;
    Mmc^.Operations.ExecuteTuning := nil;
  end;
end;

end.
