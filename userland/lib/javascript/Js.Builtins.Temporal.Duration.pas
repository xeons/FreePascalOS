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
  Temporal.Duration: an amount of time in years, months, weeks, days
  and the time units, each an integral Number of one sign.
}
unit Js.Builtins.Temporal.Duration;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects,
  Js.Builtins.Temporal.Durations;

procedure InstallTemporalDuration(R: TJsRealm; Temporal: TJsObject);

{ TemporalDurationToString. }
function TemporalDurationToString(const Fields: TDurationFields; Precision: Integer): string;

implementation

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Operations,
  Js.Builtins.Temporal.LocaleFormat,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions;

function DecimalText(Value: Double): string;
begin
  Result := WideToText(WideFromDouble(Abs(Value)));
end;

function TemporalDurationToString(const Fields: TDurationFields; Precision: Integer): string;
var
  DatePart, TimePart: string;
  Sign: Integer;
  SecondsTotal, Seconds: TTemporalInteger;
  SubSecond: Int64;
begin
  Sign := DurationFieldsSign(Fields);
  DatePart := '';
  if Fields.Years <> 0 then
    DatePart := DatePart + DecimalText(Fields.Years) + 'Y';
  if Fields.Months <> 0 then
    DatePart := DatePart + DecimalText(Fields.Months) + 'M';
  if Fields.Weeks <> 0 then
    DatePart := DatePart + DecimalText(Fields.Weeks) + 'W';
  if Fields.Days <> 0 then
    DatePart := DatePart + DecimalText(Fields.Days) + 'D';
  TimePart := '';
  if Fields.Hours <> 0 then
    TimePart := TimePart + DecimalText(Fields.Hours) + 'H';
  if Fields.Minutes <> 0 then
    TimePart := TimePart + DecimalText(Fields.Minutes) + 'M';
  SecondsTotal := TimeDurationFromComponents(0, 0, Fields.Seconds, Fields.Milliseconds, Fields.Microseconds,
    Fields.Nanoseconds);
  if (not WideIsZero(SecondsTotal)) or (DefaultTemporalLargestUnit(Fields) in [tuSecond, tuMillisecond,
    tuMicrosecond, tuNanosecond]) or (Precision <> PrecisionAuto) then
  begin
    WideDivModInt64(WideAbs(SecondsTotal), NanosecondsPerSecond, Seconds, SubSecond);
    TimePart := TimePart + WideToText(Seconds) + FormatFractionalSeconds(SubSecond, Precision) + 'S';
  end;
  Result := 'P' + DatePart;
  if Sign < 0 then
    Result := '-' + Result;
  if TimePart <> '' then
    Result := Result + 'T' + TimePart;
end;

function DurationArgument(R: TJsRealm; Args: PJsValueArray; ArgCount, Index: Integer; const Name: string): Double;
var
  Value: TJsValue;
begin
  Value := Arg(Args, ArgCount, Index);
  if Value = JsUndefined then
    Exit(0);
  Result := ToIntegerIfIntegral(R, Value, Name);
end;

function DurationConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Fields: TDurationFields;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.Duration must be called with new');
  Fields.Years := DurationArgument(R, Args, ArgCount, 0, 'years');
  Fields.Months := DurationArgument(R, Args, ArgCount, 1, 'months');
  Fields.Weeks := DurationArgument(R, Args, ArgCount, 2, 'weeks');
  Fields.Days := DurationArgument(R, Args, ArgCount, 3, 'days');
  Fields.Hours := DurationArgument(R, Args, ArgCount, 4, 'hours');
  Fields.Minutes := DurationArgument(R, Args, ArgCount, 5, 'minutes');
  Fields.Seconds := DurationArgument(R, Args, ArgCount, 6, 'seconds');
  Fields.Milliseconds := DurationArgument(R, Args, ArgCount, 7, 'milliseconds');
  Fields.Microseconds := DurationArgument(R, Args, ArgCount, 8, 'microseconds');
  Fields.Nanoseconds := DurationArgument(R, Args, ArgCount, 9, 'nanoseconds');
  Result := CreateDuration(R, Fields, NewTarget);
end;

function DurationFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateDuration(R, ToTemporalDuration(R, Arg(Args, ArgCount, 0)));
end;

function SameFields(const One, Two: TDurationFields): Boolean;
begin
  Result := (One.Years = Two.Years) and (One.Months = Two.Months) and (One.Weeks = Two.Weeks) and
    (One.Days = Two.Days) and (One.Hours = Two.Hours) and (One.Minutes = Two.Minutes) and
    (One.Seconds = Two.Seconds) and (One.Milliseconds = Two.Milliseconds) and
    (One.Microseconds = Two.Microseconds) and (One.Nanoseconds = Two.Nanoseconds);
