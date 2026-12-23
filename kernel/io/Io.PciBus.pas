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
  The PCI bus's device nodes (migration phase 1, the PCI step:
  docs/architecture/driver-framework.md).

  Io.Pci finds the functions; this unit makes a node for each, below
  the bridge whose secondary bus it is on, or below a root bus node
  ("pci0000:00") for the buses no bridge leads to. A node gets:

  - its location ("0000:00:1f.2") and a name from its class
    (Io.PciClassNames);
  - its identifiers (vendor, device, subsystem, class, revision), the
    text forms the matcher and people use (Io.DeviceMatching);
  - its resources: the BARs with the sizes measured at start
    (Io.PciSizes; a hot plugged function's are read when it arrives,
    before any driver has it), the expansion ROM, the interrupt pin and
    line, the message interrupts it can have; and its DMA group and
    domain, read when asked (the IOMMU starts after the buses are
    scanned);
  - properties: its capabilities, its PCI Express port type, whether it
    is a hot plug capable port, whether it arrived by hot plug;
  - once the ACPI namespace is loaded (AttachPciFirmwareCompanions),
    its firmware companion (the ACPI device whose _ADR names it) and
    the companion's _DEP list as ordering links: to the node whose
    companion it names, or, for an ACPI object that is no node yet (the
    ACPI bus is still on the old path), an unresolved link that is
    recorded and not waited on.

  The parent is a supplier of every node (a function waits for its
  bridge), so bridges are started by a driver of their own
  (Drivers.PciBridge), which does nothing more for now: the windows and
  hot plug stay Io.Pci's and Io.PciHotplug's.

  After boot, Io.PciHotplug makes nodes for what a hot plugged link
  brought (CreatePciDeviceNodes with HotPlugged) and marks the nodes of
  what went away removed (MarkRemovedPciNodes).
}
unit Io.PciBus;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci,
  Io.DeviceNodes;

{ Nodes for every function that has none (a live one) yet; offered to
  the device manager. Returns how many were made. }
function CreatePciDeviceNodes(HotPlugged: Boolean): LongInt;
{ The functions Io.Pci marked removed: their nodes are removed. }
procedure MarkRemovedPciNodes;
{ ACPI companions and _DEP, after the namespace is loaded. }
procedure AttachPciFirmwareCompanions;
{ Before a query: what changes after a node is made (DMA). }
procedure RefreshPciNode(Node: PDeviceNode);

function PciOfNode(Node: PDeviceNode): PPciDevice;
{ The live node of Pci, nil if none. }
function FindPciNode(Pci: PPciDevice): PDeviceNode;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.PciClassNames,
  Io.PciSizes,
  Io.DmaRemapping,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Io.PlatformDevices;

const
  ConfigurationSubsystemVendor = $2C;
  ConfigurationSubsystem = $2E;
  ConfigurationCapabilities = $34;
  ConfigurationInterruptPin = $3D;
  ConfigurationSecondaryBus = $19;
  StatusCapabilitiesList = $0010;
  HeaderTypeMask = $7F;
  HeaderTypeBridge = 1;
  HeaderTypeMultiFunction = $80;

  CapabilityPowerManagement = $01;
  CapabilityVendor = $09;
  CapabilityBridgeSubsystem = $0D;
  ExpressCapabilities = $02;
  ExpressSlotImplemented = $0100;
  ExpressSlotCapabilities = $14;
  SlotHotPlugCapable = $00000040;
  MessageControl = $02;

  MaximumRootBuses = 16;
  MaximumCapabilityWalk = 48;

var
  RootBuses: array[0..MaximumRootBuses - 1] of PDeviceNode;
  RootBusCount: LongInt;

function PciOfNode(Node: PDeviceNode): PPciDevice;
begin
  if (Node = nil) or (Node^.Bus <> DeviceBusPci) then
    Exit(nil);
  Result := PPciDevice(Node^.BusDevice);
end;

function FindPciNode(Pci: PPciDevice): PDeviceNode;
begin
  Result := FindDeviceNodeOfBusDevice(DeviceBusPci, Pci);
  if (Result <> nil) and (Result^.State = DeviceStateRemoved) then
    Result := nil;
