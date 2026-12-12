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
  Durations: the fields of a Temporal.Duration, the internal duration
  record (a date duration and a time duration in nanoseconds), and the
  arithmetic on them - adding to times and instants, differences of
  date-times and zoned date-times, rounding and totals relative to a
  starting point (the specification's NudgeToCalendarUnit,
  NudgeToZonedTime, NudgeToDayOrTime, BubbleRelativeDuration,
  RoundRelativeDuration and TotalRelativeDuration).

  Time durations are exact 128-bit nanosecond counts, at most
  9007199254740991.999999999 seconds either way.
}
unit Js.Builtins.Temporal.Durations;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars;

type
  { The slots of a Temporal.Duration (integral Numbers). }
  TDurationFields = record
    Years, Months, Weeks, Days, Hours, Minutes, Seconds, Milliseconds, Microseconds, Nanoseconds: Double;
  end;

  TInternalDuration = record
    Date: TDateDuration;
    Time: TTemporalInteger;
  end;

  { Where a relative rounding starts: the date-time, and the time zone
    when it is zoned. }
  TRelativeOrigin = record
    DateTime: TIsoDateTime;
    Zoned: Boolean;
    TimeZone: TTimeZone;
    Calendar: string;
  end;

function MaximumTimeDuration: TTemporalInteger;
procedure CheckTimeDuration(const Value: TTemporalInteger);

function ZeroDurationFields: TDurationFields;
function DurationFieldsSign(const Fields: TDurationFields): Integer;
{ IsValidDuration; RejectDuration throws a RangeError when it is not. }
function IsValidDuration(const Fields: TDurationFields): Boolean;
procedure RejectDuration(const Fields: TDurationFields);
function NegateDurationFields(const Fields: TDurationFields): TDurationFields;
function DefaultTemporalLargestUnit(const Fields: TDurationFields): TTemporalUnit;

function TimeDurationFromComponents(Hours, Minutes, Seconds, Milliseconds, Microseconds,
  Nanoseconds: Double): TTemporalInteger;
function ToInternalDurationRecord(const Fields: TDurationFields): TInternalDuration;
function ToInternalDurationRecordWith24HourDays(const Fields: TDurationFields): TInternalDuration;
function ToDateDurationRecordWithoutTime(const Fields: TDurationFields): TDateDuration;
function TemporalDurationFromInternal(const Duration: TInternalDuration; LargestUnit: TTemporalUnit): TDurationFields;
function CombineDateAndTimeDuration(const Date: TDateDuration; const Time: TTemporalInteger): TInternalDuration;
function InternalDurationSign(const Duration: TInternalDuration): Integer;
{ AdjustDateDurationRecord: RangeError when the result is not valid. }
function AdjustDateDurationRecord(const Duration: TDateDuration; Days: Int64): TDateDuration; overload;
function AdjustDateDurationRecord(const Duration: TDateDuration; Days, Weeks: Int64): TDateDuration; overload;
function AdjustDateDurationRecord(const Duration: TDateDuration; Days, Weeks, Months: Int64): TDateDuration; overload;
function DateDurationDays(const Duration: TDateDuration; const Calendar: string; const Date: TIsoDate): Int64;

