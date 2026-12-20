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
  Tunnels (USB4 specification chapters 10 to 12; the order of the steps
  follows what Linux's connection manager does, read for behaviour):
  a protocol adapter of an upper router joined with one of a lower
  router through the paths between them.

  PCIe: PCIe downstream adapter (upper) to PCIe upstream adapter
    (lower), a path each way with HopID 8 at both ends. Before: on USB4
    routers both adapters' LTSSM must be in Detect (ADP_PCIE_CS_0
    28:25). After the paths: path enable (bit 31) on the upstream
    adapter, then the downstream one; the PCIe link then trains and the
    root port above sees a device. Teardown in the reverse order.
  USB3: USB3 downstream to USB3 upstream adapter, likewise. On the host
    router the bandwidth for isochronous traffic is allocated first
    (ADP_USB3_CS_1 to 3 with the connection manager request handshake);
    then path enable and valid (bits 31, 30) on downstream then
    upstream adapter.
  DisplayPort: DP IN (host router) to DP OUT (device router): video
    (HopID 9) and AUX out (8) toward the DP OUT, AUX in (8) back. The
    DP IN must be free (router operation "allocate DP resource"). Both
    ends exchange capabilities (connection manager handshake on the DP
    OUT, then each end's local capabilities into the other's remote
    ones, the rate and lane count reduced until the stream fits the
    bandwidth left), then the paths, then video and AUX enable on both
    adapters. The graphics driver then trains the link; the DP IN sets
    "DPRX done" (DP_COMMON_CAP bit 31) once it has read the display's
    capabilities. Until then the tunnel waits (polled, up to 12 s).

  The state machine: Planned -> (Activate) -> Active, or
  WaitingForDisplay -> (Poll) -> Active / Failed; any -> (Deactivate)
  -> Inactive; Release gives the HopIDs back.

  Plain Pascal over Usb4.Access, host tested against a simulated router
  (make usb4-test).
}
unit Usb4.Tunnels;

{$mode objfpc}

interface

uses
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology,
  Usb4.Paths;

const
  Usb4MaximumTunnelPaths = 3;
  PcieLtssmTimeoutMs = 500;
  Usb3RequestTimeoutMs = 1500;
  DpHandshakeTimeoutMs = 3000;
  DpDprxTimeoutMs = 12000;
  { USB3 keeps at least this much (Mb/s) for isochronous transfers. }
  Usb3MinimumBandwidth = 900;

type
  TUsb4TunnelKind = (TunnelPcie, TunnelUsb3, TunnelDisplayPort);
  TUsb4TunnelState = (TunnelPlanned, TunnelWaitingForDisplay, TunnelActive, TunnelFailed, TunnelInactive);

  TUsb4Tunnel = record
    Kind: TUsb4TunnelKind;
    State: TUsb4TunnelState;
    { Source: PCIe/USB3 downstream adapter or DP IN; target: PCIe/USB3
      upstream adapter or DP OUT. }
    SourceRouter: Integer;
    SourceAdapter: Byte;
    TargetRouter: Integer;
    TargetAdapter: Byte;
    PathCount: Integer;
    Paths: array[0..Usb4MaximumTunnelPaths - 1] of TUsb4Path;
    { USB3 on the host router: Mb/s allocated each way. }
    AllocatedUp: Integer;
    AllocatedDown: Integer;
    { DisplayPort: what was agreed (Mb/s per lane, lanes) and the
      bandwidth it takes. }
    DpRate: Integer;
    DpLanes: Integer;
    DpBandwidth: Integer;
    DpResourceTaken: Boolean;
    WaitStarted: QWord;
    { Why the last step failed, for the log. }
    FailedStep: PChar;
  end;
  PUsb4Tunnel = ^TUsb4Tunnel;

function PlanTunnel(var Topology: TUsb4Topology; Kind: TUsb4TunnelKind; SourceRouter: Integer;
  SourceAdapter: Byte; TargetRouter: Integer; TargetAdapter: Byte; out Tunnel: TUsb4Tunnel): TUsb4Result;
{ Brings a planned tunnel up. MaximumDown and MaximumUp are the
  bandwidth (Mb/s) the tunnel may take on its links (0: no limit). }
function ActivateTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel;
  MaximumDown, MaximumUp: Integer): TUsb4Result;
{ For a tunnel waiting for the display: True once the state changed. }
function PollTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel): Boolean;
{ Takes the tunnel down (best effort when a router is gone). }
procedure DeactivateTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel);
procedure ReleaseTunnel(var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel);
{ True if the tunnel's paths cross the link above router Lower. }
function TunnelUsesLink(constref Tunnel: TUsb4Tunnel; constref Topology: TUsb4Topology; Lower: Integer): Boolean;
{ Mb/s the tunnel takes downstream and upstream. }
procedure TunnelBandwidth(constref Tunnel: TUsb4Tunnel; out Down, Up: Integer);
{ Lowers DisplayPort rate and lanes until the stream fits Maximum;
  False if even 1.62 Gb/s on one lane does not. }
function ReduceDpBandwidth(Maximum: Integer; var Rate, Lanes: Integer): Boolean;
function TunnelKindName(Kind: TUsb4TunnelKind): PChar;
function TunnelStateName(State: TUsb4TunnelState): PChar;

implementation

uses
  Runtime.Memory,
  Usb4.ControlPackets,
  Usb4.Registers,
  Usb4.RouterOperations;

const
  PcieHopId = 8;
  Usb3HopId = 8;
  DpVideoHopId = 9;
  DpAuxHopId = 8;

function TunnelKindName(Kind: TUsb4TunnelKind): PChar;
begin
  case Kind of
    TunnelPcie: Result := 'PCIe';
    TunnelUsb3: Result := 'USB3';
  else
    Result := 'DisplayPort';
  end;
end;

function TunnelStateName(State: TUsb4TunnelState): PChar;
begin
  case State of
    TunnelPlanned: Result := 'planned';
    TunnelWaitingForDisplay: Result := 'waiting for the display';
    TunnelActive: Result := 'active';
    TunnelFailed: Result := 'failed';
  else
    Result := 'inactive';
  end;
end;

function PlanTunnel(var Topology: TUsb4Topology; Kind: TUsb4TunnelKind; SourceRouter: Integer;
  SourceAdapter: Byte; TargetRouter: Integer; TargetAdapter: Byte; out Tunnel: TUsb4Tunnel): TUsb4Result;
var
  Index: Integer;
begin
  ZeroMemory(@Tunnel, SizeOf(Tunnel));
  Tunnel.Kind := Kind;
  Tunnel.State := TunnelPlanned;
  Tunnel.SourceRouter := SourceRouter;
  Tunnel.SourceAdapter := SourceAdapter;
  Tunnel.TargetRouter := TargetRouter;
  Tunnel.TargetAdapter := TargetAdapter;
  Tunnel.FailedStep := '';
  case Kind of
    TunnelPcie:
      begin
        Result := PlanPath(Topology, PathPcie, SourceRouter, SourceAdapter, PcieHopId, TargetRouter, TargetAdapter,
          PcieHopId, Tunnel.Paths[0]);
        if Result = Usb4Success then
        begin
          Tunnel.PathCount := 1;
          Result := PlanPath(Topology, PathPcie, TargetRouter, TargetAdapter, PcieHopId, SourceRouter,
            SourceAdapter, PcieHopId, Tunnel.Paths[1]);
        end;
        if Result = Usb4Success then
          Tunnel.PathCount := 2;
      end;
    TunnelUsb3:
      begin
        Result := PlanPath(Topology, PathUsb3, SourceRouter, SourceAdapter, Usb3HopId, TargetRouter, TargetAdapter,
          Usb3HopId, Tunnel.Paths[0]);
        if Result = Usb4Success then
        begin
          Tunnel.PathCount := 1;
          Result := PlanPath(Topology, PathUsb3, TargetRouter, TargetAdapter, Usb3HopId, SourceRouter,
            SourceAdapter, Usb3HopId, Tunnel.Paths[1]);
        end;
        if Result = Usb4Success then
          Tunnel.PathCount := 2;
      end;
  else
    begin
      Result := PlanPath(Topology, PathDpVideo, SourceRouter, SourceAdapter, DpVideoHopId, TargetRouter,
        TargetAdapter, DpVideoHopId, Tunnel.Paths[0]);
      if Result = Usb4Success then
      begin
        Tunnel.PathCount := 1;
        Result := PlanPath(Topology, PathDpAux, SourceRouter, SourceAdapter, DpAuxHopId, TargetRouter,
          TargetAdapter, DpAuxHopId, Tunnel.Paths[1]);
      end;
      if Result = Usb4Success then
      begin
        Tunnel.PathCount := 2;
        Result := PlanPath(Topology, PathDpAux, TargetRouter, TargetAdapter, DpAuxHopId, SourceRouter,
          SourceAdapter, DpAuxHopId, Tunnel.Paths[2]);
      end;
      if Result = Usb4Success then
        Tunnel.PathCount := 3;
    end;
  end;
  if Result <> Usb4Success then
  begin
    for Index := 0 to Tunnel.PathCount - 1 do
      ReleasePath(Topology, Tunnel.Paths[Index]);
    Tunnel.PathCount := 0;
    Tunnel.State := TunnelFailed;
    Tunnel.FailedStep := 'planning the paths';
  end;
end;

procedure ReleaseTunnel(var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel);
var
  Index: Integer;
begin
  for Index := 0 to Tunnel.PathCount - 1 do
    ReleasePath(Topology, Tunnel.Paths[Index]);
  Tunnel.PathCount := 0;
end;

function SourceOf(var Topology: TUsb4Topology; constref Tunnel: TUsb4Tunnel): PUsb4Router;
begin
  Result := @Topology.Routers[Tunnel.SourceRouter];
end;

function TargetOf(var Topology: TUsb4Topology; constref Tunnel: TUsb4Tunnel): PUsb4Router;
begin
  Result := @Topology.Routers[Tunnel.TargetRouter];
end;

function AdapterCap(Router: PUsb4Router; Adapter: Byte): Word;
begin
  Result := Router^.Adapters[Adapter].AdapterCapability;
end;

{ --- PCIe --- }

function WaitForLtssmDetect(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte): TUsb4Result;
begin
  if Router^.Usb4Version = 0 then
    Exit(Usb4Success);
  Result := WaitForBits(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + PcieCs0,
    LongWord(PcieCs0LtssmMask) shl PcieCs0LtssmShift, LongWord(PcieLtssmDetect) shl PcieCs0LtssmShift,
    PcieLtssmTimeoutMs, 1);
end;

function SetPcieEnable(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte; Enable: Boolean): TUsb4Result;
begin
  if Enable then
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + PcieCs0,
      0, PcieCs0PathEnable)
  else
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + PcieCs0,
      PcieCs0PathEnable, 0);
