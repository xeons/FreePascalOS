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
  The RFC 9557 / ISO 8601 grammar of Temporal strings.

  A hand-written recursive descent parser over the grammar of the
  specification's "RFC 9557 / ISO 8601 grammar" section: dates (extended
  or basic format), times, UTC offsets, the time zone annotation and
  other annotations (a critical unknown key is refused, two calendars
  conflict when either is critical), the short year-month and month-day
  forms, and durations. Each goal of ParseISODateTime is tried in
  order; the first that matches the whole text wins.
}
unit Js.Builtins.Temporal.Parser;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records;

type
  TParseGoal = (pgDateTime, pgZonedDateTime, pgInstant, pgTime, pgYearMonth, pgMonthDay);
  TParseGoals = array of TParseGoal;

  TParsedDateTime = record
    HasYear: Boolean;
    Year, Month, Day: Int64;
    { False for a date alone (~start-of-day~). }
    HasTime: Boolean;
    Time: TTimeRecord;
    Z: Boolean;
    { The UTC offset as written, '' when there is none. }
    OffsetString: string;
    { The bracketed time zone identifier, '' when there is none. }
    TimeZoneAnnotation: string;
    { The u-ca annotation's value, '' when there is none. }
    Calendar: string;
  end;

  TParsedTimeZone = record
    IsOffset: Boolean;
    OffsetMinutes: Integer;
    Name: string;
  end;

  TParsedDuration = record
    Years, Months, Weeks, Days, Hours, Minutes, Seconds, Milliseconds, Microseconds, Nanoseconds: Double;
  end;

{ ParseISODateTime: RangeError when no goal matches. }
function ParseISODateTime(const Text: string; const Goals: array of TParseGoal): TParsedDateTime;
{ The same, False instead of a RangeError for text that does not parse
  (an annotation error still throws). }
function TryParseISODateTime(const Text: string; const Goals: array of TParseGoal;
  out Parsed: TParsedDateTime): Boolean;
{ Whether Text is a UTC offset with sub-minute precision allowed, and
  its value. }
function TryParseDateTimeUTCOffset(const Text: string; out Nanoseconds: Int64): Boolean;
{ ParseDateTimeUTCOffset: RangeError when Text is not an offset. }
function ParseDateTimeUTCOffset(const Text: string): Int64;
{ Whether an offset string has seconds (an exact offset to match). }
function OffsetHasSubMinutePrecision(const Text: string): Boolean;
{ ParseTimeZoneIdentifier: RangeError when Text is not a time zone
  identifier. }
function ParseTimeZoneIdentifier(const Text: string): TParsedTimeZone;
function TryParseTimeZoneIdentifier(const Text: string; out Parsed: TParsedTimeZone): Boolean;
{ ParseTemporalTimeZoneString. }
function ParseTemporalTimeZoneString(const Text: string): TParsedTimeZone;
{ ParseTemporalCalendarString: the calendar of an ISO string, or Text
  itself when it is a calendar type's syntax. }
function ParseTemporalCalendarString(const Text: string): string;
{ The fields of a duration string (still to be validated). }
function ParseTemporalDurationString(const Text: string): TParsedDuration;
{ ParseMonthCode on a string: RangeError when it is not a month code. }
procedure ParseMonthCodeText(const Text: string; out MonthNumber: Integer; out IsLeapMonth: Boolean);
function CreateMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): string;
function AsciiLowercase(const Text: string): string;

implementation

uses
  Js.Conversions;

type
  TScanner = record
    Text: string;
    Position: Integer;
  end;

  TAnnotation = record
    Critical: Boolean;
    Key, Value: string;
  end;

  { What a goal matched, before annotation processing. }
  TMatch = record
    Parsed: TParsedDateTime;
    Annotations: array of TAnnotation;
  end;

function AsciiLowercase(const Text: string): string;
var
  Index: Integer;
begin
  Result := Text;
  for Index := 1 to Length(Result) do
    if Result[Index] in ['A'..'Z'] then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
end;

function AtEnd(const S: TScanner): Boolean; inline;
begin
  Result := S.Position > Length(S.Text);
end;

function Peek(const S: TScanner; Offset: Integer = 0): Char; inline;
begin
  if S.Position + Offset <= Length(S.Text) then
    Result := S.Text[S.Position + Offset]
  else
    Result := #0;
end;

function Accept(var S: TScanner; Character: Char): Boolean;
begin
  Result := Peek(S) = Character;
  if Result then
    Inc(S.Position);
end;

function AcceptAny(var S: TScanner; const Characters: TSysCharSet): Boolean;
begin
  Result := Peek(S) in Characters;
  if Result then
    Inc(S.Position);
end;

function IsDigit(Character: Char): Boolean; inline;
begin
  Result := Character in ['0'..'9'];
end;

{ Count digits as a number. }
function Digits(var S: TScanner; Count: Integer; out Value: Int64): Boolean;
var
  Index: Integer;
begin
  Value := 0;
  for Index := 0 to Count - 1 do
    if not IsDigit(Peek(S, Index)) then
      Exit(False);
  for Index := 0 to Count - 1 do
    Value := Value * 10 + Ord(S.Text[S.Position + Index]) - Ord('0');
  Inc(S.Position, Count);
  Result := True;
end;

{ Grammar pieces }

function DateYear(var S: TScanner; out Year: Int64): Boolean;
var
  Start: Integer;
  Negative: Boolean;
begin
  Start := S.Position;
  if Peek(S) in ['+', '-'] then
  begin
    Negative := Peek(S) = '-';
    Inc(S.Position);
    if not Digits(S, 6, Year) then
    begin
      S.Position := Start;
      Exit(False);
    end;
    if Negative and (Year = 0) then
    begin
      S.Position := Start;
      Exit(False);
    end;
    if Negative then
      Year := -Year;
    Exit(True);
  end;
  Result := Digits(S, 4, Year);
end;

function DateMonth(var S: TScanner; out Month: Int64): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Result := Digits(S, 2, Month) and (Month >= 1) and (Month <= 12);
  if not Result then
    S.Position := Start;
end;

function DateDay(var S: TScanner; out Day: Int64): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Result := Digits(S, 2, Day) and (Day >= 1) and (Day <= 31);
  if not Result then
    S.Position := Start;
end;

function IsValidMonthDay(Month, Day: Int64): Boolean;
begin
  case Month of
    2: Result := Day <= 29;
    4, 6, 9, 11: Result := Day <= 30;
  else
    Result := True;
  end;
end;

{ Date: DateSpec[+Extended] | DateSpec[~Extended]. }
function DateSpec(var S: TScanner; out Year, Month, Day: Int64): Boolean;
var
  Start: Integer;
  Extended: Boolean;
begin
  Start := S.Position;
  Result := False;
  if not DateYear(S, Year) then
    Exit;
  Extended := Accept(S, '-');
  if DateMonth(S, Month) and ((not Extended) or Accept(S, '-')) and DateDay(S, Day) then
  begin
    if IsValidMonthDay(Month, Day) and not ((Month = 2) and (Day = 29) and not IsLeapYear(Year)) then
      Exit(True);
  end;
  S.Position := Start;
end;

function Fraction(var S: TScanner; out FractionText: string): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  FractionText := '';
  if not AcceptAny(S, ['.', ',']) then
    Exit(False);
  while IsDigit(Peek(S)) and (Length(FractionText) < 10) do
  begin
    FractionText := FractionText + Peek(S);
    Inc(S.Position);
  end;
  if (FractionText = '') or (Length(FractionText) > 9) then
  begin
    S.Position := Start;
    FractionText := '';
    Exit(False);
  end;
  Result := True;
end;

function Hour(var S: TScanner; out Value: Int64): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Result := Digits(S, 2, Value) and (Value <= 23);
  if not Result then
    S.Position := Start;
end;

function MinuteSecond(var S: TScanner; out Value: Int64): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Result := Digits(S, 2, Value) and (Value <= 59);
  if not Result then
    S.Position := Start;
end;

function TimeSecond(var S: TScanner; out Value: Int64): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Result := Digits(S, 2, Value) and (Value <= 60);
  if not Result then
    S.Position := Start;
end;

procedure SetFraction(var Time: TTimeRecord; const FractionText: string);
var
  Padded: string;
begin
  Padded := Copy(FractionText + '000000000', 1, 9);
  Time.Millisecond := StrToInt(Copy(Padded, 1, 3));
  Time.Microsecond := StrToInt(Copy(Padded, 4, 3));
  Time.Nanosecond := StrToInt(Copy(Padded, 7, 3));
end;

{ Time: TimeSpec[+Extended] | TimeSpec[~Extended]. }
function TimeSpec(var S: TScanner; out Time: TTimeRecord): Boolean;
var
  HourValue, MinuteValue, SecondValue: Int64;
  FractionText: string;
  Start, Mark: Integer;
begin
  Start := S.Position;
  Time := MidnightTime;
  if not Hour(S, HourValue) then
    Exit(False);
  Time.Hour := HourValue;
  if Peek(S) = ':' then
  begin
    Mark := S.Position;
    Inc(S.Position);
    if not MinuteSecond(S, MinuteValue) then
    begin
      S.Position := Mark;
      Exit(True);
    end;
    Time.Minute := MinuteValue;
    if Peek(S) = ':' then
    begin
      Mark := S.Position;
      Inc(S.Position);
      if not TimeSecond(S, SecondValue) then
      begin
        S.Position := Start;
        Exit(False);
      end;
      if SecondValue = 60 then
        SecondValue := 59;
      Time.Second := SecondValue;
      if Fraction(S, FractionText) then
        SetFraction(Time, FractionText);
    end;
    Exit(True);
  end;
  if MinuteSecond(S, MinuteValue) then
  begin
    Time.Minute := MinuteValue;
    if TimeSecond(S, SecondValue) then
    begin
      if SecondValue = 60 then
        SecondValue := 59;
      Time.Second := SecondValue;
      if Fraction(S, FractionText) then
        SetFraction(Time, FractionText);
    end;
  end;
  Result := True;
end;

{ UTCOffset[SubMinutePrecision]; the text matched is returned. }
function UTCOffset(var S: TScanner; SubMinute: Boolean; out Nanoseconds: Int64): Boolean;
var
  Start, Mark: Integer;
  Negative, Extended: Boolean;
  HourValue, MinuteValue, SecondValue: Int64;
  FractionText: string;
  SubSecond: Int64;
begin
  Start := S.Position;
  Nanoseconds := 0;
  if not (Peek(S) in ['+', '-']) then
    Exit(False);
  Negative := Peek(S) = '-';
  Inc(S.Position);
  if not Hour(S, HourValue) then
  begin
    S.Position := Start;
    Exit(False);
  end;
  MinuteValue := 0;
  SecondValue := 0;
  SubSecond := 0;
  Mark := S.Position;
  Extended := Accept(S, ':');
  if MinuteSecond(S, MinuteValue) then
  begin
    Mark := S.Position;
    if SubMinute and ((not Extended) or Accept(S, ':')) then
    begin
      if MinuteSecond(S, SecondValue) then
      begin
        if Fraction(S, FractionText) then
          SubSecond := StrToInt64(Copy(FractionText + '000000000', 1, 9));
      end
      else
        S.Position := Mark;
    end;
  end
  else
  begin
    MinuteValue := 0;
    S.Position := Mark;
  end;
  Nanoseconds := ((HourValue * 60 + MinuteValue) * 60 + SecondValue) * NanosecondsPerSecond + SubSecond;
  if Negative then
    Nanoseconds := -Nanoseconds;
  Result := True;
end;

function IsTZLeadingChar(Character: Char): Boolean; inline;
begin
  Result := Character in ['A'..'Z', 'a'..'z', '.', '_'];
end;

function IsTZChar(Character: Char): Boolean; inline;
begin
  Result := Character in ['A'..'Z', 'a'..'z', '.', '_', '0'..'9', '-', '+'];
end;

function TimeZoneIANAName(var S: TScanner): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  repeat
    if not IsTZLeadingChar(Peek(S)) then
    begin
      S.Position := Start;
      Exit(False);
    end;
    Inc(S.Position);
    while IsTZChar(Peek(S)) do
      Inc(S.Position);
  until not Accept(S, '/');
  Result := True;
end;

{ TimeZoneIdentifier: UTCOffset[~SubMinutePrecision] | TimeZoneIANAName. }
function TimeZoneIdentifier(var S: TScanner; out Identifier: string): Boolean;
var
  Start: Integer;
  Ignored: Int64;
begin
  Start := S.Position;
  if UTCOffset(S, False, Ignored) or TimeZoneIANAName(S) then
  begin
    Identifier := Copy(S.Text, Start, S.Position - Start);
    Exit(True);
  end;
  Identifier := '';
  Result := False;
end;

function TimeZoneAnnotation(var S: TScanner; out Identifier: string): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  Identifier := '';
  if Accept(S, '[') then
  begin
    Accept(S, '!');
    if TimeZoneIdentifier(S, Identifier) and Accept(S, ']') then
      Exit(True);
  end;
  S.Position := Start;
  Identifier := '';
  Result := False;
end;

function Annotation(var S: TScanner; out Item: TAnnotation): Boolean;
var
  Start, KeyStart, ValueStart: Integer;
  ComponentLength: Integer;
begin
  Start := S.Position;
  Result := False;
  Item.Critical := False;
  if not Accept(S, '[') then
    Exit;
  Item.Critical := Accept(S, '!');
  KeyStart := S.Position;
  if not (Peek(S) in ['a'..'z', '_']) then
  begin
    S.Position := Start;
    Exit;
  end;
  Inc(S.Position);
  while Peek(S) in ['a'..'z', '_', '0'..'9', '-'] do
    Inc(S.Position);
  Item.Key := Copy(S.Text, KeyStart, S.Position - KeyStart);
  if not Accept(S, '=') then
  begin
    S.Position := Start;
    Exit;
  end;
  ValueStart := S.Position;
  repeat
    ComponentLength := 0;
    while Peek(S) in ['A'..'Z', 'a'..'z', '0'..'9'] do
    begin
      Inc(S.Position);
      Inc(ComponentLength);
    end;
    if ComponentLength = 0 then
    begin
      S.Position := Start;
      Exit;
    end;
  until not Accept(S, '-');
  Item.Value := Copy(S.Text, ValueStart, S.Position - ValueStart);
  if not Accept(S, ']') then
  begin
    S.Position := Start;
    Exit;
  end;
  Result := True;
end;

{ TimeZoneAnnotation? Annotations?, then the end of the text. }
function AnnotationsToEnd(var S: TScanner; var Match: TMatch; TimeZoneRequired: Boolean): Boolean;
var
  Identifier: string;
  Item: TAnnotation;
begin
  if TimeZoneAnnotation(S, Identifier) then
    Match.Parsed.TimeZoneAnnotation := Identifier
  else if TimeZoneRequired then
    Exit(False);
  SetLength(Match.Annotations, 0);
  while Annotation(S, Item) do
  begin
    SetLength(Match.Annotations, Length(Match.Annotations) + 1);
    Match.Annotations[High(Match.Annotations)] := Item;
  end;
  Result := AtEnd(S);
end;

procedure ClearMatch(out Match: TMatch);
begin
  Match.Parsed.HasYear := False;
  Match.Parsed.Year := 0;
  Match.Parsed.Month := 1;
  Match.Parsed.Day := 1;
  Match.Parsed.HasTime := False;
  Match.Parsed.Time := MidnightTime;
  Match.Parsed.Z := False;
  Match.Parsed.OffsetString := '';
  Match.Parsed.TimeZoneAnnotation := '';
  Match.Parsed.Calendar := '';
  SetLength(Match.Annotations, 0);
end;

{ DateTimeUTCOffset[Z]: records Z or the offset's text. }
function DateTimeUTCOffset(var S: TScanner; AllowZ: Boolean; var Match: TMatch): Boolean;
var
  Start: Integer;
  Ignored: Int64;
begin
  Start := S.Position;
  if AllowZ and AcceptAny(S, ['Z', 'z']) then
  begin
    Match.Parsed.Z := True;
    Exit(True);
  end;
  if UTCOffset(S, True, Ignored) then
  begin
    Match.Parsed.OffsetString := Copy(S.Text, Start, S.Position - Start);
    Exit(True);
  end;
  Result := False;
end;

{ AnnotatedDateTime[Zoned, TimeRequired] and TemporalInstantString. }
function MatchDateTime(const Text: string; AllowZ, TimeRequired, ZoneRequired, OffsetRequired: Boolean;
  out Match: TMatch): Boolean;
var
  S: TScanner;
  Year, Month, Day: Int64;
begin
  ClearMatch(Match);
  S.Text := Text;
  S.Position := 1;
  Result := False;
  if not DateSpec(S, Year, Month, Day) then
    Exit;
  Match.Parsed.HasYear := True;
  Match.Parsed.Year := Year;
  Match.Parsed.Month := Month;
  Match.Parsed.Day := Day;
  if AcceptAny(S, [' ', 'T', 't']) then
  begin
    if not TimeSpec(S, Match.Parsed.Time) then
      Exit;
    Match.Parsed.HasTime := True;
    if not DateTimeUTCOffset(S, AllowZ, Match) and OffsetRequired then
      Exit;
  end
  else if TimeRequired then
    Exit;
  Result := AnnotationsToEnd(S, Match, ZoneRequired);
end;

function WholeYearMonth(const Text: string): Boolean;
var
  S: TScanner;
  Year, Month: Int64;
begin
  S.Text := Text;
  S.Position := 1;
  Result := DateYear(S, Year) and (Accept(S, '-') or True) and DateMonth(S, Month) and AtEnd(S);
end;

function WholeMonthDay(const Text: string): Boolean;
var
  S: TScanner;
  Month, Day: Int64;
begin
  S.Text := Text;
  S.Position := 1;
  if (Peek(S) = '-') and (Peek(S, 1) = '-') then
    Inc(S.Position, 2);
  Result := DateMonth(S, Month) and (Accept(S, '-') or True) and DateDay(S, Day) and AtEnd(S) and
    IsValidMonthDay(Month, Day);
end;

{ AnnotatedTime. }
function MatchTime(const Text: string; out Match: TMatch): Boolean;
var
  S: TScanner;
  Designated: Boolean;
  Start: Integer;
begin
  ClearMatch(Match);
  S.Text := Text;
  S.Position := 1;
  Result := False;
  Designated := AcceptAny(S, ['T', 't']);
  Start := S.Position;
  if not TimeSpec(S, Match.Parsed.Time) then
    Exit;
  Match.Parsed.HasTime := True;
  DateTimeUTCOffset(S, False, Match);
  if not Designated then
  begin
    { Early error: text that is also a month-day or year-month. }
    if WholeMonthDay(Copy(Text, Start, S.Position - Start)) or
      WholeYearMonth(Copy(Text, Start, S.Position - Start)) then
      Exit;
  end;
  Result := AnnotationsToEnd(S, Match, False);
end;

{ AnnotatedYearMonth. }
function MatchYearMonth(const Text: string; out Match: TMatch): Boolean;
var
  S: TScanner;
  Year, Month: Int64;
begin
  ClearMatch(Match);
  S.Text := Text;
  S.Position := 1;
  Result := False;
  if not DateYear(S, Year) then
    Exit;
  Accept(S, '-');
  if not DateMonth(S, Month) then
    Exit;
  Match.Parsed.HasYear := True;
  Match.Parsed.Year := Year;
  Match.Parsed.Month := Month;
  Match.Parsed.Day := 1;
  Result := AnnotationsToEnd(S, Match, False);
end;

{ AnnotatedMonthDay. }
function MatchMonthDay(const Text: string; out Match: TMatch): Boolean;
var
  S: TScanner;
  Month, Day: Int64;
begin
  ClearMatch(Match);
  S.Text := Text;
  S.Position := 1;
  Result := False;
  if (Peek(S) = '-') and (Peek(S, 1) = '-') then
    Inc(S.Position, 2);
  if not DateMonth(S, Month) then
    Exit;
  Accept(S, '-');
  if not DateDay(S, Day) or not IsValidMonthDay(Month, Day) then
    Exit;
  Match.Parsed.Month := Month;
  Match.Parsed.Day := Day;
  Result := AnnotationsToEnd(S, Match, False);
end;

{ Reads the calendar from the annotations (ParseISODateTime steps). }
procedure ProcessAnnotations(var Match: TMatch);
var
  Index: Integer;
  CalendarWasCritical, HaveCalendar: Boolean;
begin
  CalendarWasCritical := False;
  HaveCalendar := False;
  for Index := 0 to High(Match.Annotations) do
    with Match.Annotations[Index] do
      if Key = 'u-ca' then
      begin
        if not HaveCalendar then
        begin
          HaveCalendar := True;
          Match.Parsed.Calendar := Value;
          CalendarWasCritical := Critical;
        end
        else if Critical or CalendarWasCritical then
          ThrowRangeError('A string has more than one calendar annotation, one of them critical');
      end
      else if Critical then
        ThrowRangeError('A string has an unknown critical annotation [!' + Key + '=' + Value + ']');
end;

function TryParseISODateTime(const Text: string; const Goals: array of TParseGoal;
  out Parsed: TParsedDateTime): Boolean;
var
  Index: Integer;
  Match: TMatch;
  Matched, ShortForm: Boolean;
begin
  for Index := 0 to High(Goals) do
  begin
    ShortForm := False;
    case Goals[Index] of
      pgDateTime:
        Matched := MatchDateTime(Text, False, False, False, False, Match);
      pgZonedDateTime:
        Matched := MatchDateTime(Text, True, False, True, False, Match);
      pgInstant:
        Matched := MatchDateTime(Text, True, True, False, True, Match);
      pgTime:
        begin
          Matched := MatchTime(Text, Match);
          if not Matched then
            Matched := MatchDateTime(Text, False, True, False, False, Match);
        end;
      pgYearMonth:
        begin
          Matched := MatchYearMonth(Text, Match);
          ShortForm := Matched;
          if not Matched then
            Matched := MatchDateTime(Text, False, False, False, False, Match);
        end;
      pgMonthDay:
        begin
          Matched := MatchMonthDay(Text, Match);
          ShortForm := Matched;
          if not Matched then
            Matched := MatchDateTime(Text, False, False, False, False, Match);
        end;
    else
      Matched := False;
    end;
    if Matched then
    begin
      ProcessAnnotations(Match);
      if ShortForm and (Match.Parsed.Calendar <> '') and (AsciiLowercase(Match.Parsed.Calendar) <> 'iso8601') then
        ThrowRangeError('A year-month or month-day string without a full date takes only the ISO 8601 calendar');
      Parsed := Match.Parsed;
      Exit(True);
    end;
  end;
  ClearMatch(Match);
  Parsed := Match.Parsed;
  Result := False;
end;

function ParseISODateTime(const Text: string; const Goals: array of TParseGoal): TParsedDateTime;
begin
  if not TryParseISODateTime(Text, Goals, Result) then
    ThrowRangeError('Invalid ISO 8601 / RFC 9557 string: ' + Text);
end;

function TryParseDateTimeUTCOffset(const Text: string; out Nanoseconds: Int64): Boolean;
var
  S: TScanner;
begin
  S.Text := Text;
  S.Position := 1;
  Result := UTCOffset(S, True, Nanoseconds) and AtEnd(S);
end;

function ParseDateTimeUTCOffset(const Text: string): Int64;
begin
  if not TryParseDateTimeUTCOffset(Text, Result) then
    ThrowRangeError('Invalid UTC offset: ' + Text);
end;

function OffsetHasSubMinutePrecision(const Text: string): Boolean;
var
  S: TScanner;
  Ignored: Int64;
begin
  { ±HH, ±HHMM and ±HH:MM are minute precision; anything longer has
    seconds. }
  S.Text := Text;
  S.Position := 1;
  Result := UTCOffset(S, False, Ignored) and AtEnd(S);
  Result := not Result;
end;

function TryParseTimeZoneIdentifier(const Text: string; out Parsed: TParsedTimeZone): Boolean;
var
  S: TScanner;
  Nanoseconds: Int64;
begin
  S.Text := Text;
  S.Position := 1;
  Parsed.IsOffset := False;
  Parsed.OffsetMinutes := 0;
  Parsed.Name := '';
  if UTCOffset(S, False, Nanoseconds) and AtEnd(S) then
  begin
    Parsed.IsOffset := True;
    Parsed.OffsetMinutes := Nanoseconds div NanosecondsPerMinute;
    Exit(True);
  end;
  S.Position := 1;
  if TimeZoneIANAName(S) and AtEnd(S) then
  begin
    Parsed.Name := Text;
    Exit(True);
  end;
  Result := False;
end;

function ParseTimeZoneIdentifier(const Text: string): TParsedTimeZone;
begin
  if not TryParseTimeZoneIdentifier(Text, Result) then
    ThrowRangeError('Invalid time zone identifier: ' + Text);
end;

function ParseTemporalTimeZoneString(const Text: string): TParsedTimeZone;
var
  Parsed: TParsedDateTime;
begin
  if TryParseTimeZoneIdentifier(Text, Result) then
    Exit;
  Parsed := ParseISODateTime(Text, [pgZonedDateTime, pgDateTime, pgInstant, pgTime, pgMonthDay, pgYearMonth]);
  if Parsed.TimeZoneAnnotation <> '' then
    Exit(ParseTimeZoneIdentifier(Parsed.TimeZoneAnnotation));
  if Parsed.Z then
    Exit(ParseTimeZoneIdentifier('UTC'));
  if Parsed.OffsetString <> '' then
    Exit(ParseTimeZoneIdentifier(Parsed.OffsetString));
  ThrowRangeError('A string without a time zone: ' + Text);
end;

function ParseTemporalCalendarString(const Text: string): string;
var
  Parsed: TParsedDateTime;
  S: TScanner;
  Item: TAnnotation;
begin
  if TryParseISODateTime(Text, [pgZonedDateTime, pgDateTime, pgInstant, pgTime, pgMonthDay, pgYearMonth],
    Parsed) then
  begin
    if Parsed.Calendar = '' then
      Exit('iso8601');
    Exit(Parsed.Calendar);
  end;
  { An AnnotationValue alone. }
  S.Text := '[a=' + Text + ']';
  S.Position := 1;
  if not (Annotation(S, Item) and AtEnd(S)) then
    ThrowRangeError('Invalid calendar: ' + Text);
  Result := Text;
end;

{ Durations }

function DecimalDigits(var S: TScanner; out Text: string): Boolean;
var
  Start: Integer;
begin
  Start := S.Position;
  while IsDigit(Peek(S)) do
    Inc(S.Position);
  Text := Copy(S.Text, Start, S.Position - Start);
  Result := Text <> '';
end;

function DigitsToNumber(const Text: string): Double;
var
  Index: Integer;
begin
  { Long digit strings only matter as far as being too large. }
  Result := 0;
  for Index := 1 to Length(Text) do
    Result := Result * 10 + (Ord(Text[Index]) - Ord('0'));
  if Length(Text) <= 15 then
    Exit;
  Result := TextToNumber(Text);
end;

function ParseTemporalDurationString(const Text: string): TParsedDuration;
var
  S: TScanner;
  Negative: Boolean;
  Number, FractionText, Part: string;
  Designator: Char;
  Stage, NewStage: Integer;
  HaveDate, HaveTime, FractionSeen: Boolean;
  Values: array[0..6] of string;
  Fractions: array[4..6] of string;
  Total, Quotient: TTemporalInteger;
  Rest: Int64;
  Factor: Double;
  Scale: Int64;
  Index: Integer;

  procedure Fail;
  begin
    ThrowRangeError('Invalid duration string: ' + Text);
  end;

begin
  S.Text := Text;
  S.Position := 1;
  for Index := 0 to 6 do
    Values[Index] := '';
  for Index := 4 to 6 do
    Fractions[Index] := '';
  Negative := False;
  if Peek(S) in ['+', '-'] then
  begin
    Negative := Peek(S) = '-';
    Inc(S.Position);
  end;
  if not AcceptAny(S, ['P', 'p']) then
    Fail;
  { Date part: Y, M, W, D in order, each optional. }
  Stage := -1;
  HaveDate := False;
  while IsDigit(Peek(S)) do
  begin
    DecimalDigits(S, Number);
    Designator := UpCase(Peek(S));
    case Designator of
      'Y': NewStage := 0;
      'M': NewStage := 1;
      'W': NewStage := 2;
      'D': NewStage := 3;
    else
      NewStage := -1;
    end;
    if (NewStage <= Stage) then
      Fail;
    Inc(S.Position);
    Values[NewStage] := Number;
    Stage := NewStage;
    HaveDate := True;
  end;
  HaveTime := False;
  if AcceptAny(S, ['T', 't']) then
  begin
    Stage := 3;
    FractionSeen := False;
    while IsDigit(Peek(S)) do
    begin
      if FractionSeen then
        Fail;
      DecimalDigits(S, Number);
      Part := '';
      if Peek(S) in ['.', ','] then
      begin
        if not Fraction(S, Part) then
          Fail;
        FractionSeen := True;
      end;
      Designator := UpCase(Peek(S));
      case Designator of
        'H': NewStage := 4;
        'M': NewStage := 5;
        'S': NewStage := 6;
      else
        NewStage := -1;
      end;
      if NewStage <= Stage then
        Fail;
      Inc(S.Position);
      Values[NewStage] := Number;
      Fractions[NewStage] := Part;
      Stage := NewStage;
      HaveTime := True;
    end;
    if not HaveTime then
      Fail;
  end;
  if not AtEnd(S) or not (HaveDate or HaveTime) then
    Fail;

  Result.Years := DigitsToNumber(Values[0]);
  Result.Months := DigitsToNumber(Values[1]);
  Result.Weeks := DigitsToNumber(Values[2]);
  Result.Days := DigitsToNumber(Values[3]);
  Result.Hours := DigitsToNumber(Values[4]);
  Result.Minutes := 0;
  Result.Seconds := 0;
  Result.Milliseconds := 0;
  Result.Microseconds := 0;
  Result.Nanoseconds := 0;
  { The fraction of the smallest unit given, in whole nanoseconds. }
  Total := WideInteger(0);
  if Fractions[4] <> '' then
  begin
    Scale := 1;
    for Index := 1 to Length(Fractions[4]) do
      Scale := Scale * 10;
    Total := WideInteger(StrToInt64(Fractions[4])) * NanosecondsPerHour;
    WideDivModInt64(Total, Scale, Total, Rest);
  end
  else
  begin
    Result.Minutes := DigitsToNumber(Values[5]);
    if Fractions[5] <> '' then
    begin
      Scale := 1;
      for Index := 1 to Length(Fractions[5]) do
        Scale := Scale * 10;
      Total := WideInteger(StrToInt64(Fractions[5])) * NanosecondsPerMinute;
      WideDivModInt64(Total, Scale, Total, Rest);
    end
    else
    begin
      Result.Seconds := DigitsToNumber(Values[6]);
      if Fractions[6] <> '' then
        Total := WideInteger(StrToInt64(Copy(Fractions[6] + '000000000', 1, 9)));
    end;
  end;
  if not WideIsZero(Total) then
  begin
    WideDivModInt64(Total, NanosecondsPerMinute, Quotient, Rest);
    Result.Minutes := Result.Minutes + WideToInt64(Quotient);
    Result.Seconds := Result.Seconds + Rest div NanosecondsPerSecond;
    Rest := Rest mod NanosecondsPerSecond;
    Result.Milliseconds := Rest div 1000000;
    Result.Microseconds := (Rest div 1000) mod 1000;
    Result.Nanoseconds := Rest mod 1000;
  end;
  if Negative then
  begin
    Factor := -1;
    Result.Years := Result.Years * Factor;
    Result.Months := Result.Months * Factor;
    Result.Weeks := Result.Weeks * Factor;
    Result.Days := Result.Days * Factor;
    Result.Hours := Result.Hours * Factor;
    Result.Minutes := Result.Minutes * Factor;
    Result.Seconds := Result.Seconds * Factor;
    Result.Milliseconds := Result.Milliseconds * Factor;
    Result.Microseconds := Result.Microseconds * Factor;
    Result.Nanoseconds := Result.Nanoseconds * Factor;
  end;
end;

{ Month codes }

procedure ParseMonthCodeText(const Text: string; out MonthNumber: Integer; out IsLeapMonth: Boolean);
var
  Valid: Boolean;
begin
  MonthNumber := 0;
  IsLeapMonth := False;
  Valid := ((Length(Text) = 3) or (Length(Text) = 4)) and (Text[1] = 'M') and IsDigit(Text[2]) and IsDigit(Text[3]);
  if Valid then
  begin
    MonthNumber := (Ord(Text[2]) - Ord('0')) * 10 + Ord(Text[3]) - Ord('0');
    if Length(Text) = 4 then
    begin
      Valid := Text[4] = 'L';
      IsLeapMonth := True;
    end
    else
      Valid := MonthNumber <> 0;
  end;
  if not Valid then
    ThrowRangeError('Invalid month code: ' + Text);
end;

function CreateMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): string;
begin
  Result := 'M' + Chr(Ord('0') + MonthNumber div 10) + Chr(Ord('0') + MonthNumber mod 10);
  if IsLeapMonth then
    Result := Result + 'L';
end;

end.
