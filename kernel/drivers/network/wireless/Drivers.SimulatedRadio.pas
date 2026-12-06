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
  A simulated 802.11 radio (the "simradio" boot option), for testing the
  whole wireless stack where there is no Wi-Fi hardware (QEMU). Written
  for this system; like Linux's mac80211_hwsim in purpose only.

  It registers one station adapter (wlanN, "Simulated radio") and a
  medium shared with up to MaximumAccessPoints simulated access points,
  which a user-mode program plays (wifisim: it answers probes,
  authentication and association, runs the access point's side of the
  4-way handshake and SAE, and serves DHCP). The program adds access
  points (WirelessSimulatorAddAccessPoint: a BSSID, a frequency and the
  signal the station hears), sends their frames (WirelessSimulatorTransmit)
  and reads what they receive from the simulator's event queue.

  The medium: the station hears an access point's beacons and probe
  responses while it scans that channel or is joined to it, and its
  other frames when they are addressed to the station (or are group
  frames) and it is joined to it. The station's management frames go to
  the access point they are addressed to (probe requests to every
  access point on the channels scanned), its data frames to the one it
  is joined to.

  Protection: the radio stands in for hardware crypto that decrypts but
  checks neither packet numbers nor BIP (the 802.11 layer does both):
  wifisim puts real CCMP headers (packet numbers) and MMEs in what it
  sends. Once both sides
  installed keys, a data frame goes "protected" only if the receiver
  holds the same key (the pairwise key both derived, or the group key
  the access point sent): otherwise it is dropped and counted, as a
  frame that does not decrypt. So the keys the 4-way handshake derives
  on each side are compared on every frame, without ciphering them.
}
unit Drivers.SimulatedRadio;

{$mode objfpc}
{$pointermath on}

interface

{ Starts the simulated radio if the simradio option is set; returns 1
  if it did. }
function InitializeSimulatedRadio: Integer;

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
  Debug.Output;

const
  MaximumAccessPoints = 16;
  ScanMilliseconds = 250;
  StationAddress: TWirelessAddress = ($02, $00, $00, $00, $01, $00);

type
  TSimulatedKey = record
    Installed: Boolean;
    Cipher: LongWord;
    Length: LongWord;
    Bytes: array[0..31] of Byte;
  end;

  TAccessPoint = record
    InUse: Boolean;
    Bssid: TWirelessAddress;
    Frequency: LongWord;
    SignalDbm: LongInt;
    { The keys the access point installed for the station. }
    Pairwise: TSimulatedKey;
    Group: TSimulatedKey;
  end;

  TSimulatedRadio = record
    Device: PWirelessDevice;
    Lock: TSpinLock;
    AccessPoints: array[0..MaximumAccessPoints - 1] of TAccessPoint;
    Events: TWirelessEventQueue;
    RadioOn: Boolean;
    Scanning: Boolean;
    ScanCount: Integer;
    ScanFrequencies: array[0..MaximumScanChannels - 1] of Word;
    Joined: Boolean;
    JoinedBssid: TWirelessAddress;
    JoinedFrequency: LongWord;
    Pairwise: TSimulatedKey;
    Group: TSimulatedKey;
    ScanTimer: TTimer;
    ScanCall: TDeferredCall;
    Dropped: Int64;
    Buffer: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  end;

var
  Radio: ^TSimulatedRadio;

{ --- The medium ------------------------------------------------------ }

function Scanned(Frequency: LongWord): Boolean;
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

function KeysMatch(const First, Second: TSimulatedKey): Boolean;
begin
  Result := First.Installed and Second.Installed and (First.Cipher = Second.Cipher) and
    (First.Length = Second.Length) and MemoryIsEqual(@First.Bytes[0], @Second.Bytes[0], First.Length);
end;

procedure DeliverToAccessPoint(Index: Integer; Frame: PByte; Length: Integer; Protected: Boolean);
var
  Header: TWirelessEventHeader;
begin
  FillMemory(@Header, SizeOf(Header), 0);
  Header.Kind := WirelessEventSimulatorFrame;
  Header.Status := Index;
  Header.Frequency := Radio^.AccessPoints[Index].Frequency;
  Header.SignalDbm := Radio^.AccessPoints[Index].SignalDbm;
  CopyMemory(@Header.Bssid[0], @Radio^.AccessPoints[Index].Bssid[0], 6);
  if Protected then
    Header.Flags := WirelessFrameProtected;
  PostEvent(Radio^.Events, Header, Frame, Length);
