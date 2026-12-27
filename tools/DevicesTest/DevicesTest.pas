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
  libdevices on the host: a made-up machine recorded as the kernel's
  hardware data would give it (DevicesTest.Records) read into the
  device tree - PCI by connection with drivers and capabilities, USB
  devices, interfaces and descriptors, ACPI and I2C devices, interrupt
  attribution, class devices - and its views, filter, JSON both ways,
  diff, placeholders and the Log tab's filter; then the Framework 16's
  kernel log (fixtures/framework-16-kernel.log, its PCI, USB and I2C
  lines only) read the way a boot log from another machine is; and the
  device manager's records laid over the made-up machine
  (DevicesTest.Manager); and the hardware report's decoders, writer and
  driver coverage summary (DevicesTest.Report).

  DevicesTest FIXTURES_FOLDER SCRATCH_FOLDER
}
program DevicesTest;

{$mode objfpc}
{$H+}

uses
  Classes,
  SysUtils,
  TestChecks,
  Json.Values,
  Devices.Model,
  Devices.HardwareReader,
  Devices.Source,
  Devices.Views,
  Devices.Json,
  Devices.TextOutput,
  Devices.KernelLog,
  Devices.Placeholders,
  Devices.Diff,
  Devices.LogNodes,
  Devices.UsbDescriptors,
  DevicesTest.Records,
  DevicesTest.Manager,
  DevicesTest.Report;

function ReadRecording(const Folder: string; Tree: TDeviceTree): Boolean;
var
  Source: TDeviceSource;
begin
  Source := THardwareDataSource.Create(TRecordedHardwareReader.Create(Folder), True);
  try
    Result := Source.ReadTree(Tree);
  finally
    Source.Free;
  end;
end;

function ParentOf(Tree: TDeviceTree; const Id: string): string;
var
  Node: TDeviceNode;
begin
  Node := Tree.Find(Id);
  if (Node = nil) or (Node.Parent = nil) then
    Exit('');
  Result := Node.Parent.Id;
end;

function FindItem(Item: TDeviceViewItem; const Key: string): TDeviceViewItem;
var
  Index: Integer;
begin
  if Item.Key = Key then
    Exit(Item);
  for Index := 0 to Item.Count - 1 do
  begin
    Result := FindItem(Item[Index], Key);
    if Result <> nil then
      Exit;
  end;
  Result := nil;
end;

function CountItems(Item: TDeviceViewItem): Integer;
var
  Index: Integer;
begin
  Result := Item.Count;
  for Index := 0 to Item.Count - 1 do
    Inc(Result, CountItems(Item[Index]));
end;

procedure CheckSynthetic(const Scratch: string);
var
  Folder: string;
  Tree: TDeviceTree;
  Node: TDeviceNode;
  View: TDeviceViewItem;
  Group: TDeviceViewItem;
  Filter: TDeviceFilter;
  Json: TJsonObject;
  Options: TDeviceJsonOptions;
  Copy: TDeviceTree;
  Lines: TStringList;
  Log: TStringList;
  Text: string;
  Index: Integer;
  Found: Boolean;
