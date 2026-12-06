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
  The supplicant of one wireless adapter: it decides how to join a
  network and runs its security over the kernel's 802.11 layer, as
  wpa_supplicant does.

  Choosing: the network's access points (from the kernel's scan list)
  say what they offer; WPA3 (SAE, management frame protection required)
  is taken where the access point and the adapter both do it, else
  WPA2-PSK, OWE for Enhanced Open, nothing for an open network; a
  WPA2/WPA3 transition network is joined with SAE (and MFP capable). A
  hidden network is probed for by name with the stored security.

  Joining: the kernel is asked to connect with our RSN element (and the
  RSN extension, OWE's Diffie-Hellman element); SAE runs here over the
  authentication frames the kernel carries (commit, confirm; hash to
  element when the access point offers it); after association the 4-way
  handshake runs over EAPOL with the PMK of the passphrase, SAE or OWE,
  the keys are installed and the port authorized. PMKSA caching: a PMK
  that SAE made is kept per access point for twelve hours and offered
  (its PMKID in the RSN element, open system authentication) when that
  access point is joined again; refused (status 53), SAE runs instead.

  Staying: the known networks are joined by themselves (the highest
  priority, then the strongest signal) after a scan when nothing is
  joined, and joined again after losing them, with growing pauses; a
  wrong password stops the retries and is logged on the Security
  channel.
}
unit WirelessService.Station;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Sys.Wireless,
  Sys.WirelessService,
  Wpa.Keys,
  Wpa.Handshake,
  Wpa.Sae,
  Wpa.Owe,
  WirelessService.Profiles;

type
  TStationPhase = (StationIdle, StationWaitingForScan, StationJoining, StationSae, StationHandshake,
    StationConnected, StationFailed);

  TPmksaEntry = record
    Bssid: TMacAddress;
    Pmk: TPmk;
    Pmkid: TPmkid;
    Expires: QWord;
  end;

  TStation = class
  private
    FAdapter: LongWord;
    FAddress: TMacAddress;
    FAdapterFlags: LongWord;
    FPhase: TStationPhase;
    FProfile: TWirelessProfile;
    FAkm: LongWord;
    FPairwise, FGroup: LongWord;
    { The IGTK's (and BIGTK's) cipher: BIP-CMAC-128 unless the access
      point names another. }
    FGroupManagement: LongWord;
    FManagementProtection: Boolean;
    FRequireManagementProtection: Boolean;
    FHidden: Boolean;
    FRsn: array[0..127] of Byte;
    FRsnLength: Integer;
    FHandshake: TStationHandshake;
    FSae: TSaeSession;
    FSaeHashToElement: Boolean;
    { The SAE groups tried in turn (19, 20, 21): one the access point
      refuses (status 77) is left for the next, and named in the
      rejected groups of later commits (hash to element). }
    FSaeGroupIndex: Integer;
    FSaeRejected: TSaeGroupList;
    FSaeTokenRetries: Integer;
    FOwe: TOweKeyPair;
    FBssid: TMacAddress;
    { 32 bytes, 48 or 64 with SAE-EXT-KEY on groups 20 and 21. }
    FPmk: array[0..63] of Byte;
    FPmkLength: Integer;
    FUsedCache: Boolean;
    FMessage1Count: Integer;
    FFailure: string;
    FRetryAt: QWord;
    FRetries: Integer;
    FUserDisconnected: Boolean;
    FNextScan: QWord;
    { Store the profile once the join succeeds (a new or changed
      password is kept only when it worked). }
    FStoreOnSuccess: Boolean;
    { Networks whose stored password was refused: not joined by
      themselves until it changes. }
    FRefused: array of string;
    FCache: array of TPmksaEntry;
    procedure Succeeded;
    procedure Say(const Text: string);
    procedure Fail(const Why: string; Security: Boolean);
    function ChooseNetwork(const Ssid: string; out Network: TAbiWirelessNetwork): Boolean;
    function DecideSecurity(const Network: TAbiWirelessNetwork; Known: Boolean): Boolean;
    function BuildElements(Output: PByte; WithPmkid: Boolean; const Pmkid: TPmkid): Integer;
    procedure StartJoining;
    procedure HandleAuthenticationNeeded(const Event: TAbiWirelessEvent);
    procedure SendSaeCommit;
    function StartSae: Boolean;
    procedure HandleAuthenticationFrame(const Event: TAbiWirelessEvent);
    procedure HandleAssociated(const Event: TAbiWirelessEvent);
    procedure HandleEapol(const Event: TAbiWirelessEvent);
    procedure HandleDisconnected(const Event: TAbiWirelessEvent);
    procedure HandleConnectFailed(const Event: TAbiWirelessEvent);
    procedure InstallKey(Kind, Index, Cipher: LongWord; Key: PByte; Length: Integer; Sequence: PByte);
    function FindCached(const Bssid: TMacAddress): Integer;
    procedure Cache(const Bssid: TMacAddress; const Pmk: TPmk; const Pmkid: TPmkid);
    procedure Forget(const Bssid: TMacAddress);
    procedure AutoConnect;
    function IsRefused(const Ssid: string): Boolean;
  public
    constructor Create(AdapterIndex: LongWord; const Adapter: TAbiWirelessAdapter);
    { Joins the network (Profile: what is known of it). ErrorNone, or
      ErrorNotFound when no such network was seen (a scan runs, and the
      join follows if it appears). }
    function Connect(const Profile: TWirelessProfile; Hidden: Boolean; StoreOnSuccess: Boolean = False): LongInt;
    procedure Disconnect;
    procedure HandleEvent(const Event: TAbiWirelessEvent);
    { Timers: retries, automatic connection, periodic scans. }
    procedure Tick;
    function ServiceState: LongWord;
    property Adapter: LongWord read FAdapter;
    property Failure: string read FFailure;
    property Profile: TWirelessProfile read FProfile;
    property Phase: TStationPhase read FPhase;
  end;

