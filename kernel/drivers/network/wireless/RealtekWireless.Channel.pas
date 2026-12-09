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
  Tuning the RTL8852B to a channel as rtw89's __rtw89_set_channel does:
  the scheduler's transmissions stopped and the BB held in reset
  (rtw8852b_set_channel_help), the MAC's RF mode, subcarrier and band
  (__rtw8852bx_set_channel_mac), the BB's band, SCO, CCK filter, gain
  tables, bandwidth, CCK and 5 MHz masks (__rtw8852bx_set_channel_bb),
  the synthesizer and RX baseband filter of both RF paths
  (rtw8852b_set_channel_rf: RF 0x18 with the LCK check), then the
  transmit power (RealtekWireless.TransmitPower) and the BB released.
  Also bb_sethw's gain bases and the power trim (rtw8852bx_power_trim).
}
unit RealtekWireless.Channel;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.ChannelPlan;

{ Tunes to Channel (passive level). }
procedure SetRealtekChannel(Device: PRealtekDevice; const Channel: TRealtekChannel);
{ __rtw8852bx_bb_sethw: after the BB table; reads the RPL bases. }
procedure SetBbHardware(Device: PRealtekDevice);
{ __rtw8852bx_power_trim: the efuse's thermal and PA bias trims. }
procedure TrimPower(Device: PRealtekDevice);
{ rtw89_mac_cfg_ppdu_status_ax: PPDU status reports (with the PHY
  status that gives the RSSI) to the host. }
procedure EnablePpduStatus(Device: PRealtekDevice; Enable: Boolean);
{ rtw8852bx_set_gain_offset: the efuse's RX gain offsets for Subband. }
procedure SetGainOffset(Device: PRealtekDevice; Subband: Byte);
{ The scheduler's transmissions (R_AX_CTN_TXEN through the firmware's
  register messages): the old enables. }
function StopScheduledTransmit(Device: PRealtekDevice): Word;
procedure ResumeScheduledTransmit(Device: PRealtekDevice; Enables: Word);

implementation

uses
  Kernel.Scheduler,
  IntelWireless.Bytes,
  RealtekWireless.Models,
  RealtekWireless.EfuseData,
  RealtekWireless.Commands,
  RealtekWireless.Phy,
  RealtekWireless.TransmitPower,
  Debug.Output;

const
  RegWmacRfmod = $C010;
  BitWmacRfmodMask = $3;
  RegTxSubCarrierValue = $C088;
  RegTxrateChk = $C628;
  BitBandMode = $10;
  BitCheckCckEn = $1;
  BitRtsLimitInOfdm6 = $2;
  RegCtnTxen = $C348;
  BitCtnTxenAllMask = $FFFF;
  RegPpduStat = $CE40;
  BitPpduStatRptEn = $1;
  BitAppMacInfoRpt = $2;
  BitAppPlcpHdrRpt = $8;
  BitPpduStatRptCrc32 = $20;
  RegHwRptFwd = $9C18;
  BitFwdPpduStatMask = $3;
  PpduReportToHost = 1;
  RegPwrMacidLmtTable0 = $D36C;
  RegPwrMacidLmtTable127 = $D568;

  { BB. }
  RegRxscobc = $23B0;
  BitRxscobcTh = $7FFFF;
  RegRxscocck = $23B4;
  BitRxscocckTh = $7FFFF;
  RegP0AgcRsvd = $4ACC;
  RegP1AgcRsvd = $4AD8;
  RegPath0GTia1Lna6Op1dbV1 = $4694;
  RegPath1GTia1Lna6Op1dbV1 = $4778;
  BitPathRGOffsetMask = $FF0000;
  RegP0Rpl1 = $49B0;
  RegP1Rpl1 = $4A00;
  BitRpl1BiasMask = $FF;
  BitRpl1Mask = $FFFFFF00;
  RegRxRplOfst = $23AC;
  BitRxRplOfstCckMask = $7F;
  RegP0Rpl2 = $49B4;
  RegP1Rpl2 = $4A04;
  RegP0Rpl3 = $49B8;
  RegP1Rpl3 = $4A08;
  RegPath0BandSelV1 = $4738;
  RegPath1BandSelV1 = $4AA4;
  BitPathBandSel = $20000;
  BitPathBtShare = $80000;
  BitPathBtgPath = $400000;
  RegFc0BwV1 = $49C0;
  BitFc0BwInv = $7F;
  BitFc0BwSet = $C0000000;
  BitAntRxBtSeg0 = $3C00000;
  RegTxfir0 = $2300;
  BitTxfirCoefficients = $FFFFFF;
  RegChbwModV1 = $49C4;
  BitAntRxSeg0 = $F;
  BitChbwModSbw = $3000;
  BitChbwModPrich = $F00;
  BitBtShare = $4000;
  RegP0RfmodeOriRx = $12AC;
  RegP1RfmodeOriRx = $32AC;
  BitRfmodeOriRxAll = $FFF000;
  RegRxsc = $237C;
  BitRxscEn = $1;
  RegUpdClkAdc = $700;
  BitEnableCck = $20;
  RegRxcca = $2344;
  BitRxccaDis = $80000000;
  RegPath05mdetV1 = $46F8;
  RegPath15mdetV1 = $47B8;
  Bit5mdetEn = $1000;
  Bit5mdetTh = $3F;
  Bit5mdetSb2 = $100;
  Bit5mdetSb0 = $40;
  RegAssignSbdOptV1 = $4440;
  BitAssignSbdOptEnV1 = $80000000;
  RegS0HwSiDis = $1200;
  RegS1HwSiDis = $3200;
  BitHwSiDisTrigger = $70000000;
  RegRstbAsync = $704;
  BitRstbAsyncAll = $2;
  RegP0EnSoundWoNdp = $D7C;
  RegP1EnSoundWoNdp = $2D7C;
  BitEnSoundWoNdp = $2;
  RegBtDynDcEstEnV1 = $4420;
  BitBtDynDcEstEnMsk = $80000000;
  RegGntBtWgtEn = $C6C;
  BitGntBtWgtEn = $200000;
  RegMacPinSel = $734;
  BitChIdxSeg0 = $FF0000;
  RegPdCtrl = $C3C;
  BitPdHitDis = $200;
  RegAdcFifo = $20FC;
  BitAdcFifoRst = $FF000000;
  RegP0TxpwRstb = $58DC;
  RegP1TxpwRstb = $78DC;
  BitTxpwRstbManon = $40000000;
  RegP0TssiTrk = $5818;
  RegP1TssiTrk = $7818;
  BitTssiTrkEn = $40000000;

  { RF. }
  RfCfgch = $18;
  RfCfgchV1 = $10018;
  RfCfgchBw = $C00;
  RfCfgchPowLck = $8000;
  RfCfgchTrxAh = $4000;
  RfCfgchBcn = $2000;
  RfCfgchBw2 = $1000;
  RfCfgchBand1 = $30000;
  RfCfgchBand0 = $300;
  RfCfgchCh = $FF;
  RfLdo = $B1;
  RfLdoSel = $1C0;
  RfLpf = $B7;
  RfLpfBusy = $100;
  RfSynfb = $C5;
  RfSynfbLk = $8000;
  RfMmd = $D5;
  RfMmdRstEn = $100;
  RfMmdRstSyn = $40;
  RfLckTrg = $D3;
  RfLckTrgsel = $100;
  RfPow = $A0;
  RfPowSyn = $C;
  RfSx = $AF;
  RfSynlut = $DD;
  RfSynlutMod = $10;
  RfLckst = $CF;
  RfLckstBin = $1;
  RfLutwe2 = $EE;
  RfLutwe2Rtxbw = $4;
  RfLutwa = $33;
  RfLutwaM2 = $1F;
  RfLutwd0 = $3F;
  RfLutwd0Lb = $3F;
  RfTm2 = $43;
  RfTm2Off = $F0000;
  RfBiasa = $60;
  RfBiasaTxg = $F000;
  RfBiasaTxa = $F0000;
  RfMask = $FFFFF;
  InvalidRfData = $FFFFFFFF;

  { The firmware's register messages (RTW89_FWCMD_H2CREG_FUNC_SCH_TX_EN). }
  RegisterFunctionScheduleTransmit = 5;
  ReplyFunctionTransmitPaused = 4;

function Clamp8(Value, Low, High: LongInt): LongWord;
begin
  if Value < Low then
    Value := Low;
  if Value > High then
    Value := High;
  Result := LongWord(Value) and $FF;
end;

{ --- The MAC --------------------------------------------------------------------- }

procedure SetChannelMac(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Subchannel20, Subchannel40: Byte;
begin
  Subchannel20 := 0;
  Subchannel40 := 0;
  if Channel.Width = RealtekWidth80 then
    Subchannel40 := TransmitSubchannel(Channel, RealtekWidth40);
  if Channel.Width in [RealtekWidth40, RealtekWidth80] then
    Subchannel20 := TransmitSubchannel(Channel, RealtekWidth20);
  case Channel.Width of
    RealtekWidth80:
      begin
        WriteMask8(Device, RegWmacRfmod, BitWmacRfmodMask, 2);
        Write32(Device, RegTxSubCarrierValue, Subchannel20 or (Subchannel40 shl 4));
      end;
    RealtekWidth40:
      begin
        WriteMask8(Device, RegWmacRfmod, BitWmacRfmodMask, 1);
        Write32(Device, RegTxSubCarrierValue, Subchannel20);
      end;
  else
    Clear8(Device, RegWmacRfmod, BitWmacRfmodMask);
    Write32(Device, RegTxSubCarrierValue, 0);
  end;
  if Channel.Channel > 14 then
  begin
    Clear8(Device, RegTxrateChk, BitBandMode);
    Set8(Device, RegTxrateChk, BitCheckCckEn or BitRtsLimitInOfdm6);
  end
  else
  begin
    Set8(Device, RegTxrateChk, BitBandMode);
    Clear8(Device, RegTxrateChk, BitCheckCckEn or BitRtsLimitInOfdm6);
  end;
end;

{ --- The BB ---------------------------------------------------------------------- }

const
  BarkerThreshold: array[0..13] of LongWord = ($1CFEA, $1D0E1, $1D1D7, $1D2CD, $1D3C3, $1D4B9, $1D5B0, $1D6A6,
    $1D79C, $1D892, $1D988, $1DA7F, $1DB75, $1DDC4);
  CckThreshold: array[0..13] of LongWord = ($27DE3, $27F35, $28088, $281DA, $2832D, $2847F, $285D2, $28724,
    $28877, $289C9, $28B1C, $28C6E, $28DC1, $290ED);
  { The CCK transmit filter (channel 14 has its own). }
  CckFilter: array[0..7] of LongWord = ($3D23FF, $29B354, $FC1C8, $FDB053, $F86F9A, $FAEF92, $FE5FCC, $FFDFF5);
  CckFilterChannel14: array[0..7] of LongWord = ($3B13FF, $1C42DE, $FDB0AD, $F60F6E, $FD8F92, $2D011, $1C02C,
    $FFF00A);
  { rtw8852bx bb_gain_lna / bb_gain_tia: register per path for 2.4 and 5 GHz, mask. }
  LnaRegister2Ghz: array[0..LnaGainCount - 1, 0..1] of LongWord = (($4678, $475C), ($4678, $475C), ($467C, $4760),
    ($467C, $4760), ($467C, $4760), ($467C, $4760), ($4680, $4764));
  LnaRegister5Ghz: array[0..LnaGainCount - 1, 0..1] of LongWord = (($45DC, $4740), ($45DC, $4740), ($4660, $4744),
    ($4660, $4744), ($4660, $4744), ($4660, $4744), ($4664, $4748));
  LnaMask: array[0..LnaGainCount - 1] of LongWord = ($FF0000, $FF000000, $FF, $FF00, $FF0000, $FF000000, $FF);
  TiaRegister2Ghz: array[0..1] of LongWord = ($4680, $4764);
  TiaRegister5Ghz: array[0..1] of LongWord = ($4664, $4748);
  TiaMask: array[0..TiaGainCount - 1] of LongWord = ($FF0000, $FF000000);

procedure SetGainError(Device: PRealtekDevice; Subband: Byte; Path: Integer);
var
  Band, Index: Integer;
  Address: LongWord;
begin
  Band := BbGainBandOf(Subband);
  for Index := 0 to LnaGainCount - 1 do
  begin
    if Subband = Subband2Ghz then
      Address := LnaRegister2Ghz[Index, Path]
    else
      Address := LnaRegister5Ghz[Index, Path];
    BbWriteMask32(Device, Address, LnaMask[Index], Byte(Device^.Gain.LnaGain[Band, Path, Index]));
  end;
  for Index := 0 to TiaGainCount - 1 do
  begin
    if Subband = Subband2Ghz then
      Address := TiaRegister2Ghz[Path]
    else
      Address := TiaRegister5Ghz[Path];
    BbWriteMask32(Device, Address, TiaMask[Index], Byte(Device^.Gain.TiaGain[Band, Path, Index]));
  end;
end;

{ rtw8852bx_set_gain_offset (the efuse's RX gain offsets). }
procedure SetGainOffset(Device: PRealtekDevice; Subband: Byte);
const
  GainErrorRegister: array[0..1] of LongWord = (RegP0AgcRsvd, RegP1AgcRsvd);
  RssiOffsetRegister: array[0..1] of LongWord = (RegPath0GTia1Lna6Op1dbV1, RegPath1GTia1Lna6Op1dbV1);
var
  Efuse: ^TRealtekEfuseData;
  Path: Integer;
  OffsetA, OffsetB, OffsetOfdm, OffsetCck, Value: LongInt;
  OfdmBand: Byte;
begin
  Efuse := @Device^.Efuse;
  if Efuse^.CompensationValid and (Subband <= Subband5GhzBand4) then
    for Path := 0 to 1 do
      BbWriteMask32(Device, GainErrorRegister[Path], $FF, Clamp8(Efuse^.Compensation[Path, Subband] * 4, -128, 127));
  if not Efuse^.OffsetValid then
    Exit;
  OfdmBand := GainOffsetBandOf(Subband);
  OffsetA := -Efuse^.Offset[0, OfdmBand];
  OffsetB := -Efuse^.Offset[1, OfdmBand];
  Value := -((OffsetA * 4) + (ShiftRightSigned(Efuse^.OffsetBase, 2)));
  BbWriteMask32(Device, RssiOffsetRegister[0], BitPathRGOffsetMask, Clamp8(Value, -128, 127));
  Value := -((OffsetB * 4) + (ShiftRightSigned(Efuse^.OffsetBase, 2)));
  BbWriteMask32(Device, RssiOffsetRegister[1], BitPathRGOffsetMask, Clamp8(Value, -128, 127));
  OffsetOfdm := -Efuse^.Offset[0, OfdmBand];
  OffsetCck := -Efuse^.Offset[0, GainOffset2GhzCck];
  Value := OffsetOfdm * 16 + Efuse^.OffsetBase;
  BbWriteMask32(Device, RegP0Rpl1, BitRpl1BiasMask, Clamp8(Value, -128, 127));
  Value := OffsetOfdm * 16 + Efuse^.RssiBase;
  BbWriteMask32(Device, RegP1Rpl1, BitRpl1BiasMask, Clamp8(Value, -128, 127));
  if Subband = Subband2Ghz then
  begin
    Value := OffsetCck * 8 + ShiftRightSigned(Efuse^.OffsetBase, 1);
    BbWriteMask32(Device, RegRxRplOfst, BitRxRplOfstCckMask, Clamp8(Value, -64, 63) and $7F);
  end;
end;

function AverageRpl(A, B: ShortInt): LongWord;
begin
  Result := LongWord(ShiftRightSigned(LongInt(A) + LongInt(B), 1)) and $FF;
end;

{ rtw8852bx_set_rxsc_rpl_comp. }
procedure SetRpl(Device: PRealtekDevice; Subband: Byte);
var
  Band: Integer;
  Value: LongWord;
begin
  Band := BbGainBandOf(Subband);
  with Device^.Gain do
  begin
    Value := (AverageRpl(RplOffset20[Band, 0], RplOffset20[Band, 1]) shl 8) or
      (AverageRpl(RplOffset40[Band, 0, 0], RplOffset40[Band, 1, 0]) shl 16) or
      (AverageRpl(RplOffset40[Band, 0, 1], RplOffset40[Band, 1, 1]) shl 24);
    BbWriteMask32(Device, RegP0Rpl1, BitRpl1Mask, Value shr 8);
    BbWriteMask32(Device, RegP1Rpl1, BitRpl1Mask, Value shr 8);
    Value := AverageRpl(RplOffset40[Band, 0, 2], RplOffset40[Band, 1, 2]) or
      (AverageRpl(RplOffset80[Band, 0, 0], RplOffset80[Band, 1, 0]) shl 8) or
      (AverageRpl(RplOffset80[Band, 0, 1], RplOffset80[Band, 1, 1]) shl 16) or
      (AverageRpl(RplOffset80[Band, 0, 10], RplOffset80[Band, 1, 10]) shl 24);
    BbWrite32(Device, RegP0Rpl2, Value);
    BbWrite32(Device, RegP1Rpl2, Value);
    Value := AverageRpl(RplOffset80[Band, 0, 2], RplOffset80[Band, 1, 2]) or
      (AverageRpl(RplOffset80[Band, 0, 3], RplOffset80[Band, 1, 3]) shl 8) or
      (AverageRpl(RplOffset80[Band, 0, 4], RplOffset80[Band, 1, 4]) shl 16) or
      (AverageRpl(RplOffset80[Band, 0, 9], RplOffset80[Band, 1, 9]) shl 24);
    BbWrite32(Device, RegP0Rpl3, Value);
    BbWrite32(Device, RegP1Rpl3, Value);
  end;
end;

procedure ControlChannel(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Is2Ghz: Boolean;
  Index: Integer;
begin
  Is2Ghz := Channel.Channel <= 14;
  BbWriteMask32(Device, RegPath0BandSelV1, BitPathBandSel, Ord(Is2Ghz));
  BbWriteMask32(Device, RegPath1BandSelV1, BitPathBandSel, Ord(Is2Ghz));
  BbWriteMask32(Device, RegFc0BwV1, BitFc0BwInv, ScoCompensation(Channel.Channel));
  if Channel.Band = RealtekBand6Ghz then
    Exit;
  for Index := 0 to 7 do
    if Channel.Channel = 14 then
      BbWriteMask32(Device, RegTxfir0 + LongWord(Index) * 4, BitTxfirCoefficients, CckFilterChannel14[Index])
    else
      BbWriteMask32(Device, RegTxfir0 + LongWord(Index) * 4, BitTxfirCoefficients, CckFilter[Index]);
  SetGainError(Device, Channel.Subband, 0);
  SetGainError(Device, Channel.Subband, 1);
  SetGainOffset(Device, Channel.Subband);
  SetRpl(Device, Channel.Subband);
end;

{ rtw8852b_bw_setting. }
procedure SetAdcBandwidth(Device: PRealtekDevice; Path: Integer);
const
  AdcSelect: array[0..1] of LongWord = ($C0EC, $C1EC);
  WideAdcSelect: array[0..1] of LongWord = ($C0E4, $C1E4);
begin
  BbWriteMask32(Device, AdcSelect[Path], $6000, 0);
  BbWriteMask32(Device, WideAdcSelect[Path], $30, 2);
end;

procedure ControlBandwidth(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  ReceivePath: LongWord;
begin
  ReceivePath := BbReadMask32(Device, RegChbwModV1, BitAntRxSeg0);
  case Channel.Width of
    RealtekWidth40:
      begin
        BbWriteMask32(Device, RegFc0BwV1, BitFc0BwSet, 1);
        BbWriteMask32(Device, RegChbwModV1, BitChbwModSbw, 0);
        BbWriteMask32(Device, RegChbwModV1, BitChbwModPrich, Channel.PrimaryIndex);
        BbWriteMask32(Device, RegP0RfmodeOriRx, BitRfmodeOriRxAll, $333);
        BbWriteMask32(Device, RegP1RfmodeOriRx, BitRfmodeOriRxAll, $333);
        BbWriteMask32(Device, RegRxsc, BitRxscEn, Ord(Channel.PrimaryIndex = Subchannel20Upper));
      end;
    RealtekWidth80:
      begin
        BbWriteMask32(Device, RegFc0BwV1, BitFc0BwSet, 2);
        BbWriteMask32(Device, RegChbwModV1, BitChbwModSbw, 0);
        BbWriteMask32(Device, RegChbwModV1, BitChbwModPrich, Channel.PrimaryIndex);
        BbWriteMask32(Device, RegP0RfmodeOriRx, BitRfmodeOriRxAll, $333);
        BbWriteMask32(Device, RegP1RfmodeOriRx, BitRfmodeOriRxAll, $333);
      end;
  else
    BbWriteMask32(Device, RegFc0BwV1, BitFc0BwSet, 0);
    BbWriteMask32(Device, RegChbwModV1, BitChbwModSbw, 0);
    BbWriteMask32(Device, RegChbwModV1, BitChbwModPrich, 0);
    BbWriteMask32(Device, RegP0RfmodeOriRx, BitRfmodeOriRxAll, $333);
    BbWriteMask32(Device, RegP1RfmodeOriRx, BitRfmodeOriRxAll, $333);
  end;
  SetAdcBandwidth(Device, 0);
  SetAdcBandwidth(Device, 1);
  if ReceivePath = 1 then
    BbWriteMask32(Device, RegP1RfmodeOriRx, BitRfmodeOriRxAll, $111)
  else if ReceivePath = 2 then
    BbWriteMask32(Device, RegP0RfmodeOriRx, BitRfmodeOriRxAll, $111);
end;

procedure ControlCck(Device: PRealtekDevice; Enable: Boolean);
begin
  BbWriteMask32(Device, RegUpdClkAdc, BitEnableCck, Ord(Enable));
  BbWriteMask32(Device, RegRxcca, BitRxccaDis, Ord(not Enable));
end;

procedure SetFiveMegahertzMask(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Enable, MaskLow: Boolean;
  Sb2, Sb0: LongWord;
begin
  MaskLow := False;
  case Channel.Width of
    RealtekWidth40:
      begin
        Enable := True;
        MaskLow := Channel.PrimaryIndex = Subchannel20Lower;
      end;
    RealtekWidth80:
      begin
        Enable := Channel.PrimaryIndex in [Subchannel20Upmost, Subchannel20Lowest];
        MaskLow := Channel.PrimaryIndex = Subchannel20Lowest;
      end;
  else
    Enable := False;
  end;
  if not Enable then
  begin
    BbWriteMask32(Device, RegPath05mdetV1, Bit5mdetEn, 0);
    BbWriteMask32(Device, RegPath15mdetV1, Bit5mdetEn, 0);
    BbWriteMask32(Device, RegAssignSbdOptV1, BitAssignSbdOptEnV1, 0);
    Exit;
  end;
  if MaskLow then
  begin
    Sb2 := 0;
    Sb0 := 1;
  end
  else
  begin
    Sb2 := 1;
    Sb0 := 0;
  end;
  BbWriteMask32(Device, RegPath05mdetV1, Bit5mdetTh, 4);
  BbWriteMask32(Device, RegPath05mdetV1, Bit5mdetEn, 1);
  BbWriteMask32(Device, RegPath05mdetV1, Bit5mdetSb2, Sb2);
  BbWriteMask32(Device, RegPath05mdetV1, Bit5mdetSb0, Sb0);
  BbWriteMask32(Device, RegPath15mdetV1, Bit5mdetTh, 4);
  BbWriteMask32(Device, RegPath15mdetV1, Bit5mdetEn, 1);
  BbWriteMask32(Device, RegPath15mdetV1, Bit5mdetSb2, Sb2);
  BbWriteMask32(Device, RegPath15mdetV1, Bit5mdetSb0, Sb0);
  BbWriteMask32(Device, RegAssignSbdOptV1, BitAssignSbdOptEnV1, 1);
end;

procedure ResetBbAll(Device: PRealtekDevice);
begin
  BbWriteMask32(Device, RegS0HwSiDis, BitHwSiDisTrigger, 7);
  BbWriteMask32(Device, RegS1HwSiDis, BitHwSiDisTrigger, 7);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 1);
  BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 0);
  BbWriteMask32(Device, RegS0HwSiDis, BitHwSiDisTrigger, 0);
  BbWriteMask32(Device, RegS1HwSiDis, BitHwSiDisTrigger, 0);
  BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 1);
end;

procedure SetChannelBb(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  CckEnabled: Boolean;
begin
  CckEnabled := Channel.Channel <= 14;
  if CckEnabled then
  begin
    BbWriteMask32(Device, RegRxscobc, BitRxscobcTh, BarkerThreshold[Channel.PrimaryChannel - 1]);
    BbWriteMask32(Device, RegRxscocck, BitRxscocckTh, CckThreshold[Channel.PrimaryChannel - 1]);
  end;
  ControlChannel(Device, Channel);
  ControlBandwidth(Device, Channel);
  ControlCck(Device, CckEnabled);
  if Channel.Band = RealtekBand5Ghz then
  begin
    BbWriteMask32(Device, RegPath0BandSelV1, BitPathBtShare, 0);
    BbWriteMask32(Device, RegPath0BandSelV1, BitPathBtgPath, 0);
    BbWriteMask32(Device, RegPath1BandSelV1, BitPathBtShare, 0);
    BbWriteMask32(Device, RegPath1BandSelV1, BitPathBtgPath, 0);
    BbWriteMask32(Device, RegChbwModV1, BitBtShare, 0);
    BbWriteMask32(Device, RegFc0BwV1, BitAntRxBtSeg0, 0);
    BbWriteMask32(Device, RegBtDynDcEstEnV1, BitBtDynDcEstEnMsk, 0);
    BbWriteMask32(Device, RegGntBtWgtEn, BitGntBtWgtEn, 0);
  end;
  BbWriteMask32(Device, RegMacPinSel, BitChIdxSeg0, EncodeChannelIndex(Channel.PrimaryChannel, Channel.Band));
  SetFiveMegahertzMask(Device, Channel);
  ResetBbAll(Device);
end;

{ --- The RF ---------------------------------------------------------------------- }

{ _set_s0_arfc18: True when the LCK timed out. }
function SetPathARf18(Device: PRealtekDevice; Value: LongWord): Boolean;
var
  Saved: LongWord;
  Waited: Integer;
begin
  Saved := RfRead(Device, 0, RfLdo, RfMask);
  RfWrite(Device, 0, RfLdo, RfLdoSel, 1);
  RfWrite(Device, 0, RfCfgch, RfMask, Value);
  Waited := 0;
  while (RfRead(Device, 0, RfLpf, RfLpfBusy) <> 0) and (Waited < 1000) do
  begin
    WaitMicroseconds(1);
    Inc(Waited);
  end;
  Result := Waited >= 1000;
  RfWrite(Device, 0, RfLdo, RfMask, Saved);
end;

procedure RetriggerLck(Device: PRealtekDevice);
begin
  RfWrite(Device, 0, RfLckTrg, RfLckTrgsel, 1);
  SetPathARf18(Device, RfRead(Device, 0, RfCfgch, RfMask));
  RfWrite(Device, 0, RfLckTrg, RfLckTrgsel, 0);
end;

{ _lck_check. }
procedure CheckLck(Device: PRealtekDevice);
begin
  if RfRead(Device, 0, RfSynfb, RfSynfbLk) = 0 then
  begin
    RfWrite(Device, 0, RfMmd, RfMmdRstEn, 1);
    RfWrite(Device, 0, RfMmd, RfMmdRstSyn, 0);
    RfWrite(Device, 0, RfMmd, RfMmdRstSyn, 1);
    RfWrite(Device, 0, RfMmd, RfMmdRstEn, 0);
  end;
  WaitMicroseconds(10);
  if RfRead(Device, 0, RfSynfb, RfSynfbLk) = 0 then
    RetriggerLck(Device);
  if RfRead(Device, 0, RfSynfb, RfSynfbLk) = 0 then
  begin
    SayLine(Device, 'RF: the synthesizer did not lock; switching it off and on');
    RfWrite(Device, 0, RfPow, RfMask, RfRead(Device, 0, RfPow, RfMask));
    RfWrite(Device, 0, RfSx, RfMask, RfRead(Device, 0, RfSx, RfMask));
    RfWrite(Device, 0, RfSynlut, RfSynlutMod, 1);
    RfWrite(Device, 0, RfPow, RfPowSyn, 0);
    RfWrite(Device, 0, RfPow, RfPowSyn, 3);
    RfWrite(Device, 0, RfSynlut, RfSynlutMod, 0);
    RetriggerLck(Device);
  end;
end;

{ _ch_setting. }
procedure SetRfChannel(Device: PRealtekDevice; Path: Integer; Center: Byte; Primary: Boolean);
var
  Address, Value: LongWord;
begin
  if Primary then
    Address := RfCfgch
  else
    Address := RfCfgchV1;
  Value := RfRead(Device, Path, Address, RfMask);
  Value := Value and not (RfCfgchBand1 or RfCfgchPowLck or RfCfgchTrxAh or RfCfgchBcn or RfCfgchBand0 or RfCfgchCh);
  Value := Value or Center;
  if Center > 14 then
    Value := Value or (1 shl 16) or (1 shl 8);
  Value := (Value and not (RfCfgchPowLck or RfCfgchTrxAh or RfCfgchBcn or RfCfgchBw2) and RfMask) or RfCfgchBw2;
  if (Path = 0) and Primary then
  begin
    if not SetPathARf18(Device, Value) then
      CheckLck(Device);
  end
  else
    RfWrite(Device, Path, Address, RfMask, Value);
  RfWrite(Device, Path, RfLckst, RfLckstBin, 0);
  RfWrite(Device, Path, RfLckst, RfLckstBin, 1);
end;

{ _bw_setting. }
procedure SetRfBandwidth(Device: PRealtekDevice; Path: Integer; Width: Byte; Primary: Boolean);
var
  Address, Value, Field: LongWord;
begin
  if Primary then
    Address := RfCfgch
  else
    Address := RfCfgchV1;
  Value := RfRead(Device, Path, Address, RfMask);
  if Value = InvalidRfData then
    Exit;
  case Width of
    RealtekWidth40: Field := 2;
    RealtekWidth80: Field := 1;
  else
    Field := 3;
  end;
  Value := (Value and not RfCfgchBw) or (Field shl 10);
  Value := (Value and not (RfCfgchPowLck or RfCfgchTrxAh or RfCfgchBcn or RfCfgchBw2) and RfMask) or RfCfgchBw2;
  RfWrite(Device, Path, Address, RfMask, Value);
end;

{ _set_rxbb_bw. }
procedure SetReceiveBasebandBandwidth(Device: PRealtekDevice; Path: Integer; Width: Byte);
var
  Value: LongWord;
begin
  RfWrite(Device, Path, RfLutwe2, RfLutwe2Rtxbw, 1);
  RfWrite(Device, Path, RfLutwa, RfLutwaM2, $12);
  case Width of
    RealtekWidth20: Value := $1B;
    RealtekWidth40: Value := $13;
    RealtekWidth80: Value := $B;
  else
    Value := 3;
  end;
  RfWrite(Device, Path, RfLutwd0, RfLutwd0Lb, Value);
  RfWrite(Device, Path, RfLutwe2, RfLutwe2Rtxbw, 0);
end;

procedure SetChannelRf(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Path: Integer;
begin
  SetRfChannel(Device, 0, Channel.Channel, True);
  SetRfChannel(Device, 1, Channel.Channel, True);
  SetRfChannel(Device, 0, Channel.Channel, False);
  SetRfChannel(Device, 1, Channel.Channel, False);
  SetRfBandwidth(Device, 0, Channel.Width, True);
  SetRfBandwidth(Device, 1, Channel.Width, True);
  SetRfBandwidth(Device, 0, Channel.Width, False);
  SetRfBandwidth(Device, 1, Channel.Width, False);
  for Path := 0 to 1 do
    SetReceiveBasebandBandwidth(Device, Path, Channel.Width);
end;

{ --- Around the switch ----------------------------------------------------------- }

function StopScheduledTransmit(Device: PRealtekDevice): Word;
var
  Request, Reply: TRegisterMessage;
begin
  Result := Read16(Device, RegCtnTxen);
  FillChar(Request, SizeOf(Request), 0);
  { rtw89_h2creg_sch_tx_en: w0 31:16 the enables, w1 15:0 the mask,
    bit 16 the band. }
  Request[1] := BitCtnTxenAllMask;
  if not ExchangeRegisterMessage(Device, RegisterFunctionScheduleTransmit, Request, 6, Reply) or
    ((Reply[0] and $7F) <> ReplyFunctionTransmitPaused) then
    SayLine(Device, 'the firmware did not pause the scheduler for the channel switch');
end;

procedure ResumeScheduledTransmit(Device: PRealtekDevice; Enables: Word);
var
  Request, Reply: TRegisterMessage;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request[0] := LongWord(Enables) shl 16;
  Request[1] := BitCtnTxenAllMask;
  ExchangeRegisterMessage(Device, RegisterFunctionScheduleTransmit, Request, 6, Reply);
end;

procedure EnablePpduStatus(Device: PRealtekDevice; Enable: Boolean);
begin
  if not Enable then
  begin
    Clear32(Device, RegPpduStat, BitPpduStatRptEn);
    Exit;
  end;
  Write32(Device, RegPpduStat, BitPpduStatRptEn or BitAppMacInfoRpt or BitAppPlcpHdrRpt or BitPpduStatRptCrc32);
  WriteMask32(Device, RegHwRptFwd, BitFwdPpduStatMask, PpduReportToHost);
end;

procedure EnableTssiContinuous(Device: PRealtekDevice; Enable: Boolean);
begin
  BbWriteMask32(Device, RegP0TxpwRstb, BitTxpwRstbManon, Ord(not Enable));
  BbWriteMask32(Device, RegP0TssiTrk, BitTssiTrkEn, Ord(not Enable));
  BbWriteMask32(Device, RegP1TxpwRstb, BitTxpwRstbManon, Ord(not Enable));
  BbWriteMask32(Device, RegP1TssiTrk, BitTssiTrkEn, Ord(not Enable));
end;

{ rtw8852b_bb_reset_en. }
procedure EnableBb(Device: PRealtekDevice; Band: Byte; Enable: Boolean);
begin
  if Enable then
  begin
    BbWriteMask32(Device, RegS0HwSiDis, BitHwSiDisTrigger, 0);
    BbWriteMask32(Device, RegS1HwSiDis, BitHwSiDisTrigger, 0);
    BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 1);
    if Band = RealtekBand2Ghz then
      BbWriteMask32(Device, RegRxcca, BitRxccaDis, 0);
    BbWriteMask32(Device, RegPdCtrl, BitPdHitDis, 0);
  end
  else
  begin
    BbWriteMask32(Device, RegRxcca, BitRxccaDis, 1);
    BbWriteMask32(Device, RegPdCtrl, BitPdHitDis, 1);
    BbWriteMask32(Device, RegS0HwSiDis, BitHwSiDisTrigger, 7);
    BbWriteMask32(Device, RegS1HwSiDis, BitHwSiDisTrigger, 7);
    WaitMicroseconds(1);
    BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 0);
  end;
end;

procedure SetRealtekChannel(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Enables: Word;
begin
  if not Channel.Valid then
    Exit;
  { rtw8852b_set_channel_help (enter). }
  Enables := StopScheduledTransmit(Device);
  EnablePpduStatus(Device, False);
  EnableTssiContinuous(Device, False);
  BbWriteMask32(Device, RegAdcFifo, BitAdcFifoRst, $F);
  WaitMicroseconds(40);
  EnableBb(Device, Channel.Band, False);

  SetChannelMac(Device, Channel);
  SetChannelBb(Device, Channel);
  SetChannelRf(Device, Channel);
  Device^.Channel := Channel;
  SetTransmitPower(Device, Channel);

  { rtw8852b_set_channel_help (leave). }
  EnablePpduStatus(Device, True);
  BbWriteMask32(Device, RegAdcFifo, BitAdcFifoRst, 0);
  EnableTssiContinuous(Device, True);
  EnableBb(Device, Channel.Band, True);
  ResumeScheduledTransmit(Device, Enables);
end;

{ --- Once, after the tables ------------------------------------------------------- }

procedure SetBbHardware(Device: PRealtekDevice);
var
  Address: LongWord;
begin
  BbWriteMask32(Device, RegP0EnSoundWoNdp, BitEnSoundWoNdp, 0);
  BbWriteMask32(Device, RegP1EnSoundWoNdp, BitEnSoundWoNdp, 0);
  Address := RegPwrMacidLmtTable0;
  while Address <= RegPwrMacidLmtTable127 do
  begin
    Write32(Device, Address, 0);
    Inc(Address, 4);
  end;
  Device^.Efuse.OffsetBase := ShortInt(BbReadMask32(Device, RegP0Rpl1, BitRpl1BiasMask));
  Device^.Efuse.RssiBase := ShortInt(BbReadMask32(Device, RegP1Rpl1, BitRpl1BiasMask));
end;

procedure TrimPower(Device: PRealtekDevice);
var
  Path: Integer;
begin
  if Device^.Efuse.ThermalTrimValid then
    for Path := 0 to 1 do
      RfWrite(Device, Path, RfTm2, RfTm2Off, ThermalTrimSetting(Device^.Efuse.ThermalTrim[Path]));
  if Device^.Efuse.PaBiasTrimValid then
    for Path := 0 to 1 do
    begin
      RfWrite(Device, Path, RfBiasa, RfBiasaTxg, Device^.Efuse.PaBiasTrim[Path] and $F);
      RfWrite(Device, Path, RfBiasa, RfBiasaTxa, Device^.Efuse.PaBiasTrim[Path] shr 4);
    end;
end;

end.
