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
  Host test of the device manager's decisions (make device-nodes-test;
  docs/architecture/driver-framework.md): matching a PCI function
  against drivers' tables and ranking the candidates
  (Io.DeviceMatching), which node starts next and what the others wait
  for, weak links, and the cycle check of dependency links
  (Io.DeviceStartPlanning); ACPI and I2C matching as Linux's
  __acpi_match_device and i2c_device_match, and its _DEP rules
  (Io.AcpiMatching), on devices of a Framework 16 like AMD laptop;
  compatible matching and the links of device tree nodes on QEMU virt's
  and the Raspberry Pi 5's trees (DeviceTreeNodeChecks); the resource
  ledger's table (LedgerTableChecks).

    DeviceNodesTest [VIRT.dtb [PI5.dtb]] [--verbose]

  A tree not given or not there is skipped (said so); --verbose lists
  every node's links.

  Prints every failed check and exits with 1 if there was one.
}
program DeviceNodesTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  Abi.SystemCalls,
  Runtime.Text,
  Io.DeviceMatching,
  Io.UsbMatching,
  Io.AcpiMatching,
  Io.DeviceStartPlanning,
  DeviceTreeNodeChecks,
  LedgerTableChecks,
  StopAndSleepChecks,
  StopPlanChecks,
  AssemblyChecks;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('DEVICE MANAGER TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [What, Actual, Expected]));
end;

procedure CheckText(const Actual, Expected, What: string);
begin
  Check(Actual = Expected, Format('%s: "%s", expected "%s"', [What, Actual, Expected]));
end;

function Identity(Vendor, Device, SubsystemVendor, Subsystem: Word; ClassCode: LongWord): TPciIdentity;
begin
  Result := Default(TPciIdentity);
  Result.VendorId := Vendor;
  Result.DeviceId := Device;
  Result.SubsystemVendorId := SubsystemVendor;
  Result.SubsystemId := Subsystem;
  Result.ClassCode := ClassCode;
end;

function RuleText(constref Match: TDeviceMatch): string;
var
  Text: TMatchText;
begin
  FormatMatchRule(Match, Text);
  Result := string(PChar(@Text[0]));
end;

{ --- Matching ---------------------------------------------------------------- }

procedure TestMatchApplies;
var
  Ahci: TDeviceMatch;
  E1000: TDeviceMatch;
  Range: TDeviceMatch;
  Amd: TDeviceMatch;
  Subsystem: TDeviceMatch;
  Sata: TPciIdentity;
begin
  Ahci := PciClassMatch(MatchAny, $010601, $FFFFFF, nil);
  Sata := Identity($8086, $2922, $1AF4, $1100, $010601);
  Check(PciMatchApplies(Ahci, Sata), 'the AHCI class rule takes an AHCI function');
  Check(not PciMatchApplies(Ahci, Identity($8086, $2922, 0, 0, $010602)),
    'the AHCI class rule leaves another programming interface');
  CheckNumber(MatchRank(Ahci), DeviceRankClass, 'a class rule''s rank');

  E1000 := PciDeviceMatch($8086, $100E, nil);
  Check(PciMatchApplies(E1000, Identity($8086, $100E, 0, 0, $020000)), 'a vendor and device rule takes its device');
  Check(not PciMatchApplies(E1000, Identity($8086, $100F, 0, 0, $020000)), 'and not the next device');
  Check(not PciMatchApplies(E1000, Identity($10EC, $100E, 0, 0, $020000)), 'nor another vendor''s');
  CheckNumber(MatchRank(E1000), DeviceRankVendorDevice, 'a vendor and device rule''s rank');

  Range := PciDeviceRangeMatch($8086, $1E00, $1E0F, nil);
  Check(PciMatchApplies(Range, Identity($8086, $1E07, 0, 0, 0)), 'a device range takes one inside');
  Check(PciMatchApplies(Range, Identity($8086, $1E0F, 0, 0, 0)), 'and its last');
  Check(not PciMatchApplies(Range, Identity($8086, $1E10, 0, 0, 0)), 'and not one after it');

  Amd := PciClassMatch($1002, $030000, $FF0000, nil);
  Check(PciMatchApplies(Amd, Identity($1002, $73DF, 0, 0, $030000)), 'a vendor and class rule takes a VGA GPU');
  Check(PciMatchApplies(Amd, Identity($1002, $73DF, 0, 0, $038000)), 'and a display controller of other kind');
  Check(not PciMatchApplies(Amd, Identity($1002, $AB28, 0, 0, $040300)), 'and not the GPU''s audio function');

  Subsystem := PciDeviceMatch($8086, $2922, nil);
  Subsystem.SubsystemVendorId := $1AF4;
  Subsystem.SubsystemId := $1100;
  Check(PciMatchApplies(Subsystem, Sata), 'a subsystem rule takes its board');
  Check(not PciMatchApplies(Subsystem, Identity($8086, $2922, $17AA, $1100, $010601)), 'and not another board');
  CheckNumber(MatchRank(Subsystem), DeviceRankSubsystem, 'a subsystem rule''s rank');
end;

procedure TestBestMatchOfTable;
var
  Table: array[0..3] of TDeviceMatch;
  Best: PDeviceMatch;
  Marker: Integer;
begin
  Table[0] := PciClassMatch(MatchAny, $020000, $FF0000, nil);
  Table[1] := PciDeviceMatch($8086, $10D3, @Marker);
  Table[2] := PciDeviceMatch($8086, $100E, nil);
  Table[3] := EndOfMatches;
  Best := BestPciMatch(@Table[0], Identity($8086, $10D3, 0, 0, $020000));
  Check(Best = @Table[1], 'the vendor and device entry wins over the class entry of the same table');
  Check((Best <> nil) and (Best^.Data = @Marker), 'and hands the driver its data');
  Best := BestPciMatch(@Table[0], Identity($10EC, $8168, 0, 0, $020000));
  Check(Best = @Table[0], 'a device no entry names takes the class entry');
  Check(BestPciMatch(@Table[0], Identity($10EC, $8168, 0, 0, $010601)) = nil, 'a disk matches none');
  CheckNumber(CountMatches(@Table[0]), 3, 'the entries counted');
end;

procedure TestRuleTexts;
var
  Identifiers: array[0..3] of TMatchText;
  Count: Integer;
begin
  CheckText(RuleText(PciDeviceRangeMatch($8086, $1E00, $1E0F, nil)), 'pci:v8086d1E00-1E0F', 'a range rule');
  CheckText(RuleText(PciClassMatch($1002, $030000, $FF0000, nil)), 'pci:v1002c03', 'a vendor and class rule');
  CheckText(RuleText(PciClassMatch(MatchAny, $010601, $FFFFFF, nil)), 'pci:c010601', 'a class rule');
  Count := FormatPciIdentifiers(Identity($8086, $2922, $1AF4, $1100, $010601), @Identifiers[0], 4);
  CheckNumber(Count, 4, 'the identifiers of a function with a subsystem');
  CheckText(string(PChar(@Identifiers[0][0])), 'pci:v8086d2922sv1AF4sd1100', 'its most specific identifier');
  CheckText(string(PChar(@Identifiers[1][0])), 'pci:v8086d2922', 'its vendor and device');
  CheckText(string(PChar(@Identifiers[2][0])), 'pci:c010601', 'its class');
  CheckText(string(PChar(@Identifiers[3][0])), 'pci:c0106', 'its class and subclass');
  Count := FormatPciIdentifiers(Identity($8086, $29C0, 0, 0, $060000), @Identifiers[0], 4);
  CheckNumber(Count, 3, 'a subsystem of 0 names nothing');
  CheckText(string(PChar(@Identifiers[0][0])), 'pci:v8086d29C0', 'and is left out');
  CheckNumber(FormatPciIdentifiers(Identity($8086, $29C0, $FFFF, $FFFF, $060000), @Identifiers[0], 4), 3,
    'nor does one of all ones');
end;

{ --- USB rules (usb_device_id) ------------------------------------------------ }

function UsbDevice(Vendor, Product, Release: Word; DeviceClass, Subclass, Protocol: Byte): TUsbIdentity;
begin
  Result := Default(TUsbIdentity);
  Result.VendorId := Vendor;
  Result.ProductId := Product;
  Result.BcdDevice := Release;
  Result.DeviceClass := DeviceClass;
  Result.DeviceSubclass := Subclass;
  Result.DeviceProtocol := Protocol;
end;

function UsbInterface(constref Device: TUsbIdentity; InterfaceClass, Subclass, Protocol, Number: Byte): TUsbIdentity;
begin
  Result := Device;
  Result.IsInterface := True;
  Result.InterfaceClass := InterfaceClass;
  Result.InterfaceSubclass := Subclass;
  Result.InterfaceProtocol := Protocol;
  Result.InterfaceNumber := Number;
end;

procedure TestUsbMatchApplies;
var
  Keyboard: TUsbIdentity;
  KeyboardInterface: TUsbIdentity;
  Hub: TUsbIdentity;
  HubInterface: TUsbIdentity;
  Pad: TUsbIdentity;
  PadInterface: TUsbIdentity;
  Hid: TDeviceMatch;
  Release: TDeviceMatch;
begin
  Keyboard := UsbDevice($0627, $0001, $0000, 0, 0, 0);
  KeyboardInterface := UsbInterface(Keyboard, $03, $01, $01, 0);
  Hid := UsbInterfaceClassMatch($03, MatchAny, MatchAny, nil);
  Check(UsbMatchApplies(Hid, KeyboardInterface), 'an interface class rule takes a HID interface');
  Check(not UsbMatchApplies(Hid, Keyboard), 'but not the device''s node: interface rules are for interfaces');
  Check(not UsbMatchApplies(UsbInterfaceClassMatch($03, $01, $02, nil), KeyboardInterface),
    'a boot mouse rule leaves a boot keyboard');
  CheckNumber(MatchRank(Hid), DeviceRankClass, 'an interface class rule''s rank');

  Hub := UsbDevice($0409, $55AA, $0101, $09, $00, $03);
  HubInterface := UsbInterface(Hub, $09, $00, $00, 0);
  Check(UsbMatchApplies(UsbDeviceClassMatch($09, MatchAny, MatchAny, nil), Hub),
    'a device class rule takes the device''s node');
  Check(UsbMatchApplies(UsbDeviceClassMatch($09, MatchAny, MatchAny, nil), HubInterface),
    'and its interfaces (the device''s fields are theirs too)');
  Check(not UsbMatchApplies(UsbDeviceClassMatch($09, $00, $02, nil), Hub), 'a protocol named must be equal');

  { Linux's rule for vendor specific devices (usb_match_one_id_intf). }
  Pad := UsbDevice($045E, $028E, $0114, $FF, $FF, $FF);
  PadInterface := UsbInterface(Pad, $FF, $5D, $01, 0);
  Check(not UsbMatchApplies(UsbInterfaceClassMatch($FF, $5D, $01, nil), PadInterface),
    'an interface rule without a vendor never takes a vendor specific device''s interface');
  Check(UsbMatchApplies(UsbVendorInterfaceMatch($045E, $FF, $5D, $01, nil), PadInterface),
    'one naming the vendor does');
  Check(not UsbMatchApplies(UsbVendorInterfaceMatch($046D, $FF, $5D, $01, nil), PadInterface),
    'another vendor''s does not');
  Check(UsbMatchApplies(UsbDeviceClassMatch($FF, MatchAny, MatchAny, nil), PadInterface),
    'a device class rule is not bound by it');
  Check(UsbMatchApplies(UsbInterfaceClassMatch($FF, $5D, $01, nil),
    UsbInterface(UsbDevice($1234, $0001, 0, 0, 0, 0), $FF, $5D, $01, 0)),
    'nor is an interface rule for a device whose class is per interface');

  Release := UsbDeviceVersionMatch($0627, $0001, $0100, $0200, nil);
  Check(not UsbMatchApplies(Release, UsbDevice($0627, $0001, $0099, 0, 0, 0)), 'a release below the range');
  Check(UsbMatchApplies(Release, UsbDevice($0627, $0001, $0100, 0, 0, 0)), 'the range''s first');
  Check(UsbMatchApplies(Release, UsbDevice($0627, $0001, $0200, 0, 0, 0)), 'and its last (inclusive)');
  Check(not UsbMatchApplies(Release, UsbDevice($0627, $0001, $0201, 0, 0, 0)), 'and one above it');
  CheckNumber(MatchRank(Release), DeviceRankVendorDevice, 'a vendor and product rule''s rank');

  Check(UsbMatchApplies(UsbDeviceInterfaceNumberMatch($8087, $0026, 1, nil),
    UsbInterface(UsbDevice($8087, $0026, 2, $E0, 1, 1), $E0, $01, $01, 1)), 'an interface number rule');
  Check(not UsbMatchApplies(UsbDeviceInterfaceNumberMatch($8087, $0026, 1, nil),
    UsbInterface(UsbDevice($8087, $0026, 2, $E0, 1, 1), $E0, $01, $01, 0)), 'and another number');
  Check(not UsbMatchApplies(PciDeviceMatch($0627, $0001, nil), Keyboard), 'a PCI rule takes no USB device');
end;

procedure TestUsbTableOrder;
var
  Table: array[0..2] of TDeviceMatch;
  First: PDeviceMatch;
  Marker: Integer;
  Pad: TUsbIdentity;
begin
  { usb_match_id: the first entry that applies, in table order, even
    when a later one is more specific. }
  Table[0] := UsbInterfaceClassMatch($03, MatchAny, MatchAny, nil);
  Table[1] := UsbDeviceMatch($054C, $0CE6, @Marker);
  Table[2] := EndOfMatches;
  Pad := UsbInterface(UsbDevice($054C, $0CE6, $0100, 0, 0, 0), $03, $00, $00, 3);
  First := FirstUsbMatch(@Table[0], Pad);
  Check(First = @Table[0], 'the first entry that applies is the rule');
  CheckNumber(MatchRank(First^), DeviceRankClass, 'with its own rank');
  Table[0] := UsbDeviceMatch($054C, $0CE6, @Marker);
  Table[1] := UsbInterfaceClassMatch($03, MatchAny, MatchAny, nil);
  First := FirstUsbMatch(@Table[0], Pad);
  Check((First = @Table[0]) and (First^.Data = @Marker), 'a special case put first wins with its data');
  Check(FirstUsbMatch(@Table[0], UsbInterface(UsbDevice(1, 2, 0, 0, 0, 0), $08, $06, $50, 0)) = nil,
    'a disk matches none');
end;

procedure TestUsbRuleTexts;
var
  Identifiers: array[0..7] of TMatchText;
  Count: Integer;
begin
  CheckText(RuleText(UsbVendorInterfaceMatch($045E, $FF, $5D, $01, nil)), 'usb:v045EicFFisc5Dip01',
    'a vendor and interface rule');
  CheckText(RuleText(UsbDeviceClassMatch($09, MatchAny, MatchAny, nil)), 'usb:dc09', 'a device class rule');
  CheckText(RuleText(UsbInterfaceClassMatch($08, $06, $50, nil)), 'usb:ic08isc06ip50', 'an interface class rule');
  CheckText(RuleText(UsbDeviceVersionMatch($0627, $0001, $0100, $0200, nil)), 'usb:v0627p0001d0100-0200',
    'a release range');
  CheckText(RuleText(UsbDeviceInterfaceNumberMatch($8087, $0026, 1, nil)), 'usb:v8087p0026in01',
    'an interface number');
  Count := FormatUsbIdentifiers(UsbInterface(UsbDevice($0627, $0001, $0000, 0, 0, 0), $03, $01, $01, 0),
    @Identifiers[0], 8);
  CheckNumber(Count, 7, 'an interface''s identifiers');
  CheckText(string(PChar(@Identifiers[0][0])), 'usb:v0627p0001d0000', 'its release');
  CheckText(string(PChar(@Identifiers[1][0])), 'usb:v0627p0001', 'its vendor and product');
  CheckText(string(PChar(@Identifiers[2][0])), 'usb:ic03isc01ip01', 'its interface class triple');
  CheckText(string(PChar(@Identifiers[4][0])), 'usb:ic03', 'its interface class');
  CheckText(string(PChar(@Identifiers[5][0])), 'usb:dc00dsc00dp00', 'its device''s class triple');
  Count := FormatUsbIdentifiers(UsbDevice($0409, $55AA, $0101, $09, $00, $03), @Identifiers[0], 8);
  CheckNumber(Count, 4, 'a device''s identifiers');
  CheckText(string(PChar(@Identifiers[2][0])), 'usb:dc09dsc00dp03', 'its class triple');
end;

{ --- Ranking ------------------------------------------------------------------ }

function Candidate(Driver: Integer; Rank: LongWord; Order: Integer): TMatchCandidate;
begin
  Result := Default(TMatchCandidate);
  Result.DriverIndex := Driver;
  Result.Rank := Rank;
  Result.Order := Order;
end;

procedure TestRanking;
var
  List: array[0..4] of TMatchCandidate;
begin
  { The design's order: user choice > subsystem > vendor/device >
    compatible > class > generic fallback; disabled never wins. }
  List[0] := Candidate(0, DeviceRankGenericFallback, 0);
  List[1] := Candidate(1, DeviceRankClass, 1);
  List[2] := Candidate(2, DeviceRankVendorDevice, 2);
  List[3] := Candidate(3, DeviceRankSubsystem, 3);
  List[4] := Candidate(4, DeviceRankCompatible, 4);
  OrderCandidates(List, 5);
  CheckNumber(List[0].DriverIndex, 3, 'subsystem ranks first');
  CheckNumber(List[1].DriverIndex, 2, 'then vendor and device');
  CheckNumber(List[2].DriverIndex, 4, 'then compatible');
  CheckNumber(List[3].DriverIndex, 1, 'then class');
  CheckNumber(List[4].DriverIndex, 0, 'then the generic fallback');

  List[0] := Candidate(0, DeviceRankSubsystem, 0);
  List[1] := Candidate(1, DeviceRankGenericFallback, 1);
  List[1].UserChoice := True;
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'the user''s choice beats a subsystem match');

  List[0] := Candidate(0, DeviceRankSubsystem, 0);
  List[0].UserChoice := True;
  List[0].Disabled := True;
  List[1] := Candidate(1, DeviceRankClass, 1);
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'a disabled driver loses, even the user''s choice');
  CheckNumber(NextCandidateToTry(List, 2), 0, 'the enabled one is tried');

  List[0] := Candidate(0, DeviceRankClass, 0);
  List[0].Disabled := True;
  CheckNumber(NextCandidateToTry(List, 1), -1, 'a device whose only driver is disabled has none to try');

  List[0] := Candidate(0, DeviceRankClass, 5);
  List[1] := Candidate(1, DeviceRankClass, 2);
  List[2] := Candidate(2, DeviceRankClass, 9);
  List[2].ProbeScore := 10;
  OrderCandidates(List, 3);
  CheckNumber(List[0].DriverIndex, 2, 'among equal ranks the higher probe score wins');
  CheckNumber(List[1].DriverIndex, 1, 'then the earlier registered driver');

  { USB HID: the game pad driver (registered first) and the HID driver
    both match a HID interface by its class; the game pad driver is
    tried first, and its decline (no game controller in the report
    descriptor) leaves the HID driver. The generic device driver only
    loses. }
  List[0] := Candidate(0, DeviceRankClass, 7);
  List[1] := Candidate(1, DeviceRankClass, 6);
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'the earlier registered of two class matches is tried first');
  List[0].Outcome := DeviceCandidateDeclined;
  CheckNumber(NextCandidateToTry(List, 2), 1, 'its decline passes the interface on');

  List[0] := Candidate(0, DeviceRankVendorDevice, 0);
  List[0].Outcome := DeviceCandidateDeclined;
  List[1] := Candidate(1, DeviceRankClass, 1);
  List[1].Outcome := DeviceCandidateFailed;
  List[2] := Candidate(2, DeviceRankGenericFallback, 2);
  CheckNumber(NextCandidateToTry(List, 3), 2, 'declined and failed candidates are passed over');
