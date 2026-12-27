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
  Which tunnels a domain gets, and when.

  For a device router just set up:
  - USB3: its USB3 upstream adapter with the parent's USB3 downstream
    adapter that belongs to the same USB4 port (the n-th USB4 port has
    the n-th USB3 and PCIe downstream adapters, as Linux maps them).
    Devices on the dock's USB hub then show on the host's own xHCI.
  - PCIe: likewise with the PCIe adapters; then the PCIe link trains
    and Io.PciHotplug finds what is behind the root (or dock's
    downstream) port once its link is active, polled for 5 s.
  - DisplayPort: each DP OUT adapter with a display attached (hot plug
    detect, ADP_DP_CS_2 bit 6) gets a free DP IN of the host router;
    a DP OUT's hot plug event later adds or removes the tunnel.

  The policy (Usb4.Domains): Never sets up nothing; Ask sets up USB3
  and DisplayPort tunnels, and PCIe only for approved devices; Always
  sets up everything. The firmware's _OSC answer limits it further: a
  kind of tunnel it did not hand over is never set up.

  Bandwidth (one way, per link: Gb/s per lane x lanes, less 10%): what
  the active tunnels through a link take is subtracted; USB3 gets at
  most 90% of its adapter's rate, DisplayPort what is left (rate and
  lanes lowered to fit).
}
unit Usb4.TunnelManager;

{$mode objfpc}

interface

uses
  Usb4.Domains;

{ The tunnels for device router Router (just configured). }
procedure SetUpTunnelsFor(var Domain: TUsb4Domain; Router: Integer);
{ Tears down every tunnel to or through a router marked unplugged. }
procedure TearDownUnpluggedTunnels(var Domain: TUsb4Domain);
{ A DP adapter's hot plug event. }
procedure HandleDisplayPortPlug(var Domain: TUsb4Domain; Router: Integer; Adapter: Byte; Unplugged: Boolean);
{ After the policy or approvals changed: tunnels now allowed are set up. }
procedure ReconsiderTunnels(var Domain: TUsb4Domain);
{ DisplayPort tunnels waiting for the display, and the PCIe rescan. }
procedure PollTunnels(var Domain: TUsb4Domain);
{ Every tunnel down (unloading, before a host reset). }
procedure TearDownAllTunnels(var Domain: TUsb4Domain);
{ Every tunnel down in the order of a stop (Usb4.Teardown): deepest
  first, DisplayPort, USB3, then PCIe. }
procedure TearDownTunnelsForStop(var Domain: TUsb4Domain);

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Io.PciHotplug,
  Usb4.Teardown,
  Usb4.Routes,
  Usb4.ControlPackets,
  Usb4.Registers,
  Usb4.Access,
  Usb4.Topology,
  Usb4.Links,
  Usb4.Tunnels,
  Usb4.RouterOperations,
  Usb4.FirmwareHandover,
  Debug.Output;

const
  PcieRescanWindowMs = 5000;

function ControlGranted(var Domain: TUsb4Domain; Control: LongWord): Boolean;
begin
  case Domain.Handover.Result of
    { Machines without ACPI (device tree) have no one to ask. }
    HandoverNoAcpi, HandoverNoOsc: Result := True;
    HandoverGranted: Result := (Domain.Handover.Granted and Control) <> 0;
  else
    Result := False;
  end;
end;

function KindAllowed(var Domain: TUsb4Domain; Kind: TUsb4TunnelKind; Router: Integer): Boolean;
var
  Policy: LongWord;
begin
  Policy := Usb4TunnelPolicy;
  if Policy = Usb4TunnelPolicyNever then
    Exit(False);
  case Kind of
    TunnelUsb3: Result := ControlGranted(Domain, Usb4ControlUsb3);
    TunnelDisplayPort: Result := ControlGranted(Domain, Usb4ControlDisplayPort);
  else
    Result := ControlGranted(Domain, Usb4ControlPcie) and
      ((Policy = Usb4TunnelPolicyAlways) or Domain.Approved[Router]);
  end;
end;

procedure SayTunnel(var Domain: TUsb4Domain; constref Tunnel: TUsb4Tunnel; Text: PChar);
var
  SourceRoute: TUsb4Route;
  TargetRoute: TUsb4Route;
  Down: Integer;
  Up: Integer;
begin
  SourceRoute := Domain.Topology.Routers[Tunnel.SourceRouter].Route;
  TargetRoute := Domain.Topology.Routers[Tunnel.TargetRouter].Route;
  TunnelBandwidth(Tunnel, Down, Up);
  DebugBeginMessage;
  DebugWriteTag('usb4');
  DebugWrite(TunnelKindName(Tunnel.Kind));
  DebugWrite(' tunnel ');
  DebugWriteHex(SourceRoute, 1);
  DebugWrite('/');
  DebugWriteDecimal(Tunnel.SourceAdapter);
  DebugWrite(' -> ');
  DebugWriteHex(TargetRoute, 1);
  DebugWrite('/');
  DebugWriteDecimal(Tunnel.TargetAdapter);
  DebugWrite(': ');
  DebugWrite(Text);
  if Tunnel.Kind = TunnelDisplayPort then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Tunnel.DpRate);
    DebugWrite(' Mb/s x');
    DebugWriteDecimal(Tunnel.DpLanes);
  end;
  if (Down > 0) or (Up > 0) then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Down);
    DebugWrite('/');
    DebugWriteDecimal(Up);
    DebugWrite(' Mb/s down/up');
  end;
  if (Tunnel.FailedStep <> nil) and (Tunnel.FailedStep[0] <> #0) then
  begin
    DebugWrite(' (');
    DebugWrite(Tunnel.FailedStep);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Bandwidth ---------------------------------------------------------- }

