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
  Temporal's Chinese and Korean (dangi) calendars: lunisolar, their
  months starting on the days of new moons (in Beijing's or Seoul's
  time) and a leap month added when a year between winter solstices has
  thirteen, as Js.Intl.ChineseCalendar works them out from the sun and
  the moon (so Temporal and DateTimeFormat agree).

  A year is the related ISO year, the one its first day falls in; it
  has twelve or thirteen months, the leap one carrying the code of the
  month before it with an L (M04L after M04). There are no eras. A
  year's month starts are worked out once and kept (the last 256 years
  of each calendar). A month-day's reference year follows the Intl era
  and month code proposal: a leap month that never has the day in the
  years searched becomes the common month of its number.
}
unit Js.Builtins.Temporal.CalendarChinese;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.CalendarArithmetic;

type
  { A year: the first day of each month and of the next year. }
  TLunisolarYearLayout = record
    Year: Int64;
    Valid: Boolean;
    MonthCount: Integer;
    { The ordinal month that is a leap month; 0 for none. }
    LeapMonth: Integer;
    MonthStarts: array[0..13] of Int64;
  end;

  TChineseCalendar = class(TArithmeticCalendar)
  private
    FKorean: Boolean;
    FCache: array[0..255] of TLunisolarYearLayout;
    FCacheLock: TRTLCriticalSection;
    function LayoutOf(Year: Int64): TLunisolarYearLayout;
    function MonthsBetween(FirstYear, SecondYear: Int64): Int64;
  protected
    function StartOfYear(Year: Int64): Int64; override;
    function EstimateYear(EpochDays: Int64): Int64; override;
    function MonthsInYear(Year: Int64): Integer; override;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; override;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; override;
    function InLeapYear(Year: Int64): Boolean; override;
    function MonthCodeOf(Year: Int64; Month: Integer): string; override;
    function IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean; override;
    function MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean; Overflow: TOverflow): Integer;
      override;
    function HasLeapMonths: Boolean; override;
    procedure BalanceYearMonth(var Year, Month: Int64); override;
  public
    constructor Create(const AIdentifier: string; Korean: Boolean);
    destructor Destroy; override;
    function HasEras: Boolean; override;
    function ISOToDate(const Date: TIsoDate): TCalendarDate; override;
    function MonthDayToISOReferenceDate(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; override;
  end;

implementation

uses
  SysUtils,
  Js.Builtins.Temporal.Parser,
  Js.Intl.ChineseCalendar;

const
  MeanSynodicMonth = 29.530588861;
  { The longest a month gets. }
  LongestMonth = 30;
  { The years outside every date Temporal can hold (ISO years
    -271821 to 275760), turned away before any astronomy. }
  FirstSupportedYear = -271823;
  LastSupportedYear = 275762;
  { The years a month-day's reference year is looked for in (the ISO
    years of 1900-01-01 and 2035-12-31). }
  FirstReferenceYear = 1899;
  LastReferenceYear = 2035;

constructor TChineseCalendar.Create(const AIdentifier: string; Korean: Boolean);
begin
  inherited Create(AIdentifier);
  FKorean := Korean;
  CycleYears := 19;
  CycleMonths := 235;
  InitCriticalSection(FCacheLock);
end;

destructor TChineseCalendar.Destroy;
begin
  DoneCriticalSection(FCacheLock);
  inherited Destroy;
end;

function TChineseCalendar.HasEras: Boolean;
begin
  Result := False;
end;

function TChineseCalendar.LayoutOf(Year: Int64): TLunisolarYearLayout;
var
  Slot, Month: Integer;
  NextNewYear: Int64;
begin
  if (Year < FirstSupportedYear) or (Year > LastSupportedYear) then
    ThrowRangeError('The date is outside the range Temporal supports');
  Slot := Integer(Year and 255);
  EnterCriticalSection(FCacheLock);
  try
    if FCache[Slot].Valid and (FCache[Slot].Year = Year) then
      Exit(FCache[Slot]);
  finally
    LeaveCriticalSection(FCacheLock);
  end;
  Result := Default(TLunisolarYearLayout);
  Result.Year := Year;
  Result.Valid := True;
  { The new year of the sui holding July 1 is the one in January or
    February of the same ISO year. }
  Result.MonthStarts[0] := LunisolarNewYearInSui(ISODateToEpochDays(Year, 7, 1), FKorean);
  NextNewYear := LunisolarNewYearInSui(ISODateToEpochDays(Year + 1, 7, 1), FKorean);
  Month := 0;
  while (Month < 13) and (Result.MonthStarts[Month] < NextNewYear) do
  begin
    Result.MonthStarts[Month + 1] := NextLunisolarMonthStart(Result.MonthStarts[Month], FKorean);
    Inc(Month);
  end;
  Result.MonthStarts[Month] := NextNewYear;
  Result.MonthCount := Month;
  Result.LeapMonth := 0;
  if Month = 13 then
  begin
    for Month := 1 to 12 do
      if IsLunisolarLeapMonth(Result.MonthStarts[Month], FKorean) then
      begin
        Result.LeapMonth := Month + 1;
        Break;
      end;
    { Far from today the astronomy may disagree with itself: the last
      month is then the leap one. }
    if Result.LeapMonth = 0 then
      Result.LeapMonth := 13;
  end;
  EnterCriticalSection(FCacheLock);
  try
    FCache[Slot] := Result;
  finally
    LeaveCriticalSection(FCacheLock);
  end;
end;

function TChineseCalendar.StartOfYear(Year: Int64): Int64;
begin
  Result := LayoutOf(Year).MonthStarts[0];
end;

function TChineseCalendar.EstimateYear(EpochDays: Int64): Int64;
begin
  Result := EpochDaysToISODate(EpochDays).Year;
end;

