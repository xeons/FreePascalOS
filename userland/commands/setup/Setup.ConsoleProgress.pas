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
  The installation's progress on the terminal: a line for each step, the
  percentage every tenth, and the log's lines indented.
}
unit Setup.ConsoleProgress;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Progress;

type
  TConsoleProgress = class
  private
    FLastPercent: Integer;
  public
    { Gives Reporter this console's routines. }
    procedure Attach(Reporter: TInstallationReporter);
    procedure StepStarted(Step: TInstallationStep; const Title: string);
    procedure Progressed(Fraction: Double);
    procedure LogLine(const Line: string);
  end;

implementation

procedure TConsoleProgress.Attach(Reporter: TInstallationReporter);
begin
  Reporter.OnStepStarted := @StepStarted;
  Reporter.OnProgress := @Progressed;
  Reporter.OnLogLine := @LogLine;
end;

procedure TConsoleProgress.StepStarted(Step: TInstallationStep; const Title: string);
begin
  WriteLn('== ', Title);
end;

procedure TConsoleProgress.Progressed(Fraction: Double);
var
  Percent: Integer;
begin
  Percent := Trunc(Fraction * 100);
  if Percent div 10 <> FLastPercent div 10 then
    WriteLn('   ', Percent, '%');
  FLastPercent := Percent;
end;

procedure TConsoleProgress.LogLine(const Line: string);
begin
  WriteLn('   ', Line);
end;

end.
