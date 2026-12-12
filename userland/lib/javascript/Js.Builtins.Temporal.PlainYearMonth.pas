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
  Temporal.PlainYearMonth: a month of a calendar year.
}
unit Js.Builtins.Temporal.PlainYearMonth;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalPlainYearMonth(R: TJsRealm; Temporal: TJsObject);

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
  Js.Builtins.Temporal.DateProperties,
  Js.Builtins.Temporal.LocaleFormat;

function PlainYearMonthConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Year, Month, Day: Int64;
  CalendarValue, DayValue: TJsValue;
  Calendar: string;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.PlainYearMonth must be called with new');
  Year := ClampToInt64(ToIntegerWithTruncation(R, Arg(Args, ArgCount, 0), 'year'));
  Month := ClampToInt64(ToIntegerWithTruncation(R, Arg(Args, ArgCount, 1), 'month'));
  CalendarValue := Arg(Args, ArgCount, 2);
  if CalendarValue = JsUndefined then
    Calendar := IsoCalendarName
  else
    Calendar := CanonicalizeCalendar(RequireText(R, CalendarValue, 'calendar'));
  DayValue := Arg(Args, ArgCount, 3);
  if DayValue = JsUndefined then
    Day := 1
  else
    Day := ClampToInt64(ToIntegerWithTruncation(R, DayValue, 'referenceISODay'));
  if not IsValidISODate(Year, Month, Day) then
    ThrowRangeError('The date is not valid');
  Result := CreatePlainYearMonth(R, MakeIsoDate(Year, Month, Day), Calendar, NewTarget);
end;

function PlainYearMonthFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Value: TDateValue;
begin
  Value := ToTemporalYearMonth(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  Result := CreatePlainYearMonth(R, Value.Date, Value.Calendar);
end;

function PlainYearMonthCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  One, Two: TDateValue;
begin
  One := ToTemporalYearMonth(R, Arg(Args, ArgCount, 0), JsUndefined);
  Two := ToTemporalYearMonth(R, Arg(Args, ArgCount, 1), JsUndefined);
  Result := JsInteger(CompareISODate(One.Date, Two.Date));
end;

function PlainYearMonthWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  Bag: TJsObject;
  Fields, Partial: TCalendarFields;
  Overflow: TOverflow;
  Calendar: string;
begin
  YearMonth := ThisPlainYearMonth(This, 'with');
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Calendar := YearMonth.Calendar;
  Fields := ISODateToFields(Calendar, YearMonth.Date, ftYearMonth);
  Partial := PrepareCalendarFields(R, Calendar, Bag, cnYearMonth, ncNone, rfPartial);
  Fields := CalendarMergeFields(Calendar, Fields, Partial);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainYearMonth(R, CalendarYearMonthFromFields(Calendar, Fields, Overflow), Calendar);
end;

{ The first day of the year-month in its calendar. }
function FirstDayOf(const YearMonth: TTemporalPlainYearMonth): TIsoDate;
var
  Fields: TCalendarFields;
begin
  Fields := ISODateToFields(YearMonth.Calendar, YearMonth.Date, ftYearMonth);
  Fields.Day := 1;
  Include(Fields.Present, ckDay);
  Result := CalendarDateFromFields(YearMonth.Calendar, Fields, ofConstrain);
end;

function FirstDayOfDate(const Calendar: string; const Date: TIsoDate): TIsoDate;
var
  Fields: TCalendarFields;
begin
  Fields := ISODateToFields(Calendar, Date, ftYearMonth);
  Fields.Day := 1;
  Include(Fields.Present, ckDay);
  Result := CalendarDateFromFields(Calendar, Fields, ofConstrain);
end;

function AddDurationToYearMonth(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Subtract: Boolean; const Method: string): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  Duration: TDurationFields;
  Internal: TInternalDuration;
  Overflow: TOverflow;
  Date, Added: TIsoDate;
  Fields: TCalendarFields;
begin
  YearMonth := ThisPlainYearMonth(This, Method);
  Duration := ToTemporalDuration(R, Arg(Args, ArgCount, 0));
  if Subtract then
    Duration := NegateDurationFields(Duration);
  Internal := ToInternalDurationRecord(Duration);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  if (Internal.Date.Weeks <> 0) or (Internal.Date.Days <> 0) or not WideIsZero(Internal.Time) then
    ThrowRangeError('Only years and months can be added to a Temporal.PlainYearMonth');
  Date := FirstDayOf(YearMonth);
  Added := CalendarDateAdd(YearMonth.Calendar, Date, Internal.Date, Overflow);
  Fields := ISODateToFields(YearMonth.Calendar, Added, ftYearMonth);
  Result := CreatePlainYearMonth(R, CalendarYearMonthFromFields(YearMonth.Calendar, Fields, Overflow),
    YearMonth.Calendar);
end;

function PlainYearMonthAdd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToYearMonth(R, This, Args, ArgCount, False, 'add');
end;

function PlainYearMonthSubtract(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := AddDurationToYearMonth(R, This, Args, ArgCount, True, 'subtract');
end;

function DifferenceTemporalPlainYearMonth(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Operation: TDifferenceOperation; const Method: string): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  Other: TDateValue;
  Settings: TDifferenceSettings;
  ThisDate, OtherDate: TIsoDate;
  Duration: TInternalDuration;
  Origin, Destination: TIsoDateTime;
  Fields: TDurationFields;
begin
  YearMonth := ThisPlainYearMonth(This, Method);
  Other := ToTemporalYearMonth(R, Arg(Args, ArgCount, 0), JsUndefined);
  if not CalendarEquals(YearMonth.Calendar, Other.Calendar) then
    ThrowRangeError('Cannot compute the difference of months in the calendars ' + YearMonth.Calendar + ' and ' +
      Other.Calendar);
  Settings := GetDifferenceSettings(R, Operation, GetOptionsObject(R, Arg(Args, ArgCount, 1)), ugDate,
    [tuWeek, tuDay], tuMonth, tuYear);
  if CompareISODate(YearMonth.Date, Other.Date) = 0 then
    Exit(CreateDuration(R, ZeroDurationFields));
  ThisDate := FirstDayOf(YearMonth);
  OtherDate := FirstDayOfDate(YearMonth.Calendar, Other.Date);
  Duration := CombineDateAndTimeDuration(AdjustDateDurationRecord(CalendarDateUntil(YearMonth.Calendar, ThisDate,
    OtherDate, Settings.LargestUnit), 0, 0), WideInteger(0));
  if (Settings.SmallestUnit <> tuMonth) or (Settings.RoundingIncrement <> 1) then
  begin
    Origin := MakeDateTime(ThisDate, MidnightTime);
    Destination := MakeDateTime(OtherDate, MidnightTime);
    Duration := RoundRelativeDuration(Duration, GetUTCEpochNanoseconds(Origin), GetUTCEpochNanoseconds(Destination),
      PlainOrigin(Origin, YearMonth.Calendar), Settings.LargestUnit, Settings.RoundingIncrement,
      Settings.SmallestUnit, Settings.RoundingMode);
  end;
  Fields := TemporalDurationFromInternal(Duration, tuDay);
  if Operation = doSince then
    Fields := NegateDurationFields(Fields);
  Result := CreateDuration(R, Fields);
end;

function PlainYearMonthUntil(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainYearMonth(R, This, Args, ArgCount, doUntil, 'until');
end;

function PlainYearMonthSince(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := DifferenceTemporalPlainYearMonth(R, This, Args, ArgCount, doSince, 'since');
end;

function PlainYearMonthEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  Other: TDateValue;
begin
  YearMonth := ThisPlainYearMonth(This, 'equals');
  Other := ToTemporalYearMonth(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean((CompareISODate(YearMonth.Date, Other.Date) = 0) and
    CalendarEquals(YearMonth.Calendar, Other.Calendar));
end;

function TemporalYearMonthToString(const YearMonth: TTemporalPlainYearMonth; ShowCalendar: TShowCalendar): string;
begin
  Result := ISOYearString(YearMonth.Date.Year) + '-' + ZeroPadded(YearMonth.Date.Month, 2);
  if (ShowCalendar in [scAlways, scCritical]) or (YearMonth.Calendar <> IsoCalendarName) then
    Result := Result + '-' + ZeroPadded(YearMonth.Date.Day, 2);
  Result := Result + FormatCalendarAnnotation(YearMonth.Calendar, ShowCalendar);
end;

function PlainYearMonthToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  ShowCalendar: TShowCalendar;
begin
  YearMonth := ThisPlainYearMonth(This, 'toString');
  ShowCalendar := GetTemporalShowCalendarNameOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 0)));
  Result := TextValue(R, TemporalYearMonthToString(YearMonth, ShowCalendar));
end;

function PlainYearMonthToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TemporalYearMonthToString(ThisPlainYearMonth(This, 'toJSON'), scAuto));
end;

function PlainYearMonthToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisPlainYearMonth(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

function PlainYearMonthToPlainDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  YearMonth: TTemporalPlainYearMonth;
  Item: TJsValue;
  Fields, Input: TCalendarFields;
begin
  YearMonth := ThisPlainYearMonth(This, 'toPlainDate');
  Item := Arg(Args, ArgCount, 0);
  if not JsIsObject(Item) then
    ThrowTypeError('toPlainDate() needs an object with a day');
  Fields := ISODateToFields(YearMonth.Calendar, YearMonth.Date, ftYearMonth);
  Input := PrepareCalendarFields(R, YearMonth.Calendar, JsAsObject(Item), cnDay, ncNone, rfNone);
  Fields := CalendarMergeFields(YearMonth.Calendar, Fields, Input);
  Result := CreatePlainDate(R, CalendarDateFromFields(YearMonth.Calendar, Fields, ofConstrain), YearMonth.Calendar);
end;

procedure InstallTemporalPlainYearMonth(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalPlainYearMonthPrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'PlainYearMonth', @PlainYearMonthConstructor, 2,
    Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @PlainYearMonthFrom, 1);
  DefineTemporalMethod(R, Constructor_, 'compare', @PlainYearMonthCompare, 2);
  DefineCalendarProperties(R, Prototype, dcPlainYearMonth, YearMonthProperties);
  DefineTemporalMethod(R, Prototype, 'with', @PlainYearMonthWith, 1);
  DefineTemporalMethod(R, Prototype, 'add', @PlainYearMonthAdd, 1);
  DefineTemporalMethod(R, Prototype, 'subtract', @PlainYearMonthSubtract, 1);
  DefineTemporalMethod(R, Prototype, 'until', @PlainYearMonthUntil, 1);
  DefineTemporalMethod(R, Prototype, 'since', @PlainYearMonthSince, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @PlainYearMonthEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @PlainYearMonthToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @PlainYearMonthToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @PlainYearMonthToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainDate', @PlainYearMonthToPlainDate, 1);
  DefineToStringTag(R, Prototype, 'Temporal.PlainYearMonth');
end;

end.
