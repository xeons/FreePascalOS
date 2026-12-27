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
  ACPI device power (migration phase 4a;
  docs/architecture/driver-framework-runtime-power.md): a device
  node's D-states through its _PSx methods and the power resources its
  _PRx lists name, the power resources counted by every device that
  uses them, and wake arming through _PRW's resources and _DSW or _PSW.
  As Linux's drivers/acpi/device_pm.c (acpi_device_set_power,
  acpi_dev_pm_get_state, acpi_pm_device_sleep_state, acpi_bus_init_power,
  __acpi_device_wakeup_enable), drivers/acpi/power.c (acpi_power_on,
  acpi_power_off, acpi_power_transition, acpi_enable_wakeup_device_power,
  acpi_device_sleep_wake) and drivers/acpi/scan.c
  (acpi_bus_get_power_flags, acpi_bus_init_power_state).

  A device's facts are gathered the first time it is asked about
  (Linux: at the namespace scan) and its state initialized then
  (acpi_bus_init_power: the resources of the state it is in counted);
  every PCI function's companion is asked about as it is attached
  (Io.PciPower.PreparePciCompanionPower), and every ACPI platform
  device whose _PR0 names resources once the namespace is loaded
  (InitializeAcpiPlatformDevicePower), so the resources the devices
  share are counted from boot.
  Power resources are counted only by the devices this unit manages:
  Firmware.AcpiFans and system sleep's wake arming (Io.AcpiWake) turn
  theirs on and off themselves, as before; unused resources are never
  turned off at boot (Linux's acpi_turn_off_unused_power_resources),
  which keeps more on than Linux.

  Wake: the GPEs that have methods stay enabled at runtime
  (Io.AcpiEvents), so arming is the device's side only: its _PRW power
  resources on and _DSW(1, 0, 3) (or _PSW(1)); the GPE's method's
  Notify(device, 2) reaches the device's runtime power (Io.PciPower,
  Io.RuntimePower) as a resume request.

  Passive level, from the runtime power thread or system sleep; one
  mutex orders the callers, the interpreter's lock is taken inside it.
}
unit Io.AcpiDevicePower;

{$mode objfpc}

interface

const
  AcpiStateD0 = 0;
  AcpiStateD1 = 1;
  AcpiStateD2 = 2;
  AcpiStateD3Hot = 3;
  AcpiStateD3Cold = 4;
  { ACPI_STATE_UNKNOWN, ACPI_D_STATE_INVALID. }
  AcpiStateUnknown = $FF;
  AcpiStateInvalid = 5;

