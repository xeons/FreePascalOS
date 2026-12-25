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
  Runtime power (migration phase 4a;
  docs/architecture/driver-framework-runtime-power.md): devices go to a
  low power state while the system runs and nothing uses them, as with
  Linux's runtime PM (drivers/base/power/runtime.c), whose rules the
  state machine in Io.RuntimePowerEngine keeps: use counts, idle
  delays, a parent kept up while a child is, suppliers held through
  the node's links.

  This unit is the kernel's side of it:
  - every node's record (TDeviceNode.Power) is changed here alone,
    under one spin lock;
  - one thread ("RuntimePower", a stack deep enough for AML: a PCI
    device's ACPI companion runs _PS0, _PS3 and power resources) runs
    every request, timer and driver routine, at passive level; holds
    and releases from other threads only ask it, and a thread that
    holds synchronously (HoldDevicePower) waits for its answer;
  - buses register what they do around a driver's routines
    (RegisterRuntimePowerBus: PCI's D-states, Io.PciPower);
  - the device manager calls in around a driver's start and removal
    (Linux's driver core and local_pci_probe), the node's settings put
    back after the removal and the driver's holds checked (one left is
    a leak, said and given back);
  - system sleep (Io.DeviceSleep) leaves a device suspended at runtime
    down when every child with a driver stays down too, its sleep
    routines skipped (Linux's direct_complete); every other device that
    takes part is resumed and held from the start to the end, since its
    driver's sleep routines expect it up;
  - a device that fails to resume is logged and its driver restarted
    (Io.DeviceStopping's restart), in a thread of its own;
  - Device Manager's view: DescribeRuntimePower's line, which
    Io.DeviceQueries adds to the node's properties.

  Options: power.runtime=off keeps every device up (no record is ever
  enabled); power.runtime.on=DRIVER[,DRIVER] keeps those drivers'
  devices up (Linux's power/control "on"), power.runtime.auto=... lets
  them suspend ("auto") whatever their driver chose.

  Holds may be asked up to dispatch level (the asynchronous ones), never
  in an interrupt handler (wake interrupts and PME go through deferred
  calls or this thread's polls).
}
unit Io.RuntimePower;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.RuntimePowerEngine;

const
  { TDeviceNode.PowerFlags. }
  { In the list the thread's timers and sleep holds go through. }
  PowerFlagListed = $1;
  { The driver said it takes part (DeviceSupportsRuntimePower). }
  PowerFlagDriverTakesPart = $2;
  { The bus's hold for its driver (Linux's local_pci_probe), until the
    driver takes part. }
  PowerFlagBindHold = $4;
  { Held up for system sleep. }
  PowerFlagSleepHold = $8;
  { Its driver is being restarted after a failed resume. }
  PowerFlagRecovering = $10;
  { Held for the driver's stop and removal. }
  PowerFlagStopHold = $20;
  { Suspended at runtime when system sleep began, and left so: its
    sleep routines are skipped (Linux's direct_complete). }
  PowerFlagStaysDown = $40;
  { Its class holds are taken on the record (a driver is started). }
  PowerFlagClassHoldsApplied = $80;

  { How long HoldDevicePower waits for the thread (a GPU's resume from
    D3cold takes seconds; Linux waits without limit). }
  RuntimePowerHoldTimeoutMilliseconds = 30000;

type
  { A bus's side (Linux's bus or PM domain's runtime routines, which
    call the driver's): each optional. }
  TRuntimePowerBusOperations = record
    Bus: LongWord;
    { The node before its driver starts (PCI: D0, the bind hold); after
      a failed start or the driver's removal. }
    BeforeStart: TNodeRoutine;
    AfterRemove: TNodeRoutine;
    { The runtime routines; the bus calls the driver's own
      (CallDriverRuntimeSuspend and so on). }
    Suspend: TRuntimePowerRoutine;
    Resume: TRuntimePowerRoutine;
    Idle: TRuntimeIdleRoutine;
    { The device's state in words ("D3hot"), for Device Manager. }
    DescribeState: function(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt): Boolean;
    { Its devices are never left suspended across system sleep (USB:
      usb_dev_prepare answers 0, so Linux's direct_complete never
      applies); they are resumed and held as any other. }
    NoDirectComplete: Boolean;
  end;

  { Run in the thread every Interval milliseconds (PCI's PME poll). }
  TRuntimePowerPoll = procedure;

procedure InitializeRuntimePower;
procedure RegisterRuntimePowerBus(constref Operations: TRuntimePowerBusOperations);
procedure RegisterRuntimePowerPoll(Poll: TRuntimePowerPoll; IntervalMilliseconds: QWord);

{ --- For drivers (the KPI) ------------------------------------------------------ }

{ The driver takes part in runtime power (call from its start): the
  bus's hold goes (Linux's pm_runtime_put_noidle after local_pci_probe's
  get), a device whose bus left runtime power off (platform, ACPI) is
  set active and enabled (pm_runtime_set_active, pm_runtime_enable).
  Its RuntimeSuspend, RuntimeResume and RuntimeIdle run from then on,
  once nothing holds it, it is allowed and its delay passed. }
procedure DeviceSupportsRuntimePower(Node: PDeviceNode);
{ pm_runtime_get_sync: held, and up when it answers True; the hold is
  taken whatever the answer (pair it with a release). Passive level. }
function HoldDevicePower(Node: PDeviceNode): Boolean;
{ A bus's hold for the driver about to start (local_pci_probe's
  pm_runtime_get_sync), let go of when the driver takes part. }
procedure HoldDevicePowerForDriver(Node: PDeviceNode);
{ The thread runs its polls now (a wake notification noted). Up to
  dispatch level. }
procedure PollRuntimePowerSoon;
{ pm_runtime_get: held, the resume asked of the thread. Up to dispatch
  level. }
procedure HoldDevicePowerAsync(Node: PDeviceNode);
{ pm_runtime_get_noresume. }
procedure HoldDevicePowerNoResume(Node: PDeviceNode);
{ pm_runtime_get_if_active: held only if it is up now (True); a device
  whose runtime power is off counts as up and is held. }
function HoldDevicePowerIfActive(Node: PDeviceNode): Boolean;
{ pm_runtime_put_autosuspend: busy now, the hold given back, a
  suspend once the idle delay passes. Up to dispatch level. }
procedure ReleaseDevicePower(Node: PDeviceNode);
{ pm_runtime_put: the hold given back, the idle routine asked. }
procedure ReleaseDevicePowerIdle(Node: PDeviceNode);
{ pm_runtime_put_noidle. }
procedure ReleaseDevicePowerNoIdle(Node: PDeviceNode);
{ pm_runtime_mark_last_busy. }
procedure MarkDevicePowerBusy(Node: PDeviceNode);
{ pm_runtime_set_autosuspend_delay with pm_runtime_use_autosuspend
  (negative: never suspended). }
procedure SetDevicePowerDelay(Node: PDeviceNode; Milliseconds: LongInt);
{ pm_runtime_allow, pm_runtime_forbid (the policy: Linux's power/control
  "auto" and "on"). }
procedure AllowDevicePowerDown(Node: PDeviceNode);
procedure ForbidDevicePowerDown(Node: PDeviceNode);
{ pm_suspend_ignore_children. }
procedure SetDevicePowerIgnoresChildren(Node: PDeviceNode; Ignore: Boolean);
{ pm_runtime_no_callbacks: no routines of its own (a node that only
  passes its children's holds up). }
procedure SetDevicePowerNoCallbacks(Node: PDeviceNode);
{ pm_runtime_set_active, pm_runtime_set_suspended (runtime power off
  only), pm_runtime_enable, pm_runtime_disable. }
function SetDevicePowerActive(Node: PDeviceNode): Boolean;
function SetDevicePowerSuspended(Node: PDeviceNode): Boolean;
procedure EnableDevicePower(Node: PDeviceNode);
procedure DisableDevicePower(Node: PDeviceNode);
{ pm_request_idle, pm_request_resume (a wake event: up to dispatch
  level). }
procedure RequestDevicePowerIdle(Node: PDeviceNode);
procedure RequestDevicePowerResume(Node: PDeviceNode);
{ A class framework uses the device of node NodeId (a ledger owner: 0
  and unknown nodes are ignored): a network interface is up, a display
  lit, an input device open, a sound stream playing. Its runtime power
  is held (pm_runtime_get: the resume asked, not waited for) until the
  matching release (pm_runtime_put_autosuspend). Linux's classes leave
  this to the drivers (a network driver's ndo_open, a DRM driver's
  CRTC enable, an ALSA driver's trigger); here every driver gets it.
  The holds belong to the node, not to the driver: a driver's removal
  takes them off its record and its next start puts them back. Up to
  dispatch level. }
procedure HoldDeviceForClass(NodeId: LongWord);
procedure ReleaseDeviceForClass(NodeId: LongWord);

const
  { PM_QOS_RESUME_LATENCY_NO_CONSTRAINT (S32_MAX). }
  ResumeLatencyNoConstraint = High(LongInt);

type
  { A resume latency request (Linux's dev_pm_qos_request of type
    DEV_PM_QOS_RESUME_LATENCY): its owner's record, in the resource
    ledger (a handler) while it is added. }
  PDeviceLatencyRequest = ^TDeviceLatencyRequest;
  TDeviceLatencyRequest = record
    Node: PDeviceNode;
    Microseconds: LongInt;
    Next: PDeviceLatencyRequest;
  end;

{ dev_pm_qos_add_request (DEV_PM_QOS_RESUME_LATENCY): Node is to resume
  within Microseconds (a negative one counts as 0, as apply_constraint
  makes it); the smallest request of the node is its constraint
  (PM_QOS_MIN), and 0 keeps it from suspending at runtime
  (rpm_check_suspend_allowed). False if the request is added already or
  Node is nil. Passive level. }
function AddDeviceLatencyRequest(Node: PDeviceNode; var Request: TDeviceLatencyRequest;
  Microseconds: LongInt): Boolean;
procedure UpdateDeviceLatencyRequest(var Request: TDeviceLatencyRequest; Microseconds: LongInt);
procedure RemoveDeviceLatencyRequest(var Request: TDeviceLatencyRequest);
{ dev_pm_qos_read_value: ResumeLatencyNoConstraint without a request. }
function DeviceResumeLatency(Node: PDeviceNode): LongInt;
{ pm_runtime_suspended, pm_runtime_active (a plain look, for an
  interrupt handler's "not mine while suspended"). }
function DevicePowerIsSuspended(Node: PDeviceNode): Boolean;
function DevicePowerIsActive(Node: PDeviceNode): Boolean;
{ The driver's own routines, for a bus's (its Suspend calls the
  driver's first). Done when the driver has none. }
function CallDriverRuntimeSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
function CallDriverRuntimeResume(Node: PDeviceNode): TRuntimePowerAnswer;
function CallDriverRuntimeIdle(Node: PDeviceNode): Boolean;
{ Whether the node's driver takes part (DeviceSupportsRuntimePower). }
function DriverTakesPartInRuntimePower(Node: PDeviceNode): Boolean;
{ Whether the runtime power thread runs the caller. }
function OnRuntimePowerThread: Boolean;

{ --- For the device manager, system sleep and the queries -------------------- }

procedure PrepareRuntimePowerForStart(Node: PDeviceNode);
procedure FinishRuntimePowerStart(Node: PDeviceNode; Started: Boolean);
procedure PrepareRuntimePowerForStop(Node: PDeviceNode);
{ After the driver's removal: the bus's settings back, the driver's
  holds counted. Returns how many it left. }
function FinishRuntimePowerRemove(Node: PDeviceNode): LongInt;
{ The node went away (unplugged): its hold on its parent and suppliers
  goes. }
procedure RuntimePowerNodeRemoved(Node: PDeviceNode);
{ System sleep (Io.DeviceSleep): devices suspended at runtime whose
  children with drivers all stay down too stay down, held without a
  resume and their runtime power disabled until the system is back
  (Linux's direct_complete: device_prepare's pm_runtime_get_noresume,
  device_suspend's pm_runtime_disable); every other device that takes
  part is resumed and held. }
procedure HoldDevicePowerForSleep;
procedure ReleaseDevicePowerAfterSleep;
{ Whether Node stays down across this system sleep: its sleep routines
  and power handlers are skipped. }
function DevicePowerStaysDownForSleep(Node: PDeviceNode): Boolean;
{ "active, 1 hold, auto, 1000 ms" and the like. }
procedure DescribeRuntimePower(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
{ For the standby constraint check and the tests: the node's record
  as it is now (under the lock). }
procedure ReadRuntimePowerRecord(Node: PDeviceNode; out Rec: TRuntimePowerRecord);
{ How many nodes take part, how many are suspended now. }
procedure CountRuntimePower(out Taking, Suspended: LongInt);
{ Device Manager's Power tab (phase 8): whether power.runtime=off or
  power.runtime.on= keeps Node up, and who holds it up in words ("2
  holds: 1 by its classes (open, up, lit, playing), the bus's until its
  driver takes part; 1 child active"; "kept up: power.runtime.on"; "may
  power down"). The bus's state ("D3hot") into BusState. }
function RuntimePowerKeptUpByOption(Node: PDeviceNode): Boolean;
procedure DescribeRuntimePowerHolders(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
function DescribeRuntimePowerBusState(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.Options,
  Processes.Thread,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.DeviceStopping,
  Io.ResourceLedger,
  Debug.Output;

const
  MaximumBuses = 8;
  MaximumPolls = 4;
  MaximumNotes = 64;
  MaximumRecoveries = 16;
  OptionCapacity = 256;
  { AML (_PS0, _PS3, _ON, _OFF) runs in the thread: as deep a stack as
    the ACPI threads'. }
  ThreadStackSize = 256 * 1024;
  ThreadPriority = 18;
  WaitPollMilliseconds = 10;

type
  TNote = record
    Node: PDeviceNode;
    What: TRuntimePowerNote;
  end;

  TPollEntry = record
    Poll: TRuntimePowerPoll;
    Interval: QWord;
    Next: QWord;
  end;

var
  Lock: TSpinLock;
  LockLevel: TPriorityLevel;
  Env: TRuntimePowerEnvironment;
  Ring: array[0..MaximumDeviceNodes - 1] of PRuntimePowerRecord;
  RingHead: LongInt;
  RingCount: LongInt;
  WorkerBusy: Boolean;
  WorkArrived: TEvent;
  StatusChanged: TEvent;
  Worker: PThreadControlBlock;
  Started: Boolean;
  Listed: array[0..MaximumDeviceNodes - 1] of PDeviceNode;
  ListedCount: LongInt;
  Notes: array[0..MaximumNotes - 1] of TNote;
  NoteCount: LongInt;
  NotesLost: LongInt;
  Buses: array[0..MaximumBuses - 1] of TRuntimePowerBusOperations;
  BusCount: LongInt;
  Polls: array[0..MaximumPolls - 1] of TPollEntry;
  PollCount: LongInt;
  RuntimeOff: Boolean;
  ForcedOn: array[0..OptionCapacity - 1] of Char;
  ForcedAuto: array[0..OptionCapacity - 1] of Char;
  Recoveries: array[0..MaximumRecoveries - 1] of PDeviceNode;
  RecoveryCount: LongInt;
  RecoveryArrived: TEvent;
  RecoveryThreadStarted: Boolean;

{ --- The lock and the environment --------------------------------------------- }

procedure TakeLock;
begin
  LockLevel := AcquireSpinLock(Lock);
end;

procedure DropLock;
begin
  ReleaseSpinLock(Lock, LockLevel);
end;

function EnvNow(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure EnvLock(Context: Pointer);
begin
  TakeLock;
end;

procedure EnvUnlock(Context: Pointer);
begin
  DropLock;
end;

function NodeOf(Rec: PRuntimePowerRecord): PDeviceNode;
begin
  Result := PDeviceNode(Rec^.Context);
end;

function BusOf(Node: PDeviceNode): Integer;
var
  Index: LongInt;
begin
  for Index := 0 to BusCount - 1 do
    if Buses[Index].Bus = Node^.Bus then
      Exit(Index);
  Result := -1;
end;

function CallDriverRuntimeSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  Result := RuntimePowerDone;
  if (Node^.Driver <> nil) and Assigned(Node^.Driver^.RuntimeSuspend) then
    Result := Node^.Driver^.RuntimeSuspend(Node);
end;

function CallDriverRuntimeResume(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  Result := RuntimePowerDone;
  if (Node^.Driver <> nil) and Assigned(Node^.Driver^.RuntimeResume) then
    Result := Node^.Driver^.RuntimeResume(Node);
end;

function CallDriverRuntimeIdle(Node: PDeviceNode): Boolean;
begin
  Result := True;
  if (Node^.Driver <> nil) and Assigned(Node^.Driver^.RuntimeIdle) then
    Result := Node^.Driver^.RuntimeIdle(Node);
end;

function EnvIdle(Context: Pointer; Rec: PRuntimePowerRecord): Boolean;
var
  Node: PDeviceNode;
  Bus: Integer;
begin
  Node := NodeOf(Rec);
  Bus := BusOf(Node);
  if (Bus >= 0) and Assigned(Buses[Bus].Idle) then
    Result := Buses[Bus].Idle(Node)
  else
    Result := CallDriverRuntimeIdle(Node);
end;

function EnvSuspend(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
var
  Node: PDeviceNode;
  Bus: Integer;
begin
  Node := NodeOf(Rec);
  Bus := BusOf(Node);
  if (Bus >= 0) and Assigned(Buses[Bus].Suspend) then
    Result := Buses[Bus].Suspend(Node)
  else
    Result := CallDriverRuntimeSuspend(Node);
end;

function EnvResume(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
var
  Node: PDeviceNode;
  Bus: Integer;
begin
  Node := NodeOf(Rec);
  Bus := BusOf(Node);
  if (Bus >= 0) and Assigned(Buses[Bus].Resume) then
    Result := Buses[Bus].Resume(Node)
  else
    Result := CallDriverRuntimeResume(Node);
end;

procedure EnvQueue(Context: Pointer; Rec: PRuntimePowerRecord);
begin
  { A record is queued once while its request is pending, so the ring
    (one place per node) never fills. }
  if RingCount < Length(Ring) then
  begin
    Ring[(RingHead + RingCount) mod Length(Ring)] := Rec;
    Inc(RingCount);
  end;
  SignalEvent(WorkArrived);
end;

procedure EnvTimerChanged(Context: Pointer; Rec: PRuntimePowerRecord);
begin
  if Rec^.TimerExpires <> 0 then
    SignalEvent(WorkArrived);
end;

{ The links whose suppliers a consumer holds while up: Linux's
  DL_FLAG_PM_RUNTIME, which the firmware's links (fw_devlink) carry;
  the parent is held as the parent, ordering, composite and partner
  links are no power relation. }
function LinkHoldsPower(constref Link: TDeviceLinkRecord): Boolean;
begin
  Result := (Link.Supplier <> nil) and
    not (Link.Kind in [DeviceLinkParent, DeviceLinkOrdering, DeviceLinkCompositePart, DeviceLinkPartner]) and
    ((Link.Flags and (DeviceLinkDroppedCycle or DeviceLinkUnresolved)) = 0);
end;

function EnvSupplierCount(Context: Pointer; Rec: PRuntimePowerRecord): LongInt;
begin
  Result := NodeOf(Rec)^.LinkCount;
end;

function EnvSupplierAt(Context: Pointer; Rec: PRuntimePowerRecord; Index: LongInt): PRuntimePowerRecord;
var
  Node: PDeviceNode;
begin
  Result := nil;
  Node := NodeOf(Rec);
  if (Index < 0) or (Index >= Node^.LinkCount) or not LinkHoldsPower(Node^.Links[Index]) then
    Exit;
  Result := @Node^.Links[Index].Supplier^.Power;
end;

procedure EnvNote(Context: Pointer; Rec: PRuntimePowerRecord; What: TRuntimePowerNote);
begin
  { Said by the thread once the lock is let go. }
  if NoteCount >= MaximumNotes then
  begin
    Inc(NotesLost);
    Exit;
  end;
  Notes[NoteCount].Node := NodeOf(Rec);
  Notes[NoteCount].What := What;
  Inc(NoteCount);
  if What in [RuntimePowerNoteSuspended, RuntimePowerNoteResumed, RuntimePowerNoteResumeFailed,
              RuntimePowerNoteSuspendFailed] then
    SignalEvent(WorkArrived);
end;

{ --- Saying --------------------------------------------------------------------- }

function DriverNameOf(Node: PDeviceNode): PChar;
begin
  if Node^.Driver <> nil then
    Result := Node^.Driver^.Name
  else
    Result := 'no driver';
end;

procedure SayNode(Node: PDeviceNode; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(' (');
  DebugWrite(DriverNameOf(Node));
  DebugWrite('): ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure SayNodeNumber(Node: PDeviceNode; Before: PChar; Number: Int64; After: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(' (');
  DebugWrite(DriverNameOf(Node));
  DebugWrite('): ');
  DebugWrite(Before);
  DebugWriteSignedDecimal(Number);
  DebugWriteLine(After);
  DebugEndMessage;
end;

procedure QueueRecovery(Node: PDeviceNode); forward;

{ The notes the steps left, said with the lock let go. }
procedure SayNotes;
var
  Taken: array[0..MaximumNotes - 1] of TNote;
  Count: LongInt;
  Lost: LongInt;
  Index: LongInt;
begin
  TakeLock;
  Count := NoteCount;
  for Index := 0 to Count - 1 do
    Taken[Index] := Notes[Index];
  NoteCount := 0;
  Lost := NotesLost;
  NotesLost := 0;
  DropLock;
  for Index := 0 to Count - 1 do
    case Taken[Index].What of
      RuntimePowerNoteSuspended:
        if KernelOptionIsSet('power.runtime.log') then
          SayNode(Taken[Index].Node, 'runtime suspended');
      RuntimePowerNoteResumed:
        if KernelOptionIsSet('power.runtime.log') then
          SayNode(Taken[Index].Node, 'runtime resumed');
      RuntimePowerNoteSuspendFailed:
        SayNode(Taken[Index].Node, 'its runtime suspend failed; it stays up');
      RuntimePowerNoteResumeFailed:
        begin
          SayNode(Taken[Index].Node, 'its runtime resume failed; its driver is restarted');
          QueueRecovery(Taken[Index].Node);
        end;
      RuntimePowerNoteUnderflow:
        SayNode(Taken[Index].Node, 'released more often than held (a driver''s unbalanced release)');
    end;
  if Lost > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('power');
    DebugWriteDecimal(QWord(Lost));
    DebugWriteLine(' runtime power notes lost');
    DebugEndMessage;
  end;
end;

{ --- Recovery ------------------------------------------------------------------- }

{ A failed resume (Linux leaves runtime_error set and the device dead
  until its driver is bound again): its driver is restarted, which
  stops it (the record's error cleared first, so the stop's hold tries
  the resume once more), starts it again from its bus's state (PCI:
  D0, configuration space restored). }
procedure RunRecoveries(Context: Pointer);
var
  Node: PDeviceNode;
  Action: PAbiDeviceAction;
  Status: LongInt;
  Index: LongInt;
begin
  repeat
    WaitForEvent(RecoveryArrived);
    repeat
      TakeLock;
      Node := nil;
      if RecoveryCount > 0 then
      begin
        Node := Recoveries[0];
        Dec(RecoveryCount);
        for Index := 0 to RecoveryCount - 1 do
          Recoveries[Index] := Recoveries[Index + 1];
      end;
      DropLock;
      if Node = nil then
        Break;
      Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
      if Action = nil then
        Continue;
      Action^.NodeId := Node^.Id;
      Action^.Action := DeviceActionRestart;
      Action^.Flags := DeviceActionForce;
      Status := RunDeviceAction(Action^, True);
      if (Status = ErrorNone) and (Action^.Done <> 0) then
        SayNode(Node, 'restarted after its failed runtime resume')
      else
        SayNode(Node, 'could not be restarted after its failed runtime resume');
      FreeKernelMemory(Action);
      TakeLock;
      Node^.PowerFlags := Node^.PowerFlags and not PowerFlagRecovering;
      DropLock;
    until False;
  until False;
end;

procedure QueueRecovery(Node: PDeviceNode);
var
  Queued: Boolean;
begin
  if Node^.Driver = nil then
    Exit;
  TakeLock;
  Queued := ((Node^.PowerFlags and PowerFlagRecovering) = 0) and (RecoveryCount < MaximumRecoveries);
  if Queued then
  begin
    Node^.PowerFlags := Node^.PowerFlags or PowerFlagRecovering;
    Recoveries[RecoveryCount] := Node;
    Inc(RecoveryCount);
  end;
  DropLock;
  if not Queued then
    Exit;
  if not RecoveryThreadStarted then
    RecoveryThreadStarted := CreateSystemThread(@RunRecoveries, nil, ThreadPriority, 'PowerRecovery', False,
      ThreadStackSize) <> nil;
  SignalEvent(RecoveryArrived);
end;

{ --- The thread ----------------------------------------------------------------- }

procedure ListNode(Node: PDeviceNode);
begin
  { Lock held. }
  if (Node^.PowerFlags and PowerFlagListed) <> 0 then
    Exit;
  if ListedCount >= Length(Listed) then
    Exit;
  Listed[ListedCount] := Node;
  Inc(ListedCount);
  Node^.PowerFlags := Node^.PowerFlags or PowerFlagListed;
end;

{ Runs what is queued and the timers due; the time of the next timer
  (0 for none). Lock held. }
function RunPending: QWord;
var
  Rec: PRuntimePowerRecord;
  Index: LongInt;
  Now: QWord;
  Expires: QWord;
begin
  WorkerBusy := True;
  while RingCount > 0 do
  begin
    Rec := Ring[RingHead];
    RingHead := (RingHead + 1) mod Length(Ring);
    Dec(RingCount);
    RunRuntimePowerRequest(@Env, Rec);
  end;
  Result := 0;
  Now := UptimeMilliseconds;
  for Index := 0 to ListedCount - 1 do
  begin
    Expires := Listed[Index]^.Power.TimerExpires;
    if Expires = 0 then
      Continue;
    if Expires <= Now then
      RuntimePowerTimerDue(@Env, @Listed[Index]^.Power)
    else if (Result = 0) or (Expires < Result) then
      Result := Expires;
  end;
  { A timer's suspend queued more. }
  if RingCount > 0 then
    Result := Now;
  WorkerBusy := RingCount > 0;
end;

procedure RunPolls(Now: QWord; var NextWake: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to PollCount - 1 do
  begin
    if Now >= Polls[Index].Next then
    begin
      Polls[Index].Poll();
      Polls[Index].Next := UptimeMilliseconds + Polls[Index].Interval;
    end;
    if (NextWake = 0) or (Polls[Index].Next < NextWake) then
      NextWake := Polls[Index].Next;
  end;
end;

procedure RunThread(Context: Pointer);
var
  NextWake: QWord;
  Now: QWord;
  Timeout: QWord;
begin
  Worker := CurrentThread;
  repeat
    TakeLock;
    NextWake := RunPending;
    DropLock;
    { Waiters look again. }
    SignalEvent(StatusChanged);
    ResetEvent(StatusChanged);
    SayNotes;
    Now := UptimeMilliseconds;
    RunPolls(Now, NextWake);
    if NextWake = 0 then
      Timeout := InfiniteTimeout
    else if NextWake <= Now then
      Timeout := 0
    else
      Timeout := NextWake - Now;
    if Timeout <> 0 then
      WaitForEventWithOptions(WorkArrived, Timeout, False);
  until False;
end;

function OnRuntimePowerThread: Boolean;
begin
  Result := Started and (CurrentThread = Worker);
end;

{ --- Options -------------------------------------------------------------------- }

function NameInList(List: PChar; Name: PChar): Boolean;
var
  Position: LongInt;
  Index: LongInt;
  Length: LongInt;
begin
  Result := False;
  if (List[0] = #0) or (Name = nil) then
    Exit;
  Length := TextLength(Name);
  Position := 0;
  while List[Position] <> #0 do
  begin
    Index := 0;
    while (Index < Length) and (List[Position + Index] = Name[Index]) do
      Inc(Index);
    if (Index = Length) and (List[Position + Index] in [',', #0]) then
      Exit(True);
    while not (List[Position] in [',', #0]) do
      Inc(Position);
    if List[Position] = ',' then
      Inc(Position);
  end;
end;

procedure InitializeRuntimePower;
var
  Text: array[0..15] of Char;
begin
  InitializeSpinLock(Lock);
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  InitializeEvent(StatusChanged, EventKindNotification, False);
  InitializeEvent(RecoveryArrived, EventKindSynchronization, False);
  Env.Context := nil;
  Env.Now := @EnvNow;
  Env.Lock := @EnvLock;
  Env.Unlock := @EnvUnlock;
  Env.RunIdle := @EnvIdle;
  Env.RunSuspend := @EnvSuspend;
  Env.RunResume := @EnvResume;
  Env.QueueRequest := @EnvQueue;
  Env.TimerChanged := @EnvTimerChanged;
  Env.SupplierCount := @EnvSupplierCount;
  Env.SupplierAt := @EnvSupplierAt;
  Env.Note := @EnvNote;
  RuntimeOff := GetKernelOptionValue('power.runtime', @Text[0], SizeOf(Text)) and TextIsEqual(@Text[0], 'off');
  if not GetKernelOptionValue('power.runtime.on', @ForcedOn[0], SizeOf(ForcedOn)) then
    ForcedOn[0] := #0;
  if not GetKernelOptionValue('power.runtime.auto', @ForcedAuto[0], SizeOf(ForcedAuto)) then
    ForcedAuto[0] := #0;
  Started := CreateSystemThread(@RunThread, nil, ThreadPriority, 'RuntimePower', False, ThreadStackSize) <> nil;
  if RuntimeOff then
  begin
    DebugBeginMessage;
    DebugWriteTag('power');
    DebugWriteLine('Runtime power is off (power.runtime=off): every device stays up');
    DebugEndMessage;
  end;
end;

procedure RegisterRuntimePowerBus(constref Operations: TRuntimePowerBusOperations);
begin
  if BusCount < MaximumBuses then
  begin
    Buses[BusCount] := Operations;
    Inc(BusCount);
  end;
end;

procedure RegisterRuntimePowerPoll(Poll: TRuntimePowerPoll; IntervalMilliseconds: QWord);
begin
  TakeLock;
  if PollCount < MaximumPolls then
  begin
    Polls[PollCount].Poll := Poll;
    Polls[PollCount].Interval := IntervalMilliseconds;
    Polls[PollCount].Next := UptimeMilliseconds + IntervalMilliseconds;
    Inc(PollCount);
  end;
  DropLock;
  SignalEvent(WorkArrived);
end;

{ --- The calls ------------------------------------------------------------------ }

{ The thread is to look (what was asked under the lock queued work). }
procedure Kick;
begin
  SignalEvent(WorkArrived);
end;

{ Whether a synchronous hold has its answer: up, failed, or nothing
  left for the thread to do. Lock held. }
function HoldSettled(Node: PDeviceNode; out Active: Boolean): Boolean;
begin
  Active := Node^.Power.Status = RuntimePowerActive;
  if Active or Node^.Power.Failed or (Node^.Power.DisableDepth > 0) then
    Exit(True);
  Result := (Node^.Power.Status = RuntimePowerSuspended) and not Node^.Power.RequestPending and
    not WorkerBusy and (RingCount = 0);
end;

function HoldDevicePower(Node: PDeviceNode): Boolean;
var
  Settled: Boolean;
  Deadline: QWord;
begin
  Result := False;
  if Node = nil then
    Exit;
  if OnRuntimePowerThread or not Started then
  begin
    { Its own routines (a parent's resume asking for a supplier) or the
      boot before the thread: the step runs here. }
    TakeLock;
    RuntimeResumeEntry(@Env, @Node^.Power, RuntimePowerGetPut);
    Result := Node^.Power.Status = RuntimePowerActive;
    DropLock;
    Exit;
  end;
  TakeLock;
  RuntimeResumeEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync);
  Settled := HoldSettled(Node, Result);
  DropLock;
  if Settled then
    Exit;
  Kick;
  Deadline := UptimeMilliseconds + RuntimePowerHoldTimeoutMilliseconds;
  repeat
    WaitForEventWithOptions(StatusChanged, WaitPollMilliseconds, False);
    TakeLock;
    Settled := HoldSettled(Node, Result);
    { Asked again: an idle request may have taken the place of the
      resume while the thread ran another step. }
    if not Settled and not Node^.Power.RequestPending and (Node^.Power.Status = RuntimePowerSuspended) then
      RuntimeResume(@Env, @Node^.Power, RuntimePowerAsync);
    DropLock;
  until Settled or (UptimeMilliseconds >= Deadline);
  if not Settled then
    SayNode(Node, 'still not up after a hold''s wait');
end;

procedure HoldDevicePowerForDriver(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  HoldDevicePower(Node);
  TakeLock;
  Node^.PowerFlags := Node^.PowerFlags or PowerFlagBindHold;
  DropLock;
end;

procedure PollRuntimePowerSoon;
var
  Index: LongInt;
begin
  TakeLock;
  for Index := 0 to PollCount - 1 do
    Polls[Index].Next := 0;
  DropLock;
  SignalEvent(WorkArrived);
end;

procedure HoldDevicePowerAsync(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  RuntimeResumeEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync);
  DropLock;
end;

procedure HoldDevicePowerNoResume(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  TakeRuntimePowerNoResume(@Node^.Power);
  DropLock;
end;

function HoldDevicePowerIfActive(Node: PDeviceNode): Boolean;
var
  Answer: LongInt;
begin
  Result := False;
  if Node = nil then
    Exit;
  TakeLock;
  Answer := TakeRuntimePowerIfActive(@Node^.Power, True);
  if Answer < 0 then
  begin
    TakeRuntimePowerNoResume(@Node^.Power);
    Result := Node^.Power.Status = RuntimePowerActive;
    if not Result then
      DropRuntimePowerNoIdle(@Env, @Node^.Power);
  end
  else
    Result := Answer > 0;
  DropLock;
end;

procedure ReleaseDevicePower(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  MarkRuntimePowerBusy(@Env, @Node^.Power);
  RuntimeSuspendEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync or RuntimePowerAuto);
  DropLock;
end;

procedure ReleaseDevicePowerIdle(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  RuntimeIdleEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync);
  DropLock;
end;

procedure ReleaseDevicePowerNoIdle(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  DropRuntimePowerNoIdle(@Env, @Node^.Power);
  DropLock;
end;

procedure MarkDevicePowerBusy(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  MarkRuntimePowerBusy(@Env, @Node^.Power);
  DropLock;
end;

procedure SetDevicePowerDelay(Node: PDeviceNode; Milliseconds: LongInt);
begin
  if Node = nil then
    Exit;
  TakeLock;
  SetRuntimePowerDelay(@Env, @Node^.Power, Milliseconds);
  UseRuntimePowerDelay(@Env, @Node^.Power, True);
  DropLock;
end;

procedure AllowDevicePowerDown(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  AllowRuntimePowerRecord(@Env, @Node^.Power);
  DropLock;
end;

procedure ForbidDevicePowerDown(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  ForbidRuntimePowerRecord(@Env, @Node^.Power);
  DropLock;
end;

procedure SetDevicePowerIgnoresChildren(Node: PDeviceNode; Ignore: Boolean);
begin
  if Node = nil then
    Exit;
  TakeLock;
  Node^.Power.IgnoreChildren := Ignore;
  DropLock;
end;

procedure SetDevicePowerNoCallbacks(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  Node^.Power.NoCallbacks := True;
  DropLock;
end;

function SetDevicePowerActive(Node: PDeviceNode): Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  TakeLock;
  Result := SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerActive);
  DropLock;
end;

function SetDevicePowerSuspended(Node: PDeviceNode): Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  TakeLock;
  Result := SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerSuspended);
  DropLock;
end;

procedure EnableDevicePower(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  ListNode(Node);
  { power.runtime=off: the depth stays, nothing suspends. }
  if not RuntimeOff then
    EnableRuntimePowerRecord(@Env, @Node^.Power);
  DropLock;
end;

procedure DisableDevicePower(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  DisableRuntimePowerRecord(@Env, @Node^.Power, True);
  DropLock;
end;

procedure RequestDevicePowerIdle(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  RuntimeIdle(@Env, @Node^.Power, RuntimePowerAsync);
  DropLock;
end;

procedure RequestDevicePowerResume(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  RuntimeResume(@Env, @Node^.Power, RuntimePowerAsync);
  DropLock;
end;

function DevicePowerIsSuspended(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Power.Status = RuntimePowerSuspended) and (Node^.Power.DisableDepth = 0);
end;

procedure HoldDeviceForClass(NodeId: LongWord);
var
  Node: PDeviceNode;
begin
  if NodeId = 0 then
    Exit;
  Node := FindDeviceNode(NodeId);
  if Node = nil then
    Exit;
  TakeLock;
  Inc(Node^.PowerClassHolds);
  if (Node^.PowerFlags and PowerFlagClassHoldsApplied) <> 0 then
    RuntimeResumeEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync);
  DropLock;
end;

procedure ReleaseDeviceForClass(NodeId: LongWord);
var
  Node: PDeviceNode;
begin
  if NodeId = 0 then
    Exit;
  Node := FindDeviceNode(NodeId);
  if Node = nil then
    Exit;
  TakeLock;
  if Node^.PowerClassHolds > 0 then
  begin
    Dec(Node^.PowerClassHolds);
    if (Node^.PowerFlags and PowerFlagClassHoldsApplied) <> 0 then
    begin
      MarkRuntimePowerBusy(@Env, @Node^.Power);
      RuntimeSuspendEntry(@Env, @Node^.Power, RuntimePowerGetPut or RuntimePowerAsync or RuntimePowerAuto);
    end;
  end;
  DropLock;
end;

{ Lock held. }
procedure ApplyClassHolds(Node: PDeviceNode);
var
  Index: LongInt;
begin
  if (Node^.PowerFlags and PowerFlagClassHoldsApplied) <> 0 then
    Exit;
  Node^.PowerFlags := Node^.PowerFlags or PowerFlagClassHoldsApplied;
  for Index := 1 to Node^.PowerClassHolds do
    TakeRuntimePowerNoResume(@Node^.Power);
end;

{ Lock held. }
procedure TakeOffClassHolds(Node: PDeviceNode);
var
  Index: LongInt;
begin
  if (Node^.PowerFlags and PowerFlagClassHoldsApplied) = 0 then
    Exit;
  Node^.PowerFlags := Node^.PowerFlags and not PowerFlagClassHoldsApplied;
  for Index := 1 to Node^.PowerClassHolds do
    DropRuntimePowerNoIdle(@Env, @Node^.Power);
end;

var
  LatencyRequests: PDeviceLatencyRequest = nil;

{ The node's constraint (PM_QOS_MIN of its requests) into its record:
  -1 for none. Lock held. }
procedure ApplyResumeLatency(Node: PDeviceNode);
var
  Request: PDeviceLatencyRequest;
  Smallest: LongInt;
begin
  Smallest := ResumeLatencyNoConstraint;
  Request := LatencyRequests;
  while Request <> nil do
  begin
    if (Request^.Node = Node) and (Request^.Microseconds < Smallest) then
      Smallest := Request^.Microseconds;
    Request := Request^.Next;
  end;
  if Smallest = ResumeLatencyNoConstraint then
    Node^.Power.ResumeLatencyMicroseconds := -1
  else
    Node^.Power.ResumeLatencyMicroseconds := Smallest;
end;

function IsAdded(Request: PDeviceLatencyRequest): Boolean;
var
  Candidate: PDeviceLatencyRequest;
begin
  Candidate := LatencyRequests;
  while (Candidate <> nil) and (Candidate <> Request) do
    Candidate := Candidate^.Next;
  Result := Candidate <> nil;
end;

{ Lock held; the request is on the list. }
procedure Unlink(Request: PDeviceLatencyRequest);
var
  Link: ^PDeviceLatencyRequest;
begin
  Link := @LatencyRequests;
  while (Link^ <> nil) and (Link^ <> Request) do
    Link := @Link^^.Next;
  if Link^ <> nil then
    Link^ := Request^.Next;
  Request^.Next := nil;
end;

function AddDeviceLatencyRequest(Node: PDeviceNode; var Request: TDeviceLatencyRequest;
  Microseconds: LongInt): Boolean;
begin
  if Node = nil then
    Exit(False);
  if Microseconds < 0 then
    Microseconds := 0;
  TakeLock;
  Result := not IsAdded(@Request);
  if Result then
  begin
    Request.Node := Node;
    Request.Microseconds := Microseconds;
    Request.Next := LatencyRequests;
    LatencyRequests := @Request;
    ApplyResumeLatency(Node);
  end;
  DropLock;
  if Result then
    LedgerTake(DeviceLedgerHandler, PtrUInt(@Request), 0, 'resume latency request');
end;

procedure UpdateDeviceLatencyRequest(var Request: TDeviceLatencyRequest; Microseconds: LongInt);
begin
  if Microseconds < 0 then
    Microseconds := 0;
  TakeLock;
  if IsAdded(@Request) and (Request.Microseconds <> Microseconds) then
  begin
    Request.Microseconds := Microseconds;
    ApplyResumeLatency(Request.Node);
  end;
  DropLock;
end;

procedure RemoveDeviceLatencyRequest(var Request: TDeviceLatencyRequest);
var
  Removed: Boolean;
begin
  TakeLock;
  Removed := IsAdded(@Request);
  if Removed then
  begin
    Unlink(@Request);
    ApplyResumeLatency(Request.Node);
  end;
  DropLock;
  if Removed then
    LedgerGive(DeviceLedgerHandler, PtrUInt(@Request));
  { memset(req, 0, ...). }
  Request.Node := nil;
  Request.Microseconds := 0;
end;

function DeviceResumeLatency(Node: PDeviceNode): LongInt;
begin
  if Node = nil then
    Exit(ResumeLatencyNoConstraint);
  TakeLock;
  Result := Node^.Power.ResumeLatencyMicroseconds;
  DropLock;
  if Result < 0 then
    Result := ResumeLatencyNoConstraint;
end;

{ dev_pm_qos_constraints_destroy: a node going away takes its requests
  off (their owners' records stay theirs). Lock held. }
procedure DropLatencyRequestsOf(Node: PDeviceNode);
var
  Request: PDeviceLatencyRequest;
  Next: PDeviceLatencyRequest;
begin
  Request := LatencyRequests;
  while Request <> nil do
  begin
    Next := Request^.Next;
    if Request^.Node = Node then
      Unlink(Request);
    Request := Next;
  end;
  Node^.Power.ResumeLatencyMicroseconds := -1;
end;

function DevicePowerIsActive(Node: PDeviceNode): Boolean;
begin
  Result := (Node = nil) or (Node^.Power.Status = RuntimePowerActive);
end;

function DriverTakesPartInRuntimePower(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and ((Node^.PowerFlags and PowerFlagDriverTakesPart) <> 0);
end;

procedure DeviceSupportsRuntimePower(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  TakeLock;
  Node^.PowerFlags := Node^.PowerFlags or PowerFlagDriverTakesPart;
  ListNode(Node);
  if Node^.Power.DisableDepth > 0 then
  begin
    { A device its bus left alone (platform, ACPI, I2C): up now, as
      its driver found it (pm_runtime_set_active, pm_runtime_enable). }
    SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerActive);
    if not RuntimeOff then
      EnableRuntimePowerRecord(@Env, @Node^.Power);
  end;
  if (Node^.PowerFlags and PowerFlagBindHold) <> 0 then
  begin
    Node^.PowerFlags := Node^.PowerFlags and not PowerFlagBindHold;
    DropRuntimePowerNoIdle(@Env, @Node^.Power);
  end;
  DropLock;
end;

{ --- The device manager's ------------------------------------------------------- }

procedure TakeBaseline(Node: PDeviceNode);
begin
  { Lock held. }
  Node^.PowerBaseline.Taken := True;
  Node^.PowerBaseline.Allowed := Node^.Power.Allowed;
  Node^.PowerBaseline.UseDelay := Node^.Power.UseDelay;
  Node^.PowerBaseline.IgnoreChildren := Node^.Power.IgnoreChildren;
  Node^.PowerBaseline.NoCallbacks := Node^.Power.NoCallbacks;
  Node^.PowerBaseline.DelayMilliseconds := Node^.Power.DelayMilliseconds;
  Node^.PowerBaseline.UsageCount := Node^.Power.UsageCount;
  Node^.PowerBaseline.DisableDepth := Node^.Power.DisableDepth;
end;

{ The count without what the policy and a negative delay hold
  (pm_runtime_forbid's and update_autosuspend's). }
function PlainCount(UsageCount: LongInt; Allowed, UseDelay: Boolean; Delay: LongInt): LongInt;
begin
  Result := UsageCount;
  if not Allowed then
    Dec(Result);
  if UseDelay and (Delay < 0) then
    Dec(Result);
end;

procedure PrepareRuntimePowerForStart(Node: PDeviceNode);
var
  Bus: Integer;
begin
  TakeLock;
  Node^.PowerFlags := Node^.PowerFlags and not (PowerFlagDriverTakesPart or PowerFlagStopHold);
  TakeBaseline(Node);
  DropLock;
  { driver_probe_device: the parent up for the probe. }
  if (Node^.Parent <> nil) and (Node^.Parent^.Power.DisableDepth = 0) then
    HoldDevicePower(Node^.Parent);
  Bus := BusOf(Node);
  if (Bus >= 0) and Assigned(Buses[Bus].BeforeStart) then
    Buses[Bus].BeforeStart(Node);
end;

procedure ApplyForcedPolicy(Node: PDeviceNode);
begin
  if Node^.Driver = nil then
    Exit;
  if NameInList(@ForcedOn[0], Node^.Driver^.Name) then
  begin
    ForbidDevicePowerDown(Node);
    SayNode(Node, 'kept up (power.runtime.on)');
  end
  else if NameInList(@ForcedAuto[0], Node^.Driver^.Name) then
  begin
    AllowDevicePowerDown(Node);
    SayNode(Node, 'allowed to suspend (power.runtime.auto)');
  end;
end;

procedure RestoreBaseline(Node: PDeviceNode; out Left: LongInt);
var
  Expected: LongInt;
  Now: LongInt;
begin
  { Lock held. }
  Left := 0;
  if not Node^.PowerBaseline.Taken then
    Exit;
  Expected := PlainCount(Node^.PowerBaseline.UsageCount, Node^.PowerBaseline.Allowed,
    Node^.PowerBaseline.UseDelay, Node^.PowerBaseline.DelayMilliseconds);
  Now := PlainCount(Node^.Power.UsageCount, Node^.Power.Allowed, Node^.Power.UseDelay,
    Node^.Power.DelayMilliseconds);
  Left := Now - Expected;
  { The driver's settings go (pm_runtime_reinit, and what Linux's
    drivers undo in remove). }
  Node^.Power.Allowed := Node^.PowerBaseline.Allowed;
  Node^.Power.UseDelay := Node^.PowerBaseline.UseDelay;
  Node^.Power.DelayMilliseconds := Node^.PowerBaseline.DelayMilliseconds;
  Node^.Power.IgnoreChildren := Node^.PowerBaseline.IgnoreChildren;
  Node^.Power.NoCallbacks := Node^.PowerBaseline.NoCallbacks;
  Node^.Power.UsageCount := Node^.PowerBaseline.UsageCount;
  if Node^.Power.DisableDepth < Node^.PowerBaseline.DisableDepth then
  begin
    { The bus left it off; the driver turned it on: off again, and
      suspended as Linux's pm_runtime_reinit leaves a disabled device. }
    DisableRuntimePowerRecord(@Env, @Node^.Power, False);
    Node^.Power.DisableDepth := Node^.PowerBaseline.DisableDepth;
    SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerSuspended);
  end
  else if Node^.Power.DisableDepth > Node^.PowerBaseline.DisableDepth then
  begin
    { The driver turned it off and left it so. }
    Node^.Power.DisableDepth := Node^.PowerBaseline.DisableDepth;
  end;
  Node^.Power.Failed := False;
  Node^.PowerFlags := Node^.PowerFlags and not (PowerFlagDriverTakesPart or PowerFlagBindHold or PowerFlagStopHold);
  Node^.PowerBaseline.Taken := False;
end;

procedure FinishRuntimePowerStart(Node: PDeviceNode; Started: Boolean);
var
  Bus: Integer;
  Left: LongInt;
begin
  if not Started then
  begin
    { local_pci_probe's put_sync after a failed probe. }
    Bus := BusOf(Node);
    if (Bus >= 0) and Assigned(Buses[Bus].AfterRemove) then
      Buses[Bus].AfterRemove(Node);
    TakeLock;
    RestoreBaseline(Node, Left);
    DropLock;
  end
  else
  begin
    TakeLock;
    ApplyClassHolds(Node);
    DropLock;
    ApplyForcedPolicy(Node);
    { pm_request_idle after the probe. }
    RequestDevicePowerIdle(Node);
  end;
  if (Node^.Parent <> nil) and (Node^.Parent^.Power.DisableDepth = 0) then
    ReleaseDevicePowerIdle(Node^.Parent);
end;

procedure PrepareRuntimePowerForStop(Node: PDeviceNode);
begin
  TakeLock;
  { After a failed resume (a restart's): tried once more. }
  if Node^.Power.Failed and (Node^.Power.DisableDepth = 0) then
  begin
    DisableRuntimePowerRecord(@Env, @Node^.Power, False);
    SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerSuspended);
    EnableRuntimePowerRecord(@Env, @Node^.Power);
  end;
  Node^.PowerFlags := Node^.PowerFlags or PowerFlagStopHold;
  DropLock;
  { __device_release_driver's and pci_device_remove's get_sync: the
    driver's stop finds its device up. }
  if not HoldDevicePower(Node) and (Node^.Power.DisableDepth = 0) then
    SayNode(Node, 'could not be resumed for its stop');
end;

function FinishRuntimePowerRemove(Node: PDeviceNode): LongInt;
var
  Bus: Integer;
  Left: LongInt;
begin
  Bus := BusOf(Node);
  TakeLock;
  { The stop's hold. }
  if (Node^.PowerFlags and PowerFlagStopHold) <> 0 then
  begin
    Node^.PowerFlags := Node^.PowerFlags and not PowerFlagStopHold;
    DropRuntimePowerNoIdle(@Env, @Node^.Power);
  end;
  { The bind hold the driver never let go of. }
  if (Node^.PowerFlags and PowerFlagBindHold) <> 0 then
  begin
    Node^.PowerFlags := Node^.PowerFlags and not PowerFlagBindHold;
    DropRuntimePowerNoIdle(@Env, @Node^.Power);
  end;
  { The classes' holds stay the node's, off the record until a driver
    starts again. }
  TakeOffClassHolds(Node);
  RestoreBaseline(Node, Left);
  DropLock;
  if (Bus >= 0) and Assigned(Buses[Bus].AfterRemove) then
    Buses[Bus].AfterRemove(Node);
  if Left > 0 then
    SayNodeNumber(Node, 'its driver left ', Left, ' runtime power holds (given back)')
  else if Left < 0 then
    SayNodeNumber(Node, 'its driver released ', -Left, ' more runtime power holds than it took');
  Result := Left;
  RequestDevicePowerIdle(Node);
end;

procedure RuntimePowerNodeRemoved(Node: PDeviceNode);
begin
  TakeLock;
  DropLatencyRequestsOf(Node);
  if Node^.Power.DisableDepth = 0 then
    DisableRuntimePowerRecord(@Env, @Node^.Power, False);
  SetRuntimePowerStatus(@Env, @Node^.Power, RuntimePowerSuspended);
  DropLock;
end;

function BusRefusesDirectComplete(Node: PDeviceNode): Boolean;
var
  Bus: Integer;
begin
  Bus := BusOf(Node);
  Result := ((Bus >= 0) and Buses[Bus].NoDirectComplete) or
    ((Node^.Driver <> nil) and ((Node^.Driver^.Flags and DriverFlagNoDirectComplete) <> 0));
end;

function DevicePowerStaysDownForSleep(Node: PDeviceNode): Boolean;
begin
  TakeLock;
  Result := (Node^.PowerFlags and PowerFlagStaysDown) <> 0;
  DropLock;
end;

{ Whether every child of Node with a driver stays down (the device
  tree's lock held). }
function ChildrenStayDown(Node: PDeviceNode): Boolean;
var
  Child: PDeviceNode;
begin
  Result := True;
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Driver <> nil) and (Child^.State = DeviceStateStarted) and
       ((Child^.PowerFlags and PowerFlagStaysDown) = 0) then
      Exit(False);
    Child := Child^.NextSibling;
  end;
end;

procedure HoldDevicePowerForSleep;
var
  Index: LongInt;
  Count: LongInt;
  Node: PDeviceNode;
  Children: Boolean;
  StaysDown: Boolean;
  Down: LongInt;
  Up: LongInt;
begin
  Down := 0;
  Up := 0;
  TakeLock;
  Count := ListedCount;
  DropLock;
  { Children first (listed after their parents as they start): a child
    held up resumes its parent, which is then held up too. }
  for Index := Count - 1 downto 0 do
  begin
    Node := Listed[Index];
    LockDeviceTree;
    Children := ChildrenStayDown(Node);
    UnlockDeviceTree;
    TakeLock;
    StaysDown := False;
    if Node^.Power.DisableDepth > 0 then
    begin
      DropLock;
      Continue;
    end;
    if Children and (Node^.Power.Status = RuntimePowerSuspended) and not Node^.Power.RequestPending and
       not Node^.Power.Failed and ((Node^.PowerFlags and PowerFlagRecovering) = 0) and
       not BusRefusesDirectComplete(Node) then
    begin
      StaysDown := True;
      Node^.PowerFlags := Node^.PowerFlags or PowerFlagStaysDown or PowerFlagSleepHold;
      TakeRuntimePowerNoResume(@Node^.Power);
      DisableRuntimePowerRecord(@Env, @Node^.Power, False);
    end
    else
      Node^.PowerFlags := Node^.PowerFlags or PowerFlagSleepHold;
    DropLock;
    if StaysDown then
      Inc(Down)
    else
    begin
      Inc(Up);
      if not HoldDevicePower(Node) then
        SayNode(Node, 'could not be resumed for system sleep');
    end;
  end;
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite('system sleep: ');
  DebugWriteDecimal(QWord(Down));
  DebugWrite(' devices stay suspended (runtime), ');
  DebugWriteDecimal(QWord(Up));
  DebugWriteLine(' held up');
  DebugEndMessage;
end;

procedure ReleaseDevicePowerAfterSleep;
var
  Index: LongInt;
  Count: LongInt;
  Node: PDeviceNode;
  Held: Boolean;
  StayedDown: Boolean;
begin
  TakeLock;
  Count := ListedCount;
  DropLock;
  for Index := 0 to Count - 1 do
  begin
    Node := Listed[Index];
    TakeLock;
    Held := (Node^.PowerFlags and PowerFlagSleepHold) <> 0;
    StayedDown := (Node^.PowerFlags and PowerFlagStaysDown) <> 0;
    Node^.PowerFlags := Node^.PowerFlags and not (PowerFlagSleepHold or PowerFlagStaysDown);
    if StayedDown then
      EnableRuntimePowerRecord(@Env, @Node^.Power);
    if Held then
      MarkRuntimePowerBusy(@Env, @Node^.Power);
    DropLock;
    if Held then
      ReleaseDevicePowerIdle(Node);
  end;
end;


{ --- Describing ----------------------------------------------------------------- }

procedure ReadRuntimePowerRecord(Node: PDeviceNode; out Rec: TRuntimePowerRecord);
begin
  TakeLock;
  Rec := Node^.Power;
  DropLock;
end;

procedure CountRuntimePower(out Taking, Suspended: LongInt);
var
  Index: LongInt;
begin
  Taking := 0;
  Suspended := 0;
  TakeLock;
  for Index := 0 to ListedCount - 1 do
    if Listed[Index]^.Power.DisableDepth = 0 then
    begin
      Inc(Taking);
      if Listed[Index]^.Power.Status = RuntimePowerSuspended then
        Inc(Suspended);
    end;
  DropLock;
end;

function RuntimePowerKeptUpByOption(Node: PDeviceNode): Boolean;
begin
  Result := RuntimeOff or ((Node^.Driver <> nil) and NameInList(@ForcedOn[0], Node^.Driver^.Name));
end;

function DescribeRuntimePowerBusState(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Bus: Integer;
begin
  Text[0] := #0;
  Bus := BusOf(Node);
  Result := (Bus >= 0) and Assigned(Buses[Bus].DescribeState) and Buses[Bus].DescribeState(Node, Text, Capacity);
end;

procedure DescribeRuntimePowerHolders(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
var
  Rec: TRuntimePowerRecord;
  Flags: LongWord;
  ClassHolds: LongInt;
  First: Boolean;

  procedure Part(Words: PChar);
  begin
    if not First then
      AppendText(Text, Capacity, ', ');
    AppendText(Text, Capacity, Words);
    First := False;
  end;

begin
  Text[0] := #0;
  TakeLock;
  Rec := Node^.Power;
  Flags := Node^.PowerFlags;
  ClassHolds := Node^.PowerClassHolds;
  DropLock;
  if RuntimePowerKeptUpByOption(Node) then
  begin
    if RuntimeOff then
      AppendText(Text, Capacity, 'kept up: power.runtime=off')
    else
      AppendText(Text, Capacity, 'kept up: power.runtime.on');
    Exit;
  end;
  if (Flags and PowerFlagListed) = 0 then
  begin
    AppendText(Text, Capacity, 'its bus does not manage its power');
    Exit;
  end;
  if Rec.DisableDepth > 0 then
  begin
    AppendText(Text, Capacity, 'not enabled');
    if (Flags and PowerFlagDriverTakesPart) = 0 then
      AppendText(Text, Capacity, ': its driver does not take part');
    Exit;
  end;
  if (Rec.UsageCount <= 0) and (Rec.ActiveChildren <= 0) then
  begin
    if Rec.Allowed then
      AppendText(Text, Capacity, 'nothing holds it: may power down when idle')
    else
      AppendText(Text, Capacity, 'nothing holds it, but idle power-down is forbidden ("on")');
    Exit;
  end;
  AppendDecimalText(Text, Capacity, QWord(Rec.UsageCount));
  if Rec.UsageCount = 1 then
    AppendText(Text, Capacity, ' hold: ')
  else
    AppendText(Text, Capacity, ' holds: ');
  First := True;
  if ClassHolds > 0 then
  begin
    Part('');
    AppendDecimalText(Text, Capacity, QWord(ClassHolds));
    AppendText(Text, Capacity, ' by its classes (open, up, lit, playing)');
  end;
  if (Flags and PowerFlagBindHold) <> 0 then
    Part('the bus''s until its driver takes part');
  if (Flags and PowerFlagSleepHold) <> 0 then
    Part('system sleep');
  if (Flags and PowerFlagStopHold) <> 0 then
    Part('its driver''s stop');
  if (Flags and PowerFlagRecovering) <> 0 then
    Part('a restart after a failed resume');
  if First then
    Part('its driver''s');
  if Rec.ActiveChildren > 0 then
  begin
    AppendText(Text, Capacity, '; ');
    AppendDecimalText(Text, Capacity, QWord(Rec.ActiveChildren));
    if Rec.ActiveChildren = 1 then
      AppendText(Text, Capacity, ' child active')
    else
      AppendText(Text, Capacity, ' children active');
  end;
  if not Rec.Allowed then
    AppendText(Text, Capacity, '; idle power-down forbidden ("on")');
end;

procedure DescribeRuntimePower(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
var
  Rec: TRuntimePowerRecord;
  Bus: Integer;
  State: array[0..15] of Char;
begin
  Text[0] := #0;
  ReadRuntimePowerRecord(Node, Rec);
  if Rec.DisableDepth > 0 then
  begin
    if (Node^.PowerFlags and PowerFlagListed) = 0 then
      Exit;
    AppendText(Text, Capacity, 'off, ');
  end;
  AppendText(Text, Capacity, RuntimePowerStatusName(Rec.Status));
  Bus := BusOf(Node);
  if (Bus >= 0) and Assigned(Buses[Bus].DescribeState) and
     Buses[Bus].DescribeState(Node, @State[0], SizeOf(State)) then
  begin
    AppendText(Text, Capacity, ' ');
    AppendText(Text, Capacity, @State[0]);
  end;
  if Rec.Failed then
    AppendText(Text, Capacity, ', failed');
  AppendText(Text, Capacity, ', ');
  AppendDecimalText(Text, Capacity, QWord(Rec.UsageCount));
  if Rec.UsageCount = 1 then
    AppendText(Text, Capacity, ' hold')
  else
    AppendText(Text, Capacity, ' holds');
  if Rec.ActiveChildren > 0 then
  begin
    AppendText(Text, Capacity, ', ');
    AppendDecimalText(Text, Capacity, QWord(Rec.ActiveChildren));
    AppendText(Text, Capacity, ' up below');
  end;
  if Rec.Allowed then
    AppendText(Text, Capacity, ', auto')
  else
    AppendText(Text, Capacity, ', on');
  if Rec.UseDelay then
  begin
    AppendText(Text, Capacity, ', ');
    if Rec.DelayMilliseconds < 0 then
      AppendText(Text, Capacity, 'never')
    else
    begin
      AppendDecimalText(Text, Capacity, QWord(Rec.DelayMilliseconds));
      AppendText(Text, Capacity, ' ms');
    end;
  end;
end;

end.
