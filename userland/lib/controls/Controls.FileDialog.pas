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
  The open and save dialogs: a user finds a folder and picks or names a
  file in it.

  At the top is the folder shown (typing another one there and pressing
  Enter goes to it); below it a list view of the folder: ".." to go up,
  then the folders, then the files that fit the filter, with their size
  and kind. Choosing a file puts its name in the file name box; a double
  click or Enter on a row opens a folder or takes the file. The filter
  box below lists the given filter and "*" for every file. OK takes
  what the file name box says: a folder there is opened, a pattern with
  "*" or "?" becomes the filter, anything else is the file (relative to
  the folder shown, or absolute).

  The open dialog only takes a file that exists; the save dialog asks
  (in a message box) before a file is replaced, and wants the folder to
  exist. Either ends with the chosen file's absolute path.

  The folder shown is watched (Sys.FileWatches): when any program
  creates, removes, renames or writes something in it, the list is read
  again, keeping the row chosen and what was typed. If the folder itself
  goes away, the root is shown instead.

  The folder dialog (ChooseFolder) takes the folder shown, or one named
  in the name box.

  For a toolkit's dialogs: a list of filters to choose from, each with
  a description ("Text files|*.txt;*.md|All files|*", SetFilters,
  FilterIndex: Controls.FileNames.ParseFilterList), several files
  chosen at once in the open dialog (MultiSelect: Ctrl and Shift in the
  list, the names quoted in the name box, the result in Paths), and an
  extension added to a name typed without one (DefaultExtension). ChooseFileToOpen and ChooseFileToSave do it all in
  one call; the
  classes are there for a program that wants more (OnFolderShown, say,
  to know when the list changed).
}
unit Controls.FileDialog;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.FileNames,
  Controls.Labels,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.ListView,
  Controls.CommonDialogs,
  Controls.FolderListing;

