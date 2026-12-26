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
  Intel I225 and I226 2.5 gigabit Ethernet (Linux 7.3.7's
  drivers/net/ethernet/intel/igc, every device of igc_pci_tbl): the
  kernel's side of igc_main.c over the pure units (Drivers.Igc.Hardware,
  .Mac, .Adapter, .Rings).

  - Probe as igc_probe: memory and bus mastering on, ASPM L1.2 off for
    the I226 (Io.PciLinkStates), BAR 0 mapped, the invariants, igc_sw_init,
    the reset, the NVM checksum when there is a flash, the station
    address, the packet buffer sizes, the link settings (autoneg with
    0xaf advertised, flow control by default), wake on magic packet,
    igc_reset and the hardware control taken; EEE off (as Linux 7.3.7
    leaves it). The NVM image version and the GPY PHY's firmware word
    are read and logged (ethtool's "nvm:gphy" firmware version).
  - Then igc_open, since the network class has no open: the rings
    (IGC_DEFAULT_TXD and RXD, 256 each, one 2 KiB buffer per
    descriptor), igc_power_up_link, igc_configure, the interrupts, and
    the watchdog.
  - Interrupts as igc_set_interrupt_capability: MSI-X with one vector
    for the other causes and one per q-vector (min(4, processors) RSS
    queues, paired when more than 2), else MSI with one queue pair,
    else the shared line. Each ring vector's handler writes its
    pending ITR and queues the vector's deferred call (NAPI's poll:
    transmit cleaned up to tx_work_limit, receive up to 64 frames, the
    vector unmasked when both finished); the other vector's records the
    causes for a deferred call (reset, link).
  - The work Linux does in its work items (the watchdog, the reset) runs
    in a worker thread per card, under the card's mutex (rtnl's place):
    the watchdog every 2 s (1 s while a link change settles) and on each
    link interrupt, as igc_watchdog_task; a reset on DRSTA, on lost link
    with frames queued, on a transmit timeout, and from the health
    reporter "reset" (a transmit unit hang is reported there).
  - Power: suspend to RAM and runtime suspend as __igc_shutdown (wake on
    magic packet, or on a link change at runtime), resume as
    __igc_resume; the runtime idle routine lets the device suspend once
    the link is gone. PCI Express errors as igc_io_error_detected,
    igc_io_slot_reset and igc_io_resume.
}
unit Drivers.Igc;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Intel's I225 and I226 Ethernet controllers. }
procedure RegisterIgcDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.Cpu,
  Kernel.Arch.TrapFrame,
  Kernel.Interrupts,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Mutex,
  Kernel.Random,
  Kernel.Processors,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.Pci,
  Io.Dma,
  Io.NodeDma,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.PciLinkStates,
  Io.PciPower,
  Io.NetworkAdapters,
  Io.HealthReporters,
  Io.RuntimePower,
  Io.RuntimePowerEngine,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Drivers.NetworkCards,
  Drivers.NetworkBuffers,
  Drivers.Igc.Registers,
  Drivers.Igc.Hardware,
  Drivers.Igc.Mac,
  Drivers.Igc.Adapter,
  Drivers.Igc.Rings,
  Debug.Output;

