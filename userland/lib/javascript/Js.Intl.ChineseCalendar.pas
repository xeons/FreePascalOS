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
  The Chinese and Korean (dangi) lunisolar calendars, computed from the
  sun and the moon as the modern rules have them: a month starts on the
  day (in Beijing, or Seoul, time) of a new moon; the eleventh month
  holds the winter solstice; in a year of thirteen months between two
  solstices the first month without a major solar term (a multiple of
  30 degrees of the sun's longitude) is the leap month, numbered as the
  month before it. Years count in cycles of sixty from 2637 BCE.

  The sun's apparent longitude is the low-precision theory of Meeus'
  Astronomical Algorithms (chapter 25, about 0.01 degree), the new moons
  his chapter 49 series (seconds), Delta T the polynomial fits of
  Espenak and Meeus.
}
unit Js.Intl.ChineseCalendar;

{$mode objfpc}{$H+}

interface

type
  TLunisolarDate = record
    { Elapsed years since the epoch: the year in its cycle is
      ((Elapsed - 1) mod 60) + 1. }
    Elapsed: Int64;
    YearInCycle: Integer;
    { The Gregorian year in which the year starts. }
    RelatedYear: Int64;
    Month: Integer;
    LeapMonth: Boolean;
    Day: Integer;
  end;

{ The date of a day (days since 1970-01-01); Korean for dangi. }
function LunisolarDateOf(EpochDay: Int64; Korean: Boolean): TLunisolarDate;

{ For Temporal's chinese and dangi calendars, which lay out whole years.
  The first day of the year whose sui (winter solstice to winter
  solstice) holds Day: the new moon after the eleventh month's next,
  or the one after that when a leap month comes between. }
function LunisolarNewYearInSui(Day: Int64; Korean: Boolean): Int64;
{ The first day of the month after the one Day is in. }
function NextLunisolarMonthStart(Day: Int64; Korean: Boolean): Int64;
{ Whether the month starting on MonthStart is a leap month. }
function IsLunisolarLeapMonth(MonthStart: Int64; Korean: Boolean): Boolean;

implementation

uses
  Math;

const
  MeanSynodicMonth = 29.530588861;
  MeanTropicalYear = 365.242189;
  { The Julian day of 1970-01-01 at 0h. }
  UnixJulianMidnight = 2440587.5;
  { 2637 BCE February 15 (proleptic Gregorian), the first day of the
    first cycle, in days since 1970-01-01. }
  ChineseEpochDay = -1682262;

function FloorDivide(Numerator, Denominator: Int64): Int64;
begin
  Result := Numerator div Denominator;
  if (Numerator mod Denominator <> 0) and ((Numerator < 0) <> (Denominator < 0)) then
    Dec(Result);
end;

{ 1..Modulus. }
function AdjustedModulo(Value, Modulus: Int64): Int64;
begin
  Result := Value - FloorDivide(Value - 1, Modulus) * Modulus;
end;

function Radians(Degrees: Double): Double;
begin
  Result := Degrees * Pi / 180;
end;

function NormalizedDegrees(Degrees: Double): Double;
begin
  Result := Degrees - 360 * Floor(Degrees / 360);
end;

{ Delta T (TT - UT) in days for a decimal year. }
function DeltaT(Year: Double): Double;
var
  T, Seconds: Double;
begin
  if Year < 1900 then
  begin
    T := (Year - 1820) / 100;
    Seconds := -20 + 32 * T * T;
  end
  else if Year < 1920 then
  begin
    T := Year - 1900;
    Seconds := -2.79 + 1.494119 * T - 0.0598939 * T * T + 0.0061966 * T * T * T - 0.000197 * T * T * T * T;
  end
  else if Year < 1941 then
  begin
    T := Year - 1920;
    Seconds := 21.20 + 0.84493 * T - 0.076100 * T * T + 0.0020936 * T * T * T;
  end
  else if Year < 1961 then
  begin
    T := Year - 1950;
    Seconds := 29.07 + 0.407 * T - T * T / 233 + T * T * T / 2547;
  end
  else if Year < 1986 then
  begin
    T := Year - 1975;
    Seconds := 45.45 + 1.067 * T - T * T / 260 - T * T * T / 718;
  end
  else if Year < 2005 then
  begin
    T := Year - 2000;
    Seconds := 63.86 + 0.3345 * T - 0.060374 * T * T + 0.0017275 * T * T * T + 0.000651814 * T * T * T * T +
      0.00002373599 * T * T * T * T * T;
  end
  else if Year < 2050 then
  begin
    T := Year - 2000;
    Seconds := 62.92 + 0.32217 * T + 0.005589 * T * T;
  end
  else if Year < 2150 then
    Seconds := -20 + 32 * Sqr((Year - 1820) / 100) - 0.5628 * (2150 - Year)
  else
    Seconds := -20 + 32 * Sqr((Year - 1820) / 100);
  Result := Seconds / 86400;
