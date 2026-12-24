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
  The wireless system calls (CallWirelessRequest, CallReadWirelessEvent;
  Abi.Wireless.inc): the adapters, their status and the networks found
  for anyone; joining, keys, the radio, the country, events and the
  simulated access points for root. Requests are copied in, carried out
  under the wireless lock (Wireless.Connection, Wireless.Scanning) and
  their answers copied out.
}
unit Processes.WirelessCalls;

{$mode objfpc}
{$pointermath on}

interface

function PerformWirelessRequest(Operation, AdapterIndex, Address, Length, Argument: QWord): Int64;
function PerformReadWirelessEvent(AdapterIndex, BufferAddress, Capacity, TimeoutMilliseconds: QWord): Int64;

implementation

uses
  Wireless.AccessPoint,
  Wireless.Frames,
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Clock,
  Objects.Events,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess,
  Processes.Handles,
  Network.ChangeWatchers,
  Network.Interfaces,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  Wireless.DeviceTransmit,
  Wireless.DeviceProtection,
  Wireless.BssTable,
  Wireless.EventQueues,
  Wireless.Regulatory,
  Wireless.Scanning,
  Wireless.Connection,
  Wireless.SimulatorHooks,
  Runtime.Atomic,
  Debug.Output;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

var
  RefusedRequests: Int64;

{ A request only root may make (a scan, a connection...) asked by another
  user: the programs of a user go through the wireless service. Logged
  for the first ones, then every 50th. }
procedure NoteRefusedRequest(Device: PWirelessDevice; Operation: QWord);
var
  Count: Int64;
begin
  Count := AtomicIncrement(RefusedRequests);
  if (Count > 8) and (Count mod 50 <> 0) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('wireless');
  DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': request ');
  DebugWriteDecimal(Operation);
  DebugWrite(' of user ');
  DebugWriteDecimal(CurrentProcess^.Credentials.EffectiveUserId);
  DebugWrite(' refused (only root; the wireless service makes it for users), ');
  DebugWriteDecimal(Count);
  DebugWriteLine(' so far');
  DebugEndMessage;
end;

function StateOf(Device: PWirelessDevice): LongWord;
begin
  if not Device^.RadioEnabled or Device^.HardwareBlocked or Device^.Detached then
    Exit(WirelessStateRadioOff);
  case Device^.Phase of
    PhaseScanning: Result := WirelessStateScanning;
    PhaseAuthenticating, PhaseExternalAuthentication: Result := WirelessStateAuthenticating;
    PhaseAssociating: Result := WirelessStateAssociating;
    PhaseAssociated: Result := WirelessStateAssociated;
    PhaseConnected: Result := WirelessStateConnected;
  else
    if Device^.ScanRunning then
      Result := WirelessStateScanning
    else
      Result := WirelessStateIdle;
  end;
end;

function ListAdapters(Address, Capacity: QWord): Int64;
var
  Records: array[0..MaximumWirelessDevices - 1] of TAbiWirelessAdapter;
  Index, Count: Integer;
  Device: PWirelessDevice;
