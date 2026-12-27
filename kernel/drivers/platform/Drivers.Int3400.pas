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
  int3400 thermal: Intel's DPTF manager device (INT3400, INTC1040,
  INTC1041, INTC1042, INTC1068, INTC10A0, INTC10D4, INTC10FC,
  INTC10F3), as Linux 7.3.7's int3400_thermal.c probes it: IDSP's
  policies (available_uuids; a missing IDSP is no failure, a bad one
  is), _ART and _TRT (Firmware.DptfTables; entries that do not parse
  are left out), GDDV's data vault (its size), ODVP's values (odvpN),
  DCFG's production mode, and the notifications 83h (tables changed),
  88h (ODVP changed: read again) and A0h (keep alive), logged. Linux's
  kernel chooses no policy: _OSC runs only when user space writes
  current_uuid and enables the zone, so nothing here runs _OSC either.
  Its tripless "INT3400 Thermal" zone (a made-up 20 C) is not made:
  it would show a temperature no sensor read. What is found is the
  node's properties: int3400.policies (the bitmap), int3400.policy-N
  (the names), int3400.trt, int3400.art, int3400.gddv-bytes,
  int3400.odvpN, int3400.production-mode, and the uuids group's two
  files as Linux shows them before user space chooses a policy:
  int3400.available-uuids (the IDSP ones by name, the UUIDs being each
  int3400.policy-name's; "UNKNOWN" for none) and
  int3400.current-uuid ("INVALID").
}
unit Drivers.Int3400;

{$mode objfpc}

interface

procedure RegisterInt3400Driver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.DptfTables,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Io.TextBuffers,
  Debug.Output;

const
  TableChanged = $83;
  DevicePowerChanged = $88;
  KeepAlive = $A0;
  MaximumOdvp = 16;

type
  PManager = ^TManager;
  TManager = record
    Device: PPlatformDevice;
    Node: PAmlNode;
    DeviceNode: PDeviceNode;
    Policies: LongWord;
    ThermalCount: Integer;
    ActiveCount: Integer;
    Notified: Boolean;
  end;

procedure SayManager(Manager: PManager; Text: PChar; Value: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('int3400');
  DebugWrite(@Manager^.Device^.Path[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  if Value >= 0 then
    DebugWriteDecimal(QWord(Value));
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SetNumbered(Manager: PManager; Prefix: PChar; Index: Integer; Value: Int64);
var
  Name: array[0..31] of Char;
begin
  if Manager^.DeviceNode = nil then
    Exit;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), Prefix);
  AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Index));
  SetNodeIntegerProperty(Manager^.DeviceNode, @Name[0], Value);
end;

{ int3400_thermal_get_uuids: False only for an IDSP that is there and bad. }
function ReadPolicies(Manager: PManager): Boolean;
var
  Value: TAmlValue;
  Present: Boolean;
begin
  LockAmlInterpreter;
  Present := EvaluatePath(Manager^.Node, 'IDSP', nil, 0, Value);
  Result := not Present or ParsePlatformPolicies(Value, Manager^.Policies);
  if Present then
    ReleaseValue(Value);
  UnlockAmlInterpreter;
end;

procedure ReadRelations(Manager: PManager);
var
  Value: TAmlValue;
  Thermal: ^TThermalRelations;
  Active: ^TActiveRelations;
begin
  Thermal := AllocateZeroedKernelMemory(SizeOf(TThermalRelations));
  Active := AllocateZeroedKernelMemory(SizeOf(TActiveRelations));
  LockAmlInterpreter;
  Manager^.ThermalCount := -1;
  Manager^.ActiveCount := -1;
  if (Thermal <> nil) and EvaluatePath(Manager^.Node, '_TRT', nil, 0, Value) then
  begin
    if ParseThermalRelations(Value, Manager^.Node, Thermal^) then
      Manager^.ThermalCount := Thermal^.Count;
    ReleaseValue(Value);
  end;
  if (Active <> nil) and EvaluatePath(Manager^.Node, '_ART', nil, 0, Value) then
  begin
    if ParseActiveRelations(Value, Manager^.Node, Active^) then
      Manager^.ActiveCount := Active^.Count;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  if (Thermal <> nil) and (Thermal^.Ignored > 0) then
    SayManager(Manager, '_TRT entries invalid, ignored: ', Thermal^.Ignored);
  if (Active <> nil) and (Active^.Ignored > 0) then
    SayManager(Manager, '_ART entries invalid, ignored: ', Active^.Ignored);
  if Thermal <> nil then
    FreeKernelMemory(Thermal);
  if Active <> nil then
    FreeKernelMemory(Active);
end;

{ evaluate_odvp. }
procedure ReadOdvp(Manager: PManager);
var
  Value: TAmlValue;
  Index: LongWord;
  Numbers: array[0..MaximumOdvp - 1] of Int64;
  Count: LongWord;
begin
  Count := 0;
  LockAmlInterpreter;
  if EvaluatePath(Manager^.Node, 'ODVP', nil, 0, Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package <> nil) then
    begin
      Index := 0;
      while (Index < Value.Package^.Count) and (Index < MaximumOdvp) do
      begin
        Numbers[Index] := -1;
        if Value.Package^.Elements[Index].Kind = AmlInteger then
          Numbers[Index] := Int64(Value.Package^.Elements[Index].Integer);
        Inc(Index);
      end;
      Count := Index;
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  Index := 0;
  while Index < Count do
  begin
    if Numbers[Index] >= 0 then
      SetNumbered(Manager, 'int3400.odvp', Integer(Index), Numbers[Index]);
    Inc(Index);
  end;
end;

procedure ReadExtras(Manager: PManager);
var
  Value: TAmlValue;
  VaultBytes: Int64;
  Mode: Int64;
  Present: Boolean;
