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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The Realtek adapter as a wlan adapter of the 802.11 layer
  (Wireless.Adapters): its capabilities (the RTL8852B: 2.4 and 5 GHz,
  two streams, HT, VHT 80 MHz, HE), the driver routines - scans by the
  firmware, joining (the channel, the BSSID in the address CAM), the
  association (the wider channel, the CMAC table, join information,
  rate adaptation), management and data frames out on the management
  and best-effort rings, keys in the security CAM - and the receive
  side: WLAN frames with their FCS stripped, decrypted frames flagged
  (the CCMP/GCMP header and MIC stay; the layer checks packet numbers),
  the signal from the PPDU status reports that follow each PPDU (frames
  held until their report or the next PPDU), the scan's channel as the
  frequency while the firmware scans. A worker thread finishes what the
  receive path cannot (a scan batch ending).
}
unit RealtekWireless.WlanAdapter;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device;

{ Creates the station role and registers the wlan adapter (passive
  level, after the PHY is up); False on failure. }
function RegisterRealtekAdapter(Device: PRealtekDevice; Description: PChar): Boolean;
{ rtw89_core_unregister_hw (a driver's stop): the adapter leaves the
  802.11 layer and the worker ends; False if it did not. }
function StopRealtekLink(Device: PRealtekDevice): Boolean;
{ The link's memory freed (after StopRealtekLink). }
procedure FreeRealtekLink(Device: PRealtekDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Wireless.AdapterRemoval,
  Processes.Thread,
  IntelWireless.Bytes,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  RealtekWireless.Models,
  RealtekWireless.Descriptors,
  RealtekWireless.ChannelPlan,
  RealtekWireless.PhyStatus,
  RealtekWireless.CommandLayouts,
  RealtekWireless.RateSelection,
  RealtekWireless.Commands,
  RealtekWireless.Pci,
  RealtekWireless.Channel,
  RealtekWireless.Station,
  RealtekWireless.Scan,
  RealtekWireless.Calibration,
  Debug.Output;

const
  WorkScanBatchEnded = $01;
  WorkTrack = $02;
  TrackNanoseconds = 2000 * 1000000;
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;
  PendingFrames = 4;
  PendingFrameBytes = 2400;
  FcsBytes = 4;
  SecurityHeaderBytes = 8;
  { Pairwise keys in address CAM slot 0, group keys 1-3 in slots 2-4,
    each with two security CAM entries (a 256-bit key takes both). }
  PairwiseSlot = 0;

type
  TKeySlot = record
    Installed: Boolean;
    KeyId: Byte;
    KeyType: Byte;
    CamIndex: Byte;
    MicBytes: Byte;
    TransmitPn: QWord;
  end;

  TPendingFrame = record
    Length: Integer;
    Info: TWirelessReceiveInfo;
    Bytes: array[0..PendingFrameBytes - 1] of Byte;
  end;

  PRealtekLink = ^TRealtekLink;
  TRealtekLink = record
    Device: PRealtekDevice;
    Wireless: PWirelessDevice;
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
    { Keys (the wireless lock; read by the transmit path). }
    Keys: array[0..4] of TKeySlot;
    { Transmitting (dispatch level). }
    TransmitLock: TSpinLock;
    TransmitBuffer: array[0..DataSlotBytes - 1] of Byte;
    { Receiving: frames of the current PPDU waiting for its report. }
    ReceiveLock: TSpinLock;
    Pending: array[0..PendingFrames - 1] of TPendingFrame;
    PendingCount: Integer;
    PendingPpdu: Byte;
    PendingSince: QWord;
    LastRawRssi: Byte;
    LastSignal: LongInt;
    LastReceiveRate: LongWord;
    Associated: Boolean;
    { The driver's stop: the worker ends at Stopping, as the kernel's,
      and says so with WorkerEnded. }
    Stopping: Boolean;
    WorkerRunning: Boolean;
    WorkerEnded: TEvent;
  end;

var
  { The adapters (by device), for the C2H forward. }
  Links: array[0..3] of PRealtekLink;
  LinkCount: Integer;

function LinkOf(Device: PRealtekDevice): PRealtekLink;
var
  Index: Integer;
begin
  for Index := 0 to LinkCount - 1 do
    if Links[Index]^.Device = Device then
      Exit(Links[Index]);
  Result := nil;
end;

procedure QueueWork(Link: PRealtekLink; Work: PtrUInt);
begin
  AtomicOr(Link^.WorkPending, Work);
  SignalEvent(Link^.WorkEvent);
end;

{ --- Receiving ---------------------------------------------------------------- }

procedure DeliverPending(Link: PRealtekLink; RawRssi: Byte; Known: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to Link^.PendingCount - 1 do
  begin
    if Known then
      Link^.Pending[Index].Info.SignalDbm := RawRssiToDbm(RawRssi);
    WirelessFrameReceived(Link^.Wireless, @Link^.Pending[Index].Bytes[0], Link^.Pending[Index].Length,
      Link^.Pending[Index].Info);
  end;
  Link^.PendingCount := 0;
end;

{ The legacy rate (100 kbit/s) of an RX rate code, 0 for others. }
function LegacyRate(Rate: Word): LongWord;
const
  Rates: array[0..11] of Word = (10, 20, 55, 110, 60, 90, 120, 180, 240, 360, 480, 540);
begin
  if Rate < 12 then
    Result := Rates[Rate]
  else
    Result := 0;
end;

function MicBytesOf(SecurityType: Byte): LongWord;
begin
  case SecurityType of
    KeyTypeCcmp128: Result := 8;
    KeyTypeCcmp256, KeyTypeGcmp128, KeyTypeGcmp256: Result := 16;
  else
    Result := 8;
  end;
end;

procedure ReceiveFrame(Device: PRealtekDevice; Descriptor: Pointer; Frame: PByte; Length: Integer);
var
  Link: PRealtekLink;
  Description: ^TReceiveDescription;
  Status: TPpduStatus;
  Info: TWirelessReceiveInfo;
  Channel, Band: Byte;
begin
  Link := LinkOf(Device);
  if (Link = nil) or (Link^.Wireless = nil) then
    Exit;
  Description := Descriptor;
  AcquireSpinLockAtCurrentLevel(Link^.ReceiveLock);
  if Description^.PacketType = ReceiveTypePpduStatus then
  begin
    if ParsePpduStatus(Frame, Length, Description^.MacInfoValid, Status) and (Status.RawRssi <> 0) then
    begin
      Link^.LastRawRssi := Status.RawRssi;
      Link^.LastSignal := RawRssiToDbm(Status.RawRssi);
      if (Link^.PendingCount > 0) and (Link^.PendingPpdu = Description^.PpduCount) then
      begin
        { A scan's frames: IE01 names the channel they came on. }
        if Status.HasChannelIndex and Device^.Scanning then
        begin
          DecodeChannelIndex(Status.ChannelIndex, Channel, Band);
          if (Band = RealtekBand2Ghz) and (Channel >= 1) and (Channel <= 13) then
            Link^.Pending[0].Info.Frequency := 2407 + LongWord(Channel) * 5
          else if Band = RealtekBand5Ghz then
            Link^.Pending[0].Info.Frequency := 5000 + LongWord(Channel) * 5;
        end;
        DeliverPending(Link, Status.RawRssi, True);
      end;
    end;
    ReleaseSpinLockAtCurrentLevel(Link^.ReceiveLock);
    Exit;
  end;
  if Description^.Crc32Error or (Length < 10 + FcsBytes) then
  begin
    ReleaseSpinLockAtCurrentLevel(Link^.ReceiveLock);
    Exit;
  end;
  { APPEND_FCS is set: the last four bytes are the FCS. }
  Dec(Length, FcsBytes);
  FillChar(Info, SizeOf(Info), 0);
  if Device^.Scanning and (CurrentScanFrequency(Device) <> 0) then
    Info.Frequency := CurrentScanFrequency(Device)
  else
    Info.Frequency := Device^.Channel.PrimaryFrequency;
  Info.SignalDbm := Link^.LastSignal;
  Info.Rate := LegacyRate(Description^.DataRate);
  if Description^.HardwareDecrypted then
  begin
    Info.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent or ReceiveMicPresent;
    Info.MicBytes := MicBytesOf(Description^.SecurityType);
  end
  else if Description^.IcvError then
    Info.Flags := ReceiveDecryptFailed;
  if Info.Rate <> 0 then
    Link^.LastReceiveRate := Info.Rate;
  { A new PPDU: what waited for the previous one's report goes now. }
  if (Link^.PendingCount > 0) and (Link^.PendingPpdu <> Description^.PpduCount) then
    DeliverPending(Link, 0, False);
  if (Length > PendingFrameBytes) or (Link^.PendingCount >= PendingFrames) then
  begin
    DeliverPending(Link, 0, False);
    WirelessFrameReceived(Link^.Wireless, Frame, Length, Info);
    ReleaseSpinLockAtCurrentLevel(Link^.ReceiveLock);
    Exit;
  end;
  Move(Frame^, Link^.Pending[Link^.PendingCount].Bytes[0], Length);
  Link^.Pending[Link^.PendingCount].Length := Length;
  Link^.Pending[Link^.PendingCount].Info := Info;
  if Link^.PendingCount = 0 then
    Link^.PendingSince := ClockNanoseconds;
  Link^.PendingPpdu := Description^.PpduCount;
  Inc(Link^.PendingCount);
  ReleaseSpinLockAtCurrentLevel(Link^.ReceiveLock);
end;

procedure FlushStalePending(Link: PRealtekLink);
var
  Previous: TPriorityLevel;
begin
  Previous := AcquireSpinLock(Link^.ReceiveLock);
  if (Link^.PendingCount > 0) and (ClockNanoseconds - Link^.PendingSince > 20 * 1000000) then
    DeliverPending(Link, 0, False);
  ReleaseSpinLock(Link^.ReceiveLock, Previous);
end;

procedure ForwardC2h(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte; Length: Integer);
var
  Link: PRealtekLink;
begin
  Link := LinkOf(Device);
  if (Category = C2hCategoryMac) and (ClassId = C2hClassOffload) then
  begin
    if (FunctionId = C2hFunctionScanOffload) and (Link <> nil) then
    begin
      if HandleScanReport(Device, Payload, Length) then
        QueueWork(Link, WorkScanBatchEnded);
    end;
    Exit;
  end;
  { Firmware logs and the rest are counted only. }
end;

{ --- Transmitting ------------------------------------------------------------- }

function HeaderLength(Frame: PByte): Integer;
begin
  Result := 24;
  if (Frame[0] and $0C) = $08 then
  begin
    if (Frame[1] and $03) = $03 then
      Inc(Result, 6);
    if (Frame[0] and $80) <> 0 then
    begin
      Inc(Result, 2);
      if (Frame[1] and $80) <> 0 then
        Inc(Result, 4);
    end;
  end;
end;

function LowestRate(Device: PRealtekDevice): Word;
begin
  if Device^.Channel.Band = RealtekBand2Ghz then
    Result := HardwareRateCck1
  else
    Result := HardwareRateOfdm6;
end;

function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Link: PRealtekLink;
  Description: TTransmitDescription;
begin
  Link := PRealtekLink(Context);
  FillChar(Description, SizeOf(Description), 0);
  Description.Qsel := QselManagement;
  Description.MacId := Link^.Device^.MacId;
  Description.WdInfo := True;
  Description.UseRate := True;
  Description.DisableDataFallback := True;
  Description.DataRate := LowestRate(Link^.Device);
  Description.HardwareSequenceSelect := 1;
  Description.HardwareSequenceMode := 1;
  Description.Broadcast := (Frame[4] and 1) <> 0;
  Result := SendFrame(Link^.Device, ChannelManagement, Description, Frame, Length);
end;

function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Link: PRealtekLink;
  Device: PRealtekDevice;
  Description: TTransmitDescription;
  Header: Integer;
  Key: ^TKeySlot;
  Pn: QWord;
  Previous: TPriorityLevel;
  Buffer: PByte;
begin
  Link := PRealtekLink(Context);
  Device := Link^.Device;
  FillChar(Description, SizeOf(Description), 0);
  Description.Qsel := QselBestEffort0;
  Description.MacId := Device^.MacId;
  Description.WdInfo := True;
  Description.Sequence := GetWord(Frame, 22) shr 4;
  Description.Broadcast := (Frame[4] and 1) <> 0;
  Description.DataRetryLowestRate := LowestRate(Device);
  Header := HeaderLength(Frame);
  Description.HeaderLlcLength := Header shr 1;
  Key := @Link^.Keys[PairwiseSlot];
  if (not Key^.Installed) or ((Flags and TransmitNoEncryption) <> 0) or
    (Length + SecurityHeaderBytes > DataSlotBytes - DataFrameOffset) then
  begin
    Result := SendFrame(Device, ChannelBestEffort, Description, Frame, Length);
    if not Result then
      Device^.TransmitBlocked := True;
    Exit;
  end;
  { The key's header is the driver's to build (no hardware security
    header on this chip, rtw89's IEEE80211_KEY_FLAG_GENERATE_IV); the
    hardware encrypts the body and appends the MIC. }
  Previous := AcquireSpinLock(Link^.TransmitLock);
  Buffer := @Link^.TransmitBuffer[0];
  Move(Frame^, Buffer^, Header);
  Buffer[1] := Buffer[1] or $40;
  Inc(Key^.TransmitPn);
  Pn := Key^.TransmitPn;
  Buffer[Header] := Pn and $FF;
  Buffer[Header + 1] := (Pn shr 8) and $FF;
  Buffer[Header + 2] := 0;
  Buffer[Header + 3] := $20 or ((Key^.KeyId and 3) shl 6);
  Buffer[Header + 4] := (Pn shr 16) and $FF;
  Buffer[Header + 5] := (Pn shr 24) and $FF;
  Buffer[Header + 6] := (Pn shr 32) and $FF;
  Buffer[Header + 7] := (Pn shr 40) and $FF;
  Move(Frame[Header], Buffer[Header + SecurityHeaderBytes], Length - Header);
  Description.SecurityEnable := True;
  Description.SecurityType := Key^.KeyType;
  Description.SecurityCamIndex := Key^.CamIndex;
  Description.SecurityKeyId := Key^.KeyId;
  Result := SendFrame(Device, ChannelBestEffort, Description, Buffer, Length + SecurityHeaderBytes);
  if not Result then
  begin
    Dec(Key^.TransmitPn);
    Device^.TransmitBlocked := True;
  end;
  ReleaseSpinLock(Link^.TransmitLock, Previous);
end;

procedure TransmitSpaceFreed(Device: PRealtekDevice);
var
  Link: PRealtekLink;
begin
  Link := LinkOf(Device);
  if (Link <> nil) and (Link^.Wireless <> nil) then
    WirelessTransmitReady(Link^.Wireless);
end;

{ --- Keys ------------------------------------------------------------------- }

function KeyTypeOf(Cipher: LongWord): Integer;
begin
  case Cipher of
    WirelessCipherCcmp128: Result := KeyTypeCcmp128;
    WirelessCipherCcmp256: Result := KeyTypeCcmp256;
    WirelessCipherGcmp128: Result := KeyTypeGcmp128;
    WirelessCipherGcmp256: Result := KeyTypeGcmp256;
  else
    Result := -1;
  end;
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Link: PRealtekLink;
  Device: PRealtekDevice;
  Slot, KeyType, Index: Integer;
  Buffer: array[0..23] of Byte;
  Previous: TPriorityLevel;
begin
  Link := PRealtekLink(Context);
  Device := Link^.Device;
  Result := False;
  { The IGTK and BIGTK stay with the layer (BIP in software). }
  if (Key.Kind <> 1) and (Key.Kind <> 2) then
    Exit(True);
  KeyType := KeyTypeOf(Key.Cipher);
  if KeyType < 0 then
    Exit;
  if Key.Kind = 1 then
    Slot := PairwiseSlot
  else if (Key.KeyIndex >= 1) and (Key.KeyIndex <= 3) then
    Slot := 1 + Key.KeyIndex
  else
    Exit;
  Index := Slot * 2;
  FillSecurityCam(@Buffer[0], Index, KeyType, False, @Key.Key[0]);
  if not SendH2c(Device, CategoryMac, ClassSecurityCam, FunctionSecurityCamUpdate, @Buffer[0], 24, False) then
    Exit;
  if Key.KeyLength > 16 then
  begin
    FillSecurityCam(@Buffer[0], Index, KeyType, True, @Key.Key[0]);
    if not SendH2c(Device, CategoryMac, ClassSecurityCam, FunctionSecurityCamUpdate, @Buffer[0], 24, False) then
      Exit;
  end;
  Previous := AcquireSpinLock(Link^.TransmitLock);
  Link^.Keys[Slot].Installed := True;
  Link^.Keys[Slot].KeyId := Key.KeyIndex;
  Link^.Keys[Slot].KeyType := KeyType;
  Link^.Keys[Slot].CamIndex := Index;
  Link^.Keys[Slot].TransmitPn := 0;
  ReleaseSpinLock(Link^.TransmitLock, Previous);
  { rtw89_cam_attach_sec_cam: the address CAM points at the entry. }
  Device^.SecurityKeyIds[Slot] := Key.KeyIndex and 3;
  Device^.SecurityEntries[Slot] := Index;
  Device^.SecurityCamValid := Device^.SecurityCamValid or (1 shl Slot);
  Result := UpdateAddressCam(Device, Device^.Address, RoleInfoChange);
end;

procedure RemoveKeys(Context: Pointer);
var
  Link: PRealtekLink;
  Previous: TPriorityLevel;
  Index: Integer;
begin
  Link := PRealtekLink(Context);
  Previous := AcquireSpinLock(Link^.TransmitLock);
  for Index := 0 to High(Link^.Keys) do
    Link^.Keys[Index].Installed := False;
  ReleaseSpinLock(Link^.TransmitLock, Previous);
  Link^.Device^.SecurityCamValid := 0;
  UpdateAddressCam(Link^.Device, Link^.Device^.Address, RoleInfoChange);
end;

{ --- Scans, joins ------------------------------------------------------------ }

function StartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
begin
  CalibrationScanNotify(PRealtekLink(Context)^.Device, True);
  Result := StartFirmwareScan(PRealtekLink(Context)^.Device, Request);
  if not Result then
    CalibrationScanNotify(PRealtekLink(Context)^.Device, False);
end;

procedure StopScan(Context: Pointer);
var
  Link: PRealtekLink;
begin
  Link := PRealtekLink(Context);
  if not Link^.Device^.Scanning then
    Exit;
  StopFirmwareScan(Link^.Device);
  CalibrationScanNotify(Link^.Device, False);
  WirelessScanFinished(Link^.Wireless, True);
end;

{ __rtw89_set_channel, then the band's TSSI set-up and the channel's
  calibrations (rtw8852b_rfk_band_changed, rtw8852b_rfk_channel). }
procedure TuneAndCalibrate(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  BandChanged: Boolean;
begin
  BandChanged := (not Device^.Channel.Valid) or (Device^.Channel.Band <> Channel.Band);
  SetRealtekChannel(Device, Channel);
  if BandChanged then
    CalibrationBandChanged(Device);
  CalibrateChannel(Device);
end;

function JoinNetwork(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Link: PRealtekLink;
  Device: PRealtekDevice;
  Channel: TRealtekChannel;
begin
  Link := PRealtekLink(Context);
  Device := Link^.Device;
  Result := False;
  if not MakeRealtekChannel(Join.Frequency, 0, 20, Channel) then
    Exit;
  if Device^.Scanning then
    StopScan(Context);
  TuneAndCalibrate(Device, Channel);
  Device^.BeaconInterval := Join.BeaconInterval;
  Device^.DtimPeriod := Join.DtimPeriod;
  Result := SetStationBssid(Device, Join.Bssid);
end;

procedure Leave(Context: Pointer);
var
  Link: PRealtekLink;
  Zero: array[0..5] of Byte;
begin
  Link := PRealtekLink(Context);
  if Link^.Associated then
    DisconnectStation(Link^.Device);
  Link^.Associated := False;
  RemoveKeys(Context);
  FillChar(Zero, SizeOf(Zero), 0);
  SetStationBssid(Link^.Device, Zero);
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Link: PRealtekLink;
  Device: PRealtekDevice;
  Channel: TRealtekChannel;
  Rate: TRateAdaptation;
begin
  Link := PRealtekLink(Context);
  Device := Link^.Device;
  if (Association.ChannelWidth > 20) and
    MakeRealtekChannel(Association.Frequency, Association.CenterFrequency, Association.ChannelWidth, Channel) then
    TuneAndCalibrate(Device, Channel);
  SelectRates(Association.ResponseElements, Association.ResponseElementsLength,
    Device^.Channel.Band = RealtekBand2Ghz, Association.SupportedRates, Device^.Channel.Width, Device^.MacId,
    Link^.LastRawRssi, Association.UseHt, Association.UseVht, Association.UseHe, Rate);
  Rate.UpdateAll := True;
  Result := AssociateStation(Device, Association.AssociationId, Association.UseHe, Association.BeaconInterval,
    Association.DtimPeriod, Rate);
  Link^.Associated := Result;
  Say(Device, 'associated, AID ');
  DebugWriteDecimal(Association.AssociationId);
  DebugWrite(', channel ');
  DebugWriteDecimal(Device^.Channel.PrimaryChannel);
  DebugWrite(' at ');
  DebugWriteDecimal(WidthMegahertz(Device^.Channel.Width));
  DebugWrite(' MHz, rate mask 0x');
  DebugWriteHex(Rate.Mask shr 32, 8);
  DebugWriteHex(LongWord(Rate.Mask), 8);
  DebugWrite(', modes 0x');
  DebugWriteHex(Rate.Mode, 2);
  SayEnd;
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := Enabled;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
begin
end;

procedure GetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
var
  Link: PRealtekLink;
begin
  Link := PRealtekLink(Context);
  Info.SignalDbm := Link^.LastSignal;
  Info.TransmitRate := 0;
  Info.ReceiveRate := Link^.LastReceiveRate;
end;

{ --- The worker -------------------------------------------------------------- }

procedure RunWorker(Context: Pointer);
var
  Link: PRealtekLink;
  Work: PtrUInt;
  LastTrack: QWord;
begin
  Link := PRealtekLink(Context);
  LastTrack := ClockNanoseconds;
  repeat
    WaitForEventWithOptions(Link^.WorkEvent, 20, False);
    if Link^.Stopping then
      Break;
    FlushStalePending(Link);
    if ClockNanoseconds - LastTrack >= TrackNanoseconds then
    begin
      LastTrack := ClockNanoseconds;
      AtomicOr(Link^.WorkPending, WorkTrack);
    end;
    Work := AtomicExchange(Link^.WorkPending, 0);
    if Work = 0 then
      Continue;
    AcquireMutex(WirelessLock);
    if (Work and WorkScanBatchEnded) <> 0 then
      if not ContinueFirmwareScan(Link^.Device) then
      begin
        CalibrationScanNotify(Link^.Device, False);
        WirelessScanFinished(Link^.Wireless, False);
      end;
    if (Work and WorkTrack) <> 0 then
      if Link^.Associated and not Link^.Device^.Scanning then
        TrackCalibration(Link^.Device);
    ReleaseMutex(WirelessLock);
  until Link^.Stopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Link^.WorkerEnded);
end;

{ --- Registering ------------------------------------------------------------- }

procedure AddBand(var Band: TWirelessBand; First5Ghz: Boolean; const Channels: array of Byte;
  const Rates: array of Byte);
var
  Index: Integer;
begin
  Band.ChannelCount := Length(Channels);
  for Index := 0 to High(Channels) do
  begin
    if First5Ghz then
      Band.Frequencies[Index] := 5000 + Channels[Index] * 5
    else
      Band.Frequencies[Index] := 2407 + Channels[Index] * 5;
    { DFS channels: listen only (the layer's rules decide too). }
    if First5Ghz and (Channels[Index] >= 52) and (Channels[Index] <= 144) then
      Band.ChannelFlags[Index] := BandChannelDfs or BandChannelPassive;
  end;
  Band.RateCount := Length(Rates);
  for Index := 0 to High(Rates) do
    Band.Rates[Index] := Rates[Index];
end;

procedure DescribeCapabilities(Device: PRealtekDevice; out Capabilities: TWirelessCapabilities);
const
  HtCapabilities: array[0..27] of Byte = (45, 26, $EF, $01, $1B, $FF, $FF, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);
  VhtCapabilities: array[0..13] of Byte = (191, 12, $B2, $01, $80, $33, $FA, $FF, $00, $00, $FA, $FF, $00, $00);
  HeCapabilities: array[0..25] of Byte = (255, 24, 35, $01, $00, $08, $12, $00, $10, $02, $40, $00, $00, $00,
    $00, $00, $00, $00, $00, $FA, $FF, $FA, $FF, $00, $00, $00);
var
  Position: Integer;

  procedure Append(Text: PChar);
  begin
    while (Text^ <> #0) and (Position < High(Capabilities.FirmwareVersion)) do
    begin
      Capabilities.FirmwareVersion[Position] := Text^;
      Inc(Position);
      Inc(Text);
    end;
  end;

  procedure AppendDigit(Value: Byte);
  begin
    if Position < High(Capabilities.FirmwareVersion) then
    begin
      Capabilities.FirmwareVersion[Position] := Char(Ord('0') + Value);
      Inc(Position);
    end;
  end;

  procedure AppendNumber(Value: Byte);
  begin
    if Value >= 100 then
      AppendDigit(Value div 100);
    if Value >= 10 then
      AppendDigit((Value div 10) mod 10);
    AppendDigit(Value mod 10);
  end;

begin
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.Flags := CapabilityHighThroughput or CapabilityVeryHighThroughput or CapabilityHighEfficiency or
    CapabilityProtectedManagement or CapabilitySae or CapabilityScanWhileAssociated;
  AddBand(Capabilities.Bands[0], False, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    [2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108]);
  AddBand(Capabilities.Bands[1], True, [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128,
    132, 136, 140, 144, 149, 153, 157, 161, 165], [12, 18, 24, 36, 48, 72, 96, 108]);
  Capabilities.HtCapabilitiesLength := SizeOf(HtCapabilities);
  Move(HtCapabilities[0], Capabilities.HtCapabilities[0], SizeOf(HtCapabilities));
  Capabilities.VhtCapabilitiesLength := SizeOf(VhtCapabilities);
  Move(VhtCapabilities[0], Capabilities.VhtCapabilities[0], SizeOf(VhtCapabilities));
  Capabilities.HeCapabilitiesLength := SizeOf(HeCapabilities);
  Move(HeCapabilities[0], Capabilities.HeCapabilities[0], SizeOf(HeCapabilities));
  Capabilities.Ciphers := (1 shl WirelessCipherCcmp128) or (1 shl WirelessCipherCcmp256) or
    (1 shl WirelessCipherGcmp128) or (1 shl WirelessCipherGcmp256) or (1 shl WirelessCipherBipCmac128);
  Capabilities.MaximumScanSsids := MaximumScanSsids;
  Position := 0;
  Append('rtw89 ');
  AppendNumber(Device^.FirmwareMajor);
  Append('.');
  AppendNumber(Device^.FirmwareMinor);
  Append('.');
  AppendNumber(Device^.FirmwareSubVersion);
  Append('.');
  AppendNumber(Device^.FirmwareSubIndex);
end;

function RegisterRealtekAdapter(Device: PRealtekDevice; Description: PChar): Boolean;
var
  Link: PRealtekLink;
  Routines: TWirelessDriverRoutines;
  Capabilities: TWirelessCapabilities;
  Address: TWirelessAddress;
  Index: Integer;
begin
  Result := False;
  if LinkCount > High(Links) then
    Exit;
  Link := AllocateZeroedKernelMemory(SizeOf(TRealtekLink));
  if Link = nil then
    Exit;
  Link^.Device := Device;
  Link^.LastSignal := -90;
  InitializeSpinLock(Link^.TransmitLock);
  InitializeSpinLock(Link^.ReceiveLock);
  InitializeEvent(Link^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Link^.WorkerEnded, EventKindNotification, False);
  if not CreateStationRole(Device) then
  begin
    FreeKernelMemory(Link);
    Exit;
  end;
  Links[LinkCount] := Link;
  Inc(LinkCount);
  SetC2hForward(@ForwardC2h);
  Device^.FrameHandler := @ReceiveFrame;
  Device^.TransmitReadyHandler := @TransmitSpaceFreed;
  FillChar(Routines, SizeOf(Routines), 0);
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
  DescribeCapabilities(Device, Capabilities);
  for Index := 0 to 5 do
    Address[Index] := Device^.Address[Index];
  Link^.Wireless := RegisterWirelessAdapter(Routines, Link, Address, Description, Capabilities);
  if Link^.Wireless = nil then
  begin
    SayLine(Device, 'the 802.11 layer took no more adapters');
    Exit;
  end;
  Link^.WorkerRunning := CreateSystemThread(@RunWorker, Link, WorkerPriority, 'rtw89-work', False,
    WorkerStackBytes) <> nil;
  if not Link^.WorkerRunning then
    SayLine(Device, 'no worker thread: scans will not end');
  Result := True;
end;

const
  WorkerEndMilliseconds = 5000;

function StopRealtekLink(Device: PRealtekDevice): Boolean;
var
  Link: PRealtekLink;
begin
  Result := True;
  Link := LinkOf(Device);
  if Link = nil then
    Exit;
  { ieee80211_unregister_hw. }
  if Link^.Wireless <> nil then
    UnregisterWirelessAdapter(Link^.Wireless);
  Link^.Stopping := True;
  SignalEvent(Link^.WorkEvent);
  if Link^.WorkerRunning then
    Result := WaitForEventWithOptions(Link^.WorkerEnded, WorkerEndMilliseconds, False) = WaitSignaled;
  if Result then
    Link^.WorkerRunning := False;
end;

procedure FreeRealtekLink(Device: PRealtekDevice);
var
  Link: PRealtekLink;
  Index, Position: Integer;
begin
  Link := LinkOf(Device);
  if Link = nil then
    Exit;
  Position := 0;
  for Index := 0 to LinkCount - 1 do
    if Links[Index] <> Link then
    begin
      Links[Position] := Links[Index];
      Inc(Position);
    end;
  LinkCount := Position;
  Links[LinkCount] := nil;
  if LinkCount = 0 then
    SetC2hForward(nil);
  Device^.FrameHandler := nil;
  Device^.TransmitReadyHandler := nil;
  FreeKernelMemory(Link);
end;

end.