end;

{ The design's "a match with more conditions outranks one with fewer at
  the same rank". }
function RuleCandidate(Driver: Integer; constref Match: TDeviceMatch; Order: Integer): TMatchCandidate;
begin
  Result := Candidate(Driver, MatchRank(Match), Order);
  Result.Conditions := MatchConditionCount(Match);
end;

procedure TestConditionRanking;
var
  List: array[0..3] of TMatchCandidate;
  Match: TDeviceMatch;
begin
  CheckNumber(MatchConditionCount(UsbInterfaceClassMatch(3, MatchAny, MatchAny, nil)), 1,
    'an interface class rule has one condition');
  CheckNumber(MatchConditionCount(UsbInterfaceClassMatch(3, 1, 1, nil)), 3, 'a class triple three');
  CheckNumber(MatchConditionCount(UsbVendorInterfaceMatch($32AC, 3, MatchAny, MatchAny, nil)), 2,
    'a vendor''s interface class two');
  CheckNumber(MatchConditionCount(UsbDeviceInterfaceMatch($0627, 1, 3, 1, 1, nil)), 5,
    'vendor, product and class triple five');
  CheckNumber(MatchConditionCount(UsbDeviceVersionMatch($0627, 1, $100, $200, nil)), 3,
    'a release range counts once');
  CheckNumber(MatchConditionCount(PciClassMatch(MatchAny, $010601, $FFFFFF, nil)), 3,
    'a PCI class with subclass and interface: three');
  CheckNumber(MatchConditionCount(PciClassMatch($8086, $010600, $FFFF00, nil)), 3, 'a vendor''s class and subclass');
  Match := UsbDeviceInterfaceMatch($0627, 1, 3, 1, 1, nil);
  Match.ExtraConditions := 1;
  CheckNumber(MatchConditionCount(Match), 6, 'a property condition counts');

  { Same rank (class): the vendor's interface class wins over the class
    alone, though registered later. }
  List[0] := RuleCandidate(0, UsbInterfaceClassMatch(3, MatchAny, MatchAny, nil), 0);
  List[1] := RuleCandidate(1, UsbVendorInterfaceMatch($32AC, 3, MatchAny, MatchAny, nil), 1);
  CheckNumber(LongInt(List[0].Rank), LongInt(List[1].Rank), 'both rules are class rank');
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'more conditions outrank fewer at the same rank');

  { Same rank (vendor and product): the class triple beside them wins,
    and a property condition beside the same rule wins again. }
  List[0] := RuleCandidate(0, UsbDeviceMatch($0627, 1, nil), 0);
  List[1] := RuleCandidate(1, UsbDeviceInterfaceMatch($0627, 1, 3, 1, 1, nil), 1);
  Match := UsbDeviceInterfaceMatch($0627, 1, 3, 1, 1, nil);
  Match.ExtraConditions := 1;
  List[2] := RuleCandidate(2, Match, 2);
  OrderCandidates(List, 3);
  CheckNumber(List[0].DriverIndex, 2, 'the rule with a property condition first');
  CheckNumber(List[1].DriverIndex, 1, 'then the one with the class triple');
  CheckNumber(List[2].DriverIndex, 0, 'then vendor and product alone');

  { The rank still comes first: a class rule with many conditions loses
    to vendor and product. }
  List[0] := RuleCandidate(0, UsbVendorInterfaceMatch($045E, $FF, $5D, 1, nil), 0);
  List[1] := RuleCandidate(1, UsbDeviceMatch($045E, $028E, nil), 1);
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'a higher rank beats more conditions');

  { Equal conditions: the registration order as before. }
  List[0] := RuleCandidate(0, UsbInterfaceClassMatch(3, MatchAny, MatchAny, nil), 4);
  List[1] := RuleCandidate(1, UsbInterfaceClassMatch(3, MatchAny, MatchAny, nil), 3);
  OrderCandidates(List, 2);
  CheckNumber(List[0].DriverIndex, 1, 'equal conditions: the earlier registered');
