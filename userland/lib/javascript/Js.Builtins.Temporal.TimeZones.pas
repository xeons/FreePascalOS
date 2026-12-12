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
  Temporal's time zones: UTC offset zones ("+05:30") and the named zones
  of the IANA database (Js.Builtins.Temporal.ZoneInfo).

  A time zone travels as a TTimeZone record: its identifier as Temporal
  shows it (the case the database spells it in, or the offset in
  ±HH:MM form) and what it resolves to. The operations are the
  specification's: GetOffsetNanosecondsFor, GetISODateTimeFor,
  GetPossibleEpochNanoseconds, DisambiguatePossibleEpochNanoseconds,
  GetStartOfDay, the transitions, TimeZoneEquals.
}
unit Js.Builtins.Temporal.TimeZones;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.ZoneInfo;

type
  TTimeZone = record
    Identifier: string;
    IsOffset: Boolean;
    OffsetMinutes: Integer;
    { The named zone's data; nil for offset zones (and for UTC without a
      database). }
    Zone: TZoneInfo;
  end;

  TEpochNanosecondsList = array of TTemporalInteger;

{ The time zone of an identifier a parse produced (ParseTimeZone-
  Identifier's result): RangeError when it names no available zone. }
function TimeZoneFromParsed(IsOffset: Boolean; OffsetMinutes: Integer; const Name: string): TTimeZone;
{ ToTemporalTimeZoneIdentifier for a string. }
function TimeZoneFromString(const Text: string): TTimeZone;
function UTCTimeZone: TTimeZone;
function SystemTimeZone: TTimeZone;
function TimeZoneEquals(const One, Two: TTimeZone): Boolean;

function GetOffsetNanosecondsFor(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger): Int64;
function GetISODateTimeFor(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger): TIsoDateTime;
function GetPossibleEpochNanoseconds(const TimeZone: TTimeZone; const DateTime: TIsoDateTime): TEpochNanosecondsList;
function DisambiguatePossibleEpochNanoseconds(const Possible: TEpochNanosecondsList; const TimeZone: TTimeZone;
  const DateTime: TIsoDateTime; Disambiguation: TDisambiguation): TTemporalInteger;
function GetEpochNanosecondsFor(const TimeZone: TTimeZone; const DateTime: TIsoDateTime;
  Disambiguation: TDisambiguation): TTemporalInteger;
function GetStartOfDay(const TimeZone: TTimeZone; const Date: TIsoDate): TTemporalInteger;
{ The next or previous UTC offset change; False when there is none in
  Temporal's range. }
function GetNextTransition(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger;
  out Transition: TTemporalInteger): Boolean;
function GetPreviousTransition(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger;
  out Transition: TTemporalInteger): Boolean;
{ AddTime-like: the date-time moved by Nanoseconds. }
function AddNanosecondsToDateTime(const DateTime: TIsoDateTime; Nanoseconds: Int64): TIsoDateTime;

implementation

uses
  Js.Builtins.Temporal.Formatting,
  Js.Builtins.Temporal.Parser;

function OffsetTimeZone(OffsetMinutes: Integer): TTimeZone;
begin
  Result.Identifier := FormatOffsetTimeZoneIdentifier(OffsetMinutes);
  Result.IsOffset := True;
  Result.OffsetMinutes := OffsetMinutes;
  Result.Zone := nil;
end;

function NamedTimeZone(const Name: string): TTimeZone;
var
  Normalized: string;
begin
  if not FindTimeZoneName(Name, Normalized) then
    ThrowRangeError('Unknown time zone: ' + Name);
  Result.Identifier := Normalized;
  Result.IsOffset := False;
  Result.OffsetMinutes := 0;
  Result.Zone := GetZoneInfo(Normalized);
end;

function TimeZoneFromParsed(IsOffset: Boolean; OffsetMinutes: Integer; const Name: string): TTimeZone;
begin
  if IsOffset then
    Result := OffsetTimeZone(OffsetMinutes)
  else
    Result := NamedTimeZone(Name);
end;

function TimeZoneFromString(const Text: string): TTimeZone;
var
  Parsed: TParsedTimeZone;
begin
  if Text = 'UTC' then
    Exit(UTCTimeZone);
  Parsed := ParseTemporalTimeZoneString(Text);
  Result := TimeZoneFromParsed(Parsed.IsOffset, Parsed.OffsetMinutes, Parsed.Name);
end;

function UTCTimeZone: TTimeZone;
begin
  Result := NamedTimeZone('UTC');
end;

function SystemTimeZone: TTimeZone;
begin
  Result := NamedTimeZone(SystemTimeZoneName);
end;

function TimeZoneEquals(const One, Two: TTimeZone): Boolean;
begin
  if One.Identifier = Two.Identifier then
    Exit(True);
  if One.IsOffset or Two.IsOffset then
    Exit(One.IsOffset and Two.IsOffset and (One.OffsetMinutes = Two.OffsetMinutes));
  Result := PrimaryTimeZoneName(One.Identifier) = PrimaryTimeZoneName(Two.Identifier);
end;

{ Seconds of an epoch nanosecond count, floored (clamped far outside
  the range). }
function EpochSecondsOf(const EpochNanoseconds: TTemporalInteger): Int64;
var
  Seconds: TTemporalInteger;
  Rest: Int64;
begin
  WideFloorDivMod(EpochNanoseconds, NanosecondsPerSecond, Seconds, Rest);
  if not WideFitsInt64(Seconds) then
  begin
    if WideSign(Seconds) < 0 then
      Exit(-High(Int64) div 2);
    Exit(High(Int64) div 2);
  end;
  Result := WideToInt64(Seconds);
end;

function GetOffsetNanosecondsFor(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger): Int64;
begin
  if TimeZone.IsOffset then
    Exit(Int64(TimeZone.OffsetMinutes) * NanosecondsPerMinute);
  if TimeZone.Zone = nil then
    Exit(0);
  Result := Int64(TimeZone.Zone.OffsetAt(EpochSecondsOf(EpochNanoseconds))) * NanosecondsPerSecond;
end;

function AddNanosecondsToDateTime(const DateTime: TIsoDateTime; Nanoseconds: Int64): TIsoDateTime;
begin
  with DateTime do
    Result := BalanceISODateTime(Date.Year, Date.Month, Date.Day, Time.Hour, Time.Minute, Time.Second,
      Time.Millisecond, Time.Microsecond, Time.Nanosecond + Nanoseconds);
end;

function GetISODateTimeFor(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger): TIsoDateTime;
begin
  Result := AddNanosecondsToDateTime(GetISOPartsFromEpoch(EpochNanoseconds),
    GetOffsetNanosecondsFor(TimeZone, EpochNanoseconds));
end;

procedure AppendEpoch(var List: TEpochNanosecondsList; const Value: TTemporalInteger);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Value;
end;

function GetPossibleEpochNanoseconds(const TimeZone: TTimeZone; const DateTime: TIsoDateTime): TEpochNanosecondsList;
var
  Balanced: TIsoDateTime;
  Utc, Earlier, Later, Candidate: TTemporalInteger;
  EarlierOffset, LaterOffset: Int64;
  Index: Integer;
begin
  Result := nil;
  if TimeZone.IsOffset or (TimeZone.Zone = nil) then
  begin
    with DateTime do
      Balanced := BalanceISODateTime(Date.Year, Date.Month, Date.Day, Time.Hour,
        Time.Minute - TimeZone.OffsetMinutes, Time.Second, Time.Millisecond, Time.Microsecond, Time.Nanosecond);
    CheckISODaysRange(Balanced.Date);
    AppendEpoch(Result, GetUTCEpochNanoseconds(Balanced));
  end
  else
  begin
    { A named zone's wall-clock time may lie up to a day outside the
      range of dates (at the limits); only the instants found must be
      valid. }
    if Abs(ISODateToEpochDays(DateTime.Date.Year, DateTime.Date.Month, DateTime.Date.Day)) > 100000001 then
      ThrowRangeError('The date is outside the range Temporal supports');
    Utc := GetUTCEpochNanoseconds(DateTime);
    Earlier := Utc - WideInteger(NanosecondsPerDay);
    if Earlier < MinimumEpochNanoseconds then
      Earlier := MinimumEpochNanoseconds;
    Later := Utc + WideInteger(NanosecondsPerDay);
    if Later > MaximumEpochNanoseconds then
      Later := MaximumEpochNanoseconds;
    EarlierOffset := GetOffsetNanosecondsFor(TimeZone, Earlier);
    LaterOffset := GetOffsetNanosecondsFor(TimeZone, Later);
    Candidate := Utc - WideInteger(EarlierOffset);
    if GetOffsetNanosecondsFor(TimeZone, Candidate) = EarlierOffset then
      AppendEpoch(Result, Candidate);
    if LaterOffset <> EarlierOffset then
    begin
      Candidate := Utc - WideInteger(LaterOffset);
      if GetOffsetNanosecondsFor(TimeZone, Candidate) = LaterOffset then
        AppendEpoch(Result, Candidate);
    end;
    { Sorted ascending. }
    if (Length(Result) = 2) and (Result[0] > Result[1]) then
    begin
      Candidate := Result[0];
      Result[0] := Result[1];
      Result[1] := Candidate;
    end;
  end;
  for Index := 0 to High(Result) do
    if not IsValidEpochNanoseconds(Result[Index]) then
      ThrowRangeError('The date is outside the range Temporal supports');
end;

function DisambiguatePossibleEpochNanoseconds(const Possible: TEpochNanosecondsList; const TimeZone: TTimeZone;
  const DateTime: TIsoDateTime; Disambiguation: TDisambiguation): TTemporalInteger;
var
  Utc, DayBefore, DayAfter: TTemporalInteger;
  OffsetBefore, OffsetAfter, Shift: Int64;
  Moved: TIsoDateTime;
  Found: TEpochNanosecondsList;
begin
  if Length(Possible) = 1 then
    Exit(Possible[0]);
  if Length(Possible) > 0 then
  begin
    case Disambiguation of
      dbCompatible, dbEarlier:
        Exit(Possible[0]);
      dbLater:
        Exit(Possible[High(Possible)]);
    else
      ThrowRangeError('The wall-clock time is ambiguous in the time zone ' + TimeZone.Identifier);
    end;
  end;
  if Disambiguation = dbReject then
    ThrowRangeError('The wall-clock time does not exist in the time zone ' + TimeZone.Identifier);
  Utc := GetUTCEpochNanoseconds(DateTime);
  DayBefore := Utc - WideInteger(NanosecondsPerDay);
  CheckEpochNanoseconds(DayBefore);
  OffsetBefore := GetOffsetNanosecondsFor(TimeZone, DayBefore);
  DayAfter := Utc + WideInteger(NanosecondsPerDay);
  CheckEpochNanoseconds(DayAfter);
  OffsetAfter := GetOffsetNanosecondsFor(TimeZone, DayAfter);
  Shift := OffsetAfter - OffsetBefore;
  if Disambiguation = dbEarlier then
  begin
    Moved := AddNanosecondsToDateTime(DateTime, -Shift);
    Found := GetPossibleEpochNanoseconds(TimeZone, Moved);
    if Length(Found) = 0 then
      ThrowRangeError('No instant for the wall-clock time');
    Exit(Found[0]);
  end;
  Moved := AddNanosecondsToDateTime(DateTime, Shift);
  Found := GetPossibleEpochNanoseconds(TimeZone, Moved);
  if Length(Found) = 0 then
    ThrowRangeError('No instant for the wall-clock time');
  Result := Found[High(Found)];
end;

function GetEpochNanosecondsFor(const TimeZone: TTimeZone; const DateTime: TIsoDateTime;
  Disambiguation: TDisambiguation): TTemporalInteger;
begin
  Result := DisambiguatePossibleEpochNanoseconds(GetPossibleEpochNanoseconds(TimeZone, DateTime), TimeZone,
    DateTime, Disambiguation);
end;

function GetStartOfDay(const TimeZone: TTimeZone; const Date: TIsoDate): TTemporalInteger;
var
  DateTime: TIsoDateTime;
  Possible: TEpochNanosecondsList;
  DayBefore: TTemporalInteger;
begin
  DateTime := MakeDateTime(Date, MidnightTime);
  Possible := GetPossibleEpochNanoseconds(TimeZone, DateTime);
  if Length(Possible) > 0 then
    Exit(Possible[0]);
  DayBefore := GetUTCEpochNanoseconds(DateTime) - WideInteger(NanosecondsPerDay);
  CheckEpochNanoseconds(DayBefore);
  if not GetNextTransition(TimeZone, DayBefore, Result) then
    ThrowRangeError('No start of day');
end;

function GetNextTransition(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger;
  out Transition: TTemporalInteger): Boolean;
var
  At: Int64;
begin
  Transition := WideInteger(0);
  if TimeZone.IsOffset or (TimeZone.Zone = nil) then
    Exit(False);
  if not TimeZone.Zone.NextTransition(EpochSecondsOf(EpochNanoseconds), At) then
    Exit(False);
  Transition := WideInteger(At) * NanosecondsPerSecond;
  Result := Transition <= MaximumEpochNanoseconds;
  if Transition < MinimumEpochNanoseconds then
    Result := GetNextTransition(TimeZone, MinimumEpochNanoseconds, Transition);
end;

function GetPreviousTransition(const TimeZone: TTimeZone; const EpochNanoseconds: TTemporalInteger;
  out Transition: TTemporalInteger): Boolean;
var
  At, Seconds: Int64;
  Rest: Int64;
  Quotient: TTemporalInteger;
begin
  Transition := WideInteger(0);
  if TimeZone.IsOffset or (TimeZone.Zone = nil) then
    Exit(False);
  { Transitions strictly before: before the ceiling of the seconds. }
  WideFloorDivMod(EpochNanoseconds, NanosecondsPerSecond, Quotient, Rest);
  Seconds := WideToInt64(Quotient);
  if Rest <> 0 then
    Inc(Seconds);
  if not TimeZone.Zone.PreviousTransition(Seconds, At) then
    Exit(False);
  Transition := WideInteger(At) * NanosecondsPerSecond;
  Result := Transition >= MinimumEpochNanoseconds;
end;

end.
