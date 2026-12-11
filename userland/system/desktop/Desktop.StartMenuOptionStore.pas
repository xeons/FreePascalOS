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
  What the Start menu keeps in a settings store (the user's:
  Desktop.StartMenuSettings opens it; a test's in memory,
  tools/ShellTest), group StartMenu:

    StartMenu/Style = "modern"            StartMenu/PowerButton = "shut-down"
    StartMenu/StoreRecentPrograms = true  StartMenu/StoreRecentItems = true
    StartMenu/Places/Documents = "link"   (each place: link, menu, hidden)
    StartMenu/ContextMenus = true         StartMenu/HighlightNew = true
    StartMenu/HoverOpens = true           StartMenu/SortByName = true
    StartMenu/SearchFiles = true          StartMenu/SearchPrograms = true
    StartMenu/LargeIcons = true           StartMenu/RecentPrograms = 10
    StartMenu/RecentItems = 10
    StartMenu/PinnedPrograms = ["browser", "files"]
    StartMenu/ProgramUses = ["notepad<TAB>1900<TAB>12", ...]
    StartMenu/KnownPrograms = ["notepad", ...]
    StartMenu/RemovedPrograms = ["paint"]   (taken off the frequent list)

  StoreRecentItems is read by libconfiguration too
  (Configuration.ProgramMenuStore), which keeps no recent items while it
  is off. KnownPrograms are the programs seen installed before: one not
  among them (and not started since) is new. The first time there is
  no such list, every program installed then counts as known.
}
unit Desktop.StartMenuOptionStore;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.Settings,
  Desktop.StartMenuOptions,
  Desktop.ProgramUsage;

const
  StartMenuSettingsGroup = 'StartMenu';

function LoadStartMenuOptions(Store: TSettings): TStartMenuOptions;
procedure SaveStartMenuOptions(Store: TSettings; const Options: TStartMenuOptions);

{ The programs pinned to the Start menu (their commands), in order. }
function LoadStartPins(Store: TSettings): TStringArray;
procedure SaveStartPins(Store: TSettings; const Pins: TStringArray);

function LoadProgramUses(Store: TSettings): TProgramUses;
procedure SaveProgramUses(Store: TSettings; const History: TProgramUses);
{ Command started: counted (unless the user keeps no recent programs)
  and known from now on. }
procedure NoteProgramStartedIn(Store: TSettings; const Command: string);

{ Command taken off the frequent list (Remove from this list): its
  count forgotten, and it no longer fills the list by default until it
  is started again. }
procedure ForgetProgramIn(Store: TSettings; const Command: string);
{ The programs taken off the list that way. }
function LoadRemovedPrograms(Store: TSettings): TStringArray;

{ The programs of Installed that are new: not known before. The first
  time, all of them become known and none is new. }
function NewProgramsIn(Store: TSettings; const Installed: TStringArray): TStringArray;
{ Pure: the commands of Installed not in Known. }
function NewlyInstalled(const Installed, Known: TStringArray): TStringArray;

{ The pinned programs to begin with, and the programs that fill the
  frequent list while too few have been started. }
function DefaultStartPins: TStringArray;
function DefaultFrequentPrograms: TStringArray;

{ Whether Text is among Items. }
function ContainsText(const Items: TStringArray; const Text: string): Boolean;

implementation

uses
  Configuration.Names,
  Configuration.ProgramMenuStore;

function Path(const Key: string): string;
begin
  Result := StartMenuSettingsGroup + SettingsPathSeparator + Key;
end;

