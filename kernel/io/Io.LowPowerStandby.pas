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
  The low power S0 idle device (PNP0D80, "LPS0"): the firmware's side
  of modern standby.

  Found once (the first time it is asked for, on the suspend thread):
  the first device with PNP0D80 as its _HID or a _CID. Its _DSM is
  asked function 0 under Microsoft's UUID and under the vendor's (AMD's
  when the root complex is AMD's, Intel's otherwise); a set whose
  answer lacks bit 0 is not used. Logged:
    [standby] LPS0 device \_SB_.PEP_: Microsoft functions 0x1FF, AMD
    functions 0x3F
  RunStandbyCalls then makes the calls Power.StandbyCalls plans, going
  in or coming out, each logged with its outcome. A machine without the
  device (QEMU's) says so once and suspends to idle without it.

  The standby constraint check (migration phase 4a; Linux's
  lpi_device_get_constraints, lpi_device_get_constraints_amd and
  lpi_check_constraints in drivers/acpi/x86/s2idle.c): function 1 lists
  the devices that must be in a given D-state for the deepest idle
  state, read once (Intel's format with revision 1, AMD's with 0). Going
  in, each is checked against its ACPI power state (Io.AcpiDevicePower)
  and the ones that keep the machine out are logged with why its
  runtime power kept it up (Io.RuntimePower):
    [standby] constraint not met: \_SB_.PCI0.RP01 needs D3hot, is D0
    (pci-bridge 00:1c.0: runtime power active, 1 hold, in use)
  Linux checks only with acpi.check_lps0_constraints=1 (off by default);
  here it runs on every suspend to idle, as it only logs, unless
  standby.constraints=off.

  Device Manager's Power tab (migration phase 8): the list is read at
  boot, once the device is found (Power.Platform), so each device's
  constraint shows before any suspend; DescribeStandbyConstraint gives a
  node's, with what the last suspend to idle found (met or not). It
  reads the list without a lock: the list only changes on the suspend
  thread or when the acpi-lps0 driver list changes, and a query racing
  that sees the old entry or none (a lock here could be held by a
  thread the suspend froze).
}
unit Io.LowPowerStandby;

{$mode objfpc}

interface

{ Looks for the device (once; later calls return what was found). }
function FindLowPowerStandbyDevice: Boolean;
{ The acpi-lps0 driver's list changed (docs/architecture/stop-and-start.md):
  the next suspend to idle looks for the device again. }
procedure ForgetLowPowerStandbyDevice;
{ The _DSM calls going in (Entering) or coming out. }
procedure RunStandbyCalls(Entering: Boolean);
{ Whether the vendor functions are AMD's (the root complex is AMD's). }
function PlatformIsAmd: Boolean;
{ Reads the constraint list (function 1) if the device was found and it
  was not read yet: at boot, after FindLowPowerStandbyDevice. }
procedure ReadStandbyConstraints;
{ Node's constraint: False if the list names no device whose ACPI
  companion is Node's (or there is no list). Text: the D-state it
  needs, and what the last check found; Checked: a suspend to idle
  checked it, and Met what it found; MinimumState: the D-state (0-4). }
function DescribeStandbyConstraint(Companion: Pointer; Text: PChar; Capacity: PtrUInt;
  out Checked, Met: Boolean; out MinimumState: Byte): Boolean;

implementation

uses
  Kernel.Options,
  Io.AcpiCoreDrivers,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiDevicePower,
  Io.PlatformDevices,
  Io.Pci,
  Io.DeviceNodes,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.TextBuffers,
  Power.StandbyCalls,
  Debug.Output;

const
  AmdVendorId = $1022;
  { ACPI_LPS0_GET_DEVICE_CONSTRAINTS. }
  GetDeviceConstraints = 1;
  MaximumConstraints = 64;