begin
  VaultBytes := -1;
  LockAmlInterpreter;
  if EvaluatePath(Manager^.Node, 'GDDV', nil, 0, Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count = 1) and
       (Value.Package^.Elements[0].Kind = AmlBuffer) then
      VaultBytes := ValueLength(Value.Package^.Elements[0]);
    ReleaseValue(Value);
  end;
  Present := EvaluatePath(Manager^.Node, 'DCFG', nil, 0, Value);
  Mode := -1;
  if Present then
  begin
    if Value.Kind = AmlInteger then
      Mode := Int64(Value.Integer);
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  if Manager^.DeviceNode = nil then
    Exit;
  if VaultBytes >= 0 then
    SetNodeIntegerProperty(Manager^.DeviceNode, 'int3400.gddv-bytes', VaultBytes);
  if Mode >= 0 then
    SetNodeIntegerProperty(Manager^.DeviceNode, 'int3400.production-mode', Mode);
end;

procedure PublishPolicies(Manager: PManager);
var
  Index: Integer;
  Name: array[0..31] of Char;
  Text: array[0..63] of Char;
begin
  if Manager^.DeviceNode = nil then
    Exit;
  { uuids/available_uuids and uuids/current_uuid as Linux shows them
    before user space chose one (current_uuid_index -1, os_uuid_mask 0). }
  Text[0] := #0;
  for Index := 0 to Int3400UuidCount - 1 do
    if (Manager^.Policies and (LongWord(1) shl Index)) <> 0 then
    begin
      if Text[0] <> #0 then
        AppendText(@Text[0], SizeOf(Text), ',');
      AppendText(@Text[0], SizeOf(Text), Int3400UuidNames[Index]);
    end;
  if Manager^.Policies = 0 then
    AppendText(@Text[0], SizeOf(Text), 'UNKNOWN');
  SetNodeTextProperty(Manager^.DeviceNode, 'int3400.available-uuids', @Text[0]);
  SetNodeTextProperty(Manager^.DeviceNode, 'int3400.current-uuid', 'INVALID');
  SetNodeIntegerProperty(Manager^.DeviceNode, 'int3400.policies', Manager^.Policies);
  SetNodeIntegerProperty(Manager^.DeviceNode, 'int3400.trt', Manager^.ThermalCount);
  SetNodeIntegerProperty(Manager^.DeviceNode, 'int3400.art', Manager^.ActiveCount);
  for Index := 0 to Int3400UuidCount - 1 do
    if (Manager^.Policies and (LongWord(1) shl Index)) <> 0 then
    begin
      Name[0] := #0;
      AppendText(@Name[0], SizeOf(Name), 'int3400.policy-');
      AppendText(@Name[0], SizeOf(Name), Int3400UuidNames[Index]);
      SetNodeTextProperty(Manager^.DeviceNode, @Name[0], Int3400Uuids[Index]);
    end;
end;

procedure NoteManager(Context: Pointer; Value: LongWord);
var
  Manager: PManager;
begin
  Manager := PManager(Context);
  case Value of
    TableChanged: SayManager(Manager, 'thermal tables changed', -1);
    KeepAlive: ;
    DevicePowerChanged: ReadOdvp(Manager);
  end;
end;

function ProbeManager(Device: PPlatformDevice): Boolean;
var
  Manager: PManager;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  Manager := AllocateZeroedKernelMemory(SizeOf(TManager));
  if Manager = nil then
    Exit;
  Manager^.Device := Device;
  Manager^.Node := PAmlNode(Device^.Node);
  Manager^.DeviceNode := PDeviceNode(Device^.DeviceNode);
  if not ReadPolicies(Manager) then
  begin
    SayManager(Manager, 'IDSP is not a list of 16-byte UUIDs', -1);
    FreeKernelMemory(Manager);
    Exit;
  end;
  ReadRelations(Manager);
  ReadExtras(Manager);
  ReadOdvp(Manager);
  PublishPolicies(Manager);
  Manager^.Notified := InstallAcpiDeviceNotify(Manager^.Node, @NoteManager, Manager);
  if Manager^.DeviceNode <> nil then
    Manager^.DeviceNode^.DriverContext := Manager;
  DebugBeginMessage;
  DebugWriteTag('int3400');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(': DPTF manager, policies 0x');
  DebugWriteHex(Manager^.Policies, 1);
  DebugWrite(', _TRT ');
  if Manager^.ThermalCount < 0 then
    DebugWrite('none')
  else
    DebugWriteDecimal(LongWord(Manager^.ThermalCount));
  DebugWrite(', _ART ');
  if Manager^.ActiveCount < 0 then
    DebugWrite('none')
  else
    DebugWriteDecimal(LongWord(Manager^.ActiveCount));
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

function StopManager(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
  if (Node <> nil) and (Node^.DriverContext <> nil) and PManager(Node^.DriverContext)^.Notified then
    RemoveAcpiDeviceNotify(PManager(Node^.DriverContext)^.Node);
end;

procedure RemoveManager(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    FreeKernelMemory(Node^.DriverContext);
    Node^.DriverContext := nil;
  end;
end;

const
  ManagerIds: array[0..9] of PChar = ('INT3400', 'INTC1040', 'INTC1041', 'INTC1042', 'INTC1068', 'INTC10A0',
    'INTC10D4', 'INTC10FC', 'INTC10F3', nil);
  ManagerDriver: TPlatformDriver = (Name: 'int3400 thermal'; Ids: @ManagerIds[0]; Probe: @ProbeManager);

procedure RegisterInt3400Driver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(ManagerDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(ManagerDriver, @StopManager, @RemoveManager, nil, nil);
end;

end.
