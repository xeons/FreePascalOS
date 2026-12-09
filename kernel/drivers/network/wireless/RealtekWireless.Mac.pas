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
  The MAC of a Realtek 802.11ax chip before its firmware runs (rtw89's
  mac.c): the host interface and DMAC functions (hci_func_en,
  dmac_func_pre_en), the DLE layout and quotas (rtw89_mac_dle_init), the
  host flow control (rtw89_mac_hfc_init), the WLAN CPU (disable_cpu,
  enable_cpu for a download, the download status), and after the
  download the system functions (sys_init_ax: dmac_func_en,
  cmac_func_en, chip_func_en) and the BB/RF enables
  (rtw89_mac_enable_bb_rf).
}
unit RealtekWireless.Mac;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device;

const
  { R_AX_WCPU_FW_CTRL's download status (enum rtw89_fwdl_status). }
  FirmwareStatusInitial = 0;
  FirmwareStatusDownloading = 1;
  FirmwareStatusChecksumFailed = 2;
  FirmwareStatusSecurityFailed = 3;
  FirmwareStatusCvMismatch = 4;
  FirmwareStatusReady = 7;

{ rtw89_mac_check_mac_en_ax for the DMAC. }
function DmacEnabled(Device: PRealtekDevice): Boolean;
{ rtw89_mac_dle_init. }
function InitializeDle(Device: PRealtekDevice; Mode: Integer): Boolean;
{ rtw89_mac_hfc_init. }
function InitializeHfc(Device: PRealtekDevice; Reset, Enable, H2cEnable: Boolean): Boolean;
{ rtw89_mac_dmac_pre_init and rtw89_mac_ctrl_hci_dma_trx: what comes
  before the PCIe pre-initialisation and the download. }
function PrepareDmacForDownload(Device: PRealtekDevice): Boolean;
procedure DisableWlanCpu(Device: PRealtekDevice);
{ rtw89_mac_enable_cpu_ax with a download to follow. }
function EnableWlanCpuForDownload(Device: PRealtekDevice): Boolean;
function FirmwareStatus(Device: PRealtekDevice): Byte;
{ rtw89_fwdl_check_path_ready_ax: H2c (the header may go) or the path
  for the sections. }
function WaitDownloadPath(Device: PRealtekDevice; H2c: Boolean): Boolean;
{ After a failed download: the status registers and the CPU's program
  counter (rtw89_fw_dl_fail_dump). }
procedure DumpDownloadFailure(Device: PRealtekDevice);
{ sys_init_ax. }
procedure InitializeSystemFunctions(Device: PRealtekDevice);
{ rtw89_mac_enable_bb_rf. }
procedure EnableBbRf(Device: PRealtekDevice);
function StatusName(Status: Byte): PChar;

implementation

uses
  RealtekWireless.Registers,
  RealtekWireless.Models,
  RealtekWireless.Power,
  RealtekWireless.Quotas,
  Debug.Output;

function DmacEnabled(Device: PRealtekDevice): Boolean;
var
  Value: LongWord;
begin
  Value := Read32(Device, RegDmacFuncEn);
  Result := (Value <> RegisterDead) and (Value <> RegisterError) and
    ((Value and (BitMacFuncEn or BitDmacFuncEn)) = (BitMacFuncEn or BitDmacFuncEn));
end;

function InitializeDle(Device: PRealtekDevice; Mode: Integer): Boolean;
var
  Layout: PDleLayout;
  WdeValue, PleValue: LongWord;
  Values: array[0..11] of LongWord;
  WlanCpuMinimum: Word;
  Index: Integer;
begin
  Result := False;
  if not DmacEnabled(Device) then
  begin
    SayLine(Device, 'DLE: the DMAC is not enabled');
    Exit;
  end;
  Layout := @Device^.Quotas^.Layouts[Mode];
  if DleUsedBytes(Layout^) <> DleExpectedBytes(Device^.Quotas^, Mode) then
  begin
    SayLine(Device, 'DLE: the layout does not fill the FIFO');
    Exit;
  end;
  if Mode = QuotaDownload then
    WlanCpuMinimum := Device^.Quotas^.Layouts[QuotaRunning].WdeMinimum.WlanCpu
  else
    WlanCpuMinimum := Layout^.WdeMinimum.WlanCpu;
  { dle_func_en(false), dle_clk_en(true). }
  Clear32(Device, RegDmacFuncEn, BitDleWdeEn or BitDlePleEn);
  Set32(Device, RegDmacClkEn, BitDleWdeClkEn or BitDlePleClkEn);
  if not DleBufferValues(Layout^, Read32(Device, RegWdePktbufCfg), Read32(Device, RegPlePktbufCfg), WdeValue,
    PleValue) then
    Exit;
  Write32(Device, RegWdePktbufCfg, WdeValue);
  Write32(Device, RegPlePktbufCfg, PleValue);
  WdeQuotaValues(Layout^, WlanCpuMinimum, Values);
  Write32(Device, RegWdeQta0Cfg, Values[0]);
  Write32(Device, RegWdeQta1Cfg, Values[1]);
  Write32(Device, RegWdeQta3Cfg, Values[2]);
  Write32(Device, RegWdeQta4Cfg, Values[3]);
  PleQuotaValues(Layout^, Values);
  for Index := 0 to 10 do
    Write32(Device, RegPleQta0Cfg + LongWord(Index) * 4, Values[Index]);
  if Device^.Quotas^.HasTransmitReportQuota then
    Write32(Device, RegPleQta11Cfg, Values[11]);
  Set32(Device, RegDmacFuncEn, BitDleWdeEn or BitDlePleEn);
  if not SpinSet32(Device, RegWdeIniStatus, WdeMgnIniRdy, 2000) then
  begin
    SayValue(Device, 'DLE: the WDE did not become ready, WDE_INI_STATUS', Read32(Device, RegWdeIniStatus));
    Exit;
  end;
  if not SpinSet32(Device, RegPleIniStatus, PleMgnIniRdy, 2000) then
  begin
    SayValue(Device, 'DLE: the PLE did not become ready, PLE_INI_STATUS', Read32(Device, RegPleIniStatus));
    Exit;
  end;
  Result := True;
end;

function InitializeHfc(Device: PRealtekDevice; Reset, Enable, H2cEnable: Boolean): Boolean;
var
  Quotas: PChipQuotas;
  Values: THfcRegisterValues;
  Problem: PChar;
  Channel: Integer;
  Control: LongWord;

  procedure SetFunctions(Flow, H2c: Boolean);
  var
    Value: LongWord;
  begin
    Value := Read32(Device, RegHciFcCtrl) and not (BitHciFcEn or BitHciFcCh12En);
    if Flow then
      Value := Value or BitHciFcEn;
    if H2c then
      Value := Value or BitHciFcCh12En;
    Write32(Device, RegHciFcCtrl, Value);
  end;

begin
  Result := False;
  Quotas := Device^.Quotas;
  if not DmacEnabled(Device) then
  begin
    SayLine(Device, 'HFC: the DMAC is not enabled');
    Exit;
  end;
  HfcValues(Quotas^, Values);
  SetFunctions(False, False);
  if not Enable and H2cEnable then
  begin
    { hfc_h2c_cfg_ax: only the H2C channel's precost (for the download). }
    Write32(Device, RegChPageCtrl, (LongWord(Quotas^.Precost.H2c) and $1FF) shl 16);
    WriteMask32(Device, RegHciFcCtrl, BitHciFcCh12FullCondMask, Quotas^.Precost.H2cFull);
    SetFunctions(Enable, H2cEnable);
    Exit(True);
  end;
  Problem := HfcProblem(Quotas^);
  if Problem <> nil then
  begin
    Say(Device, 'HFC: ');
    DebugWrite(Problem);
    SayEnd;
    Exit;
  end;
  for Channel := 0 to HfcChannelCount - 2 do
    if (Quotas^.MissingChannels and (LongWord(1) shl Channel)) = 0 then
      Write32(Device, RegAch0PageCtrl + LongWord(Channel) * 4, Values.ChannelControl[Channel]);
  Write32(Device, RegPubPageCtrl1, Values.PublicControl1);
  Write32(Device, RegWpPageCtrl2, Values.WpControl2);
  { hfc_mix_cfg_ax. }
  Write32(Device, RegChPageCtrl, Values.ChannelPageControl);
  Write32(Device, RegPubPageCtrl2, Values.PublicControl2);
  Write32(Device, RegWpPageCtrl1, Values.WpControl1);
  Control := HfcControlValue(Read32(Device, RegHciFcCtrl), Quotas^.Precost, HfcModePcie);
  Write32(Device, RegHciFcCtrl, Control);
  if Enable or H2cEnable then
  begin
    SetFunctions(Enable, H2cEnable);
    WaitMicroseconds(10);
  end;
  { hfc_upd_mix_info: the public pages must add up (not on the 8852A). }
  if Enable and (Device^.Model^.Chip <> ChipRtl8852a) then
    if ((Read32(Device, RegPubPageInfo1) and $1FFF) + ((Read32(Device, RegPubPageInfo1) shr 16) and $1FFF) +
      (Read32(Device, RegPubPageInfo2) and $1FFF)) <> Quotas^.PublicPages.PublicMaximum then
    begin
      SayValue(Device, 'HFC: the public pages do not add up, PUB_PAGE_INFO1', Read32(Device, RegPubPageInfo1));
      Exit;
    end;
  Result := True;
end;

function PrepareDmacForDownload(Device: PRealtekDevice): Boolean;
var
  Value: LongWord;
begin
  Result := False;
  { rtw89_mac_ctrl_hci_dma_trx(true). }
  Set32(Device, RegHciFuncEn, BitHciTxdmaEn or BitHciRxdmaEn);
  { hci_func_en. }
  Value := BitMacFuncEn or BitDmacFuncEn or BitDispatcherEn or BitPktBufEn;
  if Device^.Model^.Chip = ChipRtl8852c then
    Value := Value or BitHAxidmaEn;
  Write32(Device, RegDmacFuncEn, Value);
  { dmac_func_pre_en. }
  Write32(Device, RegDmacClkEn, BitDispatcherClkEn);
  if not InitializeDle(Device, QuotaDownload) then
  begin
    SayLine(Device, 'DLE pre-initialisation (download layout) failed');
    Exit;
  end;
  if not InitializeHfc(Device, True, False, True) then
  begin
    SayLine(Device, 'HFC pre-initialisation failed');
    Exit;
  end;
  Result := True;
end;

procedure DisableWlanCpu(Device: PRealtekDevice);
begin
  Device^.FirmwareReady := False;
  Clear32(Device, RegPlatformEnable, BitWcpuEn);
  Clear32(Device, RegWcpuFwCtrl, BitWcpuFwdlEn or BitH2cPathRdy or BitFwdlPathRdy);
  Clear32(Device, RegSysClkCtrl, BitCpuClkEn);
  { rtw89_disable_fw_watchdog for the 885xB: the APB wrapper toggled. }
  if Device^.Model^.Chip = ChipRtl8852b then
  begin
    Clear32(Device, RegPlatformEnable, BitApbWrapEn);
    Set32(Device, RegPlatformEnable, BitApbWrapEn);
  end;
  Clear32(Device, RegPlatformEnable, BitPlatformEn);
  Set32(Device, RegPlatformEnable, BitPlatformEn);
end;

function EnableWlanCpuForDownload(Device: PRealtekDevice): Boolean;
var
  Value: LongWord;
begin
  Result := False;
  if (Read32(Device, RegPlatformEnable) and BitWcpuEn) <> 0 then
  begin
    SayLine(Device, 'the WLAN CPU is still running');
    Exit;
  end;
  Write32(Device, RegUdm1, 0);
  Write32(Device, RegUdm2, 0);
  Write32(Device, RegHaltH2cCtrl, 0);
  Write32(Device, RegHaltC2hCtrl, 0);
  Write32(Device, RegHaltH2c, 0);
  Write32(Device, RegHaltC2h, 0);
  Set32(Device, RegSysClkCtrl, BitCpuClkEn);
  Value := Read32(Device, RegWcpuFwCtrl) and not (BitWcpuFwdlEn or BitH2cPathRdy or BitFwdlPathRdy or
    BitWcpuFwdlStsMask);
  Value := Value or BitWcpuFwdlEn;
  Write32(Device, RegWcpuFwCtrl, Value);
  if Device^.Model^.Chip = ChipRtl8852b then
    WriteMask32(Device, RegSecCtrl, BitSecIdmemSizeConfigMask, 2);
  { Boot reason 0: power on. }
  WriteMask16(Device, RegBootReason, BitBootReasonMask, 0);
  Set32(Device, RegPlatformEnable, BitWcpuEn);
  Result := True;
end;

function FirmwareStatus(Device: PRealtekDevice): Byte;
begin
  Result := (Read8(Device, RegWcpuFwCtrl) and BitWcpuFwdlStsMask) shr 5;
end;

function WaitDownloadPath(Device: PRealtekDevice; H2c: Boolean): Boolean;
var
  Bit: LongWord;
begin
  if H2c then
    Bit := BitH2cPathRdy
  else
    Bit := BitFwdlPathRdy;
  { FWDL_WAIT_CNT: 400 ms. }
  Result := SpinSet32(Device, RegWcpuFwCtrl, Bit, 400000);
end;

function StatusName(Status: Byte): PChar;
begin
  case Status of
    FirmwareStatusInitial: Result := 'initial';
    FirmwareStatusDownloading: Result := 'downloading';
    FirmwareStatusChecksumFailed: Result := 'checksum failed';
    FirmwareStatusSecurityFailed: Result := 'security check failed';
    FirmwareStatusCvMismatch: Result := 'image not for this chip version';
    FirmwareStatusReady: Result := 'ready';
  else
    Result := 'unexpected';
  end;
end;

procedure DumpDownloadFailure(Device: PRealtekDevice);
var
  Index: Integer;
begin
  Say(Device, 'download failed: WCPU_FW_CTRL 0x');
  DebugWriteHex(Read32(Device, RegWcpuFwCtrl), 8);
  DebugWrite(' (');
  DebugWrite(StatusName(FirmwareStatus(Device)));
  DebugWrite('), BOOT_DBG 0x');
  DebugWriteHex(Read32(Device, RegBootDbg), 8);
  DebugWrite(', HALT_C2H 0x');
  DebugWriteHex(Read32(Device, RegHaltC2h), 8);
  SayEnd;
  { rtw89_fw_prog_cnt_dump. }
  Write32(Device, RegDbgCtrl, FwProgCntrDbgSel or (FwProgCntrDbgSel shl 16));
  WriteMask32(Device, RegSysStatus1, BitSel0xc0Mask, MacDbgSel);
  Say(Device, 'the WLAN CPU''s program counter:');
  for Index := 0 to 7 do
  begin
    DebugWrite(' ');
    DebugWriteHex(Read32(Device, RegDbgPortSel), 8);
    WaitMicroseconds(10);
  end;
  SayEnd;
end;

procedure InitializeSystemFunctions(Device: PRealtekDevice);
var
  Value: LongWord;
begin
  { dmac_func_en_ax. }
  Value := BitMacFuncEn or BitDmacFuncEn or BitMacSecEn or BitDispatcherEn or BitDleCpuioEn or BitPktInEn or
    BitDmacTblEn or BitPktBufEn or BitStaSchEn or BitTxpktCtrlEn or BitWdRlsEn or BitMpduProcEn or BitDmacCrprt;
  if Device^.Model^.Chip = ChipRtl8852c then
    Value := Value or BitHAxidmaEn;
  Write32(Device, RegDmacFuncEn, Value);
  Write32(Device, RegDmacClkEn, BitMacSecClkEn or BitDispatcherClkEn or BitDleCpuioClkEn or BitPktInClkEn or
    BitStaSchClkEn or BitTxpktCtrlClkEn or BitWdRlsClkEn or BitBbrptClkEn);
  { cmac_func_en_ax for MAC 0. }
  Set32(Device, RegCkEn, BitCmacCken or BitPhyintfCken or BitCmacDmaCken or BitPtcltopCken or BitSchedulerCken or
    BitTmacCken or BitRmacCken);
  Set32(Device, RegCmacFuncEn, BitCmacEn or BitCmacTxen or BitCmacRxen or BitPhyintfEn or BitCmacDmaEn or
    BitPtcltopEn or BitSchedulerEn or BitTmacEn or BitRmacEn or BitCmacCrprt);
  { chip_func_en_ax. }
  if Device^.Model^.Chip in [ChipRtl8852a, ChipRtl8852b] then
    Set32(Device, RegSpsDigOnCtrl0, BitOcpL1Mask);
end;

procedure EnableBbRf(Device: PRealtekDevice);
begin
  if Device^.Model^.Chip = ChipRtl8852b then
  begin
    { __rtw8852bx_mac_enable_bb_rf. }
    Set8(Device, RegSysFuncEn, BitFenBbrstb or BitFenBbGlbRstn);
    WriteMask32(Device, RegSpsDigOnCtrl0, BitRegZcdcHMask, 1);
    Set32(Device, RegWlrfCtrl, BitAfcAfedig);
    Clear32(Device, RegWlrfCtrl, BitAfcAfedig);
    Set32(Device, RegWlrfCtrl, BitAfcAfedig);
    WriteXtal(Device, XtalSiWlRfcS0, $C7, $FF);
    WriteXtal(Device, XtalSiWlRfcS1, $C7, $FF);
    Write8(Device, RegPhyregSet, PhyregSetXynCycle);
    Exit;
  end;
  Set8(Device, RegSysFuncEn, BitFenBbrstb or BitFenBbGlbRstn);
  Set32(Device, RegWlrfCtrl, BitWlrf1Ctrl7 or BitWlrf1Ctrl1 or BitWlrfCtrl7 or BitWlrfCtrl1);
  Set8(Device, RegPhyregSet, PhyregSetAllCycle);
end;

end.
