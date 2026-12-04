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
  How the desktop shows its icons, in the user's settings (group
  Desktop), taken at once when they change:

    IconSize = 32              16 to 96 units (View: small 16, medium
                               32, large 48; Ctrl with the wheel)
    AutoArrange = false        the icons fill the grid in their order
    AlignToGrid = true         dragged icons go to the nearest cell
    ShowIcons = true           false: the wallpaper alone
    SortBy = "name"            name, size, type or date
    SystemIcons = ["computer", "home", "trash"]
                               the system's icons shown (Desktop icon
                               settings): computer, home, network,
                               trash, control-panel
    IconPlaces = ["12 4 file:Notes.txt", ...]
                               where each icon was put (X Y KEY,
                               logical units in the part of the display
                               the taskbar leaves)
}
unit Desktop.IconSettings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Desktop.DesktopItems,
  Desktop.IconArrangement;

const
  IconSizeSetting = 'Desktop/IconSize';
  AutoArrangeSetting = 'Desktop/AutoArrange';
  AlignToGridSetting = 'Desktop/AlignToGrid';
  ShowIconsSetting = 'Desktop/ShowIcons';
  SortBySetting = 'Desktop/SortBy';
  SystemIconsSetting = 'Desktop/SystemIcons';
  IconPlacesSetting = 'Desktop/IconPlaces';

type
  TDesktopIconOptions = record
    IconSize: LongInt;
    AutoArrange: Boolean;
    AlignToGrid: Boolean;
    ShowIcons: Boolean;
    SortKey: TDesktopSortKey;
    SystemIcons: TSystemIcons;
  end;

function DefaultDesktopIconOptions: TDesktopIconOptions;
function ReadDesktopIconOptions: TDesktopIconOptions;
procedure WriteDesktopIconOptions(const Options: TDesktopIconOptions);
function ReadIconPlaces: TSavedPlaces;
procedure WriteIconPlaces(const Places: TSavedPlaces);
{ The system icons as a settings list and back. }
function SystemIconsToList(Icons: TSystemIcons): TStringArray;
function SystemIconsFromList(const List: TStringArray): TSystemIcons;

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

function DefaultDesktopIconOptions: TDesktopIconOptions;
begin
  Result.IconSize := MediumDesktopIconSize;
  Result.AutoArrange := False;
  Result.AlignToGrid := True;
  Result.ShowIcons := True;
  Result.SortKey := SortByName;
  Result.SystemIcons := DefaultSystemIcons;
end;

function SystemIconsToList(Icons: TSystemIcons): TStringArray;
var
  Icon: TSystemIcon;
begin
  Result := nil;
  for Icon := Low(TSystemIcon) to High(TSystemIcon) do
    if Icon in Icons then
      Insert(SystemIconNames[Icon], Result, Length(Result));
end;

function SystemIconsFromList(const List: TStringArray): TSystemIcons;
var
  Icon: TSystemIcon;
  Index: LongInt;
begin
  Result := [];
  for Index := 0 to High(List) do
    for Icon := Low(TSystemIcon) to High(TSystemIcon) do
      if SystemIconNames[Icon] = List[Index] then
        Include(Result, Icon);
end;

function ReadDesktopIconOptions: TDesktopIconOptions;
var
  Store: TSettings;
  Defaults: TDesktopIconOptions;
begin
  Defaults := DefaultDesktopIconOptions;
  Store := OpenSettings;
  try
    Result.IconSize := Store.ReadIntegerWithin(IconSizeSetting, Defaults.IconSize, 16, 96);
    Result.AutoArrange := Store.ReadBoolean(AutoArrangeSetting, Defaults.AutoArrange);
    Result.AlignToGrid := Store.ReadBoolean(AlignToGridSetting, Defaults.AlignToGrid);
    Result.ShowIcons := Store.ReadBoolean(ShowIconsSetting, Defaults.ShowIcons);
    Result.SortKey := SortKeyOfName(Store.ReadString(SortBySetting, SortKeyNames[Defaults.SortKey]));
    Result.SystemIcons := SystemIconsFromList(Store.ReadList(SystemIconsSetting,
      SystemIconsToList(Defaults.SystemIcons)));
  finally
    Store.Free;
  end;
end;

procedure WriteDesktopIconOptions(const Options: TDesktopIconOptions);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(IconSizeSetting, Options.IconSize);
    Store.WriteBoolean(AutoArrangeSetting, Options.AutoArrange);
    Store.WriteBoolean(AlignToGridSetting, Options.AlignToGrid);
    Store.WriteBoolean(ShowIconsSetting, Options.ShowIcons);
    Store.WriteString(SortBySetting, SortKeyNames[Options.SortKey]);
    Store.WriteList(SystemIconsSetting, SystemIconsToList(Options.SystemIcons));
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

function ReadIconPlaces: TSavedPlaces;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := SavedPlacesFromList(Store.ReadList(IconPlacesSetting, nil));
  finally
    Store.Free;
  end;
end;

procedure WriteIconPlaces(const Places: TSavedPlaces);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteList(IconPlacesSetting, SavedPlacesToList(Places));
  finally
    Store.Free;
  end;
end;

end.
