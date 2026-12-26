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
  brcmfmac's station (Linux 7.3.7's brcmfmac/cfg80211.c, feature.c,
  cyw/core.c and brcmutil/d11.c): what the firmware is told and what it
  tells, apart from the bus and the 802.11 layer.

  - d11.c: chanspecs for the 802.11n and 802.11ac io types (the
    encoding of a 20 MHz channel; the decoding of any width to its
    control channel and band).
  - feature.c's brcmf_feat_attach: the "cap" string's features and the
    iovars probed (pfn_gscan_cfg, pfn, rsdb_mode, tdls_enable, mfp,
    dump_obss, pfn_macaddr, sup_wpa, scan_ver), wlc_ver's PMKID
    versions, the chip quirks.
  - cfg80211.c's brcmf_config_dongle (power save, the roam settings,
    the ARP and ND offload, frame bursting), brcmf_run_escan with
    brcmf_escan_prep (the version 2 parameters, turned into version 1
    without BRCMF_FEAT_SCAN_V2), brcmf_cfg80211_connect (wpaie, the
    association request's vendor elements are not set: no vndr_ie for
    the station, wpa_auth, auth, wsec, the key management with mfp,
    sup_wpa off, the bsscfg join with BRCMF_C_SET_SSID as fallback),
    brcmf_cfg80211_disconnect, the keys (brcmf_cfg80211_add_key and
    del_key through wsec_key), brcmf_cfg80211_set_power_mgmt, and the
    connect status events (brcmf_notify_connect_status: is_linkup,
    is_linkdown, is_nonetwork, brcmf_bss_connect_done with
    brcmf_get_assoc_ies, brcmf_link_down, the roam, the MIC error).
  - cyw/core.c: the CYW firmware's external SAE (EXT_AUTH_REQ, the
    authentication frames sent with mgmt_frame and received in
    EXT_AUTH_FRAME_RX, the transmit status, auth_status).
  - The data path's frames: 802.3 to and from the 802.11 data frames
    the wireless layer speaks (RFC 1042 and bridge-tunnel
    encapsulation, as ieee80211_data_to_8023 and
    ieee80211_data_from_8023 do).

  The firmware supplicant (sup_wpa 1, the PMK in BRCMF_C_SET_WSEC_PMK,
  sae_password) is not used: the wireless service runs the 4-way
  handshake and SAE (as wpa_supplicant does when it does not offload),
  so BRCMF_PROFILE_FWSUP stays NONE.
}
unit BroadcomWireless.Station;

{$mode objfpc}

interface

uses
  BroadcomWireless.Protocol;

