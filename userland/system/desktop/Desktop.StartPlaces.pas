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
  The places in the Start menu's right column (Desktop.StartMenuOptions'
  TStartPlace): what each is called, its icon, whether the system has
  it, what its link opens and what its menu holds.

    the user's name    the home folder
    Documents, Pictures, Music, Videos, Downloads
                       those folders of the home folder (as a menu,
                       their files and folders, at most MostMenuEntries)
    Games              shown when a game is installed; the link opens
                       All Programs at Games, the menu lists the games
    Recent Items       a menu of everything opened lately
    Computer           the file manager's Computer (as a menu, the
                       system disk and the volumes)
    Network            the file manager's Network
    Connect To         the taskbar's network flyout
    Control Panel      the Control Panel (as a menu, its pages)
    Run...             the Run dialog (Desktop.RunDialog)

  The Start menu's Devices and Printers, Default Programs and Help and
  Support have no equivalent here and are left out.

  Computer, the home folder, Network and the Control Panel can also be
  shown on the desktop (their system icons, Desktop.IconSettings).
}
unit Desktop.StartPlaces;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.ImageList,
  Controls.Menus,
  Desktop.DesktopItems,
  Desktop.StartMenuOptions;

const
  MostMenuEntries = 40;

type
  { What a place's link does that the menu's window carries out itself. }
  TPlaceLinkKind = (PlaceLinkTarget, PlaceLinkGames, PlaceLinkConnectTo, PlaceLinkRun);

  TPlaceChosenEvent = procedure(const Target: string) of object;

  { A place's menu: its contents as menu items, each opening a target
    (Desktop.StartTargets). }
  TPlaceMenu = class
  private
    FMenu: TMenuItem;
    FImages: TImageList;
    FTargets: TStringList;
    FOnChosen: TPlaceChosenEvent;
    procedure ItemChosen(Item: TMenuItem);
    function AddEntry(const Caption, IconName, Target: string): TMenuItem;
    procedure AddFolderContents(const Folder: string);
    procedure AddGames;
    procedure AddRecentItems;
    procedure AddVolumes;
    procedure AddSettingPages;
  public
    constructor Create(Place: TStartPlace);
    destructor Destroy; override;
    property Menu: TMenuItem read FMenu;
    { An item was chosen: Target to open. }
    property OnChosen: TPlaceChosenEvent read FOnChosen write FOnChosen;
  end;

