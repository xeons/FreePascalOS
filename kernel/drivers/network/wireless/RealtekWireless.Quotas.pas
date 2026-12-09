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
  The MAC's buffer memory of the Realtek 802.11ax chips and how the host
  may fill it (rtw89's mac.c and the chips' rtw885x.c):

    - DLE, the data link engine: the shared FIFO split into WDE pages
      (WiFi descriptors, 64 bytes) and PLE pages (payload, 128 bytes),
      each with linked and unlinked pages, and per user (host interface,
      WLAN CPU, CMAC DMA, H2C, C2H, ...) a minimum and maximum quota;
      a layout for downloading the firmware (DLFW) and one for running
      (SCC, a single channel);
    - HFC, the host flow control: per DMA channel (ACH0-7, B0MG/HI,
      B1MG/HI, H2C) a minimum and maximum of pages and a group, the
      public pages of the two groups, and the precosts.

  rtw89_mac_size's tables and rtw885x_dle_mem_pcie/hfc_param_ini_pcie
  for the PCIe chips, and the register values rtw89_mac_dle_init and
  rtw89_mac_hfc_init write (dle_mix_cfg_ax, wde/ple_quota_cfg_ax,
  hfc_ch_ctrl, hfc_pub_ctrl, hfc_mix_cfg_ax, hfc_h2c_cfg_ax).

  Pure: the host test checks the sizes and register values.
}
unit RealtekWireless.Quotas;

{$mode objfpc}

interface

const
  QuotaRunning = 0;
  QuotaDownload = 1;

  HfcChannelCount = 13;
  HfcChannelH2c = 12;
  HfcModePcie = 0;

type
  TDleSize = record
    PageBytes: Word;
    LinkedPages: Word;
    UnlinkedPages: Word;
  end;

  TWdeQuota = record
    HostInterface, WlanCpu, PacketIn, CpuIo: Word;
  end;

  TPleQuota = record
    Cmac0Transmit, Cmac1Transmit, C2h, H2c, WlanCpu, MpduProcessing, Cmac0Dma, Cmac1Dma, BbReport,
      WdRelease, CpuIo, TransmitReport: Word;
  end;

  TDleLayout = record
    Wde, Ple: TDleSize;
    WdeMinimum, WdeMaximum: TWdeQuota;
    PleMinimum, PleMaximum: TPleQuota;
  end;
  PDleLayout = ^TDleLayout;

  THfcChannel = record
    Minimum, Maximum: Word;
    Group: Byte;
  end;

  THfcPublic = record
    Group0, Group1, PublicMaximum, WpThreshold: Word;
  end;

  THfcPrecost = record
    Channels011, H2c, WpChannels07, WpChannels811: Word;
    Channels011Full, H2cFull, WpChannels07Full, WpChannels811Full: Byte;
  end;

  TChipQuotas = record
    FifoBytes: LongWord;
    { Kept back from the FIFO while running (small-FIFO chips). }
    RunningReservedBytes: LongWord;
    Layouts: array[QuotaRunning..QuotaDownload] of TDleLayout;
    Channels: array[0..HfcChannelCount - 1] of THfcChannel;
    PublicPages: THfcPublic;
    Precost: THfcPrecost;
    { DMA channels the chip does not have (no HFC for them). }
    MissingChannels: LongWord;
    { The PLE quota 11 (TX report) exists (RTL8852C). }
    HasTransmitReportQuota: Boolean;
  end;
  PChipQuotas = ^TChipQuotas;

  { What the HFC registers are given. }
  THfcRegisterValues = record
    ChannelControl: array[0..HfcChannelCount - 2] of LongWord;
    PublicControl1: LongWord;
    WpControl2: LongWord;
    ChannelPageControl: LongWord;
    PublicControl2: LongWord;
    WpControl1: LongWord;
  end;

{ The chip's quotas (ChipRtl8852a..c of RealtekWireless.Models); nil
  for the others. }