end;

function FindAccessPoint(const Bssid: TWirelessAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumAccessPoints - 1 do
    if Radio^.AccessPoints[Index].InUse and AddressesEqual(Radio^.AccessPoints[Index].Bssid, Bssid) then
      Exit(Index);
  Result := -1;
end;

{ --- The station's routines (the wireless lock held) ---------------- }

procedure SendProbes(const Request: TWirelessScanRequest);
var
  Index, SsidIndex: Integer;
  Length: Integer;
  Rates: array[0..3] of Byte = ($82, $84, $8B, $96);
begin
  for Index := 0 to MaximumAccessPoints - 1 do
  begin
    if not Radio^.AccessPoints[Index].InUse or not Scanned(Radio^.AccessPoints[Index].Frequency) then
      Continue;
    Length := BuildProbeRequest(@Radio^.Buffer[0], StationAddress, nil, 0, @Rates[0], 4, nil, 0, 0);
    DeliverToAccessPoint(Index, @Radio^.Buffer[0], Length, False);
    for SsidIndex := 0 to Request.SsidCount - 1 do
    begin
      Length := BuildProbeRequest(@Radio^.Buffer[0], StationAddress, @Request.Ssids[SsidIndex, 0],
        Request.SsidLengths[SsidIndex], @Rates[0], 4, nil, 0, 0);
      DeliverToAccessPoint(Index, @Radio^.Buffer[0], Length, False);
    end;
  end;
end;

function StartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Index: Integer;
begin
  if not Radio^.RadioOn then
    Exit(False);
  Radio^.ScanCount := Request.ChannelCount;
  for Index := 0 to Request.ChannelCount - 1 do
    Radio^.ScanFrequencies[Index] := Request.Frequencies[Index];
  Radio^.Scanning := True;
  SendProbes(Request);
  SetTimer(Radio^.ScanTimer, ScanMilliseconds, Radio^.ScanCall);
  Result := True;
end;

procedure ScanEnded(Context: Pointer);
begin
  if not Radio^.Scanning then
    Exit;
  Radio^.Scanning := False;
  WirelessScanFinished(Radio^.Device, False);
end;

procedure StopScan(Context: Pointer);
begin
  CancelTimer(Radio^.ScanTimer);
  Radio^.Scanning := False;
end;

function JoinNetwork(Context: Pointer; const Join: TWirelessJoin): Boolean;
begin
  Radio^.Joined := True;
  Radio^.JoinedBssid := Join.Bssid;
  Radio^.JoinedFrequency := Join.Frequency;
  Result := True;
end;

procedure RemoveKeys(Context: Pointer);
begin
  FillMemory(@Radio^.Pairwise, SizeOf(TSimulatedKey), 0);
  FillMemory(@Radio^.Group, SizeOf(TSimulatedKey), 0);
end;

procedure Leave(Context: Pointer);
begin
  Radio^.Joined := False;
  RemoveKeys(Context);
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
begin
  Result := Radio^.Joined and AddressesEqual(Association.Bssid, Radio^.JoinedBssid);
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Index: Integer;
begin
  Result := Radio^.RadioOn;
  if not Result then
    Exit;
  Index := FindAccessPoint(FrameAddress(Frame, 1)^);
  if Index < 0 then
    Exit;
  { A protected management frame goes with the pairwise key: the access
    point must hold the same one. }
  if ((FrameFlags(Frame) and FrameFlagProtected) <> 0) and
    not KeysMatch(Radio^.Pairwise, Radio^.AccessPoints[Index].Pairwise) then
  begin
    AtomicIncrement(Radio^.Dropped);
    Exit;
  end;
  DeliverToAccessPoint(Index, Frame, Length, (FrameFlags(Frame) and FrameFlagProtected) <> 0);
end;

function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Index: Integer;
  Protected: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Result := True;
  if not Radio^.RadioOn or not Radio^.Joined then
    Exit;
  PreviousLevel := AcquireSpinLock(Radio^.Lock);
  Index := FindAccessPoint(FrameAddress(Frame, 1)^);
  if Index >= 0 then
  begin
    Protected := Radio^.Pairwise.Installed and ((Flags and TransmitNoEncryption) = 0);
    if Protected and not KeysMatch(Radio^.Pairwise, Radio^.AccessPoints[Index].Pairwise) then
      AtomicIncrement(Radio^.Dropped)
    else
      DeliverToAccessPoint(Index, Frame, Length, Protected);
  end;
  ReleaseSpinLock(Radio^.Lock, PreviousLevel);
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Target: ^TSimulatedKey;
  PreviousLevel: TPriorityLevel;
begin
  case Key.Kind of
    WirelessKeyPairwise: Target := @Radio^.Pairwise;
    WirelessKeyGroup: Target := @Radio^.Group;
  else
    Exit(True);
  end;
  PreviousLevel := AcquireSpinLock(Radio^.Lock);
  Target^.Installed := True;
  Target^.Cipher := Key.Cipher;
  Target^.Length := Key.KeyLength;
  CopyMemory(@Target^.Bytes[0], @Key.Key[0], Key.KeyLength);
  ReleaseSpinLock(Radio^.Lock, PreviousLevel);
  Result := True;
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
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
  Index: Integer;
begin
  FillMemory(@Info, SizeOf(Info), 0);
  if not Radio^.Joined then
    Exit;
  Index := FindAccessPoint(Radio^.JoinedBssid);
  if Index < 0 then
    Exit;
  Info.SignalDbm := Radio^.AccessPoints[Index].SignalDbm;
  Info.TransmitRate := 12010;
  Info.ReceiveRate := 12010;
end;

{ --- The access points' side (system calls, passive level) ---------- }

procedure DeliverToStation(Index: Integer; Frame: PByte; Length: Integer);
var
  Info: TWirelessReceiveInfo;
  Point: ^TAccessPoint;
  Kind: Byte;
  ForStation: Boolean;
  Group: Boolean;
  Copy: PByte;
  Matching: Boolean;
begin
  Point := @Radio^.AccessPoints[Index];
  if not Radio^.RadioOn or (Length < ManagementHeaderBytes) then
    Exit;
  FillMemory(@Info, SizeOf(Info), 0);
  Info.Frequency := Point^.Frequency;
  Info.SignalDbm := Point^.SignalDbm;
  Info.Rate := 12010;
  Kind := FrameKind(Frame);
  Group := AddressIsGroup(FrameAddress(Frame, 1)^);
  ForStation := Group or AddressesEqual(FrameAddress(Frame, 1)^, StationAddress);
  if not ForStation then
    Exit;
  if (Kind = FrameBeacon) or (Kind = FrameProbeResponse) then
  begin
    if not Scanned(Point^.Frequency) and
      not (Radio^.Joined and AddressesEqual(Radio^.JoinedBssid, Point^.Bssid)) then
      Exit;
    WirelessFrameReceived(Radio^.Device, Frame, Length, Info);
    Exit;
  end;
  if not Radio^.Joined or not AddressesEqual(Radio^.JoinedBssid, Point^.Bssid) then
    Exit;
  { The access point protected it itself (its CCMP header with the
    packet number is in the frame): "decrypted" if the station holds the
    same key, the header left for the layer's replay check. }
  if (FrameFlags(Frame) and FrameFlagProtected) <> 0 then
  begin
    if Group and ((Frame[0] and FrameTypeMask) = FrameTypeData) then
      Matching := KeysMatch(Point^.Group, Radio^.Group)
    else
      Matching := KeysMatch(Point^.Pairwise, Radio^.Pairwise);
    if not Matching then
    begin
      AtomicIncrement(Radio^.Dropped);
      Exit;
    end;
    Info.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent;
    WirelessFrameReceived(Radio^.Device, Frame, Length, Info);
    Exit;
  end;
  if (Frame[0] and FrameTypeMask) = FrameTypeData then
  begin
    if Group and Point^.Group.Installed then
    begin
      if not KeysMatch(Point^.Group, Radio^.Group) then
      begin
        AtomicIncrement(Radio^.Dropped);
        Exit;
      end;
      Info.Flags := ReceiveDecrypted;
    end
    else if not Group and Point^.Pairwise.Installed then
    begin
      if not KeysMatch(Point^.Pairwise, Radio^.Pairwise) then
      begin
        AtomicIncrement(Radio^.Dropped);
        Exit;
      end;
      Info.Flags := ReceiveDecrypted;
    end;
    if (Info.Flags and ReceiveDecrypted) <> 0 then
    begin
      Copy := PByte(AllocateKernelMemory(Length));
      if Copy = nil then
        Exit;
      CopyMemory(Copy, Frame, Length);
      Copy[1] := Copy[1] or FrameFlagProtected;
      WirelessFrameReceived(Radio^.Device, Copy, Length, Info);
      FreeKernelMemory(Copy);
      Exit;
    end;
  end;
  WirelessFrameReceived(Radio^.Device, Frame, Length, Info);
end;

function SimulatorCall(Operation: LongWord; Argument: QWord; Data: Pointer; Length: QWord): Int64;
var
  Index: Integer;
  Point: PAbiSimulatedAccessPoint;
  Key: PAbiWirelessKey;
  Target: ^TSimulatedKey;
begin
  Result := 0;
  if Operation = WirelessSimulatorAddAccessPoint then
  begin
    if Length < SizeOf(TAbiSimulatedAccessPoint) then
      Exit(-ErrorInvalidArgument);
    Point := PAbiSimulatedAccessPoint(Data);
    for Index := 0 to MaximumAccessPoints - 1 do
      if not Radio^.AccessPoints[Index].InUse then
      begin
        FillMemory(@Radio^.AccessPoints[Index], SizeOf(TAccessPoint), 0);
        CopyMemory(@Radio^.AccessPoints[Index].Bssid[0], @Point^.Bssid[0], 6);
        Radio^.AccessPoints[Index].Frequency := Point^.Frequency;
        Radio^.AccessPoints[Index].SignalDbm := Point^.SignalDbm;
        Radio^.AccessPoints[Index].InUse := True;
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
  if Argument >= MaximumAccessPoints then
    Exit(-ErrorNotFound);
  Index := Argument;
  if not Radio^.AccessPoints[Index].InUse then
    Exit(-ErrorNotFound);
  case Operation of
    WirelessSimulatorRemoveAccessPoint:
      Radio^.AccessPoints[Index].InUse := False;
    WirelessSimulatorTransmit:
      DeliverToStation(Index, PByte(Data), Length);
    WirelessSimulatorSetKey:
      begin
        if Length < SizeOf(TAbiWirelessKey) then
          Exit(-ErrorInvalidArgument);
        Key := PAbiWirelessKey(Data);
        if Key^.KeyLength > 32 then
          Exit(-ErrorInvalidArgument);
        case Key^.Kind of
          WirelessKeyPairwise: Target := @Radio^.AccessPoints[Index].Pairwise;
          WirelessKeyGroup: Target := @Radio^.AccessPoints[Index].Group;
        else
          Exit(0);
        end;
        Target^.Installed := Key^.KeyLength > 0;
        Target^.Cipher := Key^.Cipher;
        Target^.Length := Key^.KeyLength;
        CopyMemory(@Target^.Bytes[0], @Key^.Key[0], Key^.KeyLength);
      end;
    WirelessSimulatorSetSignal:
      Radio^.AccessPoints[Index].SignalDbm := LongInt(Length) - 256;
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
  Band.ChannelCount := Length(Channels);
  for Index := 0 to High(Channels) do
    Band.Frequencies[Index] := ChannelToFrequency(Channels[Index], BandNumber);
  Band.RateCount := Length(Rates);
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
    CapabilityProtectedManagement or CapabilitySae or CapabilitySimulated or CapabilityScanWhileAssociated;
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

function InitializeSimulatedRadio: Integer;
var
  Routines: TWirelessDriverRoutines;
  Capabilities: TWirelessCapabilities;
begin
  Result := 0;
  if not KernelOptionIsSet('simradio') then
    Exit;
  Radio := AllocateZeroedKernelMemory(SizeOf(TSimulatedRadio));
  if Radio = nil then
    Exit;
  if not InitializeEventQueue(Radio^.Events) then
    Exit;
  Radio^.RadioOn := True;
  InitializeTimer(Radio^.ScanTimer);
  InitializeDeferredCall(Radio^.ScanCall, @ScanEnded, nil);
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
  DescribeCapabilities(Capabilities);
  CopyMemory(@Capabilities.FirmwareVersion[0], PChar('simulated 1'), 12);
  Radio^.Device := RegisterWirelessAdapter(Routines, Radio, StationAddress, 'Simulated radio', Capabilities);
  if Radio^.Device = nil then
    Exit;
  SimulatorEvents := @Radio^.Events;
  SimulatorRequest := @SimulatorCall;
  Result := 1;
end;

end.
