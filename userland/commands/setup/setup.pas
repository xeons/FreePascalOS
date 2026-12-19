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
  setup: the text installer. Installs the running system on another
  disk through libinstallation, asking what the graphical installer
  asks, in the same order: language, region and time zone, keyboard,
  disk (guided or manual), user, computer name, network, packages,
  then a summary to confirm. An answers file (-a FILE, key=value lines, see
  docs/architecture/installer.md) gives any of the answers; with -y
  nothing is asked (what is not given takes its default) and the
  summary needs no confirmation, so a whole installation can be
  scripted. Needs root.

  setup [-a FILE] [-y] [-n]    install (-n: only print the plan)
  setup -l                     list the disks
  setup --first-boot           the first-boot setup (Setup.FirstBootMode)

  On the installer image liveinstaller starts it as root with --live
  (the image's own disk is never offered; its packages are the offline
  repository's). The questions are Setup.PlanQuestions', which firstboot
  asks too.
}
program setup;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Util.Accounts,
  Util.CommandLine,
  Util.Messages,
  Installation.Plan,
  Installation.Answers,
  Installation.DiskSurvey,
  Installation.Progress,
  Installation.Summary,
  Installation.Runner,
  Setup.Questions,
  Setup.PlanQuestions,
  Setup.ConsoleProgress,
  Setup.FirstBootMode,
  Setup.DiskListing,
  Setup.DiskQuestions;

const
  Usage = 'Usage: setup [-a FILE] [-y] [-n] [--live]'#10 +
    '       setup --first-boot [-a FILE] [-y] [--force]'#10 +
    '       setup -l'#10 +
    'Install the system on a disk, or set up a preinstalled one at its first boot.'#10 +
    #10 +
    '  -a, --answers FILE   key=value answers (disk=, partitioning=, user=, ...)'#10 +
    '  -y, --yes            ask nothing: answers or defaults, no confirmation'#10 +
    '  -n, --dry-run        print the plan and stop'#10 +
    '  -l, --list           list the disks and their partitions'#10 +
    '      --live           started by liveinstaller on the installer image'#10 +
    '      --first-boot     set this system up (language, keyboard, user, ...), no disk'#10 +
    '      --force          with --first-boot: even if it is set up already'#10;
  OptionAnswers = 1;
  OptionYes = 2;
  OptionDryRun = 3;
  OptionList = 4;
  OptionLive = 5;
  OptionFirstBoot = 6;
  OptionForce = 7;

function BuildPlan(const AnswersPath: string): TInstallationPlan;
var
  Answered: TAnsweredItems;
begin
  DefaultInstallationPlan(Result);
  StartPlan(Result, AnswersPath, Answered);
  AskSettings(Result, Answered);
  if not (AnsweredDisk in Answered) or not (AnsweredPartitioning in Answered) then
    AskDisk(Result);
  AskUser(Result, Answered);
  AskPackages(Result, Answered);
end;

procedure Install(constref Plan: TInstallationPlan);
var
  Reporter: TInstallationReporter;
  Console: TConsoleProgress;
  Outcome: TInstallationOutcome;
begin
  Reporter := TInstallationReporter.Create;
  Console := TConsoleProgress.Create;
  try
    Console.Attach(Reporter);
    if (Plan.LogPath <> '') and not Reporter.OpenLogFile(Plan.LogPath) then
      Report('cannot write the log ' + Plan.LogPath);
    if RunInstallation(Plan, Reporter, Outcome) then
    begin
      WriteLn('setup: the system is installed on ', Plan.Disk.DiskName, '.');
      WriteLn('setup: kernel options: ', Outcome.KernelOptions);
      if Outcome.BootEntryNumber >= 0 then
        WriteLn('setup: boot entry: Boot', IntToHex(Outcome.BootEntryNumber, 4));
      WriteLn('setup: restart and start from that disk.');
    end
    else
      Fail(1, 'the installation failed; see the messages above');
  finally
    Console.Free;
    Reporter.Free;
  end;
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value, AnswersPath, Problem: string;
  Plan: TInstallationPlan;
  Disks: TDiskSurveys;
  DryRun, FirstBoot, Force: Boolean;
  Line: string;
begin
  CommandLine := TCommandLine.Create([
    CommandOption('a', 'answers', True, OptionAnswers),
    CommandOption('y', 'yes', False, OptionYes),
    CommandOption('n', 'dry-run', False, OptionDryRun),
    CommandOption('l', 'list', False, OptionList),
    CommandOption(#0, 'live', False, OptionLive),
    CommandOption(#0, 'first-boot', False, OptionFirstBoot),
    CommandOption(#0, 'force', False, OptionForce)], Usage);
  AnswersPath := '';
  DryRun := False;
  FirstBoot := False;
  Force := False;
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionAnswers: AnswersPath := Value;
      OptionYes: TakeDefaults := True;
      OptionDryRun: DryRun := True;
      OptionFirstBoot: FirstBoot := True;
      OptionForce: Force := True;
      OptionList:
        begin
          SurveyDisks(Disks);
          PrintDisks(Disks);
          Halt(0);
        end;
    end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('setup takes no operands');
  if CurrentUserId <> RootId then
    Fail(1, 'setup needs root (sudo setup)');
  if FirstBoot then
    Halt(RunFirstBootMode(AnswersPath, Force));

  Plan := BuildPlan(AnswersPath);
  if InputEnded then
    Fail(1, 'the input ended before the questions did; nothing was changed');
  WriteLn;
  WriteLn('The installation:');
  for Line in PlanSummary(Plan) do
    WriteLn('  ', Line);
  for Problem in PlanProblems(Plan) do
    Report(Problem);
  if Length(PlanProblems(Plan)) > 0 then
    Halt(2);
  if DryRun then
    Halt(0);
  if not TakeDefaults and not AskYesNo('Install now (what is erased above is lost)', False) then
    Fail(1, 'nothing was changed');
  Install(Plan);
  CommandLine.Free;
end.