const
  IntelVendorId = $8086;
  { NAPI's weight (NAPI_POLL_WEIGHT). }
  ReceiveBudget = 64;
  { netdev->watchdog_timeo: 5 * HZ. }
  TransmitTimeoutMilliseconds = 5000;
  { igc_runtime_idle and the link-down path: pm_schedule_suspend(5 s). }
  RuntimeSuspendDelayMilliseconds = 5000;
  MaximumMulticastAddresses = 64;
  WorkerPriority = 12;
  WorkerStackBytes = 32 * 1024;
  WorkerEndMilliseconds = 5000;
  { The worker's work. }
  WorkWatchdog = $1;
  WorkReset = $2;
  WorkReceiveMode = $4;
  { The other vector's causes, for its deferred call. }
  CauseReset = $1;
  CauseLink = $2;
  PciSubsystemVendor = $2C;
  PciSubsystemDevice = $2E;

type
  PIgcCard = ^TIgcCard;

  PIgcRingResources = ^TIgcRingResources;
  TIgcRingResources = record
    Card: PIgcCard;
    Descriptors: TDmaBuffer;
    Buffers: PNetworkBuffer;
    Slots: PIgcSlot;
    Count: LongWord;
    { Transmit: the network layer's sends against the poll's clean. }
    Lock: TSpinLock;
  end;

  PIgcVector = ^TIgcVector;
  TIgcVector = record
    Card: PIgcCard;
    Index: LongWord;
    PollCall: TDeferredCall;
  end;

  TIgcInterruptKind = (IgcInterruptNone, IgcInterruptExtended, IgcInterruptMessage, IgcInterruptLine);

  TIgcCard = record
    Card: TNetworkCard;
    Adapter: TIgcAdapter;
    Node: PDeviceNode;
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    Description: PChar;
    SavedConfiguration: TPciSavedConfiguration;
    ReceiveResources: array[0..IgcMaxRxQueues - 1] of TIgcRingResources;
    TransmitResources: array[0..IgcMaxTxQueues - 1] of TIgcRingResources;
    ResourcesAllocated: Boolean;
    Vectors: array[0..MaxQVectors - 1] of TIgcVector;
    InterruptKind: TIgcInterruptKind;
    PendingCauses: PtrUInt;
    OtherCall: TDeferredCall;
    WatchdogCall: TDeferredCall;
    WatchdogTimer: TTimer;
    { The worker thread and the mutex standing for rtnl. }
    Lock: TMutex;
    WorkEvent: TEvent;
    WorkerEnded: TEvent;
    WorkPending: PtrUInt;
    WorkerStarted: Boolean;
    WorkerStopping: Boolean;
    { __IGC_RESETTING; netif_device_detach; the driver's stop. }
    Resetting: Boolean;
    Detached: Boolean;
    Stopped: Boolean;
    LinkLostReported: Boolean;
    Reporter: PHealthReporter;
    { The network layer's multicast list (igc_set_rx_mode's netdev). }
    Multicast: array[0..MaximumMulticastAddresses - 1] of TEthernetAddress;
    NvmVersion: Word;
    PhyFirmwareVersion: Word;
  end;

{ --- Messages ------------------------------------------------------------------ }

procedure BeginCardMessage(Card: PIgcCard);
begin
  DebugBeginMessage;
  DebugWriteTag('igc');
  if Card^.Card.Adapter <> nil then
    DebugWrite(PChar(@Card^.Card.Adapter^.Name[0]))
  else
  begin
    DebugWriteHex(Card^.Pci^.Bus, 2);
    DebugWrite(':');
    DebugWriteHex(Card^.Pci^.Device, 2);
    DebugWrite('.');
    DebugWriteDecimal(Card^.Pci^.FunctionNumber);
  end;
  DebugWrite(': ');
end;

procedure Report(Card: PIgcCard; Text: PChar);
begin
  BeginCardMessage(Card);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure ReportNumber(Card: PIgcCard; Text: PChar; Value: LongInt);
begin
  BeginCardMessage(Card);
  DebugWrite(Text);
  DebugWriteSignedDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Register access and waits (TIgcAccess) ------------------------------------ }

function ReadRegister(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(PIgcCard(Context)^.Registers + Offset)^;
end;

procedure WriteRegister(Context: Pointer; Offset: LongWord; Value: LongWord);
begin
  PLongWord(PIgcCard(Context)^.Registers + Offset)^ := Value;
end;

procedure Stall(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

procedure WaitRoutine(Context: Pointer; Kind: TIgcWaitKind; Minimum, Maximum: LongWord);
begin
  case Kind of
    IgcWaitMicroseconds:
      Stall(Minimum);
    IgcWaitMilliseconds:
      Stall(QWord(Minimum) * 1000);
    IgcWaitSleepRange:
      { usleep_range: a sleep of whole milliseconds when that is what
        it asks for, a stall below. }
      if Minimum >= 1000 then
        SleepMilliseconds((Minimum + 999) div 1000)
      else
        Stall(Minimum);
    IgcWaitSleepMilliseconds:
      SleepMilliseconds(Minimum);
  end;
end;

{ --- The worker ------------------------------------------------------------------ }

procedure QueueWork(Card: PIgcCard; Work: PtrUInt);
begin
  if not Card^.WorkerStarted then
    Exit;
  AtomicOr(Card^.WorkPending, Work);
  SignalEvent(Card^.WorkEvent);
end;

{ --- The rings' memory ----------------------------------------------------------- }

procedure PrepareReceiveSlot(Context: Pointer; Slot: PIgcSlot);
var
  Resources: PIgcRingResources;
begin
  Resources := PIgcRingResources(Context);
  PrepareReceiveBuffer(Resources^.Card^.Dma, Resources^.Buffers[Slot - Resources^.Slots]);
end;

procedure FinishReceiveSlot(Context: Pointer; Slot: PIgcSlot; Length: LongWord);
var
  Resources: PIgcRingResources;
begin
  Resources := PIgcRingResources(Context);
  FinishReceiveBuffer(Resources^.Card^.Dma, Resources^.Buffers[Slot - Resources^.Slots], Length);
end;

procedure PrepareTransmitSlot(Context: Pointer; Slot: PIgcSlot; Length: LongWord);
var
  Resources: PIgcRingResources;
begin
  Resources := PIgcRingResources(Context);
  PrepareTransmitBuffer(Resources^.Card^.Dma, Resources^.Buffers[Slot - Resources^.Slots], Length);
end;

procedure DeliverFrame(Context: Pointer; Frame: PByte; Length: LongWord; RssHash: LongWord; RssType: LongWord);
var
  Card: PIgcCard;
begin
  Card := PIgcRingResources(Context)^.Card;
  if Card^.Detached or (Card^.Card.Adapter = nil) then
    Exit;
  NetworkFrameReceived(Card^.Card.Adapter, Frame, Length);
end;

procedure FreeRingResources(var Resources: TIgcRingResources);
begin
  if Resources.Buffers <> nil then
  begin
    FreeNetworkBuffers(Resources.Buffers, Resources.Count);
    FreeKernelMemory(Resources.Buffers);
    Resources.Buffers := nil;
  end;
  if Resources.Slots <> nil then
  begin
    FreeKernelMemory(Resources.Slots);
    Resources.Slots := nil;
  end;
  if Resources.Descriptors.Address <> nil then
    FreeDmaBuffer(Resources.Descriptors);
  Resources.Count := 0;
end;

function SetupRingResources(Card: PIgcCard; var Resources: TIgcRingResources; var Ring: TIgcRing;
  IsReceive: Boolean): Boolean;
var
  Index: Integer;
  Bytes: QWord;
begin
  Result := False;
  Resources.Card := Card;
  Resources.Count := Ring.Count;
  { Round up to nearest 4K. }
  Bytes := (QWord(Ring.Count) * IgcDescriptorBytes + 4095) and not QWord(4095);
  if not AllocateDescriptorRing(Card^.Dma, Bytes, Resources.Descriptors) then
    Exit;
  ZeroMemory(Resources.Descriptors.Address, Bytes);
  Resources.Buffers := PNetworkBuffer(AllocateZeroedKernelMemory(SizeOf(TNetworkBuffer) * Ring.Count));
  Resources.Slots := PIgcSlot(AllocateZeroedKernelMemory(SizeOf(TIgcSlot) * Ring.Count));
  if (Resources.Buffers = nil) or (Resources.Slots = nil) then
  begin
    FreeRingResources(Resources);
    Exit;
  end;
  if not AllocateNetworkBuffers(Card^.Dma, Resources.Buffers, Ring.Count) then
  begin
    FreeKernelMemory(Resources.Buffers);
    Resources.Buffers := nil;
    FreeRingResources(Resources);
    Exit;
  end;
  for Index := 0 to Integer(Ring.Count) - 1 do
  begin
    Resources.Slots[Index].Data := Resources.Buffers[Index].Data;
    Resources.Slots[Index].DeviceAddress := Resources.Buffers[Index].DeviceAddress;
  end;
  InitializeSpinLock(Resources.Lock);
  Ring.Hardware := @Card^.Adapter.Hardware;
  Ring.Descriptors := Resources.Descriptors.Address;
  Ring.DescriptorsDeviceAddress := Resources.Descriptors.DeviceAddress;
  Ring.Slots := Resources.Slots;
  Ring.NextToUse := 0;
  Ring.NextToClean := 0;
  Ring.NextToAlloc := 0;
  Ring.Stopped := False;
  Ring.DetectHang := False;
  Ring.DroppingPieces := False;
  ZeroMemory(@Ring.Routines, SizeOf(Ring.Routines));
  Ring.Routines.Context := @Resources;
  if IsReceive then
  begin
    Ring.Routines.PrepareReceive := @PrepareReceiveSlot;
    Ring.Routines.FinishReceive := @FinishReceiveSlot;
    Ring.Routines.Deliver := @DeliverFrame;
  end
  else
    Ring.Routines.PrepareTransmit := @PrepareTransmitSlot;
  Result := True;
end;

procedure FreeAllResources(Card: PIgcCard);
var
  Index: Integer;
begin
  for Index := 0 to IgcMaxTxQueues - 1 do
  begin
    FreeRingResources(Card^.TransmitResources[Index]);
    Card^.Adapter.TxRings[Index].Descriptors := nil;
    Card^.Adapter.TxRings[Index].Slots := nil;
  end;
  for Index := 0 to IgcMaxRxQueues - 1 do
  begin
    FreeRingResources(Card^.ReceiveResources[Index]);
    Card^.Adapter.RxRings[Index].Descriptors := nil;
    Card^.Adapter.RxRings[Index].Slots := nil;
  end;
  Card^.ResourcesAllocated := False;
end;

{ igc_setup_all_tx_resources, igc_setup_all_rx_resources. }
function SetupAllResources(Card: PIgcCard): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Integer(Card^.Adapter.NumTxQueues) - 1 do
    if not SetupRingResources(Card, Card^.TransmitResources[Index], Card^.Adapter.TxRings[Index], False) then
    begin
      ReportNumber(Card, 'Error on Tx queue ', Index);
      FreeAllResources(Card);
      Exit;
    end;
  for Index := 0 to Integer(Card^.Adapter.NumRxQueues) - 1 do
    if not SetupRingResources(Card, Card^.ReceiveResources[Index], Card^.Adapter.RxRings[Index], True) then
    begin
      ReportNumber(Card, 'Error on Rx queue ', Index);
      FreeAllResources(Card);
      Exit;
    end;
  Card^.ResourcesAllocated := True;
  Result := True;
end;

{ --- Interrupts ------------------------------------------------------------------- }

{ igc_msix_ring. }
procedure HandleRingInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Vector: PIgcVector;
begin
  Vector := PIgcVector(Context);
  if Vector^.Card^.Adapter.Hardware.Removed then
    Exit;
  IgcWriteItr(Vector^.Card^.Adapter, Vector^.Card^.Adapter.QueueVectors[Vector^.Index]);
  QueueDeferredCall(Vector^.PollCall);
end;

procedure RecordCauses(Card: PIgcCard; constref Causes: TIgcInterruptCauses);
var
  Bits: PtrUInt;
begin
  Bits := 0;
  if Causes.Reset then
    Bits := Bits or CauseReset;
  if Causes.LinkChange then
    Bits := Bits or CauseLink;
  if Bits <> 0 then
  begin
    AtomicOr(Card^.PendingCauses, Bits);
    QueueDeferredCall(Card^.OtherCall);
  end;
end;

{ igc_msix_other. }
procedure HandleOtherInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Card: PIgcCard;
  Causes: TIgcInterruptCauses;
begin
  Card := PIgcCard(Context);
  if Card^.Adapter.Hardware.Removed then
    Exit;
  Causes := IgcOtherInterrupt(Card^.Adapter);
  RecordCauses(Card, Causes);
end;

{ igc_intr_msi. }
procedure HandleMessageInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Card: PIgcCard;
  Causes: TIgcInterruptCauses;
begin
  Card := PIgcCard(Context);
  if Card^.Adapter.Hardware.Removed then
    Exit;
  Causes := IgcMessageInterrupt(Card^.Adapter);
  RecordCauses(Card, Causes);
  QueueDeferredCall(Card^.Vectors[0].PollCall);
end;

{ igc_intr (the line is shared). }
procedure HandleLineInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Card: PIgcCard;
  Causes: TIgcInterruptCauses;
begin
  Card := PIgcCard(Context);
  if Card^.Adapter.Hardware.Removed then
    Exit;
  if not IgcLineInterrupt(Card^.Adapter, Causes) then
    Exit;
  if Card^.Adapter.Hardware.Removed then
    Exit;
  RecordCauses(Card, Causes);
  QueueDeferredCall(Card^.Vectors[0].PollCall);
end;

{ The rest of igc_msix_other and igc_intr: a reset, and the watchdog
  at once for a link change. }
procedure ServiceOtherCauses(Context: Pointer);
var
  Card: PIgcCard;
  Causes: PtrUInt;
begin
  Card := PIgcCard(Context);
  Causes := AtomicExchange(Card^.PendingCauses, 0);
  if (Causes and CauseReset) <> 0 then
    QueueWork(Card, WorkReset);
  if ((Causes and CauseLink) <> 0) and not Card^.Adapter.IsDown then
    QueueWork(Card, WorkWatchdog);
end;

procedure ReportTransmitHang(Card: PIgcCard);
begin
  if Card^.Reporter <> nil then
    ReportHealth(Card^.Reporter, 'Detected Tx Unit Hang')
  else
    QueueWork(Card, WorkReset);
end;

{ igc_poll. }
procedure PollVector(Context: Pointer);
var
  Vector: PIgcVector;
  Card: PIgcCard;
  QueueVector: PIgcQueueVector;
  Ring: PIgcRing;
  Resources: PIgcRingResources;
  Outcome: TIgcCleanResult;
  Complete: Boolean;
  PreviousLevel: TPriorityLevel;
  Woke: Boolean;
  Hang: Boolean;
begin
  Vector := PIgcVector(Context);
  Card := Vector^.Card;
  if Card^.Adapter.IsDown or Card^.Adapter.Hardware.Removed then
    Exit;
  QueueVector := @Card^.Adapter.QueueVectors[Vector^.Index];
  Complete := True;
  Woke := False;
  Hang := False;
  Ring := QueueVector^.Tx.Ring;
  if Ring <> nil then
  begin
    Resources := @Card^.TransmitResources[Ring^.QueueIndex];
    PreviousLevel := AcquireSpinLock(Resources^.Lock);
    Outcome := IgcCleanTransmitRing(Ring^, Card^.Adapter.TxWorkLimit, UptimeMilliseconds, Card^.Adapter.CarrierOk,
      QWord(Card^.Adapter.TxTimeoutFactor) * 1000, Card^.Adapter.IsDown);
    ReleaseSpinLock(Resources^.Lock, PreviousLevel);
    IgcAddVectorTraffic(QueueVector^, 0, 0, Outcome.Packets, Outcome.Bytes);
    Inc(Card^.Card.Statistics.FramesTransmitted, Outcome.Packets);
    Inc(Card^.Card.Statistics.BytesTransmitted, Outcome.Bytes);
    Complete := Outcome.Complete;
    Woke := Outcome.Woke;
    Hang := Outcome.Hang;
  end;
  Ring := QueueVector^.Rx.Ring;
  if Ring <> nil then
  begin
    Outcome := IgcCleanReceiveRing(Ring^, ReceiveBudget);
    IgcAddVectorTraffic(QueueVector^, Outcome.Packets, Outcome.Bytes, 0, 0);
    Inc(Card^.Card.Statistics.FramesReceived, Outcome.Packets);
    Inc(Card^.Card.Statistics.BytesReceived, Outcome.Bytes);
    if not Outcome.Complete then
      Complete := False;
  end;
  if Woke and not Card^.Detached and (Card^.Card.Adapter <> nil) then
    NetworkTransmitReady(Card^.Card.Adapter);
  if Hang then
  begin
    { we are about to reset, no point in enabling stuff }
    ReportTransmitHang(Card);
    Exit;
  end;
  { If all work not completed, keep polling. }
  if not Complete then
    QueueDeferredCall(Vector^.PollCall)
  else
    IgcRingInterruptEnable(Card^.Adapter, QueueVector^);
end;

{ igc_request_irq with igc_set_interrupt_capability's choice (the
  q-vectors are laid out for it first). }
function RequestInterrupts(Card: PIgcCard): Boolean;
var
  Handlers: array[0..MaxQVectors] of TInterruptHandler;
  Contexts: array[0..MaxQVectors] of Pointer;
  Index: Integer;
  Count: LongWord;
begin
  Result := True;
  Card^.InterruptKind := IgcInterruptNone;
  if (Card^.Adapter.Flags and IgcFlagHasMsix) <> 0 then
  begin
    Handlers[0] := @HandleOtherInterrupt;
    Contexts[0] := Card;
    for Index := 0 to Integer(Card^.Adapter.NumQueueVectors) - 1 do
    begin
      Handlers[Index + 1] := @HandleRingInterrupt;
      Contexts[Index + 1] := @Card^.Vectors[Index];
    end;
    Count := Card^.Adapter.NumQueueVectors + 1;
    if ConnectPciExtendedMessageVectors(Card^.Pci, Count, Handlers, Contexts) then
    begin
      Card^.InterruptKind := IgcInterruptExtended;
      Card^.Adapter.UsesMsix := True;
      Card^.Card.InterruptDescription := 'MSI-X';
      IgcSetVectorItrRegisters(Card^.Adapter);
      IgcConfigureMsix(Card^.Adapter);
      Exit;
    end;
    { igc_reset_interrupt_capability, then MSI with one queue pair:
      the rings are laid out again (igc_init_interrupt_scheme). }
    FreeAllResources(Card);
    IgcSetSingleVectorScheme(Card^.Adapter, True);
    IgcAssignQueueVectors(Card^.Adapter);
    if not SetupAllResources(Card) then
      Exit(False);
    IgcConfigure(Card^.Adapter);
  end;
  Card^.Adapter.UsesMsix := False;
  IgcAssignVector(Card^.Adapter, Card^.Adapter.QueueVectors[0], 0);
  if ((Card^.Adapter.Flags and IgcFlagHasMsi) <> 0) and
    ConnectPciMessageInterrupt(Card^.Pci, @HandleMessageInterrupt, Card) then
  begin
    Card^.InterruptKind := IgcInterruptMessage;
    Card^.Card.InterruptDescription := 'MSI';
    Exit;
  end;
  { igc_request_irq's fallback: the shared line. }
  Card^.Adapter.Flags := Card^.Adapter.Flags and not IgcFlagHasMsi;
  if ConnectPciLineInterrupt(Card^.Pci, @HandleLineInterrupt, Card) then
  begin
    Card^.InterruptKind := IgcInterruptLine;
    Card^.Card.InterruptDescription := 'line';
    Exit;
  end;
  Report(Card, 'Error requesting interrupt');
  Result := False;
end;

{ igc_free_irq and igc_clear_interrupt_scheme. }
procedure FreeInterrupts(Card: PIgcCard);
var
  Index: Integer;
begin
  case Card^.InterruptKind of
    IgcInterruptExtended:
      DisconnectPciExtendedMessageVectors(Card^.Pci);
    IgcInterruptMessage:
      DisconnectPciInterrupt(Card^.Pci, @HandleMessageInterrupt, Card);
    IgcInterruptLine:
      DisconnectPciInterrupt(Card^.Pci, @HandleLineInterrupt, Card);
  end;
  Card^.InterruptKind := IgcInterruptNone;
  Card^.Adapter.UsesMsix := False;
  { Nothing queues them any more. }
  CancelDeferredCall(Card^.OtherCall);
  for Index := 0 to MaxQVectors - 1 do
    CancelDeferredCall(Card^.Vectors[Index].PollCall);
end;

{ igc_init_interrupt_scheme: MSI-X counts, the q-vectors laid out. }
procedure InitializeInterruptScheme(Card: PIgcCard);
var
  Index: Integer;
begin
  IgcInitializeQueueConfiguration(Card^.Adapter, OnlineProcessorCount);
  if FindPciCapability(Card^.Pci, PciCapabilityExtendedMessageInterrupts) <> 0 then
    IgcInterruptVectorsNeeded(Card^.Adapter)
  else
    IgcSetSingleVectorScheme(Card^.Adapter, FindPciCapability(Card^.Pci, PciCapabilityMessageInterrupts) <> 0);
  IgcAssignQueueVectors(Card^.Adapter);
  for Index := 0 to MaxQVectors - 1 do
  begin
    Card^.Vectors[Index].Card := Card;
    Card^.Vectors[Index].Index := Index;
  end;
end;

{ --- Transmit and the network layer's routines --------------------------------------- }

function TransmitFrame(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Card: PIgcCard;
  Queue: LongWord;
  Resources: PIgcRingResources;
  PreviousLevel: TPriorityLevel;
begin
  Card := PIgcCard(Context);
  Result := False;
  if Card^.Adapter.IsDown or Card^.Detached or (Card^.Adapter.NumTxQueues = 0) then
    Exit;
  if Length > NetworkBufferBytes then
    Exit(True);
  { netdev_pick_tx's default: the sending processor's queue. }
  Queue := CurrentProcessorIndex mod Card^.Adapter.NumTxQueues;
  Resources := @Card^.TransmitResources[Queue];
  PreviousLevel := AcquireSpinLock(Resources^.Lock);
  if not Card^.Adapter.IsDown then
    Result := IgcTransmitFrame(Card^.Adapter.TxRings[Queue], Frame, Length, UptimeMilliseconds);
  ReleaseSpinLock(Resources^.Lock, PreviousLevel);
end;

function LinkIsUp(Context: Pointer): Boolean;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Context);
  Result := not Card^.Adapter.IsDown and Card^.Adapter.CarrierOk;
end;

procedure SetMulticastFilter(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord; AllMulticast: Boolean);
var
  Card: PIgcCard;
  Index: Integer;
begin
  Card := PIgcCard(Context);
  { Taken in by the worker under the card's lock. }
  if Count > MaximumMulticastAddresses then
  begin
    AllMulticast := True;
    Count := 0;
  end;
  if Count > 0 then
    for Index := 0 to Integer(Count) - 1 do
      Card^.Multicast[Index] := Addresses[Index];
  Card^.Adapter.MulticastCount := Count;
  Card^.Adapter.AllMulticast := AllMulticast;
  QueueWork(Card, WorkReceiveMode);
end;

{ --- Up, down, reset (the card's lock held) -------------------------------------------- }

procedure StartTransmitQueues(Card: PIgcCard);
var
  Index: Integer;
begin
  for Index := 0 to IgcMaxTxQueues - 1 do
    Card^.Adapter.TxRings[Index].Stopped := False;
  if not Card^.Detached and (Card^.Card.Adapter <> nil) then
    NetworkTransmitReady(Card^.Card.Adapter);
end;

procedure SetCarrier(Card: PIgcCard; IsUp: Boolean);
var
  Link: TNetworkLinkState;
begin
  Card^.Adapter.CarrierOk := IsUp;
  Link.IsUp := IsUp;
  Link.SpeedMegabits := 0;
  Link.FullDuplex := False;
  if IsUp then
  begin
    Link.SpeedMegabits := Card^.Adapter.LinkSpeed;
    Link.FullDuplex := Card^.Adapter.LinkDuplex = FullDuplex;
  end;
  if Card^.Card.Adapter <> nil then
    UpdateNetworkCardLink(@Card^.Card, Link)
  else
    Card^.Card.Link := Link;
end;

procedure CopyNetworkStatistics(Card: PIgcCard);
begin
  Card^.Card.Statistics.ReceiveErrors := Card^.Adapter.NetworkStatistics.RxErrors;
  Card^.Card.Statistics.ReceiveMissed := Card^.Adapter.NetworkStatistics.RxMissedErrors;
  Card^.Card.Statistics.TransmitErrors := Card^.Adapter.NetworkStatistics.TxErrors;
  Card^.Card.Statistics.Collisions := Card^.Adapter.NetworkStatistics.Collisions;
end;

procedure SetReceiveModeLocked(Card: PIgcCard);
begin
  Card^.Adapter.MulticastAddresses := @Card^.Multicast[0][0];
  IgcSetReceiveMode(Card^.Adapter);
end;

{ igc_down. }
procedure DownCard(Card: PIgcCard);
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  IgcStopReceiveAndTransmit(Card^.Adapter);
  if Card^.Card.Link.IsUp then
    SetCarrier(Card, False);
  { napi_disable. }
  for Index := 0 to MaxQVectors - 1 do
    CancelDeferredCall(Card^.Vectors[Index].PollCall);
  CancelTimer(Card^.WatchdogTimer);
  CancelDeferredCall(Card^.WatchdogCall);
  { record the stats before reset }
  IgcUpdateStatistics(Card^.Adapter);
  CopyNetworkStatistics(Card);
  Card^.Adapter.LinkSpeed := 0;
  Card^.Adapter.LinkDuplex := 0;
  if not Card^.Adapter.Hardware.Removed then
    IgcReset(Card^.Adapter);
  IgcDisableAllTransmitRings(Card^.Adapter);
  { igc_clean_all_tx_rings, igc_clean_all_rx_rings. }
  for Index := 0 to Integer(Card^.Adapter.NumTxQueues) - 1 do
    if Card^.Adapter.TxRings[Index].Slots <> nil then
    begin
      PreviousLevel := AcquireSpinLock(Card^.TransmitResources[Index].Lock);
      IgcResetTransmitRing(Card^.Adapter.TxRings[Index]);
      ReleaseSpinLock(Card^.TransmitResources[Index].Lock, PreviousLevel);
    end;
  for Index := 0 to Integer(Card^.Adapter.NumRxQueues) - 1 do
    if Card^.Adapter.RxRings[Index].Slots <> nil then
      IgcResetReceiveRing(Card^.Adapter.RxRings[Index]);
end;

procedure ArmWatchdog(Card: PIgcCard; Milliseconds: QWord);
begin
  if not Card^.Adapter.IsDown then
    SetTimer(Card^.WatchdogTimer, Milliseconds, Card^.WatchdogCall);
end;

{ igc_up. }
procedure UpCard(Card: PIgcCard);
begin
  { hardware has been reset, we need to reload some things }
  IgcConfigure(Card^.Adapter);
  Card^.Adapter.IsDown := False;
  if Card^.Adapter.UsesMsix then
    IgcConfigureMsix(Card^.Adapter)
  else
    IgcAssignVector(Card^.Adapter, Card^.Adapter.QueueVectors[0], 0);
  { Clear any pending interrupts. }
  IgcRead(Card^.Adapter.Hardware, IgcIcr);
  IgcInterruptsEnable(Card^.Adapter);
  StartTransmitQueues(Card);
  { start the watchdog. }
  Card^.Adapter.Hardware.Mac.GetLinkStatus := True;
  QueueWork(Card, WorkWatchdog);
end;

{ __igc_open. }
function OpenCard(Card: PIgcCard): Boolean;
begin
  Result := False;
  if Card^.Card.Link.IsUp then
    SetCarrier(Card, False);
  if not SetupAllResources(Card) then
  begin
    IgcReset(Card^.Adapter);
    Exit;
  end;
  IgcPowerUpLink(Card^.Adapter);
  SetReceiveModeLocked(Card);
  IgcConfigure(Card^.Adapter);
  if not RequestInterrupts(Card) then
  begin
    IgcReleaseHardwareControl(Card^.Adapter);
    IgcPowerDownPhyCopperBase(Card^.Adapter.Hardware);
    FreeAllResources(Card);
    IgcReset(Card^.Adapter);
    Exit;
  end;
  Card^.Adapter.IsDown := False;
  Card^.Adapter.Running := True;
  { Clear any pending interrupts. }
  IgcRead(Card^.Adapter.Hardware, IgcIcr);
  IgcInterruptsEnable(Card^.Adapter);
  StartTransmitQueues(Card);
  { start the watchdog. }
  Card^.Adapter.Hardware.Mac.GetLinkStatus := True;
  QueueWork(Card, WorkWatchdog);
  Result := True;
end;

{ __igc_close. }
procedure CloseCard(Card: PIgcCard);
begin
  DownCard(Card);
  IgcReleaseHardwareControl(Card^.Adapter);
  FreeInterrupts(Card);
  FreeAllResources(Card);
end;

{ igc_reset_task with igc_reinit_locked. }
procedure ResetTaskLocked(Card: PIgcCard);
begin
  { If we're already down or resetting, just bail }
  if Card^.Adapter.IsDown or Card^.Resetting or Card^.Stopped then
    Exit;
  Card^.Resetting := True;
  Report(Card, 'Reset adapter');
  DownCard(Card);
  UpCard(Card);
  Card^.Resetting := False;
end;

function FlowControlText(Control: LongWord): PChar;
begin
  if ((Control and IgcCtrlTfce) <> 0) and ((Control and IgcCtrlRfce) <> 0) then
    Result := 'RX/TX'
  else if (Control and IgcCtrlRfce) <> 0 then
    Result := 'RX'
  else if (Control and IgcCtrlTfce) <> 0 then
    Result := 'TX'
  else
    Result := 'None';
end;

{ The network layer's transmit watchdog (dev_watchdog): a queue stopped
  with its oldest frame sent longer ago than watchdog_timeo. }
function TransmitTimedOut(Card: PIgcCard; Now: QWord): Boolean;
var
  Index: Integer;
  Ring: PIgcRing;
begin
  Result := False;
  for Index := 0 to Integer(Card^.Adapter.NumTxQueues) - 1 do
  begin
    Ring := @Card^.Adapter.TxRings[Index];
    if Ring^.Stopped and (Ring^.Slots <> nil) and Ring^.Slots[Ring^.NextToClean].InFlight and
      (Now > Ring^.Slots[Ring^.NextToClean].TimeStamp + TransmitTimeoutMilliseconds) then
      Exit(True);
  end;
end;

{ igc_watchdog_task. }
procedure WatchdogTaskLocked(Card: PIgcCard);
var
  Adapter: PIgcAdapter;
  Link: Boolean;
  Control: LongWord;
  PhyData: Word;
  RetryCount: Integer;
  Index: Integer;
  Eics: LongWord;
  Ring: PIgcRing;
  Now: QWord;
begin
  Adapter := @Card^.Adapter;
  if Adapter^.IsDown or Card^.Stopped then
    Exit;
  Now := UptimeMilliseconds;
  Link := IgcHasLink(Adapter^, Now);
  if (Adapter^.Flags and IgcFlagNeedLinkUpdate) <> 0 then
  begin
    if Now > Adapter^.LinkCheckTimeout + 1000 then
      Adapter^.Flags := Adapter^.Flags and not IgcFlagNeedLinkUpdate
    else
      Link := False;
  end;
  if Link then
  begin
    if not Adapter^.CarrierOk then
    begin
      IgcGetSpeedAndDuplex(Adapter^.Hardware, Adapter^.LinkSpeed, Adapter^.LinkDuplex);
      Control := IgcRead(Adapter^.Hardware, IgcCtrl);
      { Link status message must follow this format }
      BeginCardMessage(Card);
      DebugWrite('NIC Link is Up ');
      DebugWriteDecimal(Adapter^.LinkSpeed);
      DebugWrite(' Mbps ');
      if Adapter^.LinkDuplex = FullDuplex then
        DebugWrite('Full')
      else
        DebugWrite('Half');
      DebugWrite(' Duplex, Flow Control: ');
      DebugWriteLine(FlowControlText(Control));
      DebugEndMessage;
      { disable EEE if enabled }
      if ((Adapter^.Flags and IgcFlagEee) <> 0) and (Adapter^.LinkDuplex = HalfDuplex) then
      begin
        Report(Card, 'EEE Disabled: unsupported at half duplex. Re-enable using ethtool when at full duplex');
        Adapter^.Hardware.EeeEnable := False;
        Adapter^.Flags := Adapter^.Flags and not IgcFlagEee;
      end;
      { check if SmartSpeed worked }
      IgcCheckDownshift(Adapter^.Hardware);
      if Adapter^.Hardware.Phy.SpeedDowngraded then
        Report(Card, 'Link Speed was downgraded by SmartSpeed');
      { adjust timeout factor according to speed/duplex }
      Adapter^.TxTimeoutFactor := 1;
      if Adapter^.LinkSpeed = Speed10 then
        Adapter^.TxTimeoutFactor := 14;
      if Adapter^.LinkSpeed = Speed1000 then
      begin
        { wait for Remote receiver status OK }
        RetryCount := 20;
        repeat
          if IgcReadPhyRegister(Adapter^.Hardware, Phy1000tStatus, PhyData) <> 0 then
          begin
            Report(Card, 'read 1000Base-T Status Reg');
            Break;
          end;
          if ((PhyData and Sr1000tRemoteRxStatus) = 0) and (RetryCount <> 0) then
          begin
            SleepMilliseconds(100);
            Dec(RetryCount);
            Continue;
          end;
          if RetryCount = 0 then
            Report(Card, 'exceed max 2 second');
          Break;
        until False;
      end;
      SetCarrier(Card, True);
    end;
  end
  else if Adapter^.CarrierOk then
  begin
    Adapter^.LinkSpeed := 0;
    Adapter^.LinkDuplex := 0;
    { Links status message must follow this format }
    Report(Card, 'NIC Link is Down');
    SetCarrier(Card, False);
    RequestDevicePowerIdle(Card^.Node);
  end;
  IgcUpdateStatistics(Adapter^);
  CopyNetworkStatistics(Card);
  for Index := 0 to Integer(Adapter^.NumTxQueues) - 1 do
  begin
    Ring := @Adapter^.TxRings[Index];
    if not Adapter^.CarrierOk then
      { We've lost link, so the controller stops DMA, but we've got
        queued Tx work that's never going to get done, so reset
        controller to flush Tx. }
      if IgcDescriptorsUnused(Ring^) + 1 < Ring^.Count then
      begin
        Inc(Adapter^.TxTimeoutCount);
        QueueWork(Card, WorkReset);
        { return immediately since reset is imminent }
        Exit;
      end;
    { Force detection of hung controller every watchdog period }
    Ring^.DetectHang := True;
  end;
  { Cause software interrupt to ensure Rx ring is cleaned }
  if (Adapter^.Flags and IgcFlagHasMsix) <> 0 then
  begin
    Eics := 0;
    for Index := 0 to Integer(Adapter^.NumQueueVectors) - 1 do
    begin
      Ring := Adapter^.QueueVectors[Index].Rx.Ring;
      if (Ring <> nil) and Ring^.AllocationFailed then
      begin
        Eics := Eics or Adapter^.QueueVectors[Index].EimsValue;
        Ring^.AllocationFailed := False;
      end;
    end;
    if Eics <> 0 then
      IgcWrite(Adapter^.Hardware, IgcEics, Eics);
  end
  else if Adapter^.RxRings[0].AllocationFailed then
  begin
    Adapter^.RxRings[0].AllocationFailed := False;
    IgcWrite(Adapter^.Hardware, IgcIcs, IgcIcsRxdmt0);
  end;
  { The network layer's transmit watchdog: igc_tx_timeout. }
  if TransmitTimedOut(Card, Now) then
  begin
    Report(Card, 'transmit queue timed out');
    Inc(Adapter^.TxTimeoutCount);
    QueueWork(Card, WorkReset);
    if Adapter^.UsesMsix then
      IgcWrite(Adapter^.Hardware, IgcEics, Adapter^.EimsEnableMask and not Adapter^.EimsOther);
  end;
  { Reset the timer }
  if (Adapter^.Flags and IgcFlagNeedLinkUpdate) <> 0 then
    ArmWatchdog(Card, 1000)
  else
    ArmWatchdog(Card, 2000);
end;

procedure WatchdogTimerExpired(Context: Pointer);
begin
  QueueWork(PIgcCard(Context), WorkWatchdog);
end;

procedure RunWorker(Context: Pointer);
var
  Card: PIgcCard;
  Work: PtrUInt;
begin
  Card := PIgcCard(Context);
  repeat
    WaitForEventWithOptions(Card^.WorkEvent, 1000, False);
    if Card^.WorkerStopping then
      Break;
    Work := AtomicExchange(Card^.WorkPending, 0);
    if Work = 0 then
      Continue;
    AcquireMutex(Card^.Lock);
    if Card^.Adapter.Hardware.Removed and not Card^.LinkLostReported then
    begin
      Card^.LinkLostReported := True;
      Report(Card, 'PCIe link lost, device now detached');
    end;
    if not Card^.Stopped and not Card^.Adapter.Hardware.Removed then
    begin
      if (Work and WorkReset) <> 0 then
        ResetTaskLocked(Card);
      if ((Work and WorkReceiveMode) <> 0) and not Card^.Adapter.IsDown then
        SetReceiveModeLocked(Card);
      if (Work and WorkWatchdog) <> 0 then
        WatchdogTaskLocked(Card);
    end;
    ReleaseMutex(Card^.Lock);
  until Card^.WorkerStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Card^.WorkerEnded);
end;

procedure StartWorker(Card: PIgcCard);
begin
  InitializeEvent(Card^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Card^.WorkerEnded, EventKindNotification, False);
  Card^.WorkerStarted := CreateSystemThread(@RunWorker, Card, WorkerPriority, 'igc-work', False,
    WorkerStackBytes) <> nil;
end;

function StopWorker(Card: PIgcCard): Boolean;
begin
  Result := True;
  if not Card^.WorkerStarted then
    Exit;
  Card^.WorkerStopping := True;
  SignalEvent(Card^.WorkEvent);
  Result := WaitForEventWithOptions(Card^.WorkerEnded, WorkerEndMilliseconds, False) = WaitSignaled;
  if Result then
    Card^.WorkerStarted := False;
end;

{ --- The health reporter ------------------------------------------------------------- }

procedure DiagnoseCard(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
var
  Card: PIgcCard;
  Position: PtrUInt;

  procedure Append(Piece: PChar);
  begin
    while (Piece^ <> #0) and (Position + 1 < Capacity) do
    begin
      Text[Position] := Piece^;
      Inc(Position);
      Inc(Piece);
    end;
    Text[Position] := #0;
  end;

begin
  Card := PIgcCard(Context);
  Position := 0;
  if Capacity = 0 then
    Exit;
  Text[0] := #0;
  if Card^.Adapter.Hardware.Removed then
    Append('device gone from the bus')
  else if Card^.Adapter.IsDown then
    Append('down')
  else if Card^.Adapter.CarrierOk then
    Append('link up')
  else
    Append('link down');
end;

function RecoverCard(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Context);
  AcquireMutex(Card^.Lock);
  Result := not Card^.Adapter.Hardware.Removed and not Card^.Stopped;
  if Result then
    ResetTaskLocked(Card);
  ReleaseMutex(Card^.Lock);
end;

const
  ResetReporterDescription: THealthReporterDescription = (Name: 'reset'; Diagnose: @DiagnoseCard; Dump: nil;
    Recover: @RecoverCard; GraceMilliseconds: 0; BurstMilliseconds: 0);

{ --- Probe ------------------------------------------------------------------------------ }

procedure FreeCard(Card: PIgcCard);
begin
  FreeAllResources(Card);
  if Card^.Registers <> nil then
    UnmapDeviceMemory(Card^.Registers, Card^.RegistersBytes);
  FreeKernelMemory(Card);
end;

function DescriptionOf(DeviceId: Word): PChar;
begin
  case DeviceId of
    IgcDevIdI225Lm: Result := 'Intel I225-LM';
    IgcDevIdI225V: Result := 'Intel I225-V';
    IgcDevIdI225I: Result := 'Intel I225-I';
    IgcDevIdI220V: Result := 'Intel I220-V';
    IgcDevIdI225K: Result := 'Intel I225-K';
    IgcDevIdI225K2: Result := 'Intel I225-K2';
    IgcDevIdI226K: Result := 'Intel I226-K';
    IgcDevIdI225Lmvp: Result := 'Intel I225-LMvP';
    IgcDevIdI226Lmvp: Result := 'Intel I226-LMvP';
    IgcDevIdI225It: Result := 'Intel I225-IT';
    IgcDevIdI226Lm: Result := 'Intel I226-LM';
    IgcDevIdI226V: Result := 'Intel I226-V';
    IgcDevIdI226It: Result := 'Intel I226-IT';
    IgcDevIdI221V: Result := 'Intel I221-V';
    IgcDevIdI226BlankNvm: Result := 'Intel I226 (blank NVM)';
    IgcDevIdI225BlankNvm: Result := 'Intel I225 (blank NVM)';
  else
    Result := 'Intel I225/I226';
  end;
end;

procedure DisableL12(Card: PIgcCard);
begin
  { Disable ASPM L1.2 on I226 devices to avoid packet loss }
  if IgcIsDeviceIdI226(Card^.Adapter.Hardware.DeviceId) then
    PciDisableLinkStates(Card^.Pci, PciLinkStateL12);
end;

function ProbeCard(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Card: PIgcCard;
  Bar: TPciBar;
  Hardware: PIgcHardware;
  Address: TEthernetAddress;
  Routines: TNetworkDriverRoutines;
  Status: LongInt;
begin
  Result := False;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  Card := PIgcCard(AllocateZeroedKernelMemory(SizeOf(TIgcCard)));
  if Card = nil then
    Exit;
  Card^.Node := Node;
  Card^.Pci := Pci;
  Card^.Adapter.IsDown := True;
  Hardware := @Card^.Adapter.Hardware;
  GetPciFunctionDmaAttributes(Pci, Card^.Dma);
  PciEnableDevice(Pci, True);
  { PCI config space info }
  Hardware^.VendorId := Pci^.VendorId;
  Hardware^.DeviceId := Pci^.DeviceId;
  Hardware^.RevisionId := Pci^.Revision;
  Hardware^.SubsystemVendorId := PciRead16(Pci, PciSubsystemVendor);
  Hardware^.SubsystemDeviceId := PciRead16(Pci, PciSubsystemDevice);
  Hardware^.BusFunction := Pci^.FunctionNumber;
  Card^.Description := DescriptionOf(Pci^.DeviceId);
  DisableL12(Card);
  SavePciFunctionConfiguration(Pci, Card^.SavedConfiguration);
  Card^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Card^.RegistersBytes := Bar.SizeInBytes;
  if Card^.Registers = nil then
  begin
    FreeCard(Card);
    Exit;
  end;
  Hardware^.Access.Context := Card;
  Hardware^.Access.Read := @ReadRegister;
  Hardware^.Access.Write := @WriteRegister;
  Hardware^.Access.Wait := @WaitRoutine;
  InitializeMutex(Card^.Lock);
  InitializeDeferredCall(Card^.OtherCall, @ServiceOtherCauses, Card);
  InitializeDeferredCall(Card^.WatchdogCall, @WatchdogTimerExpired, Card);
  InitializeTimer(Card^.WatchdogTimer);
  { Initialize skew-specific constants }
  Status := IgcGetInvariantsBase(Hardware^);
  if Status <> 0 then
  begin
    ReportNumber(Card, 'the invariants could not be read: ', Status);
    FreeCard(Card);
    Exit;
  end;
  { igc_sw_init }
  IgcInitializeSoftware(Card^.Adapter, OnlineProcessorCount);
  FillRandom(@Card^.Adapter.RssKey[0], IgcRssKeySize);
  InitializeInterruptScheme(Card);
  { Explicitly disable IRQ since the NIC can be in any state. }
  IgcInterruptsDisable(Card^.Adapter);
  { before reading the NVM, reset the controller to put the device in a
    known good starting state }
  IgcResetHardwareBase(Hardware^);
  if IgcFlashIsPresent(Hardware^) then
    if IgcValidateNvmChecksum(Hardware^) < 0 then
    begin
      Report(Card, 'The NVM Checksum Is Not Valid');
      FreeCard(Card);
      Exit;
    end;
  { copy the MAC address out of the NVM }
  if IgcReadMacAddress(Hardware^) <> 0 then
    Report(Card, 'NVM Read Error');
  CopyMemory(@Address[0], @Hardware^.Mac.Address[0], EthernetAddressLength);
  if not EthernetAddressIsUsable(Address) then
  begin
    Report(Card, 'Invalid MAC Address');
    FreeCard(Card);
    Exit;
  end;
  { configure RXPBSIZE and TXPBSIZE }
  IgcWrite(Hardware^, IgcRxpbs, IgcRxpbsizeExpBmcDefault);
  IgcWrite(Hardware^, IgcTxpbs, IgcTxpbsizeDefault);
  { Initialize link properties that are user-changeable }
  Card^.Adapter.FlowControlAutoneg := True;
  Hardware^.Phy.AutonegAdvertised := $AF;
  Hardware^.Mac.AutonegEnabled := True;
  Hardware^.FlowControl.RequestedMode := IgcFcDefault;
  Hardware^.FlowControl.CurrentMode := IgcFcDefault;
  { By default, support wake on port A }
  Card^.Adapter.Flags := Card^.Adapter.Flags or IgcFlagWolSupported;
  Card^.Adapter.Wol := Card^.Adapter.Wol or IgcWufcMag;
  { reset the hardware with the new settings }
  IgcReset(Card^.Adapter);
  { let the f/w know that the h/w is now under the control of the
    driver. }
  IgcGetHardwareControl(Card^.Adapter);
  { Disable EEE for internal PHY devices }
  Hardware^.EeeEnable := False;
  Card^.Adapter.Flags := Card^.Adapter.Flags and not IgcFlagEee;
  IgcSetEeeI225(Hardware^, False, False, False);
  { ethtool's firmware version: NVM image and gPHY firmware. }
  Card^.NvmVersion := 0;
  IgcReadNvm(Hardware^, IgcNvmDevStarter, 1, @Card^.NvmVersion);
  Card^.PhyFirmwareVersion := IgcReadPhyFirmwareVersion(Hardware^);

  Routines.Transmit := @TransmitFrame;
  Routines.LinkUp := @LinkIsUp;
  Routines.Kind := NetworkAdapterKindEthernet;
  Routines.SetMulticastFilter := @SetMulticastFilter;
  Card^.Card.InterruptDescription := 'none';
  Card^.Card.Link.IsUp := False;
  StartWorker(Card);
  AcquireMutex(Card^.Lock);
  if not OpenCard(Card) then
  begin
    ReleaseMutex(Card^.Lock);
    Report(Card, 'the card could not be opened');
    StopWorker(Card);
    IgcReleaseHardwareControl(Card^.Adapter);
    FreeCard(Card);
    Exit;
  end;
  { Registered under the lock: the worker's first watchdog may be
    deciding the link meanwhile. }
  if not AddNetworkCard(@Card^.Card, Routines, Card, Address, Card^.Description) then
  begin
    Report(Card, 'the adapter could not be registered');
    Card^.Stopped := True;
    CloseCard(Card);
    ReleaseMutex(Card^.Lock);
    StopWorker(Card);
    FreeCard(Card);
    Exit;
  end;
  ReleaseMutex(Card^.Lock);
  BeginCardMessage(Card);
  DebugWrite('MAC: ');
  DebugWriteEthernetAddress(Address);
  DebugWrite(', firmware ');
  DebugWriteHex(Card^.NvmVersion, 1);
  DebugWrite(':');
  DebugWriteHex(Card^.PhyFirmwareVersion, 1);
  DebugWrite(', ');
  DebugWriteDecimal(Card^.Adapter.NumRxQueues);
  DebugWrite(' rx and ');
  DebugWriteDecimal(Card^.Adapter.NumTxQueues);
  DebugWrite(' tx queues by ');
  DebugWriteLine(Card^.Card.InterruptDescription);
  DebugEndMessage;
  Node^.DriverContext := Card;
  Card^.Reporter := RegisterHealthReporter(Node, ResetReporterDescription, Card);
  { The runtime power Linux's igc takes part in (forbidden until
    allowed, as Linux's PCI default). }
  SetDevicePowerDelay(Node, RuntimeSuspendDelayMilliseconds);
  DeviceSupportsRuntimePower(Node);
  Result := True;
end;

{ --- Stop and removal ---------------------------------------------------------------------- }

function StopIgcDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  if Card^.Reporter <> nil then
  begin
    UnregisterHealthReporter(Card^.Reporter);
    Card^.Reporter := nil;
  end;
  AcquireMutex(Card^.Lock);
  Card^.Stopped := True;
  if Card^.Adapter.Running then
    CloseCard(Card);
  Card^.Adapter.Running := False;
  ReleaseMutex(Card^.Lock);
  Result := StopWorker(Card);
  CancelTimer(Card^.WatchdogTimer);
  CancelDeferredCall(Card^.WatchdogCall);
  CancelDeferredCall(Card^.OtherCall);
end;

procedure RemoveIgcDevice(Node: PDeviceNode);
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  RemoveNetworkCard(@Card^.Card);
  FreeCard(Card);
  Node^.DriverContext := nil;
end;

{ --- Power ------------------------------------------------------------------------------------ }

{ __igc_shutdown. WakeFilters: adapter->wol, or IGC_WUFC_LNKC at
  runtime. Answers whether the device is to wake. }
function ShutdownCard(Card: PIgcCard; WakeFilters: LongWord): Boolean;
begin
  AcquireMutex(Card^.Lock);
  Card^.Detached := True;
  if Card^.Adapter.Running then
    CloseCard(Card);
  ReleaseMutex(Card^.Lock);
  CancelTimer(Card^.WatchdogTimer);
  CancelDeferredCall(Card^.WatchdogCall);
  Result := IgcShutdownHardware(Card^.Adapter, WakeFilters);
  { pci_disable_device }
  PciWrite16(Card^.Pci, PciConfigurationCommand,
    PciRead16(Card^.Pci, PciConfigurationCommand) and not PciCommandBusMaster);
end;

{ igc_deliver_wake_packet. }
procedure DeliverWakePacket(Card: PIgcCard);
var
  Length: LongWord;
  Packet: array[0..IgcWupmBytes - 1] of Byte;
  Index: Integer;
begin
  Length := IgcRead(Card^.Adapter.Hardware, IgcWupl) and IgcWuplMask;
  { WUPM stores only the first 128 bytes of the wake packet. Read the
    packet only if we have the whole thing. }
  if (Length = 0) or (Length > IgcWupmBytes) then
    Exit;
  { Ensure reads are 32-bit aligned }
  for Index := 0 to Integer((Length + 3) div 4) - 1 do
    PLongWord(@Packet[Index * 4])^ := IgcRead(Card^.Adapter.Hardware, IgcWupmReg(Index));
  if Card^.Card.Adapter <> nil then
    NetworkFrameReceived(Card^.Card.Adapter, @Packet[0], Length);
end;

{ __igc_resume (the bus brought the function to D0 and restored its
  configuration). }
function ResumeCard(Card: PIgcCard): Boolean;
var
  WakeStatus: LongWord;
begin
  Result := False;
  if Card^.Pci^.Removed then
    Exit;
  PciEnableDevice(Card^.Pci, True);
  DisableL12(Card);
  AcquireMutex(Card^.Lock);
  InitializeInterruptScheme(Card);
  WakeStatus := IgcResumeHardware(Card^.Adapter);
  if (WakeStatus and WakePktWus) <> 0 then
    DeliverWakePacket(Card);
  Card^.Detached := False;
  Result := True;
  if Card^.Adapter.Running and not Card^.Stopped then
    Result := OpenCard(Card);
  ReleaseMutex(Card^.Lock);
end;

function SuspendIgcDevice(Node: PDeviceNode): Boolean;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  WakePciFunctionFromD3(Node, ShutdownCard(Card, Card^.Adapter.Wol));
  Result := True;
end;

procedure ResumeIgcDevice(Node: PDeviceNode);
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  WakePciFunctionFromD3(Node, False);
  if not ResumeCard(Card) then
    Report(Card, 'the card did not come back after waking')
  else if Card^.Card.Adapter <> nil then
    NetworkCardWoke(@Card^.Card);
end;

function RuntimeSuspendIgcDevice(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  ShutdownCard(PIgcCard(Node^.DriverContext), IgcWufcLnkc);
  Result := RuntimePowerDone;
end;

function RuntimeResumeIgcDevice(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  if ResumeCard(PIgcCard(Node^.DriverContext)) then
    Result := RuntimePowerDone
  else
    Result := RuntimePowerFailed;
end;

{ igc_runtime_idle: suspend only once the link is gone (the delay is
  pm_schedule_suspend's 5 s). }
function RuntimeIdleIgcDevice(Node: PDeviceNode): Boolean;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  AcquireMutex(Card^.Lock);
  Result := Card^.Adapter.IsDown or not IgcHasLink(Card^.Adapter, UptimeMilliseconds);
  ReleaseMutex(Card^.Lock);
end;

{ --- PCI Express error recovery ------------------------------------------------------------------ }

{ igc_io_error_detected. The card is closed rather than only taken
  down: its MSI-X table goes with the reset and is set up again by the
  open in igc_io_resume. }
function IgcErrorDetected(Node: PDeviceNode; State: TPciChannelState): TPciRecoveryVote;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  AcquireMutex(Card^.Lock);
  Card^.Detached := True;
  if State = PciChannelPermanentFailure then
  begin
    ReleaseMutex(Card^.Lock);
    Exit(PciRecoveryDisconnect);
  end;
  if Card^.Adapter.Running then
    CloseCard(Card);
  ReleaseMutex(Card^.Lock);
  PciWrite16(Card^.Pci, PciConfigurationCommand,
    PciRead16(Card^.Pci, PciConfigurationCommand) and not PciCommandBusMaster);
  { Request a slot reset. }
  Result := PciRecoveryNeedReset;
end;

{ igc_io_slot_reset. }
function IgcSlotReset(Node: PDeviceNode): TPciRecoveryVote;
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  if Card^.Pci^.Removed then
    Exit(PciRecoveryDisconnect);
  RestorePciFunctionConfiguration(Card^.Pci, Card^.SavedConfiguration);
  PciEnableDevice(Card^.Pci, True);
  WakePciFunctionFromD3(Node, False);
  DisableL12(Card);
  AcquireMutex(Card^.Lock);
  { In case of PCI error, adapter loses its HW address so we should
    re-assign it here. }
  Card^.Adapter.Hardware.Removed := False;
  Card^.LinkLostReported := False;
  IgcReset(Card^.Adapter);
  IgcWrite(Card^.Adapter.Hardware, IgcWus, $FFFFFFFF);
  ReleaseMutex(Card^.Lock);
  Result := PciRecoveryRecovered;
end;

{ igc_io_resume. }
procedure IgcResumeAfterError(Node: PDeviceNode);
var
  Card: PIgcCard;
begin
  Card := PIgcCard(Node^.DriverContext);
  AcquireMutex(Card^.Lock);
  if Card^.Adapter.Running and not Card^.Stopped then
  begin
    InitializeInterruptScheme(Card);
    if not OpenCard(Card) then
    begin
      ReleaseMutex(Card^.Lock);
      Report(Card, 'igc_open failed after reset');
      Exit;
    end;
  end;
  Card^.Detached := False;
  { let the f/w know that the h/w is now under the control of the
    driver. }
  IgcGetHardwareControl(Card^.Adapter);
  ReleaseMutex(Card^.Lock);
end;

{ --- Registration ------------------------------------------------------------------------------- }

const
  IgcDeviceIds: array[0..15] of Word = (IgcDevIdI225Lm, IgcDevIdI225V, IgcDevIdI225I, IgcDevIdI220V,
    IgcDevIdI225K, IgcDevIdI225K2, IgcDevIdI226K, IgcDevIdI225Lmvp, IgcDevIdI226Lmvp, IgcDevIdI225It,
    IgcDevIdI226Lm, IgcDevIdI226V, IgcDevIdI226It, IgcDevIdI221V, IgcDevIdI226BlankNvm, IgcDevIdI225BlankNvm);

var
  IgcMatches: array[0..High(IgcDeviceIds) + 1] of TDeviceMatch;
  IgcDescription: TDriverDescription;

function StartIgcDevice(Node: PDeviceNode): TDeviceStartStatus;
begin
  if ProbeCard(Node, PciOfNode(Node)) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

procedure RegisterIgcDriver;
var
  Index: Integer;
begin
  for Index := 0 to High(IgcDeviceIds) do
    IgcMatches[Index] := PciDeviceMatch(IntelVendorId, IgcDeviceIds[Index], nil);
  IgcMatches[High(IgcDeviceIds) + 1] := EndOfMatches;
  RegisterPciDriver(IgcDescription, 'igc', @IgcMatches[0], DeviceServiceIoSystem, @StartIgcDevice);
  IgcDescription.StopDevice := @StopIgcDevice;
  IgcDescription.RemoveDevice := @RemoveIgcDevice;
  IgcDescription.Suspend := @SuspendIgcDevice;
  IgcDescription.Resume := @ResumeIgcDevice;
  IgcDescription.RuntimeSuspend := @RuntimeSuspendIgcDevice;
  IgcDescription.RuntimeResume := @RuntimeResumeIgcDevice;
  IgcDescription.RuntimeIdle := @RuntimeIdleIgcDevice;
  IgcDescription.ErrorDetected := @IgcErrorDetected;
  IgcDescription.LinkReset := @IgcSlotReset;
  IgcDescription.ResumeAfterError := @IgcResumeAfterError;
  { dev_pm_set_driver_flags(DPM_FLAG_NO_DIRECT_COMPLETE). }
  IgcDescription.Flags := IgcDescription.Flags or DriverFlagNoDirectComplete;
end;

end.
