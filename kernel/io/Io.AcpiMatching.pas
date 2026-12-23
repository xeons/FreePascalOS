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
  Matching drivers to ACPI devices and to I2C devices the ACPI
  namespace places, as Linux does (drivers/acpi/bus.c,
  __acpi_match_device; drivers/i2c/i2c-core-base.c, i2c_device_match).

  An ACPI device's identity is its ids in Linux's order (the _HID, then
  each _CID, then the id its _CLS makes), the "compatible" strings of
  its _DSD when one of its ids is PRP0001, and for an I2C device the
  client's name. A driver's table holds, in its own order:

    - ACPI ids (acpi_device_id: "PNP0C50"), equal to an id, case and
      all;
    - ACPI classes (acpi_device_id's cls and cls_msk), tested against
      the _CLS id under the mask;
    - compatible strings (of_device_id: "bosch,bma250"), tested against
      a PRP0001 device's "compatible" strings, case ignored;
    - I2C names (i2c_device_id: "hid-over-i2c"), equal to the client's
      name.

  The outer loop is the device's ids, the inner the table: the rule is
  the first entry that names the earliest of the device's ids that any
  entry names, so a driver listing a device's _HID gets it by the _HID
  even if it lists a _CID earlier. Reaching PRP0001 ends the search: its
  compatible strings are tried (in their order, each against the
  table's compatible entries) and nothing after it is. A device not
  present (_STA) matches nothing. I2C devices are then tried by name.

  Ranks (the framework's, for choosing among drivers; Linux has none
  and binds the first registered driver that matches): the _HID or an
  I2C name names the device (DeviceRankVendorDevice); a _CID or a
  compatible string is a compatible id (DeviceRankCompatible); a class
  is a class (DeviceRankClass).

  Identifiers print as rules do: "acpi:PNP0C50", "acpi:c010601" (the
  class), "dt:bosch,bma250" (a compatible string), "i2c:bma250".

  _DEP: which suppliers Linux leaves out (acpi_ignore_dep_ids) and which
  it waits for (acpi_honor_dep_ids); the others only order enumeration.

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.AcpiMatching;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.DeviceMatching;

const
  AcpiIdentityIdLength = 16;
  { _HID, four _CIDs, the _CLS id. }
  AcpiMaximumIdentityIds = 6;
  AcpiMaximumCompatibles = 4;
  AcpiCompatibleLength = 48;
  NoAcpiClass = $FFFFFFFF;

  { TDeviceMatch.TextKind. }
  MatchTextAcpiId = 1;
  MatchTextCompatible = 2;
  MatchTextI2cName = 3;
  { No text: ClassCode under ClassMask is tested against _CLS. }
  MatchTextAcpiClass = 4;

  { What Linux does with a _DEP supplier. }
  AcpiDependencyIgnored = 0;
  { Enumerated after its suppliers, not waiting for them to work. }
  AcpiDependencyOrdering = 1;
  { Waited for: enumerated only when the supplier's driver says so. }
  AcpiDependencyHonoured = 2;

type
  TAcpiIdentityId = array[0..AcpiIdentityIdLength - 1] of Char;
  TAcpiCompatible = array[0..AcpiCompatibleLength - 1] of Char;
  TAcpiIdentityIdArray = array[0..AcpiMaximumIdentityIds - 1] of TAcpiIdentityId;
  PAcpiIdentityIdArray = ^TAcpiIdentityIdArray;

  TAcpiIdentity = record
    { _STA says present (or there is no _STA). }
    Present: Boolean;
    { Ids[0] the _HID (or a pseudo id: LNXTHERM, LNXCPU, LNXPWRBN),
      then the _CIDs. }
    IdCount: LongInt;
    Ids: TAcpiIdentityIdArray;
    { _CLS as $CCSSPP, NoAcpiClass without one; it counts as the id
      after the last _CID. }
    ClassCode: LongWord;
    { The _DSD "compatible" strings (meaningful with a PRP0001 id). }
    CompatibleCount: LongInt;
    Compatibles: array[0..AcpiMaximumCompatibles - 1] of TAcpiCompatible;
    { An I2C client's name (i2c_client.name), empty for an ACPI node. }
    I2cName: TAcpiCompatible;
  end;

{ Table entries (Bus: DeviceBusAcpi or DeviceBusI2c, the bus of the
  nodes the driver binds). }
function AcpiIdMatch(Bus: LongWord; Id: PChar; Data: Pointer): TDeviceMatch;
function AcpiClassMatch(Bus: LongWord; ClassCode, ClassMask: LongWord; Data: Pointer): TDeviceMatch;
function AcpiCompatibleMatch(Bus: LongWord; Compatible: PChar; Data: Pointer): TDeviceMatch;
function I2cNameMatch(Name: PChar; Data: Pointer): TDeviceMatch;

procedure ClearAcpiIdentity(out Identity: TAcpiIdentity);
procedure AddAcpiIdentityId(var Identity: TAcpiIdentity; Id: PChar);
procedure AddAcpiCompatible(var Identity: TAcpiIdentity; Compatible: PChar);
{ True if one of the ids is PRP0001. }
function AcpiIdentityHasDeviceTreeId(constref Identity: TAcpiIdentity): Boolean;
{ True if the identity has Id among its ids. }
function AcpiIdentityHasId(constref Identity: TAcpiIdentity; Id: PChar): Boolean;

{ The entry of Table that is the driver's rule for the device (nil if
  none), and its rank. Entries of another bus than Bus are passed over. }
function FirstAcpiMatch(Table: PDeviceMatch; Bus: LongWord; constref Identity: TAcpiIdentity;
  out Rank: LongWord): PDeviceMatch;

procedure FormatAcpiMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
{ The identifiers, in matching order; returns how many (at most
  Capacity). }
function FormatAcpiIdentifiers(constref Identity: TAcpiIdentity; Identifiers: PChar; Capacity: Integer): Integer;

{ Linux's treatment of a _DEP supplier with these ids (its _HID and
  _CIDs; Count of them). }
function ClassifyAcpiDependency(Ids: PAcpiIdentityIdArray; Count: LongInt): LongWord;

{ The client name Linux gives an I2C device of a PRP0001 node: its first
  compatible string after the vendor's comma ("bosch,bma250": "bma250"). }
procedure I2cNameOfCompatible(Compatible: PChar; out Name: TAcpiCompatible);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers;

const
  DeviceTreeNamespaceId = 'PRP0001';

  { drivers/acpi/scan.c, acpi_ignore_dep_ids. }
  IgnoredDependencyIds: array[0..2] of PChar = (
    'PNP0D80',   { Windows-compatible system power management controller }
    'INT33BD',   { Intel Baytrail mailbox }
    'LATT2021'); { Lattice firmware update client }

  { drivers/acpi/scan.c, acpi_honor_dep_ids. }
  HonouredDependencyIds: array[0..15] of PChar = (
    'ARMH0003', 'INT3472', 'INTC1059', 'INTC1095', 'INTC100A', 'INTC10CF', 'INTC10DE', 'INTC10E0',
    'INTC10E1', 'INTC10FA', 'RSCV0001', 'RSCV0002', 'RSCV0005', 'RSCV0006', 'PNP0C0F', 'ACPI0016');

function TextMatch(Bus: LongWord; Text: PChar; Kind: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := Bus;
  Result.Text := Text;
  Result.TextKind := Kind;
  Result.Data := Data;
end;

function AcpiIdMatch(Bus: LongWord; Id: PChar; Data: Pointer): TDeviceMatch;
begin
  Result := TextMatch(Bus, Id, MatchTextAcpiId, Data);
end;

function AcpiClassMatch(Bus: LongWord; ClassCode, ClassMask: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := TextMatch(Bus, nil, MatchTextAcpiClass, Data);
  Result.ClassCode := ClassCode and ClassMask;
  Result.ClassMask := ClassMask;
end;

function AcpiCompatibleMatch(Bus: LongWord; Compatible: PChar; Data: Pointer): TDeviceMatch;
begin
  Result := TextMatch(Bus, Compatible, MatchTextCompatible, Data);
end;

function I2cNameMatch(Name: PChar; Data: Pointer): TDeviceMatch;
begin
  Result := TextMatch(DeviceBusI2c, Name, MatchTextI2cName, Data);
end;

procedure ClearAcpiIdentity(out Identity: TAcpiIdentity);
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  Identity.Present := True;
  Identity.ClassCode := NoAcpiClass;
end;

procedure AddAcpiIdentityId(var Identity: TAcpiIdentity; Id: PChar);
begin
  if (Id = nil) or (Id[0] = #0) or (Identity.IdCount >= AcpiMaximumIdentityIds) then
    Exit;
  CopyText(@Identity.Ids[Identity.IdCount][0], Id, AcpiIdentityIdLength);
  Inc(Identity.IdCount);
end;

procedure AddAcpiCompatible(var Identity: TAcpiIdentity; Compatible: PChar);
begin
  if (Compatible = nil) or (Compatible[0] = #0) or (Identity.CompatibleCount >= AcpiMaximumCompatibles) then
    Exit;
  CopyText(@Identity.Compatibles[Identity.CompatibleCount][0], Compatible, AcpiCompatibleLength);
  Inc(Identity.CompatibleCount);
end;

function AcpiIdentityHasId(constref Identity: TAcpiIdentity; Id: PChar): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Identity.IdCount - 1 do
    if TextIsEqual(@Identity.Ids[Index][0], Id) then
      Exit(True);
  Result := False;
end;

function AcpiIdentityHasDeviceTreeId(constref Identity: TAcpiIdentity): Boolean;
begin
  Result := AcpiIdentityHasId(Identity, DeviceTreeNamespaceId);
end;

function LowerCase(Character: Char): Char;
begin
  if (Character >= 'A') and (Character <= 'Z') then
    Result := Char(Ord(Character) + 32)
  else
    Result := Character;
end;

{ strcasecmp's equality. }
function TextIsEqualIgnoringCase(First, Second: PChar): Boolean;
var
  Index: PtrUInt;
begin
  Index := 0;
  while (First[Index] <> #0) and (LowerCase(First[Index]) = LowerCase(Second[Index])) do
    Inc(Index);
  Result := LowerCase(First[Index]) = LowerCase(Second[Index]);
end;

function EntryIsOfBus(constref Entry: TDeviceMatch; Bus: LongWord): Boolean;
begin
  Result := (Entry.Bus = Bus) and (Entry.TextKind <> 0);
end;

{ The first entry of Table naming Id (an ACPI id), nil if none. }
function EntryForId(Table: PDeviceMatch; Bus: LongWord; Id: PChar): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if EntryIsOfBus(Entry^, Bus) and (Entry^.TextKind = MatchTextAcpiId) and (Entry^.Text <> nil) and
       TextIsEqual(Entry^.Text, Id) then
      Exit(Entry);
    Inc(Entry);
  end;
  Result := nil;
end;

function EntryForClass(Table: PDeviceMatch; Bus: LongWord; ClassCode: LongWord): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if EntryIsOfBus(Entry^, Bus) and (Entry^.TextKind = MatchTextAcpiClass) and (Entry^.ClassMask <> 0) and
       ((ClassCode and Entry^.ClassMask) = (Entry^.ClassCode and Entry^.ClassMask)) then
      Exit(Entry);
    Inc(Entry);
  end;
  Result := nil;
end;

{ acpi_of_match_device: each compatible string in turn, against the
  table's compatible entries in turn. }
function EntryForCompatibles(Table: PDeviceMatch; Bus: LongWord; constref Identity: TAcpiIdentity): PDeviceMatch;
var
  Index: LongInt;
  Entry: PDeviceMatch;
begin
  for Index := 0 to Identity.CompatibleCount - 1 do
  begin
    Entry := Table;
    while Entry^.Bus <> 0 do
    begin
      if EntryIsOfBus(Entry^, Bus) and (Entry^.TextKind = MatchTextCompatible) and (Entry^.Text <> nil) and
         TextIsEqualIgnoringCase(@Identity.Compatibles[Index][0], Entry^.Text) then
        Exit(Entry);
      Inc(Entry);
    end;
  end;
  Result := nil;
end;

function EntryForName(Table: PDeviceMatch; Name: PChar): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if (Entry^.Bus = DeviceBusI2c) and (Entry^.TextKind = MatchTextI2cName) and (Entry^.Text <> nil) and
       TextIsEqual(Entry^.Text, Name) then
      Exit(Entry);
    Inc(Entry);
  end;
  Result := nil;
end;

{ __acpi_match_device. }
function MatchAcpiIds(Table: PDeviceMatch; Bus: LongWord; constref Identity: TAcpiIdentity;
  out Rank: LongWord): PDeviceMatch;
var
  Index: LongInt;
begin
  Rank := 0;
  for Index := 0 to Identity.IdCount - 1 do
  begin
    Result := EntryForId(Table, Bus, @Identity.Ids[Index][0]);
    if Result <> nil then
    begin
      if Index = 0 then
        Rank := DeviceRankVendorDevice
      else
        Rank := DeviceRankCompatible;
      Exit;
    end;
    if TextIsEqual(@Identity.Ids[Index][0], DeviceTreeNamespaceId) then
    begin
      Result := EntryForCompatibles(Table, Bus, Identity);
      if Result <> nil then
        Rank := DeviceRankCompatible;
      Exit;
    end;
  end;
  Result := nil;
  if Identity.ClassCode <> NoAcpiClass then
  begin
    Result := EntryForClass(Table, Bus, Identity.ClassCode);
    if Result <> nil then
      Rank := DeviceRankClass;
  end;
end;

function FirstAcpiMatch(Table: PDeviceMatch; Bus: LongWord; constref Identity: TAcpiIdentity;
  out Rank: LongWord): PDeviceMatch;
begin
  Rank := 0;
  Result := nil;
  if (Table = nil) or not Identity.Present then
    Exit;
  Result := MatchAcpiIds(Table, Bus, Identity, Rank);
  if (Result = nil) and (Bus = DeviceBusI2c) and (Identity.I2cName[0] <> #0) then
  begin
    Result := EntryForName(Table, @Identity.I2cName[0]);
    if Result <> nil then
      Rank := DeviceRankVendorDevice;
  end;
  if (Result <> nil) and (Result^.Rank <> 0) then
    Rank := Result^.Rank;
end;

procedure FormatAcpiMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
begin
  Text[0] := #0;
  case Match.TextKind of
    MatchTextAcpiId:
      begin
        AppendText(@Text[0], SizeOf(Text), 'acpi:');
        AppendText(@Text[0], SizeOf(Text), Match.Text);
      end;
    MatchTextAcpiClass:
      begin
        AppendText(@Text[0], SizeOf(Text), 'acpi:c');
        if (Match.ClassMask and $FF) <> 0 then
          AppendHexText(@Text[0], SizeOf(Text), Match.ClassCode, 6)
        else if (Match.ClassMask and $FF00) <> 0 then
          AppendHexText(@Text[0], SizeOf(Text), Match.ClassCode shr 8, 4)
        else
          AppendHexText(@Text[0], SizeOf(Text), Match.ClassCode shr 16, 2);
      end;
    MatchTextCompatible:
      begin
        AppendText(@Text[0], SizeOf(Text), 'dt:');
        AppendText(@Text[0], SizeOf(Text), Match.Text);
      end;
    MatchTextI2cName:
      begin
        AppendText(@Text[0], SizeOf(Text), 'i2c:');
        AppendText(@Text[0], SizeOf(Text), Match.Text);
      end;
  end;
end;

procedure AddIdentifier(Identifiers: PChar; Capacity: Integer; var Count: Integer; Prefix, Text: PChar);
var
  Slot: PChar;
begin
  if Count >= Capacity then
    Exit;
  Slot := Identifiers + Count * MatchTextLength;
  Slot[0] := #0;
  AppendText(Slot, MatchTextLength, Prefix);
  AppendText(Slot, MatchTextLength, Text);
  Inc(Count);
end;

function FormatAcpiIdentifiers(constref Identity: TAcpiIdentity; Identifiers: PChar; Capacity: Integer): Integer;
var
  Index: LongInt;
  ClassText: array[0..7] of Char;
begin
  Result := 0;
  for Index := 0 to Identity.IdCount - 1 do
    AddIdentifier(Identifiers, Capacity, Result, 'acpi:', @Identity.Ids[Index][0]);
  if Identity.ClassCode <> NoAcpiClass then
  begin
    ClassText[0] := 'c';
    ClassText[1] := #0;
    AppendHexText(@ClassText[0], SizeOf(ClassText), Identity.ClassCode, 6);
    AddIdentifier(Identifiers, Capacity, Result, 'acpi:', @ClassText[0]);
  end;
  if AcpiIdentityHasDeviceTreeId(Identity) then
    for Index := 0 to Identity.CompatibleCount - 1 do
      AddIdentifier(Identifiers, Capacity, Result, 'dt:', @Identity.Compatibles[Index][0]);
  if Identity.I2cName[0] <> #0 then
    AddIdentifier(Identifiers, Capacity, Result, 'i2c:', @Identity.I2cName[0]);
end;

function ListHas(constref List: array of PChar; Ids: PAcpiIdentityIdArray; Count: LongInt): Boolean;
var
  Index: LongInt;
  Entry: LongInt;
begin
  for Index := 0 to Count - 1 do
    for Entry := 0 to High(List) do
      if TextIsEqual(@Ids^[Index][0], List[Entry]) then
        Exit(True);
  Result := False;
end;

function ClassifyAcpiDependency(Ids: PAcpiIdentityIdArray; Count: LongInt): LongWord;
begin
  if ListHas(IgnoredDependencyIds, Ids, Count) then
    Result := AcpiDependencyIgnored
  else if ListHas(HonouredDependencyIds, Ids, Count) then
    Result := AcpiDependencyHonoured
  else
    Result := AcpiDependencyOrdering;
end;

procedure I2cNameOfCompatible(Compatible: PChar; out Name: TAcpiCompatible);
var
  Start: PChar;
  Index: PtrUInt;
begin
  Start := Compatible;
  Index := 0;
  while Compatible[Index] <> #0 do
  begin
    if Compatible[Index] = ',' then
    begin
      Start := Compatible + Index + 1;
      Break;
    end;
    Inc(Index);
  end;
  CopyText(@Name[0], Start, AcpiCompatibleLength);
end;

end.
