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
  Composite nodes (migration phase 3a; docs/architecture/device-nodes.md,
  "Composite nodes"): one device made of parts that other drivers drive
  on other nodes, bound only when every part is there and started, as
  Linux's component framework (drivers/base/component.c) binds an
  aggregate driver once all its components are added.

  A driver, a bus or a quirk table registers a composite description
  (RegisterCompositeNode): a kind (its driver's rules name it:
  "composite:display-audio"), a place, the node it sits below, and its
  parts, each a role, whether it is required, and the node that plays
  it or a test that picks one. The composite is a node of bus
  DeviceBusComposite from then on: waiting, saying which parts are
  missing (DEVICE-WAITING/COMPOSITE-PARTS), until a node plays each
  required part (Io.CompositeAssembly decides which); each part's node
  is then its supplier through a composite part link, so the device
  manager starts the composite after them and every stop of a part
  stops the composite first (Io.DeviceStopPlanning follows the link).
  Its driver reaches the parts by role (GetCompositePart) and talks to
  each through what that part's driver exports.

  A part's node removed, or its driver failing, while the composite
  runs: the composite's driver is stopped on the composites' thread
  (Io.DeviceStopping.StopNodesForLostPart), the part is empty again, and
  the composite waits for a new node to play it. Events on the
  composite: DeviceEventPartArrived and DeviceEventPartLost with the
  role.

  The descriptions are copied (the registering driver may go); a test is
  kernel code. Passive level.
}
unit Io.DeviceComposites;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.CompositeAssembly,
  Io.DeviceNodes;