{ acpi_device_power_manageable: _PS0 or _PR0. }
function AcpiDevicePowerManageable(Node: Pointer): Boolean;
{ The state's flags.valid. }
function AcpiDeviceStateValid(Node: Pointer; State: Byte): Boolean;
{ power.flags.power_resources: _PR0 names power resources. }
function AcpiDeviceUsesPowerResources(Node: Pointer): Boolean;
{ The state as this unit set it (initialized on first use). }
function AcpiDevicePowerState(Node: Pointer): Byte;
{ acpi_device_set_power; False if the state is not valid or the
  methods failed. }
function SetAcpiDevicePower(Node: Pointer; State: Byte): Boolean;
{ acpi_pm_device_sleep_state for S0 (runtime): the deepest valid
  state no deeper than DeepestAllowed, _S0W's limit when the device
  wakes the system through _PRW. AcpiStateUnknown on errors. }
function ChooseAcpiDeviceState(Node: Pointer; DeepestAllowed: Byte): Byte;
{ _PRW gives a wake event (acpi_device_can_wakeup). }
function AcpiDeviceCanWake(Node: Pointer): Boolean;
{ _S0W's answer, AcpiStateUnknown without one (acpi_dev_power_state_for_wake). }
function AcpiDeviceWakeState(Node: Pointer): Byte;
{ acpi_pm_set_device_wakeup for S0: counted, the _PRW power resources
  on and _DSW or _PSW told on the first enable, off on the last. }
function SetAcpiDeviceWake(Node: Pointer; Enable: Boolean): Boolean;
{ Has a method (acpi_has_method). }
function AcpiDeviceHasMethod(Node: Pointer; Name: PChar): Boolean;
{ Evaluates Node's method Name with no arguments (a reset's _RST);
  False if it has none or it failed. Passive level, a large stack. }
function RunAcpiDeviceMethod(Node: Pointer; Name: PChar): Boolean;
{ The text of a state ("D3cold"). }
function AcpiStateName(State: Byte): PChar;
{ How many power resources are known and how many are on now. }
procedure CountAcpiPowerResources(out Known, TurnedOn: LongInt);
{ Once the namespace is loaded: every ACPI platform device whose _PR0
  names power resources initialized (acpi_bus_attach's
  acpi_bus_init_power: the resources of the state it is in counted), so
  a resource it shares with a managed device (an I2C controller and the
  touchpad below it) is not turned off under it. }
procedure InitializeAcpiPlatformDevicePower;

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Io.AcpiNamespace,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk,
  Io.PlatformDevices;

const
  { Every PCI function's companion is counted from boot (Io.PciPower),
    and every ACPI platform device with power resources (its load). }
  MaximumDevices = 256;
  MaximumResources = 64;
  MaximumListed = 8;
  ResourceStateOff = 0;
  ResourceStateOn = 1;
  ResourceStateUnknown = $FF;

type
  TResourceList = record
    Count: LongInt;
    Items: array[0..MaximumListed - 1] of LongInt;
  end;

  TPowerResource = record
    Node: PAmlNode;
    ReferenceCount: LongInt;
    State: Byte;
  end;

  TDevicePower = record
    Node: PAmlNode;
    Manageable: Boolean;
    UsesResources: Boolean;
    ExplicitGet: Boolean;
    Valid: array[AcpiStateD0..AcpiStateD3Cold] of Boolean;
    ExplicitSet: array[AcpiStateD0..AcpiStateD3Hot] of Boolean;
    Resources: array[AcpiStateD0..AcpiStateD3Hot] of TResourceList;
    State: Byte;
    WakeValid: Boolean;
    WakeResources: TResourceList;
    WakePrepareCount: LongInt;
    WakeEnableCount: LongInt;
  end;
  PDevicePower = ^TDevicePower;

var
  Lock: TMutex;
  LockReady: Boolean;
  Devices: array[0..MaximumDevices - 1] of TDevicePower;
  DeviceCount: LongInt;
  Resources: array[0..MaximumResources - 1] of TPowerResource;
  ResourceCount: LongInt;

procedure Enter;
begin
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
  AcquireMutex(Lock);
  LockAmlInterpreter;
end;

procedure Leave;
begin
  UnlockAmlInterpreter;
  ReleaseMutex(Lock);
end;

function HasMethod(Node: PAmlNode; Name: PChar): Boolean;
begin
  Result := (Node <> nil) and (FindChild(Node, SegmentOf(Name)) <> nil);
end;

function Run(Node: PAmlNode; Name: PChar; Arguments: PAmlValue; Count: Integer): Boolean;
var
  Value: TAmlValue;
begin
  Result := EvaluatePath(Node, Name, Arguments, Count, Value);
  if Result then
    ReleaseValue(Value);
end;

function ResourceIndexOf(Node: PAmlNode): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to ResourceCount - 1 do
    if Resources[Index].Node = Node then
      Exit(Index);
  if ResourceCount >= MaximumResources then
    Exit(-1);
  Result := ResourceCount;
  Resources[Result].Node := Node;
  Resources[Result].ReferenceCount := 0;
  Resources[Result].State := ResourceStateUnknown;
  Inc(ResourceCount);
end;

{ acpi_extract_power_resources: the package's power resources from
  element Start on. }
procedure ExtractResources(constref Package: TAmlValue; Start: LongWord; var List: TResourceList);
var
  Index: LongWord;
  Resource: PAmlNode;
  Slot: LongInt;
begin
  List.Count := 0;
  if Package.Kind <> AmlPackage then
    Exit;
  Index := Start;
  while (Index < Package.Package^.Count) and (List.Count < MaximumListed) do
  begin
    Resource := ReferencedNode(Package.Package^.Elements[Index]);
    Inc(Index);
    if (Resource = nil) or (Resource^.Kind <> NodePowerResource) then
      Continue;
    Slot := ResourceIndexOf(Resource);
    if Slot >= 0 then
    begin
      List.Items[List.Count] := Slot;
      Inc(List.Count);
    end;
  end;
end;

{ __get_state: _STA's bit 0. }
function ReadResourceState(Index: LongInt): Byte;
var
  Status: QWord;
begin
  if Resources[Index].State = ResourceStateUnknown then
  begin
    if not HasMethod(Resources[Index].Node, '_STA') then
      Exit(ResourceStateUnknown);
    Status := ChildInteger(Resources[Index].Node, '_STA', High(QWord));
    if Status = High(QWord) then
      Exit(ResourceStateUnknown);
    if (Status and 1) <> 0 then
      Resources[Index].State := ResourceStateOn
    else
      Resources[Index].State := ResourceStateOff;
  end;
  Result := Resources[Index].State;
end;

{ acpi_power_on_unlocked, acpi_power_off_unlocked. }
function PowerOn(Index: LongInt): Boolean;
begin
  Result := True;
  Inc(Resources[Index].ReferenceCount);
  if Resources[Index].ReferenceCount > 1 then
    Exit;
  if not Run(Resources[Index].Node, '_ON', nil, 0) then
  begin
    Resources[Index].State := ResourceStateUnknown;
    Dec(Resources[Index].ReferenceCount);
    Exit(False);
  end;
  Resources[Index].State := ResourceStateOn;
end;

function PowerOff(Index: LongInt): Boolean;
begin
  Result := True;
  if Resources[Index].ReferenceCount = 0 then
    Exit;
  Dec(Resources[Index].ReferenceCount);
  if Resources[Index].ReferenceCount > 0 then
    Exit;
  if not Run(Resources[Index].Node, '_OFF', nil, 0) then
  begin
    Resources[Index].State := ResourceStateUnknown;
    Inc(Resources[Index].ReferenceCount);
    Exit(False);
  end;
  Resources[Index].State := ResourceStateOff;
end;

{ acpi_power_on_list, acpi_power_off_list (in reverse), undoing on a
  failure. }
function PowerOnList(constref List: TResourceList): Boolean;
var
  Index: LongInt;
  Back: LongInt;
begin
  for Index := 0 to List.Count - 1 do
    if not PowerOn(List.Items[Index]) then
    begin
      for Back := Index - 1 downto 0 do
        PowerOff(List.Items[Back]);
      Exit(False);
    end;
  Result := True;
end;

function PowerOffList(constref List: TResourceList): Boolean;
var
  Index: LongInt;
  Again: LongInt;
begin
  for Index := List.Count - 1 downto 0 do
    if not PowerOff(List.Items[Index]) then
    begin
      for Again := Index + 1 to List.Count - 1 do
        PowerOn(List.Items[Again]);
      Exit(False);
    end;
  Result := True;
end;

{ The list's state: on if every resource is. }
function ListState(constref List: TResourceList; out State: Byte): Boolean;
var
  Index: LongInt;
  One: Byte;
begin
  State := ResourceStateOff;
  for Index := 0 to List.Count - 1 do
  begin
    One := ReadResourceState(List.Items[Index]);
    if One = ResourceStateUnknown then
      Exit(False);
    State := One;
    if One <> ResourceStateOn then
      Break;
  end;
  Result := True;
end;

{ acpi_device_get_power for a manageable device. }
function ReadDeviceState(Device: PDevicePower; out State: Byte): Boolean;
var
  Level: Byte;
  ListOn: Byte;
  Psc: QWord;
begin
  Result := False;
  State := AcpiStateUnknown;
  if Device^.UsesResources then
  begin
    { acpi_power_get_inferred_state. }
    State := AcpiStateUnknown;
    for Level := AcpiStateD0 to AcpiStateD3Hot do
    begin
      if Device^.Resources[Level].Count = 0 then
        Continue;
      if not ListState(Device^.Resources[Level], ListOn) then
        Exit;
      if ListOn = ResourceStateOn then
      begin
        State := Level;
        Break;
      end;
    end;
    if State = AcpiStateUnknown then
      if Device^.Valid[AcpiStateD3Cold] then
        State := AcpiStateD3Cold
      else
        State := AcpiStateD3Hot;
  end;
  if Device^.ExplicitGet then
  begin
    Psc := ChildInteger(Device^.Node, '_PSC', High(QWord));
    if Psc = High(QWord) then
      Exit;
    if (State <> AcpiStateUnknown) and (Psc > State) and (Psc < AcpiStateD3Cold) then
      State := Byte(Psc)
    else if State = AcpiStateUnknown then
    begin
      if Psc > AcpiStateD2 then
        State := AcpiStateD3Hot
      else
        State := Byte(Psc);
    end;
  end;
  Result := True;
end;

{ acpi_bus_init_power (acpi_device_init_power). }
procedure InitializeDeviceState(Device: PDevicePower);
var
  State: Byte;
begin
  if not ReadDeviceState(Device, State) then
  begin
    Device^.Manageable := False;
    Device^.State := AcpiStateInvalid;
    Exit;
  end;
  if (State < AcpiStateD3Cold) and Device^.UsesResources then
  begin
    { The resources of the state it is in, counted. }
    if not PowerOnList(Device^.Resources[State]) then
    begin
      Device^.Manageable := False;
      Device^.State := AcpiStateInvalid;
      Exit;
    end;
    if (State = AcpiStateD0) and Device^.ExplicitSet[AcpiStateD0] then
      Run(Device^.Node, '_PS0', nil, 0);
  end
  else if State = AcpiStateUnknown then
    { No resources and no _PSC: D0, as the firmware is hoped to have
      left it. }
    State := AcpiStateD0;
  Device^.State := State;
end;

{ acpi_bus_get_power_flags and the _PRW part of acpi_bus_get_wakeup_device_flags. }
function DeviceOf(Node: Pointer): PDevicePower;
var
  Index: LongInt;
  Level: Byte;
  Value: TAmlValue;
  Name: array[0..4] of Char;
  Aml: PAmlNode;
begin
  Result := nil;
  Aml := PAmlNode(Node);
  if (Aml = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index].Node = Aml then
      Exit(@Devices[Index]);
  if DeviceCount >= MaximumDevices then
    Exit;
  Result := @Devices[DeviceCount];
  Inc(DeviceCount);
  ZeroMemory(Result, SizeOf(TDevicePower));
  Result^.Node := Aml;
  Result^.State := AcpiStateUnknown;
  { _PRW (acpi_bus_extract_wakeup_device_power_package). }
  if EvaluateChild(Aml, '_PRW', Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package^.Count >= 2) then
    begin
      Result^.WakeValid := True;
      ExtractResources(Value, 2, Result^.WakeResources);
    end;
    ReleaseValue(Value);
  end;
  if not HasMethod(Aml, '_PS0') and not HasMethod(Aml, '_PR0') then
    Exit;
  Result^.Manageable := True;
  Result^.ExplicitGet := HasMethod(Aml, '_PSC');
  Name[0] := '_';
  Name[4] := #0;
  for Level := AcpiStateD0 to AcpiStateD3Hot do
  begin
    Name[1] := 'P';
    Name[2] := 'R';
    Name[3] := Char(Ord('0') + Level);
    Result^.Resources[Level].Count := 0;
    if EvaluateChild(Aml, @Name[0], Value) then
    begin
      ExtractResources(Value, 0, Result^.Resources[Level]);
      ReleaseValue(Value);
    end;
    Name[2] := 'S';
    Result^.ExplicitSet[Level] := HasMethod(Aml, @Name[0]);
    Result^.Valid[Level] := (Result^.Resources[Level].Count > 0) or Result^.ExplicitSet[Level];
  end;
  Result^.Valid[AcpiStateD0] := True;
  Result^.Valid[AcpiStateD3Hot] := True;
  { Power resources only with a populated D0 list; D3cold with a
    populated D3hot one. }
  if Result^.Resources[AcpiStateD0].Count > 0 then
  begin
    Result^.UsesResources := True;
    if Result^.Resources[AcpiStateD3Hot].Count > 0 then
      Result^.Valid[AcpiStateD3Cold] := True;
  end;
end;

function InitializedDevice(Node: Pointer): PDevicePower;
begin
  Result := DeviceOf(Node);
  if (Result <> nil) and Result^.Manageable and (Result^.State = AcpiStateUnknown) then
    InitializeDeviceState(Result);
end;

function AcpiDevicePowerManageable(Node: Pointer): Boolean;
var
  Device: PDevicePower;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Device := InitializedDevice(Node);
  Result := (Device <> nil) and Device^.Manageable;
  Leave;
end;

function AcpiDeviceStateValid(Node: Pointer; State: Byte): Boolean;
var
  Device: PDevicePower;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded or (State > AcpiStateD3Cold) then
    Exit(False);
  Enter;
  Device := DeviceOf(Node);
  Result := (Device <> nil) and Device^.Manageable and Device^.Valid[State];
  Leave;
end;

function AcpiDeviceUsesPowerResources(Node: Pointer): Boolean;
var
  Device: PDevicePower;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Device := DeviceOf(Node);
  Result := (Device <> nil) and Device^.UsesResources;
  Leave;
end;

function AcpiDevicePowerState(Node: Pointer): Byte;
var
  Device: PDevicePower;
begin
  Result := AcpiStateUnknown;
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  Enter;
  Device := InitializedDevice(Node);
  if (Device <> nil) and Device^.Manageable then
    Result := Device^.State;
  Leave;
end;

function ExplicitSet(Device: PDevicePower; State: Byte): Boolean;
var
  Name: array[0..4] of Char;
begin
  Result := True;
  if not Device^.ExplicitSet[State] then
    Exit;
  Name[0] := '_';
  Name[1] := 'P';
  Name[2] := 'S';
  Name[3] := Char(Ord('0') + State);
  Name[4] := #0;
  Result := Run(Device^.Node, @Name[0], nil, 0);
end;

{ acpi_power_transition. }
function Transition(Device: PDevicePower; State: Byte): Boolean;
begin
  Result := True;
  if Device^.State = State then
    Exit;
  if Device^.State > AcpiStateD3Cold then
    Exit(False);
  { The target's resources first, so the device keeps power on the way;
    then the current state's let go. }
  if State < AcpiStateD3Cold then
    Result := PowerOnList(Device^.Resources[State]);
  if Result and (Device^.State < AcpiStateD3Cold) then
    PowerOffList(Device^.Resources[Device^.State]);
  if Result then
    Device^.State := State
  else
    Device^.State := AcpiStateUnknown;
end;

function SetDevicePowerLocked(Device: PDevicePower; State: Byte): Boolean;
var
  Target: Byte;
  Current: Byte;
  Psc: QWord;
begin
  Result := False;
  if (Device = nil) or not Device^.Manageable or (State > AcpiStateD3Cold) then
    Exit;
  if Device^.State = AcpiStateUnknown then
    InitializeDeviceState(Device);
  if not Device^.Manageable then
    Exit;
  Target := State;
  if (State > AcpiStateD0) and (State = Device^.State) then
    Exit(True);
  if State = AcpiStateD3Cold then
  begin
    { _PS3, then the resources may be let go. }
    State := AcpiStateD3Hot;
    if not Device^.Valid[AcpiStateD3Cold] then
      Target := State;
  end
  else if not Device^.Valid[State] then
    Exit;
  { Linux also refuses a state shallower than the ACPI parent's; the
    parents here are PCI bridges whose own runtime power keeps them up
    while a child is (Io.RuntimePower), so it is not looked at. }
  if State > AcpiStateD0 then
  begin
    { No going from a deeper state to a shallower one but D0. }
    if (Device^.State <= AcpiStateD3Cold) and (State < Device^.State) then
      Exit;
    { D3hot to D3cold: _PS3 ran already. }
    if Device^.State < AcpiStateD3Hot then
      if not ExplicitSet(Device, State) then
        Exit;
    if Device^.UsesResources then
    begin
      if not Transition(Device, Target) then
        Exit;
    end;
  end
  else
  begin
    Current := Device^.State;
    if Device^.UsesResources then
      if not Transition(Device, AcpiStateD0) then
        Exit;
    if Current = AcpiStateD0 then
    begin
      { _PS0 again only if _PSC says it is not in D0 (firmware may have
        changed it across a system sleep). }
      if not Device^.ExplicitGet then
      begin
        Device^.State := AcpiStateD0;
        Exit(True);
      end;
      Psc := ChildInteger(Device^.Node, '_PSC', High(QWord));
      if (Psc = High(QWord)) or (Psc = AcpiStateD0) then
      begin
        Device^.State := AcpiStateD0;
        Exit(True);
      end;
    end;
    if not ExplicitSet(Device, AcpiStateD0) then
      Exit;
  end;
  Device^.State := Target;
  Result := True;
end;

function SetAcpiDevicePower(Node: Pointer; State: Byte): Boolean;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Result := SetDevicePowerLocked(DeviceOf(Node), State);
  Leave;
end;

function AcpiDeviceWakeState(Node: Pointer): Byte;
var
  Value: QWord;
begin
  Result := AcpiStateUnknown;
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  Enter;
  if HasMethod(PAmlNode(Node), '_S0W') then
  begin
    Value := ChildInteger(PAmlNode(Node), '_S0W', High(QWord));
    if Value <= AcpiStateD3Cold then
      Result := Byte(Value);
  end;
  Leave;
end;

function ChooseAcpiDeviceState(Node: Pointer; DeepestAllowed: Byte): Byte;
var
  Device: PDevicePower;
  Minimum: Byte;
  Maximum: Byte;
  Value: QWord;
begin
  Result := AcpiStateUnknown;
  if (Node = nil) or not AcpiNamespaceIsLoaded or (DeepestAllowed > AcpiStateD3Cold) then
    Exit;
  Enter;
  Device := DeviceOf(Node);
  if Device = nil then
  begin
    Leave;
    Exit;
  end;
  { acpi_dev_pm_get_state for S0: D0 to D3cold, unless the device wakes
    through _PRW and has _S0W. }
  Minimum := AcpiStateD0;
  Maximum := AcpiStateD3Cold;
  if Device^.WakeValid and HasMethod(Device^.Node, '_S0W') then
  begin
    Value := ChildInteger(Device^.Node, '_S0W', High(QWord));
    if Value > AcpiStateD3Cold then
    begin
      Leave;
      Exit;
    end;
    if not Device^.Valid[Value] then
      Value := AcpiStateD3Cold;
    if Value > Minimum then
      Maximum := Byte(Value)
    else
      Maximum := Minimum;
  end;
  { acpi_pm_device_sleep_state: the deepest valid state within reach. }
  if Maximum > DeepestAllowed then
  begin
    Maximum := DeepestAllowed;
    while (Maximum > Minimum) and not Device^.Valid[Maximum] do
      Dec(Maximum);
  end;
  Result := Maximum;
  Leave;
end;

function AcpiDeviceCanWake(Node: Pointer): Boolean;
var
  Device: PDevicePower;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Device := DeviceOf(Node);
  Result := (Device <> nil) and Device^.WakeValid;
  Leave;
end;

{ acpi_device_sleep_wake: _DSW, else _PSW. }
function SleepWake(Device: PDevicePower; Enable: Boolean): Boolean;
var
  Arguments: array[0..2] of TAmlValue;
  Index: Integer;
begin
  if HasMethod(Device^.Node, '_DSW') then
  begin
    if Enable then
    begin
      Arguments[0] := MakeInteger(1);
      { S0, and "any device state afterwards". }
      Arguments[1] := MakeInteger(0);
      Arguments[2] := MakeInteger(3);
    end
    else
    begin
      Arguments[0] := MakeInteger(0);
      Arguments[1] := MakeInteger(0);
      Arguments[2] := MakeInteger(0);
    end;
    Result := Run(Device^.Node, '_DSW', @Arguments[0], 3);
    for Index := 0 to 2 do
      ReleaseValue(Arguments[Index]);
  end
  else if HasMethod(Device^.Node, '_PSW') then
  begin
    Arguments[0] := MakeInteger(Ord(Enable));
    Result := Run(Device^.Node, '_PSW', @Arguments[0], 1);
    ReleaseValue(Arguments[0]);
  end
  else
    Result := True;
  if not Result then
    Device^.WakeValid := False;
end;

function SetAcpiDeviceWake(Node: Pointer; Enable: Boolean): Boolean;
var
  Device: PDevicePower;
begin
  Result := False;
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  Enter;
  Device := DeviceOf(Node);
  if (Device = nil) or not Device^.WakeValid then
  begin
    Leave;
    Exit;
  end;
  if Enable then
  begin
    { __acpi_device_wakeup_enable: enabled again from scratch when it
      already was, the conditions below may have changed. }
    if Device^.WakeEnableCount > 0 then
    begin
      Device^.WakePrepareCount := 1;
      SleepWake(Device, False);
      PowerOffList(Device^.WakeResources);
      Device^.WakePrepareCount := 0;
    end;
    Result := PowerOnList(Device^.WakeResources);
    if Result then
    begin
      Result := SleepWake(Device, True);
      if not Result then
        PowerOffList(Device^.WakeResources)
      else
        Device^.WakePrepareCount := 1;
    end
    else
      Device^.WakeValid := False;
    if Result then
      Inc(Device^.WakeEnableCount)
    else
      Device^.WakeEnableCount := 0;
  end
  else
  begin
    Result := True;
    if Device^.WakeEnableCount > 0 then
    begin
      Dec(Device^.WakeEnableCount);
      if Device^.WakePrepareCount > 0 then
      begin
        Device^.WakePrepareCount := 0;
        SleepWake(Device, False);
        PowerOffList(Device^.WakeResources);
      end;
      { Still wanted by another enable: armed again. }
      if Device^.WakeEnableCount > 0 then
        if PowerOnList(Device^.WakeResources) and SleepWake(Device, True) then
          Device^.WakePrepareCount := 1;
    end;
  end;
  Leave;
end;

function AcpiDeviceHasMethod(Node: Pointer; Name: PChar): Boolean;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Result := HasMethod(PAmlNode(Node), Name);
  Leave;
end;

function RunAcpiDeviceMethod(Node: Pointer; Name: PChar): Boolean;
begin
  if (Node = nil) or not AcpiNamespaceIsLoaded then
    Exit(False);
  Enter;
  Result := HasMethod(PAmlNode(Node), Name) and Run(PAmlNode(Node), Name, nil, 0);
  Leave;
end;

function AcpiStateName(State: Byte): PChar;
begin
  case State of
    AcpiStateD0: Result := 'D0';
    AcpiStateD1: Result := 'D1';
    AcpiStateD2: Result := 'D2';
    AcpiStateD3Hot: Result := 'D3hot';
    AcpiStateD3Cold: Result := 'D3cold';
  else
    Result := 'unknown';
  end;
end;

procedure InitializeAcpiPlatformDevicePower;
var
  Index: Integer;
  Device: PPlatformDevice;
begin
  if not AcpiNamespaceIsLoaded then
    Exit;
  Enter;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device <> nil) and (Device^.Node <> nil) and (Device^.PowerResourceCount > 0) then
      InitializedDevice(Device^.Node);
  end;
  Leave;
end;

procedure CountAcpiPowerResources(out Known, TurnedOn: LongInt);
var
  Index: LongInt;
begin
  Known := 0;
  TurnedOn := 0;
  if not AcpiNamespaceIsLoaded then
    Exit;
  Enter;
  Known := ResourceCount;
  for Index := 0 to ResourceCount - 1 do
    if Resources[Index].State = ResourceStateOn then
      Inc(TurnedOn);
  Leave;
end;

end.
