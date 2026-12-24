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

{
  The Gen9 LP pipe programming arithmetic
  (docs/architecture/intel-graphics-gen9.md, "Watermarks and the DDB",
  "Mode setting"): the DDB shared out among the pipes and inside a pipe
  (skl_watermark.c) for 1366x768 and 1920x1080, WM_LINETIME, the DDI
  register values and the order of the steps lighting and darkening a
  pipe (intel_ddi.c, intel_display.c), and link training's voltage
  swing and pre-emphasis steps as Broxton swing table entries.
}
unit Gen9PipeTests;

{$mode objfpc}

interface

procedure RunGen9PipeTests;

implementation

uses
  SysUtils,
  IntelTestSupport,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Ddb,
  Drivers.IntelGen9Prefill,
  Drivers.IntelGen9Sprites,
  Drivers.IntelGen9DdiValues,
  Drivers.IntelDpTraining,
  Drivers.IntelBroxtonPhyTables;

procedure SetLatencies(out Latencies: TGen9Latencies; const Values: array of LongWord);
var
  Level: LongInt;
begin
  for Level := 0 to Gen9WatermarkLevels - 1 do
    if Level <= High(Values) then
      Latencies[Level] := Values[Level]
    else
      Latencies[Level] := 0;
end;

procedure SetPlanes(out Planes: TGen9PipePlanes; DisplayVersion: LongInt; PixelRate, HorizontalTotal, Width,
  Height: LongWord);
begin
  FillChar(Planes, SizeOf(Planes), 0);
  Planes.PrimaryOn := True;
  Planes.Primary.DisplayVersion := DisplayVersion;
  Planes.Primary.PixelRate := PixelRate;
  Planes.Primary.HorizontalTotal := HorizontalTotal;
  Planes.Primary.Width := Width;
  Planes.Primary.BytesPerPixel := 4;
  Planes.PrimaryHeight := Height;
  Planes.CursorOn := True;
  Planes.Cursor := Planes.Primary;
  Planes.Cursor.Width := 64;
end;

procedure RunDdbChecks;
var
  Entries: array[0..2] of TGen9DdbEntry;
  Latencies: TGen9Latencies;
  Planes: TGen9PipePlanes;
  Allocation: TGen9PipeAllocation;
