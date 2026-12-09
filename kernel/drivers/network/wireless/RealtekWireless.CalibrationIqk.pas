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
  The RTL8852B's IQ imbalance calibration (IQK of rtw8852b_rfk.c): per
  path, the LO leakage calibration (LOK, up to three tries with a
  higher bias), the TX IQK over four gain groups (or the narrow-band
  one), the RX IQK over four gain groups (or narrow-band), with the
  BB/AFE set up around it (_iqk_macbb_setting, _iqk_preset) and
  restored after (_iqk_restore, _iqk_afebb_restore), and the results
  the firmware's debug registers keep (_iqk_info_iqk).
}
unit RealtekWireless.CalibrationIqk;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw8852b_iqk: the scheduler paused, both paths; a line per path. }
procedure CalibrateIq(Device: PRealtekDevice);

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
  { RTW8852B_IQK_VER, RTW8852B_RXK_GROUP_NR. }
  IqkVersion = $2A;
  GroupCount = 4;

  { enum rtw8852b_iqk_type. }
  IqkFlokCoarse = $1;
  IqkFlokFine = $2;
  IqkTxk = $3;
  IqkRxagc = $4;
  IqkRxk = $5;
  IqkNarrowTxk = $6;
  IqkNarrowRxk = $7;
  IqkFlokVbuffer = $8;

  { The NCTL's one-shot report register and its "done" value. }
  RegNctlDone = $BFF8;
  NctlDoneValue = $55;

  FivePowerRange: array[0..GroupCount - 1] of LongWord = ($0, $0, $0, $0);
  FiveTrackRange: array[0..GroupCount - 1] of LongWord = ($3, $3, $6, $6);
  FiveGainBb: array[0..GroupCount - 1] of LongWord = ($08, $0E, $06, $0E);
  FiveItqt: array[0..GroupCount - 1] of LongWord = ($12, $12, $12, $1B);
  TwoPowerRange: array[0..GroupCount - 1] of LongWord = ($0, $0, $0, $0);
  TwoTrackRange: array[0..GroupCount - 1] of LongWord = ($4, $4, $6, $6);
  TwoGainBb: array[0..GroupCount - 1] of LongWord = ($08, $0E, $06, $0E);
  TwoItqt: array[0..GroupCount - 1] of LongWord = ($09, $12, $1B, $24);
  FiveRxGain: array[0..GroupCount - 1] of LongWord = ($190, $198, $350, $352);
  FiveAttenuation2: array[0..GroupCount - 1] of LongWord = ($0F, $0F, $3F, $7F);
  FiveAttenuation1: array[0..GroupCount - 1] of LongWord = ($3, $1, $0, $0);
  TwoRxGain: array[0..GroupCount - 1] of LongWord = ($212, $21C, $350, $360);
  TwoAttenuation2: array[0..GroupCount - 1] of LongWord = ($00, $00, $28, $5F);
  TwoAttenuation1: array[0..GroupCount - 1] of LongWord = ($3, $3, $2, $1);

{ _iqk_check_cal: True when the calibration failed (or timed out). }
function IqkFailed(Device: PRealtekDevice): Boolean;
var
  Done: Boolean;
begin
  Result := True;
  Done := PollBbEqual(Device, RegNctlDone, MaskByte0, NctlDoneValue, 1, 8200);
  WaitMicroseconds(200);
  if Done then
    Result := BbReadMask32(Device, RegNctlRpt, BitNctlRptFlg) <> 0;
  BbWriteMask32(Device, RegNctlN1, MaskByte0, 0);
end;

{ _iqk_one_shot. }
function IqkOneShot(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer; Kind: Byte): Boolean;
var
  Command: LongWord;
begin
  case Kind of
    IqkFlokCoarse:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
        Command := $108 or (LongWord(1) shl (4 + Path));
      end;
    IqkFlokFine:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
        Command := $208 or (LongWord(1) shl (4 + Path));
      end;
    IqkFlokVbuffer:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
        Command := $308 or (LongWord(1) shl (4 + Path));
      end;
    IqkTxk:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
        Command := $008 or (LongWord(1) shl (Path + 4)) or ((($8 + LongWord(Iqk.Width[Path])) and $F) shl 8);
      end;
    IqkRxagc:
      Command := $508 or (LongWord(1) shl (4 + Path)) or (LongWord(Path) shl 1);
    IqkRxk:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
        Command := $008 or (LongWord(1) shl (Path + 4)) or ((($B + LongWord(Iqk.Width[Path])) and $F) shl 8);
      end;
    IqkNarrowTxk:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
        BbWriteMask32(Device, RegIqkDif4, BitIqkDif4Txt, $011);
        Command := $408 or (LongWord(1) shl (4 + Path));
      end;
    IqkNarrowRxk:
      begin
        BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 1);
        BbWriteMask32(Device, RegIqkDif4, BitIqkDif4Rxt, $011);
        Command := $608 or (LongWord(1) shl (4 + Path));
      end;
  else
    Exit(False);
  end;
  BbWriteMask32(Device, RegNctlCfg, MaskDword, Command + 1);
  WaitMicroseconds(1);
  Result := IqkFailed(Device);
  BbWriteMask32(Device, RegP0Rfctm, BitP0RfctmEn, 0);
