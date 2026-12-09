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
  The station role in the firmware and the MAC (rtw89_mac_vif_init and
  what mac80211's callbacks make rtw89 do for a station): port 0's
  registers for the network type (rtw89_mac_port_update: TSF, beacon
  timing, BSSID fit, TSF sync), the MAC ID's DMAC/CMAC tables, the
  role and join information, the address CAM with our address and the
  access point's BSSID, the CMAC control table; then the association
  (rtw89_core_sta_link_assoc: the association CMAC table, the join
  information, the CAM with the AID, rate adaptation) and the
  disconnection.
}
unit RealtekWireless.Station;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.CommandLayouts;

{ rtw89_mac_vif_init for a station with no link. }
function CreateStationRole(Device: PRealtekDevice): Boolean;
procedure RemoveStationRole(Device: PRealtekDevice);
{ rtw89_fw_h2c_cam: the address CAM entry (Own: the address frames to
  us carry; the BSSID and AID from the device's state). }
function UpdateAddressCam(Device: PRealtekDevice; const Own: array of Byte; Mode: Byte): Boolean;
{ The BSSID changed (joining an access point, or leaving: zeros). }
function SetStationBssid(Device: PRealtekDevice; const Bssid: array of Byte): Boolean;
{ The association settled: AID, HE, the beacon interval, DTIM. }
function AssociateStation(Device: PRealtekDevice; AssociationId: Word; He: Boolean; BeaconInterval: Word;
  DtimPeriod: Byte; const Rate: TRateAdaptation): Boolean;
function DisconnectStation(Device: PRealtekDevice): Boolean;
{ rtw89_mac_port_update with the device's network type. }
procedure UpdatePort(Device: PRealtekDevice);

implementation

uses
  Kernel.Scheduler,
  IntelWireless.Bytes,
  RealtekWireless.Descriptors,
  RealtekWireless.ChannelPlan,
  RealtekWireless.Commands,
  Debug.Output;

const
  RegPortCfgP0 = $C400;
  RegTbttProhibP0 = $C404;
  RegBcnAreaP0 = $C408;
  RegBcnerlyintCfgP0 = $C40C;
  RegTbtterlyintCfgP0 = $C40E;
  RegTbttAggP0 = $C412;
  RegBcnSpaceCfgP0 = $C414;
  RegBcnCntTmrP0 = $C434;
  RegDtimCtrlP0 = $C426;
  RegMdTsftStmpCtl = $CA08;
  RegPtclBssColor0 = $C6A0;
  RegMbssidCtrl = $C568;
  RegMbssidDrop0 = $C63C;
  RegBcnPsrRptP0 = $CE84;
  RegP0mbHgqWindowCfg0 = $C590;
  BitPortFuncEn = $4;
  BitBrkSetup = $10000;
  BitTsftrRst = $20;
  BitTxbcnRptEn = $2;
  BitRxbcnRptEn = $1;
  BitNetTypeMask = $C00;
  BitTbttProhibEn = $2000;
  BitRxBssidFitEn = $10;
  BitTsfUdtEn = $8;
  BitBcntxEn = $1000;
  BitBcnSpaceMask = $FFFF;
  BitUpdHgqmd = $2;
  BitUpdTimie = $1;
  BitDtimNumMask = $FF00;
  BitTbttSetupMask = $FF;
  BitTbttHoldMask = $FFF0000;
  BitBcnMskAreaMask = $FFF0000;
  BitTbtterlyMask = $FFF;
  BitTbttAggNumMask = $FF00;
  BitBssColorPort0Mask = $3F;
  BitP0mbAllMask = $FFFFFE;
  BitPortDrop40Mask = $1F0000;
  BitBcnerlyMask = $FFF;
  BitBcaidP0Mask = $7FF;
  RegFilterModelAddr = $C04;
  RegIndirAccessEntry = $40000;
  DmacTableBase = $18800000;
  CmacTableBase = $18840000;
  CmacTableEntryBytes = $20;

  BeaconEarlyDefault = 160;
  BeaconSetupDefault = 2;
  BeaconHoldDefault = 200;
  TbttEarlyDefault = 5;
  TbttAggregationDefault = 1;
  DefaultBeaconInterval = 100;

procedure PortSet(Device: PRealtekDevice; Bits: LongWord; Enable: Boolean);
begin
  if Enable then
    Set32(Device, RegPortCfgP0, Bits)
  else
    Clear32(Device, RegPortCfgP0, Bits);
end;

procedure UpdatePort(Device: PRealtekDevice);
var
  NetType: Byte;
  Linked: Boolean;
  Interval: Word;
  Value: LongWord;
begin
  NetType := Device^.NetType;
  Linked := NetType = NetTypeInfrastructure;
  { rtw89_mac_port_cfg_func_sw: a running port is stopped first. }
  if (Read32(Device, RegPortCfgP0) and BitPortFuncEn) <> 0 then
  begin
    SleepMilliseconds(Device^.BeaconInterval + 1);
    Clear32(Device, RegPortCfgP0, BitPortFuncEn or BitBrkSetup);
    Set32(Device, RegPortCfgP0, BitTsftrRst);
    Write32(Device, RegBcnCntTmrP0, 0);
  end;
  PortSet(Device, BitTxbcnRptEn, False);
  PortSet(Device, BitRxbcnRptEn, False);
  WriteMask32(Device, RegPortCfgP0, BitNetTypeMask, NetType);
  PortSet(Device, BitTbttProhibEn or BitBrkSetup, NetType <> NetTypeNoLink);
  PortSet(Device, BitRxBssidFitEn, Linked);
  PortSet(Device, BitTsfUdtEn, Linked and not Device^.Scanning);
  PortSet(Device, BitBcntxEn, False);
  Interval := Device^.BeaconInterval;
  if Interval = 0 then
    Interval := DefaultBeaconInterval;
  WriteMask32(Device, RegBcnSpaceCfgP0, BitBcnSpaceMask, Interval);
  Write8(Device, RegP0mbHgqWindowCfg0, 0);
  Set8(Device, RegMdTsftStmpCtl, BitUpdHgqmd or BitUpdTimie);
  WriteMask16(Device, RegDtimCtrlP0, BitDtimNumMask, Device^.DtimPeriod);
  { rtw89_mac_port_cfg_hiq_drop for port 0. }
  Value := Read32(Device, RegMbssidDrop0);
  Value := Value and not (BitPortDrop40Mask and ($1 shl 16)) and not 1;
  Write32(Device, RegMbssidDrop0, Value);
  WriteMask32(Device, RegTbttProhibP0, BitTbttSetupMask, BeaconSetupDefault);
  WriteMask32(Device, RegTbttProhibP0, BitTbttHoldMask, BeaconHoldDefault);
  WriteMask32(Device, RegBcnAreaP0, BitBcnMskAreaMask, 0);
  WriteMask16(Device, RegTbtterlyintCfgP0, BitTbtterlyMask, TbttEarlyDefault);
  WriteMask16(Device, RegTbttAggP0, BitTbttAggNumMask, TbttAggregationDefault);
  WriteMask32(Device, RegPtclBssColor0, BitBssColorPort0Mask, Device^.BssColor);
  Clear32(Device, RegMbssidCtrl, BitP0mbAllMask);
  PortSet(Device, BitPortFuncEn, True);
  SleepMilliseconds(1);
  WriteMask32(Device, RegBcnerlyintCfgP0, BitBcnerlyMask, BeaconEarlyDefault);
  WriteMask32(Device, RegBcnPsrRptP0, BitBcaidP0Mask, 0);
end;

{ rtw89_mac_dmac_tbl_init / rtw89_mac_cmac_tbl_init (not on secure-boot
  chips: their tables are the firmware's). }
procedure InitializeMacIdTables(Device: PRealtekDevice);
var
  Index: Integer;
  Base: LongWord;
begin
  if Device^.SecureBoot then
    Exit;
  for Index := 0 to 3 do
  begin
    Write32(Device, RegFilterModelAddr, DmacTableBase + (LongWord(Device^.MacId) shl 4) + LongWord(Index) * 4);
    Write32(Device, RegIndirAccessEntry, 0);
  end;
  Write32(Device, RegFilterModelAddr, CmacTableBase + LongWord(Device^.MacId) * CmacTableEntryBytes);
  Base := RegIndirAccessEntry;
  Write32(Device, Base, $4);
  Write32(Device, Base + 4, $400A0004);
  Write32(Device, Base + 8, 0);
  Write32(Device, Base + 12, 0);
  Write32(Device, Base + 16, 0);
  Write32(Device, Base + 20, $E43000B);
  Write32(Device, Base + 24, 0);
  Write32(Device, Base + 28, $B8109);
end;

function SendRole(Device: PRealtekDevice; Mode: Byte): Boolean;
var
  Word0: LongWord;
begin
  Word0 := RoleMaintainWord(Device^.MacId, SelfRoleClient, Mode, WifiRoleStation, 0, Device^.Port);
  Result := SendH2c(Device, CategoryMac, ClassMediaReport, FunctionRoleMaintain, @Word0, 4, True);
end;

function SendJoinInfo(Device: PRealtekDevice; Disconnect: Boolean): Boolean;
var
  Word0: LongWord;
begin
  Word0 := JoinInfoWord(Device^.MacId, Disconnect, 0, 0, Device^.Trigger, Device^.Port, Device^.NetType,
    WifiRoleStation, SelfRoleClient);
  Result := SendH2c(Device, CategoryMac, ClassMediaReport, FunctionJoinInfo, @Word0, 4, True);
end;

function UpdateAddressCam(Device: PRealtekDevice; const Own: array of Byte; Mode: Byte): Boolean;
var
  Info: TAddressCamInfo;
  Words: TAddressCamWords;
  Index: Integer;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.CamIndex := 0;
  Info.Valid := True;
  Info.NetType := Device^.NetType;
  Info.MacId := Device^.MacId;
  Info.Port := Device^.Port;
  Info.BssidCamIndex := 0;
  Info.BssidValid := True;
  Info.AssociationId := Device^.AssociationId;
  Info.Trigger := Device^.Trigger;
  Info.BssColor := Device^.BssColor;
  for Index := 0 to 5 do
  begin
    Info.Own[Index] := Own[Index];
    Info.Peer[Index] := Device^.Bssid[Index];
  end;
  Info.SecurityValid := Device^.SecurityCamValid;
  for Index := 0 to 6 do
  begin
    Info.SecurityKeyIds[Index] := Device^.SecurityKeyIds[Index];
    Info.SecurityEntries[Index] := Device^.SecurityEntries[Index];
  end;
  FillAddressCam(Info, Words);
  Result := SendH2c(Device, CategoryMac, ClassAddressCam, FunctionAddressCamUpdate, @Words[0], SizeOf(Words), True);
end;

function SendDefaultCmacTable(Device: PRealtekDevice): Boolean;
var
  Table: array[0..CmacTableBytes - 1] of Byte;
begin
  FillDefaultCmacTable(@Table[0], Device^.MacId);
  Result := SendH2c(Device, CategoryMac, ClassFrameExchange, FunctionCmacTable, @Table[0], CmacTableBytes, True);
end;

function SendMacIdPause(Device: PRealtekDevice; Pause: Boolean): Boolean;
var
  Buffer: array[0..31] of Byte;
begin
  FillMacIdPause(@Buffer[0], Device^.MacId, Pause);
  Result := SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionMacIdPause, @Buffer[0], 32, False);
end;

function CreateStationRole(Device: PRealtekDevice): Boolean;
begin
  Device^.MacId := 0;
  Device^.Port := 0;
  Device^.NetType := NetTypeNoLink;
  Device^.Trigger := False;
  Device^.AssociationId := 0;
  Device^.BeaconInterval := DefaultBeaconInterval;
  Device^.DtimPeriod := 1;
  FillChar(Device^.Bssid, SizeOf(Device^.Bssid), 0);
  UpdatePort(Device);
  InitializeMacIdTables(Device);
  SendMacIdPause(Device, False);
  Result := SendRole(Device, RoleCreate) and SendJoinInfo(Device, True) and
    UpdateAddressCam(Device, Device^.Address, RoleCreate) and SendDefaultCmacTable(Device);
  if Result then
    SayLine(Device, 'station role created (MAC ID 0, port 0, address CAM 0)')
  else
    SayLine(Device, 'the firmware refused the station role');
  Device^.RoleCreated := Result;
end;

procedure RemoveStationRole(Device: PRealtekDevice);
begin
  if not Device^.RoleCreated then
    Exit;
  SendRole(Device, RoleRemove);
  UpdateAddressCam(Device, Device^.Address, RoleRemove);
  Device^.RoleCreated := False;
end;

function SetStationBssid(Device: PRealtekDevice; const Bssid: array of Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Device^.Bssid[Index] := Bssid[Index];
  Result := UpdateAddressCam(Device, Device^.Address, RoleInfoChange);
end;

function SendAssociationCmacTable(Device: PRealtekDevice; He: Boolean): Boolean;
var
  Table: array[0..CmacTableBytes - 1] of Byte;
begin
  { The HE padding: 16 us (the most an access point asks). }
  FillAssociationCmacTable(@Table[0], Device^.MacId, Device^.Port, Device^.Channel.Band = RealtekBand2Ghz, He, 2);
  Result := SendH2c(Device, CategoryMac, ClassFrameExchange, FunctionCmacTable, @Table[0], CmacTableBytes, True);
end;

function AssociateStation(Device: PRealtekDevice; AssociationId: Word; He: Boolean; BeaconInterval: Word;
  DtimPeriod: Byte; const Rate: TRateAdaptation): Boolean;
var
  Buffer: array[0..15] of Byte;
begin
  Device^.AssociationId := AssociationId;
  Device^.NetType := NetTypeInfrastructure;
  Device^.Trigger := He;
  Device^.BeaconInterval := BeaconInterval;
  if DtimPeriod = 0 then
    DtimPeriod := 1;
  Device^.DtimPeriod := DtimPeriod;
  Result := SendAssociationCmacTable(Device, He) and SendJoinInfo(Device, False) and
    UpdateAddressCam(Device, Device^.Address, RoleConnectDisconnect);
  FillRateAdaptation(@Buffer[0], Rate);
  if not SendH2c(Device, CategoryOutsource, ClassRateAdaptation, FunctionRateAdaptationMacId, @Buffer[0], 16,
    False) then
    Result := False;
  UpdatePort(Device);
end;

function DisconnectStation(Device: PRealtekDevice): Boolean;
begin
  Device^.NetType := NetTypeNoLink;
  Device^.Trigger := False;
  Device^.AssociationId := 0;
  Result := SendAssociationCmacTable(Device, False) and SendJoinInfo(Device, True) and
    UpdateAddressCam(Device, Device^.Address, RoleConnectDisconnect);
  UpdatePort(Device);
end;

end.
