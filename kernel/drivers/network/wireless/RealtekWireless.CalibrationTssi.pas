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
  The RTL8852B's transmit power control by its own power detector
  (TSSI of rtw8852b_rfk.c): per path the TSSI system set-up, initial
  power control, DC calibration, the thermal meter's offset table, DAC
  gains, slopes and the default alignment; the alignment measured with
  test packets of the BB's packet generator (_tssi_alimentk, kept per
  channel and per band so a later channel or scan reloads it); then
  TSSI tracking on with the efuse's offsets (_tssi_set_efuse_to_de).
  Also the cheaper set-up when the band changes during a scan
  (rtw8852b_tssi_scan) and the defaults at a scan's start and end
  (rtw8852b_tssi_default_txagc).
}
unit RealtekWireless.CalibrationTssi;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw8852b_tssi: HardwareTransmit measures the alignments with test
  packets (hwtx_en). }
procedure CalibrateTssi(Device: PRealtekDevice; HardwareTransmit: Boolean);
{ rtw8852b_tssi_scan for Device^.Channel. }
procedure ScanTssi(Device: PRealtekDevice);
{ rtw8852b_tssi_default_txagc: Enable (a scan starts) runs the TSSI set-up
  if it is off; else (a scan ended) the offsets and alignments go back. }
procedure SetTssiDefaults(Device: PRealtekDevice; Enable: Boolean);

implementation

uses
  Debug.Output,
  RealtekWireless.ChannelPlan,
  RealtekWireless.Phy,
  RealtekWireless.Channel,
  RealtekWireless.CalibrationRegisters,
  RealtekWireless.CalibrationTables,
  RealtekWireless.CalibrationTssiTables,
  RealtekWireless.CalibrationTestTransmit,
  RealtekWireless.CalibrationState;

const
  { _TSSI_DE_MASK. }
  TssiDeMask = $3FF000;
  TssiExtraGroupBit = $80000000;

  TssiTrigger: array[0..1] of LongWord = ($5820, $7820);
  TssiCwReport: array[0..1] of LongWord = ($1C18, $3C18);
  TssiCwDefaultAddress: array[0..1, 0..3] of LongWord = (
    ($5634, $5630, $5630, $5630),
    ($7634, $7630, $7630, $7630));
  TssiCwDefaultMask: array[0..3] of LongWord = ($000003FF, $3FF00000, $000FFC00, $000003FF);
  TssiDeCckLong: array[0..1] of LongWord = ($5858, $7858);
  TssiDeCckShort: array[0..1] of LongWord = ($5860, $7860);
  TssiDeMcs20m: array[0..1] of LongWord = ($5838, $7838);
  TssiDeMcs40m: array[0..1] of LongWord = ($5840, $7840);
  TssiDeMcs80m: array[0..1] of LongWord = ($5848, $7848);
  TssiDeMcs80m80m: array[0..1] of LongWord = ($5850, $7850);
  TssiDeMcs5m: array[0..1] of LongWord = ($5828, $7828);
  TssiDeMcs10m: array[0..1] of LongWord = ($5830, $7830);

  AlignmentBbRegisters: array[0..7] of LongWord = ($5820, $7820, $4978, $58E4, $78E4, $49C0, $0D18, $0D80);
  { power_2g and power_5g of _tssi_alimentk (the same values). }
  AlignmentPower: array[0..1] of SmallInt = (48, 20);
  CwReportRetries = 100;

type
  TAlignmentOutcome = (AlignmentSkipped, AlignmentReloaded, AlignmentMeasured, AlignmentFailed);

{ --- Set-up per path -------------------------------------------------------- }

{ _tssi_rf_setting. }
procedure SetTssiRf(Device: PRealtekDevice; Path: Integer);
begin
  if Device^.Channel.Band = RealtekBand2Ghz then
    RfWrite(Device, Path, RfTxpow, RfTxpowTxg, 1)
  else
    RfWrite(Device, Path, RfTxpow, RfTxpowTxa, 1);
