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
  Makes the program pane's rows (Desktop.StartRows) from the installed
  programs (Desktop.Programs) and the user's settings:

  - the programs: the pinned ones (installed ones only), a separator,
    then the most used (Desktop.ProgramUsage), as many as the options
    say; while too few have been started, the usual programs fill the
    list (those the user took off it excepted); none while the user
    keeps no recent programs;
  - All Programs: Desktop.ProgramTree's rows with the new programs
    highlighted (when the options say so);
  - the search's results: a heading per group with how many it has, the
    results, then "See more results" (or a line saying nothing matched).

  A program has an arrow to its recent item list when anything is
  pinned to its list or (while recent items are kept) it opened
  anything lately.
}
unit Desktop.StartRowBuilder;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Desktop.StartRows,
  Desktop.StartMenuOptions,
  Desktop.StartSearchModel;

function BuildProgramRows(const Options: TStartMenuOptions; const Pins, NewPrograms: TStringArray): TStartRows;
function BuildAllProgramsRows(const Options: TStartMenuOptions; const Expanded, NewPrograms: TStringArray): TStartRows;
function BuildSearchRows(const Results: TSearchResults; const Query: string): TStartRows;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Configuration.ProgramInfo,
  Configuration.ProgramMenuStore,
  Desktop.Programs,
  Desktop.ProgramUsage,
  Desktop.ProgramTree,
  Desktop.StartMenuOptionStore,
  Desktop.StartMenuSettings,
  Desktop.StartTargets;

function ProgramRow(Index: LongInt; Pinned: Boolean; Store: TSettings; const Options: TStartMenuOptions;
  const NewPrograms: TStringArray): TStartRow;
var
  Command: string;
begin
  Result := Default(TStartRow);
  Command := DesktopPrograms[Index].Command;
  Result.Kind := StartRowProgram;
  Result.Caption := DesktopPrograms[Index].Caption;
  Result.IconName := DesktopPrograms[Index].IconName;
  Result.FallbackIcon := DesktopPrograms[Index].ThemeIconName;
  Result.Command := Command;
  Result.Target := ProgramTarget(Command);
  Result.Pinned := Pinned;
  Result.Highlighted := Options.HighlightNew and ContainsText(NewPrograms, Command);
  Result.HasList := (Length(PinnedItemsIn(Store, Command)) > 0) or
    (Options.StoreRecentItems and (Length(RecentItemsIn(Store, Command)) > 0));
end;

function BuildProgramRows(const Options: TStartMenuOptions; const Pins, NewPrograms: TStringArray): TStartRows;
var
  Store: TSettings;
  Index: LongInt;
  Found: LongInt;
  Shown: TStringArray;
  Frequent: TStringArray;
  Removed: TStringArray;
  Defaults: TStringArray;
  Separator: TStartRow;
  Listed: LongInt;
begin
  Result := nil;
  Shown := nil;
  Store := OpenSettings;
  try
    for Index := 0 to High(Pins) do
    begin
      Found := IndexOfDesktopProgram(Pins[Index]);
      if (Found < 0) or ContainsText(Shown, Pins[Index]) then
        Continue;
      Insert(ProgramRow(Found, True, Store, Options, NewPrograms), Result, Length(Result));
      Insert(Pins[Index], Shown, Length(Shown));
    end;
    if Options.StoreRecentPrograms and (Options.RecentProgramCount > 0) then
    begin
      Frequent := RankedPrograms(LoadProgramUses(Store), Shown, MostRememberedPrograms);
      Removed := LoadRemovedPrograms(Store);
      Defaults := DefaultFrequentPrograms;
      for Index := 0 to High(Defaults) do
        if not ContainsText(Frequent, Defaults[Index]) and not ContainsText(Removed, Defaults[Index]) then
          Insert(Defaults[Index], Frequent, Length(Frequent));
      if Length(Result) > 0 then
      begin
        Separator := Default(TStartRow);
        Separator.Kind := StartRowSeparator;
        Insert(Separator, Result, Length(Result));
      end;
      Listed := 0;
      for Index := 0 to High(Frequent) do
      begin
        if Listed >= Options.RecentProgramCount then
          Break;
        Found := IndexOfDesktopProgram(Frequent[Index]);
        if (Found < 0) or ContainsText(Shown, Frequent[Index]) then
          Continue;
        Insert(ProgramRow(Found, False, Store, Options, NewPrograms), Result, Length(Result));
        Inc(Listed);
      end;
      { A separator with nothing after it goes. }
      if (Length(Result) > 0) and (Result[High(Result)].Kind = StartRowSeparator) then
        SetLength(Result, Length(Result) - 1);
    end;
  finally
    Store.Free;
  end;
