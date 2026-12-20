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
  Paths (USB4 specification 4.4 and 8.2.3): the way the packets of one
  direction of a tunnel take through the routers.

  A path enters each router at an input adapter with an input HopID
  and leaves at an output adapter; the router's path configuration
  space entry for (input adapter, input HopID) names the output adapter
  and the HopID the packets carry on (the input HopID at the next
  router). A path from the PCIe downstream adapter of the host router
  to the PCIe upstream adapter of a router two levels down thus has
  three hops: host (PCIe down -> lane), the router in the middle (lane
  -> lane) and the last router (lane -> PCIe up). The protocol adapters
  use fixed HopIDs (PCIe and USB3 8 both ways, DP video 9, AUX 8); the
  HopIDs on the links are the lowest free on both ends.

  Each hop also says how the link's buffers are used (Linux's choices,
  read for behaviour): flow control on everything but DP video, priority
  and weight by protocol (PCIe 3/1, USB3 3/2, DP video 1/1, AUX 2/1),
  and the buffers (credits) the path may use on lane adapters: from the
  router's buffer allocation parameters when it gives them, otherwise
  32 on a bonded link and 16 on a single lane (PCIe, USB3), 1 for AUX;
  DP video uses non flow controlled buffers given to the lane adapter
  (ADP_CS_4 bits 9:0). On USB4 routers the credits and ingress bits of
  protocol adapters are the router's own and are left as read.

  Activating writes the entries from the source on; a hop left enabled
  is disabled first. Deactivating clears the valid bit and waits for
  the router to finish the packets in flight (the pending bit).

  Plain Pascal over Usb4.Access, host tested (make usb4-test).
}
unit Usb4.Paths;

{$mode objfpc}

interface

uses
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology;

const
  Usb4MaximumPathHops = Usb4MaximumDepth * 2 + 2;
  PathPendingTimeoutMs = 500;

type
  TUsb4PathKind = (PathPcie, PathUsb3, PathDpVideo, PathDpAux);

  TUsb4PathHop = record
    Router: Integer;
    InAdapter: Byte;
    InHop: Word;
    OutAdapter: Byte;
    NextHop: Word;
    InitialCredits: Byte;
    NfcCredits: Word;
    IngressFlowControl: Boolean;
    EgressFlowControl: Boolean;
    { What was given out for this hop (so failures give back the right
      ones). }
    InHopTaken: Boolean;
    OutHopTaken: Boolean;
    NfcGiven: Boolean;
  end;

  TUsb4Path = record
    Kind: TUsb4PathKind;
    HopCount: Integer;
    Hops: array[0..Usb4MaximumPathHops - 1] of TUsb4PathHop;
    Priority: Byte;
    Weight: Byte;
    Activated: Boolean;
  end;
  PUsb4Path = ^TUsb4Path;

{ Works out the hops from (SourceRouter, SourceAdapter, SourceHop) to
  (TargetRouter, TargetAdapter, TargetHop) and takes their HopIDs.
  Usb4NoResources when a HopID is taken, Usb4NotConnected when the way
  is broken; nothing stays taken on failure. }
function PlanPath(var Topology: TUsb4Topology; Kind: TUsb4PathKind; SourceRouter: Integer; SourceAdapter: Byte;
  SourceHop: Word; TargetRouter: Integer; TargetAdapter: Byte; TargetHop: Word; out Path: TUsb4Path): TUsb4Result;
{ Gives back the HopIDs of a planned path. }
procedure ReleasePath(var Topology: TUsb4Topology; var Path: TUsb4Path);
{ The credits each hop uses (part of planning; separate so tests see
  the choice). }
function ChoosePathCredits(constref Topology: TUsb4Topology; var Path: TUsb4Path): TUsb4Result;
function ActivatePath(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Path: TUsb4Path): TUsb4Result;
{ Best effort: a router gone does not stop the others' entries from
  being cleared. }
procedure DeactivatePath(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Path: TUsb4Path);
function PathKindName(Kind: TUsb4PathKind): PChar;
{ Disables path entry HopId of an adapter (waiting for the packets in
  flight), as a host router reset does for what firmware left. }
function ClearPathEntry(constref Access: TUsb4Access; constref Router: TUsb4Router; constref Adapter: TUsb4Adapter;
  HopId: Word): TUsb4Result;

implementation

uses
  Runtime.Memory,
  Usb4.ControlPackets,
  Usb4.Registers;

