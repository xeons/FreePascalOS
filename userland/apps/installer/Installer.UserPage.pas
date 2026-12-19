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
  The user: full name, user name (suggested from the full name), the
  password twice, whether they administer the computer (the wheel
  group) and whether they are logged in without a password at start.
  root gets no password of its own (the administrators administer).
}
unit Installer.UserPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.EditBox,
  Controls.Toggles,
  Installer.Pages;

type
  TUserPage = class(TInstallerPage)
  private
    FFullName: TEditBox;
    FUserName: TEditBox;
    FPassword: TEditBox;
    FRepeated: TEditBox;
    FAdministrator: TCheckBox;
    FAutomatic: TCheckBox;
    FNameTyped: Boolean;
    function AddField(const Caption: string; Hidden: Boolean): TEditBox;
    procedure FullNameChanged(Sender: TControl);
    procedure UserNameChanged(Sender: TControl);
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
  Installer.Output;

function TUserPage.AddField(const Caption: string; Hidden: Boolean): TEditBox;
begin
  AddCaption(Caption);
  Result := TEditBox.Create(Self);
  Result.HidesText := Hidden;
  PlaceNext(Result, FieldWidth, FieldHeight);
end;

procedure TUserPage.Build;
begin
  AddText('Who will use this computer?');
  FFullName := AddField('Your &full name:', False);
  FFullName.OnChange := @FullNameChanged;
  FUserName := AddField('Your &user name (to log in with):', False);
  FUserName.OnChange := @UserNameChanged;
  FPassword := AddField('&Password:', True);
  FRepeated := AddField('&Confirm the password:', True);
  FAdministrator := TCheckBox.Create(Self);
  FAdministrator.Text := '&Administer this computer (install programs, change the system''s settings)';
  PlaceNext(FAdministrator, 2 * FieldWidth, FieldHeight);
  FAutomatic := TCheckBox.Create(Self);
  FAutomatic.Text := '&Log in automatically';
  PlaceNext(FAutomatic, 2 * FieldWidth, FieldHeight);
end;

function TUserPage.Title: string;
begin
  Result := 'User';
end;

function TUserPage.Name: string;
begin
  Result := 'user';
end;

{ The first word of the full name in small letters, what a user name may
  hold. }
function SuggestedUserName(const FullName: string): string;
var
  Character: Char;
begin
  Result := '';
  for Character in LowerCase(FullName) do
    if Character in ['a'..'z', '0'..'9'] then
      Result := Result + Character
    else if (Character = ' ') and (Result <> '') then
      Break;
end;

procedure TUserPage.FullNameChanged(Sender: TControl);
begin
  if not FNameTyped then
  begin
    FUserName.Text := SuggestedUserName(FFullName.Text);
    FNameTyped := False;
  end;
end;

procedure TUserPage.UserNameChanged(Sender: TControl);
begin
  FNameTyped := FUserName.Focused;
end;

procedure TUserPage.Enter;
begin
  FFullName.Text := FPlan^.User.FullName;
  FUserName.Text := FPlan^.User.Name;
  FNameTyped := FPlan^.User.Name <> '';
  FPassword.Text := FPlan^.User.Password;
  FRepeated.Text := FPlan^.User.Password;
  FAdministrator.Checked := FPlan^.User.IsAdministrator;
  FAutomatic.Checked := FPlan^.User.LogsInAutomatically;
  { Automatic login is the boot options', which a first boot leaves be. }
  FAutomatic.Visible := not FPlan^.IsFirstBoot;
end;

function TUserPage.Leave(out Problem: string): Boolean;
begin
  Result := inherited Leave(Problem);
  FPlan^.User.FullName := FFullName.Text;
  FPlan^.User.Name := FUserName.Text;
  FPlan^.User.IsAdministrator := FAdministrator.Checked;
  FPlan^.User.LogsInAutomatically := FAutomatic.Checked and not FPlan^.IsFirstBoot;
  if FPassword.Text <> FRepeated.Text then
    Problem := 'The two passwords are not the same.'
  else if (FPassword.Text = '') and not FAutomatic.Checked then
    Problem := 'Choose a password (or log in automatically).'
  else if FUserName.Text = '' then
    Problem := 'Choose a user name.';
  FPlan^.User.Password := FPassword.Text;
  Result := Problem = '';
end;

procedure TUserPage.TellPlaces;
begin
  TellMiddle(FWindow, 'user-full-name', FFullName);
  TellMiddle(FWindow, 'user-name', FUserName);
  TellMiddle(FWindow, 'user-password', FPassword);
  TellMiddle(FWindow, 'user-repeated', FRepeated);
end;

end.
