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
  The power supply class (docs/architecture/device-classes.md, "Power
  supplies"; Linux's power_supply class): every battery, mains adapter
  and USB port charging the machine registers a supply on its node, and
  keeps its values up to date (UpdatePowerSupply, from the driver's own
  readings: no firmware code runs on a reader's stack, so nothing here
  calls a driver to read). The class:

  - posts a change event when what power_supply_changed tells about
    changes (presence, online, status, capacity), and tells its
    listeners (the platform's power policy, the lights' charging
    triggers);
  - keeps what clients set (a charge threshold, the charge behaviour)
    and gives it to the driver again after a restart;
  - takes extensions (Linux's power_supply_register_extension, as the
    Framework EC's charge control adds its threshold to the ACPI
    battery): their values join every battery's, and setting one of
    their properties goes to them;
  - sums up the system's state from all system supplies
    (GetSystemPowerSummary: on mains or battery, charge, time left).

  Passive level, under the class's mutex.
}
unit Io.PowerSupplies;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices,
  Io.PowerSupplyProperties;

const
  MaximumPowerSupplies = 16;
  MaximumPowerSupplyExtensions = 4;

type
  PPowerSupply = ^TPowerSupply;
  { Sets writable Prop to Value: 0 or an Error* code. Passive level. }
  TPowerSupplySetter = function(Supply: PPowerSupply; Prop: TPowerSupplyProperty; Value: Int64): LongInt;

  TPowerSupplyDescription = record
    Name: PChar;
    SupplyType: LongWord;
    Writable: TPowerSupplyPropertySet;
    Setter: TPowerSupplySetter;
    Context: Pointer;
  end;

  TPowerSupply = record
    Device: PClassDevice;
    Reading: TPowerSupplyReading;
    Writable: TPowerSupplyPropertySet;
    Setter: TPowerSupplySetter;
    Context: Pointer;
    { What clients set, given again to a restarted driver. }
    Wanted: TPowerSupplyPropertySet;
    WantedValues: array[TPowerSupplyProperty] of Int64;
  end;

  PPowerSupplyExtension = ^TPowerSupplyExtension;
  { Adds the extension's values to a battery's. }
  TPowerSupplyExtensionReader = procedure(Extension: PPowerSupplyExtension; var Values: TPowerSupplyValues);
  TPowerSupplyExtensionSetter = function(Extension: PPowerSupplyExtension; Prop: TPowerSupplyProperty;
    Value: Int64): LongInt;
  { Whether an extension applies to battery SupplyName (Linux's
    battery hook add_battery declining one). Under the class's lock:
    no waiting. }
  TPowerSupplyExtensionFilter = function(Extension: PPowerSupplyExtension; SupplyName: PChar): Boolean;

  TPowerSupplyExtension = record
    Name: PChar;
    Writable: TPowerSupplyPropertySet;
    Read: TPowerSupplyExtensionReader;
    Setter: TPowerSupplyExtensionSetter;
    Context: Pointer;
    { nil: every battery. }
    Accepts: TPowerSupplyExtensionFilter;
  end;

  { A supply changed notably (Supply nil: one went or came). }
  TPowerSupplyListener = procedure(Supply: PPowerSupply);

