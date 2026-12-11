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
  The Start menu's search: the candidates - the programs (by name,
  description and keywords, weighted by how often they are started),
  the Control Panel's pages and the taskbar and Start menu's
  properties, the documents opened lately and the user's files
  (Desktop.StartFileIndex) - matched and grouped by
  Desktop.StartSearchModel. The options say whether programs and the
  Control Panel are searched, and whether files are.
}
unit Desktop.StartSearch;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.StartMenuOptions,
  Desktop.StartSearchModel;

const
  { What the taskbar and Start menu's properties are opened by. }
  PropertiesTarget = 'shell'#9'properties';

{ What the search box finds for Query, at most PerGroup in each group
  and Total in all. }
function SearchStartMenu(const Query: string; const Options: TStartMenuOptions; PerGroup,
  Total: LongInt): TSearchResults;

implementation

uses
  SysUtils,
  Configuration.ProgramInfo,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenus,
  Desktop.Programs,
  Desktop.ProgramUsage,
  Desktop.SettingPages,
  Desktop.StartMenuSettings,
  Desktop.StartFileIndex,
  Desktop.StartTargets;

procedure AddCandidate(var Candidates: TSearchCandidates; Group: TSearchGroup; const Caption, Target, Keywords,
  IconName: string; Weight: LongInt);
var
  Candidate: TSearchCandidate;
begin
  Candidate.Group := Group;
  Candidate.Caption := Caption;
  Candidate.Target := Target;
  Candidate.Keywords := Keywords;
  Candidate.Weight := Weight;
  Candidate.IconName := IconName;
  Insert(Candidate, Candidates, Length(Candidates));
end;

procedure AddPrograms(var Candidates: TSearchCandidates);
var
  History: TProgramUses;
  Index: LongInt;
  Use: LongInt;
  Weight: LongInt;
  Info: TDesktopProgram;
begin
  History := ReadProgramUses;
  for Index := 0 to DesktopProgramCount - 1 do
  begin
    Info := DesktopPrograms[Index];
    Use := IndexOfProgramUse(History, Info.Command);
    Weight := 0;
    if Use >= 0 then
      Weight := History[Use].Score;
    AddCandidate(Candidates, GroupPrograms, Info.Caption, ProgramTarget(Info.Command), Info.Description + ' ' +
      Info.Command + ' ' + ProgramCategoryNames[Info.Category], Info.IconName, Weight);
  end;
end;

procedure AddSettings(var Candidates: TSearchCandidates);
var
  Index: LongInt;
begin
  for Index := 0 to High(SettingPages) do
    AddCandidate(Candidates, GroupControlPanel, SettingPages[Index].Caption,
      SettingTarget(SettingPages[Index].PageName), SettingPages[Index].Keywords + ' settings',
      SettingPages[Index].IconName, 0);
  AddCandidate(Candidates, GroupControlPanel, 'Taskbar and Start menu', PropertiesTarget,
    'start menu power button pinned programs recent items notification area properties', 'app-settings', 0);
end;

procedure AddRecentDocuments(var Candidates: TSearchCandidates);
var
  Documents: TRecentDocuments;
  Index: LongInt;
begin
  Documents := RecentDocuments;
  for Index := 0 to High(Documents) do
    AddCandidate(Candidates, GroupOfFileName(Documents[Index].Item.Target), ShownTitle(Documents[Index].Item),
      DocumentTarget(Documents[Index].ProgramName, Documents[Index].Item.Target), Documents[Index].Item.Target,
      FileIconName(Documents[Index].Item.Target, False), Length(Documents) - Index);
end;

{ The user's files whose names match (those not matching are not made
  candidates at all: there may be thousands). }
procedure AddFiles(var Candidates: TSearchCandidates; const Query: string);
var
  Files: TIndexedFiles;
  Index: LongInt;
  Group: TSearchGroup;
  Target: string;
begin
  Files := IndexedFiles;
  for Index := 0 to High(Files) do
  begin
    if MatchScore(Query, Files[Index].Name, '') = 0 then
      Continue;
    if Files[Index].IsFolder then
    begin
      Group := GroupFiles;
      Target := FolderTarget(Files[Index].Path);
    end
    else
    begin
      Group := GroupOfFileName(Files[Index].Name);
      Target := FileTarget(Files[Index].Path);
    end;
    AddCandidate(Candidates, Group, Files[Index].Name, Target, '', FileIconName(Files[Index].Path,
      Files[Index].IsFolder), 0);
  end;
end;

{ What a candidate opens, for telling repeats apart: a recent document
  and the same file found among the files are one. }
function OpenedThing(const Target: string): string;
begin
  if (Pos('document'#9, Target) = 1) or (Pos('file'#9, Target) = 1) then
    Result := 'file'#9 + Copy(Target, LastDelimiter(#9, Target) + 1, MaxInt)
  else
    Result := Target;
end;

{ Candidates without a second of the same thing (the first is kept: the
  recent document, which opens with the program that opened it). }
function WithoutRepeats(const Candidates: TSearchCandidates): TSearchCandidates;
var
  Index: LongInt;
  Seen: array of string;
  Thing: string;
  Other: LongInt;
  Repeated: Boolean;
begin
  Result := nil;
  Seen := nil;
  for Index := 0 to High(Candidates) do
  begin
    Thing := OpenedThing(Candidates[Index].Target);
    Repeated := False;
    for Other := 0 to High(Seen) do
      if Seen[Other] = Thing then
      begin
        Repeated := True;
        Break;
      end;
    if Repeated then
      Continue;
    Insert(Thing, Seen, Length(Seen));
    Insert(Candidates[Index], Result, Length(Result));
  end;
end;

function SearchStartMenu(const Query: string; const Options: TStartMenuOptions; PerGroup,
  Total: LongInt): TSearchResults;
var
  Candidates: TSearchCandidates;
begin
  Candidates := nil;
  if Trim(Query) = '' then
    Exit(nil);
  if Options.SearchPrograms then
  begin
    AddPrograms(Candidates);
    AddSettings(Candidates);
  end;
  if Options.SearchFiles then
  begin
    if Options.StoreRecentItems then
      AddRecentDocuments(Candidates);
    AddFiles(Candidates, Query);
  end;
  Result := SearchCandidates(WithoutRepeats(Candidates), Query, PerGroup, Total);
end;

end.
