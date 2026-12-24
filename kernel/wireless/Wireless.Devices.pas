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
  Wireless adapters as the 802.11 layer keeps them: the record of each
  (TWirelessDevice), registering one (which also makes it a network
  adapter, wlan0...), the callbacks drivers make, and the data path.

  Data path. The network stack sends Ethernet frames; while the port is
  authorized each becomes a QoS data frame to the access point
  (Wireless.Frames) and goes to the driver's TransmitData; before that
  only EAPOL frames go, sent by the wireless service. Received data
  frames from the access point become Ethernet frames for the stack
  right in the driver's callback (dispatch level), each subframe of an
  A-MSDU too; EAPOL frames and everything that is not data go to the
  wireless thread's queue instead, which handles them under the wireless
  lock (Wireless.Connection).

  The wireless lock (a mutex, WirelessLock) guards the connection state,
  the BSS tables and the driver's routines; the data path never takes
  it, reading the few fields it needs (the access point's address, the
  port's state) as they are, and using spin locks of its own.
}
unit Wireless.Devices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Kernel.Mutex,
  Io.NetworkAdapters,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.EventQueues,
  Wireless.BssTable,
  Wireless.Replay,
  Wireless.Defragment,
  Wireless.ManagementProtection;

const
  MaximumWirelessDevices = 4;
  MaximumApStations = 16;
  ReceiveQueueCapacity = 64;

  { TWirelessDevice.Pending (driver notifications for the thread). }
  PendingScanDone = $01;
  PendingScanAborted = $02;
  PendingConnectionLost = $04;
  PendingRadioChanged = $08;
  PendingFirmwareFailed = $10;
  { The driver restarted the firmware after its failure. }
  PendingFirmwareRecovered = $40;
  PendingRegulatoryHint = $20;

