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
  Temporal's calendars: the fields a calendar reads and writes, and the
  calendar operations of the specification (CalendarISOToDate,
  CalendarResolveFields, CalendarDateToISO, CalendarDateAdd,
  CalendarDateUntil, CalendarMergeFields and the FromFields
  operations).

  Each calendar is a TCalendarSystem; the ISO 8601 calendar lives here,
  the others register themselves from their own units
  (RegisterCalendarSystem). A calendar travels as its identifier.
}
unit Js.Builtins.Temporal.Calendars;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones;

type
  { The calendar fields, in the alphabetical order PrepareCalendarFields
    reads them in. }
  TCalendarFieldKey = (ckDay, ckEra, ckEraYear, ckHour, ckMicrosecond, ckMillisecond, ckMinute, ckMonth,
    ckMonthCode, ckNanosecond, ckOffset, ckSecond, ckTimeZone, ckYear);
  TCalendarFieldKeys = set of TCalendarFieldKey;

  TCalendarFields = record
    Present: TCalendarFieldKeys;
    Day, EraYear, Hour, Microsecond, Millisecond, Minute, Month, Nanosecond, Second, Year: Int64;
    Era, MonthCode, Offset: string;
    TimeZone: TTimeZone;
  end;

  TFieldsType = (ftDate, ftYearMonth, ftMonthDay);

  { CalendarISOToDate's Calendar Date Record. }
  TCalendarDate = record
    HasEra: Boolean;
    Era: string;
    EraYear: Int64;
    Year, Month, Day: Int64;
    MonthCode: string;
    DayOfWeek, DayOfYear: Integer;
    HasWeekOfYear: Boolean;
    WeekOfYear: Integer;
    YearOfWeek: Int64;
    DaysInWeek, DaysInMonth, DaysInYear, MonthsInYear: Integer;
    InLeapYear: Boolean;
  end;

  TDateDuration = record
    Years, Months, Weeks, Days: Int64;
  end;

  TCalendarSystem = class
  public
    Identifier: string;
    { Whether era and eraYear are fields of the calendar. }
    function HasEras: Boolean; virtual;
    function ISOToDate(const Date: TIsoDate): TCalendarDate; virtual; abstract;
    procedure ResolveFields(var Fields: TCalendarFields; FieldsType: TFieldsType); virtual; abstract;
    function DateToISO(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; virtual; abstract;
    function MonthDayToISOReferenceDate(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
      virtual; abstract;
    function DateAdd(const Date: TIsoDate; const Duration: TDateDuration; Overflow: TOverflow): TIsoDate;
      virtual; abstract;
    function DateUntil(const One, Two: TIsoDate; LargestUnit: TTemporalUnit): TDateDuration; virtual; abstract;
    function FieldKeysToIgnore(Keys: TCalendarFieldKeys): TCalendarFieldKeys; virtual;
  end;

  TIsoCalendar = class(TCalendarSystem)
  public
    function ISOToDate(const Date: TIsoDate): TCalendarDate; override;
    procedure ResolveFields(var Fields: TCalendarFields; FieldsType: TFieldsType); override;
    function DateToISO(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; override;
    function MonthDayToISOReferenceDate(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate; override;
    function DateAdd(const Date: TIsoDate; const Duration: TDateDuration; Overflow: TOverflow): TIsoDate; override;
    function DateUntil(const One, Two: TIsoDate; LargestUnit: TTemporalUnit): TDateDuration; override;
  end;

const
  IsoCalendarName = 'iso8601';

procedure RegisterCalendarSystem(System: TCalendarSystem);
function CalendarSystemOf(const Calendar: string): TCalendarSystem;
{ CanonicalizeCalendar: the calendar type's canonical form; RangeError
  for calendars not supported. }
function CanonicalizeCalendar(const Identifier: string): string;
function CalendarEquals(const One, Two: string): Boolean;
{ The calendar identifiers supported, sorted. }
function AvailableCalendars: TStringArray;

function EmptyFields: TCalendarFields;
function DateDuration(Years, Months, Weeks, Days: Int64): TDateDuration;
function DateDurationSign(const Duration: TDateDuration): Integer;

function CalendarISOToDate(const Calendar: string; const Date: TIsoDate): TCalendarDate;
function CalendarHasEras(const Calendar: string): Boolean;
function CalendarDateFromFields(const Calendar: string; var Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
function CalendarYearMonthFromFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
function CalendarMonthDayFromFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
function CalendarDateAdd(const Calendar: string; const Date: TIsoDate; const Duration: TDateDuration;
  Overflow: TOverflow): TIsoDate;
function CalendarDateUntil(const Calendar: string; const One, Two: TIsoDate;
  LargestUnit: TTemporalUnit): TDateDuration;
function CalendarMergeFields(const Calendar: string; const Fields, Additional: TCalendarFields): TCalendarFields;
function ISODateToFields(const Calendar: string; const Date: TIsoDate; FieldsType: TFieldsType): TCalendarFields;

{ Shared by the solar calendars: merges month and monthCode into a
  month number, checking they agree. MonthsInYear bounds the month when
  Overflow is given. }
procedure ResolveMonthOfSolarCalendar(var Fields: TCalendarFields; MonthsInYear: Integer; ExtraMonthCode13: Boolean;
  HasOverflow: Boolean; Overflow: TOverflow);

implementation

uses
  Js.Builtins.Temporal.Parser;

var
  Systems: array of TCalendarSystem;

{ TCalendarSystem }

function TCalendarSystem.HasEras: Boolean;
begin
  Result := False;
end;

function TCalendarSystem.FieldKeysToIgnore(Keys: TCalendarFieldKeys): TCalendarFieldKeys;
begin
  Result := Keys;
  if ckMonth in Keys then
    Include(Result, ckMonthCode);
  if ckMonthCode in Keys then
    Include(Result, ckMonth);
end;

procedure ResolveMonthOfSolarCalendar(var Fields: TCalendarFields; MonthsInYear: Integer; ExtraMonthCode13: Boolean;
  HasOverflow: Boolean; Overflow: TOverflow);
var
  MonthNumber: Integer;
  IsLeapMonth: Boolean;
begin
  if not (ckMonthCode in Fields.Present) then
  begin
    if not (ckMonth in Fields.Present) then
      ThrowTypeError('Either month or monthCode is required');
    if HasOverflow then
    begin
      if Overflow = ofReject then
      begin
        if (Fields.Month < 1) or (Fields.Month > MonthsInYear) then
          ThrowRangeError('month is out of range');
      end
      else
        Fields.Month := ConstrainToRange(Fields.Month, 1, MonthsInYear);
    end;
    Fields.MonthCode := CreateMonthCode(Fields.Month, False);
    Include(Fields.Present, ckMonthCode);
    Exit;
  end;
  ParseMonthCodeText(Fields.MonthCode, MonthNumber, IsLeapMonth);
  if IsLeapMonth or (MonthNumber < 1) or ((MonthNumber > 12) and not (ExtraMonthCode13 and (MonthNumber = 13))) then
    ThrowRangeError('The month code ' + Fields.MonthCode + ' does not exist in the calendar');
  if (ckMonth in Fields.Present) and (Fields.Month <> MonthNumber) then
    ThrowRangeError('month and monthCode do not agree');
  Fields.Month := MonthNumber;
  Include(Fields.Present, ckMonth);
end;

{ TIsoCalendar }

function TIsoCalendar.ISOToDate(const Date: TIsoDate): TCalendarDate;
var
  Week: Integer;
  WeekYear: Int64;
begin
  Result.HasEra := False;
  Result.Era := '';
  Result.EraYear := 0;
  Result.Year := Date.Year;
  Result.Month := Date.Month;
  Result.Day := Date.Day;
  Result.MonthCode := CreateMonthCode(Date.Month, False);
  Result.DayOfWeek := ISODayOfWeek(Date);
  Result.DayOfYear := ISODayOfYear(Date);
  ISOWeekOfYear(Date, Week, WeekYear);
  Result.HasWeekOfYear := True;
  Result.WeekOfYear := Week;
  Result.YearOfWeek := WeekYear;
  Result.DaysInWeek := 7;
  Result.DaysInMonth := ISODaysInMonth(Date.Year, Date.Month);
  Result.InLeapYear := IsLeapYear(Date.Year);
  if Result.InLeapYear then
    Result.DaysInYear := 366
  else
    Result.DaysInYear := 365;
  Result.MonthsInYear := 12;
end;

procedure TIsoCalendar.ResolveFields(var Fields: TCalendarFields; FieldsType: TFieldsType);
begin
  if (FieldsType in [ftDate, ftYearMonth]) and not (ckYear in Fields.Present) then
    ThrowTypeError('year is required');
  if (FieldsType in [ftDate, ftMonthDay]) and not (ckDay in Fields.Present) then
    ThrowTypeError('day is required');
  ResolveMonthOfSolarCalendar(Fields, 12, False, False, ofConstrain);
end;

function TIsoCalendar.DateToISO(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
begin
  Result := RegulateISODate(Fields.Year, Fields.Month, Fields.Day, Overflow);
end;

function TIsoCalendar.MonthDayToISOReferenceDate(const Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
var
  Year: Int64;
begin
  Year := 1972;
  if ckYear in Fields.Present then
    Year := Fields.Year;
  Result := RegulateISODate(Year, Fields.Month, Fields.Day, Overflow);
  Result.Year := 1972;
end;

function TIsoCalendar.DateAdd(const Date: TIsoDate; const Duration: TDateDuration; Overflow: TOverflow): TIsoDate;
var
  Year, Month: Int64;
begin
  Year := Date.Year + Duration.Years;
  Month := Date.Month + Duration.Months;
  BalanceISOYearMonth(Year, Month);
  { Years this far out are outside every range. }
  if Abs(Year) > 1000000 then
    ThrowRangeError('The date is outside the range Temporal supports');
  Result := RegulateISODate(Year, Month, Date.Day, Overflow);
  Result := AddDaysToISODate(Result, Duration.Days + 7 * Duration.Weeks);
end;

function CompareSurpasses(Sign: Integer; Year, Month, Day: Int64; const Target: TIsoDate): Boolean;
begin
  if Year <> Target.Year then
    Result := Sign * (Year - Target.Year) > 0
  else if Month <> Target.Month then
    Result := Sign * (Month - Target.Month) > 0
  else if Day <> Target.Day then
    Result := Sign * (Day - Target.Day) > 0
  else
    Result := False;
end;

function ISODateSurpasses(Sign: Integer; const Base: TIsoDate; Years, Months: Int64; const Target: TIsoDate): Boolean;
var
  Year, Month: Int64;
begin
  Year := Base.Year + Years;
  if CompareSurpasses(Sign, Year, Base.Month, Base.Day, Target) then
    Exit(True);
  if Months = 0 then
    Exit(False);
  Month := Base.Month + Months;
  BalanceISOYearMonth(Year, Month);
  Result := CompareSurpasses(Sign, Year, Month, Base.Day, Target);
end;

function TIsoCalendar.DateUntil(const One, Two: TIsoDate; LargestUnit: TTemporalUnit): TDateDuration;
var
  Sign: Integer;
  Candidate, Year, Month: Int64;
  Constrained: TIsoDate;
begin
  Sign := -CompareISODate(One, Two);
  Result := DateDuration(0, 0, 0, 0);
  if Sign = 0 then
    Exit;
  if LargestUnit in [tuYear, tuMonth] then
  begin
    Candidate := Two.Year - One.Year;
    if Candidate <> 0 then
      Dec(Candidate, Sign);
    while not ISODateSurpasses(Sign, One, Candidate, 0, Two) do
    begin
      Result.Years := Candidate;
      Inc(Candidate, Sign);
    end;
    Candidate := Sign;
    while not ISODateSurpasses(Sign, One, Result.Years, Candidate, Two) do
    begin
      Result.Months := Candidate;
      Inc(Candidate, Sign);
    end;
    if LargestUnit = tuMonth then
    begin
      Inc(Result.Months, Result.Years * 12);
      Result.Years := 0;
    end;
  end;
  Year := One.Year + Result.Years;
  Month := One.Month + Result.Months;
  BalanceISOYearMonth(Year, Month);
  Constrained := RegulateISODate(Year, Month, One.Day, ofConstrain);
  Result.Days := ISODateToEpochDays(Two.Year, Two.Month, Two.Day) -
    ISODateToEpochDays(Constrained.Year, Constrained.Month, Constrained.Day);
  if LargestUnit = tuWeek then
  begin
    Result.Weeks := Result.Days div 7;
    Result.Days := Result.Days mod 7;
  end;
end;

{ The registry }

procedure RegisterCalendarSystem(System: TCalendarSystem);
begin
  SetLength(Systems, Length(Systems) + 1);
  Systems[High(Systems)] := System;
end;

function CalendarSystemOf(const Calendar: string): TCalendarSystem;
var
  Index: Integer;
begin
  for Index := 0 to High(Systems) do
    if Systems[Index].Identifier = Calendar then
      Exit(Systems[Index]);
  Result := Systems[0];
end;

function CanonicalizeCalendar(const Identifier: string): string;
var
  Lower: string;
  Index: Integer;
begin
  Lower := AsciiLowercase(Identifier);
  if Lower = 'islamicc' then
    Lower := 'islamic-civil'
  else if Lower = 'ethiopic-amete-alem' then
    Lower := 'ethioaa';
  for Index := 0 to High(Systems) do
    if Systems[Index].Identifier = Lower then
      Exit(Lower);
  ThrowRangeError('Unknown calendar: ' + Identifier);
end;

function CalendarEquals(const One, Two: string): Boolean;
begin
  Result := One = Two;
end;

function AvailableCalendars: TStringArray;
var
  Index, Slot: Integer;
  Name: string;
begin
  Result := nil;
  SetLength(Result, Length(Systems));
  for Index := 0 to High(Systems) do
    Result[Index] := Systems[Index].Identifier;
  for Index := 1 to High(Result) do
  begin
    Name := Result[Index];
    Slot := Index;
    while (Slot > 0) and (CompareStr(Result[Slot - 1], Name) > 0) do
    begin
      Result[Slot] := Result[Slot - 1];
      Dec(Slot);
    end;
    Result[Slot] := Name;
  end;
end;

{ Operations }

function EmptyFields: TCalendarFields;
begin
  Result.Present := [];
  Result.Day := 0;
  Result.EraYear := 0;
  Result.Hour := 0;
  Result.Microsecond := 0;
  Result.Millisecond := 0;
  Result.Minute := 0;
  Result.Month := 0;
  Result.Nanosecond := 0;
  Result.Second := 0;
  Result.Year := 0;
  Result.Era := '';
  Result.MonthCode := '';
  Result.Offset := '';
  Result.TimeZone.Identifier := '';
  Result.TimeZone.IsOffset := False;
  Result.TimeZone.OffsetMinutes := 0;
  Result.TimeZone.Zone := nil;
end;

function DateDuration(Years, Months, Weeks, Days: Int64): TDateDuration;
begin
  Result.Years := Years;
  Result.Months := Months;
  Result.Weeks := Weeks;
  Result.Days := Days;
end;

function DateDurationSign(const Duration: TDateDuration): Integer;
begin
  if Duration.Years <> 0 then
    Exit(Ord(Duration.Years > 0) * 2 - 1);
  if Duration.Months <> 0 then
    Exit(Ord(Duration.Months > 0) * 2 - 1);
  if Duration.Weeks <> 0 then
    Exit(Ord(Duration.Weeks > 0) * 2 - 1);
  if Duration.Days <> 0 then
    Exit(Ord(Duration.Days > 0) * 2 - 1);
  Result := 0;
end;

function CalendarISOToDate(const Calendar: string; const Date: TIsoDate): TCalendarDate;
begin
  Result := CalendarSystemOf(Calendar).ISOToDate(Date);
end;

function CalendarHasEras(const Calendar: string): Boolean;
begin
  Result := CalendarSystemOf(Calendar).HasEras;
end;

function CalendarDateFromFields(const Calendar: string; var Fields: TCalendarFields; Overflow: TOverflow): TIsoDate;
var
  System: TCalendarSystem;
begin
  System := CalendarSystemOf(Calendar);
  System.ResolveFields(Fields, ftDate);
  Result := System.DateToISO(Fields, Overflow);
  CheckISODateLimits(Result);
end;

function CalendarYearMonthFromFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
var
  System: TCalendarSystem;
begin
  System := CalendarSystemOf(Calendar);
  System.ResolveFields(Fields, ftYearMonth);
  Fields.Day := 1;
  Include(Fields.Present, ckDay);
  Result := System.DateToISO(Fields, Overflow);
  CheckISOYearMonthLimits(Result);
end;

function CalendarMonthDayFromFields(const Calendar: string; var Fields: TCalendarFields;
  Overflow: TOverflow): TIsoDate;
var
  System: TCalendarSystem;
begin
  System := CalendarSystemOf(Calendar);
  System.ResolveFields(Fields, ftMonthDay);
  Result := System.MonthDayToISOReferenceDate(Fields, Overflow);
  CheckISODateLimits(Result);
end;

function CalendarDateAdd(const Calendar: string; const Date: TIsoDate; const Duration: TDateDuration;
  Overflow: TOverflow): TIsoDate;
begin
  Result := CalendarSystemOf(Calendar).DateAdd(Date, Duration, Overflow);
  CheckISODateLimits(Result);
end;

function CalendarDateUntil(const Calendar: string; const One, Two: TIsoDate;
  LargestUnit: TTemporalUnit): TDateDuration;
begin
  if CompareISODate(One, Two) = 0 then
    Exit(DateDuration(0, 0, 0, 0));
  Result := CalendarSystemOf(Calendar).DateUntil(One, Two, LargestUnit);
end;

function CalendarMergeFields(const Calendar: string; const Fields, Additional: TCalendarFields): TCalendarFields;
const
  CalendarKeys = [ckEra, ckEraYear, ckYear, ckMonth, ckMonthCode, ckDay, ckHour, ckMinute, ckSecond,
    ckMillisecond, ckMicrosecond, ckNanosecond, ckOffset, ckTimeZone];
var
  Ignored: TCalendarFieldKeys;
  Key: TCalendarFieldKey;
  Taken: TCalendarFieldKeys;
begin
  Ignored := CalendarSystemOf(Calendar).FieldKeysToIgnore(Additional.Present * CalendarKeys);
  Result := Fields;
  Taken := (Fields.Present * CalendarKeys) - Ignored;
  Result.Present := Taken;
  for Key := Low(TCalendarFieldKey) to High(TCalendarFieldKey) do
    if Key in Additional.Present then
    begin
      Include(Result.Present, Key);
      case Key of
        ckDay: Result.Day := Additional.Day;
        ckEra: Result.Era := Additional.Era;
        ckEraYear: Result.EraYear := Additional.EraYear;
        ckHour: Result.Hour := Additional.Hour;
        ckMicrosecond: Result.Microsecond := Additional.Microsecond;
        ckMillisecond: Result.Millisecond := Additional.Millisecond;
        ckMinute: Result.Minute := Additional.Minute;
        ckMonth: Result.Month := Additional.Month;
        ckMonthCode: Result.MonthCode := Additional.MonthCode;
        ckNanosecond: Result.Nanosecond := Additional.Nanosecond;
        ckOffset: Result.Offset := Additional.Offset;
        ckSecond: Result.Second := Additional.Second;
        ckTimeZone: Result.TimeZone := Additional.TimeZone;
        ckYear: Result.Year := Additional.Year;
      end;
    end;
end;

function ISODateToFields(const Calendar: string; const Date: TIsoDate; FieldsType: TFieldsType): TCalendarFields;
var
  CalendarDate: TCalendarDate;
begin
  CalendarDate := CalendarISOToDate(Calendar, Date);
  Result := EmptyFields;
  Result.MonthCode := CalendarDate.MonthCode;
  Include(Result.Present, ckMonthCode);
  if FieldsType in [ftMonthDay, ftDate] then
  begin
    Result.Day := CalendarDate.Day;
    Include(Result.Present, ckDay);
  end;
  if FieldsType in [ftYearMonth, ftDate] then
  begin
    Result.Year := CalendarDate.Year;
    Include(Result.Present, ckYear);
  end;
end;

procedure FreeSystems;
var
  Index: Integer;
begin
  for Index := 0 to High(Systems) do
    Systems[Index].Free;
  SetLength(Systems, 0);
end;

var
  Iso: TIsoCalendar;

initialization
  Iso := TIsoCalendar.Create;
  Iso.Identifier := IsoCalendarName;
  RegisterCalendarSystem(Iso);

finalization
  FreeSystems;
end.
