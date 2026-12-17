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
  What a file dialog's list shows for each place: the items of a folder
  (its folders, then the files that fit the filter; names starting with
  a dot only when hidden items show), the recent files that still exist
  and fit the filter, and the computer (the home and standard folders,
  then the volumes, in two groups). Each item knows its path, whether
  it is a folder, its icon and its columns (Name, Size, Type, Date
  modified), and how two items compare by a column (folders first, names
  in natural order).
}
unit Controls.FileDialogItems;

{$mode objfpc}
{$H+}

interface

uses
  Controls.FolderListing;

const
  DialogColumnName = 0;
  DialogColumnSize = 1;
  DialogColumnType = 2;
  DialogColumnModified = 3;
  DialogColumnCount = 4;
  DialogColumnCaptions: array[0..DialogColumnCount - 1] of string = ('Name', 'Size', 'Type', 'Date modified');
  DialogColumnWidths: array[0..DialogColumnCount - 1] of LongInt = (180, 75, 100, 125);
  { The computer's groups. }
  GroupFolders = 0;
  GroupVolumes = 1;

type
  TDialogItem = record
    Path: string;
    Name: string;
    IsFolder: Boolean;
    Entry: TFolderEntry;
    IconName: string;
    { -1, or GroupFolders / GroupVolumes on the computer's page. }
    Group: LongInt;
  end;
  TDialogItems = array of TDialogItem;

{ The items of Folder (False if it cannot be read). FoldersOnly leaves
  files out (choosing a folder). }
function FolderItems(const Folder, Filter: string; ShowHidden, FoldersOnly: Boolean;
  out Items: TDialogItems): Boolean;
function RecentItems(const Filter: string; ShowHidden, FoldersOnly: Boolean): TDialogItems;
function ComputerItems: TDialogItems;
{ The texts of the columns. }
function ItemCellText(const Item: TDialogItem; Column: LongInt): string;
{ Negative if First goes before Second by Column. }
function CompareDialogItems(const First, Second: TDialogItem; Column: LongInt; Ascending: Boolean): LongInt;
{ Whether a thumbnail of the item can be made (a picture). }
function ItemHasPicture(const Item: TDialogItem): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Controls.Icons,
  Controls.FileNames,
  Controls.FileTypeIcons,
  Controls.FileTimes,
  Controls.NaturalOrder,
  Controls.StandardPlaces;

function IconNameOf(const Item: TDialogItem): string;
var
  PlaceIcon: string;
begin
  if Item.IsFolder then
  begin
    PlaceIcon := PlaceIconOfFolder(Item.Path);
    if PlaceIcon <> '' then
      Exit(PlaceIcon);
    Exit(StockIconNames[IconForFolderName(Item.Name)]);
  end;
  if Item.Entry.IsProgram then
    Result := StockIconNames[StockIconProgram]
  else
    Result := StockIconNames[IconForFileName(Item.Name, StockIconFile)];
end;

function ItemOf(const Folder: string; const Entry: TFolderEntry): TDialogItem;
begin
  Result.Path := CombinePath(Folder, Entry.Name);
  Result.Name := Entry.Name;
  Result.IsFolder := Entry.IsFolder;
  Result.Entry := Entry;
  Result.Group := -1;
  Result.IconName := IconNameOf(Result);
end;

procedure Append(var Items: TDialogItems; const Item: TDialogItem);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

function Shows(const Entry: TFolderEntry; const Filter: string; ShowHidden, FoldersOnly: Boolean): Boolean;
begin
  if Entry.IsHidden and not ShowHidden then
    Exit(False);
  if Entry.IsFolder then
    Exit(True);
  Result := not FoldersOnly and NameMatchesFilter(Entry.Name, Filter);
end;

function FolderItems(const Folder, Filter: string; ShowHidden, FoldersOnly: Boolean;
  out Items: TDialogItems): Boolean;
var
  Entries: TFolderEntries;
  Index: LongInt;
begin
  Items := nil;
  if not ReadFolder(Folder, Entries) then
    Exit(False);
  for Index := 0 to High(Entries) do
    if Shows(Entries[Index], Filter, ShowHidden, FoldersOnly) then
      Append(Items, ItemOf(Folder, Entries[Index]));
  Result := True;
end;

function RecentItems(const Filter: string; ShowHidden, FoldersOnly: Boolean): TDialogItems;
var
  Paths: array of string;
  Index: LongInt;
  Entry: TFolderEntry;
begin
  Result := nil;
  Paths := RecentFiles;
  for Index := 0 to High(Paths) do
  begin
    if not PathExists(PChar(Paths[Index])) then
      Continue;
    Entry := DescribeFolderEntry(ParentFolderOf(Paths[Index]), LastPartOf(Paths[Index]));
    if Shows(Entry, Filter, ShowHidden, FoldersOnly) then
      Append(Result, ItemOf(ParentFolderOf(Paths[Index]), Entry));
  end;
end;

function ComputerItems: TDialogItems;
var
  Item: TDialogItem;
  Folder: TStandardFolder;
  Volumes: TVolumePlaces;
  Index: LongInt;
begin
  Result := nil;
  if HomeFolder <> '/' then
  begin
    Item := ItemOf(ParentFolderOf(HomeFolder), DescribeFolderEntry(ParentFolderOf(HomeFolder),
      LastPartOf(HomeFolder)));
    Item.Name := 'Home';
    Item.Group := GroupFolders;
    Append(Result, Item);
    for Folder := Low(TStandardFolder) to High(TStandardFolder) do
      if IsDirectory(PChar(StandardFolderPath(Folder))) then
      begin
        Item := ItemOf(HomeFolder, DescribeFolderEntry(HomeFolder, StandardFolderNames[Folder]));
        Item.Group := GroupFolders;
        Append(Result, Item);
      end;
  end;
  Volumes := VolumePlaces;
  for Index := 0 to High(Volumes) do
  begin
    if Volumes[Index].MountPoint = '' then
      Continue;
    Item := Default(TDialogItem);
    Item.Path := Volumes[Index].MountPoint;
    Item.Name := Volumes[Index].Caption;
    Item.IsFolder := True;
    Item.Entry.Name := Item.Name;
    Item.Entry.IsFolder := True;
    if Volumes[Index].IsRemovable then
      Item.Entry.KindText := 'Removable disk'
    else
      Item.Entry.KindText := 'Disk';
    Item.IconName := Volumes[Index].IconName;
    Item.Group := GroupVolumes;
    Append(Result, Item);
  end;
end;

function TypeTextOf(const Item: TDialogItem): string;
var
  Extension: string;
begin
  if Item.Group = GroupVolumes then
    Exit(Item.Entry.KindText);
  if Item.IsFolder then
    Exit('Folder');
  if Item.Entry.IsProgram then
    Exit('Program');
  if Item.Entry.KindText <> 'File' then
    Exit(Item.Entry.KindText);
  Extension := ExtractFileExt(Item.Name);
  if (Length(Extension) > 1) and (Extension <> Item.Name) then
    Result := UpperCase(Copy(Extension, 2, Length(Extension))) + ' file'
  else
    Result := 'File';
end;

function ItemCellText(const Item: TDialogItem; Column: LongInt): string;
begin
  case Column of
    DialogColumnName: Result := Item.Name;
    DialogColumnSize:
      if Item.IsFolder then
        Result := ''
      else
        Result := SizeText(Item.Entry.SizeInBytes);
    DialogColumnType: Result := TypeTextOf(Item);
    DialogColumnModified:
      if Item.Entry.ModificationTime <> 0 then
        Result := TimeText(Item.Entry.ModificationTime)
      else
        Result := '';
  else
    Result := '';
  end;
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

function CompareDialogItems(const First, Second: TDialogItem; Column: LongInt; Ascending: Boolean): LongInt;
begin
  { Folders first whichever way. }
  if First.IsFolder <> Second.IsFolder then
  begin
    if First.IsFolder then
      Exit(-1);
    Exit(1);
  end;
  case Column of
    DialogColumnSize: Result := CompareNumbers(First.Entry.SizeInBytes, Second.Entry.SizeInBytes);
    DialogColumnType: Result := CompareText(TypeTextOf(First), TypeTextOf(Second));
    DialogColumnModified: Result := CompareNumbers(First.Entry.ModificationTime, Second.Entry.ModificationTime);
  else
    Result := 0;
  end;
  if Result = 0 then
    Result := NaturalCompare(First.Name, Second.Name);
  if not Ascending then
    Result := -Result;
end;

function ItemHasPicture(const Item: TDialogItem): Boolean;
begin
  Result := not Item.IsFolder and (IconForFileName(Item.Name, StockIconFile) = StockIconImage);
end;

end.
