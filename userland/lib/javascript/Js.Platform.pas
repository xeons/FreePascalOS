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

  Temporal reads the IANA time zone database in its compiled TZif form
  (with tzdata.zi for the names and links, zone.tab for the primary
  identifiers) through JsReadTimeZoneFile, and asks JsLocalTimeZone for
  the system's zone name. The defaults read the host's zoneinfo
  directory ($TZDIR or /usr/share/zoneinfo) and take $TZ or the target
  of /etc/localtime.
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
  { The contents of a file of the time zone database, by its path
    relative to the database ("tzdata.zi", "Europe/Berlin"). }
  TJsReadTimeZoneFileFunction = function(const RelativePath: string; out Contents: RawByteString): Boolean;
  { The IANA name of the system's time zone, '' when unknown. }
  TJsLocalTimeZoneFunction = function: string;

var
  JsCurrentTime: TJsClockFunction;
  JsLocalOffset: TJsOffsetFunction;
  JsZoneName: TJsZoneNameFunction;
  JsMonotonicTime: TJsMonotonicFunction;
  JsReadTimeZoneFile: TJsReadTimeZoneFileFunction;
  JsLocalTimeZone: TJsLocalTimeZoneFunction;

implementation

uses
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

function HostTimeZoneDirectory: string;
begin
  Result := GetEnvironmentVariable('TZDIR');
  if Result = '' then
    Result := '/usr/share/zoneinfo';
end;

function HostReadTimeZoneFile(const RelativePath: string; out Contents: RawByteString): Boolean;
var
  Handle: THandle;
  Size, Done: Int64;
begin
  Contents := '';
  if (RelativePath = '') or (Pos('..', RelativePath) > 0) or (RelativePath[1] = '/') then
    Exit(False);
  Handle := FileOpen(HostTimeZoneDirectory + '/' + RelativePath, fmOpenRead or fmShareDenyNone);
  if Handle = THandle(-1) then
    Exit(False);
  try
    Size := FileSeek(Handle, Int64(0), fsFromEnd);
    if (Size <= 0) or (Size > 16 * 1024 * 1024) then
      Exit(False);
    FileSeek(Handle, Int64(0), fsFromBeginning);
    SetLength(Contents, Size);
    Done := FileRead(Handle, Contents[1], Size);
    Result := Done = Size;
  finally
    FileClose(Handle);
  end;
end;

function HostLocalTimeZone: string;
const
  Marker = 'zoneinfo/';
var
  Target: RawByteString;
  Position: SizeInt;
begin
  Result := GetEnvironmentVariable('TZ');
  if (Result <> '') and (Result[1] = ':') then
    Delete(Result, 1, 1);
  if Result <> '' then
    Exit;
  if FileGetSymLinkTarget('/etc/localtime', Target) then
  begin
    Position := Pos(Marker, Target);
    if Position > 0 then
      Exit(Copy(Target, Position + Length(Marker), MaxInt));
  end;
  Result := '';
end;

initialization
  JsCurrentTime := @HostCurrentTime;
  JsLocalOffset := @HostLocalOffset;
  JsZoneName := @HostZoneName;
  JsMonotonicTime := @HostMonotonicTime;
  JsReadTimeZoneFile := @HostReadTimeZoneFile;
  JsLocalTimeZone := @HostLocalTimeZone;
end.
