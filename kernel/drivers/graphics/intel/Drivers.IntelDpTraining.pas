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

  The procedure follows Linux's drivers/gpu/drm/i915/display/
  intel_dp_link_training.c (clock recovery, channel equalization, the
  pattern choice, intel_dp_get_link_train_fallback_values) and the
  DisplayPort helpers' DPCD rules (drm_dp_clock_recovery_ok,
  drm_dp_channel_eq_ok, the adjust requests) as the DisplayPort 1.4
  specification describes them:

  Copyright 2008-2015 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  DisplayPort link training (docs/architecture/intel-graphics.md, "Full modesetting"): for a
  link rate and lane count, clock recovery (TPS1, the sink's adjust
  requests followed until every lane reports CR done; at most five tries
  at one voltage, never past the maximum swing), then channel
  equalization (TPS2, TPS3 or TPS4 as the sink and the rate allow;
  until every lane is equalized and symbol locked and the lanes are
  aligned; at most five tries); on failure the next lower rate, then
  fewer lanes at the highest rate. The source's side (PLL, DDI buffer,
  voltage swing tables) and the DPCD accesses come through callbacks, so
  the procedure runs against scripted sinks on the host.
}
unit Drivers.IntelDpTraining;

{$mode objfpc}

interface

const
  DpcdLinkBandwidthSet = $100;
  DpcdLaneCountSet = $101;
  DpcdLinkRateSet = $115;
  DpcdTrainingPatternSet = $102;
  DpcdTrainingLaneSet = $103;
  DpcdLaneStatus = $202;
  DpcdAlignStatus = $204;
  DpcdAdjustRequest = $206;
  DpcdEnhancedFraming = $80;
  DpcdScramblingDisable = $20;
  PatternNone = 0;
  PatternOne = 1;
  PatternTwo = 2;
  PatternThree = 3;
  PatternFour = 7;
  MaximumVoltageSwing = 3;
  MaximumPreEmphasis = 3;
  MaximumDpLanes = 4;
  { DP_MAX_SUPPORTED_RATES: the entries of DP_SUPPORTED_LINK_RATES. }
  MaximumDpSinkRates = 8;

