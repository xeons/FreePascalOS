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
  The RTL8852B's DC calibrations (rtw8852b_rfk.c): the RF's resistor
  calibration (RCK, _rck), the DAC calibration with the AFE set-up, the
  digital die's RCK and the ADC DC calibration (DACK: _dac_cal, _afe_init,
  _drck, _addck, _dack_s0/_dack_s1 and the backups of what they found),
  and the RX DC offset calibration (_rx_dck).
}
unit RealtekWireless.CalibrationDack;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw8852b_rck: both paths; the summary line. }
procedure CalibrateResistors(Device: PRealtekDevice);
{ rtw8852b_dack (_dac_cal). }
procedure CalibrateDac(Device: PRealtekDevice);
{ rtw8852b_rx_dck: the scheduler paused around _rx_dck. }
procedure CalibrateReceiveDc(Device: PRealtekDevice);

implementation

uses
  Debug.Output,
  RealtekWireless.Phy,
  RealtekWireless.Channel,
  RealtekWireless.CalibrationRegisters,
  RealtekWireless.CalibrationTables,
  RealtekWireless.CalibrationState;

const
  { ADDC_T_AVG. }
  AddcAverageCount = 100;

{ --- RCK ----------------------------------------------------------------------- }

{ _rck: the RC calibration code of Path. }
function CalibratePathResistor(Device: PRealtekDevice; Path: Integer; out Code: LongWord): Boolean;
var
  Reg5: LongWord;
begin
  Reg5 := RfRead(Device, Path, RfRsv1, RfRegisterMask);
  RfWrite(Device, Path, RfRsv1, RfRsv1Rst, 0);
  RfWrite(Device, Path, RfMod, RfModMask, RfModVRx);
  { RCK trigger. }
  RfWrite(Device, Path, RfRckc, RfRegisterMask, $00240);
  Result := PollRfNonZero(Device, Path, RfRcks, $8, 2, 30);
  Code := RfRead(Device, Path, RfRckc, RfRckcCa);
  RfWrite(Device, Path, RfRckc, RfRegisterMask, Code);
  RfWrite(Device, Path, RfRsv1, RfRegisterMask, Reg5);
end;

procedure CalibrateResistors(Device: PRealtekDevice);
var
  Path: Integer;
  Code: LongWord;
  Done: Boolean;
begin
  Say(Device, 'calibration: RCK');
  for Path := PathA to PathB do
  begin
    Done := CalibratePathResistor(Device, Path, Code);
    DebugWrite(' path ');
    DebugWrite(PathLetter(Path));
    DebugWrite(' 0x');
    DebugWriteHex(Code, 2);
    if not Done then
      DebugWrite(' (timeout)');
  end;
  SayEnd;
end;

{ --- DACK ---------------------------------------------------------------------- }

procedure InitializeAfe(Device: PRealtekDevice);
begin
  Write32(Device, RegPhyregSet, $F);
  RunCalibrationSteps(Device, AfeInitSteps);
end;

{ _drck: the digital die's RC calibration. }
procedure CalibrateDigitalResistor(Device: PRealtekDevice);
var
  Code: LongWord;
begin
  BbWriteMask32(Device, RegDrckV1, BitDrckV1Kick, 1);
  { A timeout is only logged by rtw89. }
  PollBbNonZero(Device, RegDrckRs, BitDrckRsDone, 1, 10000);
  BbWriteMask32(Device, RegDrckV1, BitDrckV1Kick, 0);
  BbWriteMask32(Device, RegDrckFh, BitDrckLat, 1);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegDrckFh, BitDrckLat, 0);
  Code := BbReadMask32(Device, RegDrckRs, BitDrckRsLps);
  BbWriteMask32(Device, RegDrckV1, BitDrckV1Sel, 0);
  BbWriteMask32(Device, RegDrckV1, BitDrckV1Cv, Code);
end;

procedure BackupAddck(Device: PRealtekDevice; var Dack: TDackInfo);
begin
  BbWriteMask32(Device, RegAddck0, BitAddck0, 0);
  Dack.AddckValues[0, 0] := BbReadMask32(Device, RegAddckr0, BitAddckr0A0);
  Dack.AddckValues[0, 1] := BbReadMask32(Device, RegAddckr0, BitAddckr0A1);
  BbWriteMask32(Device, RegAddck1, BitAddck1, 0);
  Dack.AddckValues[1, 0] := BbReadMask32(Device, RegAddckr1, BitAddckr1A0);
  Dack.AddckValues[1, 1] := BbReadMask32(Device, RegAddckr1, BitAddckr1A1);
end;

