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
  The date-time formatter shared by DateTimeFormat and the toLocaleString
  of dates (ECMA-402 11.5, FormatDateTimePattern and
  PartitionDateTimeRangePattern): a time value in a time zone and
  calendar, its fields written by a CLDR pattern (Js.Intl.DatePatterns)
  with the locale's names (months, weekdays, eras, day periods including
  the flexible ones, time zone offsets) and digits, and ranges by the
  locale's interval formats, else the fallback "start – end".

  The settings are plain data, so another caller (Temporal's
  toLocaleString) can fill them and format times of its own.
}
unit Js.Intl.DateFormatting;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Js.Intl.Calendars,
  Js.Intl.Objects;

type
  TDateFormatSettings = record
    DataLocale: string;
    Calendar: string;
    NumberingSystem: string;
    { An IANA name or "+HH:MM". }
    TimeZone: string;
    { h11, h12, h23, h24 ('' without an hour). }
    HourCycle: string;
    { The CLDR pattern, the skeleton of its interval formats, and the
      calendar data its patterns came from (g, or x for the generic
      calendar's). }
    Pattern: string;
    Skeleton: string;
    Prefix: string;
  end;

  { A moment as the fields of its local time. }
  TDateFields = record
    Date: TCalendarDate;
    { 0 Sunday to 6 Saturday. }
    Weekday: Integer;
    Hour, Minute, Second, Millisecond: Integer;
    OffsetMinutes: Integer;
  end;

{ The calendar data of the patterns of a calendar in a locale (g or x). }
function DatePatternPrefix(const DataLocale, Calendar: string): string;
function DateFieldsOf(const Settings: TDateFormatSettings; Time: Double): TDateFields;
{ FormatDateTimePattern: Time a time value (TimeClip'd). }
function FormatDateParts(const Settings: TDateFormatSettings; Time: Double): TIntlParts;
{ PartitionDateTimeRangePattern. }
function FormatDateRangeParts(const Settings: TDateFormatSettings; Start, Finish: Double): TIntlParts;
{ The hour cycle of a locale: Twelve for the 12-hour one (h11 or h12),
  else the 24-hour one; Preferred for the locale's own. }
function LocaleHourCycle(const Locale: string; Preferred, Twelve: Boolean): string;

implementation

uses
  Math,
  Js.Builtins.Date,
  Js.Intl.Tables,
  Js.Intl.LanguageTags,
  Js.Intl.LocaleData,
  Js.Intl.DatePatterns,
  Js.Intl.TimeZones,
  Js.Intl.NumberFormatting,
  Js.IntlData.Regions;

const
  WeekdayKeys: array[0..6] of string = ('sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat');
  MillisecondsPerDay: Double = 86400000.0;
  MillisecondsPerMinute: Double = 60000.0;

function DatePatternPrefix(const DataLocale, Calendar: string): string;
begin
  { The lunisolar calendars' own patterns (with the related year). }
  if ((Calendar = 'chinese') or (Calendar = 'dangi')) and (Length(LocaleKeys(DataLocale, 'k' + Calendar + '.af.')) > 0)
  then
    Exit('k' + Calendar);
  Result := 'g';
  if (Calendar <> 'gregory') and (Calendar <> 'iso8601') and (Length(LocaleKeys(DataLocale, 'x.af.')) > 0) then
    Result := 'x';
end;

function LocaleHourCycle(const Locale: string; Preferred, Twelve: Boolean): string;
var
  Tag: TLanguageTag;
  Region, Hours, Letter: string;
  Letters: TStringArray;
  Index: Integer;
begin
  Region := '001';
  if ParseLanguageTag(Locale, Tag) then
  begin
    MaximizeTag(Tag);
    if Tag.Region <> '' then
      Region := Tag.Region;
    if not FindTableValue(RegionHours, Tag.Language + '-' + Region, Hours) and
      not FindTableValue(RegionHours, Region, Hours) then
      FindTableValue(RegionHours, '001', Hours);
  end
  else
    FindTableValue(RegionHours, '001', Hours);
  if Hours = '' then
    Hours := 'H H h';
  Letters := Hours.Split([' ']);
  if Preferred then
    Letter := Letters[0]
  else
  begin
    Letter := '';
    for Index := 1 to High(Letters) do
      if Twelve and ((Letters[Index] = 'h') or (Letters[Index] = 'K')) then
      begin
        Letter := Letters[Index];
        Break;
      end
      else if not Twelve and ((Letters[Index] = 'H') or (Letters[Index] = 'k')) then
      begin
        Letter := Letters[Index];
        Break;
      end;
    if Letter = '' then
    begin
      if Twelve then
        Letter := 'h'
      else
        Letter := 'H';
    end;
  end;
  case Letter of
    'h': Result := 'h12';
    'K': Result := 'h11';
    'k': Result := 'h24';
  else
    Result := 'h23';
  end;
  { Every locale writes the 24-hour clock from 0. }
  if Result = 'h24' then
    Result := 'h23';
end;

function DateFieldsOf(const Settings: TDateFormatSettings; Time: Double): TDateFields;
var
  Local: Double;
  Day: Int64;
  Remainder: Int64;
begin
  Result := Default(TDateFields);
  Result.OffsetMinutes := TimeZoneOffsetMinutes(Settings.TimeZone, Time);
  Local := Time + Double(Result.OffsetMinutes) * MillisecondsPerMinute;
  Day := Trunc(Local / MillisecondsPerDay);
  if Day * MillisecondsPerDay > Local then
    Dec(Day);
  Remainder := Round(Local) - Day * 86400000;
  Result.Date := CalendarDateOf(Settings.Calendar, Day);
  Result.Weekday := ((Day mod 7) + 7 + 4) mod 7;
  Result.Hour := Remainder div 3600000;
  Result.Minute := (Remainder div 60000) mod 60;
  Result.Second := (Remainder div 1000) mod 60;
  Result.Millisecond := Remainder mod 1000;
end;

function Padded(Value: Int64; Count: Integer): string;
begin
  Result := IntToStr(Value);
  while Length(Result) < Count do
    Result := '0' + Result;
end;

function WidthKey(Count: Integer): string;
begin
  case Count of
    4: Result := 'w';
    5: Result := 'n';
    6: Result := 's';
  else
    Result := 'a';
  end;
end;

{ A name from the calendar's own data, the generic or the Gregorian. }
function CalendarName(const Settings: TDateFormatSettings; const Path: string): string;
var
  Own: string;
begin
  Own := CalendarDataKey(Settings.Calendar);
  if (Own <> '') and FindLocaleText(Settings.DataLocale, Own + '.' + Path, Result) then
    Exit;
  if (Settings.Prefix = 'x') and (Own <> '') and FindLocaleText(Settings.DataLocale, 'x.' + Path, Result) then
    Exit;
  if FindLocaleText(Settings.DataLocale, 'g.' + Path, Result) then
    Exit;
  Result := '';
end;

{ A name in a context (f format, s stand-alone) and width, the format one
  when there is no stand-alone one. }
function ContextName(const Settings: TDateFormatSettings; const Field, Context, Width, Item: string): string;
begin
  if Context = 's' then
  begin
    Result := CalendarName(Settings, Field + '.s.' + Width + '.' + Item);
    if Result <> '' then
      Exit;
  end;
  Result := CalendarName(Settings, Field + '.f.' + Width + '.' + Item);
  if (Result = '') and (Width = 's') then
    Result := CalendarName(Settings, Field + '.f.a.' + Item);
end;

function EraName(const Settings: TDateFormatSettings; const Date: TCalendarDate; Count: Integer): string;
var
  Width: string;
begin
  case Count of
    4: Width := 'w';
    5: Width := 'n';
  else
    Width := 'a';
  end;
  if not FindLocaleText(Settings.DataLocale, Date.EraData + '.' + Width + '.' + IntToStr(Date.Era), Result) then
    if not FindLocaleText(Settings.DataLocale, Date.EraData + '.a.' + IntToStr(Date.Era), Result) then
      Result := IntToStr(Date.Era);
end;

{ The flexible day period (B) of a time in a language. }
function FlexibleDayPeriod(const DataLocale: string; Hour, Minute, Second, Millisecond: Integer;
  out Period: string): Boolean;
var
  Rules, Rule, Language: string;
  Entries, Fields: TStringArray;
  Index, Minutes, From, Before: Integer;
begin
  Period := '';
  Language := Copy(DataLocale, 1, Pos('-', DataLocale + '-') - 1);
  if (Hour = 12) and (Minute = 0) and (Second = 0) and (Millisecond = 0) and
    (LocaleText(DataLocale, 'g.B.f.a.noon') <> '') then
  begin
    Period := 'noon';
    Exit(True);
  end;
  if not FindTableValue(DayPeriodRules, Language, Rules) then
    Exit(False);
  Minutes := Hour * 60 + Minute;
  Entries := Rules.Split([';']);
  for Index := 0 to High(Entries) do
  begin
    Rule := Entries[Index];
    Fields := Rule.Split([' ']);
    if Length(Fields) <> 3 then
      Continue;
    From := StrToInt(Copy(Fields[1], 1, 2)) * 60 + StrToInt(Copy(Fields[1], 4, 2));
    Before := StrToInt(Copy(Fields[2], 1, 2)) * 60 + StrToInt(Copy(Fields[2], 4, 2));
    if ((From < Before) and (Minutes >= From) and (Minutes < Before)) or
      ((From > Before) and ((Minutes >= From) or (Minutes < Before))) then
    begin
      Period := Fields[0];
      Exit(True);
    end;
  end;
  Result := False;
end;

function DayPeriodText(const Settings: TDateFormatSettings; const Fields: TDateFields; Count: Integer;
  Flexible: Boolean): string;
var
  Period, Width: string;
begin
  Width := WidthKey(Count);
  if Width = 's' then
    Width := 'a';
  if Flexible and FlexibleDayPeriod(Settings.DataLocale, Fields.Hour, Fields.Minute, Fields.Second,
    Fields.Millisecond, Period) then
  begin
    Result := CalendarName(Settings, 'B.f.' + Width + '.' + Period);
    if Result <> '' then
      Exit;
  end;
  if Fields.Hour < 12 then
    Period := 'am'
  else
    Period := 'pm';
  Result := CalendarName(Settings, 'B.f.' + Width + '.' + Period);
  if Result = '' then
    Result := CalendarName(Settings, 'B.f.a.' + Period);
end;

{ The related Gregorian year: the lunisolar calendars' own, else the
  year. }
function RelatedYearOf(const Date: TCalendarDate): Int64;
begin
  if Date.RelatedYear <> 0 then
    Result := Date.RelatedYear
  else
    Result := Date.Year;
end;

{ The cyclic name of a lunisolar year (its number without one). }
function YearName(const Settings: TDateFormatSettings; const Date: TCalendarDate; Count: Integer): string;
var
  Width: string;
begin
  case Count of
    4: Width := 'w';
    5: Width := 'n';
  else
    Width := 'a';
  end;
  Result := CalendarName(Settings, 'U.' + Width + '.' + IntToStr(Date.Year));
  if Result = '' then
    Result := CalendarName(Settings, 'U.a.' + IntToStr(Date.Year));
  if Result = '' then
    Result := IntToStr(Date.Year);
end;

{ A leap month's name or number by the calendar's leap month pattern. }
function LeapMonthText(const Settings: TDateFormatSettings; const Text: string; Letter: Char; Count: Integer): string;
var
  Pattern, Context: string;
begin
  if Letter = 'L' then
    Context := 's'
  else
    Context := 'f';
  if Count <= 2 then
    Pattern := CalendarName(Settings, 'MP.n')
  else
    Pattern := CalendarName(Settings, 'MP.' + Context + '.' + WidthKey(Count));
  if Pattern = '' then
    Exit(Text);
  Result := StringReplace(Pattern, '{0}', Text, []);
end;

function Digits(const Settings: TDateFormatSettings; const Text: string): string;
begin
  Result := TransliterateDigits(Text, Settings.NumberingSystem);
end;

{ The parts of pattern items for the fields of a moment. }
procedure ItemParts(const Settings: TDateFormatSettings; const Items: TPatternItems; const Fields: TDateFields;
  var Parts: TIntlParts);
var
  Index, Count, Hour: Integer;
  Item: TPatternItem;
  Text, Style: string;
begin
  for Index := 0 to High(Items) do
  begin
    Item := Items[Index];
    Count := Item.Count;
    case Item.Letter of
      #0: AddPart(Parts, 'literal', Item.Text);
      'G': AddPart(Parts, 'era', EraName(Settings, Fields.Date, Count));
      'y', 'Y', 'u':
        begin
          if Count = 2 then
            Text := Padded(Abs(Fields.Date.Year) mod 100, 2)
          else
            Text := Padded(Fields.Date.Year, Count);
          AddPart(Parts, 'year', Digits(Settings, Text));
        end;
      'r': AddPart(Parts, 'relatedYear', Digits(Settings, Padded(RelatedYearOf(Fields.Date), Count)));
      'U': AddPart(Parts, 'yearName', YearName(Settings, Fields.Date, Count));
      'M', 'L':
        begin
          { The Hebrew calendar's months are always named (CLDR-15510):
            a number would not tell Adar I from Adar II. }
          if (Count <= 2) and (Settings.Calendar = 'hebrew') then
            Count := 3;
          if Count <= 2 then
            Text := Digits(Settings, Padded(Fields.Date.Month, Count))
          else
          begin
            if Item.Letter = 'L' then
              Text := ContextName(Settings, 'M', 's', WidthKey(Count), Fields.Date.MonthKey)
            else
              Text := ContextName(Settings, 'M', 'f', WidthKey(Count), Fields.Date.MonthKey);
            if Text = '' then
              Text := Digits(Settings, IntToStr(Fields.Date.Month));
          end;
          if Fields.Date.LeapMonth then
            Text := LeapMonthText(Settings, Text, Item.Letter, Count);
          AddPart(Parts, 'month', Text);
        end;
      'E', 'c', 'e':
        begin
          if Item.Letter = 'c' then
            Text := ContextName(Settings, 'E', 's', WidthKey(Count), WeekdayKeys[Fields.Weekday])
          else
            Text := ContextName(Settings, 'E', 'f', WidthKey(Count), WeekdayKeys[Fields.Weekday]);
          AddPart(Parts, 'weekday', Text);
        end;
      'd': AddPart(Parts, 'day', Digits(Settings, Padded(Fields.Date.Day, Count)));
      'a': AddPart(Parts, 'dayPeriod', DayPeriodText(Settings, Fields, Count, False));
      'B', 'b': AddPart(Parts, 'dayPeriod', DayPeriodText(Settings, Fields, Count, True));
      'h', 'K', 'H', 'k':
        begin
          Hour := Fields.Hour;
          case Item.Letter of
            'h':
              begin
                Hour := Hour mod 12;
                if Hour = 0 then
                  Hour := 12;
              end;
            'K': Hour := Hour mod 12;
            'k':
              if Hour = 0 then
                Hour := 24;
          end;
          AddPart(Parts, 'hour', Digits(Settings, Padded(Hour, Count)));
        end;
      'm': AddPart(Parts, 'minute', Digits(Settings, Padded(Fields.Minute, Count)));
      's': AddPart(Parts, 'second', Digits(Settings, Padded(Fields.Second, Count)));
      'S': AddPart(Parts, 'fractionalSecond', Digits(Settings, Copy(Padded(Fields.Millisecond, 3), 1, Count)));
      'z', 'v', 'O', 'V', 'Z', 'X', 'x':
        begin
          case Item.Letter of
            'O':
              if Count >= 4 then Style := 'longOffset' else Style := 'shortOffset';
            'v':
              if Count >= 4 then Style := 'longGeneric' else Style := 'shortGeneric';
          else
            if Count >= 4 then Style := 'long' else Style := 'short';
          end;
          AddPart(Parts, 'timeZoneName', TimeZoneDisplayName(Settings.DataLocale, Settings.TimeZone, Style,
            Fields.OffsetMinutes));
        end;
    else
      { A field DateTimeFormat does not show (quarters, weeks). }
      AddPart(Parts, 'literal', StringOfChar(Item.Letter, Count));
    end;
  end;
end;

function FormatDateParts(const Settings: TDateFormatSettings; Time: Double): TIntlParts;
begin
  Result := nil;
  ItemParts(Settings, ParsePattern(Settings.Pattern), DateFieldsOf(Settings, Time), Result);
end;

procedure MarkSource(var Parts: TIntlParts; const Source: string);
var
  Index: Integer;
begin
  for Index := 0 to High(Parts) do
    Parts[Index].Source := Source;
end;

{ The greatest field of the pattern whose values differ (#0: none that
  the pattern shows). }
function GreatestDifference(const Items: TPatternItems; const First, Second: TDateFields): Char;

  function Shows(Kinds: string): Boolean;
  var
    Index: Integer;
  begin
    for Index := 0 to High(Items) do
      if (Items[Index].Kind <> #0) and (Pos(Items[Index].Kind, Kinds) > 0) then
        Exit(True);
    Result := False;
  end;

var
  ShowsDate: Boolean;
begin
  Result := #0;
  ShowsDate := Shows('GyMEd');
  if (First.Date.Era <> Second.Date.Era) and ShowsDate then
    Exit('G');
  if ((First.Date.Year <> Second.Date.Year) or (First.Date.RelatedYear <> Second.Date.RelatedYear)) and ShowsDate then
    Exit('y');
  if ((First.Date.Month <> Second.Date.Month) or (First.Date.LeapMonth <> Second.Date.LeapMonth)) and ShowsDate then
    Exit('M');
  if (First.Date.Day <> Second.Date.Day) and ShowsDate then
    Exit('d');
  if (First.Date.Day <> Second.Date.Day) or (First.Date.Month <> Second.Date.Month) or
    (First.Date.Year <> Second.Date.Year) then
  begin
    { A time-only pattern across days: as the hour differs. }
    if Shows('hH') then
      Exit('H');
  end;
  if ((First.Hour < 12) <> (Second.Hour < 12)) and Shows('ahHB') then
    Exit('a');
  if (First.Hour <> Second.Hour) and Shows('hHB') then
    Exit('H');
  if (First.Minute <> Second.Minute) and Shows('m') then
    Exit('m');
  if (First.Second <> Second.Second) and Shows('s') then
    Exit('s');
  if (First.Millisecond <> Second.Millisecond) and Shows('S') then
    Exit('S');
end;

{ The interval pattern split where its second date starts (the first
  field letter seen twice: r and U are both years); the literal between
  them is shared. }
procedure SplitIntervalPattern(const Items: TPatternItems; out First, Middle, Second: TPatternItems);
var
  Index, Split, Other, LastField: Integer;
  Seen: string;
begin
  First := nil;
  Middle := nil;
  Second := nil;
  Seen := '';
  Split := Length(Items);
  for Index := 0 to High(Items) do
  begin
    if Items[Index].Kind = #0 then
      Continue;
    if Pos(Items[Index].Letter, Seen) > 0 then
    begin
      Split := Index;
      Break;
    end;
    Seen := Seen + Items[Index].Letter;
  end;
  LastField := Split - 1;
  while (LastField >= 0) and (Items[LastField].Kind = #0) do
    Dec(LastField);
  for Other := 0 to LastField do
  begin
    SetLength(First, Length(First) + 1);
    First[High(First)] := Items[Other];
  end;
  for Other := LastField + 1 to Split - 1 do
  begin
    SetLength(Middle, Length(Middle) + 1);
    Middle[High(Middle)] := Items[Other];
  end;
  for Other := Split to High(Items) do
  begin
    SetLength(Second, Length(Second) + 1);
    Second[High(Second)] := Items[Other];
  end;
end;

{ The parts of one half of an interval pattern: its fields that the
  other half also has (and what lies between them) are Source, the rest
  shared. }
procedure HalfParts(const Settings: TDateFormatSettings; const Half, Other: TPatternItems; const Fields: TDateFields;
  const Source: string; var Parts: TIntlParts);
var
  Index, FirstRepeated, LastRepeated, Other_: Integer;
  Single: TPatternItems;
  Made: TIntlParts;
  Repeated: Boolean;
begin
  FirstRepeated := -1;
  LastRepeated := -1;
  for Index := 0 to High(Half) do
  begin
    if Half[Index].Kind = #0 then
      Continue;
    Repeated := False;
    for Other_ := 0 to High(Other) do
      if Other[Other_].Letter = Half[Index].Letter then
        Repeated := True;
    if Repeated then
    begin
      if FirstRepeated < 0 then
        FirstRepeated := Index;
      LastRepeated := Index;
    end;
  end;
  for Index := 0 to High(Half) do
  begin
    Single := Copy(Half, Index, 1);
    Made := nil;
    ItemParts(Settings, Single, Fields, Made);
    if (Index >= FirstRepeated) and (Index <= LastRepeated) then
      MarkSource(Made, Source)
    else
      MarkSource(Made, 'shared');
    AppendParts(Parts, Made);
  end;
end;

function ShowsLetter(const Items: TPatternItems; Letter: Char): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Items) do
    if Items[Index].Letter = Letter then
      Exit(True);
  Result := False;
end;

function FormatDateRangeParts(const Settings: TDateFormatSettings; Start, Finish: Double): TIntlParts;
var
  Items, IntervalItems, First, Middle, Second: TPatternItems;
  Index: Integer;
  StartFields, FinishFields: TDateFields;
  Field: Char;
  Interval, Fallback: string;
  StartParts, FinishParts, Shared: TIntlParts;
  Split: Integer;
begin
  Result := nil;
  Items := ParsePattern(Settings.Pattern);
  StartFields := DateFieldsOf(Settings, Start);
  FinishFields := DateFieldsOf(Settings, Finish);
  Field := GreatestDifference(Items, StartFields, FinishFields);
  if Field = #0 then
  begin
    Result := FormatDateParts(Settings, Start);
    MarkSource(Result, 'shared');
    Exit;
  end;
  Interval := '';
  if Field in ['G', 'y', 'M', 'd', 'a', 'm'] then
    FindIntervalPattern(Settings.DataLocale, Settings.Prefix, Settings.Skeleton, Field, Interval)
  else if Field = 'H' then
  begin
    if not FindIntervalPattern(Settings.DataLocale, Settings.Prefix, Settings.Skeleton, 'H', Interval) then
      FindIntervalPattern(Settings.DataLocale, Settings.Prefix, Settings.Skeleton, 'h', Interval);
  end;
  { The hour cycle's letters: an a-difference in a 24-hour pattern is an
    hour difference. }
  if (Interval = '') and (Field = 'a') then
  begin
    if not FindIntervalPattern(Settings.DataLocale, Settings.Prefix, Settings.Skeleton, 'H', Interval) then
      FindIntervalPattern(Settings.DataLocale, Settings.Prefix, Settings.Skeleton, 'h', Interval);
  end;
  if Interval <> '' then
  begin
    Interval := AdjustIntervalPattern(Interval, Settings.Pattern, Settings.HourCycle);
    IntervalItems := ParsePattern(Interval);
    { A pattern with the related Gregorian year shows it in ranges too. }
    if ShowsLetter(Items, 'r') then
      for Index := 0 to High(IntervalItems) do
        if IntervalItems[Index].Letter = 'y' then
          IntervalItems[Index].Letter := 'r';
    SplitIntervalPattern(IntervalItems, First, Middle, Second);
    HalfParts(Settings, First, Second, StartFields, 'startRange', Result);
    Shared := nil;
    ItemParts(Settings, Middle, StartFields, Shared);
    MarkSource(Shared, 'shared');
    AppendParts(Result, Shared);
    HalfParts(Settings, Second, First, FinishFields, 'endRange', Result);
    Exit;
  end;
  { The fallback: both moments in full. }
  Fallback := LocaleText(Settings.DataLocale, Settings.Prefix + '.iff');
  if Fallback = '' then
    Fallback := LocaleText(Settings.DataLocale, 'g.iff');
  if Fallback = '' then
    Fallback := '{0} – {1}';
  StartParts := FormatDateParts(Settings, Start);
  MarkSource(StartParts, 'startRange');
  FinishParts := FormatDateParts(Settings, Finish);
  MarkSource(FinishParts, 'endRange');
  Split := Pos('{0}', Fallback);
  AddPart(Result, 'literal', Copy(Fallback, 1, Split - 1), 'shared');
  AppendParts(Result, StartParts);
  AddPart(Result, 'literal', Copy(Fallback, Split + 3, Pos('{1}', Fallback) - Split - 3), 'shared');
  AppendParts(Result, FinishParts);
  AddPart(Result, 'literal', Copy(Fallback, Pos('{1}', Fallback) + 3, MaxInt), 'shared');
end;

end.
