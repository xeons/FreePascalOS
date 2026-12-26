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
  One slot of an SD host controller (SDHCI 2.00 / 3.00): its registers,
  clock, bus power and width, and running commands with or without
  data.

  Registers. Some controllers take only 32-bit accesses (the Arasan
  block of the BCM2835/BCM2711, QuirkRegisters32Bit): a narrower write
  becomes a read-modify-write of its 32-bit word. Registers that act
  when written, or whose bits clear when written with ones, are always
  written whole: block size with block count, transfer mode with the
  command (writing the command starts it), the interrupt status word.
  The same controller loses writes that follow each other within two SD
  clock cycles (QuirkWriteDelay): it gets a pause after each.

  Commands. The command and data lines must be free; the status bits
  collected so far are dropped; the argument, then transfer mode and
  command go out. The wait is for "command complete" (and "transfer
  complete" for a command with busy signalling or data) or an error
  bit. With an interrupt, its handler takes the status bits (writing
  them back clears them) into Pending and a deferred call wakes the
  waiter; without, the waiter reads and clears them itself. An error
  resets the command line (and the data line, for data errors) so the
  next command can go.

  Data moves by ADMA2 (32-bit descriptors) through the host's bounce
  buffer - one physically contiguous streaming DMA buffer below the
  controller's limits (Io.Dma: cleaned before the controller reads it,
  invalidated after it wrote it) - or, without ADMA2 (QuirkNoDma, a
  controller without the capability, or the kernel option "sdhcipio"),
  by the CPU through the buffer data port, a block at a time.

  This unit has the registers, the status and setting up; the card's
  power, clock and bus are Drivers.Sdhci.CardPower's, the commands
  Drivers.Sdhci.Commands'.
}
unit Drivers.Sdhci.Host;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Arch.TrapFrame,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.DeferredCalls,
  Io.Dma;