begin
  Folder := IncludeTrailingPathDelimiter(Scratch) + 'synthetic';
  WriteSyntheticRecording(Folder, False);
  Tree := TDeviceTree.Create;
  try
    Check(ReadRecording(Folder, Tree), 'the recording reads');
    Check(not Tree.ReadAsRoot, 'not read as root');
    CheckDriverCoverage(Tree);
    { PCI }
    Check(Tree.Find('pci/0000:01:00.0') <> nil, 'the NVMe drive is a node');
    Check(ParentOf(Tree, 'pci/0000:01:00.0') = 'pci/0000:00:1c.0', 'the NVMe drive is behind its root port');
    Check(ParentOf(Tree, 'pci/0000:00:1c.0') = 'pci/0000:00', 'the root port is on root bus 00');
    Check(ParentOf(Tree, 'pci/0000:00') = RootNodeId, 'the root bus is the machine''s');
    Node := Tree.Find('pci/0000:01:00.0');
    if Node <> nil then
    begin
      Check((Node.Status = StatusStarted) and (Node.Driver = 'nvme'), 'nvme took the drive');
      Check(GroupStorage in Node.Groups, 'the drive is storage');
      Check(Node.Identifiers.IndexOf('pci:v144Dd0000A808') < 0, 'identifiers are four digits wide');
      Check(Node.Identifiers.IndexOf('pci:v144DdA808') >= 0, 'the vendor and device identifier');
      Check(Node.Identifiers.IndexOf('pci:c010802') >= 0, 'the class identifier');
      Check(Pos('MSI-X', Node.PropertyValue('Capabilities')) > 0, 'capabilities by name');
      Check(Pos('x4', Node.PropertyValue('PCI Express link')) > 0, 'the link width');
      Check(Pos('MSI-X', Node.PropertyValue('Interrupts')) > 0, 'MSI-X is on');
      Check((Node.ResourceCount >= 2) and (Node.Resources[0].Kind = ResourceMemory) and
        not Node.Resources[0].HasAddress and (Node.Resources[0].Length = 16384), 'BAR 0 by size only');
      Found := False;
      for Index := 0 to Node.ResourceCount - 1 do
        if (Node.Resources[Index].Kind = ResourceInterrupt) and (Node.Resources[Index].Count = 1234) then
          Found := True;
      Check(Found, 'the message interrupt is the drive''s, with its count');
    end;
    Node := Tree.Find('pci/0000:00:1f.3');
    Check((Node <> nil) and (Node.Status = StatusNoDriver), 'the audio controller has no driver');
    Node := Tree.Find('pci/0000:00:00.0');
    Check((Node <> nil) and (Node.Status = StatusStarted) and Node.DriverImplied, 'a host bridge is the core''s');
    { USB }
    Check(ParentOf(Tree, 'usb/1') = 'pci/0000:00:14.0', 'the root hub is under its controller');
    Check(ParentOf(Tree, 'usb/1-2') = 'usb/1', 'the hub is on the root hub');
    Check(ParentOf(Tree, 'usb/1-2.1') = 'usb/1-2', 'the keyboard is on the hub');
    Check(ParentOf(Tree, 'usb/1-2.1:1.0') = 'usb/1-2.1', 'the keyboard''s interface is a part of it');
    Node := Tree.Find('usb/1-2.1');
    if Node <> nil then
    begin
      Check(Pos('Logitech', Node.Name) > 0, 'the keyboard is named by its vendor: ' + Node.Name);
      Check(Node.Identifiers.IndexOf('usb:v046DpC31C') >= 0, 'the keyboard''s identifier');
      Check(GroupInput in Node.Groups, 'the keyboard is input');
      Check(Node.Status = StatusStarted, 'the keyboard has a class driver');
      Check(Pos('HID 1.11', Node.Details.Text) > 0, 'the HID descriptor decoded');
      Check(Pos('Endpoint 81 interrupt IN 8 bytes', Node.Details.Text) > 0, 'the endpoint decoded');
    end;
    Node := Tree.Find('usb/1-2.1:1.0');
    Check((Node <> nil) and (Node.Driver = 'hid') and Node.IsPart, 'hid took interface 0');
    Node := Tree.Find('usb/1-3');
    Check((Node <> nil) and (Node.Status = StatusNoDriver), 'the vendor device has no driver');
    Node := Tree.Find('usb/1-3:1.0');
    Check((Node <> nil) and (Node.Status = StatusNoDriver), 'its interface has none either');
    { Platform and I2C }
    Check(ParentOf(Tree, 'acpi/\_SB_.I2CA.TPAD') = 'acpi/\_SB_.I2CA', 'the touchpad is on its I2C controller');
    Check(ParentOf(Tree, 'acpi/\_SB_.PCI0.LPC0.EC0_') = 'acpi/\_SB_.PCI0', 'the EC is under the root bridge');
    Node := Tree.Find('acpi/\_SB_.I2CA.TPAD');
    if Node <> nil then
    begin
      Check(Pos('2ch', Node.PropertyValue('I2C address')) = 1, 'the I2C address');
      Check(GroupInput in Node.Groups, 'HID over I2C is input (by its compatible ID)');
      Check(Node.Driver = 'i2c-hid', 'i2c-hid took it');
    end;
    Node := Tree.Find('acpi/\_SB_.PCI0.LPC0.EC0_');
    Check((Node <> nil) and Node.DriverImplied and (Node.Status = StatusStarted), 'the EC is the kernel''s own');
    Node := Tree.Find('acpi/\_SB_.TPM_');
    Check((Node <> nil) and (Node.Status = StatusNotKnown) and (GroupFirmwareSecurity in Node.Groups),
      'the TPM: security, driver not known');
    Node := Tree.Find('acpi/\_SB_.I2CA');
    Found := False;
    if Node <> nil then
      for Index := 0 to Node.ResourceCount - 1 do
        if (Node.Resources[Index].Kind = ResourceInterrupt) and (Node.Resources[Index].Count = 5) then
          Found := True;
    Check(Found, 'IRQ 10 of the I2C controller''s _CRS got its count');
    Check(Tree.InterruptCount = 3, 'three interrupt sources');
    if Tree.InterruptCount = 3 then
      Check(Pos('acpi', Tree.Interrupts[0].OwnerText) > 0, 'a shared line lists every owner');
    { Class devices }
    Node := Tree.Find('net/eth0');
    Check((Node <> nil) and (GroupNetwork in Node.Groups), 'the network interface');
    Node := Tree.Find('dev/audio0');
    Check((Node <> nil) and (GroupSound in Node.Groups), 'the sound device file');
    { Views }
    View := BuildView(Tree, ViewByType, NoFilter);
    try
      Group := FindItem(View, 'group/storage');
      Check((Group <> nil) and (FindItem(Group, 'pci/0000:01:00.0') <> nil), 'By type: the drive under Storage');
      Check((Group <> nil) and (FindItem(Group, 'dev/disk0') <> nil), 'By type: the disk file under Storage');
      Check(FindItem(View, 'usb/1-2.1:1.0') = nil, 'By type: interfaces are not devices of their own');
      Check(View.Count > 4, 'By type: several groups');
    finally
      View.Free;
    end;
    Filter := NoFilter;
    Filter.Text := 'nvme';
    View := BuildView(Tree, ViewByConnection, Filter);
    try
      Check(FindItem(View, 'pci/0000:01:00.0') <> nil, 'search: the match');
      Check(FindItem(View, 'pci/0000:00:1c.0') <> nil, 'search: its bridge stays');
      Check(FindItem(View, 'usb/1-2') = nil, 'search: the rest goes');
    finally
      View.Free;
    end;
    Filter := NoFilter;
    Filter.ProblemsOnly := True;
    View := BuildView(Tree, ViewByType, Filter);
    try
      Check(FindItem(View, 'pci/0000:00:1f.3') <> nil, 'needs attention: the audio controller');
      Check(FindItem(View, 'pci/0000:01:00.0') = nil, 'needs attention: not the drive');
    finally
      View.Free;
    end;
    View := BuildView(Tree, ViewByResource, NoFilter);
    try
      Group := FindItem(View, 'group/interrupts');
      Check((Group <> nil) and (FindItem(Group, 'vector/49') <> nil), 'By resource: the drive''s vector');
      Group := FindItem(View, 'group/ports');
      Check((Group <> nil) and (Group.Count = 2), 'By resource: the EC''s two ports');
      Lines := TStringList.Create;
      try
        WriteView(View, ViewByResource, Lines);
        Check(Pos('1234 interrupts', Lines.Text) > 0, 'By resource as text has the counts');
      finally
        Lines.Free;
      end;
    finally
      View.Free;
    end;
    { JSON both ways, and diff }
    Options := DefaultJsonOptions;
    Json := TreeToJson(Tree, Options);
    Copy := TDeviceTree.Create;
    try
      Check(TreeFromJson(Json, Copy), 'the JSON reads back');
      Check(Copy.Count = Tree.Count, Format('as many devices (%d, %d)', [Copy.Count, Tree.Count]));
      Check(ParentOf(Copy, 'usb/1-2.1') = 'usb/1-2', 'with the connections');
      Lines := TStringList.Create;
      try
        Check(DiffTrees(Tree, Copy, Lines) = 0, 'no differences with itself: ' + Lines.Text);
        Node := Copy.Find('pci/0000:00:1f.3');
        if Node <> nil then
        begin
          Node.Driver := 'hda';
          Node.Status := StatusStarted;
        end;
        Lines.Clear;
        Check(DiffTrees(Tree, Copy, Lines) = 2, 'a driver and a status changed');
        Check(Pos('driver:  -> hda', Lines.Text) > 0, 'the change named');
      finally
        Lines.Free;
      end;
    finally
      Copy.Free;
      Json.Free;
    end;
    Options.IncludeIdentifiers := False;
    Json := TreeToJson(Tree, Options);
    try
      Text := Json.ToJson;
      Check(Pos('52:54:00:12:34:56', Text) = 0, 'placeholders: no hardware address');
      Check(Pos('address-1', Text) > 0, 'placeholders: its placeholder');
    finally
      Json.Free;
    end;
    { The Log tab }
    Log := TStringList.Create;
    try
      Log.LoadFromFile(IncludeTrailingPathDelimiter(Folder) + 'kernel.log');
      Lines := LogLinesFor(Tree.Find('pci/0000:01:00.0'), Log);
      try
        Check(Lines.Count = 2, Format('the drive''s log lines: the scan and nvme (%d)', [Lines.Count]));
      finally
        Lines.Free;
      end;
      Lines := LogLinesFor(Tree.Find('usb/1-2.1'), Log);
      try
        Check(Lines.Count = 1, 'the keyboard''s log line');
      finally
        Lines.Free;
      end;
    finally
      Log.Free;
    end;
    { Text }
    Lines := TStringList.Create;
    try
      WriteSummary(Tree, Lines);
      Check(Pos('without', Lines.Text) > 0, 'the summary');
      Lines.Clear;
      WriteNode(Tree.Find('pci/0000:01:00.0'), Lines, nil, False);
      Check(Pos('Driver:      nvme', Lines.Text) > 0, 'show: the driver');
    finally
      Lines.Free;
    end;
  finally
    Tree.Free;
  end;
