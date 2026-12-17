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
  The calendars DateTimeFormat formats in: a day (counted from
  1970-01-01) as era, year, month and day of the calendar.

  Gregorian and ISO 8601 (proleptic, eras BC and AD), Buddhist (Gregorian
  years plus 543), Republic of China (years from 1912, and before it),
  Japanese (the eras from Meiji on, Gregorian years before), the
  arithmetic Islamic calendars (civil and tabular; Umm al-Qura is
  computed as the civil one), Persian (the 33-year arithmetic rule),
  Hebrew (the fixed calendar of Hillel II), Coptic and Ethiopic (four-year
  cycles of thirteen months, Amete Mihret and Amete Alem eras) and the
  Indian national calendar; the Chinese and Korean lunisolar calendars
  are Js.Intl.ChineseCalendar's. The formulas are the well-known arithmetic of
  these calendars (as in Reingold and Dershowitz).
}
unit Js.Intl.Calendars;

{$mode objfpc}{$H+}

interface

type
  TCalendarDate = record
    { The era's index in CLDR's eras of the calendar (-1: none); EraData
      the data path of its names (g.G for the Gregorian eras, else
      k<calendar>.G). }
    Era: Integer;
    EraData: string;
    { The year in the era, the month of the year (1 based, in order) and
      its CLDR name key ("7-yeartype-leap" for the Hebrew Adar II). }
    Year: Int64;
    Month: Integer;
    MonthKey: string;
    Day: Integer;
    { The lunisolar calendars: the Gregorian year the year starts in (the
      year is its place in the sixty-year cycle) and whether the month
      is a leap month. }
    RelatedYear: Int64;
    LeapMonth: Boolean;
  end;

{ Whether DateTimeFormat knows the calendar. }
function IsSupportedCalendar(const Calendar: string): Boolean;
{ The date of a day (days since 1970-01-01) in the calendar. }
function CalendarDateOf(const Calendar: string; EpochDay: Int64): TCalendarDate;
{ The data path of a calendar's own names and patterns (kbuddhist...),
  '' for the Gregorian calendar. }
function CalendarDataKey(const Calendar: string): string;

implementation

uses
  SysUtils,
  Js.Intl.ChineseCalendar,
  Js.Intl.UmmAlQura;

const
  { The Julian day number of 1970-01-01. }
  UnixJulianDay = 2440588;
  { R.D. (days from 0001-01-01 Gregorian, which is day 1) of 1970-01-01. }
  UnixFixedDay = 719163;

function FloorDivide(Numerator, Denominator: Int64): Int64;
begin
  Result := Numerator div Denominator;
  if (Numerator mod Denominator <> 0) and ((Numerator < 0) <> (Denominator < 0)) then
    Dec(Result);
end;

function FloorModulo(Numerator, Denominator: Int64): Int64;
begin
  Result := Numerator - FloorDivide(Numerator, Denominator) * Denominator;
end;

function IsSupportedCalendar(const Calendar: string): Boolean;
begin
  case Calendar of
    'gregory', 'iso8601', 'buddhist', 'roc', 'japanese', 'islamic-civil', 'islamic-tbla', 'islamic-umalqura',
    'persian', 'hebrew', 'coptic', 'ethiopic', 'ethioaa', 'indian', 'chinese', 'dangi':
      Result := True;
  else
    Result := False;
  end;
end;

function CalendarDataKey(const Calendar: string): string;
begin
  case Calendar of
    'gregory', 'iso8601': Result := '';
    'islamic-umalqura': Result := 'kislamic-civil';
  else
    Result := 'k' + Calendar;
  end;
end;

{ Gregorian }

function IsGregorianLeapYear(Year: Int64): Boolean;
begin
  Result := (FloorModulo(Year, 4) = 0) and ((FloorModulo(Year, 100) <> 0) or (FloorModulo(Year, 400) = 0));
end;

