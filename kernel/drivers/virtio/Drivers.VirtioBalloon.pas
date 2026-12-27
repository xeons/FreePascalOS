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
  virtio-balloon (virtio 1.x section 5.5, Linux 7.3.7's
  drivers/virtio/virtio_balloon.c and mm/balloon.c): the host asks for
  pages back (num_pages in the configuration) and the driver takes that
  many from the page allocator and tells the host their frame numbers
  on the inflate queue, or gives pages back after telling the host on
  the deflate queue (in that order, as MUST_TELL_HOST requires; Linux
  does it so always); actual says how many it holds. At most 256 pages a
  request, a request at a time, the host's acknowledgement waited for.
  A page the allocator cannot give: "Out of puff! Can't get 1 pages",
  200 ms, and try again.

  With STATS_VQ the stats queue always holds one buffer of memory
  statistics, which the host takes when it wants them; the driver puts
  a fresh one back. Here: free memory, total memory, available memory
  (free and the mapped files' pages, which can be dropped) and disk
  caches (those pages), in bytes, as Linux reports without
  CONFIG_VM_EVENT_COUNTERS (no swap, fault or reclaim counters).

  With DEFLATE_ON_OOM the balloon gives back up to 256 pages each time
  memory runs out, before a process is ended (an out-of-memory
  notifier, Memory.Pressure).

  The work is a thread of its own (Linux's freezable work items): woken
  by the interrupt's deferred call (a configuration change, the host
  taking statistics, an acknowledgement) or each second without MSI-X.
  Suspend to RAM gives every page back first (virtballoon_freeze);
  resume sets the queues up again and inflates to the target. Removal
  gives every page back, says actual 0 and resets the device.

  Not here: FREE_PAGE_HINT (free page hints for live migration),
  PAGE_REPORTING (free page reporting: the allocator has no free block
  reporting) and PAGE_POISON (no page poisoning), so they are not
  accepted; Linux's managed page count (adjust_managed_page_count),
  which the allocator does not have; balloon page migration.
  VIRTIO_F_ACCESS_PLATFORM is accepted when offered (Linux clears it):
  the queues are given device addresses either way, and the frame
  numbers are guest physical, as the host takes them.
}
unit Drivers.VirtioBalloon;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterVirtioBalloonDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Memory.PhysicalPages,
  Memory.Pressure,
  Kernel.Arch.TrapFrame,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Threads,
  Processes.Thread,
  Io.Pci,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.SubFunctionMatching,
  Io.PowerManagement,
  Drivers.VirtioPci,
  Debug.Output;

const
  BalloonDriverName = 'virtio-balloon';
  TransitionalBalloonDeviceId = $1002;

  FeatureMustTellHost = 0;
  FeatureStatsQueue = 1;
  FeatureDeflateOnOom = 2;

  QueueInflate = 0;
  QueueDeflate = 1;
  QueueStats = 2;

  { struct virtio_balloon_config. }
  ConfigurationNumberOfPages = 0;
  ConfigurationActual = 4;

  { VIRTIO_BALLOON_ARRAY_PFNS_MAX and VIRTIO_BALLOON_OOM_NR_PAGES. }
  PfnsPerRequest = 256;
  OomPages = 256;
  PfnShift = 12;

  StatisticFreeMemory = 4;
  StatisticTotalMemory = 5;
  StatisticAvailableMemory = 6;
  StatisticDiskCaches = 7;
  StatisticCount = 16;
  StatisticBytes = 10;

  PageBytes = 4096;
  OutOfPuffMilliseconds = 200;
  PollMilliseconds = 1000;
  AcknowledgeMilliseconds = 100;
  EndMilliseconds = 5000;
  ThreadPriority = 8;

type
  PBalloon = ^TBalloon;
  TBalloon = record
    Virtio: TVirtioDevice;
    Inflate: TVirtqueue;
    Deflate: TVirtqueue;
    Stats: TVirtqueue;
    HasStats: Boolean;
    DeflateOnOom: Boolean;
    NotifierRegistered: Boolean;
    { The frame numbers of a request (vb->pfns) and the statistics
      (vb->stats), both read by the device. }
    PfnBuffer: TDmaBuffer;
    StatsBuffer: TDmaBuffer;
    PfnCount: LongWord;
    { The balloon's pages (vb_dev_info.pages), last taken first given
      back. }
    Pages: PQWord;
    PageCapacity: QWord;
    { num_pages. }
    PageCount: LongWord;
    { balloon_lock. }
    Lock: TMutex;
    Wake: TEvent;
    Acknowledged: TEvent;
    Ended: TEvent;
    Interrupt: TDeferredCall;
    Stopping: Boolean;
    Suspended: Boolean;
  end;