implementation

uses
  SysUtils,
  Sys.Time,
  Sys.LogRecords,
  Sys.Logging,
  Crypto.EllipticCurves,
  Wpa.Curve,
  Wpa.RsnElements;

const
  CacheLifetimeMilliseconds = 12 * 3600 * 1000;
  IdleScanMilliseconds = 30000;
  StatusInvalidPmkid = 53;
  StatusAntiCloggingTokenRequired = 76;
  ReasonFourWayHandshakeTimeout = 15;
  ReasonPreviousAuthenticationInvalid = 2;

function Now: QWord;
begin
  Result := UptimeMilliseconds;
end;

constructor TStation.Create(AdapterIndex: LongWord; const Adapter: TAbiWirelessAdapter);
begin
  inherited Create;
  FAdapter := AdapterIndex;
  Move(Adapter.Address[0], FAddress[0], 6);
  FAdapterFlags := Adapter.Flags;
  FPhase := StationIdle;
  FNextScan := Now + 2000;
end;

procedure TStation.Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

procedure TStation.Succeeded;
begin
  if FStoreOnSuccess then
    StoreProfile(FProfile);
  FStoreOnSuccess := False;
end;

procedure TStation.Fail(const Why: string; Security: Boolean);
begin
  if Pos('wrong password', Why) > 0 then
  begin
    SetLength(FRefused, Length(FRefused) + 1);
    FRefused[High(FRefused)] := FProfile.Ssid;
  end;
  FStoreOnSuccess := False;
  FFailure := Why;
  FPhase := StationFailed;
  Say(FProfile.Ssid + ': ' + Why);
  if Security then
    LogToChannel(ChannelSecurity, 'wireless', SeverityWarning, 1,
      Format('could not join "%s": %s', [FProfile.Ssid, Why]), ['Network', FProfile.Ssid, 'Reason', Why])
  else
    LogWarning('wireless', Format('could not join "%s": %s', [FProfile.Ssid, Why]));
end;

function TStation.ServiceState: LongWord;
var
  Status: TAbiWirelessStatus;
begin
  if (GetWirelessStatus(FAdapter, Status) = 0) and (Status.State = WirelessStateRadioOff) then
    Exit(ServiceStateRadioOff);
  case FPhase of
    StationWaitingForScan, StationJoining: Result := ServiceStateConnecting;
    StationSae, StationHandshake: Result := ServiceStateAuthenticating;
    StationConnected: Result := ServiceStateConnected;
    StationFailed: Result := ServiceStateFailed;
  else
    Result := ServiceStateIdle;
  end;
end;

{ --- Choosing ------------------------------------------------------------ }

function TStation.ChooseNetwork(const Ssid: string; out Network: TAbiWirelessNetwork): Boolean;
var
  Networks: TWirelessNetworkArray;
  Index, Best: Integer;
begin
  Networks := ListWirelessNetworks(FAdapter);
  Best := -1;
  for Index := 0 to High(Networks) do
    if (NetworkSsid(Networks[Index]) = Ssid) and ((Networks[Index].Flags and WirelessNetworkFromNeighborReport) = 0) then
      if (Best < 0) or (Networks[Index].SignalDbm > Networks[Best].SignalDbm) then
        Best := Index;
  Result := Best >= 0;
  if Result then
    Network := Networks[Best];
end;

function Has(Mask, Suite: LongWord): Boolean;
begin
  Result := (Mask and (LongWord(1) shl Suite)) <> 0;
end;

function TStation.DecideSecurity(const Network: TAbiWirelessNetwork; Known: Boolean): Boolean;
var
  CanSae: Boolean;
  Wanted: LongWord;
