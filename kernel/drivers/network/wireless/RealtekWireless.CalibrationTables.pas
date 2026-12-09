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
  The register tables of the RTL8852B's RF calibrations
  (rtw8852b_rfk_table.c: the AFE, ADC/DAC and DPK steps; the TSSI ones
  are in RealtekWireless.CalibrationTssiTables) and the routine that
  walks them as rtw89_rfk_parser does: RF writes, masked BB writes, BB
  bits set or cleared, delays. Also the register lists IQK writes around
  its calibration (rtw8852b_set_nondbcc_path01 and its restore), written
  as rtw89_phy_write_reg3_tbl writes them.
}
unit RealtekWireless.CalibrationTables;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

const
  { enum rtw89_rfk_flag. }
  StepWriteRf = 0;
  StepWriteMask = 1;
  StepSet = 2;
  StepClear = 3;
  StepDelay = 4;

type
  { struct rtw89_reg5_def. }
  TCalibrationStep = record
    Kind: Byte;
    Path: Byte;
    Address: LongWord;
    Mask: LongWord;
    Value: LongWord;
  end;

  { struct rtw89_reg3_def. }
  TCalibrationRegister = record
    Address: LongWord;
    Mask: LongWord;
    Value: LongWord;
  end;

{ rtw89_rfk_parser. }
procedure RunCalibrationSteps(Device: PRealtekDevice; const Steps: array of TCalibrationStep);
{ rtw89_rfk_parser_by_cond: WhenTrue if Condition, else WhenFalse. }
procedure RunCalibrationStepsIf(Device: PRealtekDevice; Condition: Boolean;
  const WhenTrue, WhenFalse: array of TCalibrationStep);
{ Masked BB writes of a register list, in order. }
procedure WriteCalibrationRegisters(Device: PRealtekDevice; const Registers: array of TCalibrationRegister);

