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
  A made-up machine as a recording (Devices.HardwareReader's files): a
  host bridge, a PCI Express root port with an NVMe drive behind it
  (claimed by nvme), an HD Audio controller nobody took, an xHCI
  controller with a hub, a keyboard on the hub and a vendor device, the
  ACPI root bridge, an embedded controller, an I2C controller with a
  touchpad on it and a TPM, three interrupt vectors, a disk and a
  network interface.
}
unit DevicesTest.Records;

{$mode objfpc}
{$H+}

interface

{ Writes the machine into Folder (made if missing). }
procedure WriteSyntheticRecording(const Folder: string; AsRoot: Boolean);

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Devices.HardwareReader;

procedure SaveItem(const Folder: string; Kind, Index: QWord; const Item; Size: Integer);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(IncludeTrailingPathDelimiter(Folder) + RecordedItemName(Kind, Index), fmCreate);
  try
    Stream.WriteBuffer(Item, Size);
  finally
    Stream.Free;
  end;
end;

procedure SetText(var Characters: array of Char; const Text: string);
var
  Index: Integer;
begin
  FillChar(Characters[0], Length(Characters), 0);
  for Index := 1 to Length(Text) do
    if Index <= High(Characters) then
      Characters[Index - 1] := Text[Index];
end;

function PciDevice(Bus, Device, FunctionNumber: Byte; Vendor, Product: Word; ClassCode, Subclass,
  ProgrammingInterface: Byte; const Driver: string): TAbiPciDevice;
begin
  Result := Default(TAbiPciDevice);
  Result.Bus := Bus;
  Result.Device := Device;
  Result.FunctionNumber := FunctionNumber;
  Result.VendorId := Vendor;
  Result.DeviceId := Product;
  Result.SubsystemVendorId := Vendor;
  Result.SubsystemId := $0001;
  Result.ClassCode := ClassCode;
  Result.Subclass := Subclass;
  Result.ProgrammingInterface := ProgrammingInterface;
  SetText(Result.Driver, Driver);
end;

procedure WritePci(const Folder: string);
var
  Devices: array[0..4] of TAbiPciDevice;
  Index: Integer;
begin
  Devices[0] := PciDevice(0, 0, 0, $8086, $1237, $06, $00, $00, '');
  Devices[1] := PciDevice(0, $1C, 0, $8086, $A110, $06, $04, $00, '');
  Devices[1].HeaderType := 1;
  Devices[1].SecondaryBus := 1;
  Devices[1].SubordinateBus := 1;
  Devices[1].Flags := PciDeviceExpress;
  Devices[2] := PciDevice(0, $1F, 3, $8086, $A0C8, $04, $03, $00, '');
  Devices[2].InterruptPin := 1;
  Devices[3] := PciDevice(0, $14, 0, $8086, $A0ED, $0C, $03, $30, 'xhci');
  Devices[3].BarFlags[0] := PciBarPresent or PciBarIs64Bit;
  Devices[3].BarSizes[0] := 65536;
  Devices[3].BarAddresses[0] := $F0000000;
  Devices[4] := PciDevice(1, 0, 0, $144D, $A808, $01, $08, $02, 'nvme');
  Devices[4].Flags := PciDeviceExpress;
  Devices[4].LinkSpeed := 3;
  Devices[4].LinkWidth := 4;
  Devices[4].MaximumLinkSpeed := 3;
  Devices[4].MaximumLinkWidth := 4;
  Devices[4].CapabilityCount := 3;
  Devices[4].CapabilityIds[0] := $05;
  Devices[4].CapabilityIds[1] := $10;
  Devices[4].CapabilityIds[2] := $11;
  Devices[4].ExtendedCapabilityCount := 1;
  Devices[4].ExtendedCapabilityIds[0] := $0001;
  Devices[4].InterruptFlags := PciInterruptExtendedMessageEnabled;
  Devices[4].BarFlags[0] := PciBarPresent or PciBarIs64Bit;
  Devices[4].BarSizes[0] := 16384;
  for Index := 0 to High(Devices) do
    SaveItem(Folder, HardwareDataPciDevice, Index, Devices[Index], SizeOf(TAbiPciDevice));
end;