end;

procedure FormatLocation(Pci: PPciDevice; Text: PChar; Capacity: PtrUInt);
begin
  Text[0] := #0;
  AppendHexText(Text, Capacity, Pci^.Segment, 4);
  AppendText(Text, Capacity, ':');
  AppendHexText(Text, Capacity, Pci^.Bus, 2);
  AppendText(Text, Capacity, ':');
  AppendHexText(Text, Capacity, Pci^.Device, 2);
  AppendText(Text, Capacity, '.');
  AppendHexText(Text, Capacity, Pci^.FunctionNumber, 1);
end;

function IsBridge(Pci: PPciDevice): Boolean;
begin
  Result := (Pci^.HeaderType and HeaderTypeMask) = HeaderTypeBridge;
end;

{ --- Root buses and parents ------------------------------------------------------- }

function RootBusNode(Segment: Word; Bus: Byte): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
  Value: Int64;
begin
  for Index := 0 to RootBusCount - 1 do
    if ReadNodeIntegerProperty(RootBuses[Index], 'pci.segment', Value) and (Value = Segment) and
       ReadNodeIntegerProperty(RootBuses[Index], 'pci.bus', Value) and (Value = Bus) then
      Exit(RootBuses[Index]);
  Result := nil;
  if RootBusCount >= MaximumRootBuses then
    Exit;
  { Below its host bridge's node, where the device tree has one (an
    ECAM host, the Pi 5's brcm-pcie). }
  Node := CreateDeviceNode(PDeviceNode(PlatformHostBridgeNode(Segment)), DeviceBusPci);
  if Node = nil then
    Exit;
  Node^.Location[0] := #0;
  AppendText(@Node^.Location[0], SizeOf(Node^.Location), 'pci');
  AppendHexText(@Node^.Location[0], SizeOf(Node^.Location), Segment, 4);
  AppendText(@Node^.Location[0], SizeOf(Node^.Location), ':');
  AppendHexText(@Node^.Location[0], SizeOf(Node^.Location), Bus, 2);
  CopyText(@Node^.Name[0], 'PCI root bus', SizeOf(Node^.Name));
  SetNodeIntegerProperty(Node, 'pci.segment', Segment);
  SetNodeIntegerProperty(Node, 'pci.bus', Bus);
  { Driven by the PCI code itself (Io.Pci): started as it is made. }
  Node^.State := DeviceStateStarted;
  Node^.Flags := DeviceNodeFlagBus;
  RootBuses[RootBusCount] := Node;
  Inc(RootBusCount);
  PublishDeviceNode(Node);
  Result := Node;
end;

{ The bridge function (a node of it, live) whose secondary bus is Bus. }
function BridgeNodeLeadingTo(Segment: Word; Bus: Byte): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
  Pci: PPciDevice;
begin
  for Index := DeviceNodeCount - 1 downto 0 do
  begin
    Node := DeviceNodeAt(Index);
    Pci := PciOfNode(Node);
    if (Pci = nil) or (Node^.State = DeviceStateRemoved) or Pci^.Removed or not IsBridge(Pci) then
      Continue;
    if (Pci^.Segment = Segment) and (PciRead8(Pci, ConfigurationSecondaryBus) = Bus) and (Bus <> 0) then
      Exit(Node);
  end;
  Result := nil;
end;

{ True if a function of the list not yet a node is a bridge to Bus. }
function UnmadeBridgeLeadsTo(Segment: Word; Bus: Byte): Boolean;
var
  Index: Integer;
  Pci: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if not Pci^.Removed and IsBridge(Pci) and (Pci^.Segment = Segment) and (Bus <> 0) and
       (PciRead8(Pci, ConfigurationSecondaryBus) = Bus) and (FindPciNode(Pci) = nil) then
      Exit(True);
  end;
  Result := False;
end;

{ --- What a function has ----------------------------------------------------------- }

procedure ReadIdentity(Pci: PPciDevice; out Identity: TPciIdentity);
var
  Offset: Word;
begin
  Identity.VendorId := Pci^.VendorId;
  Identity.DeviceId := Pci^.DeviceId;
  Identity.ClassCode := (LongWord(Pci^.ClassCode) shl 16) or (LongWord(Pci^.Subclass) shl 8) or
    Pci^.ProgrammingInterface;
  Identity.Revision := Pci^.Revision;
  Identity.SubsystemVendorId := 0;
  Identity.SubsystemId := 0;
  if (Pci^.HeaderType and HeaderTypeMask) = 0 then
  begin
    Identity.SubsystemVendorId := PciRead16(Pci, ConfigurationSubsystemVendor);
    Identity.SubsystemId := PciRead16(Pci, ConfigurationSubsystem);
  end
  else if IsBridge(Pci) then
  begin
    Offset := FindPciCapability(Pci, CapabilityBridgeSubsystem);
    if Offset <> 0 then
    begin
      Identity.SubsystemVendorId := PciRead16(Pci, Offset + 4);
      Identity.SubsystemId := PciRead16(Pci, Offset + 6);
    end;
  end;
end;

function CapabilityName(Id: Byte): PChar;
begin
  case Id of
    CapabilityPowerManagement: Result := 'pm';
    PciCapabilityMessageInterrupts: Result := 'msi';
    CapabilityVendor: Result := 'vendor';
    CapabilityBridgeSubsystem: Result := 'ssvid';
    PciCapabilityExpress: Result := 'express';
    PciCapabilityExtendedMessageInterrupts: Result := 'msix';
    $03: Result := 'vpd';
    $0A: Result := 'debug';
    $12: Result := 'sata';
    $13: Result := 'af';
  else
    Result := nil;
  end;
end;

procedure DescribeCapabilities(Node: PDeviceNode; Pci: PPciDevice);
var
  Text: array[0..DevicePropertyTextLength - 1] of Char;
  Offset: Byte;
  Walked: Integer;
  Name: PChar;
begin
  Text[0] := #0;
  if (PciRead16(Pci, PciConfigurationStatus) and StatusCapabilitiesList) <> 0 then
  begin
    Offset := PciRead8(Pci, ConfigurationCapabilities) and $FC;
    Walked := 0;
    while (Offset >= $40) and (Walked < MaximumCapabilityWalk) do
    begin
      Name := CapabilityName(PciRead8(Pci, Offset));
      if Name <> nil then
      begin
        if Text[0] <> #0 then
          AppendText(@Text[0], SizeOf(Text), ' ');
        AppendText(@Text[0], SizeOf(Text), Name);
      end;
      Offset := PciRead8(Pci, Offset + 1) and $FC;
      Inc(Walked);
    end;
  end;
  SetNodeTextProperty(Node, 'pci.capabilities', @Text[0]);
end;

function ExpressTypeName(PortType: LongWord): PChar;
begin
  case PortType of
    0: Result := 'endpoint';
    1: Result := 'legacy endpoint';
    4: Result := 'root port';
    5: Result := 'upstream port';
    6: Result := 'downstream port';
    7: Result := 'PCI Express to PCI bridge';
    8: Result := 'PCI to PCI Express bridge';
    9: Result := 'root complex integrated endpoint';
    10: Result := 'root complex event collector';
  else
    Result := 'unknown';
  end;
end;

procedure DescribeExpress(Node: PDeviceNode; Pci: PPciDevice);
var
  Offset: Word;
  Capabilities: Word;
begin
  Offset := FindPciCapability(Pci, PciCapabilityExpress);
  if Offset = 0 then
    Exit;
  Capabilities := PciRead16(Pci, Offset + ExpressCapabilities);
  SetNodeTextProperty(Node, 'pci.express-type', ExpressTypeName((Capabilities shr 4) and $F));
  if IsBridge(Pci) and ((Capabilities and ExpressSlotImplemented) <> 0) and
     ((PciRead32(Pci, Offset + ExpressSlotCapabilities) and SlotHotPlugCapable) <> 0) then
    SetNodeIntegerProperty(Node, 'pci.hot-plug-port', 1);
end;

procedure DescribeBars(Node: PDeviceNode; Pci: PPciDevice; HotPlugged: Boolean);
var
  BarIndex: Integer;
  Bar: TPciBar;
  Found: Boolean;
  Flags: LongWord;
  DeviceIndex: Integer;
  BarValue: LongWord;
  Kind: LongWord;
begin
  if (Pci^.HeaderType and HeaderTypeMask) <> 0 then
    Exit;
  DeviceIndex := PciDeviceIndexOf(Pci);
  BarIndex := 0;
  while BarIndex < PciBarSlots do
  begin
    { At boot the sizes measured before any driver (the firmware's
      framebuffer is in use); a hot plugged function is nobody's yet. }
    if HotPlugged then
      Found := PciReadBar(Pci, BarIndex, Bar)
    else
      Found := ReadRecordedPciBar(DeviceIndex, BarIndex, Bar);
    BarValue := PciRead32(Pci, PciConfigurationBar0 + Word(BarIndex) * 4);
    if Found and (Bar.SizeInBytes > 0) then
    begin
      Flags := 0;
      if Bar.Is64Bit then
        Flags := Flags or DeviceResource64Bit;
      if not Bar.IsIoPort and ((BarValue and $8) <> 0) then
        Flags := Flags or DeviceResourcePrefetchable;
      if Bar.IsIoPort then
        Kind := DeviceResourcePorts
      else
        Kind := DeviceResourceMemory;
      AddNodeResource(Node, Kind, BarIndex, Flags, Bar.PhysicalAddress, Bar.SizeInBytes);
    end;
    if not ((BarValue and 1) <> 0) and ((BarValue and $6) = $4) then
      Inc(BarIndex, 2)
    else
      Inc(BarIndex);
  end;
  if not HotPlugged and (RecordedPciRomSize(DeviceIndex) > 0) then
    AddNodeResource(Node, DeviceResourceExpansionRom, 6, 0, 0, RecordedPciRomSize(DeviceIndex));
end;

procedure DescribeInterrupts(Node: PDeviceNode; Pci: PPciDevice);
var
  Pin: Byte;
  Offset: Word;
  Control: Word;
begin
  Pin := PciRead8(Pci, ConfigurationInterruptPin);
  if (Pin >= 1) and (Pin <= 4) then
    AddNodeResource(Node, DeviceResourceInterruptPin, 0, 0, Pin, PciRead8(Pci, PciConfigurationInterruptLine));
  Offset := FindPciCapability(Pci, PciCapabilityMessageInterrupts);
  if Offset <> 0 then
  begin
    Control := PciRead16(Pci, Offset + MessageControl);
    AddNodeResource(Node, DeviceResourceMessageInterrupts, 0, 0, 0, QWord(1) shl ((Control shr 1) and 7));
  end;
  Offset := FindPciCapability(Pci, PciCapabilityExtendedMessageInterrupts);
  if Offset <> 0 then
  begin
    Control := PciRead16(Pci, Offset + MessageControl);
    AddNodeResource(Node, DeviceResourceMessageInterrupts, 1, 0, 0, QWord(Control and $7FF) + 1);
  end;
end;

procedure DescribeFunction(Node: PDeviceNode; Pci: PPciDevice; HotPlugged: Boolean);
var
  Count: Integer;
begin
  Node^.BusDevice := Pci;
  Node^.PciHeaderType := Pci^.HeaderType;
  FormatLocation(Pci, @Node^.Location[0], SizeOf(Node^.Location));
  ReadIdentity(Pci, Node^.Pci);
  CopyText(@Node^.Name[0], PciClassName(Node^.Pci.ClassCode), SizeOf(Node^.Name));
  Count := FormatPciIdentifiers(Node^.Pci, @Node^.Identifiers[0][0], DeviceMaximumIdentifiers);
  Node^.IdentifierCount := Count;
  SetNodeIntegerProperty(Node, 'pci.segment', Pci^.Segment);
  SetNodeIntegerProperty(Node, 'pci.bus', Pci^.Bus);
  SetNodeIntegerProperty(Node, 'pci.device', Pci^.Device);
  SetNodeIntegerProperty(Node, 'pci.function', Pci^.FunctionNumber);
  SetNodeIntegerProperty(Node, 'pci.revision', Pci^.Revision);
  if (Pci^.HeaderType and HeaderTypeMultiFunction) <> 0 then
    SetNodeIntegerProperty(Node, 'pci.multifunction', 1);
  DescribeCapabilities(Node, Pci);
  DescribeExpress(Node, Pci);
  DescribeBars(Node, Pci, HotPlugged);
  DescribeInterrupts(Node, Pci);
  if IsBridge(Pci) then
    SetNodeIntegerProperty(Node, 'pci.secondary-bus', PciRead8(Pci, ConfigurationSecondaryBus));
  if HotPlugged then
  begin
    Node^.Flags := Node^.Flags or DeviceNodeFlagHotPlugged;
    SetNodeIntegerProperty(Node, 'hot-plugged', 1);
    { Behind a hot plugged link: outside the machine (USB4, Thunderbolt). }
    SetNodeIntegerProperty(Node, 'external-facing', 1);
  end;
end;

{ A node for Pci, below its bridge or root bus; nil if the parent is a
  bridge that has no node yet. }
function MakeNode(Pci: PPciDevice; HotPlugged: Boolean): PDeviceNode;
var
  Parent: PDeviceNode;
begin
  Result := nil;
  Parent := BridgeNodeLeadingTo(Pci^.Segment, Pci^.Bus);
  if Parent = nil then
  begin
    if UnmadeBridgeLeadsTo(Pci^.Segment, Pci^.Bus) then
      Exit;
    Parent := RootBusNode(Pci^.Segment, Pci^.Bus);
  end;
  Result := CreateDeviceNode(Parent, DeviceBusPci);
  if Result = nil then
    Exit;
  DescribeFunction(Result, Pci, HotPlugged);
  PublishDeviceNode(Result);
  OfferDeviceNode(Result);
end;

function CreatePciDeviceNodes(HotPlugged: Boolean): LongInt;
var
  Index: Integer;
  Pci: PPciDevice;
  Progress: Boolean;
  Waiting: Boolean;
begin
  Result := 0;
  { Bridges before what is below them: a function whose bridge has no
    node yet waits for the next round. }
  repeat
    Progress := False;
    Waiting := False;
    for Index := 0 to PciDeviceCount - 1 do
    begin
      Pci := PciDeviceAt(Index);
      if Pci^.Removed or (FindPciNode(Pci) <> nil) then
        Continue;
      if MakeNode(Pci, HotPlugged) <> nil then
      begin
        Inc(Result);
        Progress := True;
      end
      else
        Waiting := True;
    end;
  until not Progress or not Waiting;
end;

procedure MarkRemovedPciNodes;
var
  Index: LongInt;
  Node: PDeviceNode;
  Pci: PPciDevice;
begin
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    Pci := PciOfNode(Node);
    if (Pci <> nil) and Pci^.Removed and (Node^.State <> DeviceStateRemoved) then
      RemoveDeviceNode(Node);
  end;
end;

{ --- DMA, read when asked ------------------------------------------------------------- }

procedure RefreshPciNode(Node: PDeviceNode);
var
  Pci: PPciDevice;
  Remap: PDmaRemapDevice;
  Domain: LongWord;
  Index: LongInt;
begin
  Pci := PciOfNode(Node);
  if Pci = nil then
    Exit;
  Remap := DmaRemapDeviceOf(Pci);
  Domain := DeviceDmaDirect;
  if Remap <> nil then
  begin
    if Remap^.Fenced then
      Domain := DeviceDmaBlocked
    else if DmaRemapDeviceIsTranslated(Remap) then
      Domain := DeviceDmaTranslated
    else
      Domain := DeviceDmaIdentity;
  end;
  LockDeviceTree;
  for Index := 0 to Node^.ResourceCount - 1 do
    if Node^.Resources[Index].Kind = DeviceResourceDma then
    begin
      Node^.Resources[Index].Index := Domain;
      Node^.Resources[Index].Start := QWord(Int64(DmaRemapGroupOf(Remap)));
      UnlockDeviceTree;
      Exit;
    end;
  if Remap <> nil then
    AddNodeResource(Node, DeviceResourceDma, Domain, 0, QWord(Int64(DmaRemapGroupOf(Remap))), 0);
  UnlockDeviceTree;
end;

{ --- ACPI companions and _DEP --------------------------------------------------------- }

type
  TFoundDependency = record
    Target: PAmlNode;
    Path: array[0..DevicePropertyTextLength - 1] of Char;
  end;

const
  MaximumDependencies = 8;

var
  { The nodes AttachPciFirmwareCompanions gave a companion this time
    (phase 1's thread only). }
  Attached: array[0..MaximumDeviceNodes - 1] of PDeviceNode;

function ReferencedNode(constref Element: TAmlValue): PAmlNode;
begin
  Result := nil;
  case Element.Kind of
    AmlNodeReference: Result := PAmlNode(Element.Node);
    AmlNamePath:
      if Element.Bytes <> nil then
        Result := LookupNameString(PAmlNode(Element.Node), Element.Bytes^.Data, Element.Bytes^.Length);
    AmlString:
      if Element.Bytes <> nil then
        Result := LookupText(PAmlNode(Element.Node), PChar(Element.Bytes^.Data));
  end;
end;

{ The companion's _DEP targets (the interpreter's lock held). }
function ReadDependencies(Companion: PAmlNode; var Found: array of TFoundDependency): LongInt;
var
  Value: TAmlValue;
  Index: LongWord;
  Target: PAmlNode;
begin
  Result := 0;
  if not EvaluateChild(Companion, '_DEP', Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) then
    for Index := 1 to Value.Package^.Count do
    begin
      if Result >= Length(Found) then
        Break;
      Target := ReferencedNode(Value.Package^.Elements[Index - 1]);
      if Target = nil then
        Continue;
      Found[Result].Target := Target;
      BuildPath(Target, Found[Result].Path);
      Inc(Result);
    end;
  ReleaseValue(Value);
end;

function NodeOfCompanion(Companion: PAmlNode): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node^.FirmwareCompanion = Companion) and (Node^.State <> DeviceStateRemoved) then
      Exit(Node);
  end;
  Result := nil;
end;

procedure AttachPciFirmwareCompanions;
var
  Index: LongInt;
  Node: PDeviceNode;
  Pci: PPciDevice;
  Companion: PAmlNode;
  Dependencies: array[0..MaximumDependencies - 1] of TFoundDependency;
  DependencyCount: LongInt;
  Dependency: LongInt;
  Path: array[0..DevicePropertyTextLength - 1] of Char;
  AttachedCount: LongInt;
begin
  if not AcpiNamespaceIsLoaded then
    Exit;
  AttachedCount := 0;
  { First every companion, so a _DEP can name another function's. }
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    Pci := PciOfNode(Node);
    if (Pci = nil) or (Node^.FirmwareCompanion <> nil) or (Node^.State = DeviceStateRemoved) then
      Continue;
    LockAmlInterpreter;
    Companion := FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
    if Companion <> nil then
      BuildPath(Companion, Path);
    UnlockAmlInterpreter;
    if Companion = nil then
      Continue;
    LockDeviceTree;
    Node^.FirmwareCompanion := Companion;
    CopyText(@Node^.FirmwarePath[0], @Path[0], SizeOf(Node^.FirmwarePath));
    Node^.Flags := Node^.Flags or DeviceNodeFlagCompanion;
    SetNodeTextProperty(Node, 'acpi.path', @Path[0]);
    NoteDeviceTreeChange;
    UnlockDeviceTree;
    Attached[AttachedCount] := Node;
    Inc(AttachedCount);
  end;
  for Index := 0 to AttachedCount - 1 do
  begin
    Node := Attached[Index];
    LockAmlInterpreter;
    DependencyCount := ReadDependencies(PAmlNode(Node^.FirmwareCompanion), Dependencies);
    UnlockAmlInterpreter;
    for Dependency := 0 to DependencyCount - 1 do
      AddDeviceLink(Node, NodeOfCompanion(Dependencies[Dependency].Target), DeviceLinkOrdering, 0,
        @Dependencies[Dependency].Path[0]);
  end;
end;

end.