begin
  Result := True;
  FManagementProtection := False;
  FRequireManagementProtection := False;
  FPairwise := WirelessCipherCcmp128;
  FGroup := WirelessCipherCcmp128;
  FGroupManagement := CipherBipCmac128;
  FSaeHashToElement := False;
  Wanted := FProfile.Security;
  if not Known then
  begin
    { A hidden network not heard: what the profile says. }
    case Wanted of
      ProfileSecurityOpen: FAkm := 0;
      ProfileSecurityOwe: FAkm := AkmOwe;
      ProfileSecurityWpa3: FAkm := AkmSae;
    else
      if FProfile.Password = '' then
        FAkm := 0
      else
        FAkm := AkmPsk;
    end;
    FManagementProtection := FAkm in [AkmSae, AkmOwe];
    FRequireManagementProtection := FManagementProtection;
    Exit;
  end;
  if (Network.Flags and WirelessNetworkRsn) = 0 then
  begin
    if (Network.Flags and (WirelessNetworkPrivacy or WirelessNetworkWpaOnly)) <> 0 then
    begin
      FFailure := 'the network uses WEP or WPA (version 1), which is not supported';
      Exit(False);
    end;
    FAkm := 0;
    Exit;
  end;
  if Has(Network.PairwiseCiphers, WirelessCipherCcmp128) then
    FPairwise := WirelessCipherCcmp128
  else if Has(Network.PairwiseCiphers, WirelessCipherGcmp256) then
    FPairwise := WirelessCipherGcmp256
  else if Has(Network.PairwiseCiphers, WirelessCipherCcmp256) then
    FPairwise := WirelessCipherCcmp256
  else if Has(Network.PairwiseCiphers, WirelessCipherGcmp128) then
    FPairwise := WirelessCipherGcmp128
  else
  begin
    FFailure := 'the network offers only TKIP, which is not supported';
    Exit(False);
  end;
  FGroup := Network.GroupCipher;
  if Network.ManagementGroupCipher in [CipherBipCmac128, CipherBipGmac128, CipherBipGmac256, CipherBipCmac256] then
    FGroupManagement := Network.ManagementGroupCipher;
  if FGroup = WirelessCipherTkip then
  begin
    FFailure := 'the network''s group cipher is TKIP, which is not supported';
    Exit(False);
  end;
  CanSae := ((FAdapterFlags and WirelessAdapterSae) <> 0) and (FProfile.Password <> '');
  FSaeHashToElement := (Network.Flags and WirelessNetworkSaeHashToElement) <> 0;
  if Has(Network.KeyManagement, WirelessKeyManagementOwe) then
    FAkm := AkmOwe
  { SAE-EXT-KEY (AKM 24) needs hash to element. }
  else if CanSae and FSaeHashToElement and Has(Network.KeyManagement, WirelessKeyManagementSaeExt) and
    (Wanted <> ProfileSecurityWpa2) then
    FAkm := AkmSaeExt
  else if CanSae and Has(Network.KeyManagement, WirelessKeyManagementSae) and (Wanted <> ProfileSecurityWpa2) then
    FAkm := AkmSae
  else if Has(Network.KeyManagement, WirelessKeyManagementPskSha256) and (FProfile.Password <> '') then
    FAkm := AkmPskSha256
  else if Has(Network.KeyManagement, WirelessKeyManagementPsk) and (FProfile.Password <> '') then
    FAkm := AkmPsk
  else if Has(Network.KeyManagement, WirelessKeyManagement8021X) or
    Has(Network.KeyManagement, WirelessKeyManagement8021XSha256) then
  begin
    FFailure := 'WPA2/WPA3-Enterprise (802.1X) is not supported yet';
    Exit(False);
  end
  else if FProfile.Password = '' then
  begin
    FFailure := 'a password is needed';
    Exit(False);
  end
  else
  begin
    FFailure := 'the network''s key management is not supported';
    Exit(False);
  end;
  FManagementProtection := ((Network.Flags and WirelessNetworkManagementCapable) <> 0) and
    ((FAdapterFlags and WirelessAdapterProtectedManagement) <> 0);
  FRequireManagementProtection := (Network.Flags and WirelessNetworkManagementRequired) <> 0;
  if FAkm in [AkmSae, AkmSaeExt, AkmOwe] then
  begin
    FManagementProtection := True;
    FRequireManagementProtection := FRequireManagementProtection or
      not Has(Network.KeyManagement, WirelessKeyManagementPsk);
  end;
  FSaeHashToElement := (Network.Flags and WirelessNetworkSaeHashToElement) <> 0;
end;

function TStation.BuildElements(Output: PByte; WithPmkid: Boolean; const Pmkid: TPmkid): Integer;
var
  Request: TRsnRequest;
begin
  Result := 0;
  FRsnLength := 0;
  if FAkm = 0 then
    Exit;
  FillChar(Request, SizeOf(Request), 0);
  Request.GroupCipher := FGroup;
  Request.PairwiseCipher := FPairwise;
  Request.Akm := FAkm;
  if FManagementProtection then
  begin
    Request.Capabilities := RsnCapabilityMfpCapable;
    if FRequireManagementProtection then
      Request.Capabilities := Request.Capabilities or RsnCapabilityMfpRequired;
    Request.GroupManagementCipher := FGroupManagement;
  end;
  Request.HasPmkid := WithPmkid;
  Request.Pmkid := Pmkid;
  Result := BuildRsnElement(Request, Output);
  if (FAkm in [AkmSae, AkmSaeExt]) and FSaeHashToElement then
    Inc(Result, BuildRsnExtension(True, Output + Result));
  { The RSN element and extension, as message 2 repeats them. }
  FRsnLength := Result;
  Move(Output^, FRsn[0], Result);
  if FAkm = AkmOwe then
    Inc(Result, BuildOweDhElement(FOwe, Output + Result));
  { Extended capabilities: beacon protection (bit 84) with MFP. }
  if FManagementProtection then
  begin
    FillChar(Output[Result], 13, 0);
    Output[Result] := 127;
    Output[Result + 1] := 11;
    Output[Result + 2 + 10] := $10;
    Inc(Result, 13);
  end;