const
  KeyboardDescriptor: array[0..17] of Byte = ($12, $01, $00, $02, $00, $00, $00, $08, $6D, $04, $1C, $C3, $00, $01,
    $01, $02, $00, $01);
  KeyboardConfiguration: array[0..33] of Byte = ($09, $02, $22, $00, $01, $01, $00, $A0, $32,
    $09, $04, $00, $00, $01, $03, $01, $01, $00,
    $09, $21, $11, $01, $00, $01, $22, $41, $00,
    $07, $05, $81, $03, $08, $00, $0A);
  HubDescriptor: array[0..17] of Byte = ($12, $01, $00, $02, $09, $00, $01, $40, $E3, $05, $10, $06, $00, $01, $00,
    $01, $00, $01);
  HubConfiguration: array[0..24] of Byte = ($09, $02, $19, $00, $01, $01, $00, $E0, $00,
    $09, $04, $00, $00, $01, $09, $00, $00, $00,
    $07, $05, $81, $03, $01, $00, $0C);
  VendorDescriptor: array[0..17] of Byte = ($12, $01, $10, $02, $FF, $00, $00, $40, $34, $12, $78, $56, $00, $01, $00,
    $00, $03, $01);
  VendorConfiguration: array[0..17] of Byte = ($09, $02, $12, $00, $01, $01, $00, $80, $32,
    $09, $04, $00, $00, $00, $FF, $00, $00, $00);

function UsbDevice(Slot, ParentSlot, Speed, Ports: LongWord; const Location: string;
  const Descriptor: array of Byte): TAbiUsbDevice;
begin
  Result := Default(TAbiUsbDevice);
  Result.Controller := 1;
  Result.SlotId := Slot;
  Result.ParentSlot := ParentSlot;
  Result.Speed := Speed;
  Result.HubPortCount := Ports;
  Result.ConfigurationValue := 1;
  Result.ControllerSegment := 0;
  Result.ControllerBus := 0;
  Result.ControllerDevice := $14;
  Result.ControllerFunction := 0;
  Result.Generation := 7;
  Move(Descriptor[0], Result.DeviceDescriptor[0], 18);
  SetText(Result.Location, Location);
end;

procedure WriteUsb(const Folder: string);
var
  Device: TAbiUsbDevice;
begin
  Device := UsbDevice(1, 0, 3, 4, 'Port 1-2', HubDescriptor);
  Device.InterfaceCount := 1;
  Device.InterfaceNumbers[0] := 0;
  SetText(Device.InterfaceDrivers[0], 'hub');
  SaveItem(Folder, HardwareDataUsbDevice, 0, Device, SizeOf(Device));
  SaveItem(Folder, HardwareDataUsbConfiguration, 0, HubConfiguration, SizeOf(HubConfiguration));
  Device := UsbDevice(2, 1, 1, 0, 'Port 1-2.1', KeyboardDescriptor);
  Device.InterfaceCount := 1;
  Device.InterfaceNumbers[0] := 0;
  SetText(Device.InterfaceDrivers[0], 'hid');
  SaveItem(Folder, HardwareDataUsbDevice, 1, Device, SizeOf(Device));
  SaveItem(Folder, HardwareDataUsbConfiguration, 1, KeyboardConfiguration, SizeOf(KeyboardConfiguration));
  Device := UsbDevice(3, 0, 3, 0, 'Port 1-3', VendorDescriptor);
  SaveItem(Folder, HardwareDataUsbDevice, 2, Device, SizeOf(Device));
  SaveItem(Folder, HardwareDataUsbConfiguration, 2, VendorConfiguration, SizeOf(VendorConfiguration));
end;

function PlatformDevice(const Path, HardwareId: string): TAbiPlatformDevice;
begin
  Result := Default(TAbiPlatformDevice);
  SetText(Result.Path, Path);
  SetText(Result.HardwareId, HardwareId);
  Result.Status := $0F;
end;

procedure WritePlatform(const Folder: string);
var
  Devices: array[0..4] of TAbiPlatformDevice;
  Connection: TAbiI2cDevice;
  Index: Integer;