end;

function BuildAllProgramsRows(const Options: TStartMenuOptions; const Expanded, NewPrograms: TStringArray): TStartRows;
var
  Programs: TTreePrograms;
  Tree: TTreeRows;
  Index: LongInt;
  Found: LongInt;
  Entry: TTreeProgram;
  Row: TStartRow;
begin
  Programs := nil;
  for Index := 0 to DesktopProgramCount - 1 do
  begin
    Entry.Command := DesktopPrograms[Index].Command;
    Entry.Caption := DesktopPrograms[Index].Caption;
    Entry.Folder := ProgramCategoryNames[DesktopPrograms[Index].Category];
    Entry.FolderOrder := Ord(DesktopPrograms[Index].Category);
    Entry.IsNew := Options.HighlightNew and ContainsText(NewPrograms, Entry.Command);
    Insert(Entry, Programs, Length(Programs));
  end;
  Tree := BuildProgramTree(Programs, Expanded, Options.SortByName);
  Result := nil;
  for Index := 0 to High(Tree) do
  begin
    Row := Default(TStartRow);
    Row.Caption := Tree[Index].Caption;
    Row.Folder := Tree[Index].Folder;
    Row.Depth := Tree[Index].Depth;
    Row.Expanded := Tree[Index].Expanded;
    Row.Highlighted := Tree[Index].Highlighted;
    if Tree[Index].Kind = TreeFolder then
    begin
      Row.Kind := StartRowFolder;
      if Row.Expanded then
        Row.IconName := 'folder-open'
      else
        Row.IconName := 'folder';
    end
    else
    begin
      Row.Kind := StartRowProgram;
      Row.Command := Tree[Index].Command;
      Row.Target := ProgramTarget(Row.Command);
      Found := IndexOfDesktopProgram(Row.Command);
      if Found >= 0 then
      begin
        Row.IconName := DesktopPrograms[Found].IconName;
        Row.FallbackIcon := DesktopPrograms[Found].ThemeIconName;
      end;
    end;
    Insert(Row, Result, Length(Result));
  end;
end;

function BuildSearchRows(const Results: TSearchResults; const Query: string): TStartRows;
var
  Index: LongInt;
  Group: TSearchGroup;
  Row: TStartRow;
  Found: LongInt;
begin
  Result := nil;
  Group := High(TSearchGroup);
  for Index := 0 to High(Results) do
  begin
    if (Index = 0) or (Results[Index].Candidate.Group <> Group) then
    begin
      Group := Results[Index].Candidate.Group;
      Row := Default(TStartRow);
      Row.Kind := StartRowHeading;
      Row.Caption := GroupCaptions[Group] + ' (' + IntToStr(CountInGroup(Results, Group)) + ')';
      Insert(Row, Result, Length(Result));
    end;
    Row := Default(TStartRow);
    Row.Kind := StartRowResult;
    Row.Caption := Results[Index].Candidate.Caption;
    Row.Target := Results[Index].Candidate.Target;
    Row.IconName := Results[Index].Candidate.IconName;
    if Group = GroupPrograms then
    begin
      Row.Command := Copy(Row.Target, Pos(#9, Row.Target) + 1, MaxInt);
      Found := IndexOfDesktopProgram(Row.Command);
      if Found >= 0 then
        Row.FallbackIcon := DesktopPrograms[Found].ThemeIconName;
    end;
    Insert(Row, Result, Length(Result));
  end;
  if Length(Results) = 0 then
  begin
    Row := Default(TStartRow);
    Row.Kind := StartRowMessage;
    Row.Caption := 'No items match your search.';
    Insert(Row, Result, Length(Result));
  end;
  Row := Default(TStartRow);
  Row.Kind := StartRowSeeMore;
  Row.Caption := 'See more results';
  Row.IconName := 'action-search';
  Row.Target := SearchTarget(Trim(Query));
  Insert(Row, Result, Length(Result));
end;

end.