end;

{ _tssi_set_sys. }
procedure SetTssiSystem(Device: PRealtekDevice; Path: Integer);
var
  TwoGhz: Boolean;
begin
  TwoGhz := Device^.Channel.Band = RealtekBand2Ghz;
  RunCalibrationSteps(Device, TssiSysSteps);
  if Path = PathA then
    RunCalibrationStepsIf(Device, TwoGhz, TssiSysPathA2ghzSteps, TssiSysPathA5ghzSteps)
  else
    RunCalibrationStepsIf(Device, TwoGhz, TssiSysPathB2ghzSteps, TssiSysPathB5ghzSteps);
end;

{ The swing index deltas of the channel's subband (rtw89's switch: the
  2 GHz ones for any other subband). }
procedure SelectSwingDeltas(Subband: Byte; Path: Integer; out Up, Down: TSwingDeltas);
var
  Row: Integer;
begin
  case Subband of
    Subband5GhzBand1: Row := 0;
    Subband5GhzBand3: Row := 1;
    Subband5GhzBand4: Row := 2;
  else
    Row := -1;
  end;
  if Path = PathA then
  begin
    if Row < 0 then
    begin
      Up := SwingDelta2GhzPathAPositive;
      Down := SwingDelta2GhzPathANegative;
    end
    else
    begin
      Up := SwingDelta5GhzPathAPositive[Row];
      Down := SwingDelta5GhzPathANegative[Row];
    end;
  end
  else
  begin
    if Row < 0 then
    begin
      Up := SwingDelta2GhzPathBPositive;
      Down := SwingDelta2GhzPathBNegative;
    end
    else
    begin
      Up := SwingDelta5GhzPathBPositive[Row];
      Down := SwingDelta5GhzPathBNegative[Row];
    end;
  end;
end;

{ _tssi_set_tmeter_tbl: the thermal meter's reference (the efuse's
  thermal value) and its 64 offsets, 32 below and 32 above. }
procedure SetThermalMeterTable(Device: PRealtekDevice; Path: Integer);
var
  Up, Down: TSwingDeltas;
  Offsets: array[0..63] of ShortInt;
  Thermal: Byte;
  Index, Slot: Integer;
  Value: LongWord;
  Meter, MeterDisable, MeterTrack, MeterValue, ControlRegister, ControlValue, ControlReady, Table: LongWord;
begin
  SelectSwingDeltas(Device^.Channel.Subband, Path, Up, Down);
  Thermal := Device^.Efuse.Thermal[Path];
  if Path = PathA then
  begin
    Meter := RegP0Tmeter;
    MeterDisable := BitP0TmeterDis;
    MeterTrack := BitP0TmeterTrk;
    MeterValue := BitP0Tmeter;
    ControlRegister := RegP0Rfctm;
    ControlValue := BitP0RfctmVal;
    ControlReady := RegP0RfctmRdy;
    Table := RegP0TssiBase;
  end
  else
  begin
    Meter := RegP1Tmeter;
    MeterDisable := BitP1TmeterDis;
    MeterTrack := BitP1TmeterTrk;
    MeterValue := BitP1Tmeter;
    ControlRegister := RegP1Rfctm;
    ControlValue := BitP1RfctmVal;
    ControlReady := RegP1RfctmRdy;
    Table := RegTssiThof;
  end;

  BbWriteMask32(Device, Meter, MeterDisable, 0);
  BbWriteMask32(Device, Meter, MeterTrack, 1);
  if Thermal = $FF then
  begin
    BbWriteMask32(Device, Meter, MeterValue, 32);
    BbWriteMask32(Device, ControlRegister, ControlValue, 32);
    Index := 0;
    while Index < 64 do
    begin
      BbWrite32(Device, Table + LongWord(Index), 0);
      Inc(Index, 4);
    end;
  end
  else
  begin
    BbWriteMask32(Device, Meter, MeterValue, Thermal);
    BbWriteMask32(Device, ControlRegister, ControlValue, Thermal);
    Index := 0;
    for Slot := 0 to 31 do
      if Index < DeltaSwingIndexSize then
      begin
        Offsets[Slot] := -Down[Index];
        Inc(Index);
      end
      else
        Offsets[Slot] := -Down[DeltaSwingIndexSize - 1];
    Index := 1;
    for Slot := 63 downto 32 do
      if Index < DeltaSwingIndexSize then
      begin
        Offsets[Slot] := Up[Index];
        Inc(Index);
      end
      else
        Offsets[Slot] := Up[DeltaSwingIndexSize - 1];
    Index := 0;
    while Index < 64 do
    begin
      Value := LongWord(Byte(Offsets[Index])) or (LongWord(Byte(Offsets[Index + 1])) shl 8) or
        (LongWord(Byte(Offsets[Index + 2])) shl 16) or (LongWord(Byte(Offsets[Index + 3])) shl 24);
      BbWrite32(Device, Table + LongWord(Index), Value);
      Inc(Index, 4);
    end;
  end;
  BbWriteMask32(Device, ControlRegister, ControlReady, 1);
  BbWriteMask32(Device, ControlRegister, ControlReady, 0);
