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
  Matching drivers to devices, and ranking the drivers that match
  (docs/architecture/driver-framework.md, "Matching and ranking").

  A driver's match table is a list of TDeviceMatch entries, ended by one
  whose Bus is 0. A PCI entry gives what it tests, as Linux's
  pci_device_id does: a vendor, a device (or a range of them), a
  subsystem, a class under a mask; MatchAny leaves a field out. Its
  rank comes from what it names (DeviceRank* in Abi.Devices.inc):

    subsystem named                  DeviceRankSubsystem
    vendor and device                DeviceRankVendorDevice
    a class (with or without vendor) DeviceRankClass

  or is given (DeviceRankGenericFallback: a driver that should lose to
  anything better). Of one driver's entries the best ranked one that
  applies is its candidate's rule (the first in the table among equals).
  USB entries (Io.UsbMatching) are Linux's usb_device_id, ranked the
  same way (vendor and product, or a class), and of those the first
  that applies is the rule, as in Linux.

  The candidates of a device are ordered best first: a driver that is
  disabled never wins; the user's choice beats every rank; then the
  rank, the number of conditions the rule has (at the same rank a rule
  naming more wins: a vendor's interface class over the class alone, an
  index entry's property condition over the same entry without one:
  MatchConditionCount), how specific the rule is among those of its
  rank (a device tree rule's compatible string: Io.DeviceTreeMatching),
  the probe score (a driver's own ranking among equals) and the order
  drivers were registered in.

  A device's identifiers, most specific first, are the text forms of
  Linux's modalias cut to what our rules can name:
  "pci:v8086d2922sv1AF4sd1100", "pci:v8086d2922", "pci:c010601",
  "pci:c0106". Rules print the same way ("pci:v8086d1E00-1E0F",
  "pci:v1002c03"), so a person can see which identifier a rule took.

  Plain Pascal: make device-manager-test runs it on the build machine.
}
unit Io.DeviceMatching;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  MatchAny = $FFFFFFFF;
  { Long enough for every identifier and rule text. }
  MatchTextLength = DeviceIdentifierLength;

type
  { What a PCI function is, from its configuration space. }
  TPciIdentity = record
    VendorId: Word;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    { Class, subclass and programming interface ($010601). }
    ClassCode: LongWord;
    Revision: Byte;
  end;

  PDeviceMatch = ^TDeviceMatch;
  TDeviceMatch = record
    { DeviceBus*; 0 ends a table. }
    Bus: LongWord;
    VendorId: LongWord;
    DeviceId: LongWord;
    { The last of a range of devices starting at DeviceId; 0 for
      DeviceId alone. }
    DeviceIdLast: LongWord;
    SubsystemVendorId: LongWord;
    SubsystemId: LongWord;
    { Tested under ClassMask; a mask of 0 leaves the class out. }
    ClassCode: LongWord;
    ClassMask: LongWord;
    { USB (Io.UsbMatching; VendorId and DeviceId are the vendor and
      product): the release (bcdDevice) range, inclusive, the device's
      class triple, the interface's class triple and number. MatchAny
      leaves each out. }
    BcdDeviceLow: LongWord;
    BcdDeviceHigh: LongWord;
    DeviceClass: LongWord;
    DeviceSubclass: LongWord;
    DeviceProtocol: LongWord;
    InterfaceClass: LongWord;
    InterfaceSubclass: LongWord;
    InterfaceProtocol: LongWord;
    InterfaceNumber: LongWord;
    { ACPI and I2C (Io.AcpiMatching): an ACPI id, a compatible string or
      an I2C name, by TextKind (MatchText*; 0 for the other buses); an
      ACPI class uses ClassCode and ClassMask. }
    Text: PChar;
    TextKind: LongWord;
    { Device tree (Io.DeviceTreeMatching): the "compatible" string. }
    Compatible: PChar;
    { 0: from the fields; otherwise DeviceRank*. }
    Rank: LongWord;
    { Conditions the driver's probe checks besides these fields (a
      driver index entry's property.NAME = VALUE): counted among the
      rule's conditions (MatchConditionCount). }
    ExtraConditions: LongWord;
    { The driver's own, handed to it with the device (a model's facts). }
    Data: Pointer;
  end;

  TMatchText = array[0..MatchTextLength - 1] of Char;

  TMatchCandidate = record
    { The driver's place in the device manager's list. }
    DriverIndex: LongInt;
    { Registration order (lower first among equals). }
    Order: LongInt;
    Rank: LongWord;
    { How specific the rule is among those of its rank (a device tree
      rule: the earlier the string in the node's list, the higher;
      0 for the other buses). }
    MatchScore: LongInt;
    { The rule's conditions (MatchConditionCount): more win at the same
      rank. }
    Conditions: LongInt;
    ProbeScore: LongInt;
    Disabled: Boolean;
    UserChoice: Boolean;
    { DeviceCandidate*, or 0 until decided. }
    Outcome: LongWord;
    Match: PDeviceMatch;
  end;

{ An entry that names nothing (every field MatchAny, no bus yet). }
function BlankDeviceMatch: TDeviceMatch;
{ Entry constructors for tables built at start. }
function PciDeviceMatch(VendorId, DeviceId: Word; Data: Pointer): TDeviceMatch;
function PciDeviceRangeMatch(VendorId, FirstDeviceId, LastDeviceId: Word; Data: Pointer): TDeviceMatch;
{ ClassMask $FF0000: the class only; $FFFF00: with the subclass;
  $FFFFFF: with the programming interface. VendorId MatchAny for every
  vendor. }
function PciClassMatch(VendorId: LongWord; ClassCode, ClassMask: LongWord; Data: Pointer): TDeviceMatch;
function EndOfMatches: TDeviceMatch;

function PciMatchApplies(constref Match: TDeviceMatch; constref Identity: TPciIdentity): Boolean;
function MatchRank(constref Match: TDeviceMatch): LongWord;
{ How many conditions Match sets: each identifier field it names (a
  release range, a device range and a class under its mask counting one
  for each of the class's bytes), its text or compatible string, and its
  ExtraConditions. }
function MatchConditionCount(constref Match: TDeviceMatch): LongInt;
{ The best ranked entry of Table that applies (the first among equals),
  nil if none does. }
function BestPciMatch(Table: PDeviceMatch; constref Identity: TPciIdentity): PDeviceMatch;
function CountMatches(Table: PDeviceMatch): LongInt;

procedure FormatMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
{ The identifiers of Identity, most specific first; returns how many
  (at most Capacity). }
function FormatPciIdentifiers(constref Identity: TPciIdentity; Identifiers: PChar; Capacity: Integer): Integer;

{ True if First should win over Second. Registration order (Order)
  decides only between rules alike in rank, vendor, conditions, score
  and probe. }
function CandidateIsBetter(constref First, Second: TMatchCandidate): Boolean;
{ The rules alone (rank as matched, a USB vendor named, conditions,
  score): 1 if First's is better, -1 if Second's, 0 if alike. }
function RuleIsBetter(constref First, Second: TMatchCandidate): Integer;
{ Orders the first Count candidates best first. }
procedure OrderCandidates(var Candidates: array of TMatchCandidate; Count: Integer);
{ The first candidate (in order) that may still be tried: not disabled,
  not declined or failed; -1 if none. }
function NextCandidateToTry(constref Candidates: array of TMatchCandidate; Count: Integer): Integer;

implementation

uses
  Runtime.Memory,
  Io.TextBuffers,
  Io.UsbMatching,
  Io.AcpiMatching,
  Io.DeviceTreeMatching,
  Io.SubFunctionMatching;

function BlankDeviceMatch: TDeviceMatch;
begin
  ZeroMemory(@Result, SizeOf(Result));
  Result.VendorId := MatchAny;
  Result.DeviceId := MatchAny;
  Result.SubsystemVendorId := MatchAny;
  Result.SubsystemId := MatchAny;
  Result.BcdDeviceLow := MatchAny;
  Result.BcdDeviceHigh := MatchAny;
  Result.DeviceClass := MatchAny;
  Result.DeviceSubclass := MatchAny;
  Result.DeviceProtocol := MatchAny;
  Result.InterfaceClass := MatchAny;
  Result.InterfaceSubclass := MatchAny;
  Result.InterfaceProtocol := MatchAny;
  Result.InterfaceNumber := MatchAny;
end;

function PciDeviceMatch(VendorId, DeviceId: Word; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := DeviceBusPci;
  Result.VendorId := VendorId;
  Result.DeviceId := DeviceId;
  Result.Data := Data;
end;

function PciDeviceRangeMatch(VendorId, FirstDeviceId, LastDeviceId: Word; Data: Pointer): TDeviceMatch;
begin
  Result := PciDeviceMatch(VendorId, FirstDeviceId, Data);
  if LastDeviceId > FirstDeviceId then
    Result.DeviceIdLast := LastDeviceId;
end;

function PciClassMatch(VendorId: LongWord; ClassCode, ClassMask: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := DeviceBusPci;
  Result.VendorId := VendorId;
  Result.ClassCode := ClassCode and ClassMask;
  Result.ClassMask := ClassMask;
  Result.Data := Data;
end;

function EndOfMatches: TDeviceMatch;
begin
  ZeroMemory(@Result, SizeOf(Result));
end;

function FieldApplies(Wanted: LongWord; Actual: Word): Boolean;
begin
  Result := (Wanted = MatchAny) or (Wanted = Actual);
end;

function PciMatchApplies(constref Match: TDeviceMatch; constref Identity: TPciIdentity): Boolean;
begin
  Result := False;
  if Match.Bus <> DeviceBusPci then
    Exit;
  if not FieldApplies(Match.VendorId, Identity.VendorId) then
    Exit;
  if Match.DeviceId <> MatchAny then
  begin
    if Match.DeviceIdLast = 0 then
    begin
      if Match.DeviceId <> Identity.DeviceId then
        Exit;
    end
    else if (Identity.DeviceId < Match.DeviceId) or (Identity.DeviceId > Match.DeviceIdLast) then
      Exit;
  end;
  if not FieldApplies(Match.SubsystemVendorId, Identity.SubsystemVendorId) or
     not FieldApplies(Match.SubsystemId, Identity.SubsystemId) then
    Exit;
  if (Match.ClassMask <> 0) and ((Identity.ClassCode and Match.ClassMask) <> (Match.ClassCode and Match.ClassMask)) then
    Exit;
  Result := True;
end;

function MatchRank(constref Match: TDeviceMatch): LongWord;
begin
  if Match.Rank <> 0 then
    Exit(Match.Rank);
  if Match.TextKind = MatchTextSubFunction then
    Exit(SubFunctionMatchRank(Match));
  { ACPI and I2C entries rank by the id they matched (Io.AcpiMatching);
    alone, by what they can name. }
  case Match.TextKind of
    MatchTextAcpiId, MatchTextI2cName: Exit(DeviceRankVendorDevice);
    MatchTextCompatible: Exit(DeviceRankCompatible);
    MatchTextAcpiClass: Exit(DeviceRankClass);
  end;
  if Match.Bus = DeviceBusDeviceTree then
    Exit(DeviceRankCompatible);
  if (Match.SubsystemVendorId <> MatchAny) or (Match.SubsystemId <> MatchAny) then
    Result := DeviceRankSubsystem
  else if Match.DeviceId <> MatchAny then
    Result := DeviceRankVendorDevice
  else
    Result := DeviceRankClass;
end;

function MatchConditionCount(constref Match: TDeviceMatch): LongInt;

  procedure Count(Value: LongWord);
  begin
    if Value <> MatchAny then
      Inc(Result);
  end;

begin
  Result := 0;
  Count(Match.VendorId);
  Count(Match.DeviceId);
  Count(Match.SubsystemVendorId);
  Count(Match.SubsystemId);
  if (Match.ClassMask and $FF0000) <> 0 then
    Inc(Result);
  if (Match.ClassMask and $00FF00) <> 0 then
    Inc(Result);
  if (Match.ClassMask and $0000FF) <> 0 then
    Inc(Result);
  if (Match.BcdDeviceLow <> MatchAny) or (Match.BcdDeviceHigh <> MatchAny) then
    Inc(Result);
  Count(Match.DeviceClass);
  Count(Match.DeviceSubclass);
  Count(Match.DeviceProtocol);
  Count(Match.InterfaceClass);
  Count(Match.InterfaceSubclass);
  Count(Match.InterfaceProtocol);
  Count(Match.InterfaceNumber);
  if Match.Text <> nil then
    Inc(Result);
  if Match.Compatible <> nil then
    Inc(Result);
  Inc(Result, LongInt(Match.ExtraConditions));
end;

function BestPciMatch(Table: PDeviceMatch; constref Identity: TPciIdentity): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Result := nil;
  if Table = nil then
    Exit;
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if PciMatchApplies(Entry^, Identity) and ((Result = nil) or (MatchRank(Entry^) > MatchRank(Result^))) then
      Result := Entry;
    Inc(Entry);
  end;
end;

function CountMatches(Table: PDeviceMatch): LongInt;
begin
  Result := 0;
  if Table = nil then
    Exit;
  while Table[Result].Bus <> 0 do
    Inc(Result);
end;

{ The class digits a mask covers: 2, 4 or 6. }
function ClassDigits(Mask: LongWord): LongWord;
begin
  if (Mask and $FF) <> 0 then
    Result := 6
  else if (Mask and $FF00) <> 0 then
    Result := 4
  else
    Result := 2;
end;

procedure FormatMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
var
  Digits: LongWord;
begin
  Text[0] := #0;
  if Match.Bus = DeviceBusUsb then
  begin
    FormatUsbMatchRule(Match, Text);
    Exit;
  end;
  if (Match.TextKind = MatchTextSubFunction) or (Match.TextKind = MatchTextWmiGuid) then
  begin
    FormatSubFunctionRule(Match, Text);
    Exit;
  end;
  if Match.TextKind <> 0 then
  begin
    FormatAcpiMatchRule(Match, Text);
    Exit;
  end;
  if Match.Bus = DeviceBusDeviceTree then
  begin
    FormatCompatibleRule(Match, Text);
    Exit;
  end;
  if Match.Bus <> DeviceBusPci then
    Exit;
  AppendText(@Text[0], SizeOf(Text), 'pci:');
  if Match.VendorId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'v');
    AppendHexText(@Text[0], SizeOf(Text), Match.VendorId, 4);
  end;
  if Match.DeviceId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'd');
    AppendHexText(@Text[0], SizeOf(Text), Match.DeviceId, 4);
    if Match.DeviceIdLast <> 0 then
    begin
      AppendText(@Text[0], SizeOf(Text), '-');
      AppendHexText(@Text[0], SizeOf(Text), Match.DeviceIdLast, 4);
    end;
  end;
  if Match.SubsystemVendorId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'sv');
    AppendHexText(@Text[0], SizeOf(Text), Match.SubsystemVendorId, 4);
  end;
  if Match.SubsystemId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'sd');
    AppendHexText(@Text[0], SizeOf(Text), Match.SubsystemId, 4);
  end;
  if Match.ClassMask <> 0 then
  begin
    Digits := ClassDigits(Match.ClassMask);
    AppendText(@Text[0], SizeOf(Text), 'c');
    AppendHexText(@Text[0], SizeOf(Text), Match.ClassCode shr (4 * (6 - Digits)), Digits);
  end;
