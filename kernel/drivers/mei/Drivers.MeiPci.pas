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
  The Intel ME interface on PCI (Linux 7.3.7's pci-me.c): the quirk
  probe, BAR 0 mapped, bus mastering, MSI (else the line, else
  polling every 100-500 ms as mei_me_polling_thread), then the link
  started (mei_start) and the bus rescanned (the MKHI version query).

  Interrupts follow the deferred-work pattern: the handler reads
  H_CSR, turns the device's interrupts off if it raised one and queues
  a deferred call, which wakes the interrupt worker; that thread runs
  mei_me_irq_thread_handler under the device lock and the stall timer.
  A second worker runs reset_work and bus_rescan_work, which wait for
  the first. Suspend stops the link (mei_stop) and frees the
  interrupt, resume connects it again and restarts the link; stopping
  the driver stops the link and both threads. /dev/meiN
  (Drivers.MeiCharDevice) is made once the link is up (mei_register)
  and taken away after the stop (mei_deregister).

  Left out: runtime power gating (D0i3 entry when idle), the DMA
  ring, client drivers on the bus.
}
unit Drivers.MeiPci;

{$mode objfpc}

interface

procedure RegisterMeiPciDriver;

implementation

uses
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.TrapFrame,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.DeferredCalls,
  Processes.Thread,
  Io.Pci,
  Io.PciBus,
  Io.PciLineInterrupts,
  Io.PciMessageInterrupts,
  Io.PowerManagement,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Drivers.MeiTypes,
  Drivers.MeiPciIds,
  Drivers.MeiHardware,
  Drivers.MeiInterrupt,
  Drivers.MeiInit,
  Drivers.MeiMkhi,
  Drivers.MeiCharDevice,
  Debug.Output;

const
  WorkResetBit = 1;
  WorkRescanBit = 2;
  PollActiveMilliseconds = 100;
  PollIdleMilliseconds = 500;
  WakeSliceMilliseconds = 10;
  WorkerStackBytes = 64 * 1024;

type
  TMeiInterruptKind = (MeiInterruptPolling, MeiInterruptMessage, MeiInterruptLine);

  PMeiCard = ^TMeiCard;
  TMeiCard = record
    Mei: TMeiDevice;
    Pci: PPciDevice;
    Node: PDeviceNode;
    Registers: Pointer;
    RegisterBytes: QWord;
    Interrupts: TMeiInterruptKind;
    DeviceLock: TMutex;
    Change: TEvent;
    InterruptWake: TEvent;
    InterruptPending: PtrUInt;
    InterruptCall: TDeferredCall;
    PollMilliseconds: LongWord;
    TimerDue: QWord;
    WorkWake: TEvent;
    WorkPending: PtrUInt;
    WorkIdle: TEvent;
    Stopping: Boolean;
    InterruptWorkerEnded: TEvent;
    WorkWorkerEnded: TEvent;
    Workers: Integer;
    BusClient: TMeiHostClient;
    CharDevice: PMeiCharDevice;
  end;

