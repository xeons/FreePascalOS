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
  The Start menu's plain logic: ranking the programs started
  (Desktop.ProgramUsage), its options and what the settings keep of
  them (Desktop.StartMenuOptions, Desktop.StartMenuOptionStore), new
  programs, pins (Desktop.StartPins), All Programs' rows
  (Desktop.ProgramTree), the search's matching and groups
  (Desktop.StartSearchModel) and the recent item lists
  (Desktop.RecentItemLists over Configuration.ProgramMenuStore), in a
  settings store in memory.
}
unit ShellTest.StartMenu;

{$mode objfpc}
{$H+}

interface

procedure CheckProgramRanking;
procedure CheckStartMenuOptions;
procedure CheckStartPinsAndNewPrograms;
procedure CheckProgramTree;
procedure CheckStartSearch;
procedure CheckRecentItemStorage;

implementation

uses
  SysUtils,
  Configuration.Scopes,
  Configuration.Settings,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenuStore,
  SettingsTest.MemoryStorage,
  Desktop.ProgramUsage,
  Desktop.StartMenuOptions,
  Desktop.StartMenuOptionStore,
  Desktop.StartPins,
  Desktop.ProgramTree,
  Desktop.StartSearchModel,
  Desktop.RecentItemLists,
  ShellTest.Checks;

function MemorySettings(Storage: TMemoryStorage): TSettings;
begin
  Result := TSettings.Create(TSettingsScope.Create(Storage, False), nil);
end;

function Joined(const Items: TStringArray): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Items) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + Items[Index];
  end;
end;

function Texts(const Items: array of string): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for Index := 0 to High(Items) do
    Result[Index] := Items[Index];
end;

procedure CheckProgramRanking;
var
  History: TProgramUses;
  Back: TProgramUses;
  Index: LongInt;
begin
  History := nil;
  NoteProgramUse(History, 'notepad');
  NoteProgramUse(History, 'notepad');
  NoteProgramUse(History, 'paint');
  CheckText('ranking: the program started most first', Joined(RankedPrograms(History, [], 10)), 'notepad,paint');
  CheckNumber('ranking: a start counts one, older starts fade by a tenth',
    History[IndexOfProgramUse(History, 'notepad')].Score, (1000 * 9 div 10 + 1000) * 9 div 10);
  NoteProgramUse(History, 'paint');
  NoteProgramUse(History, 'paint');
  CheckText('ranking: a program used lately overtakes one used before', Joined(RankedPrograms(History, [], 10)),
    'paint,notepad');
  NoteProgramUse(History, 'files');
  CheckText('ranking: pinned programs are left out, and at most Most', Joined(RankedPrograms(History, ['paint'], 1)),
    'notepad');
  { Equal scores: the latest started first. }
  History := nil;
  NoteProgramUse(History, 'calculator');
  NoteProgramUse(History, 'terminal');
  History[0].Score := 500;
  History[1].Score := 500;
  CheckText('ranking: among equals the latest started first', Joined(RankedPrograms(History, [], 10)),
    'terminal,calculator');
  { Many other starts fade a program away. }
  History := nil;
  NoteProgramUse(History, 'once');
  for Index := 1 to 60 do
    NoteProgramUse(History, 'daily');
  Check('ranking: a program not started for long is forgotten', IndexOfProgramUse(History, 'once') < 0);
  ForgetProgramUse(History, 'daily');
  CheckNumber('ranking: Remove from this list forgets it', Length(History), 0);
  NoteProgramUse(History, 'notepad');
  NoteProgramUse(History, 'paint');
  Back := DecodeProgramUses(EncodeProgramUses(History));
  Check('ranking: the counts read back as kept', (Length(Back) = 2) and (Back[0].Command = 'paint') and
    (Back[0].Score = History[0].Score) and (Back[1].LastUse = History[1].LastUse));
end;

procedure CheckStartMenuOptions;
var
  Options: TStartMenuOptions;
  Back: TStartMenuOptions;
  Storage: TMemoryStorage;
  Store: TSettings;
