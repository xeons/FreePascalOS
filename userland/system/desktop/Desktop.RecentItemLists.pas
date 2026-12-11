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
  A program's recent item list in the Start menu: the items pinned to
  it, then its recent ones not pinned, at most Most recent (the
  pinned ones are all shown). The lists are the program's menu's on
  the taskbar (Configuration.ProgramMenus), which programs fill.

  Plain values, checked on the host (tools/ShellTest).
}
unit Desktop.RecentItemLists;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.ProgramMenuLists;

type
  TRecentEntryKind = (RecentEntryPinned, RecentEntryRecent);

  TRecentEntry = record
    Kind: TRecentEntryKind;
    Item: TProgramMenuItem;
  end;
  TRecentEntries = array of TRecentEntry;

function BuildRecentItemList(const Pinned, Recent: TProgramMenuItems; Most: LongInt): TRecentEntries;
{ How many of Entries are of Kind. }
function CountRecentEntries(const Entries: TRecentEntries; Kind: TRecentEntryKind): LongInt;

implementation

function BuildRecentItemList(const Pinned, Recent: TProgramMenuItems; Most: LongInt): TRecentEntries;
var
  Index: LongInt;
  Entry: TRecentEntry;
  Unpinned: TProgramMenuItems;
begin
  Result := nil;
  for Index := 0 to High(Pinned) do
  begin
    Entry.Kind := RecentEntryPinned;
    Entry.Item := Pinned[Index];
    Insert(Entry, Result, Length(Result));
  end;
  Unpinned := WithoutTargets(Recent, Pinned);
  for Index := 0 to High(Unpinned) do
  begin
    if Index >= Most then
      Break;
    Entry.Kind := RecentEntryRecent;
    Entry.Item := Unpinned[Index];
    Insert(Entry, Result, Length(Result));
  end;
end;

function CountRecentEntries(const Entries: TRecentEntries; Kind: TRecentEntryKind): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(Entries) do
    if Entries[Index].Kind = Kind then
      Inc(Result);
end;

end.
