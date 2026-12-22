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
  A line's level, said by the line itself.

  The service manager carries a service's standard output and error
  into the system's log (Services.OutputRelays), guessing each line's
  level from its words ("failed", "cannot", "warning"...). A line that
  quotes text the program does not control - a window's title, a web
  page's title or address, a file's name - may have such words without
  being an error. So a line may start with a level marker, "<N>" with N
  a syslog priority (0 to 2 critical, 3 error, 4 warning, 5 notice,
  6 info, 7 debug: Sys.LogRecords' LevelMarker), as systemd's
  SyslogLevelPrefix reads it: the manager files the line at that level,
  and takes the marker off (in the service's log file too).

  The manager sets OutputLevelsVariable for a service whose output it
  carries; a program writes markers only while that is set and its
  standard output is a pipe (its own run in a terminal or into a file a
  test reads stays plain).
}
unit Sys.OutputLevels;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

const
  OutputLevelsVariable = 'OUTPUT_LEVELS';

{ Whether lines written to the standard output may carry markers. }
function OutputTakesLevels: Boolean;
{ Line with Severity's marker when the output takes levels, else Line. }
function WithLevel(Severity: TLogSeverity; const Line: string): string;

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Environment;

var
  Decided: Boolean = False;
  TakesLevels: Boolean = False;

function OutputTakesLevels: Boolean;
begin
  if not Decided then
  begin
    TakesLevels := (GetVariable(OutputLevelsVariable) = '1') and
      (KernelGetHandleKind(StandardOutputHandle) = HandleKindPipe);
    Decided := True;
  end;
  Result := TakesLevels;
end;

function WithLevel(Severity: TLogSeverity; const Line: string): string;
begin
  if OutputTakesLevels then
    Result := LevelMarker(Severity) + Line
  else
    Result := Line;
end;

end.
