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
  The values the Intel driver puts in its station commands, for access
  points written out here as element sets: an HE access point with two
  streams at 80 MHz on 5 GHz and the same on 2.4 GHz (40 MHz there), a
  VHT-only one and an HT-only one. Each expected value is worked out by
  hand from iwlwifi's rules (mvm/rs-fw.c, mvm/mld-sta.c, mvm/sta.c,
  mvm/mac80211.c, mvm/link.c, mvm/mac-ctxt.c, mvm/mld-mac.c, mvm/power.c)
  and mac80211's (the capability intersections, the WMM defaults) and
  checked in the encoded command at iwlwifi's offsets, with iwlwifi's
  flag numbers (WirelessTest.IntelLayouts.inc). The AX210 stopped right
  after every association while TLC_MNG_CONFIG had fixed values.
}
unit WirelessTest.IntelStationValues;

{$mode objfpc}{$H+}

interface

procedure TestIntelStationValues;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Bytes,
  IntelWireless.Commands,
  IntelWireless.PeerCapabilities,
  IntelWireless.StationValues,
  IntelWireless.LinkSequence;

{$i WirelessTest.IntelLayouts.inc}

const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  { The PPE thresholds of the HE access points: [stream][RU 0..2]. }
  Ppet16: array[0..1, 0..2] of Byte = ((0, 1, 2), (3, 4, 5));
  Ppet8: array[0..1, 0..2] of Byte = ((6, 5, 4), (2, 1, 0));

type
  TElements = record
    Bytes: array[0..511] of Byte;
    Length: Integer;
  end;

var
  Buffer: TCommandBuffer;

procedure Add(var Elements: TElements; const Data: array of Byte);
var
  Index: Integer;
begin
  Check(Data[1] + 2 = Length(Data), 'test element ' + IntToStr(Data[0]) + ' has its length');
  for Index := 0 to High(Data) do
  begin
    Elements.Bytes[Elements.Length] := Data[Index];
    Inc(Elements.Length);
  end;
end;

{ HT Capabilities: LDPC, 40 MHz, SM power save off, short GI 20 and 40,
  TX STBC, RX STBC one stream, 7935-byte A-MSDU; A-MPDU factor 3
  (64 KiB), density 5 (4 us); MCS 0-15. }
procedure AddHtCapabilities(var Elements: TElements; Width40: Boolean);
var
  Info: Word;
begin
  Info := $0001 or $000C or $0020 or $0040 or $0080 or $0100 or $0800;
  if Width40 then
    Info := Info or $0002;
  Add(Elements, [45, 26, Lo(Info), Hi(Info), $17, $FF, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0]);
end;

