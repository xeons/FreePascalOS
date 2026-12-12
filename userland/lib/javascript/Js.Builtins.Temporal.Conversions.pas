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
  Converting script values to Temporal values: the ToTemporalX
  operations (from Temporal objects, property bags and strings),
  PrepareCalendarFields, the calendar and time zone identifiers,
  InterpretISODateTimeOffset and the relativeTo option.

  The results are Pascal records; the callers make the objects.
}
unit Js.Builtins.Temporal.Conversions;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Parser,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations;

type
  TNonCalendarFields = (ncNone, ncTime, ncTimeWithOffset, ncTimeWithTimeZoneAndOffset);
  TRequiredFields = (rfNone, rfPartial, rfTimeZone);
  TCalendarFieldNames = (cnDate, cnYearMonth, cnMonthDay, cnDay, cnYear);
  TOffsetBehaviour = (obOption, obExact, obWall);

  TDateValue = record
    Date: TIsoDate;
    Calendar: string;
  end;

  TDateTimeValue = record
    DateTime: TIsoDateTime;
    Calendar: string;
  end;

  TZonedValue = record
    EpochNanoseconds: TTemporalInteger;
    TimeZone: TTimeZone;
    Calendar: string;
  end;

  TRelativeToKind = (rtNone, rtPlain, rtZoned);

  TRelativeTo = record
    Kind: TRelativeToKind;
    Plain: TDateValue;
    Zoned: TZonedValue;
  end;

  { A time record whose fields may be missing (ToTemporalTimeRecord
    with ~partial~). }
  TPartialTime = record
    Present: set of 0..5;
    Values: array[0..5] of Int64;
  end;

function ToTemporalCalendarIdentifier(R: TJsRealm; Value: TJsValue): string;
function GetTemporalCalendarIdentifierWithISODefault(R: TJsRealm; Item: TJsObject): string;
function ToTemporalTimeZoneIdentifier(R: TJsRealm; Value: TJsValue): TTimeZone;
function PrepareCalendarFields(R: TJsRealm; const Calendar: string; Bag: TJsObject; Names: TCalendarFieldNames;
  NonCalendar: TNonCalendarFields; Required: TRequiredFields): TCalendarFields;
function ToTemporalTimeRecord(R: TJsRealm; Bag: TJsObject; Partial: Boolean): TPartialTime;

