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
  Access point mode (a hotspot), for adapters whose driver offers it
  (TWirelessDriverExtensions.StartAccessPoint): the beacon template the
  driver sends, probe responses, open system authentication (SAE's
  frames go to the wireless service, as a station's do), association and
  reassociation with association IDs, the stations' table, leaving.
  What needs secrets - the access point's side of the 4-way handshake,
  SAE - is the wireless service's: it hears of each associated station
  (WirelessEventStationAssociated), gets its EAPOL frames, installs its
  keys (WirelessSetKey with the station's address) and authorizes its
  port (WirelessAuthorizeStation). The data path (Wireless.Devices)
  carries an authorized station's data to the network stack and the
  stack's frames to the stations; the network service gives the
  interface its address and the wireless service serves DHCP. All under
  the wireless lock, on the wireless thread or a system call.

  Not done: power-save buffering (no driver here needs it), HT/VHT/HE
  operation elements (stations associate as 802.11a/g), more than one
  BSS per adapter.
}
unit Wireless.AccessPoint;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Wireless.Definitions,
  Wireless.Devices,
  Wireless.DeviceTransmit,
  Wireless.DeviceProtection;

function StartDeviceAccessPoint(Device: PWirelessDevice; const Settings: TAbiWirelessAccessPoint): LongInt;
procedure StopDeviceAccessPoint(Device: PWirelessDevice);
function AuthorizeApStation(Device: PWirelessDevice; const Address: TWirelessAddress; Authorized: Boolean): LongInt;
function DisconnectApStation(Device: PWirelessDevice; const Address: TWirelessAddress; Reason: Word): LongInt;
{ A management frame or EAPOL frame from the queue while the device is
  an access point. }
procedure HandleAccessPointFrame(Device: PWirelessDevice; Frame: PQueuedFrame);

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Network.ChangeWatchers,
  Io.NetworkAdapters,
  Wireless.Adapters,
  Wireless.Frames,
  Wireless.EventQueues,
  Wireless.Mesh,
  Debug.Output;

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

procedure PostStationEvent(Device: PWirelessDevice; Kind: LongWord; const Station: TWirelessAddress; Status: LongWord;
  Data: PByte; Length: Integer);
var
  Event: TWirelessEventHeader;
begin
  FillMemory(@Event, WirelessEventHeaderBytes, 0);
  Event.Kind := Kind;
  Event.AdapterIndex := Device^.Index;
  Event.Bssid := Station;
  Event.Frequency := Device^.ApSettings.Frequency;
  Event.Status := Status;
  PostEvent(Device^.Events, Event, Data, Length);
end;

function NextSequence(Device: PWirelessDevice): Word;
begin
  Result := Device^.ManagementSequence;
  Device^.ManagementSequence := (Device^.ManagementSequence + 1) and $0FFF;
end;

procedure Transmit(Device: PWirelessDevice; Frame: PByte; Length: Integer);
begin
  Device^.Routines.TransmitManagement(Device^.Context, Frame, Length);
end;

{ A beacon or probe response: fixed fields, SSID (empty for a hidden
  network's beacons), rates, the channel, a TIM in beacons, then the
  service's elements (RSNE...). }
function BuildBeaconLike(Device: PWirelessDevice; Subtype: Byte; const Destination: TWirelessAddress;
  ShowSsid: Boolean; Frame: PByte): Integer;
var
  Settings: ^TAbiWirelessAccessPoint;
  Capability: Word;
  Position, Index: Integer;
  Band: ^TWirelessBand;
  BandNumber: Integer;
  Rate: Byte;
begin
  Settings := @Device^.ApSettings;
  BuildManagementHeader(Frame, Subtype, Destination, Device^.Address, Device^.Address, NextSequence(Device));
  FillMemory(Frame + 24, 8, 0);
  Frame[32] := Settings^.BeaconInterval and $FF;
  Frame[33] := Settings^.BeaconInterval shr 8;
  Capability := CapabilityEss or CapabilityShortSlotTime;
  if Settings^.KeyManagement <> 0 then
    Capability := Capability or CapabilityPrivacy;
  { A mesh point: neither ESS nor IBSS, the wildcard SSID. }
  if (Settings^.Flags and WirelessAccessPointMesh) <> 0 then
  begin
    Capability := CapabilityShortSlotTime;
    ShowSsid := False;
  end;
  Frame[34] := Capability and $FF;
  Frame[35] := Capability shr 8;
  Position := 36;
  Frame[Position] := ElementSsid;
  if ShowSsid then
  begin
    Frame[Position + 1] := Settings^.SsidLength;
    CopyMemory(Frame + Position + 2, @Settings^.Ssid[0], Settings^.SsidLength);
  end
  else
    Frame[Position + 1] := 0;
  Inc(Position, 2 + Frame[Position + 1]);
  BandNumber := BandIndex(FrequencyBand(Settings^.Frequency));
  Frame[Position] := ElementSupportedRates;
  Frame[Position + 1] := 0;
  if BandNumber >= 0 then
  begin
    Band := @Device^.Capabilities.Bands[BandNumber];
    for Index := 0 to Band^.RateCount - 1 do
      if Index < 8 then
      begin
        Rate := Band^.Rates[Index];
        { The lowest rates of the band are basic. }
        if Index < 3 then
          Rate := Rate or $80;
        Frame[Position + 2 + Index] := Rate;
        Inc(Frame[Position + 1]);
      end;
  end;
  Inc(Position, 2 + Frame[Position + 1]);
  Frame[Position] := ElementDsParameters;
  Frame[Position + 1] := 1;
  Frame[Position + 2] := FrequencyToChannel(Settings^.Frequency);
  Inc(Position, 3);
  if Subtype = FrameBeacon then
  begin
    { TIM: DTIM count 0, period 1, no traffic buffered. }
    Frame[Position] := ElementTim;
    Frame[Position + 1] := 4;
    Frame[Position + 2] := 0;
    Frame[Position + 3] := 1;
    Frame[Position + 4] := 0;
    Frame[Position + 5] := 0;
    Inc(Position, 6);
  end;
  if (Settings^.Flags and WirelessAccessPointMesh) <> 0 then
    Inc(Position, BuildMeshElements(Device, Frame + Position));
  CopyMemory(Frame + Position, @Settings^.Elements[0], Settings^.ElementsLength);
  Inc(Position, Settings^.ElementsLength);
  Result := Position;
end;

function StartDeviceAccessPoint(Device: PWirelessDevice; const Settings: TAbiWirelessAccessPoint): LongInt;
var
  Parameters: TWirelessAccessPointParameters;
  Mesh: Boolean;
  Mode: LongWord;
begin
  if not Assigned(Device^.Extensions.StartAccessPoint) or not Assigned(Device^.Extensions.SetMode) then
    Exit(ErrorUnsupported);
  Mesh := (Settings.Flags and WirelessAccessPointMesh) <> 0;
  if Mesh and (((Device^.Capabilities.Flags and CapabilityMesh) = 0) or (Settings.KeyManagement <> 0)) then
    Exit(ErrorUnsupported);
  Mode := WirelessModeAccessPoint;
  if Mesh then
    Mode := WirelessModeMesh;
  if (Settings.SsidLength = 0) or (Settings.SsidLength > 32) or (Settings.ElementsLength > WirelessConnectElementsCapacity)
    or (FrequencyBand(Settings.Frequency) = 0) then
    Exit(ErrorInvalidArgument);
  if Device^.ApActive then
    StopDeviceAccessPoint(Device);
  Device^.ApSettings := Settings;
  if Device^.ApSettings.BeaconInterval = 0 then
    Device^.ApSettings.BeaconInterval := 100;
  FillMemory(@Device^.ApStations[0], SizeOf(Device^.ApStations), 0);
  Device^.MeshSequence := 0;
  Device^.MeshSeenNext := 0;
  FillMemory(@Device^.MeshSeen[0], SizeOf(Device^.MeshSeen), 0);
  if not Device^.Extensions.SetMode(Device^.Context, Mode) then
    Exit(ErrorUnsupported);
  Device^.ApBeaconLength := BuildBeaconLike(Device, FrameBeacon, BroadcastAddress,
    (Settings.Flags and WirelessAccessPointHidden) = 0, @Device^.ApBeacon[0]);
  FillMemory(@Parameters, SizeOf(Parameters), 0);
  Parameters.Frequency := Settings.Frequency;
  Parameters.Band := FrequencyBand(Settings.Frequency);
  Parameters.ChannelWidth := 20;
  Parameters.CenterFrequency := Settings.Frequency;
  Parameters.BeaconInterval := Device^.ApSettings.BeaconInterval;
  Parameters.DtimPeriod := 1;
  Parameters.Hidden := (Settings.Flags and WirelessAccessPointHidden) <> 0;
  Parameters.SsidLength := Settings.SsidLength;
  CopyMemory(@Parameters.Ssid[0], @Settings.Ssid[0], Settings.SsidLength);
  Parameters.Beacon := @Device^.ApBeacon[0];
  Parameters.BeaconLength := Device^.ApBeaconLength;
  if not Device^.Extensions.StartAccessPoint(Device^.Context, Parameters) then
  begin
    Device^.Extensions.SetMode(Device^.Context, WirelessModeStation);
    Exit(ErrorIo);
  end;
  Device^.ApActive := True;
  if Mesh then
    Say(Device, 'mesh point started at ', Device^.Address)
  else
    Say(Device, 'access point started at ', Device^.Address);
  if Device^.Adapter <> nil then
    NetworkLinkChanged(Device^.Adapter);
  NoteNetworkChange;
  Result := ErrorNone;
end;

procedure SendLeave(Device: PWirelessDevice; const Station: TWirelessAddress; Reason: Word);
var
  Frame: array[0..63] of Byte;
begin
  BuildManagementHeader(@Frame[0], FrameDeauthentication, Station, Device^.Address, Device^.Address,
    NextSequence(Device));
  Frame[24] := Reason and $FF;
  Frame[25] := Reason shr 8;
  Transmit(Device, @Frame[0], 26);
end;

procedure RemoveStation(Device: PWirelessDevice; Index: Integer; Reason: Word; Tell: Boolean);
var
  Station: TWirelessAddress;
begin
  Station := Device^.ApStations[Index].Address;
  Device^.ApStations[Index].Authorized := False;
  Device^.ApStations[Index].Associated := False;
  Device^.ApStations[Index].InUse := False;
  if Assigned(Device^.Extensions.RemoveStation) then
    Device^.Extensions.RemoveStation(Device^.Context, Station);
  if Tell then
    PostStationEvent(Device, WirelessEventStationLeft, Station, Reason, nil, 0);
  NoteNetworkChange;
end;

procedure StopDeviceAccessPoint(Device: PWirelessDevice);
var
  Index: Integer;
begin
  if not Device^.ApActive then
    Exit;
  if DeviceIsMesh(Device) then
    CloseMeshPeerings(Device)
  else
    SendLeave(Device, BroadcastAddress, ReasonLeaving);
  for Index := 0 to MaximumApStations - 1 do
    if Device^.ApStations[Index].InUse then
      RemoveStation(Device, Index, ReasonLeaving, True);
  Device^.ApActive := False;
  if Assigned(Device^.Extensions.StopAccessPoint) then
    Device^.Extensions.StopAccessPoint(Device^.Context);
  Device^.Extensions.SetMode(Device^.Context, WirelessModeStation);
  Device^.Routines.RemoveKeys(Device^.Context);
  ClearDeviceKeys(Device);
  Say(Device, 'access point stopped at ', Device^.Address);
  if Device^.Adapter <> nil then
    NetworkLinkChanged(Device^.Adapter);
  NoteNetworkChange;
end;

function AuthorizeApStation(Device: PWirelessDevice; const Address: TWirelessAddress; Authorized: Boolean): LongInt;
var
  Index: Integer;
begin
  Index := FindApStation(Device, Address);
  if not Device^.ApActive or (Index < 0) or not Device^.ApStations[Index].Associated then
    Exit(ErrorNotFound);
  Device^.ApStations[Index].Authorized := Authorized;
  if Assigned(Device^.Extensions.SetStationAuthorized) then
    Device^.Extensions.SetStationAuthorized(Device^.Context, Address, Authorized);
  if Authorized then
    Say(Device, 'station authorized: ', Address);
  NoteNetworkChange;
  Result := ErrorNone;
end;

function DisconnectApStation(Device: PWirelessDevice; const Address: TWirelessAddress; Reason: Word): LongInt;
var
  Index: Integer;
begin
  Index := FindApStation(Device, Address);
  if not Device^.ApActive or (Index < 0) then
    Exit(ErrorNotFound);
  if Reason = 0 then
    Reason := ReasonLeaving;
  SendLeave(Device, Address, Reason);
  RemoveStation(Device, Index, Reason, False);
  Result := ErrorNone;
end;

function NewStation(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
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
      Exit(Index);
    end;
  Result := -1;
end;

procedure HandleProbeRequest(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Position: Integer;
  Matches: Boolean;
  Response: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  Length: Integer;
begin
  Bytes := @Frame^.Bytes[0];
  Position := ManagementHeaderBytes;
  if (Frame^.Length < Position + 2) or (Bytes[Position] <> ElementSsid) then
    Exit;
  { The wildcard SSID (unless hidden) or ours. }
  if Bytes[Position + 1] = 0 then
    Matches := (Device^.ApSettings.Flags and WirelessAccessPointHidden) = 0
  else
    Matches := (Bytes[Position + 1] = Device^.ApSettings.SsidLength) and
      MemoryIsEqual(@Bytes[Position + 2], @Device^.ApSettings.Ssid[0], Device^.ApSettings.SsidLength);
  if not Matches then
    Exit;
  Length := BuildBeaconLike(Device, FrameProbeResponse, FrameAddress(Bytes, 2)^, True, @Response[0]);
  Transmit(Device, @Response[0], Length);
end;

procedure HandleAuthentication(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Station: TWirelessAddress;
  Algorithm: Word;
  Response: array[0..63] of Byte;
  Length, Index: Integer;
begin
  Bytes := @Frame^.Bytes[0];
  if Frame^.Length < 30 then
    Exit;
  Station := FrameAddress(Bytes, 2)^;
  Algorithm := Bytes[24] or (Word(Bytes[25]) shl 8);
  Index := NewStation(Device, Station);
  if Algorithm = WirelessAuthenticationOpen then
  begin
    if Index >= 0 then
    begin
      { A new authentication starts the station afresh. }
      Device^.ApStations[Index].Associated := False;
      Device^.ApStations[Index].Authorized := False;
    end;
    if (Device^.ApSettings.Flags and WirelessAccessPointSae) <> 0 then
      Length := BuildAuthentication(@Response[0], Device^.Address, Device^.Address, Algorithm, 2,
        StatusNotSupportedAlgorithm, nil, 0, NextSequence(Device))
    else if Index < 0 then
      Length := BuildAuthentication(@Response[0], Device^.Address, Device^.Address, Algorithm, 2, StatusApFull, nil,
        0, NextSequence(Device))
    else
      Length := BuildAuthentication(@Response[0], Device^.Address, Device^.Address, Algorithm, 2, StatusSuccess, nil,
        0, NextSequence(Device));
    { BuildAuthentication addresses the access point; ours goes to the
      station. }
    CopyMemory(@Response[4], @Station[0], 6);
    Transmit(Device, @Response[0], Length);
    Exit;
  end;
  if (Algorithm = WirelessAuthenticationSae) and ((Device^.ApSettings.Flags and WirelessAccessPointSae) <> 0) and
    (Index >= 0) then
  begin
    { SAE is the service's: it answers with WirelessSendAuthentication. }
    PostStationEvent(Device, WirelessEventAuthenticationFrame, Station, Bytes[28] or (Word(Bytes[29]) shl 8),
      Bytes + 24, Frame^.Length - 24);
    Exit;
  end;
  Length := BuildAuthentication(@Response[0], Device^.Address, Device^.Address, Algorithm, 2,
    StatusNotSupportedAlgorithm, nil, 0, NextSequence(Device));
  CopyMemory(@Response[4], @Station[0], 6);
  Transmit(Device, @Response[0], Length);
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

procedure HandleAssociation(Device: PWirelessDevice; Frame: PQueuedFrame; Reassociation: Boolean);
var
  Bytes, Elements: PByte;
  ElementsLength, Index, Position: Integer;
  Station: TWirelessAddress;
  Status, Aid: Word;
  Response: array[0..255] of Byte;
  Parameters: TWirelessStationParameters;
begin
  Bytes := @Frame^.Bytes[0];
  Elements := Bytes + 28;
  if Reassociation then
    Inc(Elements, 6);
  ElementsLength := Frame^.Length - (Elements - Bytes);
  if ElementsLength < 0 then
    Exit;
  Station := FrameAddress(Bytes, 2)^;
  Index := FindApStation(Device, Station);
  Status := StatusSuccess;
  Aid := 0;
  if Index < 0 then
    Status := StatusUnspecifiedFailure
  else if (Device^.ApSettings.KeyManagement <> 0) and (FindElementIn(Elements, ElementsLength, ElementRsn) = nil) then
    Status := StatusInvalidAkm
  else
  begin
    Aid := Index + 1;
    Device^.ApStations[Index].AssociationId := Aid;
  end;
  BuildManagementHeader(@Response[0], FrameAssociationResponse + Ord(Reassociation) * $20, Station, Device^.Address,
    Device^.Address, NextSequence(Device));
  Response[24] := (CapabilityEss or CapabilityShortSlotTime or Ord(Device^.ApSettings.KeyManagement <> 0) *
    CapabilityPrivacy) and $FF;
  Response[25] := 0;
  Response[26] := Status and $FF;
  Response[27] := Status shr 8;
  Response[28] := Aid and $FF;
  Response[29] := (Aid shr 8) or $C0;
  Position := 30;
  Response[Position] := ElementSupportedRates;
  Response[Position + 1] := 4;
  Response[Position + 2] := $8C;
  Response[Position + 3] := $98;
  Response[Position + 4] := $B0;
  Response[Position + 5] := $6C;
  Inc(Position, 6);
  Transmit(Device, @Response[0], Position);
  if Status <> StatusSuccess then
    Exit;
  Device^.ApStations[Index].Associated := True;
  Device^.ApStations[Index].Authorized := Device^.ApSettings.KeyManagement = 0;
  Device^.ApStations[Index].Since := UptimeMilliseconds;
  if Assigned(Device^.Extensions.AddStation) then
  begin
    FillMemory(@Parameters, SizeOf(Parameters), 0);
    Parameters.Address := Station;
    Parameters.AssociationId := Aid;
    Parameters.Elements := Elements;
    Parameters.ElementsLength := ElementsLength;
    Device^.Extensions.AddStation(Device^.Context, Parameters);
  end;
  Say(Device, 'station associated: ', Station);
  PostStationEvent(Device, WirelessEventStationAssociated, Station, 0, Elements, ElementsLength);
  NoteNetworkChange;
end;

procedure HandleLeave(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Index: Integer;
  Bytes: PByte;
begin
  Bytes := @Frame^.Bytes[0];
  if Frame^.Length < 26 then
    Exit;
  Index := FindApStation(Device, FrameAddress(Bytes, 2)^);
  if Index < 0 then
    Exit;
  Say(Device, 'station left: ', Device^.ApStations[Index].Address);
  RemoveStation(Device, Index, Bytes[24] or (Word(Bytes[25]) shl 8), True);
end;

procedure HandleStationEapol(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  HeaderLength, Offset: Integer;
begin
  HeaderLength := FrameHeaderLength(@Frame^.Bytes[0], Frame^.Length);
  if HeaderLength = 0 then
    Exit;
  Offset := HeaderLength + LlcSnapBytes;
  if Frame^.Length - Offset < 4 then
    Exit;
  PostStationEvent(Device, WirelessEventEapol, FrameAddress(@Frame^.Bytes[0], 2)^, 0, @Frame^.Bytes[Offset],
    Frame^.Length - Offset);
end;

procedure HandleAccessPointFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
begin
  Bytes := @Frame^.Bytes[0];
  if DeviceIsMesh(Device) then
  begin
    HandleMeshFrame(Device, Frame);
    Exit;
  end;
  if (Bytes[0] and FrameTypeMask) = FrameTypeData then
  begin
    HandleStationEapol(Device, Frame);
    Exit;
  end;
  { Only frames for us (or probes for anyone). }
  if (FrameKind(Bytes) <> FrameProbeRequest) and not AddressesEqual(FrameAddress(Bytes, 1)^, Device^.Address) then
    Exit;
  case FrameKind(Bytes) of
    FrameProbeRequest: HandleProbeRequest(Device, Frame);
    FrameAuthentication: HandleAuthentication(Device, Frame);
    FrameAssociationRequest: HandleAssociation(Device, Frame, False);
    FrameReassociationRequest: HandleAssociation(Device, Frame, True);
    FrameDeauthentication, FrameDisassociation: HandleLeave(Device, Frame);
  end;
end;

end.
