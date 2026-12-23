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
  The USB4 connection manager (USB4 specification chapter 6): one
  thread per host interface, started at boot without waiting for it.

  1. The host interfaces are found and powered (Drivers.Usb4HostInterface).
  2. The firmware is told the operating system runs the domain
     (Usb4.FirmwareHandover). Where it refuses and its own connection
     manager runs (Intel's firmware), the domain is left to it.
  3. The host router: enumerated, its adapters read and logged, then
     reset the way Linux does for USB4 version 1 host routers (a
     downstream port reset on each USB4 port, every protocol adapter
     disabled, every path entry from HopID 8 cleared), so nothing the
     firmware set up is left half known; devices come back as hot plug
     events. Hot plug events are turned on on its lane adapters.
  4. Each USB4 port with its link up gets its device router set up
     (HandleConnect): the link waited for and unlocked, the router
     enumerated and configured, lanes bonded, its DROM read (vendor and
     device names), the link's speed and width read, then its tunnels
     (Usb4.TunnelManager), then the routers below it.
  5. Then it waits for hot plug events and notifications: a plugged
     lane adapter is set up as in 4, an unplugged one has its routers
     and their tunnels torn down; a DP OUT's events add and remove its
     DisplayPort tunnel. Every 250 ms (or when woken) it also polls
     DisplayPort tunnels waiting for the display, the PCIe rescan, the
     policy and approvals, and a resume (after which everything starts
     over at 3).

  6. Its host interface's driver stopping (Device Manager, a restart)
     ends the thread after the domain is taken down (Usb4.Teardown):
     the tunnels, deepest first, then the device routers, deepest
     first; started again, the node's domain starts over at 1 in the
     same slot.

  Anything that fails is logged with the reason, the device is left as
  it is, and the thread goes on; boot never waits for any of it.
  The usb4=off kernel option keeps the host interfaces untouched.
}
unit Usb4.ConnectionManager;

{$mode objfpc}

interface

