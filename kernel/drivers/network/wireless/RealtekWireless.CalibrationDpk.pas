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
  The RTL8852B's digital predistortion calibration (DPK of
  rtw8852b_rfk.c): the DPD backoff (_set_dpd_backoff), per path the
  KIP's power and clocks, the TX AGC and RX gain found by the AGC loop
  (sync, DC and correlation checks, gain loss, _dpk_agc), the MDPD
  coefficients learnt (_dpk_idl_mpa) and filled in (_dpk_fill_result),
  with the BB, AFE, KIP and RF restored after; and the thermal tracking
  every two seconds that moves the predistortion's power scale with the
  temperature (_dpk_track, with phy.c's averaged thermal values).
}
unit RealtekWireless.CalibrationDpk;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw8852b_dpk_init. }
procedure InitializeDpk(Device: PRealtekDevice);
{ rtw8852b_dpk: the scheduler paused, both paths; the summary line. }
procedure CalibrateDpk(Device: PRealtekDevice);
{ rtw89_phy_stat_thermal_update (__rtw8852bx_get_thermal into the
  average) then rtw8852b_dpk_track. }
procedure TrackDpk(Device: PRealtekDevice);

implementation

uses
  Debug.Output,
  RealtekWireless.ChannelPlan,
  RealtekWireless.Phy,
  RealtekWireless.Channel,
  RealtekWireless.CalibrationRegisters,
  RealtekWireless.CalibrationTables,
  RealtekWireless.CalibrationState;

const
  { enum rtw8852b_dpk_id. }
  DpkLoopbackRxIqk = $06;
  DpkSync = $10;
  DpkMdpkIdl = $11;
  DpkGainLoss = $13;
  DpkRxagc = $15;
  DpkKipPreset = $16;
  DpkTxagc = $19;

  { enum dpk_agc_step. }
  AgcSyncDgain = 0;
  AgcGainAdjust = 1;
  AgcGainLossIndex = 2;
  AgcGainLossAbove = 3;
  AgcGainLossBelow = 4;
  AgcSetTxGain = 5;

  DpkTxagcLower = $2E;
  DpkTxagcUpper = $3F;
  DpkTxagcInvalid = $FF;
  { DPK_SYNC_TH_DC_I, DPK_SYNC_TH_DC_Q, DPK_SYNC_TH_CORR. }
  SyncThresholdDcI = 200;
  SyncThresholdDcQ = 200;
  SyncThresholdCorrelation = 170;

  RegNctlDone = $BFF8;
  RegKipReport = $80FC;
  KipRegisterCount = 3;
  KipRegisters: array[0..KipRegisterCount - 1] of LongWord = ($813C, $8124, $8120);

  DgainBounds: array[0..14] of Word = (
    $BF1, $AA5, $97D, $875, $789, $6B7, $5FC, $556, $4C1, $43D, $3C7, $35E, $2AC, $262, $220);

type
  TKipBackup = array[0..CalibrationPathCount - 1, 0..KipRegisterCount - 1] of LongWord;

procedure InitializeDpk(Device: PRealtekDevice);
var
  State: PCalibrationState;
  OfdmBackoff, TxScale: LongWord;
  Path: Integer;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  { _set_dpd_backoff for PHY 0. }
  OfdmBackoff := BbReadMask32(Device, RegDpdBf, BitDpdBfOfdm);
  TxScale := BbReadMask32(Device, RegDpdBf, BitDpdBfSca);
  if OfdmBackoff + TxScale >= 44 then
  begin
    { The DPD backoff moved to the BB, the DPD's set to 0 dB. }
    State^.Dpk.GainScale := $7F;
    for Path := PathA to PathB do
      BbWriteMask32(Device, RegDpdCh0a + (LongWord(Path) shl 8), BitDpdCfg, $7F7F7F);
  end
  else
    State^.Dpk.GainScale := $5B;
end;

{ --- Small steps ------------------------------------------------------------- }

{ _dpk_order_convert. }
function MdpdOrder(Device: PRealtekDevice): LongWord;
begin
  Result := LongWord($3) shr BbReadMask32(Device, RegLdlNorm, BitLdlNormOp);
end;

{ _dpk_onoff. }
procedure SwitchDpk(Device: PRealtekDevice; const Dpk: TDpkInfo; Path: Integer; Off: Boolean);
var
  Index: Byte;
  Enable: LongWord;
begin
  Index := Dpk.CurrentIndex[Path];
  Enable := Ord(Dpk.Enabled and not Off and Dpk.Backup[Path, Index].PathOk);
  BbWriteMask32(Device, RegDpdCh0a + (LongWord(Path) shl 8) + (LongWord(Index) shl 2), MaskByte3,
    (MdpdOrder(Device) shl 1) or Enable);
end;

{ _dpk_one_shot. }
procedure DpkOneShot(Device: PRealtekDevice; Path: Integer; Id: Byte);
var
  Command: LongWord;
begin
  Command := (LongWord(Id) shl 8) or ($19 + (LongWord(Path) shl 4));
  BbWriteMask32(Device, RegNctlCfg, MaskDword, Command);
  { Timeouts are only logged by rtw89. }
  PollBbEqual(Device, RegNctlDone, MaskByte0, $55, 1, 20000);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegKipRpt1, MaskDword, $00030000);
  PollBbEqual(Device, RegKipReport, MaskLowWord, $8000, 1, 2000);
  BbWriteMask32(Device, RegNctlN1, MaskByte0, 0);
