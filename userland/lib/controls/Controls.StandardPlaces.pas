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
  The places every program shows the same way: the user's home folder
  and the standard folders in it (Desktop, Documents, Downloads,
  Pictures, Music, Videos), the volumes as the computer shows them
  ("System (ram0)", a label and the name, a drive or USB stick icon),
  and the recent files (opened from the file manager or chosen in a
  file dialog, the latest first).

  The file manager, its navigation pane and the file dialogs share
  them, so a place has one name and one icon everywhere.
}
unit Controls.StandardPlaces;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TStandardFolder = (FolderDesktop, FolderDocuments, FolderDownloads, FolderPictures, FolderMusic, FolderVideos);

  TVolumePlace = record
    { The volume's name (ram0, usb1...). }
    Name: string;
    { As shown: "System (ram0)", "Backup (usb1)". }
    Caption: string;
    { Where it is mounted (a folder of its own if it is mounted on one). }
    MountPoint: string;
    IconName: string;
    IsRemovable: Boolean;
  end;
  TVolumePlaces = array of TVolumePlace;

const
  StandardFolderNames: array[TStandardFolder] of string = ('Desktop', 'Documents', 'Downloads', 'Pictures', 'Music',
    'Videos');
  StandardFolderIcons: array[TStandardFolder] of string = ('folder-desktop', 'folder-documents', 'folder-downloads',
    'folder-pictures', 'folder-music', 'folder-videos');
  { The pages that are not folders, by the names shown. }
  ComputerPlaceName = 'Computer';
  NetworkPlaceName = 'Network';
  RecentPlaceName = 'Recent';
  { The recent files, in the user's settings (a list, the latest first). }
  RecentFilesKey = 'Files/Recent';
  MostRecentFiles = 40;

{ The user's home folder ("/" without one). }
function HomeFolder: string;
function StandardFolderPath(Folder: TStandardFolder): string;
{ Makes the standard folders that are missing in the home folder. }
procedure EnsureStandardFolders;
{ The standard folder at Path, if it is one. }
function StandardFolderAt(const Path: string; out Folder: TStandardFolder): Boolean;
{ The icon of the folder at Path when it is a place of its own (home,
  a standard folder); '' otherwise. }
function PlaceIconOfFolder(const Path: string): string;

{ The volume named Name as shown; False if there is none. }
function DescribeVolumePlace(const Name: string; out Place: TVolumePlace): Boolean;
{ Every volume, in the system's order. }
function VolumePlaces: TVolumePlaces;
{ The volume Path is on (the longest mount point holding it); False
  if none does. }
function VolumePlaceOf(const Path: string; out Place: TVolumePlace): Boolean;

{ The recent files, the latest first. }
function RecentFiles: TStringArray;
{ Puts Path first in the recent files (once; at most MostRecentFiles). }
procedure AddRecentFile(const Path: string);

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Sys.Environment,
  Sys.Volumes,
  Sys.Mounts,
  Configuration.Settings,
  Configuration.Locations,
  Controls.FileNames;

function HomeFolder: string;
var
  Home: string;
begin
  Home := GetVariable('HOME');
  if Home = '' then
    Exit('/');
  Result := CleanPath(Home);
end;

function StandardFolderPath(Folder: TStandardFolder): string;
begin
  Result := CombinePath(HomeFolder, StandardFolderNames[Folder]);
end;

procedure EnsureStandardFolders;
var
  Folder: TStandardFolder;
begin
  if HomeFolder = '/' then
    Exit;
  for Folder := Low(TStandardFolder) to High(TStandardFolder) do
    if not PathExists(PChar(StandardFolderPath(Folder))) then
      CreateDirectory(PChar(StandardFolderPath(Folder)));
end;

function StandardFolderAt(const Path: string; out Folder: TStandardFolder): Boolean;
var
  Each: TStandardFolder;
begin
  for Each := Low(TStandardFolder) to High(TStandardFolder) do
    if StandardFolderPath(Each) = Path then
    begin
      Folder := Each;
      Exit(True);
    end;
  Folder := FolderDesktop;
  Result := False;
end;

function PlaceIconOfFolder(const Path: string): string;
var
  Folder: TStandardFolder;
begin
  if (Path = HomeFolder) and (Path <> '/') then
    Exit('home');
  if StandardFolderAt(Path, Folder) then
    Exit(StandardFolderIcons[Folder]);
  Result := '';
end;

function DescribeVolumePlace(const Name: string; out Place: TVolumePlace): Boolean;
var
  Description: TVolumeDescription;
  Mount: TMountDescription;
  Index: LongInt;
  VolumeLabel: string;
begin
  Place := Default(TVolumePlace);
  if not FindVolumeDescription(PChar(Name), Description) then
    Exit(False);
  Place.Name := Name;
  VolumeLabel := StrPas(@Description.VolumeLabel[0]);
  if Description.IsSystemVolume then
    Place.Caption := 'System (' + Name + ')'
  else if VolumeLabel = '' then
    Place.Caption := Name
  else
    Place.Caption := VolumeLabel + ' (' + Name + ')';
  Place.MountPoint := StrPas(@Description.MountPoint[0]);
  { A volume mounted on a folder too opens there. }
  Index := 0;
  while GetMountDescription(Index, Mount) do
  begin
    if (Mount.Name = Name) and Mount.IsAtDirectory and not Mount.IsBindMount then
      Place.MountPoint := Mount.MountPoint;
    Inc(Index);
  end;
  Place.IsRemovable := Description.IsRemovable;
  if Description.IsRemovable then
    Place.IconName := 'drive-usb'
  else
    Place.IconName := 'drive';
  Result := True;
end;

function VolumePlaces: TVolumePlaces;
var
  Description: TVolumeDescription;
  Index: LongInt;
  Place: TVolumePlace;
begin
  Result := nil;
  Index := 0;
  while GetVolumeDescription(Index, Description) do
  begin
    if DescribeVolumePlace(StrPas(@Description.Name[0]), Place) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Place;
    end;
    Inc(Index);
  end;
end;

{ Whether Path is Folder or inside it. }
function IsWithin(const Path, Folder: string): Boolean;
begin
  if Folder = '/' then
    Exit((Path <> '') and (Path[1] = '/'));
  Result := (Path = Folder) or (Copy(Path, 1, Length(Folder) + 1) = Folder + '/');
end;

function VolumePlaceOf(const Path: string; out Place: TVolumePlace): Boolean;
var
  Places: TVolumePlaces;
  Index: LongInt;
  Best: LongInt;
begin
  Places := VolumePlaces;
  Best := -1;
  for Index := 0 to High(Places) do
    if (Places[Index].MountPoint <> '') and IsWithin(Path, Places[Index].MountPoint) and
       ((Best < 0) or (Length(Places[Index].MountPoint) > Length(Places[Best].MountPoint))) then
      Best := Index;
  Result := Best >= 0;
  if Result then
    Place := Places[Best]
  else
    Place := Default(TVolumePlace);
end;

function RecentFiles: TStringArray;
var
  Store: TSettings;
  Empty: TStringArray;
begin
  Empty := nil;
  Store := OpenSettings;
  try
    Result := Store.ReadList(RecentFilesKey, Empty);
  finally
    Store.Free;
  end;
end;

procedure AddRecentFile(const Path: string);
var
  Items: TStringArray;
  Kept: TStringArray;
  Store: TSettings;
  Index: LongInt;
begin
  if Trim(Path) = '' then
    Exit;
  Items := RecentFiles;
  Kept := nil;
  SetLength(Kept, 1);
  Kept[0] := Path;
  for Index := 0 to High(Items) do
    if (Items[Index] <> Path) and (Length(Kept) < MostRecentFiles) then
    begin
      SetLength(Kept, Length(Kept) + 1);
      Kept[High(Kept)] := Items[Index];
    end;
  Store := OpenSettings;
  try
    Store.WriteList(RecentFilesKey, Kept);
  finally
    Store.Free;
  end;
end;

end.