end;

{ --- Start order and waiting ---------------------------------------------- }

var
  Items: array[0..7] of TStartItem;
  Suppliers: array[0..15] of TStartSupplier;
  SupplierCount: Integer;

procedure ClearPlan;
begin
  FillChar(Items, SizeOf(Items), 0);
  FillChar(Suppliers, SizeOf(Suppliers), 0);
  SupplierCount := 0;
end;

procedure SetItem(Index: Integer; DriverOrder: LongInt; NodeOrder: QWord; ServiceReady: Boolean);
begin
  Items[Index].DriverOrder := DriverOrder;
  Items[Index].NodeOrder := NodeOrder;
  Items[Index].ServiceReady := ServiceReady;
  Items[Index].FirstSupplier := SupplierCount;
  Items[Index].SupplierCount := 0;
end;

procedure AddSupplier(Index: Integer; State: TSupplierState; Optional: Boolean);
begin
  Suppliers[SupplierCount].State := State;
  Suppliers[SupplierCount].Optional := Optional;
  Inc(SupplierCount);
  Inc(Items[Index].SupplierCount);
end;

procedure TestStartOrder;
var
  Blocking: LongInt;
begin
  { AHCI registered before NVMe: its disk is disk0 though the NVMe
    function was found first. }
  ClearPlan;
  SetItem(0, 5, 3, True);
  SetItem(1, 3, 9, True);
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 1, 'the earlier registered driver starts first');
  Items[1].Done := True;
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 0, 'then the other');
  Items[0].Done := True;
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), -1, 'then none');

  ClearPlan;
  SetItem(0, 4, 12, True);
  SetItem(1, 4, 7, True);
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 1, 'one driver''s nodes start in the order found');

  { A display driver's node waits for the display framework. }
  ClearPlan;
  SetItem(0, 1, 1, False);
  SetItem(1, 9, 2, True);
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 1, 'a node whose service is not running is passed over');
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitKernelService, 'and waits for the service');
  CheckNumber(Blocking, -1, 'with no supplier to blame');