const
  { Quirks. }
  QuirkRegisters32Bit = LongWord(1) shl 0;
  QuirkWriteDelay = LongWord(1) shl 1;
  { The card detect signal is not wired: a card is assumed present. }
  QuirkBrokenCardDetect = LongWord(1) shl 2;
  { Clocking at 50 MHz works but the host control high speed bit must
    stay clear. }
  QuirkNoHighSpeedBit = LongWord(1) shl 3;
  QuirkNoDma = LongWord(1) shl 4;
  { The capabilities name no voltage: 3.3 V. }
  QuirkVoltage33Only = LongWord(1) shl 5;
  { Without a _DMA saying otherwise, DMA reaches only the low 1 GiB
    (the BCM2711's EMMC2 on early chips). }
  QuirkDmaBelow1GiB = LongWord(1) shl 6;
  { The base clock comes from the VideoCore firmware (FirmwareClockId). }
  QuirkClockFromFirmware = LongWord(1) shl 7;
  { Intel's (sdhci-pci-core.c, sdhci_intel_byt_ops and _glk_ops): the
    card clock stopped on its own before the divider changes
    (sdhci_intel_set_clock); bus power written again, for up to 2 ms,
    until it reads on (sdhci_intel_set_power: it may not take after
    D3); high speed signalled as SDR25 in host control 2
    (sdhci_intel_set_uhs_signaling); the eMMC's reset line in the power
    control register (sdhci_pci_int_hw_reset). }
  QuirkIntelClockStop = LongWord(1) shl 8;
  QuirkIntelPowerRetry = LongWord(1) shl 9;
  QuirkHighSpeedAsSdr25 = LongWord(1) shl 10;
  QuirkIntelHardwareReset = LongWord(1) shl 11;
  { 15 ms after bus power goes off (Intel's Apollo Lake and Bay Trail SD
    slots, sdhci_intel_set_power). }
  QuirkPowerOffDelay = LongWord(1) shl 12;
  { The slot's IO lines cannot be switched to 1.8 V here (no regulator
    for them: SDHCI_QUIRK2_NO_1_8_V): no UHS-I. }
  QuirkNoOneEightVolt = LongWord(1) shl 13;

  OptionSdhciPio = 'sdhcipio';

  { The bounce buffer: the most one command moves. }
  SdhciBounceBytes = 128 * 1024;
  { The ADMA2 descriptor table (room for 512 descriptors). }
  AdmaTableBytes = 4096;

  { Clock rates. }
  IdentificationClockHertz = 400000;
  DefaultSpeedClockHertz = 25000000;
  HighSpeedClockHertz = 50000000;

type
  TSdhciQuirks = record
    Flags: LongWord;
    FirmwareClockId: LongWord;
    { Used when neither the firmware nor the capabilities give one. }
    FallbackClockHertz: LongWord;
  end;

  PSdhciHost = ^TSdhciHost;
  TSdhciHost = record
    Registers: PByte;
    Quirks: TSdhciQuirks;
    { The low byte of the host version register. }
    Version: Byte;
    Capabilities: LongWord;
    { Capabilities 1 and the maximum current register (version 3.00 and
      later; 0 before). }
    Capabilities1: LongWord;
    MaximumCurrentCaps: LongWord;
    { Intel's slots: the ACPI device and its _DSM functions
      (Drivers.Sdhci.IntelDsm; nil and 0 for others). }
    AcpiNode: Pointer;
    DsmFunctions: LongWord;
    { The IO lines signal at 1.8 V (ios.signal_voltage). }
    Signalling180: Boolean;
    { Tuning for SDR50 (SDHCI_SDR50_NEEDS_TUNING), the re-tuning timer in
      seconds (tuning_count, tuning mode 1 only) and whether the last
      tuning took. }
    Sdr50NeedsTuning: Boolean;
    RetuningSeconds: LongWord;
    { The timing set (Drivers.Mmc.Host's TMmcTiming, as a number). }
    Timing: Byte;
    BaseClockHertz: LongWord;
    ClockHertz: LongWord;
    Dma: TDmaAttributes;
    UsesAdma: Boolean;
    AdmaTable: TDmaBuffer;
    Bounce: TDmaBuffer;
    UsesInterrupts: Boolean;
    { Status bits the interrupt handler took, not yet looked at. }
    Pending: PtrUInt;
    StatusArrived: TEvent;
    WakeWaiter: TDeferredCall;
    { Signaled on card insertion and removal interrupts (CardChangeSeen
      carries them from the handler to its deferred call). }
    CardChanged: TEvent;
    CardChangeSeen: PtrUInt;
    { Status bits the waiter took and has not used yet. }
    Collected: LongWord;
    Response: array[0..3] of LongWord;
    { The last command's failing status bits (for the log). }
    LastError: LongWord;
    { SDIO's card interrupt (sdhci_enable_sdio_irq): wanted by the card's
      claim, armed while it is in the enable registers (the handler takes
      it out when it fires, sdio_signal_irq's deferred call tells
      SdioSignal(SdioContext), ack_sdio_irq arms it again). }
    SdioWanted: Boolean;
    SdioArmed: PtrUInt;
    SdioSignalCall: TDeferredCall;
    SdioSignal: procedure(Context: Pointer);
    SdioContext: Pointer;
    { The card's supply (vmmc, sdhci_set_power's mmc_regulator_set_ocr):
      on before the bus power, off after it; nil for none. }
    SupplyRoutine: procedure(Context: Pointer; Enable: Boolean);
    SupplyContext: Pointer;
  end;

{ Reads version and capabilities, resets the slot, chooses how data
  moves (allocating the DMA buffers) and finds the base clock. False if
  the slot does not reset or has no usable clock. Host^.Registers,
  Quirks and Dma are filled in by the caller. }
function InitializeHost(Host: PSdhciHost): Boolean;
{ After ShutDownHost (Drivers.Sdhci.CardPower) and its interrupt
  disconnected: gives its DMA buffers back. }
procedure FreeHostBuffers(Host: PSdhciHost);
{ The registers and helpers Drivers.Sdhci.CardPower, Drivers.Sdhci.Commands
  and Drivers.Sdhci.Uhs work with. }
function SdhciRead16(Host: PSdhciHost; Offset: LongWord): Word;
function SdhciRead32(Host: PSdhciHost; Offset: LongWord): LongWord;
function SdhciRead8(Host: PSdhciHost; Offset: LongWord): Byte;
procedure SdhciWrite8(Host: PSdhciHost; Offset: LongWord; Value: Byte);
procedure SdhciWrite16(Host: PSdhciHost; Offset: LongWord; Value: Word);
procedure SdhciWrite32(Host: PSdhciHost; Offset: LongWord; Value: LongWord);
function SdhciResetLines(Host: PSdhciHost; Lines: Byte): Boolean;
procedure SdhciClearStatus(Host: PSdhciHost);
{ A busy wait of Microseconds. }
procedure SdhciStallMicroseconds(Microseconds: QWord);
function SdhciWaitForStatus(Host: PSdhciHost; Mask: LongWord; TimeoutMilliseconds: QWord): LongWord;

{ The interrupt handler (connect it with Host as the context, then set
  Host^.UsesInterrupts). }
procedure HandleSdhciInterrupt(Frame: PTrapFrame; Context: Pointer);
{ The interrupts to enable now: InterruptsUsed, and the card's while
  SDIO wants and armed it. }
function SdhciInterruptMask(Host: PSdhciHost): LongWord;
{ sdhci_enable_sdio_irq (passive level; Enable False also when the card
  lets its claim go): the card interrupt in both enable registers. }
procedure SdhciEnableSdioInterrupt(Host: PSdhciHost; Enable: Boolean);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Options,
  Kernel.Scheduler,
  Drivers.Sdhci.Registers,
  Drivers.Mmc.Commands,
  Drivers.VideoCoreMailbox;

const
  ResetTimeoutMilliseconds = 100;
  { A little more than two SD clock cycles at 400 kHz. }
  WriteDelayMicroseconds = 6;

{ --- Registers -------------------------------------------------------------- }

procedure StallMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function Read32(Host: PSdhciHost; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Host^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read16(Host: PSdhciHost; Offset: LongWord): Word;
begin
  if (Host^.Quirks.Flags and QuirkRegisters32Bit) <> 0 then
    Result := Word(Read32(Host, Offset and not LongWord(3)) shr ((Offset and 2) * 8))
  else
  begin
    Result := PWord(Host^.Registers + Offset)^;
    FullMemoryBarrier;
  end;
end;

function Read8(Host: PSdhciHost; Offset: LongWord): Byte;
begin
  if (Host^.Quirks.Flags and QuirkRegisters32Bit) <> 0 then
    Result := Byte(Read32(Host, Offset and not LongWord(3)) shr ((Offset and 3) * 8))
  else
  begin
    Result := (Host^.Registers + Offset)^;
    FullMemoryBarrier;
  end;
end;

procedure AfterWrite(Host: PSdhciHost);
begin
  if (Host^.Quirks.Flags and QuirkWriteDelay) <> 0 then
    StallMicroseconds(WriteDelayMicroseconds);
end;

procedure Write32(Host: PSdhciHost; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Host^.Registers + Offset)^ := Value;
  AfterWrite(Host);
end;

{ The bits of the 32-bit word holding Offset other than its own Width
  bytes, as they are now (for read-modify-write). }
function MergedWord(Host: PSdhciHost; Offset: LongWord; Width: LongWord; Value: LongWord): LongWord;
var
  Shift: LongWord;
  Mask: LongWord;
begin
  Shift := (Offset and 3) * 8;
  if Width = 1 then
    Mask := LongWord($FF) shl Shift
  else
    Mask := LongWord($FFFF) shl Shift;
  Result := (Read32(Host, Offset and not LongWord(3)) and not Mask) or ((Value shl Shift) and Mask);
end;

procedure Write16(Host: PSdhciHost; Offset: LongWord; Value: Word);
begin
  if (Host^.Quirks.Flags and QuirkRegisters32Bit) <> 0 then
    Write32(Host, Offset and not LongWord(3), MergedWord(Host, Offset, 2, Value))
  else
  begin
    FullMemoryBarrier;
    PWord(Host^.Registers + Offset)^ := Value;
    AfterWrite(Host);
  end;
end;

procedure Write8(Host: PSdhciHost; Offset: LongWord; Value: Byte);
begin
  if (Host^.Quirks.Flags and QuirkRegisters32Bit) <> 0 then
    Write32(Host, Offset and not LongWord(3), MergedWord(Host, Offset, 1, Value))
  else
  begin
    FullMemoryBarrier;
    (Host^.Registers + Offset)^ := Value;
    AfterWrite(Host);
  end;
end;

function WaitForRegister8(Host: PSdhciHost; Offset: LongWord; Mask, Expected: Byte;
  TimeoutMilliseconds: QWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds) + 1;
  while (Read8(Host, Offset) and Mask) <> Expected do
  begin
    if ClockTickCount > Deadline then
      Exit(False);
    CpuRelax;
  end;
  Result := True;
end;

function ResetLines(Host: PSdhciHost; Lines: Byte): Boolean;
begin
  Write8(Host, SdhciSoftwareReset, Lines);
  Result := WaitForRegister8(Host, SdhciSoftwareReset, Lines, 0, ResetTimeoutMilliseconds);
end;

{ --- Status ------------------------------------------------------------------ }

procedure WakeStatusWaiter(Context: Pointer);
var
  Host: PSdhciHost;
begin
  Host := PSdhciHost(Context);
  if AtomicExchange(Host^.CardChangeSeen, 0) <> 0 then
    SignalEvent(Host^.CardChanged);
  SignalEvent(Host^.StatusArrived);
end;

procedure SignalSdio(Context: Pointer);
var
  Host: PSdhciHost;
begin
  Host := PSdhciHost(Context);
  if Assigned(Host^.SdioSignal) then
    Host^.SdioSignal(Host^.SdioContext);
end;

function SdhciInterruptMask(Host: PSdhciHost): LongWord;
begin
  Result := InterruptsUsed;
  if Host^.SdioWanted and (Host^.SdioArmed <> 0) then
    Result := Result or InterruptCard;
end;

procedure WriteInterruptMask(Host: PSdhciHost; Mask: LongWord);
begin
  Write32(Host, SdhciInterruptStatusEnable, Mask);
  if Host^.UsesInterrupts then
    Write32(Host, SdhciInterruptSignalEnable, Mask)
  else
    Write32(Host, SdhciInterruptSignalEnable, 0);
end;

procedure SdhciEnableSdioInterrupt(Host: PSdhciHost; Enable: Boolean);
begin
  Host^.SdioWanted := Enable;
  if Enable then
    AtomicExchange(Host^.SdioArmed, 1)
  else
    AtomicExchange(Host^.SdioArmed, 0);
  WriteInterruptMask(Host, SdhciInterruptMask(Host));
end;

procedure HandleSdhciInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Host: PSdhciHost;
  Raw: LongWord;
  Status: LongWord;
begin
  Host := PSdhciHost(Context);
  Raw := Read32(Host, SdhciInterruptStatus);
  Status := Raw and InterruptsUsed;
  { SDIO's card interrupt is the card's level: held off until the
    worker ran the function's handler (sdhci_irq's SDHCI_INT_CARD_INT). }
  if ((Raw and InterruptCard) <> 0) and (Host^.SdioArmed <> 0) then
  begin
    AtomicExchange(Host^.SdioArmed, 0);
    WriteInterruptMask(Host, InterruptsUsed);
    QueueDeferredCall(Host^.SdioSignalCall);
  end;
  { (A shared line: nothing set means another device raised it.) }
  if Status = 0 then
    Exit;
  Write32(Host, SdhciInterruptStatus, Status);
  if (Status and (InterruptCardInsertion or InterruptCardRemoval)) <> 0 then
    AtomicOr(Host^.CardChangeSeen, 1);
  AtomicOr(Host^.Pending, Status);
  QueueDeferredCall(Host^.WakeWaiter);
end;

{ Moves new status bits into Collected. }
procedure CollectStatus(Host: PSdhciHost);
var
  Status: LongWord;
begin
  if Host^.UsesInterrupts then
    Status := LongWord(AtomicExchange(Host^.Pending, 0))
  else
  begin
    Status := Read32(Host, SdhciInterruptStatus) and InterruptsUsed;
    if Status <> 0 then
      Write32(Host, SdhciInterruptStatus, Status);
  end;
  Host^.Collected := Host^.Collected or Status;
end;

{ Waits until a bit of Mask (or an error) has been collected; returns
  the status then and takes Mask's bits (and the errors) out of
  Collected. Zero on timeout. }
function WaitForStatus(Host: PSdhciHost; Mask: LongWord; TimeoutMilliseconds: QWord): LongWord;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds) + 1;
  repeat
    CollectStatus(Host);
    if (Host^.Collected and (Mask or ErrorsAll)) <> 0 then
    begin
      Result := Host^.Collected;
      Host^.Collected := Host^.Collected and not (Mask or ErrorsAll or InterruptError);
      Exit;
    end;
    if ClockTickCount > Deadline then
      Exit(0);
    if Host^.UsesInterrupts then
      WaitForEventWithOptions(Host^.StatusArrived, 10, False)
    else
      CpuRelax;
  until False;
end;

{ Drops whatever status is left from before. }
procedure ClearStatus(Host: PSdhciHost);
begin
  CollectStatus(Host);
  Host^.Collected := 0;
end;

{ --- Setting up --------------------------------------------------------------- }

function InitializeHost(Host: PSdhciHost): Boolean;
var
  FirmwareHertz: LongWord;
  CapabilityMegahertz: LongWord;
begin
  Result := False;
  InitializeEvent(Host^.StatusArrived, EventKindSynchronization, False);
  InitializeEvent(Host^.CardChanged, EventKindSynchronization, False);
  InitializeDeferredCall(Host^.WakeWaiter, @WakeStatusWaiter, Host);
  InitializeDeferredCall(Host^.SdioSignalCall, @SignalSdio, Host);
  Host^.SdioWanted := False;
  Host^.SdioArmed := 0;
  Host^.Version := Byte(Read16(Host, SdhciHostVersion));
  Host^.Capabilities := Read32(Host, SdhciCapabilities);
  Host^.Capabilities1 := 0;
  Host^.MaximumCurrentCaps := 0;
  if Host^.Version >= SpecificationVersion300 then
    Host^.Capabilities1 := Read32(Host, SdhciCapabilities1);
  Host^.MaximumCurrentCaps := Read32(Host, SdhciMaximumCurrent);
  if not ResetLines(Host, ResetAll) then
    Exit;

  { The base clock: the firmware's word for it, else the capabilities
    (8 bits of MHz from version 3, 6 before), else the fallback. }
  Host^.BaseClockHertz := 0;
  if ((Host^.Quirks.Flags and QuirkClockFromFirmware) <> 0) and
     QueryClockRate(Host^.Quirks.FirmwareClockId, FirmwareHertz) then
    Host^.BaseClockHertz := FirmwareHertz;
  if Host^.BaseClockHertz = 0 then
  begin
    CapabilityMegahertz := (Host^.Capabilities shr CapabilityBaseClockShift) and $FF;
    if Host^.Version < SpecificationVersion300 then
      CapabilityMegahertz := CapabilityMegahertz and $3F;
    Host^.BaseClockHertz := CapabilityMegahertz * 1000000;
  end;
  if Host^.BaseClockHertz = 0 then
    Host^.BaseClockHertz := Host^.Quirks.FallbackClockHertz;
  if Host^.BaseClockHertz = 0 then
    Exit;

  { How data moves: ADMA2 through the bounce buffer where possible. }
  if (Host^.Quirks.Flags and QuirkDmaBelow1GiB) <> 0 then
    LimitDmaBusAddresses(Host^.Dma, QWord(1) shl 30);
  { 32-bit descriptors carry 32-bit addresses. }
  LimitDmaBusAddresses(Host^.Dma, QWord(1) shl 32);
  Host^.UsesAdma := ((Host^.Capabilities and CapabilityAdma2) <> 0) and
    ((Host^.Quirks.Flags and QuirkNoDma) = 0) and not KernelOptionIsSet(OptionSdhciPio);
  if Host^.UsesAdma then
    Host^.UsesAdma := AllocateDmaBuffer(Host^.Dma, SdhciBounceBytes, DmaStreaming, Host^.Bounce) and
      AllocateDmaBuffer(Host^.Dma, AdmaTableBytes, DmaShared, Host^.AdmaTable);
  Result := True;
end;

procedure FreeHostBuffers(Host: PSdhciHost);
begin
  FreeDmaBuffer(Host^.Bounce);
  FreeDmaBuffer(Host^.AdmaTable);
  Host^.UsesAdma := False;
end;

{ --- For Drivers.Sdhci.CardPower, Commands and Uhs ------------------------------- }

function SdhciRead8(Host: PSdhciHost; Offset: LongWord): Byte;
begin
  Result := Read8(Host, Offset);
end;

function SdhciRead16(Host: PSdhciHost; Offset: LongWord): Word;
begin
  Result := Read16(Host, Offset);
end;

function SdhciRead32(Host: PSdhciHost; Offset: LongWord): LongWord;
begin
  Result := Read32(Host, Offset);
end;

procedure SdhciWrite8(Host: PSdhciHost; Offset: LongWord; Value: Byte);
begin
  Write8(Host, Offset, Value);
end;

procedure SdhciWrite16(Host: PSdhciHost; Offset: LongWord; Value: Word);
begin
  Write16(Host, Offset, Value);
end;

procedure SdhciWrite32(Host: PSdhciHost; Offset: LongWord; Value: LongWord);
begin
  Write32(Host, Offset, Value);
end;

function SdhciResetLines(Host: PSdhciHost; Lines: Byte): Boolean;
begin
  Result := ResetLines(Host, Lines);
end;

procedure SdhciStallMicroseconds(Microseconds: QWord);
begin
  StallMicroseconds(Microseconds);
end;

procedure SdhciClearStatus(Host: PSdhciHost);
begin
  ClearStatus(Host);
end;

function SdhciWaitForStatus(Host: PSdhciHost; Mask: LongWord; TimeoutMilliseconds: QWord): LongWord;
begin
  Result := WaitForStatus(Host, Mask, TimeoutMilliseconds);
end;

end.
