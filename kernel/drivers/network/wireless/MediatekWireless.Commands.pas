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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The connac2 MCU commands a station needs, byte for byte as mt76
  builds them (mt76_connac_mcu.c, mt7921/mcu.c):

    - after the firmware: the NIC capability answer (MAC address, PHY:
      streams and bands, 6 GHz), EFUSE_BUFFER_MODE, MAC_INIT_CTRL, the
      channel domain (country and channels), the channel information
      (SET_RX_PATH, CHANNEL_SWITCH), the radio LED, the RTS threshold;
    - the interface: DEV_INFO_UPDATE and the BSS's basic record
      (mt76_connac_mcu_uni_add_dev), the BSS when associated (basic, QoS,
      RLM: mt76_connac_mcu_uni_add_bss, _uni_set_chctx);
    - station records (mt76_connac_mcu_sta_cmd: basic, HT, VHT, PHY, RA,
      state, and the WTBL's generic, RX, header translation, HT, VHT and
      SMPS records nested in it);
    - keys (STA_REC_KEY_V2: mt76_connac_mcu_sta_key_tlv);
    - the hardware scan (mt76_connac_hw_scan_req), its cancel and its
      done event; remain-on-channel and its grant (mt7921_mcu_set_roc);
    - power save (UNI_BSS_INFO_PS, the beacon filter's BCNFT, deep sleep
      through CHIP_CONFIG "KeepFullPwr"), SET_BSS_CONNECTED/ABORT, the
      receive filter, the EDCA parameters.

  Each builder fills a zeroed buffer and returns the length to send.
  Pure: the host test compares them with mt76's structure layouts.
}
unit MediatekWireless.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.HighEfficiency;