begin
  Options := DefaultStartMenuOptions;
  Check('start options: the defaults (shut down, 10 programs and items, large icons)',
    (Options.Style = StartMenuModern) and (Options.PowerAction = PowerShutDown) and
    (Options.RecentProgramCount = 10) and (Options.RecentItemCount = 10) and Options.LargeIcons and
    Options.StoreRecentPrograms and Options.StoreRecentItems and Options.SortByName);
  Check('start options: Documents shown as a link, Videos and Run hidden by default',
    (Options.Places[PlaceDocuments] = DisplayLink) and (Options.Places[PlaceVideos] = DisplayHidden) and
    (Options.Places[PlaceRun] = DisplayHidden) and PlaceShown(Options, PlaceComputer) and
    not PlaceShown(Options, PlaceRecentItems));
  Check('start options: a menu asked of a link-only place shows a link; Recent Items is a menu or hidden',
    (AllowedDisplay(PlaceRun, DisplayMenu) = DisplayLink) and
    (AllowedDisplay(PlaceRecentItems, DisplayLink) = DisplayMenu));
  Check('start options: names read back', (PowerActionFromName('sleep', PowerShutDown) = PowerSleep) and
    (PowerActionFromName('nonsense', PowerRestart) = PowerRestart) and
    (PlaceDisplayFromName('MENU', DisplayLink) = DisplayMenu) and
    (StyleFromName('classic', StartMenuModern) = StartMenuClassic));
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  Back := LoadStartMenuOptions(Store);
  Check('start settings: nothing kept, the defaults', (Back.PowerAction = PowerShutDown) and
    (Back.Places[PlaceDocuments] = DisplayLink));
  Options.PowerAction := PowerSleep;
  Options.StoreRecentItems := False;
  Options.Places[PlaceDocuments] := DisplayMenu;
  Options.Places[PlaceRun] := DisplayLink;
  Options.Places[PlaceComputer] := DisplayHidden;
  Options.LargeIcons := False;
  Options.HoverOpens := False;
  Options.RecentProgramCount := 5;
  Options.RecentItemCount := 99;
  Options.Style := StartMenuClassic;
  SaveStartMenuOptions(Store, Options);
  Store.Free;
  Store := MemorySettings(Storage);
  Back := LoadStartMenuOptions(Store);
  Check('start settings: the options read back', (Back.PowerAction = PowerSleep) and not Back.StoreRecentItems and
    (Back.Places[PlaceDocuments] = DisplayMenu) and (Back.Places[PlaceRun] = DisplayLink) and
    (Back.Places[PlaceComputer] = DisplayHidden) and not Back.LargeIcons and not Back.HoverOpens and
    (Back.RecentProgramCount = 5) and (Back.Style = StartMenuClassic));
  CheckNumber('start settings: counts kept within their bounds', Back.RecentItemCount, MostRecentItems);
  Check('start settings: the recent items switch is the one libconfiguration reads',
    not RecentItemsKeptIn(Store));
  NoteOpenedIn(Store, 'notepad', '/home/user/secret.txt', '');
  CheckNumber('start settings: with recent items off nothing is kept', Length(RecentItemsIn(Store, 'notepad')), 0);
  Back.StoreRecentPrograms := False;
  NoteProgramStartedIn(Store, 'paint');
  CheckNumber('start settings: programs started are counted', Length(LoadProgramUses(Store)), 1);
  SaveStartMenuOptions(Store, Back);
  CheckNumber('start settings: turning the count off forgets it', Length(LoadProgramUses(Store)), 0);
  NoteProgramStartedIn(Store, 'paint');
  CheckNumber('start settings: and counts nothing while off', Length(LoadProgramUses(Store)), 0);
  Store.Free;
  Storage.Free;
end;

procedure CheckStartPinsAndNewPrograms;
var
  Pins: TStringArray;
  Storage: TMemoryStorage;
  Store: TSettings;
  Installed: TStringArray;
begin
  Pins := Texts(['browser', 'files']);
  PinAt(Pins, 'notepad', 1);
  CheckText('pins: pinned at a place', Joined(Pins), 'browser,notepad,files');
  PinAt(Pins, 'paint', -1);
  CheckText('pins: pinned at the end', Joined(Pins), 'browser,notepad,files,paint');
  MovePin(Pins, 3, 0);
  CheckText('pins: dragged to the top', Joined(Pins), 'paint,browser,notepad,files');
  PinAt(Pins, 'files', 0);
  CheckText('pins: pinning a pinned one moves it', Joined(Pins), 'files,paint,browser,notepad');
  Unpin(Pins, 'browser');
  CheckText('pins: unpinned', Joined(Pins), 'files,paint,notepad');
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  CheckText('pins: the defaults until kept', Joined(LoadStartPins(Store)), 'browser,files');
  SaveStartPins(Store, Pins);
  CheckText('pins: read back as kept', Joined(LoadStartPins(Store)), 'files,paint,notepad');
  SaveStartPins(Store, nil);
  CheckNumber('pins: none kept stays none', Length(LoadStartPins(Store)), 0);
  Installed := Texts(['notepad', 'paint']);
  CheckNumber('new programs: none the first time', Length(NewProgramsIn(Store, Installed)), 0);
  Installed := Texts(['notepad', 'paint', 'doom']);
  CheckText('new programs: one installed since is new', Joined(NewProgramsIn(Store, Installed)), 'doom');
  NoteProgramStartedIn(Store, 'doom');
  CheckNumber('new programs: no longer new once started', Length(NewProgramsIn(Store, Installed)), 0);
  CheckText('new programs: the plain difference', Joined(NewlyInstalled(Texts(['a', 'b', 'c']), Texts(['b']))),
    'a,c');
  ForgetProgramIn(Store, 'notepad');
  Check('removed programs: kept, so a default does not fill the list with it',
    ContainsText(LoadRemovedPrograms(Store), 'notepad'));
  NoteProgramStartedIn(Store, 'notepad');
  Check('removed programs: started again, it is counted again',
    not ContainsText(LoadRemovedPrograms(Store), 'notepad'));
  Store.Free;
  Storage.Free;
