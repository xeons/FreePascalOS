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
  The Umm al-Qura calendar of Saudi Arabia (islamic-umalqura) for the
  years 1300 to 1600 AH (1882 to 2174), from the month lengths of ICU's
  islamcal.cpp (UMALQURA_MONTHLENGTH), Copyright (C) 2016 and later
  Unicode, Inc. and others, under the Unicode License v3
  (https://www.unicode.org/license.txt):

  Permission is hereby granted, free of charge, to any person obtaining
  a copy of data files and any associated documentation (the "Data
  Files") or software and any associated documentation (the "Software")
  to deal in the Data Files or Software without restriction, including
  without limitation the rights to use, copy, modify, merge, publish,
  distribute, and/or sell copies of the Data Files or Software, and to
  permit persons to whom the Data Files or Software are furnished to do
  so, provided that either (a) this copyright and permission notice
  appear with all copies of the Data Files or Software, or (b) this
  copyright and permission notice appear in associated Documentation.

  THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF
  ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
  WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
  NONINFRINGEMENT OF THIRD PARTY RIGHTS.

  Each year is a 12-bit word, the first month in the highest bit: a set
  bit is a 30-day month, a clear one 29 days. 1 Muharram 1300 is the
  same day in the tabular civil calendar (1882-11-12), and the day after
  the table ends is 1 Muharram 1601 in it too, so outside the table the
  calendar is the civil one, as ICU does it.
}
unit Js.Intl.UmmAlQura;

{$mode objfpc}{$H+}

interface

const
  UmmAlQuraFirstYear = 1300;
  UmmAlQuraLastYear = 1600;

{ Whether the table has Year. }
function InUmmAlQuraTable(Year: Int64): Boolean;
{ The first day of a year of the table, or of the one after it, in days
  since 1970-01-01. }
function UmmAlQuraYearStart(Year: Int64): Int64;
{ 29 or 30 for a month (1..12) of a year of the table. }
function UmmAlQuraMonthLength(Year: Int64; Month: Integer): Integer;
function UmmAlQuraDaysBeforeMonth(Year: Int64; Month: Integer): Integer;
{ The date of a day the table covers; False for one outside it. }
function UmmAlQuraDateOf(EpochDay: Int64; out Year: Int64; out Month, Day: Integer): Boolean;

implementation

const
  { 1 Muharram 1300 (1882-11-12) in days since 1970-01-01. }
  FirstYearStart = -31826;
  MonthLengthBits: array[UmmAlQuraFirstYear..UmmAlQuraLastYear] of Word = (
    { 1300 } $0AAA, $0D54, $0EC9, $06D4, $06EA, $036C, $0AAD, $0555, $06A9, $0792,
    { 1310 } $0BA9, $05D4, $0ADA, $055C, $0D2D, $0695, $074A, $0B54, $0B6A, $05AD,
    { 1320 } $04AE, $0A4F, $0517, $068B, $06A5, $0AD5, $02D6, $095B, $049D, $0A4D,
    { 1330 } $0D26, $0D95, $05AC, $09B6, $02BA, $0A5B, $052B, $0A95, $06CA, $0AE9,
    { 1340 } $02F4, $0976, $02B6, $0956, $0ACA, $0BA4, $0BD2, $05D9, $02DC, $096D,
    { 1350 } $054D, $0AA5, $0B52, $0BA5, $05B4, $09B6, $0557, $0297, $054B, $06A3,
    { 1360 } $0752, $0B65, $056A, $0AAB, $052B, $0C95, $0D4A, $0DA5, $05CA, $0AD6,
    { 1370 } $0957, $04AB, $094B, $0AA5, $0B52, $0B6A, $0575, $0276, $08B7, $045B,
    { 1380 } $0555, $05A9, $05B4, $09DA, $04DD, $026E, $0936, $0AAA, $0D54, $0DB2,
    { 1390 } $05D5, $02DA, $095B, $04AB, $0A55, $0B49, $0B64, $0B71, $05B4, $0AB5,
    { 1400 } $0A55, $0D25, $0E92, $0EC9, $06D4, $0AE9, $096B, $04AB, $0A93, $0D49,
    { 1410 } $0DA4, $0DB2, $0AB9, $04BA, $0A5B, $052B, $0A95, $0B2A, $0B55, $055C,
    { 1420 } $04BD, $023D, $091D, $0A95, $0B4A, $0B5A, $056D, $02B6, $093B, $049B,
    { 1430 } $0655, $06A9, $0754, $0B6A, $056C, $0AAD, $0555, $0B29, $0B92, $0BA9,
    { 1440 } $05D4, $0ADA, $055A, $0AAB, $0595, $0749, $0764, $0BAA, $05B5, $02B6,
    { 1450 } $0A56, $0E4D, $0B25, $0B52, $0B6A, $05AD, $02AE, $092F, $0497, $064B,
    { 1460 } $06A5, $06AC, $0AD6, $055D, $049D, $0A4D, $0D16, $0D95, $05AA, $05B5,
    { 1470 } $02DA, $095B, $04AD, $0595, $06CA, $06E4, $0AEA, $04F5, $02B6, $0956,
    { 1480 } $0AAA, $0B54, $0BD2, $05D9, $02EA, $096D, $04AD, $0A95, $0B4A, $0BA5,
    { 1490 } $05B2, $09B5, $04D6, $0A97, $0547, $0693, $0749, $0B55, $056A, $0A6B,
    { 1500 } $052B, $0A8B, $0D46, $0DA3, $05CA, $0AD6, $04DB, $026B, $094B, $0AA5,
    { 1510 } $0B52, $0B69, $0575, $0176, $08B7, $025B, $052B, $0565, $05B4, $09DA,
    { 1520 } $04ED, $016D, $08B6, $0AA6, $0D52, $0DA9, $05D4, $0ADA, $095B, $04AB,
    { 1530 } $0653, $0729, $0762, $0BA9, $05B2, $0AB5, $0555, $0B25, $0D92, $0EC9,
    { 1540 } $06D2, $0AE9, $056B, $04AB, $0A55, $0D29, $0D54, $0DAA, $09B5, $04BA,
    { 1550 } $0A3B, $049B, $0A4D, $0AAA, $0AD5, $02DA, $095D, $045E, $0A2E, $0C9A,
    { 1560 } $0D55, $06B2, $06B9, $04BA, $0A5D, $052D, $0A95, $0B52, $0BA8, $0BB4,
    { 1570 } $05B9, $02DA, $095A, $0B4A, $0DA4, $0ED1, $06E8, $0B6A, $056D, $0535,
    { 1580 } $0695, $0D4A, $0DA8, $0DD4, $06DA, $055B, $029D, $062B, $0B15, $0B4A,
    { 1590 } $0B95, $05AA, $0AAE, $092E, $0C8F, $0527, $0695, $06AA, $0AD6, $055D,
    { 1600 } $029D);

var
  { The first day of each year, and of the year after the last. }
  YearStarts: array[UmmAlQuraFirstYear..UmmAlQuraLastYear + 1] of Int64;

function InUmmAlQuraTable(Year: Int64): Boolean;
begin
  Result := (Year >= UmmAlQuraFirstYear) and (Year <= UmmAlQuraLastYear);
end;

function UmmAlQuraYearStart(Year: Int64): Int64;
begin
  Result := YearStarts[Year];
end;

function UmmAlQuraMonthLength(Year: Int64; Month: Integer): Integer;
begin
  if MonthLengthBits[Year] and (1 shl (12 - Month)) <> 0 then
    Result := 30
  else
    Result := 29;
end;

function UmmAlQuraDaysBeforeMonth(Year: Int64; Month: Integer): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to Month - 1 do
    Inc(Result, UmmAlQuraMonthLength(Year, Index));
end;

function UmmAlQuraDateOf(EpochDay: Int64; out Year: Int64; out Month, Day: Integer): Boolean;
var
  Low, High, Middle: Int64;
  Offset: Integer;
begin
  Year := 0;
  Month := 0;
  Day := 0;
  Result := (EpochDay >= YearStarts[UmmAlQuraFirstYear]) and (EpochDay < YearStarts[UmmAlQuraLastYear + 1]);
  if not Result then
    Exit;
  Low := UmmAlQuraFirstYear;
  High := UmmAlQuraLastYear;
  while Low < High do
  begin
    Middle := (Low + High + 1) div 2;
    if YearStarts[Middle] <= EpochDay then
      Low := Middle
    else
      High := Middle - 1;
  end;
  Year := Low;
  Offset := EpochDay - YearStarts[Year];
  Month := 1;
  while (Month < 12) and (Offset >= UmmAlQuraMonthLength(Year, Month)) do
  begin
    Dec(Offset, UmmAlQuraMonthLength(Year, Month));
    Inc(Month);
  end;
  Day := Offset + 1;
end;

procedure ComputeYearStarts;
var
  Year: Integer;
begin
  YearStarts[UmmAlQuraFirstYear] := FirstYearStart;
  for Year := UmmAlQuraFirstYear to UmmAlQuraLastYear do
    YearStarts[Year + 1] := YearStarts[Year] + UmmAlQuraDaysBeforeMonth(Year, 13);
end;

initialization
  ComputeYearStarts;
end.