function ChipQuotasFor(Chip: Integer): PChipQuotas;
{ Bytes the layout's WDE and PLE pages take. }
function DleUsedBytes(const Layout: TDleLayout): LongWord;
{ What they must come to (dle_expected_used_size). }
function DleExpectedBytes(const Quotas: TChipQuotas; Mode: Integer): LongWord;
{ R_AX_WDE_PKTBUF_CFG and R_AX_PLE_PKTBUF_CFG from their current values;
  False if a page size is not one the hardware has. }
function DleBufferValues(const Layout: TDleLayout; WdeNow, PleNow: LongWord; out WdeValue, PleValue: LongWord): Boolean;
{ A quota register: minimum in bits 11-0, maximum in 27-16. }
function QuotaValue(Minimum, Maximum: Word): LongWord;
{ The WDE quota registers 0, 1, 3, 4 (WlanCpuMinimum overrides the
  layout's: the running layout's while downloading). }
procedure WdeQuotaValues(const Layout: TDleLayout; WlanCpuMinimum: Word; out Values: array of LongWord);
{ The PLE quota registers 0-11. }
procedure PleQuotaValues(const Layout: TDleLayout; out Values: array of LongWord);
{ The checks of hfc_ch_cfg_chk and hfc_pub_cfg_chk; nil when fine. }
function HfcProblem(const Quotas: TChipQuotas): PChar;
{ The register values of hfc_ch_ctrl, hfc_pub_ctrl and hfc_mix_cfg_ax. }
procedure HfcValues(const Quotas: TChipQuotas; out Values: THfcRegisterValues);
{ R_AX_HCI_FC_CTRL with the mode and the full conditions. }
function HfcControlValue(Current: LongWord; const Precost: THfcPrecost; Mode: LongWord): LongWord;

implementation

uses
  RealtekWireless.Models;

const
  WdePage64 = 64;
  WdePage128 = 128;
  PlePage128 = 128;
  PlePage256 = 256;
  DleBoundUnit = 8192;

  Rtl8852bQuotas: TChipQuotas = (
    FifoBytes: 196608;
    RunningReservedBytes: 98304;
    Layouts: (
      { wde_size7, ple_size6, wde_qt7, ple_qt18 / ple_qt58. }
      (Wde: (PageBytes: 64; LinkedPages: 510; UnlinkedPages: 2);
       Ple: (PageBytes: 128; LinkedPages: 496; UnlinkedPages: 16);
       WdeMinimum: (HostInterface: 446; WlanCpu: 48; PacketIn: 0; CpuIo: 16);
       WdeMaximum: (HostInterface: 446; WlanCpu: 48; PacketIn: 0; CpuIo: 16);
       PleMinimum: (Cmac0Transmit: 147; Cmac1Transmit: 0; C2h: 16; H2c: 20; WlanCpu: 17; MpduProcessing: 13;
         Cmac0Dma: 89; Cmac1Dma: 0; BbReport: 32; WdRelease: 14; CpuIo: 8; TransmitReport: 0);
       PleMaximum: (Cmac0Transmit: 147; Cmac1Transmit: 0; C2h: 16; H2c: 20; WlanCpu: 157; MpduProcessing: 13;
         Cmac0Dma: 229; Cmac1Dma: 0; BbReport: 172; WdRelease: 14; CpuIo: 24; TransmitReport: 0)),
      { wde_size9, ple_size8, wde_qt4, ple_qt13. }
      (Wde: (PageBytes: 64; LinkedPages: 0; UnlinkedPages: 1024);
       Ple: (PageBytes: 128; LinkedPages: 64; UnlinkedPages: 960);
       WdeMinimum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       WdeMaximum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       PleMinimum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 16; H2c: 48; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0);
       PleMaximum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 16; H2c: 48; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0)));
    Channels: (
      (Minimum: 5; Maximum: 341; Group: 0), (Minimum: 5; Maximum: 341; Group: 0),
      (Minimum: 4; Maximum: 342; Group: 0), (Minimum: 4; Maximum: 342; Group: 0),
      (Minimum: 0; Maximum: 0; Group: 0), (Minimum: 0; Maximum: 0; Group: 0),
      (Minimum: 0; Maximum: 0; Group: 0), (Minimum: 0; Maximum: 0; Group: 0),
      (Minimum: 4; Maximum: 342; Group: 0), (Minimum: 4; Maximum: 342; Group: 0),
      (Minimum: 0; Maximum: 0; Group: 0), (Minimum: 0; Maximum: 0; Group: 0),
      (Minimum: 40; Maximum: 0; Group: 0));
    PublicPages: (Group0: 446; Group1: 0; PublicMaximum: 446; WpThreshold: 0);
    Precost: (Channels011: 2; H2c: 40; WpChannels07: 0; WpChannels811: 0;
      Channels011Full: 1; H2cFull: 0; WpChannels07Full: 0; WpChannels811Full: 0);
    { ACH4-7, B1MG, B1HI. }
    MissingChannels: $F0 or $400 or $800;
    HasTransmitReportQuota: False);

  Rtl8852aQuotas: TChipQuotas = (
    FifoBytes: 458752;
    RunningReservedBytes: 0;
    Layouts: (
      { wde_size0, ple_size0, wde_qt0, ple_qt4 / ple_qt5. }
      (Wde: (PageBytes: 64; LinkedPages: 4095; UnlinkedPages: 1);
       Ple: (PageBytes: 128; LinkedPages: 1520; UnlinkedPages: 16);
       WdeMinimum: (HostInterface: 3792; WlanCpu: 196; PacketIn: 0; CpuIo: 107);
       WdeMaximum: (HostInterface: 3792; WlanCpu: 196; PacketIn: 0; CpuIo: 107);
       PleMinimum: (Cmac0Transmit: 264; Cmac1Transmit: 0; C2h: 16; H2c: 20; WlanCpu: 26; MpduProcessing: 13;
         Cmac0Dma: 356; Cmac1Dma: 0; BbReport: 32; WdRelease: 40; CpuIo: 8; TransmitReport: 0);
       PleMaximum: (Cmac0Transmit: 264; Cmac1Transmit: 0; C2h: 32; H2c: 20; WlanCpu: 64; MpduProcessing: 13;
         Cmac0Dma: 1101; Cmac1Dma: 0; BbReport: 64; WdRelease: 128; CpuIo: 120; TransmitReport: 0)),
      { wde_size4, ple_size4, wde_qt4, ple_qt13. }
      (Wde: (PageBytes: 64; LinkedPages: 0; UnlinkedPages: 4096);
       Ple: (PageBytes: 128; LinkedPages: 64; UnlinkedPages: 1472);
       WdeMinimum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       WdeMaximum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       PleMinimum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 16; H2c: 48; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0);
       PleMaximum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 16; H2c: 48; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0)));
    Channels: (
      (Minimum: 128; Maximum: 1896; Group: 0), (Minimum: 128; Maximum: 1896; Group: 0),
      (Minimum: 128; Maximum: 1896; Group: 0), (Minimum: 128; Maximum: 1896; Group: 0),
      (Minimum: 128; Maximum: 1896; Group: 1), (Minimum: 128; Maximum: 1896; Group: 1),
      (Minimum: 128; Maximum: 1896; Group: 1), (Minimum: 128; Maximum: 1896; Group: 1),
      (Minimum: 32; Maximum: 1896; Group: 0), (Minimum: 128; Maximum: 1896; Group: 0),
      (Minimum: 32; Maximum: 1896; Group: 1), (Minimum: 128; Maximum: 1896; Group: 1),
      (Minimum: 40; Maximum: 0; Group: 0));
    PublicPages: (Group0: 1896; Group1: 1896; PublicMaximum: 3792; WpThreshold: 0);
    Precost: (Channels011: 2; H2c: 40; WpChannels07: 0; WpChannels811: 0;
      Channels011Full: 1; H2cFull: 0; WpChannels07Full: 0; WpChannels811Full: 0);
    MissingChannels: 0;
    HasTransmitReportQuota: False);

  Rtl8852cQuotas: TChipQuotas = (
    FifoBytes: 458752;
    RunningReservedBytes: 0;
    Layouts: (
      { wde_size19, ple_size19, wde_qt18, ple_qt46 / ple_qt47. }
      (Wde: (PageBytes: 64; LinkedPages: 3328; UnlinkedPages: 0);
       Ple: (PageBytes: 128; LinkedPages: 1904; UnlinkedPages: 16);
       WdeMinimum: (HostInterface: 3228; WlanCpu: 60; PacketIn: 0; CpuIo: 40);
       WdeMaximum: (HostInterface: 3228; WlanCpu: 60; PacketIn: 0; CpuIo: 40);
       PleMinimum: (Cmac0Transmit: 525; Cmac1Transmit: 0; C2h: 16; H2c: 20; WlanCpu: 13; MpduProcessing: 13;
         Cmac0Dma: 178; Cmac1Dma: 0; BbReport: 32; WdRelease: 62; CpuIo: 8; TransmitReport: 16);
       PleMaximum: (Cmac0Transmit: 525; Cmac1Transmit: 0; C2h: 32; H2c: 20; WlanCpu: 1034; MpduProcessing: 13;
         Cmac0Dma: 1199; Cmac1Dma: 0; BbReport: 1053; WdRelease: 62; CpuIo: 160; TransmitReport: 1037)),
      { wde_size18, ple_size18, wde_qt17, ple_qt44 / ple_qt45. }
      (Wde: (PageBytes: 64; LinkedPages: 0; UnlinkedPages: 2048);
       Ple: (PageBytes: 128; LinkedPages: 2544; UnlinkedPages: 16);
       WdeMinimum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       WdeMaximum: (HostInterface: 0; WlanCpu: 0; PacketIn: 0; CpuIo: 0);
       PleMinimum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 16; H2c: 256; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0);
       PleMaximum: (Cmac0Transmit: 0; Cmac1Transmit: 0; C2h: 32; H2c: 256; WlanCpu: 0; MpduProcessing: 0;
         Cmac0Dma: 0; Cmac1Dma: 0; BbReport: 0; WdRelease: 0; CpuIo: 0; TransmitReport: 0)));
    Channels: (
      (Minimum: 13; Maximum: 1614; Group: 0), (Minimum: 13; Maximum: 1614; Group: 0),
      (Minimum: 13; Maximum: 1614; Group: 0), (Minimum: 13; Maximum: 1614; Group: 0),
      (Minimum: 13; Maximum: 1614; Group: 1), (Minimum: 13; Maximum: 1614; Group: 1),
      (Minimum: 13; Maximum: 1614; Group: 1), (Minimum: 13; Maximum: 1614; Group: 1),
      (Minimum: 13; Maximum: 1614; Group: 0), (Minimum: 13; Maximum: 1614; Group: 0),
      (Minimum: 13; Maximum: 1614; Group: 1), (Minimum: 13; Maximum: 1614; Group: 1),
      (Minimum: 40; Maximum: 0; Group: 0));
    PublicPages: (Group0: 1614; Group1: 1614; PublicMaximum: 3228; WpThreshold: 0);
    Precost: (Channels011: 2; H2c: 40; WpChannels07: 0; WpChannels811: 0;
      Channels011Full: 1; H2cFull: 0; WpChannels07Full: 0; WpChannels811Full: 0);
    MissingChannels: 0;
    HasTransmitReportQuota: True);

