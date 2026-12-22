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
  The firmware's host commands and notifications (fw/api/*.h) as the
  driver sends them: the identifiers (a group and an opcode), and
  encoders that lay each command out byte for byte as iwlwifi's packed
  structures do, for the versions the AX210 family's firmware (API 89)
  lists in its command-version table:

    INIT_EXTENDED_CFG, NVM_ACCESS_COMPLETE, NVM_GET_INFO,
    TX_ANT_CONFIGURATION, SOC_CONFIGURATION (v2), BT_CONFIG,
    POWER_TABLE (device), MCC_UPDATE, SCAN_CFG (v5), SCAN_REQ_UMAC (v17),
    SCAN_ABORT_UMAC, PHY_CONTEXT (v4), MAC_CONFIG (v2), LINK_CONFIG,
    STA_CONFIG (v1), STA_REMOVE, SESSION_PROTECTION (v2),
    SCD_QUEUE_CONFIG (v3), SEC_KEY (v1), TLC_MNG_CONFIG (v4),
    BEACON_FILTERING, MAC_PM_POWER_TABLE.

  The station side uses the firmware's MLD interface (MAC, link and
  station configuration, SEC_KEY), as Linux's iwlmvm does with firmware
  that has the MLD capability (bit 110). Pure: the host test checks the
  sizes and fields against the structures.
}
unit IntelWireless.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.PeerCapabilities;

