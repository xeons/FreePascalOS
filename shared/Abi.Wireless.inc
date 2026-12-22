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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Wireless (802.11) adapters: the requests of CallWirelessRequest and the
  events of CallReadWirelessEvent (kernel/wireless, Processes.WirelessCalls).
  Included at the end of Abi.SystemCalls.inc.

  The kernel's 802.11 layer finds networks, joins them, carries the
  authentication, association and EAPOL frames, and turns 802.11 data
  frames into Ethernet frames for the network stack: each adapter is
  also a network interface (wlan0, wlan1, ...). What needs secrets - the
  4-way handshake, SAE, OWE - is done in user mode by the wireless
  service, which tells the kernel which network to join, hands it the
  frames to send and the keys to install, and reads the events.

  Reading the adapters, their status, the networks found and the
  regulatory rules is for anyone; everything else is for root. Records
  that may grow start with their Size (0 is taken as the current size).
}

const
  { CallWirelessRequest operations: (Operation, AdapterIndex, Address,
    Length, Argument). }
  { Address: an array of TAbiWirelessAdapter, Length of them; returns how
    many adapters there are. }
  WirelessListAdapters = 1;
  { Address: a TAbiWirelessStatus. }
  WirelessGetStatus = 2;
  { Address: a TAbiWirelessScanRequest, or 0 for every channel and no
    SSID. ErrorBusy while a scan or a join runs; ErrorNoDevice with the
    radio off. }
  WirelessStartScan = 3;
  { Address: an array of TAbiWirelessNetwork, Length of them; returns how
    many networks the adapter knows (heard in the last 90 seconds). }
  WirelessListNetworks = 4;
  { Address: a TAbiWirelessConnect. Starts joining: the kernel picks the
    best access point of the SSID (or the BSSID given) that offers the
    key management asked for, authenticates (open system; for SAE it
    raises WirelessEventAuthenticationNeeded and waits for the service's
    frames) and associates. }
  WirelessConnect = 5;
  { Address: a TAbiWirelessAuthentication to send (SAE commit, confirm). }
  WirelessSendAuthentication = 6;
  { Argument: 0 when the external authentication (SAE) succeeded, else
    the status code that ends it. Address, Length: elements for the
    association request in place of the connect's (or 0). }
  WirelessFinishAuthentication = 7;
  { Address, Length: an EAPOL frame (from its version byte on) to send to
    the access point. }
  WirelessSendEapol = 8;
  { Address: a TAbiWirelessKey to install. }
  WirelessSetKey = 9;
  { Argument: 1 when the port is authorized (the handshake is done; the
    network interface's link comes up), 0 when it is not. }
  WirelessAuthorizePort = 10;
  { Argument: the reason code sent in the deauthentication (0: 3,
    "leaving"). }
  WirelessDisconnect = 11;
  { Argument: 1 to turn the radio on, 0 to turn it off (soft block). }
  WirelessSetRadio = 12;
  { Address: two upper-case letters (an ISO 3166 country, "00" for the
    world rules) the user chose; for every adapter. }
  WirelessSetCountry = 13;
  { Returns an event handle signaled while the adapter's event queue
    holds events (AdapterIndex WirelessSimulatorQueue: the simulator's). }
  WirelessWatchEvents = 14;
  { Argument: WirelessOption* flags to turn on; Length: those to turn off. }
  WirelessSetOptions = 15;
  { The simulated radio (boot option simradio): Address: a
    TAbiSimulatedAccessPoint; returns its number. }
  WirelessSimulatorAddAccessPoint = 16;
  { Argument: the access point's number. }
  WirelessSimulatorRemoveAccessPoint = 17;
  { Argument: the access point's number; Address, Length: a whole 802.11
    frame it sends (the radio protects data frames with its keys). }
  WirelessSimulatorTransmit = 18;
  { Argument: the access point's number; Address: a TAbiWirelessKey (its
    Address the station's, or zeros for the group key). }
  WirelessSimulatorSetKey = 19;
  { Argument: the access point's number; Length: its signal in dBm plus
    256 (as the station hears it). }
  WirelessSimulatorSetSignal = 20;
  { Address: a TAbiWirelessRegulatory: the rules in force. }
  WirelessGetRegulatory = 21;
  { The simulated radios: Argument: the radio (0, 1...); Address: two
    letters, reported as the firmware's location-aware regulatory
    would (WirelessRegulatoryHint). }
  WirelessSimulatorRegulatoryHint = 22;
  { Access point mode (a hotspot; the adapter needs
    WirelessAdapterAccessPoint). Address: a TAbiWirelessAccessPoint.
    Ends any connection of the adapter as a station. }
  WirelessStartAccessPoint = 23;
  WirelessStopAccessPoint = 24;
  { Address: an array of TAbiWirelessStation, Length of them; returns
    how many stations are associated. }
  WirelessListStations = 25;
  { Address: the station's address (6 bytes); Argument: 1 to authorize
    its port (its handshake is done), 0 not. }
  WirelessAuthorizeStation = 26;
  { Address: the station's address; Argument: the reason code. }
  WirelessDisconnectStation = 27;
  { Address, Length: the station's address (6 bytes) then an EAPOL frame
    for it. }
  WirelessSendStationEapol = 28;
  { Address: a TAbiWirelessStatistics: where the adapter's frames went
    (for anyone). }
  WirelessGetStatistics = 29;
  { Argument: WirelessCapture*: the driver's capture of its data path for
    debugging (the Intel driver: IntelWireless.Capture) started (emptied
    first), stopped, or read: Address/Length a buffer for the capture
    file; the bytes written. Not every driver has one. Root only. }
  WirelessCapture = 30;
  WirelessCaptureStop = 0;
  WirelessCaptureStart = 1;
  WirelessCaptureRead = 2;

  { TAbiWirelessStatistics.Flags: the driver keeps its counters
    (TAbiWirelessStatistics.Driver filled). }
  WirelessStatisticsDriver = $01;

  { AdapterIndex of CallReadWirelessEvent and WirelessWatchEvents: the
    frames the simulated access points receive. }
  WirelessSimulatorQueue = $FFFF;

  { TAbiWirelessAdapter.Flags. }
  WirelessAdapterRadioOn = $0001;
  { The hardware switch (or the firmware) keeps the radio off. }
  WirelessAdapterHardwareBlocked = $0002;
  WirelessAdapterSimulated = $0004;
  Wireless24Gigahertz = $0010;
  Wireless5Gigahertz = $0020;
  Wireless6Gigahertz = $0040;
  WirelessAdapterHighThroughput = $0100;
  WirelessAdapterVeryHighThroughput = $0200;
  WirelessAdapterHighEfficiency = $0400;
  WirelessAdapterProtectedManagement = $0800;
  WirelessAdapterSae = $1000;
  { The adapter can be an access point (a hotspot). }
  WirelessAdapterAccessPoint = $400000;
  { The adapter can be a mesh point (802.11s; WirelessAccessPointMesh). }
  WirelessAdapterMesh = $1000000;
  { The firmware failed; the driver gave up (see the boot log). }
  WirelessAdapterFailed = $8000;

  { TAbiWirelessStatus.State, TAbiWirelessAdapter.State. }
  WirelessStateIdle = 0;
  WirelessStateScanning = 1;
  WirelessStateAuthenticating = 2;
  WirelessStateAssociating = 3;
  { Associated; the port is not yet authorized (the handshake runs). }
  WirelessStateAssociated = 4;
  WirelessStateConnected = 5;
  WirelessStateRadioOff = 6;
  { An access point (hotspot): Ssid, Frequency... are its own. }
  WirelessStateAccessPoint = 7;
  { A mesh point: Ssid is the Mesh ID, the peers are the stations. }
  WirelessStateMesh = 8;

  { Standards (TAbiWirelessStatus.Standard, TAbiWirelessNetwork.Standard):
    802.11a/b/g, n (Wi-Fi 4), ac (Wi-Fi 5), ax (Wi-Fi 6). }
  WirelessStandardLegacy = 0;
  WirelessStandardN = 4;
  WirelessStandardAc = 5;
  WirelessStandardAx = 6;

  { Authentication algorithms. }
  WirelessAuthenticationOpen = 0;
  WirelessAuthenticationSharedKey = 1;
  WirelessAuthenticationFastTransition = 2;
  WirelessAuthenticationSae = 3;

  { Key management: the RSN AKM suite numbers 00-0F-AC:n (masks have bit
    n for each). }
  WirelessKeyManagement8021X = 1;
  WirelessKeyManagementPsk = 2;
  WirelessKeyManagement8021XSha256 = 5;
  WirelessKeyManagementPskSha256 = 6;
  WirelessKeyManagementSae = 8;
  WirelessKeyManagement8021XSuiteB192 = 12;
  WirelessKeyManagementOwe = 18;
  WirelessKeyManagementSaeExt = 24;

  { Ciphers: the RSN cipher suite numbers 00-0F-AC:n (masks have bit n). }
  WirelessCipherWep40 = 1;
  WirelessCipherTkip = 2;
  WirelessCipherCcmp128 = 4;
  WirelessCipherWep104 = 5;
  WirelessCipherBipCmac128 = 6;
  WirelessCipherGroupNotAllowed = 7;
  WirelessCipherGcmp128 = 8;
  WirelessCipherGcmp256 = 9;
  WirelessCipherCcmp256 = 10;
  WirelessCipherBipGmac128 = 11;
  WirelessCipherBipGmac256 = 12;
  WirelessCipherBipCmac256 = 13;

  { TAbiWirelessNetwork.Flags. }
  WirelessNetworkPrivacy = $0001;
  WirelessNetworkRsn = $0002;
  { Only a WPA (version 1) element: not joined. }
  WirelessNetworkWpaOnly = $0004;
  WirelessNetworkHidden = $0008;
  WirelessNetworkManagementRequired = $0010;
  WirelessNetworkManagementCapable = $0020;
  { The RSN extension says SAE hash-to-element. }
  WirelessNetworkSaeHashToElement = $0040;
  WirelessNetworkSaeHashToElementOnly = $0080;
  { An OWE transition element names the open network's partner. }
  WirelessNetworkOweTransition = $0100;
  { Learnt from a reduced neighbour report (6 GHz), not yet heard. }
  WirelessNetworkFromNeighborReport = $0200;
  WirelessNetworkCurrent = $0400;

  { TAbiWirelessConnect.Flags. }
  WirelessConnectRequireManagementProtection = $0001;
  WirelessConnectManagementProtection = $0002;
  { Probe for the SSID by name (a hidden network). }
  WirelessConnectHidden = $0004;
  { Stay on the access point chosen (no roaming). }
  WirelessConnectNoRoaming = $0008;
  { The network does fast BSS transition (802.11r): moving to another
    access point of the mobility domain authenticates with FT (algorithm
    2, carried for the service like SAE: WirelessEventAuthenticationNeeded
    with Status 2) and reassociates with the service's elements; no 4-way
    handshake follows. }
  WirelessConnectFastTransition = $0010;

  { TAbiWirelessKey.Kind. }
  WirelessKeyPairwise = 1;
  WirelessKeyGroup = 2;
  WirelessKeyManagementGroup = 3;
  { The BIGTK (beacon protection, key IDs 6 and 7). }
  WirelessKeyBeaconGroup = 4;
  { TAbiWirelessKey.Flags. }
  WirelessKeyDefaultTransmit = $0001;

  { TAbiWirelessStatus.Protection. }
  WirelessProtectionManagementFrames = $0001;
  WirelessProtectionBeacons = $0002;
  { The 802.11 layer checks packet numbers / BIP itself (the hardware
    does not). }
  WirelessProtectionSoftwareReplayCheck = $0004;
  WirelessProtectionSoftwareBip = $0008;

  { Options (WirelessSetOptions, TAbiWirelessStatus.Options). }
  WirelessOptionPowerSave = $0001;
  WirelessOptionRoaming = $0002;
  WirelessOptionBackgroundScan = $0004;

  { Events (TAbiWirelessEvent.Kind). }
  { Status: 0, or 1 if the scan was stopped. }
  WirelessEventScanDone = 1;
  { Bssid, Frequency: the access point chosen; Data: its elements;
    Status: the algorithm (3 SAE, 2 FT when roaming in a mobility
    domain). The service runs it (WirelessSendAuthentication) and ends
    with WirelessFinishAuthentication. }
  WirelessEventAuthenticationNeeded = 2;
  { Data: an authentication frame's body from the access point
    (algorithm, sequence, status, then the rest). }
  WirelessEventAuthenticationFrame = 3;
  { Associated: Bssid, Frequency; Status: the status code (0); Data:
    three 16-bit lengths (least significant byte first), then the
    association request's elements, the response's and the access
    point's (from its beacon or probe response) - the RSN element the
    4-way handshake compares, OWE's Diffie-Hellman parameter. }
  WirelessEventAssociated = 4;
  { Joining failed: Status: the status code (or WirelessStatusTimedOut);
    Flags: WirelessFailed*. }
  WirelessEventConnectFailed = 5;
  { Status: the reason code; Flags: WirelessDisconnect*. }
  WirelessEventDisconnected = 6;
  { Data: an EAPOL frame from Bssid (its version byte on). }
  WirelessEventEapol = 7;
  { The kernel moves to a better access point of the same network,
    Bssid; an Associated event (or ConnectFailed) follows. Flags:
    WirelessRoamOnSignal or WirelessRoamOnBeaconLoss. }
  WirelessEventRoaming = 8;
  { Flags: the adapter's flags (radio on, hardware blocked). }
  WirelessEventRadioChanged = 9;
  { Status: 1 when the port became authorized (link up), 0 when not. }
  WirelessEventLinkChanged = 10;
  { The simulator's queue: Status: the access point's number; Data: a
    whole 802.11 frame it received; Flags: WirelessFrameProtected if
    the station's radio protected it (with keys that match). }
  WirelessEventSimulatorFrame = 11;
  { The firmware's location-aware regulatory named a country: Status:
    the source now in force (WirelessCountryFrom*); Data: the two
    letters the firmware gave. }
  WirelessEventRegulatoryChanged = 12;
  { Access point mode: Bssid: the station; Data: its (re)association
    request's elements. The service runs the 4-way handshake (and gets
    the station's EAPOL frames as WirelessEventEapol with Bssid the
    station; SAE frames as WirelessEventAuthenticationFrame). }
  WirelessEventStationAssociated = 13;
  { Bssid: the station; Status: the reason. }
  WirelessEventStationLeft = 14;

  WirelessFailedAuthentication = 1;
  WirelessFailedAssociation = 2;
  WirelessFailedNoNetwork = 3;
  { The adapter or its driver failed (a firmware error): nothing the
    network refused; it may be tried again once the adapter is back. }
  WirelessFailedAdapter = 4;
  WirelessDisconnectLocal = $0001;
  WirelessDisconnectBeaconLoss = $0002;
  WirelessRoamOnSignal = $0001;
  WirelessRoamOnBeaconLoss = $0002;
  WirelessFrameProtected = $0001;
  { A status of ours: nobody answered. }
  WirelessStatusTimedOut = $10000;

  WirelessSsidCapacity = 32;
  WirelessElementsCapacity = 1024;
  WirelessConnectElementsCapacity = 512;
  WirelessAuthenticationBodyCapacity = 1024;
  WirelessEventDataCapacity = 2400;
  WirelessMaximumScanChannels = 64;
  WirelessMaximumScanSsids = 4;
  WirelessMaximumKeyBytes = 32;
  WirelessRegulatoryMaximumRules = 12;

  { TAbiWirelessRegulatoryRule.Flags. }
  WirelessRuleNoOutdoor = $01;
  WirelessRuleDfs = $02;
  WirelessRuleNoInitiatingRadiation = $04;
  WirelessRuleNoOfdm = $08;
  WirelessRuleIndoorOnly = $10;
  WirelessRuleAutoBandwidth = $20;
  { TAbiWirelessRegulatory.Source. }
  WirelessCountryFromWorld = 0;
  WirelessCountryFromUser = 1;
  WirelessCountryFromAccessPoint = 2;
  WirelessCountryFromFirmware = 3;

  { TAbiWirelessAccessPoint.Flags. }
  WirelessAccessPointHidden = $0001;
  { SAE: authentication frames go to the service. }
  WirelessAccessPointSae = $0002;
  WirelessAccessPointManagementProtection = $0004;
  { WirelessStartAccessPoint makes a mesh point (802.11s) instead: Ssid
    is the Mesh ID; open peering with the mesh points of that ID heard
    (no AMPE), data to the peers one hop away and group frames
    forwarded through the mesh. }
  WirelessAccessPointMesh = $0008;
  { TAbiWirelessStation.Flags. }
  WirelessStationAuthorized = $0001;

  { The bytes of TAbiWirelessEvent before Data. }
  WirelessEventHeaderBytes = 36;

type
  TAbiWirelessAdapter = record
    Size: LongWord;
    Index: LongWord;
    Flags: LongWord;
    { WirelessState*. }
    State: LongWord;
    InterfaceName: array[0..15] of Char;
    Description: array[0..47] of Char;
    Address: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    { The firmware's version ("89.xxxxxxxx.0") or empty. }
    FirmwareVersion: array[0..31] of Char;
  end;
  PAbiWirelessAdapter = ^TAbiWirelessAdapter;

  TAbiWirelessStatus = record
    Size: LongWord;
    State: LongWord;
    { The adapter's flags. }
    Flags: LongWord;
    SsidLength: LongWord;
    Ssid: array[0..WirelessSsidCapacity - 1] of Char;
    Bssid: array[0..5] of Byte;
    { The regulatory domain in force. }
    Country: array[0..1] of Char;
    { MHz, the channel number and its band (2, 5 or 6 GHz). }
    Frequency: LongWord;
    Channel: LongWord;
    Band: LongWord;
    { MHz: 20, 40, 80, 160. }
    ChannelWidth: LongWord;
    SignalDbm: LongInt;
    { WirelessStandard*. }
    Standard: LongWord;
    { In units of 100 kbit/s. }
    TransmitRate: LongWord;
    ReceiveRate: LongWord;
    KeyManagement: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    Options: LongWord;
    { Milliseconds since the port was authorized. }
    ConnectedMilliseconds: QWord;
    Roams: LongWord;
    BeaconsLost: LongWord;
    FramesReceived: QWord;
    FramesSent: QWord;
    DecryptFailures: QWord;
    { Protected frames dropped as replays (packet number not above the
      last), group-addressed management frames whose MME was missing or
      did not check, beacons whose MME did not check (beacon
      protection). }
    ReplaysDropped: QWord;
    ManagementMicFailures: QWord;
    BeaconMicFailures: QWord;
    { WirelessProtection*. }
    Protection: LongWord;
    { WirelessCountryFrom*: where Country comes from. }
    CountrySource: LongWord;
  end;
  PAbiWirelessStatus = ^TAbiWirelessStatus;

  TAbiWirelessScanRequest = record
    Size: LongWord;
    ChannelCount: LongWord;
    { MHz. }
    Frequencies: array[0..WirelessMaximumScanChannels - 1] of LongWord;
    SsidCount: LongWord;
    SsidLengths: array[0..WirelessMaximumScanSsids - 1] of LongWord;
    Ssids: array[0..WirelessMaximumScanSsids * WirelessSsidCapacity - 1] of Char;
    Flags: LongWord;
  end;
  PAbiWirelessScanRequest = ^TAbiWirelessScanRequest;

  TAbiWirelessNetwork = record
    Size: LongWord;
    Flags: LongWord;
    Bssid: array[0..5] of Byte;
    Capability: Word;
    SsidLength: LongWord;
    Ssid: array[0..WirelessSsidCapacity - 1] of Char;
    Frequency: LongWord;
    Channel: LongWord;
    Band: LongWord;
    ChannelWidth: LongWord;
    SignalDbm: LongInt;
    Standard: LongWord;
    BeaconInterval: LongWord;
    { A bit per AKM suite and cipher (WirelessKeyManagement*,
      WirelessCipher*). }
    KeyManagement: LongWord;
    PairwiseCiphers: LongWord;
    GroupCipher: LongWord;
    ManagementGroupCipher: LongWord;
    RsnCapabilities: LongWord;
    { The highest rate it offers, in units of 100 kbit/s. }
    MaximumRate: LongWord;
    AgeMilliseconds: LongWord;
    ElementsLength: LongWord;
    Elements: array[0..WirelessElementsCapacity - 1] of Byte;
  end;
  PAbiWirelessNetwork = ^TAbiWirelessNetwork;

  TAbiWirelessConnect = record
    Size: LongWord;
    Flags: LongWord;
    SsidLength: LongWord;
    Ssid: array[0..WirelessSsidCapacity - 1] of Char;
    { Zeros: any access point of the SSID. }
    Bssid: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    { WirelessAuthentication*. }
    Algorithm: LongWord;
    { The AKM the service will run (WirelessKeyManagement*), 0 for an
      open network; only access points offering it are taken. }
    KeyManagement: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    { Elements for the association request: the RSN element, the RSN
      extension, OWE's Diffie-Hellman parameter... }
    ElementsLength: LongWord;
    Elements: array[0..WirelessConnectElementsCapacity - 1] of Byte;
  end;
  PAbiWirelessConnect = ^TAbiWirelessConnect;

  TAbiWirelessAuthentication = record
    Bssid: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    Algorithm: LongWord;
    Sequence: LongWord;
    Status: LongWord;
    BodyLength: LongWord;
    { What follows algorithm, sequence and status. }
    Body: array[0..WirelessAuthenticationBodyCapacity - 1] of Byte;
  end;
  PAbiWirelessAuthentication = ^TAbiWirelessAuthentication;

  TAbiWirelessKey = record
    { WirelessKey*. }
    Kind: LongWord;
    KeyIndex: LongWord;
    { WirelessCipher*. }
    Cipher: LongWord;
    KeyLength: LongWord;
    Flags: LongWord;
    { The peer of a pairwise key. }
    Address: array[0..5] of Byte;
    { The receive sequence counter (packet number), least significant
      byte first. }
    ReceiveSequence: array[0..5] of Byte;
    Key: array[0..WirelessMaximumKeyBytes - 1] of Byte;
  end;
  PAbiWirelessKey = ^TAbiWirelessKey;

  TAbiSimulatedAccessPoint = record
    Bssid: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    Frequency: LongWord;
    SignalDbm: LongInt;
    Flags: LongWord;
  end;
  PAbiSimulatedAccessPoint = ^TAbiSimulatedAccessPoint;

  TAbiWirelessAccessPoint = record
    Size: LongWord;
    { WirelessAccessPoint* flags. }
    Flags: LongWord;
    SsidLength: LongWord;
    Ssid: array[0..WirelessSsidCapacity - 1] of Char;
    { MHz. }
    Frequency: LongWord;
    { TU; 0: 100. }
    BeaconInterval: LongWord;
    { The key management offered (0: open) for the stations' RSNE. }
    KeyManagement: LongWord;
    { Elements for beacons and probe responses after the kernel's: the
      RSNE, the RSN extension... }
    ElementsLength: LongWord;
    Elements: array[0..WirelessConnectElementsCapacity - 1] of Byte;
  end;
  PAbiWirelessAccessPoint = ^TAbiWirelessAccessPoint;

  TAbiWirelessStation = record
    Address: array[0..5] of Byte;
    AssociationId: Word;
    { WirelessStation* flags. }
    Flags: LongWord;
    SignalDbm: LongInt;
    ConnectedMilliseconds: QWord;
  end;
  PAbiWirelessStation = ^TAbiWirelessStation;

  TAbiWirelessRegulatoryRule = record
    { kHz. }
    StartFrequency: LongWord;
    EndFrequency: LongWord;
    MaximumBandwidth: LongWord;
    { mBm (dBm times 100). }
    MaximumPower: LongWord;
    { WirelessRule*. }
    Flags: LongWord;
  end;

  TAbiWirelessRegulatory = record
    Country: array[0..1] of Char;
    { WirelessCountryFrom*. }
    Source: Word;
    RuleCount: LongWord;
    Rules: array[0..WirelessRegulatoryMaximumRules - 1] of TAbiWirelessRegulatoryRule;
  end;
  PAbiWirelessRegulatory = ^TAbiWirelessRegulatory;

  TAbiWirelessEvent = record
    Kind: LongWord;
    AdapterIndex: LongWord;
    Status: LongWord;
    Flags: LongWord;
    Frequency: LongWord;
    SignalDbm: LongInt;
    Bssid: array[0..5] of Byte;
    Reserved: array[0..1] of Byte;
    DataLength: LongWord;
    Data: array[0..WirelessEventDataCapacity - 1] of Byte;
  end;
  PAbiWirelessEvent = ^TAbiWirelessEvent;

  { The 802.11 layer's data path (station). }
  TAbiWirelessLayerCounters = record
    { Data frames handed to the network stack as Ethernet frames (an
      A-MSDU counts once), EAPOL frames queued for the service. }
    DataReceived: QWord;
    EapolReceived: QWord;
    { Data frames dropped: from another BSS (address 2 not the access
      point), before the data path opened or the port was authorized,
      protected but not decrypted (or the hardware's failure), replays
      (the packet number not above the last of its counter), nothing in
      them to hand on (a header or LLC/SNAP that did not parse). }
    DataNotFromAccessPoint: QWord;
    DataBeforePort: QWord;
    DecryptFailures: QWord;
    ReplaysDropped: QWord;
    DataUnparsed: QWord;
    { The stack's Ethernet frames: to unicast and to group addresses
      handed to the driver, refused by it (no room, retried later),
      dropped (no connection, a frame that does not fit). }
    UnicastSent: QWord;
    GroupSent: QWord;
    SendRefused: QWord;
    SendDropped: QWord;
    { Dropped as mac80211 drops them: unprotected data once there is a
      key for it, EAPOL to another address; fragments put together into
      whole frames, and fragments refused (group-addressed, out of step,
      mixed keys, too long). }
    DataUnprotected: QWord;
    EapolNotForUs: QWord;
    FragmentsReassembled: QWord;
    FragmentsDropped: QWord;
  end;

  { What the driver saw (WirelessStatisticsDriver). }
  TAbiWirelessDriverCounters = record
    { Frames the hardware received with a good CRC, by kind. }
    ReceivedUnicastData: QWord;
    ReceivedGroupData: QWord;
    ReceivedManagement: QWord;
    ReceivedOther: QWord;
    { Dropped by the driver: a bad CRC or a receive overrun, a
      descriptor or header that does not add up, a bad MIC, an unknown
      security status inside an aggregate, a retry of a frame taken
      already (duplicate). }
    DroppedBadCrc: QWord;
    DroppedMalformed: QWord;
    DroppedBadMic: QWord;
    DroppedUnknownSecurity: QWord;
    DroppedDuplicate: QWord;
    { Protected frames the hardware did not decrypt (no key yet, a
      cipher the driver does not offer): passed on, the layer drops
      them. Frames the firmware flagged as replays (counted only, as
      iwlwifi). A-MSDU subframes (the hardware splits them). }
    NotDecrypted: QWord;
    ReplayFlagged: QWord;
    AmsduSubframes: QWord;
    { Receive reordering (block-ack sessions): frames that went through
      a session, held now, dropped as old or duplicate by it, handed on
      by the firmware's frame release (its reorder timer: a hole given
      up on), by a block-ack request's release, all at once when the
      pool was full. }
    ReorderFrames: QWord;
    ReorderHeld: QWord;
    ReorderDropped: QWord;
    ReorderReleases: QWord;
    ReorderBarReleases: QWord;
    ReorderOverflows: QWord;
    { Transmit: data frames handed to the hardware, refused (the queue
      full, retried later), dropped (no data queue); frames sent alone:
      acknowledged, failed (after the retries), the status of the last
      failure (TX_STATUS_*); aggregates: the frames sent and acknowledged
      by the block-ack notifications. Management frames sent and
      failed. }
    TransmitData: QWord;
    TransmitQueueFull: QWord;
    TransmitNoQueue: QWord;
    TransmitAcknowledged: QWord;
    TransmitFailed: QWord;
    TransmitLastFailure: QWord;
    AggregateFrames: QWord;
    AggregateAcknowledged: QWord;
    ManagementSent: QWord;
    ManagementFailed: QWord;
    { Commands the firmware refused (its error notification). }
    CommandErrors: QWord;
    { The hardware's multicast filter: times it was given to the
      firmware, the group addresses in the last one, 1 when the last
      one passed every group (the stack asked for all, gave more than
      the firmware holds, or had given none yet). }
    MulticastFilterSent: QWord;
    MulticastFilterEntries: QWord;
    MulticastFilterPassAll: QWord;
  end;

  TAbiWirelessStatistics = record
    Size: LongWord;
    { WirelessStatistics*. }
    Flags: LongWord;
    Layer: TAbiWirelessLayerCounters;
    Driver: TAbiWirelessDriverCounters;
    { ARP on the adapter's network interface. }
    Arp: TAbiArpCounters;
    { IPv6 Neighbor Discovery, MLD and the multicast filter on it. }
    Neighbors: TAbiNeighborDiscoveryCounters;
  end;
  PAbiWirelessStatistics = ^TAbiWirelessStatistics;
