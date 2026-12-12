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
  Temporal.PlainDate: a calendar date without a time or time zone.
}
unit Js.Builtins.Temporal.PlainDate;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalPlainDate(R: TJsRealm; Temporal: TJsObject);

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
  Js.Builtins.Temporal.DateProperties,
  Js.Builtins.Temporal.LocaleFormat;

function DateArgument(R: TJsRealm; Args: PJsValueArray; ArgCount, Index: Integer; const Name: string): Int64;
begin
  Result := ClampToInt64(ToIntegerWithTruncation(R, Arg(Args, ArgCount, Index), Name));
end;

{ The optional calendar argument of the constructors. }
function CalendarArgument(R: TJsRealm; Value: TJsValue): string;
begin
  if Value = JsUndefined then
    Exit(IsoCalendarName);
  Result := CanonicalizeCalendar(RequireText(R, Value, 'calendar'));
end;

function PlainDateConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Year, Month, Day: Int64;
  Calendar: string;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.PlainDate must be called with new');
  Year := DateArgument(R, Args, ArgCount, 0, 'year');
  Month := DateArgument(R, Args, ArgCount, 1, 'month');
  Day := DateArgument(R, Args, ArgCount, 2, 'day');
  Calendar := CalendarArgument(R, Arg(Args, ArgCount, 3));
  if not IsValidISODate(Year, Month, Day) then
    ThrowRangeError('The date is not valid');
  Result := CreatePlainDate(R, MakeIsoDate(Year, Month, Day), Calendar, NewTarget);
end;

function PlainDateFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Value: TDateValue;
begin
  Value := ToTemporalDate(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  Result := CreatePlainDate(R, Value.Date, Value.Calendar);
end;

function PlainDateCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TDateValue;
begin
  One := ToTemporalDate(R, Arg(Args, ArgCount, 0), JsUndefined);
  Two := ToTemporalDate(R, Arg(Args, ArgCount, 1), JsUndefined);
  Result := JsInteger(CompareISODate(One.Date, Two.Date));
end;

function PlainDateWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Bag: TJsObject;
  Fields, Partial: TCalendarFields;
  Overflow: TOverflow;
  Calendar: string;
begin
  PlainDate := ThisPlainDate(This, 'with');
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Calendar := PlainDate.Calendar;
  Fields := ISODateToFields(Calendar, PlainDate.Date, ftDate);
  Partial := PrepareCalendarFields(R, Calendar, Bag, cnDate, ncNone, rfPartial);
  Fields := CalendarMergeFields(Calendar, Fields, Partial);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainDate(R, CalendarDateFromFields(Calendar, Fields, Overflow), Calendar);
end;

function PlainDateWithCalendar(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Calendar: string;
begin
  PlainDate := ThisPlainDate(This, 'withCalendar');
  Calendar := ToTemporalCalendarIdentifier(R, Arg(Args, ArgCount, 0));
  Result := CreatePlainDate(R, PlainDate.Date, Calendar);
end;

function AddDurationToDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Duration: TDurationFields;
  DateDuration_: TDateDuration;
  Overflow: TOverflow;
begin
  PlainDate := ThisPlainDate(This, Method);
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  DateDuration_ := ToDateDurationRecordWithoutTime(Duration);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainDate(R, CalendarDateAdd(PlainDate.Calendar, PlainDate.Date, DateDuration_, Overflow),
    PlainDate.Calendar);
end;

function PlainDateAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToDate(R, This, Args, ArgCount, False, 'add');
end;

function PlainDateSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToDate(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalPlainDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Other: TDateValue;
  Settings: TDifferenceSettings;
  Duration: TInternalDuration;
  Origin, Destination: TIsoDateTime;
  Fields: TDurationFields;
begin
  PlainDate := ThisPlainDate(This, Method);
  Other := ToTemporalDate(R, Arg(Args, ArgCount, 0), JsUndefined);
  if not CalendarEquals(PlainDate.Calendar, Other.Calendar) then
    ThrowRangeError('Cannot compute the difference of dates in the calendars ' + PlainDate.Calendar + ' and ' +
      Other.Calendar);
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugDate, [], tuDay,
    tuDay);
  if CompareISODate(PlainDate.Date, Other.Date) = 0 then
    Exit(CreateDuration(R, ZeroDurationFields));
  Duration := CombineDateAndTimeDuration(CalendarDateUntil(PlainDate.Calendar, PlainDate.Date, Other.Date,
    Settings.LargestUnit), WideInteger(0));
  if (Settings.SmallestUnit <> tuDay) or (Settings.RoundingIncrement <> 1) then
  begin
    Origin := MakeDateTime(PlainDate.Date, MidnightTime);
    Destination := MakeDateTime(Other.Date, MidnightTime);
    Duration := RoundRelativeDuration(Duration, GetUTCEpochNanoseconds(Origin), GetUTCEpochNanoseconds(Destination),
      PlainOrigin(Origin, PlainDate.Calendar), Settings.LargestUnit, Settings.RoundingIncrement,
      Settings.SmallestUnit, Settings.RoundingMode);
  end;
  Fields := TemporalDurationFromInternal(Duration, tuDay);
  if Operation = doSince then
    Fields := NegateDurationFields(Fields);
  Result := CreateDuration(R, Fields);
end;

function PlainDateUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainDate(R, This, Args, ArgCount, doUntil, 'until');
end;

function PlainDateSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainDate(R, This, Args, ArgCount, doSince, 'since');
end;

function PlainDateEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Other: TDateValue;
begin
  PlainDate := ThisPlainDate(This, 'equals');
  Other := ToTemporalDate(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean((CompareISODate(PlainDate.Date, Other.Date) = 0) and
    CalendarEquals(PlainDate.Calendar, Other.Calendar));
end;

function TemporalDateToString(const PlainDate: TTemporalPlainDate; ShowCalendar: TShowCalendar): string;
begin
  Result := ISODateToString(PlainDate.Date) + FormatCalendarAnnotation(PlainDate.Calendar, ShowCalendar);
end;

function PlainDateToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  ShowCalendar: TShowCalendar;
begin
  PlainDate := ThisPlainDate(This, 'toString');
  ShowCalendar := GetTemporalShowCalendarNameOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 0)));
  Result := TextValue(R, TemporalDateToString(PlainDate, ShowCalendar));
