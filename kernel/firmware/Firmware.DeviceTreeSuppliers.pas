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
  The suppliers a device tree node names, the way Linux's fw_devlink
  finds them (drivers/of/property.c, of_supplier_bindings and
  of_link_property; drivers/base/core.c):

  - Every property of the node is offered to the bindings in Linux's
    order; the first binding that takes a property is the only one
    (a property is never two kinds of link).
  - A list of phandles with arguments (clocks with #clock-cells,
    resets, power-domains, phys, pwms, mboxes, interconnects,
    io-channels, io-backends, hwlocks, nvmem-cells, access-controllers,
    pses, msi-parent; dmas and iommus) is read entry by entry until one
    cannot be (a hole, a phandle that names nothing, a target without
    its #...-cells): what came before it counts.
  - Plain phandle lists: pinctrl-N (N a digit), *-supply, extcon,
    wakeup-parent, leds, backlight, panel, power-supplies, mmc-pwrseq.
  - GPIOs: *-gpios and *-gpio, "gpios" and "gpio" (not on a gpio-hog),
    never ",nr-gpios"; with #gpio-cells.
  - interrupts and interrupts-extended: each interrupt's controller,
    after the interrupt-map of every nexus on the way
    (of_irq_parse_one); interrupt-map: each entry's parent.
  - remote-endpoint, in the node's endpoints below its ports: the
    device the remote endpoint's port belongs to.
  - post-init-providers is ignored (FWLINK_FLAG_IGNORE).
  - iommus, iommu-map and dmas are Linux's optional bindings: only with
    fw_devlink=strict do they hold a probe back. They are reported as
    optional, so the device manager records them without waiting.

  A phandle's target is only a supplier if it and every node above it
  is enabled (of_link_to_phandle). The target is the tree node: often a
  controller, but it can be a node below one (a pin configuration, a
  clock output), which the caller resolves to the device it belongs to.

  Plain Pascal (the shared device tree units), built by the host tests.
}
unit Firmware.DeviceTreeSuppliers;

{$mode objfpc}
{$pointermath on}

interface

uses
  DeviceTree.Blob;