end;

procedure TestSuppliers;
var
  Blocking: LongInt;
begin
  { A function behind a bridge: it waits for the bridge. }
  ClearPlan;
  SetItem(0, 1, 5, True);
  AddSupplier(0, SupplierPending, False);
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitSupplierPending, 'a node waits for its parent');
  CheckNumber(Blocking, 0, 'and names it');
  CheckNumber(PickNextStart(@Items[0], 1, @Suppliers[0]), -1, 'and does not start');
  Suppliers[0].State := SupplierStarted;
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitNone, 'once the parent started it may');
  CheckNumber(PickNextStart(@Items[0], 1, @Suppliers[0]), 0, 'and starts');

  { The second supplier blocks, why it does. }
  ClearPlan;
  SetItem(0, 1, 5, True);
  AddSupplier(0, SupplierStarted, False);
  AddSupplier(0, SupplierFailed, False);
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitSupplierFailed, 'a failed supplier is said');
  CheckNumber(Blocking, 1, 'the one that failed');
  Suppliers[1].State := SupplierNoDriver;
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitSupplierNoDriver, 'a supplier without a driver');
  Suppliers[1].State := SupplierDisabled;
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitSupplierDisabled, 'a disabled supplier');
  Suppliers[1].State := SupplierRemoved;
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitSupplierRemoved, 'a removed supplier');

  { An optional supplier is not waited for. }
  ClearPlan;
  SetItem(0, 1, 5, True);
  AddSupplier(0, SupplierPending, True);
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitNone, 'an optional supplier is not waited for');

  { A chain: root port, then switch, then the disk behind it, whatever
    the drivers' order (the disk's driver registered first). }
  ClearPlan;
  SetItem(0, 0, 2, True);
  SetItem(1, 0, 3, True);
  AddSupplier(1, SupplierPending, False);
  SetItem(2, -1, 4, True);
  AddSupplier(2, SupplierPending, False);
  CheckNumber(PickNextStart(@Items[0], 3, @Suppliers[0]), 0, 'the root port first');
  Items[0].Done := True;
  Suppliers[0].State := SupplierStarted;
  CheckNumber(PickNextStart(@Items[0], 3, @Suppliers[0]), 1, 'then the switch below it');
  Items[1].Done := True;
  Suppliers[1].State := SupplierStarted;
  CheckNumber(PickNextStart(@Items[0], 3, @Suppliers[0]), 2, 'then the disk');