const
  { rtw8852b_afe_init_defs. }
  AfeInitSteps: array[0..9] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $C0D4; Mask: $FFFFFFFF; Value: $4486888C),
    (Kind: StepWriteMask; Path: 0; Address: $C0D8; Mask: $FFFFFFFF; Value: $C6BA10E0),
    (Kind: StepWriteMask; Path: 0; Address: $C0DC; Mask: $FFFFFFFF; Value: $30C52868),
    (Kind: StepWriteMask; Path: 0; Address: $C0E0; Mask: $FFFFFFFF; Value: $5008128),
    (Kind: StepWriteMask; Path: 0; Address: $C0E4; Mask: $FFFFFFFF; Value: $272B),
    (Kind: StepWriteMask; Path: 0; Address: $C1D4; Mask: $FFFFFFFF; Value: $4486888C),
    (Kind: StepWriteMask; Path: 0; Address: $C1D8; Mask: $FFFFFFFF; Value: $C6BA10E0),
    (Kind: StepWriteMask; Path: 0; Address: $C1DC; Mask: $FFFFFFFF; Value: $30C52868),
    (Kind: StepWriteMask; Path: 0; Address: $C1E0; Mask: $FFFFFFFF; Value: $5008128),
    (Kind: StepWriteMask; Path: 0; Address: $C1E4; Mask: $FFFFFFFF; Value: $272B));

  { rtw8852b_check_addc_defs_a. }
  CheckAddcPathASteps: array[0..5] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $20F4; Mask: $1000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $20F8; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $FF0000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $F00; Value: $2),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $F; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $C0; Value: $2));

  { rtw8852b_check_addc_defs_b. }
  CheckAddcPathBSteps: array[0..5] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $20F4; Mask: $1000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $20F8; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $FF0000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $F00; Value: $2),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $F; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $20F0; Mask: $C0; Value: $3));

  { rtw8852b_check_dadc_en_defs_a. }
  CheckDadcEnablePathASteps: array[0..6] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $F000000; Value: $F),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $F000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $10000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $12DC; Mask: $1; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $12E8; Mask: $4; Value: $1),
    (Kind: StepWriteRf; Path: 0; Address: $8F; Mask: $2000; Value: $1));

  { rtw8852b_check_dadc_en_defs_b. }
  CheckDadcEnablePathBSteps: array[0..6] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $F000000; Value: $F),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $F000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $10000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32DC; Mask: $1; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $32E8; Mask: $4; Value: $1),
    (Kind: StepWriteRf; Path: 1; Address: $8F; Mask: $2000; Value: $1));

  { rtw8852b_check_dadc_dis_defs_a. }
  CheckDadcDisablePathASteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $12DC; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $12E8; Mask: $4; Value: $0),
    (Kind: StepWriteRf; Path: 0; Address: $8F; Mask: $2000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $10000; Value: $1));

  { rtw8852b_check_dadc_dis_defs_b. }
  CheckDadcDisablePathBSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32DC; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32E8; Mask: $4; Value: $0),
    (Kind: StepWriteRf; Path: 1; Address: $8F; Mask: $2000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $10000; Value: $1));

  { rtw8852b_dack_s0_1_defs. }
  DackPath0Part1Steps: array[0..17] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $8000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $7000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $12B8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $10000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $80000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C0D8; Mask: $10000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C0DC; Mask: $C000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C024; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $3FF00000; Value: $30),
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $C0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $20000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C024; Mask: $20000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C00C; Mask: $4; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C02C; Mask: $4; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $1; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C024; Mask: $1; Value: $1),
    (Kind: StepDelay; Path: 0; Address: 0; Mask: 0; Value: 1));

  { rtw8852b_dack_s0_2_defs. }
  DackPath0Part2Steps: array[0..2] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $C0DC; Mask: $C000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C00C; Mask: $4; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C02C; Mask: $4; Value: $1));

  { rtw8852b_dack_s0_3_defs. }
  DackPath0Part3Steps: array[0..4] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $C004; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C024; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C0D8; Mask: $10000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $8000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $7000; Value: $7));

  { rtw8852b_dack_s1_1_defs. }
  DackPath1Part1Steps: array[0..17] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $8000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $7000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $32B8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $10000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $80000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C1D8; Mask: $10000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C1DC; Mask: $C000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C124; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $3FF00000; Value: $30),
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $C0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $20000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C124; Mask: $20000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C10C; Mask: $4; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C12C; Mask: $4; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $1; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C124; Mask: $1; Value: $1),
    (Kind: StepDelay; Path: 0; Address: 0; Mask: 0; Value: 1));

  { rtw8852b_dack_s1_2_defs. }
  DackPath1Part2Steps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $C1DC; Mask: $C000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C10C; Mask: $4; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C12C; Mask: $4; Value: $1),
    (Kind: StepDelay; Path: 0; Address: 0; Mask: 0; Value: 1));

  { rtw8852b_dack_s1_3_defs. }
  DackPath1Part3Steps: array[0..4] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $C104; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C124; Mask: $1; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C1D8; Mask: $10000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $8000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $7000; Value: $7));

  { rtw8852b_dpk_afe_defs. }
  DpkAfeSteps: array[0..28] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $20FC; Mask: $FFFF0000; Value: $303),
    (Kind: StepWriteMask; Path: 0; Address: $12B8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $32B8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $30C; Mask: $FF000000; Value: $13),
    (Kind: StepWriteMask; Path: 0; Address: $32C; Mask: $FFFF0000; Value: $41),
    (Kind: StepWriteMask; Path: 0; Address: $12B8; Mask: $10000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $58C8; Mask: $1000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $78C8; Mask: $1000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5864; Mask: $C0000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $7864; Mask: $C0000000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $2008; Mask: $1FFFFFF; Value: $1FFFFFF),
    (Kind: StepWriteMask; Path: 0; Address: $C1C; Mask: $4; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $700; Mask: $8000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C70; Mask: $3FF; Value: $3FF),
    (Kind: StepWriteMask; Path: 0; Address: $C60; Mask: $3; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $C6C; Mask: $1; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $58AC; Mask: $8000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $78AC; Mask: $8000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $C3C; Mask: $200; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $2344; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $4490; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $FF000; Value: $BF),
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $F0000; Value: $B),
    (Kind: StepWriteMask; Path: 0; Address: $700; Mask: $7000000; Value: $5),
    (Kind: StepWriteMask; Path: 0; Address: $20FC; Mask: $FFFF0000; Value: $3333),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $8000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5800; Mask: $FFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $8000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7800; Mask: $FFFF; Value: $0));

  { rtw8852b_dpk_afe_restore_defs. }
  DpkAfeRestoreSteps: array[0..23] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $20FC; Mask: $FFFF0000; Value: $303),
    (Kind: StepWriteMask; Path: 0; Address: $12B8; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32B8; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5864; Mask: $C0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7864; Mask: $C0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $2008; Mask: $1FFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C1C; Mask: $4; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $700; Mask: $8000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C70; Mask: $3FF; Value: $63),
    (Kind: StepWriteMask; Path: 0; Address: $12A0; Mask: $FF000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $32A0; Mask: $FF000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $700; Mask: $7000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5864; Mask: $20000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7864; Mask: $20000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $20FC; Mask: $FFFF0000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58C8; Mask: $1000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78C8; Mask: $1000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $C3C; Mask: $200; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $8000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58E4; Mask: $18000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $58E4; Mask: $18000000; Value: $2),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $8000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78E4; Mask: $18000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $78E4; Mask: $18000000; Value: $2));

  { rtw8852b_dpk_kip_defs. }
  DpkKipSteps: array[0..1] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $8008; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $8088; Mask: $FFFFFFFF; Value: $80000000));

  { rtw8852b_set_nondbcc_path01. }
  IqkMacBbSettings: array[0..31] of TCalibrationRegister = (
    (Address: $20FC; Mask: $FFFF0000; Value: $303),
    (Address: $5864; Mask: $18000000; Value: $3),
    (Address: $7864; Mask: $18000000; Value: $3),
    (Address: $12B8; Mask: $40000000; Value: $1),
    (Address: $32B8; Mask: $40000000; Value: $1),
    (Address: $30C; Mask: $FF000000; Value: $13),
    (Address: $32C; Mask: $FFFF0000; Value: $41),
    (Address: $12B8; Mask: $10000000; Value: $1),
    (Address: $58C8; Mask: $1000000; Value: $1),
    (Address: $78C8; Mask: $1000000; Value: $1),
    (Address: $5864; Mask: $C0000000; Value: $3),
    (Address: $7864; Mask: $C0000000; Value: $3),
    (Address: $2008; Mask: $1FFFFFF; Value: $1FFFFFF),
    (Address: $C1C; Mask: $4; Value: $1),
    (Address: $700; Mask: $8000000; Value: $1),
    (Address: $C70; Mask: $3FF; Value: $3FF),
    (Address: $C60; Mask: $3; Value: $3),
    (Address: $C6C; Mask: $1; Value: $1),
    (Address: $58AC; Mask: $8000000; Value: $1),
    (Address: $78AC; Mask: $8000000; Value: $1),
    (Address: $C3C; Mask: $200; Value: $1),
    (Address: $2344; Mask: $80000000; Value: $1),
    (Address: $4490; Mask: $80000000; Value: $1),
    (Address: $12A0; Mask: $7000; Value: $7),
    (Address: $12A0; Mask: $8000; Value: $1),
    (Address: $12A0; Mask: $70000; Value: $3),
    (Address: $12A0; Mask: $80000; Value: $1),
    (Address: $32A0; Mask: $70000; Value: $3),
    (Address: $32A0; Mask: $80000; Value: $1),
    (Address: $700; Mask: $1000000; Value: $1),
    (Address: $700; Mask: $6000000; Value: $2),
    (Address: $20FC; Mask: $FFFF0000; Value: $3333));

  { rtw8852b_restore_nondbcc_path01. }
  IqkMacBbRestore: array[0..17] of TCalibrationRegister = (
    (Address: $20FC; Mask: $FFFF0000; Value: $303),
    (Address: $12B8; Mask: $40000000; Value: $0),
    (Address: $32B8; Mask: $40000000; Value: $0),
    (Address: $5864; Mask: $C0000000; Value: $0),
    (Address: $7864; Mask: $C0000000; Value: $0),
    (Address: $2008; Mask: $1FFFFFF; Value: $0),
    (Address: $C1C; Mask: $4; Value: $0),
    (Address: $700; Mask: $8000000; Value: $0),
    (Address: $C70; Mask: $1F; Value: $3),
    (Address: $C70; Mask: $3E0; Value: $3),
    (Address: $12A0; Mask: $FF000; Value: $0),
    (Address: $32A0; Mask: $FF000; Value: $0),
    (Address: $700; Mask: $7000000; Value: $0),
    (Address: $20FC; Mask: $FFFF0000; Value: $0),
    (Address: $58C8; Mask: $1000000; Value: $0),
    (Address: $78C8; Mask: $1000000; Value: $0),
    (Address: $C3C; Mask: $200; Value: $0),
    (Address: $2344; Mask: $80000000; Value: $0));

