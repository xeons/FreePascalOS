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
  What the RTL8852B's RF calibrations keep between runs (rtw89's
  rtw89_dack_info, rtw89_iqk_info, rtw89_dpk_info, the non-efuse parts
  of rtw89_tssi_info, is_tssi_mode and the averaged thermal values), in
  a record allocated on first use and kept in Device^.CalibrationState;
  and the helpers the calibrations share (rtw8852b_rfk.c's register
  backups, the RF's direct control, _wait_rx_mode, _set_rx_dck, the
  read_poll_timeout loops, sign_extend32 and FIELD_PREP).
}
unit RealtekWireless.CalibrationState;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

const
  CalibrationPathCount = 2;
  PathA = 0;
  PathB = 1;
  { enum rtw89_rf_path_bit. }
  PathBitA = 1;
  PathBitB = 2;
  PathBitsAB = 3;
  PathBitsAll = $F;
  { enum rtw89_rf_path: both, and "every path" (keeps the selection). }
  PathAB = 4;
  PathABCD = 14;

  { RTW89_DACK_MSBK_NR, RTW89_IQK_CHS_NR, RTW89_DPK_BKUP_NUM. }
  DackMsbkCount = 16;
  IqkChannelCount = 2;
  DpkBackupCount = 2;
  { TSSI_MAX_CH_NUM, TSSI_ALIMK_MAX, TSSI_ALIMK_VALUE_NUM. }
  TssiChannelCount = 67;
  TssiAlignmentBands = 4;
  TssiAlignmentValues = 8;
  { enum rtw89_tssi_alimk_band. }
  TssiAlignment2Ghz = 0;
  TssiAlignment5GhzLow = 1;
  TssiAlignment5GhzMiddle = 2;
  TssiAlignment5GhzHigh = 3;

  { rtw8852b_backup_bb_regs and rtw8852b_backup_rf_regs. }
  BackupBbRegisterCount = 3;
  BackupRfRegisterCount = 11;

