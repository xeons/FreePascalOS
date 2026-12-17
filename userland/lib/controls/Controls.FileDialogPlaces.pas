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
  The places a file dialog goes to: a folder, or one of the pages that
  are not folders - Recent (the recent files), Computer (the home
  folder, the standard folders and the volumes) and Network.

  The places bar at the dialog's left offers Recent, Desktop,
  Documents, Computer and Network. The "Look in" box lists the place
  shown within the hierarchy above it:

    Desktop
      Home
      Documents
      Computer
        System (ram0)
          home              the folders from the volume's mount point
            user            down to the one shown
        Backup (usb1)
      Network
      Recent                (only while it is shown)

  Going up from a folder goes to its parent; from "/" to Computer.
}
unit Controls.FileDialogPlaces;

{$mode objfpc}
{$H+}

interface

type
  TDialogPlaceKind = (PlaceFolder, PlaceRecent, PlaceComputer, PlaceNetwork);

  TDialogPlace = record
    Kind: TDialogPlaceKind;
    { The folder (PlaceFolder). }
    Path: string;
  end;

  TLookInRow = record
    Place: TDialogPlace;
    Caption: string;
    IconName: string;
    { Levels in from the left. }
    Indent: LongInt;
  end;
  TLookInRows = array of TLookInRow;

  TPlacesBarEntry = record
    Place: TDialogPlace;
    Caption: string;
    IconName: string;
  end;
  TPlacesBarEntries = array of TPlacesBarEntry;

