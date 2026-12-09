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
  The MAC of a Realtek 802.11ax chip once its firmware runs (rtw89's
  mac.c rtw89_mac_init after the download): the system functions and
  BB/RF enables, then trx_init_ax - the DMAC (the running DLE layout,
  HFC with all channels, the STA scheduler, MPDU processing, the
  security engine) and CMAC 0 (scheduler, address CAM, RX filters, CCA,
  NAV, spatial reuse, TMAC, TRX protocol, RMAC, common, protocol, CMAC
  DMA) and the host's release reports; the RX filter the station mode
  wants, and the PCIe post-initialisation.

  Not translated: the error interrupt masks (enable_imr_ax,
  err_imr_ctrl_ax), which only feed the system error recovery this
  driver does not have.
}
unit RealtekWireless.MacInit;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw89_mac_init after rtw89_mac_partial_init; False with a log line
  naming the step. }
function InitializeMacAfterFirmware(Device: PRealtekDevice): Boolean;
{ R_AX_RX_FLTR_OPT for scanning (every beacon and probe response) or
  for the BSS joined. }
procedure SetReceiveFilter(Device: PRealtekDevice; Scanning: Boolean);

implementation

uses
  RealtekWireless.Registers,
  RealtekWireless.MacRegisters,
  RealtekWireless.Models,
  RealtekWireless.Quotas,
  RealtekWireless.Mac,
  RealtekWireless.Pci;

const
  { The CMAC's 2-byte RX length unit and the PLE pages it may use
    (rmac_init_ax). }
  ReceiveLengthUnit = 512;
  ReleaseMaximumPages = 127;
  ReceiveSpecMaximum = 11454 + ReceiveLengthUnit;

function CmacEnabled(Device: PRealtekDevice): Boolean;
begin
  Result := (Read32(Device, RegCmacFuncEn) and BitCmacEn) <> 0;
end;

function InitializeStationScheduler(Device: PRealtekDevice): Boolean;
begin
  Set8(Device, RegSsCtrl, BitSsEn);
  Result := SpinSet32(Device, RegSsCtrl, BitSsInitDone1, 2000);
  if not Result then
    Exit;
  Set32(Device, RegSsCtrl, BitSsWarmInitFlg);
  Clear32(Device, RegSsCtrl, BitSsNonemptySs2finfoEn);
end;

procedure InitializeMpduProcessing(Device: PRealtekDevice);
begin
  Write32(Device, RegActionFwd0, TrxcfgMpduProcActFrwd);
  Write32(Device, RegTfFwd, TrxcfgMpduProcTfFrwd);
  Set32(Device, RegMpduProc, BitAppendFcs or BitAIcvErr);
  Write32(Device, RegCutAmsduCtrl, TrxcfgMpduProcCutCtrl);
end;

procedure InitializeSecurityEngine(Device: PRealtekDevice);
var
  Value: LongWord;
begin
  Value := Read32(Device, RegSecEngCtrl) or BitClkEnCgcmp or BitClkEnWapi or BitClkEnWepTkip or BitSecTxEnc or
    BitSecRxDec or BitMcDec or BitBcDec;
  if Device^.Model^.Chip = ChipRtl8852c then
    Value := Value or BitUcMgntDec
  else
    Value := Value and not BitTxPartialMode;
  Write32(Device, RegSecEngCtrl, Value);
  Set32(Device, RegSecMpduProc, BitAppendIcv or BitAppendMic);
end;

function InitializeDmac(Device: PRealtekDevice): Boolean;
begin
  Result := False;
  if not InitializeDle(Device, QuotaRunning) then
  begin
    SayLine(Device, 'MAC: the running DLE layout failed');
    Exit;
  end;
  if not InitializeHfc(Device, True, True, True) then
  begin
    SayLine(Device, 'MAC: the host flow control failed');
    Exit;
  end;
  if not InitializeStationScheduler(Device) then
  begin
    SayValue(Device, 'MAC: the STA scheduler did not initialise, SS_CTRL', Read32(Device, RegSsCtrl));
    Exit;
  end;
  InitializeMpduProcessing(Device);
  InitializeSecurityEngine(Device);
  Result := True;
