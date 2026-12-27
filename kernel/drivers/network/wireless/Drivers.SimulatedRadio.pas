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
  Simulated 802.11 radios (the "simradio" boot option; "simradio=N" for
  N of them, up to four), for testing the whole wireless stack where
  there is no Wi-Fi hardware (QEMU). Written for this system; like
  Linux's mac80211_hwsim in purpose only.

  Each radio is an adapter (wlan0, wlan1..., "Simulated radio", address
  02:00:00:00:0N:00) on one shared medium, with up to
  MaximumAccessPoints simulated access points that a user-mode program
  plays (wifisim: probes, authentication, association, the access
  point's side of the 4-way handshake, SAE, EAP, FT, DHCP). The program
  adds access points (WirelessSimulatorAddAccessPoint: a BSSID, a
  frequency and the signal the stations hear), sends their frames
  (WirelessSimulatorTransmit) and reads what they receive from the
  simulator's event queue. A radio may also be an access point itself
  (TWirelessDriverExtensions: access point mode, its beacons sent every
  beacon interval), which the other radios hear like wifisim's.

  The medium: a radio hears what is sent on a channel it scans, is
  joined to, or runs its access point on, when addressed to it or to a
  group; beacons and probe responses only while scanning that channel
  or from the access point it is joined to. A station's frames go to
  the access point (wifisim's or a radio's) they are addressed to;
  probe requests to every access point on the channels scanned.

  Protection: the radio stands in for hardware crypto that decrypts but
  checks neither packet numbers nor BIP (the 802.11 layer does both):
  wifisim puts real CCMP headers (packet numbers) and MMEs in what it
  sends. Once both sides installed keys, a data frame goes "protected"
  only if the receiver holds the same key for the sender (the pairwise
  key both derived, or the group key the access point sent): otherwise
  it is dropped and counted, as a frame that does not decrypt. So the
  keys each side derived are compared on every frame, without ciphering.
  WirelessSimulatorRegulatoryHint plays a firmware's location-aware
  regulatory report.

  The multicast filter, as a Wi-Fi firmware's (iwlwifi's MCAST_FILTER_CMD):
  once the stack handed a radio its group addresses, a station drops
  group-addressed data whose destination is neither broadcast nor one
  of them (or passes all when the stack asked for all); before that it
  passes all, as the Intel driver does. So a group the stack forgot to
  give the driver (the solicited-node group of an IPv6 address: the
  router's neighbour solicitations) is lost here as on the hardware.
  wifi stats shows the filter (the driver's counters).
}
unit Drivers.SimulatedRadio;

{$mode objfpc}
{$pointermath on}

interface

{ Starts the simulated radios if the simradio option is set; returns how
  many. }
function InitializeSimulatedRadio: Integer;

{ For the simulated radio's node driver (Drivers.SimulatedRadioNode, the
  tests' ACPI device FPOS0003): a radio numbered Number registered as the
  current ledger owner's, the one it stopped before taken again (nil if
  none could be made); its stop unregisters the adapter, cancels its
  timers and leaves it on the medium, silent, until then. The records
  are the medium's (the kernel's). }
function StartNodeRadio(Number: Integer): Pointer;
procedure StopNodeRadio(Radio: Pointer);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Options,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Frames,
  Wireless.Devices,
  Wireless.EventQueues,
  Wireless.SimulatorHooks,
  Wireless.AdapterRemoval,
  Kernel.LedgerOwners,
  Debug.Output;

const
  MaximumRadios = 4;
  MaximumAccessPoints = 24;
  MaximumPeers = 8;
  ScanMilliseconds = 250;
  { What one radio hears of another. }
  RadioSignalDbm = -45;
  { Group addresses the filter holds (more: all pass). }
  MaximumFilterAddresses = 64;

