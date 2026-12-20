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
  USB4 links: the two lanes of a USB4 port, their state, speed and
  width, bonding them into one link, and resetting a port.

  - The lane adapter capability's LANE_ADP_CS_1 holds the adapter's
    state (29:26: 2 is CL0, the link up), current speed (19:16: Gen 2
    10 Gb/s, Gen 3 20 Gb/s, Gen 4 40 Gb/s a lane) and width (25:20: 1
    single, 2 dual, the bonded link).
  - Bonding (USB4 specification 4.2.1.3): when the router's USB4 port
    capability says bonding is possible (PORT_CS_18 bit 8), each end's
    lane 0 and 1 adapters get the dual target width (LANE_ADP_CS_1
    bits 5:4 = 3) and the downstream lane 0 adapter the bonding bit
    (15); the link then reports dual width within ~100 ms.
  - A link is marked configured (PORT_CS_19 bit 3) at both ends once the
    router below is set up, for the routers' power management.
  - A downstream port reset (PORT_CS_19 bit 0 set for 10 ms) drops what
    is connected; it comes back with a hot plug.

  Plain Pascal over Usb4.Access, host tested (make usb4-test).
}
unit Usb4.Links;

{$mode objfpc}

interface

uses
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology;

const
  LaneUpTries = 10;
  LaneUpPollMs = 100;
  BondingTimeoutMs = 100;
  PortResetMs = 10;

type
  TUsb4LaneStatus = record
    State: Byte;
    SpeedField: Byte;
    Width: Byte;
    SupportsDual: Boolean;
  end;

function ReadLaneStatus(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter;
  out Status: TUsb4LaneStatus): TUsb4Result;
function LaneIsUp(State: Byte): Boolean;
{ Waits (10 tries, 100 ms apart) for a lane adapter to come up: True
  with its link up, False when disconnected or disabled. }
function WaitForLaneUp(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter;
  out Status: TUsb4LaneStatus): Boolean;
{ True if the link below this router's USB4 port is a USB4 link (not
  Thunderbolt 3): PORT_CS_18 bit 9 clear. }