function RoundTimeDuration(const Duration: TTemporalInteger; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TTemporalInteger;
function TotalTimeDuration(const Duration: TTemporalInteger; AUnit: TTemporalUnit): Double;
function AddTime(const Time: TTimeRecord; const Duration: TTemporalInteger): TTimeRecord;
function AddInstant(const EpochNanoseconds, Duration: TTemporalInteger): TTemporalInteger;
function AddZonedDateTime(const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; const Duration: TInternalDuration; Overflow: TOverflow): TTemporalInteger;
function RoundTime(const Time: TTimeRecord; Increment: Int64; AUnit: TTemporalUnit; Mode: TRoundingMode): TTimeRecord;
function RoundISODateTime(const DateTime: TIsoDateTime; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TIsoDateTime;
function RoundTemporalInstant(const EpochNanoseconds: TTemporalInteger; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TTemporalInteger;

function DifferenceTime(const One, Two: TTimeRecord): TTemporalInteger;
function DifferenceEpochNanoseconds(const From, Upto: TTemporalInteger; Increment: Int64;
  SmallestUnit: TTemporalUnit; Mode: TRoundingMode): TInternalDuration;
function DifferenceISODateTime(const One, Two: TIsoDateTime; const Calendar: string;
  LargestUnit: TTemporalUnit): TInternalDuration;
function DifferenceZonedDateTime(const From, Upto: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; LargestUnit: TTemporalUnit): TInternalDuration;
function RoundRelativeDuration(const Duration: TInternalDuration; const OriginEpochNanoseconds,
  DestinationEpochNanoseconds: TTemporalInteger; const Origin: TRelativeOrigin; LargestUnit: TTemporalUnit;
  Increment: Int64; SmallestUnit: TTemporalUnit; Mode: TRoundingMode): TInternalDuration;
function TotalRelativeDuration(const Duration: TInternalDuration; const OriginEpochNanoseconds,
  DestinationEpochNanoseconds: TTemporalInteger; const Origin: TRelativeOrigin; AUnit: TTemporalUnit): Double;
function DifferencePlainDateTimeWithRounding(const One, Two: TIsoDateTime; const Calendar: string;
  LargestUnit: TTemporalUnit; Increment: Int64; SmallestUnit: TTemporalUnit;
  Mode: TRoundingMode): TInternalDuration;
function DifferencePlainDateTimeWithTotal(const One, Two: TIsoDateTime; const Calendar: string;
  AUnit: TTemporalUnit): Double;
function DifferenceZonedDateTimeWithRounding(const One, Two: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; LargestUnit: TTemporalUnit; Increment: Int64; SmallestUnit: TTemporalUnit;
  Mode: TRoundingMode): TInternalDuration;
function DifferenceZonedDateTimeWithTotal(const One, Two: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; AUnit: TTemporalUnit): Double;

function PlainOrigin(const DateTime: TIsoDateTime; const Calendar: string): TRelativeOrigin;
function ZonedOrigin(const DateTime: TIsoDateTime; const TimeZone: TTimeZone; const Calendar: string): TRelativeOrigin;

implementation

uses
  Math;

const
  { Typed: an untyped 2^53 would be a Single, and so would every
    constant expression made from it. }
  TwoTo32: Double = 4294967296.0;
  TwoTo53: Double = 9007199254740992.0;
  { Seconds per unit of the fields from days down. }
  FieldSeconds: array[3..9] of Double = (86400, 3600, 60, 1, 1e-3, 1e-6, 1e-9);

function MaximumTimeDuration: TTemporalInteger;
begin
  { 9007199254740991999999999 }
  Result := WideInteger(9007199254740991) * NanosecondsPerSecond + WideInteger(999999999);
end;

procedure CheckTimeDuration(const Value: TTemporalInteger);
begin
  if WideAbs(Value) > MaximumTimeDuration then
    ThrowRangeError('The time units of the duration exceed 9007199254740991.999999999 seconds');
end;

function ZeroDurationFields: TDurationFields;
begin
  FillChar(Result, SizeOf(Result), 0);
end;

function FieldAt(const Fields: TDurationFields; Index: Integer): Double;
begin
  case Index of
    0: Result := Fields.Years;
    1: Result := Fields.Months;
    2: Result := Fields.Weeks;
    3: Result := Fields.Days;
    4: Result := Fields.Hours;
    5: Result := Fields.Minutes;
    6: Result := Fields.Seconds;
    7: Result := Fields.Milliseconds;
    8: Result := Fields.Microseconds;
  else
    Result := Fields.Nanoseconds;
  end;
end;

function DurationFieldsSign(const Fields: TDurationFields): Integer;
var
  Index: Integer;
  Value: Double;
begin
  for Index := 0 to 9 do
  begin
    Value := FieldAt(Fields, Index);
    if Value < 0 then
      Exit(-1);
    if Value > 0 then
      Exit(1);
  end;
  Result := 0;
end;

function IsValidDuration(const Fields: TDurationFields): Boolean;
var
  Index, Sign: Integer;
  Value: Double;
  Total: TTemporalInteger;
begin
  Sign := 0;
  for Index := 0 to 9 do
  begin
    Value := FieldAt(Fields, Index);
    if (Value <> Value) or (Abs(Value) > MaxDouble) then
      Exit(False);
    if Value <> 0 then
    begin
      if (Sign <> 0) and ((Value < 0) <> (Sign < 0)) then
        Exit(False);
      if Value < 0 then
        Sign := -1
      else
        Sign := 1;
    end;
  end;
  if (Abs(Fields.Years) >= TwoTo32) or (Abs(Fields.Months) >= TwoTo32) or (Abs(Fields.Weeks) >= TwoTo32) then
    Exit(False);
  { Roughly no more of each unit than fits 2^53 seconds, which keeps the
    exact sum below well inside 128 bits; the sum decides the rest. }
  for Index := 3 to 9 do
    if Abs(FieldAt(Fields, Index)) * FieldSeconds[Index] > TwoTo53 * 1.001 then
      Exit(False);
  Total := WideFromDouble(Fields.Days) * NanosecondsPerDay + TimeDurationFromComponents(Fields.Hours,
    Fields.Minutes, Fields.Seconds, Fields.Milliseconds, Fields.Microseconds, Fields.Nanoseconds);
  Result := WideAbs(Total) <= MaximumTimeDuration;
end;

procedure RejectDuration(const Fields: TDurationFields);
begin
  if not IsValidDuration(Fields) then
    ThrowRangeError('Invalid duration: mixed signs, or fields out of range');
end;

function NegateDurationFields(const Fields: TDurationFields): TDurationFields;

  function Negated(Value: Double): Double;
  begin
    if Value = 0 then
      Result := 0
    else
      Result := -Value;
  end;

begin
  Result.Years := Negated(Fields.Years);
  Result.Months := Negated(Fields.Months);
  Result.Weeks := Negated(Fields.Weeks);
  Result.Days := Negated(Fields.Days);
  Result.Hours := Negated(Fields.Hours);
  Result.Minutes := Negated(Fields.Minutes);
  Result.Seconds := Negated(Fields.Seconds);
  Result.Milliseconds := Negated(Fields.Milliseconds);
  Result.Microseconds := Negated(Fields.Microseconds);
  Result.Nanoseconds := Negated(Fields.Nanoseconds);
end;

function DefaultTemporalLargestUnit(const Fields: TDurationFields): TTemporalUnit;
var
  Index: Integer;
begin
  for Index := 0 to 8 do
    if FieldAt(Fields, Index) <> 0 then
      Exit(TTemporalUnit(Index));
  Result := tuNanosecond;
end;

function TimeDurationFromComponents(Hours, Minutes, Seconds, Milliseconds, Microseconds,
  Nanoseconds: Double): TTemporalInteger;
begin
  Result := WideFromDouble(Nanoseconds) + WideFromDouble(Microseconds) * 1000 +
    WideFromDouble(Milliseconds) * 1000000 + WideFromDouble(Seconds) * NanosecondsPerSecond +
    WideFromDouble(Minutes) * NanosecondsPerMinute + WideFromDouble(Hours) * NanosecondsPerHour;
end;

function ToInternalDurationRecord(const Fields: TDurationFields): TInternalDuration;
begin
  Result.Date := DateDuration(Trunc(Fields.Years), Trunc(Fields.Months), Trunc(Fields.Weeks), Trunc(Fields.Days));
  Result.Time := TimeDurationFromComponents(Fields.Hours, Fields.Minutes, Fields.Seconds, Fields.Milliseconds,
    Fields.Microseconds, Fields.Nanoseconds);
end;

function ToInternalDurationRecordWith24HourDays(const Fields: TDurationFields): TInternalDuration;
begin
  Result.Time := TimeDurationFromComponents(Fields.Hours, Fields.Minutes, Fields.Seconds, Fields.Milliseconds,
    Fields.Microseconds, Fields.Nanoseconds) + WideFromDouble(Fields.Days) * NanosecondsPerDay;
  CheckTimeDuration(Result.Time);
  Result.Date := DateDuration(Trunc(Fields.Years), Trunc(Fields.Months), Trunc(Fields.Weeks), 0);
end;

function ToDateDurationRecordWithoutTime(const Fields: TDurationFields): TDateDuration;
var
  Internal: TInternalDuration;
  Days: TTemporalInteger;
  Rest: Int64;
begin
  Internal := ToInternalDurationRecordWith24HourDays(Fields);
  WideDivModInt64(Internal.Time, NanosecondsPerDay, Days, Rest);
  Result := AdjustDateDurationRecord(Internal.Date, WideToInt64(Days));
end;

function TemporalDurationFromInternal(const Duration: TInternalDuration; LargestUnit: TTemporalUnit): TDurationFields;
var
  Sign: Integer;
  Magnitude, Seconds: TTemporalInteger;
  SubSecond: Int64;
  Nanoseconds, Microseconds, Milliseconds, Minutes, Hours, Days: Int64;
  SecondsValue: Int64;
begin
  Sign := WideSign(Duration.Time);
  Magnitude := WideAbs(Duration.Time);
  WideDivModInt64(Magnitude, NanosecondsPerSecond, Seconds, SubSecond);
  Result := ZeroDurationFields;
  Result.Years := Duration.Date.Years;
  Result.Months := Duration.Date.Months;
  Result.Weeks := Duration.Date.Weeks;
  Days := 0;
  Hours := 0;
  Minutes := 0;
  Nanoseconds := SubSecond mod 1000;
  Microseconds := (SubSecond div 1000) mod 1000;
  Milliseconds := SubSecond div 1000000;
  SecondsValue := WideToInt64(Seconds);
  case LargestUnit of
    tuYear, tuMonth, tuWeek, tuDay, tuHour, tuMinute:
      begin
        Minutes := SecondsValue div 60;
        SecondsValue := SecondsValue mod 60;
        if LargestUnit <> tuMinute then
        begin
          Hours := Minutes div 60;
          Minutes := Minutes mod 60;
          if LargestUnit <> tuHour then
          begin
            Days := Hours div 24;
            Hours := Hours mod 24;
          end;
        end;
      end;
    tuSecond:
      ;
    tuMillisecond:
      begin
        Milliseconds := 0;
        SecondsValue := 0;
        Result.Milliseconds := Sign * WideToDouble(Seconds * 1000 + WideInteger(SubSecond div 1000000));
      end;
    tuMicrosecond:
      begin
        Microseconds := 0;
        Milliseconds := 0;
        SecondsValue := 0;
        Result.Microseconds := Sign * WideToDouble(Seconds * 1000000 + WideInteger(SubSecond div 1000));
      end;
    tuNanosecond:
      begin
        Nanoseconds := 0;
        Microseconds := 0;
        Milliseconds := 0;
        SecondsValue := 0;
        Result.Nanoseconds := Sign * WideToDouble(Magnitude);
      end;
  end;
  Result.Days := Duration.Date.Days + Sign * Days;
  Result.Hours := Sign * Hours;
  Result.Minutes := Sign * Minutes;
  Result.Seconds := Sign * SecondsValue;
  Result.Milliseconds := Result.Milliseconds + Sign * Milliseconds;
  Result.Microseconds := Result.Microseconds + Sign * Microseconds;
  Result.Nanoseconds := Result.Nanoseconds + Sign * Nanoseconds;
  { Negative zero to positive zero. }
  Result.Days := Result.Days + 0;
  Result.Hours := Result.Hours + 0;
  Result.Minutes := Result.Minutes + 0;
  Result.Seconds := Result.Seconds + 0;
  Result.Milliseconds := Result.Milliseconds + 0;
  Result.Microseconds := Result.Microseconds + 0;
  Result.Nanoseconds := Result.Nanoseconds + 0;
  RejectDuration(Result);
end;

function CombineDateAndTimeDuration(const Date: TDateDuration; const Time: TTemporalInteger): TInternalDuration;
begin
  Result.Date := Date;
  Result.Time := Time;
end;

function InternalDurationSign(const Duration: TInternalDuration): Integer;
begin
  Result := DateDurationSign(Duration.Date);
  if Result = 0 then
    Result := WideSign(Duration.Time);
end;

procedure RejectDateDuration(const Duration: TDateDuration);
var
  Fields: TDurationFields;
begin
  Fields := ZeroDurationFields;
  Fields.Years := Duration.Years;
  Fields.Months := Duration.Months;
  Fields.Weeks := Duration.Weeks;
  Fields.Days := Duration.Days;
  RejectDuration(Fields);
end;

function AdjustDateDurationRecord(const Duration: TDateDuration; Days: Int64): TDateDuration;
begin
  Result := Duration;
  Result.Days := Days;
  RejectDateDuration(Result);
end;

function AdjustDateDurationRecord(const Duration: TDateDuration; Days, Weeks: Int64): TDateDuration;
begin
  Result := Duration;
  Result.Days := Days;
  Result.Weeks := Weeks;
  RejectDateDuration(Result);
end;

function AdjustDateDurationRecord(const Duration: TDateDuration; Days, Weeks, Months: Int64): TDateDuration;
begin
  Result := Duration;
  Result.Days := Days;
  Result.Weeks := Weeks;
  Result.Months := Months;
  RejectDateDuration(Result);
end;

function DateDurationDays(const Duration: TDateDuration; const Calendar: string; const Date: TIsoDate): Int64;
var
  YearsMonthsWeeks: TDateDuration;
  Later: TIsoDate;
begin
  YearsMonthsWeeks := AdjustDateDurationRecord(Duration, 0);
  if DateDurationSign(YearsMonthsWeeks) = 0 then
    Exit(Duration.Days);
  Later := CalendarDateAdd(Calendar, Date, YearsMonthsWeeks, ofConstrain);
  Result := Duration.Days + ISODateToEpochDays(Later.Year, Later.Month, Later.Day) -
    ISODateToEpochDays(Date.Year, Date.Month, Date.Day);
end;

function RoundTimeDuration(const Duration: TTemporalInteger; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TTemporalInteger;
begin
  Result := RoundWideToIncrement(Duration, WideInteger(UnitNanoseconds[AUnit]) * Increment, Mode);
  CheckTimeDuration(Result);
end;

function TotalTimeDuration(const Duration: TTemporalInteger; AUnit: TTemporalUnit): Double;
begin
  Result := WideDivideToDouble(Duration, WideInteger(UnitNanoseconds[AUnit]));
end;

function AddTime(const Time: TTimeRecord; const Duration: TTemporalInteger): TTimeRecord;
var
  Seconds, Minutes: TTemporalInteger;
  SubSecond, SecondsRest: Int64;
begin
  WideDivModInt64(Duration, NanosecondsPerSecond, Seconds, SubSecond);
  WideDivModInt64(Seconds, 60, Minutes, SecondsRest);
  Result := BalanceTime(Time.Hour, Time.Minute + WideToInt64(Minutes), Time.Second + SecondsRest,
    Time.Millisecond, Time.Microsecond, Time.Nanosecond + SubSecond);
end;

function AddInstant(const EpochNanoseconds, Duration: TTemporalInteger): TTemporalInteger;
begin
  Result := EpochNanoseconds + Duration;
  CheckEpochNanoseconds(Result);
end;

function AddZonedDateTime(const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; const Duration: TInternalDuration; Overflow: TOverflow): TTemporalInteger;
var
  DateTime: TIsoDateTime;
  Added: TIsoDate;
begin
  if DateDurationSign(Duration.Date) = 0 then
    Exit(AddInstant(EpochNanoseconds, Duration.Time));
  DateTime := GetISODateTimeFor(TimeZone, EpochNanoseconds);
  Added := CalendarDateAdd(Calendar, DateTime.Date, Duration.Date, Overflow);
  Result := AddInstant(GetEpochNanosecondsFor(TimeZone, MakeDateTime(Added, DateTime.Time), dbCompatible),
    Duration.Time);
end;

function RoundTime(const Time: TTimeRecord; Increment: Int64; AUnit: TTemporalUnit; Mode: TRoundingMode): TTimeRecord;
var
  Quantity, Rounded, PerUnit: Int64;
begin
  Quantity := 0;
  if AUnit in [tuDay, tuHour] then
    Quantity := Time.Hour * NanosecondsPerHour;
  if AUnit in [tuDay, tuHour, tuMinute] then
    Inc(Quantity, Time.Minute * NanosecondsPerMinute);
  if AUnit in [tuDay, tuHour, tuMinute, tuSecond] then
    Inc(Quantity, Time.Second * NanosecondsPerSecond);
  if AUnit in [tuDay, tuHour, tuMinute, tuSecond, tuMillisecond] then
    Inc(Quantity, Time.Millisecond * 1000000);
  if AUnit in [tuDay, tuHour, tuMinute, tuSecond, tuMillisecond, tuMicrosecond] then
    Inc(Quantity, Time.Microsecond * 1000);
  Inc(Quantity, Time.Nanosecond);
  PerUnit := UnitNanoseconds[AUnit];
  Rounded := RoundInt64ToIncrement(Quantity, PerUnit * Increment, Mode) div PerUnit;
  case AUnit of
    tuDay:
      begin
        Result := MidnightTime;
        Result.Days := Rounded;
      end;
    tuHour:
      Result := BalanceTime(Rounded, 0, 0, 0, 0, 0);
    tuMinute:
      Result := BalanceTime(Time.Hour, Rounded, 0, 0, 0, 0);
    tuSecond:
      Result := BalanceTime(Time.Hour, Time.Minute, Rounded, 0, 0, 0);
    tuMillisecond:
      Result := BalanceTime(Time.Hour, Time.Minute, Time.Second, Rounded, 0, 0);
    tuMicrosecond:
      Result := BalanceTime(Time.Hour, Time.Minute, Time.Second, Time.Millisecond, Rounded, 0);
  else
    Result := BalanceTime(Time.Hour, Time.Minute, Time.Second, Time.Millisecond, Time.Microsecond, Rounded);
  end;
end;

function RoundISODateTime(const DateTime: TIsoDateTime; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TIsoDateTime;
var
  Time: TTimeRecord;
begin
  Time := RoundTime(DateTime.Time, Increment, AUnit, Mode);
  Result.Date := AddDaysToISODate(DateTime.Date, Time.Days);
  Time.Days := 0;
  Result.Time := Time;
end;

function RoundTemporalInstant(const EpochNanoseconds: TTemporalInteger; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode): TTemporalInteger;
begin
  Result := RoundWideToIncrementAsIfPositive(EpochNanoseconds, UnitNanoseconds[AUnit] * Increment, Mode);
end;

function DifferenceTime(const One, Two: TTimeRecord): TTemporalInteger;
begin
  Result := WideInteger(TimeToNanoseconds(Two) - TimeToNanoseconds(One));
end;

function DifferenceEpochNanoseconds(const From, Upto: TTemporalInteger; Increment: Int64;
  SmallestUnit: TTemporalUnit; Mode: TRoundingMode): TInternalDuration;
begin
  Result := CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0),
    RoundTimeDuration(Upto - From, Increment, SmallestUnit, Mode));
end;

function DifferenceISODateTime(const One, Two: TIsoDateTime; const Calendar: string;
  LargestUnit: TTemporalUnit): TInternalDuration;
var
  Time: TTemporalInteger;
  TimeSign, DateSign: Integer;
  Adjusted: TIsoDate;
  DateLargestUnit: TTemporalUnit;
  Difference: TDateDuration;
begin
  Time := DifferenceTime(One.Time, Two.Time);
  TimeSign := WideSign(Time);
  DateSign := CompareISODate(One.Date, Two.Date);
  Adjusted := Two.Date;
  if DateSign = TimeSign then
  begin
    Adjusted := AddDaysToISODate(Adjusted, TimeSign);
    Time := Time - WideInteger(NanosecondsPerDay) * TimeSign;
  end;
  DateLargestUnit := LargerUnit(tuDay, LargestUnit);
  Difference := CalendarDateUntil(Calendar, One.Date, Adjusted, DateLargestUnit);
  if LargestUnit <> DateLargestUnit then
  begin
    Time := Time + WideInteger(NanosecondsPerDay) * Difference.Days;
    Difference.Days := 0;
  end;
  Result := CombineDateAndTimeDuration(Difference, Time);
end;

function DifferenceZonedDateTime(const From, Upto: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; LargestUnit: TTemporalUnit): TInternalDuration;
var
  Difference: TTemporalInteger;
  Sign, DayCorrection, MaximumDayCorrection: Integer;
  Start, Finish, Intermediate: TIsoDateTime;
  Time: TTemporalInteger;
  IntermediateNanoseconds: TTemporalInteger;
begin
  Difference := Upto - From;
  if WideIsZero(Difference) then
    Exit(CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0), WideInteger(0)));
  if WideSign(Difference) < 0 then
    Sign := 1
  else
    Sign := -1;
  Start := GetISODateTimeFor(TimeZone, From);
  Finish := GetISODateTimeFor(TimeZone, Upto);
  if CompareISODate(Start.Date, Finish.Date) = 0 then
    Exit(CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0), Difference));
  DayCorrection := 0;
  if Sign = -1 then
    MaximumDayCorrection := 2
  else
    MaximumDayCorrection := 1;
  Time := DifferenceTime(Start.Time, Finish.Time);
  if WideSign(Time) = Sign then
    Inc(DayCorrection);
  Intermediate := Start;
  while DayCorrection <= MaximumDayCorrection do
  begin
    Intermediate := MakeDateTime(AddDaysToISODate(Finish.Date, DayCorrection * Sign), Start.Time);
    IntermediateNanoseconds := GetEpochNanosecondsFor(TimeZone, Intermediate, dbCompatible);
    Time := Upto - IntermediateNanoseconds;
    if WideSign(Time) <> Sign then
      Break;
    Inc(DayCorrection);
  end;
  if DayCorrection > MaximumDayCorrection then
    ThrowRangeError('The time zone gave inconsistent instants');
  Result := CombineDateAndTimeDuration(CalendarDateUntil(Calendar, Start.Date, Intermediate.Date,
    LargerUnit(tuDay, LargestUnit)), Time);