end;

procedure CheckPlaceholders;
var
  Placeholders: TPlaceholders;
begin
  Placeholders := TPlaceholders.Create;
  try
    Check(Placeholders.ScrubLine('MAC 8c:16:45:AA:bb:cc up') = 'MAC address-1 up', 'a hardware address');
    Check(Placeholders.ScrubLine('again 8C:16:45:aa:BB:CC') = 'again address-1', 'the same one again');
    Check(Placeholders.ScrubLine('saved in /home/alice/reports/x') = 'saved in /home/user-1/reports/x', 'a user name');
    Check(Placeholders.ScrubLine('      serial: ABC123XYZ') = '      serial: serial-1', 'an EDID serial');
    Check(Placeholders.ScrubLine('Serial number: 0x1234, revision 2') = 'Serial number: serial-2, revision 2',
      'a serial number field');
    Check(Placeholders.ScrubLine('serial bus controller') = 'serial bus controller', 'not a serial bus');
  finally
    Placeholders.Free;
  end;
end;

procedure CheckDescriptors;
const
  Configuration: array[0..33] of Byte = ($09, $02, $22, $00, $02, $01, $00, $A0, $32,
    $09, $04, $00, $00, $01, $03, $01, $01, $00,
    $07, $05, $81, $03, $08, $00, $0A,
    $09, $04, $01, $00, $00, $08, $06, $50, $00);