end;

{ --- USB3 --- }

function Usb3BandwidthToMegabits(Units, Scale: LongWord): Integer;
var
  Microframes: QWord;
begin
  Microframes := QWord(Units) * (QWord(512) shl Scale);
  Result := Integer((Microframes * 8000 + 500000) div 1000000);
end;

function MegabitsToUsb3Bandwidth(Megabits: Integer; Scale: LongWord): LongWord;
var
  Microframes: QWord;
  Unit_: QWord;
begin
  Microframes := QWord(Megabits) * 1000000 div 8000;
  Unit_ := QWord(512) shl Scale;
  Result := LongWord((Microframes + Unit_ - 1) div Unit_);
end;

function Usb3Request(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte; Request: Boolean): TUsb4Result;
var
  Wanted: LongWord;
begin
  if Request then
  begin
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs2,
      0, Usb3Cs2ConnectionManagerRequest);
    Wanted := Usb3Cs1HostControllerAck;
  end
  else
  begin
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs2,
      Usb3Cs2ConnectionManagerRequest, 0);
    Wanted := 0;
  end;
  if Result <> Usb4Success then
    Exit;
  Result := WaitForBits(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs1,
    Usb3Cs1HostControllerAck, Wanted, Usb3RequestTimeoutMs, 1);
end;

{ Allocates Up/Down Mb/s (no less than consumed) on the host router's
  USB3 downstream adapter; the amounts set come back in Up and Down. }
function AllocateUsb3Bandwidth(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte;
  var Up, Down: Integer): TUsb4Result;