end;

{ --- Joining ----------------------------------------------------------- }

function TStation.FindCached(const Bssid: TMacAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FCache) do
    if CompareByte(FCache[Index].Bssid[0], Bssid[0], 6) = 0 then
      if Now < FCache[Index].Expires then
        Exit(Index);
  Result := -1;
end;

procedure TStation.Cache(const Bssid: TMacAddress; const Pmk: TPmk; const Pmkid: TPmkid);
var
  Index: Integer;
begin
  Index := FindCached(Bssid);
  if Index < 0 then
  begin
    SetLength(FCache, Length(FCache) + 1);
    Index := High(FCache);
  end;
  FCache[Index].Bssid := Bssid;
  FCache[Index].Pmk := Pmk;
  FCache[Index].Pmkid := Pmkid;
  FCache[Index].Expires := Now + CacheLifetimeMilliseconds;
end;

procedure TStation.Forget(const Bssid: TMacAddress);
var
  Index: Integer;
begin
  Index := FindCached(Bssid);
  if Index >= 0 then
    FCache[Index].Expires := 0;
end;

function TStation.Connect(const Profile: TWirelessProfile; Hidden: Boolean; StoreOnSuccess: Boolean): LongInt;
var
  Network: TAbiWirelessNetwork;
  Index: Integer;
begin
  FProfile := Profile;
  FStoreOnSuccess := StoreOnSuccess;
  { Asked for by the user: the network may be joined by itself again. }
  for Index := 0 to High(FRefused) do
    if FRefused[Index] = Profile.Ssid then
      FRefused[Index] := '';
  FHidden := Hidden or ((Profile.Flags and WirelessServiceHidden) <> 0);
  FFailure := '';
  FUserDisconnected := False;
  FMessage1Count := 0;
  if not ChooseNetwork(Profile.Ssid, Network) and not FHidden then
  begin
    FPhase := StationWaitingForScan;
    StartWirelessScan(FAdapter);
    Say('looking for "' + Profile.Ssid + '"');
    Exit(ErrorNone);
  end;
  StartJoining;
  Result := ErrorNone;
end;

procedure TStation.StartJoining;
var
  Network: TAbiWirelessNetwork;
  Known: Boolean;
  Parameters: TAbiWirelessConnect;
  NoPmkid: TPmkid;
  Error: Int64;
  Cached: Integer;
begin
  Known := ChooseNetwork(FProfile.Ssid, Network);
  if not Known and not FHidden then
  begin
    Fail('the network was not found', False);
    Exit;
  end;
  if not DecideSecurity(Network, Known) then
  begin
    Fail(FFailure, False);
    Exit;
  end;
  FillChar(NoPmkid, SizeOf(NoPmkid), 0);
  if FAkm = AkmOwe then
    GenerateOweKeyPair(FOwe);
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.Size := SizeOf(Parameters);
  Parameters.SsidLength := Length(FProfile.Ssid);
  Move(FProfile.Ssid[1], Parameters.Ssid[0], Parameters.SsidLength);
  Parameters.KeyManagement := FAkm;
  Parameters.PairwiseCipher := FPairwise;
  Parameters.GroupCipher := FGroup;
  Parameters.Algorithm := WirelessAuthenticationOpen;
  FUsedCache := False;
  if FAkm in [AkmSae, AkmSaeExt] then
  begin
    Cached := -1;
    if Known and (FAkm = AkmSae) then
      Cached := FindCached(TMacAddress(Network.Bssid));
    if Cached >= 0 then
    begin
      { PMKSA caching: open system with the PMKID, on that access point. }
      FUsedCache := True;
      PPmk(@FPmk[0])^ := FCache[Cached].Pmk;
      FPmkLength := PmkBytes;
      Move(Network.Bssid[0], Parameters.Bssid[0], 6);
      Parameters.ElementsLength := BuildElements(@Parameters.Elements[0], True, FCache[Cached].Pmkid);
    end
    else
    begin
      Parameters.Algorithm := WirelessAuthenticationSae;
      Parameters.ElementsLength := BuildElements(@Parameters.Elements[0], False, NoPmkid);
    end;
  end
  else
    Parameters.ElementsLength := BuildElements(@Parameters.Elements[0], False, NoPmkid);
  if FManagementProtection then
    Parameters.Flags := Parameters.Flags or WirelessConnectManagementProtection;
  if FRequireManagementProtection then
    Parameters.Flags := Parameters.Flags or WirelessConnectRequireManagementProtection;
  if FHidden then
    Parameters.Flags := Parameters.Flags or WirelessConnectHidden;
  if (FAkm = AkmPsk) or (FAkm = AkmPskSha256) then
  begin
    PmkFromPassphrase(FProfile.Password, @Parameters.Ssid[0], Parameters.SsidLength, PPmk(@FPmk[0])^);
    FPmkLength := PmkBytes;
  end;
  FPhase := StationJoining;
  Say(Format('joining "%s" (%s)', [FProfile.Ssid, KeyManagementName(FAkm)]));
  Error := WirelessRequest(WirelessConnect, FAdapter, @Parameters, SizeOf(Parameters), 0);
  if Error < 0 then
    Fail('the adapter refused to connect (' + IntToStr(-Error) + ')', False);
