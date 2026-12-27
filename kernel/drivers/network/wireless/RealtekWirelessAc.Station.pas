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
  The RTL8821C as a station (rtw88's mac80211.c, main.c and sec.c): port
  0's address, BSSID, network type, AID and beacon control
  (rtw_vif_port_config), the access point as rtw88's station (rtw_sta_add:
  the RA info and the media status report; the RSSI average and level the
  watchdog reports), the EDCA parameters (__rtw_conf_tx), the receive
  filter for scans, and the security CAM (rtw_sec_write_cam,
  rtw_sec_clear_cam, rtw_sec_get_free_cam).
}
unit RealtekWirelessAc.Station;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device,
  RealtekWirelessAc.RateSelection;

const
  { IEEE80211_AC_*. }
  AccessCategoryVoice = 0;
  AccessCategoryVideo = 1;
  AccessCategoryBestEffort = 2;
  AccessCategoryBackground = 3;

type
  TEdcaParameters = record
    Aifsn: Byte;
    CwMin, CwMax: Word;
    { In units of 32 us. }
    Txop: Word;
  end;
  TEdcaSet = array[0..3] of TEdcaParameters;

{ rtw_ops_add_interface for a station, and rtw_ops_remove_interface. }
procedure AddStationInterface(Device: PAcDevice);
procedure RemoveStationInterface(Device: PAcDevice);
{ BSS_CHANGED_BSSID. }
procedure SetBssid(Device: PAcDevice; constref Bssid: array of Byte);
{ rtw_vif_port_config with every PORT_SET_* (rtw_restore_port_cfg_iter
  after IPS): the address, BSSID, net type, AID and beacon control. }
procedure RestorePortConfiguration(Device: PAcDevice);
{ rtw_sta_add: the rates from rtw_update_sta_info(reset) to the firmware
  and the media status report. }
procedure AddStation(Device: PAcDevice; constref Peer: TPeerCapabilities; SupportedRates: LongWord;
  Bandwidth: Byte);
{ rtw_sta_remove. }
procedure RemoveStation(Device: PAcDevice);
{ BSS_CHANGED_ASSOC: the network type and AID, and the firmware's
  default port. }
procedure SetAssociated(Device: PAcDevice; Associated: Boolean; AssociationId: Word);
{ __rtw_conf_tx for each access category. }
procedure ConfigureEdca(Device: PAcDevice; constref Parameters: TEdcaSet; ShortSlot: Boolean);
{ ieee80211_set_wmm_default's parameters (with QoS). }
procedure DefaultEdca(Use11b: Boolean; out Parameters: TEdcaSet);
{ ieee80211_sta_wmm_params: the WMM parameter element's (vendor
  00:50:F2 type 2 subtype 1) records; False if there is none. }
function ParseWmmParameters(Elements: PByte; Length: Integer; var Parameters: TEdcaSet): Boolean;
{ configure_filter's FIF_BCN_PRBRESP_PROMISC: every BSS's beacons while
  scanning. }
