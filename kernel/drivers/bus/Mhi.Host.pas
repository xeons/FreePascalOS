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
  The Modem Host Interface's host side (Linux 7.3.7's drivers/bus/mhi/
  host: init.c, main.c, boot.c and pm.c, GPL-2.0), for one controller
  driven by one thread: the controller's driver (ath11k's PCI glue)
  owns the thread, its interrupt handler only notes the vectors and
  wakes it, and every wait here services the rings while it waits
  (MhiService). Linux's state worker, tasklets and threaded interrupt
  handler become that one loop, in Linux's order:

  - mhi_register_controller's channel and event ring configuration;
  - mhi_prepare_for_power_up: the contexts, BHI and BHIe offsets, the
    RDDM table;
  - mhi_sync_power_up: BHI_INTVEC, the execution environment, the PBL
    transition with the firmware load (BHI for the first sbl_size bytes,
    the whole image in a BHIe table for FBC), READY (the MMIO set-up,
    the event rings, M0), the SBL transition and the AMSS download over
    BHIe, mission mode;
  - the control and data event rings (state changes, execution
    environment events, command completions, transfer events), the
    command ring, channel start and reset, transfers;
  - M1 to M2, M3, the system error and RDDM paths, power down.

  Pure (no kernel units): the platform record gives the registers, DMA
  memory, the clock and the waits, so the host test runs it against a
  modelled device (WirelessTest.Mhi).
}
unit Mhi.Host;

{$mode objfpc}
{$pointermath on}

interface

uses
  Mhi.Definitions;

