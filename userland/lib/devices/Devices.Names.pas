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
  Readable names for what the hardware says in numbers: USB vendors and
  interface classes, ACPI and device tree identifiers, the class group
  (Display, Network, ...) of a PCI class, a USB interface class and an
  ACPI identifier. PCI vendors and classes come from HardwareReport.Names
  (the hardware report's own list).

  Short lists, used only for display, never for matching: an unknown
  number keeps its digits and loses nothing (open question 5 of the
  Device Manager's design: no identifier database is shipped yet).
}
unit Devices.Names;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model;

function UsbVendorName(VendorId: Word): string;
{ "HID", "mass storage", "hub", "Bluetooth" (by class, subclass and
  protocol). }
function UsbClassName(ClassCode, Subclass, Protocol: Byte): string;
{ The class group of a USB interface class. }
function UsbClassGroup(ClassCode, Subclass, Protocol: Byte): TDeviceClassGroup;
function PciClassGroup(ClassCode, Subclass: Byte): TDeviceClassGroup;
{ "PCI Express root bridge" for PNP0A08, '' if not known. }
function AcpiIdName(const Id: string): string;
function AcpiIdGroup(const Id: string): TDeviceClassGroup;
{ "1-3.2" of "Port 1-3.2" (the kernel's location). }
function UsbPortPath(const Location: string): string;
{ "high (480 Mb/s)" for the kernel's speed number. }
function UsbSpeedText(Speed: LongWord): string;

implementation

uses
  SysUtils;

function UsbVendorName(VendorId: Word): string;
begin
  case VendorId of
    $1D6B: Result := 'Linux Foundation';
    $0627: Result := 'QEMU (Adomax)';
    $46F4: Result := 'QEMU';
    $8086, $8087: Result := 'Intel';
    $1022: Result := 'AMD';
    $05E3: Result := 'Genesys Logic';
    $32AC: Result := 'Framework';
    $0BDA: Result := 'Realtek';
    $046D: Result := 'Logitech';
    $045E: Result := 'Microsoft';
    $05AC: Result := 'Apple';
    $0781: Result := 'SanDisk';
    $0951: Result := 'Kingston';
    $090C: Result := 'Silicon Motion';
    $1050: Result := 'Yubico';
    $27C6: Result := 'Goodix';
    $2109: Result := 'VIA Labs';
    $0B95: Result := 'ASIX';
    $0424: Result := 'Microchip (SMSC)';
    $1A40: Result := 'Terminus Technology';
    $0CF3: Result := 'Qualcomm Atheros';
    $13D3: Result := 'IMC Networks';
    $04F2: Result := 'Chicony';
    $0C45: Result := 'Microdia';
    $174F: Result := 'Syntek';
    $1532: Result := 'Razer';
    $04D9: Result := 'Holtek';
    $1462: Result := 'MSI';
    $0B05: Result := 'ASUS';
    $3434: Result := 'Keychron';
    $1209: Result := 'pid.codes';
    $16C0: Result := 'Van Ooijen (V-USB, QMK)';
    $FEED: Result := 'QMK (default)';
    $2E8A: Result := 'Raspberry Pi';
    $0E8D: Result := 'MediaTek';
    $1BCF: Result := 'Sunplus Innovation';
    $5986: Result := 'Bison';
    $30C9: Result := 'Luxvisions';
    $048D: Result := 'Integrated Technology Express';
    $1038: Result := 'SteelSeries';
    $054C: Result := 'Sony';
    $057E: Result := 'Nintendo';
    $28DE: Result := 'Valve';
    $2DC8: Result := '8BitDo';
  else
    Result := '';
  end;
end;

function UsbClassName(ClassCode, Subclass, Protocol: Byte): string;
begin
  case ClassCode of
    $00: Result := 'composite device';
    $01: Result := 'audio';
    $02: Result := 'communications';
    $03:
      if (Subclass = 1) and (Protocol = 1) then
        Result := 'HID boot keyboard'
      else if (Subclass = 1) and (Protocol = 2) then
        Result := 'HID boot mouse'
      else
        Result := 'HID';
    $05: Result := 'physical interface';
    $06: Result := 'still image (camera)';
    $07: Result := 'printer';
    $08:
      case Protocol of
        $50: Result := 'mass storage (bulk only)';
        $62: Result := 'mass storage (UAS)';
      else
        Result := 'mass storage';
      end;
    $09: Result := 'hub';
    $0A: Result := 'communications data';
    $0B: Result := 'smart card';
    $0D: Result := 'content security';
    $0E: Result := 'video';
    $0F: Result := 'personal healthcare';
    $10: Result := 'audio/video';
    $11: Result := 'billboard';
    $12: Result := 'USB Type-C bridge';
    $DC: Result := 'diagnostic';
    $E0:
      if (Subclass = 1) and (Protocol = 1) then
        Result := 'Bluetooth'
      else
        Result := 'wireless controller';
    $EF: Result := 'miscellaneous';
    $FE: Result := 'application specific';
    $FF: Result := 'vendor specific';
  else
    Result := Format('class %.2xh', [ClassCode]);
  end;
end;

function UsbClassGroup(ClassCode, Subclass, Protocol: Byte): TDeviceClassGroup;
begin
  case ClassCode of
    $01: Result := GroupSound;
    $02, $0A: Result := GroupNetwork;
    $03: Result := GroupInput;
    $06, $0E: Result := GroupCameras;
    $08: Result := GroupStorage;
    $09: Result := GroupUsbControllers;
    $0B, $0D: Result := GroupFirmwareSecurity;
    $E0:
      if (Subclass = 1) and (Protocol = 1) then
        Result := GroupBluetooth
      else
        Result := GroupNetwork;
    $10: Result := GroupCameras;
  else
    Result := GroupOther;
  end;
end;

function PciClassGroup(ClassCode, Subclass: Byte): TDeviceClassGroup;
begin
  case ClassCode of
    $01: Result := GroupStorage;
    $02: Result := GroupNetwork;
    $03: Result := GroupDisplay;
    $04:
      if Subclass = 0 then
        Result := GroupCameras
      else
        Result := GroupSound;
    $05, $06, $08, $0B, $11, $12: Result := GroupSystem;
    $09: Result := GroupInput;
    $0C:
      case Subclass of
        $03: Result := GroupUsbControllers;
      else
        Result := GroupSystem;
      end;
    $0D:
      if Subclass = $11 then
        Result := GroupBluetooth
      else
        Result := GroupNetwork;
    $10: Result := GroupFirmwareSecurity;
  else
    Result := GroupOther;
  end;
end;

type
  TAcpiIdEntry = record
    Id: string;
    Name: string;
    Group: TDeviceClassGroup;
  end;

const
  AcpiIds: array[0..63] of TAcpiIdEntry = (
    (Id: 'PNP0A08'; Name: 'PCI Express root bridge'; Group: GroupSystem),
    (Id: 'PNP0A03'; Name: 'PCI root bridge'; Group: GroupSystem),
    (Id: 'PNP0A05'; Name: 'generic container'; Group: GroupSystem),
    (Id: 'PNP0A06'; Name: 'generic container'; Group: GroupSystem),
    (Id: 'ACPI0004'; Name: 'module device'; Group: GroupSystem),
    (Id: 'PNP0C02'; Name: 'motherboard resources'; Group: GroupSystem),
    (Id: 'PNP0C01'; Name: 'system board'; Group: GroupSystem),
    (Id: 'PNP0C09'; Name: 'embedded controller'; Group: GroupSystem),
    (Id: 'PNP0C0A'; Name: 'battery'; Group: GroupPower),
    (Id: 'ACPI0003'; Name: 'AC adapter'; Group: GroupPower),
    (Id: 'PNP0C0C'; Name: 'power button'; Group: GroupInput),
    (Id: 'PNP0C0D'; Name: 'lid switch'; Group: GroupInput),
    (Id: 'PNP0C0E'; Name: 'sleep button'; Group: GroupInput),
    (Id: 'PNP0C0B'; Name: 'fan'; Group: GroupPower),
    (Id: 'INT3F0D'; Name: 'Intel fan'; Group: GroupPower),
    (Id: 'PNP0C14'; Name: 'WMI'; Group: GroupFirmwareSecurity),
    (Id: 'PNP0C50'; Name: 'HID over I2C'; Group: GroupInput),
    (Id: 'ACPI0C50'; Name: 'HID over I2C'; Group: GroupInput),
    (Id: 'PNP0303'; Name: 'PS/2 keyboard'; Group: GroupInput),
    (Id: 'PNP030B'; Name: 'PS/2 keyboard'; Group: GroupInput),
    (Id: 'PNP0F13'; Name: 'PS/2 mouse'; Group: GroupInput),
    (Id: 'PNP0F03'; Name: 'PS/2 mouse'; Group: GroupInput),
    (Id: 'PNP0501'; Name: 'serial port'; Group: GroupOther),
    (Id: 'PNP0400'; Name: 'parallel port'; Group: GroupOther),
    (Id: 'PNP0700'; Name: 'floppy controller'; Group: GroupStorage),
    (Id: 'PNP0B00'; Name: 'real-time clock'; Group: GroupSystem),
    (Id: 'PNP0100'; Name: 'system timer'; Group: GroupSystem),
    (Id: 'PNP0103'; Name: 'HPET'; Group: GroupSystem),
    (Id: 'PNP0200'; Name: 'DMA controller'; Group: GroupSystem),
    (Id: 'PNP0000'; Name: 'interrupt controller'; Group: GroupSystem),
    (Id: 'PNP0800'; Name: 'PC speaker'; Group: GroupSound),
    (Id: 'PNP0C04'; Name: 'math coprocessor'; Group: GroupSystem),
    (Id: 'ACPI0007'; Name: 'processor'; Group: GroupSystem),
    (Id: 'ACPI0008'; Name: 'ambient light sensor'; Group: GroupSensors),
    (Id: 'ACPI000E'; Name: 'time and alarm device'; Group: GroupSystem),
    (Id: 'ACPI0010'; Name: 'processor container'; Group: GroupSystem),
    (Id: 'ACPI000C'; Name: 'processor aggregator'; Group: GroupSystem),
    (Id: 'ACPI0013'; Name: 'generic event device'; Group: GroupSystem),
    (Id: 'ACPI0006'; Name: 'GPE block'; Group: GroupSystem),
    (Id: 'MSFT0101'; Name: 'TPM 2.0'; Group: GroupFirmwareSecurity),
    (Id: 'MSFT0200'; Name: 'TPM 2.0'; Group: GroupFirmwareSecurity),
    (Id: 'AMDI0010'; Name: 'AMD I2C controller'; Group: GroupSystem),
    (Id: 'AMDI0019'; Name: 'AMD I2C controller'; Group: GroupSystem),
    (Id: 'AMDI0030'; Name: 'AMD GPIO controller'; Group: GroupSystem),
    (Id: 'AMDI0005'; Name: 'AMD power management controller'; Group: GroupPower),
    (Id: 'AMDI0007'; Name: 'AMD power management controller'; Group: GroupPower),
    (Id: 'AMDI0008'; Name: 'AMD power management controller'; Group: GroupPower),
    (Id: 'AMDI0020'; Name: 'AMD UART'; Group: GroupOther),
    (Id: 'AMDI0040'; Name: 'AMD SD controller'; Group: GroupStorage),
    (Id: 'AMDI0060'; Name: 'AMD power management controller'; Group: GroupPower),
    (Id: 'INT33C2'; Name: 'Intel I2C controller'; Group: GroupSystem),
    (Id: 'INT3432'; Name: 'Intel I2C controller'; Group: GroupSystem),
    (Id: 'INT34C5'; Name: 'Intel GPIO controller'; Group: GroupSystem),
    (Id: 'INTC1055'; Name: 'Intel GPIO controller'; Group: GroupSystem),
    (Id: 'INT33A1'; Name: 'Intel power engine'; Group: GroupPower),
    (Id: 'INT3400'; Name: 'Intel thermal framework'; Group: GroupSensors),
    (Id: 'INTC1040'; Name: 'Intel thermal framework'; Group: GroupSensors),
    (Id: 'FRMW0001'; Name: 'Framework laptop device'; Group: GroupSystem),
    (Id: 'FRMW0004'; Name: 'Framework embedded controller'; Group: GroupSystem),
    (Id: 'GOOG0004'; Name: 'Chrome EC'; Group: GroupSystem),
    (Id: 'GOOG000C'; Name: 'Chrome EC'; Group: GroupSystem),
    (Id: 'QEMU0002'; Name: 'QEMU firmware configuration'; Group: GroupFirmwareSecurity),
    (Id: 'PNP0C0F'; Name: 'PCI interrupt link'; Group: GroupSystem),
    (Id: 'USBC000'; Name: 'USB Type-C connector manager'; Group: GroupUsbControllers));

function FindAcpiId(const Id: string; out Entry: TAcpiIdEntry): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(AcpiIds) do
    if SameText(AcpiIds[Index].Id, Id) then
    begin
      Entry := AcpiIds[Index];
      Exit(True);
    end;
  Entry := Default(TAcpiIdEntry);
  Result := False;
end;

function AcpiIdName(const Id: string): string;
var
  Entry: TAcpiIdEntry;
begin
  if FindAcpiId(Id, Entry) then
    Result := Entry.Name
  else
    Result := '';
end;

function AcpiIdGroup(const Id: string): TDeviceClassGroup;
var
  Entry: TAcpiIdEntry;
begin
  if FindAcpiId(Id, Entry) then
    Result := Entry.Group
  else
    Result := GroupOther;
end;

function UsbPortPath(const Location: string): string;
begin
  Result := Location;
  if Copy(Result, 1, 5) = 'Port ' then
    Delete(Result, 1, 5);
end;

function UsbSpeedText(Speed: LongWord): string;
begin
  case Speed of
    1: Result := 'full (12 Mb/s)';
    2: Result := 'low (1.5 Mb/s)';
    3: Result := 'high (480 Mb/s)';
    4: Result := 'super (5 Gb/s)';
    5: Result := 'super plus (10 Gb/s or more)';
  else
    Result := 'not known';
  end;
end;

end.