procedure SetScanFilter(Device: PAcDevice; Scanning: Boolean);
{ A frame from the access point: its RSSI into si->avg_rssi. }
procedure AddStationRssi(Device: PAcDevice; Rssi: Byte);
{ The watchdog's rtw_phy_stat_rssi: the RSSI level and the RSSI info. }
procedure TrackStation(Device: PAcDevice);
{ The watchdog's rtw_phy_ra_track: rtw_phy_ra_info_update every fourth run,
  rtw_phy_rrsr_update every run. }
procedure TrackStationRates(Device: PAcDevice);
{ rtw_ops_set_key for CCMP: False if the cipher is not CCMP or no CAM
  entry is free. Pairwise keys take a free entry from 4, group keys the
  key index. }
function WriteKey(Device: PAcDevice; Pairwise: Boolean; KeyIndex: Byte; constref Address: array of Byte;
  Key: PByte): Boolean;
procedure ClearKeys(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Commands;

const
  { rtw_vif_port[0]. }
  PortMacAddress = $0610;
  PortBssid = $0618;
  PortNetType = $0100;
  PortNetTypeMask = $30000;
  PortAid = $06A8;
  PortAidMask = $7FF;
  PortBeaconControl = $0550;
  SecurityCommand = $670;
  SecurityWrite = $674;
  SecurityWriteEnable = $10000;
  SecurityPolling = $80000000;
  SecurityCamEntries = 32;
  SecurityDefaultKeys = 4;
  { The station's macid: the interface's (rtw_sta_add for a station). }
  StationMacId = 0;
  EdcaRegisters: array[0..3] of LongWord = (RegEdcaVoParam, RegEdcaViParam, RegEdcaBeParam, RegEdcaBkParam);

procedure WriteAddress(Device: PAcDevice; Start: LongWord; constref Address: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Write8(Device, Start + LongWord(Index), Address[Index]);
end;

procedure AddStationInterface(Device: PAcDevice);
begin
  Device^.MacId := StationMacId;
  Device^.Port := 0;
  Device^.NetType := RtwNetNoLink;
  WriteAddress(Device, PortMacAddress, Device^.Address);
  WriteMask32(Device, PortNetType, PortNetTypeMask, Device^.NetType);
  WriteMask8(Device, PortBeaconControl, $FF, BitEnBcnFunction);
end;

procedure RemoveStationInterface(Device: PAcDevice);
const
  NoAddress: array[0..5] of Byte = (0, 0, 0, 0, 0, 0);
begin
  Device^.NetType := RtwNetNoLink;
  WriteAddress(Device, PortMacAddress, NoAddress);
  WriteMask32(Device, PortNetType, PortNetTypeMask, RtwNetNoLink);
  WriteMask8(Device, PortBeaconControl, $FF, 0);
end;

procedure SetBssid(Device: PAcDevice; constref Bssid: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Device^.Bssid[Index] := Bssid[Index];
  WriteAddress(Device, PortBssid, Device^.Bssid);
end;

procedure RestorePortConfiguration(Device: PAcDevice);
begin
  WriteAddress(Device, PortMacAddress, Device^.Address);
  WriteAddress(Device, PortBssid, Device^.Bssid);
  WriteMask32(Device, PortNetType, PortNetTypeMask, Device^.NetType);
  WriteMask32(Device, PortAid, PortAidMask, Device^.AssociationId);
  WriteMask8(Device, PortBeaconControl, $FF, BitEnBcnFunction);
end;

{ rtw_update_sta_info and rtw_fw_send_ra_info. }
procedure UpdateStation(Device: PAcDevice; Reset: Boolean);
var
  Rates: TRateAdaptation;
begin
  SelectRates(Device^.StationPeer, Device^.Band, Device^.StationSupportedRates, Device^.StationBandwidth,
    Device^.HardwareCapabilityStreams, Device^.StationRssiLevel, Rates);
  Device^.StationRateId := Rates.RateId;
  Device^.StationRateMask := Rates.Mask;
  if Device^.Band = 0 then
    Device^.RrsrInitial := RrsrInit2g
  else
    Device^.RrsrInitial := RrsrInit5g;
  Device^.StationShortGi := Rates.ShortGi;
  Device^.StationStbc := Rates.Stbc;
  Device^.StationLdpc := Rates.Ldpc;
  Device^.StationDataRate := Rates.DataRate;
  Device^.StationAmpduFactor := Rates.AmpduFactor;
  Device^.StationAmpduDensity := Rates.AmpduDensity;
  SendRateAdaptiveInfo(Device, Device^.MacId, Rates.RateId, Device^.StationInitialLevel, Rates.Bandwidth,
    Rates.ShortGi, Rates.Ldpc <> 0, Rates.Vht, Reset, LongWord(Rates.Mask));
  Device^.StationInitialLevel := 0;
end;

procedure AddStation(Device: PAcDevice; constref Peer: TPeerCapabilities; SupportedRates: LongWord;
  Bandwidth: Byte);
var
  Index: Integer;
begin
  Device^.StationPeer := Peer;
  Device^.StationHt := Peer.HasHt;
  Device^.StationVht := Peer.HasVht;
  Device^.StationSupportedRates := SupportedRates;
  Device^.StationBandwidth := Bandwidth;
  Device^.StationInitialLevel := 1;
  Device^.StationRssiAverage := 0;
  Device^.StationRssiLevel := 0;
  UpdateStation(Device, True);
  SendMediaStatus(Device, Device^.MacId, True);
  { sta_info_alloc: last_seq_ctrl starts at USHRT_MAX. }
  for Index := Low(Device^.StationLastSequenceControl) to High(Device^.StationLastSequenceControl) do
    Device^.StationLastSequenceControl[Index] := $FFFF;
  Device^.StationAdded := True;
  Device^.RateReported := False;
end;

procedure RemoveStation(Device: PAcDevice);
begin
  if not Device^.StationAdded then
    Exit;
  Device^.StationAdded := False;
  Device^.RateReported := False;
  if Device^.FirmwareReady then
    SendMediaStatus(Device, Device^.MacId, False);
end;

procedure SetAssociated(Device: PAcDevice; Associated: Boolean; AssociationId: Word);
begin
  if Associated then
  begin
    Device^.AssociationId := AssociationId;
    Device^.NetType := RtwNetMgdLinked;
  end
  else
  begin
    Device^.AssociationId := 0;
    Device^.NetType := RtwNetNoLink;
  end;
  { rtw_fw_default_port, for a linked station only. }
  if Device^.NetType = RtwNetMgdLinked then
    SendDefaultPort(Device, Device^.Port, Device^.MacId);
  WriteMask32(Device, PortNetType, PortNetTypeMask, Device^.NetType);
  WriteMask32(Device, PortAid, PortAidMask, Device^.AssociationId);
end;

function Log2(Value: LongWord): Byte;
begin
  Result := 0;
  while Value > 1 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

procedure ConfigureEdca(Device: PAcDevice; constref Parameters: TEdcaSet; ShortSlot: Boolean);
var
  Category: Integer;
  Slot, Sifs: Byte;
  Register: LongWord;
begin
  if ShortSlot then
    Slot := 9
  else
    Slot := 20;
  if Device^.Band = 1 then
    Sifs := 16
  else
    Sifs := 10;
  for Category := 0 to 3 do
  begin
    Register := EdcaRegisters[Category];
    WriteMask32(Device, Register, BitMaskTxopLmt, Parameters[Category].Txop);
    WriteMask32(Device, Register, BitMaskCwmax, Log2(LongWord(Parameters[Category].CwMax) + 1));
    WriteMask32(Device, Register, BitMaskCwmin, Log2(LongWord(Parameters[Category].CwMin) + 1));
    WriteMask32(Device, Register, BitMaskAifs, Byte(Parameters[Category].Aifsn * Slot + Sifs));
  end;
end;

procedure DefaultEdca(Use11b: Boolean; out Parameters: TEdcaSet);
var
  CwMin: Word;
begin
  if Use11b then
    CwMin := 31
  else
    CwMin := 15;
  Parameters[AccessCategoryBackground].CwMax := 1023;
  Parameters[AccessCategoryBackground].CwMin := CwMin;
  Parameters[AccessCategoryBackground].Txop := 0;
  Parameters[AccessCategoryBackground].Aifsn := 7;
  Parameters[AccessCategoryBestEffort].CwMax := 1023;
  Parameters[AccessCategoryBestEffort].CwMin := CwMin;
  Parameters[AccessCategoryBestEffort].Txop := 0;
  Parameters[AccessCategoryBestEffort].Aifsn := 3;
  Parameters[AccessCategoryVideo].CwMax := CwMin;
  Parameters[AccessCategoryVideo].CwMin := (CwMin + 1) div 2 - 1;
  if Use11b then
    Parameters[AccessCategoryVideo].Txop := 6016 div 32
  else
    Parameters[AccessCategoryVideo].Txop := 3008 div 32;
  Parameters[AccessCategoryVideo].Aifsn := 2;
  Parameters[AccessCategoryVoice].CwMax := (CwMin + 1) div 2 - 1;
  Parameters[AccessCategoryVoice].CwMin := (CwMin + 1) div 4 - 1;
  if Use11b then
    Parameters[AccessCategoryVoice].Txop := 3264 div 32
  else
    Parameters[AccessCategoryVoice].Txop := 1504 div 32;
  Parameters[AccessCategoryVoice].Aifsn := 2;
end;

function ParseWmmParameters(Elements: PByte; Length: Integer; var Parameters: TEdcaSet): Boolean;
const
  { The ACI field's access categories: BE, BK, VI, VO. }
  CategoryOfAci: array[0..3] of Byte = (AccessCategoryBestEffort, AccessCategoryBackground, AccessCategoryVideo,
    AccessCategoryVoice);
var
  Position, Size, Record_, Category: Integer;
  Body: PByte;
begin
  Result := False;
  Position := 0;
  while (Elements <> nil) and (Position + 2 <= Length) do
  begin
    Size := Elements[Position + 1];
    if Position + 2 + Size > Length then
      Exit;
    Body := @Elements[Position + 2];
    if (Elements[Position] = 221) and (Size >= 24) and (Body[0] = $00) and (Body[1] = $50) and (Body[2] = $F2) and
      (Body[3] = 2) and (Body[4] = 1) and (Body[5] = 1) then
    begin
      for Record_ := 0 to 3 do
      begin
        Category := CategoryOfAci[(Body[8 + Record_ * 4] shr 5) and 3];
        Parameters[Category].Aifsn := Body[8 + Record_ * 4] and $0F;
        Parameters[Category].CwMax := (1 shl (Body[9 + Record_ * 4] shr 4)) - 1;
        Parameters[Category].CwMin := (1 shl (Body[9 + Record_ * 4] and $0F)) - 1;
        Parameters[Category].Txop := Body[10 + Record_ * 4] or (Word(Body[11 + Record_ * 4]) shl 8);
      end;
      Exit(True);
    end;
    Inc(Position, 2 + Size);
  end;
end;

procedure SetScanFilter(Device: PAcDevice; Scanning: Boolean);
begin
  if Scanning then
    Device^.ReceiveConfiguration := Device^.ReceiveConfiguration and not LongWord(BitCbssidBcn or BitCbssidData)
  else
    Device^.ReceiveConfiguration := Device^.ReceiveConfiguration or BitCbssidBcn;
  Write32(Device, RegRcr, Device^.ReceiveConfiguration);
end;

procedure AddStationRssi(Device: PAcDevice; Rssi: Byte);
var
  Average: LongWord;
begin
  { DECLARE_EWMA(rssi, 10, 16). }
  Average := Device^.StationRssiAverage;
  if Average <> 0 then
    Device^.StationRssiAverage := (((Average shl 4) - Average) + (LongWord(Rssi) shl 10)) shr 4
  else
    Device^.StationRssiAverage := LongWord(Rssi) shl 10;
end;

procedure TrackStation(Device: PAcDevice);
var
  Rssi: Byte;
begin
  Device^.PreviousMinimumRssi := Device^.MinimumRssi;
  if not Device^.StationAdded then
  begin
    Device^.MinimumRssi := $FF;
    Exit;
  end;
  Rssi := Device^.StationRssiAverage shr 10;
  Device^.StationRssiLevel := RssiLevel(Device^.StationRssiLevel, Rssi);
  SendRssiInfo(Device, Device^.MacId, Rssi, Device^.StationStbc <> 0);
  Device^.MinimumRssi := Rssi;
  Device^.Rssi := Rssi;
end;

{ rtw_phy_get_rrsr_mask: the rates up to the one the firmware reported
  (CCK always). }
function RrsrMask(Rate: Byte): LongWord;
var
  Order: Integer;
begin
  Order := Rate;
  if Rate >= DescRatevht4ssMcs0 then
    Dec(Order, DescRatevht4ssMcs0)
  else if Rate >= DescRatevht3ssMcs0 then
    Dec(Order, DescRatevht3ssMcs0)
  else if Rate >= DescRatevht2ssMcs0 then
    Dec(Order, DescRatevht2ssMcs0)
  else if Rate >= DescRatevht1ssMcs0 then
    Dec(Order, DescRatevht1ssMcs0)
  else if Rate >= DescRatemcs24 then
    Dec(Order, DescRatemcs24)
  else if Rate >= DescRatemcs16 then
    Dec(Order, DescRatemcs16)
  else if Rate >= DescRatemcs8 then
    Dec(Order, DescRatemcs8)
  else if Rate >= DescRatemcs0 then
    Dec(Order, DescRatemcs0)
  else if Rate >= DescRate6m then
    Dec(Order, DescRate6m)
  else
    Dec(Order, DescRate1m);
  if (Rate >= DescRatemcs0) or (Order = 0) then
    Inc(Order);
  Result := (LongWord(1) shl (Order + RrsrRateOrderCckLen)) - 1;
end;

procedure TrackStationRates(Device: PAcDevice);
var
  MaskMinimum: LongWord;
  Rate: Byte;
begin
  { rtw_phy_ra_info_update. }
  if Device^.StationAdded and ((Device^.WatchdogCount and 3) = 0) then
    UpdateStation(Device, False);
  { rtw_phy_rrsr_update, every round. }
  MaskMinimum := RrsrRateOrderMax;
  if Device^.StationAdded then
  begin
    Rate := 0;
    if Device^.RateReported then
      Rate := Device^.ReportedRate;
    if RrsrMask(Rate) < MaskMinimum then
      MaskMinimum := RrsrMask(Rate);
  end;
  Write32(Device, RegRrsr, Device^.RrsrInitial and MaskMinimum);
end;

procedure WriteCam(Device: PAcDevice; Entry, KeyIndex: Byte; Group: Boolean; constref Address: array of Byte;
  Key: PByte);
var
  Index, Offset: Integer;
  Content, Base: LongWord;
begin
  Device^.SecurityCamUsed := Device^.SecurityCamUsed or (LongWord(1) shl Entry);
  Base := LongWord(Entry) shl 3;
  for Index := 7 downto 0 do
  begin
    case Index of
      0:
        begin
          Content := (KeyIndex and 3) or ((RtwCamAes and 7) shl 2) or (LongWord(1) shl 15) or
            (LongWord(Address[0]) shl 16) or (LongWord(Address[1]) shl 24);
          if Group then
            Content := Content or (1 shl 6);
        end;
      1:
        Content := Address[2] or (LongWord(Address[3]) shl 8) or (LongWord(Address[4]) shl 16) or
          (LongWord(Address[5]) shl 24);
      6, 7:
        Content := 0;
    else
      Offset := (Index - 2) shl 2;
      Content := Key[Offset] or (LongWord(Key[Offset + 1]) shl 8) or (LongWord(Key[Offset + 2]) shl 16) or
        (LongWord(Key[Offset + 3]) shl 24);
    end;
    Write32(Device, SecurityWrite, Content);
    Write32(Device, SecurityCommand, SecurityWriteEnable or SecurityPolling or (Base + LongWord(Index)));
  end;
end;

function WriteKey(Device: PAcDevice; Pairwise: Boolean; KeyIndex: Byte; constref Address: array of Byte;
  Key: PByte): Boolean;
const
  Broadcast: array[0..5] of Byte = ($FF, $FF, $FF, $FF, $FF, $FF);
var
  Entry: Integer;
begin
  if Pairwise then
  begin
    Entry := SecurityDefaultKeys;
    while (Entry < SecurityCamEntries) and ((Device^.SecurityCamUsed and (LongWord(1) shl Entry)) <> 0) do
      Inc(Entry);
  end
  else
    Entry := KeyIndex;
  if Entry >= SecurityCamEntries then
    Exit(False);
  if Pairwise then
    WriteCam(Device, Entry, KeyIndex, False, Address, Key)
  else
    WriteCam(Device, Entry, KeyIndex, True, Broadcast, Key);
  Result := True;
end;

procedure ClearKeys(Device: PAcDevice);
var
  Entry: Integer;
begin
  for Entry := 0 to SecurityCamEntries - 1 do
    if (Device^.SecurityCamUsed and (LongWord(1) shl Entry)) <> 0 then
    begin
      Write32(Device, SecurityWrite, 0);
      Write32(Device, SecurityCommand, SecurityWriteEnable or SecurityPolling or (LongWord(Entry) shl 3));
    end;
  Device^.SecurityCamUsed := 0;
end;

end.