procedure ReloadAddck(Device: PRealtekDevice; const Dack: TDackInfo);
begin
  { S0. }
  BbWriteMask32(Device, RegAddck0d, BitAddck0dVal, Dack.AddckValues[0, 0]);
  BbWriteMask32(Device, RegAddck0, BitAddck0Val, Dack.AddckValues[0, 1] shr 6);
  BbWriteMask32(Device, RegAddck0d, BitAddck0dVal2, Dack.AddckValues[0, 1] and $3F);
  BbWriteMask32(Device, RegAddck0, BitAddck0Man, 3);
  { S1. }
  BbWriteMask32(Device, RegAddck1d, BitAddck1dVal, Dack.AddckValues[1, 0]);
  BbWriteMask32(Device, RegAddck1, BitAddck0Val, Dack.AddckValues[1, 1] shr 6);
  BbWriteMask32(Device, RegAddck1d, BitAddck1dVal2, Dack.AddckValues[1, 1] and $3F);
  BbWriteMask32(Device, RegAddck1, BitAddck1Man, 3);
end;

procedure BackupDackPath0(Device: PRealtekDevice; var Dack: TDackInfo);
var
  Index: Integer;
begin
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 1);
  for Index := 0 to DackMsbkCount - 1 do
  begin
    BbWriteMask32(Device, RegDcof0, BitDcof0V, Index);
    Dack.MsbkValues[0, 0, Index] := BbReadMask32(Device, RegDackS0p2, BitDackS0m0);
    BbWriteMask32(Device, RegDcof8, BitDcof8V, Index);
    Dack.MsbkValues[0, 1, Index] := BbReadMask32(Device, RegDackS0p3, BitDackS0m1);
  end;
  Dack.BiaskValues[0, 0] := BbReadMask32(Device, RegDackBias00, BitDackBias00);
  Dack.BiaskValues[0, 1] := BbReadMask32(Device, RegDackBias01, BitDackBias01);
  Dack.DadckValues[0, 0] := BbReadMask32(Device, RegDackDadck00, BitDackDadck00);
  Dack.DadckValues[0, 1] := BbReadMask32(Device, RegDackDadck01, BitDackDadck01);
end;

procedure BackupDackPath1(Device: PRealtekDevice; var Dack: TDackInfo);
var
  Index: Integer;
begin
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 1);
  for Index := 0 to DackMsbkCount - 1 do
  begin
    BbWriteMask32(Device, RegDack10, BitDack10, Index);
    Dack.MsbkValues[1, 0, Index] := BbReadMask32(Device, RegDack10s, BitDack10s);
    BbWriteMask32(Device, RegDack11, BitDack11, Index);
    Dack.MsbkValues[1, 1, Index] := BbReadMask32(Device, RegDack11s, BitDack11s);
  end;
  Dack.BiaskValues[1, 0] := BbReadMask32(Device, RegDackBias10, BitDackBias10);
  Dack.BiaskValues[1, 1] := BbReadMask32(Device, RegDackBias11, BitDackBias11);
  Dack.DadckValues[1, 0] := BbReadMask32(Device, RegDackDadck10, BitDackDadck10);
  Dack.DadckValues[1, 1] := BbReadMask32(Device, RegDackDadck11, BitDackDadck11);
end;

{ _check_addc: the ADC's DC level sampled ADDC_T_AVG times (rtw89 only
  logs the average). }
procedure CheckAddc(Device: PRealtekDevice; Path: Integer);
var
  Index: Integer;
begin
  RunCalibrationStepsIf(Device, Path = PathA, CheckAddcPathASteps, CheckAddcPathBSteps);
  for Index := 1 to AddcAverageCount do
    BbReadMask32(Device, RegDbg32D, MaskDword);
end;

