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
  virtio-9p, the 9P transport over virtio (virtio 1.x section 5.9?
  "the 9P device"; Linux 7.3.7's net/9p/trans_virtio.c and
  uapi/linux/virtio_9p.h): the device has one queue (requests) and a
  configuration of tag_len (16 bits) and the mount tag's bytes
  (VIRTIO_9P_MOUNT_TAG, feature 0, the only one asked for).

  p9_virtio_probe: a device without the mount tag feature is refused
  (-EINVAL), as is a tag longer than NAME_MAX ("mount tag too long (N
  bytes)"). The channel (FileSystem.TransportChannels) is registered
  under the tag with the transport's maxsize, PAGE_SIZE *
  (VIRTQUEUE_NUM - 3) = 512000 bytes, and the tag becomes the node's
  property mount_tag (Linux's sysfs mount_tag).

  p9_virtio_request: each request is the request buffer (out) and the
  reply buffer (in, msize bytes) as one chain; the device writes the
  reply and its length into the used ring, and req_done wakes the
  waiter (here: the interrupt queues a deferred call that signals the
  waiter's event; without interrupts the waiter polls). The buffers are
  one contiguous DMA block each, two descriptors, where Linux packs one
  scatter entry per page (pack_sg_list): the device sees the same
  bytes. Requests are one at a time (the 9P client's are), so the ring
  never fills (Linux waits for ring_bufs_avail). Requests are not
  cancelled (p9_virtio_cancel), and a request whose reply never comes
  waits as Linux's does, until the device is stopped.

  p9_virtio_remove waits for the mount to go (warning every 10 s);
  here the driver refuses to stop while its channel is mounted, with
  that as the reason.
}
unit Drivers.Virtio9p;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterVirtio9pDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.Layout,
  Kernel.Arch.TrapFrame,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Io.Pci,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.SubFunctionMatching,
  FileSystem.TransportChannels,
  Drivers.VirtioPci,
  Debug.Output;

const
  DriverName = 'virtio-9p';
  TransitionalNinePDeviceId = $1009;
  { VIRTIO_9P_MOUNT_TAG. }
  FeatureMountTag = 0;
  { struct virtio_9p_config. }
  ConfigurationTagLength = 0;
  ConfigurationTag = 2;
  { NAME_MAX. }
  MaximumTagBytes = 255;
  { VIRTQUEUE_NUM and the transport's maxsize. }
  VirtqueueEntries = 128;
  PageBytes = 4096;
  MaximumMessageBytes = PageBytes * (VirtqueueEntries - 3);
  RequestQueue = 0;
  WaitSliceMilliseconds = 1000;
  PollMilliseconds = 1;

type
  PNineDevice = ^TNineDevice;
  TNineDevice = record
    Virtio: TVirtioDevice;
    Queue: TVirtqueue;
    Channel: TTransportChannel;
    Registered: Boolean;
    RequestBuffer: TDmaBuffer;
    ReplyBuffer: TDmaBuffer;
    { One request at a time on the queue. }
    Lock: TMutex;
    Done: TEvent;
    Interrupt: TDeferredCall;
    Stopping: Boolean;
    Requests: QWord;
  end;

var
  Matches: array[0..2] of TDeviceMatch;
  Description: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;

procedure HandleInterruptLater(Context: Pointer);
begin
  SignalEvent(PNineDevice(Context)^.Done);
end;

{ req_done's half in the interrupt: the rest waits for a deferred call. }
procedure HandleNineInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PNineDevice(Context)^.Interrupt);
end;

procedure FreeBuffers(Device: PNineDevice);
begin
  if Device^.RequestBuffer.Address <> nil then
    FreeDmaBuffer(Device^.RequestBuffer);
  if Device^.ReplyBuffer.Address <> nil then
    FreeDmaBuffer(Device^.ReplyBuffer);
  FillMemory(@Device^.RequestBuffer, SizeOf(Device^.RequestBuffer), 0);
  FillMemory(@Device^.ReplyBuffer, SizeOf(Device^.ReplyBuffer), 0);
end;

function OpenChannel(Channel: PTransportChannel; MessageSize: LongWord): Boolean;
var
  Device: PNineDevice;
  Bytes: QWord;
begin
  Device := PNineDevice(Channel^.Context);
  Result := False;
  if (MessageSize = 0) or (MessageSize > MaximumMessageBytes) then
    Exit;
  AcquireMutex(Device^.Lock);
  FreeBuffers(Device);
  Bytes := RoundUpToPage(MessageSize);
  if AllocateDmaBuffer(Device^.Virtio.Dma, Bytes, DmaShared, Device^.RequestBuffer) and
     AllocateDmaBuffer(Device^.Virtio.Dma, Bytes, DmaShared, Device^.ReplyBuffer) then
  begin
    Channel^.Request := Device^.RequestBuffer.Address;
    Channel^.Reply := Device^.ReplyBuffer.Address;
    Channel^.BufferBytes := LongWord(Bytes);
    Result := True;
  end
  else
    FreeBuffers(Device);
  ReleaseMutex(Device^.Lock);
end;

procedure CloseChannel(Channel: PTransportChannel);
var
  Device: PNineDevice;
begin
  Device := PNineDevice(Channel^.Context);
  AcquireMutex(Device^.Lock);
  FreeBuffers(Device);
  ReleaseMutex(Device^.Lock);
end;

{ p9_virtio_request, and the wait p9_client_rpc does for req_done. }
function ExchangeOnChannel(Channel: PTransportChannel; RequestQueueIndex: LongWord; RequestBytes: LongWord;
  ReplyCapacity: LongWord; out ReplyBytes: LongWord): Boolean;
var
  Device: PNineDevice;
  Head: Word;
  Length: LongWord;
  Taken: Boolean;
begin
  ReplyBytes := 0;
  Device := PNineDevice(Channel^.Context);
  Result := False;
  if (RequestBytes = 0) or (RequestBytes > Channel^.BufferBytes) or (ReplyCapacity > Channel^.BufferBytes) then
    Exit;
  AcquireMutex(Device^.Lock);
  if Device^.Stopping or (Device^.RequestBuffer.Address = nil) then
  begin
    ReleaseMutex(Device^.Lock);
    Exit;
  end;
  ResetEvent(Device^.Done);
  Device^.Queue.Descriptors[0].Address := Device^.RequestBuffer.DeviceAddress;
  Device^.Queue.Descriptors[0].Length := RequestBytes;
  Device^.Queue.Descriptors[0].Flags := VirtqueueDescriptorNext;
  Device^.Queue.Descriptors[0].Next := 1;
  Device^.Queue.Descriptors[1].Address := Device^.ReplyBuffer.DeviceAddress;
  Device^.Queue.Descriptors[1].Length := ReplyCapacity;
  Device^.Queue.Descriptors[1].Flags := VirtqueueDescriptorWrite;
  Device^.Queue.Descriptors[1].Next := 0;
  PrepareDmaToDevice(Device^.Virtio.Dma, Device^.RequestBuffer.Address, RequestBytes);
  PrepareDmaFromDevice(Device^.Virtio.Dma, Device^.ReplyBuffer.Address, ReplyCapacity);
  Inc(Device^.Requests);
  SubmitVirtqueueChain(Device^.Queue);
  repeat
    Taken := TakeVirtqueueUsedChain(Device^.Queue, Head, Length);
    if Taken or Device^.Stopping then
      Break;
    if Device^.Virtio.UsesInterrupts then
      WaitForEventWithOptions(Device^.Done, WaitSliceMilliseconds, False)
    else
      SleepMilliseconds(PollMilliseconds);
  until False;
  if Taken then
  begin
    if Length > ReplyCapacity then
      Length := ReplyCapacity;
    FinishDmaFromDevice(Device^.Virtio.Dma, Device^.ReplyBuffer.Address, Length);
    ReplyBytes := Length;
    { req_done: a reply of no bytes is not one. }
    Result := Length > 0;
  end;
  ReleaseMutex(Device^.Lock);
end;

procedure ReportProbe(Text: PChar; Value: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite(Text);
  DebugWriteDecimal(Value);
  DebugWriteLine(' bytes)');
  DebugEndMessage;
end;

procedure FreeDevice(Device: PNineDevice);
begin
  FreeVirtqueue(Device^.Queue);
  FreeBuffers(Device);
  CloseVirtioDevice(Device^.Virtio);
  FreeKernelMemory(Device);
end;

{ p9_virtio_probe. }
function StartNine(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PNineDevice;
  Accepted: QWord;
  TagLength: Word;
  Index: Integer;
  Queues: array[0..0] of PVirtqueue;
begin
  Result := DeviceStartFailed;
  Device := AllocateZeroedKernelMemory(SizeOf(TNineDevice));
  if Device = nil then
    Exit;
  if not OpenVirtioNodeDevice(Node, Device^.Virtio) then
  begin
    FreeKernelMemory(Device);
    Exit;
  end;
  if not NegotiateVirtioFeatures(Device^.Virtio, QWord(1) shl FeatureMountTag, Accepted) or
     not SetUpVirtqueue(Device^.Virtio, RequestQueue, Device^.Queue) then
  begin
    FailVirtioDevice(Device^.Virtio);
    FreeDevice(Device);
    Exit;
  end;
  if (Accepted and (QWord(1) shl FeatureMountTag)) = 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWriteLine('the device has no mount tag (VIRTIO_9P_MOUNT_TAG)');
    DebugEndMessage;
    FailVirtioDevice(Device^.Virtio);
    FreeDevice(Device);
    Exit;
  end;
  TagLength := PWord(Device^.Virtio.DeviceConfiguration + ConfigurationTagLength)^;
  if TagLength > MaximumTagBytes then
  begin
    ReportProbe('mount tag too long (', TagLength);
    FailVirtioDevice(Device^.Virtio);
    FreeDevice(Device);
    Exit;
  end;
  { virtio_cread_bytes: the tag one byte at a time. }
  for Index := 0 to TagLength - 1 do
    Device^.Channel.Tag[Index] := Char(Device^.Virtio.DeviceConfiguration[ConfigurationTag + Index]);
  Device^.Channel.Tag[TagLength] := #0;
  Device^.Channel.Kind := ChannelKindNineP;
  CopyText(@Device^.Channel.Transport[0], 'virtio', SizeOf(Device^.Channel.Transport));
  Device^.Channel.MaximumMessageSize := MaximumMessageBytes;
  Device^.Channel.Context := Device;
  Device^.Channel.Open := @OpenChannel;
  Device^.Channel.Exchange := @ExchangeOnChannel;
  Device^.Channel.Close := @CloseChannel;
  InitializeMutex(Device^.Lock);
  InitializeEvent(Device^.Done, EventKindNotification, False);
  InitializeDeferredCall(Device^.Interrupt, @HandleInterruptLater, Device);
  Queues[0] := @Device^.Queue;
  ConnectVirtioQueuesInterrupt(Device^.Virtio, @Queues[0], 1, False, @HandleNineInterrupt, Device);
  { virtio_device_ready. }
  StartVirtioDevice(Device^.Virtio);
  if not RegisterTransportChannel(@Device^.Channel) then
  begin
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWrite('a channel with the mount tag ');
    DebugWrite(@Device^.Channel.Tag[0]);
    DebugWriteLine(' is there already');
    DebugEndMessage;
    StopVirtioDevice(Device^.Virtio, @HandleNineInterrupt, Device);
    CancelDeferredCall(Device^.Interrupt);
    FreeDevice(Device);
    Exit;
  end;
  Device^.Registered := True;
  Node^.DriverContext := Device;
  SetNodeTextProperty(Node, 'mount_tag', @Device^.Channel.Tag[0]);
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite('mount tag ');
  DebugWrite(@Device^.Channel.Tag[0]);
  if Device^.Virtio.UsesInterrupts then
    DebugWriteLine(', interrupts')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

function NineStopRefusal(Node: PDeviceNode): PChar;
var
  Device: PNineDevice;
begin
  Result := nil;
  Device := PNineDevice(Node^.DriverContext);
  if (Device <> nil) and Device^.Registered and TransportChannelInUse(@Device^.Channel) then
    Result := 'its share is mounted (unmount it first)';
end;

function StopNine(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PNineDevice;
begin
  Device := PNineDevice(Node^.DriverContext);
  if Device = nil then
    Exit(True);
  if Device^.Registered then
  begin
    { p9_virtio_remove: no new users; one mounted keeps the device. }
    if not UnregisterTransportChannel(@Device^.Channel) then
      Exit(False);
    Device^.Registered := False;
  end;
  Device^.Stopping := True;
  SignalEvent(Device^.Done);
  { A request running now ends (Stopping) before the device is reset. }
  AcquireMutex(Device^.Lock);
  StopVirtioDevice(Device^.Virtio, @HandleNineInterrupt, Device);
  ReleaseMutex(Device^.Lock);
  CancelDeferredCall(Device^.Interrupt);
  Result := True;
end;

procedure RemoveNine(Node: PDeviceNode);
var
  Device: PNineDevice;
begin
  Device := PNineDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  FreeDevice(Device);
  Node^.DriverContext := nil;
end;

procedure RegisterVirtio9pDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceType9p, nil);
  Matches[1] := PciDeviceMatch(VirtioVendorId, TransitionalNinePDeviceId, nil);
  Matches[2] := EndOfMatches;
  RegisterPciDriver(Description, DriverName, @Matches[0], DeviceServiceIoSystem, @StartNine);
  Description.StopDevice := @StopNine;
  Description.RemoveDevice := @RemoveNine;
  Description.NodeStopRefusal := @NineStopRefusal;
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.9p', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-9p-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartNine);
  MmioDescription.StopDevice := @StopNine;
  MmioDescription.RemoveDevice := @RemoveNine;
  MmioDescription.NodeStopRefusal := @NineStopRefusal;
end;

end.
