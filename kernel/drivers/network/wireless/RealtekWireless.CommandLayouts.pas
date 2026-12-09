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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  The H2C commands a station role needs, built as rtw89's fw.c and
  cam.c build them for the AX chips: the role (rtw89_fw_h2c_role_maintain),
  the join information (rtw89_fw_h2c_join_info), the address and BSSID
  CAM entry (rtw89_fw_h2c_cam with rtw89_cam_fill_addr_cam_info and
  rtw89_cam_fill_bssid_cam_info, version 0), the CMAC control table
  (the default and association tables, H2C_FUNC_MAC_CCTLINFO_UD), the
  MAC ID pause, packet offload, the scan channel list and the scan
  offload (rtw89_fw_h2c_scan_list_offload_ax, _scan_offload_ax), the
  rate adaptation (rtw89_fw_h2c_ra) and the BA CAM. Pure: host tested
  against rtw89's masks (make-rtw89-layouts.py).
}
unit RealtekWireless.CommandLayouts;

{$mode objfpc}
{$pointermath on}

interface

const
  { H2C classes and functions of the MAC category. }
  ClassFrameExchange = $5;
  FunctionCmacTable = $2;
  ClassAddressCam = $6;
  FunctionAddressCamUpdate = $0;
  ClassMediaReport = $8;
  FunctionJoinInfo = $0;
  FunctionRoleMaintain = $4;
  ClassFirmwareOffload = $9;
  FunctionPacketOffload = $1;
  FunctionMacIdPause = $8;
  FunctionAddScanChannels = $16;
  FunctionScanOffload = $17;
  ClassSecurityCam = $A;
  FunctionSecurityCamUpdate = $1;
  ClassBaCam = $C;
  FunctionBaCam = $0;
  { The outsource category's rate adaptation. }
  ClassRateAdaptation = $1;
  FunctionRateAdaptationMacId = $0;

  { C2H: the offload class and its scan and packet responses. }
  C2hClassOffload = $1;
  C2hFunctionPacketOffload = $2;
  C2hFunctionScanOffload = $9;

  { enum rtw89_upd_mode, rtw89_self_role, rtw89_wifi_role,
    rtw89_net_type. }
  RoleCreate = 0;
  RoleRemove = 1;
  RoleInfoChange = 3;
  RoleConnectDisconnect = 4;
  SelfRoleClient = 0;
  WifiRoleStation = 1;
  NetTypeNoLink = 0;
  NetTypeInfrastructure = 2;

  AddressCamWords = 15;
  CmacTableBytes = 68;
  ScanChannelBytes = 28;
  ScanOffloadBytes = 28;
  { RTW89_SCAN_LIST_LIMIT_AX: (2048 / 28) - 4. }
  ScanChannelsPerCommand = 69;
  NoProbePacket = $FF;
  MaximumScanProbes = 8;

  { enum rtw89_scanofld_notify_reason. }
  ScanNotifyEnterChannel = 3;
  ScanNotifyLeaveChannel = 4;
  ScanNotifyEnd = 5;
  ScanNotifyEnterOperating = 8;
  ScanNotifyLeaveOperating = 9;

  { enum rtw89_sec_key_type. }
  KeyTypeCcmp128 = 6;
  KeyTypeCcmp256 = 7;
  KeyTypeGcmp128 = 8;
  KeyTypeGcmp256 = 9;
  KeyTypeBipCcmp128 = 10;

  { RTW89_HW_RATE_CCK1, _OFDM6. }
  HardwareRateCck1 = $0;
  HardwareRateOfdm6 = $4;

type
  TAddressCamWords = array[0..AddressCamWords - 1] of LongWord;

  { What rtw89_cam_fill_addr_cam_info and _bssid_cam_info take from the
    interface and its CAM entries. }
  TAddressCamInfo = record
    CamIndex: Byte;
    Valid: Boolean;
    NetType: Byte;
    MacId: Byte;
    Port: Byte;
    BssidCamIndex: Byte;
    BssidValid: Boolean;
    AssociationId: Word;
    Trigger: Boolean;
    BssColor: Byte;
    { Our address (SMA) and the access point's (TMA, BSSID). }
    Own: array[0..5] of Byte;
    Peer: array[0..5] of Byte;
    { Security CAM entries: valid bits, key IDs and indexes. }
    SecurityValid: Byte;
    SecurityKeyIds: array[0..6] of Byte;
    SecurityEntries: array[0..6] of Byte;
  end;

  TCmacField = record
    Index: Byte;
    Mask: LongWord;
  end;

  TScanChannel = record
    Period: Byte;
    Dwell: Byte;
    Center: Byte;
    Primary: Byte;
    Width: Byte;
    Band: Byte;
    NotifyAction: Byte;
    ProbeCount: Byte;
    Transmit: Boolean;
    PauseData: Boolean;
    Dfs: Boolean;
    TransmitNull: Boolean;
    RandomSequence: Boolean;
    ProbeIds: array[0..MaximumScanProbes - 1] of Byte;
  end;

  TScanOffload = record
    MacId: Byte;
    Port: Byte;
    Enable: Boolean;
    { Come back to the operating channel between scan channels. }
    TargetChannelMode: Boolean;
    TargetBand, TargetWidth, TargetPrimary, TargetCenter: Byte;
  end;

  TRateAdaptation = record
    Mode: Byte;
    BandwidthCapability: Byte;
    MacId: Byte;
    Dcm: Boolean;
    InitialRateLevel: Byte;
    UpdateAll: Boolean;
    ShortGuardInterval: Boolean;
    Ldpc: Boolean;
    Stbc: Boolean;
    Streams: Byte;
    GiLtf: Byte;
    Mask: QWord;
  end;

const
  CmacTxPowerMode: TCmacField = (Index: 5; Mask: $E00);
  CmacTxPathEnable: TCmacField = (Index: 6; Mask: $F0000);
  CmacPathMapA: TCmacField = (Index: 6; Mask: $300000);
  CmacPathMapB: TCmacField = (Index: 6; Mask: $C00000);
  CmacPathMapC: TCmacField = (Index: 6; Mask: $3000000);
  CmacPathMapD: TCmacField = (Index: 6; Mask: $C000000);
  CmacAntennaSelectA: TCmacField = (Index: 6; Mask: $10000000);
  CmacAntennaSelectB: TCmacField = (Index: 6; Mask: $20000000);
  CmacAntennaSelectC: TCmacField = (Index: 6; Mask: $40000000);
  CmacAntennaSelectD: TCmacField = (Index: 6; Mask: $80000000);
  CmacManagementReport: TCmacField = (Index: 1; Mask: $200000);
  CmacDopplerControl: TCmacField = (Index: 7; Mask: $C0000);
  CmacTxPowerTolerance: TCmacField = (Index: 7; Mask: $F000000);
  CmacDisableRtsFallback: TCmacField = (Index: 1; Mask: $2000000);
  CmacDisableDataFallback: TCmacField = (Index: 1; Mask: $4000000);
  CmacRtsRetryLowestRate: TCmacField = (Index: 2; Mask: $F0000000);
  CmacRtsTxCountLimitSelect: TCmacField = (Index: 2; Mask: $800);
  CmacDataTxCountLimitSelect: TCmacField = (Index: 3; Mask: $40);
  CmacUplinkDownlink: TCmacField = (Index: 7; Mask: $20000);
  CmacMultiPortId: TCmacField = (Index: 5; Mask: $7);
  CmacNominalPadding: TCmacField = (Index: 7; Mask: $300000);
  CmacNominalPadding40: TCmacField = (Index: 7; Mask: $C00000);
  CmacNominalPadding80: TCmacField = (Index: 7; Mask: $C0000000);
  CmacNominalPadding160: TCmacField = (Index: 8; Mask: $30000000);
  CmacBsrQueueSizeFormat: TCmacField = (Index: 6; Mask: $2000);
  CmacDataDcm: TCmacField = (Index: 5; Mask: $1000);

{ The field under Mask set to Value. }
function FieldValue(Mask, Value: LongWord): LongWord;
function RoleMaintainWord(MacId, SelfRole, UpdateMode, WifiRole, Band, Port: Byte): LongWord;
function JoinInfoWord(MacId: Byte; Disconnect: Boolean; Band, Wmm: Byte; Trigger: Boolean; Port, NetType, WifiRole,
  SelfRole: Byte): LongWord;
procedure FillAddressCam(const Info: TAddressCamInfo; out Words: TAddressCamWords);
{ SET_CTRL_INFO_MACID/OPERATION and SET_CMC_TBL_*: Table is
  CmacTableBytes (the 8 value words, then their 8 mask words). }
procedure StartCmacTable(Table: PByte; MacId: Byte);
procedure SetCmacField(Table: PByte; const Field: TCmacField; Value: LongWord);
{ rtw89_fw_h2c_default_cmac_tbl (two TX paths, no TX reports). }
procedure FillDefaultCmacTable(Table: PByte; MacId: Byte);
{ rtw89_fw_h2c_assoc_cmac_tbl for a station: the lowest RTS rate of the
  band, the HE padding (rtw89's nominal packet padding per width). }
procedure FillAssociationCmacTable(Table: PByte; MacId, Port: Byte; Band2Ghz, He: Boolean; Padding: Byte);
{ rtw89_fw_macid_pause_grp: 4 pause words, then 4 mask words. }
procedure FillMacIdPause(Buffer: PByte; MacId: Byte; Pause: Boolean);
{ The packet offload command's first word (index, operation, length). }
function PacketOffloadWord(Id, Operation: Byte; Length: Word): LongWord;
{ rtw89_h2c_chinfo: the 4-byte header and Count elements; the bytes. }
function FillScanChannels(Buffer: PByte; const Channels: array of TScanChannel; First, Count: Integer): Integer;
procedure FillScanOffload(Buffer: PByte; const Offload: TScanOffload);
procedure FillRateAdaptation(Buffer: PByte; const Info: TRateAdaptation);
{ rtw89_fw_h2c_ba_cam (v0): the TID's BA session for MAC ID. }
procedure FillBaCam(Buffer: PByte; Valid: Boolean; MacId, EntryIndex, Tid: Byte; WindowSize: Word;
  StartSequence: Word);
{ rtw89_cam_get_sec_key_cmd: a security CAM entry (H2C_SEC_CAM_LEN, 24
  bytes) of KeyType (rtw89_sec_key_type) with the key's first 16 bytes
  (Extension: the second half of a 256-bit key, at Index + 1). }
procedure FillSecurityCam(Buffer: PByte; Index, KeyType: Byte; Extension: Boolean; Key: PByte);

implementation

uses
  IntelWireless.Bytes,
  RealtekWireless.Descriptors;

function LowestBitOf(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask <> 0) and ((Mask and 1) = 0) do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function FieldValue(Mask, Value: LongWord): LongWord;
begin
  Result := (Value shl LowestBitOf(Mask)) and Mask;
end;

function RoleMaintainWord(MacId, SelfRole, UpdateMode, WifiRole, Band, Port: Byte): LongWord;
begin
  { RTW89_H2C_ROLE_MAINTAIN_W0: MACID 7:0, SELF_ROLE 9:8, UPD_MODE 12:10,
    WIFI_ROLE 16:13, BAND 18:17, PORT 21:19. }
  Result := FieldValue($FF, MacId) or FieldValue($300, SelfRole) or FieldValue($1C00, UpdateMode) or
    FieldValue($1E000, WifiRole) or FieldValue($60000, Band) or FieldValue($380000, Port);
end;

function JoinInfoWord(MacId: Byte; Disconnect: Boolean; Band, Wmm: Byte; Trigger: Boolean; Port, NetType, WifiRole,
  SelfRole: Byte): LongWord;
begin
  { RTW89_H2C_JOININFO_W0. }
  Result := FieldValue($FF, MacId) or FieldValue($100, Ord(Disconnect)) or FieldValue($200, Band) or
    FieldValue($C00, Wmm) or FieldValue($1000, Ord(Trigger)) or FieldValue($E00000, Port) or
    FieldValue($3000000, NetType) or FieldValue($3C000000, WifiRole) or FieldValue($C0000000, SelfRole);
end;

function Hash(const Address: array of Byte): Byte;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to 5 do
    Result := Result xor Address[Index];
end;

procedure FillAddressCam(const Info: TAddressCamInfo; out Words: TAddressCamWords);
const
  AddressCamEntryBytes = $40;
  BssidCamEntryBytes = $08;
  { RTW89_BSSID_MATCH_ALL. }
  BssidMatchAll = $3F;
var
  Index: Integer;
begin
  FillChar(Words, SizeOf(Words), 0);
  Words[1] := FieldValue($FF, Info.CamIndex) or FieldValue($FF00, 0) or FieldValue($FF0000, AddressCamEntryBytes);
  Words[2] := FieldValue($1, Ord(Info.Valid)) or FieldValue($6, Info.NetType) or FieldValue($FF0000, Hash(Info.Own))
    or FieldValue($FF000000, Hash(Info.Peer));
  Words[3] := FieldValue($3F, Info.BssidCamIndex);
  Words[4] := Info.Own[0] or (LongWord(Info.Own[1]) shl 8) or (LongWord(Info.Own[2]) shl 16) or
    (LongWord(Info.Own[3]) shl 24);
  Words[5] := Info.Own[4] or (LongWord(Info.Own[5]) shl 8) or (LongWord(Info.Peer[0]) shl 16) or
    (LongWord(Info.Peer[1]) shl 24);
  Words[6] := Info.Peer[2] or (LongWord(Info.Peer[3]) shl 8) or (LongWord(Info.Peer[4]) shl 16) or
    (LongWord(Info.Peer[5]) shl 24);
  { W8: MACID 7:0, PORT_INT 10:8, TSF_SYNC 13:11, TF_TRS 14. }
  Words[8] := FieldValue($FF, Info.MacId) or FieldValue($700, Info.Port) or FieldValue($3800, Info.Port) or
    FieldValue($4000, Ord(Info.Trigger));
  if Info.NetType = NetTypeInfrastructure then
    Words[9] := FieldValue($FFF, Info.AssociationId and $FFF);
  for Index := 0 to 6 do
    Words[9] := Words[9] or FieldValue(LongWord($3) shl (18 + Index * 2), Info.SecurityKeyIds[Index]);
  Words[10] := FieldValue($FF, Info.SecurityValid) or FieldValue($FF00, Info.SecurityEntries[0]) or
    FieldValue($FF0000, Info.SecurityEntries[1]) or FieldValue($FF000000, Info.SecurityEntries[2]);
  Words[11] := FieldValue($FF, Info.SecurityEntries[3]) or FieldValue($FF00, Info.SecurityEntries[4]) or
    FieldValue($FF0000, Info.SecurityEntries[5]) or FieldValue($FF000000, Info.SecurityEntries[6]);
  { The BSSID CAM entry. }
  Words[12] := FieldValue($FF, Info.BssidCamIndex) or FieldValue($FF0000, BssidCamEntryBytes);
  Words[13] := FieldValue($1, Ord(Info.BssidValid)) or FieldValue($FC, BssidMatchAll) or
    FieldValue($3F00, Info.BssColor) or FieldValue($FF0000, Info.Peer[0]) or FieldValue($FF000000, Info.Peer[1]);
  Words[14] := Info.Peer[2] or (LongWord(Info.Peer[3]) shl 8) or (LongWord(Info.Peer[4]) shl 16) or
    (LongWord(Info.Peer[5]) shl 24);
end;

procedure StartCmacTable(Table: PByte; MacId: Byte);
begin
  FillChar(Table^, CmacTableBytes, 0);
  PutLong(Table, 0, (MacId and $7F) or $80);
end;

procedure SetCmacField(Table: PByte; const Field: TCmacField; Value: LongWord);
var
  Offset: Integer;
begin
  Offset := Field.Index * 4;
  PutLong(Table, Offset, (GetLong(Table, Offset) and not Field.Mask) or FieldValue(Field.Mask, Value));
  Offset := (Field.Index + 8) * 4;
  PutLong(Table, Offset, GetLong(Table, Offset) or Field.Mask);
end;

procedure FillDefaultCmacTable(Table: PByte; MacId: Byte);
begin
  StartCmacTable(Table, MacId);
  SetCmacField(Table, CmacTxPowerMode, 0);
  { __rtw89_fw_h2c_set_tx_path: RF_AB, path B mapped. }
  SetCmacField(Table, CmacTxPathEnable, 3);
  SetCmacField(Table, CmacPathMapA, 0);
  SetCmacField(Table, CmacPathMapB, 1);
  SetCmacField(Table, CmacPathMapC, 0);
  SetCmacField(Table, CmacPathMapD, 0);
  SetCmacField(Table, CmacAntennaSelectA, 0);
  SetCmacField(Table, CmacAntennaSelectB, 0);
  SetCmacField(Table, CmacAntennaSelectC, 0);
  SetCmacField(Table, CmacAntennaSelectD, 0);
  SetCmacField(Table, CmacManagementReport, 0);
  SetCmacField(Table, CmacDopplerControl, 0);
  SetCmacField(Table, CmacTxPowerTolerance, 0);
end;

procedure FillAssociationCmacTable(Table: PByte; MacId, Port: Byte; Band2Ghz, He: Boolean; Padding: Byte);
begin
  StartCmacTable(Table, MacId);
  SetCmacField(Table, CmacDisableRtsFallback, 1);
  SetCmacField(Table, CmacDisableDataFallback, 1);
  if Band2Ghz then
    SetCmacField(Table, CmacRtsRetryLowestRate, HardwareRateCck1)
  else
    SetCmacField(Table, CmacRtsRetryLowestRate, HardwareRateOfdm6);
  SetCmacField(Table, CmacRtsTxCountLimitSelect, 0);
  SetCmacField(Table, CmacDataTxCountLimitSelect, 0);
  SetCmacField(Table, CmacUplinkDownlink, 1);
  SetCmacField(Table, CmacMultiPortId, Port);
  if not He then
    Padding := 0;
  SetCmacField(Table, CmacNominalPadding, Padding);
  SetCmacField(Table, CmacNominalPadding40, Padding);
  SetCmacField(Table, CmacNominalPadding80, Padding);
  SetCmacField(Table, CmacNominalPadding160, Padding);
  SetCmacField(Table, CmacBsrQueueSizeFormat, Ord(He));
end;

procedure FillMacIdPause(Buffer: PByte; MacId: Byte; Pause: Boolean);
var
  Group: Integer;
begin
  FillChar(Buffer^, 32, 0);
  Group := MacId shr 5;
  if Pause then
    PutLong(Buffer, Group * 4, LongWord(1) shl (MacId and 31));
  PutLong(Buffer, 16 + Group * 4, LongWord(1) shl (MacId and 31));
end;

function PacketOffloadWord(Id, Operation: Byte; Length: Word): LongWord;
begin
  Result := Id or (LongWord(Operation and 7) shl 8) or (LongWord(Length) shl 16);
end;

function FillScanChannels(Buffer: PByte; const Channels: array of TScanChannel; First, Count: Integer): Integer;
var
  Index, Offset: Integer;
  Word1: LongWord;
begin
  Buffer[0] := Count;
  Buffer[1] := ScanChannelBytes div 4;
  Buffer[2] := 0;
  Buffer[3] := 0;
  Offset := 4;
  for Index := First to First + Count - 1 do
    with Channels[Index] do
    begin
      FillChar(Buffer[Offset], ScanChannelBytes, 0);
      PutLong(Buffer, Offset, Period or (LongWord(Dwell) shl 8) or (LongWord(Center) shl 16) or
        (LongWord(Primary) shl 24));
      Word1 := FieldValue($7, Width) or FieldValue($F8, NotifyAction) or FieldValue($F00, ProbeCount) or
        FieldValue($1000, Ord(Transmit)) or FieldValue($2000, Ord(PauseData)) or FieldValue($C000, Band) or
        FieldValue($FF0000, NoProbePacket) or FieldValue($1000000, Ord(Dfs)) or
        FieldValue($2000000, Ord(TransmitNull)) or FieldValue($4000000, Ord(RandomSequence));
      PutLong(Buffer, Offset + 4, Word1);
      PutLong(Buffer, Offset + 8, ProbeIds[0] or (LongWord(ProbeIds[1]) shl 8) or (LongWord(ProbeIds[2]) shl 16) or
        (LongWord(ProbeIds[3]) shl 24));
      PutLong(Buffer, Offset + 12, ProbeIds[4] or (LongWord(ProbeIds[5]) shl 8) or
        (LongWord(ProbeIds[6]) shl 16) or (LongWord(ProbeIds[7]) shl 24));
      Inc(Offset, ScanChannelBytes);
    end;
  Result := Offset;
end;

procedure FillScanOffload(Buffer: PByte; const Offload: TScanOffload);
var
  Word0, Word1: LongWord;
begin
  FillChar(Buffer^, ScanOffloadBytes, 0);
  { W0: MACID 7:0, PORT_ID 18:16, BAND 19, OPERATION 21:20,
    TARGET_CH_BAND 23:22; W1: NOTIFY_END 0, TARGET_CH_MODE 1,
    START_MODE 2, SCAN_TYPE 4:3, TARGET_CH_BW 7:5, TARGET_PRI_CH 15:8,
    TARGET_CENTRAL_CH 23:16. }
  Word0 := FieldValue($FF, Offload.MacId) or FieldValue($70000, Offload.Port) or
    FieldValue($300000, Ord(Offload.Enable));
  Word1 := FieldValue($1, 1) or FieldValue($2, Ord(Offload.TargetChannelMode));
  if Offload.TargetChannelMode then
  begin
    Word1 := Word1 or FieldValue($E0, Offload.TargetWidth) or FieldValue($FF00, Offload.TargetPrimary) or
      FieldValue($FF0000, Offload.TargetCenter);
    Word0 := Word0 or FieldValue($C00000, Offload.TargetBand);
  end;
  PutLong(Buffer, 0, Word0);
  PutLong(Buffer, 4, Word1);
end;

procedure FillRateAdaptation(Buffer: PByte; const Info: TRateAdaptation);
begin
  FillChar(Buffer^, 16, 0);
  with Info do
  begin
    PutLong(Buffer, 0, FieldValue($3E, Mode) or FieldValue($C0, BandwidthCapability) or FieldValue($FF00, MacId) or
      FieldValue($10000, Ord(Dcm)) or FieldValue($C0000, InitialRateLevel) or FieldValue($100000, Ord(UpdateAll)) or
      FieldValue($200000, Ord(ShortGuardInterval)) or FieldValue($400000, Ord(Ldpc)) or
      FieldValue($800000, Ord(Stbc)) or FieldValue($7000000, Streams) or FieldValue($38000000, GiLtf));
    PutLong(Buffer, 4, LongWord(Mask));
    PutLong(Buffer, 8, LongWord(Mask shr 32) and $7FFFFFFF);
  end;
end;

procedure FillBaCam(Buffer: PByte; Valid: Boolean; MacId, EntryIndex, Tid: Byte; WindowSize: Word;
  StartSequence: Word);
var
  SizeCode: LongWord;
begin
  FillChar(Buffer^, 8, 0);
  { rtw89_h2c_ba_cam w0: VALID 0, INIT_REQ 1, ENTRY_IDX 3:2, TID 7:4,
    MACID 15:8, BMAP_SIZE 19:16, SSN 31:20; w1 UID 7:0, STD_EN 8,
    BAND 9, ENTRY_IDX_V1 31:28 (v0 leaves w1 alone). }
  if WindowSize > 64 then
    SizeCode := 4
  else
    SizeCode := 0;
  if not Valid then
  begin
    PutLong(Buffer, 0, FieldValue($C, EntryIndex) or FieldValue($FF00, MacId));
    Exit;
  end;
  PutLong(Buffer, 0, FieldValue($1, 1) or FieldValue($2, 1) or FieldValue($C, EntryIndex) or
    FieldValue($F0, Tid) or FieldValue($FF00, MacId) or FieldValue($F0000, SizeCode) or
    FieldValue($FFF00000, StartSequence));
end;

procedure FillSecurityCam(Buffer: PByte; Index, KeyType: Byte; Extension: Boolean; Key: PByte);
const
  SecurityCamBytes = 20;
var
  Number, Start: Integer;
begin
  FillChar(Buffer^, 24, 0);
  if Extension then
  begin
    Inc(Index);
    Start := 16;
  end
  else
    Start := 0;
  { w0: IDX 7:0, OFFSET 15:8, LEN 23:16; w1: TYPE 3:0, EXT_KEY 4,
    SPP_MODE 5; w2-w5 the key. }
  PutLong(Buffer, 0, Index or (LongWord(SecurityCamBytes) shl 16));
  PutLong(Buffer, 4, (KeyType and $F) or (LongWord(Ord(Extension)) shl 4));
  for Number := 0 to 3 do
    PutLong(Buffer, 8 + Number * 4, GetLong(Key, Start + Number * 4));
end;

end.