type
  TFileDialog = class(TCommonDialog)
  private
    FFolder: string;
    FPath: string;
    FEntries: TFolderEntries;
    FHasParentRow: Boolean;
    FFolderEdit: TEditBox;
    FFileList: TListView;
    FNameEdit: TEditBox;
    FFilterBox: TComboBox;
    FOnFolderShown: TCommonDialogEvent;
    FOnFolderChanged: TCommonDialogEvent;
    { The watch on the folder shown, -1 if none; set while the list is
      filled again, so the row chosen anew changes nothing typed. }
    FWatch: Int64;
    FIsRefreshing: Boolean;
    { The patterns of each entry of the filter box (its text is the
      description). }
    FFilterPatterns: array of string;
    FPaths: TNameList;
    FMultiSelect: Boolean;
    FDefaultExtension: string;
    procedure AddFilterEntry(const Description, Patterns: string);
    function GetFilterIndex: LongInt;
    procedure SetFilterIndex(Value: LongInt);
    procedure SetMultiSelect(Value: Boolean);
    procedure BuildControls;
    { Shows Entries (those that fit the filter) in the list. }
    procedure FillList(const Entries: TFolderEntries);
    procedure WatchFolder(const AFolder: string);
    procedure StopWatchingFolder;
    { The folder changed: the list is read again. }
    procedure FolderChanged(Handle: Int64);
    function CurrentFilter: string;
    procedure FolderEditKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure FileListChanged(Sender: TControl);
    procedure FileListActivated(Sender: TControl);
    procedure FilterChanged(Sender: TControl);
    { Filter becomes the filter box's choice (added to it if new). }
    procedure UseFilter(const Filter: string);
    { The folder entry shown in row Row, or -1 for "..". }
    function EntryOfRow(Row: LongInt): LongInt;
    { The files (not folders) chosen in the list. }
    function SelectedFileNames: TNameList;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
    { APath (absolute, cleaned) is the file the user chose: True to end the
      dialog with it. }
    function AcceptFile(const APath: string): Boolean; virtual; abstract;
  public
    { Filter: patterns like "*.txt;*.md" ('' for every file). }
    constructor CreateFileDialog(const ATitle, StartFolder, Filter: string);
    destructor Destroy; override;
    { Shows AFolder (False, and a message, if it cannot be read). }
    function ShowFolder(const AFolder: string): Boolean;
    { The row showing Name, or -1. }
    function RowOfName(const Name: string): LongInt;
    property Folder: string read FFolder;
    { The chosen file, once the dialog ended with OK. }
    property Path: string read FPath;
    property FolderEdit: TEditBox read FFolderEdit;
    property FileList: TListView read FFileList;
    property NameEdit: TEditBox read FNameEdit;
    property FilterBox: TComboBox read FFilterBox;
    { The filters offered from now on ("Description|patterns|..."; the
      "every file" entry stays after them), the first chosen. }
    procedure SetFilters(const Spec: string);
    { Which filter is chosen (from 0). }
    property FilterIndex: LongInt read GetFilterIndex write SetFilterIndex;
    { Several files may be chosen (the open dialog). }
    property MultiSelect: Boolean read FMultiSelect write SetMultiSelect;
    { Every file chosen, once OK ended the dialog (Path is the first). }
    property Paths: TNameList read FPaths;
    { Added (without its dot) to a file name typed without an extension. }
    property DefaultExtension: string read FDefaultExtension write FDefaultExtension;
    { The list shows a new folder (the first one too, before the dialog
      appears). }
    property OnFolderShown: TCommonDialogEvent read FOnFolderShown write FOnFolderShown;
    { The list was read again: something in the folder changed. }
    property OnFolderChanged: TCommonDialogEvent read FOnFolderChanged write FOnFolderChanged;
  end;

  TOpenFileDialog = class(TFileDialog)
  protected
    function AcceptFile(const APath: string): Boolean; override;
  end;

  { Choosing a folder: OK takes the folder shown, or the folder named
    in the name box. }
  TChooseFolderDialog = class(TFileDialog)
  protected
    function Accept: Boolean; override;
    function AcceptFile(const APath: string): Boolean; override;
  end;

  TSaveFileDialog = class(TFileDialog)
  protected
    function AcceptFile(const APath: string): Boolean; override;
  end;

{ Shows an open dialog at StartFolder ('' for the root) listing the
  files that fit Filter; True and the file's absolute path if one was
  chosen. }
function ChooseFileToOpen(const Title, StartFolder, Filter: string; out Path: string): Boolean;
{ Shows a folder dialog at StartFolder; True and the folder chosen. }
function ChooseFolder(const Title, StartFolder: string; out Path: string): Boolean;
{ The same for saving: the file may be new; replacing one is asked
  first. InitialName starts in the name box (selected, so typing
  replaces it). }
function ChooseFileToSave(const Title, StartFolder, Filter: string; out Path: string;
  const InitialName: string = ''): Boolean;
{ An open dialog choosing one or more files, with a list of filters
  ("Description|patterns|..."; FilterIndex chooses one first and says
  which was chosen). }
function ChooseFilesToOpen(const Title, StartFolder, Filters: string; out Paths: TNameList;
  var FilterIndex: LongInt): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.FileWatches,
  Sys.Objects,
  Windowing.HandleWatches,
  Controls.Keys,
  Controls.Dialogs,
  Controls.MessageBoxes;

const
  DialogWidth = 440;
  DialogHeight = 330;
  LabelWidth = 64;
  FieldHeight = 22;
  ListTop = 38;
  ListHeight = 200;
  NameTop = 248;
  FilterTop = 276;
  FilterWidth = 200;
  NameColumnWidth = 210;
  SizeColumnWidth = 90;
  KindColumnWidth = 90;
  ParentRowName = '..';
  EveryFileFilter = '*';

constructor TFileDialog.CreateFileDialog(const ATitle, StartFolder, Filter: string);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeight);
  FWatch := -1;
  BuildControls;
  if (Filter <> '') and (Filter <> EveryFileFilter) then
    AddFilterEntry(Filter, Filter);
  AddFilterEntry(EveryFileFilter, EveryFileFilter);
  FFilterBox.ItemIndex := 0;
  FFilterBox.OnChange := @FilterChanged;
  if (StartFolder = '') or not ShowFolder(CleanPath(StartFolder)) then
    ShowFolder('/');
