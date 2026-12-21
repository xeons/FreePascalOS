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
  The Intel driver's MLD teardown against the sequence iwlwifi's mvm op
  mode sends when mac80211 ends a connection (mlme.c's
  ieee80211_set_disassoc and ieee80211_destroy_auth_data /
  _assoc_data, sta_info.c's station destruction; mvm/mld-mac80211.c,
  mld-sta.c, mld-key.c, link.c, time-event.c, power.c), one ending at a
  time, written out here independently of the driver's planner; then a
  join after each, from what the firmware was left with. The Framework
  Laptop 16's AX210 stopped in the join after a failed WPA2 join (UMAC
  0x20000110 after SESSION_PROTECTION, the LMAC's last command TX_CMD):
  the leave had removed the queues without flushing them and taken the
  MAC and the link away.
}
unit WirelessTest.IntelLeaveSequence;

{$mode objfpc}{$H+}

interface

procedure TestIntelLeaveSequence;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.LinkSequence;

{$i WirelessTest.IntelLayouts.inc}

const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);

  { The step names. }
  PowerTable = 'MAC_PM_POWER_TABLE';
  BeaconAbort = 'BEACON_FILTER (beacon abort)';
  Flush = 'TXPATH_FLUSH';
  Frame = '(the deauthentication frame)';
  WaitQueues = '(the queues waited empty)';
  StopProtection = 'SESSION_PROTECTION remove';
  RateScaling = 'TLC_MNG_CONFIG (20 MHz)';
  BeaconFilterOff = 'BEACON_FILTER off';
  MacUnassociated = 'MAC_CONFIG modify (not associated)';
  StatisticsOff = 'SYSTEM_STATISTICS (periodic off)';
  Echo = 'ECHO';
  ScanConfig = 'SCAN_CFG';
  LinkUnassociated = 'LINK_CONFIG disassociated';
  BaidRemove = 'RX_BAID_ALLOCATION remove';
  PairwiseKey = 'SEC_KEY remove (pairwise)';
  QueueData = 'SCD_QUEUE_CONFIG remove (data)';
  QueueManagement = 'SCD_QUEUE_CONFIG remove (management)';
  GroupKey = 'SEC_KEY remove (group)';
  StationRemove = 'STA_REMOVE';
  LinkDeactivated = 'LINK_CONFIG deactivate';
  LinkRemoved = 'LINK_CONFIG remove';
  LinkAdded = 'LINK_CONFIG add';
  PhyRemove = 'PHY_CONTEXT remove';

var
  Buffer: TCommandBuffer;

{ A joined station as the driver has it after FinishJoin: MAC, link
  (active, on its PHY), station and both queues, the UMAC scan. }
function Joined: TLeaveState;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.StationAdded := True;
  Result.DataQueue := True;
  Result.ManagementQueue := True;
  Result.MacAdded := True;
  Result.LinkAdded := True;
  Result.LinkActive := True;
  Result.PhyAdded := True;
  Result.ScanConfig := True;
end;

function Associated(Authorized: Boolean): TLeaveState;
begin
  Result := Joined;
  Result.Associated := True;
  Result.Authorized := Authorized;
  { iwl_mvm_bss_info_changed_station_common: beacon filtering from the
    first beacon after the association. }
  Result.BeaconFilter := True;
end;

procedure CheckLeave(const Context: string; const State: TLeaveState; const Expected: array of string;
  out Plan: TLeavePlan);
var
  Index: Integer;
  Name: string;