end;

procedure AddIdentifier(Identifiers: PChar; Capacity: Integer; var Count: Integer; const Text: TMatchText);
begin
  if Count >= Capacity then
    Exit;
  CopyMemory(Identifiers + Count * MatchTextLength, @Text[0], MatchTextLength);
  Inc(Count);
end;

function FormatPciIdentifiers(constref Identity: TPciIdentity; Identifiers: PChar; Capacity: Integer): Integer;
var
  Match: TDeviceMatch;
  Text: TMatchText;
begin
  Result := 0;
  { A subsystem of 0 or all ones names nothing (most bridges). }
  if not (((Identity.SubsystemVendorId = 0) and (Identity.SubsystemId = 0)) or
          (Identity.SubsystemVendorId = $FFFF)) then
  begin
    Match := PciDeviceMatch(Identity.VendorId, Identity.DeviceId, nil);
    Match.SubsystemVendorId := Identity.SubsystemVendorId;
    Match.SubsystemId := Identity.SubsystemId;
    FormatMatchRule(Match, Text);
    AddIdentifier(Identifiers, Capacity, Result, Text);
  end;
  Match := PciDeviceMatch(Identity.VendorId, Identity.DeviceId, nil);
  FormatMatchRule(Match, Text);
  AddIdentifier(Identifiers, Capacity, Result, Text);
  Match := PciClassMatch(MatchAny, Identity.ClassCode, $FFFFFF, nil);
  FormatMatchRule(Match, Text);
  AddIdentifier(Identifiers, Capacity, Result, Text);
  Match := PciClassMatch(MatchAny, Identity.ClassCode, $FFFF00, nil);
  FormatMatchRule(Match, Text);
  AddIdentifier(Identifiers, Capacity, Result, Text);