function ChipQuotasFor(Chip: Integer): PChipQuotas;
begin
  case Chip of
    ChipRtl8852a: Result := @Rtl8852aQuotas;
    ChipRtl8852b: Result := @Rtl8852bQuotas;
    ChipRtl8852c: Result := @Rtl8852cQuotas;
  else
    Result := nil;
  end;
end;

function DleUsedBytes(const Layout: TDleLayout): LongWord;
begin
  Result := LongWord(Layout.Wde.PageBytes) * (Layout.Wde.LinkedPages + Layout.Wde.UnlinkedPages) +
    LongWord(Layout.Ple.PageBytes) * (Layout.Ple.LinkedPages + Layout.Ple.UnlinkedPages);
end;

function DleExpectedBytes(const Quotas: TChipQuotas; Mode: Integer): LongWord;
begin
  Result := Quotas.FifoBytes;
  if Mode = QuotaRunning then
    Dec(Result, Quotas.RunningReservedBytes);
end;

function ReplaceField(Value, Mask, Field: LongWord): LongWord;
var
  Shift: Integer;
begin
  Shift := 0;
  while ((Mask shr Shift) and 1) = 0 do
    Inc(Shift);
  Result := (Value and not Mask) or ((Field shl Shift) and Mask);
end;

function DleBufferValues(const Layout: TDleLayout; WdeNow, PleNow: LongWord; out WdeValue, PleValue: LongWord): Boolean;
const
  WdePageSelectMask = $3;
  WdeStartBoundMask = $3F00;
  WdeFreePagesMask = $1FFF0000;
