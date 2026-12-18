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

{ Host stand-in for the wall clock (FileSystemImageTest): the stand-in
  clock's fixed second, with nanoseconds. }
unit Kernel.WallClock;

{$mode objfpc}

interface

const
  NanosecondsPerSecond = 1000000000;
  { What the stand-in reads below a second. }
  StandInNanoseconds = 123456789;

function WallClockNanoseconds: Int64;

implementation

uses
  Kernel.Clock;

function WallClockNanoseconds: Int64;
begin
  Result := Int64(CurrentWallClockTime) * NanosecondsPerSecond + StandInNanoseconds;
end;

end.
