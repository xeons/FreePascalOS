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
  The PCI functions as nodes: one for each function ("pci/0000:00:14.0")
  under the bridge whose secondary bus it is on, or under a root bus
  node ("pci/0000:00") for the buses no bridge leads to. Each gets a
  name from its vendor and class codes, its identifiers as the matcher
  will see them, its BARs as resources, its PCI Express link, its
  capabilities by name, and the built-in driver that took it (from the
  kernel's claim table, HardwareDataPciDevice): "no driver" when none
  did, which is the driver audit. Bridges are the PCI core's own.

  With root's rights the whole configuration space comes too
  (HardwareDataPciFunction): the Details tab shows it decoded as the
  hardware report does.
}
unit Devices.PciNodes;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Devices.Model;

{ Adds a node for the PCI function described by Summary; Full (with
  HasFull) its whole configuration space, for root. }
function AddPciNode(Tree: TDeviceTree; constref Summary: TAbiPciDevice; HasFull: Boolean;
  constref Full: TAbiPciFunction): TDeviceNode;
{ The root bus nodes and each function's parent, once every function is
  in. }
procedure LinkPciNodes(Tree: TDeviceTree);
{ "pci/0000:00:14.0" }
function PciNodeId(Segment: Word; Bus, Device, FunctionNumber: Byte): string;
{ The node of the PCI function with requester id RequesterId (bus,
  device, function) on Segment, or nil. }
function FindPciNode(Tree: TDeviceTree; Segment: Word; RequesterId: LongWord): TDeviceNode;

implementation

uses
  Classes,
  SysUtils,
  Devices.Names,
  HardwareReport.Names,
  HardwareReport.Writer,
  HardwareReport.Pci,
  HardwareReport.PciCapabilities;

const
  PciBridgeProperty = 'Secondary bus';
  ClassBridge = $06;
  SubclassHostBridge = $00;
  SubclassPciBridge = $04;
  SubclassSemiTransparentBridge = $09;

function PciNodeId(Segment: Word; Bus, Device, FunctionNumber: Byte): string;
begin
  Result := LowerCase(Format('pci/%.4x:%.2x:%.2x.%d', [Segment, Bus, Device, FunctionNumber]));
end;

function PciBusId(Segment: Word; Bus: Byte): string;
begin
  Result := LowerCase(Format('pci/%.4x:%.2x', [Segment, Bus]));
end;

function FindPciNode(Tree: TDeviceTree; Segment: Word; RequesterId: LongWord): TDeviceNode;
begin
  Result := Tree.Find(PciNodeId(Segment, Byte(RequesterId shr 8), Byte((RequesterId shr 3) and $1F),
    Byte(RequesterId and 7)));
end;

function VirtioName(DeviceId: Word): string;
var
  Kind: Integer;
begin
  if DeviceId >= $1040 then
    Kind := DeviceId - $1040
  else
    case DeviceId of
      $1000: Kind := 1;
      $1001: Kind := 2;
      $1002: Kind := 5;
      $1003: Kind := 3;
      $1005: Kind := 4;
      $1009: Kind := 9;
    else
      Kind := -1;
    end;
  case Kind of
    1: Result := 'virtio network device';
    2: Result := 'virtio block device';
    3: Result := 'virtio console';
    4: Result := 'virtio entropy source';
    5: Result := 'virtio memory balloon';
    9: Result := 'virtio 9P transport';
    16: Result := 'virtio GPU';
    18: Result := 'virtio input device';
    19: Result := 'virtio socket device';
    26: Result := 'virtio file system';
    25: Result := 'virtio sound device';
  else
    Result := 'virtio device';
  end;
end;

function PciDeviceName(constref Summary: TAbiPciDevice): string;
var
  ClassText: string;
  Vendor: string;
  Chip: TGraphicsChip;
