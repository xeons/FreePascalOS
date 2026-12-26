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
  The interface between the 802.11 layer and the drivers of wireless
  adapters (the Intel AX210 family, the simulated radio). A driver
  describes what its hardware can do (TWirelessCapabilities), gives the
  routines below to RegisterWirelessAdapter (Wireless.Devices), and calls
  back when frames arrive, a scan ends, the radio switch moves or the
  connection is lost.

  Levels: every routine but TransmitData is called at passive level with
  the wireless lock held, and may wait (a firmware command). TransmitData
  is called from the network stack's transmit path, at dispatch level or
  below, and must not wait. The driver's callbacks may be made at
  dispatch level or below and never take the wireless lock.

  What the layer leaves to the hardware: frames are handed over as plain
  802.11 frames (header and body, no FCS); the driver protects them with
  the keys SetKey installed (CCMP, GCMP) and gives received frames
  back decrypted, saying so in TWirelessReceiveInfo. What the capability
  flags do not claim for the hardware the layer does in software: packet
  number replay checks (when the CCMP/GCMP header is left in the frame),
  BIP on group-addressed management frames, beacon protection.

  Optional routines (access point, P2P and mesh modes, remaining on a
  channel) come in TWirelessDriverExtensions, set after registering
  (SetWirelessDriverExtensions); a driver whose firmware decides the
  country (location-aware regulatory, MCC) reports it with
  WirelessRegulatoryHint (Wireless.Devices).
}
unit Wireless.Adapters;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Wireless.Definitions;

