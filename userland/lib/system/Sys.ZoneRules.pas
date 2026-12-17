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
  The IANA time zone database in its source form, read.

  The text is zic's input (tzdata.zi, the whole database in one file,
  as the tz distribution and most systems ship it):

    R NAME FROM TO - IN ON AT SAVE LETTERS     a daylight saving rule
    Z NAME STDOFF RULES FORMAT [UNTIL]         a zone's first era
    STDOFF RULES FORMAT [UNTIL]                a zone's next era
    L TARGET NAME                              another name of a zone

  Words may be shortened to any unambiguous start ("o" for only, "ma"
  for max, "Ja" for January, "lastSu", "Sa>=8"), as zic allows. Times
  are [-]h[:mm[:ss]] with a w (wall clock, the default), s (standard
  time) or u, g, z (universal time) after them.

  zone.tab's names (a country's zones, among them old names kept as
  links) mark the zones a person picks from. Sys.ZoneTransitions turns
  a zone's eras into the moments its clocks change.
}
unit Sys.ZoneRules;

{$mode objfpc}{$H+}

interface

const
  { A rule's TO of "max". }
  ZoneRuleMaximumYear = High(LongInt);

type
  { What a time of day is measured in. }
  TZoneClockKind = (ZoneWallClock, ZoneStandardClock, ZoneUniversalClock);

  { How a rule or an UNTIL names its day of the month. }
  TZoneDayKind = (ZoneDayFixed, ZoneDayLastWeekday, ZoneDayWeekdayOnOrAfter, ZoneDayWeekdayOnOrBefore);

  TZoneDay = record
    Kind: TZoneDayKind;
    { The day of the month (for the last weekday, unused). }
    Day: LongInt;
    { 0 for Sunday. }
    Weekday: LongInt;
  end;

  TZoneRule = record
    FromYear, ToYear: LongInt;
    Month: LongInt;
    Day: TZoneDay;
    { Seconds after midnight (may be past a day). }
    AtTime: LongInt;
    AtClock: TZoneClockKind;
    { Seconds added to standard time (negative for Ireland's winter). }
    Save: LongInt;
    { What FORMAT's %s becomes ('' for "-"). }
    Letters: string;
  end;

  TZoneRuleSet = record
    Name: string;
    Rules: array of TZoneRule;
  end;

  TZoneEraRules = (ZoneEraStandard, ZoneEraFixedSave, ZoneEraNamedRules);

  TZoneEra = record
    StandardOffset: LongInt;
    RulesKind: TZoneEraRules;
    { For ZoneEraFixedSave. }
    FixedSave: LongInt;
    { For ZoneEraNamedRules: an index into the rule sets, -1 when the
      set is missing (then as ZoneEraStandard). }
    RuleSetName: string;
    RuleSet: LongInt;
    Format: string;
    HasUntil: Boolean;
    UntilYear: LongInt;
    { The UNTIL's date and time, counted as if it were UTC; UntilClock
      says what it is measured in. }
    UntilLocal: Int64;
    UntilClock: TZoneClockKind;
  end;

  TZoneEntry = record
    Name: string;
    FirstEra, EraCount: LongInt;
  end;

  TZoneLink = record
    Target, Name: string;
  end;

  TZoneDatabase = class
  public
    Version: string;
    RuleSets: array of TZoneRuleSet;
    Eras: array of TZoneEra;
    Zones: array of TZoneEntry;
    Links: array of TZoneLink;
    { zone.tab's names, in its order. }
    CountryZoneNames: array of string;
    { Reads tzdata.zi's text (more than once adds to it); False when it
      held no zone. }
    function ReadSource(const Text: string): Boolean;
    procedure ReadZoneTable(const Text: string);
    function FindRuleSet(const Name: string): LongInt;
  end;

{ Days from 1970-01-01 to the day Day names in Month of Year. }
function ZoneDayToEpochDay(Year, Month: LongInt; const Day: TZoneDay): Int64;
function FloorDivide64(Value, Divisor: Int64): Int64;
{ 0 for Sunday. }
function WeekdayOfEpochDay(EpochDay: Int64): LongInt;

implementation

uses
  Runtime.Time;

const
  MonthNames: array[1..12] of string = ('january', 'february', 'march', 'april', 'may', 'june', 'july',
    'august', 'september', 'october', 'november', 'december');
  WeekdayNames: array[0..6] of string = ('sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday',
    'saturday');

type
  TWords = array of string;

function FloorDivide64(Value, Divisor: Int64): Int64;
begin
  Result := Value div Divisor;
  if (Value mod Divisor <> 0) and ((Value < 0) <> (Divisor < 0)) then
    Dec(Result);
end;

function WeekdayOfEpochDay(EpochDay: Int64): LongInt;
begin
  { 1970-01-01 was a Thursday. }
  Result := LongInt(EpochDay + 4 - FloorDivide64(EpochDay + 4, 7) * 7);
end;

function LowerText(const Text: string): string;
var
  Index: Integer;
begin
  Result := Text;
  for Index := 1 to Length(Result) do
    if Result[Index] in ['A'..'Z'] then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
end;

{ The index of the one name Word starts (in any case), or -1. }
function MatchStart(const Word: string; const Names: array of string): LongInt;
var
  Index: LongInt;
  Lowered: string;
begin
  Result := -1;
  if Word = '' then
    Exit;
  Lowered := LowerText(Word);
  for Index := 0 to High(Names) do
    if Copy(Names[Index], 1, Length(Lowered)) = Lowered then
    begin
      if Result >= 0 then
        Exit(-1);
      Result := Index;
    end;
end;

function SplitWords(const Line: string): TWords;
var
  Index, Start, Count: Integer;
begin
  Result := nil;
  Count := 0;
  Index := 1;
  while Index <= Length(Line) do
  begin
    while (Index <= Length(Line)) and (Line[Index] in [' ', #9, #13]) do
      Inc(Index);
    if (Index > Length(Line)) or (Line[Index] = '#') then
      Break;
    Start := Index;
    if Line[Index] = '"' then
    begin
      Inc(Index);
      Start := Index;
      while (Index <= Length(Line)) and (Line[Index] <> '"') do
        Inc(Index);
    end
    else
      while (Index <= Length(Line)) and not (Line[Index] in [' ', #9, #13]) do
        Inc(Index);
    SetLength(Result, Count + 1);
    Result[Count] := Copy(Line, Start, Index - Start);
    Inc(Count);
    if (Index <= Length(Line)) and (Line[Index] = '"') then
      Inc(Index);
  end;
end;

function ParseNumber(const Text: string; var Position: Integer; out Value: LongInt): Boolean;
begin
  Value := 0;
  Result := (Position <= Length(Text)) and (Text[Position] in ['0'..'9']);
  while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
  begin
    Value := Value * 10 + Ord(Text[Position]) - Ord('0');
    Inc(Position);
  end;
end;

{ [-]h[:mm[:ss[.fraction]]] and maybe a clock letter; "-" is zero. }
function ParseTime(const Text: string; out Seconds: LongInt; out Clock: TZoneClockKind): Boolean;
var
  Position: Integer;
  Negative: Boolean;
  Part: LongInt;
begin
  Seconds := 0;
  Clock := ZoneWallClock;
  if Text = '-' then
    Exit(True);
  Position := 1;
  Negative := (Text <> '') and (Text[1] = '-');
  if Negative then
    Inc(Position);
  if not ParseNumber(Text, Position, Part) then
    Exit(False);
  Seconds := Part * 3600;
  if (Position <= Length(Text)) and (Text[Position] = ':') then
  begin
    Inc(Position);
    if not ParseNumber(Text, Position, Part) then
      Exit(False);
    Inc(Seconds, Part * 60);
    if (Position <= Length(Text)) and (Text[Position] = ':') then
    begin
      Inc(Position);
      if not ParseNumber(Text, Position, Part) then
        Exit(False);
      Inc(Seconds, Part);
      { Fractions of a second round down, as zic's output does. }
      if (Position <= Length(Text)) and (Text[Position] = '.') then
      begin
        Inc(Position);
        ParseNumber(Text, Position, Part);
      end;
    end;
  end;
  if Negative then
    Seconds := -Seconds;
  if Position <= Length(Text) then
  begin
    case Text[Position] of
      'w': Clock := ZoneWallClock;
      's': Clock := ZoneStandardClock;
      'u', 'g', 'z': Clock := ZoneUniversalClock;
      'd': ;
    else
      Exit(False);
    end;
    Inc(Position);
  end;
  Result := Position > Length(Text);
end;

function ParseOffset(const Text: string; out Seconds: LongInt): Boolean;
var
  Clock: TZoneClockKind;
begin
  Result := ParseTime(Text, Seconds, Clock);
end;

function ParseMonth(const Text: string; out Month: LongInt): Boolean;
begin
  Month := MatchStart(Text, MonthNames) + 1;
  Result := Month > 0;
end;

{ "15", "lastSun", "Sun>=8", "Sun<=25". }
function ParseDay(const Text: string; out Day: TZoneDay): Boolean;
var
  Position, Separator: Integer;
begin
  Day.Kind := ZoneDayFixed;
  Day.Day := 1;
  Day.Weekday := 0;
  if Text = '' then
    Exit(False);
  if Text[1] in ['0'..'9'] then
  begin
    Position := 1;
    Result := ParseNumber(Text, Position, Day.Day) and (Position > Length(Text));
    Exit;
  end;
  if LowerText(Copy(Text, 1, 4)) = 'last' then
  begin
    Day.Kind := ZoneDayLastWeekday;
    Day.Weekday := MatchStart(Copy(Text, 5, Length(Text)), WeekdayNames);
    Exit(Day.Weekday >= 0);
  end;
  Separator := Pos('>=', Text);
  if Separator > 0 then
    Day.Kind := ZoneDayWeekdayOnOrAfter
  else
  begin
    Separator := Pos('<=', Text);
    if Separator = 0 then
      Exit(False);
    Day.Kind := ZoneDayWeekdayOnOrBefore;
  end;
  Day.Weekday := MatchStart(Copy(Text, 1, Separator - 1), WeekdayNames);
  Position := Separator + 2;
  Result := (Day.Weekday >= 0) and ParseNumber(Text, Position, Day.Day) and (Position > Length(Text));
end;

function ZoneDayToEpochDay(Year, Month: LongInt; const Day: TZoneDay): Int64;
var
  Weekday: LongInt;
begin
  case Day.Kind of
    ZoneDayLastWeekday:
      begin
        if Month = 12 then
          Result := DaysSinceUnixEpoch(Year + 1, 1, 1) - 1
        else
          Result := DaysSinceUnixEpoch(Year, Month + 1, 1) - 1;
        Weekday := WeekdayOfEpochDay(Result);
        Dec(Result, (Weekday - Day.Weekday + 7) mod 7);
      end;
    ZoneDayWeekdayOnOrAfter:
      begin
        Result := DaysSinceUnixEpoch(Year, Month, 1) + Day.Day - 1;
        Weekday := WeekdayOfEpochDay(Result);
        Inc(Result, (Day.Weekday - Weekday + 7) mod 7);
      end;
    ZoneDayWeekdayOnOrBefore:
      begin
        Result := DaysSinceUnixEpoch(Year, Month, 1) + Day.Day - 1;
        Weekday := WeekdayOfEpochDay(Result);
        Dec(Result, (Weekday - Day.Weekday + 7) mod 7);
      end;
  else
    Result := DaysSinceUnixEpoch(Year, Month, 1) + Day.Day - 1;
  end;
end;

function ParseYear(const Text: string; out Year: LongInt): Boolean;
var
  Position: Integer;
  Negative: Boolean;
begin
  Position := 1;
  Negative := (Text <> '') and (Text[1] = '-');
  if Negative then
    Inc(Position);
  Result := ParseNumber(Text, Position, Year) and (Position > Length(Text));
  if Negative then
    Year := -Year;
end;

{ TZoneDatabase }

function TZoneDatabase.FindRuleSet(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := High(RuleSets) downto 0 do
    if RuleSets[Index].Name = Name then
      Exit(Index);
  Result := -1;
end;

function ParseRule(const Words: TWords; out Rule: TZoneRule): Boolean;
var
  ToWord: string;
begin
  Result := False;
  if Length(Words) < 10 then
    Exit;
  if not ParseYear(Words[2], Rule.FromYear) then
  begin
    if MatchStart(Words[2], ['minimum']) <> 0 then
      Exit;
    Rule.FromYear := -High(LongInt);
  end;
  ToWord := LowerText(Words[3]);
  if MatchStart(ToWord, ['only']) = 0 then
    Rule.ToYear := Rule.FromYear
  else if MatchStart(ToWord, ['maximum']) = 0 then
    Rule.ToYear := ZoneRuleMaximumYear
  else if not ParseYear(Words[3], Rule.ToYear) then
    Exit;
  if not ParseMonth(Words[5], Rule.Month) or not ParseDay(Words[6], Rule.Day) or
    not ParseTime(Words[7], Rule.AtTime, Rule.AtClock) or not ParseOffset(Words[8], Rule.Save) then
    Exit;
  Rule.Letters := Words[9];
  if Rule.Letters = '-' then
    Rule.Letters := '';
  Result := True;
end;

{ STDOFF RULES FORMAT [UNTIL...], from Words[First]. }
function ParseEra(const Words: TWords; First: Integer; out Era: TZoneEra): Boolean;
var
  Month: LongInt;
  Day: TZoneDay;
  Time: LongInt;
begin
  Result := False;
  if Length(Words) < First + 3 then
    Exit;
  if not ParseOffset(Words[First], Era.StandardOffset) then
    Exit;
  Era.RuleSet := -1;
  Era.RuleSetName := '';
  Era.FixedSave := 0;
  if Words[First + 1] = '-' then
    Era.RulesKind := ZoneEraStandard
  else if Words[First + 1][1] in ['0'..'9', '-'] then
  begin
    Era.RulesKind := ZoneEraFixedSave;
    if not ParseOffset(Words[First + 1], Era.FixedSave) then
      Exit;
  end
  else
  begin
    Era.RulesKind := ZoneEraNamedRules;
    Era.RuleSetName := Words[First + 1];
  end;
  Era.Format := Words[First + 2];
  Era.HasUntil := Length(Words) > First + 3;
  Era.UntilYear := 0;
  Era.UntilLocal := 0;
  Era.UntilClock := ZoneWallClock;
  if Era.HasUntil then
  begin
    if not ParseYear(Words[First + 3], Era.UntilYear) then
      Exit;
    Month := 1;
    Day.Kind := ZoneDayFixed;
    Day.Day := 1;
    Day.Weekday := 0;
    Time := 0;
    if (Length(Words) > First + 4) and not ParseMonth(Words[First + 4], Month) then
      Exit;
    if (Length(Words) > First + 5) and not ParseDay(Words[First + 5], Day) then
      Exit;
    if (Length(Words) > First + 6) and not ParseTime(Words[First + 6], Time, Era.UntilClock) then
      Exit;
    Era.UntilLocal := ZoneDayToEpochDay(Era.UntilYear, Month, Day) * 86400 + Time;
  end;
  Result := True;
end;

function TZoneDatabase.ReadSource(const Text: string): Boolean;
var
  LineStart, LineEnd, Count: Integer;
  Line: string;
  Words: TWords;
  Rule: TZoneRule;
  Era: TZoneEra;
  RuleSetIndex: LongInt;
  InZone: Boolean;

  procedure AddEra;
  begin
    if Count = Length(Eras) then
      SetLength(Eras, Count * 2 + 256);
    Eras[Count] := Era;
    Inc(Count);
    Inc(Zones[High(Zones)].EraCount);
  end;

  procedure AddRule;
  begin
    if (RuleSetIndex < 0) or (RuleSets[RuleSetIndex].Name <> Words[1]) then
    begin
      RuleSetIndex := FindRuleSet(Words[1]);
      if RuleSetIndex < 0 then
      begin
        RuleSetIndex := Length(RuleSets);
        SetLength(RuleSets, RuleSetIndex + 1);
        RuleSets[RuleSetIndex].Name := Words[1];
      end;
    end;
    with RuleSets[RuleSetIndex] do
    begin
      SetLength(Rules, Length(Rules) + 1);
      Rules[High(Rules)] := Rule;
    end;
  end;

var
  Index: LongInt;
  Kind: string;
begin
  Count := Length(Eras);
  RuleSetIndex := -1;
  InZone := False;
  LineStart := 1;
  while LineStart <= Length(Text) do
  begin
    LineEnd := LineStart;
    while (LineEnd <= Length(Text)) and (Text[LineEnd] <> #10) do
      Inc(LineEnd);
    Line := Copy(Text, LineStart, LineEnd - LineStart);
    LineStart := LineEnd + 1;
    if (Version = '') and (Copy(Line, 1, 10) = '# version ') then
      Version := Copy(Line, 11, Length(Line));
    Words := SplitWords(Line);
    if Length(Words) = 0 then
      Continue;
    Kind := LowerText(Words[0]);
    if InZone and (Kind[1] in ['0'..'9', '-']) then
    begin
      if ParseEra(Words, 0, Era) then
      begin
        AddEra;
        InZone := Era.HasUntil;
      end
      else
        InZone := False;
      Continue;
    end;
    InZone := False;
    if MatchStart(Kind, ['rule', 'zone', 'link']) = 0 then
    begin
      if ParseRule(Words, Rule) then
        AddRule;
    end
    else if (MatchStart(Kind, ['rule', 'zone', 'link']) = 1) and (Length(Words) >= 2) then
    begin
      SetLength(Zones, Length(Zones) + 1);
      Zones[High(Zones)].Name := Words[1];
      Zones[High(Zones)].FirstEra := Count;
      Zones[High(Zones)].EraCount := 0;
      if ParseEra(Words, 2, Era) then
      begin
        AddEra;
        InZone := Era.HasUntil;
      end;
      if Zones[High(Zones)].EraCount = 0 then
        SetLength(Zones, Length(Zones) - 1);
    end
    else if (MatchStart(Kind, ['rule', 'zone', 'link']) = 2) and (Length(Words) >= 3) then
    begin
      SetLength(Links, Length(Links) + 1);
      Links[High(Links)].Target := Words[1];
      Links[High(Links)].Name := Words[2];
    end;
  end;
  SetLength(Eras, Count);
  for Index := 0 to Count - 1 do
    if Eras[Index].RulesKind = ZoneEraNamedRules then
      Eras[Index].RuleSet := FindRuleSet(Eras[Index].RuleSetName);
  Result := Length(Zones) > 0;
end;

procedure TZoneDatabase.ReadZoneTable(const Text: string);
var
  LineStart, LineEnd: Integer;
  Words: TWords;
begin
  LineStart := 1;
  while LineStart <= Length(Text) do
  begin
    LineEnd := LineStart;
    while (LineEnd <= Length(Text)) and (Text[LineEnd] <> #10) do
      Inc(LineEnd);
    Words := SplitWords(Copy(Text, LineStart, LineEnd - LineStart));
    LineStart := LineEnd + 1;
    if Length(Words) < 3 then
      Continue;
    SetLength(CountryZoneNames, Length(CountryZoneNames) + 1);
    CountryZoneNames[High(CountryZoneNames)] := Words[2];
  end;
end;

end.