begin
  Devices[0] := PlatformDevice('\_SB_.PCI0', 'PNP0A08');
  Devices[0].CompatibleIdCount := 1;
  SetText(Devices[0].CompatibleIds[0], 'PNP0A03');
  Devices[1] := PlatformDevice('\_SB_.PCI0.LPC0.EC0_', 'PNP0C09');
  Devices[1].IoCount := 2;
  Devices[1].Io[0].Start := $62;
  Devices[1].Io[0].Length := 1;
  Devices[1].Io[1].Start := $66;
  Devices[1].Io[1].Length := 1;
  Devices[2] := PlatformDevice('\_SB_.I2CA', 'AMDI0010');
  Devices[2].MemoryCount := 1;
  Devices[2].Memory[0].Start := $FEDC2000;
  Devices[2].Memory[0].Length := $1000;
  Devices[2].InterruptCount := 1;
  Devices[2].Interrupts[0].Number := 10;
  Devices[2].Interrupts[0].Flags := InterruptIsaIrq;
  SetText(Devices[2].Driver, 'designware-i2c');
  Devices[3] := PlatformDevice('\_SB_.I2CA.TPAD', 'PIXA3854');
  Devices[3].CompatibleIdCount := 1;
  SetText(Devices[3].CompatibleIds[0], 'PNP0C50');
  SetText(Devices[3].Driver, 'i2c-hid');
  Devices[4] := PlatformDevice('\_SB_.TPM_', 'MSFT0101');
  for Index := 0 to High(Devices) do
    SaveItem(Folder, HardwareDataPlatformDevice, Index, Devices[Index], SizeOf(TAbiPlatformDevice));
  Connection := Default(TAbiI2cDevice);
  Connection.PlatformIndex := 3;
  Connection.Address := $2C;
  Connection.Speed := 400000;
  Connection.Flags := I2cBusHasDriver;
  SetText(Connection.DevicePath, '\_SB_.I2CA.TPAD');
  SetText(Connection.HardwareId, 'PIXA3854');
  SetText(Connection.Controller, '\_SB_.I2CA');
  SaveItem(Folder, HardwareDataI2cDevice, 0, Connection, SizeOf(Connection));
end;

procedure WriteInterrupts(const Folder: string);
var
  Source: TAbiInterruptSource;
begin
  Source := Default(TAbiInterruptSource);
  Source.Vector := $30;
  Source.Kind := InterruptSourceIsaIrq;
  Source.Number := 10;
  Source.Count := 5;
  Source.OwnerCount := 2;
  Source.Owners[0].Kind := InterruptOwnerPlatform;
  Source.Owners[0].Id := 2;
  Source.Owners[1].Kind := InterruptOwnerNamed;
  SetText(Source.Owners[1].Name, 'acpi');
  SaveItem(Folder, HardwareDataInterruptSource, 0, Source, SizeOf(Source));
  Source := Default(TAbiInterruptSource);
  Source.Vector := $31;
  Source.Kind := InterruptSourceMessage;
  Source.Number := $100;
  Source.Count := 1234;
  Source.OwnerCount := 1;
  Source.Owners[0].Kind := InterruptOwnerPci;
  Source.Owners[0].Id := $100;
  SaveItem(Folder, HardwareDataInterruptSource, 1, Source, SizeOf(Source));
  Source := Default(TAbiInterruptSource);
  Source.Vector := $D0;
  Source.Kind := InterruptSourceSystem;
  Source.Count := 99999;
  Source.OwnerCount := 1;
  Source.Owners[0].Kind := InterruptOwnerNamed;
  SetText(Source.Owners[0].Name, 'clock');
  SaveItem(Folder, HardwareDataInterruptSource, 2, Source, SizeOf(Source));
end;

procedure WriteLines(const Path: string; const Lines: array of string);
var
  List: TStringList;
  Line: string;
begin
  List := TStringList.Create;
  try
    for Line in Lines do
      List.Add(Line);
    List.SaveToFile(Path);
  finally
    List.Free;
  end;
end;

procedure WriteSyntheticRecording(const Folder: string; AsRoot: Boolean);
begin
  ForceDirectories(Folder);
  WritePci(Folder);
  WriteUsb(Folder);
  WritePlatform(Folder);
  WriteInterrupts(Folder);
  WriteLines(IncludeTrailingPathDelimiter(Folder) + 'class-devices.txt', ['file'#9'/dev/disk0',
    'file'#9'/dev/audio0', 'network'#9'eth0'#9'Intel network'#9'52:54:00:12:34:56']);
  WriteLines(IncludeTrailingPathDelimiter(Folder) + 'kernel.log', [
    '[    0.100000] [pci] 01:00.0 144D:A808 NVMe controller',
    '[    0.200000] [nvme] namespace 1: 512 GiB, 512-byte sectors',
    '[    0.300000] [pci] 00:1f.3 8086:A0C8 HD Audio controller',
    '[    0.400000] [usb] Port 1-2.1: device 046D:C31C, full speed, control packets of 8 bytes',
    '[    0.500000] [usb] Port 1-3: device 1234:5678, high speed, control packets of 64 bytes',
    '[    0.600000] [network] eth0: link up, address 52:54:00:12:34:56']);
  if AsRoot then
    WriteLines(IncludeTrailingPathDelimiter(Folder) + 'root', []);
end;

end.