end;

{ --- Cycles ----------------------------------------------------------------- }

type
  TNodeLinks = record
    Count: Integer;
    Suppliers: array[0..3] of Integer;
  end;

var
  Graph: array[0..99] of TNodeLinks;

function GraphCount(Context: Pointer; Node: Pointer): LongInt;
begin
  Result := Graph[PtrUInt(Node) - 1].Count;
end;

function GraphAt(Context: Pointer; Node: Pointer; Index: LongInt): Pointer;
begin
  Result := Pointer(PtrUInt(Graph[PtrUInt(Node) - 1].Suppliers[Index] + 1));
end;

procedure Link(Consumer, Supplier: Integer);
begin
  Graph[Consumer].Suppliers[Graph[Consumer].Count] := Supplier;
  Inc(Graph[Consumer].Count);
end;

function NodeOf(Index: Integer): Pointer;
begin
  Result := Pointer(PtrUInt(Index + 1));
end;

procedure TestCycles;
var
  Links: TLinkGraph;
  Index: Integer;
begin
  FillChar(Graph, SizeOf(Graph), 0);
  Links.Context := nil;
  Links.SupplierCount := @GraphCount;
  Links.SupplierAt := @GraphAt;
  { 0 needs 1, 1 needs 2. }
  Link(0, 1);
  Link(1, 2);
  Check(LinkWouldCloseCycle(Links, NodeOf(2), NodeOf(0)), '2 needing 0 closes the cycle 0-1-2');
  Check(not LinkWouldCloseCycle(Links, NodeOf(0), NodeOf(2)), '0 needing 2 as well does not');
  Check(LinkWouldCloseCycle(Links, NodeOf(3), NodeOf(3)), 'a node needing itself is a cycle');
  Check(not LinkWouldCloseCycle(Links, NodeOf(3), NodeOf(1)), 'a new node needing one of them is no cycle');
  { Two ACPI devices naming each other in _DEP. }
  Link(4, 5);
  Check(LinkWouldCloseCycle(Links, NodeOf(5), NodeOf(4)), 'two devices naming each other');
  { A chain deeper than any real one counts as a cycle. }
  for Index := 10 to 10 + MaximumLinkDepth + 4 do
    Link(Index, Index + 1);
  Check(LinkWouldCloseCycle(Links, NodeOf(9), NodeOf(10)), 'a chain deeper than the limit counts as a cycle');
  Check(not LinkWouldCloseCycle(Links, NodeOf(9), NodeOf(10 + MaximumLinkDepth)),
    'a short one does not');
