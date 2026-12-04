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
  What stands on the desktop: the system's icons (the computer, the
  user's files, the network, the recycle bin and the Control Panel, each
  shown or not as the user chose), the files and folders of the user's
  Desktop folder, and the installed programs (Desktop.Programs) as
  shortcuts.

  Each item has a key that stays the same while it exists (system:NAME,
  file:NAME, program:COMMAND), under which its place on the desktop is
  kept, and what its tooltip, the Sort by orders and its menu need. The
  order (SortDesktopItems): the system's icons first in their own order,
  then folders, then the rest, each by the chosen key (names in natural
  order, "2" before "10"; ties by name).

  Plain logic, checked on the host (make shell-test).
}
unit Desktop.DesktopItems;

{$mode objfpc}
{$H+}

interface

type
  TDesktopItemKind = (DesktopItemComputer, DesktopItemHome, DesktopItemNetwork, DesktopItemTrash,
    DesktopItemControlPanel, DesktopItemProgram, DesktopItemFolder, DesktopItemFile);
  TSystemIcon = DesktopItemComputer..DesktopItemControlPanel;
  TSystemIcons = set of TSystemIcon;

  TDesktopSortKey = (SortByName, SortBySize, SortByType, SortByDate);

  TDesktopItem = record
    Kind: TDesktopItemKind;
    Key: string;
    Caption: string;
    { A file's or folder's full path; a program's executable. }
    Path: string;
    { Desktop.Programs' index of a program, else -1. }
    ProgramIndex: LongInt;
    { A symbolic link (a shortcut): where it points, and whether that is
      missing. }
    IsLink: Boolean;
    IsBrokenLink: Boolean;
    LinkTarget: string;
    { A file that runs (its execute bits). }
    Executable: Boolean;
    SizeInBytes: QWord;
    { Seconds since 1970 (UTC); 0: unknown. }
    ModificationTime: Int64;
    { "Folder", "Text document", "Program"... }
    TypeText: string;
    { The theme icon to draw (a stock icon's name), '' for a program's
      own picture. }
    IconName: string;
  end;
  TDesktopItems = array of TDesktopItem;

const
  SystemIconNames: array[TSystemIcon] of string = ('computer', 'home', 'network', 'trash', 'control-panel');
  SystemIconCaptions: array[TSystemIcon] of string = ('Computer', 'Home', 'Network', 'Recycle bin',
    'Control Panel');
  DefaultSystemIcons: TSystemIcons = [DesktopItemComputer, DesktopItemHome, DesktopItemTrash];
  SortKeyNames: array[TDesktopSortKey] of string = ('name', 'size', 'type', 'date');

function IsSystemItem(const Item: TDesktopItem): Boolean;
function IsFileItem(const Item: TDesktopItem): Boolean;
{ The key of a file named Name in the Desktop folder, of a program, of a
  system icon. }
function FileItemKey(const Name: string): string;
function ProgramItemKey(const Command: string): string;
function SystemItemKey(Icon: TSystemIcon): string;
function SortKeyOfName(const Name: string): TDesktopSortKey;
{ Negative if First goes before Second by Key. }
function CompareDesktopItems(const First, Second: TDesktopItem; Key: TDesktopSortKey): LongInt;
procedure SortDesktopItems(var Items: TDesktopItems; Key: TDesktopSortKey);
function IndexOfItemKey(const Items: TDesktopItems; const Key: string): LongInt;

implementation

uses
  SysUtils,
  Controls.NaturalOrder;

function IsSystemItem(const Item: TDesktopItem): Boolean;
begin
  Result := Item.Kind <= High(TSystemIcon);
end;

function IsFileItem(const Item: TDesktopItem): Boolean;
begin
  Result := Item.Kind in [DesktopItemFolder, DesktopItemFile];
end;

function FileItemKey(const Name: string): string;
begin
  Result := 'file:' + Name;
end;

function ProgramItemKey(const Command: string): string;
begin
  Result := 'program:' + Command;
end;

function SystemItemKey(Icon: TSystemIcon): string;
begin
  Result := 'system:' + SystemIconNames[Icon];
end;

function SortKeyOfName(const Name: string): TDesktopSortKey;
var
  Key: TDesktopSortKey;
begin
  for Key := Low(TDesktopSortKey) to High(TDesktopSortKey) do
    if SortKeyNames[Key] = Name then
      Exit(Key);
  Result := SortByName;
end;

{ 0 the system's icons, 1 folders, 2 the rest. }
function GroupOf(const Item: TDesktopItem): LongInt;
begin
  if IsSystemItem(Item) then
    Result := 0
  else if Item.Kind = DesktopItemFolder then
    Result := 1
  else
    Result := 2;
end;

function CompareNumbers(First, Second: Int64): LongInt;
begin
  if First < Second then
    Result := -1
  else if First > Second then
    Result := 1
  else
    Result := 0;
end;

function CompareDesktopItems(const First, Second: TDesktopItem; Key: TDesktopSortKey): LongInt;
begin
  Result := GroupOf(First) - GroupOf(Second);
  if Result <> 0 then
    Exit;
  if IsSystemItem(First) then
    Exit(Ord(First.Kind) - Ord(Second.Kind));
  case Key of
    SortBySize: Result := CompareNumbers(First.SizeInBytes, Second.SizeInBytes);
    SortByType: Result := NaturalCompare(LowerCase(First.TypeText), LowerCase(Second.TypeText));
    { The newest first, as people look for what they just put there. }
    SortByDate: Result := CompareNumbers(Second.ModificationTime, First.ModificationTime);
  else
    Result := 0;
  end;
  if Result = 0 then
    Result := NaturalCompare(LowerCase(First.Caption), LowerCase(Second.Caption));
  if Result = 0 then
    Result := NaturalCompare(First.Key, Second.Key);
end;

procedure SortDesktopItems(var Items: TDesktopItems; Key: TDesktopSortKey);
var
  Index: LongInt;
  Place: LongInt;
  Item: TDesktopItem;
begin
  { Insertion sort: a desktop holds tens of items, and it keeps equal
    ones in order. }
  for Index := 1 to High(Items) do
  begin
    Item := Items[Index];
    Place := Index - 1;
    while (Place >= 0) and (CompareDesktopItems(Items[Place], Item, Key) > 0) do
    begin
      Items[Place + 1] := Items[Place];
      Dec(Place);
    end;
    Items[Place + 1] := Item;
  end;
end;

function IndexOfItemKey(const Items: TDesktopItems; const Key: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Items) do
    if Items[Index].Key = Key then
      Exit(Index);
  Result := -1;
end;

end.