end;

function PlainOrigin(const DateTime: TIsoDateTime; const Calendar: string): TRelativeOrigin;
begin
  Result.DateTime := DateTime;
  Result.Zoned := False;
  Result.TimeZone.Identifier := '';
  Result.TimeZone.IsOffset := False;
  Result.TimeZone.OffsetMinutes := 0;
  Result.TimeZone.Zone := nil;
  Result.Calendar := Calendar;
end;

function ZonedOrigin(const DateTime: TIsoDateTime; const TimeZone: TTimeZone; const Calendar: string): TRelativeOrigin;
begin
  Result.DateTime := DateTime;
  Result.Zoned := True;
  Result.TimeZone := TimeZone;
  Result.Calendar := Calendar;
end;

function OriginEpochOf(const Origin: TRelativeOrigin; const DateTime: TIsoDateTime): TTemporalInteger;
begin
  if Origin.Zoned then
    Result := GetEpochNanosecondsFor(Origin.TimeZone, DateTime, dbCompatible)
  else
    Result := GetUTCEpochNanoseconds(DateTime);
end;

type
  TNudgeWindow = record
    R1, R2: Int64;
    StartEpoch, EndEpoch: TTemporalInteger;
    StartDuration, EndDuration: TDateDuration;
  end;

  TNudgeResult = record
    Duration: TInternalDuration;
    NudgedEpoch: TTemporalInteger;
    DidExpandCalendarUnit: Boolean;
  end;