{ --- The device's environment ---------------------------------------------- }

function ReadMeiRegister(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(PByte(PMeiCard(Context)^.Registers) + Offset)^;
end;

procedure WriteMeiRegister(Context: Pointer; Offset, Value: LongWord);
begin
  PLongWord(PByte(PMeiCard(Context)^.Registers) + Offset)^ := Value;
end;

function ReadMeiConfig(Context: Pointer; Offset: LongWord; out Value: LongWord): LongInt;
begin
  Value := PciRead32(PMeiCard(Context)^.Pci, Offset);
  Result := 0;
end;

function CardOf(Device: PMeiDevice): PMeiCard; inline;
begin
  Result := PMeiCard(Device^.Context);
end;

procedure LockDevice(Device: PMeiDevice);
begin
  AcquireMutex(CardOf(Device)^.DeviceLock);
end;

procedure UnlockDevice(Device: PMeiDevice);
begin
  ReleaseMutex(CardOf(Device)^.DeviceLock);
end;

function WaitForDeviceChange(Device: PMeiDevice; Milliseconds: LongWord): Boolean;
begin
  { Wake pulses the event; a pulse missed between the unlock and the
    wait costs one slice. }
  if Milliseconds > WakeSliceMilliseconds then
    Milliseconds := WakeSliceMilliseconds;
  Result := WaitForEventWithOptions(CardOf(Device)^.Change, Milliseconds, False) = WaitSignaled;
end;

procedure WakeDeviceWaiters(Device: PMeiDevice);
begin
  SignalEvent(CardOf(Device)^.Change);
  ResetEvent(CardOf(Device)^.Change);
end;

procedure ScheduleDeviceWork(Device: PMeiDevice; Work: TMeiWork);
var
  Card: PMeiCard;
begin
  Card := CardOf(Device);
  if Work = MeiWorkReset then
    AtomicOr(Card^.WorkPending, WorkResetBit)
  else
    AtomicOr(Card^.WorkPending, WorkRescanBit);
  SignalEvent(Card^.WorkWake);
end;

procedure ScheduleStallTimer(Device: PMeiDevice);
var
  Card: PMeiCard;
begin
  { schedule_delayed_work: a timer already set stays as it is. }
  Card := CardOf(Device);
  if Card^.TimerDue = 0 then
    Card^.TimerDue := ClockNanoseconds div 1000000 + MeiStallTimerMilliseconds;
  SignalEvent(Card^.InterruptWake);
end;

procedure SynchronizeDeviceInterrupt(Device: PMeiDevice);
begin
  { The thread handler runs under the device lock. }
  LockDevice(Device);
  UnlockDevice(Device);
end;

procedure CancelDeviceWork(Device: PMeiDevice);
var
  Card: PMeiCard;
begin
  Card := CardOf(Device);
  AtomicExchange(Card^.WorkPending, 0);
  if Card^.Workers > 0 then
    WaitForEvent(Card^.WorkIdle);
  Card^.TimerDue := 0;
end;

procedure RemoveDeviceBusDevices(Device: PMeiDevice);
begin
  { No client drivers bind on the bus. }
end;

function AllocateDeviceMemory(Device: PMeiDevice; Bytes: LongWord): Pointer;
begin
  Result := AllocateZeroedKernelMemory(Bytes);
end;

procedure ReleaseDeviceMemory(Device: PMeiDevice; Memory: Pointer);
begin
  FreeKernelMemory(Memory);
end;

function DeviceClock(Device: PMeiDevice): QWord;
begin
  Result := ClockNanoseconds div 1000000;
end;

procedure LogDevice(Device: PMeiDevice; Text: PChar; Kind: TMeiLogKind; Number: Int64);
var
  Pci: PPciDevice;
begin
  Pci := CardOf(Device)^.Pci;
  DebugBeginMessage;
  DebugWriteTag('mei_me');
  DebugWriteHex(Pci^.Segment, 4);
  DebugWrite(':');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
  case Kind of
    MeiLogDecimal: DebugWriteSignedDecimal(Number);
    MeiLogHex: DebugWriteHex(QWord(Number), 8);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Interrupts and the workers ------------------------------------------------ }

procedure HandleMeiInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Card: PMeiCard;
begin
  Card := PMeiCard(Context);
  if not MeiQuickInterrupt(@Card^.Mei) then
    Exit;
  AtomicExchange(Card^.InterruptPending, 1);
  QueueDeferredCall(Card^.InterruptCall);
end;

procedure WakeInterruptWorker(Context: Pointer);
begin
  SignalEvent(PMeiCard(Context)^.InterruptWake);
end;

function InterruptWorkerWait(Card: PMeiCard): QWord;
var
  Now: QWord;
begin
  if Card^.Interrupts = MeiInterruptPolling then
    Result := Card^.PollMilliseconds
  else
    Result := InfiniteTimeout;
  if Card^.TimerDue <> 0 then
  begin
    Now := ClockNanoseconds div 1000000;
    if Card^.TimerDue <= Now then
      Result := 0
    else if Card^.TimerDue - Now < Result then
      Result := Card^.TimerDue - Now;
  end;
end;

procedure RunInterruptWorker(Context: Pointer);
var
  Card: PMeiCard;
  Now: QWord;
begin
  Card := PMeiCard(Context);
  repeat
    WaitForEventWithOptions(Card^.InterruptWake, InterruptWorkerWait(Card), False);
    if Card^.Stopping then
      Break;
    AcquireMutex(Card^.DeviceLock);
    if AtomicExchange(Card^.InterruptPending, 0) <> 0 then
      MeiThreadHandler(@Card^.Mei)
    else if Card^.Interrupts = MeiInterruptPolling then
    begin
      if MeiInterruptSource(MeiHostStatusRead(@Card^.Mei)) <> 0 then
      begin
        Card^.PollMilliseconds := PollActiveMilliseconds;
        MeiThreadHandler(@Card^.Mei);
      end
      else if Card^.PollMilliseconds + PollActiveMilliseconds <= PollIdleMilliseconds then
        Inc(Card^.PollMilliseconds, PollActiveMilliseconds);
    end;
    Now := ClockNanoseconds div 1000000;
    if (Card^.TimerDue <> 0) and (Now >= Card^.TimerDue) then
    begin
      Card^.TimerDue := 0;
      if MeiTimer(@Card^.Mei) then
        Card^.TimerDue := Now + MeiStallTimerMilliseconds;
    end;
    ReleaseMutex(Card^.DeviceLock);
  until False;
  SignalEvent(Card^.InterruptWorkerEnded);
end;

procedure RunWorkWorker(Context: Pointer);
var
  Card: PMeiCard;
  Pending: PtrUInt;
begin
  Card := PMeiCard(Context);
  repeat
    WaitForEvent(Card^.WorkWake);
    if Card^.Stopping then
      Break;
    ResetEvent(Card^.WorkIdle);
    Pending := AtomicExchange(Card^.WorkPending, 0);
    if (Pending and WorkResetBit) <> 0 then
      if MeiResetWork(@Card^.Mei) then
        ScheduleDeviceWork(@Card^.Mei, MeiWorkReset);
    if (Pending and WorkRescanBit) <> 0 then
      MeiRescanBus(@Card^.Mei, @Card^.BusClient);
    SignalEvent(Card^.WorkIdle);
  until False;
  SignalEvent(Card^.WorkWorkerEnded);
end;

procedure ConnectInterrupt(Card: PMeiCard);
begin
  if ConnectPciMessageInterrupt(Card^.Pci, @HandleMeiInterrupt, Card) then
    Card^.Interrupts := MeiInterruptMessage
  else if ConnectPciLineInterrupt(Card^.Pci, @HandleMeiInterrupt, Card) then
    Card^.Interrupts := MeiInterruptLine
  else
    Card^.Interrupts := MeiInterruptPolling;
  Card^.Mei.UsesPolling := Card^.Interrupts = MeiInterruptPolling;
  Card^.PollMilliseconds := PollActiveMilliseconds;
end;

procedure DisconnectInterrupt(Card: PMeiCard);
begin
  if Card^.Interrupts <> MeiInterruptPolling then
    DisconnectPciInterrupt(Card^.Pci, @HandleMeiInterrupt, Card);
  Card^.Interrupts := MeiInterruptPolling;
  CancelDeferredCall(Card^.InterruptCall);
  AtomicExchange(Card^.InterruptPending, 0);
end;

{ --- Power ------------------------------------------------------------------------ }

procedure SuspendMei(Context: Pointer);
var
  Card: PMeiCard;
begin
  { mei_me_pci_suspend. }
  Card := PMeiCard(Context);
  MeiStop(@Card^.Mei);
  MeiDisableInterrupts(@Card^.Mei);
  DisconnectInterrupt(Card);
end;

procedure ResumeMei(Context: Pointer);
var
  Card: PMeiCard;
  Retry: Boolean;
begin
  { mei_me_pci_resume. }
  Card := PMeiCard(Context);
  ConnectInterrupt(Card);
  if MeiRestart(@Card^.Mei, Retry) <> 0 then
  begin
    DisconnectInterrupt(Card);
    Exit;
  end;
  if Retry then
    ScheduleDeviceWork(@Card^.Mei, MeiWorkReset);
  { The timer stopped in suspend starts again in a second. }
  Card^.TimerDue := ClockNanoseconds div 1000000 + 1000;
  SignalEvent(Card^.InterruptWake);
end;

{ --- Binding ---------------------------------------------------------------------- }

procedure Report(Pci: PPciDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('mei_me');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ The quirk probes read function 0 of the same slot. }
function QuirkRejects(Pci: PPciDevice; Quirk: TMeiQuirk): Boolean;
var
  Function0: PPciDevice;
  Value, Sku: LongWord;
begin
  if Quirk = MeiQuirkNone then
    Exit(False);
  Function0 := FindPciFunction(Pci^.Segment, Pci^.Bus, Pci^.Device, 0);
  if Function0 = nil then
    Function0 := Pci;
  case Quirk of
    MeiQuirkNodeManager:
      begin
        { Bit 9 (NM) up and bit 10 (DM) down. }
        Value := PciRead32(Function0, MeiFirmwareStatus2);
        Result := (Value and $600) = $200;
      end;
    MeiQuirkSps4:
      begin
        Value := PciRead32(Function0, MeiFirmwareStatus1);
        Result := (Value and MeiStatus1OperationModeMask) = MeiStatus1OperationModeSps;
      end;
  else
    Value := PciRead32(Function0, MeiFirmwareStatus3);
    Sku := Value and MeiStatus3SkuMask;
    Result := (Sku = MeiStatus3SkuIgnition) or (Sku = MeiStatus3SkuSps);
  end;
end;

procedure StopWorkers(Card: PMeiCard);
begin
  Card^.Stopping := True;
  SignalEvent(Card^.InterruptWake);
  SignalEvent(Card^.WorkWake);
  if Card^.Workers >= 1 then
    WaitForEvent(Card^.InterruptWorkerEnded);
  if Card^.Workers >= 2 then
    WaitForEvent(Card^.WorkWorkerEnded);
  Card^.Workers := 0;
end;

procedure FreeCard(Card: PMeiCard);
begin
  if Card^.Registers <> nil then
    UnmapDeviceMemory(Card^.Registers, Card^.RegisterBytes);
  FreeKernelMemory(Card);
end;

procedure SetUpDevice(Card: PMeiCard; Config: TMeiConfig);
var
  Index: Integer;
begin
  with Card^.Mei do
  begin
    Context := Card;
    ReadRegister := @ReadMeiRegister;
    WriteRegister := @WriteMeiRegister;
    ReadConfig := @ReadMeiConfig;
    Lock := @LockDevice;
    Unlock := @UnlockDevice;
    WaitForChange := @WaitForDeviceChange;
    Wake := @WakeDeviceWaiters;
    ScheduleWork := @ScheduleDeviceWork;
    ScheduleTimer := @ScheduleStallTimer;
    SynchronizeInterrupt := @SynchronizeDeviceInterrupt;
    CancelWork := @CancelDeviceWork;
    RemoveBusDevices := @RemoveDeviceBusDevices;
    Clock := @DeviceClock;
    Log := @LogDevice;
    Allocate := @AllocateDeviceMemory;
    Release := @ReleaseDeviceMemory;
    StatusRegisterCount := MeiConfigFacts[Config].StatusCount;
    FirmwareVersionSupported := MeiConfigFacts[Config].FirmwareVersion;
    TraceSupported := MeiConfigFacts[Config].Trace;
  end;
  for Index := 0 to Card^.Mei.StatusRegisterCount - 1 do
    Card^.Mei.StatusRegisters[Index] := MeiStatusRegisterOffset(Index);
  MeiInitializeDevice(@Card^.Mei);
  InitializeMutex(Card^.DeviceLock);
  InitializeEvent(Card^.Change, EventKindNotification, False);
  InitializeEvent(Card^.InterruptWake, EventKindSynchronization, False);
  InitializeEvent(Card^.WorkWake, EventKindSynchronization, False);
  InitializeEvent(Card^.WorkIdle, EventKindNotification, True);
  InitializeEvent(Card^.InterruptWorkerEnded, EventKindNotification, False);
  InitializeEvent(Card^.WorkWorkerEnded, EventKindNotification, False);
  InitializeDeferredCall(Card^.InterruptCall, @WakeInterruptWorker, Card);
end;

procedure PublishProperties(Card: PMeiCard);
var
  Text: array[0..63] of Char;
  Position: Integer;
begin
  SetNodeIntegerProperty(Card^.Node, 'mei.hbm-major', Card^.Mei.VersionMajor);
  SetNodeIntegerProperty(Card^.Node, 'mei.hbm-minor', Card^.Mei.VersionMinor);
  SetNodeIntegerProperty(Card^.Node, 'mei.d0i3', Ord(Card^.Mei.D0i3Supported));
  SetNodeIntegerProperty(Card^.Node, 'mei.host-buffer-depth', Card^.Mei.HostBufferDepth);
  Position := 0;
  case Card^.Interrupts of
    MeiInterruptMessage: MeiAppendText(Text, Position, 'msi');
    MeiInterruptLine: MeiAppendText(Text, Position, 'line');
  else
    MeiAppendText(Text, Position, 'polling');
  end;
  SetNodeTextProperty(Card^.Node, 'mei.interrupts', @Text[0]);
end;

procedure SayStarted(Card: PMeiCard);
var
  Text: array[0..95] of Char;
  Position: Integer;
begin
  Position := 0;
  MeiAppendText(Text, Position, 'link up: HBM ');
  MeiAppendDecimal(Text, Position, Card^.Mei.VersionMajor);
  MeiAppendText(Text, Position, '.');
  MeiAppendDecimal(Text, Position, Card^.Mei.VersionMinor);
  MeiAppendText(Text, Position, ', host buffer ');
  MeiAppendDecimal(Text, Position, Card^.Mei.HostBufferDepth);
  MeiAppendText(Text, Position, ' slots, ');
  if Card^.Mei.D0i3Supported then
    MeiAppendText(Text, Position, 'D0i3, ');
  case Card^.Interrupts of
    MeiInterruptMessage: MeiAppendText(Text, Position, 'MSI');
    MeiInterruptLine: MeiAppendText(Text, Position, 'line interrupt');
  else
    MeiAppendText(Text, Position, 'polling');
  end;
  LogDevice(@Card^.Mei, @Text[0], MeiLogText, 0);
end;

function StartCard(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Card: PMeiCard;
  Config: TMeiConfig;
  Bar: TPciBar;
begin
  Result := False;
  if not FindMeiConfig(Pci^.DeviceId, Config) then
    Exit;
  if QuirkRejects(Pci, MeiConfigFacts[Config].Quirk) then
  begin
    Report(Pci, 'Device doesn''t have valid ME Interface');
    Exit;
  end;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort or (Bar.SizeInBytes = 0) then
  begin
    Report(Pci, 'failed to get pci regions.');
    Exit;
  end;
  Card := AllocateZeroedKernelMemory(SizeOf(TMeiCard));
  if Card = nil then
    Exit;
  Card^.Pci := Pci;
  Card^.Node := Node;
  PciEnableDevice(Pci, True);
  Card^.RegisterBytes := Bar.SizeInBytes;
  Card^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Card^.Registers = nil then
  begin
    Report(Pci, 'failed to get pci regions.');
    FreeCard(Card);
    Exit;
  end;
  SetUpDevice(Card, Config);
  ConnectInterrupt(Card);
  if CreateSystemThread(@RunInterruptWorker, Card, DefaultThreadPriority + 2, 'mei-interrupt', False,
    WorkerStackBytes) = nil then
  begin
    DisconnectInterrupt(Card);
    FreeCard(Card);
    Exit;
  end;
  Card^.Workers := 1;
  if CreateSystemThread(@RunWorkWorker, Card, DefaultThreadPriority, 'mei-work', False, WorkerStackBytes) = nil then
  begin
    StopWorkers(Card);
    DisconnectInterrupt(Card);
    FreeCard(Card);
    Exit;
  end;
  Card^.Workers := 2;
  if MeiStart(@Card^.Mei) <> 0 then
  begin
    Report(Pci, 'init hw failure.');
    CancelDeviceWork(@Card^.Mei);
    MeiDisableInterrupts(@Card^.Mei);
    DisconnectInterrupt(Card);
    StopWorkers(Card);
    Report(Pci, 'initialization failed.');
    FreeCard(Card);
    Exit;
  end;
  Node^.DriverContext := Card;
  Card^.CharDevice := MeiCreateCharDevice(@Card^.Mei);
  PublishProperties(Card);
  SayStarted(Card);
  RegisterPowerHandler('mei_me', PowerStageDevices, @SuspendMei, @ResumeMei, Card);
  Result := True;
end;

function StopMeiDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Card: PMeiCard;
begin
  { mei_me_remove and mei_me_shutdown. }
  Card := PMeiCard(Node^.DriverContext);
  UnregisterPowerHandlersWith(Card);
  MeiStop(@Card^.Mei);
  MeiDisableInterrupts(@Card^.Mei);
  DisconnectInterrupt(Card);
  StopWorkers(Card);
  MeiRemoveCharDevice(Card^.CharDevice);
  Card^.CharDevice := nil;
  Result := True;
end;

procedure RemoveMeiDevice(Node: PDeviceNode);
begin
  FreeCard(PMeiCard(Node^.DriverContext));
  Node^.DriverContext := nil;
end;

function StartMeiDevice(Node: PDeviceNode): TDeviceStartStatus;
begin
  if StartCard(Node, PciOfNode(Node)) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

var
  MeiMatches: array[0..MeiPciIdCount] of TDeviceMatch;
  MeiDescription: TDriverDescription;

procedure RegisterMeiPciDriver;
var
  Index: Integer;
begin
  for Index := 0 to MeiPciIdCount - 1 do
    MeiMatches[Index] := PciDeviceMatch($8086, MeiPciIds[Index].DeviceId, nil);
  MeiMatches[MeiPciIdCount] := EndOfMatches;
  RegisterPciDriver(MeiDescription, 'mei_me', @MeiMatches[0], DeviceServiceIoSystem, @StartMeiDevice);
  MeiDescription.StopDevice := @StopMeiDevice;
  MeiDescription.RemoveDevice := @RemoveMeiDevice;
end;

end.
