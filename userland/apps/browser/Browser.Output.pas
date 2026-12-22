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
  What the browser tells its standard output as things happen, a line
  each (browser.pas lists them), so a test can follow it. The lines are
  events, which quote pages' titles and addresses, file names and what
  the user typed: under the service manager (a session's desktop
  started the browser) each is marked information (Sys.OutputLevels),
  so a page titled "Cannot display" is no error in the system's log.
  SayProblem marks the few that are one.
}
unit Browser.Output;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

procedure Say(const Text: string);
procedure SayProblem(Severity: TLogSeverity; const Text: string);

implementation

uses
  Sys.Streams,
  Sys.OutputLevels;

procedure SayProblem(Severity: TLogSeverity; const Text: string);
begin
  PrintStringLine(WithLevel(Severity, Text));
  FlushStream(StandardOutput);
end;

procedure Say(const Text: string);
begin
  SayProblem(SeverityInfo, Text);
end;

end.