end;

{ The RX gain and attenuation of group Group for the path's band. }
procedure SetReceiveGroupGain(Device: PRealtekDevice; const Iqk: TIqkInfo; Path, Group: Integer);
begin
  case Iqk.Band[Path] of
    RealtekBand2Ghz:
      begin
        RfWrite(Device, Path, RfMod, RfModRgm, TwoRxGain[Group]);
        RfWrite(Device, Path, RfRxbb, RfRxbbC2g, TwoAttenuation2[Group]);
        RfWrite(Device, Path, RfRxbb, RfRxbbC1g, TwoAttenuation1[Group]);
      end;
    RealtekBand5Ghz:
      begin
        RfWrite(Device, Path, RfMod, RfModRgm, FiveRxGain[Group]);
        RfWrite(Device, Path, RfRxa2, RfRxa2Hatt, FiveAttenuation2[Group]);
        RfWrite(Device, Path, RfRxa2, RfRxa2Cc2, FiveAttenuation1[Group]);
      end;
  end;
end;

{ The TX gain of group Group for the path's band. }
procedure SetTransmitGroupGain(Device: PRealtekDevice; const Iqk: TIqkInfo; Path, Group: Integer);
begin
  case Iqk.Band[Path] of
    RealtekBand2Ghz:
      begin
        RfWrite(Device, Path, RfTxig, RfTxigGr0, TwoPowerRange[Group]);
        RfWrite(Device, Path, RfTxig, RfTxigGr1, TwoTrackRange[Group]);
        RfWrite(Device, Path, RfTxig, RfTxigTg, TwoGainBb[Group]);
        BbWriteMask32(Device, RegKipIqp + (LongWord(Path) shl 8), MaskDword, TwoItqt[Group]);
      end;
    RealtekBand5Ghz:
      begin
        RfWrite(Device, Path, RfTxig, RfTxigGr0, FivePowerRange[Group]);
        RfWrite(Device, Path, RfTxig, RfTxigGr1, FiveTrackRange[Group]);
        RfWrite(Device, Path, RfTxig, RfTxigTg, FiveGainBb[Group]);
        BbWriteMask32(Device, RegKipIqp + (LongWord(Path) shl 8), MaskDword, FiveItqt[Group]);
      end;
  end;
end;

{ _iqk_rxk_setting. }
procedure SetReceiveCalibration(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer);
var
  Value: LongWord;
begin
  case Iqk.Band[Path] of
    RealtekBand2Ghz:
      begin
        RfWrite(Device, Path, RfMod, RfModMask, $C);
        RfWrite(Device, Path, RfRxk, RfRxkSel2g, 1);
        Value := RfRead(Device, Path, RfCfgch, RfRegisterMask);
        RfWrite(Device, Path, RfRsv4, RfRegisterMask, Value);
      end;
    RealtekBand5Ghz:
      begin
        RfWrite(Device, Path, RfMod, RfModMask, $C);
        RfWrite(Device, Path, RfRxk, RfRxkSel5g, 1);
        Value := RfRead(Device, Path, RfCfgch, RfRegisterMask);
        RfWrite(Device, Path, RfRsv4, RfRegisterMask, Value);
      end;
  end;
end;

{ _rxk_group_sel: the wide-band RX IQK; True when a group failed. }
function CalibrateReceiveGroups(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
var
  Group: Integer;
  Failed: Boolean;
  Lut: LongWord;
begin
  Result := False;
  Lut := RegCfirLut + (LongWord(Path) shl 8);
  for Group := 0 to GroupCount - 1 do
  begin
    SetReceiveGroupGain(Device, Iqk, Path, Group);
    BbWriteMask32(Device, Lut, BitCfirLutSel, 1);
    BbWriteMask32(Device, Lut, BitCfirLutSet, 0);
    BbWriteMask32(Device, Lut, BitCfirLutGpV1, Group);
    Failed := IqkOneShot(Device, Iqk, Path, IqkRxk);
    BbWriteMask32(Device, RegIqkinf, LongWord(1) shl (16 + Group + Path * 4), Ord(Failed));
    Result := Result or Failed;
  end;
  RfWrite(Device, Path, RfRxk, RfRxkSel5g, 0);
  if Result then
  begin
    Iqk.NarrowRxCfir[Path] := $40000002;
    BbWriteMask32(Device, RegIqkRes + (LongWord(Path) shl 8), BitIqkResRxcfir, 0);
    Iqk.WidebandRx[Path] := False;
  end
  else
  begin
    Iqk.NarrowRxCfir[Path] := $40000000;
    BbWriteMask32(Device, RegIqkRes + (LongWord(Path) shl 8), BitIqkResRxcfir, 5);
    Iqk.WidebandRx[Path] := True;
  end;
end;

{ _iqk_nbrxk: the narrow-band RX IQK (group 3). }
function CalibrateNarrowReceive(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
const
  Group = 3;
var
  Lut: LongWord;
begin
  SetReceiveGroupGain(Device, Iqk, Path, Group);
  Lut := RegCfirLut + (LongWord(Path) shl 8);
  BbWriteMask32(Device, Lut, BitCfirLutSel, 1);
  BbWriteMask32(Device, Lut, BitCfirLutSet, 0);
  BbWriteMask32(Device, Lut, BitCfirLutGpV1, Group);
  RfWrite(Device, Path, RfRxkpll, RfRegisterMask, $80013);
  WaitMicroseconds(1);
  Result := IqkOneShot(Device, Iqk, Path, IqkNarrowRxk);
  BbWriteMask32(Device, RegIqkinf, LongWord(1) shl (16 + Group + Path * 4), Ord(Result));
  RfWrite(Device, Path, RfRxk, RfRxkSel5g, 0);
  if not Result then
    Iqk.NarrowRxCfir[Path] := BbReadMask32(Device, RegRxiqc + (LongWord(Path) shl 8), MaskDword) or $2
  else
    Iqk.NarrowRxCfir[Path] := $40000002;
end;

{ _iqk_rxclk_setting. }
procedure SetReceiveClock(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer);
var
  Clock: LongWord;
begin
  if Iqk.Width[Path] = RealtekWidth80 then
    Clock := 2
  else
    Clock := 1;
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 1);
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 1);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15, $0F);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15, $03);
  BbWriteMask32(Device, RegAnapar, BitAnapar15, $A001);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnapar, BitAnapar15, $A041);
  BbWriteMask32(Device, RegP0Rxck, BitP0RxckVal, Clock);
  BbWriteMask32(Device, RegP0Rxck, BitP0RxckOn, 1);
  BbWriteMask32(Device, RegP1Rxck, BitP1RxckVal, Clock);
  BbWriteMask32(Device, RegP1Rxck, BitP1RxckOn, 1);
  BbWriteMask32(Device, RegUpdClkAdc, BitUpdClkAdcOn, 1);
  BbWriteMask32(Device, RegUpdClkAdc, BitUpdClkAdcVal, Ord(Iqk.Width[Path] = RealtekWidth80));