end;

function InitializeAddressCam(Device: PRealtekDevice): Boolean;
begin
  Write32(Device, RegAddrCamCtrl, Read32(Device, RegAddrCamCtrl) or ($7F shl LowestBit(BitAddrCamRangeMask)) or
    BitAddrCamClr or BitAddrCamEn);
  Result := SpinClear32(Device, RegAddrCamCtrl, BitAddrCamClr, 2000);
end;

procedure InitializeScheduler(Device: PRealtekDevice);
begin
  WriteMask32(Device, RegPrebkfCfg1, BitSifsMactxenT1Mask, SifsMactxenT1);
  if Device^.Model^.Chip = ChipRtl8852b then
    Set32(Device, RegSchExtCtrl, BitPortRstTsfAdv);
  Clear32(Device, RegCcaCfg0, BitBtccaEn);
  if (Device^.Model^.Chip <> ChipRtl8852c) or (ReadMask32(Device, RegSecEngCtrl, BitTxPartialMode) = 0) then
    WriteMask32(Device, RegPrebkfCfg0, BitPrebkfTimeMask, SchPrebkf24us);
end;

procedure InitializeReceiveFilters(Device: PRealtekDevice);
begin
  Write32(Device, RegMgntFltr, RxFltrFrameToHost);
  Write32(Device, RegCtrlFltr, RxFltrFrameToHost);
  Write32(Device, RegDataFltr, RxFltrFrameToHost);
  Write32(Device, RegRxFltrOpt, DefaultReceiveFilter);
  Write16(Device, RegPlcpHdrFltr, BitCckCrcChk or BitCckSigChk or BitLsigParityChkEn or BitSigaCrcChk or
    BitVhtSuSigbCrcChk or BitVhtMuSigbCrcChk or BitHeSigbCrcChk);
end;

procedure InitializeCcaControl(Device: PRealtekDevice);
var
  Value: LongWord;
begin
  Value := Read32(Device, RegCcaControl) or BitTbChkBasicNav or BitTbChkBtcca or BitTbChkEdcca or BitTbChkCcaP20 or
    BitSifsChkBtcca or BitSifsChkCcaP20 or BitCtnChkIntraNav or BitCtnChkBasicNav or BitCtnChkBtcca or
    BitCtnChkEdcca or BitCtnChkCcaS80 or BitCtnChkCcaS40 or BitCtnChkCcaS20 or BitCtnChkCcaP20;
  Value := Value and not (BitTbChkTxNav or BitTbChkCcaS80 or BitTbChkCcaS40 or BitTbChkCcaS20 or BitSifsChkCcaS80 or
    BitSifsChkCcaS40 or BitSifsChkCcaS20 or BitCtnChkTxnav or BitSifsChkEdcca);
  Write32(Device, RegCcaControl, Value);
  { _patch_dis_resp_chk. }
  if Device^.Model^.Chip in [ChipRtl8852a, ChipRtl8852b] then
  begin
    Clear32(Device, RegRspChkSig, BitRspChkTxnav or BitRspChkIntraNav or BitRspChkBasicNav);
    Clear32(Device, RegTrxptclResp0, BitRspChkSecCca80 or BitRspChkSecCca40 or BitRspChkSecCca20 or
      BitRspChkBtcca or BitRspChkEdcca or BitRspChkCca);
  end
  else
  begin
    Set32(Device, RegRspChkSig, BitRspChkTxnav or BitRspChkIntraNav or BitRspChkBasicNav);
    Set32(Device, RegTrxptclResp0, BitRspChkSecCca80 or BitRspChkSecCca40 or BitRspChkSecCca20 or
      BitRspChkBtcca or BitRspChkEdcca or BitRspChkCca);
  end;
end;

procedure InitializeProtocolAndTmac(Device: PRealtekDevice);
var
  Value, Sifs: LongWord;