type
  { Node plays the part (Argument: the description's). }
  TCompositePartTest = function(Node: PDeviceNode; Argument: QWord): Boolean;

  TCompositePartDescription = record
    Role: array[0..DeviceRoleLength - 1] of Char;
    { What plays it, for people ("the GPU's display"). }
    Text: array[0..DeviceEventTextLength - 1] of Char;
    Required: Boolean;
    { The node that plays it, or nil and a test. }
    Node: PDeviceNode;
    Test: TCompositePartTest;
    Argument: QWord;
  end;

  TCompositeDescription = record
    { Its driver's rules name it. }
    Kind: array[0..DeviceRoleLength - 1] of Char;
    { Unique among composites: registering the same place again gets
      the same node back. }
    Location: array[0..DeviceLocationLength - 1] of Char;
    Name: array[0..DeviceNameTextLength - 1] of Char;
    { The node it is shown below (nil: the root). }
    Parent: PDeviceNode;
    PartCount: LongInt;
    Parts: array[0..MaximumCompositeParts - 1] of TCompositePartDescription;
  end;

{ Fills in a description's header (Parts left empty). }
procedure InitializeCompositeDescription(out Description: TCompositeDescription; Kind, Location, Name: PChar;
  Parent: PDeviceNode);
{ Adds a part played by Node, or picked by Test with Argument. }
procedure AddCompositePart(var Description: TCompositeDescription; Role, Text: PChar; Required: Boolean;
  Node: PDeviceNode; Test: TCompositePartTest; Argument: QWord);
{ The composite's node (made now, or the one at Description's place
  already), nil if the node list is full. }
function RegisterCompositeNode(constref Description: TCompositeDescription): PDeviceNode;
{ The node playing Role in Composite, nil if none. }
function GetCompositePart(Composite: PDeviceNode; Role: PChar): PDeviceNode;
{ How many composites Node is a part of. }
function CompositeCountOfPart(Node: PDeviceNode): LongInt;
{ DevicePartAssembly of a composite (its parts) or of any node (its
  counts). }
procedure DescribeCompositeAssembly(Node: PDeviceNode; var Assembly: TAbiDeviceAssembly);

{ At start, after the device manager. }
procedure InitializeDeviceComposites;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Processes.Thread,
  Io.SubFunctionMatching,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.DeviceEvents,
  Io.DeviceStopping,
  Debug.Output;

const
  MaximumComposites = 64;
  WorkerPriority = 20;

type
  PCompositeRecord = ^TCompositeRecord;
  TCompositeRecord = record
    Description: TCompositeDescription;
    Node: PDeviceNode;
    PartNodes: array[0..MaximumCompositeParts - 1] of PDeviceNode;
    { A part went while it ran: its driver stops on the worker. }
    StopPending: Boolean;
  end;

var
  { The bind lock serializes changes; this one the list itself. }
  ListLock: TMutex;
  Composites: array[0..MaximumComposites - 1] of PCompositeRecord;
  CompositeCount: LongInt;
  { Resolve again: a composite registered, a part lost, nodes made. }
  ResolveNeeded: Boolean;
  ResolvedNodeCount: LongInt;
  WorkerEvent: TEvent;
  WorkerStarted: Boolean;

procedure InitializeCompositeDescription(out Description: TCompositeDescription; Kind, Location, Name: PChar;
  Parent: PDeviceNode);
begin
  ZeroMemory(@Description, SizeOf(Description));
  CopyText(@Description.Kind[0], Kind, SizeOf(Description.Kind));
  CopyText(@Description.Location[0], Location, SizeOf(Description.Location));
  CopyText(@Description.Name[0], Name, SizeOf(Description.Name));
  Description.Parent := Parent;
end;

procedure AddCompositePart(var Description: TCompositeDescription; Role, Text: PChar; Required: Boolean;
  Node: PDeviceNode; Test: TCompositePartTest; Argument: QWord);
var
  Part: ^TCompositePartDescription;
begin
  if Description.PartCount >= MaximumCompositeParts then
    Exit;
  Part := @Description.Parts[Description.PartCount];
  Inc(Description.PartCount);
  CopyText(@Part^.Role[0], Role, SizeOf(Part^.Role));
  CopyText(@Part^.Text[0], Text, SizeOf(Part^.Text));
  Part^.Required := Required;
  Part^.Node := Node;
  Part^.Test := Test;
  Part^.Argument := Argument;
end;

function RecordOf(Node: PDeviceNode): PCompositeRecord;
begin
  Result := nil;
  if (Node <> nil) and (Node^.Bus = DeviceBusComposite) then
    Result := PCompositeRecord(Node^.BusDevice);
end;

{ --- Parts --------------------------------------------------------------------- }

function ConditionOf(Node: PDeviceNode): TPartCondition;
begin
  if (Node = nil) or (Node^.State = DeviceStateRemoved) then
    Exit(PartWithoutNode);
  case Node^.State of
    DeviceStateStarted: Result := PartStarted;
    DeviceStateFailed, DeviceStateNoDriver, DeviceStateDisabled, DeviceStateUnbound: Result := PartNotWorking;
  else
    Result := PartPending;
  end;
end;

procedure ViewParts(Composite: PCompositeRecord; out Views: array of TCompositePartView);
var
  Index: LongInt;
begin
  for Index := 0 to Composite^.Description.PartCount - 1 do
  begin
    Views[Index].Required := Composite^.Description.Parts[Index].Required;
    Views[Index].Condition := ConditionOf(Composite^.PartNodes[Index]);
  end;
end;

function MissesParts(Composite: PCompositeRecord): Boolean;
var
  Views: array[0..MaximumCompositeParts - 1] of TCompositePartView;
begin
  ViewParts(Composite, Views);
  Result := CompositeReadinessOf(Views, Composite^.Description.PartCount) = CompositeMissingParts;
end;

{ The composite's state while parts are missing: waiting, saying which. }
procedure SayMissingParts(Composite: PCompositeRecord);
var
  Views: array[0..MaximumCompositeParts - 1] of TCompositePartView;
  Roles: array[0..MaximumCompositeParts - 1] of PChar;
  Text: array[0..DeviceStatusTextLength - 1] of Char;
  Index: LongInt;
  Node: PDeviceNode;
begin
  Node := Composite^.Node;
  if (Node = nil) or not (Node^.State in [DeviceStateFound, DeviceStateWaiting]) then
    Exit;
  ViewParts(Composite, Views);
  if CompositeReadinessOf(Views, Composite^.Description.PartCount) <> CompositeMissingParts then
    Exit;
  for Index := 0 to Composite^.Description.PartCount - 1 do
    Roles[Index] := @Composite^.Description.Parts[Index].Role[0];
  DescribeCompositeWait(Views, Roles, Composite^.Description.PartCount, @Text[0], SizeOf(Text));
  if (Node^.State = DeviceStateWaiting) and (Node^.StatusCode = DeviceStatusWaitingParts) and
     TextIsEqual(@Node^.StatusText[0], @Text[0]) then
    Exit;
  SetDeviceNodeState(Node, DeviceStateWaiting, DeviceStatusWaitingParts, @Text[0], DeviceEventWaitingBegan);
end;

function GraphNodeCount(Context: Pointer): LongInt;
begin
  Result := DeviceNodeCount;
end;

function GraphNodeAt(Context: Pointer; Index: LongInt): Pointer;
begin
  Result := DeviceNodeAt(Index);
end;

function GraphIsGone(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := PDeviceNode(Node)^.State = DeviceStateRemoved;
end;

function GraphPartTakes(Context: Pointer; Composite: Pointer; PartIndex: LongInt; Node: Pointer): Boolean;
var
  Part: ^TCompositePartDescription;
begin
  Part := @PCompositeRecord(Composite)^.Description.Parts[PartIndex];
  if Part^.Node <> nil then
    Exit(Part^.Node = PDeviceNode(Node));
  Result := Assigned(Part^.Test) and (PDeviceNode(Node)^.Bus <> DeviceBusComposite) and
    Part^.Test(PDeviceNode(Node), Part^.Argument);
end;

procedure MarkPartNode(Node: PDeviceNode);
begin
  LockDeviceTree;
  Node^.Flags := Node^.Flags or DeviceNodeFlagCompositePart;
  NoteDeviceTreeChange;
  UnlockDeviceTree;
end;

{ Fills Composite's empty parts; True if one was. }
function ResolveComposite(Composite: PCompositeRecord): Boolean;
var
  Graph: TCompositeGraph;
  Taken: array[0..MaximumCompositeParts - 1] of Pointer;
  Index: LongInt;
  Found: PDeviceNode;
begin
  Result := False;
  if (Composite^.Node = nil) or (Composite^.Node^.State = DeviceStateRemoved) then
    Exit;
  Graph.Context := nil;
  Graph.NodeCount := @GraphNodeCount;
  Graph.NodeAt := @GraphNodeAt;
  Graph.IsGone := @GraphIsGone;
  Graph.PartTakes := @GraphPartTakes;
  for Index := 0 to Composite^.Description.PartCount - 1 do
    Taken[Index] := Composite^.PartNodes[Index];
  for Index := 0 to Composite^.Description.PartCount - 1 do
  begin
    if Composite^.PartNodes[Index] <> nil then
      Continue;
    Found := PDeviceNode(FindPartNode(Graph, Composite, Index, Taken, Composite^.Description.PartCount));
    if Found = nil then
      Continue;
    Composite^.PartNodes[Index] := Found;
    Taken[Index] := Found;
    AddDeviceLink(Composite^.Node, Found, DeviceLinkCompositePart, 0, nil);
    MarkPartNode(Found);
    PostDeviceEvent(Composite^.Node, DeviceEventPartArrived, nil, @Composite^.Description.Parts[Index].Role[0]);
    Result := True;
  end;
  if Result and not MissesParts(Composite) and (Composite^.Node^.State = DeviceStateWaiting) and
     (Composite^.Node^.StatusCode = DeviceStatusWaitingParts) then
    { Every part has a node: the plan says what is still waited for. }
    SetDeviceNodeState(Composite^.Node, DeviceStateFound, DeviceStatusNone, nil, DeviceEventWaitingEnded);
end;

procedure ResolveAll;
var
  Index: LongInt;
  Count: LongInt;
begin
  if not ResolveNeeded and (ResolvedNodeCount = DeviceNodeCount) then
    Exit;
  ResolveNeeded := False;
  ResolvedNodeCount := DeviceNodeCount;
  AcquireMutex(ListLock);
  Count := CompositeCount;
  for Index := 0 to Count - 1 do
  begin
    ResolveComposite(Composites[Index]);
    SayMissingParts(Composites[Index]);
  end;
  ReleaseMutex(ListLock);
end;

{ --- The device manager's hooks ------------------------------------------------ }

function IsHeld(Node: PDeviceNode): Boolean;
var
  Composite: PCompositeRecord;
begin
  Composite := RecordOf(Node);
  Result := (Composite <> nil) and MissesParts(Composite);
end;

procedure QueueStop(Composite: PCompositeRecord);
begin
  Composite^.StopPending := True;
  if WorkerStarted then
    SignalEvent(WorkerEvent);
end;

{ Node lost its driver or went: the parts it played are empty or wait. }
procedure PartGone(Node: PDeviceNode; Removed: Boolean);
var
  Index: LongInt;
  Part: LongInt;
  Composite: PCompositeRecord;
begin
  AcquireMutex(ListLock);
  for Index := 0 to CompositeCount - 1 do
  begin
    Composite := Composites[Index];
    if (Composite^.Node = nil) or (Composite^.Node = Node) then
      Continue;
    for Part := 0 to Composite^.Description.PartCount - 1 do
    begin
      if Composite^.PartNodes[Part] <> Node then
        Continue;
      if PartLossStopsComposite(Composite^.Node^.State = DeviceStateStarted,
         Composite^.Description.Parts[Part].Required) then
        QueueStop(Composite);
      if Removed then
      begin
        RemoveDeviceLink(Composite^.Node, Node, DeviceLinkCompositePart);
        Composite^.PartNodes[Part] := nil;
        ResolveNeeded := True;
      end;
      PostDeviceEvent(Composite^.Node, DeviceEventPartLost, nil, @Composite^.Description.Parts[Part].Role[0]);
    end;
    if Removed then
      SayMissingParts(Composite);
  end;
  ReleaseMutex(ListLock);
end;

procedure NodeRemoved(Node: PDeviceNode);
var
  Composite: PCompositeRecord;
begin
  Composite := RecordOf(Node);
  if Composite <> nil then
  begin
    Composite^.StopPending := False;
    Exit;
  end;
  if (Node^.Flags and DeviceNodeFlagCompositePart) <> 0 then
    PartGone(Node, True);
end;

procedure NodeFailed(Node: PDeviceNode);
begin
  if (Node^.Flags and DeviceNodeFlagCompositePart) <> 0 then
    PartGone(Node, False);
end;

{ --- The worker ------------------------------------------------------------------ }

procedure RunWorker(Context: Pointer);
var
  Index: LongInt;
  Composite: PCompositeRecord;
begin
  repeat
    WaitForEvent(WorkerEvent);
    for Index := 0 to CompositeCount - 1 do
    begin
      Composite := Composites[Index];
      if not Composite^.StopPending then
        Continue;
      Composite^.StopPending := False;
      if (Composite^.Node <> nil) and (Composite^.Node^.State = DeviceStateStarted) then
        StopNodesForLostPart(Composite^.Node);
      SayMissingParts(Composite);
    end;
    BindDevices;
  until False;
end;

{ --- Registration ---------------------------------------------------------------- }

function FindByLocation(Location: PChar): PCompositeRecord;
var
  Index: LongInt;
begin
  for Index := 0 to CompositeCount - 1 do
    if (Composites[Index]^.Node <> nil) and (Composites[Index]^.Node^.State <> DeviceStateRemoved) and
       TextIsEqual(@Composites[Index]^.Description.Location[0], Location) then
      Exit(Composites[Index]);
  Result := nil;
end;

function MakeNode(Composite: PCompositeRecord): PDeviceNode;
var
  Identifiers: array[0..DeviceMaximumIdentifiers - 1] of TMatchText;
  Index: LongInt;
begin
  Result := CreateDeviceNode(Composite^.Description.Parent, DeviceBusComposite);
  if Result = nil then
    Exit;
  CopyText(@Result^.Location[0], @Composite^.Description.Location[0], SizeOf(Result^.Location));
  CopyText(@Result^.Name[0], @Composite^.Description.Name[0], SizeOf(Result^.Name));
  CopyText(@Result^.SubFunction.Name[0], @Composite^.Description.Kind[0], SizeOf(Result^.SubFunction.Name));
  Result^.Flags := DeviceNodeFlagComposite;
  Result^.BusDevice := Composite;
  Result^.IdentifierCount := FormatSubFunctionIdentifiers(DeviceBusComposite, Result^.SubFunction, @Identifiers[0],
    DeviceMaximumIdentifiers);
  for Index := 0 to Result^.IdentifierCount - 1 do
    Result^.Identifiers[Index] := Identifiers[Index];
  SetNodeTextProperty(Result, 'composite', @Composite^.Description.Kind[0]);
  Composite^.Node := Result;
  PublishDeviceNode(Result);
end;

function RegisterCompositeNode(constref Description: TCompositeDescription): PDeviceNode;
var
  Composite: PCompositeRecord;
  Previous: LongWord;
  Index: LongInt;
begin
  Result := nil;
  AcquireDeviceBinding;
  AcquireMutex(ListLock);
  Composite := FindByLocation(@Description.Location[0]);
  if Composite <> nil then
  begin
    { Registered again (its registering driver started again): parts
      that are no longer the description's lose their node. }
    for Index := 0 to MaximumCompositeParts - 1 do
      if (Index >= Description.PartCount) or ((Description.Parts[Index].Node <> nil) and
         (Composite^.PartNodes[Index] <> Description.Parts[Index].Node)) then
      begin
        if Composite^.PartNodes[Index] <> nil then
          RemoveDeviceLink(Composite^.Node, Composite^.PartNodes[Index], DeviceLinkCompositePart);
        Composite^.PartNodes[Index] := nil;
      end;
    Composite^.Description := Description;
    ResolveNeeded := True;
    ReleaseMutex(ListLock);
    Result := Composite^.Node;
    ResolveAll;
    ReleaseDeviceBinding;
    Exit;
  end;
  if CompositeCount >= MaximumComposites then
  begin
    ReleaseMutex(ListLock);
    ReleaseDeviceBinding;
    Exit;
  end;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Composite := PCompositeRecord(AllocateZeroedKernelMemory(SizeOf(TCompositeRecord)));
  LeaveLedgerOwner(Previous);
  if Composite = nil then
  begin
    ReleaseMutex(ListLock);
    ReleaseDeviceBinding;
    Exit;
  end;
  Composite^.Description := Description;
  Composites[CompositeCount] := Composite;
  Inc(CompositeCount);
  ReleaseMutex(ListLock);
  Result := MakeNode(Composite);
  if Result <> nil then
  begin
    OfferDeviceNode(Result);
    ResolveNeeded := True;
    ResolveAll;
    SayMissingParts(Composite);
  end;
  ReleaseDeviceBinding;
end;

function GetCompositePart(Composite: PDeviceNode; Role: PChar): PDeviceNode;
var
  Item: PCompositeRecord;
  Index: LongInt;
begin
  Result := nil;
  Item := RecordOf(Composite);
  if Item = nil then
    Exit;
  for Index := 0 to Item^.Description.PartCount - 1 do
    if TextIsEqual(@Item^.Description.Parts[Index].Role[0], Role) then
      Exit(Item^.PartNodes[Index]);
end;

function CompositeCountOfPart(Node: PDeviceNode): LongInt;
var
  Index: LongInt;
  Part: LongInt;
begin
  Result := 0;
  for Index := 0 to CompositeCount - 1 do
    for Part := 0 to Composites[Index]^.Description.PartCount - 1 do
      if Composites[Index]^.PartNodes[Part] = Node then
        Inc(Result);
end;

procedure DescribeCompositeAssembly(Node: PDeviceNode; var Assembly: TAbiDeviceAssembly);
var
  Composite: PCompositeRecord;
  Index: LongInt;
  Part: ^TAbiDeviceAssemblyPart;
  PartNode: PDeviceNode;
begin
  Assembly.CompositeCount := CompositeCountOfPart(Node);
  Composite := RecordOf(Node);
  if Composite = nil then
    Exit;
  Assembly.Kind := DeviceAssemblyComposite;
  CopyText(@Assembly.FunctionName[0], @Composite^.Description.Kind[0], SizeOf(Assembly.FunctionName));
  Assembly.PartCount := Composite^.Description.PartCount;
  for Index := 0 to Composite^.Description.PartCount - 1 do
  begin
    Part := @Assembly.Parts[Index];
    CopyText(@Part^.Role[0], @Composite^.Description.Parts[Index].Role[0], SizeOf(Part^.Role));
    CopyText(@Part^.Text[0], @Composite^.Description.Parts[Index].Text[0], SizeOf(Part^.Text));
    Part^.Flags := 0;
    if Composite^.Description.Parts[Index].Required then
      Part^.Flags := Part^.Flags or DeviceAssemblyPartRequired;
    PartNode := Composite^.PartNodes[Index];
    if PartNode = nil then
      Continue;
    Part^.NodeId := PartNode^.Id;
    Part^.State := PartNode^.State;
    Part^.Flags := Part^.Flags or DeviceAssemblyPartPresent;
    if PartNode^.State = DeviceStateStarted then
      Part^.Flags := Part^.Flags or DeviceAssemblyPartStarted;
    CopyText(@Part^.Location[0], @PartNode^.Location[0], SizeOf(Part^.Location));
  end;
end;

procedure InitializeDeviceComposites;
var
  Hooks: TDeviceManagerHooks;
  Previous: LongWord;
begin
  InitializeMutex(ListLock);
  InitializeEvent(WorkerEvent, EventKindSynchronization, False);
  CompositeCount := 0;
  ResolveNeeded := False;
  ResolvedNodeCount := 0;
  ZeroMemory(@Hooks, SizeOf(Hooks));
  Hooks.IsHeld := @IsHeld;
  Hooks.BeforeBinding := @ResolveAll;
  Hooks.NodeRemoved := @NodeRemoved;
  Hooks.NodeFailed := @NodeFailed;
  RegisterDeviceManagerHooks(Hooks);
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  WorkerStarted := CreateSystemThread(@RunWorker, nil, WorkerPriority, 'Composites', False) <> nil;
  LeaveLedgerOwner(Previous);
end;

end.