end;

{ _tssi_alignment_default: the default alignment of the channel's
  range (all: every power level, else a part). }
procedure SetDefaultAlignment(Device: PRealtekDevice; Path: Integer; All: Boolean);
var
  Channel: Byte;
  TwoGhz: Boolean;
begin
  Channel := Device^.Channel.Channel;
  if Path = PathA then
    TwoGhz := Device^.Channel.Band = RealtekBand2Ghz
  else
    TwoGhz := (Channel >= 1) and (Channel <= 14);
  if Path = PathA then
  begin
    if TwoGhz then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathA2ghzAllSteps, TssiAlignmentPathA2ghzPartSteps)
    else if (Channel >= 36) and (Channel <= 64) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathA5ghz1AllSteps, TssiAlignmentPathA5ghz1PartSteps)
    else if (Channel >= 100) and (Channel <= 144) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathA5ghz2AllSteps, TssiAlignmentPathA5ghz2PartSteps)
    else if (Channel >= 149) and (Channel <= 177) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathA5ghz3AllSteps, TssiAlignmentPathA5ghz3PartSteps);
  end
  else
  begin
    if TwoGhz then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathB2ghzAllSteps, TssiAlignmentPathB2ghzPartSteps)
    else if (Channel >= 36) and (Channel <= 64) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathB5ghz1AllSteps, TssiAlignmentPathB5ghz1PartSteps)
    else if (Channel >= 100) and (Channel <= 144) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathB5ghz2AllSteps, TssiAlignmentPathB5ghz2PartSteps)
    else if (Channel >= 149) and (Channel <= 177) then
      RunCalibrationStepsIf(Device, All, TssiAlignmentPathB5ghz3AllSteps, TssiAlignmentPathB5ghz3PartSteps);
  end;
end;

{ --- On and off --------------------------------------------------------------- }

