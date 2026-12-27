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
}

{ Modesetting's pure parts: the combo PHY PLL (i915's DP tables, the HDMI
  divider search, the registers and their read back), CDCLK on ADL-P,
  M/N, watermarks, and DisplayPort link training against scripted
  sinks. }
unit ModesetTests;

{$mode objfpc}

interface

procedure RunModesetTests;

implementation

uses
  Drivers.IntelDisplayClocks,
  Drivers.IntelWatermarks,
  Drivers.IntelDpTraining,
  IntelTestSupport;

procedure RunClockTests;
var
  Parameters: TComboPllParameters;
  Cfgcr0: LongWord;
  Cfgcr1: LongWord;
  Choice: TCdclkChoice;
  Values: TLinkMN;
  Clock: LongWord;
begin
  Check(ComputeComboDpPll(270000, 38400, Parameters), 'HBR at 38.4 MHz is in the table');
  EncodeComboPll(Parameters, 38400, Cfgcr0, Cfgcr1);
  CheckNumber(Cfgcr0, $00E001A5, 'HBR CFGCR0: DCO 0x1A5, the fraction halved (WA #22010492432)');
  CheckNumber(Cfgcr1, $88, 'HBR CFGCR1: KDIV 2, PDIV 3');
  CheckNumber(ComboPllPortClock(Cfgcr0, Cfgcr1, 38400), 270000, 'HBR read back');
  Check(ComputeComboDpPll(810000, 24000, Parameters), 'HBR3 at 24 MHz');
  EncodeComboPll(Parameters, 24000, Cfgcr0, Cfgcr1);
  CheckNumber(ComboPllPortClock(Cfgcr0, Cfgcr1, 24000), 810000, 'HBR3 read back at 24 MHz');
  Check(ComputeComboDpPll(216000, 19200, Parameters) and (Parameters.QdivMode = 1) and (Parameters.QdivRatio = 2),
    'the 2.16 GHz rate uses the Q divider');
  Check(not ComputeComboDpPll(100000, 19200, Parameters), 'no such DP rate');
  Check(ComputeComboHdmiPll(148500, 38400, Parameters), 'HDMI 148.5 MHz');
  Check((Parameters.Pdiv = 1) and (Parameters.Kdiv = 2) and (Parameters.QdivMode = 1) and (Parameters.QdivRatio = 3),
    'divider 12: P 2, Q 3, K 2');
  EncodeComboPll(Parameters, 38400, Cfgcr0, Cfgcr1);
  Clock := ComboPllPortClock(Cfgcr0, Cfgcr1, 38400);
  Check((Clock >= 148499) and (Clock <= 148501), 'HDMI 148.5 MHz read back');
  Check(ComputeComboHdmiPll(594000, 24000, Parameters), 'HDMI 594 MHz');
  EncodeComboPll(Parameters, 24000, Cfgcr0, Cfgcr1);
  Clock := ComboPllPortClock(Cfgcr0, Cfgcr1, 24000);
  Check((Clock >= 593999) and (Clock <= 594001), 'HDMI 594 MHz read back');
  Check(ComputeComboHdmiPll(25175, 24000, Parameters), 'HDMI 25.175 MHz (an odd divider)');
  { CDCLK. }
  CheckNumber(MinimumCdclkForPixelRate(148500), 82500, 'the CDCLK 1080p needs');
  Check(ChooseAdlpCdclk(82500, 38400, Choice), 'a CDCLK for it');
  CheckNumber(Choice.Cdclk, 179200, 'the lowest at 38.4 MHz');
  CheckNumber(Choice.Vco, 537600, 'its VCO (ratio 14)');
  CheckNumber(EncodeCdclkControl(Choice, -1), (1 shl 22) or (7 shl 19) or 356, 'CDCLK_CTL: CD2X 1.5, no pipe, 178.2');
  Check(ChooseAdlpCdclk(MinimumCdclkForPixelRate(533250), 38400, Choice) and (Choice.Cdclk = 307200),
    '4K at 60 Hz: 307.2 MHz');
  CheckNumber(EncodeCdclkControl(Choice, 1) and $FFFFFC00, (2 shl 19), 'CD2X 1 on pipe B');
  Check(not ChooseAdlpCdclk(700000, 38400, Choice), 'nothing above 652.8 MHz');
  { M/N. }
  ComputeLinkMN(24, 4, 148500, 270000, Values);
  CheckNumber(Values.DataM, 3460300, 'data M of 1080p on 4 lanes of HBR');
  CheckNumber(Values.DataN, $800000, 'data N reduced to 24 bits');
  CheckNumber(Values.LinkM, 288358, 'link M');
  CheckNumber(Values.LinkN, $80000, 'link N');
  Check(ModeFitsLink(24, 533250, 4, 540000), '4K60 fits 4 lanes of HBR2');
  Check(not ModeFitsLink(24, 533250, 2, 540000), 'but not 2');
