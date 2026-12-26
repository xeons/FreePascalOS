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
  Virtio network cards (the network card of QEMU and other hypervisors).

  Each card becomes a network adapter (Io.NetworkAdapters). It has two
  queues: the receive queue, which always holds a buffer of 2 KiB per
  descriptor for the card to fill (a 12-byte virtio header, then the
  frame), and the transmit queue, where each frame goes as one buffer
  with its header in front. No offloads are asked for (no checksum or
  segmentation offload, no merged buffers), so every frame is a plain
  Ethernet frame of at most 1514 bytes.

  Both queues and configuration changes (the link) interrupt through
  MSI-X entry 0; the deferred routine hands each received frame to the
  network layer and gives its buffer back, takes back the transmit
  buffers the card is done with, and reports a changed link. A card
  without MSI-X is polled every 10 ms by a timer. Transmit runs at any
  level up to dispatch: it takes a free transmit buffer (or says it has
  none, and the deferred routine says when it has one again).

  Suspend to RAM: the card is marked suspended (Transmit refuses
  frames, which wait in the network layer); waking resets it, gives it
  its queues and receive buffers again and reports it ready.
}
unit Drivers.VirtioNet;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of virtio network devices on PCI (modern and transitional). }
procedure RegisterVirtioNetDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.Random,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Memory.KernelHeap,
  Io.Pci,
  Io.PowerManagement,
  Io.NetworkAdapters,
  Io.Dma,
  Drivers.NetworkBuffers,
  Drivers.VirtioPci,
  Drivers.VirtioUsedRing,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.SubFunctionMatching,
  Abi.SystemCalls;

const
  TransitionalNetworkDeviceId = $1000;
  FeatureMac = 5;
  FeatureStatus = 16;
  { struct virtio_net_hdr with num_buffers (always there in virtio 1.0);
    a legacy device (virtio-mmio version 1) without
    VIRTIO_NET_F_MRG_RXBUF has the 10 bytes before num_buffers. }
  ModernNetHeaderBytes = 12;
  LegacyNetHeaderBytes = 10;
  ReceiveQueueIndex = 0;
  TransmitQueueIndex = 1;
  BufferBytes = NetworkBufferBytes;
  ConfigurationStatusOffset = 6;
  StatusLinkUp = 1;
  PollMilliseconds = 10;

type
  { Streaming DMA buffers of the card (Drivers.NetworkBuffers). }
  TBufferSet = array[0..MaximumQueueSize - 1] of TNetworkBuffer;

  PVirtioNetCard = ^TVirtioNetCard;
  TVirtioNetCard = record
    Virtio: TVirtioDevice;
    { ModernNetHeaderBytes or LegacyNetHeaderBytes. }
    NetHeaderBytes: LongWord;
    ReceiveQueue: TVirtqueue;
    TransmitQueue: TVirtqueue;
    ReceiveBuffers: TBufferSet;
    TransmitBuffers: TBufferSet;
    { Transmit descriptors not in use. }
    TransmitFree: array[0..MaximumQueueSize - 1] of Word;
    TransmitFreeCount: Integer;
    { Transmit descriptors the card has and has not given back. }
    TransmitInFlight: array[0..MaximumQueueSize - 1] of Boolean;
    TransmitLock: TSpinLock;
    ReceiveLock: TSpinLock;
    { Transmit said it had no room: the network layer waits to hear. }
    TransmitWasRefused: Boolean;
    Suspended: Boolean;
    HasStatus: Boolean;
    LinkWasUp: Boolean;
    Address: TEthernetAddress;
    Adapter: PNetworkAdapter;
    Completion: TDeferredCall;
    PollTimer: TTimer;
    PollCall: TDeferredCall;
  end;

function AllocateBuffers(Card: PVirtioNetCard; var BufferSet: TBufferSet; Count: Integer): Boolean;
begin
  Result := AllocateNetworkBuffers(Card^.Virtio.Dma, @BufferSet[0], Count);
end;

{ Gives the card every receive buffer (descriptor N holds buffer N). }
procedure OfferAllReceiveBuffers(Card: PVirtioNetCard);
var
  Index: Word;
  Descriptor: PVirtqueueDescriptor;
