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
  The summary: the whole plan in words (Installation.Summary), what is
  erased first; Install starts it. What the plan cannot do (a problem
  the earlier pages did not catch) is listed instead, and Install is
  refused.
}
unit Installer.SummaryPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.TextView,
  Installer.Pages;

type
  TSummaryPage = class(TInstallerPage)
  private
    FText: TTextView;
  public
    procedure Build;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
  end;

implementation

uses
  SysUtils,
  Installation.Plan,
  Installation.Summary,
  Installer.Output;

procedure TSummaryPage.Build;
begin
  if FPlan^.IsFirstBoot then
    AddText('Ready to set the system up. Check the settings; Set Up applies them.')
  else
    AddText('Ready to install. Check what will happen; Install starts it, and the disk changes cannot be taken ' +
      'back.');
  FText := TTextView.Create(Self);
  PlaceNext(FText, 2 * FieldWidth, 330);
end;

function TSummaryPage.Title: string;
begin
  Result := 'Summary';
end;

function TSummaryPage.Name: string;
begin
  Result := 'summary';
end;

procedure TSummaryPage.Enter;
var
  Line: string;
  Problems: TStringArray;
begin
  FText.Lines.Clear;
  for Line in PlanSummary(FPlan^) do
  begin
    FText.Lines.Add(Line);
    Say('summary ' + Line);
  end;
  Problems := PlanProblems(FPlan^);
  if Length(Problems) > 0 then
  begin
    FText.Lines.Add('');
    if FPlan^.IsFirstBoot then
      FText.Lines.Add('This cannot be set up yet:')
    else
      FText.Lines.Add('This cannot be installed yet:');
    for Line in Problems do
      FText.Lines.Add('  ' + Line);
  end;
end;

function TSummaryPage.Leave(out Problem: string): Boolean;
var
  Problems: TStringArray;
begin
  Result := inherited Leave(Problem);
  Problems := PlanProblems(FPlan^);
  if Length(Problems) > 0 then
  begin
    Problem := String.Join(LineEnding, Problems);
    Result := False;
  end;
end;

end.