end;

procedure RunWatermarkTests;
var
  Geometry: TPlaneGeometry;
  Watermarks: TPlaneWatermarks;
  Primary0, Primary1, Cursor0, Cursor1: LongWord;
begin
  { 1920x1080 at 60 Hz, 32 bits; latencies of an ADL-P (us). }
  Geometry.PixelRate := 148500;
  Geometry.HorizontalTotal := 2200;
  Geometry.Width := 1920;
  Geometry.BytesPerPixel := 4;
  ComputeLinearPlaneWatermarks(Geometry, [2, 4, 7, 12, 30, 60, 0], Watermarks);
  CheckNumber(Watermarks.LevelCount, 6, 'six levels');
  Check(Watermarks.Levels[0].Enabled, 'level 0 enabled');
  { 2 us at 148.5 MHz x 4 bytes / 512 = 1.16 + 1 -> method 1; at least a
    line (16 blocks). }
  CheckNumber(Watermarks.Levels[0].Blocks, 16, 'level 0: at least a line of blocks (15 + 1)');
  Check(Watermarks.Levels[5].Blocks >= Watermarks.Levels[4].Blocks, 'levels never go down');
  Check(Watermarks.Levels[5].Lines <= MaximumWatermarkLines, 'lines within the limit');
  CheckNumber(EncodePlaneWatermark(Watermarks.Levels[0]) and PlaneWatermarkEnable, PlaneWatermarkEnable,
    'PLANE_WM enabled');
  Check(HighestFittingLevel(Watermarks, 1000) >= 4, 'a large share fits the high levels');
  Check(HighestFittingLevel(Watermarks, 10) = -1, 'a tiny one none');
  SplitPipeDdb(0, 1024, 64, Primary0, Primary1, Cursor0, Cursor1);
  Check((Primary0 = 0) and (Primary1 = 960) and (Cursor0 = 960) and (Cursor1 = 1024), 'the DDB split');
end;

type
  { A sink that recovers its clock once asked swing Needed, equalizes
    after EqualizeAfter adjustments, and fails above MaximumGoodRate. }
  TScriptedSink = record
    NeededSwing: Byte;
    EqualizeAfter: LongInt;
    MaximumGoodRate: LongWord;
    MaximumGoodLanes: LongWord;
    Rate: LongWord;
    Lanes: LongWord;
    Pattern: Byte;
    Swing: Byte;
    EqualizeTries: LongInt;
    SetLinks: LongInt;
    TrainingOffWrites: LongInt;
  end;
  PScriptedSink = ^TScriptedSink;

function SinkSetLink(Context: Pointer; LinkRate, Lanes: LongWord): Boolean;
begin
  PScriptedSink(Context)^.Rate := LinkRate;
  PScriptedSink(Context)^.Lanes := Lanes;
  Inc(PScriptedSink(Context)^.SetLinks);
  Result := True;
end;

procedure SinkSetSource(Context: Pointer; Pattern: LongWord; const Levels: TDpLaneLevels);
begin
end;

