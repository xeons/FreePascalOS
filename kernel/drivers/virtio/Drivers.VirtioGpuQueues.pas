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
  A virtio GPU's two queues: commands and their answers on the control
  queue, cursor commands on the cursor queue.

  Control commands go in batches: each is begun in a slot of its own (a
  page: the request at its start, the answer after it; three descriptors
  a slot, the middle one for data that follows the request, such as the
  memory entries of a resource's backing), then the batch is sent with
  one notification and waited for until every answer is in. The device carries out a queue's
  commands in order, so a batch can copy a rectangle to the host and
  then show it. The wait sleeps on an event the queue interrupt signals
  (MSI-X, through a deferred call), looking again every few
  milliseconds; without interrupts, or while waking from suspend, it
  polls.

  Cursor commands are not answered: each takes one of a few small
  slots, offered and notified at once; a slot is free again when the
  device has used it.

  A batch not answered within two seconds marks the device failed: its
  queue can no longer be trusted, so nothing more is sent until waking
  from suspend resets it.

  The driver's stop releases the queues first (virtio_gpu_release_vqs):
  from then on commands are dropped, as if carried out, and a wait for
  answers ends; the queues are freed after the device is reset.

  The caller holds the device's lock around a batch or a cursor command.
}
unit Drivers.VirtioGpuQueues;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  Kernel.Events,
  Kernel.PriorityBoosts,
  Kernel.DeferredCalls,
  Io.Dma,
  Drivers.VirtioPci,
  Drivers.VirtioGpuProtocol;

const
  GpuCommandSlots = 8;
  GpuCursorSlots = 16;
  { The request's room at the start of a slot's page; the answer has the
    rest. }
  GpuRequestRoom = 1024;
  GpuSlotBytes = 4096;
  GpuAnswerRoom = GpuSlotBytes - GpuRequestRoom;
  GpuCursorCommandRoom = 64;
  { Request, data, answer. }
  DescriptorsPerSlot = 3;

type
  PGpuDevice = ^TGpuDevice;
  TGpuDevice = record
    Virtio: TVirtioDevice;
    ControlQueue: TVirtqueue;
    CursorQueue: TVirtqueue;
    CommandSlotCount: LongInt;
    SlotPages: array[0..GpuCommandSlots - 1] of PByte;
    SlotMemory: array[0..GpuCommandSlots - 1] of TDmaBuffer;
    { The commands begun in the batch being made. }
    BatchCount: LongInt;
    CursorSlotCount: LongInt;
    CursorPage: PByte;
    CursorPageMemory: TDmaBuffer;
    CursorSlotBusy: array[0..GpuCursorSlots - 1] of Boolean;
    Lock: TMutex;
    Completion: TDeferredCall;
    Answered: TEvent;
    { Waking from suspend: no sleeping. }
    PollOnly: Boolean;
    HasEdid: Boolean;
    NextResourceId: LongWord;
    { A batch was not answered in time: the queue cannot be trusted, so
      nothing more is sent (until waking resets the device). }
    Failed: Boolean;
    { The driver stops: commands are dropped (vqs_released). }
    Released: Boolean;
  end;

{ Sets up both queues of a device that is open with its features
  agreed, and its interrupt; then starts it. False if it cannot be used. }
function SetUpGpuQueues(Device: PGpuDevice): Boolean;
{ After waking: resets the device and gives it its queues again. }
function RestartGpuQueues(Device: PGpuDevice): Boolean;
{ Begins a command of RequestBytes in the next slot: the request,
  zeroed with its type set, to fill in; nil when the batch is full. }