var
  Bound: LongWord;
begin
  Result := False;
  WdeValue := WdeNow;
  PleValue := PleNow;
  case Layout.Wde.PageBytes of
    WdePage64: WdeValue := ReplaceField(WdeValue, WdePageSelectMask, 0);
    WdePage128: WdeValue := ReplaceField(WdeValue, WdePageSelectMask, 1);
  else
    Exit;
  end;
  WdeValue := ReplaceField(WdeValue, WdeStartBoundMask, 0);
  WdeValue := ReplaceField(WdeValue, WdeFreePagesMask, Layout.Wde.LinkedPages);
  { The PLE starts where the WDE's pages end, in 8 KiB units. }
  Bound := ((LongWord(Layout.Wde.LinkedPages) + Layout.Wde.UnlinkedPages) * Layout.Wde.PageBytes div DleBoundUnit) and
    $FF;
  case Layout.Ple.PageBytes of
    PlePage128: PleValue := ReplaceField(PleValue, WdePageSelectMask, 1);
    PlePage256: PleValue := ReplaceField(PleValue, WdePageSelectMask, 2);
  else
    Exit;
  end;
  PleValue := ReplaceField(PleValue, WdeStartBoundMask, Bound);
  PleValue := ReplaceField(PleValue, WdeFreePagesMask, Layout.Ple.LinkedPages);
  Result := True;
end;

function QuotaValue(Minimum, Maximum: Word): LongWord;
begin
  Result := (LongWord(Minimum) and $FFF) or ((LongWord(Maximum) and $FFF) shl 16);
end;

procedure WdeQuotaValues(const Layout: TDleLayout; WlanCpuMinimum: Word; out Values: array of LongWord);
begin
  Values[0] := QuotaValue(Layout.WdeMinimum.HostInterface, Layout.WdeMaximum.HostInterface);
  Values[1] := QuotaValue(WlanCpuMinimum, Layout.WdeMaximum.WlanCpu);
  Values[2] := QuotaValue(Layout.WdeMinimum.PacketIn, Layout.WdeMaximum.PacketIn);
  Values[3] := QuotaValue(Layout.WdeMinimum.CpuIo, Layout.WdeMaximum.CpuIo);
end;

procedure PleQuotaValues(const Layout: TDleLayout; out Values: array of LongWord);
begin
  with Layout do
  begin
    Values[0] := QuotaValue(PleMinimum.Cmac0Transmit, PleMaximum.Cmac0Transmit);
    Values[1] := QuotaValue(PleMinimum.Cmac1Transmit, PleMaximum.Cmac1Transmit);
    Values[2] := QuotaValue(PleMinimum.C2h, PleMaximum.C2h);
    Values[3] := QuotaValue(PleMinimum.H2c, PleMaximum.H2c);
    Values[4] := QuotaValue(PleMinimum.WlanCpu, PleMaximum.WlanCpu);
    Values[5] := QuotaValue(PleMinimum.MpduProcessing, PleMaximum.MpduProcessing);
    Values[6] := QuotaValue(PleMinimum.Cmac0Dma, PleMaximum.Cmac0Dma);
    Values[7] := QuotaValue(PleMinimum.Cmac1Dma, PleMaximum.Cmac1Dma);
    Values[8] := QuotaValue(PleMinimum.BbReport, PleMaximum.BbReport);
    Values[9] := QuotaValue(PleMinimum.WdRelease, PleMaximum.WdRelease);
    Values[10] := QuotaValue(PleMinimum.CpuIo, PleMaximum.CpuIo);
    Values[11] := QuotaValue(PleMinimum.TransmitReport, PleMaximum.TransmitReport);
  end;
end;

function HfcProblem(const Quotas: TChipQuotas): PChar;
var
  Channel: Integer;
begin
  Result := nil;
  with Quotas do
  begin
    for Channel := 0 to HfcChannelCount - 2 do
    begin
      if (MissingChannels and (LongWord(1) shl Channel)) <> 0 then
        Continue;
      if ((Channels[Channel].Minimum <> 0) and (Channels[Channel].Minimum < Precost.Channels011)) or
        (Channels[Channel].Maximum > PublicPages.PublicMaximum) or (Channels[Channel].Group > 1) then
        Exit('a channel''s pages do not fit the public pages');
    end;
    if PublicPages.Group0 + PublicPages.Group1 <> PublicPages.PublicMaximum then
      Result := 'the groups do not add up to the public pages';
  end;
end;

procedure HfcValues(const Quotas: TChipQuotas; out Values: THfcRegisterValues);
var
  Channel: Integer;
begin
  with Quotas do
  begin
    for Channel := 0 to HfcChannelCount - 2 do
    begin
      Values.ChannelControl[Channel] := (LongWord(Channels[Channel].Minimum) and $1FFF) or
        ((LongWord(Channels[Channel].Maximum) and $1FFF) shl 16);
      if Channels[Channel].Group <> 0 then
        Values.ChannelControl[Channel] := Values.ChannelControl[Channel] or $80000000;
    end;
    Values.PublicControl1 := (LongWord(PublicPages.Group0) and $1FFF) or ((LongWord(PublicPages.Group1) and $1FFF) shl 16);
    Values.WpControl2 := PublicPages.WpThreshold and $1FFF;
    Values.ChannelPageControl := (LongWord(Precost.Channels011) and $1FF) or ((LongWord(Precost.H2c) and $1FF) shl 16);
    Values.PublicControl2 := PublicPages.PublicMaximum and $1FFF;
    Values.WpControl1 := (LongWord(Precost.WpChannels07) and $1FF) or ((LongWord(Precost.WpChannels811) and $1FF) shl 16);
  end;
end;

function HfcControlValue(Current: LongWord; const Precost: THfcPrecost; Mode: LongWord): LongWord;
begin
  Result := ReplaceField(Current, $6, Mode);
  Result := ReplaceField(Result, $30, Precost.Channels011Full);
  Result := ReplaceField(Result, $C00, Precost.H2cFull);
  Result := ReplaceField(Result, $C0, Precost.WpChannels07Full);
  Result := ReplaceField(Result, $300, Precost.WpChannels811Full);
end;

end.