begin
  Index := 0;
  while Index < Card^.ReceiveQueue.Size do
  begin
    Descriptor := @Card^.ReceiveQueue.Descriptors[Index];
    PrepareReceiveBuffer(Card^.Virtio.Dma, Card^.ReceiveBuffers[Index]);
    Descriptor^.Address := Card^.ReceiveBuffers[Index].DeviceAddress;
    Descriptor^.Length := BufferBytes;
    Descriptor^.Flags := VirtqueueDescriptorWrite;
    Descriptor^.Next := 0;
    OfferVirtqueueChain(Card^.ReceiveQueue, Index);
    Inc(Index);
  end;
end;

procedure FreeAllTransmitBuffers(Card: PVirtioNetCard);
var
  Index: Integer;
begin
  Card^.TransmitFreeCount := 0;
  for Index := Card^.TransmitQueue.Size - 1 downto 0 do
  begin
    Card^.TransmitFree[Card^.TransmitFreeCount] := Word(Index);
    Card^.TransmitInFlight[Index] := False;
    Inc(Card^.TransmitFreeCount);
  end;
end;

function LinkIsUpNow(Card: PVirtioNetCard): Boolean;
begin
  if not Card^.HasStatus then
    Exit(True);
  FullMemoryBarrier;
  Result := (PWord(Card^.Virtio.DeviceConfiguration + ConfigurationStatusOffset)^ and StatusLinkUp) <> 0;
end;

{ Takes back the transmit buffers the card is done with (TransmitLock
  held). True if Transmit had refused a frame and there is room now. }
function ReclaimTransmitBuffersLocked(Card: PVirtioNetCard): Boolean;
var
  Head: Word;
  Length: LongWord;
begin
  while TakeVirtqueueUsedChain(Card^.TransmitQueue, Head, Length) do
  begin
    { Only a descriptor that was handed out comes back (a card reporting
      one twice must not put it on the free list twice). }
    if Card^.TransmitInFlight[Head] and (Card^.TransmitFreeCount < Card^.TransmitQueue.Size) then
    begin
      Card^.TransmitInFlight[Head] := False;
      Card^.TransmitFree[Card^.TransmitFreeCount] := Head;
      Inc(Card^.TransmitFreeCount);
    end;
  end;
  Result := Card^.TransmitWasRefused and (Card^.TransmitFreeCount > 0);
  if Result then
    Card^.TransmitWasRefused := False;
end;

procedure HandleReceivedFrames(Card: PVirtioNetCard);
var
  Head: Word;
  Length: LongWord;
  FrameLength: LongWord;
  Offered: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Offered := False;
  PreviousLevel := AcquireSpinLock(Card^.ReceiveLock);
  while TakeVirtqueueUsedChain(Card^.ReceiveQueue, Head, Length) do
  begin
    { Head is one of the queue's descriptors (TakeVirtqueueUsedChain
      skips others); the length the card reports is clamped to the
      buffer, so a faulty card cannot make this read past it. }
    if UsedPayloadLength(Length, BufferBytes, Card^.NetHeaderBytes, FrameLength) and (FrameLength > 0) and
       (Card^.Adapter <> nil) then
    begin
      FinishReceiveBuffer(Card^.Virtio.Dma, Card^.ReceiveBuffers[Head], Card^.NetHeaderBytes + FrameLength);
      NetworkFrameReceived(Card^.Adapter, Card^.ReceiveBuffers[Head].Data + Card^.NetHeaderBytes, FrameLength);
    end;
    PrepareReceiveBuffer(Card^.Virtio.Dma, Card^.ReceiveBuffers[Head]);
    OfferVirtqueueChain(Card^.ReceiveQueue, Head);
    Offered := True;
  end;
  if Offered then
    NotifyVirtqueue(Card^.ReceiveQueue);
  ReleaseSpinLock(Card^.ReceiveLock, PreviousLevel);
end;

{ The deferred routine: what the card finished, and the link. }
procedure HandleCompletion(Context: Pointer);
var
  Card: PVirtioNetCard;
  RoomAgain: Boolean;
  LinkNow: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Card := PVirtioNetCard(Context);
  if Card^.Suspended then
    Exit;
  HandleReceivedFrames(Card);
  PreviousLevel := AcquireSpinLock(Card^.TransmitLock);
  RoomAgain := ReclaimTransmitBuffersLocked(Card);
  ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
  if RoomAgain and (Card^.Adapter <> nil) then
    NetworkTransmitReady(Card^.Adapter);
  LinkNow := LinkIsUpNow(Card);
  if LinkNow <> Card^.LinkWasUp then
  begin
    Card^.LinkWasUp := LinkNow;
    if Card^.Adapter <> nil then
      NetworkLinkChanged(Card^.Adapter);
  end;