{ _tssi_enable. }
procedure EnableTssi(Device: PRealtekDevice; State: PCalibrationState);
begin
  { Path A: _tssi_set_tssi_track, _tssi_set_txagc_offset_mv_avg, ... }
  BbWriteMask32(Device, RegP0Tssic, BitP0TssicBypass, 0);
  BbWriteMask32(Device, RegP0TssiMvAvg, BitP0TssiMvMix, $010);
  BbWriteMask32(Device, RegP0TssiMvAvg, BitP0TssiMvClr, 0);
  BbWriteMask32(Device, RegP0TssiAvg, BitP0TssiEn, 0);
  BbWriteMask32(Device, RegP0TssiAvg, BitP0TssiEn, 1);
  RfWrite(Device, PathA, RfTxgaV1, RfTxgaV1TrkEn, 1);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiRfc, 3);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOft, $C0);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOftEn, 0);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOftEn, 1);
  State^.TssiMode[PathA] := True;
  { Path B. }
  BbWriteMask32(Device, RegP1Tssic, BitP1TssicBypass, 0);
  BbWriteMask32(Device, RegP1TssiMvAvg, BitP1RfctmDel, $010);
  BbWriteMask32(Device, RegP1TssiMvAvg, BitP1TssiMvClr, 0);
  BbWriteMask32(Device, RegP1TssiAvg, BitP1TssiEn, 0);
  BbWriteMask32(Device, RegP1TssiAvg, BitP1TssiEn, 1);
  RfWrite(Device, PathB, RfTxgaV1, RfTxgaV1TrkEn, 1);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiRfc, 3);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOft, $C0);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOftEn, 0);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOftEn, 1);
  State^.TssiMode[PathB] := True;
end;

{ _tssi_disable. }
procedure DisableTssi(Device: PRealtekDevice; State: PCalibrationState);
begin
  BbWriteMask32(Device, RegP0TssiAvg, BitP0TssiEn, 0);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiRfc, 1);
  BbWriteMask32(Device, RegP0TssiMvAvg, BitP0TssiMvClr, 1);
  BbWriteMask32(Device, RegP1TssiAvg, BitP1TssiEn, 0);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiRfc, 1);
  BbWriteMask32(Device, RegP1TssiMvAvg, BitP1TssiMvClr, 1);
  State^.TssiMode[PathA] := False;
  State^.TssiMode[PathB] := False;
end;