var
  Consumed: LongWord;
  Scale: LongWord;
  Allocated: LongWord;
  ConsumedUp: Integer;
  ConsumedDown: Integer;
  Largest: Integer;
  Capability: Word;
begin
  Capability := AdapterCap(Router, Adapter);
  Result := Usb3Request(Access, Router, Adapter, True);
  if Result <> Usb4Success then
    Exit;
  Result := ReadDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Capability + Usb3Cs1, Consumed);
  if Result = Usb4Success then
    Result := ReadDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Capability + Usb3Cs3, Scale);
  if Result = Usb4Success then
  begin
    Scale := Scale and Usb3Cs3ScaleMask;
    ConsumedUp := Usb3BandwidthToMegabits(Consumed and Usb3Cs1ConsumedUpMask, Scale);
    ConsumedDown := Usb3BandwidthToMegabits((Consumed shr Usb3Cs1ConsumedDownShift) and Usb3Cs1ConsumedUpMask,
      Scale);
    if Up < ConsumedUp then
      Up := ConsumedUp;
    if Down < ConsumedDown then
      Down := ConsumedDown;
    Largest := Up;
    if Down > Largest then
      Largest := Down;
    Scale := 0;
    while (Scale < 64) and (MegabitsToUsb3Bandwidth(Largest, Scale) >= 4096) do
      Inc(Scale);
    Result := WriteDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Capability + Usb3Cs3, Scale);
  end;
  if Result = Usb4Success then
    Result := ReadDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Capability + Usb3Cs2, Allocated);
  if Result = Usb4Success then
  begin
    Allocated := Allocated and not (LongWord(Usb3Cs2AllocatedUpMask) or
      (LongWord(Usb3Cs2AllocatedUpMask) shl Usb3Cs2AllocatedDownShift));
    Allocated := Allocated or (MegabitsToUsb3Bandwidth(Up, Scale) and Usb3Cs2AllocatedUpMask) or
      ((MegabitsToUsb3Bandwidth(Down, Scale) and Usb3Cs2AllocatedUpMask) shl Usb3Cs2AllocatedDownShift);
    Result := WriteDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Capability + Usb3Cs2, Allocated);
  end;
  Usb3Request(Access, Router, Adapter, False);
end;

function Usb3MaximumRate(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte): Integer;
var
  Value: LongWord;
begin
  Result := 10000;
  if ReadDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs4,
     Value) = Usb4Success then
    if ((Value shr Usb3Cs4MaximumLinkRateShift) and Usb3Cs4MaximumLinkRateMask) = Usb3LinkRate20G then
      Result := 20000;
end;

function SetUsb3Enable(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte; Enable: Boolean): TUsb4Result;
begin
  if Enable then
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs0,
      0, Usb3Cs0PathEnable or Usb3Cs0Valid)
  else
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + Usb3Cs0,
      Usb3Cs0PathEnable or Usb3Cs0Valid, 0);
end;

{ --- DisplayPort --- }

function ReduceDpBandwidth(Maximum: Integer; var Rate, Lanes: Integer): Boolean;
const
  Choices: array[0..9, 0..1] of Integer = (
    (8100, 4), (8100, 2), (5400, 4), (5400, 2), (8100, 1),
    (2700, 4), (5400, 1), (2700, 2), (1620, 4), (1620, 1));
var
  Index: Integer;
begin
  for Index := Low(Choices) to High(Choices) do
  begin
    { Not more than both ends can do. }
    if (Choices[Index, 0] > Rate) or (Choices[Index, 1] > Lanes) then
      Continue;
    if DpTunnelBandwidth(Choices[Index, 0], Choices[Index, 1]) <= Maximum then
    begin
      Rate := Choices[Index, 0];
      Lanes := Choices[Index, 1];
      Exit(True);
    end;
  end;
  Result := False;
end;

function DpHandshake(constref Access: TUsb4Access; Output: PUsb4Router; Adapter: Byte): TUsb4Result;
var
  Offset: Word;