end;

procedure HandleVirtioNetInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PVirtioNetCard(Context)^.Completion);
end;

{ Without MSI-X: the timer's deferred routine looks, and sets itself
  again. }
procedure PollCard(Context: Pointer);
var
  Card: PVirtioNetCard;
begin
  Card := PVirtioNetCard(Context);
  if Card^.Suspended then
    Exit;
  HandleCompletion(Card);
  SetTimer(Card^.PollTimer, PollMilliseconds, Card^.PollCall);
end;

function TransmitFrame(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Card: PVirtioNetCard;
  Head: Word;
  Buffer: PByte;
  FrameLength: LongWord;
  Descriptor: PVirtqueueDescriptor;
  PreviousLevel: TPriorityLevel;
begin
  Card := PVirtioNetCard(Context);
  if (Length = 0) or (Length > MaximumFrameBytes) then
    Exit(True);
  PreviousLevel := AcquireSpinLock(Card^.TransmitLock);
  if not Card^.Suspended then
    ReclaimTransmitBuffersLocked(Card);
  if Card^.Suspended or (Card^.TransmitFreeCount = 0) then
  begin
    Card^.TransmitWasRefused := True;
    ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
    Exit(False);
  end;
  Dec(Card^.TransmitFreeCount);
  Head := Card^.TransmitFree[Card^.TransmitFreeCount];
  Card^.TransmitInFlight[Head] := True;
  Buffer := Card^.TransmitBuffers[Head].Data;
  FillMemory(Buffer, Card^.NetHeaderBytes, 0);
  CopyMemory(Buffer + Card^.NetHeaderBytes, Frame, Length);
  FrameLength := Length;
  if FrameLength < MinimumFrameBytes then
  begin
    FillMemory(Buffer + Card^.NetHeaderBytes + Length, MinimumFrameBytes - Length, 0);
    FrameLength := MinimumFrameBytes;
  end;
  PrepareTransmitBuffer(Card^.Virtio.Dma, Card^.TransmitBuffers[Head], Card^.NetHeaderBytes + FrameLength);
  Descriptor := @Card^.TransmitQueue.Descriptors[Head];
  Descriptor^.Address := Card^.TransmitBuffers[Head].DeviceAddress;
  Descriptor^.Length := Card^.NetHeaderBytes + FrameLength;
  Descriptor^.Flags := 0;
  Descriptor^.Next := 0;
  OfferVirtqueueChain(Card^.TransmitQueue, Head);
  NotifyVirtqueue(Card^.TransmitQueue);
  ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
  Result := True;
end;

function ReportLink(Context: Pointer): Boolean;
begin
  Result := LinkIsUpNow(PVirtioNetCard(Context));
end;

procedure SuspendCard(Context: Pointer);
var
  Card: PVirtioNetCard;
  PreviousLevel: TPriorityLevel;
begin
  Card := PVirtioNetCard(Context);
  PreviousLevel := AcquireSpinLock(Card^.TransmitLock);
  Card^.Suspended := True;
  ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
  if not Card^.Virtio.UsesInterrupts then
  begin
    { Twice: a call that was running may have set the timer again. }
    CancelTimer(Card^.PollTimer);
    CancelDeferredCall(Card^.PollCall);
    CancelTimer(Card^.PollTimer);
  end;
  CancelDeferredCall(Card^.Completion);
end;

procedure ResumeCard(Context: Pointer);
var
  Card: PVirtioNetCard;
  Queues: array[0..1] of PVirtqueue;
  PreviousLevel: TPriorityLevel;
begin
  Card := PVirtioNetCard(Context);
  Queues[0] := @Card^.ReceiveQueue;
  Queues[1] := @Card^.TransmitQueue;
  if not RestartVirtioDeviceQueues(Card^.Virtio, @Queues[0], 2) then
    Exit;
  PreviousLevel := AcquireSpinLock(Card^.ReceiveLock);
  OfferAllReceiveBuffers(Card);
  NotifyVirtqueue(Card^.ReceiveQueue);
  ReleaseSpinLock(Card^.ReceiveLock, PreviousLevel);
  PreviousLevel := AcquireSpinLock(Card^.TransmitLock);
  FreeAllTransmitBuffers(Card);
  Card^.TransmitWasRefused := False;
  Card^.Suspended := False;
  ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
  if not Card^.Virtio.UsesInterrupts then
    SetTimer(Card^.PollTimer, PollMilliseconds, Card^.PollCall);
  Card^.LinkWasUp := LinkIsUpNow(Card);
  NetworkLinkChanged(Card^.Adapter);
  NetworkTransmitReady(Card^.Adapter);
end;

{ --- Stop and removal (docs/architecture/stop-and-start.md) ------------- }

{ Nothing reaches the card any more: transmits refused, the poll and
  the completion cancelled, the device reset and its interrupt taken
  away. }
procedure StopCard(Card: PVirtioNetCard);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Card^.TransmitLock);
  Card^.Suspended := True;
  ReleaseSpinLock(Card^.TransmitLock, PreviousLevel);
  CancelTimer(Card^.PollTimer);
  CancelDeferredCall(Card^.PollCall);
  CancelTimer(Card^.PollTimer);
  StopVirtioDevice(Card^.Virtio, @HandleVirtioNetInterrupt, Card);
  { After the interrupt is gone: nothing queues it again. }
  CancelDeferredCall(Card^.Completion);
