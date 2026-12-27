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

  Stopping an interface driver (docs/architecture/stop-and-start.md),
  as Linux's usb_unbind_interface: under the controller's port lock
  (no unplug meanwhile), the endpoints of its interface and of those it
  claimed are closed (UsbDisableInterface: its transfers end), its
  resume and removal handlers are taken back, then its own stop runs,
  then a claimed or own interface with alternate settings is put back
  in setting 0. Its removal frees what it kept. The device and its
  other interfaces go on; the interface is offered again on start. A
  claimed interface's node is a consumer of the claiming one's (an
  ordering link): it stops first, and is bound again by the claiming
  driver's next probe.
}
unit Drivers.UsbInterfaces;

{$mode objfpc}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.UsbCore;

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

type
  { An interface driver's stop: its transfers on the interface ended,
    its endpoints closed; Context is what its probe gave
    UsbSetInterfaceContext (never nil: without one there is nothing to
    stop). False: it could not let go. }
  TUsbInterfaceStop = function(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
    Reason: TDeviceStopReason): Boolean;
  { After the stop: frees what Context holds. Device may be gone (its
    record is kept until the removal returns). }
  TUsbInterfaceRemove = procedure(Device: PUsbDevice; Context: Pointer);

{ After RegisterUsbInterfaceDriver (or for a late one, before it is
  registered): Driver can stop. }
