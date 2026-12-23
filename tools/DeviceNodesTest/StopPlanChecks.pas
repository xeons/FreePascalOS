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
  What a device action stops, and in which order (Io.DeviceStopPlanning),
  on a modelled laptop: an AMD GPIO controller, a DesignWare I2C
  controller with the touchpad (i2c-hid, its attention line connected
  through the GPIO controller) and a sensor below it, a device whose
  GpioIo line is described but unused, a consumer with a strong link to
  the GPIO controller, an xHCI controller that removes its children,
  and a USB4 host interface.
}
unit StopPlanChecks;

{$mode objfpc}
{$H+}

interface

uses
  DeviceTreeNodeChecks;

procedure TestStopPlans(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Io.DeviceStopPlanning;

type
  TModelLink = record
    Supplier: LongInt;
    Kind: LongWord;
    Flags: LongWord;
  end;

  TModelNode = record
    Parent: LongInt;
    Started: Boolean;
    Gone: Boolean;
    RemovesChildren: Boolean;
    Sequence: QWord;
    LinkCount: LongInt;
    Links: array[0..3] of TModelLink;
  end;

const
  NodeRoot = 0;
  NodeGpio = 1;
  NodeI2c = 2;
  NodeTouchpad = 3;
  NodeSensor = 4;
  NodeGpioIoUser = 5;
  NodeStrongUser = 6;
  NodeXhci = 7;
  NodeUsbDevice = 8;
  NodeUsbInterface = 9;
  NodeCount = 10;

var
  Model: array[0..NodeCount - 1] of TModelNode;

function Handle(Index: LongInt): Pointer;
begin
  if Index < 0 then
    Exit(nil);
  Result := @Model[Index];
end;

function IndexOf(Node: Pointer): LongInt;
begin
  Result := (PtrUInt(Node) - PtrUInt(@Model[0])) div SizeOf(TModelNode);
end;

function GraphNodeCount(Context: Pointer): LongInt;
begin
  Result := NodeCount;
end;

function GraphNodeAt(Context: Pointer; Index: LongInt): Pointer;
begin
  Result := Handle(Index);
end;

function GraphParentOf(Context: Pointer; Node: Pointer): Pointer;
begin
  Result := Handle(Model[IndexOf(Node)].Parent);
end;

function GraphIsGone(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := Model[IndexOf(Node)].Gone;
end;

function GraphLinkCount(Context: Pointer; Node: Pointer): LongInt;
begin
  Result := Model[IndexOf(Node)].LinkCount;
end;

function GraphLinkAt(Context: Pointer; Node: Pointer; Index: LongInt; out Kind, Flags: LongWord): Pointer;
begin
  Kind := Model[IndexOf(Node)].Links[Index].Kind;
  Flags := Model[IndexOf(Node)].Links[Index].Flags;
  Result := Handle(Model[IndexOf(Node)].Links[Index].Supplier);
end;

function GraphRemovesChildren(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := Model[IndexOf(Node)].RemovesChildren;
end;

function GraphIsStarted(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := Model[IndexOf(Node)].Started;
end;

function GraphStartSequence(Context: Pointer; Node: Pointer): QWord;
begin
  Result := Model[IndexOf(Node)].Sequence;
end;

function MakeGraph: TStopGraph;
begin
  Result.Context := nil;
  Result.NodeCount := @GraphNodeCount;
  Result.NodeAt := @GraphNodeAt;
  Result.ParentOf := @GraphParentOf;
  Result.IsGone := @GraphIsGone;
  Result.LinkCount := @GraphLinkCount;
  Result.LinkAt := @GraphLinkAt;
  Result.RemovesChildren := @GraphRemovesChildren;
  Result.IsStarted := @GraphIsStarted;
  Result.StartSequence := @GraphStartSequence;
end;

procedure SetNode(Index, Parent: LongInt; Sequence: QWord);
begin
  FillChar(Model[Index], SizeOf(TModelNode), 0);
  Model[Index].Parent := Parent;
  Model[Index].Started := True;
  Model[Index].Sequence := Sequence;
end;

procedure AddLink(Index, Supplier: LongInt; Kind, Flags: LongWord);
begin
  Model[Index].Links[Model[Index].LinkCount].Supplier := Supplier;
  Model[Index].Links[Model[Index].LinkCount].Kind := Kind;
  Model[Index].Links[Model[Index].LinkCount].Flags := Flags;
  Inc(Model[Index].LinkCount);
end;

procedure BuildModel;
begin
  SetNode(NodeRoot, -1, 1);
  SetNode(NodeGpio, NodeRoot, 2);
  SetNode(NodeI2c, NodeRoot, 3);
  SetNode(NodeTouchpad, NodeI2c, 5);
  SetNode(NodeSensor, NodeI2c, 4);
  SetNode(NodeGpioIoUser, NodeRoot, 6);
  SetNode(NodeStrongUser, NodeRoot, 7);
  SetNode(NodeXhci, NodeRoot, 8);
  SetNode(NodeUsbDevice, NodeXhci, 9);
  SetNode(NodeUsbInterface, NodeUsbDevice, 10);
  Model[NodeXhci].RemovesChildren := True;
  { The touchpad's GpioInt (weak in ACPI), connected now. }
  AddLink(NodeTouchpad, NodeGpio, DeviceLinkInterrupt, DeviceLinkWeak or DeviceLinkInUse);
  { The sensor's GpioInt, not connected (its driver polls). }
  AddLink(NodeSensor, NodeGpio, DeviceLinkInterrupt, DeviceLinkWeak);
  AddLink(NodeGpioIoUser, NodeGpio, DeviceLinkGpio, DeviceLinkWeak);
  AddLink(NodeStrongUser, NodeGpio, DeviceLinkClock, 0);
end;

function Place(constref Plan: TStopPlan; Index: LongInt): LongInt;
var
  Member: LongInt;
  Position: LongInt;
begin
  Member := StopPlanIndexOf(Plan, Handle(Index));
  for Position := 0 to Plan.StopCount - 1 do
    if Plan.StopOrder[Position] = Member then
      Exit(Position);
  Result := -1;
end;

function Member(constref Plan: TStopPlan; Index: LongInt): Boolean;
begin
  Result := StopPlanIndexOf(Plan, Handle(Index)) >= 0;
end;

procedure PlanFor(constref Graph: TStopGraph; Target: LongInt; out Plan: TStopPlan);
begin
  BuildStopPlan(Graph, Handle(Target), Plan);
  OrderStopPlan(Graph, Plan);
end;

procedure TestStopPlans(Check: TCheckRoutine);
var
  Graph: TStopGraph;
  Plan: TStopPlan;
  Index: LongInt;
begin
  Check(StopFollowsLink(DeviceLinkClock, 0), 'stop plan: a strong link is followed');
  Check(not StopFollowsLink(DeviceLinkInterrupt, DeviceLinkWeak), 'stop plan: a weak link is not followed');
  Check(StopFollowsLink(DeviceLinkInterrupt, DeviceLinkWeak or DeviceLinkInUse),
    'stop plan: a weak link in use is followed');
  Check(not StopFollowsLink(DeviceLinkParent, 0), 'stop plan: the parent link is the tree''s');
  Check(not StopFollowsLink(DeviceLinkClock, DeviceLinkDroppedCycle), 'stop plan: a dropped cycle is not followed');

  BuildModel;
  Graph := MakeGraph;

  { The GPIO controller: the touchpad (its line in use) and the strong
    consumer stop first; the sensor and the GpioIo user stay. }
  PlanFor(Graph, NodeGpio, Plan);
  Check(Member(Plan, NodeTouchpad) and Member(Plan, NodeStrongUser), 'GPIO stop: its consumers in the plan');
  Check(not Member(Plan, NodeSensor), 'GPIO stop: the sensor''s unconnected line is not followed');
  Check(not Member(Plan, NodeGpioIoUser), 'GPIO stop: an unused GpioIo line is not followed');
  Check(not Member(Plan, NodeI2c), 'GPIO stop: the touchpad''s controller is not a consumer');
  Check(Plan.StopCount = 3, 'GPIO stop: three stops, ' + IntToStr(Plan.StopCount));
  Check((Place(Plan, NodeTouchpad) < Place(Plan, NodeGpio)) and (Place(Plan, NodeStrongUser) < Place(Plan, NodeGpio)),
    'GPIO stop: the consumers before the controller');
  Check(Plan.Members[StopPlanIndexOf(Plan, Handle(NodeTouchpad))].Relation = StopRelationConsumer,
    'GPIO stop: the touchpad as a consumer');

  { The touchpad's line disconnected (its driver stopped): the GPIO
    controller stops on its own consumers only. }
  Model[NodeTouchpad].Links[0].Flags := DeviceLinkWeak;
  PlanFor(Graph, NodeGpio, Plan);
  Check(not Member(Plan, NodeTouchpad), 'GPIO stop: a disconnected line is not followed');
  Model[NodeTouchpad].Links[0].Flags := DeviceLinkWeak or DeviceLinkInUse;

  { The I2C controller: its devices first, the latest started first. }
  PlanFor(Graph, NodeI2c, Plan);
  Check(Member(Plan, NodeTouchpad) and Member(Plan, NodeSensor), 'I2C stop: its devices in the plan');
  Check(not Member(Plan, NodeGpio), 'I2C stop: the GPIO controller is a supplier, not stopped');
  Check(Plan.StopCount = 3, 'I2C stop: three stops');
  Check((Place(Plan, NodeTouchpad) = 0) and (Place(Plan, NodeSensor) = 1) and (Place(Plan, NodeI2c) = 2),
    'I2C stop: touchpad (started last), sensor, controller');

  { The touchpad alone. }
  PlanFor(Graph, NodeTouchpad, Plan);
  Check((Plan.Count = 1) and (Plan.StopCount = 1), 'touchpad stop: only itself');

  { A removed device is neither planned nor stopped. }
  Model[NodeSensor].Gone := True;
  PlanFor(Graph, NodeI2c, Plan);
  Check(not Member(Plan, NodeSensor) and (Plan.StopCount = 2), 'I2C stop: a removed node is left out');
  Model[NodeSensor].Gone := False;

  { A stopped device is in the plan (it is restarted with it) but not
    stopped again. }
  Model[NodeSensor].Started := False;
  PlanFor(Graph, NodeI2c, Plan);
  Check(Member(Plan, NodeSensor) and not Plan.Members[StopPlanIndexOf(Plan, Handle(NodeSensor))].Stops,
    'I2C stop: a stopped device is not stopped again');
  Model[NodeSensor].Started := True;

  { The xHCI controller takes its devices away itself. }
  PlanFor(Graph, NodeXhci, Plan);
  Check(Member(Plan, NodeUsbDevice) and Member(Plan, NodeUsbInterface), 'xHCI stop: its devices in the plan');
  Check(Plan.Members[StopPlanIndexOf(Plan, Handle(NodeUsbDevice))].ByBus and
    Plan.Members[StopPlanIndexOf(Plan, Handle(NodeUsbInterface))].ByBus, 'xHCI stop: they go with the bus');
  Check(Plan.StopCount = 1, 'xHCI stop: only the controller stops');

  { The whole machine: every member once, each after what depends on
    it. }
  PlanFor(Graph, NodeRoot, Plan);
  Check(not Plan.Overflow, 'root stop: no overflow');
  for Index := 0 to NodeCount - 1 do
    if not Model[Index].RemovesChildren and (Model[Index].Parent >= 0) and (Model[Index].Parent <> NodeXhci) and
       (Model[Model[Index].Parent].Parent <> NodeXhci) then
      Check(Place(Plan, Index) < Place(Plan, Model[Index].Parent),
        'root stop: node ' + IntToStr(Index) + ' before its parent');
  Check(Place(Plan, NodeTouchpad) < Place(Plan, NodeGpio), 'root stop: the touchpad before the GPIO controller');
  Check(Place(Plan, NodeStrongUser) < Place(Plan, NodeGpio), 'root stop: the strong user before the GPIO controller');
end;

end.