{ Mb/s left on the links between the host router and Router, each way. }
procedure AvailableBandwidth(var Domain: TUsb4Domain; Router: Integer; out Down, Up: Integer);
var
  Current: Integer;
  LinkDown: Integer;
  LinkUp: Integer;
  Index: Integer;
  TunnelDown: Integer;
  TunnelUp: Integer;
begin
  Down := High(Integer);
  Up := High(Integer);
  Current := Router;
  while (Current > 0) and (Domain.Topology.Routers[Current].Parent >= 0) do
  begin
    LinkDown := LinkBandwidthMegabits(Domain.Topology.Routers[Current]);
    LinkUp := LinkDown;
    for Index := 0 to Usb4MaximumTunnels - 1 do
      if Domain.TunnelUsed[Index] and TunnelUsesLink(Domain.Tunnels[Index], Domain.Topology, Current) then
      begin
        TunnelBandwidth(Domain.Tunnels[Index], TunnelDown, TunnelUp);
        Dec(LinkDown, TunnelDown);
        Dec(LinkUp, TunnelUp);
      end;
    if LinkDown < Down then
      Down := LinkDown;
    if LinkUp < Up then
      Up := LinkUp;
    Current := Domain.Topology.Routers[Current].Parent;
  end;
  if Down < 0 then
    Down := 0;
  if Up < 0 then
    Up := 0;
  if Down = High(Integer) then
    Down := 0;
  if Up = High(Integer) then
    Up := 0;
end;

{ --- Adapter mapping ---------------------------------------------------- }

{ The parent's downstream adapter of AdapterType for the USB4 port at
  lane adapter Lane: the n-th of its kind for the n-th USB4 port. }
function MappedDownstreamAdapter(constref Router: TUsb4Router; Lane: Byte; AdapterType: LongWord): Byte;
var
  PortIndex: Integer;
  Index: Integer;
  Seen: Integer;
begin
  Result := 0;
  PortIndex := 0;
  for Index := 1 to Lane - 1 do
    if IsLaneAdapter(Router.Adapters[Index]) and (Router.Adapters[Index].Usb4PortCapability <> 0) then
      Inc(PortIndex);
  Seen := 0;
  for Index := 1 to Router.MaxAdapter do
    if (Index < Usb4MaximumAdapters) and Router.Adapters[Index].Present and
       (Router.Adapters[Index].AdapterType = AdapterType) then
    begin
      if Seen = PortIndex then
        Exit(Index);
      Inc(Seen);
    end;