function ComputeNudgeWindow(Sign: Integer; const Duration: TInternalDuration;
  const OriginEpoch: TTemporalInteger; const Origin: TRelativeOrigin; Increment: Int64; AUnit: TTemporalUnit;
  AdditionalShift: Boolean): TNudgeWindow;
var
  Value: Int64;
  YearsMonths, Until_: TDateDuration;
  WeeksStart, WeeksEnd, Start, Finish: TIsoDate;
begin
  case AUnit of
    tuYear:
      begin
        Value := RoundInt64ToIncrement(Duration.Date.Years, Increment, rmTrunc);
        Result.R1 := Value;
        if AdditionalShift then
          Result.R1 := Value + Increment * Sign;
        Result.R2 := Result.R1 + Increment * Sign;
        Result.StartDuration := DateDuration(Result.R1, 0, 0, 0);
        Result.EndDuration := DateDuration(Result.R2, 0, 0, 0);
      end;
    tuMonth:
      begin
        Value := RoundInt64ToIncrement(Duration.Date.Months, Increment, rmTrunc);
        Result.R1 := Value;
        if AdditionalShift then
          Result.R1 := Value + Increment * Sign;
        Result.R2 := Result.R1 + Increment * Sign;
        Result.StartDuration := AdjustDateDurationRecord(Duration.Date, 0, 0, Result.R1);
        Result.EndDuration := AdjustDateDurationRecord(Duration.Date, 0, 0, Result.R2);
      end;
    tuWeek:
      begin
        YearsMonths := AdjustDateDurationRecord(Duration.Date, 0, 0);
        WeeksStart := CalendarDateAdd(Origin.Calendar, Origin.DateTime.Date, YearsMonths, ofConstrain);
        WeeksEnd := AddDaysToISODate(WeeksStart, Duration.Date.Days);
        Until_ := CalendarDateUntil(Origin.Calendar, WeeksStart, WeeksEnd, tuWeek);
        Value := RoundInt64ToIncrement(Duration.Date.Weeks + Until_.Weeks, Increment, rmTrunc);
        Result.R1 := Value;
        Result.R2 := Value + Increment * Sign;
        Result.StartDuration := AdjustDateDurationRecord(Duration.Date, 0, Result.R1);
        Result.EndDuration := AdjustDateDurationRecord(Duration.Date, 0, Result.R2);
      end;
  else
    begin
      Value := RoundInt64ToIncrement(Duration.Date.Days, Increment, rmTrunc);
      Result.R1 := Value;
      Result.R2 := Value + Increment * Sign;
      Result.StartDuration := AdjustDateDurationRecord(Duration.Date, Result.R1);
      Result.EndDuration := AdjustDateDurationRecord(Duration.Date, Result.R2);
    end;
  end;
  if DateDurationSign(Result.StartDuration) = 0 then
    Result.StartEpoch := OriginEpoch
  else
  begin
    Start := CalendarDateAdd(Origin.Calendar, Origin.DateTime.Date, Result.StartDuration, ofConstrain);
    Result.StartEpoch := OriginEpochOf(Origin, MakeDateTime(Start, Origin.DateTime.Time));
  end;
  Finish := CalendarDateAdd(Origin.Calendar, Origin.DateTime.Date, Result.EndDuration, ofConstrain);
  Result.EndEpoch := OriginEpochOf(Origin, MakeDateTime(Finish, Origin.DateTime.Time));