end;

function DecimalYear(JulianDay: Double): Double;
begin
  Result := 2000 + (JulianDay - 2451545.0) / 365.25;
end;

{ The sun's apparent longitude (degrees) at a moment (Julian day, UT). }
function SolarLongitude(JulianDay: Double): Double;
var
  T, MeanLongitude, MeanAnomaly, Center, Omega: Double;
begin
  T := (JulianDay + DeltaT(DecimalYear(JulianDay)) - 2451545.0) / 36525;
  MeanLongitude := 280.46646 + 36000.76983 * T + 0.0003032 * T * T;
  MeanAnomaly := Radians(357.52911 + 35999.05029 * T - 0.0001537 * T * T);
  Center := (1.914602 - 0.004817 * T - 0.000014 * T * T) * Sin(MeanAnomaly) +
    (0.019993 - 0.000101 * T) * Sin(2 * MeanAnomaly) + 0.000289 * Sin(3 * MeanAnomaly);
  Omega := Radians(125.04 - 1934.136 * T);
  Result := NormalizedDegrees(MeanLongitude + Center - 0.00569 - 0.00478 * Sin(Omega));
end;

{ The moment (Julian day, UT) of the k-th new moon (0: 2000 January 6). }
function NewMoonMoment(K: Int64): Double;
var
  T, Moment, E, M, MoonAnomaly, F, Omega, Correction, Planetary: Double;
begin
  T := K / 1236.85;
  Moment := 2451550.09766 + MeanSynodicMonth * K + 0.00015437 * T * T - 0.000000150 * T * T * T +
    0.00000000073 * T * T * T * T;
  E := 1 - 0.002516 * T - 0.0000074 * T * T;
  M := Radians(2.5534 + 29.10535670 * K - 0.0000014 * T * T - 0.00000011 * T * T * T);
  MoonAnomaly := Radians(201.5643 + 385.81693528 * K + 0.0107582 * T * T + 0.00001238 * T * T * T -
    0.000000058 * T * T * T * T);
  F := Radians(160.7108 + 390.67050284 * K - 0.0016118 * T * T - 0.00000227 * T * T * T +
    0.000000011 * T * T * T * T);
  Omega := Radians(124.7746 - 1.56375588 * K + 0.0020672 * T * T + 0.00000215 * T * T * T);
  Correction := -0.40720 * Sin(MoonAnomaly) + 0.17241 * E * Sin(M) + 0.01608 * Sin(2 * MoonAnomaly) +
    0.01039 * Sin(2 * F) + 0.00739 * E * Sin(MoonAnomaly - M) - 0.00514 * E * Sin(MoonAnomaly + M) +
    0.00208 * E * E * Sin(2 * M) - 0.00111 * Sin(MoonAnomaly - 2 * F) - 0.00057 * Sin(MoonAnomaly + 2 * F) +
    0.00056 * E * Sin(2 * MoonAnomaly + M) - 0.00042 * Sin(3 * MoonAnomaly) + 0.00042 * E * Sin(M + 2 * F) +
    0.00038 * E * Sin(M - 2 * F) - 0.00024 * E * Sin(2 * MoonAnomaly - M) - 0.00017 * Sin(Omega) -
    0.00007 * Sin(MoonAnomaly + 2 * M) + 0.00004 * Sin(2 * MoonAnomaly - 2 * F) + 0.00004 * Sin(3 * M) +
    0.00003 * Sin(MoonAnomaly + M - 2 * F) + 0.00003 * Sin(2 * MoonAnomaly + 2 * F) -
    0.00003 * Sin(MoonAnomaly + M + 2 * F) + 0.00003 * Sin(MoonAnomaly - M + 2 * F) -
    0.00002 * Sin(MoonAnomaly - M - 2 * F) - 0.00002 * Sin(3 * MoonAnomaly + M) +
    0.00002 * Sin(4 * MoonAnomaly);
  Planetary := 0.000325 * Sin(Radians(299.77 + 0.107408 * K - 0.009173 * T * T)) +
    0.000165 * Sin(Radians(251.88 + 0.016321 * K)) + 0.000164 * Sin(Radians(251.83 + 26.651886 * K)) +
    0.000126 * Sin(Radians(349.42 + 36.412478 * K)) + 0.000110 * Sin(Radians(84.66 + 18.206239 * K)) +
    0.000062 * Sin(Radians(141.74 + 53.303771 * K)) + 0.000060 * Sin(Radians(207.14 + 2.453732 * K)) +
    0.000056 * Sin(Radians(154.84 + 7.306860 * K)) + 0.000047 * Sin(Radians(34.52 + 27.261239 * K)) +
    0.000042 * Sin(Radians(207.19 + 0.121824 * K)) + 0.000040 * Sin(Radians(291.34 + 1.844379 * K)) +
    0.000037 * Sin(Radians(161.72 + 24.198154 * K)) + 0.000035 * Sin(Radians(239.56 + 25.513099 * K)) +
    0.000023 * Sin(Radians(331.55 + 3.592518 * K));
  Moment := Moment + Correction + Planetary;
  Result := Moment - DeltaT(DecimalYear(Moment));
end;

{ The zone the calendar's days are in, in days east of UTC, at a moment. }
function ZoneOffset(JulianDay: Double; Korean: Boolean): Double;
var
  Year: Double;
begin
  Year := DecimalYear(JulianDay);
  if not Korean then
  begin
    { Beijing's mean time before 1929, China Standard Time after. }
    if Year < 1929 then
      Result := (1397 / 180) / 24
    else
      Result := 8 / 24;
    Exit;
  end;
  { Seoul's mean time, then the Korean standard times. }
  if Year < 1908 then
    Result := (3809 / 450) / 24
  else if Year < 1912 then
    Result := 8.5 / 24
  else if Year < 1954.22 then
    Result := 9 / 24
  else if Year < 1961.61 then
    Result := 8.5 / 24
  else
    Result := 9 / 24;
end;

{ The local day (days since 1970-01-01) of a moment. }
function LocalDay(JulianDay: Double; Korean: Boolean): Int64;
begin
  Result := Floor(JulianDay - UnixJulianMidnight + ZoneOffset(JulianDay, Korean));
end;

{ The moment (UT) a local day starts. }
function DayStart(Day: Int64; Korean: Boolean): Double;
var
  Moment: Double;
begin
  Moment := Day + UnixJulianMidnight;
  Result := Moment - ZoneOffset(Moment, Korean);
end;

{ The local day of the k-th new moon. }
function NewMoonDay(K: Int64; Korean: Boolean): Int64;
begin
  Result := LocalDay(NewMoonMoment(K), Korean);
end;

{ The index of the last new moon whose day is before Day. }
function NewMoonIndexBefore(Day: Int64; Korean: Boolean): Int64;
begin
  Result := Floor((DayStart(Day, Korean) - 2451550.09766) / MeanSynodicMonth) + 1;
  while NewMoonDay(Result, Korean) >= Day do
    Dec(Result);
  while NewMoonDay(Result + 1, Korean) < Day do
    Inc(Result);
end;

function NewMoonBefore(Day: Int64; Korean: Boolean): Int64;
begin
  Result := NewMoonDay(NewMoonIndexBefore(Day, Korean), Korean);
end;

function NewMoonOnOrAfter(Day: Int64; Korean: Boolean): Int64;
begin
  Result := NewMoonDay(NewMoonIndexBefore(Day, Korean) + 1, Korean);
end;

{ The moment (UT) the sun reaches a longitude, near an estimate. }
function SolarLongitudeMoment(Longitude, Estimate: Double): Double;
var
  Iteration: Integer;
  Difference: Double;
begin
  Result := Estimate;
  for Iteration := 1 to 12 do
  begin
    Difference := NormalizedDegrees(Longitude - SolarLongitude(Result) + 180) - 180;
    Result := Result + Difference * MeanTropicalYear / 360;
    if Abs(Difference) < 0.000001 then
      Break;
  end;
end;

{ The local day of the winter solstice on or before a day. }
function WinterSolsticeOnOrBefore(Day: Int64; Korean: Boolean): Int64;
var
  Estimate: Double;
begin
  { December 21 of the day's year, then of the year before. }
  Estimate := UnixJulianMidnight + Day;
  Estimate := Estimate - NormalizedDegrees(SolarLongitude(Estimate) - 270) * MeanTropicalYear / 360;
  Result := LocalDay(SolarLongitudeMoment(270, Estimate), Korean);
  if Result > Day then
    Result := LocalDay(SolarLongitudeMoment(270, Estimate - MeanTropicalYear), Korean);
end;

{ The major solar term (1..12) at the start of a local day. }
function MajorSolarTerm(Day: Int64; Korean: Boolean): Integer;
begin
  Result := AdjustedModulo(2 + Floor(SolarLongitude(DayStart(Day, Korean)) / 30), 12);
end;

{ Whether the month starting on a day has no major solar term. }
function HasNoMajorTerm(MonthStart: Int64; Korean: Boolean): Boolean;
begin
  Result := MajorSolarTerm(MonthStart, Korean) = MajorSolarTerm(NewMoonOnOrAfter(MonthStart + 1, Korean), Korean);
end;

{ Whether a month from First to Month (month starts) lacks a major term. }
function HasPriorLeapMonth(First, Month: Int64; Korean: Boolean): Boolean;
var
  Current: Int64;
begin
  Current := Month;
  while Current >= First do
  begin
    if HasNoMajorTerm(Current, Korean) then
      Exit(True);
    Current := NewMoonBefore(Current, Korean);
  end;
  Result := False;
end;

function LunisolarNewYearInSui(Day: Int64; Korean: Boolean): Int64;
var
  Solstice, NextSolstice, Month12, Month13, NextMonth11: Int64;
begin
  Solstice := WinterSolsticeOnOrBefore(Day, Korean);
  NextSolstice := WinterSolsticeOnOrBefore(Solstice + 370, Korean);
  Month12 := NewMoonOnOrAfter(Solstice + 1, Korean);
  Month13 := NewMoonOnOrAfter(Month12 + 1, Korean);
  NextMonth11 := NewMoonBefore(NextSolstice + 1, Korean);
  if (Round((NextMonth11 - Month12) / MeanSynodicMonth) = 12) and
    (HasNoMajorTerm(Month12, Korean) or HasNoMajorTerm(Month13, Korean)) then
    Result := NewMoonOnOrAfter(Month13 + 1, Korean)
  else
    Result := Month13;
end;

function NextLunisolarMonthStart(Day: Int64; Korean: Boolean): Int64;
begin
  Result := NewMoonOnOrAfter(Day + 1, Korean);
end;

function IsLunisolarLeapMonth(MonthStart: Int64; Korean: Boolean): Boolean;
begin
  Result := LunisolarDateOf(MonthStart, Korean).LeapMonth;
end;

function LunisolarDateOf(EpochDay: Int64; Korean: Boolean): TLunisolarDate;
var
  Solstice, NextSolstice, Month12, NextMonth11, MonthStart: Int64;
  LeapYear, Prior: Boolean;
  Months: Integer;
begin
  Result := Default(TLunisolarDate);
  Solstice := WinterSolsticeOnOrBefore(EpochDay, Korean);
  NextSolstice := WinterSolsticeOnOrBefore(Solstice + 370, Korean);
  Month12 := NewMoonOnOrAfter(Solstice + 1, Korean);
  NextMonth11 := NewMoonBefore(NextSolstice + 1, Korean);
  MonthStart := NewMoonBefore(EpochDay + 1, Korean);
  LeapYear := Round((NextMonth11 - Month12) / MeanSynodicMonth) = 12;
  Months := Round((MonthStart - Month12) / MeanSynodicMonth);
  Prior := LeapYear and HasPriorLeapMonth(Month12, MonthStart, Korean);
  if Prior then
    Dec(Months);
  Result.Month := AdjustedModulo(Months, 12);
  Result.LeapMonth := LeapYear and HasNoMajorTerm(MonthStart, Korean) and
    not HasPriorLeapMonth(Month12, NewMoonBefore(MonthStart, Korean), Korean);
  Result.Elapsed := Floor(1.5 - Result.Month / 12 + (EpochDay - ChineseEpochDay) / MeanTropicalYear);
  Result.YearInCycle := AdjustedModulo(Result.Elapsed, 60);
  Result.RelatedYear := Result.Elapsed - 2637;
  Result.Day := EpochDay - MonthStart + 1;
end;

end.
