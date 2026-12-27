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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  The device manager's nodes (/dev/devices, through a
  TDeviceManagerReader) laid over a tree the hardware data filled, so
  each device appears once:

  - A node's place in the tree comes from its bus and location: PCI
    "0000:00:1f.2" is pci/0000:00:1f.2 and the root bus "pci0000:00"
    pci/0000:00, as the hardware data names them; USB, ACPI, I2C and
    device tree nodes the same way (usb/1-3.2, acpi/\_SB_..., dt/...),
    or the hardware data's node whose identifier or location ends with
    the location. The root is "This computer".
  - Where the hardware data has the device, its node stays (name,
    identifiers, decoded details) and takes the device manager's state,
    status code and reason, driver, binding (rule, rank, candidates),
    links, history and DMA domain. Where it has not (a bus whose nodes
    the hardware data does not know, a device that came and went), the
    node is made from the records.
  - A node in state Removed is remembered: not connected, hidden unless
    asked for, with when it was last seen. A device that came back is a
    new node in the kernel; it takes the place, and the old record
    stays beside it.
  - Buses without device nodes yet (USB until it is converted, ACPI,
    I2C, the device tree) keep what the hardware data says.

  The nodes are read in pages; a page read at another generation than
  the first means the tree changed underneath, and the reading starts
  again (a few times, then the tree is taken as it is, with a note).
}
unit Devices.ManagerNodes;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Devices.Model,
  Devices.ManagerReader;

{ Lays the device manager's nodes, drivers and timeline over Tree.
  False if /dev/devices could not be read (the reason in Tree.Problems). }
