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
  The values iwlmvm puts in a station's commands, from the access point
  as mac80211 keeps it (IntelWireless.PeerCapabilities) and the state
  of the station:
    TLC_MNG_CONFIG: mvm/rs-fw.c iwl_mvm_rs_fw_rate_init (the flags of
      rs_fw_get_config_flags, the rates of rs_fw_set_supp_rates,
      rs_fw_he_set_enabled_rates and rs_fw_vht_set_enabled_rates, the
      short GI widths, rs_fw_get_max_amsdu_len; the width stays 20 MHz
      until the station is authorized);
    STA_CONFIG: mvm/mld-sta.c iwl_mvm_mld_cfg_sta (MFP until
      authorized, MIMO from the peer's streams, the A-MPDU spacing and
      size of sta.c iwl_mvm_get_sta_ampdu_dens, the PPE thresholds of
      mac80211.c iwl_mvm_set_sta_pkt_ext, the HTC flags);
    LINK_CONFIG: mac-ctxt.c iwl_mvm_ack_rates,
      iwl_mvm_set_fw_protection_flags and iwl_mvm_set_fw_qos_params,
      link.c iwl_mvm_link_changed's HE part (MU EDCA, UORA, the trigger
      padding, the RTS threshold, UL MU data disable);
    MAC_CONFIG: mld-mac.c's data policy;
    MAC_PM_POWER_TABLE: power.c iwl_mvm_power_build_cmd.
  Pure.
}
unit IntelWireless.StationValues;

{$mode objfpc}

interface

uses
  IntelWireless.Commands,
  IntelWireless.PeerCapabilities;

