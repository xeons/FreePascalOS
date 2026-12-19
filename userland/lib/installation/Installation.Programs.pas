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
  Running another program for a step (pkg) with what it prints going
  into the installation's log: its output and errors go to a file in
  /tmp, whose lines are logged when it ends.
}
unit Installation.Programs;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Progress;

{ Runs the program Name (found as the shell finds it) with Arguments;
  its exit code, or -1 if it could not be started (logged). }
function RunLoggedProgram(const Name: string; const Arguments: array of string;
  Reporter: TInstallationReporter): LongInt;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.Processes;

function RunLoggedProgram(const Name: string; const Arguments: array of string;
  Reporter: TInstallationReporter): LongInt;
var
  Path, OutputPath: string;
  Words: array of string;
  Pointers: array of PChar;
  Index: Integer;
  Options: TProcessOptions;
  OutputHandle, Process: Int64;
  Lines: TStringList;
begin
  Result := -1;
  if not FindProgramPath(Name, Path) then
  begin
    Reporter.Fail('there is no program ' + Name);
    Exit;
  end;
  SetLength(Words, Length(Arguments) + 1);
  Words[0] := Name;
  for Index := 0 to High(Arguments) do
    Words[Index + 1] := Arguments[Index];
  SetLength(Pointers, Length(Words) + 1);
  for Index := 0 to High(Words) do
    Pointers[Index] := PChar(Words[Index]);
  Pointers[High(Pointers)] := nil;
  Reporter.Log('running ' + String.Join(' ', Words));

  OutputPath := Format('/tmp/installation-%d-%s.out', [CurrentProcessId, Name]);
  OutputHandle := OpenFile(PChar(OutputPath), OpenWrite or OpenCreate or OpenTruncate);
  DefaultProcessOptions(Options);
  if OutputHandle >= 0 then
  begin
    Options.OutputHandle := OutputHandle;
    Options.ErrorHandle := OutputHandle;
  end;
  Process := StartProgram(PChar(Path), @Pointers[0], Options);
  if OutputHandle >= 0 then
    CloseFile(OutputHandle);
  if Process < 0 then
    Reporter.Fail('cannot start ' + Path + ': ' + string(ErrorMessage(ErrorCodeOf(Process))))
  else
    Result := WaitForProgram(Process);
  if FileExists(OutputPath) then
  begin
    Lines := TStringList.Create;
    try
      Lines.LoadFromFile(OutputPath);
      for Index := 0 to Lines.Count - 1 do
        Reporter.Log('  ' + Lines[Index]);
    finally
      Lines.Free;
    end;
    RemovePath(PChar(OutputPath));
  end;
end;

end.