begin
  if Output^.Usb4Version = 0 then
    Exit(Usb4Success);
  Offset := AdapterCap(Output, Adapter) + DpStatus;
  Result := ModifyDword(Access, Output^.Route, Adapter, Usb4SpaceAdapter, Offset, 0,
    DpStatusControlUsb4Flag or DpStatusControlConnectionManagerHandshake);
  if Result <> Usb4Success then
    Exit;
  Result := WaitForBits(Access, Output^.Route, Adapter, Usb4SpaceAdapter, Offset,
    DpStatusControlConnectionManagerHandshake, 0, DpHandshakeTimeoutMs, 1);
end;

function ExchangeDpCapabilities(constref Access: TUsb4Access; var Topology: TUsb4Topology;
  var Tunnel: TUsb4Tunnel; Maximum: Integer): TUsb4Result;
var
  Input: PUsb4Router;
  Output: PUsb4Router;
  InCapability: LongWord;
  OutCapability: LongWord;
  Rate: Integer;
  Lanes: Integer;
begin
  Input := SourceOf(Topology, Tunnel);
  Output := TargetOf(Topology, Tunnel);
  Tunnel.FailedStep := 'the DisplayPort handshake';
  Result := DpHandshake(Access, Output, Tunnel.TargetAdapter);
  if Result <> Usb4Success then
    Exit;
  Tunnel.FailedStep := 'exchanging DisplayPort capabilities';
  Result := ReadDword(Access, Input^.Route, Tunnel.SourceAdapter, Usb4SpaceAdapter,
    AdapterCap(Input, Tunnel.SourceAdapter) + DpLocalCapability, InCapability);
  if Result <> Usb4Success then
    Exit;
  Result := ReadDword(Access, Output^.Route, Tunnel.TargetAdapter, Usb4SpaceAdapter,
    AdapterCap(Output, Tunnel.TargetAdapter) + DpLocalCapability, OutCapability);
  if Result <> Usb4Success then
    Exit;
  Result := WriteDword(Access, Output^.Route, Tunnel.TargetAdapter, Usb4SpaceAdapter,
    AdapterCap(Output, Tunnel.TargetAdapter) + DpRemoteCapability, InCapability);
  if Result <> Usb4Success then
    Exit;
  { What both ends can do. }
  Rate := DpRateMegabits(OutCapability);
  if DpRateMegabits(InCapability) < Rate then
    Rate := DpRateMegabits(InCapability);
  Lanes := DpLaneCount(OutCapability);
  if DpLaneCount(InCapability) < Lanes then
    Lanes := DpLaneCount(InCapability);
  if (Rate = 0) or (Lanes = 0) then
  begin
    Rate := 1620;
    Lanes := 1;
  end;
  if (Maximum > 0) and (DpTunnelBandwidth(Rate, Lanes) > Maximum) then
  begin
    Tunnel.FailedStep := 'fitting the DisplayPort stream into the link';
    if not ReduceDpBandwidth(Maximum, Rate, Lanes) then
      Exit(Usb4NoResources);
    OutCapability := SetDpLanes(SetDpRate(OutCapability, Rate), Lanes);
  end;
  Tunnel.DpRate := Rate;
  Tunnel.DpLanes := Lanes;
  Tunnel.DpBandwidth := DpTunnelBandwidth(Rate, Lanes);
  Result := WriteDword(Access, Input^.Route, Tunnel.SourceAdapter, Usb4SpaceAdapter,
    AdapterCap(Input, Tunnel.SourceAdapter) + DpRemoteCapability, OutCapability);
end;

{ Thunderbolt 3 routers take the HopIDs in the DP adapter; on USB4
  routers they are fixed (read only). }
function SetDpHops(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte; Video, AuxOut,
  AuxIn: Word): TUsb4Result;
var
  Values: array[0..1] of LongWord;
  Offset: Word;
begin
  if Router^.Usb4Version > 0 then
    Exit(Usb4Success);
  Offset := AdapterCap(Router, Adapter) + DpCs0;
  Result := ReadDwords(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Offset, 2, @Values[0]);
  if Result <> Usb4Success then
    Exit;
  Values[0] := (Values[0] and not LongWord($7FF shl 16)) or ((LongWord(Video) and $7FF) shl 16);
  Values[1] := (Values[1] and not LongWord($3FFFFF)) or (LongWord(AuxOut) and $7FF) or
    ((LongWord(AuxIn) and $7FF) shl 11);
  Result := WriteDwords(Access, Router^.Route, Adapter, Usb4SpaceAdapter, Offset, 2, @Values[0]);