function TChineseCalendar.MonthsInYear(Year: Int64): Integer;
begin
  Result := LayoutOf(Year).MonthCount;
end;

function TChineseCalendar.DaysInMonth(Year: Int64; Month: Integer): Integer;
var
  Layout: TLunisolarYearLayout;
begin
  Layout := LayoutOf(Year);
  if (Month < 1) or (Month > Layout.MonthCount) then
    Exit(LongestMonth);
  Result := Layout.MonthStarts[Month] - Layout.MonthStarts[Month - 1];
end;

function TChineseCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
var
  Layout: TLunisolarYearLayout;
begin
  Layout := LayoutOf(Year);
  if Month < 1 then
    Month := 1;
  if Month > Layout.MonthCount + 1 then
    Month := Layout.MonthCount + 1;
  Result := Layout.MonthStarts[Month - 1] - Layout.MonthStarts[0];
end;

function TChineseCalendar.InLeapYear(Year: Int64): Boolean;
begin
  Result := LayoutOf(Year).MonthCount = 13;
end;

function TChineseCalendar.MonthCodeOf(Year: Int64; Month: Integer): string;
var
  LeapMonth: Integer;
begin
  LeapMonth := LayoutOf(Year).LeapMonth;
  if (LeapMonth = 0) or (Month < LeapMonth) then
    Result := CreateMonthCode(Month, False)
  else if Month = LeapMonth then
    Result := CreateMonthCode(Month - 1, True)
  else
    Result := CreateMonthCode(Month - 1, False);
end;

function TChineseCalendar.IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean;
begin
  Result := (MonthNumber >= 1) and (MonthNumber <= 12);
end;

function TChineseCalendar.MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean;
  Overflow: TOverflow): Integer;
var
  LeapMonth: Integer;
begin
  LeapMonth := LayoutOf(Year).LeapMonth;
  if IsLeapMonth then
  begin
    if (LeapMonth <> 0) and (LeapMonth = MonthNumber + 1) then
      Exit(LeapMonth);
    if Overflow = ofReject then
      ThrowRangeError('The month code ' + CreateMonthCode(MonthNumber, True) + ' does not exist in the year ' +
        IntToStr(Year) + ' of the ' + Identifier + ' calendar');
  end;
  if (LeapMonth <> 0) and (MonthNumber >= LeapMonth) then
    Result := MonthNumber + 1
  else
    Result := MonthNumber;
end;

function TChineseCalendar.HasLeapMonths: Boolean;
begin
  Result := True;
end;

{ Every year starts on a new moon, so the months between two new years
  are the lunations between them. }
function TChineseCalendar.MonthsBetween(FirstYear, SecondYear: Int64): Int64;
begin
  Result := Round((StartOfYear(SecondYear) - StartOfYear(FirstYear)) / MeanSynodicMonth);
end;

procedure TChineseCalendar.BalanceYearMonth(var Year, Month: Int64);
var
  Target, Remaining: Int64;
begin
  if (Month >= 1) and (Month <= MonthsInYear(Year)) then
    Exit;
  { 235 months make 19 years; then step to the right year. }
  Target := Year + FloorDivide((Month - 1) * 19, 235);
  while True do
  begin
    Remaining := Month - 1 - MonthsBetween(Year, Target);
    if Remaining < 0 then
      Dec(Target)
    else if Remaining >= MonthsInYear(Target) then
      Inc(Target)
    else
      Break;
  end;
  Year := Target;
  Month := Remaining + 1;
end;

function TChineseCalendar.ISOToDate(const Date: TIsoDate): TCalendarDate;
begin
  Result := inherited ISOToDate(Date);
  Result.HasEra := False;
  Result.Era := '';
  Result.EraYear := 0;
end;

function TChineseCalendar.MonthDayToISOReferenceDate(const Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
var
  Resolved: TCalendarFields;
  CalendarDate: TCalendarDate;
  MonthNumber, Month: Integer;
  IsLeapMonth, Occurs: Boolean;
  Day, Year: Int64;
begin
  Resolved := Fields;
  if (ckYear in Fields.Present) or not (ckMonthCode in Fields.Present) then
  begin
    CalendarDate := ISOToDate(DateToISO(Fields, Overflow));
    Resolved.MonthCode := CalendarDate.MonthCode;
    Resolved.Day := CalendarDate.Day;
  end;
  Resolved.Present := [ckMonthCode, ckDay];
  Day := Resolved.Day;
  if Day > LongestMonth then
  begin
    if Overflow = ofReject then
      ThrowRangeError('day is out of range');
    Day := LongestMonth;
  end;
  Resolved.Day := Day;
  ParseMonthCodeText(Resolved.MonthCode, MonthNumber, IsLeapMonth);
  if IsLeapMonth then
  begin
    { A leap month that never has the day in the years searched is
      taken as the common month of its number. }
    Occurs := False;
    Year := FirstReferenceYear;
    while not Occurs and (Year <= LastReferenceYear) do
    begin
      if LayoutOf(Year).LeapMonth = MonthNumber + 1 then
      begin
        Month := MonthNumber + 1;
        Occurs := DaysInMonth(Year, Month) >= Day;
      end;
      Inc(Year);
    end;
    if not Occurs then
    begin
      if Overflow = ofReject then
        ThrowRangeError('The month code ' + Resolved.MonthCode + ' has no day ' + IntToStr(Day) +
          ' in the ' + Identifier + ' calendar');
      Resolved.MonthCode := CreateMonthCode(MonthNumber, False);
    end;
  end;
  Result := inherited MonthDayToISOReferenceDate(Resolved, Overflow);
end;

initialization
  RegisterCalendarSystem(TChineseCalendar.Create('chinese', False));
  RegisterCalendarSystem(TChineseCalendar.Create('dangi', True));
end.