type
  { mac80211's station states the driver sees (sta_state). }
  TStationStage = (StationStageAdded, StationStageAssociated, StationStageAuthorized);

  { The firmware capabilities the values depend on. }
  TStationFeatures = record
    { IWL_UCODE_TLV_CAPA_CSUM_SUPPORT: max_mpdu_len in the TLC. }
    ChecksumOffload: Boolean;
    { IWL_UCODE_TLV_CAPA_STA_EXP_MFP_SUPPORT. }
    ExpectManagementProtection: Boolean;
    { IWL_UCODE_TLV_CAPA_COEX_HIGH_PRIO. }
    CoexHighPriority: Boolean;
    { IWL_UCODE_TLV_CAPA_PROTECTED_TWT. }
    ProtectedTwt: Boolean;
  end;

const
  TlcFlagStbc = $0001;
  TlcFlagLdpc = $0002;
  TlcFlagHeStbc160 = $0004;
  TlcFlagHeDcmNss1 = $0008;
  HtcSupport = $01;
  HtcLinkAdaptationUnsolicited = $04;
  HtcLinkAdaptationBoth = $06;
  HtcBsrSupport = $10;
  HtcOmiSupport = $20;
  HtcBqrSupport = $40;
  PacketExtensionNone = 7;
  PacketExtensionBpsk = 0;
  LinkProtectionTgg = $01;
  LinkProtectionHt = $02;
  LinkProtectionFat = $04;
  LinkFlagMuEdca = $02;
  DataPolicyProtectedTwt = $0008;
  DataPolicyCoexHighPriority = $0020;
  PowerFlagSave = $0001;
  PowerFlagManagement = $0002;
  PowerFlagSkipOverDtim = $0004;
  { iwl_mvm defaults (constants.h). }
  PowerDataTimeoutMicroseconds = 100000;
  PowerWowlanDataTimeoutMicroseconds = 10000;
  PowerKeepAliveMinimumSeconds = 25;
  { MSEC_TO_TU(900): the association's session protection. }
  SessionProtectionAssociationTu = 878;

{ The band's rate bits (the order of TWirelessBand.Rates: 1, 2, 5.5,
  11, 6 ... 54 Mbps on 2.4 GHz, 6 ... 54 elsewhere) as the firmware's
  rate indices (IWL_RATE_1M_INDEX 0 ... IWL_RATE_54M_INDEX 11). }
function HardwareRates(BandRates: LongWord; TwoGigahertz: Boolean): Word;
{ The ACK rates (iwl_mvm_ack_rates) from the basic rates' indices. }
procedure AckRates(BasicHardwareRates: Word; out CckRates, OfdmRates: LongWord);

procedure BuildTlc(const Peer: TPeerCapabilities; const Own: TOwnRadio; Stage: TStationStage;
  NonHtRates: Word; const Features: TStationFeatures; out Tlc: TTlcValues);
procedure BuildStation(const Peer: TPeerCapabilities; Stage: TStationStage; AssociationId: Word;
  ManagementProtection: Boolean; const Features: TStationFeatures; out Station: TStationValues);
{ The PPE thresholds as the firmware wants them (iwl_he_pkt_ext_v2). }
procedure BuildPacketExtension(const Peer: TPeerCapabilities; out Extension: array of Byte);
function HtcFlags(const Peer: TPeerCapabilities): LongWord;

{ LINK_CONFIG: protection, the ACs, and the HE part. }
function ProtectionFlags(const Peer: TPeerCapabilities; Width: Word): LongWord;
procedure BuildLinkHe(const Peer: TPeerCapabilities; var Link: TLinkParameters);

{ MAC_CONFIG's client data policy. }
function MacDataPolicy(const Peer: TPeerCapabilities; Associated, Authorized: Boolean;
  const Features: TStationFeatures): Word;

{ MAC_PM_POWER_TABLE: the keep-alive (at least 3 DTIM intervals, 25 s
  at least); power management once the station is authorized and power
  save is wanted; in D3 the WoWLAN timeouts and skip-over-DTIM. }
function KeepAliveSeconds(DtimPeriod, BeaconInterval: LongWord): Word;
procedure BuildMacPower(DevicePowerSave, PowerManagement, Suspended: Boolean; DtimPeriod, BeaconInterval: LongWord;
  out Power: TMacPowerValues);

implementation

uses
  IntelWireless.Bytes;

function HardwareRates(BandRates: LongWord; TwoGigahertz: Boolean): Word;
begin
  if TwoGigahertz then
    Result := Word(BandRates and $0FFF)
  else
    Result := Word((BandRates and $FF) shl 4);
end;

procedure AckRates(BasicHardwareRates: Word; out CckRates, OfdmRates: LongWord);
var
  Index, LowestOfdm, LowestCck: Integer;
  Cck, Ofdm: LongWord;
begin
  Cck := 0;
  Ofdm := 0;
  LowestOfdm := 100;
  LowestCck := 100;
  for Index := 0 to 11 do
    if (BasicHardwareRates and (1 shl Index)) <> 0 then
    begin
      if Index >= 4 then
      begin
        Ofdm := Ofdm or (LongWord(1) shl (Index - 4));
        if Index < LowestOfdm then
          LowestOfdm := Index;
      end
      else
      begin
        Cck := Cck or (LongWord(1) shl Index);
        if Index < LowestCck then
          LowestCck := Index;
      end;
    end;
  { The mandatory rates below the lowest basic one: 24 and 12 Mbps
    (indices 8, 6), 6 Mbps always; 11, 5.5, 2 Mbps (3, 2, 1), 1 Mbps
    always. }
  if 8 < LowestOfdm then
    Ofdm := Ofdm or (1 shl 4);
  if 6 < LowestOfdm then
    Ofdm := Ofdm or (1 shl 2);
  Ofdm := Ofdm or 1;
  if 3 < LowestCck then
    Cck := Cck or (1 shl 3);
  if 2 < LowestCck then
    Cck := Cck or (1 shl 2);
  if 1 < LowestCck then
    Cck := Cck or (1 shl 1);
  Cck := Cck or 1;
  CckRates := Cck;
  OfdmRates := Ofdm;
end;

function TlcWidthOf(Megahertz: Word): Byte;
begin
  case Megahertz of
    40: Result := TlcWidth40;
    80: Result := TlcWidth80;
    160: Result := TlcWidth160;
  else
    Result := TlcWidth20;
  end;
end;

{ rs_fw_he_ieee80211_mcs_to_rs_mcs. }
function HeRates(Support: Word): Word;
begin
  case Support of
    0: Result := $00FF;
    1: Result := $03FF;
    2: Result := $0FFF;
  else
    Result := 0;
  end;
end;

{ One stream of rs_fw_he_set_enabled_rates: the peer's RX against our TX. }
function HeStreamRates(PeerMap, OwnMap: Word; Stream: Integer): Word;
var
  Peer, Ours: Word;
begin
  Peer := (PeerMap shr (2 * Stream)) and 3;
  Ours := (OwnMap shr (2 * Stream)) and 3;
  if (Peer = 3) or (Ours = 3) then
    Exit(0);
  if Peer > Ours then
    Peer := Ours;
  Result := HeRates(Peer);
end;

procedure BuildTlc(const Peer: TPeerCapabilities; const Own: TOwnRadio; Stage: TStationStage;
  NonHtRates: Word; const Features: TStationFeatures; out Tlc: TTlcValues);
var
  Stream, Streams, Highest: Integer;
  OwnMap, Rates: Word;
begin
  FillChar(Tlc, SizeOf(Tlc), 0);
  if Stage = StationStageAuthorized then
    Tlc.MaximumWidth := TlcWidthOf(Peer.Bandwidth)
  else
    Tlc.MaximumWidth := TlcWidth20;
  { Flags: STBC with two TX antennas when the peer receives it, LDPC
    when it decodes it, DCM for one stream when it receives DCM (we
    send DCM BPSK). }
  if AntennaCount(Own.TxChains) > 1 then
    if (Peer.HeSupported and ((Peer.HePhy[2] and $08) <> 0)) or
      ((Peer.VhtCapability and VhtCapRxStbcMask) <> 0) or ((Peer.HtCapability and HtCapRxStbc) <> 0) then
      Tlc.Flags := Tlc.Flags or TlcFlagStbc;
  if ((Peer.HtCapability and HtCapLdpc) <> 0) or
    (Peer.VhtSupported and ((Peer.VhtCapability and VhtCapRxLdpc) <> 0)) or
    (Peer.HeSupported and ((Peer.HePhy[1] and $20) <> 0)) then
    Tlc.Flags := Tlc.Flags or TlcFlagLdpc;
  if Peer.HeSupported and ((Peer.HePhy[3] and $18) <> 0) then
    Tlc.Flags := Tlc.Flags or TlcFlagHeDcmNss1;
  Tlc.Chains := Own.TxChains and 3;
  { rs_fw_sgi_cw_support: none with HE. }
  if not Peer.HeSupported then
  begin
    if (Peer.HtCapability and HtCapShortGi20) <> 0 then
      Tlc.ShortGuardWidths := Tlc.ShortGuardWidths or (1 shl TlcWidth20);
    if (Peer.HtCapability and HtCapShortGi40) <> 0 then
      Tlc.ShortGuardWidths := Tlc.ShortGuardWidths or (1 shl TlcWidth40);
    if (Peer.VhtCapability and VhtCapShortGi80) <> 0 then
      Tlc.ShortGuardWidths := Tlc.ShortGuardWidths or (1 shl TlcWidth80);
    if (Peer.VhtCapability and VhtCapShortGi160) <> 0 then
      Tlc.ShortGuardWidths := Tlc.ShortGuardWidths or (1 shl TlcWidth160);
  end;
  Tlc.NonHtRates := NonHtRates;
  Tlc.Mode := TlcModeNonHt;
  Streams := Peer.RxNss;
  if Streams > 2 then
    Streams := 2;
  if Peer.HeSupported then
  begin
    Tlc.Mode := TlcModeHe;
    OwnMap := OwnHeMcsMap(Own);
    for Stream := 0 to Streams - 1 do
    begin
      Tlc.HtRates[Stream, 0] := HeStreamRates(Peer.HeRxMcs80, OwnMap, Stream);
      Tlc.HtRates[Stream, 1] := HeStreamRates(Peer.HeRxMcs160, OwnMap, Stream);
    end;
  end
  else if Peer.VhtSupported then
  begin
    Tlc.Mode := TlcModeVht;
    for Stream := 0 to Streams - 1 do
    begin
      case (Peer.VhtRxMcsMap shr (2 * Stream)) and 3 of
        0: Highest := 7;
        1: Highest := 8;
        2: Highest := 9;
      else
        Highest := 0;
      end;
      if Highest = 0 then
        Continue;
      Rates := (Word(1) shl (Highest + 1)) - 1;
      if Peer.Bandwidth <= 20 then
        Rates := Rates and not (1 shl 9);
      Tlc.HtRates[Stream, 0] := Rates;
      if Peer.Bandwidth = 160 then
        Tlc.HtRates[Stream, 1] := Rates;
    end;
  end
  else if Peer.HtSupported then
  begin
    Tlc.Mode := TlcModeHt;
    Tlc.HtRates[0, 0] := Peer.HtRxMask[0];
    Tlc.HtRates[1, 0] := Peer.HtRxMask[1];
  end;
  { rs_fw_get_max_amsdu_len. }
  if Features.ChecksumOffload then
  begin
    if Peer.VhtSupported then
      case Peer.VhtCapability and VhtCapMaxMpduMask of
        2: Tlc.MaximumMpdu := 11454;
        1: Tlc.MaximumMpdu := 7991;
      else
        Tlc.MaximumMpdu := 3895;
      end
    else if Peer.HtSupported then
    begin
      if (Peer.HtCapability and HtCapMaxAmsdu) <> 0 then
        Tlc.MaximumMpdu := 4095
      else
        Tlc.MaximumMpdu := 3839;
    end;
  end;
end;

{ iwl_mvm_he_get_ppe_val: three bits at a bit position. }
function PpeValue(const Ppe: array of Byte; Position: Integer): Byte;
var
  Index, Bit: Integer;
  Value: Word;
begin
  Index := Position div 8;
  Bit := Position mod 8;
  Value := Ppe[Index];
  if Index + 1 <= High(Ppe) then
    Value := Value or (Word(Ppe[Index + 1]) shl 8);
  Result := (Value shr Bit) and 7;
end;

procedure BuildPacketExtension(const Peer: TPeerCapabilities; out Extension: array of Byte);
var
  Stream, Width, Streams, Position: Integer;
  RuMask, LowThreshold, HighThreshold, Padding: Byte;
begin
  for Position := 0 to System.High(Extension) do
    Extension[Position] := PacketExtensionNone;
  if not Peer.HeSupported or (System.High(Extension) < 19) then
    Exit;
  if (Peer.HePhy[6] and HePhy6PpePresent) <> 0 then
  begin
    { [stream][width][low, high]; no inheritance for HE. }
    Streams := (Peer.HePpe[0] and 7) + 1;
    if Streams > 2 then
      Streams := 2;
    RuMask := (Peer.HePpe[0] shr 3) and $0F;
    Position := 7;
    for Stream := 0 to Streams - 1 do
      for Width := 0 to 4 do
      begin
        if (RuMask and (1 shl Width)) = 0 then
          Continue;
        HighThreshold := PpeValue(Peer.HePpe, Position);
        Inc(Position, 3);
        LowThreshold := PpeValue(Peer.HePpe, Position);
        Inc(Position, 3);
        Extension[Stream * 10 + Width * 2] := LowThreshold;
        Extension[Stream * 10 + Width * 2 + 1] := HighThreshold;
      end;
  end
  else
  begin
    { The nominal packet padding: 0 us none, 8 us BPSK low, 16 us BPSK
      high; reserved leaves "none". }
    Padding := (Peer.HePhy[9] shr 6) and 3;
    if Padding = 3 then
      Exit;
    case Padding of
      1:
        begin
          LowThreshold := PacketExtensionBpsk;
          HighThreshold := PacketExtensionNone;
        end;
      2:
        begin
          LowThreshold := PacketExtensionNone;
          HighThreshold := PacketExtensionBpsk;
        end;
    else
      begin
        LowThreshold := PacketExtensionNone;
        HighThreshold := PacketExtensionNone;
      end;
    end;
    for Position := 0 to 9 do
    begin
      Extension[Position * 2] := LowThreshold;
      Extension[Position * 2 + 1] := HighThreshold;
    end;
  end;
end;

function HtcFlags(const Peer: TPeerCapabilities): LongWord;
var
  Adaptation: Byte;
begin
  Result := 0;
  if not Peer.HeSupported then
    Exit;
  if (Peer.HeMac[0] and $01) <> 0 then
    Result := Result or HtcSupport;
  if ((Peer.HeMac[1] and $80) <> 0) or ((Peer.HeMac[2] and $01) <> 0) then
  begin
    Adaptation := ((Peer.HeMac[2] and $01) shl 1) + ((Peer.HeMac[1] and $80) shr 7);
    if Adaptation = 2 then
      Result := Result or HtcLinkAdaptationUnsolicited
    else if Adaptation = 3 then
      Result := Result or HtcLinkAdaptationBoth;
  end;
  if (Peer.HeMac[2] and $08) <> 0 then
    Result := Result or HtcBsrSupport;
  if (Peer.HeMac[3] and $02) <> 0 then
    Result := Result or HtcOmiSupport;
  if (Peer.HeMac[4] and $04) <> 0 then
    Result := Result or HtcBqrSupport;
end;

procedure BuildStation(const Peer: TPeerCapabilities; Stage: TStationStage; AssociationId: Word;
  ManagementProtection: Boolean; const Features: TStationFeatures; out Station: TStationValues);
var
  Size: LongWord;
begin
  FillChar(Station, SizeOf(Station), 0);
  if Stage <> StationStageAdded then
    Station.AssociationId := AssociationId;
  Station.ManagementProtection := Features.ExpectManagementProtection and
    (ManagementProtection or (Stage <> StationStageAuthorized));
  Station.Mimo := Peer.RxNss >= 2;
  { iwl_mvm_get_sta_ampdu_dens. }
  Size := 0;
  if Peer.HtSupported then
  begin
    Size := Peer.AmpduFactor;
    Station.AmpduSpacing := Peer.AmpduDensity;
  end;
  if Peer.VhtSupported then
    Size := (Peer.VhtCapability and VhtCapMaxAmpduMask) shr VhtCapMaxAmpduShift;
  if Peer.HeSupported then
    Inc(Size, (Peer.HeMac[3] shr 3) and 3);
  if Size > 9 then
    Size := 9;
  Station.AmpduMaximumSize := Size;
  if Peer.Wme then
    Station.ServicePeriodLength := 128;
  if Peer.HeSupported then
  begin
    Station.TriggerRandomAllocation := Peer.UoraPresent;
    BuildPacketExtension(Peer, Station.PacketExtension);
    Station.HtcFlags := HtcFlags(Peer);
    Station.AckEnabled := (Peer.HeMac[2] and $80) <> 0;
  end;
end;

function ProtectionFlags(const Peer: TPeerCapabilities; Width: Word): LongWord;
begin
  Result := 0;
  if Peer.UseCtsProtection then
    Result := Result or LinkProtectionTgg;
  case Peer.HtOperationMode and 3 of
    1, 3: Result := Result or LinkProtectionHt or LinkProtectionFat;
    2:
      if Width > 20 then
        Result := Result or LinkProtectionHt or LinkProtectionFat;
  end;
end;

procedure BuildLinkHe(const Peer: TPeerCapabilities; var Link: TLinkParameters);
var
  Ac: Integer;
begin
  { he_oper_params: default PE duration in bits 0-2, the TXOP RTS
    threshold in bits 4-13. }
  Link.HtcTriggerPacketExtension := Peer.HeOperationParameters and 7;
  Link.FrameTimeRtsThreshold := (Peer.HeOperationParameters shr 4) and $3FF;
  if Peer.UoraPresent then
  begin
    Link.RandomAllocationEcwMin := Peer.UoraOcwRange and 7;
    Link.RandomAllocationEcwMax := (Peer.UoraOcwRange shr 3) and 7;
  end;
  { OM control UL MU data disable RX (MAC capabilities byte 5 bit 6). }
  if Peer.HeSupported and ((Peer.HeMac[5] and $40) <> 0) then
    Link.UlMuDataDisable := 1;
  if Peer.MuEdca then
  begin
    for Ac := 0 to 3 do
    begin
      Link.TriggerBased[Ac].CwMin := Peer.MuEdcaRecords[Ac].EcwMinMax and $0F;
      Link.TriggerBased[Ac].CwMax := (Peer.MuEdcaRecords[Ac].EcwMinMax and $F0) shr 4;
      Link.TriggerBased[Ac].Aifsn := Peer.MuEdcaRecords[Ac].Aifsn and $0F;
      Link.TriggerBased[Ac].MuTime := Peer.MuEdcaRecords[Ac].Timer;
    end;
    Link.Flags := Link.Flags or LinkFlagMuEdca;
    Link.FlagsMask := Link.FlagsMask or LinkFlagMuEdca;
  end;
end;

function MacDataPolicy(const Peer: TPeerCapabilities; Associated, Authorized: Boolean;
  const Features: TStationFeatures): Word;
begin
  Result := 0;
  if Associated and not Authorized and Features.CoexHighPriority then
    Result := Result or DataPolicyCoexHighPriority;
  { TWT: we do not request it (no TWT requester bit), nor broadcast TWT;
    protected TWT with the AP's RSNX bit. }
  if Peer.HeSupported and Peer.ProtectedTwt and Features.ProtectedTwt then
    Result := Result or DataPolicyProtectedTwt;
end;

function KeepAliveSeconds(DtimPeriod, BeaconInterval: LongWord): Word;
var
  Microseconds: QWord;
  Seconds: QWord;
begin
  Microseconds := QWord(3) * DtimPeriod * BeaconInterval * 1024;
  Seconds := (Microseconds + 999999) div 1000000;
  if Seconds < PowerKeepAliveMinimumSeconds then
    Seconds := PowerKeepAliveMinimumSeconds;
  if Seconds > $FFFF then
    Seconds := $FFFF;
  Result := Word(Seconds);
end;

procedure BuildMacPower(DevicePowerSave, PowerManagement, Suspended: Boolean; DtimPeriod, BeaconInterval: LongWord;
  out Power: TMacPowerValues);
var
  Dtim, Skip: LongWord;
begin
  FillChar(Power, SizeOf(Power), 0);
  Power.KeepAliveSeconds := KeepAliveSeconds(DtimPeriod, BeaconInterval);
  if not DevicePowerSave then
    Exit;
  Power.Flags := PowerFlagSave;
  if not PowerManagement then
    Exit;
  Power.Flags := Power.Flags or PowerFlagManagement;
  if Suspended then
  begin
    Power.RxDataTimeout := PowerWowlanDataTimeoutMicroseconds;
    Power.TxDataTimeout := PowerWowlanDataTimeoutMicroseconds;
    { Skip DTIMs up to 900 TU (DTIM periods under 10). }
    Dtim := DtimPeriod;
    if Dtim = 0 then
      Dtim := 1;
    if (Dtim < 10) and (BeaconInterval > 0) then
    begin
      Skip := 900 div (Dtim * BeaconInterval);
      if Skip < 1 then
        Skip := 1;
      if Skip > 255 then
        Skip := 255;
      Power.SkipDtimPeriods := Skip;
      Power.Flags := Power.Flags or PowerFlagSkipOverDtim;
    end;
  end
  else
  begin
    Power.RxDataTimeout := PowerDataTimeoutMicroseconds;
    Power.TxDataTimeout := PowerDataTimeoutMicroseconds;
  end;
end;

end.
