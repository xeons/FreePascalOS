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
  The tabular Islamic calendars: twelve months alternating 30 and 29
  days, the last one 30 days in the 11 leap years of each 30-year cycle
  (years Y with (14 + 11Y) mod 30 < 11). islamic-civil counts from the
  civil epoch (Friday 16 July 622 Julian), islamic-tbla from the
  astronomical one a day earlier.

  islamic-umalqura is Saudi Arabia's calendar: its months as the Umm
  al-Qura tables have them from 1300 to 1600 AH (Js.Intl.UmmAlQura), the
  civil calendar before and after.
}
unit Js.Builtins.Temporal.CalendarIslamic;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  TTabularIslamicCalendar = class(TArithmeticCalendar)
  protected
    Epoch: Int64;
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; override;
    function InLeapYear(Year: Int64): Boolean; override;
  public
    constructor CreateEpoch(const AIdentifier: string; EpochYear, EpochMonth, EpochDay: Int64);
  end;

  TUmmAlQuraCalendar = class(TTabularIslamicCalendar)
  protected
    function StartOfYear(Year: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; override;
    function InLeapYear(Year: Int64): Boolean; override;
  end;

implementation

uses
  Js.Builtins.Temporal.Calendars,
  Js.Intl.UmmAlQura;

constructor TTabularIslamicCalendar.CreateEpoch(const AIdentifier: string; EpochYear, EpochMonth, EpochDay: Int64);
begin
  inherited Create(AIdentifier);
  Epoch := ISODateToEpochDays(EpochYear, EpochMonth, EpochDay);
  AddEraStartingOn('ah', [], 0, 1, 1, 1);
  AddEra('bh', [], edBackward, 1);
end;

function TTabularIslamicCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := Epoch + 354 * (Year - 1) + FloorDivide(3 + 11 * Year, 30);
end;

function TTabularIslamicCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  { 30 years hold 10631 days. }
  Result := FloorDivide(30 * (EpochDays - Epoch) + 10646, 10631);
end;

function TTabularIslamicCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  if Odd(Month) or ((Month = 12) and InLeapYear(Year)) then
    Result := 30
  else
    Result := 29;
end;

function TTabularIslamicCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
begin
  Result := 29 * (Month - 1) + Month div 2;
end;

function TTabularIslamicCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := FloorModulo(14 + 11 * Year, 30) < 11;
end;

{ TUmmAlQuraCalendar }

function TUmmAlQuraCalendar.StartOfYear(Year: Int64): Int64;
begin
  if (Year >= UmmAlQuraFirstYear) and (Year <= UmmAlQuraLastYear + 1) then
    Result := UmmAlQuraYearStart(Year)
  else
    Result := inherited StartOfYear(Year);
end;

function TUmmAlQuraCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  if InUmmAlQuraTable(Year) then
    Result := UmmAlQuraMonthLength(Year, Month)
  else
    Result := inherited DaysInMonth(Year, Month);
end;

function TUmmAlQuraCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
begin
  if InUmmAlQuraTable(Year) then
    Result := UmmAlQuraDaysBeforeMonth(Year, Month)
  else
    Result := inherited DaysBeforeMonth(Year, Month);
end;

function TUmmAlQuraCalendar.InLeapYear(Year: Int64): Boolean;
begin
  if InUmmAlQuraTable(Year) then
    Result := StartOfYear(Year + 1) - StartOfYear(Year) = 355
  else
    Result := inherited InLeapYear(Year);
end;

initialization
  RegisterCalendarSystem(TTabularIslamicCalendar.CreateEpoch('islamic-civil', 622, 7, 19));
  RegisterCalendarSystem(TTabularIslamicCalendar.CreateEpoch('islamic-tbla', 622, 7, 18));
  RegisterCalendarSystem(TUmmAlQuraCalendar.CreateEpoch('islamic-umalqura', 622, 7, 19));
end.