end;

const
  SaeGroupOrder: array[0..2] of Integer = (SaeGroup19, SaeGroup20, SaeGroup21);

{ The PWE for the group of FSaeGroupIndex; False when it cannot be made. }
function TStation.StartSae: Boolean;
var
  Pt: TSaePt;
  Group: Integer;
begin
  Group := SaeGroupOrder[FSaeGroupIndex];
  Result := BeginSae(FSae, Group);
  FSae.ExtendedKey := FAkm = AkmSaeExt;
  FSae.OwnRejected := FSaeRejected;
  if FSaeHashToElement then
    Result := Result and DeriveSaePt(Group, PByte(PChar(FProfile.Ssid)), Length(FProfile.Ssid), FProfile.Password, '',
      Pt) and DeriveSaePweFromPt(FSae, Pt, FAddress, FBssid)
  else
    Result := Result and DeriveSaePweHuntAndPeck(FSae, FAddress, FBssid, FProfile.Password);
  Result := Result and MakeSaeCommit(FSae);
end;

procedure TStation.HandleAuthenticationNeeded(const Event: TAbiWirelessEvent);
begin
  Move(Event.Bssid[0], FBssid[0], 6);
  FPhase := StationSae;
  FSaeGroupIndex := 0;
  FSaeRejected.Count := 0;
  FSaeTokenRetries := 0;
  if not StartSae then
  begin
    WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, 1);
    Fail('SAE could not derive the password element', False);
    Exit;
  end;
  SendSaeCommit;
end;

procedure TStation.SendSaeCommit;
var
  Frame: TAbiWirelessAuthentication;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  Move(FBssid[0], Frame.Bssid[0], 6);
  Frame.Algorithm := WirelessAuthenticationSae;
  Frame.Sequence := 1;
  if FSaeHashToElement then
    Frame.Status := SaeStatusHashToElement
  else
    Frame.Status := SaeStatusHuntAndPeck;
  Frame.BodyLength := WriteSaeCommit(FSae, @Frame.Body[0]);
  WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
end;

procedure TStation.HandleAuthenticationFrame(const Event: TAbiWirelessEvent);
var
  Sequence, Status: Word;
  Body: PByte;
  BodyLength: Integer;
  Frame: TAbiWirelessAuthentication;
  Elements: array[0..WirelessConnectElementsCapacity - 1] of Byte;
  Length: Integer;
  Pmkid: TPmkid;
