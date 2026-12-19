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
  The first-boot setup of a system written to a disk ready-made
  (Sys.FirstBoot: the marker /etc/firstboot, or the kernel option
  firstboot): the plan's settings and user, without its disk, packages,
  copy and boot files, applied to the running system. The same steps
  write them as an installation does (Installation.SystemSettings,
  Installation.UserAccount, with the root ''), then what the running
  system has to take now is given to it:

    the time zone        a request to the system settings service
    the computer name    the kernel's node name
    the keyboard         the kernel's layouts (Configuration.
                         KeyboardSettings.ApplyKeyboardSettingsNow)

  and the marker is removed. The front ends: firstboot on a terminal,
  installer --first-boot in the graphical session (docs/architecture/
  installer-image.md). Needs root.
}
unit Installation.FirstBootSetup;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.Progress;

{ The defaults of a first boot: DefaultInstallationPlan's settings and an
  administrator, IsFirstBoot set. }
procedure DefaultFirstBootPlan(out Plan: TInstallationPlan);
function RunFirstBootSetup(constref GivenPlan: TInstallationPlan; Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Information,
  Sys.SystemSettings,
  Sys.FirstBoot,
  Util.SystemRequests,
  Configuration.KeyboardSettings,
  Installation.SystemSettings,
  Installation.UserAccount;

const
  ThisSystem = '';

procedure DefaultFirstBootPlan(out Plan: TInstallationPlan);
begin
  DefaultInstallationPlan(Plan);
  Plan.IsFirstBoot := True;
  Plan.MakeBootEntry := False;
  Plan.User.LogsInAutomatically := False;
end;

function RequestTimeZone(const Name: string): LongInt;
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetTimeZone);
  SetRequestText(Request.Text, Name);
  Result := SendSystemRequest(Request, False);
end;

{ What the running system takes at once; a failure here is logged, the
  settings kept are what the next start uses. }
procedure ApplyToRunningSystem(constref Plan: TInstallationPlan; Reporter: TInstallationReporter);
var
  Problem: string;
  Error: LongInt;
begin
  Error := RequestTimeZone(Plan.Settings.TimeZone);
  if Error <> ErrorNone then
    Reporter.Log('the time zone is taken at the next start (the system settings service: error ' +
      IntToStr(Error) + ')');
  Error := SetNodeName(PChar(Plan.Settings.HostName));
  if Error <> ErrorNone then
    Reporter.Log('the computer name is taken at the next start (error ' + IntToStr(Error) + ')');
  if ApplyKeyboardSettingsNow(KeyboardSettingsOfPlan(Plan), Problem) <> ErrorNone then
    Reporter.Log('keyboard layouts: ' + Problem);
end;

function RunFirstBootSetup(constref GivenPlan: TInstallationPlan; Reporter: TInstallationReporter): Boolean;
var
  Plan: TInstallationPlan;
  Problem: string;
  Error: LongInt;
begin
  Plan := GivenPlan;
  Plan.IsFirstBoot := True;
  Result := False;
  Reporter.StartStep(StepSettings);
  for Problem in PlanProblems(Plan) do
    Reporter.Fail(Problem);
  if Reporter.Failed or not WriteSystemSettings(Plan, ThisSystem, Reporter) then
    Exit;
  ApplyToRunningSystem(Plan, Reporter);
  Reporter.StartStep(StepUser);
  if not CreateUserAccount(Plan, ThisSystem, Reporter) then
    Exit;
  Reporter.StartStep(StepFinishing);
  Error := ClearFirstBootMarker;
  if Error <> ErrorNone then
  begin
    Reporter.Fail('cannot remove ' + FirstBootMarker + ' (error ' + IntToStr(Error) + ')');
    Exit;
  end;
  Reporter.Log('the system is set up');
  Reporter.StepProgress(1);
  Result := True;
end;

end.
