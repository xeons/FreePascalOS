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

  An action on a node first finds what it affects (Io.DeviceStopPlanning):
  the nodes below it and the consumers of each (device links, not weak
  ones unless the consumer's driver uses the supplier now: a GPIO line
  connected through it), as far as they go. Each started one must have a driver that can stop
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
{ Node's hardware went away (a PCI hot plug link down, Linux's
  pci_stop_and_remove_bus_device): Node, what is below it and its
  consumers stop and are removed, children first, their class devices
  failed (as an unbind); a driver that cannot stop is left as it is.
  The caller marks the nodes removed after. Returns the leaks found.
  Waits for a running action at most GoingAwayLockMilliseconds (the
  action may be waiting for the caller: a USB4 host interface's stop
  ends its tunnels from its domain thread) and else leaves the drivers
  as they are, their registers reading all ones. Passive level. }
function StopNodesGoingAway(Node: PDeviceNode): LongWord;
{ A part of the composite Node went while Node ran
  (Io.DeviceComposites' thread): Node and what depends on it stop and
  are left to start again (Node waits for its part; what its class
  devices held fails when no driver takes them back). Returns the leaks
  found. Passive level. }
function StopNodesForLostPart(Node: PDeviceNode): LongWord;

type
  TRecoveryRestartOutcome = (RecoveryRestartRecovered, RecoveryRestartRefused, RecoveryRestartStopFailed,
    RecoveryRestartNotStarted);
  { The recovery ladder's reset, with Node's driver stopped and removed
    and the function fenced; False if it could not reset. }
  TRecoveryResetRoutine = function(Node: PDeviceNode; Context: Pointer): Boolean;

{ The recovery ladder's restart (Io.DeviceRecovery; docs/architecture/
  driver-framework-recovery.md, "What recovery does"): Node and what
  depends on it stop (their class devices held: requests wait), Node's
  driver is removed and what it took reclaimed, Reset runs, and the
  nodes start again, the held requests let through. Reason says why
  not, when it did not recover. Passive level. }
function RecoverNodeByRestart(Node: PDeviceNode; Reset: TRecoveryResetRoutine; Context: Pointer; Reason: PChar;
  Capacity: PtrUInt): TRecoveryRestartOutcome;
{ The ladder's restart of a node whose driver failed without being
  stopped (a fault in its start, a stop that faulted): what its driver
  took is reclaimed, the function fenced and Reset run, and the node is
  started again. Passive level. }
function RecoverFailedNode(Node: PDeviceNode; Reset: TRecoveryResetRoutine; Context: Pointer; Reason: PChar;
  Capacity: PtrUInt; Chosen: PDriverDescription = nil): TRecoveryRestartOutcome;
{ The ladder gave up on Node: with CallStop, it and what depends on it
  stop (its class devices failed, as an unbind; the dependents wait for
  it); without (its driver did not return), nothing of its driver is
  called. Node is then fenced, failed with Reason and held, so that
  nothing starts it again this boot. Returns the leaks found. Passive
  level. }
function DisableFailedNode(Node: PDeviceNode; CallStop: Boolean; Reason: PChar): LongWord;

{ --- Module changes (Modules.Unload; docs/architecture/
  driver-framework-recovery.md, "As built (phase 7)") --- }

type
  TNodeSwapOutcome = (
    NodeSwapped,
    { The new driver did not start it: the old one drives it again. }
    NodeSwapRolledBack,
    { Not done: its driver (or a dependent's) cannot stop, or the node
      is not started (Reason). Nothing changed. }
    NodeSwapRefused,
    { Its driver's stop failed: the node is failed (its recovery's). }
    NodeSwapStopFailed,
    { Neither the new driver nor the old one started it again. }
    NodeSwapNotStarted);

{ Node or what stops with it holds the system volume (its disk's name in
  Disk). }
function NodePlanHoldsSystemVolume(Node: PDeviceNode; Disk: PChar; Capacity: PtrUInt): Boolean;
{ Node and what depends on it stop, their class devices held (requests
  wait, a sound stream pauses), and Node starts with New, Reset run
  between (nil: none); if New does not start it, Old does (rolled back).
  A failed node (not held) is started with New the same way, as its
  recovery. The held requests are let through once it runs. Passive
  level. }
function SwapNodeDriver(Node: PDeviceNode; New, Old: PDriverDescription; Reset: TRecoveryResetRoutine;
  Context: Pointer; Reason: PChar; Capacity: PtrUInt): TNodeSwapOutcome;
{ Node's driver goes (its module is being unloaded): Node and what
  depends on it stop as at an unbind (its class devices fail), and Node
  is left without a driver (DEVICE-NO-DRIVER/MODULE-UNLOADED) until a
  module with a driver for it is loaded; its dependents wait. A node its
  driver failed on is left the same way, nothing of its driver called.
  False (Reason) if a driver of the plan cannot stop or its stop failed.
  Passive level. }
function ReleaseNodeForUnload(Node: PDeviceNode; Reason: PChar; Capacity: PtrUInt): Boolean;

implementation

uses
  Hal.PortIo,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Scheduler,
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
  Io.DeviceStopPlanning,
  Io.SubFunctions,
  Io.RuntimePower,
  Io.HealthReporters,
  Io.DeviceSleep,
  Io.PciHotplug,
  Debug.Output;

