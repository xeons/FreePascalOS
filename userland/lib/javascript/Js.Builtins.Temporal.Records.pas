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
  The records Temporal computes with, and ISO 8601 calendar arithmetic.

  Dates and times are kept as plain records (ISO Date, Time and ISO
  Date-Time Records of the specification), epoch nanoseconds as 128-bit
  integers. The arithmetic follows the specification's abstract
  operations (ISODateToEpochDays, BalanceISODateTime, RegulateISODate,
  the range checks of the Instant and PlainDateTime limits).

  Errors are raised as Pascal exceptions (ETemporalError, or
  ETemporalPending when a script's exception is already pending in the
  realm) and turned into thrown values where a built-in function is
  entered (Js.Builtins.Temporal.Objects), so the algorithms read like
  the specification's steps.
}
unit Js.Builtins.Temporal.Records;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Objects,
  Js.Builtins.Temporal.Numbers;

type
  { A thrown error of the given kind, made into an Error object at the
    built-in's entry. }
  ETemporalError = class(Exception)
  public
    Kind: TJsErrorKind;
    constructor CreateKind(AKind: TJsErrorKind; const Text: string);
  end;
  { The realm already holds the exception (a script's getter threw). }
  ETemporalPending = class(Exception);

  TIsoDate = record
    Year, Month, Day: Int64;
  end;

  TTimeRecord = record
    Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64;
    { Days carried over by balancing (BalanceTime's [[Days]]). }
    Days: Int64;
  end;

  TIsoDateTime = record
    Date: TIsoDate;
    Time: TTimeRecord;
  end;

  TTemporalUnit = (tuYear, tuMonth, tuWeek, tuDay, tuHour, tuMinute, tuSecond, tuMillisecond, tuMicrosecond,
    tuNanosecond);

  TOverflow = (ofConstrain, ofReject);
  TDisambiguation = (dbCompatible, dbEarlier, dbLater, dbReject);
  TOffsetOption = (ooPrefer, ooUse, ooIgnore, ooReject);

const
  NanosecondsPerSecond = Int64(1000000000);
  NanosecondsPerMinute = Int64(60) * NanosecondsPerSecond;
  NanosecondsPerHour = Int64(3600) * NanosecondsPerSecond;
  NanosecondsPerDay = Int64(86400) * NanosecondsPerSecond;
  { The length of each time unit in nanoseconds (days as 24 hours). }
  UnitNanoseconds: array[TTemporalUnit] of Int64 = (0, 0, 0, NanosecondsPerDay, NanosecondsPerHour,
    NanosecondsPerMinute, NanosecondsPerSecond, 1000000, 1000, 1);
  UnitSingular: array[TTemporalUnit] of string = ('year', 'month', 'week', 'day', 'hour', 'minute', 'second',
    'millisecond', 'microsecond', 'nanosecond');
  UnitPlural: array[TTemporalUnit] of string = ('years', 'months', 'weeks', 'days', 'hours', 'minutes',
    'seconds', 'milliseconds', 'microseconds', 'nanoseconds');
  MinimumYear = -271821;
  MaximumYear = 275760;

procedure ThrowRangeError(const Text: string);
procedure ThrowTypeError(const Text: string);

{ The epoch nanoseconds limits (±10^8 days). }
function MaximumEpochNanoseconds: TTemporalInteger;
function MinimumEpochNanoseconds: TTemporalInteger;
function IsValidEpochNanoseconds(const Value: TTemporalInteger): Boolean;
procedure CheckEpochNanoseconds(const Value: TTemporalInteger);

function FloorDivide(A, B: Int64): Int64;
function FloorModulo(A, B: Int64): Int64;

function IsLeapYear(Year: Int64): Boolean;
function ISODaysInMonth(Year, Month: Int64): Integer;
function IsValidISODate(Year, Month, Day: Int64): Boolean;
function IsValidTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): Boolean;
function MakeIsoDate(Year, Month, Day: Int64): TIsoDate;
function MakeTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;
function MakeDateTime(const Date: TIsoDate; const Time: TTimeRecord): TIsoDateTime;
function MidnightTime: TTimeRecord;
function NoonTime: TTimeRecord;
{ CreateISODateRecord / CreateTimeRecord: RangeError when invalid. }
function CreateIsoDate(Year, Month, Day: Int64): TIsoDate;
function CreateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;

function ISODateToEpochDays(Year, Month, Day: Int64): Int64;
function EpochDaysToISODate(Days: Int64): TIsoDate;
{ Monday 1 to Sunday 7. }
function ISODayOfWeek(const Date: TIsoDate): Integer;
function ISODayOfYear(const Date: TIsoDate): Integer;
procedure ISOWeekOfYear(const Date: TIsoDate; out Week: Integer; out Year: Int64);

procedure BalanceISOYearMonth(var Year, Month: Int64);
function AddDaysToISODate(const Date: TIsoDate; Days: Int64): TIsoDate;
function BalanceTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;
function BalanceISODateTime(Year, Month, Day, Hour, Minute, Second, Millisecond, Microsecond,
  Nanosecond: Int64): TIsoDateTime;
function ConstrainToRange(Value, Minimum, Maximum: Int64): Int64;
function RegulateISODate(Year, Month, Day: Int64; Overflow: TOverflow): TIsoDate;
function RegulateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64;
  Overflow: TOverflow): TTimeRecord;

function TimeToNanoseconds(const Time: TTimeRecord): Int64;
function GetUTCEpochNanoseconds(const DateTime: TIsoDateTime): TTemporalInteger;
function GetISOPartsFromEpoch(const EpochNanoseconds: TTemporalInteger): TIsoDateTime;
{ Epoch milliseconds, floored. }
function EpochMillisecondsOf(const EpochNanoseconds: TTemporalInteger): Double;

function CompareISODate(const A, B: TIsoDate): Integer;
function CompareTime(const A, B: TTimeRecord): Integer;
function CompareISODateTime(const A, B: TIsoDateTime): Integer;

{ The range checks. }
procedure CheckISODaysRange(const Date: TIsoDate);
function ISODateTimeWithinLimits(const DateTime: TIsoDateTime): Boolean;
procedure CheckISODateTimeLimits(const DateTime: TIsoDateTime);
procedure CheckISODateLimits(const Date: TIsoDate);
procedure CheckISOYearMonthLimits(const Date: TIsoDate);

function LargerUnit(A, B: TTemporalUnit): TTemporalUnit; inline;
function IsCalendarUnit(AUnit: TTemporalUnit): Boolean; inline;
function IsDateUnit(AUnit: TTemporalUnit): Boolean; inline;

{ Clamps a Number that is an integer to +-10^15, a range the records'
  arithmetic cannot overflow: values that far out are out of every
  range anyway, but keep their remainder by 400 so that a year keeps
  whether it is a leap year (PlainMonthDay only uses the year for
  that). }
function ClampToInt64(Value: Double): Int64;

implementation

uses
  Math;

constructor ETemporalError.CreateKind(AKind: TJsErrorKind; const Text: string);
begin
  inherited Create(Text);
  Kind := AKind;
end;

procedure ThrowRangeError(const Text: string);
begin
  raise ETemporalError.CreateKind(ekRange, Text);
end;

procedure ThrowTypeError(const Text: string);
begin
  raise ETemporalError.CreateKind(ekType, Text);
end;

function MaximumEpochNanoseconds: TTemporalInteger;
begin
  Result := WideInteger(NanosecondsPerDay) * 100000000;
end;

function MinimumEpochNanoseconds: TTemporalInteger;
begin
  Result := -MaximumEpochNanoseconds;
end;

function IsValidEpochNanoseconds(const Value: TTemporalInteger): Boolean;
begin
  Result := (Value >= MinimumEpochNanoseconds) and (Value <= MaximumEpochNanoseconds);
end;

procedure CheckEpochNanoseconds(const Value: TTemporalInteger);
begin
  if not IsValidEpochNanoseconds(Value) then
    ThrowRangeError('The date is outside the range Temporal supports');
end;

function FloorDivide(A, B: Int64): Int64;
begin
  Result := A div B;
  if ((A mod B) <> 0) and ((A < 0) <> (B < 0)) then
    Dec(Result);
end;

function FloorModulo(A, B: Int64): Int64;
begin
  Result := A mod B;
  if (Result <> 0) and ((Result < 0) <> (B < 0)) then
    Inc(Result, B);
end;

function IsLeapYear(Year: Int64): Boolean;
begin
  Result := (Year mod 4 = 0) and ((Year mod 100 <> 0) or (Year mod 400 = 0));
end;

function ISODaysInMonth(Year, Month: Int64): Integer;
const
  Lengths: array[1..12] of Integer = (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31);
begin
  Result := Lengths[Month];
  if (Month = 2) and IsLeapYear(Year) then
    Result := 29;
end;

function IsValidISODate(Year, Month, Day: Int64): Boolean;
begin
  Result := (Month >= 1) and (Month <= 12) and (Day >= 1) and (Day <= ISODaysInMonth(Year, Month));
end;

function IsValidTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): Boolean;
begin
  Result := (Hour >= 0) and (Hour <= 23) and (Minute >= 0) and (Minute <= 59) and (Second >= 0) and
    (Second <= 59) and (Millisecond >= 0) and (Millisecond <= 999) and (Microsecond >= 0) and
    (Microsecond <= 999) and (Nanosecond >= 0) and (Nanosecond <= 999);
end;

function MakeIsoDate(Year, Month, Day: Int64): TIsoDate;
begin
  Result.Year := Year;
  Result.Month := Month;
  Result.Day := Day;
end;

function MakeTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;
begin
  Result.Hour := Hour;
  Result.Minute := Minute;
  Result.Second := Second;
  Result.Millisecond := Millisecond;
  Result.Microsecond := Microsecond;
  Result.Nanosecond := Nanosecond;
  Result.Days := 0;
end;

function MakeDateTime(const Date: TIsoDate; const Time: TTimeRecord): TIsoDateTime;
begin
  Result.Date := Date;
  Result.Time := Time;
end;

function MidnightTime: TTimeRecord;
begin
  Result := MakeTime(0, 0, 0, 0, 0, 0);
end;

function NoonTime: TTimeRecord;
begin
  Result := MakeTime(12, 0, 0, 0, 0, 0);
end;

function CreateIsoDate(Year, Month, Day: Int64): TIsoDate;
begin
  if not IsValidISODate(Year, Month, Day) then
    ThrowRangeError('Invalid ISO date');
  Result := MakeIsoDate(Year, Month, Day);
end;

function CreateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;
begin
  if not IsValidTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond) then
    ThrowRangeError('Invalid time');
  Result := MakeTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond);
