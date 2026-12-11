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
  A program's menu on the taskbar (a right click on its button): the
  documents and places it opened lately and most often, the ones the
  user pinned there, and the tasks the program offers (New window, New
  tab...). Programs say what they open and offer here; the desktop reads
  it when the menu opens.

  It is kept in the user's settings, group ProgramMenus, a section for
  each program named by its executable (the name it runs as, notepad):

    ProgramMenus/notepad/Recent    the latest first, at most MostRecent
    ProgramMenus/notepad/Frequent  counted, most opened first
    ProgramMenus/notepad/Pinned    the user's, in their order
    ProgramMenus/notepad/Tasks     the program's

  each a list of lines (Configuration.ProgramMenuLists; the store:
  Configuration.ProgramMenuStore). A program calls NoteOpened when it
  opens a document (the file manager a folder, the browser a page), and
  SetProgramTasks once, at start; the shell pins, unpins and forgets
  items. NoteOpenedHere is all a program needs to report a document:
  it then appears in its button's menu on the taskbar and in its
  recent item list in the Start menu. Program names that are not settings names are ignored.
}
unit Configuration.ProgramMenus;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenuStore;

{ The name this program is known by: its executable's. }
function CurrentProgramName: string;

{ Target (a path, an address) was opened by ProgramName, shown as
  Title ('' for its last part). }
procedure NoteOpened(const ProgramName, Target, Title: string);
{ The same for this program. }
procedure NoteOpenedHere(const Target, Title: string);
{ The tasks ProgramName offers, replacing those it offered before. }
procedure SetProgramTasks(const ProgramName: string; const Tasks: TProgramTasks);
procedure SetProgramTasksHere(const Tasks: TProgramTasks);

function RecentItems(const ProgramName: string): TProgramMenuItems;
function FrequentItems(const ProgramName: string): TProgramMenuItems;
function PinnedItems(const ProgramName: string): TProgramMenuItems;
function ProgramTasks(const ProgramName: string): TProgramTasks;

procedure PinItem(const ProgramName: string; const Item: TProgramMenuItem);
procedure UnpinItem(const ProgramName, Target: string);
{ Takes Target off the recent and frequent lists. }
procedure ForgetItem(const ProgramName, Target: string);
{ Everything opened lately by any program, the latest first (the Start
  menu's Recent Items). }
function RecentDocuments: TRecentDocuments;

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

function CurrentProgramName: string;
begin
  Result := ExtractFileName(ParamStr(0));
end;

procedure NoteOpened(const ProgramName, Target, Title: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    NoteOpenedIn(Store, ProgramName, Target, Title);
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

procedure NoteOpenedHere(const Target, Title: string);
begin
  NoteOpened(CurrentProgramName, Target, Title);
end;

procedure SetProgramTasks(const ProgramName: string; const Tasks: TProgramTasks);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    SetProgramTasksIn(Store, ProgramName, Tasks);
  finally
    Store.Free;
  end;
end;

procedure SetProgramTasksHere(const Tasks: TProgramTasks);
begin
  SetProgramTasks(CurrentProgramName, Tasks);
end;

function RecentItems(const ProgramName: string): TProgramMenuItems;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := RecentItemsIn(Store, ProgramName);
  finally
    Store.Free;
  end;
end;

function FrequentItems(const ProgramName: string): TProgramMenuItems;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := FrequentItemsIn(Store, ProgramName);
  finally
    Store.Free;
  end;
end;

function PinnedItems(const ProgramName: string): TProgramMenuItems;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := PinnedItemsIn(Store, ProgramName);
  finally
    Store.Free;
  end;
end;

function ProgramTasks(const ProgramName: string): TProgramTasks;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := ProgramTasksIn(Store, ProgramName);
  finally
    Store.Free;
  end;
end;

procedure PinItem(const ProgramName: string; const Item: TProgramMenuItem);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    ChangePinnedIn(Store, ProgramName, Item, True);
  finally
    Store.Free;
  end;
end;

procedure UnpinItem(const ProgramName, Target: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    ChangePinnedIn(Store, ProgramName, ProgramMenuItem(Target, ''), False);
  finally
    Store.Free;
  end;
end;

function RecentDocuments: TRecentDocuments;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := RecentDocumentsIn(Store);
  finally
    Store.Free;
  end;
end;

procedure ForgetItem(const ProgramName, Target: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    ForgetItemIn(Store, ProgramName, Target);
  finally
    Store.Free;
  end;
end;

end.
