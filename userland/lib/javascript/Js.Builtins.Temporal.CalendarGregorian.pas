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
  The calendars with the Gregorian calendar's months and days and their
  own year numbering: gregory, buddhist (Buddhist era, ISO year + 543),
  roc (Republic of China, ISO year - 1911) and japanese (the ISO year,
  with the eras from Meiji on, and CE/BCE before them).
}
unit Js.Builtins.Temporal.CalendarGregorian;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  TGregorianYearCalendar = class(TArithmeticCalendar)
  protected
    { The calendar year of an ISO year, less the ISO year. }
    YearOffset: Int64;
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function InLeapYear(Year: Int64): Boolean; override;
  public
    constructor CreateOffset(const AIdentifier: string; AYearOffset: Int64);
  end;

implementation

uses
  Js.Builtins.Temporal.Calendars;

constructor TGregorianYearCalendar.CreateOffset(const AIdentifier: string; AYearOffset: Int64);
begin
  inherited Create(AIdentifier);
  YearOffset := AYearOffset;
end;

function TGregorianYearCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := ISODateToEpochDays(Year - YearOffset, 1, 1);
end;

function TGregorianYearCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  Result := EpochDaysToISODate(EpochDays).Year + YearOffset;
end;

function TGregorianYearCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  Result := ISODaysInMonth(Year - YearOffset, Month);
end;

function TGregorianYearCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := IsLeapYear(Year - YearOffset);
end;

procedure RegisterGregorianCalendars;
var
  Calendar: TGregorianYearCalendar;
begin
  Calendar := TGregorianYearCalendar.CreateOffset('gregory', 0);
  Calendar.AddEraStartingOn('ce', ['ad'], 0, 1, 1, 1);
  Calendar.AddEra('bce', ['bc'], edBackward, 1);
  RegisterCalendarSystem(Calendar);

  Calendar := TGregorianYearCalendar.CreateOffset('buddhist', 543);
  Calendar.AddEra('be', [], edForward, 0);
  RegisterCalendarSystem(Calendar);

  Calendar := TGregorianYearCalendar.CreateOffset('roc', -1911);
  Calendar.AddEraStartingOn('roc', ['minguo'], 0, 1, 1, 1);
  Calendar.AddEra('broc', ['before-roc', 'minguo-qian'], edBackward, 1);
  RegisterCalendarSystem(Calendar);

  Calendar := TGregorianYearCalendar.CreateOffset('japanese', 0);
  Calendar.ErasBeginMidYear := True;
  Calendar.AddEraStartingOn('reiwa', [], 2018, 2019, 5, 1);
  Calendar.AddEraStartingOn('heisei', [], 1988, 1989, 1, 8);
  Calendar.AddEraStartingOn('showa', [], 1925, 1926, 12, 25);
  Calendar.AddEraStartingOn('taisho', [], 1911, 1912, 7, 30);
  Calendar.AddEraStartingOn('meiji', [], 1867, 1873, 1, 1);
  Calendar.AddEraStartingOn('ce', ['ad'], 0, 1, 1, 1);
  Calendar.AddEra('bce', ['bc'], edBackward, 1);
  RegisterCalendarSystem(Calendar);
end;

initialization
  RegisterGregorianCalendars;
end.
