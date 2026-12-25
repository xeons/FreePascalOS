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
  The recovery ladder (migration phase 9; docs/architecture/driver-
  framework-recovery.md, "Recovery"): a device whose driver failed is
  fenced, its driver stopped and what it took reclaimed, the hardware
  reset, the driver started again and the held requests let through,
  without anyone doing anything; a device that keeps failing is
  disabled until reboot, fenced, and reported.

  A failure is reported with ReportDeviceFailure (by a driver, the
  request watchdog, a health reporter whose own recovery did not hold,
  the device manager's deadlines, the fault handler's recovery points,
  PCI Express error recovery, fault injection), from passive or
  dispatch level, never from an interrupt handler: it is queued and the
  ladder runs on the recovery thread, at passive level, one device at a
  time. Reports for a device already queued or in recovery are counted
  and coalesced.

  For each, the budget (Io.RecoveryPolicy: 3 recoveries in 10 minutes,
  1 s, 2 s and 4 s before each) decides:

  - within it: the health reporters' dumps of the node are taken (a
    failure the framework found: the driver is still in a state to be
    called), then the restart (Io.DeviceStopping.RecoverNodeByRestart):
    what depends on the node stopped, the node's class devices held,
    its registers on the fence page, its lost requests given back to
    be sent again, its driver stopped within a short deadline, the
    function fenced (bus mastering, the IOMMU's blocking domain), the
    driver's removal and the ledger's reclaim, the bus's reset (the
    function's first, the bus's after a recovery that did not hold),
    and the driver started again, its class devices claimed back;
  - past it, or when its driver cannot stop or did not return: the
    device is disabled for good this boot (failed, held so that nothing
    starts it, fenced) and reported: the log, the device events
    (failure detected, recovery step) and its properties, which Device
    Manager and devices show.

  Buses register what their reset is (RegisterBusRecovery: PCI's
  function and bus resets here, USB's port reset by usb-core) and which
  node a failure of a node is recovered at (an interface's at its USB
  device, as Linux's usb_reset_device does every interface's
  pre_reset). Devices joined by a partner link are recovered with it.

  A failure that may have damaged the driver's data (a fault in its
  code, a request that hung) has a fresh copy of its module loaded
  (migration phase 7, Modules.Unload): every device of the module moves
  to the fresh copy (their requests held), the failed one with its
  reset, and the old copy is unloaded. A call into the driver that never
  returned no longer disables the node at once: the node is fenced and
  left by its driver without a call into it, the fresh copy starts it,
  and the old copy is kept loaded (hung) until that call returns. A
  built-in driver is started again as it is.

  The node the system volume is on is never disabled past its budget:
  without it the system cannot load a program, so its recovery goes on
  (each attempt after the longest delay, with the bus's reset).
}
unit Io.DeviceRecovery;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.DeviceStopping,
  Io.RecoveryPolicy;

type
  { Resets Node's hardware with Strength (the bus's own choice of
    method); False if it could not. Says what it did in Text. }
  TBusResetRoutine = function(Node: PDeviceNode; Strength: TRecoveryResetKind; Text: PChar;
    Capacity: PtrUInt): Boolean;
  { The node a failure of Node is recovered at (Node itself if nil). }
  TBusRecoveryTarget = function(Node: PDeviceNode): PDeviceNode;
  { Health reporters' part (Io.HealthReporters): the node's dumps before
    the ladder; the outcome after it. }
  TRecoveryDumpRoutine = procedure(Node: PDeviceNode; Why: PChar);
  TRecoveryOutcomeRoutine = procedure(Node: PDeviceNode; Recovered: Boolean);

  TNodeRecoverySummary = record
    Total: LongWord;
    Succeeded: LongWord;
    InWindow: LongInt;
    GaveUp: Boolean;
    InProgress: Boolean;
    LastFailure: TDeviceFailureKind;
    LastFailureTime: QWord;
  end;

{ At start, after the device manager and Io.DeviceStopping. }
procedure InitializeDeviceRecovery;
{ The recovery thread (when threads may be created). }
procedure StartDeviceRecovery;
{ Node's device failed (Text: what was seen, may be nil). Passive or
  dispatch level, never in an interrupt handler. }
procedure ReportDeviceFailure(Node: PDeviceNode; Kind: TDeviceFailureKind; Text: PChar);
procedure RegisterBusRecovery(Bus: LongWord; Target: TBusRecoveryTarget; Reset: TBusResetRoutine);
procedure SetRecoveryHealthRoutines(Dump: TRecoveryDumpRoutine; Outcome: TRecoveryOutcomeRoutine);

