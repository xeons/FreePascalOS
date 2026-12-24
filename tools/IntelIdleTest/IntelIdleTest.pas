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
  Host test of the Intel per-model idle states (make intel-idle-test):
  the model list against Linux's intel_idle_ids, the states chosen for
  Gemini Lake, Alder Lake (S and L), Sky Lake S/H, Bay Trail and the
  Xeons, the models without a table (Tiger Lake: the firmware's _CST;
  Tremont: _CST with C1E promotion off), CPUID 5's sub-state filter,
  the check against _CST (full and partial hint matches, states always
  enabled, a _CST with port states not used for it), the clock and
  timer rules, the start-up updates (IRTL, Sky Lake's C8/C9, PC6 off,
  Ivy Town's packages) and the IRTL conversion. Prints each failure and
  exits 1 if there was one.
}
program IntelIdleTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  Kernel.IdleStateDefinitions,
  Kernel.Arch.IntelIdleDefinitions,
  Kernel.Arch.IntelIdleModels,
  Kernel.Arch.IntelIdleSelection;

const
  { Two sub-states for every MWAIT C-state C1 to C7. }
  AllSubStates = $22222220;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

function BaseFacts: TIntelIdleFacts;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.SubStates := AllSubStates;
  Result.ClockRunsInDeepIdle := True;
  Result.TimerKeepsRunning := True;
  Result.PackageCount := 1;
  { No package limit (111b): PC6 allowed. }
  Result.PackageCStateControl := 7;
end;

function NoHints: TIntelIdleFirmwareHints;
begin
  FillChar(Result, SizeOf(Result), 0);
end;

function ModelOf(Model: LongWord): PIntelIdleModel;
begin
  Result := FindIntelIdleModel(6, Model);
  if Result = nil then
  begin
    WriteLn('FAIL: no entry for model ', IntToHex(Model, 2));
    Inc(Failures);
    Halt(1);
  end;
end;

