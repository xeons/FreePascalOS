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
  The ACPI device node of a PCI function (what Linux calls its ACPI
  companion, ACPI_HANDLE(dev)): drivers evaluate methods the platform
  puts there for them - Intel Wi-Fi's WRDS, WGDS, PPAG, WTAS and _DSM,
  power resources, _PRW.

  The namespace says where a function is by _ADR (device << 16 |
  function) under its bridge; the bus is the root bridge's _BBN, and
  below a PCI-to-PCI bridge the bridge's secondary bus number, read from
  its configuration space. The search walks the root bridges and goes
  down through the bridges on the way to the function.

  Callers hold the AML interpreter's lock (LockAmlInterpreter).
}
unit Io.AcpiPciDevices;

{$mode objfpc}

interface

uses
  Firmware.AmlNamespace;

{ The device node of the PCI function, nil if the namespace has none
  (or is not loaded). }
function FindPciDeviceNode(Segment: Word; Bus, Device, FunctionNumber: Byte): PAmlNode;

implementation

uses
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiDeviceIds,
  Io.Pci,
  Io.AcpiNamespace;

const
  { Bridges nest a few levels; enough for any machine. }
  MaximumBridgeDepth = 8;
  PciSecondaryBusOffset = $19;
  PciHeaderTypeBridge = 1;

function SearchBelow(Parent: PAmlNode; Segment: Word; Bus: Byte; Device, FunctionNumber: Byte; TargetBus: Byte;
  Depth: Integer): PAmlNode;
var
  Child: PAmlNode;
  Address: QWord;
  ChildDevice, ChildFunction: Byte;
  Bridge: PPciDevice;
begin
  Result := nil;
  if Depth > MaximumBridgeDepth then
    Exit;
  Child := Parent^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Kind = NodeDevice) and (FindChild(Child, SegmentOf('_ADR')) <> nil) then
    begin
      Address := ChildInteger(Child, '_ADR', High(QWord));
      if (Address <> High(QWord)) and ((Address shr 16) <= 31) and ((Address and $FFFF) <= 7) then
      begin
        ChildDevice := Byte(Address shr 16);
        ChildFunction := Byte(Address and $FFFF);
        if (Bus = TargetBus) and (ChildDevice = Device) and (ChildFunction = FunctionNumber) then
          Exit(Child);
        { A bridge on the way: its secondary bus. }
        Bridge := FindPciFunction(Segment, Bus, ChildDevice, ChildFunction);
        if (Bridge <> nil) and ((Bridge^.HeaderType and $7F) = PciHeaderTypeBridge) then
        begin
          Result := SearchBelow(Child, Segment, PciRead8(Bridge, PciSecondaryBusOffset), Device, FunctionNumber,
            TargetBus, Depth + 1);
          if Result <> nil then
            Exit;
        end;
      end;
    end;
    Child := Child^.NextSibling;
  end;
end;

function SearchScope(Scope: PAmlNode; Segment: Word; Bus, Device, FunctionNumber: Byte; Depth: Integer): PAmlNode;
var
  Child: PAmlNode;
begin
  Result := nil;
  if (Scope = nil) or (Depth > MaximumBridgeDepth) then
    Exit;
  Child := Scope^.FirstChild;
  while Child <> nil do
  begin
    if Child^.Kind = NodeDevice then
    begin
      if DeviceHasId(Child, 'PNP0A08') or DeviceHasId(Child, 'PNP0A03') then
      begin
        if Word(ChildInteger(Child, '_SEG', 0)) = Segment then
        begin
          Result := SearchBelow(Child, Segment, Byte(ChildInteger(Child, '_BBN', 0)), Device, FunctionNumber, Bus,
            0);
          if Result <> nil then
            Exit;
        end;
      end
      else
      begin
        { Root bridges may sit inside other devices (a domain). }
        Result := SearchScope(Child, Segment, Bus, Device, FunctionNumber, Depth + 1);
        if Result <> nil then
          Exit;
      end;
    end;
    Child := Child^.NextSibling;
  end;
end;

function FindPciDeviceNode(Segment: Word; Bus, Device, FunctionNumber: Byte): PAmlNode;
begin
  Result := nil;
  if not AcpiNamespaceIsLoaded or (NamespaceRoot = nil) then
    Exit;
  Result := SearchScope(FindChild(NamespaceRoot, SegmentOf('_SB_')), Segment, Bus, Device, FunctionNumber, 0);
end;

end.