end;

function SetDpEnable(constref Access: TUsb4Access; Router: PUsb4Router; Adapter: Byte; Enable: Boolean): TUsb4Result;
begin
  if Enable then
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + DpCs0, 0,
      DpCs0VideoEnable or DpCs0AuxEnable)
  else
    Result := ModifyDword(Access, Router^.Route, Adapter, Usb4SpaceAdapter, AdapterCap(Router, Adapter) + DpCs0,
      DpCs0VideoEnable or DpCs0AuxEnable, 0);
end;

{ --- The state machine --- }

function ActivatePaths(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel): TUsb4Result;
var
  Index: Integer;
begin
  Tunnel.FailedStep := 'programming the paths';
  Result := Usb4Success;
  for Index := 0 to Tunnel.PathCount - 1 do
  begin
    Result := ActivatePath(Access, Topology, Tunnel.Paths[Index]);
    if Result <> Usb4Success then
      Exit;
  end;
end;

function ActivatePcie(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel): TUsb4Result;
begin
  Tunnel.FailedStep := 'waiting for the PCIe adapters to reach Detect';
  Result := WaitForLtssmDetect(Access, SourceOf(Topology, Tunnel), Tunnel.SourceAdapter);
  if Result = Usb4Success then
    Result := WaitForLtssmDetect(Access, TargetOf(Topology, Tunnel), Tunnel.TargetAdapter);
  if Result <> Usb4Success then
    Exit;
  Result := ActivatePaths(Access, Topology, Tunnel);
  if Result <> Usb4Success then
    Exit;
  Tunnel.FailedStep := 'enabling the PCIe adapters';
  Result := SetPcieEnable(Access, TargetOf(Topology, Tunnel), Tunnel.TargetAdapter, True);
  if Result = Usb4Success then
    Result := SetPcieEnable(Access, SourceOf(Topology, Tunnel), Tunnel.SourceAdapter, True);
end;

function ActivateUsb3(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel;
  MaximumDown, MaximumUp: Integer): TUsb4Result;
var
  Source: PUsb4Router;
  Rate: Integer;
begin
  Source := SourceOf(Topology, Tunnel);
  Result := Usb4Success;
  if (Source^.Route = 0) and (Source^.Usb4Version > 0) then
  begin
    Tunnel.FailedStep := 'allocating USB3 bandwidth';
    { 90% of the slower adapter's rate, within what the links have. }
    Rate := Usb3MaximumRate(Access, Source, Tunnel.SourceAdapter);
    if Usb3MaximumRate(Access, TargetOf(Topology, Tunnel), Tunnel.TargetAdapter) < Rate then
      Rate := Usb3MaximumRate(Access, TargetOf(Topology, Tunnel), Tunnel.TargetAdapter);
    Rate := Rate * 90 div 100;
    Tunnel.AllocatedDown := Rate;
    Tunnel.AllocatedUp := Rate;
    if (MaximumDown > 0) and (Tunnel.AllocatedDown > MaximumDown) then
      Tunnel.AllocatedDown := MaximumDown;
    if (MaximumUp > 0) and (Tunnel.AllocatedUp > MaximumUp) then
      Tunnel.AllocatedUp := MaximumUp;
    if Tunnel.AllocatedDown < Usb3MinimumBandwidth then
      Tunnel.AllocatedDown := Usb3MinimumBandwidth;
    if Tunnel.AllocatedUp < Usb3MinimumBandwidth then
      Tunnel.AllocatedUp := Usb3MinimumBandwidth;
    Result := AllocateUsb3Bandwidth(Access, Source, Tunnel.SourceAdapter, Tunnel.AllocatedUp, Tunnel.AllocatedDown);
  end;
  if Result <> Usb4Success then
    Exit;
  Result := ActivatePaths(Access, Topology, Tunnel);
  if Result <> Usb4Success then
    Exit;
  Tunnel.FailedStep := 'enabling the USB3 adapters';
  Result := SetUsb3Enable(Access, Source, Tunnel.SourceAdapter, True);
  if Result = Usb4Success then
    Result := SetUsb3Enable(Access, TargetOf(Topology, Tunnel), Tunnel.TargetAdapter, True);
end;

function ActivateDp(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel;
  MaximumDown: Integer): TUsb4Result;
var
  Source: PUsb4Router;
  Target: PUsb4Router;
  Last: Integer;
begin
  Source := SourceOf(Topology, Tunnel);
  Target := TargetOf(Topology, Tunnel);
  Tunnel.FailedStep := 'taking the DP IN adapter';
  Result := AllocateDpResource(Access, Source^.Route, Tunnel.SourceAdapter);
  if Result <> Usb4Success then
    Exit;
  Tunnel.DpResourceTaken := True;
  Result := ExchangeDpCapabilities(Access, Topology, Tunnel, MaximumDown);
  if Result <> Usb4Success then
    Exit;
  Result := ActivatePaths(Access, Topology, Tunnel);
  if Result <> Usb4Success then
    Exit;
  Tunnel.FailedStep := 'enabling the DisplayPort adapters';
  Last := Tunnel.Paths[0].HopCount - 1;
  Result := SetDpHops(Access, Source, Tunnel.SourceAdapter, Tunnel.Paths[0].Hops[0].InHop,
    Tunnel.Paths[1].Hops[0].InHop, Tunnel.Paths[2].Hops[Tunnel.Paths[2].HopCount - 1].NextHop);
  if Result = Usb4Success then
    Result := SetDpHops(Access, Target, Tunnel.TargetAdapter, Tunnel.Paths[0].Hops[Last].NextHop,
      Tunnel.Paths[2].Hops[0].InHop, Tunnel.Paths[1].Hops[Tunnel.Paths[1].HopCount - 1].NextHop);
  if Result = Usb4Success then
    Result := SetDpEnable(Access, Source, Tunnel.SourceAdapter, True);
  if Result = Usb4Success then
    Result := SetDpEnable(Access, Target, Tunnel.TargetAdapter, True);
end;

function ActivateTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel;
  MaximumDown, MaximumUp: Integer): TUsb4Result;