function BeginGpuCommand(Device: PGpuDevice; CommandType: LongWord; RequestBytes: LongWord): Pointer;
{ The same with DataBytes of shared DMA memory (at DataAddress, the
  device's address) following the request; the memory must stay until
  the batch has run. }
function BeginGpuCommandWithData(Device: PGpuDevice; CommandType: LongWord; RequestBytes: LongWord;
  DataAddress: QWord; DataBytes: LongWord): Pointer;
{ Sends the batch and waits for every answer; True if each is an OK_*
  answer. The batch is empty again either way. }
function RunGpuCommands(Device: PGpuDevice): Boolean;
{ The answer to command Index (from 0) of the batch run last. }
function GpuAnswer(Device: PGpuDevice; Index: LongInt): Pointer;
{ Sends a cursor command (not waited for). }
function SendGpuCursorCommand(Device: PGpuDevice; const Command: TGpuUpdateCursor): Boolean;
{ virtio_gpu_release_vqs: commands are dropped from now on, a waiter
  wakes. }
procedure ReleaseGpuQueues(Device: PGpuDevice);
{ The driver's stop, after the graphics device is unplugged: the device
  reset and its interrupt disconnected (virtio_reset_device). }
procedure StopGpuQueues(Device: PGpuDevice);
{ Its removal: the queues' and the slots' memory (del_vqs). }
procedure FreeGpuQueues(Device: PGpuDevice);

implementation

uses
  Runtime.Memory,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.Clock;

const
  AnswerTimeoutMilliseconds = 2000;
  SleepMilliseconds = 5;
  AnswerOkFirst = $1100;
  AnswerOkLast = $11FF;

procedure SignalAnswered(Context: Pointer);
begin
  { A display wait: the waiter gets the display boost. }
  SignalEventWithBoost(PGpuDevice(Context)^.Answered, BoostDisplay);
end;

procedure HandleGpuInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PGpuDevice(Context)^.Completion);
end;

{ A zeroed page of shared DMA memory (requests and answers, read and
  written by both sides while the device runs). }
function AllocatePage(Device: PGpuDevice; out Memory: TDmaBuffer): PByte;
begin
  if not AllocateDmaBuffer(Device^.Virtio.Dma, GpuSlotBytes, DmaShared, Memory) then
    Exit(nil);
  Result := Memory.Address;
end;

function SetUpGpuQueues(Device: PGpuDevice): Boolean;
var
  Index: LongInt;
  Queues: array[0..1] of PVirtqueue;
begin
  Result := False;
  if not SetUpVirtqueue(Device^.Virtio, GpuControlQueue, Device^.ControlQueue) or
     not SetUpVirtqueue(Device^.Virtio, GpuCursorQueue, Device^.CursorQueue) then
    Exit;
  Device^.CommandSlotCount := Device^.ControlQueue.Size div DescriptorsPerSlot;
  if Device^.CommandSlotCount > GpuCommandSlots then
    Device^.CommandSlotCount := GpuCommandSlots;
  Device^.CursorSlotCount := Device^.CursorQueue.Size;
  if Device^.CursorSlotCount > GpuCursorSlots then
    Device^.CursorSlotCount := GpuCursorSlots;
  if (Device^.CommandSlotCount < 2) or (Device^.CursorSlotCount < 1) then
    Exit;
  for Index := 0 to Device^.CommandSlotCount - 1 do
  begin
    Device^.SlotPages[Index] := AllocatePage(Device, Device^.SlotMemory[Index]);
    if Device^.SlotPages[Index] = nil then
      Exit;
  end;
  Device^.CursorPage := AllocatePage(Device, Device^.CursorPageMemory);
  if Device^.CursorPage = nil then
    Exit;
  InitializeMutex(Device^.Lock);
  InitializeEvent(Device^.Answered, EventKindSynchronization, False);
  InitializeDeferredCall(Device^.Completion, @SignalAnswered, Device);
  Device^.NextResourceId := 1;
  Queues[0] := @Device^.ControlQueue;
  Queues[1] := @Device^.CursorQueue;
  ConnectVirtioQueuesInterrupt(Device^.Virtio, @Queues[0], 2, False, @HandleGpuInterrupt, Device);
  StartVirtioDevice(Device^.Virtio);
  Result := True;
end;

function RestartGpuQueues(Device: PGpuDevice): Boolean;
var
  Queues: array[0..1] of PVirtqueue;
  Index: LongInt;
begin
  Queues[0] := @Device^.ControlQueue;
  Queues[1] := @Device^.CursorQueue;
  Device^.BatchCount := 0;
  for Index := 0 to GpuCursorSlots - 1 do
    Device^.CursorSlotBusy[Index] := False;
  Result := RestartVirtioDeviceQueues(Device^.Virtio, @Queues[0], 2);
  Device^.Failed := not Result;