begin
  FillMemory(@Records[0], SizeOf(Records), 0);
  AcquireMutex(WirelessLock);
  Count := WirelessDeviceCount;
  for Index := 0 to Count - 1 do
  begin
    Device := WirelessDevices[Index];
    Records[Index].Size := SizeOf(TAbiWirelessAdapter);
    Records[Index].Index := Index;
    Records[Index].Flags := WirelessAdapterFlags(Device);
    Records[Index].State := StateOf(Device);
    if Device^.Adapter <> nil then
      CopyText(@Records[Index].InterfaceName[0], @Device^.Adapter^.Name[0], SizeOf(Records[Index].InterfaceName));
    CopyText(@Records[Index].Description[0], @Device^.Description[0], SizeOf(Records[Index].Description));
    CopyMemory(@Records[Index].Address[0], @Device^.Address[0], 6);
    CopyText(@Records[Index].FirmwareVersion[0], @Device^.Capabilities.FirmwareVersion[0],
      SizeOf(Records[Index].FirmwareVersion));
  end;
  ReleaseMutex(WirelessLock);
  if Capacity > QWord(Count) then
    Capacity := Count;
  if (Capacity > 0) and (CopyToUser(Address, @Records[0], Capacity * SizeOf(TAbiWirelessAdapter)) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Result := Count;
end;

function GetStatus(Device: PWirelessDevice; Address: QWord): Int64;
var
  Status: TAbiWirelessStatus;
  Info: TWirelessLinkInfo;
  Country: TRegulatoryCountry;
begin
  FillMemory(@Status, SizeOf(Status), 0);
  Status.Size := SizeOf(Status);
  AcquireMutex(WirelessLock);
  Status.State := StateOf(Device);
  Status.Flags := WirelessAdapterFlags(Device);
  if Device^.ApActive then
  begin
    Status.State := WirelessStateAccessPoint;
    if (Device^.ApSettings.Flags and WirelessAccessPointMesh) <> 0 then
      Status.State := WirelessStateMesh;
    Status.SsidLength := Device^.ApSettings.SsidLength;
    CopyMemory(@Status.Ssid[0], @Device^.ApSettings.Ssid[0], Status.SsidLength);
    CopyMemory(@Status.Bssid[0], @Device^.Address[0], 6);
    Status.Frequency := Device^.ApSettings.Frequency;
    Status.Channel := FrequencyToChannel(Status.Frequency);
    Status.Band := FrequencyBand(Status.Frequency);
    Status.ChannelWidth := 20;
    Status.KeyManagement := Device^.ApSettings.KeyManagement;
  end;
  Status.Options := Device^.Options;
  Country := RegulatoryCountryAt(CurrentCountryIndex);
  Status.Country[0] := Country.Code[0];
  Status.Country[1] := Country.Code[1];
  Status.CountrySource := CurrentCountrySource;
  if Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication, PhaseAssociating, PhaseAssociated,
    PhaseConnected] then
  begin
    Status.SsidLength := Device^.Current.SsidLength;
    CopyMemory(@Status.Ssid[0], @Device^.Current.Ssid[0], Device^.Current.SsidLength);
    CopyMemory(@Status.Bssid[0], @Device^.Current.Bssid[0], 6);
    Status.Frequency := Device^.Current.Frequency;
    Status.Channel := Device^.Current.Channel;
    Status.Band := Device^.Current.Band;
    Status.ChannelWidth := Device^.Current.ChannelWidth;
    Status.SignalDbm := Device^.Current.SignalDbm;
    Status.Standard := Device^.Current.Standard;
    Status.KeyManagement := Device^.Target.KeyManagement;
    Status.PairwiseCipher := Device^.Target.PairwiseCipher;
    Status.GroupCipher := Device^.Target.GroupCipher;
    Status.ReceiveRate := Device^.LastReceiveRate;
    if Assigned(Device^.Routines.GetLinkInfo) and (Device^.Phase in [PhaseAssociated, PhaseConnected]) then
    begin
      Device^.Routines.GetLinkInfo(Device^.Context, Info);
      if Info.SignalDbm <> 0 then
        Status.SignalDbm := Info.SignalDbm;
      Status.TransmitRate := Info.TransmitRate;
      if Info.ReceiveRate <> 0 then
        Status.ReceiveRate := Info.ReceiveRate;
    end;
    if Status.TransmitRate = 0 then
      Status.TransmitRate := Device^.Current.MaximumRate;
    if Device^.Phase = PhaseConnected then
      Status.ConnectedMilliseconds := UptimeMilliseconds - Device^.ConnectedAt;
  end;
  Status.Roams := Device^.Roams;
  Status.BeaconsLost := Device^.BeaconsLost;
  Status.FramesReceived := Device^.FramesReceived;
  Status.FramesSent := Device^.FramesSent;
  Status.DecryptFailures := Device^.DecryptFailures;
  Status.ReplaysDropped := Device^.ReplaysDropped;
  Status.ManagementMicFailures := Device^.ManagementMicFailures;
  Status.BeaconMicFailures := Device^.BeaconMicFailures;
  if Device^.Phase in [PhaseAssociated, PhaseConnected] then
    Status.Protection := DeviceProtectionFlags(Device);
  ReleaseMutex(WirelessLock);
  Result := Failure(CopyToUser(Address, @Status, SizeOf(Status)));
