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
  Temporal.PlainMonthDay: a day of a calendar month, in no particular
  year.
}
unit Js.Builtins.Temporal.PlainMonthDay;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalPlainMonthDay(R: TJsRealm; Temporal: TJsObject);

implementation

uses
  Js.Values,
  Js.Operations,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Options,
  Js.Builtins.Temporal.Conversions,
  Js.Builtins.Temporal.DateProperties,
  Js.Builtins.Temporal.LocaleFormat;

function PlainMonthDayConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Year, Month, Day: Int64;
  CalendarValue, YearValue: TJsValue;
  Calendar: string;
begin
  if NewTarget = JsUndefined then
    ThrowTypeError('Temporal.PlainMonthDay must be called with new');
  Month := ClampToInt64(ToIntegerWithTruncation(R, Arg(Args, ArgCount, 0), 'month'));
  Day := ClampToInt64(ToIntegerWithTruncation(R, Arg(Args, ArgCount, 1), 'day'));
  CalendarValue := Arg(Args, ArgCount, 2);
  if CalendarValue = JsUndefined then
    Calendar := IsoCalendarName
  else
    Calendar := CanonicalizeCalendar(RequireText(R, CalendarValue, 'calendar'));
  YearValue := Arg(Args, ArgCount, 3);
  if YearValue = JsUndefined then
    Year := 1972
  else
    Year := ClampToInt64(ToIntegerWithTruncation(R, YearValue, 'referenceISOYear'));
  if not IsValidISODate(Year, Month, Day) then
    ThrowRangeError('The date is not valid');
  Result := CreatePlainMonthDay(R, MakeIsoDate(Year, Month, Day), Calendar, NewTarget);
end;

function PlainMonthDayFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  Value: TDateValue;
begin
  Value := ToTemporalMonthDay(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  Result := CreatePlainMonthDay(R, Value.Date, Value.Calendar);
end;

function PlainMonthDayWith(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  MonthDay: TTemporalPlainMonthDay;
  Bag: TJsObject;
  Fields, Partial: TCalendarFields;
  Overflow: TOverflow;
  Calendar: string;
begin
  MonthDay := ThisPlainMonthDay(This, 'with');
  Bag := RejectTemporalLikeObject(R, Arg(Args, ArgCount, 0));
  Calendar := MonthDay.Calendar;
  Fields := ISODateToFields(Calendar, MonthDay.Date, ftMonthDay);
  Partial := PrepareCalendarFields(R, Calendar, Bag, cnDate, ncNone, rfPartial);
  Fields := CalendarMergeFields(Calendar, Fields, Partial);
  Overflow := GetTemporalOverflowOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 1)));
  Result := CreatePlainMonthDay(R, CalendarMonthDayFromFields(Calendar, Fields, Overflow), Calendar);
end;

function PlainMonthDayEquals(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  MonthDay: TTemporalPlainMonthDay;
  Other: TDateValue;
begin
  MonthDay := ThisPlainMonthDay(This, 'equals');
  Other := ToTemporalMonthDay(R, Arg(Args, ArgCount, 0), JsUndefined);
  Result := JsBoolean((CompareISODate(MonthDay.Date, Other.Date) = 0) and
    CalendarEquals(MonthDay.Calendar, Other.Calendar));
end;

function TemporalMonthDayToString(const MonthDay: TTemporalPlainMonthDay; ShowCalendar: TShowCalendar): string;
begin
  Result := ZeroPadded(MonthDay.Date.Month, 2) + '-' + ZeroPadded(MonthDay.Date.Day, 2);
  if (ShowCalendar in [scAlways, scCritical]) or (MonthDay.Calendar <> IsoCalendarName) then
    Result := ISOYearString(MonthDay.Date.Year) + '-' + Result;
  Result := Result + FormatCalendarAnnotation(MonthDay.Calendar, ShowCalendar);
end;

function PlainMonthDayToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  MonthDay: TTemporalPlainMonthDay;
  ShowCalendar: TShowCalendar;
begin
  MonthDay := ThisPlainMonthDay(This, 'toString');
  ShowCalendar := GetTemporalShowCalendarNameOption(R, GetOptionsObject(R, Arg(Args, ArgCount, 0)));
  Result := TextValue(R, TemporalMonthDayToString(MonthDay, ShowCalendar));
end;

function PlainMonthDayToJSON(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, TemporalMonthDayToString(ThisPlainMonthDay(This, 'toJSON'), scAuto));
end;

function PlainMonthDayToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThisPlainMonthDay(This, 'toLocaleString');
  Result := TemporalToLocaleString(R, This, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
  CheckPending(Result);
end;

function PlainMonthDayToPlainDate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  MonthDay: TTemporalPlainMonthDay;
  Item: TJsValue;
  Fields, Input: TCalendarFields;
begin
  MonthDay := ThisPlainMonthDay(This, 'toPlainDate');
  Item := Arg(Args, ArgCount, 0);
  if not JsIsObject(Item) then
    ThrowTypeError('toPlainDate() needs an object with a year');
  Fields := ISODateToFields(MonthDay.Calendar, MonthDay.Date, ftMonthDay);
  Input := PrepareCalendarFields(R, MonthDay.Calendar, JsAsObject(Item), cnYear, ncNone, rfNone);
  Fields := CalendarMergeFields(MonthDay.Calendar, Fields, Input);
  Result := CreatePlainDate(R, CalendarDateFromFields(MonthDay.Calendar, Fields, ofConstrain), MonthDay.Calendar);
end;

procedure InstallTemporalPlainMonthDay(R: TJsRealm; Temporal: TJsObject);
var
  Prototype, Constructor_: TJsObject;
begin
  Prototype := R.Intrinsics[inTemporalPlainMonthDayPrototype];
  Constructor_ := DefineTemporalConstructor(R, Temporal, 'PlainMonthDay', @PlainMonthDayConstructor, 2, Prototype);
  DefineTemporalMethod(R, Constructor_, 'from', @PlainMonthDayFrom, 1);
  DefineCalendarProperties(R, Prototype, dcPlainMonthDay, MonthDayProperties);
  DefineTemporalMethod(R, Prototype, 'with', @PlainMonthDayWith, 1);
  DefineTemporalMethod(R, Prototype, 'equals', @PlainMonthDayEquals, 1);
  DefineTemporalMethod(R, Prototype, 'toString', @PlainMonthDayToString, 0);
  DefineTemporalMethod(R, Prototype, 'toLocaleString', @PlainMonthDayToLocaleString, 0);
  DefineTemporalMethod(R, Prototype, 'toJSON', @PlainMonthDayToJSON, 0);
  DefineTemporalMethod(R, Prototype, 'valueOf', @TemporalValueOf, 0);
  DefineTemporalMethod(R, Prototype, 'toPlainDate', @PlainMonthDayToPlainDate, 1);
  DefineToStringTag(R, Prototype, 'Temporal.PlainMonthDay');
end;

end.
