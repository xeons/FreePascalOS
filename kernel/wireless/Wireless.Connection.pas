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
  Joining a network and staying on it: the station's side of 802.11's
  authentication and association (802.11-2020 11.3), as the wireless
  service asks for it (WirelessConnect), all under the wireless lock.

    connect -> choose an access point of the SSID that offers the key
      management asked for (Wireless.BssTable; a scan first when none
      is known, by name for a hidden network)
    -> join (the driver tunes to it and sets its firmware up)
    -> authenticate: open system here (two frames); SAE by the service,
       whose commit and confirm frames this unit only carries
       (WirelessEventAuthenticationNeeded, ...Frame)
    -> associate (the RSN element and the rest from the service, the
       rates and HT/VHT/HE capabilities from the driver), or reassociate
       when roaming
    -> associated: the service runs the 4-way handshake over EAPOL and
       installs the keys; an open network is connected at once
    -> connected: the port is authorized and the network interface's
       link comes up.

  Each step waits at most a few hundred milliseconds and is tried three
  times. A deauthentication or disassociation from the access point ends
  the connection (an unprotected one is ignored while management frames
  are protected); so does losing its beacons. While connected the signal
  is watched: below RoamSignalThreshold a scan looks for a better access
  point of the same network, and one RoamMargin dB stronger is moved to
  (the service sees a Roaming event and runs the handshake again); when
  the beacons are lost the best other one is tried before giving up.
}
unit Wireless.Connection;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Wireless.Devices,
  Wireless.DeviceTransmit,
  Wireless.DeviceProtection;

function StartConnect(Device: PWirelessDevice; const Request: TAbiWirelessConnect): LongInt;
function SendExternalAuthentication(Device: PWirelessDevice; const Frame: TAbiWirelessAuthentication): LongInt;
function FinishExternalAuthentication(Device: PWirelessDevice; Status: LongWord; Elements: PByte;
  Length: Integer): LongInt;
function AuthorizeDevicePort(Device: PWirelessDevice; Authorized: Boolean): LongInt;
procedure DisconnectDevice(Device: PWirelessDevice; Reason: Word);
function SetDeviceRadio(Device: PWirelessDevice; Enabled: Boolean): LongInt;

{ For the thread. }
procedure HandleQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
procedure HandlePendingNotifications(Device: PWirelessDevice);
procedure RunConnectionTimers(Device: PWirelessDevice);
{ The time the thread should next look (UptimeMilliseconds). }
function NextConnectionDeadline(Device: PWirelessDevice): QWord;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Wireless.RadioSwitch,
  Network.ChangeWatchers,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Elements,
  Wireless.Frames,
  Wireless.BssTable,
  Wireless.EventQueues,
  Wireless.Regulatory,
  Wireless.Scanning,
  Wireless.ManagementProtection,
  Wireless.AccessPoint,
  Debug.Output;

const
  StepTimeoutMilliseconds = 400;
  StepAttempts = 3;
  ExternalAuthenticationTimeoutMilliseconds = 10000;
  { A FullMAC firmware's own join (its scan of the channel, the
    authentication and the association): the firmware reports the end,
    this only bounds a silent one. }
  FullMacConnectTimeoutMilliseconds = 15000;
  { The service's handshake: an associated port not authorized by then
    is left. }
  HandshakeTimeoutMilliseconds = 15000;
  BeaconLossMilliseconds = 3000;
  RoamCheckMilliseconds = 3000;
  RoamSignalThreshold = -70;
  RoamMargin = 8;
  RoamScanSpacingMilliseconds = 20000;
  TickMilliseconds = 1000;
  WmmInformation: array[0..8] of Byte = ($DD, $07, $00, $50, $F2, $02, $00, $01, $00);

