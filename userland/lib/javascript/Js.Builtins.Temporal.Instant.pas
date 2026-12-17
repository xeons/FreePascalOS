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
  Temporal.Instant: an exact time, nanoseconds since the epoch.
}
unit Js.Builtins.Temporal.Instant;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.TimeZones;

procedure InstallTemporalInstant(R: TJsRealm; Temporal: TJsObject);

{ TemporalInstantToString. }
function TemporalInstantToString(const EpochNanoseconds: TTemporalInteger; HasTimeZone: Boolean;
  const TimeZone: TTimeZone; Precision: Integer): string;

implementation

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Conversions,
  Js.Operations,
  Js.Builtins.BigInt,
  Js.Builtins.Date,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions,
  Js.Builtins.Temporal.LocaleFormat;

function TemporalInstantToString(const EpochNanoseconds: TTemporalInteger; HasTimeZone: Boolean;
  const TimeZone: TTimeZone; Precision: Integer): string;
var
  OutputZone: TTimeZone;
begin
  if HasTimeZone then
    OutputZone := TimeZone
  else
    OutputZone := UTCTimeZone;
  Result := ISODateTimeToString(GetISODateTimeFor(OutputZone, EpochNanoseconds), IsoCalendarName, Precision,
    scNever);
  if HasTimeZone then
    Result := Result + FormatDateTimeUTCOffsetRounded(GetOffsetNanosecondsFor(OutputZone, EpochNanoseconds))
  else
    Result := Result + 'Z';
end;

function ToEpochNanosecondsBigInt(R: TJsRealm; Value: TJsValue): TTemporalInteger;
var
  Big: TJsValue;
begin
  Big := ToBigIntValue(R, Value);
  CheckPending(Big);
  if not WideFromBigInt(Big, Result) then
    ThrowRangeError('The epoch nanoseconds are outside the range Temporal supports');
  CheckEpochNanoseconds(Result);
end;

function InstantConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Epoch: TTemporalInteger;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.Instant must be called with new');
  Epoch := ToEpochNanosecondsBigInt(R, Arg(Args, ArgCount, 0));
  Result := CreateInstant(R, Epoch, NewTarget);
end;

function InstantFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateInstant(R, ToTemporalInstant(R, Arg(Args, ArgCount, 0)));
end;

function InstantFromEpochMilliseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Milliseconds: Double;
begin
  Milliseconds := ToNumberValue(R, Arg(Args, ArgCount, 0));
  if IsNan(Milliseconds) or IsInfinite(Milliseconds) or (Int(Milliseconds) <> Milliseconds) then
    ThrowRangeError('The epoch milliseconds must be an integer');
  if Abs(Milliseconds) > 8.64e15 then
    ThrowRangeError('The epoch milliseconds are outside the range Temporal supports');
  Result := CreateInstant(R, WideFromDouble(Milliseconds) * 1000000);
end;

function InstantFromEpochNanoseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateInstant(R, ToEpochNanosecondsBigInt(R, Arg(Args, ArgCount, 0)));
end;

function InstantCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TTemporalInteger;
begin
  One := ToTemporalInstant(R, Arg(Args, ArgCount, 0));
  Two := ToTemporalInstant(R, Arg(Args, ArgCount, 1));
  Result := JsInteger(WideCompare(One, Two));
end;

function InstantEpochMilliseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := NumberValue(EpochMillisecondsOf(ThisInstant(This, 'epochMilliseconds').EpochNanoseconds));
end;

