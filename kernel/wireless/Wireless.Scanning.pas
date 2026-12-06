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
    Inc(Scan.NeighborCount);
  end;
end;

function StartDeviceScan(Device: PWirelessDevice; Purpose: TScanPurpose; Request: PAbiWirelessScanRequest;
  HiddenSsid: PChar; HiddenSsidLength: Integer): LongInt;
var
  Scan: ^TWirelessScanRequest;
  Index: Integer;
begin
  if not Device^.RadioEnabled or Device^.HardwareBlocked or Device^.Failed then
    Exit(ErrorNoDevice);
  if Device^.ScanRunning then
    Exit(ErrorBusy);
  if (Purpose = ScanForUser) and (Device^.Phase in [PhaseAuthenticating, PhaseExternalAuthentication,
    PhaseAssociating]) then
    Exit(ErrorBusy);
  if (Device^.Phase in [PhaseAssociated, PhaseConnected]) and
    ((Device^.Capabilities.Flags and CapabilityScanWhileAssociated) = 0) then
    Exit(ErrorBusy);
  Scan := @Device^.ScanRequest;
  FillMemory(Scan, SizeOf(Scan^), 0);
  AddChannels(Device, Scan^, Request);
  if Scan^.ChannelCount = 0 then
    Exit(ErrorInvalidArgument);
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
    Exit(ErrorIo);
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
begin
  Device^.ScanRunning := False;
  Device^.LastScanEnded := UptimeMilliseconds;
  if Device^.Phase = PhaseScanning then
    Device^.Phase := PhaseIdle;
  ExpireBss(Device^.Table^, UptimeMilliseconds);
  FillMemory(@Event, WirelessEventHeaderBytes, 0);
  Event.Kind := WirelessEventScanDone;
  Event.AdapterIndex := Device^.Index;
  if Aborted then
    Event.Status := 1;
  PostEvent(Device^.Events, Event, nil, 0);
  NoteNetworkChange;
end;

end.