function FixedFromGregorian(Year: Int64; Month, Day: Integer): Int64;
begin
  Result := 365 * (Year - 1) + FloorDivide(Year - 1, 4) - FloorDivide(Year - 1, 100) + FloorDivide(Year - 1, 400) +
    FloorDivide(367 * Month - 362, 12) + Day;
  if Month > 2 then
  begin
    if IsGregorianLeapYear(Year) then
      Dec(Result)
    else
      Dec(Result, 2);
  end;
end;

procedure GregorianFromFixed(Fixed: Int64; out Year: Int64; out Month, Day: Integer);
var
  Days, D1, D2, D3, N400, N100, N4, N1: Int64;
  PriorDays, Correction: Int64;
begin
  Days := Fixed - 1;
  N400 := FloorDivide(Days, 146097);
  D1 := FloorModulo(Days, 146097);
  N100 := FloorDivide(D1, 36524);
  D2 := FloorModulo(D1, 36524);
  N4 := FloorDivide(D2, 1461);
  D3 := FloorModulo(D2, 1461);
  N1 := FloorDivide(D3, 365);
  Year := 400 * N400 + 100 * N100 + 4 * N4 + N1;
  if not ((N100 = 4) or (N1 = 4)) then
    Inc(Year);
  PriorDays := Fixed - FixedFromGregorian(Year, 1, 1);
  if Fixed < FixedFromGregorian(Year, 3, 1) then
    Correction := 0
  else if IsGregorianLeapYear(Year) then
    Correction := 1
  else
    Correction := 2;
  Month := FloorDivide(12 * (PriorDays + Correction) + 373, 367);
  Day := Fixed - FixedFromGregorian(Year, Month, 1) + 1;
end;

{ Islamic (arithmetic) }

function FixedFromIslamic(Year: Int64; Month, Day: Integer; Epoch: Int64): Int64;
begin
  Result := Day + 29 * (Month - 1) + FloorDivide(6 * Month - 1, 11) + (Year - 1) * 354 + FloorDivide(3 + 11 * Year, 30)
    + Epoch - 1;
end;

procedure IslamicFromFixed(Fixed, Epoch: Int64; out Year: Int64; out Month, Day: Integer);
var
  PriorDays: Int64;
begin
  Year := FloorDivide(30 * (Fixed - Epoch) + 10646, 10631);
  PriorDays := Fixed - FixedFromIslamic(Year, 1, 1, Epoch);
  Month := FloorDivide(11 * PriorDays + 330, 325);
  Day := Fixed - FixedFromIslamic(Year, Month, 1, Epoch) + 1;
end;

{ Hebrew }

const
  HebrewEpoch = -1373427;

function IsHebrewLeapYear(Year: Int64): Boolean;
begin
  Result := FloorModulo(7 * Year + 1, 19) < 7;
end;

function HebrewCalendarElapsedDays(Year: Int64): Int64;
var
  MonthsElapsed, PartsElapsed: Int64;
begin
  MonthsElapsed := FloorDivide(235 * Year - 234, 19);
  PartsElapsed := 12084 + 13753 * MonthsElapsed;
  Result := 29 * MonthsElapsed + FloorDivide(PartsElapsed, 25920);
  if FloorModulo(3 * (Result + 1), 7) < 3 then
    Inc(Result);
end;

function HebrewYearLengthCorrection(Year: Int64): Integer;
var
  Previous, Current, Next: Int64;
begin
  Previous := HebrewCalendarElapsedDays(Year - 1);
  Current := HebrewCalendarElapsedDays(Year);
  Next := HebrewCalendarElapsedDays(Year + 1);
  if Next - Current = 356 then
    Result := 2
  else if Current - Previous = 382 then
    Result := 1
  else
    Result := 0;
end;

function HebrewNewYear(Year: Int64): Int64;
begin
  Result := HebrewEpoch + HebrewCalendarElapsedDays(Year) + HebrewYearLengthCorrection(Year);
end;

