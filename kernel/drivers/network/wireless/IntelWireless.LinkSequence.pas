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
  The order of a station's join and leave in the MLD API, and the LINK
  contents of each step, as iwlwifi's mvm op mode does them
  (mvm/mld-mac80211.c, mvm/link.c):
    add_interface: MAC_CONFIG ADD, LINK_CONFIG ADD (iwl_mvm_add_link:
      link and MAC ids, the address, phy_id FW_CTXT_INVALID);
    assign_vif_chanctx: PHY_CONTEXT ADD (or MODIFY), then LINK_CONFIG
      MODIFY with no change bits and the link inactive - "send it first
      with phy context ID", since the PHY id is ignored once a link is
      (or becomes) active - then MODIFY ACTIVE | RATES_INFO with the
      link active;
    the BSSID, basic rates and beacon interval told
      (ieee80211_prep_connection's link_info_changed after the channel):
      MAC_CONFIG MODIFY, not associated;
    sta_state NONE: STA_CONFIG, the queues; mgd_prepare_tx: session
      protection;
    authenticated to associated (sta_state AUTH -> ASSOC, the mac80211
      side already holds the association's values): MODIFY with every
      change bit but ACTIVE and - not associated yet - HE (0xDE);
    associated (link_info_changed): MODIFY RATES_INFO, QOS_PARAMS with
      QoS, HE_PARAMS with HE, EHT_PARAMS (iwl_mvm_link_changed sends a
      non-HE link before its HE part, so EHT stays; with HE, EHT goes,
      as there is no EHT here);
    unassign_vif_chanctx: MODIFY ACTIVE with the link inactive; the
      link removed (REMOVE: its id, no PHY) and added again, to clean up
      the firmware's state (iwl_mvm_mld_unassign_vif_chanctx); the MAC
      stays until the interface goes.
  PlanStationLeave writes out every ending of a connection the same way
  (see its comment).
  The first joins on the Framework Laptop 16 sent the PHY id and the
  activation in one MODIFY (0x1F) and the firmware stopped in
  LINK_CONFIG (UMAC 0x2010330F). Pure.
}
unit IntelWireless.LinkSequence;

{$mode objfpc}

interface

uses
  IntelWireless.Commands,
  IntelWireless.PeerCapabilities;

const
  { iwl_link_ctx_modify_flags. }
  LinkModifyActive = $01;
  LinkModifyRatesInfo = $02;
  LinkModifyProtectFlags = $04;
  LinkModifyQosParameters = $08;
  LinkModifyBeaconTiming = $10;
  LinkModifyHeParameters = $20;
  LinkModifyBssColorDisable = $40;
  LinkModifyEhtParameters = $80;
  LinkModifyAll = $FF;
  { iwl_link_ctx_flags. }
  LinkFlagBssColorDisabled = $01;

type
  { What the link's MODIFY commands carry. }
  TLinkSettings = record
    Address: array[0..5] of Byte;
    TwoGigahertz: Boolean;
    Qos: Boolean;
    Ht: Boolean;
    He: Boolean;
    ShortPreamble: Boolean;
    ShortSlot: Boolean;
    BeaconInterval: LongWord;
    DtimPeriod: LongWord;
    BssColor: Byte;
    BssColorEnabled: Boolean;
    { The ACK rates (iwl_mvm_ack_rates); 0: 1-11 Mbps on 2.4 GHz and
      6, 12, 24 Mbps. }
    CckRates: LongWord;
    OfdmRates: LongWord;
    { The ACs; without EdcaValid the QoS defaults. }
    EdcaValid: Boolean;
    Edca: array[0..3] of TEdcaParameters;
    ProtectionFlags: LongWord;
    { The access point, for the HE part; nil for our own. }
    Peer: PPeerCapabilities;
  end;

  TJoinStep = (JoinMacAdd, JoinLinkAdd, JoinLinkDeactivate, JoinPhyAdd, JoinPhyModify, JoinLinkAttachPhy,
    JoinLinkActivate, JoinMacModify, JoinStationAdd, JoinQueues, JoinSessionProtection);
  TJoinPlan = record
    Count: Integer;
    Steps: array[0..10] of TJoinStep;
  end;

  { What a station's connection has in the firmware when it ends, and how
    it ends: Associated (mac80211's vif->cfg.assoc), Authorized (the
    port), PowerManagement (vif->cfg.ps: authorized with power save),
    BeaconFilter (mvmvif->bf_enabled), Deauthenticating (mac80211 sends
    a deauthentication or disassociation frame itself: a local
    disconnect or a connection loss, not the access point's), and the
    objects there: block-ack sessions, keys, the station, its queues,
    link, PHY and MAC. ScanConfig: the firmware has the UMAC scan. }
  TLeaveState = record
    Associated, Authorized, PowerManagement, BeaconFilter, SessionProtected, Deauthenticating: Boolean;
    StationAdded, DataQueue, ManagementQueue, MacAdded, LinkAdded, LinkActive, PhyAdded, ScanConfig: Boolean;
    BlockAckSessions, PairwiseKeys, GroupKeys: Integer;
  end;

  { LeaveFrame is the layer's frame, between what the driver does when the
    association starts to end (Disassociating) and the rest (Leave). }
  TLeaveStep = (LeaveMacPower, LeaveBeaconAbort, LeaveFlush, LeaveFrame, LeaveWaitQueues, LeaveSessionProtection,
    LeaveRateScaling, LeaveBeaconFilterOff, LeaveMacDisassociated, LeaveStatisticsOff, LeaveEcho, LeaveScanConfig,
    LeaveLinkDisassociated, LeaveBlockAck, LeavePairwiseKey, LeaveQueueData, LeaveQueueManagement, LeaveGroupKey,
    LeaveStationRemove, LeaveLinkDeactivate, LeaveLinkRemove, LeaveLinkAdd, LeavePhyRemove);
  TLeavePlan = record
    Count: Integer;
    Steps: array[0..63] of TLeaveStep;
    { What the firmware keeps (the next join's PlanStationJoin). }
    MacAdded, LinkAdded, LinkActive, PhyAdded: Boolean;
  end;

procedure LinkAdd(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkAttachPhy(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkActivate(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkStationAssociating(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkAssociated(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkDeactivate(const Settings: TLinkSettings; out Link: TLinkParameters);
procedure LinkRemove(out Link: TLinkParameters);
{ iwl_mvm_mld_start_ap_ibss: everything but ACTIVE, the link active. }
procedure LinkStartAccessPoint(const Settings: TLinkSettings; out Link: TLinkParameters);
{ A station's join from what the firmware already has. }
procedure PlanStationJoin(PhyAdded, MacAdded, LinkAdded, LinkActive: Boolean; out Plan: TJoinPlan);
function JoinStepName(Step: TJoinStep): PChar;
{ The link as iwl_mvm_link_changed sends it while mac80211 tells the
  disassociation (ieee80211_set_disassoc: BSS_CHANGED_ERP_SLOT among the
  changes): RATES_INFO, the link still active, no HE part (not
  associated any more). Settings: the link with QoS, short preamble and
  slot and CTS protection already reset. }
procedure LinkDisassociated(const Settings: TLinkSettings; out Link: TLinkParameters);
{ Every command that ends a station's connection, in iwlwifi's order
  (see the implementation). }
procedure PlanStationLeave(const State: TLeaveState; out Plan: TLeavePlan);
function LeaveStepName(Step: TLeaveStep): PChar;
{ The HE Operation element's BSS colour (element 255, extension 36):
  False without one. }
function FindBssColor(Elements: PByte; Length: Integer; out Color: Byte; out Enabled: Boolean): Boolean;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.StationValues;

procedure Common(const Settings: TLinkSettings; out Link: TLinkParameters; Action: LongWord);
var
  Index: Integer;
begin
  { Every field not set here is 0 (the HE part without HE). }
  FillChar(Link, SizeOf(Link), 0);
  Link.Action := Action;
  Link.Active := False;
  Link.PhyAttached := False;
  for Index := 0 to 5 do
    Link.Address[Index] := Settings.Address[Index];
  Link.ModifyMask := 0;
  Link.CckRates := Settings.CckRates;
  Link.OfdmRates := Settings.OfdmRates;
  { iwl_mvm_ack_rates with no basic rates: 1-11 and 6, 12, 24 Mbps, the
    CCK ones on every band. }
  if Link.OfdmRates = 0 then
    AckRates(0, Link.CckRates, Link.OfdmRates);
  Link.EdcaValid := Settings.EdcaValid;
  for Index := 0 to 3 do
    Link.Edca[Index] := Settings.Edca[Index];
  Link.ProtectionFlags := Settings.ProtectionFlags;
  Link.ShortPreamble := Settings.ShortPreamble;
  Link.ShortSlot := Settings.ShortSlot;
  Link.Qos := Settings.Qos;
  Link.Ht := Settings.Ht;
  Link.BeaconInterval := Settings.BeaconInterval;
  Link.DtimInterval := Settings.BeaconInterval * Settings.DtimPeriod;
  Link.BssColor := 0;
  Link.Flags := 0;
  Link.FlagsMask := 0;
end;

procedure LinkAdd(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionAdd);
end;

procedure LinkAttachPhy(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
end;

procedure LinkActivate(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.Active := True;
  Link.ModifyMask := LinkModifyActive or LinkModifyRatesInfo;
end;

procedure HeFields(const Settings: TLinkSettings; var Link: TLinkParameters);
begin
  if Settings.Peer <> nil then
    BuildLinkHe(Settings.Peer^, Link);
  Link.BssColor := Settings.BssColor;
  if not Settings.BssColorEnabled then
  begin
    Link.Flags := Link.Flags or LinkFlagBssColorDisabled;
    Link.FlagsMask := Link.FlagsMask or LinkFlagBssColorDisabled;
  end;
end;

procedure LinkStationAssociating(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  { iwl_mvm_link_changed(LINK_CONTEXT_MODIFY_ALL & ~ACTIVE) before
    vif->cfg.assoc: the HE part is skipped, its bit dropped. }
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.Active := True;
  Link.ModifyMask := LinkModifyAll and not (LinkModifyActive or LinkModifyHeParameters);
end;

procedure LinkAssociated(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.Active := True;
  Link.ModifyMask := LinkModifyRatesInfo or LinkModifyEhtParameters;
  if Settings.Qos then
    Link.ModifyMask := Link.ModifyMask or LinkModifyQosParameters;
  if Settings.He then
  begin
    { EHT is dropped again for an access point without EHT. }
    Link.ModifyMask := (Link.ModifyMask or LinkModifyHeParameters) and not LinkModifyEhtParameters;
    HeFields(Settings, Link);
  end;
end;

procedure LinkDeactivate(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.ModifyMask := LinkModifyActive;
end;

procedure LinkDisassociated(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.Active := True;
  Link.ModifyMask := LinkModifyRatesInfo;
end;

procedure LinkRemove(out Link: TLinkParameters);
var
  Settings: TLinkSettings;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Common(Settings, Link, ActionRemove);
end;

procedure LinkStartAccessPoint(const Settings: TLinkSettings; out Link: TLinkParameters);
begin
  Common(Settings, Link, ActionModify);
  Link.PhyAttached := True;
  Link.Active := True;
  Link.ModifyMask := LinkModifyAll and not LinkModifyActive;
  { Without HE iwl_mvm_link_changed sends before the HE part (EHT
    stays); with it, EHT is dropped (no EHT here). }
  if Settings.He then
  begin
    Link.ModifyMask := Link.ModifyMask and not LinkModifyEhtParameters;
    HeFields(Settings, Link);
  end
  else
    Link.ModifyMask := Link.ModifyMask and not LinkModifyHeParameters;
end;

procedure PlanStationJoin(PhyAdded, MacAdded, LinkAdded, LinkActive: Boolean; out Plan: TJoinPlan);

  procedure Add(Step: TJoinStep);
  begin
    Plan.Steps[Plan.Count] := Step;
    Inc(Plan.Count);
  end;

begin
  Plan.Count := 0;
  if not MacAdded then
    Add(JoinMacAdd);
  if not LinkAdded then
    Add(JoinLinkAdd)
  else if LinkActive then
    Add(JoinLinkDeactivate);
  if PhyAdded then
    Add(JoinPhyModify)
  else
    Add(JoinPhyAdd);
  Add(JoinLinkAttachPhy);
  Add(JoinLinkActivate);
  Add(JoinMacModify);
  Add(JoinStationAdd);
  Add(JoinQueues);
  Add(JoinSessionProtection);
end;

function JoinStepName(Step: TJoinStep): PChar;
begin
  case Step of
    JoinMacAdd: Result := 'MAC_CONFIG add';
    JoinLinkAdd: Result := 'LINK_CONFIG add';
    JoinLinkDeactivate: Result := 'LINK_CONFIG deactivate';
    JoinPhyAdd: Result := 'PHY_CONTEXT add';
    JoinPhyModify: Result := 'PHY_CONTEXT modify';
    JoinLinkAttachPhy: Result := 'LINK_CONFIG attach PHY';
    JoinLinkActivate: Result := 'LINK_CONFIG activate';
    JoinMacModify: Result := 'MAC_CONFIG modify (the BSSID)';
    JoinStationAdd: Result := 'STA_CONFIG';
    JoinQueues: Result := 'SCD_QUEUE_CONFIG';
    JoinSessionProtection: Result := 'SESSION_PROTECTION';
  else
    Result := '?';
  end;
end;

{ The endings, after mac80211 (net/mac80211/mlme.c, sta_info.c) and
  iwlwifi's mvm op mode with the MLD API (mvm/mld-mac80211.c, mld-sta.c,
  mld-key.c, link.c, time-event.c, power.c):

  Associated (ieee80211_set_disassoc; IEEE80211_VIF_REMOVE_AP_AFTER_
  DISASSOC, so the station goes after the disassociation is told):
    power save off when it was on (BSS_CHANGED_PS: iwl_mvm_power_update_
      mac, MAC_PM_POWER_TABLE, and BEACON_FILTER for beacon abort while
      beacon filtering is on);
    ieee80211_flush_queues with drop: TXPATH_FLUSH of the station;
    the deauthentication or disassociation frame (when mac80211 sends
      one), then the flush without drop (the queues waited empty) and
      mgd_complete_tx: the session protection removed if still on;
    the station to NONE: AUTHORIZED to ASSOC (TLC at 20 MHz, beacon
      filtering off), ASSOC to AUTH (the session protection);
    BSS_CHANGED_ASSOC and the rest (vif_cfg_changed first): MAC_CONFIG
      not associated, the periodic statistics off, the multicast filter
      recalculated (no command for a station not associated, then ECHO),
      SCAN_CFG; then link_info_changed: LINK_CONFIG RATES_INFO (ERP
      slot), MAC_CONFIG again, the power command (QoS changed);
    sta_info_flush: the block-ack sessions (RX_BAID_ALLOCATION remove),
      the pairwise keys (SEC_KEY remove), NONE to NOTEXIST: the session
      protection, then iwl_mvm_mld_rm_sta: TXPATH_FLUSH, the queues
      waited empty, SCD_QUEUE_CONFIG remove per TID (data, then the
      management TID), the group keys left (iwl_mvm_sec_key_remove_ap),
      STA_REMOVE;
    the channel released (unassign_vif_chanctx): LINK_CONFIG ACTIVE 0
      (the session protection stopped first), the power command, the
      link removed and added again; then remove_chanctx: PHY_CONTEXT
      remove on its channel at 20 MHz.
  Not associated (authentication or association failed, timed out or
  was abandoned: ieee80211_destroy_auth_data / _assoc_data):
    mgd_complete_tx (the session protection), the station destroyed (as
    above, from its block-ack sessions on), BSS_CHANGED_BSSID
    (MAC_CONFIG), the channel released.
  The MAC stays (until the interface goes), the link is there again,
  inactive, without a PHY. }
procedure PlanStationLeave(const State: TLeaveState; out Plan: TLeavePlan);
var
  BeaconFilter, SessionProtected: Boolean;

  procedure Add(Step: TLeaveStep);
  begin
    if Plan.Count <= High(Plan.Steps) then
    begin
      Plan.Steps[Plan.Count] := Step;
      Inc(Plan.Count);
    end;
  end;

  { iwl_mvm_power_update_mac: MAC_PM_POWER_TABLE, then BEACON_FILTER
    (iwl_mvm_power_set_ba) while beacon filtering is on. }
  procedure PowerUpdate;
  begin
    Add(LeaveMacPower);
    if BeaconFilter then
      Add(LeaveBeaconAbort);
  end;

  { iwl_mvm_stop_session_protection: only while one is on. }
  procedure StopSessionProtection;
  begin
    if SessionProtected then
      Add(LeaveSessionProtection);
    SessionProtected := False;
  end;

  procedure DestroyStation;
  var
    Index: Integer;
  begin
    for Index := 1 to State.BlockAckSessions do
      Add(LeaveBlockAck);
    for Index := 1 to State.PairwiseKeys do
      Add(LeavePairwiseKey);
    StopSessionProtection;
    Add(LeaveFlush);
    Add(LeaveWaitQueues);
    if State.DataQueue then
      Add(LeaveQueueData);
    if State.ManagementQueue then
      Add(LeaveQueueManagement);
    for Index := 1 to State.GroupKeys do
      Add(LeaveGroupKey);
    Add(LeaveStationRemove);
  end;

begin
  FillChar(Plan, SizeOf(Plan), 0);
  BeaconFilter := State.BeaconFilter;
  SessionProtected := State.SessionProtected;
  if State.Associated and State.StationAdded then
  begin
    if State.PowerManagement then
      PowerUpdate;
    Add(LeaveFlush);
    Add(LeaveFrame);
    if State.Deauthenticating then
    begin
      Add(LeaveWaitQueues);
      StopSessionProtection;
    end;
    if State.Authorized then
    begin
      Add(LeaveRateScaling);
      Add(LeaveBeaconFilterOff);
      BeaconFilter := False;
    end;
    StopSessionProtection;
    Add(LeaveMacDisassociated);
    Add(LeaveStatisticsOff);
    Add(LeaveEcho);
    if State.ScanConfig then
      Add(LeaveScanConfig);
    if State.LinkActive then
      Add(LeaveLinkDisassociated);
    Add(LeaveMacDisassociated);
    PowerUpdate;
    DestroyStation;
  end
  else
  begin
    StopSessionProtection;
    if State.StationAdded then
      DestroyStation;
    if State.MacAdded then
      Add(LeaveMacDisassociated);
  end;
  if State.LinkAdded then
  begin
    if State.LinkActive then
    begin
      StopSessionProtection;
      Add(LeaveLinkDeactivate);
      PowerUpdate;
    end;
    Add(LeaveLinkRemove);
    Add(LeaveLinkAdd);
  end;
  if State.PhyAdded then
    Add(LeavePhyRemove);
  Plan.MacAdded := State.MacAdded;
  Plan.LinkAdded := State.LinkAdded;
  Plan.LinkActive := False;
  Plan.PhyAdded := False;
end;

function LeaveStepName(Step: TLeaveStep): PChar;
begin
  case Step of
    LeaveMacPower: Result := 'MAC_PM_POWER_TABLE';
    LeaveBeaconAbort: Result := 'BEACON_FILTER (beacon abort)';
    LeaveFlush: Result := 'TXPATH_FLUSH';
    LeaveFrame: Result := '(the deauthentication frame)';
    LeaveWaitQueues: Result := '(the queues waited empty)';
    LeaveSessionProtection: Result := 'SESSION_PROTECTION remove';
    LeaveRateScaling: Result := 'TLC_MNG_CONFIG (20 MHz)';
    LeaveBeaconFilterOff: Result := 'BEACON_FILTER off';
    LeaveMacDisassociated: Result := 'MAC_CONFIG modify (not associated)';
    LeaveStatisticsOff: Result := 'SYSTEM_STATISTICS (periodic off)';
    LeaveEcho: Result := 'ECHO';
    LeaveScanConfig: Result := 'SCAN_CFG';
    LeaveLinkDisassociated: Result := 'LINK_CONFIG disassociated';
    LeaveBlockAck: Result := 'RX_BAID_ALLOCATION remove';
    LeavePairwiseKey: Result := 'SEC_KEY remove (pairwise)';
    LeaveQueueData: Result := 'SCD_QUEUE_CONFIG remove (data)';
    LeaveQueueManagement: Result := 'SCD_QUEUE_CONFIG remove (management)';
    LeaveGroupKey: Result := 'SEC_KEY remove (group)';
    LeaveStationRemove: Result := 'STA_REMOVE';
    LeaveLinkDeactivate: Result := 'LINK_CONFIG deactivate';
    LeaveLinkRemove: Result := 'LINK_CONFIG remove';
    LeaveLinkAdd: Result := 'LINK_CONFIG add';
    LeavePhyRemove: Result := 'PHY_CONTEXT remove';
  else
    Result := '?';
  end;
end;

function FindBssColor(Elements: PByte; Length: Integer; out Color: Byte; out Enabled: Boolean): Boolean;
var
  Offset, Size: Integer;
begin
  Color := 0;
  Enabled := False;
  Result := False;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Size := Elements[Offset + 1];
    if Offset + 2 + Size > Length then
      Exit;
    { HE Operation: extension id, HE operation parameters (3 bytes),
      BSS colour information (colour in bits 0-5, disabled in bit 7). }
    if (Elements[Offset] = 255) and (Size >= 5) and (Elements[Offset + 2] = 36) then
    begin
      Color := Elements[Offset + 6] and $3F;
      Enabled := (Elements[Offset + 6] and $80) = 0;
      Exit(True);
    end;
    Inc(Offset, 2 + Size);
  end;
end;

end.
