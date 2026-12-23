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
  The platform devices as nodes: the ACPI namespace's devices with a
  _HID ("acpi/\_SB_.PCI0.LPC0.EC0_") or the device tree's nodes
  ("dt/soc/serial@7d001000"), each under the nearest device above it in
  the namespace, or under its I2C controller when it is on an I2C bus
  (HardwareDataI2cDevice): what is connected to what. Each has its
  identifiers (_HID, _CID, _UID), its _STA, its _CRS resources, and the
  driver that took it where the kernel records one; the devices the
  kernel's ACPI support runs itself (the embedded controller, batteries,
  the lid, buttons, fans, PCI root bridges) are marked so.
}
unit Devices.PlatformNodes;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Devices.Model;

const
  AcpiGroupId = 'acpi';

function AddPlatformNode(Tree: TDeviceTree; Index: Integer; constref Device: TAbiPlatformDevice): TDeviceNode;
{ Puts the I2C device under its controller and says where it is. }
procedure AddI2cConnection(Tree: TDeviceTree; constref Connection: TAbiI2cDevice);
{ Each platform node's parent: the nearest platform device above it, or
  the ACPI namespace's node. }
procedure LinkPlatformNodes(Tree: TDeviceTree);
function PlatformNodeId(constref Device: TAbiPlatformDevice): string;
{ The node of platform device Index (as the kernel numbers them). }
function FindPlatformNode(Tree: TDeviceTree; Index: LongWord): TDeviceNode;

implementation

uses
  Classes,
  SysUtils,
  Devices.Names;

const
  PlatformIndexProperty = 'Platform device';
  I2cControllerProperty = 'I2C controller';

function TextOf(const Characters: array of Char): string;
begin
  SetString(Result, PChar(@Characters[0]), StrLen(PChar(@Characters[0])));
end;

function PlatformNodeId(constref Device: TAbiPlatformDevice): string;
begin
  if (Device.Flags and PlatformDeviceFromDeviceTree) <> 0 then
    Result := 'dt' + TextOf(Device.Path)
  else
    Result := 'acpi/' + TextOf(Device.Path);
end;

function FindPlatformNode(Tree: TDeviceTree; Index: LongWord): TDeviceNode;
var
  Position: Integer;
  Wanted: string;
begin
  Wanted := IntToStr(Index);
  for Position := 0 to Tree.Count - 1 do
    if (Tree[Position].Bus in [BusPlatform, BusDeviceTree]) and
       (Tree[Position].PropertyValue(PlatformIndexProperty) = Wanted) then
      Exit(Tree[Position]);
  Result := nil;
end;

{ The kernel runs these itself (its ACPI support), with no driver of its
  own in the platform device list. }
function IsKernelAcpiDevice(const Id: string): Boolean;
const
  Ids: array[0..9] of string = ('PNP0C09', 'PNP0C0A', 'ACPI0003', 'PNP0C0D', 'PNP0C0C', 'PNP0C0E', 'PNP0C0B',
    'PNP0A08', 'PNP0A03', 'PNP0C0F');
var
  Known: string;
begin
  for Known in Ids do
    if SameText(Known, Id) then
      Exit(True);
  Result := False;
end;

function InterruptText(constref Interrupt: TAbiPlatformInterrupt): string;
begin
  if (Interrupt.Flags and InterruptIsaIrq) <> 0 then
    Result := 'IRQ ' + IntToStr(Interrupt.Number)
  else
    Result := 'GSI ' + IntToStr(Interrupt.Number);
  if (Interrupt.Flags and InterruptLevelTriggered) <> 0 then
    Result := Result + ' level'
  else
    Result := Result + ' edge';
  if (Interrupt.Flags and InterruptActiveLow) <> 0 then
    Result := Result + ' low'
  else
    Result := Result + ' high';
  if (Interrupt.Flags and InterruptShared) <> 0 then
    Result := Result + ', shared';
end;

function StatusBitsText(Status: LongWord): string;
begin
  Result := Format('%xh', [Status]);
  if (Status and 1) <> 0 then
    Result := Result + ' present';
  if (Status and 2) <> 0 then
    Result := Result + ', enabled';
  if (Status and 4) <> 0 then
    Result := Result + ', shown in the UI';
  if (Status and 8) <> 0 then
    Result := Result + ', functioning';
  if (Status and $10) <> 0 then
    Result := Result + ', battery present';
end;

procedure AddResources(Node: TDeviceNode; constref Device: TAbiPlatformDevice);
var
  Index: Integer;
  Interrupt: TDeviceResource;
begin
  for Index := 0 to Integer(Device.MemoryCount) - 1 do
    if Index < PlatformReportRanges then
      Node.AddResource(ResourceMemory, Device.Memory[Index].Start, Device.Memory[Index].Length,
        Device.Memory[Index].Start <> 0, '_CRS');
  for Index := 0 to Integer(Device.IoCount) - 1 do
    if Index < PlatformReportRanges then
      Node.AddResource(ResourceIoPorts, Device.Io[Index].Start, Device.Io[Index].Length,
        Device.Io[Index].Start <> 0, '_CRS');
  for Index := 0 to Integer(Device.InterruptCount) - 1 do
    if Index < PlatformReportInterrupts then
    begin
      Interrupt := Node.AddResource(ResourceInterrupt, Device.Interrupts[Index].Number, 1, True,
        InterruptText(Device.Interrupts[Index]));
      Interrupt.Count := -1;
    end;
  for Index := 0 to Integer(Device.GpioCount) - 1 do
    if Index < PlatformReportGpios then
      Node.AddResource(ResourceGpio, Device.Gpios[Index].FirstPin, Device.Gpios[Index].PinCount, True,
        Format('pin %d on %s%s', [Device.Gpios[Index].FirstPin, TextOf(Device.Gpios[Index].Controller),
        BoolToStr((Device.Gpios[Index].Flags and PlatformGpioInterrupt) <> 0, ' (interrupt)', '')]));
end;

function AddPlatformNode(Tree: TDeviceTree; Index: Integer; constref Device: TAbiPlatformDevice): TDeviceNode;
var
  Node: TDeviceNode;
  HardwareId: string;
  Known: string;
  IdIndex: Integer;
  Compatible: string;
begin
  HardwareId := TextOf(Device.HardwareId);
  if (Device.Flags and PlatformDeviceFromDeviceTree) <> 0 then
    Node := TDeviceNode.Create(PlatformNodeId(Device), BusDeviceTree)
  else
    Node := TDeviceNode.Create(PlatformNodeId(Device), BusPlatform);
  Known := AcpiIdName(HardwareId);
  Node.Groups := [AcpiIdGroup(HardwareId)];
  for IdIndex := 0 to Integer(Device.CompatibleIdCount) - 1 do
  begin
    Compatible := TextOf(Device.CompatibleIds[IdIndex]);
    if Known = '' then
    begin
      Known := AcpiIdName(Compatible);
      if Known <> '' then
        Node.Groups := [AcpiIdGroup(Compatible)];
    end;
  end;
  if Known <> '' then
  begin
    Node.Name := UpperCase(Copy(Known, 1, 1)) + Copy(Known, 2, MaxInt) + ' (' + HardwareId + ')';
    Node.NameSource := 'from its hardware ID';
  end
  else
  begin
    Node.Name := HardwareId;
    Node.NameSource := 'its hardware ID';
  end;
  Node.Location := TextOf(Device.Path);
  Node.Driver := TextOf(Device.Driver);
  if Node.Driver <> '' then
  begin
    Node.Status := StatusStarted;
    Node.StatusText := 'taken by the built-in driver ' + Node.Driver;
  end
  else if ((Device.Flags and PlatformDeviceFromDeviceTree) = 0) and IsKernelAcpiDevice(HardwareId) then
  begin
    Node.Status := StatusStarted;
    Node.Driver := 'acpi';
    Node.DriverImplied := True;
    Node.StatusText := 'run by the kernel''s ACPI support';
  end
  else
  begin
    Node.Status := StatusNotKnown;
    Node.StatusText := 'the kernel records no driver for it';
  end;
  if (Device.Flags and PlatformDeviceFromDeviceTree) <> 0 then
    Node.Identifiers.Add('of:' + HardwareId)
  else
    Node.Identifiers.Add('acpi:' + HardwareId);
  for IdIndex := 0 to Integer(Device.CompatibleIdCount) - 1 do
    Node.Identifiers.Add('acpi:' + TextOf(Device.CompatibleIds[IdIndex]));
  Node.Identifiers.Add(HardwareId);
  Node.AddProperty('Hardware ID', HardwareId);
  for IdIndex := 0 to Integer(Device.CompatibleIdCount) - 1 do
    Node.AddProperty('Compatible ID', TextOf(Device.CompatibleIds[IdIndex]));
  Node.AddProperty('Unique ID', IntToStr(Device.UniqueId));
  Node.AddProperty('Path', TextOf(Device.Path));
  if (Device.Flags and PlatformDeviceFromDeviceTree) = 0 then
    Node.AddProperty('Status (_STA)', StatusBitsText(Device.Status));
  if (HardwareId = 'PNP0A08') or (HardwareId = 'PNP0A03') then
    Node.AddProperty('PCI segment', Format('%.4x', [Device.Segment]));
  Node.AddProperty(PlatformIndexProperty, IntToStr(Index));
  AddResources(Node, Device);
  Node.LogTags.Add('acpi');
  if (Node.Driver <> '') and not Node.DriverImplied then
    Node.LogTags.Add(Node.Driver);
  Node.LogMarks.Add(TextOf(Device.Path));
  Result := Tree.Add(Node);
end;

procedure AddI2cConnection(Tree: TDeviceTree; constref Connection: TAbiI2cDevice);
var
  Node: TDeviceNode;
  Controller: TDeviceNode;
  ControllerPath: string;
begin
  Node := FindPlatformNode(Tree, Connection.PlatformIndex);
  if Node = nil then
    Exit;
  ControllerPath := TextOf(Connection.Controller);
  Node.AddProperty('I2C address', Format('%sh%s at %d kHz', [LowerCase(IntToHex(Connection.Address, 2)),
    BoolToStr((Connection.Flags and I2cTenBitAddress) <> 0, ' (10-bit)', ''), Connection.Speed div 1000]));
  Node.AddProperty(I2cControllerProperty, ControllerPath);
  Node.Identifiers.Add(Format('i2c:%s:%s', [ControllerPath, LowerCase(IntToHex(Connection.Address, 2))]));
  Controller := Tree.Find('acpi/' + ControllerPath);
  if Controller <> nil then
  begin
    Controller.IsBus := True;
    if (Connection.Flags and I2cBusHasDriver) <> 0 then
      Controller.AddProperty('I2C bus', 'run by an I2C bus driver')
    else
      Controller.AddProperty('I2C bus', 'no I2C bus driver runs it');
  end;
  Node.LogTags.Add('i2c');
end;

{ The path of the device above Path ("\_SB_.PCI0" of "\_SB_.PCI0.LPC0"). }
function ParentPath(const Path: string): string;
var
  Position: Integer;
begin
  Position := LastDelimiter('./', Path);
  if Position <= 1 then
    Exit('');
  Result := Copy(Path, 1, Position - 1);
end;

procedure LinkPlatformNodes(Tree: TDeviceTree);
var
  Index: Integer;
  Node: TDeviceNode;
  Group: TDeviceNode;
  Prefix: string;
  Path: string;
  Candidate: TDeviceNode;
  Controller: string;
begin
  Group := nil;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if not (Node.Bus in [BusPlatform, BusDeviceTree]) then
      Continue;
    if Group = nil then
    begin
      Group := Tree.Find(AcpiGroupId);
      if Group = nil then
      begin
        Group := TDeviceNode.Create(AcpiGroupId, BusGroup);
        Group.Name := 'Platform devices (ACPI and device tree)';
        Group.NameSource := 'the firmware''s description of the machine';
        Group.Groups := [GroupSystem];
        Group.IsBus := True;
        Group.ParentId := RootNodeId;
        Tree.Add(Group);
      end;
    end;
    Controller := Node.PropertyValue(I2cControllerProperty);
    if (Controller <> '') and (Tree.Find('acpi/' + Controller) <> nil) then
    begin
      Node.ParentId := 'acpi/' + Controller;
      Continue;
    end;
    if Node.Bus = BusDeviceTree then
      Prefix := 'dt'
    else
      Prefix := 'acpi/';
    Path := ParentPath(Copy(Node.Id, Length(Prefix) + 1, MaxInt));
    Node.ParentId := Group.Id;
    while Path <> '' do
    begin
      Candidate := Tree.Find(Prefix + Path);
      if (Candidate <> nil) and (Candidate <> Node) then
      begin
        Node.ParentId := Candidate.Id;
        Break;
      end;
      Path := ParentPath(Path);
    end;
  end;
end;

end.