begin
  if (FPhase <> StationSae) or (Event.DataLength < 6) then
    Exit;
  Sequence := Event.Data[2] or (Event.Data[3] shl 8);
  Status := Event.Data[4] or (Event.Data[5] shl 8);
  Body := @Event.Data[6];
  BodyLength := Event.DataLength - 6;
  if Sequence = 1 then
  begin
    if Status = SaeStatusAntiCloggingToken then
    begin
      { The access point is busy: the same commit again with its token
        (a few times at most). }
      Inc(FSaeTokenRetries);
      if (FSaeTokenRetries > 3) or not TakeSaeTokenRequest(FSae, Body, BodyLength) then
      begin
        WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, Status);
        Fail('the access point is busy (its anti-clogging token was not taken)', False);
        Exit;
      end;
      Say('the access point asked for an anti-clogging token; the commit goes again with it');
      SendSaeCommit;
      Exit;
    end;
    if Status = SaeStatusUnsupportedGroup then
    begin
      { The next group, naming the refused one. }
      if FSaeRejected.Count < System.Length(FSaeRejected.Groups) then
      begin
        FSaeRejected.Groups[FSaeRejected.Count] := SaeGroupOrder[FSaeGroupIndex];
        Inc(FSaeRejected.Count);
      end;
      Inc(FSaeGroupIndex);
      if (FSaeGroupIndex > High(SaeGroupOrder)) or not StartSae then
      begin
        WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, Status);
        Fail('the access point takes none of the SAE groups 19, 20, 21', False);
        Exit;
      end;
      Say(Format('the access point refused SAE group %d; trying group %d',
        [SaeGroupOrder[FSaeGroupIndex - 1], SaeGroupOrder[FSaeGroupIndex]]));
      SendSaeCommit;
      Exit;
    end;
    if (Status <> SaeStatusHuntAndPeck) and (Status <> SaeStatusHashToElement) then
    begin
      WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, Status);
      Fail('SAE commit refused, status ' + IntToStr(Status), True);
      Exit;
    end;
    if ParseSaeCommit(FSae, Body, BodyLength) <> 0 then
    begin
      WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, 1);
      Fail('the access point''s SAE commit is invalid', True);
      Exit;
    end;
    if not ProcessSaeCommit(FSae) then
    begin
      WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, 1);
      Fail('SAE key derivation failed', True);
      Exit;
    end;
    FillChar(Frame, SizeOf(Frame), 0);
    Move(FBssid[0], Frame.Bssid[0], 6);
    Frame.Algorithm := WirelessAuthenticationSae;
    Frame.Sequence := 2;
    Frame.BodyLength := WriteSaeConfirm(FSae, @Frame.Body[0]);
    WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
  end
  else if Sequence = 2 then
  begin
    if (Status <> 0) or not CheckSaeConfirm(FSae, Body, BodyLength) then
    begin
      WirelessRequest(WirelessFinishAuthentication, FAdapter, nil, 0, 15);
      Fail('wrong password (SAE confirm did not match)', True);
      Exit;
    end;
    FPmkLength := FSae.PmkLength;
    Move(FSae.Pmk[0], FPmk[0], FSae.PmkLength);
    Pmkid := FSae.Pmkid;
    if FSae.PmkLength = PmkBytes then
      Cache(FBssid, PPmk(@FSae.Pmk[0])^, Pmkid);
    Length := BuildElements(@Elements[0], True, Pmkid);
    WirelessRequest(WirelessFinishAuthentication, FAdapter, @Elements[0], Length, 0);
    Say(Format('SAE done with %s (group %d%s)', [BssidText(FBssid), FSae.Group,
      BoolToStr(FSae.HashToElement, ', hash to element', '')]));
    WipeSae(FSae);
    FPhase := StationJoining;
  end;
end;

procedure TStation.HandleAssociated(const Event: TAbiWirelessEvent);
var
  RequestLength, ResponseLength, BssLength: Integer;
  Response, BssElements: PByte;
  Configuration: THandshakeConfiguration;
  OweElement: PByte;
  PeerX: TElementBytes;
  Pmkid: TPmkid;
  Rsn: PByte;
begin
  Move(Event.Bssid[0], FBssid[0], 6);
  FMessage1Count := 0;
  if FAkm = 0 then
  begin
    FPhase := StationConnected;
    Succeeded;
    Exit;
  end;
  RequestLength := Event.Data[0] or (Event.Data[1] shl 8);
  ResponseLength := Event.Data[2] or (Event.Data[3] shl 8);
  BssLength := Event.Data[4] or (Event.Data[5] shl 8);
  Response := @Event.Data[6 + RequestLength];
  BssElements := @Event.Data[6 + RequestLength + ResponseLength];
  FillChar(Configuration, SizeOf(Configuration), 0);
  Configuration.Akm := FAkm;
  Configuration.PairwiseCipher := FPairwise;
  Configuration.GroupCipher := FGroup;
  Configuration.PmkLength := 32;
  Configuration.GroupManagementCipher := FGroupManagement;
  if FAkm = AkmOwe then
  begin
    OweElement := FindElement(Response, ResponseLength, 255, 32);
    if not ParseOweDhElement(OweElement, PeerX) or not DeriveOwePmk(FOwe, @PeerX[0], True, PPmk(@FPmk[0])^, Pmkid) then
    begin
      WirelessRequest(WirelessDisconnect, FAdapter, nil, 0, 0);
      Fail('the access point''s OWE answer is missing or invalid', True);
      Exit;
    end;
  end;
  if FAkm = AkmOwe then
    FPmkLength := PmkBytes;
  Configuration.PmkLength := FPmkLength;
  Move(FPmk[0], Configuration.Pmk[0], FPmkLength);
  Configuration.AuthenticatorAddress := FBssid;
  Configuration.SupplicantAddress := FAddress;
  Configuration.StationRsnLength := FRsnLength;
  Move(FRsn[0], Configuration.StationRsn[0], FRsnLength);
  Rsn := FindElement(BssElements, BssLength, 48);
  if (Rsn <> nil) and (Rsn[1] + 2 <= SizeOf(Configuration.AccessPointRsn)) then
  begin
    Configuration.AccessPointRsnLength := Rsn[1] + 2;
    Move(Rsn^, Configuration.AccessPointRsn[0], Rsn[1] + 2);
  end;
  BeginStationHandshake(FHandshake, Configuration);
  FPhase := StationHandshake;
  Say(Format('associated with %s, the 4-way handshake begins (%s)', [BssidText(FBssid), KeyManagementName(FAkm)]));
end;

procedure TStation.InstallKey(Kind, Index, Cipher: LongWord; Key: PByte; Length: Integer; Sequence: PByte);
var
  Record_: TAbiWirelessKey;
  Error: Int64;
