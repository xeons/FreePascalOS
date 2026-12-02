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
  The rows of a program's menu on the taskbar (Desktop.ProgramMenu), as
  plain values (checked on the host, tools/ShellTest).

  From the top: the items the user pinned, the ones opened most often
  (more than once), the ones opened lately (each item once, in the first
  list it is in), the program's tasks, then the program itself (start
  it anew), Pin this program or Unpin this program, and Close window or
  Close all windows when it has any. Each list has a heading; the lists
  with nothing in them are left out.
}
unit Desktop.ProgramMenuRows;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.ProgramMenuLists;

const
  MostFrequentShown = 5;
  MostRecentShown = 8;

type
  TMenuRowKind = (RowHeading, RowPinnedItem, RowFrequentItem, RowRecentItem, RowTask, RowSeparator, RowStartProgram,
    RowPinProgram, RowUnpinProgram, RowCloseWindows);

  TMenuRow = record
    Kind: TMenuRowKind;
    Text: string;
    { Items: what opens; tasks: the arguments. }
    Target: string;
    { A name of the icon theme ('' for none). }
    IconName: string;
  end;
  TMenuRows = array of TMenuRow;

{ The rows for a program shown as Caption, its program's picture
  ProgramIcon, Pinned on the taskbar or not, with WindowCount windows. }
function BuildMenuRows(const Caption, ProgramIcon: string; Pinned: Boolean; WindowCount: LongInt;
  const PinnedItems, FrequentItems, RecentItems: TProgramMenuItems; const Tasks: TProgramTasks): TMenuRows;
{ The icon an item is shown with: a page, a folder or a document. }
function ItemIconName(const Target: string): string;
function IsItemRow(Kind: TMenuRowKind): Boolean;

implementation

function IsItemRow(Kind: TMenuRowKind): Boolean;
begin
  Result := Kind in [RowPinnedItem, RowFrequentItem, RowRecentItem];
end;

function ItemIconName(const Target: string): string;
begin
  if (Pos('://', Target) > 0) then
    Result := 'internet'
  else if (Target <> '') and (Target[Length(Target)] = '/') or DirectoryExists(Target) then
    Result := 'folder'
  else
    Result := 'file-document';
end;

procedure AddRow(var Rows: TMenuRows; Kind: TMenuRowKind; const Text, Target, IconName: string);
var
  Row: TMenuRow;
begin
  Row.Kind := Kind;
  Row.Text := Text;
  Row.Target := Target;
  Row.IconName := IconName;
  Insert(Row, Rows, Length(Rows));
end;

procedure AddItems(var Rows: TMenuRows; const Heading: string; Kind: TMenuRowKind; const Items: TProgramMenuItems);
var
  Index: LongInt;
begin
  if Length(Items) = 0 then
    Exit;
  AddRow(Rows, RowHeading, Heading, '', '');
  for Index := 0 to High(Items) do
    AddRow(Rows, Kind, ShownTitle(Items[Index]), Items[Index].Target, ItemIconName(Items[Index].Target));
end;

function BuildMenuRows(const Caption, ProgramIcon: string; Pinned: Boolean; WindowCount: LongInt;
  const PinnedItems, FrequentItems, RecentItems: TProgramMenuItems; const Tasks: TProgramTasks): TMenuRows;
var
  Frequent: TProgramMenuItems;
  Recent: TProgramMenuItems;
  Shown: TProgramMenuItems;
  Index: LongInt;
begin
  Result := nil;
  AddItems(Result, 'Pinned', RowPinnedItem, PinnedItems);
  Shown := Copy(PinnedItems);
  Frequent := nil;
  for Index := 0 to High(FrequentItems) do
    if (FrequentItems[Index].Count > 1) and (Length(Frequent) < MostFrequentShown) and
       (IndexOfTarget(Shown, FrequentItems[Index].Target) < 0) then
      Insert(FrequentItems[Index], Frequent, Length(Frequent));
  AddItems(Result, 'Frequent', RowFrequentItem, Frequent);
  for Index := 0 to High(Frequent) do
    Insert(Frequent[Index], Shown, Length(Shown));
  Recent := WithoutTargets(RecentItems, Shown);
  if Length(Recent) > MostRecentShown then
    SetLength(Recent, MostRecentShown);
  AddItems(Result, 'Recent', RowRecentItem, Recent);
  if Length(Tasks) > 0 then
  begin
    AddRow(Result, RowHeading, 'Tasks', '', '');
    for Index := 0 to High(Tasks) do
      AddRow(Result, RowTask, Tasks[Index].Title, Tasks[Index].Arguments, Tasks[Index].IconName);
  end;
  if Length(Result) > 0 then
    AddRow(Result, RowSeparator, '', '', '');
  AddRow(Result, RowStartProgram, Caption, '', ProgramIcon);
  if Pinned then
    AddRow(Result, RowUnpinProgram, 'Unpin this program from the taskbar', '', 'action-unpin')
  else
    AddRow(Result, RowPinProgram, 'Pin this program to the taskbar', '', 'action-pin');
  if WindowCount = 1 then
    AddRow(Result, RowCloseWindows, 'Close window', '', 'action-close')
  else if WindowCount > 1 then
    AddRow(Result, RowCloseWindows, 'Close all windows', '', 'action-close');
end;

end.
