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
  Wireless.ManagementProtection;

const
  MaximumWirelessDevices = 4;
  ReceiveQueueCapacity = 64;

  { TWirelessDevice.Pending (driver notifications for the thread). }
  PendingScanDone = $01;
  PendingScanAborted = $02;
  PendingConnectionLost = $04;
  PendingRadioChanged = $08;
  PendingFirmwareFailed = $10;
  PendingRegulatoryHint = $20;

type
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
    Context: Pointer;
    Capabilities: TWirelessCapabilities;
    Address: TWirelessAddress;
    Description: array[0..47] of Char;
    Adapter: PNetworkAdapter;
    Events: TWirelessEventQueue;
    Table: PBssTable;

    { The radio. }
    RadioEnabled: Boolean;
    HardwareBlocked: Boolean;
    Failed: Boolean;
    Options: LongWord;

    { The connection (the wireless lock). }
    Phase: TConnectionPhase;
    Target: TAbiWirelessConnect;
    HasTarget: Boolean;
    Current: TBssEntry;
    Deadline: QWord;
    Attempts: Integer;
    Reassociating: Boolean;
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

    { The firmware's country (WirelessRegulatoryHint), for the thread. }
    FirmwareCountry: array[0..1] of Char;
  end;

var
  WirelessLock: TMutex;
  WirelessDeviceCount: Integer;
  WirelessDevices: array[0..MaximumWirelessDevices - 1] of PWirelessDevice;

{ For drivers: registers an adapter (and its network interface, wlanN);
  nil if memory ran out or there are too many. Passive level. }
function RegisterWirelessAdapter(const Routines: TWirelessDriverRoutines; Context: Pointer;
  const Address: TWirelessAddress; Description: PChar; const Capabilities: TWirelessCapabilities): PWirelessDevice;

{ Callbacks for drivers, at dispatch level or below. }
procedure WirelessFrameReceived(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo);
procedure WirelessScanFinished(Device: PWirelessDevice; Aborted: Boolean);
procedure WirelessRadioChanged(Device: PWirelessDevice; HardwareBlocked: Boolean);
procedure WirelessConnectionLost(Device: PWirelessDevice);
procedure WirelessFirmwareFailed(Device: PWirelessDevice);
procedure WirelessTransmitReady(Device: PWirelessDevice);
{ The driver's capabilities changed (the firmware came up later than the
  registration: its NVM gives the channels). The wireless lock held or
  at passive level before any use. }
procedure UpdateWirelessCapabilities(Device: PWirelessDevice; const Capabilities: TWirelessCapabilities);
{ The driver's optional routines (access point, P2P, mesh...); at
  passive level, after RegisterWirelessAdapter. }
procedure SetWirelessDriverExtensions(Device: PWirelessDevice; const Extensions: TWirelessDriverExtensions);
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
{ The protection the device runs (WirelessProtection*). }
function DeviceProtectionFlags(Device: PWirelessDevice): LongWord;

{ The flags of TAbiWirelessAdapter for the device. }
function WirelessAdapterFlags(Device: PWirelessDevice): LongWord;

{ Sets the wireless lock up (once; drivers register while the system
  starts, on one thread). }
procedure InitializeWirelessLock;

{ Set by Wireless.Thread: wakes the thread. }
var
  WakeWirelessThread: procedure = nil;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Wireless.Frames,
  Debug.Output;

function WirelessAdapterFlags(Device: PWirelessDevice): LongWord;
begin
  Result := Device^.Capabilities.Flags and (CapabilityHighThroughput or CapabilityVeryHighThroughput or
    CapabilityHighEfficiency or CapabilityProtectedManagement or CapabilitySae or CapabilitySimulated);
  if Device^.RadioEnabled and not Device^.HardwareBlocked then
    Result := Result or WirelessAdapterRadioOn;
  if Device^.HardwareBlocked then
    Result := Result or WirelessAdapterHardwareBlocked;
  if Device^.Failed then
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