end;

function EffectiveRank(constref Candidate: TMatchCandidate): LongWord;
begin
  if Candidate.UserChoice then
    Result := DeviceRankUserChoice
  else
    Result := Candidate.Rank;
end;

function NamesUsbVendor(constref Candidate: TMatchCandidate): Boolean;
begin
  Result := (Candidate.Match <> nil) and (Candidate.Match^.Bus = DeviceBusUsb) and
    (Candidate.Match^.VendorId <> MatchAny);
end;

function RuleIsBetter(constref First, Second: TMatchCandidate): Integer;
begin
  if First.Rank <> Second.Rank then
    Exit(Ord(First.Rank > Second.Rank) * 2 - 1);
  if NamesUsbVendor(First) <> NamesUsbVendor(Second) then
    Exit(Ord(NamesUsbVendor(First)) * 2 - 1);
  if First.Conditions <> Second.Conditions then
    Exit(Ord(First.Conditions > Second.Conditions) * 2 - 1);
  if First.MatchScore <> Second.MatchScore then
    Exit(Ord(First.MatchScore > Second.MatchScore) * 2 - 1);
  Result := 0;
end;

function CandidateIsBetter(constref First, Second: TMatchCandidate): Boolean;
begin
  if First.Disabled <> Second.Disabled then
    Exit(not First.Disabled);
  if EffectiveRank(First) <> EffectiveRank(Second) then
    Exit(EffectiveRank(First) > EffectiveRank(Second));
  { A USB rule naming the vendor (a Framework module's raw HID
    interface, a vendor's game pads) over a class rule of the same
    rank, whichever has more conditions: an id over a class. }
  if NamesUsbVendor(First) <> NamesUsbVendor(Second) then
    Exit(NamesUsbVendor(First));
  if First.Conditions <> Second.Conditions then
    Exit(First.Conditions > Second.Conditions);
  if First.MatchScore <> Second.MatchScore then
    Exit(First.MatchScore > Second.MatchScore);
  if First.ProbeScore <> Second.ProbeScore then
    Exit(First.ProbeScore > Second.ProbeScore);
  Result := First.Order < Second.Order;
end;

procedure OrderCandidates(var Candidates: array of TMatchCandidate; Count: Integer);
var
  Index: Integer;
  Place: Integer;
  Moving: TMatchCandidate;
begin
  for Index := 1 to Count - 1 do
  begin
    Moving := Candidates[Index];
    Place := Index;
    while (Place > 0) and CandidateIsBetter(Moving, Candidates[Place - 1]) do
    begin
      Candidates[Place] := Candidates[Place - 1];
      Dec(Place);
    end;
    Candidates[Place] := Moving;
  end;
end;

function NextCandidateToTry(constref Candidates: array of TMatchCandidate; Count: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if not Candidates[Index].Disabled and (Candidates[Index].Outcome <> DeviceCandidateDeclined) and
       (Candidates[Index].Outcome <> DeviceCandidateFailed) then
      Exit(Index);
  Result := -1;
end;

end.
