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
  The Start menu's options as values, and the names they are kept by in
  the settings (Desktop.StartMenuOptionStore reads and writes them;
  checked on the host, tools/ShellTest).

    Style               the two-column menu (modern) or the cascading
                        menu of categories (classic)
    PowerAction         what the power button does: shut-down, restart,
                        sleep, lock or log-off
    StoreRecentPrograms count the programs started, for the frequent
                        list (off: none counted, none shown)
    StoreRecentItems    keep the documents programs open, for the
                        recent item lists (off: none kept, none shown)
    Places              each right-column place shown as a link, as a
                        menu of what it holds, or hidden
    ContextMenus        right clicks and dragging in the menu
    HighlightNew        newly installed programs highlighted
    HoverOpens          submenus and recent item lists open when the
                        pointer rests on them
    SortByName          All Programs sorted by name (else in the
                        categories' order)
    SearchFiles         the search box looks through the user's files
    SearchPrograms      the search box looks through the programs and
                        the Control Panel
    LargeIcons          32-unit icons in the program list (else 16)
    RecentProgramCount  how many frequent programs are listed
    RecentItemCount     how many recent items a list holds
}
unit Desktop.StartMenuOptions;

{$mode objfpc}
{$H+}

interface

const
  MostRecentPrograms = 30;
  MostRecentItems = 30;

