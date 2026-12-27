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
  The platform devices and the I2C devices for the Device Manager
  (HardwareDataPlatformDevice, HardwareDataI2cDevice): what the ACPI
  namespace (or the device tree) said of each device when the kernel
  walked it (Io.PlatformDevices: _HID, _CID, _UID, _STA and _CRS
  decoded), the driver its device node is bound to (Io.AcpiBus,
  Io.I2cBusNodes; a device tree device's: the platform driver that took
  it), and each I2cSerialBus connection
  with whether an I2C bus driver runs its controller (Io.I2cBuses).

  Memory and port ranges' addresses only for root. Nothing is
  evaluated: the namespace is only looked up, for a connection's
  controller.
}
unit Io.PlatformReport;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ False if there is no device Index. }
function DescribePlatformDevice(Index: Integer; WithAddresses: Boolean; out Item: TAbiPlatformDevice): Boolean;
{ The I2C connection Index (from 0, every device's in turn). False past
  the last. }
function DescribeI2cDevice(Index: Integer; out Item: TAbiI2cDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Firmware.AcpiConnections,
  Firmware.AcpiResourceList,
  Io.PlatformDevices,
  Io.PlatformConnections,
  Io.DeviceNodes,
  Io.I2cBuses;

procedure CopyText(Source: PChar; var Destination: array of Char);
var
  Index: Integer;
begin
  if Source = nil then
    Exit;
  Index := 0;
  while (Source[Index] <> #0) and (Index < High(Destination)) do
  begin
    Destination[Index] := Source[Index];
    Inc(Index);
  end;
  Destination[Index] := #0;
end;

{ The driver that has the device: its device node's (an ACPI or I2C
  node, Io.AcpiBus), as /dev/devices says, the same as the hardware
  data kinds of PCI and USB; a device tree device's from the old
  binding. Copied with the tree's lock held (a name stays: drivers'
  descriptions are never freed). }
procedure CopyDriverName(Device: PPlatformDevice; var Destination: array of Char);
var
  Node: PDeviceNode;
  Name: PChar;
begin
  Node := PDeviceNode(Device^.DeviceNode);
  if Node = nil then
  begin
    CopyText(Device^.DriverName, Destination);
    Exit;
  end;
  Name := nil;
  LockDeviceTree;
  if (Node^.Driver <> nil) and (Node^.State = DeviceStateStarted) then
    Name := Node^.Driver^.Name;
  UnlockDeviceTree;
  CopyText(Name, Destination);
end;

function InterruptFlags(constref Interrupt: TAcpiInterrupt): LongWord;
begin
  Result := 0;
  if Interrupt.LevelTriggered then
    Result := Result or InterruptLevelTriggered;
  if Interrupt.ActiveLow then
    Result := Result or InterruptActiveLow;
  if Interrupt.Shared then
    Result := Result or InterruptShared;
  if Interrupt.IsIsaIrq then
    Result := Result or InterruptIsaIrq;
end;

procedure CopyResources(constref Resources: TAcpiResourceList; WithAddresses: Boolean;
  var Item: TAbiPlatformDevice);
var
  Index: Integer;
begin
  for Index := 0 to Resources.MemoryCount - 1 do
    if Index < PlatformReportRanges then
    begin
      if WithAddresses then
        Item.Memory[Index].Start := Resources.Memory[Index].Start;
      Item.Memory[Index].Length := Resources.Memory[Index].Length;
      Inc(Item.MemoryCount);
    end;
  for Index := 0 to Resources.IoCount - 1 do
    if Index < PlatformReportRanges then
    begin
      if WithAddresses then
        Item.Io[Index].Start := Resources.Io[Index].Start;
      Item.Io[Index].Length := Resources.Io[Index].Length;
      Inc(Item.IoCount);
    end;
  for Index := 0 to Resources.InterruptCount - 1 do
    if Index < PlatformReportInterrupts then
    begin
      Item.Interrupts[Index].Number := Resources.Interrupts[Index].Number;
      Item.Interrupts[Index].Flags := InterruptFlags(Resources.Interrupts[Index]);
      Inc(Item.InterruptCount);
    end;
  for Index := 0 to Resources.GpioCount - 1 do
    if Index < PlatformReportGpios then
    begin
      if Resources.Gpios[Index].IsInterrupt then
        Item.Gpios[Index].Flags := PlatformGpioInterrupt;
      if Resources.Gpios[Index].WakeCapable then
        Item.Gpios[Index].Flags := Item.Gpios[Index].Flags or PlatformGpioWakeCapable;
      Item.Gpios[Index].PinCount := LongWord(Resources.Gpios[Index].PinCount);
      if Resources.Gpios[Index].PinCount > 0 then
        Item.Gpios[Index].FirstPin := Resources.Gpios[Index].Pins[0];
      CopyText(@Resources.Gpios[Index].Source[0], Item.Gpios[Index].Controller);
      Inc(Item.GpioCount);
    end;
  Item.SerialBusCount := LongWord(Resources.SerialBusCount);
end;

function DescribePlatformDevice(Index: Integer; WithAddresses: Boolean; out Item: TAbiPlatformDevice): Boolean;
var
  Device: PPlatformDevice;
  IdIndex: Integer;
begin
  ZeroMemory(@Item, SizeOf(Item));
  if (Index < 0) or (Index >= PlatformDeviceCount) then
    Exit(False);
  Device := PlatformDeviceAt(Index);
  CopyText(@Device^.Path[0], Item.Path);
  CopyText(@Device^.HardwareId[0], Item.HardwareId);
  for IdIndex := 0 to Device^.CompatibleIdCount - 1 do
    if IdIndex < PlatformReportCompatibleIds then
    begin
      CopyText(@Device^.CompatibleIds[IdIndex][0], Item.CompatibleIds[IdIndex]);
      Inc(Item.CompatibleIdCount);
    end;
  Item.Status := Device^.Status;
  Item.UniqueId := Device^.UniqueId;
  if Device^.DeviceTreeNode <> NoDeviceTreeNode then
    Item.Flags := PlatformDeviceFromDeviceTree;
  Item.Segment := Device^.Segment;
  CopyResources(Device^.Resources, WithAddresses, Item);
  CopyDriverName(Device, Item.Driver);
  Result := True;
end;

function DescribeI2cDevice(Index: Integer; out Item: TAbiI2cDevice): Boolean;
var
  DeviceIndex: Integer;
  BusIndex: Integer;
  Seen: Integer;
  Device: PPlatformDevice;
  Connection: PAcpiSerialBusConnection;
  Controller: PPlatformDevice;
begin
  ZeroMemory(@Item, SizeOf(Item));
  Result := False;
  if Index < 0 then
    Exit;
  Seen := 0;
  for DeviceIndex := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(DeviceIndex);
    for BusIndex := 0 to Device^.Resources.SerialBusCount - 1 do
    begin
      Connection := @Device^.Resources.SerialBuses[BusIndex];
      if Connection^.BusType <> SerialBusI2c then
        Continue;
      if Seen < Index then
      begin
        Inc(Seen);
        Continue;
      end;
      Item.PlatformIndex := LongWord(DeviceIndex);
      Item.Address := Connection^.Address;
      Item.Speed := Connection^.Speed;
      if Connection^.TenBitAddressing then
        Item.Flags := I2cTenBitAddress;
      if Connection^.ControllerInitiated then
        Item.Flags := Item.Flags or I2cControllerInitiated;
      CopyText(@Device^.Path[0], Item.DevicePath);
      CopyText(@Device^.HardwareId[0], Item.HardwareId);
      CopyDriverName(Device, Item.DeviceDriver);
      Controller := FindConnectedPlatformDevice(Device, @Connection^.Source[0]);
      if Controller <> nil then
        CopyText(@Controller^.Path[0], Item.Controller)
      else
        CopyText(@Connection^.Source[0], Item.Controller);
      if FindI2cBus(Device, @Connection^.Source[0]) <> nil then
        Item.Flags := Item.Flags or I2cBusHasDriver;
      Exit(True);
    end;
  end;
end;

end.
