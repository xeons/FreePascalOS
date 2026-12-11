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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Where a program's menu on the taskbar keeps its lists, in a settings
  store (the user's: Configuration.ProgramMenus opens it; a test's in
  memory): group ProgramMenus, a section for each program named by its
  executable, the lists Recent, Frequent, Pinned and Tasks
  (Configuration.ProgramMenuLists). Program names that are not settings
  names are ignored.

  Everything opened lately, whatever opened it, is also kept in one list
  (RecentDocuments/Items, at most MostRecentDocuments: the Start menu's
  Recent Items). Nothing is kept while the user has turned the keeping
  of recent items off (StartMenu/StoreRecentItems = false, the Start
  menu's privacy setting).
}
unit Configuration.ProgramMenuStore;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.Settings,
  Configuration.ProgramMenuLists;

const
  ProgramMenusGroup = 'ProgramMenus';
  MostRecent = 15;
  MostFrequent = 15;
  MostRecentDocuments = 30;
  { The Start menu's privacy setting: whether recent items are kept. }
  StoreRecentItemsPath = 'StartMenu/StoreRecentItems';
  RecentDocumentsPath = 'RecentDocuments/Items';

{ Whether recent items are kept at all (the user may turn it off). }
function RecentItemsKeptIn(Store: TSettings): Boolean;
{ Everything opened lately, the latest first. }
function RecentDocumentsIn(Store: TSettings): TRecentDocuments;

{ Target was opened by ProgramName (first in Recent, counted in Frequent). }
procedure NoteOpenedIn(Store: TSettings; const ProgramName, Target, Title: string);
{ The tasks ProgramName offers (written only when they change). }
procedure SetProgramTasksIn(Store: TSettings; const ProgramName: string; const Tasks: TProgramTasks);
function RecentItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
function FrequentItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
function PinnedItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
function ProgramTasksIn(Store: TSettings; const ProgramName: string): TProgramTasks;
procedure ChangePinnedIn(Store: TSettings; const ProgramName: string; const Item: TProgramMenuItem; Pin: Boolean);
{ Target off ProgramName's recent and frequent lists. }
procedure ForgetItemIn(Store: TSettings; const ProgramName, Target: string);

implementation

uses
  Configuration.Names;

function ListPath(const ProgramName, List: string): string;
begin
  Result := ProgramMenusGroup + SettingsPathSeparator + ProgramName + SettingsPathSeparator + List;
end;

function ReadItems(Store: TSettings; const ProgramName, List: string): TProgramMenuItems;
begin
  Result := nil;
  if IsSettingsName(ProgramName) then
    Result := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, List), nil));
end;

procedure WriteItems(Store: TSettings; const ProgramName, List: string; const Items: TProgramMenuItems);
begin
  Store.WriteList(ListPath(ProgramName, List), EncodeMenuItems(Items));
end;

function RecentItemsKeptIn(Store: TSettings): Boolean;
begin
  Result := Store.ReadBoolean(StoreRecentItemsPath, True);
end;

function RecentDocumentsIn(Store: TSettings): TRecentDocuments;
begin
  Result := DecodeRecentDocuments(Store.ReadList(RecentDocumentsPath, nil));
end;

procedure NoteOpenedIn(Store: TSettings; const ProgramName, Target, Title: string);
var
  Item: TProgramMenuItem;
  Recent: TProgramMenuItems;
  Frequent: TProgramMenuItems;
  Documents: TRecentDocuments;
begin
  if not IsSettingsName(ProgramName) or (Target = '') or not RecentItemsKeptIn(Store) then
    Exit;
  Item := ProgramMenuItem(Target, Title);
  Documents := RecentDocumentsIn(Store);
  PutDocumentFirst(Documents, ProgramName, Item, MostRecentDocuments);
  Store.WriteList(RecentDocumentsPath, EncodeRecentDocuments(Documents));
  Recent := ReadItems(Store, ProgramName, 'Recent');
  Frequent := ReadItems(Store, ProgramName, 'Frequent');
  PutFirst(Recent, Item, MostRecent);
  CountOpened(Frequent, Item, MostFrequent);
  WriteItems(Store, ProgramName, 'Recent', Recent);
  WriteItems(Store, ProgramName, 'Frequent', Frequent);
end;

procedure SetProgramTasksIn(Store: TSettings; const ProgramName: string; const Tasks: TProgramTasks);
var
  Lines: TStringArray;
  Old: TStringArray;
  Index: LongInt;
  Same: Boolean;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Lines := EncodeTasks(Tasks);
  { Written only when they change: every start sets them. }
  Old := Store.ReadList(ListPath(ProgramName, 'Tasks'), nil);
  Same := Length(Old) = Length(Lines);
  for Index := 0 to High(Lines) do
    if Same and (Old[Index] <> Lines[Index]) then
      Same := False;
  if not Same then
    Store.WriteList(ListPath(ProgramName, 'Tasks'), Lines);
end;

function RecentItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
begin
  Result := ReadItems(Store, ProgramName, 'Recent');
end;

function FrequentItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
begin
  Result := ReadItems(Store, ProgramName, 'Frequent');
end;

function PinnedItemsIn(Store: TSettings; const ProgramName: string): TProgramMenuItems;
begin
  Result := ReadItems(Store, ProgramName, 'Pinned');
end;

function ProgramTasksIn(Store: TSettings; const ProgramName: string): TProgramTasks;
begin
  Result := nil;
  if IsSettingsName(ProgramName) then
    Result := DecodeTasks(Store.ReadList(ListPath(ProgramName, 'Tasks'), nil));
end;

procedure ChangePinnedIn(Store: TSettings; const ProgramName: string; const Item: TProgramMenuItem; Pin: Boolean);
var
  Pinned: TProgramMenuItems;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Pinned := ReadItems(Store, ProgramName, 'Pinned');
  if Pin then
    AddOnce(Pinned, Item)
  else
    RemoveTarget(Pinned, Item.Target);
  WriteItems(Store, ProgramName, 'Pinned', Pinned);
end;

procedure ForgetItemIn(Store: TSettings; const ProgramName, Target: string);
var
  Items: TProgramMenuItems;
  Documents: TRecentDocuments;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Items := ReadItems(Store, ProgramName, 'Recent');
  RemoveTarget(Items, Target);
  WriteItems(Store, ProgramName, 'Recent', Items);
  Items := ReadItems(Store, ProgramName, 'Frequent');
  RemoveTarget(Items, Target);
  WriteItems(Store, ProgramName, 'Frequent', Items);
  Documents := RecentDocumentsIn(Store);
  RemoveDocument(Documents, Target);
  Store.WriteList(RecentDocumentsPath, EncodeRecentDocuments(Documents));
end;

end.
