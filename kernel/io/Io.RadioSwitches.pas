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
  Radio switches with Linux's rfkill semantics (net/rfkill/core.c,
  include/uapi/linux/rfkill.h): every radio (a Wi-Fi adapter's, the
  Bluetooth controller's) is a switch of a type (wlan, bluetooth, ...)
  with a soft block (software turned it off; root sets it) and a hard
  block (a switch or the platform turned it off; only the driver says).
  The radio is on only while neither is set. Each switch is a class
  device named rfkillN with Linux's attributes: name (the radio's own,
  "phy0", "hci0"), type, index, soft, hard, state (0 soft blocked,
  1 unblocked, 2 hard blocked), hard_block_reasons and persistent.

  Soft blocks are anyone's to set (as /dev/rfkill is the seat user's
  through udev's uaccess); hard blocks only the driver's.

  The blocks per type and for all (rfkill's RFKILL_OP_CHANGE_ALL,
  "rfkill block wifi", airplane mode): the control device "rfkill"
  holds the type's state (rfkill_global_states), and a switch
  registered later starts with it. Setting a type sets each of its
  switches. The rfkill-any and rfkill-none light triggers follow (any
  radio on; none on).

  Soft blocks go to the radio's stack through its setter (passive level;
  it may wait); a stack that turns its radio off or on itself tells the
  class (NoteRadioSwitchSoft), and a driver its hard block
  (SetRadioSwitchHardBlocked), from a thread (not a deferred call).
}
unit Io.RadioSwitches;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices;