end;

procedure TFileDialog.BuildControls;
var
  Caption: TLabel;
  FieldLeft: LongInt;
  FieldWidth: LongInt;
begin
  FieldLeft := DialogMargin + LabelWidth;
  FieldWidth := DialogWidth - DialogMargin - FieldLeft;
  Caption := TLabel.Create(Root);
  Caption.Text := 'Folder:';
  Caption.SetBounds(DialogMargin, DialogMargin, LabelWidth, FieldHeight);
  FFolderEdit := TEditBox.Create(Root);
  FFolderEdit.SetBounds(FieldLeft, DialogMargin, FieldWidth, FieldHeight);
  FFolderEdit.OnKeyDown := @FolderEditKeyDown;
  FFileList := TListView.Create(Root);
  FFileList.SetBounds(DialogMargin, ListTop, DialogWidth - 2 * DialogMargin, ListHeight);
  FFileList.AddColumn('Name', NameColumnWidth);
  FFileList.AddColumn('Size', SizeColumnWidth);
  FFileList.AddColumn('Kind', KindColumnWidth);
  FFileList.OnChange := @FileListChanged;
  FFileList.OnActivate := @FileListActivated;
  Caption := TLabel.Create(Root);
  Caption.Text := 'File name:';
  Caption.SetBounds(DialogMargin, NameTop, LabelWidth, FieldHeight);
  FNameEdit := TEditBox.Create(Root);
  FNameEdit.SetBounds(FieldLeft, NameTop, FieldWidth, FieldHeight);
  Caption := TLabel.Create(Root);
  Caption.Text := 'Show:';
  Caption.SetBounds(DialogMargin, FilterTop, LabelWidth, FieldHeight);
  FFilterBox := TComboBox.Create(Root);
  FFilterBox.SetBounds(FieldLeft, FilterTop, FilterWidth, FieldHeight);
  AddOkAndCancel(DialogWidth, DialogHeight);
end;

function TFileDialog.CurrentFilter: string;
begin
  if (FFilterBox.ItemIndex >= 0) and (FFilterBox.ItemIndex <= High(FFilterPatterns)) then
    Result := FFilterPatterns[FFilterBox.ItemIndex]
  else
    Result := FFilterBox.Text;
  if Result = EveryFileFilter then
    Result := '';
end;

procedure TFileDialog.AddFilterEntry(const Description, Patterns: string);
begin
  FFilterBox.Items.Add(Description);
  SetLength(FFilterPatterns, FFilterBox.Items.Count);
  FFilterPatterns[High(FFilterPatterns)] := Patterns;
end;

procedure TFileDialog.SetFilters(const Spec: string);
var
  Entries: TFilterEntries;
  Index: LongInt;
begin
  Entries := ParseFilterList(Spec);
  FFilterBox.OnChange := nil;
  FFilterBox.Items.Clear;
  FFilterPatterns := nil;
  for Index := 0 to High(Entries) do
    AddFilterEntry(Entries[Index].Description, Entries[Index].Patterns);
  if Length(Entries) = 0 then
    AddFilterEntry(EveryFileFilter, EveryFileFilter);
  FFilterBox.ItemIndex := 0;
  FFilterBox.OnChange := @FilterChanged;
  ShowFolder(FFolder);
end;

function TFileDialog.GetFilterIndex: LongInt;
begin
  Result := FFilterBox.ItemIndex;
end;

procedure TFileDialog.SetFilterIndex(Value: LongInt);
begin
  if (Value >= 0) and (Value < FFilterBox.Items.Count) then
    FFilterBox.ItemIndex := Value;
end;

procedure TFileDialog.SetMultiSelect(Value: Boolean);
begin
  FMultiSelect := Value;
  FFileList.MultiSelect := Value;
end;

destructor TFileDialog.Destroy;
begin
  StopWatchingFolder;
  inherited Destroy;
end;

procedure TFileDialog.WatchFolder(const AFolder: string);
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

