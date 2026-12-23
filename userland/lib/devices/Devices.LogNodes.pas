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
  Nodes from the kernel log, for when the hardware data has no device
  items (a kernel before them, or a boot log brought from another
  machine): the PCI scan's lines ("[pci] 03:00.0 1002:7480 display
  controller"), the USB devices and interfaces as the hub driver
  describes them ("[usb] Port 1-3.2: device 32AC:0014, full speed" and
  "... interface 0 class 03/01/01 (HID boot keyboard), ..., driver
  hid"), and the I2C controllers and HID-over-I2C devices. This is M0's
  view: driver attribution only by what the log says.
}
unit Devices.LogNodes;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

{ Adds what Lines say; the number of nodes added. }
function AddNodesFromLog(Tree: TDeviceTree; Lines: TStrings): Integer;
{ The text after the timestamp and the tag of a kernel log line, and the
  tag ("pci"); False if the line has no tag. }
function SplitLogLine(const Line: string; out Tag, Text: string): Boolean;

implementation

uses
  SysUtils,
  Devices.Names,
  Devices.PciNodes,
  Devices.UsbNodes,
  HardwareReport.Names;

function SplitLogLine(const Line: string; out Tag, Text: string): Boolean;
var
  Rest: string;
  Close: Integer;
begin
  Tag := '';
  Text := '';
  Rest := Line;
  if (Rest <> '') and (Rest[1] = '[') then
  begin
    Close := Pos(']', Rest);
    if (Close > 0) and (Pos(' ', Trim(Copy(Rest, 2, Close - 2))) = 0) and
       (Trim(Copy(Rest, 2, Close - 2)) <> '') and (Trim(Copy(Rest, 2, Close - 2))[1] in ['0'..'9']) then
      Rest := TrimLeft(Copy(Rest, Close + 1, MaxInt));
  end;
  if (Rest = '') or (Rest[1] <> '[') then
    Exit(False);
  Close := Pos(']', Rest);
  if Close < 3 then
    Exit(False);
  Tag := Copy(Rest, 2, Close - 2);
  Text := Trim(Copy(Rest, Close + 1, MaxInt));
  Result := Pos(' ', Tag) = 0;
end;

function HexValue(const Text: string; out Value: LongWord): Boolean;
var
  Parsed: Integer;
begin
  Result := (Text <> '') and TryStrToInt('$' + Text, Parsed) and (Parsed >= 0);
  if Result then
    Value := LongWord(Parsed)
  else
    Value := 0;
end;

{ "03:00.0 1002:7480 display controller" }
function AddPciLine(Tree: TDeviceTree; const Text: string): Boolean;
var
  Bus, Device, FunctionNumber, Vendor, Product: LongWord;
  Node: TDeviceNode;
  Rest: string;
  Vendor_: string;
begin
  Result := False;
  if (Length(Text) < 18) or (Text[3] <> ':') or (Text[6] <> '.') or (Text[8] <> ' ') or (Text[13] <> ':') then
    Exit;
  if not (HexValue(Copy(Text, 1, 2), Bus) and HexValue(Copy(Text, 4, 2), Device) and
     HexValue(Copy(Text, 7, 1), FunctionNumber) and HexValue(Copy(Text, 9, 4), Vendor) and
     HexValue(Copy(Text, 14, 4), Product)) then
    Exit;
  Rest := Trim(Copy(Text, 19, MaxInt));
  Node := TDeviceNode.Create(PciNodeId(0, Bus, Device, FunctionNumber), BusPci);
  Vendor_ := VendorName(Vendor);
  if Vendor_ <> '' then
    Node.Name := Vendor_ + ' ' + Rest
  else
    Node.Name := Rest;
  Node.NameSource := 'the kernel log''s PCI scan';
  Node.Location := LowerCase(Format('PCI 0000:%.2x:%.2x.%d', [Bus, Device, FunctionNumber]));
  Node.Status := StatusNotKnown;
  Node.StatusText := 'read from the kernel log: the driver is not known';
  if Pos('bridge', Rest) > 0 then
    Node.Groups := [GroupSystem]
  else if Pos('display', Rest) > 0 then
    Node.Groups := [GroupDisplay]
  else if (Pos('NVMe', Rest) > 0) or (Pos('SATA', Rest) > 0) or (Pos('storage', Rest) > 0) then
    Node.Groups := [GroupStorage]
  else if Pos('network', Rest) > 0 then
    Node.Groups := [GroupNetwork]
  else if (Pos('audio', Rest) > 0) or (Pos('multimedia', Rest) > 0) then
    Node.Groups := [GroupSound]
  else if Pos('USB', Rest) > 0 then
    Node.Groups := [GroupUsbControllers]
  else
    Node.Groups := [GroupOther];
  Node.Identifiers.Add(Format('pci:v%.4Xd%.4X', [Vendor, Product]));
  Node.Identifiers.Add(LowerCase(Format('%.4x:%.4x', [Vendor, Product])));
  Node.AddProperty('Vendor', Format('%.4xh %s', [Vendor, Vendor_]));
  Node.AddProperty('Device', Format('%.4xh', [Product]));
  Node.LogTags.Add('pci');
  Node.LogMarks.Add(Copy(Text, 1, 7));
  Tree.Add(Node);
  Result := True;
