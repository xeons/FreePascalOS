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
function EncodeBtConfig(Buffer: PByte): Integer;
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
  AssociationId: Word; HighEfficiency: Boolean; AcceptBeacons: Boolean): Integer;
function EncodeLinkConfig(Buffer: PByte; const Link: TLinkParameters): Integer;
function EncodeStaConfig(Buffer: PByte; const PeerAddress: array of Byte; AssociationId: Word;
  ManagementProtection: Boolean; Mimo: Boolean): Integer;
function EncodeStaRemove(Buffer: PByte; StationId: LongWord): Integer;
function EncodeSessionProtection(Buffer: PByte; Action: LongWord; DurationTu: LongWord): Integer;
function EncodeQueueAdd(Buffer: PByte; StationMask: LongWord; Tid: Byte; SizeCode: LongWord;
  ByteCountAddress, RingAddress: QWord): Integer;
function EncodeQueueRemove(Buffer: PByte; StationMask: LongWord; Tid: Byte): Integer;
{ Cipher: the RSN suite (4 CCMP, 8 GCMP, 9 GCMP-256, 10 CCMP-256, 6
  BIP-CMAC). }
function EncodeSecurityKey(Buffer: PByte; StationMask: LongWord; KeyId: LongWord; Cipher: LongWord;
  Multicast: Boolean; Key: PByte; KeyLength: Integer; ReceiveSequence: QWord): Integer;
function EncodeTlcConfig(Buffer: PByte; Mode: Byte; MaximumWidth: Byte; Chains: Byte; NonHtRates: Word;
  McsBitmap: Word; TwoStreams: Boolean; MaximumMpdu: Word; ShortGuardWidths: Byte): Integer;
function EncodeBeaconFiltering(Buffer: PByte; Enable: Boolean): Integer;
{ RX_BAID_ALLOCATION_CONFIG_CMD (iwl_rx_baid_cfg_cmd): allocating a BAID
  for a station's TID, and removing it (version 1 by BAID, 2 by station
  and TID). }
function EncodeBaidAllocate(Buffer: PByte; StationMask: LongWord; Tid: Byte; Ssn, WindowSize: Word): Integer;
function EncodeBaidRemove(Buffer: PByte; Version: Integer; StationMask: LongWord; Tid: Byte; Baid: Integer): Integer;
function EncodeMacPower(Buffer: PByte; PowerSave: Boolean; KeepAliveSeconds: Word): Integer;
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

function EncodeBtConfig(Buffer: PByte): Integer;
begin
  { mode BT_COEX_NW, no extra modules (iwl_bt_coex_cmd, v6). }
  PutLong(Buffer, 0, 1);
  PutLong(Buffer, 4, 0);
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
  { IWL_UHB_CHAN_CFG_FLAG_FORCE_PASSIVE. }
  ChannelForcePassive6Ghz = $04000000;
  AdaptiveDwellGoFriendlyAps = 10;
  AdaptiveDwellSocialChannelAps = 2;

