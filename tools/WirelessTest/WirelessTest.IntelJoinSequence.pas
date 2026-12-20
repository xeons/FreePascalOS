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
  The Intel driver's MLD join, association, leave and access point start
  against the sequence iwlwifi's mvm op mode sends (mvm/mld-mac80211.c,
  mvm/link.c), written out here step by step and independently of the
  driver's planner: each step's command, and for LINK_CONFIG every field
  iwlwifi sets, at iwlwifi's offsets, with iwlwifi's numbers
  (WirelessTest.IntelLayouts.inc). The Framework Laptop 16's AX210 stopped
  in LINK_CONFIG (UMAC 0x2010330F) when the PHY and the activation came in
  one MODIFY.
}
unit WirelessTest.IntelJoinSequence;

{$mode objfpc}{$H+}

interface

procedure TestIntelJoinSequence;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.LinkSequence;

{$i WirelessTest.IntelLayouts.inc}

const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  { "Not checked" for a field iwlwifi leaves to mac80211's state. }
  Any = $FFFFFFFE;

type
  { One command of iwlwifi's sequence; the LINK fields only for
    LINK_CONFIG (Link True). }
  TExpectedStep = record
    Name: string;
    Link: Boolean;
    Action, PhyId, MacId, ModifyMask, Active, CckRates, OfdmRates, Flags, FlagsMask, BssColor: LongWord;
    HasAddress: Boolean;
  end;

var
  Buffer: TCommandBuffer;

function Step(const Name: string): TExpectedStep;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Name := Name;
end;

function LinkStep(const Name: string; Action, PhyId, ModifyMask, Active, CckRates, OfdmRates: LongWord):
  TExpectedStep;
begin
  Result := Step(Name);
  Result.Link := True;
  Result.Action := Action;
  Result.PhyId := PhyId;
  Result.MacId := 0;
  Result.ModifyMask := ModifyMask;
  Result.Active := Active;
  Result.CckRates := CckRates;
  Result.OfdmRates := OfdmRates;
  Result.HasAddress := True;
end;

procedure CheckField(const Context, Field: string; Offset: Integer; Expected: LongWord);
var
  Actual: LongWord;
begin
  if Expected = Any then
    Exit;
  Actual := GetLong(@Buffer[0], Offset);
  Check(Actual = Expected, Context + ': ' + Field + ' is 0x' + IntToHex(Expected, 2) + ' (got 0x' +
    IntToHex(Actual, 2) + ')');
end;

{ Encodes Link and checks it field by field against Expected. }
procedure CheckLink(const Context: string; const Link: TLinkParameters; const Expected: TExpectedStep);
var
  Length: Integer;
  AddressMatches: Boolean;
  Index: Integer;
begin
  Length := EncodeLinkConfig(@Buffer[0], Link);
  Check(Length = IwlSize_iwl_link_config_cmd, Context + ': LINK_CONFIG is the whole structure');
  CheckField(Context, 'action', IwlAt_iwl_link_config_cmd_action, Expected.Action);
  CheckField(Context, 'link_id', IwlAt_iwl_link_config_cmd_link_id, 0);
  CheckField(Context, 'mac_id', IwlAt_iwl_link_config_cmd_mac_id, Expected.MacId);
  CheckField(Context, 'phy_id', IwlAt_iwl_link_config_cmd_phy_id, Expected.PhyId);
  CheckField(Context, 'modify_mask', IwlAt_iwl_link_config_cmd_modify_mask, Expected.ModifyMask);
  CheckField(Context, 'active', IwlAt_iwl_link_config_cmd_active, Expected.Active);
  CheckField(Context, 'listen_lmac (version 2: unused)', IwlAt_iwl_link_config_cmd_listen_lmac, 0);
  CheckField(Context, 'cck_rates', IwlAt_iwl_link_config_cmd_cck_rates, Expected.CckRates);
  CheckField(Context, 'ofdm_rates', IwlAt_iwl_link_config_cmd_ofdm_rates, Expected.OfdmRates);
  CheckField(Context, 'flags', IwlAt_iwl_link_config_cmd_flags, Expected.Flags);
  CheckField(Context, 'flags_mask', IwlAt_iwl_link_config_cmd_flags_mask, Expected.FlagsMask);
  Check(Buffer[IwlAt_iwl_link_config_cmd_bss_color] = Expected.BssColor, Context + ': bss_color');
  Check(Buffer[IwlAt_iwl_link_config_cmd_spec_link_id] = 0, Context + ': spec_link_id (link 0, no MLO)');
  AddressMatches := True;
  for Index := 0 to 5 do
    if Expected.HasAddress then
      AddressMatches := AddressMatches and (Buffer[IwlAt_iwl_link_config_cmd_local_link_addr + Index] = Address[Index])
    else
      AddressMatches := AddressMatches and (Buffer[IwlAt_iwl_link_config_cmd_local_link_addr + Index] = 0);
  Check(AddressMatches, Context + ': local_link_addr');
end;

procedure Settle(out Settings: TLinkSettings; TwoGigahertz: Boolean);
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := TwoGigahertz;
  Settings.ShortSlot := True;
  Settings.BeaconInterval := 100;
  Settings.DtimPeriod := 3;
end;

{ The driver's plan, played out with the same LINK builders the driver
  uses, against Expected. }
procedure CheckJoin(const Context: string; PhyAdded, MacAdded, LinkAdded, LinkActive, TwoGigahertz: Boolean;
  const Expected: array of TExpectedStep);
var
  Plan: TJoinPlan;
  Settings: TLinkSettings;
  Link: TLinkParameters;
  Index: Integer;
  Name: string;
begin
  Settle(Settings, TwoGigahertz);
  PlanStationJoin(PhyAdded, MacAdded, LinkAdded, LinkActive, Plan);
  Check(Plan.Count = Length(Expected), Context + ': ' + IntToStr(Length(Expected)) + ' commands (got ' +
    IntToStr(Plan.Count) + ')');
  for Index := 0 to Plan.Count - 1 do
  begin
    if Index > High(Expected) then
      Exit;
    Name := JoinStepName(Plan.Steps[Index]);
    Check(Name = Expected[Index].Name, Context + ': command ' + IntToStr(Index + 1) + ' is ' + Expected[Index].Name +
      ' (got ' + Name + ')');
    if not Expected[Index].Link then
      Continue;
    case Plan.Steps[Index] of
      JoinLinkAdd: LinkAdd(Settings, Link);
      JoinLinkDeactivate: LinkDeactivate(Settings, Link);
      JoinLinkAttachPhy: LinkAttachPhy(Settings, Link);
      JoinLinkActivate: LinkActivate(Settings, Link);
    else
      begin
        Check(False, Context + ': command ' + IntToStr(Index + 1) + ' is no LINK_CONFIG');
        Continue;
      end;
    end;
    CheckLink(Context + ', ' + Expected[Index].Name, Link, Expected[Index]);
  end;
end;

procedure TestStationJoins;
const
  Invalid = IwlValue_FW_CTXT_INVALID;
  Add = IwlValue_FW_CTXT_ACTION_ADD;
  Modify = IwlValue_FW_CTXT_ACTION_MODIFY;
  Activation = IwlValue_LINK_CONTEXT_MODIFY_ACTIVE or IwlValue_LINK_CONTEXT_MODIFY_RATES_INFO;
begin
  { add_interface (MAC, link without PHY, nothing else), then
    assign_vif_chanctx (PHY; "send it first with phy context ID":
    changes 0, inactive; then ACTIVE | RATES_INFO), then the station,
    its queues, the session protection. Rates: iwl_mvm_ack_rates
    before association (1, 2, 5.5, 11 and 6, 12, 24 Mbit/s). }
  CheckJoin('fresh join, 2.4 GHz', False, False, False, False, True, [Step('MAC_CONFIG add'),
    LinkStep('LINK_CONFIG add', Add, Invalid, 0, 0, 0, 0), Step('PHY_CONTEXT add'),
    LinkStep('LINK_CONFIG attach PHY', Modify, OurPhyId, 0, 0, $0F, $15),
    LinkStep('LINK_CONFIG activate', Modify, OurPhyId, Activation, 1, $0F, $15), Step('STA_CONFIG'),
    Step('SCD_QUEUE_CONFIG'), Step('SESSION_PROTECTION')]);
  CheckJoin('fresh join, 5 GHz', False, False, False, False, False, [Step('MAC_CONFIG add'),
    LinkStep('LINK_CONFIG add', Add, Invalid, 0, 0, 0, 0), Step('PHY_CONTEXT add'),
    LinkStep('LINK_CONFIG attach PHY', Modify, OurPhyId, 0, 0, 0, $15),
    LinkStep('LINK_CONFIG activate', Modify, OurPhyId, Activation, 1, 0, $15), Step('STA_CONFIG'),
    Step('SCD_QUEUE_CONFIG'), Step('SESSION_PROTECTION')]);
  { A join over one that was never left: unassign_vif_chanctx first
    deactivates the link (ACTIVE, inactive). }
  CheckJoin('join over an active link', True, True, True, True, False, [
    LinkStep('LINK_CONFIG deactivate', Modify, OurPhyId, IwlValue_LINK_CONTEXT_MODIFY_ACTIVE, 0, 0, $15),
    Step('PHY_CONTEXT modify'), LinkStep('LINK_CONFIG attach PHY', Modify, OurPhyId, 0, 0, 0, $15),
    LinkStep('LINK_CONFIG activate', Modify, OurPhyId, Activation, 1, 0, $15), Step('STA_CONFIG'),
    Step('SCD_QUEUE_CONFIG'), Step('SESSION_PROTECTION')]);
  CheckJoin('join with the PHY kept, link left', True, True, False, False, True, [
    LinkStep('LINK_CONFIG add', Add, Invalid, 0, 0, 0, 0), Step('PHY_CONTEXT modify'),
    LinkStep('LINK_CONFIG attach PHY', Modify, OurPhyId, 0, 0, $0F, $15),
    LinkStep('LINK_CONFIG activate', Modify, OurPhyId, Activation, 1, $0F, $15), Step('STA_CONFIG'),
    Step('SCD_QUEUE_CONFIG'), Step('SESSION_PROTECTION')]);
end;

procedure TestAssociation;
var
  Settings: TLinkSettings;
  Link: TLinkParameters;
  Expected: TExpectedStep;
  Elements: array[0..15] of Byte;
  Color: Byte;
  Enabled: Boolean;
begin
  { link_info_changed_station after association: RATES_INFO (ERP
    slot), QOS_PARAMS with QoS, EHT_PARAMS while associated, HE_PARAMS
    with HE; iwl_mvm_link_changed sends a non-HE link before its HE part
    (EHT kept), and drops EHT for an HE link without EHT. }
  Settle(Settings, True);
  Settings.Qos := True;
  LinkAssociated(Settings, Link);
  Expected := LinkStep('associated, no HE', IwlValue_FW_CTXT_ACTION_MODIFY, OurPhyId,
    IwlValue_LINK_CONTEXT_MODIFY_RATES_INFO or IwlValue_LINK_CONTEXT_MODIFY_QOS_PARAMS or
    IwlValue_LINK_CONTEXT_MODIFY_EHT_PARAMS, 1, $0F, $15);
  CheckLink('LINK_CONFIG associated, no HE', Link, Expected);
  CheckField('LINK_CONFIG associated', 'bi', IwlAt_iwl_link_config_cmd_bi, 100);
  CheckField('LINK_CONFIG associated', 'dtim_interval', IwlAt_iwl_link_config_cmd_dtim_interval, 300);

  Settings.TwoGigahertz := False;
  Settings.He := True;
  Settings.BssColor := 5;
  Settings.BssColorEnabled := True;
  LinkAssociated(Settings, Link);
  Expected := LinkStep('associated, HE', IwlValue_FW_CTXT_ACTION_MODIFY, OurPhyId,
    IwlValue_LINK_CONTEXT_MODIFY_RATES_INFO or IwlValue_LINK_CONTEXT_MODIFY_QOS_PARAMS or
    IwlValue_LINK_CONTEXT_MODIFY_HE_PARAMS, 1, 0, $15);
  Expected.BssColor := 5;
  CheckLink('LINK_CONFIG associated, HE, colour 5', Link, Expected);

  Settings.BssColorEnabled := False;
  LinkAssociated(Settings, Link);
  Expected.Flags := IwlValue_LINK_FLG_BSS_COLOR_DIS;
  Expected.FlagsMask := IwlValue_LINK_FLG_BSS_COLOR_DIS;
  CheckLink('LINK_CONFIG associated, HE, colour disabled', Link, Expected);

  { HE Operation: 255, length 7, extension 36, parameters (3), colour
    information (colour 0x2A, the disabled bit clear), MCS (2). }
  FillChar(Elements, SizeOf(Elements), 0);
  Elements[0] := 255;
  Elements[1] := 7;
  Elements[2] := 36;
  Elements[6] := $2A;
  Check(FindBssColor(@Elements[0], 9, Color, Enabled) and (Color = $2A) and Enabled, 'the HE Operation''s BSS colour');
  Elements[6] := $80 or $2A;
  Check(FindBssColor(@Elements[0], 9, Color, Enabled) and not Enabled, 'the HE Operation''s disabled BSS colour');
  Check(not FindBssColor(@Elements[0], 8, Color, Enabled), 'a cut HE Operation is no BSS colour');
end;

procedure TestLeave;
var
  Settings: TLinkSettings;
  Link: TLinkParameters;
  Expected: TExpectedStep;
begin
  { unassign_vif_chanctx: ACTIVE, inactive (the PHY still attached);
    iwl_mvm_remove_link: the link id and FW_CTXT_INVALID only. }
  Settle(Settings, True);
  LinkDeactivate(Settings, Link);
  CheckLink('LINK_CONFIG deactivate', Link, LinkStep('', IwlValue_FW_CTXT_ACTION_MODIFY, OurPhyId,
    IwlValue_LINK_CONTEXT_MODIFY_ACTIVE, 0, $0F, $15));
  LinkRemove(Link);
  Expected := LinkStep('', IwlValue_FW_CTXT_ACTION_REMOVE, IwlValue_FW_CTXT_INVALID, 0, 0, 0, 0);
  Expected.HasAddress := False;
  CheckLink('LINK_CONFIG remove', Link, Expected);
end;

procedure TestAccessPoint;
var
  Settings: TLinkSettings;
  Link: TLinkParameters;
  Expected: TExpectedStep;
begin
  { iwl_mvm_mld_start_ap_ibss, after the beacon: LINK_CONTEXT_MODIFY_ALL
    but ACTIVE; without HE, HE_PARAMS goes and EHT stays. }
  Settle(Settings, True);
  Settings.Qos := True;
  LinkStartAccessPoint(Settings, Link);
  Expected := LinkStep('', IwlValue_FW_CTXT_ACTION_MODIFY, OurPhyId, IwlValue_LINK_CONTEXT_MODIFY_ALL and not
    (IwlValue_LINK_CONTEXT_MODIFY_ACTIVE or IwlValue_LINK_CONTEXT_MODIFY_HE_PARAMS), 1, $0F, $15);
  CheckLink('LINK_CONFIG access point started, no HE', Link, Expected);
  Settings.He := True;
  Settings.BssColorEnabled := True;
  Settings.BssColor := 7;
  LinkStartAccessPoint(Settings, Link);
  Expected.ModifyMask := IwlValue_LINK_CONTEXT_MODIFY_ALL and not (IwlValue_LINK_CONTEXT_MODIFY_ACTIVE or
    IwlValue_LINK_CONTEXT_MODIFY_EHT_PARAMS);
  Expected.BssColor := 7;
  CheckLink('LINK_CONFIG access point started, HE', Link, Expected);
end;

{ rs_fw_sgi_cw_support: 0 for an HE peer; otherwise the HT (20, 40) and
  VHT (80, 160) short GI bits. The firmware stopped on every HE join
  while the driver sent 0x0F there. }
procedure TestShortGuardWidths;
var
  Elements: array[0..15] of Byte;
  Buffer: array[0..63] of Byte;
begin
  FillChar(Elements, SizeOf(Elements), 0);
  { HT Capabilities (45, length 2 of its 26 for the test): short GI 20
    and 40; VHT Capabilities (191, length 4): short GI 80. }
  Elements[0] := 45;
  Elements[1] := 2;
  Elements[2] := $60;
  Elements[4] := 191;
  Elements[5] := 4;
  Elements[6] := $20;
  Check(TlcShortGuardWidths(True, @Elements[0], 10) = 0, 'TLC short GI: none with HE');
  Check(TlcShortGuardWidths(False, @Elements[0], 10) = $07, 'TLC short GI: 20, 40 and 80 MHz from HT and VHT');
  Check(TlcShortGuardWidths(False, @Elements[0], 4) = $03, 'TLC short GI: HT only');
  Check(TlcShortGuardWidths(False, @Elements[0], 9) = $03, 'TLC short GI: a cut VHT element is ignored');
  Check(TlcShortGuardWidths(False, nil, 0) = 0, 'TLC short GI: no elements');
  EncodeTlcConfig(@Buffer[0], TlcModeHe, TlcWidth80, 3, $FF0, $FFF, True, 3895,
    TlcShortGuardWidths(True, @Elements[0], 10));
  Check(Buffer[IwlAt_iwl_tlc_config_cmd_v4_sgi_ch_width_supp] = 0, 'TLC v4 sgi_ch_width_supp is 0 in HE mode');
end;

procedure TestIntelJoinSequence;
begin
  Check((LinkModifyActive = IwlValue_LINK_CONTEXT_MODIFY_ACTIVE) and (LinkModifyRatesInfo =
    IwlValue_LINK_CONTEXT_MODIFY_RATES_INFO) and (LinkModifyQosParameters = IwlValue_LINK_CONTEXT_MODIFY_QOS_PARAMS)
    and (LinkModifyHeParameters = IwlValue_LINK_CONTEXT_MODIFY_HE_PARAMS) and (LinkModifyEhtParameters =
    IwlValue_LINK_CONTEXT_MODIFY_EHT_PARAMS) and (LinkModifyAll = IwlValue_LINK_CONTEXT_MODIFY_ALL) and
    (LinkFlagBssColorDisabled = IwlValue_LINK_FLG_BSS_COLOR_DIS), 'the LINK change bits and flags are iwlwifi''s');
  Check((ActionAdd = IwlValue_FW_CTXT_ACTION_ADD) and (ActionModify = IwlValue_FW_CTXT_ACTION_MODIFY) and
    (ActionRemove = IwlValue_FW_CTXT_ACTION_REMOVE) and (InvalidContext = IwlValue_FW_CTXT_INVALID),
    'the context actions are iwlwifi''s');
  TestStationJoins;
  TestAssociation;
  TestLeave;
  TestAccessPoint;
  TestShortGuardWidths;
end;

end.
