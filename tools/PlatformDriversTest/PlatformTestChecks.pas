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

{ The platform drivers test's checks and their count. }
unit PlatformTestChecks;

{$mode objfpc}{$H+}

interface

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
procedure CheckNumber(Actual, Expected: Int64; const What: string);
procedure CheckText(const Actual, Expected: string; const What: string);

implementation

uses
  SysUtils;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [What, Actual, Expected]));
end;

procedure CheckText(const Actual, Expected: string; const What: string);
begin
  Check(Actual = Expected, What + ': [' + Actual + '], expected [' + Expected + ']');
end;

end.
