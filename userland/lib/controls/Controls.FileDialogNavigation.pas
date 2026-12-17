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
  Going from place to place in a file dialog, and showing each: the
  second layer of the file dialogs, on the frame's controls
  (Controls.FileDialogFrame).

  A place is a folder or a page (Recent, Computer, Network:
  Controls.FileDialogPlaces). ShowPlace reads it and fills the list
  (Controls.FileDialogItems: folders, then the files that fit the filter
  chosen in "Files of type", hidden items only when the system shows
  them), the "Look in" box and the places bar; Back goes to the place
  before, Up one level to the one above. Clicking a column's header
  sorts by it (again: the other way); in the thumbnails view pictures
  show as small copies of themselves, made on a thread.

  The folder shown is watched (Sys.FileWatches): when any program
  creates, removes, renames or writes something in it, the list is read
  again, keeping the items chosen. If the folder itself goes away, the
  nearest folder above it that is still there is shown.
}
unit Controls.FileDialogNavigation;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces,
  Controls.Base,
  Controls.ItemViewItems,
  Controls.ItemView,
  Controls.ThumbnailLoader,
  Controls.CommonDialogs,
  Controls.FileNames,
  Controls.FileDialogPlaces,
  Controls.FileDialogItems,
  Controls.FileDialogSettings,
  Controls.FileDialogFrame;