begin
  if Tunnel.State in [TunnelActive, TunnelWaitingForDisplay] then
    Exit(Usb4Success);
  if Tunnel.PathCount = 0 then
    Exit(Usb4BadData);
  case Tunnel.Kind of
    TunnelPcie: Result := ActivatePcie(Access, Topology, Tunnel);
    TunnelUsb3: Result := ActivateUsb3(Access, Topology, Tunnel, MaximumDown, MaximumUp);
  else
    Result := ActivateDp(Access, Topology, Tunnel, MaximumDown);
  end;
  if Result <> Usb4Success then
  begin
    { Undo what was done; FailedStep says where it stopped. }
    Tunnel.State := TunnelActive;
    DeactivateTunnel(Access, Topology, Tunnel);
    Tunnel.State := TunnelFailed;
    Exit;
  end;
  Tunnel.FailedStep := '';
  if (Tunnel.Kind = TunnelDisplayPort) and (SourceOf(Topology, Tunnel)^.Usb4Version > 0) then
  begin
    Tunnel.State := TunnelWaitingForDisplay;
    Tunnel.WaitStarted := Access.Clock(Access.Context);
  end
  else
    Tunnel.State := TunnelActive;
end;

function PollTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel): Boolean;
var
  Value: LongWord;
  Source: PUsb4Router;
begin
  Result := False;
  if Tunnel.State <> TunnelWaitingForDisplay then
    Exit;
  Source := SourceOf(Topology, Tunnel);
  if (ReadDword(Access, Source^.Route, Tunnel.SourceAdapter, Usb4SpaceAdapter,
     AdapterCap(Source, Tunnel.SourceAdapter) + DpCommonCapability, Value) = Usb4Success) and
     ((Value and DpCapabilityDprxDone) <> 0) then
  begin
    Tunnel.State := TunnelActive;
    Exit(True);
  end;
  if Access.Clock(Access.Context) - Tunnel.WaitStarted > DpDprxTimeoutMs then
  begin
    { The graphics driver never trained the link: the tunnel stays up so
      a late driver may still use it, but it is reported. }
    Tunnel.FailedStep := 'waiting for the graphics driver to read the display (DPRX)';
    Tunnel.State := TunnelActive;
    Result := True;
  end;
