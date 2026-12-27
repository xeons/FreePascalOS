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
  { A FullMAC driver's reports (Report*, under ReportLock). }
  PendingConnectDone = $80;
  PendingExternalAuthentication = $100;
  PendingDisconnected = $200;
  PendingRoamed = $400;
  FullMacResponseCapacity = 512;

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

    { A FullMAC driver's last connect result, roam or disconnection
      (WirelessConnectDone, WirelessRoamed, WirelessDisconnected), for
      the thread. }
    ReportLock: TSpinLock;
    ReportStatus: Word;
    ReportReason: Word;
    ReportLocallyGenerated: Boolean;
    ReportBssid: TWirelessAddress;
    ReportResponseLength: Integer;
    ReportResponse: array[0..FullMacResponseCapacity - 1] of Byte;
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
{ A FullMAC driver's reports (cfg80211_connect_done, cfg80211_roamed,
  cfg80211_external_auth_request, cfg80211_disconnected): Status is the
  802.11 status (0: associated), Bssid the access point, Elements the
  association response's elements. Passive or dispatch level; the
  thread acts on them. }
procedure WirelessConnectDone(Device: PWirelessDevice; Status: Word; const Bssid: TWirelessAddress; Elements: PByte;
  Length: Integer);
procedure WirelessRoamed(Device: PWirelessDevice; const Bssid: TWirelessAddress; Elements: PByte; Length: Integer);
procedure WirelessExternalAuthenticationRequested(Device: PWirelessDevice; const Bssid: TWirelessAddress);
procedure WirelessDisconnected(Device: PWirelessDevice; Reason: Word; LocallyGenerated: Boolean);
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

{ Wakes the wireless thread (once it set WakeWirelessThread). }
procedure WakeWirelessLayer;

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
  Debug.Output,
  Wireless.DeviceTransmit,
  Wireless.DeviceProtection,
  Wireless.DeviceReceive;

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

procedure WakeWirelessLayer;
begin
  if Assigned(WakeWirelessThread) then
    WakeWirelessThread;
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
  WakeWirelessLayer;
end;

procedure WirelessRadioChanged(Device: PWirelessDevice; HardwareBlocked: Boolean);
begin
  if Device^.Detached then
    Exit;
  Device^.HardwareBlocked := HardwareBlocked;
  AtomicOr(Device^.Pending, PendingRadioChanged);
  WakeWirelessLayer;
end;

procedure WirelessConnectionLost(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  AtomicOr(Device^.Pending, PendingConnectionLost);
  WakeWirelessLayer;
end;

procedure Report(Device: PWirelessDevice; Pending: PtrUInt; Status, Reason: Word; LocallyGenerated: Boolean;
  const Bssid: TWirelessAddress; Elements: PByte; Length: Integer);
var
  PreviousLevel: TPriorityLevel;
begin
  if (Device = nil) or Device^.Detached then
    Exit;
  if (Elements = nil) or (Length < 0) then
    Length := 0;
  if Length > FullMacResponseCapacity then
    Length := FullMacResponseCapacity;
  PreviousLevel := AcquireSpinLock(Device^.ReportLock);
  Device^.ReportStatus := Status;
  Device^.ReportReason := Reason;
  Device^.ReportLocallyGenerated := LocallyGenerated;
  Device^.ReportBssid := Bssid;
  Device^.ReportResponseLength := Length;
  if Length > 0 then
    CopyMemory(@Device^.ReportResponse[0], Elements, Length);
  ReleaseSpinLock(Device^.ReportLock, PreviousLevel);
  AtomicOr(Device^.Pending, Pending);
  WakeWirelessLayer;
end;

procedure WirelessConnectDone(Device: PWirelessDevice; Status: Word; const Bssid: TWirelessAddress; Elements: PByte;
  Length: Integer);
begin
  Report(Device, PendingConnectDone, Status, 0, False, Bssid, Elements, Length);
end;

procedure WirelessRoamed(Device: PWirelessDevice; const Bssid: TWirelessAddress; Elements: PByte; Length: Integer);
begin
  Report(Device, PendingRoamed, 0, 0, False, Bssid, Elements, Length);
end;

procedure WirelessExternalAuthenticationRequested(Device: PWirelessDevice; const Bssid: TWirelessAddress);
begin
  Report(Device, PendingExternalAuthentication, 0, 0, False, Bssid, nil, 0);
end;

procedure WirelessDisconnected(Device: PWirelessDevice; Reason: Word; LocallyGenerated: Boolean);
var
  NoAddress: TWirelessAddress;
begin
  FillMemory(@NoAddress[0], 6, 0);
  Report(Device, PendingDisconnected, 0, Reason, LocallyGenerated, NoAddress, nil, 0);
end;

procedure WirelessFirmwareFailed(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  Device^.Failed := True;
  Device^.PortAuthorized := False;
  AtomicOr(Device^.Pending, PendingFirmwareFailed);
  WakeWirelessLayer;
end;

procedure WirelessFirmwareRecovered(Device: PWirelessDevice);
begin
  if Device^.Detached then
    Exit;
  AtomicOr(Device^.Pending, PendingFirmwareRecovered);
  WakeWirelessLayer;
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
  WakeWirelessLayer;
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
  WakeWirelessLayer;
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
