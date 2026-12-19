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
  The questions about the system and its user, the same for an
  installation (setup) and a first boot (firstboot): each one that an
  answers file has not answered (TAnsweredItems) is asked on the
  terminal, its default the plan's.
}
unit Setup.PlanQuestions;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.Answers;

{ Language, region, time zone and keyboard layouts. }
procedure AskSettings(var Plan: TInstallationPlan; Answered: TAnsweredItems);
{ The user (automatic login only when installing), root's password, the
  computer name and the network. }
procedure AskUser(var Plan: TInstallationPlan; Answered: TAnsweredItems);
{ The packages to add, from the medium's. }
procedure AskPackages(var Plan: TInstallationPlan; Answered: TAnsweredItems);
{ The plan's defaults, then FILE's answers (if AnswersPath is given; its
  problems are printed and end the program with status 2). }
procedure StartPlan(var Plan: TInstallationPlan; const AnswersPath: string; out Answered: TAnsweredItems);

implementation

uses
  SysUtils,
  Util.Messages,
  Installation.Choices,
  Installation.Packages,
  Setup.Questions;

function NetworkChoices: TChoices;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0].Code := NetworkDhcp;
  Result[0].Name := 'every network interface set up by DHCP';
  Result[1].Code := NetworkNone;
  Result[1].Name := 'no network for now';
end;

function AskKeyboardLayouts(const Default: string): string;
var
  Problem: string;
begin
  repeat
    Result := Ask('Keyboard layouts, the first typed with (de,us; keyboard list names them)', Default);
    Problem := KeyboardLayoutsProblem(Result);
    if Problem <> '' then
      Say('  ' + Problem);
  until (Problem = '') or TakeDefaults;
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
    Plan.Settings.KeyboardLayout := AskKeyboardLayouts(Plan.Settings.KeyboardLayout);
end;

procedure AskUser(var Plan: TInstallationPlan; Answered: TAnsweredItems);
begin
  if not (AnsweredUser in Answered) then
  begin
    Plan.User.FullName := Ask('Your full name', Plan.User.FullName);
    Plan.User.Name := Ask('Your user name', Plan.User.Name);
    Plan.User.IsAdministrator := AskYesNo('An administrator (sudo, the system''s settings)',
      Plan.User.IsAdministrator);
    if not Plan.IsFirstBoot then
      Plan.User.LogsInAutomatically := AskYesNo('Log in automatically', Plan.User.LogsInAutomatically);
  end;
  if not (AnsweredUserPassword in Answered) then
    Plan.User.Password := AskPassword('Password for ' + Plan.User.Name, Plan.User.LogsInAutomatically);
  if not (AnsweredRootPassword in Answered) and AskYesNo('Give root a password of its own', False) then
    Plan.RootPassword := AskPassword('Password for root', False);
  if not (AnsweredHostName in Answered) then
    Plan.Settings.HostName := Ask('Computer name', Plan.Settings.HostName);
  if not (AnsweredNetwork in Answered) then
    Plan.Settings.Network := AskChoice('Network', NetworkChoices, Plan.Settings.Network);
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

procedure StartPlan(var Plan: TInstallationPlan; const AnswersPath: string; out Answered: TAnsweredItems);
var
  Problems: TStringArray;
  Problem: string;
begin
  Answered := [];
  if AnswersPath = '' then
    Exit;
  if not ApplyAnswersFile(AnswersPath, Plan, Answered, Problems) then
    Answered := [];
  for Problem in Problems do
    Report(AnswersPath + ': ' + Problem);
  if Length(Problems) > 0 then
    Halt(2);
end;

end.
