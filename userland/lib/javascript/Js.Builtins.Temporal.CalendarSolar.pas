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
  Two solar calendars of twelve months: persian (Solar Hijri, with the
  33-year leap cycle that matches the Iranian calendar authority's
  published years) and indian (the Indian national calendar, Saka era,
  whose years begin on 22 March, 21 March in Gregorian leap years).
}
unit Js.Builtins.Temporal.CalendarSolar;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  TPersianCalendar = class(TArithmeticCalendar)
  protected
    Epoch: Int64;
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; override;
    function InLeapYear(Year: Int64): Boolean; override;
  public
    constructor Create(const AIdentifier: string);
  end;

  TIndianCalendar = class(TArithmeticCalendar)
  protected
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function InLeapYear(Year: Int64): Boolean; override;
  end;

implementation

uses
  Js.Builtins.Temporal.Calendars;

const
  { Indian years start in the Gregorian year 78 after their number. }
  SakaOffset = 78;

{ TPersianCalendar }

constructor TPersianCalendar.Create(const AIdentifier: string);
begin
  inherited Create(AIdentifier);
  Epoch := ISODateToEpochDays(622, 3, 21);
end;

{ Year Y is a leap year when (25Y + 11) mod 33 < 8; the years before Y
  hold floor((8Y + 21) / 33) leap years. }
function TPersianCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := Epoch + 365 * (Year - 1) + FloorDivide(8 * Year + 21, 33);
end;

function TPersianCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  { 33 years hold 12053 days. }
  Result := FloorDivide(33 * (EpochDays - Epoch), 12053) + 1;
end;

function TPersianCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  if Month <= 6 then
    Result := 31
  else if Month <= 11 then
    Result := 30
  else if InLeapYear(Year) then
    Result := 30
  else
    Result := 29;
end;

function TPersianCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
begin
  if Month <= 7 then
    Result := 31 * (Month - 1)
  else
    Result := 186 + 30 * (Month - 7);
end;

function TPersianCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := FloorModulo(25 * Year + 11, 33) < 8;
end;

{ TIndianCalendar }

function TIndianCalendar.StartOfYear(Year: Int64): Int64;
begin
  if IsLeapYear(Year + SakaOffset) then
    Result := ISODateToEpochDays(Year + SakaOffset, 3, 21)
  else
    Result := ISODateToEpochDays(Year + SakaOffset, 3, 22);
end;

function TIndianCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  Result := EpochDaysToISODate(EpochDays).Year - SakaOffset;
end;

function TIndianCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
begin
  if Month = 1 then
  begin
    if InLeapYear(Year) then
      Result := 31
    else
      Result := 30;
  end
  else if Month <= 6 then
    Result := 31
  else
    Result := 30;
end;

function TIndianCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := IsLeapYear(Year + SakaOffset);
end;

procedure RegisterSolarCalendars;
var
  Persian: TPersianCalendar;
  Indian: TIndianCalendar;
begin
  Persian := TPersianCalendar.Create('persian');
  Persian.AddEra('ap', [], edForward, 0);
  RegisterCalendarSystem(Persian);

  Indian := TIndianCalendar.Create('indian');
  Indian.AddEra('shaka', [], edForward, 0);
  RegisterCalendarSystem(Indian);
end;

initialization
  RegisterSolarCalendars;
end.