end;

function TunnelExists(var Domain: TUsb4Domain; Kind: TUsb4TunnelKind; Router: Integer; Adapter: Byte;
  AsTarget: Boolean): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if Domain.TunnelUsed[Index] and (Domain.Tunnels[Index].Kind = Kind) then
      if AsTarget and (Domain.Tunnels[Index].TargetRouter = Router) and
         (Domain.Tunnels[Index].TargetAdapter = Adapter) then
        Exit(True)
      else if not AsTarget and (Domain.Tunnels[Index].SourceRouter = Router) and
         (Domain.Tunnels[Index].SourceAdapter = Adapter) then
        Exit(True);
  Result := False;
end;

{ Plans and activates one tunnel; True when it is up (or waiting for the
  display). }
function MakeTunnel(var Domain: TUsb4Domain; Kind: TUsb4TunnelKind; SourceRouter: Integer; SourceAdapter: Byte;
  TargetRouter: Integer; TargetAdapter: Byte): Boolean;
var
  Slot: Integer;
  Tunnel: PUsb4Tunnel;
  Outcome: TUsb4Result;
  Down: Integer;
  Up: Integer;
begin
  Result := False;
  Slot := FindTunnelSlot(Domain);
  if Slot < 0 then
  begin
    SayRouter(Domain, TargetRouter, 'no room for another tunnel');
    Exit;
  end;
  Tunnel := @Domain.Tunnels[Slot];
  Outcome := PlanTunnel(Domain.Topology, Kind, SourceRouter, SourceAdapter, TargetRouter, TargetAdapter, Tunnel^);
  if Outcome <> Usb4Success then
  begin
    SayTunnel(Domain, Tunnel^, Usb4ResultName(Outcome));
    Exit;
  end;
  AvailableBandwidth(Domain, TargetRouter, Down, Up);
  Outcome := ActivateTunnel(Domain.Access, Domain.Topology, Tunnel^, Down, Up);
  if Outcome <> Usb4Success then
  begin
    SayTunnel(Domain, Tunnel^, Usb4ResultName(Outcome));
    ReleaseTunnel(Domain.Topology, Tunnel^);
    Exit;
  end;
  Domain.TunnelUsed[Slot] := True;
  if Tunnel^.State = TunnelWaitingForDisplay then
    SayTunnel(Domain, Tunnel^, 'up, waiting for the graphics driver to read the display')
  else
    SayTunnel(Domain, Tunnel^, 'up');
  if Kind = TunnelPcie then
  begin
    Domain.PcieRescanDue := True;
    Domain.PcieRescanSince := UptimeMilliseconds;
    Domain.PcieFunctionsFound := 0;
  end;
  Result := True;
end;

function DisplayAttached(var Domain: TUsb4Domain; Router: Integer; Adapter: Byte): Boolean;
var
  Value: LongWord;
  Capability: Word;
begin
  Capability := Domain.Topology.Routers[Router].Adapters[Adapter].AdapterCapability;
  Result := (Capability <> 0) and (ReadDword(Domain.Access, Domain.Topology.Routers[Router].Route, Adapter,
    Usb4SpaceAdapter, Capability + DpCs2, Value) = Usb4Success) and ((Value and DpCs2HotPlug) <> 0);
end;

{ A free DP IN of the host router, or 0. }
function FreeDpIn(var Domain: TUsb4Domain): Byte;
var
  Adapter: Byte;
begin
  Adapter := FindAdapterOfType(Domain.Topology.Routers[0], AdapterTypeDpIn, 1);
  while Adapter <> 0 do
  begin
    if not TunnelExists(Domain, TunnelDisplayPort, 0, Adapter, False) and
       QueryDpResource(Domain.Access, 0, Adapter) then
      Exit(Adapter);
    if Adapter >= Domain.Topology.Routers[0].MaxAdapter then
      Break;
    Adapter := FindAdapterOfType(Domain.Topology.Routers[0], AdapterTypeDpIn, Adapter + 1);
  end;
  Result := 0;
end;

