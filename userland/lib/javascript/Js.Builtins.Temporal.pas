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
  The Temporal namespace (TC39 Temporal, as in ECMA-262 and ECMA-402):
  makes the prototypes and installs the classes and Temporal.Now.

  The units of the implementation:
    Numbers      128-bit integers and the rounding modes
    Records      ISO date and time records and their arithmetic
    Parser       the RFC 9557 / ISO 8601 grammar
    Formatting   the text forms
    ZoneInfo     the IANA time zone database (TZif files)
    TimeZones    offset and named time zones
    Calendars    the calendars (ISO 8601 here, others in their units)
    Durations    durations, differences and relative rounding
    Objects      the object classes and the bridge to the engine
    DateProperties  the calendar getters the date classes share
    Options      the options of the methods
    Conversions  ToTemporalX from script values
  and one unit per class.
}
unit Js.Builtins.Temporal;

{$mode objfpc}{$H+}

interface

uses
  Js.Interpreter;

procedure InstallTemporal(R: TJsInterpreterRealm);

implementation

uses
  Js.Values,
  Js.Shapes,
  Js.Objects,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Instant,
  Js.Builtins.Temporal.PlainDate,
  Js.Builtins.Temporal.PlainTime,
  Js.Builtins.Temporal.PlainDateTime,
  Js.Builtins.Temporal.PlainYearMonth,
  Js.Builtins.Temporal.PlainMonthDay,
  Js.Builtins.Temporal.ZonedDateTime,
  Js.Builtins.Temporal.Duration,
  Js.Builtins.Temporal.Now,
  { The non-ISO calendars register themselves. }
  Js.Builtins.Temporal.CalendarGregorian,
  Js.Builtins.Temporal.CalendarCoptic,
  Js.Builtins.Temporal.CalendarSolar,
  Js.Builtins.Temporal.CalendarIslamic,
  Js.Builtins.Temporal.CalendarHebrew,
  Js.Builtins.Temporal.CalendarChinese;

procedure InstallTemporal(R: TJsInterpreterRealm);
var
  Temporal: TJsObject;
  Intrinsic: TJsIntrinsic;
begin
  for Intrinsic := inTemporalInstantPrototype to inTemporalDurationPrototype do
    R.Intrinsics[Intrinsic] := R.NewObject(R.Intrinsics[inObjectPrototype]);
  Temporal := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.GlobalObject.DefineData(R, R.Intern('Temporal'), JsObjectValue(Temporal), PropertyHidden);
  DefineToStringTag(R, Temporal, 'Temporal');
  InstallTemporalInstant(R, Temporal);
  InstallTemporalPlainDate(R, Temporal);
  InstallTemporalPlainDateTime(R, Temporal);
  InstallTemporalPlainMonthDay(R, Temporal);
  InstallTemporalPlainTime(R, Temporal);
  InstallTemporalPlainYearMonth(R, Temporal);
  InstallTemporalZonedDateTime(R, Temporal);
  InstallTemporalDuration(R, Temporal);
  InstallTemporalNow(R, Temporal);
end;

end.