function ToTemporalInstant(R: TJsRealm; Value: TJsValue): TTemporalInteger;
function ToTemporalDate(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
function ToTemporalDateTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateTimeValue;
function ToTemporalTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TTimeRecord;
function ToTimeRecordOrMidnight(R: TJsRealm; Value: TJsValue): TTimeRecord;
function ToTemporalYearMonth(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
function ToTemporalMonthDay(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
function ToTemporalZonedDateTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TZonedValue;
function ToTemporalDuration(R: TJsRealm; Value: TJsValue): TDurationFields;
{ ToTemporalPartialDurationRecord: Present has a bit per field. }
function ToTemporalPartialDurationRecord(R: TJsRealm; Value: TJsValue; out Present: Integer): TDurationFields;
function InterpretTemporalDateTimeFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDateTime;
function InterpretISODateTimeOffset(const Date: TIsoDate; HasTime: Boolean; const Time: TTimeRecord;
  Behaviour: TOffsetBehaviour; OffsetNanoseconds: Int64; const TimeZone: TTimeZone;
  Disambiguation: TDisambiguation; OffsetOption: TOffsetOption; MatchMinutes: Boolean): TTemporalInteger;
function GetTemporalRelativeToOption(R: TJsRealm; Options: TJsObject): TRelativeTo;
{ The argument of with(): an object, not a Temporal object and without
  calendar or timeZone (TypeError otherwise). }
function RejectTemporalLikeObject(R: TJsRealm; Value: TJsValue): TJsObject;

{ The fields of a parsed duration string (zeros positive). }
function DurationFromParse(const Parsed: TParsedDuration): TDurationFields;

implementation

uses
  Math,
  Js.Conversions,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options;

function ToTemporalCalendarIdentifier(R: TJsRealm; Value: TJsValue): string;
var
  Target: TJsObject;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainDate then
      Exit(TTemporalPlainDate(Target).Calendar);
    if Target is TTemporalPlainDateTime then
      Exit(TTemporalPlainDateTime(Target).Calendar);
    if Target is TTemporalPlainYearMonth then
      Exit(TTemporalPlainYearMonth(Target).Calendar);
    if Target is TTemporalPlainMonthDay then
      Exit(TTemporalPlainMonthDay(Target).Calendar);
    if Target is TTemporalZonedDateTime then
      Exit(TTemporalZonedDateTime(Target).Calendar);
  end;
  Result := CanonicalizeCalendar(ParseTemporalCalendarString(RequireText(R, Value, 'A calendar')));
end;

function GetTemporalCalendarIdentifierWithISODefault(R: TJsRealm; Item: TJsObject): string;
var
  Value: TJsValue;
begin
  if HasCalendarOrTimeZoneSlot(JsObjectValue(Item)) then
    Exit(ToTemporalCalendarIdentifier(R, JsObjectValue(Item)));
  Value := GetField(R, Item, 'calendar');
  if Value = JsUndefined then
    Exit(IsoCalendarName);
  Result := ToTemporalCalendarIdentifier(R, Value);
end;

function ToTemporalTimeZoneIdentifier(R: TJsRealm; Value: TJsValue): TTimeZone;
begin
  if IsZonedDateTime(Value) then
    Exit(TTemporalZonedDateTime(JsAsObject(Value)).TimeZone);
  Result := TimeZoneFromString(RequireText(R, Value, 'A time zone'));
end;

function FieldName(Key: TCalendarFieldKey): string;
const
  Names: array[TCalendarFieldKey] of string = ('day', 'era', 'eraYear', 'hour', 'microsecond', 'millisecond',
    'minute', 'month', 'monthCode', 'nanosecond', 'offset', 'second', 'timeZone', 'year');
begin
  Result := Names[Key];
end;

function PrimitiveText(R: TJsRealm; Value: TJsValue; const What: string): string;
var
  Primitive: TJsValue;
begin
  Primitive := ToPrimitive(R, Value, ptString);
  CheckPending(Primitive);
  Result := RequireText(R, Primitive, What);
end;

function PrepareCalendarFields(R: TJsRealm; const Calendar: string; Bag: TJsObject; Names: TCalendarFieldNames;
  NonCalendar: TNonCalendarFields; Required: TRequiredFields): TCalendarFields;
var
  Keys: TCalendarFieldKeys;
  Key: TCalendarFieldKey;
  Value: TJsValue;
  Number: Double;
  MonthNumber: Integer;
  IsLeapMonth: Boolean;
  Text: string;
  AnyPresent: Boolean;
begin
  case Names of
    cnDate: Keys := [ckDay, ckMonth, ckMonthCode, ckYear];
    cnYearMonth: Keys := [ckMonth, ckMonthCode, ckYear];
    cnMonthDay: Keys := [ckDay, ckMonth, ckMonthCode, ckYear];
    cnDay: Keys := [ckDay];
  else
    Keys := [ckYear];
  end;
  if CalendarHasEras(Calendar) and (Keys * [ckYear] <> []) then
    Keys := Keys + [ckEra, ckEraYear];
  case NonCalendar of
    ncTime: Keys := Keys + [ckHour, ckMicrosecond, ckMillisecond, ckMinute, ckNanosecond, ckSecond];
    ncTimeWithOffset: Keys := Keys + [ckHour, ckMicrosecond, ckMillisecond, ckMinute, ckNanosecond, ckSecond,
      ckOffset];
    ncTimeWithTimeZoneAndOffset: Keys := Keys + [ckHour, ckMicrosecond, ckMillisecond, ckMinute, ckNanosecond,
      ckSecond, ckOffset, ckTimeZone];
  end;
  Result := EmptyFields;
  AnyPresent := False;
  for Key := Low(TCalendarFieldKey) to High(TCalendarFieldKey) do
  begin
    if not (Key in Keys) then
      Continue;
    Value := GetField(R, Bag, FieldName(Key));
    if Value = JsUndefined then
    begin
      if (Required = rfTimeZone) and (Key = ckTimeZone) then
        ThrowTypeError('The timeZone property is required');
      Continue;
    end;
    AnyPresent := True;
    Include(Result.Present, Key);
    case Key of
      ckEraYear, ckYear, ckHour, ckMinute, ckSecond, ckMillisecond, ckMicrosecond, ckNanosecond:
        begin
          Number := ToIntegerWithTruncation(R, Value, FieldName(Key));
          case Key of
            ckEraYear: Result.EraYear := ClampToInt64(Number);
            ckYear: Result.Year := ClampToInt64(Number);
            ckHour: Result.Hour := ClampToInt64(Number);
            ckMinute: Result.Minute := ClampToInt64(Number);
            ckSecond: Result.Second := ClampToInt64(Number);
            ckMillisecond: Result.Millisecond := ClampToInt64(Number);
            ckMicrosecond: Result.Microsecond := ClampToInt64(Number);
            ckNanosecond: Result.Nanosecond := ClampToInt64(Number);
          end;
        end;
      ckMonth, ckDay:
        begin
          Number := ToPositiveIntegerWithTruncation(R, Value, FieldName(Key));
          if Key = ckMonth then
            Result.Month := ClampToInt64(Number)
          else
            Result.Day := ClampToInt64(Number);
        end;
      ckEra:
        Result.Era := ValueToText(R, Value);
      ckTimeZone:
        Result.TimeZone := ToTemporalTimeZoneIdentifier(R, Value);
      ckMonthCode:
        begin
          Text := PrimitiveText(R, Value, 'monthCode');
          ParseMonthCodeText(Text, MonthNumber, IsLeapMonth);
          Result.MonthCode := CreateMonthCode(MonthNumber, IsLeapMonth);
        end;
      ckOffset:
        begin
          Text := PrimitiveText(R, Value, 'offset');
          ParseDateTimeUTCOffset(Text);
          Result.Offset := Text;
        end;
    end;
  end;
  if (Required = rfPartial) and not AnyPresent then
    ThrowTypeError('The object has none of the properties expected');
end;

function ToTemporalTimeRecord(R: TJsRealm; Bag: TJsObject; Partial: Boolean): TPartialTime;
const
  { Alphabetical: hour, microsecond, millisecond, minute, nanosecond,
    second; stored as hour, minute, second, millisecond, microsecond,
    nanosecond. }
  Names: array[0..5] of string = ('hour', 'microsecond', 'millisecond', 'minute', 'nanosecond', 'second');
  Slots: array[0..5] of Integer = (0, 4, 3, 1, 5, 2);
var
  Index: Integer;
  Value: TJsValue;
  Any: Boolean;
begin
  Result.Present := [];
  for Index := 0 to 5 do
    Result.Values[Index] := 0;
  Any := False;
  for Index := 0 to 5 do
  begin
    Value := GetField(R, Bag, Names[Index]);
    if Value <> JsUndefined then
    begin
      Result.Values[Slots[Index]] := ClampToInt64(ToIntegerWithTruncation(R, Value, Names[Index]));
      Include(Result.Present, Slots[Index]);
      Any := True;
    end;
  end;
  if not Any then
    ThrowTypeError('The object has no time properties');
  if not Partial then
    Result.Present := [0..5];
end;

function ToTemporalInstant(R: TJsRealm; Value: TJsValue): TTemporalInteger;
var
  Parsed: TParsedDateTime;
  OffsetNanoseconds: Int64;
  Balanced: TIsoDateTime;
begin
  if JsIsObject(Value) then
  begin
    if IsInstant(Value) then
      Exit(TTemporalInstant(JsAsObject(Value)).EpochNanoseconds);
    if IsZonedDateTime(Value) then
      Exit(TTemporalZonedDateTime(JsAsObject(Value)).EpochNanoseconds);
    Value := ToPrimitive(R, Value, ptString);
    CheckPending(Value);
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'An instant'), [pgInstant]);
  if Parsed.Z then
    OffsetNanoseconds := 0
  else
    OffsetNanoseconds := ParseDateTimeUTCOffset(Parsed.OffsetString);
  with Parsed do
    Balanced := BalanceISODateTime(Year, Month, Day, Time.Hour, Time.Minute, Time.Second, Time.Millisecond,
      Time.Microsecond, Time.Nanosecond - OffsetNanoseconds);
  CheckISODaysRange(Balanced.Date);
  Result := GetUTCEpochNanoseconds(Balanced);
  CheckEpochNanoseconds(Result);
end;

function CalendarOfParse(const Parsed: TParsedDateTime): string;
begin
  if Parsed.Calendar = '' then
    Result := IsoCalendarName
  else
    Result := CanonicalizeCalendar(Parsed.Calendar);
end;

function ToTemporalDate(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
var
  Target: TJsObject;
  Fields: TCalendarFields;
  Overflow: TOverflow;
  Parsed: TParsedDateTime;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainDate then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.Date := TTemporalPlainDate(Target).Date;
      Result.Calendar := TTemporalPlainDate(Target).Calendar;
      Exit;
    end;
    if Target is TTemporalZonedDateTime then
    begin
      with TTemporalZonedDateTime(Target) do
      begin
        Result.Date := GetISODateTimeFor(TimeZone, EpochNanoseconds).Date;
        Result.Calendar := Calendar;
      end;
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Exit;
    end;
    if Target is TTemporalPlainDateTime then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.Date := TTemporalPlainDateTime(Target).DateTime.Date;
      Result.Calendar := TTemporalPlainDateTime(Target).Calendar;
      Exit;
    end;
    Result.Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Result.Calendar, Target, cnDate, ncNone, rfNone);
    Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
    Result.Date := CalendarDateFromFields(Result.Calendar, Fields, Overflow);
    Exit;
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'A date'), [pgDateTime]);
  Result.Calendar := CalendarOfParse(Parsed);
  GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
  Result.Date := MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day);
  CheckISODateLimits(Result.Date);