function HebrewDaysInYear(Year: Int64): Int64;
begin
  Result := HebrewNewYear(Year + 1) - HebrewNewYear(Year);
end;

function LastHebrewMonth(Year: Int64): Integer;
begin
  if IsHebrewLeapYear(Year) then
    Result := 13
  else
    Result := 12;
end;

{ Months numbered from Nisan (1); the year starts with Tishri (7). }
function HebrewMonthLength(Year: Int64; Month: Integer): Integer;
begin
  case Month of
    2, 4, 6, 10, 13: Exit(29);
  end;
  if (Month = 12) and not IsHebrewLeapYear(Year) then
    Exit(29);
  if (Month = 8) and (HebrewDaysInYear(Year) mod 10 <> 5) then
    Exit(29);
  if (Month = 9) and (HebrewDaysInYear(Year) mod 10 = 3) then
    Exit(29);
  Result := 30;
end;

function FixedFromHebrew(Year: Int64; Month, Day: Integer): Int64;
var
  M: Integer;
begin
  Result := HebrewNewYear(Year) + Day - 1;
  if Month < 7 then
  begin
    for M := 7 to LastHebrewMonth(Year) do
      Inc(Result, HebrewMonthLength(Year, M));
    for M := 1 to Month - 1 do
      Inc(Result, HebrewMonthLength(Year, M));
  end
  else
    for M := 7 to Month - 1 do
      Inc(Result, HebrewMonthLength(Year, M));
end;

procedure HebrewFromFixed(Fixed: Int64; out Year: Int64; out Month, Day: Integer);
var
  Approximate: Int64;
begin
  Approximate := FloorDivide((Fixed - HebrewEpoch) * 98496, 35975351) + 1;
  if HebrewNewYear(Approximate) > Fixed then
    Year := Approximate - 1
  else
    Year := Approximate;
  if Fixed < FixedFromHebrew(Year, 1, 1) then
    Month := 7
  else
    Month := 1;
  while Fixed > FixedFromHebrew(Year, Month, HebrewMonthLength(Year, Month)) do
    Inc(Month);
  Day := Fixed - FixedFromHebrew(Year, Month, 1) + 1;
end;

{ The CLDR key and the ordinal (from Tishri) of a Hebrew month. }
procedure HebrewMonthKey(Year: Int64; Month: Integer; out Key: string; out Ordinal: Integer);
var
  Leap: Boolean;
begin
  Leap := IsHebrewLeapYear(Year);
  if Month >= 7 then
    Ordinal := Month - 6
  else
    Ordinal := Month + LastHebrewMonth(Year) - 6;
  { CLDR: 1 Tishri ... 5 Shevat, 6 Adar I, 7 Adar, 7-yeartype-leap Adar
    II, 8 Nisan ... 13 Elul. }
  case Month of
    7..11: Key := IntToStr(Month - 6);
    12:
      if Leap then
        Key := '6'
      else
        Key := '7';
    13: Key := '7-yeartype-leap';
  else
    Key := IntToStr(Month + 7);
  end;
end;

{ Persian (arithmetic 33-year rule, as ICU) }

procedure PersianFromJulianDay(JulianDay: Int64; out Year: Int64; out Month, Day: Integer);
const
  PersianEpoch = 1948320;
var
  DaysSinceEpoch, Farvardin1, DayOfYear: Int64;
begin
  DaysSinceEpoch := JulianDay - PersianEpoch;
  Year := 1 + FloorDivide(33 * DaysSinceEpoch + 3, 12053);
  Farvardin1 := 365 * (Year - 1) + FloorDivide(8 * Year + 21, 33);
  DayOfYear := DaysSinceEpoch - Farvardin1;
  if DayOfYear < 216 then
    Month := DayOfYear div 31
  else
    Month := (DayOfYear - 6) div 30;
  if Month < 6 then
    Day := DayOfYear - 31 * Month + 1
  else
    Day := DayOfYear - (30 * Month + 6) + 1;
  Inc(Month);
