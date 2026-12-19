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
  The computer's name on the network (the host name), suggested from
  the user's name.
}
unit Installer.ComputerPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.EditBox,
  Installer.Pages;

type
  TComputerPage = class(TInstallerPage)
  private
    FHostName: TEditBox;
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
  Installation.Plan,
  Installer.Output;

procedure TComputerPage.Build;
begin
  AddText('What is this computer called? Other computers on the network see it by this name: letters, digits ' +
    'and hyphens.');
  AddCaption('&Computer name:');
  FHostName := TEditBox.Create(Self);
  PlaceNext(FHostName, FieldWidth, FieldHeight);
end;

function TComputerPage.Title: string;
begin
  Result := 'Computer name';
end;

function TComputerPage.Name: string;
begin
  Result := 'computer';
end;

procedure TComputerPage.Enter;
var
  HostName: string;
begin
  HostName := FPlan^.Settings.HostName;
  if ((HostName = '') or (HostName = 'fpos')) and (FPlan^.User.Name <> '') then
    HostName := FPlan^.User.Name + '-pc';
  FHostName.Text := HostName;
end;

function TComputerPage.Leave(out Problem: string): Boolean;
begin
  Result := inherited Leave(Problem);
  FPlan^.Settings.HostName := Trim(FHostName.Text);
  if not IsValidHostName(FPlan^.Settings.HostName) then
    Problem := 'The computer name may hold letters, digits, - and . (63 at most).';
  Result := Problem = '';
end;

procedure TComputerPage.TellPlaces;
begin
  TellMiddle(FWindow, 'host-name', FHostName);
end;

end.