type
  { struct rtw89_dack_info. }
  TDackInfo = record
    Done: Boolean;
    MsbkValues: array[0..CalibrationPathCount - 1, 0..1, 0..DackMsbkCount - 1] of Byte;
    DadckValues: array[0..CalibrationPathCount - 1, 0..1] of Byte;
    AddckValues: array[0..CalibrationPathCount - 1, 0..1] of Word;
    BiaskValues: array[0..CalibrationPathCount - 1, 0..1] of Word;
    Count: LongWord;
    AddckTimeout: array[0..CalibrationPathCount - 1] of Boolean;
    DadckTimeout: array[0..CalibrationPathCount - 1] of Boolean;
    MsbkTimeout: array[0..CalibrationPathCount - 1] of Boolean;
  end;

  { struct rtw89_iqk_info (the two paths of the RTL8852B). }
  TIqkInfo = record
    LokCoarseFail: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of Boolean;
    LokFineFail: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of Boolean;
    LokFail: array[0..CalibrationPathCount - 1] of Boolean;
    TxFail: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of Boolean;
    RxFail: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of Boolean;
    FailCount: LongWord;
    Initialized: Boolean;
    Channels: array[0..IqkChannelCount - 1] of LongWord;
    Band: array[0..CalibrationPathCount - 1] of Byte;
    Channel: array[0..CalibrationPathCount - 1] of Byte;
    Width: array[0..CalibrationPathCount - 1] of Byte;
    Times: Byte;
    Version: Byte;
    NarrowTxCfir: array[0..CalibrationPathCount - 1] of LongWord;
    NarrowRxCfir: array[0..CalibrationPathCount - 1] of LongWord;
    TxResult: array[0..CalibrationPathCount - 1] of LongWord;
    RxResult: array[0..CalibrationPathCount - 1] of LongWord;
    Enables: array[0..CalibrationPathCount - 1] of LongWord;
    WidebandTx: array[0..CalibrationPathCount - 1] of Boolean;
    WidebandRx: array[0..CalibrationPathCount - 1] of Boolean;
    NarrowBand: Boolean;
    FftEnabled, XymEnabled, SramEnabled, CfirEnabled: Boolean;
    Synthesizer1To2: LongWord;
    MccChannel: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of Byte;
    TableIndex: array[0..CalibrationPathCount - 1] of Byte;
    LokIdac: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of LongWord;
    LokVbuf: array[0..IqkChannelCount - 1, 0..CalibrationPathCount - 1] of LongWord;
  end;

  { struct rtw89_dpk_bkup_para. }
  TDpkBackup = record
    Band: Byte;
    Width: Byte;
    Channel: Byte;
    PathOk: Boolean;
    MdpdEnabled: Byte;
    TxagcDpk: Byte;
    ThermalDpk: Byte;
    GainScale: Byte;
    Pwsf: Word;
  end;

  { struct rtw89_dpk_info (PHY 0 only). }
  TDpkInfo = record
    Enabled: Boolean;
    ReloadEnabled: Boolean;
    GainScale: Byte;
    DcI: array[0..CalibrationPathCount - 1, 0..DpkBackupCount - 1] of Word;
    DcQ: array[0..CalibrationPathCount - 1, 0..DpkBackupCount - 1] of Word;
    CorrelationValue: array[0..CalibrationPathCount - 1, 0..DpkBackupCount - 1] of Byte;
    CorrelationIndex: array[0..CalibrationPathCount - 1, 0..DpkBackupCount - 1] of Byte;
    CurrentIndex: array[0..CalibrationPathCount - 1] of Byte;
    Backup: array[0..CalibrationPathCount - 1, 0..DpkBackupCount - 1] of TDpkBackup;
  end;

  { struct rtw89_tssi_info without what the efuse gives
    (Device^.Efuse: thermal, CCK/MCS offsets, trims). }
  TTssiInfo = record
    ChannelAlignmentSaved: array[0..CalibrationPathCount - 1, 0..TssiChannelCount - 1] of Boolean;
    ChannelAlignment: array[0..CalibrationPathCount - 1, 0..TssiChannelCount - 1, 0..TssiAlignmentValues - 1] of
      LongWord;
    BandAlignment: array[0..CalibrationPathCount - 1, 0..TssiAlignmentBands - 1, 0..TssiAlignmentValues - 1] of
      LongWord;
    BandAlignmentDone: array[0..CalibrationPathCount - 1, 0..TssiAlignmentBands - 1] of Boolean;
  end;

  TCalibrationState = record
    Dack: TDackInfo;
    Iqk: TIqkInfo;
    Dpk: TDpkInfo;
    Tssi: TTssiInfo;
    { rtwdev->is_tssi_mode. }
    TssiMode: array[0..CalibrationPathCount - 1] of Boolean;
    { rtwdev->phystat.avg_thermal (DECLARE_EWMA(thermal, 4, 4): the
      internal value, 4 fraction bits). }
    AverageThermal: array[0..CalibrationPathCount - 1] of LongWord;
    { The last powers DPK tracking wrote, so a log line says when they
      change. }
    TrackedPwsf: array[0..CalibrationPathCount - 1] of Word;
  end;
  PCalibrationState = ^TCalibrationState;

  TBbBackup = array[0..BackupBbRegisterCount - 1] of LongWord;
  TRfBackup = array[0..BackupRfRegisterCount - 1] of LongWord;

{ Device^.CalibrationState, allocated (zeroed) on first use; nil when
  the memory could not be had. }
function CalibrationStateOf(Device: PRealtekDevice): PCalibrationState;

{ rtw89_rfk_mcc_info_data's table_idx. rtw8852b_mcc_get_ch_info finds
  the entry of the channel among two; with one channel context (no
  MCC) the lookup always settles on entry 0. }
function CalibrationTableIndex: Byte;