end;

{ WirelessGetStatistics: the layer's counters, the driver's (when it
  keeps them) and ARP on the adapter's interface. Counters other
  threads move are read as they are (64-bit reads). }
function GetStatistics(Device: PWirelessDevice; Address: QWord): Int64;
var
  Statistics: TAbiWirelessStatistics;
  NetworkInterface: PNetworkInterface;
begin
  FillMemory(@Statistics, SizeOf(Statistics), 0);
  Statistics.Size := SizeOf(Statistics);
  GetLayerCounters(Device, Statistics.Layer);
  { Without the wireless lock, as ever; a driver's stop waits for the
    call to end (Wireless.AdapterRemoval). }
  if EnterUnlockedCall(Device) then
  begin
    if Assigned(Device^.Routines.GetStatistics) then
    begin
      Device^.Routines.GetStatistics(Device^.Context, Statistics.Driver);
      Statistics.Flags := Statistics.Flags or WirelessStatisticsDriver;
    end;
    LeaveUnlockedCall(Device);
  end;
  if Device^.Adapter <> nil then
  begin
    NetworkInterface := FindInterfaceByName(@Device^.Adapter^.Name[0]);
    if NetworkInterface <> nil then
    begin
      Statistics.Arp := NetworkInterface^.Arp;
      Statistics.Neighbors := NetworkInterface^.Neighbors;
    end;
  end;
  Result := Failure(CopyToUser(Address, @Statistics, SizeOf(Statistics)));
end;

procedure DescribeNetwork(Device: PWirelessDevice; const Entry: TBssEntry; out Network: TAbiWirelessNetwork);
begin
  FillMemory(@Network, SizeOf(Network), 0);
  Network.Size := SizeOf(Network);
  Network.Flags := Entry.Flags;
  if (Device^.Phase in [PhaseAssociated, PhaseConnected]) and AddressesEqual(Entry.Bssid, Device^.Current.Bssid) then
    Network.Flags := Network.Flags or WirelessNetworkCurrent;
  CopyMemory(@Network.Bssid[0], @Entry.Bssid[0], 6);
  Network.Capability := Entry.Capability;
  Network.SsidLength := Entry.SsidLength;
  CopyMemory(@Network.Ssid[0], @Entry.Ssid[0], Entry.SsidLength);
  Network.Frequency := Entry.Frequency;
  Network.Channel := Entry.Channel;
  Network.Band := Entry.Band;
  Network.ChannelWidth := Entry.ChannelWidth;
  Network.SignalDbm := Entry.SignalDbm;
  Network.Standard := Entry.Standard;
  Network.BeaconInterval := Entry.BeaconInterval;
  Network.KeyManagement := Entry.KeyManagement;
  Network.PairwiseCiphers := Entry.PairwiseCiphers;
  Network.GroupCipher := Entry.GroupCipher;
  Network.ManagementGroupCipher := Entry.ManagementGroupCipher;
  Network.RsnCapabilities := Entry.RsnCapabilities;
  Network.MaximumRate := Entry.MaximumRate;
  Network.AgeMilliseconds := LongWord(UptimeMilliseconds - Entry.LastSeen);
  Network.ElementsLength := Entry.ElementsLength;
  CopyMemory(@Network.Elements[0], @Entry.Elements[0], Entry.ElementsLength);
end;

function ListNetworks(Device: PWirelessDevice; Address, Capacity: QWord): Int64;
var
  Networks: PAbiWirelessNetwork;
  Index, Count, Copied: Integer;