const
  MinimumPcieCredits = 6;
  DmaSpareCredits = 14;

function PathKindName(Kind: TUsb4PathKind): PChar;
begin
  case Kind of
    PathPcie: Result := 'PCIe';
    PathUsb3: Result := 'USB3';
    PathDpVideo: Result := 'DP video';
  else
    Result := 'DP AUX';
  end;
end;

procedure ReleasePath(var Topology: TUsb4Topology; var Path: TUsb4Path);
var
  Index: Integer;
  Hop: ^TUsb4PathHop;
begin
  for Index := 0 to Path.HopCount - 1 do
  begin
    Hop := @Path.Hops[Index];
    if (Hop^.Router < 0) or (Hop^.Router >= Usb4MaximumRouters) then
      Continue;
    if Hop^.InHopTaken then
      GiveBackHop(Topology.Routers[Hop^.Router].Adapters[Hop^.InAdapter].InputHops, Hop^.InHop);
    if Hop^.OutHopTaken then
      GiveBackHop(Topology.Routers[Hop^.Router].Adapters[Hop^.OutAdapter].OutputHops, Hop^.NextHop);
    Hop^.InHopTaken := False;
    Hop^.OutHopTaken := False;
  end;
  Path.HopCount := 0;
end;

function PlanPath(var Topology: TUsb4Topology; Kind: TUsb4PathKind; SourceRouter: Integer; SourceAdapter: Byte;
  SourceHop: Word; TargetRouter: Integer; TargetAdapter: Byte; TargetHop: Word; out Path: TUsb4Path): TUsb4Result;
var
  Current: Integer;
  InAdapter: Byte;
  InHop: Word;
  OutAdapter: Byte;
  Remote: Integer;
  RemoteAdapter: Byte;
  LinkHop: Word;
  Hop: ^TUsb4PathHop;
  Target: PUsb4Router;
  Router: PUsb4Router;
begin
  ZeroMemory(@Path, SizeOf(Path));
  Path.Kind := Kind;
  case Kind of
    PathPcie: begin Path.Priority := 3; Path.Weight := 1; end;
    PathUsb3: begin Path.Priority := 3; Path.Weight := 2; end;
    PathDpVideo: begin Path.Priority := 1; Path.Weight := 1; end;
    PathDpAux: begin Path.Priority := 2; Path.Weight := 1; end;
  end;
  if (SourceRouter < 0) or (TargetRouter < 0) or (SourceRouter >= Usb4MaximumRouters) or
     (TargetRouter >= Usb4MaximumRouters) or (SourceAdapter >= Usb4MaximumAdapters) or
     (TargetAdapter >= Usb4MaximumAdapters) then
    Exit(Usb4BadData);
  Target := @Topology.Routers[TargetRouter];
  Current := SourceRouter;
  InAdapter := SourceAdapter;
  InHop := SourceHop;
  while Path.HopCount < Usb4MaximumPathHops do
  begin
    Router := @Topology.Routers[Current];
    Hop := @Path.Hops[Path.HopCount];
    Inc(Path.HopCount);
    Hop^.Router := Current;
    Hop^.InAdapter := InAdapter;
    Hop^.InHop := InHop;
    { The first hop's input HopID is the source adapter's own; the others
      were taken with the link HopID of the hop before. }
    if Path.HopCount = 1 then
    begin
      if not TakeInputHop(Router^.Adapters[InAdapter], InHop) then
      begin
        ReleasePath(Topology, Path);
        Exit(Usb4NoResources);
      end;
    end;
    Hop^.InHopTaken := True;
    if Current = TargetRouter then
    begin
      Hop^.OutAdapter := TargetAdapter;
      Hop^.NextHop := TargetHop;
      if not TakeOutputHop(Router^.Adapters[TargetAdapter], TargetHop) then
      begin
        ReleasePath(Topology, Path);
        Exit(Usb4NoResources);
      end;
      Hop^.OutHopTaken := True;
      Result := ChoosePathCredits(Topology, Path);
      if Result <> Usb4Success then
        ReleasePath(Topology, Path);
      Exit;
    end;
    { Down toward the target if it lies below, else up. }
    if RouteIsBelow(Target^.Route, Router^.Route) then
      OutAdapter := RouteAdapterAt(Target^.Route, Router^.Depth)
    else
      OutAdapter := Router^.UpstreamAdapter;
    Hop^.OutAdapter := OutAdapter;
    if (OutAdapter = 0) or (OutAdapter >= Usb4MaximumAdapters) then
    begin
      ReleasePath(Topology, Path);
      Exit(Usb4NotConnected);
    end;
    Remote := Router^.Adapters[OutAdapter].RemoteRouter;
    RemoteAdapter := Router^.Adapters[OutAdapter].RemoteAdapter;
    if (Remote < 0) or (Remote >= Usb4MaximumRouters) or (RemoteAdapter = 0) then
    begin
      ReleasePath(Topology, Path);
      Exit(Usb4NotConnected);
    end;
    LinkHop := TakeLinkHop(Router^.Adapters[OutAdapter], Topology.Routers[Remote].Adapters[RemoteAdapter]);
    if LinkHop = 0 then
    begin
      ReleasePath(Topology, Path);
      Exit(Usb4NoResources);
    end;
    Hop^.NextHop := LinkHop;
    Hop^.OutHopTaken := True;
    Current := Remote;
    InAdapter := RemoteAdapter;
    InHop := LinkHop;
  end;
  { Deeper than a domain can be: a loop in the topology. }
  ReleasePath(Topology, Path);
  Result := Usb4BadData;
