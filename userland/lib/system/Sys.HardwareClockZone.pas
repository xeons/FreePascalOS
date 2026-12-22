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
  A battery backed clock that keeps local time (as Windows keeps it,
  for a machine that starts Windows too): its offset from UTC, worked
  out from the zone's rules.

  The kernel keeps the clock's offset (CallHardwareClockOffset) but
  knows no zones; the system settings service gives it the zone's
  offset at start and again at each change of the zone's offset
  (daylight saving), and the kernel writes the clock with it. While
  the wall clock is still the battery backed clock's reading (at start
  the kernel can only have taken it for UTC), the offset the reading
  was in comes from the reading itself, a local time, turned into the
  moment it shows (in the hour that comes twice the first, in the hour
  skipped as if the offset before went on - what a clock in local time
  cannot tell apart). Once the clock is right, the offset is the
  zone's at that moment.

  Plain Pascal on compiled zones (Sys.ZoneTransitions; nil is UTC):
  built into libsystem and the host's time zone test.
}
unit Sys.HardwareClockZone;

{$mode objfpc}{$H+}

interface

uses
  Sys.ZoneTransitions;

{ The offset (seconds east of UTC) of a clock in the zone's local time
  that reads Reading (local seconds counted as if UTC). }
function HardwareClockOffsetOfReading(Zone: TCompiledZone; Reading: Int64): LongInt;
{ The zone's offset at the moment Time. }
function HardwareClockOffsetAt(Zone: TCompiledZone; Time: Int64): LongInt;
{ What a clock in the zone's local time reads at the moment Time. }
function HardwareClockReadingAt(Zone: TCompiledZone; Time: Int64): Int64;
{ The moment a clock in the zone's local time that reads Reading shows. }
function MomentOfHardwareClockReading(Zone: TCompiledZone; Reading: Int64): Int64;
{ When the offset next changes after Time (strictly); False if never. }
function NextHardwareClockOffsetChange(Zone: TCompiledZone; Time: Int64; out At: Int64): Boolean;

{ The offset to give the kernel: 0 for a clock that keeps UTC; for one
  in local time, if FromReading (the wall clock Now is still the
  battery backed clock's reading, taken in CurrentOffset) the
  reading's own offset, else the zone's offset at Now. }
function WantedHardwareClockOffset(Zone: TCompiledZone; KeepsLocalTime, FromReading: Boolean;
  Now, CurrentOffset: Int64): LongInt;

implementation

function HardwareClockOffsetAt(Zone: TCompiledZone; Time: Int64): LongInt;
begin
  if Zone = nil then
    Exit(0);
  Result := Zone.OffsetAt(Time);
end;

function MomentOfHardwareClockReading(Zone: TCompiledZone; Reading: Int64): Int64;
begin
  if Zone = nil then
    Exit(Reading);
  Result := Zone.LocalToUniversal(Reading);
end;

function HardwareClockOffsetOfReading(Zone: TCompiledZone; Reading: Int64): LongInt;
begin
  Result := LongInt(Reading - MomentOfHardwareClockReading(Zone, Reading));
end;

function HardwareClockReadingAt(Zone: TCompiledZone; Time: Int64): Int64;
begin
  Result := Time + HardwareClockOffsetAt(Zone, Time);
end;

function NextHardwareClockOffsetChange(Zone: TCompiledZone; Time: Int64; out At: Int64): Boolean;
begin
  At := 0;
  Result := (Zone <> nil) and Zone.NextOffsetChange(Time, At);
end;

function WantedHardwareClockOffset(Zone: TCompiledZone; KeepsLocalTime, FromReading: Boolean;
  Now, CurrentOffset: Int64): LongInt;
begin
  if not KeepsLocalTime then
    Result := 0
  else if FromReading then
    Result := HardwareClockOffsetOfReading(Zone, Now + CurrentOffset)
  else
    Result := HardwareClockOffsetAt(Zone, Now);
end;

end.
