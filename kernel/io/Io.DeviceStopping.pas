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
  Stopping, removing and starting a driver while the system runs
  (migration phase 3; docs/architecture/stop-and-start.md): the device
  actions of /dev/devices (ControlDevicesAction: unbind, bind, rebind,
  restart and checking mode's cycle) and the impact an action has,
  shown before it is done.

  An action on a node first finds what it affects: the nodes below it
  and the consumers of each (device links, not weak ones), as far as
  they go. Each started one must have a driver that can stop
  (StopDevice and RemoveDevice), or the action is refused with that
  driver's reason. A bus driver with DriverFlagRemovesChildren (xHCI)
  takes its children away itself, as if unplugged: they need not stop.
  The users of the class devices (Io.DeviceClassHolds: volumes, the
  system volume above all, open disks, network interfaces) set the
  severity: an action that would hold or fail the system volume is
  done only when forced.

  Doing it: the dependents stop first (the latest started first, never
  before what depends on them), then the node. A stop is:

  1. the class devices are held (a restart or a rebind: requests wait)
     or failed (an unbind), and the requests in the driver drained;
  2. the driver's StopDevice, within the deadline (Io.DriverCalls): its
     hardware quiet, interrupts disconnected, DMA stopped;
  3. bus mastering off at the PCI function and, when the IOMMU
     translates it, its group put in the blocking domain (fenced) until
     a driver starts it again;
  4. the driver's RemoveDevice, within the deadline: it frees what it
     took. The resource ledger is checked at once: what is left is a
     leak, logged and counted, and released by the kernel where it can
     be (Io.LedgerReclaim); its power handlers are dropped.

  A driver that misses a deadline, or answers that it could not stop,
  leaves its node failed with what it holds (nothing is reclaimed: the
  driver may still use it); the action ends there. Then a restart or a
  rebind starts the node again (the chosen driver; for a rebind the one
  named), and its dependents after it; an unbind leaves the node
  unbound (the device manager leaves it alone until it is bound again)
  and its dependents waiting for it.

  One action at a time; at passive level, never at interrupt level.
}
unit Io.DeviceStopping;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes;

{ At start, after the device manager. }
procedure InitializeDeviceStopping;
{ Node's driver can stop (and so the node can be unbound, rebound,
  restarted). }