end;

function BeginGpuCommandWithData(Device: PGpuDevice; CommandType: LongWord; RequestBytes: LongWord;
  DataAddress: QWord; DataBytes: LongWord): Pointer;
var
  Slot: LongInt;
  Request: PByte;
  Request0: PVirtqueueDescriptor;
  Data: PVirtqueueDescriptor;
  Answer: PVirtqueueDescriptor;
begin
  if (Device^.BatchCount >= Device^.CommandSlotCount) or (RequestBytes > GpuRequestRoom) or
     (RequestBytes < SizeOf(TGpuHeader)) then
    Exit(nil);
  Slot := Device^.BatchCount;
  Request := Device^.SlotPages[Slot];
  FillMemory(Request, GpuSlotBytes, 0);
  PLongWord(Request)^ := CommandType;
  Request0 := @Device^.ControlQueue.Descriptors[Slot * DescriptorsPerSlot];
  Data := @Device^.ControlQueue.Descriptors[Slot * DescriptorsPerSlot + 1];
  Answer := @Device^.ControlQueue.Descriptors[Slot * DescriptorsPerSlot + 2];
  Request0^.Address := Device^.SlotMemory[Slot].DeviceAddress;
  Request0^.Length := RequestBytes;
  Request0^.Flags := VirtqueueDescriptorNext;
  if DataBytes > 0 then
  begin
    Request0^.Next := Word(Slot * DescriptorsPerSlot + 1);
    Data^.Address := DataAddress;
    Data^.Length := DataBytes;
    Data^.Flags := VirtqueueDescriptorNext;
    Data^.Next := Word(Slot * DescriptorsPerSlot + 2);
  end
  else
    Request0^.Next := Word(Slot * DescriptorsPerSlot + 2);
  Answer^.Address := Device^.SlotMemory[Slot].DeviceAddress + GpuRequestRoom;
  Answer^.Length := GpuAnswerRoom;
  Answer^.Flags := VirtqueueDescriptorWrite;
  Answer^.Next := 0;
  Inc(Device^.BatchCount);
  Result := Request;
end;

function BeginGpuCommand(Device: PGpuDevice; CommandType: LongWord; RequestBytes: LongWord): Pointer;
begin
  Result := BeginGpuCommandWithData(Device, CommandType, RequestBytes, 0, 0);
end;

function GpuAnswer(Device: PGpuDevice; Index: LongInt): Pointer;
begin
  Result := Device^.SlotPages[Index] + GpuRequestRoom;
end;

{ Takes finished chains off the used ring until each of the batch's
  Count chains came back. A head that is not one of the batch's, or one
  that came back already, is not counted: the batch is only done (and
  its slots used again) once the device has really answered every
  command. }
function WaitForAnswers(Device: PGpuDevice; Count: LongInt): Boolean;
var
  Deadline: QWord;
  Head: Word;
  Length: LongWord;
  Taken: LongInt;
  Answered: array[0..GpuCommandSlots - 1] of Boolean;
  Slot: LongInt;
begin
  Taken := 0;
  for Slot := 0 to GpuCommandSlots - 1 do
    Answered[Slot] := False;
  Deadline := ClockTickCount + MillisecondsToTicks(AnswerTimeoutMilliseconds);
  while Taken < Count do
  begin
    { Released while waiting: nothing more is waited for. }
    if Device^.Released then
      Exit(True);
    if TakeVirtqueueUsedChain(Device^.ControlQueue, Head, Length) then
    begin
      Slot := Head div DescriptorsPerSlot;
      if ((Head mod DescriptorsPerSlot) = 0) and (Slot < Count) and not Answered[Slot] then
      begin
        Answered[Slot] := True;
        Inc(Taken);
      end;
      Continue;
    end;
    if ClockTickCount > Deadline then
      Exit(False);
    if Device^.Virtio.UsesInterrupts and not Device^.PollOnly then
      WaitForEventWithOptions(Device^.Answered, SleepMilliseconds, False)
    else
      CpuRelax;
  end;
  Result := True;
end;