end;

{ Buffers of a lane adapter not used by the control path (Linux's
  tb_available_credits): what PCIe may take once USB3, the DMA spare and
  the DP streams that fit are set aside. }
function AvailableCredits(constref Router: TUsb4Router; constref Adapter: TUsb4Adapter): Integer;
var
  Usable: Integer;
  Usb3: Integer;
  Pcie: Integer;
  Spare: Integer;
  PerStream: Integer;
  Streams: Integer;
begin
  Usable := Integer(Adapter.TotalBuffers) - Integer(Adapter.ControlBuffers);
  Usb3 := Router.MaxUsb3Credits;
  Pcie := Router.MaxPcieCredits;
  Spare := DmaSpareCredits;
  if (Router.MaxDmaCredits <> 0) and (Router.MaxDmaCredits < Spare) then
    Spare := Router.MaxDmaCredits;
  Inc(Spare);
  PerStream := Router.MinDpAuxCredits + Router.MinDpMainCredits;
  Streams := 0;
  if PerStream > 0 then
    Streams := (Usable - (Usb3 + Pcie + Spare)) div PerStream;
  if Streams < 0 then
    Streams := 0;
  Result := Usable - Streams * PerStream - Usb3;
  if Result < 0 then
    Result := 0;
end;

function ChoosePathCredits(constref Topology: TUsb4Topology; var Path: TUsb4Path): TUsb4Result;
var
  Index: Integer;
  Hop: ^TUsb4PathHop;
  Router: PUsb4Router;
  Adapter: PUsb4Adapter;
  IsLane: Boolean;
  UsesCreditAllocation: Boolean;
  Credits: Integer;
  Last: Boolean;
begin
  Result := Usb4Success;
  for Index := 0 to Path.HopCount - 1 do
  begin
    Hop := @Path.Hops[Index];
    Router := @Topology.Routers[Hop^.Router];
    Adapter := @Router^.Adapters[Hop^.InAdapter];
    IsLane := Adapter^.AdapterType = AdapterTypeLane;
    UsesCreditAllocation := IsLane and Router^.CreditAllocation;
    Last := Index = Path.HopCount - 1;
    Hop^.NfcCredits := 0;
    case Path.Kind of
      PathPcie:
        if UsesCreditAllocation then
        begin
          Credits := AvailableCredits(Router^, Adapter^);
          if Router^.MaxPcieCredits < Credits then
            Credits := Router^.MaxPcieCredits;
          if Credits < MinimumPcieCredits then
            Exit(Usb4NoResources);
          Hop^.InitialCredits := Credits;
        end
        else if IsLane then
        begin
          if Adapter^.Bonded then
            Hop^.InitialCredits := 32
          else
            Hop^.InitialCredits := 16;
        end
        else
          Hop^.InitialCredits := 7;
      PathUsb3:
        if UsesCreditAllocation then
          Hop^.InitialCredits := Router^.MaxUsb3Credits
        else if IsLane then
        begin
          if Adapter^.Bonded then
            Hop^.InitialCredits := 32
          else
            Hop^.InitialCredits := 16;
        end
        else
          Hop^.InitialCredits := 7;
      PathDpAux:
        if UsesCreditAllocation then
          Hop^.InitialCredits := Router^.MinDpAuxCredits
        else
          Hop^.InitialCredits := 1;
      PathDpVideo:
        begin
          Hop^.InitialCredits := 0;
          if UsesCreditAllocation then
            Hop^.NfcCredits := Router^.MinDpMainCredits
          else if Adapter^.TotalBuffers > 2 then
          begin
            Hop^.NfcCredits := Adapter^.TotalBuffers - 2;
            if Hop^.NfcCredits > 12 then
              Hop^.NfcCredits := 12;
          end;
        end;
    end;
    Hop^.IngressFlowControl := Path.Kind <> PathDpVideo;
    Hop^.EgressFlowControl := (Path.Kind <> PathDpVideo) and not Last;
  end;