end;

function NudgeToCalendarUnit(Sign: Integer; const Duration: TInternalDuration; const OriginEpoch,
  DestinationEpoch: TTemporalInteger; const Origin: TRelativeOrigin; Increment: Int64; AUnit: TTemporalUnit;
  Mode: TRoundingMode; out Total: Double): TNudgeResult;
var
  Window: TNudgeWindow;
  DidExpand, Inside, ChooseR2: Boolean;
  Numerator, Denominator, Fake: TTemporalInteger;
  Comparison: Integer;
  RoundedUnit: Int64;
begin
  DidExpand := False;
  Window := ComputeNudgeWindow(Sign, Duration, OriginEpoch, Origin, Increment, AUnit, False);
  if Sign = 1 then
    Inside := (Window.StartEpoch <= DestinationEpoch) and (DestinationEpoch <= Window.EndEpoch)
  else
    Inside := (Window.EndEpoch <= DestinationEpoch) and (DestinationEpoch <= Window.StartEpoch);
  if not Inside then
  begin
    Window := ComputeNudgeWindow(Sign, Duration, OriginEpoch, Origin, Increment, AUnit, True);
    DidExpand := True;
  end;
  if Window.EndEpoch = Window.StartEpoch then
    ThrowRangeError('A calendar unit was zero days long');
  Numerator := DestinationEpoch - Window.StartEpoch;
  Denominator := Window.EndEpoch - Window.StartEpoch;
  Comparison := WideCompare(WideAbs(Numerator + Numerator), WideAbs(Denominator));
  if WideIsZero(Numerator) then
    RoundedUnit := Abs(Window.R1)
  else if Numerator = Denominator then
    RoundedUnit := Abs(Window.R2)
  else
  begin
    ChooseR2 := ApplyUnsignedRounding(Comparison, ((Abs(Window.R1) div Increment) mod 2) = 0,
      UnsignedRoundingMode(Mode, Sign < 0));
    if ChooseR2 then
      RoundedUnit := Abs(Window.R2)
    else
      RoundedUnit := Abs(Window.R1);
  end;
  Total := 0;
  if Increment = 1 then
  begin
    Fake := Denominator * Window.R1 + Numerator * Sign;
    Total := WideDivideToDouble(Fake, Denominator);
  end;
  DidExpand := DidExpand or (RoundedUnit = Abs(Window.R2));
  if RoundedUnit = Abs(Window.R2) then
    Result.Duration := CombineDateAndTimeDuration(Window.EndDuration, WideInteger(0))
  else
    Result.Duration := CombineDateAndTimeDuration(Window.StartDuration, WideInteger(0));
  if DidExpand then
    Result.NudgedEpoch := Window.EndEpoch
  else
    Result.NudgedEpoch := Window.StartEpoch;
  Result.DidExpandCalendarUnit := DidExpand;