function PathLetter(Path: Integer): PChar;
{ sign_extend32(Value, Index): bit Index is the sign. }
function SignExtend32(Value: LongWord; Index: Integer): LongInt;
{ FIELD_PREP(Mask, Value). }
function FieldPrep(Mask, Value: LongWord): LongWord;
{ abs() of a signed value, as C's int abs. }
function AbsoluteValue(Value: LongInt): LongInt;
procedure BbSet32(Device: PRealtekDevice; Address, Bits: LongWord);
procedure BbClear32(Device: PRealtekDevice; Address, Bits: LongWord);

{ read_poll_timeout_atomic on a BB field: True once it reads Expected
  (or anything but zero), polled every DelayMicroseconds for up to
  TimeoutMicroseconds. }
function PollBbEqual(Device: PRealtekDevice; Address, Mask, Expected: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;
function PollBbNonZero(Device: PRealtekDevice; Address, Mask: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;
{ The same on an RF field. }
function PollRfNonZero(Device: PRealtekDevice; Path: Integer; Address, Mask: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;

{ _rfk_backup_bb_reg, _rfk_restore_bb_reg, _rfk_backup_rf_reg,
  _rfk_restore_rf_reg. }
procedure BackupBbRegisters(Device: PRealtekDevice; out Values: TBbBackup);
procedure RestoreBbRegisters(Device: PRealtekDevice; const Values: TBbBackup);
procedure BackupRfRegisters(Device: PRealtekDevice; Path: Integer; out Values: TRfBackup);
procedure RestoreRfRegisters(Device: PRealtekDevice; Path: Integer; const Values: TRfBackup);
{ _rfk_rf_direct_cntrl and _rfk_drf_direct_cntrl: the RF (or its
  digital part) driven by the BB (True) or by the calibration. }
procedure SetRfDirectControl(Device: PRealtekDevice; Path: Integer; ByBb: Boolean);
procedure SetDrfDirectControl(Device: PRealtekDevice; Path: Integer; ByBb: Boolean);
{ _set_rx_dck: one RX DC offset calibration of Path. }
procedure RunReceiveDcCalibration(Device: PRealtekDevice; Path: Integer);
{ _wait_rx_mode for both paths: the RF out of TX mode. }
procedure WaitReceiveMode(Device: PRealtekDevice);

implementation

uses
  Memory.KernelHeap,
  Kernel.Scheduler,
  RealtekWireless.Phy,
  RealtekWireless.CalibrationRegisters;

const
  BackupBbRegisters8852b: array[0..BackupBbRegisterCount - 1] of LongWord = ($2344, $5800, $7800);
  BackupRfRegisters8852b: array[0..BackupRfRegisterCount - 1] of LongWord = (
    $DE, $DF, $8B, $90, $97, $85, $1E, $0, $2, $5, $10005);

function CalibrationStateOf(Device: PRealtekDevice): PCalibrationState;
begin
  if Device^.CalibrationState = nil then
    Device^.CalibrationState := AllocateZeroedKernelMemory(SizeOf(TCalibrationState));
  Result := PCalibrationState(Device^.CalibrationState);
end;

function CalibrationTableIndex: Byte;
begin
  Result := 0;
end;

function PathLetter(Path: Integer): PChar;
begin
  if Path = PathA then
    Result := 'A'
  else
    Result := 'B';
end;

function SignExtend32(Value: LongWord; Index: Integer): LongInt;
var
  Field: LongWord;
begin
  Field := (LongWord(2) shl Index) - 1;
  if (Value and (LongWord(1) shl Index)) <> 0 then
    Result := LongInt(Value or not Field)
  else
    Result := LongInt(Value and Field);
end;

function FieldPrep(Mask, Value: LongWord): LongWord;
begin
  Result := (Value shl LowestBit(Mask)) and Mask;
end;

function AbsoluteValue(Value: LongInt): LongInt;
begin
  if Value < 0 then
    Result := -Value
  else
    Result := Value;
end;

procedure BbSet32(Device: PRealtekDevice; Address, Bits: LongWord);
begin
  BbWrite32(Device, Address, BbRead32(Device, Address) or Bits);
end;

procedure BbClear32(Device: PRealtekDevice; Address, Bits: LongWord);
begin
  BbWrite32(Device, Address, BbRead32(Device, Address) and not Bits);
end;

function PollBbEqual(Device: PRealtekDevice; Address, Mask, Expected: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if BbReadMask32(Device, Address, Mask) = Expected then
      Exit(True);
    WaitMicroseconds(DelayMicroseconds);
    Inc(Waited, DelayMicroseconds);
  until Waited > TimeoutMicroseconds;
  Result := BbReadMask32(Device, Address, Mask) = Expected;
end;

function PollBbNonZero(Device: PRealtekDevice; Address, Mask: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if BbReadMask32(Device, Address, Mask) <> 0 then
      Exit(True);
    WaitMicroseconds(DelayMicroseconds);
    Inc(Waited, DelayMicroseconds);
  until Waited > TimeoutMicroseconds;
  Result := BbReadMask32(Device, Address, Mask) <> 0;
end;

function PollRfNonZero(Device: PRealtekDevice; Path: Integer; Address, Mask: LongWord;
  DelayMicroseconds, TimeoutMicroseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if RfRead(Device, Path, Address, Mask) <> 0 then
      Exit(True);
    WaitMicroseconds(DelayMicroseconds);
    Inc(Waited, DelayMicroseconds);
  until Waited > TimeoutMicroseconds;
  Result := RfRead(Device, Path, Address, Mask) <> 0;
end;

procedure BackupBbRegisters(Device: PRealtekDevice; out Values: TBbBackup);
var
  Index: Integer;
begin
  for Index := 0 to BackupBbRegisterCount - 1 do
    Values[Index] := BbReadMask32(Device, BackupBbRegisters8852b[Index], MaskDword);
end;

procedure RestoreBbRegisters(Device: PRealtekDevice; const Values: TBbBackup);
var
  Index: Integer;
begin
  for Index := 0 to BackupBbRegisterCount - 1 do
    BbWriteMask32(Device, BackupBbRegisters8852b[Index], MaskDword, Values[Index]);
end;

procedure BackupRfRegisters(Device: PRealtekDevice; Path: Integer; out Values: TRfBackup);
var
  Index: Integer;
begin
  for Index := 0 to BackupRfRegisterCount - 1 do
    Values[Index] := RfRead(Device, Path, BackupRfRegisters8852b[Index], RfRegisterMask);
end;

procedure RestoreRfRegisters(Device: PRealtekDevice; Path: Integer; const Values: TRfBackup);
var
  Index: Integer;
begin
  for Index := 0 to BackupRfRegisterCount - 1 do
    RfWrite(Device, Path, BackupRfRegisters8852b[Index], RfRegisterMask, Values[Index]);
end;

procedure SetRfDirectControl(Device: PRealtekDevice; Path: Integer; ByBb: Boolean);
begin
  RfWrite(Device, Path, RfRsv1, RfRsv1Rst, Ord(ByBb));
end;

procedure SetDrfDirectControl(Device: PRealtekDevice; Path: Integer; ByBb: Boolean);
begin
  RfWrite(Device, Path, RfBbdc, RfBbdcSel, Ord(ByBb));
end;

procedure RunReceiveDcCalibration(Device: PRealtekDevice; Path: Integer);
begin
  RfWrite(Device, Path, RfDck1, RfDck1Clr, 0);
  RfWrite(Device, Path, RfDck, RfDckLv, 0);
  RfWrite(Device, Path, RfDck, RfDckLv, 1);
  SleepMilliseconds(1);
end;

procedure WaitReceiveMode(Device: PRealtekDevice);
const
  RfModeTransmit = 2;
var
  Path: Integer;
  Waited: LongWord;
begin
  { read_poll_timeout_atomic(rf_mode != 2, 2 us, 5000 us); a timeout
    is only logged by rtw89. }
  for Path := 0 to CalibrationPathCount - 1 do
  begin
    Waited := 0;
    while (RfRead(Device, Path, RfMod, RfModMask) = RfModeTransmit) and (Waited <= 5000) do
    begin
      WaitMicroseconds(2);
      Inc(Waited, 2);
    end;
  end;
end;

end.