end;

{ What SetUpCard took (any part of it). }
procedure FreeCard(Card: PVirtioNetCard);
begin
  FreeNetworkBuffers(@Card^.ReceiveBuffers[0], MaximumQueueSize);
  FreeNetworkBuffers(@Card^.TransmitBuffers[0], MaximumQueueSize);
  FreeVirtqueue(Card^.ReceiveQueue);
  FreeVirtqueue(Card^.TransmitQueue);
  CloseVirtioDevice(Card^.Virtio);
  FreeKernelMemory(Card);
end;

function StopVirtioNetDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  StopCard(PVirtioNetCard(Node^.DriverContext));
  Result := True;
end;

procedure RemoveVirtioNetDevice(Node: PDeviceNode);
begin
  { The adapter is the network layer's: held or failing (Io.NetworkAdapters)
    until a driver registers on this node again. }
  FreeCard(PVirtioNetCard(Node^.DriverContext));
  Node^.DriverContext := nil;
end;

procedure ReadAddress(Card: PVirtioNetCard; Accepted: QWord);
var
  Index: Integer;
  Random: QWord;
begin
  if (Accepted and (QWord(1) shl FeatureMac)) <> 0 then
  begin
    for Index := 0 to EthernetAddressLength - 1 do
      Card^.Address[Index] := Card^.Virtio.DeviceConfiguration[Index];
    Exit;
  end;
  { None given: a locally administered one of our own. }
  Random := RandomQWord;
  Card^.Address[0] := $52;
  Card^.Address[1] := $54;
  Card^.Address[2] := $00;
  Card^.Address[3] := Byte(Random);
  Card^.Address[4] := Byte(Random shr 8);
  Card^.Address[5] := Byte(Random shr 16);
end;

function SetUpCard(Card: PVirtioNetCard; Node: PDeviceNode): Boolean;
var
  Accepted: QWord;
  Queues: array[0..1] of PVirtqueue;
