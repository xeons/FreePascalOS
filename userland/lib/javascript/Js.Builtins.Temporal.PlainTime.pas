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
  Temporal.PlainTime: a wall-clock time without a date or time zone.
}
unit Js.Builtins.Temporal.PlainTime;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalPlainTime(R: TJsRealm; Temporal: TJsObject);

implementation

uses
  Js.Values,
  Js.Operations,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions,
  Js.Builtins.Temporal.LocaleFormat;

function TimeArgument(R: TJsRealm; Args: PJsValueArray; ArgCount, Index: Integer; const Name: string): Int64;
var
  Value: TJsValue;
begin
  Value := Arg(Args, ArgCount, Index);
  if Value = JsUndefined then
    Exit(0);
  Result := ClampToInt64(ToIntegerWithTruncation(R, Value, Name));
end;

function PlainTimeConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.PlainTime must be called with new');
  Hour := TimeArgument(R, Args, ArgCount, 0, 'hour');
  Minute := TimeArgument(R, Args, ArgCount, 1, 'minute');
  Second := TimeArgument(R, Args, ArgCount, 2, 'second');
  Millisecond := TimeArgument(R, Args, ArgCount, 3, 'millisecond');
  Microsecond := TimeArgument(R, Args, ArgCount, 4, 'microsecond');
  Nanosecond := TimeArgument(R, Args, ArgCount, 5, 'nanosecond');
  Result := CreatePlainTime(R, CreateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond), NewTarget);
end;

function PlainTimeFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreatePlainTime(R, ToTemporalTime(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1)));
end;

function PlainTimeCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TTimeRecord;
begin
  One := ToTemporalTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Two := ToTemporalTime(R, Arg(Args, ArgCount, 1), JsUndefined);
  Result := JsInteger(CompareTime(One, Two));
end;

function PlainTimeField(const This: TJsValue; Index: Integer; const Name: string): TJsValue;
var
  Time: TTimeRecord;
begin
  Time := ThisPlainTime(This, Name).Time;
  case Index of
    0: Result := JsInteger(Time.Hour);
    1: Result := JsInteger(Time.Minute);
    2: Result := JsInteger(Time.Second);
    3: Result := JsInteger(Time.Millisecond);
    4: Result := JsInteger(Time.Microsecond);
  else
    Result := JsInteger(Time.Nanosecond);
  end;
end;

function PlainTimeHour(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 0, 'hour');
end;

function PlainTimeMinute(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 1, 'minute');
end;

function PlainTimeSecond(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 2, 'second');
end;

function PlainTimeMillisecond(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 3, 'millisecond');
end;

function PlainTimeMicrosecond(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 4, 'microsecond');
end;

