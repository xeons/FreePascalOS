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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A zone of the time zone database (Sys.ZoneRules) turned into the
  moments its clocks change, as zic does it.

  Era by era, year by year, the rules of the era's set that apply in a
  year take effect in the order of their moments, each moment worked
  out with the standard offset and daylight saving in force just
  before; an era begins at the previous one's UNTIL with the offset its
  rules last set before then (or no daylight saving), and the moments
  that change nothing are dropped (zic's writezone).

  The table runs to the year after the last year any of the last era's
  rules names; later moments (to the year 275760 and beyond) come from
  the last era's rules that run on for ever ("max"), worked out for the
  years around the moment asked about, so the table stays small.

  Times are seconds since 1970-01-01 UTC, offsets seconds east of UTC.
}
unit Sys.ZoneTransitions;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Sys.ZoneRules;

type
  { The clocks from one moment on. }
  TZoneState = record
    Offset: LongInt;
    IsDaylight: Boolean;
    Abbreviation: string;
  end;

  TZoneTransition = record
    At: Int64;
    State: TZoneState;
  end;
  TZoneTransitions = array of TZoneTransition;

  TCompiledZone = class
  private
    FInitial: TZoneState;
    FTransitions: TZoneTransitions;
    { Moments from here on come from the last era's rules. }
    FTableLimit: Int64;
    FHasFinalRules: Boolean;
    FFinalEra: TZoneEra;
    FFinalRules: array of TZoneRule;
    FFinalAbbreviations: array of string;
    procedure FinalTransitionsAround(Year: LongInt; out Transitions: TZoneTransitions);
    function StateBefore(const Transitions: TZoneTransitions; Index: Integer): TZoneState;
    function YearOfMoment(Time: Int64): LongInt;
  public
    constructor Create(Database: TZoneDatabase; ZoneIndex: LongInt);
    function StateAt(Time: Int64): TZoneState;
    function OffsetAt(Time: Int64): LongInt;
    { The first change of the UTC offset after Time (strictly). }
    function NextOffsetChange(Time: Int64; out At: Int64): Boolean;
    { The last change of the UTC offset before Time (strictly). }
    function PreviousOffsetChange(Time: Int64; out At: Int64): Boolean;
    { The moment the clocks show Local (seconds counted as if UTC): in
      the hour that comes twice the earlier, in the hour skipped as if
      the offset before it went on. }
    function LocalToUniversal(Local: Int64): Int64;
    property Transitions: TZoneTransitions read FTransitions;
    property Initial: TZoneState read FInitial;
  end;

{ The abbreviation an era's FORMAT gives with that much saved and those
  letters (zic's doabbr). }
function ZoneAbbreviation(const Era: TZoneEra; Save: LongInt; IsDaylight: Boolean; const Letters: string): string;

implementation

uses
  Runtime.Time;

const
  SecondsPerDay = 86400;

function TwoDigits(Value: LongInt): string;
begin
  Result := Chr(Ord('0') + (Value div 10) mod 10) + Chr(Ord('0') + Value mod 10);
end;

{ "+05", "+0530", "-0330", "+054510" (zic's %z). }
function OffsetAbbreviation(Offset: LongInt): string;
var
  Hours, Minutes, Seconds: LongInt;
begin
  if Offset < 0 then
  begin
    Result := '-';
    Offset := -Offset;
  end
  else
    Result := '+';
  Hours := Offset div 3600;
  Minutes := (Offset div 60) mod 60;
  Seconds := Offset mod 60;
  Result := Result + TwoDigits(Hours);
  if (Minutes <> 0) or (Seconds <> 0) then
    Result := Result + TwoDigits(Minutes);
  if Seconds <> 0 then
    Result := Result + TwoDigits(Seconds);
end;

function ZoneAbbreviation(const Era: TZoneEra; Save: LongInt; IsDaylight: Boolean; const Letters: string): string;
var
  Slash, Marker: Integer;
  Replacement: string;
begin
  Result := Era.Format;
  Slash := Pos('/', Result);
  if Slash > 0 then
  begin
    if IsDaylight then
      Result := Copy(Result, Slash + 1, Length(Result))
    else
      Result := Copy(Result, 1, Slash - 1);
    Exit;
  end;
  Marker := Pos('%', Result);
  if (Marker = 0) or (Marker = Length(Result)) then
    Exit;
  if Result[Marker + 1] = 'z' then
    Replacement := OffsetAbbreviation(Era.StandardOffset + Save)
  else if Result[Marker + 1] = 's' then
    Replacement := Letters
  else
    Exit;
  Result := Copy(Result, 1, Marker - 1) + Replacement + Copy(Result, Marker + 2, Length(Result));
end;

function SameState(const First, Second: TZoneState): Boolean;
begin
  Result := (First.Offset = Second.Offset) and (First.IsDaylight = Second.IsDaylight) and
    (First.Abbreviation = Second.Abbreviation);
end;

function MakeState(Offset: LongInt; IsDaylight: Boolean; const Abbreviation: string): TZoneState;
begin
  Result.Offset := Offset;
  Result.IsDaylight := IsDaylight;
  Result.Abbreviation := Abbreviation;
end;

{ Transitions being collected, in the order found. }
type
  TTransitionList = record
    Items: TZoneTransitions;
    Count: Integer;
  end;

procedure AddTransition(var List: TTransitionList; At: Int64; const State: TZoneState);
begin
  if List.Count = Length(List.Items) then
    SetLength(List.Items, List.Count * 2 + 32);
  List.Items[List.Count].At := At;
  List.Items[List.Count].State := State;
  Inc(List.Count);
end;

{ The rule's moment in Year, counted as if its clock were UTC. }
function RuleLocalMoment(const Rule: TZoneRule; Year: LongInt): Int64;
begin
  Result := ZoneDayToEpochDay(Year, Rule.Month, Rule.Day) * SecondsPerDay + Rule.AtTime;
end;

{ Seconds to take from a moment measured on Clock to make it UTC. }
function ClockShift(Clock: TZoneClockKind; StandardOffset, Save: LongInt): LongInt;
begin
  case Clock of
    ZoneUniversalClock: Result := 0;
    ZoneStandardClock: Result := StandardOffset;
  else
    Result := StandardOffset + Save;
  end;
end;

{ The rules of one era applied over FirstYear..LastYear (zic's
  outzone, for one zone line). Save comes in as the guess of what is
  saved before the first rule and goes out as what the last one set. }
procedure ApplyEraRules(const Era: TZoneEra; const Rules: array of TZoneRule; FirstYear, LastYear: LongInt;
  var UseStart: Boolean; StartTime: Int64; UseUntil: Boolean; var Save: LongInt; var List: TTransitionList;
  out StartOffset: LongInt; out StartAbbreviation: string);
var
  Year, RuleIndex, Earliest: LongInt;
  Pending: array of Boolean;
  Moments: array of Int64;
  UntilTime, Candidate, EarliestTime: Int64;
  Rule: TZoneRule;
  Abbreviation: string;
begin
  StartOffset := Era.StandardOffset;
  StartAbbreviation := '';
  SetLength(Pending, Length(Rules));
  SetLength(Moments, Length(Rules));
  for Year := FirstYear to LastYear do
  begin
    if UseUntil and (Year > Era.UntilYear) then
      Break;
    for RuleIndex := 0 to High(Rules) do
    begin
      Pending[RuleIndex] := (Year >= Rules[RuleIndex].FromYear) and (Year <= Rules[RuleIndex].ToYear);
      if Pending[RuleIndex] then
        Moments[RuleIndex] := RuleLocalMoment(Rules[RuleIndex], Year);
    end;
    while True do
    begin
      UntilTime := 0;
      if UseUntil then
        UntilTime := Era.UntilLocal - ClockShift(Era.UntilClock, Era.StandardOffset, Save);
      Earliest := -1;
      EarliestTime := 0;
      for RuleIndex := 0 to High(Rules) do
      begin
        if not Pending[RuleIndex] then
          Continue;
        Candidate := Moments[RuleIndex] - ClockShift(Rules[RuleIndex].AtClock, Era.StandardOffset, Save);
        if (Earliest < 0) or (Candidate < EarliestTime) then
        begin
          Earliest := RuleIndex;
          EarliestTime := Candidate;
        end;
      end;
      if Earliest < 0 then
        Break;
      Pending[Earliest] := False;
      Rule := Rules[Earliest];
      if UseUntil and (EarliestTime >= UntilTime) then
      begin
        if (StartAbbreviation = '') and (Era.StandardOffset + Rule.Save = StartOffset) then
          StartAbbreviation := ZoneAbbreviation(Era, Rule.Save, Rule.Save <> 0, Rule.Letters);
        Break;
      end;
      Save := Rule.Save;
      if UseStart and (EarliestTime = StartTime) then
        UseStart := False;
      Abbreviation := ZoneAbbreviation(Era, Rule.Save, Rule.Save <> 0, Rule.Letters);
      if UseStart then
      begin
        if EarliestTime < StartTime then
        begin
          StartOffset := Era.StandardOffset + Save;
          StartAbbreviation := Abbreviation;
          Continue;
        end;
        if (StartAbbreviation = '') and (StartOffset = Era.StandardOffset + Save) then
          StartAbbreviation := Abbreviation;
      end;
      AddTransition(List, EarliestTime, MakeState(Era.StandardOffset + Rule.Save, Rule.Save <> 0, Abbreviation));
    end;
  end;
end;

{ Sorts by moment, keeping the order of equal ones. }
procedure SortTransitions(var List: TTransitionList);
var
  Index, Slot: Integer;
  Item: TZoneTransition;
begin
  for Index := 1 to List.Count - 1 do
  begin
    if List.Items[Index - 1].At <= List.Items[Index].At then
      Continue;
    Item := List.Items[Index];
    Slot := Index;
    while (Slot > 0) and (List.Items[Slot - 1].At > Item.At) do
    begin
      List.Items[Slot] := List.Items[Slot - 1];
      Dec(Slot);
    end;
    List.Items[Slot] := Item;
  end;
end;

{ zic's optimization: a change that comes no later on the clocks than
  the one before it replaces it, and changes that change nothing go. }
procedure MergeTransitions(var List: TTransitionList; const Initial: TZoneState);
var
  From, Kept: Integer;
  OffsetBeforeLast: LongInt;
begin
  Kept := 0;
  for From := 0 to List.Count - 1 do
  begin
    if Kept > 0 then
    begin
      if Kept = 1 then
        OffsetBeforeLast := Initial.Offset
      else
        OffsetBeforeLast := List.Items[Kept - 2].State.Offset;
      if List.Items[From].At + List.Items[Kept - 1].State.Offset <= List.Items[Kept - 1].At + OffsetBeforeLast then
      begin
        List.Items[Kept - 1].State := List.Items[From].State;
        Continue;
      end;
    end;
    if (Kept = 0) or not SameState(List.Items[Kept - 1].State, List.Items[From].State) then
    begin
      List.Items[Kept] := List.Items[From];
      Inc(Kept);
    end;
  end;
  List.Count := Kept;
  { Changes to what was already in force, first at the start. }
  Kept := 0;
  for From := 0 to List.Count - 1 do
  begin
    if Kept = 0 then
    begin
      if SameState(List.Items[From].State, Initial) then
        Continue;
    end
    else if SameState(List.Items[Kept - 1].State, List.Items[From].State) then
      Continue;
    List.Items[Kept] := List.Items[From];
    Inc(Kept);
  end;
  List.Count := Kept;
end;

function FirstRuleYear(const Rules: array of TZoneRule): LongInt;
var
  Index: Integer;
begin
  Result := High(LongInt);
  for Index := 0 to High(Rules) do
    if Rules[Index].FromYear < Result then
      Result := Rules[Index].FromYear;
end;

{ The last year a rule names (its FROM, or its TO short of max). }
function LastNamedYear(const Rules: array of TZoneRule): LongInt;
var
  Index: Integer;
begin
  Result := Low(LongInt);
  for Index := 0 to High(Rules) do
  begin
    if Rules[Index].FromYear > Result then
      Result := Rules[Index].FromYear;
    if (Rules[Index].ToYear <> ZoneRuleMaximumYear) and (Rules[Index].ToYear > Result) then
      Result := Rules[Index].ToYear;
  end;
end;

{ TCompiledZone }

constructor TCompiledZone.Create(Database: TZoneDatabase; ZoneIndex: LongInt);
var
  List: TTransitionList;
  Entry: TZoneEntry;
  EraIndex, RuleIndex, Count: LongInt;
  Era: TZoneEra;
  Rules: array of TZoneRule;
  Save, StartOffset: LongInt;
  StartTime: Int64;
  UseStart, UseUntil, IsDaylight, HaveInitial: Boolean;
  StartAbbreviation: string;
  FirstYear, LastYear, StartYear, Month, Day, Hour, Minute, Second: LongInt;
begin
  inherited Create;
  List.Items := nil;
  List.Count := 0;
  Entry := Database.Zones[ZoneIndex];
  StartTime := 0;
  HaveInitial := False;
  FInitial := MakeState(0, False, 'UTC');
  FTableLimit := High(Int64);
  for EraIndex := 0 to Entry.EraCount - 1 do
  begin
    Era := Database.Eras[Entry.FirstEra + EraIndex];
    UseStart := EraIndex > 0;
    UseUntil := EraIndex < Entry.EraCount - 1;
    Save := 0;
    Rules := nil;
    if (Era.RulesKind = ZoneEraNamedRules) and (Era.RuleSet >= 0) then
      Rules := Database.RuleSets[Era.RuleSet].Rules;
    if Length(Rules) = 0 then
    begin
      if Era.RulesKind = ZoneEraFixedSave then
        Save := Era.FixedSave;
      IsDaylight := Save <> 0;
      StartOffset := Era.StandardOffset + Save;
      StartAbbreviation := ZoneAbbreviation(Era, Save, IsDaylight, '');
      if UseStart then
        AddTransition(List, StartTime, MakeState(StartOffset, IsDaylight, StartAbbreviation))
      else
      begin
        FInitial := MakeState(StartOffset, IsDaylight, StartAbbreviation);
        HaveInitial := True;
      end;
    end
    else
    begin
      { From the rules' first year, as zic does: the offset in force when
        the era starts may come from a rule long before it. }
      FirstYear := FirstRuleYear(Rules);
      if FirstYear < 1000 then
        FirstYear := 1000;
      if UseStart then
        UnixTimeToCalendar(StartTime, StartYear, Month, Day, Hour, Minute, Second);
      if UseUntil then
        LastYear := Era.UntilYear
      else
      begin
        LastYear := LastNamedYear(Rules) + 1;
        if UseStart and (LastYear < StartYear + 1) then
          LastYear := StartYear + 1;
        if LastYear < 1971 then
          LastYear := 1971;
        FTableLimit := DaysSinceUnixEpoch(LastYear + 1, 1, 1) * SecondsPerDay;
        Inc(LastYear);
      end;
      if not HaveInitial then
      begin
        { Before the first era's rules: its standard time. }
        FInitial := MakeState(Era.StandardOffset, False, '');
        for RuleIndex := 0 to High(Rules) do
          if Rules[RuleIndex].Save = 0 then
          begin
            FInitial.Abbreviation := ZoneAbbreviation(Era, 0, False, Rules[RuleIndex].Letters);
            Break;
          end;
        HaveInitial := True;
      end;
      ApplyEraRules(Era, Rules, FirstYear, LastYear, UseStart, StartTime, UseUntil, Save, List,
        StartOffset, StartAbbreviation);
      if UseStart then
      begin
        IsDaylight := StartOffset <> Era.StandardOffset;
        if StartAbbreviation = '' then
          StartAbbreviation := ZoneAbbreviation(Era, StartOffset - Era.StandardOffset, IsDaylight, '');
        AddTransition(List, StartTime, MakeState(StartOffset, IsDaylight, StartAbbreviation));
      end;
      if not UseUntil then
      begin
        Count := 0;
        for RuleIndex := 0 to High(Rules) do
          if Rules[RuleIndex].ToYear = ZoneRuleMaximumYear then
          begin
            SetLength(FFinalRules, Count + 1);
            SetLength(FFinalAbbreviations, Count + 1);
            FFinalRules[Count] := Rules[RuleIndex];
            FFinalAbbreviations[Count] := ZoneAbbreviation(Era, Rules[RuleIndex].Save, Rules[RuleIndex].Save <> 0,
              Rules[RuleIndex].Letters);
            Inc(Count);
          end;
        FHasFinalRules := Count > 0;
        FFinalEra := Era;
      end;
    end;
    if UseUntil then
      StartTime := Era.UntilLocal - ClockShift(Era.UntilClock, Era.StandardOffset, Save);
  end;
  SortTransitions(List);
  MergeTransitions(List, FInitial);
  SetLength(List.Items, List.Count);
  FTransitions := List.Items;
  if not FHasFinalRules then
    FTableLimit := High(Int64);
end;

function TCompiledZone.YearOfMoment(Time: Int64): LongInt;
var
  Month, Day, Hour, Minute, Second: LongInt;
begin
  UnixTimeToCalendar(Time, Result, Month, Day, Hour, Minute, Second);
end;

procedure TCompiledZone.FinalTransitionsAround(Year: LongInt; out Transitions: TZoneTransitions);
var
  List: TTransitionList;
  Save, StartOffset: LongInt;
  StartAbbreviation: string;
  Index, Found: Integer;
  UseStart: Boolean;
begin
  List.Items := nil;
  List.Count := 0;
  Save := 0;
  UseStart := False;
  ApplyEraRules(FFinalEra, FFinalRules, Year - 2, Year + 1, UseStart, 0, False, Save, List, StartOffset,
    StartAbbreviation);
  SortTransitions(List);
  { The first moment was worked out with a guess of what was saved
    before it: drop it. }
  Found := 0;
  if List.Count > 0 then
    Found := 1;
  SetLength(Transitions, List.Count - Found);
  for Index := Found to List.Count - 1 do
    Transitions[Index - Found] := List.Items[Index];
  { The abbreviations, shared with the rules (so they live on). }
  for Index := 0 to High(Transitions) do
    for Found := 0 to High(FFinalRules) do
      if Transitions[Index].State.Abbreviation = FFinalAbbreviations[Found] then
      begin
        Transitions[Index].State.Abbreviation := FFinalAbbreviations[Found];
        Break;
      end;
end;

function TCompiledZone.StateBefore(const Transitions: TZoneTransitions; Index: Integer): TZoneState;
begin
  if Index > 0 then
    Result := Transitions[Index - 1].State
  else
    Result := FInitial;
end;

{ The index of the last transition at or before Time, -1 if none. }
function LastAtOrBefore(const Transitions: TZoneTransitions; Time: Int64): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := Length(Transitions) - 1;
  if (High < 0) or (Transitions[0].At > Time) then
    Exit(-1);
  while Low < High do
  begin
    Middle := (Low + High + 1) div 2;
    if Transitions[Middle].At <= Time then
      Low := Middle
    else
      High := Middle - 1;
  end;
  Result := Low;
end;

function TCompiledZone.StateAt(Time: Int64): TZoneState;
var
  Index: Integer;
  Around: TZoneTransitions;
begin
  if Time >= FTableLimit then
  begin
    FinalTransitionsAround(YearOfMoment(Time), Around);
    Index := LastAtOrBefore(Around, Time);
    if Index >= 0 then
      Exit(Around[Index].State);
  end;
  Index := LastAtOrBefore(FTransitions, Time);
  if Index < 0 then
    Result := FInitial
  else
    Result := FTransitions[Index].State;
end;

function TCompiledZone.OffsetAt(Time: Int64): LongInt;
begin
  Result := StateAt(Time).Offset;
end;

function TCompiledZone.NextOffsetChange(Time: Int64; out At: Int64): Boolean;
var
  Index, Year, Window: LongInt;
  Around: TZoneTransitions;
  Previous: LongInt;
begin
  At := 0;
  if Time < FTableLimit then
  begin
    Index := LastAtOrBefore(FTransitions, Time) + 1;
    while Index < Length(FTransitions) do
    begin
      if (FTransitions[Index].At >= FTableLimit) and FHasFinalRules then
        Break;
      if FTransitions[Index].State.Offset <> StateBefore(FTransitions, Index).Offset then
      begin
        At := FTransitions[Index].At;
        Exit(True);
      end;
      Inc(Index);
    end;
    if not FHasFinalRules then
      Exit(False);
    Time := FTableLimit - 1;
  end;
  Year := YearOfMoment(Time);
  for Window := 0 to 2 do
  begin
    FinalTransitionsAround(Year + Window, Around);
    Previous := OffsetAt(Time);
    for Index := 0 to High(Around) do
      if Around[Index].At > Time then
      begin
        if Around[Index].State.Offset <> Previous then
        begin
          At := Around[Index].At;
          Exit(True);
        end;
        Previous := Around[Index].State.Offset;
      end;
  end;
  Result := False;
end;

function TCompiledZone.PreviousOffsetChange(Time: Int64; out At: Int64): Boolean;
var
  Index, Year, Window: LongInt;
  Around: TZoneTransitions;
begin
  At := 0;
  if FHasFinalRules and (Time > FTableLimit) then
  begin
    Year := YearOfMoment(Time);
    for Window := 0 to 2 do
    begin
      FinalTransitionsAround(Year - Window, Around);
      for Index := High(Around) downto 0 do
        if (Around[Index].At < Time) and (Around[Index].At >= FTableLimit) and
          (OffsetAt(Around[Index].At - 1) <> Around[Index].State.Offset) then
        begin
          At := Around[Index].At;
          Exit(True);
        end;
      if Year - Window < YearOfMoment(FTableLimit) then
        Break;
    end;
    Time := FTableLimit;
  end;
  Index := LastAtOrBefore(FTransitions, Time - 1);
  while Index >= 0 do
  begin
    if FTransitions[Index].State.Offset <> StateBefore(FTransitions, Index).Offset then
    begin
      At := FTransitions[Index].At;
      Exit(True);
    end;
    Dec(Index);
  end;
  Result := False;
end;

function TCompiledZone.LocalToUniversal(Local: Int64): Int64;
var
  Before, After: LongInt;
  BeforeHolds, AfterHolds: Boolean;
begin
  Before := OffsetAt(Local - SecondsPerDay);
  After := OffsetAt(Local + SecondsPerDay);
  BeforeHolds := OffsetAt(Local - Before) = Before;
  AfterHolds := OffsetAt(Local - After) = After;
  if BeforeHolds and AfterHolds then
  begin
    if Before > After then
      Result := Local - Before
    else
      Result := Local - After;
  end
  else if AfterHolds then
    Result := Local - After
  else if BeforeHolds then
    Result := Local - Before
  else
    Result := Local - Before;
end;

end.