begin
  FillChar(Record_, SizeOf(Record_), 0);
  Record_.Kind := Kind;
  Record_.KeyIndex := Index;
  Record_.Cipher := Cipher;
  Record_.KeyLength := Length;
  Move(Key^, Record_.Key[0], Length);
  if Sequence <> nil then
    Move(Sequence^, Record_.ReceiveSequence[0], 6);
  if Kind = WirelessKeyPairwise then
  begin
    Move(FBssid[0], Record_.Address[0], 6);
    Record_.Flags := WirelessKeyDefaultTransmit;
  end;
  Error := WirelessRequest(WirelessSetKey, FAdapter, @Record_, SizeOf(Record_), 0);
  FillChar(Record_, SizeOf(Record_), 0);
  if Error < 0 then
    Say('installing a key failed (' + IntToStr(-Error) + ')');
end;

procedure TStation.HandleEapol(const Event: TAbiWirelessEvent);
var
  Actions: THandshakeActions;
begin
  if not (FPhase in [StationHandshake, StationConnected]) then
  begin
    Say(Format('EAPOL frame of %d bytes ignored (not in a handshake)', [Event.DataLength]));
    Exit;
  end;
  HandleStationFrame(FHandshake, @Event.Data[0], Event.DataLength, Actions);
  if Actions.Failure <> '' then
  begin
    Say('EAPOL: ' + Actions.Failure);
    if Pos('bad MIC', Actions.Failure) > 0 then
      Fail('wrong password (' + Actions.Failure + ')', True);
    Exit;
  end;
  if (Actions.ReplyLength > 0) and not Actions.Completed and not Actions.InstallGroup then
    Inc(FMessage1Count);
  { In PSK, an access point that cannot check message 2 (another
    password) sends message 1 again and again. }
  if (FMessage1Count >= 4) and (FPhase = StationHandshake) then
  begin
    WirelessRequest(WirelessDisconnect, FAdapter, nil, 0, ReasonFourWayHandshakeTimeout);
    Fail('wrong password (the access point did not accept message 2)', True);
    Exit;
  end;
  if Actions.ReplyLength > 0 then
    WirelessRequest(WirelessSendEapol, FAdapter, @Actions.Reply[0], Actions.ReplyLength, 0);
  if Actions.InstallPairwise then
    InstallKey(WirelessKeyPairwise, 0, FPairwise, @FHandshake.Ptk.Tk[0], FHandshake.Ptk.TkLength, nil);
  if Actions.InstallGroup then
    InstallKey(WirelessKeyGroup, Actions.GroupIndex, FGroup, @Actions.Group[0], Actions.GroupLength,
      @Actions.GroupSequence[0]);
  if Actions.InstallManagementGroup then
    InstallKey(WirelessKeyManagementGroup, Actions.ManagementGroupIndex, FGroupManagement,
      @Actions.ManagementGroup[0], Actions.ManagementGroupLength, @Actions.ManagementGroupSequence[0]);
  if Actions.InstallBeaconGroup then
  begin
    InstallKey(WirelessKeyBeaconGroup, Actions.BeaconGroupIndex, FGroupManagement, @Actions.BeaconGroup[0],
      Actions.BeaconGroupLength, @Actions.BeaconGroupSequence[0]);
    Say('beacon protection is on');
  end;
  if Actions.Completed then
  begin
    WirelessRequest(WirelessAuthorizePort, FAdapter, nil, 0, 1);
    FPhase := StationConnected;
    FRetries := 0;
    FFailure := '';
    Succeeded;
    Say(Format('connected to "%s" at %s (%s, %s)', [FProfile.Ssid, BssidText(FBssid), KeyManagementName(FAkm),
      CipherName(FPairwise)]));
    LogInfo('wireless', Format('connected to "%s"', [FProfile.Ssid]), ['Network', FProfile.Ssid,
      'AccessPoint', BssidText(FBssid), 'KeyManagement', KeyManagementName(FAkm)]);
  end;
end;

procedure TStation.HandleDisconnected(const Event: TAbiWirelessEvent);
var
  WasHandshake: Boolean;
begin
  WasHandshake := FPhase = StationHandshake;
  if FPhase = StationIdle then
    Exit;
  { Joining another network ends the one before: that is ours, not a
    loss of the new one. }
  if (FPhase in [StationWaitingForScan, StationJoining, StationSae]) and
    ((Event.Flags and WirelessDisconnectLocal) <> 0) then
    Exit;
  if FUserDisconnected then
  begin
    FPhase := StationIdle;
    Exit;
  end;
  if WasHandshake and ((Event.Status = ReasonFourWayHandshakeTimeout) or
    (Event.Status = ReasonPreviousAuthenticationInvalid)) and (FAkm in [AkmPsk, AkmPskSha256]) then
  begin
    Fail('wrong password (the access point ended the handshake, reason ' + IntToStr(Event.Status) + ')', True);
    Exit;
  end;
  if FPhase <> StationFailed then
  begin
    Say(Format('lost "%s" (reason %d)', [FProfile.Ssid, Event.Status]));
    FPhase := StationFailed;
    FFailure := 'the connection was lost';
  end;
  { Joined again later unless the password was wrong. }
  if Pos('wrong password', FFailure) = 0 then
    FRetryAt := Now + 2000 * (FRetries + 1);
