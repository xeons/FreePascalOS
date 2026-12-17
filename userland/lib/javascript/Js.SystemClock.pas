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
  The clock and time zone of FreePascalOS for Js.Platform.

  The kernel's wall clock counts seconds; milliseconds come from the
  uptime counter, measured from a moment the wall clock was read (read
  again when the two drift apart by more than a second, as when the
  clock is set). The local offset and the zone's abbreviation come from
  the time zone database for the zone the program shows times in (TZ,
  else the system's), at the moment asked about, so dates in other
  seasons and years get their own rules.

  Temporal and Intl take every zone and link of the database from
  Sys.TimeZones too (its names, a zone's offsets and their changes), so
  the database is read once per process, by the system library.
}
unit Js.SystemClock;

{$mode objfpc}{$H+}

interface

implementation

uses
  Math,
  Js.Values,
  Runtime.Time,
  Sys.Time,
  Sys.TimeZones,
  Sys.LocalTime,
  Js.Platform;

var
  BaseSeconds: Int64 = 0;
  BaseUptime: QWord = 0;
  Zone: PTimeZone = nil;

function SystemCurrentTime: Double;
var
  Seconds: Int64;
  Uptime: QWord;
begin
  Seconds := CurrentTime;
  Uptime := UptimeMilliseconds;
  if (BaseUptime = 0) or (Abs((Seconds - BaseSeconds) * 1000 - Int64(Uptime - BaseUptime)) > 1500) then
  begin
    BaseSeconds := Seconds;
    BaseUptime := Uptime;
  end;
  Result := BaseSeconds * 1000.0 + (Uptime - BaseUptime);
end;

function ProgramZone: PTimeZone;
begin
  if Zone = nil then
    Zone := CurrentTimeZone;
  Result := Zone;
end;

function SystemLocalOffset(UtcMilliseconds: Double): Double;
begin
  if IsNan(UtcMilliseconds) then
    Exit(0);
  Result := ZoneOffsetAt(ProgramZone, Trunc(FloorDouble(UtcMilliseconds / 1000.0))).Offset * 1000.0;
end;

function SystemZoneName(UtcMilliseconds: Double): string;
var
  Abbreviation: PChar;
begin
  Abbreviation := ZoneOffsetAt(ProgramZone, Trunc(FloorDouble(UtcMilliseconds / 1000.0))).Abbreviation;
  if Abbreviation = nil then
    Exit('UTC');
  Result := Abbreviation;
end;

function SystemZoneIdentifier: string;
begin
  if (ProgramZone = nil) or (ProgramZone^.Name = nil) then
    Exit('');
  Result := ProgramZone^.Name;
end;

function SystemNamedZoneOffset(const Zone: string; UtcMilliseconds: Double; out Offset: Double): Boolean;
var
  Found: PTimeZone;
begin
  Offset := 0;
  Found := FindTimeZone(PChar(Zone));
  if (Found = nil) or IsNan(UtcMilliseconds) then
    Exit(Found <> nil);
  Offset := ZoneOffsetAt(Found, Trunc(FloorDouble(UtcMilliseconds / 1000.0))).Offset * 1000.0;
  Result := True;
end;

function SystemTimeZoneNames(out Names: TJsTimeZoneNames): Boolean;
var
  Index, Count: Integer;
  Zone: PTimeZone;
begin
  Names := nil;
  Count := TimeZoneNameCount;
  SetLength(Names, Count);
  for Index := 0 to Count - 1 do
  begin
    Zone := TimeZoneNameAt(Index);
    Names[Index].Name := Zone^.Name;
    Names[Index].Target := '';
    if Zone^.Target <> nil then
      Names[Index].Target := Zone^.Target^.Name;
    Names[Index].Primary := Zone^.IsListed;
  end;
  Result := Count > 0;
end;

function SystemFindZone(const Name: string): Pointer;
begin
  Result := FindTimeZone(PChar(Name));
end;

function SystemZoneOffsetSeconds(Zone: Pointer; Seconds: Int64): LongInt;
begin
  Result := ZoneOffsetAt(PTimeZone(Zone), Seconds).Offset;
end;

function SystemZoneOffsetChange(Zone: Pointer; Seconds: Int64; Forward: Boolean; out At: Int64): Boolean;
begin
  if Forward then
    Result := NextZoneOffsetChange(PTimeZone(Zone), Seconds, At)
  else
    Result := PreviousZoneOffsetChange(PTimeZone(Zone), Seconds, At);
end;

function SystemMonotonicTime: Double;
begin
  Result := UptimeMilliseconds;
end;

initialization
  JsCurrentTime := @SystemCurrentTime;
  JsLocalOffset := @SystemLocalOffset;
  JsZoneName := @SystemZoneName;
  JsMonotonicTime := @SystemMonotonicTime;
  JsZoneIdentifier := @SystemZoneIdentifier;
  JsNamedZoneOffset := @SystemNamedZoneOffset;
  JsTimeZoneNames := @SystemTimeZoneNames;
  JsFindZone := @SystemFindZone;
  JsZoneOffsetSeconds := @SystemZoneOffsetSeconds;
  JsZoneOffsetChange := @SystemZoneOffsetChange;
end.