type
  TFileDialogNavigation = class(TFileDialogFrame)
  private
    FPlace: TDialogPlace;
    FHasPlace: Boolean;
    FHistory: array of TDialogPlace;
    FItems: TDialogItems;
    FFilterPatterns: array of string;
    FSortColumn: LongInt;
    FSortAscending: Boolean;
    FWatch: Int64;
    FThumbnails: TThumbnailLoader;
    FFoldersOnly: Boolean;
    FShowHidden: Boolean;
    FIsRefreshing: Boolean;
    FOnFolderShown: TCommonDialogEvent;
    FOnFolderChanged: TCommonDialogEvent;
    function ReadPlace(const APlace: TDialogPlace; out Items: TDialogItems): Boolean;
    procedure FillList(const Items: TDialogItems);
    procedure SortList;
    function CompareListItems(First, Second: TItemViewItem): LongInt;
    procedure ColumnClicked(Sender: TItemView; Column: LongInt);
    procedure RequestThumbnails;
    procedure ThumbnailReady(Sender: TObject; const Path: string; const Picture: TSurface;
      OriginalWidth, OriginalHeight: LongInt);
    procedure WatchFolder(const AFolder: string);
    procedure StopWatchingFolder;
    procedure FolderChanged(Handle: Int64);
    procedure TypeChosen(Sender: TControl);
    procedure UpdateNavigation;
    procedure SetShowHidden(Value: Boolean);
    procedure SetFoldersOnly(Value: Boolean);
    function GetFilterIndex: LongInt;
    procedure SetFilterIndex(Value: LongInt);
  protected
    procedure ApplyView(AView: TFileDialogView); override;
    procedure GoToPlace(const APlace: TDialogPlace); override;
    procedure GoBack; override;
    procedure GoUp; override;
    { The list was filled anew for another place (or read again). }
    procedure PlaceShown; virtual;
    { The filter chosen in "Files of type" changed. }
    procedure FilterChosen; virtual;
    procedure AddFilterEntry(const Description, Patterns: string);
    { Filter becomes the type box's choice (added to it if new). }
    procedure UseFilter(const Filter: string);
    { The patterns of the filter chosen ('' for every file). }
    function CurrentFilter: string;
    { The item shown at index Index of the list. }
    function ItemAt(Index: LongInt): TDialogItem;
    { The paths of the items chosen in the list. }
    function SelectedPaths: TNameList;
    { The items chosen that are files (not folders), by name. }
    function SelectedFileNames: TNameList;
    { Reads the place shown again, keeping what was chosen. }
    procedure RefreshList;
    property ShownItems: TDialogItems read FItems;
    { Set while the list is filled again (its choice changes, but not by
      the user). }
    property IsRefreshing: Boolean read FIsRefreshing;
  public
    constructor CreateNavigation(const ATitle: string; Width, Height: LongInt);
    destructor Destroy; override;
    { Shows Place (False, and a message once the dialog is up, if it
      cannot be read); AddToHistory: Back comes back here. }
    function ShowPlace(const APlace: TDialogPlace; AddToHistory: Boolean = True): Boolean;
    { Shows AFolder. }
    function ShowFolder(const AFolder: string): Boolean;
    { The list index of the item named Name, or -1. }
    function RowOfName(const Name: string): LongInt;
    { The filters offered from now on ("Description|patterns|..."), the
      first chosen. }
    procedure SetFilters(const Spec: string);
    { The folder shown; on a page (Recent, Computer, Network) the home
      folder, which names typed are relative to. }
    function Folder: string;
    property Place: TDialogPlace read FPlace;
    { Which filter is chosen (from 0). }
    property FilterIndex: LongInt read GetFilterIndex write SetFilterIndex;
    { Only folders are listed (choosing a folder). }
    property FoldersOnly: Boolean read FFoldersOnly write SetFoldersOnly;
    { Names starting with a dot are listed (the system's setting unless
      set). }
    property ShowHidden: Boolean read FShowHidden write SetShowHidden;
    { The list shows a new place (the first one too, before the dialog
      appears). }
    property OnFolderShown: TCommonDialogEvent read FOnFolderShown write FOnFolderShown;
    { The list was read again: something in the folder changed. }
    property OnFolderChanged: TCommonDialogEvent read FOnFolderChanged write FOnFolderChanged;
  end;

const
  EveryFileFilter = '*';

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.FileWatches,
  Sys.Objects,
  Windowing.HandleWatches,
  Controls.ItemViewBase,
  Controls.MessageBoxes,
  Controls.StandardPlaces;

const
  { At most this many history entries are kept for Back. }
  MostHistory = 64;

constructor TFileDialogNavigation.CreateNavigation(const ATitle: string; Width, Height: LongInt);
var
  Column: LongInt;
  Alignment: LongInt;
begin
  inherited CreateFrame(ATitle, Width, Height);
  FWatch := -1;
  FSortColumn := DialogColumnName;
  FSortAscending := True;
  FShowHidden := ShowsHiddenItems;
  for Column := 0 to DialogColumnCount - 1 do
  begin
    Alignment := ColumnAlignLeft;
    if Column = DialogColumnSize then
      Alignment := ColumnAlignRight;
    FileList.AddColumn(DialogColumnCaptions[Column], DialogColumnWidths[Column], Alignment);
  end;
  FileList.SetTileColumns([DialogColumnType, DialogColumnSize]);
  FileList.OnColumnClick := @ColumnClicked;
  FThumbnails := TThumbnailLoader.Create;
  FThumbnails.OnThumbnail := @ThumbnailReady;
  TypeBox.OnChange := @TypeChosen;
  UpdateNavigation;
end;

destructor TFileDialogNavigation.Destroy;
begin
  StopWatchingFolder;
  { The items point at the loader's pictures: gone first. }
  FileList.Clear;
  FThumbnails.Free;
  inherited Destroy;
end;

{ --- Places --------------------------------------------------------------------------------- }

function TFileDialogNavigation.Folder: string;
begin
  if FHasPlace and (FPlace.Kind = PlaceFolder) then
    Result := FPlace.Path
  else
    Result := HomeFolder;
end;

function TFileDialogNavigation.ReadPlace(const APlace: TDialogPlace; out Items: TDialogItems): Boolean;
begin
  Items := nil;
  Result := True;
  case APlace.Kind of
    PlaceFolder: Result := FolderItems(APlace.Path, CurrentFilter, FShowHidden, FFoldersOnly, Items);
    PlaceRecent: Items := RecentItems(CurrentFilter, FShowHidden, FFoldersOnly);
    PlaceComputer: Items := ComputerItems;
  end;
end;

function TFileDialogNavigation.ShowPlace(const APlace: TDialogPlace; AddToHistory: Boolean): Boolean;
var
  Items: TDialogItems;
  Rows: TLookInRows;
  Chosen: LongInt;
begin
  if not ReadPlace(APlace, Items) then
  begin
    { Only worth saying once the dialog is up: at the start another
      place is shown instead. }
    if Visible then
      ShowMessageBox(Title, 'The folder ' + APlace.Path + ' cannot be opened.', MessageOk, SignWarning, Self);
    UpdateNavigation;
    Exit(False);
  end;
  if AddToHistory and FHasPlace and not SamePlace(APlace, FPlace) then
  begin
    if Length(FHistory) >= MostHistory then
      Delete(FHistory, 0, 1);
    SetLength(FHistory, Length(FHistory) + 1);
    FHistory[High(FHistory)] := FPlace;
  end;
  FPlace := APlace;
  FHasPlace := True;
  { Nothing is chosen in a place shown afresh. }
  FileList.Clear;
  FThumbnails.Clear;
  FillList(Items);
  if FileList.Count > 0 then
    FileList.EnsureVisible(0);
  Rows := LookInRows(APlace, Chosen);
  ShowLookInRows(Rows, Chosen);
  PlacesBar.ShowPlace(APlace);
  if APlace.Kind = PlaceFolder then
    WatchFolder(APlace.Path)
  else
    StopWatchingFolder;
  UpdateNavigation;
  PlaceShown;
  if Assigned(FOnFolderShown) then
    FOnFolderShown(Self);
  Result := True;
end;

function TFileDialogNavigation.ShowFolder(const AFolder: string): Boolean;
begin
  Result := ShowPlace(FolderPlace(AFolder));
end;

procedure TFileDialogNavigation.PlaceShown;
begin
end;

procedure TFileDialogNavigation.GoToPlace(const APlace: TDialogPlace);
begin
  if not ShowPlace(APlace) then
  begin
    { The box and the bar show the place still shown. }
    if FHasPlace then
      ShowPlace(FPlace, False);
  end;
end;

procedure TFileDialogNavigation.GoBack;
var
  Previous: TDialogPlace;
begin
  while Length(FHistory) > 0 do
  begin
    Previous := FHistory[High(FHistory)];
    SetLength(FHistory, Length(FHistory) - 1);
    if ShowPlace(Previous, False) then
      Exit;
  end;
  UpdateNavigation;
end;

procedure TFileDialogNavigation.GoUp;
var
  Above: TDialogPlace;
begin
  if FHasPlace and ParentPlace(FPlace, Above) then
    ShowPlace(Above);
end;

procedure TFileDialogNavigation.UpdateNavigation;
var
  Above: TDialogPlace;
begin
  SetBackEnabled(Length(FHistory) > 0);
  SetUpEnabled(FHasPlace and ParentPlace(FPlace, Above));
  SetNewFolderEnabled(FHasPlace and (FPlace.Kind = PlaceFolder));
end;

{ --- The list -------------------------------------------------------------------------------- }

procedure TFileDialogNavigation.FillList(const Items: TDialogItems);
var
  Index: LongInt;
  Column: LongInt;
  Item: TItemViewItem;
  HasGroups: Boolean;
begin
  FItems := Items;
  HasGroups := FHasPlace and (FPlace.Kind = PlaceComputer);
  FileList.BeginUpdate;
  try
    FileList.Clear;
    if HasGroups then
      FileList.SetGroups(['Folders', 'Devices and drives'])
    else
      FileList.ClearGroups;
    for Index := 0 to High(FItems) do
    begin
      Item := FileList.AddItem(FItems[Index].Name);
      for Column := 1 to DialogColumnCount - 1 do
        Item.Cells[Column] := ItemCellText(FItems[Index], Column);
      Item.IconName := FItems[Index].IconName;
      Item.Dimmed := FItems[Index].Entry.IsHidden;
      Item.Data := Pointer(PtrUInt(Index));
      if HasGroups then
        Item.Group := FItems[Index].Group;
    end;
    SortList;
  finally
    FileList.EndUpdate;
  end;
  case FPlace.Kind of
    PlaceNetwork: FileList.EmptyText := 'No network places are known.';
    PlaceRecent: FileList.EmptyText := 'No files were opened lately.';
  else
    FileList.EmptyText := 'This folder is empty.';
  end;
  RequestThumbnails;
end;

function TFileDialogNavigation.ItemAt(Index: LongInt): TDialogItem;
begin
  Result := FItems[PtrUInt(FileList[Index].Data)];
end;

function TFileDialogNavigation.CompareListItems(First, Second: TItemViewItem): LongInt;
begin
  Result := CompareDialogItems(FItems[PtrUInt(First.Data)], FItems[PtrUInt(Second.Data)], FSortColumn, FSortAscending);
end;

procedure TFileDialogNavigation.SortList;
begin
  FileList.SortItems(@CompareListItems);
  FileList.ShowSortArrow(FSortColumn, FSortAscending);
end;

procedure TFileDialogNavigation.ColumnClicked(Sender: TItemView; Column: LongInt);
begin
  if Column = FSortColumn then
    FSortAscending := not FSortAscending
  else
  begin
    FSortColumn := Column;
    FSortAscending := True;
  end;
  SortList;
end;

function TFileDialogNavigation.RowOfName(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FileList.Count - 1 do
    if ItemAt(Index).Name = Name then
      Exit(Index);
  Result := -1;
end;

function TFileDialogNavigation.SelectedPaths: TNameList;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to FileList.Count - 1 do
    if FileList.Selected[Index] then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := ItemAt(Index).Path;
    end;
end;

function TFileDialogNavigation.SelectedFileNames: TNameList;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to FileList.Count - 1 do
    if FileList.Selected[Index] and not ItemAt(Index).IsFolder then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := ItemAt(Index).Name;
    end;
end;

procedure TFileDialogNavigation.RefreshList;
var
  Items: TDialogItems;
  Chosen: array of string;
  Focused: string;
  Index: LongInt;
begin
  if not FHasPlace then
    Exit;
  if not ReadPlace(FPlace, Items) then
    Exit;
  { The same items stay chosen when the list is read again. }
  Chosen := nil;
  for Index := 0 to FileList.Count - 1 do
    if FileList.Selected[Index] then
    begin
      SetLength(Chosen, Length(Chosen) + 1);
      Chosen[High(Chosen)] := ItemAt(Index).Name;
    end;
  Focused := '';
  if FileList.ItemIndex >= 0 then
    Focused := ItemAt(FileList.ItemIndex).Name;
  FIsRefreshing := True;
  try
    FileList.Clear;
    FThumbnails.Clear;
    FillList(Items);
    for Index := 0 to High(Chosen) do
      if RowOfName(Chosen[Index]) >= 0 then
        FileList.Selected[RowOfName(Chosen[Index])] := True;
    if (Focused <> '') and (RowOfName(Focused) >= 0) then
      FileList.ItemIndex := RowOfName(Focused);
  finally
    FIsRefreshing := False;
  end;
end;

{ --- Views and thumbnails ------------------------------------------------------------------- }

procedure TFileDialogNavigation.ApplyView(AView: TFileDialogView);
begin
  inherited ApplyView(AView);
  RequestThumbnails;
end;

procedure TFileDialogNavigation.RequestThumbnails;
var
  Index: LongInt;
begin
  if View <> FileViewThumbnails then
    Exit;
  for Index := 0 to High(FItems) do
    if ItemHasPicture(FItems[Index]) then
      FThumbnails.Request(FItems[Index].Path, FItems[Index].Entry.ModificationTime, FItems[Index].Entry.SizeInBytes);
end;

procedure TFileDialogNavigation.ThumbnailReady(Sender: TObject; const Path: string; const Picture: TSurface;
  OriginalWidth, OriginalHeight: LongInt);
var
  Index: LongInt;
begin
  if (OriginalWidth <= 0) or (OriginalHeight <= 0) then
    Exit;
  for Index := 0 to FileList.Count - 1 do
    if ItemAt(Index).Path = Path then
      FileList[Index].Thumbnail := Picture;
end;

{ --- Showing hidden items, folders only ---------------------------------------------------- }

procedure TFileDialogNavigation.SetShowHidden(Value: Boolean);
begin
  if FShowHidden = Value then
    Exit;
  FShowHidden := Value;
  RefreshList;
end;

procedure TFileDialogNavigation.SetFoldersOnly(Value: Boolean);
begin
  if FFoldersOnly = Value then
    Exit;
  FFoldersOnly := Value;
  RefreshList;
end;

{ --- Filters --------------------------------------------------------------------------------- }

procedure TFileDialogNavigation.AddFilterEntry(const Description, Patterns: string);
begin
  TypeBox.Items.Add(Description);
  SetLength(FFilterPatterns, TypeBox.Items.Count);
  FFilterPatterns[High(FFilterPatterns)] := Patterns;
end;

function TFileDialogNavigation.CurrentFilter: string;
begin
  if (TypeBox.ItemIndex >= 0) and (TypeBox.ItemIndex <= High(FFilterPatterns)) then
    Result := FFilterPatterns[TypeBox.ItemIndex]
  else
    Result := '';
  if Result = EveryFileFilter then
    Result := '';
end;

procedure TFileDialogNavigation.SetFilters(const Spec: string);
var
  Entries: TFilterEntries;
  Index: LongInt;
begin
  Entries := ParseFilterList(Spec);
  TypeBox.OnChange := nil;
  TypeBox.Items.Clear;
  FFilterPatterns := nil;
  for Index := 0 to High(Entries) do
    AddFilterEntry(Entries[Index].Description, Entries[Index].Patterns);
  if Length(Entries) = 0 then
    AddFilterEntry('All files', EveryFileFilter);
  TypeBox.ItemIndex := 0;
  TypeBox.OnChange := @TypeChosen;
  RefreshList;
end;

function TFileDialogNavigation.GetFilterIndex: LongInt;
begin
  Result := TypeBox.ItemIndex;
end;

procedure TFileDialogNavigation.SetFilterIndex(Value: LongInt);
begin
  if (Value >= 0) and (Value < TypeBox.Items.Count) then
    TypeBox.ItemIndex := Value;
end;

procedure TFileDialogNavigation.UseFilter(const Filter: string);
var
  Index: LongInt;
begin
  Index := TypeBox.Items.IndexOf(Filter);
  if Index < 0 then
  begin
    AddFilterEntry(Filter, Filter);
    Index := TypeBox.Items.Count - 1;
  end;
  { Choosing another entry lists the place again (TypeChosen). }
  if Index = TypeBox.ItemIndex then
    RefreshList
  else
    TypeBox.ItemIndex := Index;
end;

procedure TFileDialogNavigation.TypeChosen(Sender: TControl);
begin
  RefreshList;
  FilterChosen;
end;

procedure TFileDialogNavigation.FilterChosen;
begin
end;

{ --- Watching the folder --------------------------------------------------------------------- }

procedure TFileDialogNavigation.WatchFolder(const AFolder: string);
begin
  StopWatchingFolder;
  FWatch := WatchPath(PChar(AFolder), WatchNames or WatchContents);
  { Without a watch (too many handles) the list is simply not kept up
    to date. }
  if FWatch < 0 then
    FWatch := -1
  else if not WatchHandle(FWatch, @FolderChanged) then
    StopWatchingFolder;
end;

procedure TFileDialogNavigation.StopWatchingFolder;
begin
  if FWatch < 0 then
    Exit;
  StopWatchingHandle(FWatch);
  CloseHandle(FWatch);
  FWatch := -1;
end;

procedure TFileDialogNavigation.FolderChanged(Handle: Int64);
var
  Reader: TFileChangeReader;
  Change: TFileChange;
  FolderIsGone: Boolean;
  Nearest: string;
begin
  { Whatever changed, the list is read again; the changes only tell
    whether the folder itself is still there. }
  FolderIsGone := False;
  while ReadFileChanges(Reader, Handle) = ErrorNone do
    while NextFileChange(Reader, Change) do
      if (Change.Kind = FileChangeWatchedItemRemoved) or (Change.Kind = FileChangeVolumeGone) then
        FolderIsGone := True;
  if FolderIsGone or not IsDirectory(PChar(FPlace.Path)) then
  begin
    Nearest := FPlace.Path;
    repeat
      Nearest := ParentFolderOf(Nearest);
    until (Nearest = '/') or IsDirectory(PChar(Nearest));
    ShowPlace(FolderPlace(Nearest), False);
    Exit;
  end;
  { A rename in place goes on undisturbed: the list is read when it
    ends. }
  if FileList.IsEditing then
    Exit;
  RefreshList;
  if Assigned(FOnFolderChanged) then
    FOnFolderChanged(Self);
end;

end.