const
  { TAbiDeviceAction.Flags, the kernel's own: a restart that is its
    recovery's (the stopped node says DEVICE-STOPPED/RECOVERING). }
  ActionForRecovery = $80000000;
  { A swap's stop (DEVICE-STOPPED/SWAPPING) and an unload's
    (DEVICE-NO-DRIVER/MODULE-UNLOADED). }
  ActionForSwap = $40000000;
  ActionForUnload = $20000000;

const
  MaximumPlanNodes = 128;
  GenericRefusal = 'its driver cannot stop yet (migration phase 3 converts drivers one by one)';

type
  TActionPlan = record
    Stop: TStopPlan;
    { Per member: stopped by this action, and its driver then (for
      starting it again). }
    Stopped: array[0..MaximumStopPlanMembers - 1] of Boolean;
    Drivers: array[0..MaximumStopPlanMembers - 1] of PDriverDescription;
  end;
  PActionPlan = ^TActionPlan;

var
  ActionLock: TMutex;
  Plan: PActionPlan;
  FencedNodes: array[0..63] of QWord;

{ Ends an action: the plan is cleared before the lock is let go, so that
  no driver description of a module unloaded later stays named in it
  (Modules.References would find it and keep the module). }
procedure ReleaseActions;
begin
  if Plan <> nil then
    ZeroMemory(Plan, SizeOf(TActionPlan));
  ReleaseMutex(ActionLock);
end;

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
  if (Node^.Driver <> nil) and ((Node^.Driver^.Flags and DriverFlagScansOutAfterStop) <> 0) then
    Exit;
  Command := PciRead16(Pci, PciConfigurationCommand);
  PciWrite16(Pci, PciConfigurationCommand, Command and not PciCommandBusMaster);
  { Bus mastering off is the fence for a group still in use. }
  if DmaRemapDeviceIsTranslated(DmaRemapDeviceOf(Pci)) and not GroupHasOtherStarted(Node, Pci) and
     FenceDmaDevice(Pci, 'its driver stopped') then
    RememberFenced(Node^.Id);
end;

{ Another node that is started (or starting) claims ports First ..
  First + Length - 1 too (i8042's keyboard and mouse share 60h and 64h). }
function PortsSharedWithStarted(Node: PDeviceNode; First, Length: QWord): Boolean;
var
  Index: LongInt;
  Other: PDeviceNode;
  Resource: LongInt;
begin
  Result := False;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Other := DeviceNodeAt(Index);
    if (Other = nil) or (Other = Node) or not (Other^.State in [DeviceStateStarted, DeviceStateStarting]) then
      Continue;
    for Resource := 0 to Other^.ResourceCount - 1 do
      if (Other^.Resources[Resource].Kind = DeviceResourcePorts) and
         (Other^.Resources[Resource].Start < First + Length) and
         (First < Other^.Resources[Resource].Start + Other^.Resources[Resource].Length) then
        Exit(True);
  end;
end;

{ How many port ranges it fenced (or let through again). }
function FenceNodePorts(Node: PDeviceNode; Fenced: Boolean): LongInt;
var
  Resource: LongInt;
begin
  Result := 0;
  for Resource := 0 to Node^.ResourceCount - 1 do
    if (Node^.Resources[Resource].Kind = DeviceResourcePorts) and (Node^.Resources[Resource].Start < $10000) and
       (not Fenced or not PortsSharedWithStarted(Node, Node^.Resources[Resource].Start,
         Node^.Resources[Resource].Length)) then
    begin
      FencePortRange(Word(Node^.Resources[Resource].Start), LongWord(Node^.Resources[Resource].Length), Fenced);
      Inc(Result);
    end;
end;

{ Recovery's fence for a driver that may still run for Node (its call
  faulted, or never returned; docs/architecture/driver-framework-
  recovery.md, "Fencing"): its register mappings switched to the fence
  page, its ports (those no started node shares) read all ones, and bus
  client calls made as its node fail. }
procedure FenceStaleDriver(Node: PDeviceNode);
var
  Ranges: LongInt;
begin
  Node^.Fenced := True;
  FenceLedgerDeviceMemory(LongWord(Node^.Id));
  Ranges := FenceNodePorts(Node, True);
  DebugBeginMessage;
  DebugWriteTag('recovery');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': fenced: its bus calls fail');
  if Ranges > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Ranges);
    DebugWrite(' port ranges read all ones');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The device manager's hook before a driver's start. }
procedure UnfenceBeforeStart(Node: PDeviceNode);
var
  Index: Integer;
begin
  if Node^.Fenced then
  begin
    FenceNodePorts(Node, False);
    Node^.Fenced := False;
  end;
  for Index := 0 to High(FencedNodes) do
    if FencedNodes[Index] = Node^.Id then
    begin
      FencedNodes[Index] := 0;
      UnfenceDmaDevice(PciOf(Node));
    end;
end;

{ --- The plan ----------------------------------------------------------------- }

function GraphNodeCount(Context: Pointer): LongInt;
begin
  Result := DeviceNodeCount;
end;

function GraphNodeAt(Context: Pointer; Index: LongInt): Pointer;
begin
  Result := DeviceNodeAt(Index);
end;

function GraphParentOf(Context: Pointer; Node: Pointer): Pointer;
begin
  Result := PDeviceNode(Node)^.Parent;
end;

