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
  Starting fsstress again as a child process (a worker of a run, or the
  run of one volume of several) and waiting for it.
}
unit FsStress.Children;

{$mode objfpc}{$H+}

interface

uses
  Classes;

{ Starts fsstress with Arguments (without the program name); the
  process handle, or a negative error code. }
function StartChild(Arguments: TStringList): Int64;
{ Waits for the child; its exit status. }
function WaitForChild(Handle: Int64): LongInt;

implementation

uses
  SysUtils,
  Sys.Processes;

function StartChild(Arguments: TStringList): Int64;
var
  ProgramPath: string;
  Pointers: array of PChar;
  Index: LongInt;
  Options: TProcessOptions;
begin
  if not FindProgramPath('fsstress', ProgramPath) then
    ProgramPath := '/bin/fsstress';
  Pointers := nil;
  SetLength(Pointers, Arguments.Count + 2);
  Pointers[0] := 'fsstress';
  for Index := 0 to Arguments.Count - 1 do
    Pointers[Index + 1] := PChar(Arguments[Index]);
  Pointers[Arguments.Count + 1] := nil;
  DefaultProcessOptions(Options);
  Result := StartProgram(PChar(ProgramPath), @Pointers[0], Options);
end;

function WaitForChild(Handle: Int64): LongInt;
begin
  Result := WaitForProgram(Handle);
end;

end.
