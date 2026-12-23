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
  The device tree half of make device-nodes-test: compatible matching
  (Io.DeviceTreeMatching, Linux's of_match_device) and the links
  fw_devlink would derive (Firmware.DeviceTreeSuppliers,
  Io.DeviceTreeLinks), on real device trees: QEMU virt's (dumped by
  QEMU) and the Raspberry Pi 5's (the firmware's bcm2712-rpi-5-b.dtb).

  A "device" here is what the kernel makes a node of: what
  Io.DeviceTreePopulation populates from the root, and the children of
  RP1's node and the firmware's (their drivers make those).
}
unit DeviceTreeNodeChecks;

{$mode objfpc}{$H+}
{$pointermath on}

interface

type
  TCheckRoutine = procedure(Condition: Boolean; const What: string);

procedure TestCompatibleMatching(Check: TCheckRoutine);
{ Path: QEMU virt's tree, '' to skip. }
procedure TestVirtLinks(Check: TCheckRoutine; const Path: string; Verbose: Boolean);
{ Path: the Pi 5's tree, '' to skip. }
procedure TestPi5Links(Check: TCheckRoutine; const Path: string; Verbose: Boolean);

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  DeviceTree.Blob,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceTreeLinks,
  Io.DeviceTreePopulation;

{ --- Matching ---------------------------------------------------------------- }

function ListOf(const Strings: array of PChar): TCompatibleList;
var
  Index: Integer;
begin
  Result := Default(TCompatibleList);
  for Index := 0 to High(Strings) do
    AddCompatibleString(Result, Strings[Index]);
end;

procedure TestCompatibleMatching(Check: TCheckRoutine);
var
  Table: array[0..3] of TDeviceMatch;
  Generic: array[0..1] of TDeviceMatch;
  Uart: TCompatibleList;
  Best: PDeviceMatch;
  Score: LongInt;
  GenericScore: LongInt;
  Text: TMatchText;
  Identifiers: array[0..DeviceMaximumIdentifiers - 1] of TMatchText;
  Marker: Integer;
begin
  { The Pi 5's debug UART: "arm,pl011-axi", "arm,pl011", "arm,primecell". }
  Uart := ListOf(['arm,pl011-axi', 'arm,pl011', 'arm,primecell']);
  FillCompatibleMatches(Table, ['arm,pl011', 'arm,pl011-axi', 'arm,sbsa-uart']);
  Table[1].Data := @Marker;
  Best := BestCompatibleMatch(@Table[0], Uart, Score);
  Check(Best = @Table[1], 'of_match_device: the entry of the first compatible string wins, not the first entry');
  Check((Best <> nil) and (Best^.Data = @Marker), 'and hands the driver its data');
  Check(Score = CompatibleFirstScore, Format('its score is the first string''s (%d)', [Score]));
  FillCompatibleMatches(Generic, ['arm,primecell']);
  Check(BestCompatibleMatch(@Generic[0], Uart, GenericScore) = @Generic[0], 'a table of the third string matches');
  Check(GenericScore = CompatibleFirstScore - 8, Format('with a score two strings lower (%d)', [GenericScore]));
  Check(BestCompatibleMatch(@Table[0], ListOf(['ARM,PL011']), Score) = @Table[0],
    'compatible strings compare without case (of_compat_cmp)');
  Check(BestCompatibleMatch(@Table[0], ListOf(['brcm,bcm2835-mbox']), Score) = nil, 'another device matches none');
  Check(BestCompatibleMatch(@Table[0], ListOf(['arm,pl011x']), Score) = nil, 'a longer string is another one');
  Check(MatchRank(Table[0]) = DeviceRankCompatible, 'a compatible rule''s rank');
  FormatMatchRule(Table[1], Text);
  Check(string(PChar(@Text[0])) = 'dt:arm,pl011-axi', 'its rule text: ' + string(PChar(@Text[0])));
  Check(FormatCompatibleIdentifiers(Uart, @Identifiers[0][0], DeviceMaximumIdentifiers) = 3,
    'a node''s identifiers are its compatible strings');
  Check(string(PChar(@Identifiers[2][0])) = 'dt:arm,primecell', 'in order: ' + string(PChar(@Identifiers[2][0])));
end;

{ --- Links -------------------------------------------------------------------- }

type
  TTreeFile = record
    Bytes: TBytes;
    Tree: TDeviceTree;
  end;

function OpenTree(const Path: string; out Loaded: TTreeFile): Boolean;
var
  Stream: TFileStream;
begin
  Result := False;
  if (Path = '') or not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Loaded.Bytes, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Loaded.Bytes[0], Stream.Size);
  finally
    Stream.Free;
  end;
  Result := (Length(Loaded.Bytes) > 0) and OpenDeviceTree(@Loaded.Bytes[0], Loaded.Tree);
end;

var
  CurrentTree: PDeviceTree;

{ A device: populated from the root, or a child of a node whose driver
  populates it: a PCI function's (RP1's, below a PCI host) or the
  firmware's. }
function IsDevice(Node: LongInt): Boolean;
var
  Parent: LongInt;
  PopulatedByDriver: Boolean;
begin
  if NodeIsPopulatedBelow(CurrentTree^, Node, RootNode(CurrentTree^), False) then
    Exit(True);
  Result := False;
  if Node = NoNode then
    Exit;
  Parent := ParentNode(CurrentTree^, Node);
  if (Parent = NoNode) or (ParentNode(CurrentTree^, Parent) = NoNode) then
    Exit;
  PopulatedByDriver := NodeHasDeviceType(CurrentTree^, ParentNode(CurrentTree^, Parent), 'pci') or
    (NodeIsCompatible(CurrentTree^, Parent, 'raspberrypi,bcm2835-firmware') and IsDevice(Parent));
  Result := PopulatedByDriver and NodeIsPopulatedBelow(CurrentTree^, Node, Parent, True);
end;

{ A device is its node's offset plus one. }
function DeviceOf(Context: Pointer; TreeNode: LongInt): Pointer;
begin
  if IsDevice(TreeNode) then
    Result := Pointer(PtrUInt(TreeNode + 1))
  else
    Result := nil;
end;

function DeviceIsBelow(Context: Pointer; Device, Ancestor: Pointer): Boolean;
var
  Node: LongInt;
begin
  Node := LongInt(PtrUInt(Device)) - 1;
  while Node <> NoNode do
  begin
    if Node = LongInt(PtrUInt(Ancestor)) - 1 then
      Exit(True);
    Node := ParentNode(CurrentTree^, Node);
  end;
  Result := False;
end;

function PathOf(Node: LongInt): string;
begin
  Result := '';
  while (Node <> NoNode) and (Node <> RootNode(CurrentTree^)) do
  begin
    Result := '/' + string(NodeName(CurrentTree^, Node)) + Result;
    Node := ParentNode(CurrentTree^, Node);
  end;
  if Result = '' then
    Result := '/';
end;

function KindName(Kind: LongWord): string;
begin
  case Kind of
    DeviceLinkInterrupt: Result := 'interrupt';
    DeviceLinkGpio: Result := 'gpio';
    DeviceLinkClock: Result := 'clock';
    DeviceLinkReset: Result := 'reset';
    DeviceLinkRegulator: Result := 'regulator';
    DeviceLinkPhy: Result := 'phy';
    DeviceLinkPwm: Result := 'pwm';
    DeviceLinkPinControl: Result := 'pinctrl';
    DeviceLinkPower: Result := 'power';
    DeviceLinkOrdering: Result := 'ordering';
    DeviceLinkDma: Result := 'dma';
    DeviceLinkIommu: Result := 'iommu';
    DeviceLinkMailbox: Result := 'mailbox';
  else
    Result := IntToStr(Kind);
  end;
end;

{ "kind>supplier-path[?][!]" for each link (? optional, ! unresolved),
  joined with spaces. }
function LinksOf(const Path: string): string;
var
  Source: TDeviceTreeLinkSource;
  Links: TDeviceTreeLinks;
  Node: LongInt;
  Index: Integer;
  Item: string;
begin
  Node := FindNodeByPath(CurrentTree^, PChar(Path));
  if Node = NoNode then
    Exit('(no node)');
  Source.Tree := CurrentTree;
  Source.DeviceOf := @DeviceOf;
  Source.IsBelow := @DeviceIsBelow;
  Source.Context := nil;
  DeriveDeviceTreeLinks(Source, Node, DeviceOf(nil, Node), Links);
  Result := '';
  for Index := 0 to Links.Count - 1 do
  begin
    if Links.Items[Index].Supplier <> nil then
      Item := KindName(Links.Items[Index].Kind) + '>' + PathOf(LongInt(PtrUInt(Links.Items[Index].Supplier)) - 1)
    else
      Item := KindName(Links.Items[Index].Kind) + '>' + PathOf(Links.Items[Index].TargetNode);
    if (Links.Items[Index].Flags and DeviceTreeLinkOptional) <> 0 then
      Item := Item + '?';
    if (Links.Items[Index].Flags and DeviceTreeLinkUnresolved) <> 0 then
      Item := Item + '!';
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Item;
  end;
end;

procedure ListAll;
var
  Node: LongInt;
  Depth: Integer;
begin
  Depth := 0;
  Node := RootNode(CurrentTree^);
  while Node <> NoNode do
  begin
    if IsDevice(Node) then
      WriteLn('  ', PathOf(Node), ': ', LinksOf(PathOf(Node)));
    Node := NextNode(CurrentTree^, Node, Depth);
  end;
end;

procedure CheckLinks(Check: TCheckRoutine; const Path, Expected: string);
var
  Actual: string;
begin
  Actual := LinksOf(Path);
  Check(Actual = Expected, Format('%s links "%s", expected "%s"', [Path, Actual, Expected]));
end;

procedure CheckHasLink(Check: TCheckRoutine; const Path, Link: string; Present: Boolean);
var
  Actual: string;
begin
  Actual := ' ' + LinksOf(Path) + ' ';
  if Present then
    Check(Pos(' ' + Link + ' ', Actual) > 0, Format('%s has the link %s (it has: %s)', [Path, Link, Trim(Actual)]))
  else
    Check(Pos(' ' + Link + ' ', Actual) = 0, Format('%s has no link %s (it has: %s)', [Path, Link, Trim(Actual)]));
end;

procedure TestVirtLinks(Check: TCheckRoutine; const Path: string; Verbose: Boolean);
var
  Loaded: TTreeFile;
begin
  if not OpenTree(Path, Loaded) then
  begin
    WriteLn('device manager test: no QEMU virt device tree (', Path, '): its link checks skipped');
    Exit;
  end;
  CurrentTree := @Loaded.Tree;
  if Verbose then
    ListAll;
  { The PL011: its two clocks (one fixed clock named twice) one link,
    in property order; its interrupt to the GIC. }
  CheckLinks(Check, '/pl011@9000000', 'clock>/apb-pclk interrupt>/intc@8000000');
  { The ECAM host: interrupt-map's parents are the GIC (one link for
    its four entries); msi-parent the GIC's ITS, below the GIC: the
    device that supplies it is the GIC. }
  CheckHasLink(Check, '/pcie@10000000', 'interrupt>/intc@8000000', True);
  { The GIC itself names nothing outside it (its ITS is its own). }
  CheckLinks(Check, '/intc@8000000', '');
  { A node of the GIC's own is no supplier of the GIC. }
  CheckHasLink(Check, '/intc@8000000', 'interrupt>/intc@8000000', False);
end;

procedure TestPi5Links(Check: TCheckRoutine; const Path: string; Verbose: Boolean);
var
  Loaded: TTreeFile;
begin
  if not OpenTree(Path, Loaded) then
  begin
    WriteLn('device manager test: no Raspberry Pi 5 device tree (', Path, '): its link checks skipped');
    Exit;
  end;
  CurrentTree := @Loaded.Tree;
  if Verbose then
    ListAll;
  { RP1's PCIe host: its resets (two controllers, three phandles), its
    interrupts and interrupt-map at the GIC (one link); it is its own
    MSI controller (msi-parent names itself): no link. }
  CheckLinks(Check, '/axi/pcie@1000120000', 'interrupt>/soc@107c000000/interrupt-controller@7fff9000 ' +
    'reset>/soc@107c000000/reset-controller@119500 reset>/soc@107c000000/reset-controller@1504318');
  { The debug UART: the GIC, its two clocks. }
  CheckLinks(Check, '/soc@107c000000/serial@7d001000', 'interrupt>/soc@107c000000/interrupt-controller@7fff9000 ' +
    'clock>/clocks/clk-uart clock>/clocks/clk-vpu');
  { The SD card slot: pin configurations below their controllers are
    links to the controllers; the card detect GPIO; the supplies. }
  CheckLinks(Check, '/soc@107c000000/mmc@fff000', 'interrupt>/soc@107c000000/interrupt-controller@7fff9000 ' +
    'clock>/clocks/clk-emmc2 pinctrl>/soc@107c000000/pinctrl@7d504100 pinctrl>/soc@107c000000/pinctrl@7d510700 ' +
    'regulator>/sd-io-1v8-reg regulator>/sd-vcc-reg gpio>/soc@107c000000/gpio@7d517c00');
  { An SPI controller's dmas: optional (Linux's fw_devlink waits for
    them only when strict). }
  CheckHasLink(Check, '/soc@107c000000/spi@7d004000', 'dma>/axi/dma@10600?', True);
  { The codec's IOMMU: optional too. }
  CheckHasLink(Check, '/axi/codec@800000', 'iommu>/axi/iommu@5100?', True);
  { Which nodes are devices (of_platform_populate): the Bluetooth chip
    below its UART is the UART driver's to make, its GPIO not the UART's
    link; RP1's peripherals and the firmware's clocks are (their
    drivers populate their nodes); a PCI host's subtree is not, and the
    fixed clocks below /clocks (a simple bus) are. }
  Check(not IsDevice(FindNodeByPath(CurrentTree^, '/soc@107c000000/serial@7d50c000/bluetooth')),
    'a UART''s Bluetooth chip is no device of the tree');
  CheckLinks(Check, '/soc@107c000000/serial@7d50c000', 'interrupt>/soc@107c000000/interrupt-controller@7fff9000 ' +
    'pinctrl>/soc@107c000000/pinctrl@7d504100');
  Check(IsDevice(FindNodeByPath(CurrentTree^, '/axi/pcie@1000120000/rp1/ethernet@100000')), 'RP1''s Ethernet is one');
  Check(not IsDevice(FindNodeByPath(CurrentTree^, '/axi/pcie@1000120000/rp1')), 'RP1''s own node is not (PCI''s)');
  Check(IsDevice(FindNodeByPath(CurrentTree^, '/soc@107c000000/firmware/clocks')), 'the firmware''s clocks are');
  Check(IsDevice(FindNodeByPath(CurrentTree^, '/clocks/clk-uart')), 'a fixed clock below /clocks is');
  { RP1's Ethernet: RP1's interrupt controller is its parent's: no
    link; its clock is RP1's clock generator. }
  CheckHasLink(Check, '/axi/pcie@1000120000/rp1/ethernet@100000', 'clock>/axi/pcie@1000120000/rp1/clocks@18000',
    True);
  CheckHasLink(Check, '/axi/pcie@1000120000/rp1/ethernet@100000', 'interrupt>/axi/pcie@1000120000/rp1', False);
  { The firmware's mailbox interface waits for the mailbox. }
  CheckHasLink(Check, '/soc@107c000000/firmware', 'mailbox>/soc@107c000000/mailbox@7c013880', True);
end;

end.
