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

  The card in a slot (Drivers.Sdhci.Card) becomes a whole disk of 512-byte
  blocks (disk0, disk1, ...; partitions and file systems follow as for
  any disk). Requests run in the caller's thread, one at a time per
  slot; flushes have nothing to do (SD cards write through).

  Card detect: where the slot has it, a card inserted or removed raises
  an interrupt (or is noticed once a second without one) that wakes the
  slot's thread: a removed card's disk fails its requests and goes away
  (Io.DiskArrival), an inserted one is brought up and arrives.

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

implementation

uses
  Io.AcpiPlatformDrivers,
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
  Drivers.Sdhci.Card,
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
  Io.DeviceTreeDrivers;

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

  { One card, while it is in its slot. }
  PSdDisk = ^TSdDisk;
  TSdDisk = record
    Slot: PSdSlot;
    Card: TSdCard;
    Device: PDeviceObject;
    BlockDevice: PBlockDevice;
    IsGone: Boolean;
  end;

  TSdSlot = record
    Host: TSdhciHost;
    { How it was found. }
    Pci: PPciDevice;
    Platform: PPlatformDevice;
    { Held while a request or card change runs. }
    Lock: TMutex;
    Disk: PSdDisk;
    { Its registers' mapping. }
    RegistersBytes: QWord;
    { The card watching thread: running, asked to end, ended. }
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    WatcherEnded: TEvent;
    { The BCM2712's cfg block, set up for SD (put back on removal). }
    Bcm2712: TBcm2712SlotConfig;
    { Its device node (PCI slots; nil for the platform's) and its card
      host in the mmc classes (Io.MemoryCards). }
    Node: PDeviceNode;
    CardHost: PCardHost;
  end;

var
  SdhciDriver: PDriverObject;

{ --- Requests ----------------------------------------------------------------- }

function TransferSdCard(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PSdDisk;
  FirstBlock: QWord;
  BlockCount: QWord;
  Moved: Boolean;
begin
  Disk := PSdDisk(Device^.Extension);
  AcquireMutex(Disk^.Slot^.Lock);
  Result := ErrorNone;
  if Disk^.IsGone then
    Result := ErrorIo
  else if Request.Operation = IoFunctionFlush then
    Result := ErrorNone
  else if (Request.Length = 0) or (Request.Length mod SdBlockSize <> 0) or
          (Request.Offset mod SdBlockSize <> 0) or
          ((Request.Offset + Request.Length) div SdBlockSize > Disk^.Card.BlockCount) then
    Result := ErrorInvalidArgument
  else
  begin
    FirstBlock := Request.Offset div SdBlockSize;
    BlockCount := Request.Length div SdBlockSize;
    if Request.Operation = IoFunctionWrite then
      Moved := WriteCardBlocks(@Disk^.Slot^.Host, Disk^.Card, FirstBlock, LongWord(BlockCount),
        PByte(Request.Buffer))
    else
      Moved := ReadCardBlocks(@Disk^.Slot^.Host, Disk^.Card, FirstBlock, LongWord(BlockCount),
        PByte(Request.Buffer));
    if Moved then
      Request.Information := Int64(Request.Length)
    else
      Result := ErrorIo;
  end;
  ReleaseMutex(Disk^.Slot^.Lock);
end;

procedure CreateSdhciDriver;
var
  Dispatch: TDispatchTable;
begin
  if SdhciDriver <> nil then
    Exit;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @TransferSdCard;
  Dispatch[IoFunctionWrite] := @TransferSdCard;
  Dispatch[IoFunctionFlush] := @TransferSdCard;
  SdhciDriver := CreateDriver('sdhci', Dispatch);
end;

{ --- Cards ------------------------------------------------------------------- }

procedure WriteSlotName(Slot: PSdSlot);
begin
  if Slot^.Pci <> nil then
  begin
    DebugWriteHex(Slot^.Pci^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Slot^.Pci^.DeviceId, 4);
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

procedure ReportCard(Slot: PSdSlot; Disk: PSdDisk);
var
  Host: PSdhciHost;
begin
  Host := @Slot^.Host;
  DebugBeginMessage;
  DebugWriteTag('sdhci');
  DebugWrite(@Disk^.BlockDevice^.Name[0]);
  DebugWrite(': ');
  DebugWrite(CardKindText(Disk^.Card));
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
  if Disk^.Card.FourBitBus then
    DebugWrite(', 4-bit')
  else
    DebugWrite(', 1-bit');
  if Disk^.Card.HighSpeed then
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

{ Builds the model text: "SD card <product name>". }
procedure MakeModel(Disk: PSdDisk; Model: PChar; Capacity: PtrUInt);
begin
  CopyText(Model, 'SD card ', Capacity);
  if TextLength(Model) + 6 < Capacity then
    CopyText(Model + TextLength(Model), @Disk^.Card.ProductName[0], Capacity - TextLength(Model));
end;

{ The card's identity for its parked disk: its CID folded (manufacturer,
  product, serial number, date), never 0. }
function CardIdentity(constref Card: TSdCard): QWord;
begin
  Result := (QWord(Card.Cid[0] xor Card.Cid[2]) shl 32) or (Card.Cid[1] xor Card.Cid[3]);
  if Result = 0 then
    Result := 1;
end;

{ The card in the mmc classes: the bus as it was set, then the card. }
procedure PublishCard(Slot: PSdSlot; Disk: PSdDisk);
var
  Info: TMemoryCardInfo;
  Clock: LongWord;
  Width: LongWord;
begin
  ZeroMemory(@Info, SizeOf(Info));
  Info.Rca := Disk^.Card.Rca;
  CopyMemory(@Info.Cid[0], @Disk^.Card.Cid[0], SizeOf(Info.Cid));
  CopyMemory(@Info.Csd[0], @Disk^.Card.Csd[0], SizeOf(Info.Csd));
  CopyMemory(@Info.Scr[0], @Disk^.Card.Scr[0], SizeOf(Info.Scr));
  Info.BlockCount := Disk^.Card.BlockCount;
  Info.HighCapacity := Disk^.Card.HighCapacity;
  Info.FourBitBus := Disk^.Card.FourBitBus;
  Info.HighSpeed := Disk^.Card.HighSpeed;
  if Disk^.Card.HighSpeed then
    Clock := 50000000
  else
    Clock := 25000000;
  if Disk^.Card.FourBitBus then
    Width := 4
  else
    Width := 1;
  SetCardHostBus(Slot^.CardHost, Clock, Width, Disk^.Card.HighSpeed);
  RegisterMemoryCard(Slot^.CardHost, Info);
end;

{ Brings up the card in the slot and makes it a disk (registered, not
  announced). Caller holds the slot's lock. }
function BringUpCard(Slot: PSdSlot): PSdDisk;
var
  Disk: PSdDisk;
  Failure: PChar;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
begin
  Result := nil;
  if not CardIsInserted(@Slot^.Host) then
  begin
    ReportNoCard(Slot, 'no card');
    Exit;
  end;
  Disk := PSdDisk(AllocateZeroedKernelMemory(SizeOf(TSdDisk)));
  if Disk = nil then
    Exit;
  Disk^.Slot := Slot;
  if not PowerUpCard(@Slot^.Host) or not InitializeCard(@Slot^.Host, Disk^.Card, Failure) then
  begin
    ReportNoCard(Slot, 'the card did not come up:');
    ReportNoCard(Slot, Failure);
    PowerDownCard(@Slot^.Host);
    FreeKernelMemory(Disk);
    Exit;
  end;
  CreateSdhciDriver;
  Disk^.Device := CreateDevice(SdhciDriver, nil, DeviceKindBlock, 0, 0);
  if Disk^.Device = nil then
    Exit;
  Disk^.Device^.Extension := Disk;
  Disk^.Device^.SizeInBytes := Disk^.Card.BlockCount * SdBlockSize;
  GenerateDiskNameForMedium(@Name[0], CardIdentity(Disk^.Card));
  Disk^.BlockDevice := CreateBlockDevice(@Name[0]);
  if Disk^.BlockDevice = nil then
    Exit;
  Disk^.BlockDevice^.MediumIdentity := CardIdentity(Disk^.Card);
  MakeModel(Disk, @Disk^.BlockDevice^.Model[0], BlockDeviceModelLength);
  Disk^.BlockDevice^.BlockSize := SdBlockSize;
  Disk^.BlockDevice^.BlockCount := Disk^.Card.BlockCount;
  Disk^.BlockDevice^.WriteProtected := CardIsWriteProtected(@Slot^.Host);
  Disk^.BlockDevice^.IsRemovable := (Slot^.Host.Quirks.Flags and QuirkBrokenCardDetect) = 0;
  Disk^.BlockDevice^.StorageDevice := Disk^.Device;
  RegisterBlockDevice(Disk^.BlockDevice);
  WriteBlockDeviceDescription(Disk^.BlockDevice);
  ReportCard(Slot, Disk);
  PublishCard(Slot, Disk);
  Result := Disk;
end;

{ --- Card detect -------------------------------------------------------------- }

procedure TakeCardAway(Slot: PSdSlot);
var
  Disk: PSdDisk;
begin
  AcquireMutex(Slot^.Lock);
  Disk := Slot^.Disk;
  Slot^.Disk := nil;
  if Disk <> nil then
    Disk^.IsGone := True;
  PowerDownCard(@Slot^.Host);
  ReleaseMutex(Slot^.Lock);
  if Disk = nil then
    Exit;
  UnregisterMemoryCard(Slot^.CardHost);
  ReportNoCard(Slot, 'card removed');
  { The disk record stays: the block cache and file systems may hold it. }
  AnnounceDiskRemoval(Disk^.BlockDevice);
end;

procedure TakeCardIn(Slot: PSdSlot);
var
  Disk: PSdDisk;
begin
  AcquireMutex(Slot^.Lock);
  Disk := BringUpCard(Slot);
  Slot^.Disk := Disk;
  ReleaseMutex(Slot^.Lock);
  if Disk <> nil then
    AnnounceDiskArrival(Disk^.BlockDevice);
end;

{ The slot's thread: follows cards coming and going. }
procedure WatchSlot(Context: Pointer);
var
  Slot: PSdSlot;
begin
  Slot := PSdSlot(Context);
  while not Slot^.WatcherStopping do
  begin
    WaitForEventWithOptions(Slot^.Host.CardChanged, CardWatchMilliseconds, False);
    if Slot^.WatcherStopping then
      Break;
    if CardIsInserted(@Slot^.Host) = (Slot^.Disk <> nil) then
      Continue;
    SleepMilliseconds(CardSettleMilliseconds);
    if CardIsInserted(@Slot^.Host) then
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
  InitializeMutex(Slot^.Lock);
  InitializeEvent(Slot^.WatcherEnded, EventKindNotification, False);
  if not InitializeHost(@Slot^.Host) then
  begin
    ReportNoCard(Slot, 'the controller did not reset, or has no base clock');
    Exit;
  end;
  Slot^.Host.UsesInterrupts := ConnectSlotInterrupt(Slot);
  AcquireMutex(Slot^.Lock);
  Slot^.Disk := BringUpCard(Slot);
  ReleaseMutex(Slot^.Lock);
  Result := Slot^.Disk <> nil;
  { After boot (a restart): its disk back, as a hot plugged disk. }
  if Result and DiskArrivalIsEnabled then
    AnnounceDiskArrival(Slot^.Disk^.BlockDevice);
  if (Slot^.Host.Quirks.Flags and QuirkBrokenCardDetect) = 0 then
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
  AcquireMutex(Slot^.Lock);
  if Slot^.Disk <> nil then
    Slot^.Disk^.IsGone := True;
  ShutDownHost(@Slot^.Host);
  ReleaseMutex(Slot^.Lock);
  DisconnectSlotInterrupt(Slot);
  CancelDeferredCall(Slot^.Host.WakeWaiter);
  Result := True;
end;

{ What it took: its disk's device (the block device is the block
  class's, parked), its DMA buffers, registers and record. }
procedure FreeSlot(Slot: PSdSlot);
begin
  UnlistSlot(Slot);
  UnregisterCardHost(Slot^.CardHost);
  Slot^.CardHost := nil;
  if Slot^.Disk <> nil then
  begin
    if Slot^.Disk^.Device <> nil then
    begin
      Slot^.Disk^.Device^.Extension := nil;
      DereferenceObject(Slot^.Disk^.Device);
    end;
    FreeKernelMemory(Slot^.Disk);
    Slot^.Disk := nil;
  end;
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
    PrepareBcm2712Slot(Device, TreeClockHertz, Slot^.Bcm2712);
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
begin
  Result := False;
  if PlatformDeviceHasId(Device, 'brcm,bcm2712-sdhci') and Bcm2712SlotHoldsSdioDevice(Device) then
    Exit;
  Slot := PSdSlot(AllocateZeroedKernelMemory(SizeOf(TSdSlot)));
  if Slot = nil then
    Exit;
  Slot^.Platform := Device;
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
  if Bcm2712SlotHoldsSdioDevice(Device) then
  begin
    SetNodeReason(Node, 'it holds an SDIO device, not a card');
    Exit(DeviceStartDeclined);
  end;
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

function StartPlatformSdhciControllers: Integer;
begin
  BindPlatformDriver(PlatformSlotDriver);
  Result := PlatformCardsFound;
end;

end.
