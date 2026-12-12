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
  The text forms of Temporal values: RFC 9557 date, time and offset
  strings (ISODateTimeToString, FormatTimeString, FormatUTCOffset-
  Nanoseconds, the calendar annotation).
}
unit Js.Builtins.Temporal.Formatting;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records;

const
  { Precision of seconds in text: a digit count 0..9, or one of these. }
  PrecisionAuto = -1;
  PrecisionMinute = -2;

type
  TShowCalendar = (scAuto, scAlways, scNever, scCritical);
  TShowTimeZone = (stAuto, stNever, stCritical);
  TShowOffset = (soAuto, soNever);

function ZeroPadded(Value: Int64; Width: Integer): string;
function ISOYearString(Year: Int64): string;
function FormatFractionalSeconds(SubSecondNanoseconds: Int64; Precision: Integer): string;
function FormatTimeString(Hour, Minute, Second, SubSecondNanoseconds: Int64; Precision: Integer;
  Separated: Boolean = True): string;
function TimeRecordToString(const Time: TTimeRecord; Precision: Integer): string;
function ISODateToString(const Date: TIsoDate): string;
function ISODateTimeToString(const DateTime: TIsoDateTime; const Calendar: string; Precision: Integer;
  ShowCalendar: TShowCalendar): string;
function FormatCalendarAnnotation(const Calendar: string; ShowCalendar: TShowCalendar): string;
function FormatOffsetTimeZoneIdentifier(OffsetMinutes: Integer; Separated: Boolean = True): string;
function FormatUTCOffsetNanoseconds(OffsetNanoseconds: Int64): string;
function FormatDateTimeUTCOffsetRounded(OffsetNanoseconds: Int64): string;

implementation

function ZeroPadded(Value: Int64; Width: Integer): string;
begin
  Result := IntToStr(Value);
  while Length(Result) < Width do
    Result := '0' + Result;
end;

function ISOYearString(Year: Int64): string;
begin
  if (Year < 0) or (Year > 9999) then
  begin
    if Year < 0 then
      Result := '-' + ZeroPadded(-Year, 6)
    else
      Result := '+' + ZeroPadded(Year, 6);
  end
  else
    Result := ZeroPadded(Year, 4);
end;

function FormatFractionalSeconds(SubSecondNanoseconds: Int64; Precision: Integer): string;
var
  Digits: string;
begin
  if Precision = PrecisionAuto then
  begin
    if SubSecondNanoseconds = 0 then
      Exit('');
    Digits := ZeroPadded(SubSecondNanoseconds, 9);
    while (Length(Digits) > 0) and (Digits[Length(Digits)] = '0') do
      SetLength(Digits, Length(Digits) - 1);
  end
  else
  begin
    if Precision = 0 then
      Exit('');
    Digits := Copy(ZeroPadded(SubSecondNanoseconds, 9), 1, Precision);
  end;
  Result := '.' + Digits;
end;

function FormatTimeString(Hour, Minute, Second, SubSecondNanoseconds: Int64; Precision: Integer;
  Separated: Boolean): string;
var
  Separator: string;
begin
  if Separated then
    Separator := ':'
  else
    Separator := '';
  Result := ZeroPadded(Hour, 2) + Separator + ZeroPadded(Minute, 2);
  if Precision = PrecisionMinute then
    Exit;
  Result := Result + Separator + ZeroPadded(Second, 2) + FormatFractionalSeconds(SubSecondNanoseconds, Precision);
end;

function TimeRecordToString(const Time: TTimeRecord; Precision: Integer): string;
begin
  Result := FormatTimeString(Time.Hour, Time.Minute, Time.Second,
    Time.Millisecond * 1000000 + Time.Microsecond * 1000 + Time.Nanosecond, Precision);
end;

function ISODateToString(const Date: TIsoDate): string;
begin
  Result := ISOYearString(Date.Year) + '-' + ZeroPadded(Date.Month, 2) + '-' + ZeroPadded(Date.Day, 2);
end;

function FormatCalendarAnnotation(const Calendar: string; ShowCalendar: TShowCalendar): string;
begin
  if ShowCalendar = scNever then
    Exit('');
  if (ShowCalendar = scAuto) and (Calendar = 'iso8601') then
    Exit('');
  if ShowCalendar = scCritical then
    Result := '[!u-ca=' + Calendar + ']'
  else
    Result := '[u-ca=' + Calendar + ']';
end;

function ISODateTimeToString(const DateTime: TIsoDateTime; const Calendar: string; Precision: Integer;
  ShowCalendar: TShowCalendar): string;
begin
  Result := ISODateToString(DateTime.Date) + 'T' + TimeRecordToString(DateTime.Time, Precision) +
    FormatCalendarAnnotation(Calendar, ShowCalendar);
end;

function FormatOffsetTimeZoneIdentifier(OffsetMinutes: Integer; Separated: Boolean): string;
var
  Sign: string;
  Absolute: Integer;
begin
  if OffsetMinutes >= 0 then
    Sign := '+'
  else
    Sign := '-';
  Absolute := Abs(OffsetMinutes);
  Result := Sign + FormatTimeString(Absolute div 60, Absolute mod 60, 0, 0, PrecisionMinute, Separated);
end;

function FormatUTCOffsetNanoseconds(OffsetNanoseconds: Int64): string;
var
  Sign: string;
  Absolute, Hour, Minute, Second, SubSecond: Int64;
  Precision: Integer;
begin
  if OffsetNanoseconds >= 0 then
    Sign := '+'
  else
    Sign := '-';
  Absolute := Abs(OffsetNanoseconds);
  Hour := Absolute div NanosecondsPerHour;
  Minute := (Absolute div NanosecondsPerMinute) mod 60;
  Second := (Absolute div NanosecondsPerSecond) mod 60;
  SubSecond := Absolute mod NanosecondsPerSecond;
  if (Second = 0) and (SubSecond = 0) then
    Precision := PrecisionMinute
  else
    Precision := PrecisionAuto;
  Result := Sign + FormatTimeString(Hour, Minute, Second, SubSecond, Precision);
end;

function FormatDateTimeUTCOffsetRounded(OffsetNanoseconds: Int64): string;
begin
  OffsetNanoseconds := RoundInt64ToIncrement(OffsetNanoseconds, NanosecondsPerMinute, rmHalfExpand);
  Result := FormatOffsetTimeZoneIdentifier(OffsetNanoseconds div NanosecondsPerMinute);
end;

end.
