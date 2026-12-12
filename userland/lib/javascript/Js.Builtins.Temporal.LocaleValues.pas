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
  What Intl.DateTimeFormat needs to know of a Temporal object to format
  it: which kind of object it is, its calendar, and the time to format
  as a time value (milliseconds). Plain dates and times, which have no
  time zone, give their wall-clock reading as if it were UTC, as does a
  ZonedDateTime (read in its own time zone, whose name comes along);
  an Instant gives its epoch milliseconds.
}
unit Js.Builtins.Temporal.LocaleValues;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values;

type
  TTemporalValueKind = (tvPlainDate, tvPlainYearMonth, tvPlainMonthDay, tvPlainTime, tvPlainDateTime, tvInstant,
    tvZonedDateTime);

  TTemporalLocaleValue = record
    Kind: TTemporalValueKind;
    Calendar: string;
    Milliseconds: Double;
    { ZonedDateTime: its time zone, by identifier and as a GMT offset. }
    ZoneIdentifier, ZoneOffsetText: string;
  end;

{ False when Value is no Temporal object (Durations are not dates). }
function TemporalLocaleValueOf(Value: TJsValue; out Info: TTemporalLocaleValue): Boolean;

implementation

uses
  SysUtils,
  Js.Objects,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Objects;

function WallMilliseconds(const Date: TIsoDate; const Time: TTimeRecord): Double;
begin
  Result := Double(ISODateToEpochDays(Date.Year, Date.Month, Date.Day)) * 86400000.0 +
    (((Time.Hour * 60 + Time.Minute) * 60 + Time.Second) * 1000 + Time.Millisecond);
end;

function GmtOffsetText(OffsetNanoseconds: Int64): string;
var
  Minutes: Int64;
begin
  Minutes := OffsetNanoseconds div NanosecondsPerMinute;
  if Minutes = 0 then
    Exit('GMT');
  if Minutes < 0 then
    Result := 'GMT-'
  else
    Result := 'GMT+';
  Result := Result + IntToStr(Abs(Minutes) div 60);
  if Abs(Minutes) mod 60 <> 0 then
    Result := Result + ':' + Format('%.2d', [Abs(Minutes) mod 60]);
end;

function TemporalLocaleValueOf(Value: TJsValue; out Info: TTemporalLocaleValue): Boolean;
var
  Target: TJsObject;
  Zoned: TTemporalZonedDateTime;
  Offset: Int64;
begin
  Info.Calendar := '';
  Info.Milliseconds := 0;
  Info.ZoneIdentifier := '';
  Info.ZoneOffsetText := '';
  Info.Kind := tvInstant;
  if not JsIsObject(Value) then
    Exit(False);
  Target := JsAsObject(Value);
  Result := True;
  if Target is TTemporalPlainDate then
  begin
    Info.Kind := tvPlainDate;
    Info.Calendar := TTemporalPlainDate(Target).Calendar;
    Info.Milliseconds := WallMilliseconds(TTemporalPlainDate(Target).Date, NoonTime);
  end
  else if Target is TTemporalPlainYearMonth then
  begin
    Info.Kind := tvPlainYearMonth;
    Info.Calendar := TTemporalPlainYearMonth(Target).Calendar;
    Info.Milliseconds := WallMilliseconds(TTemporalPlainYearMonth(Target).Date, NoonTime);
  end
  else if Target is TTemporalPlainMonthDay then
  begin
    Info.Kind := tvPlainMonthDay;
    Info.Calendar := TTemporalPlainMonthDay(Target).Calendar;
    Info.Milliseconds := WallMilliseconds(TTemporalPlainMonthDay(Target).Date, NoonTime);
  end
  else if Target is TTemporalPlainTime then
  begin
    Info.Kind := tvPlainTime;
    Info.Milliseconds := WallMilliseconds(MakeIsoDate(1970, 1, 1), TTemporalPlainTime(Target).Time);
  end
  else if Target is TTemporalPlainDateTime then
  begin
    Info.Kind := tvPlainDateTime;
    Info.Calendar := TTemporalPlainDateTime(Target).Calendar;
    Info.Milliseconds := WallMilliseconds(TTemporalPlainDateTime(Target).DateTime.Date,
      TTemporalPlainDateTime(Target).DateTime.Time);
  end
  else if Target is TTemporalInstant then
  begin
    Info.Kind := tvInstant;
    Info.Milliseconds := EpochMillisecondsOf(TTemporalInstant(Target).EpochNanoseconds);
  end
  else if Target is TTemporalZonedDateTime then
  begin
    Zoned := TTemporalZonedDateTime(Target);
    Info.Kind := tvZonedDateTime;
    Info.Calendar := Zoned.Calendar;
    Offset := GetOffsetNanosecondsFor(Zoned.TimeZone, Zoned.EpochNanoseconds);
    Info.Milliseconds := EpochMillisecondsOf(Zoned.EpochNanoseconds) + Offset div 1000000;
    Info.ZoneIdentifier := Zoned.TimeZone.Identifier;
    Info.ZoneOffsetText := GmtOffsetText(Offset);
  end
  else
    Result := False;
end;

end.