function TransmitEthernet(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Device: PWirelessDevice;
  PreviousLevel: TPriorityLevel;
  DataLength: Integer;
  Tid: Byte;
begin
  Device := PWirelessDevice(Context);
  Result := True;
  { Before the port is authorized frames are dropped, not refused: the
    stack must not wait for a link that has not come. }
  if not Device^.PortAuthorized or not Device^.DataOpen then
    Exit;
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
    end;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function LinkIsUp(Context: Pointer): Boolean;
begin
  Result := PWirelessDevice(Context)^.PortAuthorized;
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
      end;
    WirelessKeyGroup:
      begin
        PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
        SetGroupReplayCounter(Device^.GroupReplay, Key.KeyIndex, @Key.ReceiveSequence[0]);
        ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
        Result := Device^.Routines.SetKey(Device^.Context, Key);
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
end;

procedure ClearDeviceKeys(Device: PWirelessDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  ResetReplayCounters(Device^.PairwiseReplay);
  ResetGroupReplayCounters(Device^.GroupReplay);
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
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
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  if AddressIsGroup(FrameAddress(Frame, 1)^) then
    Result := AcceptGroupPacketNumber(Device^.GroupReplay, KeyIndex, Number)
  else
  begin
    if (Frame[0] and FrameTypeMask) = FrameTypeManagement then
      Counter := ReplayCounterManagement
    else if (Frame[0] and $80) <> 0 then
      Counter := Frame[HeaderLength - QosControlBytes] and $0F
    else
      Counter := ReplayCounterNonQos;
    Result := AcceptPacketNumber(Device^.PairwiseReplay, Counter, Number);
  end;
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
  if not Result then
    AtomicIncrement(Device^.ReplaysDropped);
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

procedure ReceiveData(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  SecurityHeader: Integer;
  Trailer: Integer;
  EthernetType: Word;
  PreviousLevel: TPriorityLevel;
begin
  if not AddressesEqual(FrameAddress(Frame, 2)^, Device^.DataBssid) then
    Exit;
  { The access point may send message 1 of the 4-way handshake right
    behind its association response, before the thread has opened the
    data path: EAPOL from it is queued behind the response all the same
    (only unprotected; the path opens before anything is decrypted). }
  if not Device^.DataOpen then
  begin
    if ((FrameFlags(Frame) and FrameFlagProtected) = 0) and
      (DataEthernetType(Frame, Length, 0) = EthernetTypeEapol) then
      QueueFrame(Device, Frame, Length, Info);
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
  AtomicIncrement(Device^.FramesReceived);
  Device^.LastSignal := Info.SignalDbm;
  if Info.Rate <> 0 then
    Device^.LastReceiveRate := Info.Rate;
  EthernetType := DataEthernetType(Frame, Length, SecurityHeader);
  if EthernetType = EthernetTypeEapol then
  begin
    QueueFrame(Device, Frame, Length, Info);
    Exit;
  end;
  { 802.1X: nothing but EAPOL passes the port until it is authorized. }
  if not Device^.PortAuthorized then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  DataToEthernet(Frame, Length, SecurityHeader, Trailer, Device^.ReceiveScratch, @HandOnEthernet, Device);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
end;

procedure WirelessFrameReceived(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo);
begin
  if (Device = nil) or (Length < ManagementHeaderBytes) then
    Exit;
  case Frame[0] and FrameTypeMask of
    FrameTypeData: ReceiveData(Device, Frame, Length, Info);
    FrameTypeManagement: QueueFrame(Device, Frame, Length, Info);
  end;
end;

procedure WirelessScanFinished(Device: PWirelessDevice; Aborted: Boolean);
begin
  if Aborted then
    AtomicOr(Device^.Pending, PendingScanAborted)
  else
    AtomicOr(Device^.Pending, PendingScanDone);
  Wake;
end;

procedure WirelessRadioChanged(Device: PWirelessDevice; HardwareBlocked: Boolean);
begin
  Device^.HardwareBlocked := HardwareBlocked;
  AtomicOr(Device^.Pending, PendingRadioChanged);
  Wake;
end;

procedure WirelessConnectionLost(Device: PWirelessDevice);
begin
  AtomicOr(Device^.Pending, PendingConnectionLost);
  Wake;
end;

procedure WirelessFirmwareFailed(Device: PWirelessDevice);
begin
  Device^.Failed := True;
  Device^.PortAuthorized := False;
  AtomicOr(Device^.Pending, PendingFirmwareFailed);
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

procedure WirelessRegulatoryHint(Device: PWirelessDevice; Code0, Code1: Char);
begin
  if Device = nil then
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

function RegisterWirelessAdapter(const Routines: TWirelessDriverRoutines; Context: Pointer;
  const Address: TWirelessAddress; Description: PChar; const Capabilities: TWirelessCapabilities): PWirelessDevice;
var
  Device: PWirelessDevice;
  NetworkRoutines: TNetworkDriverRoutines;
  EthernetAddress: TEthernetAddress;
begin
  Result := nil;
  InitializeWirelessLock;
  if WirelessDeviceCount = MaximumWirelessDevices then
    Exit;
  Device := PWirelessDevice(AllocateZeroedKernelMemory(SizeOf(TWirelessDevice)));
  if Device = nil then
    Exit;
  Device^.Routines := Routines;
  Device^.Context := Context;
  Device^.Capabilities := Capabilities;
  Device^.Address := Address;
  CopyText(@Device^.Description[0], Description, SizeOf(Device^.Description));
  Device^.RadioEnabled := True;
  Device^.Options := WirelessOptionRoaming or WirelessOptionPowerSave or WirelessOptionBackgroundScan;
  Device^.Table := PBssTable(AllocateZeroedKernelMemory(SizeOf(TBssTable)));
  Device^.Queue := PQueuedFrame(AllocateZeroedKernelMemory(ReceiveQueueCapacity * SizeOf(TQueuedFrame)));
  Device^.TransmitBuffer := PByte(AllocateZeroedKernelMemory(MaximumWirelessFrameBytes));
  Device^.ReceiveScratch := PByte(AllocateZeroedKernelMemory(MaximumWirelessFrameBytes));
  if (Device^.Table = nil) or (Device^.Queue = nil) or (Device^.TransmitBuffer = nil) or
    (Device^.ReceiveScratch = nil) or not InitializeEventQueue(Device^.Events) then
    Exit;
  NetworkRoutines.Transmit := @TransmitEthernet;
  NetworkRoutines.LinkUp := @LinkIsUp;
  NetworkRoutines.Kind := NetworkAdapterKindWireless;
  NetworkRoutines.SetMulticastFilter := nil;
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

end.
