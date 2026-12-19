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
  Optional packages: those the medium carries (its package cache,
  installed without a network) to tick, and more names to type, which
  come from the repositories.
}
unit Installer.PackagesPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.CheckedListBox,
  Controls.EditBox,
  Installer.Pages;

type
  TPackagesPage = class(TInstallerPage)
  private
    FOffered: TStringArray;
    FList: TCheckedListBox;
    FMore: TEditBox;
  public
    procedure Build;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
  end;

implementation

uses
  Installation.Plan,
  Installation.Packages;

procedure TPackagesPage.Build;
var
  Package: string;
begin
  AddText('Programs to add besides the system. Those listed are on this medium; others are fetched from ' +
    'the repositories, which needs the network.');
  AddCaption('&On this medium:');
  FList := TCheckedListBox.Create(Self);
  PlaceNext(FList, FieldWidth, 180);
  FOffered := CachedPackageNames;
  for Package in FOffered do
    FList.Items.Add(Package);
  if Length(FOffered) = 0 then
    FList.Items.Add('(none)');
  AddCaption('&More (names, separated by spaces):');
  FMore := TEditBox.Create(Self);
  PlaceNext(FMore, FieldWidth, FieldHeight);
end;

function TPackagesPage.Title: string;
begin
  Result := 'Packages';
end;

function TPackagesPage.Name: string;
begin
  Result := 'packages';
end;

procedure TPackagesPage.Enter;
var
  Index: Integer;
  Wanted: string;
  More: string;
begin
  More := '';
  for Wanted in FPlan^.Packages do
  begin
    Index := High(FOffered);
    while (Index >= 0) and (FOffered[Index] <> Wanted) do
      Dec(Index);
    if Index >= 0 then
      FList.Checked[Index] := True
    else
      More := Trim(More + ' ' + Wanted);
  end;
  FMore.Text := More;
end;

function TPackagesPage.Leave(out Problem: string): Boolean;
var
  Index: Integer;
  Package: string;
begin
  Result := inherited Leave(Problem);
  FPlan^.Packages := nil;
  for Index := 0 to High(FOffered) do
    if FList.Checked[Index] then
      AddPackage(FPlan^, FOffered[Index]);
  for Package in FMore.Text.Split([' ', ','], TStringSplitOptions.ExcludeEmpty) do
    AddPackage(FPlan^, Package);
end;

end.
