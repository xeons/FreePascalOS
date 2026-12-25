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
  System sleep in the device tree's order, with phases (migration
  phase 3; docs/architecture/stop-and-start.md, "System sleep"), as
  Linux's dpm_prepare, dpm_suspend, dpm_suspend_late and
  dpm_suspend_noirq, resumed the other way round.

  The started device nodes are ordered each after its parent and
  suppliers, the earlier started first (Io.DeviceSleepOrder); suspend
  walks the order backwards, resume forwards. Each phase:

  - prepare: each node's PrepareSleep; one that refuses stops the sleep
    (those prepared get CompleteSleep, nothing was suspended);
  - suspend: the frameworks above drivers first (the power handlers of
    stage Services: the block I/O gate, audio), then each node: its
    driver's Suspend, and the power handlers registered while it
    started (stage Devices or Buses), last registered first; then the
    handlers no node owns, stage Devices then Buses. A driver whose
    Suspend fails stops the sleep: what was suspended is resumed;
  - late: each node's SuspendLate, then the firmware's handlers (ACPI);
  - noirq: each node's SuspendNoInterrupts, then the platform's
    handlers (PCI configuration space, MSI-X tables). This phase cannot
    fail.

  The slowest routine of each sleep is logged after the machine is back.
  Not at interrupt level; the caller freezes programs first.
}
unit Io.DeviceSleep;

{$mode objfpc}

interface

{ Suspends the devices for the system's sleep (the kind set with
  Io.PowerManagement.SetSuspendKind). False if a driver refused or
  failed; nothing is left suspended then. }
function SuspendDevices: Boolean;
{ Resumes what SuspendDevices suspended. }
procedure ResumeDevices;

{ The system's sleep and a module change (Modules.Unload) one at a time,
  as Linux's lock_system_sleep (system_transition_mutex): a change asked
  for while devices sleep waits for their resume, a sleep asked for
  while a change runs waits for it. SuspendDevices takes it and
  ResumeDevices gives it back (it gives it back itself when it fails). }
procedure InitializeSystemSleepLock;
procedure LockSystemSleep;
procedure UnlockSystemSleep;
{ Devices are suspended (or being suspended or resumed) now. }
function SystemSleepRunning: Boolean;

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Io.PowerManagement,
  Io.DeviceNodes,
  Io.DeviceSleepOrder,
  Io.RuntimePower,
  Kernel.Mutex,
  Debug.Output;

const
  MaximumSleepHandlers = 64;
  { A power handler whose device stays down across the sleep. }
  HandlerOfDeviceStayingDown = -2;

var
  Count: LongInt;
  Nodes: array[0..MaximumOrderedNodes - 1] of PDeviceNode;
  Ordered: array[0..MaximumOrderedNodes - 1] of TOrderedNode;
  Order: TNodeOrder;
  { Where each power handler runs: the index into Nodes of its owner,
    or -1. }
  HandlerCount: LongInt;
  HandlerNode: array[0..MaximumSleepHandlers - 1] of LongInt;
  { How far the suspend got: nodes prepared and suspended (counted in
    suspend order), phases done. }
  Prepared: LongInt;
  SuspendedNodes: LongInt;
  LateDone: Boolean;
  NoInterruptsDone: Boolean;
  Slowest: record
    Milliseconds: QWord;
    Node: PDeviceNode;
    Name: PChar;
    Phase: PChar;
  end;

procedure NoteTime(Started: QWord; Node: PDeviceNode; Name, Phase: PChar);
var
  Took: QWord;
begin
  Took := UptimeMilliseconds - Started;
  if Took >= Slowest.Milliseconds then
  begin
    Slowest.Milliseconds := Took;
    Slowest.Node := Node;
    Slowest.Name := Name;
    Slowest.Phase := Phase;
  end;
end;

function IndexOfNode(Node: PDeviceNode): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Nodes[Index] = Node then
      Exit(Index);
  Result := -1;
end;

{ The started nodes, ordered, and where each power handler runs. }
procedure TakeSnapshot;
var
  Index: LongInt;
  Link: LongInt;
  Node: PDeviceNode;
  Owner: LongWord;
  Other: LongInt;