function PlainTimeNanosecond(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := PlainTimeField(This, 5, 'nanosecond');
end;

function PlainTimeWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Time: TTimeRecord;
  Bag: TJsObject;
  Partial: TPartialTime;
  Values: array[0..5] of Int64;
  Index: Integer;
  Overflow: TOverflow;
begin
  Time := ThisPlainTime(This, 'with').Time;
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Partial := ToTemporalTimeRecord(R, Bag, True);
  Values[0] := Time.Hour;
  Values[1] := Time.Minute;
  Values[2] := Time.Second;
  Values[3] := Time.Millisecond;
  Values[4] := Time.Microsecond;
  Values[5] := Time.Nanosecond;
  for Index := 0 to 5 do
    if Index in Partial.Present then
      Values[Index] := Partial.Values[Index];
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainTime(R, RegulateTime(Values[0], Values[1], Values[2], Values[3], Values[4], Values[5],
    Overflow));
end;

function AddDurationToTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  Time: TTimeRecord;
  Duration: TDurationFields;
  Internal: TInternalDuration;
begin
  Time := ThisPlainTime(This, Method).Time;
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  Internal := ToInternalDurationRecordWith24HourDays(Duration);
  Time := AddTime(Time, Internal.Time);
  Time.Days := 0;
  Result := CreatePlainTime(R, Time);
end;

function PlainTimeAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToTime(R, This, Args, ArgCount, False, 'add');
end;

function PlainTimeSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToTime(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalPlainTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  Time, Other: TTimeRecord;
  Settings: TDifferenceSettings;
  Difference: TTemporalInteger;
  Duration: TDurationFields;
begin
  Time := ThisPlainTime(This, Method).Time;
  Other := ToTemporalTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugTime, [],
    tuNanosecond, tuHour);
  Difference := RoundTimeDuration(DifferenceTime(Time, Other), Settings.RoundingIncrement, Settings.SmallestUnit,
    Settings.RoundingMode);
  Duration := TemporalDurationFromInternal(CombineDateAndTimeDuration(DateDuration(0, 0, 0, 0), Difference),
    Settings.LargestUnit);
  if Operation = doSince then
    Duration := NegateDurationFields(Duration);
  Result := CreateDuration(R, Duration);
end;

function PlainTimeUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainTime(R, This, Args, ArgCount, doUntil, 'until');
end;

function PlainTimeSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainTime(R, This, Args, ArgCount, doSince, 'since');
end;

function PlainTimeRound(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Time: TTimeRecord;
  RoundTo: TRoundTo;
  Increment, Maximum: Int64;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
begin
  Time := ThisPlainTime(This, 'round').Time;
  RoundTo := GetRoundToOptions(R, Arg(Args, ArgCount, 0));
  Increment := GetRoundingIncrementOption(R, RoundTo.Options);
  Mode := GetRoundingModeOption(R, RoundTo.Options, rmHalfExpand);
  Smallest := GetRoundToUnit(R, RoundTo, 'smallestUnit', True);
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  MaximumIncrementOf(Smallest.Value, Maximum);
  ValidateTemporalRoundingIncrement(Increment, Maximum, False);
  Time := RoundTime(Time, Increment, Smallest.Value, Mode);
  Time.Days := 0;
  Result := CreatePlainTime(R, Time);
end;

function PlainTimeEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Time, Other: TTimeRecord;
begin
  Time := ThisPlainTime(This, 'equals').Time;
  Other := ToTemporalTime(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean(CompareTime(Time, Other) = 0);
end;

function PlainTimeToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Time: TTimeRecord;
  Options: TJsObject;
  Digits: Integer;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  Precision: TSecondsPrecision;
begin
  Time := ThisPlainTime(This, 'toString').Time;
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 0));
  Digits := GetTemporalFractionalSecondDigitsOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  if (Smallest.Kind = ukUnit) and (Smallest.Value = tuHour) then
    ThrowRangeError('smallestUnit must be a unit smaller than hour');
  Precision := ToSecondsStringPrecisionRecord(Smallest, Digits);
  Time := RoundTime(Time, Precision.Increment, Precision.AUnit, Mode);
  Result := TextValue(R, TimeRecordToString(Time, Precision.Precision));
end;

function PlainTimeToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TimeRecordToString(ThisPlainTime(This, 'toJSON').Time, PrecisionAuto));
end;

function PlainTimeToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisPlainTime(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

procedure InstallTemporalPlainTime(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalPlainTimePrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'PlainTime', @PlainTimeConstructor, 0, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @PlainTimeFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @PlainTimeCompare, 2);
  DefineTemporalGetter(R, Prototype, 'hour', @PlainTimeHour);
  DefineTemporalGetter(R, Prototype, 'minute', @PlainTimeMinute);
  DefineTemporalGetter(R, Prototype, 'second', @PlainTimeSecond);
  DefineTemporalGetter(R, Prototype, 'millisecond', @PlainTimeMillisecond);
  DefineTemporalGetter(R, Prototype, 'microsecond', @PlainTimeMicrosecond);
  DefineTemporalGetter(R, Prototype, 'nanosecond', @PlainTimeNanosecond);
  DefineTemporalMethod(R, Prototype, 'with', @PlainTimeWith, 1);
  DefineTemporalMethod(R, Prototype, 'add', @PlainTimeAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @PlainTimeSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @PlainTimeUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @PlainTimeSince, 1);
  DefineTemporalMethod(R, Prototype, 'round', @PlainTimeRound, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @PlainTimeEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @PlainTimeToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @PlainTimeToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @PlainTimeToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineToStringTag(R, Prototype, 'Temporal.PlainTime');
end;

end.