type
  TDpLaneLevels = array[0..MaximumDpLanes - 1] of Byte;

  { What the procedure asks of the source and the sink. }
  TDpTrainingCallbacks = record
    Context: Pointer;
    { The source at a rate and lane count (PLL, DDI buffer, TPS1 out);
      False if it cannot be. }
    SetLink: function(Context: Pointer; LinkRate, Lanes: LongWord): Boolean;
    { The source's pattern (Pattern* or PatternNone) and the lanes'
      levels (voltage swing in bits 1:0, pre-emphasis in bits 4:3, as the
      DPCD lane set). }
    SetSource: procedure(Context: Pointer; Pattern: LongWord; const Levels: TDpLaneLevels);
    WriteDpcd: function(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
    ReadDpcd: function(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
    Delay: procedure(Context: Pointer; Microseconds: LongWord);
  end;

  TDpSinkCapabilities = record
    MaximumLinkRate: LongWord;
    MaximumLanes: LongWord;
    EnhancedFraming: Boolean;
    SupportsPatternThree: Boolean;
    SupportsPatternFour: Boolean;
    { TRAINING_AUX_RD_INTERVAL's channel equalization wait (us). }
    EqualizationDelay: LongWord;
    { An eDP 1.4 sink's DP_SUPPORTED_LINK_RATES (kHz, as read); with any,
      the rate is set by its index (use_rate_select). }
    RateTableCount: LongWord;
    RateTable: array[0..MaximumDpSinkRates - 1] of LongWord;
  end;

  TDpTrainingResult = record
    Trained: Boolean;
    LinkRate: LongWord;
    Lanes: LongWord;
    Levels: TDpLaneLevels;
    Attempts: LongWord;
    { Where it failed last: 'clock recovery', 'channel equalization',
      'source', 'DPCD'. }
    FailedStep: PChar;
  end;

{ Trains the link, starting at the source's and sink's highest common
  rate and lanes and falling back as i915 does. SourceMaximumRate: the
  source's limit (kHz, 810000 for ADL-P's combo PHY). }
procedure TrainDpLink(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  SourceMaximumRate, SourceMaximumLanes: LongWord; out Outcome: TDpTrainingResult);
{ One rate and lane count only; True if trained. }
function TrainDpLinkAt(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  LinkRate, Lanes: LongWord; var Outcome: TDpTrainingResult): Boolean;
{ The index of LinkRate in the sink's rate table; -1 if not there. }
function DpRateIndex(const Sink: TDpSinkCapabilities; LinkRate: LongWord): LongInt;
{ The fallback after a failure at LinkRate/Lanes; False when none is left. }
function NextDpFallback(var LinkRate, Lanes: LongWord; MaximumRate: LongWord): Boolean;
{ drm_dp_channel_eq_ok on DP_LANE0_1_STATUS onwards (the lanes' status
  and DP_LANE_ALIGN_STATUS_UPDATED). }
function ChannelEqualized(const Status: array of Byte; Lanes: LongWord): Boolean;

implementation

const
  Rates: array[0..3] of LongWord = (162000, 270000, 540000, 810000);
  ClockRecoveryDelay = 100;
  TriesAtOneVoltage = 5;
  MaximumClockRecoveryLoops = 10;
  EqualizationTries = 5;
  LaneCrDone = $1;
  LaneChannelEqDone = $2;
  LaneSymbolLocked = $4;
  InterlaneAlignDone = $1;
  MaxSwingReached = $4;
  MaxPreEmphasisReached = $20;

function LaneStatusOf(const Status: array of Byte; Lane: LongWord): Byte;
begin
  Result := (Status[Lane div 2] shr ((Lane and 1) * 4)) and $F;
end;

function ClockRecoveryDone(const Status: array of Byte; Lanes: LongWord): Boolean;
var
  Lane: Integer;
begin
  for Lane := 0 to Lanes - 1 do
    if (LaneStatusOf(Status, Lane) and LaneCrDone) = 0 then
      Exit(False);
  Result := True;
end;

function ChannelEqualized(const Status: array of Byte; Lanes: LongWord): Boolean;
var
  Lane: Integer;
begin
  if (Status[DpcdAlignStatus - DpcdLaneStatus] and InterlaneAlignDone) = 0 then
    Exit(False);
  for Lane := 0 to Lanes - 1 do
    if (LaneStatusOf(Status, Lane) and (LaneCrDone or LaneChannelEqDone or LaneSymbolLocked)) <>
       (LaneCrDone or LaneChannelEqDone or LaneSymbolLocked) then
      Exit(False);
  Result := True;
end;

{ The levels the sink asks for (the highest of all lanes for every lane,
  as intel_dp_get_adjust_train does on these PHYs), with the max flags. }
procedure TakeAdjustRequest(const Status: array of Byte; Lanes: LongWord; var Levels: TDpLaneLevels);
var
  Lane: Integer;
  Request: Byte;
  Swing: Byte;
  Emphasis: Byte;
  HighestSwing: Byte;
  HighestEmphasis: Byte;
begin
  HighestSwing := 0;
  HighestEmphasis := 0;
  for Lane := 0 to Lanes - 1 do
  begin
    Request := (Status[DpcdAdjustRequest - DpcdLaneStatus + Lane div 2] shr ((Lane and 1) * 4)) and $F;
    Swing := Request and 3;
    Emphasis := (Request shr 2) and 3;
    if Swing > HighestSwing then
      HighestSwing := Swing;
    if Emphasis > HighestEmphasis then
      HighestEmphasis := Emphasis;
  end;
  { Swing plus pre-emphasis at most 3. }
  if HighestSwing + HighestEmphasis > 3 then
    HighestEmphasis := 3 - HighestSwing;
  for Lane := 0 to MaximumDpLanes - 1 do
  begin
    Levels[Lane] := HighestSwing or (HighestEmphasis shl 3);
    if HighestSwing = MaximumVoltageSwing then
      Levels[Lane] := Levels[Lane] or MaxSwingReached;
    if HighestEmphasis = 3 - HighestSwing then
      Levels[Lane] := Levels[Lane] or MaxPreEmphasisReached;
  end;
end;

function WriteLevels(const Callbacks: TDpTrainingCallbacks; Pattern: Byte; const Levels: TDpLaneLevels;
  Lanes: LongWord): Boolean;
var
  Data: array[0..MaximumDpLanes] of Byte;
  Lane: Integer;
begin
  Data[0] := Pattern;
  for Lane := 0 to Lanes - 1 do
    Data[1 + Lane] := Levels[Lane];
  Result := Callbacks.WriteDpcd(Callbacks.Context, DpcdTrainingPatternSet, @Data[0], 1 + Lanes);
end;

function ReadStatus(const Callbacks: TDpTrainingCallbacks; out Status: array of Byte): Boolean;
begin
  Result := Callbacks.ReadDpcd(Callbacks.Context, DpcdLaneStatus, @Status[0], 6);
end;

function ClockRecovery(const Callbacks: TDpTrainingCallbacks; Lanes: LongWord; var Levels: TDpLaneLevels;
  var Outcome: TDpTrainingResult): Boolean;
var
  Status: array[0..5] of Byte;
  Loops: LongInt;
  SameVoltage: LongInt;
  PreviousSwing: Byte;
  Lane: LongInt;
begin
  Result := False;
  for Lane := 0 to MaximumDpLanes - 1 do
    Levels[Lane] := 0;
  Callbacks.SetSource(Callbacks.Context, PatternOne, Levels);
  if not WriteLevels(Callbacks, PatternOne or DpcdScramblingDisable, Levels, Lanes) then
  begin
    Outcome.FailedStep := 'DPCD';
    Exit;
  end;
  SameVoltage := 0;
  for Loops := 1 to MaximumClockRecoveryLoops do
  begin
    Callbacks.Delay(Callbacks.Context, ClockRecoveryDelay);
    if not ReadStatus(Callbacks, Status) then
    begin
      Outcome.FailedStep := 'DPCD';
      Exit;
    end;
    if ClockRecoveryDone(Status, Lanes) then
      Exit(True);
    if (Levels[0] and MaxSwingReached) <> 0 then
      Break;
    PreviousSwing := Levels[0] and 3;
    TakeAdjustRequest(Status, Lanes, Levels);
    if (Levels[0] and 3) = PreviousSwing then
    begin
      Inc(SameVoltage);
      if SameVoltage >= TriesAtOneVoltage then
        Break;
    end
    else
      SameVoltage := 0;
    Callbacks.SetSource(Callbacks.Context, PatternOne, Levels);
    if not WriteLevels(Callbacks, PatternOne or DpcdScramblingDisable, Levels, Lanes) then
    begin
      Outcome.FailedStep := 'DPCD';
      Exit;
    end;
  end;
  Outcome.FailedStep := 'clock recovery';
end;

{ intel_dp_training_pattern: the highest pattern source and sink both
  have, at any rate (Sink's flags carry the source's support too). }
function EqualizationPattern(const Sink: TDpSinkCapabilities): LongWord;
begin
  if Sink.SupportsPatternFour then
    Result := PatternFour
  else if Sink.SupportsPatternThree then
    Result := PatternThree
  else
    Result := PatternTwo;
end;

function ChannelEqualization(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  LinkRate, Lanes: LongWord; var Levels: TDpLaneLevels; var Outcome: TDpTrainingResult): Boolean;
var
  Pattern: LongWord;
  DpcdPattern: Byte;
  Status: array[0..5] of Byte;
  Try_: LongInt;
  Delay: LongWord;
begin
  Result := False;
  Pattern := EqualizationPattern(Sink);
  DpcdPattern := Pattern;
  { TPS4 is sent scrambled; the others with scrambling off. }
  if Pattern <> PatternFour then
    DpcdPattern := DpcdPattern or DpcdScramblingDisable;
  Callbacks.SetSource(Callbacks.Context, Pattern, Levels);
  if not WriteLevels(Callbacks, DpcdPattern, Levels, Lanes) then
  begin
    Outcome.FailedStep := 'DPCD';
    Exit;
  end;
  Delay := Sink.EqualizationDelay;
  if Delay = 0 then
    Delay := 400;
  for Try_ := 1 to EqualizationTries do
  begin
    Callbacks.Delay(Callbacks.Context, Delay);
    if not ReadStatus(Callbacks, Status) then
    begin
      Outcome.FailedStep := 'DPCD';
      Exit;
    end;
    if not ClockRecoveryDone(Status, Lanes) then
      Break;
    if ChannelEqualized(Status, Lanes) then
      Exit(True);
    TakeAdjustRequest(Status, Lanes, Levels);
    Callbacks.SetSource(Callbacks.Context, Pattern, Levels);
    if not WriteLevels(Callbacks, DpcdPattern, Levels, Lanes) then
    begin
      Outcome.FailedStep := 'DPCD';
      Exit;
    end;
  end;
  Outcome.FailedStep := 'channel equalization';
end;

function DpRateIndex(const Sink: TDpSinkCapabilities; LinkRate: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Sink.RateTableCount) - 1 do
    if Sink.RateTable[Index] = LinkRate then
      Exit(Index);
  Result := -1;
end;

{ intel_dp_link_training_set_bw: LINK_BW_SET and LANE_COUNT_SET, or for
  a sink with a rate table LANE_COUNT_SET then LINK_RATE_SET (an eDP 1.4
  sink ignores LINK_RATE_SET once LINK_BW_SET is written). }
function WriteLinkSettings(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  LinkRate, Lanes: LongWord): Boolean;
var
  Data: array[0..1] of Byte;
  Index: LongInt;
begin
  Data[1] := Lanes;
  if Sink.EnhancedFraming then
    Data[1] := Data[1] or DpcdEnhancedFraming;
  if Sink.RateTableCount = 0 then
  begin
    Data[0] := LinkRate div 27000;
    Exit(Callbacks.WriteDpcd(Callbacks.Context, DpcdLinkBandwidthSet, @Data[0], 2));
  end;
  { intel_dp_rate_select: index 0 when the rate is not in the table. }
  Index := DpRateIndex(Sink, LinkRate);
  if Index < 0 then
    Index := 0;
  Data[0] := Byte(Index);
  Result := Callbacks.WriteDpcd(Callbacks.Context, DpcdLaneCountSet, @Data[1], 1) and
    Callbacks.WriteDpcd(Callbacks.Context, DpcdLinkRateSet, @Data[0], 1);
end;

function TrainDpLinkAt(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  LinkRate, Lanes: LongWord; var Outcome: TDpTrainingResult): Boolean;
var
  Levels: TDpLaneLevels;
  Off: Byte;
begin
  Result := False;
  Inc(Outcome.Attempts);
  if not Callbacks.SetLink(Callbacks.Context, LinkRate, Lanes) then
  begin
    Outcome.FailedStep := 'source';
    Exit;
  end;
  if not WriteLinkSettings(Callbacks, Sink, LinkRate, Lanes) then
  begin
    Outcome.FailedStep := 'DPCD';
    Exit;
  end;
  Result := ClockRecovery(Callbacks, Lanes, Levels, Outcome) and
    ChannelEqualization(Callbacks, Sink, LinkRate, Lanes, Levels, Outcome);
  { Training off on both sides, trained or not. }
  Off := PatternNone;
  Callbacks.WriteDpcd(Callbacks.Context, DpcdTrainingPatternSet, @Off, 1);
  Callbacks.SetSource(Callbacks.Context, PatternNone, Levels);
  if Result then
  begin
    Outcome.Trained := True;
    Outcome.LinkRate := LinkRate;
    Outcome.Lanes := Lanes;
    Outcome.Levels := Levels;
    Outcome.FailedStep := nil;
  end;
end;

function NextDpFallback(var LinkRate, Lanes: LongWord; MaximumRate: LongWord): Boolean;
var
  Index: LongInt;
begin
  { A lower rate at the same lanes first. }
  for Index := High(Rates) downto 0 do
    if Rates[Index] < LinkRate then
    begin
      LinkRate := Rates[Index];
      Exit(True);
    end;
  { Then fewer lanes at the highest rate. }
  if Lanes > 1 then
  begin
    Lanes := Lanes div 2;
    LinkRate := MaximumRate;
    Exit(True);
  end;
  Result := False;
end;

procedure TrainDpLink(const Callbacks: TDpTrainingCallbacks; const Sink: TDpSinkCapabilities;
  SourceMaximumRate, SourceMaximumLanes: LongWord; out Outcome: TDpTrainingResult);
var
  MaximumRate: LongWord;
  Rate: LongWord;
  Lanes: LongWord;
  Index: LongInt;
begin
  Outcome.Trained := False;
  Outcome.LinkRate := 0;
  Outcome.Lanes := 0;
  Outcome.Attempts := 0;
  Outcome.FailedStep := nil;
  MaximumRate := 0;
  for Index := 0 to High(Rates) do
    if (Rates[Index] <= Sink.MaximumLinkRate) and (Rates[Index] <= SourceMaximumRate) then
      MaximumRate := Rates[Index];
  if MaximumRate = 0 then
  begin
    Outcome.FailedStep := 'source';
    Exit;
  end;
  Lanes := Sink.MaximumLanes;
  if SourceMaximumLanes < Lanes then
    Lanes := SourceMaximumLanes;
  if Lanes = 0 then
    Exit;
  Rate := MaximumRate;
  repeat
    if TrainDpLinkAt(Callbacks, Sink, Rate, Lanes, Outcome) then
      Exit;
  until not NextDpFallback(Rate, Lanes, MaximumRate);
end;

end.