end;

function ISODateToEpochDays(Year, Month, Day: Int64): Int64;
var
  ShiftedYear, ShiftedMonth, Era, YearOfEra, DayOfYear, DayOfEra: Int64;
begin
  Year := Year + FloorDivide(Month - 1, 12);
  Month := FloorModulo(Month - 1, 12) + 1;
  { Years counted from March, so that the leap day ends the year. }
  ShiftedYear := Year;
  ShiftedMonth := Month - 3;
  if ShiftedMonth < 0 then
  begin
    Dec(ShiftedYear);
    Inc(ShiftedMonth, 12);
  end;
  Era := FloorDivide(ShiftedYear, 400);
  YearOfEra := ShiftedYear - Era * 400;
  DayOfYear := (153 * ShiftedMonth + 2) div 5 + Day - 1;
  DayOfEra := YearOfEra * 365 + YearOfEra div 4 - YearOfEra div 100 + DayOfYear;
  Result := Era * 146097 + DayOfEra - 719468;
end;

function EpochDaysToISODate(Days: Int64): TIsoDate;
var
  Shifted, Era, DayOfEra, YearOfEra, DayOfYear, ShiftedMonth: Int64;
begin
  Shifted := Days + 719468;
  Era := FloorDivide(Shifted, 146097);
  DayOfEra := Shifted - Era * 146097;
  YearOfEra := (DayOfEra - DayOfEra div 1460 + DayOfEra div 36524 - DayOfEra div 146096) div 365;
  DayOfYear := DayOfEra - (365 * YearOfEra + YearOfEra div 4 - YearOfEra div 100);
  ShiftedMonth := (5 * DayOfYear + 2) div 153;
  Result.Day := DayOfYear - (153 * ShiftedMonth + 2) div 5 + 1;
  if ShiftedMonth < 10 then
    Result.Month := ShiftedMonth + 3
  else
    Result.Month := ShiftedMonth - 9;
  Result.Year := YearOfEra + Era * 400;
  if Result.Month <= 2 then
    Inc(Result.Year);
