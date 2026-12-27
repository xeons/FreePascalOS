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
  When this boot started, as the log service and the driver service's
  boot records (Devices.BootHistory) tell boots apart: the wall clock
  less the time since start, in nanoseconds since 1970 (UTC), and the
  same as words.
}
unit Sys.BootStart;

{$mode objfpc}{$H+}

interface

function BootStartNanoseconds: Int64;
{ "2026-12-25 10:04:31 UTC" }
function BootStartedText: string;

implementation

uses
  SysUtils,
  Runtime.Time,
  Sys.Time;

function BootStartNanoseconds: Int64;
begin
  Result := WallClockNanoseconds - Int64(MonotonicNanoseconds);
end;

function BootStartedText: string;
var
  Parts: Sys.Time.TDateTime;
begin
  DecodeTime(TUnixTime(BootStartNanoseconds div 1000000000), Parts);
  Result := Format('%.4d-%.2d-%.2d %.2d:%.2d:%.2d UTC', [Parts.Year, Parts.Month, Parts.Day, Parts.Hour,
    Parts.Minute, Parts.Second]);
end;

end.