end;

{ _txk_group_sel: the wide-band TX IQK; True when a group failed. }
function CalibrateTransmitGroups(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
var
  Group: Integer;
  Failed: Boolean;
  Lut: LongWord;
begin
  Result := False;
  Lut := RegCfirLut + (LongWord(Path) shl 8);
  for Group := 0 to GroupCount - 1 do
  begin
    SetTransmitGroupGain(Device, Iqk, Path, Group);
    BbWriteMask32(Device, Lut, BitCfirLutSel, 1);
    BbWriteMask32(Device, Lut, BitCfirLutSet, 1);
    BbWriteMask32(Device, Lut, BitCfirLutG2, 0);
    BbWriteMask32(Device, Lut, BitCfirLutGp, Group);
    BbWriteMask32(Device, RegNctlN1, BitNctlN1Cip, 0);
    Failed := IqkOneShot(Device, Iqk, Path, IqkTxk);
    BbWriteMask32(Device, RegIqkinf, LongWord(1) shl (8 + Group + Path * 4), Ord(Failed));
    Result := Result or Failed;
  end;
  if Result then
  begin
    Iqk.NarrowTxCfir[Path] := $40000002;
    BbWriteMask32(Device, RegIqkRes + (LongWord(Path) shl 8), BitIqkResTxcfir, 0);
    Iqk.WidebandTx[Path] := False;
  end
  else
  begin
    Iqk.NarrowTxCfir[Path] := $40000000;
    BbWriteMask32(Device, RegIqkRes + (LongWord(Path) shl 8), BitIqkResTxcfir, 5);
    Iqk.WidebandTx[Path] := True;
  end;
end;

{ _iqk_nbtxk: the narrow-band TX IQK (group 2). }
function CalibrateNarrowTransmit(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
const
  Group = 2;
var
  Lut: LongWord;
begin
  SetTransmitGroupGain(Device, Iqk, Path, Group);
  Lut := RegCfirLut + (LongWord(Path) shl 8);
  BbWriteMask32(Device, Lut, BitCfirLutSel, 1);
  BbWriteMask32(Device, Lut, BitCfirLutSet, 1);
  BbWriteMask32(Device, Lut, BitCfirLutG2, 0);
  BbWriteMask32(Device, Lut, BitCfirLutGp, Group);
  BbWriteMask32(Device, RegNctlN1, BitNctlN1Cip, 0);
  Result := IqkOneShot(Device, Iqk, Path, IqkNarrowTxk);
  if not Result then
    Iqk.NarrowTxCfir[Path] := BbReadMask32(Device, RegTxiqc + (LongWord(Path) shl 8), MaskDword) or $2
  else
    Iqk.NarrowTxCfir[Path] := $40000002;
end;

{ _lok_res_table. }
procedure SetLokBias(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer; Bias: Byte);
begin
  RfWrite(Device, Path, RfLutwe, RfRegisterMask, $2);
  if Iqk.Band[Path] = RealtekBand2Ghz then
    RfWrite(Device, Path, RfLutwa, RfRegisterMask, $0)
  else
    RfWrite(Device, Path, RfLutwa, RfRegisterMask, $1);
  RfWrite(Device, Path, RfLutwd0, RfRegisterMask, Bias);
  RfWrite(Device, Path, RfLutwe, RfRegisterMask, $0);
  RfWrite(Device, Path, RfTxvbuf, RfTxvbufDacen, $1);
end;

{ _lok_finetune_check: True when the LO leakage codes are out of range. }
function LokOutOfRange(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
var
  Index: Byte;
  Value, CoreI, CoreQ, BufferI, BufferQ: LongWord;
  CoreFail, BufferFail: Boolean;
begin
  Index := CalibrationTableIndex;
  Value := RfRead(Device, Path, RfTxmo, RfRegisterMask);
  CoreI := (Value and RfTxmoCoi) shr LowestBit(RfTxmoCoi);
  CoreQ := (Value and RfTxmoCoq) shr LowestBit(RfTxmoCoq);
  CoreFail := (CoreI < $2) or (CoreI > $1D) or (CoreQ < $2) or (CoreQ > $1D);
  Iqk.LokIdac[Index, Path] := Value;

  Value := RfRead(Device, Path, RfLokvb, RfRegisterMask);
  BufferI := (Value and RfLokvbCoi) shr LowestBit(RfLokvbCoi);
  BufferQ := (Value and RfLokvbCoq) shr LowestBit(RfLokvbCoq);
  BufferFail := (BufferI < $2) or (BufferI > $3D) or (BufferQ < $2) or (BufferQ > $3D);
  Iqk.LokVbuf[Index, Path] := Value;

  Result := CoreFail or BufferFail;
end;

{ The TX gain for an LOK step (rtw89 writes the same value for both
  bands). }
procedure SetLokGain(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer; Gain: LongWord);
begin
  if (Iqk.Band[Path] = RealtekBand2Ghz) or (Iqk.Band[Path] = RealtekBand5Ghz) then
    RfWrite(Device, Path, RfTxig, RfTxigTg, Gain);
end;

{ _iqk_lok: True when the LO leakage calibration failed. }
function CalibrateLoLeakage(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
var
  Iqp: LongWord;
begin
  Iqp := RegKipIqp + (LongWord(Path) shl 8);
  BbWriteMask32(Device, RegIqkDif4, BitIqkDif4Txt, $021);
  case Iqk.Band[Path] of
    RealtekBand2Ghz:
      begin
        RfWrite(Device, Path, RfTxig, RfTxigGr0, $0);
        RfWrite(Device, Path, RfTxig, RfTxigGr1, $6);
      end;
    RealtekBand5Ghz:
      begin
        RfWrite(Device, Path, RfTxig, RfTxigGr0, $0);
        RfWrite(Device, Path, RfTxig, RfTxigGr1, $4);
      end;
  end;
  SetLokGain(Device, Iqk, Path, $0);
  BbWriteMask32(Device, Iqp, MaskDword, $9);
  Iqk.LokCoarseFail[0, Path] := IqkOneShot(Device, Iqk, Path, IqkFlokCoarse);

  SetLokGain(Device, Iqk, Path, $12);
  BbWriteMask32(Device, Iqp, MaskDword, $24);
  IqkOneShot(Device, Iqk, Path, IqkFlokVbuffer);

  SetLokGain(Device, Iqk, Path, $0);
  BbWriteMask32(Device, Iqp, MaskDword, $9);
  BbWriteMask32(Device, RegIqkDif4, BitIqkDif4Txt, $021);
  Iqk.LokFineFail[0, Path] := IqkOneShot(Device, Iqk, Path, IqkFlokFine);

  SetLokGain(Device, Iqk, Path, $12);
  BbWriteMask32(Device, Iqp, MaskDword, $24);
  IqkOneShot(Device, Iqk, Path, IqkFlokVbuffer);

  Result := LokOutOfRange(Device, Iqk, Path);
end;

{ _iqk_txk_setting. }
procedure SetTransmitCalibration(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer);
begin
  case Iqk.Band[Path] of
    RealtekBand2Ghz:
      begin
        RfWrite(Device, Path, RfXalna2, RfXalna2Sw2, $00);
        RfWrite(Device, Path, RfTxg1, RfTxg1Att2, $0);
        RfWrite(Device, Path, RfTxg1, RfTxg1Att1, $0);
        RfWrite(Device, Path, RfTxg2, RfTxg2Att0, $1);
        RfWrite(Device, Path, RfTxga, RfTxgaLokExt, $0);
        RfWrite(Device, Path, RfLutwe, RfLutweLok, $1);
        RfWrite(Device, Path, RfLutwa, RfLutwaM1, $00);
        RfWrite(Device, Path, RfMod, RfModIqk, $403E);
        WaitMicroseconds(1);
      end;
    RealtekBand5Ghz:
      begin
        RfWrite(Device, Path, RfXglna2, RfXglna2Sw, $00);
        RfWrite(Device, Path, RfBiasa, RfBiasaA, $1);
        RfWrite(Device, Path, RfTxga, RfTxgaLokExt, $0);
        RfWrite(Device, Path, RfLutwe, RfLutweLok, $1);
        RfWrite(Device, Path, RfLutwa, RfLutwaM1, $80);
        RfWrite(Device, Path, RfMod, RfModIqk, $403E);
        WaitMicroseconds(1);
      end;
  end;
end;

{ _iqk_txclk_setting. }
procedure SetTransmitClock(Device: PRealtekDevice);
begin
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 1);
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 1);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15, $1F);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15, $13);
  BbWriteMask32(Device, RegAnapar, BitAnapar15, $0001);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAnapar, BitAnapar15, $0041);