type
  TConstraint = record
    Node: PAmlNode;
    MinimumState: Byte;
    { What the last check found (phase 8: Device Manager's Power tab). }
    Checked: Boolean;
    Met: Boolean;
    State: Byte;
  end;

var
  Searched: Boolean = False;
  Device: PPlatformDevice = nil;
  MicrosoftMask: QWord = 0;
  VendorMask: QWord = 0;
  IsAmd: Boolean = False;
  ConstraintsRead: Boolean = False;
  Constraints: array[0..MaximumConstraints - 1] of TConstraint;
  ConstraintCount: LongInt = 0;

function PlatformIsAmd: Boolean;
var
  Root: PPciDevice;
begin
  Root := FindPciFunction(0, 0, 0, 0);
  Result := (Root <> nil) and (Root^.VendorId = AmdVendorId);
end;

function UuidOf(FunctionSet: TStandbyFunctionSet): TAcpiUuid;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    case FunctionSet of
      StandbySetMicrosoft: Result[Index] := MicrosoftStandbyUuid[Index];
      StandbySetAmd: Result[Index] := AmdStandbyUuid[Index];
    else
      Result[Index] := IntelStandbyUuid[Index];
    end;
end;

{ Function 0's answer under FunctionSet (0 when there is none); the
  interpreter's lock held. }
function AskFunctions(FunctionSet: TStandbyFunctionSet): QWord;
var
  Uuid: TAcpiUuid;
begin
  Uuid := UuidOf(FunctionSet);
  if not EvaluateDeviceFunction(PAmlNode(Device^.Node), Uuid, StandbyRevision(FunctionSet), 0, Result) then
    Result := 0;
  if not StandbyMaskIsValid(Result) then
    Result := 0;
end;

procedure WriteFound;
begin
  DebugBeginMessage;
  DebugWriteTag('standby');
  if Device = nil then
    DebugWriteLine('no LPS0 device (PNP0D80): suspend to idle goes without the firmware''s modern standby calls')
  else
  begin
    DebugWrite('LPS0 device ');
    DebugWrite(@Device^.Path[0]);
    DebugWrite(' (');
    DebugWrite(@Device^.HardwareId[0]);
    DebugWrite('): Microsoft functions 0x');
    DebugWriteHex(MicrosoftMask, 1);
    if IsAmd then
      DebugWrite(', AMD functions 0x')
    else
      DebugWrite(', Intel functions 0x');
    DebugWriteHex(VendorMask, 1);
    if (MicrosoftMask = 0) and (VendorMask = 0) then
      DebugWrite(' (no function set answers: none called)');
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

procedure ForgetLowPowerStandbyDevice;
begin
  Searched := False;
  ConstraintsRead := False;
  ConstraintCount := 0;
  Device := nil;
  MicrosoftMask := 0;
  VendorMask := 0;
end;

function FindLowPowerStandbyDevice: Boolean;
begin
  if Searched then
    Exit(Device <> nil);
  Searched := True;
  IsAmd := PlatformIsAmd;
  { The device the acpi-lps0 driver has (Io.AcpiCoreDrivers). }
  if AcpiNamespaceIsLoaded then
    Device := AcpiDriverDevice(AcpiDriverLps0, 0);
  if (Device <> nil) and (Device^.Node = nil) then
    Device := nil;
  if Device <> nil then
  begin
    LockAmlInterpreter;
    MicrosoftMask := AskFunctions(StandbySetMicrosoft);
    if IsAmd then
      VendorMask := AskFunctions(StandbySetAmd)
    else
      VendorMask := AskFunctions(StandbySetIntel);
    UnlockAmlInterpreter;
  end;
  WriteFound;
  Result := Device <> nil;
end;

{ --- The constraint check ------------------------------------------------------ }

{ _DSM(Uuid, Revision, 1): the package it answers (AmlNone if not). }
function EvaluateConstraints(Revision: LongWord; out Value: TAmlValue): Boolean;
var
  Method: PAmlNode;
  Uuid: TAcpiUuid;
  Arguments: array[0..3] of TAmlValue;
  Index: LongInt;
begin
  Result := False;
  Value.Kind := AmlNone;
  Method := FindChild(PAmlNode(Device^.Node), SegmentOf('_DSM'));
  if Method = nil then
    Exit;
  if IsAmd then
    Uuid := UuidOf(StandbySetAmd)
  else
    Uuid := UuidOf(StandbySetIntel);
  Arguments[0] := MakeBufferFrom(@Uuid[0], SizeOf(Uuid));
  Arguments[1] := MakeInteger(Revision);
  Arguments[2] := MakeInteger(GetDeviceConstraints);
  Arguments[3] := MakePackage(0);
  Result := EvaluateNode(Method, @Arguments[0], 4, Value);
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
  if Result and (Value.Kind <> AmlPackage) then
  begin
    ReleaseValue(Value);
    Result := False;
  end;
end;

function TextNode(constref Element: TAmlValue): PAmlNode;
begin
  Result := nil;
  if (Element.Kind = AmlString) and (Element.Bytes <> nil) then
    Result := LookupText(NamespaceRoot, PChar(Element.Bytes^.Data))
  else
    Result := ReferencedNode(Element);
end;

procedure AddConstraint(Node: PAmlNode; MinimumState: QWord);
begin
  if (Node = nil) or (ConstraintCount >= MaximumConstraints) or (MinimumState > AcpiStateD3Cold) then
    Exit;
  Constraints[ConstraintCount].Node := Node;
  Constraints[ConstraintCount].MinimumState := Byte(MinimumState);
  Constraints[ConstraintCount].Checked := False;
  Constraints[ConstraintCount].Met := False;
  Constraints[ConstraintCount].State := AcpiStateUnknown;
  Inc(ConstraintCount);
end;

{ lpi_device_get_constraints: packages of [name, enabled, package of
  [version, [uid, minimum D-state], ...]]; the last pair counts. }
procedure ReadIntelConstraints(constref List: TAmlValue);
var
  Index: LongInt;
  Part: LongInt;
  Inner: LongInt;
  Entry: PAmlValue;
  Element: PAmlValue;
  States: PAmlValue;
  Pair: PAmlValue;
  Enabled: QWord;
  Name: PAmlNode;
  Minimum: Int64;
  Number: QWord;
begin
  for Index := 0 to LongInt(List.Package^.Count) - 1 do
  begin
    Entry := @List.Package^.Elements[Index];
    if Entry^.Kind <> AmlPackage then
      Continue;
    Enabled := 0;
    Name := nil;
    States := nil;
    for Part := 0 to LongInt(Entry^.Package^.Count) - 1 do
    begin
      Element := @Entry^.Package^.Elements[Part];
      case Element^.Kind of
        AmlInteger: Enabled := Element^.Integer;
        AmlString: Name := TextNode(Element^);
        AmlPackage: States := Element;
      else
      end;
    end;
    if (Enabled = 0) or (States = nil) or (Name = nil) then
      Continue;
    Minimum := -1;
    for Inner := 0 to LongInt(States^.Package^.Count) - 1 do
    begin
      Pair := @States^.Package^.Elements[Inner];
      if (Pair^.Kind <> AmlPackage) or (Pair^.Package^.Count < 2) then
        Continue;
      if ValueToInteger(Pair^.Package^.Elements[1], True, Number) then
        Minimum := Int64(Number);
    end;
    if Minimum >= 0 then
      AddConstraint(Name, QWord(Minimum));
  end;
end;

{ lpi_device_get_constraints_amd: a package of [enabled, name, function
  states, minimum D-state] entries. }
procedure ReadAmdConstraints(constref List: TAmlValue);
var
  Index: LongInt;
  Inner: LongInt;
  Entry: PAmlValue;
  Info: PAmlValue;
  Enabled: QWord;
  Minimum: QWord;
  Name: PAmlNode;
begin
  for Index := 0 to LongInt(List.Package^.Count) - 1 do
  begin
    Entry := @List.Package^.Elements[Index];
    if Entry^.Kind <> AmlPackage then
      Continue;
    for Inner := 0 to LongInt(Entry^.Package^.Count) - 1 do
    begin
      Info := @Entry^.Package^.Elements[Inner];
      if (Info^.Kind <> AmlPackage) or (Info^.Package^.Count < 4) then
        Continue;
      if not ValueToInteger(Info^.Package^.Elements[0], True, Enabled) then
        Continue;
      Name := TextNode(Info^.Package^.Elements[1]);
      if not ValueToInteger(Info^.Package^.Elements[3], True, Minimum) then
        Continue;
      if (Enabled = 0) or (Name = nil) or (Minimum = 0) then
        Continue;
      AddConstraint(Name, Minimum);
    end;
    { Linux takes the first list only. }
    Break;
  end;
end;

procedure ReadConstraints;
var
  List: TAmlValue;
begin
  if ConstraintsRead then
    Exit;
  ConstraintsRead := True;
  ConstraintCount := 0;
  LockAmlInterpreter;
  if IsAmd then
  begin
    if EvaluateConstraints(StandbyRevision(StandbySetAmd), List) then
    begin
      ReadAmdConstraints(List);
      ReleaseValue(List);
    end;
  end
  else if EvaluateConstraints(StandbyRevision(StandbySetIntel), List) then
  begin
    ReadIntelConstraints(List);
    ReleaseValue(List);
  end;
  UnlockAmlInterpreter;
  DebugBeginMessage;
  DebugWriteTag('standby');
  DebugWriteDecimal(QWord(ConstraintCount));
  DebugWriteLine(' device constraints for the deepest idle state (LPS0 function 1)');
  DebugEndMessage;
end;

procedure DescribeHolder(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
var
  Rec: TRuntimePowerRecord;
  Line: array[0..63] of Char;
begin
  Text[0] := #0;
  if Node = nil then
  begin
    AppendText(Text, Capacity, 'no device node');
    Exit;
  end;
  if Node^.Driver <> nil then
    AppendText(Text, Capacity, Node^.Driver^.Name)
  else
    AppendText(Text, Capacity, 'no driver');
  AppendText(Text, Capacity, ' ');
  AppendText(Text, Capacity, @Node^.Location[0]);
  DescribeRuntimePower(Node, @Line[0], SizeOf(Line));
  if Line[0] <> #0 then
  begin
    AppendText(Text, Capacity, ': runtime power ');
    AppendText(Text, Capacity, @Line[0]);
    ReadRuntimePowerRecord(Node, Rec);
    if Rec.Status <> RuntimePowerSuspended then
    begin
      AppendText(Text, Capacity, ', ');
      AppendText(Text, Capacity, RuntimePowerCheckName(CheckRuntimeSuspend(Rec)));
    end;
  end
  else
    AppendText(Text, Capacity, ': no runtime power');
end;

procedure CheckStandbyConstraints;
var
  Index: LongInt;
  Manageable: Boolean;
  State: Byte;
  Node: PDeviceNode;
  Path: array[0..63] of Char;
  Holder: array[0..191] of Char;
  Unmet: LongInt;
begin
  if KernelOptionIsSet('standby.constraints=off') then
    Exit;
  ReadConstraints;
  Unmet := 0;
  for Index := 0 to ConstraintCount - 1 do
  begin
    Manageable := AcpiDevicePowerManageable(Constraints[Index].Node);
    State := AcpiDevicePowerState(Constraints[Index].Node);
    LockAmlInterpreter;
    BuildPath(Constraints[Index].Node, Path);
    UnlockAmlInterpreter;
    Node := FindDeviceNodeOfCompanion(Constraints[Index].Node);
    Constraints[Index].Checked := True;
    Constraints[Index].State := State;
    Constraints[Index].Met := Manageable and (State <> AcpiStateUnknown) and
      (State >= Constraints[Index].MinimumState);
    if Constraints[Index].Met then
      Continue;
    Inc(Unmet);
    DescribeHolder(Node, @Holder[0], SizeOf(Holder));
    DebugBeginMessage;
    DebugWriteTag('standby');
    if not Manageable then
    begin
      DebugWrite('constraint: ');
      DebugWrite(@Path[0]);
      DebugWrite(' is not power manageable (');
    end
    else
    begin
      DebugWrite('constraint not met: ');
      DebugWrite(@Path[0]);
      DebugWrite(' needs ');
      DebugWrite(AcpiStateName(Constraints[Index].MinimumState));
      DebugWrite(', is ');
      DebugWrite(AcpiStateName(State));
      DebugWrite(' (');
    end;
    DebugWrite(@Holder[0]);
    DebugWriteLine(')');
    DebugEndMessage;
  end;
  if ConstraintCount > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('standby');
    DebugWriteDecimal(QWord(Unmet));
    DebugWrite(' of ');
    DebugWriteDecimal(QWord(ConstraintCount));
    DebugWriteLine(' device constraints not met going in');
    DebugEndMessage;
  end;
end;

procedure ReadStandbyConstraints;
begin
  if FindLowPowerStandbyDevice then
    ReadConstraints;
end;

function DescribeStandbyConstraint(Companion: Pointer; Text: PChar; Capacity: PtrUInt;
  out Checked, Met: Boolean; out MinimumState: Byte): Boolean;
var
  Index: LongInt;
  Count: LongInt;
  Entry: TConstraint;
begin
  Result := False;
  Checked := False;
  Met := False;
  MinimumState := 0;
  Text[0] := #0;
  if Companion = nil then
    Exit;
  Count := ConstraintCount;
  for Index := 0 to Count - 1 do
  begin
    Entry := Constraints[Index];
    if Pointer(Entry.Node) <> Companion then
      Continue;
    AppendText(Text, Capacity, 'needs ');
    AppendText(Text, Capacity, AcpiStateName(Entry.MinimumState));
    AppendText(Text, Capacity, ' for the deepest idle state');
    if Entry.Checked then
    begin
      AppendText(Text, Capacity, '; last suspend: ');
      AppendText(Text, Capacity, AcpiStateName(Entry.State));
      if Entry.Met then
        AppendText(Text, Capacity, ', met')
      else
        AppendText(Text, Capacity, ', not met');
    end;
    Checked := Entry.Checked;
    Met := Entry.Met;
    MinimumState := Entry.MinimumState;
    Exit(True);
  end;
end;

procedure RunStandbyCalls(Entering: Boolean);
var
  Plan: TStandbyPlan;
  Index: Integer;
  Uuid: TAcpiUuid;
  Answer: QWord;
  Answered: array[0..7] of Boolean;
begin
  if not FindLowPowerStandbyDevice then
    Exit;
  { Linux's prepare_late: the constraints, before the calls. }
  if Entering then
    CheckStandbyConstraints;
  PlanStandbyCalls(Entering, MicrosoftMask, VendorMask, IsAmd, Plan);
  LockAmlInterpreter;
  for Index := 0 to Plan.Count - 1 do
  begin
    Uuid := UuidOf(Plan.Calls[Index].FunctionSet);
    Answered[Index] := EvaluateDeviceFunction(PAmlNode(Device^.Node), Uuid,
      StandbyRevision(Plan.Calls[Index].FunctionSet), Plan.Calls[Index].FunctionIndex, Answer);
  end;
  UnlockAmlInterpreter;
  { Logged after: a message may not be open while AML runs. }
  DebugBeginMessage;
  DebugWriteTag('standby');
  if Entering then
    DebugWrite('LPS0 calls going in:')
  else
    DebugWrite('LPS0 calls coming out:');
  if Plan.Count = 0 then
    DebugWrite(' none listed');
  for Index := 0 to Plan.Count - 1 do
  begin
    DebugWrite(' ');
    DebugWrite(StandbySetName(Plan.Calls[Index].FunctionSet));
    DebugWrite(' ');
    DebugWriteDecimal(Plan.Calls[Index].FunctionIndex);
    DebugWrite(' (');
    DebugWrite(Plan.Calls[Index].Name);
    if not Answered[Index] then
      DebugWrite(', no value');
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
