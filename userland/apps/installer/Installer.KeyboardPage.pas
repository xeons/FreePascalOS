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
  The keyboard layout: the layout files (Installation.Choices); the one
  chosen is put in use at once (Configuration.KeyboardSettings.
  ApplyKeyboardSettingsNow: root gives the kernel its layouts), so the
  test field under the list types with it. The installed system keeps
  it in its settings (Installation.SystemSettings).
}
unit Installer.KeyboardPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.ListBox,
  Controls.EditBox,
  Installation.Choices,
  Installer.Pages;

type
  TKeyboardPage = class(TInstallerPage)
  private
    FLayouts: TChoices;
    FList: TListBox;
    FTestField: TEditBox;
    procedure LayoutChosen(Sender: TControl);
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
  SysUtils,
  Sys.Keyboard,
  Configuration.KeyboardSettings,
  Installer.Output;

procedure TKeyboardPage.Build;
var
  Choice: TChoice;
begin
  AddText('Which keyboard does this computer have? Type in the field below to try the layout.');
  AddCaption('&Keyboard layout:');
  FList := TListBox.Create(Self);
  PlaceNext(FList, FieldWidth, 170);
  FLayouts := KeyboardLayoutChoices;
  for Choice in FLayouts do
    FList.Items.Add(Choice.Name + ' (' + Choice.Code + ')');
  FList.OnChange := @LayoutChosen;
  AddCaption('&Try it:');
  FTestField := TEditBox.Create(Self);
  FTestField.Placeholder := 'Type here to test the keyboard';
  PlaceNext(FTestField, FieldWidth, FieldHeight);
end;

function TKeyboardPage.Title: string;
begin
  Result := 'Keyboard';
end;

function TKeyboardPage.Name: string;
begin
  Result := 'keyboard';
end;

procedure TKeyboardPage.LayoutChosen(Sender: TControl);
var
  Problem: string;
begin
  if FList.ItemIndex < 0 then
    Exit;
  if ApplyKeyboardSettingsNow(NewKeyboardSettings(FLayouts[FList.ItemIndex].Code), Problem) <> 0 then
    Say('layout ' + FLayouts[FList.ItemIndex].Code + ' not in use: ' + Problem)
  else
    Say('layout ' + FLayouts[FList.ItemIndex].Code);
end;

procedure TKeyboardPage.Enter;
var
  Names: TStringArray;
begin
  { The first of a plan's layouts ("de,us") is the one typed with. }
  Names := SplitLayoutNames(FPlan^.Settings.KeyboardLayout);
  if Length(Names) > 0 then
    FList.ItemIndex := IndexOfChoice(FLayouts, Names[0])
  else
    FList.ItemIndex := -1;
  LayoutChosen(nil);
end;

function TKeyboardPage.Leave(out Problem: string): Boolean;
begin
  Result := inherited Leave(Problem);
  if FList.ItemIndex >= 0 then
    FPlan^.Settings.KeyboardLayout := FLayouts[FList.ItemIndex].Code;
end;

procedure TKeyboardPage.TellPlaces;
begin
  TellMiddle(FWindow, 'keyboard-test', FTestField);
end;

end.