type
  { Modules.Unload's: Node (its driver a module's) recovered on a fresh
    copy of its module (Hung: a call into its driver never returned, so
    nothing of that copy is called for Node). False if it does not
    apply (a built-in driver, a library others link against): the
    ladder restarts the node as it is. }
  TFreshModuleRecovery = function(Node: PDeviceNode; Hung: Boolean; Reset: TRecoveryResetRoutine;
    Context: Pointer; Reason: PChar; Capacity: PtrUInt; out Outcome: TRecoveryRestartOutcome): Boolean;

procedure SetFreshModuleRecovery(Routine: TFreshModuleRecovery);
{ False if Node never failed. }
function DescribeNodeRecovery(Node: PDeviceNode; out Summary: TNodeRecoverySummary): Boolean;
{ Recovery gave up on Node (disabled until reboot). }
function NodeRecoveryGaveUp(Node: PDeviceNode): Boolean;
{ For the tests: recoveries done, given up. }
procedure CountRecoveries(out Recovered, GaveUp, Failed: LongWord);
{ ControlDevicesAction's DeviceActionReset (devices reset DEVICE
  --kind=KIND): the impact is a restart's (computed as one); then the
  ladder's restart with that reset, by hand: not counted against the
  node's budget, refused while its recovery runs or after it gave up.
  Passive level. }
function RunDeviceResetAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Processes.Thread,
  Debug.Output,
  Io.TextBuffers,
  Io.DeviceEvents,
  Io.DeviceManager,
  Io.DriverCalls,
  Io.PciBus,
  Io.PciReset,
  Io.PciErrorRecovery,
  Io.Pci,
  Kernel.RecoveryPoints,
  Modules.Loader;