begin
  { nav_ctrl_init_ax. }
  Set32(Device, RegWmacNavCtl, BitWmacPlcpUpNavEn or BitWmacTfUpNavEn or BitWmacNavUpperEn);
  WriteMask32(Device, RegWmacNavCtl, BitWmacNavUpperMask, Nav25ms);
  { spatial_reuse_init_ax. }
  Clear8(Device, RegRxSrCtrl, BitSrEn);
  Set8(Device, RegBssidSrcCtrl, BitPlcpSrcEn);
  { tmac_init_ax. }
  Clear32(Device, RegMacLoopback, BitMaclbkEn);
  WriteMask32(Device, RegTcr0, BitTcrUdfThsdMask, TcrUdfThsd);
  WriteMask32(Device, RegTxdFifoCtrl, BitTxdfifoHighMcsThreMask, TxdfifoHighMcsThre);
  WriteMask32(Device, RegTxdFifoCtrl, BitTxdfifoLowMcsThreMask, TxdfifoLowMcsThre);
  { trxptcl_init_ax. }
  case Device^.Model^.Chip of
    ChipRtl8852a: Sifs := WmacSpecSifsOfdm52a;
    ChipRtl8852b: Sifs := WmacSpecSifsOfdm52b;
  else
    Sifs := WmacSpecSifsOfdm52c;
  end;
  Value := Read32(Device, RegTrxptclResp0) and not (BitWmacSpecSifsCckMask or BitWmacSpecSifsOfdmMask);
  Value := Value or (WmacSpecSifsCck shl LowestBit(BitWmacSpecSifsCckMask)) or
    (Sifs shl LowestBit(BitWmacSpecSifsOfdmMask));
  Write32(Device, RegTrxptclResp0, Value);
  Set32(Device, RegRxtrigTestUser2, BitRxtrigFcschkEn);
  WriteMask32(Device, RegTrxptclRrsrCtl0, BitWmacRespRefRateSel, 0);
  if Device^.Model^.Chip = ChipRtl8852c then
    WriteMask32(Device, RegPtclRrsr1, $C0, 2)
  else
    WriteMask32(Device, RegTrxptclRrsrCtl0, BitWmacRespRscMask, 2);
end;

procedure InitializeRmac(Device: PRealtekDevice);
var
  Value: Word;
  Pages, MaximumLength: LongWord;
begin
  { rst_bacam. }
  WriteMask32(Device, RegRespbaCamCtrl, BitBacamRstMask, SAxBacamRstAll);
  SpinClear32(Device, RegRespbaCamCtrl, BitBacamRstMask, 1000);
  Set8(Device, RegRespbaCamCtrl, BitSsnSel);
  Value := Read16(Device, RegDlkProtectCtl);
  Value := (Value and not BitRxDlkDataTimeMask) or ((15 shl LowestBit(BitRxDlkDataTimeMask)) and BitRxDlkDataTimeMask);
  Value := (Value and not BitRxDlkCcaTimeMask) or ((32 shl LowestBit(BitRxDlkCcaTimeMask)) and BitRxDlkCcaTimeMask);
  Write16(Device, RegDlkProtectCtl, Value);
  WriteMask8(Device, RegRcr, BitChEnMask, 1);
  Pages := Device^.Quotas^.Layouts[QuotaRunning].PleMinimum.Cmac0Dma;
  if Pages > ReleaseMaximumPages then
    Pages := ReleaseMaximumPages;
  MaximumLength := Pages * Device^.Quotas^.Layouts[QuotaRunning].Ple.PageBytes;
  if MaximumLength > ReceiveSpecMaximum then
    MaximumLength := ReceiveSpecMaximum;
  WriteMask32(Device, RegRxFltrOpt, BitRxMpduMaxLenMask, MaximumLength div ReceiveLengthUnit);
  if (Device^.Model^.Chip = ChipRtl8852a) and (Device^.Cv = ChipVersionCbv) then
  begin
    WriteMask16(Device, RegDlkProtectCtl, BitRxDlkCcaTimeMask, 0);
    Set16(Device, RegRcr, $1000);
  end;
  Clear8(Device, RegPlcpHdrFltr, BitVhtSuSigbCrcChk);
end;

procedure InitializeCommonAndProtocol(Device: PRealtekDevice);
var
  Value: LongWord;