procedure SetUsbInterfaceDriverStop(var Driver: TDriverDescription; Stop: TUsbInterfaceStop;
  Remove: TUsbInterfaceRemove);
{ Node is an interface another interface's driver claimed along with
  its own (a camera's streaming interface, taken by the video control
  interface's driver or its relay): it has no driver choice of its
  own, it goes and comes with its owner. }
function UsbInterfaceNodeIsClaimed(Node: PDeviceNode): Boolean;
{ Called from a probe: what the driver's stop and removal are handed
  for this interface (its record). }
procedure UsbSetInterfaceContext(Device: PUsbDevice; Context: Pointer);
{ Makes the nodes of a configured device and its interfaces, binds
  their drivers and logs what took each interface (the host controller
  driver calls it). }
procedure BindUsbInterfaces(Device: PUsbDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Debug.Output,
  Io.DeviceManager,
  Drivers.UsbBus,
  Drivers.UsbPower;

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
  if (Device^.ProbingNode <> nil) and (Device^.ProbingNode^.BusIndex <> Index) then
    Device^.InterfaceClaimedBy[Index] := Byte(Device^.ProbingNode^.BusIndex + 1);
  Result := True;
end;

procedure UsbSetInterfaceContext(Device: PUsbDevice; Context: Pointer);
begin
  if Device^.ProbingNode <> nil then
    Device^.ProbingNode^.DriverContext := Context;
end;

{ --- Stopping ----------------------------------------------------------------- }

const
  { The built-in interface drivers and the user-mode only ones. }
  MaximumStoppingDrivers = 64;
  RequestSetInterface = 11;
  RequestTypeInterfaceOut = $01;

type
  TStopEntry = record
    Driver: PDriverDescription;
    Stop: TUsbInterfaceStop;
    Remove: TUsbInterfaceRemove;
  end;

var
  StopEntries: array[0..MaximumStoppingDrivers - 1] of TStopEntry;
  StopEntryCount: Integer;
  GoingRoutineAdded: Boolean;

function StopEntryOf(Driver: PDriverDescription): Integer;
var
  Index: Integer;
begin
  if Driver = nil then
    Exit(-1);
  for Index := 0 to StopEntryCount - 1 do
    if StopEntries[Index].Driver = Driver then
      Exit(Index);
  Result := -1;
end;

function UsbInterfaceNodeIsClaimed(Node: PDeviceNode): Boolean;
var
  Device: PUsbDevice;
begin
  Result := False;
  if UsbInterfaceOfNode(Node) = nil then
    Exit;
  Device := UsbDeviceOfNode(Node);
  if (Device = nil) or (Node^.BusIndex < 0) or (Node^.BusIndex >= Device^.Interfaces.InterfaceCount) then
    Exit;
  Result := Device^.InterfaceClaimedBy[Node^.BusIndex] <> 0;
end;

{ Interface Index is claimed by interface Owner's driver. }
function IsClaimedBy(Device: PUsbDevice; Index, Owner: Integer): Boolean;
begin
  Result := Device^.InterfaceClaimedBy[Index] = Byte(Owner + 1);
end;

{ An interface with alternate settings back in setting 0 (Linux's
  usb_set_interface after an unbind), so the next driver finds it as
  configured. }
procedure ResetSetting(Device: PUsbDevice; Index: Integer);
begin
  if Device^.IsGone or (Device^.Interfaces.Interfaces[Index].SettingCount < 2) then
    Exit;
  UsbControlTransfer(Device, RequestTypeInterfaceOut, RequestSetInterface, 0,
    Device^.Interfaces.Interfaces[Index].Number, nil, 0);
end;

function StopUsbInterfaceNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PUsbDevice;
  Own: Integer;
  Index: Integer;
  Entry: Integer;
begin
  Result := True;
  Device := UsbDeviceOfNode(Node);
  if Device = nil then
    { Detached: what had it stopped already. }
    Exit;
  Own := Node^.BusIndex;
  UsbAcquirePortLock(Device);
  { Unplugged meanwhile: its removal handlers ran already. A claimed
    interface goes with the one that claimed it. }
  if Device^.IsTakenAway or (Device^.InterfaceClaimedBy[Own] <> 0) then
  begin
    if Device^.IsTakenAway then
      Node^.DriverContext := nil;
    UsbReleasePortLock(Device);
    Exit;
  end;
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if (Index = Own) or IsClaimedBy(Device, Index, Own) then
      UsbDisableInterface(Device, @Device^.Interfaces.Interfaces[Index]);
  UsbRemoveHandlers(Device, Node^.DriverContext);
  Entry := StopEntryOf(Node^.Driver);
  { A probe that took the interface and kept nothing (a disk that never
    became ready) has nothing to stop. }
  if (Entry >= 0) and (Node^.DriverContext <> nil) then
    Result := StopEntries[Entry].Stop(Device, @Device^.Interfaces.Interfaces[Own], Node^.DriverContext, Reason);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if (Index = Own) or IsClaimedBy(Device, Index, Own) then
    begin
      ResetSetting(Device, Index);
      Device^.InterfaceDrivers[Index] := nil;
      Device^.InterfaceClaimedBy[Index] := 0;
    end;
  UsbReleasePortLock(Device);
end;

procedure RemoveUsbInterfaceNode(Node: PDeviceNode);
var
  Entry: Integer;
  Device: PUsbDevice;
begin
  Device := UsbDeviceOfNode(Node);
  Entry := StopEntryOf(Node^.Driver);
  if (Entry >= 0) and (Node^.DriverContext <> nil) then
    StopEntries[Entry].Remove(Device, Node^.DriverContext);
  Node^.DriverContext := nil;
end;

{ Driver's module goes (Io.DeviceManager's driver going routine): its
  entry is let go (left vacant, so a lookup running meanwhile never sees
  another driver's entry move under it). }
function VacantStopEntry: Integer;
var
  Index: Integer;
begin
  for Index := 0 to StopEntryCount - 1 do
    if StopEntries[Index].Driver = nil then
      Exit(Index);
  Result := -1;
end;

procedure ForgetUsbInterfaceDriver(Driver: PDriverDescription);
var
  Entry: Integer;
begin
  Entry := StopEntryOf(Driver);
  if Entry < 0 then
    Exit;
  StopEntries[Entry].Stop := nil;
  StopEntries[Entry].Remove := nil;
  StopEntries[Entry].Driver := nil;
end;

procedure SetUsbInterfaceDriverStop(var Driver: TDriverDescription; Stop: TUsbInterfaceStop;
  Remove: TUsbInterfaceRemove);
var
  Entry: Integer;
begin
  if not GoingRoutineAdded then
  begin
    AddDriverGoingRoutine(@ForgetUsbInterfaceDriver);
    GoingRoutineAdded := True;
  end;
  Entry := StopEntryOf(@Driver);
  if Entry < 0 then
    Entry := VacantStopEntry;
  if Entry < 0 then
  begin
    if StopEntryCount = MaximumStoppingDrivers then
      Exit;
    Entry := StopEntryCount;
    Inc(StopEntryCount);
  end;
  StopEntries[Entry].Driver := @Driver;
  StopEntries[Entry].Stop := Stop;
  StopEntries[Entry].Remove := Remove;
  Driver.StopDevice := @StopUsbInterfaceNode;
  Driver.RemoveDevice := @RemoveUsbInterfaceNode;
  Driver.StopRefusal := nil;
end;

{ The interfaces Node's driver claimed in its probe: bound to it (the
  first time, or again after its restart), each a consumer of Node's. }
procedure BindInterfacesClaimedBy(Device: PUsbDevice; Node: PDeviceNode);
var
  Index: Integer;
  Claimed: PDeviceNode;
  Link: Integer;
  Linked: Boolean;
begin
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
  begin
    Claimed := Device^.InterfaceNodes[Index];
    if (Claimed = nil) or not IsClaimedBy(Device, Index, Node^.BusIndex) then
      Continue;
    Linked := False;
    for Link := 0 to Claimed^.LinkCount - 1 do
      if Claimed^.Links[Link].Supplier = Node then
        Linked := True;
    if not Linked then
      AddDeviceLink(Claimed, Node, DeviceLinkOrdering, 0, nil);
    if Claimed^.State <> DeviceStateStarted then
      BindClaimedDeviceNode(Claimed, Node^.Driver, 'its interface was claimed by the driver of another');
  end;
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
  Claimed: Integer;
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
    { Claimed by this very driver (a restart of the claimed node):
      it has it already. }
    if (Device^.InterfaceClaimedBy[Index] <> 0) and TextIsEqual(Device^.InterfaceDrivers[Index], Node^.Driver^.Name) then
      Exit(DeviceStartOk);
    SetNodeReason(Node, 'another driver claimed the interface');
    Exit(DeviceStartDeclined);
  end;
  Probe := TUsbClassProbe(Node^.Driver^.BusRoutine);
  Device^.ProbingDriver := Node^.Driver^.Name;
  Device^.ProbingNode := Node;
  Took := Probe(Device, UsbInterface);
  Device^.ProbingDriver := nil;
  Device^.ProbingNode := nil;
  if not Took then
  begin
    { What it claimed on the way is let go. }
    for Claimed := 0 to Device^.Interfaces.InterfaceCount - 1 do
      if IsClaimedBy(Device, Claimed, Index) then
      begin
        Device^.InterfaceDrivers[Claimed] := nil;
        Device^.InterfaceClaimedBy[Claimed] := 0;
      end;
    Node^.DriverContext := nil;
    SetNodeReason(Node, 'its probe left the interface alone');
    Exit(DeviceStartDeclined);
  end;
  Device^.InterfaceDrivers[Index] := Node^.Driver^.Name;
  Device^.InterfaceClaimedBy[Index] := 0;
  BindInterfacesClaimedBy(Device, Node);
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
  { usb_new_device's pm_runtime_put_sync_autosuspend. }
  FinishUsbDevicePowerSetUp(Device);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    WriteInterfaceLine(Device, Index);
end;

finalization
  if GoingRoutineAdded then
    RemoveDriverGoingRoutine(@ForgetUsbInterfaceDriver);
end.