begin
  Result := False;
  if not OpenVirtioNodeDevice(Node, Card^.Virtio) then
    Exit;
  if not NegotiateVirtioFeatures(Card^.Virtio, (QWord(1) shl FeatureMac) or (QWord(1) shl FeatureStatus),
       Accepted) or
     not SetUpVirtqueue(Card^.Virtio, ReceiveQueueIndex, Card^.ReceiveQueue) or
     not SetUpVirtqueue(Card^.Virtio, TransmitQueueIndex, Card^.TransmitQueue) or
     not AllocateBuffers(Card, Card^.ReceiveBuffers, Card^.ReceiveQueue.Size) or
     not AllocateBuffers(Card, Card^.TransmitBuffers, Card^.TransmitQueue.Size) then
  begin
    FailVirtioDevice(Card^.Virtio);
    Exit;
  end;
  Card^.HasStatus := (Accepted and (QWord(1) shl FeatureStatus)) <> 0;
  if VirtioDeviceIsLegacy(Card^.Virtio) then
    Card^.NetHeaderBytes := LegacyNetHeaderBytes
  else
    Card^.NetHeaderBytes := ModernNetHeaderBytes;
  ReadAddress(Card, Accepted);
  InitializeSpinLock(Card^.TransmitLock);
  InitializeSpinLock(Card^.ReceiveLock);
  InitializeDeferredCall(Card^.Completion, @HandleCompletion, Card);
  InitializeTimer(Card^.PollTimer);
  InitializeDeferredCall(Card^.PollCall, @PollCard, Card);
  FreeAllTransmitBuffers(Card);
  OfferAllReceiveBuffers(Card);
  Queues[0] := @Card^.ReceiveQueue;
  Queues[1] := @Card^.TransmitQueue;
  ConnectVirtioQueuesInterrupt(Card^.Virtio, @Queues[0], 2, True, @HandleVirtioNetInterrupt, Card);
  StartVirtioDevice(Card^.Virtio);
  NotifyVirtqueue(Card^.ReceiveQueue);
  Card^.LinkWasUp := LinkIsUpNow(Card);
  Result := True;
end;

function StartCard(Node: PDeviceNode): Boolean;
var
  Card: PVirtioNetCard;
  Routines: TNetworkDriverRoutines;
begin
  Result := False;
  Card := PVirtioNetCard(AllocateZeroedKernelMemory(SizeOf(TVirtioNetCard)));
  if Card = nil then
    Exit;
  if not SetUpCard(Card, Node) then
  begin
    FreeCard(Card);
    Exit;
  end;
  Routines.Transmit := @TransmitFrame;
  Routines.LinkUp := @ReportLink;
  Routines.Kind := NetworkAdapterKindEthernet;
  { Takes all multicast; the network layer filters by group. }
  Routines.SetMulticastFilter := nil;
  Card^.Adapter := RegisterNetworkAdapter(Routines, Card, Card^.Address, 'virtio network device');
  if Card^.Adapter = nil then
  begin
    FailVirtioDevice(Card^.Virtio);
    StopCard(Card);
    FreeCard(Card);
    Exit;
  end;
  Node^.DriverContext := Card;
  if not Card^.Virtio.UsesInterrupts then
    SetTimer(Card^.PollTimer, PollMilliseconds, Card^.PollCall);

  DebugBeginMessage;
  DebugWriteTag('virtio');
  DebugWrite(@Card^.Adapter^.Name[0]);
  if Card^.Virtio.UsesInterrupts and (Card^.Virtio.Transport = VirtioTransportMmio) then
    DebugWrite(': network card, interrupts by its virtio-mmio line')
  else if Card^.Virtio.UsesInterrupts then
    DebugWrite(': network card, interrupts by MSI-X')
  else
    DebugWrite(': network card, polled');
  if Card^.LinkWasUp then
    DebugWriteLine(', link up')
  else
    DebugWriteLine(', link down');
  DebugEndMessage;
  RegisterPowerHandler('virtio network', PowerStageDevices, @SuspendCard, @ResumeCard, Card);
  Result := True;
end;

var
  VirtioNetMatches: array[0..2] of TDeviceMatch;
  VirtioNetDescription: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;

function StartVirtioNetDevice(Node: PDeviceNode): TDeviceStartStatus;
begin
  if StartCard(Node) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

procedure RegisterVirtioNetDriver;
begin
  VirtioNetMatches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeNetwork, nil);
  VirtioNetMatches[1] := PciDeviceMatch(VirtioVendorId, TransitionalNetworkDeviceId, nil);
  VirtioNetMatches[2] := EndOfMatches;
  RegisterPciDriver(VirtioNetDescription, 'virtio-net', @VirtioNetMatches[0], DeviceServiceIoSystem,
    @StartVirtioNetDevice);
  VirtioNetDescription.StopDevice := @StopVirtioNetDevice;
  VirtioNetDescription.RemoveDevice := @RemoveVirtioNetDevice;
  { The same cards behind virtio-mmio (Drivers.VirtioMmioBus). }
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.net', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-net-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartVirtioNetDevice);
  MmioDescription.StopDevice := @StopVirtioNetDevice;
  MmioDescription.RemoveDevice := @RemoveVirtioNetDevice;
end;

end.