function SinkWrite(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
var
  Sink: PScriptedSink;
begin
  Sink := PScriptedSink(Context);
  if Address = DpcdTrainingPatternSet then
  begin
    Sink^.Pattern := Data[0] and $0F;
    if Sink^.Pattern = 0 then
      Inc(Sink^.TrainingOffWrites);
    if Count > 1 then
      Sink^.Swing := Data[1] and 3;
  end;
  Result := True;
end;

function SinkRead(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
var
  Sink: PScriptedSink;
  Good: Boolean;
  CrDone: Boolean;
  EqDone: Boolean;
  Nibble: Byte;
  Request: Byte;
  Index: LongInt;
begin
  Sink := PScriptedSink(Context);
  Good := (Sink^.Rate <= Sink^.MaximumGoodRate) and (Sink^.Lanes <= Sink^.MaximumGoodLanes);
  CrDone := Good and (Sink^.Swing >= Sink^.NeededSwing);
  EqDone := False;
  if CrDone and (Sink^.Pattern in [PatternTwo, PatternThree, PatternFour]) then
  begin
    Inc(Sink^.EqualizeTries);
    EqDone := Sink^.EqualizeTries > Sink^.EqualizeAfter;
  end;
  Nibble := 0;
  if CrDone then
    Nibble := Nibble or 1;
  if EqDone then
    Nibble := Nibble or 6;
  for Index := 0 to 5 do
    Data[Index] := 0;
  Data[0] := Nibble or (Nibble shl 4);
  Data[1] := Nibble or (Nibble shl 4);
  if EqDone then
    Data[2] := 1;
  { Ask one more swing step while the clock is not recovered. }
  Request := Sink^.Swing;
  if not CrDone and (Request < 3) then
    Inc(Request);
  Data[4] := Request or (Request shl 4);
  Data[5] := Request or (Request shl 4);
  Result := True;
end;

procedure SinkDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

procedure RunTrainingTests;
var
  Sink: TScriptedSink;
  Callbacks: TDpTrainingCallbacks;
  Capabilities: TDpSinkCapabilities;
  Outcome: TDpTrainingResult;
  Rate: LongWord;
  Lanes: LongWord;
begin
  FillChar(Sink, SizeOf(Sink), 0);
  Sink.NeededSwing := 2;
  Sink.EqualizeAfter := 1;
  Sink.MaximumGoodRate := 810000;
  Sink.MaximumGoodLanes := 4;
  Callbacks.Context := @Sink;
  Callbacks.SetLink := @SinkSetLink;
  Callbacks.SetSource := @SinkSetSource;
  Callbacks.WriteDpcd := @SinkWrite;
  Callbacks.ReadDpcd := @SinkRead;
  Callbacks.Delay := @SinkDelay;
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.MaximumLinkRate := 540000;
  Capabilities.MaximumLanes := 4;
  Capabilities.EnhancedFraming := True;
  Capabilities.SupportsPatternThree := True;
  Capabilities.SupportsPatternFour := False;
  Capabilities.EqualizationDelay := 0;
  TrainDpLink(Callbacks, Capabilities, 810000, 4, Outcome);
  Check(Outcome.Trained, 'a good sink trains');
  CheckNumber(Outcome.LinkRate, 540000, 'at the sink''s highest rate');
  CheckNumber(Outcome.Lanes, 4, 'on four lanes');
  CheckNumber(Outcome.Attempts, 1, 'the first time');
  CheckNumber(Outcome.Levels[0] and 3, 2, 'at the swing the sink asked for');
  Check(Sink.TrainingOffWrites >= 1, 'training turned off after');
  { A sink that fails above HBR: falls back to HBR on 4 lanes. }
  FillChar(Sink, SizeOf(Sink), 0);
  Sink.NeededSwing := 1;
  Sink.MaximumGoodRate := 270000;
  Sink.MaximumGoodLanes := 4;
  TrainDpLink(Callbacks, Capabilities, 810000, 4, Outcome);
  Check(Outcome.Trained and (Outcome.LinkRate = 270000) and (Outcome.Lanes = 4), 'fallback to a lower rate');
  CheckNumber(Outcome.Attempts, 2, 'after one failure');
  { Two good lanes only: rates first, then fewer lanes at the top rate. }
  FillChar(Sink, SizeOf(Sink), 0);
  Sink.NeededSwing := 0;
  Sink.MaximumGoodRate := 810000;
  Sink.MaximumGoodLanes := 2;
  TrainDpLink(Callbacks, Capabilities, 810000, 4, Outcome);
  Check(Outcome.Trained and (Outcome.LinkRate = 540000) and (Outcome.Lanes = 2), 'fallback to two lanes at HBR2');
  CheckNumber(Outcome.Attempts, 4, 'after the three rates on four lanes');
  { A sink that never equalizes. }
  FillChar(Sink, SizeOf(Sink), 0);
  Sink.NeededSwing := 0;
  Sink.EqualizeAfter := 1000;
  Sink.MaximumGoodRate := 810000;
  Sink.MaximumGoodLanes := 4;
  TrainDpLink(Callbacks, Capabilities, 810000, 4, Outcome);
  Check(not Outcome.Trained, 'a sink that never equalizes fails');
  Check(string(Outcome.FailedStep) = 'channel equalization', 'in channel equalization');
  { The fallback order. }
  Rate := 810000;
  Lanes := 4;
  Check(NextDpFallback(Rate, Lanes, 810000) and (Rate = 540000) and (Lanes = 4), '8.1 -> 5.4 on 4 lanes');
  Rate := 162000;
  Check(NextDpFallback(Rate, Lanes, 810000) and (Rate = 810000) and (Lanes = 2), '1.62 -> 2 lanes at 8.1');
  Rate := 162000;
  Lanes := 1;
  Check(not NextDpFallback(Rate, Lanes, 810000), 'nothing below 1.62 on one lane');
end;

procedure RunModesetTests;
begin
  RunClockTests;
  RunWatermarkTests;
  RunTrainingTests;
end;

end.