end;


{ --- ACPI and I2C ------------------------------------------------------------ }

function AcpiDevice(const Ids: array of AnsiString): TAcpiIdentity;
var
  Index: Integer;
begin
  ClearAcpiIdentity(Result);
  Result.Present := True;
  for Index := 0 to High(Ids) do
    AddAcpiIdentityId(Result, PChar(Ids[Index]));
end;

function MatchOf(Table: PDeviceMatch; Bus: LongWord; constref Device: TAcpiIdentity; out Rank: LongWord): Integer;
var
  Found: PDeviceMatch;
begin
  Found := FirstAcpiMatch(Table, Bus, Device, Rank);
  if Found = nil then
    Result := -1
  else
    Result := Found - Table;
end;

procedure TestAcpiIdOrder;
var
  Table: array[0..3] of TDeviceMatch;
  Device: TAcpiIdentity;
  Rank: LongWord;
begin
  { A table that lists the _CID before the _HID: the _HID still wins
    (the device's ids are the outer loop). }
  Table[0] := AcpiIdMatch(DeviceBusAcpi, 'PNP0C0A', nil);
  Table[1] := AcpiIdMatch(DeviceBusAcpi, 'MSHW0146', nil);
  Table[2] := EndOfMatches;
  Device := AcpiDevice(['MSHW0146', 'PNP0C0A']);
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 1, 'the _HID''s entry, though the _CID''s is first');
  CheckNumber(Rank, DeviceRankVendorDevice, 'a _HID match names the device');
  Device := AcpiDevice(['ACME0001', 'PNP0C0A']);
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 0, 'a device whose _CID the table lists');
  CheckNumber(Rank, DeviceRankCompatible, 'is a compatible match');
  Device := AcpiDevice(['pnp0c0a']);
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'ids are compared case and all (strcmp)');
  Device := AcpiDevice(['PNP0C0A']);
  Device.Present := False;
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'a device _STA says is absent matches nothing');
  Device := AcpiDevice(['PNP0C0A']);
  CheckNumber(MatchOf(@Table[0], DeviceBusI2c, Device, Rank), -1, 'an ACPI table does not take an I2C node''s ids');

  { _CLS: the class id comes after the _CIDs. }
  Table[0] := AcpiClassMatch(DeviceBusAcpi, $010601, $FFFFFF, nil);
  Table[1] := AcpiIdMatch(DeviceBusAcpi, 'AMDI0600', nil);
  Table[2] := EndOfMatches;
  Device := AcpiDevice(['AMDI0600']);
  Device.ClassCode := $010601;
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 1, 'an id match is found before the class');
  Device := AcpiDevice(['ACME0601']);
  Device.ClassCode := $010601;
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 0, 'the class entry takes an AHCI _CLS');
  CheckNumber(Rank, DeviceRankClass, 'at class rank');
  Device.ClassCode := $010802;
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'and not another class');
end;

procedure TestPrp0001Compatible;
var
  Table: array[0..3] of TDeviceMatch;
  Device: TAcpiIdentity;
  Rank: LongWord;
