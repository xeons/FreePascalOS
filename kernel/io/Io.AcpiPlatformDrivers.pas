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
  Platform drivers (Io.PlatformDevices' TPlatformDriver: a list of ids
  and a probe) as drivers of ACPI nodes (Io.AcpiBus) or of I2C devices
  (Io.I2cBusNodes).

  RegisterAcpiPlatformDriver makes the driver's description: its match
  table from its ids, as Linux's platform drivers have an
  acpi_match_table and an of_match_table: an ACPI or PNP id is four to
  eight capitals and digits, anything else is a device tree compatible
  string (matched through PRP0001's _DSD, and, in the device tree step,
  a device tree node's "compatible"). Its start calls the probe with the node's platform device;
  a probe that does not take the device declines it (its log says why),
  one that takes it binds it.

  The same TPlatformDriver still binds device tree devices through
  BindPlatformDriver (which leaves ACPI devices alone) until the device
  tree step.
}
unit Io.AcpiPlatformDrivers;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.PlatformDevices;

const
  MaximumAcpiPlatformDrivers = 24;
  MaximumAcpiPlatformIds = 15;

{ Registers Driver (the record must stay where it is) under Name (its
  own name when nil), binding nodes of Bus. }
procedure RegisterAcpiPlatformDriver(constref Driver: TPlatformDriver; Name: PChar; Bus: LongWord;
  Service: TDeviceService);