{ HT Operation: the operation mode (bits 0-1 protection). }
procedure AddHtOperation(var Elements: TElements; Primary: Byte; Protection: Byte);
begin
  Add(Elements, [61, 22, Primary, $05, Protection, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
end;

{ VHT Capabilities: 11454-byte MPDUs, RX LDPC, short GI 80, TX STBC, RX
  STBC 1, SU beamformer and beamformee, A-MPDU exponent 7; MCS 0-9 on
  two streams. }
procedure AddVhtCapabilities(var Elements: TElements);
begin
  Add(Elements, [191, 12, $B2, $19, $80, $03, $FA, $FF, 0, 0, $FA, $FF, 0, 0]);
end;

{ HE Capabilities: +HTC-HE, link adaptation 3 (both), BSR, ACK-enabled
  aggregation, A-MPDU exponent extension 1, OM control, BQR, OM control
  UL MU data disable RX; 40 MHz on 2.4 GHz or 40/80 MHz on 5 GHz, LDPC,
  STBC RX under 80 MHz, DCM RX BPSK, PPE thresholds; MCS 0-11 on two
  streams; PPE thresholds for two streams on RUs 242, 484 and 996. }
procedure AddHeCapabilities(var Elements: TElements; TwoGigahertz: Boolean);
var
  Ppe: array[0..5] of Byte;
  Position, Stream, Ru: Integer;

  procedure Put(Value: Byte);
  var
    Bit: Integer;
  begin
    for Bit := 0 to 2 do
    begin
      if (Value and (1 shl Bit)) <> 0 then
        Ppe[(Position + Bit) div 8] := Ppe[(Position + Bit) div 8] or (1 shl ((Position + Bit) mod 8));
    end;
    Inc(Position, 3);
  end;

var
  Phy0: Byte;
begin
  FillChar(Ppe, SizeOf(Ppe), 0);
  Ppe[0] := 1 or ($07 shl 3);
  Position := 7;
  for Stream := 0 to 1 do
    for Ru := 0 to 2 do
    begin
      Put(Ppet16[Stream, Ru]);
      Put(Ppet8[Stream, Ru]);
    end;
  if TwoGigahertz then
    Phy0 := $02
  else
    Phy0 := $04;
  Add(Elements, [255, 1 + 6 + 11 + 4 + 6, 35,
    $01, $80, $89, $0A, $04, $40,
    Phy0, $20, $08, $08, 0, 0, $80, 0, 0, 0, 0,
    $FA, $FF, $FA, $FF,
    Ppe[0], Ppe[1], Ppe[2], Ppe[3], Ppe[4], Ppe[5]]);
end;

{ HE Operation: default PE duration 4, TXOP RTS threshold 0x20, BSS
  colour 42. }
procedure AddHeOperation(var Elements: TElements);
begin
  Add(Elements, [255, 7, 36, $04, $02, $00, $2A, $FA, $FF]);
end;

{ The WMM Parameter element: BE AIFSN 4, CW 15-63; BK AIFSN 7, CW
  15-1023; VI AIFSN 2, CW 7-15, TXOP 94; VO AIFSN 1 (raised to 2), CW
  3-7, TXOP 47. }
procedure AddWmm(var Elements: TElements);
begin
  Add(Elements, [221, 24, $00, $50, $F2, 2, 1, 1, $80, 0,
    $04, $64, 0, 0,
    $27, $A4, 0, 0,
    $42, $43, 94, 0,
    $61, $32, 47, 0]);
end;

{ MU EDCA: BE, BK, VI, VO records. }
procedure AddMuEdca(var Elements: TElements);
begin
  Add(Elements, [255, 14, 29, $00,
    $08, $A6, 10,
    $2F, $A7, 11,
    $43, $64, 12,
    $62, $53, 13]);
end;

procedure SetupSource(out Source: TPeerSource; const Response, Bss: TElements; UseHt, UseVht, UseHe: Boolean;
  Width: Word; Capability: Word);
begin
  FillChar(Source, SizeOf(Source), 0);
  Source.Response := @Response.Bytes[0];
  Source.ResponseLength := Response.Length;
  Source.Bss := @Bss.Bytes[0];
  Source.BssLength := Bss.Length;
  Source.UseHt := UseHt;
  Source.UseVht := UseVht;
  Source.UseHe := UseHe;
  Source.ChannelWidth := Width;
  Source.Capability := Capability;
  Source.HasOfdmRates := True;
end;

function Radio(TwoGigahertz: Boolean): TOwnRadio;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.TwoGigahertz := TwoGigahertz;
  Result.TxChains := 3;
  Result.RxChains := 3;
end;

function AllFeatures: TStationFeatures;
begin
  Result.ChecksumOffload := True;
  Result.ExpectManagementProtection := True;
  Result.CoexHighPriority := True;
  Result.ProtectedTwt := True;
end;

procedure Expect(const Context, Field: string; Actual, Expected: LongWord);
begin
  Check(Actual = Expected, Context + ': ' + Field + ' is 0x' + IntToHex(Expected, 2) + ' (got 0x' +
    IntToHex(Actual, 2) + ')');
end;

{ TLC_MNG_CONFIG v4 at iwlwifi's offsets. }
procedure CheckTlc(const Context: string; const Peer: TPeerCapabilities; const Own: TOwnRadio;
  Stage: TStationStage; NonHt: Word; Width, Mode, Flags, Sgi: Byte; const Rates: array of Word; Mpdu: Word);
var
  Tlc: TTlcValues;
  Index: Integer;
begin
  BuildTlc(Peer, Own, Stage, NonHt, AllFeatures, Tlc);
  EncodeTlcConfig(@Buffer[0], 0, Tlc);
  Expect(Context, 'max_ch_width', Buffer[IwlAt_iwl_tlc_config_cmd_v4_max_ch_width], Width);
  Expect(Context, 'mode', Buffer[IwlAt_iwl_tlc_config_cmd_v4_mode], Mode);
  Expect(Context, 'chains', Buffer[IwlAt_iwl_tlc_config_cmd_v4_chains], 3);
  Expect(Context, 'sgi_ch_width_supp', Buffer[IwlAt_iwl_tlc_config_cmd_v4_sgi_ch_width_supp], Sgi);
  Expect(Context, 'flags', GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_flags), Flags);
  Expect(Context, 'non_ht_rates', GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_non_ht_rates), NonHt);
  { ht_rates[IWL_TLC_NSS_MAX][IWL_TLC_MCS_PER_BW_NUM_V4]: three widths
    (80, 160, 320 MHz) per stream. }
  for Index := 0 to 3 do
    Expect(Context, 'ht_rates[' + IntToStr(Index div 2) + '][' + IntToStr(Index mod 2) + ']',
      GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_ht_rates + (Index div 2) * 6 + (Index mod 2) * 2),
      Rates[Index]);
  Expect(Context, 'max_mpdu_len', GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_max_mpdu_len), Mpdu);
  Expect(Context, 'max_tx_op', GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_max_tx_op), 0);
end;

procedure CheckStation(const Context: string; const Peer: TPeerCapabilities; Stage: TStationStage;
  Pmf: Boolean; Mfp, Mimo, Ack, Trigger, Spacing, Size, ServicePeriod, Htc: LongWord);
var
  Station: TStationValues;
begin
  BuildStation(Peer, Stage, 5, Pmf, AllFeatures, Station);
  EncodeStaConfig(@Buffer[0], Address, Station);
  if Stage = StationStageAdded then
    Expect(Context, 'assoc_id', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_assoc_id), 0)
  else
    Expect(Context, 'assoc_id', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_assoc_id), 5);
  Expect(Context, 'mfp', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_mfp), Mfp);
  Expect(Context, 'mimo', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_mimo), Mimo);
  Expect(Context, 'mimo_protection', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_mimo_protection), 0);
  Expect(Context, 'ack_enabled', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_ack_enabled), Ack);
  Expect(Context, 'trig_rnd_alloc', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_trig_rnd_alloc), Trigger);
  Expect(Context, 'tx_ampdu_spacing', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_tx_ampdu_spacing), Spacing);
  Expect(Context, 'tx_ampdu_max_size', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_tx_ampdu_max_size), Size);
  Expect(Context, 'sp_length', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_sp_length), ServicePeriod);
  Expect(Context, 'uapsd_acs', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_uapsd_acs), 0);
  Expect(Context, 'htc_flags', GetLong(@Buffer[0], IwlAt_iwl_sta_cfg_cmd_v1_htc_flags), Htc);