const
  { Linux's enum rfkill_type. }
  RadioTypeAll = 0;
  RadioTypeWlan = 1;
  RadioTypeBluetooth = 2;
  RadioTypeUwb = 3;
  RadioTypeWimax = 4;
  RadioTypeWwan = 5;
  RadioTypeGps = 6;
  RadioTypeFm = 7;
  RadioTypeNfc = 8;
  RadioTypeCount = 9;
  { enum rfkill_hard_block_reasons. }
  HardBlockSignal = 1;
  HardBlockNotOwner = 2;

type
  { Blocked: the radio turned off (True) or on again; 0 or an Error* code. }
  TRadioSwitchSetter = function(Context: Pointer; Blocked: Boolean): LongInt;

  PRadioSwitch = ^TRadioSwitch;
  TRadioSwitch = record
    Device: PClassDevice;
    RadioType: LongWord;
    Index: LongWord;
    Name: array[0..23] of Char;
    SoftBlocked: Boolean;
    HardReasons: LongWord;
    Persistent: Boolean;
    Setter: TRadioSwitchSetter;
    Context: Pointer;
  end;

{ Registers a radio; SoftBlocked comes back as the state it should start
  in (its type's, unless Persistent: then the radio's own stays). The
  caller turns the radio off if it says so. }
function RegisterRadioSwitch(Node: PDeviceNode; Name: PChar; RadioType: LongWord; Persistent: Boolean;
  Setter: TRadioSwitchSetter; Context: Pointer; var SoftBlocked: Boolean): PRadioSwitch;
procedure UnregisterRadioSwitch(Switch: PRadioSwitch);
procedure NoteRadioSwitchSoft(Switch: PRadioSwitch; Blocked: Boolean);
procedure SetRadioSwitchHardBlocked(Switch: PRadioSwitch; Reasons: LongWord);
function RadioSwitchIsBlocked(Switch: PRadioSwitch): Boolean;
{ Soft blocks every switch of RadioType (RadioTypeAll: every switch) and
  keeps it as the type's state; 0 or the first error. }
function SetRadioTypeBlocked(RadioType: LongWord; Blocked: Boolean): LongInt;
function RadioTypeName(RadioType: LongWord): PChar;
{ The type named Name (rfkill's "wlan", "wifi", "bluetooth", "all"...); -1 none. }
function RadioTypeOf(Name: PChar): LongInt;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes,
  Io.Lights;

const
  MaximumSwitches = 16;
  TypeNames: array[0..RadioTypeCount - 1] of PChar = ('all', 'wlan', 'bluetooth', 'uwb', 'wimax', 'wwan', 'gps',
    'fm', 'nfc');

var
  Lock: TMutex;
  { Held while setters run: one type change at a time. }
  ChangeLock: TMutex;
  Ready: Boolean;
  Switches: array[0..MaximumSwitches - 1] of PRadioSwitch;
  TypeBlocked: array[0..RadioTypeCount - 1] of Boolean;
  NextIndex: LongWord;
  Routines: TClassDeviceRoutines;
  ControlRoutines: TClassDeviceRoutines;
  ControlDevice: PClassDevice;

function RadioTypeName(RadioType: LongWord): PChar;
begin
  if RadioType < RadioTypeCount then
    Result := TypeNames[RadioType]
  else
    Result := 'unknown';
end;

function RadioTypeOf(Name: PChar): LongInt;
var
  Index: LongInt;
begin
  { rfkill(8)'s words for them too. }
  if TextIsEqual(Name, 'wifi') then
    Exit(RadioTypeWlan);
  if TextIsEqual(Name, 'ultrawideband') then
    Exit(RadioTypeUwb);
  if TextIsEqual(Name, 'gsm') or TextIsEqual(Name, 'wan') then
    Exit(RadioTypeWwan);
  for Index := 0 to RadioTypeCount - 1 do
    if TextIsEqual(Name, TypeNames[Index]) then
      Exit(Index);
  Result := -1;
end;

function RadioSwitchIsBlocked(Switch: PRadioSwitch): Boolean;
begin
  Result := (Switch <> nil) and (Switch^.SoftBlocked or (Switch^.HardReasons <> 0));
end;

{ The rfkill-any and rfkill-none triggers (rfkill_any_led_trigger_event). }
procedure UpdateTriggers;
var
  Index: LongInt;
  AnyOn: Boolean;
  AnySwitch: Boolean;
begin
  AnyOn := False;
  AnySwitch := False;
  AcquireMutex(Lock);
  for Index := 0 to MaximumSwitches - 1 do
    if Switches[Index] <> nil then
    begin
      AnySwitch := True;
      if not RadioSwitchIsBlocked(Switches[Index]) then
        AnyOn := True;
    end;
  ReleaseMutex(Lock);
  SetLightTriggerState('rfkill-any', AnyOn);
  SetLightTriggerState('rfkill-none', AnySwitch and not AnyOn);
end;

function StateOf(Switch: PRadioSwitch): LongInt;
begin
  { RFKILL_STATE_*: hard wins. }
  if Switch^.HardReasons <> 0 then
    Result := 2
  else if Switch^.SoftBlocked then
    Result := 0
  else
    Result := 1;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TRadioSwitch;
begin
  AcquireMutex(Lock);
  Copy := PRadioSwitch(Device^.ClassData)^;
  ReleaseMutex(Lock);
  AddTextAttribute(List, 'name', @Copy.Name[0]);
  AddTextAttribute(List, 'type', RadioTypeName(Copy.RadioType));
  AddIntegerAttribute(List, 'index', Copy.Index);
  { /dev/rfkill is the seat's user's (udev's uaccess): anyone sets the
    soft blocks. }
  AddIntegerAttribute(List, 'soft', Ord(Copy.SoftBlocked), ClassAttributeWritable or ClassAttributeAnyoneWrites);
  AddIntegerAttribute(List, 'hard', Ord(Copy.HardReasons <> 0));
  AddIntegerAttribute(List, 'state', StateOf(@Copy), ClassAttributeWritable or ClassAttributeAnyoneWrites);
  AddIntegerAttribute(List, 'hard_block_reasons', Copy.HardReasons);
  AddIntegerAttribute(List, 'persistent', Ord(Copy.Persistent));
end;

function SetSoft(Switch: PRadioSwitch; Blocked: Boolean): LongInt;
begin
  Result := ErrorNone;
  if Assigned(Switch^.Setter) then
    Result := Switch^.Setter(Switch^.Context, Blocked);
  if Result <> ErrorNone then
    Exit;
  AcquireMutex(Lock);
  Switch^.SoftBlocked := Blocked;
  ReleaseMutex(Lock);
  NoteClassDeviceChanged(Switch^.Device, 'soft');
  UpdateTriggers;
end;

function Store(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Blocked: Boolean;
begin
  if AttributeIs(Attribute, 'soft') and (Attribute.Value >= 0) and (Attribute.Value <= 1) then
    Blocked := Attribute.Value = 1
  else if AttributeIs(Attribute, 'state') and (Attribute.Value >= 0) and (Attribute.Value <= 1) then
    { rfkill_state_store: only RFKILL_STATE_SOFT_BLOCKED and UNBLOCKED. }
    Blocked := Attribute.Value = 0
  else if AttributeIs(Attribute, 'soft') or AttributeIs(Attribute, 'state') then
    Exit(ErrorInvalidArgument)
  else
    Exit(ErrorNotFound);
  AcquireMutex(ChangeLock);
  Result := SetSoft(PRadioSwitch(Device^.ClassData), Blocked);
  ReleaseMutex(ChangeLock);
end;

procedure Release(Device: PClassDevice);
begin
  FreeKernelMemory(Device^.ClassData);
end;

{ The control device: each type's state (block/unblock all of it). }
procedure DescribeControl(Device: PClassDevice; var List: TClassAttributeList);
var
  Index: LongInt;
  Name: array[0..ClassAttributeNameLength - 1] of Char;
begin
  for Index := 0 to RadioTypeCount - 1 do
  begin
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), TypeNames[Index]);
    AppendText(@Name[0], SizeOf(Name), '_soft');
    AddIntegerAttribute(List, @Name[0], Ord(TypeBlocked[Index]), ClassAttributeWritable or ClassAttributeAnyoneWrites);
  end;
end;

function StoreControl(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Index: LongInt;
  Name: array[0..ClassAttributeNameLength - 1] of Char;
begin
  if (Attribute.Value < 0) or (Attribute.Value > 1) then
    Exit(ErrorInvalidArgument);
  for Index := 0 to RadioTypeCount - 1 do
  begin
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), TypeNames[Index]);
    AppendText(@Name[0], SizeOf(Name), '_soft');
    if AttributeIs(Attribute, @Name[0]) then
      Exit(SetRadioTypeBlocked(Index, Attribute.Value = 1));
  end;
  Result := ErrorNotFound;
end;

procedure EnsureReady;
var
  Claimed: Boolean;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  InitializeMutex(ChangeLock);
  Routines.Describe := @Describe;
  Routines.Store := @Store;
  Routines.Release := @Release;
  ControlRoutines.Describe := @DescribeControl;
  ControlRoutines.Store := @StoreControl;
  Ready := True;
  ControlDevice := RegisterClassDevice(nil, DeviceClassRadioSwitch, 'rfkill', 'control', @ControlRoutines, nil,
    Claimed);
end;

function RegisterRadioSwitch(Node: PDeviceNode; Name: PChar; RadioType: LongWord; Persistent: Boolean;
  Setter: TRadioSwitchSetter; Context: Pointer; var SoftBlocked: Boolean): PRadioSwitch;
var
  Fresh: PRadioSwitch;
  Device: PClassDevice;
  Claimed: Boolean;
  DeviceName: array[0..ClassDeviceNameLength - 1] of Char;
  PreviousOwner: TLedgerOwner;
  Slot: LongInt;
begin
  Result := nil;
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateZeroedKernelMemory(SizeOf(TRadioSwitch));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit;
  CopyText(@Fresh^.Name[0], Name, SizeOf(Fresh^.Name));
  Fresh^.RadioType := RadioType;
  Fresh^.Persistent := Persistent;
  Fresh^.Setter := Setter;
  Fresh^.Context := Context;
  if not Persistent and (RadioType < RadioTypeCount) then
    SoftBlocked := TypeBlocked[RadioType] or TypeBlocked[RadioTypeAll];
  Fresh^.SoftBlocked := SoftBlocked;
  AcquireMutex(Lock);
  Fresh^.Index := NextIndex;
  Inc(NextIndex);
  ReleaseMutex(Lock);
  { rfkill%d by the switch's index, as rfkill_register names them. }
  DeviceName[0] := #0;
  AppendText(@DeviceName[0], SizeOf(DeviceName), 'rfkill');
  AppendDecimalText(@DeviceName[0], SizeOf(DeviceName), Fresh^.Index);
  Device := RegisterClassDevice(Node, DeviceClassRadioSwitch, @DeviceName[0], RadioTypeName(RadioType), @Routines,
    Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit;
  end;
  Result := PRadioSwitch(Device^.ClassData);
  AcquireMutex(Lock);
  Result^.Device := Device;
  for Slot := 0 to MaximumSwitches - 1 do
    if Switches[Slot] = nil then
    begin
      Switches[Slot] := Result;
      Break;
    end;
  ReleaseMutex(Lock);
  UpdateTriggers;
end;

procedure UnregisterRadioSwitch(Switch: PRadioSwitch);
var
  Slot: LongInt;
begin
  if Switch = nil then
    Exit;
  AcquireMutex(ChangeLock);
  AcquireMutex(Lock);
  for Slot := 0 to MaximumSwitches - 1 do
    if Switches[Slot] = Switch then
      Switches[Slot] := nil;
  Switch^.Setter := nil;
  ReleaseMutex(Lock);
  ReleaseMutex(ChangeLock);
  UnregisterClassDevice(Switch^.Device);
  UpdateTriggers;
end;

procedure NoteRadioSwitchSoft(Switch: PRadioSwitch; Blocked: Boolean);
begin
  if (Switch = nil) or (Switch^.SoftBlocked = Blocked) then
    Exit;
  AcquireMutex(Lock);
  Switch^.SoftBlocked := Blocked;
  ReleaseMutex(Lock);
  NoteClassDeviceChanged(Switch^.Device, 'soft');
  UpdateTriggers;
end;

procedure SetRadioSwitchHardBlocked(Switch: PRadioSwitch; Reasons: LongWord);
begin
  if (Switch = nil) or (Switch^.HardReasons = Reasons) then
    Exit;
  AcquireMutex(Lock);
  Switch^.HardReasons := Reasons;
  ReleaseMutex(Lock);
  NoteClassDeviceChanged(Switch^.Device, 'hard');
  UpdateTriggers;
end;

function SetRadioTypeBlocked(RadioType: LongWord; Blocked: Boolean): LongInt;
var
  Slot: LongInt;
  Each: array[0..MaximumSwitches - 1] of PRadioSwitch;
  Count: LongInt;
  Error: LongInt;
  Index: LongInt;
begin
  if RadioType >= RadioTypeCount then
    Exit(ErrorInvalidArgument);
  EnsureReady;
  Result := ErrorNone;
  AcquireMutex(ChangeLock);
  AcquireMutex(Lock);
  { rfkill_switch_all: the type's state for switches to come too; all
    sets every type's. }
  if RadioType = RadioTypeAll then
    for Index := 0 to RadioTypeCount - 1 do
      TypeBlocked[Index] := Blocked
  else
    TypeBlocked[RadioType] := Blocked;
  Count := 0;
  for Slot := 0 to MaximumSwitches - 1 do
    if (Switches[Slot] <> nil) and ((RadioType = RadioTypeAll) or (Switches[Slot]^.RadioType = RadioType)) then
    begin
      Each[Count] := Switches[Slot];
      Inc(Count);
    end;
  ReleaseMutex(Lock);
  for Slot := 0 to Count - 1 do
  begin
    Error := SetSoft(Each[Slot], Blocked);
    if (Error <> ErrorNone) and (Result = ErrorNone) then
      Result := Error;
  end;
  ReleaseMutex(ChangeLock);
  if ControlDevice <> nil then
    NoteClassDeviceChanged(ControlDevice, 'type state');
end;

end.