end;

function InterpretTemporalDateTimeFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDateTime;
begin
  Result.Date := CalendarDateFromFields(Calendar, Fields, Overflow);
  Result.Time := RegulateTime(Fields.Hour, Fields.Minute, Fields.Second, Fields.Millisecond, Fields.Microsecond,
    Fields.Nanosecond, Overflow);
end;

function ToTemporalDateTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateTimeValue;
var
  Target: TJsObject;
  Fields: TCalendarFields;
  Overflow: TOverflow;
  Parsed: TParsedDateTime;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainDateTime then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.DateTime := TTemporalPlainDateTime(Target).DateTime;
      Result.Calendar := TTemporalPlainDateTime(Target).Calendar;
      Exit;
    end;
    if Target is TTemporalZonedDateTime then
    begin
      with TTemporalZonedDateTime(Target) do
      begin
        Result.DateTime := GetISODateTimeFor(TimeZone, EpochNanoseconds);
        Result.Calendar := Calendar;
      end;
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Exit;
    end;
    if Target is TTemporalPlainDate then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.DateTime := MakeDateTime(TTemporalPlainDate(Target).Date, MidnightTime);
      Result.Calendar := TTemporalPlainDate(Target).Calendar;
      Exit;
    end;
    Result.Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Result.Calendar, Target, cnDate, ncTime, rfNone);
    Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
    Result.DateTime := InterpretTemporalDateTimeFields(Result.Calendar, Fields, Overflow);
    CheckISODateTimeLimits(Result.DateTime);
    Exit;
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'A date-time'), [pgDateTime]);
  Result.Calendar := CalendarOfParse(Parsed);
  GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
  Result.DateTime := MakeDateTime(MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day), Parsed.Time);
  CheckISODateTimeLimits(Result.DateTime);