end;

{ pkt_ext: the PPE thresholds [stream][RU][low (PPET8), high (PPET16)],
  "none" where an HE access point gives none; all zero without HE
  (iwl_mvm_mld_cfg_sta sets them for HE only). }
procedure CheckPacketExtension(const Context: string; HighEfficiency, FromPpe: Boolean);
var
  Stream, Ru: Integer;
  Low, High: Byte;
begin
  for Stream := 0 to 1 do
    for Ru := 0 to 4 do
    begin
      Low := IwlValue_IWL_HE_PKT_EXT_NONE;
      High := IwlValue_IWL_HE_PKT_EXT_NONE;
      if not HighEfficiency then
      begin
        Low := 0;
        High := 0;
      end;
      if FromPpe and (Ru <= 2) then
      begin
        Low := Ppet8[Stream, Ru];
        High := Ppet16[Stream, Ru];
      end;
      Expect(Context, 'pkt_ext[' + IntToStr(Stream) + '][' + IntToStr(Ru) + '][0]',
        Buffer[IwlAt_iwl_sta_cfg_cmd_v1_pkt_ext + Stream * 10 + Ru * 2], Low);
      Expect(Context, 'pkt_ext[' + IntToStr(Stream) + '][' + IntToStr(Ru) + '][1]',
        Buffer[IwlAt_iwl_sta_cfg_cmd_v1_pkt_ext + Stream * 10 + Ru * 2 + 1], High);
    end;
end;

{ One AC of LINK_CONFIG (firmware order BK, BE, VI, VO). }
procedure CheckAc(const Context: string; Ac: Integer; CwMin, CwMax, Aifsn, Txop: Word);
var
  Base: Integer;
begin
  Base := IwlAt_iwl_link_config_cmd_ac + Ac * IwlSize_iwl_ac_qos;
  Expect(Context, 'ac[' + IntToStr(Ac) + '].cw_min', GetWord(@Buffer[0], Base + IwlAt_iwl_ac_qos_cw_min), CwMin);
  Expect(Context, 'ac[' + IntToStr(Ac) + '].cw_max', GetWord(@Buffer[0], Base + IwlAt_iwl_ac_qos_cw_max), CwMax);
  Expect(Context, 'ac[' + IntToStr(Ac) + '].aifsn', Buffer[Base + IwlAt_iwl_ac_qos_aifsn], Aifsn);
  Expect(Context, 'ac[' + IntToStr(Ac) + '].edca_txop', GetWord(@Buffer[0], Base + IwlAt_iwl_ac_qos_edca_txop),
    Txop);
end;

procedure CheckTrigger(const Context: string; Ac: Integer; CwMin, CwMax, Aifsn, MuTime: Word);
var
  Base: Integer;
begin
  Base := IwlAt_iwl_link_config_cmd_trig_based_txf + Ac * 8;
  Expect(Context, 'trig_based_txf[' + IntToStr(Ac) + '].cwmin', GetWord(@Buffer[0], Base), CwMin);
  Expect(Context, 'trig_based_txf[' + IntToStr(Ac) + '].cwmax', GetWord(@Buffer[0], Base + 2), CwMax);
  Expect(Context, 'trig_based_txf[' + IntToStr(Ac) + '].aifsn', GetWord(@Buffer[0], Base + 4), Aifsn);
  Expect(Context, 'trig_based_txf[' + IntToStr(Ac) + '].mu_time', GetWord(@Buffer[0], Base + 6), MuTime);
end;

