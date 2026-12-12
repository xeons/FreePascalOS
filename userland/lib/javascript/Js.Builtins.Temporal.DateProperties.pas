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
  The calendar properties the date-bearing Temporal classes share
  (calendarId, era, year, month, monthCode, day, dayOfWeek, ...): one
  getter function per property and class, each checking that the
  receiver is of its class.
}
unit Js.Builtins.Temporal.DateProperties;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

type
  TDateBearingClass = (dcPlainDate, dcPlainDateTime, dcPlainYearMonth, dcPlainMonthDay, dcZonedDateTime);

  TCalendarProperty = (cpCalendarId, cpEra, cpEraYear, cpYear, cpMonth, cpMonthCode, cpDay, cpDayOfWeek,
    cpDayOfYear, cpWeekOfYear, cpYearOfWeek, cpDaysInWeek, cpDaysInMonth, cpDaysInYear, cpMonthsInYear,
    cpInLeapYear);
  TCalendarProperties = set of TCalendarProperty;

const
  AllCalendarProperties = [Low(TCalendarProperty)..High(TCalendarProperty)];
  YearMonthProperties = [cpCalendarId, cpEra, cpEraYear, cpYear, cpMonth, cpMonthCode, cpDaysInMonth, cpDaysInYear,
    cpMonthsInYear, cpInLeapYear];
  MonthDayProperties = [cpCalendarId, cpMonthCode, cpDay];

procedure DefineCalendarProperties(R: TJsRealm; Prototype: TJsObject; AClass: TDateBearingClass;
  Properties: TCalendarProperties);

implementation

uses
  Js.Values,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Objects;

const
  PropertyNames: array[TCalendarProperty] of string = ('calendarId', 'era', 'eraYear', 'year', 'month', 'monthCode',
    'day', 'dayOfWeek', 'dayOfYear', 'weekOfYear', 'yearOfWeek', 'daysInWeek', 'daysInMonth', 'daysInYear',
    'monthsInYear', 'inLeapYear');
  SelectorBase = 32;

procedure ReceiverDate(const This: TJsValue; AClass: TDateBearingClass; const Name: string; out Date: TIsoDate;
  out Calendar: string);
var
  PlainDate: TTemporalPlainDate;
  PlainDateTime: TTemporalPlainDateTime;
  YearMonth: TTemporalPlainYearMonth;
  MonthDay: TTemporalPlainMonthDay;
  Zoned: TTemporalZonedDateTime;
begin
  case AClass of
    dcPlainDate:
      begin
        PlainDate := ThisPlainDate(This, Name);
        Date := PlainDate.Date;
        Calendar := PlainDate.Calendar;
      end;
    dcPlainDateTime:
      begin
        PlainDateTime := ThisPlainDateTime(This, Name);
        Date := PlainDateTime.DateTime.Date;
        Calendar := PlainDateTime.Calendar;
      end;
    dcPlainYearMonth:
      begin
        YearMonth := ThisPlainYearMonth(This, Name);
        Date := YearMonth.Date;
        Calendar := YearMonth.Calendar;
      end;
    dcPlainMonthDay:
      begin
        MonthDay := ThisPlainMonthDay(This, Name);
        Date := MonthDay.Date;
        Calendar := MonthDay.Calendar;
      end;
  else
    Zoned := ThisZonedDateTime(This, Name);
    Date := GetISODateTimeFor(Zoned.TimeZone, Zoned.EpochNanoseconds).Date;
    Calendar := Zoned.Calendar;
  end;
end;

function CalendarPropertyGetter(R: TJsRealm; const This: TJsValue; Selector: Integer): TJsValue;
var
  AClass: TDateBearingClass;
  AProperty: TCalendarProperty;
  Date: TIsoDate;
  Calendar: string;
  Fields: TCalendarDate;
begin
  AClass := TDateBearingClass(Selector div SelectorBase);
  AProperty := TCalendarProperty(Selector mod SelectorBase);
  ReceiverDate(This, AClass, PropertyNames[AProperty], Date, Calendar);
  if AProperty = cpCalendarId then
    Exit(TextValue(R, Calendar));
  Fields := CalendarISOToDate(Calendar, Date);
  Result := JsUndefined;
  case AProperty of
    cpEra:
      if Fields.HasEra then
        Result := TextValue(R, Fields.Era);
    cpEraYear:
      if Fields.HasEra then
        Result := NumberValue(Fields.EraYear);
    cpYear: Result := NumberValue(Fields.Year);
    cpMonth: Result := NumberValue(Fields.Month);
    cpMonthCode: Result := TextValue(R, Fields.MonthCode);
    cpDay: Result := NumberValue(Fields.Day);
    cpDayOfWeek: Result := JsInteger(Fields.DayOfWeek);
    cpDayOfYear: Result := JsInteger(Fields.DayOfYear);
    cpWeekOfYear:
      if Fields.HasWeekOfYear then
        Result := JsInteger(Fields.WeekOfYear);
    cpYearOfWeek:
      if Fields.HasWeekOfYear then
        Result := NumberValue(Fields.YearOfWeek);
    cpDaysInWeek: Result := JsInteger(Fields.DaysInWeek);
    cpDaysInMonth: Result := JsInteger(Fields.DaysInMonth);
    cpDaysInYear: Result := JsInteger(Fields.DaysInYear);
    cpMonthsInYear: Result := JsInteger(Fields.MonthsInYear);
    cpInLeapYear: Result := JsBoolean(Fields.InLeapYear);
  end;
end;

procedure DefineCalendarProperties(R: TJsRealm; Prototype: TJsObject; AClass: TDateBearingClass;
  Properties: TCalendarProperties);
var
  AProperty: TCalendarProperty;
begin
  for AProperty := Low(TCalendarProperty) to High(TCalendarProperty) do
    if AProperty in Properties then
      DefineTemporalPropertyGetter(R, Prototype, PropertyNames[AProperty], @CalendarPropertyGetter,
        Ord(AClass) * SelectorBase + Ord(AProperty));
end;

end.
