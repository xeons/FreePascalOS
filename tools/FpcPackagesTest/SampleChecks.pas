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
  The checks of the package samples (tools/FpcPackagesTest): each
  sample is a FreePascalOS program using a package's main classes; run
  on the system it says whether they worked.
}
unit SampleChecks;

{$mode objfpc}{$H+}

interface

procedure CheckSample(Condition: Boolean; const What: string);
{ Prints "PACKAGE: N checks passed", or the failures, and ends with the
  status that says which. }
procedure FinishSample(const PackageName: string);

implementation

var
  CheckCount: Integer = 0;
  FailureCount: Integer = 0;

procedure CheckSample(Condition: Boolean; const What: string);
begin
  Inc(CheckCount);
  if not Condition then
  begin
    Inc(FailureCount);
    WriteLn('FAIL: ', What);
  end;
end;

procedure FinishSample(const PackageName: string);
begin
  if FailureCount = 0 then
    WriteLn(PackageName, ': ', CheckCount, ' checks passed')
  else
  begin
    WriteLn(PackageName, ': ', FailureCount, ' of ', CheckCount, ' checks failed');
    Halt(1);
  end;
end;

end.