begin
  { cmac_com_init_ax. }
  Clear32(Device, RegTxSubCarrierValue, BitTxsc20mMask or BitTxsc40mMask or BitTxsc80mMask);
  if Device^.Model^.Chip in [ChipRtl8852a, ChipRtl8852b] then
    WriteMask32(Device, RegPtclRrsr1, BitRrsrRateEnMask, RrsrOfdmCckEn);
  { ptcl_init_ax for PCIe. }
  Value := Read32(Device, RegSifsSetting);
  Value := (Value and not BitHwCts2selfPktLenThMask) or (SAxCts2sTh1k shl LowestBit(BitHwCts2selfPktLenThMask));
  Value := (Value and not BitHwCts2selfPktLenThTwwMask) or
    (SAxCts2sThSec256b shl LowestBit(BitHwCts2selfPktLenThTwwMask));
  Write32(Device, RegSifsSetting, Value or BitHwCts2selfEn);
  Value := Read32(Device, RegPtclFsmMon);
  Value := (Value and not BitPtclTxArbToThrMask) or (SAxPtclTo2ms shl LowestBit(BitPtclTxArbToThrMask));
  Write32(Device, RegPtclFsmMon, Value and not BitPtclTxArbToMode);
  Set8(Device, RegPtclCommonSetting0, BitCmacTxMode0 or BitCmacTxMode1);
  Clear8(Device, RegPtclCommonSetting0, BitPtclTriggerSsEn0 or BitPtclTriggerSsEn1 or BitPtclTriggerSsEnUl);
  WriteMask8(Device, RegPtclrptFullHdl, BitSpeRptPathMask, FwdToWlcpu);
  if Device^.Model^.Chip in [ChipRtl8852a, ChipRtl8852b] then
    WriteMask32(Device, RegAggLenVht0, BitAmpduMaxLenVhtMask, $3FF80);
  { cmac_dma_init_ax (the 885xB). }
  if Device^.Model^.Chip = ChipRtl8852b then
    Clear8(Device, RegRxdmaCtrl0, RxFullMode);
end;

function InitializeCmac(Device: PRealtekDevice): Boolean;
begin
  Result := False;
  if not CmacEnabled(Device) then
  begin
    SayLine(Device, 'MAC: CMAC 0 is not enabled');
    Exit;
  end;
  InitializeScheduler(Device);
  if not InitializeAddressCam(Device) then
  begin
    SayLine(Device, 'MAC: the address CAM did not reset');
    Exit;
  end;
  InitializeReceiveFilters(Device);
  InitializeCcaControl(Device);
  InitializeProtocolAndTmac(Device);
  InitializeRmac(Device);
  InitializeCommonAndProtocol(Device);
  Result := True;
end;

{ set_host_rpr_ax: release reports to the host, 30 at a time. }
procedure InitializeReleaseReports(Device: PRealtekDevice);
begin
  WriteMask32(Device, RegWdrlsCfg, BitWdrlsModeMask, Rtw89RprModePoh);
  Set32(Device, RegRlsrpt0Cfg0, BitRlsrpt0FltrMapMask);
  WriteMask32(Device, RegRlsrpt0Cfg1, BitRlsrpt0AggnumMask, 30);
  WriteMask32(Device, RegRlsrpt0Cfg1, BitRlsrpt0ToMask, 255);
end;

function InitializeMacAfterFirmware(Device: PRealtekDevice): Boolean;
begin
  Result := False;
  EnableBbRf(Device);
  InitializeSystemFunctions(Device);
  if not InitializeDmac(Device) or not InitializeCmac(Device) then
    Exit;
  InitializeReleaseReports(Device);
  if Device^.Model^.Chip = ChipRtl8852c then
    Clear32(Device, RegRspChkSig, BitRspStaticRtsChkServBwEn);
  FinishPcie(Device);
  Result := True;
end;

procedure SetReceiveFilter(Device: PRealtekDevice; Scanning: Boolean);
var
  Filter: LongWord;
begin
  Filter := DefaultReceiveFilter;
  if Scanning then
    Filter := Filter and not (BitABcnChkEn or BitABc or BitAA1Match);
  Write32(Device, RegRxFltrOpt, (Read32(Device, RegRxFltrOpt) and BitRxMpduMaxLenMask) or
    (Filter and not BitRxMpduMaxLenMask));
end;

end.