begin
  Table[0] := AcpiIdMatch(DeviceBusAcpi, 'ACME0002', nil);
  Table[1] := AcpiCompatibleMatch(DeviceBusAcpi, 'snps,dw-apb-uart', nil);
  Table[2] := EndOfMatches;
  Device := AcpiDevice(['PRP0001']);
  AddAcpiCompatible(Device, 'vendor,other');
  AddAcpiCompatible(Device, 'SNPS,DW-APB-UART');
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 1,
    'PRP0001: a later compatible string, case ignored');
  CheckNumber(Rank, DeviceRankCompatible, 'at compatible rank');
  { PRP0001 as _HID ends the search: a _CID after it is not tried. }
  Device := AcpiDevice(['PRP0001', 'ACME0002']);
  AddAcpiCompatible(Device, 'vendor,other');
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'nothing after PRP0001 is tried');
  { A _HID before PRP0001 (its _CID) is tried first. }
  Device := AcpiDevice(['ACME0002', 'PRP0001']);
  AddAcpiCompatible(Device, 'snps,dw-apb-uart');
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), 0, 'a _HID before PRP0001 wins');
  { Compatible strings mean nothing without PRP0001. }
  Device := AcpiDevice(['ACME0003']);
  AddAcpiCompatible(Device, 'snps,dw-apb-uart');
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'compatible strings need PRP0001');
end;

procedure TestI2cMatching;
var
  Table: array[0..4] of TDeviceMatch;
  Device: TAcpiIdentity;
  Rank: LongWord;
  Name: TAcpiCompatible;
begin
  { i2c-hid's table (ACPI ids) and an I2C driver's i2c_device_id. }
  Table[0] := AcpiIdMatch(DeviceBusI2c, 'ACPI0C50', nil);
  Table[1] := AcpiIdMatch(DeviceBusI2c, 'PNP0C50', nil);
  Table[2] := I2cNameMatch('bma250', nil);
  Table[3] := EndOfMatches;
  { The Framework 16's touchpad: a vendor _HID with PNP0C50 as _CID. }
  Device := AcpiDevice(['PIXA3854', 'PNP0C50']);
  CopyText(@Device.I2cName[0], 'PIXA3854:00', SizeOf(Device.I2cName));
  CheckNumber(MatchOf(@Table[0], DeviceBusI2c, Device, Rank), 1, 'a touchpad by its PNP0C50 _CID');
  CheckNumber(Rank, DeviceRankCompatible, 'a compatible match');
  CheckNumber(MatchOf(@Table[0], DeviceBusAcpi, Device, Rank), -1, 'an I2C table does not bind ACPI nodes');
  { A PRP0001 device's client name is its compatible string's part
    after the comma, and the i2c_device_id table matches it. }
  Device := AcpiDevice(['PRP0001']);
  AddAcpiCompatible(Device, 'bosch,bma250');
  I2cNameOfCompatible(@Device.Compatibles[0][0], Name);
  CheckText(string(PChar(@Name[0])), 'bma250', 'the client name of bosch,bma250');
  Device.I2cName := Name;
  CheckNumber(MatchOf(@Table[0], DeviceBusI2c, Device, Rank), 2, 'the I2C name entry takes it');
  CheckNumber(Rank, DeviceRankVendorDevice, 'by name');
  I2cNameOfCompatible('nocomma', Name);
  CheckText(string(PChar(@Name[0])), 'nocomma', 'a compatible string without a vendor is the name');
  { The client name of any other device is the ACPI device's name:
    i2c_device_id tables do not match it. }
  Device := AcpiDevice(['ACME0250']);
  CopyText(@Device.I2cName[0], 'ACME0250:00', SizeOf(Device.I2cName));
  CheckNumber(MatchOf(@Table[0], DeviceBusI2c, Device, Rank), -1, 'a device of another _HID matches nothing');
end;

procedure TestAcpiTexts;
var
  Identifiers: array[0..5] of TMatchText;
  Device: TAcpiIdentity;
  Count: Integer;
begin
  CheckText(RuleText(AcpiIdMatch(DeviceBusAcpi, 'PNP0C0A', nil)), 'acpi:PNP0C0A', 'an ACPI id rule');
  CheckText(RuleText(AcpiClassMatch(DeviceBusAcpi, $010601, $FFFFFF, nil)), 'acpi:c010601', 'an ACPI class rule');
  CheckText(RuleText(AcpiCompatibleMatch(DeviceBusAcpi, 'snps,dw-apb-uart', nil)), 'dt:snps,dw-apb-uart',
    'a compatible rule');
  CheckText(RuleText(I2cNameMatch('bma250', nil)), 'i2c:bma250', 'an I2C name rule');
  CheckNumber(MatchRank(AcpiIdMatch(DeviceBusAcpi, 'PNP0C0A', nil)), DeviceRankVendorDevice, 'an id rule''s rank');
  CheckNumber(MatchRank(AcpiCompatibleMatch(DeviceBusAcpi, 'a,b', nil)), DeviceRankCompatible,
    'a compatible rule''s rank');
  Device := AcpiDevice(['PRP0001', 'ACME0001']);
  Device.ClassCode := $0C0500;
  AddAcpiCompatible(Device, 'bosch,bma250');
  CopyText(@Device.I2cName[0], 'bma250', SizeOf(Device.I2cName));
  Count := FormatAcpiIdentifiers(Device, @Identifiers[0], 6);
  CheckNumber(Count, 5, 'a device''s identifiers');
  CheckText(string(PChar(@Identifiers[0][0])), 'acpi:PRP0001', 'its _HID first');
  CheckText(string(PChar(@Identifiers[1][0])), 'acpi:ACME0001', 'its _CID');
  CheckText(string(PChar(@Identifiers[2][0])), 'acpi:c0C0500', 'its class');
  CheckText(string(PChar(@Identifiers[3][0])), 'dt:bosch,bma250', 'its compatible string');
  CheckText(string(PChar(@Identifiers[4][0])), 'i2c:bma250', 'its client name');
end;

function Dependency(const Ids: array of AnsiString): LongWord;
var
  List: TAcpiIdentityIdArray;
  Index: Integer;
begin
  FillChar(List, SizeOf(List), 0);
  for Index := 0 to High(Ids) do
    CopyText(@List[Index][0], PChar(Ids[Index]), AcpiIdentityIdLength);
  Result := ClassifyAcpiDependency(@List, Length(Ids));
end;

procedure TestAcpiDependencies;
begin
  { What a Framework 16's DSDT names in _DEP: the PEP device (ignored),
    the embedded controller and GPIO controller (ordering only). }
  CheckNumber(Dependency(['PNP0D80']), AcpiDependencyIgnored, 'the PEP device is left out');
  CheckNumber(Dependency(['ACME0001', 'PNP0D80']), AcpiDependencyIgnored, 'by its _CID too');
  CheckNumber(Dependency(['PNP0C09']), AcpiDependencyOrdering, 'the EC only orders enumeration');
  CheckNumber(Dependency(['AMDI0030']), AcpiDependencyOrdering, 'and so does the GPIO controller');
  CheckNumber(Dependency(['INT3472']), AcpiDependencyHonoured, 'a camera PMIC is waited for');
  CheckNumber(Dependency(['PNP0C0F']), AcpiDependencyHonoured, 'a PCI interrupt link is waited for');
  CheckNumber(Dependency([]), AcpiDependencyOrdering, 'an object without ids orders only');
end;

procedure AddWeakSupplier(Index: Integer; State: TSupplierState; Item: LongInt);
begin
  Suppliers[SupplierCount].State := State;
  Suppliers[SupplierCount].Weak := True;
  Suppliers[SupplierCount].Item := Item;
  Inc(SupplierCount);
  Inc(Items[Index].SupplierCount);
end;

procedure TestWeakSuppliers;
var
  Blocking: LongInt;
begin
  { A touchpad (item 0) with a weak link to its GPIO controller (item
    1): it waits while the controller may start now, so the controller
    starts first though the touchpad's driver was registered earlier. }
  ClearPlan;
  SetItem(0, 1, 9, True);
  AddWeakSupplier(0, SupplierPending, 1);
  SetItem(1, 5, 3, True);
  Check(WaitReasonInPlan(@Items[0], 0, @Suppliers[0], Blocking) = WaitSupplierPending,
    'a weak supplier that may start holds the consumer');
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 1, 'so the supplier starts first');
  Items[1].Done := True;
  Suppliers[0].State := SupplierStarted;
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 0, 'then the consumer');
  { The supplier's own service is not running: it may not start now,
    and the consumer does not wait for it. }
  ClearPlan;
  SetItem(0, 1, 9, True);
  AddWeakSupplier(0, SupplierPending, 1);
  SetItem(1, 5, 3, False);
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 0, 'a weak supplier that cannot start now holds nobody');
  { No driver, failed, or not in the plan: never waited for. }
  ClearPlan;
  SetItem(0, 1, 9, True);
  AddWeakSupplier(0, SupplierNoDriver, -1);
  AddWeakSupplier(0, SupplierFailed, -1);
  AddWeakSupplier(0, SupplierPending, -1);
  Check(WaitReasonInPlan(@Items[0], 0, @Suppliers[0], Blocking) = WaitNone,
    'weak suppliers without a driver, failed or outside the plan hold nobody');
  Check(WaitReasonOf(Items[0], @Suppliers[0], Blocking) = WaitNone, 'and without a plan none holds');
  { A weak supplier that itself waits for a pending supplier. }
  ClearPlan;
  SetItem(0, 1, 9, True);
  AddWeakSupplier(0, SupplierPending, 1);
  SetItem(1, 5, 3, True);
  AddSupplier(1, SupplierPending, False);
  CheckNumber(PickNextStart(@Items[0], 2, @Suppliers[0]), 0, 'a weak supplier that waits itself holds nobody');
