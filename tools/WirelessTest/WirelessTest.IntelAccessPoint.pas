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
  The Intel driver's access point and P2P commands against iwlwifi's
  layouts (WirelessTest.IntelLayouts.inc): MAC_CONFIG for the GO, P2P
  client and P2P device types, STA_CONFIG for the broadcast, multicast
  and peer stations, AUX_STA_CMD, the beacon template (TIM, CSA, ECSA
  and broadcast TWT offsets, the rate flags of each version) and
  ROC_CMD v5/v6.
}
unit WirelessTest.IntelAccessPoint;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestIntelAccessPoint;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.AccessPointCommands;

{$i WirelessTest.IntelLayouts.inc}

var
  Buffer: TCommandBuffer;

procedure CheckLong(Offset: Integer; Expected: LongWord; const Name: string);
begin
  Check(GetLong(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ': ' +
    IntToStr(GetLong(@Buffer[0], Offset)) + ')');
end;

procedure CheckWord(Offset: Integer; Expected: Word; const Name: string);
begin
  Check(GetWord(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ')');
end;

procedure TestIntelAccessPoint;
var
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  Other: TCommandBuffer;
  Beacon: array[0..99] of Byte;
  Length, Index: Integer;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check(EncodeMacConfigTyped(@Buffer[0], 0, ActionAdd, MacTypeGroupOwner, Address, AccessPointFilterFlags, False,
    True, False, 0, False) = IwlSize_iwl_mac_config_cmd_v3, 'MAC_CONFIG for the GO is the v3 size');
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_mac_type, 8, 'mac_type FW_MAC_TYPE_GO');
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_filter_flags, $28, 'GO filter: probe requests and beacons');
  CheckWord(IwlAt_iwl_mac_config_cmd_v3_wifi_gen_v2_he_ap_support, 1, 'wifi_gen_v2.he_ap_support');
  Check(Buffer[IwlAt_iwl_mac_config_cmd_v3_local_mld_addr + 5] = $55, 'local_mld_addr');
  FillChar(Buffer, SizeOf(Buffer), 0);
  EncodeMacConfigTyped(@Buffer[0], 0, ActionAdd, MacTypeP2pDevice, Address, MacFilterControlAndManagement, False,
    False, False, 0, True);
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_p2p_dev_is_disc_extended, 1, 'p2p_dev.is_disc_extended');
  { The P2P client's MAC is the station's but for its type. }
  FillChar(Buffer, SizeOf(Buffer), 0);
  FillChar(Other, SizeOf(Other), 0);
  EncodeMacConfigTyped(@Buffer[0], 0, ActionModify, MacTypeBssStation, Address, StationFilterFlags(True), True, False,
    True, 7, False);
  EncodeMacConfig(@Other[0], ActionModify, Address, True, 7, True, False, 0);
  Check(CompareMem(@Buffer[0], @Other[0], IwlSize_iwl_mac_config_cmd_v3), 'the typed MAC_CONFIG matches the station''s');
  FillChar(Buffer, SizeOf(Buffer), 0);
  EncodeMacConfigTyped(@Buffer[0], 0, ActionAdd, MacTypeBssStation, Address, StationFilterFlags(False), False, False,
    False, 0, False);
  EncodeMacConfig(@Other[0], ActionAdd, Address, False, 0, False, True, 0);
  Check(CompareMem(@Buffer[0], @Other[0], IwlSize_iwl_mac_config_cmd_v3), 'and before association');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check(EncodeStaConfigTyped(@Buffer[0], 1, 0, Address, StationTypeBroadcastManagement, 0, False, False) =
    IwlSize_iwl_sta_cfg_cmd_v1, 'STA_CONFIG (broadcast station)');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_sta_id, 1, 'sta_id');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_station_type, StationTypeBroadcastManagement, 'station_type BCAST_MGMT');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_tx_ampdu_max_size, 0, 'no A-MPDU for internal stations');
  FillChar(Buffer, SizeOf(Buffer), 0);
  EncodeStaConfigTyped(@Buffer[0], 5, 0, Address, StationTypePeer, 3, True, True);
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_assoc_id, 3, 'a client''s assoc_id');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_mfp, 1, 'a client''s mfp');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_mimo, 1, 'a client''s mimo');
  Check(Buffer[IwlAt_iwl_sta_cfg_cmd_v1_peer_link_address + 5] = $55, 'peer_link_address');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check(EncodeAuxStation(@Buffer[0], 3, 0) = IwlSize_iwl_aux_sta_cmd, 'AUX_STA_CMD');
  CheckLong(IwlAt_iwl_aux_sta_cmd_sta_id, 3, 'aux sta_id');
  { A beacon: header, timestamp, interval, capability; SSID, TIM, CSA. }
  FillChar(Beacon, SizeOf(Beacon), 0);
  Beacon[0] := $80;
  Index := 36;
  Beacon[Index] := 0;
  Beacon[Index + 1] := 4;
  Inc(Index, 6);
  Beacon[Index] := 5;
  Beacon[Index + 1] := 4;
  Inc(Index, 6);
  Beacon[Index] := 37;
  Beacon[Index + 1] := 3;
  Inc(Index, 5);
  Length := Index;
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check(EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), @Beacon[0], Length, 12, 0, True) =
    IwlSize_iwl_mac_beacon_cmd + Length, 'BEACON_TEMPLATE_CMD: the header and the frame');
  CheckWord(IwlAt_iwl_mac_beacon_cmd_byte_cnt, Length, 'beacon byte_cnt');
  CheckWord(IwlAt_iwl_mac_beacon_cmd_flags, BeaconFlagCck, 'v12 on 2.4 GHz: IWL_MAC_BEACON_CCK, rate index 0');
  CheckLong(IwlAt_iwl_mac_beacon_cmd_tim_idx, 42, 'tim_idx');
  CheckLong(IwlAt_iwl_mac_beacon_cmd_tim_size, 4, 'tim_size');
  CheckLong(IwlAt_iwl_mac_beacon_cmd_csa_offset, 48, 'csa_offset');
  CheckLong(IwlAt_iwl_mac_beacon_cmd_ecsa_offset, 0, 'no ECSA');
  Check(Buffer[IwlAt_iwl_mac_beacon_cmd_frame] = $80, 'the frame follows');
  FillChar(Buffer, SizeOf(Buffer), 0);
  EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), @Beacon[0], Length, 10, 0, True);
  CheckWord(IwlAt_iwl_mac_beacon_cmd_flags, BeaconFlagCckVersion1, 'v10: the old CCK flag');
  FillChar(Buffer, SizeOf(Buffer), 0);
  EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), @Beacon[0], Length, 14, 0, False);
  CheckWord(IwlAt_iwl_mac_beacon_cmd_flags, 0, '5 GHz: 6 Mbit/s OFDM');
  CheckLong(IwlAt_iwl_mac_beacon_cmd_btwt_offset, 0, 'v14: the broadcast TWT offset replaces the TIM size');
  Check(EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), @Beacon[0], 20, 12, 0, False) = 0, 'too short: refused');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check(EncodeRemainOnChannel(@Buffer[0], 6, ActionAdd, RocActivityP2pDiscovery, 3, 6, 0, Address,
    MillisecondsToTu(500), RocMinimumDelayTu) = IwlSize_iwl_roc_req, 'ROC_CMD v6');
  Check(EncodeRemainOnChannel(@Buffer[0], 5, ActionAdd, RocActivityP2pDiscovery, 3, 6, 0, Address,
    MillisecondsToTu(500), RocMinimumDelayTu) = IwlSize_iwl_roc_req_v5, 'ROC_CMD v5');
  CheckLong(IwlAt_iwl_roc_req_activity, RocActivityP2pDiscovery, 'roc activity');
  CheckLong(IwlAt_iwl_roc_req_sta_id, 3, 'roc sta_id (the auxiliary station)');
  CheckLong(IwlAt_iwl_roc_req_channel_info + IwlAt_iwl_fw_channel_info_channel, 6, 'roc channel');
  Check(Buffer[IwlAt_iwl_roc_req_node_addr] = $02, 'roc node_addr');
  CheckLong(IwlAt_iwl_roc_req_duration, 488, 'roc duration (500 ms in TU)');
  CheckLong(IwlAt_iwl_roc_req_max_delay, RocMinimumDelayTu, 'roc max_delay');
end;

end.
