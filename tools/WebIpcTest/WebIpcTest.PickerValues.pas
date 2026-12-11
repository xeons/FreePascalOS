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
}

{
  WebIpcTest: the values form control pickers read and write
  (WebView.PickerValues): dates, months, ISO weeks across year ends,
  times with and without seconds, datetime-local, colours, and accept
  attributes as file dialog filters.
}
unit WebIpcTest.PickerValues;

{$mode objfpc}
{$H+}

interface

procedure RunPickerValueChecks;

implementation

uses
  SysUtils,
  TestChecks,
  WebView.PickerValues;

procedure CheckDates;
var
  Parts: TDateParts;
  Year, Month: LongInt;
begin
  Check(ParseDateValue('2026-12-11', Parts) and (Parts.Year = 2026) and (Parts.Month = 12) and (Parts.Day = 11),
    'picker: a date is read');
  Check(not ParseDateValue('2026-02-30', Parts), 'picker: February 30 is no date');
  Check(ParseDateValue('2024-02-29', Parts), 'picker: a leap day is a date');
  Check(not ParseDateValue('2026-1-5', Parts), 'picker: a date needs its digits');
  Parts.Year := 987;
  Parts.Month := 3;
  Parts.Day := 4;
  Check(DateValueText(Parts) = '0987-03-04', 'picker: a date is written with four year digits');
  Check(ParseMonthValue('2026-07', Year, Month) and (Year = 2026) and (Month = 7), 'picker: a month is read');
  Check(not ParseMonthValue('2026-13', Year, Month), 'picker: month 13 is no month');
  Check(MonthValueText(2026, 7) = '2026-07', 'picker: a month is written');
end;

procedure CheckWeeks;
var
  Parts: TDateParts;
  Year, Week: LongInt;
begin
  Parts.Year := 2026;
  Parts.Month := 12;
  Parts.Day := 11;
  IsoWeekOfDate(Parts, Year, Week);
  Check((Year = 2026) and (Week = 50), 'picker: 2026-12-11 is in week 50');
  { 2027-01-01 is a Friday: still week 53 of 2026. }
  Parts.Year := 2027;
  Parts.Month := 1;
  Parts.Day := 1;
  IsoWeekOfDate(Parts, Year, Week);
  Check((Year = 2026) and (Week = 53), 'picker: 2027-01-01 is in week 53 of 2026');
  { 2024-12-30 is a Monday: week 1 of 2025. }
  Parts.Year := 2024;
  Parts.Month := 12;
  Parts.Day := 30;
  IsoWeekOfDate(Parts, Year, Week);
  Check((Year = 2025) and (Week = 1), 'picker: 2024-12-30 is in week 1 of 2025');
  Parts := MondayOfIsoWeek(2026, 1);
  Check((Parts.Year = 2025) and (Parts.Month = 12) and (Parts.Day = 29), 'picker: week 1 of 2026 starts 2025-12-29');
  Check(ParseWeekValue('2026-W53', Year, Week) and (Week = 53), 'picker: 2026 has a week 53');
  Check(not ParseWeekValue('2025-W53', Year, Week), 'picker: 2025 has no week 53');
  Check(WeekValueText(2026, 5) = '2026-W05', 'picker: a week is written');
end;

procedure CheckTimes;
var
  Time: TTimeParts;
  Date: TDateParts;
begin
  Check(ParseTimeValue('13:45', Time) and (Time.Hour = 13) and (Time.Minute = 45) and (Time.Second = 0),
    'picker: a time is read');
  Check(ParseTimeValue('07:05:09', Time) and (Time.Second = 9), 'picker: a time with seconds is read');
  Check(not ParseTimeValue('24:00', Time), 'picker: 24:00 is no time');
  Time.Hour := 9;
  Time.Minute := 3;
  Time.Second := 0;
  Check(TimeValueText(Time, False) = '09:03', 'picker: a time without seconds');
  Check(TimeValueText(Time, True) = '09:03:00', 'picker: a time with seconds asked for');
  Check(StepWantsSeconds('1') and StepWantsSeconds('30') and not StepWantsSeconds('60') and
    not StepWantsSeconds('900') and not StepWantsSeconds(''), 'picker: steps under a minute want seconds');
  Check(ParseDateTimeValue('2026-12-11T08:30', Date, Time) and (Date.Day = 11) and (Time.Minute = 30),
    'picker: datetime-local is read');
  Check(DateTimeValueText(Date, Time, False) = '2026-12-11T08:30', 'picker: datetime-local is written');
end;

procedure CheckColorsAndFiles;
var
  Rgb: LongWord;
begin
  Check(ParseColorValue('#3366Cc', Rgb) and (Rgb = $3366CC), 'picker: a colour is read');
  Check(not ParseColorValue('red', Rgb), 'picker: only simple colours');
  Check(ColorValueText($00ABCDEF) = '#abcdef', 'picker: a colour is written in lower case');
  Check(AcceptFilterList('') = '', 'picker: no accept, no filter');
  Check(AcceptFilterList('.PDF, image/png') = 'Accepted files|*.pdf;*.png|All files|*',
    'picker: accept as a filter');
  Check(Pos('*.jpg', AcceptFilterList('image/*')) > 0, 'picker: image/* takes JPEG files');
  Check(AcceptFilterList('application/x-unknown') = '', 'picker: an unknown type filters nothing');
  Check(MediaTypeOfFileName('Photo.JPG') = 'image/jpeg', 'picker: a file''s type from its name');
  Check(FormPickerKindOf('datetime-local') = FormPickerDateTime, 'picker: datetime-local has a picker');
  Check(IsFieldPicker(FormPickerWeek) and not IsFieldPicker(FormPickerFile), 'picker: field pickers');
end;

procedure RunPickerValueChecks;
begin
  CheckDates;
  CheckWeeks;
  CheckTimes;
  CheckColorsAndFiles;
end;

end.