function RunGpuCommands(Device: PGpuDevice): Boolean;
var
  Index: LongInt;
  Count: LongInt;
  AnswerType: LongWord;
begin
  Count := Device^.BatchCount;
  Device^.BatchCount := 0;
  { Dropped, as virtio_gpu_queue_ctrl_sgs does once the queues are released. }
  if Device^.Released then
    Exit(True);
  if Device^.Failed then
    Exit(False);
  if Count = 0 then
    Exit(True);
  for Index := 0 to Count - 1 do
    OfferVirtqueueChain(Device^.ControlQueue, Word(Index * DescriptorsPerSlot));
  NotifyVirtqueue(Device^.ControlQueue);
  Result := WaitForAnswers(Device, Count);
  if Device^.Released then
    Exit(True);
  if not Result then
  begin
    Device^.Failed := True;
    Exit;
  end;
  for Index := 0 to Count - 1 do
  begin
    AnswerType := PLongWord(GpuAnswer(Device, Index))^;
    if (AnswerType < AnswerOkFirst) or (AnswerType > AnswerOkLast) then
      Result := False;
  end;
end;

procedure ReclaimCursorSlots(Device: PGpuDevice);
var
  Head: Word;
  Length: LongWord;
begin
  while TakeVirtqueueUsedChain(Device^.CursorQueue, Head, Length) do
    if Head < Device^.CursorSlotCount then
      Device^.CursorSlotBusy[Head] := False;
end;

function FreeCursorSlot(Device: PGpuDevice): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Device^.CursorSlotCount - 1 do
    if not Device^.CursorSlotBusy[Index] then
      Exit(Index);
  Result := -1;
end;

function SendGpuCursorCommand(Device: PGpuDevice; const Command: TGpuUpdateCursor): Boolean;
var
  Slot: LongInt;
  Deadline: QWord;
  Descriptor: PVirtqueueDescriptor;
begin
  if Device^.Released then
    Exit(True);
  if Device^.Failed then
    Exit(False);
  ReclaimCursorSlots(Device);
  Slot := FreeCursorSlot(Device);
  Deadline := ClockTickCount + MillisecondsToTicks(AnswerTimeoutMilliseconds);
  while Slot < 0 do
  begin
    if ClockTickCount > Deadline then
    begin
      Device^.Failed := True;
      Exit(False);
    end;
    CpuRelax;
    ReclaimCursorSlots(Device);
    Slot := FreeCursorSlot(Device);
  end;
  CopyMemory(Device^.CursorPage + Slot * GpuCursorCommandRoom, @Command, SizeOf(Command));
  Descriptor := @Device^.CursorQueue.Descriptors[Slot];
  Descriptor^.Address := Device^.CursorPageMemory.DeviceAddress + QWord(Slot) * GpuCursorCommandRoom;
  Descriptor^.Length := SizeOf(Command);
  Descriptor^.Flags := 0;
  Descriptor^.Next := 0;
  Device^.CursorSlotBusy[Slot] := True;
  OfferVirtqueueChain(Device^.CursorQueue, Word(Slot));
  NotifyVirtqueue(Device^.CursorQueue);
  Result := True;
end;

procedure ReleaseGpuQueues(Device: PGpuDevice);
begin
  Device^.Released := True;
  SignalEvent(Device^.Answered);
end;

procedure StopGpuQueues(Device: PGpuDevice);
begin
  StopVirtioDevice(Device^.Virtio, @HandleGpuInterrupt, Device);
  { After the interrupt is gone: nothing queues it again. }
  CancelDeferredCall(Device^.Completion);
end;

procedure FreeGpuQueues(Device: PGpuDevice);
var
  Index: LongInt;
begin
  for Index := 0 to GpuCommandSlots - 1 do
    if Device^.SlotPages[Index] <> nil then
    begin
      FreeDmaBuffer(Device^.SlotMemory[Index]);
      Device^.SlotPages[Index] := nil;
    end;
  if Device^.CursorPage <> nil then
  begin
    FreeDmaBuffer(Device^.CursorPageMemory);
    Device^.CursorPage := nil;
  end;
  FreeVirtqueue(Device^.ControlQueue);
  FreeVirtqueue(Device^.CursorQueue);
end;

end.