procedure TFileDialog.StopWatchingFolder;
begin
  if FWatch < 0 then
    Exit;
  StopWatchingHandle(FWatch);
  CloseHandle(FWatch);
  FWatch := -1;
end;

procedure TFileDialog.FolderChanged(Handle: Int64);
var
  Reader: TFileChangeReader;
  Change: TFileChange;
  FolderIsGone: Boolean;
  Entries: TFolderEntries;
begin
  { Whatever changed, the list is read again; the changes only tell
    whether the folder itself is still there. }
  FolderIsGone := False;
  while ReadFileChanges(Reader, Handle) = ErrorNone do
    while NextFileChange(Reader, Change) do
      if (Change.Kind = FileChangeWatchedItemRemoved) or (Change.Kind = FileChangeVolumeGone) then
        FolderIsGone := True;
  if FolderIsGone or not ReadFolder(FFolder, Entries) then
  begin
    ShowFolder('/');
    Exit;
  end;
  FillList(Entries);
  if Assigned(FOnFolderChanged) then
    FOnFolderChanged(Self);
end;

function TFileDialog.ShowFolder(const AFolder: string): Boolean;
var
  Entries: TFolderEntries;
begin
  if not ReadFolder(AFolder, Entries) then
  begin
    { Only worth saying once the dialog is up: at the start the root is
      shown instead. }
    if Visible then
      ShowMessageBox(Title, 'The folder ' + AFolder + ' cannot be opened.', MessageOk, SignWarning);
    Exit(False);
  end;
  FFolder := AFolder;
  FFolderEdit.Text := AFolder;
  { Nothing is chosen in a folder shown afresh. }
  FFileList.Clear;
  FillList(Entries);
  WatchFolder(AFolder);
  if Assigned(FOnFolderShown) then
    FOnFolderShown(Self);
  Result := True;
end;

procedure TFileDialog.FillList(const Entries: TFolderEntries);
var
  Index: LongInt;
  Filter: string;
  Shown: LongInt;
  ChosenName: string;
begin
  ChosenName := '';
  if FFileList.ItemIndex >= 0 then
    ChosenName := FFileList.Cells[FFileList.ItemIndex, 0];
  Filter := CurrentFilter;
  { Folders are always shown, so a user can go on looking; files only
    if they fit the filter. }
  SetLength(FEntries, Length(Entries));
  Shown := 0;
  for Index := 0 to High(Entries) do
    if Entries[Index].IsFolder or NameMatchesFilter(Entries[Index].Name, Filter) then
    begin
      FEntries[Shown] := Entries[Index];
      Inc(Shown);
    end;
  SetLength(FEntries, Shown);
  FFileList.Clear;
  FHasParentRow := FFolder <> '/';
  if FHasParentRow then
    FFileList.AddRow([ParentRowName, '', 'Folder']);
  for Index := 0 to High(FEntries) do
    if FEntries[Index].IsFolder then
      FFileList.AddRow([FEntries[Index].Name, '', FEntries[Index].KindText])
    else
      FFileList.AddRow([FEntries[Index].Name, SizeText(FEntries[Index].SizeInBytes), FEntries[Index].KindText]);
  { The same row stays chosen when the list is read again. }
  if ChosenName <> '' then
  begin
    FIsRefreshing := True;
    FFileList.ItemIndex := RowOfName(ChosenName);
    FIsRefreshing := False;
  end;
end;

function TFileDialog.EntryOfRow(Row: LongInt): LongInt;
begin
  if FHasParentRow then
    Result := Row - 1
  else
    Result := Row;
end;

function TFileDialog.RowOfName(const Name: string): LongInt;
var
  Row: LongInt;
begin
  for Row := 0 to FFileList.RowCount - 1 do
    if FFileList.Cells[Row, 0] = Name then
      Exit(Row);
  Result := -1;
end;

procedure TFileDialog.Showing;
begin
  FocusControl(FNameEdit);
  FNameEdit.SelectAll;
  inherited Showing;
end;

procedure TFileDialog.FolderEditKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord;
  var Handled: Boolean);
