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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The hardware scan (ath10k_hw_scan, ath10k_start_scan, ath10k_scan_stop,
  ath10k_scan_abort, the timeout work), one band at a time as mac80211
  hands a driver without SINGLE_SCAN_ON_ALL_BANDS the request: each
  band's probe request elements as ieee80211_build_preq_ies_band builds
  them (the band's rates without basic flags, the HT capabilities, the
  VHT capabilities in 5 GHz only), a wildcard SSID for an active scan.
}
unit AtherosWireless.Scan;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.Types;

{ The layer's StartScan and StopScan. Passive level. }
function AtherosStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
procedure AtherosStopScan(Context: Pointer);
{ ath10k_scan_abort (the timeout work, StopScan). The configuration
  mutex held. }
procedure AbortScan(Device: PAtherosDevice);
{ The next band's scan (the worker, WorkScanNextBand); the layer is told
  the scan ended if it cannot start. The configuration mutex held. }
procedure ContinueScan(Device: PAtherosDevice);

implementation

uses
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Timers,
  Wireless.Definitions,
  Wireless.Devices,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.Wmi,
  AtherosWireless.Commands,
  AtherosWireless.StationEvents;

const
  ScanStartMilliseconds = 1000;
  ScanStopMilliseconds = 3000;
  ScanTimeoutMarginMilliseconds = 200;
  Rates24: array[0..15] of Byte = (1, 8, 2, 4, 11, 22, 12, 18, 24, 36, 50, 4, 48, 72, 96, 108);
  Rates5: array[0..9] of Byte = (1, 8, 12, 18, 24, 36, 48, 72, 96, 108);
  ElementVhtCapabilities = 191;

function BandOf(Frequency: LongWord): Integer;
begin
  if FrequencyBand(Frequency) = Band24Gigahertz then
    Result := 0
  else
    Result := 1;
end;

{ The band after Band with channels in the request, or -1. }
function NextBand(Device: PAtherosDevice; Band: Integer): Integer;
var
  Index: Integer;
  Candidate: Integer;
begin
  for Candidate := Band + 1 to 1 do
    for Index := 0 to Device^.ScanRequest.ChannelCount - 1 do
      if BandOf(Device^.ScanRequest.Frequencies[Index]) = Candidate then
        Exit(Candidate);
  Result := -1;
end;

{ The probe request's elements for Band into Scan. }
procedure BuildBandElements(Device: PAtherosDevice; Band: Integer; var Scan: TWmiScanParameters);
var
  Position, Length: Integer;
  Elements: PByte;
  ElementsLength: Integer;
begin
  if Band = 0 then
  begin
    Move(Rates24[0], Scan.Elements[0], SizeOf(Rates24));
    Scan.ElementsLength := SizeOf(Rates24);
  end
  else
  begin
    Move(Rates5[0], Scan.Elements[0], SizeOf(Rates5));
    Scan.ElementsLength := SizeOf(Rates5);
  end;
  Elements := @Device^.ScanRequest.ProbeElements[0];
  ElementsLength := Device^.ScanRequest.ProbeElementsLength;
  Position := 0;
  while Position + 2 <= ElementsLength do
  begin
    Length := 2 + Elements[Position + 1];
    if Position + Length > ElementsLength then
      Break;
    if ((Band = 1) or (Elements[Position] <> ElementVhtCapabilities)) and
      (Scan.ElementsLength + Length <= MaximumScanElements) then
    begin
      Move(Elements[Position], Scan.Elements[Scan.ElementsLength], Length);
      Inc(Scan.ElementsLength, Length);
    end;
    Inc(Position, Length);
  end;
end;

{ ath10k_scan_stop. }
function StopScanning(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
  Idle: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiStopScanCommand, BuildStopScan(Buffer, 1, AtherosScanId, 0));
  if Result <> 0 then
    ReportNumber(Device, 'failed to stop wmi scan: ', Result)
  else if not WaitForSignal(Device^.ScanCompleted, ScanStopMilliseconds) then
  begin
    Report(Device, 'failed to receive scan abortion completion: timed out');
    Result := ErrorTimedOut;
  end;
  PreviousLevel := AcquireSpinLock(Device^.ScanLock);
  Idle := Device^.ScanState = ScanIdle;
  ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
  if not Idle then
    FinishScan(Device);
end;

{ ath10k_hw_scan for Band's channels, then ath10k_start_scan. }
function StartBandScan(Device: PAtherosDevice; Band: Integer): Integer;
var
  Scan: ^TWmiScanParameters;
  Index: Integer;
  Active: Boolean;
  Buffer: PByte;
  Busy, Idle: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.ScanLock);
  Busy := Device^.ScanState <> ScanIdle;
  if not Busy then
  begin
    ResetEvent(Device^.ScanStarted);
    ResetEvent(Device^.ScanCompleted);
    Device^.ScanState := ScanStarting;
  end;
  ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
  if Busy then
    Exit(ErrorBusy);
  Device^.ScanNextBand := NextBand(Device, Band);
  Scan := @Device^.ScanParameters;
  InitializeScanParameters(Scan^);
  Scan^.VdevId := Device^.VdevId;
  Scan^.ScanId := AtherosScanId;
  BuildBandElements(Device, Band, Scan^);
  Active := False;
  Scan^.ChannelCount := 0;
  for Index := 0 to Device^.ScanRequest.ChannelCount - 1 do
    if (BandOf(Device^.ScanRequest.Frequencies[Index]) = Band) and (Scan^.ChannelCount < MaximumScanChannelsCommand) then
    begin
      Scan^.Channels[Scan^.ChannelCount] := Device^.ScanRequest.Frequencies[Index];
      Inc(Scan^.ChannelCount);
      if not Device^.ScanRequest.Passive[Index] then
        Active := True;
    end;
  { cfg80211's SSIDs: those asked for, and the wildcard of an active scan;
    none makes the scan passive. }
  Scan^.SsidCount := 0;
  if Active then
  begin
    for Index := 0 to Device^.ScanRequest.SsidCount - 1 do
      if (Scan^.SsidCount < MaximumScanSsidsCommand - 1) and (Device^.ScanRequest.SsidLengths[Index] in [1..32]) then
      begin
        Scan^.SsidLengths[Scan^.SsidCount] := Device^.ScanRequest.SsidLengths[Index];
        Move(Device^.ScanRequest.Ssids[Index][0], Scan^.Ssids[Scan^.SsidCount][0],
          Device^.ScanRequest.SsidLengths[Index]);
        Inc(Scan^.SsidCount);
      end;
    Scan^.SsidLengths[Scan^.SsidCount] := 0;
    Inc(Scan^.SsidCount);
  end
  else
    Scan^.ControlFlags := Scan^.ControlFlags or ScanFlagPassive;
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiStartScanCommand, BuildStartScan(Buffer, Scan^));
  if Result = 0 then
  begin
    if not WaitForSignal(Device^.ScanStarted, ScanStartMilliseconds) then
    begin
      if StopScanning(Device) <> 0 then
        Report(Device, 'failed to stop scan');
      Result := ErrorTimedOut;
    end
    else
    begin
      PreviousLevel := AcquireSpinLock(Device^.ScanLock);
      Idle := Device^.ScanState = ScanIdle;
      ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
      if Idle then
        Result := ErrorInvalid;
    end;
  end;
  if Result <> 0 then
  begin
    PreviousLevel := AcquireSpinLock(Device^.ScanLock);
    Device^.ScanState := ScanIdle;
    ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
    Device^.ScanNextBand := -1;
  end;
  { The timeout work is queued whether or not the scan started. }
  SetTimer(Device^.ScanTimer, Scan^.MaximumScanTime + ScanTimeoutMarginMilliseconds, Device^.ScanTimeoutCall);
end;

function AtherosStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Device: PAtherosDevice;
  Band, Status: Integer;
begin
  Device := PAtherosDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.RadioEnabled or Device^.Crashed then
  begin
    Report(Device, 'scan refused: the device is not running, its radio is off, or its firmware crashed');
    Exit;
  end;
  AcquireMutex(Device^.ConfigurationMutex);
  if (Device^.ScanState = ScanIdle) and (Device^.ScanNextBand < 0) then
  begin
    Device^.ScanRequest := Request;
    if Device^.ScanRequest.ChannelCount > MaximumScanChannels then
      Device^.ScanRequest.ChannelCount := MaximumScanChannels;
    Band := NextBand(Device, -1);
    if Band >= 0 then
    begin
      Status := StartBandScan(Device, Band);
      if Status <> 0 then
        ReportNumber(Device, 'failed to start hw scan: ', Status);
      Result := Status = 0;
    end
    else
      Report(Device, 'scan refused: none of its channels is in a band the device has');
  end
  else
    Report(Device, 'scan refused: a scan is already running or a band of the last one is still to come');
  ReleaseMutex(Device^.ConfigurationMutex);
end;

procedure AbortScan(Device: PAtherosDevice);
var
  State: Integer;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.ScanLock);
  State := Device^.ScanState;
  if State = ScanRunning then
    Device^.ScanState := ScanAborting;
  ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
  case State of
    ScanStarting, ScanAborting:
      Report(Device, 'refusing scan abortion due to invalid scan state');
    ScanRunning:
      if StopScanning(Device) <> 0 then
        Report(Device, 'failed to abort scan');
  end;
end;

procedure ContinueScan(Device: PAtherosDevice);
var
  Band: Integer;
begin
  Band := Device^.ScanNextBand;
  if (Band < 0) or (Device^.ScanState <> ScanIdle) then
    Exit;
  if StartBandScan(Device, Band) <> 0 then
  begin
    Device^.ScanNextBand := -1;
    if Device^.Wireless <> nil then
      WirelessScanFinished(Device^.Wireless, True);
  end;
end;

procedure AtherosStopScan(Context: Pointer);
var
  Device: PAtherosDevice;
  Pending: Boolean;
begin
  Device := PAtherosDevice(Context);
  AcquireMutex(Device^.ConfigurationMutex);
  { A band still to come is dropped; the one running is aborted (its
    completion reports the scan aborted). }
  Pending := (Device^.ScanNextBand >= 0) and (Device^.ScanState = ScanIdle);
  Device^.ScanNextBand := -1;
  AbortScan(Device);
  ReleaseMutex(Device^.ConfigurationMutex);
  CancelTimer(Device^.ScanTimer);
  if Pending and (Device^.Wireless <> nil) then
    WirelessScanFinished(Device^.Wireless, True);
end;

end.