end;

function ToTemporalTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TTimeRecord;
var
  Target: TJsObject;
  Partial: TPartialTime;
  Overflow: TOverflow;
  Parsed: TParsedDateTime;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainTime then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Exit(TTemporalPlainTime(Target).Time);
    end;
    if Target is TTemporalPlainDateTime then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Exit(TTemporalPlainDateTime(Target).DateTime.Time);
    end;
    if Target is TTemporalZonedDateTime then
    begin
      with TTemporalZonedDateTime(Target) do
        Result := GetISODateTimeFor(TimeZone, EpochNanoseconds).Time;
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Exit;
    end;
    Partial := ToTemporalTimeRecord(R, Target, False);
    Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
    with Partial do
      Result := RegulateTime(Values[0], Values[1], Values[2], Values[3], Values[4], Values[5], Overflow);
    Exit;
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'A time'), [pgTime]);
  GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
  Result := Parsed.Time;
end;

function ToTimeRecordOrMidnight(R: TJsRealm; Value: TJsValue): TTimeRecord;
begin
  if Value = JsUndefined then
    Exit(MidnightTime);
  Result := ToTemporalTime(R, Value, JsUndefined);
end;

function ToTemporalYearMonth(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
var
  Target: TJsObject;
  Fields: TCalendarFields;
  Overflow: TOverflow;
  Parsed: TParsedDateTime;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainYearMonth then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.Date := TTemporalPlainYearMonth(Target).Date;
      Result.Calendar := TTemporalPlainYearMonth(Target).Calendar;
      Exit;
    end;
    Result.Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Result.Calendar, Target, cnYearMonth, ncNone, rfNone);
    Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
    Result.Date := CalendarYearMonthFromFields(Result.Calendar, Fields, Overflow);
    Exit;
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'A year-month'), [pgYearMonth]);
  Result.Calendar := CalendarOfParse(Parsed);
  GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
  Result.Date := MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day);
  CheckISOYearMonthLimits(Result.Date);
  Fields := ISODateToFields(Result.Calendar, Result.Date, ftYearMonth);
  Result.Date := CalendarYearMonthFromFields(Result.Calendar, Fields, ofConstrain);