{ The link of the associated station as the driver builds it from the
  peer (IntelWireless.Operation's StationLinkSettings). }
procedure AssociatedLink(var Peer: TPeerCapabilities; TwoGigahertz: Boolean; Width: Word; BasicRates: Word;
  out Link: TLinkParameters);
var
  Settings: TLinkSettings;
  Ac: Integer;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := TwoGigahertz;
  Settings.Ht := Peer.HtSupported or Peer.HeSupported;
  Settings.Qos := Peer.Qos;
  Settings.He := Peer.HeSupported;
  Settings.ShortPreamble := Peer.ShortPreamble;
  Settings.ShortSlot := Peer.ShortSlot;
  Settings.BeaconInterval := 100;
  Settings.DtimPeriod := 2;
  AckRates(BasicRates, Settings.CckRates, Settings.OfdmRates);
  Settings.EdcaValid := True;
  for Ac := 0 to 3 do
    Settings.Edca[Ac] := Peer.Edca[Ac];
  Settings.ProtectionFlags := ProtectionFlags(Peer, Width);
  Settings.Peer := @Peer;
  Settings.BssColor := (Peer.HeOperationParameters shr 24) and $3F;
  Settings.BssColorEnabled := (Peer.HeOperationParameters and $80000000) = 0;
  LinkAssociated(Settings, Link);
end;

{ An HE access point on 5 GHz, 80 MHz, two streams. }
procedure TestHighEfficiency5;
const
  Context = 'HE AP, 5 GHz';
var
  Response, Bss: TElements;
  Source: TPeerSource;
  Peer, Empty: TPeerCapabilities;
  Link: TLinkParameters;
  Power: TMacPowerValues;
  Rates: Word;
begin
  FillChar(Response, SizeOf(Response), 0);
  FillChar(Bss, SizeOf(Bss), 0);
  AddHtCapabilities(Response, True);
  AddVhtCapabilities(Response);
  AddHeCapabilities(Response, False);
  AddHeOperation(Response);
  AddWmm(Response);
  AddMuEdca(Response);
  { UORA: EOCWmin 3, EOCWmax 5. RSNX: protected TWT. }
  Add(Response, [255, 2, 37, $2B]);
  Add(Response, [244, 1, $10]);
  AddHtOperation(Bss, 36, 0);
  AddWmm(Bss);
  SetupSource(Source, Response, Bss, True, True, True, 80, $0011);
  ParsePeerCapabilities(Source, Radio(False), Peer);
  Check(Peer.HeSupported and Peer.VhtSupported and Peer.HtSupported, Context + ': HT, VHT and HE');
  Expect(Context, 'rx_nss', Peer.RxNss, 2);
  Expect(Context, 'bandwidth', Peer.Bandwidth, 80);

  { All eight OFDM rates (indices 4-11). }
  Rates := HardwareRates($FF, False);
  Expect(Context, 'the supported rates as firmware indices', Rates, $0FF0);
  { The station just added: no capabilities yet (non-HT, 20 MHz). }
  FillChar(Empty, SizeOf(Empty), 0);
  Empty.RxNss := 1;
  CheckTlc(Context + ', station added', Empty, Radio(False), StationStageAdded, Rates,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_20MHZ, IwlValue_IWL_TLC_MNG_MODE_NON_HT, 0, 0, [0, 0, 0, 0], 0);
  { HE: STBC (two antennas, STBC RX < 80 MHz), LDPC, DCM NSS 1; no
    short GI bits; MCS 0-11 on both streams up to 80 MHz, the 160 MHz
    column from the peer's zero map (MCS 0-7); A-MSDU from VHT 11454. }
  CheckTlc(Context + ', associated', Peer, Radio(False), StationStageAssociated, Rates,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_20MHZ, IwlValue_IWL_TLC_MNG_MODE_HE, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK or
    IwlValue_IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK or IwlValue_IWL_TLC_MNG_CFG_FLAGS_HE_DCM_NSS_1_MSK, 0,
    [$0FFF, $00FF, $0FFF, $00FF], 11454);
  CheckTlc(Context + ', authorized', Peer, Radio(False), StationStageAuthorized, Rates,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_80MHZ, IwlValue_IWL_TLC_MNG_MODE_HE, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK or
    IwlValue_IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK or IwlValue_IWL_TLC_MNG_CFG_FLAGS_HE_DCM_NSS_1_MSK, 0,
    [$0FFF, $00FF, $0FFF, $00FF], 11454);

  { STA_CONFIG: MFP until authorized; MIMO; density 5; A-MPDU size VHT
    exponent 7 plus the HE extension 1; WMM: service period 128; UORA:
    random allocation; ACK-enabled; HTC: support, link adaptation both,
    BSR, OMI, BQR. }
  CheckStation(Context + ', added', Empty, StationStageAdded, False, 1, 0, 0, 0, 0, 0, 0, 0);
  CheckStation(Context + ', associated', Peer, StationStageAssociated, False, 1, 1, 1, 1, 5, 8, 128,
    IwlValue_IWL_HE_HTC_SUPPORT or IwlValue_IWL_HE_HTC_LINK_ADAP_BOTH or IwlValue_IWL_HE_HTC_BSR_SUPP or
    IwlValue_IWL_HE_HTC_OMI_SUPP or IwlValue_IWL_HE_HTC_BQR_SUPP);
  CheckPacketExtension(Context + ', associated', True, True);
  CheckStation(Context + ', authorized without PMF', Peer, StationStageAuthorized, False, 0, 1, 1, 1, 5, 8, 128,
    IwlValue_IWL_HE_HTC_SUPPORT or IwlValue_IWL_HE_HTC_LINK_ADAP_BOTH or IwlValue_IWL_HE_HTC_BSR_SUPP or
    IwlValue_IWL_HE_HTC_OMI_SUPP or IwlValue_IWL_HE_HTC_BQR_SUPP);
  CheckStation(Context + ', authorized with PMF', Peer, StationStageAuthorized, True, 1, 1, 1, 1, 5, 8, 128,
    IwlValue_IWL_HE_HTC_SUPPORT or IwlValue_IWL_HE_HTC_LINK_ADAP_BOTH or IwlValue_IWL_HE_HTC_BSR_SUPP or
    IwlValue_IWL_HE_HTC_OMI_SUPP or IwlValue_IWL_HE_HTC_BQR_SUPP);

  { LINK_CONFIG associated: basic 6, 12, 24 Mbps -> ACK OFDM 6, 12, 24,
    CCK 1-11 (iwl_mvm_ack_rates adds them on every band); short slot
    (5 GHz); no protection; QoS with TGN; the AP's ACs; HE: PE 4, RTS
    threshold 0x20, UORA 3/5, UL MU data disable, MU EDCA. }
  AssociatedLink(Peer, False, 80, $0150, Link);
  EncodeLinkConfig(@Buffer[0], Link);
  Expect(Context, 'cck_rates', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_cck_rates), $0F);
  Expect(Context, 'ofdm_rates', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_ofdm_rates), $15);
  Expect(Context, 'short_slot', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_short_slot), 1);
  Expect(Context, 'cck_short_preamble (capability bit clear)', GetLong(@Buffer[0],
    IwlAt_iwl_link_config_cmd_cck_short_preamble), 0);
  Expect(Context, 'protection_flags', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_protection_flags), 0);
  Expect(Context, 'qos_flags', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_qos_flags),
    IwlValue_MAC_QOS_FLG_UPDATE_EDCA or IwlValue_MAC_QOS_FLG_TGN);
  CheckAc(Context, 0, 15, 1023, 7, 0);
  CheckAc(Context, 1, 15, 63, 4, 0);
  CheckAc(Context, 2, 7, 15, 2, 94 * 32);
  CheckAc(Context, 3, 3, 7, 2, 47 * 32);
  Expect(Context, 'htc_trig_based_pkt_ext', Buffer[IwlAt_iwl_link_config_cmd_htc_trig_based_pkt_ext], 4);
  Expect(Context, 'rand_alloc_ecwmin', Buffer[IwlAt_iwl_link_config_cmd_rand_alloc_ecwmin], 3);
  Expect(Context, 'rand_alloc_ecwmax', Buffer[IwlAt_iwl_link_config_cmd_rand_alloc_ecwmax], 5);
  Expect(Context, 'frame_time_rts_th', GetWord(@Buffer[0], IwlAt_iwl_link_config_cmd_frame_time_rts_th), $20);
  Expect(Context, 'ul_mu_data_disable', Buffer[IwlAt_iwl_link_config_cmd_ul_mu_data_disable], 1);
  Expect(Context, 'bss_color', Buffer[IwlAt_iwl_link_config_cmd_bss_color], 42);
  Expect(Context, 'flags', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_flags), IwlValue_LINK_FLG_MU_EDCA_CW);
  Expect(Context, 'flags_mask', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_flags_mask),
    IwlValue_LINK_FLG_MU_EDCA_CW);
  { MU EDCA (firmware AC order): ECWmin low nibble, ECWmax high. }
  CheckTrigger(Context, 0, 7, 10, 15, 11);
  CheckTrigger(Context, 1, 6, 10, 8, 10);
  CheckTrigger(Context, 2, 4, 6, 3, 12);
  CheckTrigger(Context, 3, 3, 5, 2, 13);
  Expect(Context, 'dtim_interval', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_dtim_interval), 200);
  { HT protection mode 2 (20 MHz protection) on an 80 MHz channel. }
  Peer.HtOperationMode := 2;
  Expect(Context, 'protection with HT mode 2 at 80 MHz', ProtectionFlags(Peer, 80),
    IwlValue_LINK_PROT_FLG_HT_PROT or IwlValue_LINK_PROT_FLG_FAT_PROT);
  Expect(Context, 'protection with HT mode 2 at 20 MHz', ProtectionFlags(Peer, 20), 0);
  Peer.HtOperationMode := 0;

  { MAC_CONFIG data policy: coexistence priority between association
    and authorization; protected TWT from RSNX with HE. }
  Expect(Context, 'data_policy associated', MacDataPolicy(Peer, True, False, AllFeatures),
    IwlValue_COEX_HIGH_PRIORITY_ENABLE or IwlValue_PROTECTED_TWT_SUPPORTED);
  Expect(Context, 'data_policy authorized', MacDataPolicy(Peer, True, True, AllFeatures),
    IwlValue_PROTECTED_TWT_SUPPORTED);
  Expect(Context, 'data_policy before association', MacDataPolicy(Empty, False, False, AllFeatures), 0);
  EncodeMacConfig(@Buffer[0], ActionModify, Address, True, 5, True, False, MacDataPolicy(Peer, True, False,
    AllFeatures));
  Expect(Context, 'MAC nic_not_ack_enabled', GetLong(@Buffer[0], IwlAt_iwl_mac_config_cmd_v3_nic_not_ack_enabled), 1);
  Expect(Context, 'MAC assoc_id', GetWord(@Buffer[0], IwlAt_iwl_mac_config_cmd_v3_client_assoc_id), 5);
  Expect(Context, 'MAC data_policy', GetWord(@Buffer[0], IwlAt_iwl_mac_config_cmd_v3_client_data_policy),
    IwlValue_COEX_HIGH_PRIORITY_ENABLE or IwlValue_PROTECTED_TWT_SUPPORTED);

  { MAC_PM_POWER_TABLE: keep-alive max(3 DTIM intervals, 25 s); power
    management only once authorized, with the 100 ms timeouts; in D3
    the WoWLAN 10 ms timeouts and DTIM skipping (900 / (2 * 100) = 4). }
  BuildMacPower(True, False, False, 2, 100, Power);
  EncodeMacPower(@Buffer[0], Power);
  Expect(Context, 'power flags associated', GetWord(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_flags),
    IwlValue_POWER_FLAGS_POWER_SAVE_ENA_MSK);
  Expect(Context, 'keep_alive_seconds', GetWord(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_keep_alive_seconds), 25);
  Expect(Context, 'rx_data_timeout without PM', GetLong(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_rx_data_timeout), 0);
  BuildMacPower(True, True, False, 2, 100, Power);
  EncodeMacPower(@Buffer[0], Power);
  Expect(Context, 'power flags authorized', GetWord(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_flags),
    IwlValue_POWER_FLAGS_POWER_SAVE_ENA_MSK or IwlValue_POWER_FLAGS_POWER_MANAGEMENT_ENA_MSK);
  Expect(Context, 'rx_data_timeout', GetLong(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_rx_data_timeout), 100000);
  Expect(Context, 'tx_data_timeout', GetLong(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_tx_data_timeout), 100000);
  BuildMacPower(True, True, True, 2, 100, Power);
  EncodeMacPower(@Buffer[0], Power);
  Expect(Context, 'power flags in D3', GetWord(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_flags),
    IwlValue_POWER_FLAGS_POWER_SAVE_ENA_MSK or IwlValue_POWER_FLAGS_POWER_MANAGEMENT_ENA_MSK or
    IwlValue_POWER_FLAGS_SKIP_OVER_DTIM_MSK);
  Expect(Context, 'skip_dtim_periods in D3', Buffer[IwlAt_iwl_mac_power_cmd_v2_skip_dtim_periods], 4);
  Expect(Context, 'rx_data_timeout in D3', GetLong(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_rx_data_timeout), 10000);
  BuildMacPower(False, False, False, 2, 100, Power);
  Expect(Context, 'power flags with power save off', Power.Flags, 0);
  { A long DTIM: 3 * 10 * 1000 TU = 30.72 s -> 31 s. }
  Expect(Context, 'keep-alive for DTIM 10 at 1000 TU', KeepAliveSeconds(10, 1000), 31);
