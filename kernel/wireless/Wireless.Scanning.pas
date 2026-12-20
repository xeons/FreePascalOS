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
  Scans: which channels an adapter looks at (those its NVM allows that
  the country in force does not forbid; active where the rules let the
  station probe, passive where they do not), what its probe requests
  carry (the SSIDs asked for, its capabilities), and the 6 GHz access
  points reduced neighbour reports named, for firmware that probes them
  directly (as iwlwifi's 6 GHz scan does). With the "iwl.6ghz=off" or
  "wifi.6ghz=off" option 6 GHz is left out.

  A scan is started for the user (WirelessStartScan), to find the
  network being joined, or to look for a better access point while
  connected (roaming); when the driver says it ended, the purpose
  decides what follows (Wireless.Connection). All under the wireless
  lock.
}
unit Wireless.Scanning;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Wireless.Devices;

const
  ScanTimeoutMilliseconds = 15000;

{ Starts a scan; ErrorNone, ErrorBusy (one runs, or a join), ErrorNoDevice
  (the radio is off) or ErrorIo (the driver refused). Request may be nil.
  HiddenSsid: an SSID to probe for by name (or nil). }
function StartDeviceScan(Device: PWirelessDevice; Purpose: TScanPurpose; Request: PAbiWirelessScanRequest;
  HiddenSsid: PChar; HiddenSsidLength: Integer): LongInt;
{ The driver said the scan ended: the event, and what the purpose wants
  next is up to the caller (Wireless.Connection). }
procedure EndDeviceScan(Device: PWirelessDevice; Aborted: Boolean);
{ Whether the 6 GHz band is turned off by a boot option. }
function SixGigahertzDisabled: Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Options,
  Kernel.Clock,
  Network.ChangeWatchers,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Regulatory,
  Wireless.BssTable,
  Wireless.Elements,
  Wireless.EventQueues,
  Debug.Output;

function SixGigahertzDisabled: Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := (GetKernelOptionValue('iwl.6ghz', @Value[0], SizeOf(Value)) and (Value[0] = 'o') and (Value[1] = 'f')) or
    (GetKernelOptionValue('wifi.6ghz', @Value[0], SizeOf(Value)) and (Value[0] = 'o') and (Value[1] = 'f'));
end;

function FrequencyWanted(Request: PAbiWirelessScanRequest; Frequency: LongWord): Boolean;
var
  Index: Integer;
begin
  if (Request = nil) or (Request^.ChannelCount = 0) then
    Exit(True);
  for Index := 0 to Integer(Request^.ChannelCount) - 1 do
    if (Index < WirelessMaximumScanChannels) and (Request^.Frequencies[Index] = Frequency) then
      Exit(True);
  Result := False;
end;

procedure AddChannels(Device: PWirelessDevice; var Scan: TWirelessScanRequest; Request: PAbiWirelessScanRequest);
var
  BandNumber: Integer;
  Index: Integer;
  Frequency: LongWord;
  Permission: Integer;
  Band: ^TWirelessBand;
begin
  for BandNumber := 0 to 2 do
  begin
    if (BandNumber = 2) and SixGigahertzDisabled then
      Continue;
    Band := @Device^.Capabilities.Bands[BandNumber];
    for Index := 0 to Band^.ChannelCount - 1 do
    begin
      Frequency := Band^.Frequencies[Index];
      if not FrequencyWanted(Request, Frequency) then
        Continue;
      { 6 GHz: the preferred scanning channels unless asked for. }
      if (BandNumber = 2) and ((Request = nil) or (Request^.ChannelCount = 0)) and
        not IsPreferredScanningChannel6Gigahertz(FrequencyToChannel(Frequency)) then
        Continue;
      Permission := CurrentChannelPermission(Frequency);
      { The world rules have no 6 GHz: listen there all the same (no
        probing), as the NVM allows it. }
      if (Permission = ChannelDisabled) and (BandNumber = 2) then
        Permission := ChannelPassive;
      if Permission = ChannelDisabled then
        Continue;
      if Scan.ChannelCount = MaximumScanChannels then
        Exit;
      Scan.Frequencies[Scan.ChannelCount] := Frequency;
      Scan.Passive[Scan.ChannelCount] := (Permission = ChannelPassive) or
        ((Band^.ChannelFlags[Index] and BandChannelPassive) <> 0);
      Inc(Scan.ChannelCount);
    end;
  end;
end;