begin
  CheckNumber(Gen9DbufBlocks(True), 1020, 'Gemini Lake''s DBUF: 1024 - 4 blocks');
  CheckNumber(Gen9DbufBlocks(False), 508, 'Broxton''s DBUF: 512 - 4 blocks');
  SplitGen9Ddb(1020, [1366, 0, 0], Entries);
  Check((Entries[0].Start = 0) and (Entries[0].Finish = 1020) and (Gen9DdbSize(Entries[1]) = 0),
    'one pipe takes the whole DBUF');
  SplitGen9Ddb(1020, [1366, 1920, 0], Entries);
  Check((Entries[0].Start = 0) and (Entries[0].Finish = 424) and (Entries[1].Start = 424) and
    (Entries[1].Finish = 1020), 'two pipes share it by width: 1020 x 1366 / 3286 = 424');
  SplitGen9Ddb(508, [0, 1920, 1920], Entries);
  Check((Gen9DdbSize(Entries[0]) = 0) and (Entries[1].Finish = 254) and (Entries[2].Start = 254) and
    (Entries[2].Finish = 508), 'pipes B and C on Broxton: halves');

  { Gemini Lake 1366x768 at 76.42 MHz, latencies 2 and 6 us (the
    watermark checks' adjusted values). }
  SetLatencies(Latencies, [2, 6, 6, 6, 6, 6]);
  SetPlanes(Planes, 10, 76420, 1592, 1366, 768);
  Entries[0].Start := 0;
  Entries[0].Finish := 1020;
  Check(AllocateGen9PipeDdb(Entries[0], 1, Planes, Latencies, Allocation), 'Gemini Lake 1366x768 fits');
  CheckNumber(Allocation.Level, 5, 'every level with a latency');
  Check((Allocation.Cursor.Start = 988) and (Allocation.Cursor.Finish = 1020),
    'the cursor''s 32 blocks at the end (one pipe)');
  Check((Allocation.Primary.Start = 0) and (Allocation.Primary.Finish = 988), 'the primary the rest');
  Check(Allocation.PrimaryWatermarks.Levels[5].Enabled and not Allocation.PrimaryWatermarks.Levels[6].Enabled,
    'levels 0-5 on, 6 off');
  CheckNumber(Gen9DdbEntryValue(Allocation.Primary), $03DB0000, 'PLANE_BUF_CFG: end 987, start 0');
  CheckNumber(Gen9DdbEntryValue(Allocation.Cursor), $03FB03DC, 'CUR_BUF_CFG: end 1019, start 988');
  CheckNumber(Gen9LineTimeWatermark(1592, 76420, False), 167, 'WM_LINETIME: 20.8 us in 1/8 us');
  CheckNumber(Gen9LineTimeWatermark(1592, 76420, True), 83, 'halved with IPC (WA #1135)');

  { Broxton 1920x1080 at 148.5 MHz with the watermark checks' latencies
    up to 120 us. }
  SetLatencies(Latencies, [2, 6, 30, 60, 90, 120]);
  SetPlanes(Planes, 9, 148500, 2200, 1920, 1080);
  Entries[0].Start := 0;
  Entries[0].Finish := 508;
  Check(AllocateGen9PipeDdb(Entries[0], 1, Planes, Latencies, Allocation), 'Broxton 1080p fits');
  CheckNumber(Allocation.Level, 5, 'up to level 5 (143 blocks)');
  Check((Allocation.Cursor.Start = 476) and (Allocation.Primary.Finish = 476), 'primary 476, cursor 32 blocks');
  CheckNumber(Gen9LineTimeWatermark(2200, 148500, False), 119, 'WM_LINETIME 1080p: 14.8 us');
  { Two 1080p pipes: 254 blocks each, the cursor's 8 or what it needs. }
  SplitGen9Ddb(508, [1920, 1920, 0], Entries);
  Check(AllocateGen9PipeDdb(Entries[1], 2, Planes, Latencies, Allocation), 'two Broxton 1080p pipes fit');
  CheckNumber(Allocation.Level, 5, 'still level 5');
  CheckNumber(Gen9DdbSize(Allocation.Cursor), 30, 'the cursor''s level 5 need for 256 pixels (29 blocks + 1)');
  CheckNumber(Allocation.Primary.Start, 254, 'pipe B''s primary from its share''s start');
  { A tiny share: levels above what fits are turned off and copied. }
  Entries[0].Start := 0;
  Entries[0].Finish := 120;
  Check(AllocateGen9PipeDdb(Entries[0], 3, Planes, Latencies, Allocation), 'a 120-block share');
  CheckNumber(Allocation.Level, 3, 'the 90 blocks after the cursor''s 30 hold level 3 (73) but not 4 (108)');
  Check(not Allocation.PrimaryWatermarks.Levels[4].Enabled and
    (Allocation.PrimaryWatermarks.Levels[4].Blocks = Allocation.PrimaryWatermarks.Levels[3].Blocks) and
    (Allocation.PrimaryWatermarks.Levels[3].Blocks = 72),
    'level 4 off, its blocks copied from level 3''s 72 (skl_need_wm_copy_wa)');
  CheckNumber(Gen9DdbSize(Allocation.Primary), 90, 'the primary takes all 90');
  Entries[0].Finish := 10;
  Check(not AllocateGen9PipeDdb(Entries[0], 3, Planes, Latencies, Allocation), 'ten blocks hold nothing');
end;

procedure CheckSteps(const Steps: TGen9DdiSteps; const Expected: array of TGen9DdiStep; const Name: string);
var
  Index: LongInt;
  Same: Boolean;
  Actual: string;
begin
  Same := Steps.Count = Length(Expected);
  Actual := '';
  for Index := 0 to Steps.Count - 1 do
  begin
    if Same and (Steps.Steps[Index] <> Expected[Index]) then
      Same := False;
    Actual := Actual + StrPas(Gen9DdiStepName(Steps.Steps[Index])) + ', ';
  end;
  Check(Same, Name + ': ' + Actual);
end;

procedure RunDdiChecks;
var
  Steps: TGen9DdiSteps;
begin
  CheckNumber(Gen9DdiBufferForDp(0, 4, False), $16, 'DDI_BUF_CTL A: 4 lanes, DDI_A_4_LANES');
  CheckNumber(Gen9DdiBufferForDp(2, 2, True), $10002, 'DDI_BUF_CTL C: 2 lanes reversed');
  CheckNumber(Gen9DdiBufferForDp(1, 1, False), 0, 'DDI_BUF_CTL B: 1 lane');
  CheckNumber(Gen9DdiBufferForHdmi(1, False), 0, 'DDI_BUF_CTL B for HDMI');
  CheckNumber(Gen9DpTransportStart(True), $80040000, 'DP_TP_CTL: on, TPS1, SST, enhanced framing');
  Check((Gen9DpTransportPattern(PatternTwo) = $100) and (Gen9DpTransportPattern(PatternThree) = $400) and
    (Gen9DpTransportPattern(PatternFour) = $500) and (Gen9DpTransportPattern(PatternNone) = $300),
    'DP_TP_CTL''s patterns 2, 3, 4 and normal');
  CheckNumber(Gen9TranscoderDdiFunction(Gen9DdiEdp, 0, 0, $F, 18, 2, False, False), $82200002,
    'TRANS_DDI_FUNC_CTL eDP: port A, 6 bpc, DP SST, 2 lanes, input A on');
  CheckNumber(Gen9TranscoderDdiFunction(Gen9DdiEdp, 0, 2, $F, 24, 4, True, False), $82016006,
    'eDP fed by pipe C: input C on/off, +hsync');
  CheckNumber(Gen9TranscoderDdiFunction(Gen9DdiHdmi, 1, 1, 1, 24, 0, True, True), $90030000,
    'HDMI on port B: 8 bpc, +hsync +vsync');
  CheckNumber(Gen9TranscoderDdiFunction(Gen9DdiDisplayPort, 2, 0, 0, 30, 4, False, False), $A2100006,
    'DP on port C: 10 bpc, 4 lanes');
  CheckNumber(Gen9TranscoderClockSelect(1), $40000000, 'TRANS_CLK_SEL_PORT(B)');
  Check((Gen9MsaMisc(24) = $21) and (Gen9MsaMisc(18) = 1) and (Gen9MsaMisc(30) = $41),
    'TRANS_MSA_MISC: sync clock and 8, 6, 10 bpc');
  Check((Gen9PipeMisc(18) = $50) and (Gen9PipeMisc(24) = 0) and (Gen9PipeMisc(30) = $20),
    'PIPE_MISC: 6 bpc dithered, 8, 10 bpc');
  CheckNumber(Gen9DdiRegister(DpTransportControlBase, 2), $64240, 'DP_TP_CTL(C)');
  Gen9EnableSteps(Gen9DdiEdp, Steps);
  CheckSteps(Steps, [StepLaneOptimization, StepPortPll, StepPanelPowerOn, StepSignalLevels, StepSinkPowerOn,
    StepLinkTraining, StepMsa, StepPipeSource, StepPipeMisc, StepTranscoderTimings, StepTranscoderConfiguration,
    StepLineTime, StepDdiFunction, StepTranscoderOn, StepVblanksOn, StepBacklightOn, StepPanelBacklightOn,
    StepPlanes], 'lighting eDP');
  Gen9EnableSteps(Gen9DdiHdmi, Steps);
  CheckSteps(Steps, [StepLaneOptimization, StepPortPll, StepTranscoderClock, StepInfoframes, StepPipeSource,
    StepPipeMisc, StepTranscoderTimings, StepTranscoderConfiguration, StepLineTime, StepDdiFunction,
    StepTranscoderOn, StepVblanksOn, StepSinkScrambling, StepSignalLevels, StepDdiBufferOn, StepScramblingWait,
    StepPlanes], 'lighting HDMI (infoframes after the transcoder clock, SCDC before the buffer)');
  Gen9EnableSteps(Gen9DdiDisplayPort, Steps);
  CheckSteps(Steps, [StepLaneOptimization, StepPortPll, StepSignalLevels, StepSinkPowerOn, StepLinkTraining,
    StepTranscoderClock, StepMsa, StepPipeSource, StepPipeMisc, StepTranscoderTimings,
    StepTranscoderConfiguration, StepLineTime, StepDdiFunction, StepTranscoderOn, StepVblanksOn, StepPlanes],
    'lighting DP');
  Gen9DisableSteps(Gen9DdiEdp, Steps);
  CheckSteps(Steps, [StepPlanesOff, StepPanelBacklightOff, StepBacklightOff, StepVblanksOff, StepTranscoderOff,
    StepDdiFunctionOff, StepScalersOff, StepSinkPowerOff, StepDdiBufferOff, StepPanelVddOn, StepPanelPowerOff,
    StepPortPllOff], 'darkening eDP');
  Gen9DisableSteps(Gen9DdiHdmi, Steps);
  CheckSteps(Steps, [StepPlanesOff, StepSinkScramblingOff, StepVblanksOff, StepTranscoderOff, StepDdiFunctionOff,
    StepScalersOff, StepInfoframesOff, StepTranscoderClockOff, StepDdiBufferOff, StepPortPllOff],
    'darkening HDMI (the sink''s scrambling reset first, the infoframes off before the clock)');
end;

type
  { A sink asking for a fixed list of swing / pre-emphasis requests
    during clock recovery, then equalizing at once. }
  TStepSink = record
    Requests: array[0..3] of Byte;
    RequestCount: LongInt;
    Asked: LongInt;
    Pattern: Byte;
    Applied: array[0..15] of LongInt;
    AppliedCount: LongInt;
  end;
  PStepSink = ^TStepSink;

function StepSetLink(Context: Pointer; LinkRate, Lanes: LongWord): Boolean;
begin
  Result := True;
end;

procedure StepSetSource(Context: Pointer; Pattern: LongWord; const Levels: TDpLaneLevels);
var
  Sink: PStepSink;
begin
  Sink := PStepSink(Context);
  if (Pattern <> PatternNone) and (Sink^.AppliedCount <= High(Sink^.Applied)) then
  begin
    Sink^.Applied[Sink^.AppliedCount] := BroxtonDisplayPortLevel(Levels[0] and 3, (Levels[0] shr 3) and 3);
    Inc(Sink^.AppliedCount);
  end;
end;

function StepWrite(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  if Address = DpcdTrainingPatternSet then
    PStepSink(Context)^.Pattern := Data[0] and $F;
  Result := True;
end;

function StepRead(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
var
  Sink: PStepSink;
  Index: LongInt;
  Nibble: Byte;
  Request: Byte;
begin
  Sink := PStepSink(Context);
  for Index := 0 to 5 do
    Data[Index] := 0;
  Nibble := 0;
  Request := 0;
  if Sink^.Pattern = PatternOne then
  begin
    if Sink^.Asked >= Sink^.RequestCount then
      Nibble := 1
    else
    begin
      Request := Sink^.Requests[Sink^.Asked];
      Inc(Sink^.Asked);
    end;
  end
  else
    Nibble := 7;
  Data[0] := Nibble or (Nibble shl 4);
  if Nibble = 7 then
    Data[2] := 1;
  Data[4] := Request or (Request shl 4);
  Data[5] := Request or (Request shl 4);
  Result := True;
end;

procedure StepDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

procedure RunTrainingStepChecks;
var
  Sink: TStepSink;
  Callbacks: TDpTrainingCallbacks;
  Capabilities: TDpSinkCapabilities;
  Outcome: TDpTrainingResult;
begin
  FillChar(Sink, SizeOf(Sink), 0);
  { Adjust requests as swing (1:0) | pre-emphasis (3:2): (1,0), (1,1),
    (2,1), then (3,2) which is past swing + pre-emphasis 3. }
  Sink.Requests[0] := 1;
  Sink.Requests[1] := 1 or (1 shl 2);
  Sink.Requests[2] := 2 or (1 shl 2);
  Sink.Requests[3] := 3 or (2 shl 2);
  Sink.RequestCount := 4;
  Callbacks.Context := @Sink;
  Callbacks.SetLink := @StepSetLink;
  Callbacks.SetSource := @StepSetSource;
  Callbacks.WriteDpcd := @StepWrite;
  Callbacks.ReadDpcd := @StepRead;
  Callbacks.Delay := @StepDelay;
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.MaximumLinkRate := 270000;
  Capabilities.MaximumLanes := 2;
  Capabilities.EnhancedFraming := True;
  Capabilities.SupportsPatternThree := False;
  Capabilities.SupportsPatternFour := False;
  Capabilities.EqualizationDelay := 0;
  TrainDpLink(Callbacks, Capabilities, 540000, 4, Outcome);
  Check(Outcome.Trained and (Outcome.LinkRate = 270000) and (Outcome.Lanes = 2), 'the stepping sink trains at HBR x2');
  Check((Sink.AppliedCount >= 6) and (Sink.Applied[0] = 0) and (Sink.Applied[1] = 4) and (Sink.Applied[2] = 5) and
    (Sink.Applied[3] = 8) and (Sink.Applied[4] = 9), 'Broxton entries 0, 4 (400 mV x 0 dB... 600 mV), 5, 8, 9: ' +
    IntToStr(Sink.Applied[0]) + ' ' + IntToStr(Sink.Applied[1]) + ' ' + IntToStr(Sink.Applied[2]) + ' ' +
    IntToStr(Sink.Applied[3]) + ' ' + IntToStr(Sink.Applied[4]));
  CheckNumber(Outcome.Levels[0] and 3, 3, 'trained at swing 3');
  CheckNumber((Outcome.Levels[0] shr 3) and 3, 0, 'with the pre-emphasis capped to 0');
end;

type
  TLinkWrites = record
    BandwidthWrites: LongInt;
    LaneCount: LongInt;
    RateSelect: LongInt;
  end;
  PLinkWrites = ^TLinkWrites;

function RecordSetLink(Context: Pointer; LinkRate, Lanes: LongWord): Boolean;
begin
  Result := True;
end;

procedure RecordSetSource(Context: Pointer; Pattern: LongWord; const Levels: TDpLaneLevels);
begin
end;

function RecordWrite(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  case Address of
    DpcdLinkBandwidthSet: Inc(PLinkWrites(Context)^.BandwidthWrites);
    DpcdLaneCountSet: PLinkWrites(Context)^.LaneCount := Data[0];
    DpcdLinkRateSet: PLinkWrites(Context)^.RateSelect := Data[0];
  end;
  Result := True;
end;

{ A sink that never locks: training stops after clock recovery. }
function RecordRead(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  FillChar(Data^, Count, 0);
  Result := True;
end;

procedure RecordDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

procedure RunRateTableChecks;
var
  Table: array[0..15] of Byte;
  Rates: TGen9DpRates;
  Common: TGen9DpRates;
  NoTable: TGen9DpRates;
  Rate: LongWord;
  Lanes: LongWord;
  Writes: TLinkWrites;
  Callbacks: TDpTrainingCallbacks;
  Capabilities: TDpSinkCapabilities;
  Outcome: TDpTrainingResult;
begin
  { intel_edp_set_sink_rates: 8100, 10800, 13500 (200 kHz units), then
    0 ends the table. }
  FillChar(Table, SizeOf(Table), 0);
  Table[0] := $A4; Table[1] := $1F;
  Table[2] := $30; Table[3] := $2A;
  Table[4] := $BC; Table[5] := $34;
  Table[8] := $A4; Table[9] := $1F;
  DecodeEdpSinkRates(@Table[0], Rates);
  Check((Rates.Count = 3) and (Rates.Rates[0] = 162000) and (Rates.Rates[1] = 216000) and (Rates.Rates[2] = 270000),
    'an eDP 1.4 rate table: 1.62, 2.16, 2.7 GHz up to the first zero');
  Gen9CommonDpRates(0, Rates, 0, Common);
  Check((Common.Count = 3) and (Common.Rates[1] = 216000), 'the table''s rates within bxt_rates (MAX_LINK_RATE unused)');
  Rates.Rates[2] := 810000;
  Gen9CommonDpRates(0, Rates, 0, Common);
  Check(Common.Count = 2, 'HBR3 in a table is not a Broxton rate');
  Rates.Rates[2] := 270000;
  Gen9CommonDpRates(0, Rates, 216000, Common);
  Check((Common.Count = 2) and (Common.Rates[1] = 216000), 'the VBT''s limit on a table');
  NoTable.Count := 0;
  Gen9CommonDpRates(0, NoTable, 0, Common);
  Check((Common.Count = 1) and (Common.Rates[0] = 162000), 'no rate in the DPCD: 1.62 GHz (intel_dp_set_default_sink_rates)');
  Gen9CommonDpRates(540000, NoTable, 0, Common);
  Check((Common.Count = 3) and (Common.Rates[0] = 162000) and (Common.Rates[1] = 270000) and
    (Common.Rates[2] = 540000), 'no table: the standard rates up to MAX_LINK_RATE');
  Gen9CommonDpRates(0, Rates, 0, Common);
  Check(ChooseGen9DpLinkFrom(Common, 1, 76420, 18, False, Rate, Lanes) and (Rate = 216000) and (Lanes = 1),
    '1366x768 at 18 bpp on one lane: the table''s 2.16 GHz');
  Rate := 270000;
  Lanes := 4;
  Check(NextGen9DpFallback(Common, Rate, Lanes) and (Rate = 216000) and (Lanes = 4), 'fallback 2.7 -> 2.16 x4');
  Check(NextGen9DpFallback(Common, Rate, Lanes) and (Rate = 162000) and (Lanes = 4), 'fallback 2.16 -> 1.62 x4');
  Check(NextGen9DpFallback(Common, Rate, Lanes) and (Rate = 270000) and (Lanes = 2), 'fallback 1.62 x4 -> 2.7 x2');
  { intel_dp_link_training_set_bw with use_rate_select: LANE_COUNT_SET
    and LINK_RATE_SET (the index), never LINK_BW_SET. }
  FillChar(Writes, SizeOf(Writes), 0);
  Writes.LaneCount := -1;
  Writes.RateSelect := -1;
  Callbacks.Context := @Writes;
  Callbacks.SetLink := @RecordSetLink;
  Callbacks.SetSource := @RecordSetSource;
  Callbacks.WriteDpcd := @RecordWrite;
  Callbacks.ReadDpcd := @RecordRead;
  Callbacks.Delay := @RecordDelay;
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.MaximumLinkRate := 270000;
  Capabilities.MaximumLanes := 2;
  Capabilities.EnhancedFraming := True;
  Capabilities.RateTableCount := 3;
  Capabilities.RateTable[0] := 162000;
  Capabilities.RateTable[1] := 216000;
  Capabilities.RateTable[2] := 270000;
  FillChar(Outcome, SizeOf(Outcome), 0);
  TrainDpLinkAt(Callbacks, Capabilities, 216000, 2, Outcome);
  CheckNumber(Writes.BandwidthWrites, 0, 'rate select: no LINK_BW_SET');
  CheckNumber(Writes.LaneCount, 2 or DpcdEnhancedFraming, 'rate select: LANE_COUNT_SET 2 with enhanced framing');
  CheckNumber(Writes.RateSelect, 1, 'rate select: LINK_RATE_SET 1 for 2.16 GHz');
  Capabilities.RateTableCount := 0;
  FillChar(Writes, SizeOf(Writes), 0);
  TrainDpLinkAt(Callbacks, Capabilities, 270000, 2, Outcome);
  CheckNumber(Writes.BandwidthWrites, 1, 'no table: LINK_BW_SET as before');
end;

procedure RunLinkChecks;
var
  Rate: LongWord;
  Lanes: LongWord;
  Edid: array[0..127] of Byte;
begin
  Check(ChooseGen9DpLink(270000, 4, 0, 148500, 24, False, Rate, Lanes) and (Rate = 162000) and (Lanes = 4),
    '1080p on an HBR x4 sink: the lowest rate first, RBR x4');
  Check(ChooseGen9DpLink(270000, 2, 0, 76420, 18, False, Rate, Lanes) and (Rate = 162000) and (Lanes = 2),
    'the Asus panel''s 1366x768 at 18 bpp: RBR x2');
  Check(ChooseGen9DpLink(540000, 4, 0, 533250, 24, False, Rate, Lanes) and (Rate = 540000) and (Lanes = 4),
    '4K60 needs HBR2 x4');
  Check(not ChooseGen9DpLink(540000, 4, 270000, 533250, 24, False, Rate, Lanes), 'not with the VBT''s HBR limit');
  Check(not ChooseGen9DpLink(162000, 1, 0, 148500, 24, False, Rate, Lanes) and (Lanes = 0), 'nor 1080p on RBR x1');
  Check(not ChooseGen9DpLink(810000, 4, 0, 1200000, 24, False, Rate, Lanes), 'HBR3 is not a Broxton rate');
  Check(ChooseGen9DpLink(270000, 2, 0, 76420, 18, True, Rate, Lanes) and (Rate = 270000) and (Lanes = 2),
    'an eDP 1.3 panel runs its maximum link: HBR x2');
  Check(ChooseGen9DpLink(810000, 4, 270000, 76420, 18, True, Rate, Lanes) and (Rate = 270000) and (Lanes = 4),
    'the maximum within the VBT''s limit');
  Check(not ChooseGen9DpLink(162000, 1, 0, 148500, 24, True, Rate, Lanes), 'or nothing if that does not fit');
  CheckNumber(Gen9DpBitsPerPixel(0, nil), 24, 'DP at 8 bits per colour');
  CheckNumber(Gen9DpBitsPerPixel(18, nil), 18, 'the VBT''s 18 bpp panel');
  FillChar(Edid, SizeOf(Edid), 0);
  Edid[18] := 1;
  Edid[19] := 4;
  Edid[20] := $80 or (1 shl 4);
  CheckNumber(Gen9DpBitsPerPixel(0, @Edid[0]), 18, 'an EDID 1.4 6-bit panel');
  Edid[20] := $80 or (3 shl 4);
  CheckNumber(Gen9DpBitsPerPixel(0, @Edid[0]), 24, 'a 10-bit monitor runs at 8 bits per colour here');
end;

procedure SetTiming(out Timing: TGen9PrefillTiming; DisplayVersion: LongInt; Clock, HorizontalTotal,
  VerticalTotal, VblankStart: LongWord; Scaled: Boolean);
begin
  Timing.DisplayVersion := DisplayVersion;
  Timing.Clock := Clock;
  Timing.HorizontalTotal := HorizontalTotal;
  Timing.VerticalTotal := VerticalTotal;
  Timing.VblankStart := VblankStart;
  Timing.Scaled := Scaled;
end;

{ skl_prefill.c and skl_max_wm_level_for_vblank; the expected values
  worked out with Linux 7.3.7's formulas (16.16 lines). }
procedure RunPrefillChecks;
var
  Timing: TGen9PrefillTiming;
  Latencies: TGen9Latencies;
  Entries: array[0..2] of TGen9DdbEntry;
  Planes: TGen9PipePlanes;
  Allocation: TGen9PipeAllocation;
begin
  SetTiming(Timing, 10, 76420, 1592, 800, 768, False);
  CheckNumber(Gen9PrefillLines(Timing, 20), 62918, 'prefill_usecs_to_lines: 20 us of 1366x768 at 76.42 MHz');
  { Gemini Lake: 2 pixels a clock, 79.2 MHz the least CDCLK, adjustment
    31618/65536. }
  CheckNumber(Gen9FullPrefill(Timing, 2), 191690, 'prefill full: delay, 20 us, 2 wm0 lines at GLK''s CDCLK');
  SetLatencies(Latencies, [2, 6, 6, 6, 6, 6]);
  CheckNumber(QWord(Gen9MaximumLevelForVblank(Timing, Latencies, 2)), 5, '32-line vblank: every level');
  { Broxton 1080p, latencies up to 120 us: 288 MHz CDCLK, adjustment
    33792/65536. }
  SetLatencies(Latencies, [2, 6, 30, 60, 90, 120]);
  SetTiming(Timing, 9, 148500, 2200, 1125, 1080, False);
  CheckNumber(Gen9FullPrefill(Timing, 2), 221594, 'prefill full: Broxton 1080p');
  CheckNumber(QWord(Gen9MaximumLevelForVblank(Timing, Latencies, 2)), 5, '45-line vblank: level 5');
  SetTiming(Timing, 9, 148500, 2200, 1084, 1080, False);
  CheckNumber(QWord(Gen9MaximumLevelForVblank(Timing, Latencies, 2)), 1, '4-line vblank: up to level 1 (6 us)');
  SetTiming(Timing, 9, 148500, 2200, 1088, 1080, False);
  CheckNumber(QWord(Gen9MaximumLevelForVblank(Timing, Latencies, 2)), 3, '8-line vblank: up to level 3 (60 us)');
  SetTiming(Timing, 9, 148500, 2200, 1088, 1080, True);
  CheckNumber(Gen9FullPrefill(Timing, 2), 356762, 'prefill full: the first scaler''s 4 lines');
  CheckNumber(QWord(Gen9MaximumLevelForVblank(Timing, Latencies, 2)), 2, '8-line vblank, scaled: up to level 2');
  SetTiming(Timing, 9, 148500, 2200, 1083, 1080, False);
  Check(Gen9MaximumLevelForVblank(Timing, Latencies, 2) = -1,
    '3-line vblank: not even level 0 (-EINVAL)');
  { The allocation: the DDB reaches level 5, the vblank only level 1. }
  SetPlanes(Planes, 9, 148500, 2200, 1920, 1080);
  SetTiming(Planes.Timing, 9, 148500, 2200, 1084, 1080, False);
  Entries[0].Start := 0;
  Entries[0].Finish := 508;
  Check(AllocateGen9PipeDdb(Entries[0], 1, Planes, Latencies, Allocation), 'a short vblank still allocates');
  CheckNumber(Allocation.Level, 5, 'the DDB share by every level''s blocks');
  CheckNumber(QWord(Allocation.VblankLevel), 1, 'skl_wm_check_vblank: level 1');
  Check(Allocation.PrimaryWatermarks.Levels[1].Enabled and not Allocation.PrimaryWatermarks.Levels[2].Enabled and
    not Allocation.CursorWatermarks.Levels[2].Enabled and (Allocation.PrimaryWatermarks.Levels[2].Blocks <> 0),
    'levels 2-5 off for the vblank, their blocks kept');
  { Broxton has no level 0 lines (skl_wm_has_lines), so 3 lines still
    hold level 1: the delay and 20 us are 154010/65536 lines, 6 us
    26542 more. }
  SetTiming(Planes.Timing, 9, 148500, 2200, 1083, 1080, False);
  Check(AllocateGen9PipeDdb(Entries[0], 1, Planes, Latencies, Allocation) and (Allocation.VblankLevel = 1),
    'a 3-line vblank holds level 1 without wm0 lines');
  SetTiming(Planes.Timing, 9, 148500, 2200, 1082, 1080, False);
  Check(not AllocateGen9PipeDdb(Entries[0], 1, Planes, Latencies, Allocation), 'a 2-line vblank is refused');
end;

{ intel_sanitize_crtc's planes (num_sprites) and background colour. }
procedure RunSanitizeChecks;
begin
  CheckNumber(QWord(Gen9SpriteCount(9, 0)), 2, 'Broxton pipe A: two sprites (the topmost plane kept back)');
  CheckNumber(QWord(Gen9SpriteCount(9, 1)), 2, 'Broxton pipe B: two sprites');
  CheckNumber(QWord(Gen9SpriteCount(9, 2)), 1, 'Broxton pipe C: one sprite');
  CheckNumber(QWord(Gen9SpriteCount(10, 2)), 3, 'Gemini Lake: three sprites on every pipe');
  CheckNumber(Gen9SanitizedBottomColor($C0FFFFFF), $C0000000, 'SKL_BOTTOM_COLOR: black, gamma and CSC kept');
  CheckNumber(Gen9SanitizedBottomColor($3FF00000), 0, 'SKL_BOTTOM_COLOR: the firmware''s colour dropped');
end;

procedure RunGen9PipeTests;
begin
  RunLinkChecks;
  RunRateTableChecks;
  RunDdbChecks;
  RunPrefillChecks;
  RunSanitizeChecks;
  RunDdiChecks;
  RunTrainingStepChecks;
end;

end.