end;

{ _iqk_info_iqk. }
procedure RecordIqkResults(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer);
var
  Shift: Integer;
begin
  Shift := Path * 4;
  BbWriteMask32(Device, RegIqkinf, BitIqkinfFcor shl Shift, Ord(Iqk.LokCoarseFail[0, Path]));
  BbWriteMask32(Device, RegIqkinf, BitIqkinfFfin shl Shift, Ord(Iqk.LokFineFail[0, Path]));
  BbWriteMask32(Device, RegIqkinf, BitIqkinfFtx shl Shift, Ord(Iqk.TxFail[0, Path]));
  BbWriteMask32(Device, RegIqkinf, BitIqkinfFRx shl Shift, Ord(Iqk.RxFail[0, Path]));
  Iqk.Enables[Path] := BbReadMask32(Device, RegIqkRes + (LongWord(Path) shl 8), MaskDword);
  Iqk.TxResult[Path] := BbReadMask32(Device, RegTxiqc + (LongWord(Path) shl 8), MaskDword);
  Iqk.RxResult[Path] := BbReadMask32(Device, RegRxiqc + (LongWord(Path) shl 8), MaskDword);
  BbWriteMask32(Device, RegIqkinf2, BitIqkinf2Kcnt, Iqk.Times);
  if BbReadMask32(Device, RegIqkinf, BitIqkinfFail shl Shift) <> 0 then
    Inc(Iqk.FailCount);
  BbWriteMask32(Device, RegIqkinf2, BitIqkinf2Fcnt shl Shift, Iqk.FailCount);