end;

function ToTemporalMonthDay(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TDateValue;
var
  Target: TJsObject;
  Fields: TCalendarFields;
  Overflow: TOverflow;
  Parsed: TParsedDateTime;
begin
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalPlainMonthDay then
    begin
      GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
      Result.Date := TTemporalPlainMonthDay(Target).Date;
      Result.Calendar := TTemporalPlainMonthDay(Target).Calendar;
      Exit;
    end;
    Result.Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Result.Calendar, Target, cnMonthDay, ncNone, rfNone);
    Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
    Result.Date := CalendarMonthDayFromFields(Result.Calendar, Fields, Overflow);
    Exit;
  end;
  Parsed := ParseISODateTime(RequireText(R, Value, 'A month-day'), [pgMonthDay]);
  Result.Calendar := CalendarOfParse(Parsed);
  GetTemporalOverflowOption(R, GetOptionsObject(R, Options));
  if Result.Calendar = IsoCalendarName then
  begin
    Result.Date := MakeIsoDate(1972, Parsed.Month, Parsed.Day);
    Exit;
  end;
  Result.Date := MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day);
  CheckISODateLimits(Result.Date);
  Fields := ISODateToFields(Result.Calendar, Result.Date, ftMonthDay);
  Result.Date := CalendarMonthDayFromFields(Result.Calendar, Fields, ofConstrain);
end;

function InterpretISODateTimeOffset(const Date: TIsoDate; HasTime: Boolean; const Time: TTimeRecord;
  Behaviour: TOffsetBehaviour; OffsetNanoseconds: Int64; const TimeZone: TTimeZone;
  Disambiguation: TDisambiguation; OffsetOption: TOffsetOption; MatchMinutes: Boolean): TTemporalInteger;
var
  DateTime, Balanced: TIsoDateTime;
  Utc, Candidate: TTemporalInteger;
  Possible: TEpochNanosecondsList;
  Index: Integer;
  CandidateOffset: Int64;
begin
  if not HasTime then
    Exit(GetStartOfDay(TimeZone, Date));
  DateTime := MakeDateTime(Date, Time);
  if (Behaviour = obWall) or (OffsetOption = ooIgnore) then
    Exit(GetEpochNanosecondsFor(TimeZone, DateTime, Disambiguation));
  if (Behaviour = obExact) or (OffsetOption = ooUse) then
  begin
    Balanced := BalanceISODateTime(Date.Year, Date.Month, Date.Day, Time.Hour, Time.Minute, Time.Second,
      Time.Millisecond, Time.Microsecond, Time.Nanosecond - OffsetNanoseconds);
    CheckISODaysRange(Balanced.Date);
    Result := GetUTCEpochNanoseconds(Balanced);
    CheckEpochNanoseconds(Result);
    Exit;
  end;
  CheckISODaysRange(Date);
  Utc := GetUTCEpochNanoseconds(DateTime);
  Possible := GetPossibleEpochNanoseconds(TimeZone, DateTime);
  for Index := 0 to High(Possible) do
  begin
    Candidate := Possible[Index];
    CandidateOffset := WideToInt64(Utc - Candidate);
    if (CandidateOffset = OffsetNanoseconds) or (MatchMinutes and
      (RoundInt64ToIncrement(CandidateOffset, NanosecondsPerMinute, rmHalfExpand) = OffsetNanoseconds)) then
      Exit(Candidate);
  end;
  if OffsetOption = ooReject then
    ThrowRangeError('The offset ' + FormatUTCOffsetNanoseconds(OffsetNanoseconds) + ' is not valid for ' +
      ISODateTimeToString(DateTime, IsoCalendarName, PrecisionAuto, scNever) + ' in ' + TimeZone.Identifier);
  Result := DisambiguatePossibleEpochNanoseconds(Possible, TimeZone, DateTime, Disambiguation);