type
  TDeviceTreeSupplier = record
    { The node the phandle names (after interrupt maps, the controller). }
    Node: LongInt;
    { DeviceLink* (Abi.Devices.inc). }
    Kind: LongWord;
    { One of Linux's optional bindings (not waited for). }
    Optional: Boolean;
    { The consumer's property that names it. }
    PropertyName: PChar;
  end;

  TSupplierFoundRoutine = procedure(Context: Pointer; constref Supplier: TDeviceTreeSupplier);

{ Calls Found for every supplier Node names, in property order (a
  supplier named twice is reported twice). }
procedure FindDeviceTreeSuppliers(constref Tree: TDeviceTree; Node: LongInt; Found: TSupplierFoundRoutine;
  Context: Pointer);
{ Node and every node above it are enabled. }
function NodeAndAncestorsAreEnabled(constref Tree: TDeviceTree; Node: LongInt): Boolean;

implementation

uses
  Abi.SystemCalls,
  DeviceTree.Addresses,
  Firmware.DeviceTreeInterrupts;

const
  MaximumEntries = 256;
  MaximumEndpointDepth = 3;

type
  { How a binding reads its property. }
  TBindingForm = (
    { Phandles, each followed by the target's CellsName cells. }
    FormCells,
    { Phandles alone. }
    FormPhandles,
    FormGpio,
    FormInterrupts,
    FormInterruptMap);

  TBinding = record
    { The property's name, or its suffix (Suffix True). }
    Name: PChar;
    Suffix: Boolean;
    CellsName: PChar;
    Form: TBindingForm;
    Kind: LongWord;
    Optional: Boolean;
  end;

const
  { of_supplier_bindings, in its order (remote-endpoint and
    pinctrl-N, which are not plain names, are handled apart; GPIO
    suffixes and "gpio"/"gpios" last but for the regulators, as in
    Linux). }
  Bindings: array[0..29] of TBinding = (
    (Name: 'clocks'; Suffix: False; CellsName: '#clock-cells'; Form: FormCells; Kind: DeviceLinkClock;
      Optional: False),
    (Name: 'interconnects'; Suffix: False; CellsName: '#interconnect-cells'; Form: FormCells;
      Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'iommus'; Suffix: False; CellsName: '#iommu-cells'; Form: FormCells; Kind: DeviceLinkIommu;
      Optional: True),
    (Name: 'iommu-map'; Suffix: False; CellsName: nil; Form: FormCells; Kind: DeviceLinkIommu; Optional: True),
    (Name: 'mboxes'; Suffix: False; CellsName: '#mbox-cells'; Form: FormCells; Kind: DeviceLinkMailbox;
      Optional: False),
    (Name: 'io-channels'; Suffix: False; CellsName: '#io-channel-cells'; Form: FormCells;
      Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'io-backends'; Suffix: False; CellsName: '#io-backend-cells'; Form: FormCells;
      Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'dmas'; Suffix: False; CellsName: '#dma-cells'; Form: FormCells; Kind: DeviceLinkDma; Optional: True),
    (Name: 'power-domains'; Suffix: False; CellsName: '#power-domain-cells'; Form: FormCells;
      Kind: DeviceLinkPower; Optional: False),
    (Name: 'hwlocks'; Suffix: False; CellsName: '#hwlock-cells'; Form: FormCells; Kind: DeviceLinkOrdering;
      Optional: False),
    (Name: 'extcon'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkOrdering;
      Optional: False),
    (Name: 'nvmem-cells'; Suffix: False; CellsName: '#nvmem-cell-cells'; Form: FormCells;
      Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'phys'; Suffix: False; CellsName: '#phy-cells'; Form: FormCells; Kind: DeviceLinkPhy; Optional: False),
    (Name: 'wakeup-parent'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkInterrupt;
      Optional: False),
    (Name: 'pwms'; Suffix: False; CellsName: '#pwm-cells'; Form: FormCells; Kind: DeviceLinkPwm; Optional: False),
    (Name: 'resets'; Suffix: False; CellsName: '#reset-cells'; Form: FormCells; Kind: DeviceLinkReset;
      Optional: False),
    (Name: 'leds'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'backlight'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkOrdering;
      Optional: False),
    (Name: 'panel'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkOrdering; Optional: False),
    (Name: 'msi-parent'; Suffix: False; CellsName: '#msi-cells'; Form: FormCells; Kind: DeviceLinkInterrupt;
      Optional: False),
    (Name: 'pses'; Suffix: False; CellsName: '#pse-cells'; Form: FormCells; Kind: DeviceLinkOrdering;
      Optional: False),
    (Name: 'power-supplies'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkRegulator;
      Optional: False),
    (Name: 'mmc-pwrseq'; Suffix: False; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkOrdering;
      Optional: False),
    (Name: 'gpios'; Suffix: False; CellsName: '#gpio-cells'; Form: FormGpio; Kind: DeviceLinkGpio; Optional: False),
    (Name: 'gpio'; Suffix: False; CellsName: '#gpio-cells'; Form: FormGpio; Kind: DeviceLinkGpio; Optional: False),
    (Name: 'interrupts'; Suffix: False; CellsName: nil; Form: FormInterrupts; Kind: DeviceLinkInterrupt;
      Optional: False),
    (Name: 'interrupts-extended'; Suffix: False; CellsName: nil; Form: FormInterrupts;
      Kind: DeviceLinkInterrupt; Optional: False),
    (Name: 'interrupt-map'; Suffix: False; CellsName: nil; Form: FormInterruptMap; Kind: DeviceLinkInterrupt;
      Optional: False),
    (Name: 'access-controllers'; Suffix: False; CellsName: '#access-controller-cells'; Form: FormCells;
      Kind: DeviceLinkOrdering; Optional: False),
    (Name: '-supply'; Suffix: True; CellsName: nil; Form: FormPhandles; Kind: DeviceLinkRegulator;
      Optional: False));
  { After the regulators: "-gpio" then "-gpios". }
  GpioSuffixBindings: array[0..1] of TBinding = (
    (Name: '-gpio'; Suffix: True; CellsName: '#gpio-cells'; Form: FormGpio; Kind: DeviceLinkGpio; Optional: False),
    (Name: '-gpios'; Suffix: True; CellsName: '#gpio-cells'; Form: FormGpio; Kind: DeviceLinkGpio;
      Optional: False));

function EndsWith(Text, Tail: PChar): Boolean;
var
  TextLength, TailLength: LongWord;
begin
  TextLength := DeviceTreeTextLength(Text);
  TailLength := DeviceTreeTextLength(Tail);
  Result := (TextLength >= TailLength) and DeviceTreeTextIsEqual(Text + (TextLength - TailLength), Tail);
end;

function StartsWith(Text, Head: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while Head[Index] <> #0 do
  begin
    if Text[Index] <> Head[Index] then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

function NodeAndAncestorsAreEnabled(constref Tree: TDeviceTree; Node: LongInt): Boolean;
var
  Step: Integer;
begin
  Step := 0;
  while (Node <> NoNode) and (Step < MaximumDeviceTreeDepth) do
  begin
    if not NodeIsEnabled(Tree, Node) then
      Exit(False);
    Node := ParentNode(Tree, Node);
    Inc(Step);
  end;
  Result := True;
end;

type
  TSearch = record
    Tree: PDeviceTree;
    Found: TSupplierFoundRoutine;
    Context: Pointer;
  end;

procedure Report(var Search: TSearch; Target: LongInt; constref Binding: TBinding; PropertyName: PChar);
var
  Supplier: TDeviceTreeSupplier;
begin
  if (Target = NoNode) or not NodeAndAncestorsAreEnabled(Search.Tree^, Target) then
    Exit;
  Supplier.Node := Target;
  Supplier.Kind := Binding.Kind;
  Supplier.Optional := Binding.Optional;
  Supplier.PropertyName := PropertyName;
  Search.Found(Search.Context, Supplier);
end;

{ Phandles with arguments (CellsName nil: none), until an entry cannot
  be read. iommu-map's entries are four cells, the phandle the second. }
procedure ReadPhandleList(var Search: TSearch; constref Prop: TDeviceTreeProperty; constref Binding: TBinding);
var
  Cells: LongWord;
  Offset: LongWord;
  Target: LongInt;
  Arguments: LongWord;
  Entry: Integer;
begin
  Cells := PropertyCellCount(Prop);
  Offset := 0;
  Entry := 0;
  if DeviceTreeTextIsEqual(Prop.Name, 'iommu-map') then
  begin
    while (Offset + 4 <= Cells) and (Entry < MaximumEntries) do
    begin
      Target := FindNodeByPhandle(Search.Tree^, PropertyCell(Prop, Offset + 1));
      if Target = NoNode then
        Exit;
      Report(Search, Target, Binding, Prop.Name);
      Inc(Offset, 4);
      Inc(Entry);
    end;
    Exit;
  end;
  while (Offset < Cells) and (Entry < MaximumEntries) do
  begin
    { A hole (phandle 0) or a dangling phandle ends the list. }
    if PropertyCell(Prop, Offset) = 0 then
      Exit;
    Target := FindNodeByPhandle(Search.Tree^, PropertyCell(Prop, Offset));
    if Target = NoNode then
      Exit;
    Arguments := 0;
    if (Binding.Form <> FormPhandles) and (Binding.CellsName <> nil) and
       not ReadCellProperty(Search.Tree^, Target, Binding.CellsName, Arguments) then
      Exit;
    if Offset + 1 + Arguments > Cells then
      Exit;
    Report(Search, Target, Binding, Prop.Name);
    Inc(Offset, 1 + Arguments);
    Inc(Entry);
  end;
end;

procedure ReadInterrupts(var Search: TSearch; Node: LongInt; constref Prop: TDeviceTreeProperty;
  constref Binding: TBinding);
var
  Count: LongWord;
  Index: LongWord;
  Interrupt: TDeviceTreeInterrupt;
  Address: TDeviceTreeAddress;
  Size: QWord;
begin
  { "interrupts" yields to "interrupts-extended" (of_irq_parse_one
    reads the extended form first): only the property read counts. }
  if DeviceTreeTextIsEqual(Prop.Name, 'interrupts') and NodeHasProperty(Search.Tree^, Node, 'interrupts-extended') then
    Exit;
  if not ReadRegister(Search.Tree^, Node, 0, Address, Size) then
    Address.CellCount := 0;
  Count := NodeInterruptCount(Search.Tree^, Node);
  Index := 0;
  while Index < Count do
  begin
    if not ReadNodeInterrupt(Search.Tree^, Node, Index, Interrupt) or
       not ResolveInterrupt(Search.Tree^, Interrupt, Address) then
      Exit;
    Report(Search, Interrupt.Parent, Binding, Prop.Name);
    Inc(Index);
  end;
end;

{ of_bus_n_addr_cells: the node's #address-cells or the nearest above,
  else the root's default (1). }
function BusAddressCells(constref Tree: TDeviceTree; Node: LongInt): LongWord;
var
  Step: Integer;
begin
  Step := 0;
  while (Node <> NoNode) and (Step < MaximumDeviceTreeDepth) do
  begin
    if ReadCellProperty(Tree, Node, '#address-cells', Result) then
      Exit;
    Node := ParentNode(Tree, Node);
    Inc(Step);
  end;
  Result := 1;
end;

{ Each entry: the child's address (BusAddressCells) and
  specifier (its #interrupt-cells), the parent's phandle, the parent's
  address (its #address-cells, 0 if it has none) and specifier. }
procedure ReadInterruptMap(var Search: TSearch; Node: LongInt; constref Prop: TDeviceTreeProperty;
  constref Binding: TBinding);
var
  ChildCells: LongWord;
  Cells: LongWord;
  Offset: LongWord;
  Parent: LongInt;
  ParentAddressCells: LongWord;
  ParentInterruptCells: LongWord;
  Entry: Integer;
begin
  if not ReadCellProperty(Search.Tree^, Node, '#interrupt-cells', ChildCells) then
    Exit;
  ChildCells := ChildCells + BusAddressCells(Search.Tree^, Node);
  Cells := PropertyCellCount(Prop);
  Offset := 0;
  Entry := 0;
  while (Offset + ChildCells + 1 <= Cells) and (Entry < MaximumEntries) do
  begin
    Parent := FindNodeByPhandle(Search.Tree^, PropertyCell(Prop, Offset + ChildCells));
    if Parent = NoNode then
      Exit;
    if not ReadCellProperty(Search.Tree^, Parent, '#address-cells', ParentAddressCells) then
      ParentAddressCells := 0;
    if not ReadCellProperty(Search.Tree^, Parent, '#interrupt-cells', ParentInterruptCells) then
      Exit;
    Report(Search, Parent, Binding, Prop.Name);
    Inc(Offset, ChildCells + 1 + ParentAddressCells + ParentInterruptCells);
    Inc(Entry);
  end;
end;

function BindingTakes(constref Binding: TBinding; Name: PChar): Boolean;
begin
  if Binding.Suffix then
    Result := EndsWith(Name, Binding.Name)
  else
    Result := DeviceTreeTextIsEqual(Name, Binding.Name);
end;

procedure ReadProperty(var Search: TSearch; Node: LongInt; constref Prop: TDeviceTreeProperty;
  constref Binding: TBinding);
begin
  case Binding.Form of
    FormCells, FormPhandles: ReadPhandleList(Search, Prop, Binding);
    FormGpio:
      if not ((not Binding.Suffix) and NodeHasProperty(Search.Tree^, Node, 'gpio-hog')) then
        ReadPhandleList(Search, Prop, Binding);
    FormInterrupts: ReadInterrupts(Search, Node, Prop, Binding);
    FormInterruptMap: ReadInterruptMap(Search, Node, Prop, Binding);
  end;
end;

const
  PinControlBinding: TBinding = (Name: 'pinctrl-'; Suffix: False; CellsName: nil; Form: FormPhandles;
    Kind: DeviceLinkPinControl; Optional: False);
  EndpointBinding: TBinding = (Name: 'remote-endpoint'; Suffix: False; CellsName: nil; Form: FormPhandles;
    Kind: DeviceLinkOrdering; Optional: False);

{ The binding that takes property Name, False if none does (Linux's
  order: the plain names, then pinctrl-N where it stands among them,
  then the regulator suffix, then the GPIO suffixes). }
function FindBinding(Name: PChar; out Binding: TBinding): Boolean;
var
  Index: Integer;
begin
  Result := True;
  if DeviceTreeTextIsEqual(Name, 'post-init-providers') then
    Exit(False);
  for Index := 0 to High(Bindings) do
  begin
    { pinctrl-N comes after wakeup-parent in Linux's list. }
    if DeviceTreeTextIsEqual(Bindings[Index].Name, 'pwms') and StartsWith(Name, 'pinctrl-') and
       (Name[8] >= '0') and (Name[8] <= '9') then
    begin
      Binding := PinControlBinding;
      Exit;
    end;
    if BindingTakes(Bindings[Index], Name) then
    begin
      Binding := Bindings[Index];
      Exit;
    end;
  end;
  { -gpios but never ",nr-gpios" (a count, not a list). }
  if EndsWith(Name, ',nr-gpios') then
    Exit(False);
  for Index := 0 to High(GpioSuffixBindings) do
    if BindingTakes(GpioSuffixBindings[Index], Name) then
    begin
      Binding := GpioSuffixBindings[Index];
      Exit;
    end;
  Result := False;
end;

{ The device whose port the endpoint is on: the endpoint's parent is a
  port; the port's parent the device, or "ports" below it
  (of_graph_get_port_parent). }
function PortParentOf(constref Tree: TDeviceTree; Endpoint: LongInt): LongInt;
var
  Name: PChar;
begin
  Result := ParentNode(Tree, Endpoint);
  if Result = NoNode then
    Exit;
  Result := ParentNode(Tree, Result);
  if Result = NoNode then
    Exit;
  Name := NodeName(Tree, Result);
  if DeviceTreeTextIsEqual(Name, 'ports') then
    Result := ParentNode(Tree, Result);
end;

{ remote-endpoint in the endpoints below Node (Node's ports). }
procedure ReadEndpoints(var Search: TSearch; Node: LongInt; Depth: Integer);
var
  Child: LongInt;
  Prop: TDeviceTreeProperty;
  Remote: LongInt;
begin
  if Depth > MaximumEndpointDepth then
    Exit;
  Child := FirstChildNode(Search.Tree^, Node);
  while Child <> NoNode do
  begin
    if FindProperty(Search.Tree^, Child, 'remote-endpoint', Prop) and (PropertyCellCount(Prop) >= 1) then
    begin
      Remote := FindNodeByPhandle(Search.Tree^, PropertyCell(Prop, 0));
      if Remote <> NoNode then
        Report(Search, PortParentOf(Search.Tree^, Remote), EndpointBinding, 'remote-endpoint');
    end;
    ReadEndpoints(Search, Child, Depth + 1);
    Child := NextSiblingNode(Search.Tree^, Child);
  end;
end;

procedure FindDeviceTreeSuppliers(constref Tree: TDeviceTree; Node: LongInt; Found: TSupplierFoundRoutine;
  Context: Pointer);
var
  Search: TSearch;
  Index: LongWord;
  Prop: TDeviceTreeProperty;
  Binding: TBinding;
begin
  if Node = NoNode then
    Exit;
  Search.Tree := @Tree;
  Search.Found := Found;
  Search.Context := Context;
  Index := 0;
  while GetPropertyAt(Tree, Node, Index, Prop) do
  begin
    if FindBinding(Prop.Name, Binding) then
      ReadProperty(Search, Node, Prop, Binding);
    Inc(Index);
  end;
  ReadEndpoints(Search, Node, 1);
end;

end.