const
  PendingCapacity = 32;
  ReasonLength = 96;
  MaximumBuses = 8;
  RecoveryThreadPriority = 18;
  { AML (a reset's _RST) needs room. }
  RecoveryThreadStackBytes = 128 * 1024;

type
  TPendingFailure = record
    NodeId: QWord;
    Kind: TDeviceFailureKind;
    Text: array[0..DeviceEventTextLength - 1] of Char;
  end;

  TNodeRecovery = record
    Budget: TRecoveryBudget;
    { Queued, or being recovered: more reports are only counted. }
    Queued: Boolean;
    InProgress: Boolean;
    Coalesced: LongWord;
    LastFailure: TDeviceFailureKind;
    LastFailureTime: QWord;
  end;
  PNodeRecovery = ^TNodeRecovery;

  TBusRecovery = record
    Bus: LongWord;
    Target: TBusRecoveryTarget;
    Reset: TBusResetRoutine;
  end;

  TResetContext = record
    Strength: TRecoveryResetKind;
    Text: array[0..ReasonLength - 1] of Char;
    Done: Boolean;
  end;
  PResetContext = ^TResetContext;

var
  QueueLock: TSpinLock;
  Pending: array[0..PendingCapacity - 1] of TPendingFailure;
  PendingStart: LongInt;
  PendingCount: LongInt;
  PendingDropped: LongWord;
  Wake: TEvent;
  Records: array[0..MaximumDeviceNodes] of PNodeRecovery;
  Buses: array[0..MaximumBuses - 1] of TBusRecovery;
  BusCount: LongInt;
  DumpRoutine: TRecoveryDumpRoutine;
  OutcomeRoutine: TRecoveryOutcomeRoutine;
  Started: Boolean;
  RecoveredCount: LongWord;
  GaveUpCount: LongWord;
  FailedCount: LongWord;

{ --- Records ------------------------------------------------------------------- }

function NodeIndex(Node: PDeviceNode): LongInt;
begin
  if (Node = nil) or (Node^.Id > MaximumDeviceNodes) then
    Exit(-1);
  Result := LongInt(Node^.Id);
end;

{ Passive level. }
function RecordOf(Node: PDeviceNode): PNodeRecovery;
var
  Index: LongInt;
  Previous: TLedgerOwner;
begin
  Result := nil;
  Index := NodeIndex(Node);
  if Index < 0 then
    Exit;
  if Records[Index] = nil then
  begin
    Previous := EnterLedgerOwner(LedgerOwnerKernel);
    Records[Index] := PNodeRecovery(AllocateZeroedKernelMemory(SizeOf(TNodeRecovery)));
    LeaveLedgerOwner(Previous);
    if Records[Index] <> nil then
      ResetRecoveryBudget(Records[Index]^.Budget);
  end;
  Result := Records[Index];
end;

{ --- Saying it ------------------------------------------------------------- }

procedure BeginNodeLine(Node: PDeviceNode);
begin
  DebugBeginMessage;
  DebugWriteTag('recovery');
  DebugWrite(@Node^.Location[0]);
  if Node^.Driver <> nil then
  begin
    DebugWrite(' (');
    DebugWrite(Node^.Driver^.Name);
    DebugWrite(')');
  end;
  DebugWrite(': ');
end;

procedure SayNode(Node: PDeviceNode; Text: PChar; More: PChar);
begin
  BeginNodeLine(Node);
  DebugWrite(Text);
  if More <> nil then
    DebugWrite(More);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure PostStep(Node: PDeviceNode; Kind: LongWord; Text: PChar);
var
  DriverName: PChar;
begin
  DriverName := nil;
  if Node^.Driver <> nil then
    DriverName := Node^.Driver^.Name;
  PostDeviceEvent(Node, Kind, DriverName, Text);
end;

procedure SetStateProperty(Node: PDeviceNode; Text: PChar);
var
  Item: PNodeRecovery;
begin
  Item := RecordOf(Node);
  LockDeviceTree;
  SetNodeTextProperty(Node, 'recovery.state', Text);
  if Item <> nil then
  begin
    SetNodeIntegerProperty(Node, 'recovery.count', Item^.Budget.Total);
    SetNodeIntegerProperty(Node, 'recovery.recovered', Item^.Budget.Succeeded);
    SetNodeIntegerProperty(Node, 'recovery.in-window', Item^.Budget.Count);
  end;
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  PostStep(Node, DeviceEventPropertyChanged, 'recovery.state');
end;

{ --- Buses ----------------------------------------------------------------- }

function BusOf(Node: PDeviceNode): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to BusCount - 1 do
    if Buses[Index].Bus = Node^.Bus then
      Exit(Index);
  Result := -1;
end;

function TargetOf(Node: PDeviceNode): PDeviceNode;
var
  Index: LongInt;
begin
  Result := Node;
  Index := BusOf(Node);
  if (Index >= 0) and Assigned(Buses[Index].Target) then
  begin
    Result := Buses[Index].Target(Node);
    if Result = nil then
      Result := Node;
  end;
end;

procedure RegisterBusRecovery(Bus: LongWord; Target: TBusRecoveryTarget; Reset: TBusResetRoutine);
begin
  if BusCount >= MaximumBuses then
    Exit;
  Buses[BusCount].Bus := Bus;
  Buses[BusCount].Target := Target;
  Buses[BusCount].Reset := Reset;
  Inc(BusCount);
end;

{ The ladder's reset step (Io.DeviceStopping calls it with the node
  stopped and fenced). }
function ResetForRecovery(Node: PDeviceNode; Context: Pointer): Boolean;
var
  Reset: PResetContext;
  Index: LongInt;
begin
  Reset := PResetContext(Context);
  Reset^.Text[0] := #0;
  Result := True;
  Index := BusOf(Node);
  if (Index < 0) or not Assigned(Buses[Index].Reset) then
  begin
    CopyText(@Reset^.Text[0], 'no reset on its bus', SizeOf(Reset^.Text));
    Exit;
  end;
  Reset^.Done := Buses[Index].Reset(Node, Reset^.Strength, @Reset^.Text[0], SizeOf(Reset^.Text));
  { A reset that did not work does not stop the restart: the driver's
    start finds out whether the device answers. }
end;

{ PCI's: the function's reset methods (Io.PciReset). }
function ResetPciNode(Node: PDeviceNode; Strength: TRecoveryResetKind; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Used: TPciResetMethod;
begin
  Result := False;
  if PciResetMethodsOf(Node) = [] then
  begin
    CopyText(Text, 'its function has no reset method', Capacity);
    Exit;
  end;
  Result := ResetPciFunction(Node, Strength = RecoveryResetBus, Used);
  if Result then
    CopyText(Text, 'reset by ', Capacity)
  else
    CopyText(Text, 'the reset failed: ', Capacity);
  AppendText(Text, Capacity, PciResetMethodName(Used));
end;

{ --- Reporting ---------------------------------------------------------------- }

procedure ReportDeviceFailure(Node: PDeviceNode; Kind: TDeviceFailureKind; Text: PChar);
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Index: LongInt;
begin
  if Node = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(QueueLock);
  { One queued report a node: the others are counted when it runs;
    but a driver call that never returned replaces what was queued (its
    stop must not be called while a thread is still in the driver). }
  for Index := 0 to PendingCount - 1 do
  begin
    Slot := (PendingStart + Index) mod PendingCapacity;
    if Pending[Slot].NodeId = Node^.Id then
    begin
      if (Pending[Slot].Kind <> Kind) and not FailureAllowsStop(Kind) then
      begin
        Pending[Slot].Kind := Kind;
        if Text = nil then
          Pending[Slot].Text[0] := #0
        else
          CopyText(@Pending[Slot].Text[0], Text, SizeOf(Pending[Slot].Text));
      end;
      ReleaseSpinLock(QueueLock, PreviousLevel);
      Exit;
    end;
  end;
  if PendingCount >= PendingCapacity then
  begin
    Inc(PendingDropped);
    ReleaseSpinLock(QueueLock, PreviousLevel);
    Exit;
  end;
  Slot := (PendingStart + PendingCount) mod PendingCapacity;
  Pending[Slot].NodeId := Node^.Id;
  Pending[Slot].Kind := Kind;
  if Text = nil then
    Pending[Slot].Text[0] := #0
  else
    CopyText(@Pending[Slot].Text[0], Text, SizeOf(Pending[Slot].Text));
  Inc(PendingCount);
  ReleaseSpinLock(QueueLock, PreviousLevel);
  if Started then
    SignalEvent(Wake);
end;

function TakePending(out Item: TPendingFailure): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Result := PendingCount > 0;
  if Result then
  begin
    Item := Pending[PendingStart];
    PendingStart := (PendingStart + 1) mod PendingCapacity;
    Dec(PendingCount);
  end;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

procedure SetRecoveryHealthRoutines(Dump: TRecoveryDumpRoutine; Outcome: TRecoveryOutcomeRoutine);
begin
  DumpRoutine := Dump;
  OutcomeRoutine := Outcome;
end;

{ --- The ladder ---------------------------------------------------------------- }

procedure GiveUp(Node: PDeviceNode; Item: PNodeRecovery; Why: PChar; CallStop: Boolean);
var
  Reason: array[0..DeviceStatusTextLength - 1] of Char;
  Leaks: LongWord;
begin
  CopyText(@Reason[0], 'disabled until reboot: ', SizeOf(Reason));
  AppendText(@Reason[0], SizeOf(Reason), Why);
  SayNode(Node, @Reason[0], nil);
  Leaks := DisableFailedNode(Node, CallStop, @Reason[0]);
  if Leaks > 0 then
    SayNode(Node, 'what its driver left was reclaimed', nil);
  if Item <> nil then
    Item^.Budget.GaveUp := True;
  Inc(GaveUpCount);
  SetStateProperty(Node, @Reason[0]);
  PostStep(Node, DeviceEventRecoveryStep, 'disabled: recovery gave up');
  if Assigned(OutcomeRoutine) then
    OutcomeRoutine(Node, False);
end;

{ The failure kinds the framework found itself: the reporters' dumps
  are taken before the restart (a driver's own report took its own). }
function FrameworkFound(Kind: TDeviceFailureKind): Boolean;
begin
  Result := Kind in [DeviceFailureRequestHang, DeviceFailureDriverFault, DeviceFailureBusError,
    DeviceFailureInterruptStorm, DeviceFailureInjected];
end;

function PartnerOf(Node: PDeviceNode): PDeviceNode;
var
  Index: LongInt;
  LinkIndex: LongInt;
  Other: PDeviceNode;
begin
  Result := nil;
  LockDeviceTree;
  for Index := 0 to Node^.LinkCount - 1 do
    if (Node^.Links[Index].Kind = DeviceLinkPartner) and (Node^.Links[Index].Supplier <> nil) then
    begin
      Result := Node^.Links[Index].Supplier;
      Break;
    end;
  if Result = nil then
    for Index := 0 to DeviceNodeCount - 1 do
    begin
      Other := DeviceNodeAt(Index);
      if (Other = nil) or (Other = Node) or (Other^.State = DeviceStateRemoved) then
        Continue;
      for LinkIndex := 0 to Other^.LinkCount - 1 do
        if (Other^.Links[LinkIndex].Kind = DeviceLinkPartner) and (Other^.Links[LinkIndex].Supplier = Node) then
          Result := Other;
      if Result <> nil then
        Break;
    end;
  UnlockDeviceTree;
  if (Result <> nil) and (Result^.State <> DeviceStateStarted) then
    Result := nil;
end;

var
  FreshRecovery: TFreshModuleRecovery;

procedure SetFreshModuleRecovery(Routine: TFreshModuleRecovery);
begin
  FreshRecovery := Routine;
end;

function RestartWithReset(Node: PDeviceNode; Strength: TRecoveryResetKind; out Outcome: TRecoveryRestartOutcome;
  Reason: PChar; Capacity: PtrUInt; Fresh: Boolean = False): Boolean;
var
  Reset: TResetContext;
begin
  Reset.Strength := Strength;
  Reset.Text[0] := #0;
  Reset.Done := False;
  if Fresh and Assigned(FreshRecovery) and
     FreshRecovery(Node, False, @ResetForRecovery, @Reset, Reason, Capacity, Outcome) then
  begin
    if Reset.Text[0] <> #0 then
      SayNode(Node, @Reset.Text[0], nil);
    Exit(Outcome = RecoveryRestartRecovered);
  end;
  if Node^.State = DeviceStateFailed then
    Outcome := RecoverFailedNode(Node, @ResetForRecovery, @Reset, Reason, Capacity)
  else
    Outcome := RecoverNodeByRestart(Node, @ResetForRecovery, @Reset, Reason, Capacity);
  if Reset.Text[0] <> #0 then
    SayNode(Node, @Reset.Text[0], nil);
  Result := Outcome = RecoveryRestartRecovered;
end;

function RunDeviceResetAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;
var
  Node: PDeviceNode;
  Target: PDeviceNode;
  Item: PNodeRecovery;
  Strength: TRecoveryResetKind;
  Outcome: TRecoveryRestartOutcome;
  DryRun: Boolean;
  Flags: LongWord;
begin
  case Action.ResetKind of
    DeviceResetFunction: Strength := RecoveryResetFunction;
    DeviceResetBus: Strength := RecoveryResetBus;
    DeviceResetNone: Strength := RecoveryResetNone;
  else
    Exit(ErrorInvalidArgument);
  end;
  DryRun := (Action.Flags and DeviceActionDryRun) <> 0;
  if not DryRun and not Administrator then
    Exit(ErrorNotPermitted);
  Node := FindDeviceNode(Action.NodeId);
  if Node = nil then
    Exit(ErrorNotFound);
  Target := TargetOf(Node);
  { The impact: a restart's (always a dry run here). }
  Flags := Action.Flags;
  Action.Action := DeviceActionRestart;
  Action.Flags := Flags or DeviceActionDryRun;
  if Target^.State = DeviceStateFailed then
  begin
    { A failed node has nothing started to stop: the restart's impact
      is nil. }
    FillMemory(@Action.Reason[0], SizeOf(Action.Reason), 0);
    Action.Severity := DeviceImpactNone;
    Action.AffectedCount := 0;
    Action.UserCount := 0;
    Action.Done := 0;
    Result := ErrorNone;
  end
  else
  begin
    Action.NodeId := Target^.Id;
    Result := RunDeviceAction(Action, Administrator);
  end;
  Action.Action := DeviceActionReset;
  Action.Flags := Flags;
  Action.NodeId := Node^.Id;
  if (Result <> ErrorNone) or DryRun or (Action.Severity = DeviceImpactRefused) or
     ((Action.Severity = DeviceImpactForcedOnly) and ((Flags and DeviceActionForce) = 0)) then
    Exit;
  Item := RecordOf(Target);
  if (Item = nil) or Item^.InProgress or Item^.Budget.GaveUp then
  begin
    if (Item <> nil) and Item^.Budget.GaveUp then
      CopyText(@Action.Reason[0], 'its recovery gave up: disabled until reboot', SizeOf(Action.Reason))
    else
      CopyText(@Action.Reason[0], 'its recovery is running', SizeOf(Action.Reason));
    Action.Severity := DeviceImpactRefused;
    Exit;
  end;
  Item^.InProgress := True;
  SayNode(Target, 'a reset by hand: ', RecoveryResetKindName(Strength));
  Action.Reason[0] := #0;
  if RestartWithReset(Target, Strength, Outcome, @Action.Reason[0], SizeOf(Action.Reason)) then
  begin
    Action.Done := 1;
    if Strength = RecoveryResetNone then
      CopyText(@Action.Reason[0], 'restarted without a reset', SizeOf(Action.Reason))
    else
    begin
      CopyText(@Action.Reason[0], 'restarted around a ', SizeOf(Action.Reason));
      AppendText(@Action.Reason[0], SizeOf(Action.Reason), RecoveryResetKindName(Strength));
      AppendText(@Action.Reason[0], SizeOf(Action.Reason), ' reset');
    end;
    SayNode(Target, 'recovered', nil);
  end;
  Item^.InProgress := False;
end;

procedure Recover(var Failure: TPendingFailure);
var
  Node: PDeviceNode;
  Target: PDeviceNode;
  Partner: PDeviceNode;
  Item: PNodeRecovery;
  Decision: TRecoveryDecision;
  Outcome: TRecoveryRestartOutcome;
  PartnerOutcome: TRecoveryRestartOutcome;
  Reason: array[0..DeviceStatusTextLength - 1] of Char;
  Text: array[0..DeviceEventTextLength - 1] of Char;
  Number: TNumberText;
  Recovered: Boolean;
begin
  Node := FindDeviceNode(Failure.NodeId);
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit;
  Target := TargetOf(Node);
  Item := RecordOf(Target);
  if Item = nil then
    Exit;
  Item^.LastFailure := Failure.Kind;
  Item^.LastFailureTime := UptimeMilliseconds;
  if Item^.Budget.GaveUp then
    Exit;
  { The driver is gone already, or another one was chosen meanwhile. }
  if (Target^.Driver = nil) and (Target^.State <> DeviceStateFailed) then
    Exit;

  BeginNodeLine(Node);
  DebugWrite(DeviceFailureKindName(Failure.Kind));
  if Failure.Text[0] <> #0 then
  begin
    DebugWrite(': ');
    DebugWrite(@Failure.Text[0]);
  end;
  if Target <> Node then
  begin
    DebugWrite(' (recovered at ');
    DebugWrite(@Target^.Location[0]);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  CopyText(@Text[0], DeviceFailureKindName(Failure.Kind), SizeOf(Text));
  PostStep(Node, DeviceEventFailureDetected, @Text[0]);
  LockDeviceTree;
  SetNodeTextProperty(Target, 'recovery.last-failure', DeviceFailureKindName(Failure.Kind));
  if Failure.Text[0] <> #0 then
    SetNodeTextProperty(Target, 'recovery.last-detail', @Failure.Text[0]);
  UnlockDeviceTree;

  { A driver that did not return cannot be stopped, nor its memory freed
    under it: a fresh copy of its module takes over, the old one kept
    until the call returns. }
  if not FailureAllowsStop(Failure.Kind) then
  begin
    Item^.InProgress := True;
    Reason[0] := #0;
    if Assigned(FreshRecovery) and FreshRecovery(Target, True, nil, nil, @Reason[0], SizeOf(Reason), Outcome) then
    begin
      NoteRecoveryOutcome(Item^.Budget, Outcome = RecoveryRestartRecovered);
      Item^.InProgress := False;
      if Outcome = RecoveryRestartRecovered then
      begin
        Inc(RecoveredCount);
        SayNode(Target, 'recovered on a fresh copy of its module (the old copy is kept until its call returns)',
          nil);
        SetStateProperty(Target, 'recovered');
        PostStep(Target, DeviceEventRecoveryStep, 'recovered on a fresh module copy');
        if Assigned(OutcomeRoutine) then
          OutcomeRoutine(Target, True);
        Exit;
      end;
      Inc(FailedCount);
      SayNode(Target, 'not recovered on a fresh copy of its module: ', @Reason[0]);
      Item^.InProgress := True;
    end;
    GiveUp(Target, Item, 'its driver did not return (a built-in driver, or a fresh copy of its module did not '
      + 'start it)', False);
    Item^.InProgress := False;
    Exit;
  end;

  Decision := DecideRecovery(Item^.Budget, UptimeMilliseconds);
  { The system volume's node is not given up on: without it nothing
    loads a program, so the recovery goes on, slowly. }
  if not Decision.Proceed and NodePlanHoldsSystemVolume(Target, @Reason[0], SizeOf(Reason)) then
  begin
    SayNode(Target, 'past its recovery budget, but the system volume is on it: recovery goes on, disk ',
      @Reason[0]);
    Decision := DecideBeyondBudget(Item^.Budget);
  end;
  if not Decision.Proceed then
  begin
    Item^.InProgress := True;
    CopyText(@Reason[0], 'it failed ', SizeOf(Reason));
    AppendText(@Reason[0], SizeOf(Reason), FormatDecimal(RecoveryLimit + 1, Number));
    AppendText(@Reason[0], SizeOf(Reason), ' times in 10 minutes (last: ');
    AppendText(@Reason[0], SizeOf(Reason), DeviceFailureKindName(Failure.Kind));
    AppendText(@Reason[0], SizeOf(Reason), ')');
    GiveUp(Target, Item, @Reason[0], True);
    Item^.InProgress := False;
    Exit;
  end;

  Item^.InProgress := True;
  CopyText(@Reason[0], 'recovering: attempt ', SizeOf(Reason));
  AppendText(@Reason[0], SizeOf(Reason), FormatDecimal(Decision.Attempt, Number));
  AppendText(@Reason[0], SizeOf(Reason), ' of ');
  AppendText(@Reason[0], SizeOf(Reason), FormatDecimal(RecoveryLimit, Number));
  AppendText(@Reason[0], SizeOf(Reason), ', in ');
  AppendText(@Reason[0], SizeOf(Reason), FormatDecimal(Decision.DelayMilliseconds, Number));
  AppendText(@Reason[0], SizeOf(Reason), ' ms, ');
  AppendText(@Reason[0], SizeOf(Reason), RecoveryResetKindName(Decision.Reset));
  AppendText(@Reason[0], SizeOf(Reason), ' reset');
  SayNode(Target, @Reason[0], nil);
  SetStateProperty(Target, @Reason[0]);
  PostStep(Target, DeviceEventRecoveryStep, 'recovery begins');
  SleepMilliseconds(Decision.DelayMilliseconds);

  if FrameworkFound(Failure.Kind) and Assigned(DumpRoutine) then
    DumpRoutine(Target, DeviceFailureKindName(Failure.Kind));
  Partner := PartnerOf(Target);
  Reason[0] := #0;
  Recovered := RestartWithReset(Target, Decision.Reset, Outcome, @Reason[0], SizeOf(Reason),
    FailureWantsFreshModule(Failure.Kind));
  if Partner <> nil then
  begin
    SayNode(Partner, 'recovered with its partner ', @Target^.Location[0]);
    RestartWithReset(Partner, Decision.Reset, PartnerOutcome, @Reason[0], SizeOf(Reason));
  end;
  NoteRecoveryOutcome(Item^.Budget, Recovered);
  Item^.InProgress := False;
  if Recovered then
  begin
    Inc(RecoveredCount);
    SayNode(Target, 'recovered', nil);
    SetStateProperty(Target, 'recovered');
    PostStep(Target, DeviceEventRecoveryStep, 'recovered');
    if Assigned(OutcomeRoutine) then
      OutcomeRoutine(Target, True);
    Exit;
  end;
  Inc(FailedCount);
  case Outcome of
    RecoveryRestartRefused:
      begin
        { Its driver cannot stop (or the node is in an action that will
          not end): nothing more the ladder can do. }
        SayNode(Target, 'not recovered: ', @Reason[0]);
        SetStateProperty(Target, @Reason[0]);
        PostStep(Target, DeviceEventRecoveryStep, 'not recovered: its driver cannot stop');
      end;
    RecoveryRestartStopFailed:
      GiveUp(Target, Item, @Reason[0], False);
  else
    begin
      { It did not start again: that is the next failure. }
      SayNode(Target, 'it did not start again: ', @Reason[0]);
      PostStep(Target, DeviceEventRecoveryStep, 'it did not start again');
      ReportDeviceFailure(Target, DeviceFailureDeviceError, 'it did not start again after its recovery');
    end;
  end;
end;

procedure RunRecovery(Context: Pointer);
var
  Failure: TPendingFailure;
begin
  repeat
    WaitForEvent(Wake);
    while TakePending(Failure) do
      Recover(Failure);
  until False;
end;

{ A driver's routine that faulted, unwound at its recovery point
  (Kernel.RecoveryPoints.CallRecoverable): said at passive level, and
  reported (from dispatch level too: a deferred call's). }
procedure NoteRecoveredFault(Owner: LongWord; What: PChar; constref Point: TRecoveryPoint);
var
  Node: PDeviceNode;
  Text: array[0..63] of Char;
begin
  Node := FindDeviceNode(Owner);
  if Node = nil then
    Exit;
  if CurrentPriorityLevel = PassiveLevel then
    SayRecoveredFault(Point, @Node^.Location[0], What);
  CopyText(@Text[0], 'a fault in its ', SizeOf(Text));
  AppendText(@Text[0], SizeOf(Text), What);
  ReportDeviceFailure(Node, DeviceFailureDriverFault, @Text[0]);
end;

{ The device manager's deadlines (Io.DriverCalls). }
procedure NoteDriverCallHang(Node: PDeviceNode; What: PChar);
begin
  ReportDeviceFailure(Node, DeviceFailureCallHang, What);
end;

{ PCI Express error recovery's restart (Io.PciErrorRecovery) for the
  functions below Port whose drivers have no error routines: each is
  recovered by the ladder, its driver restarted after a bus reset. }
function RestartBelowPort(Port: PPciDevice; Frozen: Boolean): Boolean;
var
  Index: LongInt;
  Node: PDeviceNode;
  Pci: PPciDevice;
  Found: Boolean;
begin
  Found := False;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node^.State <> DeviceStateStarted) or (Node^.Bus <> DeviceBusPci) then
      Continue;
    Pci := PciOfNode(Node);
    if (Pci = nil) or ((Pci <> Port) and ((Node^.Parent = nil) or (PciOfNode(Node^.Parent) <> Port))) then
      Continue;
    if (Pci^.HeaderType and $7F) = 1 then
      Continue;
    ReportDeviceFailure(Node, DeviceFailureBusError, 'an uncorrectable PCI Express error');
    Found := True;
  end;
  { Recovered later, by the ladder. }
  Result := Found;
end;

{ --- Queries ------------------------------------------------------------------ }

function DescribeNodeRecovery(Node: PDeviceNode; out Summary: TNodeRecoverySummary): Boolean;
var
  Index: LongInt;
  Item: PNodeRecovery;
begin
  FillMemory(@Summary, SizeOf(Summary), 0);
  Index := NodeIndex(Node);
  Result := (Index >= 0) and (Records[Index] <> nil);
  if not Result then
    Exit;
  Item := Records[Index];
  Summary.Total := Item^.Budget.Total;
  Summary.Succeeded := Item^.Budget.Succeeded;
  Summary.InWindow := RecoveriesInWindow(Item^.Budget, UptimeMilliseconds);
  Summary.GaveUp := Item^.Budget.GaveUp;
  Summary.InProgress := Item^.InProgress;
  Summary.LastFailure := Item^.LastFailure;
  Summary.LastFailureTime := Item^.LastFailureTime;
end;

function NodeRecoveryGaveUp(Node: PDeviceNode): Boolean;
var
  Index: LongInt;
begin
  Index := NodeIndex(Node);
  Result := (Index >= 0) and (Records[Index] <> nil) and Records[Index]^.Budget.GaveUp;
end;

procedure CountRecoveries(out Recovered, GaveUp, Failed: LongWord);
begin
  Recovered := RecoveredCount;
  GaveUp := GaveUpCount;
  Failed := FailedCount;
end;

procedure InitializeDeviceRecovery;
begin
  InitializeSpinLock(QueueLock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  PendingStart := 0;
  PendingCount := 0;
  RegisterBusRecovery(DeviceBusPci, nil, @ResetPciNode);
  SetDriverCallWatchdog(@NoteDriverCallHang);
  SetRecoveredFaultReport(@NoteRecoveredFault);
  { Faults in modules' code survived at the device manager's and the
    frameworks' recovery points. }
  SetRecoverableCodeQuery(@IsModuleCodeAddress);
  InitializeRecoveryPoints;
  SetPciRecoveryRestart(@RestartBelowPort);
end;

procedure StartDeviceRecovery;
var
  Previous: TLedgerOwner;
begin
  if Started then
    Exit;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Started := CreateSystemThread(@RunRecovery, nil, RecoveryThreadPriority, 'DeviceRecovery', False,
    RecoveryThreadStackBytes) <> nil;
  LeaveLedgerOwner(Previous);
  if Started and (PendingCount > 0) then
    SignalEvent(Wake);
end;

end.
