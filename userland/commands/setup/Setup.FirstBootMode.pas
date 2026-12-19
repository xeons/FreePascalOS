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
  setup --first-boot: the first-boot setup of a preinstalled system on
  the terminal (Sys.FirstBoot; login runs it on the text console, the
  session manager in a terminal when the graphical installer is not
  there). The questions of an installation without the disk and the
  packages (Setup.PlanQuestions): language, region, time zone, keyboard
  layouts, the user, root's password, the computer name and the network,
  then a summary to confirm; Installation.FirstBootSetup applies them
  to the running system and removes the marker. An answers file and -y
  work as for an installation. On a system set up already it says so
  and does nothing (--force: set it up anyway).
}
unit Setup.FirstBootMode;

{$mode objfpc}
{$H+}

interface

{ The exit status. }
function RunFirstBootMode(const AnswersPath: string; Force: Boolean): Integer;

implementation

uses
  SysUtils,
  Util.Messages,
  Sys.FirstBoot,
  Installation.Plan,
  Installation.Answers,
  Installation.Progress,
  Installation.Summary,
  Installation.FirstBootSetup,
  Setup.Questions,
  Setup.PlanQuestions,
  Setup.ConsoleProgress;

function BuildFirstBootPlan(const AnswersPath: string): TInstallationPlan;
var
  Answered: TAnsweredItems;
begin
  DefaultFirstBootPlan(Result);
  StartPlan(Result, AnswersPath, Answered);
  if not TakeDefaults then
  begin
    WriteLn;
    WriteLn('Welcome to FreePascalOS. Before the first login, a few questions');
    WriteLn('(Enter takes the answer in brackets).');
    WriteLn;
  end;
  AskSettings(Result, Answered);
  AskUser(Result, Answered);
end;

function ApplyPlan(constref Plan: TInstallationPlan): Boolean;
var
  Reporter: TInstallationReporter;
  Console: TConsoleProgress;
begin
  Reporter := TInstallationReporter.Create;
  Console := TConsoleProgress.Create;
  try
    Console.Attach(Reporter);
    Result := RunFirstBootSetup(Plan, Reporter);
  finally
    Console.Free;
    Reporter.Free;
  end;
end;

function RunFirstBootMode(const AnswersPath: string; Force: Boolean): Integer;
var
  Plan: TInstallationPlan;
  Problems: TStringArray;
  Line, Problem: string;
begin
  if not FirstBootPending and not Force then
  begin
    WriteLn('setup: this system is set up already');
    Exit(0);
  end;
  Plan := BuildFirstBootPlan(AnswersPath);
  if InputEnded then
  begin
    Report('the input ended before the questions did; nothing was changed');
    Exit(1);
  end;
  WriteLn;
  WriteLn('The setup:');
  for Line in PlanSummary(Plan) do
    WriteLn('  ', Line);
  Problems := PlanProblems(Plan);
  for Problem in Problems do
    Report(Problem);
  if Length(Problems) > 0 then
    Exit(2);
  if not TakeDefaults and not AskYesNo('Set the system up so', True) then
  begin
    Report('nothing was changed; it is asked again at the next start');
    Exit(1);
  end;
  if not ApplyPlan(Plan) then
  begin
    Report('the setup failed; see the messages above');
    Exit(1);
  end;
  WriteLn('setup: done: the system is set up');
  Result := 0;
end;

end.