const
  GroupLegacy = $0;
  GroupLong = $1;
  GroupSystem = $2;
  GroupMacConfiguration = $3;
  GroupPhyOperations = $4;
  GroupDataPath = $5;
  GroupScan = $6;
  GroupRegulatory = $C;
  GroupDebug = $F;

  { Legacy group (sent in the long group, as the firmware lists them). }
  CommandAlive = $01;
  CommandError = $02;
  CommandEcho = $03;
  CommandInitComplete = $04;
  CommandPhyContext = $08;
  CommandScanConfig = $0C;
  CommandScanRequest = $0D;
  CommandScanAbort = $0E;
  CommandScanComplete = $0F;
  CommandTransmit = $1C;
  CommandTransmitPathFlush = $1E;
  CommandPowerTable = $77;
  CommandTxAntennaConfiguration = $98;
  CommandBtConfig = $9B;
  CommandMissedBeacons = $A2;
  CommandMacPowerTable = $A9;
  CommandScanStart = $B2;
  CommandScanIterationComplete = $B5;
  CommandRxMpdu = $C1;
  CommandBarFrameRelease = $C2;
  CommandFrameRelease = $C3;
  CommandBaNotification = $C5;
  CommandMccUpdate = $C8;
  CommandMccChubUpdate = $C9;
  CommandBeaconFiltering = $D2;
  CommandDtsMeasurement = $DD;
  CommandDebugLog = $F7;
  CommandCtKill = $A4;
  CommandReduceTxPower = $9F;
  { System group. }
  CommandSocConfiguration = $01;
  CommandInitExtendedConfig = $03;
  { MAC configuration group. }
  CommandSessionProtection = $05;
  CommandMacConfig = $08;
  CommandLinkConfig = $09;
  CommandStaConfig = $0A;
  CommandStaRemove = $0C;
  CommandMissedBeaconsMld = $F6;
  CommandSessionProtectionNotification = $FB;
  { PHY operations group. }
  CommandPerChainLimitOffset = $05;
  CommandPerPlatformAntennaGain = $07;
  { Data path group. }
  CommandTlcConfig = $0F;
  CommandRxBaidAllocation = $16;
  CommandScdQueueConfig = $17;
  { DQA_ENABLE_CMD (iwl_dqa_enable_cmd: the command queue, 0). }
  CommandDqaEnable = $00;
  CommandSecurityKey = $18;
  { Regulatory and NVM group. }
  CommandNvmAccessComplete = $00;
  CommandLariConfigChange = $01;
  CommandNvmGetInfo = $02;
  CommandTasConfig = $03;
  CommandPnvmInitComplete = $FE;

  ActionAdd = 1;
  ActionModify = 2;
  ActionRemove = 3;
  InvalidContext = $FFFFFFFF;

  { The firmware's band numbers (PHY_BAND_*, fw/api/phy-ctxt.h): 5 GHz
    is 0, 2.4 GHz is 1. }
  PhyBand5 = 0;
  PhyBand24 = 1;
  PhyBand6 = 2;

  MacTypeBssStation = 5;

  { Our single MAC, link, PHY context and the access point's station. }
  OurMacId = 0;
  OurLinkId = 0;
  OurPhyId = 0;
  AccessPointStationId = 0;

  MaximumCommandBytes = 3072;

type
  TCommandBuffer = array[0..MaximumCommandBytes - 1] of Byte;

  TScanChannel = record
    Channel: Byte;
    Band: Byte;
    Passive: Boolean;
    { A 6 GHz scan (TScanParameters.SixGhz): the channel's flags as
      iwl_mvm_umac_scan_cfg_channels_v7_6g makes them (BSSID bitmap,
      short SSID bitmap << 16, IWL_UHB_CHAN_CFG_FLAG_*), and the
      strongest PSD the reduced neighbour reports gave (-128: none). }
    SixGhzFlags: LongWord;
    Psd: ShortInt;
  end;

  TScanParameters = record
    { SCAN_REQ_UMAC's version (14-17 share the layout; 0 means 17). }
    Version: Integer;
    Uid: LongWord;
    Associated: Boolean;
    { A channel is in use (a station joined or an access point up):
      iwlwifi's scan type WILD (max_out_time 120, suspend_time 30 on the
      first LMAC), else UNASSOC (0, 0). }
    ChannelInUse: Boolean;
    AdaptiveDwell: Boolean;
    { The 6 GHz part of a scan, made as cfg80211 and iwlwifi make it: the
      preferred scanning channels and the channels where reduced
      neighbour reports put access points, probed by BSSID and short
      SSID (IntelWireless.ScanPlanning). }
    SixGhz: Boolean;
    { No 6 GHz channel is allowed yet: the firmware listens on 6 GHz to
      learn whether it may (IWL_UMAC_SCAN_GEN_FLAGS_V2_6GHZ_PASSIVE_SCAN). }
    PassiveSixGhzScan: Boolean;
    DontToggleAntenna: Boolean;
    { iwl_scan_channel_params_v7.flags. }
    ChannelParameterFlags: Byte;
    ChannelCount: Integer;
    Channels: array[0..66] of TScanChannel;
    SsidCount: Integer;
    SsidLengths: array[0..19] of Byte;
    Ssids: array[0..19, 0..31] of Char;
    { The probe request template: the 802.11 header (24 bytes), the band
      rates for 2.4 GHz, 5 GHz and 6 GHz, and common elements. }
    ProbeHeader: array[0..23] of Byte;
    BandData: array[0..2, 0..15] of Byte;
    BandDataLength: array[0..2] of Integer;
    CommonData: array[0..255] of Byte;
    CommonDataLength: Integer;
    BssidCount: Integer;
    Bssids: array[0..15, 0..5] of Byte;
    ShortSsidCount: Integer;
    ShortSsids: array[0..7] of LongWord;
    { The 6 GHz part: the SSIDs of the request (with the broadcast one)
      and whether one has a name, for the general flags and the
      adaptive dwell budget (its own SSID list is the short SSIDs'). }
    RequestSsidCount: Integer;
    RequestNamed: Boolean;
  end;

  { iwl_he_backoff_conf: an AC's trigger-based (MU EDCA) access. }
  TTriggerBackoff = record
    CwMin: Word;
    CwMax: Word;
    Aifsn: Word;
    MuTime: Word;
  end;

  TLinkParameters = record
    Action: LongWord;
    Active: Boolean;
    PhyAttached: Boolean;
    Address: array[0..5] of Byte;
    ModifyMask: LongWord;
    CckRates: LongWord;
    OfdmRates: LongWord;
    ShortPreamble: Boolean;
    ShortSlot: Boolean;
    Qos: Boolean;
    Ht: Boolean;
    BeaconInterval: LongWord;
    DtimInterval: LongWord;
    BssColor: Byte;
    { iwl_link_ctx_flags (LINK_FLG_BSS_COLOR_DIS ...) and, before
      version 6, the mask of those that changed. }
    Flags: LongWord;
    FlagsMask: LongWord;
    { The ACs (firmware order BK, BE, VI, VO); without EdcaValid the
      QoS defaults. }
    EdcaValid: Boolean;
    Edca: array[0..3] of TEdcaParameters;
    { LINK_PROT_FLG_*. }
    ProtectionFlags: LongWord;
    { The HE part (iwl_mvm_link_changed with HE, associated). }
    HtcTriggerPacketExtension: Byte;
    RandomAllocationEcwMin: Byte;
    RandomAllocationEcwMax: Byte;
    UlMuDataDisable: Byte;
    TriggerBased: array[0..3] of TTriggerBackoff;
    FrameTimeRtsThreshold: Word;
  end;

  { TLC_MNG_CONFIG's values (iwl_tlc_config_cmd_v4, without the
    station id): ht_rates[stream][0] for up to 80 MHz, [stream][1] for
    160 MHz. }
  TTlcValues = record
    MaximumWidth: Byte;
    Mode: Byte;
    Chains: Byte;
    ShortGuardWidths: Byte;
    Flags: Word;
    NonHtRates: Word;
    HtRates: array[0..1, 0..1] of Word;
    MaximumMpdu: Word;
    MaximumTxop: Word;
  end;

  { STA_CONFIG's values for the access point's station
    (iwl_sta_cfg_cmd_v1). }
  TStationValues = record
    AssociationId: Word;
    ManagementProtection: Boolean;
    Mimo: Boolean;
    MimoProtection: Boolean;
    AckEnabled: Boolean;
    TriggerRandomAllocation: Boolean;
    AmpduSpacing: Byte;
    AmpduMaximumSize: Byte;
    ServicePeriodLength: Word;
    UapsdAcs: Byte;
    { pkt_ext_qam_th[2][5][2]. }
    PacketExtension: array[0..19] of Byte;
    HtcFlags: LongWord;
  end;

  { MAC_PM_POWER_TABLE's values (iwl_mac_power_cmd_v2). }
  TMacPowerValues = record
    Flags: Word;
    KeepAliveSeconds: Word;
    RxDataTimeout: LongWord;
    TxDataTimeout: LongWord;
    LprxRssiThreshold: Byte;
    SkipDtimPeriods: Byte;
  end;

  TMccResponse = record
    Status: LongWord;
    Mcc: Word;
    Country: array[0..1] of Char;
    Capabilities: LongWord;
    GeoInformation: Word;
    Source: Byte;
    ChannelCount: LongWord;
    { The channels' flags (NVM channel order, 32 bits each), in Data. }
    Channels: PByte;
  end;

const
  MccSourceOldFirmware = 0;
  MccSourceBios = 2;
  MccSourceWifi = 5;
  MccSourceGetCurrent = $10;
  MccResponseNewProfile = 0;
  MccResponseSameProfile = 1;

procedure PutLong(Buffer: PByte; Offset: Integer; Value: LongWord);
procedure PutWord(Buffer: PByte; Offset: Integer; Value: Word);
procedure PutQuad(Buffer: PByte; Offset: Integer; Value: QWord);
function GetLong(Buffer: PByte; Offset: Integer): LongWord;
function GetWord(Buffer: PByte; Offset: Integer): Word;

function EncodeInitExtendedConfig(Buffer: PByte): Integer;
function EncodeZeroLong(Buffer: PByte): Integer;
function EncodeTxAntennaConfiguration(Buffer: PByte; Antennas: LongWord): Integer;
function EncodeSocConfiguration(Buffer: PByte; Discrete, LowLatency: Boolean; LtrDelay, Latency: LongWord): Integer;
function EncodeBtConfig(Buffer: PByte; Mplut: Boolean): Integer;
function EncodeDevicePower(Buffer: PByte; PowerSave: Boolean): Integer;
function EncodeMccUpdate(Buffer: PByte; Country0, Country1: Char; Source: Byte): Integer;
{ The answer to MCC_UPDATE, by the version the firmware lists for it
  (WideCapabilities: IWL_UCODE_TLV_CAPA_MCC_UPDATE_11AX_SUPPORT); False if
  its length does not match its channel count. }
function ParseMccResponse(Data: PByte; Length: Integer; ResponseVersion: Integer; WideCapabilities: Boolean;
  out Response: TMccResponse): Boolean;
function EncodeScanConfig(Buffer: PByte; TxChains, RxChains: LongWord): Integer;
function EncodeScanRequest(Buffer: PByte; const Scan: TScanParameters): Integer;
function EncodeScanAbort(Buffer: PByte; Uid: LongWord): Integer;
function EncodePhyContext(Buffer: PByte; Action: LongWord; Channel: LongWord; Band: Byte; Width: Byte;
  ControlPosition: Byte): Integer;
function EncodeMacConfig(Buffer: PByte; Action: LongWord; const Address: array of Byte; Associated: Boolean;
  AssociationId: Word; HighEfficiency: Boolean; AcceptBeacons: Boolean; DataPolicy: Word = 0): Integer;
function EncodeLinkConfig(Buffer: PByte; const Link: TLinkParameters): Integer;
function EncodeStaConfig(Buffer: PByte; const PeerAddress: array of Byte; const Station: TStationValues): Integer;
function EncodeStaRemove(Buffer: PByte; StationId: LongWord): Integer;
function EncodeSessionProtection(Buffer: PByte; Action: LongWord; DurationTu: LongWord): Integer;
function EncodeQueueAdd(Buffer: PByte; StationMask: LongWord; Tid: Byte; SizeCode: LongWord;
  ByteCountAddress, RingAddress: QWord): Integer;
function EncodeQueueRemove(Buffer: PByte; StationMask: LongWord; Tid: Byte): Integer;
{ Cipher: the RSN suite (4 CCMP, 8 GCMP, 9 GCMP-256, 10 CCMP-256, 6
  BIP-CMAC). }
{ iwl_mvm_mld_send_key: the key's transmit packet number in tx_seq (0
  for a new key, mac80211's tx_pn); rx_seq stays 0 (the host checks the
  packet numbers of what it receives). }
function EncodeSecurityKey(Buffer: PByte; StationMask: LongWord; KeyId: LongWord; Cipher: LongWord;
  Multicast: Boolean; Key: PByte; KeyLength: Integer; TransmitSequence: QWord;
  ProtectedPairwise: Boolean = False): Integer;
{ iwl_mvm_get_sec_flags: the SEC_KEY key_flags of a key (the cipher,
  KEY_SIZE, MCAST for a group key, MFP for an IGTK or a pairwise key under
  PMF). }
function SecurityKeyFlags(Cipher: LongWord; KeyId: LongWord; Multicast: Boolean; KeyLength: Integer;
  ProtectedPairwise: Boolean): LongWord;
{ SEC_KEY_CMD remove (__iwl_mvm_sec_key_del): the station mask, the key
  index and the flags it was added with; the whole 80-byte command. }
function EncodeSecurityKeyRemove(Buffer: PByte; StationMask: LongWord; KeyId: LongWord; Flags: LongWord): Integer;
{ TXPATH_FLUSH (iwl_tx_path_flush_cmd, v2: the new TX API): a station's
  TIDs dropped from its queues (iwl_mvm_flush_sta_tids). }
function EncodeTransmitPathFlush(Buffer: PByte; StationId: LongWord; TidMask: Word): Integer;
{ Its answer (iwl_tx_path_flush_cmd_rsp, when the firmware lists a
  TXPATH_FLUSH notification version): Index-th flushed queue's number
  and read pointer after the flush. False past the queues given. }
function DecodeTransmitPathFlush(Data: PByte; Length: Integer; out StationId: Word; out QueueCount: Integer):
  Boolean;
function TransmitPathFlushQueue(Data: PByte; Index: Integer; out Tid, Queue, ReadAfter: Word): Boolean;
function EncodeTlcConfig(Buffer: PByte; StationId: Byte; const Tlc: TTlcValues): Integer;
{ BEACON_FILTER_CONFIG v4: iwlwifi's defaults with filtering on and beacon
  abort as power management is (iwl_mvm_enable_beacon_filter,
  iwl_mvm_power_set_ba); turned off, all zero
  (iwl_mvm_disable_beacon_filter). }
function EncodeBeaconFiltering(Buffer: PByte; Enable, BeaconAbort: Boolean): Integer;
{ RX_BAID_ALLOCATION_CONFIG_CMD (iwl_rx_baid_cfg_cmd): allocating a BAID
  for a station's TID, and removing it (version 1 by BAID, 2 by station
  and TID). }
function EncodeBaidAllocate(Buffer: PByte; StationMask: LongWord; Tid: Byte; Ssn, WindowSize: Word): Integer;
function EncodeBaidRemove(Buffer: PByte; Version: Integer; StationMask: LongWord; Tid: Byte; Baid: Integer): Integer;
{ MAC_PM_POWER_TABLE v1 (iwl_mac_power_cmd_v2, as iwlmvm sends it). }
function EncodeMacPower(Buffer: PByte; const Power: TMacPowerValues): Integer;
{ Wake-on-WLAN (unified image): WOWLAN_CONFIGURATION v6, WOWLAN_PATTERNS
  with no pattern, D3_CONFIG_CMD. }
function EncodeWowlanConfiguration(Buffer: PByte; WakeupFilter: LongWord; StationId: Byte;
  HighThroughput: Boolean): Integer;
function EncodeD3Configuration(Buffer: PByte; MinimumSleepMicroseconds: LongWord): Integer;
{ TX_CMD (iwl_tx_cmd, v10): the 28-byte header, the frame's MAC header
  (HeaderLength bytes of Frame) and the pad to 4 bytes the offload
  assist announces; Length: the whole frame's. RateFlags: rate_n_flags,
  0 for the firmware's rate scaling. The command's length. }
function EncodeTransmitCommand(Command: PByte; Frame: PByte; Length, HeaderLength: Integer; Flags: Word;
  RateFlags: LongWord): Integer;

const
  TransmitCommandBytes = 28;
  CommandD3Configuration = $D3;
  CommandWowlanConfiguration = $E1;
  GroupProtocolOffload = $B;
  CommandWowlanInfo = $FD;
  WowlanWakeOnMagicPacket = $01;
  WowlanWakeOnBeaconMiss = $04;
  WowlanWakeOnLinkChange = $08;
  TlcModeNonHt = 0;
  TlcModeHt = 1;
  TlcModeVht = 2;
  TlcModeHe = 3;
  TlcWidth20 = 0;
  TlcWidth40 = 1;
  TlcWidth80 = 2;
  TlcWidth160 = 3;

implementation

uses
  IntelWireless.Bytes;

procedure PutLong(Buffer: PByte; Offset: Integer; Value: LongWord);
begin
  Buffer[Offset] := Value and $FF;
  Buffer[Offset + 1] := (Value shr 8) and $FF;
  Buffer[Offset + 2] := (Value shr 16) and $FF;
  Buffer[Offset + 3] := Value shr 24;
end;

procedure PutWord(Buffer: PByte; Offset: Integer; Value: Word);
begin
  Buffer[Offset] := Value and $FF;
  Buffer[Offset + 1] := Value shr 8;
end;

procedure PutQuad(Buffer: PByte; Offset: Integer; Value: QWord);
begin
  PutLong(Buffer, Offset, LongWord(Value));
  PutLong(Buffer, Offset + 4, LongWord(Value shr 32));
end;

function GetLong(Buffer: PByte; Offset: Integer): LongWord;
begin
  Result := Buffer[Offset] or (LongWord(Buffer[Offset + 1]) shl 8) or (LongWord(Buffer[Offset + 2]) shl 16) or
    (LongWord(Buffer[Offset + 3]) shl 24);
end;

function GetWord(Buffer: PByte; Offset: Integer): Word;
begin
  Result := Buffer[Offset] or (Word(Buffer[Offset + 1]) shl 8);
end;

procedure Clear(Buffer: PByte; Count: Integer);
begin
  FillChar(Buffer^, Count, 0);
end;

function EncodeInitExtendedConfig(Buffer: PByte): Integer;
begin
  { init_flags: BIT(IWL_INIT_NVM). }
  PutLong(Buffer, 0, 1 shl 1);
  Result := 4;
end;

function EncodeZeroLong(Buffer: PByte): Integer;
begin
  PutLong(Buffer, 0, 0);
  Result := 4;
end;

function EncodeTxAntennaConfiguration(Buffer: PByte; Antennas: LongWord): Integer;
begin
  PutLong(Buffer, 0, Antennas);
  Result := 4;
end;

function EncodeSocConfiguration(Buffer: PByte; Discrete, LowLatency: Boolean; LtrDelay, Latency: LongWord): Integer;
var
  Flags: LongWord;
begin
  { SOC_CONFIG_CMD_FLAGS_DISCRETE BIT(0), _LOW_LATENCY BIT(1), the LTR
    delay in bits 2-4 (iwl_soc_configuration_cmd, v2). }
  Flags := 0;
  if Discrete then
    Flags := Flags or 1;
  if LowLatency then
    Flags := Flags or 2;
  Flags := Flags or ((LtrDelay and 7) shl 2);
  PutLong(Buffer, 0, Flags);
  PutLong(Buffer, 4, Latency);
  Result := 8;
end;

function EncodeBtConfig(Buffer: PByte; Mplut: Boolean): Integer;
var
  Modules: LongWord;
begin
  { iwl_bt_coex_cmd: mode BT_COEX_NW; the modules of
    iwl_mvm_send_bt_init_conf: SYNC2SCO, MPLUT with the firmware's
    BT_MPLUT_SUPPORT, the high band retention. }
  Modules := $04 or $10;
  if Mplut then
    Modules := Modules or $01;
  PutLong(Buffer, 0, 1);
  PutLong(Buffer, 4, Modules);
  Result := 8;
end;

function EncodeDevicePower(Buffer: PByte; PowerSave: Boolean): Integer;
begin
  Clear(Buffer, 4);
  if PowerSave then
    PutWord(Buffer, 0, 1);
  Result := 4;
end;

function EncodeMccUpdate(Buffer: PByte; Country0, Country1: Char; Source: Byte): Integer;
begin
  { iwl_mcc_update_cmd: mcc (the first letter in the high byte), the
    source (enum iwl_mcc_source), reserved, key, reserved2[20]. }
  Clear(Buffer, 28);
  PutWord(Buffer, 0, (Word(Ord(Country0)) shl 8) or Ord(Country1));
  Buffer[2] := Source;
  Result := 28;
end;

function ParseMccResponse(Data: PByte; Length: Integer; ResponseVersion: Integer; WideCapabilities: Boolean;
  out Response: TMccResponse): Boolean;
var
  ChannelOffset: Integer;
begin
  FillChar(Response, SizeOf(Response), 0);
  Result := False;
  if Length < 4 then
    Exit;
  Response.Status := GetLong(Data, 0);
  if ResponseVersion >= 8 then
  begin
    { iwl_mcc_update_resp_v8: status, mcc, padding[2], cap (32 bits),
      time, geo_info, source_id, reserved[3], n_channels. }
    if Length < 24 then
      Exit;
    Response.Mcc := GetWord(Data, 4);
    Response.Capabilities := GetLong(Data, 8);
    Response.GeoInformation := GetWord(Data, 14);
    Response.Source := Data[16];
    Response.ChannelCount := GetLong(Data, 20);
    ChannelOffset := 24;
  end
  else if WideCapabilities then
  begin
    { iwl_mcc_update_resp_v4: status, mcc, cap (16 bits), time,
      geo_info, source_id, reserved[3], n_channels. }
    if Length < 20 then
      Exit;
    Response.Mcc := GetWord(Data, 4);
    Response.Capabilities := GetWord(Data, 6);
    Response.GeoInformation := GetWord(Data, 10);
    Response.Source := Data[12];
    Response.ChannelCount := GetLong(Data, 16);
    ChannelOffset := 20;
  end
  else
  begin
    { iwl_mcc_update_resp_v3: status, mcc, cap (8 bits), source_id,
      time, geo_info, n_channels. }
    if Length < 16 then
      Exit;
    Response.Mcc := GetWord(Data, 4);
    Response.Capabilities := Data[6];
    Response.Source := Data[7];
    Response.GeoInformation := GetWord(Data, 10);
    Response.ChannelCount := GetLong(Data, 12);
    ChannelOffset := 16;
  end;
  { Like iwlwifi: the answer is exactly as long as its channels say. }
  if (Response.ChannelCount > 256) or (ChannelOffset + Integer(Response.ChannelCount) * 4 <> Length) then
    Exit;
  Response.Channels := Data + ChannelOffset;
  Response.Country[0] := Char(Response.Mcc shr 8);
  Response.Country[1] := Char(Response.Mcc and $FF);
  Result := True;
end;

function EncodeScanConfig(Buffer: PByte; TxChains, RxChains: LongWord): Integer;
begin
  { iwl_scan_config (v5): enable_cam_mode, enable_promiscouos_mode,
    bcast_sta_id (unused from v5), reserved, tx_chains, rx_chains. }
  Clear(Buffer, 12);
  PutLong(Buffer, 4, TxChains);
  PutLong(Buffer, 8, RxChains);
  Result := 12;
end;

const
  { iwl_scan_req_umac_v17 layout. }
  ScanGeneral = 8;
  ScanChannelParameters = ScanGeneral + 36;
  ScanChannelConfigs = ScanChannelParameters + 4;
  ScanChannelConfigBytes = 8;
  ScanMaximumChannels = 67;
  ScanPeriodic = ScanChannelConfigs + ScanMaximumChannels * ScanChannelConfigBytes;
  ScanProbe = ScanPeriodic + 12;
  ScanProbeBuffer = ScanProbe + 20;
  ScanProbeBufferBytes = 512;
  ScanDirectSsids = ScanProbeBuffer + ScanProbeBufferBytes + 4;
  ScanShortSsids = ScanDirectSsids + 20 * 34;
  ScanBssids = ScanShortSsids + 8 * 4;
  ScanRequestBytes = ScanBssids + 16 * 6;

  { IWL_UMAC_SCAN_GEN_FLAGS_V2_*. }
  GeneralFlagPassAll = $0002;
  GeneralFlagUseAllRxChains = $0040;
  GeneralFlagAdaptiveDwell = $0080;
  GeneralFlagForcePassive = $0800;
  GeneralFlagSixGhzPassiveScan = $2000;
  GeneralFlags2DontToggleAntenna = $04;
  AdaptiveDwellGoFriendlyAps = 10;
  AdaptiveDwellSocialChannelAps = 2;

function EncodeScanRequest(Buffer: PByte; const Scan: TScanParameters): Integer;
var
  Flags: Word;
  Index, Position: Integer;
  ChannelFlags: LongWord;
  SsidBitmap: LongWord;
  Named: Boolean;
  ScanVersion, SsidCount: Integer;
begin
  ScanVersion := Scan.Version;
  if ScanVersion = 0 then
    ScanVersion := 17;
  Clear(Buffer, ScanRequestBytes);
  PutLong(Buffer, 0, Scan.Uid);
  { ooc_priority: IWL_SCAN_PRIORITY_EXT_6 }
  PutLong(Buffer, 4, 6);
  { iwl_mvm_scan_umac_flags_v2 for a regular scan: all results passed
    up, adaptive dwell, passive with no SSID, every receive chain for a
    single named SSID; the passive 6 GHz scan when no 6 GHz channel is
    allowed yet. }
  Flags := GeneralFlagPassAll;
  if Scan.AdaptiveDwell then
    Flags := Flags or GeneralFlagAdaptiveDwell;
  Named := False;
  for Index := 0 to Scan.SsidCount - 1 do
    if Scan.SsidLengths[Index] > 0 then
      Named := True;
  SsidCount := Scan.SsidCount;
  if Scan.SixGhz then
  begin
    SsidCount := Scan.RequestSsidCount;
    Named := Scan.RequestNamed;
  end;
  if SsidCount = 0 then
    Flags := Flags or GeneralFlagForcePassive
  else if (SsidCount = 1) and Named then
    Flags := Flags or GeneralFlagUseAllRxChains;
  if Scan.PassiveSixGhzScan then
    Flags := Flags or GeneralFlagSixGhzPassiveScan;
  { iwl_scan_general_params_v11 (iwl_mvm_scan_umac_dwell_v11). }
  PutWord(Buffer, ScanGeneral + 0, Flags);
  Buffer[ScanGeneral + 3] := OurLinkId;
  Buffer[ScanGeneral + 4] := 10;
  Buffer[ScanGeneral + 5] := 10;
  Buffer[ScanGeneral + 6] := 2;
  Buffer[ScanGeneral + 7] := 8;
  Buffer[ScanGeneral + 8] := 10;
  if Scan.DontToggleAntenna and (ScanVersion >= 15) then
    Buffer[ScanGeneral + 9] := GeneralFlags2DontToggleAntenna;
  if Named then
    PutWord(Buffer, ScanGeneral + 10, 100)
  else
    PutWord(Buffer, ScanGeneral + 10, 300);
  { max_out_of_time and suspend_time per LMAC: the scan type's on the
    first; the second's type is only set with CDB (not on these). }
  if Scan.ChannelInUse then
  begin
    PutLong(Buffer, ScanGeneral + 12, 120);
    PutLong(Buffer, ScanGeneral + 20, 30);
  end;
  PutLong(Buffer, ScanGeneral + 28, 6);
  Buffer[ScanGeneral + 32] := 110;
  Buffer[ScanGeneral + 33] := 110;
  { iwl_scan_channel_params_v7: flags, count, n_aps_override[2],
    configs (iwl_mvm_scan_umac_fill_ch_p_v7, ..._6g). }
  Buffer[ScanChannelParameters + 0] := Scan.ChannelParameterFlags;
  Buffer[ScanChannelParameters + 1] := Scan.ChannelCount;
  if not Scan.SixGhz then
  begin
    Buffer[ScanChannelParameters + 2] := AdaptiveDwellGoFriendlyAps;
    Buffer[ScanChannelParameters + 3] := AdaptiveDwellSocialChannelAps;
  end;
  SsidBitmap := 0;
  for Index := 0 to Scan.SsidCount - 1 do
    SsidBitmap := SsidBitmap or (LongWord(1) shl Index);
  for Index := 0 to Scan.ChannelCount - 1 do
  begin
    if Index >= ScanMaximumChannels then
      Break;
    Position := ScanChannelConfigs + Index * ScanChannelConfigBytes;
    { iwl_mvm_umac_scan_cfg_channels_v7: every channel probes for the
      SSIDs (the firmware keeps to the no-IR channels itself); the
      preferred 6 GHz channels of a passive 6 GHz scan only the band. }
    if Scan.SixGhz or (Scan.Channels[Index].Band = PhyBand6) then
      ChannelFlags := Scan.Channels[Index].SixGhzFlags
    else
      ChannelFlags := SsidBitmap;
    { From v17 the band is in flags bits 30-31, before it in v2.band. }
    if ScanVersion >= 17 then
      ChannelFlags := ChannelFlags or (LongWord(Scan.Channels[Index].Band) shl 30);
    PutLong(Buffer, Position, ChannelFlags);
    Buffer[Position + 4] := Scan.Channels[Index].Channel;
    if ScanVersion < 17 then
      Buffer[Position + 5] := Scan.Channels[Index].Band
    else if Scan.SixGhz or (Scan.Channels[Index].Band = PhyBand6) then
      Buffer[Position + 5] := Byte(Scan.Channels[Index].Psd);
    Buffer[Position + 6] := 1;
    Buffer[Position + 7] := 0;
  end;
  { Periodic: one plan, one iteration (a single scan). }
  PutWord(Buffer, ScanPeriodic + 0, 0);
  Buffer[ScanPeriodic + 2] := 1;
  { The probe request template (iwl_scan_probe_req). }
  Position := 0;
  Move(Scan.ProbeHeader[0], Buffer[ScanProbeBuffer], 24);
  PutWord(Buffer, ScanProbe + 0, 0);
  PutWord(Buffer, ScanProbe + 2, 24);
  Position := 24;
  for Index := 0 to 2 do
  begin
    PutWord(Buffer, ScanProbe + 4 + Index * 4, Position);
    PutWord(Buffer, ScanProbe + 6 + Index * 4, Scan.BandDataLength[Index]);
    if Scan.BandDataLength[Index] > 0 then
      Move(Scan.BandData[Index, 0], Buffer[ScanProbeBuffer + Position], Scan.BandDataLength[Index]);
    Inc(Position, Scan.BandDataLength[Index]);
  end;
  PutWord(Buffer, ScanProbe + 16, Position);
  PutWord(Buffer, ScanProbe + 18, Scan.CommonDataLength);
  if (Scan.CommonDataLength > 0) and (Position + Scan.CommonDataLength <= ScanProbeBufferBytes) then
    Move(Scan.CommonData[0], Buffer[ScanProbeBuffer + Position], Scan.CommonDataLength);
  Buffer[ScanProbeBuffer + ScanProbeBufferBytes + 0] := Scan.ShortSsidCount;
  Buffer[ScanProbeBuffer + ScanProbeBufferBytes + 1] := Scan.BssidCount;
  for Index := 0 to Scan.SsidCount - 1 do
  begin
    Position := ScanDirectSsids + Index * 34;
    Buffer[Position] := 0;
    Buffer[Position + 1] := Scan.SsidLengths[Index];
    Move(Scan.Ssids[Index, 0], Buffer[Position + 2], Scan.SsidLengths[Index]);
  end;
  for Index := 0 to Scan.ShortSsidCount - 1 do
    PutLong(Buffer, ScanShortSsids + Index * 4, Scan.ShortSsids[Index]);
  for Index := 0 to Scan.BssidCount - 1 do
    Move(Scan.Bssids[Index, 0], Buffer[ScanBssids + Index * 6], 6);
  Result := ScanRequestBytes;
end;

function EncodeScanAbort(Buffer: PByte; Uid: LongWord): Integer;
begin
  { iwl_umac_scan_abort (v1): uid, flags (reserved). Sent 4 bytes long
    before: the firmware checks a command's size. }
  PutLong(Buffer, 0, Uid);
  PutLong(Buffer, 4, 0);
  Result := 8;
end;

function EncodePhyContext(Buffer: PByte; Action: LongWord; Channel: LongWord; Band: Byte; Width: Byte;
  ControlPosition: Byte): Integer;
begin
  { iwl_phy_context_cmd (v4). }
  Clear(Buffer, 32);
  PutLong(Buffer, 0, OurPhyId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 8, Channel);
  Buffer[12] := Band;
  Buffer[13] := Width;
  Buffer[14] := ControlPosition;
  PutLong(Buffer, 16, 0);
  Result := 32;
end;

function EncodeMacConfig(Buffer: PByte; Action: LongWord; const Address: array of Byte; Associated: Boolean;
  AssociationId: Word; HighEfficiency: Boolean; AcceptBeacons: Boolean; DataPolicy: Word): Integer;
var
  Filter: LongWord;
begin
  { iwl_mac_config_cmd (v2): id, action, type, address, filter flags,
    wifi_gen_v2 (he_support, he_ap_support, eht_support),
    nic_not_ack_enabled, client data. }
  Clear(Buffer, 52);
  PutLong(Buffer, 0, OurMacId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 8, MacTypeBssStation);
  Move(Address[0], Buffer[12], 6);
  Filter := $04;
  if AcceptBeacons then
    Filter := Filter or $08;
  PutLong(Buffer, 20, Filter);
  if HighEfficiency then
    PutWord(Buffer, 24, 1);
  { nic_not_ack_enabled: our HE capabilities have no ACK_EN. }
  PutLong(Buffer, 32, 1);
  if Associated then
    Buffer[36] := 1;
  { client: assoc_id (the vif's, kept after leaving), data_policy. }
  PutWord(Buffer, 40, AssociationId);
  PutWord(Buffer, 44, DataPolicy);
  Result := 52;
end;

procedure PutAc(Buffer: PByte; Offset: Integer; const Edca: TEdcaParameters; Fifo: Byte);
begin
  PutWord(Buffer, Offset, Edca.CwMin);
  PutWord(Buffer, Offset + 2, Edca.CwMax);
  Buffer[Offset + 4] := Edca.Aifsn;
  Buffer[Offset + 5] := 1 shl Fifo;
  { The TXOP in microseconds (mac80211's 32 us units times 32). }
  PutWord(Buffer, Offset + 6, Edca.Txop * 32);
end;

function EncodeLinkConfig(Buffer: PByte; const Link: TLinkParameters): Integer;
var
  Qos: LongWord;
  Edca: array[0..3] of TEdcaParameters;
  Ac: Integer;
begin
  { iwl_link_config_cmd (sent whole, as Linux does for every version).
    As iwlwifi's mvm/link.c: ADD (iwl_mvm_add_link) carries the ids,
    the address and no PHY; REMOVE (iwl_mvm_remove_link) only the link
    id and no PHY; MODIFY (iwl_mvm_link_changed) everything. }
  Clear(Buffer, 208);
  PutLong(Buffer, 0, Link.Action);
  PutLong(Buffer, 4, OurLinkId);
  if Link.PhyAttached and (Link.Action = ActionModify) then
    PutLong(Buffer, 12, OurPhyId)
  else
    PutLong(Buffer, 12, InvalidContext);
  if Link.Action = ActionRemove then
    Exit(208);
  PutLong(Buffer, 8, OurMacId);
  Move(Link.Address[0], Buffer[16], 6);
  if Link.Action = ActionAdd then
    Exit(208);
  PutLong(Buffer, 24, Link.ModifyMask);
  PutLong(Buffer, 28, Ord(Link.Active));
  PutLong(Buffer, 36, Link.CckRates);
  PutLong(Buffer, 40, Link.OfdmRates);
  PutLong(Buffer, 44, Ord(Link.ShortPreamble));
  PutLong(Buffer, 48, Ord(Link.ShortSlot));
  PutLong(Buffer, 52, Link.ProtectionFlags);
  Qos := 0;
  if Link.Qos then
    Qos := Qos or 1;
  if Link.Ht then
    Qos := Qos or 2;
  PutLong(Buffer, 56, Qos);
  { The ACs (BK, BE, VI, VO) on the gen2 EDCA FIFOs 0-3. }
  if Link.EdcaValid then
    for Ac := 0 to 3 do
      Edca[Ac] := Link.Edca[Ac]
  else
    DefaultEdca(True, False, Edca);
  for Ac := 0 to 3 do
    PutAc(Buffer, 60 + Ac * 8, Edca[Ac], Ac);
  Buffer[100] := Link.HtcTriggerPacketExtension;
  Buffer[101] := Link.RandomAllocationEcwMin;
  Buffer[102] := Link.RandomAllocationEcwMax;
  for Ac := 0 to 3 do
  begin
    PutWord(Buffer, 104 + Ac * 8, Link.TriggerBased[Ac].CwMin);
    PutWord(Buffer, 106 + Ac * 8, Link.TriggerBased[Ac].CwMax);
    PutWord(Buffer, 108 + Ac * 8, Link.TriggerBased[Ac].Aifsn);
    PutWord(Buffer, 110 + Ac * 8, Link.TriggerBased[Ac].MuTime);
  end;
  PutLong(Buffer, 136, Link.BeaconInterval);
  PutLong(Buffer, 140, Link.DtimInterval);
  PutWord(Buffer, 146, Link.FrameTimeRtsThreshold);
  PutLong(Buffer, 148, Link.Flags);
  PutLong(Buffer, 152, Link.FlagsMask);
  Buffer[165] := Link.BssColor;
  Buffer[167] := Link.UlMuDataDisable;
  Result := 208;
end;

function EncodeStaConfig(Buffer: PByte; const PeerAddress: array of Byte; const Station: TStationValues): Integer;
begin
  { iwl_sta_cfg_cmd_v1: sta_id, link_id, the MLD and link addresses,
    station_type (IWL_STA_LINK), assoc_id, beamform_flags, mfp, mimo,
    mimo_protection, ack_enabled, trig_rnd_alloc, tx_ampdu_spacing,
    tx_ampdu_max_size, sp_length, uapsd_acs, pkt_ext, htc_flags. }
  Clear(Buffer, 96);
  PutLong(Buffer, 0, AccessPointStationId);
  PutLong(Buffer, 4, OurLinkId);
  Move(PeerAddress[0], Buffer[8], 6);
  Move(PeerAddress[0], Buffer[16], 6);
  PutLong(Buffer, 24, 0);
  PutLong(Buffer, 28, Station.AssociationId);
  PutLong(Buffer, 36, Ord(Station.ManagementProtection));
  PutLong(Buffer, 40, Ord(Station.Mimo));
  PutLong(Buffer, 44, Ord(Station.MimoProtection));
  PutLong(Buffer, 48, Ord(Station.AckEnabled));
  PutLong(Buffer, 52, Ord(Station.TriggerRandomAllocation));
  PutLong(Buffer, 56, Station.AmpduSpacing);
  PutLong(Buffer, 60, Station.AmpduMaximumSize);
  PutLong(Buffer, 64, Station.ServicePeriodLength);
  PutLong(Buffer, 68, Station.UapsdAcs);
  Move(Station.PacketExtension[0], Buffer[72], 20);
  PutLong(Buffer, 92, Station.HtcFlags);
  Result := 96;
end;

function EncodeStaRemove(Buffer: PByte; StationId: LongWord): Integer;
begin
  PutLong(Buffer, 0, StationId);
  Result := 4;
end;

function EncodeSessionProtection(Buffer: PByte; Action: LongWord; DurationTu: LongWord): Integer;
begin
  { iwl_session_prot_cmd (v2: by link): conf SESSION_PROTECT_CONF_ASSOC. }
  Clear(Buffer, 24);
  PutLong(Buffer, 0, OurLinkId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 8, 0);
  PutLong(Buffer, 12, DurationTu);
  { repetition_count and interval stay 0
    (iwl_mvm_schedule_session_protection). }
  PutLong(Buffer, 16, 0);
  PutLong(Buffer, 20, 0);
  Result := 24;
end;

function EncodeQueueAdd(Buffer: PByte; StationMask: LongWord; Tid: Byte; SizeCode: LongWord;
  ByteCountAddress, RingAddress: QWord): Integer;
begin
  { iwl_scd_queue_cfg_cmd (v3), IWL_SCD_QUEUE_ADD. }
  Clear(Buffer, 36);
  PutLong(Buffer, 0, 0);
  PutLong(Buffer, 4, StationMask);
  Buffer[8] := Tid;
  PutLong(Buffer, 12, 0);
  PutLong(Buffer, 16, SizeCode);
  PutQuad(Buffer, 20, ByteCountAddress);
  PutQuad(Buffer, 28, RingAddress);
  Result := 36;
end;

function EncodeQueueRemove(Buffer: PByte; StationMask: LongWord; Tid: Byte): Integer;
begin
  Clear(Buffer, 36);
  { IWL_SCD_QUEUE_REMOVE = 1 }
  PutLong(Buffer, 0, 1);
  PutLong(Buffer, 4, StationMask);
  PutLong(Buffer, 8, Tid);
  Result := 36;
end;

function EncodeSecurityKey(Buffer: PByte; StationMask: LongWord; KeyId: LongWord; Cipher: LongWord;
  Multicast: Boolean; Key: PByte; KeyLength: Integer; TransmitSequence: QWord; ProtectedPairwise: Boolean): Integer;
begin
  { iwl_sec_key_cmd (v1), add. }
  Clear(Buffer, 80);
  PutLong(Buffer, 0, ActionAdd);
  PutLong(Buffer, 4, StationMask);
  PutLong(Buffer, 8, KeyId);
  PutLong(Buffer, 12, SecurityKeyFlags(Cipher, KeyId, Multicast, KeyLength, ProtectedPairwise));
  if KeyLength > 32 then
    KeyLength := 32;
  Move(Key^, Buffer[16], KeyLength);
  PutQuad(Buffer, 72, TransmitSequence);
  Result := 80;
end;

function SecurityKeyFlags(Cipher: LongWord; KeyId: LongWord; Multicast: Boolean; KeyLength: Integer;
  ProtectedPairwise: Boolean): LongWord;
begin
  { iwl_mvm_get_sec_flags (mvm/mld-key.c:59): the cipher (WEP 1, CCMP 2,
    TKIP 3, GCMP 5), KEY_SIZE for WEP-104 and the 256-bit GCMP suites,
    MCAST for group keys, MFP for an IGTK - by its key index, 4 or 5,
    not its cipher: a BIGTK (6, 7) has none - or a pairwise key under
    PMF. The suites
    iwlwifi does not offer (CCMP-256, BIP-CMAC-256) keep CCMP with the
    key size. }
  case Cipher of
    1: Result := $01;
    5: Result := $11;
    2: Result := $03;
    4, 6: Result := $02;
    8, 11: Result := $05;
    9, 12: Result := $15;
  else
    begin
      Result := $02;
      if KeyLength = 32 then
        Result := Result or $10;
    end;
  end;
  if Multicast then
    Result := Result or $40;
  if (ProtectedPairwise and not Multicast) or (KeyId = 4) or (KeyId = 5) then
    Result := Result or $20;
end;

function EncodeSecurityKeyRemove(Buffer: PByte; StationMask: LongWord; KeyId: LongWord; Flags: LongWord): Integer;
begin
  { iwl_sec_key_cmd (v1), FW_CTXT_ACTION_REMOVE: u.remove's sta_mask,
    key_id and key_flags; the rest zero, sent whole (sizeof(cmd)). }
  Clear(Buffer, 80);
  PutLong(Buffer, 0, ActionRemove);
  PutLong(Buffer, 4, StationMask);
  PutLong(Buffer, 8, KeyId);
  PutLong(Buffer, 12, Flags);
  Result := 80;
end;

function EncodeTransmitPathFlush(Buffer: PByte; StationId: LongWord; TidMask: Word): Integer;
begin
  { sta_id, tid_mask, reserved. }
  Clear(Buffer, 8);
  PutLong(Buffer, 0, StationId);
  PutWord(Buffer, 4, TidMask);
  Result := 8;
end;

const
  { IWL_TX_FLUSH_QUEUE_RSP; iwl_flush_queue_info is 8 bytes from 4. }
  FlushQueueAnswers = 16;
  FlushAnswerBytes = 4 + FlushQueueAnswers * 8;

function DecodeTransmitPathFlush(Data: PByte; Length: Integer; out StationId: Word; out QueueCount: Integer):
  Boolean;
begin
  StationId := 0;
  QueueCount := 0;
  { iwl_mvm_flush_sta_tids wants the whole structure. }
  Result := Length = FlushAnswerBytes;
  if not Result then
    Exit;
  StationId := GetWord(Data, 0);
  QueueCount := GetWord(Data, 2);
  Result := QueueCount <= FlushQueueAnswers;
end;

function TransmitPathFlushQueue(Data: PByte; Index: Integer; out Tid, Queue, ReadAfter: Word): Boolean;
var
  Entry: PByte;
begin
  Result := (Index >= 0) and (Index < FlushQueueAnswers);
  Tid := 0;
  Queue := 0;
  ReadAfter := 0;
  if not Result then
    Exit;
  Entry := Data + 4 + Index * 8;
  Tid := GetWord(Entry, 0);
  Queue := GetWord(Entry, 2);
  ReadAfter := GetWord(Entry, 6);
end;

function EncodeTlcConfig(Buffer: PByte; StationId: Byte; const Tlc: TTlcValues): Integer;
begin
  { iwl_tlc_config_cmd_v4: sta_id, reserved1[3], max_ch_width, mode,
    chains, sgi_ch_width_supp, flags, non_ht_rates, ht_rates[2][3],
    max_mpdu_len, max_tx_op. The mode values are those of the firmware:
    non-HT 0, HT 1, VHT 2, HE 3. }
  Clear(Buffer, 28);
  Buffer[0] := StationId;
  Buffer[4] := Tlc.MaximumWidth;
  Buffer[5] := Tlc.Mode;
  Buffer[6] := Tlc.Chains;
  Buffer[7] := Tlc.ShortGuardWidths;
  PutWord(Buffer, 8, Tlc.Flags);
  PutWord(Buffer, 10, Tlc.NonHtRates);
  PutWord(Buffer, 12, Tlc.HtRates[0, 0]);
  PutWord(Buffer, 14, Tlc.HtRates[0, 1]);
  PutWord(Buffer, 18, Tlc.HtRates[1, 0]);
  PutWord(Buffer, 20, Tlc.HtRates[1, 1]);
  PutWord(Buffer, 24, Tlc.MaximumMpdu);
  PutWord(Buffer, 26, Tlc.MaximumTxop);
  Result := 28;
end;

function EncodeBeaconFiltering(Buffer: PByte; Enable, BeaconAbort: Boolean): Integer;
begin
  { iwl_beacon_filter_cmd: IWL_BF_CMD_CONFIG_DEFAULTS, filtering on, the
    beacon abort escape timer 6 and beacon abort as power management. }
  Clear(Buffer, 60);
  Result := 60;
  if not Enable then
    Exit;
  PutLong(Buffer, 0, 5);
  PutLong(Buffer, 4, 1);
  PutLong(Buffer, 8, 72);
  PutLong(Buffer, 12, 112);
  PutLong(Buffer, 16, 1);
  PutLong(Buffer, 20, 5);
  PutLong(Buffer, 24, 1);
  PutLong(Buffer, 28, 0);
  PutLong(Buffer, 32, 0);
  PutLong(Buffer, 36, 6);
  PutLong(Buffer, 40, Ord(BeaconAbort));
end;

function EncodeBaidAllocate(Buffer: PByte; StationMask: LongWord; Tid: Byte; Ssn, WindowSize: Word): Integer;
begin
  { action IWL_RX_BAID_ACTION_ADD (0); alloc: sta_id_mask, tid,
    reserved[3], ssn, win_size. }
  Clear(Buffer, 16);
  PutLong(Buffer, 0, 0);
  PutLong(Buffer, 4, StationMask);
  Buffer[8] := Tid;
  PutWord(Buffer, 12, Ssn);
  PutWord(Buffer, 14, WindowSize);
  Result := 16;
end;

function EncodeBaidRemove(Buffer: PByte; Version: Integer; StationMask: LongWord; Tid: Byte; Baid: Integer): Integer;
begin
  { action IWL_RX_BAID_ACTION_REMOVE (2); remove_v1: baid; remove:
    sta_id_mask, tid. The whole union is sent either way. }
  Clear(Buffer, 16);
  PutLong(Buffer, 0, 2);
  if Version <= 1 then
    PutLong(Buffer, 4, LongWord(Baid))
  else
  begin
    PutLong(Buffer, 4, StationMask);
    PutLong(Buffer, 8, Tid);
  end;
  Result := 16;
end;

function EncodeWowlanConfiguration(Buffer: PByte; WakeupFilter: LongWord; StationId: Byte;
  HighThroughput: Boolean): Integer;
begin
  { iwl_wowlan_config_cmd_v6: wakeup_filter, non_qos_seq, qos_seq[8]
    (the firmware keeps the sequence numbers with the new TX API),
    wowlan_ba_teardown_tids, is_11n_connection, offloading_tid, flags,
    sta_id, reserved. }
  Clear(Buffer, 28);
  PutLong(Buffer, 0, WakeupFilter);
  Buffer[22] := 0;
  Buffer[23] := Ord(HighThroughput);
  Buffer[26] := StationId;
  Result := 28;
end;

function EncodeTransmitCommand(Command: PByte; Frame: PByte; Length, HeaderLength: Integer; Flags: Word;
  RateFlags: LongWord): Integer;
var
  Offload: LongWord;
begin
  Clear(Command, TransmitCommandBytes);
  { len, flags, offload_assist (the MAC header in words from bit 8,
    IWL_TX_CMD_OFFLD_PAD at bit 13), dram_info, rate_n_flags, reserved. }
  PutWord(Command, 0, Length);
  PutWord(Command, 2, Flags);
  Offload := LongWord(HeaderLength div 2) shl 8;
  if HeaderLength mod 4 <> 0 then
    Offload := Offload or (1 shl 13);
  PutLong(Command, 4, Offload);
  PutLong(Command, 16, RateFlags);
  Move(Frame^, Command[TransmitCommandBytes], HeaderLength);
  Result := TransmitCommandBytes + HeaderLength;
  if HeaderLength mod 4 <> 0 then
  begin
    Command[Result] := 0;
    Command[Result + 1] := 0;
    Inc(Result, 2);
  end;
end;

function EncodeD3Configuration(Buffer: PByte; MinimumSleepMicroseconds: LongWord): Integer;
begin
  { iwl_d3_manager_config: min_sleep_time, wakeup_flags,
    wakeup_host_timer. }
  Clear(Buffer, 12);
  PutLong(Buffer, 0, MinimumSleepMicroseconds);
  Result := 12;
end;

function EncodeMacPower(Buffer: PByte; const Power: TMacPowerValues): Integer;
begin
  { iwl_mac_power_cmd_v2 (CLIENT_PM_POWER_TABLE_S_VER_1/2): id_and_color,
    flags, keep_alive_seconds, rx/tx_data_timeout, the U-APSD timeouts,
    lprx_rssi_threshold, skip_dtim_periods, snooze, qndp_tid,
    uapsd_ac_flags, uapsd_max_sp, the heavy traffic thresholds,
    limited_ps_threshold. U-APSD stays off (not for a BSS by default). }
  Clear(Buffer, 40);
  PutLong(Buffer, 0, OurMacId);
  PutWord(Buffer, 4, Power.Flags);
  PutWord(Buffer, 6, Power.KeepAliveSeconds);
  PutLong(Buffer, 8, Power.RxDataTimeout);
  PutLong(Buffer, 12, Power.TxDataTimeout);
  Buffer[24] := Power.LprxRssiThreshold;
  Buffer[25] := Power.SkipDtimPeriods;
  Result := 40;
end;

end.
