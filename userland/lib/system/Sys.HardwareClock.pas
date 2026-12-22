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
  Giving the kernel the battery backed clock's offset from UTC
  (CallHardwareClockOffset) for a clock that keeps UTC or a zone's local
  time, worked out by Sys.HardwareClockZone. The service manager does it
  first, before any service starts, when the clock keeps local time;
  the system settings service at its start, when the setting changes
  and whenever the zone's offset changes (daylight saving).
}
unit Sys.HardwareClock;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Sys.TimeZones;

{ Gives the kernel the offset of a clock in Zone's local time
  (KeepsLocalTime) or in UTC, unless it holds that one already:
  Reinterpret, as the offset the clock's reading was in (at start, the
  setting changed: a wall clock that is still the reading moves), else
  as the offset from now on (the zone's offset changed: the battery
  backed clock is written in it). Wanted gets the offset, Given whether
  it was given, State the kernel's state after. ErrorNone or the
  kernel's error. }
function GiveHardwareClockOffset(KeepsLocalTime: Boolean; Zone: PTimeZone; Reinterpret: Boolean;
  out Wanted: LongInt; out Given: Boolean; out State: TAbiHardwareClockState): LongInt;

implementation

uses
  Sys.Kernel,
  Sys.Errors,
  Sys.Time,
  Sys.HardwareClockZone;

function GiveHardwareClockOffset(KeepsLocalTime: Boolean; Zone: PTimeZone; Reinterpret: Boolean;
  out Wanted: LongInt; out Given: Boolean; out State: TAbiHardwareClockState): LongInt;
var
  Status: Int64;
  Operation: LongWord;
begin
  Wanted := 0;
  Given := False;
  Status := KernelHardwareClockOffset(HardwareClockQuery, 0, State);
  if Status < 0 then
    Exit(ErrorCodeOf(Status));
  Wanted := WantedHardwareClockOffset(ZoneRulesOf(Zone), KeepsLocalTime,
    Reinterpret and ((State.Flags and HardwareClockIsReading) <> 0), CurrentTime, State.OffsetSeconds);
  if (Wanted = State.OffsetSeconds) and ((State.Flags and HardwareClockOffsetGiven) <> 0) then
    Exit(ErrorNone);
  if Reinterpret then
    Operation := HardwareClockReinterpret
  else
    Operation := HardwareClockSet;
  Status := KernelHardwareClockOffset(Operation, Wanted, State);
  if Status < 0 then
    Exit(ErrorCodeOf(Status));
  Given := True;
  Result := ErrorNone;
end;

end.
