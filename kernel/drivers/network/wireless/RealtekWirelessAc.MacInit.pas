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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  rtw88's rtw_mac_init for the RTL8821CE (mac.c and rtw8821c.c): the
  TX DMA queue mapping (rqpn_table[1]), the TX FIFO's reserved pages
  (rtw_set_trx_fifo_info), the priority queues (page_table[1]), the H2C
  queue, rtw8821c_mac_init's protocol, EDCA, beacon and WMAC settings
  and rtw_drv_info_cfg; then rtw_sec_enable_sec_engine and the receive
  configuration rtw_core_start writes.
}
unit RealtekWirelessAc.MacInit;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_set_trx_fifo_info: the reserved page addresses. }
function SetFifoInformation(Device: PAcDevice): Boolean;
{ rtw_mac_init. }
function InitializeMac(Device: PAcDevice): Boolean;
{ rtw_sec_enable_sec_engine. }
procedure EnableSecurityEngine(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers;

const
  { page_table_8821c[1]: hq, lq, nq, exq, gapq. }
  HighQueuePages = 16;
  LowQueuePages = 16;
  NormalQueuePages = 16;
  ExtraQueuePages = 14;
  GapQueuePages = 1;
  { rtw8821c's csi_buf_pg_num. }
  CsiBufferPages = 0;

{ txdma_queue_mapping with rqpn_table_8821c[1]. }
procedure MapTransmitQueues(Device: PAcDevice);
begin
  Write16(Device, RegTxdmaPqMap, TransmitDmaMap(RtwDmaMappingHigh, RtwDmaMappingExtra, RtwDmaMappingLow,
    RtwDmaMappingLow, RtwDmaMappingNormal, RtwDmaMappingNormal));
  Write8(Device, RegCr, 0);
  Write8(Device, RegCr, MacTrxEnable);
  Write32(Device, RegH2cqCsr, BitH2cqFull);
end;

function SetFifoInformation(Device: PAcDevice): Boolean;
var
  ReservedPages, Address: Word;
begin
  Device^.TransmitFifoPages := ChipTransmitFifoBytes shr TxPageSizeShift;
  ReservedPages := ChipReservedDriverPages + RsvdPgH2cExtrainfoNum + RsvdPgH2cStaticinfoNum + RsvdPgH2cqNum +
    RsvdPgCpuInstructionNum + RsvdPgFwTxbufNum + CsiBufferPages;
  if ReservedPages > Device^.TransmitFifoPages then
    Exit(False);
  Device^.AvailablePages := Device^.TransmitFifoPages - ReservedPages;
  Device^.ReservedBoundary := Device^.TransmitFifoPages - ReservedPages;
  Address := Device^.TransmitFifoPages;
  Dec(Address, CsiBufferPages);
  Dec(Address, RsvdPgFwTxbufNum);
  Device^.ReservedFirmwareBufferAddress := Address;
  Dec(Address, RsvdPgCpuInstructionNum);
  Device^.ReservedCpuInstructionAddress := Address;
  Dec(Address, RsvdPgH2cqNum);
  Device^.ReservedH2cQueueAddress := Address;
  Dec(Address, RsvdPgH2cStaticinfoNum);
  Device^.ReservedStationInfoAddress := Address;
  Dec(Address, RsvdPgH2cExtrainfoNum);
  Device^.ReservedH2cInfoAddress := Address;
  Dec(Address, ChipReservedDriverPages);
  Device^.ReservedDriverAddress := Address;
  if Device^.ReservedBoundary <> Device^.ReservedDriverAddress then
  begin
    SayLine(Device, 'wrong reserved driver address');
    Exit(False);
  end;
  Result := True;
end;

{ priority_queue_cfg and __priority_queue_cfg (the 3081 CPU). }
function ConfigurePriorityQueues(Device: PAcDevice): Boolean;
var
  PublicPages: Word;
begin
  if not SetFifoInformation(Device) then
    Exit(False);
  PublicPages := Device^.AvailablePages - HighQueuePages - LowQueuePages - NormalQueuePages - ExtraQueuePages -
    GapQueuePages;
  Write16(Device, RegFifopageInfo1, HighQueuePages);
  Write16(Device, RegFifopageInfo2, LowQueuePages);
  Write16(Device, RegFifopageInfo3, NormalQueuePages);
  Write16(Device, RegFifopageInfo4, ExtraQueuePages);
  Write16(Device, RegFifopageInfo5, PublicPages);
  Set32(Device, RegRqpnCtrl2, BitLdRqpn);
  Write16(Device, RegFifopageCtrl2, Device^.ReservedBoundary);
  Set8(Device, RegFwhwTxqCtrl + 2, BitEnWrFreeTail shr 16);
  Write16(Device, RegBcnqBdnyV1, Device^.ReservedBoundary);
  Write16(Device, RegFifopageCtrl2 + 2, Device^.ReservedBoundary);
  Write16(Device, RegBcnq1BdnyV1, Device^.ReservedBoundary);
  Write32(Device, RegRxffBndy, ChipReceiveFifoBytes - C2hPktBuf - 1);
  Set8(Device, RegAutoLltV1, BitAutoInitLltV1);
  if not CheckHardwareReady(Device, RegAutoLltV1, BitAutoInitLltV1, 0) then
  begin
    SayLine(Device, 'the LLT did not initialize');
    Exit(False);
  end;
  Write8(Device, RegCr + 3, 0);
  Result := True;
end;

{ init_h2c. }
function InitializeH2cQueue(Device: PAcDevice): Boolean;
var
  Address, Size, Free, WritePointer, ReadPointer, Value: LongWord;
  Value8: Byte;
begin
  Address := LongWord(Device^.ReservedH2cQueueAddress) shl TxPageSizeShift;
  Size := RsvdPgH2cqNum shl TxPageSizeShift;
  Value := Read32(Device, RegH2cHead);
  Write32(Device, RegH2cHead, (Value and $FFFC0000) or Address);
  Value := Read32(Device, RegH2cReadAddr);
  Write32(Device, RegH2cReadAddr, (Value and $FFFC0000) or Address);
  Value := Read32(Device, RegH2cTail);
  Write32(Device, RegH2cTail, (Value and $FFFC0000) or (Address + Size));
  Value8 := Read8(Device, RegH2cInfo);
  Write8(Device, RegH2cInfo, (Value8 and $FC) or $01);
  Value8 := Read8(Device, RegH2cInfo);
  Write8(Device, RegH2cInfo, (Value8 and $FB) or $04);
  Value8 := Read8(Device, RegTxdmaOffsetChk + 1);
  Write8(Device, RegTxdmaOffsetChk + 1, (Value8 and $7F) or $80);
  WritePointer := Read32(Device, RegH2cPktWriteaddr) and $3FFFF;
  ReadPointer := Read32(Device, RegH2cPktReadaddr) and $3FFFF;
  if WritePointer >= ReadPointer then
    Free := Size - (WritePointer - ReadPointer)
  else
    Free := ReadPointer - WritePointer;
  if Size <> Free then
  begin
    SayLine(Device, 'H2C queue mismatch');
    Exit(False);
  end;
  Result := True;
end;

{ rtw8821c_mac_init. }
procedure InitializeChipMac(Device: PAcDevice);
var
  PreTransmitCount: Word;
begin
  { Protocol configuration. }
  Write8(Device, RegAmpduMaxTimeV1, WlanAmpduMaxTime);
  Set8(Device, RegTxHangCtrl, BitEnEofV1);
  PreTransmitCount := WlanPreTxcntTimeTh or BitEnPrecnt;
  Write8(Device, RegPrecntCtrl, PreTransmitCount and $FF);
  Write8(Device, RegPrecntCtrl + 1, PreTransmitCount shr 8);
  Write32(Device, RegProtModeCtrl, WlanRtsLenTh or (WlanRtsTxTimeTh shl 8) or (WlanMaxAggPktLimit shl 16) or
    (LongWord(WlanRtsMaxAggPktLimit) shl 24));
  Write16(Device, RegBarModeCtrl + 2, WlanBarRetryLimit or (WlanRaTryRateAggLimit shl 8));
  Write8(Device, RegFastEdcaVoviSetting, FastEdcaVoTh);
  Write8(Device, RegFastEdcaVoviSetting + 2, FastEdcaViTh);
  Write8(Device, RegFastEdcaBebkSetting, FastEdcaBeTh);
  Write8(Device, RegFastEdcaBebkSetting + 2, FastEdcaBkTh);
  Set8(Device, RegInirtsRateSel, $20);
  { EDCA configuration. }
  Clear8(Device, RegTimer0SrcSel, BitTsftSelTimer0);
  Write16(Device, RegTxpause, 0);
  Write8(Device, RegSlot, WlanSlotTime);
  Write8(Device, RegPifs, WlanPifsTime);
  Write32(Device, RegSifs, WlanSifsCfg);
  Write16(Device, RegEdcaVoParam + 2, WlanVoTxopLimit);
  Write16(Device, RegEdcaViParam + 2, WlanViTxopLimit);
  Write32(Device, RegRdNavNxt, WlanNavCfg);
  Write16(Device, RegRxtsfOffsetCck, WlanRxTsfCfg);
  { Beacon control: the TSF and related functions. }
  Set8(Device, RegBcnCtrl, BitEnBcnFunction);
  Write32(Device, RegTbttProhibit, WlanTbttTime);
  Write8(Device, RegDrverlyint, WlanDrvEarlyInt);
  Write8(Device, RegBcndmatim, WlanBcnDmaTime);
  Clear8(Device, RegTxPtclCtrl + 1, BitSifsBkEn shr 8);
  { WMAC configuration. }
  Write16(Device, RegRxfltmap0, WlanRxFilter0);
  Write16(Device, RegRxfltmap1, WlanRxFilter1);
  Write16(Device, RegRxfltmap2, WlanRxFilter2);
  Write32(Device, RegRcr, WlanRcrCfg);
  Write8(Device, RegRxPktLimit, WlanRxpktMaxSz512);
  Write8(Device, RegTcr + 2, WlanTxFuncCfg2);
  Write8(Device, RegTcr + 1, WlanTxFuncCfg1);
  Write8(Device, RegAcktoCck, $40);
  Set8(Device, RegWmacTrxptclCtlH, $02);
  Set8(Device, RegSndPtclCtrl, BitDisChkVhtsigbCrc);
  Write32(Device, RegWmacOptionFunction + 8, WlanMacOptFunc2);
  Write8(Device, RegWmacOptionFunction + 4, WlanMacOptNormFunc1);
end;

{ rtw_drv_info_cfg. }
procedure ConfigureDriverInfo(Device: PAcDevice);
var
  Value: Byte;
begin
  Write8(Device, RegRxDrvinfoSz, PhyStatusSize);
  Value := Read8(Device, RegTrxffBndy + 1);
  Write8(Device, RegTrxffBndy + 1, (Value and $F0) or $0F);
  Set32(Device, RegRcr, BitAppPhysts);
  Clear32(Device, RegWmacOptionFunction + 4, $100 or $200);
end;

function InitializeMac(Device: PAcDevice): Boolean;
begin
  MapTransmitQueues(Device);
  if not ConfigurePriorityQueues(Device) then
    Exit(False);
  if not InitializeH2cQueue(Device) then
    Exit(False);
  InitializeChipMac(Device);
  ConfigureDriverInfo(Device);
  Result := True;
end;

procedure EnableSecurityEngine(Device: PAcDevice);
const
  { rtw_sec_enable_sec_engine's DEFAULT_KEY_SEARCH and the RX/TX
    decryption bits. }
  SecurityConfig = $680;
  SecurityTransmitUnicastDefaultKey = $01;
  SecurityReceiveUnicastDefaultKey = $02;
  SecurityTransmitDecrypt = $04;
  SecurityReceiveDecrypt = $08;
  SecurityTransmitBroadcastDefaultKey = $40;
  SecurityReceiveBroadcastDefaultKey = $80;
begin
  Set16(Device, RegCr, $200);
  Set16(Device, SecurityConfig, SecurityTransmitDecrypt or SecurityReceiveDecrypt or
    SecurityTransmitUnicastDefaultKey or SecurityReceiveUnicastDefaultKey or SecurityTransmitBroadcastDefaultKey or
    SecurityReceiveBroadcastDefaultKey);
end;

end.