procedure Say(Device: PWirelessDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('wireless');
  if Device^.Adapter <> nil then
    DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayBssid(const Bssid: TWirelessAddress);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      DebugWriteCharacter(':');
    DebugWriteHex(Bssid[Index], 2);
  end;
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SaySsid(const Entry: TBssEntry);
var
  Index: Integer;
begin
  DebugWriteCharacter('"');
  for Index := 0 to Entry.SsidLength - 1 do
    if (Entry.Ssid[Index] >= ' ') and (Entry.Ssid[Index] < #127) then
      DebugWriteCharacter(Entry.Ssid[Index])
    else
      DebugWriteCharacter('?');
  DebugWriteCharacter('"');
end;

function NewEvent(Device: PWirelessDevice; Kind: LongWord): TWirelessEventHeader;
begin
  FillMemory(@Result, WirelessEventHeaderBytes, 0);
  Result.Kind := Kind;
  Result.AdapterIndex := Device^.Index;
  Result.Bssid := Device^.Current.Bssid;
  Result.Frequency := Device^.Current.Frequency;
  Result.SignalDbm := Device^.Current.SignalDbm;
end;

procedure Post(Device: PWirelessDevice; const Event: TWirelessEventHeader; Data: PByte; Length: LongWord);
begin
  PostEvent(Device^.Events, Event, Data, Length);
end;

function NextSequence(Device: PWirelessDevice): Word;
begin
  Result := Device^.ManagementSequence;
  Device^.ManagementSequence := (Device^.ManagementSequence + 1) and $0FFF;
end;

function Transmit(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;
begin
  Result := Device^.Routines.TransmitManagement(Device^.Context, Frame, Length);
end;

{ A robust management frame to the access point: with management frame
  protection in force (connected), it goes with the Protected bit set
  and the hardware adds CCMP with the pairwise key. }
function TransmitRobust(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;
begin
  if Device^.ManagementProtection and (Device^.Phase = PhaseConnected) then
    Frame[1] := Frame[1] or FrameFlagProtected;
  Result := Transmit(Device, Frame, Length);
end;

{ --- Ending ------------------------------------------------------------- }

{ mac80211's ieee80211_set_disassoc, its start: the driver told before
  the frame (Deauthenticating: one follows) that the association ends. }
{ The firmware authenticates and associates (Wireless.Adapters'
  TWirelessDriverExtensions.Connect). }
function IsFullMac(Device: PWirelessDevice): Boolean; inline;
begin
  Result := Assigned(Device^.Extensions.Connect);
end;

procedure StartDisassociation(Device: PWirelessDevice; Deauthenticating: Boolean);
begin
  if (Device^.Phase in [PhaseAssociated, PhaseConnected]) and Assigned(Device^.Extensions.Disassociating) then
    Device^.Extensions.Disassociating(Device^.Context, Deauthenticating);
end;

procedure ResetConnection(Device: PWirelessDevice; Disassociating: Boolean = False);
var
  NoAddress: TWirelessAddress;
begin
  FillMemory(@NoAddress[0], 6, 0);
  { The association ending without a frame of ours (the access point's
    deauthentication, a failure): the driver told first all the same. }
  if not Disassociating then
    StartDisassociation(Device, False);
  if Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating, PhaseAssociated,
    PhaseConnected] then
  begin
    SetDataPath(Device, False, False, NoAddress);
    Device^.Routines.RemoveKeys(Device^.Context);
    ClearDeviceKeys(Device);
    Device^.Routines.Leave(Device^.Context);
  end;
  Device^.Phase := PhaseIdle;
  Device^.ManagementProtection := False;
  Device^.AssociationId := 0;
  ClearAccessPointCountry;
end;

procedure FailConnect(Device: PWirelessDevice; Status: LongWord; Step: LongWord; Text: PChar);
var
  Event: TWirelessEventHeader;
  Entry: PBssEntry;
begin
  Say(Device, Text);
  if Device^.Current.InUse then
  begin
    DebugWrite(' (');
    SayBssid(Device^.Current.Bssid);
    DebugWrite(')');
  end;
  if Status <> 0 then
  begin
    DebugWrite(', status ');
    DebugWriteDecimal(Status);
  end;
  SayEnd;
  Entry := FindBss(Device^.Table^, Device^.Current.Bssid);
  if Entry <> nil then
    Entry^.RefusedAt := UptimeMilliseconds;
  Event := NewEvent(Device, WirelessEventConnectFailed);
  Event.Status := Status;
  Event.Flags := Step;
  ResetConnection(Device);
  Device^.HasTarget := False;
  Post(Device, Event, nil, 0);
  NoteNetworkChange;
end;

procedure LoseConnection(Device: PWirelessDevice; Reason: Word; Flags: LongWord; SendDeauthentication: Boolean); forward;

{ ieee80211_set_disassoc with tx: the driver told, then our
  deauthentication to the access point (Reason). Joined phases only. }
procedure Deauthenticate(Device: PWirelessDevice; Reason: Word);
var
  Frame: array[0..63] of Byte;
  Length: Integer;
begin
  StartDisassociation(Device, True);
  if IsFullMac(Device) then
  begin
    { cfg80211's disconnect: the firmware sends the frame. }
    if Assigned(Device^.Extensions.Disconnect) then
      Device^.Extensions.Disconnect(Device^.Context, Reason);
    Exit;
  end;
  Length := BuildLeaveFrame(@Frame[0], FrameDeauthentication, Device^.Current.Bssid, Device^.Address, Reason,
    NextSequence(Device));
  TransmitRobust(Device, @Frame[0], Length);
end;

procedure DisconnectDevice(Device: PWirelessDevice; Reason: Word);
var
  Event: TWirelessEventHeader;
  WasJoined: Boolean;
begin
  if Reason = 0 then
    Reason := ReasonLeaving;
  WasJoined := Device^.Phase in [PhaseAssociated, PhaseConnected];
  if WasJoined then
  begin
    Deauthenticate(Device, Reason);
    Say(Device, 'left ');
    SaySsid(Device^.Current);
    SayEnd;
  end;
  Event := NewEvent(Device, WirelessEventDisconnected);
  Event.Status := Reason;
  Event.Flags := WirelessDisconnectLocal;
  ResetConnection(Device, WasJoined);
  Device^.HasTarget := False;
  if WasJoined then
    Post(Device, Event, nil, 0);
  NoteNetworkChange;
end;

{ --- Joining -------------------------------------------------------------- }

{ The modes both sides have and the channel they operate on: the access
  point's width when the modes allow it, else 20 MHz. }
procedure OperatingChannel(Device: PWirelessDevice; const Entry: TBssEntry; out UseHt, UseVht, UseHe: Boolean;
  out Width, Center: LongWord);
var
  Capabilities: ^TWirelessCapabilities;
begin
  Capabilities := @Device^.Capabilities;
  UseHt := Entry.HasHt and (Capabilities^.HtCapabilitiesLength > 0) and (Entry.Band <> Band6Gigahertz);
  UseVht := Entry.HasVht and (Capabilities^.VhtCapabilitiesLength > 0) and (Entry.Band = Band5Gigahertz);
  UseHe := Entry.HasHe and (Capabilities^.HeCapabilitiesLength > 0);
  Width := Entry.ChannelWidth;
  Center := Entry.CenterFrequency;
  if (not UseHt and not UseHe) or (not UseVht and not UseHe and (Width > 40)) then
  begin
    Width := 20;
    Center := Entry.Frequency;
  end;
end;

function RateBits(Device: PWirelessDevice; const Entry: TBssEntry; BasicOnly: Boolean): LongWord;
var
  Summary: TElementSummary;
  Band: ^TWirelessBand;
  Index, Other: Integer;
begin
  Result := 0;
  if BandIndex(Entry.Band) < 0 then
    Exit;
  Band := @Device^.Capabilities.Bands[BandIndex(Entry.Band)];
  ParseElements(@Entry.Elements[0], Entry.ElementsLength, Summary);
  for Index := 0 to Band^.RateCount - 1 do
    for Other := 0 to Summary.RateCount - 1 do
      if (Summary.Rates[Other] and $7F) = (Band^.Rates[Index] and $7F) then
        if not BasicOnly or ((Summary.Rates[Other] and $80) <> 0) then
          Result := Result or (LongWord(1) shl Index);
end;

procedure SendAuthentication(Device: PWirelessDevice);
var
  Frame: array[0..63] of Byte;
  Length: Integer;
begin
  Length := BuildAuthentication(@Frame[0], Device^.Current.Bssid, Device^.Address, WirelessAuthenticationOpen, 1, 0,
    nil, 0, NextSequence(Device));
  Transmit(Device, @Frame[0], Length);
  Device^.Deadline := UptimeMilliseconds + StepTimeoutMilliseconds;
end;

procedure BuildContent(Device: PWirelessDevice; out Content: TAssociationContent);
var
  Band: ^TWirelessBand;
  Summary: TElementSummary;
  Index, Other: Integer;
  Capabilities: ^TWirelessCapabilities;
begin
  FillMemory(@Content, SizeOf(Content), 0);
  Capabilities := @Device^.Capabilities;
  Content.Capability := CapabilityEss or CapabilityShortSlotTime;
  if (Device^.Current.Capability and CapabilityPrivacy) <> 0 then
    Content.Capability := Content.Capability or CapabilityPrivacy;
  if (Device^.Current.Capability and CapabilityShortPreamble) <> 0 then
    Content.Capability := Content.Capability or CapabilityShortPreamble;
  Content.ListenInterval := 10;
  Content.SsidLength := Device^.Current.SsidLength;
  CopyMemory(@Content.Ssid[0], @Device^.Current.Ssid[0], Content.SsidLength);
  ParseElements(@Device^.Current.Elements[0], Device^.Current.ElementsLength, Summary);
  Index := BandIndex(Device^.Current.Band);
  if Index >= 0 then
  begin
    Band := @Capabilities^.Bands[Index];
    for Index := 0 to Band^.RateCount - 1 do
    begin
      Content.Rates[Content.RateCount] := Band^.Rates[Index] and $7F;
      for Other := 0 to Summary.RateCount - 1 do
        if ((Summary.Rates[Other] and $7F) = Content.Rates[Content.RateCount]) and
          ((Summary.Rates[Other] and $80) <> 0) then
          Content.Rates[Content.RateCount] := Content.Rates[Content.RateCount] or $80;
      Inc(Content.RateCount);
    end;
  end;
  if Device^.Current.HasHt and (Device^.Current.Band <> Band6Gigahertz) then
  begin
    Content.HtCapabilitiesLength := Capabilities^.HtCapabilitiesLength;
    CopyMemory(@Content.HtCapabilities[0], @Capabilities^.HtCapabilities[0], Content.HtCapabilitiesLength);
  end;
  if Device^.Current.HasVht and (Device^.Current.Band = Band5Gigahertz) then
  begin
    Content.VhtCapabilitiesLength := Capabilities^.VhtCapabilitiesLength;
    CopyMemory(@Content.VhtCapabilities[0], @Capabilities^.VhtCapabilities[0], Content.VhtCapabilitiesLength);
  end;
  if Device^.Current.HasHe then
  begin
    Content.HeCapabilitiesLength := Capabilities^.HeCapabilitiesLength;
    CopyMemory(@Content.HeCapabilities[0], @Capabilities^.HeCapabilities[0], Content.HeCapabilitiesLength);
    if Device^.Current.Band = Band6Gigahertz then
    begin
      Content.He6GhzCapabilitiesLength := Capabilities^.He6GhzCapabilitiesLength;
      CopyMemory(@Content.He6GhzCapabilities[0], @Capabilities^.He6GhzCapabilities[0],
        Content.He6GhzCapabilitiesLength);
    end;
  end;
  if Device^.Current.HasWmm or Device^.Current.HasHt then
  begin
    Content.TrailingLength := SizeOf(WmmInformation);
    CopyMemory(@Content.Trailing[0], @WmmInformation[0], SizeOf(WmmInformation));
  end;
end;

procedure SendAssociation(Device: PWirelessDevice);
var
  Frame: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  Content: TAssociationContent;
  Length: Integer;
begin
  BuildContent(Device, Content);
  Length := BuildAssociationRequest(@Frame[0], Device^.Current.Bssid, Device^.Address, Device^.Reassociating,
    Device^.PreviousBssid, Content, @Device^.AssociationElements[0], Device^.AssociationElementsLength,
    NextSequence(Device));
  Transmit(Device, @Frame[0], Length);
  Device^.Phase := PhaseAssociating;
  Device^.Deadline := UptimeMilliseconds + StepTimeoutMilliseconds;
end;

{ cfg80211's connect for a FullMAC driver: the firmware is given the
  network and does the rest; WirelessConnectDone ends the step (and for
  SAE the firmware asks for the service's authentication first). }
procedure ConnectFullMac(Device: PWirelessDevice; Entry: PBssEntry);
var
  Parameters: TWirelessConnectParameters;
begin
  FillMemory(@Parameters, SizeOf(Parameters), 0);
  Parameters.SsidLength := Entry^.SsidLength;
  CopyMemory(@Parameters.Ssid[0], @Entry^.Ssid[0], Entry^.SsidLength);
  Parameters.Bssid := Entry^.Bssid;
  Parameters.Frequency := Entry^.Frequency;
  Parameters.Band := Entry^.Band;
  Parameters.Algorithm := Device^.Target.Algorithm;
  Parameters.KeyManagement := Device^.Target.KeyManagement;
  Parameters.PairwiseCipher := Device^.Target.PairwiseCipher;
  Parameters.GroupCipher := Device^.Target.GroupCipher;
  Parameters.Privacy := (Entry^.Capability and CapabilityPrivacy) <> 0;
  Parameters.Elements := @Device^.AssociationElements[0];
  Parameters.ElementsLength := Device^.AssociationElementsLength;
  Parameters.BssElements := @Device^.Current.Elements[0];
  Parameters.BssElementsLength := Device^.Current.ElementsLength;
  Device^.FastTransition := False;
  if not Device^.Extensions.Connect(Device^.Context, Parameters) then
  begin
    FailConnect(Device, 0, WirelessFailedAdapter, 'the driver could not join');
    Exit;
  end;
  Device^.Attempts := 1;
  Device^.LastBeacon := UptimeMilliseconds;
  if Device^.Target.Algorithm = WirelessAuthenticationSae then
  begin
    { The service is asked when the firmware asks
      (WirelessExternalAuthenticationRequested). }
    Device^.Phase := PhaseExternalAuthentication;
    Device^.Deadline := UptimeMilliseconds + ExternalAuthenticationTimeoutMilliseconds;
  end
  else
  begin
    Device^.Phase := PhaseAssociating;
    Device^.Deadline := UptimeMilliseconds + FullMacConnectTimeoutMilliseconds;
  end;
  NoteNetworkChange;
end;

procedure JoinBss(Device: PWirelessDevice; Entry: PBssEntry; Reassociating: Boolean);
var
  Join: TWirelessJoin;
  UseVht, UseHe: Boolean;
  Event: TWirelessEventHeader;
begin
  Device^.Current := Entry^;
  Device^.Reassociating := Reassociating;
  FillMemory(@Join, SizeOf(Join), 0);
  Join.Bssid := Entry^.Bssid;
  Join.Frequency := Entry^.Frequency;
  Join.Band := Entry^.Band;
  Join.ChannelWidth := 20;
  Join.CenterFrequency := Entry^.Frequency;
  Join.BeaconInterval := Entry^.BeaconInterval;
  Join.Capability := Entry^.Capability;
  Join.DtimPeriod := Entry^.DtimPeriod;
  Join.BasicRates := RateBits(Device, Entry^, True);
  Join.SupportedRates := RateBits(Device, Entry^, False);
  OperatingChannel(Device, Entry^, Join.HighThroughput, UseVht, UseHe, Join.OperatingWidth, Join.OperatingCenter);
  Join.HighThroughput := Join.HighThroughput or UseHe;
  Join.BssElements := @Device^.Current.Elements[0];
  Join.BssElementsLength := Device^.Current.ElementsLength;
  Say(Device, 'joining ');
  SaySsid(Entry^);
  DebugWrite(' at ');
  SayBssid(Entry^.Bssid);
  DebugWrite(', ');
  DebugWriteDecimal(Entry^.Frequency);
  DebugWrite(' MHz, ');
  DebugWriteSignedDecimal(Entry^.SignalDbm);
  DebugWrite(' dBm');
  SayEnd;
  { Data from this access point is looked for from now on (EAPOL may
    come right behind the association response); the path opens then. }
  SetDataPath(Device, False, False, Entry^.Bssid);
  if IsFullMac(Device) then
  begin
    ConnectFullMac(Device, Entry);
    Exit;
  end;
  if not Device^.Routines.Join(Device^.Context, Join) then
  begin
    FailConnect(Device, 0, WirelessFailedAdapter, 'the driver could not join');
    Exit;
  end;
  Device^.Attempts := 1;
  Device^.LastBeacon := UptimeMilliseconds;
  { Fast transition: the move to another access point of the mobility
    domain authenticates with FT, run by the service. }
  Device^.FastTransition := Reassociating and ((Device^.Target.Flags and WirelessConnectFastTransition) <> 0);
  if (Device^.Target.Algorithm = WirelessAuthenticationSae) or Device^.FastTransition then
  begin
    Device^.Phase := PhaseExternalAuthentication;
    Device^.Deadline := UptimeMilliseconds + ExternalAuthenticationTimeoutMilliseconds;
    Event := NewEvent(Device, WirelessEventAuthenticationNeeded);
    if Device^.FastTransition then
      Event.Status := WirelessAuthenticationFastTransition
    else
      Event.Status := WirelessAuthenticationSae;
    Post(Device, Event, @Entry^.Elements[0], Entry^.ElementsLength);
  end
  else
  begin
    Device^.Phase := PhaseAuthenticating;
    SendAuthentication(Device);
  end;
  NoteNetworkChange;
end;

function CriteriaOfTarget(Device: PWirelessDevice): TBssCriteria;
begin
  FillMemory(@Result, SizeOf(Result), 0);
  Result.SsidLength := Device^.Target.SsidLength;
  CopyMemory(@Result.Ssid[0], @Device^.Target.Ssid[0], Device^.Target.SsidLength);
  Result.Bssid := Device^.Target.Bssid;
  Result.KeyManagement := Device^.Target.KeyManagement;
  Result.PairwiseCipher := Device^.Target.PairwiseCipher;
  Result.RequireManagementProtection := (Device^.Target.Flags and WirelessConnectRequireManagementProtection) <> 0;
end;

{ After a scan for the connection (or at once if the network is known). }
procedure ContinueConnect(Device: PWirelessDevice; Scanned: Boolean);
var
  Criteria: TBssCriteria;
  Entry: PBssEntry;
  Hidden: PChar;
  Error: LongInt;
begin
  Criteria := CriteriaOfTarget(Device);
  Entry := SelectBss(Device^.Table^, Criteria, UptimeMilliseconds);
  if (Entry = nil) and not Scanned then
  begin
    Hidden := nil;
    if (Device^.Target.Flags and WirelessConnectHidden) <> 0 then
      Hidden := @Device^.Target.Ssid[0];
    Error := StartDeviceScan(Device, ScanForConnect, nil, Hidden, Device^.Target.SsidLength);
    if Error = ErrorNone then
      Exit;
  end;
  if Entry = nil then
  begin
    FillMemory(@Device^.Current, SizeOf(Device^.Current) - BssElementsCapacity, 0);
    FailConnect(Device, 0, WirelessFailedNoNetwork, 'no access point of the network was found');
    Exit;
  end;
  JoinBss(Device, Entry, False);
end;

function StartConnect(Device: PWirelessDevice; const Request: TAbiWirelessConnect): LongInt;
begin
  if not Device^.RadioEnabled or Device^.HardwareBlocked or Device^.Failed then
    Exit(ErrorNoDevice);
  if (Request.SsidLength = 0) or (Request.SsidLength > 32) or (Request.ElementsLength > WirelessConnectElementsCapacity) then
    Exit(ErrorInvalidArgument);
  if (Request.Algorithm <> WirelessAuthenticationOpen) and (Request.Algorithm <> WirelessAuthenticationSae) then
    Exit(ErrorUnsupported);
  if Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating, PhaseAssociated,
    PhaseConnected] then
    DisconnectDevice(Device, ReasonLeaving);
  if Device^.ScanRunning then
  begin
    Device^.Routines.StopScan(Device^.Context);
    Device^.ScanRunning := False;
    if Device^.Phase = PhaseScanning then
      Device^.Phase := PhaseIdle;
  end;
  Device^.Target := Request;
  Device^.HasTarget := True;
  Device^.AssociationElementsLength := Request.ElementsLength;
  CopyMemory(@Device^.AssociationElements[0], @Request.Elements[0], Request.ElementsLength);
  Device^.ManagementProtection := (Request.Flags and (WirelessConnectRequireManagementProtection or
    WirelessConnectManagementProtection)) <> 0;
  FillMemory(@Device^.PreviousBssid[0], 6, 0);
  { Hidden networks are always probed for by name. }
  ContinueConnect(Device, False);
  Result := ErrorNone;
end;

function SendExternalAuthentication(Device: PWirelessDevice; const Frame: TAbiWirelessAuthentication): LongInt;
var
  Bytes: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  Length: Integer;
begin
  if Device^.Phase <> PhaseExternalAuthentication then
    Exit(ErrorInvalidArgument);
  if Frame.BodyLength > WirelessAuthenticationBodyCapacity then
    Exit(ErrorInvalidArgument);
  Length := BuildAuthentication(@Bytes[0], Device^.Current.Bssid, Device^.Address, Frame.Algorithm, Frame.Sequence,
    Frame.Status, @Frame.Body[0], Frame.BodyLength, NextSequence(Device));
  if not Transmit(Device, @Bytes[0], Length) then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

function FinishExternalAuthentication(Device: PWirelessDevice; Status: LongWord; Elements: PByte;
  Length: Integer): LongInt;
begin
  if Device^.Phase <> PhaseExternalAuthentication then
    Exit(ErrorInvalidArgument);
  if Status <> 0 then
  begin
    if IsFullMac(Device) and Assigned(Device^.Extensions.ExternalAuthenticationDone) then
      Device^.Extensions.ExternalAuthenticationDone(Device^.Context, Status, Device^.Current.Bssid, nil, 0);
    FailConnect(Device, Status, WirelessFailedAuthentication, 'SAE authentication failed');
    Exit(ErrorNone);
  end;
  if (Elements <> nil) and (Length > 0) then
  begin
    if Length > WirelessConnectElementsCapacity then
      Exit(ErrorInvalidArgument);
    CopyMemory(@Device^.AssociationElements[0], Elements, Length);
    Device^.AssociationElementsLength := Length;
  end;
  if IsFullMac(Device) then
  begin
    { cfg80211's external_auth: the firmware associates now. }
    Say(Device, 'SAE authenticated with ');
    SayBssid(Device^.Current.Bssid);
    SayEnd;
    if not Assigned(Device^.Extensions.ExternalAuthenticationDone) or
      not Device^.Extensions.ExternalAuthenticationDone(Device^.Context, 0, Device^.Current.Bssid,
      @Device^.AssociationElements[0], Device^.AssociationElementsLength) then
    begin
      FailConnect(Device, 0, WirelessFailedAdapter, 'the driver could not take the SAE result');
      Exit(ErrorNone);
    end;
    Device^.Phase := PhaseAssociating;
    Device^.Deadline := UptimeMilliseconds + FullMacConnectTimeoutMilliseconds;
    NoteNetworkChange;
    Exit(ErrorNone);
  end;
  if Device^.FastTransition then
    Say(Device, 'FT authenticated with ')
  else
    Say(Device, 'SAE authenticated with ');
  SayBssid(Device^.Current.Bssid);
  SayEnd;
  Device^.Attempts := 1;
  SendAssociation(Device);
  Result := ErrorNone;
end;

function AuthorizeDevicePort(Device: PWirelessDevice; Authorized: Boolean): LongInt;
var
  Event: TWirelessEventHeader;
begin
  if not (Device^.Phase in [PhaseAssociated, PhaseConnected]) then
    Exit(ErrorInvalidArgument);
  if Authorized then
  begin
    Device^.Phase := PhaseConnected;
    Device^.ConnectedAt := UptimeMilliseconds;
    Device^.NextRoamCheck := UptimeMilliseconds + RoamCheckMilliseconds;
    Say(Device, 'connected to ');
    SaySsid(Device^.Current);
    DebugWrite(' at ');
    SayBssid(Device^.Current.Bssid);
    DebugWrite(', the port is authorized');
    SayEnd;
  end
  else
    Device^.Phase := PhaseAssociated;
  Device^.Routines.PortAuthorized(Device^.Context, Authorized);
  SetDataPath(Device, True, Authorized, Device^.Current.Bssid);
  Event := NewEvent(Device, WirelessEventLinkChanged);
  if Authorized then
    Event.Status := 1;
  Post(Device, Event, nil, 0);
  NoteNetworkChange;
  Result := ErrorNone;
end;

function SetDeviceRadio(Device: PWirelessDevice; Enabled: Boolean): LongInt;
var
  Event: TWirelessEventHeader;
begin
  if not Enabled then
  begin
    if Device^.Phase in [PhaseAssociated, PhaseConnected, PhaseAuthenticating, PhaseExternalAuthentication,
      PhaseAssociating] then
      DisconnectDevice(Device, ReasonLeaving);
    if Device^.ScanRunning then
    begin
      Device^.Routines.StopScan(Device^.Context);
      Device^.ScanRunning := False;
    end;
  end;
  if not Device^.Routines.SetRadio(Device^.Context, Enabled) then
    Exit(ErrorIo);
  Device^.RadioEnabled := Enabled;
  { A driver that brought its firmware up again is no longer failed. }
  if Enabled then
    Device^.Failed := False;
  if Enabled then
    Say(Device, 'radio on')
  else
    Say(Device, 'radio off');
  SayEnd;
  Event := NewEvent(Device, WirelessEventRadioChanged);
  Event.Flags := WirelessAdapterFlags(Device);
  Post(Device, Event, nil, 0);
  NoteNetworkChange;
  NoteWirelessRadio(Device);
  Result := ErrorNone;
end;

{ --- Roaming ------------------------------------------------------------- }

function FindRoamCandidate(Device: PWirelessDevice): PBssEntry;
var
  Criteria: TBssCriteria;
begin
  Criteria := CriteriaOfTarget(Device);
  FillMemory(@Criteria.Bssid[0], 6, 0);
  Criteria.ExcludeBssid := Device^.Current.Bssid;
  Criteria.UseExclude := True;
  Result := SelectBss(Device^.Table^, Criteria, UptimeMilliseconds);
end;

{ Disassociated: the association already ended with our frame
  (Deauthenticate). }
procedure RoamTo(Device: PWirelessDevice; Entry: PBssEntry; Why: LongWord; Disassociated: Boolean = False);
var
  Event: TWirelessEventHeader;
  Candidate: TBssEntry;
  Previous: TWirelessAddress;
  WasJoined: Boolean;
begin
  Candidate := Entry^;
  Previous := Device^.Current.Bssid;
  WasJoined := Device^.Phase in [PhaseAssociated, PhaseConnected];
  Say(Device, 'roaming from ');
  SayBssid(Previous);
  DebugWrite(' to ');
  SayBssid(Candidate.Bssid);
  if Why = WirelessRoamOnBeaconLoss then
    DebugWrite(' (beacons lost)')
  else
  begin
    DebugWrite(' (signal ');
    DebugWriteSignedDecimal(Device^.Current.SignalDbm);
    DebugWrite(' -> ');
    DebugWriteSignedDecimal(Candidate.SignalDbm);
    DebugWrite(' dBm)');
  end;
  SayEnd;
  Event := NewEvent(Device, WirelessEventRoaming);
  Event.Bssid := Candidate.Bssid;
  Event.Frequency := Candidate.Frequency;
  Event.SignalDbm := Candidate.SignalDbm;
  Event.Flags := Why;
  ResetConnection(Device, Disassociated);
  Inc(Device^.Roams);
  Post(Device, Event, nil, 0);
  Device^.PreviousBssid := Previous;
  Entry := FindBss(Device^.Table^, Candidate.Bssid);
  if Entry = nil then
    Entry := @Candidate;
  JoinBss(Device, Entry, WasJoined and (Why = WirelessRoamOnSignal));
end;

{ SendDeauthentication: as mac80211 ends a connection the driver reports lost
  (ieee80211_connection_loss: __ieee80211_disconnect, a deauthentication
  with reason 4, DISASSOC_DUE_TO_INACTIVITY, sent before the station
  goes). Not for the access point's own deauthentication or
  disassociation, nor for a loss the layer finds itself (mac80211's
  probing ends with ieee80211_sta_connection_lost without a frame). }
procedure LoseConnection(Device: PWirelessDevice; Reason: Word; Flags: LongWord; SendDeauthentication: Boolean);
var
  Event: TWirelessEventHeader;
  Candidate: PBssEntry;
  Disassociated: Boolean;
begin
  Say(Device, 'connection to ');
  SayBssid(Device^.Current.Bssid);
  if (Flags and WirelessDisconnectBeaconLoss) <> 0 then
    DebugWrite(' lost (no beacons)')
  else
  begin
    DebugWrite(' ended by the access point, reason ');
    DebugWriteDecimal(Reason);
  end;
  SayEnd;
  Disassociated := SendDeauthentication and (Device^.Phase in [PhaseAssociated, PhaseConnected]);
  if Disassociated then
  begin
    Deauthenticate(Device, Reason);
    Say(Device, 'deauthenticated, reason ');
    DebugWriteDecimal(Reason);
    SayEnd;
  end;
  if ((Flags and WirelessDisconnectBeaconLoss) <> 0) and Device^.HasTarget and
    ((Device^.Options and WirelessOptionRoaming) <> 0) and ((Device^.Target.Flags and WirelessConnectNoRoaming) = 0) then
  begin
    Candidate := FindRoamCandidate(Device);
    if (Candidate <> nil) and (UptimeMilliseconds < Candidate^.LastSeen + 30000) then
    begin
      RoamTo(Device, Candidate, WirelessRoamOnBeaconLoss, Disassociated);
      Exit;
    end;
  end;
  Event := NewEvent(Device, WirelessEventDisconnected);
  Event.Status := Reason;
  Event.Flags := Flags;
  ResetConnection(Device, Disassociated);
  Device^.HasTarget := False;
  Post(Device, Event, nil, 0);
  NoteNetworkChange;
end;

procedure ConsiderRoaming(Device: PWirelessDevice);
var
  Candidate: PBssEntry;
  Fresh: PBssEntry;
  Info: TWirelessLinkInfo;
begin
  if Device^.Phase <> PhaseConnected then
    Exit;
  { The driver's own reading of the link wins over the beacons'. }
  Fresh := FindBss(Device^.Table^, Device^.Current.Bssid);
  if Assigned(Device^.Routines.GetLinkInfo) then
  begin
    Device^.Routines.GetLinkInfo(Device^.Context, Info);
    if Info.SignalDbm <> 0 then
      Device^.Current.SignalDbm := Info.SignalDbm
    else if Fresh <> nil then
      Device^.Current.SignalDbm := Fresh^.SignalDbm;
  end
  else if Fresh <> nil then
    Device^.Current.SignalDbm := Fresh^.SignalDbm;
  Candidate := FindRoamCandidate(Device);
  if (Candidate = nil) or (Candidate^.SignalDbm < Device^.Current.SignalDbm + RoamMargin) then
  begin
    Say(Device, 'no better access point');
    if Candidate <> nil then
    begin
      DebugWrite(' (the best, ');
      SayBssid(Candidate^.Bssid);
      DebugWrite(', ');
      DebugWriteSignedDecimal(Candidate^.SignalDbm);
      DebugWrite(' dBm)');
    end;
    SayEnd;
    Exit;
  end;
  RoamTo(Device, Candidate, WirelessRoamOnSignal);
end;

{ --- Received management frames ---------------------------------------- }

procedure HandleBeacon(Device: PWirelessDevice; Frame: PQueuedFrame; IsProbeResponse: Boolean);
var
  Entry: PBssEntry;
  Bssid: TWirelessAddress;
begin
  Bssid := FrameAddress(@Frame^.Bytes[0], 3)^;
  Entry := UpdateBss(Device^.Table^, Bssid, Frame^.Info.Frequency, Frame^.Info.SignalDbm, IsProbeResponse,
    @Frame^.Bytes[ManagementHeaderBytes], Frame^.Length - ManagementHeaderBytes, UptimeMilliseconds);
  if (Entry = nil) or not (Device^.Phase in [PhaseAssociated, PhaseConnected]) then
    Exit;
  if AddressesEqual(Bssid, Device^.Current.Bssid) then
  begin
    Device^.LastBeacon := UptimeMilliseconds;
    Device^.Current.SignalDbm := Entry^.SignalDbm;
  end;
end;

procedure HandleAuthentication(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Algorithm, Status: Word;
  Event: TWirelessEventHeader;
begin
  Bytes := @Frame^.Bytes[0];
  if (Frame^.Length < 30) or not AddressesEqual(FrameAddress(Bytes, 3)^, Device^.Current.Bssid) then
    Exit;
  Algorithm := Bytes[24] or (Word(Bytes[25]) shl 8);
  Status := Bytes[28] or (Word(Bytes[29]) shl 8);
  case Device^.Phase of
    PhaseAuthenticating:
      if Algorithm = WirelessAuthenticationOpen then
      begin
        if Status <> StatusSuccess then
        begin
          FailConnect(Device, Status, WirelessFailedAuthentication, 'authentication refused');
          Exit;
        end;
        Device^.Attempts := 1;
        SendAssociation(Device);
      end;
    PhaseExternalAuthentication:
      if (Algorithm = WirelessAuthenticationSae) or
        (Device^.FastTransition and (Algorithm = WirelessAuthenticationFastTransition)) then
      begin
        Event := NewEvent(Device, WirelessEventAuthenticationFrame);
        Event.Status := Status;
        Post(Device, Event, Bytes + 24, Frame^.Length - 24);
        { The service answers; give it the full time again. }
        Device^.Deadline := UptimeMilliseconds + ExternalAuthenticationTimeoutMilliseconds;
      end;
  end;
end;

procedure PutLength(Bytes: PByte; Value: Integer);
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
end;

{ The association made (the response's AID, capability and elements):
  the driver told, the data path opened for EAPOL, the service told. }
procedure CompleteAssociation(Device: PWirelessDevice; AssociationId, Capability: Word; Response: PByte;
  ResponseElementsLength: Integer);
var
  Association: TWirelessAssociation;
  Summary: TElementSummary;
  Event: TWirelessEventHeader;
  Data: array[0..WirelessEventDataCapacity - 1] of Byte;
  RequestLength, ResponseLength, BssLength: Integer;
begin
  ParseElements(Response, ResponseElementsLength, Summary);
  FillMemory(@Association, SizeOf(Association), 0);
  Association.Bssid := Device^.Current.Bssid;
  Association.AssociationId := AssociationId and $3FFF;
  Association.Capability := Capability;
  Association.Frequency := Device^.Current.Frequency;
  Association.Band := Device^.Current.Band;
  Association.BeaconInterval := Device^.Current.BeaconInterval;
  Association.DtimPeriod := Device^.Current.DtimPeriod;
  Association.UseQos := Device^.Current.HasWmm or Summary.HasWmm or Device^.Current.HasHt;
  OperatingChannel(Device, Device^.Current, Association.UseHt, Association.UseVht, Association.UseHe,
    Association.ChannelWidth, Association.CenterFrequency);
  Association.UseManagementProtection := Device^.ManagementProtection;
  Association.BssElements := @Device^.Current.Elements[0];
  Association.BssElementsLength := Device^.Current.ElementsLength;
  Association.ResponseElements := Response;
  Association.ResponseElementsLength := ResponseElementsLength;
  Association.BasicRates := RateBits(Device, Device^.Current, True);
  Association.SupportedRates := RateBits(Device, Device^.Current, False);
  Device^.AssociationId := Association.AssociationId;
  if not Device^.Routines.Associated(Device^.Context, Association) then
  begin
    FailConnect(Device, 0, WirelessFailedAssociation, 'the driver could not take the association');
    Exit;
  end;
  Device^.Phase := PhaseAssociated;
  Device^.Deadline := UptimeMilliseconds + HandshakeTimeoutMilliseconds;
  Device^.LastBeacon := UptimeMilliseconds;
  Device^.Current.ChannelWidth := Association.ChannelWidth;
  if Device^.Current.HasCountry then
    SetAccessPointCountry(Device^.Current.Country[0], Device^.Current.Country[1]);
  Say(Device, 'associated with ');
  SaySsid(Device^.Current);
  DebugWrite(' at ');
  SayBssid(Device^.Current.Bssid);
  DebugWrite(', id ');
  DebugWriteDecimal(Association.AssociationId);
  if Association.UseHe then
    DebugWrite(', HE')
  else if Association.UseVht then
    DebugWrite(', VHT')
  else if Association.UseHt then
    DebugWrite(', HT');
  DebugWrite(', ');
  DebugWriteDecimal(Association.ChannelWidth);
  DebugWrite(' MHz');
  SayEnd;
  { The data path opens for EAPOL; for an open network the port too. }
  SetDataPath(Device, True, False, Device^.Current.Bssid);
  RequestLength := Device^.AssociationElementsLength;
  ResponseLength := ResponseElementsLength;
  BssLength := Device^.Current.ElementsLength;
  if 6 + RequestLength + ResponseLength > WirelessEventDataCapacity then
    ResponseLength := WirelessEventDataCapacity - 6 - RequestLength;
  if 6 + RequestLength + ResponseLength + BssLength > WirelessEventDataCapacity then
    BssLength := WirelessEventDataCapacity - 6 - RequestLength - ResponseLength;
  PutLength(@Data[0], RequestLength);
  PutLength(@Data[2], ResponseLength);
  PutLength(@Data[4], BssLength);
  CopyMemory(@Data[6], @Device^.AssociationElements[0], RequestLength);
  CopyMemory(@Data[6 + RequestLength], Response, ResponseLength);
  CopyMemory(@Data[6 + RequestLength + ResponseLength], @Device^.Current.Elements[0], BssLength);
  Event := NewEvent(Device, WirelessEventAssociated);
  Post(Device, Event, @Data[0], 6 + RequestLength + ResponseLength + BssLength);
  if Device^.Target.KeyManagement = 0 then
    AuthorizeDevicePort(Device, True)
  else if Device^.FastTransition then
  begin
    { FT: the keys come with the reassociation; the service installs them
      and authorizes the port. }
    Device^.Deadline := UptimeMilliseconds + ExternalAuthenticationTimeoutMilliseconds;
    NoteNetworkChange;
  end
  else
    NoteNetworkChange;
end;

procedure HandleAssociationResponse(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Status: Word;
begin
  Bytes := @Frame^.Bytes[0];
  if (Device^.Phase <> PhaseAssociating) or (Frame^.Length < 30) or
    not AddressesEqual(FrameAddress(Bytes, 3)^, Device^.Current.Bssid) then
    Exit;
  Status := Bytes[26] or (Word(Bytes[27]) shl 8);
  if Status <> StatusSuccess then
  begin
    FailConnect(Device, Status, WirelessFailedAssociation, 'association refused');
    Exit;
  end;
  CompleteAssociation(Device, Bytes[28] or (Word(Bytes[29]) shl 8), Bytes[24] or (Word(Bytes[25]) shl 8), Bytes + 30,
    Frame^.Length - 30);
end;

procedure HandleLeave(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Reason: Word;
  Offset: Integer;
begin
  Bytes := @Frame^.Bytes[0];
  if (Frame^.Length < 26) or not AddressesEqual(FrameAddress(Bytes, 3)^, Device^.Current.Bssid) then
    Exit;
  if not (Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating, PhaseAssociated,
    PhaseConnected]) then
    Exit;
  { With management frame protection an unprotected deauthentication
    may be forged: ignored (802.11-2020 11.13); a group-addressed one
    passed BIP already (ManagementFrameAccepted). }
  if Device^.ManagementProtection and (Device^.Phase = PhaseConnected) and
    ((FrameFlags(Bytes) and FrameFlagProtected) = 0) and not AddressIsGroup(FrameAddress(Bytes, 1)^) then
    Exit;
  Offset := 24;
  if ((FrameFlags(Bytes) and FrameFlagProtected) <> 0) and
    ((Frame^.Info.Flags and ReceiveSecurityHeaderPresent) <> 0) then
    Inc(Offset, CcmpHeaderBytes);
  if Frame^.Length < Offset + 2 then
    Exit;
  Reason := Bytes[Offset] or (Word(Bytes[Offset + 1]) shl 8);
  if Device^.Phase in [PhaseAssociated, PhaseConnected] then
    LoseConnection(Device, Reason, 0, False)
  else
    FailConnect(Device, Reason, WirelessFailedAuthentication, 'the access point sent us away');
end;

procedure HandleAction(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
  Response: array[0..63] of Byte;
  Length: Integer;
  HeaderLength: Integer;
begin
  Bytes := @Frame^.Bytes[0];
  if not (Device^.Phase in [PhaseAssociated, PhaseConnected]) or
    not AddressesEqual(FrameAddress(Bytes, 3)^, Device^.Current.Bssid) then
    Exit;
  HeaderLength := ManagementHeaderBytes;
  if ((FrameFlags(Bytes) and FrameFlagProtected) <> 0) and ((Frame^.Info.Flags and ReceiveSecurityHeaderPresent) <> 0) then
    Inc(HeaderLength, CcmpHeaderBytes);
  if Frame^.Length < HeaderLength + 4 then
    Exit;
  if (Bytes[HeaderLength] = ActionCategorySaQuery) and (Bytes[HeaderLength + 1] = SaQueryRequest) then
  begin
    Length := BuildSaQueryResponse(@Response[0], Device^.Current.Bssid, Device^.Address,
      Bytes[HeaderLength + 2] or (Word(Bytes[HeaderLength + 3]) shl 8), NextSequence(Device));
    TransmitRobust(Device, @Response[0], Length);
  end;
end;

procedure HandleEapol(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  HeaderLength: Integer;
  Offset: Integer;
  Event: TWirelessEventHeader;
begin
  HeaderLength := FrameHeaderLength(@Frame^.Bytes[0], Frame^.Length);
  if HeaderLength = 0 then
    Exit;
  Offset := HeaderLength;
  if ((FrameFlags(@Frame^.Bytes[0]) and FrameFlagProtected) <> 0) and
    ((Frame^.Info.Flags and ReceiveSecurityHeaderPresent) <> 0) then
    Inc(Offset, CcmpHeaderBytes);
  Inc(Offset, LlcSnapBytes);
  if Frame^.Length - Offset < 4 then
    Exit;
  if (Frame^.Info.Flags and ReceiveMicPresent) <> 0 then
    Frame^.Length := Frame^.Length - Integer(Frame^.Info.MicBytes);
  Event := NewEvent(Device, WirelessEventEapol);
  Post(Device, Event, @Frame^.Bytes[Offset], Frame^.Length - Offset);
end;

{ Action categories that are not robust (802.11-2020 table 9-51):
  public, HT, unprotected WNM, self-protected, vendor specific. }
function IsRobustAction(Category: Byte): Boolean;
begin
  Result := not (Category in [4, 7, 11, 15, 127]);
end;

{ The checks of management frame protection the hardware does not do:
  a group-addressed robust frame needs a valid MME (BIP with the IGTK),
  an individually addressed one the Protected bit and a fresh packet
  number; a beacon of the access point, with beacon protection, a valid
  MME made with the BIGTK. False: the frame is dropped (counted). }
function ManagementFrameAccepted(Device: PWirelessDevice; Frame: PQueuedFrame): Boolean;
var
  Bytes: PByte;
  Kind: Byte;
  Offset: Integer;
  Verdict: TBipResult;
begin
  Result := True;
  Bytes := @Frame^.Bytes[0];
  Kind := FrameKind(Bytes);
  if not (Device^.Phase in [PhaseAssociated, PhaseConnected]) or
    not AddressesEqual(FrameAddress(Bytes, 3)^, Device^.Current.Bssid) then
    Exit;
  if Kind = FrameBeacon then
  begin
    if not Device^.BeaconProtection or
      ((Device^.Capabilities.Flags and CapabilityBeaconProtectionInHardware) <> 0) then
      Exit;
    Verdict := VerifyBip(Device^.ManagementKeys, 6, Bytes, Frame^.Length);
    if Verdict <> BipValid then
    begin
      Inc(Device^.BeaconMicFailures);
      if (Device^.BeaconMicFailures and 63) = 1 then
      begin
        Say(Device, 'a beacon of the access point failed beacon protection (');
        case Verdict of
          BipNoElement: DebugWrite('no MME');
          BipUnknownKey: DebugWrite('unknown key');
          BipReplay: DebugWrite('replayed');
        else
          DebugWrite('bad MIC');
        end;
        DebugWrite('); ignored');
        SayEnd;
      end;
      Result := False;
    end;
    Exit;
  end;
  if not (Kind in [FrameDeauthentication, FrameDisassociation, FrameAction]) then
    Exit;
  if not Device^.ManagementProtection or (Device^.Phase <> PhaseConnected) then
    Exit;
  if Kind = FrameAction then
  begin
    Offset := ManagementHeaderBytes;
    if ((FrameFlags(Bytes) and FrameFlagProtected) <> 0) and
      ((Frame^.Info.Flags and ReceiveSecurityHeaderPresent) <> 0) then
      Inc(Offset, CcmpHeaderBytes);
    if (Frame^.Length <= Offset) or not IsRobustAction(Bytes[Offset]) then
      Exit;
  end;
  if AddressIsGroup(FrameAddress(Bytes, 1)^) then
  begin
    if (Device^.Capabilities.Flags and CapabilityManagementProtectionInHardware) <> 0 then
      Exit;
    Verdict := VerifyBip(Device^.ManagementKeys, 4, Bytes, Frame^.Length);
    if Verdict <> BipValid then
    begin
      Inc(Device^.ManagementMicFailures);
      Say(Device, 'a group-addressed management frame failed BIP; ignored');
      SayEnd;
      Result := False;
    end;
    Exit;
  end;
  { Unprotected: ignored (802.11-2020 11.13), not counted as a failure. }
  if (FrameFlags(Bytes) and FrameFlagProtected) = 0 then
    Exit(False);
  Result := PassesReplayCheck(Device, Bytes, Frame^.Length, Frame^.Info);
end;

procedure HandleQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame);
var
  Bytes: PByte;
begin
  Bytes := @Frame^.Bytes[0];
  if Device^.ApActive then
  begin
    HandleAccessPointFrame(Device, Frame);
    Exit;
  end;
  if (Bytes[0] and FrameTypeMask) = FrameTypeData then
  begin
    HandleEapol(Device, Frame);
    Exit;
  end;
  if not ManagementFrameAccepted(Device, Frame) then
    Exit;
  case FrameKind(Bytes) of
    FrameBeacon: HandleBeacon(Device, Frame, False);
    FrameProbeResponse: HandleBeacon(Device, Frame, True);
    FrameAuthentication: HandleAuthentication(Device, Frame);
    FrameAssociationResponse, FrameReassociationResponse: HandleAssociationResponse(Device, Frame);
    FrameDeauthentication, FrameDisassociation: HandleLeave(Device, Frame);
    FrameAction: HandleAction(Device, Frame);
  end;
end;

{ --- Notifications and time ---------------------------------------------- }

{ A FullMAC driver's reports (Wireless.Devices' WirelessConnectDone and
  the others), as cfg80211's SME takes them. }
procedure HandleFullMacReports(Device: PWirelessDevice; Pending: PtrUInt);
var
  PreviousLevel: TPriorityLevel;
  Status, Reason: Word;
  LocallyGenerated: Boolean;
  Bssid: TWirelessAddress;
  Length: Integer;
  Response: array[0..FullMacResponseCapacity - 1] of Byte;
  Event: TWirelessEventHeader;
  Entry: PBssEntry;
begin
  PreviousLevel := AcquireSpinLock(Device^.ReportLock);
  Status := Device^.ReportStatus;
  Reason := Device^.ReportReason;
  LocallyGenerated := Device^.ReportLocallyGenerated;
  Bssid := Device^.ReportBssid;
  Length := Device^.ReportResponseLength;
  if Length > 0 then
    CopyMemory(@Response[0], @Device^.ReportResponse[0], Length);
  ReleaseSpinLock(Device^.ReportLock, PreviousLevel);
  if ((Pending and PendingExternalAuthentication) <> 0) and (Device^.Phase = PhaseExternalAuthentication) then
  begin
    { cfg80211_external_auth_request: the service runs SAE now. }
    Device^.Deadline := UptimeMilliseconds + ExternalAuthenticationTimeoutMilliseconds;
    Event := NewEvent(Device, WirelessEventAuthenticationNeeded);
    Event.Status := WirelessAuthenticationSae;
    Post(Device, Event, @Device^.Current.Elements[0], Device^.Current.ElementsLength);
  end;
  if ((Pending and PendingConnectDone) <> 0) and
    (Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating]) then
  begin
    if Status <> StatusSuccess then
      FailConnect(Device, Status, WirelessFailedAssociation, 'the firmware could not join')
    else
    begin
      if not AddressesEqual(Bssid, Device^.Current.Bssid) then
      begin
        Entry := FindBss(Device^.Table^, Bssid);
        if Entry <> nil then
          Device^.Current := Entry^
        else
          Device^.Current.Bssid := Bssid;
        SetDataPath(Device, False, False, Bssid);
      end;
      CompleteAssociation(Device, 0, Device^.Current.Capability, @Response[0], Length);
    end;
  end;
  if ((Pending and PendingRoamed) <> 0) and (Device^.Phase in [PhaseAssociated, PhaseConnected]) then
  begin
    { cfg80211_roamed: the firmware moved to another access point of the
      network; the keys are made again (the port closes until then). }
    Say(Device, 'the firmware roamed from ');
    SayBssid(Device^.Current.Bssid);
    DebugWrite(' to ');
    SayBssid(Bssid);
    SayEnd;
    Entry := FindBss(Device^.Table^, Bssid);
    if Entry <> nil then
      Device^.Current := Entry^
    else
      Device^.Current.Bssid := Bssid;
    Inc(Device^.Roams);
    SetDataPath(Device, False, False, Bssid);
    ClearDeviceKeys(Device);
    Device^.Phase := PhaseAssociating;
    CompleteAssociation(Device, 0, Device^.Current.Capability, @Response[0], Length);
  end;
  if (Pending and PendingDisconnected) <> 0 then
  begin
    if Device^.Phase in [PhaseAssociated, PhaseConnected] then
    begin
      if LocallyGenerated then
        LoseConnection(Device, Reason, WirelessDisconnectLocal, False)
      else
        LoseConnection(Device, Reason, 0, False);
    end
    else if Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating] then
      FailConnect(Device, Reason, WirelessFailedAuthentication, 'the access point sent us away');
  end;
end;

procedure HandlePendingNotifications(Device: PWirelessDevice);
var
  Pending: PtrUInt;
  Purpose: TScanPurpose;
  Event: TWirelessEventHeader;
begin
  ServeWirelessRadioSwitch(Device);
  Pending := AtomicExchange(Device^.Pending, 0);
  if Pending = 0 then
    Exit;
  if (Pending and PendingFirmwareFailed) <> 0 then
  begin
    Say(Device, 'the adapter failed; the connection ends');
    SayEnd;
    if Device^.Phase in [PhaseAssociated, PhaseConnected] then
      LoseConnection(Device, ReasonUnspecified, 0, False)
    else if Device^.Phase <> PhaseIdle then
      FailConnect(Device, 0, WirelessFailedAdapter, 'the adapter failed');
    Device^.ScanRunning := False;
    Device^.Phase := PhaseIdle;
    NoteNetworkChange;
  end;
  if (Pending and PendingFirmwareRecovered) <> 0 then
  begin
    Device^.Failed := False;
    Say(Device, 'the adapter is back (its firmware was restarted)');
    SayEnd;
    Event := NewEvent(Device, WirelessEventRadioChanged);
    Event.Flags := WirelessAdapterFlags(Device);
    Post(Device, Event, nil, 0);
    NoteNetworkChange;
  end;
  if ((Pending and (PendingScanDone or PendingScanAborted)) <> 0) and Device^.ScanRunning then
  begin
    Purpose := Device^.ScanPurpose;
    EndDeviceScan(Device, (Pending and PendingScanAborted) <> 0);
    case Purpose of
      ScanForConnect:
        if Device^.HasTarget and (Device^.Phase = PhaseIdle) then
          ContinueConnect(Device, True);
      ScanForRoam:
        ConsiderRoaming(Device);
    end;
  end;
  if (Pending and (PendingConnectDone or PendingExternalAuthentication or PendingRoamed or PendingDisconnected)) <> 0 then
    HandleFullMacReports(Device, Pending);
  if (Pending and PendingConnectionLost) <> 0 then
    if Device^.Phase in [PhaseAssociated, PhaseConnected] then
    begin
      Inc(Device^.BeaconsLost);
      { The driver's report (ieee80211_connection_loss): with our
        deauthentication. }
      LoseConnection(Device, ReasonInactivity, WirelessDisconnectBeaconLoss, True);
    end;
  if (Pending and PendingRegulatoryHint) <> 0 then
  begin
    SetFirmwareCountry(Device^.FirmwareCountry[0], Device^.FirmwareCountry[1]);
    Say(Device, 'the firmware''s regulatory domain: ');
    DebugWriteCharacter(Device^.FirmwareCountry[0]);
    DebugWriteCharacter(Device^.FirmwareCountry[1]);
    if CurrentCountrySource <> CountrySourceFirmware then
      DebugWrite(' (not a country: the others rule)');
    SayEnd;
    Event := NewEvent(Device, WirelessEventRegulatoryChanged);
    Event.Status := CurrentCountrySource;
    Post(Device, Event, PByte(@Device^.FirmwareCountry[0]), 2);
    NoteNetworkChange;
  end;
  if (Pending and PendingRadioChanged) <> 0 then
  begin
    if Device^.HardwareBlocked then
    begin
      Say(Device, 'the radio is switched off (hardware switch)');
      if Device^.Phase <> PhaseIdle then
        DisconnectDevice(Device, ReasonLeaving);
    end
    else
      Say(Device, 'the radio switch is on');
    SayEnd;
    NoteWirelessRadio(Device);
    Event := NewEvent(Device, WirelessEventRadioChanged);
    Event.Flags := WirelessAdapterFlags(Device);
    Post(Device, Event, nil, 0);
    NoteNetworkChange;
  end;
end;

procedure RunConnectionTimers(Device: PWirelessDevice);
var
  Now: QWord;
  Info: TWirelessLinkInfo;
  Silence: QWord;
begin
  Now := UptimeMilliseconds;
  if Device^.ScanRunning and (Now > Device^.ScanStarted + ScanTimeoutMilliseconds) then
  begin
    Say(Device, 'the scan did not end; stopped');
    SayEnd;
    Device^.Routines.StopScan(Device^.Context);
    AtomicOr(Device^.Pending, PendingScanAborted);
    HandlePendingNotifications(Device);
  end;
  case Device^.Phase of
    PhaseAuthenticating, PhaseAssociating:
      if Now >= Device^.Deadline then
      begin
        if IsFullMac(Device) then
        begin
          FailConnect(Device, WirelessStatusTimedOut, WirelessFailedAssociation, 'the firmware did not join');
          Exit;
        end;
        if Device^.Attempts >= StepAttempts then
        begin
          if Device^.Phase = PhaseAuthenticating then
            FailConnect(Device, WirelessStatusTimedOut, WirelessFailedAuthentication, 'no answer to authentication')
          else
            FailConnect(Device, WirelessStatusTimedOut, WirelessFailedAssociation, 'no answer to association');
          Exit;
        end;
        Inc(Device^.Attempts);
        if Device^.Phase = PhaseAuthenticating then
          SendAuthentication(Device)
        else
          SendAssociation(Device);
      end;
    PhaseExternalAuthentication:
      if Now >= Device^.Deadline then
        FailConnect(Device, WirelessStatusTimedOut, WirelessFailedAuthentication, 'SAE took too long');
    PhaseAssociated, PhaseConnected:
      begin
        if (Device^.Phase = PhaseAssociated) and (Now >= Device^.Deadline) and (Device^.Target.KeyManagement <> 0) then
        begin
          Say(Device, 'the key handshake did not finish');
          SayEnd;
          DisconnectDevice(Device, ReasonFourWayHandshakeTimeout);
          Exit;
        end;
        if (Device^.Capabilities.Flags and CapabilityReportsBeaconLoss) = 0 then
        begin
          Silence := BeaconLossMilliseconds;
          if Device^.Current.BeaconInterval * 10 > Silence then
            Silence := QWord(Device^.Current.BeaconInterval) * 10;
          if Now > Device^.LastBeacon + Silence then
          begin
            Inc(Device^.BeaconsLost);
            { Found by the layer (mac80211's own beacon and probe
              monitoring: no frame, ieee80211_sta_connection_lost with
              tx false). }
            LoseConnection(Device, ReasonInactivity, WirelessDisconnectBeaconLoss, False);
            Exit;
          end;
        end;
        if (Device^.Phase = PhaseConnected) and (Now >= Device^.NextRoamCheck) then
        begin
          Device^.NextRoamCheck := Now + RoamCheckMilliseconds;
          if Assigned(Device^.Routines.GetLinkInfo) then
          begin
            Device^.Routines.GetLinkInfo(Device^.Context, Info);
            if Info.SignalDbm <> 0 then
              Device^.Current.SignalDbm := Info.SignalDbm;
          end;
          { A FullMAC firmware roams itself (WirelessRoamed). }
          if ((Device^.Options and WirelessOptionRoaming) <> 0) and not IsFullMac(Device) and
            ((Device^.Target.Flags and WirelessConnectNoRoaming) = 0) and
            (Device^.Current.SignalDbm < RoamSignalThreshold) and not Device^.ScanRunning and
            (Now > Device^.LastScanEnded + RoamScanSpacingMilliseconds) then
          begin
            Say(Device, 'signal ');
            DebugWriteSignedDecimal(Device^.Current.SignalDbm);
            DebugWrite(' dBm: looking for a better access point');
            SayEnd;
            if StartDeviceScan(Device, ScanForRoam, nil, nil, 0) <> ErrorNone then
            begin
              Say(Device, 'the roaming scan could not start');
              SayEnd;
            end;
          end;
        end;
      end;
  end;
end;

function NextConnectionDeadline(Device: PWirelessDevice): QWord;
begin
  Result := UptimeMilliseconds + TickMilliseconds;
  if (Device^.Phase in [PhaseAuthenticating, PhaseAssociating, PhaseExternalAuthentication]) and
    (Device^.Deadline < Result) then
    Result := Device^.Deadline;
end;

end.