end;

function ISODayOfWeek(const Date: TIsoDate): Integer;
begin
  { 1970-01-01 was a Thursday. }
  Result := FloorModulo(ISODateToEpochDays(Date.Year, Date.Month, Date.Day) + 3, 7) + 1;
end;

function ISODayOfYear(const Date: TIsoDate): Integer;
begin
  Result := ISODateToEpochDays(Date.Year, Date.Month, Date.Day) - ISODateToEpochDays(Date.Year, 1, 1) + 1;
end;

procedure ISOWeekOfYear(const Date: TIsoDate; out Week: Integer; out Year: Int64);
var
  DayOfYear, DayOfWeek, WeeksInYear: Integer;

  function WeeksIn(AYear: Int64): Integer;
  var
    January1, December31: Integer;
  begin
    January1 := ISODayOfWeek(MakeIsoDate(AYear, 1, 1));
    December31 := ISODayOfWeek(MakeIsoDate(AYear, 12, 31));
    if (January1 = 4) or (December31 = 4) then
      Result := 53
    else
      Result := 52;
  end;

begin
  DayOfYear := ISODayOfYear(Date);
  DayOfWeek := ISODayOfWeek(Date);
  Week := (DayOfYear - DayOfWeek + 10) div 7;
  Year := Date.Year;
  if Week < 1 then
  begin
    Year := Date.Year - 1;
    Week := WeeksIn(Year);
  end
  else
  begin
    WeeksInYear := WeeksIn(Date.Year);
    if Week > WeeksInYear then
    begin
      Week := 1;
      Year := Date.Year + 1;
    end;
  end;
