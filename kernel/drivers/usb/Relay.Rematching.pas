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
  Matching again once the driver index is complete
  (docs/architecture/driver-framework-user-mode-u1.md, "Devices there
  before the index").

  The user-mode drivers are registered when the driver service has
  read their manifests, seconds after the buses were scanned: the
  devices plugged in at boot were matched without them. When the
  service says the index is complete (DriverServiceIndexDone), this
  thread looks at every node:

    - a node with no driver that a new driver matches is offered again
      (the design's "the device manager then looks at unbound nodes
      again"), its declines kept;
    - a started node whose bound driver a new driver outranks
      (Io.DeviceManager.NewDriverOutranking: the user-mode usbtest's
      vendor and product over the HID driver's class) is rebound by
      phase 3's rebind (Io.DeviceStopping): only that interface's
      driver stops, the device stays configured;
    - a started node bound by a dual-mode driver in the other mode
      than the one the index settled on (the built-in default at boot,
      the manifest or /etc/drivers/modes after it) is restarted: its
      driver's probe binds it again in the mode chosen. Any node whose
      driver can stop: a USB interface, a function sub-node (a HID
      sensor hub), an I2C device, a PCI function (virtio-rng).

  An interface claimed along with another (a function's streaming
  interface) is never looked at on its own: it goes with its owner.

  Every USB interface driver can stop (the USB group of phase 3). A
  USB interface whose driver still could not (a late driver that set
  no stop) has its device set up afresh instead
  (Drivers.Xhci.UsbEnumerateDeviceAgain: taken away and enumerated
  again, as if replugged, so its interfaces meet every driver).

  A node whose driver cannot stop and that is no USB interface keeps
  its driver (said in the log). Nothing here runs again for a node
  once it is bound as the index says: the new driver is then among its
  candidates.
}
unit Relay.Rematching;

{$mode objfpc}

interface

procedure StartRematching;
{ The index is complete (again): every node is looked at. }
procedure AskForRematching;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Events,
  Memory.KernelHeap,
  Processes.Thread,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DeviceStopping,
  Drivers.UsbCore,
  Drivers.UsbBus,
  Drivers.UsbInterfaces,
  Relay.Index,
  Relay.UsbDevices,
  Debug.Output,
  Relay.Buses;

const
  RematchThreadPriority = 10;

var
  RematchAsked: TEvent;
  Started: Boolean;

procedure SayNode(Node: PDeviceNode; Driver: PChar; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(Driver);
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ Node is bound by a dual-mode driver in the mode the index no longer
  has for it, on whichever bus: a USB interface, a function sub-node a
  transport made (a HID sensor hub's collections, i2c-hid's:
  hid-sensor-hub, bound when i2c-hid started, before the index), an I2C
  device, a PCI function (each dual-mode driver's start binds a relay
  or drives the device itself as its mode says). A claimed interface
  (UsbInterfaceNodeIsClaimed) has no relay of its own even in user
  mode: it is never asked about. }
function BoundInOtherMode(Node: PDeviceNode): Boolean;
var
  Indexed: PIndexedDriver;
begin
  Result := False;
  if (Node^.State <> DeviceStateStarted) or (Node^.Driver = nil) or
     (Node^.Bus in [DeviceBusRoot, DeviceBusComposite]) then
    Exit;
  if (Node^.Bus = DeviceBusUsb) and UsbInterfaceNodeIsClaimed(Node) then
    Exit;
  Indexed := FindIndexedDriver(Node^.Driver^.Name);
  if (Indexed = nil) or ((Indexed^.Flags and DriverIndexDualMode) = 0) then
    Exit;
  Result := (RelayOfNode(QWord(Node^.Id)) <> nil) <> DualModeDriverRunsInUserMode(Node^.Driver^.Name);
end;

{ Phase 3's rebind of Node to DriverName, or its restart (DriverName
  nil). }
function RunAction(Node: PDeviceNode; Kind: LongWord; DriverName: PChar): Boolean;
var
  Action: PAbiDeviceAction;
begin
  Result := False;
  Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
  if Action = nil then
    Exit;
  Action^.NodeId := QWord(Node^.Id);
  Action^.Action := Kind;
  if DriverName <> nil then
    CopyText(@Action^.Driver[0], DriverName, DeviceDriverNameLength);
  Result := (RunDeviceAction(Action^, True) = ErrorNone) and (Action^.Done <> 0);
  FreeKernelMemory(Action);
end;

{ Node's USB device set up afresh; False if Node is no USB node. }
function EnumerateAgain(Node: PDeviceNode): Boolean;
var
  Device: PUsbDevice;
begin
  Result := False;
  if Node^.Bus <> DeviceBusUsb then
    Exit;
  Device := UsbDeviceOfNode(Node);
  if Device = nil then
    Exit;
  UsbEnumerateDeviceAgain(Device);
  Result := True;
end;

{ The node's driver changes under the actions below (a restart that
  fails leaves it without one), so its name is taken first. }
procedure LookAtStartedNode(Node: PDeviceNode);
var
  Better: PDriverDescription;
  Bound: PDriverDescription;
  BoundName: PChar;
begin
  { A claimed interface goes with the interface whose driver claimed
    it (that one is looked at, and a restart or rebind of it lets go of
    this one and claims it again): on its own it would be restarted
    without the function it belongs to, and left without a driver. }
  if (Node^.Bus = DeviceBusUsb) and UsbInterfaceNodeIsClaimed(Node) then
    Exit;
  Better := NewDriverOutranking(Node);
  if Better <> nil then
  begin
    if NodeCanStop(Node) then
    begin
      SayNode(Node, Better^.Name, ' outranks its driver: rebound');
      if not RunAction(Node, DeviceActionRebind, Better^.Name) then
        SayNode(Node, Better^.Name, ' could not take it (see its status)');
    end
    else if EnumerateAgain(Node) then
      SayNode(Node, Better^.Name, ' outranks its driver, which cannot stop: its USB device is set up again')
    else
      SayNode(Node, Better^.Name, ' outranks its driver, which cannot stop: it keeps its driver');
    Exit;
  end;
  if not BoundInOtherMode(Node) then
    Exit;
  Bound := Node^.Driver;
  if Bound = nil then
    Exit;
  BoundName := Bound^.Name;
  if NodeCanStop(Node) then
  begin
    SayNode(Node, BoundName, ' runs in the other mode now: restarted');
    if not RunAction(Node, DeviceActionRestart, nil) then
      SayNode(Node, BoundName, ' did not start again (see its status)');
  end
  else if EnumerateAgain(Node) then
    SayNode(Node, BoundName, ' runs in the other mode now: its USB device is set up again');
end;

procedure RematchAll;
var
  Ids: PQWord;
  Count: LongInt;
  Index: LongInt;
  Node: PDeviceNode;
  Offered: Boolean;
begin
  Ids := AllocateKernelMemory(SizeOf(QWord) * MaximumDeviceNodes);
  if Ids = nil then
    Exit;
  LockDeviceTree;
  Count := DeviceNodeCount;
  if Count > MaximumDeviceNodes then
    Count := MaximumDeviceNodes;
  for Index := 0 to Count - 1 do
    Ids[Index] := QWord(DeviceNodeAt(Index)^.Id);
  UnlockDeviceTree;
  Offered := False;
  for Index := 0 to Count - 1 do
  begin
    Node := FindDeviceNode(Ids[Index]);
    if Node = nil then
      Continue;
    { A node disabled because each of its drivers was (driver.disable=)
      may have a new one too. }
    if (Node^.State = DeviceStateNoDriver) or ((Node^.State = DeviceStateDisabled) and
       (Node^.StatusCode = DeviceStatusDisabledDriver)) then
    begin
      if OfferNodeToNewDrivers(Node) then
        Offered := True;
    end
    else if Node^.State = DeviceStateStarted then
      LookAtStartedNode(Node);
  end;
  FreeKernelMemory(Ids);
  if Offered then
    BindDevices;
end;

procedure RematchThreadMain(Context: Pointer);
begin
  repeat
    WaitForEvent(RematchAsked);
    RematchAll;
  until False;
end;

procedure StartRematching;
begin
  InitializeEvent(RematchAsked, EventKindSynchronization, False);
  Started := CreateSystemThread(@RematchThreadMain, nil, RematchThreadPriority, 'DriverRematch', False) <> nil;
end;

procedure AskForRematching;
begin
  if Started then
    SignalEvent(RematchAsked);
end;

end.