function LinkIsUsb4(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter): Boolean;
{ Bonds the lanes of the link between router Lower and its parent.
  Returns Usb4NotSupported when they cannot be bonded (single lane
  cables, a port without lane 1). Updates the adapters' Bonded. }
function BondLanes(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer): TUsb4Result;
{ The current speed and width of router Lower's upstream link into its
  LinkGeneration, LinkLanes and LinkGigabitsPerLane. }
function ReadLinkAttributes(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer): TUsb4Result;
{ Marks both ends of router Lower's upstream link configured (or not). }
function SetLinkConfigured(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer;
  Configured: Boolean): TUsb4Result;
{ Downstream port reset of a USB4 port (lane 0 adapter). }
function ResetUsb4Port(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter): TUsb4Result;
{ The link's bandwidth one way, Mb/s, less the 10% guard band. }
function LinkBandwidthMegabits(constref Router: TUsb4Router): Integer;

implementation

uses
  Runtime.Memory,
  Usb4.ControlPackets,
  Usb4.Registers;

function ReadLaneStatus(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter;
  out Status: TUsb4LaneStatus): TUsb4Result;
var
  Values: array[0..1] of LongWord;
begin
  ZeroMemory(@Status, SizeOf(Status));
  if Adapter.LaneCapability = 0 then
    Exit(Usb4NotSupported);
  Result := ReadDwords(Access, Route, Adapter.Number, Usb4SpaceAdapter, Adapter.LaneCapability, 2, @Values[0]);
  if Result <> Usb4Success then
    Exit;
  Status.SupportsDual := (((Values[0] shr LaneCs0SupportedWidthShift) and LaneCs0SupportedWidthMask) and
    LaneWidthDual) <> 0;
  Status.State := (Values[1] shr LaneCs1StateShift) and LaneCs1StateMask;
  Status.SpeedField := (Values[1] shr LaneCs1CurrentSpeedShift) and LaneCs1CurrentSpeedMask;
  Status.Width := (Values[1] shr LaneCs1CurrentWidthShift) and LaneCs1CurrentWidthMask;
end;

function LaneIsUp(State: Byte): Boolean;
begin
  Result := State in [LaneStateCl0, LaneStateTransmitCl0s, LaneStateReceiveCl0s, LaneStateCl1, LaneStateCl2];
end;

function WaitForLaneUp(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter;
  out Status: TUsb4LaneStatus): Boolean;
var
  Try_: Integer;
begin
  Result := False;
  for Try_ := 1 to LaneUpTries do
  begin
    if ReadLaneStatus(Access, Route, Adapter, Status) <> Usb4Success then
      Exit;
    if LaneIsUp(Status.State) then
      Exit(True);
    if (Status.State = LaneStateDisabled) or (Status.State = LaneStateDisconnected) then
      Exit;
    { Training: give it time. }
    DelayMilliseconds(Access, LaneUpPollMs);
  end;
end;

function LinkIsUsb4(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter): Boolean;
var
  Value: LongWord;
begin
  Result := False;
  if Adapter.Usb4PortCapability = 0 then
    Exit;
  if ReadDword(Access, Route, Adapter.Number, Usb4SpaceAdapter, Adapter.Usb4PortCapability + PortCs18,
     Value) <> Usb4Success then
    Exit;
  Result := (Value and PortCs18ThunderboltConnection) = 0;
end;

function SetTargetWidth(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter;
  Width: LongWord): TUsb4Result;
begin
  Result := ModifyDword(Access, Route, Adapter.Number, Usb4SpaceAdapter, Adapter.LaneCapability + LaneCs1,
    LaneCs1TargetWidthMask, Width shl LaneCs1TargetWidthShift);
end;

{ Linux's lane bonding order: each end's both lanes to dual width, then
  the bonding bit on the downstream (not upstream) lane 0. }
function BondPortLanes(constref Access: TUsb4Access; Route: TUsb4Route; var Router: TUsb4Router; Lane0: Byte;
  IsUpstream: Boolean): TUsb4Result;
var
  Status: TUsb4LaneStatus;
  Lane1: Byte;
  WasSingle: Boolean;
begin
  Lane1 := Router.Adapters[Lane0].OtherLane;
  Result := ReadLaneStatus(Access, Route, Router.Adapters[Lane0], Status);
  if Result <> Usb4Success then
    Exit;
  WasSingle := Status.Width = LaneWidthSingle;
  if WasSingle then
  begin
    Result := SetTargetWidth(Access, Route, Router.Adapters[Lane0], LaneCs1TargetWidthDual);
    if Result <> Usb4Success then
      Exit;
  end;
  Result := ReadLaneStatus(Access, Route, Router.Adapters[Lane1], Status);
  if Result <> Usb4Success then
    Exit;
  { As Linux: the bonding bit only when the link was not bonded already
    (lane 1 still single), so the adapter does not bond again. }
  WasSingle := Status.Width = LaneWidthSingle;
  if WasSingle then
  begin
    Result := SetTargetWidth(Access, Route, Router.Adapters[Lane1], LaneCs1TargetWidthDual);
    if Result <> Usb4Success then
      Exit;
  end;
  if WasSingle and not IsUpstream then
    Result := ModifyDword(Access, Route, Lane0, Usb4SpaceAdapter, Router.Adapters[Lane0].LaneCapability + LaneCs1,
      0, LaneCs1Bonding);
end;

function BondLanes(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer): TUsb4Result;
var
  Upper: Integer;
  Up: Byte;
  Down: Byte;
  Value: LongWord;
  UpStatus: TUsb4LaneStatus;
  DownStatus: TUsb4LaneStatus;
  Start: QWord;
  LowerRouter: PUsb4Router;
  UpperRouter: PUsb4Router;
begin
  LowerRouter := @Topology.Routers[Lower];
  Upper := LowerRouter^.Parent;
  if Upper < 0 then
    Exit(Usb4NotSupported);
  UpperRouter := @Topology.Routers[Upper];
  Up := LowerRouter^.UpstreamAdapter;
  Down := LowerRouter^.Adapters[Up].RemoteAdapter;
  if (Up = 0) or (Down = 0) or (LowerRouter^.Adapters[Up].OtherLane = 0) or
     (UpperRouter^.Adapters[Down].OtherLane = 0) or (LowerRouter^.Adapters[Up].Usb4PortCapability = 0) then
    Exit(Usb4NotSupported);
  { The router says whether its port may be bonded. }
  Result := ReadDword(Access, LowerRouter^.Route, Up, Usb4SpaceAdapter,
    LowerRouter^.Adapters[Up].Usb4PortCapability + PortCs18, Value);
  if Result <> Usb4Success then
    Exit;
  if (Value and PortCs18BondingEnabled) = 0 then
    Exit(Usb4NotSupported);
  if (ReadLaneStatus(Access, LowerRouter^.Route, LowerRouter^.Adapters[Up], UpStatus) <> Usb4Success) or
     (ReadLaneStatus(Access, UpperRouter^.Route, UpperRouter^.Adapters[Down], DownStatus) <> Usb4Success) then
    Exit(Usb4TimedOut);
  if not UpStatus.SupportsDual or not DownStatus.SupportsDual then
    Exit(Usb4NotSupported);
  if DownStatus.Width = LaneWidthDual then
  begin
    LowerRouter^.Adapters[Up].Bonded := True;
    UpperRouter^.Adapters[Down].Bonded := True;
    Exit(Usb4Success);
  end;
  { Lane 1 must be up too. }
  if not WaitForLaneUp(Access, UpperRouter^.Route, UpperRouter^.Adapters[UpperRouter^.Adapters[Down].OtherLane],
     DownStatus) then
    Exit(Usb4NotConnected);
  Result := BondPortLanes(Access, LowerRouter^.Route, LowerRouter^, Up, True);
  if Result <> Usb4Success then
    Exit;
  Result := BondPortLanes(Access, UpperRouter^.Route, UpperRouter^, Down, False);
  if Result <> Usb4Success then
    Exit;
  Start := Access.Clock(Access.Context);
  repeat
    Result := ReadLaneStatus(Access, UpperRouter^.Route, UpperRouter^.Adapters[Down], DownStatus);
    if (Result = Usb4Success) and (DownStatus.Width >= LaneWidthDual) then
    begin
      LowerRouter^.Adapters[Up].Bonded := True;
      UpperRouter^.Adapters[Down].Bonded := True;
      Exit(Usb4Success);
    end;
    DelayMilliseconds(Access, 1);
  until Access.Clock(Access.Context) - Start > BondingTimeoutMs;
  Result := Usb4TimedOut;
end;

function ReadLinkAttributes(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer): TUsb4Result;
var
  Router: PUsb4Router;
  Status: TUsb4LaneStatus;
begin
  Router := @Topology.Routers[Lower];
  Result := ReadLaneStatus(Access, Router^.Route, Router^.Adapters[Router^.UpstreamAdapter], Status);
  if Result <> Usb4Success then
    Exit;
  Router^.LinkGeneration := LaneGeneration(Status.SpeedField);
  Router^.LinkGigabitsPerLane := LaneSpeedGigabits(Status.SpeedField);
  if Status.Width >= LaneWidthDual then
    Router^.LinkLanes := 2
  else
    Router^.LinkLanes := 1;
end;

function SetLinkConfigured(constref Access: TUsb4Access; var Topology: TUsb4Topology; Lower: Integer;
  Configured: Boolean): TUsb4Result;
var
  Router: PUsb4Router;
  Parent: PUsb4Router;
  Up: Byte;
  Down: Byte;
  Clear: LongWord;
  SetBits: LongWord;
begin
  Router := @Topology.Routers[Lower];
  if Router^.Parent < 0 then
    Exit(Usb4Success);
  Parent := @Topology.Routers[Router^.Parent];
  Up := Router^.UpstreamAdapter;
  Down := Router^.Adapters[Up].RemoteAdapter;
  if Configured then
  begin
    Clear := 0;
    SetBits := PortCs19PortConfigured;
  end
  else
  begin
    Clear := PortCs19PortConfigured;
    SetBits := 0;
  end;
  Result := Usb4Success;
  if Router^.Adapters[Up].Usb4PortCapability <> 0 then
    Result := ModifyDword(Access, Router^.Route, Up, Usb4SpaceAdapter,
      Router^.Adapters[Up].Usb4PortCapability + PortCs19, Clear, SetBits);
  if (Result = Usb4Success) and (Down <> 0) and (Parent^.Adapters[Down].Usb4PortCapability <> 0) then
    Result := ModifyDword(Access, Parent^.Route, Down, Usb4SpaceAdapter,
      Parent^.Adapters[Down].Usb4PortCapability + PortCs19, Clear, SetBits);
end;

function ResetUsb4Port(constref Access: TUsb4Access; Route: TUsb4Route; constref Adapter: TUsb4Adapter): TUsb4Result;
begin
  if Adapter.Usb4PortCapability = 0 then
    Exit(Usb4NotSupported);
  Result := ModifyDword(Access, Route, Adapter.Number, Usb4SpaceAdapter, Adapter.Usb4PortCapability + PortCs19,
    0, PortCs19DownstreamPortReset);
  if Result <> Usb4Success then
    Exit;
  DelayMilliseconds(Access, PortResetMs);
  Result := ModifyDword(Access, Route, Adapter.Number, Usb4SpaceAdapter, Adapter.Usb4PortCapability + PortCs19,
    PortCs19DownstreamPortReset, 0);
end;

function LinkBandwidthMegabits(constref Router: TUsb4Router): Integer;
begin
  Result := Integer(Router.LinkGigabitsPerLane) * Integer(Router.LinkLanes) * 1000;
  Result := Result - Result div 10;
end;

end.