end;

procedure BalanceISOYearMonth(var Year, Month: Int64);
begin
  Year := Year + FloorDivide(Month - 1, 12);
  Month := FloorModulo(Month - 1, 12) + 1;
end;

function AddDaysToISODate(const Date: TIsoDate; Days: Int64): TIsoDate;
var
  Year, Month: Int64;
begin
  Year := Date.Year;
  Month := Date.Month;
  BalanceISOYearMonth(Year, Month);
  Result := EpochDaysToISODate(ISODateToEpochDays(Year, Month, Date.Day) + Days);
end;

function BalanceTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64): TTimeRecord;
begin
  Microsecond := Microsecond + FloorDivide(Nanosecond, 1000);
  Nanosecond := FloorModulo(Nanosecond, 1000);
  Millisecond := Millisecond + FloorDivide(Microsecond, 1000);
  Microsecond := FloorModulo(Microsecond, 1000);
  Second := Second + FloorDivide(Millisecond, 1000);
  Millisecond := FloorModulo(Millisecond, 1000);
  Minute := Minute + FloorDivide(Second, 60);
  Second := FloorModulo(Second, 60);
  Hour := Hour + FloorDivide(Minute, 60);
  Minute := FloorModulo(Minute, 60);
  Result := MakeTime(FloorModulo(Hour, 24), Minute, Second, Millisecond, Microsecond, Nanosecond);
  Result.Days := FloorDivide(Hour, 24);