end;

{ _iqk_by_path: True when the LOK failed after its tries. }
function CalibratePath(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer): Boolean;
const
  Tries = 3;
var
  Attempt: Integer;
  Bias: Byte;
begin
  Result := False;
  Bias := 1;
  SetTransmitClock(Device);
  { LOK. }
  for Attempt := 1 to Tries do
  begin
    SetLokBias(Device, Iqk, Path, Bias);
    Inc(Bias);
    SetTransmitCalibration(Device, Iqk, Path);
    Result := CalibrateLoLeakage(Device, Iqk, Path);
    if not Result then
      Break;
  end;
  Iqk.LokFail[Path] := Result;
  { TXK. }
  if Iqk.NarrowBand then
    Iqk.TxFail[0, Path] := CalibrateNarrowTransmit(Device, Iqk, Path)
  else
    Iqk.TxFail[0, Path] := CalibrateTransmitGroups(Device, Iqk, Path);
  { RX. }
  SetReceiveClock(Device, Iqk, Path);
  SetReceiveCalibration(Device, Iqk, Path);
  if Iqk.NarrowBand then
    Iqk.RxFail[0, Path] := CalibrateNarrowReceive(Device, Iqk, Path)
  else
    Iqk.RxFail[0, Path] := CalibrateReceiveGroups(Device, Iqk, Path);
  RecordIqkResults(Device, Iqk, Path);