end;

{ The same HE access point on 2.4 GHz at 40 MHz: no VHT (iwlwifi has
  none on 2.4 GHz), HT A-MSDU length, ERP protection, 11g rates. }
procedure TestHighEfficiency24;
const
  Context = 'HE AP, 2.4 GHz';
var
  Response, Bss: TElements;
  Source: TPeerSource;
  Peer: TPeerCapabilities;
  Link: TLinkParameters;
  Station: TStationValues;
begin
  FillChar(Response, SizeOf(Response), 0);
  FillChar(Bss, SizeOf(Bss), 0);
  AddHtCapabilities(Response, True);
  AddVhtCapabilities(Response);
  AddHeCapabilities(Response, True);
  AddHeOperation(Response);
  AddWmm(Response);
  AddHtOperation(Bss, 6, 3);
  { ERP: use protection, long preamble only (Barker). }
  Add(Bss, [42, 1, $06]);
  SetupSource(Source, Response, Bss, True, True, True, 40, $0431);
  ParsePeerCapabilities(Source, Radio(True), Peer);
  Check(Peer.HeSupported and not Peer.VhtSupported, Context + ': HE without VHT');
  Expect(Context, 'bandwidth', Peer.Bandwidth, 40);
  { 1-54 Mbps: indices 0-11. }
  CheckTlc(Context + ', authorized', Peer, Radio(True), StationStageAuthorized, HardwareRates($0FFF, True),
    IwlValue_IWL_TLC_MNG_CH_WIDTH_40MHZ, IwlValue_IWL_TLC_MNG_MODE_HE, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK or
    IwlValue_IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK or IwlValue_IWL_TLC_MNG_CFG_FLAGS_HE_DCM_NSS_1_MSK, 0,
    [$0FFF, $00FF, $0FFF, $00FF], 4095);
  { The A-MPDU size from HT (3) plus the HE extension (1). }
  BuildStation(Peer, StationStageAssociated, 5, False, AllFeatures, Station);
  Expect(Context, 'tx_ampdu_max_size', Station.AmpduMaximumSize, 4);
  Expect(Context, 'trig_rnd_alloc without UORA', Ord(Station.TriggerRandomAllocation), 0);
  { Basic 1, 2, 5.5, 11 Mbps; ERP protection with HT mode 3. }
  AssociatedLink(Peer, True, 40, $000F, Link);
  EncodeLinkConfig(@Buffer[0], Link);
  Expect(Context, 'cck_rates', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_cck_rates), $0F);
  Expect(Context, 'ofdm_rates', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_ofdm_rates), $15);
  Expect(Context, 'protection_flags', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_protection_flags),
    IwlValue_LINK_PROT_FLG_TGG_PROTECT or IwlValue_LINK_PROT_FLG_HT_PROT or IwlValue_LINK_PROT_FLG_FAT_PROT);
  Expect(Context, 'cck_short_preamble', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_cck_short_preamble), 0);
  Expect(Context, 'short_slot', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_short_slot), 1);
  Expect(Context, 'flags without MU EDCA', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_flags), 0);
  Expect(Context, 'protected TWT without RSNX', MacDataPolicy(Peer, True, True, AllFeatures), 0);
  { Basic 2 Mbps only: 1 Mbps added below it; 24 Mbps basic only: 6
    and 12 below it. }
  AssociatedLink(Peer, True, 40, $0002, Link);
  Expect(Context, 'CCK ACK rates for basic 2 Mbps', Link.CckRates, $03);
  AssociatedLink(Peer, True, 40, $0100, Link);
  Expect(Context, 'OFDM ACK rates for basic 24 Mbps', Link.OfdmRates, $15);
  AssociatedLink(Peer, True, 40, $0200, Link);
  Expect(Context, 'OFDM ACK rates for basic 36 Mbps', Link.OfdmRates, $35);