end;

function BalanceISODateTime(Year, Month, Day, Hour, Minute, Second, Millisecond, Microsecond,
  Nanosecond: Int64): TIsoDateTime;
begin
  Result.Time := BalanceTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond);
  Result.Date := AddDaysToISODate(MakeIsoDate(Year, Month, Day), Result.Time.Days);
  Result.Time.Days := 0;
end;

function ConstrainToRange(Value, Minimum, Maximum: Int64): Int64;
begin
  Result := Value;
  if Result < Minimum then
    Result := Minimum;
  if Result > Maximum then
    Result := Maximum;
end;

function RegulateISODate(Year, Month, Day: Int64; Overflow: TOverflow): TIsoDate;
begin
  if Overflow = ofConstrain then
  begin
    Month := ConstrainToRange(Month, 1, 12);
    Day := ConstrainToRange(Day, 1, ISODaysInMonth(Year, Month));
    Result := MakeIsoDate(Year, Month, Day);
  end
  else
    Result := CreateIsoDate(Year, Month, Day);
end;

function RegulateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond: Int64;
  Overflow: TOverflow): TTimeRecord;
begin
  if Overflow = ofConstrain then
    Result := MakeTime(ConstrainToRange(Hour, 0, 23), ConstrainToRange(Minute, 0, 59),
      ConstrainToRange(Second, 0, 59), ConstrainToRange(Millisecond, 0, 999),
      ConstrainToRange(Microsecond, 0, 999), ConstrainToRange(Nanosecond, 0, 999))
  else
    Result := CreateTime(Hour, Minute, Second, Millisecond, Microsecond, Nanosecond);
end;

function TimeToNanoseconds(const Time: TTimeRecord): Int64;
begin
  Result := Time.Hour * NanosecondsPerHour + Time.Minute * NanosecondsPerMinute +
    Time.Second * NanosecondsPerSecond + Time.Millisecond * 1000000 + Time.Microsecond * 1000 +
    Time.Nanosecond;
end;

function GetUTCEpochNanoseconds(const DateTime: TIsoDateTime): TTemporalInteger;
begin
  Result := WideInteger(ISODateToEpochDays(DateTime.Date.Year, DateTime.Date.Month, DateTime.Date.Day)) *
    NanosecondsPerDay + WideInteger(TimeToNanoseconds(DateTime.Time));
end;

function GetISOPartsFromEpoch(const EpochNanoseconds: TTemporalInteger): TIsoDateTime;
var
  Days: TTemporalInteger;
  OfDay: Int64;
begin
  WideFloorDivMod(EpochNanoseconds, NanosecondsPerDay, Days, OfDay);
  Result.Date := EpochDaysToISODate(WideToInt64(Days));
  Result.Time := MakeTime(OfDay div NanosecondsPerHour, (OfDay div NanosecondsPerMinute) mod 60,
    (OfDay div NanosecondsPerSecond) mod 60, (OfDay div 1000000) mod 1000, (OfDay div 1000) mod 1000,
    OfDay mod 1000);
end;

function EpochMillisecondsOf(const EpochNanoseconds: TTemporalInteger): Double;
var
  Milliseconds: TTemporalInteger;
  Rest: Int64;
begin
  WideFloorDivMod(EpochNanoseconds, 1000000, Milliseconds, Rest);
  Result := WideToInt64(Milliseconds);
end;

function CompareValues(A, B: Int64): Integer; inline;
begin
  if A < B then
    Result := -1
  else if A > B then
    Result := 1
  else
    Result := 0;
end;

function CompareISODate(const A, B: TIsoDate): Integer;
begin
  Result := CompareValues(A.Year, B.Year);
  if Result = 0 then
    Result := CompareValues(A.Month, B.Month);
  if Result = 0 then
    Result := CompareValues(A.Day, B.Day);