end;

function ToTemporalZonedDateTime(R: TJsRealm; Value: TJsValue; const Options: TJsValue): TZonedValue;
var
  Target, Resolved: TJsObject;
  Fields: TCalendarFields;
  Overflow: TOverflow;
  Disambiguation: TDisambiguation;
  OffsetOption: TOffsetOption;
  Parsed: TParsedDateTime;
  DateTime: TIsoDateTime;
  Date: TIsoDate;
  HasTime, MatchMinutes, HasUTCDesignator, HasOffset: Boolean;
  OffsetText: string;
  Behaviour: TOffsetBehaviour;
  OffsetNanoseconds: Int64;
begin
  MatchMinutes := False;
  HasUTCDesignator := False;
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalZonedDateTime then
    begin
      Resolved := GetOptionsObject(R, Options);
      GetTemporalDisambiguationOption(R, Resolved);
      GetTemporalOffsetOption(R, Resolved, ooReject);
      GetTemporalOverflowOption(R, Resolved);
      Result.EpochNanoseconds := TTemporalZonedDateTime(Target).EpochNanoseconds;
      Result.TimeZone := TTemporalZonedDateTime(Target).TimeZone;
      Result.Calendar := TTemporalZonedDateTime(Target).Calendar;
      Exit;
    end;
    Result.Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Result.Calendar, Target, cnDate, ncTimeWithTimeZoneAndOffset, rfTimeZone);
    Result.TimeZone := Fields.TimeZone;
    HasOffset := ckOffset in Fields.Present;
    OffsetText := Fields.Offset;
    Resolved := GetOptionsObject(R, Options);
    Disambiguation := GetTemporalDisambiguationOption(R, Resolved);
    OffsetOption := GetTemporalOffsetOption(R, Resolved, ooReject);
    Overflow := GetTemporalOverflowOption(R, Resolved);
    DateTime := InterpretTemporalDateTimeFields(Result.Calendar, Fields, Overflow);
    Date := DateTime.Date;
    HasTime := True;
  end
  else
  begin
    Parsed := ParseISODateTime(RequireText(R, Value, 'A zoned date-time'), [pgZonedDateTime]);
    Result.TimeZone := TimeZoneFromString(Parsed.TimeZoneAnnotation);
    HasUTCDesignator := Parsed.Z;
    Result.Calendar := CalendarOfParse(Parsed);
    HasOffset := Parsed.OffsetString <> '';
    OffsetText := Parsed.OffsetString;
    MatchMinutes := True;
    if HasOffset and OffsetHasSubMinutePrecision(OffsetText) then
      MatchMinutes := False;
    Resolved := GetOptionsObject(R, Options);
    Disambiguation := GetTemporalDisambiguationOption(R, Resolved);
    OffsetOption := GetTemporalOffsetOption(R, Resolved, ooReject);
    GetTemporalOverflowOption(R, Resolved);
    Date := MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day);
    HasTime := Parsed.HasTime;
    DateTime := MakeDateTime(Date, Parsed.Time);
  end;
  if HasUTCDesignator then
    Behaviour := obExact
  else if not HasOffset then
    Behaviour := obWall
  else
    Behaviour := obOption;
  OffsetNanoseconds := 0;
  if Behaviour = obOption then
    OffsetNanoseconds := ParseDateTimeUTCOffset(OffsetText);
  Result.EpochNanoseconds := InterpretISODateTimeOffset(Date, HasTime, DateTime.Time, Behaviour, OffsetNanoseconds,
    Result.TimeZone, Disambiguation, OffsetOption, MatchMinutes);
