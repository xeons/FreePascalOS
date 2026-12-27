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
  Composite nodes and function sub-nodes (docs/architecture/
  device-nodes.md, "Composites and sub-nodes"): the sub-node rules and
  their ranks (Io.SubFunctionMatching) on the codecs of the Framework 16
  and the MSI GE76; a composite's readiness, its parts' search, its wait
  text and part loss (Io.CompositeAssembly) on HDMI audio's composite as
  its parts come and go; and what a stop takes down first
  (Io.DeviceStopPlanning) on a modelled machine with a GPU, an HD Audio
  controller, its codecs, the display-audio composite and an embedded
  controller with its cells.
}
unit AssemblyChecks;

{$mode objfpc}
{$H+}

interface

uses
  DeviceTreeNodeChecks;

procedure TestAssembly(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.SubFunctionMatching,
  Io.CompositeAssembly,
  Io.DeviceStopPlanning;

{ --- Sub-node rules ------------------------------------------------------------------ }

function Codec(VendorId, DeviceId, SubsystemVendorId, SubsystemId: Word): TSubFunctionIdentity;
begin
  FillChar(Result, SizeOf(Result), 0);
  StrPCopy(@Result.Name[0], HdAudioCodecFunction);
  Result.HasCodecIdentity := True;
  Result.VendorId := VendorId;
  Result.DeviceId := DeviceId;
  Result.Revision := $100002;
  Result.SubsystemVendorId := SubsystemVendorId;
  Result.SubsystemId := SubsystemId;
  Result.FunctionType := 1;
end;

function Named(const Name: string): TSubFunctionIdentity;
begin
  FillChar(Result, SizeOf(Result), 0);
  StrPCopy(@Result.Name[0], Name);
end;

const
  RuleGeneric = 0;
  RuleRealtek = 1;
  RuleIntelHdmi = 2;
  RuleAmdHdmi = 3;
  RuleNvidiaHdmi = 4;
  RuleFrameworkBoard = 5;
  RuleHwmon = 6;
  RuleCount = 7;

var
  Rules: array[0..RuleCount] of TDeviceMatch;

procedure BuildRules;
begin
  { As the drivers register them (Drivers.HdAudio.CodecDriver,
    .HdmiCodec, Drivers.ChromeEcCellDrivers). }
  Rules[RuleGeneric] := SubFunctionNameMatch(DeviceBusSubFunction, HdAudioCodecFunction, DeviceRankGenericFallback,
    Pointer(RuleGeneric));
  Rules[RuleRealtek] := HdAudioVendorMatch($10EC, Pointer(RuleRealtek));
  Rules[RuleIntelHdmi] := HdAudioCodecMatch($8086, $2800, 0, Pointer(RuleIntelHdmi));
  Rules[RuleIntelHdmi].DeviceIdLast := $28FF;
  Rules[RuleAmdHdmi] := HdAudioCodecMatch($1002, $AA01, 0, Pointer(RuleAmdHdmi));
  Rules[RuleNvidiaHdmi] := HdAudioVendorMatch($10DE, Pointer(RuleNvidiaHdmi));
  Rules[RuleFrameworkBoard] := HdAudioCodecMatch($10EC, $0295, 0, Pointer(RuleFrameworkBoard));
  Rules[RuleFrameworkBoard].SubsystemVendorId := $F111;
  Rules[RuleHwmon] := SubFunctionNameMatch(DeviceBusSubFunction, 'cros-ec.hwmon', 0, Pointer(RuleHwmon));
  Rules[RuleCount] := EndOfMatches;
end;

function BestRule(constref Identity: TSubFunctionIdentity): LongInt;
var
  Best: PDeviceMatch;
begin
  Best := BestSubFunctionMatch(@Rules[0], DeviceBusSubFunction, Identity);
  if Best = nil then
    Exit(-1);
  Result := LongInt(PtrUInt(Best^.Data));
end;

function RuleText(Index: LongInt): string;
var
  Text: TMatchText;
begin
  FormatSubFunctionRule(Rules[Index], Text);
  Result := StrPas(@Text[0]);
end;

procedure TestSubFunctionRules(Check: TCheckRoutine);
var
  Identity: TSubFunctionIdentity;
  Identifiers: array[0..255] of Char;
  Count: Integer;
begin
  BuildRules;
  Check(SubFunctionMatchRank(Rules[RuleGeneric]) = DeviceRankGenericFallback, 'sub-node rule: the generic codec rule ranks last');
  Check(SubFunctionMatchRank(Rules[RuleRealtek]) = DeviceRankClass, 'sub-node rule: a vendor rule ranks as a class');
  Check(SubFunctionMatchRank(Rules[RuleIntelHdmi]) = DeviceRankVendorDevice, 'sub-node rule: a vendor and device range');
  Check(SubFunctionMatchRank(Rules[RuleFrameworkBoard]) = DeviceRankSubsystem, 'sub-node rule: a board''s subsystem rule');
  Check(SubFunctionMatchRank(Rules[RuleHwmon]) = DeviceRankCompatible, 'sub-node rule: a name rule ranks as compatible');

  { QEMU's codecs: only the generic driver takes them. }
  Check(BestRule(Codec($1AF4, $0022, $1AF4, $0022)) = RuleGeneric, 'QEMU hda-duplex: hda-codec-generic');
  { The Framework 16's ALC295 (subsystem f111:0006): the board's rule
    beats the vendor's. }
  Check(BestRule(Codec($10EC, $0295, $F111, $0006)) = RuleFrameworkBoard, 'Framework ALC295: the board''s rule');
  { Another vendor's board with the ALC295: Realtek's driver. }
  Check(BestRule(Codec($10EC, $0295, $1462, $1293)) = RuleRealtek, 'MSI ALC295: hda-codec-realtek');
  Check(BestRule(Codec($10EC, $1220, $1462, $1293)) = RuleRealtek, 'MSI ALC1220: hda-codec-realtek');
  { The GE76's Alder Lake display codec 8086:281c, in the range. }
  Check(BestRule(Codec($8086, $281C, $8086, $0101)) = RuleIntelHdmi, 'Intel ADL-P HDMI codec: hda-codec-hdmi');
  Check(BestRule(Codec($8086, $2900, $8086, $0101)) = RuleGeneric, 'an Intel codec past the range: generic');
  Check(BestRule(Codec($1002, $AA01, $00AA, $0100)) = RuleAmdHdmi, 'AMD HDMI codec: hda-codec-hdmi');
  Check(BestRule(Codec($10DE, $00A3, $10DE, $0101)) = RuleNvidiaHdmi, 'NVIDIA HDMI codec: by its vendor');
  { A name rule needs the name, and a codec rule a codec's identity. }
  Check(BestRule(Named('cros-ec.hwmon')) = RuleHwmon, 'cros-ec.hwmon: its cell driver');
  Check(BestRule(Named('cros-ec.charge-control')) = -1, 'cros-ec.charge-control: none of these rules');
  Identity := Named(HdAudioCodecFunction);
  Check(BestRule(Identity) = RuleGeneric, 'a codec without its identity: only the name rule');

  Check(RuleText(RuleIntelHdmi) = 'hdaudio:v80862800-28FF', 'the Intel range rule''s text: ' + RuleText(RuleIntelHdmi));
  Check(RuleText(RuleHwmon) = 'sub:cros-ec.hwmon', 'a name rule''s text: ' + RuleText(RuleHwmon));
  Check(RuleText(RuleFrameworkBoard) = 'hdaudio:v10EC0295sF111****', 'the board rule''s text: ' +
    RuleText(RuleFrameworkBoard));

  Identity := Codec($10EC, $0295, $F111, $0006);
  Count := FormatSubFunctionIdentifiers(DeviceBusSubFunction, Identity, @Identifiers[0], 4);
  Check(Count >= 2, 'codec identifiers: at least two, ' + IntToStr(Count));
end;

{ --- Composites ---------------------------------------------------------------------- }

type
  PModelPartNode = ^TModelPartNode;
  TModelPartNode = record
    Gone: Boolean;
    Kind: LongInt;
  end;

const
  KindCodec = 1;
  KindDisplay = 2;
  KindOther = 3;
  PartCodec = 0;
  PartDisplay = 1;

var
  PartNodes: array[0..4] of TModelPartNode;

function PartNodeCount(Context: Pointer): LongInt;
begin
  Result := Length(PartNodes);
end;

function PartNodeAt(Context: Pointer; Index: LongInt): Pointer;
begin
  Result := @PartNodes[Index];
end;

function PartNodeGone(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := PModelPartNode(Node)^.Gone;
end;

{ Part 0 takes a codec, part 1 a display. }
function PartTakes(Context: Pointer; Composite: Pointer; PartIndex: LongInt; Node: Pointer): Boolean;
begin
  if PartIndex = PartCodec then
    Result := PModelPartNode(Node)^.Kind = KindCodec
  else
    Result := PModelPartNode(Node)^.Kind = KindDisplay;
end;

function WaitText(const Parts: array of TCompositePartView): string;
const
  Roles: array[0..1] of PChar = ('codec', 'display');
var
  Text: array[0..255] of Char;
begin
  DescribeCompositeWait(Parts, Roles, 2, @Text[0], SizeOf(Text));
  Result := StrPas(@Text[0]);
end;

procedure TestCompositeAssembly(Check: TCheckRoutine);
var
  Graph: TCompositeGraph;
  Parts: array[0..1] of TCompositePartView;
  Taken: array[0..1] of Pointer;
  Composite: Pointer;
  Found: Pointer;
begin
  Graph.Context := nil;
  Graph.NodeCount := @PartNodeCount;
  Graph.NodeAt := @PartNodeAt;
  Graph.IsGone := @PartNodeGone;
  Graph.PartTakes := @PartTakes;
  FillChar(PartNodes, SizeOf(PartNodes), 0);
  PartNodes[0].Kind := KindOther;
  PartNodes[1].Kind := KindCodec;
  { The composite itself (also of the codec's kind: never its own part). }
  PartNodes[2].Kind := KindCodec;
  Composite := @PartNodes[2];
  PartNodes[3].Kind := KindOther;
  PartNodes[4].Kind := KindOther;

  { The HDMI codec started, the GPU's display driver not there yet. }
  Parts[PartCodec].Required := True;
  Parts[PartCodec].Condition := PartStarted;
  Parts[PartDisplay].Required := True;
  Parts[PartDisplay].Condition := PartWithoutNode;
  Check(CompositeReadinessOf(Parts, 2) = CompositeMissingParts, 'composite: a required part without a node');
  Check(FirstPartWaitedFor(Parts, 2) = PartDisplay, 'composite: it waits for the display');
  Check(WaitText(Parts) = 'waits for its parts: display (no node yet)', 'composite wait: ' + WaitText(Parts));
  Taken[0] := @PartNodes[1];
  Check(FindPartNode(Graph, Composite, PartDisplay, Taken, 1) = nil, 'composite: no display node to take');
  Check(FindPartNode(Graph, Composite, PartCodec, Taken, 0) = @PartNodes[1],
    'composite: the codec part takes the codec, not the composite itself');
  Check(FindPartNode(Graph, Composite, PartCodec, Taken, 1) = nil, 'composite: a node taken by a part is not taken again');

  { The GPU's node appears (bound later). }
  PartNodes[3].Kind := KindDisplay;
  Found := FindPartNode(Graph, Composite, PartDisplay, Taken, 1);
  Check(Found = @PartNodes[3], 'composite: the display part finds the GPU''s node');
  Parts[PartDisplay].Condition := PartPending;
  Check(CompositeReadinessOf(Parts, 2) = CompositeWaitingForParts, 'composite: waiting while the display starts');
  Check(WaitText(Parts) = 'waits for its parts: display (not started)', 'composite wait: ' + WaitText(Parts));
  Parts[PartDisplay].Condition := PartStarted;
  Check(CompositeReadinessOf(Parts, 2) = CompositeReady, 'composite: ready with both parts started');
  Check(FirstPartWaitedFor(Parts, 2) = -1, 'composite: waits for nothing');
  Check(WaitText(Parts) = 'waits for its parts: none', 'composite wait when ready: ' + WaitText(Parts));

  { The GPU's driver fails, then its node goes. }
  Parts[PartDisplay].Condition := PartNotWorking;
  Check(CompositeReadinessOf(Parts, 2) = CompositeWaitingForParts, 'composite: a failed part holds it back');
  Check(WaitText(Parts) = 'waits for its parts: display (not working)', 'composite wait: ' + WaitText(Parts));
  Check(PartLossStopsComposite(True, True), 'composite: a running composite stops when a required part goes');
  Check(not PartLossStopsComposite(True, False), 'composite: an optional part''s loss does not stop it');
  Check(not PartLossStopsComposite(False, True), 'composite: a waiting composite has nothing to stop');
  PartNodes[3].Gone := True;
  Check(FindPartNode(Graph, Composite, PartDisplay, Taken, 1) = nil, 'composite: a removed node is not a part');
  Parts[PartDisplay].Condition := PartWithoutNode;
  Check(CompositeReadinessOf(Parts, 2) = CompositeMissingParts, 'composite: back to a missing part');

  { The GPU comes back on another node (rescanned). }
  PartNodes[4].Kind := KindDisplay;
  Check(FindPartNode(Graph, Composite, PartDisplay, Taken, 1) = @PartNodes[4], 'composite: the part returns');

  { An optional part missing does not hold it. }
  Parts[PartDisplay].Required := False;
  Check(CompositeReadinessOf(Parts, 2) = CompositeReady, 'composite: an optional part need not be there');
end;

{ --- Stop ordering ---------------------------------------------------------------- }

type
  TModelLink = record
    Supplier: LongInt;
    Kind: LongWord;
  end;

  TModelNode = record
    Parent: LongInt;
    Started: Boolean;
    Gone: Boolean;
    Sequence: QWord;
    LinkCount: LongInt;
    Links: array[0..1] of TModelLink;
  end;

const
  NodeRoot = 0;
  NodeGpu = 1;
  NodeAudio = 2;
  NodeCodecAnalog = 3;
  NodeCodecHdmi = 4;
  NodeDisplayAudio = 5;
  NodeEc = 6;
  NodeHwmon = 7;
  NodeCharge = 8;
  NodeKeyboardLeds = 9;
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
  Flags := 0;
  Result := Handle(Model[IndexOf(Node)].Links[Index].Supplier);
end;

function GraphRemovesChildren(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := False;
end;

function GraphIsStarted(Context: Pointer; Node: Pointer): Boolean;
begin
  Result := Model[IndexOf(Node)].Started;
end;

function GraphStartSequence(Context: Pointer; Node: Pointer): QWord;
begin
  Result := Model[IndexOf(Node)].Sequence;
end;

procedure SetNode(Index, Parent: LongInt; Sequence: QWord);
begin
  FillChar(Model[Index], SizeOf(TModelNode), 0);
  Model[Index].Parent := Parent;
  Model[Index].Started := True;
  Model[Index].Sequence := Sequence;
end;

procedure AddLink(Index, Supplier: LongInt; Kind: LongWord);
begin
  Model[Index].Links[Model[Index].LinkCount].Supplier := Supplier;
  Model[Index].Links[Model[Index].LinkCount].Kind := Kind;
  Inc(Model[Index].LinkCount);
end;

{ A laptop: the GPU (bound after the audio controller, as on the
  GE76), the HD Audio controller with an analog and an HDMI codec, the
  display-audio composite (made by the HDMI codec's driver, below it,
  a part link to the GPU), the embedded controller with three cells. }
procedure BuildModel;
begin
  SetNode(NodeRoot, -1, 1);
  SetNode(NodeAudio, NodeRoot, 2);
  SetNode(NodeCodecAnalog, NodeAudio, 3);
  SetNode(NodeCodecHdmi, NodeAudio, 4);
  SetNode(NodeGpu, NodeRoot, 5);
  SetNode(NodeDisplayAudio, NodeCodecHdmi, 6);
  AddLink(NodeDisplayAudio, NodeCodecHdmi, DeviceLinkCompositePart);
  AddLink(NodeDisplayAudio, NodeGpu, DeviceLinkCompositePart);
  SetNode(NodeEc, NodeRoot, 7);
  SetNode(NodeHwmon, NodeEc, 8);
  SetNode(NodeCharge, NodeEc, 9);
  SetNode(NodeKeyboardLeds, NodeEc, 10);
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

procedure PlanFor(constref Graph: TStopGraph; Target: LongInt; out Plan: TStopPlan);
begin
  BuildStopPlan(Graph, Handle(Target), Plan);
  OrderStopPlan(Graph, Plan);
end;

procedure TestAssemblyStops(Check: TCheckRoutine);
var
  Graph: TStopGraph;
  Plan: TStopPlan;
begin
  Check(StopFollowsLink(DeviceLinkCompositePart, 0), 'assembly stop: a composite part link is followed');
  BuildModel;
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

  { The GPU (its display driver): the composite first, the codecs stay. }
  PlanFor(Graph, NodeGpu, Plan);
  Check(Plan.StopCount = 2, 'GPU stop: two stops, ' + IntToStr(Plan.StopCount));
  Check(Place(Plan, NodeDisplayAudio) < Place(Plan, NodeGpu), 'GPU stop: display audio before the GPU');
  Check((Place(Plan, NodeCodecHdmi) = -1) and (Place(Plan, NodeAudio) = -1),
    'GPU stop: the HDMI codec and the controller keep running');
  Check(Plan.Members[StopPlanIndexOf(Plan, Handle(NodeDisplayAudio))].Relation = StopRelationConsumer,
    'GPU stop: display audio as a consumer');

  { The audio controller: the composite, then the codecs (latest first),
    then the controller; the GPU stays. }
  PlanFor(Graph, NodeAudio, Plan);
  Check(Plan.StopCount = 4, 'audio controller stop: four stops, ' + IntToStr(Plan.StopCount));
  Check(Place(Plan, NodeDisplayAudio) < Place(Plan, NodeCodecHdmi), 'audio stop: display audio before its codec');
  Check(Place(Plan, NodeCodecHdmi) < Place(Plan, NodeCodecAnalog), 'audio stop: the later codec first');
  Check(Place(Plan, NodeCodecAnalog) < Place(Plan, NodeAudio), 'audio stop: the codecs before the controller');
  Check(Place(Plan, NodeGpu) = -1, 'audio stop: the GPU keeps running');

  { One codec: only it (the analog codec has no dependants). }
  PlanFor(Graph, NodeCodecAnalog, Plan);
  Check((Plan.Count = 1) and (Plan.StopCount = 1), 'analog codec stop: only itself');
  PlanFor(Graph, NodeCodecHdmi, Plan);
  Check((Plan.StopCount = 2) and (Place(Plan, NodeDisplayAudio) = 0), 'HDMI codec stop: its composite first');

  { The embedded controller: its cells first, the latest made first. }
  PlanFor(Graph, NodeEc, Plan);
  Check(Plan.StopCount = 4, 'EC stop: four stops');
  Check((Place(Plan, NodeKeyboardLeds) = 0) and (Place(Plan, NodeCharge) = 1) and (Place(Plan, NodeHwmon) = 2) and
    (Place(Plan, NodeEc) = 3), 'EC stop: keyboard-leds, charge-control, hwmon, then the controller');
  PlanFor(Graph, NodeHwmon, Plan);
  Check((Plan.Count = 1) and (Plan.StopCount = 1), 'hwmon cell stop: only itself');

  { The composite already stopped (it waits for its parts): the GPU
    stops alone. }
  Model[NodeDisplayAudio].Started := False;
  PlanFor(Graph, NodeGpu, Plan);
  Check(Plan.StopCount = 1, 'GPU stop with a waiting composite: only the GPU');
end;

procedure TestAssembly(Check: TCheckRoutine);
begin
  TestSubFunctionRules(Check);
  TestCompositeAssembly(Check);
  TestAssemblyStops(Check);
end;

end.