end;

function TreeProgram(const Command, Caption, Folder: string; Order: LongInt; IsNew: Boolean): TTreeProgram;
begin
  Result.Command := Command;
  Result.Caption := Caption;
  Result.Folder := Folder;
  Result.FolderOrder := Order;
  Result.IsNew := IsNew;
end;

function RowCaptions(const Rows: TTreeRows): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Rows) do
  begin
    if Index > 0 then
      Result := Result + ',';
    if Rows[Index].Kind = TreeFolder then
      Result := Result + '[' + Rows[Index].Caption + ']'
    else
      Result := Result + Rows[Index].Caption;
  end;
end;

procedure CheckProgramTree;
var
  Programs: TTreePrograms;
  Rows: TTreeRows;
  Expanded: TStringArray;
begin
  Programs := nil;
  Insert(TreeProgram('notepad', 'Notepad', 'Accessories', 0, False), Programs, Length(Programs));
  Insert(TreeProgram('calculator', 'Calculator', 'Accessories', 0, False), Programs, Length(Programs));
  Insert(TreeProgram('paint', 'Paint', 'Graphics', 2, False), Programs, Length(Programs));
  Insert(TreeProgram('doom', 'Doom', 'Games', 1, True), Programs, Length(Programs));
  Expanded := nil;
  Rows := BuildProgramTree(Programs, Expanded, True);
  CheckText('all programs: the folders closed, by name', RowCaptions(Rows), '[Accessories],[Games],[Graphics]');
  Check('all programs: a folder holding a new program is highlighted', Rows[1].Highlighted and
    not Rows[0].Highlighted);
  ToggleFolder(Expanded, 'Accessories');
  Rows := BuildProgramTree(Programs, Expanded, True);
  CheckText('all programs: an open folder lists its programs by name, inline', RowCaptions(Rows),
    '[Accessories],Calculator,Notepad,[Games],[Graphics]');
  Check('all programs: programs one step in, the folder marked open', (Rows[1].Depth = 1) and Rows[0].Expanded and
    (Rows[1].Command = 'calculator'));
  Rows := BuildProgramTree(Programs, Expanded, False);
  CheckText('all programs: unsorted, the categories'' order and the programs as given', RowCaptions(Rows),
    '[Accessories],Notepad,Calculator,[Games],[Graphics]');
  ToggleFolder(Expanded, 'Accessories');
  CheckNumber('all programs: a second click closes the folder', Length(Expanded), 0);
  Check('all programs: highlighted while a program is new', AnyNewProgram(Programs));
end;

function Candidate(Group: TSearchGroup; const Caption, Keywords: string; Weight: LongInt): TSearchCandidate;
begin
  Result := Default(TSearchCandidate);
  Result.Group := Group;
  Result.Caption := Caption;
  Result.Target := LowerCase(Caption);
  Result.Keywords := Keywords;
  Result.Weight := Weight;
end;

function ResultCaptions(const Results: TSearchResults): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Results) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + Results[Index].Candidate.Caption;
  end;
end;

procedure CheckStartSearch;
var
  Candidates: TSearchCandidates;
  Results: TSearchResults;