begin
  if (Summary.VendorId = $1AF4) and (Summary.DeviceId >= $1000) and (Summary.DeviceId <= $107F) then
    Exit(VirtioName(Summary.DeviceId));
  if (Summary.VendorId = $1234) and (Summary.DeviceId = $1111) then
    Exit('Bochs display adapter');
  ClassText := PciClassName(Summary.ClassCode, Summary.Subclass, Summary.ProgrammingInterface);
  if ClassText = '' then
    ClassText := Format('device of class %.2xh', [Summary.ClassCode]);
  if Summary.ClassCode = $03 then
  begin
    Chip := IdentifyGraphicsChip(Summary.VendorId, Summary.DeviceId);
    if Chip.Known then
      Exit(Chip.Family);
  end;
  Vendor := VendorName(Summary.VendorId);
  if Vendor <> '' then
    Result := Vendor + ' ' + ClassText
  else
    Result := UpperCase(Copy(ClassText, 1, 1)) + Copy(ClassText, 2, MaxInt);
end;

function IsCoreBridge(constref Summary: TAbiPciDevice): Boolean;
begin
  Result := (Summary.ClassCode = ClassBridge) and (Summary.Subclass in [SubclassHostBridge, SubclassPciBridge,
    SubclassSemiTransparentBridge]);
end;

function DriverText(constref Summary: TAbiPciDevice): string;
begin
  SetString(Result, PChar(@Summary.Driver[0]), StrLen(PChar(@Summary.Driver[0])));
end;

function LinkText(Speed, Width: Byte): string;
begin
  Result := Format('%s x%d', [LinkSpeedText(Speed), Width]);
end;

procedure AddIdentifiers(Node: TDeviceNode; constref Summary: TAbiPciDevice);
begin
  if Summary.HeaderType = 0 then
    Node.Identifiers.Add(Format('pci:v%.4Xd%.4Xsv%.4Xsd%.4X', [Summary.VendorId, Summary.DeviceId,
      Summary.SubsystemVendorId, Summary.SubsystemId]));
  Node.Identifiers.Add(Format('pci:v%.4Xd%.4X', [Summary.VendorId, Summary.DeviceId]));
  Node.Identifiers.Add(LowerCase(Format('%.4x:%.4x', [Summary.VendorId, Summary.DeviceId])));
  Node.Identifiers.Add(Format('pci:c%.2X%.2X%.2X', [Summary.ClassCode, Summary.Subclass,
    Summary.ProgrammingInterface]));
end;

procedure AddProperties(Node: TDeviceNode; constref Summary: TAbiPciDevice);
var
  Index: Integer;
  Names: string;
  Interrupts: string;
begin
  Node.AddProperty('Vendor', Format('%.4xh %s', [Summary.VendorId, VendorName(Summary.VendorId)]));
  Node.AddProperty('Device', Format('%.4xh', [Summary.DeviceId]));
  if Summary.HeaderType = 0 then
    Node.AddProperty('Subsystem', Format('%.4x:%.4x %s', [Summary.SubsystemVendorId, Summary.SubsystemId,
      VendorName(Summary.SubsystemVendorId)]));
  Node.AddProperty('Revision', Format('%.2xh', [Summary.Revision]));
  Node.AddProperty('Class', Format('%.2x.%.2x.%.2xh (%s)', [Summary.ClassCode, Summary.Subclass,
    Summary.ProgrammingInterface, PciClassName(Summary.ClassCode, Summary.Subclass, Summary.ProgrammingInterface)]));
  if Summary.HeaderType = 1 then
  begin
    Node.AddProperty(PciBridgeProperty, Format('%.2xh', [Summary.SecondaryBus]));
    Node.AddProperty('Subordinate bus', Format('%.2xh', [Summary.SubordinateBus]));
  end;
  if (Summary.Flags and PciDeviceExpress) <> 0 then
  begin
    if Summary.LinkWidth > 0 then
      Node.AddProperty('PCI Express link', LinkText(Summary.LinkSpeed, Summary.LinkWidth) + ', can do ' +
        LinkText(Summary.MaximumLinkSpeed, Summary.MaximumLinkWidth))
    else
      Node.AddProperty('PCI Express link', 'none (an integrated function)');
  end;
  Interrupts := '';
  if (Summary.InterruptFlags and PciInterruptExtendedMessageEnabled) <> 0 then
    Interrupts := 'MSI-X'
  else if (Summary.InterruptFlags and PciInterruptMessageEnabled) <> 0 then
    Interrupts := 'MSI';
  if Summary.InterruptPin in [1..4] then
  begin
    if Interrupts <> '' then
      Interrupts := Interrupts + '; ';
    Interrupts := Interrupts + 'pin INT' + Chr(Ord('A') + Summary.InterruptPin - 1);
    if (Summary.InterruptFlags and PciInterruptLineDisabled) <> 0 then
      Interrupts := Interrupts + ' (disabled)';
  end;
  if Interrupts <> '' then
    Node.AddProperty('Interrupts', Interrupts);
  Names := '';
  for Index := 0 to Summary.CapabilityCount - 1 do
  begin
    if Names <> '' then
      Names := Names + ', ';
    Names := Names + StandardCapabilityName(Summary.CapabilityIds[Index]);
  end;
  for Index := 0 to Summary.ExtendedCapabilityCount - 1 do
  begin
    if Names <> '' then
      Names := Names + ', ';
    Names := Names + ExtendedCapabilityName(Summary.ExtendedCapabilityIds[Index]);
  end;
  if Names <> '' then
    Node.AddProperty('Capabilities', Names);
  if Summary.ExpansionRomSize > 0 then
    Node.AddProperty('Expansion ROM', SizeWords(Summary.ExpansionRomSize));
