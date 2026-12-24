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
  The report's sections about particular kinds of device, drawn from
  the device tree and the tables already read:

    - input devices: each HID interface's report descriptor summary
      (USB and I2C: what it is, touchpad, touchscreen, keyboard...) and
      the input devices of the tree with their drivers;
    - Wi-Fi and Bluetooth chips: their ids, drivers and the firmware
      file their driver took;
    - Thunderbolt and USB4 host interfaces and routers;
    - the TPM (the ACPI TPM2 or TCPA table, a TPM device);
    - batteries, AC adapters and the embedded controller (ACPI ids,
      SMBIOS's portable battery);
    - SMBus controllers (no SMBus device is probed: none is listed).
}
unit HardwareReport.Platform;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.Model,
  HardwareReport.Writer;

procedure DescribeInputDevices(Writer: TReportWriter; Tree: TDeviceTree; InputLines: TStrings);
procedure DescribeChips(Writer: TReportWriter; Tree: TDeviceTree);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  HardwareReport.Smbios;

const
  SmbiosPortableBattery = 22;

function HasIdentifier(Node: TDeviceNode; const Prefix: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Node.Identifiers.Count - 1 do
    if CompareText(Copy(Node.Identifiers[Index], 1, Length(Prefix)), Prefix) = 0 then
      Exit(True);
  Result := False;
end;

function HasAnyIdentifier(Node: TDeviceNode; const Prefixes: array of string): Boolean;
var
  Prefix: string;
begin
  for Prefix in Prefixes do
    if HasIdentifier(Node, Prefix) then
      Exit(True);
  Result := False;
end;

function IdentifierList(Node: TDeviceNode): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Node.Identifiers.Count - 1 do
  begin
    if Index = 4 then
      Break;
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Node.Identifiers[Index];
  end;
end;

procedure NodeLine(Writer: TReportWriter; Node: TDeviceNode);
var
  Driver: string;
  Firmware: string;
begin
  Driver := Node.Driver;
  if Driver = '' then
    Driver := 'none';
  Writer.Line(Format('  %s  %s  [%s]  driver: %s, %s', [Node.Id, Node.Name, IdentifierList(Node), Driver,
    LowerCase(StatusName(Node.Status))]));
  Firmware := Node.PropertyValue('firmware.file');
  if Firmware <> '' then
    Writer.Line('    firmware: ' + Firmware + ' (' + Node.PropertyValue('firmware.size') + ' bytes)')
  else if Node.PropertyValue('firmware.tried') <> '' then
    Writer.Line('    firmware: none of ' + Node.PropertyValue('firmware.tried') + ' names found');
end;

procedure DescribeInputDevices(Writer: TReportWriter; Tree: TDeviceTree; InputLines: TStrings);
var
  Index: Integer;
  Node: TDeviceNode;
begin
  Writer.Section('Input devices (HID report descriptors under hid/)');
  if InputLines.Count = 0 then
    Writer.Line('  (no HID report descriptor was read)');
  for Index := 0 to InputLines.Count - 1 do
    Writer.Line(InputLines[Index]);
  if Tree = nil then
    Exit;
  Writer.Line('');
  Writer.Line('  Input devices of the device tree:');
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (GroupInput in Node.Groups) and not Node.Remembered and (Node.Bus <> BusGroup) then
      NodeLine(Writer, Node);
  end;
end;

function AcpiTablePresent(const Signature: string): Boolean;
var
  Index: Integer;
  Table: TBytes;
begin
  for Index := 0 to 255 do
  begin
    if ReadHardwareBytes(HardwareDataAcpiTable, Index, Table) <> ErrorNone then
      Break;
    if (Length(Table) >= 4) and (Chr(Table[0]) + Chr(Table[1]) + Chr(Table[2]) + Chr(Table[3]) = Signature) then
      Exit(True);
  end;
  Result := False;
end;

procedure DescribeGroup(Writer: TReportWriter; Tree: TDeviceTree; const Title: string;
  const Prefixes: array of string; Groups: TDeviceClassGroups; Buses: array of TDeviceBus);
var
  Index: Integer;
  Node: TDeviceNode;
  Count: Integer;
  Bus: TDeviceBus;
  Wanted: Boolean;
begin
  Writer.Section(Title);
  Count := 0;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if Node.Remembered or (Node.Bus = BusGroup) or (Node = Tree.Root) then
      Continue;
    Wanted := HasAnyIdentifier(Node, Prefixes) or ((Node.Groups * Groups) <> []);
    for Bus in Buses do
      if Node.Bus = Bus then
        Wanted := True;
    if not Wanted then
      Continue;
    Inc(Count);
    NodeLine(Writer, Node);
  end;
  if Count = 0 then
    Writer.Line('  (none found)');
end;

procedure DescribeChips(Writer: TReportWriter; Tree: TDeviceTree);
var
  Item: TBytes;
  Maker: string;
  Name: string;
begin
  { PCI network controllers of class 02.80 (wireless), USB class E0
    (wireless controllers: Bluetooth), the Bluetooth group. }
  DescribeGroup(Writer, Tree, 'Wi-Fi and Bluetooth', ['pci:c0280', 'usb:icE0'],
    [GroupBluetooth], []);
  DescribeGroup(Writer, Tree, 'Thunderbolt and USB4', ['pci:c0C0340', 'pci:c0C0380', 'pci:c0880'], [], [BusUsb4]);
  Writer.Section('TPM');
  Writer.Line('  ACPI TPM2 table: ' + BoolToStr(AcpiTablePresent('TPM2'), 'present', 'none'));
  Writer.Line('  ACPI TCPA table (TPM 1.2): ' + BoolToStr(AcpiTablePresent('TCPA'), 'present', 'none'));
  DescribeGroup(Writer, Tree, 'TPM devices', ['acpi:MSFT0101', 'acpi:MSFT0200', 'acpi:IFX0102', 'acpi:NTC0702',
    'acpi:PNP0C31', 'acpi:SMO0768', 'acpi:ATM1200', 'MSFT0101', 'PNP0C31', 'dev/tpm'], [], []);
  DescribeGroup(Writer, Tree, 'Batteries, AC adapters and the embedded controller', ['acpi:PNP0C0A', 'acpi:ACPI0003',
    'acpi:PNP0C09', 'acpi:PNP0C0D', 'acpi:PNP0C0C', 'PNP0C0A', 'PNP0C09', 'ACPI0003'], [GroupPower], []);
  if ReadHardwareBytes(HardwareDataSmbios, 0, Item) = ErrorNone then
  begin
    Maker := SmbiosText(Item, SmbiosPortableBattery, 5);
    Name := SmbiosText(Item, SmbiosPortableBattery, 8);
    if (Maker <> '') or (Name <> '') then
      Writer.Line(Format('  SMBIOS portable battery: maker "%s", name "%s", chemistry string "%s"', [Maker, Name,
        SmbiosText(Item, SmbiosPortableBattery, $14)]));
  end;
  DescribeGroup(Writer, Tree, 'SMBus controllers', ['pci:c0C05'], [], []);
  Writer.Line('  No SMBus devices are listed: nothing probes the SMBus for them (no writes are made to it).');
end;

end.