const
  { brcm_hw_ids.h: the chips feature.c names that BroadcomWireless.Chip
    does not. }
  ChipBcm4330 = $4330;
  ChipBcm43236 = $A8E4;
  ChipBcm43362 = $A962;

  { feature.h's brcmf_feat_id: bit numbers of TBroadcomStation.Features. }
  FeatureMbss = 0;
  FeatureMchan = 1;
  FeaturePno = 2;
  FeatureWowl = 3;
  FeatureP2p = 4;
  FeatureRsdb = 5;
  FeatureTdls = 6;
  FeatureScanRandomMac = 7;
  FeatureWowlNd = 8;
  FeatureWowlGtk = 9;
  FeatureWowlArpNd = 10;
  FeatureMfp = 11;
  FeatureGscan = 12;
  FeatureFirmwareSupplicant = 13;
  FeatureMonitor = 14;
  FeatureMonitorFlag = 15;
  FeatureMonitorRadiotap = 16;
  FeatureMonitorHardwareHeader = 17;
  FeatureDot11h = 18;
  FeatureSae = 19;
  FeatureFirmwareAuthenticator = 20;
  FeatureDumpObss = 21;
  FeatureScanV2 = 22;
  FeaturePmkidV2 = 23;
  FeaturePmkidV3 = 24;
  FeatureSaeExternal = 25;
  FeatureCount = 26;
  { feature.h's brcmf_feat_quirk. }
  QuirkAutoAuthentication = 0;
  QuirkNeedMpc = 1;
  { feature.c. }
  FirmwareUnsupported = 23;
  MaximumCapabilityBytes = 768;
  PfnMacAddressConfigVersion = 1;

  { brcmu_wifi.h. }
  WepEnabled = $0001;
  TkipEnabled = $0002;
  AesEnabled = $0004;
  WpaAuthDisabled = $0000;
  WpaAuthUnspecified = $0002;
  WpaAuthPsk = $0004;
  Wpa2AuthUnspecified = $0040;
  Wpa2AuthPsk = $0080;
  Wpa2Auth1XSha256 = $1000;
  Wpa2AuthFastTransition = $4000;
  Wpa2AuthPskSha256 = $8000;
  Wpa3AuthSaePsk = $40000;
  WfaAuthDpp = $200000;
  CryptoAlgorithmOff = 0;
  CryptoAlgorithmWep1 = 1;
  CryptoAlgorithmTkip = 2;
  CryptoAlgorithmWep128 = 3;
  CryptoAlgorithmAesCcm = 4;
  BandAuto = 0;
  Channel10MhzApart = 2;
  Channel30MhzApart = 6;
  Channel50MhzApart = 10;
  Channel70MhzApart = 14;
  MaximumChannel2Gigahertz = 14;
  { defs.h. }
  PowerManagementOff = 0;
  PowerManagementFast = 2;
  BandAll = 3;
  { fwil_types.h. }
  PrimaryKey = 2;
  MfpNone = 0;
  MfpCapable = 1;
  MfpRequired = 2;
  ArpOffloadAgent = $00000001;
  ArpOffloadPeerAutoReply = $00000008;
  JoinPreferenceRssi = 1;
  JoinPreferenceBand = 3;
  JoinPreferenceRssiDelta = 4;
  ScanParametersFixedBytes = 64;
  ScanParametersV2FixedBytes = 72;
  ScanParametersVersionV2 = 2;
  ScanParametersCountMask = $0000FFFF;
  ScanParametersSsidShift = 16;
  ScanTypeActive = 0;
  ScanTypePassive = 1;
  Dot11BssTypeAny = 2;
  EscanRequestVersion = 1;
  EscanRequestVersionV2 = 2;
  EscanActionStart = 1;
  EscanSyncId = $1234;
  SsidStructBytes = 36;
  WsecKeyBytes = $A4;
  ScbValueBytes = 12;
  RxManagementDataBytes = 16;
  { cfg80211.h, cfg80211.c. }
  MaximumDefaultKeys = 6;
  AssociationInformationMaximum = 512;
  ExtraBufferMaximum = 2048;
  RoamTriggerLevel = -75;
  RoamDelta = 20;
  BeaconTimeoutRoamOn = 2;
  BeaconTimeoutRoamOff = 4;
  JoinActiveDwellMilliseconds = 320;
  JoinPassiveDwellMilliseconds = 400;
  JoinProbeIntervalMilliseconds = 20;
  { cyw/core.c, cyw/fwil_types.h. }
  CypressEventExternalAuthenticationRequest = 187;
  CypressEventExternalAuthenticationFrame = 188;
  CypressEventManagementFrameStatus = 189;
  CypressEventManagementFrameOffChannel = 190;
  ManagementAuthenticationDwellMilliseconds = 4000;
  ManagementAuthenticationWaitMilliseconds = ManagementAuthenticationDwellMilliseconds + 100;
  ExternalAuthenticationFail = 3;
  ExternalAuthenticationSuccess = 4;
  AuthenticationRequestStatusBytes = 2 + 6 + 4 + 32 + 16;
  ManagementFrameParametersBytes = 32;
  { cyw/fwil_types.h: event_msgs_ext. }
  EventMessagesExtendedVersion = 1;
  EventMessagesExtendedSetMask = 3;
  { 802.11 (the WLAN_AKM_SUITE_* and WLAN_CIPHER_SUITE_* suite types of
    00-0F-AC). }
  AkmIeee8021X = 1;
  AkmPsk = 2;
  AkmFastTransition8021X = 3;
  AkmFastTransitionPsk = 4;
  AkmIeee8021XSha256 = 5;
  AkmPskSha256 = 6;
  AkmSae = 8;
  AkmFastTransitionSae = 9;
  CipherWep40 = 1;
  CipherTkip = 2;
  CipherCcmp = 4;
  CipherWep104 = 5;
  CipherAesCmac = 6;
  AuthenticationTypeOpen = 0;
  AuthenticationTypeSharedKey = 1;
  AuthenticationTypeAutomatic = 2;
  AuthenticationTypeSae = 3;
  StatusSuccess = 0;
  StatusAuthenticationTimeout = 16;
  { The events this unit takes (fweh.h). }
  EventAssociationIndication = 8;
  EventReassociationIndication = 10;
  EventMicError = 17;
  EventRoam = 19;
  EventStatusFirmwareSupplicantCompleted = 6;

  MaximumEthernetBytes = 1514;
  WirelessHeaderBytes = 24;
  { RFC 1042 and the bridge-tunnel encapsulation (802.1H). }
  EthernetTypeAarp = $80F3;
  EthernetTypeIpx = $8137;

type
  { What the station tells the driver (cfg80211_connect_done,
    cfg80211_roamed, cfg80211_disconnected,
    cfg80211_external_auth_request, cfg80211_rx_mgmt). }
  TStationConnectDone = procedure(Context: Pointer; Status: Word; Bssid: PByte; Response: PByte;
    ResponseLength: Integer);
  TStationRoamed = procedure(Context: Pointer; Bssid: PByte; Response: PByte; ResponseLength: Integer);
  TStationDisconnected = procedure(Context: Pointer; Reason: Word; LocallyGenerated: Boolean);
  TStationAddress = procedure(Context: Pointer; Bssid: PByte);
  TStationFrame = procedure(Context: Pointer; Frame: PByte; Length: Integer; Frequency: LongWord);

  TStationHooks = record
    Context: Pointer;
    ConnectDone: TStationConnectDone;
    Roamed: TStationRoamed;
    Disconnected: TStationDisconnected;
    ExternalAuthentication: TStationAddress;
    ManagementFrame: TStationFrame;
  end;

  { profile.key: brcmf_wsec_key. }
  TStationKey = record
    Index: LongWord;
    Length: LongWord;
    Algorithm: LongWord;
    Flags: LongWord;
    InitializationVectorHigh: LongWord;
    InitializationVectorLow: Word;
    InitializationVectorSet: Boolean;
    Address: array[0..5] of Byte;
    Data: array[0..31] of Byte;
  end;

  { What a connect asks for (cfg80211_connect_params, as the 802.11
    layer gives it). }
  TStationConnectRequest = record
    SsidLength: Integer;
    Ssid: array[0..31] of Byte;
    Bssid: array[0..5] of Byte;
    HasBssid: Boolean;
    { The channel hint (0: none) and its band. }
    Channel: LongWord;
    FiveGigahertz: Boolean;
    { AuthenticationType*. }
    AuthenticationType: LongWord;
    { Akm* (0: none), Cipher*. }
    Akm: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    Privacy: Boolean;
    Elements: PByte;
    ElementsLength: Integer;
  end;

  TBroadcomStation = record
    Protocol: PBroadcomProtocol;
    Hooks: TStationHooks;
    { The chip's id (feature.c's chip lists). }
    Chip: LongWord;
    CypressFirmware: Boolean;
    { BIT(Feature*), BIT(Quirk*). }
    Features: LongWord;
    Quirks: LongWord;
    { BRCMF_C_GET_VERSION: BRCMU_D11N_IOTYPE (1) or BRCMU_D11AC_IOTYPE (2). }
    IoType: LongWord;
    Address: array[0..5] of Byte;
    PowerSave: Boolean;
    RoamOff: Boolean;
    { vif->sme_state. }
    Connecting: Boolean;
    Connected: Boolean;
    EapSuccess: Boolean;
    AssociationSuccess: Boolean;
    { profile: the access point, the security. }
    Bssid: array[0..5] of Byte;
    IsFastTransition: Boolean;
    WpaVersions: LongWord;
    AuthenticationType: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    Keys: array[0..MaximumDefaultKeys - 1] of TStationKey;
    { cfg->channel. }
    Channel: LongWord;
    { The CYW authentication frame transmit (vif->mgmt_tx). }
    ManagementTransmitting: Boolean;
    ManagementTransmitDone: Boolean;
    ManagementAcknowledged: Boolean;
    ManagementTransmitId: LongWord;
    ManagementCookie: LongWord;
    { conn_info: the association's request and response elements. }
    RequestElementsLength: Integer;
    ResponseElementsLength: Integer;
    RequestElements: array[0..ExtraBufferMaximum - 1] of Byte;
    ResponseElements: array[0..ExtraBufferMaximum - 1] of Byte;
    { Counters for the log. }
    MicFailures: LongWord;
  end;
  PBroadcomStation = ^TBroadcomStation;

{ d11.c. }
function EncodeChanspec(IoType, Channel: LongWord; FiveGigahertz: Boolean): Word;
procedure DecodeChanspec(IoType: LongWord; Chanspec: Word; out ControlChannel: LongWord; out FiveGigahertz: Boolean);
function ChannelFrequency(Channel: LongWord; FiveGigahertz: Boolean): LongWord;

function HasFeature(const Station: TBroadcomStation; Feature: Integer): Boolean; inline;
{ feature.c's brcmf_feat_attach (Capabilities: the "cap" text, for the
  log). }
procedure AttachFeatures(Station: PBroadcomStation; Capabilities: PChar; CapabilityBytes: Integer);
{ brcmf_cfg80211_attach's io type (BRCMF_C_GET_VERSION). }
function ReadIoType(Station: PBroadcomStation): LongInt;
{ brcmf_config_dongle after BRCMF_C_UP and the scan times: power save,
  the roam settings, the ARP and ND offload, frame bursting. }
function ConfigureDongle(Station: PBroadcomStation): LongInt;
{ brcmf_c_set_joinpref_default. }
procedure SetDefaultJoinPreference(Station: PBroadcomStation);

{ brcmf_run_escan: Chanspecs (Count of them, 0: the firmware's own
  list), Ssids (32 bytes each, their lengths in SsidLengths; SsidCount
  0: a passive scan, as with cfg80211's n_ssids 0). The parameters are
  built in Buffer; their length or below 0. }
function BuildEscanParameters(Station: PBroadcomStation; Chanspecs: PWord; Count: Integer; Ssids: PByte;
  SsidLengths: PInteger; SsidCount: Integer; Buffer: PByte; Capacity: Integer): Integer;
function StartEscan(Station: PBroadcomStation; Chanspecs: PWord; Count: Integer; Ssids: PByte; SsidLengths: PInteger;
  SsidCount: Integer): LongInt;

{ brcmf_notify_escan_complete's fw_abort: BRCMF_C_SCAN with the abort
  parameters (one channel, -1). }
function AbortEscan(Station: PBroadcomStation): LongInt;

function StationConnect(Station: PBroadcomStation; const Request: TStationConnectRequest): LongInt;
function StationDisconnect(Station: PBroadcomStation; Reason: Word): LongInt;
{ brcmf_link_down's firmware part for a connection the layer ends
  itself: BRCMF_C_DISASSOC if connected, the state cleared. }
procedure StationLinkDown(Station: PBroadcomStation);
{ brcmf_cfg80211_add_key: Address nil for a group key. }
function StationAddKey(Station: PBroadcomStation; KeyIndex: LongWord; Pairwise: Boolean; Address: PByte;
  Cipher: LongWord; Key: PByte; KeyLength: LongWord; Sequence: PByte): LongInt;
function StationDeleteKey(Station: PBroadcomStation; KeyIndex: LongWord): LongInt;
function StationSetPowerSave(Station: PBroadcomStation; Enabled: Boolean): LongInt;
{ brcmf_cyw_mgmt_tx's iovar for an authentication frame (the whole
  802.11 frame; Channel: the hardware channel, 0 for the current one):
  0 and ManagementTransmitting set, the status event ends it. }
function StationSendAuthenticationFrame(Station: PBroadcomStation; Frame: PByte; Length: Integer; Channel: LongWord;
  Cookie: LongWord): LongInt;
{ brcmf_cyw_external_auth. }
function StationExternalAuthenticationDone(Station: PBroadcomStation; Status: Word; Bssid: PByte; Ssid: PByte;
  SsidLength: Integer; Pmkid: PByte): LongInt;
{ The firmware's events for the station (brcmf_notify_connect_status,
  brcmf_notify_roaming_status, brcmf_notify_mic_status and the CYW
  handlers). True if taken. }
function StationHandleEvent(Station: PBroadcomStation; const Event: TBroadcomEvent): Boolean;

{ The PMKID of an RSN element among Elements (the first), or False. }
function FindPmkid(Elements: PByte; Length: Integer; Pmkid: PByte): Boolean;

{ An 802.11 data frame to the access point (to the DS) as the 802.3
  frame the firmware takes: its length (0: nothing to send, below 0: not
  a frame), the priority from the QoS control. }
function WirelessToEthernet(Frame: PByte; Length: Integer; Ethernet: PByte; Capacity: Integer;
  out Priority: Byte): Integer;
{ An 802.3 frame from the firmware as the data frame from the DS the
  layer takes (Bssid: the access point; Protected: the firmware
  decrypted it). }
function EthernetToWireless(Ethernet: PByte; Length: Integer; Bssid: PByte; Protected: Boolean; Frame: PByte;
  Capacity: Integer): Integer;

implementation

uses
  Runtime.Memory,
  BroadcomWireless.Chip;

const
  { brcmu_d11.h. }
  ChanspecChannelMask = $00FF;
  ChanspecD11nSidebandMask = $0300;
  ChanspecD11nSidebandLower = $0100;
  ChanspecD11nSidebandNone = $0300;
  ChanspecD11nBandwidthMask = $0C00;
  ChanspecD11nBandwidth20 = $0800;
  ChanspecD11nBandwidth40 = $0C00;
  ChanspecD11nBandMask = $3000;
  ChanspecD11nBand5Gigahertz = $1000;
  ChanspecD11nBand2Gigahertz = $2000;
  ChanspecD11acSidebandMask = $0700;
  ChanspecD11acSidebandShift = 8;
  ChanspecD11acBandwidthMask = $3800;
  ChanspecD11acBandwidth20 = $1000;
  ChanspecD11acBandwidth40 = $1800;
  ChanspecD11acBandwidth80 = $2000;
  ChanspecD11acBandwidth160 = $2800;
  ChanspecD11acBandMask = $C000;
  ChanspecD11acBand2Gigahertz = $0000;
  ChanspecD11acBand5Gigahertz = $C000;
  D11nIoType = 1;
  { fwil.h. }
  CommandGetChannel = 29;
  CommandScan = 50;
  CommandSetRoamDelta = 57;
  CommandGetBssInfo = 136;
  CommandSetAssociationPreference = 205;
  CommandSetFakeFragment = 219;
  WlanEidRsn = 48;
  WlanEidVendor = 221;

{ --- Little-endian access -------------------------------------------------------------------------- }

procedure PutLe16(Bytes: PByte; Value: Word); inline;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := Value shr 8;
end;

procedure PutLe32(Bytes: PByte; Value: LongWord); inline;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
  Bytes[2] := (Value shr 16) and $FF;
  Bytes[3] := Value shr 24;
end;

function GetLe16(Bytes: PByte): Word; inline;
begin
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

function GetLe32(Bytes: PByte): LongWord; inline;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

{ --- d11.c ----------------------------------------------------------------------------------------- }

function EncodeChanspec(IoType, Channel: LongWord; FiveGigahertz: Boolean): Word;
begin
  { brcmu_d11n_encchspec / brcmu_d11ac_encchspec for BRCMU_CHAN_BW_20
    (the 802.11n sideband none, the 802.11ac one BRCMU_CHAN_SB_L, 0). The
    band follows the channel number (CH_MAX_2G_CHANNEL). }
  Result := Channel and ChanspecChannelMask;
  if IoType = D11nIoType then
  begin
    Result := Result or ChanspecD11nSidebandNone or ChanspecD11nBandwidth20;
    if Channel <= MaximumChannel2Gigahertz then
      Result := Result or ChanspecD11nBand2Gigahertz
    else
      Result := Result or ChanspecD11nBand5Gigahertz;
  end
  else
  begin
    Result := Result or ChanspecD11acBandwidth20;
    if Channel <= MaximumChannel2Gigahertz then
      Result := Result or ChanspecD11acBand2Gigahertz
    else
      Result := Result or ChanspecD11acBand5Gigahertz;
  end;
end;

procedure DecodeChanspec(IoType: LongWord; Chanspec: Word; out ControlChannel: LongWord; out FiveGigahertz: Boolean);
var
  Sideband: LongWord;
begin
  ControlChannel := Chanspec and ChanspecChannelMask;
  if IoType = D11nIoType then
  begin
    if (Chanspec and ChanspecD11nBandwidthMask) = ChanspecD11nBandwidth40 then
    begin
      if (Chanspec and ChanspecD11nSidebandMask) = ChanspecD11nSidebandLower then
        Dec(ControlChannel, Channel10MhzApart)
      else
        Inc(ControlChannel, Channel10MhzApart);
    end;
    FiveGigahertz := (Chanspec and ChanspecD11nBandMask) = ChanspecD11nBand5Gigahertz;
    Exit;
  end;
  Sideband := (Chanspec and ChanspecD11acSidebandMask) shr ChanspecD11acSidebandShift;
  case Chanspec and ChanspecD11acBandwidthMask of
    ChanspecD11acBandwidth40:
      if Sideband = 0 then
        Dec(ControlChannel, Channel10MhzApart)
      else if Sideband = 1 then
        Inc(ControlChannel, Channel10MhzApart);
    ChanspecD11acBandwidth80:
      case Sideband of
        0: Dec(ControlChannel, Channel30MhzApart);
        1: Dec(ControlChannel, Channel10MhzApart);
        2: Inc(ControlChannel, Channel10MhzApart);
        3: Inc(ControlChannel, Channel30MhzApart);
      end;
    ChanspecD11acBandwidth160:
      case Sideband of
        0: Dec(ControlChannel, Channel70MhzApart);
        1: Dec(ControlChannel, Channel50MhzApart);
        2: Dec(ControlChannel, Channel30MhzApart);
        3: Dec(ControlChannel, Channel10MhzApart);
        4: Inc(ControlChannel, Channel10MhzApart);
        5: Inc(ControlChannel, Channel30MhzApart);
        6: Inc(ControlChannel, Channel50MhzApart);
        7: Inc(ControlChannel, Channel70MhzApart);
      end;
  end;
  FiveGigahertz := (Chanspec and ChanspecD11acBandMask) = ChanspecD11acBand5Gigahertz;
end;

function ChannelFrequency(Channel: LongWord; FiveGigahertz: Boolean): LongWord;
begin
  { ieee80211_channel_to_frequency for 2.4 and 5 GHz. }
  if FiveGigahertz then
    Result := 5000 + Channel * 5
  else if Channel = 14 then
    Result := 2484
  else
    Result := 2407 + Channel * 5;
end;

{ --- feature.c ------------------------------------------------------------------------------------- }

function HasFeature(const Station: TBroadcomStation; Feature: Integer): Boolean; inline;
begin
  Result := (Station.Features and (LongWord(1) shl Feature)) <> 0;
end;

procedure Enable(Station: PBroadcomStation; Feature: Integer); inline;
begin
  Station^.Features := Station^.Features or (LongWord(1) shl Feature);
end;

{ brcmf_feat_iovar_int_get: the feature is there unless the firmware
  says BCME_UNSUPPORTED. }
procedure ProbeInteger(Station: PBroadcomStation; Feature: Integer; Name: PChar);
var
  Value: LongInt;
begin
  if GetVariableInteger(Station^.Protocol, Name, Value) <> -FirmwareUnsupported then
    Enable(Station, Feature);
end;

procedure ProbeData(Station: PBroadcomStation; Feature: Integer; Name: PChar; Data: PByte; Length: LongWord);
begin
  if SetVariable(Station^.Protocol, Name, Data, Length) <> -FirmwareUnsupported then
    Enable(Station, Feature);
end;

function ContainsText(Text: PChar; TextBytes: Integer; Word_: PChar): Boolean;
var
  Index, Inner: Integer;
begin
  { strnstr. }
  Index := 0;
  while (Index < TextBytes) and (Text[Index] <> #0) do
  begin
    Inner := 0;
    while (Word_[Inner] <> #0) and (Index + Inner < TextBytes) and (Text[Index + Inner] = Word_[Inner]) do
      Inc(Inner);
    if Word_[Inner] = #0 then
      Exit(True);
    Inc(Index);
  end;
  Result := False;
end;

procedure AttachFeatures(Station: PBroadcomStation; Capabilities: PChar; CapabilityBytes: Integer);
const
  { brcmf_fwcap_map. }
  CapabilityNames: array[0..9] of PChar = ('mbss', 'mchan', 'p2p', 'monitor', 'rtap', 'rtap', '802.11h', 'sae ',
    'idauth', 'sae_ext');
  CapabilityFeatures: array[0..9] of Integer = (FeatureMbss, FeatureMchan, FeatureP2p, FeatureMonitor,
    FeatureMonitorFlag, FeatureMonitorRadiotap, FeatureDot11h, FeatureSae, FeatureFirmwareAuthenticator,
    FeatureSaeExternal);
  { brcmf_feat_wlcfeat_map. }
  WlcMajor: array[0..1] of Word = (12, 13);
  WlcFeatures: array[0..1] of Integer = (FeaturePmkidV2, FeaturePmkidV3);
var
  Caps: array[0..MaximumCapabilityBytes - 1] of Char;
  Gscan: array[0..15] of Byte;
  PfnMac: array[0..7] of Byte;
  Version: array[0..15] of Byte;
  Index: Integer;
  Major: Word;
begin
  Station^.Features := 0;
  Station^.Quirks := 0;
  { brcmf_feat_firmware_capabilities. }
  ZeroMemory(@Caps, SizeOf(Caps));
  if GetVariable(Station^.Protocol, 'cap', @Caps[0], SizeOf(Caps)) = 0 then
  begin
    Caps[High(Caps)] := #0;
    for Index := 0 to High(CapabilityNames) do
      if ContainsText(@Caps[0], SizeOf(Caps), CapabilityNames[Index]) then
        Enable(Station, CapabilityFeatures[Index]);
  end;
  if (Capabilities <> nil) and (CapabilityBytes > 0) then
  begin
    Index := 0;
    while (Index < CapabilityBytes - 1) and (Index < SizeOf(Caps)) and (Caps[Index] <> #0) do
    begin
      Capabilities[Index] := Caps[Index];
      Inc(Index);
    end;
    Capabilities[Index] := #0;
  end;
  { pfn_gscan_cfg on all but the 43430, 4345, 43454 and 43439. }
  ZeroMemory(@Gscan, SizeOf(Gscan));
  if (Station^.Chip <> ChipBcm43430) and (Station^.Chip <> ChipBcm4345) and (Station^.Chip <> ChipBcm43454) and
    (Station^.Chip <> ChipCypress43439) then
    ProbeData(Station, FeatureGscan, 'pfn_gscan_cfg', @Gscan[0], SizeOf(Gscan));
  ProbeInteger(Station, FeaturePno, 'pfn');
  { wowl is probed only where the bus supports it (SDIO with the host's
    wake: not this host). The MBSS chips: 4330, 43362. }
  if (Station^.Chip = ChipBcm4330) or (Station^.Chip = ChipBcm43362) then
    Station^.Features := Station^.Features and not (LongWord(1) shl FeatureMbss);
  ProbeInteger(Station, FeatureRsdb, 'rsdb_mode');
  ProbeInteger(Station, FeatureTdls, 'tdls_enable');
  ProbeInteger(Station, FeatureMfp, 'mfp');
  ProbeInteger(Station, FeatureDumpObss, 'dump_obss');
  ZeroMemory(@PfnMac, SizeOf(PfnMac));
  PfnMac[0] := PfnMacAddressConfigVersion;
  if GetVariable(Station^.Protocol, 'pfn_macaddr', @PfnMac[0], SizeOf(PfnMac)) = 0 then
    Enable(Station, FeatureScanRandomMac);
  ProbeInteger(Station, FeatureFirmwareSupplicant, 'sup_wpa');
  ProbeInteger(Station, FeatureScanV2, 'scan_ver');
  { brcmf_feat_wlc_version_overrides. }
  ZeroMemory(@Version, SizeOf(Version));
  if GetVariable(Station^.Protocol, 'wlc_ver', @Version[0], SizeOf(Version)) = 0 then
  begin
    Major := GetLe16(@Version[$0C]);
    for Index := 0 to High(WlcMajor) do
      { min_ver_minor is 0 in both: any minor of the major will do. }
      if Major >= WlcMajor[Index] then
        Enable(Station, WlcFeatures[Index]);
  end;
  { The chip quirks: the 43236 and the 4329. }
  if Station^.Chip = ChipBcm43236 then
    Station^.Quirks := Station^.Quirks or (1 shl QuirkAutoAuthentication)
  else if Station^.Chip = ChipBcm4329 then
    Station^.Quirks := Station^.Quirks or (1 shl QuirkNeedMpc);
end;

function ReadIoType(Station: PBroadcomStation): LongInt;
var
  Bytes: array[0..3] of Byte;
begin
  ZeroMemory(@Bytes, SizeOf(Bytes));
  Result := QueryCommand(Station^.Protocol, CommandGetVersion, @Bytes[0], 4);
  if Result = 0 then
    Station^.IoType := GetLe32(@Bytes[0]) and $FF;
end;

procedure SetDefaultJoinPreference(Station: PBroadcomStation);
var
  Preference: array[0..7] of Byte;
begin
  { brcmf_c_set_joinpref_default: RSSI_DELTA (5 GHz +8), then RSSI. }
  Preference[0] := JoinPreferenceRssiDelta;
  Preference[1] := 2;
  Preference[2] := 8;
  Preference[3] := 1;
  Preference[4] := JoinPreferenceRssi;
  Preference[5] := 2;
  Preference[6] := 0;
  Preference[7] := 0;
  SetVariable(Station^.Protocol, 'join_pref', @Preference[0], 8);
end;

function ConfigureDongle(Station: PBroadcomStation): LongInt;
var
  Pair: array[0..7] of Byte;
begin
  if Station^.PowerSave then
    Result := SetCommandInteger(Station^.Protocol, CommandSetPowerManagement, PowerManagementFast)
  else
    Result := SetCommandInteger(Station^.Protocol, CommandSetPowerManagement, PowerManagementOff);
  if Result <> 0 then
    Exit;
  { brcmf_dongle_roam. }
  if Station^.RoamOff then
    Result := SetVariableInteger(Station^.Protocol, 'bcn_timeout', BeaconTimeoutRoamOff)
  else
    Result := SetVariableInteger(Station^.Protocol, 'bcn_timeout', BeaconTimeoutRoamOn);
  if Result <> 0 then
    Exit;
  Result := SetVariableInteger(Station^.Protocol, 'roam_off', Ord(Station^.RoamOff));
  if Result <> 0 then
    Exit;
  PutLe32(@Pair[0], LongWord(RoamTriggerLevel));
  PutLe32(@Pair[4], BandAll);
  SetCommand(Station^.Protocol, CommandSetRoamTrigger, @Pair[0], 8);
  PutLe32(@Pair[0], RoamDelta);
  PutLe32(@Pair[4], BandAll);
  SetCommand(Station^.Protocol, CommandSetRoamDelta, @Pair[0], 8);
  { brcmf_cfg80211_change_iface to the station: BRCMF_C_SET_INFRA 1. }
  Result := SetCommandInteger(Station^.Protocol, CommandSetInfrastructure, 1);
  if Result <> 0 then
    Exit;
  { brcmf_configure_arp_nd_offload(ifp, true). }
  if SetVariableInteger(Station^.Protocol, 'arp_ol', ArpOffloadAgent or ArpOffloadPeerAutoReply) = 0 then
    SetVariableInteger(Station^.Protocol, 'arpoe', 1);
  SetVariableInteger(Station^.Protocol, 'ndoe', 1);
  Result := SetCommandInteger(Station^.Protocol, CommandSetFakeFragment, 1);
end;

{ --- Scans ----------------------------------------------------------------------------------------- }

function RoundUp4(Value: Integer): Integer; inline;
begin
  Result := (Value + 3) and not 3;
end;

function BuildEscanParameters(Station: PBroadcomStation; Chanspecs: PWord; Count: Integer; Ssids: PByte;
  SsidLengths: PInteger; SsidCount: Integer; Buffer: PByte; Capacity: Integer): Integer;
var
  Size, Index, Offset, ParameterLength, ListBytes, Fixed: Integer;
  Parameters: PByte;
  ScanType: LongWord;
begin
  { brcmf_run_escan's size: the escan header (version, action, sync id),
    the version 2 parameters, the channels as u32 pairs, the SSIDs. }
  Fixed := ScanParametersV2FixedBytes;
  if not HasFeature(Station^, FeatureScanV2) then
    Fixed := ScanParametersFixedBytes;
  Size := 8 + Fixed + 4 * ((Count + 1) div 2) + SsidStructBytes * SsidCount;
  if (Size > Capacity) or (Count < 0) or (SsidCount < 0) then
    Exit(-1);
  ZeroMemory(Buffer, Size);
  Parameters := Buffer + 8;
  ScanType := ScanTypeActive;
  if SsidCount = 0 then
    ScanType := ScanTypePassive;
  { brcmf_escan_prep: the broadcast BSSID, any BSS type, -1 for the
    firmware's times and probes. }
  ParameterLength := ScanParametersV2FixedBytes;
  if Count > 0 then
    Inc(ParameterLength, RoundUp4(2 * Count));
  Inc(ParameterLength, SsidStructBytes * SsidCount);
  if HasFeature(Station^, FeatureScanV2) then
  begin
    PutLe32(Buffer, EscanRequestVersionV2);
    PutLe16(Parameters, ScanParametersVersionV2);
    PutLe16(Parameters + 2, ParameterLength);
    FillMemory(Parameters + $28, 6, $FF);
    Parameters[$2E] := Dot11BssTypeAny;
    PutLe32(Parameters + $30, ScanType);
    PutLe32(Parameters + $34, $FFFFFFFF);
    PutLe32(Parameters + $38, $FFFFFFFF);
    PutLe32(Parameters + $3C, $FFFFFFFF);
    PutLe32(Parameters + $40, $FFFFFFFF);
    PutLe32(Parameters + $44, (LongWord(SsidCount) shl ScanParametersSsidShift) or
      (LongWord(Count) and ScanParametersCountMask));
    Offset := ScanParametersV2FixedBytes;
  end
  else
  begin
    { brcmf_scan_params_v2_to_v1. }
    PutLe32(Buffer, EscanRequestVersion);
    FillMemory(Parameters + $24, 6, $FF);
    Parameters[$2A] := Dot11BssTypeAny;
    Parameters[$2B] := ScanType;
    PutLe32(Parameters + $2C, $FFFFFFFF);
    PutLe32(Parameters + $30, $FFFFFFFF);
    PutLe32(Parameters + $34, $FFFFFFFF);
    PutLe32(Parameters + $38, $FFFFFFFF);
    PutLe32(Parameters + $3C, (LongWord(SsidCount) shl ScanParametersSsidShift) or
      (LongWord(Count) and ScanParametersCountMask));
    Offset := ScanParametersFixedBytes;
  end;
  for Index := 0 to Count - 1 do
    PutLe16(Parameters + Offset + 2 * Index, Chanspecs[Index]);
  if SsidCount > 0 then
  begin
    ListBytes := RoundUp4(Offset + 2 * Count);
    for Index := 0 to SsidCount - 1 do
    begin
      PutLe32(Parameters + ListBytes + SsidStructBytes * Index, LongWord(SsidLengths[Index]));
      if SsidLengths[Index] > 0 then
        MoveMemory(Parameters + ListBytes + SsidStructBytes * Index + 4, Ssids + 32 * Index, SsidLengths[Index]);
    end;
  end;
  PutLe16(Buffer + 4, EscanActionStart);
  PutLe16(Buffer + 6, EscanSyncId);
  Result := Size;
end;

function StartEscan(Station: PBroadcomStation; Chanspecs: PWord; Count: Integer; Ssids: PByte; SsidLengths: PInteger;
  SsidCount: Integer): LongInt;
var
  Buffer: array[0..DcmdMediumBytes - 1] of Byte;
  Size: Integer;
begin
  Size := BuildEscanParameters(Station, Chanspecs, Count, Ssids, SsidLengths, SsidCount, @Buffer[0],
    SizeOf(Buffer) - 8);
  if Size < 0 then
    Exit(-22);
  Result := SetVariable(Station^.Protocol, 'escan', @Buffer[0], Size);
end;

function AbortEscan(Station: PBroadcomStation): LongInt;
var
  Parameters: array[0..$4C - 1] of Byte;
begin
  { brcmf_escan_prep(NULL): the broadcast BSSID, any BSS, active, -1
    everywhere, channel_num 1 with channel_list[0] -1; sizeof the
    parameters (BRCMF_SCAN_PARAMS_V2_FIXED_SIZE or the version 1 struct,
    each with its one channel). }
  ZeroMemory(@Parameters, SizeOf(Parameters));
  if HasFeature(Station^, FeatureScanV2) then
  begin
    PutLe16(@Parameters[0], ScanParametersVersionV2);
    PutLe16(@Parameters[2], ScanParametersV2FixedBytes + 2);
    FillMemory(@Parameters[$28], 6, $FF);
    Parameters[$2E] := Dot11BssTypeAny;
    PutLe32(@Parameters[$30], ScanTypeActive);
    PutLe32(@Parameters[$34], $FFFFFFFF);
    PutLe32(@Parameters[$38], $FFFFFFFF);
    PutLe32(@Parameters[$3C], $FFFFFFFF);
    PutLe32(@Parameters[$40], $FFFFFFFF);
    PutLe32(@Parameters[$44], 1);
    PutLe16(@Parameters[$48], $FFFF);
    Result := SetCommand(Station^.Protocol, CommandScan, @Parameters[0], $4C);
  end
  else
  begin
    FillMemory(@Parameters[$24], 6, $FF);
    Parameters[$2A] := Dot11BssTypeAny;
    Parameters[$2B] := ScanTypeActive;
    PutLe32(@Parameters[$2C], $FFFFFFFF);
    PutLe32(@Parameters[$30], $FFFFFFFF);
    PutLe32(@Parameters[$34], $FFFFFFFF);
    PutLe32(@Parameters[$38], $FFFFFFFF);
    PutLe32(@Parameters[$3C], 1);
    PutLe16(@Parameters[$40], $FFFF);
    Result := SetCommand(Station^.Protocol, CommandScan, @Parameters[0], $44);
  end;
end;

{ --- Connect --------------------------------------------------------------------------------------- }

{ brcmf_parse_tlvs. }
function FindElement(Elements: PByte; Length: Integer; Id: Byte): PByte;
var
  Offset: Integer;
begin
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    if Offset + 2 + Elements[Offset + 1] > Length then
      Break;
    if Elements[Offset] = Id then
      Exit(Elements + Offset);
    Inc(Offset, 2 + Elements[Offset + 1]);
  end;
  Result := nil;
end;

{ brcmf_find_wpaie: the vendor element 00:50:F2 type 1. }
function FindWpaElement(Elements: PByte; Length: Integer): PByte;
var
  Offset: Integer;
begin
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    if Offset + 2 + Elements[Offset + 1] > Length then
      Break;
    if (Elements[Offset] = WlanEidVendor) and (Elements[Offset + 1] >= 4) and (Elements[Offset + 2] = $00) and
      (Elements[Offset + 3] = $50) and (Elements[Offset + 4] = $F2) and (Elements[Offset + 5] = 1) then
      Exit(Elements + Offset);
    Inc(Offset, 2 + Elements[Offset + 1]);
  end;
  Result := nil;
end;

function FindPmkid(Elements: PByte; Length: Integer; Pmkid: PByte): Boolean;
var
  Rsn: PByte;
  Offset, Total, Count: Integer;
begin
  Result := False;
  Rsn := FindElement(Elements, Length, WlanEidRsn);
  if Rsn = nil then
    Exit;
  Total := 2 + Rsn[1];
  { Version, group cipher, the pairwise and AKM lists, capabilities, the
    PMKID count. }
  Offset := 2 + 2 + 4;
  if Offset + 2 > Total then
    Exit;
  Count := GetLe16(Rsn + Offset);
  Inc(Offset, 2 + 4 * Count);
  if Offset + 2 > Total then
    Exit;
  Count := GetLe16(Rsn + Offset);
  Inc(Offset, 2 + 4 * Count);
  Inc(Offset, 2);
  if Offset + 2 > Total then
    Exit;
  Count := GetLe16(Rsn + Offset);
  if (Count = 0) or (Offset + 2 + 16 > Total) then
    Exit;
  MoveMemory(Pmkid, Rsn + Offset + 2, 16);
  Result := True;
end;

{ brcmf_set_key_mgmt's MFP: the RSN element's capabilities. }
procedure SetManagementProtection(Station: PBroadcomStation; const Request: TStationConnectRequest);
var
  Rsn: PByte;
  Offset, Total, Count: Integer;
  Capabilities: Word;
  Mode: LongInt;
begin
  if not HasFeature(Station^, FeatureMfp) then
    Exit;
  Rsn := FindElement(Request.Elements, Request.ElementsLength, WlanEidRsn);
  if Rsn = nil then
    Exit;
  Total := Rsn[1] + 2;
  { TLV_HDR_LEN + WPA_IE_VERSION_LEN + WPA_IE_MIN_OUI_LEN. }
  Offset := 2 + 2 + 4;
  if Offset + 2 >= Total then
    Exit;
  Count := Rsn[Offset] + (Rsn[Offset + 1] shl 8);
  Inc(Offset, 2 + Count * 4);
  if Offset + 2 >= Total then
    Exit;
  Count := Rsn[Offset] + (Rsn[Offset + 1] shl 8);
  Inc(Offset, 2 + Count * 4);
  if Offset + 2 > Total then
    Exit;
  Mode := MfpNone;
  Capabilities := Rsn[Offset] + (Rsn[Offset + 1] shl 8);
  if (Capabilities and $0040) <> 0 then
    Mode := MfpRequired
  else if (Capabilities and $0080) <> 0 then
    Mode := MfpCapable;
  SetBsscfgInteger(Station^.Protocol, 'mfp', Mode);
end;

function CipherFlag(Cipher: LongWord; out Flag: LongInt): Boolean;
begin
  Result := True;
  case Cipher of
    CipherWep40, CipherWep104: Flag := WepEnabled;
    CipherTkip: Flag := TkipEnabled;
    CipherCcmp, CipherAesCmac: Flag := AesEnabled;
  else
    Result := False;
  end;
end;

function StationConnect(Station: PBroadcomStation; const Request: TStationConnectRequest): LongInt;
var
  Join: array[0..$48 - 1] of Byte;
  Fallback: array[0..$34 - 1] of Byte;
  Element: PByte;
  ElementLength, JoinSize: Integer;
  Value, Pairwise, Group: LongInt;
  Chanspec: Word;
  SsidLength: Integer;
begin
  { wpaie: the WPA element, else the RSN element, of the request. }
  Element := FindWpaElement(Request.Elements, Request.ElementsLength);
  if Element = nil then
    Element := FindElement(Request.Elements, Request.ElementsLength, WlanEidRsn);
  ElementLength := 0;
  if Element <> nil then
    ElementLength := Element[1] + 2;
  SetVariable(Station^.Protocol, 'wpaie', Element, ElementLength);
  Station^.Connecting := True;
  if Request.Channel <> 0 then
  begin
    Station^.Channel := Request.Channel;
    Chanspec := EncodeChanspec(Station^.IoType, Request.Channel, Request.FiveGigahertz);
  end
  else
  begin
    Station^.Channel := 0;
    Chanspec := 0;
  end;
  { brcmf_set_wpa_version: RSN is WPA2 (WPA3 for SAE: the CYW firmware's
    WPA2 with SAE, or NL80211_WPA_VERSION_3). }
  if Request.Akm = 0 then
    Value := WpaAuthDisabled
  else if Request.Akm in [AkmSae, AkmFastTransitionSae] then
    Value := Wpa3AuthSaePsk
  else
    Value := Wpa2AuthPsk or Wpa2AuthUnspecified;
  Result := SetBsscfgInteger(Station^.Protocol, 'wpa_auth', Value);
  if Result <> 0 then
  begin
    Station^.Connecting := False;
    Exit;
  end;
  { brcmf_set_auth_type (brcmf_war_auth_type: AUTO is OPEN where
    BRCMF_FEAT_QUIRK_AUTO_AUTH). }
  Station^.AuthenticationType := Request.AuthenticationType;
  if (Request.AuthenticationType = AuthenticationTypeAutomatic) and
    ((Station^.Quirks and (1 shl QuirkAutoAuthentication)) <> 0) then
    Station^.AuthenticationType := AuthenticationTypeOpen;
  case Station^.AuthenticationType of
    AuthenticationTypeOpen: Value := 0;
    AuthenticationTypeSharedKey: Value := 1;
    AuthenticationTypeSae: Value := 3;
  else
    Value := 2;
  end;
  Result := SetBsscfgInteger(Station^.Protocol, 'auth', Value);
  if Result <> 0 then
  begin
    Station^.Connecting := False;
    Exit;
  end;
  { brcmf_set_wsec_mode. }
  Pairwise := 0;
  Group := 0;
  if (Request.PairwiseCipher <> 0) and not CipherFlag(Request.PairwiseCipher, Pairwise) then
  begin
    Station^.Connecting := False;
    Exit(-22);
  end;
  if (Request.GroupCipher <> 0) and not CipherFlag(Request.GroupCipher, Group) then
  begin
    Station^.Connecting := False;
    Exit(-22);
  end;
  Result := SetBsscfgInteger(Station^.Protocol, 'wsec', Pairwise or Group);
  if Result <> 0 then
  begin
    Station^.Connecting := False;
    Exit;
  end;
  Station^.PairwiseCipher := Request.PairwiseCipher;
  Station^.GroupCipher := Request.GroupCipher;
  { brcmf_set_key_mgmt. }
  Station^.IsFastTransition := False;
  if Request.Akm <> 0 then
  begin
    Result := GetVariableInteger(Station^.Protocol, 'wpa_auth', Value);
    if Result <> 0 then
    begin
      Station^.Connecting := False;
      Exit;
    end;
    if (Value and (Wpa2AuthPsk or Wpa2AuthUnspecified or Wpa2Auth1XSha256)) <> 0 then
      case Request.Akm of
        AkmIeee8021X: Value := Wpa2AuthUnspecified;
        AkmIeee8021XSha256: Value := Wpa2Auth1XSha256;
        AkmPskSha256: Value := Wpa2AuthPskSha256;
        AkmPsk: Value := Wpa2AuthPsk;
        AkmFastTransition8021X:
          begin
            Value := Wpa2AuthUnspecified or Wpa2AuthFastTransition;
            Station^.IsFastTransition := True;
          end;
        AkmFastTransitionPsk:
          begin
            Value := Wpa2AuthPsk or Wpa2AuthFastTransition;
            Station^.IsFastTransition := True;
          end;
      else
        Station^.Connecting := False;
        Exit(-22);
      end
    else if (Value and Wpa3AuthSaePsk) <> 0 then
      case Request.Akm of
        AkmSae: Value := Wpa3AuthSaePsk;
        AkmFastTransitionSae:
          begin
            Value := Wpa3AuthSaePsk or Wpa2AuthFastTransition;
            Station^.IsFastTransition := True;
          end;
      else
        Station^.Connecting := False;
        Exit(-22);
      end;
    SetManagementProtection(Station, Request);
    Result := SetBsscfgInteger(Station^.Protocol, 'wpa_auth', Value);
    if Result <> 0 then
    begin
      Station^.Connecting := False;
      Exit;
    end;
  end;
  { brcmf_set_sharedkey: WEP only (not offered). With the firmware
    supplicant there, it is turned off: the service runs the handshake. }
  if HasFeature(Station^, FeatureFirmwareSupplicant) then
    SetVariableInteger(Station^.Protocol, 'sup_wpa', 0);
  { The join (brcmf_ext_join_params_le): the SSID, the join scan (-1:
    the firmware's), the BSSID, the channel hint with the longer dwell. }
  SsidLength := Request.SsidLength;
  if SsidLength > 32 then
    SsidLength := 32;
  ZeroMemory(@Join, SizeOf(Join));
  PutLe32(@Join[0], SsidLength);
  MoveMemory(@Join[4], @Request.Ssid[0], SsidLength);
  Join[$24] := $FF;
  PutLe32(@Join[$34], $FFFFFFFF);
  if Request.HasBssid then
    MoveMemory(@Join[$38], @Request.Bssid[0], 6)
  else
    FillMemory(@Join[$38], 6, $FF);
  JoinSize := $44;
  if Station^.Channel <> 0 then
  begin
    PutLe32(@Join[$40], 1);
    PutLe16(@Join[$44], Chanspec);
    PutLe32(@Join[$2C], JoinActiveDwellMilliseconds);
    PutLe32(@Join[$30], JoinPassiveDwellMilliseconds);
    PutLe32(@Join[$28], JoinActiveDwellMilliseconds div JoinProbeIntervalMilliseconds);
    Inc(JoinSize, 2);
  end
  else
  begin
    PutLe32(@Join[$2C], $FFFFFFFF);
    PutLe32(@Join[$30], $FFFFFFFF);
    PutLe32(@Join[$28], $FFFFFFFF);
  end;
  { brcmf_set_join_pref with no BSS selection. }
  SetCommandInteger(Station^.Protocol, CommandSetAssociationPreference, BandAuto);
  SetDefaultJoinPreference(Station);
  Result := SetBsscfgVariable(Station^.Protocol, 'join', @Join[0], JoinSize);
  if Result <> 0 then
  begin
    { The join failed: BRCMF_C_SET_SSID (brcmf_join_params). }
    ZeroMemory(@Fallback, SizeOf(Fallback));
    PutLe32(@Fallback[0], SsidLength);
    MoveMemory(@Fallback[4], @Request.Ssid[0], SsidLength);
    if Request.HasBssid then
      MoveMemory(@Fallback[$24], @Request.Bssid[0], 6)
    else
      FillMemory(@Fallback[$24], 6, $FF);
    JoinSize := SsidStructBytes;
    if Station^.Channel <> 0 then
    begin
      PutLe16(@Fallback[$30], Chanspec);
      PutLe32(@Fallback[$2C], 1);
      Inc(JoinSize, $10);
    end;
    Result := SetCommand(Station^.Protocol, CommandSetSsid, @Fallback[0], JoinSize);
  end;
  if Result <> 0 then
    Station^.Connecting := False;
end;

function StationDisconnect(Station: PBroadcomStation; Reason: Word): LongInt;
var
  Value: array[0..ScbValueBytes - 1] of Byte;
begin
  Station^.Connected := False;
  Station^.Connecting := False;
  Station^.EapSuccess := False;
  Station^.AssociationSuccess := False;
  PutLe32(@Value[0], Reason);
  MoveMemory(@Value[4], @Station^.Bssid[0], 6);
  Value[10] := 0;
  Value[11] := 0;
  Result := SetCommand(Station^.Protocol, CommandDisassociate, @Value[0], SizeOf(Value));
end;

procedure StationLinkDown(Station: PBroadcomStation);
begin
  if Station^.Connected then
  begin
    Station^.Connected := False;
    { "Call WLC_DISASSOC to stop excess roaming". }
    SetCommand(Station^.Protocol, CommandDisassociate, nil, 0);
  end
  else if Station^.Connecting then
    { The layer gave up on the join: the firmware stops too. }
    SetCommand(Station^.Protocol, CommandDisassociate, nil, 0);
  Station^.Connecting := False;
  Station^.EapSuccess := False;
  Station^.AssociationSuccess := False;
end;

{ --- Keys ------------------------------------------------------------------------------------------ }

{ send_key_to_dongle (convert_key_from_CPU). }
function SendKey(Station: PBroadcomStation; const Key: TStationKey): LongInt;
var
  Bytes: array[0..WsecKeyBytes - 1] of Byte;
begin
  ZeroMemory(@Bytes, SizeOf(Bytes));
  PutLe32(@Bytes[0], Key.Index);
  PutLe32(@Bytes[4], Key.Length);
  MoveMemory(@Bytes[8], @Key.Data[0], 32);
  PutLe32(@Bytes[$70], Key.Algorithm);
  PutLe32(@Bytes[$74], Key.Flags);
  PutLe32(@Bytes[$84], Ord(Key.InitializationVectorSet));
  PutLe32(@Bytes[$8C], Key.InitializationVectorHigh);
  PutLe16(@Bytes[$90], Key.InitializationVectorLow);
  MoveMemory(@Bytes[$9C], @Key.Address[0], 6);
  Result := SetBsscfgVariable(Station^.Protocol, 'wsec_key', @Bytes[0], SizeOf(Bytes));
end;

function StationAddKey(Station: PBroadcomStation; KeyIndex: LongWord; Pairwise: Boolean; Address: PByte;
  Cipher: LongWord; Key: PByte; KeyLength: LongWord; Sequence: PByte): LongInt;
var
  Entry: ^TStationKey;
  ExtendedKey: Boolean;
  Swap: array[0..7] of Byte;
  Value, Wsec: LongInt;
begin
  if KeyIndex >= MaximumDefaultKeys then
    Exit(-22);
  if KeyLength = 0 then
    Exit(StationDeleteKey(Station, KeyIndex));
  if KeyLength > 32 then
    Exit(-22);
  ExtendedKey := (Address <> nil) and (Cipher <> CipherWep40) and (Cipher <> CipherWep104);
  Entry := @Station^.Keys[KeyIndex];
  ZeroMemory(Entry, SizeOf(Entry^));
  if ExtendedKey and ((Address[0] and 1) = 0) then
    MoveMemory(@Entry^.Address[0], Address, 6);
  Entry^.Length := KeyLength;
  Entry^.Index := KeyIndex;
  MoveMemory(@Entry^.Data[0], Key, KeyLength);
  if not ExtendedKey then
    Entry^.Flags := PrimaryKey;
  if Sequence <> nil then
  begin
    Entry^.InitializationVectorHigh := (LongWord(Sequence[5]) shl 24) or (LongWord(Sequence[4]) shl 16) or
      (LongWord(Sequence[3]) shl 8) or Sequence[2];
    Entry^.InitializationVectorLow := (Word(Sequence[1]) shl 8) or Sequence[0];
    Entry^.InitializationVectorSet := True;
  end;
  case Cipher of
    CipherWep40:
      begin
        Entry^.Algorithm := CryptoAlgorithmWep1;
        Value := WepEnabled;
      end;
    CipherWep104:
      begin
        Entry^.Algorithm := CryptoAlgorithmWep128;
        Value := WepEnabled;
      end;
    CipherTkip:
      begin
        { "Swapping RX/TX MIC key" for the station. }
        MoveMemory(@Swap[0], @Entry^.Data[24], 8);
        MoveMemory(@Entry^.Data[24], @Entry^.Data[16], 8);
        MoveMemory(@Entry^.Data[16], @Swap[0], 8);
        Entry^.Algorithm := CryptoAlgorithmTkip;
        Value := TkipEnabled;
      end;
    CipherAesCmac, CipherCcmp:
      begin
        Entry^.Algorithm := CryptoAlgorithmAesCcm;
        Value := AesEnabled;
      end;
  else
    Exit(-22);
  end;
  Result := SendKey(Station, Entry^);
  if ExtendedKey or (Result <> 0) then
    Exit;
  Result := GetVariableInteger(Station^.Protocol, 'wsec', Wsec);
  if Result <> 0 then
    Exit;
  Result := SetBsscfgInteger(Station^.Protocol, 'wsec', Wsec or Value);
end;

function StationDeleteKey(Station: PBroadcomStation; KeyIndex: LongWord): LongInt;
var
  Entry: ^TStationKey;
begin
  if KeyIndex >= MaximumDefaultKeys then
    Exit(-22);
  Entry := @Station^.Keys[KeyIndex];
  { "Ignore clearing of (never configured) key". }
  if Entry^.Algorithm = CryptoAlgorithmOff then
    Exit(-22);
  ZeroMemory(Entry, SizeOf(Entry^));
  Entry^.Index := KeyIndex;
  Entry^.Flags := PrimaryKey;
  Result := SendKey(Station, Entry^);
end;

function StationSetPowerSave(Station: PBroadcomStation; Enabled: Boolean): LongInt;
begin
  Station^.PowerSave := Enabled;
  if Enabled then
    Result := SetCommandInteger(Station^.Protocol, CommandSetPowerManagement, PowerManagementFast)
  else
    Result := SetCommandInteger(Station^.Protocol, CommandSetPowerManagement, PowerManagementOff);
end;

{ --- The CYW external SAE -------------------------------------------------------------------------- }

function StationSendAuthenticationFrame(Station: PBroadcomStation; Frame: PByte; Length: Integer; Channel: LongWord;
  Cookie: LongWord): LongInt;
var
  Parameters: array[0..ManagementFrameParametersBytes + 2048 - 1] of Byte;
  Body: Integer;
  HardwareChannel: array[0..1] of Byte;
begin
  Body := Length - WirelessHeaderBytes;
  if (Body < 0) or (Body > 2048) then
    Exit(-22);
  ZeroMemory(@Parameters, ManagementFrameParametersBytes);
  { brcmf_mf_params_le: version 0, the dwell, the body's length, the
    frame control, the channel, DA, BSSID, the packet id, the body. }
  PutLe32(@Parameters[4], ManagementAuthenticationDwellMilliseconds);
  PutLe16(@Parameters[8], Body);
  Parameters[10] := Frame[0];
  Parameters[11] := Frame[1];
  if Channel <> 0 then
    PutLe16(@Parameters[12], Channel)
  else
  begin
    ZeroMemory(@HardwareChannel, 2);
    Result := QueryCommand(Station^.Protocol, CommandGetChannel, @HardwareChannel[0], 2);
    if Result <> 0 then
      Exit;
    Parameters[12] := HardwareChannel[0];
    Parameters[13] := HardwareChannel[1];
  end;
  MoveMemory(@Parameters[14], Frame + 4, 6);
  MoveMemory(@Parameters[20], Frame + 16, 6);
  PutLe32(@Parameters[28], Cookie);
  if Body > 0 then
    MoveMemory(@Parameters[ManagementFrameParametersBytes], Frame + WirelessHeaderBytes, Body);
  Station^.ManagementTransmitId := Cookie;
  Station^.ManagementCookie := Cookie;
  Station^.ManagementAcknowledged := False;
  Station^.ManagementTransmitDone := False;
  Station^.ManagementTransmitting := True;
  Result := SetBsscfgVariable(Station^.Protocol, 'mgmt_frame', @Parameters[0], ManagementFrameParametersBytes + Body);
  if Result <> 0 then
  begin
    Station^.ManagementTransmitting := False;
    Station^.ManagementTransmitDone := True;
  end;
end;

function StationExternalAuthenticationDone(Station: PBroadcomStation; Status: Word; Bssid: PByte; Ssid: PByte;
  SsidLength: Integer; Pmkid: PByte): LongInt;
var
  Bytes: array[0..AuthenticationRequestStatusBytes - 1] of Byte;
begin
  { brcmf_auth_req_status_le: flags, peer, the SSID's length and bytes,
    the PMKID. }
  ZeroMemory(@Bytes, SizeOf(Bytes));
  if Status = StatusSuccess then
  begin
    if Pmkid <> nil then
      MoveMemory(@Bytes[2 + 6 + 4 + 32], Pmkid, 16);
    PutLe16(@Bytes[0], ExternalAuthenticationSuccess);
  end
  else
    PutLe16(@Bytes[0], ExternalAuthenticationFail);
  MoveMemory(@Bytes[2], Bssid, 6);
  if SsidLength > 32 then
    SsidLength := 32;
  if SsidLength < 0 then
    SsidLength := 0;
  PutLe32(@Bytes[8], SsidLength);
  if SsidLength > 0 then
    MoveMemory(@Bytes[12], Ssid, SsidLength);
  Result := SetVariable(Station^.Protocol, 'auth_status', @Bytes[0], SizeOf(Bytes));
end;

{ --- Events ---------------------------------------------------------------------------------------- }

{ brcmf_get_assoc_ies. }
procedure GetAssociationElements(Station: PBroadcomStation);
var
  Buffer: array[0..AssociationInformationMaximum - 1] of Byte;
  AcParameters: array[0..15] of Byte;
  RequestLength, ResponseLength: LongWord;
begin
  Station^.RequestElementsLength := 0;
  Station^.ResponseElementsLength := 0;
  ZeroMemory(@Buffer, SizeOf(Buffer));
  if GetVariable(Station^.Protocol, 'assoc_info', @Buffer[0], SizeOf(Buffer)) <> 0 then
    Exit;
  RequestLength := GetLe32(@Buffer[0]);
  ResponseLength := GetLe32(@Buffer[4]);
  if (RequestLength > ExtraBufferMaximum) or (ResponseLength > ExtraBufferMaximum) then
    Exit;
  { The firmware answers in WL_ASSOC_INFO_MAX bytes: no more is read. }
  if RequestLength > AssociationInformationMaximum then
    RequestLength := AssociationInformationMaximum;
  if ResponseLength > AssociationInformationMaximum then
    ResponseLength := AssociationInformationMaximum;
  if RequestLength > 0 then
  begin
    ZeroMemory(@Buffer, SizeOf(Buffer));
    if GetVariable(Station^.Protocol, 'assoc_req_ies', @Buffer[0], SizeOf(Buffer)) <> 0 then
      Exit;
    MoveMemory(@Station^.RequestElements[0], @Buffer[0], RequestLength);
    Station^.RequestElementsLength := RequestLength;
  end;
  if ResponseLength > 0 then
  begin
    ZeroMemory(@Buffer, SizeOf(Buffer));
    if GetVariable(Station^.Protocol, 'assoc_resp_ies', @Buffer[0], SizeOf(Buffer)) <> 0 then
      Exit;
    MoveMemory(@Station^.ResponseElements[0], @Buffer[0], ResponseLength);
    Station^.ResponseElementsLength := ResponseLength;
    { wme_ac_sta (the access classes' priorities, which the firmware's
      own queues use here: no fwsignal queueing on the host). }
    ZeroMemory(@AcParameters, SizeOf(AcParameters));
    GetVariable(Station^.Protocol, 'wme_ac_sta', @AcParameters[0], SizeOf(AcParameters));
  end;
end;

{ brcmf_bss_connect_done. }
procedure ConnectDone(Station: PBroadcomStation; Completed: Boolean);
var
  Status: Word;
begin
  if not Station^.Connecting then
    Exit;
  Station^.Connecting := False;
  if Completed then
  begin
    GetAssociationElements(Station);
    Station^.Connected := True;
    Status := StatusSuccess;
  end
  else
  begin
    Station^.EapSuccess := False;
    Station^.AssociationSuccess := False;
    Station^.RequestElementsLength := 0;
    Station^.ResponseElementsLength := 0;
    Status := StatusAuthenticationTimeout;
  end;
  if Assigned(Station^.Hooks.ConnectDone) then
    Station^.Hooks.ConnectDone(Station^.Hooks.Context, Status, @Station^.Bssid[0], @Station^.ResponseElements[0],
      Station^.ResponseElementsLength);
end;

function SameAddress(A, B: PByte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if A[Index] <> B[Index] then
      Exit(False);
  Result := True;
end;

{ brcmf_notify_connect_status for the station. }
procedure ConnectStatus(Station: PBroadcomStation; const Event: TBroadcomEvent);
var
  LinkUp, LinkDown, NoNetwork, Locally: Boolean;
  Reason: Word;
begin
  { brcmf_is_linkup (no firmware supplicant: SET_SSID's success is the
    link). }
  LinkUp := (Event.Code = EventSetSsid) and (Event.Status = EventStatusSuccess);
  if LinkUp then
    MoveMemory(@Station^.Bssid[0], @Event.Address[0], 6);
  LinkDown := (Event.Code = EventDeauthentication) or (Event.Code = EventDeauthenticationIndication) or
    (Event.Code = EventDisassociationIndication) or
    ((Event.Code = EventLink) and ((Event.Flags and EventMessageLink) = 0));
  NoNetwork := ((Event.Code = EventLink) and (Event.Status = EventStatusNoNetworks)) or
    ((Event.Code = EventSetSsid) and (Event.Status <> EventStatusSuccess)) or
    ((Event.Code = EventPskSupplicant) and (Event.Status <> EventStatusFirmwareSupplicantCompleted));
  if LinkUp then
    ConnectDone(Station, True)
  else if LinkDown then
  begin
    Station^.EapSuccess := False;
    Station^.AssociationSuccess := False;
    if Station^.Connected or Station^.Connecting then
    begin
      { Another access point's end, while connected: not ours. }
      if Station^.Connected and not SameAddress(@Station^.Bssid[0], @Event.Address[0]) then
        Exit;
      ConnectDone(Station, False);
      { brcmf_map_fw_linkdown_reason; locally generated unless the access
        point's DEAUTH_IND or DISASSOC_IND (the event code tested against
        their bits, as Linux does). }
      Reason := 0;
      if Event.Code in [EventDeauthentication, EventDeauthenticationIndication, EventDisassociationIndication] then
        Reason := Event.Reason;
      Locally := (Event.Code and (EventDeauthenticationIndication or EventDisassociationIndication)) = 0;
      if Station^.Connected then
      begin
        StationLinkDown(Station);
        if Assigned(Station^.Hooks.Disconnected) then
          Station^.Hooks.Disconnected(Station^.Hooks.Context, Reason, Locally);
      end;
      Station^.Connecting := False;
    end;
  end
  else if NoNetwork then
    ConnectDone(Station, False);
end;

{ brcmf_notify_auth_frame_rx: the access point's authentication frame
  rebuilt (the firmware gives what follows the 802.11 header). }
procedure AuthenticationFrameReceived(Station: PBroadcomStation; const Event: TBroadcomEvent);
var
  Frame: array[0..2047 + WirelessHeaderBytes] of Byte;
  FrameLength: Integer;
  Channel: LongWord;
  FiveGigahertz: Boolean;
begin
  if Event.DataLength < RxManagementDataBytes then
    Exit;
  FrameLength := Integer(Event.DataLength) - RxManagementDataBytes;
  if (FrameLength < WirelessHeaderBytes) or (FrameLength > SizeOf(Frame)) then
    Exit;
  ZeroMemory(@Frame[0], WirelessHeaderBytes);
  { IEEE80211_STYPE_AUTH, DA ours, SA the event's, BSSID the firmware's. }
  Frame[0] := $B0;
  MoveMemory(@Frame[4], @Station^.Address[0], 6);
  MoveMemory(@Frame[10], @Event.Address[0], 6);
  QueryCommand(Station^.Protocol, CommandGetBssid, @Frame[16], 6);
  MoveMemory(@Frame[WirelessHeaderBytes], Event.Data + RxManagementDataBytes + WirelessHeaderBytes,
    FrameLength - WirelessHeaderBytes);
  { The chanspec is big-endian here. }
  DecodeChanspec(Station^.IoType, (Word(Event.Data[2]) shl 8) or Event.Data[3], Channel, FiveGigahertz);
  if Assigned(Station^.Hooks.ManagementFrame) then
    Station^.Hooks.ManagementFrame(Station^.Hooks.Context, @Frame[0], FrameLength,
      ChannelFrequency(Channel, FiveGigahertz));
end;

function StationHandleEvent(Station: PBroadcomStation; const Event: TBroadcomEvent): Boolean;
begin
  Result := True;
  case Event.Code of
    EventSetSsid, EventLink, EventDeauthentication, EventDeauthenticationIndication, EventDisassociationIndication,
    EventPskSupplicant:
      ConnectStatus(Station, Event);
    EventRoam:
      { brcmf_notify_roaming_status. }
      if Event.Status = EventStatusSuccess then
      begin
        if Station^.Connected then
        begin
          GetAssociationElements(Station);
          MoveMemory(@Station^.Bssid[0], @Event.Address[0], 6);
          if Assigned(Station^.Hooks.Roamed) then
            Station^.Hooks.Roamed(Station^.Hooks.Context, @Station^.Bssid[0], @Station^.ResponseElements[0],
              Station^.ResponseElementsLength);
        end
        else
        begin
          MoveMemory(@Station^.Bssid[0], @Event.Address[0], 6);
          ConnectDone(Station, True);
        end;
      end;
    EventMicError:
      { cfg80211_michael_mic_failure: counted (TKIP's countermeasures are
        the service's, which runs no TKIP). }
      Inc(Station^.MicFailures);
    EventAssociationIndication, EventReassociationIndication:
      { The access point mode's (not used). }
      ;
  else
    Result := False;
  end;
  if Result or not Station^.CypressFirmware then
    Exit;
  Result := True;
  case Event.Code of
    CypressEventExternalAuthenticationRequest:
      { brcmf_cyw_notify_ext_auth_req. }
      if (Event.DataLength >= AuthenticationRequestStatusBytes) and Assigned(Station^.Hooks.ExternalAuthentication) then
        Station^.Hooks.ExternalAuthentication(Station^.Hooks.Context, Event.Data + 2);
    CypressEventExternalAuthenticationFrame:
      AuthenticationFrameReceived(Station, Event);
    CypressEventManagementFrameStatus, CypressEventManagementFrameOffChannel:
      { brcmf_notify_mgmt_tx_status. }
      if Station^.ManagementTransmitting and (Event.DataLength >= 4) and
        (GetLe32(Event.Data) = Station^.ManagementTransmitId) then
      begin
        if Event.Code = CypressEventManagementFrameStatus then
          Station^.ManagementAcknowledged := Event.Status = EventStatusSuccess;
        Station^.ManagementTransmitting := False;
        Station^.ManagementTransmitDone := True;
      end;
  else
    Result := False;
  end;
end;

{ --- The data path's frames ------------------------------------------------------------------------ }

function WirelessToEthernet(Frame: PByte; Length: Integer; Ethernet: PByte; Capacity: Integer;
  out Priority: Byte): Integer;
var
  HeaderLength, Payload: Integer;
  EthernetType: Word;
  Snap: Boolean;
begin
  Priority := 0;
  Result := -1;
  if (Length < WirelessHeaderBytes) or ((Frame[0] and $0C) <> $08) then
    Exit;
  { Null functions carry nothing. }
  if (Frame[0] and $40) <> 0 then
    Exit(0);
  HeaderLength := WirelessHeaderBytes;
  if (Frame[0] and $80) <> 0 then
  begin
    Priority := Frame[24] and 7;
    Inc(HeaderLength, 2);
    if (Frame[1] and $80) <> 0 then
      Inc(HeaderLength, 4);
  end;
  if Length < HeaderLength then
    Exit;
  Payload := Length - HeaderLength;
  { To the DS: address 3 is the destination, 2 the source. }
  MoveMemory(Ethernet, Frame + 16, 6);
  MoveMemory(Ethernet + 6, Frame + 10, 6);
  Snap := (Payload >= 8) and (Frame[HeaderLength] = $AA) and (Frame[HeaderLength + 1] = $AA) and
    (Frame[HeaderLength + 2] = $03) and (Frame[HeaderLength + 3] = 0) and
    (((Frame[HeaderLength + 4] = 0) and (Frame[HeaderLength + 5] = 0)) or
    ((Frame[HeaderLength + 4] = 0) and (Frame[HeaderLength + 5] = $F8)));
  if Snap then
  begin
    EthernetType := (Word(Frame[HeaderLength + 6]) shl 8) or Frame[HeaderLength + 7];
    { RFC 1042 for all but AARP and IPX, which go bridge-tunnelled. }
    if (Frame[HeaderLength + 5] = 0) and ((EthernetType = EthernetTypeAarp) or (EthernetType = EthernetTypeIpx)) then
      Snap := False;
  end;
  if Snap then
  begin
    if 14 + Payload - 8 > Capacity then
      Exit;
    Ethernet[12] := Frame[HeaderLength + 6];
    Ethernet[13] := Frame[HeaderLength + 7];
    MoveMemory(Ethernet + 14, Frame + HeaderLength + 8, Payload - 8);
    Result := 14 + Payload - 8;
  end
  else
  begin
    { An 802.3 frame with its length. }
    if 14 + Payload > Capacity then
      Exit;
    Ethernet[12] := Payload shr 8;
    Ethernet[13] := Payload and $FF;
    MoveMemory(Ethernet + 14, Frame + HeaderLength, Payload);
    Result := 14 + Payload;
  end;
end;

function EthernetToWireless(Ethernet: PByte; Length: Integer; Bssid: PByte; Protected: Boolean; Frame: PByte;
  Capacity: Integer): Integer;
var
  EthernetType: Word;
  Offset: Integer;
begin
  Result := -1;
  if Length < 14 then
    Exit;
  EthernetType := (Word(Ethernet[12]) shl 8) or Ethernet[13];
  if WirelessHeaderBytes + 8 + Length - 14 > Capacity then
    Exit;
  ZeroMemory(Frame, WirelessHeaderBytes);
  { Data from the DS: address 1 the destination, 2 the access point, 3
    the source. }
  Frame[0] := $08;
  Frame[1] := $02;
  if Protected then
    Frame[1] := Frame[1] or $40;
  MoveMemory(Frame + 4, Ethernet, 6);
  MoveMemory(Frame + 10, Bssid, 6);
  MoveMemory(Frame + 16, Ethernet + 6, 6);
  Offset := WirelessHeaderBytes;
  if EthernetType >= $0600 then
  begin
    Frame[Offset] := $AA;
    Frame[Offset + 1] := $AA;
    Frame[Offset + 2] := $03;
    Frame[Offset + 3] := 0;
    Frame[Offset + 4] := 0;
    Frame[Offset + 5] := 0;
    if (EthernetType = EthernetTypeAarp) or (EthernetType = EthernetTypeIpx) then
      Frame[Offset + 5] := $F8;
    Frame[Offset + 6] := Ethernet[12];
    Frame[Offset + 7] := Ethernet[13];
    Inc(Offset, 8);
  end;
  MoveMemory(Frame + Offset, Ethernet + 14, Length - 14);
  Result := Offset + Length - 14;
end;

end.
