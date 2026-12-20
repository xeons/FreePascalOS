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
  What the connection manager knows of a USB4 domain: its routers, each
  router's adapters and what they connect to, and the HopIDs given out
  on every adapter for the paths of the tunnels.

  The host router is router 0 (route 0). A device router is recorded
  when it is enumerated below a lane adapter; its upstream lane adapter
  and the downstream one above it point at each other (RemoteRouter,
  RemoteAdapter). USB4 ports have two lane adapters, lane 0 (the one
  with the USB4 port capability) and lane 1 right after it; paths use
  lane 0, which carries both lanes once they are bonded.

  HopIDs: each adapter has input HopIDs (the path entries in its path
  configuration space, up to MaxInputHop) and output HopIDs (up to
  MaxOutputHop); 0-7 are reserved for the control and host interface
  paths, so tunnels take 8 and above. A path's output HopID on one
  router's lane adapter is the input HopID on the adapter at the other
  end of the link, so both are taken together.

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.Topology;

{$mode objfpc}

interface

uses
  Usb4.Routes;

const
  Usb4MaximumRouters = 16;
  Usb4MaximumAdapters = 64;
  Usb4MaximumHopsTaken = 12;
  Usb4NameCapacity = 48;
  Usb4NoRouter = -1;

type
  TUsb4HopList = record
    Count: Integer;
    HopIds: array[0..Usb4MaximumHopsTaken - 1] of Word;
  end;

  TUsb4Adapter = record
    Number: Byte;
    { Answered its configuration space (else not implemented). }
    Present: Boolean;
    AdapterType: LongWord;
    { DWORD offsets of the capabilities, 0 where absent. }
    LaneCapability: Word;
    Usb4PortCapability: Word;
    AdapterCapability: Word;
    MaxInputHop: Word;
    MaxOutputHop: Word;
    TotalBuffers: Word;
    ControlBuffers: Word;
    { Lane adapters: 0 or 1, and the other lane of the same port. }
    LaneNumber: Byte;
    OtherLane: Byte;
    Bonded: Boolean;
    { What the link leads to. }
    RemoteRouter: Integer;
    RemoteAdapter: Byte;
    InputHops: TUsb4HopList;
    OutputHops: TUsb4HopList;
    { Non flow controlled buffers given to DP video paths (lane adapters). }
    NfcBuffersGiven: Word;
  end;
  PUsb4Adapter = ^TUsb4Adapter;

  TUsb4RouterState = (RouterUnused, RouterEnumerated, RouterConfigured, RouterUnplugged);

  TUsb4Router = record
    State: TUsb4RouterState;
    Route: TUsb4Route;
    Depth: Integer;
    Parent: Integer;
    VendorId: Word;
    DeviceId: Word;
    Revision: Byte;
    { USB4 version (1, 2) or 0 for a Thunderbolt 3 router. }
    Usb4Version: Byte;
    UpstreamAdapter: Byte;
    MaxAdapter: Byte;
    Uid: QWord;
    { From the DROM. }
    VendorName: array[0..Usb4NameCapacity - 1] of Char;
    DeviceName: array[0..Usb4NameCapacity - 1] of Char;
    DromVendorId: Word;
    DromProductId: Word;
    { The link to the parent router (device routers). }
    LinkGeneration: Byte;
    LinkLanes: Byte;
    LinkGigabitsPerLane: Byte;
    { Buffer allocation parameters (router operation 33h), or legacy. }
    CreditAllocation: Boolean;
    MaxUsb3Credits: Word;
    MinDpAuxCredits: Word;
    MinDpMainCredits: Word;
    MaxPcieCredits: Word;
    MaxDmaCredits: Word;
    { Router capabilities' offsets (0 if absent). }
    TmuCapability: Word;
    LinkControllerCapability: Word;
    Adapters: array[0..Usb4MaximumAdapters - 1] of TUsb4Adapter;
  end;
  PUsb4Router = ^TUsb4Router;

  TUsb4Topology = record
    Routers: array[0..Usb4MaximumRouters - 1] of TUsb4Router;
  end;
  PUsb4Topology = ^TUsb4Topology;

procedure ClearTopology(out Topology: TUsb4Topology);
{ A free router slot, set up for Route (State RouterEnumerated), or -1. }
function AddRouter(var Topology: TUsb4Topology; Route: TUsb4Route; Parent: Integer): Integer;
{ Forgets the router (its slot becomes free) and unlinks it from its
  parent's adapter. }
procedure RemoveRouter(var Topology: TUsb4Topology; Index: Integer);
function FindRouter(constref Topology: TUsb4Topology; Route: TUsb4Route): Integer;
{ Router index of the router below adapter Adapter of router Index, or
  -1. }
function RouterBelow(constref Topology: TUsb4Topology; Index: Integer; Adapter: Byte): Integer;
{ Links downstream lane adapter Down of router Upper with upstream
  adapter Up of router Lower (lane 1 too, when both have one). }
procedure LinkRouters(var Topology: TUsb4Topology; Upper: Integer; Down: Byte; Lower: Integer; Up: Byte);
{ Pairs every lane adapter with the lane adapter after it, when that is
  a lane adapter too and neither is paired yet (USB4 ports' lane 0 and
  1, as Linux pairs them without a DROM saying otherwise). }
procedure PairLaneAdapters(var Router: TUsb4Router);
{ The first adapter of the router of type AdapterType from adapter First
  on, or 0. }
function FindAdapterOfType(constref Router: TUsb4Router; AdapterType: LongWord; First: Byte): Byte;
{ Lane 0 adapter of a router's USB4 port the router below hangs from. }
function IsLaneAdapter(constref Adapter: TUsb4Adapter): Boolean;
function IsProtocolAdapter(constref Adapter: TUsb4Adapter): Boolean;

{ HopIDs. }
function HopIsTaken(constref List: TUsb4HopList; HopId: Word): Boolean;
function TakeHop(var List: TUsb4HopList; HopId: Word): Boolean;
procedure GiveBackHop(var List: TUsb4HopList; HopId: Word);
{ Takes input HopID HopId of Adapter if free and within its range. }
function TakeInputHop(var Adapter: TUsb4Adapter; HopId: Word): Boolean;
{ Takes output HopID HopId of Adapter if free and within its range. }
function TakeOutputHop(var Adapter: TUsb4Adapter; HopId: Word): Boolean;
{ The lowest HopID from 8 that is free as an output HopID of Output and
  as an input HopID of Input (the adapter at the other end of the link),
  within both ranges; taken on both. 0 if none. }
function TakeLinkHop(var Output, Input: TUsb4Adapter): Word;

procedure SetText(var Target: array of Char; Text: PChar);

implementation

uses
  Runtime.Memory;

procedure ClearTopology(out Topology: TUsb4Topology);
begin
  ZeroMemory(@Topology, SizeOf(Topology));
end;

procedure ResetAdapters(var Router: TUsb4Router);
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumAdapters - 1 do
  begin
    ZeroMemory(@Router.Adapters[Index], SizeOf(TUsb4Adapter));
    Router.Adapters[Index].Number := Index;
    Router.Adapters[Index].RemoteRouter := Usb4NoRouter;
  end;
end;

function AddRouter(var Topology: TUsb4Topology; Route: TUsb4Route; Parent: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumRouters - 1 do
    if Topology.Routers[Index].State = RouterUnused then
    begin
      ZeroMemory(@Topology.Routers[Index], SizeOf(TUsb4Router));
      Topology.Routers[Index].State := RouterEnumerated;
      Topology.Routers[Index].Route := Route;
      Topology.Routers[Index].Depth := RouteDepth(Route);
      Topology.Routers[Index].Parent := Parent;
      ResetAdapters(Topology.Routers[Index]);
      Exit(Index);
    end;
  Result := -1;
end;

procedure UnlinkAdapter(var Topology: TUsb4Topology; Router: Integer; Adapter: Byte);
var
  Other: Byte;
begin
  if (Router < 0) or (Adapter >= Usb4MaximumAdapters) then
    Exit;
  Topology.Routers[Router].Adapters[Adapter].RemoteRouter := Usb4NoRouter;
  Topology.Routers[Router].Adapters[Adapter].RemoteAdapter := 0;
  Topology.Routers[Router].Adapters[Adapter].Bonded := False;
  Other := Topology.Routers[Router].Adapters[Adapter].OtherLane;
  if (Other <> 0) and (Other < Usb4MaximumAdapters) then
  begin
    Topology.Routers[Router].Adapters[Other].RemoteRouter := Usb4NoRouter;
    Topology.Routers[Router].Adapters[Other].RemoteAdapter := 0;
    Topology.Routers[Router].Adapters[Other].Bonded := False;
  end;
end;

procedure RemoveRouter(var Topology: TUsb4Topology; Index: Integer);
var
  Parent: Integer;
  Adapter: Integer;
begin
  if (Index < 0) or (Index >= Usb4MaximumRouters) then
    Exit;
  Parent := Topology.Routers[Index].Parent;
  if (Parent >= 0) and (Parent < Usb4MaximumRouters) then
    for Adapter := 1 to Usb4MaximumAdapters - 1 do
      if Topology.Routers[Parent].Adapters[Adapter].RemoteRouter = Index then
        UnlinkAdapter(Topology, Parent, Adapter);
  ZeroMemory(@Topology.Routers[Index], SizeOf(TUsb4Router));
  Topology.Routers[Index].State := RouterUnused;
end;

function FindRouter(constref Topology: TUsb4Topology; Route: TUsb4Route): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumRouters - 1 do
    if (Topology.Routers[Index].State <> RouterUnused) and (Topology.Routers[Index].Route = Route) then
      Exit(Index);
  Result := -1;
end;

function RouterBelow(constref Topology: TUsb4Topology; Index: Integer; Adapter: Byte): Integer;
begin
  Result := -1;
  if (Index < 0) or (Index >= Usb4MaximumRouters) or (Adapter >= Usb4MaximumAdapters) then
    Exit;
  Result := FindRouter(Topology, DownstreamRoute(Topology.Routers[Index].Route, Adapter));
  if (Result >= 0) and (Topology.Routers[Result].Route = 0) then
    Result := -1;
end;

procedure LinkRouters(var Topology: TUsb4Topology; Upper: Integer; Down: Byte; Lower: Integer; Up: Byte);
var
  DownOther: Byte;
  UpOther: Byte;
begin
  Topology.Routers[Upper].Adapters[Down].RemoteRouter := Lower;
  Topology.Routers[Upper].Adapters[Down].RemoteAdapter := Up;
  Topology.Routers[Lower].Adapters[Up].RemoteRouter := Upper;
  Topology.Routers[Lower].Adapters[Up].RemoteAdapter := Down;
  DownOther := Topology.Routers[Upper].Adapters[Down].OtherLane;
  UpOther := Topology.Routers[Lower].Adapters[Up].OtherLane;
  if (DownOther <> 0) and (UpOther <> 0) then
  begin
    Topology.Routers[Upper].Adapters[DownOther].RemoteRouter := Lower;
    Topology.Routers[Upper].Adapters[DownOther].RemoteAdapter := UpOther;
    Topology.Routers[Lower].Adapters[UpOther].RemoteRouter := Upper;
    Topology.Routers[Lower].Adapters[UpOther].RemoteAdapter := DownOther;
  end;
end;

function IsLaneAdapter(constref Adapter: TUsb4Adapter): Boolean;
begin
  Result := Adapter.Present and (Adapter.AdapterType = $000001);
end;

function IsProtocolAdapter(constref Adapter: TUsb4Adapter): Boolean;
begin
  Result := Adapter.Present and (Adapter.AdapterType <> $000001) and (Adapter.AdapterType <> 0) and
    (Adapter.AdapterType <> $000002);
end;

procedure PairLaneAdapters(var Router: TUsb4Router);
var
  Index: Integer;
begin
  Index := 1;
  while Index < Router.MaxAdapter do
  begin
    if IsLaneAdapter(Router.Adapters[Index]) and IsLaneAdapter(Router.Adapters[Index + 1]) and
       (Router.Adapters[Index].OtherLane = 0) and (Router.Adapters[Index + 1].OtherLane = 0) then
    begin
      Router.Adapters[Index].LaneNumber := 0;
      Router.Adapters[Index].OtherLane := Index + 1;
      Router.Adapters[Index + 1].LaneNumber := 1;
      Router.Adapters[Index + 1].OtherLane := Index;
      Inc(Index, 2);
    end
    else
      Inc(Index);
  end;
end;

function FindAdapterOfType(constref Router: TUsb4Router; AdapterType: LongWord; First: Byte): Byte;
var
  Index: Integer;
begin
  for Index := First to Router.MaxAdapter do
    if (Index < Usb4MaximumAdapters) and Router.Adapters[Index].Present and
       (Router.Adapters[Index].AdapterType = AdapterType) then
      Exit(Index);
  Result := 0;
end;

function HopIsTaken(constref List: TUsb4HopList; HopId: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    if List.HopIds[Index] = HopId then
      Exit(True);
  Result := False;
end;

function TakeHop(var List: TUsb4HopList; HopId: Word): Boolean;
begin
  Result := (List.Count < Usb4MaximumHopsTaken) and not HopIsTaken(List, HopId);
  if Result then
  begin
    List.HopIds[List.Count] := HopId;
    Inc(List.Count);
  end;
end;

procedure GiveBackHop(var List: TUsb4HopList; HopId: Word);
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    if List.HopIds[Index] = HopId then
    begin
      List.HopIds[Index] := List.HopIds[List.Count - 1];
      Dec(List.Count);
      Exit;
    end;
end;

function TakeInputHop(var Adapter: TUsb4Adapter; HopId: Word): Boolean;
begin
  Result := (HopId >= 1) and (HopId <= Adapter.MaxInputHop) and TakeHop(Adapter.InputHops, HopId);
end;

function TakeOutputHop(var Adapter: TUsb4Adapter; HopId: Word): Boolean;
begin
  Result := (HopId >= 1) and (HopId <= Adapter.MaxOutputHop) and TakeHop(Adapter.OutputHops, HopId);
end;

function TakeLinkHop(var Output, Input: TUsb4Adapter): Word;
var
  HopId: Word;
  Limit: Word;
begin
  Limit := Output.MaxOutputHop;
  if Input.MaxInputHop < Limit then
    Limit := Input.MaxInputHop;
  HopId := 8;
  while HopId <= Limit do
  begin
    if not HopIsTaken(Output.OutputHops, HopId) and not HopIsTaken(Input.InputHops, HopId) then
    begin
      if not TakeHop(Output.OutputHops, HopId) then
        Exit(0);
      if not TakeHop(Input.InputHops, HopId) then
      begin
        GiveBackHop(Output.OutputHops, HopId);
        Exit(0);
      end;
      Exit(HopId);
    end;
    Inc(HopId);
  end;
  Result := 0;
end;

procedure SetText(var Target: array of Char; Text: PChar);
var
  Index: Integer;
begin
  Index := 0;
  if Text <> nil then
    while (Index < High(Target)) and (Text[Index] <> #0) do
    begin
      Target[Index] := Text[Index];
      Inc(Index);
    end;
  Target[Index] := #0;
end;

end.
