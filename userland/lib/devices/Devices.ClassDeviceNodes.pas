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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  The kernel's class devices (/dev/devices' class requests, shared/
  Abi.Devices.inc; docs/architecture/device-classes.md) in the tree:
  each power supply, thermal zone, cooling device, hardware monitor,
  light, sensor, radio switch, Type-C port, partner, cable and mode,
  SCSI device, card host, memory card and entropy source is a node
  under the device that published it (its device node), or under
  "Device files and interfaces" when it has none, in its class's group
  of the By type view, with its attributes as properties.
}
unit Devices.ClassDeviceNodes;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.ManagerReader;

{ Adds the class devices Reader lists: how many. }
function AddKernelClassDevices(Tree: TDeviceTree; Reader: TDeviceManagerReader): Integer;
{ "Power supply", "Thermal zone", ... }
function ClassKindName(ClassKind: LongWord): string;
function ClassKindGroup(ClassKind: LongWord): TDeviceClassGroup;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Devices.ClassDevices;

function ClassKindName(ClassKind: LongWord): string;
begin
  case ClassKind of
    DeviceClassPowerSupply: Result := 'Power supply';
    DeviceClassThermalZone: Result := 'Thermal zone';
    DeviceClassCoolingDevice: Result := 'Cooling device';
    DeviceClassHardwareMonitor: Result := 'Hardware monitor';
    DeviceClassLight: Result := 'Light';
    DeviceClassSensor: Result := 'Sensor';
    DeviceClassRadioSwitch: Result := 'Radio switch';
    DeviceClassTypecPort: Result := 'USB-C port';
    DeviceClassTypecPartner: Result := 'USB-C partner';
    DeviceClassTypecCable: Result := 'USB-C cable';
    DeviceClassTypecAltMode: Result := 'USB-C alternate mode';
    DeviceClassScsiDevice: Result := 'SCSI device';
    DeviceClassCardHost: Result := 'Card host';
    DeviceClassMemoryCard: Result := 'Memory card';
    DeviceClassEntropySource: Result := 'Entropy source';
  else
    Result := 'Class device';
  end;
end;

function ClassKindGroup(ClassKind: LongWord): TDeviceClassGroup;
begin
  case ClassKind of
    DeviceClassPowerSupply, DeviceClassCoolingDevice: Result := GroupPower;
    DeviceClassThermalZone, DeviceClassHardwareMonitor, DeviceClassSensor: Result := GroupSensors;
    DeviceClassLight: Result := GroupInput;
    DeviceClassRadioSwitch: Result := GroupNetwork;
    DeviceClassTypecPort, DeviceClassTypecPartner, DeviceClassTypecCable, DeviceClassTypecAltMode:
      Result := GroupUsbControllers;
    DeviceClassScsiDevice, DeviceClassCardHost, DeviceClassMemoryCard: Result := GroupStorage;
    DeviceClassEntropySource: Result := GroupFirmwareSecurity;
  else
    Result := GroupOther;
  end;
end;

function AttributeText(constref Attribute: TAbiClassAttribute): string;
begin
  if Attribute.Kind = ClassAttributeKindText then
    Result := FieldText(Attribute.Text)
  else
    Result := IntToStr(Attribute.Value);
end;

procedure AddAttributes(Reader: TDeviceManagerReader; Node: TDeviceNode; Id: LongWord);
var
  Page: TAbiClassDeviceAttributes;
  Index, Count, Pages: Integer;
begin
  Count := 0;
  Pages := 0;
  repeat
    Page := Default(TAbiClassDeviceAttributes);
    Page.Id := Id;
    Page.Skip := Count;
    if Reader.Control(ControlDevicesDescribeClassDevice, Page, SizeOf(Page)) <> ErrorNone then
      Exit;
    for Index := 0 to Integer(Page.Count) - 1 do
      Node.AddProperty(FieldText(Page.Attributes[Index].Name), AttributeText(Page.Attributes[Index]),
        Pos('serial', FieldText(Page.Attributes[Index].Name)) > 0);
    Inc(Count, Page.Count);
    Inc(Pages);
  until (Page.More = 0) or (Page.Count = 0) or (Pages > 64);
end;

function AddKernelClassDevices(Tree: TDeviceTree; Reader: TDeviceManagerReader): Integer;
var
  List: TAbiClassDeviceList;
  Index, Pages: Integer;
  Summary: TAbiClassDeviceSummary;
  Node: TDeviceNode;
  Parent: TDeviceNode;
  Name: string;
begin
  Result := 0;
  List := Default(TAbiClassDeviceList);
  Pages := 0;
  repeat
    if Reader.Control(ControlDevicesListClassDevices, List, SizeOf(List)) <> ErrorNone then
      Exit;
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      Summary := List.Devices[Index];
      { The control devices ("rfkill", "hwrng") are the class's, not a
        device's. }
      if FieldText(Summary.KindText) = 'control' then
        Continue;
      Name := FieldText(Summary.Name);
      Node := TDeviceNode.Create(Format('class/%d', [Summary.Id]), BusDeviceFile);
      Node.Groups := [ClassKindGroup(Summary.ClassKind)];
      Node.Name := ClassKindName(Summary.ClassKind) + ' ' + Name;
      if FieldText(Summary.KindText) <> '' then
        Node.Name := Node.Name + ' (' + FieldText(Summary.KindText) + ')';
      Node.NameSource := 'its class (' + ClassKindName(Summary.ClassKind) + ')';
      Node.Location := Name;
      Node.AddProperty('Class', ClassKindName(Summary.ClassKind));
      Node.AddProperty('Class device', Name);
      if Summary.Flags and ClassDeviceHeld <> 0 then
      begin
        Node.Status := StatusNotKnown;
        Node.StatusText := 'held while its driver restarts';
      end
      else
      begin
        Node.Status := StatusStarted;
        Node.StatusText := 'published by its driver';
      end;
      AddAttributes(Reader, Node, Summary.Id);
      Parent := nil;
      if Summary.NodeId <> 0 then
        Parent := Tree.FindKernelNode(Summary.NodeId);
      if Parent <> nil then
        Node.ParentId := Parent.Id
      else
      begin
        EnsureClassDeviceGroup(Tree);
        Node.ParentId := ClassDeviceGroupId;
      end;
      Tree.Add(Node);
      Inc(Result);
    end;
    if List.Count > 0 then
      List.AfterId := List.Devices[List.Count - 1].Id;
    Inc(Pages);
  until (List.More = 0) or (List.Count = 0) or (Pages > 64);
end;

end.
