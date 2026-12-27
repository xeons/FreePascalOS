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
  Mesh points (802.11s, 802.11-2020 14): an adapter started as an access
  point with WirelessAccessPointMesh beacons its Mesh ID and Mesh
  Configuration (Wireless.AccessPoint builds the beacon with
  BuildMeshElements) and peers with the mesh points of the same ID it
  hears by the Mesh Peering Management protocol (14.3, open: no
  authentication): Mesh Peering Open and Confirm (self-protected action
  frames) both ways establish a peering, Close ends it. The peers are
  the access point's stations (WirelessListStations), authorized once
  established. Wireless.Devices carries the data (Wireless.MeshFrames):
  to a peer directly, group frames to all and forwarded on through the
  mesh (time to live, the mesh sequence numbers seen). Under the
  wireless lock, on the wireless thread.

  Not done: AMPE and SAE (authenticated, encrypted peering), path
  selection (HWMP: a destination more than one hop away is unreachable
  for individually addressed frames), mesh power save, synchronization,
  gates and proxies (bridging other networks into the mesh).
}
unit Wireless.Mesh;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions,
  Wireless.Devices,
  Wireless.DeviceTransmit;

const
  ElementMeshConfiguration = 113;
  ElementMeshId = 114;
  ElementMeshPeeringManagement = 117;
  CategorySelfProtected = 15;
  SelfProtectedPeeringOpen = 1;
  SelfProtectedPeeringConfirm = 2;
  SelfProtectedPeeringClose = 3;