end;

procedure TStation.HandleConnectFailed(const Event: TAbiWirelessEvent);
begin
  if (Event.Status = StatusInvalidPmkid) and FUsedCache then
  begin
    { The access point dropped our PMKSA: SAE again. }
    Forget(TMacAddress(Event.Bssid));
    StartJoining;
    Exit;
  end;
  if FPhase = StationFailed then
    Exit;
  case Event.Flags of
    WirelessFailedNoNetwork: Fail('the network was not found', False);
    WirelessFailedAuthentication:
      if Event.Status = WirelessStatusTimedOut then
        Fail('the access point did not answer', False)
      else
        Fail('authentication refused, status ' + IntToStr(Event.Status), True);
  else
    if Event.Status = WirelessStatusTimedOut then
      Fail('the access point did not answer the association', False)
    else
      Fail('association refused, status ' + IntToStr(Event.Status), False);
  end;
  if Pos('refused', FFailure) = 0 then
    FRetryAt := Now + 3000 * (FRetries + 1);
end;

procedure TStation.HandleEvent(const Event: TAbiWirelessEvent);
begin
  case Event.Kind of
    WirelessEventScanDone:
      if FPhase = StationWaitingForScan then
        StartJoining
      else if FPhase = StationIdle then
        AutoConnect;
    WirelessEventAuthenticationNeeded: HandleAuthenticationNeeded(Event);
    WirelessEventAuthenticationFrame: HandleAuthenticationFrame(Event);
    WirelessEventAssociated: HandleAssociated(Event);
    WirelessEventEapol: HandleEapol(Event);
    WirelessEventDisconnected: HandleDisconnected(Event);
    WirelessEventConnectFailed: HandleConnectFailed(Event);
    WirelessEventRoaming:
      begin
        Say('roaming to ' + BssidText(Event.Bssid));
        FPhase := StationJoining;
      end;
    WirelessEventLinkChanged:
      if Event.Status = 0 then
        if FPhase = StationConnected then
          FPhase := StationHandshake;
  end;
end;

procedure TStation.Disconnect;
begin
  FUserDisconnected := True;
  FRetryAt := 0;
  WirelessRequest(WirelessDisconnect, FAdapter, nil, 0, 0);
  FPhase := StationIdle;
end;

function TStation.IsRefused(const Ssid: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FRefused) do
    if FRefused[Index] = Ssid then
      Exit(True);
  Result := False;
end;

procedure TStation.AutoConnect;
var
  Networks: TWirelessNetworkArray;
  Index, Known, Best, BestSignal: Integer;
  Ssid: string;
begin
  if FUserDisconnected then
    Exit;
  Networks := ListWirelessNetworks(FAdapter);
  Best := -1;
  BestSignal := -1000;
  for Index := 0 to High(Networks) do
  begin
    Ssid := NetworkSsid(Networks[Index]);
    Known := FindProfile(Ssid);
    if (Known < 0) or ((Profiles[Known].Flags and WirelessServiceAutoConnect) = 0) or IsRefused(Ssid) then
      Continue;
    if (Best < 0) or (Profiles[Known].Priority > Profiles[Best].Priority) or
      ((Profiles[Known].Priority = Profiles[Best].Priority) and (Networks[Index].SignalDbm > BestSignal)) then
    begin
      Best := Known;
      BestSignal := Networks[Index].SignalDbm;
    end;
  end;
  { Hidden networks are probed for by name. }
  if Best < 0 then
    for Index := 0 to High(Profiles) do
      if ((Profiles[Index].Flags and (WirelessServiceHidden or WirelessServiceAutoConnect)) =
        (WirelessServiceHidden or WirelessServiceAutoConnect)) and not IsRefused(Profiles[Index].Ssid) then
      begin
        Best := Index;
        Break;
      end;
  if Best >= 0 then
  begin
    Say('joining the known network "' + Profiles[Best].Ssid + '"');
    Connect(Profiles[Best], False);
  end;
end;

procedure TStation.Tick;
begin
  if (FRetryAt <> 0) and (Now >= FRetryAt) and (FPhase = StationFailed) then
  begin
    FRetryAt := 0;
    Inc(FRetries);
    if (FRetries <= 6) and (FindProfile(FProfile.Ssid) >= 0) then
    begin
      Say('trying "' + FProfile.Ssid + '" again');
      Connect(Profiles[FindProfile(FProfile.Ssid)], False);
    end;
  end;
  if (FPhase in [StationIdle, StationFailed]) and (FRetryAt = 0) and (Length(Profiles) > 0) and (Now >= FNextScan) and
    not FUserDisconnected then
  begin
    FNextScan := Now + IdleScanMilliseconds;
    if FPhase = StationFailed then
      FPhase := StationIdle;
    StartWirelessScan(FAdapter);
  end;
end;

end.
