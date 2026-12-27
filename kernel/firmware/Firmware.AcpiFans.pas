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
  Turning the devices of a thermal zone's active trip points on and off.

  An _ALx entry is a fan device (PNP0C0B) or a power resource. A power
  resource is switched with _ON and _OFF. A fan of ACPI 4.0 (_FST, _FIF,
  _FPS and _FSL, as Linux's acpi4 fan) is set through _FSL to the state
  for the speed asked (Firmware.AcpiFanStates: its highest for running,
  its lowest for stopped); any other fan is switched by its power
  resources (_PR0: all on for running; _OFF of each, and _PS3, for
  stopped; _PS0 before running), as Linux's D0 and D3cold. Its speed is read from _FST
  where it has one (control level in percent), else from _STA of its
  first power resource (on: 100).

  Plain Pascal over the interpreter (tools/AcpiPowerTest).
}
unit Firmware.AcpiFans;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlNamespace;

{ Runs (On) or stops a cooling device; False if it has no way to be
  told. }
function SetAcpiCoolingDevice(Node: PAmlNode; On: Boolean): Boolean;
{ A fan at Percent (0 stops it): an ACPI 4.0 fan's state for it, any
  other's on or off. }
function SetAcpiFanPercent(Node: PAmlNode; Percent: LongWord): Boolean;
{ _FST, _FIF, _FPS and _FSL are all there. }
function IsAcpi4Fan(Node: PAmlNode): Boolean;
{ Its speed now in percent; False if it cannot say. }
function ReadAcpiCoolingSpeed(Node: PAmlNode; out Percent: LongWord): Boolean;
{ acpi_device_update_power as a fan that is not ACPI 4.0 meets it
  (acpi_device_init_power then the state kept): with _PR0, the state its
  resources' _STA give, and _PS0 run when they are all on (D0); without,
  _PSC read when there is one, else D0 assumed (nothing run). False when
  a _STA or _PSC cannot be evaluated. Interpreter's lock held. }
function UpdateAcpiFanPower(Node: PAmlNode): Boolean;

implementation

uses
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiFanStates;

const
  FullSpeed = 100;

function Run(Node: PAmlNode; Name: PChar; Arguments: PAmlValue; Count: Integer): Boolean;
var
  Ignored: TAmlValue;
begin
  Result := (FindChild(Node, SegmentOf(Name)) <> nil) and EvaluatePath(Node, Name, Arguments, Count, Ignored);
  if Result then
    ReleaseValue(Ignored);
end;

function ResolveNode(const Value: TAmlValue): PAmlNode;
begin
  case Value.Kind of
    AmlNodeReference:
      Result := PAmlNode(Value.Node);
    AmlNamePath:
      Result := LookupNameString(PAmlNode(Value.Node), Value.Bytes^.Data, Value.Bytes^.Length);
    AmlString:
      Result := LookupText(NamespaceRoot, PChar(Value.Bytes^.Data));
  else
    Result := nil;
  end;
end;

{ _ON or _OFF of every power resource in the device's _PR0; False if it
  has none. }
function SwitchPowerResources(Node: PAmlNode; On: Boolean): Boolean;
var
  List: TAmlValue;
  Index: LongWord;
  Resource: PAmlNode;
begin
  Result := False;
  if not EvaluateChild(Node, '_PR0', List) then
    Exit;
  Index := 0;
  while (List.Kind = AmlPackage) and (Index < List.Package^.Count) do
  begin
    Resource := ResolveNode(List.Package^.Elements[Index]);
    Inc(Index);
    if (Resource = nil) or (Resource^.Kind <> NodePowerResource) then
      Continue;
    if On then
      Result := Run(Resource, '_ON', nil, 0) or Result
    else
      Result := Run(Resource, '_OFF', nil, 0) or Result;
  end;
  ReleaseValue(List);
end;

function HasMethod(Node: PAmlNode; Name: PChar): Boolean;
var
  Child: PAmlNode;
begin
  Child := FindChild(Node, SegmentOf(Name));
  Result := (Child <> nil) and (Child^.Kind = NodeMethod);
end;

function IsAcpi4Fan(Node: PAmlNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Kind <> NodePowerResource) and HasMethod(Node, '_FST') and
    HasMethod(Node, '_FIF') and HasMethod(Node, '_FPS') and HasMethod(Node, '_FSL');
end;

{ fan_set_state_acpi4 for the state of Percent. }
function SetAcpi4FanPercent(Node: PAmlNode; Percent: LongWord): Boolean;
var
  Value: TAmlValue;
  Information: TAcpiFanInformation;
  States: TAcpiFanStates;
  Control: QWord;
  Level: TAmlValue;
begin
  Result := False;
  if not EvaluateChild(Node, '_FIF', Value) then
    Exit;
  Result := ParseFanInformation(Value, Information);
  ReleaseValue(Value);
  if not Result then
    Exit;
  Result := EvaluateChild(Node, '_FPS', Value);
  if not Result then
    Exit;
  Result := ParseFanStates(Value, States);
  ReleaseValue(Value);
  if not Result then
    Exit;
  Result := FanStateControl(Information, States, FanStateForPercent(FanMaximumState(Information, States), Percent),
    Control);
  if not Result then
    Exit;
  Level := MakeInteger(Control);
  Result := Run(Node, '_FSL', @Level, 1);
end;

function SetAcpiFanPercent(Node: PAmlNode; Percent: LongWord): Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  if IsAcpi4Fan(Node) then
    Exit(SetAcpi4FanPercent(Node, Percent));
  Result := SetAcpiCoolingDevice(Node, Percent > 0);
end;

function SetAcpiCoolingDevice(Node: PAmlNode; On: Boolean): Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  if Node^.Kind = NodePowerResource then
  begin
    if On then
      Exit(Run(Node, '_ON', nil, 0));
    Exit(Run(Node, '_OFF', nil, 0));
  end;
  if IsAcpi4Fan(Node) then
  begin
    if On then
      Exit(SetAcpi4FanPercent(Node, FullSpeed));
    Exit(SetAcpi4FanPercent(Node, 0));
  end;
  if On then
  begin
    Result := SwitchPowerResources(Node, True);
    Result := Run(Node, '_PS0', nil, 0) or Result;
  end
  else
  begin
    Result := Run(Node, '_PS3', nil, 0);
    Result := SwitchPowerResources(Node, False) or Result;
  end;
end;

function ReadAcpiCoolingSpeed(Node: PAmlNode; out Percent: LongWord): Boolean;
var
  Status: TAmlValue;
  Control: QWord;
  Resource: PAmlNode;
  List: TAmlValue;
begin
  Percent := 0;
  Result := False;
  if Node = nil then
    Exit;
  if (Node^.Kind <> NodePowerResource) and EvaluateChild(Node, '_FST', Status) then
  begin
    if (Status.Kind = AmlPackage) and (Status.Package^.Count >= 2) and
       ValueToInteger(Status.Package^.Elements[1], True, Control) and (Control <= FullSpeed) then
    begin
      Percent := LongWord(Control);
      Result := True;
    end;
    ReleaseValue(Status);
    if Result then
      Exit;
  end;
  Resource := Node;
  if Node^.Kind <> NodePowerResource then
  begin
    Resource := nil;
    if EvaluateChild(Node, '_PR0', List) then
    begin
      if (List.Kind = AmlPackage) and (List.Package^.Count > 0) then
        Resource := ResolveNode(List.Package^.Elements[0]);
      ReleaseValue(List);
    end;
  end;
  if (Resource = nil) or (FindChild(Resource, SegmentOf('_STA')) = nil) then
    Exit;
  if ChildInteger(Resource, '_STA', 0) <> 0 then
    Percent := FullSpeed;
  Result := True;
end;

function UpdateAcpiFanPower(Node: PAmlNode): Boolean;
var
  List, Status: TAmlValue;
  Index: LongWord;
  Resource: PAmlNode;
  State: QWord;
  AllOn: Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  if EvaluateChild(Node, '_PR0', List) then
  begin
    AllOn := True;
    Result := True;
    Index := 0;
    while (List.Kind = AmlPackage) and (Index < List.Package^.Count) do
    begin
      Resource := ResolveNode(List.Package^.Elements[Index]);
      Inc(Index);
      if (Resource = nil) or (Resource^.Kind <> NodePowerResource) then
        Continue;
      if not EvaluateChild(Resource, '_STA', Status) then
      begin
        Result := False;
        Break;
      end;
      if not ValueToInteger(Status, True, State) then
        Result := False
      else if (State and 1) = 0 then
        AllOn := False;
      ReleaseValue(Status);
    end;
    ReleaseValue(List);
    if Result and AllOn and HasMethod(Node, '_PS0') then
      Result := Run(Node, '_PS0', nil, 0);
    Exit;
  end;
  if HasMethod(Node, '_PSC') then
  begin
    Result := EvaluateChild(Node, '_PSC', Status);
    if Result then
      ReleaseValue(Status);
    Exit;
  end;
  Result := True;
end;

end.
