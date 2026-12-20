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
  Route strings (USB4 specification 2.2.2).

  A router is named by the way down to it from the host router: one
  byte per level, the lowest byte naming the downstream adapter of the
  host router, the next the downstream adapter of the router below it,
  and so on. The host router's route is 0; a router directly on the
  host's adapter 1 is 1h, one on adapter 3 of that router 301h. Each
  byte holds an adapter number (1 to 63); a domain is at most 6 levels
  deep below the host router, so a route uses 48 bits.

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.Routes;

{$mode objfpc}

interface

const
  Usb4MaximumDepth = 6;
  Usb4MaximumAdapterNumber = 63;
  Usb4RouteBitsPerLevel = 8;

type
  TUsb4Route = QWord;

{ How many levels below the host router the route leads (0 for the host
  router itself). }
function RouteDepth(Route: TUsb4Route): Integer;
{ The route of the router on downstream adapter Adapter of the router at
  Route. 0 if that would be deeper than the domain allows or Adapter is
  not an adapter number. }
function DownstreamRoute(Route: TUsb4Route; Adapter: Integer): TUsb4Route;
{ The route of the router above (0 for a router on the host router). }
function ParentRoute(Route: TUsb4Route): TUsb4Route;
{ The adapter of the router at Depth through which Route goes on (0 if
  Route ends at that depth or above). }
function RouteAdapterAt(Route: TUsb4Route; Depth: Integer): Integer;
{ True if every level names an adapter (1-63), with no gap, within the
  maximum depth. }
function RouteIsValid(Route: TUsb4Route): Boolean;
{ True if the router at Route lies below (or is) the router at Above. }
function RouteIsBelow(Route, Above: TUsb4Route): Boolean;

implementation

function RouteDepth(Route: TUsb4Route): Integer;
begin
  Result := 0;
  while Route <> 0 do
  begin
    Inc(Result);
    Route := Route shr Usb4RouteBitsPerLevel;
  end;
end;

function DownstreamRoute(Route: TUsb4Route; Adapter: Integer): TUsb4Route;
var
  Depth: Integer;
begin
  Result := 0;
  Depth := RouteDepth(Route);
  if (Depth >= Usb4MaximumDepth) or (Adapter < 1) or (Adapter > Usb4MaximumAdapterNumber) then
    Exit;
  Result := Route or (TUsb4Route(Adapter) shl (Depth * Usb4RouteBitsPerLevel));
end;

function ParentRoute(Route: TUsb4Route): TUsb4Route;
var
  Depth: Integer;
begin
  Depth := RouteDepth(Route);
  if Depth <= 1 then
    Exit(0);
  Result := Route and ((TUsb4Route(1) shl ((Depth - 1) * Usb4RouteBitsPerLevel)) - 1);
end;

function RouteAdapterAt(Route: TUsb4Route; Depth: Integer): Integer;
begin
  if (Depth < 0) or (Depth >= Usb4MaximumDepth) then
    Exit(0);
  Result := Integer((Route shr (Depth * Usb4RouteBitsPerLevel)) and $FF);
end;

function RouteIsValid(Route: TUsb4Route): Boolean;
var
  Depth: Integer;
  Level: Integer;
  Adapter: Integer;
begin
  Depth := RouteDepth(Route);
  if Depth > Usb4MaximumDepth then
    Exit(False);
  for Level := 0 to Depth - 1 do
  begin
    Adapter := RouteAdapterAt(Route, Level);
    if (Adapter < 1) or (Adapter > Usb4MaximumAdapterNumber) then
      Exit(False);
  end;
  Result := True;
end;

function RouteIsBelow(Route, Above: TUsb4Route): Boolean;
var
  AboveDepth: Integer;
begin
  AboveDepth := RouteDepth(Above);
  if RouteDepth(Route) < AboveDepth then
    Exit(False);
  if AboveDepth = 0 then
    Exit(True);
  Result := (Route and ((TUsb4Route(1) shl (AboveDepth * Usb4RouteBitsPerLevel)) - 1)) = Above;
end;

end.