begin
  CheckNumber('search: the caption starting with it scores highest', MatchScore('note', 'Notepad', ''),
    ScoreCaptionStarts);
  CheckNumber('search: a later word of the caption', MatchScore('view', 'Image Viewer', ''), ScoreWordStarts);
  CheckNumber('search: every word starting a word', MatchScore('pla med', 'Media Player', ''), ScoreAllWordsStart);
  CheckNumber('search: inside a word', MatchScore('pad', 'Notepad', ''), ScoreInside);
  CheckNumber('search: the keywords alone', MatchScore('editor', 'Notepad', 'text editor'), ScoreKeywords);
  CheckNumber('search: no match', MatchScore('zzz', 'Notepad', 'text'), 0);
  CheckNumber('search: case is ignored', MatchScore('NOTE', 'notepad', ''), ScoreCaptionStarts);
  Check('search: files grouped by extension', (GroupOfFileName('report.PDF') = GroupDocuments) and
    (GroupOfFileName('cat.png') = GroupPictures) and (GroupOfFileName('song.ogg') = GroupMusic) and
    (GroupOfFileName('clip.webm') = GroupVideos) and (GroupOfFileName('archive.zip') = GroupFiles) and
    (GroupOfFileName('README') = GroupFiles));
  Candidates := nil;
  Insert(Candidate(GroupMusic, 'paint it black.ogg', '', 0), Candidates, Length(Candidates));
  Insert(Candidate(GroupPrograms, 'Paint', 'draw pictures', 1), Candidates, Length(Candidates));
  Insert(Candidate(GroupDocuments, 'painting notes.txt', '', 0), Candidates, Length(Candidates));
  Insert(Candidate(GroupControlPanel, 'Desktop background', 'wallpaper paint picture', 0), Candidates,
    Length(Candidates));
  Insert(Candidate(GroupPrograms, 'Calculator', 'math', 9), Candidates, Length(Candidates));
  Insert(Candidate(GroupPictures, 'paint1.png', '', 0), Candidates, Length(Candidates));
  Insert(Candidate(GroupPictures, 'paint2.png', '', 0), Candidates, Length(Candidates));
  Insert(Candidate(GroupPictures, 'paint3.png', '', 0), Candidates, Length(Candidates));
  Results := SearchCandidates(Candidates, 'paint', 2, 10);
  CheckText('search: grouped in order, at most PerGroup in each', ResultCaptions(Results),
    'Paint,Desktop background,painting notes.txt,paint1.png,paint2.png,paint it black.ogg');
  CheckNumber('search: the top hit is the first program', TopHitIndex(Results), 0);
  CheckNumber('search: counted by group', CountInGroup(Results, GroupPictures), 2);
  Results := SearchCandidates(Candidates, 'paint', 5, 3);
  CheckNumber('search: at most Total in all', Length(Results), 3);
  Candidates := nil;
  Insert(Candidate(GroupPrograms, 'Terminal', '', 1), Candidates, Length(Candidates));
  Insert(Candidate(GroupPrograms, 'Task Manager', '', 7), Candidates, Length(Candidates));
  Results := SearchCandidates(Candidates, 't', 5, 10);
  CheckText('search: equal scores, the program used more first', ResultCaptions(Results), 'Task Manager,Terminal');
  Results := SearchCandidates(Candidates, 'qq', 5, 10);
  CheckNumber('search: nothing found, no top hit', TopHitIndex(Results), -1);
end;

procedure CheckRecentItemStorage;
var
  Storage: TMemoryStorage;
  Store: TSettings;
  Entries: TRecentEntries;
  Documents: TRecentDocuments;
begin
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  NoteOpenedIn(Store, 'pdfviewer', '/home/user/a.pdf', '');
  NoteOpenedIn(Store, 'notepad', '/home/user/b.txt', '');
  NoteOpenedIn(Store, 'pdfviewer', '/home/user/c.pdf', 'C report');
  NoteOpenedIn(Store, 'pdfviewer', '/home/user/a.pdf', '');
  ChangePinnedIn(Store, 'pdfviewer', ProgramMenuItem('/home/user/c.pdf', 'C report'), True);
  Entries := BuildRecentItemList(PinnedItemsIn(Store, 'pdfviewer'), RecentItemsIn(Store, 'pdfviewer'), 10);
  Check('recent items: the pinned first, then the recent not pinned',
    (Length(Entries) = 2) and (Entries[0].Kind = RecentEntryPinned) and
    (Entries[0].Item.Target = '/home/user/c.pdf') and (Entries[1].Item.Target = '/home/user/a.pdf'));
  Entries := BuildRecentItemList(nil, RecentItemsIn(Store, 'pdfviewer'), 1);
  CheckNumber('recent items: at most the number set', CountRecentEntries(Entries, RecentEntryRecent), 1);
  Documents := RecentDocumentsIn(Store);
  Check('recent items: everything opened, the latest first, with its program', (Length(Documents) = 3) and
    (Documents[0].Item.Target = '/home/user/a.pdf') and (Documents[0].ProgramName = 'pdfviewer') and
    (Documents[2].ProgramName = 'notepad'));
  ForgetItemIn(Store, 'pdfviewer', '/home/user/a.pdf');
  Check('recent items: Remove from this list takes it off every list',
    (IndexOfTarget(RecentItemsIn(Store, 'pdfviewer'), '/home/user/a.pdf') < 0) and
    (Length(RecentDocumentsIn(Store)) = 2));
  Store.Free;
  Store := MemorySettings(Storage);
  CheckNumber('recent items: kept in the settings', Length(RecentDocumentsIn(Store)), 2);
  Store.Free;
  Storage.Free;
end;

end.