type
  { A platform driver's part in a stop (docs/architecture/stop-and-start.md):
    Stop quiesces the node's device (False: it could not), Remove frees
    what the driver took for it. }
  TPlatformStopRoutine = function(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
  TPlatformRemoveRoutine = procedure(Device: PPlatformDevice; Node: PDeviceNode);
  { Why this device cannot stop though the driver's others can, or nil. }
  TPlatformNodeRefusal = function(Device: PPlatformDevice): PChar;

{ After RegisterAcpiPlatformDriver: Driver can stop (Stop and Remove;
  NodeRefusal, optional, for a device that cannot), or says why not
  (Refusal, Stop nil). The device is free again for a driver once
  removed. }
procedure SetAcpiPlatformDriverStop(constref Driver: TPlatformDriver; Stop: TPlatformStopRoutine;
  Remove: TPlatformRemoveRoutine; NodeRefusal: TPlatformNodeRefusal; Refusal: PChar);
{ A match table from a nil-ended list of ids (see above); returns how
  many entries, the end not counted. }
function BuildAcpiMatches(Bus: LongWord; Ids: PPChar; Matches: PDeviceMatch; Capacity: Integer): Integer;
{ The platform device of an ACPI or I2C node, nil if it has none. }
function PlatformDeviceOfNode(Node: PDeviceNode): PPlatformDevice;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.AcpiMatching,
  Io.DeviceManager;

type
  TAcpiPlatformSlot = record
    Description: TDriverDescription;
    Matches: array[0..MaximumAcpiPlatformIds] of TDeviceMatch;
    Platform: ^TPlatformDriver;
    Stop: TPlatformStopRoutine;
    Remove: TPlatformRemoveRoutine;
    NodeRefusal: TPlatformNodeRefusal;
  end;
  PAcpiPlatformSlot = ^TAcpiPlatformSlot;

var
  Slots: array[0..MaximumAcpiPlatformDrivers - 1] of TAcpiPlatformSlot;
  SlotCount: Integer;
  GoingRoutineAdded: Boolean;

{ An ACPI or PNP id: four to eight capitals, digits and underscores
  ("PNP0501", "AMDI0010", the pseudo id "LNXCPU"); anything else
  ("ns16550a", "arm,pl011") is a device tree compatible string. }
function IsAcpiId(Text: PChar): Boolean;
var
  Index: PtrUInt;
begin
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if not (Text[Index] in ['A'..'Z', '0'..'9', '_']) then
      Exit(False);
    Inc(Index);
  end;
  Result := (Index >= 4) and (Index <= 8);
end;

function BuildAcpiMatches(Bus: LongWord; Ids: PPChar; Matches: PDeviceMatch; Capacity: Integer): Integer;
begin
  Result := 0;
  while (Ids <> nil) and (Ids^ <> nil) and (Result < Capacity - 1) do
  begin
    if IsAcpiId(Ids^) then
      Matches[Result] := AcpiIdMatch(Bus, Ids^, nil)
    else
      Matches[Result] := AcpiCompatibleMatch(Bus, Ids^, nil);
    Inc(Result);
    Inc(Ids);
  end;
  Matches[Result] := EndOfMatches;
end;

function PlatformDeviceOfNode(Node: PDeviceNode): PPlatformDevice;
begin
  Result := nil;
  if (Node <> nil) and ((Node^.Bus = DeviceBusAcpi) or (Node^.Bus = DeviceBusI2c)) then
    Result := PPlatformDevice(Node^.BusDevice);
end;

function StartPlatformNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Slot: PAcpiPlatformSlot;
  Device: PPlatformDevice;
begin
  Slot := PAcpiPlatformSlot(Node^.Driver^.BusRoutine);
  Device := PlatformDeviceOfNode(Node);
  if (Slot = nil) or (Device = nil) then
  begin
    SetNodeReason(Node, 'not a device of the namespace');
    Exit(DeviceStartDeclined);
  end;
  if Device^.DriverName <> nil then
  begin
    SetNodeReason(Node, 'another driver has the device already');
    Exit(DeviceStartDeclined);
  end;
  if not Slot^.Platform^.Probe(Device) then
  begin
    SetNodeReason(Node, 'its probe did not take the device (the log says why)');
    Exit(DeviceStartDeclined);
  end;
  Device^.DriverName := Node^.Driver^.Name;
  Result := DeviceStartOk;
end;

function StopPlatformNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Slot: PAcpiPlatformSlot;
begin
  Slot := PAcpiPlatformSlot(Node^.Driver^.BusRoutine);
  Result := Slot^.Stop(PlatformDeviceOfNode(Node), Node, Reason);
end;

procedure RemovePlatformNode(Node: PDeviceNode);
var
  Slot: PAcpiPlatformSlot;
  Device: PPlatformDevice;
begin
  Slot := PAcpiPlatformSlot(Node^.Driver^.BusRoutine);
  Device := PlatformDeviceOfNode(Node);
  if Assigned(Slot^.Remove) then
    Slot^.Remove(Device, Node);
  if Device <> nil then
    Device^.DriverName := nil;
end;

function RefusePlatformNode(Node: PDeviceNode): PChar;
var
  Slot: PAcpiPlatformSlot;
  Device: PPlatformDevice;
begin
  Result := nil;
  Slot := PAcpiPlatformSlot(Node^.Driver^.BusRoutine);
  Device := PlatformDeviceOfNode(Node);
  if Assigned(Slot^.NodeRefusal) and (Device <> nil) then
    Result := Slot^.NodeRefusal(Device);
end;

procedure SetAcpiPlatformDriverStop(constref Driver: TPlatformDriver; Stop: TPlatformStopRoutine;
  Remove: TPlatformRemoveRoutine; NodeRefusal: TPlatformNodeRefusal; Refusal: PChar);
var
  Index: Integer;
begin
  for Index := 0 to SlotCount - 1 do
    if Slots[Index].Platform = @Driver then
    begin
      Slots[Index].Stop := Stop;
      Slots[Index].Remove := Remove;
      Slots[Index].NodeRefusal := NodeRefusal;
      Slots[Index].Description.StopRefusal := Refusal;
      if Assigned(NodeRefusal) then
        Slots[Index].Description.NodeStopRefusal := @RefusePlatformNode;
      if Assigned(Stop) then
      begin
        Slots[Index].Description.StopDevice := @StopPlatformNode;
        Slots[Index].Description.RemoveDevice := @RemovePlatformNode;
      end;
    end;
end;

{ A module's platform driver went (Io.DeviceManager's driver going
  routine): its slot is cleared (nothing of the module stays in it) and
  free for the next. }
procedure ForgetPlatformDriver(Driver: PDriverDescription);
var
  Index: Integer;
begin
  for Index := 0 to SlotCount - 1 do
    if @Slots[Index].Description = Driver then
      ZeroMemory(@Slots[Index], SizeOf(Slots[Index]));
end;

procedure RegisterAcpiPlatformDriver(constref Driver: TPlatformDriver; Name: PChar; Bus: LongWord;
  Service: TDeviceService);
var
  Slot: PAcpiPlatformSlot;
  Index: Integer;
begin
  if not GoingRoutineAdded then
  begin
    AddDriverGoingRoutine(@ForgetPlatformDriver);
    GoingRoutineAdded := True;
  end;
  Slot := nil;
  for Index := 0 to SlotCount - 1 do
    if Slots[Index].Platform = nil then
    begin
      Slot := @Slots[Index];
      Break;
    end;
  if Slot = nil then
  begin
    if SlotCount >= MaximumAcpiPlatformDrivers then
      Exit;
    Slot := @Slots[SlotCount];
    Inc(SlotCount);
  end;
  Slot^.Platform := @Driver;
  BuildAcpiMatches(Bus, Driver.Ids, @Slot^.Matches[0], Length(Slot^.Matches));
  if Name = nil then
    Name := Driver.Name;
  RegisterBusDriver(Slot^.Description, Bus, Name, @Slot^.Matches[0], Service, @StartPlatformNode);
  Slot^.Description.BusRoutine := Slot;
  { The description is the module's that registered it (unregistered
    with it, its nodes swapped with it). }
  SetDriverOwnerAddress(Slot^.Description, @Driver);
end;

end.
