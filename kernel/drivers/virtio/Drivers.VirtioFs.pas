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
  virtio-fs (Linux 7.3.7's fs/fuse/virtio_fs.c and
  uapi/linux/virtio_fs.h): a FUSE transport for host folders a
  virtio-fs device shares (virtiofsd behind vhost-user-fs). The file
  system is FileSystem.Fuse (mount -t virtiofs TAG DIRECTORY).

  virtio_fs_probe: the tag from struct virtio_fs_config (36 bytes, not
  ended if it fills them; empty refused, a newline refused), "discovered
  new tag: TAG"; num_request_queues (0 refused) truncated to the
  processors; the queues hiprio (0) and requests.N (1 on). No features
  (Linux's feature_table is empty); no DAX window (the shared memory
  region is not mapped, so dax=always is refused at mount).

  The channel (FileSystem.TransportChannels, kind FUSE, transport
  "virtio") offers max_pages_limit as virtio_fs_get_tree computes it:
  the request queue's size less FUSE_HEADER_OVERHEAD pages, plus a page
  for the headers. A request (virtio_fs_enqueue_req) is the request
  buffer out and the reply buffer in; FORGET goes on hiprio
  (send_forget_request) out only. One request at a time, on the first
  request queue: the client sends one at a time (Linux spreads requests
  over the queues by processor).

  virtio_fs_remove drains the queues and ends the requests; here the
  driver refuses to stop while its tag is mounted.
}
unit Drivers.VirtioFs;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterVirtioFsDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.Layout,
  Kernel.Arch.TrapFrame,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Processors,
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
  DriverName = 'virtio-fs';
  { struct virtio_fs_config. }
  ConfigurationTag = 0;
  TagBytes = 36;
  ConfigurationRequestQueues = 36;
  { VQ_HIPRIO and VQ_REQUEST. }
  HighPriorityQueue = 0;
  FirstRequestQueue = 1;
  QueueCount = 2;
  { FUSE_HEADER_OVERHEAD. }
  HeaderOverheadPages = 4;
  PageBytes = 4096;
  WaitSliceMilliseconds = 1000;
  PollMilliseconds = 1;

type
  PFsDevice = ^TFsDevice;
  TFsDevice = record
    Virtio: TVirtioDevice;
    Queues: array[0..QueueCount - 1] of TVirtqueue;
    RequestQueues: LongWord;
    Channel: TTransportChannel;
    Registered: Boolean;
    RequestBuffer: TDmaBuffer;
    ReplyBuffer: TDmaBuffer;
    Lock: TMutex;
    Done: TEvent;
    Interrupt: TDeferredCall;
    Stopping: Boolean;
  end;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;

procedure HandleInterruptLater(Context: Pointer);
begin
  SignalEvent(PFsDevice(Context)^.Done);
end;

{ virtio_fs_vq_done: the work waits for a deferred call. }
procedure HandleFsInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PFsDevice(Context)^.Interrupt);
end;

procedure FreeBuffers(Device: PFsDevice);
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
  Device: PFsDevice;
  Bytes: QWord;
begin
  Device := PFsDevice(Channel^.Context);
  Result := False;
  if (MessageSize = 0) or (MessageSize > Channel^.MaximumMessageSize) then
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
  Device: PFsDevice;
begin
  Device := PFsDevice(Channel^.Context);
  AcquireMutex(Device^.Lock);
  FreeBuffers(Device);
  ReleaseMutex(Device^.Lock);
end;

{ virtio_fs_enqueue_req (send_forget_request with no reply) and the
  wait for virtio_fs_requests_done_work. }
function ExchangeOnChannel(Channel: PTransportChannel; RequestQueueIndex: LongWord; RequestBytes: LongWord;
  ReplyCapacity: LongWord; out ReplyBytes: LongWord): Boolean;
var
  Device: PFsDevice;
  Queue: PVirtqueue;
  Head: Word;
  Length: LongWord;
  Taken: Boolean;