var
  Bytes: TBytes;
  Interfaces: TUsbInterfaceSummaries;
  Fields: TUsbDeviceFields;
  Lines: TStringList;
begin
  SetLength(Bytes, Length(Configuration));
  Move(Configuration[0], Bytes[0], Length(Configuration));
  Interfaces := ConfigurationInterfaces(Bytes);
  Check(Length(Interfaces) = 2, 'two interfaces');
  if Length(Interfaces) = 2 then
  begin
    Check((Interfaces[0].InterfaceClass = 3) and (Length(Interfaces[0].Endpoints) = 1), 'the HID one, its endpoint');
    Check(Interfaces[1].Protocol = $50, 'the storage one');
  end;
  Bytes := Copy(Bytes, 0, 30);
  Lines := TStringList.Create;
  try
    DescribeConfiguration(Bytes, Lines);
    Check(Pos('not a whole descriptor', Lines.Text) > 0, 'a descriptor cut short is said');
  finally
    Lines.Free;
  end;
  Check(not DecodeDeviceDescriptor([1, 2, 3], Fields), 'a short device descriptor is refused');
end;

procedure CheckFramework(const Fixtures: string);
var
  Tree: TDeviceTree;
  Lines: TStringList;
  Node: TDeviceNode;
  Index: Integer;
  PciCount: Integer;
  PciLines: Integer;
  Tag, Text: string;
  View: TDeviceViewItem;
  Filter: TDeviceFilter;