end;

{ _iqk_get_ch_info. }
procedure TakeChannel(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer);
var
  Index: Byte;
  Shift: Integer;
begin
  Index := CalibrationTableIndex;
  Iqk.Band[Path] := Device^.Channel.Band;
  Iqk.Width[Path] := Device^.Channel.Width;
  Iqk.Channel[Path] := Device^.Channel.Channel;
  Iqk.MccChannel[Index, Path] := Device^.Channel.Channel;
  Iqk.TableIndex[Path] := Index;
  if BbReadMask32(Device, RegCirst, BitCirstSyn) = $01 then
    Iqk.Synthesizer1To2 := 1
  else
    Iqk.Synthesizer1To2 := 0;
  Shift := Path * 16;
  BbWriteMask32(Device, RegIqkinf, BitIqkinfVer, IqkVersion);
  { 2/5/6 GHz = 0/1/2, 20/40/80 MHz = 0/1/2. }
  BbWriteMask32(Device, RegIqkch, BitIqkchBand shl Shift, Iqk.Band[Path]);
  BbWriteMask32(Device, RegIqkch, BitIqkchBw shl Shift, Iqk.Width[Path]);
  BbWriteMask32(Device, RegIqkch, BitIqkchCh shl Shift, Iqk.Channel[Path]);