begin
  ReplyBytes := 0;
  Device := PFsDevice(Channel^.Context);
  Result := False;
  if (RequestQueueIndex >= QueueCount) or (RequestBytes = 0) or (RequestBytes > Channel^.BufferBytes) or
     (ReplyCapacity > Channel^.BufferBytes) then
    Exit;
  AcquireMutex(Device^.Lock);
  if Device^.Stopping or (Device^.RequestBuffer.Address = nil) then
  begin
    ReleaseMutex(Device^.Lock);
    Exit;
  end;
  Queue := @Device^.Queues[RequestQueueIndex];
  ResetEvent(Device^.Done);
  Queue^.Descriptors[0].Address := Device^.RequestBuffer.DeviceAddress;
  Queue^.Descriptors[0].Length := RequestBytes;
  Queue^.Descriptors[0].Flags := 0;
  Queue^.Descriptors[0].Next := 0;
  PrepareDmaToDevice(Device^.Virtio.Dma, Device^.RequestBuffer.Address, RequestBytes);
  if ReplyCapacity > 0 then
  begin
    Queue^.Descriptors[0].Flags := VirtqueueDescriptorNext;
    Queue^.Descriptors[0].Next := 1;
    Queue^.Descriptors[1].Address := Device^.ReplyBuffer.DeviceAddress;
    Queue^.Descriptors[1].Length := ReplyCapacity;
    Queue^.Descriptors[1].Flags := VirtqueueDescriptorWrite;
    Queue^.Descriptors[1].Next := 0;
    PrepareDmaFromDevice(Device^.Virtio.Dma, Device^.ReplyBuffer.Address, ReplyCapacity);
  end;
  SubmitVirtqueueChain(Queue^);
  repeat
    Taken := TakeVirtqueueUsedChain(Queue^, Head, Length);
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
    if Length > 0 then
      FinishDmaFromDevice(Device^.Virtio.Dma, Device^.ReplyBuffer.Address, Length);
    ReplyBytes := Length;
    Result := True;
  end;
  ReleaseMutex(Device^.Lock);
end;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure FreeDevice(Device: PFsDevice);
var
  Index: Integer;
begin
  for Index := 0 to QueueCount - 1 do
    FreeVirtqueue(Device^.Queues[Index]);
  FreeBuffers(Device);
  CloseVirtioDevice(Device^.Virtio);
  FreeKernelMemory(Device);
end;

procedure FailDevice(Device: PFsDevice);
begin
  FailVirtioDevice(Device^.Virtio);
  FreeDevice(Device);
end;

{ virtio_fs_read_tag. }
function ReadTag(Device: PFsDevice): Boolean;
var
  Index: Integer;
  Length: Integer;
begin
  Length := 0;
  while (Length < TagBytes) and (Device^.Virtio.DeviceConfiguration[ConfigurationTag + Length] <> 0) do
    Inc(Length);
  if Length = 0 then
  begin
    Report('empty tag');
    Exit(False);
  end;
  for Index := 0 to Length - 1 do
    Device^.Channel.Tag[Index] := Char(Device^.Virtio.DeviceConfiguration[ConfigurationTag + Index]);
  Device^.Channel.Tag[Length] := #0;
  for Index := 0 to Length - 1 do
    if Device^.Channel.Tag[Index] = #10 then
    begin
      Report('refusing virtiofs tag with newline character');
      Exit(False);
    end;
  Result := True;
end;