{ Starts the connection manager's start-up thread (from Io.Startup). }
procedure StartUsb4;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.Clock,
  Processes.Thread,
  Usb4.Routes,
  Usb4.ControlPackets,
  Usb4.Registers,
  Usb4.Access,
  Usb4.Topology,
  Usb4.Capabilities,
  Usb4.Drom,
  Usb4.RouterOperations,
  Usb4.RouterSetup,
  Usb4.Links,
  Usb4.Paths,
  Usb4.Tunnels,
  Usb4.ControlChannel,
  Usb4.FirmwareHandover,
  Usb4.Report,
  Usb4.Domains,
  Usb4.TunnelManager,
  Usb4.Teardown,
  Kernel.Mutex,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Io.PciHotplug,
  Drivers.Usb4HostInterface,
  Debug.Output;

const
  ThreadStackSize = 256 * 1024;
  ThreadPriority = 16;
  EventWaitMs = 250;
  { A stop waits this long for the thread (a router being set up takes
    a few seconds at most). }
  EndMilliseconds = 10000;

var
  { Domain records are made and their threads started under it (the
    start-up thread and a node's start after boot). }
  DomainsLock: TMutex;

{ --- Logging ------------------------------------------------------------ }

procedure WriteAdapterList(var Domain: TUsb4Domain; Router: Integer);
var
  Index: Integer;
  Adapter: PUsb4Adapter;
begin
  DebugBeginMessage;
  DebugWriteTag('usb4');
  DebugWrite('  adapters:');
  for Index := 1 to Domain.Topology.Routers[Router].MaxAdapter do
  begin
    if Index >= Usb4MaximumAdapters then
      Break;
    Adapter := @Domain.Topology.Routers[Router].Adapters[Index];
    if not Adapter^.Present or (Adapter^.AdapterType = AdapterTypeUnused) then
      Continue;
    DebugWrite(' ');
    DebugWriteDecimal(Index);
    DebugWrite('=');
    DebugWrite(AdapterTypeName(Adapter^.AdapterType));
    if Adapter^.Usb4PortCapability <> 0 then
      DebugWrite('(USB4 port)');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteRouterSummary(var Domain: TUsb4Domain; Router: Integer);
var
  R: PUsb4Router;
begin
  R := @Domain.Topology.Routers[Router];
  DebugBeginMessage;
  DebugWriteTag('usb4');
  if R^.Route = 0 then
    DebugWrite('host router ')
  else
  begin
    DebugWrite('device router ');
    DebugWriteHex(R^.Route, 1);
    DebugWrite(' ');
  end;
  DebugWriteHex(R^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(R^.DeviceId, 4);
  if R^.Usb4Version > 0 then
  begin
    DebugWrite(' USB4 version ');
    DebugWriteDecimal(R^.Usb4Version);
  end
  else
    DebugWrite(' Thunderbolt 3');
  DebugWrite(', ');
  DebugWriteDecimal(R^.MaxAdapter);
  DebugWrite(' adapters, upstream ');
  DebugWriteDecimal(R^.UpstreamAdapter);
  DebugWrite(', UID ');
  DebugWriteHex(R^.Uid, 16);
  if R^.VendorName[0] <> #0 then
  begin
    DebugWrite(', "');
    DebugWrite(@R^.VendorName[0]);
    DebugWrite(' ');
    DebugWrite(@R^.DeviceName[0]);
    DebugWrite('"');
  end;
  if R^.Route <> 0 then
  begin
    DebugWrite(', link Gen ');
    DebugWriteDecimal(R^.LinkGeneration);
    DebugWrite(' x');
    DebugWriteDecimal(R^.LinkLanes);
    DebugWrite(' (');
    DebugWriteDecimal(R^.LinkGigabitsPerLane * R^.LinkLanes);
    DebugWrite(' Gb/s)');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The DROM ----------------------------------------------------------- }

procedure ReadDeviceDrom(var Domain: TUsb4Domain; Router: Integer);
var
  R: PUsb4Router;
  Outcome: TUsb4Result;
  Size: Integer;
  Information: TDromInformation;
  Parsed: TDromParseResult;
begin
  R := @Domain.Topology.Routers[Router];
  Outcome := ReadDromBytes(Domain.Access, R^.Route, 0, @Domain.DromImage[0], 16);
  if Outcome <> Usb4Success then
  begin
    SayRouterResult(Domain, Router, 'DROM not read', Outcome);
    Exit;
  end;
  Size := DromSizeFromHeader(@Domain.DromImage[0], 16);
  if (Size = 0) or (Size > DromMaximumBytes) then
  begin
    SayRouter(Domain, Router, 'DROM header gives no usable size');
    Exit;
  end;
  Outcome := ReadDromBytes(Domain.Access, R^.Route, 0, @Domain.DromImage[0], (Size + 3) and not 3);
  if Outcome <> Usb4Success then
  begin
    SayRouterResult(Domain, Router, 'DROM not read', Outcome);
    Exit;
  end;
  Parsed := ParseDrom(@Domain.DromImage[0], Size, Information);
  if Parsed <> DromParsed then
  begin
    SayRouter(Domain, Router, DromParseResultName(Parsed));
    Exit;
  end;
  if not Information.UidChecksumGood or not Information.DataChecksumGood then
    SayRouter(Domain, Router, 'DROM checksum wrong; names used anyway');
  SetText(R^.VendorName, @Information.VendorName[0]);
  SetText(R^.DeviceName, @Information.DeviceName[0]);
  R^.DromVendorId := Information.VendorId;
  R^.DromProductId := Information.ProductId;
end;

{ --- Routers ------------------------------------------------------------ }

procedure EnableLaneHotPlug(var Domain: TUsb4Domain; Router: Integer);
var
  Index: Integer;
  R: PUsb4Router;
begin
  R := @Domain.Topology.Routers[Router];
  for Index := 1 to R^.MaxAdapter do
    if (Index < Usb4MaximumAdapters) and IsLaneAdapter(R^.Adapters[Index]) and (Index <> R^.UpstreamAdapter) then
      EnableHotPlugEvents(Domain.Access, R^.Route, Index);
end;

procedure HandleConnect(var Domain: TUsb4Domain; Parent: Integer; Adapter: Byte); forward;

{ The lane 0 adapters of Router's USB4 ports below it with a link up. }
procedure ScanDownstreamPorts(var Domain: TUsb4Domain; Router: Integer);
var
  Index: Integer;
  R: PUsb4Router;
  Status: TUsb4LaneStatus;
begin
  R := @Domain.Topology.Routers[Router];
  for Index := 1 to R^.MaxAdapter do
  begin
    if Index >= Usb4MaximumAdapters then
      Break;
    if not IsLaneAdapter(R^.Adapters[Index]) or (Index = R^.UpstreamAdapter) or
       (R^.Adapters[Index].LaneNumber <> 0) or (R^.Adapters[Index].RemoteRouter <> Usb4NoRouter) then
      Continue;
    if (R^.Adapters[Index].OtherLane = 0) and (R^.Adapters[Index].Usb4PortCapability = 0) then
      Continue;
    if (ReadLaneStatus(Domain.Access, R^.Route, R^.Adapters[Index], Status) = Usb4Success) and
       LaneIsUp(Status.State) then
      HandleConnect(Domain, Router, Index);
  end;
end;

procedure HandleConnect(var Domain: TUsb4Domain; Parent: Integer; Adapter: Byte);
var
  Upper: PUsb4Router;
  Route: TUsb4Route;
  Status: TUsb4LaneStatus;
  Up: Byte;
  Slot: Integer;
  R: PUsb4Router;
  Outcome: TUsb4Result;
begin
  Upper := @Domain.Topology.Routers[Parent];
  if (Adapter = 0) or (Adapter >= Usb4MaximumAdapters) or not IsLaneAdapter(Upper^.Adapters[Adapter]) then
    Exit;
  { Lane 1 follows lane 0. }
  if Upper^.Adapters[Adapter].LaneNumber <> 0 then
    Exit;
  if RouterBelow(Domain.Topology, Parent, Adapter) >= 0 then
    Exit;
  Route := DownstreamRoute(Upper^.Route, Adapter);
  if Route = 0 then
  begin
    SayRouter(Domain, Parent, 'a device is connected deeper than a domain may go; left alone');
    Exit;
  end;
  if not WaitForLaneUp(Domain.Access, Upper^.Route, Upper^.Adapters[Adapter], Status) then
  begin
    SayRouter(Domain, Parent, 'a device is connected but its link did not come up');
    Exit;
  end;
  if Upper^.Usb4Version > 0 then
    UnlockAdapter(Domain.Access, Upper^.Route, Adapter);
  Outcome := Domain.Access.UpstreamAdapter(Domain.Access.Context, Route, Up);
  if Outcome <> Usb4Success then
  begin
    SayRouterResult(Domain, Parent, 'the router below does not answer', Outcome);
    Exit;
  end;
  Slot := AddRouter(Domain.Topology, Route, Parent);
  if Slot < 0 then
  begin
    SayRouter(Domain, Parent, 'too many routers; the new one is left alone');
    Exit;
  end;
  R := @Domain.Topology.Routers[Slot];
  R^.UpstreamAdapter := Up;
  Outcome := ReadRouterIdentity(Domain.Access, R^);
  if Outcome = Usb4Success then
    Outcome := ReadRouterAdapters(Domain.Access, R^);
  if (Outcome = Usb4Success) and ((Up = 0) or (Up >= Usb4MaximumAdapters) or not IsLaneAdapter(R^.Adapters[Up])) then
    Outcome := Usb4BadData;
  if Outcome = Usb4Success then
  begin
    LinkRouters(Domain.Topology, Parent, Adapter, Slot, Up);
    Outcome := EnumerateRouter(Domain.Access, R^);
  end;
  if Outcome <> Usb4Success then
  begin
    SayRouterResult(Domain, Parent, 'the router below could not be enumerated', Outcome);
    RemoveRouter(Domain.Topology, Slot);
    Exit;
  end;
  Outcome := SetUpDeviceRouter(Domain.Access, R^, Domain.Topology.Routers[Parent],
    LinkIsUsb4(Domain.Access, Route, R^.Adapters[Up]));
  if Outcome <> Usb4Success then
    SayRouterResult(Domain, Slot, 'router set-up (ROUTER_CS_5, router ready)', Outcome);
  if R^.Usb4Version > 0 then
    ReadBufferAllocation(Domain.Access, R^);
  Outcome := BondLanes(Domain.Access, Domain.Topology, Slot);
  if (Outcome <> Usb4Success) and (Outcome <> Usb4NotSupported) then
    SayRouterResult(Domain, Slot, 'lane bonding', Outcome);
  ReadLinkAttributes(Domain.Access, Domain.Topology, Slot);
  SetLinkConfigured(Domain.Access, Domain.Topology, Slot, True);
  Outcome := SetConfigurationValid(Domain.Access, R^);
  if Outcome <> Usb4Success then
    SayRouterResult(Domain, Slot, 'configuration valid', Outcome);
  EnableLaneHotPlug(Domain, Slot);
  ReadDeviceDrom(Domain, Slot);
  R^.State := RouterConfigured;
  WriteRouterSummary(Domain, Slot);
  WriteAdapterList(Domain, Slot);
  PublishDomain(Domain);
  SetUpTunnelsFor(Domain, Slot);
  ScanDownstreamPorts(Domain, Slot);
end;

{ Router Lower and everything below it: tunnels down, forgotten. }
procedure HandleDisconnect(var Domain: TUsb4Domain; Lower: Integer);
var
  Index: Integer;
  Route: TUsb4Route;
begin
  Route := Domain.Topology.Routers[Lower].Route;
  for Index := 1 to Usb4MaximumRouters - 1 do
    if (Domain.Topology.Routers[Index].State <> RouterUnused) and
       RouteIsBelow(Domain.Topology.Routers[Index].Route, Route) then
      Domain.Topology.Routers[Index].State := RouterUnplugged;
  TearDownUnpluggedTunnels(Domain);
  for Index := 1 to Usb4MaximumRouters - 1 do
    if Domain.Topology.Routers[Index].State = RouterUnplugged then
    begin
      SayRouter(Domain, Index, 'unplugged');
      Domain.Approved[Index] := False;
      RemoveRouter(Domain.Topology, Index);
    end;
  PublishDomain(Domain);
end;

{ --- The host router ------------------------------------------------------ }

procedure DisableProtocolAdapter(var Domain: TUsb4Domain; constref Adapter: TUsb4Adapter);
var
  Clear: LongWord;
  Offset: Word;
begin
  if Adapter.AdapterCapability = 0 then
    Exit;
  case Adapter.AdapterType of
    AdapterTypePcieDown, AdapterTypePcieUp:
      begin
        Clear := PcieCs0PathEnable;
        Offset := PcieCs0;
      end;
    AdapterTypeUsb3Down, AdapterTypeUsb3Up:
      begin
        Clear := Usb3Cs0PathEnable or Usb3Cs0Valid;
        Offset := Usb3Cs0;
      end;
    AdapterTypeDpIn, AdapterTypeDpOut:
      begin
        Clear := DpCs0VideoEnable or DpCs0AuxEnable;
        Offset := DpCs0;
      end;
  else
    Exit;
  end;
  ModifyDword(Domain.Access, 0, Adapter.Number, Usb4SpaceAdapter, Adapter.AdapterCapability + Offset, Clear, 0);
end;

procedure ResetHostRouter(var Domain: TUsb4Domain);
var
  Host: PUsb4Router;
  Index: Integer;
  Hop: Integer;
  Adapter: PUsb4Adapter;
begin
  Host := @Domain.Topology.Routers[0];
  if Host^.Usb4Version <> 1 then
    Exit;
  for Index := 1 to Host^.MaxAdapter do
  begin
    if Index >= Usb4MaximumAdapters then
      Break;
    Adapter := @Host^.Adapters[Index];
    if not Adapter^.Present or (Index = Host^.UpstreamAdapter) then
      Continue;
    if IsLaneAdapter(Adapter^) then
    begin
      if Adapter^.Usb4PortCapability = 0 then
        Continue;
      ResetUsb4Port(Domain.Access, 0, Adapter^);
    end
    else if IsProtocolAdapter(Adapter^) then
      DisableProtocolAdapter(Domain, Adapter^)
    else
      Continue;
    for Hop := PathMinimumHopId to Adapter^.MaxInputHop do
      ClearPathEntry(Domain.Access, Host^, Adapter^, Hop);
  end;
end;

procedure DropEvents(var Domain: TUsb4Domain);
var
  Packet: TUsb4Packet;
begin
  WaitForChannelEvent(Domain.Channel, 50);
  while TakeChannelEvent(Domain.Channel, Packet) do
    ;
end;

function SetUpHostRouter(var Domain: TUsb4Domain): Boolean;
var
  Slot: Integer;
  Host: PUsb4Router;
  Outcome: TUsb4Result;
  Up: Byte;
begin
  Result := False;
  ClearTopology(Domain.Topology);
  ZeroMemory(@Domain.TunnelUsed, SizeOf(Domain.TunnelUsed));
  ZeroMemory(@Domain.Approved, SizeOf(Domain.Approved));
  Slot := AddRouter(Domain.Topology, 0, -1);
  Host := @Domain.Topology.Routers[Slot];
  Outcome := Domain.Access.UpstreamAdapter(Domain.Access.Context, 0, Up);
  if Outcome = Usb4Success then
  begin
    Host^.UpstreamAdapter := Up;
    Outcome := ReadRouterIdentity(Domain.Access, Host^);
  end;
  if Outcome = Usb4Success then
    Outcome := ReadRouterAdapters(Domain.Access, Host^);
  if Outcome = Usb4Success then
    Outcome := EnumerateRouter(Domain.Access, Host^);
  if Outcome <> Usb4Success then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb4');
    DebugWrite('the host router does not answer configuration reads: ');
    DebugWriteLine(Usb4ResultName(Outcome));
    DebugEndMessage;
    Domain.StatusText := 'the host router does not answer configuration reads';
    Exit;
  end;
  Host^.State := RouterConfigured;
  if Host^.Usb4Version > 0 then
    ReadBufferAllocation(Domain.Access, Host^);
  { The host router's DROM is often not there (the operation is not
    supported); it is tried for the names. }
  ReadDeviceDrom(Domain, Slot);
  WriteRouterSummary(Domain, Slot);
  WriteAdapterList(Domain, Slot);
  ResetHostRouter(Domain);
  { What the reset itself caused is not news. }
  SleepMilliseconds(100);
  DropEvents(Domain);
  { A PCIe tunnel the firmware made went with the reset: what boot found
    behind it is gone now. }
  RescanPciHotplugPorts;
  EnableLaneHotPlug(Domain, Slot);
  Result := True;
end;

{ --- Events ------------------------------------------------------------- }

function LinkStillUp(var Domain: TUsb4Domain; Router: Integer; Adapter: Byte): Boolean;
var
  Status: TUsb4LaneStatus;
begin
  Result := (ReadLaneStatus(Domain.Access, Domain.Topology.Routers[Router].Route,
    Domain.Topology.Routers[Router].Adapters[Adapter], Status) = Usb4Success) and LaneIsUp(Status.State);
end;

procedure HandlePacket(var Domain: TUsb4Domain; constref Packet: TUsb4Packet);
var
  Plug: TUsb4HotPlugEvent;
  Notification: TUsb4Notification;
  Router: Integer;
  Below: Integer;
  AdapterType: LongWord;
begin
  if (Packet.Kind = Usb4PacketHotPlug) and ReadHotPlugEvent(Packet, Plug) then
  begin
    Router := FindRouter(Domain.Topology, Plug.Route);
    if (Router < 0) or (Plug.Adapter >= Usb4MaximumAdapters) then
      Exit;
    AdapterType := Domain.Topology.Routers[Router].Adapters[Plug.Adapter].AdapterType;
    if AdapterType = AdapterTypeLane then
    begin
      Below := RouterBelow(Domain.Topology, Router, Plug.Adapter);
      if Plug.Unplugged then
      begin
        { An unplug the reset at start left queued, with the link up
          again by now, is old news. }
        if (Below >= 0) and not LinkStillUp(Domain, Router, Plug.Adapter) then
          HandleDisconnect(Domain, Below);
      end
      else if Below < 0 then
        HandleConnect(Domain, Router, Plug.Adapter);
    end
    else if (AdapterType = AdapterTypeDpOut) or (AdapterType = AdapterTypeDpIn) then
      HandleDisplayPortPlug(Domain, Router, Plug.Adapter, Plug.Unplugged);
    Exit;
  end;
  if (Packet.Kind = Usb4PacketNotification) and ReadNotification(Packet, Notification) then
  begin
    Router := FindRouter(Domain.Topology, Notification.Route);
    DebugBeginMessage;
    DebugWriteTag('usb4');
    DebugWrite('notification from router ');
    DebugWriteHex(Notification.Route, 1);
    DebugWrite(' adapter ');
    DebugWriteDecimal(Notification.Adapter);
    DebugWrite(': ');
    DebugWriteLine(NotificationEventName(Notification.Event));
    DebugEndMessage;
    { A DP OUT's display came or went (USB4 routers say so this way). }
    if (Notification.Event = Usb4EventDpConnectionChange) and (Router >= 0) and
       (Notification.Adapter < Usb4MaximumAdapters) then
      HandleDisplayPortPlug(Domain, Router, Notification.Adapter, False);
  end;
end;

procedure ApplyApprovals(var Domain: TUsb4Domain);
var
  Uids: array[0..7] of QWord;
  Count: Integer;
  Index: Integer;
  Router: Integer;
  Changed: Boolean;
begin
  Changed := Domain.PolicySeen <> Usb4TunnelPolicy;
  if Changed then
  begin
    Domain.PolicySeen := Usb4TunnelPolicy;
    DebugBeginMessage;
    DebugWriteTag('usb4');
    DebugWrite('tunnel policy now ');
    case Domain.PolicySeen of
      Usb4TunnelPolicyNever: DebugWriteLine('never (tunnels already up stay until unplugged)');
      Usb4TunnelPolicyAlways: DebugWriteLine('always');
    else
      DebugWriteLine('ask (USB3 and DisplayPort at once, PCIe once approved)');
    end;
    DebugEndMessage;
  end;
  Count := TakeUsb4Approvals(Uids);
  for Index := 0 to Count - 1 do
    for Router := 1 to Usb4MaximumRouters - 1 do
      if (Domain.Topology.Routers[Router].State = RouterConfigured) and
         ((Uids[Index] = 0) or (Domain.Topology.Routers[Router].Uid = Uids[Index])) and
         not Domain.Approved[Router] then
      begin
        Domain.Approved[Router] := True;
        SayRouter(Domain, Router, 'PCIe tunnel approved');
        Changed := True;
      end;
  if Changed then
    ReconsiderTunnels(Domain);
end;

procedure StartOver(var Domain: TUsb4Domain);
begin
  { The hardware was reset under the tunnels: forget them, no I/O. }
  ZeroMemory(@Domain.TunnelUsed, SizeOf(Domain.TunnelUsed));
  SayDomain(Domain, 'resumed: the domain is set up again');
  if SetUpHostRouter(Domain) then
  begin
    PublishDomain(Domain);
    ScanDownstreamPorts(Domain, 0);
  end;
end;

{ The domain taken down for a stop: the tunnels, then the device
  routers, deepest first (Usb4.Teardown). }
procedure TakeDomainDown(var Domain: TUsb4Domain);
var
  Order: array[0..Usb4MaximumRouters - 1] of Integer;
  Count: Integer;
  Index: Integer;
begin
  TearDownTunnelsForStop(Domain);
  Count := OrderRouterRemoval(Domain.Topology, Order);
  for Index := 0 to Count - 1 do
  begin
    SayRouter(Domain, Order[Index], 'removed (the host interface''s driver stops)');
    Domain.Approved[Order[Index]] := False;
    RemoveRouter(Domain.Topology, Order[Index]);
  end;
end;

{ The host interface brought up, the firmware asked, the host router
  set up; then events until the stop. }
procedure RunDomainUntilStopped(Domain: PUsb4Domain);
var
  Packet: TUsb4Packet;
begin
  Domain^.Host := StartUsb4HostInterface(Domain^.Index);
  if Domain^.Host = nil then
  begin
    Domain^.State := Usb4DomainFailed;
    Domain^.StatusText := 'the host interface could not be brought up';
    PublishDomain(Domain^);
    Exit;
  end;
  InitializeControlChannel(Domain^.Channel, Domain^.Host);
  Domain^.Access := ChannelAccess(@Domain^.Channel);
  NegotiateUsb4Control(Domain^.Handover);
  DebugBeginMessage;
  DebugWriteTag('usb4');
  DebugWrite('firmware handover (_OSC): ');
  DebugWrite(HandoverResultName(Domain^.Handover.Result));
  DebugWrite(', tunneling controls ');
  DebugWriteHex(Domain^.Handover.Granted, 1);
  DebugWrite(', firmware connection manager ');
  if Domain^.Host^.FirmwareCmRunning then
    DebugWriteLine('running')
  else
    DebugWriteLine('not running');
  DebugEndMessage;
  if (Domain^.Handover.Result <> HandoverGranted) and (Domain^.Handover.Result <> HandoverNoAcpi) and
     (Domain^.Handover.Result <> HandoverNoOsc) and Domain^.Host^.FirmwareCmRunning then
  begin
    Domain^.State := Usb4DomainLeftToFirmware;
    Domain^.StatusText := 'the firmware kept the domain (its own connection manager runs)';
    SayDomain(Domain^, Domain^.StatusText);
    PublishDomain(Domain^);
    Exit;
  end;
  if not SetUpHostRouter(Domain^) then
  begin
    Domain^.State := Usb4DomainFailed;
    PublishDomain(Domain^);
    Exit;
  end;
  Domain^.State := Usb4DomainRunning;
  Domain^.StatusText := nil;
  Domain^.PolicySeen := Usb4TunnelPolicy;
  PublishDomain(Domain^);
  ScanDownstreamPorts(Domain^, 0);
  PublishDomain(Domain^);
  while not Domain^.Stopping do
  begin
    if WaitForChannelEvent(Domain^.Channel, EventWaitMs) then
      while not Domain^.Stopping and TakeChannelEvent(Domain^.Channel, Packet) do
        HandlePacket(Domain^, Packet);
    if Domain^.Stopping then
      Break;
    if Domain^.Host^.Resumed then
    begin
      Domain^.Host^.Resumed := False;
      StartOver(Domain^);
    end;
    ApplyApprovals(Domain^);
    PollTunnels(Domain^);
  end;
  TakeDomainDown(Domain^);
end;

procedure RunDomain(Context: Pointer);
var
  Domain: PUsb4Domain;
begin
  Domain := PUsb4Domain(Context);
  RunDomainUntilStopped(Domain);
  if Domain^.Stopping then
  begin
    Domain^.State := Usb4DomainStopped;
    Domain^.StatusText := 'its host interface''s driver stopped';
    PublishDomain(Domain^);
  end;
  { The kernel's from here: the check after the removal must not find
    the thread ending under the node. }
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Domain^.Ended);
end;

{ Slot's domain record (made once, kept: the report shows it) and its
  thread. Under DomainsLock. }
function StartDomainLocked(Slot: Integer): Boolean;
var
  Domain: PUsb4Domain;
begin
  if (Slot < 0) or (Slot >= Usb4MaximumDomains) then
    Exit(False);
  Domain := Usb4Domains[Slot];
  if Domain = nil then
  begin
    Domain := PUsb4Domain(AllocateZeroedKernelMemory(SizeOf(TUsb4Domain)));
    if Domain = nil then
      Exit(False);
    Usb4Domains[Slot] := Domain;
  end
  else if not EventIsSignaled(Domain^.Ended) then
    { Its thread still runs: started already (the start-up thread and a
      start crossed), or a stop that timed out. }
    Exit(not Domain^.Stopping)
  else
    FillMemory(Domain, SizeOf(TUsb4Domain), 0);
  Domain^.Index := Slot;
  Domain^.State := Usb4DomainStarting;
  InitializeEvent(Domain^.Ended, EventKindNotification, False);
  if Usb4DomainCount < Slot + 1 then
  begin
    SetUsb4DomainCount(Slot + 1);
    Usb4DomainCount := Slot + 1;
  end;
  PublishDomain(Domain^);
  Result := CreateSystemThread(@RunDomain, Domain, ThreadPriority, 'Usb4Domain', False, ThreadStackSize) <> nil;
  if not Result then
  begin
    Domain^.State := Usb4DomainFailed;
    Domain^.StatusText := 'no thread for the connection manager';
    Domain^.Stopping := True;
    SignalEvent(Domain^.Ended);
    PublishDomain(Domain^);
  end;
end;

function StartDomainOfSlot(Slot: Integer): Boolean;
begin
  AcquireMutex(DomainsLock);
  Result := StartDomainLocked(Slot);
  ReleaseMutex(DomainsLock);
end;

function StopDomainOfSlot(Slot: Integer): Boolean;
var
  Domain: PUsb4Domain;
begin
  if (Slot < 0) or (Slot >= Usb4MaximumDomains) then
    Exit(True);
  AcquireMutex(DomainsLock);
  Domain := Usb4Domains[Slot];
  if Domain <> nil then
    Domain^.Stopping := True;
  ReleaseMutex(DomainsLock);
  if Domain = nil then
    Exit(True);
  if Domain^.Host <> nil then
    SignalEvent(Domain^.Host^.Activity);
  Result := WaitForEventWithOptions(Domain^.Ended, EndMilliseconds, False) = WaitSignaled;
end;

function PcieTunnelsOfSlot(Slot: Integer): Integer;
begin
  if (Slot < 0) or (Slot >= Usb4MaximumDomains) or (Usb4Domains[Slot] = nil) then
    Exit(0);
  Result := PcieTunnelCount(Usb4Domains[Slot]^);
end;

{ Every node recorded at boot gets its domain; later ones start theirs
  as they are started. }
procedure StartDomains(Context: Pointer);
var
  Slot: Integer;
begin
  AcquireMutex(DomainsLock);
  { First: a node recorded from now on starts its domain itself (one
    recorded meanwhile is started twice, which the second ignores). }
  Usb4DomainStarter := @StartDomainOfSlot;
  for Slot := 0 to Usb4HostSlotCount - 1 do
    if (Slot < Usb4MaximumDomains) and (Usb4HostSlotNode(Slot) <> nil) then
      StartDomainLocked(Slot);
  ReleaseMutex(DomainsLock);
end;

procedure StartUsb4;
begin
  InitializeUsb4Report;
  InitializeUsb4Domains;
  InitializeMutex(DomainsLock);
  Usb4DomainStopper := @StopDomainOfSlot;
  Usb4PcieTunnelCount := @PcieTunnelsOfSlot;
  if Usb4IsTurnedOff then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb4');
    DebugWriteLine('off (usb4=off): host interfaces left alone');
    DebugEndMessage;
    Exit;
  end;
  if CreateSystemThread(@StartDomains, nil, ThreadPriority, 'Usb4Start', False, ThreadStackSize) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb4');
    DebugWriteLine('no thread to start the connection manager');
    DebugEndMessage;
  end;
end;

end.