function ContainsText(const Items: TStringArray; const Text: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Text then
      Exit(True);
  Result := False;
end;

function DefaultStartPins: TStringArray;
begin
  Result := nil;
  Insert('browser', Result, 0);
  Insert('files', Result, 1);
end;

function DefaultFrequentPrograms: TStringArray;
begin
  Result := nil;
  Insert('notepad', Result, Length(Result));
  Insert('calculator', Result, Length(Result));
  Insert('paint', Result, Length(Result));
  Insert('terminal', Result, Length(Result));
  Insert('imageviewer', Result, Length(Result));
  Insert('mediaplayer', Result, Length(Result));
  Insert('controlpanel', Result, Length(Result));
end;

function LoadStartMenuOptions(Store: TSettings): TStartMenuOptions;
var
  Defaults: TStartMenuOptions;
  Place: TStartPlace;
begin
  Defaults := DefaultStartMenuOptions;
  Result.Style := StyleFromName(Store.ReadString(Path('Style'), ''), Defaults.Style);
  Result.PowerAction := PowerActionFromName(Store.ReadString(Path('PowerButton'), ''), Defaults.PowerAction);
  Result.StoreRecentPrograms := Store.ReadBoolean(Path('StoreRecentPrograms'), Defaults.StoreRecentPrograms);
  Result.StoreRecentItems := Store.ReadBoolean(StoreRecentItemsPath, Defaults.StoreRecentItems);
  for Place := Low(TStartPlace) to High(TStartPlace) do
    Result.Places[Place] := AllowedDisplay(Place, PlaceDisplayFromName(Store.ReadString(Path('Places/' +
      PlaceKeys[Place]), ''), Defaults.Places[Place]));
  Result.ContextMenus := Store.ReadBoolean(Path('ContextMenus'), Defaults.ContextMenus);
  Result.HighlightNew := Store.ReadBoolean(Path('HighlightNew'), Defaults.HighlightNew);
  Result.HoverOpens := Store.ReadBoolean(Path('HoverOpens'), Defaults.HoverOpens);
  Result.SortByName := Store.ReadBoolean(Path('SortByName'), Defaults.SortByName);
  Result.SearchFiles := Store.ReadBoolean(Path('SearchFiles'), Defaults.SearchFiles);
  Result.SearchPrograms := Store.ReadBoolean(Path('SearchPrograms'), Defaults.SearchPrograms);
  Result.LargeIcons := Store.ReadBoolean(Path('LargeIcons'), Defaults.LargeIcons);
  Result.RecentProgramCount := Store.ReadIntegerWithin(Path('RecentPrograms'), Defaults.RecentProgramCount, 0,
    MostRecentPrograms);
  Result.RecentItemCount := Store.ReadIntegerWithin(Path('RecentItems'), Defaults.RecentItemCount, 0,
    MostRecentItems);
end;

procedure SaveStartMenuOptions(Store: TSettings; const Options: TStartMenuOptions);
var
  Place: TStartPlace;
begin
  Store.WriteString(Path('Style'), StyleNames[Options.Style]);
  Store.WriteString(Path('PowerButton'), PowerActionNames[Options.PowerAction]);
  Store.WriteBoolean(Path('StoreRecentPrograms'), Options.StoreRecentPrograms);
  Store.WriteBoolean(StoreRecentItemsPath, Options.StoreRecentItems);
  for Place := Low(TStartPlace) to High(TStartPlace) do
    Store.WriteString(Path('Places/' + PlaceKeys[Place]), PlaceDisplayNames[AllowedDisplay(Place,
      Options.Places[Place])]);
  Store.WriteBoolean(Path('ContextMenus'), Options.ContextMenus);
  Store.WriteBoolean(Path('HighlightNew'), Options.HighlightNew);
  Store.WriteBoolean(Path('HoverOpens'), Options.HoverOpens);
  Store.WriteBoolean(Path('SortByName'), Options.SortByName);
  Store.WriteBoolean(Path('SearchFiles'), Options.SearchFiles);
  Store.WriteBoolean(Path('SearchPrograms'), Options.SearchPrograms);
  Store.WriteBoolean(Path('LargeIcons'), Options.LargeIcons);
  Store.WriteInteger(Path('RecentPrograms'), Options.RecentProgramCount);
  Store.WriteInteger(Path('RecentItems'), Options.RecentItemCount);
  { Turning the counting off forgets what was counted. }
  if not Options.StoreRecentPrograms then
    Store.WriteList(Path('ProgramUses'), nil);
end;

function LoadStartPins(Store: TSettings): TStringArray;
begin
  Result := Store.ReadList(Path('PinnedPrograms'), DefaultStartPins);
end;

procedure SaveStartPins(Store: TSettings; const Pins: TStringArray);
begin
  Store.WriteList(Path('PinnedPrograms'), Pins);
end;

function LoadProgramUses(Store: TSettings): TProgramUses;
begin
  Result := DecodeProgramUses(Store.ReadList(Path('ProgramUses'), nil));
end;

procedure SaveProgramUses(Store: TSettings; const History: TProgramUses);
begin
  Store.WriteList(Path('ProgramUses'), EncodeProgramUses(History));
end;

function IndexOfText(const Items: TStringArray; const Text: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Text then
      Exit(Index);
  Result := -1;
end;

function LoadRemovedPrograms(Store: TSettings): TStringArray;
begin
  Result := Store.ReadList(Path('RemovedPrograms'), nil);
end;

procedure ForgetProgramIn(Store: TSettings; const Command: string);
var
  History: TProgramUses;
  Removed: TStringArray;
begin
  History := LoadProgramUses(Store);
  ForgetProgramUse(History, Command);
  SaveProgramUses(Store, History);
  Removed := LoadRemovedPrograms(Store);
  if not ContainsText(Removed, Command) then
  begin
    Insert(Command, Removed, Length(Removed));
    Store.WriteList(Path('RemovedPrograms'), Removed);
  end;
end;

procedure NoteProgramStartedIn(Store: TSettings; const Command: string);
var
  History: TProgramUses;
  Known: TStringArray;
  Removed: TStringArray;
begin
  if Command = '' then
    Exit;
  if Store.ReadBoolean(Path('StoreRecentPrograms'), True) then
  begin
    History := LoadProgramUses(Store);
    NoteProgramUse(History, Command);
    SaveProgramUses(Store, History);
  end;
  Removed := LoadRemovedPrograms(Store);
  if ContainsText(Removed, Command) then
  begin
    Delete(Removed, IndexOfText(Removed, Command), 1);
    Store.WriteList(Path('RemovedPrograms'), Removed);
  end;
  Known := Store.ReadList(Path('KnownPrograms'), nil);
  if not ContainsText(Known, Command) then
  begin
    Insert(Command, Known, Length(Known));
    Store.WriteList(Path('KnownPrograms'), Known);
  end;
end;

function NewlyInstalled(const Installed, Known: TStringArray): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to High(Installed) do
    if not ContainsText(Known, Installed[Index]) then
      Insert(Installed[Index], Result, Length(Result));
end;

function NewProgramsIn(Store: TSettings; const Installed: TStringArray): TStringArray;
const
  Missing = #0;
var
  Known: TStringArray;
  FirstTime: TStringArray;
begin
  FirstTime := nil;
  Insert(Missing, FirstTime, 0);
  Known := Store.ReadList(Path('KnownPrograms'), FirstTime);
  if (Length(Known) = 1) and (Known[0] = Missing) then
  begin
    Store.WriteList(Path('KnownPrograms'), Installed);
    Exit(nil);
  end;
  Result := NewlyInstalled(Installed, Known);
end;

end.
