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
  The calendars of twelve 30-day months and a short thirteenth month
  (5 days, 6 in the year before every fourth): coptic (Era of the
  Martyrs), ethiopic (Amete Mihret, with Amete Alem before it) and
  ethioaa (Amete Alem throughout). Leap years follow the Julian rule.
}
unit Js.Builtins.Temporal.CalendarCoptic;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  TCopticCalendar = class(TArithmeticCalendar)
  protected
    { The first day of year 1, as days from 1970-01-01. }
    Epoch: Int64;
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; override;
    function InLeapYear(Year: Int64): Boolean; override;
  public
    constructor CreateEpoch(const AIdentifier: string; EpochYear, EpochMonth, EpochDay: Int64);
  end;

implementation

uses
  Js.Builtins.Temporal.Calendars;

constructor TCopticCalendar.CreateEpoch(const AIdentifier: string; EpochYear, EpochMonth, EpochDay: Int64);
begin
  inherited Create(AIdentifier);
  Epoch := ISODateToEpochDays(EpochYear, EpochMonth, EpochDay);
  CycleYears := 1;
  CycleMonths := 13;
end;

function TCopticCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := Epoch + 365 * (Year - 1) + FloorDivide(Year, 4);
end;

function TCopticCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  Result := FloorDivide(4 * (EpochDays - Epoch) + 1463, 1461);
end;

function TCopticCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  if Month < 13 then
    Result := 30
  else if InLeapYear(Year) then
    Result := 6
  else
    Result := 5;
end;

function TCopticCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
begin
  Result := 30 * (Month - 1);
end;

function TCopticCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := FloorModulo(Year + 1, 4) = 0;
end;

procedure RegisterCopticCalendars;
var
  Calendar: TCopticCalendar;
begin
  Calendar := TCopticCalendar.CreateEpoch('coptic', 284, 8, 29);
  Calendar.AddEra('am', [], edForward, 0);
  RegisterCalendarSystem(Calendar);

  Calendar := TCopticCalendar.CreateEpoch('ethiopic', 8, 8, 27);
  Calendar.AddEraStartingOn('am', ['incar'], 0, 1, 1, 1);
  Calendar.AddEra('aa', ['mundi'], edForward, -5500);
  RegisterCalendarSystem(Calendar);

  Calendar := TCopticCalendar.CreateEpoch('ethioaa', -5492, 7, 17);
  Calendar.AddEra('aa', ['mundi'], edForward, 0);
  RegisterCalendarSystem(Calendar);
end;

initialization
  RegisterCopticCalendars;
end.