const
  MaximumBandChannels = 64;
  MaximumScanChannels = 96;
  MaximumScanSsids = 4;
  MaximumScanNeighbors = 16;
  MaximumProbeElementBytes = 256;

  { TWirelessBand.ChannelFlags (from the NVM). }
  BandChannelPassive = $01;
  BandChannelDfs = $02;
  BandChannelIndoorOnly = $04;
  BandChannelNo40 = $08;
  BandChannelNo80 = $10;
  BandChannelNo160 = $20;

  { TWirelessCapabilities.Flags: the WirelessAdapter* flags of the ABI
    (Abi.Wireless.inc), repeated here so the drivers need not use it. }
  CapabilityHighThroughput = $0100;
  CapabilityVeryHighThroughput = $0200;
  CapabilityHighEfficiency = $0400;
  CapabilityProtectedManagement = $0800;
  CapabilitySae = $1000;
  CapabilitySimulated = $0004;
  { The firmware scans 6 GHz itself from the neighbours given. }
  Capability6GhzDiscovery = $10000;
  { The hardware may scan while associated. }
  CapabilityScanWhileAssociated = $20000;
  { The driver watches the beacons (the firmware filters them) and calls
    WirelessConnectionLost; the layer does not time them itself. }
  CapabilityReportsBeaconLoss = $40000;
  { What the hardware checks on received frames itself; without these
    flags the 802.11 layer does it in software where it can: }
  { the packet numbers of received protected frames (replays dropped);
    without it the layer checks them when the CCMP/GCMP header is left
    in the frame (ReceiveSecurityHeaderPresent). }
  CapabilityReplayCheckInHardware = $80000;
  { BIP: verifying the MME of received group-addressed management frames
    and signing those sent with the IGTK; without it the layer does both
    (SetKey still gets the IGTK). }
  CapabilityManagementProtectionInHardware = $100000;
  { Beacon protection: checking beacons' MME with the BIGTK (key kind
    WirelessKeyBeaconGroup is passed to SetKey only with this flag); the
    layer does it otherwise. }
  CapabilityBeaconProtectionInHardware = $200000;
  { Modes besides the station's, for TWirelessDriverExtensions.SetMode. }
  CapabilityAccessPoint = $400000;
  CapabilityPeerToPeer = $800000;
  CapabilityMesh = $1000000;

  { TWirelessReceiveInfo.Flags. }
  ReceiveDecrypted = $01;
  { The 8-byte CCMP/GCMP header is still after the 802.11 header. }
  ReceiveSecurityHeaderPresent = $02;
  { The MIC is still at the end (8 or 16 bytes, MicBytes). }
  ReceiveMicPresent = $04;
  { The hardware found the frame could not be decrypted (no key, a bad
    MIC, a replay). }
  ReceiveDecryptFailed = $08;
  { A frame we sent, looped back by the simulator: ignore. }
  ReceiveFromScan = $10;
  { The hardware checked this frame's packet number already. }
  ReceiveReplayChecked = $20;
  { A later subframe of an A-MSDU the hardware split: it carries the
    packet number of the first, which the replay check takes again
    (mac80211's RX_FLAG_ALLOW_SAME_PN). }
  ReceiveAllowSamePacketNumber = $40;

  { TransmitData flags. }
  TransmitEapol = $01;
  { Send without protection even if a pairwise key is installed (the
    first EAPOL frames). }
  TransmitNoEncryption = $02;

  { TWirelessKey.Kind besides the ABI's 1-3: the BIGTK (key IDs 6, 7). }
  KeyKindBeaconGroup = 4;

  { TWirelessDriverExtensions.SetMode. }
  WirelessModeStation = 0;
  WirelessModeAccessPoint = 1;
  WirelessModePeerToPeerGroupOwner = 2;
  WirelessModePeerToPeerClient = 3;
  WirelessModeMesh = 4;

type
  TWirelessBand = record
    ChannelCount: Integer;
    { MHz. }
    Frequencies: array[0..MaximumBandChannels - 1] of Word;
    ChannelFlags: array[0..MaximumBandChannels - 1] of Byte;
    { Legacy rates in units of 500 kbit/s. }
    RateCount: Integer;
    Rates: array[0..11] of Byte;
  end;

  TWirelessCapabilities = record
    Flags: LongWord;
    { Indexed by band: 0 = 2.4 GHz, 1 = 5 GHz, 2 = 6 GHz. }
    Bands: array[0..2] of TWirelessBand;
    { The capability elements, whole (identifier and length first). }
    HtCapabilitiesLength: Integer;
    HtCapabilities: array[0..27] of Byte;
    VhtCapabilitiesLength: Integer;
    VhtCapabilities: array[0..13] of Byte;
    HeCapabilitiesLength: Integer;
    HeCapabilities: array[0..63] of Byte;
    He6GhzCapabilitiesLength: Integer;
    He6GhzCapabilities: array[0..4] of Byte;
    { A bit per cipher suite number the hardware does. }
    Ciphers: LongWord;
    MaximumScanSsids: Integer;
    FirmwareVersion: array[0..31] of Char;
  end;
  PWirelessCapabilities = ^TWirelessCapabilities;

  TWirelessScanNeighbor = record
    Frequency: Word;
    HasBssid: Boolean;
    Bssid: TWirelessAddress;
    HasShortSsid: Boolean;
    ShortSsid: LongWord;
    { From the reduced neighbour report: the access point sends
      unsolicited probe responses (BSS parameters bit 5), its 20 MHz
      PSD (-128: none given). }
    UnsolicitedProbe: Boolean;
    Psd: ShortInt;
  end;

  TWirelessScanRequest = record
    ChannelCount: Integer;
    Frequencies: array[0..MaximumScanChannels - 1] of Word;
    { True: only listen on that channel. }
    Passive: array[0..MaximumScanChannels - 1] of Boolean;
    SsidCount: Integer;
    SsidLengths: array[0..MaximumScanSsids - 1] of Integer;
    Ssids: array[0..MaximumScanSsids - 1, 0..31] of Char;
    { What probe requests carry after the SSID and rates (HT, VHT, HE
      capabilities, extended capabilities). }
    ProbeElementsLength: Integer;
    ProbeElements: array[0..MaximumProbeElementBytes - 1] of Byte;
    { 6 GHz access points learnt from reduced neighbour reports, for
      firmware that probes them directly. }
    NeighborCount: Integer;
    Neighbors: array[0..MaximumScanNeighbors - 1] of TWirelessScanNeighbor;
    { Milliseconds on each active and passive channel (0: the driver's
      choice). }
    ActiveDwell: Word;
    PassiveDwell: Word;
    Associated: Boolean;
  end;
  PWirelessScanRequest = ^TWirelessScanRequest;

  { What the driver needs to talk to an access point before
    authenticating: its channel and timing. }
  TWirelessJoin = record
    Bssid: TWirelessAddress;
    Frequency: LongWord;
    Band: LongWord;
    { 20 until association widens it. }
    ChannelWidth: LongWord;
    CenterFrequency: LongWord;
    BeaconInterval: Word;
    Capability: Word;
    DtimPeriod: Byte;
    { A bit per legacy rate the access point marks basic, in the order
      of the band's rates. }
    BasicRates: LongWord;
    SupportedRates: LongWord;
    { The channel mac80211 would tune to for the join: the access point's
      operating width as far as the modes both sides have allow (what
      the association settles again), and whether it is HT. }
    OperatingWidth: LongWord;
    OperatingCenter: LongWord;
    HighThroughput: Boolean;
    { The access point's elements (beacon or probe response) as the
      scan kept them; valid during the call. }
    BssElements: PByte;
    BssElementsLength: Integer;
  end;
  PWirelessJoin = ^TWirelessJoin;

  { What the association settled (after the response). }
  TWirelessAssociation = record
    Bssid: TWirelessAddress;
    AssociationId: Word;
    Capability: Word;
    Frequency: LongWord;
    Band: LongWord;
    ChannelWidth: LongWord;
    { The centre of the whole channel (MHz). }
    CenterFrequency: LongWord;
    BeaconInterval: Word;
    DtimPeriod: Byte;
    UseQos: Boolean;
    UseHt: Boolean;
    UseVht: Boolean;
    UseHe: Boolean;
    UseManagementProtection: Boolean;
    { The access point's elements (from its beacon or probe response)
      and the association response's, for what the driver programs
      from them (HE parameters, MU EDCA, BSS colour). }
    BssElements: PByte;
    BssElementsLength: Integer;
    ResponseElements: PByte;
    ResponseElementsLength: Integer;
    BasicRates: LongWord;
    SupportedRates: LongWord;
  end;
  PWirelessAssociation = ^TWirelessAssociation;

  TWirelessKey = record
    { 1 pairwise, 2 group, 3 management group (the ABI's kinds). }
    Kind: LongWord;
    KeyIndex: LongWord;
    Cipher: LongWord;
    KeyLength: LongWord;
    Flags: LongWord;
    Address: TWirelessAddress;
    ReceiveSequence: array[0..5] of Byte;
    Key: array[0..31] of Byte;
  end;
  PWirelessKey = ^TWirelessKey;

  TWirelessReceiveInfo = record
    Frequency: LongWord;
    SignalDbm: LongInt;
    Flags: LongWord;
    MicBytes: LongWord;
    { The rate it came at, in units of 100 kbit/s (0: unknown). }
    Rate: LongWord;
  end;

  TWirelessLinkInfo = record
    SignalDbm: LongInt;
    TransmitRate: LongWord;
    ReceiveRate: LongWord;
  end;

  TWirelessDriverRoutines = record
    StartScan: function(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
    StopScan: procedure(Context: Pointer);
    Join: function(Context: Pointer; const Join: TWirelessJoin): Boolean;
    Leave: procedure(Context: Pointer);
    Associated: function(Context: Pointer; const Association: TWirelessAssociation): Boolean;
    PortAuthorized: procedure(Context: Pointer; Authorized: Boolean);
    TransmitManagement: function(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
    { Dispatch level or below; must not wait. False: no room (the driver
      calls WirelessTransmitReady later). }
    TransmitData: function(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
    SetKey: function(Context: Pointer; const Key: TWirelessKey): Boolean;
    RemoveKeys: procedure(Context: Pointer);
    SetRadio: function(Context: Pointer; Enabled: Boolean): Boolean;
    SetPowerSave: procedure(Context: Pointer; Enabled: Boolean);
    { nil, or the link's signal and rates now. }
    GetLinkInfo: procedure(Context: Pointer; out Info: TWirelessLinkInfo);
    { nil, or the multicast receive filter (mac80211's
      prepare_multicast and configure_filter): the frames for these
      Count addresses (6 bytes each) are taken, or every multicast frame
      if AllMulticast. Passive level with the network lock held; must
      not wait. Without it every multicast frame is taken. }
    SetMulticastFilter: procedure(Context: Pointer; Addresses: PByte; Count: Integer; AllMulticast: Boolean);
    { nil, or the driver's counts of what it received, dropped and sent
      (WirelessGetStatistics). Any level up to dispatch; must not wait. }
    GetStatistics: procedure(Context: Pointer; out Counters: TAbiWirelessDriverCounters);
  end;

  { A FullMAC connect (cfg80211's cfg80211_connect_params): what the
    firmware needs to find, authenticate with and associate to the
    access point itself. }
  TWirelessConnectParameters = record
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    Bssid: TWirelessAddress;
    { The channel the scan saw it on (MHz; the channel hint). }
    Frequency: LongWord;
    Band: LongWord;
    { WirelessAuthentication* (open or SAE). }
    Algorithm: LongWord;
    { The AKM suite type (WirelessKeyManagement*: 00-0F-AC:n), 0 for an
      open network; the ciphers' suite types (WirelessCipher*). }
    KeyManagement: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    { The access point asks for privacy (its capability). }
    Privacy: Boolean;
    { The service's elements for the association request (the RSN
      element first); valid during the call. }
    Elements: PByte;
    ElementsLength: Integer;
    BssElements: PByte;
    BssElementsLength: Integer;
  end;
  PWirelessConnectParameters = ^TWirelessConnectParameters;

  { An access point (or a P2P group owner, or a mesh point) the driver
    beacons for: the beacon frame is a template the driver sends every
    BeaconInterval (it fills the timestamp, and the TIM if it buffers
    for stations in power save). }
  TWirelessAccessPointParameters = record
    Frequency: LongWord;
    Band: LongWord;
    ChannelWidth: LongWord;
    CenterFrequency: LongWord;
    BeaconInterval: Word;
    DtimPeriod: Byte;
    Hidden: Boolean;
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    Beacon: PByte;
    BeaconLength: Integer;
    { The offset of the TIM element in Beacon (0: none). }
    TimOffset: Integer;
  end;
  PWirelessAccessPointParameters = ^TWirelessAccessPointParameters;

  { A station associated with our access point (or a mesh peer). }
  TWirelessStationParameters = record
    Address: TWirelessAddress;
    AssociationId: Word;
    Capability: Word;
    ListenInterval: Word;
    UseQos: Boolean;
    UseHt: Boolean;
    UseVht: Boolean;
    UseHe: Boolean;
    UseManagementProtection: Boolean;
    SupportedRates: LongWord;
    { Its association request's elements (capabilities). }
    Elements: PByte;
    ElementsLength: Integer;
  end;
  PWirelessStationParameters = ^TWirelessStationParameters;

  { Optional routines, given with SetWirelessDriverExtensions after
    RegisterWirelessAdapter (a record kept apart from
    TWirelessDriverRoutines so drivers that fill that record field by
    field never leave one of these undefined). nil: not done. }
  TWirelessDriverExtensions = record
    { The interface's mode (WirelessMode*): the station's until asked;
      False if the hardware cannot. }
    SetMode: function(Context: Pointer; Mode: LongWord): Boolean;
    StartAccessPoint: function(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
    StopAccessPoint: procedure(Context: Pointer);
    { A new beacon template (elements changed, a new BIGTK MME...). }
    UpdateBeacon: function(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
    AddStation: function(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
    RemoveStation: procedure(Context: Pointer; const Address: TWirelessAddress);
    { The station's port (802.1X): data other than EAPOL may pass. }
    SetStationAuthorized: procedure(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
    { Stay on another channel for a while (P2P listen and negotiation,
      mesh peering); 0 milliseconds goes back. }
    RemainOnChannel: function(Context: Pointer; Frequency: LongWord; Milliseconds: LongWord): Boolean;
    { Tune to a channel and stay (mesh, P2P group owner before the
      beacons start). }
    SetChannel: function(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;
    { An association starts to end, as mac80211's ieee80211_set_disassoc
      tells the driver before its frame (power save off, the queues
      flushed). Deauthenticating: the layer sends a deauthentication
      right after; then come RemoveKeys and Leave. Passive level. }
    Disassociating: procedure(Context: Pointer; Deauthenticating: Boolean);
    { FullMAC (cfg80211's connect, disconnect and external_auth): the
      firmware authenticates and associates itself. With Connect set the
      layer sends no authentication, association or deauthentication
      frame: Connect starts the firmware's join after the access point
      is chosen, and the driver answers with WirelessConnectDone. For SAE
      the firmware asks for the service's authentication with
      WirelessExternalAuthenticationRequested; the service's frames go
      out by TransmitManagement, the access point's come in by
      WirelessFrameReceived, and the outcome goes to
      ExternalAuthenticationDone (Elements: the service's association
      elements, its PMKID in the RSN element). Disconnect ends the
      association (the firmware sends the frame); the firmware's own
      ends come as WirelessDisconnected, its roams as WirelessRoamed.
      Passive level. }
    Connect: function(Context: Pointer; const Parameters: TWirelessConnectParameters): Boolean;
    Disconnect: procedure(Context: Pointer; Reason: Word);
    ExternalAuthenticationDone: function(Context: Pointer; Status: Word; const Bssid: TWirelessAddress;
      Elements: PByte; ElementsLength: Integer): Boolean;
  end;
  PWirelessDriverExtensions = ^TWirelessDriverExtensions;

  { A driver's capture of its data path (WirelessCapture): Action
    WirelessCapture*; for a read the capture file into Buffer (Capacity
    bytes), the bytes written; otherwise 0, or below 0 on failure.
    Passive level. }
  TWirelessCaptureRoutine = function(Context: Pointer; Action: LongWord; Buffer: PByte; Capacity: Integer): Integer;

{ The index of a band (0, 1, 2) for Band24Gigahertz etc.; -1 for none. }
function BandIndex(Band: LongWord): Integer;

implementation

function BandIndex(Band: LongWord): Integer;
begin
  case Band of
    Band24Gigahertz: Result := 0;
    Band5Gigahertz: Result := 1;
    Band6Gigahertz: Result := 2;
  else
    Result := -1;
  end;
end;

end.