implementation

uses
  RealtekWireless.Phy;

procedure RunCalibrationSteps(Device: PRealtekDevice; const Steps: array of TCalibrationStep);
var
  Index: Integer;
begin
  for Index := 0 to High(Steps) do
    with Steps[Index] do
      case Kind of
        StepWriteRf:
          RfWrite(Device, Path, Address, Mask, Value);
        StepWriteMask:
          BbWriteMask32(Device, Address, Mask, Value);
        StepSet:
          BbWrite32(Device, Address, BbRead32(Device, Address) or Mask);
        StepClear:
          BbWrite32(Device, Address, BbRead32(Device, Address) and not Mask);
        StepDelay:
          WaitMicroseconds(Value);
      end;
end;

procedure RunCalibrationStepsIf(Device: PRealtekDevice; Condition: Boolean;
  const WhenTrue, WhenFalse: array of TCalibrationStep);
begin
  if Condition then
    RunCalibrationSteps(Device, WhenTrue)
  else
    RunCalibrationSteps(Device, WhenFalse);
end;

procedure WriteCalibrationRegisters(Device: PRealtekDevice; const Registers: array of TCalibrationRegister);
var
  Index: Integer;
begin
  for Index := 0 to High(Registers) do
    BbWriteMask32(Device, Registers[Index].Address, Registers[Index].Mask, Registers[Index].Value);
end;

end.
