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
}

{
  Host test of the platform drivers' logic that needs no hardware: the
  Intel PMC core (IntelPmcTests), AMD PMF (AmdPmfTests), AMD's sensor fusion hub (AmdSfhTests). Prints each failure and exits 1 if
  there was one.
}
program PlatformDriversTest;

{$mode objfpc}{$H+}

uses
  PlatformTestChecks,
  IntelPmcTests,
  AmdPmfTests,
  AmdSfhTests;

begin
  RunIntelPmcTests;
  RunAmdPmfTests;
  RunAmdSfhTests;
  WriteLn('platform drivers test: ', Checks, ' checks, ', Failures, ' failures');
  if Failures > 0 then
    Halt(1);
end.