end;

{ Linux keeps the credits and ingress bits of protocol adapters of USB4
  routers as the router has them (vendor defined in the specification). }
function ProgramsCredits(constref Router: TUsb4Router; constref Adapter: TUsb4Adapter): Boolean;
begin
  Result := (Adapter.AdapterType = AdapterTypeLane) or (Router.Usb4Version = 0);
end;

function DisableHop(constref Access: TUsb4Access; constref Router: TUsb4Router; constref Adapter: TUsb4Adapter;
  HopId: Word): TUsb4Result;
var
  Entry: array[0..1] of LongWord;
  Fields: TUsb4PathEntry;
  Start: QWord;
begin
  Result := ReadDwords(Access, Router.Route, Adapter.Number, Usb4SpacePath, HopId * 2, 2, @Entry[0]);
  if Result <> Usb4Success then
    Exit;
  if (Entry[0] and $80000000) = 0 then
    Exit(Usb4Success);
  Entry[0] := Entry[0] and not LongWord($80000000);
  Result := WriteDwords(Access, Router.Route, Adapter.Number, Usb4SpacePath, HopId * 2, 2, @Entry[0]);
  if Result <> Usb4Success then
    Exit;
  Start := Access.Clock(Access.Context);
  repeat
    Result := ReadDwords(Access, Router.Route, Adapter.Number, Usb4SpacePath, HopId * 2, 2, @Entry[0]);
    if Result <> Usb4Success then
      Exit;
    DecodePathEntry(Entry[0], Entry[1], Fields);
    if not Fields.Pending then
    begin
      { Flow control off; the ingress bits of USB4 protocol adapters
        are the router's. }
      if ProgramsCredits(Router, Adapter) then
        Entry[1] := Entry[1] and not LongWord((1 shl 24) or (1 shl 26));
      Entry[1] := Entry[1] and not LongWord((1 shl 25) or (1 shl 27));
      Exit(WriteDwords(Access, Router.Route, Adapter.Number, Usb4SpacePath, HopId * 2, 2, @Entry[0]));
    end;
    DelayMilliseconds(Access, 1);
  until Access.Clock(Access.Context) - Start > PathPendingTimeoutMs;
  Result := Usb4TimedOut;
end;

function ChangeNfcBuffers(constref Access: TUsb4Access; var Router: TUsb4Router; var Adapter: TUsb4Adapter;
  Change: Integer): TUsb4Result;
var
  Value: LongWord;
  Buffers: Integer;
begin
  { USB4 routers take non flow controlled buffers on lane adapters only. }
  if (Change = 0) or ((Adapter.AdapterType <> AdapterTypeLane) and (Router.Usb4Version > 0)) then
    Exit(Usb4Success);
  Result := ReadDword(Access, Router.Route, Adapter.Number, Usb4SpaceAdapter, AdapterCs4, Value);
  if Result <> Usb4Success then
    Exit;
  Buffers := Integer(Value and AdapterCs4NfcBuffersMask) + Change;
  if Buffers < 0 then
    Buffers := 0;
  Value := (Value and not LongWord(AdapterCs4NfcBuffersMask)) or (LongWord(Buffers) and AdapterCs4NfcBuffersMask);
  Result := WriteDword(Access, Router.Route, Adapter.Number, Usb4SpaceAdapter, AdapterCs4, Value);
  if Result = Usb4Success then
    Adapter.NfcBuffersGiven := Word(Integer(Adapter.NfcBuffersGiven) + Change);
end;

function ClearPathEntry(constref Access: TUsb4Access; constref Router: TUsb4Router; constref Adapter: TUsb4Adapter;
  HopId: Word): TUsb4Result;
begin
  Result := DisableHop(Access, Router, Adapter, HopId);
end;

procedure TakeBackNfcBuffers(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Path: TUsb4Path);
var
  Index: Integer;
  Hop: ^TUsb4PathHop;
  Router: PUsb4Router;
begin
  for Index := 0 to Path.HopCount - 1 do
  begin
    Hop := @Path.Hops[Index];
    if not Hop^.NfcGiven then
      Continue;
    Router := @Topology.Routers[Hop^.Router];
    ChangeNfcBuffers(Access, Router^, Router^.Adapters[Hop^.InAdapter], -Integer(Hop^.NfcCredits));
    Hop^.NfcGiven := False;
  end;
end;

function ActivatePath(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Path: TUsb4Path): TUsb4Result;
var
  Index: Integer;
  Hop: ^TUsb4PathHop;
  Router: PUsb4Router;
  Adapter: PUsb4Adapter;
  Entry: array[0..1] of LongWord;
  Fields: TUsb4PathEntry;
  Wanted: TUsb4PathEntry;
begin
  if Path.Activated then
    Exit(Usb4Success);
  { Non flow controlled buffers first, from the target back. }
  for Index := Path.HopCount - 1 downto 0 do
  begin
    Hop := @Path.Hops[Index];
    if Hop^.NfcCredits = 0 then
      Continue;
    Router := @Topology.Routers[Hop^.Router];
    Result := ChangeNfcBuffers(Access, Router^, Router^.Adapters[Hop^.InAdapter], Hop^.NfcCredits);
    if Result <> Usb4Success then
    begin
      TakeBackNfcBuffers(Access, Topology, Path);
      Exit;
    end;
    Hop^.NfcGiven := True;
  end;
  for Index := 0 to Path.HopCount - 1 do
  begin
    Hop := @Path.Hops[Index];
    Router := @Topology.Routers[Hop^.Router];
    Adapter := @Router^.Adapters[Hop^.InAdapter];
    { An entry left enabled (by firmware, or a tunnel torn down while a
      router was away) is disabled first. }
    DisableHop(Access, Router^, Adapter^, Hop^.InHop);
    Result := ReadDwords(Access, Router^.Route, Hop^.InAdapter, Usb4SpacePath, Hop^.InHop * 2, 2, @Entry[0]);
    if Result <> Usb4Success then
      Break;
    DecodePathEntry(Entry[0], Entry[1], Fields);
    Wanted := Fields;
    Wanted.NextHop := Hop^.NextHop;
    Wanted.OutputAdapter := Hop^.OutAdapter;
    Wanted.Enable := True;
    Wanted.Weight := Path.Weight;
    Wanted.Priority := Path.Priority;
    Wanted.EgressFlowControl := Hop^.EgressFlowControl;
    Wanted.EgressSharedBuffer := False;
    if ProgramsCredits(Router^, Adapter^) then
    begin
      Wanted.InitialCredits := Hop^.InitialCredits;
      Wanted.IngressFlowControl := Hop^.IngressFlowControl;
      Wanted.IngressSharedBuffer := False;
    end;
    EncodePathEntry(Wanted, Entry[0], Entry[1]);
    Result := WriteDwords(Access, Router^.Route, Hop^.InAdapter, Usb4SpacePath, Hop^.InHop * 2, 2, @Entry[0]);
    if Result <> Usb4Success then
      Break;
  end;
  if Result <> Usb4Success then
  begin
    Path.Activated := True;
    DeactivatePath(Access, Topology, Path);
    Exit;
  end;
  Path.Activated := True;
end;

procedure DeactivatePath(constref Access: TUsb4Access; var Topology: TUsb4Topology; var Path: TUsb4Path);
var
  Index: Integer;
  Hop: ^TUsb4PathHop;
  Router: PUsb4Router;
begin
  if not Path.Activated then
    Exit;
  for Index := 0 to Path.HopCount - 1 do
  begin
    Hop := @Path.Hops[Index];
    Router := @Topology.Routers[Hop^.Router];
    if Router^.State = RouterUnplugged then
      Continue;
    DisableHop(Access, Router^, Router^.Adapters[Hop^.InAdapter], Hop^.InHop);
  end;
  TakeBackNfcBuffers(Access, Topology, Path);
  Path.Activated := False;
end;

end.