end;

function DurationFromParse(const Parsed: TParsedDuration): TDurationFields;
begin
  Result.Years := Parsed.Years;
  Result.Months := Parsed.Months;
  Result.Weeks := Parsed.Weeks;
  Result.Days := Parsed.Days;
  Result.Hours := Parsed.Hours;
  Result.Minutes := Parsed.Minutes;
  Result.Seconds := Parsed.Seconds;
  Result.Milliseconds := Parsed.Milliseconds;
  Result.Microseconds := Parsed.Microseconds;
  Result.Nanoseconds := Parsed.Nanoseconds;
  { Negative zero to positive zero. }
  Result.Years := Result.Years + 0;
  Result.Months := Result.Months + 0;
  Result.Weeks := Result.Weeks + 0;
  Result.Days := Result.Days + 0;
  Result.Hours := Result.Hours + 0;
  Result.Minutes := Result.Minutes + 0;
  Result.Seconds := Result.Seconds + 0;
  Result.Milliseconds := Result.Milliseconds + 0;
  Result.Microseconds := Result.Microseconds + 0;
  Result.Nanoseconds := Result.Nanoseconds + 0;
end;

function ToTemporalPartialDurationRecord(R: TJsRealm; Value: TJsValue; out Present: Integer): TDurationFields;
const
  { Alphabetical order of the property reads. }
  Names: array[0..9] of string = ('days', 'hours', 'microseconds', 'milliseconds', 'minutes', 'months',
    'nanoseconds', 'seconds', 'weeks', 'years');
var
  Index: Integer;
  Field: TJsValue;
  Number: Double;
  Target: TJsObject;
begin
  if not JsIsObject(Value) then
    ThrowTypeError('A duration-like object is required');
  Target := JsAsObject(Value);
  Result := ZeroDurationFields;
  Present := 0;
  for Index := 0 to 9 do
  begin
    Field := GetField(R, Target, Names[Index]);
    if Field = JsUndefined then
      Continue;
    Number := ToIntegerIfIntegral(R, Field, Names[Index]);
    Present := Present or (1 shl Index);
    case Index of
      0: Result.Days := Number;
      1: Result.Hours := Number;
      2: Result.Microseconds := Number;
      3: Result.Milliseconds := Number;
      4: Result.Minutes := Number;
      5: Result.Months := Number;
      6: Result.Nanoseconds := Number;
      7: Result.Seconds := Number;
      8: Result.Weeks := Number;
      9: Result.Years := Number;
    end;
  end;
  if Present = 0 then
    ThrowTypeError('The object has none of the duration properties');
end;

function ToTemporalDuration(R: TJsRealm; Value: TJsValue): TDurationFields;
var
  Present: Integer;
begin
  if IsDuration(Value) then
    Exit(TTemporalDuration(JsAsObject(Value)).Fields);
  if not JsIsObject(Value) then
  begin
    Result := DurationFromParse(ParseTemporalDurationString(RequireText(R, Value, 'A duration')));
    RejectDuration(Result);
    Exit;
  end;
  Result := ToTemporalPartialDurationRecord(R, Value, Present);
  RejectDuration(Result);
end;

function GetTemporalRelativeToOption(R: TJsRealm; Options: TJsObject): TRelativeTo;
var
  Value: TJsValue;
  Target: TJsObject;
  Behaviour: TOffsetBehaviour;
  MatchMinutes, HasTime, HasTimeZone: Boolean;
  Fields: TCalendarFields;
  DateTime: TIsoDateTime;
  Date: TIsoDate;
  Calendar, OffsetText: string;
  TimeZone: TTimeZone;
  Parsed: TParsedDateTime;
  OffsetNanoseconds: Int64;
