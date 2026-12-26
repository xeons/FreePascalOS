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
  The answers of /dev/devices's queries (Abi.Devices.inc): the records
  filled from the device tree under its lock, each with the generation
  it was read at.
}
unit Io.DeviceQueries;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  { Fills in the user-mode part of a node's binding (its mode, relay,
    host process and restarts) when a relay drives it; set by the relay
    (Relay.Devices). }
  TDescribeUserModeBinding = procedure(NodeId: QWord; var Binding: TAbiDeviceBinding);

var
  DescribeUserModeBinding: TDescribeUserModeBinding = nil;

procedure FillSnapshotInfo(out Info: TAbiDevicesSnapshotInfo);
procedure ListDeviceNodes(var List: TAbiDevicesNodeList);
{ Buffer holds a part's record (Length bytes) with its header filled
  in; ErrorNone, ErrorNotFound (no such node) or ErrorInvalidArgument
  (an unknown part, or the wrong size for it). }
function DescribeDeviceNode(Buffer: Pointer; Length: QWord; ShowAddresses: Boolean): LongInt;
procedure ListDeviceDrivers(var List: TAbiDevicesDriverList);
function DescribeDeviceDriver(var Matches: TAbiDeviceDriverMatches): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DeviceEvents,
  Io.LedgerQueries,
  Io.SubFunctions,
  Io.DeviceComposites,
  Io.PciBus,
  Io.RuntimePower,
  Io.DeviceCounters,
  Io.DevicePowerQueries,
  PendingManagerAbi,
  Io.DeviceTrace;

procedure FillSnapshotInfo(out Info: TAbiDevicesSnapshotInfo);
begin
  ZeroMemory(@Info, SizeOf(Info));
  Info.Version := DevicesAbiVersion;
  LockDeviceTree;
  Info.Generation := DeviceTreeGeneration;
  Info.NodeCount := LongWord(DeviceNodeCount);
  UnlockDeviceTree;
  Info.DriverCount := LongWord(DeviceDriverCount);
  Info.LastEventSequence := LastDeviceEventSequence;
end;

procedure Summarize(Node: PDeviceNode; out Summary: TAbiDeviceNodeSummary);
begin
  ZeroMemory(@Summary, SizeOf(Summary));
  Summary.Id := Node^.Id;
  if Node^.Parent <> nil then
    Summary.ParentId := Node^.Parent^.Id;
  Summary.Bus := Node^.Bus;
  Summary.State := Node^.State;
  Summary.StatusCode := Node^.StatusCode;
  Summary.Flags := Node^.Flags and DeviceNodeFlagsShown;
  CopyText(@Summary.Location[0], @Node^.Location[0], SizeOf(Summary.Location));
  CopyText(@Summary.Name[0], @Node^.Name[0], SizeOf(Summary.Name));
  if Node^.Driver <> nil then
    CopyText(@Summary.Driver[0], Node^.Driver^.Name, SizeOf(Summary.Driver));
end;

procedure ListDeviceNodes(var List: TAbiDevicesNodeList);
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  List.Count := 0;
  List.More := 0;
  LockDeviceTree;
  List.Generation := DeviceTreeGeneration;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if Node^.Id <= List.AfterNode then
      Continue;
    if (List.Parent <> 0) and ((Node^.Parent = nil) or (Node^.Parent^.Id <> List.Parent)) then
      Continue;
    if List.Count >= DevicesNodePageSize then
    begin
      List.More := 1;
      Break;
    end;
    Summarize(Node, List.Nodes[List.Count]);
    Inc(List.Count);
  end;
  UnlockDeviceTree;
end;