type
  { A station of our access point (Wireless.AccessPoint). }
  TApStation = record
    InUse: Boolean;
    Address: TWirelessAddress;
    AssociationId: Word;
    Associated: Boolean;
    Authorized: Boolean;
    Since: QWord;
    SignalDbm: LongInt;
    { A mesh peer (Wireless.Mesh): the peering's state. }
    MeshLocalLinkId: Word;
    MeshPeerLinkId: Word;
    MeshOpenSent: Boolean;
    MeshOpenReceived: Boolean;
    MeshConfirmReceived: Boolean;
    MeshOpenSentAt: QWord;
  end;

  { A group frame seen in the mesh (its mesh source and sequence number),
    so a frame forwarded back is not taken or forwarded again. }
  TMeshSeen = record
    Source: TWirelessAddress;
    Sequence: LongWord;
  end;

  TConnectionPhase = (PhaseIdle, PhaseScanning, PhaseAuthenticating, PhaseExternalAuthentication,
    PhaseAssociating, PhaseAssociated, PhaseConnected);

  TScanPurpose = (ScanForUser, ScanForConnect, ScanForRoam);

  TQueuedFrame = record
    Length: Integer;
    Info: TWirelessReceiveInfo;
    Bytes: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  end;
  PQueuedFrame = ^TQueuedFrame;

  PWirelessDevice = ^TWirelessDevice;
  TWirelessDevice = record
    Index: Integer;
    Routines: TWirelessDriverRoutines;
    Extensions: TWirelessDriverExtensions;
    { nil, or the driver's capture (SetWirelessCaptureRoutine). }
    CaptureRoutine: TWirelessCaptureRoutine;
    Context: Pointer;
    Capabilities: TWirelessCapabilities;
    Address: TWirelessAddress;
    Description: array[0..47] of Char;
    Adapter: PNetworkAdapter;
    Events: TWirelessEventQueue;
    Table: PBssTable;
    { The ledger owner (the driver's node) that registered it, and whether
      its driver is gone (UnregisterWirelessAdapter, Wireless.AdapterRemoval):
      the record, its interface and its number stay the layer's, and the
      next registration by the same node takes them back. }
    OwnerNode: LongWord;
    Detached: Boolean;
    { Calls into the driver made without the wireless lock (statistics,
      capture: Processes.WirelessCalls) still running; the unregister
      waits for none before it returns. }
    UnlockedCalls: Int64;

    { The radio. }
    RadioEnabled: Boolean;
    HardwareBlocked: Boolean;
    Failed: Boolean;
    { Its radio switch (Wireless.RadioSwitch, a PRadioSwitch). }
    RadioSwitch: Pointer;
    RadioSwitchTried: Boolean;
    Options: LongWord;

    { The connection (the wireless lock). }
    Phase: TConnectionPhase;
    Target: TAbiWirelessConnect;
    HasTarget: Boolean;
    Current: TBssEntry;
    Deadline: QWord;
    Attempts: Integer;
    Reassociating: Boolean;
    { This join is a fast BSS transition (802.11r). }
    FastTransition: Boolean;
    PreviousBssid: TWirelessAddress;
    AssociationElementsLength: Integer;
    AssociationElements: array[0..WirelessConnectElementsCapacity - 1] of Byte;
    ManagementProtection: Boolean;
    AssociationId: Word;
    ManagementSequence: Word;
    ScanRunning: Boolean;
    ScanPurpose: TScanPurpose;
    ScanStarted: QWord;
    LastScanEnded: QWord;
    { Scans started (for the log's rate limit, Wireless.Scanning). }
    ScanCount: LongWord;
    LastBeacon: QWord;
    ConnectedAt: QWord;
    NextRoamCheck: QWord;
    Roams: LongWord;
    BeaconsLost: LongWord;
    RoamReason: LongWord;
    ScanRequest: TWirelessScanRequest;

    { The data path (read without the wireless lock). }
    DataBssid: TWirelessAddress;
    DataOpen: Boolean;
    PortAuthorized: Boolean;
    TransmitLock: TSpinLock;
    TransmitBuffer: PByte;
    TransmitSequence: Word;
    ReceiveLock: TSpinLock;
    ReceiveScratch: PByte;
    { Fragmented data frames put together (Wireless.Defragment), under
      FragmentLock; KeyGeneration changes with every key installed, so
      fragments decrypted under different keys are not joined. The keys
      the data path has: unprotected data is dropped once there is one
      for it (but EAPOL). }
    FragmentLock: TSpinLock;
    Fragments: PFragmentCache;
    KeyGeneration: Int64;
    PairwiseKeyInstalled: Boolean;
    GroupKeyInstalled: Boolean;

    { Frames for the thread. }
    QueueLock: TSpinLock;
    Queue: PQueuedFrame;
    QueueFirst: Integer;
    QueueCount: Integer;
    Pending: PtrUInt;

    { Statistics. }
    FramesReceived: Int64;
    FramesSent: Int64;
    DecryptFailures: Int64;
    QueueDrops: Int64;
    { The station's data path, by what became of the frames
      (TAbiWirelessLayerCounters). }
    EapolReceived: Int64;
    DataNotFromAccessPoint: Int64;
    DataBeforePort: Int64;
    DataUnparsed: Int64;
    DataUnprotected: Int64;
    EapolNotForUs: Int64;
    FragmentsReassembled: Int64;
    FragmentsDropped: Int64;
    UnicastSent: Int64;
    GroupSent: Int64;
    SendRefused: Int64;
    SendDropped: Int64;
    LastSignal: LongInt;
    LastReceiveRate: LongWord;

    { Protection the layer does where the hardware does not
      (CapabilityReplayCheckInHardware and the others): the packet
      number counters (ReplayLock), the IGTKs and BIGTKs for BIP and
      beacon protection (the wireless lock). }
    ReplayLock: TSpinLock;
    PairwiseReplay: TReplayCounters;
    GroupReplay: TGroupReplayCounters;
    ManagementKeys: TManagementKeys;
    BeaconProtection: Boolean;
    ReplaysDropped: Int64;
    ManagementMicFailures: Int64;
    BeaconMicFailures: Int64;

    { Access point mode (Wireless.AccessPoint): the settings, the
      stations (the data path reads Associated and Authorized as they
      are), the beacon template. }
    ApActive: Boolean;
    ApSettings: TAbiWirelessAccessPoint;
    ApStations: array[0..MaximumApStations - 1] of TApStation;
    ApBeaconLength: Integer;
    ApBeacon: array[0..MaximumWirelessFrameBytes - 1] of Byte;
    { A mesh point (ApSettings.Flags has WirelessAccessPointMesh): the
      mesh sequence number and the group frames seen (under the
      transmit lock). }
    MeshSequence: LongWord;
    MeshSeen: array[0..31] of TMeshSeen;
    MeshSeenNext: Integer;
    MeshForwarded: Int64;

    { The firmware's country (WirelessRegulatoryHint), for the thread. }
    FirmwareCountry: array[0..1] of Char;
  end;

var
  WirelessLock: TMutex;
  WirelessDeviceCount: Integer;
  WirelessDevices: array[0..MaximumWirelessDevices - 1] of PWirelessDevice;

{ For drivers: registers an adapter (and its network interface, wlanN);
  nil if memory ran out or there are too many. Passive level. A driver
  starting a node whose adapter it unregistered before (a restart or a
  rebind) gets that adapter back: the same wlanN, its BSS table, its
  options and counters. The records are the layer's (the kernel's in the
  resource ledger). }
function RegisterWirelessAdapter(const Routines: TWirelessDriverRoutines; Context: Pointer;
  const Address: TWirelessAddress; Description: PChar; const Capabilities: TWirelessCapabilities): PWirelessDevice;

{ Callbacks for drivers, at dispatch level or below. }
procedure WirelessFrameReceived(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo);
procedure WirelessScanFinished(Device: PWirelessDevice; Aborted: Boolean);
procedure WirelessRadioChanged(Device: PWirelessDevice; HardwareBlocked: Boolean);
procedure WirelessConnectionLost(Device: PWirelessDevice);
procedure WirelessFirmwareFailed(Device: PWirelessDevice);
{ The driver brought its firmware back after WirelessFirmwareFailed: the
  adapter can scan and connect again. Any level. }
procedure WirelessFirmwareRecovered(Device: PWirelessDevice);
procedure WirelessTransmitReady(Device: PWirelessDevice);
{ The driver's capabilities changed (the firmware came up later than the
  registration: its NVM gives the channels). The wireless lock held or
  at passive level before any use. }
procedure UpdateWirelessCapabilities(Device: PWirelessDevice; const Capabilities: TWirelessCapabilities);
{ The driver's optional routines (access point, P2P, mesh...); at
  passive level, after RegisterWirelessAdapter. }
procedure SetWirelessDriverExtensions(Device: PWirelessDevice; const Extensions: TWirelessDriverExtensions);
{ The driver's capture of its data path (WirelessCapture). }
procedure SetWirelessCaptureRoutine(Device: PWirelessDevice; Routine: TWirelessCaptureRoutine);
{ The country the firmware's location-aware regulatory (MCC) settled on
  (two upper-case letters; "00" or "ZZ" for none known): it then rules
  over the user's and the access point's. Dispatch level or below. }
procedure WirelessRegulatoryHint(Device: PWirelessDevice; Code0, Code1: Char);

function FindWirelessDevice(Index: LongWord): PWirelessDevice;
{ Takes the oldest queued frame; False when none. For the thread. }
function TakeQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame): Boolean;
{ Sets or clears the data path's state (the thread, the wireless lock
  held): the access point data goes to and whether the port is open. }
procedure SetDataPath(Device: PWirelessDevice; Open, Authorized: Boolean; const Bssid: TWirelessAddress);
{ An EAPOL frame from the wireless service: sent unprotected before the
  pairwise key, protected after. }
function TransmitEapolFrame(Device: PWirelessDevice; Eapol: PByte; Length: Integer): Boolean;
{ Installs a key (the wireless lock held): the driver's SetKey, and
  what the layer keeps for its own checks - packet number counters
  reset or set from the RSC, IGTK and BIGTK for BIP in software. }
function InstallDeviceKey(Device: PWirelessDevice; const Key: TWirelessKey): Boolean;
{ Forgets the layer's keys and counters (the connection ended). }
procedure ClearDeviceKeys(Device: PWirelessDevice);
{ The packet number check of a received protected frame (data or
  management) where the hardware does not do it: False for a replay
  (counted). True when there is nothing the layer can check. }
function PassesReplayCheck(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
{ The station of our access point with Address (-1: none). }
function FindApStation(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
{ An EAPOL frame for a station of our access point. }
function TransmitStationEapol(Device: PWirelessDevice; const Station: TWirelessAddress; Eapol: PByte;
  Length: Integer): Boolean;

{ A mesh point's group data frame the data path queued for forwarding:
  sent on with us as the transmitter and one hop less to live. For the
  thread (Wireless.Mesh). }
function ForwardMeshGroupFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;

{ The protection the device runs (WirelessProtection*). }
function DeviceProtectionFlags(Device: PWirelessDevice): LongWord;

{ The layer's data path counters (WirelessGetStatistics). }
procedure GetLayerCounters(Device: PWirelessDevice; out Counters: TAbiWirelessLayerCounters);

{ The flags of TAbiWirelessAdapter for the device. }
function WirelessAdapterFlags(Device: PWirelessDevice): LongWord;

{ Sets the wireless lock up (once; drivers register while the system
  starts, on one thread). }
procedure InitializeWirelessLock;

{ Set by Wireless.Thread: wakes the thread. }
var
  WakeWirelessThread: procedure = nil;

{ A call into the driver without the wireless lock: False (and nothing
  to leave) if its driver is gone; otherwise LeaveUnlockedCall after. }
function EnterUnlockedCall(Device: PWirelessDevice): Boolean;
procedure LeaveUnlockedCall(Device: PWirelessDevice);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Wireless.Frames,
  Wireless.MeshFrames,
  Debug.Output;

function WirelessAdapterFlags(Device: PWirelessDevice): LongWord;
begin
  Result := Device^.Capabilities.Flags and (CapabilityHighThroughput or CapabilityVeryHighThroughput or
    CapabilityHighEfficiency or CapabilityProtectedManagement or CapabilitySae or CapabilitySimulated);
  if Assigned(Device^.Extensions.StartAccessPoint) and ((Device^.Capabilities.Flags and CapabilityAccessPoint) <> 0) then
    Result := Result or WirelessAdapterAccessPoint;
  if Assigned(Device^.Extensions.StartAccessPoint) and ((Device^.Capabilities.Flags and CapabilityMesh) <> 0) then
    Result := Result or WirelessAdapterMesh;
  if Device^.RadioEnabled and not Device^.HardwareBlocked and not Device^.Detached then
    Result := Result or WirelessAdapterRadioOn;
  if Device^.HardwareBlocked then
    Result := Result or WirelessAdapterHardwareBlocked;
  if Device^.Failed or Device^.Detached then
    Result := Result or WirelessAdapterFailed;
  if Device^.Capabilities.Bands[0].ChannelCount > 0 then
    Result := Result or Wireless24Gigahertz;
  if Device^.Capabilities.Bands[1].ChannelCount > 0 then
    Result := Result or Wireless5Gigahertz;
  if Device^.Capabilities.Bands[2].ChannelCount > 0 then
    Result := Result or Wireless6Gigahertz;
end;

var
  WirelessLockReady: Boolean;

procedure Wake;
begin
  if Assigned(WakeWirelessThread) then
    WakeWirelessThread;
end;

{ --- The network adapter --------------------------------------------------- }

function FindApStation(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumApStations - 1 do
    if Device^.ApStations[Index].InUse and AddressesEqual(Device^.ApStations[Index].Address, Address) then
      Exit(Index);
  Result := -1;
end;

{ Our access point's data: to an authorized station (unicast) or to all
  (group frames); other frames are dropped. }
function IsMeshPoint(Device: PWirelessDevice): Boolean; inline;
begin
  Result := (Device^.ApSettings.Flags and WirelessAccessPointMesh) <> 0;
end;

{ The stack's frame from a mesh point: to the peer it is for, or to every
  peer for a group. Destinations further away need path selection,
  which is not done: dropped. }
function TransmitAsMesh(Device: PWirelessDevice; Frame: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  DataLength, Station: Integer;
begin
  Result := True;
  if not AddressIsGroup(PWirelessAddress(Frame)^) then
  begin
    Station := FindApStation(Device, PWirelessAddress(Frame)^);
    if (Station < 0) or not Device^.ApStations[Station].Authorized then
      Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToMeshData(Frame, Length, PWirelessAddress(Frame)^, Device^.Address, MeshDefaultTimeToLive,
    Device^.MeshSequence, Device^.TransmitBuffer, Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.MeshSequence := Device^.MeshSequence + 1;
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
    end;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function ForwardMeshGroupFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;
var
  Info: TMeshDataInfo;
  PreviousLevel: TPriorityLevel;
  TtlOffset: Integer;
begin
  Result := False;
  if not Device^.ApActive or not IsMeshPoint(Device) or (Length > MaximumWirelessFrameBytes) or
    not ParseMeshData(Frame, Length, Info) or not Info.Group or (Info.TimeToLive <= 1) then
    Exit;
  { The Mesh Control field's TTL: after the 24-byte header, QoS control
    (and HT control) and the flags byte. }
  TtlOffset := 24 + 2 + 1;
  if (Frame[1] and $80) <> 0 then
    Inc(TtlOffset, 4);
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  CopyMemory(Device^.TransmitBuffer, Frame, Length);
  CopyMemory(Device^.TransmitBuffer + 10, @Device^.Address[0], 6);
  Device^.TransmitBuffer[TtlOffset] := Info.TimeToLive - 1;
  Device^.TransmitBuffer[22] := (Device^.TransmitSequence shl 4) and $F0;
  Device^.TransmitBuffer[23] := (Device^.TransmitSequence shr 4) and $FF;
  Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, Length, 0);
  if Result then
  begin
    Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
    Inc(Device^.MeshForwarded);
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitAsAccessPoint(Device: PWirelessDevice; Frame: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  DataLength, Station: Integer;
begin
  if IsMeshPoint(Device) then
    Exit(TransmitAsMesh(Device, Frame, Length));
  Result := True;
  if not AddressIsGroup(PWirelessAddress(Frame)^) then
  begin
    Station := FindApStation(Device, PWirelessAddress(Frame)^);
    if (Station < 0) or not Device^.ApStations[Station].Authorized then
      Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToApData(Frame, Length, Device^.Address, Device^.TransmitBuffer, Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
    end;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitStationEapol(Device: PWirelessDevice; const Station: TWirelessAddress; Eapol: PByte;
  Length: Integer): Boolean;
var
  Ethernet: array[0..1513] of Byte;
  PreviousLevel: TPriorityLevel;
  DataLength, Index: Integer;
  Flags: LongWord;
begin
  Result := False;
  Index := FindApStation(Device, Station);
  if not Device^.ApActive or (Index < 0) or (Length <= 0) or (Length > 1500) then
    Exit;
  CopyMemory(@Ethernet[0], @Station[0], 6);
  CopyMemory(@Ethernet[6], @Device^.Address[0], 6);
  Ethernet[12] := EthernetTypeEapol shr 8;
  Ethernet[13] := EthernetTypeEapol and $FF;
  CopyMemory(@Ethernet[14], Eapol, Length);
  Flags := TransmitEapol;
  { Before the station's port opens its frames go unprotected. }
  if not Device^.ApStations[Index].Authorized then
    Flags := Flags or TransmitNoEncryption;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToApData(@Ethernet[0], Length + 14, Device^.Address, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, Flags);
    if Result then
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitEthernet(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Device: PWirelessDevice;
  PreviousLevel: TPriorityLevel;
  DataLength: Integer;
  Tid: Byte;
begin
  Device := PWirelessDevice(Context);
  Result := True;
  if Device^.ApActive then
  begin
    Result := TransmitAsAccessPoint(Device, Frame, Length);
    Exit;
  end;
  { Before the port is authorized frames are dropped, not refused: the
    stack must not wait for a link that has not come. }
  if not Device^.PortAuthorized or not Device^.DataOpen then
  begin
    AtomicIncrement(Device^.SendDropped);
    Exit;
  end;
  Tid := 0;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToData(Frame, Length, Device^.DataBssid, Tid, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
      if (Length >= 6) and ((Frame[0] and 1) <> 0) then
        AtomicIncrement(Device^.GroupSent)
      else
        AtomicIncrement(Device^.UnicastSent);
    end
    else
      AtomicIncrement(Device^.SendRefused);
  end
  else
    AtomicIncrement(Device^.SendDropped);
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

{ The network layer's multicast filter, handed to the driver. }
procedure ForwardMulticastFilter(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord;
  AllMulticast: Boolean);
var
  Device: PWirelessDevice;
begin
  Device := PWirelessDevice(Context);
  if Device^.Routines.SetMulticastFilter <> nil then
    Device^.Routines.SetMulticastFilter(Device^.Context, PByte(Addresses), Count, AllMulticast);
end;

function LinkIsUp(Context: Pointer): Boolean;
begin
  Result := PWirelessDevice(Context)^.PortAuthorized or PWirelessDevice(Context)^.ApActive;
end;

function TransmitEapolFrame(Device: PWirelessDevice; Eapol: PByte; Length: Integer): Boolean;
var
  Ethernet: array[0..1513] of Byte;
  PreviousLevel: TPriorityLevel;
  DataLength: Integer;
begin
  Result := False;
  if not Device^.DataOpen or (Length <= 0) or (Length > 1500) then
    Exit;
  CopyMemory(@Ethernet[0], @Device^.DataBssid[0], 6);
  CopyMemory(@Ethernet[6], @Device^.Address[0], 6);
  Ethernet[12] := EthernetTypeEapol shr 8;
  Ethernet[13] := EthernetTypeEapol and $FF;
  CopyMemory(@Ethernet[14], Eapol, Length);
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  { EAPOL goes as voice-class traffic (TID 7), as hostapd expects. }
  DataLength := EthernetToData(@Ethernet[0], Length + 14, Device^.DataBssid, 7, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, TransmitEapol);
    if Result then
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

procedure SetDataPath(Device: PWirelessDevice; Open, Authorized: Boolean; const Bssid: TWirelessAddress);
var
  WasAuthorized: Boolean;
begin
  WasAuthorized := Device^.PortAuthorized;
  Device^.DataBssid := Bssid;
  Device^.DataOpen := Open;
  Device^.PortAuthorized := Open and Authorized;
  if (Device^.Adapter <> nil) and (WasAuthorized <> Device^.PortAuthorized) then
    NetworkLinkChanged(Device^.Adapter);
end;

{ --- Software protection ------------------------------------------------------- }

function InstallDeviceKey(Device: PWirelessDevice; const Key: TWirelessKey): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Flags: LongWord;
begin
  Flags := Device^.Capabilities.Flags;
  case Key.Kind of
    WirelessKeyPairwise:
      begin
        PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
        ResetReplayCounters(Device^.PairwiseReplay);
        ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
        Result := Device^.Routines.SetKey(Device^.Context, Key);
        if Result then
          Device^.PairwiseKeyInstalled := True;
      end;
    WirelessKeyGroup:
      begin
        PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
        SetGroupReplayCounter(Device^.GroupReplay, Key.KeyIndex, @Key.ReceiveSequence[0]);
        ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
        Result := Device^.Routines.SetKey(Device^.Context, Key);
        if Result then
          Device^.GroupKeyInstalled := True;
      end;
    WirelessKeyManagementGroup:
      begin
        Result := True;
        if (Flags and CapabilityManagementProtectionInHardware) = 0 then
          Result := InstallManagementKey(Device^.ManagementKeys, Key.KeyIndex, Key.Cipher, @Key.Key[0],
            Key.KeyLength, @Key.ReceiveSequence[0]);
        { The driver gets it too (firmware that uses it for its own
          frames); without the capability its refusal does not matter. }
        if not Device^.Routines.SetKey(Device^.Context, Key) and
          ((Flags and CapabilityManagementProtectionInHardware) <> 0) then
          Result := False;
      end;
    KeyKindBeaconGroup:
      begin
        if (Flags and CapabilityBeaconProtectionInHardware) <> 0 then
          Result := Device^.Routines.SetKey(Device^.Context, Key)
        else
          Result := InstallManagementKey(Device^.ManagementKeys, Key.KeyIndex, Key.Cipher, @Key.Key[0],
            Key.KeyLength, @Key.ReceiveSequence[0]);
        if Result then
          Device^.BeaconProtection := True;
      end;
  else
    Result := False;
  end;
  if Result then
    AtomicIncrement(Device^.KeyGeneration);
end;

procedure ClearDeviceKeys(Device: PWirelessDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  ResetReplayCounters(Device^.PairwiseReplay);
  ResetGroupReplayCounters(Device^.GroupReplay);
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
  AtomicIncrement(Device^.KeyGeneration);
  PreviousLevel := AcquireSpinLock(Device^.FragmentLock);
  ResetFragmentCache(Device^.Fragments^);
  ReleaseSpinLock(Device^.FragmentLock, PreviousLevel);
  ClearManagementKeys(Device^.ManagementKeys);
  Device^.BeaconProtection := False;
end;

function PassesReplayCheck(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
var
  HeaderLength, KeyIndex, Counter: Integer;
  Number: QWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := True;
  if ((Device^.Capabilities.Flags and CapabilityReplayCheckInHardware) <> 0) or
    ((Info.Flags and (ReceiveSecurityHeaderPresent or ReceiveReplayChecked)) <> ReceiveSecurityHeaderPresent) or
    ((FrameFlags(Frame) and FrameFlagProtected) = 0) then
    Exit;
  HeaderLength := FrameHeaderLength(Frame, Length);
  if (HeaderLength = 0) or (Length < HeaderLength + CcmpHeaderBytes) then
    Exit(False);
  if not SecurityHeaderPacketNumber(Frame + HeaderLength, Number, KeyIndex) then
  begin
    AtomicIncrement(Device^.ReplaysDropped);
    Exit(False);
  end;
  { mac80211's security_idx (ieee80211_parse_qos, net/mac80211/rx.c):
    a QoS data frame's TID, 0 for other data (it shares TID 0's
    counter), a counter of their own for management frames; for the
    group keys too. The QoS control follows the addresses (an HT control
    comes after it). }
  if (Frame[0] and FrameTypeMask) = FrameTypeManagement then
    Counter := ReplayCounterManagement
  else if (Frame[0] and $80) <> 0 then
  begin
    if (Frame[1] and $03) = $03 then
      Counter := Frame[30] and $0F
    else
      Counter := Frame[24] and $0F;
  end
  else
    Counter := 0;
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  if AddressIsGroup(FrameAddress(Frame, 1)^) then
    Result := AcceptGroupPacketNumber(Device^.GroupReplay, KeyIndex, Counter, Number)
  else
    Result := AcceptPacketNumber(Device^.PairwiseReplay, Counter, Number,
      (Info.Flags and ReceiveAllowSamePacketNumber) <> 0);
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
  if not Result then
    AtomicIncrement(Device^.ReplaysDropped);
end;

procedure GetLayerCounters(Device: PWirelessDevice; out Counters: TAbiWirelessLayerCounters);
begin
  FillMemory(@Counters, SizeOf(Counters), 0);
  Counters.DataReceived := Device^.FramesReceived;
  Counters.EapolReceived := Device^.EapolReceived;
  Counters.DataNotFromAccessPoint := Device^.DataNotFromAccessPoint;
  Counters.DataBeforePort := Device^.DataBeforePort;
  Counters.DecryptFailures := Device^.DecryptFailures;
  Counters.ReplaysDropped := Device^.ReplaysDropped;
  Counters.DataUnparsed := Device^.DataUnparsed;
  Counters.DataUnprotected := Device^.DataUnprotected;
  Counters.EapolNotForUs := Device^.EapolNotForUs;
  Counters.FragmentsReassembled := Device^.FragmentsReassembled;
  Counters.FragmentsDropped := Device^.FragmentsDropped;
  Counters.UnicastSent := Device^.UnicastSent;
  Counters.GroupSent := Device^.GroupSent;
  Counters.SendRefused := Device^.SendRefused;
  Counters.SendDropped := Device^.SendDropped;
end;

function DeviceProtectionFlags(Device: PWirelessDevice): LongWord;
begin
  Result := 0;
  if Device^.ManagementProtection then
  begin
    Result := Result or WirelessProtectionManagementFrames;
    if (Device^.Capabilities.Flags and CapabilityManagementProtectionInHardware) = 0 then
      Result := Result or WirelessProtectionSoftwareBip;
  end;
  if Device^.BeaconProtection then
    Result := Result or WirelessProtectionBeacons;
  if (Device^.Capabilities.Flags and CapabilityReplayCheckInHardware) = 0 then
    Result := Result or WirelessProtectionSoftwareReplayCheck;
end;

{ --- Received frames ---------------------------------------------------------- }

procedure QueueFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  PreviousLevel: TPriorityLevel;
  Slot: PQueuedFrame;
begin
  if (Length <= 0) or (Length > MaximumWirelessFrameBytes) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.QueueLock);
  if Device^.QueueCount = ReceiveQueueCapacity then
  begin
    ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
    AtomicIncrement(Device^.QueueDrops);
    Exit;
  end;
  Slot := @Device^.Queue[(Device^.QueueFirst + Device^.QueueCount) mod ReceiveQueueCapacity];
  Slot^.Length := Length;
  Slot^.Info := Info;
  CopyMemory(@Slot^.Bytes[0], Frame, Length);
  Inc(Device^.QueueCount);
  ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
  Wake;
end;

function TakeQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: PQueuedFrame;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(Device^.QueueLock);
  if Device^.QueueCount > 0 then
  begin
    Slot := @Device^.Queue[Device^.QueueFirst];
    Frame^.Length := Slot^.Length;
    Frame^.Info := Slot^.Info;
    CopyMemory(@Frame^.Bytes[0], @Slot^.Bytes[0], Slot^.Length);
    Device^.QueueFirst := (Device^.QueueFirst + 1) mod ReceiveQueueCapacity;
    Dec(Device^.QueueCount);
    Result := True;
  end;
  ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
end;

procedure HandOnEthernet(Context: Pointer; Ethernet: PByte; Length: Integer);
var
  Device: PWirelessDevice;
begin
  Device := PWirelessDevice(Context);
  NetworkFrameReceived(Device^.Adapter, Ethernet, Length);
end;

{ Whether a group frame of the mesh was seen already (and notes it). }
function MeshFrameSeen(Device: PWirelessDevice; const Source: TWirelessAddress; Sequence: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Device^.MeshSeen) do
    if (Device^.MeshSeen[Index].Sequence = Sequence) and AddressesEqual(Device^.MeshSeen[Index].Source, Source) then
      Exit(True);
  Device^.MeshSeen[Device^.MeshSeenNext].Source := Source;
  Device^.MeshSeen[Device^.MeshSeenNext].Sequence := Sequence;
  Device^.MeshSeenNext := (Device^.MeshSeenNext + 1) mod Length(Device^.MeshSeen);
  Result := False;
end;

{ A mesh data frame from a peer: ours to the stack; a group frame to the
  stack too and queued for the thread to forward. }
procedure ReceiveAsMesh(Device: PWirelessDevice; Frame: PByte; FrameLength: Integer; const Info: TWirelessReceiveInfo);
var
  Mesh: TMeshDataInfo;
  Station, EthernetLength: Integer;
  PreviousLevel: TPriorityLevel;
  Seen: Boolean;
begin
  if not ParseMeshData(Frame, FrameLength, Mesh) then
    Exit;
  Station := FindApStation(Device, Mesh.Transmitter);
  if (Station < 0) or not Device^.ApStations[Station].Authorized then
    Exit;
  Device^.ApStations[Station].SignalDbm := Info.SignalDbm;
  if Mesh.Group then
  begin
    if AddressesEqual(Mesh.Source, Device^.Address) then
      Exit;
    PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
    Seen := MeshFrameSeen(Device, Mesh.Source, Mesh.Sequence);
    ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
    if Seen then
      Exit;
    if Mesh.TimeToLive > 1 then
      QueueFrame(Device, Frame, FrameLength, Info);
  end
  else if not AddressesEqual(FrameAddress(Frame, 1)^, Device^.Address) or
    not AddressesEqual(Mesh.Destination, Device^.Address) then
    Exit;
  AtomicIncrement(Device^.FramesReceived);
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  EthernetLength := MeshDataToEthernet(Frame, FrameLength, Mesh, Device^.ReceiveScratch);
  if EthernetLength > 0 then
    HandOnEthernet(Device, Device^.ReceiveScratch, EthernetLength);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
end;

{ Our access point's data from a station (to the DS): EAPOL to the
  thread, the rest to the stack once its port is authorized. }
procedure ReceiveAsAccessPoint(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  Station: Integer;
  PreviousLevel: TPriorityLevel;
begin
  if IsMeshPoint(Device) then
  begin
    ReceiveAsMesh(Device, Frame, Length, Info);
    Exit;
  end;
  if not AddressesEqual(FrameAddress(Frame, 1)^, Device^.Address) then
    Exit;
  Station := FindApStation(Device, FrameAddress(Frame, 2)^);
  if (Station < 0) or not Device^.ApStations[Station].Associated then
    Exit;
  if (Info.Flags and ReceiveDecryptFailed) <> 0 then
  begin
    AtomicIncrement(Device^.DecryptFailures);
    Exit;
  end;
  Device^.ApStations[Station].SignalDbm := Info.SignalDbm;
  if DataEthernetType(Frame, Length, 0) = EthernetTypeEapol then
  begin
    QueueFrame(Device, Frame, Length, Info);
    Exit;
  end;
  if not Device^.ApStations[Station].Authorized then
    Exit;
  AtomicIncrement(Device^.FramesReceived);
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  DataToEthernet(Frame, Length, 0, 0, Device^.ReceiveScratch, @HandOnEthernet, Device);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
end;

{ The 802.1X port and the frames allowed through it, as mac80211's
  ieee80211_frame_allowed (net/mac80211/rx.c) has it: EAPOL only to our
  address or the PAE group address (01:80:C2:00:00:03), protected or not;
  then nothing else before the port is authorized, and no unprotected
  data once there is a key for it - the pairwise key for unicast, a group
  key for group-addressed frames (ieee80211_drop_unencrypted). }
procedure DeliverData(Device: PWirelessDevice; Frame: PByte; Length, SecurityHeader, Trailer: Integer;
  WasProtected: Boolean; const Info: TWirelessReceiveInfo);
const
  PaeGroupAddress: TWirelessAddress = ($01, $80, $C2, $00, $00, $03);
var
  Handed: Integer;
  EthernetType: Word;
  Destination: PWirelessAddress;
  KeyForIt: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  EthernetType := DataEthernetType(Frame, Length, SecurityHeader);
  { A station's frames come from the DS: the destination is address 1. }
  Destination := FrameAddress(Frame, 1);
  if EthernetType = EthernetTypeEapol then
  begin
    if not AddressesEqual(Destination^, Device^.Address) and not AddressesEqual(Destination^, PaeGroupAddress) then
    begin
      AtomicIncrement(Device^.EapolNotForUs);
      Exit;
    end;
    AtomicIncrement(Device^.EapolReceived);
    QueueFrame(Device, Frame, Length, Info);
    Exit;
  end;
  { 802.1X: nothing but EAPOL passes the port until it is authorized. }
  if not Device^.PortAuthorized then
  begin
    AtomicIncrement(Device^.DataBeforePort);
    Exit;
  end;
  if not WasProtected then
  begin
    if AddressIsGroup(Destination^) then
      KeyForIt := Device^.GroupKeyInstalled
    else
      KeyForIt := Device^.PairwiseKeyInstalled;
    if KeyForIt then
    begin
      AtomicIncrement(Device^.DataUnprotected);
      Exit;
    end;
  end;
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  Handed := DataToEthernet(Frame, Length, SecurityHeader, Trailer, Device^.ReceiveScratch, @HandOnEthernet, Device);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
  if Handed > 0 then
    AtomicIncrement(Device^.FramesReceived)
  else
    AtomicIncrement(Device^.DataUnparsed);
end;

{ A fragment: put together with the others of its frame
  (Wireless.Defragment, which refuses group-addressed ones as mac80211
  does); the whole frame, once complete, goes on without its security
  headers and MICs. }
procedure ReceiveFragment(Device: PWirelessDevice; Frame: PByte; Length, SecurityHeader, Trailer: Integer;
  const Info: TWirelessReceiveInfo);
var
  Fragment: TFragmentInfo;
  Whole: PByte;
  WholeLength, HeaderLength, KeyIndex: Integer;
  WholeProtected: Boolean;
  Verdict: TFragmentVerdict;
  PreviousLevel: TPriorityLevel;
begin
  Fragment.Protected := (FrameFlags(Frame) and FrameFlagProtected) <> 0;
  Fragment.HasPacketNumber := False;
  Fragment.PacketNumber := 0;
  if Fragment.Protected and (SecurityHeader > 0) then
  begin
    HeaderLength := FrameHeaderLength(Frame, Length);
    if (HeaderLength > 0) and (Length >= HeaderLength + SecurityHeader) then
      Fragment.HasPacketNumber := SecurityHeaderPacketNumber(Frame + HeaderLength, Fragment.PacketNumber, KeyIndex);
  end;
  Fragment.KeyGeneration := Device^.KeyGeneration;
  Fragment.SecurityHeaderBytes := SecurityHeader;
  Fragment.TrailerBytes := Trailer;
  PreviousLevel := AcquireSpinLock(Device^.FragmentLock);
  Verdict := Defragment(Device^.Fragments^, Frame, Length, Fragment, UptimeMilliseconds, Whole, WholeLength,
    WholeProtected);
  case Verdict of
    FragmentComplete:
      begin
        AtomicIncrement(Device^.FragmentsReassembled);
        DeliverData(Device, Whole, WholeLength, 0, 0, WholeProtected, Info);
      end;
    FragmentDropped: AtomicIncrement(Device^.FragmentsDropped);
  end;
  ReleaseSpinLock(Device^.FragmentLock, PreviousLevel);
end;

procedure ReceiveData(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  SecurityHeader: Integer;
  Trailer: Integer;
begin
  if Device^.ApActive then
  begin
    ReceiveAsAccessPoint(Device, Frame, Length, Info);
    Exit;
  end;
  if not AddressesEqual(FrameAddress(Frame, 2)^, Device^.DataBssid) then
  begin
    AtomicIncrement(Device^.DataNotFromAccessPoint);
    Exit;
  end;
  { The access point may send message 1 of the 4-way handshake right
    behind its association response, before the thread has opened the
    data path: EAPOL from it is queued behind the response all the same
    (only unprotected; the path opens before anything is decrypted). }
  if not Device^.DataOpen then
  begin
    if ((FrameFlags(Frame) and FrameFlagProtected) = 0) and
      (DataEthernetType(Frame, Length, 0) = EthernetTypeEapol) then
    begin
      AtomicIncrement(Device^.EapolReceived);
      QueueFrame(Device, Frame, Length, Info);
    end
    else
      AtomicIncrement(Device^.DataBeforePort);
    Exit;
  end;
  if (Info.Flags and ReceiveDecryptFailed) <> 0 then
  begin
    AtomicIncrement(Device^.DecryptFailures);
    Exit;
  end;
  SecurityHeader := 0;
  Trailer := 0;
  if ((FrameFlags(Frame) and FrameFlagProtected) <> 0) then
  begin
    if (Info.Flags and ReceiveDecrypted) = 0 then
    begin
      AtomicIncrement(Device^.DecryptFailures);
      Exit;
    end;
    if (Info.Flags and ReceiveSecurityHeaderPresent) <> 0 then
      SecurityHeader := CcmpHeaderBytes;
    if (Info.Flags and ReceiveMicPresent) <> 0 then
      Trailer := Info.MicBytes;
    if not PassesReplayCheck(Device, Frame, Length, Info) then
      Exit;
  end;
  Device^.LastSignal := Info.SignalDbm;
  if Info.Rate <> 0 then
    Device^.LastReceiveRate := Info.Rate;
  { Null functions (power save, keep-alive) carry nothing. }
  if (Frame[0] and $40) <> 0 then
    Exit;
  if IsFragment(Frame) then
  begin
    ReceiveFragment(Device, Frame, Length, SecurityHeader, Trailer, Info);
    Exit;
  end;
  DeliverData(Device, Frame, Length, SecurityHeader, Trailer, (FrameFlags(Frame) and FrameFlagProtected) <> 0, Info);
end;

procedure WirelessFrameReceived(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo);
begin
  if (Device = nil) or Device^.Detached or (Length < ManagementHeaderBytes) then
    Exit;
  case Frame[0] and FrameTypeMask of
    FrameTypeData: ReceiveData(Device, Frame, Length, Info);
    FrameTypeManagement: QueueFrame(Device, Frame, Length, Info);
  end;
end;

procedure WirelessScanFinished(Device: PWirelessDevice; Aborted: Boolean);
begin
  if Device^.Detached then
    Exit;
  if Aborted then
    AtomicOr(Device^.Pending, PendingScanAborted)
  else
    AtomicOr(Device^.Pending, PendingScanDone);
  Wake;
end;

procedure WirelessRadioChanged(Device: PWirelessDevice; HardwareBlocked: Boolean);
begin
  if Device^.Detached then
    Exit;
  Device^.HardwareBlocked := HardwareBlocked;
  AtomicOr(Device^.Pending, PendingRadioChanged);
  Wake;
end;

procedure WirelessConnectionLost(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  AtomicOr(Device^.Pending, PendingConnectionLost);
  Wake;
end;

procedure WirelessFirmwareFailed(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  Device^.Failed := True;
  Device^.PortAuthorized := False;
  AtomicOr(Device^.Pending, PendingFirmwareFailed);
  Wake;
end;

procedure WirelessFirmwareRecovered(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  AtomicOr(Device^.Pending, PendingFirmwareRecovered);
  Wake;
end;

procedure WirelessTransmitReady(Device: PWirelessDevice);
begin
  if Device^.Adapter <> nil then
    NetworkTransmitReady(Device^.Adapter);
end;

procedure UpdateWirelessCapabilities(Device: PWirelessDevice; const Capabilities: TWirelessCapabilities);
begin
  Device^.Capabilities := Capabilities;
end;

procedure SetWirelessDriverExtensions(Device: PWirelessDevice; const Extensions: TWirelessDriverExtensions);
begin
  Device^.Extensions := Extensions;
end;

procedure SetWirelessCaptureRoutine(Device: PWirelessDevice; Routine: TWirelessCaptureRoutine);
begin
  if Device <> nil then
    Device^.CaptureRoutine := Routine;
end;

procedure WirelessRegulatoryHint(Device: PWirelessDevice; Code0, Code1: Char);
begin
  if (Device = nil) or Device^.Detached then
    Exit;
  Device^.FirmwareCountry[0] := Code0;
  Device^.FirmwareCountry[1] := Code1;
  AtomicOr(Device^.Pending, PendingRegulatoryHint);
  Wake;
end;

{ --- Registration ----------------------------------------------------------------- }

function FindWirelessDevice(Index: LongWord): PWirelessDevice;
begin
  if Index < LongWord(WirelessDeviceCount) then
    Result := WirelessDevices[Index]
  else
    Result := nil;
end;

procedure Announce(Device: PWirelessDevice);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('wireless');
  DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': ');
  DebugWrite(@Device^.Description[0]);
  DebugWrite(', address ');
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      DebugWriteCharacter(':');
    DebugWriteHex(Device^.Address[Index], 2);
  end;
  DebugWrite(', bands');
  if Device^.Capabilities.Bands[0].ChannelCount > 0 then
    DebugWrite(' 2.4');
  if Device^.Capabilities.Bands[1].ChannelCount > 0 then
    DebugWrite(' 5');
  if Device^.Capabilities.Bands[2].ChannelCount > 0 then
    DebugWrite(' 6');
  DebugWrite(' GHz');
  if (Device^.Capabilities.Flags and CapabilityHighEfficiency) <> 0 then
    DebugWrite(', 802.11ax')
  else if (Device^.Capabilities.Flags and CapabilityVeryHighThroughput) <> 0 then
    DebugWrite(', 802.11ac')
  else if (Device^.Capabilities.Flags and CapabilityHighThroughput) <> 0 then
    DebugWrite(', 802.11n');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The adapter a driver of the current owner's node unregistered, nil if
  none (the wireless lock held). }
function DetachedDeviceOfCurrentOwner: PWirelessDevice;
var
  Index: Integer;
  Owner: LongWord;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  for Index := 0 to WirelessDeviceCount - 1 do
    if WirelessDevices[Index]^.Detached and (WirelessDevices[Index]^.OwnerNode = Owner) then
      Exit(WirelessDevices[Index]);
end;

procedure SetNetworkRoutines(const Routines: TWirelessDriverRoutines; out NetworkRoutines: TNetworkDriverRoutines);
begin
  NetworkRoutines.Transmit := @TransmitEthernet;
  NetworkRoutines.LinkUp := @LinkIsUp;
  NetworkRoutines.Kind := NetworkAdapterKindWireless;
  NetworkRoutines.SetMulticastFilter := nil;
  if Routines.SetMulticastFilter <> nil then
    NetworkRoutines.SetMulticastFilter := @ForwardMulticastFilter;
end;

{ The driver started again on the node: the adapter takes its new
  routines and state; the connection starts over (the radio as the
  hardware has it, the radio switch registered again by the thread). }
function ReattachDevice(Device: PWirelessDevice; const Routines: TWirelessDriverRoutines; Context: Pointer;
  const Address: TWirelessAddress; Description: PChar; const Capabilities: TWirelessCapabilities): PWirelessDevice;
var
  NetworkRoutines: TNetworkDriverRoutines;
  EthernetAddress: TEthernetAddress;
  PreviousLevel: TPriorityLevel;
begin
  Device^.Capabilities := Capabilities;
  Device^.Address := Address;
  CopyText(@Device^.Description[0], Description, SizeOf(Device^.Description));
  FillMemory(@Device^.Extensions, SizeOf(Device^.Extensions), 0);
  Device^.CaptureRoutine := nil;
  Device^.RadioEnabled := True;
  Device^.HardwareBlocked := False;
  Device^.Failed := False;
  Device^.Phase := PhaseIdle;
  Device^.ScanRunning := False;
  Device^.Pending := 0;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  Device^.Routines := Routines;
  Device^.Context := Context;
  Device^.Detached := False;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
  ReleaseMutex(WirelessLock);
  SetNetworkRoutines(Routines, NetworkRoutines);
  CopyMemory(@EthernetAddress[0], @Address[0], 6);
  { The network layer gives the node's held adapter back (the same
    interface). }
  Device^.Adapter := RegisterNetworkAdapter(NetworkRoutines, Device, EthernetAddress, Description);
  if Device^.Adapter = nil then
    Exit(nil);
  DebugBeginMessage;
  DebugWriteTag('wireless');
  DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWriteLine(': back with its driver');
  DebugEndMessage;
  Announce(Device);
  AtomicOr(Device^.Pending, PendingFirmwareRecovered);
  Wake;
  Result := Device;
end;

function RegisterWirelessAdapter(const Routines: TWirelessDriverRoutines; Context: Pointer;
  const Address: TWirelessAddress; Description: PChar; const Capabilities: TWirelessCapabilities): PWirelessDevice;
var
  Device: PWirelessDevice;
  NetworkRoutines: TNetworkDriverRoutines;
  EthernetAddress: TEthernetAddress;
  Owner, Previous: TLedgerOwner;
  Ready: Boolean;
begin
  Result := nil;
  InitializeWirelessLock;
  AcquireMutex(WirelessLock);
  Device := DetachedDeviceOfCurrentOwner;
  if Device <> nil then
    Exit(ReattachDevice(Device, Routines, Context, Address, Description, Capabilities));
  ReleaseMutex(WirelessLock);
  if WirelessDeviceCount = MaximumWirelessDevices then
    Exit;
  Owner := CurrentLedgerOwner;
  { The adapter's records are the layer's: they outlive a driver's stop. }
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Device := PWirelessDevice(AllocateZeroedKernelMemory(SizeOf(TWirelessDevice)));
  Ready := Device <> nil;
  if Ready then
  begin
    Device^.Table := PBssTable(AllocateZeroedKernelMemory(SizeOf(TBssTable)));
    Device^.Queue := PQueuedFrame(AllocateZeroedKernelMemory(ReceiveQueueCapacity * SizeOf(TQueuedFrame)));
    Device^.TransmitBuffer := PByte(AllocateZeroedKernelMemory(MaximumWirelessFrameBytes));
    Device^.ReceiveScratch := PByte(AllocateZeroedKernelMemory(MaximumWirelessFrameBytes));
    Device^.Fragments := PFragmentCache(AllocateZeroedKernelMemory(SizeOf(TFragmentCache)));
    Ready := (Device^.Table <> nil) and (Device^.Queue <> nil) and (Device^.TransmitBuffer <> nil) and
      (Device^.ReceiveScratch <> nil) and (Device^.Fragments <> nil) and InitializeEventQueue(Device^.Events);
  end;
  LeaveLedgerOwner(Previous);
  if not Ready then
    Exit;
  Device^.OwnerNode := Owner;
  Device^.Routines := Routines;
  Device^.Context := Context;
  Device^.Capabilities := Capabilities;
  Device^.Address := Address;
  CopyText(@Device^.Description[0], Description, SizeOf(Device^.Description));
  Device^.RadioEnabled := True;
  Device^.Options := WirelessOptionRoaming or WirelessOptionPowerSave or WirelessOptionBackgroundScan;
  SetNetworkRoutines(Routines, NetworkRoutines);
  CopyMemory(@EthernetAddress[0], @Address[0], 6);
  AcquireMutex(WirelessLock);
  Device^.Index := WirelessDeviceCount;
  WirelessDevices[WirelessDeviceCount] := Device;
  Inc(WirelessDeviceCount);
  ReleaseMutex(WirelessLock);
  Device^.Adapter := RegisterNetworkAdapter(NetworkRoutines, Device, EthernetAddress, Description);
  if Device^.Adapter = nil then
    Exit;
  Announce(Device);
  Result := Device;
end;

procedure InitializeWirelessLock;
begin
  if not WirelessLockReady then
  begin
    InitializeMutex(WirelessLock);
    WirelessLockReady := True;
  end;
end;

function EnterUnlockedCall(Device: PWirelessDevice): Boolean;
begin
  AtomicIncrement(Device^.UnlockedCalls);
  Result := not Device^.Detached;
  if not Result then
    AtomicDecrement(Device^.UnlockedCalls);
end;

procedure LeaveUnlockedCall(Device: PWirelessDevice);
begin
  AtomicDecrement(Device^.UnlockedCalls);
end;

end.