const
  { NIC capability TLV types (MT_NIC_CAP_*). }
  NicCapabilityMacAddress = 7;
  NicCapabilityPhy = 8;
  NicCapability6Ghz = $18;
  NicCapabilityChipCapability = $20;

  { Command channel widths (CMD_CBW_*). }
  CommandWidth20 = 0;
  CommandWidth40 = 1;
  CommandWidth80 = 2;
  CommandWidth160 = 3;

  { The channel switch reasons. }
  SwitchNormal = 0;
  SwitchScanBypassDpd = 9;

  { STA_REC_* and WTBL_* tags. }
  StationRecordBasic = $00;
  StationRecordRa = $01;
  StationRecordState = $07;
  StationRecordBlockAck = $06;
  StationRecordHt = $09;
  StationRecordVht = $0A;
  StationRecordWtbl = $0D;
  StationRecordHe = $0E;
  StationRecordHardwareAmsdu = $0F;
  StationRecordKeyV2 = $11;
  StationRecordPhy = $15;
  StationRecordHe6Ghz = $17;
  StationRecordHeV2 = $19;
  WtblGeneric = 0;
  WtblRx = 1;
  WtblHt = 2;
  WtblVht = 3;
  WtblHeaderTranslation = 6;
  WtblSmps = 13;
  WtblResetAndSet = 1;

  { UNI_BSS_INFO_* tags. }
  BssInfoBasic = 0;
  BssInfoRlm = 2;
  BssInfoQbss = 15;
  BssInfoPowerSave = 21;
  BssInfoBeaconFilter = 22;

  { conn_type and conn_state. }
  ConnectionInfraStation = $10001;
  ConnectionInfraAccessPoint = $10002;
  ConnectionInfraBroadcast = $10020;
  ConnectionP2pClient = $20001;
  ConnectionP2pGroupOwner = $20002;
  ConnectionStateDisconnect = 0;
  ConnectionStateConnect = 1;
  ConnectionStatePortSecure = 2;
  { sta_rec_state.state (MT76_STA_INFO_STATE_*). }
  StationStateNone = 0;
  StationStateAuthenticated = 1;
  StationStateAssociated = 2;
  ExtraInfoVersion = $01;
  ExtraInfoNew = $02;

  { phy_type bits (PHY_TYPE_BIT_*) and the BSS's phymode (PHY_MODE_*). }
  PhyTypeHrDsss = $01;
  PhyTypeErp = $02;
  PhyTypeOfdm = $08;
  PhyTypeHt = $10;
  PhyTypeVht = $20;
  PhyTypeHe = $40;
  PhyModeA = $01;
  PhyModeB = $02;
  PhyModeG = $04;
  PhyModeGn = $08;
  PhyModeAn = $10;
  PhyModeAc = $20;
  PhyModeAx24 = $40;
  PhyModeAx5 = $80;
  PhyModeExtAx6 = $01;

  { MCU_CIPHER_*. }
  McuCipherNone = 0;
  McuCipherTkip = 4;
  McuCipherCcmp = 5;
  McuCipherCcmp256 = 6;
  McuCipherGcmp = 7;
  McuCipherGcmp256 = 8;
  McuCipherBipCmac128 = 10;

  { ROC request types and TLV tags. }
  RocRequestJoin = 0;
  RocRequestRemainOnChannel = 1;
  RocAcquire = 0;
  RocAbort = 1;

  { The receive filter's bit operations and the beacon bit. }
  RxFilterBitSet = $01;
  RxFilterBitClear = $02;
  RxFilterDropOtherBeacon = $800;
  { mt7921_configure_filter's flags (mt7921.h): MT7921_FILTER_FCSFAIL,
    _CONTROL, _OTHER_BSS (FIF_FCSFAIL, FIF_CONTROL, FIF_OTHER_BSS; never
    asked for here: no monitor mode) and MT7921_FILTER_ENABLE, always
    set. }
  RxFilterFcsFail = $04;
  RxFilterControl = $20;
  RxFilterOtherBss = $40;
  RxFilterEnable = $80000000;

  { Sizes (checked against mt76 by the host test). }
  StationRequestHeaderBytes = 8;
  WtblRequestHeaderBytes = 8;
  ScanRequestBytes = 1186;
  ScanIeCapacity = 600;
  ScanDoneMinimumBytes = 16;
  ChannelInfoBytes = 76;

type
  { What the NIC capability answer gave. }
  TNicCapabilities = record
    HasAddress: Boolean;
    Address: array[0..5] of Byte;
    HasPhy: Boolean;
    Streams: Byte;
    Has2Ghz: Boolean;
    Has5Ghz: Boolean;
    Has6Ghz: Boolean;
    HasHe: Boolean;
    MaximumWidth: Byte;
    ChipCapability: QWord;
  end;

  { A channel as the commands describe it. }
  TMediatekChannel = record
    Channel: Byte;
    { 1: 2.4 GHz, 2: 5 GHz, 3: 6 GHz (the scan and ROC numbering). }
    Band: Byte;
    CenterChannel: Byte;
    Width: Byte;
  end;

  { One entry of the channel domain: the channel and mac80211's flags
    (IEEE80211_CHAN_NO_IR 0x2, RADAR 0x8, NO_HT40PLUS 0x10, MINUS 0x20,
    NO_80MHZ 0x80, NO_160MHZ 0x100). }
  TDomainChannel = record
    Channel: Byte;
    Band: Byte;
    Flags: LongWord;
  end;

  TStationRecordParameters = record
    BssIndex: Byte;
    OwnMacIndex: Byte;
    WlanIndex: Word;
    Enable: Boolean;
    Newly: Boolean;
    { The station is a peer (AP or client) rather than the BSS's own
      broadcast entry. }
    HasPeer: Boolean;
    ConnectionType: LongWord;
    State: Byte;
    Address: array[0..5] of Byte;
    AssociationId: Word;
    Qos: Boolean;
    { What the peer can do. }
    HtCapability: Word;
    HtAmpduParameters: Byte;
    HtMcs: array[0..9] of Byte;
    UseHt: Boolean;
    VhtCapability: LongWord;
    VhtRxMcsMap: Word;
    VhtTxMcsMap: Word;
    UseVht: Boolean;
    { HE: the station's capabilities (IntersectHeCapabilities), and on
      6 GHz its 6 GHz band capabilities. }
    UseHe: Boolean;
    He: THeCapabilities;
    SixGigahertz: Boolean;
    He6GhzCapability: Word;
    PhyType: Byte;
    BasicRates: Word;
    { RA legacy rates: CCK (bits 3-0), OFDM (bits 13-6). }
    LegacyRates: Word;
    ChannelWidth: Byte;
    ReceiveStreams: Byte;
    { This side is the station (to-DS); else an access point. }
    WeAreStation: Boolean;
  end;

  TBssParameters = record
    BssIndex: Byte;
    OwnMacIndex: Byte;
    BandIndex: Byte;
    WmmIndex: Byte;
    Active: Boolean;
    ConnectionType: LongWord;
    ConnectionState: Byte;
    Bssid: array[0..5] of Byte;
    BroadcastWlanIndex: Word;
    StationWlanIndex: Word;
    BeaconInterval: Word;
    DtimPeriod: Byte;
    PhyMode: Byte;
    PhyModeExtended: Byte;
    NonHtBasicPhy: Word;
    Qos: Boolean;
  end;

{ mt7921_mcu_get_nic_capability: the answer's TLVs. }
function ParseNicCapabilities(Data: PByte; Length: Integer; out Capabilities: TNicCapabilities): Boolean;

function BuildEfuseBufferMode(Buffer: PByte): Integer;
function BuildMacEnable(Buffer: PByte; Band: Byte; Enable: Boolean): Integer;
function BuildRtsThreshold(Buffer: PByte; Threshold: LongWord; Band: Byte): Integer;
function BuildRadioLed(Buffer: PByte; Value: Byte): Integer;
function BuildFirmwareLog(Buffer: PByte; Control: Byte): Integer;
{ mt76_connac_mcu_set_channel_domain; Alpha2 "00" for the world. }
function BuildChannelDomain(Buffer: PByte; Capacity: Integer; Code0, Code1: Char;
  const Channels: array of TDomainChannel; Count: Integer): Integer;
{ mt7921_mcu_set_chan_info (76 bytes). Channel switch commands give the
  stream count rather than the mask. }
function BuildChannelInfo(Buffer: PByte; const Channel: TMediatekChannel; AntennaMask: Byte;
  SwitchReason: Byte; ForChannelSwitch: Boolean): Integer;

{ mt76_connac_mcu_uni_add_dev's DEV_INFO_UPDATE. }
function BuildDeviceInfo(Buffer: PByte; OwnMacIndex, BandIndex: Byte; const Address: array of Byte;
  Enable: Boolean): Integer;
{ The BSS's basic record (with the QoS record when WithQos). }
function BuildBssBasic(Buffer: PByte; const Bss: TBssParameters; WithQos: Boolean): Integer;
{ mt76_connac_mcu_uni_set_chctx: the RLM record. }
function BuildBssRlm(Buffer: PByte; BssIndex: Byte; const Channel: TMediatekChannel;
  AntennaMask, ChainMask: Byte): Integer;
function BuildBssPowerSave(Buffer: PByte; BssIndex: Byte; State: Byte): Integer;
function BuildBssBeaconFilter(Buffer: PByte; BssIndex: Byte; BeaconInterval: Word; DtimPeriod: Byte): Integer;
function BuildBssConnected(Buffer: PByte; BssIndex, DtimPeriod: Byte; AssociationId, BeaconInterval: Word): Integer;
function BuildBssAbort(Buffer: PByte; BssIndex: Byte): Integer;
function BuildRxFilter(Buffer: PByte; Filter: LongWord; BitOperation: Byte; BitMap: LongWord): Integer;
{ mt7921_mcu_set_tx with the standard's default WMM parameters. }
function BuildEdca(Buffer: PByte; BssIndex, WmmIndex: Byte; Qos: Boolean): Integer;
{ "KeepFullPwr 0|1" (mt76_connac_mcu_set_deep_sleep). }
function BuildDeepSleep(Buffer: PByte; Enable: Boolean): Integer;

{ mt76_connac_mcu_sta_cmd. Capacity bytes at Buffer. }
function BuildStationRecord(Buffer: PByte; Capacity: Integer; const Station: TStationRecordParameters): Integer;
{ mt76_connac_mcu_add_key: the station's (or the BSS's) key. Remove:
  delete it. BipKey (16 bytes, the CCMP key kept for it) is needed for
  BIP-CMAC-128. 0: the cipher is not done by the hardware. }
function BuildKey(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Remove: Boolean;
  CipherSuite: LongWord; KeyIndex: Byte; Key: PByte; KeyLength: Integer; BipKey: PByte;
  BipKeyIndex: Byte): Integer;
{ The MCU cipher of an RSN cipher suite number (McuCipherNone if none). }
function McuCipherOf(CipherSuite: LongWord): Byte;

{ mt76_connac_mcu_hw_scan. Ssids: up to 4; Elements go after the SSID
  in the probe requests. Returns ScanRequestBytes. }
function BuildScanRequest(Buffer: PByte; Sequence, BssIndex: Byte; Active: Boolean;
  const Ssids: array of ShortString; SsidCount: Integer; const Channels: array of TMediatekChannel;
  ChannelCount: Integer; Elements: PByte; ElementsLength: Integer): Integer;
function BuildCancelScan(Buffer: PByte; Sequence: Byte): Integer;
{ mt76_connac_hw_scan_done: the sequence and the country the firmware
  saw (Alpha2[0] = #0: none). }
function ParseScanDone(Data: PByte; Length: Integer; out Sequence: Byte; out Code0, Code1: Char): Boolean;

{ mt7921_mcu_set_roc / _abort_roc. }
function BuildRoc(Buffer: PByte; BssIndex, Token: Byte; const Channel: TMediatekChannel; Milliseconds: LongWord;
  RequestType: Byte): Integer;
function BuildAbortRoc(Buffer: PByte; BssIndex, Token: Byte): Integer;
{ The ROC grant event (rxd->tlv + 4). }
function ParseRocGrant(Data: PByte; Length: Integer; out Token: Byte; out Milliseconds: LongWord): Boolean;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

function ParseNicCapabilities(Data: PByte; Length: Integer; out Capabilities: TNicCapabilities): Boolean;
var
  Count, Index, Offset, ItemLength: Integer;
  ItemType: LongWord;
begin
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Result := Length >= 4;
  if not Result then
    Exit;
  Count := GetWord(Data, 0);
  Offset := 4;
  for Index := 0 to Count - 1 do
  begin
    if Offset + 8 > Length then
      Break;
    ItemType := GetLong(Data, Offset);
    ItemLength := GetLong(Data, Offset + 4);
    Inc(Offset, 8);
    if (ItemLength < 0) or (Offset + ItemLength > Length) then
      Break;
    case ItemType of
      NicCapabilityMacAddress:
        if ItemLength >= 6 then
        begin
          Move(Data[Offset], Capabilities.Address[0], 6);
          Capabilities.HasAddress := True;
        end;
      NicCapabilityPhy:
        if ItemLength >= 12 then
        begin
          { mt7921_phy_cap: ht, vht, 5g, max_bw, nss, dbdc, tx_ldpc,
            rx_ldpc, tx_stbc, rx_stbc, hw_path, he. }
          Capabilities.HasPhy := True;
          Capabilities.MaximumWidth := Data[Offset + 3];
          Capabilities.Streams := Data[Offset + 4];
          Capabilities.Has2Ghz := (Data[Offset + 10] and 1) <> 0;
          Capabilities.Has5Ghz := (Data[Offset + 10] and 2) <> 0;
          Capabilities.HasHe := Data[Offset + 11] <> 0;
        end;
      NicCapability6Ghz:
        if ItemLength >= 1 then
          Capabilities.Has6Ghz := Data[Offset] <> 0;
      NicCapabilityChipCapability:
        if ItemLength >= 8 then
          Capabilities.ChipCapability := QWord(GetLong(Data, Offset)) or (QWord(GetLong(Data, Offset + 4)) shl 32);
    end;
    Inc(Offset, ItemLength);
  end;
end;

function BuildEfuseBufferMode(Buffer: PByte): Integer;
begin
  { buffer_mode EE_MODE_EFUSE, format EE_FORMAT_WHOLE, len 0. }
  Buffer[0] := 0;
  Buffer[1] := 1;
  Result := 4;
end;

function BuildMacEnable(Buffer: PByte; Band: Byte; Enable: Boolean): Integer;
begin
  Buffer[0] := Ord(Enable);
  Buffer[1] := Band;
  Result := 4;
end;

function BuildRtsThreshold(Buffer: PByte; Threshold: LongWord; Band: Byte): Integer;
begin
  Buffer[0] := 1;
  Buffer[1] := Band;
  PutLong(Buffer, 4, Threshold);
  PutLong(Buffer, 8, 2);
  Result := 12;
end;

function BuildRadioLed(Buffer: PByte; Value: Byte): Integer;
begin
  Buffer[0] := Value;
  Result := 4;
end;

function BuildFirmwareLog(Buffer: PByte; Control: Byte): Integer;
begin
  Buffer[0] := Control;
  Result := 4;
end;

function BuildChannelDomain(Buffer: PByte; Capacity: Integer; Code0, Code1: Char;
  const Channels: array of TDomainChannel; Count: Integer): Integer;
var
  Index, Offset: Integer;
  Counts: array[1..3] of Byte;
  Band: Byte;
begin
  Result := 0;
  if Capacity < 12 + Count * 8 then
    Exit;
  Buffer[0] := Ord(Code0);
  Buffer[1] := Ord(Code1);
  { bw_2g BW_20_40M, bw_5g and bw_6g BW_20_40_80_160M. }
  Buffer[4] := 0;
  Buffer[5] := 3;
  Buffer[6] := 3;
  Counts[1] := 0;
  Counts[2] := 0;
  Counts[3] := 0;
  Offset := 12;
  { 2.4 GHz first, then 5, then 6 (as the bands are walked). }
  for Band := 1 to 3 do
    for Index := 0 to Count - 1 do
      if Channels[Index].Band = Band then
      begin
        PutWord(Buffer, Offset, Channels[Index].Channel);
        PutLong(Buffer, Offset + 4, Channels[Index].Flags);
        Inc(Offset, 8);
        Inc(Counts[Band]);
      end;
  Buffer[8] := Counts[1];
  Buffer[9] := Counts[2];
  Buffer[10] := Counts[3];
  Result := Offset;
end;

function BitCount(Value: Byte): Byte;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

function BuildChannelInfo(Buffer: PByte; const Channel: TMediatekChannel; AntennaMask: Byte;
  SwitchReason: Byte; ForChannelSwitch: Boolean): Integer;
begin
  Buffer[0] := Channel.Channel;
  Buffer[1] := Channel.CenterChannel;
  Buffer[2] := Channel.Width;
  Buffer[3] := BitCount(AntennaMask);
  if ForChannelSwitch then
    Buffer[4] := BitCount(AntennaMask)
  else
    Buffer[4] := AntennaMask;
  Buffer[5] := SwitchReason;
  Buffer[6] := 0;
  { channel_band: NL80211_BAND_2GHZ 0, 5GHZ 1, 6GHZ 2. }
  Buffer[10] := Channel.Band - 1;
  Result := ChannelInfoBytes;
end;

function BuildDeviceInfo(Buffer: PByte; OwnMacIndex, BandIndex: Byte; const Address: array of Byte;
  Enable: Boolean): Integer;
var
  Index: Integer;
begin
  Buffer[0] := OwnMacIndex;
  Buffer[1] := BandIndex;
  { DEV_INFO_ACTIVE, 12 bytes. }
  PutWord(Buffer, 4, 0);
  PutWord(Buffer, 6, 12);
  Buffer[8] := Ord(Enable);
  Buffer[9] := 0;
  for Index := 0 to 5 do
    Buffer[10 + Index] := Address[Index];
  Result := 16;
end;

function BuildBssBasic(Buffer: PByte; const Bss: TBssParameters; WithQos: Boolean): Integer;
var
  Tlv: PByte;
begin
  Buffer[0] := Bss.BssIndex;
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, BssInfoBasic);
  PutWord(Tlv, 2, 32);
  Tlv[4] := Ord(Bss.Active);
  Tlv[5] := Bss.OwnMacIndex;
  if Bss.OwnMacIndex > $10 then
    Tlv[6] := 0
  else
    Tlv[6] := Bss.OwnMacIndex;
  Tlv[7] := Bss.BandIndex;
  PutLong(Tlv, 8, Bss.ConnectionType);
  Tlv[12] := Bss.ConnectionState;
  Tlv[13] := Bss.WmmIndex;
  Move(Bss.Bssid[0], Tlv[14], 6);
  PutWord(Tlv, 20, Bss.BroadcastWlanIndex);
  PutWord(Tlv, 22, Bss.BeaconInterval);
  Tlv[24] := Bss.DtimPeriod;
  Tlv[25] := Bss.PhyMode;
  PutWord(Tlv, 26, Bss.StationWlanIndex);
  PutWord(Tlv, 28, Bss.NonHtBasicPhy);
  Tlv[30] := Bss.PhyModeExtended;
  Tlv[31] := 0;
  Result := 36;
  if WithQos then
  begin
    Tlv := Buffer + 36;
    PutWord(Tlv, 0, BssInfoQbss);
    PutWord(Tlv, 2, 8);
    Tlv[4] := Ord(Bss.Qos);
    Result := 44;
  end;
end;

function BuildBssRlm(Buffer: PByte; BssIndex: Byte; const Channel: TMediatekChannel;
  AntennaMask, ChainMask: Byte): Integer;
var
  Tlv: PByte;
begin
  Buffer[0] := BssIndex;
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, BssInfoRlm);
  PutWord(Tlv, 2, 16);
  Tlv[4] := Channel.Channel;
  Tlv[5] := Channel.CenterChannel;
  Tlv[6] := 0;
  Tlv[7] := Channel.Width;
  Tlv[8] := BitCount(AntennaMask);
  Tlv[9] := ChainMask;
  Tlv[10] := 1;
  { ht_op_info: HT 40 MHz allowed, except at 20 MHz. }
  if Channel.Width = CommandWidth20 then
    Tlv[11] := 0
  else
    Tlv[11] := 4;
  if Channel.Channel < Channel.CenterChannel then
    Tlv[12] := 1
  else if Channel.Channel > Channel.CenterChannel then
    Tlv[12] := 3
  else
    Tlv[12] := 0;
  { band: NL80211_BAND_*. }
  Tlv[13] := Channel.Band - 1;
  Result := 20;
end;

function BuildBssPowerSave(Buffer: PByte; BssIndex: Byte; State: Byte): Integer;
begin
  Buffer[0] := BssIndex;
  PutWord(Buffer, 4, BssInfoPowerSave);
  PutWord(Buffer, 6, 8);
  Buffer[8] := State;
  Result := 12;
end;

function BuildBssBeaconFilter(Buffer: PByte; BssIndex: Byte; BeaconInterval: Word; DtimPeriod: Byte): Integer;
begin
  Buffer[0] := BssIndex;
  PutWord(Buffer, 4, BssInfoBeaconFilter);
  PutWord(Buffer, 6, 8);
  PutWord(Buffer, 8, BeaconInterval);
  Buffer[10] := DtimPeriod;
  Result := 12;
end;

function BuildBssConnected(Buffer: PByte; BssIndex, DtimPeriod: Byte; AssociationId, BeaconInterval: Word): Integer;
begin
  Buffer[0] := BssIndex;
  Buffer[1] := DtimPeriod;
  PutWord(Buffer, 2, AssociationId);
  PutWord(Buffer, 4, BeaconInterval);
  Result := 12;
end;

function BuildBssAbort(Buffer: PByte; BssIndex: Byte): Integer;
begin
  Buffer[0] := BssIndex;
  Result := 4;
end;

function BuildRxFilter(Buffer: PByte; Filter: LongWord; BitOperation: Byte; BitMap: LongWord): Integer;
begin
  if Filter <> 0 then
    Buffer[4] := 1
  else
    Buffer[4] := 2;
  PutLong(Buffer, 8, Filter);
  PutLong(Buffer, 12, BitMap);
  Buffer[16] := BitOperation;
  Result := 68;
end;

function BuildEdca(Buffer: PByte; BssIndex, WmmIndex: Byte; Qos: Boolean): Integer;
const
  { mac80211's AC order (VO, VI, BE, BK): AIFSN, CWmin, CWmax, TXOP
    (32 us), the 802.11 defaults for a station. }
  Aifs: array[0..3] of Word = (2, 2, 3, 7);
  CwMin: array[0..3] of Word = (3, 7, 15, 15);
  CwMax: array[0..3] of Word = (7, 15, 1023, 1023);
  Txop: array[0..3] of Word = (47, 94, 0, 0);
  ToAci: array[0..3] of Integer = (1, 0, 2, 3);
var
  Ac: Integer;
  Entry: PByte;
begin
  for Ac := 0 to 3 do
  begin
    Entry := Buffer + ToAci[Ac] * 10;
    PutWord(Entry, 0, CwMin[Ac]);
    PutWord(Entry, 2, CwMax[Ac]);
    PutWord(Entry, 4, Txop[Ac]);
    PutWord(Entry, 6, Aifs[Ac]);
  end;
  Buffer[40] := BssIndex;
  Buffer[41] := Ord(Qos);
  Buffer[42] := WmmIndex;
  Result := 44;
end;

function BuildDeepSleep(Buffer: PByte; Enable: Boolean): Integer;
const
  Text: PChar = 'KeepFullPwr 0';
var
  Index: Integer;
begin
  { mt76_connac_config: id, type, resp_type, data_size, resv, data[320]. }
  for Index := 0 to 12 do
    Buffer[8 + Index] := Ord(Text[Index]);
  if not Enable then
    Buffer[8 + 12] := Ord('1');
  Result := 328;
end;

{ --- Station records --------------------------------------------------------------- }

type
  TRecordWriter = record
    Buffer: PByte;
    Capacity: Integer;
    Length: Integer;
    Failed: Boolean;
  end;

function AddTlv(var Writer: TRecordWriter; Tag, Size: Integer; CountAt: Integer; OuterAt: Integer): PByte;
begin
  if Writer.Length + Size > Writer.Capacity then
  begin
    Writer.Failed := True;
    Exit(Writer.Buffer);
  end;
  Result := Writer.Buffer + Writer.Length;
  FillChar(Result^, Size, 0);
  PutWord(Result, 0, Tag);
  PutWord(Result, 2, Size);
  Inc(Writer.Length, Size);
  { tlv_num of the header that counts it (sta_req_hdr or wtbl_req_hdr,
    both at offset 2), and the enclosing record's length. }
  PutWord(Writer.Buffer, CountAt + 2, GetWord(Writer.Buffer, CountAt + 2) + 1);
  if OuterAt >= 0 then
    PutWord(Writer.Buffer, OuterAt + 2, GetWord(Writer.Buffer, OuterAt + 2) + Size);
end;

function BuildStationRecord(Buffer: PByte; Capacity: Integer; const Station: TStationRecordParameters): Integer;
var
  Writer: TRecordWriter;
  Tlv: PByte;
  WtblAt, WtblHeaderAt: Integer;
  AmpduFactor: Byte;
begin
  Result := 0;
  if Capacity < StationRequestHeaderBytes then
    Exit;
  Writer.Buffer := Buffer;
  Writer.Capacity := Capacity;
  Writer.Failed := False;
  { sta_req_hdr. }
  FillChar(Buffer^, StationRequestHeaderBytes, 0);
  Buffer[0] := Station.BssIndex;
  Buffer[1] := Station.WlanIndex and $FF;
  Buffer[4] := 1;
  if Station.HasPeer then
    Buffer[5] := Station.OwnMacIndex
  else
    Buffer[5] := $0E;
  Buffer[6] := (Station.WlanIndex shr 8) and $07;
  Writer.Length := StationRequestHeaderBytes;

  { mt76_connac_mcu_sta_basic_tlv: with the firmware's offload (the
    MT7921 family), only for a peer. }
  if Station.HasPeer then
  begin
    Tlv := AddTlv(Writer, StationRecordBasic, 20, 0, -1);
    PutWord(Tlv, 18, ExtraInfoVersion);
    if Station.Enable then
    begin
      Tlv[8] := ConnectionStatePortSecure;
      if Station.Newly then
        PutWord(Tlv, 18, ExtraInfoVersion or ExtraInfoNew);
    end
    else
      Tlv[8] := ConnectionStateDisconnect;
    PutLong(Tlv, 4, Station.ConnectionType);
    PutWord(Tlv, 10, Station.AssociationId);
    Move(Station.Address[0], Tlv[12], 6);
    Tlv[9] := Ord(Station.Qos);
  end;

  if Station.HasPeer and Station.Enable then
  begin
    { mt76_connac_mcu_sta_tlv. }
    if Station.UseHt then
    begin
      Tlv := AddTlv(Writer, StationRecordHt, 8, 0, -1);
      PutWord(Tlv, 4, Station.HtCapability);
    end;
    if Station.UseVht then
    begin
      Tlv := AddTlv(Writer, StationRecordVht, 16, 0, -1);
      PutLong(Tlv, 4, Station.VhtCapability);
      PutWord(Tlv, 8, Station.VhtRxMcsMap);
      PutWord(Tlv, 10, Station.VhtTxMcsMap);
    end;
    if Station.UseHe then
    begin
      Tlv := AddTlv(Writer, StationRecordHe, StationHeBytes, 0, -1);
      FillStationHe(Tlv, Station.He, Station.ChannelWidth = CommandWidth160);
      Tlv := AddTlv(Writer, StationRecordHeV2, StationHeV2Bytes, 0, -1);
      FillStationHeV2(Tlv, Station.He, Station.ChannelWidth = CommandWidth160);
      if Station.SixGigahertz and (Station.State = StationStateAssociated) then
      begin
        Tlv := AddTlv(Writer, StationRecordHe6Ghz, StationHe6GhzBytes, 0, -1);
        FillStationHe6Ghz(Tlv, Station.He6GhzCapability);
      end;
    end;
    Tlv := AddTlv(Writer, StationRecordPhy, 12, 0, -1);
    PutWord(Tlv, 4, Station.BasicRates);
    Tlv[6] := Station.PhyType;
    if Station.UseHt then
      Tlv[7] := Station.HtAmpduParameters and $1F;
    Tlv := AddTlv(Writer, StationRecordRa, 16, 0, -1);
    PutWord(Tlv, 4, Station.LegacyRates);
    if Station.UseHt then
      Move(Station.HtMcs[0], Tlv[6], 10);
    Tlv := AddTlv(Writer, StationRecordState, 12, 0, -1);
    Tlv[8] := Station.State;
    if Station.UseVht then
      Tlv[9] := Station.ChannelWidth or (((Station.ReceiveStreams - 1) and 7) shl 4);
  end;

  { STA_REC_WTBL with the WTBL request inside. }
  WtblAt := Writer.Length;
  AddTlv(Writer, StationRecordWtbl, 4, 0, -1);
  WtblHeaderAt := Writer.Length;
  if Writer.Length + WtblRequestHeaderBytes > Capacity then
    Exit;
  FillChar(Buffer[WtblHeaderAt], WtblRequestHeaderBytes, 0);
  Buffer[WtblHeaderAt] := Station.WlanIndex and $FF;
  Buffer[WtblHeaderAt + 1] := WtblResetAndSet;
  Buffer[WtblHeaderAt + 4] := (Station.WlanIndex shr 8) and $07;
  Inc(Writer.Length, WtblRequestHeaderBytes);
  PutWord(Buffer, WtblAt + 2, GetWord(Buffer, WtblAt + 2) + WtblRequestHeaderBytes);
  if Station.Enable then
  begin
    { mt76_connac_mcu_wtbl_generic_tlv. }
    Tlv := AddTlv(Writer, WtblGeneric, 20, WtblHeaderAt, WtblAt);
    if Station.HasPeer then
    begin
      Move(Station.Address[0], Tlv[4], 6);
      Tlv[10] := Station.OwnMacIndex;
      Tlv[13] := Ord(Station.Qos);
      PutWord(Tlv, 16, Station.AssociationId);
    end
    else
    begin
      Move(Station.Address[0], Tlv[4], 6);
      Tlv[10] := $0E;
    end;
    Tlv := AddTlv(Writer, WtblRx, 12, WtblHeaderAt, WtblAt);
    if Station.HasPeer then
      Tlv[5] := Ord(Station.WeAreStation)
    else
      Tlv[5] := 1;
    Tlv[6] := 1;
    Tlv[7] := 1;
    { mt76_connac_mcu_wtbl_hdr_trans_tlv: no receive translation. }
    Tlv := AddTlv(Writer, WtblHeaderTranslation, 8, WtblHeaderAt, WtblAt);
    if Station.WeAreStation then
      Tlv[4] := 1
    else
      Tlv[5] := 1;
    Tlv[6] := 1;
    if Station.HasPeer then
    begin
      { mt76_connac_mcu_wtbl_ht_tlv. }
      AmpduFactor := Station.HtAmpduParameters and 3;
      if Station.UseHt then
      begin
        Tlv := AddTlv(Writer, WtblHt, 12, WtblHeaderAt, WtblAt);
        Tlv[4] := 1;
        Tlv[5] := Ord((Station.HtCapability and $0001) <> 0);
        if Station.UseVht and (((Station.VhtCapability shr 23) and 7) > AmpduFactor) then
          AmpduFactor := (Station.VhtCapability shr 23) and 7;
        Tlv[6] := AmpduFactor;
        Tlv[7] := (Station.HtAmpduParameters shr 2) and 7;
      end;
      if Station.UseVht then
      begin
        Tlv := AddTlv(Writer, WtblVht, 12, WtblHeaderAt, WtblAt);
        Tlv[4] := Ord((Station.VhtCapability and $10) <> 0);
        Tlv[6] := 1;
      end;
      AddTlv(Writer, WtblSmps, 8, WtblHeaderAt, WtblAt);
    end;
  end;
  if Writer.Failed then
    Exit(0);
  Result := Writer.Length;
end;

function McuCipherOf(CipherSuite: LongWord): Byte;
begin
  case CipherSuite of
    2: Result := McuCipherTkip;
    4: Result := McuCipherCcmp;
    6: Result := McuCipherBipCmac128;
    8: Result := McuCipherGcmp;
    9: Result := McuCipherGcmp256;
    10: Result := McuCipherCcmp256;
  else
    Result := McuCipherNone;
  end;
end;

function BuildKey(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Remove: Boolean;
  CipherSuite: LongWord; KeyIndex: Byte; Key: PByte; KeyLength: Integer; BipKey: PByte;
  BipKeyIndex: Byte): Integer;
var
  Section, Entry: PByte;
  Cipher: Byte;
  SectionLength: Integer;
begin
  Result := 0;
  Cipher := McuCipherOf(CipherSuite);
  if not Remove and ((Cipher = McuCipherNone) or (KeyLength > 32)) then
    Exit;
  FillChar(Buffer^, StationRequestHeaderBytes + 80, 0);
  Buffer[0] := BssIndex;
  Buffer[1] := WlanIndex and $FF;
  PutWord(Buffer, 2, 1);
  Buffer[4] := 1;
  Buffer[5] := OwnMacIndex;
  Buffer[6] := (WlanIndex shr 8) and $07;
  Section := Buffer + StationRequestHeaderBytes;
  { sta_rec_sec: tag, len, add, n_cipher, rsv, key[2] (36 bytes each). }
  PutWord(Section, 0, StationRecordKeyV2);
  Section[4] := Ord(not Remove);
  SectionLength := 80;
  if Remove then
  begin
    Section[5] := 0;
    SectionLength := 8;
  end
  else if Cipher = McuCipherBipCmac128 then
  begin
    if BipKey = nil then
      Exit;
    Entry := Section + 8;
    Entry[0] := McuCipherCcmp;
    Entry[1] := 36;
    Entry[2] := BipKeyIndex;
    Entry[3] := 16;
    Move(BipKey^, Entry[4], 16);
    Entry := Section + 44;
    Entry[0] := McuCipherBipCmac128;
    Entry[1] := 36;
    Entry[3] := 16;
    Move(Key^, Entry[4], 16);
    Section[5] := 2;
  end
  else
  begin
    Entry := Section + 8;
    Entry[0] := Cipher;
    Entry[1] := 36;
    Entry[2] := KeyIndex;
    Entry[3] := KeyLength;
    Move(Key^, Entry[4], KeyLength);
    if (Cipher = McuCipherTkip) and (KeyLength >= 32) then
    begin
      { The receive and transmit MIC keys swapped. }
      Move(Key[24], Entry[4 + 16], 8);
      Move(Key[16], Entry[4 + 24], 8);
    end;
    Section[5] := 1;
    SectionLength := 80 - 36;
  end;
  PutWord(Section, 2, SectionLength);
  Result := StationRequestHeaderBytes + SectionLength;
end;

{ --- Scan and ROC ---------------------------------------------------------------- }

function BuildScanRequest(Buffer: PByte; Sequence, BssIndex: Byte; Active: Boolean;
  const Ssids: array of ShortString; SsidCount: Integer; const Channels: array of TMediatekChannel;
  ChannelCount: Integer; Elements: PByte; ElementsLength: Integer): Integer;
const
  SsidsAt = 8;
  ProbeDelayAt = 8 + 4 * 36;
  ChannelTypeAt = ProbeDelayAt + 6;
  ChannelsAt = ChannelTypeAt + 2;
  IesLengthAt = ChannelsAt + 64;
  IesAt = IesLengthAt + 2;
  ExtChannelsNumberAt = IesAt + ScanIeCapacity;
  ExtChannelsAt = ExtChannelsNumberAt + 4;
  SsidTypeExtAt = ScanRequestBytes - 1;
var
  Index, Named, Count: Integer;
  Entry: PByte;
begin
  FillChar(Buffer^, ScanRequestBytes, 0);
  Buffer[0] := Sequence and $7F;
  Buffer[1] := BssIndex;
  Named := 0;
  for Index := 0 to SsidCount - 1 do
  begin
    if (Index >= Length(Ssids)) or (Named >= 4) or (System.Length(Ssids[Index]) = 0) then
      Continue;
    Entry := Buffer + SsidsAt + Named * 36;
    PutLong(Entry, 0, System.Length(Ssids[Index]));
    Move(Ssids[Index][1], Entry[4], System.Length(Ssids[Index]));
    Inc(Named);
  end;
  if Active then
  begin
    Buffer[2] := 1;
    Buffer[5] := 2;
  end;
  if Named > 0 then
  begin
    Buffer[3] := $04;
    Buffer[SsidTypeExtAt] := $01;
  end
  else
    Buffer[3] := $01;
  Buffer[4] := Named;
  { SCAN_FUNC_SPLIT_SCAN on connac2; version 1 (fields after the IEs). }
  Buffer[6] := $20;
  Buffer[7] := 1;
  { Dwell times 0: the firmware's own (connac2). }
  Count := ChannelCount;
  if (Count <= 0) or (Count > 64) then
    Buffer[ChannelTypeAt] := 0
  else
  begin
    Buffer[ChannelTypeAt] := 4;
    if Count > 32 then
    begin
      Buffer[ChannelTypeAt + 1] := 32;
      Buffer[ExtChannelsNumberAt] := Count - 32;
    end
    else
      Buffer[ChannelTypeAt + 1] := Count;
    for Index := 0 to Count - 1 do
    begin
      if Index >= 32 then
        Entry := Buffer + ExtChannelsAt + (Index - 32) * 2
      else
        Entry := Buffer + ChannelsAt + Index * 2;
      Entry[0] := Channels[Index].Band;
      Entry[1] := Channels[Index].Channel;
    end;
  end;
  if ElementsLength > ScanIeCapacity then
    ElementsLength := ScanIeCapacity;
  if ElementsLength > 0 then
  begin
    Move(Elements^, Buffer[IesAt], ElementsLength);
    PutWord(Buffer, IesLengthAt, ElementsLength);
  end;
  Result := ScanRequestBytes;
end;

function BuildCancelScan(Buffer: PByte; Sequence: Byte): Integer;
begin
  Buffer[0] := Sequence;
  Result := 4;
end;

function ParseScanDone(Data: PByte; Length: Integer; out Sequence: Byte; out Code0, Code1: Char): Boolean;
begin
  Sequence := 0;
  Code0 := #0;
  Code1 := #0;
  Result := Length >= ScanDoneMinimumBytes;
  if not Result then
    Exit;
  Sequence := Data[0];
  { alpha2 after seq_num, sparse_channel_num, sparse_channel (2),
    complete_channel_num, current_state, version, pad, beacon_scan_num
    (4), pno_enabled, pad2 (3), sparse_channel_valid_num. }
  Code0 := Char(Data[17]);
  Code1 := Char(Data[18]);
  Result := Length >= 19;
end;

function BuildRoc(Buffer: PByte; BssIndex, Token: Byte; const Channel: TMediatekChannel; Milliseconds: LongWord;
  RequestType: Byte): Integer;
var
  Tlv: PByte;
begin
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, RocAcquire);
  PutWord(Tlv, 2, 24);
  Tlv[4] := BssIndex;
  Tlv[5] := Token;
  Tlv[6] := Channel.Channel;
  if Channel.Channel < Channel.CenterChannel then
    Tlv[7] := 1
  else if Channel.Channel > Channel.CenterChannel then
    Tlv[7] := 3;
  Tlv[8] := Channel.Band;
  Tlv[9] := CommandWidth20;
  Tlv[10] := Channel.CenterChannel;
  Tlv[12] := CommandWidth20;
  Tlv[13] := Channel.CenterChannel;
  Tlv[15] := RequestType;
  PutLong(Tlv, 16, Milliseconds);
  Tlv[20] := $FF;
  Result := 28;
end;

function BuildAbortRoc(Buffer: PByte; BssIndex, Token: Byte): Integer;
var
  Tlv: PByte;
begin
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, RocAbort);
  PutWord(Tlv, 2, 12);
  Tlv[4] := BssIndex;
  Tlv[5] := Token;
  Tlv[6] := $FF;
  Result := 16;
end;

function ParseRocGrant(Data: PByte; Length: Integer; out Token: Byte; out Milliseconds: LongWord): Boolean;
begin
  Token := 0;
  Milliseconds := 0;
  Result := (Length >= 20) and (GetWord(Data, 0) = 0);
  if not Result then
    Exit;
  Token := Data[5];
  Milliseconds := GetLong(Data, 16);
end;

end.
