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
  SD cards as disks: the "sdhci" driver.

  SD host controllers are found
    - on PCI: class 08h, subclass 05h (programming interface 0 or 1),
      the first slot (its BAR from the slot information register),
      interrupts by MSI if the controller has it, else its line
      (QEMU's sdhci-pci);
    - as ACPI platform devices: the Raspberry Pi 4's EMMC2 (BRCME88C,
      the SD card slot) and its Arasan controller (BCM2847, usually
      wired to the Wi-Fi chip, but the firmware can route the SD card to
      it), with their quirks (Drivers.Sdhci.Host): the base clock from
      the VideoCore firmware, no card detect, DMA only below 1 GiB
      without a _DMA saying more (EMMC2); 32-bit register writes with a
      pause after each, no DMA, no high speed bit, 3.3 V (Arasan);
    - as device tree platform devices: the Raspberry Pi 5's SD card slot
      (brcm,bcm2712-sdhci, Drivers.Sdhci.Bcm2712: its cfg block set for
      SD and presence forced, the card taken as present, the base clock
      from the capabilities or the tree's clock).

  Each slot is an mmc host (Drivers.Sdhci.MmcOperations, sdhci_ops) of
  the mmc core: the card in it is found by the core (Drivers.Mmc.Rescan:
  an SD card, Drivers.Mmc.SdCard, or an MMC or eMMC, Drivers.Mmc.MmcCard)
  and becomes a whole disk of 512-byte blocks
  through the mmc block driver (Drivers.Mmc.Block; disk0, disk1, ...;
  partitions and file systems follow as for any disk). Requests run in
  the caller's thread, one at a time per slot (the host claimed);
  flushes have nothing to do (SD cards write through).

  Intel's functions (Drivers.Sdhci.PciSlots, sdhci-pci-core.c's fixes)
  say what their slot is: an eMMC function is non-removable with 8-bit
  data and a reset line, an SDIO one non-removable, an SD one a card
  slot; all take Intel's clock, power and timing fixes.

  When the card is looked for (mmc_rescan): a non-removable slot once,
  as the host starts - one line in the log if nothing answered (an eMMC
  function with no eMMC wired to it, as on a laptop that stores to
  NVMe), and never again. A removable slot then and on each change of
  its card detect: a card inserted or removed raises an interrupt (or
  is noticed by a quiet look once a second without one) that wakes the
  slot's thread: a removed card's disk fails its requests and goes away
  (Io.DiskArrival), an inserted one is brought up and arrives; a card
  that does not come up is reported once and left until it is taken
  out and put in again.

  The PCI and ACPI drivers (sdhci, sdhci-platform) can stop and start
  again (docs/architecture/stop-and-start.md): the slot's thread ends,
  the request running finishes (the disk's gate holds the next), the
  card is powered down, the controller reset, its interrupt
  disconnected and everything it took given back; started again the
  card is brought up again and its disk (parked meanwhile) comes back
  with its partitions and volumes. A card changed while stopped (its
  CID differs) is a new disk, and the parked one fails. The device tree's
  slot (sdhci-brcmstb, the Pi 5's) does the same, and its removal puts
  the cfg block set up by PrepareBcm2712Slot back as it was found.
}
unit Drivers.Sdhci;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of SD host controllers on PCI (class 08:05, interfaces 0
  and 1); each slot's card becomes a disk. }
procedure RegisterSdhciDriver;
{ The driver of a device tree's SD hosts (sdhci-brcmstb, the Pi 5's
  brcm,bcm2712-sdhci), registered after the PCI one: each start brings
  the slot and its card up; a slot that holds an SDIO device (the
  Wi-Fi's) is declined. }
procedure RegisterDeviceTreeSdhciDriver;
{ Starts the ACPI namespace's ones (the Pi 3/4's under UEFI) and the
  cards in them; returns how many cards became disks. }
function StartPlatformSdhciControllers: Integer;
{ The same, for the start stage after the I/O system's drivers. }
procedure StartSdhciPlatformControllers;

implementation

uses
  Io.AcpiPlatformDrivers,
  Io.DriverRecords,
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Processes.Thread,
  Io.Manager,
  Io.BlockDevice,
  Io.DiskArrival,
  Io.Pci,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.Dma,
  Drivers.Sdhci.Registers,
  Drivers.Sdhci.Host,
  Drivers.Sdhci.CardPower,
  Drivers.Sdhci.MmcOperations,
  Drivers.Sdhci.IntelDsm,
  Drivers.Mmc.Commands,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard,
  Drivers.Mmc.Rescan,
  Drivers.Mmc.Block,
  Drivers.Sdhci.PciSlots,
  Drivers.Sdhci.Bcm2712,
  Io.MemoryCards,
  Drivers.VideoCoreMailbox,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Kernel.DeferredCalls,
  Objects.Manager,
  Io.InterruptRouting,
  Firmware.LegacyIrqOverrides,
  Io.DeviceManager,
  Io.PciBus,
  Io.DeviceTreeMatching,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Drivers.Mmc.Sdio,
  Drivers.Mmc.SdioBus,
  Drivers.Mmc.SdioInterrupts,
  Drivers.Mmc.SlotPower;

const
  PciClassBaseSystem = $08;
  PciSubclassSdHost = $05;
  { The slot information register: the first slot's BAR in bits 0-2. }
  PciSlotInformation = $40;

  CardSettleMilliseconds = 100;
  CardWatchMilliseconds = 1000;

  { The Raspberry Pi's EMMC2 base clock if the firmware does not say. }
  Emmc2FallbackClockHertz = 100000000;

type
  PSdSlot = ^TSdSlot;

  TSdSlot = record
    Host: TSdhciHost;
    { How it was found. }
    Pci: PPciDevice;
    Platform: PPlatformDevice;
    { The slot as an mmc host (Drivers.Sdhci.MmcOperations); claimed
      while a request or card change runs. }
    Mmc: TMmcHost;
    { Its card's disk, while it is in the slot. }
    Disk: PMmcDisk;
    { Its registers' mapping. }
    RegistersBytes: QWord;
    { What the PCI function is (Drivers.Sdhci.PciSlots). }
    Fixes: TSdhciPciSlotFixes;
    { The card detect as the watcher last saw it. }
    CardWasPresent: Boolean;
    { The card watching thread: running, asked to end, ended. }
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    WatcherEnded: TEvent;
    { The BCM2712's cfg block, set up for SD (put back on removal). }
    Bcm2712: TBcm2712SlotConfig;
    { An SDIO slot (a device below it in the tree: the Pi 5's Wi-Fi):
      its card while up, the card's supply and power sequence. }
    IsSdioSlot: Boolean;
    Sdio: PSdioCard;
    SdioPower: TMmcSlotPower;
    { Its device node (PCI slots; nil for the platform's) and its card
      host in the mmc classes (Io.MemoryCards). }
    Node: PDeviceNode;
    CardHost: PCardHost;
  end;

{ --- Cards ------------------------------------------------------------------- }

procedure WriteSlotName(Slot: PSdSlot);
begin
  if Slot^.Pci <> nil then
  begin
    DebugWriteHex(Slot^.Pci^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Slot^.Pci^.DeviceId, 4);
    if Slot^.Fixes.Kind <> PciSlotGeneric then
    begin
      DebugWrite(' (');
      DebugWrite(Slot^.Fixes.Family);
      DebugWrite(' ');
      DebugWrite(PciSlotKindText(Slot^.Fixes.Kind));
      DebugWrite(')');
    end;
  end
  else
  begin
    DebugWrite(@Slot^.Platform^.Path[0]);
    if Slot^.Platform^.DeviceTreeNode = NoDeviceTreeNode then
      DebugWrite(' (ACPI ')
    else
      DebugWrite(' (DT ');
    DebugWrite(@Slot^.Platform^.HardwareId[0]);
    DebugWrite(')');
  end;
end;

procedure ReportCard(Slot: PSdSlot; Disk: PMmcDisk);
var
  Host: PSdhciHost;
begin
  Host := @Slot^.Host;
  DebugBeginMessage;
  DebugWriteTag('sdhci');
  DebugWrite(@Disk^.BlockDevice^.Name[0]);
  DebugWrite(': ');
  DebugWrite(MmcCardKindText(Disk^.Card));
  DebugWrite(' card "');
  DebugWrite(@Disk^.Card.ProductName[0]);
  DebugWrite('", ');
  DebugWriteDecimal(Disk^.Card.BlockCount div 2048);
  DebugWrite(' MiB, on ');
  WriteSlotName(Slot);
  DebugWrite(' (SDHCI ');
  DebugWriteDecimal(Host^.Version + 1);
  DebugWrite('.00), ');
  if Host^.UsesAdma then
    DebugWrite('ADMA2')
  else
    DebugWrite('PIO');
  if Disk^.Card.EightBitBus then
    DebugWrite(', 8-bit')
  else if Disk^.Card.FourBitBus then
    DebugWrite(', 4-bit')
  else
    DebugWrite(', 1-bit');
  if Disk^.Card.Timing >= MmcTimingUhsSdr12 then
  begin
    DebugWrite(' ');
    DebugWrite(MmcTimingText(Disk^.Card.Timing));
  end
  else if Disk^.Card.HighSpeed then
    DebugWrite(' high speed');
  DebugWrite(' at ');
  DebugWriteDecimal(Host^.ClockHertz div 1000000);
  DebugWrite(' MHz, ');
  if Host^.UsesInterrupts then
    DebugWrite('interrupts')
  else
    DebugWrite('polled');
  if not Host^.Dma.Coherent then
  begin
    DebugWrite(', ');
    DebugWrite(DmaCoherenceText(Host^.Dma));
  end;
  if Disk^.BlockDevice^.WriteProtected then
    DebugWrite(', write protected');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportNoCard(Slot: PSdSlot; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('sdhci');
  DebugWrite('Slot on ');
  WriteSlotName(Slot);
  DebugWrite(': ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

function SlotIsRemovable(Slot: PSdSlot): Boolean;
begin
  Result := (Slot^.Mmc.Capabilities and MmcCapNonRemovable) = 0;
end;

{ One line: why no card came up, each kind tried. }
procedure ReportAttachFailure(Slot: PSdSlot; constref Failure: TMmcAttachFailure);
begin
  DebugBeginMessage;
  DebugWriteTag('sdhci');
  DebugWrite('Slot on ');
  WriteSlotName(Slot);
  if SlotIsRemovable(Slot) then
    DebugWrite(': the card did not come up (')
  else
    DebugWrite(': no card came up (');
  if Failure.Power <> nil then
  begin
    DebugWrite('power: ');
    DebugWrite(Failure.Power);
  end
  else
  begin
    if Failure.Sdio <> nil then
    begin
      DebugWrite('SDIO: ');
      DebugWrite(Failure.Sdio);
      DebugWrite('; ');
    end;
    DebugWrite('SD: ');
    DebugWrite(Failure.Sd);
    DebugWrite('; MMC: ');
    DebugWrite(Failure.Mmc);
  end;
  { What the host offered: its capabilities and voltage windows. }
  DebugWrite('; capabilities 0x');
  DebugWriteHex(Slot^.Host.Capabilities, 8);
  DebugWrite(', ocr_avail 0x');
  DebugWriteHex(Slot^.Mmc.OcrAvailable, 8);
  if SlotIsRemovable(Slot) then
    DebugWriteLine('); tried again when a card is put in')
  else
    DebugWriteLine('); a non-removable slot is not looked at again');
  DebugEndMessage;
end;

{ Brings up the card in the slot and makes it a disk (registered, not
  announced); Quiet: an empty slot is not reported. Caller holds the
  slot's lock. }
function BringUpCard(Slot: PSdSlot; Quiet: Boolean): PMmcDisk;
var
  Card: TMmcCard;
  Failure: TMmcAttachFailure;
  Register: array[0..15] of Byte;
begin
  Result := nil;
  if not MmcCardIsPresent(@Slot^.Mmc) then
  begin
    if not Quiet then
      ReportNoCard(Slot, 'no card');
    Exit;
  end;
  if not MmcAttachCard(@Slot^.Mmc, Card, Failure) then
  begin
    ReportAttachFailure(Slot, Failure);
    Exit;
  end;
  MmcRegisterBytes(Card.Cid, Register);
  AddNodeRecord(DriverRecordSdCid, Slot^.Node, 'card', Card.Rca, @Register[0], SizeOf(Register));
  MmcRegisterBytes(Card.Csd, Register);
  AddNodeRecord(DriverRecordSdCsd, Slot^.Node, 'card', Card.Rca, @Register[0], SizeOf(Register));
  if not Card.IsMmc then
    AddNodeRecord(DriverRecordSdScr, Slot^.Node, 'card', Card.Rca, @Card.Scr[0], SizeOf(Card.Scr));
  Result := MmcCreateDisk(@Slot^.Mmc, Card, Slot^.CardHost);
  if Result <> nil then
    ReportCard(Slot, Result);
end;

{ --- SDIO ---------------------------------------------------------------------- }

procedure SignalSlotSdio(Context: Pointer);
begin
  SdioSignalInterrupt(PSdioCard(Context));
end;

procedure SetSlotSupply(Context: Pointer; Enable: Boolean);
begin
  SetMmcSlotSupply(PMmcSlotPower(Context), Enable);
end;

{ The SDIO card in the slot brought up (mmc_attach_sdio) and offered to
  the function drivers (Drivers.Mmc.SdioBus); the host released. True
  if it came up. }
function BringUpSdioCard(Slot: PSdSlot): Boolean;
var
  Card: TMmcCard;
  Failure: TMmcAttachFailure;
  IsSdio: Boolean;
  Sdio: PSdioCard;
  Taken: Integer;
begin
  Result := False;
  Sdio := PSdioCard(AllocateZeroedKernelMemory(SizeOf(TSdioCard)));
  if Sdio = nil then
    Exit;
  ClaimMmcHost(@Slot^.Mmc);
  if not MmcAttachAnyCard(@Slot^.Mmc, Card, Sdio, IsSdio, Failure) or not IsSdio then
  begin
    if IsSdio = False then
      MmcPowerOff(@Slot^.Mmc);
    ReleaseMmcHost(@Slot^.Mmc);
    ReportAttachFailure(Slot, Failure);
    FreeKernelMemory(Sdio);
    Exit;
  end;
  Slot^.Sdio := Sdio;
  SetUpSdhciSdio(@Slot^.Host, @Slot^.Mmc, @SignalSlotSdio, Sdio);
  ReleaseMmcHost(@Slot^.Mmc);
  StartSdioInterruptWorker(Sdio);
  DebugBeginMessage;
  DebugWriteTag('sdhci');
  WriteSlotName(Slot);
  DebugWrite(': SDIO card ');
  DebugWriteHex(Sdio^.CisVendor, 4);
  DebugWrite(':');
  DebugWriteHex(Sdio^.CisDevice, 4);
  DebugWrite(', ');
  DebugWriteDecimal(Sdio^.FunctionCount);
  DebugWrite(' functions, CCCR ');
  DebugWriteDecimal(Sdio^.Cccr.CccrVersion);
  DebugWrite(' SDIO ');
  DebugWriteDecimal(Sdio^.Cccr.SdioVersion);
  DebugWrite(', ');
  DebugWriteDecimal(Slot^.Mmc.ActualHertz div 1000000);
  if Sdio^.InHighSpeed then
    DebugWrite(' MHz high speed')
  else
    DebugWrite(' MHz');
  if Sdio^.FourBitBus then
    DebugWrite(', 4-bit');
  if Slot^.Mmc.EnableSdioInterrupt <> nil then
    DebugWriteLine(', card interrupt')
  else
    DebugWriteLine(', interrupt polled');
  DebugEndMessage;
  { SDIO slots are the platform's (the BCM2712's): the functions' nodes
    go below its device node. }
  Taken := AddSdioCard(Sdio, Slot^.Platform^.DeviceTreeNode, PDeviceNode(Slot^.Platform^.DeviceNode));
  if Taken = 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('sdhci');
    WriteSlotName(Slot);
    DebugWriteLine(': no driver took the SDIO card''s functions');
    DebugEndMessage;
  end;
  Result := True;
end;

{ The function drivers' removes, the interrupt worker ended, the card
  powered off (its supply too). }
procedure TakeSdioCardAway(Slot: PSdSlot);
var
  Sdio: PSdioCard;
begin
  Sdio := Slot^.Sdio;
  if Sdio = nil then
    Exit;
  RemoveSdioCard(Sdio);
  ClaimMmcHost(@Slot^.Mmc);
  MmcRemoveSdio(Sdio);
  ReleaseMmcHost(@Slot^.Mmc);
  StopSdioInterruptWorker(Sdio);
  ClaimMmcHost(@Slot^.Mmc);
  MmcPowerOff(@Slot^.Mmc);
  ReleaseMmcHost(@Slot^.Mmc);
  Slot^.Mmc.EnableSdioInterrupt := nil;
  Slot^.Sdio := nil;
  { The worker may still hold it if it did not end. }
  if Sdio^.WorkerContext = nil then
    FreeKernelMemory(Sdio);
end;

{ --- Card detect -------------------------------------------------------------- }

procedure TakeCardAway(Slot: PSdSlot);
var
  Disk: PMmcDisk;
begin
  ClaimMmcHost(@Slot^.Mmc);
  Disk := Slot^.Disk;
  Slot^.Disk := nil;
  MmcDiskIsGone(Disk);
  MmcPowerOff(@Slot^.Mmc);
  ReleaseMmcHost(@Slot^.Mmc);
  if Disk = nil then
    Exit;
  UnregisterMemoryCard(Slot^.CardHost);
  ReportNoCard(Slot, 'card removed');
  { The disk record stays: the block cache and file systems may hold it. }
  AnnounceDiskRemoval(Disk^.BlockDevice);
end;

procedure TakeCardIn(Slot: PSdSlot);
var
  Disk: PMmcDisk;
begin
  ClaimMmcHost(@Slot^.Mmc);
  Disk := BringUpCard(Slot, True);
  Slot^.Disk := Disk;
  ReleaseMmcHost(@Slot^.Mmc);
  if Disk <> nil then
    AnnounceDiskArrival(Disk^.BlockDevice);
end;

{ The slot's thread (a removable slot's): follows its card detect.
  Only a change is acted on (mmc_detect_change, then mmc_rescan): a
  card put in is looked for once, one taken out has its disk go. }
procedure WatchSlot(Context: Pointer);
var
  Slot: PSdSlot;
  Present: Boolean;
begin
  Slot := PSdSlot(Context);
  while not Slot^.WatcherStopping do
  begin
    WaitForEventWithOptions(Slot^.Host.CardChanged, CardWatchMilliseconds, False);
    if Slot^.WatcherStopping then
      Break;
    if MmcCardIsPresent(@Slot^.Mmc) = Slot^.CardWasPresent then
      Continue;
    SleepMilliseconds(CardSettleMilliseconds);
    Present := MmcCardIsPresent(@Slot^.Mmc);
    if Present = Slot^.CardWasPresent then
      Continue;
    Slot^.CardWasPresent := Present;
    if Present then
    begin
      if Slot^.Disk = nil then
        TakeCardIn(Slot);
    end
    else if Slot^.Disk <> nil then
      TakeCardAway(Slot);
  end;
  SignalEvent(Slot^.WatcherEnded);
end;

{ --- Controllers -------------------------------------------------------------- }

{ MSI or the line on PCI, the _CRS interrupt of a platform device;
  False if the slot is to be polled. }
function ConnectSlotInterrupt(Slot: PSdSlot): Boolean;
begin
  if Slot^.Pci <> nil then
    Result := (ConnectPciInterrupt(Slot^.Pci, @HandleSdhciInterrupt, @Slot^.Host) <> PciInterruptNone) or
      ConnectPciLineInterrupt(Slot^.Pci, @HandleSdhciInterrupt, @Slot^.Host)
  else
    Result := ConnectPlatformInterrupt(Slot^.Platform, 0, @HandleSdhciInterrupt, @Slot^.Host);
end;

{ Sets the slot's host up (registers mapped, quirks and Dma filled in),
  connects its interrupt and brings up its card. True if a card became
  a disk. }
function StartSlot(Slot: PSdSlot): Boolean;
begin
  Result := False;
  if Slot^.CardHost = nil then
  begin
    if Slot^.Pci <> nil then
      Slot^.CardHost := RegisterCardHost(Slot^.Node, 'sdhci-pci')
    else if PlatformDeviceHasId(Slot^.Platform, 'brcm,bcm2712-sdhci') then
      Slot^.CardHost := RegisterCardHost(Slot^.Node, 'sdhci-brcmstb')
    else
      Slot^.CardHost := RegisterCardHost(Slot^.Node, 'sdhci-iproc');
  end;
  InitializeMmcHost(@Slot^.Mmc);
  InitializeEvent(Slot^.WatcherEnded, EventKindNotification, False);
  if not InitializeHost(@Slot^.Host) then
  begin
    ReportNoCard(Slot, 'the controller did not reset, or has no base clock');
    Exit;
  end;
  SetUpSdhciMmcHost(@Slot^.Host, @Slot^.Mmc);
  { The kind of slot (byt_emmc_probe_slot and the others). }
  Slot^.Mmc.Capabilities := Slot^.Mmc.Capabilities or Slot^.Fixes.MmcCapabilities;
  Slot^.Host.UsesInterrupts := ConnectSlotInterrupt(Slot);
  if Slot^.IsSdioSlot then
  begin
    { mmc-pwrseq and the vmmc regulator (the Pi 5's WL_ON). }
    Slot^.Host.SupplyRoutine := @SetSlotSupply;
    Slot^.Host.SupplyContext := @Slot^.SdioPower;
    Slot^.Mmc.PowerSequence := @RunMmcSlotPowerSequence;
    Slot^.Mmc.PowerSequenceContext := @Slot^.SdioPower;
    Slot^.WatcherStopping := False;
    Exit(BringUpSdioCard(Slot));
  end;
  ClaimMmcHost(@Slot^.Mmc);
  Slot^.CardWasPresent := MmcCardIsPresent(@Slot^.Mmc);
  Slot^.Disk := BringUpCard(Slot, False);
  ReleaseMmcHost(@Slot^.Mmc);
  Result := Slot^.Disk <> nil;
  { After boot (a restart): its disk back, as a hot plugged disk. }
  if Result and DiskArrivalIsEnabled then
    AnnounceDiskArrival(Slot^.Disk^.BlockDevice);
  { A non-removable slot is looked at once (mmc_rescan's rescan_entered). }
  Slot^.WatcherStopping := False;
  if ((Slot^.Host.Quirks.Flags and QuirkBrokenCardDetect) = 0) and SlotIsRemovable(Slot) then
    Slot^.HasWatcher := CreateSystemThread(@WatchSlot, Slot, DefaultThreadPriority + 4, 'SdCards', False) <> nil;
end;

{ --- Stopping ---------------------------------------------------------------- }

const
  WatcherEndMilliseconds = 5000;

var
  { Every slot started, for the platform driver's stop (found by its
    device). }
  Slots: array[0..7] of PSdSlot;

procedure ListSlot(Slot: PSdSlot);
var
  Index: Integer;
begin
  for Index := 0 to High(Slots) do
    if Slots[Index] = nil then
    begin
      Slots[Index] := Slot;
      Exit;
    end;
end;

procedure UnlistSlot(Slot: PSdSlot);
var
  Index: Integer;
begin
  for Index := 0 to High(Slots) do
    if Slots[Index] = Slot then
      Slots[Index] := nil;
end;

function SlotOfPlatform(Device: PPlatformDevice): PSdSlot;
var
  Index: Integer;
begin
  for Index := 0 to High(Slots) do
    if (Slots[Index] <> nil) and (Slots[Index]^.Platform = Device) then
      Exit(Slots[Index]);
  Result := nil;
end;

procedure DisconnectSlotInterrupt(Slot: PSdSlot);
var
  Programming: TInterruptProgramming;
begin
  if not Slot^.Host.UsesInterrupts then
    Exit;
  if Slot^.Pci <> nil then
    DisconnectPciInterrupt(Slot^.Pci, @HandleSdhciInterrupt, @Slot^.Host)
  else if PlatformInterruptProgramming(Slot^.Platform, 0, Programming) then
    DisconnectGlobalInterrupt(Programming.GlobalInterrupt, @HandleSdhciInterrupt, @Slot^.Host);
  Slot^.Host.UsesInterrupts := False;
end;

{ The thread ended, the running request finished, the card down, the
  controller reset, its interrupt gone. }
function StopSlot(Slot: PSdSlot): Boolean;
begin
  if Slot^.HasWatcher then
  begin
    Slot^.WatcherStopping := True;
    SignalEvent(Slot^.Host.CardChanged);
    if WaitForEventWithOptions(Slot^.WatcherEnded, WatcherEndMilliseconds, False) <> WaitSignaled then
      Exit(False);
    Slot^.HasWatcher := False;
  end;
  TakeSdioCardAway(Slot);
  ClaimMmcHost(@Slot^.Mmc);
  MmcDiskIsGone(Slot^.Disk);
  ShutDownHost(@Slot^.Host);
  ReleaseMmcHost(@Slot^.Mmc);
  DisconnectSlotInterrupt(Slot);
  CancelDeferredCall(Slot^.Host.WakeWaiter);
  CancelDeferredCall(Slot^.Host.SdioSignalCall);
  Result := True;
end;

{ What it took: its disk's device (the block device is the block
  class's, parked), its DMA buffers, registers and record. }
procedure FreeSlot(Slot: PSdSlot);
begin
  UnlistSlot(Slot);
  UnregisterCardHost(Slot^.CardHost);
  Slot^.CardHost := nil;
  MmcFreeDisk(Slot^.Disk);
  Slot^.Disk := nil;
  FreeHostBuffers(@Slot^.Host);
  if Slot^.Host.Registers <> nil then
    UnmapDeviceMemory(Slot^.Host.Registers, Slot^.RegistersBytes);
  RestoreBcm2712Slot(Slot^.Bcm2712);
  FreeKernelMemory(Slot);
end;

function StopPciSlot(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := (Node^.DriverContext = nil) or StopSlot(PSdSlot(Node^.DriverContext));
end;

procedure RemovePciSlot(Node: PDeviceNode);
begin
  if Node^.DriverContext <> nil then
    FreeSlot(PSdSlot(Node^.DriverContext));
  Node^.DriverContext := nil;
end;

function StopPlatformSlot(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Slot: PSdSlot;
begin
  Slot := SlotOfPlatform(Device);
  Result := (Slot = nil) or StopSlot(Slot);
end;

procedure RemovePlatformSlot(Device: PPlatformDevice; Node: PDeviceNode);
var
  Slot: PSdSlot;
begin
  Slot := SlotOfPlatform(Device);
  if Slot <> nil then
    FreeSlot(Slot);
end;

{ True if a card became a disk; Taken if the slot is this driver's
  (with or without a card). }
function StartPciSlot(Node: PDeviceNode; Pci: PPciDevice; out Taken: Boolean): Boolean;
var
  Slot: PSdSlot;
  Bar: TPciBar;
  BarIndex: Integer;
begin
  Result := False;
  Taken := False;
  BarIndex := PciRead8(Pci, PciSlotInformation) and 7;
  if (BarIndex > 5) or not PciReadBar(Pci, BarIndex, Bar) or Bar.IsIoPort or
     (Bar.SizeInBytes < SdhciRegisterSpan) then
    Exit;
  Slot := PSdSlot(AllocateZeroedKernelMemory(SizeOf(TSdSlot)));
  if Slot = nil then
    Exit;
  Slot^.Pci := Pci;
  Slot^.Node := Node;
  PciEnableDevice(Pci, True);
  Slot^.RegistersBytes := SdhciRegisterSpan;
  Slot^.Host.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, SdhciRegisterSpan));
  if Slot^.Host.Registers = nil then
  begin
    FreeKernelMemory(Slot);
    Exit;
  end;
  GetPciFunctionDmaAttributes(Pci, Slot^.Host.Dma);
  FindPciSlotFixes(Pci^.VendorId, Pci^.DeviceId, Slot^.Fixes);
  Slot^.Host.Quirks.Flags := Slot^.Host.Quirks.Flags or Slot^.Fixes.QuirkFlags;
  { Intel's slots: their _DSM for the signal voltage (intel_dsm_init). }
  if Slot^.Fixes.Kind <> PciSlotGeneric then
    FindIntelDsm(@Slot^.Host, Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
  Taken := True;
  if Node <> nil then
    Node^.DriverContext := Slot;
  ListSlot(Slot);
  Result := StartSlot(Slot);
end;

var
  { Cards the platform probe brought up, for the caller. }
  PlatformCardsFound: Integer;

{ The quirks of the platform devices this driver takes. }
procedure SetPlatformQuirks(Device: PPlatformDevice; Slot: PSdSlot; var Quirks: TSdhciQuirks);
var
  TreeClockHertz: LongWord;
begin
  if PlatformDeviceHasId(Device, 'brcm,bcm2712-sdhci') then
  begin
    PrepareBcm2712Slot(Device, not Slot^.IsSdioSlot, TreeClockHertz, Slot^.Bcm2712);
    Quirks.Flags := QuirkBrokenCardDetect;
    Quirks.FallbackClockHertz := TreeClockHertz;
  end
  else if PlatformDeviceHasId(Device, 'BRCME88C') then
  begin
    Quirks.Flags := QuirkBrokenCardDetect or QuirkClockFromFirmware;
    if not Device^.HasDmaObject then
      Quirks.Flags := Quirks.Flags or QuirkDmaBelow1GiB;
    Quirks.FirmwareClockId := FirmwareClockEmmc2;
    Quirks.FallbackClockHertz := Emmc2FallbackClockHertz;
  end
  else if PlatformDeviceHasId(Device, 'BCM2847') then
  begin
    Quirks.Flags := QuirkRegisters32Bit or QuirkWriteDelay or QuirkBrokenCardDetect or QuirkNoHighSpeedBit or
      QuirkNoDma or QuirkVoltage33Only or QuirkClockFromFirmware;
    Quirks.FirmwareClockId := FirmwareClockEmmc;
  end;
end;

function ProbePlatformSlot(Device: PPlatformDevice): Boolean;
var
  Slot: PSdSlot;
  Length: QWord;
  Missing: PChar;
begin
  Result := False;
  Slot := PSdSlot(AllocateZeroedKernelMemory(SizeOf(TSdSlot)));
  if Slot = nil then
    Exit;
  Slot^.Platform := Device;
  Slot^.IsSdioSlot := PlatformDeviceHasId(Device, 'brcm,bcm2712-sdhci') and Bcm2712SlotHoldsSdioDevice(Device);
  if Slot^.IsSdioSlot and not PrepareMmcSlotPower(Device^.DeviceTreeNode, Slot^.SdioPower, Missing) then
  begin
    DebugBeginMessage;
    DebugWriteTag('sdhci');
    DebugWrite(@Device^.Path[0]);
    DebugWrite(': ');
    DebugWrite(Missing);
    DebugWriteLine(' has no driver: the SDIO card is not powered');
    DebugEndMessage;
  end;
  Slot^.Host.Registers := PByte(MapPlatformMemory(Device, 0, Length));
  Slot^.RegistersBytes := Length;
  if (Slot^.Host.Registers = nil) or (Length < SdhciRegisterSpan) then
  begin
    if Slot^.Host.Registers <> nil then
      UnmapDeviceMemory(Slot^.Host.Registers, Length);
    FreeKernelMemory(Slot);
    Exit;
  end;
  Slot^.Host.Dma := Device^.Dma;
  SetPlatformQuirks(Device, Slot, Slot^.Host.Quirks);
  { No control of these slots' IO line supply here (Linux's vqmmc
    regulator): no 1.8 V signalling, no UHS-I. }
  Slot^.Host.Quirks.Flags := Slot^.Host.Quirks.Flags or QuirkNoOneEightVolt;
  ListSlot(Slot);
  if StartSlot(Slot) then
    Inc(PlatformCardsFound);
  { Taken even without a card: the slot is this driver's. }
  Result := True;
end;

const
  PlatformSlotIds: array[0..2] of PChar = ('BRCME88C', 'BCM2847', nil);
  DeviceTreeSlotIds: array[0..0] of PChar = ('brcm,bcm2712-sdhci');
  PlatformSlotDriver: TPlatformDriver = (
    Name: 'sdhci';
    Ids: @PlatformSlotIds[0];
    Probe: @ProbePlatformSlot);

var
  SdhciMatches: array[0..2] of TDeviceMatch;
  SdhciDescription: TDriverDescription;
  DeviceTreeSlotMatches: array[0..1] of TDeviceMatch;
  DeviceTreeSlotDescription: TDriverDescription;

function StartDeviceTreeSlot(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
begin
  Device := Io.DeviceTreeBus.PlatformDeviceOfNode(Node);
  Result := StartWithPlatformProbe(Node, @ProbePlatformSlot, 'its registers are missing or too short');
end;

function StopDeviceTreeSlot(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PPlatformDevice;
begin
  Device := Io.DeviceTreeBus.PlatformDeviceOfNode(Node);
  Result := (Device = nil) or StopPlatformSlot(Device, Node, Reason);
end;

procedure RemoveDeviceTreeSlot(Node: PDeviceNode);
var
  Device: PPlatformDevice;
begin
  Device := Io.DeviceTreeBus.PlatformDeviceOfNode(Node);
  if Device <> nil then
    RemovePlatformSlot(Device, Node);
  NoteDeviceLetGo(Node);
end;

procedure RegisterDeviceTreeSdhciDriver;
begin
  FillCompatibleMatches(DeviceTreeSlotMatches, DeviceTreeSlotIds);
  RegisterDeviceTreeDriver(DeviceTreeSlotDescription, 'sdhci-brcmstb', @DeviceTreeSlotMatches[0],
    DeviceServiceIoSystem, @StartDeviceTreeSlot);
  { docs/architecture/stop-and-start.md }
  DeviceTreeSlotDescription.StopDevice := @StopDeviceTreeSlot;
  DeviceTreeSlotDescription.RemoveDevice := @RemoveDeviceTreeSlot;
end;

function StartSdhciDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Taken: Boolean;
begin
  StartPciSlot(Node, PciOfNode(Node), Taken);
  if Taken then
    Exit(DeviceStartOk);
  SetNodeReason(Node, 'no usable register BAR');
  Result := DeviceStartFailed;
end;

procedure RegisterSdhciDriver;
begin
  SdhciMatches[0] := PciClassMatch(MatchAny, (LongWord(PciClassBaseSystem) shl 16) or
    (LongWord(PciSubclassSdHost) shl 8), $FFFFFF, nil);
  SdhciMatches[1] := PciClassMatch(MatchAny, (LongWord(PciClassBaseSystem) shl 16) or
    (LongWord(PciSubclassSdHost) shl 8) or 1, $FFFFFF, nil);
  SdhciMatches[2] := EndOfMatches;
  RegisterPciDriver(SdhciDescription, 'sdhci', @SdhciMatches[0], DeviceServiceIoSystem, @StartSdhciDevice);
  SdhciDescription.StopDevice := @StopPciSlot;
  SdhciDescription.RemoveDevice := @RemovePciSlot;
  { The Pi 4's ACPI SD hosts (BRCME88C, BCM2847). }
  RegisterAcpiPlatformDriver(PlatformSlotDriver, 'sdhci-platform', DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(PlatformSlotDriver, @StopPlatformSlot, @RemovePlatformSlot, nil, nil);
end;

procedure StartSdhciPlatformControllers;
begin
  StartPlatformSdhciControllers;
end;

function StartPlatformSdhciControllers: Integer;
begin
  BindPlatformDriver(PlatformSlotDriver);
  Result := PlatformCardsFound;
end;

end.