begin
  Tree := TDeviceTree.Create;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(IncludeTrailingPathDelimiter(Fixtures) + 'framework-16-kernel.log');
    Tree.Clear;
    Check(AddNodesFromLog(Tree, Lines) > 60, 'the Framework 16''s log gives its devices');
    Tree.Link;
    PciLines := 0;
    for Index := 0 to Lines.Count - 1 do
      if SplitLogLine(Lines[Index], Tag, Text) and (Tag = 'pci') then
        Inc(PciLines);
    PciCount := 0;
    for Index := 0 to Tree.Count - 1 do
      if (Tree[Index].Bus = BusPci) and (Pos('.', Tree[Index].Id) > 0) then
        Inc(PciCount);
    Check(PciCount = PciLines, Format('every PCI function (%d of %d)', [PciCount, PciLines]));
    Node := Tree.Find('pci/0000:03:00.0');
    Check((Node <> nil) and (GroupDisplay in Node.Groups) and (Node.Identifiers.IndexOf('1002:7480') >= 0),
      'the Radeon RX 7700S');
    Node := Tree.Find('pci/0000:05:00.0');
    Check((Node <> nil) and (Pos('Intel', Node.Name) = 1), 'the Wi-Fi card is Intel''s');
    Node := Tree.Find('usb/1-3.2');
    Check((Node <> nil) and (ParentOf(Tree, 'usb/1-3.2') = 'usb/1-3'), 'the keyboard module is on the hub at 1-3');
    if Node <> nil then
    begin
      Check(Node.Identifiers.IndexOf('32ac:0014') >= 0, 'its identifier');
      Check(Pos('hid', Node.Driver) > 0, 'hid took it');
      Check(Node.Status = StatusStarted, 'plugged in again after it went');
    end;
    Node := Tree.Find('usb/1-3.2:1.3');
    Check((Node <> nil) and (Node.Status = StatusNoDriver), 'its fourth interface has no driver');
    Check(Tree.Find('usb/1-3.2:1.0#2') = nil, 'plugging in again makes no second interface');
    Node := Tree.Find('usb/1-7.1');
    Check((Node <> nil) and (Node.Driver = 'usb-storage') and (GroupStorage in Node.Groups), 'the USB drive');
    Node := Tree.Find('usb/2-1');
    Check((Node <> nil) and (GroupCameras in Node.Groups), 'the camera');
    Node := Tree.Find('acpi/\_SB_.I2CD.TPAD');
    Check((Node <> nil) and (ParentOf(Tree, 'acpi/\_SB_.I2CD.TPAD') = 'acpi/\_SB_.I2CD'),
      'the touchpad is on I2C controller I2CD');
    Filter := NoFilter;
    Filter.ProblemsOnly := True;
    View := BuildView(Tree, ViewByType, Filter);
    try
      Check(FindItem(View, 'usb/1-4.1') <> nil, 'needs attention: the fingerprint reader (no driver)');
      Check(CountItems(View) > 1, 'needs attention lists something');
    finally
      View.Free;
    end;
  finally
    Lines.Free;
    Tree.Free;
  end;
end;

begin
  if ParamCount < 2 then
  begin
    WriteLn('Usage: DevicesTest FIXTURES_FOLDER SCRATCH_FOLDER');
    Halt(2);
  end;
  CheckPlaceholders;
  CheckDescriptors;
  CheckReportDecoders;
  CheckReportWriter(ParamStr(2));
  CheckSynthetic(ParamStr(2));
  CheckDeviceManager(ParamStr(2));
  CheckFramework(ParamStr(1));
  FinishChecks('DEVICES');
end.