procedure TryDisplayPort(var Domain: TUsb4Domain; Router: Integer; Adapter: Byte);
var
  DpIn: Byte;
begin
  if TunnelExists(Domain, TunnelDisplayPort, Router, Adapter, True) or
     not KindAllowed(Domain, TunnelDisplayPort, Router) then
    Exit;
  if not DisplayAttached(Domain, Router, Adapter) then
    Exit;
  DpIn := FreeDpIn(Domain);
  if DpIn = 0 then
  begin
    SayRouter(Domain, Router, 'a display is attached but no DP IN adapter of the host router is free');
    Exit;
  end;
  MakeTunnel(Domain, TunnelDisplayPort, 0, DpIn, Router, Adapter);
end;

procedure TryProtocol(var Domain: TUsb4Domain; Router: Integer; Kind: TUsb4TunnelKind; UpType, DownType: LongWord);
var
  Lower: PUsb4Router;
  Parent: Integer;
  Up: Byte;
  Down: Byte;
begin
  Lower := @Domain.Topology.Routers[Router];
  Parent := Lower^.Parent;
  if Parent < 0 then
    Exit;
  Up := FindAdapterOfType(Lower^, UpType, 1);
  if Up = 0 then
    Exit;
  if TunnelExists(Domain, Kind, Router, Up, True) then
    Exit;
  if not KindAllowed(Domain, Kind, Router) then
  begin
    if (Kind = TunnelPcie) and (Usb4TunnelPolicy = Usb4TunnelPolicyAsk) and ControlGranted(Domain, Usb4ControlPcie) then
      SayRouter(Domain, Router, 'PCIe tunnel waits for approval (usb4 approve, or the Control Panel)');
    Exit;
  end;
  { The parent's lane adapter this router hangs from names the USB4
    port. }
  Down := MappedDownstreamAdapter(Domain.Topology.Routers[Parent], Lower^.Adapters[Lower^.UpstreamAdapter].RemoteAdapter,
    DownType);
  if Down = 0 then
  begin
    SayRouter(Domain, Router, 'the router above has no matching downstream adapter for the tunnel');
    Exit;
  end;
  MakeTunnel(Domain, Kind, Parent, Down, Router, Up);
end;

procedure SetUpTunnelsFor(var Domain: TUsb4Domain; Router: Integer);
var
  Adapter: Byte;
begin
  if Usb4TunnelPolicy = Usb4TunnelPolicyNever then
  begin
    SayRouter(Domain, Router, 'tunnel policy is never: listed only');
    PublishDomain(Domain);
    Exit;
  end;
  TryProtocol(Domain, Router, TunnelUsb3, AdapterTypeUsb3Up, AdapterTypeUsb3Down);
  TryProtocol(Domain, Router, TunnelPcie, AdapterTypePcieUp, AdapterTypePcieDown);
  Adapter := FindAdapterOfType(Domain.Topology.Routers[Router], AdapterTypeDpOut, 1);
  while Adapter <> 0 do
  begin
    TryDisplayPort(Domain, Router, Adapter);
    if Adapter >= Domain.Topology.Routers[Router].MaxAdapter then
      Break;
    Adapter := FindAdapterOfType(Domain.Topology.Routers[Router], AdapterTypeDpOut, Adapter + 1);
  end;
  PublishDomain(Domain);
end;

procedure EndTunnel(var Domain: TUsb4Domain; Index: Integer; Text: PChar);
var
  WasPcie: Boolean;
begin
  WasPcie := Domain.Tunnels[Index].Kind = TunnelPcie;
  DeactivateTunnel(Domain.Access, Domain.Topology, Domain.Tunnels[Index]);
  SayTunnel(Domain, Domain.Tunnels[Index], Text);
  ReleaseTunnel(Domain.Topology, Domain.Tunnels[Index]);
  Domain.TunnelUsed[Index] := False;
  if WasPcie then
    { The link below the port is down now: what was found there goes. }
    RescanPciHotplugPorts;
end;

function PathTouchesUnplugged(var Domain: TUsb4Domain; constref Tunnel: TUsb4Tunnel): Boolean;
var
  Path: Integer;
  Hop: Integer;