function DeviceIsMesh(Device: PWirelessDevice): Boolean;
{ The Mesh ID and Mesh Configuration elements of the device's beacons. }
function BuildMeshElements(Device: PWirelessDevice; Bytes: PByte): Integer;
{ A management frame from the queue while the device is a mesh point. }
procedure HandleMeshFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
{ Closes every peering (the mesh point stops). }
procedure CloseMeshPeerings(Device: PWirelessDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Network.ChangeWatchers,
  Wireless.Adapters,
  Wireless.Frames,
  Wireless.EventQueues,
  Debug.Output;

const
  { Resend an Open no sooner than this when the peering is not up. }
  OpenRetryMilliseconds = 1000;
  ReasonMeshPeeringCancelled = 52;

procedure Say(Device: PWirelessDevice; Text: PChar; const Address: TWirelessAddress);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('wireless');
  if Device^.Adapter <> nil then
    DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      DebugWriteCharacter(':');
    DebugWriteHex(Address[Index], 2);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function DeviceIsMesh(Device: PWirelessDevice): Boolean;
begin
  Result := Device^.ApActive and ((Device^.ApSettings.Flags and WirelessAccessPointMesh) <> 0);
end;

function PeerCount(Device: PWirelessDevice): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumApStations - 1 do
    if Device^.ApStations[Index].InUse and Device^.ApStations[Index].Authorized then
      Inc(Result);
end;

function PutMeshId(Device: PWirelessDevice; Bytes: PByte): Integer;
begin
  Bytes[0] := ElementMeshId;
  Bytes[1] := Device^.ApSettings.SsidLength;
  CopyMemory(Bytes + 2, @Device^.ApSettings.Ssid[0], Device^.ApSettings.SsidLength);
  Result := 2 + Bytes[1];
end;

{ Mesh Configuration (9.4.2.97): HWMP, airtime, no congestion control,
  neighbor offset synchronization, no authentication; the number of
  peerings; accepting more. }
function PutMeshConfiguration(Device: PWirelessDevice; Bytes: PByte): Integer;
var
  Peers: Integer;
begin
  Peers := PeerCount(Device);
  if Peers > 63 then
    Peers := 63;
  Bytes[0] := ElementMeshConfiguration;
  Bytes[1] := 7;
  Bytes[2] := 1;
  Bytes[3] := 1;
  Bytes[4] := 0;
  Bytes[5] := 1;
  Bytes[6] := 0;
  Bytes[7] := Peers shl 1;
  Bytes[8] := $01;
  Result := 9;
end;

function BuildMeshElements(Device: PWirelessDevice; Bytes: PByte): Integer;
begin
  Result := PutMeshId(Device, Bytes);
  Inc(Result, PutMeshConfiguration(Device, Bytes + Result));
end;

function FindElementIn(Elements: PByte; Length: Integer; Identifier: Byte): PByte;
var
  Position: Integer;
begin
  Position := 0;
  while Position + 2 <= Length do
  begin
    if (Elements[Position] = Identifier) and (Position + 2 + Elements[Position + 1] <= Length) then
      Exit(Elements + Position);
    Inc(Position, 2 + Elements[Position + 1]);
  end;
  Result := nil;
end;

{ Whether the elements name our Mesh ID. }
function SameMesh(Device: PWirelessDevice; Elements: PByte; Length: Integer): Boolean;
var
  MeshId: PByte;
begin
  MeshId := FindElementIn(Elements, Length, ElementMeshId);
  Result := (MeshId <> nil) and (MeshId[1] = Device^.ApSettings.SsidLength) and
    MemoryIsEqual(MeshId + 2, @Device^.ApSettings.Ssid[0], MeshId[1]) and
    (FindElementIn(Elements, Length, ElementMeshConfiguration) <> nil);
end;

function NextSequence(Device: PWirelessDevice): Word;
begin
  Result := Device^.ManagementSequence;
  Device^.ManagementSequence := (Device^.ManagementSequence + 1) and $0FFF;
end;

procedure PostPeerEvent(Device: PWirelessDevice; Kind: LongWord; const Peer: TWirelessAddress; Status: LongWord);
var
  Event: TWirelessEventHeader;
begin
  FillMemory(@Event, WirelessEventHeaderBytes, 0);
  Event.Kind := Kind;
  Event.AdapterIndex := Device^.Index;
  Event.Bssid := Peer;
  Event.Frequency := Device^.ApSettings.Frequency;
  Event.Status := Status;
  PostEvent(Device^.Events, Event, nil, 0);
end;

{ A Mesh Peering Open, Confirm or Close to Peer (9.6.16). }
procedure SendPeering(Device: PWirelessDevice; Index: Integer; Action: Byte; Reason: Word);
var
  Frame: array[0..255] of Byte;
  Position: Integer;
  Station: ^TApStation;
begin
  Station := @Device^.ApStations[Index];
  { Address 3 of a mesh point's management frames is its own address. }
  BuildManagementHeader(@Frame[0], FrameAction, Station^.Address, Device^.Address, Device^.Address,
    NextSequence(Device));
  Frame[24] := CategorySelfProtected;
  Frame[25] := Action;
  Position := 26;
  if Action <> SelfProtectedPeeringClose then
  begin
    { Capability: none of ESS, IBSS or privacy. }
    Frame[Position] := CapabilityShortSlotTime and $FF;
    Frame[Position + 1] := CapabilityShortSlotTime shr 8;
    Inc(Position, 2);
    if Action = SelfProtectedPeeringConfirm then
    begin
      Frame[Position] := Station^.AssociationId and $FF;
      Frame[Position + 1] := Station^.AssociationId shr 8;
      Inc(Position, 2);
    end;
    Frame[Position] := ElementSupportedRates;
    Frame[Position + 1] := 4;
    Frame[Position + 2] := $8C;
    Frame[Position + 3] := $98;
    Frame[Position + 4] := $B0;
    Frame[Position + 5] := $6C;
    Inc(Position, 6);
  end;
  Inc(Position, PutMeshId(Device, @Frame[Position]));
  if Action <> SelfProtectedPeeringClose then
    Inc(Position, PutMeshConfiguration(Device, @Frame[Position]));
  { Mesh Peering Management (9.4.2.100): protocol 0 (MPM), our link ID,
    the peer's for Confirm and Close, a reason for Close. }
  Frame[Position] := ElementMeshPeeringManagement;
  Frame[Position + 2] := 0;
  Frame[Position + 3] := 0;
  Frame[Position + 4] := Station^.MeshLocalLinkId and $FF;
  Frame[Position + 5] := Station^.MeshLocalLinkId shr 8;
  Frame[Position + 1] := 4;
  if Action <> SelfProtectedPeeringOpen then
  begin
    Frame[Position + 6] := Station^.MeshPeerLinkId and $FF;
    Frame[Position + 7] := Station^.MeshPeerLinkId shr 8;
    Frame[Position + 1] := 6;
  end;
  if Action = SelfProtectedPeeringClose then
  begin
    Frame[Position + 8] := Reason and $FF;
    Frame[Position + 9] := Reason shr 8;
    Frame[Position + 1] := 8;
  end;
  Inc(Position, 2 + Frame[Position + 1]);
  Device^.Routines.TransmitManagement(Device^.Context, @Frame[0], Position);
  if Action = SelfProtectedPeeringOpen then
  begin
    Station^.MeshOpenSent := True;
    Station^.MeshOpenSentAt := UptimeMilliseconds;
  end;
end;

function NewPeer(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
var
  Index: Integer;
begin
  Result := FindApStation(Device, Address);
  if Result >= 0 then
    Exit;
  for Index := 0 to MaximumApStations - 1 do
    if not Device^.ApStations[Index].InUse then
    begin
      FillMemory(@Device^.ApStations[Index], SizeOf(TApStation), 0);
      Device^.ApStations[Index].Address := Address;
      Device^.ApStations[Index].InUse := True;
      Device^.ApStations[Index].AssociationId := Index + 1;
      { A link ID unique enough among our peerings. }
      Device^.ApStations[Index].MeshLocalLinkId := Word(UptimeMilliseconds) xor Word(Index * 7919) or 1;
      Exit(Index);
    end;
  Result := -1;
end;

procedure EstablishIfReady(Device: PWirelessDevice; Index: Integer);
var
  Station: ^TApStation;
  Parameters: TWirelessStationParameters;
begin
  Station := @Device^.ApStations[Index];
  if Station^.Authorized or not Station^.MeshOpenReceived or not Station^.MeshConfirmReceived then
    Exit;
  Station^.Associated := True;
  Station^.Authorized := True;
  Station^.Since := UptimeMilliseconds;
  if Assigned(Device^.Extensions.AddStation) then
  begin
    FillMemory(@Parameters, SizeOf(Parameters), 0);
    Parameters.Address := Station^.Address;
    Parameters.AssociationId := Station^.AssociationId;
    Device^.Extensions.AddStation(Device^.Context, Parameters);
  end;
  if Assigned(Device^.Extensions.SetStationAuthorized) then
    Device^.Extensions.SetStationAuthorized(Device^.Context, Station^.Address, True);
  Say(Device, 'mesh peering established with ', Station^.Address);
  PostPeerEvent(Device, WirelessEventStationAssociated, Station^.Address, 0);
  NoteNetworkChange;
end;

procedure RemovePeer(Device: PWirelessDevice; Index: Integer; Reason: Word);
var
  Peer: TWirelessAddress;
  WasUp: Boolean;
begin
  Peer := Device^.ApStations[Index].Address;
  WasUp := Device^.ApStations[Index].Authorized;
  FillMemory(@Device^.ApStations[Index], SizeOf(TApStation), 0);
  if Assigned(Device^.Extensions.RemoveStation) then
    Device^.Extensions.RemoveStation(Device^.Context, Peer);
  if WasUp then
  begin
    Say(Device, 'mesh peering closed with ', Peer);
    PostPeerEvent(Device, WirelessEventStationLeft, Peer, Reason);
  end;
  NoteNetworkChange;
end;

procedure HandleMeshBeacon(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Index: Integer;
  Peer: TWirelessAddress;
begin
  Bytes := @Frame^.Bytes[0];
  if (Frame^.Length < 36) or (Frame^.Info.Frequency <> Device^.ApSettings.Frequency) then
    Exit;
  if not SameMesh(Device, Bytes + 36, Frame^.Length - 36) then
    Exit;
  Peer := FrameAddress(Bytes, 2)^;
  Index := FindApStation(Device, Peer);
  if Index < 0 then
  begin
    Index := NewPeer(Device, Peer);
    if Index < 0 then
      Exit;
    Say(Device, 'mesh point heard: ', Peer);
  end;
  Device^.ApStations[Index].SignalDbm := Frame^.Info.SignalDbm;
  if Device^.ApStations[Index].Authorized then
    Exit;
  if not Device^.ApStations[Index].MeshOpenSent or
    (UptimeMilliseconds - Device^.ApStations[Index].MeshOpenSentAt >= OpenRetryMilliseconds) then
    SendPeering(Device, Index, SelfProtectedPeeringOpen, 0);
end;

procedure HandlePeeringFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes, Elements, Management: PByte;
  ElementsLength, Index: Integer;
  Peer: TWirelessAddress;
  Action: Byte;
begin
  Bytes := @Frame^.Bytes[0];
  if (Frame^.Length < 26) or (Bytes[24] <> CategorySelfProtected) then
    Exit;
  Action := Bytes[25];
  Peer := FrameAddress(Bytes, 2)^;
  case Action of
    SelfProtectedPeeringOpen: Elements := Bytes + 28;
    SelfProtectedPeeringConfirm: Elements := Bytes + 30;
    SelfProtectedPeeringClose: Elements := Bytes + 26;
  else
    Exit;
  end;
  ElementsLength := Frame^.Length - (Elements - Bytes);
  if ElementsLength < 0 then
    Exit;
  Management := FindElementIn(Elements, ElementsLength, ElementMeshPeeringManagement);
  if (Management = nil) or (Management[1] < 4) then
    Exit;
  Index := FindApStation(Device, Peer);
  if Action = SelfProtectedPeeringClose then
  begin
    if Index >= 0 then
      RemovePeer(Device, Index, ReasonMeshPeeringCancelled);
    Exit;
  end;
  if not SameMesh(Device, Elements, ElementsLength) then
    Exit;
  if Index < 0 then
  begin
    Index := NewPeer(Device, Peer);
    if Index < 0 then
      Exit;
  end;
  if Action = SelfProtectedPeeringOpen then
  begin
    Device^.ApStations[Index].MeshPeerLinkId := Management[4] or (Word(Management[5]) shl 8);
    Device^.ApStations[Index].MeshOpenReceived := True;
    if not Device^.ApStations[Index].MeshOpenSent then
      SendPeering(Device, Index, SelfProtectedPeeringOpen, 0);
    SendPeering(Device, Index, SelfProtectedPeeringConfirm, 0);
  end
  else
  begin
    { A Confirm must name our link ID. }
    if (Management[1] < 6) or
      ((Management[6] or (Word(Management[7]) shl 8)) <> Device^.ApStations[Index].MeshLocalLinkId) then
      Exit;
    Device^.ApStations[Index].MeshConfirmReceived := True;
  end;
  Device^.ApStations[Index].SignalDbm := Frame^.Info.SignalDbm;
  EstablishIfReady(Device, Index);
end;

procedure HandleMeshFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
begin
  Bytes := @Frame^.Bytes[0];
  if (Bytes[0] and FrameTypeMask) = FrameTypeData then
  begin
    ForwardMeshGroupFrame(Device, Bytes, Frame^.Length);
    Exit;
  end;
  if (Bytes[0] and FrameTypeMask) <> FrameTypeManagement then
    Exit;
  if AddressesEqual(FrameAddress(Bytes, 2)^, Device^.Address) then
    Exit;
  case FrameKind(Bytes) of
    FrameBeacon: HandleMeshBeacon(Device, Frame);
    FrameAction:
      if AddressesEqual(FrameAddress(Bytes, 1)^, Device^.Address) then
        HandlePeeringFrame(Device, Frame);
  end;
end;

procedure CloseMeshPeerings(Device: PWirelessDevice);
var
  Index: Integer;
begin
  for Index := 0 to MaximumApStations - 1 do
    if Device^.ApStations[Index].InUse then
    begin
      if Device^.ApStations[Index].MeshOpenSent then
        SendPeering(Device, Index, SelfProtectedPeeringClose, ReasonMeshPeeringCancelled);
      RemovePeer(Device, Index, ReasonMeshPeeringCancelled);
    end;
end;

end.
