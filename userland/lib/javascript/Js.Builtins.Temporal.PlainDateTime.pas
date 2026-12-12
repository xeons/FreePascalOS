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
  Temporal.PlainDateTime: a calendar date and wall-clock time without
  a time zone.
}
unit Js.Builtins.Temporal.PlainDateTime;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalPlainDateTime(R: TJsRealm; Temporal: TJsObject);

implementation

uses
  Js.Values,
  Js.Operations,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions,
  Js.Builtins.Temporal.DateProperties;

function IntegerArgument(R: TJsRealm; Args: PJsValueArray; ArgCount, Index: Integer; const Name: string;
  Optional: Boolean): Int64;
var
  Value: TJsValue;
begin
  Value := Arg(Args, ArgCount, Index);
  if Optional and (Value = JsUndefined) then
    Exit(0);
  Result := ClampToInt64(ToIntegerWithTruncation(R, Value, Name));
end;

function PlainDateTimeConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Values: array[0..8] of Int64;
  Index: Integer;
  CalendarValue: TJsValue;
  Calendar: string;
const
  Names: array[0..8] of string = ('year', 'month', 'day', 'hour', 'minute', 'second', 'millisecond', 'microsecond',
    'nanosecond');
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.PlainDateTime must be called with new');
  for Index := 0 to 8 do
    Values[Index] := IntegerArgument(R, Args, ArgCount, Index, Names[Index], Index >= 3);
  CalendarValue := Arg(Args, ArgCount, 9);
  if CalendarValue = JsUndefined then
    Calendar := IsoCalendarName
  else
    Calendar := CanonicalizeCalendar(RequireText(R, CalendarValue, 'calendar'));
  if not IsValidISODate(Values[0], Values[1], Values[2]) then
    ThrowRangeError('The date is not valid');
  Result := CreatePlainDateTime(R, MakeDateTime(MakeIsoDate(Values[0], Values[1], Values[2]),
    CreateTime(Values[3], Values[4], Values[5], Values[6], Values[7], Values[8])), Calendar, NewTarget);
end;

function PlainDateTimeFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Value: TDateTimeValue;
begin
  Value := ToTemporalDateTime(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  Result := CreatePlainDateTime(R, Value.DateTime, Value.Calendar);
end;

function PlainDateTimeCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TDateTimeValue;
begin
  One := ToTemporalDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Two := ToTemporalDateTime(R, Arg(Args, ArgCount, 1), JsUndefined);
  Result := JsInteger(CompareISODateTime(One.DateTime, Two.DateTime));
end;

function PlainDateTimeTimeField(R: TJsRealm; const This: TJsValue; Selector: Integer): TJsValue;
const
  Names: array[0..5] of string = ('hour', 'minute', 'second', 'millisecond', 'microsecond', 'nanosecond');
var
  Time: TTimeRecord;
begin
  Time := ThisPlainDateTime(This, Names[Selector]).DateTime.Time;
  case Selector of
    0: Result := JsInteger(Time.Hour);
    1: Result := JsInteger(Time.Minute);
    2: Result := JsInteger(Time.Second);
    3: Result := JsInteger(Time.Millisecond);
    4: Result := JsInteger(Time.Microsecond);
  else
    Result := JsInteger(Time.Nanosecond);
  end;
end;

function PlainDateTimeWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Bag: TJsObject;
  Fields, Partial: TCalendarFields;
  Overflow: TOverflow;
  Calendar: string;
  Time: TTimeRecord;
begin
  PlainDateTime := ThisPlainDateTime(This, 'with');
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Calendar := PlainDateTime.Calendar;
  Fields := ISODateToFields(Calendar, PlainDateTime.DateTime.Date, ftDate);
  Time := PlainDateTime.DateTime.Time;
  Fields.Hour := Time.Hour;
  Fields.Minute := Time.Minute;
  Fields.Second := Time.Second;
  Fields.Millisecond := Time.Millisecond;
  Fields.Microsecond := Time.Microsecond;
  Fields.Nanosecond := Time.Nanosecond;
  Fields.Present := Fields.Present + [ckHour, ckMinute, ckSecond, ckMillisecond, ckMicrosecond, ckNanosecond];
  Partial := PrepareCalendarFields(R, Calendar, Bag, cnDate, ncTime, rfPartial);
  Fields := CalendarMergeFields(Calendar, Fields, Partial);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainDateTime(R, InterpretTemporalDateTimeFields(Calendar, Fields, Overflow), Calendar);
end;

function PlainDateTimeWithPlainTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Time: TTimeRecord;
begin
  PlainDateTime := ThisPlainDateTime(This, 'withPlainTime');
  Time := ToTimeRecordOrMidnight(R, Arg(Args, ArgCount, 0));
  Result := CreatePlainDateTime(R, MakeDateTime(PlainDateTime.DateTime.Date, Time), PlainDateTime.Calendar);
end;

function PlainDateTimeWithCalendar(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Calendar: string;
begin
  PlainDateTime := ThisPlainDateTime(This, 'withCalendar');
  Calendar := ToTemporalCalendarIdentifier(R, Arg(Args, ArgCount, 0));
  Result := CreatePlainDateTime(R, PlainDateTime.DateTime, Calendar);
end;

function AddDurationToDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Duration: TDurationFields;
  Overflow: TOverflow;
  Internal: TInternalDuration;
  Time: TTimeRecord;
  DateDuration_: TDateDuration;
  Date: TIsoDate;
begin
  PlainDateTime := ThisPlainDateTime(This, Method);
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Internal := ToInternalDurationRecordWith24HourDays(Duration);
  Time := AddTime(PlainDateTime.DateTime.Time, Internal.Time);
  DateDuration_ := AdjustDateDurationRecord(Internal.Date, Time.Days);
  Time.Days := 0;
  Duration := ZeroDurationFields;
  Duration.Years := DateDuration_.Years;
  Duration.Months := DateDuration_.Months;
  Duration.Weeks := DateDuration_.Weeks;
  Duration.Days := DateDuration_.Days;
  RejectDuration(Duration);
  Date := CalendarDateAdd(PlainDateTime.Calendar, PlainDateTime.DateTime.Date, DateDuration_, Overflow);
  Result := CreatePlainDateTime(R, MakeDateTime(Date, Time), PlainDateTime.Calendar);
end;

function PlainDateTimeAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToDateTime(R, This, Args, ArgCount, False, 'add');
end;

function PlainDateTimeSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToDateTime(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalPlainDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Other: TDateTimeValue;
  Settings: TDifferenceSettings;
  Duration: TInternalDuration;
  Fields: TDurationFields;
begin
  PlainDateTime := ThisPlainDateTime(This, Method);
  Other := ToTemporalDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  if not CalendarEquals(PlainDateTime.Calendar, Other.Calendar) then
    ThrowRangeError('Cannot compute the difference of dates in the calendars ' + PlainDateTime.Calendar +
      ' and ' + Other.Calendar);
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugDateTime, [],
    tuNanosecond, tuDay);
  if CompareISODateTime(PlainDateTime.DateTime, Other.DateTime) = 0 then
    Exit(CreateDuration(R, ZeroDurationFields));
  Duration := DifferencePlainDateTimeWithRounding(PlainDateTime.DateTime, Other.DateTime, PlainDateTime.Calendar,
    Settings.LargestUnit, Settings.RoundingIncrement, Settings.SmallestUnit, Settings.RoundingMode);
  Fields := TemporalDurationFromInternal(Duration, Settings.LargestUnit);
  if Operation = doSince then
    Fields := NegateDurationFields(Fields);
  Result := CreateDuration(R, Fields);
end;

function PlainDateTimeUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainDateTime(R, This, Args, ArgCount, doUntil, 'until');
end;

function PlainDateTimeSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainDateTime(R, This, Args, ArgCount, doSince, 'since');
end;

function PlainDateTimeRound(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  RoundTo: TRoundTo;
  Increment, Maximum: Int64;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
begin
  PlainDateTime := ThisPlainDateTime(This, 'round');
  RoundTo := GetRoundToOptions(R, Arg(Args, ArgCount, 0));
  Increment := GetRoundingIncrementOption(R, RoundTo.Options);
  Mode := GetRoundingModeOption(R, RoundTo.Options, rmHalfExpand);
  Smallest := GetRoundToUnit(R, RoundTo, 'smallestUnit', True);
  ValidateTemporalUnitValue(Smallest, ugTime, False, [tuDay]);
  if Smallest.Value = tuDay then
    ValidateTemporalRoundingIncrement(Increment, 1, True)
  else
  begin
    MaximumIncrementOf(Smallest.Value, Maximum);
    ValidateTemporalRoundingIncrement(Increment, Maximum, False);
  end;
  if (Increment = 1) and (Smallest.Value = tuNanosecond) then
    Exit(CreatePlainDateTime(R, PlainDateTime.DateTime, PlainDateTime.Calendar));
  Result := CreatePlainDateTime(R, RoundISODateTime(PlainDateTime.DateTime, Increment, Smallest.Value, Mode),
    PlainDateTime.Calendar);
end;

function PlainDateTimeEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Other: TDateTimeValue;
begin
  PlainDateTime := ThisPlainDateTime(This, 'equals');
  Other := ToTemporalDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean((CompareISODateTime(PlainDateTime.DateTime, Other.DateTime) = 0) and
    CalendarEquals(PlainDateTime.Calendar, Other.Calendar));
end;

function PlainDateTimeToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  Options: TJsObject;
  ShowCalendar: TShowCalendar;
  Digits: Integer;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  Precision: TSecondsPrecision;
  Rounded: TIsoDateTime;
begin
  PlainDateTime := ThisPlainDateTime(This, 'toString');
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 0));
  ShowCalendar := GetTemporalShowCalendarNameOption(R, Options);
  Digits := GetTemporalFractionalSecondDigitsOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  if (Smallest.Kind = ukUnit) and (Smallest.Value = tuHour) then
    ThrowRangeError('smallestUnit must be a unit smaller than hour');
  Precision := ToSecondsStringPrecisionRecord(Smallest, Digits);
  Rounded := RoundISODateTime(PlainDateTime.DateTime, Precision.Increment, Precision.AUnit, Mode);
  CheckISODateTimeLimits(Rounded);
  Result := TextValue(R, ISODateTimeToString(Rounded, PlainDateTime.Calendar, Precision.Precision, ShowCalendar));
end;

function PlainDateTimeToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
begin
  PlainDateTime := ThisPlainDateTime(This, 'toJSON');
  Result := TextValue(R, ISODateTimeToString(PlainDateTime.DateTime, PlainDateTime.Calendar, PrecisionAuto,
    scAuto));
end;

function PlainDateTimeToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
begin
  PlainDateTime := ThisPlainDateTime(This, 'toLocaleString');
  Result := TextValue(R, ISODateTimeToString(PlainDateTime.DateTime, PlainDateTime.Calendar, PrecisionAuto,
    scAuto));
end;

function PlainDateTimeToZonedDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
  TimeZone: TTimeZone;
  Disambiguation: TDisambiguation;
  Epoch: TTemporalInteger;
begin
  PlainDateTime := ThisPlainDateTime(This, 'toZonedDateTime');
  TimeZone := ToTemporalTimeZoneIdentifier(R, Arg(Args, ArgCount, 0));
  Disambiguation := GetTemporalDisambiguationOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Epoch := GetEpochNanosecondsFor(TimeZone, PlainDateTime.DateTime, Disambiguation);
  Result := CreateZonedDateTime(R, Epoch, TimeZone, PlainDateTime.Calendar);
end;

function PlainDateTimeToPlainDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDateTime: TTemporalPlainDateTime;
begin
  PlainDateTime := ThisPlainDateTime(This, 'toPlainDate');
  Result := CreatePlainDate(R, PlainDateTime.DateTime.Date, PlainDateTime.Calendar);
end;

function PlainDateTimeToPlainTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreatePlainTime(R, ThisPlainDateTime(This, 'toPlainTime').DateTime.Time);
end;

procedure InstallTemporalPlainDateTime(R: TJsRealm; Temporal: TJsObject);
const
  TimeNames: array[0..5] of string = ('hour', 'minute', 'second', 'millisecond', 'microsecond', 'nanosecond');
var
  Prototype, Constructor_: TJsObject;
  Index: Integer;
begin
  Prototype := R.Intrinsics[inTemporalPlainDateTimePrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'PlainDateTime', @PlainDateTimeConstructor, 3, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @PlainDateTimeFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @PlainDateTimeCompare, 2);
  DefineCalendarProperties(R, Prototype, dcPlainDateTime, AllCalendarProperties);
  for Index := 0 to 5 do
    DefineTemporalPropertyGetter(R, Prototype, TimeNames[Index], @PlainDateTimeTimeField, Index);
  DefineTemporalMethod(R, Prototype, 'with', @PlainDateTimeWith, 1);
  DefineTemporalMethod(R, Prototype, 'withPlainTime', @PlainDateTimeWithPlainTime, 0);
  DefineTemporalMethod(R, Prototype, 'withCalendar', @PlainDateTimeWithCalendar, 1);
  DefineTemporalMethod(R, Prototype, 'add', @PlainDateTimeAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @PlainDateTimeSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @PlainDateTimeUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @PlainDateTimeSince, 1);
  DefineTemporalMethod(R, Prototype, 'round', @PlainDateTimeRound, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @PlainDateTimeEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @PlainDateTimeToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @PlainDateTimeToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @PlainDateTimeToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'toZonedDateTime', @PlainDateTimeToZonedDateTime, 1);
  DefineTemporalMethod(R, Prototype, 'toPlainDate', @PlainDateTimeToPlainDate, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainTime', @PlainDateTimeToPlainTime, 0);
  DefineToStringTag(R, Prototype, 'Temporal.PlainDateTime');
end;

end.