var
  Matches: array[0..2] of TDeviceMatch;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;
  Description: TDriverDescription;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(BalloonDriverName);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- The interrupt -------------------------------------------------------------- }

procedure HandleInterruptLater(Context: Pointer);
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Context);
  { balloon_ack, stats_request and virtballoon_changed: the thread looks
    at all three. }
  SignalEvent(Balloon^.Acknowledged);
  SignalEvent(Balloon^.Wake);
end;

procedure HandleBalloonInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PBalloon(Context)^.Interrupt);
end;

{ --- Inflating and deflating ---------------------------------------------------- }

{ tell_host: the request goes, and the host's acknowledgement is waited
  for. }
procedure TellHost(Balloon: PBalloon; var Queue: TVirtqueue);
var
  Head: Word;
  Length: LongWord;
begin
  Queue.Descriptors[0].Address := Balloon^.PfnBuffer.DeviceAddress;
  Queue.Descriptors[0].Length := Balloon^.PfnCount * SizeOf(LongWord);
  Queue.Descriptors[0].Flags := 0;
  Queue.Descriptors[0].Next := 0;
  ResetEvent(Balloon^.Acknowledged);
  SubmitVirtqueueChain(Queue);
  while not TakeVirtqueueUsedChain(Queue, Head, Length) do
    WaitForEventWithOptions(Balloon^.Acknowledged, AcknowledgeMilliseconds, False);
end;

procedure SetPfn(Balloon: PBalloon; Page: QWord);
begin
  PLongWord(Balloon^.PfnBuffer.Address)[Balloon^.PfnCount] := LongWord(Page shr PfnShift);
  Inc(Balloon^.PfnCount);
end;

function MakeRoom(Balloon: PBalloon; Count: QWord): Boolean;
var
  Grown: PQWord;
  Capacity: QWord;
begin
  if Balloon^.PageCount + Count <= Balloon^.PageCapacity then
    Exit(True);
  Capacity := Balloon^.PageCapacity * 2;
  if Capacity < 1024 then
    Capacity := 1024;
  while Capacity < Balloon^.PageCount + Count do
    Capacity := Capacity * 2;
  Grown := AllocateKernelMemory(Capacity * SizeOf(QWord));
  if Grown = nil then
    Exit(False);
  if Balloon^.PageCount > 0 then
    CopyMemory(Grown, Balloon^.Pages, QWord(Balloon^.PageCount) * SizeOf(QWord));
  FreeKernelMemory(Balloon^.Pages);
  Balloon^.Pages := Grown;
  Balloon^.PageCapacity := Capacity;
  Result := True;
end;

{ fill_balloon: how many pages went in. }
function FillBalloon(Balloon: PBalloon; Count: QWord): LongWord;
var
  Taken: array[0..PfnsPerRequest - 1] of QWord;
  TakenCount, Index: LongWord;
  Page: QWord;
begin
  if Count > PfnsPerRequest then
    Count := PfnsPerRequest;
  TakenCount := 0;
  while TakenCount < Count do
  begin
    Page := AllocatePhysicalPage(PageUsageGeneral);
    if Page = 0 then
    begin
      Report('Out of puff! Can''t get 1 pages');
      SleepMilliseconds(OutOfPuffMilliseconds);
      Break;
    end;
    Taken[TakenCount] := Page;
    Inc(TakenCount);
  end;
  AcquireMutex(Balloon^.Lock);
  Balloon^.PfnCount := 0;
  if (TakenCount > 0) and not MakeRoom(Balloon, TakenCount) then
  begin
    for Index := 0 to TakenCount - 1 do { unsigned-loop: TakenCount > 0 }
      FreePhysicalPage(Taken[Index]);
    TakenCount := 0;
  end;
  Index := 0;
  while Index < TakenCount do
  begin
    Balloon^.Pages[Balloon^.PageCount] := Taken[Index];
    SetPfn(Balloon, Taken[Index]);
    Inc(Balloon^.PageCount);
    Inc(Index);
  end;
  Result := Balloon^.PfnCount;
  if Balloon^.PfnCount <> 0 then
    TellHost(Balloon, Balloon^.Inflate);
  ReleaseMutex(Balloon^.Lock);
end;

{ leak_balloon: how many pages came out. }
function LeakBalloon(Balloon: PBalloon; Count: QWord): LongWord;
var
  Given: array[0..PfnsPerRequest - 1] of QWord;
  Index: LongWord;
