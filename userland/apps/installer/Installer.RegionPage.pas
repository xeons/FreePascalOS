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
  Region and time zone: the country (from the time zone database's
  list) and one of its zones (zone.tab's order, the most populous
  first), or any zone of the database with "Show every zone".
}
unit Installer.RegionPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.ComboBox,
  Controls.ListBox,
  Controls.Toggles,
  Installation.Choices,
  Installer.Pages;

type
  TRegionPage = class(TInstallerPage)
  private
    FRegions: TChoices;
    FZones: TChoices;
    FRegionBox: TComboBox;
    FZoneList: TListBox;
    FEveryZone: TCheckBox;
    procedure ListZones(const Selected: string);
    procedure RegionChosen(Sender: TControl);
    procedure EveryZoneClicked(Sender: TControl);
  public
    procedure Build;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
  end;

implementation

procedure TRegionPage.Build;
var
  Choice: TChoice;
begin
  AddText('Where is this computer? The region sets how dates, numbers and measurements are shown; the time ' +
    'zone sets the clock.');
  AddCaption('&Region:');
  FRegionBox := TComboBox.Create(Self);
  PlaceNext(FRegionBox, FieldWidth, FieldHeight);
  FRegions := RegionChoices;
  for Choice in FRegions do
    FRegionBox.Items.Add(Choice.Name + ' (' + Choice.Code + ')');
  FRegionBox.OnChange := @RegionChosen;
  AddCaption('&Time zone:');
  FZoneList := TListBox.Create(Self);
  PlaceNext(FZoneList, FieldWidth, 170);
  FEveryZone := TCheckBox.Create(Self);
  FEveryZone.Text := 'Show &every zone';
  PlaceNext(FEveryZone, FieldWidth, FieldHeight);
  FEveryZone.OnClick := @EveryZoneClicked;
end;

function TRegionPage.Title: string;
begin
  Result := 'Region and time zone';
end;

function TRegionPage.Name: string;
begin
  Result := 'region';
end;

procedure TRegionPage.ListZones(const Selected: string);
var
  Choice: TChoice;
  Region: string;
begin
  Region := '';
  if FRegionBox.ItemIndex >= 0 then
    Region := FRegions[FRegionBox.ItemIndex].Code;
  FZones := nil;
  if not FEveryZone.Checked then
    FZones := TimeZonesOfRegion(Region);
  if Length(FZones) = 0 then
    FZones := TimeZoneChoices;
  FZoneList.Items.Clear;
  for Choice in FZones do
    if Choice.Name <> '' then
      FZoneList.Items.Add(Choice.Code + ' - ' + Choice.Name)
    else
      FZoneList.Items.Add(Choice.Code);
  FZoneList.ItemIndex := IndexOfChoice(FZones, Selected);
  if (FZoneList.ItemIndex < 0) and (Length(FZones) > 0) then
    FZoneList.ItemIndex := 0;
end;

procedure TRegionPage.RegionChosen(Sender: TControl);
begin
  ListZones('');
end;

procedure TRegionPage.EveryZoneClicked(Sender: TControl);
begin
  ListZones(FPlan^.Settings.TimeZone);
end;

procedure TRegionPage.Enter;
begin
  FRegionBox.ItemIndex := IndexOfChoice(FRegions, FPlan^.Settings.Region);
  ListZones(FPlan^.Settings.TimeZone);
end;

function TRegionPage.Leave(out Problem: string): Boolean;
begin
  Result := inherited Leave(Problem);
  if FRegionBox.ItemIndex >= 0 then
    FPlan^.Settings.Region := FRegions[FRegionBox.ItemIndex].Code;
  if FZoneList.ItemIndex >= 0 then
    FPlan^.Settings.TimeZone := FZones[FZoneList.ItemIndex].Code;
  if FPlan^.Settings.TimeZone = '' then
  begin
    Problem := 'Choose a time zone.';
    Result := False;
  end;
end;

end.