end;

function NudgeToZonedTime(Sign: Integer; const Duration: TInternalDuration; const Origin: TRelativeOrigin;
  Increment: Int64; AUnit: TTemporalUnit; Mode: TRoundingMode): TNudgeResult;
var
  Start, EndDate: TIsoDate;
  StartEpoch, EndEpoch, DaySpan, Rounded, Beyond: TTemporalInteger;
  UnitIncrement: TTemporalInteger;
  DidRoundBeyondDay: Boolean;
  DayDelta: Int64;
begin
  Start := CalendarDateAdd(Origin.Calendar, Origin.DateTime.Date, Duration.Date, ofConstrain);
  EndDate := AddDaysToISODate(Start, Sign);
  StartEpoch := GetEpochNanosecondsFor(Origin.TimeZone, MakeDateTime(Start, Origin.DateTime.Time), dbCompatible);
  EndEpoch := GetEpochNanosecondsFor(Origin.TimeZone, MakeDateTime(EndDate, Origin.DateTime.Time), dbCompatible);
  DaySpan := EndEpoch - StartEpoch;
  if WideSign(DaySpan) <> Sign then
    ThrowRangeError('The time zone gave inconsistent instants');
  UnitIncrement := WideInteger(UnitNanoseconds[AUnit]) * Increment;
  Rounded := RoundWideToIncrement(Duration.Time, UnitIncrement, Mode);
  CheckTimeDuration(Rounded);
  Beyond := Rounded - DaySpan;
  DidRoundBeyondDay := WideSign(Beyond) <> -Sign;
  if DidRoundBeyondDay then
  begin
    DayDelta := Sign;
    Rounded := RoundWideToIncrement(Beyond, UnitIncrement, Mode);
    CheckTimeDuration(Rounded);
    Result.NudgedEpoch := EndEpoch + Rounded;
  end
  else
  begin
    DayDelta := 0;
    Result.NudgedEpoch := StartEpoch + Rounded;
  end;
  Result.Duration := CombineDateAndTimeDuration(AdjustDateDurationRecord(Duration.Date, Duration.Date.Days + DayDelta),
    Rounded);
  Result.DidExpandCalendarUnit := DidRoundBeyondDay;