end;

{ Coptic and Ethiopic }

procedure CopticFromJulianDay(JulianDay, EpochOffset: Int64; out Year: Int64; out Month, Day: Integer);
var
  Cycles, Remainder, DayOfYear: Int64;
begin
  Cycles := FloorDivide(JulianDay - EpochOffset, 1461);
  Remainder := FloorModulo(JulianDay - EpochOffset, 1461);
  Year := 4 * Cycles + (Remainder div 365 - Remainder div 1460);
  if Remainder = 1460 then
    DayOfYear := 365
  else
    DayOfYear := Remainder mod 365;
  Month := DayOfYear div 30 + 1;
  Day := DayOfYear mod 30 + 1;
end;

{ Indian national calendar }

procedure IndianFromFixed(Fixed: Int64; out Year: Int64; out Month, Day: Integer);
var
  GregorianYear: Int64;
  GregorianMonth, GregorianDay: Integer;
  Start, DayOfYear, ChaitraLength: Int64;

  function YearStart(Y: Int64): Int64;
  begin
    if IsGregorianLeapYear(Y) then
      Result := FixedFromGregorian(Y, 3, 21)
    else
      Result := FixedFromGregorian(Y, 3, 22);
  end;

begin
  GregorianFromFixed(Fixed, GregorianYear, GregorianMonth, GregorianDay);
  Start := YearStart(GregorianYear);
  if Fixed < Start then
  begin
    Dec(GregorianYear);
    Start := YearStart(GregorianYear);
  end;
  Year := GregorianYear - 78;
  DayOfYear := Fixed - Start;
  if IsGregorianLeapYear(GregorianYear) then
    ChaitraLength := 31
  else
    ChaitraLength := 30;
  if DayOfYear < ChaitraLength then
  begin
    Month := 1;
    Day := DayOfYear + 1;
    Exit;
  end;
  Dec(DayOfYear, ChaitraLength);
  if DayOfYear < 5 * 31 then
  begin
    Month := 2 + DayOfYear div 31;
    Day := DayOfYear mod 31 + 1;
    Exit;
  end;
  Dec(DayOfYear, 5 * 31);
  Month := 7 + DayOfYear div 30;
  Day := DayOfYear mod 30 + 1;
end;

{ Japanese }

type
  TJapaneseEra = record
    Index: Integer;
    Year, Month, Day: Integer;
  end;

const
  JapaneseEras: array[0..4] of TJapaneseEra = (
    (Index: 232; Year: 1868; Month: 10; Day: 23),
    (Index: 233; Year: 1912; Month: 7; Day: 30),
    (Index: 234; Year: 1926; Month: 12; Day: 25),
    (Index: 235; Year: 1989; Month: 1; Day: 8),
    (Index: 236; Year: 2019; Month: 5; Day: 1));

procedure SetGregorianEra(var Date: TCalendarDate; GregorianYear: Int64);
begin
  Date.EraData := 'g.G';
  if GregorianYear <= 0 then
  begin
    Date.Era := 0;
    Date.Year := 1 - GregorianYear;
  end
  else
  begin
    Date.Era := 1;
    Date.Year := GregorianYear;
  end;
end;

function CalendarDateOf(const Calendar: string; EpochDay: Int64): TCalendarDate;
var
  Fixed, JulianDay, Year: Int64;
  Month, Day, Index, Ordinal: Integer;
  Key: string;
  Lunisolar: TLunisolarDate;
