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
  The TSSI register tables of the RTL8852B (rtw8852b_rfk_table.c: the
  TSSI system set-up per path and band, the initial power control, DC
  calibration, DAC gains, slopes and default alignments), walked by
  RunCalibrationSteps; and the thermal tracking's swing index deltas
  (rtw89_8852b_trk_cfg of rtw8852b_table.c, the same values as the
  TXPWR_TRK element of rtw8852b_fw-2.bin) for the TSSI thermal meter.
}
unit RealtekWireless.CalibrationTssiTables;

{$mode objfpc}

interface

uses
  RealtekWireless.CalibrationTables;

const
  { DELTA_SWINGIDX_SIZE. }
  DeltaSwingIndexSize = 30;

type
  TSwingDeltas = array[0..DeltaSwingIndexSize - 1] of ShortInt;

const
  { rtw8852b_tssi_sys_defs. }
  TssiSysSteps: array[0..16] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $12A8; Mask: $F; Value: $5),
    (Kind: StepWriteMask; Path: 0; Address: $32A8; Mask: $F; Value: $5),
    (Kind: StepWriteMask; Path: 0; Address: $12BC; Mask: $FFFF0; Value: $5555),
    (Kind: StepWriteMask; Path: 0; Address: $32BC; Mask: $FFFF0; Value: $5555),
    (Kind: StepWriteMask; Path: 0; Address: $300; Mask: $FF000000; Value: $16),
    (Kind: StepWriteMask; Path: 0; Address: $304; Mask: $FF; Value: $19),
    (Kind: StepWriteMask; Path: 0; Address: $314; Mask: $FFFF0000; Value: $2041),
    (Kind: StepWriteMask; Path: 0; Address: $318; Mask: $FFFFFFFF; Value: $2041),
    (Kind: StepWriteMask; Path: 0; Address: $318; Mask: $FFFFFFFF; Value: $20012041),
    (Kind: StepWriteMask; Path: 0; Address: $20; Mask: $6000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $24; Mask: $6000; Value: $3),
    (Kind: StepWriteMask; Path: 0; Address: $704; Mask: $FFFF0000; Value: $601E),
    (Kind: StepWriteMask; Path: 0; Address: $2704; Mask: $FFFF0000; Value: $601E),
    (Kind: StepWriteMask; Path: 0; Address: $700; Mask: $F0000000; Value: $4),
    (Kind: StepWriteMask; Path: 0; Address: $2700; Mask: $F0000000; Value: $4),
    (Kind: StepWriteMask; Path: 0; Address: $650; Mask: $3C000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $2650; Mask: $3C000000; Value: $0));

  { rtw8852b_tssi_sys_a_defs_2g. }
  TssiSysPathA2ghzSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $120C; Mask: $FF; Value: $33),
    (Kind: StepWriteMask; Path: 0; Address: $12C0; Mask: $FF00000; Value: $33),
    (Kind: StepWriteMask; Path: 0; Address: $58F8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $304; Mask: $FF00; Value: $1E));

  { rtw8852b_tssi_sys_a_defs_5g. }
  TssiSysPathA5ghzSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $120C; Mask: $FF; Value: $44),
    (Kind: StepWriteMask; Path: 0; Address: $12C0; Mask: $FF00000; Value: $44),
    (Kind: StepWriteMask; Path: 0; Address: $58F8; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $304; Mask: $FF00; Value: $1D));

  { rtw8852b_tssi_sys_b_defs_2g. }
  TssiSysPathB2ghzSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32C0; Mask: $FF00000; Value: $33),
    (Kind: StepWriteMask; Path: 0; Address: $320C; Mask: $FF; Value: $33),
    (Kind: StepWriteMask; Path: 0; Address: $78F8; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $304; Mask: $FF00; Value: $1E));

  { rtw8852b_tssi_sys_b_defs_5g. }
  TssiSysPathB5ghzSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $32C0; Mask: $FF00000; Value: $44),
    (Kind: StepWriteMask; Path: 0; Address: $320C; Mask: $FF; Value: $44),
    (Kind: StepWriteMask; Path: 0; Address: $78F8; Mask: $40000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $304; Mask: $FF00; Value: $1D));

  { rtw8852b_tssi_init_txpwr_defs_a. }
  TssiInitialPowerPathASteps: array[0..38] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $566C; Mask: $1000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5800; Mask: $FFFFFFFF; Value: $3F807F),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $7F; Value: $40),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $FFFFF00; Value: $40),
    (Kind: StepWriteMask; Path: 0; Address: $5810; Mask: $FFFFFFFF; Value: $59010000),
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $1FFFFFF; Value: $2D000),
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $F8000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5818; Mask: $FFFFFFFF; Value: $2C1800),
    (Kind: StepWriteMask; Path: 0; Address: $581C; Mask: $3FFFFFFF; Value: $1DC80280),
    (Kind: StepWriteMask; Path: 0; Address: $5820; Mask: $FFFFFFFF; Value: $2080),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $10000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5834; Mask: $3FFFFFFF; Value: $115F2),
    (Kind: StepWriteMask; Path: 0; Address: $5838; Mask: $7FFFFFFF; Value: $121),
    (Kind: StepWriteMask; Path: 0; Address: $5854; Mask: $3FFFFFFF; Value: $115F2),
    (Kind: StepWriteMask; Path: 0; Address: $5858; Mask: $7FFFFFFF; Value: $121),
    (Kind: StepWriteMask; Path: 0; Address: $5860; Mask: $80000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5864; Mask: $7FFFFFF; Value: $801FF),
    (Kind: StepWriteMask; Path: 0; Address: $5898; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $589C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58A4; Mask: $FF; Value: $16),
    (Kind: StepWriteMask; Path: 0; Address: $58B0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58B4; Mask: $7FFFFFFF; Value: $A002000),
    (Kind: StepWriteMask; Path: 0; Address: $58B8; Mask: $7FFFFFFF; Value: $7628),
    (Kind: StepWriteMask; Path: 0; Address: $58BC; Mask: $7FFFFFF; Value: $7A7807F),
    (Kind: StepWriteMask; Path: 0; Address: $58C0; Mask: $FFFE0000; Value: $3F),
    (Kind: StepWriteMask; Path: 0; Address: $58C4; Mask: $FFFFFFFF; Value: $3FFFF),
    (Kind: StepWriteMask; Path: 0; Address: $58C8; Mask: $FFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58C8; Mask: $F0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58CC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58D0; Mask: $7FFFFFF; Value: $2008101),
    (Kind: StepWriteMask; Path: 0; Address: $58D4; Mask: $FF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58D4; Mask: $3FE00; Value: $FF),
    (Kind: StepWriteMask; Path: 0; Address: $58D4; Mask: $7FC0000; Value: $100),
    (Kind: StepWriteMask; Path: 0; Address: $58D8; Mask: $FFFFFFFF; Value: $8008016C),
    (Kind: StepWriteMask; Path: 0; Address: $58DC; Mask: $1FFFF; Value: $807F),
    (Kind: StepWriteMask; Path: 0; Address: $58DC; Mask: $FFF00000; Value: $800),
    (Kind: StepWriteMask; Path: 0; Address: $58F0; Mask: $3FFFF; Value: $1FF),
    (Kind: StepWriteMask; Path: 0; Address: $58F4; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_init_txpwr_defs_b. }
  TssiInitialPowerPathBSteps: array[0..38] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $566C; Mask: $1000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7800; Mask: $FFFFFFFF; Value: $3F807F),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $7F; Value: $40),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $FFFFF00; Value: $40),
    (Kind: StepWriteMask; Path: 0; Address: $7810; Mask: $FFFFFFFF; Value: $59010000),
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $1FFFFFF; Value: $2D000),
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $F8000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7818; Mask: $FFFFFFFF; Value: $2C1800),
    (Kind: StepWriteMask; Path: 0; Address: $781C; Mask: $3FFFFFFF; Value: $1DC80280),
    (Kind: StepWriteMask; Path: 0; Address: $7820; Mask: $FFFFFFFF; Value: $2080),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $10000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $40000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7834; Mask: $3FFFFFFF; Value: $115F2),
    (Kind: StepWriteMask; Path: 0; Address: $7838; Mask: $7FFFFFFF; Value: $121),
    (Kind: StepWriteMask; Path: 0; Address: $7854; Mask: $3FFFFFFF; Value: $115F2),
    (Kind: StepWriteMask; Path: 0; Address: $7858; Mask: $7FFFFFFF; Value: $121),
    (Kind: StepWriteMask; Path: 0; Address: $7860; Mask: $80000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7864; Mask: $7FFFFFF; Value: $801FF),
    (Kind: StepWriteMask; Path: 0; Address: $7898; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $789C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78A4; Mask: $FF; Value: $16),
    (Kind: StepWriteMask; Path: 0; Address: $78B0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78B4; Mask: $7FFFFFFF; Value: $A002000),
    (Kind: StepWriteMask; Path: 0; Address: $78B8; Mask: $7FFFFFFF; Value: $7628),
    (Kind: StepWriteMask; Path: 0; Address: $78BC; Mask: $7FFFFFF; Value: $7A7807F),
    (Kind: StepWriteMask; Path: 0; Address: $78C0; Mask: $FFFE0000; Value: $3F),
    (Kind: StepWriteMask; Path: 0; Address: $78C4; Mask: $FFFFFFFF; Value: $3FFFF),
    (Kind: StepWriteMask; Path: 0; Address: $78C8; Mask: $FFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78C8; Mask: $F0000000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78CC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78D0; Mask: $7FFFFFF; Value: $2008101),
    (Kind: StepWriteMask; Path: 0; Address: $78D4; Mask: $FF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78D4; Mask: $3FE00; Value: $FF),
    (Kind: StepWriteMask; Path: 0; Address: $78D4; Mask: $7FC0000; Value: $100),
    (Kind: StepWriteMask; Path: 0; Address: $78D8; Mask: $FFFFFFFF; Value: $8008016C),
    (Kind: StepWriteMask; Path: 0; Address: $78DC; Mask: $1FFFF; Value: $807F),
    (Kind: StepWriteMask; Path: 0; Address: $78DC; Mask: $FFF00000; Value: $800),
    (Kind: StepWriteMask; Path: 0; Address: $78F0; Mask: $3FFFF; Value: $1FF),
    (Kind: StepWriteMask; Path: 0; Address: $78F4; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_init_txpwr_he_tb_defs_a. }
  TssiInitialPowerTriggerBasedPathASteps: array[0..1] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $58A0; Mask: $FFFFFFFF; Value: $FE),
    (Kind: StepWriteMask; Path: 0; Address: $58E4; Mask: $7F; Value: $1F));

  { rtw8852b_tssi_init_txpwr_he_tb_defs_b. }
  TssiInitialPowerTriggerBasedPathBSteps: array[0..1] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $78A0; Mask: $FFFFFFFF; Value: $FE),
    (Kind: StepWriteMask; Path: 0; Address: $78E4; Mask: $7F; Value: $1F));

  { rtw8852b_tssi_dck_defs_a. }
  TssiDcPathASteps: array[0..2] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $580C; Mask: $FFF0000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $3FF000; Value: $EF),
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $18000000; Value: $0));

  { rtw8852b_tssi_dck_defs_b. }
  TssiDcPathBSteps: array[0..2] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $780C; Mask: $FFF0000; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $3FF000; Value: $EF),
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $18000000; Value: $0));

  { rtw8852b_tssi_dac_gain_defs_a. }
  TssiDacGainPathASteps: array[0..51] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $58B0; Mask: $400; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $58B0; Mask: $FFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $58B0; Mask: $800; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5A00; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A04; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A08; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A0C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A10; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A14; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A18; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A1C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A20; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A24; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A28; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A2C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A30; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A34; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A38; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A3C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A40; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A44; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A48; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A4C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A50; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A54; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A58; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A5C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A60; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A64; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A68; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A6C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A70; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A74; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A78; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A7C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A80; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A84; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A88; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A8C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A90; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A94; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A98; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5A9C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AA0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AA4; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AA8; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AAC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AB0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AB4; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AB8; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5ABC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5AC0; Mask: $FFFFFFFF; Value: $0));

  { rtw8852b_tssi_dac_gain_defs_b. }
  TssiDacGainPathBSteps: array[0..50] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $78B0; Mask: $FFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $78B0; Mask: $800; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7A00; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A04; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A08; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A0C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A10; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A14; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A18; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A1C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A20; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A24; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A28; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A2C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A30; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A34; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A38; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A3C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A40; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A44; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A48; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A4C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A50; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A54; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A58; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A5C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A60; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A64; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A68; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A6C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A70; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A74; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A78; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A7C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A80; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A84; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A88; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A8C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A90; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A94; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A98; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7A9C; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AA0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AA4; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AA8; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AAC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AB0; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AB4; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AB8; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7ABC; Mask: $FFFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7AC0; Mask: $FFFFFFFF; Value: $0));

  { rtw8852b_tssi_slope_a_defs_2g. }
  TssiSlopePathA2ghzSteps: array[0..11] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5608; Mask: $7FFFFFF; Value: $801008),
    (Kind: StepWriteMask; Path: 0; Address: $560C; Mask: $7FFFFFF; Value: $201020),
    (Kind: StepWriteMask; Path: 0; Address: $5610; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $5614; Mask: $7FFFFFF; Value: $804008),
    (Kind: StepWriteMask; Path: 0; Address: $5618; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $561C; Mask: $1FF; Value: $8),
    (Kind: StepWriteMask; Path: 0; Address: $561C; Mask: $FFFF0000; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $5620; Mask: $FFFFFFFF; Value: $8081E28),
    (Kind: StepWriteMask; Path: 0; Address: $5624; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $5628; Mask: $FFFFFFFF; Value: $8081E28),
    (Kind: StepWriteMask; Path: 0; Address: $562C; Mask: $FFFF; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $581C; Mask: $100000; Value: $1));

  { rtw8852b_tssi_slope_a_defs_5g. }
  TssiSlopePathA5ghzSteps: array[0..11] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5608; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $560C; Mask: $7FFFFFF; Value: $201020),
    (Kind: StepWriteMask; Path: 0; Address: $5610; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $5614; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $5618; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $561C; Mask: $1FF; Value: $8),
    (Kind: StepWriteMask; Path: 0; Address: $561C; Mask: $FFFF0000; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $5620; Mask: $FFFFFFFF; Value: $8081E08),
    (Kind: StepWriteMask; Path: 0; Address: $5624; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $5628; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $562C; Mask: $FFFF; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $581C; Mask: $100000; Value: $1));

  { rtw8852b_tssi_slope_b_defs_2g. }
  TssiSlopePathB2ghzSteps: array[0..11] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7608; Mask: $7FFFFFF; Value: $801008),
    (Kind: StepWriteMask; Path: 0; Address: $760C; Mask: $7FFFFFF; Value: $201020),
    (Kind: StepWriteMask; Path: 0; Address: $7610; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $7614; Mask: $7FFFFFF; Value: $804008),
    (Kind: StepWriteMask; Path: 0; Address: $7618; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $761C; Mask: $1FF; Value: $8),
    (Kind: StepWriteMask; Path: 0; Address: $761C; Mask: $FFFF0000; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $7620; Mask: $FFFFFFFF; Value: $8081E28),
    (Kind: StepWriteMask; Path: 0; Address: $7624; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $7628; Mask: $FFFFFFFF; Value: $8081E28),
    (Kind: StepWriteMask; Path: 0; Address: $762C; Mask: $FFFF; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $781C; Mask: $100000; Value: $1));

  { rtw8852b_tssi_slope_b_defs_5g. }
  TssiSlopePathB5ghzSteps: array[0..11] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7608; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $760C; Mask: $7FFFFFF; Value: $201020),
    (Kind: StepWriteMask; Path: 0; Address: $7610; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $7614; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $7618; Mask: $7FFFFFF; Value: $201008),
    (Kind: StepWriteMask; Path: 0; Address: $761C; Mask: $1FF; Value: $8),
    (Kind: StepWriteMask; Path: 0; Address: $761C; Mask: $FFFF0000; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $7620; Mask: $FFFFFFFF; Value: $8081E08),
    (Kind: StepWriteMask; Path: 0; Address: $7624; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $7628; Mask: $FFFFFFFF; Value: $8080808),
    (Kind: StepWriteMask; Path: 0; Address: $762C; Mask: $FFFF; Value: $808),
    (Kind: StepWriteMask; Path: 0; Address: $781C; Mask: $100000; Value: $1));

  { rtw8852b_tssi_align_a_2g_all_defs. }
  TssiAlignmentPathA2ghzAllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1EF27AF),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $75),
    (Kind: StepWriteMask; Path: 0; Address: $5638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $17F13AE),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $6E),
    (Kind: StepWriteMask; Path: 0; Address: $5644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_a_2g_part_defs. }
  TssiAlignmentPathA2ghzPartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1EF27AF),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $75),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $17F13AE),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $6E));

  { rtw8852b_tssi_align_a_5g1_all_defs. }
  TssiAlignmentPathA5ghz1AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $16037E7),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $6F),
    (Kind: StepWriteMask; Path: 0; Address: $5638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_a_5g1_part_defs. }
  TssiAlignmentPathA5ghz1PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $16037E7),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $6F),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_align_a_5g2_all_defs. }
  TssiAlignmentPathA5ghz2AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1F053F1),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $70),
    (Kind: StepWriteMask; Path: 0; Address: $5638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_a_5g2_part_defs. }
  TssiAlignmentPathA5ghz2PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1F053F1),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $70),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_align_a_5g3_all_defs. }
  TssiAlignmentPathA5ghz3AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $5604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1C047EE),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $70),
    (Kind: StepWriteMask; Path: 0; Address: $5638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_a_5g3_part_defs. }
  TssiAlignmentPathA5ghz3PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5630; Mask: $3FFFFFFF; Value: $1C047EE),
    (Kind: StepWriteMask; Path: 0; Address: $5634; Mask: $3FFFFFFF; Value: $70),
    (Kind: StepWriteMask; Path: 0; Address: $563C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $5640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_align_b_2g_all_defs. }
  TssiAlignmentPathB2ghzAllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $1FF2BB5),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $78),
    (Kind: StepWriteMask; Path: 0; Address: $7638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $18F2BB0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $72),
    (Kind: StepWriteMask; Path: 0; Address: $7644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_b_2g_part_defs. }
  TssiAlignmentPathB2ghzPartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $1FF2BB5),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $78),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $18F2BB0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $72));

  { rtw8852b_tssi_align_b_5g1_all_defs. }
  TssiAlignmentPathB5ghz1AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $9003DA),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $7638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_b_5g1_part_defs. }
  TssiAlignmentPathB5ghz1PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $9003DA),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_align_b_5g2_all_defs. }
  TssiAlignmentPathB5ghz2AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $13027E6),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $7638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_b_5g2_part_defs. }
  TssiAlignmentPathB5ghz2PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $13027E6),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_align_b_5g3_all_defs. }
  TssiAlignmentPathB5ghz3AllSteps: array[0..8] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $80000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7600; Mask: $3FFFFFFF; Value: $3F2D2721),
    (Kind: StepWriteMask; Path: 0; Address: $7604; Mask: $3FFFFF; Value: $10101),
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $9003DA),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $7638; Mask: $FFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7644; Mask: $FFFFF; Value: $0));

  { rtw8852b_tssi_align_b_5g3_part_defs. }
  TssiAlignmentPathB5ghz3PartSteps: array[0..3] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7630; Mask: $3FFFFFFF; Value: $9003DA),
    (Kind: StepWriteMask; Path: 0; Address: $7634; Mask: $3FFFFFFF; Value: $69),
    (Kind: StepWriteMask; Path: 0; Address: $763C; Mask: $3FFFFFFF; Value: $0),
    (Kind: StepWriteMask; Path: 0; Address: $7640; Mask: $3FFFFFFF; Value: $0));

  { rtw8852b_tssi_slope_defs_a. }
  TssiSlopePathASteps: array[0..2] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $800; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $581C; Mask: $20000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $5814; Mask: $20000000; Value: $1));

  { rtw8852b_tssi_slope_defs_b. }
  TssiSlopePathBSteps: array[0..2] of TCalibrationStep = (
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $800; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $781C; Mask: $20000000; Value: $1),
    (Kind: StepWriteMask; Path: 0; Address: $7814; Mask: $20000000; Value: $1));

  { _txpwr_track_delta_swingidx_5ga_n. }
  SwingDelta5GhzPathANegative: array[0..2] of TSwingDeltas = (
    (0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2,
      2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4),
    (0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2,
      2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3),
    (0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2,
      2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3));

  { _txpwr_track_delta_swingidx_5ga_p. }
  SwingDelta5GhzPathAPositive: array[0..2] of TSwingDeltas = (
    (0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 3, 3, 3, 3, 4,
      4, 4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7),
    (0, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 4,
      5, 5, 5, 5, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8, 9),
    (0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 5,
      5, 5, 6, 6, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9));

  { _txpwr_track_delta_swingidx_5gb_n. }
  SwingDelta5GhzPathBNegative: array[0..2] of TSwingDeltas = (
    (0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4,
      4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 8),
    (0, 1, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4,
      5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 8, 8, 8, 8),
    (0, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4, 5, 5, 6, 6,
      6, 7, 7, 8, 8, 8, 9, 9, 10, 10, 10, 11, 11, 12, 12));

  { _txpwr_track_delta_swingidx_5gb_p. }
  SwingDelta5GhzPathBPositive: array[0..2] of TSwingDeltas = (
    (0, 1, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4,
      5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 8, 8, 8, 8),
    (0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4,
      4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 8),
    (0, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4,
      5, 5, 5, 5, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8, 9));

  { _txpwr_track_delta_swingidx_2ga_n. }
  SwingDelta2GhzPathANegative: TSwingDeltas =
    (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);

  { _txpwr_track_delta_swingidx_2ga_p. }
  SwingDelta2GhzPathAPositive: TSwingDeltas =
    (0, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 3,
      3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 5, 5, 5);

  { _txpwr_track_delta_swingidx_2gb_n. }
  SwingDelta2GhzPathBNegative: TSwingDeltas =
    (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1,
      -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -2, -2);

  { _txpwr_track_delta_swingidx_2gb_p. }
  SwingDelta2GhzPathBPositive: TSwingDeltas =
    (0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 3, 3, 3,
      3, 3, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 6, 6);

implementation

end.
