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
  disk (guided or manual), user, computer name, packages, then a
  summary to confirm. An answers file (-a FILE, key=value lines, see
  docs/architecture/installer.md) gives any of the answers; with -y
  nothing is asked (what is not given takes its default) and the
  summary needs no confirmation, so a whole installation can be
  scripted. Needs root.

  setup [-a FILE] [-y] [-n]    install (-n: only print the plan)
  setup -l                     list the disks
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
  Installation.Choices,
  Installation.DiskSurvey,
  Installation.Progress,
  Installation.Summary,
  Installation.Packages,
  Installation.Runner,
  Setup.Questions,
  Setup.DiskListing,
  Setup.DiskQuestions;

const
  Usage = 'Usage: setup [-a FILE] [-y] [-n]'#10 +
    '       setup -l'#10 +
    'Install the system on a disk.'#10 +
    #10 +
    '  -a, --answers FILE   key=value answers (disk=, partitioning=, user=, ...)'#10 +
    '  -y, --yes            ask nothing: answers or defaults, no confirmation'#10 +
    '  -n, --dry-run        print the plan and stop'#10 +
    '  -l, --list           list the disks and their partitions'#10;
  OptionAnswers = 1;
  OptionYes = 2;
  OptionDryRun = 3;
  OptionList = 4;

type
  { Prints the installation's progress on the console. }
  TConsoleProgress = class
  private
    FLastPercent: Integer;
  public
    procedure StepStarted(Step: TInstallationStep; const Title: string);
    procedure Progressed(Fraction: Double);
    procedure LogLine(const Line: string);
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

procedure AskSettings(var Plan: TInstallationPlan; Answered: TAnsweredItems);
var
  Zones: TChoices;
  Language: string;
begin
  if not (AnsweredLanguage in Answered) then
  begin
    Language := AskChoice('Language', LanguageChoices, Plan.Settings.Language);
    if Language <> Plan.Settings.Language then
    begin
      Plan.Settings.Language := Language;
      if not (AnsweredRegion in Answered) then
        Plan.Settings.Region := RegionOfLanguage(Language);
      if not (AnsweredKeyboard in Answered) then
        Plan.Settings.KeyboardLayout := KeyboardLayoutOfLanguage(Language);
    end;
  end;
  if not (AnsweredRegion in Answered) then
    Plan.Settings.Region := AskChoice('Region (a country code, or part of its name)', RegionChoices,
      Plan.Settings.Region);
  if not (AnsweredTimeZone in Answered) then
  begin
    Zones := TimeZonesOfRegion(Plan.Settings.Region);
    if (Length(Zones) > 0) and (Plan.Settings.TimeZone = DefaultTimeZone) then
      Plan.Settings.TimeZone := Zones[0].Code;
    if Length(Zones) = 0 then
      Zones := TimeZoneChoices;
    Plan.Settings.TimeZone := AskChoice('Time zone', Zones, Plan.Settings.TimeZone);
  end;
  if not (AnsweredKeyboard in Answered) then
    Plan.Settings.KeyboardLayout := AskChoice('Keyboard layout', KeyboardLayoutChoices,
      Plan.Settings.KeyboardLayout);
end;

procedure AskUser(var Plan: TInstallationPlan; Answered: TAnsweredItems);
begin
  if not (AnsweredUser in Answered) then
  begin
    Plan.User.FullName := Ask('Your full name', Plan.User.FullName);
    Plan.User.Name := Ask('Your user name', Plan.User.Name);
    Plan.User.IsAdministrator := AskYesNo('An administrator (sudo, the system''s settings)',
      Plan.User.IsAdministrator);
    Plan.User.LogsInAutomatically := AskYesNo('Log in automatically', Plan.User.LogsInAutomatically);
  end;
  if not (AnsweredUserPassword in Answered) then
    Plan.User.Password := AskPassword('Password for ' + Plan.User.Name, Plan.User.LogsInAutomatically);
  if not (AnsweredRootPassword in Answered) and AskYesNo('Give root a password of its own', False) then
    Plan.RootPassword := AskPassword('Password for root', False);
  if not (AnsweredHostName in Answered) then
    Plan.Settings.HostName := Ask('Computer name', Plan.Settings.HostName);
end;

procedure AskPackages(var Plan: TInstallationPlan; Answered: TAnsweredItems);
var
  Offered: TStringArray;
  Line: string;
begin
  if AnsweredPackages in Answered then
    Exit;
  Offered := CachedPackageNames;
  if Length(Offered) > 0 then
    Say('Packages on this medium: ' + String.Join(' ', Offered));
  Line := Ask('Packages to add (names, separated by spaces; none for none)', 'none');
  if LowerCase(Line) <> 'none' then
    for Line in Line.Split([' ', ','], TStringSplitOptions.ExcludeEmpty) do
      AddPackage(Plan, Line);
end;

function BuildPlan(const AnswersPath: string): TInstallationPlan;
var
  Answered: TAnsweredItems;
  Problems: TStringArray;
  Problem: string;
begin
  DefaultInstallationPlan(Result);
  Answered := [];
  if AnswersPath <> '' then
  begin
    if not ApplyAnswersFile(AnswersPath, Result, Answered, Problems) then
      Answered := [];
    for Problem in Problems do
      Report(AnswersPath + ': ' + Problem);
    if Length(Problems) > 0 then
      Halt(2);
  end;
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
    Reporter.OnStepStarted := @Console.StepStarted;
    Reporter.OnProgress := @Console.Progressed;
    Reporter.OnLogLine := @Console.LogLine;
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
  DryRun: Boolean;
  Line: string;
begin
  CommandLine := TCommandLine.Create([
    CommandOption('a', 'answers', True, OptionAnswers),
    CommandOption('y', 'yes', False, OptionYes),
    CommandOption('n', 'dry-run', False, OptionDryRun),
    CommandOption('l', 'list', False, OptionList)], Usage);
  AnswersPath := '';
  DryRun := False;
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionAnswers: AnswersPath := Value;
      OptionYes: TakeDefaults := True;
      OptionDryRun: DryRun := True;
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

  Plan := BuildPlan(AnswersPath);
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
