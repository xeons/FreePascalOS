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
  Temporal.ZonedDateTime: an exact time with the time zone and calendar
  that give it a wall-clock date and time.
}
unit Js.Builtins.Temporal.ZonedDateTime;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalZonedDateTime(R: TJsRealm; Temporal: TJsObject);

implementation

uses
  Js.Values,
  Js.Operations,
  Js.Builtins.BigInt,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Parser,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions,
  Js.Builtins.Temporal.DateProperties,
  Js.Builtins.Temporal.LocaleFormat;

function WallDateTime(const Zoned: TTemporalZonedDateTime): TIsoDateTime;
begin
  Result := GetISODateTimeFor(Zoned.TimeZone, Zoned.EpochNanoseconds);
end;

function ZonedDateTimeConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Big, CalendarValue: TJsValue;
  Epoch: TTemporalInteger;
  Parsed: TParsedTimeZone;
  TimeZone: TTimeZone;
  Calendar: string;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.ZonedDateTime must be called with new');
  Big := ToBigIntValue(R, Arg(Args, ArgCount, 0));
  CheckPending(Big);
  Parsed := ParseTimeZoneIdentifier(RequireText(R, Arg(Args, ArgCount, 1), 'timeZone'));
  TimeZone := TimeZoneFromParsed(Parsed.IsOffset, Parsed.OffsetMinutes, Parsed.Name);
  CalendarValue := Arg(Args, ArgCount, 2);
  if CalendarValue = JsUndefined then
    Calendar := IsoCalendarName
  else
    Calendar := CanonicalizeCalendar(RequireText(R, CalendarValue, 'calendar'));
  if not WideFromBigInt(Big, Epoch) then
    ThrowRangeError('The epoch nanoseconds are outside the range Temporal supports');
  CheckEpochNanoseconds(Epoch);
  Result := CreateZonedDateTime(R, Epoch, TimeZone, Calendar, NewTarget);
end;

function ZonedDateTimeFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Value: TZonedValue;
begin
  Value := ToTemporalZonedDateTime(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  Result := CreateZonedDateTime(R, Value.EpochNanoseconds, Value.TimeZone, Value.Calendar);
end;

function ZonedDateTimeCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TZonedValue;
begin
  One := ToTemporalZonedDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Two := ToTemporalZonedDateTime(R, Arg(Args, ArgCount, 1), JsUndefined);
  Result := JsInteger(WideCompare(One.EpochNanoseconds, Two.EpochNanoseconds));
end;

type
  TZonedProperty = (zpHour, zpMinute, zpSecond, zpMillisecond, zpMicrosecond, zpNanosecond, zpTimeZoneId,
    zpEpochMilliseconds, zpEpochNanoseconds, zpOffset, zpOffsetNanoseconds, zpHoursInDay);

const
  ZonedPropertyNames: array[TZonedProperty] of string = ('hour', 'minute', 'second', 'millisecond', 'microsecond',
    'nanosecond', 'timeZoneId', 'epochMilliseconds', 'epochNanoseconds', 'offset', 'offsetNanoseconds',
    'hoursInDay');

function HoursInDay(const Zoned: TTemporalZonedDateTime): Double;
var
  Today, Tomorrow: TIsoDate;
  TodayStart, TomorrowStart: TTemporalInteger;
begin
  Today := WallDateTime(Zoned).Date;
  Tomorrow := AddDaysToISODate(Today, 1);
  TodayStart := GetStartOfDay(Zoned.TimeZone, Today);
  TomorrowStart := GetStartOfDay(Zoned.TimeZone, Tomorrow);
  Result := TotalTimeDuration(TomorrowStart - TodayStart, tuHour);
end;

function ZonedPropertyGetter(R: TJsRealm; const This: TJsValue; Selector: Integer): TJsValue;
var
  AProperty: TZonedProperty;
  Zoned: TTemporalZonedDateTime;
  Time: TTimeRecord;
begin
  AProperty := TZonedProperty(Selector);
  Zoned := ThisZonedDateTime(This, ZonedPropertyNames[AProperty]);
  if AProperty <= zpNanosecond then
  begin
    Time := WallDateTime(Zoned).Time;
    case AProperty of
      zpHour: Exit(JsInteger(Time.Hour));
      zpMinute: Exit(JsInteger(Time.Minute));
      zpSecond: Exit(JsInteger(Time.Second));
      zpMillisecond: Exit(JsInteger(Time.Millisecond));
      zpMicrosecond: Exit(JsInteger(Time.Microsecond));
    else
      Exit(JsInteger(Time.Nanosecond));
    end;
  end;
  case AProperty of
    zpTimeZoneId: Result := TextValue(R, Zoned.TimeZone.Identifier);
    zpEpochMilliseconds: Result := NumberValue(EpochMillisecondsOf(Zoned.EpochNanoseconds));
    zpEpochNanoseconds: Result := BigIntFromWide(R, Zoned.EpochNanoseconds);
    zpOffset:
      Result := TextValue(R, FormatUTCOffsetNanoseconds(GetOffsetNanosecondsFor(Zoned.TimeZone,
        Zoned.EpochNanoseconds)));
    zpOffsetNanoseconds:
      Result := NumberValue(GetOffsetNanosecondsFor(Zoned.TimeZone, Zoned.EpochNanoseconds));
  else
    Result := NumberValue(HoursInDay(Zoned));
  end;
end;

function ZonedDateTimeWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Bag, Options: TJsObject;
  Fields, Partial: TCalendarFields;
  Calendar: string;
  DateTime: TIsoDateTime;
  Disambiguation: TDisambiguation;
  OffsetOption: TOffsetOption;
  Overflow: TOverflow;
  Epoch: TTemporalInteger;
begin
  Zoned := ThisZonedDateTime(This, 'with');
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Calendar := Zoned.Calendar;
  DateTime := WallDateTime(Zoned);
  Fields := ISODateToFields(Calendar, DateTime.Date, ftDate);
  Fields.Hour := DateTime.Time.Hour;
  Fields.Minute := DateTime.Time.Minute;
  Fields.Second := DateTime.Time.Second;
  Fields.Millisecond := DateTime.Time.Millisecond;
  Fields.Microsecond := DateTime.Time.Microsecond;
  Fields.Nanosecond := DateTime.Time.Nanosecond;
  Fields.Offset := FormatUTCOffsetNanoseconds(GetOffsetNanosecondsFor(Zoned.TimeZone, Zoned.EpochNanoseconds));
  Fields.Present := Fields.Present + [ckHour, ckMinute, ckSecond, ckMillisecond, ckMicrosecond, ckNanosecond,
    ckOffset];
  Partial := PrepareCalendarFields(R, Calendar, Bag, cnDate, ncTimeWithOffset, rfPartial);
  Fields := CalendarMergeFields(Calendar, Fields, Partial);
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 1));
  Disambiguation := GetTemporalDisambiguationOption(R, Options);
  OffsetOption := GetTemporalOffsetOption(R, Options, ooPrefer);
  Overflow := GetTemporalOverflowOption(R, Options);
  DateTime := InterpretTemporalDateTimeFields(Calendar, Fields, Overflow);
  Epoch := InterpretISODateTimeOffset(DateTime.Date, True, DateTime.Time, obOption,
    ParseDateTimeUTCOffset(Fields.Offset), Zoned.TimeZone, Disambiguation, OffsetOption, False);
  Result := CreateZonedDateTime(R, Epoch, Zoned.TimeZone, Calendar);
end;

function ZonedDateTimeWithPlainTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Date: TIsoDate;
  TimeLike: TJsValue;
  Epoch: TTemporalInteger;
  Time: TTimeRecord;
begin
  Zoned := ThisZonedDateTime(This, 'withPlainTime');
  Date := WallDateTime(Zoned).Date;
  TimeLike := Arg(Args, ArgCount, 0);
  if TimeLike = JsUndefined then
    Epoch := GetStartOfDay(Zoned.TimeZone, Date)
  else
  begin
    Time := ToTemporalTime(R, TimeLike, JsUndefined);
    Epoch := GetEpochNanosecondsFor(Zoned.TimeZone, MakeDateTime(Date, Time), dbCompatible);
  end;
  Result := CreateZonedDateTime(R, Epoch, Zoned.TimeZone, Zoned.Calendar);
end;