end;

{ A VHT access point (no HE) on 5 GHz at 80 MHz. }
procedure TestVeryHighThroughput;
const
  Context = 'VHT AP';
var
  Response, Bss: TElements;
  Source: TPeerSource;
  Peer: TPeerCapabilities;
begin
  FillChar(Response, SizeOf(Response), 0);
  FillChar(Bss, SizeOf(Bss), 0);
  AddHtCapabilities(Response, True);
  AddVhtCapabilities(Response);
  AddWmm(Response);
  SetupSource(Source, Response, Bss, True, True, False, 80, $0011);
  ParsePeerCapabilities(Source, Radio(False), Peer);
  Expect(Context, 'rx_nss', Peer.RxNss, 2);
  Expect(Context, 'bandwidth', Peer.Bandwidth, 80);
  { STBC (VHT RX STBC), LDPC (HT and VHT); short GI 20 and 40 (HT) and
    80 (VHT); MCS 0-9 on both streams; 11454. }
  CheckTlc(Context + ', authorized', Peer, Radio(False), StationStageAuthorized, $0FF0,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_80MHZ, IwlValue_IWL_TLC_MNG_MODE_VHT, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK or
    IwlValue_IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK, $07, [$03FF, 0, $03FF, 0], 11454);
  { At 20 MHz VHT MCS 9 goes. }
  Peer.Bandwidth := 20;
  CheckTlc(Context + ', 20 MHz', Peer, Radio(False), StationStageAuthorized, $0FF0,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_20MHZ, IwlValue_IWL_TLC_MNG_MODE_VHT, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK or
    IwlValue_IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK, $07, [$01FF, 0, $01FF, 0], 11454);
  Peer.Bandwidth := 80;
  { Size: the VHT exponent 7; no HE fields. }
  CheckStation(Context + ', associated', Peer, StationStageAssociated, False, 1, 1, 0, 0, 5, 7, 128, 0);
  CheckPacketExtension(Context, False, False);
