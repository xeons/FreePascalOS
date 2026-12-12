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
  The Hebrew calendar: lunisolar, with a leap month (Adar I, month code
  M05L) in 7 years of every 19, and years that start on the day of the
  mean new moon of Tishri (the molad) unless one of the postponement
  rules moves Rosh Hashanah later. Heshvan and Kislev take 29 or 30
  days so that the year comes out at the length the next new year
  requires.

  Months are counted from Tishri: in a leap year the sixth month is
  Adar I (M05L) and Adar II carries Adar's code M06.
}
unit Js.Builtins.Temporal.CalendarHebrew;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  THebrewCalendar = class(TArithmeticCalendar)
  protected
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function MonthsInYear(Year: Int64): Integer; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function InLeapYear(Year: Int64): Boolean; override;
    function MonthCodeOf(Year: Int64; Month: Integer): string; override;
    function IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean; override;
    function MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean; Overflow: TOverflow): Integer;
      override;
    function HasLeapMonths: Boolean; override;
  public
    constructor Create(const AIdentifier: string);
  end;

implementation

uses
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Parser;

const
  { The calendar's epoch, 7 October 3761 BCE (Julian), as days from
    1970-01-01. }
  HebrewEpoch = Int64(-2092590);
  { An hour has 1080 parts; a day 25920. }
  PartsPerDay = 25920;
  { The mean lunar month: 29 days, 13753 parts. }
  MonthParts = 13753;
  { The molad of Tishri AM 1 (BaHaRaD), in parts past the epoch. }
  FirstMoladParts = 12084;

{ Days from the epoch to the molad-based new year of Year, after the
  postponement for a molad on Sunday, Wednesday or Friday. }
function ElapsedDays(Year: Int64): Int64;
var
  MonthsElapsed, PartsElapsed: Int64;
begin
  MonthsElapsed := FloorDivide(235 * Year - 234, 19);
  PartsElapsed := FirstMoladParts + MonthParts * MonthsElapsed;
  Result := 29 * MonthsElapsed + FloorDivide(PartsElapsed, PartsPerDay);
  if FloorModulo(3 * (Result + 1), 7) < 3 then
    Inc(Result);
end;

{ The further postponements that keep years at their allowed lengths
  (353-355 days, 383-385 in leap years). }
function NewYearDelay(Year: Int64): Integer;
var
  Previous, Current, Next: Int64;
begin
  Previous := ElapsedDays(Year - 1);
  Current := ElapsedDays(Year);
  Next := ElapsedDays(Year + 1);
  if Next - Current = 356 then
    Result := 2
  else if Current - Previous = 382 then
    Result := 1
  else
    Result := 0;
end;

constructor THebrewCalendar.Create(const AIdentifier: string);
begin
  inherited Create(AIdentifier);
  CycleYears := 19;
  CycleMonths := 235;
  AddEra('am', [], edForward, 0);
end;

function THebrewCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := HebrewEpoch + ElapsedDays(Year) + NewYearDelay(Year);
end;

function THebrewCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  { 19 years hold 6940 days, near enough. }
  Result := FloorDivide(19 * (EpochDays - HebrewEpoch), 6940) + 1;
end;

function THebrewCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := FloorModulo(7 * Year + 1, 19) < 7;
end;

function THebrewCalendar.MonthsInYear(Year: Int64): Integer;
begin
  if InLeapYear(Year) then
    Result := 13
  else
    Result := 12;
end;

function THebrewCalendar.MonthCodeOf(Year: Int64; Month: Integer): string;
begin
  if not InLeapYear(Year) or (Month < 6) then
    Result := CreateMonthCode(Month, False)
  else if Month = 6 then
    Result := CreateMonthCode(5, True)
  else
    Result := CreateMonthCode(Month - 1, False);
end;

function THebrewCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
const
  { Days of the months by month code number; Heshvan and Kislev vary. }
  Lengths: array[1..12] of Integer = (30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29);
var
  MonthNumber: Integer;
  YearLength: Int64;
begin
  MonthNumber := Month;
  if InLeapYear(Year) and (Month >= 6) then
  begin
    if Month = 6 then
      Exit(30);
    MonthNumber := Month - 1;
  end;
  if MonthNumber in [2, 3] then
  begin
    YearLength := StartOfYear(Year + 1) - StartOfYear(Year);
    { A complete year (355 or 385 days) has a 30-day Heshvan, a
      deficient one (353 or 383) a 29-day Kislev. }
    if MonthNumber = 2 then
    begin
      if YearLength mod 10 = 5 then
        Exit(30);
      Exit(29);
    end;
    if YearLength mod 10 = 3 then
      Exit(29);
    Exit(30);
  end;
  Result := Lengths[MonthNumber];
end;

function THebrewCalendar.IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean;
begin
  if IsLeapMonth then
    Result := MonthNumber = 5
  else
    Result := (MonthNumber >= 1) and (MonthNumber <= 12);
end;

function THebrewCalendar.MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean;
  Overflow: TOverflow): Integer;
begin
  if IsLeapMonth then
  begin
    { Adar I only exists in leap years; otherwise it becomes Adar. }
    if not InLeapYear(Year) and (Overflow = ofReject) then
      ThrowRangeError('The month code M05L does not exist in a Hebrew common year');
    Exit(6);
  end;
  if InLeapYear(Year) and (MonthNumber >= 6) then
    Result := MonthNumber + 1
  else
    Result := MonthNumber;
end;

function THebrewCalendar.HasLeapMonths: Boolean;
begin
  Result := True;
end;

initialization
  RegisterCalendarSystem(THebrewCalendar.Create('hebrew'));
end.