begin
  if Capacity > MaximumBssEntries then
    Capacity := MaximumBssEntries;
  Networks := nil;
  if Capacity > 0 then
  begin
    Networks := PAbiWirelessNetwork(AllocateZeroedKernelMemory(Capacity * SizeOf(TAbiWirelessNetwork)));
    if Networks = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  Count := 0;
  Copied := 0;
  AcquireMutex(WirelessLock);
  ExpireBss(Device^.Table^, UptimeMilliseconds);
  for Index := 0 to MaximumBssEntries - 1 do
    if Device^.Table^.Entries[Index].InUse then
    begin
      if QWord(Copied) < Capacity then
      begin
        DescribeNetwork(Device, Device^.Table^.Entries[Index], Networks[Copied]);
        Inc(Copied);
      end;
      Inc(Count);
    end;
  ReleaseMutex(WirelessLock);
  Result := Count;
  if (Copied > 0) and (CopyToUser(Address, Networks, Copied * SizeOf(TAbiWirelessNetwork)) <> ErrorNone) then
    Result := Failure(ErrorBadAddress);
  if Networks <> nil then
    FreeKernelMemory(Networks);
end;

function GetRegulatory(Address: QWord): Int64;
var
  Regulatory: TAbiWirelessRegulatory;
  Country: TRegulatoryCountry;
  Rule: PRegulatoryRule;
  Index: Integer;
begin
  FillMemory(@Regulatory, SizeOf(Regulatory), 0);
  AcquireMutex(WirelessLock);
  Country := RegulatoryCountryAt(CurrentCountryIndex);
  Regulatory.Country[0] := Country.Code[0];
  Regulatory.Country[1] := Country.Code[1];
  Regulatory.Source := CurrentCountrySource;
  for Index := 0 to Country.RuleCount - 1 do
    if Index < WirelessRegulatoryMaximumRules then
    begin
      Rule := RegulatoryRuleAt(Country.FirstRule + Index);
      Regulatory.Rules[Index].StartFrequency := Rule^.StartKilohertz;
      Regulatory.Rules[Index].EndFrequency := Rule^.EndKilohertz;
      Regulatory.Rules[Index].MaximumBandwidth := Rule^.BandwidthKilohertz;
      Regulatory.Rules[Index].MaximumPower := Rule^.PowerMbm;
      Regulatory.Rules[Index].Flags := Rule^.Flags;
      Inc(Regulatory.RuleCount);
    end;
  ReleaseMutex(WirelessLock);
  Result := Failure(CopyToUser(Address, @Regulatory, SizeOf(Regulatory)));
end;

function WatchQueue(Queue: PWirelessEventQueue): Int64;
var
  Process: PProcess;
begin
  if (Queue = nil) or (Queue^.Ready = nil) then
    Exit(Failure(ErrorNoDevice));
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  Result := InsertHandle(Process^.Handles, HandleKindEvent, Queue^.Ready, 0);
  ReleaseMutex(Process^.Lock);
  if Result < 0 then
    Result := Failure(ErrorTooManyHandles);
end;

{ An SAE frame of our access point's (the service's) to a station. }
function SendApAuthentication(Device: PWirelessDevice; const Frame: TAbiWirelessAuthentication): LongInt;
var
  Bytes: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  Length: Integer;
begin
  if Frame.BodyLength > WirelessAuthenticationBodyCapacity then
    Exit(ErrorInvalidArgument);
  Length := BuildAuthentication(@Bytes[0], Device^.Address, Device^.Address, Frame.Algorithm, Frame.Sequence,
    Frame.Status, @Frame.Body[0], Frame.BodyLength, 0);
  CopyMemory(@Bytes[4], @Frame.Bssid[0], 6);
  if not Device^.Routines.TransmitManagement(Device^.Context, @Bytes[0], Length) then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