function PlaceCaption(Place: TStartPlace): string;
function PlaceIconName(Place: TStartPlace): string;
{ Whether the system has the place (Games: a game installed). }
function PlaceAvailable(Place: TStartPlace): Boolean;
{ What its link does: a target to open (Target), or the window's own. }
function PlaceLink(Place: TStartPlace; out Target: string): TPlaceLinkKind;
{ The folder of a folder place ('' for others). }
function PlaceFolder(Place: TStartPlace): string;
{ The desktop's system icon of a place, if it has one. }
function PlaceDesktopIcon(Place: TStartPlace; out Icon: TSystemIcon): Boolean;
function DesktopIconShown(Icon: TSystemIcon): Boolean;
procedure ShowDesktopIcon(Icon: TSystemIcon; Shown: Boolean);
{ The user's name and home folder. }
function CurrentUserName: string;
function HomeFolderPath: string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Environment,
  Util.Accounts,
  Controls.FileNames,
  Controls.FolderListing,
  Controls.Icons,
  Controls.IconTheme,
  Configuration.ProgramInfo,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenus,
  Desktop.Programs,
  Desktop.IconSettings,
  Desktop.SettingPages,
  Desktop.StartTargets;

const
  PlaceIcons: array[TStartPlace] of string = ('home', 'folder-documents', 'folder-pictures', 'folder-music',
    'folder-videos', 'folder-downloads', 'app-game', 'recent', 'computer', 'network', 'status-network-online',
    'app-control-panel', 'action-open');
  PlaceFolderNames: array[PlaceDocuments..PlaceDownloads] of string = ('Documents', 'Pictures', 'Music', 'Videos',
    'Downloads');

function CurrentUserName: string;
begin
  Result := UserNameOrNumber(CurrentUserId);
end;

function HomeFolderPath: string;
begin
  Result := GetVariable('HOME');
  if Result = '' then
    Result := '/';
end;

function PlaceCaption(Place: TStartPlace): string;
begin
  if Place = PlaceUserFolder then
    Result := CurrentUserName
  else
    Result := PlaceCaptions[Place];
end;

function PlaceIconName(Place: TStartPlace): string;
begin
  Result := PlaceIcons[Place];
end;

function AnyGameInstalled: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to DesktopProgramCount - 1 do
    if DesktopPrograms[Index].Category = CategoryGames then
      Exit(True);
  Result := False;
end;

function PlaceAvailable(Place: TStartPlace): Boolean;
begin
  if Place = PlaceGames then
    Result := AnyGameInstalled
  else
    Result := True;
end;

function PlaceFolder(Place: TStartPlace): string;
begin
  case Place of
    PlaceUserFolder:
      Result := HomeFolderPath;
    PlaceDocuments..PlaceDownloads:
      Result := CombinePath(HomeFolderPath, PlaceFolderNames[Place]);
  else
    Result := '';
  end;
end;

function PlaceLink(Place: TStartPlace; out Target: string): TPlaceLinkKind;
begin
  Target := '';
  Result := PlaceLinkTarget;
  case Place of
    PlaceUserFolder..PlaceDownloads:
      Target := FolderTarget(PlaceFolder(Place));
    PlaceGames:
      Result := PlaceLinkGames;
    PlaceComputer:
      Target := FilesPageTarget('Computer');
    PlaceNetwork:
      Target := FilesPageTarget('Network');
    PlaceConnectTo:
      Result := PlaceLinkConnectTo;
    PlaceControlPanel:
      Target := ProgramTarget('controlpanel');
    PlaceRun:
      Result := PlaceLinkRun;
    PlaceRecentItems:
      Target := '';
  end;
end;

function PlaceDesktopIcon(Place: TStartPlace; out Icon: TSystemIcon): Boolean;
begin
  Result := True;
  case Place of
    PlaceUserFolder:
      Icon := DesktopItemHome;
    PlaceComputer:
      Icon := DesktopItemComputer;
    PlaceNetwork:
      Icon := DesktopItemNetwork;
    PlaceControlPanel:
      Icon := DesktopItemControlPanel;
  else
    Result := False;
  end;
end;

function DesktopIconShown(Icon: TSystemIcon): Boolean;
begin
  Result := Icon in ReadDesktopIconOptions.SystemIcons;
end;

procedure ShowDesktopIcon(Icon: TSystemIcon; Shown: Boolean);
var
  Options: TDesktopIconOptions;
begin
  Options := ReadDesktopIconOptions;
  if Shown then
    Include(Options.SystemIcons, Icon)
  else
    Exclude(Options.SystemIcons, Icon);
  WriteDesktopIconOptions(Options);
end;

{ --- TPlaceMenu ----------------------------------------------------------------- }

constructor TPlaceMenu.Create(Place: TStartPlace);
begin
  inherited Create;
  FMenu := TMenuItem.Create('');
  FImages := TImageList.Create(SmallIconSize, SmallIconSize);
  FMenu.Images := FImages;
  FTargets := TStringList.Create;
  case Place of
    PlaceUserFolder..PlaceDownloads:
      AddFolderContents(PlaceFolder(Place));
    PlaceGames:
      AddGames;
    PlaceRecentItems:
      AddRecentItems;
    PlaceComputer:
      AddVolumes;
    PlaceControlPanel:
      AddSettingPages;
  end;
  if FMenu.Count = 0 then
    FMenu.Add('(Empty)').Enabled := False;
end;

destructor TPlaceMenu.Destroy;
begin
  FMenu.Free;
  FImages.Free;
  FTargets.Free;
  inherited Destroy;
end;

function TPlaceMenu.AddEntry(const Caption, IconName, Target: string): TMenuItem;
begin
  { Ampersands in names would read as mnemonics. }
  Result := FMenu.Add(StringReplace(Caption, '&', '&&', [rfReplaceAll]), @ItemChosen);
  Result.Tag := FTargets.Add(Target);
  Result.ImageIndex := AddThemeIcon(FImages, IconName);
end;

procedure TPlaceMenu.AddFolderContents(const Folder: string);
var
  Entries: TFolderEntries;
  Index: LongInt;
  Path: string;
begin
  if not ReadFolder(Folder, Entries) then
    Exit;
  for Index := 0 to High(Entries) do
  begin
    if FMenu.Count >= MostMenuEntries then
      Break;
    if (Entries[Index].Name = '') or (Entries[Index].Name[1] = '.') then
      Continue;
    Path := CombinePath(Folder, Entries[Index].Name);
    if Entries[Index].IsFolder then
      AddEntry(Entries[Index].Name, 'folder', FolderTarget(Path))
    else
      AddEntry(Entries[Index].Name, FileIconName(Path, False), FileTarget(Path));
  end;
end;

procedure TPlaceMenu.AddGames;
var
  Index: LongInt;
  Item: TMenuItem;
begin
  for Index := 0 to DesktopProgramCount - 1 do
    if DesktopPrograms[Index].Category = CategoryGames then
    begin
      Item := AddEntry(DesktopPrograms[Index].Caption, DesktopPrograms[Index].IconName,
        ProgramTarget(DesktopPrograms[Index].Command));
      if Item.ImageIndex < 0 then
        Item.ImageIndex := AddThemeIcon(FImages, DesktopPrograms[Index].ThemeIconName);
    end;
end;

procedure TPlaceMenu.AddRecentItems;
var
  Documents: TRecentDocuments;
  Index: LongInt;
begin
  Documents := RecentDocuments;
  for Index := 0 to High(Documents) do
  begin
    if FMenu.Count >= MostMenuEntries then
      Break;
    AddEntry(ShownTitle(Documents[Index].Item), FileIconName(Documents[Index].Item.Target, False),
      DocumentTarget(Documents[Index].ProgramName, Documents[Index].Item.Target));
  end;
end;

procedure TPlaceMenu.AddVolumes;
var
  Entries: TFolderEntries;
  Index: LongInt;
begin
  AddEntry('System disk', 'drive-harddisk', FolderTarget('/'));
  if not ReadFolder('/volumes', Entries) then
    Exit;
  for Index := 0 to High(Entries) do
    if Entries[Index].IsFolder and (Entries[Index].Name <> '') and (Entries[Index].Name[1] <> '.') then
      AddEntry(Entries[Index].Name, 'drive', FolderTarget(CombinePath('/volumes', Entries[Index].Name)));
end;

procedure TPlaceMenu.AddSettingPages;
var
  Index: LongInt;
begin
  for Index := 0 to High(SettingPages) do
    AddEntry(SettingPages[Index].Caption, SettingPages[Index].IconName, SettingTarget(SettingPages[Index].PageName));
end;

procedure TPlaceMenu.ItemChosen(Item: TMenuItem);
begin
  if (Item.Tag < 0) or (Item.Tag >= FTargets.Count) then
    Exit;
  if Assigned(FOnChosen) then
    FOnChosen(FTargets[Item.Tag]);
end;

end.
