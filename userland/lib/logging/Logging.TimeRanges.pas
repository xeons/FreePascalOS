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
  Times as people give them to the log command and the Log Viewer, in
  the zone the program shows times in (Sys.LocalTime: TZ, else the
  system's):

    2026-12-03 21:05[:13]   a local date and time
    2026-12-03              its midnight
    21:05[:13]              today
    today, yesterday, now
    -90s, -15m, -2h, -7d    so long ago (the sign may be left out)
    @1764792313             seconds since 1970 (UTC)

  and the zone's offset at a moment, for showing records' times
  (Logging.Export takes it).
}
unit Logging.TimeRanges;

{$mode objfpc}
{$H+}

interface

{ Nanoseconds since 1970 for Text; False if it is not a time. }
function ParseLogTime(const Text: string; out Nanoseconds: Int64): Boolean;
{ Seconds east of UTC where this program shows times, at Nanoseconds. }
function LocalOffsetAt(Nanoseconds: Int64): LongInt;

const
  NanosecondsPerSecond = Int64(1000000000);

implementation

uses
  SysUtils,
  Runtime.Time,
  Sys.LocalTime,
  Sys.Time;

function LocalOffsetAt(Nanoseconds: Int64): LongInt;
var
  Local: TLocalTime;
begin
  DecodeLocalTime(Nanoseconds div NanosecondsPerSecond, Local);
  Result := Local.Offset;
end;

function ParseAgo(const Text: string; out Nanoseconds: Int64): Boolean;
var
  Body: string;
  Unitless: string;
  Count: Int64;
  Scale: Int64;
begin
  Result := False;
  Body := Text;
  if (Body <> '') and (Body[1] = '-') then
    Delete(Body, 1, 1);
  if Length(Body) < 2 then
    Exit;
  case LowerCase(Body[Length(Body)]) of
    's': Scale := 1;
    'm': Scale := 60;
    'h': Scale := 3600;
    'd': Scale := 86400;
    'w': Scale := 7 * 86400;
  else
    Exit;
  end;
  Unitless := Copy(Body, 1, Length(Body) - 1);
  if not TryStrToInt64(Unitless, Count) or (Count < 0) then
    Exit;
  Nanoseconds := WallClockNanoseconds - Count * Scale * NanosecondsPerSecond;
  Result := True;
end;

function ParseNumbers(const Text: string; Separator: Char; Count: LongInt; out Values: array of LongInt): Boolean;
var
  Parts: TStringArray;
  Index: LongInt;
begin
  Parts := Text.Split([Separator]);
  if (Length(Parts) < 2) or (Length(Parts) > Count) then
    Exit(False);
  for Index := 0 to High(Values) do
    Values[Index] := 0;
  for Index := 0 to High(Parts) do
    if not TryStrToInt(Parts[Index], Values[Index]) then
      Exit(False);
  Result := True;
end;

function LocalMidnight(DaysBack: LongInt): Int64;
var
  Local: TLocalTime;
  Seconds: TUnixTime;
begin
  DecodeLocalTime(CurrentTime, Local);
  Seconds := LocalTimeToUnixTime(Local.DateTime.Year, Local.DateTime.Month, Local.DateTime.Day, 0, 0, 0);
  Result := (Seconds - Int64(DaysBack) * 86400) * NanosecondsPerSecond;
end;

function ParseLogTime(const Text: string; out Nanoseconds: Int64): Boolean;
var
  Trimmed: string;
  DatePart: string;
  TimePart: string;
  Space: LongInt;
  DateValues: array[0..2] of LongInt;
  TimeValues: array[0..2] of LongInt;
  Local: TLocalTime;
  Seconds: Int64;
begin
  Result := True;
  Nanoseconds := 0;
  Trimmed := Trim(Text);
  if SameText(Trimmed, 'now') then
    Nanoseconds := WallClockNanoseconds
  else if SameText(Trimmed, 'today') then
    Nanoseconds := LocalMidnight(0)
  else if SameText(Trimmed, 'yesterday') then
    Nanoseconds := LocalMidnight(1)
  else if (Trimmed <> '') and (Trimmed[1] = '@') and TryStrToInt64(Copy(Trimmed, 2, MaxInt), Seconds) then
    Nanoseconds := Seconds * NanosecondsPerSecond
  else if ParseAgo(Trimmed, Nanoseconds) then
    Exit
  else
  begin
    Space := Pos(' ', Trimmed);
    if Space = 0 then
      Space := Pos('T', Trimmed);
    if Space > 0 then
    begin
      DatePart := Copy(Trimmed, 1, Space - 1);
      TimePart := Trim(Copy(Trimmed, Space + 1, MaxInt));
    end
    else if Pos('-', Trimmed) > 0 then
    begin
      DatePart := Trimmed;
      TimePart := '';
    end
    else
    begin
      DatePart := '';
      TimePart := Trimmed;
    end;
    if DatePart <> '' then
    begin
      if not ParseNumbers(DatePart, '-', 3, DateValues) or (DateValues[1] < 1) or (DateValues[1] > 12) or
         (DateValues[2] < 1) or (DateValues[2] > 31) then
        Exit(False);
    end
    else
    begin
      DecodeLocalTime(CurrentTime, Local);
      DateValues[0] := Local.DateTime.Year;
      DateValues[1] := Local.DateTime.Month;
      DateValues[2] := Local.DateTime.Day;
    end;
    TimeValues[0] := 0;
    TimeValues[1] := 0;
    TimeValues[2] := 0;
    if (TimePart <> '') and (not ParseNumbers(TimePart, ':', 3, TimeValues) or (TimeValues[0] > 23) or
       (TimeValues[1] > 59) or (TimeValues[2] > 60)) then
      Exit(False);
    Nanoseconds := LocalTimeToUnixTime(DateValues[0], DateValues[1], DateValues[2], TimeValues[0], TimeValues[1],
      TimeValues[2]) * NanosecondsPerSecond;
  end;
end;

end.