end;

function NudgeToDayOrTime(const Duration: TInternalDuration; const DestinationEpoch: TTemporalInteger;
  LargestUnit: TTemporalUnit; Increment: Int64; SmallestUnit: TTemporalUnit; Mode: TRoundingMode): TNudgeResult;
var
  Time, Rounded, Difference, WholeDays, RoundedWholeDays, Remainder: TTemporalInteger;
  Rest: Int64;
  Days: Int64;
begin
  Time := Duration.Time + WideInteger(NanosecondsPerDay) * Duration.Date.Days;
  CheckTimeDuration(Time);
  Rounded := RoundWideToIncrement(Time, WideInteger(UnitNanoseconds[SmallestUnit]) * Increment, Mode);
  CheckTimeDuration(Rounded);
  Difference := Rounded - Time;
  WideDivModInt64(Time, NanosecondsPerDay, WholeDays, Rest);
  WideDivModInt64(Rounded, NanosecondsPerDay, RoundedWholeDays, Rest);
  Result.DidExpandCalendarUnit := WideSign(RoundedWholeDays - WholeDays) = WideSign(Time);
  Result.NudgedEpoch := DestinationEpoch + Difference;
  Days := 0;
  Remainder := Rounded;
  if IsDateUnit(LargestUnit) then
  begin
    Days := WideToInt64(RoundedWholeDays);
    Remainder := Rounded - RoundedWholeDays * NanosecondsPerDay;
  end;
  Result.Duration := CombineDateAndTimeDuration(AdjustDateDurationRecord(Duration.Date, Days), Remainder);
end;

function BubbleRelativeDuration(Sign: Integer; const Duration: TInternalDuration; const NudgedEpoch: TTemporalInteger;
  const Origin: TRelativeOrigin; LargestUnit, SmallestUnit: TTemporalUnit): TInternalDuration;
var
  UnitIndex: Integer;
  AUnit: TTemporalUnit;
  EndDuration: TDateDuration;
  EndDate: TIsoDate;
  EndEpoch: TTemporalInteger;
begin
  Result := Duration;
  if SmallestUnit = LargestUnit then
    Exit;
  for UnitIndex := Ord(SmallestUnit) - 1 downto Ord(LargestUnit) do
  begin
    AUnit := TTemporalUnit(UnitIndex);
    if (AUnit = tuWeek) and (LargestUnit <> tuWeek) then
      Continue;
    case AUnit of
      tuYear:
        EndDuration := DateDuration(Result.Date.Years + Sign, 0, 0, 0);
      tuMonth:
        EndDuration := AdjustDateDurationRecord(Result.Date, 0, 0, Result.Date.Months + Sign);
    else
      EndDuration := AdjustDateDurationRecord(Result.Date, 0, Result.Date.Weeks + Sign);
    end;
    EndDate := CalendarDateAdd(Origin.Calendar, Origin.DateTime.Date, EndDuration, ofConstrain);
    EndEpoch := OriginEpochOf(Origin, MakeDateTime(EndDate, Origin.DateTime.Time));
    if WideCompare(NudgedEpoch, EndEpoch) <> -Sign then
      Result := CombineDateAndTimeDuration(EndDuration, WideInteger(0))
    else
      Break;
  end;