begin
  if Count > PfnsPerRequest then
    Count := PfnsPerRequest;
  AcquireMutex(Balloon^.Lock);
  if Count > Balloon^.PageCount then
    Count := Balloon^.PageCount;
  Balloon^.PfnCount := 0;
  while Balloon^.PfnCount < Count do
  begin
    Dec(Balloon^.PageCount);
    Given[Balloon^.PfnCount] := Balloon^.Pages[Balloon^.PageCount];
    SetPfn(Balloon, Given[Balloon^.PfnCount]);
  end;
  Result := Balloon^.PfnCount;
  { MUST_TELL_HOST: told before the pages are used again. }
  if Balloon^.PfnCount <> 0 then
    TellHost(Balloon, Balloon^.Deflate);
  Index := 0;
  while Index < Result do
  begin
    FreePhysicalPage(Given[Index]);
    Inc(Index);
  end;
  ReleaseMutex(Balloon^.Lock);
end;

{ towards_target. }
function TowardsTarget(Balloon: PBalloon): Int64;
var
  Target: LongWord;
begin
  Target := PLongWord(Balloon^.Virtio.DeviceConfiguration + ConfigurationNumberOfPages)^;
  Result := Int64(Target) - Int64(Balloon^.PageCount);
end;

{ update_balloon_size. }
procedure UpdateBalloonSize(Balloon: PBalloon);
begin
  PLongWord(Balloon^.Virtio.DeviceConfiguration + ConfigurationActual)^ := Balloon^.PageCount;
end;

{ update_balloon_size_func, its requeueing as a loop. }
procedure AdjustBalloon(Balloon: PBalloon);
var
  Difference: Int64;
begin
  Difference := TowardsTarget(Balloon);
  while (Difference <> 0) and not Balloon^.Stopping and not Balloon^.Suspended do
  begin
    if Difference > 0 then
      Difference := Difference - FillBalloon(Balloon, QWord(Difference))
    else
      Difference := Difference + LeakBalloon(Balloon, QWord(-Difference));
    UpdateBalloonSize(Balloon);
    { The host may have changed its mind meanwhile. }
    Difference := TowardsTarget(Balloon);
  end;
end;

{ --- Statistics ------------------------------------------------------------------ }

procedure UpdateStatistic(Balloon: PBalloon; Index: LongWord; Tag: Word; Value: QWord);
var
  Entry: PByte;
begin
  Entry := Balloon^.StatsBuffer.Address + Index * StatisticBytes;
  PWord(Entry)^ := Tag;
  PQWord(Entry + 2)^ := Value;
end;

{ update_balloon_stats: how many there are. }
function UpdateBalloonStatistics(Balloon: PBalloon): LongWord;
var
  Statistics: TPhysicalMemoryStatistics;
  Caches: QWord;
begin
  GetPhysicalMemoryStatistics(Statistics);
  Caches := MappedFilePageCount;
  UpdateStatistic(Balloon, 0, StatisticFreeMemory, Statistics.FreePages * PageBytes);
  UpdateStatistic(Balloon, 1, StatisticTotalMemory, Statistics.TotalUsablePages * PageBytes);
  UpdateStatistic(Balloon, 2, StatisticAvailableMemory, (Statistics.FreePages + Caches) * PageBytes);
  UpdateStatistic(Balloon, 3, StatisticDiskCaches, Caches * PageBytes);
  Result := 4;
end;

procedure OfferStatistics(Balloon: PBalloon);
begin
  Balloon^.Stats.Descriptors[0].Address := Balloon^.StatsBuffer.DeviceAddress;
  Balloon^.Stats.Descriptors[0].Length := UpdateBalloonStatistics(Balloon) * StatisticBytes;
  Balloon^.Stats.Descriptors[0].Flags := 0;
  Balloon^.Stats.Descriptors[0].Next := 0;
  SubmitVirtqueueChain(Balloon^.Stats);
end;

{ stats_handle_request: the host took the buffer; a fresh one. }
procedure HandleStatisticsRequest(Balloon: PBalloon);
var
  Head: Word;
  Length: LongWord;
begin
  if not TakeVirtqueueUsedChain(Balloon^.Stats, Head, Length) then
    Exit;
  OfferStatistics(Balloon);
end;

{ --- Out of memory ------------------------------------------------------------- }

{ virtio_balloon_oom_notify. }
function DeflateOnOutOfMemory(Context: Pointer): QWord;
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Context);
  Result := LeakBalloon(Balloon, OomPages);
  UpdateBalloonSize(Balloon);
