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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Firmware notifications iwlmvm acts on, decoded, and its decisions:
    BA_NOTIF (iwl_compressed_ba_notif, mvm/tx.c iwl_mvm_rx_ba_notif): for
      frames the firmware sent in an aggregate the TX response does not
      come; the block-ack notification names, per TFD queue, the index
      up to which the queue is reclaimed.
    SESSION_PROTECTION_NOTIF (mvm/time-event.c
      iwl_mvm_rx_session_protect_notif): the protection ended or failed;
      associated with no beacon heard yet (DTIM period unknown) that is
      a connection loss.
    TLC_MNG_UPDATE_NOTIF (mvm/rs-fw.c iwl_mvm_tlc_update_notif): the
      rate the firmware's rate scaling sends at now (the link's transmit
      rate), and the A-MSDU sizes it allows.
    MISSED_BEACONS_NOTIFICATION (v4, mvm/mac-ctxt.c
      iwl_mvm_handle_missed_beacons_notif): 19 or more missed beacons in
      a row with 4 or more since the last frame received is a
      connection loss; more than 8 since the last frame only a beacon
      loss told to the layer (cqm), no disconnection.
    CT_KILL_NOTIFICATION (mvm/tt.c iwl_mvm_ct_kill_notif): the radio is
      blocked as by a switch (HW_CTKILL), and unblocked after
      ct_kill_duration (5 s) since the firmware does the CT-kill itself.
    DTS_MEASUREMENT_NOTIF_WIDE: the temperature.
  And rate_n_flags (format 2, fw_rates_ver 2 of firmware API 89; format
  3 read alike) as a rate in units of 100 kbit/s.
  Pure: the host test checks it.
}
unit IntelWireless.FirmwareEvents;

{$mode objfpc}
{$pointermath on}

interface

const
  CompressedBaHeaderBytes = 32;
  CompressedBaTfdBytes = 8;
  SessionProtectionNotificationBytes = 16;
  TlcUpdateBytes = 20;
  MissedBeaconsV4Bytes = 12;

  { IWL_TLC_NOTIF_FLAG_*. }
  TlcNotifyRate = $01;
  TlcNotifyAmsdu = $02;

  { IWL_MVM_MISSED_BEACONS_THRESHOLD(_LONG), ..._SINCE_RX_THOLD. }
  MissedBeaconsThreshold = 8;
  MissedBeaconsThresholdLong = 19;
  MissedBeaconsSinceReceiveThreshold = 4;

  { iwl_mvm_default_tt_params.ct_kill_duration (seconds). }
  CtKillDurationMilliseconds = 5000;

type
  TMissedBeaconAction = (MissedBeaconNothing, MissedBeaconLoss, MissedBeaconConnectionLoss);

  TCompressedBa = record
    StationId: Byte;
    Transmitted: Word;
    Acknowledged: Word;
    TxRate: LongWord;
    TfdCount: Integer;
  end;

  TSessionProtectionNotification = record
    MacLinkId: LongWord;
    Status: LongWord;
    Start: LongWord;
    ConfigurationId: LongWord;
  end;

  TTlcUpdate = record
    StationId: Byte;
    Flags: LongWord;
    Rate: LongWord;
    AmsduSize: LongWord;
    AmsduEnabled: LongWord;
  end;

  TMissedBeacons = record
    LinkId: LongWord;
    SinceLastReceived: LongWord;
    Consecutive: LongWord;
  end;