end;

function UsbNodeOfPath(Tree: TDeviceTree; const Path: string): TDeviceNode;
var
  Hub: TDeviceNode;
  Controller: string;
  Node: TDeviceNode;
begin
  Result := Tree.Find('usb/' + Path);
  if Result <> nil then
    Exit;
  Controller := Copy(Path, 1, Pos('-', Path) - 1);
  if Tree.Find(UsbRootHubId(StrToIntDef(Controller, 0))) = nil then
  begin
    Hub := TDeviceNode.Create(UsbRootHubId(StrToIntDef(Controller, 0)), BusUsb);
    Hub.Name := 'USB root hub ' + Controller;
    Hub.NameSource := 'the kernel log';
    Hub.Groups := [GroupUsbControllers];
    Hub.IsBus := True;
    Hub.Status := StatusNotKnown;
    Hub.ParentId := RootNodeId;
    Tree.Add(Hub);
  end;
  Node := TDeviceNode.Create('usb/' + Path, BusUsb);
  Node.Location := 'USB port ' + Path;
  Node.Name := 'USB device at port ' + Path;
  Node.NameSource := 'the kernel log';
  Node.Status := StatusNotKnown;
  Node.StatusText := 'read from the kernel log';
  Node.Groups := [GroupOther];
  if LastDelimiter('.', Path) > Pos('-', Path) then
    Node.ParentId := 'usb/' + Copy(Path, 1, LastDelimiter('.', Path) - 1)
  else
    Node.ParentId := UsbRootHubId(StrToIntDef(Controller, 0));
  Node.LogTags.Add('usb');
  Node.LogMarks.Add('Port ' + Path + ':');
  Result := Tree.Add(Node);
end;

