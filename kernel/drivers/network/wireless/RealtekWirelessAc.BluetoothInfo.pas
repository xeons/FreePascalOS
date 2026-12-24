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
  The Bluetooth side of the RTL8821C's coexistence as the firmware's BT
  info C2H reports it (rtw88's coex.c: rtw_coex_bt_info_notify's
  decoding and rtw_coex_update_bt_link_info's profiles and status, with
  the 8821C's settings: bt_rssi_type COEX_BTRSSI_RATIO, no BLE HID
  profile support, bt_rssi_step all 101). Pure: what the report asks of
  the device (the delayed works, the channel info, the H2Cs, a run of
  the coexistence mechanism) comes back as flags for
  RealtekWirelessAc.CoexistenceBluetooth to do. The host test feeds it
  canned reports.
}
unit RealtekWirelessAc.BluetoothInfo;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Registers;

const
  { rtw_coex_bt_info_notify's outcomes. }
  BluetoothInfoIgnored = 0;
  { COEX_BTINFO_SRC_BT_IQK: only the IQK state. }
  BluetoothInfoCalibration = 1;
  { COEX_BTINFO_SRC_BT_SCBD: rtw_coex_monitor_bt_enable, and a run if
    the BT on/off state changed. }
  BluetoothInfoScoreBoard = 2;
  { COEX_BTINFO_SRC_H2C60: the firmware's TDMA parameters stored. }
  BluetoothInfoTdmaEcho = 3;
  { COEX_BTINFO_SRC_WL_FW: rtw_coex_update_bt_link_info only. }
  BluetoothInfoFirmware = 4;
  { A report of the same bytes as the last one (or of the wrong
    length): nothing more. }
  BluetoothInfoUnchanged = 5;
  { A new report: rtw_coex_update_bt_link_info, then
    rtw_coex_run_coex(COEX_RSN_BTINFO). }
  BluetoothInfoUpdated = 6;

  { What the device must do besides (TBluetoothInfoResult.Actions). }
  { bt_reenable_work in 15 s. }
  BluetoothQueueReenable = $01;
  { bt_remain_work cancelled (and queued in 4 s if the inquiry or page
    ended). }
  BluetoothCancelRemain = $02;
  BluetoothQueueRemain = $04;
  { bt_relink_work in RelinkSeconds. }
  BluetoothQueueRelink = $08;
  { bt_multi_link_remain_work in 3 s. }
  BluetoothQueueMultiLinkRemain = $10;
  { rtw_coex_update_wl_ch_info again (BT was reset). }
  BluetoothResendChannelInfo = $20;
  { rtw_coex_ignore_wlan_act(false). }
  BluetoothStopIgnoringWlan = $40;

  { rtw8821c's bt_rssi_step and coex's rssi_tolerance. }
  BluetoothRssiStep = 101;
  CoexRssiTolerance = 2;

type
  { rtw_coex_stat's bt_* fields and counters. }
  TAcBluetoothInfo = record
    Counters: array[0..CoexCntBtMax - 1] of LongWord;
    SourceCounts: array[0..CoexBtinfoSrcMax - 1] of LongWord;
    Reports: array[0..CoexBtinfoSrcMax - 1, 0..CoexBtinfoLength - 1] of Byte;
    Lb2, Lb3, Hb0, Hb1, Hb2, Hb3: Byte;
    IqkState: Byte;
    DisabledPrevious: Boolean;
    Reenable: Boolean;
    { bt_ctr_ok: the counters rtw_coex_monitor_bt_ctr read are valid. }
    CounterOk: Boolean;
    MailboxReply: Boolean;
    WhckTest, InquiryPage, InquiryRemain, AclBusy: Boolean;
    BleHidExist, BleExist, Fix2M, Inquiry, Page: Boolean;
    Rssi: Byte;
    SetupLink, BleVoice, BleScanEnabled: Boolean;
    MultiLink, MultiLinkPrevious, MultiLinkRemain: Boolean;
    OppExist, A2dpActive, Slave: Boolean;
    HidSlot, HidPairCount: Byte;
    Hid418Exist, GameHidExist: Boolean;
    A2dpBitpool: Byte;
    A2dpSink: Boolean;
    BleScanType: Byte;
    InitScan: Boolean;
    ProfileCount: Byte;
    LinkExist, PanExist, A2dpExist, HidExist, HfpExist: Boolean;
    { coex_dm->bt_rssi_state, fw_tdma_para. }
    RssiState: array[0..CoexRssiStep - 1] of Byte;
    FirmwareTdma: array[0..CoexWlTdmaParaLength - 1] of Byte;
  end;

  TBluetoothInfoResult = record
    Outcome: Byte;
    Actions: Byte;
    RelinkSeconds: Byte;
  end;

{ rtw_coex_next_rssi_state. }
function NextCoexRssiState(Previous, Rssi, Threshold: Byte): Byte;
{ rtw_coex_bt_info_notify's decoding of Buffer (Length bytes, the C2H
  payload): Disabled is coex_stat->bt_disabled (cleared by a BT_RSP or
  BT_ACT report), the priority counters are the last
  rtw_coex_monitor_bt_ctr's. }
procedure ParseBluetoothInfo(var Info: TAcBluetoothInfo; Buffer: PByte; Length: Integer; var Disabled: Boolean;
  HighPriorityReceive, HighPriorityTransmit: Word; out Result: TBluetoothInfoResult);
{ rtw_coex_update_bt_link_info's RSSI states. }
procedure UpdateBluetoothRssiStates(var Info: TAcBluetoothInfo);
{ Whether rtw_coex_update_bt_link_info asks the BT side for its scan
  type now (BLE scanning, every third update). }
function WantsBluetoothScanType(constref Info: TAcBluetoothInfo): Boolean;
{ The scan type the BT MP info answer gave (GET_COEX_RESP_BT_SCAN_TYPE). }
procedure SetBluetoothScanType(var Info: TAcBluetoothInfo; ScanType: Byte);
{ rtw_coex_update_bt_link_info's profiles: the new COEX_BTSTATUS_*. }
function UpdateBluetoothProfiles(var Info: TAcBluetoothInfo): Byte;
{ rtw_coex_algorithm: COEX_ALGO_*. }
function CoexAlgorithm(constref Info: TAcBluetoothInfo): Byte;

implementation

function NextCoexRssiState(Previous, Rssi, Threshold: Byte): Byte;
begin
  if (Previous = CoexRssiStateLow) or (Previous = CoexRssiStateStayLow) then
  begin
    if Rssi >= Threshold + CoexRssiTolerance then
      Result := CoexRssiStateHigh
    else
      Result := CoexRssiStateStayLow;
  end
  else if Rssi < Threshold then
    Result := CoexRssiStateLow
  else
    Result := CoexRssiStateStayHigh;
end;

procedure ParseBluetoothInfo(var Info: TAcBluetoothInfo; Buffer: PByte; Length: Integer; var Disabled: Boolean;
  HighPriorityReceive, HighPriorityTransmit: Word; out Result: TBluetoothInfoResult);
var
  Source, Index: Integer;
  InquiryPage: Boolean;
begin
  Result.Outcome := BluetoothInfoIgnored;
  Result.Actions := 0;
  Result.RelinkSeconds := 0;
  if Length < 1 then
    Exit;
  Source := Buffer[0] and $F;
  if Source >= CoexBtinfoSrcMax then
    Exit;
  Inc(Info.SourceCounts[Source]);
  if Source = CoexBtinfoSrcBtIqk then
  begin
    if Length >= 2 then
      Info.IqkState := Buffer[1];
    if Info.IqkState = 0 then
      Inc(Info.Counters[CoexCntBtIqk])
    else if Info.IqkState = 2 then
      Inc(Info.Counters[CoexCntBtIqkfail]);
    Result.Outcome := BluetoothInfoCalibration;
    Exit;
  end;
  if Source = CoexBtinfoSrcBtScbd then
  begin
    Result.Outcome := BluetoothInfoScoreBoard;
    Exit;
  end;
  if Source = CoexBtinfoSrcH2c60 then
  begin
    for Index := 1 to CoexWlTdmaParaLength do
      if Index < Length then
        Info.FirmwareTdma[Index - 1] := Buffer[Index];
    Result.Outcome := BluetoothInfoTdmaEcho;
    Exit;
  end;
  if Source = CoexBtinfoSrcWlFw then
  begin
    Result.Outcome := BluetoothInfoFirmware;
    Exit;
  end;
  if (Source = CoexBtinfoSrcBtRsp) or (Source = CoexBtinfoSrcBtAct) then
    if Disabled then
    begin
      Disabled := False;
      Info.Reenable := True;
      Result.Actions := Result.Actions or BluetoothQueueReenable;
    end;
  Result.Outcome := BluetoothInfoUnchanged;
  if Length <> CoexBtinfoLength then
    Exit;
  for Index := 0 to CoexBtinfoLength - 1 do
    Info.Reports[Source, Index] := Buffer[Index];
  if (Info.Reports[Source, 1] = Info.Lb2) and (Info.Reports[Source, 2] = Info.Lb3) and
    (Info.Reports[Source, 3] = Info.Hb0) and (Info.Reports[Source, 4] = Info.Hb1) and
    (Info.Reports[Source, 5] = Info.Hb2) and (Info.Reports[Source, 6] = Info.Hb3) then
    Exit;
  Result.Outcome := BluetoothInfoUpdated;
  Info.Lb2 := Info.Reports[Source, 1];
  Info.Lb3 := Info.Reports[Source, 2];
  Info.Hb0 := Info.Reports[Source, 3];
  Info.Hb1 := Info.Reports[Source, 4];
  Info.Hb2 := Info.Reports[Source, 5];
  Info.Hb3 := Info.Reports[Source, 6];
  { 0xff: BT under WHCK test. }
  Info.WhckTest := Info.Lb2 = $FF;
  InquiryPage := (Info.Lb2 and $04) <> 0;
  if InquiryPage <> Info.InquiryPage then
  begin
    Result.Actions := Result.Actions or BluetoothCancelRemain;
    Info.InquiryPage := InquiryPage;
    if InquiryPage then
      Info.InquiryRemain := True
    else
      Result.Actions := Result.Actions or BluetoothQueueRemain;
  end;
  Info.AclBusy := (Info.Lb2 and $08) <> 0;
  { chip->ble_hid_profile_support is false on the 8821C. }
  if (Info.Hb1 and $01) <> 0 then
  begin
    if (Info.HidSlot = 1) and (LongWord(HighPriorityReceive) + 100 < HighPriorityTransmit) and
      (HighPriorityReceive < 100) then
    begin
      Info.BleHidExist := True;
      Info.BleExist := False;
    end
    else
    begin
      Info.BleHidExist := False;
      Info.BleExist := True;
    end;
  end
  else
  begin
    Info.BleHidExist := False;
    Info.BleExist := False;
  end;
  Info.Counters[CoexCntBtRetry] := Info.Lb3 and $F;
  if Info.Counters[CoexCntBtRetry] >= 1 then
    Inc(Info.Counters[CoexCntBtPopevent]);
  Info.Fix2M := (Info.Lb3 and $10) <> 0;
  Info.Inquiry := (Info.Lb3 and $20) <> 0;
  if Info.Inquiry then
    Inc(Info.Counters[CoexCntBtInq]);
  Info.Page := (Info.Lb3 and $80) <> 0;
  if Info.Page then
    Inc(Info.Counters[CoexCntBtPage]);
  { COEX_BTRSSI_RATIO: a percentage. }
  Info.Rssi := Byte(Info.Hb0 * 2 + 10);
  if (Info.Hb1 and $02) <> 0 then
    Inc(Info.Counters[CoexCntBtReinit]);
  if (Info.Hb1 and $04) <> 0 then
  begin
    Inc(Info.Counters[CoexCntBtSetuplink]);
    Info.SetupLink := True;
    if Info.Reenable then
      Result.RelinkSeconds := 6
    else
      Result.RelinkSeconds := 1;
    Result.Actions := Result.Actions or BluetoothQueueRelink;
  end;
  if (Info.Hb1 and $08) <> 0 then
    Inc(Info.Counters[CoexCntBtIgnwlanact]);
  Info.BleVoice := (Info.Hb1 and $10) <> 0;
  Info.BleScanEnabled := (Info.Hb1 and $20) <> 0;
  if (Info.Hb1 and $40) <> 0 then
    Inc(Info.Counters[CoexCntBtRoleswitch]);
  Info.MultiLink := (Info.Hb1 and $80) <> 0;
  { The multi-link bit gone but its packets remain: PS-TDMA keeps
    protecting the Wi-Fi receive for 3 s. }
  if not Info.MultiLink and Info.MultiLinkPrevious then
  begin
    Info.MultiLinkRemain := True;
    Result.Actions := Result.Actions or BluetoothQueueMultiLinkRemain;
  end;
  Info.MultiLinkPrevious := Info.MultiLink;
  { BT was reset and lost the Wi-Fi channel. }
  if (Info.Hb1 and $02) <> 0 then
    Result.Actions := Result.Actions or BluetoothResendChannelInfo;
  { ignore_wlan_act without set_up_link. }
  if ((Info.Hb1 and $08) <> 0) and ((Info.Hb1 and $04) = 0) then
    Result.Actions := Result.Actions or BluetoothStopIgnoringWlan;
  Info.OppExist := (Info.Hb2 and $01) <> 0;
  if (Info.Hb2 and $02) <> 0 then
    Inc(Info.Counters[CoexCntBtAfhupdate]);
  Info.A2dpActive := (Info.Hb2 and $04) <> 0;
  Info.Slave := (Info.Hb2 and $08) <> 0;
  Info.HidSlot := (Info.Hb2 and $30) shr 4;
  Info.HidPairCount := (Info.Hb2 and $C0) shr 6;
  if (Info.HidPairCount > 0) and (Info.HidSlot >= 2) then
    Info.Hid418Exist := True
  else if (Info.HidPairCount = 0) or (Info.HidSlot = 1) then
    Info.Hid418Exist := False;
  if (Info.Lb2 and $49) = $49 then
    Info.A2dpBitpool := Info.Hb3 and $7F
  else
    Info.A2dpBitpool := 0;
  Info.A2dpSink := (Info.Hb3 and $80) <> 0;
end;

procedure UpdateBluetoothRssiStates(var Info: TAcBluetoothInfo);
var
  Index: Integer;
begin
  for Index := 0 to CoexRssiStep - 1 do
    Info.RssiState[Index] := NextCoexRssiState(Info.RssiState[Index], Info.Rssi, BluetoothRssiStep);
end;

function WantsBluetoothScanType(constref Info: TAcBluetoothInfo): Boolean;
begin
  Result := Info.BleScanEnabled and (Info.Counters[CoexCntBtInfoupdate] mod 3 = 0);
end;

procedure SetBluetoothScanType(var Info: TAcBluetoothInfo; ScanType: Byte);
begin
  Info.BleScanType := ScanType;
  Info.InitScan := (ScanType and 1) = 1;
end;

function UpdateBluetoothProfiles(var Info: TAcBluetoothInfo): Byte;
begin
  Info.ProfileCount := 0;
  if (Info.Lb2 and CoexInfoConnection) = 0 then
  begin
    Info.LinkExist := False;
    Info.PanExist := False;
    Info.A2dpExist := False;
    Info.HidExist := False;
    Info.HfpExist := False;
  end
  else
  begin
    Info.LinkExist := True;
    Info.PanExist := (Info.Lb2 and CoexInfoFtp) <> 0;
    Info.A2dpExist := (Info.Lb2 and CoexInfoA2dp) <> 0;
    Info.HidExist := (Info.Lb2 and CoexInfoHid) <> 0;
    Info.HfpExist := (Info.Lb2 and CoexInfoScoEsco) <> 0;
    Info.ProfileCount := Ord(Info.PanExist) + Ord(Info.A2dpExist) + Ord(Info.HidExist) + Ord(Info.HfpExist);
  end;
  if (Info.Lb2 and CoexInfoInqPage) <> 0 then
    Result := CoexBtstatusInqPage
  else if (Info.Lb2 and CoexInfoConnection) = 0 then
  begin
    Result := CoexBtstatusNconIdle;
    Info.MultiLinkRemain := False;
  end
  else if Info.Lb2 = CoexInfoConnection then
    Result := CoexBtstatusConIdle
  else if ((Info.Lb2 and CoexInfoScoEsco) <> 0) or ((Info.Lb2 and CoexInfoScoBusy) <> 0) then
  begin
    if (Info.Lb2 and CoexInfoAclBusy) <> 0 then
      Result := CoexBtstatusAclScoBusy
    else
      Result := CoexBtstatusScoBusy;
  end
  else if (Info.Lb2 and CoexInfoAclBusy) <> 0 then
    Result := CoexBtstatusAclBusy
  else
    Result := CoexBtstatusMax;
  Inc(Info.Counters[CoexCntBtInfoupdate]);
end;

function CoexAlgorithm(constref Info: TAcBluetoothInfo): Byte;
var
  Map: Byte;
begin
  Map := 0;
  if Info.HfpExist then
    Map := Map or BpmHfp;
  if Info.HidExist then
    Map := Map or BpmHid;
  if Info.A2dpExist then
    Map := Map or BpmA2dp;
  if Info.PanExist then
    Map := Map or BpmPan;
  case Map of
    BpmHfp:
      Result := CoexAlgoHfp;
    BpmHid, BpmHfp or BpmHid:
      Result := CoexAlgoHid;
    BpmHfp or BpmA2dp, BpmHid or BpmA2dp, BpmHfp or BpmHid or BpmA2dp:
      Result := CoexAlgoA2dpHid;
    BpmHfp or BpmPan, BpmHid or BpmPan, BpmHfp or BpmHid or BpmPan:
      Result := CoexAlgoPanHid;
    BpmHfp or BpmA2dp or BpmPan, BpmHid or BpmA2dp or BpmPan, BpmHfp or BpmHid or BpmA2dp or BpmPan:
      Result := CoexAlgoA2dpPanHid;
    BpmPan:
      Result := CoexAlgoPan;
    BpmA2dp or BpmPan:
      Result := CoexAlgoA2dpPan;
    BpmA2dp:
      if Info.MultiLink then
      begin
        if Info.HidPairCount > 0 then
          Result := CoexAlgoA2dpHid
        else
          Result := CoexAlgoA2dpPan;
      end
      else
        Result := CoexAlgoA2dp;
  else
    Result := CoexAlgoNoprofile;
  end;
end;

end.