const
  MhiMaximumConfiguredChannels = 4;
  MhiMaximumEventRings = 4;
  MhiMaximumRingElements = 64;
  MhiMaximumImageSegments = 64;
  MhiMaximumTransitions = 16;
  { A code of ours for the platform's Status: the channel devices were
    destroyed (mhi_destroy_device, the client's remove). }
  MhiCallbackDevicesDestroyed = 100;
  MhiErrorInput = -5;
  MhiErrorNoMemory = -12;
  MhiErrorInvalid = -22;
  MhiErrorNoDevice = -19;
  MhiErrorTryAgain = -11;
  MhiErrorRange = -34;
  MhiErrorTimedOut = -110;
  MhiErrorNotConnected = -107;
  MhiErrorOverflow = -75;

type
  { struct mhi_channel_config: the fields ath11k sets. Direction is
    DMA_TO_DEVICE (1) or DMA_FROM_DEVICE (2). }
  TMhiChannelConfiguration = record
    Number: LongWord;
    Elements: LongWord;
    EventRing: LongWord;
    Direction: LongWord;
    ExecutionMask: LongWord;
    PollConfiguration: LongWord;
    Doorbell: LongWord;
  end;

  { struct mhi_event_config. }
  TMhiEventConfiguration = record
    Elements: LongWord;
    ModerationMs: LongWord;
    Vector: LongWord;
    Mode: LongWord;
    DataType: LongWord;
    Hardware: Boolean;
  end;

  { struct mhi_controller_config. }
  TMhiControllerConfiguration = record
    MaximumChannels: LongWord;
    TimeoutMs: LongWord;
    BufferLength: LongWord;
    ChannelCount: Integer;
    Channels: array[0..MhiMaximumConfiguredChannels - 1] of TMhiChannelConfiguration;
    EventCount: Integer;
    Events: array[0..MhiMaximumEventRings - 1] of TMhiEventConfiguration;
  end;
  PMhiControllerConfiguration = ^TMhiControllerConfiguration;

  { What the controller's driver gives: register access relative to the
    MHI register base, zeroed coherent DMA memory, the clock, a wait
    that returns early when an interrupt came, a random number, and the
    callbacks (mhi_controller's status_cb, the channel client's
    transfer callback for received data). }
  TMhiPlatform = record
    Context: Pointer;
    ReadRegister: function(Context: Pointer; Offset: LongWord): LongWord;
    WriteRegister: procedure(Context: Pointer; Offset, Value: LongWord);
    AllocateDma: function(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
    FreeDma: procedure(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
    Idle: procedure(Context: Pointer; Milliseconds: LongWord);
    Milliseconds: function(Context: Pointer): QWord;
    Random: function(Context: Pointer): LongWord;
    Status: procedure(Context: Pointer; Reason: LongWord);
    Received: procedure(Context: Pointer; Channel: LongWord; Data: PByte; Length: LongWord; Status: Integer);
    Report: procedure(Context: Pointer; Text: PChar; Value: Int64);
  end;

  { struct mhi_ring, with offsets for rp and wp. }
  TMhiRing = record
    Allocated: Pointer;
    AllocatedBus: QWord;
    AllocatedSize: PtrUInt;
    Base: PByte;
    BusBase: QWord;
    Length: LongWord;
    ElementSize: LongWord;
    Elements: LongWord;
    ReadOffset: LongWord;
    WriteOffset: LongWord;
    ContextWritePointer: PQWord;
    Doorbell: LongWord;
  end;
  PMhiRing = ^TMhiRing;

  { struct mhi_buf_info: one per transfer ring element. }
  TMhiBuffer = record
    Data: PByte;
    Bus: QWord;
    Length: LongWord;
  end;

  { struct mhi_chan. }
  TMhiChannel = record
    Number: LongWord;
    Direction: LongWord;
    ChannelType: LongWord;
    EventRing: LongWord;
    ExecutionMask: LongWord;
    PollConfiguration: LongWord;
    BurstMode: LongWord;
    State: LongWord;
    DoorbellMode: Boolean;
    Ring: TMhiRing;
    Buffers: array[0..MhiMaximumRingElements - 1] of TMhiBuffer;
    BufferRead: LongWord;
    BufferWrite: LongWord;
    Completed: Boolean;
    CompletionCode: LongWord;
    { The buffers of length BufferLength the channel owns (inbound ones
      queued, outbound ones the data is copied into). }
    Pool: array[0..MhiMaximumRingElements - 1] of TMhiBuffer;
    PoolCount: LongWord;
  end;
  PMhiChannel = ^TMhiChannel;

  { struct mhi_event. }
  TMhiEvent = record
    Index: LongWord;
    Vector: LongWord;
    DataType: LongWord;
    Moderation: LongWord;
    BurstMode: LongWord;
    Hardware: Boolean;
    DoorbellMode: Boolean;
    Ring: TMhiRing;
  end;
  PMhiEvent = ^TMhiEvent;

  { struct image_info: the segments, the vector table last. }
  TMhiImage = record
    Entries: Integer;
    Segments: array[0..MhiMaximumImageSegments - 1] of TMhiBuffer;
  end;
  PMhiImage = ^TMhiImage;

  { struct mhi_controller. }
  TMhiController = record
    Platform: TMhiPlatform;
    RegisterLength: LongWord;
    Bhi: LongWord;
    Bhie: LongWord;
    IovaStart: QWord;
    IovaStop: QWord;
    TimeoutMs: LongWord;
    ReadyTimeoutMs: LongWord;
    SblSize: LongWord;
    SegmentLength: LongWord;
    FbcDownload: Boolean;
    RddmSize: LongWord;
    FirmwareData: PByte;
    FirmwareSize: PtrUInt;
    BufferLength: LongWord;
    MaximumChannels: LongWord;
    SerialNumber: LongWord;
    PmState: LongWord;
    DeviceState: LongWord;
    Environment: LongWord;
    DoorbellAccess: LongWord;
    WakeDoorbell: LongWord;
    WakeSet: Boolean;
    DeviceWake: Integer;
    PendingPackets: Integer;
    M0Count: LongWord;
    M2Count: LongWord;
    M3Count: LongWord;
    Prepared: Boolean;
    ChannelContexts: PMhiContext;
    ChannelContextsBus: QWord;
    EventContexts: PMhiContext;
    EventContextsBus: QWord;
    CommandContexts: PMhiContext;
    CommandContextsBus: QWord;
    ChannelCount: Integer;
    Channels: array[0..MhiMaximumConfiguredChannels - 1] of TMhiChannel;
    EventCount: Integer;
    HardwareEventRings: LongWord;
    Events: array[0..MhiMaximumEventRings - 1] of TMhiEvent;
    Command: TMhiRing;
    Transitions: array[0..MhiMaximumTransitions - 1] of LongWord;
    TransitionCount: Integer;
    RunningTransitions: Boolean;
    FbcImage: TMhiImage;
    HaveFbcImage: Boolean;
    RddmImage: TMhiImage;
    HaveRddmImage: Boolean;
  end;
  PMhiController = ^TMhiController;

{ mhi_register_controller's configuration parse (parse_config). }
function MhiRegisterController(var Controller: TMhiController; const Configuration: TMhiControllerConfiguration;
  const Platform: TMhiPlatform): Integer;
function MhiPrepareForPowerUp(var Controller: TMhiController): Integer;
function MhiAsyncPowerUp(var Controller: TMhiController): Integer;
function MhiSyncPowerUp(var Controller: TMhiController): Integer;
procedure MhiPowerDown(var Controller: TMhiController; Graceful: Boolean);
procedure MhiUnprepareAfterPowerDown(var Controller: TMhiController);
{ The state worker, the interrupt vector's threaded handler and the
  event rings' tasklets, once. }
procedure MhiService(var Controller: TMhiController);
{ mhi_prepare_for_transfer for the device of an outbound and an inbound
  channel, then the inbound buffers queued (qcom_mhi_qrtr_queue_dl_buffers). }
function MhiPrepareForTransfer(var Controller: TMhiController; Outbound, Inbound: LongWord): Integer;
procedure MhiUnprepareFromTransfer(var Controller: TMhiController; Outbound, Inbound: LongWord);
{ mhi_queue_buf/mhi_queue_skb to an outbound channel with MHI_EOT: the
  data is copied into one of the channel's buffers. }
function MhiQueueTransfer(var Controller: TMhiController; Channel: LongWord; Data: Pointer;
  Length: LongWord): Integer;
function MhiGetExecutionEnvironment(var Controller: TMhiController): LongWord;
function MhiGetMhiState(var Controller: TMhiController): LongWord;
procedure MhiSocReset(var Controller: TMhiController);
function MhiPmSuspend(var Controller: TMhiController): Integer;
function MhiPmResumeForce(var Controller: TMhiController): Integer;
{ mhi_download_rddm_image outside a panic: waits for the device to fill
  the RDDM table. }
function MhiDownloadRamDump(var Controller: TMhiController): Integer;
{ get_nr_avail_ring_elements. }
function MhiFreeElements(const Ring: TMhiRing): Integer;
{ mhi_alloc_bhie_table's segment count and mhi_firmware_copy_bhie's
  vector table, for the test. }
function MhiImageSegments(Size, SegmentLength: PtrUInt): Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic;

function ReadRegister(var Controller: TMhiController; Offset: LongWord): LongWord;
begin
  Result := Controller.Platform.ReadRegister(Controller.Platform.Context, Offset);
end;

procedure WriteRegister(var Controller: TMhiController; Offset, Value: LongWord);
begin
  Controller.Platform.WriteRegister(Controller.Platform.Context, Offset, Value);
end;

function LowestBit(Mask: LongWord): LongWord;
begin
  Result := 0;
  while (Result < 31) and ((Mask and (LongWord(1) shl Result)) = 0) do
    Inc(Result);
end;

function ReadRegisterField(var Controller: TMhiController; Offset, Mask: LongWord): LongWord;
begin
  Result := (ReadRegister(Controller, Offset) and Mask) shr LowestBit(Mask);
end;

procedure WriteRegisterField(var Controller: TMhiController; Offset, Mask, Value: LongWord);
var
  Current: LongWord;
begin
  Current := ReadRegister(Controller, Offset);
  Current := (Current and not Mask) or ((Value shl LowestBit(Mask)) and Mask);
  WriteRegister(Controller, Offset, Current);
end;

{ mhi_poll_reg_field: (timeout_ms * 1000) / delayus tries. }
function PollRegisterField(var Controller: TMhiController; Offset, Mask, Value, IntervalMs,
  TimeoutMs: LongWord): Integer;
var
  Retry: LongWord;
begin
  Retry := TimeoutMs div IntervalMs;
  while Retry > 0 do
  begin
    Dec(Retry);
    if ReadRegisterField(Controller, Offset, Mask) = Value then
      Exit(0);
    Controller.Platform.Idle(Controller.Platform.Context, IntervalMs);
  end;
  Result := MhiErrorTimedOut;
end;

procedure Report(var Controller: TMhiController; Text: PChar; Value: Int64);
begin
  if Assigned(Controller.Platform.Report) then
    Controller.Platform.Report(Controller.Platform.Context, Text, Value);
end;

function RandomNonZero(var Controller: TMhiController; Mask: LongWord): LongWord;
begin
  { MHI_RANDOM_U32_NONZERO: get_random_u32_inclusive(1, bmsk). }
  Result := (Controller.Platform.Random(Controller.Platform.Context) mod Mask) + 1;
end;

procedure WriteDoorbell(var Controller: TMhiController; Doorbell: LongWord; Value: QWord);
begin
  { mhi_write_db: the upper half first. }
  WriteRegister(Controller, Doorbell + 4, LongWord(Value shr 32));
  WriteRegister(Controller, Doorbell, LongWord(Value));
end;

function DoorbellAccessValid(const Controller: TMhiController): Boolean;
begin
  Result := (Controller.PmState and Controller.DoorbellAccess) <> 0;
end;

function RegisterAccessValid(const Controller: TMhiController): Boolean;
begin
  Result := (Controller.PmState and MhiPmRegisterAccessValid) <> 0;
end;

function MhiGetExecutionEnvironment(var Controller: TMhiController): LongWord;
begin
  Result := ReadRegister(Controller, Controller.Bhi + BhiExecutionEnvironment);
end;

function MhiGetMhiState(var Controller: TMhiController): LongWord;
begin
  Result := ReadRegisterField(Controller, MhiStatus, MhiStatusStateMask);
end;

procedure MhiSocReset(var Controller: TMhiController);
begin
  WriteRegister(Controller, MhiSocResetRequestOffset, MhiSocResetRequest);
  ReadRegister(Controller, MhiSocResetRequestOffset);
end;

{ mhi_set_mhi_state. }
procedure SetMhiState(var Controller: TMhiController; State: LongWord);
begin
  if State = MhiStateReset then
    WriteRegisterField(Controller, MhiControl, MhiControlResetMask, 1)
  else
    WriteRegisterField(Controller, MhiControl, MhiControlStateMask, State);
end;

function TrySetPmState(var Controller: TMhiController; State: LongWord): LongWord;
begin
  Controller.PmState := MhiTrySetPmState(Controller.PmState, State);
  Result := Controller.PmState;
end;

function FindChannel(var Controller: TMhiController; Number: LongWord): PMhiChannel;
var
  Index: Integer;
begin
  for Index := 0 to Controller.ChannelCount - 1 do
    if Controller.Channels[Index].Number = Number then
      Exit(@Controller.Channels[Index]);
  Result := nil;
end;

{ Rings. }

function MhiFreeElements(const Ring: TMhiRing): Integer;
begin
  if Ring.WriteOffset < Ring.ReadOffset then
    Result := Integer((Ring.ReadOffset - Ring.WriteOffset) div Ring.ElementSize) - 1
  else
    Result := Integer(Ring.ReadOffset div Ring.ElementSize) +
      Integer((Ring.Length - Ring.WriteOffset) div Ring.ElementSize) - 1;
end;

procedure AdvanceWrite(var Ring: TMhiRing);
begin
  Inc(Ring.WriteOffset, Ring.ElementSize);
  if Ring.WriteOffset >= Ring.Length then
    Ring.WriteOffset := 0;
end;

procedure AdvanceRead(var Ring: TMhiRing);
begin
  Inc(Ring.ReadOffset, Ring.ElementSize);
  if Ring.ReadOffset >= Ring.Length then
    Ring.ReadOffset := 0;
end;

function RingFull(const Ring: TMhiRing): Boolean;
var
  Next: LongWord;
begin
  Next := Ring.WriteOffset + Ring.ElementSize;
  if Next >= Ring.Length then
    Next := 0;
  Result := Next = Ring.ReadOffset;
end;

function ValidRingPointer(const Ring: TMhiRing; Address: QWord): Boolean;
begin
  Result := (Address >= Ring.BusBase) and (Address < Ring.BusBase + Ring.Length) and
    ((Address and (SizeOf(TMhiRingElement) - 1)) = 0);
end;

function ElementAt(const Ring: TMhiRing; Offset: LongWord): PMhiRingElement;
begin
  Result := PMhiRingElement(Ring.Base + Offset);
end;

{ mhi_alloc_aligned_ring: aligned to the ring's length. }
function AllocateAlignedRing(var Controller: TMhiController; var Ring: TMhiRing; Length: LongWord): Integer;
var
  Offset: QWord;
begin
  Ring.AllocatedSize := Length + (Length - 1);
  Ring.Allocated := Controller.Platform.AllocateDma(Controller.Platform.Context, Ring.AllocatedSize,
    Ring.AllocatedBus);
  if Ring.Allocated = nil then
    Exit(MhiErrorNoMemory);
  Ring.BusBase := (Ring.AllocatedBus + (Length - 1)) and not QWord(Length - 1);
  Offset := Ring.BusBase - Ring.AllocatedBus;
  Ring.Base := PByte(Ring.Allocated) + Offset;
  Result := 0;
end;

procedure FreeRing(var Controller: TMhiController; var Ring: TMhiRing);
begin
  if Ring.Allocated <> nil then
    Controller.Platform.FreeDma(Controller.Platform.Context, Ring.Allocated, Ring.AllocatedSize, Ring.AllocatedBus);
  Ring.Allocated := nil;
  Ring.Base := nil;
  Ring.ContextWritePointer := nil;
end;

{ mhi_ring_er_db, mhi_ring_cmd_db, mhi_ring_chan_db. }
procedure RingEventDoorbell(var Controller: TMhiController; var Event: TMhiEvent);
begin
  if (Event.BurstMode = MhiDoorbellBurstEnable) and not Event.DoorbellMode then
    Exit;
  WriteDoorbell(Controller, Event.Ring.Doorbell, Event.Ring.ContextWritePointer^);
  if Event.BurstMode = MhiDoorbellBurstEnable then
    Event.DoorbellMode := False;
end;

procedure RingCommandDoorbell(var Controller: TMhiController);
var
  Value: QWord;
begin
  Value := Controller.Command.BusBase + Controller.Command.WriteOffset;
  Controller.Command.ContextWritePointer^ := Value;
  WriteDoorbell(Controller, Controller.Command.Doorbell, Value);
end;

procedure RingChannelDoorbell(var Controller: TMhiController; var Channel: TMhiChannel);
var
  Value: QWord;
begin
  Value := Channel.Ring.BusBase + Channel.Ring.WriteOffset;
  FullMemoryBarrier;
  Channel.Ring.ContextWritePointer^ := Value;
  if (Channel.BurstMode = MhiDoorbellBurstEnable) and not Channel.DoorbellMode then
    Exit;
  WriteDoorbell(Controller, Channel.Ring.Doorbell, Value);
  if Channel.BurstMode = MhiDoorbellBurstEnable then
    Channel.DoorbellMode := False;
end;

{ Wake (mhi_assert_dev_wake, mhi_deassert_dev_wake). }
procedure WakeGet(var Controller: TMhiController; Force: Boolean);
begin
  Inc(Controller.DeviceWake);
  if Force then
  begin
    if ((Controller.PmState and MhiPmWakeDoorbellClearValid) <> 0) and not Controller.WakeSet then
    begin
      WriteDoorbell(Controller, Controller.WakeDoorbell, 1);
      Controller.WakeSet := True;
    end;
  end
  else if (Controller.DeviceWake = 1) and ((Controller.PmState and MhiPmWakeDoorbellSetValid) <> 0) and
    not Controller.WakeSet then
  begin
    WriteDoorbell(Controller, Controller.WakeDoorbell, 1);
    Controller.WakeSet := True;
  end;
end;

procedure WakePut(var Controller: TMhiController; Override: Boolean);
begin
  if Controller.DeviceWake > 0 then
    Dec(Controller.DeviceWake);
  if (Controller.DeviceWake = 0) and ((Controller.PmState and MhiPmWakeDoorbellClearValid) <> 0) and
    not Override and Controller.WakeSet then
  begin
    WriteDoorbell(Controller, Controller.WakeDoorbell, 0);
    Controller.WakeSet := False;
  end;
end;

procedure QueueTransition(var Controller: TMhiController; Transition: LongWord);
begin
  if Controller.TransitionCount < MhiMaximumTransitions then
  begin
    Controller.Transitions[Controller.TransitionCount] := Transition;
    Inc(Controller.TransitionCount);
  end;
end;

procedure Notify(var Controller: TMhiController; Reason: LongWord);
begin
  if Assigned(Controller.Platform.Status) then
    Controller.Platform.Status(Controller.Platform.Context, Reason);
end;

type
  TMhiCondition = function(var Controller: TMhiController; Argument: PtrInt): Boolean;

{ wait_event_timeout on state_event, servicing while waiting. }
function WaitFor(var Controller: TMhiController; Condition: TMhiCondition; Argument: PtrInt;
  TimeoutMs: LongWord): Boolean;
var
  Start: QWord;
begin
  Start := Controller.Platform.Milliseconds(Controller.Platform.Context);
  repeat
    MhiService(Controller);
    if Condition(Controller, Argument) then
      Exit(True);
    if Controller.Platform.Milliseconds(Controller.Platform.Context) - Start >= TimeoutMs then
      Exit(Condition(Controller, Argument));
    Controller.Platform.Idle(Controller.Platform.Context, 5);
  until False;
end;

function PmIsM0OrError(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := (Controller.PmState = MhiPmM0) or MhiPmInErrorState(Controller.PmState);
end;

function DeviceInM3OrError(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := (Controller.DeviceState = MhiStateM3) or MhiPmInErrorState(Controller.PmState);
end;

function MissionModeOrFatal(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := MhiInMissionMode(Controller.Environment) or MhiPmFatalError(Controller.PmState);
end;

function ChannelCompleted(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := PMhiChannel(Argument)^.Completed;
end;

function BhiDone(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := MhiPmInErrorState(Controller.PmState) or
    (ReadRegisterField(Controller, Controller.Bhi + BhiStatusRegister, BhiStatusMask) <> 0);
end;

function BhieTransmitDone(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := MhiPmInErrorState(Controller.PmState) or
    (ReadRegisterField(Controller, Controller.Bhie + BhieTransmitVectorStatus, BhieStatusMask) <> 0);
end;

function BhieReceiveDone(var Controller: TMhiController; Argument: PtrInt): Boolean;
begin
  Result := ReadRegisterField(Controller, Controller.Bhie + BhieReceiveVectorStatus, BhieStatusMask) <> 0;
end;

{ __mhi_device_get_sync. }
function DeviceGetSync(var Controller: TMhiController): Integer;
begin
  if MhiPmInErrorState(Controller.PmState) then
    Exit(MhiErrorInput);
  WakeGet(Controller, True);
  if not WaitFor(Controller, @PmIsM0OrError, 0, Controller.TimeoutMs) or MhiPmInErrorState(Controller.PmState) then
  begin
    WakePut(Controller, False);
    Exit(MhiErrorInput);
  end;
  Result := 0;
end;

{ Configuration (parse_ch_cfg, parse_ev_cfg, mhi_register_controller). }

function MhiRegisterController(var Controller: TMhiController; const Configuration: TMhiControllerConfiguration;
  const Platform: TMhiPlatform): Integer;
var
  Index: Integer;
  Channel: PMhiChannel;
  Event: PMhiEvent;
begin
  ZeroMemory(@Controller, SizeOf(Controller));
  Controller.Platform := Platform;
  Controller.MaximumChannels := Configuration.MaximumChannels;
  Controller.TimeoutMs := Configuration.TimeoutMs;
  if (Configuration.ChannelCount > MhiMaximumConfiguredChannels) or
    (Configuration.EventCount > MhiMaximumEventRings) then
    Exit(MhiErrorInvalid);
  Controller.ChannelCount := Configuration.ChannelCount;
  for Index := 0 to Configuration.ChannelCount - 1 do
  begin
    Channel := @Controller.Channels[Index];
    if (Configuration.Channels[Index].Number >= Controller.MaximumChannels) or
      (Configuration.Channels[Index].Elements = 0) or
      (Configuration.Channels[Index].Elements > MhiMaximumRingElements) then
      Exit(MhiErrorInvalid);
    Channel^.Number := Configuration.Channels[Index].Number;
    Channel^.Ring.Elements := Configuration.Channels[Index].Elements;
    Channel^.EventRing := Configuration.Channels[Index].EventRing;
    Channel^.Direction := Configuration.Channels[Index].Direction;
    { chtype is the direction when the configuration gives none. }
    Channel^.ChannelType := Channel^.Direction;
    Channel^.ExecutionMask := Configuration.Channels[Index].ExecutionMask;
    Channel^.PollConfiguration := Configuration.Channels[Index].PollConfiguration;
    if (Channel^.Direction <> MhiChannelOutbound) and (Channel^.Direction <> MhiChannelInbound) then
      Exit(MhiErrorInvalid);
    Channel^.BurstMode := Configuration.Channels[Index].Doorbell;
    if (Channel^.BurstMode <> MhiDoorbellBurstDisable) and (Channel^.BurstMode <> MhiDoorbellBurstEnable) then
      Exit(MhiErrorInvalid);
  end;
  Controller.EventCount := Configuration.EventCount;
  for Index := 0 to Configuration.EventCount - 1 do
  begin
    Event := @Controller.Events[Index];
    Event^.Index := Index;
    Event^.Ring.Elements := Configuration.Events[Index].Elements;
    Event^.Moderation := Configuration.Events[Index].ModerationMs;
    Event^.Vector := Configuration.Events[Index].Vector;
    Event^.BurstMode := Configuration.Events[Index].Mode;
    if (Event^.BurstMode <> MhiDoorbellBurstDisable) and (Event^.BurstMode <> MhiDoorbellBurstEnable) then
      Exit(MhiErrorInvalid);
    Event^.DataType := Configuration.Events[Index].DataType;
    if (Event^.DataType <> MhiEventRingData) and (Event^.DataType <> MhiEventRingControl) then
      Exit(MhiErrorInvalid);
    Event^.Hardware := Configuration.Events[Index].Hardware;
    if Event^.Hardware then
      Inc(Controller.HardwareEventRings);
  end;
  Controller.BufferLength := Configuration.BufferLength;
  if Controller.BufferLength = 0 then
    Controller.BufferLength := MhiMaximumTransferUnit;
  Controller.DoorbellAccess := MhiPmM0 or MhiPmM2;
  Controller.PmState := MhiPmDisable;
  Controller.Environment := MhiEnvironmentMaximum;
  Result := 0;
end;

{ mhi_init_dev_ctxt. }
function InitializeDeviceContexts(var Controller: TMhiController): Integer;
var
  Index: Integer;
  Context: PMhiContext;
  Event: PMhiEvent;
  Configuration: LongWord;
begin
  Controller.DeviceWake := 0;
  Controller.PendingPackets := 0;
  Controller.ChannelContexts := Controller.Platform.AllocateDma(Controller.Platform.Context,
    SizeOf(TMhiContext) * Controller.MaximumChannels, Controller.ChannelContextsBus);
  if Controller.ChannelContexts = nil then
    Exit(MhiErrorNoMemory);
  for Index := 0 to Controller.ChannelCount - 1 do
    with Controller.Channels[Index] do
    begin
      Context := @Controller.ChannelContexts[Number];
      Configuration := Context^.Word0;
      Configuration := Configuration and not ChannelContextStateMask;
      Configuration := Configuration or MhiChannelDisabled;
      Configuration := Configuration and not ChannelContextBurstModeMask;
      Configuration := Configuration or (BurstMode shl ChannelContextBurstModeShift);
      Configuration := Configuration and not ChannelContextPollConfigurationMask;
      Configuration := Configuration or ((PollConfiguration shl ChannelContextPollConfigurationShift) and
        ChannelContextPollConfigurationMask);
      Context^.Word0 := Configuration;
      Context^.Word1 := ChannelType;
      Context^.Word2 := EventRing;
      State := MhiChannelDisabled;
    end;
  Controller.EventContexts := Controller.Platform.AllocateDma(Controller.Platform.Context,
    SizeOf(TMhiContext) * Controller.EventCount, Controller.EventContextsBus);
  if Controller.EventContexts = nil then
    Exit(MhiErrorNoMemory);
  for Index := 0 to Controller.EventCount - 1 do
  begin
    Event := @Controller.Events[Index];
    Context := @Controller.EventContexts[Index];
    Configuration := Context^.Word0;
    Configuration := Configuration and not EventContextModerationCountMask;
    Configuration := Configuration and not EventContextModerationTimeMask;
    Configuration := Configuration or (Event^.Moderation shl EventContextModerationTimeShift);
    Context^.Word0 := Configuration;
    Context^.Word1 := MhiEventRingTypeValid;
    Context^.Word2 := Event^.Vector;
    Event^.DoorbellMode := True;
    Event^.Ring.ElementSize := SizeOf(TMhiRingElement);
    Event^.Ring.Length := Event^.Ring.ElementSize * Event^.Ring.Elements;
    Result := AllocateAlignedRing(Controller, Event^.Ring, Event^.Ring.Length);
    if Result <> 0 then
      Exit;
    Event^.Ring.ReadOffset := 0;
    Event^.Ring.WriteOffset := 0;
    Context^.RingBase := Event^.Ring.BusBase;
    Context^.ReadPointer := Context^.RingBase;
    Context^.WritePointer := Context^.RingBase;
    Context^.RingLength := Event^.Ring.Length;
    Event^.Ring.ContextWritePointer := @Context^.WritePointer;
  end;
  Controller.CommandContexts := Controller.Platform.AllocateDma(Controller.Platform.Context,
    SizeOf(TMhiContext) * MhiCommandRings, Controller.CommandContextsBus);
  if Controller.CommandContexts = nil then
    Exit(MhiErrorNoMemory);
  Controller.Command.ElementSize := SizeOf(TMhiRingElement);
  Controller.Command.Elements := MhiCommandElementsPerRing;
  Controller.Command.Length := Controller.Command.ElementSize * Controller.Command.Elements;
  Result := AllocateAlignedRing(Controller, Controller.Command, Controller.Command.Length);
  if Result <> 0 then
    Exit;
  Controller.Command.ReadOffset := 0;
  Controller.Command.WriteOffset := 0;
  Context := Controller.CommandContexts;
  Context^.RingBase := Controller.Command.BusBase;
  Context^.ReadPointer := Context^.RingBase;
  Context^.WritePointer := Context^.RingBase;
  Context^.RingLength := Controller.Command.Length;
  Controller.Command.ContextWritePointer := @Context^.WritePointer;
  Result := 0;
end;

procedure FreeImage(var Controller: TMhiController; var Image: TMhiImage);
var
  Index: Integer;
begin
  for Index := 0 to Image.Entries - 1 do
    if Image.Segments[Index].Data <> nil then
    begin
      Controller.Platform.FreeDma(Controller.Platform.Context, Image.Segments[Index].Data,
        Image.Segments[Index].Length, Image.Segments[Index].Bus);
      Image.Segments[Index].Data := nil;
    end;
  Image.Entries := 0;
end;

{ mhi_deinit_dev_ctxt. }
procedure DeinitializeDeviceContexts(var Controller: TMhiController);
var
  Index: Integer;
begin
  FreeRing(Controller, Controller.Command);
  for Index := 0 to Controller.EventCount - 1 do
    FreeRing(Controller, Controller.Events[Index].Ring);
  if Controller.CommandContexts <> nil then
    Controller.Platform.FreeDma(Controller.Platform.Context, Controller.CommandContexts,
      SizeOf(TMhiContext) * MhiCommandRings, Controller.CommandContextsBus);
  if Controller.EventContexts <> nil then
    Controller.Platform.FreeDma(Controller.Platform.Context, Controller.EventContexts,
      SizeOf(TMhiContext) * Controller.EventCount, Controller.EventContextsBus);
  if Controller.ChannelContexts <> nil then
    Controller.Platform.FreeDma(Controller.Platform.Context, Controller.ChannelContexts,
      SizeOf(TMhiContext) * Controller.MaximumChannels, Controller.ChannelContextsBus);
  Controller.CommandContexts := nil;
  Controller.EventContexts := nil;
  Controller.ChannelContexts := nil;
end;

{ The BHIe tables (mhi_alloc_bhie_table, mhi_firmware_copy_bhie). }

function MhiImageSegments(Size, SegmentLength: PtrUInt): Integer;
begin
  Result := Integer((Size + SegmentLength - 1) div SegmentLength) + 1;
end;

function AllocateBhieTable(var Controller: TMhiController; var Image: TMhiImage; Size: PtrUInt): Integer;
var
  Segments, Index: Integer;
  Length: PtrUInt;
begin
  Segments := MhiImageSegments(Size, Controller.SegmentLength);
  if Segments > MhiMaximumImageSegments then
    Exit(MhiErrorNoMemory);
  Image.Entries := Segments;
  for Index := 0 to Segments - 1 do
  begin
    Length := Controller.SegmentLength;
    if Index = Segments - 1 then
      Length := SizeOf(TBhiVectorEntry) * Index;
    Image.Segments[Index].Length := Length;
    Image.Segments[Index].Data := Controller.Platform.AllocateDma(Controller.Platform.Context, Length,
      Image.Segments[Index].Bus);
    if Image.Segments[Index].Data = nil then
    begin
      FreeImage(Controller, Image);
      Exit(MhiErrorNoMemory);
    end;
  end;
  Result := 0;
end;

procedure CopyFirmwareToBhie(Data: PByte; Remainder: PtrUInt; var Image: TMhiImage);
var
  Vector: PBhiVectorEntry;
  Index: Integer;
  Count: PtrUInt;
begin
  Vector := PBhiVectorEntry(Image.Segments[Image.Entries - 1].Data);
  Index := 0;
  while Remainder > 0 do
  begin
    Count := Remainder;
    if Count > Image.Segments[Index].Length then
      Count := Image.Segments[Index].Length;
    CopyMemory(Image.Segments[Index].Data, Data, Count);
    Vector^.BusAddress := Image.Segments[Index].Bus;
    Vector^.Size := Count;
    Inc(Data, Count);
    Dec(Remainder, Count);
    Inc(Vector);
    Inc(Index);
  end;
end;

{ mhi_rddm_prepare. }
function PrepareRamDump(var Controller: TMhiController; var Image: TMhiImage): Integer;
var
  Vector: PBhiVectorEntry;
  Index: Integer;
  Table: ^TMhiBuffer;
begin
  Vector := PBhiVectorEntry(Image.Segments[Image.Entries - 1].Data);
  for Index := 0 to Image.Entries - 2 do
  begin
    Vector^.BusAddress := Image.Segments[Index].Bus;
    Vector^.Size := Image.Segments[Index].Length;
    Inc(Vector);
  end;
  Table := @Image.Segments[Image.Entries - 1];
  WriteRegister(Controller, Controller.Bhie + BhieReceiveVectorAddressHigh, LongWord(Table^.Bus shr 32));
  WriteRegister(Controller, Controller.Bhie + BhieReceiveVectorAddressLow, LongWord(Table^.Bus));
  WriteRegister(Controller, Controller.Bhie + BhieReceiveVectorSize, Table^.Length);
  WriteRegisterField(Controller, Controller.Bhie + BhieReceiveVectorDoorbell, BhieSequenceMask,
    RandomNonZero(Controller, BhieSequenceMask));
  Result := 0;
end;

function MhiPrepareForPowerUp(var Controller: TMhiController): Integer;
var
  Offset: LongWord;
begin
  Result := InitializeDeviceContexts(Controller);
  if Result <> 0 then
  begin
    DeinitializeDeviceContexts(Controller);
    Exit;
  end;
  Offset := ReadRegister(Controller, MhiBhiOffset);
  if Offset >= Controller.RegisterLength then
  begin
    Report(Controller, 'BHI offset is out of range', Offset);
    DeinitializeDeviceContexts(Controller);
    Exit(MhiErrorRange);
  end;
  Controller.Bhi := Offset;
  if Controller.FbcDownload or (Controller.RddmSize <> 0) or (Controller.SegmentLength <> 0) then
  begin
    Offset := ReadRegister(Controller, MhiBhieOffset);
    if Offset >= Controller.RegisterLength then
    begin
      Report(Controller, 'BHIe offset is out of range', Offset);
      DeinitializeDeviceContexts(Controller);
      Exit(MhiErrorRange);
    end;
    Controller.Bhie := Offset;
  end;
  if Controller.RddmSize <> 0 then
  begin
    { The BHIe receive registers' power-on values are undefined. }
    Offset := BhieReceiveVectorAddressLow;
    while Offset <= BhieReceiveVectorStatus do
    begin
      WriteRegister(Controller, Controller.Bhie + Offset, 0);
      Inc(Offset, 4);
    end;
    if AllocateBhieTable(Controller, Controller.RddmImage, Controller.RddmSize) = 0 then
    begin
      Controller.HaveRddmImage := True;
      PrepareRamDump(Controller, Controller.RddmImage);
    end;
  end;
  Controller.Prepared := True;
  Result := 0;
end;

procedure MhiUnprepareAfterPowerDown(var Controller: TMhiController);
begin
  if Controller.HaveFbcImage then
    FreeImage(Controller, Controller.FbcImage);
  Controller.HaveFbcImage := False;
  if Controller.HaveRddmImage then
    FreeImage(Controller, Controller.RddmImage);
  Controller.HaveRddmImage := False;
  DeinitializeDeviceContexts(Controller);
  Controller.Prepared := False;
end;

{ mhi_init_mmio. }
function InitializeMmio(var Controller: TMhiController): Integer;
var
  Offset: LongWord;
  Index: Integer;
begin
  Offset := ReadRegister(Controller, MhiChannelDoorbellOffset);
  if Offset >= Controller.RegisterLength - 8 * MhiDeviceWakeDoorbell then
  begin
    Report(Controller, 'CHDB offset is out of range', Offset);
    Exit(MhiErrorRange);
  end;
  Controller.WakeDoorbell := Offset + 8 * MhiDeviceWakeDoorbell;
  Controller.WakeSet := False;
  for Index := 0 to Controller.ChannelCount - 1 do
    Controller.Channels[Index].Ring.Doorbell := Offset + 8 * Controller.Channels[Index].Number;
  Offset := ReadRegister(Controller, MhiEventDoorbellOffset);
  if Offset >= Controller.RegisterLength - 8 * LongWord(Controller.EventCount) then
  begin
    Report(Controller, 'ERDB offset is out of range', Offset);
    Exit(MhiErrorRange);
  end;
  for Index := 0 to Controller.EventCount - 1 do
    Controller.Events[Index].Ring.Doorbell := Offset + 8 * LongWord(Index);
  Controller.Command.Doorbell := MhiCommandDoorbellLower;
  WriteRegister(Controller, MhiChannelContextBaseHigher, LongWord(Controller.ChannelContextsBus shr 32));
  WriteRegister(Controller, MhiChannelContextBaseLower, LongWord(Controller.ChannelContextsBus));
  WriteRegister(Controller, MhiEventContextBaseHigher, LongWord(Controller.EventContextsBus shr 32));
  WriteRegister(Controller, MhiEventContextBaseLower, LongWord(Controller.EventContextsBus));
  WriteRegister(Controller, MhiCommandContextBaseHigher, LongWord(Controller.CommandContextsBus shr 32));
  WriteRegister(Controller, MhiCommandContextBaseLower, LongWord(Controller.CommandContextsBus));
  WriteRegister(Controller, MhiControlBaseHigher, LongWord(Controller.IovaStart shr 32));
  WriteRegister(Controller, MhiControlBaseLower, LongWord(Controller.IovaStart));
  WriteRegister(Controller, MhiDataBaseHigher, LongWord(Controller.IovaStart shr 32));
  WriteRegister(Controller, MhiDataBaseLower, LongWord(Controller.IovaStart));
  WriteRegister(Controller, MhiControlLimitHigher, LongWord(Controller.IovaStop shr 32));
  WriteRegister(Controller, MhiControlLimitLower, LongWord(Controller.IovaStop));
  WriteRegister(Controller, MhiDataLimitHigher, LongWord(Controller.IovaStop shr 32));
  WriteRegister(Controller, MhiDataLimitLower, LongWord(Controller.IovaStop));
  WriteRegisterField(Controller, MhiConfiguration, MhiConfigurationEventRingsMask, Controller.EventCount);
  WriteRegisterField(Controller, MhiConfiguration, MhiConfigurationHardwareEventRingsMask,
    Controller.HardwareEventRings);
  Result := 0;
end;

{ mhi_ready_state_transition. }
function ReadyStateTransition(var Controller: TMhiController): Integer;
var
  Index: Integer;
  Event: PMhiEvent;
  Timeout: LongWord;
begin
  if MhiPmInFatalState(Controller.PmState) then
  begin
    Report(Controller, 'Device link is not accessible', 0);
    Exit(MhiErrorInput);
  end;
  Result := PollRegisterField(Controller, MhiControl, MhiControlResetMask, 0, 25, Controller.TimeoutMs);
  if Result <> 0 then
  begin
    Report(Controller, 'Device failed to clear MHI Reset', Result);
    Exit;
  end;
  Timeout := Controller.ReadyTimeoutMs;
  if Timeout = 0 then
    Timeout := Controller.TimeoutMs;
  Result := PollRegisterField(Controller, MhiStatus, MhiStatusReadyMask, 1, 25, Timeout);
  if Result <> 0 then
  begin
    Report(Controller, 'Device failed to enter MHI Ready', Result);
    Exit;
  end;
  Controller.DeviceState := MhiStateReady;
  if TrySetPmState(Controller, MhiPmPowerOnReset) <> MhiPmPowerOnReset then
  begin
    Report(Controller, 'Error moving to state POWER ON RESET from', Controller.PmState);
    Exit(MhiErrorInput);
  end;
  if not RegisterAccessValid(Controller) or (InitializeMmio(Controller) <> 0) then
  begin
    Report(Controller, 'Error configuring MMIO registers', 0);
    Exit(MhiErrorInput);
  end;
  for Index := 0 to Controller.EventCount - 1 do
  begin
    Event := @Controller.Events[Index];
    if Event^.Hardware then
      Continue;
    Event^.Ring.WriteOffset := Event^.Ring.Length - Event^.Ring.ElementSize;
    Event^.Ring.ContextWritePointer^ := Event^.Ring.BusBase + Event^.Ring.Length - Event^.Ring.ElementSize;
    RingEventDoorbell(Controller, Event^);
  end;
  SetMhiState(Controller, MhiStateM0);
  Result := 0;
end;

{ The firmware load (boot.c). }

function LoadBhi(var Controller: TMhiController; const Buffer: TMhiBuffer): Integer;
var
  Status: LongWord;
begin
  if not RegisterAccessValid(Controller) then
    Exit(MhiErrorInput);
  WriteRegister(Controller, Controller.Bhi + BhiStatusRegister, 0);
  WriteRegister(Controller, Controller.Bhi + BhiImageAddressHigh, LongWord(Buffer.Bus shr 32));
  WriteRegister(Controller, Controller.Bhi + BhiImageAddressLow, LongWord(Buffer.Bus));
  WriteRegister(Controller, Controller.Bhi + BhiImageSize, Buffer.Length);
  WriteRegister(Controller, Controller.Bhi + BhiImageTransferDoorbell,
    RandomNonZero(Controller, BhiTransferDoorbellSequenceMask));
  if not WaitFor(Controller, @BhiDone, 0, Controller.TimeoutMs) then
  begin
    if MhiPmInErrorState(Controller.PmState) then
      Exit(MhiErrorInput);
    Exit(MhiErrorTimedOut);
  end;
  if MhiPmInErrorState(Controller.PmState) then
    Exit(MhiErrorInput);
  Status := ReadRegisterField(Controller, Controller.Bhi + BhiStatusRegister, BhiStatusMask);
  if Status = BhiStatusError then
  begin
    { mhi_fw_load_error_dump }
    Report(Controller, 'BHI ERROR_CODE', ReadRegister(Controller, Controller.Bhi + BhiErrorCode));
    Report(Controller, 'BHI ERROR_DBG1', ReadRegister(Controller, Controller.Bhi + BhiErrorDebug1));
    Report(Controller, 'BHI ERROR_DBG2', ReadRegister(Controller, Controller.Bhi + BhiErrorDebug2));
    Report(Controller, 'BHI ERROR_DBG3', ReadRegister(Controller, Controller.Bhi + BhiErrorDebug3));
    Exit(MhiErrorInput);
  end;
  Result := 0;
end;

function LoadBhie(var Controller: TMhiController; const Table: TMhiBuffer): Integer;
var
  Status: LongWord;
begin
  if not RegisterAccessValid(Controller) then
    Exit(MhiErrorInput);
  WriteRegister(Controller, Controller.Bhie + BhieTransmitVectorAddressHigh, LongWord(Table.Bus shr 32));
  WriteRegister(Controller, Controller.Bhie + BhieTransmitVectorAddressLow, LongWord(Table.Bus));
  WriteRegister(Controller, Controller.Bhie + BhieTransmitVectorSize, Table.Length);
  WriteRegisterField(Controller, Controller.Bhie + BhieTransmitVectorDoorbell, BhieSequenceMask,
    RandomNonZero(Controller, BhieSequenceMask));
  if not WaitFor(Controller, @BhieTransmitDone, 0, Controller.TimeoutMs) then
  begin
    if MhiPmInErrorState(Controller.PmState) then
      Exit(MhiErrorInput);
    Exit(MhiErrorTimedOut);
  end;
  Status := ReadRegisterField(Controller, Controller.Bhie + BhieTransmitVectorStatus, BhieStatusMask);
  if MhiPmInErrorState(Controller.PmState) or (Status <> BhieStatusTransferComplete) then
    Exit(MhiErrorInput);
  Result := 0;
end;

procedure FirmwareLoadFailed(var Controller: TMhiController);
begin
  if Controller.HaveFbcImage then
    FreeImage(Controller, Controller.FbcImage);
  Controller.HaveFbcImage := False;
  TrySetPmState(Controller, MhiPmFirmwareDownloadError);
end;

{ mhi_fw_load_handler. }
procedure FirmwareLoadHandler(var Controller: TMhiController);
var
  Size, ImageSize: PtrUInt;
  Image: PByte;
  Buffer: TMhiBuffer;
  Result: Integer;
begin
  if MhiPmInErrorState(Controller.PmState) then
    Exit;
  Controller.SerialNumber := ReadRegister(Controller, Controller.Bhi + BhiSerialNumber);
  if MhiFirmwareLoadCapable(Controller.Environment) then
  begin
    if (Controller.FirmwareData = nil) or (Controller.FbcDownload and ((Controller.SblSize = 0) or
      (Controller.SegmentLength = 0))) then
    begin
      Report(Controller, 'No firmware image defined or !sbl_size || !seg_len', 0);
      FirmwareLoadFailed(Controller);
      Exit;
    end;
    if Controller.FbcDownload then
      Size := Controller.SblSize
    else
      Size := Controller.FirmwareSize;
    if Size > Controller.FirmwareSize then
      Size := Controller.FirmwareSize;
    { mhi_load_image_bhi (FBC loads the SBL by BHI; plain BHIe, which no
      ath11k chip uses, is not built). }
    Buffer.Length := Size;
    Buffer.Data := Controller.Platform.AllocateDma(Controller.Platform.Context, Size, Buffer.Bus);
    if Buffer.Data = nil then
    begin
      FirmwareLoadFailed(Controller);
      Exit;
    end;
    CopyMemory(Buffer.Data, Controller.FirmwareData, Size);
    Result := LoadBhi(Controller, Buffer);
    Controller.Platform.FreeDma(Controller.Platform.Context, Buffer.Data, Size, Buffer.Bus);
    if Result <> 0 then
    begin
      Report(Controller, 'MHI did not load image over BHI', Result);
      FirmwareLoadFailed(Controller);
      Exit;
    end;
    Controller.DeviceState := MhiStateReset;
    if Controller.FbcDownload then
    begin
      Image := Controller.FirmwareData;
      ImageSize := Controller.FirmwareSize;
      { A second ELF image (the WLAN firmware) after the SBL is loaded on
        its own. }
      if (ImageSize > Controller.SblSize + 4) and (Image[Controller.SblSize] = $7F) and
        (Image[Controller.SblSize + 1] = Ord('E')) and (Image[Controller.SblSize + 2] = Ord('L')) and
        (Image[Controller.SblSize + 3] = Ord('F')) then
      begin
        Inc(Image, Controller.SblSize);
        Dec(ImageSize, Controller.SblSize);
      end;
      if AllocateBhieTable(Controller, Controller.FbcImage, ImageSize) <> 0 then
      begin
        FirmwareLoadFailed(Controller);
        Exit;
      end;
      Controller.HaveFbcImage := True;
      CopyFirmwareToBhie(Image, ImageSize, Controller.FbcImage);
    end;
  end;
  if ReadyStateTransition(Controller) <> 0 then
  begin
    Report(Controller, 'MHI did not enter READY state', 0);
    FirmwareLoadFailed(Controller);
  end;
end;

{ mhi_download_amss_image. }
function DownloadAmssImage(var Controller: TMhiController): Integer;
begin
  if not Controller.HaveFbcImage then
    Exit(MhiErrorInput);
  Result := LoadBhie(Controller, Controller.FbcImage.Segments[Controller.FbcImage.Entries - 1]);
  if Result <> 0 then
  begin
    Report(Controller, 'MHI did not load AMSS over BHIe', Result);
    TrySetPmState(Controller, MhiPmFirmwareDownloadError);
  end;
end;

{ State changes. }

function M0Transition(var Controller: TMhiController): Integer;
var
  Index: Integer;
begin
  Controller.DeviceState := MhiStateM0;
  if TrySetPmState(Controller, MhiPmM0) <> MhiPmM0 then
  begin
    Report(Controller, 'Unable to transition to M0 state', Controller.PmState);
    Exit(MhiErrorInput);
  end;
  Inc(Controller.M0Count);
  WakeGet(Controller, True);
  if MhiInMissionMode(Controller.Environment) then
  begin
    for Index := 0 to Controller.EventCount - 1 do
      RingEventDoorbell(Controller, Controller.Events[Index]);
    if Controller.Command.ReadOffset <> Controller.Command.WriteOffset then
      RingCommandDoorbell(Controller);
  end;
  for Index := 0 to Controller.ChannelCount - 1 do
    with Controller.Channels[Index] do
      if (Ring.Base <> nil) and (Ring.WriteOffset <> Ring.ReadOffset) and (State = MhiChannelEnabled) then
        RingChannelDoorbell(Controller, Controller.Channels[Index]);
  WakePut(Controller, False);
  Result := 0;
end;

procedure M1Transition(var Controller: TMhiController);
begin
  if TrySetPmState(Controller, MhiPmM2) <> MhiPmM2 then
    Exit;
  SetMhiState(Controller, MhiStateM2);
  Controller.DeviceState := MhiStateM2;
  Inc(Controller.M2Count);
  if (Controller.PendingPackets <> 0) or (Controller.DeviceWake <> 0) then
  begin
    WakeGet(Controller, True);
    WakePut(Controller, True);
  end
  else
    Notify(Controller, MhiCallbackIdle);
end;

function M3Transition(var Controller: TMhiController): Integer;
begin
  Controller.DeviceState := MhiStateM3;
  if TrySetPmState(Controller, MhiPmM3) <> MhiPmM3 then
  begin
    Report(Controller, 'Unable to transition to M3 state', Controller.PmState);
    Exit(MhiErrorInput);
  end;
  Inc(Controller.M3Count);
  Result := 0;
end;

{ mhi_pm_sys_err_handler: a controller with an RDDM table waits for the
  RDDM execution environment instead. }
procedure SystemErrorHandler(var Controller: TMhiController);
begin
  if Controller.HaveRddmImage then
    Exit;
  QueueTransition(Controller, MhiTransitionSystemError);
end;

procedure UnprepareChannel(var Controller: TMhiController; var Channel: TMhiChannel); forward;

procedure DestroyDevices(var Controller: TMhiController);
var
  Index: Integer;
begin
  Notify(Controller, MhiCallbackDevicesDestroyed);
  for Index := 0 to Controller.ChannelCount - 1 do
    if Controller.Channels[Index].Ring.Base <> nil then
      UnprepareChannel(Controller, Controller.Channels[Index]);
end;

procedure ResetCommandAndEventRings(var Controller: TMhiController);
var
  Index: Integer;
  Context: PMhiContext;
begin
  Controller.Command.ReadOffset := 0;
  Controller.Command.WriteOffset := 0;
  Controller.CommandContexts^.ReadPointer := Controller.CommandContexts^.RingBase;
  Controller.CommandContexts^.WritePointer := Controller.CommandContexts^.RingBase;
  for Index := 0 to Controller.EventCount - 1 do
  begin
    Context := @Controller.EventContexts[Index];
    Controller.Events[Index].Ring.ReadOffset := 0;
    Controller.Events[Index].Ring.WriteOffset := 0;
    Context^.ReadPointer := Context^.RingBase;
    Context^.WritePointer := Context^.RingBase;
  end;
end;

{ mhi_pm_mission_mode_transition. }
function MissionModeTransition(var Controller: TMhiController): Integer;
var
  Environment: LongWord;
  Index: Integer;
  Event: PMhiEvent;
begin
  Environment := MhiEnvironmentMaximum;
  if RegisterAccessValid(Controller) then
    Environment := MhiGetExecutionEnvironment(Controller);
  if not MhiInMissionMode(Environment) then
  begin
    Controller.PmState := MhiPmLinkDownFatal;
    Exit(MhiErrorInput);
  end;
  Controller.Environment := Environment;
  Notify(Controller, MhiCallbackMissionMode);
  Result := DeviceGetSync(Controller);
  if Result <> 0 then
    Exit;
  if MhiPmInErrorState(Controller.PmState) then
    Result := MhiErrorInput
  else
    for Index := 0 to Controller.EventCount - 1 do
    begin
      Event := @Controller.Events[Index];
      if not Event^.Hardware then
        Continue;
      Event^.Ring.WriteOffset := Event^.Ring.Length - Event^.Ring.ElementSize;
      Event^.Ring.ContextWritePointer^ := Event^.Ring.BusBase + Event^.Ring.Length - Event^.Ring.ElementSize;
      if DoorbellAccessValid(Controller) then
        RingEventDoorbell(Controller, Event^);
    end;
  WakePut(Controller, False);
end;

{ mhi_pm_sys_error_transition. }
procedure SystemErrorTransition(var Controller: TMhiController);
var
  Previous, State, Environment: LongWord;
  ResetDevice: Boolean;
begin
  Notify(Controller, MhiCallbackSystemError);
  Previous := Controller.PmState;
  if TrySetPmState(Controller, MhiPmSystemErrorProcess) <> MhiPmSystemErrorProcess then
    Exit;
  Controller.Environment := MhiEnvironmentDisableTransition;
  Controller.DeviceState := MhiStateReset;
  ResetDevice := False;
  if (Previous and MhiPmRegisterAccessValid) <> 0 then
  begin
    State := MhiGetMhiState(Controller);
    Environment := MhiGetExecutionEnvironment(Controller);
    if State = MhiStateSystemError then
      ResetDevice := True
    else if (Environment <> MhiEnvironmentPrimaryBootLoader) and (Environment <> MhiEnvironmentSecondaryBootLoader) then
      ResetDevice := True;
  end;
  if ResetDevice then
  begin
    SetMhiState(Controller, MhiStateReset);
    if PollRegisterField(Controller, MhiControl, MhiControlResetMask, 0, 25, Controller.TimeoutMs) <> 0 then
    begin
      Report(Controller, 'Device failed to exit MHI Reset state', 0);
      if TrySetPmState(Controller, MhiPmSystemErrorFail) <> MhiPmSystemErrorFail then
        Exit;
    end;
    WriteRegister(Controller, Controller.Bhi + BhiInterruptVector, 0);
  end;
  DestroyDevices(Controller);
  ResetCommandAndEventRings(Controller);
  if MhiInPrimaryBootLoader(MhiGetExecutionEnvironment(Controller)) then
  begin
    if TrySetPmState(Controller, MhiPmPowerOnReset) <> MhiPmPowerOnReset then
      Exit;
    QueueTransition(Controller, MhiTransitionPrimaryBootLoader);
  end
  else
    QueueTransition(Controller, MhiTransitionReady);
end;

{ mhi_pm_disable_transition. }
procedure DisableTransition(var Controller: TMhiController; DestroyDevice: Boolean);
begin
  if not MhiPmInFatalState(Controller.PmState) and
    not (Controller.HaveRddmImage and (MhiGetExecutionEnvironment(Controller) = MhiEnvironmentRamDump)) then
  begin
    SetMhiState(Controller, MhiStateReset);
    if PollRegisterField(Controller, MhiControl, MhiControlResetMask, 0, 25, Controller.TimeoutMs) <> 0 then
      Report(Controller, 'Device failed to clear MHI Reset', 0);
    WriteRegister(Controller, Controller.Bhi + BhiInterruptVector, 0);
    if not MhiInPrimaryBootLoader(MhiGetExecutionEnvironment(Controller)) then
      if PollRegisterField(Controller, MhiStatus, MhiStatusReadyMask, 1, 25, Controller.TimeoutMs) <> 0 then
        Report(Controller, 'Device failed to enter READY state', 0);
  end;
  if DestroyDevice then
    DestroyDevices(Controller);
  ResetCommandAndEventRings(Controller);
  if TrySetPmState(Controller, MhiPmDisable) <> MhiPmDisable then
    Report(Controller, 'Error moving from PM state to DISABLE', Controller.PmState);
end;

procedure RunTransitions(var Controller: TMhiController);
var
  Transition: LongWord;
  Index: Integer;
begin
  if Controller.RunningTransitions then
    Exit;
  Controller.RunningTransitions := True;
  while Controller.TransitionCount > 0 do
  begin
    Transition := Controller.Transitions[0];
    Dec(Controller.TransitionCount);
    for Index := 0 to Controller.TransitionCount - 1 do
      Controller.Transitions[Index] := Controller.Transitions[Index + 1];
    case Transition of
      MhiTransitionPrimaryBootLoader:
        begin
          if RegisterAccessValid(Controller) then
            Controller.Environment := MhiGetExecutionEnvironment(Controller);
          FirmwareLoadHandler(Controller);
        end;
      MhiTransitionSecondaryBootLoader:
        begin
          Controller.Environment := MhiEnvironmentSecondaryBootLoader;
          if Controller.FbcDownload then
            DownloadAmssImage(Controller);
        end;
      MhiTransitionMissionMode:
        MissionModeTransition(Controller);
      MhiTransitionFlashProgrammer:
        Controller.Environment := MhiEnvironmentFlashProgrammer;
      MhiTransitionReady:
        ReadyStateTransition(Controller);
      MhiTransitionSystemError:
        SystemErrorTransition(Controller);
      MhiTransitionDisable:
        DisableTransition(Controller, False);
      MhiTransitionDisableDestroyDevice:
        DisableTransition(Controller, True);
    end;
  end;
  Controller.RunningTransitions := False;
end;

{ Event rings. }

procedure RecycleEventElement(var Ring: TMhiRing);
begin
  AdvanceWrite(Ring);
  Ring.ContextWritePointer^ := Ring.BusBase + Ring.WriteOffset;
  AdvanceRead(Ring);
end;

procedure QueueInboundBuffer(var Controller: TMhiController; var Channel: TMhiChannel; Data: PByte; Bus: QWord;
  Length: LongWord); forward;

{ parse_xfer_event. }
procedure ParseTransferEvent(var Controller: TMhiController; const Event: TMhiRingElement;
  var Channel: TMhiChannel);
var
  Code, TransferLength, EventOffset, DeviceOffset, NextOffset: LongWord;
  Address: QWord;
  Status: Integer;
  Buffer: TMhiBuffer;
begin
  Code := MhiEventCode(Event);
  Status := 0;
  if Code = MhiCompletionOverflow then
    Status := MhiErrorOverflow;
  if Channel.State <> MhiChannelEnabled then
    Exit;
  case Code of
    MhiCompletionOverflow, MhiCompletionEndOfBlock, MhiCompletionEndOfTransfer:
      begin
        Address := Event.Pointer;
        if not ValidRingPointer(Channel.Ring, Address) then
        begin
          Report(Controller, 'Event element points outside of the tre ring', Channel.Number);
          Exit;
        end;
        EventOffset := LongWord(Address - Channel.Ring.BusBase);
        DeviceOffset := EventOffset + Channel.Ring.ElementSize;
        if DeviceOffset >= Channel.Ring.Length then
          DeviceOffset := 0;
        NextOffset := Channel.Ring.ReadOffset + Channel.Ring.ElementSize;
        if NextOffset >= Channel.Ring.Length then
          NextOffset := 0;
        if (DeviceOffset <> NextOffset) and not MhiTransferChain(ElementAt(Channel.Ring, Channel.Ring.ReadOffset)^) then
        begin
          Report(Controller, 'Event element points to an unexpected TRE', Channel.Number);
          Exit;
        end;
        while Channel.Ring.ReadOffset <> DeviceOffset do
        begin
          Buffer := Channel.Buffers[Channel.BufferRead];
          if Channel.Ring.ReadOffset = EventOffset then
            TransferLength := MhiEventLength(Event)
          else
            TransferLength := Buffer.Length;
          if TransferLength > Buffer.Length then
            TransferLength := Buffer.Length;
          Inc(Channel.BufferRead);
          if Channel.BufferRead >= Channel.Ring.Elements then
            Channel.BufferRead := 0;
          AdvanceRead(Channel.Ring);
          if Channel.Direction = MhiChannelOutbound then
          begin
            { The buffer goes back to the pool; the client's ul callback
              only frees its copy. }
            if Controller.PendingPackets > 0 then
              Dec(Controller.PendingPackets);
          end
          else
          begin
            if Assigned(Controller.Platform.Received) then
              Controller.Platform.Received(Controller.Platform.Context, Channel.Number, Buffer.Data,
                TransferLength, Status);
            { qcom_mhi_qrtr_dl_callback recycles the buffer, unless the
              transfer failed. }
            if Status = 0 then
              QueueInboundBuffer(Controller, Channel, Buffer.Data, Buffer.Bus, Buffer.Length);
          end;
        end;
      end;
    MhiCompletionOutOfBlock, MhiCompletionDoorbellMode:
      begin
        Channel.DoorbellMode := True;
        if (Channel.Ring.WriteOffset <> Channel.Ring.ReadOffset) and DoorbellAccessValid(Controller) then
          RingChannelDoorbell(Controller, Channel);
      end;
  else
    Report(Controller, 'Unknown event', Code);
  end;
end;

{ mhi_process_cmd_completion. }
procedure ProcessCommandCompletion(var Controller: TMhiController; const Event: TMhiRingElement);
var
  Channel: PMhiChannel;
  Command: PMhiRingElement;
begin
  if not ValidRingPointer(Controller.Command, Event.Pointer) then
  begin
    Report(Controller, 'Event element points outside of the cmd ring', 0);
    Exit;
  end;
  Command := ElementAt(Controller.Command, LongWord(Event.Pointer - Controller.Command.BusBase));
  Channel := FindChannel(Controller, MhiCommandChannel(Command^));
  if Channel <> nil then
  begin
    Channel^.CompletionCode := MhiEventCode(Event);
    Channel^.Completed := True;
  end
  else
    Report(Controller, 'Completion packet for invalid channel ID', MhiCommandChannel(Command^));
  AdvanceRead(Controller.Command);
end;

procedure ProcessStateChange(var Controller: TMhiController; NewState: LongWord);
begin
  case NewState of
    MhiStateM0: M0Transition(Controller);
    MhiStateM1: M1Transition(Controller);
    MhiStateM3: M3Transition(Controller);
    MhiStateSystemError:
      if TrySetPmState(Controller, MhiPmSystemErrorDetect) = MhiPmSystemErrorDetect then
        SystemErrorHandler(Controller);
  else
    Report(Controller, 'Invalid state', NewState);
  end;
end;

procedure ProcessEnvironmentEvent(var Controller: TMhiController; Environment: LongWord);
begin
  case Environment of
    MhiEnvironmentSecondaryBootLoader: QueueTransition(Controller, MhiTransitionSecondaryBootLoader);
    MhiEnvironmentWlanFirmware, MhiEnvironmentMissionMode: QueueTransition(Controller, MhiTransitionMissionMode);
    MhiEnvironmentFlashProgrammer: QueueTransition(Controller, MhiTransitionFlashProgrammer);
    MhiEnvironmentRamDump:
      begin
        Notify(Controller, MhiCallbackRamDump);
        Controller.Environment := Environment;
      end;
  else
    Report(Controller, 'Unhandled EE event', Environment);
  end;
end;

{ mhi_process_ctrl_ev_ring and mhi_process_data_event_ring. }
function ProcessEventRing(var Controller: TMhiController; var Event: TMhiEvent): Integer;
var
  Context: PMhiContext;
  Address: QWord;
  DeviceOffset: LongWord;
  Element: TMhiRingElement;
  Channel: PMhiChannel;
  Count: Integer;
begin
  if MhiEventAccessInvalid(Controller.PmState) then
    Exit(MhiErrorInput);
  Context := @Controller.EventContexts[Event.Index];
  Address := Context^.ReadPointer;
  if not ValidRingPointer(Event.Ring, Address) then
  begin
    Report(Controller, 'Event ring rp points outside of the event ring', Event.Index);
    Exit(MhiErrorInput);
  end;
  DeviceOffset := LongWord(Address - Event.Ring.BusBase);
  Count := 0;
  while DeviceOffset <> Event.Ring.ReadOffset do
  begin
    Element := ElementAt(Event.Ring, Event.Ring.ReadOffset)^;
    case MhiEventType(Element) of
      MhiPacketBandwidthRequestEvent:
        if Event.DataType = MhiEventRingControl then
          Notify(Controller, MhiCallbackBandwidthRequest);
      MhiPacketStateChangeEvent:
        if Event.DataType = MhiEventRingControl then
          ProcessStateChange(Controller, MhiEventState(Element));
      MhiPacketCommandCompletionEvent:
        if Event.DataType = MhiEventRingControl then
          ProcessCommandCompletion(Controller, Element);
      MhiPacketExecutionEnvironmentEvent:
        if Event.DataType = MhiEventRingControl then
          ProcessEnvironmentEvent(Controller, MhiEventState(Element));
      MhiPacketTransferEvent:
        begin
          Channel := FindChannel(Controller, MhiEventChannel(Element));
          if Channel <> nil then
            ParseTransferEvent(Controller, Element, Channel^);
        end;
    else
      if Event.DataType = MhiEventRingControl then
        Report(Controller, 'Unhandled event type', MhiEventType(Element));
    end;
    RecycleEventElement(Event.Ring);
    Address := Context^.ReadPointer;
    if not ValidRingPointer(Event.Ring, Address) then
    begin
      Report(Controller, 'Event ring rp points outside of the event ring', Event.Index);
      Exit(MhiErrorInput);
    end;
    DeviceOffset := LongWord(Address - Event.Ring.BusBase);
    Inc(Count);
  end;
  if DoorbellAccessValid(Controller) and (Count > 0) then
    RingEventDoorbell(Controller, Event);
  Result := Count;
end;

{ mhi_intvec_threaded_handler. }
procedure ServiceInterruptVector(var Controller: TMhiController);
var
  State, Environment: LongWord;
begin
  if not RegisterAccessValid(Controller) then
    Exit;
  State := MhiGetMhiState(Controller);
  Environment := MhiGetExecutionEnvironment(Controller);
  if State <> MhiStateSystemError then
    Exit;
  if TrySetPmState(Controller, MhiPmSystemErrorDetect) <> MhiPmSystemErrorDetect then
    Exit;
  case Environment of
    MhiEnvironmentRamDump:
      if Controller.HaveRddmImage and (Controller.DeviceState >= MhiStateM0) and
        (Controller.DeviceState <= MhiStateM3Fast) then
      begin
        Notify(Controller, MhiCallbackRamDump);
        Controller.Environment := Environment;
      end;
    MhiEnvironmentPrimaryBootLoader, MhiEnvironmentEmergencyDownload, MhiEnvironmentPassThrough:
      begin
        Notify(Controller, MhiCallbackFatalError);
        Controller.Environment := Environment;
        SystemErrorHandler(Controller);
      end;
  else
    SystemErrorHandler(Controller);
  end;
end;

procedure MhiService(var Controller: TMhiController);
var
  Index: Integer;
begin
  if Controller.PmState = MhiPmDisable then
  begin
    RunTransitions(Controller);
    Exit;
  end;
  ServiceInterruptVector(Controller);
  if Controller.EventContexts <> nil then
    for Index := 0 to Controller.EventCount - 1 do
      if RegisterAccessValid(Controller) then
      begin
        { mhi_ctrl_ev_task: no events may mean a system error. }
        if (ProcessEventRing(Controller, Controller.Events[Index]) = 0) and
          (Controller.Events[Index].DataType = MhiEventRingControl) and
          (MhiGetMhiState(Controller) = MhiStateSystemError) then
          if TrySetPmState(Controller, MhiPmSystemErrorDetect) = MhiPmSystemErrorDetect then
            SystemErrorHandler(Controller);
      end;
  RunTransitions(Controller);
end;

{ Power. }

function MhiAsyncPowerUp(var Controller: TMhiController): Integer;
var
  Environment, State: LongWord;
begin
  Report(Controller, 'Requested to power ON', 0);
  Controller.PmState := MhiPmDisable;
  WriteRegister(Controller, Controller.Bhi + BhiInterruptVector, 0);
  Controller.PmState := MhiPmPowerOnReset;
  Controller.Environment := MhiEnvironmentMaximum;
  Environment := MhiGetExecutionEnvironment(Controller);
  if not MhiPowerUpCapable(Environment) then
  begin
    Report(Controller, 'not a valid EE for power on', Environment);
    Controller.PmState := MhiPmDisable;
    Exit(MhiErrorInput);
  end;
  State := MhiGetMhiState(Controller);
  if State = MhiStateSystemError then
  begin
    SetMhiState(Controller, MhiStateReset);
    Result := PollRegisterField(Controller, MhiControl, MhiControlResetMask, 0, 25, Controller.TimeoutMs);
    if Result <> 0 then
    begin
      Report(Controller, 'Failed to reset MHI due to syserr state', Result);
      Controller.PmState := MhiPmDisable;
      Exit;
    end;
    WriteRegister(Controller, Controller.Bhi + BhiInterruptVector, 0);
  end;
  if MhiInPrimaryBootLoader(Environment) then
    QueueTransition(Controller, MhiTransitionPrimaryBootLoader)
  else
    QueueTransition(Controller, MhiTransitionReady);
  Report(Controller, 'Power on setup success', 0);
  Result := 0;
end;

function MhiSyncPowerUp(var Controller: TMhiController): Integer;
var
  Timeout: LongWord;
begin
  Result := MhiAsyncPowerUp(Controller);
  if Result <> 0 then
    Exit;
  Timeout := Controller.ReadyTimeoutMs;
  if Timeout = 0 then
    Timeout := Controller.TimeoutMs;
  WaitFor(Controller, @MissionModeOrFatal, 0, Timeout);
  if MhiInMissionMode(Controller.Environment) then
    Result := 0
  else
  begin
    Result := MhiErrorTimedOut;
    MhiPowerDown(Controller, False);
  end;
end;

procedure MhiPowerDown(var Controller: TMhiController; Graceful: Boolean);
var
  Transition: LongWord;
begin
  if Controller.PmState = MhiPmDisable then
    Exit;
  if Graceful then
    Transition := MhiPmShutdownProcess
  else
    Transition := MhiPmLinkDownFatal;
  if TrySetPmState(Controller, Transition) <> Transition then
  begin
    Report(Controller, 'Failed to move to state', Transition);
    Controller.PmState := MhiPmLinkDownFatal;
  end;
  Controller.Environment := MhiEnvironmentDisableTransition;
  Controller.DeviceState := MhiStateReset;
  Controller.TransitionCount := 0;
  QueueTransition(Controller, MhiTransitionDisableDestroyDevice);
  { flush_work(&mhi_cntrl->st_worker) }
  RunTransitions(Controller);
end;

function MhiPmSuspend(var Controller: TMhiController): Integer;
begin
  { mhi_pm_suspend: M3 entered from M0 or M2, when nothing is pending. }
  if Controller.PmState = MhiPmDisable then
    Exit(MhiErrorInvalid);
  if MhiPmInErrorState(Controller.PmState) then
    Exit(MhiErrorInput);
  if (Controller.DeviceWake <> 0) or (Controller.PendingPackets <> 0) then
    Exit(-16);
  if TrySetPmState(Controller, MhiPmM3Enter) <> MhiPmM3Enter then
    Exit(MhiErrorInput);
  SetMhiState(Controller, MhiStateM3);
  if not WaitFor(Controller, @DeviceInM3OrError, 0, Controller.TimeoutMs) or (Controller.PmState <> MhiPmM3) then
  begin
    Report(Controller, 'Did not enter M3 state', Controller.DeviceState);
    Exit(MhiErrorInput);
  end;
  Result := 0;
end;

function MhiPmResumeForce(var Controller: TMhiController): Integer;
begin
  { __mhi_pm_resume with force: the device's state is not checked. }
  if Controller.PmState = MhiPmDisable then
    Exit(0);
  if MhiPmInErrorState(Controller.PmState) then
    Exit(MhiErrorInput);
  if TrySetPmState(Controller, MhiPmM3Exit) <> MhiPmM3Exit then
    Exit(MhiErrorInput);
  SetMhiState(Controller, MhiStateM0);
  if not WaitFor(Controller, @PmIsM0OrError, 0, Controller.TimeoutMs) or (Controller.PmState <> MhiPmM0) then
  begin
    Report(Controller, 'Did not enter M0 state', Controller.DeviceState);
    Exit(MhiErrorInput);
  end;
  Result := 0;
end;

function MhiDownloadRamDump(var Controller: TMhiController): Integer;
begin
  if not Controller.HaveRddmImage then
    Exit(MhiErrorInput);
  WaitFor(Controller, @BhieReceiveDone, 0, Controller.TimeoutMs);
  if ReadRegisterField(Controller, Controller.Bhie + BhieReceiveVectorStatus, BhieStatusMask) =
    BhieStatusTransferComplete then
    Result := 0
  else
    Result := MhiErrorInput;
end;

{ Channels. }

function SendCommand(var Controller: TMhiController; var Channel: TMhiChannel; Command: LongWord): Integer;
var
  Element: PMhiRingElement;
begin
  if MhiFreeElements(Controller.Command) = 0 then
    Exit(MhiErrorNoMemory);
  Element := ElementAt(Controller.Command, Controller.Command.WriteOffset);
  Element^.Pointer := 0;
  Element^.Dword0 := 0;
  Element^.Dword1 := MhiCommandDword1(Channel.Number, Command);
  AdvanceWrite(Controller.Command);
  if DoorbellAccessValid(Controller) then
    RingCommandDoorbell(Controller);
  Result := 0;
end;

{ mhi_update_channel_state. }
function UpdateChannelState(var Controller: TMhiController; var Channel: TMhiChannel; Command: LongWord): Integer;
begin
  case Command of
    MhiCommandResetChannel:
      begin
        if (Channel.State <> MhiChannelStopped) and (Channel.State <> MhiChannelEnabled) and
          (Channel.State <> MhiChannelSuspended) then
          Exit(MhiErrorInvalid);
        Channel.State := MhiChannelDisabled;
      end;
    MhiCommandStopChannel:
      if Channel.State <> MhiChannelEnabled then
        Exit(MhiErrorInvalid);
    MhiCommandStartChannel:
      if (Channel.State <> MhiChannelStopped) and (Channel.State <> MhiChannelDisabled) then
        Exit(MhiErrorInvalid);
  end;
  Result := DeviceGetSync(Controller);
  if Result <> 0 then
    Exit;
  Channel.Completed := False;
  Result := SendCommand(Controller, Channel, Command);
  if Result = 0 then
  begin
    if not WaitFor(Controller, @ChannelCompleted, PtrInt(@Channel), Controller.TimeoutMs) or
      (Channel.CompletionCode <> MhiCompletionSuccess) then
    begin
      Report(Controller, 'Failed to receive channel command completion', Channel.Number);
      Result := MhiErrorInput;
    end
    else if Command <> MhiCommandResetChannel then
    begin
      if Command = MhiCommandStartChannel then
        Channel.State := MhiChannelEnabled
      else
        Channel.State := MhiChannelStopped;
    end;
  end;
  WakePut(Controller, False);
end;

{ mhi_init_chan_ctxt. }
function InitializeChannelContext(var Controller: TMhiController; var Channel: TMhiChannel): Integer;
var
  Context: PMhiContext;
begin
  Channel.Ring.ElementSize := SizeOf(TMhiRingElement);
  Channel.Ring.Length := Channel.Ring.ElementSize * Channel.Ring.Elements;
  Context := @Controller.ChannelContexts[Channel.Number];
  Result := AllocateAlignedRing(Controller, Channel.Ring, Channel.Ring.Length);
  if Result <> 0 then
    Exit(MhiErrorNoMemory);
  Context^.Word0 := (Context^.Word0 and not ChannelContextStateMask) or MhiChannelEnabled;
  Context^.RingBase := Channel.Ring.BusBase;
  Context^.ReadPointer := Context^.RingBase;
  Context^.WritePointer := Context^.RingBase;
  Context^.RingLength := Channel.Ring.Length;
  Channel.Ring.ContextWritePointer := @Context^.WritePointer;
  Channel.Ring.ReadOffset := 0;
  Channel.Ring.WriteOffset := 0;
  Channel.BufferRead := 0;
  Channel.BufferWrite := 0;
  Channel.DoorbellMode := True;
  Result := 0;
end;

procedure FreeChannelPool(var Controller: TMhiController; var Channel: TMhiChannel);
var
  Index: LongWord;
begin
  if Channel.PoolCount > 0 then
    for Index := 0 to Channel.PoolCount - 1 do
      Controller.Platform.FreeDma(Controller.Platform.Context, Channel.Pool[Index].Data, Channel.Pool[Index].Length,
        Channel.Pool[Index].Bus);
  Channel.PoolCount := 0;
end;

{ mhi_deinit_chan_ctxt. }
procedure DeinitializeChannelContext(var Controller: TMhiController; var Channel: TMhiChannel);
var
  Context: PMhiContext;
begin
  Context := @Controller.ChannelContexts[Channel.Number];
  if Context^.RingBase = 0 then
    Exit;
  FreeRing(Controller, Channel.Ring);
  FreeChannelPool(Controller, Channel);
  Context^.RingBase := 0;
  Context^.RingLength := 0;
  Context^.ReadPointer := 0;
  Context^.WritePointer := 0;
  Context^.Word0 := (Context^.Word0 and not ChannelContextStateMask) or MhiChannelDisabled;
end;

function PrepareChannel(var Controller: TMhiController; var Channel: TMhiChannel): Integer;
begin
  if ((LongWord(1) shl Controller.Environment) and Channel.ExecutionMask) = 0 then
  begin
    Report(Controller, 'Current EE is not in the channel''s EE mask', Controller.Environment);
    Exit(MhiErrorNotConnected);
  end;
  Result := InitializeChannelContext(Controller, Channel);
  if Result <> 0 then
    Exit;
  Result := UpdateChannelState(Controller, Channel, MhiCommandStartChannel);
  if Result <> 0 then
    DeinitializeChannelContext(Controller, Channel);
end;

procedure UnprepareChannel(var Controller: TMhiController; var Channel: TMhiChannel);
begin
  if (Controller.Environment < 32) and (((LongWord(1) shl Controller.Environment) and Channel.ExecutionMask) <> 0) then
    if UpdateChannelState(Controller, Channel, MhiCommandResetChannel) <> 0 then
      Report(Controller, 'Failed to reset channel, still resetting', Channel.Number);
  Channel.State := MhiChannelDisabled;
  DeinitializeChannelContext(Controller, Channel);
end;

{ mhi_gen_tre plus mhi_queue's doorbell. }
function GenerateElement(var Controller: TMhiController; var Channel: TMhiChannel; Data: PByte; Bus: QWord;
  Length: LongWord): Integer;
var
  Element: PMhiRingElement;
begin
  if MhiPmInErrorState(Controller.PmState) then
    Exit(MhiErrorInput);
  if RingFull(Channel.Ring) then
    Exit(MhiErrorTryAgain);
  if Channel.State <> MhiChannelEnabled then
    Exit(MhiErrorNoDevice);
  Channel.Buffers[Channel.BufferWrite].Data := Data;
  Channel.Buffers[Channel.BufferWrite].Bus := Bus;
  Channel.Buffers[Channel.BufferWrite].Length := Length;
  Element := ElementAt(Channel.Ring, Channel.Ring.WriteOffset);
  Element^.Pointer := Bus;
  Element^.Dword0 := MhiTransferDword0(Length);
  { MHI_EOT; the block event interrupt when the channel moderates
    (ath11k's do not). }
  Element^.Dword1 := MhiTransferDword1(False, True, False, False);
  AdvanceWrite(Channel.Ring);
  Inc(Channel.BufferWrite);
  if Channel.BufferWrite >= Channel.Ring.Elements then
    Channel.BufferWrite := 0;
  if Channel.Direction = MhiChannelOutbound then
    Inc(Controller.PendingPackets);
  if DoorbellAccessValid(Controller) then
    RingChannelDoorbell(Controller, Channel);
  Result := 0;
end;

procedure QueueInboundBuffer(var Controller: TMhiController; var Channel: TMhiChannel; Data: PByte; Bus: QWord;
  Length: LongWord);
var
  Status: Integer;
begin
  Status := GenerateElement(Controller, Channel, Data, Bus, Length);
  if Status <> 0 then
    Report(Controller, 'Failed to recycle the buffer', Status);
end;

function MhiPrepareForTransfer(var Controller: TMhiController; Outbound, Inbound: LongWord): Integer;
var
  Up, Down: PMhiChannel;
  Free: Integer;
  Buffer: ^TMhiBuffer;
begin
  Up := FindChannel(Controller, Outbound);
  Down := FindChannel(Controller, Inbound);
  if (Up = nil) or (Down = nil) then
    Exit(MhiErrorNoDevice);
  Result := PrepareChannel(Controller, Up^);
  if Result <> 0 then
    Exit;
  Result := PrepareChannel(Controller, Down^);
  if Result <> 0 then
  begin
    UnprepareChannel(Controller, Up^);
    Exit;
  end;
  { qcom_mhi_qrtr_queue_dl_buffers: mhi_get_free_desc_count buffers. }
  Free := MhiFreeElements(Down^.Ring);
  while Free > 0 do
  begin
    Dec(Free);
    Buffer := @Down^.Pool[Down^.PoolCount];
    Buffer^.Length := Controller.BufferLength;
    Buffer^.Data := Controller.Platform.AllocateDma(Controller.Platform.Context, Buffer^.Length, Buffer^.Bus);
    if Buffer^.Data = nil then
      Exit(MhiErrorNoMemory);
    Inc(Down^.PoolCount);
    Result := GenerateElement(Controller, Down^, Buffer^.Data, Buffer^.Bus, Buffer^.Length);
    if Result <> 0 then
    begin
      Report(Controller, 'Failed to queue buffer', Result);
      Exit;
    end;
  end;
  Result := 0;
end;

procedure MhiUnprepareFromTransfer(var Controller: TMhiController; Outbound, Inbound: LongWord);
var
  Channel: PMhiChannel;
begin
  Channel := FindChannel(Controller, Outbound);
  if (Channel <> nil) and (Channel^.Ring.Base <> nil) then
    UnprepareChannel(Controller, Channel^);
  Channel := FindChannel(Controller, Inbound);
  if (Channel <> nil) and (Channel^.Ring.Base <> nil) then
    UnprepareChannel(Controller, Channel^);
end;

function MhiQueueTransfer(var Controller: TMhiController; Channel: LongWord; Data: Pointer;
  Length: LongWord): Integer;
var
  Target: PMhiChannel;
  Slot: LongWord;
  Buffer: ^TMhiBuffer;
begin
  Target := FindChannel(Controller, Channel);
  if (Target = nil) or (Target^.Direction <> MhiChannelOutbound) then
    Exit(MhiErrorNoDevice);
  if Length > Controller.BufferLength then
    Exit(MhiErrorInvalid);
  if RingFull(Target^.Ring) then
    Exit(MhiErrorTryAgain);
  { The outbound pool has a buffer per ring element: the element's slot
    picks it. }
  Slot := Target^.BufferWrite;
  while Target^.PoolCount <= Slot do
  begin
    Buffer := @Target^.Pool[Target^.PoolCount];
    Buffer^.Length := Controller.BufferLength;
    Buffer^.Data := Controller.Platform.AllocateDma(Controller.Platform.Context, Buffer^.Length, Buffer^.Bus);
    if Buffer^.Data = nil then
      Exit(MhiErrorNoMemory);
    Inc(Target^.PoolCount);
  end;
  Buffer := @Target^.Pool[Slot];
  CopyMemory(Buffer^.Data, Data, Length);
  Result := GenerateElement(Controller, Target^, Buffer^.Data, Buffer^.Bus, Length);
end;

end.
