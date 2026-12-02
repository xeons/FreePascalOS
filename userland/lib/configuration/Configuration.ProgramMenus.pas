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

  each a list of lines (Configuration.ProgramMenuLists). A program
  calls NoteOpened when it opens a document (the file manager a folder,
  the browser a page), and SetProgramTasks once, at start; the shell
  pins, unpins and forgets items. Program names that are not settings
  names are ignored.
}
unit Configuration.ProgramMenus;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.ProgramMenuLists;

const
  ProgramMenusGroup = 'ProgramMenus';
  MostRecent = 15;
  MostFrequent = 15;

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

implementation

uses
  Configuration.Settings,
  Configuration.Names,
  Configuration.Locations;

function CurrentProgramName: string;
begin
  Result := ExtractFileName(ParamStr(0));
end;

function ListPath(const ProgramName, List: string): string;
begin
  Result := ProgramMenusGroup + SettingsPathSeparator + ProgramName + SettingsPathSeparator + List;
end;

function ReadLines(const ProgramName, List: string): TStringArray;
var
  Store: TSettings;
begin
  Result := nil;
  if not IsSettingsName(ProgramName) then
    Exit;
  Store := OpenSettings;
  try
    Result := Store.ReadList(ListPath(ProgramName, List), nil);
  finally
    Store.Free;
  end;
end;

procedure WriteLines(Store: TSettings; const ProgramName, List: string; const Lines: TStringArray);
begin
  Store.WriteList(ListPath(ProgramName, List), Lines);
end;

procedure NoteOpened(const ProgramName, Target, Title: string);
var
  Store: TSettings;
  Item: TProgramMenuItem;
  Recent: TProgramMenuItems;
  Frequent: TProgramMenuItems;
begin
  if not IsSettingsName(ProgramName) or (Target = '') then
    Exit;
  Item := ProgramMenuItem(Target, Title);
  Store := OpenSettings;
  try
    Recent := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, 'Recent'), nil));
    Frequent := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, 'Frequent'), nil));
    PutFirst(Recent, Item, MostRecent);
    CountOpened(Frequent, Item, MostFrequent);
    WriteLines(Store, ProgramName, 'Recent', EncodeMenuItems(Recent));
    WriteLines(Store, ProgramName, 'Frequent', EncodeMenuItems(Frequent));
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
  Lines: TStringArray;
  Old: TStringArray;
  Index: LongInt;
  Same: Boolean;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Lines := EncodeTasks(Tasks);
  Store := OpenSettings;
  try
    { Written only when they change: every start sets them. }
    Old := Store.ReadList(ListPath(ProgramName, 'Tasks'), nil);
    Same := Length(Old) = Length(Lines);
    for Index := 0 to High(Lines) do
      if Same and (Old[Index] <> Lines[Index]) then
        Same := False;
    if not Same then
      WriteLines(Store, ProgramName, 'Tasks', Lines);
  finally
    Store.Free;
  end;
end;

procedure SetProgramTasksHere(const Tasks: TProgramTasks);
begin
  SetProgramTasks(CurrentProgramName, Tasks);
end;

function RecentItems(const ProgramName: string): TProgramMenuItems;
begin
  Result := DecodeMenuItems(ReadLines(ProgramName, 'Recent'));
end;

function FrequentItems(const ProgramName: string): TProgramMenuItems;
begin
  Result := DecodeMenuItems(ReadLines(ProgramName, 'Frequent'));
end;

function PinnedItems(const ProgramName: string): TProgramMenuItems;
begin
  Result := DecodeMenuItems(ReadLines(ProgramName, 'Pinned'));
end;

function ProgramTasks(const ProgramName: string): TProgramTasks;
begin
  Result := DecodeTasks(ReadLines(ProgramName, 'Tasks'));
end;

procedure ChangePinned(const ProgramName: string; const Item: TProgramMenuItem; Pin: Boolean);
var
  Store: TSettings;
  Pinned: TProgramMenuItems;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Store := OpenSettings;
  try
    Pinned := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, 'Pinned'), nil));
    if Pin then
      AddOnce(Pinned, Item)
    else
      RemoveTarget(Pinned, Item.Target);
    WriteLines(Store, ProgramName, 'Pinned', EncodeMenuItems(Pinned));
  finally
    Store.Free;
  end;
end;

procedure PinItem(const ProgramName: string; const Item: TProgramMenuItem);
begin
  ChangePinned(ProgramName, Item, True);
end;

procedure UnpinItem(const ProgramName, Target: string);
begin
  ChangePinned(ProgramName, ProgramMenuItem(Target, ''), False);
end;

procedure ForgetItem(const ProgramName, Target: string);
var
  Store: TSettings;
  Items: TProgramMenuItems;
begin
  if not IsSettingsName(ProgramName) then
    Exit;
  Store := OpenSettings;
  try
    Items := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, 'Recent'), nil));
    RemoveTarget(Items, Target);
    WriteLines(Store, ProgramName, 'Recent', EncodeMenuItems(Items));
    Items := DecodeMenuItems(Store.ReadList(ListPath(ProgramName, 'Frequent'), nil));
    RemoveTarget(Items, Target);
    WriteLines(Store, ProgramName, 'Frequent', EncodeMenuItems(Items));
  finally
    Store.Free;
  end;
end;

end.
