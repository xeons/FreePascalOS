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
  Dependency links from what the ACPI namespace says of a device
  (docs/architecture/driver-framework.md, "Dependencies between
  devices"), made when its node is, before any driver starts it:

  - _DEP, by Linux's rules (drivers/acpi/scan.c, acpi_scan_add_dep):
    a supplier among acpi_ignore_dep_ids (the PEP device PNP0D80, ...)
    is left out; one among acpi_honor_dep_ids (camera PMICs INT3472,
    the IVSC, PCI interrupt links, ...) is waited for: an ordering link;
    any other only orders enumeration (Linux enumerates such a device in
    its second pass, after everything without unmet dependencies): a
    weak ordering link (DeviceLinkWeak), which holds the device while
    the supplier may still start, never for a supplier with no driver.
    A PCI function's companion has no _HID, and Linux reads _DEP only
    of devices with one: its links are all weak.
  - each GpioInt and GpioIo resource: an interrupt or GPIO link to the
    controller it names, weak (HID over I2C reads a device without its
    line by polling, so a controller without a driver holds nothing).

  A firmware object that is no node is an unresolved link, recorded and
  not waited for.
}
unit Io.AcpiLinks;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.PlatformDevices;

{ Node's links from Device's _DEP and GPIO connections. }
procedure AddAcpiFirmwareLinks(Node: PDeviceNode; Device: PPlatformDevice);
{ The links of a PCI function's companion's _DEP (evaluated here, the
  interpreter's lock taken). }
procedure AddCompanionDependencyLinks(Node: PDeviceNode);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiMatching,
  Io.DeviceManager;

function HasLink(Node, Supplier: PDeviceNode; Kind: LongWord; Path: PChar): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Node^.LinkCount - 1 do
    if (Node^.Links[Index].Kind = Kind) and (Node^.Links[Index].Supplier = Supplier) and
       ((Supplier <> nil) or TextIsEqual(@Node^.Links[Index].FirmwarePath[0], Path)) then
      Exit(True);
  Result := False;
end;

function NodeOfCompanion(Companion: Pointer): PDeviceNode;
begin
  LockDeviceTree;
  Result := FindDeviceNodeOfCompanion(Companion);
  UnlockDeviceTree;
end;

procedure AddLink(Node, Supplier: PDeviceNode; Kind, Flags: LongWord; Path: PChar);
begin
  if (Supplier = Node) or HasLink(Node, Supplier, Kind, Path) then
    Exit;
  AddDeviceLink(Node, Supplier, Kind, Flags, Path);
end;

procedure AddDependencyLinks(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
  Dependency: ^TAcpiDependency;
  Ids: TAcpiIdentityIdArray;
  IdIndex: Integer;
  Count: LongInt;
  Treatment: LongWord;
  Flags: LongWord;
begin
  for Index := 0 to Device^.DependencyCount - 1 do
  begin
    Dependency := @Device^.Dependencies[Index];
    Count := 0;
    for IdIndex := 0 to Dependency^.IdCount - 1 do
      if Count < AcpiMaximumIdentityIds then
      begin
        CopyText(@Ids[Count][0], @Dependency^.Ids[IdIndex][0], AcpiIdentityIdLength);
        Inc(Count);
      end;
    Treatment := ClassifyAcpiDependency(@Ids, Count);
    if Treatment = AcpiDependencyIgnored then
      Continue;
    Flags := DeviceLinkWeak;
    if Treatment = AcpiDependencyHonoured then
      Flags := 0;
    AddLink(Node, NodeOfCompanion(Dependency^.Node), DeviceLinkOrdering, Flags, @Dependency^.Path[0]);
  end;
end;

procedure AddGpioLinks(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
  Target: PAmlNode;
  Kind: LongWord;
begin
  for Index := 0 to Device^.Resources.GpioCount - 1 do
  begin
    LockAmlInterpreter;
    Target := LookupText(PAmlNode(Device^.Node), @Device^.Resources.Gpios[Index].Source[0]);
    UnlockAmlInterpreter;
    if Device^.Resources.Gpios[Index].IsInterrupt then
      Kind := DeviceLinkInterrupt
    else
      Kind := DeviceLinkGpio;
    AddLink(Node, NodeOfCompanion(Target), Kind, DeviceLinkWeak, @Device^.Resources.Gpios[Index].Source[0]);
  end;
end;

procedure AddAcpiFirmwareLinks(Node: PDeviceNode; Device: PPlatformDevice);
begin
  if (Node = nil) or (Device = nil) or (Device^.Node = nil) then
    Exit;
  AddDependencyLinks(Node, Device);
  AddGpioLinks(Node, Device);
end;

procedure AddCompanionDependencyLinks(Node: PDeviceNode);
const
  MaximumDependencies = 8;
var
  Value: TAmlValue;
  Index: LongWord;
  Count: LongInt;
  Targets: array[0..MaximumDependencies - 1] of PAmlNode;
  Paths: array[0..MaximumDependencies - 1] of array[0..DevicePropertyTextLength - 1] of Char;
  Target: LongInt;
  Supplier: PDeviceNode;
begin
  if (Node = nil) or (Node^.FirmwareCompanion = nil) then
    Exit;
  Count := 0;
  LockAmlInterpreter;
  if EvaluateChild(PAmlNode(Node^.FirmwareCompanion), '_DEP', Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package <> nil) then
      for Index := 1 to Value.Package^.Count do
      begin
        if Count >= MaximumDependencies then
          Break;
        Targets[Count] := ReferencedNode(Value.Package^.Elements[Index - 1]);
        if Targets[Count] = nil then
          Continue;
        BuildPath(Targets[Count], Paths[Count]);
        Inc(Count);
      end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  for Target := 0 to Count - 1 do
  begin
    Supplier := NodeOfCompanion(Targets[Target]);
    if (Supplier <> nil) and (Supplier^.Bus = DeviceBusAcpi) and
       (ClassifyAcpiDependency(@Supplier^.Acpi.Ids, Supplier^.Acpi.IdCount) = AcpiDependencyIgnored) then
      Continue;
    AddLink(Node, Supplier, DeviceLinkOrdering, DeviceLinkWeak, @Paths[Target][0]);
  end;
end;

end.