{ The boot log tells each scan's start and end for the first ones, then
  every 25th, so a real machine's log shows where a scan stops. }
function ScanLogged(Device: PWirelessDevice): Boolean;
begin
  Result := (Device^.ScanCount <= 16) or (Device^.ScanCount mod 25 = 0);
end;

function PurposeName(Purpose: TScanPurpose): PChar;
begin
  case Purpose of
    ScanForUser: Result := 'asked for';
    ScanForConnect: Result := 'to connect';
  else
    Result := 'to roam';
  end;
end;

procedure SayScanStart(Device: PWirelessDevice; Purpose: TScanPurpose; const Scan: TWirelessScanRequest;
  Error: LongInt);
var
  Counts: array[0..2] of Integer;
  Passive, Index: Integer;
begin
  Counts[0] := 0;
  Counts[1] := 0;
  Counts[2] := 0;
  Passive := 0;
  for Index := 0 to Scan.ChannelCount - 1 do
  begin
    case FrequencyBand(Scan.Frequencies[Index]) of
      Band5Gigahertz: Inc(Counts[1]);
      Band6Gigahertz: Inc(Counts[2]);
    else
      Inc(Counts[0]);
    end;
    if Scan.Passive[Index] then
      Inc(Passive);
  end;
  DebugBeginMessage;
  DebugWriteTag('wireless');
  DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': scan ');
  DebugWriteDecimal(Device^.ScanCount);
  DebugWrite(' (');
  DebugWrite(PurposeName(Purpose));
  DebugWrite('), channels ');
  DebugWriteDecimal(Counts[0]);
  DebugWrite(' + ');
  DebugWriteDecimal(Counts[1]);
  DebugWrite(' + ');
  DebugWriteDecimal(Counts[2]);
  DebugWrite(' (');
  DebugWriteDecimal(Passive);
  DebugWrite(' passive), SSIDs ');
  DebugWriteDecimal(Scan.SsidCount);
  if Error = ErrorNone then
    DebugWrite(': started')
  else
  begin
    DebugWrite(': not started, error ');
    DebugWriteDecimal(Error);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayScanRefused(Device: PWirelessDevice; Purpose: TScanPurpose; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('wireless');
  DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': scan ');
  DebugWriteDecimal(Device^.ScanCount);
  DebugWrite(' (');
  DebugWrite(PurposeName(Purpose));
  DebugWrite(') not started: ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function CountNetworks(Device: PWirelessDevice; out Named: Integer): Integer;
var
  Index: Integer;
begin
  Result := 0;
  Named := 0;
  for Index := 0 to MaximumBssEntries - 1 do
    if Device^.Table^.Entries[Index].InUse then
    begin
      Inc(Result);
      if Device^.Table^.Entries[Index].SsidLength > 0 then
        Inc(Named);
    end;
end;

procedure AddSsid(var Scan: TWirelessScanRequest; Ssid: PChar; Length: Integer);
begin
  if (Length <= 0) or (Length > 32) or (Scan.SsidCount = MaximumScanSsids) then
    Exit;
  Scan.SsidLengths[Scan.SsidCount] := Length;
  CopyMemory(@Scan.Ssids[Scan.SsidCount, 0], Ssid, Length);
  Inc(Scan.SsidCount);
end;

procedure AddProbeElement(var Scan: TWirelessScanRequest; Element: PByte; Length: Integer);
begin
  if (Length <= 0) or (Scan.ProbeElementsLength + Length > MaximumProbeElementBytes) then
    Exit;
  CopyMemory(@Scan.ProbeElements[Scan.ProbeElementsLength], Element, Length);
  Inc(Scan.ProbeElementsLength, Length);
end;

procedure AddNeighbors(Device: PWirelessDevice; var Scan: TWirelessScanRequest);
var
  Index: Integer;
  Entry: PBssEntry;
begin
  if SixGigahertzDisabled then
    Exit;
  for Index := 0 to MaximumBssEntries - 1 do
  begin
    Entry := @Device^.Table^.Entries[Index];
    if not Entry^.InUse or (Entry^.Band <> Band6Gigahertz) then
      Continue;
    if Scan.NeighborCount = MaximumScanNeighbors then
      Exit;
    Scan.Neighbors[Scan.NeighborCount].Frequency := Entry^.Frequency;
    Scan.Neighbors[Scan.NeighborCount].HasBssid := True;
    Scan.Neighbors[Scan.NeighborCount].Bssid := Entry^.Bssid;
    { cfg80211's colocated AP: the short SSID of its name when known,
      the report's unsolicited probe responses and PSD. }
    Scan.Neighbors[Scan.NeighborCount].HasShortSsid := Entry^.SsidLength > 0;
    if Entry^.SsidLength > 0 then
      Scan.Neighbors[Scan.NeighborCount].ShortSsid := ShortSsidOf(@Entry^.Ssid[0], Entry^.SsidLength);
    Scan.Neighbors[Scan.NeighborCount].UnsolicitedProbe := Entry^.HasNeighborParameters and
      ((Entry^.NeighborParameters and NeighborParameterUnsolicitedProbe) <> 0);
    Scan.Neighbors[Scan.NeighborCount].Psd := NeighborPsdNone;
    if Entry^.HasNeighborPsd then
      Scan.Neighbors[Scan.NeighborCount].Psd := Entry^.NeighborPsd;
    Inc(Scan.NeighborCount);
  end;
end;

function StartDeviceScan(Device: PWirelessDevice; Purpose: TScanPurpose; Request: PAbiWirelessScanRequest;
  HiddenSsid: PChar; HiddenSsidLength: Integer): LongInt;
var
  Scan: ^TWirelessScanRequest;
  Index: Integer;
begin
  Inc(Device^.ScanCount);
  if not Device^.RadioEnabled or Device^.HardwareBlocked or Device^.Failed then
  begin
    if ScanLogged(Device) then
      SayScanRefused(Device, Purpose, 'the radio is off or the adapter failed');
    Exit(ErrorNoDevice);
  end;
  if Device^.ScanRunning then
  begin
    if ScanLogged(Device) then
      SayScanRefused(Device, Purpose, 'one is running');
    Exit(ErrorBusy);
  end;
  if (Purpose = ScanForUser) and (Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication,
    PhaseAssociating]) then
  begin
    if ScanLogged(Device) then
      SayScanRefused(Device, Purpose, 'a connection is being made');
    Exit(ErrorBusy);
  end;
  if (Device^.Phase in [PhaseAssociated, PhaseConnected]) and
    ((Device^.Capabilities.Flags and CapabilityScanWhileAssociated) = 0) then
    Exit(ErrorBusy);
  Scan := @Device^.ScanRequest;
  FillMemory(Scan, SizeOf(Scan^), 0);
  AddChannels(Device, Scan^, Request);
  if Scan^.ChannelCount = 0 then
  begin
    if ScanLogged(Device) then
      SayScanRefused(Device, Purpose, 'no channel is allowed');
    Exit(ErrorInvalidArgument);
  end;
  if HiddenSsid <> nil then
    AddSsid(Scan^, HiddenSsid, HiddenSsidLength);
  if Request <> nil then
    for Index := 0 to Integer(Request^.SsidCount) - 1 do
      if Index < WirelessMaximumScanSsids then
        AddSsid(Scan^, @Request^.Ssids[Index * WirelessSsidCapacity], Request^.SsidLengths[Index]);
  AddProbeElement(Scan^, @Device^.Capabilities.HtCapabilities[0], Device^.Capabilities.HtCapabilitiesLength);
  AddProbeElement(Scan^, @Device^.Capabilities.VhtCapabilities[0], Device^.Capabilities.VhtCapabilitiesLength);
  AddProbeElement(Scan^, @Device^.Capabilities.HeCapabilities[0], Device^.Capabilities.HeCapabilitiesLength);
  AddNeighbors(Device, Scan^);
  Scan^.Associated := Device^.Phase in [PhaseAssociated, PhaseConnected];
  if not Device^.Routines.StartScan(Device^.Context, Scan^) then
  begin
    if ScanLogged(Device) then
      SayScanStart(Device, Purpose, Scan^, ErrorIo);
    Exit(ErrorIo);
  end;
  if ScanLogged(Device) then
    SayScanStart(Device, Purpose, Scan^, ErrorNone);
  Device^.ScanRunning := True;
  Device^.ScanPurpose := Purpose;
  Device^.ScanStarted := UptimeMilliseconds;
  if Device^.Phase = PhaseIdle then
    Device^.Phase := PhaseScanning;
  Result := ErrorNone;
end;

procedure EndDeviceScan(Device: PWirelessDevice; Aborted: Boolean);
var
  Event: TWirelessEventHeader;
  Networks, Named: Integer;
begin
  Device^.ScanRunning := False;
  Device^.LastScanEnded := UptimeMilliseconds;
  if Device^.Phase = PhaseScanning then
    Device^.Phase := PhaseIdle;
  ExpireBss(Device^.Table^, UptimeMilliseconds);
  if ScanLogged(Device) then
  begin
    Networks := CountNetworks(Device, Named);
    DebugBeginMessage;
    DebugWriteTag('wireless');
    DebugWrite(@Device^.Adapter^.Name[0]);
    DebugWrite(': scan ');
    DebugWriteDecimal(Device^.ScanCount);
    if Aborted then
      DebugWrite(' aborted after ')
    else
      DebugWrite(' done after ');
    DebugWriteDecimal(UptimeMilliseconds - Device^.ScanStarted);
    DebugWrite(' ms: ');
    DebugWriteDecimal(Networks);
    DebugWrite(' access points known (');
    DebugWriteDecimal(Named);
    DebugWriteLine(' with a name)');
    DebugEndMessage;
  end;
  FillMemory(@Event, WirelessEventHeaderBytes, 0);
  Event.Kind := WirelessEventScanDone;
  Event.AdapterIndex := Device^.Index;
  if Aborted then
    Event.Status := 1;
  PostEvent(Device^.Events, Event, nil, 0);
  NoteNetworkChange;
end;

end.