end;

procedure AddBars(Node: TDeviceNode; constref Summary: TAbiPciDevice);
var
  Index: Integer;
  Flags: LongWord;
  Kind: TDeviceResourceKind;
  Text: string;
begin
  for Index := 0 to PciBarCount - 1 do
  begin
    Flags := Summary.BarFlags[Index];
    if (Flags and PciBarPresent) = 0 then
      Continue;
    Text := 'BAR ' + IntToStr(Index);
    if (Flags and PciBarIsIoPort) <> 0 then
      Kind := ResourceIoPorts
    else
    begin
      Kind := ResourceMemory;
      if (Flags and PciBarIs64Bit) <> 0 then
        Text := Text + ', 64-bit'
      else
        Text := Text + ', 32-bit';
      if (Flags and PciBarPrefetchable) <> 0 then
        Text := Text + ', prefetchable';
    end;
    Node.AddResource(Kind, Summary.BarAddresses[Index], Summary.BarSizes[Index], Summary.BarAddresses[Index] <> 0,
      Text);
  end;
  if (Summary.HeaderType = 1) and (Summary.SubordinateBus >= Summary.SecondaryBus) then
    Node.AddResource(ResourceBusNumbers, Summary.SecondaryBus, Summary.SubordinateBus - Summary.SecondaryBus + 1,
      True, 'buses behind the bridge');
end;

procedure AddDetails(Node: TDeviceNode; HasFull: Boolean; constref Full: TAbiPciFunction);
var
  Writer: TReportWriter;
begin
  if not HasFull then
  begin
    Node.Details.Add('The configuration space is shown to root only.');
    Exit;
  end;
  Writer := TReportWriter.Create('');
  try
    DescribePciFunction(Writer, Full);
    Node.Details.AddStrings(Writer.Lines);
  finally
    Writer.Free;
  end;
end;

function AddPciNode(Tree: TDeviceTree; constref Summary: TAbiPciDevice; HasFull: Boolean;
  constref Full: TAbiPciFunction): TDeviceNode;
var
  Node: TDeviceNode;
  Address: string;