{ _addck: the ADC DC calibration of both paths. }
procedure CalibrateAdcDc(Device: PRealtekDevice; var Dack: TDackInfo);
begin
  { S0. }
  BbWriteMask32(Device, RegAddck0, BitAddck0Man, 0);
  BbWriteMask32(Device, RegPath1SamplDlyTV1, $30, 0);
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 1);
  BbWriteMask32(Device, RegAnapar, BitAnaparAdcclk, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparFltrst, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparFltrst, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $F);
  BbWriteMask32(Device, RegAnapar, BitAnaparEn, 0);
  BbWriteMask32(Device, RegPath0SamplDlyTV1, $2, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $3);
  CheckAddc(Device, PathA);
  BbWriteMask32(Device, RegAddck0, BitAddck0Trg, 1);
  BbWriteMask32(Device, RegAddck0, BitAddck0Trg, 0);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAddck0, BitAddck0, 1);
  if not PollBbNonZero(Device, RegAddckr0, $1, 1, 10000) then
    Dack.AddckTimeout[0] := True;
  CheckAddc(Device, PathA);
  BbWriteMask32(Device, RegPath0SamplDlyTV1, $2, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparEn, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $C);
  BbWriteMask32(Device, RegAnapar, BitAnaparAdcclk, 1);
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 0);

  { S1. }
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 1);
  BbWriteMask32(Device, RegAnapar, BitAnaparAdcclk, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparFltrst, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparFltrst, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $F);
  BbWriteMask32(Device, RegAnapar, BitAnaparEn, 0);
  BbWriteMask32(Device, RegPath1SamplDlyTV1, $2, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $3);
  CheckAddc(Device, PathB);
  BbWriteMask32(Device, RegAddck1, BitAddck1Trg, 1);
  BbWriteMask32(Device, RegAddck1, BitAddck1Trg, 0);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegAddck1, BitAddck1, 1);
  if not PollBbNonZero(Device, RegAddckr1, $1, 1, 10000) then
    Dack.AddckTimeout[1] := True;
  CheckAddc(Device, PathB);
  BbWriteMask32(Device, RegPath1SamplDlyTV1, $2, 0);
  BbWriteMask32(Device, RegAnapar, BitAnaparEn, 1);
  BbWriteMask32(Device, RegAnaparPw15, BitAnaparPw15H, $C);
  BbWriteMask32(Device, RegAnapar, BitAnaparAdcclk, 1);
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 0);
end;

{ _check_dadc. }
procedure CheckDadc(Device: PRealtekDevice; Path: Integer);
begin
  RunCalibrationStepsIf(Device, Path = PathA, CheckDadcEnablePathASteps, CheckDadcEnablePathBSteps);
  CheckAddc(Device, Path);
  RunCalibrationStepsIf(Device, Path = PathA, CheckDadcDisablePathASteps, CheckDadcDisablePathBSteps);
end;

{ _dack_s0_check_done: both halves done (part 1: MSBK, else DADCK). }
function DackPath0Done(Device: PRealtekDevice; Part1: Boolean): Boolean;
begin
  if Part1 then
    Result := (BbReadMask32(Device, RegDackS0p0, BitDackS0p0Ok) <> 0) and
      (BbReadMask32(Device, RegDackS0p1, BitDackS0p1Ok) <> 0)
  else
    Result := (BbReadMask32(Device, RegDackS0p2, BitDackS0p2Ok) <> 0) and
      (BbReadMask32(Device, RegDackS0p3, BitDackS0p3Ok) <> 0);
end;

{ _dack_s1_check_done: either half done (as rtw89 has it). }
function DackPath1Done(Device: PRealtekDevice; Part1: Boolean): Boolean;
begin
  if Part1 then
    Result := not ((BbReadMask32(Device, RegDackS1p0, BitDackS1p0Ok) = 0) and
      (BbReadMask32(Device, RegDackS1p1, BitDackS1p1Ok) = 0))
  else
    Result := not ((BbReadMask32(Device, RegDack10s, BitDackS1p2Ok) = 0) and
      (BbReadMask32(Device, RegDack11s, BitDackS1p3Ok) = 0));
end;

{ read_poll_timeout_atomic(..., 1 us, 10000 us) on a check-done. }
function WaitDackDone(Device: PRealtekDevice; Path: Integer; Part1: Boolean): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if Path = PathA then
      Result := DackPath0Done(Device, Part1)
    else
      Result := DackPath1Done(Device, Part1);
    if Result then
      Exit;
    WaitMicroseconds(1);
    Inc(Waited);
  until Waited > 10000;
  if Path = PathA then
    Result := DackPath0Done(Device, Part1)
  else
    Result := DackPath1Done(Device, Part1);
end;

procedure CalibrateDacPath0(Device: PRealtekDevice; var Dack: TDackInfo);
begin
  RunCalibrationSteps(Device, DackPath0Part1Steps);
  if not WaitDackDone(Device, PathA, True) then
    Dack.MsbkTimeout[0] := True;
  RunCalibrationSteps(Device, DackPath0Part2Steps);
  if not WaitDackDone(Device, PathA, False) then
    Dack.DadckTimeout[0] := True;
  RunCalibrationSteps(Device, DackPath0Part3Steps);
  BackupDackPath0(Device, Dack);
  BbWriteMask32(Device, RegP0Nrbw, BitP0NrbwDbg, 0);
end;

procedure CalibrateDacPath1(Device: PRealtekDevice; var Dack: TDackInfo);
begin
  RunCalibrationSteps(Device, DackPath1Part1Steps);
  if not WaitDackDone(Device, PathB, True) then
    Dack.MsbkTimeout[1] := True;
  RunCalibrationSteps(Device, DackPath1Part2Steps);
  if not WaitDackDone(Device, PathB, False) then
    Dack.DadckTimeout[1] := True;
  RunCalibrationSteps(Device, DackPath1Part3Steps);
  CheckDadc(Device, PathB);
  BackupDackPath1(Device, Dack);
  BbWriteMask32(Device, RegP1Dbgmod, BitP1DbgmodOn, 0);