function ZonedDateTimeWithTimeZone(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  TimeZone: TTimeZone;
begin
  Zoned := ThisZonedDateTime(This, 'withTimeZone');
  TimeZone := ToTemporalTimeZoneIdentifier(R, Arg(Args, ArgCount, 0));
  Result := CreateZonedDateTime(R, Zoned.EpochNanoseconds, TimeZone, Zoned.Calendar);
end;

function ZonedDateTimeWithCalendar(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Calendar: string;
begin
  Zoned := ThisZonedDateTime(This, 'withCalendar');
  Calendar := ToTemporalCalendarIdentifier(R, Arg(Args, ArgCount, 0));
  Result := CreateZonedDateTime(R, Zoned.EpochNanoseconds, Zoned.TimeZone, Calendar);
end;

function AddDurationToZonedDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Duration: TDurationFields;
  Overflow: TOverflow;
  Epoch: TTemporalInteger;
begin
  Zoned := ThisZonedDateTime(This, Method);
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Epoch := AddZonedDateTime(Zoned.EpochNanoseconds, Zoned.TimeZone, Zoned.Calendar,
    ToInternalDurationRecord(Duration), Overflow);
  Result := CreateZonedDateTime(R, Epoch, Zoned.TimeZone, Zoned.Calendar);
end;

function ZonedDateTimeAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToZonedDateTime(R, This, Args, ArgCount, False, 'add');
end;

function ZonedDateTimeSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToZonedDateTime(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalZonedDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Other: TZonedValue;
  Settings: TDifferenceSettings;
  Duration: TInternalDuration;
  Fields: TDurationFields;
begin
  Zoned := ThisZonedDateTime(This, Method);
  Other := ToTemporalZonedDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  if not CalendarEquals(Zoned.Calendar, Other.Calendar) then
    ThrowRangeError('Cannot compute the difference of dates in the calendars ' + Zoned.Calendar + ' and ' +
      Other.Calendar);
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugDateTime, [],
    tuNanosecond, tuHour);
  if not IsDateUnit(Settings.LargestUnit) then
  begin
    Duration := DifferenceEpochNanoseconds(Zoned.EpochNanoseconds, Other.EpochNanoseconds,
      Settings.RoundingIncrement, Settings.SmallestUnit, Settings.RoundingMode);
    Fields := TemporalDurationFromInternal(Duration, Settings.LargestUnit);
  end
  else
  begin
    if not TimeZoneEquals(Zoned.TimeZone, Other.TimeZone) then
      ThrowRangeError('Differences in days or larger units need both times in the same time zone');
    if Zoned.EpochNanoseconds = Other.EpochNanoseconds then
      Exit(CreateDuration(R, ZeroDurationFields));
    Duration := DifferenceZonedDateTimeWithRounding(Zoned.EpochNanoseconds, Other.EpochNanoseconds, Zoned.TimeZone,
      Zoned.Calendar, Settings.LargestUnit, Settings.RoundingIncrement, Settings.SmallestUnit,
      Settings.RoundingMode);
    Fields := TemporalDurationFromInternal(Duration, tuHour);
  end;
  if Operation = doSince then
    Fields := NegateDurationFields(Fields);
  Result := CreateDuration(R, Fields);
end;

function ZonedDateTimeUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalZonedDateTime(R, This, Args, ArgCount, doUntil, 'until');
end;

function ZonedDateTimeSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalZonedDateTime(R, This, Args, ArgCount, doSince, 'since');
end;

function ZonedDateTimeRound(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  RoundTo: TRoundTo;
  Increment, Maximum: Int64;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  Epoch, StartOfDay, EndOfDay: TTemporalInteger;
  DateTime, Rounded: TIsoDateTime;
begin
  Zoned := ThisZonedDateTime(This, 'round');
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
  if (Smallest.Value = tuNanosecond) and (Increment = 1) then
    Exit(CreateZonedDateTime(R, Zoned.EpochNanoseconds, Zoned.TimeZone, Zoned.Calendar));
  Epoch := Zoned.EpochNanoseconds;
  DateTime := WallDateTime(Zoned);
  if Smallest.Value = tuDay then
  begin
    StartOfDay := GetStartOfDay(Zoned.TimeZone, DateTime.Date);
    EndOfDay := GetStartOfDay(Zoned.TimeZone, AddDaysToISODate(DateTime.Date, 1));
    if Epoch >= EndOfDay then
      Epoch := EndOfDay - WideInteger(1);
    Epoch := StartOfDay + RoundWideToIncrement(Epoch - StartOfDay, EndOfDay - StartOfDay, Mode);
  end
  else
  begin
    Rounded := RoundISODateTime(DateTime, Increment, Smallest.Value, Mode);
    Epoch := InterpretISODateTimeOffset(Rounded.Date, True, Rounded.Time, obOption,
      GetOffsetNanosecondsFor(Zoned.TimeZone, Zoned.EpochNanoseconds), Zoned.TimeZone, dbCompatible, ooPrefer,
      False);
  end;
  Result := CreateZonedDateTime(R, Epoch, Zoned.TimeZone, Zoned.Calendar);
end;

function ZonedDateTimeEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Other: TZonedValue;
begin
  Zoned := ThisZonedDateTime(This, 'equals');
  Other := ToTemporalZonedDateTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean((Zoned.EpochNanoseconds = Other.EpochNanoseconds) and
    TimeZoneEquals(Zoned.TimeZone, Other.TimeZone) and CalendarEquals(Zoned.Calendar, Other.Calendar));
end;

function TemporalZonedDateTimeToString(const Zoned: TTemporalZonedDateTime; Precision: Integer;
  ShowCalendar: TShowCalendar; ShowTimeZone: TShowTimeZone; ShowOffset: TShowOffset; Increment: Int64;
  AUnit: TTemporalUnit; Mode: TRoundingMode): string;
var
  Epoch: TTemporalInteger;
begin
  Epoch := Zoned.EpochNanoseconds;
  if (AUnit <> tuNanosecond) or (Increment <> 1) then
    Epoch := RoundTemporalInstant(Epoch, Increment, AUnit, Mode);
  Result := ISODateTimeToString(GetISODateTimeFor(Zoned.TimeZone, Epoch), IsoCalendarName, Precision, scNever);
  if ShowOffset <> soNever then
    Result := Result + FormatDateTimeUTCOffsetRounded(GetOffsetNanosecondsFor(Zoned.TimeZone, Epoch));
  if ShowTimeZone <> stNever then
  begin
    if ShowTimeZone = stCritical then
      Result := Result + '[!' + Zoned.TimeZone.Identifier + ']'
    else
      Result := Result + '[' + Zoned.TimeZone.Identifier + ']';
  end;
  Result := Result + FormatCalendarAnnotation(Zoned.Calendar, ShowCalendar);
end;

function ZonedDateTimeToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Options: TJsObject;
  ShowCalendar: TShowCalendar;
  Digits: Integer;
  ShowOffset: TShowOffset;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  ShowTimeZone: TShowTimeZone;
  Precision: TSecondsPrecision;
begin
  Zoned := ThisZonedDateTime(This, 'toString');
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 0));
  ShowCalendar := GetTemporalShowCalendarNameOption(R, Options);
  Digits := GetTemporalFractionalSecondDigitsOption(R, Options);
  ShowOffset := GetTemporalShowOffsetOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ShowTimeZone := GetTemporalShowTimeZoneNameOption(R, Options);
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  if (Smallest.Kind = ukUnit) and (Smallest.Value = tuHour) then
    ThrowRangeError('smallestUnit must be a unit smaller than hour');
  Precision := ToSecondsStringPrecisionRecord(Smallest, Digits);
  Result := TextValue(R, TemporalZonedDateTimeToString(Zoned, Precision.Precision, ShowCalendar, ShowTimeZone,
    ShowOffset, Precision.Increment, Precision.AUnit, Mode));
end;

function ZonedDateTimeToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TemporalZonedDateTimeToString(ThisZonedDateTime(This, 'toJSON'), PrecisionAuto, scAuto,
    stAuto, soAuto, 1, tuNanosecond, rmTrunc));
