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
  The order a domain is taken down in when its host interface's driver
  stops (docs/architecture/stop-and-start.md, "USB4"; Linux's tb_stop
  and tb_switch_remove):

  1. The tunnels, those reaching the deepest routers first, and at the
     same depth DisplayPort, then USB3, then PCIe: a display and the
     USB devices behind a USB3 tunnel go as on unplug, and a PCIe
     tunnel goes last, once the PCI devices behind it (stopped first by
     the device manager, through their ports' links) are quiet. Linux
     leaves PCIe, USB3 and active DisplayPort tunnels up across a
     remove, because its start discovers them; here the host router is
     reset when the domain starts, so a tunnel left up would be cut
     then, under whatever uses it.
  2. The routers, deepest first (a router after everything below it),
     the host router never (it is the host interface's own).

  Plain Pascal over the topology (Usb4.Topology) and tunnel records
  (Usb4.Tunnels): the host tests run it against a simulated domain
  (tools/Usb4Test).
}
unit Usb4.Teardown;

{$mode objfpc}

interface

uses
  Usb4.Topology,
  Usb4.Tunnels;

{ The used tunnels (Used[i]) of Tunnels in the order they go: their
  indexes in Order; returns how many. }
function OrderTunnelTeardown(constref Topology: TUsb4Topology; constref Tunnels: array of TUsb4Tunnel;
  constref Used: array of Boolean; var Order: array of Integer): Integer;
{ The device routers (every one in use but the host's, slot 0) in the
  order they are removed: their slots in Order; returns how many. }
function OrderRouterRemoval(constref Topology: TUsb4Topology; var Order: array of Integer): Integer;

implementation

uses
  Usb4.Routes;

function KindRank(Kind: TUsb4TunnelKind): Integer;
begin
  case Kind of
    TunnelDisplayPort: Result := 0;
    TunnelUsb3: Result := 1;
  else
    Result := 2;
  end;
end;

{ The deepest router a tunnel reaches. }
function TunnelDepth(constref Topology: TUsb4Topology; constref Tunnel: TUsb4Tunnel): Integer;
var
  Source: Integer;
begin
  Result := 0;
  if (Tunnel.TargetRouter >= 0) and (Tunnel.TargetRouter < Usb4MaximumRouters) then
    Result := RouteDepth(Topology.Routers[Tunnel.TargetRouter].Route);
  if (Tunnel.SourceRouter >= 0) and (Tunnel.SourceRouter < Usb4MaximumRouters) then
  begin
    Source := RouteDepth(Topology.Routers[Tunnel.SourceRouter].Route);
    if Source > Result then
      Result := Source;
  end;
end;

{ A goes before B. }
function TunnelGoesFirst(constref Topology: TUsb4Topology; constref A, B: TUsb4Tunnel): Boolean;
var
  DepthA: Integer;
  DepthB: Integer;
begin
  DepthA := TunnelDepth(Topology, A);
  DepthB := TunnelDepth(Topology, B);
  if DepthA <> DepthB then
    Exit(DepthA > DepthB);
  Result := KindRank(A.Kind) < KindRank(B.Kind);
end;

function OrderTunnelTeardown(constref Topology: TUsb4Topology; constref Tunnels: array of TUsb4Tunnel;
  constref Used: array of Boolean; var Order: array of Integer): Integer;
var
  Index: Integer;
  Position: Integer;
  Moving: Integer;
begin
  Result := 0;
  for Index := 0 to High(Tunnels) do
  begin
    if (Index > High(Used)) or not Used[Index] or (Result > High(Order)) then
      Continue;
    { Insertion: stable, so equal tunnels keep their slots' order. }
    Position := Result;
    while (Position > 0) and TunnelGoesFirst(Topology, Tunnels[Index], Tunnels[Order[Position - 1]]) do
    begin
      Moving := Order[Position - 1];
      Order[Position] := Moving;
      Dec(Position);
    end;
    Order[Position] := Index;
    Inc(Result);
  end;
end;

function OrderRouterRemoval(constref Topology: TUsb4Topology; var Order: array of Integer): Integer;
var
  Index: Integer;
  Position: Integer;
  Depth: Integer;
begin
  Result := 0;
  for Index := 1 to Usb4MaximumRouters - 1 do
  begin
    if (Topology.Routers[Index].State = RouterUnused) or (Result > High(Order)) then
      Continue;
    Depth := RouteDepth(Topology.Routers[Index].Route);
    Position := Result;
    while (Position > 0) and (Depth > RouteDepth(Topology.Routers[Order[Position - 1]].Route)) do
    begin
      Order[Position] := Order[Position - 1];
      Dec(Position);
    end;
    Order[Position] := Index;
    Inc(Result);
  end;
end;

end.