{ --- Parts (the tree's lock held) --------------------------------------------- }

procedure DescribeIdentity(Node: PDeviceNode; var Identity: TAbiDeviceIdentity);
begin
  Summarize(Node, Identity.Summary);
  CopyText(@Identity.StatusCodeText[0], DeviceStatusCodeText(Node^.StatusCode), SizeOf(Identity.StatusCodeText));
  CopyText(@Identity.StatusText[0], @Node^.StatusText[0], SizeOf(Identity.StatusText));
  CopyText(@Identity.FirmwarePath[0], @Node^.FirmwarePath[0], SizeOf(Identity.FirmwarePath));
  Identity.CreatedTime := Node^.CreatedTime;
  Identity.StateTime := Node^.StateTime;
end;

{ A USB node's in the PCI fields' places: the vendor and product, the
  class triple (the interface's on an interface's node); the release
  is in the properties. }
procedure DescribeUsbIdentity(Node: PDeviceNode; var Identifiers: TAbiDeviceIdentifiers);
begin
  Identifiers.VendorId := Node^.Usb.VendorId;
  Identifiers.DeviceId := Node^.Usb.ProductId;
  if Node^.Usb.IsInterface then
    Identifiers.ClassCode := (LongWord(Node^.Usb.InterfaceClass) shl 16) or
      (LongWord(Node^.Usb.InterfaceSubclass) shl 8) or Node^.Usb.InterfaceProtocol
  else
    Identifiers.ClassCode := (LongWord(Node^.Usb.DeviceClass) shl 16) or (LongWord(Node^.Usb.DeviceSubclass) shl 8) or
      Node^.Usb.DeviceProtocol;
end;

procedure DescribeIdentifiers(Node: PDeviceNode; var Identifiers: TAbiDeviceIdentifiers);
var
  Index: LongInt;
begin
  Identifiers.VendorId := Node^.Pci.VendorId;
  Identifiers.DeviceId := Node^.Pci.DeviceId;
  Identifiers.SubsystemVendorId := Node^.Pci.SubsystemVendorId;
  Identifiers.SubsystemId := Node^.Pci.SubsystemId;
  Identifiers.ClassCode := Node^.Pci.ClassCode;
  Identifiers.Revision := Node^.Pci.Revision;
  Identifiers.HeaderType := Node^.PciHeaderType;
  if Node^.Bus = DeviceBusUsb then
    DescribeUsbIdentity(Node, Identifiers);
  Identifiers.Count := LongWord(Node^.IdentifierCount);
  for Index := 0 to Node^.IdentifierCount - 1 do
    CopyText(@Identifiers.Identifiers[Index].Text[0], @Node^.Identifiers[Index][0], DeviceIdentifierLength);
end;

procedure DescribeProperties(Node: PDeviceNode; var Properties: TAbiDeviceProperties);
var
  Index: LongInt;
begin
  Properties.Count := LongWord(Node^.PropertyCount);
  for Index := 0 to Node^.PropertyCount - 1 do
    Properties.Properties[Index] := Node^.Properties[Index];
  { Runtime power's state as it is now (Io.RuntimePower), for Device
    Manager: made here, never stored. }
  if Node^.PropertyCount < DeviceMaximumProperties then
  begin
    Index := Node^.PropertyCount;
    DescribeRuntimePower(Node, @Properties.Properties[Index].Text[0], DevicePropertyTextLength);
    if Properties.Properties[Index].Text[0] <> #0 then
    begin
      CopyText(@Properties.Properties[Index].Name[0], 'power.runtime', DevicePropertyNameLength);
      Properties.Properties[Index].Kind := DevicePropertyText;
      Properties.Count := LongWord(Index + 1);
    end;
  end;
end;

procedure DescribeBinding(Node: PDeviceNode; var Binding: TAbiDeviceBinding);
var
  Index: LongInt;
  Candidate: ^TAbiDeviceCandidate;
  Rule: TMatchText;
begin
  if (Node^.Driver <> nil) and (Node^.Match <> nil) then
  begin
    CopyText(@Binding.Driver[0], Node^.Driver^.Name, SizeOf(Binding.Driver));
    FormatMatchRule(Node^.Match^, Rule);
    CopyText(@Binding.Rule[0], @Rule[0], SizeOf(Binding.Rule));
    Binding.Rank := MatchRank(Node^.Match^);
    { The rank the rule won with (an ACPI id's depends on which of the
      device's ids it named). }
    for Index := 0 to Node^.CandidateCount - 1 do
      if Node^.Candidates[Index].Outcome = DeviceCandidateWon then
        Binding.Rank := Node^.Candidates[Index].Rank;
  end;
  Binding.DriverMode := DeviceDriverModeKernel;
  if (Node^.Driver <> nil) and Assigned(DescribeUserModeBinding) then
    DescribeUserModeBinding(Node^.Id, Binding);
  Binding.CandidateCount := LongWord(Node^.CandidateCount);
  for Index := 0 to Node^.CandidateCount - 1 do
  begin
    Candidate := @Binding.Candidates[Index];
    CopyText(@Candidate^.Driver[0], DeviceDriverAt(Node^.Candidates[Index].DriverIndex)^.Name,
      SizeOf(Candidate^.Driver));
    FormatMatchRule(Node^.Candidates[Index].Match^, Rule);
    CopyText(@Candidate^.Rule[0], @Rule[0], SizeOf(Candidate^.Rule));
    Candidate^.Rank := Node^.Candidates[Index].Rank;
    Candidate^.Outcome := Node^.Candidates[Index].Outcome;
    if Candidate^.Outcome = 0 then
      Candidate^.Outcome := DeviceCandidateNotTried;
    CopyText(@Candidate^.Text[0], @Node^.CandidateText[Index][0], SizeOf(Candidate^.Text));
  end;
end;

procedure DescribeResources(Node: PDeviceNode; var Resources: TAbiDeviceResources; ShowAddresses: Boolean);
var
  Index: LongInt;
  Resource: ^TAbiDeviceResource;
begin
  Resources.Count := LongWord(Node^.ResourceCount);
  for Index := 0 to Node^.ResourceCount - 1 do
  begin
    Resource := @Resources.Resources[Index];
    Resource^ := Node^.Resources[Index];
    if not ShowAddresses and ((Resource^.Kind = DeviceResourceMemory) or (Resource^.Kind = DeviceResourcePorts) or
       (Resource^.Kind = DeviceResourceExpansionRom)) then
    begin
      Resource^.Start := 0;
      Resource^.Flags := Resource^.Flags or DeviceResourceAddressHidden;
    end;
  end;
end;

procedure AddLink(var Dependencies: TAbiDeviceDependencies; Other: PDeviceNode; Kind, Direction, Flags: LongWord;
  FirmwarePath: PChar);
var
  Link: ^TAbiDeviceLink;
begin
  if Dependencies.Count >= DeviceMaximumLinks then
    Exit;
  Link := @Dependencies.Links[Dependencies.Count];
  Inc(Dependencies.Count);
  Link^.Kind := Kind;
  Link^.Direction := Direction;
  Link^.Flags := Flags;
  if Other <> nil then
  begin
    Link^.OtherId := Other^.Id;
    Link^.OtherState := Other^.State;
    CopyText(@Link^.Name[0], @Other^.Location[0], SizeOf(Link^.Name));
  end
  else if FirmwarePath <> nil then
    CopyText(@Link^.Name[0], FirmwarePath, SizeOf(Link^.Name));
end;

procedure DescribeDependencies(Node: PDeviceNode; var Dependencies: TAbiDeviceDependencies);
var
  Index: LongInt;
  Other: PDeviceNode;
  Child: PDeviceNode;
  Link: LongInt;
begin
  Dependencies.Count := 0;
  if Node^.Parent <> nil then
    AddLink(Dependencies, Node^.Parent, DeviceLinkParent, DeviceLinkToSupplier, 0, nil);
  for Index := 0 to Node^.LinkCount - 1 do
    AddLink(Dependencies, Node^.Links[Index].Supplier, Node^.Links[Index].Kind, DeviceLinkToSupplier,
      Node^.Links[Index].Flags, @Node^.Links[Index].FirmwarePath[0]);
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    AddLink(Dependencies, Child, DeviceLinkParent, DeviceLinkToConsumer, 0, nil);
    Child := Child^.NextSibling;
  end;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Other := DeviceNodeAt(Index);
    for Link := 0 to Other^.LinkCount - 1 do
      if Other^.Links[Link].Supplier = Node then
        AddLink(Dependencies, Other, Other^.Links[Link].Kind, DeviceLinkToConsumer, Other^.Links[Link].Flags, nil);
  end;
end;

procedure DescribeHistory(Node: PDeviceNode; var History: TAbiDeviceHistory);
var
  Index: LongInt;
  Oldest: LongInt;
begin
  History.Count := LongWord(Node^.HistoryCount);
  Oldest := (Node^.HistoryNext - Node^.HistoryCount + DeviceMaximumHistory) mod DeviceMaximumHistory;
  for Index := 0 to Node^.HistoryCount - 1 do
    History.Entries[Index] := Node^.History[(Oldest + Index) mod DeviceMaximumHistory];
end;

procedure DescribeAssembly(Node: PDeviceNode; var Assembly: TAbiDeviceAssembly);
begin
  Assembly.SubFunctionCount := LongWord(SubFunctionCountOf(Node));
  LockDeviceTree;
  if Node^.Bus = DeviceBusSubFunction then
  begin
    Assembly.Kind := DeviceAssemblySubFunction;
    CopyText(@Assembly.FunctionName[0], @Node^.SubFunction.Name[0], SizeOf(Assembly.FunctionName));
    if Node^.Parent <> nil then
      Assembly.ParentId := Node^.Parent^.Id;
  end;
  UnlockDeviceTree;
  DescribeCompositeAssembly(Node, Assembly);
end;

function PartSize(Part: LongWord): QWord;
begin
  case Part of
    DevicePartIdentity: Result := SizeOf(TAbiDeviceIdentity);
    DevicePartIdentifiers: Result := SizeOf(TAbiDeviceIdentifiers);
    DevicePartProperties: Result := SizeOf(TAbiDeviceProperties);
    DevicePartBinding: Result := SizeOf(TAbiDeviceBinding);
    DevicePartResources: Result := SizeOf(TAbiDeviceResources);
    DevicePartDependencies: Result := SizeOf(TAbiDeviceDependencies);
    DevicePartHistory: Result := SizeOf(TAbiDeviceHistory);
    DevicePartLedger: Result := SizeOf(TAbiDeviceLedger);
    DevicePartAssembly: Result := SizeOf(TAbiDeviceAssembly);
    DevicePartPower: Result := SizeOf(TAbiDevicePower);
    DevicePartCounters: Result := SizeOf(TAbiDeviceCounters);
    DevicePartTrace: Result := SizeOf(TAbiDeviceTrace);
  else
    Result := 0;
  end;
end;

function DescribeDeviceNode(Buffer: Pointer; Length: QWord; ShowAddresses: Boolean): LongInt;
var
  Header: TAbiDevicePartHeader;
  AfterEntry: LongWord;
  TraceAfter: QWord;
  Node: PDeviceNode;
begin
  if (Buffer = nil) or (Length < SizeOf(TAbiDevicePartHeader)) then
    Exit(ErrorInvalidArgument);
  Header := PAbiDevicePartHeader(Buffer)^;
  if (PartSize(Header.Part) = 0) or (PartSize(Header.Part) <> Length) then
    Exit(ErrorInvalidArgument);
  AfterEntry := 0;
  if Header.Part = DevicePartLedger then
    AfterEntry := PAbiDeviceLedger(Buffer)^.AfterEntry;
  TraceAfter := 0;
  if Header.Part = DevicePartTrace then
    TraceAfter := PAbiDeviceTrace(Buffer)^.After;
  ZeroMemory(Buffer, Length);
  PAbiDevicePartHeader(Buffer)^.NodeId := Header.NodeId;
  PAbiDevicePartHeader(Buffer)^.Part := Header.Part;
  Node := FindDeviceNode(Header.NodeId);
  if Node = nil then
    Exit(ErrorNotFound);
  if Header.Part = DevicePartResources then
    RefreshPciNode(Node);
  { The ledger's scans take their own locks (the processes', the
    timers'), not the tree's. }
  if Header.Part = DevicePartLedger then
  begin
    PAbiDeviceLedger(Buffer)^.AfterEntry := AfterEntry;
    PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
    DescribeNodeLedger(Node, PAbiDeviceLedger(Buffer)^, ShowAddresses);
    Exit(ErrorNone);
  end;
  { Power and counters read their own records (the runtime power lock,
    the counters' atomics), not the tree's. }
  if Header.Part = DevicePartPower then
  begin
    PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
    DescribeNodePower(Node, PAbiDevicePower(Buffer)^);
    Exit(ErrorNone);
  end;
  { The trace ring is read without the tree's lock (its entries are
    checked by their sequence numbers). }
  if Header.Part = DevicePartTrace then
  begin
    PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
    PAbiDeviceTrace(Buffer)^.After := TraceAfter;
    DescribeNodeTrace(Node, PAbiDeviceTrace(Buffer)^);
    Exit(ErrorNone);
  end;
  if Header.Part = DevicePartCounters then
  begin
    PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
    DescribeNodeCounters(Node, PAbiDeviceCounters(Buffer)^);
    Exit(ErrorNone);
  end;
  if Header.Part = DevicePartAssembly then
  begin
    PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
    DescribeAssembly(Node, PAbiDeviceAssembly(Buffer)^);
    Exit(ErrorNone);
  end;
  LockDeviceTree;
  PAbiDevicePartHeader(Buffer)^.Generation := DeviceTreeGeneration;
  case Header.Part of
    DevicePartIdentity: DescribeIdentity(Node, PAbiDeviceIdentity(Buffer)^);
    DevicePartIdentifiers: DescribeIdentifiers(Node, PAbiDeviceIdentifiers(Buffer)^);
    DevicePartProperties: DescribeProperties(Node, PAbiDeviceProperties(Buffer)^);
    DevicePartBinding: DescribeBinding(Node, PAbiDeviceBinding(Buffer)^);
    DevicePartResources: DescribeResources(Node, PAbiDeviceResources(Buffer)^, ShowAddresses);
    DevicePartDependencies: DescribeDependencies(Node, PAbiDeviceDependencies(Buffer)^);
    DevicePartHistory: DescribeHistory(Node, PAbiDeviceHistory(Buffer)^);
  end;
  UnlockDeviceTree;
  Result := ErrorNone;
end;

{ --- Drivers ------------------------------------------------------------------ }

procedure ListDeviceDrivers(var List: TAbiDevicesDriverList);
var
  Index: LongInt;
  Driver: PDriverDescription;
  Summary: ^TAbiDeviceDriverSummary;
begin
  List.Count := 0;
  List.More := 0;
  List.Generation := DeviceTreeGeneration;
  Index := LongInt(List.AfterIndex);
  while Index < DeviceDriverCount do
  begin
    if List.Count >= DevicesDriverPageSize then
    begin
      List.More := 1;
      Break;
    end;
    Driver := DeviceDriverAt(Index);
    { A slot an unloaded module's driver left. }
    if (Driver^.Name = nil) or (Driver^.Name^ = #0) then
    begin
      Inc(Index);
      Continue;
    end;
    Summary := @List.Drivers[List.Count];
    ZeroMemory(Summary, SizeOf(Summary^));
    CopyText(@Summary^.Name[0], Driver^.Name, SizeOf(Summary^.Name));
    Summary^.Bus := Driver^.Bus;
    Summary^.Flags := DeviceDriverBuiltIn;
    if Driver^.Disabled then
      Summary^.Flags := Summary^.Flags or DeviceDriverDisabled;
    if Driver^.Checked then
      Summary^.Flags := Summary^.Flags or DeviceDriverChecked;
    if Assigned(Driver^.StopDevice) and Assigned(Driver^.RemoveDevice) then
      Summary^.Flags := Summary^.Flags or DeviceDriverCanStop;
    Summary^.BoundCount := LongWord(Driver^.BoundCount);
    Summary^.MatchCount := LongWord(CountMatches(Driver^.Matches));
    Inc(List.Count);
    Inc(Index);
  end;
  List.Next := LongWord(Index);
end;

function DescribeDeviceDriver(var Matches: TAbiDeviceDriverMatches): LongInt;
var
  Driver: PDriverDescription;
  Index: LongInt;
  Rule: TMatchText;
  Name: array[0..DeviceDriverNameLength - 1] of Char;
begin
  CopyMemory(@Name[0], @Matches.Name[0], SizeOf(Name));
  Name[High(Name)] := #0;
  Driver := FindDeviceDriver(@Name[0]);
  if Driver = nil then
    Exit(ErrorNotFound);
  Matches.Count := 0;
  Matches.Flags := DeviceDriverBuiltIn;
  if Driver^.Disabled then
    Matches.Flags := Matches.Flags or DeviceDriverDisabled;
  if Assigned(Driver^.StopDevice) and Assigned(Driver^.RemoveDevice) then
    Matches.Flags := Matches.Flags or DeviceDriverCanStop;
  Index := 0;
  while (Driver^.Matches <> nil) and (Driver^.Matches[Index].Bus <> 0) and
        (Matches.Count < DeviceDriverMaximumMatches) do
  begin
    FormatMatchRule(Driver^.Matches[Index], Rule);
    CopyText(@Matches.Matches[Matches.Count].Rule[0], @Rule[0], DeviceRuleLength);
    Matches.Matches[Matches.Count].Rank := MatchRank(Driver^.Matches[Index]);
    Inc(Matches.Count);
    Inc(Index);
  end;
  Result := ErrorNone;
end;

end.