end;

{ _dpk_information. }
procedure TakeChannel(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer);
var
  Index: Byte;
begin
  Index := Dpk.CurrentIndex[Path];
  Dpk.Backup[Path, Index].Band := Device^.Channel.Band;
  Dpk.Backup[Path, Index].Channel := Device^.Channel.Channel;
  Dpk.Backup[Path, Index].Width := Device^.Channel.Width;
end;

{ _dpk_tssi_pause. }
procedure PauseTssi(Device: PRealtekDevice; Path: Integer; Pause: Boolean);
begin
  BbWriteMask32(Device, RegP0TssiTrk + (LongWord(Path) shl 13), BitP0TssiTrkEn, Ord(Pause));
end;

{ _dpk_kip_restore. }
procedure RestoreKip(Device: PRealtekDevice; Path: Integer);
const
  ChipCutA = 0;
begin
  RunCalibrationSteps(Device, DpkKipSteps);
  if Device^.Cv > ChipCutA then
    BbWriteMask32(Device, RegDpdCom + (LongWord(Path) shl 8), BitDpdComOf, 1);
end;

{ _dpk_lbk_rxiqk: the RX IQK through the loopback (80 MHz). }
procedure LoopbackReceiveIqk(Device: PRealtekDevice; Path: Integer);
var
  CurrentRxbb, Value: LongWord;
begin
  CurrentRxbb := RfRead(Device, Path, RfMod, RfRegisterMaskRxbb);
  BbWriteMask32(Device, RegMdpkRxDck, BitMdpkRxDckEn, 1);
  BbWriteMask32(Device, RegIqkRes + (LongWord(Path) shl 8), BitIqkResRxcfir, 0);
  Value := RfRead(Device, Path, RfCfgch, RfRegisterMask);
  RfWrite(Device, Path, RfRsv4, RfRegisterMask, Value);
  RfWrite(Device, Path, RfMod, RfRegisterMaskMode, $D);
  RfWrite(Device, Path, RfRxk, RfRxkPllen, 1);
  if CurrentRxbb >= $11 then
    RfWrite(Device, Path, RfTxiqk, RfTxiqkAtt1, $13)
  else if CurrentRxbb <= $A then
    RfWrite(Device, Path, RfTxiqk, RfTxiqkAtt1, $00)
  else
    RfWrite(Device, Path, RfTxiqk, RfTxiqkAtt1, $05);
  RfWrite(Device, Path, RfXglna2, RfXglna2Sw, 0);
  RfWrite(Device, Path, RfRxkpll, RfRxkpllPow, 0);
  RfWrite(Device, Path, RfRxkpll, RfRegisterMask, $80014);
  WaitMicroseconds(70);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
  BbWriteMask32(Device, RegIqkDif4, BitIqkDif4Rxt, $025);
  DpkOneShot(Device, Path, DpkLoopbackRxIqk);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
  RfWrite(Device, Path, RfRxk, RfRxkPllen, 0);
  BbWriteMask32(Device, RegMdpkRxDck, BitMdpkRxDckEn, 0);
  BbWriteMask32(Device, RegKpathCfg, BitKpathCfgEd, 0);
  BbWriteMask32(Device, RegLoadCoef + (LongWord(Path) shl 8), BitLoadCoefDi, 1);
  RfWrite(Device, Path, RfMod, RfRegisterMaskMode, $5);
end;