function NodeCanStop(Node: PDeviceNode): Boolean;
{ Why Node's driver cannot stop (nil if it can). }
function NodeStopRefusal(Node: PDeviceNode): PChar;
{ ControlDevicesAction: computes Action's impact and, unless it is a
  dry run or the impact refuses it, does it. Administrator decides
  whether anything is done (a dry run is anyone's). An Error* code. }
function RunDeviceAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.Pci,
  Io.DmaRemapping,
  Io.ResourceLedger,
  Io.LedgerReports,
  Io.LedgerReclaim,
  Io.PowerManagement,
  Io.DeviceManager,
  Io.DeviceEvents,
  Io.DeviceClassHolds,
  Io.DriverCalls,
  Io.BlockDeviceHolds,
  Io.NetworkAdapters,
  Io.InputClassHolds,
  Debug.Output;

const
  MaximumPlanNodes = 128;
  GenericRefusal = 'its driver cannot stop yet (migration phase 3 converts drivers one by one)';

type
  TPlanNode = record
    Node: PDeviceNode;
    Relation: LongWord;
    { Taken away by a bus driver that removes its children (not stopped
      by the plan). }
    ByBus: Boolean;
    { Started now: the plan stops it. }
    Stops: Boolean;
    Stopped: Boolean;
    { Its driver, for starting it again. }
    Driver: PDriverDescription;
  end;

  TActionPlan = record
    Count: LongInt;
    Overflow: Boolean;
    Nodes: array[0..MaximumPlanNodes - 1] of TPlanNode;
    StopOrder: array[0..MaximumPlanNodes - 1] of LongInt;
    StopCount: LongInt;
  end;
  PActionPlan = ^TActionPlan;

var
  ActionLock: TMutex;
  Plan: PActionPlan;
  FencedNodes: array[0..63] of QWord;

function NodeCanStop(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Driver <> nil) and Assigned(Node^.Driver^.StopDevice) and
    Assigned(Node^.Driver^.RemoveDevice) and
    (not Assigned(Node^.Driver^.NodeStopRefusal) or (Node^.Driver^.NodeStopRefusal(Node) = nil));
end;

function NodeStopRefusal(Node: PDeviceNode): PChar;
begin
  Result := nil;
  if (Node = nil) or (Node^.Driver = nil) or NodeCanStop(Node) then
    Exit;
  if Assigned(Node^.Driver^.StopDevice) and Assigned(Node^.Driver^.NodeStopRefusal) then
    Result := Node^.Driver^.NodeStopRefusal(Node);
  if Result <> nil then
    Exit;
  Result := Node^.Driver^.StopRefusal;
  if Result = nil then
    Result := GenericRefusal;
end;

{ --- Fencing ---------------------------------------------------------------- }

function PciOf(Node: PDeviceNode): PPciDevice;
begin
  Result := nil;
  if (Node <> nil) and (Node^.Bus = DeviceBusPci) then
    Result := PPciDevice(Node^.BusDevice);
end;

procedure RememberFenced(Id: QWord);
var
  Index: Integer;
begin
  for Index := 0 to High(FencedNodes) do
    if FencedNodes[Index] = 0 then
    begin
      FencedNodes[Index] := Id;
      Exit;
    end;
end;

{ Bus mastering off; the IOMMU's blocking domain when it translates. }
{ Another started PCI node shares Pci's IOMMU group: fencing the group
  would cut its DMA too. }
function GroupHasOtherStarted(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Index: LongInt;
  Other: PDeviceNode;
  Group: Integer;
begin
  Result := False;
  Group := DmaRemapGroupOf(DmaRemapDeviceOf(Pci));
  if Group < 0 then
    Exit;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Other := DeviceNodeAt(Index);
    if (Other = nil) or (Other = Node) or (Other^.State <> DeviceStateStarted) or (PciOf(Other) = nil) then
      Continue;
    if DmaRemapGroupOf(DmaRemapDeviceOf(PciOf(Other))) = Group then
      Exit(True);
  end;
end;

procedure FenceNode(Node: PDeviceNode);
var
  Pci: PPciDevice;
  Command: Word;
begin
  Pci := PciOf(Node);
  if Pci = nil then
    Exit;
  Command := PciRead16(Pci, PciConfigurationCommand);
  PciWrite16(Pci, PciConfigurationCommand, Command and not PciCommandBusMaster);
  { Bus mastering off is the fence for a group still in use. }
  if DmaRemapDeviceIsTranslated(DmaRemapDeviceOf(Pci)) and not GroupHasOtherStarted(Node, Pci) and
     FenceDmaDevice(Pci, 'its driver stopped') then
    RememberFenced(Node^.Id);
end;

{ The device manager's hook before a driver's start. }
procedure UnfenceBeforeStart(Node: PDeviceNode);
var
  Index: Integer;
begin
  for Index := 0 to High(FencedNodes) do
    if FencedNodes[Index] = Node^.Id then
    begin
      FencedNodes[Index] := 0;
      UnfenceDmaDevice(PciOf(Node));
    end;
end;

{ --- The plan ----------------------------------------------------------------- }

function PlanIndexOf(Node: PDeviceNode): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Plan^.Count - 1 do
    if Plan^.Nodes[Index].Node = Node then
      Exit(Index);
  Result := -1;
end;

procedure AddToPlan(Node: PDeviceNode; Relation: LongWord; ByBus: Boolean);
var
  Item: ^TPlanNode;
begin
  if PlanIndexOf(Node) >= 0 then
    Exit;
  if Plan^.Count = MaximumPlanNodes then
  begin
    Plan^.Overflow := True;
    Exit;
  end;
  Item := @Plan^.Nodes[Plan^.Count];
  Item^.Node := Node;
  Item^.Relation := Relation;
  Item^.ByBus := ByBus;
  Item^.Stops := (not ByBus) and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil);
  Item^.Stopped := False;
  Item^.Driver := Node^.Driver;
  Inc(Plan^.Count);
end;

{ True if Consumer depends on Supplier through a link the plan follows. }
function LinksTo(Consumer, Supplier: PDeviceNode): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Consumer^.LinkCount - 1 do
    if (Consumer^.Links[Index].Supplier = Supplier) and
       ((Consumer^.Links[Index].Flags and (DeviceLinkDroppedCycle or DeviceLinkWeak)) = 0) and
       (Consumer^.Links[Index].Kind <> DeviceLinkParent) then
      Exit(True);
  Result := False;
end;

{ The target, what is below it and the consumers of each, transitively. }
procedure BuildPlan(Target: PDeviceNode);
var
  Next: LongInt;
  Item: PDeviceNode;
  Index: LongInt;
  Other: PDeviceNode;
  RemovedByBus: Boolean;
begin
  FillMemory(Plan, SizeOf(TActionPlan), 0);
  LockDeviceTree;
  AddToPlan(Target, DeviceAffectedTarget, False);
  Next := 0;
  while Next < Plan^.Count do
  begin
    Item := Plan^.Nodes[Next].Node;
    { A bus that removes its children takes them (and what is below
      them) away itself; a node taken away by a bus goes with it. }
    RemovedByBus := Plan^.Nodes[Next].ByBus or
      ((Item^.Driver <> nil) and ((Item^.Driver^.Flags and DriverFlagRemovesChildren) <> 0));
    for Index := 0 to DeviceNodeCount - 1 do
    begin
      Other := DeviceNodeAt(Index);
      if (Other = nil) or (Other = Item) or (Other^.State = DeviceStateRemoved) then
        Continue;
      if Other^.Parent = Item then
        AddToPlan(Other, DeviceAffectedChild, RemovedByBus)
      else if LinksTo(Other, Item) then
        AddToPlan(Other, DeviceAffectedConsumer, False);
    end;
    Inc(Next);
  end;
  UnlockDeviceTree;
end;

{ True if Item has a dependent in the plan that stops and has not been
  ordered yet. }
function HasPendingDependent(Item: LongInt; constref Ordered: array of Boolean): Boolean;
var
  Index: LongInt;
  Node: PDeviceNode;
  Other: PDeviceNode;
begin
  Node := Plan^.Nodes[Item].Node;
  for Index := 0 to Plan^.Count - 1 do
  begin
    if (Index = Item) or Ordered[Index] or not Plan^.Nodes[Index].Stops then
      Continue;
    Other := Plan^.Nodes[Index].Node;
    if NodeIsBelow(Other, Node) or LinksTo(Other, Node) then
      Exit(True);
  end;
  Result := False;
end;

{ The stop order: dependents first, the latest started first. }
procedure OrderStops;
var
  Ordered: array[0..MaximumPlanNodes - 1] of Boolean;
  Index: LongInt;
  Best: LongInt;
  Remaining: LongInt;
begin
  Remaining := 0;
  for Index := 0 to Plan^.Count - 1 do
  begin
    Ordered[Index] := not Plan^.Nodes[Index].Stops;
    if Plan^.Nodes[Index].Stops then
      Inc(Remaining);
  end;
  Plan^.StopCount := 0;
  while Remaining > 0 do
  begin
    Best := -1;
    for Index := 0 to Plan^.Count - 1 do
      if not Ordered[Index] and not HasPendingDependent(Index, Ordered) and
         ((Best < 0) or (Plan^.Nodes[Index].Node^.StartSequence > Plan^.Nodes[Best].Node^.StartSequence)) then
        Best := Index;
    if Best < 0 then
      { A cycle the device manager should have dropped: the latest. }
      for Index := 0 to Plan^.Count - 1 do
        if not Ordered[Index] and
           ((Best < 0) or (Plan^.Nodes[Index].Node^.StartSequence > Plan^.Nodes[Best].Node^.StartSequence)) then
          Best := Index;
    Ordered[Best] := True;
    Plan^.StopOrder[Plan^.StopCount] := Best;
    Inc(Plan^.StopCount);
    Dec(Remaining);
  end;
end;

{ --- The impact ------------------------------------------------------------- }

procedure SetReason(var Action: TAbiDeviceAction; Text: PChar);
begin
  CopyText(@Action.Reason[0], Text, SizeOf(Action.Reason));
end;

procedure AppendReason(var Action: TAbiDeviceAction; Text: PChar);
begin
  AppendText(@Action.Reason[0], SizeOf(Action.Reason), Text);
end;

procedure RaiseSeverity(var Action: TAbiDeviceAction; Severity: LongWord);
begin
  if Severity > Action.Severity then
    Action.Severity := Severity;
end;

{ Fills the affected list and the users, and the severity. }
procedure ComputeImpact(var Action: TAbiDeviceAction; Holds: Boolean);
var
  Index: LongInt;
  Item: ^TPlanNode;
  Entry: PAbiDeviceAffected;
  Users: array[0..DeviceActionMaximumUsers - 1] of TAbiDeviceUser;
  Found: LongInt;
  User: LongInt;
begin
  Action.Severity := DeviceImpactNone;
  Action.AffectedCount := 0;
  Action.UserCount := 0;
  if Plan^.Count > 1 then
    RaiseSeverity(Action, DeviceImpactNotice);
  for Index := 0 to Plan^.Count - 1 do
  begin
    Item := @Plan^.Nodes[Index];
    if Action.AffectedCount < DeviceActionMaximumAffected then
    begin
      Entry := @Action.Affected[Action.AffectedCount];
      Entry^.NodeId := Item^.Node^.Id;
      Entry^.Relation := Item^.Relation;
      Entry^.State := Item^.Node^.State;
      Entry^.CanStop := Ord(Item^.ByBus or not Item^.Stops or NodeCanStop(Item^.Node));
      CopyText(@Entry^.Location[0], @Item^.Node^.Location[0], SizeOf(Entry^.Location));
      if Item^.Node^.Driver <> nil then
        CopyText(@Entry^.Driver[0], Item^.Node^.Driver^.Name, SizeOf(Entry^.Driver))
      else
        Entry^.Driver[0] := #0;
      Inc(Action.AffectedCount);
    end;
    if Item^.Stops and not NodeCanStop(Item^.Node) then
    begin
      if Action.Severity < DeviceImpactRefused then
      begin
        SetReason(Action, @Item^.Node^.Location[0]);
        AppendReason(Action, ' (');
        AppendReason(Action, Item^.Node^.Driver^.Name);
        AppendReason(Action, '): ');
        AppendReason(Action, NodeStopRefusal(Item^.Node));
      end;
      RaiseSeverity(Action, DeviceImpactRefused);
    end;
    if not Item^.Stops and not Item^.ByBus and (Index > 0) then
      Continue;
    Found := DescribeClassUsersOfNode(LongWord(Item^.Node^.Id), @Users[0], Length(Users));
    for User := 0 to Found - 1 do
    begin
      if Holds then
        Users[User].Effect := DeviceUserHeld
      else
        Users[User].Effect := DeviceUserFailed;
      if Item^.ByBus then
        Users[User].Effect := DeviceUserRemoved;
      if Users[User].Kind = DeviceUserSystemVolume then
      begin
        if Action.Severity < DeviceImpactForcedOnly then
        begin
          SetReason(Action, 'the system volume is on ');
          AppendReason(Action, @Users[User].Name[0]);
          AppendReason(Action, ' (');
          AppendReason(Action, @Item^.Node^.Location[0]);
          AppendReason(Action, '): only with --force');
        end;
        RaiseSeverity(Action, DeviceImpactForcedOnly);
      end
      else
        RaiseSeverity(Action, DeviceImpactWarning);
      if Action.UserCount < DeviceActionMaximumUsers then
      begin
        Action.Users[Action.UserCount] := Users[User];
        Inc(Action.UserCount);
      end;
    end;
  end;
  if Plan^.Overflow then
  begin
    SetReason(Action, 'it affects more devices than one action handles');
    RaiseSeverity(Action, DeviceImpactRefused);
  end;
end;

{ --- Stopping one node ----------------------------------------------------- }

function CallStop(Node: PDeviceNode; Argument: PtrInt): Boolean;
begin
  Result := Node^.Driver^.StopDevice(Node, TDeviceStopReason(Argument));
end;

function CallRemove(Node: PDeviceNode; Argument: PtrInt): Boolean;
begin
  Node^.Driver^.RemoveDevice(Node);
  Result := True;
end;

procedure SayNode(Node: PDeviceNode; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWrite(@Node^.Location[0]);
  if Node^.Driver <> nil then
  begin
    DebugWrite(' (');
    DebugWrite(Node^.Driver^.Name);
    DebugWrite(')');
  end;
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ Leaves Node failed (a deadline missed or a stop refused). }
procedure FailStop(Node: PDeviceNode; StatusCode: LongWord; Reason: PChar; var Action: TAbiDeviceAction);
begin
  SetDeviceNodeState(Node, DeviceStateFailed, StatusCode, Reason, DeviceEventStartFailed);
  SetReason(Action, @Node^.Location[0]);
  AppendReason(Action, ': ');
  AppendReason(Action, Reason);
  SayNode(Node, Reason);
end;

{ Stops and removes Node's driver; False (the node failed) if it could
  not. Leaks found are added to Action.Leaks. }
function StopAndRemove(Node: PDeviceNode; Reason: TDeviceStopReason; var Action: TAbiDeviceAction): Boolean;
var
  Answer: Boolean;
  Owner: LongWord;
  Left: LongWord;
  Hold: TClassHoldMode;
begin
  Result := False;
  Owner := LongWord(Node^.Id);
  Node^.StopReason := Reason;
  SetDeviceNodeState(Node, DeviceStateStopping, DeviceStatusNone, nil, 0);
  if Reason = DeviceStopUnbind then
    Hold := ClassHoldFail
  else
    Hold := ClassHoldWait;
  if not HoldClassDevicesOfNode(Owner, Hold, DriverCallDeadlineMilliseconds) then
    SayNode(Node, 'requests were still in its driver when it was told to stop');

  if not CallDriverWithDeadline(@CallStop, Node, PtrInt(Ord(Reason)), DriverCallDeadlineMilliseconds, 'stop',
     Answer) then
  begin
    FailStop(Node, DeviceStatusStopTimedOut, 'its driver did not stop in time', Action);
    Exit;
  end;
  if not Answer then
  begin
    FailStop(Node, DeviceStatusStopFailed, 'its driver could not stop it', Action);
    Exit;
  end;
  FenceNode(Node);
  Inc(Node^.StopCount);
  SetDeviceNodeState(Node, DeviceStateStopped, DeviceStatusNone, nil, DeviceEventDriverStopped);

  if not CallDriverWithDeadline(@CallRemove, Node, 0, DriverCallDeadlineMilliseconds, 'remove', Answer) then
  begin
    FailStop(Node, DeviceStatusStopTimedOut, 'its driver''s removal did not return in time', Action);
    Exit;
  end;
  UnregisterPowerHandlersOf(Owner);
  { The check after removal, at once: anything left is a leak. }
  MarkLedgerOwnerRemoved(Owner);
  Left := CheckRemovedOwner(Owner, 'its driver''s removal');
  if Left > 0 then
  begin
    Inc(Action.Leaks, Left);
    ReclaimLedgerOwner(Owner);
  end;
  Result := True;
end;

{ --- Doing the action -------------------------------------------------------- }

function ReasonFor(Index: LongInt; Kind: LongWord): TDeviceStopReason;
begin
  if Index > 0 then
    Exit(DeviceStopForSupplier);
  case Kind of
    DeviceActionUnbind: Result := DeviceStopUnbind;
    DeviceActionRebind: Result := DeviceStopRebind;
  else
    Result := DeviceStopRestart;
  end;
end;

{ Stops every node of the plan, in order; False at the first failure. }
function StopPlan(var Action: TAbiDeviceAction): Boolean;
var
  Position: LongInt;
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Position := 0 to Plan^.StopCount - 1 do
  begin
    Index := Plan^.StopOrder[Position];
    Node := Plan^.Nodes[Index].Node;
    if not StopAndRemove(Node, ReasonFor(Index, Action.Action), Action) then
      Exit(False);
    Plan^.Nodes[Index].Stopped := True;
    if Index = 0 then
    begin
      if Action.Action = DeviceActionUnbind then
        ForgetNodeDriver(Node, DeviceStateUnbound, DeviceStatusUnboundByAdministrator, 'unbound by the administrator')
      else
        ForgetNodeDriver(Node, DeviceStateStopped, DeviceStatusStoppedForRestart, 'stopped to start again');
    end
    else
      ForgetNodeDriver(Node, DeviceStateStopped, DeviceStatusStoppedForRestart, 'stopped with what it depends on');
  end;
  Result := True;
end;

{ Starts the stopped nodes again (the target only when Target), in
  the reverse of the stop order: BindDevices starts each once its
  suppliers are. }
procedure StartPlan(IncludeTarget: Boolean; Chosen: PDriverDescription);
var
  Position: LongInt;
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Position := Plan^.StopCount - 1 downto 0 do
  begin
    Index := Plan^.StopOrder[Position];
    if not Plan^.Nodes[Index].Stopped then
      Continue;
    Node := Plan^.Nodes[Index].Node;
    if Index = 0 then
    begin
      if not IncludeTarget then
        Continue;
      Node^.ChosenDriver := Chosen;
    end;
    PrepareNodeForBinding(Node);
  end;
  BindDevices;
end;

{ What no driver claimed back fails from now: once the started nodes'
  children found again later (a hub's devices) are back. }
procedure SettlePlan;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Index := 0 to Plan^.Count - 1 do
  begin
    Node := Plan^.Nodes[Index].Node;
    if Plan^.Nodes[Index].Stopped and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) and
       Assigned(Node^.Driver^.AwaitChildren) then
      Node^.Driver^.AwaitChildren(Node);
  end;
  for Index := 0 to Plan^.Count - 1 do
    if Plan^.Nodes[Index].Stopped then
      SettleClassDevicesOfNode(LongWord(Plan^.Nodes[Index].Node^.Id));
end;

function TargetStarted: Boolean;
begin
  Result := Plan^.Nodes[0].Node^.State = DeviceStateStarted;
end;

{ One restart of the plan (restart, rebind, a cycle's turn). }
function RestartOnce(var Action: TAbiDeviceAction; Chosen: PDriverDescription): Boolean;
begin
  Result := StopPlan(Action);
  if not Result then
  begin
    { What stopped before the failure starts again. }
    StartPlan(False, nil);
    SettlePlan;
    Exit;
  end;
  StartPlan(True, Chosen);
  SettlePlan;
  Result := TargetStarted;
  if not Result and (Action.Reason[0] = #0) then
  begin
    SetReason(Action, 'it did not start again: ');
    AppendReason(Action, @Plan^.Nodes[0].Node^.StatusText[0]);
  end;
end;

function DoAction(var Action: TAbiDeviceAction; Target: PDeviceNode; Chosen: PDriverDescription): Boolean;
var
  Turn: LongWord;
  Turns: LongWord;
  Kept: TAbiDeviceAction;
begin
  case Action.Action of
    DeviceActionUnbind:
      begin
        Result := StopPlan(Action);
        { The dependents wait for it. }
        StartPlan(False, nil);
        SettlePlan;
      end;
    DeviceActionBind:
      begin
        Target^.ChosenDriver := Chosen;
        Result := PrepareNodeForBinding(Target);
        if Result then
        begin
          BindDevices;
          SettleClassDevicesOfNode(LongWord(Target^.Id));
          Result := Target^.State = DeviceStateStarted;
        end;
        if not Result then
        begin
          SetReason(Action, 'it did not start: ');
          AppendReason(Action, @Target^.StatusText[0]);
        end;
      end;
    DeviceActionCycle:
      begin
        Turns := Action.Count;
        if Turns = 0 then
          Turns := 1;
        Result := True;
        Turn := 0;
        while Result and (Turn < Turns) do
        begin
          { The plan again each turn: the nodes below a bus are new. }
          Kept := Action;
          BuildPlan(Target);
          OrderStops;
          Action.AffectedCount := Kept.AffectedCount;
          Result := RestartOnce(Action, nil);
          if Result then
            Inc(Action.Cycles);
          Inc(Turn);
        end;
      end;
  else
    Result := RestartOnce(Action, Chosen);
  end;
end;

function RunDeviceAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;
var
  Target: PDeviceNode;
  Chosen: PDriverDescription;
  Holds: Boolean;
  DryRun: Boolean;
  Name: array[0..DeviceDriverNameLength] of Char;
begin
  Action.Done := 0;
  Action.Cycles := 0;
  Action.Leaks := 0;
  Action.Reason[0] := #0;
  Action.Severity := DeviceImpactNone;
  Action.AffectedCount := 0;
  Action.UserCount := 0;
  if (Action.Action < DeviceActionUnbind) or (Action.Action > DeviceActionCycle) then
    Exit(ErrorInvalidArgument);
  DryRun := (Action.Flags and DeviceActionDryRun) <> 0;
  if not DryRun and not Administrator then
    Exit(ErrorNotPermitted);
  Target := FindDeviceNode(Action.NodeId);
  if Target = nil then
    Exit(ErrorNotFound);
  Chosen := nil;
  CopyText(@Name[0], @Action.Driver[0], SizeOf(Name));
  if Name[0] <> #0 then
  begin
    Chosen := FindDeviceDriver(@Name[0]);
    if Chosen = nil then
    begin
      SetReason(Action, 'no driver of that name');
      Exit(ErrorNotFound);
    end;
  end;
  if Plan = nil then
  begin
    Plan := PActionPlan(AllocateZeroedKernelMemory(SizeOf(TActionPlan)));
    if Plan = nil then
      Exit(ErrorOutOfMemory);
  end;

  AcquireMutex(ActionLock);
  Action.Generation := DeviceTreeGeneration;
  Result := ErrorNone;
  if Action.Action = DeviceActionBind then
  begin
    if (Target^.State = DeviceStateStarted) or (Target^.State = DeviceStateStarting) or
       (Target^.State = DeviceStateStopping) then
    begin
      SetReason(Action, 'it has a driver: unbind it first, or rebind it');
      Action.Severity := DeviceImpactRefused;
    end
    else if not DryRun then
      if DoAction(Action, Target, Chosen) then
        Action.Done := 1;
    ReleaseMutex(ActionLock);
    Exit;
  end;
  if Target^.State <> DeviceStateStarted then
  begin
    SetReason(Action, 'it is not started (');
    AppendReason(Action, DeviceStateName(Target^.State));
    AppendReason(Action, ')');
    Action.Severity := DeviceImpactRefused;
    ReleaseMutex(ActionLock);
    Exit;
  end;
  BuildPlan(Target);
  OrderStops;
  Holds := Action.Action <> DeviceActionUnbind;
  ComputeImpact(Action, Holds);
  if DryRun or (Action.Severity = DeviceImpactRefused) or
     ((Action.Severity = DeviceImpactForcedOnly) and ((Action.Flags and DeviceActionForce) = 0)) then
  begin
    ReleaseMutex(ActionLock);
    Exit;
  end;
  SayNode(Target, 'an action of the administrator''s begins');
  if DoAction(Action, Target, Chosen) then
    Action.Done := 1;
  Action.Generation := DeviceTreeGeneration;
  ReleaseMutex(ActionLock);
end;

procedure InitializeDeviceStopping;
begin
  InitializeMutex(ActionLock);
  SetBeforeStartHook(@UnfenceBeforeStart);
  RegisterBlockDeviceHolds;
  RegisterNetworkAdapterHolds;
  RegisterInputClassHolds;
end;

end.