begin
  for Path := 0 to Tunnel.PathCount - 1 do
    for Hop := 0 to Tunnel.Paths[Path].HopCount - 1 do
      if Domain.Topology.Routers[Tunnel.Paths[Path].Hops[Hop].Router].State = RouterUnplugged then
        Exit(True);
  Result := (Domain.Topology.Routers[Tunnel.SourceRouter].State = RouterUnplugged) or
    (Domain.Topology.Routers[Tunnel.TargetRouter].State = RouterUnplugged);
end;

procedure TearDownUnpluggedTunnels(var Domain: TUsb4Domain);
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if Domain.TunnelUsed[Index] and PathTouchesUnplugged(Domain, Domain.Tunnels[Index]) then
      EndTunnel(Domain, Index, 'down (device unplugged)');
end;

procedure TearDownAllTunnels(var Domain: TUsb4Domain);
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if Domain.TunnelUsed[Index] then
      EndTunnel(Domain, Index, 'down');
end;

procedure TearDownTunnelsForStop(var Domain: TUsb4Domain);
var
  Order: array[0..Usb4MaximumTunnels - 1] of Integer;
  Count: Integer;
  Index: Integer;
begin
  Count := OrderTunnelTeardown(Domain.Topology, Domain.Tunnels, Domain.TunnelUsed, Order);
  for Index := 0 to Count - 1 do
    EndTunnel(Domain, Order[Index], 'down (the host interface''s driver stops)');
end;

procedure HandleDisplayPortPlug(var Domain: TUsb4Domain; Router: Integer; Adapter: Byte; Unplugged: Boolean);
var
  Index: Integer;
begin
  if Domain.Topology.Routers[Router].Adapters[Adapter].AdapterType <> AdapterTypeDpOut then
    Exit;
  if Unplugged then
  begin
    for Index := 0 to Usb4MaximumTunnels - 1 do
      if Domain.TunnelUsed[Index] and (Domain.Tunnels[Index].Kind = TunnelDisplayPort) and
         (Domain.Tunnels[Index].TargetRouter = Router) and (Domain.Tunnels[Index].TargetAdapter = Adapter) then
        EndTunnel(Domain, Index, 'down (display unplugged)');
  end
  else
    TryDisplayPort(Domain, Router, Adapter);
  PublishDomain(Domain);
end;

procedure ReconsiderTunnels(var Domain: TUsb4Domain);
var
  Router: Integer;
begin
  for Router := 1 to Usb4MaximumRouters - 1 do
    if Domain.Topology.Routers[Router].State = RouterConfigured then
      SetUpTunnelsFor(Domain, Router);
end;

procedure PollTunnels(var Domain: TUsb4Domain);
var
  Index: Integer;
  Changed: Boolean;
begin
  Changed := False;
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if Domain.TunnelUsed[Index] and (Domain.Tunnels[Index].State = TunnelWaitingForDisplay) and
       PollTunnel(Domain.Access, Domain.Topology, Domain.Tunnels[Index]) then
    begin
      if (Domain.Tunnels[Index].FailedStep <> nil) and (Domain.Tunnels[Index].FailedStep[0] <> #0) then
        SayTunnel(Domain, Domain.Tunnels[Index], 'up, but the display was never read')
      else
        SayTunnel(Domain, Domain.Tunnels[Index], 'the display is read (DPRX done)');
      Changed := True;
    end;
  if Domain.PcieRescanDue then
  begin
    if PciHotplugLinkWaiting then
    begin
      Inc(Domain.PcieFunctionsFound, RescanPciHotplugPorts);
      Changed := True;
    end;
    if UptimeMilliseconds - Domain.PcieRescanSince > PcieRescanWindowMs then
    begin
      Domain.PcieRescanDue := False;
      { One last look (a link that came up as the window closed). }
      Inc(Domain.PcieFunctionsFound, RescanPciHotplugPorts);
      if Domain.PcieFunctionsFound = 0 then
        SayDomain(Domain, 'PCIe tunnel up; no new PCI functions appeared below a hot plug port');
    end;
  end;
  if Changed then
    PublishDomain(Domain);
end;

end.