type
  TStartMenuStyle = (StartMenuModern, StartMenuClassic);
  { What the power button does (switching users and hibernating are
    left out: the system has neither). }
  TPowerAction = (PowerShutDown, PowerRestart, PowerSleep, PowerLock, PowerLogOff);
  { The right column's places, top to bottom. }
  TStartPlace = (PlaceUserFolder, PlaceDocuments, PlacePictures, PlaceMusic, PlaceVideos, PlaceDownloads,
    PlaceGames, PlaceRecentItems, PlaceComputer, PlaceNetwork, PlaceConnectTo, PlaceControlPanel, PlaceRun);
  TPlaceDisplay = (DisplayLink, DisplayMenu, DisplayHidden);
  TPlaceDisplays = set of TPlaceDisplay;

  TStartMenuOptions = record
    Style: TStartMenuStyle;
    PowerAction: TPowerAction;
    StoreRecentPrograms: Boolean;
    StoreRecentItems: Boolean;
    Places: array[TStartPlace] of TPlaceDisplay;
    ContextMenus: Boolean;
    HighlightNew: Boolean;
    HoverOpens: Boolean;
    SortByName: Boolean;
    SearchFiles: Boolean;
    SearchPrograms: Boolean;
    LargeIcons: Boolean;
    RecentProgramCount: LongInt;
    RecentItemCount: LongInt;
  end;

const
  StyleNames: array[TStartMenuStyle] of string = ('modern', 'classic');
  PowerActionNames: array[TPowerAction] of string = ('shut-down', 'restart', 'sleep', 'lock', 'log-off');
  { What the power button and its menu say. }
  PowerActionCaptions: array[TPowerAction] of string = ('Shut down', 'Restart', 'Sleep', 'Lock', 'Log off');
  PlaceDisplayNames: array[TPlaceDisplay] of string = ('link', 'menu', 'hidden');
  { The keys the places are kept under (StartMenu/Places/KEY). }
  PlaceKeys: array[TStartPlace] of string = ('UserFolder', 'Documents', 'Pictures', 'Music', 'Videos',
    'Downloads', 'Games', 'RecentItems', 'Computer', 'Network', 'ConnectTo', 'ControlPanel', 'Run');
  { What the column and the Customize dialog call them (the user folder
    shows the user's name instead). }
  PlaceCaptions: array[TStartPlace] of string = ('Personal folder', 'Documents', 'Pictures', 'Music', 'Videos',
    'Downloads', 'Games', 'Recent Items', 'Computer', 'Network', 'Connect To', 'Control Panel', 'Run...');
  { The ways each place may be shown: a folder as a link or a menu of
    its contents; Recent Items only as a menu; Connect To (the network
    flyout) and Run (a dialog) only as links. }
  PlaceChoices: array[TStartPlace] of TPlaceDisplays = (
    [DisplayLink, DisplayMenu, DisplayHidden], [DisplayLink, DisplayMenu, DisplayHidden],
    [DisplayLink, DisplayMenu, DisplayHidden], [DisplayLink, DisplayMenu, DisplayHidden],
    [DisplayLink, DisplayMenu, DisplayHidden], [DisplayLink, DisplayMenu, DisplayHidden],
    [DisplayLink, DisplayMenu, DisplayHidden], [DisplayMenu, DisplayHidden],
    [DisplayLink, DisplayMenu, DisplayHidden], [DisplayLink, DisplayHidden],
    [DisplayLink, DisplayHidden], [DisplayLink, DisplayMenu, DisplayHidden],
    [DisplayLink, DisplayHidden]);

function DefaultStartMenuOptions: TStartMenuOptions;

function StyleFromName(const Name: string; Default: TStartMenuStyle): TStartMenuStyle;
function PowerActionFromName(const Name: string; Default: TPowerAction): TPowerAction;
function PlaceDisplayFromName(const Name: string; Default: TPlaceDisplay): TPlaceDisplay;
{ Display, or the place's nearest allowed choice when it is not one of
  them (a menu asked of a link-only place shows as a link). }
function AllowedDisplay(Place: TStartPlace; Display: TPlaceDisplay): TPlaceDisplay;
{ Whether a place is in the column at all. }
function PlaceShown(const Options: TStartMenuOptions; Place: TStartPlace): Boolean;

implementation

uses
  SysUtils;

function DefaultStartMenuOptions: TStartMenuOptions;
var
  Place: TStartPlace;
begin
  Result.Style := StartMenuModern;
  Result.PowerAction := PowerShutDown;
  Result.StoreRecentPrograms := True;
  Result.StoreRecentItems := True;
  for Place := Low(TStartPlace) to High(TStartPlace) do
    Result.Places[Place] := DisplayLink;
  Result.Places[PlaceVideos] := DisplayHidden;
  Result.Places[PlaceDownloads] := DisplayHidden;
  Result.Places[PlaceRecentItems] := DisplayHidden;
  Result.Places[PlaceNetwork] := DisplayHidden;
  Result.Places[PlaceRun] := DisplayHidden;
  Result.ContextMenus := True;
  Result.HighlightNew := True;
  Result.HoverOpens := True;
  Result.SortByName := True;
  Result.SearchFiles := True;
  Result.SearchPrograms := True;
  Result.LargeIcons := True;
  Result.RecentProgramCount := 10;
  Result.RecentItemCount := 10;
end;

function StyleFromName(const Name: string; Default: TStartMenuStyle): TStartMenuStyle;
var
  Style: TStartMenuStyle;
begin
  for Style := Low(TStartMenuStyle) to High(TStartMenuStyle) do
    if SameText(Name, StyleNames[Style]) then
      Exit(Style);
  Result := Default;
end;

function PowerActionFromName(const Name: string; Default: TPowerAction): TPowerAction;
var
  Action: TPowerAction;
begin
  for Action := Low(TPowerAction) to High(TPowerAction) do
    if SameText(Name, PowerActionNames[Action]) then
      Exit(Action);
  Result := Default;
end;

function PlaceDisplayFromName(const Name: string; Default: TPlaceDisplay): TPlaceDisplay;
var
  Display: TPlaceDisplay;
begin
  for Display := Low(TPlaceDisplay) to High(TPlaceDisplay) do
    if SameText(Name, PlaceDisplayNames[Display]) then
      Exit(Display);
  Result := Default;
end;

function AllowedDisplay(Place: TStartPlace; Display: TPlaceDisplay): TPlaceDisplay;
begin
  if Display in PlaceChoices[Place] then
    Exit(Display);
  if (Display = DisplayMenu) and (DisplayLink in PlaceChoices[Place]) then
    Exit(DisplayLink);
  if (Display = DisplayLink) and (DisplayMenu in PlaceChoices[Place]) then
    Exit(DisplayMenu);
  Result := DisplayHidden;
end;

function PlaceShown(const Options: TStartMenuOptions; Place: TStartPlace): Boolean;
begin
  Result := AllowedDisplay(Place, Options.Places[Place]) <> DisplayHidden;
end;

end.
