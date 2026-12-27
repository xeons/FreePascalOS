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
  The PCIe ports a USB4 host interface's tunnels arrive at, linked to
  it (Linux's tb_acpi_add_links): every PCI Express root or downstream
  port whose ACPI companion's _DSD names the host interface's companion
  in "usb4-host-interface" becomes a consumer of the host interface's
  node (DeviceLinkOrdering, not weak). A stop of the host interface
  then stops those ports first, and with them the PCI functions found
  behind its PCIe tunnels (docs/architecture/stop-and-start.md, "USB4").
  USB3 ports are left out, as in Linux: the USB devices behind a tunnel
  go with the xHCI controller's ports.
}
unit Usb4.PortLinks;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

{ Links the ports that name HostNode's companion; returns how many link
  to it now. Passive level, not from a driver's start (the device tree
  and the AML interpreter are locked in turn). }
function LinkUsb4TunnelPorts(HostNode: PDeviceNode): Integer;

implementation

uses
  Abi.SystemCalls,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiProperties,
  Io.AcpiNamespace,
  Io.Pci,
  Io.PciBus,
  Io.DeviceManager;

const
  PropertyName = 'usb4-host-interface';
  ExpressCapabilities = $02;
  ExpressPortTypeShift = 4;
  ExpressPortTypeMask = $F;
  PortTypeRoot = 4;
  PortTypeDownstream = 6;

function IsTunnelPortType(Pci: PPciDevice): Boolean;
var
  Offset: Word;
  PortType: LongWord;
begin
  Result := False;
  if (Pci = nil) or Pci^.Removed then
    Exit;
  Offset := FindPciCapability(Pci, PciCapabilityExpress);
  if Offset = 0 then
    Exit;
  PortType := (PciRead16(Pci, Offset + ExpressCapabilities) shr ExpressPortTypeShift) and ExpressPortTypeMask;
  Result := (PortType = PortTypeRoot) or (PortType = PortTypeDownstream);
end;

{ The node Companion's _DSD names in usb4-host-interface, nil if none. }
function NamedHostInterface(Companion: PAmlNode): PAmlNode;
var
  Dsd: TAmlValue;
  Reference: TAmlValue;
begin
  Result := nil;
  LockAmlInterpreter;
  if EvaluateChild(Companion, '_DSD', Dsd) then
  begin
    if (Dsd.Kind = AmlPackage) and FindDeviceProperty(Dsd, PropertyName, Reference) then
      Result := ReferencedNode(Reference);
    ReleaseValue(Dsd);
  end;
  UnlockAmlInterpreter;
end;

function AlreadyLinked(Consumer, Supplier: PDeviceNode): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Consumer^.LinkCount - 1 do
    if Consumer^.Links[Index].Supplier = Supplier then
      Exit(True);
  Result := False;
end;

function LinkUsb4TunnelPorts(HostNode: PDeviceNode): Integer;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  Result := 0;
  if (HostNode = nil) or (HostNode^.FirmwareCompanion = nil) then
    Exit;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node = HostNode) or (Node^.State = DeviceStateRemoved) or
       (Node^.FirmwareCompanion = nil) or not IsTunnelPortType(PciOfNode(Node)) then
      Continue;
    if NamedHostInterface(PAmlNode(Node^.FirmwareCompanion)) <> PAmlNode(HostNode^.FirmwareCompanion) then
      Continue;
    if not AlreadyLinked(Node, HostNode) then
      AddDeviceLink(Node, HostNode, DeviceLinkOrdering, 0, nil);
    if AlreadyLinked(Node, HostNode) then
      Inc(Result);
  end;
end;

end.