function EncodeScanRequest(Buffer: PByte; const Scan: TScanParameters): Integer;
var
  Flags: Word;
  Index, Position: Integer;
  ChannelFlags: LongWord;
  SsidBitmap: LongWord;
  Named: Boolean;
  ScanVersion: Integer;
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
  if Scan.SsidCount = 0 then
    Flags := Flags or GeneralFlagForcePassive
  else if (Scan.SsidCount = 1) and Named then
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
  if Scan.Associated then
  begin
    PutLong(Buffer, ScanGeneral + 12, 120);
    PutLong(Buffer, ScanGeneral + 16, 120);
    PutLong(Buffer, ScanGeneral + 20, 30);
    PutLong(Buffer, ScanGeneral + 24, 30);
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
    if Scan.SixGhz then
      ChannelFlags := Scan.Channels[Index].SixGhzFlags
    else if Scan.Channels[Index].Band = PhyBand6 then
      { 6 GHz in a regular scan: listen only. }
      ChannelFlags := ChannelForcePassive6Ghz
    else if Scan.Channels[Index].Passive then
      ChannelFlags := 0
    else
      ChannelFlags := SsidBitmap;
    { From v17 the band is in flags bits 30-31, before it in v2.band. }
    if ScanVersion >= 17 then
      ChannelFlags := ChannelFlags or (LongWord(Scan.Channels[Index].Band) shl 30);
    PutLong(Buffer, Position, ChannelFlags);
    Buffer[Position + 4] := Scan.Channels[Index].Channel;
    if ScanVersion < 17 then
      Buffer[Position + 5] := Scan.Channels[Index].Band
    else if Scan.SixGhz then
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
  AssociationId: Word; HighEfficiency: Boolean; AcceptBeacons: Boolean): Integer;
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
  if Associated then
  begin
    Buffer[36] := 1;
    PutWord(Buffer, 40, AssociationId);
  end;
  Result := 52;
end;

procedure PutAc(Buffer: PByte; Offset: Integer; CwMin, CwMax: Word; Aifsn, Fifo: Byte; Txop: Word);
begin
  PutWord(Buffer, Offset, CwMin);
  PutWord(Buffer, Offset + 2, CwMax);
  Buffer[Offset + 4] := Aifsn;
  Buffer[Offset + 5] := 1 shl Fifo;
  PutWord(Buffer, Offset + 6, Txop);
end;