end;

{ --- The thread ------------------------------------------------------------------ }

procedure RunBalloon(Context: Pointer);
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Context);
  while not Balloon^.Stopping do
  begin
    if not Balloon^.Suspended then
    begin
      if Balloon^.HasStats then
        HandleStatisticsRequest(Balloon);
      AdjustBalloon(Balloon);
    end;
    WaitForEventWithOptions(Balloon^.Wake, PollMilliseconds, False);
    ResetEvent(Balloon^.Wake);
  end;
  SignalEvent(Balloon^.Ended);
end;

{ remove_common, before the device is reset: every page given back. }
procedure DeflateCompletely(Balloon: PBalloon);
begin
  while Balloon^.PageCount > 0 do
    LeakBalloon(Balloon, Balloon^.PageCount);
  UpdateBalloonSize(Balloon);
end;

{ --- Suspend to RAM -------------------------------------------------------------- }

{ virtballoon_freeze. }
procedure SuspendBalloon(Context: Pointer);
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Context);
  Balloon^.Suspended := True;
  DeflateCompletely(Balloon);
end;

function QueueList(Balloon: PBalloon; out Queues: array of PVirtqueue): Integer;
begin
  Queues[0] := @Balloon^.Inflate;
  Queues[1] := @Balloon^.Deflate;
  Result := 2;
  if Balloon^.HasStats then
  begin
    Queues[2] := @Balloon^.Stats;
    Result := 3;
  end;
end;

{ virtballoon_restore. }
procedure ResumeBalloon(Context: Pointer);
var
  Balloon: PBalloon;
  Queues: array[0..2] of PVirtqueue;
  Count: Integer;
begin
  Balloon := PBalloon(Context);
  Count := QueueList(Balloon, Queues);
  if not RestartVirtioDeviceQueues(Balloon^.Virtio, @Queues[0], Count) then
  begin
    Report('the device did not take its queues again after waking');
    Exit;
  end;
  if Balloon^.HasStats then
    OfferStatistics(Balloon);
  UpdateBalloonSize(Balloon);
  Balloon^.Suspended := False;
  SignalEvent(Balloon^.Wake);
end;

{ --- Start, stop and removal --------------------------------------------------- }

procedure FreeBalloon(Balloon: PBalloon);
begin
  FreeVirtqueue(Balloon^.Inflate);
  FreeVirtqueue(Balloon^.Deflate);
  if Balloon^.HasStats then
    FreeVirtqueue(Balloon^.Stats);
  if Balloon^.PfnBuffer.Address <> nil then
    FreeDmaBuffer(Balloon^.PfnBuffer);
  if Balloon^.StatsBuffer.Address <> nil then
    FreeDmaBuffer(Balloon^.StatsBuffer);
  CloseVirtioDevice(Balloon^.Virtio);
  FreeKernelMemory(Balloon^.Pages);
  FreeKernelMemory(Balloon);
end;

{ virtballoon_probe. }
function StartBalloon(Node: PDeviceNode): TDeviceStartStatus;
var
  Balloon: PBalloon;
  Accepted: QWord;
  Queues: array[0..2] of PVirtqueue;
  Count: Integer;