begin
  if not IsEnterKey(Code) then
    Exit;
  Handled := True;
  ShowFolder(CombinePath(FFolder, Trim(FFolderEdit.Text)));
end;

procedure TFileDialog.FileListChanged(Sender: TControl);
var
  Entry: LongInt;
begin
  { A file chosen in the list is the one OK will take; choosing a folder
    leaves a typed name alone, and so does the list being read again. }
  if FIsRefreshing then
    Exit;
  if FMultiSelect and (FFileList.SelectedCount > 1) then
  begin
    FNameEdit.Text := JoinQuotedNames(SelectedFileNames);
    Exit;
  end;
  Entry := EntryOfRow(FFileList.ItemIndex);
  if (FFileList.ItemIndex < 0) or (Entry < 0) then
    Exit;

  if not FEntries[Entry].IsFolder then
    FNameEdit.Text := FEntries[Entry].Name;
end;

procedure TFileDialog.FileListActivated(Sender: TControl);
var
  Entry: LongInt;
begin
  if FFileList.ItemIndex < 0 then
    Exit;
  Entry := EntryOfRow(FFileList.ItemIndex);
  if Entry < 0 then
    ShowFolder(ParentFolderOf(FFolder))
  else if FEntries[Entry].IsFolder then
    ShowFolder(CombinePath(FFolder, FEntries[Entry].Name))
  else
  begin
    FNameEdit.Text := FEntries[Entry].Name;
    if Accept then
      EndModal(ResultOk);
  end;
end;

procedure TFileDialog.UseFilter(const Filter: string);
var
  Index: LongInt;
begin
  Index := FFilterBox.Items.IndexOf(Filter);
  if Index < 0 then
  begin
    AddFilterEntry(Filter, Filter);
    Index := FFilterBox.Items.Count - 1;
  end;
  { Choosing another entry lists the folder again (FilterChanged). }
  if Index = FFilterBox.ItemIndex then
    ShowFolder(FFolder)
  else
    FFilterBox.ItemIndex := Index;
end;

procedure TFileDialog.FilterChanged(Sender: TControl);
begin
  ShowFolder(FFolder);
end;

function TFileDialog.SelectedFileNames: TNameList;
var
  Row: LongInt;
  Entry: LongInt;
begin
  Result := nil;
  for Row := 0 to FFileList.RowCount - 1 do
    if FFileList.Selected[Row] then
    begin
      Entry := EntryOfRow(Row);
      if (Entry >= 0) and not FEntries[Entry].IsFolder then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := FEntries[Entry].Name;
      end;
    end;
end;

function TFileDialog.Accept: Boolean;
var
  Typed: string;
  Chosen: string;
  Entry: LongInt;
  Names: TNameList;
  Index: LongInt;
begin
  Result := False;
  Typed := Trim(FNameEdit.Text);
  { Several names, each quoted: every one must do. }
  if FMultiSelect and (Pos('"', Typed) > 0) then
  begin
    Names := SplitQuotedNames(Typed);
    if Length(Names) = 0 then
      Exit;
    FPaths := nil;
    SetLength(FPaths, Length(Names));
    for Index := 0 to High(Names) do
    begin
      FPaths[Index] := CombinePath(FFolder, Names[Index]);
      if not AcceptFile(FPaths[Index]) then
      begin
        FPaths := nil;
        Exit;
      end;
    end;
    FPath := FPaths[0];
    Exit(True);
  end;
  if (Typed <> '') and not HasWildcards(Typed) then
    Typed := NameWithDefaultExtension(Typed, FDefaultExtension);
  if Typed = '' then
  begin
    { Nothing typed: OK on a folder in the list opens it. }
    if FFileList.ItemIndex >= 0 then
    begin
      Entry := EntryOfRow(FFileList.ItemIndex);
      if Entry < 0 then
        ShowFolder(ParentFolderOf(FFolder))
      else if FEntries[Entry].IsFolder then
        ShowFolder(CombinePath(FFolder, FEntries[Entry].Name));
    end;
    Exit;
  end;
  if HasWildcards(Typed) then
  begin
    UseFilter(Typed);
    FNameEdit.Text := '';
    Exit;
  end;
  Chosen := CombinePath(FFolder, Typed);
  if IsDirectory(PChar(Chosen)) then
  begin
    if ShowFolder(Chosen) then
      FNameEdit.Text := '';
    Exit;
  end;
  if AcceptFile(Chosen) then
  begin
    FPath := Chosen;
    FPaths := nil;
    SetLength(FPaths, 1);
    FPaths[0] := Chosen;
    Result := True;
  end;