function MergeDeviceManagerNodes(Tree: TDeviceTree; Reader: TDeviceManagerReader): Boolean;
{ The identifier in the tree of a node of Bus at Location. }
function DeviceManagerNodeId(Bus: LongWord; const Location: string): string;
{ Reads the timeline after AfterSequence into Tree's events (appending). }
procedure ReadDeviceTimeline(Tree: TDeviceTree; Reader: TDeviceManagerReader; AfterSequence: QWord);
{ An event record as a timeline entry of Tree (the node's identifier in
  it found by its kernel identifier). }
procedure FillDeviceEvent(Tree: TDeviceTree; constref Source: TAbiDeviceEvent; Event: TDeviceEvent);
{ M6's states of Node from its recovery properties: restarting while a
  recovery runs, warning while it is recovered inside its window (or
  its last suspend missed its standby constraint). }
procedure ApplyRecoveryStatus(Node: TDeviceNode);
{ The recovery steps of Tree's events from First on: "(step N, T after
  the recovery began)". }
procedure AnnotateRecoveries(Tree: TDeviceTree; First: Integer);

implementation

uses
  Classes,
  SysUtils,
  Devices.Names,
  Devices.ManagerTexts,
  Devices.ClassDeviceNodes;

const
  ReadAttempts = 4;
  DeviceVendorProductProperty = 'Device''s vendor and product';
  MaximumPages = 1024;

type
  TSummaryList = array of TAbiDeviceNodeSummary;
  TNodeList = array of TDeviceNode;

function DeviceManagerNodeId(Bus: LongWord; const Location: string): string;
begin
  case Bus of
    DeviceBusRoot: Result := RootNodeId;
    DeviceBusPci:
      if (Copy(Location, 1, 3) = 'pci') and (Pos('/', Location) = 0) then
        Result := 'pci/' + LowerCase(Copy(Location, 4, Length(Location)))
      else
        Result := 'pci/' + LowerCase(Location);
    DeviceBusUsb: Result := 'usb/' + Location;
    DeviceBusAcpi: Result := 'acpi/' + Location;
    DeviceBusI2c: Result := 'i2c/' + Location;
    DeviceBusDeviceTree:
      if Copy(Location, 1, 1) = '/' then
        Result := 'dt' + Location
      else
        Result := 'dt/' + Location;
    DeviceBusSubFunction: Result := 'sub/' + LowerCase(Location);
    DeviceBusComposite: Result := 'composite/' + LowerCase(Location);
  else
    Result := 'node/' + Location;
  end;
end;

{ Every node, in identifier order, all read at one generation. }
function ReadSummaries(Reader: TDeviceManagerReader; out Summaries: TSummaryList; out Generation: QWord;
  out Consistent: Boolean): LongInt;
var
  List: TAbiDevicesNodeList;
  Attempt: Integer;
  Pages: Integer;
  Index: Integer;
  Moved: Boolean;
begin
  Summaries := nil;
  Generation := 0;
  Consistent := False;
  Result := ErrorNone;
  for Attempt := 1 to ReadAttempts do
  begin
    Summaries := nil;
    Moved := False;
    List := Default(TAbiDevicesNodeList);
    Pages := 0;
    repeat
      Result := Reader.Control(ControlDevicesListNodes, List, SizeOf(List));
      if Result <> ErrorNone then
        Exit;
      if Pages = 0 then
        Generation := List.Generation
      else if List.Generation <> Generation then
      begin
        Moved := True;
        Break;
      end;
      for Index := 0 to Integer(List.Count) - 1 do
      begin
        SetLength(Summaries, Length(Summaries) + 1);
        Summaries[High(Summaries)] := List.Nodes[Index];
      end;
      if List.Count > 0 then
        List.AfterNode := List.Nodes[List.Count - 1].Id;
      Inc(Pages);
    until (List.More = 0) or (List.Count = 0) or (Pages >= MaximumPages);
    if not Moved then
    begin
      Consistent := True;
      Exit;
    end;
  end;
end;

function Describe(Reader: TDeviceManagerReader; NodeId: QWord; Part: LongWord; var Data; Size: QWord): Boolean;
begin
  FillChar(Data, Size, 0);
  PAbiDevicePartHeader(@Data)^.NodeId := NodeId;
  PAbiDevicePartHeader(@Data)^.Part := Part;
  Result := Reader.Control(ControlDevicesDescribeNode, Data, Size) = ErrorNone;
end;

function IndexOfKernelId(const Summaries: TSummaryList; Id: QWord): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := Length(Summaries) - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Summaries[Middle].Id = Id then
      Exit(Middle);
    if Summaries[Middle].Id < Id then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := -1;
end;

{ The hardware data's node for a location on a bus it names otherwise:
  one of that bus, not taken yet, whose identifier or location ends with
  Location. }
function FindByLocation(Tree: TDeviceTree; Bus: TDeviceBus; const Location: string): TDeviceNode;
var
  Index: Integer;
  Node: TDeviceNode;

  function EndsWith(const Text, Tail: string): Boolean;
  begin
    Result := (Length(Text) >= Length(Tail)) and (Copy(Text, Length(Text) - Length(Tail) + 1, Length(Tail)) = Tail);
  end;

begin
  if Location = '' then
    Exit(nil);
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (Node.Bus = Bus) and (Node.KernelId = 0) and
       (EndsWith(Node.Id, '/' + Location) or EndsWith(Node.Location, ' ' + Location)) then
      Exit(Node);
  end;
  Result := nil;
end;

{ A USB interface's node (Linux's 1-3.2:1.0) under its device's. }
function IsUsbInterface(Node, Parent: TDeviceNode): Boolean;
begin
  Result := (Node.Bus = BusUsb) and (Parent <> nil) and (Parent.Bus = BusUsb) and
    (Pos(':', Copy(Node.Id, 5, Length(Node.Id))) > 0);
end;

{ The kernel's identifiers of Node, those it has not already. A USB
  interface's matching ids repeat its device's (usb:vVVVVpPPPP,
  usb:dcDD): those stay its device's, so the device's ids name the device
  and not each of its interfaces too; an interface says its device's
  vendor and product as a property. }
procedure AddRecordIdentifiers(Node, Parent: TDeviceNode; constref Identifiers: TAbiDeviceIdentifiers);
var
  Index: Integer;
  Text: string;
  InterfaceOfDevice: Boolean;
begin
  InterfaceOfDevice := IsUsbInterface(Node, Parent);
  for Index := 0 to Integer(Identifiers.Count) - 1 do
    if Index <= High(Identifiers.Identifiers) then
    begin
      Text := FieldText(Identifiers.Identifiers[Index].Text);
      if InterfaceOfDevice and (Parent.Identifiers.IndexOf(Text) >= 0) then
        Continue;
      if Node.Identifiers.IndexOf(Text) < 0 then
        Node.Identifiers.Add(Text);
    end;
  if (Identifiers.VendorId = 0) and (Identifiers.DeviceId = 0) then
    Exit;
  Text := LowerCase(Format('%.4x:%.4x', [Identifiers.VendorId, Identifiers.DeviceId]));
  if InterfaceOfDevice then
  begin
    if Node.PropertyValue(DeviceVendorProductProperty) = '' then
      Node.AddProperty(DeviceVendorProductProperty, Text);
  end
  else if Node.Identifiers.IndexOf(Text) < 0 then
    Node.Identifiers.Add(Text);
end;

{ The kernel's properties of Node, those it has not already. }
procedure AddRecordProperties(Node: TDeviceNode; constref Properties: TAbiDeviceProperties);
var
  Index: Integer;
  Name: string;
begin
  for Index := 0 to Integer(Properties.Count) - 1 do
    if Index <= High(Properties.Properties) then
    begin
      Name := FieldText(Properties.Properties[Index].Name);
      if Node.PropertyValue(Name) <> '' then
        Continue;
      if Properties.Properties[Index].Kind = DevicePropertyText then
        Node.AddProperty(Name, FieldText(Properties.Properties[Index].Text))
      else if Properties.Properties[Index].Kind = DevicePropertyNode then
        Node.AddProperty(Name, 'node ' + IntToStr(Properties.Properties[Index].Value))
      else
        Node.AddProperty(Name, IntToStr(Properties.Properties[Index].Value));
    end;
end;

{ An interrupt's or GPIO line's trigger, polarity, sharing and wake. }
function TriggerText(Flags: LongWord): string;
begin
  if (Flags and DeviceResourceLevelTriggered) <> 0 then
    Result := 'level'
  else
    Result := 'edge';
  if (Flags and DeviceResourceActiveLow) <> 0 then
    Result := Result + ', active low';
  if (Flags and DeviceResourceShared) <> 0 then
    Result := Result + ', shared';
  if (Flags and DeviceResourceIsaIrq) <> 0 then
    Result := Result + ', ISA IRQ';
  if (Flags and DeviceResourceWakeCapable) <> 0 then
    Result := Result + ', wakes';
  if (Flags and DeviceResourceInterruptLocal) <> 0 then
    Result := Result + ', the parent''s controller''s';
end;

function DmaDomainText(Domain: LongWord): string;
begin
  case Domain of
    DeviceDmaDirect: Result := 'direct (no IOMMU)';
    DeviceDmaIdentity: Result := 'identity (the IOMMU passes it through)';
    DeviceDmaTranslated: Result := 'translated by the IOMMU';
    DeviceDmaBlocked: Result := 'blocked';
  else
    Result := Format('domain kind %d', [Domain]);
  end;
end;

{ The resources: all of them for a node of its own; for one the hardware
  data made (which has the BARs and interrupts) only the DMA domain. }
procedure AddRecordResources(Node: TDeviceNode; constref Resources: TAbiDeviceResources; OwnNode: Boolean);
var
  Index: Integer;
  Known: Boolean;
  Text: string;
begin
  for Index := 0 to Integer(Resources.Count) - 1 do
    if Index <= High(Resources.Resources) then
      with Resources.Resources[Index] do
      begin
        Known := (Flags and DeviceResourceAddressHidden) = 0;
        if Kind = DeviceResourceDma then
        begin
          Node.AddResource(ResourceDma, 0, 0, False, Format('DMA group %d, %s', [Start, DmaDomainText(Index)]))
            .FixedText := Format('group %d, %s', [Start, DmaDomainText(Index)]);
          Continue;
        end;
        if not OwnNode then
          Continue;
        case Kind of
          DeviceResourceMemory, DeviceResourceExpansionRom:
            begin
              if Kind = DeviceResourceExpansionRom then
                Text := 'expansion ROM'
              else if Node.Bus <> BusPci then
                Text := Format('range %d', [Index])
              else
                Text := Format('BAR %d', [Index]);
              if (Flags and DeviceResource64Bit) <> 0 then
                Text := Text + ', 64-bit';
              if (Flags and DeviceResourcePrefetchable) <> 0 then
                Text := Text + ', prefetchable';
              Node.AddResource(ResourceMemory, Start, Length, Known, Text);
            end;
          DeviceResourcePorts:
            if Node.Bus <> BusPci then
              Node.AddResource(ResourceIoPorts, Start, Length, Known, Format('range %d', [Index]))
            else
              Node.AddResource(ResourceIoPorts, Start, Length, Known, Format('BAR %d', [Index]));
          DeviceResourceInterruptPin:
            Node.AddResource(ResourceInterrupt, 0, 0, False, '').FixedText :=
              Format('pin INT%s, line %d', [Chr(Ord('A') + Integer(Start) - 1), Length]);
          DeviceResourceInterrupt:
            Node.AddResource(ResourceInterrupt, 0, 0, False, '').FixedText :=
              Format('interrupt %d, %s', [Start, TriggerText(Flags)]);
          DeviceResourceGpio:
            begin
              if (Flags and DeviceResourceGpioInterrupt) <> 0 then
                Text := Format('interrupt on pin %d', [Start])
              else
                Text := Format('pin %d', [Start]);
              if Length > 1 then
                Text := Text + Format(' and %d more', [Length - 1]);
              Node.AddResource(ResourceGpio, 0, 0, False, '').FixedText := Text + ', ' + TriggerText(Flags);
            end;
          { DeviceResourceSerialBus: the node's i2c.address and
            i2c.speed properties say it. }
          DeviceResourceMessageInterrupts:
            if Index = 1 then
              Node.AddResource(ResourceInterrupt, 0, 0, False, '').FixedText := Format('MSI-X, %d vectors', [Length])
            else
              Node.AddResource(ResourceInterrupt, 0, 0, False, '').FixedText := Format('MSI, %d vectors', [Length]);
        end;
      end;
end;

function GrantKindsText(Kinds: LongWord): string;

  procedure Add(Bit: LongWord; const Name: string);
  begin
    if (Kinds and Bit) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + Name;
    end;
  end;

begin
  Result := '';
  Add(DriverGrantRegisters, 'registers');
  Add(DriverGrantInterrupts, 'interrupts');
  Add(DriverGrantUsb, 'USB');
  Add(DriverGrantI2c, 'I2C');
  Add(DriverGrantGpio, 'GPIO');
  Add(DriverGrantAcpi, 'ACPI');
  Add(DriverGrantHid, 'HID');
  Add(DriverGrantPci, 'PCI');
  Add(DriverGrantDma, 'DMA');
  Add(DriverGrantPorts, 'ports');
end;

function RelayStateText(State: LongWord): string;
begin
  case State of
    RelayStateWaitingForService: Result := 'waiting for the driver service';
    RelayStateStarting: Result := 'starting';
    RelayStateRunning: Result := 'running';
    RelayStateRecovering: Result := 'recovering';
    RelayStateFailed: Result := 'failed';
    RelayStateRemoved: Result := 'removed';
    RelayStateWaitingForDriver: Result := 'waiting for its driver package';
  else
    Result := '';
  end;
end;

procedure SetBinding(Node: TDeviceNode; constref Binding: TAbiDeviceBinding);
var
  Index: Integer;
  Count: Integer;
begin
  Node.BindingRule := FieldText(Binding.Rule);
  Node.BindingRank := DeviceRankText(Binding.Rank);
  if Binding.Driver[0] <> #0 then
  begin
    if Binding.DriverMode = DeviceDriverModeUser then
      Node.DriverMode := 'user'
    else
      Node.DriverMode := 'kernel';
    Node.RelayState := RelayStateText(Binding.RelayState);
    Node.HostProcessId := Binding.HostProcessId;
    Node.DriverRestarts := Binding.Restarts;
    Node.GrantKinds := GrantKindsText(Binding.GrantKinds);
  end;
  Count := Binding.CandidateCount;
  if Count > Length(Binding.Candidates) then
    Count := Length(Binding.Candidates);
  SetLength(Node.Candidates, Count);
  for Index := 0 to Count - 1 do
  begin
    Node.Candidates[Index].Driver := FieldText(Binding.Candidates[Index].Driver);
    Node.Candidates[Index].Rule := FieldText(Binding.Candidates[Index].Rule);
    Node.Candidates[Index].Rank := DeviceRankText(Binding.Candidates[Index].Rank);
    Node.Candidates[Index].Outcome := DeviceOutcomeText(Binding.Candidates[Index].Outcome);
    Node.Candidates[Index].Text := FieldText(Binding.Candidates[Index].Text);
  end;
end;

procedure SetHistory(Node: TDeviceNode; constref History: TAbiDeviceHistory);
var
  Index: Integer;
  Count: Integer;
begin
  Count := History.Count;
  if Count > Length(History.Entries) then
    Count := Length(History.Entries);
  SetLength(Node.History, Count);
  for Index := 0 to Count - 1 do
  begin
    Node.History[Index].Time := History.Entries[Index].Time;
    Node.History[Index].Status := StatusOfDeviceState(History.Entries[Index].State);
    Node.History[Index].StatusCode := DeviceStatusCodeText(History.Entries[Index].StatusCode);
  end;
end;

procedure SetLedger(Node: TDeviceNode; constref Ledger: TAbiDeviceLedger);
var
  Kind: LongWord;
  Index: Integer;
  Count: Integer;
  Entry: TDeviceLedgerEntry;
begin
  Node.Ledger.Known := True;
  Node.Ledger.Checked := (Ledger.Flags and DeviceLedgerChecked) <> 0;
  Node.Ledger.RemovalChecked := (Ledger.Flags and DeviceLedgerRemovalChecked) <> 0;
  Node.Ledger.LeakCount := Ledger.LeakCount;
  Node.Ledger.ViolationCount := Ledger.ViolationCount;
  SetLength(Node.Ledger.Kinds, 0);
  for Kind := 1 to DeviceLedgerKindCount - 1 do
    if Ledger.Kinds[Kind].Count > 0 then
    begin
      SetLength(Node.Ledger.Kinds, Length(Node.Ledger.Kinds) + 1);
      Node.Ledger.Kinds[High(Node.Ledger.Kinds)].Name := DeviceLedgerKindText(Kind);
      Node.Ledger.Kinds[High(Node.Ledger.Kinds)].Count := Ledger.Kinds[Kind].Count;
      Node.Ledger.Kinds[High(Node.Ledger.Kinds)].Bytes := Ledger.Kinds[Kind].Bytes;
    end;
  Count := Ledger.Count;
  if Count > Length(Ledger.Entries) then
    Count := Length(Ledger.Entries);
  SetLength(Node.Ledger.Entries, Count);
  for Index := 0 to Count - 1 do
  begin
    Entry.Kind := DeviceLedgerKindText(Ledger.Entries[Index].Kind);
    Entry.Text := FieldText(Ledger.Entries[Index].Text);
    Entry.Key := Ledger.Entries[Index].Key;
    Entry.Size := Ledger.Entries[Index].Size;
    Entry.Time := Ledger.Entries[Index].Time;
    Entry.Where := FieldText(Ledger.Entries[Index].WhereText);
    Node.Ledger.Entries[Index] := Entry;
  end;
  Node.Ledger.MoreEntries := Ledger.More <> 0;
end;

procedure SetLinks(Tree: TDeviceTree; Node: TDeviceNode; constref Dependencies: TAbiDeviceDependencies);
var
  Index: Integer;
  Count: Integer;
  Other: TDeviceNode;
  Notes: string;
begin
  Count := Dependencies.Count;
  if Count > Length(Dependencies.Links) then
    Count := Length(Dependencies.Links);
  SetLength(Node.Links, Count);
  for Index := 0 to Count - 1 do
    with Dependencies.Links[Index] do
    begin
      Node.Links[Index].Kind := DeviceLinkKindText(Kind);
      Node.Links[Index].Supplier := Direction = DeviceLinkToSupplier;
      Other := Tree.FindKernelNode(OtherId);
      if Other <> nil then
      begin
        Node.Links[Index].OtherId := Other.Id;
        Node.Links[Index].OtherName := Other.Name;
      end
      else
      begin
        Node.Links[Index].OtherId := '';
        Node.Links[Index].OtherName := FieldText(Name);
      end;
      Node.Links[Index].OtherStatus := StatusOfDeviceState(OtherState);
      Notes := '';
      if (Flags and DeviceLinkOptional) <> 0 then
        Notes := 'optional';
      if (Flags and DeviceLinkUnresolved) <> 0 then
        Notes := Trim(Notes + ' no node (' + FieldText(Name) + ')');
      if (Flags and DeviceLinkRelaxed) <> 0 then
        Notes := Trim(Notes + ' not waited for: no driver matches the supplier');
      if (Flags and DeviceLinkWeak) <> 0 then
        Notes := Trim(Notes + ' weak: waited for only while the supplier may start');
      if (Flags and DeviceLinkInUse) <> 0 then
        Notes := Trim(Notes + ' in use: its driver holds a line of the supplier''s');
      if (Flags and DeviceLinkDroppedCycle) <> 0 then
        Notes := Trim(Notes + ' dropped: it would close a cycle');
      Node.Links[Index].Notes := Notes;
    end;
end;

{ A node of its own, for a device the hardware data does not have. }
function MakeNode(Tree: TDeviceTree; Reader: TDeviceManagerReader; constref Summary: TAbiDeviceNodeSummary;
  const NodeId: string; Parent: TDeviceNode): TDeviceNode;
var
  Identifiers: TAbiDeviceIdentifiers;
  Properties: TAbiDeviceProperties;
  Location: string;
begin
  Result := TDeviceNode.Create(NodeId, DeviceBusOf(Summary.Bus));
  Result.Name := FieldText(Summary.Name);
  Result.NameSource := 'the device manager''s';
  Location := FieldText(Summary.Location);
  case Summary.Bus of
    DeviceBusPci: Result.Location := 'PCI ' + Location;
    DeviceBusUsb: Result.Location := 'USB port ' + Location;
  else
    Result.Location := Location;
  end;
  Result.IsBus := (Summary.Flags and DeviceNodeFlagBus) <> 0;
  if Parent <> nil then
    Result.ParentId := Parent.Id
  else
    Result.ParentId := RootNodeId;
  Result.Groups := [GroupOther];
  if Describe(Reader, Summary.Id, DevicePartIdentifiers, Identifiers, SizeOf(Identifiers)) then
  begin
    AddRecordIdentifiers(Result, Parent, Identifiers);
    { The class field: PCI's class code, a USB node's class triple (an
      interface's own). }
    if Summary.Bus = DeviceBusPci then
      Result.Groups := [PciClassGroup(Byte(Identifiers.ClassCode shr 16), Byte(Identifiers.ClassCode shr 8))]
    else if (Summary.Bus = DeviceBusUsb) and (Identifiers.ClassCode <> 0) then
      Result.Groups := [UsbClassGroup(Byte(Identifiers.ClassCode shr 16), Byte(Identifiers.ClassCode shr 8),
        Byte(Identifiers.ClassCode))];
  end;
  if Result.IsBus and (Summary.Bus = DeviceBusPci) then
    Result.Groups := [GroupSystem];
  if Describe(Reader, Summary.Id, DevicePartProperties, Properties, SizeOf(Properties)) then
    AddRecordProperties(Result, Properties);
  Result.LogTags.Add(DeviceBusText(Summary.Bus));
  Result.LogMarks.Add(Location);
  Result := Tree.Add(Result);
end;

procedure SetAssembly(Node: TDeviceNode; constref Assembly: TAbiDeviceAssembly);
var
  Index: Integer;
  Count: Integer;
begin
  Node.Assembly.Known := True;
  case Assembly.Kind of
    DeviceAssemblyComposite: Node.Assembly.Kind := 'composite';
    DeviceAssemblySubFunction: Node.Assembly.Kind := 'subfunction';
  else
    Node.Assembly.Kind := '';
  end;
  Node.Assembly.FunctionName := FieldText(Assembly.FunctionName);
  Node.Assembly.ParentKernelId := Assembly.ParentId;
  Node.Assembly.SubFunctionCount := Assembly.SubFunctionCount;
  Node.Assembly.CompositeCount := Assembly.CompositeCount;
  Count := Assembly.PartCount;
  if Count > DeviceMaximumParts then
    Count := DeviceMaximumParts;
  SetLength(Node.Assembly.Parts, Count);
  for Index := 0 to Count - 1 do
  begin
    Node.Assembly.Parts[Index].Role := FieldText(Assembly.Parts[Index].Role);
    Node.Assembly.Parts[Index].KernelId := Assembly.Parts[Index].NodeId;
    Node.Assembly.Parts[Index].Location := FieldText(Assembly.Parts[Index].Location);
    Node.Assembly.Parts[Index].Text := FieldText(Assembly.Parts[Index].Text);
    Node.Assembly.Parts[Index].Required := (Assembly.Parts[Index].Flags and DeviceAssemblyPartRequired) <> 0;
    Node.Assembly.Parts[Index].Present := (Assembly.Parts[Index].Flags and DeviceAssemblyPartPresent) <> 0;
    Node.Assembly.Parts[Index].Started := (Assembly.Parts[Index].Flags and DeviceAssemblyPartStarted) <> 0;
  end;
end;

procedure SetPower(Node: TDeviceNode; constref Power: TAbiDevicePower);
begin
  Node.Power.Known := True;
  Node.Power.Status := Power.Status;
  Node.Power.Flags := Power.Flags;
  Node.Power.UsageCount := Power.UsageCount;
  Node.Power.ActiveChildren := Power.ActiveChildren;
  Node.Power.DelayMilliseconds := Power.DelayMilliseconds;
  Node.Power.ResumeLatencyMicroseconds := Power.ResumeLatencyMicroseconds;
  Node.Power.SuspendCount := Power.SuspendCount;
  Node.Power.ResumeCount := Power.ResumeCount;
  Node.Power.FailureCount := Power.FailureCount;
  Node.Power.ConstraintState := Power.ConstraintState;
  Node.Power.StatusSince := Power.StatusSince;
  Node.Power.SuspendedMilliseconds := Power.SuspendedMilliseconds;
  Node.Power.ActiveMilliseconds := Power.ActiveMilliseconds;
  Node.Power.BusState := FieldText(Power.BusState);
  Node.Power.Holders := FieldText(Power.Holders);
  Node.Power.Wake := FieldText(Power.Wake);
end;

{ M6's states from the recovery properties (Io.DeviceRecovery):
  restarting while a recovery runs, warning while a recovered device is
  still inside its recovery window or when the last suspend did not meet
  its standby constraint. }
procedure ApplyRecoveryStatus(Node: TDeviceNode);
var
  State, InWindow, Failure: string;
begin
  State := Node.PropertyValue('recovery.state');
  if (Node.StatusCode = 'DEVICE-STOPPED/RECOVERING') or (Copy(State, 1, 10) = 'recovering') then
  begin
    Node.Status := StatusRestarting;
    if State <> '' then
      Node.StatusText := State;
    Exit;
  end;
  if Node.Status <> StatusStarted then
    Exit;
  InWindow := Node.PropertyValue('recovery.in-window');
  if (State = 'recovered') and (InWindow <> '') and (InWindow <> '0') then
  begin
    Node.Status := StatusWarning;
    Failure := Node.PropertyValue('recovery.last-failure');
    Node.StatusText := Format('working; recovered %s times in the recovery window', [InWindow]);
    if Failure <> '' then
      Node.StatusText := Node.StatusText + ' (last: ' + Failure + ')';
    Exit;
  end;
  if Node.Power.Known and ((Node.Power.Flags and DevicePowerHasConstraint) <> 0) and
     ((Node.Power.Flags and DevicePowerConstraintChecked) <> 0) and
     ((Node.Power.Flags and DevicePowerConstraintMet) = 0) then
  begin
    Node.Status := StatusWarning;
    Node.StatusText := 'working; the last suspend did not meet its standby constraint';
  end;
end;

{ The state, reason, driver and binding of the node. }
procedure ApplyRecords(Tree: TDeviceTree; Reader: TDeviceManagerReader; Node: TDeviceNode;
  constref Summary: TAbiDeviceNodeSummary; OwnNode: Boolean);
var
  Identity: TAbiDeviceIdentity;
  Identifiers: TAbiDeviceIdentifiers;
  Properties: TAbiDeviceProperties;
  Binding: TAbiDeviceBinding;
  Resources: TAbiDeviceResources;
  History: TAbiDeviceHistory;
  Ledger: TAbiDeviceLedger;
  Assembly: TAbiDeviceAssembly;
  Power: TAbiDevicePower;
  Status: TDeviceStatus;
  Driver: string;
  KernelName: string;
  Reason: string;
begin
  Node.KernelId := Summary.Id;
  Node.KernelName := DeviceManagerNodeId(Summary.Bus, FieldText(Summary.Location));
  if (Node.KernelName = Node.Id) or (Summary.Bus = DeviceBusRoot) then
    Node.KernelName := '';
  Node.HotPlugged := (Summary.Flags and DeviceNodeFlagHotPlugged) <> 0;
  Status := StatusOfDeviceState(Summary.State);
  Driver := FieldText(Summary.Driver);
  Reason := '';
  if Describe(Reader, Summary.Id, DevicePartIdentity, Identity, SizeOf(Identity)) then
  begin
    Node.StatusCode := FieldText(Identity.StatusCodeText);
    Reason := FieldText(Identity.StatusText);
    Node.CreatedTime := Identity.CreatedTime;
    Node.StateTime := Identity.StateTime;
    if (FieldText(Identity.FirmwarePath) <> '') and (Node.PropertyValue('Firmware path') = '') then
      Node.AddProperty('Firmware path', FieldText(Identity.FirmwarePath));
  end
  else
    Node.StatusCode := DeviceStatusCodeText(Summary.StatusCode);
  { A node of the hardware data's gets the kernel's identifiers and
    properties too (its own node has them already, MakeNode). }
  if not OwnNode then
  begin
    if Describe(Reader, Summary.Id, DevicePartIdentifiers, Identifiers, SizeOf(Identifiers)) then
      AddRecordIdentifiers(Node, Tree.Find(Node.ParentId), Identifiers);
    if Describe(Reader, Summary.Id, DevicePartProperties, Properties, SizeOf(Properties)) then
      AddRecordProperties(Node, Properties);
  end;
  if Describe(Reader, Summary.Id, DevicePartBinding, Binding, SizeOf(Binding)) then
    SetBinding(Node, Binding);
  if Describe(Reader, Summary.Id, DevicePartHistory, History, SizeOf(History)) then
    SetHistory(Node, History);
  Ledger := Default(TAbiDeviceLedger);
  if Describe(Reader, Summary.Id, DevicePartLedger, Ledger, SizeOf(Ledger)) then
    SetLedger(Node, Ledger);
  Assembly := Default(TAbiDeviceAssembly);
  if Describe(Reader, Summary.Id, DevicePartAssembly, Assembly, SizeOf(Assembly)) then
    SetAssembly(Node, Assembly);
  Power := Default(TAbiDevicePower);
  if Describe(Reader, Summary.Id, DevicePartPower, Power, SizeOf(Power)) then
    SetPower(Node, Power);
  if Describe(Reader, Summary.Id, DevicePartResources, Resources, SizeOf(Resources)) then
    AddRecordResources(Node, Resources, OwnNode);
  { A bridge or root bus no driver matched is the PCI core's (the
    hardware data says so): it keeps that. }
  if (Status = StatusNoDriver) and Node.DriverImplied then
  begin
    Node.StatusCode := '';
    Exit;
  end;
  if (Node = Tree.Root) and (Driver = '') then
  begin
    Node.StatusCode := '';
    Exit;
  end;
  Node.Status := Status;
  KernelName := FieldText(Summary.Name);
  if not OwnNode and (KernelName <> '') and (KernelName <> 'ACPI device') and
     (Node.Identifiers.IndexOf(Node.Name) >= 0) then
  begin
    Node.Name := KernelName + ' (' + Node.Name + ')';
    Node.NameSource := 'the device manager''s';
  end;
  if Driver <> '' then
  begin
    Node.Driver := Driver;
    Node.DriverImplied := False;
  end
  else if not Node.DriverImplied then
    Node.Driver := '';
  case Status of
    StatusStarted:
      if Reason = '' then
        Reason := 'started by ' + Driver;
    StatusGone:
      begin
        Node.Remembered := True;
        Node.IsHidden := True;
        Reason := 'not connected since ' + MillisecondsText(Node.StateTime) + ' after start';
        if Node.Driver <> '' then
          Reason := Reason + '; its driver was ' + Node.Driver;
      end;
    StatusStarting:
      if Reason = '' then
        Reason := 'its driver is being chosen or started';
  end;
  if Reason = '' then
    Reason := LowerCase(StatusName(Status));
  Node.StatusText := Reason;
  ApplyRecoveryStatus(Node);
end;

{ A recovery's steps in the timeline: each step after "recovery begins"
  says which it is, and the end (recovered, or given up) how long the
  recovery took. }
procedure AnnotateRecoveries(Tree: TDeviceTree; First: Integer);
var
  Index, Other: Integer;
  Event, Began: TDeviceEvent;
  Steps: Integer;
begin
  for Index := First to Tree.EventCount - 1 do
  begin
    Event := Tree.Event(Index);
    if (Event.Kind <> 'recovery') or (Event.Text = 'recovery begins') then
      Continue;
    Began := nil;
    Steps := 1;
    for Other := Index - 1 downto 0 do
    begin
      if (Tree.Event(Other).KernelNodeId <> Event.KernelNodeId) or (Tree.Event(Other).Boot <> Event.Boot) then
        Continue;
      if Tree.Event(Other).Kind = 'recovery' then
      begin
        if Tree.Event(Other).Text = 'recovery begins' then
        begin
          Began := Tree.Event(Other);
          Break;
        end;
        Inc(Steps);
      end;
    end;
    if (Began = nil) or (Event.Time < Began.Time) then
      Continue;
    Event.Text := Format('%s (step %d, %s after the recovery began)', [Event.Text, Steps,
      MillisecondsText(Event.Time - Began.Time)]);
  end;
end;

procedure ReadDrivers(Tree: TDeviceTree; Reader: TDeviceManagerReader);
var
  List: TAbiDevicesDriverList;
  Index: Integer;
  Pages: Integer;
  Info: TDeviceDriverInfo;
begin
  Tree.Drivers := nil;
  List := Default(TAbiDevicesDriverList);
  Pages := 0;
  repeat
    if Reader.Control(ControlDevicesListDrivers, List, SizeOf(List)) <> ErrorNone then
      Exit;
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      Info.Name := FieldText(List.Drivers[Index].Name);
      Info.Bus := DeviceBusText(List.Drivers[Index].Bus);
      Info.Disabled := (List.Drivers[Index].Flags and DeviceDriverDisabled) <> 0;
      Info.BuiltIn := (List.Drivers[Index].Flags and DeviceDriverBuiltIn) <> 0;
      Info.Checked := (List.Drivers[Index].Flags and DeviceDriverChecked) <> 0;
      Info.BoundCount := List.Drivers[Index].BoundCount;
      Info.RuleCount := List.Drivers[Index].MatchCount;
      SetLength(Tree.Drivers, Length(Tree.Drivers) + 1);
      Tree.Drivers[High(Tree.Drivers)] := Info;
    end;
    List.AfterIndex := List.Next;
    Inc(Pages);
  until (List.More = 0) or (List.Count = 0) or (Pages >= MaximumPages);
end;

procedure FillDeviceEvent(Tree: TDeviceTree; constref Source: TAbiDeviceEvent; Event: TDeviceEvent);
var
  Node: TDeviceNode;
begin
  Event.Sequence := Source.Sequence;
  Event.Time := Source.Time;
  Event.KernelNodeId := Source.NodeId;
  Event.Kind := DeviceEventKindText(Source.Kind);
  if Source.Kind = DeviceEventEventsLost then
    Event.Status := StatusNotKnown
  else
    Event.Status := StatusOfDeviceState(Source.State);
  Event.StatusCode := DeviceStatusCodeText(Source.StatusCode);
  Event.Driver := FieldText(Source.Driver);
  Event.Text := FieldText(Source.Text);
  Node := Tree.FindKernelNode(Source.NodeId);
  if Node <> nil then
    Event.NodeId := Node.Id
  else
    Event.NodeId := '';
end;

procedure ReadDeviceTimeline(Tree: TDeviceTree; Reader: TDeviceManagerReader; AfterSequence: QWord);
var
  Page: TAbiDevicesEventPage;
  Index: Integer;
  Pages: Integer;
  First: Integer;
begin
  First := Tree.EventCount;
  Page := Default(TAbiDevicesEventPage);
  Page.AfterSequence := AfterSequence;
  Pages := 0;
  repeat
    if Reader.Control(ControlDevicesReadEvents, Page, SizeOf(Page)) <> ErrorNone then
      Exit;
    if Pages = 0 then
      Inc(Tree.EventsLost, Page.Lost);
    for Index := 0 to Integer(Page.Count) - 1 do
      FillDeviceEvent(Tree, Page.Events[Index], Tree.AddEvent);
    if Page.Count > 0 then
      Page.AfterSequence := Page.Events[Page.Count - 1].Sequence;
    Inc(Pages);
  until (Page.Count = 0) or (Pages >= MaximumPages);
  AnnotateRecoveries(Tree, First);
end;

{ The hardware data's node of an ACPI or I2C node (the kernel's
  location is Linux's device name, PNP0C0A:00; the hardware data names
  the device by its namespace path) or of a device tree node: the one
  its firmware path names. }
function FindByFirmwarePath(Tree: TDeviceTree; Reader: TDeviceManagerReader;
  constref Summary: TAbiDeviceNodeSummary): TDeviceNode;
var
  Identity: TAbiDeviceIdentity;
  Path: string;
begin
  Result := nil;
  if (Summary.Bus <> DeviceBusAcpi) and (Summary.Bus <> DeviceBusI2c) and (Summary.Bus <> DeviceBusDeviceTree) then
    Exit;
  if not Describe(Reader, Summary.Id, DevicePartIdentity, Identity, SizeOf(Identity)) then
    Exit;
  Path := FieldText(Identity.FirmwarePath);
  if Path = '' then
    Exit;
  if Summary.Bus = DeviceBusDeviceTree then
    Result := Tree.Find(DeviceManagerNodeId(DeviceBusDeviceTree, Path))
  else
    Result := Tree.Find('acpi/' + Path);
  if (Result <> nil) and (Result.KernelId <> 0) then
    Result := nil;
end;

{ The node for Summary: the hardware data's, or one of its own. }
function PlaceNode(Tree: TDeviceTree; Reader: TDeviceManagerReader; constref Summary: TAbiDeviceNodeSummary;
  const Summaries: TSummaryList; const Placed: TNodeList; out OwnNode: Boolean): TDeviceNode;
var
  NodeId: string;
  ParentIndex: Integer;
  Parent: TDeviceNode;
begin
  OwnNode := False;
  if (Summary.Bus = DeviceBusRoot) and (Summary.ParentId = 0) then
    Exit(Tree.Root);
  NodeId := DeviceManagerNodeId(Summary.Bus, FieldText(Summary.Location));
  Result := Tree.Find(NodeId);
  if Result = nil then
    Result := FindByFirmwarePath(Tree, Reader, Summary);
  if (Result = nil) and (Summary.Bus <> DeviceBusPci) then
    Result := FindByLocation(Tree, DeviceBusOf(Summary.Bus), FieldText(Summary.Location));
  if (Result <> nil) and (Result.KernelId = 0) then
    Exit;
  Parent := nil;
  ParentIndex := IndexOfKernelId(Summaries, Summary.ParentId);
  if ParentIndex >= 0 then
    Parent := Placed[ParentIndex];
  OwnNode := True;
  Result := MakeNode(Tree, Reader, Summary, NodeId, Parent);
end;

function MergeDeviceManagerNodes(Tree: TDeviceTree; Reader: TDeviceManagerReader): Boolean;
var
  Info: TAbiDevicesSnapshotInfo;
  Summaries: TSummaryList;
  Placed: TNodeList;
  OwnNodes: array of Boolean;
  Generation: QWord;
  Consistent: Boolean;
  Error: LongInt;
  Pass: Integer;
  Index: Integer;
  Removed: Boolean;
  Dependencies: TAbiDeviceDependencies;
begin
  Info := Default(TAbiDevicesSnapshotInfo);
  Error := Reader.Control(ControlDevicesGetSnapshotInfo, Info, SizeOf(Info));
  if Error = ErrorNone then
    Error := ReadSummaries(Reader, Summaries, Generation, Consistent);
  if Error <> ErrorNone then
  begin
    Tree.Problems.Add(Format('The device manager (%s) could not be read: error %d', [Reader.Name, Error]));
    Exit(False);
  end;
  if not Consistent then
    Tree.Problems.Add('The devices kept changing while they were read: the tree may be torn');
  Tree.HasDeviceManager := True;
  Tree.Generation := Generation;
  Tree.LastEventSequence := Info.LastEventSequence;
  SetLength(Placed, Length(Summaries));
  SetLength(OwnNodes, Length(Summaries));
  { Connected devices first, so one that came back takes its place
    before the record of its earlier self. }
  for Pass := 0 to 1 do
    for Index := 0 to High(Summaries) do
    begin
      Removed := Summaries[Index].State = DeviceStateRemoved;
      if Removed <> (Pass = 1) then
        Continue;
      Placed[Index] := PlaceNode(Tree, Reader, Summaries[Index], Summaries, Placed, OwnNodes[Index]);
      ApplyRecords(Tree, Reader, Placed[Index], Summaries[Index], OwnNodes[Index]);
    end;
  for Index := 0 to High(Summaries) do
    if Describe(Reader, Summaries[Index].Id, DevicePartDependencies, Dependencies, SizeOf(Dependencies)) then
      SetLinks(Tree, Placed[Index], Dependencies);
  ReadDrivers(Tree, Reader);
  { The class devices under the devices that published them. }
  AddKernelClassDevices(Tree, Reader);
  ReadDeviceTimeline(Tree, Reader, 0);
  Tree.Link;
  Result := True;
end;

end.