end;

procedure DeactivateTunnel(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Tunnel: TUsb4Tunnel);
var
  Source: PUsb4Router;
  Target: PUsb4Router;
  TargetPresent: Boolean;
  Index: Integer;
  Up: Integer;
  Down: Integer;
begin
  if not (Tunnel.State in [TunnelActive, TunnelWaitingForDisplay]) then
  begin
    if Tunnel.State = TunnelPlanned then
      Tunnel.State := TunnelInactive;
    Exit;
  end;
  Source := SourceOf(Topology, Tunnel);
  Target := TargetOf(Topology, Tunnel);
  TargetPresent := Target^.State in [RouterEnumerated, RouterConfigured];
  case Tunnel.Kind of
    TunnelPcie:
      begin
        SetPcieEnable(Access, Source, Tunnel.SourceAdapter, False);
        if TargetPresent then
          SetPcieEnable(Access, Target, Tunnel.TargetAdapter, False);
      end;
    TunnelUsb3:
      begin
        SetUsb3Enable(Access, Source, Tunnel.SourceAdapter, False);
        if TargetPresent then
          SetUsb3Enable(Access, Target, Tunnel.TargetAdapter, False);
      end;
    TunnelDisplayPort:
      begin
        ModifyDword(Access, Source^.Route, Tunnel.SourceAdapter, Usb4SpaceAdapter,
          AdapterCap(Source, Tunnel.SourceAdapter) + DpCs3, 0, DpCs3HotPlugClear);
        SetDpEnable(Access, Source, Tunnel.SourceAdapter, False);
        SetDpHops(Access, Source, Tunnel.SourceAdapter, 0, 0, 0);
        if TargetPresent then
        begin
          SetDpEnable(Access, Target, Tunnel.TargetAdapter, False);
          SetDpHops(Access, Target, Tunnel.TargetAdapter, 0, 0, 0);
        end;
      end;
  end;
  for Index := 0 to Tunnel.PathCount - 1 do
    DeactivatePath(Access, Topology, Tunnel.Paths[Index]);
  if (Tunnel.Kind = TunnelUsb3) and (Tunnel.AllocatedUp + Tunnel.AllocatedDown > 0) then
  begin
    { Back to what is consumed (at least the minimum). }
    Up := Usb3MinimumBandwidth;
    Down := Usb3MinimumBandwidth;
    AllocateUsb3Bandwidth(Access, Source, Tunnel.SourceAdapter, Up, Down);
    Tunnel.AllocatedUp := 0;
    Tunnel.AllocatedDown := 0;
  end;
  if Tunnel.DpResourceTaken then
  begin
    DeallocateDpResource(Access, Source^.Route, Tunnel.SourceAdapter);
    Tunnel.DpResourceTaken := False;
  end;
  Tunnel.State := TunnelInactive;
end;

function TunnelUsesLink(constref Tunnel: TUsb4Tunnel; constref Topology: TUsb4Topology; Lower: Integer): Boolean;
var
  Index: Integer;
  Hop: Integer;
  Router: Integer;
begin
  for Index := 0 to Tunnel.PathCount - 1 do
    for Hop := 0 to Tunnel.Paths[Index].HopCount - 1 do
    begin
      Router := Tunnel.Paths[Index].Hops[Hop].Router;
      if Router = Lower then
        if Tunnel.Paths[Index].Hops[Hop].InAdapter = Topology.Routers[Lower].UpstreamAdapter then
          Exit(True)
        else if Tunnel.Paths[Index].Hops[Hop].OutAdapter = Topology.Routers[Lower].UpstreamAdapter then
          Exit(True);
    end;
  Result := False;
end;

procedure TunnelBandwidth(constref Tunnel: TUsb4Tunnel; out Down, Up: Integer);
begin
  Down := 0;
  Up := 0;
  if not (Tunnel.State in [TunnelActive, TunnelWaitingForDisplay]) then
    Exit;
  case Tunnel.Kind of
    TunnelUsb3:
      begin
        Down := Tunnel.AllocatedDown;
        Up := Tunnel.AllocatedUp;
      end;
    TunnelDisplayPort:
      Down := Tunnel.DpBandwidth;
  end;
end;

end.
