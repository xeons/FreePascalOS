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
  What the engine needs from the system: the clock and the local time
  zone.

  The defaults use the Free Pascal runtime (the host's clock and its
  current UTC offset, for the host tests); Js.SystemClock replaces them
  on FreePascalOS with the kernel's clock and the time zone database
  (Sys.LocalTime), so that historical dates get their own daylight
  saving rules.
}
unit Js.Platform;

{$mode objfpc}{$H+}

interface

type
  { Milliseconds since 1970-01-01 UTC. }
  TJsClockFunction = function: Double;
  { Local time minus UTC, in milliseconds, at the UTC moment given. }
  TJsOffsetFunction = function(UtcMilliseconds: Double): Double;
  { The zone's short name at the UTC moment ("CET", "UTC"). }
  TJsZoneNameFunction = function(UtcMilliseconds: Double): string;
  { A monotonic millisecond count for performance.now(). }
  TJsMonotonicFunction = function: Double;
  { The IANA name of the zone local time is in ("Europe/Berlin"); '' when
    not known. }
  TJsZoneIdentifierFunction = function: string;
  { The offset (local time minus UTC, in milliseconds) of the IANA zone
    Zone at the UTC moment given; False when the zone is not known. }
  TJsNamedZoneOffsetFunction = function(const Zone: string; UtcMilliseconds: Double; out Offset: Double): Boolean;

var
  JsCurrentTime: TJsClockFunction;
  JsLocalOffset: TJsOffsetFunction;
  JsZoneName: TJsZoneNameFunction;
  JsMonotonicTime: TJsMonotonicFunction;
  JsZoneIdentifier: TJsZoneIdentifierFunction;
  JsNamedZoneOffset: TJsNamedZoneOffsetFunction;

implementation

uses
  {$ifdef unix}
  BaseUnix,
  {$endif}
  SysUtils,
  DateUtils;

function HostCurrentTime: Double;
begin
  Result := (Now - UnixDateDelta) * 86400000.0 + GetLocalTimeOffset * 60000.0;
end;

function HostLocalOffset(UtcMilliseconds: Double): Double;
begin
  Result := -GetLocalTimeOffset * 60000.0;
end;

function HostZoneName(UtcMilliseconds: Double): string;
var
  Offset: Integer;
begin
  Offset := -GetLocalTimeOffset;
  if Offset = 0 then
    Exit('Coordinated Universal Time');
  Result := 'GMT' + Format('%s%.2d%.2d', [Copy('+-', 1 + Ord(Offset < 0), 1), Abs(Offset) div 60, Abs(Offset) mod 60]);
end;

function HostMonotonicTime: Double;
begin
  Result := GetTickCount64;
end;

{ TZ, else the zone /etc/localtime links to. }
function HostZoneIdentifier: string;
var
  Target: string;
  Position: Integer;
begin
  Result := GetEnvironmentVariable('TZ');
  if (Result <> '') and (Result[1] = ':') then
    Delete(Result, 1, 1);
  if Result <> '' then
    Exit;
  {$ifdef unix}
  Target := fpReadLink('/etc/localtime');
  {$else}
  Target := '';
  {$endif}
  Position := Pos('zoneinfo/', Target);
  if Position > 0 then
    Result := Copy(Target, Position + Length('zoneinfo/'), MaxInt);
end;

{ The host knows the offsets of its own zone only. }
function HostNamedZoneOffset(const Zone: string; UtcMilliseconds: Double; out Offset: Double): Boolean;
begin
  Offset := 0;
  Result := (Zone <> '') and (Zone = HostZoneIdentifier);
  if Result then
    Offset := HostLocalOffset(UtcMilliseconds);
end;

initialization
  JsCurrentTime := @HostCurrentTime;
  JsLocalOffset := @HostLocalOffset;
  JsZoneName := @HostZoneName;
  JsMonotonicTime := @HostMonotonicTime;
  JsZoneIdentifier := @HostZoneIdentifier;
  JsNamedZoneOffset := @HostNamedZoneOffset;
end.