type
  TSimulatedKey = record
    Installed: Boolean;
    Cipher: LongWord;
    Length: LongWord;
    Bytes: array[0..31] of Byte;
  end;

  PSimulatedKey = ^TSimulatedKey;

  { The pairwise keys a node holds, by peer. }
  TPeerKey = record
    InUse: Boolean;
    Address: TWirelessAddress;
    Key: TSimulatedKey;
  end;

  TKeyTable = record
    Peers: array[0..MaximumPeers - 1] of TPeerKey;
    { An access point's group key (what it sends), or a station's (what
      its access point sends). }
    Group: TSimulatedKey;
  end;

  PKeyTable = ^TKeyTable;

  TAccessPoint = record
    InUse: Boolean;
    Bssid: TWirelessAddress;
    Frequency: LongWord;
    SignalDbm: LongInt;
    Keys: TKeyTable;
  end;

  PSimulatedRadio = ^TSimulatedRadio;
  TSimulatedRadio = record
    Number: Integer;
    { Its node driver stopped it (StopNodeRadio): it hears and sends
      nothing until started again. }
    Gone: Boolean;
    OwnerNode: LongWord;
    Address: TWirelessAddress;
    Device: PWirelessDevice;
    RadioOn: Boolean;
    Mode: LongWord;
    Scanning: Boolean;
    ScanCount: Integer;
    ScanFrequencies: array[0..MaximumScanChannels - 1] of Word;
    Joined: Boolean;
    JoinedBssid: TWirelessAddress;
    JoinedFrequency: LongWord;
    Keys: TKeyTable;
    { Access point mode. }
    Beaconing: Boolean;
    ApFrequency: LongWord;
    BeaconInterval: Word;
    BeaconLength: Integer;
    Beacon: array[0..MaximumWirelessFrameBytes - 1] of Byte;
    BeaconTimer: TTimer;
    BeaconCall: TDeferredCall;
    ScanTimer: TTimer;
    ScanCall: TDeferredCall;
    Buffer: array[0..MaximumWirelessFrameBytes - 1] of Byte;
    { The multicast filter (under the medium's lock): set once the stack
      gave its groups; all passed when it asked for all. }
    FilterKnown: Boolean;
    FilterAll: Boolean;
    FilterCount: Integer;
    FilterAddresses: array[0..MaximumFilterAddresses - 1] of TWirelessAddress;
    { The driver's counters (wifi stats). }
    Counters: TAbiWirelessDriverCounters;
  end;

  TMedium = record
    Lock: TSpinLock;
    RadioCount: Integer;
    Radios: array[0..MaximumRadios - 1] of PSimulatedRadio;
    AccessPoints: array[0..MaximumAccessPoints - 1] of TAccessPoint;
    Events: TWirelessEventQueue;
    Dropped: Int64;
  end;

var
  Medium: ^TMedium;

{ --- Keys -------------------------------------------------------------- }

function PeerKey(var Table: TKeyTable; const Address: TWirelessAddress; Create: Boolean): PSimulatedKey;
var
  Index, Free: Integer;
begin
  Free := -1;
  for Index := 0 to MaximumPeers - 1 do
    if Table.Peers[Index].InUse and AddressesEqual(Table.Peers[Index].Address, Address) then
      Exit(@Table.Peers[Index].Key)
    else if not Table.Peers[Index].InUse and (Free < 0) then
      Free := Index;
  Result := nil;
  if Create and (Free >= 0) then
  begin
    FillMemory(@Table.Peers[Free], SizeOf(TPeerKey), 0);
    Table.Peers[Free].InUse := True;
    Table.Peers[Free].Address := Address;
    Result := @Table.Peers[Free].Key;
  end;
end;

function KeysMatch(First, Second: PSimulatedKey): Boolean;
begin
  Result := (First <> nil) and (Second <> nil) and First^.Installed and Second^.Installed and
    (First^.Cipher = Second^.Cipher) and (First^.Length = Second^.Length) and
    MemoryIsEqual(@First^.Bytes[0], @Second^.Bytes[0], First^.Length);
end;

procedure StoreKey(Target: PSimulatedKey; Cipher, Length: LongWord; Bytes: PByte);
begin
  if Target = nil then
    Exit;
  Target^.Installed := Length > 0;
  Target^.Cipher := Cipher;
  Target^.Length := Length;
  if Length > 0 then
    CopyMemory(@Target^.Bytes[0], Bytes, Length);
end;

{ --- The medium ------------------------------------------------------ }

function Scanned(Radio: PSimulatedRadio; Frequency: LongWord): Boolean;
var
  Index: Integer;
begin
  if not Radio^.Scanning then
    Exit(False);
  for Index := 0 to Radio^.ScanCount - 1 do
    if Radio^.ScanFrequencies[Index] = Frequency then
      Exit(True);
  Result := False;
end;

function Listens(Radio: PSimulatedRadio; Frequency: LongWord): Boolean;
begin
  Result := Radio^.RadioOn and (Scanned(Radio, Frequency) or (Radio^.Joined and (Radio^.JoinedFrequency = Frequency)) or
    (Radio^.Beaconing and (Radio^.ApFrequency = Frequency)));
end;

function FindAccessPoint(const Bssid: TWirelessAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumAccessPoints - 1 do
    if Medium^.AccessPoints[Index].InUse and AddressesEqual(Medium^.AccessPoints[Index].Bssid, Bssid) then
      Exit(Index);
  Result := -1;
end;

function FindRadio(const Address: TWirelessAddress): PSimulatedRadio;
var
  Index: Integer;
begin
  for Index := 0 to Medium^.RadioCount - 1 do
    if not Medium^.Radios[Index]^.Gone and AddressesEqual(Medium^.Radios[Index]^.Address, Address) then
      Exit(Medium^.Radios[Index]);
  Result := nil;
end;

procedure DeliverToAccessPoint(Index: Integer; Frame: PByte; Length: Integer; Protected: Boolean);
var
  Header: TWirelessEventHeader;
begin
  FillMemory(@Header, SizeOf(Header), 0);
  Header.Kind := WirelessEventSimulatorFrame;
  Header.Status := Index;
  Header.Frequency := Medium^.AccessPoints[Index].Frequency;
  Header.SignalDbm := Medium^.AccessPoints[Index].SignalDbm;
  CopyMemory(@Header.Bssid[0], @Medium^.AccessPoints[Index].Bssid[0], 6);
  if Protected then
    Header.Flags := WirelessFrameProtected;
  PostEvent(Medium^.Events, Header, Frame, Length);
end;

{ A frame Sender's keys protect (or not) reaching Receiver: dropped when
  the receiver does not hold the same key. Decrypted: what the receiver
  is told. }
function KeysAllow(var SenderKeys, ReceiverKeys: TKeyTable; const SenderAddress, ReceiverAddress: TWirelessAddress;
  Group: Boolean; out Decrypted: Boolean): Boolean;
var
  Sending, Receiving: PSimulatedKey;
begin
  Decrypted := False;
  if Group then
  begin
    Sending := @SenderKeys.Group;
    Receiving := @ReceiverKeys.Group;
  end
  else
  begin
    Sending := PeerKey(SenderKeys, ReceiverAddress, False);
    Receiving := PeerKey(ReceiverKeys, SenderAddress, False);
  end;
  if (Sending = nil) or not Sending^.Installed then
    Exit(True);
  Result := KeysMatch(Sending, Receiving);
  Decrypted := Result;
end;

{ The multicast filter passes a group-addressed data frame to Radio
  (a station's; an access point's own radio takes every group). Under
  the medium's lock. }
function FilterPasses(Radio: PSimulatedRadio; const Destination: TWirelessAddress): Boolean;
const
  Broadcast: TWirelessAddress = ($FF, $FF, $FF, $FF, $FF, $FF);
var
  Index: Integer;
begin
  if Radio^.Beaconing or not Radio^.FilterKnown or Radio^.FilterAll or AddressesEqual(Destination, Broadcast) then
    Exit(True);
  for Index := 0 to Radio^.FilterCount - 1 do
    if AddressesEqual(Radio^.FilterAddresses[Index], Destination) then
      Exit(True);
  Result := False;
end;

{ What Radio receives of a frame sent on Frequency by a node with its
  key table (nil: unprotected) and the signal it is heard at. }
procedure DeliverToRadio(Radio: PSimulatedRadio; Frame: PByte; Length: Integer; Frequency: LongWord;
  SignalDbm: LongInt; SenderKeys: PKeyTable; const SenderAddress: TWirelessAddress);
var
  Info: TWirelessReceiveInfo;
  Kind: Byte;
  Group, Allowed, Decrypted: Boolean;
  Copy: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  PreviousLevel: TPriorityLevel;
begin
  if Radio^.Gone or not Listens(Radio, Frequency) or (Length < ManagementHeaderBytes) or
    (Length > MaximumWirelessFrameBytes) then
    Exit;
  Group := AddressIsGroup(FrameAddress(Frame, 1)^);
  if not Group and not AddressesEqual(FrameAddress(Frame, 1)^, Radio^.Address) then
    Exit;
  FillMemory(@Info, SizeOf(Info), 0);
  Info.Frequency := Frequency;
  Info.SignalDbm := SignalDbm;
  Info.Rate := 12010;
  Kind := FrameKind(Frame);
  if (Kind = FrameBeacon) or (Kind = FrameProbeResponse) then
  begin
    { A mesh point hears the beacons of its channel (its peers'). }
    if not Scanned(Radio, Frequency) and
      not (Radio^.Joined and AddressesEqual(Radio^.JoinedBssid, FrameAddress(Frame, 3)^)) and
      not (Radio^.Beaconing and (Radio^.Mode = WirelessModeMesh) and (Radio^.ApFrequency = Frequency)) then
      Exit;
    WirelessFrameReceived(Radio^.Device, Frame, Length, Info);
    Exit;
  end;
  { A station takes the rest only from the access point it joined. }
  if not Radio^.Beaconing and (not Radio^.Joined or not AddressesEqual(Radio^.JoinedBssid, FrameAddress(Frame, 2)^))
    and (Kind <> FrameProbeRequest) then
    Exit;
  if Radio^.Beaconing and (Kind = FrameProbeRequest) and not Scanned(Radio, Frequency) and
    (Radio^.ApFrequency <> Frequency) then
    Exit;
  { Group data the multicast filter does not pass. }
  if Group and ((Frame[0] and FrameTypeMask) = FrameTypeData) then
  begin
    PreviousLevel := AcquireSpinLock(Medium^.Lock);
    Allowed := FilterPasses(Radio, FrameAddress(Frame, 1)^);
    ReleaseSpinLock(Medium^.Lock, PreviousLevel);
    if not Allowed then
      Exit;
  end;
  { Protected data and management frames: the receiver must hold the
    sender's key. }
  Allowed := True;
  Decrypted := False;
  if SenderKeys <> nil then
  begin
    PreviousLevel := AcquireSpinLock(Medium^.Lock);
    if ((Frame[0] and FrameTypeMask) = FrameTypeData) or ((FrameFlags(Frame) and FrameFlagProtected) <> 0) then
      Allowed := KeysAllow(SenderKeys^, Radio^.Keys, SenderAddress, Radio^.Address, Group and
        ((Frame[0] and FrameTypeMask) = FrameTypeData), Decrypted);
    ReleaseSpinLock(Medium^.Lock, PreviousLevel);
  end;
  if not Allowed then
  begin
    AtomicIncrement(Medium^.Dropped);
    Exit;
  end;
  if Decrypted then
  begin
    { Frames that carry their CCMP header already (wifisim's) leave it
      for the replay check; the radios' own do not have one. }
    if (FrameFlags(Frame) and FrameFlagProtected) <> 0 then
      Info.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent
    else
    begin
      CopyMemory(@Copy[0], Frame, Length);
      Copy[1] := Copy[1] or FrameFlagProtected;
      Info.Flags := ReceiveDecrypted;
      WirelessFrameReceived(Radio^.Device, @Copy[0], Length, Info);
      Exit;
    end;
  end;
  WirelessFrameReceived(Radio^.Device, Frame, Length, Info);
end;

{ A frame a radio sends: to wifisim's access point it is addressed to
  (probe requests to all on the channels scanned), and to the other
  radios. }
procedure SendFromRadio(Radio: PSimulatedRadio; Frame: PByte; Length: Integer; Protected: Boolean;
  Plain: Boolean = False);
var
  Index: Integer;
  Frequency: LongWord;
  Other: PSimulatedRadio;
  Allowed, Decrypted: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if Radio^.Beaconing then
    Frequency := Radio^.ApFrequency
  else
    Frequency := Radio^.JoinedFrequency;
  if FrameKind(Frame) = FrameProbeRequest then
  begin
    for Index := 0 to MaximumAccessPoints - 1 do
      if Medium^.AccessPoints[Index].InUse and Scanned(Radio, Medium^.AccessPoints[Index].Frequency) then
        DeliverToAccessPoint(Index, Frame, Length, False);
    for Index := 0 to Medium^.RadioCount - 1 do
    begin
      Other := Medium^.Radios[Index];
      if (Other <> Radio) and Other^.Beaconing and Scanned(Radio, Other^.ApFrequency) then
        DeliverToRadio(Other, Frame, Length, Other^.ApFrequency, RadioSignalDbm, nil, Radio^.Address);
    end;
    Exit;
  end;
  Index := FindAccessPoint(FrameAddress(Frame, 1)^);
  if Index >= 0 then
  begin
    if Medium^.AccessPoints[Index].Frequency <> Frequency then
      Exit;
    Allowed := True;
    Decrypted := False;
    if not Plain and (Protected or ((Frame[0] and FrameTypeMask) = FrameTypeData)) then
    begin
      PreviousLevel := AcquireSpinLock(Medium^.Lock);
      Allowed := KeysAllow(Radio^.Keys, Medium^.AccessPoints[Index].Keys, Radio^.Address,
        Medium^.AccessPoints[Index].Bssid, False, Decrypted);
      ReleaseSpinLock(Medium^.Lock, PreviousLevel);
    end;
    if Allowed then
      DeliverToAccessPoint(Index, Frame, Length, Decrypted)
    else
      AtomicIncrement(Medium^.Dropped);
    Exit;
  end;
  for Index := 0 to Medium^.RadioCount - 1 do
  begin
    Other := Medium^.Radios[Index];
    if Other = Radio then
      Continue;
    if Plain then
      DeliverToRadio(Other, Frame, Length, Frequency, RadioSignalDbm, nil, Radio^.Address)
    else
      DeliverToRadio(Other, Frame, Length, Frequency, RadioSignalDbm, @Radio^.Keys, Radio^.Address);
  end;
end;

{ --- The radios' routines (the wireless lock held) ------------------ }

procedure SendProbes(Radio: PSimulatedRadio; const Request: TWirelessScanRequest);
var
  SsidIndex: Integer;
  Length: Integer;
  Rates: array[0..3] of Byte = ($82, $84, $8B, $96);
begin
  Length := BuildProbeRequest(@Radio^.Buffer[0], Radio^.Address, nil, 0, @Rates[0], 4, nil, 0, 0);
  SendFromRadio(Radio, @Radio^.Buffer[0], Length, False);
  for SsidIndex := 0 to Request.SsidCount - 1 do
  begin
    Length := BuildProbeRequest(@Radio^.Buffer[0], Radio^.Address, @Request.Ssids[SsidIndex, 0],
      Request.SsidLengths[SsidIndex], @Rates[0], 4, nil, 0, 0);
    SendFromRadio(Radio, @Radio^.Buffer[0], Length, False);
  end;
end;

function StartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Radio: PSimulatedRadio;
  Index: Integer;
begin
  Radio := PSimulatedRadio(Context);
  if not Radio^.RadioOn then
    Exit(False);
  Radio^.ScanCount := Request.ChannelCount;
  for Index := 0 to Request.ChannelCount - 1 do
    Radio^.ScanFrequencies[Index] := Request.Frequencies[Index];
  Radio^.Scanning := True;
  SendProbes(Radio, Request);
  SetTimer(Radio^.ScanTimer, ScanMilliseconds, Radio^.ScanCall);
  Result := True;
end;

procedure ScanEnded(Context: Pointer);
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  if not Radio^.Scanning then
    Exit;
  Radio^.Scanning := False;
  WirelessScanFinished(Radio^.Device, False);
end;

procedure StopScan(Context: Pointer);
begin
  CancelTimer(PSimulatedRadio(Context)^.ScanTimer);
  PSimulatedRadio(Context)^.Scanning := False;
end;

function JoinNetwork(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Radio^.Joined := True;
  Radio^.JoinedBssid := Join.Bssid;
  Radio^.JoinedFrequency := Join.Frequency;
  Result := True;
end;

procedure RemoveKeys(Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  FillMemory(@PSimulatedRadio(Context)^.Keys, SizeOf(TKeyTable), 0);
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
end;

procedure Leave(Context: Pointer);
begin
  PSimulatedRadio(Context)^.Joined := False;
  RemoveKeys(Context);
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Result := Radio^.Joined and AddressesEqual(Association.Bssid, Radio^.JoinedBssid);
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Result := Radio^.RadioOn;
  if Result then
    SendFromRadio(Radio, Frame, Length, (FrameFlags(Frame) and FrameFlagProtected) <> 0);
end;

function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Result := True;
  if not Radio^.RadioOn or not (Radio^.Joined or Radio^.Beaconing) then
    Exit;
  { Unprotected EAPOL (the first handshake frames) goes before the keys. }
  SendFromRadio(Radio, Frame, Length, False, (Flags and TransmitNoEncryption) <> 0);
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Radio: PSimulatedRadio;
  PreviousLevel: TPriorityLevel;
begin
  Radio := PSimulatedRadio(Context);
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  case Key.Kind of
    WirelessKeyPairwise: StoreKey(PeerKey(Radio^.Keys, Key.Address, True), Key.Cipher, Key.KeyLength, @Key.Key[0]);
    WirelessKeyGroup: StoreKey(@Radio^.Keys.Group, Key.Cipher, Key.KeyLength, @Key.Key[0]);
  end;
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
  Result := True;
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Radio^.RadioOn := Enabled;
  if not Enabled then
  begin
    Radio^.Joined := False;
    StopScan(Context);
  end;
  Result := True;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
begin
end;

procedure GetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
var
  Radio: PSimulatedRadio;
  Index: Integer;
begin
  Radio := PSimulatedRadio(Context);
  FillMemory(@Info, SizeOf(Info), 0);
  if not Radio^.Joined then
    Exit;
  Index := FindAccessPoint(Radio^.JoinedBssid);
  if Index >= 0 then
    Info.SignalDbm := Medium^.AccessPoints[Index].SignalDbm
  else if FindRadio(Radio^.JoinedBssid) <> nil then
    Info.SignalDbm := RadioSignalDbm
  else
    Exit;
  Info.TransmitRate := 12010;
  Info.ReceiveRate := 12010;
end;

procedure SetMulticastFilter(Context: Pointer; Addresses: PByte; Count: Integer; AllMulticast: Boolean);
var
  Radio: PSimulatedRadio;
  PreviousLevel: TPriorityLevel;
begin
  Radio := PSimulatedRadio(Context);
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  Radio^.FilterKnown := True;
  Radio^.FilterAll := AllMulticast or (Count > MaximumFilterAddresses) or (Count < 0);
  if Radio^.FilterAll then
    Count := 0;
  Radio^.FilterCount := Count;
  if Count > 0 then
    CopyMemory(@Radio^.FilterAddresses[0], Addresses, Count * SizeOf(TWirelessAddress));
  Inc(Radio^.Counters.MulticastFilterSent);
  Radio^.Counters.MulticastFilterEntries := Count;
  Radio^.Counters.MulticastFilterPassAll := Ord(Radio^.FilterAll);
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
end;

{ The filter's state, as a driver reports it. }
procedure GetStatistics(Context: Pointer; out Counters: TAbiWirelessDriverCounters);
var
  Radio: PSimulatedRadio;
  PreviousLevel: TPriorityLevel;
begin
  Radio := PSimulatedRadio(Context);
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  Counters := Radio^.Counters;
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
end;

{ --- Access point mode ------------------------------------------------ }

function SetMode(Context: Pointer; Mode: LongWord): Boolean;
begin
  PSimulatedRadio(Context)^.Mode := Mode;
  Result := True;
end;

procedure SendBeacon(Context: Pointer);
var
  Radio: PSimulatedRadio;
  Index: Integer;
begin
  Radio := PSimulatedRadio(Context);
  if not Radio^.Beaconing or not Radio^.RadioOn then
    Exit;
  for Index := 0 to Medium^.RadioCount - 1 do
    if Medium^.Radios[Index] <> Radio then
      DeliverToRadio(Medium^.Radios[Index], @Radio^.Beacon[0], Radio^.BeaconLength, Radio^.ApFrequency,
        RadioSignalDbm, nil, Radio^.Address);
  SetTimer(Radio^.BeaconTimer, Radio^.BeaconInterval, Radio^.BeaconCall);
end;

function StartAccessPoint(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Result := (Parameters.BeaconLength > 0) and (Parameters.BeaconLength <= MaximumWirelessFrameBytes);
  if not Result then
    Exit;
  CopyMemory(@Radio^.Beacon[0], Parameters.Beacon, Parameters.BeaconLength);
  Radio^.BeaconLength := Parameters.BeaconLength;
  Radio^.ApFrequency := Parameters.Frequency;
  Radio^.BeaconInterval := Parameters.BeaconInterval;
  if Radio^.BeaconInterval < 20 then
    Radio^.BeaconInterval := 100;
  Radio^.Beaconing := True;
  SetTimer(Radio^.BeaconTimer, Radio^.BeaconInterval, Radio^.BeaconCall);
end;

procedure StopAccessPoint(Context: Pointer);
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Radio^.Beaconing := False;
  CancelTimer(Radio^.BeaconTimer);
  RemoveKeys(Context);
end;

function UpdateBeacon(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Result := (Length > 0) and (Length <= MaximumWirelessFrameBytes);
  if Result then
  begin
    CopyMemory(@Radio^.Beacon[0], Beacon, Length);
    Radio^.BeaconLength := Length;
  end;
end;

function AddStation(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
begin
  Result := True;
end;

procedure RemoveStation(Context: Pointer; const Address: TWirelessAddress);
var
  Key: PSimulatedKey;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  Key := PeerKey(PSimulatedRadio(Context)^.Keys, Address, False);
  if Key <> nil then
    FillMemory(Key, SizeOf(TSimulatedKey), 0);
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
end;

procedure SetStationAuthorized(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
begin
end;

function SetChannel(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;
var
  Radio: PSimulatedRadio;
begin
  Radio := PSimulatedRadio(Context);
  Radio^.ApFrequency := Frequency;
  Result := True;
end;

{ --- The access points' side (system calls, passive level) ---------- }

function SimulatorCall(Operation: LongWord; Argument: QWord; Data: Pointer; Length: QWord): Int64;
var
  Index, RadioIndex: Integer;
  Point: PAbiSimulatedAccessPoint;
  Key: PAbiWirelessKey;
  PreviousLevel: TPriorityLevel;
  Code: PChar;
  Target: PSimulatedKey;
begin
  Result := 0;
  if Operation = WirelessSimulatorAddAccessPoint then
  begin
    if Length < SizeOf(TAbiSimulatedAccessPoint) then
      Exit(-ErrorInvalidArgument);
    Point := PAbiSimulatedAccessPoint(Data);
    for Index := 0 to MaximumAccessPoints - 1 do
      if not Medium^.AccessPoints[Index].InUse then
      begin
        FillMemory(@Medium^.AccessPoints[Index], SizeOf(TAccessPoint), 0);
        CopyMemory(@Medium^.AccessPoints[Index].Bssid[0], @Point^.Bssid[0], 6);
        Medium^.AccessPoints[Index].Frequency := Point^.Frequency;
        Medium^.AccessPoints[Index].SignalDbm := Point^.SignalDbm;
        Medium^.AccessPoints[Index].InUse := True;
        DebugBeginMessage;
        DebugWriteTag('simradio');
        DebugWrite('access point ');
        DebugWriteDecimal(Index);
        DebugWrite(' on ');
        DebugWriteDecimal(Point^.Frequency);
        DebugWriteLine(' MHz');
        DebugEndMessage;
        Exit(Index);
      end;
    Exit(-ErrorNoSpace);
  end;
  if Operation = WirelessSimulatorRegulatoryHint then
  begin
    { Argument: the radio; Data: two letters. }
    RadioIndex := Argument;
    if (RadioIndex >= Medium^.RadioCount) or (Length < 2) then
      Exit(-ErrorInvalidArgument);
    Code := PChar(Data);
    WirelessRegulatoryHint(Medium^.Radios[RadioIndex]^.Device, Code[0], Code[1]);
    Exit(0);
  end;
  if Argument >= MaximumAccessPoints then
    Exit(-ErrorNotFound);
  Index := Argument;
  if not Medium^.AccessPoints[Index].InUse then
    Exit(-ErrorNotFound);
  case Operation of
    WirelessSimulatorRemoveAccessPoint:
      Medium^.AccessPoints[Index].InUse := False;
    WirelessSimulatorTransmit:
      for RadioIndex := 0 to Medium^.RadioCount - 1 do
        DeliverToRadio(Medium^.Radios[RadioIndex], PByte(Data), Length, Medium^.AccessPoints[Index].Frequency,
          Medium^.AccessPoints[Index].SignalDbm, @Medium^.AccessPoints[Index].Keys,
          Medium^.AccessPoints[Index].Bssid);
    WirelessSimulatorSetKey:
      begin
        if Length < SizeOf(TAbiWirelessKey) then
          Exit(-ErrorInvalidArgument);
        Key := PAbiWirelessKey(Data);
        if Key^.KeyLength > 32 then
          Exit(-ErrorInvalidArgument);
        PreviousLevel := AcquireSpinLock(Medium^.Lock);
        case Key^.Kind of
          WirelessKeyPairwise:
            begin
              Target := PeerKey(Medium^.AccessPoints[Index].Keys, TWirelessAddress(Key^.Address), Key^.KeyLength > 0);
              StoreKey(Target, Key^.Cipher, Key^.KeyLength, @Key^.Key[0]);
            end;
          WirelessKeyGroup:
            StoreKey(@Medium^.AccessPoints[Index].Keys.Group, Key^.Cipher, Key^.KeyLength, @Key^.Key[0]);
        end;
        ReleaseSpinLock(Medium^.Lock, PreviousLevel);
      end;
    WirelessSimulatorSetSignal:
      Medium^.AccessPoints[Index].SignalDbm := LongInt(Length) - 256;
  else
    Result := -ErrorInvalidArgument;
  end;
end;

{ --- Starting ----------------------------------------------------------- }

procedure AddBand(var Band: TWirelessBand; BandNumber: LongWord; const Channels: array of Word;
  const Rates: array of Byte);
var
  Index: Integer;
begin
  Band.ChannelCount := System.Length(Channels);
  for Index := 0 to High(Channels) do
    Band.Frequencies[Index] := ChannelToFrequency(Channels[Index], BandNumber);
  Band.RateCount := System.Length(Rates);
  for Index := 0 to High(Rates) do
    Band.Rates[Index] := Rates[Index];
end;

procedure DescribeCapabilities(out Capabilities: TWirelessCapabilities);
const
  HtCapabilities: array[0..27] of Byte = (45, 26, $EF, $01, $1B, $FF, $FF, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);
  VhtCapabilities: array[0..13] of Byte = (191, 12, $B2, $01, $80, $33, $FA, $FF, $00, $00, $FA, $FF, $00, $00);
  HeCapabilities: array[0..25] of Byte = (255, 24, 35, $01, $00, $08, $12, $00, $10, $02, $40, $00, $00, $00,
    $00, $00, $00, $00, $00, $FA, $FF, $FA, $FF, $00, $00, $00);
begin
  FillMemory(@Capabilities, SizeOf(Capabilities), 0);
  Capabilities.Flags := CapabilityHighThroughput or CapabilityVeryHighThroughput or CapabilityHighEfficiency or
    CapabilityProtectedManagement or CapabilitySae or CapabilitySimulated or CapabilityScanWhileAssociated or
    CapabilityAccessPoint or CapabilityPeerToPeer or CapabilityMesh;
  AddBand(Capabilities.Bands[0], Band24Gigahertz, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    [2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108]);
  AddBand(Capabilities.Bands[1], Band5Gigahertz, [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116,
    120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165], [12, 18, 24, 36, 48, 72, 96, 108]);
  AddBand(Capabilities.Bands[2], Band6Gigahertz, [5, 21, 37, 53, 69, 85, 101, 117, 133, 149, 165, 181, 197, 213,
    229], [12, 18, 24, 36, 48, 72, 96, 108]);
  Capabilities.HtCapabilitiesLength := SizeOf(HtCapabilities);
  CopyMemory(@Capabilities.HtCapabilities[0], @HtCapabilities[0], SizeOf(HtCapabilities));
  Capabilities.VhtCapabilitiesLength := SizeOf(VhtCapabilities);
  CopyMemory(@Capabilities.VhtCapabilities[0], @VhtCapabilities[0], SizeOf(VhtCapabilities));
  Capabilities.HeCapabilitiesLength := SizeOf(HeCapabilities);
  CopyMemory(@Capabilities.HeCapabilities[0], @HeCapabilities[0], SizeOf(HeCapabilities));
  Capabilities.Ciphers := (1 shl WirelessCipherCcmp128) or (1 shl WirelessCipherCcmp256) or
    (1 shl WirelessCipherGcmp128) or (1 shl WirelessCipherGcmp256) or (1 shl WirelessCipherBipCmac128) or
    (1 shl WirelessCipherBipCmac256) or (1 shl WirelessCipherBipGmac128) or (1 shl WirelessCipherBipGmac256);
  Capabilities.MaximumScanSsids := 4;
end;

{ The radio's record and its timers, the medium's (the kernel's). }
function AllocateRadio(Number: Integer): PSimulatedRadio;
var
  Previous: TLedgerOwner;
begin
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Result := AllocateZeroedKernelMemory(SizeOf(TSimulatedRadio));
  if Result <> nil then
  begin
    Result^.Number := Number;
    InitializeTimer(Result^.ScanTimer);
    InitializeDeferredCall(Result^.ScanCall, @ScanEnded, Result);
    InitializeTimer(Result^.BeaconTimer);
    InitializeDeferredCall(Result^.BeaconCall, @SendBeacon, Result);
  end;
  LeaveLedgerOwner(Previous);
end;

{ Registers Radio's adapter as the current ledger owner's. }
function RegisterRadio(Radio: PSimulatedRadio): Boolean;
var
  Routines: TWirelessDriverRoutines;
  Extensions: TWirelessDriverExtensions;
  Capabilities: TWirelessCapabilities;
begin
  Radio^.Address[0] := $02;
  Radio^.Address[4] := Radio^.Number + 1;
  Radio^.RadioOn := True;
  FillMemory(@Routines, SizeOf(Routines), 0);
  Routines.StartScan := @StartScan;
  Routines.StopScan := @StopScan;
  Routines.Join := @JoinNetwork;
  Routines.Leave := @Leave;
  Routines.Associated := @Associated;
  Routines.PortAuthorized := @PortAuthorized;
  Routines.TransmitManagement := @TransmitManagement;
  Routines.TransmitData := @TransmitData;
  Routines.SetKey := @SetKey;
  Routines.RemoveKeys := @RemoveKeys;
  Routines.SetRadio := @SetRadio;
  Routines.SetPowerSave := @SetPowerSave;
  Routines.GetLinkInfo := @GetLinkInfo;
  Routines.SetMulticastFilter := @SetMulticastFilter;
  Routines.GetStatistics := @GetStatistics;
  DescribeCapabilities(Capabilities);
  CopyMemory(@Capabilities.FirmwareVersion[0], PChar('simulated 2'), 12);
  Radio^.Device := RegisterWirelessAdapter(Routines, Radio, Radio^.Address, 'Simulated radio', Capabilities);
  if Radio^.Device = nil then
    Exit(False);
  FillMemory(@Extensions, SizeOf(Extensions), 0);
  Extensions.SetMode := @SetMode;
  Extensions.StartAccessPoint := @StartAccessPoint;
  Extensions.StopAccessPoint := @StopAccessPoint;
  Extensions.UpdateBeacon := @UpdateBeacon;
  Extensions.AddStation := @AddStation;
  Extensions.RemoveStation := @RemoveStation;
  Extensions.SetStationAuthorized := @SetStationAuthorized;
  Extensions.SetChannel := @SetChannel;
  SetWirelessDriverExtensions(Radio^.Device, Extensions);
  Result := True;
end;

function CreateRadio(Number: Integer): PSimulatedRadio;
begin
  Result := AllocateRadio(Number);
  if (Result <> nil) and not RegisterRadio(Result) then
    Result := nil;
end;

{ The medium, once (the kernel's); False if memory ran out. }
function EnsureMedium: Boolean;
var
  Previous: TLedgerOwner;
begin
  if Medium = nil then
  begin
    Previous := EnterLedgerOwner(LedgerOwnerKernel);
    Medium := AllocateZeroedKernelMemory(SizeOf(TMedium));
    if (Medium <> nil) and not InitializeEventQueue(Medium^.Events) then
      Medium := nil;
    LeaveLedgerOwner(Previous);
    if Medium = nil then
      Exit(False);
  end;
  SimulatorEvents := @Medium^.Events;
  SimulatorRequest := @SimulatorCall;
  Result := True;
end;

function StartNodeRadio(Number: Integer): Pointer;
var
  Index: Integer;
  Radio: PSimulatedRadio;
  Owner: LongWord;
begin
  Result := nil;
  if not EnsureMedium then
    Exit;
  Owner := CurrentLedgerOwner;
  Radio := nil;
  for Index := 0 to Medium^.RadioCount - 1 do
    if Medium^.Radios[Index]^.Gone and (Medium^.Radios[Index]^.OwnerNode = Owner) then
      Radio := Medium^.Radios[Index];
  if Radio = nil then
  begin
    if Medium^.RadioCount = MaximumRadios then
      Exit;
    Radio := AllocateRadio(Number);
    if Radio = nil then
      Exit;
    Radio^.OwnerNode := Owner;
    Radio^.Gone := True;
    Medium^.Radios[Medium^.RadioCount] := Radio;
    Inc(Medium^.RadioCount);
  end;
  if not RegisterRadio(Radio) then
    Exit;
  Radio^.Gone := False;
  Result := Radio;
end;

procedure StopNodeRadio(Radio: Pointer);
var
  Simulated: PSimulatedRadio;
  PreviousLevel: TPriorityLevel;
begin
  Simulated := PSimulatedRadio(Radio);
  { The layer first (ieee80211_unregister_hw before the hardware's
    stop): it leaves the network through the radio, then never calls
    it again. }
  UnregisterWirelessAdapter(Simulated^.Device);
  PreviousLevel := AcquireSpinLock(Medium^.Lock);
  Simulated^.Gone := True;
  Simulated^.Beaconing := False;
  Simulated^.Scanning := False;
  Simulated^.Joined := False;
  Simulated^.FilterKnown := False;
  FillMemory(@Simulated^.Keys, SizeOf(Simulated^.Keys), 0);
  ReleaseSpinLock(Medium^.Lock, PreviousLevel);
  CancelTimer(Simulated^.ScanTimer);
  CancelTimer(Simulated^.BeaconTimer);
  CancelDeferredCall(Simulated^.ScanCall);
  CancelDeferredCall(Simulated^.BeaconCall);
end;

function InitializeSimulatedRadio: Integer;
var
  Count: QWord;
  Index: Integer;
  Radio: PSimulatedRadio;
begin
  Result := 0;
  if not GetKernelOptionNumber('simradio', Count) then
  begin
    if not KernelOptionIsSet('simradio') then
      Exit;
    Count := 1;
  end;
  if Count < 1 then
    Count := 1;
  if Count > MaximumRadios then
    Count := MaximumRadios;
  if not EnsureMedium then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if Medium^.RadioCount = MaximumRadios then
      Break;
    Radio := CreateRadio(Index);
    if Radio = nil then
      Break;
    Medium^.Radios[Medium^.RadioCount] := Radio;
    Inc(Medium^.RadioCount);
  end;
  Result := Medium^.RadioCount;
end;

end.