function FolderPlace(const Path: string): TDialogPlace;
function PagePlace(Kind: TDialogPlaceKind): TDialogPlace;
function SamePlace(const First, Second: TDialogPlace): Boolean;
{ As the title of the place: the folder's name ("/" for the root), or
  the page's. }
function PlaceCaption(const Place: TDialogPlace): string;
function PlaceIconName(const Place: TDialogPlace): string;
{ The place above; False at the top (a page). }
function ParentPlace(const Place: TDialogPlace; out Parent: TDialogPlace): Boolean;
{ The rows of the "Look in" box for Current; Chosen: the row that is
  Current. }
function LookInRows(const Current: TDialogPlace; out Chosen: LongInt): TLookInRows;
function PlacesBarEntries: TPlacesBarEntries;

implementation

uses
  SysUtils,
  Controls.FileNames,
  Controls.StandardPlaces;

function FolderPlace(const Path: string): TDialogPlace;
begin
  Result.Kind := PlaceFolder;
  Result.Path := Path;
end;

function PagePlace(Kind: TDialogPlaceKind): TDialogPlace;
begin
  Result.Kind := Kind;
  Result.Path := '';
end;

function SamePlace(const First, Second: TDialogPlace): Boolean;
begin
  Result := (First.Kind = Second.Kind) and (First.Path = Second.Path);
end;

function PlaceCaption(const Place: TDialogPlace): string;
var
  Volume: TVolumePlace;
begin
  case Place.Kind of
    PlaceRecent: Result := RecentPlaceName;
    PlaceComputer: Result := ComputerPlaceName;
    PlaceNetwork: Result := NetworkPlaceName;
  else
    if (Place.Path = HomeFolder) and (Place.Path <> '/') then
      Result := 'Home'
    else if VolumePlaceOf(Place.Path, Volume) and (Volume.MountPoint = Place.Path) then
      Result := Volume.Caption
    else if Place.Path = '/' then
      Result := '/'
    else
      Result := LastPartOf(Place.Path);
  end;
end;

function PlaceIconName(const Place: TDialogPlace): string;
var
  Volume: TVolumePlace;
begin
  case Place.Kind of
    PlaceRecent: Result := 'recent';
    PlaceComputer: Result := 'computer';
    PlaceNetwork: Result := 'network';
  else
    Result := PlaceIconOfFolder(Place.Path);
    if Result <> '' then
      Exit;
    if VolumePlaceOf(Place.Path, Volume) and (Volume.MountPoint = Place.Path) then
      Result := Volume.IconName
    else
      Result := 'folder';
  end;
end;

function ParentPlace(const Place: TDialogPlace; out Parent: TDialogPlace): Boolean;
begin
  Parent := Place;
  if Place.Kind <> PlaceFolder then
    Exit(False);
  if Place.Path = '/' then
    Parent := PagePlace(PlaceComputer)
  else
    Parent := FolderPlace(ParentFolderOf(Place.Path));
  Result := True;
end;

procedure AddRow(var Rows: TLookInRows; const Place: TDialogPlace; const Caption, IconName: string; Indent: LongInt);
begin
  SetLength(Rows, Length(Rows) + 1);
  Rows[High(Rows)].Place := Place;
  Rows[High(Rows)].Caption := Caption;
  Rows[High(Rows)].IconName := IconName;
  Rows[High(Rows)].Indent := Indent;
end;

{ The folders from below MountPoint down to Path, each a row. }
procedure AddFolderChain(var Rows: TLookInRows; const MountPoint, Path: string; Indent: LongInt);
var
  Rest: string;
  Part: string;
  Folder: string;
  Slash: LongInt;
begin
  if MountPoint = '/' then
    Rest := Copy(Path, 2, Length(Path))
  else
    Rest := Copy(Path, Length(MountPoint) + 2, Length(Path));
  Folder := MountPoint;
  while Rest <> '' do
  begin
    Slash := Pos('/', Rest);
    if Slash = 0 then
    begin
      Part := Rest;
      Rest := '';
    end
    else
    begin
      Part := Copy(Rest, 1, Slash - 1);
      Rest := Copy(Rest, Slash + 1, Length(Rest));
    end;
    Folder := CombinePath(Folder, Part);
    AddRow(Rows, FolderPlace(Folder), Part, PlaceIconName(FolderPlace(Folder)), Indent);
    Inc(Indent);
  end;
end;

function LookInRows(const Current: TDialogPlace; out Chosen: LongInt): TLookInRows;
var
  Volumes: TVolumePlaces;
  Holder: TVolumePlace;
  HasHolder: Boolean;
  Index: LongInt;
  Row: LongInt;
begin
  Result := nil;
  AddRow(Result, FolderPlace(StandardFolderPath(FolderDesktop)), 'Desktop', 'folder-desktop', 0);
  if HomeFolder <> '/' then
    AddRow(Result, FolderPlace(HomeFolder), 'Home', 'home', 1);
  AddRow(Result, FolderPlace(StandardFolderPath(FolderDocuments)), 'Documents', 'folder-documents', 1);
  AddRow(Result, PagePlace(PlaceComputer), ComputerPlaceName, 'computer', 1);
  Volumes := VolumePlaces;
  HasHolder := (Current.Kind = PlaceFolder) and VolumePlaceOf(Current.Path, Holder);
  if (Current.Kind = PlaceFolder) and not HasHolder then
  begin
    { No volume holds it (no volumes listed): under the root. }
    AddRow(Result, FolderPlace('/'), '/', 'drive', 2);
    AddFolderChain(Result, '/', Current.Path, 3);
  end;
  for Index := 0 to High(Volumes) do
  begin
    if Volumes[Index].MountPoint = '' then
      Continue;
    AddRow(Result, FolderPlace(Volumes[Index].MountPoint), Volumes[Index].Caption, Volumes[Index].IconName, 2);
    if HasHolder and (Volumes[Index].Name = Holder.Name) then
      AddFolderChain(Result, Holder.MountPoint, Current.Path, 3);
  end;
  AddRow(Result, PagePlace(PlaceNetwork), NetworkPlaceName, 'network', 1);
  if Current.Kind = PlaceRecent then
    AddRow(Result, PagePlace(PlaceRecent), RecentPlaceName, 'recent', 1);
  { The deepest row that is the place shown (Home is listed twice when
    shown: its own row and in its volume's chain). }
  Chosen := -1;
  for Row := 0 to High(Result) do
    if SamePlace(Result[Row].Place, Current) then
      Chosen := Row;
end;

procedure AddEntry(var Entries: TPlacesBarEntries; const Place: TDialogPlace; const Caption, IconName: string);
begin
  SetLength(Entries, Length(Entries) + 1);
  Entries[High(Entries)].Place := Place;
  Entries[High(Entries)].Caption := Caption;
  Entries[High(Entries)].IconName := IconName;
end;

function PlacesBarEntries: TPlacesBarEntries;
begin
  Result := nil;
  AddEntry(Result, PagePlace(PlaceRecent), RecentPlaceName, 'recent');
  AddEntry(Result, FolderPlace(StandardFolderPath(FolderDesktop)), 'Desktop', 'folder-desktop');
  AddEntry(Result, FolderPlace(StandardFolderPath(FolderDocuments)), 'Documents', 'folder-documents');
  AddEntry(Result, PagePlace(PlaceComputer), ComputerPlaceName, 'computer');
  AddEntry(Result, PagePlace(PlaceNetwork), NetworkPlaceName, 'network');
end;

end.