{ --- The efuse's offsets ------------------------------------------------------ }

function CckGroup(Channel: Byte): Integer;
begin
  case Channel of
    1..2: Result := 0;
    3..5: Result := 1;
    6..8: Result := 2;
    9..11: Result := 3;
    12..13: Result := 4;
    14: Result := 5;
  else
    Result := 0;
  end;
end;

{ _tssi_get_ofdm_group: the group, or TssiExtraGroupBit with the lower
  of the two groups to average. }
function OfdmGroup(Channel: Byte): LongWord;
begin
  case Channel of
    1..2: Result := 0;
    3..5: Result := 1;
    6..8: Result := 2;
    9..11: Result := 3;
    12..14: Result := 4;
    36..40: Result := 5;
    41..43: Result := TssiExtraGroupBit or 5;
    44..48: Result := 6;
    49..51: Result := TssiExtraGroupBit or 6;
    52..56: Result := 7;
    57..59: Result := TssiExtraGroupBit or 7;
    60..64: Result := 8;
    100..104: Result := 9;
    105..107: Result := TssiExtraGroupBit or 9;
    108..112: Result := 10;
    113..115: Result := TssiExtraGroupBit or 10;
    116..120: Result := 11;
    121..123: Result := TssiExtraGroupBit or 11;
    124..128: Result := 12;
    129..131: Result := TssiExtraGroupBit or 12;
    132..136: Result := 13;
    137..139: Result := TssiExtraGroupBit or 13;
    140..144: Result := 14;
    149..153: Result := 15;
    154..156: Result := TssiExtraGroupBit or 15;
    157..161: Result := 16;
    162..164: Result := TssiExtraGroupBit or 16;
    165..169: Result := 17;
    170..172: Result := TssiExtraGroupBit or 17;
    173..177: Result := 18;
  else
    Result := 0;
  end;
end;

function TrimGroup(Channel: Byte): Integer;
begin
  case Channel of
    1..8: Result := 0;
    9..14: Result := 1;
    36..48: Result := 2;
    52..64: Result := 3;
    100..112: Result := 4;
    116..128: Result := 5;
    132..144: Result := 6;
    149..177: Result := 7;
  else
    Result := 0;
  end;
end;

{ _tssi_get_ofdm_de. }
function OfdmOffset(Device: PRealtekDevice; Path: Integer): ShortInt;
var
  Group, First: LongWord;
begin
  Group := OfdmGroup(Device^.Channel.Channel);
  if (Group and TssiExtraGroupBit) <> 0 then
  begin
    First := Group and not TssiExtraGroupBit;
    Result := ShortInt((LongInt(Device^.Efuse.TssiMcs[Path, First]) +
      LongInt(Device^.Efuse.TssiMcs[Path, First + 1])) div 2);
  end
  else
    Result := Device^.Efuse.TssiMcs[Path, Group];
end;

{ _tssi_get_ofdm_trim_de (the trim groups have no in-between ones). }
function TrimOffset(Device: PRealtekDevice; Path: Integer): ShortInt;
begin
  Result := Device^.Efuse.TssiTrim[Path, TrimGroup(Device^.Channel.Channel)];
end;

{ _tssi_set_efuse_to_de. }
procedure SetEfuseOffsets(Device: PRealtekDevice);
var
  Path: Integer;
  Value: LongInt;
begin
  for Path := PathA to PathB do
  begin
    Value := LongInt(Device^.Efuse.TssiCck[Path, CckGroup(Device^.Channel.Channel)]) + TrimOffset(Device, Path);
    BbWriteMask32(Device, TssiDeCckLong[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeCckShort[Path], TssiDeMask, LongWord(Value));

    Value := LongInt(OfdmOffset(Device, Path)) + TrimOffset(Device, Path);
    BbWriteMask32(Device, TssiDeMcs20m[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeMcs40m[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeMcs80m[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeMcs80m80m[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeMcs5m[Path], TssiDeMask, LongWord(Value));
    BbWriteMask32(Device, TssiDeMcs10m[Path], TssiDeMask, LongWord(Value));
  end;
end;

{ --- Alignment ---------------------------------------------------------------- }

function AlignmentBandOf(Channel: Byte): Integer;
begin
  if (Channel >= 1) and (Channel <= 14) then
    Result := TssiAlignment2Ghz
  else if (Channel >= 36) and (Channel <= 64) then
    Result := TssiAlignment5GhzLow
  else if (Channel >= 100) and (Channel <= 144) then
    Result := TssiAlignment5GhzMiddle
  else if (Channel >= 149) and (Channel <= 177) then
    Result := TssiAlignment5GhzHigh
  else
    Result := TssiAlignment2Ghz;
end;

{ _tssi_ch_to_idx. }
function AlignmentChannelIndex(Channel: Byte): Integer;
begin
  if (Channel >= 1) and (Channel <= 14) then
    Result := Channel - 1
  else if (Channel >= 36) and (Channel <= 64) then
    Result := (Channel - 36) div 2 + 14
  else if (Channel >= 100) and (Channel <= 144) then
    Result := (Channel - 100) div 2 + 15 + 14
  else if (Channel >= 149) and (Channel <= 177) then
    Result := (Channel - 149) div 2 + 38 + 14
  else
    Result := 0;
end;

{ The four alignment registers of Path (ALIM1, ALIM3, ALIM2, ALIM4 as
  rtw89 orders them). }
procedure WriteAlignment(Device: PRealtekDevice; Path: Integer; const Values: array of LongWord);
var
  Offset: LongWord;
begin
  Offset := LongWord(Path) shl 13;
  BbWriteMask32(Device, RegP0TssiAlim1 + Offset, MaskDword, Values[0]);
  BbWriteMask32(Device, RegP0TssiAlim3 + Offset, MaskDword, Values[1]);
  BbWriteMask32(Device, RegP0TssiAlim2 + Offset, MaskDword, Values[2]);
  BbWriteMask32(Device, RegP0TssiAlim4 + Offset, MaskDword, Values[3]);
end;

procedure ReadAlignment(Device: PRealtekDevice; Path: Integer; var Values: array of LongWord);
var
  Offset: LongWord;
begin
  Offset := LongWord(Path) shl 13;
  Values[0] := BbReadMask32(Device, RegP0TssiAlim1 + Offset, MaskDword);
  Values[1] := BbReadMask32(Device, RegP0TssiAlim3 + Offset, MaskDword);
  Values[2] := BbReadMask32(Device, RegP0TssiAlim2 + Offset, MaskDword);
  Values[3] := BbReadMask32(Device, RegP0TssiAlim4 + Offset, MaskDword);
end;

{ _tssi_alimentk_done: the band's measured alignment, if there is one. }
procedure ReloadBandAlignment(Device: PRealtekDevice; State: PCalibrationState; Path: Integer);
var
  Band: Integer;
begin
  Band := AlignmentBandOf(Device^.Channel.Channel);
  if State^.Tssi.BandAlignmentDone[Path, Band] then
    WriteAlignment(Device, Path, State^.Tssi.BandAlignment[Path, Band]);
end;

{ _tssi_hw_tx: test packets on Path (rtw89_rf_path) at PowerDbm, or
  their end. }
procedure SendTestPackets(Device: PRealtekDevice; Path: Integer; Count, Period: Word; PowerDbm: SmallInt;
  Enable: Boolean);
var
  RxPath: Integer;
begin
  if Path = PathA then
    RxPath := PathBitA
  else if Path = PathB then
    RxPath := PathBitB
  else if Path = PathAB then
    RxPath := PathBitsAB
  else
    RxPath := PathBitsAll;
  if Enable then
  begin
    SetTestPlcp(Device);
    ConfigureTestTransmitPath(Device, Path);
    ControlReceivePath(Device, RxPath, Device^.Channel);
    SetTestPower(Device, PowerDbm);
  end;
  SetTestPacketTransmit(Device, Enable, Count, Period, 20, Device^.Channel);
end;

{ _tssi_get_cw_report: the TSSI code words at both test powers; False
  when the detector never reported. }
function ReadCodeWords(Device: PRealtekDevice; Path: Integer; out CodeWords: array of LongWord): Boolean;
var
  Step, Retry: Integer;
  Ready: Boolean;
begin
  for Step := 0 to 1 do
  begin
    BbWriteMask32(Device, TssiTrigger[Path], BitP0TssiEn, 0);
    BbWriteMask32(Device, TssiTrigger[Path], BitP0TssiEn, 1);
    if Step = 0 then
      SendTestPackets(Device, Path, 100, 5000, AlignmentPower[Step], True)
    else
      SendTestPackets(Device, PathABCD, 100, 5000, AlignmentPower[Step], True);
    Ready := False;
    for Retry := 1 to CwReportRetries do
    begin
      if BbReadMask32(Device, TssiCwReport[Path], BitTssiCwrptRdy) <> 0 then
      begin
        Ready := True;
        Break;
      end;
      WaitMicroseconds(30);
    end;
    if not Ready then
    begin
      SendTestPackets(Device, Path, 100, 5000, AlignmentPower[Step], False);
      Exit(False);
    end;
    CodeWords[Step] := BbReadMask32(Device, TssiCwReport[Path], BitTssiCwrpt);
    SendTestPackets(Device, Path, 100, 5000, AlignmentPower[Step], False);
  end;
  Result := True;
end;

{ _tssi_alimentk: the alignment of Path measured on the channel (or the
  one measured there before reloaded). }
function MeasureAlignment(Device: PRealtekDevice; State: PCalibrationState; Path: Integer): TAlignmentOutcome;
var
  ChannelIndex, Band, Index: Integer;
  Backup: TTestTransmitBackup;
  BbBackup: array[0..7] of LongWord;
  CodeWords: array[0..1] of LongWord;
  Offset1, Offset2, Offset3, Difference, CwDefault: LongInt;
  Value: LongWord;
begin
  ChannelIndex := AlignmentChannelIndex(Device^.Channel.Channel);
  if State^.Tssi.ChannelAlignmentSaved[Path, ChannelIndex] then
  begin
    WriteAlignment(Device, Path, State^.Tssi.ChannelAlignment[Path, ChannelIndex]);
    Exit(AlignmentReloaded);
  end;
  Band := AlignmentBandOf(Device^.Channel.Channel);

  BackupTestTransmit(Device, Backup);
  for Index := 0 to High(AlignmentBbRegisters) do
    BbBackup[Index] := BbReadMask32(Device, AlignmentBbRegisters[Index], MaskDword);
  BbWriteMask32(Device, RegP0TssiAvg, BitP0TssiAvg, $8);
  BbWriteMask32(Device, RegP1TssiAvg, BitP1TssiAvg, $8);
  BbWriteMask32(Device, RegP0TssiMvAvg, BitP0TssiMvAvg, $2);
  BbWriteMask32(Device, RegP1TssiMvAvg, BitP1TssiMvAvg, $2);

  if not ReadCodeWords(Device, Path, CodeWords) then
    Result := AlignmentFailed
  else
  begin
    Value := BbReadMask32(Device, TssiCwDefaultAddress[Path, 1], TssiCwDefaultMask[1]);
    CwDefault := SignExtend32(Value, 8);
    Offset1 := LongInt(CodeWords[0]) - (AlignmentPower[0] - AlignmentPower[1]) * 2 - LongInt(CodeWords[1]) +
      CwDefault;
    Difference := Offset1 - CwDefault;
    Value := BbReadMask32(Device, TssiCwDefaultAddress[Path, 2], TssiCwDefaultMask[2]);
    Offset2 := SignExtend32(Value, 8) + Difference;
    Value := BbReadMask32(Device, TssiCwDefaultAddress[Path, 3], TssiCwDefaultMask[3]);
    Offset3 := SignExtend32(Value, 8) + Difference;

    Value := FieldPrep(BitP1TssiAlim11, LongWord(Offset1)) or FieldPrep(BitP1TssiAlim12, LongWord(Offset2)) or
      FieldPrep(BitP1TssiAlim13, LongWord(Offset3));
    if Path = PathA then
    begin
      BbWriteMask32(Device, RegP0TssiAlim1, BitP0TssiAlim1, Value);
      BbWriteMask32(Device, RegP0TssiAlim2, BitP0TssiAlim2, Value);
    end
    else
    begin
      BbWriteMask32(Device, RegP1TssiAlim1, BitP1TssiAlim1, Value);
      BbWriteMask32(Device, RegP1TssiAlim2, BitP1TssiAlim2, Value);
    end;

    State^.Tssi.BandAlignmentDone[Path, Band] := True;
    ReadAlignment(Device, Path, State^.Tssi.BandAlignment[Path, Band]);
    State^.Tssi.ChannelAlignmentSaved[Path, ChannelIndex] := True;
    ReadAlignment(Device, Path, State^.Tssi.ChannelAlignment[Path, ChannelIndex]);
    Result := AlignmentMeasured;
  end;

  for Index := 0 to High(AlignmentBbRegisters) do
    BbWriteMask32(Device, AlignmentBbRegisters[Index], MaskDword, BbBackup[Index]);
  RestoreTestTransmit(Device, Backup);
  SwitchTransmitMode(Device, 0);
end;

{ --- Entry points ------------------------------------------------------------- }

procedure CalibrateTssi(Device: PRealtekDevice; HardwareTransmit: Boolean);
const
  OutcomeName: array[TAlignmentOutcome] of PChar = ('default', 'reloaded', 'measured', 'no report (default)');
var
  State: PCalibrationState;
  Path: Integer;
  Enables: Word;
  Outcome: array[0..CalibrationPathCount - 1] of TAlignmentOutcome;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  DisableTssi(Device, State);
  for Path := PathA to PathB do
  begin
    SetTssiRf(Device, Path);
    SetTssiSystem(Device, Path);
    RunCalibrationStepsIf(Device, Path = PathA, TssiInitialPowerPathASteps, TssiInitialPowerPathBSteps);
    RunCalibrationStepsIf(Device, Path = PathA, TssiInitialPowerTriggerBasedPathASteps,
      TssiInitialPowerTriggerBasedPathBSteps);
    RunCalibrationStepsIf(Device, Path = PathA, TssiDcPathASteps, TssiDcPathBSteps);
    SetThermalMeterTable(Device, Path);
    RunCalibrationStepsIf(Device, Path = PathA, TssiDacGainPathASteps, TssiDacGainPathBSteps);
    { _tssi_slope_cal_org. }
    if Path = PathA then
      RunCalibrationStepsIf(Device, Device^.Channel.Band = RealtekBand2Ghz, TssiSlopePathA2ghzSteps,
        TssiSlopePathA5ghzSteps)
    else
      RunCalibrationStepsIf(Device, Device^.Channel.Band = RealtekBand2Ghz, TssiSlopePathB2ghzSteps,
        TssiSlopePathB5ghzSteps);
    SetDefaultAlignment(Device, Path, True);
    RunCalibrationStepsIf(Device, Path = PathA, TssiSlopePathASteps, TssiSlopePathBSteps);

    Enables := StopScheduledTransmit(Device);
    { _tmac_tx_pause. }
    WaitReceiveMode(Device);
    if HardwareTransmit then
      Outcome[Path] := MeasureAlignment(Device, State, Path)
    else
      Outcome[Path] := AlignmentSkipped;
    ResumeScheduledTransmit(Device, Enables);
  end;
  EnableTssi(Device, State);
  SetEfuseOffsets(Device);

  Say(Device, 'calibration: TSSI on, alignment path A ');
  DebugWrite(OutcomeName[Outcome[PathA]]);
  DebugWrite(', path B ');
  DebugWrite(OutcomeName[Outcome[PathB]]);
  if Device^.Efuse.Thermal[PathA] = $FF then
    DebugWrite(' (no efuse thermal value)');
  SayEnd;
end;

procedure ScanTssi(Device: PRealtekDevice);
var
  State: PCalibrationState;
  Path, Band: Integer;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  Band := AlignmentBandOf(Device^.Channel.Channel);
  DisableTssi(Device, State);
  for Path := PathA to PathB do
  begin
    SetTssiRf(Device, Path);
    SetTssiSystem(Device, Path);
    SetThermalMeterTable(Device, Path);
    if State^.Tssi.BandAlignmentDone[Path, Band] then
      ReloadBandAlignment(Device, State, Path)
    else
      SetDefaultAlignment(Device, Path, True);
  end;
  EnableTssi(Device, State);
  SetEfuseOffsets(Device);

  Say(Device, 'calibration: TSSI for channel ');
  DebugWriteDecimal(Device^.Channel.Channel);
  if State^.Tssi.BandAlignmentDone[PathA, Band] and State^.Tssi.BandAlignmentDone[PathB, Band] then
    DebugWrite(', the band''s alignments reloaded')
  else
    DebugWrite(', default alignments');
  SayEnd;
end;

procedure SetTssiDefaults(Device: PRealtekDevice; Enable: Boolean);
var
  State: PCalibrationState;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
    Exit;
  if Enable then
  begin
    if not State^.TssiMode[PathA] and not State^.TssiMode[PathB] then
      CalibrateTssi(Device, True);
    Exit;
  end;
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOft, $C0);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOft, $C0);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOftEn, 0);
  BbWriteMask32(Device, RegP0TssiTrk, BitP0TssiOftEn, 1);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOftEn, 0);
  BbWriteMask32(Device, RegP1TssiTrk, BitP1TssiOftEn, 1);
  ReloadBandAlignment(Device, State, PathA);
  ReloadBandAlignment(Device, State, PathB);
end;

end.