begin
  Node := TDeviceNode.Create(PciNodeId(Summary.Segment, Summary.Bus, Summary.Device, Summary.FunctionNumber), BusPci);
  Address := LowerCase(Format('%.4x:%.2x:%.2x.%d', [Summary.Segment, Summary.Bus, Summary.Device,
    Summary.FunctionNumber]));
  Node.Name := PciDeviceName(Summary);
  Node.NameSource := 'from its vendor and class codes';
  Node.Location := 'PCI ' + Address;
  Node.Groups := [PciClassGroup(Summary.ClassCode, Summary.Subclass)];
  Node.Driver := DriverText(Summary);
  Node.IsBus := Summary.HeaderType = 1;
  if (Summary.Flags and PciDeviceRemoved) <> 0 then
  begin
    Node.Status := StatusGone;
    Node.StatusText := 'unplugged (its bridge went away)';
  end
  else if Node.Driver <> '' then
  begin
    Node.Status := StatusStarted;
    Node.StatusText := 'taken by the built-in driver ' + Node.Driver;
  end
  else if IsCoreBridge(Summary) then
  begin
    Node.Status := StatusStarted;
    Node.Driver := 'pci';
    Node.DriverImplied := True;
    Node.StatusText := 'a bridge: the PCI core''s own';
  end
  else
  begin
    Node.Status := StatusNoDriver;
    Node.StatusText := 'no driver took this PCI function';
  end;
  AddIdentifiers(Node, Summary);
  AddProperties(Node, Summary);
  AddBars(Node, Summary);
  AddDetails(Node, HasFull, Full);
  Node.LogTags.Add('pci');
  if (Node.Driver <> '') and not Node.DriverImplied then
    Node.LogTags.Add(Node.Driver);
  { The kernel writes the address in capitals, other logs may not. }
  Node.LogMarks.Add(UpperCase(Format('%.2x:%.2x.%d', [Summary.Bus, Summary.Device, Summary.FunctionNumber])));
  Node.LogMarks.Add(LowerCase(Format('%.2x:%.2x.%d', [Summary.Bus, Summary.Device, Summary.FunctionNumber])));
  Result := Tree.Add(Node);
end;

{ The bridge on Segment whose secondary bus is Bus, or nil. }
function BridgeTo(Tree: TDeviceTree; Segment: Word; Bus: Byte): TDeviceNode;
var
  Index: Integer;
  Node: TDeviceNode;
  Prefix: string;
begin
  Prefix := LowerCase(Format('pci/%.4x:', [Segment]));
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (Node.Bus = BusPci) and Node.IsBus and (Copy(Node.Id, 1, Length(Prefix)) = Prefix) and
       (Node.PropertyValue(PciBridgeProperty) = Format('%.2xh', [Bus])) then
      Exit(Node);
  end;
  Result := nil;
end;

procedure LinkPciNodes(Tree: TDeviceTree);
var
  Index: Integer;
  Node: TDeviceNode;
  Bridge: TDeviceNode;
  RootBus: TDeviceNode;
  Segment: Word;
  Bus: Byte;
  Count: Integer;
begin
  Count := Tree.Count;
  for Index := 0 to Count - 1 do
  begin
    Node := Tree[Index];
    if (Node.Bus <> BusPci) or (Length(Node.Id) <> Length('pci/0000:00:00.0')) then
      Continue;
    Segment := Word(StrToIntDef('$' + Copy(Node.Id, 5, 4), 0));
    Bus := Byte(StrToIntDef('$' + Copy(Node.Id, 10, 2), 0));
    Bridge := BridgeTo(Tree, Segment, Bus);
    if (Bridge <> nil) and (Bridge <> Node) then
    begin
      Node.ParentId := Bridge.Id;
      Continue;
    end;
    RootBus := Tree.Find(PciBusId(Segment, Bus));
    if RootBus = nil then
    begin
      RootBus := TDeviceNode.Create(PciBusId(Segment, Bus), BusPci);
      RootBus.Name := 'PCI root bus ' + LowerCase(Format('%.4x:%.2x', [Segment, Bus]));
      RootBus.NameSource := 'the kernel''s PCI scan';
      RootBus.Location := Format('PCI segment %.4x, bus %.2x', [Segment, Bus]);
      RootBus.Groups := [GroupSystem];
      RootBus.IsBus := True;
      RootBus.Status := StatusStarted;
      RootBus.Driver := 'pci';
      RootBus.DriverImplied := True;
      RootBus.StatusText := 'a root bus: the PCI core''s own';
      RootBus.ParentId := RootNodeId;
      Tree.Add(RootBus);
    end;
    Node.ParentId := RootBus.Id;
  end;
end;

end.