function InstantEpochNanoseconds(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := BigIntFromWide(R, ThisInstant(This, 'epochNanoseconds').EpochNanoseconds);
end;

function AddDurationToInstant(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  Instant: TTemporalInstant;
  Duration: TDurationFields;
  Internal: TInternalDuration;
begin
  Instant := ThisInstant(This, Method);
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  if IsDateUnit(DefaultTemporalLargestUnit(Duration)) then
    ThrowRangeError('Temporal.Instant cannot add years, months, weeks or days; use Temporal.ZonedDateTime');
  Internal := ToInternalDurationRecordWith24HourDays(Duration);
  Result := CreateInstant(R, AddInstant(Instant.EpochNanoseconds, Internal.Time));
end;

function InstantAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToInstant(R, This, Args, ArgCount, False, 'add');
end;

function InstantSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToInstant(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalInstant(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  Instant: TTemporalInstant;
  Other: TTemporalInteger;
  Settings: TDifferenceSettings;
  Duration: TDurationFields;
begin
  Instant := ThisInstant(This, Method);
  Other := ToTemporalInstant(R, Arg(Args, ArgCount, 0));
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugTime, [],
    tuNanosecond, tuSecond);
  Duration := TemporalDurationFromInternal(DifferenceEpochNanoseconds(Instant.EpochNanoseconds, Other,
    Settings.RoundingIncrement, Settings.SmallestUnit, Settings.RoundingMode), Settings.LargestUnit);
  if Operation = doSince then
    Duration := NegateDurationFields(Duration);
  Result := CreateDuration(R, Duration);
end;

function InstantUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalInstant(R, This, Args, ArgCount, doUntil, 'until');
end;

function InstantSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalInstant(R, This, Args, ArgCount, doSince, 'since');
end;

function InstantRound(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
const
  MaximumIncrements: array[TTemporalUnit] of Int64 = (0, 0, 0, 0, 24, 1440, 86400, 86400000, 86400000000,
    86400000000000);
var
  Instant: TTemporalInstant;
  RoundTo: TRoundTo;
  Increment: Int64;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
begin
  Instant := ThisInstant(This, 'round');
  RoundTo := GetRoundToOptions(R, Arg(Args, ArgCount, 0));
  Increment := GetRoundingIncrementOption(R, RoundTo.Options);
  Mode := GetRoundingModeOption(R, RoundTo.Options, rmHalfExpand);
  Smallest := GetRoundToUnit(R, RoundTo, 'smallestUnit', True);
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  ValidateTemporalRoundingIncrement(Increment, MaximumIncrements[Smallest.Value], True);
  Result := CreateInstant(R, RoundTemporalInstant(Instant.EpochNanoseconds, Increment, Smallest.Value, Mode));
end;

function InstantEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Instant: TTemporalInstant;
  Other: TTemporalInteger;
begin
  Instant := ThisInstant(This, 'equals');
  Other := ToTemporalInstant(R, Arg(Args, ArgCount, 0));
  Result := JsBoolean(Instant.EpochNanoseconds = Other);
end;

function InstantToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Instant: TTemporalInstant;
  Options: TJsObject;
  Digits: Integer;
  Mode: TRoundingMode;
  Smallest: TUnitChoice;
  ZoneValue: TJsValue;
  HasTimeZone: Boolean;
  TimeZone: TTimeZone;
  Precision: TSecondsPrecision;
  Rounded: TTemporalInteger;
begin
  Instant := ThisInstant(This, 'toString');
  Options := GetOptionsObject(R, Arg(Args, ArgCount, 0));
  Digits := GetTemporalFractionalSecondDigitsOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ZoneValue := JsUndefined;
  if Options <> nil then
    ZoneValue := GetField(R, Options, 'timeZone');
  ValidateTemporalUnitValue(Smallest, ugTime, False);
  if (Smallest.Kind = ukUnit) and (Smallest.Value = tuHour) then
    ThrowRangeError('smallestUnit must be a unit smaller than hour');
  HasTimeZone := ZoneValue <> JsUndefined;
  if HasTimeZone then
    TimeZone := ToTemporalTimeZoneIdentifier(R, ZoneValue);
  Precision := ToSecondsStringPrecisionRecord(Smallest, Digits);
  Rounded := RoundTemporalInstant(Instant.EpochNanoseconds, Precision.Increment, Precision.AUnit, Mode);
  CheckEpochNanoseconds(Rounded);
  Result := TextValue(R, TemporalInstantToString(Rounded, HasTimeZone, TimeZone, Precision.Precision));
end;

function InstantToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Instant: TTemporalInstant;
  TimeZone: TTimeZone;
begin
  Instant := ThisInstant(This, 'toJSON');
  TimeZone := UTCTimeZone;
  Result := TextValue(R, TemporalInstantToString(Instant.EpochNanoseconds, False, TimeZone, PrecisionAuto));
end;

function InstantToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisInstant(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

function InstantToZonedDateTimeISO(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Instant: TTemporalInstant;
  TimeZone: TTimeZone;
begin
  Instant := ThisInstant(This, 'toZonedDateTimeISO');
  TimeZone := ToTemporalTimeZoneIdentifier(R, Arg(Args, ArgCount, 0));
  Result := CreateZonedDateTime(R, Instant.EpochNanoseconds, TimeZone, IsoCalendarName);
end;

{ Date.prototype.toTemporalInstant }
function DateToTemporalInstant(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Milliseconds: Double;
begin
  if not DateTimeOf(This, Milliseconds) then
    ThrowTypeError('Date.prototype.toTemporalInstant needs a Date');
  if IsNan(Milliseconds) then
    ThrowRangeError('Invalid time value');
  Result := CreateInstant(R, WideFromDouble(Milliseconds) * 1000000);
end;

procedure InstallTemporalInstant(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalInstantPrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'Instant', @InstantConstructor, 1, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @InstantFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'fromEpochMilliseconds', @InstantFromEpochMilliseconds, 1);
  DefineTemporalMethod(R, Constructor_, 'fromEpochNanoseconds', @InstantFromEpochNanoseconds, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @InstantCompare, 2);
  DefineTemporalGetter(R, Prototype, 'epochMilliseconds', @InstantEpochMilliseconds);
  DefineTemporalGetter(R, Prototype, 'epochNanoseconds', @InstantEpochNanoseconds);
  DefineTemporalMethod(R, Prototype, 'add', @InstantAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @InstantSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @InstantUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @InstantSince, 1);
  DefineTemporalMethod(R, Prototype, 'round', @InstantRound, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @InstantEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @InstantToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @InstantToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @InstantToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'toZonedDateTimeISO', @InstantToZonedDateTimeISO, 1);
  DefineToStringTag(R, Prototype, 'Temporal.Instant');
  DefineTemporalMethod(R, R.Intrinsics[inDatePrototype], 'toTemporalInstant', @DateToTemporalInstant, 0);
end;

end.