{ The header; False when short or the TFD entries do not fit. }
function DecodeCompressedBa(Payload: PByte; Length: Integer; out Ba: TCompressedBa): Boolean;
{ TFD entry Index: the queue, the index to reclaim up to, the TID. }
procedure CompressedBaTfd(Payload: PByte; Index: Integer; out Queue, TfdIndex: Word; out Tid: Byte);
function DecodeSessionProtection(Payload: PByte; Length: Integer; out Notification: TSessionProtectionNotification):
  Boolean;
{ iwl_mvm_te_check_disconnect for a station: the end (or failure) of the
  protection is a connection loss unless associated with a DTIM period
  known. Not associated: nothing (mac80211's timeouts do it). }
function SessionProtectionLosesConnection(Associated: Boolean; DtimPeriod: LongWord): Boolean;
function DecodeTlcUpdate(Payload: PByte; Length: Integer; out Update: TTlcUpdate): Boolean;
{ The A-MSDU size iwlwifi keeps: below 2000 none. }
function TlcAmsduSize(const Update: TTlcUpdate): LongWord;
function DecodeMissedBeacons(Payload: PByte; Length: Integer; out Missed: TMissedBeacons): Boolean;
function MissedBeaconsAction(const Missed: TMissedBeacons): TMissedBeaconAction;
{ The temperature (degrees) of CT_KILL_NOTIFICATION and of
  DTS_MEASUREMENT_NOTIF_WIDE; False when short. }
function DecodeCtKillTemperature(Payload: PByte; Length: Integer; out Temperature: LongInt): Boolean;
function DecodeMeasuredTemperature(Payload: PByte; Length: Integer; out Temperature: LongInt): Boolean;
{ rate_n_flags (Version 2 or 3) in units of 100 kbit/s; 0 if unknown. }
function RateHundredKbps(Rate: LongWord; Version: Integer): LongWord;
{ A received MPDU whose header the firmware padded (MFLG2_PAD): copies it
  to Output without the 2 bytes after the header and returns its length,
  2 shorter than the descriptor's, which counts them (iwl_mvm_create_skb:
  len -= 2); -1 if too short. }
function RemoveHeaderPadding(Frame: PByte; FrameLength: Integer; Output: PByte): Integer;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands;

function RemoveHeaderPadding(Frame: PByte; FrameLength: Integer; Output: PByte): Integer;
var
  HeaderLength: Integer;
begin
  Result := -1;
  if FrameLength < 24 then
    Exit;
  HeaderLength := 24;
  { A QoS data frame's header has the QoS control field; four addresses
    add the fourth. }
  if ((Frame[0] and $0C) = $08) and ((Frame[0] and $80) <> 0) then
    HeaderLength := 26;
  if (Frame[1] and $03) = $03 then
    Inc(HeaderLength, 6);
  if FrameLength < HeaderLength + 2 then
    Exit;
  Result := FrameLength - 2;
  Move(Frame^, Output^, HeaderLength);
  Move(Frame[HeaderLength + 2], Output[HeaderLength], Result - HeaderLength);
end;

function DecodeCompressedBa(Payload: PByte; Length: Integer; out Ba: TCompressedBa): Boolean;
begin
  FillChar(Ba, SizeOf(Ba), 0);
  Result := False;
  if Length < CompressedBaHeaderBytes then
    Exit;
  Ba.StationId := Payload[4];
  Ba.Transmitted := GetWord(Payload, 14);
  Ba.Acknowledged := GetWord(Payload, 16);
  Ba.TxRate := GetLong(Payload, 24);
  Ba.TfdCount := GetWord(Payload, 28);
  Result := CompressedBaHeaderBytes + Ba.TfdCount * CompressedBaTfdBytes <= Length;
end;

procedure CompressedBaTfd(Payload: PByte; Index: Integer; out Queue, TfdIndex: Word; out Tid: Byte);
var
  Entry: PByte;
begin
  Entry := Payload + CompressedBaHeaderBytes + Index * CompressedBaTfdBytes;
  Queue := GetWord(Entry, 0);
  TfdIndex := GetWord(Entry, 2);
  Tid := Entry[5];
end;

function DecodeSessionProtection(Payload: PByte; Length: Integer; out Notification: TSessionProtectionNotification):
  Boolean;
begin
  FillChar(Notification, SizeOf(Notification), 0);
  Result := Length >= SessionProtectionNotificationBytes;
  if not Result then
    Exit;
  Notification.MacLinkId := GetLong(Payload, 0);
  Notification.Status := GetLong(Payload, 4);
  Notification.Start := GetLong(Payload, 8);
  Notification.ConfigurationId := GetLong(Payload, 12);
end;

function SessionProtectionLosesConnection(Associated: Boolean; DtimPeriod: LongWord): Boolean;
begin
  Result := Associated and (DtimPeriod = 0);
end;

function DecodeTlcUpdate(Payload: PByte; Length: Integer; out Update: TTlcUpdate): Boolean;
begin
  FillChar(Update, SizeOf(Update), 0);
  Result := Length >= TlcUpdateBytes;
  if not Result then
    Exit;
  Update.StationId := Payload[0];
  Update.Flags := GetLong(Payload, 4);
  Update.Rate := GetLong(Payload, 8);
  Update.AmsduSize := GetLong(Payload, 12);
  Update.AmsduEnabled := GetLong(Payload, 16);
end;

function TlcAmsduSize(const Update: TTlcUpdate): LongWord;
begin
  Result := Update.AmsduSize and $FFFF;
  if Result < 2000 then
    Result := 0;
end;

function DecodeMissedBeacons(Payload: PByte; Length: Integer; out Missed: TMissedBeacons): Boolean;
begin
  FillChar(Missed, SizeOf(Missed), 0);
  Result := Length >= MissedBeaconsV4Bytes;
  if not Result then
    Exit;
  Missed.LinkId := GetLong(Payload, 0);
  Missed.SinceLastReceived := GetLong(Payload, 4);
  Missed.Consecutive := GetLong(Payload, 8);
end;

function MissedBeaconsAction(const Missed: TMissedBeacons): TMissedBeaconAction;
begin
  Result := MissedBeaconNothing;
  if Missed.Consecutive >= MissedBeaconsThresholdLong then
  begin
    if Missed.SinceLastReceived >= MissedBeaconsSinceReceiveThreshold then
      Result := MissedBeaconConnectionLoss;
  end
  else if Missed.SinceLastReceived > MissedBeaconsThreshold then
    Result := MissedBeaconLoss;
end;

function DecodeCtKillTemperature(Payload: PByte; Length: Integer; out Temperature: LongInt): Boolean;
begin
  Temperature := 0;
  Result := Length >= 2;
  if Result then
    Temperature := SmallInt(GetWord(Payload, 0));
end;

function DecodeMeasuredTemperature(Payload: PByte; Length: Integer; out Temperature: LongInt): Boolean;
begin
  Temperature := 0;
  Result := Length >= 4;
  if Result then
    Temperature := LongInt(GetLong(Payload, 0));
end;

const
  CckRates: array[0..3] of Word = (10, 20, 55, 110);
  OfdmRates: array[0..7] of Word = (60, 90, 120, 180, 240, 360, 480, 540);
  { One stream, long guard interval, 100 kbit/s; per width 20, 40, 80,
    160 MHz. HT uses the first eight of the VHT rows. }
  VhtRates: array[0..3, 0..9] of Word = (
    (65, 130, 195, 260, 390, 520, 585, 650, 780, 867),
    (135, 270, 405, 540, 810, 1080, 1215, 1350, 1620, 1800),
    (293, 585, 878, 1170, 1755, 2340, 2633, 2925, 3510, 3900),
    (585, 1170, 1755, 2340, 3510, 4680, 5265, 5850, 7020, 7800));
  { HE, one stream, 0.8 us guard interval. }
  HeRates: array[0..3, 0..11] of Word = (
    (86, 172, 258, 344, 516, 688, 774, 860, 1032, 1147, 1290, 1434),
    (172, 344, 516, 688, 1032, 1376, 1549, 1721, 2065, 2294, 2581, 2868),
    (360, 721, 1081, 1441, 2162, 2882, 3243, 3603, 4324, 4804, 5404, 6005),
    (721, 1441, 2162, 2882, 4324, 5765, 6485, 7206, 8647, 9608, 10809, 12010));

function RateHundredKbps(Rate: LongWord; Version: Integer): LongWord;
var
  Modulation, Width, Mcs, Streams, GuardInterval: LongWord;
begin
  Result := 0;
  Modulation := (Rate shr 8) and 7;
  Width := (Rate shr 11) and 7;
  if Version >= 3 then
  begin
    Mcs := Rate and $0F;
    Streams := ((Rate shr 5) and 1) + 1;
  end
  else
  begin
    Mcs := Rate and $0F;
    Streams := ((Rate shr 4) and 1) + 1;
  end;
  GuardInterval := (Rate shr 20) and 7;
  case Modulation of
    0:
      if (Rate and 7) <= 3 then
        Result := CckRates[Rate and 7];
    1:
      Result := OfdmRates[Rate and 7];
    2, 3:
      begin
        if Width > 3 then
          Exit;
        if Modulation = 2 then
          Mcs := Mcs and 7;
        if Mcs > 9 then
          Exit;
        Result := VhtRates[Width, Mcs] * Streams;
        { Short guard interval: 3.6 us symbols instead of 4. }
        if (GuardInterval and 1) <> 0 then
          Result := (Result * 10 + 4) div 9;
      end;
    4:
      begin
        if (Width > 3) or (Mcs > 11) then
          Exit;
        Result := HeRates[Width, Mcs] * Streams;
        { 12.8 us symbols plus 0.8, 1.6 or 3.2 us (HE SU: 0 and 1 are
          0.8 us, 2 is 1.6 us, 3 is 3.2 us). }
        case GuardInterval of
          2: Result := (Result * 136 + 72) div 144;
          3: Result := (Result * 136 + 80) div 160;
        end;
      end;
  end;
end;

end.