end;

function DurationCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TDurationFields;
  RelativeTo: TRelativeTo;
  LargestOne, LargestTwo: TTemporalUnit;
  DurationOne, DurationTwo: TInternalDuration;
  AfterOne, AfterTwo, TimeOne, TimeTwo: TTemporalInteger;
  DaysOne, DaysTwo: Int64;
begin
  One := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  Two := ToTemporalDuration(R, Arg(Args, ArgCount, 1));
  RelativeTo := GetTemporalRelativeToOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 2)));
  if SameFields(One, Two) then
    Exit(JsInteger(0));
  LargestOne := DefaultTemporalLargestUnit(One);
  LargestTwo := DefaultTemporalLargestUnit(Two);
  DurationOne := ToInternalDurationRecord(One);
  DurationTwo := ToInternalDurationRecord(Two);
  if (RelativeTo.Kind = rtZoned) and (IsDateUnit(LargestOne) or IsDateUnit(LargestTwo)) then
  begin
    with RelativeTo.Zoned do
    begin
      AfterOne := AddZonedDateTime(EpochNanoseconds, TimeZone, Calendar, DurationOne, ofConstrain);
      AfterTwo := AddZonedDateTime(EpochNanoseconds, TimeZone, Calendar, DurationTwo, ofConstrain);
    end;
    Exit(JsInteger(WideCompare(AfterOne, AfterTwo)));
  end;
  DaysOne := DurationOne.Date.Days;
  DaysTwo := DurationTwo.Date.Days;
  if IsCalendarUnit(LargestOne) or IsCalendarUnit(LargestTwo) then
  begin
    if RelativeTo.Kind <> rtPlain then
      ThrowRangeError('Comparing years, months or weeks needs a relativeTo starting point');
    DaysOne := DateDurationDays(DurationOne.Date, RelativeTo.Plain.Calendar, RelativeTo.Plain.Date);
    DaysTwo := DateDurationDays(DurationTwo.Date, RelativeTo.Plain.Calendar, RelativeTo.Plain.Date);
  end;
  TimeOne := DurationOne.Time + WideInteger(DaysOne) * NanosecondsPerDay;
  CheckTimeDuration(TimeOne);
  TimeTwo := DurationTwo.Time + WideInteger(DaysTwo) * NanosecondsPerDay;
  CheckTimeDuration(TimeTwo);
  Result := JsInteger(WideCompare(TimeOne, TimeTwo));
end;

function DurationField(R: TJsRealm; const This: TJsValue; Index: Integer; const Name: string): TJsValue;
var
  Fields: TDurationFields;
begin
  Fields := ThisDuration(This, Name).Fields;
  case Index of
    0: Result := NumberValue(Fields.Years);
    1: Result := NumberValue(Fields.Months);
    2: Result := NumberValue(Fields.Weeks);
    3: Result := NumberValue(Fields.Days);
    4: Result := NumberValue(Fields.Hours);
    5: Result := NumberValue(Fields.Minutes);
    6: Result := NumberValue(Fields.Seconds);
    7: Result := NumberValue(Fields.Milliseconds);
    8: Result := NumberValue(Fields.Microseconds);
  else
    Result := NumberValue(Fields.Nanoseconds);
  end;
end;

function DurationYears(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 0, 'years');
end;

function DurationMonths(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 1, 'months');
end;

function DurationWeeks(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 2, 'weeks');
end;

function DurationDays(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 3, 'days');
end;

function DurationHours(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 4, 'hours');
end;

function DurationMinutes(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 5, 'minutes');
end;

function DurationSeconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 6, 'seconds');
end;

function DurationMilliseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 7, 'milliseconds');
end;

function DurationMicroseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 8, 'microseconds');
end;

function DurationNanoseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationField(R, This, 9, 'nanoseconds');
end;

