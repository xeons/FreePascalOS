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
  The common ground of Temporal's non-ISO calendars: a calendar that is
  described by its arithmetic (where each year starts, how many months
  it has and how long they are, which month codes they carry, and its
  eras) gets every calendar operation from TArithmeticCalendar:
  CalendarISOToDate, CalendarResolveFields, CalendarDateToISO, the
  month-day reference date, CalendarDateAdd and CalendarDateUntil, as
  the Intl era and month code proposal describes them.

  Dates are handled as (arithmetic year, ordinal month, day) with day
  numbers counted from 1970-01-01 like ISODateToEpochDays.
}
unit Js.Builtins.Temporal.CalendarArithmetic;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Calendars;

type
  { How an era counts its years: forwards from its start (like CE), or
    backwards from the start of the era it precedes (like BCE). }
  TEraDirection = (edForward, edBackward);

  TEraDefinition = record
    Code: string;
    { Other names accepted for the era on input. }
    Aliases: array of string;
    Direction: TEraDirection;
    { Forward eras: year = era year + YearOffset. Backward eras:
      year = YearOffset - era year. }
    YearOffset: Int64;
    { The calendar date the era starts on; an era without a start takes
      every date the eras before it in the list do not. }
    HasStart: Boolean;
    StartYear: Int64;
    StartMonth, StartDay: Integer;
  end;

  TArithmeticCalendar = class(TCalendarSystem)
  protected
    { Newest era first; a backward era, if any, comes last. }
    Eras: array of TEraDefinition;
    { The calendar's arithmetic. }
    function StartOfYear(Year: Int64): Int64; virtual; abstract;
    function EstimateYear(EpochDays: Int64): Int64; virtual; abstract;
    function MonthsInYear(Year: Int64): Integer; virtual;
    function DaysInMonth(Year: Int64; Month: Integer): Integer; virtual; abstract;
    function DaysBeforeMonth(Year: Int64; Month: Integer): Int64; virtual;
    function InLeapYear(Year: Int64): Boolean; virtual; abstract;

    { Month codes: the code of an ordinal month, whether a code belongs
      to the calendar at all, and the ordinal month a code has in a
      year (a code missing from that year is constrained or rejected). }
    function MonthCodeOf(Year: Int64; Month: Integer): string; virtual;
    function IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean; virtual;
    function MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean; Overflow: TOverflow): Integer;
      virtual;
    { Whether an ordinal month can differ from its month code's number. }
    function HasLeapMonths: Boolean; virtual;

    function DateToEpochDays(Year: Int64; Month, Day: Integer): Int64;
    procedure EpochDaysToDate(EpochDays: Int64; out Year: Int64; out Month, Day: Integer);
    { Brings Month into Year's months, moving Year as far as needed. }
    procedure BalanceYearMonth(var Year, Month: Int64); virtual;
    function FindEra(const Name: string; out Era: TEraDefinition): Boolean;
    procedure EraOfDate(Year: Int64; Month, Day: Integer; out Era: string; out EraYear: Int64);
  private
    function MonthOfCodeText(Year: Int64; const Code: string; Overflow: TOverflow): Integer;
    function Surpasses(Sign: Integer; Year1: Int64; const Code1: string; Day1: Integer; Year2: Int64;
      Month2: Integer; const Code2: string; Day2: Integer; Years, Months: Int64): Boolean;
    function LargestNotSurpassing(Sign: Integer; Year1: Int64; const Code1: string; Day1: Integer; Year2: Int64;
      Month2: Integer; const Code2: string; Day2: Integer; Years: Int64; CountMonths: Boolean): Int64;
  public
    { Eras change within a year (Japanese), so month and day replace
      era and eraYear in with(). }
    ErasBeginMidYear: Boolean;
    { Any CycleYears consecutive years have exactly CycleMonths months. }
    CycleYears, CycleMonths: Integer;

    constructor Create(const AIdentifier: string);
    procedure AddEra(const Code: string; const Aliases: array of string; Direction: TEraDirection;
      YearOffset: Int64);
    procedure AddEraStartingOn(const Code: string; const Aliases: array of string; YearOffset, StartYear: Int64;
      StartMonth, StartDay: Integer);
    function HasEras: Boolean; override;
    function ISOToDate(const Date: TIsoDate): TCalendarDate; override;
    procedure ResolveFields(var Fields: TCalendarFields; FieldsType: TFieldsType); override;
    function DateToISO(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; override;
    function MonthDayToISOReferenceDate(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; override;
    function DateAdd(const Date: TIsoDate; const Duration: TDateDuration; Overflow: TOverflow): TIsoDate; override;
    function DateUntil(const One, Two: TIsoDate; LargestUnit: TTemporalUnit): TDateDuration; override;
    function FieldKeysToIgnore(Keys: TCalendarFieldKeys): TCalendarFieldKeys; override;
  end;

implementation

uses
  Js.Builtins.Temporal.Parser;

const
  { Years beyond this are outside every date Temporal can hold; the
    arithmetic stays exact well past it. }
  YearLimit = 2000000;
  { Days beyond this from 1970 are outside every date Temporal can hold. }
  DayLimit = Int64(1000000000);

procedure CheckYear(Year: Int64);
begin
  if Abs(Year) > YearLimit then
    ThrowRangeError('The date is outside the range Temporal supports');
end;

{ TArithmeticCalendar }

constructor TArithmeticCalendar.Create(const AIdentifier: string);
begin
  inherited Create;
  Identifier := AIdentifier;
  CycleYears := 1;
  CycleMonths := 12;
end;

procedure TArithmeticCalendar.AddEra(const Code: string; const Aliases: array of string; Direction: TEraDirection;
  YearOffset: Int64);
var
  Index: Integer;
begin
  SetLength(Eras, Length(Eras) + 1);
  Eras[High(Eras)].Code := Code;
  SetLength(Eras[High(Eras)].Aliases, Length(Aliases));
  for Index := 0 to High(Aliases) do
    Eras[High(Eras)].Aliases[Index] := Aliases[Index];
  Eras[High(Eras)].Direction := Direction;
  Eras[High(Eras)].YearOffset := YearOffset;
  Eras[High(Eras)].HasStart := False;
  Eras[High(Eras)].StartYear := 0;
  Eras[High(Eras)].StartMonth := 1;
  Eras[High(Eras)].StartDay := 1;
end;

procedure TArithmeticCalendar.AddEraStartingOn(const Code: string; const Aliases: array of string;
  YearOffset, StartYear: Int64; StartMonth, StartDay: Integer);
begin
  AddEra(Code, Aliases, edForward, YearOffset);
  Eras[High(Eras)].HasStart := True;
  Eras[High(Eras)].StartYear := StartYear;
  Eras[High(Eras)].StartMonth := StartMonth;
  Eras[High(Eras)].StartDay := StartDay;
end;

function TArithmeticCalendar.HasEras: Boolean;
begin
  Result := True;
end;

function TArithmeticCalendar.MonthsInYear(Year: Int64): Integer;
begin
  Result := CycleMonths div CycleYears;
end;

function TArithmeticCalendar.DaysBeforeMonth(Year: Int64; Month: Integer): Int64;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to Month - 1 do
    Inc(Result, DaysInMonth(Year, Index));
end;

function TArithmeticCalendar.MonthCodeOf(Year: Int64; Month: Integer): string;
begin
  Result := CreateMonthCode(Month, False);
end;

function TArithmeticCalendar.IsValidMonthCode(MonthNumber: Integer; IsLeapMonth: Boolean): Boolean;
begin
  Result := not IsLeapMonth and (MonthNumber >= 1) and (MonthNumber <= MonthsInYear(0));
end;

function TArithmeticCalendar.MonthOfCode(Year: Int64; MonthNumber: Integer; IsLeapMonth: Boolean;
  Overflow: TOverflow): Integer;
begin
  Result := MonthNumber;
end;

function TArithmeticCalendar.HasLeapMonths: Boolean;
begin
  Result := False;
end;

function TArithmeticCalendar.MonthOfCodeText(Year: Int64; const Code: string; Overflow: TOverflow): Integer;
var
  MonthNumber: Integer;
  IsLeapMonth: Boolean;
begin
  ParseMonthCodeText(Code, MonthNumber, IsLeapMonth);
  Result := MonthOfCode(Year, MonthNumber, IsLeapMonth, Overflow);
end;

function TArithmeticCalendar.DateToEpochDays(Year: Int64; Month, Day: Integer): Int64;
begin
  Result := StartOfYear(Year) + DaysBeforeMonth(Year, Month) + Day - 1;
end;

procedure TArithmeticCalendar.EpochDaysToDate(EpochDays: Int64; out Year: Int64; out Month, Day: Integer);
var
  Offset: Int64;
  Count: Integer;
begin
  Year := EstimateYear(EpochDays);
  while StartOfYear(Year + 1) <= EpochDays do
    Inc(Year);
  while StartOfYear(Year) > EpochDays do
    Dec(Year);
  Offset := EpochDays - StartOfYear(Year);
  Count := MonthsInYear(Year);
  Month := 1;
  while (Month < Count) and (DaysBeforeMonth(Year, Month + 1) <= Offset) do
    Inc(Month);
  Day := Offset - DaysBeforeMonth(Year, Month) + 1;
end;

procedure TArithmeticCalendar.BalanceYearMonth(var Year, Month: Int64);
var
  Count: Integer;
begin
  Year := Year + CycleYears * FloorDivide(Month - 1, CycleMonths);
  Month := FloorModulo(Month - 1, CycleMonths) + 1;
  Count := MonthsInYear(Year);
  while Month > Count do
  begin
    Dec(Month, Count);
    Inc(Year);
    Count := MonthsInYear(Year);
  end;
end;

function TArithmeticCalendar.FindEra(const Name: string; out Era: TEraDefinition): Boolean;
var
  Index, Alias: Integer;
begin
  for Index := 0 to High(Eras) do
  begin
    if Eras[Index].Code = Name then
    begin
      Era := Eras[Index];
      Exit(True);
    end;
    for Alias := 0 to High(Eras[Index].Aliases) do
      if Eras[Index].Aliases[Alias] = Name then
      begin
        Era := Eras[Index];
        Exit(True);
      end;
  end;
  Result := False;
end;

procedure TArithmeticCalendar.EraOfDate(Year: Int64; Month, Day: Integer; out Era: string; out EraYear: Int64);
var
  Index: Integer;
  Started: Boolean;
begin
  for Index := 0 to High(Eras) do
  begin
    if Eras[Index].Direction = edBackward then
    begin
      Era := Eras[Index].Code;
      EraYear := Eras[Index].YearOffset - Year;
      Exit;
    end;
    Started := not Eras[Index].HasStart or (Year > Eras[Index].StartYear) or
      ((Year = Eras[Index].StartYear) and ((Month > Eras[Index].StartMonth) or
      ((Month = Eras[Index].StartMonth) and (Day >= Eras[Index].StartDay))));
    if Started or (Index = High(Eras)) then
    begin
      Era := Eras[Index].Code;
      EraYear := Year - Eras[Index].YearOffset;
      Exit;
    end;
  end;
  Era := '';
  EraYear := Year;
end;

function TArithmeticCalendar.ISOToDate(const Date: TIsoDate): TCalendarDate;
var
  EpochDays, YearStart: Int64;
  Month, Day: Integer;
begin
  EpochDays := ISODateToEpochDays(Date.Year, Date.Month, Date.Day);
  EpochDaysToDate(EpochDays, Result.Year, Month, Day);
  Result.Month := Month;
  Result.Day := Day;
  Result.MonthCode := MonthCodeOf(Result.Year, Month);
  Result.HasEra := True;
  EraOfDate(Result.Year, Month, Day, Result.Era, Result.EraYear);
  Result.DayOfWeek := ISODayOfWeek(Date);
  YearStart := StartOfYear(Result.Year);
  Result.DayOfYear := EpochDays - YearStart + 1;
  Result.HasWeekOfYear := False;
  Result.WeekOfYear := 0;
  Result.YearOfWeek := 0;
  Result.DaysInWeek := 7;
  Result.DaysInMonth := DaysInMonth(Result.Year, Month);
  Result.DaysInYear := StartOfYear(Result.Year + 1) - YearStart;
  Result.MonthsInYear := MonthsInYear(Result.Year);
  Result.InLeapYear := InLeapYear(Result.Year);
end;

procedure TArithmeticCalendar.ResolveFields(var Fields: TCalendarFields; FieldsType: TFieldsType);
var
  HasYear, HasEraAndYear: Boolean;
  MonthNumber: Integer;
  IsLeapMonth: Boolean;
  Era: TEraDefinition;
  Year: Int64;
begin
  { Missing fields are TypeErrors, found before any RangeError. }
  if (ckEra in Fields.Present) <> (ckEraYear in Fields.Present) then
    ThrowTypeError('era and eraYear must be given together');
  HasYear := ckYear in Fields.Present;
  HasEraAndYear := (ckEra in Fields.Present) and (ckEraYear in Fields.Present);
  if (FieldsType in [ftDate, ftYearMonth]) and not HasYear and not HasEraAndYear then
    ThrowTypeError('year (or era and eraYear) is required');
  if (FieldsType in [ftDate, ftMonthDay]) and not (ckDay in Fields.Present) then
    ThrowTypeError('day is required');
  if not (ckMonth in Fields.Present) and not (ckMonthCode in Fields.Present) then
    ThrowTypeError('Either month or monthCode is required');
  if (FieldsType = ftMonthDay) and (ckMonth in Fields.Present) and not HasYear and not HasEraAndYear then
    ThrowTypeError('A month-day with month needs a year (or era and eraYear)');

  if ckMonthCode in Fields.Present then
  begin
    ParseMonthCodeText(Fields.MonthCode, MonthNumber, IsLeapMonth);
    if not IsValidMonthCode(MonthNumber, IsLeapMonth) then
      ThrowRangeError('The month code ' + Fields.MonthCode + ' does not exist in the ' + Identifier + ' calendar');
    if (ckMonth in Fields.Present) and not HasLeapMonths and (Fields.Month <> MonthNumber) then
      ThrowRangeError('month and monthCode do not agree');
  end;
  if HasEraAndYear then
  begin
    if not FindEra(Fields.Era, Era) then
      ThrowRangeError('The era ' + Fields.Era + ' does not exist in the ' + Identifier + ' calendar');
    if Era.Direction = edBackward then
      Year := Era.YearOffset - Fields.EraYear
    else
      Year := Fields.EraYear + Era.YearOffset;
    if HasYear and (Year <> Fields.Year) then
      ThrowRangeError('year does not agree with era and eraYear');
    Fields.Year := Year;
    Include(Fields.Present, ckYear);
  end;
end;

function TArithmeticCalendar.DateToISO(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
var
  Year, Month, Day: Int64;
  Count, MaximumDay: Integer;
begin
  Year := Fields.Year;
  CheckYear(Year);
  Count := MonthsInYear(Year);
  if ckMonthCode in Fields.Present then
  begin
    Month := MonthOfCodeText(Year, Fields.MonthCode, Overflow);
    if (ckMonth in Fields.Present) and (Fields.Month <> Month) then
      ThrowRangeError('month and monthCode do not agree');
  end
  else
  begin
    Month := Fields.Month;
    if Overflow = ofReject then
    begin
      if (Month < 1) or (Month > Count) then
        ThrowRangeError('month is out of range');
    end
    else
      Month := ConstrainToRange(Month, 1, Count);
  end;
  MaximumDay := DaysInMonth(Year, Month);
  Day := Fields.Day;
  if Overflow = ofReject then
  begin
    if (Day < 1) or (Day > MaximumDay) then
      ThrowRangeError('day is out of range');
  end
  else
    Day := ConstrainToRange(Day, 1, MaximumDay);
  Result := EpochDaysToISODate(DateToEpochDays(Year, Month, Day));
  { Dates far outside the supported range end here, before a month-day
    goes looking for its reference year. }
  if (Result.Year < MinimumYear - 1) or (Result.Year > MaximumYear + 1) then
    ThrowRangeError('The date is outside the range Temporal supports');
end;

function TArithmeticCalendar.MonthDayToISOReferenceDate(const Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
const
  { The reference date is the latest in 1900-01-01 .. 1972-12-31 with
    the month code and day, or else the earliest in 1973-01-01 ..
    2035-12-31. }
  WindowStartDays = -25567;
  ReferenceEndDays = 1095;
  WindowEndDays = 24106;
var
  Code: string;
  Day: Int64;
  Month, Longest, MonthLength: Integer;
  MonthNumber: Integer;
  IsLeapMonth: Boolean;
  Iso: TIsoDate;
  CalendarDate: TCalendarDate;
  FirstYear, LastYear, ReferenceYear, Year, Candidate: Int64;
  Found: Boolean;
  Scan: Integer;
begin
  if (ckYear in Fields.Present) or not (ckMonthCode in Fields.Present) then
  begin
    Iso := DateToISO(Fields, Overflow);
    CalendarDate := ISOToDate(Iso);
    Code := CalendarDate.MonthCode;
    Day := CalendarDate.Day;
  end
  else
  begin
    Code := Fields.MonthCode;
    Day := Fields.Day;
  end;
  ParseMonthCodeText(Code, MonthNumber, IsLeapMonth);
  EpochDaysToDate(WindowStartDays, FirstYear, Month, MonthLength);
  EpochDaysToDate(WindowEndDays, LastYear, Month, MonthLength);
  EpochDaysToDate(ReferenceEndDays, ReferenceYear, Month, MonthLength);
  { The longest the month gets, for overflow. }
  Longest := 0;
  Year := FirstYear;
  while Year <= LastYear do
  begin
    Month := MonthOfCode(Year, MonthNumber, IsLeapMonth, ofConstrain);
    if MonthCodeOf(Year, Month) = Code then
    begin
      MonthLength := DaysInMonth(Year, Month);
      if MonthLength > Longest then
        Longest := MonthLength;
    end;
    Inc(Year);
  end;
  if Longest = 0 then
    ThrowRangeError('The month code ' + Code + ' does not occur in the ' + Identifier + ' calendar');
  if Day > Longest then
  begin
    if Overflow = ofReject then
      ThrowRangeError('day is out of range');
    Day := Longest;
  end;
  for Scan := 0 to 1 do
  begin
    Found := False;
    Year := ReferenceYear;
    while (Year >= FirstYear) and (Year <= LastYear) do
    begin
      Month := MonthOfCode(Year, MonthNumber, IsLeapMonth, ofConstrain);
      if (MonthCodeOf(Year, Month) = Code) and (Day <= DaysInMonth(Year, Month)) then
      begin
        Candidate := DateToEpochDays(Year, Month, Day);
        if Scan = 0 then
          Found := (Candidate <= ReferenceEndDays) and (Candidate >= WindowStartDays)
        else
          Found := (Candidate > ReferenceEndDays) and (Candidate <= WindowEndDays);
        if Found then
          Exit(EpochDaysToISODate(Candidate));
      end;
      if Scan = 0 then
        Dec(Year)
      else
        Inc(Year);
    end;
  end;
  ThrowRangeError('No reference year has the month code ' + Code + ' with that day');
end;

function TArithmeticCalendar.DateAdd(const Date: TIsoDate; const Duration: TDateDuration;
  Overflow: TOverflow): TIsoDate;
var
  Year, Month, Days: Int64;
  StartMonth, Day, MaximumDay: Integer;
  Code: string;
begin
  EpochDaysToDate(ISODateToEpochDays(Date.Year, Date.Month, Date.Day), Year, StartMonth, Day);
  Code := MonthCodeOf(Year, StartMonth);
  Year := Year + Duration.Years;
  CheckYear(Year);
  Month := Int64(MonthOfCodeText(Year, Code, Overflow)) + Duration.Months;
  BalanceYearMonth(Year, Month);
  CheckYear(Year);
  MaximumDay := DaysInMonth(Year, Month);
  if Day > MaximumDay then
  begin
    if Overflow = ofReject then
      ThrowRangeError('The day does not exist in the resulting month');
    Day := MaximumDay;
  end;
  Days := DateToEpochDays(Year, Month, Day);
  if (Abs(Duration.Days) > DayLimit) or (Abs(Duration.Weeks) > DayLimit) then
    ThrowRangeError('The date is outside the range Temporal supports');
  Days := Days + Duration.Days + 7 * Duration.Weeks;
  if Abs(Days) > DayLimit then
    ThrowRangeError('The date is outside the range Temporal supports');
  Result := EpochDaysToISODate(Days);
end;

function CompareSurpasses(Sign: Integer; Year: Int64; const Month: string; Day: Int64; TargetYear: Int64;
  const TargetMonth: string; TargetDay: Int64): Boolean;
begin
  if Year <> TargetYear then
    Result := Sign * (Year - TargetYear) > 0
  else if Month <> TargetMonth then
    Result := Sign * CompareStr(Month, TargetMonth) > 0
  else if Day <> TargetDay then
    Result := Sign * (Day - TargetDay) > 0
  else
    Result := False;
end;

function CompareSurpassesOrdinal(Sign: Integer; Year, Month, Day, TargetYear, TargetMonth,
  TargetDay: Int64): Boolean;
begin
  if Year <> TargetYear then
    Result := Sign * (Year - TargetYear) > 0
  else if Month <> TargetMonth then
    Result := Sign * (Month - TargetMonth) > 0
  else if Day <> TargetDay then
    Result := Sign * (Day - TargetDay) > 0
  else
    Result := False;
end;

function TArithmeticCalendar.Surpasses(Sign: Integer; Year1: Int64; const Code1: string; Day1: Integer;
  Year2: Int64; Month2: Integer; const Code2: string; Day2: Integer; Years, Months: Int64): Boolean;
var
  Year, Month: Int64;
begin
  Year := Year1 + Years;
  if CompareSurpasses(Sign, Year, Code1, Day1, Year2, Code2, Day2) then
    Exit(True);
  { Then with the month code as it is in that year (Adar I becomes Adar
    outside leap years), the months added, and the day left as it was. }
  Month := Int64(MonthOfCodeText(Year, Code1, ofConstrain)) + Months;
  BalanceYearMonth(Year, Month);
  Result := CompareSurpassesOrdinal(Sign, Year, Month, Day1, Year2, Month2, Day2);
end;

{ The largest count (of years, or of months after Years years) in the
  direction of Sign that does not go past the second date; the test is
  monotonic, so a doubling search followed by bisection finds it. }
function TArithmeticCalendar.LargestNotSurpassing(Sign: Integer; Year1: Int64; const Code1: string; Day1: Integer;
  Year2: Int64; Month2: Integer; const Code2: string; Day2: Integer; Years: Int64; CountMonths: Boolean): Int64;

  function Beyond(Count: Int64): Boolean;
  begin
    if CountMonths then
      Result := Surpasses(Sign, Year1, Code1, Day1, Year2, Month2, Code2, Day2, Years, Count)
    else
      Result := Surpasses(Sign, Year1, Code1, Day1, Year2, Month2, Code2, Day2, Count, 0);
  end;

var
  Good, Bad, Step, Middle: Int64;
begin
  Good := 0;
  Step := 1;
  while not Beyond(Good + Sign * Step) do
  begin
    Good := Good + Sign * Step;
    Step := Step * 2;
  end;
  Bad := Good + Sign * Step;
  while Abs(Bad - Good) > 1 do
  begin
    Middle := Good + (Bad - Good) div 2;
    if Beyond(Middle) then
      Bad := Middle
    else
      Good := Middle;
  end;
  Result := Good;
end;

function TArithmeticCalendar.DateUntil(const One, Two: TIsoDate; LargestUnit: TTemporalUnit): TDateDuration;
var
  Days1, Days2: Int64;
  Year1, Year2, Year, Month: Int64;
  Month1, Day1, Month2, Day2, Day, MaximumDay: Integer;
  Code1, Code2: string;
  Sign: Integer;
begin
  Result := DateDuration(0, 0, 0, 0);
  Days1 := ISODateToEpochDays(One.Year, One.Month, One.Day);
  Days2 := ISODateToEpochDays(Two.Year, Two.Month, Two.Day);
  if LargestUnit in [tuWeek, tuDay] then
  begin
    Result.Days := Days2 - Days1;
    if LargestUnit = tuWeek then
    begin
      Result.Weeks := Result.Days div 7;
      Result.Days := Result.Days mod 7;
    end;
    Exit;
  end;
  Sign := -CompareISODate(One, Two);
  if Sign = 0 then
    Exit;
  EpochDaysToDate(Days1, Year1, Month1, Day1);
  EpochDaysToDate(Days2, Year2, Month2, Day2);
  Code1 := MonthCodeOf(Year1, Month1);
  Code2 := MonthCodeOf(Year2, Month2);
  if LargestUnit = tuYear then
    Result.Years := LargestNotSurpassing(Sign, Year1, Code1, Day1, Year2, Month2, Code2, Day2, 0, False);
  Result.Months := LargestNotSurpassing(Sign, Year1, Code1, Day1, Year2, Month2, Code2, Day2, Result.Years, True);
  Year := Year1 + Result.Years;
  Month := Int64(MonthOfCodeText(Year, Code1, ofConstrain)) + Result.Months;
  BalanceYearMonth(Year, Month);
  Day := Day1;
  MaximumDay := DaysInMonth(Year, Month);
  if Day > MaximumDay then
    Day := MaximumDay;
  Result.Days := Days2 - DateToEpochDays(Year, Month, Day);
end;

function TArithmeticCalendar.FieldKeysToIgnore(Keys: TCalendarFieldKeys): TCalendarFieldKeys;
begin
  Result := inherited FieldKeysToIgnore(Keys);
  if Keys * [ckEra, ckEraYear, ckYear] <> [] then
    Result := Result + [ckEra, ckEraYear, ckYear];
  if ErasBeginMidYear and (Keys * [ckMonth, ckMonthCode, ckDay] <> []) then
    Result := Result + [ckEra, ckEraYear];
end;

end.