end;

function PlainDateToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TemporalDateToString(ThisPlainDate(This, 'toJSON'), scAuto));
end;

function PlainDateToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisPlainDate(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

function PlainDateToPlainDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Time: TTimeRecord;
begin
  PlainDate := ThisPlainDate(This, 'toPlainDateTime');
  Time := ToTimeRecordOrMidnight(R, Arg(Args, ArgCount, 0));
  Result := CreatePlainDateTime(R, MakeDateTime(PlainDate.Date, Time), PlainDate.Calendar);
end;

function PlainDateToZonedDateTime(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Item, ZoneLike, TimeLike: TJsValue;
  TimeZone: TTimeZone;
  Time: TTimeRecord;
  Epoch: TTemporalInteger;
begin
  PlainDate := ThisPlainDate(This, 'toZonedDateTime');
  Item := Arg(Args, ArgCount, 0);
  TimeLike := JsUndefined;
  if JsIsObject(Item) then
  begin
    ZoneLike := GetField(R, JsAsObject(Item), 'timeZone');
    if ZoneLike = JsUndefined then
      TimeZone := ToTemporalTimeZoneIdentifier(R, Item)
    else
    begin
      TimeZone := ToTemporalTimeZoneIdentifier(R, ZoneLike);
      TimeLike := GetField(R, JsAsObject(Item), 'plainTime');
    end;
  end
  else
    TimeZone := ToTemporalTimeZoneIdentifier(R, Item);
  if TimeLike = JsUndefined then
    Epoch := GetStartOfDay(TimeZone, PlainDate.Date)
  else
  begin
    Time := ToTemporalTime(R, TimeLike, JsUndefined);
    Epoch := GetEpochNanosecondsFor(TimeZone, MakeDateTime(PlainDate.Date, Time), dbCompatible);
  end;
  Result := CreateZonedDateTime(R, Epoch, TimeZone, PlainDate.Calendar);
end;

function PlainDateToPlainYearMonth(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Fields: TCalendarFields;
begin
  PlainDate := ThisPlainDate(This, 'toPlainYearMonth');
  Fields := ISODateToFields(PlainDate.Calendar, PlainDate.Date, ftDate);
  Result := CreatePlainYearMonth(R, CalendarYearMonthFromFields(PlainDate.Calendar, Fields, ofConstrain),
    PlainDate.Calendar);
end;

function PlainDateToPlainMonthDay(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  PlainDate: TTemporalPlainDate;
  Fields: TCalendarFields;
begin
  PlainDate := ThisPlainDate(This, 'toPlainMonthDay');
  Fields := ISODateToFields(PlainDate.Calendar, PlainDate.Date, ftDate);
  Result := CreatePlainMonthDay(R, CalendarMonthDayFromFields(PlainDate.Calendar, Fields, ofConstrain),
    PlainDate.Calendar);
end;

procedure InstallTemporalPlainDate(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalPlainDatePrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'PlainDate', @PlainDateConstructor, 3, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @PlainDateFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @PlainDateCompare, 2);
  DefineCalendarProperties(R, Prototype, dcPlainDate, AllCalendarProperties);
  DefineTemporalMethod(R, Prototype, 'with', @PlainDateWith, 1);
  DefineTemporalMethod(R, Prototype, 'withCalendar', @PlainDateWithCalendar, 1);
  DefineTemporalMethod(R, Prototype, 'add', @PlainDateAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @PlainDateSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @PlainDateUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @PlainDateSince, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @PlainDateEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @PlainDateToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @PlainDateToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @PlainDateToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainDateTime', @PlainDateToPlainDateTime, 0);
  DefineTemporalMethod(R, Prototype, 'toZonedDateTime', @PlainDateToZonedDateTime, 1);
  DefineTemporalMethod(R, Prototype, 'toPlainYearMonth', @PlainDateToPlainYearMonth, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainMonthDay', @PlainDateToPlainMonthDay, 0);
  DefineToStringTag(R, Prototype, 'Temporal.PlainDate');
end;

end.