begin
  Result := DeviceStartFailed;
  Balloon := AllocateZeroedKernelMemory(SizeOf(TBalloon));
  if Balloon = nil then
    Exit;
  if not OpenVirtioNodeDevice(Node, Balloon^.Virtio) then
  begin
    FreeKernelMemory(Balloon);
    Exit;
  end;
  if not NegotiateVirtioFeatures(Balloon^.Virtio, (QWord(1) shl FeatureMustTellHost) or
    (QWord(1) shl FeatureStatsQueue) or (QWord(1) shl FeatureDeflateOnOom), Accepted) then
  begin
    FailVirtioDevice(Balloon^.Virtio);
    CloseVirtioDevice(Balloon^.Virtio);
    FreeKernelMemory(Balloon);
    Exit;
  end;
  Balloon^.HasStats := (Accepted and (QWord(1) shl FeatureStatsQueue)) <> 0;
  Balloon^.DeflateOnOom := (Accepted and (QWord(1) shl FeatureDeflateOnOom)) <> 0;
  if not AllocateDmaBuffer(Balloon^.Virtio.Dma, PfnsPerRequest * SizeOf(LongWord), DmaShared, Balloon^.PfnBuffer) or
     not AllocateDmaBuffer(Balloon^.Virtio.Dma, StatisticCount * StatisticBytes, DmaShared, Balloon^.StatsBuffer) or
     not SetUpVirtqueue(Balloon^.Virtio, QueueInflate, Balloon^.Inflate) or
     not SetUpVirtqueue(Balloon^.Virtio, QueueDeflate, Balloon^.Deflate) or
     (Balloon^.HasStats and not SetUpVirtqueue(Balloon^.Virtio, QueueStats, Balloon^.Stats)) then
  begin
    FailVirtioDevice(Balloon^.Virtio);
    FreeBalloon(Balloon);
    Exit;
  end;
  InitializeMutex(Balloon^.Lock);
  InitializeEvent(Balloon^.Wake, EventKindNotification, False);
  InitializeEvent(Balloon^.Acknowledged, EventKindNotification, False);
  InitializeEvent(Balloon^.Ended, EventKindNotification, False);
  InitializeDeferredCall(Balloon^.Interrupt, @HandleInterruptLater, Balloon);
  Count := QueueList(Balloon, Queues);
  ConnectVirtioQueuesInterrupt(Balloon^.Virtio, @Queues[0], Count, True, @HandleBalloonInterrupt, Balloon);
  { init_vqs: the stats queue primed with one buffer. }
  if Balloon^.HasStats then
    OfferStatistics(Balloon);
  if Balloon^.DeflateOnOom then
    Balloon^.NotifierRegistered := RegisterOutOfMemoryNotifier(@DeflateOnOutOfMemory, Balloon);
  StartVirtioDevice(Balloon^.Virtio);
  Node^.DriverContext := Balloon;
  if CreateSystemThread(@RunBalloon, Balloon, ThreadPriority, 'VirtioBalloon', False) = nil then
  begin
    if Balloon^.NotifierRegistered then
      UnregisterOutOfMemoryNotifier(@DeflateOnOutOfMemory, Balloon);
    StopVirtioDevice(Balloon^.Virtio, @HandleBalloonInterrupt, Balloon);
    CancelDeferredCall(Balloon^.Interrupt);
    Node^.DriverContext := nil;
    FreeBalloon(Balloon);
    Exit;
  end;
  RegisterPowerHandler('virtio-balloon', PowerStageDevices, @SuspendBalloon, @ResumeBalloon, Balloon);
  DebugBeginMessage;
  DebugWriteTag(BalloonDriverName);
  DebugWrite('statistics ');
  if Balloon^.HasStats then
    DebugWrite('yes')
  else
    DebugWrite('no');
  DebugWrite(', deflate on out of memory ');
  if Balloon^.DeflateOnOom then
    DebugWriteLine('yes')
  else
    DebugWriteLine('no');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

{ virtballoon_quiesce and remove_common. }
function StopBalloon(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Node^.DriverContext);
  if Balloon = nil then
    Exit(True);
  UnregisterPowerHandlersWith(Balloon);
  if Balloon^.NotifierRegistered then
    UnregisterOutOfMemoryNotifier(@DeflateOnOutOfMemory, Balloon);
  Balloon^.NotifierRegistered := False;
  Balloon^.Stopping := True;
  SignalEvent(Balloon^.Wake);
  SignalEvent(Balloon^.Acknowledged);
  if WaitForEventWithOptions(Balloon^.Ended, EndMilliseconds, False) <> WaitSignaled then
    Exit(False);
  if not Balloon^.Suspended then
    DeflateCompletely(Balloon);
  StopVirtioDevice(Balloon^.Virtio, @HandleBalloonInterrupt, Balloon);
  CancelDeferredCall(Balloon^.Interrupt);
  Result := True;
end;

procedure RemoveBalloon(Node: PDeviceNode);
var
  Balloon: PBalloon;
begin
  Balloon := PBalloon(Node^.DriverContext);
  if Balloon = nil then
    Exit;
  FreeBalloon(Balloon);
  Node^.DriverContext := nil;
end;

procedure RegisterVirtioBalloonDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeBalloon, nil);
  Matches[1] := PciDeviceMatch(VirtioVendorId, TransitionalBalloonDeviceId, nil);
  Matches[2] := EndOfMatches;
  RegisterPciDriver(Description, BalloonDriverName, @Matches[0], DeviceServiceIoSystem, @StartBalloon);
  Description.StopDevice := @StopBalloon;
  Description.RemoveDevice := @RemoveBalloon;
  { The same device behind virtio-mmio (Drivers.VirtioMmioBus). }
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.balloon', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-balloon-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartBalloon);
  MmioDescription.StopDevice := @StopBalloon;
  MmioDescription.RemoveDevice := @RemoveBalloon;
end;

end.