begin
  Result := Default(TCalendarDate);
  Result.Era := -1;
  Fixed := EpochDay + UnixFixedDay;
  JulianDay := EpochDay + UnixJulianDay;
  GregorianFromFixed(Fixed, Year, Month, Day);
  Result.Year := Year;
  Result.Month := Month;
  Result.Day := Day;
  case Calendar of
    'buddhist':
      begin
        Result.Era := 0;
        Result.EraData := 'kbuddhist.G';
        Result.Year := Year + 543;
      end;
    'roc':
      begin
        Result.EraData := 'kroc.G';
        if Year >= 1912 then
        begin
          Result.Era := 1;
          Result.Year := Year - 1911;
        end
        else
        begin
          Result.Era := 0;
          Result.Year := 1912 - Year;
        end;
      end;
    'japanese':
      begin
        SetGregorianEra(Result, Year);
        for Index := High(JapaneseEras) downto 0 do
          if Fixed >= FixedFromGregorian(JapaneseEras[Index].Year, JapaneseEras[Index].Month,
            JapaneseEras[Index].Day) then
          begin
            Result.Era := JapaneseEras[Index].Index;
            Result.EraData := 'kjapanese.G';
            Result.Year := Year - JapaneseEras[Index].Year + 1;
            Break;
          end;
      end;
    'islamic-civil', 'islamic-tbla', 'islamic-umalqura':
      begin
        if Calendar = 'islamic-tbla' then
          IslamicFromFixed(Fixed, 227014, Year, Month, Day)
        else if (Calendar <> 'islamic-umalqura') or not UmmAlQuraDateOf(EpochDay, Year, Month, Day) then
          IslamicFromFixed(Fixed, 227015, Year, Month, Day);
        Result.EraData := 'kislamic-civil.G';
        if Year >= 1 then
        begin
          Result.Era := 0;
          Result.Year := Year;
        end
        else
        begin
          Result.Era := 1;
          Result.Year := 1 - Year;
        end;
        Result.Month := Month;
        Result.Day := Day;
      end;
    'persian':
      begin
        PersianFromJulianDay(JulianDay, Year, Month, Day);
        Result.Era := 0;
        Result.EraData := 'kpersian.G';
        Result.Year := Year;
        Result.Month := Month;
        Result.Day := Day;
      end;
    'hebrew':
      begin
        HebrewFromFixed(Fixed, Year, Month, Day);
        HebrewMonthKey(Year, Month, Key, Ordinal);
        Result.Era := 0;
        Result.EraData := 'khebrew.G';
        Result.Year := Year;
        Result.Month := Ordinal;
        Result.MonthKey := Key;
        Result.Day := Day;
        Exit;
      end;
    'coptic':
      begin
        CopticFromJulianDay(JulianDay, 1824665, Year, Month, Day);
        Result.EraData := 'kcoptic.G';
        if Year > 0 then
        begin
          Result.Era := 1;
          Result.Year := Year;
        end
        else
        begin
          Result.Era := 0;
          Result.Year := 1 - Year;
        end;
        Result.Month := Month;
        Result.Day := Day;
      end;
    'ethiopic', 'ethioaa':
      begin
        CopticFromJulianDay(JulianDay, 1723856, Year, Month, Day);
        Result.EraData := 'k' + Calendar + '.G';
        if (Calendar = 'ethiopic') and (Year > 0) then
        begin
          Result.Era := 1;
          Result.Year := Year;
        end
        else
        begin
          Result.Era := 0;
          Result.Year := Year + 5500;
        end;
        Result.Month := Month;
        Result.Day := Day;
      end;
    'indian':
      begin
        IndianFromFixed(Fixed, Year, Month, Day);
        Result.Era := 0;
        Result.EraData := 'kindian.G';
        Result.Year := Year;
        Result.Month := Month;
        Result.Day := Day;
      end;
    'chinese', 'dangi':
      begin
        Lunisolar := LunisolarDateOf(EpochDay, Calendar = 'dangi');
        Result.Year := Lunisolar.YearInCycle;
        Result.RelatedYear := Lunisolar.RelatedYear;
        Result.Month := Lunisolar.Month;
        Result.LeapMonth := Lunisolar.LeapMonth;
        Result.Day := Lunisolar.Day;
      end;
  else
    SetGregorianEra(Result, Year);
  end;
  Result.MonthKey := IntToStr(Result.Month);
end;

end.