function GraphIsGone(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := PDeviceNode(Node)^.State = DeviceStateRemoved;
end;

function GraphLinkCount(Context: Pointer; Node: Pointer): LongInt;
begin
  Result := PDeviceNode(Node)^.LinkCount;
end;

function GraphLinkAt(Context: Pointer; Node: Pointer; Index: LongInt; out Kind, Flags: LongWord): Pointer;
begin
  Kind := PDeviceNode(Node)^.Links[Index].Kind;
  Flags := PDeviceNode(Node)^.Links[Index].Flags;
  Result := PDeviceNode(Node)^.Links[Index].Supplier;
end;

function GraphRemovesChildren(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := (PDeviceNode(Node)^.Driver <> nil) and
    ((PDeviceNode(Node)^.Driver^.Flags and DriverFlagRemovesChildren) <> 0);
end;

function GraphIsStarted(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := (PDeviceNode(Node)^.State = DeviceStateStarted) and (PDeviceNode(Node)^.Driver <> nil);
end;

function GraphStartSequence(Context: Pointer; Node: Pointer): QWord;
begin
  Result := PDeviceNode(Node)^.StartSequence;
end;

procedure DescribeGraph(out Graph: TStopGraph);
begin
  Graph.Context := nil;
  Graph.NodeCount := @GraphNodeCount;
  Graph.NodeAt := @GraphNodeAt;
  Graph.ParentOf := @GraphParentOf;
  Graph.IsGone := @GraphIsGone;
  Graph.LinkCount := @GraphLinkCount;
  Graph.LinkAt := @GraphLinkAt;
  Graph.RemovesChildren := @GraphRemovesChildren;
  Graph.IsStarted := @GraphIsStarted;
  Graph.StartSequence := @GraphStartSequence;
end;

function PlanNode(Index: LongInt): PDeviceNode;
begin
  Result := PDeviceNode(Plan^.Stop.Members[Index].Node);
end;

{ The target, what is below it and the consumers of each, transitively,
  and the order they stop in. }
procedure BuildPlan(Target: PDeviceNode);
var
  Graph: TStopGraph;
  Index: LongInt;
begin
  DescribeGraph(Graph);
  LockDeviceTree;
  BuildStopPlan(Graph, Target, Plan^.Stop);
  OrderStopPlan(Graph, Plan^.Stop);
  UnlockDeviceTree;
  for Index := 0 to Plan^.Stop.Count - 1 do
  begin
    Plan^.Stopped[Index] := False;
    Plan^.Drivers[Index] := PlanNode(Index)^.Driver;
  end;
end;

function RelationCode(Relation: TStopRelation): LongWord;
begin
  case Relation of
    StopRelationTarget: Result := DeviceAffectedTarget;
    StopRelationChild: Result := DeviceAffectedChild;
  else
    Result := DeviceAffectedConsumer;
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
  Item: ^TStopPlanMember;
  Node: PDeviceNode;
  Entry: PAbiDeviceAffected;
  Users: array[0..DeviceActionMaximumUsers - 1] of TAbiDeviceUser;
  Found: LongInt;
  User: LongInt;
begin
  Action.Severity := DeviceImpactNone;
  Action.AffectedCount := 0;
  Action.UserCount := 0;
  if Plan^.Stop.Count > 1 then
    RaiseSeverity(Action, DeviceImpactNotice);
  for Index := 0 to Plan^.Stop.Count - 1 do
  begin
    Item := @Plan^.Stop.Members[Index];
    Node := PDeviceNode(Item^.Node);
    if Action.AffectedCount < DeviceActionMaximumAffected then
    begin
      Entry := @Action.Affected[Action.AffectedCount];
      Entry^.NodeId := Node^.Id;
      Entry^.Relation := RelationCode(Item^.Relation);
      Entry^.State := Node^.State;
      Entry^.CanStop := Ord(Item^.ByBus or not Item^.Stops or NodeCanStop(Node));
      CopyText(@Entry^.Location[0], @Node^.Location[0], SizeOf(Entry^.Location));
      if Node^.Driver <> nil then
        CopyText(@Entry^.Driver[0], Node^.Driver^.Name, SizeOf(Entry^.Driver))
      else
        Entry^.Driver[0] := #0;
      Inc(Action.AffectedCount);
    end;
    if Item^.Stops and not NodeCanStop(Node) then
    begin
      if Action.Severity < DeviceImpactRefused then
      begin
        SetReason(Action, @Node^.Location[0]);
        AppendReason(Action, ' (');
        AppendReason(Action, Node^.Driver^.Name);
        AppendReason(Action, '): ');
        AppendReason(Action, NodeStopRefusal(Node));
      end;
      RaiseSeverity(Action, DeviceImpactRefused);
    end;
    if not Item^.Stops and not Item^.ByBus and (Index > 0) then
      Continue;
    Found := DescribeClassUsersOfNode(LongWord(Node^.Id), @Users[0], Length(Users));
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
          AppendReason(Action, @Node^.Location[0]);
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
  if Plan^.Stop.Overflow then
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
  ReleaseFailedStopBinding(Node);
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
  if (Reason = DeviceStopUnbind) or (Reason = DeviceStopShutdown) then
    Hold := ClassHoldFail
  else
    Hold := ClassHoldWait;
  if not HoldClassDevicesOfNode(Owner, Hold, DriverCallDeadlineMilliseconds) then
    SayNode(Node, 'requests were still in its driver when it was told to stop');
  { The device up for its driver's stop and removal (runtime power). }
  PrepareRuntimePowerForStop(Node);
  { No health reporter's routine runs from here: its driver registers
    them again as it starts. }
  ForgetNodeHealthReporters(Node);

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
  { The bus's runtime power settings back; a hold the driver left is a
    leak. }
  if FinishRuntimePowerRemove(Node) > 0 then
    Inc(Action.Leaks);
  { Its sub-nodes (stopped first) lose the interface it handed down. }
  DetachSubFunctionNodes(Node);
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
    { Its driver is told the device goes away for good (a disk's
      shutdown notification, as Linux's sd_shutdown or nvme's). }
    DeviceActionEject: Result := DeviceStopShutdown;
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
  for Position := 0 to Plan^.Stop.StopCount - 1 do
  begin
    Index := Plan^.Stop.StopOrder[Position];
    Node := PlanNode(Index);
    { Taken away meanwhile (an I2C controller's stop removes the nodes of
      the devices on its bus after they stopped). }
    if Node^.State = DeviceStateRemoved then
      Continue;
    if not StopAndRemove(Node, ReasonFor(Index, Action.Action), Action) then
      Exit(False);
    Plan^.Stopped[Index] := True;
    if Index = 0 then
    begin
      if (Action.Flags and ActionForUnload) <> 0 then
        ForgetNodeDriver(Node, DeviceStateNoDriver, DeviceStatusNoDriverModuleUnloaded,
          'its driver''s module was unloaded')
      else if (Action.Flags and ActionForSwap) <> 0 then
        ForgetNodeDriver(Node, DeviceStateStopped, DeviceStatusStoppedForSwap,
          'stopped for its driver''s module to be replaced')
      else if Action.Action = DeviceActionUnbind then
        ForgetNodeDriver(Node, DeviceStateUnbound, DeviceStatusUnboundByAdministrator, 'unbound by the administrator')
      else if Action.Action = DeviceActionEject then
        ForgetNodeDriver(Node, DeviceStateUnbound, DeviceStatusEjected, 'safely removed: it can be unplugged now')
      else if (Action.Flags and ActionForRecovery) <> 0 then
        ForgetNodeDriver(Node, DeviceStateStopped, DeviceStatusRecovering, 'stopped for its recovery')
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
  for Position := Plan^.Stop.StopCount - 1 downto 0 do
  begin
    Index := Plan^.Stop.StopOrder[Position];
    Node := PlanNode(Index);
    { A node its bus took away when it stopped (the bus makes a new one
      as it starts) is not started again. }
    if not Plan^.Stopped[Index] or (Node^.State = DeviceStateRemoved) then
      Continue;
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
  for Index := 0 to Plan^.Stop.Count - 1 do
  begin
    Node := PlanNode(Index);
    if Plan^.Stopped[Index] and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) and
       Assigned(Node^.Driver^.AwaitChildren) then
      Node^.Driver^.AwaitChildren(Node);
  end;
  for Index := 0 to Plan^.Stop.Count - 1 do
    if Plan^.Stopped[Index] then
      SettleClassDevicesOfNode(LongWord(PlanNode(Index)^.Id));
end;

function TargetStarted: Boolean;
begin
  Result := PlanNode(0)^.State = DeviceStateStarted;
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
    AppendReason(Action, @PlanNode(0)^.StatusText[0]);
  end;
end;

function DoAction(var Action: TAbiDeviceAction; Target: PDeviceNode; Chosen: PDriverDescription): Boolean;
var
  Turn: LongWord;
  Turns: LongWord;
  Kept: TAbiDeviceAction;
  Member: LongInt;
begin
  case Action.Action of
    DeviceActionEject:
      begin
        { What its disks hold in their caches written out first (a
          stop's flush is the driver's; this one is the class's, as
          Linux's sd_sync_cache before a removal). }
        for Member := 0 to Plan^.Stop.Count - 1 do
          if not FlushClassDevicesOfNode(LongWord(PlanNode(Member)^.Id)) then
            SayNode(PlanNode(Member), 'a cache of its class devices could not be flushed');
        Result := StopPlan(Action);
        StartPlan(False, nil);
        SettlePlan;
      end;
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

{ A device a person can take out: on USB, or behind a PCI Express hot
  plug slot. }
function NodeIsRemovable(Node: PDeviceNode): Boolean;
begin
  Result := (Node^.Bus = DeviceBusUsb) or (HotplugPortAbove(PciOf(Node)) <> nil);
end;

{ An eject while a volume on its disks is mounted is refused: the
  caller unmounts it first (devices eject and the Device Manager do,
  as udisks does before its power-off). }
procedure RefuseMountedVolumes(var Action: TAbiDeviceAction);
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Action.UserCount) - 1 do
    if (Action.Users[Index].Kind = DeviceUserMountedVolume) and (Action.Severity < DeviceImpactRefused) then
    begin
      SetReason(Action, @Action.Users[Index].Text[0]);
      AppendReason(Action, ' is mounted: unmount it first');
      Action.Severity := DeviceImpactRefused;
    end;
end;

function RunDeviceAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;
var
  SlotPort: PPciDevice;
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
  if ((Action.Action < DeviceActionUnbind) or (Action.Action > DeviceActionCycle)) and
     (Action.Action <> DeviceActionEject) then
    Exit(ErrorInvalidArgument);
  Action.Flags := Action.Flags and not ActionForRecovery;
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
    ReleaseActions;
    Exit;
  end;
  if Target^.State <> DeviceStateStarted then
  begin
    SetReason(Action, 'it is not started (');
    AppendReason(Action, DeviceStateName(Target^.State));
    AppendReason(Action, ')');
    Action.Severity := DeviceImpactRefused;
    ReleaseActions;
    Exit;
  end;
  if (Action.Action = DeviceActionEject) and not NodeIsRemovable(Target) then
  begin
    SetReason(Action, 'it is not removable (built in, not behind a hot plug slot): unbind it instead');
    Action.Severity := DeviceImpactRefused;
    ReleaseActions;
    Exit;
  end;
  BuildPlan(Target);
  Holds := (Action.Action <> DeviceActionUnbind) and (Action.Action <> DeviceActionEject);
  ComputeImpact(Action, Holds);
  if Action.Action = DeviceActionEject then
    RefuseMountedVolumes(Action);
  if DryRun or (Action.Severity = DeviceImpactRefused) or
     ((Action.Severity = DeviceImpactForcedOnly) and ((Action.Flags and DeviceActionForce) = 0)) then
  begin
    ReleaseActions;
    Exit;
  end;
  SayNode(Target, 'an action of the administrator''s begins');
  if DoAction(Action, Target, Chosen) then
    Action.Done := 1;
  Action.Generation := DeviceTreeGeneration;
  SlotPort := nil;
  if (Action.Action = DeviceActionEject) and (Action.Done = 1) then
    SlotPort := HotplugPortAbove(PciOf(Target));
  ReleaseActions;
  { The slot powered off once no action runs (the rescan's lock is
    taken before an action's by the hot plug path). }
  if SlotPort <> nil then
    PowerOffHotplugSlot(SlotPort);
end;

{ Something of Node's plan still runs a driver. }
function PlanHasStarted: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Plan^.Stop.Count - 1 do
    if Plan^.Stop.Members[Index].Stops and (PlanNode(Index)^.State = DeviceStateStarted) then
      Exit(True);
  Result := False;
end;

const
  GoingAwayLockMilliseconds = 3000;
  GoingAwayLockPollMilliseconds = 20;

function AcquireActionLockForGoingAway: Boolean;
var
  Waited: QWord;
begin
  Waited := 0;
  repeat
    if TryAcquireMutex(ActionLock) then
      Exit(True);
    SleepMilliseconds(GoingAwayLockPollMilliseconds);
    Inc(Waited, GoingAwayLockPollMilliseconds);
  until Waited >= GoingAwayLockMilliseconds;
  Result := False;
end;

function StopNodesGoingAway(Node: PDeviceNode): LongWord;
var
  Action: PAbiDeviceAction;
  Previous: TLedgerOwner;
  Position: LongInt;
  Index: LongInt;
  Member: PDeviceNode;
begin
  Result := 0;
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
  if (Action <> nil) and (Plan = nil) then
    Plan := PActionPlan(AllocateZeroedKernelMemory(SizeOf(TActionPlan)));
  LeaveLedgerOwner(Previous);
  if (Action = nil) or (Plan = nil) then
  begin
    if Action <> nil then
      FreeKernelMemory(Action);
    Exit;
  end;
  if not AcquireActionLockForGoingAway then
  begin
    SayNode(Node, 'its hardware went away while an action runs: its driver is left as it is');
    FreeKernelMemory(Action);
    Exit;
  end;
  BuildPlan(Node);
  if PlanHasStarted then
  begin
    SayNode(Node, 'its hardware went away: it and what depends on it stop');
    for Position := 0 to Plan^.Stop.StopCount - 1 do
    begin
      Index := Plan^.Stop.StopOrder[Position];
      Member := PlanNode(Index);
      if (Member^.State <> DeviceStateStarted) or not NodeCanStop(Member) then
        Continue;
      if StopAndRemove(Member, DeviceStopUnbind, Action^) then
        ForgetNodeDriver(Member, DeviceStateStopped, DeviceStatusRemoved, 'its hardware went away');
    end;
    Result := Action^.Leaks;
  end;
  ReleaseActions;
  FreeKernelMemory(Action);
end;

function StopNodesForLostPart(Node: PDeviceNode): LongWord;
var
  Action: PAbiDeviceAction;
  Previous: TLedgerOwner;
begin
  Result := 0;
  if (Node = nil) or (Node^.State <> DeviceStateStarted) then
    Exit;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
  if (Action <> nil) and (Plan = nil) then
    Plan := PActionPlan(AllocateZeroedKernelMemory(SizeOf(TActionPlan)));
  LeaveLedgerOwner(Previous);
  if (Action = nil) or (Plan = nil) then
  begin
    if Action <> nil then
      FreeKernelMemory(Action);
    Exit;
  end;
  AcquireMutex(ActionLock);
  BuildPlan(Node);
  if PlanHasStarted then
  begin
    SayNode(Node, 'a part of it went: it and what depends on it stop');
    Action^.Action := DeviceActionRestart;
    if StopPlan(Action^) then
      { Bound again once the part is back: the target waits for it, what
        depends on it for the target. }
      StartPlan(True, nil)
    else
      StartPlan(False, nil);
    SettlePlan;
  end;
  Result := Action^.Leaks;
  ReleaseActions;
  FreeKernelMemory(Action);
end;

function AllocateActionAndPlan: PAbiDeviceAction;
var
  Previous: TLedgerOwner;
begin
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Result := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
  if (Result <> nil) and (Plan = nil) then
    Plan := PActionPlan(AllocateZeroedKernelMemory(SizeOf(TActionPlan)));
  LeaveLedgerOwner(Previous);
  if (Result <> nil) and (Plan = nil) then
  begin
    FreeKernelMemory(Result);
    Result := nil;
  end;
end;

{ Node's children whose start failed (an interface whose driver could
  not start while its device's transfers timed out) are started again
  with it. }
procedure RetryFailedChildren(Node: PDeviceNode);
var
  Child: PDeviceNode;
  Any: Boolean;
begin
  Any := False;
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.State = DeviceStateFailed) and (Child^.HeldStatus = 0) and PrepareNodeForBinding(Child) then
      Any := True;
    Child := Child^.NextSibling;
  end;
  if Any then
    BindDevices;
end;

function RecoverNodeByRestart(Node: PDeviceNode; Reset: TRecoveryResetRoutine; Context: Pointer; Reason: PChar;
  Capacity: PtrUInt): TRecoveryRestartOutcome;
var
  Action: PAbiDeviceAction;
begin
  Result := RecoveryRestartRefused;
  if Capacity > 0 then
    Reason[0] := #0;
  if (Node = nil) or (Node^.State <> DeviceStateStarted) then
  begin
    CopyText(Reason, 'it is not started', Capacity);
    Exit;
  end;
  if not NodeCanStop(Node) then
  begin
    CopyText(Reason, NodeStopRefusal(Node), Capacity);
    Exit;
  end;
  Action := AllocateActionAndPlan;
  if Action = nil then
  begin
    CopyText(Reason, 'out of memory', Capacity);
    Exit;
  end;
  AcquireMutex(ActionLock);
  { Again under the lock: another restart (the ladder's, or a reset by
    hand) may have run meanwhile. }
  if Node^.State <> DeviceStateStarted then
  begin
    CopyText(Reason, 'it is not started', Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  BuildPlan(Node);
  Action^.Action := DeviceActionRestart;
  Action^.Flags := ActionForRecovery;
  ComputeImpact(Action^, True);
  if Action^.Severity = DeviceImpactRefused then
  begin
    { Something of the plan cannot stop: nothing is stopped. }
    CopyText(Reason, @Action^.Reason[0], Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  Action^.Reason[0] := #0;
  if not StopPlan(Action^) then
  begin
    { The node whose stop failed is failed (FailStop); what stopped
      before it starts again. }
    CopyText(Reason, @Action^.Reason[0], Capacity);
    StartPlan(False, nil);
    SettlePlan;
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit(RecoveryRestartStopFailed);
  end;
  if Assigned(Reset) and Plan^.Stopped[0] and (Node^.State <> DeviceStateRemoved) then
    Reset(Node, Context);
  StartPlan(True, nil);
  if TargetStarted then
    RetryFailedChildren(Node);
  SettlePlan;
  if TargetStarted then
    Result := RecoveryRestartRecovered
  else
  begin
    CopyText(Reason, @PlanNode(0)^.StatusText[0], Capacity);
    Result := RecoveryRestartNotStarted;
  end;
  ReleaseActions;
  FreeKernelMemory(Action);
end;

function RecoverFailedNode(Node: PDeviceNode; Reset: TRecoveryResetRoutine; Context: Pointer; Reason: PChar;
  Capacity: PtrUInt; Chosen: PDriverDescription): TRecoveryRestartOutcome;
var
  Owner: LongWord;
  Saved: PDriverDescription;
begin
  Result := RecoveryRestartRefused;
  if Capacity > 0 then
    Reason[0] := #0;
  if (Node = nil) or (Node^.State <> DeviceStateFailed) or (Node^.HeldStatus <> 0) then
  begin
    CopyText(Reason, 'it is not failed', Capacity);
    Exit;
  end;
  AcquireMutex(ActionLock);
  { Again under the lock: a recovery that ran meanwhile (the ladder's,
    or a reset by hand) may have started it, and a started driver's
    resources must not be fenced and reclaimed under it. }
  if (Node^.State <> DeviceStateFailed) or (Node^.HeldStatus <> 0) then
  begin
    CopyText(Reason, 'it is not failed', Capacity);
    ReleaseActions;
    Exit;
  end;
  Owner := LongWord(Node^.Id);
  ForgetNodeHealthReporters(Node);
  { Its class devices wait for the driver to come back. }
  HoldClassDevicesOfNode(Owner, ClassHoldWait, 0);
  FenceNode(Node);
  { Threads of its driver may still run: its registers become the fence
    page's instead of being unmapped under them, its ports and bus calls
    cut off until the start. }
  FenceStaleDriver(Node);
  UnregisterPowerHandlersOf(Owner);
  MarkLedgerOwnerRemoved(Owner);
  if CheckRemovedOwner(Owner, 'its driver''s failure') > 0 then
    ReclaimLedgerOwner(Owner);
  if Assigned(Reset) then
    Reset(Node, Context);
  { No BoundCount to give back: a failed start never counted, a failed
    stop gave its count back (FailStop, MarkDeviceNodeFailed). }
  Saved := Node^.ChosenDriver;
  if Chosen <> nil then
    Node^.ChosenDriver := Chosen;
  if PrepareNodeForBinding(Node) then
    BindDevices;
  if Chosen <> nil then
    Node^.ChosenDriver := Saved;
  if Node^.State = DeviceStateStarted then
    RetryFailedChildren(Node);
  SettleClassDevicesOfNode(Owner);
  if Node^.State = DeviceStateStarted then
    Result := RecoveryRestartRecovered
  else
  begin
    CopyText(Reason, @Node^.StatusText[0], Capacity);
    Result := RecoveryRestartNotStarted;
  end;
  ReleaseActions;
end;

function DisableFailedNode(Node: PDeviceNode; CallStop: Boolean; Reason: PChar): LongWord;
var
  Action: PAbiDeviceAction;
  Stopped: Boolean;
begin
  Result := 0;
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit;
  Action := AllocateActionAndPlan;
  AcquireMutex(ActionLock);
  Stopped := False;
  if CallStop and (Action <> nil) and (Node^.State = DeviceStateStarted) and NodeCanStop(Node) then
  begin
    BuildPlan(Node);
    Action^.Action := DeviceActionUnbind;
    Stopped := StopPlan(Action^);
    { The dependents wait for it. }
    StartPlan(False, nil);
    SettlePlan;
    Result := Action^.Leaks;
  end;
  if not Stopped then
  begin
    { Its requests fail; its driver keeps what it has (it may still run
      in it), its function cut off from memory. }
    ForgetNodeHealthReporters(Node);
    HoldClassDevicesOfNode(LongWord(Node^.Id), ClassHoldFail, 0);
    SettleClassDevicesOfNode(LongWord(Node^.Id));
    MarkDeviceNodeFailed(Node, Reason);
    { Its registers are the fence page's from now on, its ports and bus
      calls cut off. }
    FenceStaleDriver(Node);
  end;
  FenceNode(Node);
  { Past its budget, or a call that never returned (no stop called). }
  if CallStop then
    HoldDeviceNode(Node, DeviceStatusRecoveryLimit, Reason)
  else
    HoldDeviceNode(Node, DeviceStatusDriverHung, Reason);
  ReleaseActions;
  if Action <> nil then
    FreeKernelMemory(Action);
end;

{ --- Module changes ------------------------------------------------------------ }

function PlanHoldsSystemVolumeLocked(Disk: PChar; Capacity: PtrUInt): Boolean;
var
  Index: LongInt;
  Users: array[0..DeviceActionMaximumUsers - 1] of TAbiDeviceUser;
  Found: LongInt;
  User: LongInt;
begin
  Result := False;
  for Index := 0 to Plan^.Stop.Count - 1 do
  begin
    Found := DescribeClassUsersOfNode(LongWord(PlanNode(Index)^.Id), @Users[0], Length(Users));
    for User := 0 to Found - 1 do
      if Users[User].Kind = DeviceUserSystemVolume then
      begin
        CopyText(Disk, @Users[User].Name[0], Capacity);
        Exit(True);
      end;
  end;
end;

function NodePlanHoldsSystemVolume(Node: PDeviceNode; Disk: PChar; Capacity: PtrUInt): Boolean;
var
  Action: PAbiDeviceAction;
begin
  Result := False;
  if Capacity > 0 then
    Disk[0] := #0;
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit;
  Action := AllocateActionAndPlan;
  if Action = nil then
    Exit;
  AcquireMutex(ActionLock);
  BuildPlan(Node);
  Result := PlanHoldsSystemVolumeLocked(Disk, Capacity);
  ReleaseActions;
  FreeKernelMemory(Action);
end;

{ What a driver's failed start left (its ledger's), fenced and taken
  back: as RecoverFailedNode before its start. }
procedure CleanUpFailedStart(Node: PDeviceNode);
var
  Owner: LongWord;
begin
  Owner := LongWord(Node^.Id);
  ForgetNodeHealthReporters(Node);
  FenceNode(Node);
  FenceStaleDriver(Node);
  UnregisterPowerHandlersOf(Owner);
  MarkLedgerOwnerRemoved(Owner);
  if CheckRemovedOwner(Owner, 'its new driver''s failed start') > 0 then
    ReclaimLedgerOwner(Owner);
end;

{ Node (its plan's target, stopped) starts with Driver; True if it did.
  Its choice of driver is the one it had (nil, the administrator's)
  once it runs. }
function StartTargetWith(Node: PDeviceNode; Driver: PDriverDescription; Saved: PDriverDescription;
  Old: PDriverDescription): Boolean;
begin
  StartPlan(True, Driver);
  Result := TargetStarted;
  if (Saved = Old) and (Saved <> nil) then
    Node^.ChosenDriver := Driver
  else
    Node^.ChosenDriver := Saved;
end;

{ Node is being stopped or started by an action (under the action
  lock): that action ends first, by its calls' deadlines. A stop whose
  deadline passed reports its hung call before it fails the node, so the
  recovery that takes the report can find the node still stopping. }
procedure WaitForNodeAction(Node: PDeviceNode);
begin
  if (Node^.State <> DeviceStateStopping) and (Node^.State <> DeviceStateStarting) then
    Exit;
  AcquireMutex(ActionLock);
  ReleaseMutex(ActionLock);
end;

function SwapFailedNode(Node: PDeviceNode; New, Old: PDriverDescription; Reset: TRecoveryResetRoutine;
  Context: Pointer; Reason: PChar; Capacity: PtrUInt): TNodeSwapOutcome;
begin
  if RecoverFailedNode(Node, Reset, Context, Reason, Capacity, New) = RecoveryRestartRecovered then
    Exit(NodeSwapped);
  { Not started by the new copy either: as it was, failed, for its
    recovery. }
  Result := NodeSwapNotStarted;
end;

function SwapNodeDriver(Node: PDeviceNode; New, Old: PDriverDescription; Reset: TRecoveryResetRoutine;
  Context: Pointer; Reason: PChar; Capacity: PtrUInt): TNodeSwapOutcome;
var
  Action: PAbiDeviceAction;
  Saved: PDriverDescription;
  Why: array[0..DeviceStatusTextLength - 1] of Char;
begin
  Result := NodeSwapRefused;
  if Capacity > 0 then
    Reason[0] := #0;
  if (Node = nil) or (New = nil) then
    Exit;
  WaitForNodeAction(Node);
  if (Node^.State = DeviceStateFailed) and (Node^.HeldStatus = 0) then
    Exit(SwapFailedNode(Node, New, Old, Reset, Context, Reason, Capacity));
  if Node^.State <> DeviceStateStarted then
  begin
    CopyText(Reason, 'it is not started (', Capacity);
    AppendText(Reason, Capacity, DeviceStateName(Node^.State));
    AppendText(Reason, Capacity, ')');
    Exit;
  end;
  if not NodeCanStop(Node) then
  begin
    CopyText(Reason, NodeStopRefusal(Node), Capacity);
    Exit;
  end;
  Action := AllocateActionAndPlan;
  if Action = nil then
  begin
    CopyText(Reason, 'out of memory', Capacity);
    Exit;
  end;
  AcquireMutex(ActionLock);
  if Node^.State <> DeviceStateStarted then
  begin
    CopyText(Reason, 'it is not started', Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  BuildPlan(Node);
  Action^.Action := DeviceActionRebind;
  Action^.Flags := ActionForSwap;
  ComputeImpact(Action^, True);
  if Action^.Severity = DeviceImpactRefused then
  begin
    CopyText(Reason, @Action^.Reason[0], Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  Action^.Reason[0] := #0;
  SayNode(Node, 'its driver''s module is being replaced: it stops, its requests held');
  Saved := Node^.ChosenDriver;
  if not StopPlan(Action^) then
  begin
    CopyText(Reason, @Action^.Reason[0], Capacity);
    StartPlan(False, nil);
    SettlePlan;
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit(NodeSwapStopFailed);
  end;
  if Assigned(Reset) and Plan^.Stopped[0] and (Node^.State <> DeviceStateRemoved) then
    Reset(Node, Context);
  if StartTargetWith(Node, New, Saved, Old) then
  begin
    RetryFailedChildren(Node);
    SettlePlan;
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit(NodeSwapped);
  end;
  { The new copy's driver did not start it: the old one does again, the
    requests still held. }
  CopyText(@Why[0], @Node^.StatusText[0], SizeOf(Why));
  CopyText(Reason, 'the new copy''s driver did not start it: ', Capacity);
  AppendText(Reason, Capacity, @Why[0]);
  SayNode(Node, @Reason[0]);
  if Node^.State = DeviceStateFailed then
    CleanUpFailedStart(Node);
  if (Old <> nil) and (Node^.State <> DeviceStateRemoved) then
  begin
    Node^.ChosenDriver := Old;
    if PrepareNodeForBinding(Node) then
      BindDevices;
    Node^.ChosenDriver := Saved;
  end;
  if TargetStarted then
  begin
    RetryFailedChildren(Node);
    Result := NodeSwapRolledBack;
  end
  else
    Result := NodeSwapNotStarted;
  SettlePlan;
  ReleaseActions;
  FreeKernelMemory(Action);
end;

function ReleaseNodeForUnload(Node: PDeviceNode; Reason: PChar; Capacity: PtrUInt): Boolean;
var
  Action: PAbiDeviceAction;
begin
  Result := False;
  if Capacity > 0 then
    Reason[0] := #0;
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit(True);
  Action := AllocateActionAndPlan;
  if Action = nil then
  begin
    CopyText(Reason, 'out of memory', Capacity);
    Exit;
  end;
  AcquireMutex(ActionLock);
  if Node^.State <> DeviceStateStarted then
  begin
    { Its driver failed on it (or it is held, disabled): nothing of the
      driver is called; what it took is fenced and taken back, and the
      node waits for another driver (a held one stays held). }
    ForgetNodeHealthReporters(Node);
    HoldClassDevicesOfNode(LongWord(Node^.Id), ClassHoldFail, 0);
    SettleClassDevicesOfNode(LongWord(Node^.Id));
    if Node^.State = DeviceStateFailed then
      CleanUpFailedStart(Node);
    if Node^.HeldStatus = 0 then
      SetDeviceNodeState(Node, DeviceStateNoDriver, DeviceStatusNoDriverModuleUnloaded,
        'its driver''s module was unloaded', DeviceEventDriverUnbound);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit(True);
  end;
  if not NodeCanStop(Node) then
  begin
    CopyText(Reason, NodeStopRefusal(Node), Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  BuildPlan(Node);
  Action^.Action := DeviceActionUnbind;
  Action^.Flags := ActionForUnload;
  ComputeImpact(Action^, False);
  if Action^.Severity = DeviceImpactRefused then
  begin
    CopyText(Reason, @Action^.Reason[0], Capacity);
    ReleaseActions;
    FreeKernelMemory(Action);
    Exit;
  end;
  Action^.Reason[0] := #0;
  Result := StopPlan(Action^);
  if not Result then
    CopyText(Reason, @Action^.Reason[0], Capacity);
  { The dependents wait for it. }
  StartPlan(False, nil);
  SettlePlan;
  ReleaseActions;
  FreeKernelMemory(Action);
end;

procedure InitializeDeviceStopping;
begin
  InitializeMutex(ActionLock);
  InitializeSystemSleepLock;
  SetBeforeStartHook(@UnfenceBeforeStart);
  RegisterBlockDeviceHolds;
  RegisterNetworkAdapterHolds;
  RegisterInputClassHolds;
end;

end.