{ "Port 1-3.2: device 32AC:0014, full speed, ..." and "Port 1-3.2:
  interface 0 class 03/01/01 (HID boot keyboard), ..., driver hid" }
function AddUsbLine(Tree: TDeviceTree; const Text: string): Boolean;
var
  Colon: Integer;
  Path: string;
  Rest: string;
  Node: TDeviceNode;
  Part: TDeviceNode;
  Vendor, Product: LongWord;
  Number: Integer;
  ClassCode, Subclass, Protocol: LongWord;
  Words: string;
  Driver: string;
  Vendor_: string;
begin
  Result := False;
  if Copy(Text, 1, 5) <> 'Port ' then
    Exit;
  Colon := Pos(': ', Text);
  if Colon = 0 then
    Exit;
  Path := Copy(Text, 6, Colon - 6);
  Rest := Copy(Text, Colon + 2, MaxInt);
  if (Copy(Rest, 1, 7) = 'device ') and (Length(Rest) >= 16) and (Rest[12] = ':') and
     HexValue(Copy(Rest, 8, 4), Vendor) and HexValue(Copy(Rest, 13, 4), Product) then
  begin
    Node := UsbNodeOfPath(Tree, Path);
    Node.Identifiers.Clear;
    Node.Properties := nil;
    Node.Driver := '';
    Vendor_ := UsbVendorName(Vendor);
    if Vendor_ <> '' then
      Node.Name := Format('%s device (%.4x:%.4x)', [Vendor_, Vendor, Product])
    else
      Node.Name := Format('USB device %.4x:%.4x', [Vendor, Product]);
    Node.Identifiers.Add(Format('usb:v%.4Xp%.4X', [Vendor, Product]));
    Node.Identifiers.Add(LowerCase(Format('%.4x:%.4x', [Vendor, Product])));
    Words := Copy(Rest, 18, MaxInt);
    if Pos(' speed', Words) > 0 then
      Node.AddProperty('Speed', Trim(Copy(Words, 1, Pos(' speed', Words) - 1)));
    Exit(True);
  end;
  if Rest = 'device unplugged' then
  begin
    Node := UsbNodeOfPath(Tree, Path);
    Node.Status := StatusGone;
    Node.StatusText := 'the kernel log says it was unplugged';
    Exit(True);
  end;
  if Rest = 'device plugged in' then
  begin
    Node := UsbNodeOfPath(Tree, Path);
    if Node.Status = StatusGone then
    begin
      Node.Status := StatusNotKnown;
      Node.StatusText := 'read from the kernel log';
    end;
    Exit(True);
  end;
  if (Copy(Rest, 1, 4) = 'hub,') then
  begin
    Node := UsbNodeOfPath(Tree, Path);
    Node.IsBus := True;
    Node.Name := StringReplace(Node.Name, ' device (', ' hub (', []);
    Node.AddProperty('Hub', Trim(Copy(Rest, 5, MaxInt)));
    Exit(True);
  end;
  if (Copy(Rest, 1, 10) = 'interface ') and (Pos(' class ', Rest) > 0) then
  begin
    Number := StrToIntDef(Copy(Rest, 11, Pos(' class ', Rest) - 11), -1);
    Words := Copy(Rest, Pos(' class ', Rest) + 7, 8);
    if (Number < 0) or (Length(Words) < 8) or not (HexValue(Copy(Words, 1, 2), ClassCode) and
       HexValue(Copy(Words, 4, 2), Subclass) and HexValue(Copy(Words, 7, 2), Protocol)) then
      Exit;
    Node := UsbNodeOfPath(Tree, Path);
    { Plugged in again: the interface's node is there already. }
    Part := Tree.Find(Format('%s:1.%d', [Node.Id, Number]));
    if Part <> nil then
    begin
      Part.Identifiers.Clear;
      Part.Properties := nil;
      Part.LogMarks.Clear;
      Part.LogTags.Clear;
    end
    else
    begin
      Part := TDeviceNode.Create(Format('%s:1.%d', [Node.Id, Number]), BusUsb);
      Tree.Add(Part);
    end;
    Part.ParentId := Node.Id;
    Part.IsPart := True;
    Part.Name := Format('Interface %d: %s', [Number, UsbClassName(ClassCode, Subclass, Protocol)]);
    Part.NameSource := 'from its class codes';
    Part.Location := Format('%s, interface %d', [Node.Location, Number]);
    Part.Groups := [UsbClassGroup(ClassCode, Subclass, Protocol)];
    if Node.Groups = [GroupOther] then
      Node.Groups := [];
    Include(Node.Groups, UsbClassGroup(ClassCode, Subclass, Protocol));
    Part.AddProperty('Class', Format('%.2x/%.2x/%.2x (%s)', [ClassCode, Subclass, Protocol,
      UsbClassName(ClassCode, Subclass, Protocol)]));
    Part.Identifiers.Add(Format('usb:ic%.2Xisc%.2Xip%.2X', [ClassCode, Subclass, Protocol]));
    Driver := '';
    if Pos(', driver ', Rest) > 0 then
      Driver := Trim(Copy(Rest, Pos(', driver ', Rest) + 9, MaxInt));
    if Driver <> '' then
    begin
      Part.Driver := Driver;
      Part.Status := StatusStarted;
      Part.StatusText := 'the kernel log says the class driver ' + Driver + ' took it';
      Node.Status := StatusStarted;
      if Node.Driver = '' then
        Node.Driver := Driver
      else if Pos(Driver, Node.Driver) = 0 then
        Node.Driver := Node.Driver + ', ' + Driver;
      Node.StatusText := 'the kernel log names a class driver';
    end
    else if Pos('no driver', Rest) > 0 then
    begin
      Part.Status := StatusNoDriver;
      Part.StatusText := 'the kernel log says no class driver took it';
      if Node.Status = StatusNotKnown then
      begin
        Node.Status := StatusNoDriver;
        Node.StatusText := 'the kernel log names no class driver';
      end;
    end;
    Part.LogTags.Add('usb');
    Part.LogMarks.AddStrings(Node.LogMarks);
    Exit(True);
  end;
end;

{ "\_SB_.I2CD.TPAD (PIXA3854): on \_SB.I2CD at address 0x2C, 400000 Hz"
  or "DesignWare controller \_SB_.I2CD (AMDI0010) at ...: registered" }
function AddI2cLine(Tree: TDeviceTree; const Tag, Text: string): Boolean;
var
  Path: string;
  HardwareId: string;
  Rest: string;
  Node: TDeviceNode;
  Controller: string;
  Open, Close: Integer;
  Words: string;
begin
  Result := False;
  Rest := Text;
  if Copy(Rest, 1, 22) = 'DesignWare controller ' then
    Delete(Rest, 1, 22)
  else if Tag <> 'i2c-hid' then
    Exit;
  Open := Pos(' (', Rest);
  Close := Pos(')', Rest);
  if (Open < 2) or (Close < Open) or (Rest[1] <> '\') then
    Exit;
  Path := Copy(Rest, 1, Open - 1);
  HardwareId := Copy(Rest, Open + 2, Close - Open - 2);
  if Tree.Find('acpi/' + Path) <> nil then
    Exit(True);
  Node := TDeviceNode.Create('acpi/' + Path, BusPlatform);
  if AcpiIdName(HardwareId) <> '' then
    Node.Name := AcpiIdName(HardwareId) + ' (' + HardwareId + ')'
  else if Tag = 'i2c-hid' then
    Node.Name := 'HID over I2C device (' + HardwareId + ')'
  else
    Node.Name := 'I2C controller (' + HardwareId + ')';
  Node.NameSource := 'the kernel log';
  Node.Location := Path;
  Node.Identifiers.Add('acpi:' + HardwareId);
  Node.AddProperty('Hardware ID', HardwareId);
  Node.Status := StatusStarted;
  Node.LogTags.Add(Tag);
  Node.LogMarks.Add(Path);
  if Tag = 'i2c-hid' then
  begin
    Node.Groups := [GroupInput];
    Node.Driver := 'i2c-hid';
    Node.StatusText := 'the kernel log shows the HID over I2C driver with it';
    Words := Copy(Rest, Close + 1, MaxInt);
    if Pos(' on ', Words) > 0 then
    begin
      Controller := Copy(Words, Pos(' on ', Words) + 4, MaxInt);
      if Pos(' at address ', Controller) > 0 then
      begin
        Node.AddProperty('I2C address', Trim(Copy(Controller, Pos(' at address ', Controller) + 12, MaxInt)));
        Controller := Copy(Controller, 1, Pos(' at address ', Controller) - 1);
      end;
      Node.AddProperty('I2C controller', Controller);
      { The log writes the controller's path with its first segment
        unpadded ("\_SB.I2CD"); the node has it as ACPI names it. }
      Controller := StringReplace(Controller, '\_SB.', '\_SB_.', []);
      if Tree.Find('acpi/' + Controller) <> nil then
        Node.ParentId := 'acpi/' + Controller;
    end;
  end
  else
  begin
    Node.Groups := [GroupSystem];
    Node.Driver := 'i2c-designware';
    Node.IsBus := True;
    Node.StatusText := 'the kernel log shows the DesignWare I2C driver with it';
  end;
  Tree.Add(Node);
  Result := True;
end;

function AddNodesFromLog(Tree: TDeviceTree; Lines: TStrings): Integer;
var
  Line: string;
  Tag, Text: string;
  Before: Integer;
begin
  Before := Tree.Count;
  for Line in Lines do
  begin
    if not SplitLogLine(Line, Tag, Text) then
      Continue;
    if Tag = 'pci' then
      AddPciLine(Tree, Text)
    else if Tag = 'usb' then
      AddUsbLine(Tree, Text)
    else if (Tag = 'i2c') or (Tag = 'i2c-hid') then
      AddI2cLine(Tree, Tag, Text);
  end;
  LinkPciNodes(Tree);
  Result := Tree.Count - Before;
end;

end.