function RegisterPowerSupply(Node: PDeviceNode; constref Description: TPowerSupplyDescription): PPowerSupply;
procedure UnregisterPowerSupply(Supply: PPowerSupply);
{ The driver's reading: the supply's values now. }
procedure UpdatePowerSupply(Supply: PPowerSupply; constref Values: TPowerSupplyValues);
procedure RegisterPowerSupplyExtension(Extension: PPowerSupplyExtension);
procedure UnregisterPowerSupplyExtension(Extension: PPowerSupplyExtension);
procedure AddPowerSupplyListener(Listener: TPowerSupplyListener);
{ After it returns Listener is not called again (a module's stop). }
procedure RemovePowerSupplyListener(Listener: TPowerSupplyListener);
{ The supplies' readings (extensions applied), at most Capacity. }
function CopyPowerSupplyReadings(Readings: PPowerSupplyReading; Names: PPowerSupplyText; Capacity: LongInt): LongInt;
procedure GetSystemPowerSummary(out Summary: TSystemPowerSummary);
function PowerSupplyName(Supply: PPowerSupply): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.ClassAttributes;

const
  MaximumListeners = 6;

var
  Lock: TMutex;
  LockReady: Boolean = False;
  Supplies: array[0..MaximumPowerSupplies - 1] of PPowerSupply;
  SupplyCount: LongInt;
  Extensions: array[0..MaximumPowerSupplyExtensions - 1] of PPowerSupplyExtension;
  ExtensionCount: LongInt;
  Listeners: array[0..MaximumListeners - 1] of TPowerSupplyListener;
  ListenerCount: LongInt;
  Routines: TClassDeviceRoutines;

procedure EnsureLock;
begin
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
end;

function PowerSupplyName(Supply: PPowerSupply): PChar;
begin
  if (Supply = nil) or (Supply^.Device = nil) then
    Result := ''
  else
    Result := @Supply^.Device^.Name[0];
end;

function ExtensionApplies(Extension: PPowerSupplyExtension; Supply: PPowerSupply): Boolean;
begin
  Result := not Assigned(Extension^.Accepts) or Extension^.Accepts(Extension, PowerSupplyName(Supply));
end;

{ Under the lock: Supply's reading with the extensions' values. }
procedure ExtendedReading(Supply: PPowerSupply; out Reading: TPowerSupplyReading;
  out Writable: TPowerSupplyPropertySet);
var
  Index: LongInt;
begin
  Reading := Supply^.Reading;
  Writable := Supply^.Writable;
  if Reading.SupplyType <> PowerSupplyTypeBattery then
    Exit;
  for Index := 0 to ExtensionCount - 1 do
  begin
    if not ExtensionApplies(Extensions[Index], Supply) then
      Continue;
    if Assigned(Extensions[Index]^.Read) then
      Extensions[Index]^.Read(Extensions[Index], Reading.Values);
    Writable := Writable + Extensions[Index]^.Writable;
  end;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Reading: TPowerSupplyReading;
  Writable: TPowerSupplyPropertySet;
begin
  AcquireMutex(Lock);
  ExtendedReading(PPowerSupply(Device^.ClassData), Reading, Writable);
  ReleaseMutex(Lock);
  DescribePowerSupply(Reading, Writable, List);
end;

function PropertyNamed(Name: PChar; out Prop: TPowerSupplyProperty): Boolean;
var
  Candidate: TPowerSupplyProperty;
begin
  for Candidate := Low(TPowerSupplyProperty) to High(TPowerSupplyProperty) do
    if TextIsEqual(Name, PowerPropertyName(Candidate)) then
    begin
      Prop := Candidate;
      Exit(True);
    end;
  Result := False;
end;

{ Gives Prop to whoever takes it: an extension, else the driver. }
function SetSupplyProperty(Supply: PPowerSupply; Prop: TPowerSupplyProperty; Value: Int64): LongInt;
var
  Index: LongInt;
  Extension: PPowerSupplyExtension;
begin
  Extension := nil;
  AcquireMutex(Lock);
  if Supply^.Reading.SupplyType = PowerSupplyTypeBattery then
    for Index := 0 to ExtensionCount - 1 do
      if (Prop in Extensions[Index]^.Writable) and ExtensionApplies(Extensions[Index], Supply) then
        Extension := Extensions[Index];
  ReleaseMutex(Lock);
  if Extension <> nil then
    Exit(Extension^.Setter(Extension, Prop, Value));
  if (Prop in Supply^.Writable) and Assigned(Supply^.Setter) then
    Result := Supply^.Setter(Supply, Prop, Value)
  else
    Result := ErrorNotPermitted;
end;

function Store(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Supply: PPowerSupply;
  Prop: TPowerSupplyProperty;
  Value: Int64;
  Copy: array[0..ClassAttributeNameLength] of Char;
begin
  Supply := PPowerSupply(Device^.ClassData);
  CopyMemory(@Copy[0], @Attribute.Name[0], ClassAttributeNameLength);
  Copy[ClassAttributeNameLength] := #0;
  if not PropertyNamed(@Copy[0], Prop) then
    Exit(ErrorNotFound);
  Value := Attribute.Value;
  if Prop = PowerChargeBehaviour then
  begin
    if Attribute.Kind = ClassAttributeKindText then
      Value := PowerSupplyBehaviourOf(@Attribute.Text[0]);
    if Value < 0 then
      Exit(ErrorInvalidArgument);
  end
  else if (Prop in [PowerChargeControlStartThreshold, PowerChargeControlEndThreshold]) and
          ((Value < 0) or (Value > 100)) then
    Exit(ErrorInvalidArgument);
  Include(Supply^.Wanted, Prop);
  Supply^.WantedValues[Prop] := Value;
  { Held: kept for the driver that claims it back. }
  if ClassDeviceIsHeld(Device) then
    Exit(ErrorNone);
  Result := SetSupplyProperty(Supply, Prop, Value);
end;

procedure Replay(Device: PClassDevice);
var
  Supply: PPowerSupply;
  Prop: TPowerSupplyProperty;
begin
  Supply := PPowerSupply(Device^.ClassData);
  for Prop := Low(TPowerSupplyProperty) to High(TPowerSupplyProperty) do
    if (Prop in Supply^.Wanted) and (Prop in Supply^.Writable) and Assigned(Supply^.Setter) then
      Supply^.Setter(Supply, Prop, Supply^.WantedValues[Prop]);
end;

procedure Release(Device: PClassDevice);
begin
  FreeKernelMemory(Device^.ClassData);
end;

procedure TellListeners(Supply: PPowerSupply);
var
  Index, Count: LongInt;
  Copy: array[0..MaximumListeners - 1] of TPowerSupplyListener;
begin
  { Called outside the lock: a listener reads the supplies. }
  AcquireMutex(Lock);
  Count := ListenerCount;
  for Index := 0 to Count - 1 do
    Copy[Index] := Listeners[Index];
  ReleaseMutex(Lock);
  for Index := 0 to Count - 1 do
    Copy[Index](Supply);
end;

function RegisterPowerSupply(Node: PDeviceNode; constref Description: TPowerSupplyDescription): PPowerSupply;
var
  Fresh: PPowerSupply;
  Device: PClassDevice;
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  EnsureLock;
  Routines.Describe := @Describe;
  Routines.Store := @Store;
  Routines.Replay := @Replay;
  Routines.Release := @Release;
  { The class's record is the kernel's: it outlives a driver's stop. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateKernelMemory(SizeOf(TPowerSupply));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit(nil);
  ZeroMemory(Fresh, SizeOf(TPowerSupply));
  Fresh^.Reading.SupplyType := Description.SupplyType;
  Fresh^.Writable := Description.Writable;
  Fresh^.Setter := Description.Setter;
  Fresh^.Context := Description.Context;
  Device := RegisterClassDevice(Node, DeviceClassPowerSupply, Description.Name,
    PowerSupplyTypeText(Description.SupplyType), @Routines, Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit(nil);
  end;
  Result := PPowerSupply(Device^.ClassData);
  AcquireMutex(Lock);
  if Claimed then
  begin
    { Kept: its values and what was set; the new driver's routines. }
    Result^.Writable := Description.Writable;
    Result^.Setter := Description.Setter;
    Result^.Context := Description.Context;
    Result^.Reading.SupplyType := Description.SupplyType;
  end;
  Result^.Device := Device;
  if SupplyCount < MaximumPowerSupplies then
  begin
    Supplies[SupplyCount] := Result;
    Inc(SupplyCount);
  end;
  ReleaseMutex(Lock);
  if Claimed then
  begin
    FreeKernelMemory(Fresh);
    { Registered after the claim's replay ran without the routines. }
    Replay(Device);
  end;
  TellListeners(nil);
end;

procedure UnregisterPowerSupply(Supply: PPowerSupply);
var
  Index: LongInt;
  Last: LongInt;
begin
  if Supply = nil then
    Exit;
  AcquireMutex(Lock);
  for Index := SupplyCount - 1 downto 0 do
    if Supplies[Index] = Supply then
    begin
      for Last := Index to SupplyCount - 2 do
        Supplies[Last] := Supplies[Last + 1];
      Dec(SupplyCount);
    end;
  Supply^.Setter := nil;
  ReleaseMutex(Lock);
  UnregisterClassDevice(Supply^.Device);
  TellListeners(nil);
end;

procedure UpdatePowerSupply(Supply: PPowerSupply; constref Values: TPowerSupplyValues);
var
  Text: array[0..DeviceEventTextLength - 1] of Char;
  Notable: Boolean;
begin
  if Supply = nil then
    Exit;
  AcquireMutex(Lock);
  Notable := PowerSupplyChangeIsNotable(Supply^.Reading.Values, Values, @Text[0], SizeOf(Text));
  Supply^.Reading.Values := Values;
  ReleaseMutex(Lock);
  if Notable then
  begin
    NoteClassDeviceChanged(Supply^.Device, @Text[0]);
    TellListeners(Supply);
  end;
end;

procedure RegisterPowerSupplyExtension(Extension: PPowerSupplyExtension);
begin
  EnsureLock;
  AcquireMutex(Lock);
  if ExtensionCount < MaximumPowerSupplyExtensions then
  begin
    Extensions[ExtensionCount] := Extension;
    Inc(ExtensionCount);
  end;
  ReleaseMutex(Lock);
end;

procedure UnregisterPowerSupplyExtension(Extension: PPowerSupplyExtension);
var
  Index: LongInt;
  Last: LongInt;
begin
  EnsureLock;
  AcquireMutex(Lock);
  for Index := ExtensionCount - 1 downto 0 do
    if Extensions[Index] = Extension then
    begin
      for Last := Index to ExtensionCount - 2 do
        Extensions[Last] := Extensions[Last + 1];
      Dec(ExtensionCount);
    end;
  ReleaseMutex(Lock);
end;

procedure AddPowerSupplyListener(Listener: TPowerSupplyListener);
begin
  EnsureLock;
  AcquireMutex(Lock);
  if ListenerCount < MaximumListeners then
  begin
    Listeners[ListenerCount] := Listener;
    Inc(ListenerCount);
  end;
  ReleaseMutex(Lock);
end;

procedure RemovePowerSupplyListener(Listener: TPowerSupplyListener);
var
  Index, Last: LongInt;
begin
  EnsureLock;
  AcquireMutex(Lock);
  for Index := ListenerCount - 1 downto 0 do
    if Listeners[Index] = Listener then
    begin
      for Last := Index to ListenerCount - 2 do
        Listeners[Last] := Listeners[Last + 1];
      Dec(ListenerCount);
    end;
  ReleaseMutex(Lock);
end;

function CopyPowerSupplyReadings(Readings: PPowerSupplyReading; Names: PPowerSupplyText; Capacity: LongInt): LongInt;
var
  Index: LongInt;
  Writable: TPowerSupplyPropertySet;
begin
  Result := 0;
  EnsureLock;
  AcquireMutex(Lock);
  for Index := 0 to SupplyCount - 1 do
    if Result < Capacity then
    begin
      ExtendedReading(Supplies[Index], Readings[Result], Writable);
      if Names <> nil then
        CopyText(@Names[Result][0], PowerSupplyName(Supplies[Index]), PowerSupplyTextLength);
      Inc(Result);
    end;
  ReleaseMutex(Lock);
end;

procedure GetSystemPowerSummary(out Summary: TSystemPowerSummary);
var
  Readings: array[0..MaximumPowerSupplies - 1] of TPowerSupplyReading;
  Count: LongInt;
begin
  Count := CopyPowerSupplyReadings(@Readings[0], nil, MaximumPowerSupplies);
  SummarizeSystemPower(@Readings[0], Count, Summary);
end;

end.