end;

procedure SayDackTimeouts(const Dack: TDackInfo);
var
  Path: Integer;
begin
  for Path := 0 to CalibrationPathCount - 1 do
  begin
    if Dack.AddckTimeout[Path] then
    begin
      DebugWrite(', ADDCK timeout on path ');
      DebugWrite(PathLetter(Path));
    end;
    if Dack.MsbkTimeout[Path] then
    begin
      DebugWrite(', MSBK timeout on path ');
      DebugWrite(PathLetter(Path));
    end;
    if Dack.DadckTimeout[Path] then
    begin
      DebugWrite(', DADCK timeout on path ');
      DebugWrite(PathLetter(Path));
    end;
  end;
end;

procedure CalibrateDac(Device: PRealtekDevice);
var
  State: PCalibrationState;
  ModeA, ModeB: LongWord;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  State^.Dack.Done := False;
  ModeA := RfRead(Device, PathA, RfMod, RfRegisterMask);
  ModeB := RfRead(Device, PathB, RfMod, RfRegisterMask);
  InitializeAfe(Device);
  CalibrateDigitalResistor(Device);

  RfWrite(Device, PathA, RfRsv1, RfRsv1Rst, 0);
  RfWrite(Device, PathB, RfRsv1, RfRsv1Rst, 0);
  RfWrite(Device, PathA, RfMod, RfRegisterMask, $337E1);
  RfWrite(Device, PathB, RfMod, RfRegisterMask, $337E1);
  CalibrateAdcDc(Device, State^.Dack);
  BackupAddck(Device, State^.Dack);
  ReloadAddck(Device, State^.Dack);

  RfWrite(Device, PathA, RfModopt, RfRegisterMask, 0);
  RfWrite(Device, PathB, RfModopt, RfRegisterMask, 0);
  CalibrateDacPath0(Device, State^.Dack);
  CalibrateDacPath1(Device, State^.Dack);
  State^.Dack.Done := True;

  RfWrite(Device, PathA, RfMod, RfRegisterMask, ModeA);
  RfWrite(Device, PathB, RfMod, RfRegisterMask, ModeB);
  RfWrite(Device, PathA, RfRsv1, RfRsv1Rst, 1);
  RfWrite(Device, PathB, RfRsv1, RfRsv1Rst, 1);
  Inc(State^.Dack.Count);

  Say(Device, 'calibration: DACK done (ADC DC 0x');
  DebugWriteHex(State^.Dack.AddckValues[0, 0], 3);
  DebugWrite('/0x');
  DebugWriteHex(State^.Dack.AddckValues[0, 1], 3);
  DebugWrite(' 0x');
  DebugWriteHex(State^.Dack.AddckValues[1, 0], 3);
  DebugWrite('/0x');
  DebugWriteHex(State^.Dack.AddckValues[1, 1], 3);
  DebugWrite(')');
  SayDackTimeouts(State^.Dack);
  SayEnd;
end;

{ --- RX DCK -------------------------------------------------------------------- }

procedure CalibrateReceiveDc(Device: PRealtekDevice);
var
  State: PCalibrationState;
  Enables: Word;
  Path: Integer;
  Reg5, FineTune: LongWord;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  Enables := StopScheduledTransmit(Device);
  WaitReceiveMode(Device);

  { _rx_dck. }
  for Path := PathA to PathB do
  begin
    Reg5 := RfRead(Device, Path, RfRsv1, RfRegisterMask);
    FineTune := RfRead(Device, Path, RfDck, RfDckFine);
    if State^.TssiMode[Path] then
      BbWriteMask32(Device, RegP0TssiTrk + (LongWord(Path) shl 13), BitP0TssiTrkEn, 1);
    RfWrite(Device, Path, RfRsv1, RfRsv1Rst, 0);
    RfWrite(Device, Path, RfDck, RfDckFine, 0);
    RfWrite(Device, Path, RfMod, RfModMask, RfModVRx);
    RunReceiveDcCalibration(Device, Path);
    RfWrite(Device, Path, RfDck, RfDckFine, FineTune);
    RfWrite(Device, Path, RfRsv1, RfRegisterMask, Reg5);
    if State^.TssiMode[Path] then
      BbWriteMask32(Device, RegP0TssiTrk + (LongWord(Path) shl 13), BitP0TssiTrkEn, 0);
  end;

  ResumeScheduledTransmit(Device, Enables);
  SayLine(Device, 'calibration: RX DCK done');
end;

end.
