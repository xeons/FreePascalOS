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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  Received frames to the 802.11 layer (rtw88's rtw_pci_rx_napi with
  rtw_rx_fill_rx_status and rtw_rx_stats): the FCS stripped, decrypted
  ones flagged (the CCMP header and MIC stay, as rtw88 reports only
  RX_FLAG_DECRYPTED), the signal from the PHY status; the access
  point's frames feed its RSSI average and its beacons the watchdog's
  beacon count (rtw_rx_addr_match, rtw_rx_phy_stat); the unicast data
  counted for the watchdog (and the link report, with its
  retransmissions); the access point's duplicates dropped
  (mac80211's ieee80211_rx_h_check_dup); block-ack requests and action
  frames go to
  RealtekWirelessAc.Aggregation and the QoS data of a block-ack session
  through its reorder buffer.
}
unit RealtekWirelessAc.ReceivePath;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ Device^.FrameHandler (the receive deferred call). }
procedure ReceiveFrame(Device: PAcDevice; StatusPointer: Pointer; Frame: PByte; Length: Integer);

implementation

uses
  IntelWireless.Bytes,
  Wireless.Adapters,
  Wireless.Devices,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.RateSelection,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Link,
  MediatekWireless.BlockAckCommands,
  RealtekWirelessAc.Aggregation;

const
  FcsBytes = 4;

function SameAddress(A, B: PByte): Boolean;
begin
  Result := (A[0] = B[0]) and (A[1] = B[1]) and (A[2] = B[2]) and (A[3] = B[3]) and (A[4] = B[4]) and (A[5] = B[5]);
end;

{ get_hdr_bssid. }
function FrameBssid(Frame: PByte): PByte;
begin
  case Frame[1] and 3 of
    0: Result := Frame + 16;
    1: Result := Frame + 4;
    2: Result := Frame + 10;
  else
    Result := nil;
  end;
end;

procedure ReceiveFrame(Device: PAcDevice; StatusPointer: Pointer; Frame: PByte; Length: Integer);
var
  Status: PReceiveStatus;
  Info: TWirelessReceiveInfo;
  Bssid: PByte;
begin
  if (CurrentLink = nil) or (CurrentLink^.Wireless = nil) then
    Exit;
  Status := StatusPointer;
  if Length < 10 + FcsBytes then
    Exit;
  { rtw_rx_stats: unicast data (its FCS included), before mac80211's
    checks. }
  if ((Frame[0] and $0C) = $08) and ((Frame[4] and 1) = 0) then
  begin
    Inc(Device^.Traffic.ReceiveUnicastBytes, Length);
    Inc(Device^.Traffic.ReceiveCount);
    { The link report's: and the retransmissions (IEEE80211_FCTL_RETRY). }
    Inc(Device^.Traffic.ReportReceiveFrames);
    if (Frame[1] and $08) <> 0 then
      Inc(Device^.Traffic.ReportReceiveRetries);
  end;
  { mac80211 drops RX_FLAG_FAILED_FCS_CRC frames. }
  if Status^.CrcError then
    Exit;
  Dec(Length, FcsBytes);
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := Device^.Frequency;
  if Status^.HasSignal then
    Info.SignalDbm := Status^.SignalPower
  else
    Info.SignalDbm := Device^.LastSignal;
  Info.Rate := DescriptorRateBitrate(Status^.Rate, Status^.Bandwidth, False);
  if Status^.Decrypted then
  begin
    Info.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent or ReceiveMicPresent;
    Info.MicBytes := 8;
  end
  else if Status^.IcvError then
    Info.Flags := ReceiveDecryptFailed;
  { rtw_rx_addr_match: the access point's frames to us and its beacons
    feed its RSSI average (rtw_rx_phy_stat: and the beacon count). }
  if not Status^.IcvError and Status^.PhyStatus and ((Frame[0] and $0C) <> $04) and Device^.StationAdded then
  begin
    Bssid := FrameBssid(Frame);
    if (Bssid <> nil) and SameAddress(Bssid, @Device^.Bssid[0]) and
      (SameAddress(Frame + 4, @Device^.Address[0]) or (Frame[0] = $80)) then
    begin
      if Frame[0] = $80 then
        Inc(Device^.Traffic.Beacons);
      AddStationRssi(Device, Status^.Rssi);
      Device^.LastSignal := Info.SignalDbm;
    end;
  end;
  { ieee80211_rx_h_check_dup for the access point's frames (rx->sta);
    rtw88 leaves it to mac80211 (no RX_FLAG_DUP_VALIDATED). }
  if Device^.StationAdded and SameAddress(Frame + 10, @Device^.Bssid[0]) and
    IsDuplicateFrame(Device^.StationLastSequenceControl, Frame, Length) then
    Exit;
  { ieee80211_rx_h_sta_process: the station's last_rate, from its frames
    that carry data (ieee80211_is_data_present) to a unicast address,
    not its beacons or its group-addressed data (sent at a basic rate). }
  if ((Frame[0] and $4C) = $08) and ((Frame[4] and 1) = 0) and (Info.Rate <> 0) and Device^.StationAdded and
    SameAddress(Frame + 10, @Device^.Bssid[0]) then
    Device^.LastReceiveRate := Info.Rate;
  { ieee80211_rx_h_ctrl: a block-ack request moves its TID's reorder
    window; the 802.11 layer drops control frames. }
  if InterceptBlockAckRequest(Device, Frame, Length) then
    Exit;
  if InterceptBlockAckAction(Device, Frame, Length, Status^.Decrypted) then
    Exit;
  if ReorderReceived(Device, Frame, Length, Info) then
    Exit;
  WirelessFrameReceived(CurrentLink^.Wireless, Frame, Length, Info);
end;

end.