{ virtio_fs_probe. }
function StartFs(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PFsDevice;
  Accepted: QWord;
  Index: Integer;
  Queues: array[0..QueueCount - 1] of PVirtqueue;
begin
  Result := DeviceStartFailed;
  Device := AllocateZeroedKernelMemory(SizeOf(TFsDevice));
  if Device = nil then
    Exit;
  if not OpenVirtioNodeDevice(Node, Device^.Virtio) then
  begin
    FreeKernelMemory(Device);
    Exit;
  end;
  if not NegotiateVirtioFeatures(Device^.Virtio, 0, Accepted) then
  begin
    FailDevice(Device);
    Exit;
  end;
  if not ReadTag(Device) then
  begin
    FailDevice(Device);
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite('discovered new tag: ');
  DebugWriteLine(@Device^.Channel.Tag[0]);
  DebugEndMessage;
  { virtio_fs_setup_vqs. }
  Device^.RequestQueues := PLongWord(Device^.Virtio.DeviceConfiguration + ConfigurationRequestQueues)^;
  if Device^.RequestQueues = 0 then
  begin
    Report('the device has no request queues');
    FailDevice(Device);
    Exit;
  end;
  if Device^.RequestQueues > OnlineProcessorCount then
    Device^.RequestQueues := OnlineProcessorCount;
  for Index := 0 to QueueCount - 1 do
    if not SetUpVirtqueue(Device^.Virtio, Index, Device^.Queues[Index]) then
    begin
      FailDevice(Device);
      Exit;
    end;
  if Device^.Queues[FirstRequestQueue].Size <= HeaderOverheadPages then
  begin
    Report('the request queue is too small');
    FailDevice(Device);
    Exit;
  end;
  Device^.Channel.Kind := ChannelKindFuse;
  CopyText(@Device^.Channel.Transport[0], 'virtio', SizeOf(Device^.Channel.Transport));
  { max_pages_limit's pages and a page of headers. }
  Device^.Channel.MaximumMessageSize := (LongWord(Device^.Queues[FirstRequestQueue].Size) - HeaderOverheadPages + 1) *
    PageBytes;
  Device^.Channel.RequestQueueCount := Device^.RequestQueues;
  Device^.Channel.Context := Device;
  Device^.Channel.Open := @OpenChannel;
  Device^.Channel.Exchange := @ExchangeOnChannel;
  Device^.Channel.Close := @CloseChannel;
  InitializeMutex(Device^.Lock);
  InitializeEvent(Device^.Done, EventKindNotification, False);
  InitializeDeferredCall(Device^.Interrupt, @HandleInterruptLater, Device);
  for Index := 0 to QueueCount - 1 do
    Queues[Index] := @Device^.Queues[Index];
  ConnectVirtioQueuesInterrupt(Device^.Virtio, @Queues[0], QueueCount, False, @HandleFsInterrupt, Device);
  { virtio_device_ready, then virtio_fs_add_instance. }
  StartVirtioDevice(Device^.Virtio);
  if not RegisterTransportChannel(@Device^.Channel) then
  begin
    Report('a device with this tag is there already');
    StopVirtioDevice(Device^.Virtio, @HandleFsInterrupt, Device);
    CancelDeferredCall(Device^.Interrupt);
    FreeDevice(Device);
    Exit;
  end;
  Device^.Registered := True;
  Node^.DriverContext := Device;
  SetNodeTextProperty(Node, 'tag', @Device^.Channel.Tag[0]);
  SetNodeIntegerProperty(Node, 'num_request_queues', Device^.RequestQueues);
  Result := DeviceStartOk;
end;

function FsStopRefusal(Node: PDeviceNode): PChar;
var
  Device: PFsDevice;
begin
  Result := nil;
  Device := PFsDevice(Node^.DriverContext);
  if (Device <> nil) and Device^.Registered and TransportChannelInUse(@Device^.Channel) then
    Result := 'its tag is mounted (unmount it first)';
end;

function StopFs(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PFsDevice;
begin
  Device := PFsDevice(Node^.DriverContext);
  if Device = nil then
    Exit(True);
  if Device^.Registered then
  begin
    if not UnregisterTransportChannel(@Device^.Channel) then
      Exit(False);
    Device^.Registered := False;
  end;
  { virtio_fs_stop_all_queues, the drain, virtio_reset_device. }
  Device^.Stopping := True;
  SignalEvent(Device^.Done);
  AcquireMutex(Device^.Lock);
  StopVirtioDevice(Device^.Virtio, @HandleFsInterrupt, Device);
  ReleaseMutex(Device^.Lock);
  CancelDeferredCall(Device^.Interrupt);
  Result := True;
end;

procedure RemoveFs(Node: PDeviceNode);
var
  Device: PFsDevice;
begin
  Device := PFsDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  FreeDevice(Device);
  Node^.DriverContext := nil;
end;

procedure RegisterVirtioFsDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeFs, nil);
  Matches[1] := EndOfMatches;
  RegisterPciDriver(Description, DriverName, @Matches[0], DeviceServiceIoSystem, @StartFs);
  Description.StopDevice := @StopFs;
  Description.RemoveDevice := @RemoveFs;
  Description.NodeStopRefusal := @FsStopRefusal;
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.fs', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-fs-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartFs);
  MmioDescription.StopDevice := @StopFs;
  MmioDescription.RemoveDevice := @RemoveFs;
  MmioDescription.NodeStopRefusal := @FsStopRefusal;
end;

end.