{ The RF's thermal meter triggered and read (after 200 us). }
function ReadRfThermal(Device: PRealtekDevice; Path: Integer): Byte;
begin
  RfWrite(Device, Path, RfTm, RfTmTri, 1);
  RfWrite(Device, Path, RfTm, RfTmTri, 0);
  RfWrite(Device, Path, RfTm, RfTmTri, 1);
  WaitMicroseconds(200);
  Result := RfRead(Device, Path, RfTm, RfTmVal);
end;

{ _dpk_rf_setting. }
procedure SetDpkRf(Device: PRealtekDevice; const Dpk: TDpkInfo; Path: Integer; Index: Byte);
begin
  if Dpk.Backup[Path, Index].Band = RealtekBand2Ghz then
  begin
    RfWrite(Device, Path, RfMod, RfRegisterMask, $50220);
    RfWrite(Device, Path, RfRxbb, RfRxbbFatt, $F2);
    RfWrite(Device, Path, RfLutdbg, RfLutdbgTia, 1);
    RfWrite(Device, Path, RfTia, RfTiaN6, 1);
  end
  else
  begin
    RfWrite(Device, Path, RfMod, RfRegisterMask, $50220);
    RfWrite(Device, Path, RfRxa2, RfRaa2Swatt, $5);
    RfWrite(Device, Path, RfLutdbg, RfLutdbgTia, 1);
    RfWrite(Device, Path, RfTia, RfTiaN6, 1);
    RfWrite(Device, Path, RfRxaLna, RfRegisterMask, $920FC);
    RfWrite(Device, Path, RfXalna2, RfRegisterMask, $002C0);
    RfWrite(Device, Path, RfIqgen, RfRegisterMask, $38800);
  end;
  RfWrite(Device, Path, RfRckd, RfRckdBw, 1);
  RfWrite(Device, Path, RfBtc, RfBtcTxbb, LongWord(Dpk.Backup[Path, Index].Width) + 1);
  RfWrite(Device, Path, RfBtc, RfBtcRxbb, 0);
end;

{ _dpk_bypass_rxcfir. }
procedure BypassReceiveCfir(Device: PRealtekDevice; Path: Integer; Bypass: Boolean);
var
  Address: LongWord;
begin
  Address := RegRxiqc + (LongWord(Path) shl 8);
  if Bypass then
  begin
    BbWriteMask32(Device, Address, BitRxiqcBypass2, 1);
    BbWriteMask32(Device, Address, BitRxiqcBypass, 1);
  end
  else
  begin
    BbClear32(Device, Address, BitRxiqcBypass2);
    BbClear32(Device, Address, BitRxiqcBypass);
  end;
end;

{ _dpk_tpg_sel. }
procedure SelectTestPattern(Device: PRealtekDevice; const Dpk: TDpkInfo; Path: Integer; Index: Byte);
begin
  if Dpk.Backup[Path, Index].Width = RealtekWidth80 then
    BbClear32(Device, RegTpgMod, BitTpgModF)
  else if Dpk.Backup[Path, Index].Width = RealtekWidth40 then
    BbWriteMask32(Device, RegTpgMod, BitTpgModF, 2)
  else
    BbWriteMask32(Device, RegTpgMod, BitTpgModF, 1);
end;

{ _dpk_table_select. }
procedure SelectTable(Device: PRealtekDevice; Path: Integer; Index, Gain: Byte);
begin
  BbWriteMask32(Device, RegDpdCh0 + (LongWord(Path) shl 8), MaskByte3,
    $80 + LongWord(Index) * $20 + LongWord(Gain) * $10);
end;

{ _dpk_sync_check: True when the DC or correlation is out of bounds. }
function SyncFailed(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer; Index: Byte): Boolean;
var
  DcI, DcQ: Word;
  CorrelationValue, CorrelationIndex: Byte;
begin
  BbClear32(Device, RegKipRpt1, BitKipRpt1Sel);
  CorrelationIndex := BbReadMask32(Device, RegRptCom, BitPrtComCori);
  CorrelationValue := BbReadMask32(Device, RegRptCom, BitPrtComCorv);
  Dpk.CorrelationIndex[Path, Index] := CorrelationIndex;
  Dpk.CorrelationValue[Path, Index] := CorrelationValue;
  BbWriteMask32(Device, RegKipRpt1, BitKipRpt1Sel, $9);
  DcI := BbReadMask32(Device, RegRptCom, BitPrtComDci);
  DcQ := BbReadMask32(Device, RegRptCom, BitPrtComDcq);
  DcI := AbsoluteValue(SignExtend32(DcI, 11));
  DcQ := AbsoluteValue(SignExtend32(DcQ, 11));
  Dpk.DcI[Path, Index] := DcI;
  Dpk.DcQ[Path, Index] := DcQ;
  Result := (DcI > SyncThresholdDcI) or (DcQ > SyncThresholdDcQ) or (CorrelationValue < SyncThresholdCorrelation);
end;

{ _dpk_dgain_read. }
function ReadDigitalGain(Device: PRealtekDevice): Word;
begin
  BbWriteMask32(Device, RegKipRpt1, BitKipRpt1Sel, 0);
  Result := BbReadMask32(Device, RegRptCom, BitPrtComDci);
end;

{ _dpk_dgain_mapping: the RX gain step for a digital gain (the bounds
  fall by about 1 dB each). }
function DigitalGainOffset(Gain: Word): ShortInt;
var
  Index: Integer;
begin
  if Gain >= DgainBounds[0] then
    Exit(6);
  for Index := 1 to High(DgainBounds) do
    if Gain >= DgainBounds[Index] then
      Exit(ShortInt(7 - Index));
  Result := -8;
end;

{ _dpk_gainloss_read. }
function ReadGainLoss(Device: PRealtekDevice): Byte;
begin
  BbWriteMask32(Device, RegKipRpt1, BitKipRpt1Sel, $6);
  BbWriteMask32(Device, RegDpkCfg2, BitDpkCfg2St, 1);
  Result := BbReadMask32(Device, RegRptCom, BitPrtComGl);
end;

{ _dpk_kip_set_txagc. }
procedure SetKipTxagc(Device: PRealtekDevice; Path: Integer; Txagc: Byte);
begin
  RfWrite(Device, Path, RfTxagc, RfRegisterMask, Txagc);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
  DpkOneShot(Device, Path, DpkTxagc);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
end;

{ _dpk_kip_set_rxagc. }
procedure SetKipRxagc(Device: PRealtekDevice; Path: Integer);
begin
  BbWriteMask32(Device, RegKipMod, BitKipMod, RfRead(Device, Path, RfMod, RfRegisterMask));
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
  DpkOneShot(Device, Path, DpkRxagc);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
  BbWriteMask32(Device, RegKipRpt1, BitKipRpt1SelV1, $8);
end;

{ _dpk_set_offset: the TX AGC lowered by GainOffset within the bounds. }
function ApplyTxagcOffset(Device: PRealtekDevice; Path: Integer; GainOffset: ShortInt): Byte;
var
  Txagc: LongInt;
begin
  Txagc := Byte(RfRead(Device, Path, RfTxagc, RfRegisterMask));
  if Txagc - GainOffset < DpkTxagcLower then
    Result := DpkTxagcLower
  else if Txagc - GainOffset > DpkTxagcUpper then
    Result := DpkTxagcUpper
  else
    Result := Byte(Txagc - GainOffset);
  SetKipTxagc(Device, Path, Result);
end;

{ _dpk_pas_read (is_check): True when the PA's output compresses by
  more than the criterion. }
function PaCompressed(Device: PRealtekDevice): Boolean;
var
  FirstI, FirstQ, SecondI, SecondQ: LongWord;
begin
  BbWriteMask32(Device, RegKipRpt1, MaskByte2, $06);
  BbWriteMask32(Device, RegDpkCfg2, BitDpkCfg2St, 0);
  BbWriteMask32(Device, RegDpkCfg3, MaskByte2, $08);
  BbWriteMask32(Device, RegDpkCfg3, MaskByte3, $00);
  FirstI := AbsoluteValue(SignExtend32(BbReadMask32(Device, RegRptCom, MaskHighWord), 11));
  FirstQ := AbsoluteValue(SignExtend32(BbReadMask32(Device, RegRptCom, MaskLowWord), 11));
  BbWriteMask32(Device, RegDpkCfg3, MaskByte3, $1F);
  SecondI := AbsoluteValue(SignExtend32(BbReadMask32(Device, RegRptCom, MaskHighWord), 11));
  SecondQ := AbsoluteValue(SignExtend32(BbReadMask32(Device, RegRptCom, MaskLowWord), 11));
  Result := FirstI * FirstI + FirstQ * FirstQ >= (SecondI * SecondI + SecondQ * SecondQ) * 8 div 5;
end;

{ --- The AGC loop -------------------------------------------------------------- }

{ _dpk_agc: the TX AGC to calibrate at, DpkTxagcInvalid when the sync
  check failed. }
function RunDpkAgc(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer; Index, InitialTxagc: Byte;
  LossOnly: Boolean): Byte;
var
  Step, GainLossIndex, AgcCount: Byte;
  Rxbb: LongInt;
  GoOut, LimitedRxbb: Boolean;
  Dgain: Word;
  Offset: ShortInt;
  Limit: Integer;
begin
  Step := AgcSyncDgain;
  Result := InitialTxagc;
  GainLossIndex := 0;
  AgcCount := 0;
  GoOut := False;
  LimitedRxbb := False;
  Dgain := 0;
  Limit := 200;
  repeat
    case Step of
      AgcSyncDgain:
        begin
          DpkOneShot(Device, Path, DpkSync);
          if SyncFailed(Device, Dpk, Path, Index) then
          begin
            Result := DpkTxagcInvalid;
            GoOut := True;
          end
          else
          begin
            Dgain := ReadDigitalGain(Device);
            if LossOnly or LimitedRxbb then
              Step := AgcGainLossIndex
            else
              Step := AgcGainAdjust;
          end;
        end;
      AgcGainAdjust:
        begin
          Rxbb := RfRead(Device, Path, RfMod, RfRegisterMaskRxbb);
          Offset := DigitalGainOffset(Dgain);
          if Rxbb + Offset > $1F then
          begin
            Rxbb := $1F;
            LimitedRxbb := True;
          end
          else if Rxbb + Offset < 0 then
          begin
            Rxbb := 0;
            LimitedRxbb := True;
          end
          else
            Rxbb := Rxbb + Offset;
          RfWrite(Device, Path, RfMod, RfRegisterMaskRxbb, LongWord(Rxbb));
          if (Offset <> 0) or (AgcCount = 0) then
          begin
            if Device^.Channel.Width < RealtekWidth80 then
              BypassReceiveCfir(Device, Path, True)
            else
              LoopbackReceiveIqk(Device, Path);
          end;
          if (Dgain > 1922) or (Dgain < 342) then
            Step := AgcSyncDgain
          else
            Step := AgcGainLossIndex;
          Inc(AgcCount);
        end;
      AgcGainLossIndex:
        begin
          { _dpk_gainloss. }
          SelectTable(Device, Path, Index, 1);
          DpkOneShot(Device, Path, DpkGainLoss);
          GainLossIndex := ReadGainLoss(Device);
          if ((GainLossIndex = 0) and PaCompressed(Device)) or (GainLossIndex >= 7) then
            Step := AgcGainLossAbove
          else if GainLossIndex = 0 then
            Step := AgcGainLossBelow
          else
            Step := AgcSetTxGain;
        end;
      AgcGainLossAbove:
        begin
          if Result = DpkTxagcLower then
            GoOut := True
          else
            Result := ApplyTxagcOffset(Device, Path, 3);
          Step := AgcGainLossIndex;
          Inc(AgcCount);
        end;
      AgcGainLossBelow:
        begin
          if Result = DpkTxagcUpper then
            GoOut := True
          else
            Result := ApplyTxagcOffset(Device, Path, -2);
          Step := AgcGainLossIndex;
          Inc(AgcCount);
        end;
      AgcSetTxGain:
        begin
          Result := ApplyTxagcOffset(Device, Path, ShortInt(GainLossIndex));
          GoOut := True;
          Inc(AgcCount);
        end;
    else
      GoOut := True;
    end;
    Dec(Limit);
  until GoOut or (AgcCount >= 6) or (Limit < 0);
end;

{ _dpk_set_mdpd_para. }
procedure SetMdpdOrder(Device: PRealtekDevice; Order: Byte);
begin
  case Order of
    0:
      begin
        BbWriteMask32(Device, RegLdlNorm, BitLdlNormOp, Order);
        BbWriteMask32(Device, RegLdlNorm, BitLdlNormPn, $3);
        BbWriteMask32(Device, RegMdpkSync, BitMdpkSyncMan, 1);
      end;
    1, 2:
      begin
        BbWriteMask32(Device, RegLdlNorm, BitLdlNormOp, Order);
        BbClear32(Device, RegLdlNorm, BitLdlNormPn);
        BbClear32(Device, RegMdpkSync, BitMdpkSyncMan);
      end;
  end;
end;

{ _dpk_idl_mpa. }
procedure LearnCoefficients(Device: PRealtekDevice; const Dpk: TDpkInfo; Path: Integer; Index: Byte);
begin
  if (Dpk.Backup[Path, Index].Width < RealtekWidth80) and (Dpk.Backup[Path, Index].Band = RealtekBand5Ghz) then
    SetMdpdOrder(Device, 2)
  else
    SetMdpdOrder(Device, 0);
  DpkOneShot(Device, Path, DpkMdpkIdl);
end;

{ _dpk_fill_result. }
procedure FillResult(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer; Index, Gain, Txagc: Byte);
const
  PowerScale = $78;
var
  Offset, Channel: LongWord;
begin
  Offset := LongWord(Path) shl 8;
  Channel := RegDpdCh0a + Offset + (LongWord(Index) shl 2);
  BbWriteMask32(Device, RegCoefSel + Offset, BitCoefSelMdpd, Index);
  Dpk.Backup[Path, Index].TxagcDpk := Txagc;
  BbWriteMask32(Device, RegTxagcRfk + Offset, LongWord($3F) shl ((Gain shl 3) + (Index shl 4)), Txagc);
  Dpk.Backup[Path, Index].Pwsf := PowerScale;
  BbWriteMask32(Device, RegDpdBnd + Offset + (LongWord(Index) shl 2), LongWord($1FF) shl (Gain shl 4), PowerScale);
  BbWriteMask32(Device, RegLoadCoef + Offset, BitLoadCoefMdpd, 1);
  BbWriteMask32(Device, RegLoadCoef + Offset, BitLoadCoefMdpd, 0);
  Dpk.Backup[Path, Index].GainScale := Dpk.GainScale;
  if Dpk.GainScale = $7F then
    BbWriteMask32(Device, Channel, MaskDword, $007F7F7F)
  else
    BbWriteMask32(Device, Channel, MaskDword, $005B5B5B);
  BbWriteMask32(Device, Channel, BitDpdOrderV1, MdpdOrder(Device));
  BbWriteMask32(Device, RegDpdV1 + Offset, MaskDword, 0);
  BbWriteMask32(Device, RegMdpkSync, BitMdpkSyncSel, 0);
end;

{ _dpk_reload_check: the backup of the channel selected, if any. }
function ReloadBackup(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to DpkBackupCount - 1 do
  begin
    if (Device^.Channel.Band <> Dpk.Backup[Path, Index].Band) or
      (Device^.Channel.Channel <> Dpk.Backup[Path, Index].Channel) then
      Continue;
    BbWriteMask32(Device, RegCoefSel + (LongWord(Path) shl 8), BitCoefSelMdpd, Index);
    Dpk.CurrentIndex[Path] := Index;
    Result := True;
  end;
end;

{ _dpk_main: True when the path failed. }
function CalibratePath(Device: PRealtekDevice; var Dpk: TDpkInfo; Path: Integer; Gain: Byte): Boolean;
var
  Txagc, Index: Byte;
begin
  Txagc := $38;
  Index := Dpk.CurrentIndex[Path];
  SetRfDirectControl(Device, Path, False);
  SetDrfDirectControl(Device, Path, False);
  { _dpk_kip_pwr_clk_on. }
  BbWriteMask32(Device, RegNctlRpt, MaskDword, $00000080);
  BbWriteMask32(Device, RegKipSyscfg, MaskDword, $807F030A);
  BbWriteMask32(Device, RegCfirSys + (LongWord(Path) shl 8), MaskDword, $CE000A08);
  SetKipTxagc(Device, Path, Txagc);
  SetDpkRf(Device, Dpk, Path, Index);
  { _dpk_rx_dck. }
  RfWrite(Device, Path, RfRxbb2, RfEnTiaIda, $3);
  RunReceiveDcCalibration(Device, Path);
  { _dpk_kip_preset. }
  SelectTestPattern(Device, Dpk, Path, Index);
  DpkOneShot(Device, Path, DpkKipPreset);
  SetKipRxagc(Device, Path);
  SelectTable(Device, Path, Index, Gain);

  Txagc := RunDpkAgc(Device, Dpk, Path, Index, Txagc, False);
  Result := Txagc = DpkTxagcInvalid;
  if not Result then
  begin
    { _dpk_get_thermal. }
    Dpk.Backup[Path, Index].ThermalDpk := ReadRfThermal(Device, Path);
    LearnCoefficients(Device, Dpk, Path, Index);
    RfWrite(Device, Path, RfMod, RfModMask, RfModVRx);
    FillResult(Device, Dpk, Path, Index, Gain, Txagc);
  end;
  Dpk.Backup[Path, Index].PathOk := not Result;
end;

{ _dpk_cal_select. }
procedure SelectAndCalibrate(Device: PRealtekDevice; State: PCalibrationState; out Failed: array of Boolean);
var
  Dpk: ^TDpkInfo;
  Kip: TKipBackup;
  RfBackup: array[0..CalibrationPathCount - 1] of TRfBackup;
  BbBackup: TBbBackup;
  Path, Index: Integer;
  Reloaded: Boolean;
begin
  Dpk := @State^.Dpk;
  if Dpk^.ReloadEnabled then
  begin
    for Path := PathA to PathB do
    begin
      Reloaded := ReloadBackup(Device, Dpk^, Path);
      if not Reloaded and (Dpk^.Backup[Path, 0].Channel <> 0) then
        Dpk^.CurrentIndex[Path] := Ord(Dpk^.CurrentIndex[Path] = 0)
      else
        SwitchDpk(Device, Dpk^, Path, False);
    end;
  end
  else
    for Path := PathA to PathB do
      Dpk^.CurrentIndex[Path] := 0;

  BackupBbRegisters(Device, BbBackup);
  for Path := PathA to PathB do
  begin
    { _dpk_bkup_kip. }
    for Index := 0 to KipRegisterCount - 1 do
      Kip[Path, Index] := BbReadMask32(Device, KipRegisters[Index] + (LongWord(Path) shl 8), MaskDword);
    BackupRfRegisters(Device, Path, RfBackup[Path]);
    TakeChannel(Device, Dpk^, Path);
    if State^.TssiMode[Path] then
      PauseTssi(Device, Path, True);
  end;

  { _dpk_bb_afe_setting. }
  RunCalibrationSteps(Device, DpkAfeSteps);
  if Device^.Channel.Width = RealtekWidth80 then
  begin
    BbWriteMask32(Device, RegP0CfchBw1, BitP0CfchEx, 1);
    BbWriteMask32(Device, RegPath1BwSelV1, BitPath1BwSelEx, 1);
  end;

  for Path := PathA to PathB do
  begin
    Failed[Path] := CalibratePath(Device, Dpk^, Path, 1);
    SwitchDpk(Device, Dpk^, Path, Failed[Path]);
  end;

  { _dpk_bb_afe_restore. }
  RunCalibrationSteps(Device, DpkAfeRestoreSteps);
  if Device^.Channel.Width = RealtekWidth80 then
  begin
    BbWriteMask32(Device, RegP0CfchBw1, BitP0CfchEx, 0);
    BbWriteMask32(Device, RegPath1BwSelV1, BitPath1BwSelEx, 0);
  end;
  RestoreBbRegisters(Device, BbBackup);

  for Path := PathA to PathB do
  begin
    RestoreKip(Device, Path);
    { _dpk_reload_kip. }
    for Index := 0 to KipRegisterCount - 1 do
      BbWriteMask32(Device, KipRegisters[Index] + (LongWord(Path) shl 8), MaskDword, Kip[Path, Index]);
    RestoreRfRegisters(Device, Path, RfBackup[Path]);
    if State^.TssiMode[Path] then
      PauseTssi(Device, Path, False);
  end;
end;

procedure CalibrateDpk(Device: PRealtekDevice);
var
  State: PCalibrationState;
  Enables: Word;
  Failed: array[0..CalibrationPathCount - 1] of Boolean;
  Path: Integer;
  Index: Byte;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  Enables := StopScheduledTransmit(Device);
  WaitReceiveMode(Device);
  State^.Dpk.Enabled := True;
  State^.Dpk.ReloadEnabled := False;
  { _dpk: no external PA on the RTL8852B (fem_setup is NULL), so never
    _dpk_force_bypass. }
  SelectAndCalibrate(Device, State, Failed);
  ResumeScheduledTransmit(Device, Enables);

  Say(Device, 'calibration: DPK');
  for Path := PathA to PathB do
  begin
    Index := State^.Dpk.CurrentIndex[Path];
    DebugWrite(' path ');
    DebugWrite(PathLetter(Path));
    if Failed[Path] then
      DebugWrite(' fail (sync)')
    else
    begin
      DebugWrite(' ok (TXAGC 0x');
      DebugWriteHex(State^.Dpk.Backup[Path, Index].TxagcDpk, 2);
      DebugWrite(', thermal ');
      DebugWriteDecimal(State^.Dpk.Backup[Path, Index].ThermalDpk);
      DebugWrite(')');
    end;
    if Path = PathA then
      DebugWrite(',');
  end;
  SayEnd;
end;

{ --- Tracking ------------------------------------------------------------------ }

{ __rtw8852bx_get_thermal: from the TSSI's report in TSSI mode, else the
  RF's thermal meter (fsleep(200)). }
function ReadThermal(Device: PRealtekDevice; State: PCalibrationState; Path: Integer): Byte;
begin
  if State^.TssiMode[Path] then
    Exit(BbReadMask32(Device, $1C10 + (LongWord(Path) shl 13), $3F000000));
  RfWrite(Device, Path, RfTm, RfTmTri, 1);
  RfWrite(Device, Path, RfTm, RfTmTri, 0);
  RfWrite(Device, Path, RfTm, RfTmTri, 1);
  WaitMicroseconds(200);
  Result := RfRead(Device, Path, RfTm, RfTmVal);
end;

{ rtw89_phy_stat_thermal_update: ewma_thermal_add (precision 4, weight
  1/4) of each non-zero reading. }
procedure UpdateAverageThermal(Device: PRealtekDevice; State: PCalibrationState);
var
  Path: Integer;
  Thermal: Byte;
  Average: LongWord;
begin
  for Path := PathA to PathB do
  begin
    Thermal := ReadThermal(Device, State, Path);
    if Thermal = 0 then
      Continue;
    Average := State^.AverageThermal[Path];
    if Average <> 0 then
      State^.AverageThermal[Path] := (((Average shl 2) - Average) + (LongWord(Thermal) shl 4)) shr 2
    else
      State^.AverageThermal[Path] := LongWord(Thermal) shl 4;
  end;
end;

procedure TrackDpk(Device: PRealtekDevice);
var
  State: PCalibrationState;
  Dpk: ^TDpkInfo;
  Path: Integer;
  Index, CurrentThermal, TxagcRf: Byte;
  DeltaThermal, TxagcBb, TxagcBbTp, TxagcOffset, InitialDifference: ShortInt;
  Pwsf0, Pwsf1: Word;
  PathOffset: LongWord;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  UpdateAverageThermal(Device, State);
  Dpk := @State^.Dpk;
  InitialDifference := 0;
  for Path := PathA to PathB do
  begin
    PathOffset := LongWord(Path) shl 13;
    Index := Dpk^.CurrentIndex[Path];
    CurrentThermal := Byte(State^.AverageThermal[Path] shr 4);
    DeltaThermal := 0;
    if (Dpk^.Backup[Path, Index].Channel <> 0) and (CurrentThermal <> 0) then
      DeltaThermal := ShortInt(LongInt(Dpk^.Backup[Path, Index].ThermalDpk) - CurrentThermal);
    if Dpk^.Backup[Path, Index].Band = RealtekBand2Ghz then
      DeltaThermal := ShortInt(LongInt(DeltaThermal) * 3 div 2)
    else
      DeltaThermal := ShortInt(LongInt(DeltaThermal) * 5 div 2);

    TxagcRf := BbReadMask32(Device, RegTxagcBb + PathOffset, $0000003F);
    if State^.TssiMode[Path] then
    begin
      TxagcBb := ShortInt(Byte(BbReadMask32(Device, RegTxagcBb + PathOffset, MaskByte2)));
      TxagcBbTp := ShortInt(Byte(BbReadMask32(Device, RegTxagcTp + PathOffset, BitTxagcTp)));
      TxagcOffset := ShortInt(Byte(BbReadMask32(Device, RegTxagcBb + PathOffset, MaskByte3)));
      if BbReadMask32(Device, RegDpdCom + (LongWord(Path) shl 8), BitDpdComOf) = 1 then
        { The hardware's TX AGC offset mode. }
        TxagcOffset := 0;
      if (TxagcRf <> 0) and (CurrentThermal <> 0) then
        InitialDifference := ShortInt(LongInt(TxagcOffset) + DeltaThermal);
      if BbReadMask32(Device, RegP0Txdpd + PathOffset, BitP0Txdpd) = 0 then
      begin
        Pwsf0 := Word(LongInt(Dpk^.Backup[Path, Index].Pwsf) + TxagcBbTp - TxagcBb + InitialDifference);
        Pwsf1 := Pwsf0;
      end
      else
      begin
        Pwsf0 := Word(LongInt(Dpk^.Backup[Path, Index].Pwsf) + InitialDifference);
        Pwsf1 := Pwsf0;
      end;
    end
    else
    begin
      Pwsf0 := Word(LongInt(Dpk^.Backup[Path, Index].Pwsf) + DeltaThermal) and $1FF;
      Pwsf1 := Pwsf0;
    end;

    if (BbReadMask32(Device, RegDpkTrk, BitDpkTrkDis) = 0) and (TxagcRf <> 0) then
    begin
      BbWriteMask32(Device, RegDpdBnd + (LongWord(Path) shl 8) + (LongWord(Index) shl 2), BitDpdBnd0, Pwsf0);
      BbWriteMask32(Device, RegDpdBnd + (LongWord(Path) shl 8) + (LongWord(Index) shl 2), BitDpdBnd1, Pwsf1);
      if Pwsf0 <> State^.TrackedPwsf[Path] then
      begin
        State^.TrackedPwsf[Path] := Pwsf0;
        Say(Device, 'calibration: DPK tracking path ');
        DebugWrite(PathLetter(Path));
        DebugWrite(': thermal ');
        DebugWriteDecimal(CurrentThermal);
        DebugWrite(', power scale 0x');
        DebugWriteHex(Pwsf0, 3);
        SayEnd;
      end;
    end;
  end;
end;

end.
