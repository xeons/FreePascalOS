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
  Binding class drivers to a USB device's interfaces.

  Once a device is configured, its configuration descriptor is walked
  (Drivers.UsbDescriptors), and the device and each interface get a
  device node (Drivers.UsbBus). The device manager matches them against
  the drivers' tables (Io.UsbMatching: Linux's usb_device_id rules) and
  ranks the candidates; here they are started at once, in this thread
  (the one setting the device up, which holds the controller's port
  lock, or the controller's start), the device's node first (the
  generic driver), then each interface's in order. A class driver is
  an interface driver: its start is its probe, handed the device and
  the interface; declining passes the interface to the next candidate.
  A wireless keyboard and mouse receiver's boot keyboard interface and
  its mouse interface each get a driver (the HID driver twice), a
  disk's storage interface its own. A driver may claim further
  interfaces that belong to the function it drives (UsbClaimInterface:
  an audio function's streaming interface with its control interface):
  those are not started on their own, and their nodes are bound to it.

  Then each interface is logged, one line apiece, with what it is, its
  endpoints and the driver that took it ("no driver" otherwise):

    [usb] Port 2: interface 1 class 03/01/02 (HID boot mouse), endpoint 82 interrupt IN 8 bytes, driver hid
}
unit Drivers.UsbInterfaces;

{$mode objfpc}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.Xhci;

type
  { Offered an interface of Device; True if the driver took it. }
  TUsbClassProbe = function(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;

{ Fills Driver in as an interface driver whose rules are Matches (USB
  entries, Io.UsbMatching) and registers it with the device manager
  (before the controllers start; Io.BuiltinDrivers): Probe is called
  with each interface node it is chosen for. }
procedure RegisterUsbInterfaceDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Probe: TUsbClassProbe);
{ The same for a driver known only once the system runs (a user-mode
  driver the driver service registered: Relay.UsbDevices), with
  Driver's name, matches and BusRoutine (its probe) filled in; offered
  the interfaces of devices plugged in from then on. False if the
  device manager refused it (its name taken, the table full). }
function RegisterLateUsbInterfaceDriver(Driver: PDriverDescription): Boolean;
{ Called from a probe: claims interface Number of the device for the
  driver being offered one. False if there is no such interface or
  another driver has it. }
function UsbClaimInterface(Device: PUsbDevice; Number: Byte): Boolean;
{ Makes the nodes of a configured device and its interfaces, binds
  their drivers and logs what took each interface (the host controller
  driver calls it). }
procedure BindUsbInterfaces(Device: PUsbDevice);

implementation

uses
  Abi.SystemCalls,
  Debug.Output,
  Io.DeviceManager,
  Drivers.UsbBus;

function InterfaceIndexOf(Device: PUsbDevice; Number: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if Device^.Interfaces.Interfaces[Index].Number = Number then
      Exit(Index);
  Result := -1;
end;

function UsbClaimInterface(Device: PUsbDevice; Number: Byte): Boolean;
var
  Index: Integer;
begin
  Index := InterfaceIndexOf(Device, Number);
  if (Index < 0) or (Device^.ProbingDriver = nil) or
     ((Device^.InterfaceDrivers[Index] <> nil) and (Device^.InterfaceDrivers[Index] <> Device^.ProbingDriver)) then
    Exit(False);
  Device^.InterfaceDrivers[Index] := Device^.ProbingDriver;
  Result := True;
end;

{ The start routine of every interface driver: its probe, handed the
  node's device and interface. }
function StartUsbInterface(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PUsbDevice;
  UsbInterface: PUsbInterfaceInfo;
  Index: Integer;
  Probe: TUsbClassProbe;
  Took: Boolean;
begin
  Device := UsbDeviceOfNode(Node);
  UsbInterface := UsbInterfaceOfNode(Node);
  if (Device = nil) or (UsbInterface = nil) or Device^.IsGone or Device^.IsTakenAway then
  begin
    SetNodeReason(Node, 'the device is gone');
    Exit(DeviceStartFailed);
  end;
  Index := Node^.BusIndex;
  if Device^.InterfaceDrivers[Index] <> nil then
  begin
    SetNodeReason(Node, 'another driver claimed the interface');
    Exit(DeviceStartDeclined);
  end;
  Probe := TUsbClassProbe(Node^.Driver^.BusRoutine);
  Device^.ProbingDriver := Node^.Driver^.Name;
  Took := Probe(Device, UsbInterface);
  Device^.ProbingDriver := nil;
  if not Took then
  begin
    SetNodeReason(Node, 'its probe left the interface alone');
    Exit(DeviceStartDeclined);
  end;
  Device^.InterfaceDrivers[Index] := Node^.Driver^.Name;
  Result := DeviceStartOk;
end;

procedure RegisterUsbInterfaceDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Probe: TUsbClassProbe);
begin
  RegisterBusDriver(Driver, DeviceBusUsb, Name, Matches, DeviceServiceIoSystem, @StartUsbInterface);
  Driver.BusRoutine := Pointer(Probe);
end;

function RegisterLateUsbInterfaceDriver(Driver: PDriverDescription): Boolean;
begin
  Driver^.Bus := DeviceBusUsb;
  Driver^.StartDevice := @StartUsbInterface;
  Result := RegisterLateDeviceDriver(Driver);
end;

procedure WriteEndpoint(const Endpoint: TUsbEndpointInfo);
begin
  DebugWriteHex(Endpoint.Address, 2);
  DebugWrite(' ');
  DebugWrite(UsbTransferTypeName(Endpoint.Attributes));
  if (Endpoint.Address and $80) <> 0 then
    DebugWrite(' IN ')
  else
    DebugWrite(' OUT ');
  DebugWriteDecimal(Endpoint.MaximumPacket);
  DebugWrite(' bytes');
end;

procedure WriteInterfaceLine(Device: PUsbDevice; Index: Integer);
var
  UsbInterface: PUsbInterfaceInfo;
  Endpoint: Integer;
begin
  UsbInterface := @Device^.Interfaces.Interfaces[Index];
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': interface ');
  DebugWriteDecimal(UsbInterface^.Number);
  DebugWrite(' class ');
  DebugWriteHex(UsbInterface^.InterfaceClass, 2);
  DebugWrite('/');
  DebugWriteHex(UsbInterface^.Subclass, 2);
  DebugWrite('/');
  DebugWriteHex(UsbInterface^.Protocol, 2);
  DebugWrite(' (');
  DebugWrite(UsbInterfaceKindName(UsbInterface^.InterfaceClass, UsbInterface^.Subclass, UsbInterface^.Protocol));
  DebugWrite(')');
  if UsbInterface^.SettingCount > 1 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(UsbInterface^.SettingCount);
    DebugWrite(' settings');
  end;
  if UsbInterface^.EndpointCount = 0 then
    DebugWrite(', no endpoints')
  else if UsbInterface^.EndpointCount = 1 then
    DebugWrite(', endpoint ')
  else
    DebugWrite(', endpoints ');
  for Endpoint := 0 to UsbInterface^.EndpointCount - 1 do
  begin
    if Endpoint > 0 then
      DebugWrite(' + ');
    WriteEndpoint(UsbInterface^.Endpoints[Endpoint]);
  end;
  if UsbInterface^.HidReportLength <> 0 then
  begin
    DebugWrite(', report descriptor ');
    DebugWriteDecimal(UsbInterface^.HidReportLength);
    DebugWrite(' bytes');
  end;
  if Device^.InterfaceDrivers[Index] <> nil then
  begin
    DebugWrite(', driver ');
    DebugWriteLine(Device^.InterfaceDrivers[Index]);
  end
  else
    DebugWriteLine(', no driver');
  DebugEndMessage;
end;

procedure WriteBadConfiguration(Device: PUsbDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(': its configuration descriptor is cut short; the interfaces before that are used');
  DebugEndMessage;
end;

{ The interfaces a driver claimed along with the one it took: their
  nodes are bound to it. }
procedure BindClaimedInterfaces(Device: PUsbDevice);
var
  Index: Integer;
  Node: PDeviceNode;
begin
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
  begin
    Node := Device^.InterfaceNodes[Index];
    if (Node <> nil) and (Device^.InterfaceDrivers[Index] <> nil) and (Node^.State <> DeviceStateStarted) then
      BindClaimedDeviceNode(Node, FindDeviceDriver(Device^.InterfaceDrivers[Index]),
        'its interface was claimed by the driver of another');
  end;
end;

procedure BindUsbInterfaces(Device: PUsbDevice);
var
  Index: Integer;
begin
  if not ParseUsbConfiguration(Device^.Configuration, Device^.ConfigurationLength, Device^.Interfaces) then
    WriteBadConfiguration(Device);
  { No other thread starts these nodes: binding is held from making
    them until every one was tried. }
  AcquireDeviceBinding;
  CreateUsbNodes(Device);
  if Device^.Node <> nil then
    StartBusChildNow(Device^.Node);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if (Device^.InterfaceNodes[Index] <> nil) and (Device^.InterfaceDrivers[Index] = nil) then
      StartBusChildNow(Device^.InterfaceNodes[Index]);
  { After every start: a driver may claim an interface after it, or one
    already passed over. }
  BindClaimedInterfaces(Device);
  ReleaseDeviceBinding;
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    WriteInterfaceLine(Device, Index);
end;

end.
