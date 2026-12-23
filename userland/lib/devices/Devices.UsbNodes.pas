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
  The USB devices as nodes: a root hub for each host controller
  ("usb/1", under the controller's PCI function), each device under the
  hub it is on ("usb/1-3.2", the kernel's port path), and each of its
  interfaces under it ("usb/1-3.2:1.0": configuration 1, interface 0),
  with the class driver that took the interface (from the kernel's
  binding, HardwareDataUsbDevice): "no driver" when none did.
}
unit Devices.UsbNodes;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.Model;

type
  TUsbDeviceList = array of TAbiUsbDevice;
  TUsbConfigurationList = array of TBytes;

{ Adds the root hubs, devices and interfaces of Devices (Configurations
  holds each one's configuration descriptor, empty if not read). }
procedure AddUsbNodes(Tree: TDeviceTree; const Devices: TUsbDeviceList; const Configurations: TUsbConfigurationList);
function UsbRootHubId(Controller: LongWord): string;

implementation

uses
  Classes,
  Devices.Names,
  Devices.UsbDescriptors,
  Devices.PciNodes;

function UsbRootHubId(Controller: LongWord): string;
begin
  Result := 'usb/' + IntToStr(Controller);
end;

function TextOf(const Characters: array of Char): string;
begin
  SetString(Result, PChar(@Characters[0]), StrLen(PChar(@Characters[0])));
end;

procedure AddRootHub(Tree: TDeviceTree; constref Device: TAbiUsbDevice);
var
  Hub: TDeviceNode;
begin
  if Tree.Find(UsbRootHubId(Device.Controller)) <> nil then
    Exit;
  Hub := TDeviceNode.Create(UsbRootHubId(Device.Controller), BusUsb);
  Hub.Name := 'USB root hub ' + IntToStr(Device.Controller);
  Hub.NameSource := 'the host controller''s ports';
  Hub.Location := 'USB controller ' + IntToStr(Device.Controller);
  Hub.Groups := [GroupUsbControllers];
  Hub.IsBus := True;
  Hub.Status := StatusStarted;
  Hub.Driver := 'xhci';
  Hub.DriverImplied := True;
  Hub.StatusText := 'the host controller''s root ports';
  if Device.ControllerSegment <> $FFFF then
    Hub.ParentId := PciNodeId(Device.ControllerSegment, Device.ControllerBus, Device.ControllerDevice,
      Device.ControllerFunction)
  else
    Hub.ParentId := RootNodeId;
  Hub.LogTags.Add('usb');
  Hub.LogTags.Add('xhci');
  Tree.Add(Hub);
end;

function DeviceName(constref Fields: TUsbDeviceFields; const Interfaces: TUsbInterfaceSummaries;
  IsHub: Boolean): string;
var
  Vendor: string;
  Kind: string;
begin
  Vendor := UsbVendorName(Fields.VendorId);
  if IsHub then
    Kind := Format('USB %d hub', [Fields.UsbVersion shr 8])
  else if Fields.DeviceClass <> 0 then
    Kind := UsbClassName(Fields.DeviceClass, Fields.DeviceSubclass, Fields.DeviceProtocol) + ' device'
  else if Length(Interfaces) > 0 then
    Kind := UsbClassName(Interfaces[0].InterfaceClass, Interfaces[0].Subclass, Interfaces[0].Protocol) + ' device'
  else
    Kind := 'USB device';
  if Vendor <> '' then
    Result := Vendor + ' ' + Kind
  else
    Result := Format('%s (%.4x:%.4x)', [Kind, Fields.VendorId, Fields.ProductId]);
end;

function InterfaceDriver(constref Device: TAbiUsbDevice; Number: Byte): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to UsbReportInterfaces - 1 do
    if (LongWord(Index) < Device.InterfaceCount) and (Device.InterfaceNumbers[Index] = Number) then
      Exit(TextOf(Device.InterfaceDrivers[Index]));
end;

procedure AddInterfaceNode(Tree: TDeviceTree; Parent: TDeviceNode; constref Device: TAbiUsbDevice;
  constref Fields: TUsbDeviceFields; constref Summary: TUsbInterfaceSummary);
var
  Node: TDeviceNode;
  Endpoint: string;
  Endpoints: string;
begin
  Node := TDeviceNode.Create(Format('%s:%d.%d', [Parent.Id, Device.ConfigurationValue, Summary.Number]), BusUsb);
  Node.ParentId := Parent.Id;
  Node.IsPart := True;
  Node.Name := Format('Interface %d: %s', [Summary.Number, UsbClassName(Summary.InterfaceClass, Summary.Subclass,
    Summary.Protocol)]);
  Node.NameSource := 'from its class codes';
  Node.Location := Format('%s, interface %d', [Parent.Location, Summary.Number]);
  Node.Groups := [UsbClassGroup(Summary.InterfaceClass, Summary.Subclass, Summary.Protocol)];
  Node.Driver := InterfaceDriver(Device, Summary.Number);
  if Node.Driver <> '' then
  begin
    Node.Status := StatusStarted;
    Node.StatusText := 'taken by the class driver ' + Node.Driver;
  end
  else
  begin
    Node.Status := StatusNoDriver;
    Node.StatusText := 'no class driver took this interface';
  end;
  Node.Identifiers.Add(Format('usb:v%.4Xp%.4Xd%.4Xdc%.2Xdsc%.2Xdp%.2Xic%.2Xisc%.2Xip%.2Xin%.2X',
    [Fields.VendorId, Fields.ProductId, Fields.DeviceRelease, Fields.DeviceClass, Fields.DeviceSubclass,
    Fields.DeviceProtocol, Summary.InterfaceClass, Summary.Subclass, Summary.Protocol, Summary.Number]));
  Node.Identifiers.Add(Format('usb:ic%.2Xisc%.2Xip%.2X', [Summary.InterfaceClass, Summary.Subclass,
    Summary.Protocol]));
  Node.AddProperty('Class', Format('%.2x/%.2x/%.2x (%s)', [Summary.InterfaceClass, Summary.Subclass,
    Summary.Protocol, UsbClassName(Summary.InterfaceClass, Summary.Subclass, Summary.Protocol)]));
  if Summary.SettingCount > 1 then
    Node.AddProperty('Alternate settings', IntToStr(Summary.SettingCount));
  Endpoints := '';
  for Endpoint in Summary.Endpoints do
  begin
    if Endpoints <> '' then
      Endpoints := Endpoints + '; ';
    Endpoints := Endpoints + Endpoint;
  end;
  if Endpoints = '' then
    Endpoints := 'none';
  Node.AddProperty('Endpoints', Endpoints);
  Node.LogTags.Add('usb');
  if Node.Driver <> '' then
    Node.LogTags.Add(Node.Driver);
  Node.LogMarks.AddStrings(Parent.LogMarks);
  Tree.Add(Node);
end;

procedure AddDeviceNode(Tree: TDeviceTree; constref Device: TAbiUsbDevice; const Configuration: TBytes;
  const ParentId: string);
var
  Node: TDeviceNode;
  Fields: TUsbDeviceFields;
  Interfaces: TUsbInterfaceSummaries;
  Path: string;
  Index: Integer;
  Claimed: Integer;
  Drivers: TStringList;
  Driver: string;
begin
  DecodeDeviceDescriptor(Device.DeviceDescriptor, Fields);
  Interfaces := ConfigurationInterfaces(Configuration);
  Path := UsbPortPath(TextOf(Device.Location));
  Node := TDeviceNode.Create('usb/' + Path, BusUsb);
  Node.ParentId := ParentId;
  Node.IsBus := Device.HubPortCount > 0;
  Node.Name := DeviceName(Fields, Interfaces, Node.IsBus);
  Node.NameSource := 'from its vendor and class codes';
  Node.Location := 'USB port ' + Path;
  Node.Groups := [];
  for Index := 0 to High(Interfaces) do
    Include(Node.Groups, UsbClassGroup(Interfaces[Index].InterfaceClass, Interfaces[Index].Subclass,
      Interfaces[Index].Protocol));
  if Node.Groups = [] then
    Node.Groups := [GroupOther];
  Drivers := TStringList.Create;
  try
    Drivers.Sorted := True;
    Drivers.Duplicates := dupIgnore;
    Claimed := 0;
    for Index := 0 to High(Interfaces) do
    begin
      Driver := InterfaceDriver(Device, Interfaces[Index].Number);
      if Driver <> '' then
      begin
        Inc(Claimed);
        Drivers.Add(Driver);
      end;
    end;
    Node.Driver := StringReplace(Trim(Drivers.CommaText), ',', ', ', [rfReplaceAll]);
  finally
    Drivers.Free;
  end;
  if Claimed > 0 then
  begin
    Node.Status := StatusStarted;
    if Claimed = Length(Interfaces) then
      Node.StatusText := 'every interface has a class driver'
    else
      Node.StatusText := Format('%d of %d interfaces have a class driver', [Claimed, Length(Interfaces)]);
  end
  else
  begin
    Node.Status := StatusNoDriver;
    Node.StatusText := 'no class driver took any of its interfaces';
  end;
  Node.Identifiers.Add(Format('usb:v%.4Xp%.4Xd%.4X', [Fields.VendorId, Fields.ProductId, Fields.DeviceRelease]));
  Node.Identifiers.Add(Format('usb:v%.4Xp%.4X', [Fields.VendorId, Fields.ProductId]));
  Node.Identifiers.Add(LowerCase(Format('%.4x:%.4x', [Fields.VendorId, Fields.ProductId])));
  Node.AddProperty('Vendor', Format('%.4xh %s', [Fields.VendorId, UsbVendorName(Fields.VendorId)]));
  Node.AddProperty('Product', Format('%.4xh', [Fields.ProductId]));
  Node.AddProperty('Release', BcdText(Fields.DeviceRelease));
  Node.AddProperty('USB version', BcdText(Fields.UsbVersion));
  Node.AddProperty('Speed', UsbSpeedText(Device.Speed));
  if Fields.DeviceClass <> 0 then
    Node.AddProperty('Device class', Format('%.2x/%.2x/%.2x (%s)', [Fields.DeviceClass, Fields.DeviceSubclass,
      Fields.DeviceProtocol, UsbClassName(Fields.DeviceClass, Fields.DeviceSubclass, Fields.DeviceProtocol)]));
  Node.AddProperty('Control packets', Format('%d bytes', [Fields.ControlPacketSize]));
  if Device.HubPortCount > 0 then
    Node.AddProperty('Ports', IntToStr(Device.HubPortCount));
  Node.AddProperty('Configuration', Format('%d of %d', [Device.ConfigurationValue, Fields.ConfigurationCount]));
  Node.AddProperty('Slot', IntToStr(Device.SlotId));
  if Fields.HasSerialNumber then
    Node.AddProperty('Serial number', 'has one (not read yet)');
  Node.Details.Add(Format('Device descriptor: USB %s, class %.2x/%.2x/%.2x, %.4x:%.4x release %s, ' +
    'control packets %d bytes, %d configurations', [BcdText(Fields.UsbVersion), Fields.DeviceClass,
    Fields.DeviceSubclass, Fields.DeviceProtocol, Fields.VendorId, Fields.ProductId, BcdText(Fields.DeviceRelease),
    Fields.ControlPacketSize, Fields.ConfigurationCount]));
  if Length(Configuration) > 0 then
    DescribeConfiguration(Configuration, Node.Details)
  else
    Node.Details.Add('No configuration descriptor kept.');
  Node.LogTags.Add('usb');
  Node.LogMarks.Add('Port ' + Path + ':');
  Node.LogMarks.Add('Port ' + Path + ' ');
  Tree.Add(Node);
  for Index := 0 to High(Interfaces) do
    AddInterfaceNode(Tree, Node, Device, Fields, Interfaces[Index]);
end;

procedure AddUsbNodes(Tree: TDeviceTree; const Devices: TUsbDeviceList; const Configurations: TUsbConfigurationList);
var
  Index: Integer;
  Other: Integer;
  ParentId: string;
  Configuration: TBytes;
begin
  for Index := 0 to High(Devices) do
  begin
    AddRootHub(Tree, Devices[Index]);
    ParentId := UsbRootHubId(Devices[Index].Controller);
    if Devices[Index].ParentSlot <> 0 then
      for Other := 0 to High(Devices) do
        if (Devices[Other].Controller = Devices[Index].Controller) and
           (Devices[Other].SlotId = Devices[Index].ParentSlot) then
          ParentId := 'usb/' + UsbPortPath(TextOf(Devices[Other].Location));
    Configuration := nil;
    if Index <= High(Configurations) then
      Configuration := Configurations[Index];
    AddDeviceNode(Tree, Devices[Index], Configuration, ParentId);
  end;
end;

end.