function EncodeLinkConfig(Buffer: PByte; const Link: TLinkParameters): Integer;
var
  Qos: LongWord;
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
  PutLong(Buffer, 52, 0);
  Qos := 0;
  if Link.Qos then
    Qos := Qos or 1;
  if Link.Ht then
    Qos := Qos or 2;
  PutLong(Buffer, 56, Qos);
  { EDCA defaults (BK, BE, VI, VO), FIFOs 0-3 of gen2; the TXOP in
    microseconds (iwlwifi: mac80211's 32 us units times 32). }
  PutAc(Buffer, 60, 15, 1023, 7, 0, 0);
  PutAc(Buffer, 68, 15, 1023, 3, 1, 0);
  PutAc(Buffer, 76, 7, 15, 2, 2, 94 * 32);
  PutAc(Buffer, 84, 3, 7, 2, 3, 47 * 32);
  PutLong(Buffer, 136, Link.BeaconInterval);
  PutLong(Buffer, 140, Link.DtimInterval);
  PutLong(Buffer, 148, Link.Flags);
  PutLong(Buffer, 152, Link.FlagsMask);
  Buffer[165] := Link.BssColor;
  Result := 208;
end;

function EncodeStaConfig(Buffer: PByte; const PeerAddress: array of Byte; AssociationId: Word;
  ManagementProtection: Boolean; Mimo: Boolean): Integer;
begin
  { iwl_sta_cfg_cmd_v1. }
  Clear(Buffer, 96);
  PutLong(Buffer, 0, AccessPointStationId);
  PutLong(Buffer, 4, OurLinkId);
  Move(PeerAddress[0], Buffer[8], 6);
  Move(PeerAddress[0], Buffer[16], 6);
  { station_type IWL_STA_LINK }
  PutLong(Buffer, 24, 0);
  PutLong(Buffer, 28, AssociationId);
  PutLong(Buffer, 36, Ord(ManagementProtection));
  PutLong(Buffer, 40, Ord(Mimo));
  { tx_ampdu_max_size: 64K (exponent 3), spacing 0. }
  PutLong(Buffer, 60, 3);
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
  PutLong(Buffer, 16, 1);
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
  Multicast: Boolean; Key: PByte; KeyLength: Integer; ReceiveSequence: QWord): Integer;
var
  Flags: LongWord;
begin
  { iwl_sec_key_cmd (v1), add. }
  Clear(Buffer, 80);
  PutLong(Buffer, 0, ActionAdd);
  PutLong(Buffer, 4, StationMask);
  PutLong(Buffer, 8, KeyId);
  case Cipher of
    8, 9, 11, 12: Flags := $05;
  else
    Flags := $02;
  end;
  if KeyLength = 32 then
    Flags := Flags or $10;
  if Multicast then
    Flags := Flags or $40;
  if (Cipher = 6) or (Cipher = 11) or (Cipher = 12) or (Cipher = 13) then
    Flags := Flags or $20;
  PutLong(Buffer, 12, Flags);
  if KeyLength > 32 then
    KeyLength := 32;
  Move(Key^, Buffer[16], KeyLength);
  PutQuad(Buffer, 64, ReceiveSequence);
  Result := 80;
end;

function EncodeTlcConfig(Buffer: PByte; Mode: Byte; MaximumWidth: Byte; Chains: Byte; NonHtRates: Word;
  McsBitmap: Word; TwoStreams: Boolean; MaximumMpdu: Word; ShortGuardWidths: Byte): Integer;
begin
  { iwl_tlc_config_cmd_v4. The mode values are those of the firmware:
    non-HT 0, HT 1, VHT 2, HE 3. }
  Clear(Buffer, 28);
  Buffer[0] := AccessPointStationId;
  Buffer[4] := MaximumWidth;
  Buffer[5] := Mode;
  Buffer[6] := Chains;
  Buffer[7] := ShortGuardWidths;
  PutWord(Buffer, 8, $0002);
  PutWord(Buffer, 10, NonHtRates);
  if Mode <> TlcModeNonHt then
  begin
    PutWord(Buffer, 12, McsBitmap);
    if MaximumWidth = TlcWidth160 then
      PutWord(Buffer, 14, McsBitmap);
    if TwoStreams then
    begin
      PutWord(Buffer, 18, McsBitmap);
      if MaximumWidth = TlcWidth160 then
        PutWord(Buffer, 20, McsBitmap);
    end;
  end;
  PutWord(Buffer, 24, MaximumMpdu);
  Result := 28;
end;

function EncodeBeaconFiltering(Buffer: PByte; Enable: Boolean): Integer;
begin
  { iwl_beacon_filter_cmd with IWL_BF_CMD_CONFIG_DEFAULTS. }
  Clear(Buffer, 60);
  PutLong(Buffer, 0, 5);
  PutLong(Buffer, 4, 1);
  PutLong(Buffer, 8, 72);
  PutLong(Buffer, 12, 112);
  PutLong(Buffer, 16, 1);
  PutLong(Buffer, 20, 5);
  PutLong(Buffer, 24, Ord(Enable));
  PutLong(Buffer, 32, 0);
  PutLong(Buffer, 36, 6);
  PutLong(Buffer, 40, Ord(Enable));
  Result := 60;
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

function EncodeMacPower(Buffer: PByte; PowerSave: Boolean; KeepAliveSeconds: Word): Integer;
var
  Flags: Word;
begin
  { iwl_mac_power_cmd (CLIENT_PM_POWER_TABLE_S_VER_1/2): id_and_color,
    flags (POWER_SAVE_ENA BIT(0), POWER_MANAGEMENT_ENA BIT(1)),
    keep_alive_seconds, rx_data_timeout, tx_data_timeout (in usec),
    lprx_rssi_threshold, skip_dtim_periods, qndp_tid, uapsd_ac_flags;
    skip-over-DTIM off. }
  Clear(Buffer, 20);
  PutLong(Buffer, 0, OurMacId);
  Flags := 0;
  if PowerSave then
    Flags := $0001 or $0002;
  PutWord(Buffer, 4, Flags);
  PutWord(Buffer, 6, KeepAliveSeconds);
  PutLong(Buffer, 8, 100000);
  PutLong(Buffer, 12, 100000);
  Result := 20;
end;

end.