end;

function TOpenFileDialog.AcceptFile(const APath: string): Boolean;
begin
  Result := PathExists(PChar(APath));
  if not Result then
    ShowMessageBox(Title, 'The file ' + APath + ' does not exist.', MessageOk, SignWarning);
end;

function TChooseFolderDialog.Accept: Boolean;
var
  Typed: string;
  Chosen: string;
begin
  Typed := Trim(NameEdit.Text);
  if Typed = '' then
    Chosen := Folder
  else
    Chosen := CombinePath(Folder, Typed);
  Result := AcceptFile(Chosen);
  if Result then
    FPath := Chosen;
end;

function TChooseFolderDialog.AcceptFile(const APath: string): Boolean;
begin
  Result := IsDirectory(PChar(APath));
  if not Result then
    ShowMessageBox(Title, 'The folder ' + APath + ' does not exist.', MessageOk, SignWarning);
end;

function ChooseFolder(const Title, StartFolder: string; out Path: string): Boolean;
var
  Dialog: TChooseFolderDialog;
begin
  Path := '';
  Dialog := TChooseFolderDialog.CreateFileDialog(Title, StartFolder, '');
  try
    Result := Dialog.Execute;
    if Result then
      Path := Dialog.Path;
  finally
    Dialog.Free;
  end;
end;

function TSaveFileDialog.AcceptFile(const APath: string): Boolean;
begin
  if not IsDirectory(PChar(ParentFolderOf(APath))) then
  begin
    ShowMessageBox(Title, 'The folder ' + ParentFolderOf(APath) + ' does not exist.', MessageOk, SignWarning);
    Exit(False);
  end;
  if not PathExists(PChar(APath)) then
    Exit(True);
  Result := ShowMessageBox(Title, LastPartOf(APath) + ' already exists.'#10'Do you want to replace it?', MessageYesNo,
    SignQuestion) = ResultYes;
end;

function ChooseFileToOpen(const Title, StartFolder, Filter: string; out Path: string): Boolean;
var
  Dialog: TOpenFileDialog;
begin
  Path := '';
  Dialog := TOpenFileDialog.CreateFileDialog(Title, StartFolder, Filter);
  try
    Result := Dialog.Execute;
    if Result then
      Path := Dialog.Path;
  finally
    Dialog.Free;
  end;
end;

function ChooseFileToSave(const Title, StartFolder, Filter: string; out Path: string;
  const InitialName: string): Boolean;
var
  Dialog: TSaveFileDialog;
begin
  Path := '';
  Dialog := TSaveFileDialog.CreateFileDialog(Title, StartFolder, Filter);
  Dialog.NameEdit.Text := InitialName;
  try
    Result := Dialog.Execute;
    if Result then
      Path := Dialog.Path;
  finally
    Dialog.Free;
  end;
end;

function ChooseFilesToOpen(const Title, StartFolder, Filters: string; out Paths: TNameList;
  var FilterIndex: LongInt): Boolean;
var
  Dialog: TOpenFileDialog;
begin
  Paths := nil;
  Dialog := TOpenFileDialog.CreateFileDialog(Title, StartFolder, '');
  try
    Dialog.SetFilters(Filters);
    Dialog.FilterIndex := FilterIndex;
    Dialog.MultiSelect := True;
    Result := Dialog.Execute;
    if Result then
    begin
      Paths := Dialog.Paths;
      FilterIndex := Dialog.FilterIndex;
    end;
  finally
    Dialog.Free;
  end;
end;

end.