begin
  PlanStationLeave(State, Plan);
  Check(Plan.Count = Length(Expected), Context + ': ' + IntToStr(Length(Expected)) + ' steps (got ' +
    IntToStr(Plan.Count) + ')');
  for Index := 0 to Plan.Count - 1 do
  begin
    if Index > High(Expected) then
      Break;
    Name := LeaveStepName(Plan.Steps[Index]);
    Check(Name = Expected[Index], Context + ': step ' + IntToStr(Index + 1) + ' is ' + Expected[Index] + ' (got ' +
      Name + ')');
  end;
  { mac80211 keeps the MAC (until the interface goes); the link is added
    again after its removal (iwl_mvm_mld_unassign_vif_chanctx: "to clean
    up FW state"), inactive and without a PHY; the PHY is gone. }
  Check(Plan.MacAdded = State.MacAdded, Context + ': the MAC is kept');
  Check(Plan.LinkAdded = State.LinkAdded, Context + ': the link is there again');
  Check(not Plan.LinkActive and not Plan.PhyAdded, Context + ': the link inactive, the PHY removed');
end;

{ The join after a leave, from what the leave left. }
procedure CheckJoinAfter(const Context: string; const Left: TLeavePlan; const Expected: array of string);
var
  Plan: TJoinPlan;
  Index: Integer;
  Name: string;
begin
  PlanStationJoin(Left.PhyAdded, Left.MacAdded, Left.LinkAdded, Left.LinkActive, Plan);
  Check(Plan.Count = Length(Expected), Context + ': ' + IntToStr(Length(Expected)) + ' commands (got ' +
    IntToStr(Plan.Count) + ')');
  for Index := 0 to Plan.Count - 1 do
  begin
    if Index > High(Expected) then
      Break;
    Name := JoinStepName(Plan.Steps[Index]);
    Check(Name = Expected[Index], Context + ': command ' + IntToStr(Index + 1) + ' is ' + Expected[Index] +
      ' (got ' + Name + ')');
  end;
end;

{ iwl_mvm_assign_vif_chanctx on the link mac80211 left: no MAC_CONFIG add
  nor LINK_CONFIG add (both there), no deactivation (inactive), a new
  PHY. }
procedure CheckRejoin(const Context: string; const Left: TLeavePlan);
begin
  CheckJoinAfter(Context + ', the next join', Left, ['PHY_CONTEXT add', 'LINK_CONFIG attach PHY',
    'LINK_CONFIG activate', 'MAC_CONFIG modify (the BSSID)', 'STA_CONFIG', 'SCD_QUEUE_CONFIG', 'SESSION_PROTECTION']);
end;

procedure TestBeforeAssociation;
var
  State: TLeaveState;
  Plan: TLeavePlan;
begin
  { ieee80211_destroy_auth_data (no answer, refused, a new join over
    it): mgd_complete_tx stops the session protection, the station goes
    (NONE to NOTEXIST: iwl_mvm_mld_rm_sta flushes it, waits its queues
    empty, removes them, then STA_REMOVE), BSS_CHANGED_BSSID (MAC_CONFIG),
    the channel released (LINK_CONFIG ACTIVE 0, the power command, the
    link removed and added again, the PHY removed). }
  State := Joined;
  State.SessionProtected := True;
  CheckLeave('authentication timed out', State, [StopProtection, Flush, WaitQueues, QueueData, QueueManagement,
    StationRemove, MacUnassociated, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Plan);
  CheckRejoin('authentication timed out', Plan);

  { The session protection ended on its own (its notification). }
  State.SessionProtected := False;
  CheckLeave('association refused', State, [Flush, WaitQueues, QueueData, QueueManagement, StationRemove,
    MacUnassociated, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Plan);
  CheckRejoin('association refused', Plan);

  { The join that failed before its station: no station to destroy. }
  State := Joined;
  State.StationAdded := False;
  State.DataQueue := False;
  State.ManagementQueue := False;
  CheckLeave('a join without its station', State, [MacUnassociated, LinkDeactivated, PowerTable, LinkRemoved,
    LinkAdded, PhyRemove], Plan);

  { Nothing but the MAC (the join stopped at the start). }
  FillChar(State, SizeOf(State), 0);
  State.MacAdded := True;
  CheckLeave('a join stopped after its MAC', State, [MacUnassociated], Plan);
  CheckJoinAfter('a join stopped after its MAC, the next join', Plan, ['LINK_CONFIG add', 'PHY_CONTEXT add',
    'LINK_CONFIG attach PHY', 'LINK_CONFIG activate', 'MAC_CONFIG modify (the BSSID)', 'STA_CONFIG',
    'SCD_QUEUE_CONFIG', 'SESSION_PROTECTION']);
end;

procedure TestAfterAssociation;
var
  State: TLeaveState;
  Plan, Second: TLeavePlan;
begin
  { The 4-way handshake failed (a wrong password) or timed out: we send
    the deauthentication. ieee80211_set_disassoc: TXPATH_FLUSH (drop),
    the frame, the queues waited empty (no drop); the station to NONE
    (not authorized: nothing but ASSOC to AUTH, the session protection
    already ended); vif_cfg_changed: MAC_CONFIG not associated, periodic
    statistics off, the multicast filter (none for a station not
    associated) then ECHO, SCAN_CFG; link_info_changed (ERP slot):
    LINK_CONFIG RATES_INFO, MAC_CONFIG, the power command (QoS) with
    beacon abort (beacon filtering stays on: it goes only from
    AUTHORIZED to ASSOC); then the station destroyed; the channel
    released. }
  State := Associated(False);
  State.Deauthenticating := True;
  CheckLeave('the handshake failed', State, [Flush, Frame, WaitQueues, MacUnassociated, StatisticsOff, Echo,
    ScanConfig, LinkUnassociated, MacUnassociated, PowerTable, BeaconAbort, Flush, WaitQueues, QueueData,
    QueueManagement, StationRemove, LinkDeactivated, PowerTable, BeaconAbort, LinkRemoved, LinkAdded, PhyRemove],
    Plan);
  CheckRejoin('the handshake failed', Plan);

  { The join after the failure fails again before the association, then
    the third works: each leave from what the one before left. }
  State := Joined;
  State.MacAdded := Plan.MacAdded;
  State.LinkAdded := Plan.LinkAdded;
  State.SessionProtected := True;
  CheckLeave('join, fail, join, fail', State, [StopProtection, Flush, WaitQueues, QueueData, QueueManagement,
    StationRemove, MacUnassociated, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Second);
  CheckRejoin('join, fail, join, fail', Second);

  { The user disconnects an authorized connection with power save on,
    two block-ack sessions, the pairwise key, the GTK and the IGTK:
    power save off first (MAC_PM and beacon abort), AUTHORIZED to ASSOC
    (TLC at 20 MHz, beacon filtering off); sta_info_flush: the sessions,
    the pairwise key, then iwl_mvm_mld_rm_sta, the group keys before
    STA_REMOVE (iwl_mvm_sec_key_remove_ap). }
  State := Associated(True);
  State.PowerManagement := True;
  State.Deauthenticating := True;
  State.BlockAckSessions := 2;
  State.PairwiseKeys := 1;
  State.GroupKeys := 2;
  CheckLeave('the user disconnects', State, [PowerTable, BeaconAbort, Flush, Frame, WaitQueues, RateScaling,
    BeaconFilterOff, MacUnassociated, StatisticsOff, Echo, ScanConfig, LinkUnassociated, MacUnassociated, PowerTable,
    BaidRemove, BaidRemove, PairwiseKey, Flush, WaitQueues, QueueData, QueueManagement, GroupKey, GroupKey,
    StationRemove, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Plan);
  CheckRejoin('the user disconnects', Plan);

  { The firmware reports the connection lost (missed beacons, or the
    session protection ended with no beacon: iwl_mvm_connection_loss,
    ieee80211_connection_loss). mac80211's __ieee80211_disconnect ends
    it as a disconnect of ours: ieee80211_set_disassoc with tx, a
    deauthentication with reason 4 (DISASSOC_DUE_TO_INACTIVITY). So the
    same order as the user's disconnect: power save off, TXPATH_FLUSH,
    the frame, the wait, AUTHORIZED to ASSOC, the rest. }
  State := Associated(True);
  State.PowerManagement := True;
  State.Deauthenticating := True;
  State.BlockAckSessions := 1;
  State.PairwiseKeys := 1;
  State.GroupKeys := 1;
  CheckLeave('the connection is lost (missed beacons)', State, [PowerTable, BeaconAbort, Flush, Frame, WaitQueues,
    RateScaling, BeaconFilterOff, MacUnassociated, StatisticsOff, Echo, ScanConfig, LinkUnassociated,
    MacUnassociated, PowerTable, BaidRemove, PairwiseKey, Flush, WaitQueues, QueueData, QueueManagement, GroupKey,
    StationRemove, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Plan);
  CheckRejoin('the connection is lost (missed beacons)', Plan);

  { The access point deauthenticates or disassociates us: no frame of
    ours (ieee80211_rx_mgmt_deauth: ieee80211_set_disassoc without tx),
    so no wait; the session protection, still on, goes as the station
    leaves ASSOC (ASSOC to AUTH). }
  State := Associated(True);
  State.SessionProtected := True;
  State.PairwiseKeys := 1;
  State.GroupKeys := 1;
  CheckLeave('the access point sends us away', State, [Flush, Frame, RateScaling, BeaconFilterOff, StopProtection,
    MacUnassociated, StatisticsOff, Echo, ScanConfig, LinkUnassociated, MacUnassociated, PowerTable, PairwiseKey,
    Flush, WaitQueues, QueueData, QueueManagement, GroupKey, StationRemove, LinkDeactivated, PowerTable, LinkRemoved,
    LinkAdded, PhyRemove], Plan);
  CheckRejoin('the access point sends us away', Plan);

  { With our frame the session protection goes at mgd_complete_tx,
    right after the wait. }
  State.Deauthenticating := True;
  CheckLeave('a deauthentication with the session protection on', State, [Flush, Frame, WaitQueues, StopProtection,
    RateScaling, BeaconFilterOff, MacUnassociated, StatisticsOff, Echo, ScanConfig, LinkUnassociated,
    MacUnassociated, PowerTable, PairwiseKey, Flush, WaitQueues, QueueData, QueueManagement, GroupKey,
    StationRemove, LinkDeactivated, PowerTable, LinkRemoved, LinkAdded, PhyRemove], Plan);
end;

procedure CheckLinkField(const Context, Field: string; Offset: Integer; Expected: LongWord);
var
  Actual: LongWord;
begin
  Actual := GetLong(@Buffer[0], Offset);
  Check(Actual = Expected, Context + ': ' + Field + ' is 0x' + IntToHex(Expected, 2) + ' (got 0x' +
    IntToHex(Actual, 2) + ')');
end;

{ iwl_mvm_link_changed for the disassociation: RATES_INFO only (the ERP
  slot; QoS, HE and EHT not, vif->cfg.assoc being false), the link
  still active on its PHY, the AP's beacon interval; then the
  deactivation, the removal and the link added again. }
procedure TestLinks;
var
  Settings: TLinkSettings;
  Link: TLinkParameters;
  Mask: LongWord;
  Index: Integer;
  AddressMatches: Boolean;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := True;
  Settings.BeaconInterval := 100;
  Settings.DtimPeriod := 3;
  LinkDisassociated(Settings, Link);
  Check(EncodeLinkConfig(@Buffer[0], Link) = IwlSize_iwl_link_config_cmd, 'LINK_CONFIG disassociated: the whole ' +
    'structure');
  CheckLinkField('LINK_CONFIG disassociated', 'action', IwlAt_iwl_link_config_cmd_action,
    IwlValue_FW_CTXT_ACTION_MODIFY);
  CheckLinkField('LINK_CONFIG disassociated', 'phy_id', IwlAt_iwl_link_config_cmd_phy_id, OurPhyId);
  CheckLinkField('LINK_CONFIG disassociated', 'mac_id', IwlAt_iwl_link_config_cmd_mac_id, 0);
  CheckLinkField('LINK_CONFIG disassociated', 'modify_mask', IwlAt_iwl_link_config_cmd_modify_mask,
    IwlValue_LINK_CONTEXT_MODIFY_RATES_INFO);
  CheckLinkField('LINK_CONFIG disassociated', 'active', IwlAt_iwl_link_config_cmd_active, 1);
  CheckLinkField('LINK_CONFIG disassociated', 'cck_rates', IwlAt_iwl_link_config_cmd_cck_rates, $0F);
  CheckLinkField('LINK_CONFIG disassociated', 'ofdm_rates', IwlAt_iwl_link_config_cmd_ofdm_rates, $15);
  CheckLinkField('LINK_CONFIG disassociated', 'short_slot (reset)', IwlAt_iwl_link_config_cmd_short_slot, 0);
  CheckLinkField('LINK_CONFIG disassociated', 'cck_short_preamble (reset)',
    IwlAt_iwl_link_config_cmd_cck_short_preamble, 0);
  CheckLinkField('LINK_CONFIG disassociated', 'bi', IwlAt_iwl_link_config_cmd_bi, 100);
  Check(Buffer[IwlAt_iwl_link_config_cmd_bss_color] = 0, 'LINK_CONFIG disassociated: no BSS colour');
  AddressMatches := True;
  for Index := 0 to 5 do
    AddressMatches := AddressMatches and (Buffer[IwlAt_iwl_link_config_cmd_local_link_addr + Index] = Address[Index]);
  Check(AddressMatches, 'LINK_CONFIG disassociated: local_link_addr');
  Mask := IwlValue_LINK_CONTEXT_MODIFY_QOS_PARAMS or IwlValue_LINK_CONTEXT_MODIFY_HE_PARAMS or
    IwlValue_LINK_CONTEXT_MODIFY_EHT_PARAMS or IwlValue_LINK_CONTEXT_MODIFY_ACTIVE;
  Check((GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_modify_mask) and Mask) = 0,
    'LINK_CONFIG disassociated: no QoS, HE, EHT or ACTIVE change');

  { Even with HE in the settings, the disassociated link has no HE part
    (the driver clears it; the builder never adds it). }
  Settings.He := True;
  Settings.BssColor := 9;
  Settings.BssColorEnabled := True;
  LinkDisassociated(Settings, Link);
  EncodeLinkConfig(@Buffer[0], Link);
  Check((GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_modify_mask) and IwlValue_LINK_CONTEXT_MODIFY_HE_PARAMS) = 0,
    'LINK_CONFIG disassociated: no HE_PARAMS for an HE link');
end;

{ The firmware's constants the teardown uses. }
procedure TestValues;
begin
  Check(CommandTransmitPathFlush = IwlValue_TXPATH_FLUSH, 'TXPATH_FLUSH is iwlwifi''s command');
  Check(IwlValue_IWL_TX_FLUSH_QUEUE_RSP = 16, 'TXPATH_FLUSH answers for 16 queues at most');
end;

procedure TestIntelLeaveSequence;
begin
  TestValues;
  TestBeforeAssociation;
  TestAfterAssociation;
  TestLinks;
end;

end.