end;

function ZonedDateTimeToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisZonedDateTime(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

function ZonedDateTimeStartOfDay(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
begin
  Zoned := ThisZonedDateTime(This, 'startOfDay');
  Result := CreateZonedDateTime(R, GetStartOfDay(Zoned.TimeZone, WallDateTime(Zoned).Date), Zoned.TimeZone,
    Zoned.Calendar);
end;

function ZonedDateTimeGetTimeZoneTransition(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
  Parameter: TJsValue;
  Options: TJsObject;
  Next, Found: Boolean;
  Transition: TTemporalInteger;
begin
  Zoned := ThisZonedDateTime(This, 'getTimeZoneTransition');
  Parameter := Arg(Args, ArgCount, 0);
  if Parameter = JsUndefined then
    ThrowTypeError('getTimeZoneTransition() needs a direction');
  if JsIsString(Parameter) then
  begin
    case JsText(R, Parameter) of
      'next': Next := True;
      'previous': Next := False;
    else
      ThrowRangeError('The direction must be "next" or "previous"');
    end;
  end
  else
  begin
    Options := GetOptionsObject(R, Parameter);
    Next := GetDirectionOption(R, Options);
  end;
  if Next then
    Found := GetNextTransition(Zoned.TimeZone, Zoned.EpochNanoseconds, Transition)
  else
    Found := GetPreviousTransition(Zoned.TimeZone, Zoned.EpochNanoseconds, Transition);
  if not Found then
    Exit(JsNull);
  Result := CreateZonedDateTime(R, Transition, Zoned.TimeZone, Zoned.Calendar);
end;

function ZonedDateTimeToInstant(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateInstant(R, ThisZonedDateTime(This, 'toInstant').EpochNanoseconds);
end;

function ZonedDateTimeToPlainDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
begin
  Zoned := ThisZonedDateTime(This, 'toPlainDate');
  Result := CreatePlainDate(R, WallDateTime(Zoned).Date, Zoned.Calendar);
end;

function ZonedDateTimeToPlainTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreatePlainTime(R, WallDateTime(ThisZonedDateTime(This, 'toPlainTime')).Time);
end;

function ZonedDateTimeToPlainDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Zoned: TTemporalZonedDateTime;
begin
  Zoned := ThisZonedDateTime(This, 'toPlainDateTime');
  Result := CreatePlainDateTime(R, WallDateTime(Zoned), Zoned.Calendar);
end;

procedure InstallTemporalZonedDateTime(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
  AProperty: TZonedProperty;
begin
  Prototype := R.Intrinsics[inTemporalZonedDateTimePrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'ZonedDateTime', @ZonedDateTimeConstructor, 2, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @ZonedDateTimeFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @ZonedDateTimeCompare, 2);
  DefineCalendarProperties(R, Prototype, dcZonedDateTime, AllCalendarProperties);
  for AProperty := Low(TZonedProperty) to High(TZonedProperty) do
    DefineTemporalPropertyGetter(R, Prototype, ZonedPropertyNames[AProperty], @ZonedPropertyGetter, Ord(AProperty));
  DefineTemporalMethod(R, Prototype, 'with', @ZonedDateTimeWith, 1);
  DefineTemporalMethod(R, Prototype, 'withPlainTime', @ZonedDateTimeWithPlainTime, 0);
  DefineTemporalMethod(R, Prototype, 'withTimeZone', @ZonedDateTimeWithTimeZone, 1);
  DefineTemporalMethod(R, Prototype, 'withCalendar', @ZonedDateTimeWithCalendar, 1);
  DefineTemporalMethod(R, Prototype, 'add', @ZonedDateTimeAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @ZonedDateTimeSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @ZonedDateTimeUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @ZonedDateTimeSince, 1);
  DefineTemporalMethod(R, Prototype, 'round', @ZonedDateTimeRound, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @ZonedDateTimeEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @ZonedDateTimeToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @ZonedDateTimeToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @ZonedDateTimeToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'startOfDay', @ZonedDateTimeStartOfDay, 0);
  DefineTemporalMethod(R, Prototype, 'getTimeZoneTransition', @ZonedDateTimeGetTimeZoneTransition, 1);
  DefineTemporalMethod(R, Prototype, 'toInstant', @ZonedDateTimeToInstant, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainDate', @ZonedDateTimeToPlainDate, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainTime', @ZonedDateTimeToPlainTime, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainDateTime', @ZonedDateTimeToPlainDateTime, 0);
  DefineToStringTag(R, Prototype, 'Temporal.ZonedDateTime');
end;

end.