end;

function TreeArgument(Index: Integer): string;
var
  Argument: Integer;
  Seen: Integer;
begin
  Result := '';
  Seen := 0;
  for Argument := 1 to ParamCount do
    if ParamStr(Argument) <> '--verbose' then
    begin
      Inc(Seen);
      if Seen = Index then
        Exit(ParamStr(Argument));
    end;
end;

function IsVerbose: Boolean;
var
  Argument: Integer;
begin
  Result := False;
  for Argument := 1 to ParamCount do
    if ParamStr(Argument) = '--verbose' then
      Exit(True);
end;

begin
  TestMatchApplies;
  TestBestMatchOfTable;
  TestRuleTexts;
  TestUsbMatchApplies;
  TestUsbTableOrder;
  TestUsbRuleTexts;
  TestRanking;
  TestConditionRanking;
  TestStartOrder;
  TestSuppliers;
  TestCycles;
  TestAcpiIdOrder;
  TestPrp0001Compatible;
  TestI2cMatching;
  TestAcpiTexts;
  TestAcpiDependencies;
  TestWeakSuppliers;
  TestLedgerTable(@Check);
  TestDeviceQueues(@Check);
  TestSleepOrder(@Check);
  TestStopPlans(@Check);
  TestAssembly(@Check);
  TestCompatibleMatching(@Check);
  TestVirtLinks(@Check, TreeArgument(1), IsVerbose);
  TestPi5Links(@Check, TreeArgument(2), IsVerbose);
  if Failures > 0 then
  begin
    WriteLn(Format('device manager test: %d of %d checks FAILED', [Failures, Checks]));
    Halt(1);
  end;
  WriteLn(Format('device manager test: passed (%d checks)', [Checks]));
end.