end;

function CompareTime(const A, B: TTimeRecord): Integer;
begin
  Result := CompareValues(A.Hour, B.Hour);
  if Result = 0 then
    Result := CompareValues(A.Minute, B.Minute);
  if Result = 0 then
    Result := CompareValues(A.Second, B.Second);
  if Result = 0 then
    Result := CompareValues(A.Millisecond, B.Millisecond);
  if Result = 0 then
    Result := CompareValues(A.Microsecond, B.Microsecond);
  if Result = 0 then
    Result := CompareValues(A.Nanosecond, B.Nanosecond);
end;

function CompareISODateTime(const A, B: TIsoDateTime): Integer;
begin
  Result := CompareISODate(A.Date, B.Date);
  if Result = 0 then
    Result := CompareTime(A.Time, B.Time);
end;

procedure CheckISODaysRange(const Date: TIsoDate);
begin
  if (Abs(Date.Year) > 300000) or (Abs(ISODateToEpochDays(Date.Year, Date.Month, Date.Day)) > 100000000) then
    ThrowRangeError('The date is outside the range Temporal supports');
end;

function ISODateTimeWithinLimits(const DateTime: TIsoDateTime): Boolean;
var
  Nanoseconds: TTemporalInteger;
begin
  if Abs(DateTime.Date.Year) > 300000 then
    Exit(False);
  if Abs(ISODateToEpochDays(DateTime.Date.Year, DateTime.Date.Month, DateTime.Date.Day)) > 100000001 then
    Exit(False);
  Nanoseconds := GetUTCEpochNanoseconds(DateTime);
  Result := (Nanoseconds > MinimumEpochNanoseconds - WideInteger(NanosecondsPerDay)) and
    (Nanoseconds < MaximumEpochNanoseconds + WideInteger(NanosecondsPerDay));
end;

procedure CheckISODateTimeLimits(const DateTime: TIsoDateTime);
begin
  if not ISODateTimeWithinLimits(DateTime) then
    ThrowRangeError('The date is outside the range Temporal supports');
end;

procedure CheckISODateLimits(const Date: TIsoDate);
begin
  CheckISODateTimeLimits(MakeDateTime(Date, NoonTime));
end;

procedure CheckISOYearMonthLimits(const Date: TIsoDate);
begin
  if (Date.Year < MinimumYear) or (Date.Year > MaximumYear) or ((Date.Year = MinimumYear) and (Date.Month < 4)) or
    ((Date.Year = MaximumYear) and (Date.Month > 9)) then
    ThrowRangeError('The year and month are outside the range Temporal supports');
end;

function LargerUnit(A, B: TTemporalUnit): TTemporalUnit;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function IsCalendarUnit(AUnit: TTemporalUnit): Boolean;
begin
  Result := AUnit in [tuYear, tuMonth, tuWeek];
end;

function IsDateUnit(AUnit: TTemporalUnit): Boolean;
begin
  Result := AUnit in [tuYear, tuMonth, tuWeek, tuDay];
end;

{ The remainder by 400 of an integral Number (the sign of Value), exact
  however large it is (Math.FMod is not). }
function RemainderBy400(Value: Double): Int64;
var
  Doublings: Integer;
begin
  Doublings := 0;
  while Abs(Value) >= 9007199254740992.0 do
  begin
    Value := Value / 2;
    Inc(Doublings);
  end;
  Result := Trunc(Value) mod 400;
  while Doublings > 0 do
  begin
    Result := (Result * 2) mod 400;
    Dec(Doublings);
  end;
end;

function ClampToInt64(Value: Double): Int64;
const
  { A multiple of 400. }
  Limit: Int64 = 1000000000000000;
begin
  if Value > Limit then
    Result := Limit + RemainderBy400(Value)
  else if Value < -Limit then
    Result := -Limit + RemainderBy400(Value)
  else
    Result := Trunc(Value);
end;

end.
