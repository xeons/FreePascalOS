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
  An SD host controller slot's bus power, card clock, bus width and
  timing, and its card detect and write protect switches (split from
  Drivers.Sdhci.Host, whose register access they use).
}
unit Drivers.Sdhci.CardPower;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Sdhci.Host;

{ Its driver stops (docs/architecture/stop-and-start.md): the card's
  power and clock off, no interrupt signalled, the controller reset.
  FreeHostBuffers then (its interrupt disconnected) gives its DMA
  buffers back. }
procedure ShutDownHost(Host: PSdhciHost);
{ Turns bus power on at the supply voltage Vdd (an OCR bit: the mmc
  core's ios.vdd), signals at 3.3 V, clocks the card for identification
  and enables the status bits (and their interrupt, if UsesInterrupts). }
function PowerUpCard(Host: PSdhciHost; Vdd: Integer): Boolean;
procedure PowerDownCard(Host: PSdhciHost);
{ Programs the card clock at Hertz or the fastest rate below it; 0
  stops it (sdhci_set_clock with clock 0). }
function SetCardClock(Host: PSdhciHost; Hertz: LongWord): Boolean;
{ 1, 4 or 8 data lines (sdhci_set_bus_width; 8 only from version
  3.00). }
procedure SetBusWidth(Host: PSdhciHost; Lines: Integer);
{ Pulses the card's reset line (QuirkIntelHardwareReset). }
procedure ResetCardByLine(Host: PSdhciHost);
{ The slot's ocr_avail (Drivers.Sdhci.Registers'
  VoltageWindowsOfCapabilities with QuirkVoltage33Only). }
function SlotVoltageWindows(Host: PSdhciHost): LongWord;
{ sdhci_set_power at Vdd while powered (bus power on at its voltage). }
procedure SetBusPower(Host: PSdhciHost; Vdd: Integer);
procedure SetHighSpeedTiming(Host: PSdhciHost; HighSpeed: Boolean);

function CardIsInserted(Host: PSdhciHost): Boolean;
function CardIsWriteProtected(Host: PSdhciHost): Boolean;

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Drivers.Sdhci.Registers,
  Drivers.VideoCoreMailbox;

const
  ClockStableTimeoutMilliseconds = 20;

function SlotVoltageWindows(Host: PSdhciHost): LongWord;
begin
  Result := VoltageWindowsOfCapabilities(Host^.Capabilities, (Host^.Quirks.Flags and QuirkVoltage33Only) <> 0);
end;

procedure PowerDownCard(Host: PSdhciHost);
begin
  SdhciWrite16(Host, SdhciClockControl, SdhciRead16(Host, SdhciClockControl) and not ClockCardEnable);
  SdhciWrite8(Host, SdhciPowerControl, 0);
  if Assigned(Host^.SupplyRoutine) then
    Host^.SupplyRoutine(Host^.SupplyContext, False);
  if (Host^.Quirks.Flags and QuirkPowerOffDelay) <> 0 then
    SleepMilliseconds(15);
end;

procedure ShutDownHost(Host: PSdhciHost);
begin
  SdhciWrite32(Host, SdhciInterruptSignalEnable, 0);
  SdhciWrite32(Host, SdhciInterruptStatusEnable, 0);
  PowerDownCard(Host);
  SdhciResetLines(Host, ResetAll);
  SdhciWrite32(Host, SdhciInterruptStatus, $FFFFFFFF);
end;

{ sdhci_intel_set_power's tail: SDHCI_INTEL_PWR_TIMEOUT_CNT tries of
  SDHCI_INTEL_PWR_TIMEOUT_UDELAY. }
procedure RetryBusPower(Host: PSdhciHost);
var
  Try_: Integer;
  Power: Byte;
begin
  for Try_ := 1 to 20 do
  begin
    Power := SdhciRead8(Host, SdhciPowerControl);
    if (Power and PowerBusOn) <> 0 then
      Exit;
    SdhciStallMicroseconds(100);
    SdhciWrite8(Host, SdhciPowerControl, Power or PowerBusOn);
  end;
end;

procedure ResetCardByLine(Host: PSdhciHost);
var
  Power: Byte;
begin
  if (Host^.Quirks.Flags and QuirkIntelHardwareReset) = 0 then
    Exit;
  Power := SdhciRead8(Host, SdhciPowerControl);
  SdhciWrite8(Host, SdhciPowerControl, Power or PowerIntelHardwareReset);
  { At least 1 us for an eMMC; 9 as Linux gives. }
  SdhciStallMicroseconds(9);
  SdhciWrite8(Host, SdhciPowerControl, Power and not PowerIntelHardwareReset);
  { At least 200 us; Linux sleeps 300 to 1000. }
  SleepMilliseconds(1);
end;

procedure SetBusPower(Host: PSdhciHost; Vdd: Integer);
var
  Voltage: Byte;
begin
  { sdhci_set_power_noreg: the register cleared, then the voltage and
    bus power in one write. A controller given a voltage its
    capabilities do not name may leave bus power off (Apollo Lake's and
    Gemini Lake's eMMC hosts have 1.8 V only); then no command goes
    out, not even CMD0. }
  Voltage := BusPowerOfVdd(Vdd);
  if Voltage = 0 then
    Voltage := BusPowerOfVdd(HighestVddOf(SlotVoltageWindows(Host)));
  SdhciWrite8(Host, SdhciPowerControl, 0);
  SdhciWrite8(Host, SdhciPowerControl, Voltage or PowerBusOn);
  if (Host^.Quirks.Flags and QuirkIntelPowerRetry) <> 0 then
    RetryBusPower(Host);
end;

function PowerUpCard(Host: PSdhciHost; Vdd: Integer): Boolean;
begin
  { A card left signalling at 1.8 V by whoever ran before only comes
    back to 3.3 V through losing power: off for a moment first. }
  PowerDownCard(Host);
  if Host^.Version >= SpecificationVersion300 then
    SdhciWrite16(Host, SdhciHostControl2, SdhciRead16(Host, SdhciHostControl2) and
      not (HostControl2SignalVoltage18 or HostControl2PresetValueEnable or HostControl2UhsMask or
      HostControl2DriverTypeMask or HostControl2ExecuteTuning or HostControl2TunedClock));
  Host^.Signalling180 := False;
  SleepMilliseconds(10);
  if Assigned(Host^.SupplyRoutine) then
    Host^.SupplyRoutine(Host^.SupplyContext, True);
  SetBusPower(Host, Vdd);
  SdhciWrite8(Host, SdhciHostControl1, 0);
  SdhciWrite8(Host, SdhciTimeoutControl, TimeoutLongest);
  SdhciWrite32(Host, SdhciInterruptStatus, InterruptsUsed);
  SdhciWrite32(Host, SdhciInterruptStatusEnable, SdhciInterruptMask(Host));
  if Host^.UsesInterrupts then
    SdhciWrite32(Host, SdhciInterruptSignalEnable, SdhciInterruptMask(Host))
  else
    SdhciWrite32(Host, SdhciInterruptSignalEnable, 0);
  Result := SetCardClock(Host, IdentificationClockHertz);
  { The card wants 74 clock cycles (and its power ramp) before CMD0. }
  SleepMilliseconds(10);
end;

{ The clock control bits for the fastest card clock at or below Hertz;
  Actual says what it is. }
function ClockDivider(Host: PSdhciHost; Hertz: LongWord; out Actual: LongWord): Word;
var
  Divisor: LongWord;
  Field: LongWord;
begin
  if Host^.BaseClockHertz <= Hertz then
  begin
    Actual := Host^.BaseClockHertz;
    Exit(0);
  end;
  if Host^.Version >= SpecificationVersion300 then
  begin
    { 10-bit divided clock: base / (2 N). }
    Field := (Host^.BaseClockHertz + 2 * Hertz - 1) div (2 * Hertz);
    if Field > $3FF then
      Field := $3FF;
    Actual := Host^.BaseClockHertz div (2 * Field);
    Result := Word(((Field and $FF) shl 8) or (((Field shr 8) and 3) shl 6));
  end
  else
  begin
    { A power of two from 2 to 256, written halved. }
    Divisor := 2;
    while (Divisor < 256) and (Host^.BaseClockHertz div Divisor > Hertz) do
      Divisor := Divisor * 2;
    Actual := Host^.BaseClockHertz div Divisor;
    Result := Word((Divisor div 2) shl 8);
  end;
end;

function SetCardClock(Host: PSdhciHost; Hertz: LongWord): Boolean;
var
  Divider: Word;
  Actual: LongWord;
  Deadline: QWord;
begin
  if Hertz = 0 then
  begin
    SdhciWrite16(Host, SdhciClockControl, 0);
    Host^.ClockHertz := 0;
    Exit(True);
  end;
  Divider := ClockDivider(Host, Hertz, Actual);
  { The card clock first, alone: no glitch on the clock line. }
  if (Host^.Quirks.Flags and QuirkIntelClockStop) <> 0 then
    SdhciWrite16(Host, SdhciClockControl, SdhciRead16(Host, SdhciClockControl) and not ClockCardEnable);
  SdhciWrite16(Host, SdhciClockControl, 0);
  SdhciWrite16(Host, SdhciClockControl, Divider or ClockInternalEnable);
  Deadline := ClockTickCount + MillisecondsToTicks(ClockStableTimeoutMilliseconds) + 1;
  while (SdhciRead16(Host, SdhciClockControl) and ClockInternalStable) = 0 do
  begin
    if ClockTickCount > Deadline then
      Exit(False);
    CpuRelax;
  end;
  SdhciWrite16(Host, SdhciClockControl, Divider or ClockInternalEnable or ClockCardEnable);
  Host^.ClockHertz := Actual;
  Result := True;
end;

procedure SetBusWidth(Host: PSdhciHost; Lines: Integer);
var
  Control: Byte;
begin
  Control := SdhciRead8(Host, SdhciHostControl1) and not (HostControlFourBitBus or HostControlEightBitBus);
  if (Lines = 8) and (Host^.Version >= SpecificationVersion300) then
    Control := Control or HostControlEightBitBus
  else if Lines >= 4 then
    Control := Control or HostControlFourBitBus;
  SdhciWrite8(Host, SdhciHostControl1, Control);
end;

procedure SetHighSpeedTiming(Host: PSdhciHost; HighSpeed: Boolean);
var
  Control2: Word;
begin
  if not HighSpeed then
    SdhciWrite8(Host, SdhciHostControl1, SdhciRead8(Host, SdhciHostControl1) and not HostControlHighSpeed)
  else if (Host^.Quirks.Flags and QuirkNoHighSpeedBit) = 0 then
    SdhciWrite8(Host, SdhciHostControl1, SdhciRead8(Host, SdhciHostControl1) or HostControlHighSpeed);
  if ((Host^.Quirks.Flags and QuirkHighSpeedAsSdr25) <> 0) and (Host^.Version >= SpecificationVersion300) then
  begin
    Control2 := SdhciRead16(Host, SdhciHostControl2) and not HostControl2UhsMask;
    if HighSpeed then
      Control2 := Control2 or HostControl2UhsSdr25;
    SdhciWrite16(Host, SdhciHostControl2, Control2);
  end;
end;

function CardIsInserted(Host: PSdhciHost): Boolean;
begin
  if (Host^.Quirks.Flags and QuirkBrokenCardDetect) <> 0 then
    Exit(True);
  Result := (SdhciRead32(Host, SdhciPresentState) and PresentCardInserted) <> 0;
end;

function CardIsWriteProtected(Host: PSdhciHost): Boolean;
begin
  { Without card detect there is no write protect switch either (microSD
    slots have none). }
  if (Host^.Quirks.Flags and QuirkBrokenCardDetect) <> 0 then
    Exit(False);
  Result := (SdhciRead32(Host, SdhciPresentState) and PresentWriteEnabled) = 0;
end;

end.