end;

{ _iqk_restore. }
procedure RestoreAfterIqk(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer);
begin
  BbWriteMask32(Device, RegTxiqc + (LongWord(Path) shl 8), MaskDword, Iqk.NarrowTxCfir[Path]);
  BbWriteMask32(Device, RegRxiqc + (LongWord(Path) shl 8), MaskDword, Iqk.NarrowRxCfir[Path]);
  BbWriteMask32(Device, RegNctlCfg, MaskDword, $00000E19 + (LongWord(Path) shl 4));
  IqkFailed(Device);
  BbWriteMask32(Device, RegNctlN1, BitNctlN1Cip, $00);
  BbWriteMask32(Device, RegNctlRpt, MaskDword, $00000000);
  BbWriteMask32(Device, RegKipSyscfg, MaskDword, $80000000);
  BbWriteMask32(Device, RegCfirSys, BitIqkResK, $0);
  BbWriteMask32(Device, RegIqrsn, BitIqrsnK1, $0);
  BbWriteMask32(Device, RegIqrsn, BitIqrsnK2, $0);
  RfWrite(Device, Path, RfLutwe, RfLutweLok, $0);
  RfWrite(Device, Path, RfLutwe, RfLutweLok, $0);
  RfWrite(Device, Path, RfMod, RfModMask, $3);
  RfWrite(Device, Path, RfRsv1, RfRsv1Rst, $1);
  RfWrite(Device, Path, RfBbdc, RfBbdcSel, $1);
end;

{ _iqk_preset. }
procedure PresetIqk(Device: PRealtekDevice; Path: Integer);
var
  Index: Byte;