end;

function RoundRelativeDuration(const Duration: TInternalDuration; const OriginEpochNanoseconds,
  DestinationEpochNanoseconds: TTemporalInteger; const Origin: TRelativeOrigin; LargestUnit: TTemporalUnit;
  Increment: Int64; SmallestUnit: TTemporalUnit; Mode: TRoundingMode): TInternalDuration;
var
  Sign: Integer;
  Nudge: TNudgeResult;
  Total: Double;
begin
  if InternalDurationSign(Duration) < 0 then
    Sign := -1
  else
    Sign := 1;
  if IsCalendarUnit(SmallestUnit) or (Origin.Zoned and (SmallestUnit = tuDay)) then
    Nudge := NudgeToCalendarUnit(Sign, Duration, OriginEpochNanoseconds, DestinationEpochNanoseconds, Origin,
      Increment, SmallestUnit, Mode, Total)
  else if Origin.Zoned then
    Nudge := NudgeToZonedTime(Sign, Duration, Origin, Increment, SmallestUnit, Mode)
  else
    Nudge := NudgeToDayOrTime(Duration, DestinationEpochNanoseconds, LargestUnit, Increment, SmallestUnit, Mode);
  Result := Nudge.Duration;
  if Nudge.DidExpandCalendarUnit and (SmallestUnit <> tuWeek) then
    Result := BubbleRelativeDuration(Sign, Result, Nudge.NudgedEpoch, Origin, LargestUnit,
      LargerUnit(SmallestUnit, tuDay));
end;

function TotalRelativeDuration(const Duration: TInternalDuration; const OriginEpochNanoseconds,
  DestinationEpochNanoseconds: TTemporalInteger; const Origin: TRelativeOrigin; AUnit: TTemporalUnit): Double;
var
  Sign: Integer;
  Time: TTemporalInteger;
begin
  if IsCalendarUnit(AUnit) or (Origin.Zoned and (AUnit = tuDay)) then
  begin
    if InternalDurationSign(Duration) < 0 then
      Sign := -1
    else
      Sign := 1;
    NudgeToCalendarUnit(Sign, Duration, OriginEpochNanoseconds, DestinationEpochNanoseconds, Origin, 1, AUnit,
      rmTrunc, Result);
    Exit;
  end;
  Time := Duration.Time + WideInteger(NanosecondsPerDay) * Duration.Date.Days;
  CheckTimeDuration(Time);
  Result := TotalTimeDuration(Time, AUnit);
end;

function DifferencePlainDateTimeWithRounding(const One, Two: TIsoDateTime; const Calendar: string;
  LargestUnit: TTemporalUnit; Increment: Int64; SmallestUnit: TTemporalUnit;
  Mode: TRoundingMode): TInternalDuration;
begin
  if CompareISODateTime(One, Two) = 0 then
    Exit(CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0), WideInteger(0)));
  CheckISODateTimeLimits(One);
  CheckISODateTimeLimits(Two);
  Result := DifferenceISODateTime(One, Two, Calendar, LargestUnit);
  if (SmallestUnit = tuNanosecond) and (Increment = 1) then
    Exit;
  Result := RoundRelativeDuration(Result, GetUTCEpochNanoseconds(One), GetUTCEpochNanoseconds(Two),
    PlainOrigin(One, Calendar), LargestUnit, Increment, SmallestUnit, Mode);
end;

function DifferencePlainDateTimeWithTotal(const One, Two: TIsoDateTime; const Calendar: string;
  AUnit: TTemporalUnit): Double;
var
  Duration: TInternalDuration;
begin
  if CompareISODateTime(One, Two) = 0 then
    Exit(0);
  CheckISODateTimeLimits(One);
  CheckISODateTimeLimits(Two);
  Duration := DifferenceISODateTime(One, Two, Calendar, AUnit);
  if AUnit = tuNanosecond then
    Exit(WideToDouble(Duration.Time));
  Result := TotalRelativeDuration(Duration, GetUTCEpochNanoseconds(One), GetUTCEpochNanoseconds(Two),
    PlainOrigin(One, Calendar), AUnit);
end;

function DifferenceZonedDateTimeWithRounding(const One, Two: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; LargestUnit: TTemporalUnit; Increment: Int64; SmallestUnit: TTemporalUnit;
  Mode: TRoundingMode): TInternalDuration;
begin
  if not IsDateUnit(LargestUnit) then
    Exit(DifferenceEpochNanoseconds(One, Two, Increment, SmallestUnit, Mode));
  Result := DifferenceZonedDateTime(One, Two, TimeZone, Calendar, LargestUnit);
  if (SmallestUnit = tuNanosecond) and (Increment = 1) then
    Exit;
  Result := RoundRelativeDuration(Result, One, Two, ZonedOrigin(GetISODateTimeFor(TimeZone, One), TimeZone, Calendar),
    LargestUnit, Increment, SmallestUnit, Mode);
end;

function DifferenceZonedDateTimeWithTotal(const One, Two: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; AUnit: TTemporalUnit): Double;
var
  Duration: TInternalDuration;
begin
  if not IsDateUnit(AUnit) then
    Exit(TotalTimeDuration(Two - One, AUnit));
  Duration := DifferenceZonedDateTime(One, Two, TimeZone, Calendar, AUnit);
  Result := TotalRelativeDuration(Duration, One, Two, ZonedOrigin(GetISODateTimeFor(TimeZone, One), TimeZone,
    Calendar), AUnit);
end;

end.