end;

{ An HT access point (no VHT, no HE) on 5 GHz at 40 MHz, one stream,
  no WMM in the response but in the beacon. }
procedure TestHighThroughput;
const
  Context = 'HT AP';
var
  Response, Bss: TElements;
  Source: TPeerSource;
  Peer: TPeerCapabilities;
  Link: TLinkParameters;
begin
  FillChar(Response, SizeOf(Response), 0);
  FillChar(Bss, SizeOf(Bss), 0);
  { LDPC off, 3839-byte A-MSDU, MCS 0-7. }
  Add(Response, [45, 26, $6E, $01, $12, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  AddWmm(Bss);
  SetupSource(Source, Response, Bss, True, False, False, 40, $0011);
  ParsePeerCapabilities(Source, Radio(False), Peer);
  Expect(Context, 'rx_nss', Peer.RxNss, 1);
  Expect(Context, 'bandwidth', Peer.Bandwidth, 40);
  { STBC (HT RX STBC), no LDPC; short GI 20 and 40; MCS 0-7, nothing on
    the second stream; 3839. }
  CheckTlc(Context + ', authorized', Peer, Radio(False), StationStageAuthorized, $0FF0,
    IwlValue_IWL_TLC_MNG_CH_WIDTH_40MHZ, IwlValue_IWL_TLC_MNG_MODE_HT, IwlValue_IWL_TLC_MNG_CFG_FLAGS_STBC_MSK,
    $03, [$00FF, 0, 0, 0], 3839);
  { No MIMO; factor 2, density 4; no service period without WMM in the
    response (sta->wme). }
  CheckStation(Context + ', associated', Peer, StationStageAssociated, False, 1, 0, 0, 0, 4, 2, 0, 0);
  { QoS from the beacon's WMM: mac80211's QoS defaults. }
  Check(Peer.Qos and not Peer.Wme, Context + ': QoS from the beacon, no WMM in the response');
  AssociatedLink(Peer, False, 40, $0150, Link);
  EncodeLinkConfig(@Buffer[0], Link);
  CheckAc(Context, 0, 15, 1023, 7, 0);
  CheckAc(Context, 1, 15, 1023, 3, 0);
  CheckAc(Context, 2, 7, 15, 2, 94 * 32);
  CheckAc(Context, 3, 3, 7, 2, 47 * 32);
  Expect(Context, 'flags', GetLong(@Buffer[0], IwlAt_iwl_link_config_cmd_flags), 0);
  Expect(Context, 'htc_trig_based_pkt_ext', Buffer[IwlAt_iwl_link_config_cmd_htc_trig_based_pkt_ext], 0);
end;

{ Without WMM anywhere: mac80211's non-QoS defaults (AIFSN 2, CW 15 or
  31 for 802.11b, 1023), no QoS flag. }
procedure TestLegacy;
var
  Edca: array[0..3] of TEdcaParameters;
  Ac: Integer;
begin
  DefaultEdca(False, False, Edca);
  for Ac := 0 to 3 do
    Check((Edca[Ac].Aifsn = 2) and (Edca[Ac].CwMin = 15) and (Edca[Ac].CwMax = 1023) and (Edca[Ac].Txop = 0),
      'non-QoS default AC ' + IntToStr(Ac));
  DefaultEdca(True, True, Edca);
  Check((Edca[AcVideo].CwMin = 15) and (Edca[AcVideo].CwMax = 31) and (Edca[AcVideo].Txop = 188) and
    (Edca[AcVoice].CwMin = 7) and (Edca[AcVoice].Txop = 102), '802.11b QoS defaults');
end;

{ BEACON_FILTER: the abort follows power management; disabled is all
  zero. BT_CONFIG: SYNC2SCO, high band retention, MPLUT with its
  capability. SESSION_PROTECTION: 900 ms. }
procedure TestOtherCommands;
var
  Index: Integer;
  Zero: Boolean;
begin
  EncodeBeaconFiltering(@Buffer[0], True, True);
  Expect('BEACON_FILTER', 'ba_enable_beacon_abort with PM', GetLong(@Buffer[0],
    IwlAt_iwl_beacon_filter_cmd_ba_enable_beacon_abort), 1);
  EncodeBeaconFiltering(@Buffer[0], True, False);
  Expect('BEACON_FILTER', 'ba_enable_beacon_abort without PM', GetLong(@Buffer[0],
    IwlAt_iwl_beacon_filter_cmd_ba_enable_beacon_abort), 0);
  Expect('BEACON_FILTER', 'bf_enable_beacon_filter', GetLong(@Buffer[0],
    IwlAt_iwl_beacon_filter_cmd_bf_enable_beacon_filter), 1);
  FillChar(Buffer, SizeOf(Buffer), $AA);
  EncodeBeaconFiltering(@Buffer[0], False, True);
  Zero := True;
  for Index := 0 to IwlSize_iwl_beacon_filter_cmd - 1 do
    Zero := Zero and (Buffer[Index] = 0);
  Check(Zero, 'BEACON_FILTER disabled is all zero');
  EncodeBtConfig(@Buffer[0], True);
  Expect('BT_CONFIG', 'enabled_modules', GetLong(@Buffer[0], IwlAt_iwl_bt_coex_cmd_enabled_modules),
    IwlValue_BT_COEX_MPLUT_ENABLED or IwlValue_BT_COEX_SYNC2SCO_ENABLED or IwlValue_BT_COEX_HIGH_BAND_RET);
  Expect('SESSION_PROTECTION', 'the association''s 900 ms in TU', SessionProtectionAssociationTu, 900000 div 1024);
  EncodeSessionProtection(@Buffer[0], ActionAdd, SessionProtectionAssociationTu);
  Expect('SESSION_PROTECTION', 'repetition_count', Buffer[IwlAt_iwl_session_prot_cmd_repetition_count], 0);
end;

{ SEC_KEY flags (iwl_mvm_get_sec_flags): the cipher, KEY_SIZE for the
  256-bit GCMP suites, MCAST for group keys, MFP for an IGTK or a
  pairwise key of a PMF connection. }
procedure TestKeyFlags;

  function Flags(Cipher: LongWord; Multicast: Boolean; KeyLength: Integer; Pmf: Boolean; KeyId: LongWord = 0): LongWord;
  var
    Key: array[0..31] of Byte;
  begin
    FillChar(Key, SizeOf(Key), $11);
    EncodeSecurityKey(@Buffer[0], 1, KeyId, Cipher, Multicast, @Key[0], KeyLength, 0, Pmf);
    Result := GetLong(@Buffer[0], IwlAt_iwl_sec_key_cmd_u_add_key_flags);
  end;

begin
  Expect('SEC_KEY', 'CCMP pairwise', Flags(4, False, 16, False), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP);
  Expect('SEC_KEY', 'CCMP pairwise with PMF', Flags(4, False, 16, True), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MFP);
  Expect('SEC_KEY', 'CCMP group', Flags(4, True, 16, False), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY);
  Expect('SEC_KEY', 'BIP-CMAC (IGTK)', Flags(6, True, 16, False, 4), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY or IwlValue_IWL_SEC_KEY_FLAG_MFP);
  Expect('SEC_KEY', 'GCMP-256 pairwise', Flags(9, False, 32, False), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_GCMP or
    IwlValue_IWL_SEC_KEY_FLAG_KEY_SIZE);
  Expect('SEC_KEY', 'TKIP group', Flags(2, True, 32, False), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_TKIP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY);
  Expect('SEC_KEY', 'WEP-104', Flags(5, True, 13, False), IwlValue_IWL_SEC_KEY_FLAG_CIPHER_WEP or
    IwlValue_IWL_SEC_KEY_FLAG_KEY_SIZE or IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY);
end;

procedure TestIntelStationValues;
begin
  TestKeyFlags;
  TestHighEfficiency5;
  TestHighEfficiency24;
  TestVeryHighThroughput;
  TestHighThroughput;
  TestLegacy;
  TestOtherCommands;
end;

end.