function DurationSign(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := JsInteger(DurationFieldsSign(ThisDuration(This, 'sign').Fields));
end;

function DurationBlank(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(DurationFieldsSign(ThisDuration(This, 'blank').Fields) = 0);
end;

function DurationWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Current, Partial, Fields: TDurationFields;
  Present: Integer;
begin
  Current := ThisDuration(This, 'with').Fields;
  Partial := ToTemporalPartialDurationRecord(R, Arg(Args, ArgCount, 0), Present);
  Fields := Current;
  { The bits follow the alphabetical order of the reads. }
  if Present and 1 <> 0 then Fields.Days := Partial.Days;
  if Present and 2 <> 0 then Fields.Hours := Partial.Hours;
  if Present and 4 <> 0 then Fields.Microseconds := Partial.Microseconds;
  if Present and 8 <> 0 then Fields.Milliseconds := Partial.Milliseconds;
  if Present and 16 <> 0 then Fields.Minutes := Partial.Minutes;
  if Present and 32 <> 0 then Fields.Months := Partial.Months;
  if Present and 64 <> 0 then Fields.Nanoseconds := Partial.Nanoseconds;
  if Present and 128 <> 0 then Fields.Seconds := Partial.Seconds;
  if Present and 256 <> 0 then Fields.Weeks := Partial.Weeks;
  if Present and 512 <> 0 then Fields.Years := Partial.Years;
  Result := CreateDuration(R, Fields);
end;

function DurationNegated(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateDuration(R, NegateDurationFields(ThisDuration(This, 'negated').Fields));
end;

function DurationAbs(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Fields: TDurationFields;
begin
  Fields := ThisDuration(This, 'abs').Fields;
  Fields.Years := Abs(Fields.Years);
  Fields.Months := Abs(Fields.Months);
  Fields.Weeks := Abs(Fields.Weeks);
  Fields.Days := Abs(Fields.Days);
  Fields.Hours := Abs(Fields.Hours);
  Fields.Minutes := Abs(Fields.Minutes);
  Fields.Seconds := Abs(Fields.Seconds);
  Fields.Milliseconds := Abs(Fields.Milliseconds);
  Fields.Microseconds := Abs(Fields.Microseconds);
  Fields.Nanoseconds := Abs(Fields.Nanoseconds);
  Result := CreateDuration(R, Fields);
end;

function AddDurations(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  Duration, Other: TDurationFields;
  LargestUnit: TTemporalUnit;
  One, Two: TInternalDuration;
  Sum: TTemporalInteger;
begin
  Duration := ThisDuration(This, Method).Fields;
  Other := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Other := NegateDurationFields(Other);
  LargestUnit := LargerUnit(DefaultTemporalLargestUnit(Duration), DefaultTemporalLargestUnit(Other));
  if IsCalendarUnit(LargestUnit) then
    ThrowRangeError('Adding durations with years, months or weeks needs date arithmetic from a starting point');
  One := ToInternalDurationRecordWith24HourDays(Duration);
  Two := ToInternalDurationRecordWith24HourDays(Other);
  Sum := One.Time + Two.Time;
  CheckTimeDuration(Sum);
  Result := CreateDuration(R, TemporalDurationFromInternal(CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0),
    Sum), LargestUnit));
end;

function DurationAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurations(R, This, Args, ArgCount, False, 'add');
end;

function DurationSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurations(R, This, Args, ArgCount, True, 'subtract');
end;

{ The duration added to midnight of a plain relativeTo: the target
  date-time. }
procedure PlainTarget(const Fields: TDurationFields; const RelativeTo: TRelativeTo; out Origin,
  Target: TIsoDateTime);
var
  Duration: TInternalDuration;
  TargetTime: TTimeRecord;
  DateDuration_: TDateDuration;
  TargetDate: TIsoDate;
begin
  Duration := ToInternalDurationRecordWith24HourDays(Fields);
  TargetTime := AddTime(MidnightTime, Duration.Time);
  DateDuration_ := AdjustDateDurationRecord(Duration.Date, TargetTime.Days);
  TargetDate := CalendarDateAdd(RelativeTo.Plain.Calendar, RelativeTo.Plain.Date, DateDuration_, ofConstrain);
  TargetTime.Days := 0;
  Origin := MakeDateTime(RelativeTo.Plain.Date, MidnightTime);
  Target := MakeDateTime(TargetDate, TargetTime);
end;

function DurationRound(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Fields: TDurationFields;
  RoundTo: TRoundTo;
  ExistingLargest, DefaultLargest: TTemporalUnit;
  Largest, Smallest: TUnitChoice;
  RelativeTo: TRelativeTo;
  Increment, Maximum: Int64;
  Mode: TRoundingMode;
  SmallestPresent, LargestPresent: Boolean;
  LargestUnit, SmallestUnit: TTemporalUnit;
  Internal: TInternalDuration;
  TargetEpoch, Rounded, Days: TTemporalInteger;
  Rest: Int64;
  Origin, Target: TIsoDateTime;
begin
  Fields := ThisDuration(This, 'round').Fields;
  RoundTo := GetRoundToOptions(R, Arg(Args, ArgCount, 0));
  ExistingLargest := DefaultTemporalLargestUnit(Fields);
  Largest := GetRoundToUnit(R, RoundTo, 'largestUnit', False);
  RelativeTo := GetTemporalRelativeToOption(R, RoundTo.Options);
  Increment := GetRoundingIncrementOption(R, RoundTo.Options);
  Mode := GetRoundingModeOption(R, RoundTo.Options, rmHalfExpand);
  Smallest := GetRoundToUnit(R, RoundTo, 'smallestUnit', False);
  ValidateTemporalUnitValue(Smallest, ugDateTime, False);
  SmallestPresent := Smallest.Kind <> ukUnset;
  if SmallestPresent then
    SmallestUnit := Smallest.Value
  else
    SmallestUnit := tuNanosecond;
  DefaultLargest := LargerUnit(ExistingLargest, SmallestUnit);
  LargestPresent := Largest.Kind <> ukUnset;
  ValidateTemporalUnitValue(Largest, ugDateTime, True);
  if Largest.Kind = ukUnit then
    LargestUnit := Largest.Value
  else
    LargestUnit := DefaultLargest;
  if not SmallestPresent and not LargestPresent then
    ThrowRangeError('round() needs smallestUnit or largestUnit');
  if LargerUnit(LargestUnit, SmallestUnit) <> LargestUnit then
    ThrowRangeError('largestUnit cannot be smaller than smallestUnit');
  if MaximumIncrementOf(SmallestUnit, Maximum) then
    ValidateTemporalRoundingIncrement(Increment, Maximum, False);
  if (Increment > 1) and IsDateUnit(SmallestUnit) and (LargestUnit <> SmallestUnit) then
    ThrowRangeError('A roundingIncrement above 1 with a date unit needs largestUnit equal to smallestUnit');
  if RelativeTo.Kind = rtZoned then
  begin
    Internal := ToInternalDurationRecord(Fields);
    with RelativeTo.Zoned do
    begin
      TargetEpoch := AddZonedDateTime(EpochNanoseconds, TimeZone, Calendar, Internal, ofConstrain);
      Internal := DifferenceZonedDateTimeWithRounding(EpochNanoseconds, TargetEpoch, TimeZone, Calendar,
        LargestUnit, Increment, SmallestUnit, Mode);
    end;
    if IsDateUnit(LargestUnit) then
      LargestUnit := tuHour;
    Exit(CreateDuration(R, TemporalDurationFromInternal(Internal, LargestUnit)));
  end;
  if RelativeTo.Kind = rtPlain then
  begin
    PlainTarget(Fields, RelativeTo, Origin, Target);
    Internal := DifferencePlainDateTimeWithRounding(Origin, Target, RelativeTo.Plain.Calendar, LargestUnit,
      Increment, SmallestUnit, Mode);
    Exit(CreateDuration(R, TemporalDurationFromInternal(Internal, LargestUnit)));
  end;
  if IsCalendarUnit(ExistingLargest) or IsCalendarUnit(LargestUnit) then
    ThrowRangeError('Rounding years, months or weeks needs a relativeTo starting point');
  Internal := ToInternalDurationRecordWith24HourDays(Fields);
  if SmallestUnit = tuDay then
  begin
    Rounded := RoundTimeDuration(Internal.Time, Increment, tuDay, Mode);
    WideDivModInt64(Rounded, NanosecondsPerDay, Days, Rest);
    Internal := CombineDateAndTimeDuration(DateDuration(0, 0, 0, WideToInt64(Days)), WideInteger(0));
  end
  else
    Internal := CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0), RoundTimeDuration(Internal.Time, Increment,
      SmallestUnit, Mode));
  Result := CreateDuration(R, TemporalDurationFromInternal(Internal, LargestUnit));
end;

function DurationTotal(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Fields: TDurationFields;
  TotalOf: TJsValue;
  Options: TJsObject;
  RelativeTo: TRelativeTo;
  UnitChoice_: TUnitChoice;
  AUnit: TTemporalUnit;
  Internal: TInternalDuration;
  TargetEpoch: TTemporalInteger;
  Origin, Target: TIsoDateTime;
  UnitText: string;
begin
  Fields := ThisDuration(This, 'total').Fields;
  TotalOf := Arg(Args, ArgCount, 0);
  if TotalOf = JsUndefined then
    ThrowTypeError('total() needs options or a unit');
  Options := nil;
  UnitText := '';
  if JsIsString(TotalOf) then
    UnitText := JsText(R, TotalOf)
  else
    Options := GetOptionsObject(R, TotalOf);
  RelativeTo := GetTemporalRelativeToOption(R, Options);
  if Options = nil then
    UnitChoice_ := UnitChoiceFromText(UnitText, 'unit')
  else
    UnitChoice_ := GetTemporalUnitValuedOption(R, Options, 'unit', True);
  ValidateTemporalUnitValue(UnitChoice_, ugDateTime, False);
  AUnit := UnitChoice_.Value;
  if RelativeTo.Kind = rtZoned then
  begin
    Internal := ToInternalDurationRecord(Fields);
    with RelativeTo.Zoned do
    begin
      TargetEpoch := AddZonedDateTime(EpochNanoseconds, TimeZone, Calendar, Internal, ofConstrain);
      Exit(JsNumber(DifferenceZonedDateTimeWithTotal(EpochNanoseconds, TargetEpoch, TimeZone, Calendar, AUnit)));
    end;
  end;
  if RelativeTo.Kind = rtPlain then
  begin
    PlainTarget(Fields, RelativeTo, Origin, Target);
    Exit(JsNumber(DifferencePlainDateTimeWithTotal(Origin, Target, RelativeTo.Plain.Calendar, AUnit)));
  end;
  if IsCalendarUnit(DefaultTemporalLargestUnit(Fields)) or IsCalendarUnit(AUnit) then
    ThrowRangeError('A total of years, months or weeks needs a relativeTo starting point');
  Internal := ToInternalDurationRecordWith24HourDays(Fields);
  Result := JsNumber(TotalTimeDuration(Internal.Time, AUnit));
end;

function DurationToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Fields, Rounded: TDurationFields;
  Options: TJsObject;
  Digits: Integer;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  Precision: TSecondsPrecision;
  Internal: TInternalDuration;
begin
  Fields := ThisDuration(This, 'toString').Fields;
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 0));
  Digits := GetTemporalFractionalSecondDigitsOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  if (Smallest.Kind = ukUnit) and (Smallest.Value in [tuHour, tuMinute]) then
    ThrowRangeError('smallestUnit must be a unit smaller than minute');
  Precision := ToSecondsStringPrecisionRecord(Smallest, Digits);
  if (Precision.AUnit = tuNanosecond) and (Precision.Increment = 1) then
    Exit(TextValue(R, TemporalDurationToString(Fields, Precision.Precision)));
  Internal := ToInternalDurationRecord(Fields);
  Internal.Time := RoundTimeDuration(Internal.Time, Precision.Increment, Precision.AUnit, Mode);
  Rounded := TemporalDurationFromInternal(Internal, LargerUnit(DefaultTemporalLargestUnit(Fields), tuSecond));
  Result := TextValue(R, TemporalDurationToString(Rounded, Precision.Precision));
end;

function DurationToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TemporalDurationToString(ThisDuration(This, 'toJSON').Fields, PrecisionAuto));
end;

function DurationLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DurationToLocaleString(R, ThisDuration(This, 'toLocaleString').Fields, Arg(Args, ArgCount, 0),
    Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

procedure InstallTemporalDuration(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalDurationPrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'Duration', @DurationConstructor, 0, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @DurationFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @DurationCompare, 2);
  DefineTemporalGetter(R, Prototype, 'years', @DurationYears);
  DefineTemporalGetter(R, Prototype, 'months', @DurationMonths);
  DefineTemporalGetter(R, Prototype, 'weeks', @DurationWeeks);
  DefineTemporalGetter(R, Prototype, 'days', @DurationDays);
  DefineTemporalGetter(R, Prototype, 'hours', @DurationHours);
  DefineTemporalGetter(R, Prototype, 'minutes', @DurationMinutes);
  DefineTemporalGetter(R, Prototype, 'seconds', @DurationSeconds);
  DefineTemporalGetter(R, Prototype, 'milliseconds', @DurationMilliseconds);
  DefineTemporalGetter(R, Prototype, 'microseconds', @DurationMicroseconds);
  DefineTemporalGetter(R, Prototype, 'nanoseconds', @DurationNanoseconds);
  DefineTemporalGetter(R, Prototype, 'sign', @DurationSign);
  DefineTemporalGetter(R, Prototype, 'blank', @DurationBlank);
  DefineTemporalMethod(R, Prototype, 'with', @DurationWith, 1);
  DefineTemporalMethod(R, Prototype, 'negated', @DurationNegated, 0);
  DefineTemporalMethod(R, Prototype, 'abs', @DurationAbs, 0);
  DefineTemporalMethod(R, Prototype, 'add', @DurationAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @DurationSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'round', @DurationRound, 1);
  DefineTemporalMethod(R, Prototype, 'total', @DurationTotal, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @DurationToString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @DurationToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @DurationLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineToStringTag(R, Prototype, 'Temporal.Duration');
end;

end.