begin
  Result.Kind := rtNone;
  if Options = nil then
    Exit;
  Value := GetField(R, Options, 'relativeTo');
  if Value = JsUndefined then
    Exit;
  Behaviour := obOption;
  MatchMinutes := False;
  HasTime := True;
  HasTimeZone := False;
  OffsetText := '';
  if JsIsObject(Value) then
  begin
    Target := JsAsObject(Value);
    if Target is TTemporalZonedDateTime then
    begin
      Result.Kind := rtZoned;
      Result.Zoned.EpochNanoseconds := TTemporalZonedDateTime(Target).EpochNanoseconds;
      Result.Zoned.TimeZone := TTemporalZonedDateTime(Target).TimeZone;
      Result.Zoned.Calendar := TTemporalZonedDateTime(Target).Calendar;
      Exit;
    end;
    if Target is TTemporalPlainDate then
    begin
      Result.Kind := rtPlain;
      Result.Plain.Date := TTemporalPlainDate(Target).Date;
      Result.Plain.Calendar := TTemporalPlainDate(Target).Calendar;
      Exit;
    end;
    if Target is TTemporalPlainDateTime then
    begin
      Result.Kind := rtPlain;
      Result.Plain.Date := TTemporalPlainDateTime(Target).DateTime.Date;
      Result.Plain.Calendar := TTemporalPlainDateTime(Target).Calendar;
      Exit;
    end;
    Calendar := GetTemporalCalendarIdentifierWithISODefault(R, Target);
    Fields := PrepareCalendarFields(R, Calendar, Target, cnDate, ncTimeWithTimeZoneAndOffset, rfNone);
    DateTime := InterpretTemporalDateTimeFields(Calendar, Fields, ofConstrain);
    Date := DateTime.Date;
    HasTimeZone := ckTimeZone in Fields.Present;
    TimeZone := Fields.TimeZone;
    if ckOffset in Fields.Present then
      OffsetText := Fields.Offset
    else
      Behaviour := obWall;
  end
  else
  begin
    Parsed := ParseISODateTime(RequireText(R, Value, 'relativeTo'), [pgZonedDateTime, pgDateTime]);
    if Parsed.TimeZoneAnnotation <> '' then
    begin
      TimeZone := TimeZoneFromString(Parsed.TimeZoneAnnotation);
      HasTimeZone := True;
      if Parsed.Z then
        Behaviour := obExact
      else if Parsed.OffsetString = '' then
        Behaviour := obWall;
      MatchMinutes := True;
      if (Parsed.OffsetString <> '') and OffsetHasSubMinutePrecision(Parsed.OffsetString) then
        MatchMinutes := False;
    end
    else if Parsed.Z then
      ThrowRangeError('A relativeTo string with Z needs a time zone annotation');
    OffsetText := Parsed.OffsetString;
    Calendar := CalendarOfParse(Parsed);
    Date := MakeIsoDate(Parsed.Year, Parsed.Month, Parsed.Day);
    HasTime := Parsed.HasTime;
    DateTime := MakeDateTime(Date, Parsed.Time);
  end;
  if not HasTimeZone then
  begin
    CheckISODateLimits(Date);
    Result.Kind := rtPlain;
    Result.Plain.Date := Date;
    Result.Plain.Calendar := Calendar;
    Exit;
  end;
  OffsetNanoseconds := 0;
  if Behaviour = obOption then
    OffsetNanoseconds := ParseDateTimeUTCOffset(OffsetText);
  Result.Kind := rtZoned;
  Result.Zoned.EpochNanoseconds := InterpretISODateTimeOffset(Date, HasTime, DateTime.Time, Behaviour,
    OffsetNanoseconds, TimeZone, dbCompatible, ooReject, MatchMinutes);
  Result.Zoned.TimeZone := TimeZone;
  Result.Zoned.Calendar := Calendar;
  CheckEpochNanoseconds(Result.Zoned.EpochNanoseconds);
end;

function RejectTemporalLikeObject(R: TJsRealm; Value: TJsValue): TJsObject;
begin
  if not JsIsObject(Value) then
    ThrowTypeError('with() needs an object');
  if HasCalendarOrTimeZoneSlot(Value) or IsPlainTime(Value) then
    ThrowTypeError('with() does not take a Temporal object; use the withX() methods');
  Result := JsAsObject(Value);
  if GetField(R, Result, 'calendar') <> JsUndefined then
    ThrowTypeError('with() does not support a calendar property; use withCalendar()');
  if GetField(R, Result, 'timeZone') <> JsUndefined then
    ThrowTypeError('with() does not support a timeZone property; use withTimeZone()');
end;

end.
