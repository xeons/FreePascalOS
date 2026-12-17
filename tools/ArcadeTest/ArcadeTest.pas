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
  ArcadeTest: the plain logic behind the arcade games, on the host.

    ArcadeTest

  Stackwell's pieces, turning with nudges, the well's rows, scoring,
  speed and a game stepped through (ArcadeTest.Stackwell); Shardfield's
  wrapping field, ship, gun, shield, rocks breaking, collisions and
  waves (ArcadeTest.Shardfield); and what the games added to the
  libraries: frame pacing, key states, score tables and synthesized
  sound effects, the games' own sounds rendered (ArcadeTest.Libraries).
  Every check prints a line; the exit code is 1 if any failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program ArcadeTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  ArcadeTest.Checks,
  ArcadeTest.Stackwell,
  ArcadeTest.Shardfield,
  ArcadeTest.Libraries;

begin
  TestStackwell;
  TestShardfield;
  TestLibraries;
  WriteLn('[arcade] ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then
    Halt(1);
end.
