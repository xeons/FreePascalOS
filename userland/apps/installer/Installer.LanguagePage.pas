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
  The first page: a welcome, and the language of the new system (with
  it come the suggested region, time zone and keyboard layout, which
  the next pages show).
}
unit Installer.LanguagePage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.ListBox,
  Installation.Choices,
  Installer.Pages;

type
  TLanguagePage = class(TInstallerPage)
  private
    FChoices: TChoices;
    FList: TListBox;
  public
    procedure Build;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Installer.Output;

procedure TLanguagePage.Build;
var
  Choice: TChoice;
begin
  if FPlan^.IsFirstBoot then
    AddText('Welcome to FreePascalOS. Before the first login: your language, time zone, keyboard, a user of ' +
      'your own and the computer''s name. Nothing is changed until you confirm the summary.')
  else
    AddText('Welcome. This installs FreePascalOS on a disk of this computer: the system you are running now, ' +
      'with your settings and a user of your own. Nothing is changed until you confirm the summary.');
  AddCaption('&Language:');
  FList := TListBox.Create(Self);
  PlaceNext(FList, FieldWidth, 220);
  FChoices := LanguageChoices;
  for Choice in FChoices do
    FList.Items.Add(Choice.Name);
end;

function TLanguagePage.Title: string;
begin
  Result := 'Welcome';
end;

function TLanguagePage.Name: string;
begin
  Result := 'language';
end;

procedure TLanguagePage.Enter;
begin
  FList.ItemIndex := IndexOfChoice(FChoices, FPlan^.Settings.Language);
end;

function TLanguagePage.Leave(out Problem: string): Boolean;
var
  Language: string;
begin
  Result := inherited Leave(Problem);
  if FList.ItemIndex < 0 then
    Exit;
  Language := FChoices[FList.ItemIndex].Code;
  if Language = FPlan^.Settings.Language then
    Exit;
  FPlan^.Settings.Language := Language;
  FPlan^.Settings.Region := RegionOfLanguage(Language);
  FPlan^.Settings.KeyboardLayout := KeyboardLayoutOfLanguage(Language);
  FPlan^.Settings.TimeZone := '';
end;

procedure TLanguagePage.TellPlaces;
begin
  TellMiddle(FWindow, 'language-list', FList);
end;

end.