begin
  Index := CalibrationTableIndex;
  BbWriteMask32(Device, RegCoefSel + (LongWord(Path) shl 8), BitCoefSelIqc, Index);
  BbWriteMask32(Device, RegCfirLut + (LongWord(Path) shl 8), BitCfirLutG3, Index);
  RfWrite(Device, Path, RfRsv1, RfRsv1Rst, $0);
  RfWrite(Device, Path, RfBbdc, RfBbdcSel, $0);
  BbWriteMask32(Device, RegNctlRpt, MaskDword, $00000080);
  BbWriteMask32(Device, RegKipSyscfg, MaskDword, $81FF010A);
end;

{ _iqk_init. }
procedure InitializeIqk(Device: PRealtekDevice; var Iqk: TIqkInfo);
var
  Index, Path: Integer;
begin
  BbWriteMask32(Device, RegIqkinf, MaskDword, $0);
  if Iqk.Initialized then
    Exit;
  Iqk.Initialized := True;
  Iqk.NarrowBand := False;
  Iqk.FftEnabled := False;
  Iqk.SramEnabled := False;
  Iqk.CfirEnabled := False;
  Iqk.XymEnabled := False;
  Iqk.Times := 0;
  for Index := 0 to IqkChannelCount - 1 do
  begin
    Iqk.Channels[Index] := 0;
    for Path := 0 to CalibrationPathCount - 1 do
    begin
      Iqk.LokCoarseFail[Index, Path] := False;
      Iqk.LokFineFail[Index, Path] := False;
      Iqk.TxFail[Index, Path] := False;
      Iqk.RxFail[Index, Path] := False;
      Iqk.MccChannel[Index, Path] := 0;
      Iqk.TableIndex[Path] := 0;
    end;
  end;
end;

procedure SayResult(Device: PRealtekDevice; const Iqk: TIqkInfo; Path: Integer);
const
  Outcome: array[Boolean] of PChar = ('ok', 'fail');
begin
  Say(Device, 'IQK path ');
  DebugWrite(PathLetter(Path));
  DebugWrite(': LOK ');
  DebugWrite(Outcome[Iqk.LokFail[Path]]);
  DebugWrite(', TX ');
  DebugWrite(Outcome[Iqk.TxFail[0, Path]]);
  DebugWrite(', RX ');
  DebugWrite(Outcome[Iqk.RxFail[0, Path]]);
  DebugWrite(' (TX 0x');
  DebugWriteHex(Iqk.TxResult[Path], 8);
  DebugWrite(', RX 0x');
  DebugWriteHex(Iqk.RxResult[Path], 8);
  DebugWrite(')');
  SayEnd;
end;

{ _doiqk. }
procedure CalibratePathIq(Device: PRealtekDevice; var Iqk: TIqkInfo; Path: Integer);
var
  BbBackup: TBbBackup;
  RfBackup: TRfBackup;
begin
  Inc(Iqk.Times);
  Iqk.Version := IqkVersion;
  TakeChannel(Device, Iqk, Path);
  BackupBbRegisters(Device, BbBackup);
  BackupRfRegisters(Device, Path, RfBackup);
  { _iqk_macbb_setting: both paths without DBCC. }
  WriteCalibrationRegisters(Device, IqkMacBbSettings);
  PresetIqk(Device, Path);
  CalibratePath(Device, Iqk, Path);
  RestoreAfterIqk(Device, Iqk, Path);
  { _iqk_afebb_restore. }
  WriteCalibrationRegisters(Device, IqkMacBbRestore);
  RestoreBbRegisters(Device, BbBackup);
  RestoreRfRegisters(Device, Path, RfBackup);
  SayResult(Device, Iqk, Path);
end;

procedure CalibrateIq(Device: PRealtekDevice);
var
  State: PCalibrationState;
  Enables: Word;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  Enables := StopScheduledTransmit(Device);
  WaitReceiveMode(Device);
  InitializeIqk(Device, State^.Iqk);
  { _iqk with both paths (no DBCC). }
  CalibratePathIq(Device, State^.Iqk, PathA);
  CalibratePathIq(Device, State^.Iqk, PathB);
  ResumeScheduledTransmit(Device, Enables);
end;

end.