{ The states as "name exit/residency" in microseconds, comma separated. }
function Describe(constref States: array of TIdleState; Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Count - 1 do
  begin
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + PChar(@States[Index].Name[0]) + ' ' +
      IntToStr(States[Index].ExitLatencyNanoseconds div 1000) + '/' +
      IntToStr(States[Index].TargetResidencyNanoseconds div 1000);
  end;
end;

function Select(Model: LongWord; constref Facts: TIntelIdleFacts; constref Hints: TIntelIdleFirmwareHints;
  out States: array of TIdleState): Integer;
begin
  FillChar(States[0], SizeOf(TIdleState) * Length(States), 0);
  Result := SelectIntelIdleStates(ModelOf(Model)^, Facts, Hints, States);
end;

procedure CheckStates(Model: LongWord; constref Facts: TIntelIdleFacts; constref Hints: TIntelIdleFirmwareHints;
  const Expected, What: string);
var
  States: array[0..MaximumIntelIdleEntries - 1] of TIdleState;
  Count: Integer;
  Got: string;
begin
  Count := Select(Model, Facts, Hints, States);
  Got := Describe(States, Count);
  Check(Got = Expected, What + ': got [' + Got + '], expected [' + Expected + ']');
end;

procedure TestModelList;
const
  { intel_idle_ids, family 6, in Linux's order. }
  Listed: array[0..52] of LongWord = (
    $1A, $1E, $1F, $25, $2C, $2E, $1C, $26, $2F, $2A, $2D, $36, $37, $4A, $4C, $3A, $3E, $3C, $3F, $45,
    $46, $4D, $3D, $47, $4F, $56, $4E, $5E, $8E, $9E, $55, $6A, $6C, $97, $9A, $AA, $CC, $BE, $8F, $CF,
    $AD, $AE, $57, $85, $5C, $7A, $5F, $96, $9C, $86, $B6, $AF, $DD);
  { Models intel_idle does not list: the firmware's _CST. }
  NotListed: array[0..9] of LongWord = ($8C, $8D, $A5, $A6, $A7, $B7, $BA, $BF, $C6, $BD);
var
  Index: Integer;
  Model: PIntelIdleModel;
  Entry: Integer;
begin
  for Index := Low(Listed) to High(Listed) do
  begin
    Model := FindIntelIdleModel(6, Listed[Index]);
    Check(Model <> nil, 'model ' + IntToHex(Listed[Index], 2) + ' is listed');
    if (Model = nil) or (Model^.Processor^.Entries = nil) then
      Continue;
    Check(Model^.Processor^.Count <= MaximumIntelIdleEntries, 'model ' + IntToHex(Listed[Index], 2) + ' table fits');
    for Entry := 0 to Integer(Model^.Processor^.Count) - 1 do
      Check(StrLen(Model^.Processor^.Entries[Entry].Name) + Length(' (MWAIT)') < IdleStateNameCapacity,
        'model ' + IntToHex(Listed[Index], 2) + ' names fit');
  end;
  for Index := Low(NotListed) to High(NotListed) do
    Check(FindIntelIdleModel(6, NotListed[Index]) = nil, 'model ' + IntToHex(NotListed[Index], 2) + ' has no entry');
  Check(FindIntelIdleModel(15, $7A) = nil, 'only family 6');
  { Tremont: listed, no table, C1E promotion off. }
  Model := FindIntelIdleModel(6, $9C);
  Check((Model <> nil) and (Model^.Processor^.Entries = nil) and
    ((Model^.Processor^.Attributes and IntelIdleNoC1EPromotion) <> 0), 'Jasper Lake: no table, C1E promotion off');
  { Attributes as Linux's idle_cpu records. }
  Check(ModelOf($1E)^.Processor^.AutoDemotionBits = (QWord(1) shl 25) or (QWord(1) shl 26),
    'Nehalem clears C1 and C3 auto-demotion');
  Check(ModelOf($26)^.Processor^.AutoDemotionBits = QWord(1) shl 25, 'Lincroft clears C6 auto-demotion');
  Check(ModelOf($97)^.Processor^.Attributes = 0, 'Alder Lake: C1E promotion kept, _CST ignored');
  Check(ModelOf($7A)^.Processor^.Attributes = IntelIdleNoC1EPromotion, 'Gemini Lake: C1E promotion off');
  Check(ModelOf($8F)^.Processor^.Attributes = IntelIdleNoC1EPromotion or IntelIdleC1Demotion or
    IntelIdleChecksFirmware, 'Sapphire Rapids attributes');
  Check(ModelOf($57)^.Processor^.Attributes = IntelIdleChecksFirmware, 'Knights Landing attributes');
end;

procedure TestClientModels;
var
  Facts: TIntelIdleFacts;
begin
  Facts := BaseFacts;
  CheckStates($7A, Facts, NoHints,
    'C1E (MWAIT) 10/20, C6 (MWAIT) 133/133, C7s (MWAIT) 155/155, C8 (MWAIT) 1000/1000, ' +
    'C9 (MWAIT) 2000/2000, C10 (MWAIT) 10000/10000', 'Gemini Lake');
  { The IRTL MSRs: PC6 64 x 1024 ns, PC10 3 x 1 ms (unit 4, 1048576 ns). }
  Facts.ResponseLimits[0] := (2 shl 10) or 64;
  Facts.ResponseLimits[4] := (4 shl 10) or 3;
  CheckStates($7A, Facts, NoHints,
    'C1E (MWAIT) 10/20, C6 (MWAIT) 65/65, C7s (MWAIT) 155/155, C8 (MWAIT) 1000/1000, ' +
    'C9 (MWAIT) 2000/2000, C10 (MWAIT) 3145/3145', 'Gemini Lake with IRTL set');
  { CPUID 5 without MWAIT C7 sub-states: no C10. }
  Facts := BaseFacts;
  Facts.SubStates := AllSubStates and $0FFFFFFF;
  CheckStates($7A, Facts, NoHints,
    'C1E (MWAIT) 10/20, C6 (MWAIT) 133/133, C7s (MWAIT) 155/155, C8 (MWAIT) 1000/1000, C9 (MWAIT) 2000/2000',
    'Gemini Lake without C7 sub-states');
  Facts.SubStates := $00000020;
  CheckStates($7A, Facts, NoHints, 'C1E (MWAIT) 10/20', 'Gemini Lake with C1 sub-states only');

  Facts := BaseFacts;
  CheckStates($97, Facts, NoHints,
    'C1E (MWAIT) 2/4, C6 (MWAIT) 220/600, C8 (MWAIT) 280/800, C10 (MWAIT) 680/2000', 'Alder Lake S');
  CheckStates($9A, Facts, NoHints,
    'C1E (MWAIT) 2/4, C6 (MWAIT) 170/500, C8 (MWAIT) 200/600, C10 (MWAIT) 230/700', 'Alder Lake L');
  CheckStates($AA, Facts, NoHints, 'C1E (MWAIT) 1/1, C6 (MWAIT) 140/420, C10 (MWAIT) 310/930', 'Meteor Lake L');
  CheckStates($CC, Facts, NoHints, 'C1E (MWAIT) 10/10, C6S (MWAIT) 300/300, C10 (MWAIT) 370/2500', 'Panther Lake');
  { _CST does not matter where the model does not check against it. }
  Facts := BaseFacts;
end;

procedure TestSkylake;
const
  AllSkylake = 'C1E (MWAIT) 10/20, C3 (MWAIT) 70/100, C6 (MWAIT) 85/200, C7s (MWAIT) 124/800, ' +
    'C8 (MWAIT) 200/800, C9 (MWAIT) 480/5000, C10 (MWAIT) 890/5000';
  WithoutC8C9 = 'C1E (MWAIT) 10/20, C3 (MWAIT) 70/100, C6 (MWAIT) 85/200, C7s (MWAIT) 124/800, ' +
    'C10 (MWAIT) 890/5000';
var
  Facts: TIntelIdleFacts;
begin
  Facts := BaseFacts;
  CheckStates($5E, Facts, NoHints, AllSkylake, 'Sky Lake S/H, package limit not PC10');
  Facts.PackageCStateControl := 8;
  CheckStates($5E, Facts, NoHints, WithoutC8C9, 'Sky Lake S/H, PC10 allowed: C8 and C9 left out');
  CheckStates($4E, Facts, NoHints, AllSkylake, 'Sky Lake L has no such update');
  Facts.SgxPresent := True;
  CheckStates($5E, Facts, NoHints, WithoutC8C9, 'Sky Lake S/H, SGX present but off');
  Facts.FeatureControl := QWord(1) shl 18;
  CheckStates($5E, Facts, NoHints, AllSkylake, 'Sky Lake S/H, SGX enabled');
  Facts := BaseFacts;
  Facts.PackageCStateControl := 8;
  Facts.SubStates := AllSubStates and $0FFFFFFF;
  CheckStates($5E, Facts, NoHints,
    'C1E (MWAIT) 10/20, C3 (MWAIT) 70/100, C6 (MWAIT) 85/200, C7s (MWAIT) 124/800, C8 (MWAIT) 200/800, ' +
    'C9 (MWAIT) 480/5000', 'Sky Lake S/H without PC10 in CPUID 5');
  Facts := BaseFacts;
  Facts.PackageCStateControl := 8;
  Facts.LimitSet := True;
  Facts.Limit := 7;
  CheckStates($5E, Facts, NoHints,
    'C1E (MWAIT) 10/20, C3 (MWAIT) 70/100, C6 (MWAIT) 85/200, C7s (MWAIT) 124/800', 'Sky Lake S/H, maxcstate=7');
end;

procedure TestAtom;
var
  Facts: TIntelIdleFacts;
begin
  Facts := BaseFacts;
  CheckStates($37, Facts, NoHints,
    'C6N (MWAIT) 300/275, C6S (MWAIT) 500/560, C7 (MWAIT) 1200/4000, C7S (MWAIT) 10000/20000', 'Bay Trail');
  CheckStates($4C, Facts, NoHints,
    'C6N (MWAIT) 80/275, C6S (MWAIT) 200/560, C7 (MWAIT) 1200/4000, C7S (MWAIT) 10000/20000', 'Cherry Trail');
  { Bonnell's first state is MWAIT 00h (named C1E): HLT stands for it. }
  CheckStates($1C, Facts, NoHints, 'C2 (MWAIT) 20/80, C4 (MWAIT) 100/400, C6 (MWAIT) 140/560', 'Bonnell');
  CheckStates($BE, Facts, NoHints,
    'C1E (MWAIT) 2/4, C6 (MWAIT) 195/585, C8 (MWAIT) 260/1040, C10 (MWAIT) 660/1980', 'Alder Lake N');
end;

procedure TestFirmwareCheck;
var
  Facts: TIntelIdleFacts;
  Hints: TIntelIdleFirmwareHints;
  Listed: array[0..3] of TFirmwareIdleEntry;
begin
  Facts := BaseFacts;
  CheckStates($55, Facts, NoHints, 'C1E (MWAIT) 10/20, C6 (MWAIT) 133/600', 'Sky Lake X without _CST');
  FillChar(Listed, SizeOf(Listed), 0);
  Listed[0].CStateType := 2;
  Listed[0].Entry := FirmwareIdleEntryMonitorWait;
  Listed[0].Parameter := $10;
  CollectFirmwareHints(Listed, 1, Facts, Hints);
  Check((Hints.Count = 1) and (Hints.Hints[0] = $10), 'hints collected');
  CheckStates($55, Facts, Hints, 'C1E (MWAIT) 10/20', 'Sky Lake X, _CST without C6: C6 off, C1E always on');
  Listed[1] := Listed[0];
  Listed[1].Parameter := $20;
  CollectFirmwareHints(Listed, 2, Facts, Hints);
  CheckStates($55, Facts, Hints, 'C1E (MWAIT) 10/20, C6 (MWAIT) 133/600', 'Sky Lake X, _CST with C6');
  { A port state in _CST: not checked against (intel_idle_cst_usable). }
  Listed[1].Entry := FirmwareIdleEntryPortRead;
  Listed[1].Parameter := $414;
  Check(not FirmwareStatesAllMonitorWait(Listed, 2, Facts), 'a port state makes _CST unusable');
  CollectFirmwareHints(Listed, 2, Facts, Hints);
  Check(Hints.Count = 0, 'no hints from an unusable _CST');
  CheckStates($55, Facts, Hints, 'C1E (MWAIT) 10/20, C6 (MWAIT) 133/600', 'Sky Lake X, unusable _CST');
  { ... unless maxcstate= stops before it. }
  Listed[1].CStateType := 3;
  Facts.LimitSet := True;
  Facts.Limit := 2;
  Check(FirmwareStatesAllMonitorWait(Listed, 2, Facts), 'a port state past maxcstate= does not count');
  Check(not FirmwareStatesAllMonitorWait(Listed, 0, Facts), 'an empty _CST is not usable');
  { Models that do not check: _CST changes nothing. }
  Facts := BaseFacts;
  Listed[0].Parameter := $60;
  CollectFirmwareHints(Listed, 1, Facts, Hints);
  CheckStates($9A, Facts, Hints,
    'C1E (MWAIT) 2/4, C6 (MWAIT) 170/500, C8 (MWAIT) 200/600, C10 (MWAIT) 230/700', 'Alder Lake L ignores _CST');

  { Partial hint match: Granite Rapids' C6 (20h) and C6P (21h). }
  Hints := NoHints;
  Hints.Count := 1;
  Hints.Hints[0] := $21;
  Check(FirmwareListsHint(IntelIdlePartialHintMatch, $20, Hints), 'partial match ignores the sub-state');
  Check(not FirmwareListsHint(0, $20, Hints), 'full match does not');
  CheckStates($AD, Facts, Hints, 'C1E (MWAIT) 4/4, C6 (MWAIT) 170/650, C6P (MWAIT) 210/1000',
    'Granite Rapids, _CST C6 21h');
  Hints.Hints[0] := $10;
  CheckStates($AD, Facts, Hints, 'C1E (MWAIT) 4/4', 'Granite Rapids, _CST without C6');
  Facts.PackageCStateControl := 1;
  CheckStates($AD, Facts, NoHints, 'C1E (MWAIT) 4/4, C6 (MWAIT) 170/650', 'Granite Rapids, PC6 off: C6P dropped');
  CheckStates($AF, Facts, NoHints, 'C1E (MWAIT) 2/10, C6S (MWAIT) 270/700', 'Sierra Forest, PC6 off');
end;

procedure TestServerUpdates;
var
  Facts: TIntelIdleFacts;
begin
  Facts := BaseFacts;
  CheckStates($3E, Facts, NoHints, 'C1E (MWAIT) 10/80, C3 (MWAIT) 59/156, C6 (MWAIT) 82/300', 'Ivy Town, 1 package');
  Facts.PackageCount := 3;
  CheckStates($3E, Facts, NoHints, 'C1E (MWAIT) 10/250, C3 (MWAIT) 59/300, C6 (MWAIT) 84/400', 'Ivy Town, 3 packages');
  Facts.PackageCount := 8;
  CheckStates($3E, Facts, NoHints, 'C1E (MWAIT) 10/500, C3 (MWAIT) 59/600, C6 (MWAIT) 88/700', 'Ivy Town, 8 packages');
  Facts := BaseFacts;
  Facts.PackageCStateControl := 1;
  CheckStates($55, Facts, NoHints, 'C1E (MWAIT) 10/20, C6 (MWAIT) 92/276', 'Sky Lake X, PC6 off');
  CheckStates($8F, Facts, NoHints, 'C1E (MWAIT) 2/4, C6 (MWAIT) 190/600', 'Sapphire Rapids, PC6 off');
  Facts.PackageCStateControl := 2;
  CheckStates($8F, Facts, NoHints, 'C1E (MWAIT) 2/4, C6 (MWAIT) 290/800', 'Sapphire Rapids, PC6 allowed');
  CheckStates($57, Facts, NoHints, 'C6 (MWAIT) 120/500', 'Knights Landing');
end;

procedure TestClockAndTimer;
var
  Facts: TIntelIdleFacts;
  States: array[0..MaximumIntelIdleEntries - 1] of TIdleState;
  Count: Integer;
begin
  { A counter that stops in deep states: C1E and C3 (hint 10h, Linux's
    "deeper than C2" starts at 20h) stay. }
  Facts := BaseFacts;
  Facts.ClockRunsInDeepIdle := False;
  CheckStates($1E, Facts, NoHints, 'C1E (MWAIT) 10/20, C3 (MWAIT) 20/80', 'Nehalem, clock stops in deep idle');
  { No ARAT: everything deeper than C1 by its hint stops the timer. }
  Facts := BaseFacts;
  Facts.TimerKeepsRunning := False;
  Count := Select($1E, Facts, NoHints, States);
  Check(Count = 3, 'Nehalem has three deep states');
  Check((States[0].Flags and IdleStateStopsTimer) = 0, 'C1E keeps the timer');
  Check((States[1].Flags and IdleStateStopsTimer) <> 0, 'C3 stops the timer without ARAT');
  Check((States[2].Flags and IdleStateStopsTimer) <> 0, 'C6 stops the timer without ARAT');
  Check((States[0].Flags and IdleStateFlushesTlb) = 0, 'C1E keeps the TLB');
  Check((States[1].Flags and IdleStateFlushesTlb) <> 0, 'C3 flushes the TLB');
  Check(States[2].Method = IdleMethodMonitorWait, 'MWAIT states');
  Check(States[2].Parameter = $20, 'C6 hint');
  Facts.TimerKeepsRunning := True;
  Count := Select($1E, Facts, NoHints, States);
  Check((States[2].Flags and IdleStateStopsTimer) = 0, 'ARAT: C6 keeps the timer');
  { maxcstate= by C-state number. }
  Facts := BaseFacts;
  Facts.LimitSet := True;
  Facts.Limit := 6;
  CheckStates($7A, Facts, NoHints, 'C1E (MWAIT) 10/20, C6 (MWAIT) 133/133', 'Gemini Lake, maxcstate=6');
  Facts.Limit := 0;
  Check(Select($7A, Facts, NoHints, States) = 0, 'maxcstate=0: no deep states');
end;

procedure TestNoTable;
var
  Facts: TIntelIdleFacts;
  Entries: array[0..MaximumIntelIdleEntries - 1] of TIntelIdleEntry;
  States: array[0..MaximumIntelIdleEntries - 1] of TIdleState;
begin
  Facts := BaseFacts;
  Check(PrepareIntelIdleEntries(ModelOf($96)^, Facts, Entries) = 0, 'Elkhart Lake has no table');
  Check(Select($9C, Facts, NoHints, States) = 0, 'Jasper Lake: no table states');
  Check(FindIntelIdleModel(6, $8C) = nil, 'Tiger Lake L: the firmware''s _CST');
  Check(FindIntelIdleModel(6, $B7) = nil, 'Raptor Lake: the firmware''s _CST');
end;

procedure TestConversions;
begin
  Check(IrtlToMicroseconds(0) = 0, 'IRTL 0 is not set');
  Check(IrtlToMicroseconds(1) = 0, 'IRTL 1 ns rounds down to 0');
  Check(IrtlToMicroseconds((1 shl 10) or 1000) = 32, 'IRTL 1000 x 32 ns');
  Check(IrtlToMicroseconds((5 shl 10) or 1) = 33554, 'IRTL 1 x 32 ms');
  Check(IrtlToMicroseconds((6 shl 10) or 1000) = 0, 'IRTL unit 6 is none');
  Check(IrtlToMicroseconds($8000 or (2 shl 10) or $3FF) = 1047, 'IRTL valid bit ignored, 1023 x 1024 ns');
  Check(IntelIdleStateNumber('C10') = 10, 'C10 is 10');
  Check(IntelIdleStateNumber('C6SP') = 6, 'C6SP is 6');
  Check(IntelIdleStateNumber('C7s') = 7, 'C7s is 7');
  Check(IntelIdleStateNumber('C1E') = 1, 'C1E is 1');
  Check(IntelIdleHintIsSupported($60, $20000000), 'hint 60h needs MWAIT C7 sub-states');
  Check(not IntelIdleHintIsSupported($60, $0FFFFFFF), 'hint 60h without them');
  Check(IntelIdleHintIsSupported($01, $00000010), 'hint 01h needs MWAIT C1 sub-states');
  Check(IntelIdleHintIsSupported($58, $01000000), 'hint 58h needs MWAIT C6 sub-states');
end;

begin
  TestModelList;
  TestClientModels;
  TestSkylake;
  TestAtom;
  TestFirmwareCheck;
  TestServerUpdates;
  TestClockAndTimer;
  TestNoTable;
  TestConversions;
  WriteLn('intel idle: ', Checks - Failures, ' of ', Checks, ' checks passed');
  if Failures > 0 then
    Halt(1);
end.