function ListStations(Device: PWirelessDevice; Address, Capacity: QWord): Int64;
var
  Records: array[0..MaximumApStations - 1] of TAbiWirelessStation;
  Count, Index: Integer;
begin
  FillMemory(@Records[0], SizeOf(Records), 0);
  Count := 0;
  AcquireMutex(WirelessLock);
  if Device^.ApActive then
    for Index := 0 to MaximumApStations - 1 do
      if Device^.ApStations[Index].InUse and Device^.ApStations[Index].Associated then
      begin
        CopyMemory(@Records[Count].Address[0], @Device^.ApStations[Index].Address[0], 6);
        Records[Count].AssociationId := Device^.ApStations[Index].AssociationId;
        if Device^.ApStations[Index].Authorized then
          Records[Count].Flags := WirelessStationAuthorized;
        Records[Count].SignalDbm := Device^.ApStations[Index].SignalDbm;
        Records[Count].ConnectedMilliseconds := UptimeMilliseconds - Device^.ApStations[Index].Since;
        Inc(Count);
      end;
  ReleaseMutex(WirelessLock);
  if Capacity > QWord(Count) then
    Capacity := Count;
  if (Capacity > 0) and (CopyToUser(Address, @Records[0], Capacity * SizeOf(TAbiWirelessStation)) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Result := Count;
end;

{ WirelessCapture: the driver's capture started, stopped or read into
  the caller's buffer (at most 1 MiB). }
function CaptureCall(Device: PWirelessDevice; Address, Length, Argument: QWord): Int64;
const
  MaximumCaptureBytes = 1024 * 1024;
var
  Buffer: PByte;
  Written: Integer;
begin
  if not Assigned(Device^.CaptureRoutine) then
    Exit(Failure(ErrorNotImplemented));
  case Argument of
    WirelessCaptureStop, WirelessCaptureStart:
      begin
        if Device^.CaptureRoutine(Device^.Context, Argument, nil, 0) < 0 then
          Exit(Failure(ErrorOutOfMemory));
        Exit(0);
      end;
    WirelessCaptureRead:
      begin
        if Length > MaximumCaptureBytes then
          Length := MaximumCaptureBytes;
        if Length = 0 then
          Exit(Failure(ErrorInvalidArgument));
        Buffer := PByte(AllocateKernelMemory(Length));
        if Buffer = nil then
          Exit(Failure(ErrorOutOfMemory));
        Written := Device^.CaptureRoutine(Device^.Context, WirelessCaptureRead, Buffer, Integer(Length));
        if Written < 0 then
          Result := Failure(ErrorInvalidArgument)
        else if CopyToUser(Address, Buffer, Written) <> ErrorNone then
          Result := Failure(ErrorBadAddress)
        else
          Result := Written;
        FreeKernelMemory(Buffer);
      end;
  else
    Result := Failure(ErrorInvalidArgument);
  end;
end;

{ Without the wireless lock, as ever; a driver's stop waits for the
  call to end. }
function CaptureRequest(Device: PWirelessDevice; Address, Length, Argument: QWord): Int64;
begin
  if not EnterUnlockedCall(Device) then
    Exit(Failure(ErrorNoDevice));
  Result := CaptureCall(Device, Address, Length, Argument);
  LeaveUnlockedCall(Device);
end;

function RootRequest(Device: PWirelessDevice; Operation, Address, Length, Argument: QWord): Int64;
var
  Connect: TAbiWirelessConnect;
  Authentication: TAbiWirelessAuthentication;
  Key: TAbiWirelessKey;
  DriverKey: TWirelessKey;
  Scan: TAbiWirelessScanRequest;
  Elements: array[0..WirelessConnectElementsCapacity - 1] of Byte;
  Eapol: array[0..1499] of Byte;
  Country: array[0..1] of Char;
  AccessPoint: TAbiWirelessAccessPoint;
  Station: TWirelessAddress;
  Error: LongInt;
begin
  Error := ErrorNone;
  case Operation of
    WirelessCapture: Exit(CaptureRequest(Device, Address, Length, Argument));
    WirelessStartScan:
      begin
        if Address <> 0 then
        begin
          if CopyFromUser(@Scan, Address, SizeOf(Scan)) <> ErrorNone then
            Exit(Failure(ErrorBadAddress));
          if (Scan.ChannelCount > WirelessMaximumScanChannels) or (Scan.SsidCount > WirelessMaximumScanSsids) then
            Exit(Failure(ErrorInvalidArgument));
        end;
        AcquireMutex(WirelessLock);
        if Address <> 0 then
          Error := StartDeviceScan(Device, ScanForUser, @Scan, nil, 0)
        else
          Error := StartDeviceScan(Device, ScanForUser, nil, nil, 0);
        ReleaseMutex(WirelessLock);
      end;
    WirelessConnect:
      begin
        if CopyFromUser(@Connect, Address, SizeOf(Connect)) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        AcquireMutex(WirelessLock);
        Error := StartConnect(Device, Connect);
        ReleaseMutex(WirelessLock);
      end;
    WirelessSendAuthentication:
      begin
        if CopyFromUser(@Authentication, Address, SizeOf(Authentication)) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        AcquireMutex(WirelessLock);
        if Device^.ApActive then
          Error := SendApAuthentication(Device, Authentication)
        else
          Error := SendExternalAuthentication(Device, Authentication);
        ReleaseMutex(WirelessLock);
      end;
    WirelessStartAccessPoint:
      begin
        if CopyFromUser(@AccessPoint, Address, SizeOf(AccessPoint)) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        AcquireMutex(WirelessLock);
        DisconnectDevice(Device, ReasonLeaving);
        if Device^.ScanRunning then
        begin
          Device^.Routines.StopScan(Device^.Context);
          Device^.ScanRunning := False;
          Device^.Phase := PhaseIdle;
        end;
        Error := StartDeviceAccessPoint(Device, AccessPoint);
        ReleaseMutex(WirelessLock);
      end;
    WirelessStopAccessPoint:
      begin
        AcquireMutex(WirelessLock);
        StopDeviceAccessPoint(Device);
        ReleaseMutex(WirelessLock);
      end;
    WirelessAuthorizeStation, WirelessDisconnectStation:
      begin
        if CopyFromUser(@Station[0], Address, 6) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        AcquireMutex(WirelessLock);
        if Operation = WirelessAuthorizeStation then
          Error := AuthorizeApStation(Device, Station, Argument <> 0)
        else
          Error := DisconnectApStation(Device, Station, Word(Argument));
        ReleaseMutex(WirelessLock);
      end;
    WirelessSendStationEapol:
      begin
        if (Length <= 6) or (Length > SizeOf(Eapol)) then
          Exit(Failure(ErrorInvalidArgument));
        if CopyFromUser(@Eapol[0], Address, Length) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        if not TransmitStationEapol(Device, PWirelessAddress(@Eapol[0])^, @Eapol[6], Length - 6) then
          Error := ErrorIo;
      end;
    WirelessFinishAuthentication:
      begin
        if Length > WirelessConnectElementsCapacity then
          Exit(Failure(ErrorInvalidArgument));
        if (Length > 0) and (CopyFromUser(@Elements[0], Address, Length) <> ErrorNone) then
          Exit(Failure(ErrorBadAddress));
        AcquireMutex(WirelessLock);
        if Length > 0 then
          Error := FinishExternalAuthentication(Device, LongWord(Argument), @Elements[0], Length)
        else
          Error := FinishExternalAuthentication(Device, LongWord(Argument), nil, 0);
        ReleaseMutex(WirelessLock);
      end;
    WirelessSendEapol:
      begin
        if (Length = 0) or (Length > SizeOf(Eapol)) then
          Exit(Failure(ErrorInvalidArgument));
        if CopyFromUser(@Eapol[0], Address, Length) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        if not TransmitEapolFrame(Device, @Eapol[0], Length) then
          Error := ErrorIo;
      end;
    WirelessSetKey:
      begin
        if CopyFromUser(@Key, Address, SizeOf(Key)) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        if (Key.KeyLength > WirelessMaximumKeyBytes) or (Key.KeyIndex > 7) then
          Exit(Failure(ErrorInvalidArgument));
        FillMemory(@DriverKey, SizeOf(DriverKey), 0);
        DriverKey.Kind := Key.Kind;
        DriverKey.KeyIndex := Key.KeyIndex;
        DriverKey.Cipher := Key.Cipher;
        DriverKey.KeyLength := Key.KeyLength;
        DriverKey.Flags := Key.Flags;
        CopyMemory(@DriverKey.Address[0], @Key.Address[0], 6);
        CopyMemory(@DriverKey.ReceiveSequence[0], @Key.ReceiveSequence[0], 6);
        CopyMemory(@DriverKey.Key[0], @Key.Key[0], Key.KeyLength);
        AcquireMutex(WirelessLock);
        if not (Device^.Phase in [PhaseAssociated, PhaseConnected]) and not Device^.ApActive then
          Error := ErrorInvalidArgument
        else if not InstallDeviceKey(Device, DriverKey) then
          Error := ErrorIo;
        ReleaseMutex(WirelessLock);
        FillMemory(@DriverKey, SizeOf(DriverKey), 0);
        FillMemory(@Key, SizeOf(Key), 0);
      end;
    WirelessAuthorizePort:
      begin
        AcquireMutex(WirelessLock);
        Error := AuthorizeDevicePort(Device, Argument <> 0);
        ReleaseMutex(WirelessLock);
      end;
    WirelessDisconnect:
      begin
        AcquireMutex(WirelessLock);
        DisconnectDevice(Device, Word(Argument));
        ReleaseMutex(WirelessLock);
      end;
    WirelessSetRadio:
      begin
        AcquireMutex(WirelessLock);
        Error := SetDeviceRadio(Device, Argument <> 0);
        ReleaseMutex(WirelessLock);
      end;
    WirelessSetCountry:
      begin
        if CopyFromUser(@Country[0], Address, 2) <> ErrorNone then
          Exit(Failure(ErrorBadAddress));
        if FindRegulatoryCountry(Country[0], Country[1]) < 0 then
          Exit(Failure(ErrorNotFound));
        AcquireMutex(WirelessLock);
        SetUserCountry(Country[0], Country[1]);
        ReleaseMutex(WirelessLock);
        NoteNetworkChange;
      end;
    WirelessWatchEvents:
      Exit(WatchQueue(@Device^.Events));
    WirelessSetOptions:
      begin
        AcquireMutex(WirelessLock);
        Device^.Options := (Device^.Options or LongWord(Argument)) and not LongWord(Length);
        if ((Argument or Length) and WirelessOptionPowerSave) <> 0 then
          Device^.Routines.SetPowerSave(Device^.Context, (Device^.Options and WirelessOptionPowerSave) <> 0);
        ReleaseMutex(WirelessLock);
      end;
  else
    Error := ErrorInvalidArgument;
  end;
  Result := Failure(Error);
end;

function SimulatorCall(Operation, Address, Length, Argument: QWord): Int64;
var
  Buffer: PByte;
begin
  if not Assigned(SimulatorRequest) then
    Exit(Failure(ErrorNoDevice));
  if Operation = WirelessSimulatorRemoveAccessPoint then
    Exit(SimulatorRequest(Operation, Argument, nil, 0));
  if Operation = WirelessSimulatorSetSignal then
    Exit(SimulatorRequest(Operation, Argument, nil, Length));
  if (Length = 0) or (Length > MaximumWirelessFrameBytes) then
    Exit(Failure(ErrorInvalidArgument));
  Buffer := PByte(AllocateKernelMemory(Length));
  if Buffer = nil then
    Exit(Failure(ErrorOutOfMemory));
  if CopyFromUser(Buffer, Address, Length) <> ErrorNone then
    Result := Failure(ErrorBadAddress)
  else
    Result := SimulatorRequest(Operation, Argument, Buffer, Length);
  FreeKernelMemory(Buffer);
end;

function PerformWirelessRequest(Operation, AdapterIndex, Address, Length, Argument: QWord): Int64;
var
  Device: PWirelessDevice;
begin
  case Operation of
    WirelessListAdapters: Exit(ListAdapters(Address, Length));
    WirelessListStations:
      begin
        Device := FindWirelessDevice(AdapterIndex);
        if Device = nil then
          Exit(Failure(ErrorNoDevice));
        Exit(ListStations(Device, Address, Length));
      end;
    WirelessGetRegulatory: Exit(GetRegulatory(Address));
    WirelessSimulatorAddAccessPoint .. WirelessSimulatorSetSignal, WirelessSimulatorRegulatoryHint:
      begin
        if not CallerIsRoot then
          Exit(Failure(ErrorNotPermitted));
        Exit(SimulatorCall(Operation, Address, Length, Argument));
      end;
  end;
  if (Operation = WirelessWatchEvents) and (AdapterIndex = WirelessSimulatorQueue) then
  begin
    if not CallerIsRoot then
      Exit(Failure(ErrorNotPermitted));
    Exit(WatchQueue(SimulatorEvents));
  end;
  Device := FindWirelessDevice(AdapterIndex);
  if Device = nil then
    Exit(Failure(ErrorNotFound));
  case Operation of
    WirelessGetStatus: Result := GetStatus(Device, Address);
    WirelessGetStatistics: Result := GetStatistics(Device, Address);
    WirelessListNetworks: Result := ListNetworks(Device, Address, Length);
  else
    if not CallerIsRoot then
    begin
      NoteRefusedRequest(Device, Operation);
      Exit(Failure(ErrorNotPermitted));
    end;
    { An adapter whose driver is gone takes no requests until a driver
      registers it again. }
    if Device^.Detached and (Operation <> WirelessWatchEvents) then
      Exit(Failure(ErrorNoDevice));
    Result := RootRequest(Device, Operation, Address, Length, Argument);
  end;
end;

function PerformReadWirelessEvent(AdapterIndex, BufferAddress, Capacity, TimeoutMilliseconds: QWord): Int64;
var
  Queue: PWirelessEventQueue;
  Device: PWirelessDevice;
  Event: PAbiWirelessEvent;
  Size: QWord;
  Deadline: QWord;
  Now: QWord;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  if AdapterIndex = WirelessSimulatorQueue then
    Queue := SimulatorEvents
  else
  begin
    Device := FindWirelessDevice(AdapterIndex);
    if Device = nil then
      Exit(Failure(ErrorNotFound));
    Queue := @Device^.Events;
  end;
  if (Queue = nil) or (Queue^.Ready = nil) then
    Exit(Failure(ErrorNoDevice));
  Event := PAbiWirelessEvent(AllocateKernelMemory(SizeOf(TAbiWirelessEvent)));
  if Event = nil then
    Exit(Failure(ErrorOutOfMemory));
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  repeat
    if TakeEvent(Queue^, Event^) then
    begin
      Size := WirelessEventHeaderBytes + Event^.DataLength;
      if Size > Capacity then
        Size := Capacity;
      if CopyToUser(BufferAddress, Event, Size) <> ErrorNone then
        Result := Failure(ErrorBadAddress)
      else
        Result := Size;
      FreeKernelMemory(Event);
      Exit;
    end;
    Now := UptimeMilliseconds;
    if Now >= Deadline then
      Break;
    if WaitForEventWithOptions(Queue^.Ready^.Event, Deadline - Now, True) = WaitAlerted then
    begin
      FreeKernelMemory(Event);
      Exit(Failure(ErrorInterrupted));
    end;
  until False;
  FreeKernelMemory(Event);
  Result := Failure(ErrorTimedOut);
end;

end.
