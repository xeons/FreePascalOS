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
  The shell test's checks: each prints "[shell] pass: NAME" or
  "[shell] FAIL: NAME" (with what was found), and they are counted.
}
unit ShellTest.Checks;

{$mode objfpc}
{$H+}

interface

var
  Passed: LongInt = 0;
  Failed: LongInt = 0;

procedure Check(const Name: string; Condition: Boolean);
procedure CheckText(const Name, Actual, Expected: string);
procedure CheckNumber(const Name: string; Actual, Expected: Int64);

implementation

uses
  SysUtils;

procedure Check(const Name: string; Condition: Boolean);
begin
  if Condition then
  begin
    Inc(Passed);
    WriteLn('[shell] pass: ', Name);
  end
  else
  begin
    Inc(Failed);
    WriteLn('[shell] FAIL: ', Name);
  end;
end;

procedure CheckText(const Name, Actual, Expected: string);
begin
  if Actual = Expected then
    Check(Name, True)
  else
  begin
    Check(Name, False);
    WriteLn('  got "', Actual, '", expected "', Expected, '"');
  end;
end;

procedure CheckNumber(const Name: string; Actual, Expected: Int64);
begin
  if Actual = Expected then
    Check(Name, True)
  else
  begin
    Check(Name, False);
    WriteLn('  got ', Actual, ', expected ', Expected);
  end;
end;

end.