begin
  Count := 0;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    { A device left suspended at runtime stays down: none of its sleep
      routines run (Linux's direct_complete). }
    if (Node <> nil) and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) and
       (Count < MaximumOrderedNodes) and not DevicePowerStaysDownForSleep(Node) then
    begin
      Nodes[Count] := Node;
      Inc(Count);
    end;
  end;
  for Index := 0 to Count - 1 do
  begin
    Node := Nodes[Index];
    Ordered[Index].Parent := IndexOfNode(Node^.Parent);
    Ordered[Index].StartSequence := Node^.StartSequence;
    Ordered[Index].SupplierCount := 0;
    for Link := 0 to Node^.LinkCount - 1 do
      if ((Node^.Links[Link].Flags and DeviceLinkDroppedCycle) = 0) and
         (Ordered[Index].SupplierCount < MaximumOrderedSuppliers) then
      begin
        Other := IndexOfNode(Node^.Links[Link].Supplier);
        if Other >= 0 then
        begin
          Ordered[Index].Suppliers[Ordered[Index].SupplierCount] := Other;
          Inc(Ordered[Index].SupplierCount);
        end;
      end;
  end;
  UnlockDeviceTree;
  OrderNodes(@Ordered[0], Count, Order);
  HandlerCount := PowerHandlerCount;
  if HandlerCount > MaximumSleepHandlers then
    HandlerCount := MaximumSleepHandlers;
  for Index := 0 to HandlerCount - 1 do
  begin
    HandlerNode[Index] := -1;
    Owner := PowerHandlerOwner(Index);
    if (Owner <> LedgerOwnerKernel) and
       ((PowerHandlerStage(Index) = PowerStageDevices) or (PowerHandlerStage(Index) = PowerStageBuses)) then
    begin
      HandlerNode[Index] := IndexOfNode(FindDeviceNode(Owner));
      { A device that stays down: its handlers do not run either. }
      if (HandlerNode[Index] < 0) and (FindDeviceNode(Owner) <> nil) and
         DevicePowerStaysDownForSleep(FindDeviceNode(Owner)) then
        HandlerNode[Index] := HandlerOfDeviceStayingDown;
    end;
  end;
end;

{ The handlers no node runs, of Stage, last registered first. }
procedure SuspendStage(Stage: Integer; Phase: PChar);
var
  Index: LongInt;
  Started: QWord;
begin
  for Index := HandlerCount - 1 downto 0 do
    if (HandlerNode[Index] = -1) and (PowerHandlerStage(Index) = Stage) then
    begin
      Started := UptimeMilliseconds;
      RunPowerHandlerSuspend(Index);
      NoteTime(Started, nil, PowerHandlerName(Index), Phase);
    end;
end;

procedure ResumeStage(Stage: Integer; Phase: PChar);
var
  Index: LongInt;
  Started: QWord;
begin
  for Index := 0 to HandlerCount - 1 do
    if (HandlerNode[Index] = -1) and (PowerHandlerStage(Index) = Stage) then
    begin
      Started := UptimeMilliseconds;
      RunPowerHandlerResume(Index);
      NoteTime(Started, nil, PowerHandlerName(Index), Phase);
    end;
end;

function SuspendNode(NodeIndex: LongInt): Boolean;
var
  Node: PDeviceNode;
  Index: LongInt;
  Started: QWord;
begin
  Node := Nodes[NodeIndex];
  Result := True;
  Started := UptimeMilliseconds;
  if Assigned(Node^.Driver^.Suspend) then
    Result := Node^.Driver^.Suspend(Node);
  if Result then
    for Index := HandlerCount - 1 downto 0 do
      if HandlerNode[Index] = NodeIndex then
        RunPowerHandlerSuspend(Index);
  NoteTime(Started, Node, Node^.Driver^.Name, 'suspend');
end;

procedure ResumeNode(NodeIndex: LongInt);
var
  Node: PDeviceNode;
  Index: LongInt;
  Started: QWord;
begin
  Node := Nodes[NodeIndex];
  Started := UptimeMilliseconds;
  for Index := 0 to HandlerCount - 1 do
    if HandlerNode[Index] = NodeIndex then
      RunPowerHandlerResume(Index);
  if Assigned(Node^.Driver^.Resume) then
    Node^.Driver^.Resume(Node);
  NoteTime(Started, Node, Node^.Driver^.Name, 'resume');
end;

procedure SayStopped(Node: PDeviceNode; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(' (');
  DebugWrite(Node^.Driver^.Name);
  DebugWrite(') ');
  DebugWrite(What);
  DebugWriteLine(': not sleeping');
  DebugEndMessage;
end;

procedure CompletePrepared;
var
  Position: LongInt;
  Node: PDeviceNode;
begin
  { Prepared counts from the end of the order. }
  for Position := Count - Prepared to Count - 1 do
  begin
    Node := Nodes[Order[Position]];
    if Assigned(Node^.Driver^.CompleteSleep) then
      Node^.Driver^.CompleteSleep(Node);
  end;
  Prepared := 0;
end;

procedure ResumeSuspended;
var
  Position: LongInt;
begin
  for Position := Count - SuspendedNodes to Count - 1 do
    ResumeNode(Order[Position]);
  SuspendedNodes := 0;
end;

var
  TransitionLock: TMutex;
  SleepRunning: Boolean;

procedure InitializeSystemSleepLock;
begin
  InitializeMutex(TransitionLock);
  SleepRunning := False;
end;

procedure LockSystemSleep;
begin
  AcquireMutex(TransitionLock);
end;

procedure UnlockSystemSleep;
begin
  ReleaseMutex(TransitionLock);
end;

function SystemSleepRunning: Boolean;
begin
  Result := SleepRunning;
end;

function SuspendDevicesLocked: Boolean; forward;

function SuspendDevices: Boolean;
begin
  LockSystemSleep;
  SleepRunning := True;
  Result := SuspendDevicesLocked;
  if not Result then
  begin
    SleepRunning := False;
    UnlockSystemSleep;
  end;
end;

function SuspendDevicesLocked: Boolean;
var
  Position: LongInt;
  Node: PDeviceNode;
  Started: QWord;
begin
  Slowest.Milliseconds := 0;
  Slowest.Node := nil;
  Slowest.Name := nil;
  Slowest.Phase := nil;
  Prepared := 0;
  SuspendedNodes := 0;
  LateDone := False;
  NoInterruptsDone := False;
  { Runtime suspended devices up and held until the system is back
    (Io.RuntimePower: the drivers' sleep routines expect them up). }
  HoldDevicePowerForSleep;
  TakeSnapshot;

  { Prepare. }
  for Position := Count - 1 downto 0 do
  begin
    Node := Nodes[Order[Position]];
    if Assigned(Node^.Driver^.PrepareSleep) then
    begin
      Started := UptimeMilliseconds;
      if not Node^.Driver^.PrepareSleep(Node) then
      begin
        SayStopped(Node, 'refused to prepare');
        CompletePrepared;
        ReleaseDevicePowerAfterSleep;
        Exit(False);
      end;
      NoteTime(Started, Node, Node^.Driver^.Name, 'prepare');
    end;
    Inc(Prepared);
  end;

  NoteDevicesSuspended(True);
  { Suspend: the frameworks above drivers, the nodes, what no node owns. }
  SuspendStage(PowerStageServices, 'suspend');
  for Position := Count - 1 downto 0 do
  begin
    if not SuspendNode(Order[Position]) then
    begin
      SayStopped(Nodes[Order[Position]], 'failed to suspend');
      ResumeSuspended;
      ResumeStage(PowerStageServices, 'resume');
      NoteDevicesSuspended(False);
      CompletePrepared;
      ReleaseDevicePowerAfterSleep;
      Exit(False);
    end;
    Inc(SuspendedNodes);
  end;
  SuspendStage(PowerStageDevices, 'suspend');
  SuspendStage(PowerStageBuses, 'suspend');

  { Late. }
  for Position := Count - 1 downto 0 do
  begin
    Node := Nodes[Order[Position]];
    if Assigned(Node^.Driver^.SuspendLate) then
      Node^.Driver^.SuspendLate(Node);
  end;
  SuspendStage(PowerStageFirmware, 'suspend late');
  LateDone := True;

  { No interrupts. }
  for Position := Count - 1 downto 0 do
  begin
    Node := Nodes[Order[Position]];
    if Assigned(Node^.Driver^.SuspendNoInterrupts) then
      Node^.Driver^.SuspendNoInterrupts(Node);
  end;
  SuspendStage(PowerStagePlatform, 'suspend noirq');
  NoInterruptsDone := True;
  Result := True;
end;

procedure ResumeDevices;
var
  Position: LongInt;
  Node: PDeviceNode;
begin
  if NoInterruptsDone then
  begin
    ResumeStage(PowerStagePlatform, 'resume noirq');
    for Position := 0 to Count - 1 do
    begin
      Node := Nodes[Order[Position]];
      if Assigned(Node^.Driver^.ResumeNoInterrupts) then
        Node^.Driver^.ResumeNoInterrupts(Node);
    end;
  end;
  if LateDone then
  begin
    ResumeStage(PowerStageFirmware, 'resume early');
    for Position := 0 to Count - 1 do
    begin
      Node := Nodes[Order[Position]];
      if Assigned(Node^.Driver^.ResumeEarly) then
        Node^.Driver^.ResumeEarly(Node);
    end;
  end;
  ResumeStage(PowerStageBuses, 'resume');
  ResumeStage(PowerStageDevices, 'resume');
  ResumeSuspended;
  ResumeStage(PowerStageServices, 'resume');
  NoteDevicesSuspended(False);
  CompletePrepared;
  NoInterruptsDone := False;
  LateDone := False;
  ReleaseDevicePowerAfterSleep;
  if SleepRunning then
  begin
    SleepRunning := False;
    UnlockSystemSleep;
  end;
  if Slowest.Name <> nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('power');
    DebugWrite('slowest: ');
    if Slowest.Node <> nil then
    begin
      DebugWrite(@Slowest.Node^.Location[0]);
      DebugWrite(' (');
      DebugWrite(Slowest.Name);
      DebugWrite(')');
    end
    else
      DebugWrite(Slowest.Name);
    DebugWrite(' in ');
    DebugWrite(Slowest.Phase);
    DebugWrite(', ');
    DebugWriteDecimal(Slowest.Milliseconds);
    DebugWriteLine(' ms');
    DebugEndMessage;
  end;
end;

end.
