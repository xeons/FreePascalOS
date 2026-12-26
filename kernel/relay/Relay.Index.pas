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
  The driver index: the user-mode drivers the kernel knows
  (docs/architecture/driver-framework-user-mode.md, "Packaging, signing
  and matching", and "Dual-mode drivers").

  The driver service reads each installed package's manifest
  (/lib/drivers/NAME/driver.toml) and registers it here
  (DriverServiceRegisterDriver): name, version, mode, the classes it
  publishes, its memory limit and its [[match]] tables, then says the
  index is complete (DriverServiceIndexDone).

  - A driver that is user mode only becomes a driver description of
    its own, matched and ranked like the built-in ones
    (Relay.UsbDevices): its tables in Linux's usb_device_id form, rank
    from the fields named, a property condition (property.NAME = VALUE)
    checked when it is offered a node (one condition more: a rule with
    more conditions outranks one with fewer at the same rank). The
    devices there before it was registered are matched again once the
    index is complete (Relay.Rematching).
  - A dual-mode driver's kernel build is a built-in driver of the same
    name, which registered itself as dual-mode at boot
    (RegisterDualModeDriver) with the mode its manifest puts first.
    Its built-in table matches the nodes in both modes; when it is
    offered one in user mode, it binds the relay instead of its kernel
    probe (Relay.UsbDevices). The relay waits for the driver service
    and for the driver to be in the index, as a node waits for the
    system volume ("waiting for its driver").

  The mode of a dual-mode driver is, in this order: driver.mode=NAME:
  kernel|user (the kernel option, for debugging), the one set at run
  time (drivers mode, ControlRelaySetMode), the one the driver service
  registers (its setting, or the manifest's first mode), the default
  the built-in gave. Set at run time, it applies to devices bound from
  then on: a device bound already keeps its driver until it is plugged
  in again (a kernel-mode driver has no stop path to hand the device
  over with). Once the index is complete, the devices bound at boot in
  the other mode than the index settled on are set up again in its
  mode (Relay.Rematching).

  A test driver (DriverIndexTest) is taken only with driver.test=usb
  (or i2c, for one whose matches name I2C devices).

  1.3 (U4): a match names a bus (USB or I2C); an I2C match also names
  an identifier of the node (Linux's acpi_device_id, of_device_id or
  i2c_device_id: TAbiDriverServiceDriver.MatchTexts), and the entry
  carries the ACPI methods and _DSM functions the driver's grants may
  use (Relay.I2cPolicy).
}
unit Relay.Index;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.DeviceNodes;

type
  PIndexedDriver = ^TIndexedDriver;
  TIndexedDriver = record
    InUse: Boolean;
    Name: array[0..DriverNameLength - 1] of Char;
    Version: array[0..DriverVersionLength - 1] of Char;
    { DriverIndex*. }
    Flags: LongWord;
    { Registered by the driver service (a dual-mode driver is in the
      index from boot, on its built-in's word, until then). }
    Installed: Boolean;
    { The class it publishes (DriverClass*). }
    ClassKind: LongWord;
    MemoryLimit: QWord;
    MatchCount: LongWord;
    Matches: array[0..DriverIndexMaximumMatches] of TDeviceMatch;
    PropertyNames: array[0..DriverIndexMaximumMatches - 1] of array[0..DriverPropertyLength - 1] of Char;
    PropertyValues: array[0..DriverIndexMaximumMatches - 1] of array[0..DriverPropertyLength - 1] of Char;
    { 1.3: the identifiers I2C and ACPI matches name (their TDeviceMatch
      Text points here), and the ACPI policy of its grants. }
    MatchTexts: array[0..DriverIndexMaximumMatches - 1] of array[0..DriverMatchTextLength - 1] of Char;
    AcpiMethods: array[0..DriverIndexMaximumAcpiMethods * 4 - 1] of Char;
    AcpiFunctions: array[0..DriverIndexMaximumAcpiFunctions - 1] of TAbiDriverAcpiFunctions;
    { A user-mode only driver's description (Relay.UsbDevices). }
    Description: TDriverDescription;
    DescriptionRegistered: Boolean;
    { driver.mode= named it (that mode wins). }
    ModeForced: Boolean;
    { drivers mode set it while running (SetDriverModeFromText): newer
      than the boot's driver.mode=, so that no longer applies. }
    ModeSetWhileRunning: Boolean;
    BoundCount: LongWord;
  end;

procedure InitializeDriverIndex;
{ driver.test= (a comma separated list) names Item: on (the relay test
  device), usb (test drivers of USB devices), usb-virtual (the virtual
  USB devices of the tests), i2c (test drivers of I2C devices), gpio
  (the GPIO simulator), hid-virtual (the virtual HID sensor hub). }
function DriverTestOptionHas(Item: PChar): Boolean;
{ A built-in driver (Name, kept by the caller) whose user-mode build
  publishes ClassKind; DefaultUserMode: its manifest's first mode is
  user. Boot, before the buses. }
procedure RegisterDualModeDriver(Name: PChar; ClassKind: LongWord; DefaultUserMode: Boolean);
{ The driver service's entry; the index entry (nil and Error if it is
  refused: malformed, unknown flags, a test driver without
  driver.test=usb, the index full). }
function AddIndexedDriver(const Entry: TAbiDriverServiceDriver; out Error: LongInt): PIndexedDriver;
procedure MarkIndexComplete;
function DriverIndexIsComplete: Boolean;
function FindIndexedDriver(Name: PChar): PIndexedDriver;
{ The driver service registered Name (its package is installed). }
function DriverIsInstalled(Name: PChar): Boolean;
{ True when the dual-mode driver Name runs in user mode now. }
function DualModeDriverRunsInUserMode(Name: PChar): Boolean;
{ ControlRelaySetMode's "NAME:user" or "NAME:kernel"; False if Name is
  no dual-mode driver or the mode not one of the two. }
function SetDriverModeFromText(Text: PChar): Boolean;
procedure ListIndexedDrivers(out List: TAbiDriverIndexList);
{ Whether Node's property condition of match Index of Driver holds
  (none: True). }
function IndexedConditionHolds(Driver: PIndexedDriver; Index: LongWord; Node: PDeviceNode): Boolean;

{ 1.5: a PCI driver's grant policy (DriverServiceRegisterPciPolicy),
  kept by name (the service sends it before the driver's entry); False
  if the table is full. }
function SetPciPolicy(constref Entry: TAbiDriverServicePciPolicy): Boolean;
{ The policy of DriverName (False, and none, if it has none). }
function FindPciPolicy(DriverName: PChar; out Entry: TAbiDriverServicePciPolicy): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Options,
  Debug.Output;

const
  MaximumIndexed = DriverIndexMaximumListed;
  ModeOption = 'driver.mode';
  TestOption = 'driver.test';
  OptionCapacity = 256;

var
  IndexLock: TMutex;
  Indexed: array[0..MaximumIndexed - 1] of TIndexedDriver;
  Complete: Boolean;
  ModeText: array[0..OptionCapacity - 1] of Char;
  UsbTestsWanted: Boolean;
  I2cTestsWanted: Boolean;
  PciTestsWanted: Boolean;
  PciPolicies: array[0..MaximumIndexed - 1] of TAbiDriverServicePciPolicy;
  PciPolicyCount: LongWord;

{ The mode driver.mode= gives Name: 1 user, 0 kernel, -1 none. }
function ForcedMode(Name: PChar): LongInt;
var
  Position: LongInt;
  Length: LongInt;
  Index: LongInt;
begin
  Result := -1;
  Length := TextLength(Name);
  Position := 0;
  while ModeText[Position] <> #0 do
  begin
    Index := 0;
    while (Index < Length) and (ModeText[Position + Index] = Name[Index]) do
      Inc(Index);
    if (Index = Length) and (ModeText[Position + Index] = ':') then
    begin
      if (ModeText[Position + Index + 1] = 'u') then
        Exit(1);
      if (ModeText[Position + Index + 1] = 'k') then
        Exit(0);
    end;
    while not (ModeText[Position] in [',', #0]) do
      Inc(Position);
    if ModeText[Position] = ',' then
      Inc(Position);
  end;
end;

function DriverTestOptionHas(Item: PChar): Boolean;
var
  Text: array[0..63] of Char;
  Position: LongInt;
  Index: LongInt;
  Length: LongInt;
begin
  Result := False;
  if not GetKernelOptionValue(TestOption, @Text[0], SizeOf(Text)) then
    Exit;
  Length := TextLength(Item);
  Position := 0;
  while Text[Position] <> #0 do
  begin
    Index := 0;
    while (Index < Length) and (Text[Position + Index] = Item[Index]) do
      Inc(Index);
    if (Index = Length) and (Text[Position + Index] in [',', #0]) then
      Exit(True);
    while not (Text[Position] in [',', #0]) do
      Inc(Position);
    if Text[Position] = ',' then
      Inc(Position);
  end;
end;

procedure InitializeDriverIndex;
begin
  InitializeMutex(IndexLock);
  FillMemory(@Indexed[0], SizeOf(Indexed), 0);
  Complete := False;
  if not GetKernelOptionValue(ModeOption, @ModeText[0], SizeOf(ModeText)) then
    ModeText[0] := #0;
  UsbTestsWanted := DriverTestOptionHas('usb');
  I2cTestsWanted := DriverTestOptionHas('i2c');
  PciTestsWanted := DriverTestOptionHas('pci');
end;

function FreeEntryLocked: PIndexedDriver;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumIndexed - 1 do
    if not Indexed[Index].InUse then
      Exit(@Indexed[Index]);
  Result := nil;
end;

function FindLocked(Name: PChar): PIndexedDriver;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumIndexed - 1 do
    if Indexed[Index].InUse and TextIsEqual(@Indexed[Index].Name[0], Name) then
      Exit(@Indexed[Index]);
  Result := nil;
end;

function FindIndexedDriver(Name: PChar): PIndexedDriver;
begin
  AcquireMutex(IndexLock);
  Result := FindLocked(Name);
  ReleaseMutex(IndexLock);
end;

function DriverIsInstalled(Name: PChar): Boolean;
var
  Driver: PIndexedDriver;
begin
  AcquireMutex(IndexLock);
  Driver := FindLocked(Name);
  Result := (Driver <> nil) and Driver^.Installed;
  ReleaseMutex(IndexLock);
end;

procedure ApplyForcedMode(Driver: PIndexedDriver);
var
  Mode: LongInt;
begin
  if Driver^.ModeSetWhileRunning then
  begin
    Driver^.ModeForced := False;
    Exit;
  end;
  Mode := ForcedMode(@Driver^.Name[0]);
  Driver^.ModeForced := Mode >= 0;
  if Mode = 1 then
    Driver^.Flags := Driver^.Flags or DriverIndexUserMode
  else if Mode = 0 then
    Driver^.Flags := Driver^.Flags and not DriverIndexUserMode;
end;

procedure RegisterDualModeDriver(Name: PChar; ClassKind: LongWord; DefaultUserMode: Boolean);
var
  Driver: PIndexedDriver;
begin
  AcquireMutex(IndexLock);
  Driver := FindLocked(Name);
  if Driver = nil then
    Driver := FreeEntryLocked;
  if Driver <> nil then
  begin
    FillMemory(Driver, SizeOf(TIndexedDriver), 0);
    Driver^.InUse := True;
    CopyText(@Driver^.Name[0], Name, DriverNameLength);
    Driver^.Flags := DriverIndexDualMode;
    if DefaultUserMode then
      Driver^.Flags := Driver^.Flags or DriverIndexUserMode;
    Driver^.ClassKind := ClassKind;
    ApplyForcedMode(Driver);
  end;
  ReleaseMutex(IndexLock);
end;

procedure ConvertMatch(Driver: PIndexedDriver; Index: LongWord; const Match: TAbiDriverMatch;
  const Text: TAbiDriverMatchText);
var
  Entry: ^TDeviceMatch;
begin
  Entry := @Driver^.Matches[Index];
  Entry^ := BlankDeviceMatch;
  Entry^.Bus := Match.Bus;
  Entry^.VendorId := Match.Vendor;
  Entry^.DeviceId := Match.Product;
  Entry^.BcdDeviceLow := Match.ReleaseLow;
  Entry^.BcdDeviceHigh := Match.ReleaseHigh;
  Entry^.DeviceClass := Match.DeviceClass;
  Entry^.DeviceSubclass := Match.DeviceSubclass;
  Entry^.DeviceProtocol := Match.DeviceProtocol;
  Entry^.InterfaceClass := Match.InterfaceClass;
  Entry^.InterfaceSubclass := Match.InterfaceSubclass;
  Entry^.InterfaceProtocol := Match.InterfaceProtocol;
  Entry^.InterfaceNumber := Match.InterfaceNumber;
  Entry^.Rank := Match.Rank;
  { 1.5, PCI: the vendor and device, the 24-bit class code in
    DeviceClass under the mask in DeviceSubclass (MatchAny: no class);
    the USB fields mean nothing. }
  if Match.Bus = DeviceBusPci then
  begin
    Entry^.BcdDeviceLow := MatchAny;
    Entry^.BcdDeviceHigh := MatchAny;
    Entry^.DeviceClass := MatchAny;
    Entry^.DeviceSubclass := MatchAny;
    Entry^.DeviceProtocol := MatchAny;
    Entry^.InterfaceClass := MatchAny;
    Entry^.InterfaceSubclass := MatchAny;
    Entry^.InterfaceProtocol := MatchAny;
    Entry^.InterfaceNumber := MatchAny;
    if (Match.DeviceClass <> DriverMatchAny) and (Match.DeviceSubclass <> DriverMatchAny) then
    begin
      Entry^.ClassCode := Match.DeviceClass and $FFFFFF;
      Entry^.ClassMask := Match.DeviceSubclass and $FFFFFF;
    end;
  end;
  { Which of the table's entries matched: its index. }
  Entry^.Data := Pointer(PtrUInt(Index));
  CopyText(@Driver^.PropertyNames[Index][0], @Match.PropertyName[0], DriverPropertyLength);
  CopyText(@Driver^.PropertyValues[Index][0], @Match.PropertyValue[0], DriverPropertyLength);
  { Checked by the probe (IndexedConditionHolds): one condition more. }
  if Match.PropertyName[0] <> #0 then
    Entry^.ExtraConditions := 1;
  if (Match.Bus = DeviceBusI2c) and (Text.Kind <> DriverMatchTextNone) then
  begin
    CopyText(@Driver^.MatchTexts[Index][0], @Text.Text[0], DriverMatchTextLength);
    Driver^.MatchTexts[Index][DriverMatchTextLength - 1] := #0;
    Entry^.Text := @Driver^.MatchTexts[Index][0];
    { DriverMatchText* are Io.AcpiMatching's MatchText*. }
    Entry^.TextKind := Text.Kind;
  end;
end;

function MatchIsWellFormed(const Match: TAbiDriverMatch; const Text: TAbiDriverMatchText): Boolean;
begin
  Result := (Match.Bus in [DeviceBusUsb, DeviceBusI2c, DeviceBusPci]) and (Match.Rank <= DeviceRankUserChoice) and
    (Match.PropertyName[DriverPropertyLength - 1] = #0) and (Match.PropertyValue[DriverPropertyLength - 1] = #0);
  if Match.Bus = DeviceBusI2c then
    Result := Result and (Text.Kind in [DriverMatchTextAcpiId, DriverMatchTextCompatible, DriverMatchTextI2cName]) and
      (Text.Text[0] <> #0)
  else
    Result := Result and (Text.Kind = DriverMatchTextNone);
end;

{ The bus of an entry's matches (all one bus), 0 if none. }
function MatchBusOf(const Entry: TAbiDriverServiceDriver): LongWord;
begin
  Result := 0;
  if Entry.MatchCount > 0 then
    Result := Entry.Matches[0].Bus;
end;

function AddIndexedDriver(const Entry: TAbiDriverServiceDriver; out Error: LongInt): PIndexedDriver;
var
  Driver: PIndexedDriver;
  Index: LongWord;
  Name: array[0..DriverNameLength - 1] of Char;
begin
  Result := nil;
  Error := ErrorInvalidArgument;
  if ((Entry.Flags and not DriverIndexKnownFlags) <> 0) or (Entry.MatchCount > DriverIndexMaximumMatches) or
     (Entry.Name[0] = #0) then
    Exit;
  for Index := 1 to Entry.MatchCount do
    if not MatchIsWellFormed(Entry.Matches[Index - 1], Entry.MatchTexts[Index - 1]) or
       (Entry.Matches[Index - 1].Bus <> MatchBusOf(Entry)) then
      Exit;
  if ((Entry.Flags and DriverIndexTest) <> 0) and not UsbTestsWanted and
     not ((MatchBusOf(Entry) = DeviceBusI2c) and I2cTestsWanted) and
     not ((MatchBusOf(Entry) = DeviceBusPci) and PciTestsWanted) then
  begin
    Error := ErrorAccessDenied;
    Exit;
  end;
  CopyText(@Name[0], @Entry.Name[0], DriverNameLength);
  Name[DriverNameLength - 1] := #0;
  AcquireMutex(IndexLock);
  Driver := FindLocked(@Name[0]);
  if Driver <> nil then
  begin
    { A dual-mode driver's manifest, or the service registering again
      (it was restarted): the entry is brought up to date, its
      description (if any) stays registered as it was. }
    if ((Driver^.Flags and DriverIndexDualMode) <> 0) <> ((Entry.Flags and DriverIndexDualMode) <> 0) then
    begin
      ReleaseMutex(IndexLock);
      Error := ErrorExists;
      Exit;
    end;
  end
  else
  begin
    Driver := FreeEntryLocked;
    if Driver = nil then
    begin
      ReleaseMutex(IndexLock);
      Error := ErrorNoSpace;
      Exit;
    end;
    FillMemory(Driver, SizeOf(TIndexedDriver), 0);
    Driver^.InUse := True;
    CopyText(@Driver^.Name[0], @Name[0], DriverNameLength);
  end;
  CopyText(@Driver^.Version[0], @Entry.Version[0], DriverVersionLength);
  Driver^.Version[DriverVersionLength - 1] := #0;
  Driver^.Flags := Entry.Flags;
  if Entry.Publishes[0] <> 0 then
    Driver^.ClassKind := Entry.Publishes[0];
  Driver^.MemoryLimit := Entry.MemoryLimit;
  if not Driver^.DescriptionRegistered then
  begin
    Driver^.MatchCount := Entry.MatchCount;
    for Index := 1 to Entry.MatchCount do
      ConvertMatch(Driver, Index - 1, Entry.Matches[Index - 1], Entry.MatchTexts[Index - 1]);
    Driver^.Matches[Driver^.MatchCount] := EndOfMatches;
  end;
  CopyMemory(@Driver^.AcpiMethods[0], @Entry.AcpiMethods[0], SizeOf(Driver^.AcpiMethods));
  CopyMemory(@Driver^.AcpiFunctions[0], @Entry.AcpiFunctions[0], SizeOf(Driver^.AcpiFunctions));
  ApplyForcedMode(Driver);
  Driver^.Installed := True;
  ReleaseMutex(IndexLock);
  Error := ErrorNone;
  Result := Driver;
end;

procedure MarkIndexComplete;
begin
  Complete := True;
end;

function DriverIndexIsComplete: Boolean;
begin
  Result := Complete;
end;

function DualModeDriverRunsInUserMode(Name: PChar): Boolean;
var
  Driver: PIndexedDriver;
begin
  AcquireMutex(IndexLock);
  Driver := FindLocked(Name);
  Result := (Driver <> nil) and ((Driver^.Flags and DriverIndexDualMode) <> 0) and
    ((Driver^.Flags and DriverIndexUserMode) <> 0);
  ReleaseMutex(IndexLock);
end;

function SetDriverModeFromText(Text: PChar): Boolean;
var
  Name: array[0..DriverNameLength - 1] of Char;
  Length: LongInt;
  Driver: PIndexedDriver;
  User: Boolean;
begin
  Result := False;
  Length := 0;
  while (Text[Length] <> ':') and (Text[Length] <> #0) and (Length < DriverNameLength - 1) do
  begin
    Name[Length] := Text[Length];
    Inc(Length);
  end;
  Name[Length] := #0;
  if Text[Length] <> ':' then
    Exit;
  if TextIsEqual(@Text[Length + 1], 'user') then
    User := True
  else if TextIsEqual(@Text[Length + 1], 'kernel') then
    User := False
  else
    Exit;
  AcquireMutex(IndexLock);
  Driver := FindLocked(@Name[0]);
  if (Driver <> nil) and ((Driver^.Flags and DriverIndexDualMode) <> 0) then
  begin
    if User then
      Driver^.Flags := Driver^.Flags or DriverIndexUserMode
    else
      Driver^.Flags := Driver^.Flags and not DriverIndexUserMode;
    Driver^.ModeSetWhileRunning := True;
    Driver^.ModeForced := False;
    Result := True;
  end;
  ReleaseMutex(IndexLock);
  if Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWrite(@Name[0]);
    if User then
      DebugWriteLine(' runs in user mode for devices bound from now on')
    else
      DebugWriteLine(' runs in kernel mode for devices bound from now on');
    DebugEndMessage;
  end;
end;

procedure ListIndexedDrivers(out List: TAbiDriverIndexList);
var
  Index: LongInt;
begin
  FillMemory(@List, SizeOf(List), 0);
  AcquireMutex(IndexLock);
  for Index := 0 to MaximumIndexed - 1 do
    if Indexed[Index].InUse and (List.Count < DriverIndexMaximumListed) then
    begin
      List.Drivers[List.Count].Flags := Indexed[Index].Flags;
      if Indexed[Index].Installed then
        List.Drivers[List.Count].Installed := 1;
      List.Drivers[List.Count].MatchCount := Indexed[Index].MatchCount;
      List.Drivers[List.Count].BoundCount := Indexed[Index].BoundCount;
      CopyText(@List.Drivers[List.Count].Name[0], @Indexed[Index].Name[0], DriverNameLength);
      CopyText(@List.Drivers[List.Count].Version[0], @Indexed[Index].Version[0], DriverVersionLength);
      Inc(List.Count);
    end;
  ReleaseMutex(IndexLock);
  List.Complete := Ord(Complete);
end;

function ParseNumber(Text: PChar; out Value: Int64): Boolean;
var
  Index: LongInt;
  Base: Int64;
  Digit: Int64;
begin
  Value := 0;
  Index := 0;
  Base := 10;
  if (Text[0] = '0') and (Text[1] in ['x', 'X']) then
  begin
    Base := 16;
    Index := 2;
  end;
  Result := Text[Index] <> #0;
  while Text[Index] <> #0 do
  begin
    case Text[Index] of
      '0'..'9': Digit := Ord(Text[Index]) - Ord('0');
      'a'..'f': Digit := Ord(Text[Index]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text[Index]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if (Digit >= Base) or (Index > 17) then
      Exit(False);
    Value := Value * Base + Digit;
    Inc(Index);
  end;
end;

function IndexedConditionHolds(Driver: PIndexedDriver; Index: LongWord; Node: PDeviceNode): Boolean;
var
  Wanted: Int64;
  Have: Int64;
  Text: array[0..DevicePropertyTextLength - 1] of Char;
begin
  if (Index >= DriverIndexMaximumMatches) or (Driver^.PropertyNames[Index][0] = #0) then
    Exit(True);
  if ParseNumber(@Driver^.PropertyValues[Index][0], Wanted) and
     ReadNodeIntegerProperty(Node, @Driver^.PropertyNames[Index][0], Have) then
    Exit(Have = Wanted);
  Result := ReadNodeTextProperty(Node, @Driver^.PropertyNames[Index][0], @Text[0], SizeOf(Text)) and
    TextIsEqual(@Text[0], @Driver^.PropertyValues[Index][0]);
end;

function SetPciPolicy(constref Entry: TAbiDriverServicePciPolicy): Boolean;
var
  Index: LongWord;
  Name: array[0..DriverNameLength - 1] of Char;
begin
  CopyText(@Name[0], @Entry.Name[0], DriverNameLength);
  Name[DriverNameLength - 1] := #0;
  if Name[0] = #0 then
    Exit(False);
  AcquireMutex(IndexLock);
  Result := True;
  for Index := 1 to PciPolicyCount do
    if TextIsEqual(@PciPolicies[Index - 1].Name[0], @Name[0]) then
    begin
      PciPolicies[Index - 1] := Entry;
      PciPolicies[Index - 1].Name[DriverNameLength - 1] := #0;
      ReleaseMutex(IndexLock);
      Exit;
    end;
  if PciPolicyCount < MaximumIndexed then
  begin
    PciPolicies[PciPolicyCount] := Entry;
    PciPolicies[PciPolicyCount].Name[DriverNameLength - 1] := #0;
    Inc(PciPolicyCount);
  end
  else
    Result := False;
  ReleaseMutex(IndexLock);
end;

function FindPciPolicy(DriverName: PChar; out Entry: TAbiDriverServicePciPolicy): Boolean;
var
  Index: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  Result := False;
  AcquireMutex(IndexLock);
  for Index := 1 to PciPolicyCount do
    if TextIsEqual(@PciPolicies[Index - 1].Name[0], DriverName) then
    begin
      Entry := PciPolicies[Index - 1];
      Result := True;
      Break;
    end;
  ReleaseMutex(IndexLock);
end;

end.
