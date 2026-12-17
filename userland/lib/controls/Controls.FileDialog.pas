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
  file in it. They are built in layers: the controls and their places
  (Controls.FileDialogFrame), going from place to place and listing each
  (Controls.FileDialogNavigation), doing things to the files listed
  (Controls.FileDialogFiles), and here what the name box and OK do.

  The file name box takes a name, several quoted names (MultiSelect),
  a path (relative to the folder shown or absolute; "~" is the home
  folder) or a pattern: a folder is opened, a pattern with "*" or "?"
  becomes the filter, anything else is the file. Its drop-down has the
  names last chosen in this program; while typing, the names in the
  folder that start so are offered under it (Controls.NameCompletion:
  Up and Down choose one, Tab takes it, Enter takes it or, with none
  chosen, presses OK). Choosing a file in the list puts its name there.

  What OK asks for is the dialog's Options: the file must exist (open)
  or the folder it goes in must; a new file is created only after
  asking (CreatePrompt); replacing a file is asked first
  (OverwritePrompt); a write-protected file is refused for saving
  (NoReadOnlyReturn). A name typed without an extension gets the one of
  the filter chosen when that names one ("*.txt"), else
  DefaultExtension (the open dialog tries the name as typed first).
  The read-only box (or the Open button's "Open as read-only") sets
  ReadOnlyChosen; the Help button tells OnHelp.

  The dialog remembers, for each program (Controls.FileDialogSettings),
  its size, the view, the folder last chosen from (where it starts when
  not told) and the names chosen; a file chosen goes to the recent
  files (the places bar's Recent) unless NoRecentFiles.

  The folder dialog (TChooseFolderDialog) lists folders only and takes
  the folder shown, or one named in the name box. ChooseFolder shows the
  folder browser (Controls.FolderBrowser) instead.
}
unit Controls.FileDialog;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.Base,
  Controls.FileNames,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.ItemView,
  Controls.SuggestionList,
  Controls.CommonDialogs,
  Controls.FileDialogPlaces,
  Controls.FileDialogItems,
  Controls.FileDialogSettings,
  Controls.FileDialogFrame,
  Controls.FileDialogNavigation,
  Controls.FileDialogFiles;

type
  TFileDialogOption = (
    { Asks before a file is replaced (save). }
    OptionOverwritePrompt,
    { Asks before a file that does not exist is created. }
    OptionCreatePrompt,
    { Only a file that exists is taken (open). }
    OptionFileMustExist,
    { Only a file in a folder that exists is taken. }
    OptionPathMustExist,
    { The "Open as read-only" box shows (ticked at first with
      OptionReadOnlyChecked). }
    OptionReadOnlyBox,
    OptionReadOnlyChecked,
    { The Open button drops a menu: Open, Open as read-only. }
    OptionOpenMenu,
    { The Help button shows (OnHelp). }
    OptionHelpButton,
    { No places bar. }
    OptionNoPlacesBar,
    { Hidden items show whatever the system says. }
    OptionShowHidden,
    { A write-protected file is not taken (save). }
    OptionNoReadOnlyReturn,
    { The file chosen is not added to the recent files. }
    OptionNoRecentFiles);
  TFileDialogOptions = set of TFileDialogOption;

  TFileDialog = class(TFileDialogFiles)
  private
    FPath: string;
    FPaths: TNameList;
    FMultiSelect: Boolean;
    FDefaultExtension: string;
    FOptions: TFileDialogOptions;
    FReadOnlyByMenu: Boolean;
    FMemory: TFileDialogMemory;
    FSettingName: Boolean;
    FSuggestions: TSuggestionDropDown;
    FOnHelp: TCommonDialogEvent;
    FOnSelectionChange: TCommonDialogEvent;
    FOnTypeChange: TCommonDialogEvent;
    procedure SetMultiSelect(Value: Boolean);
    procedure SetOptions(Value: TFileDialogOptions);
    function GetNameEdit: TEditBox;
    function GetReadOnlyChosen: Boolean;
    procedure ListSelectionChanged(Sender: TControl);
    procedure NameChanged(Sender: TControl);
    procedure SuggestionAccepted(Index: LongInt);
    procedure SuggestionCompleted(Index: LongInt);
    procedure FillNameHistory;
    function ExtensionToAdd: string;
    function WithExtension(const APath: string): string;
    function TakeTyped(const Typed: string): Boolean;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
    procedure ActivateItem(Index: LongInt); override;
    procedure ApplyView(AView: TFileDialogView); override;
    procedure FilterChosen; override;
    procedure HelpRequested; override;
    procedure OpenAsReadOnlyChosen; override;
    { The name box says Value (not as typing: nothing is suggested). }
    procedure SetName(const Value: string);
    { The files chosen: the dialog ends with them. }
    procedure TakePaths(const ChosenPaths: TNameList);
    { APath (absolute, cleaned) is the file the user chose: True to end the
      dialog with it. }
    function AcceptFile(const APath: string): Boolean; virtual; abstract;
    { Whether a name typed without an extension is taken with it (a save
      always adds it; an open only if the name as typed is not there). }
    function ExtensionAdded(const APath, WithIt: string): Boolean; virtual;
  public
    { Filter: patterns like "*.txt;*.md" ('' for every file). StartFolder
      '' starts in the folder this program last chose from (or the
      current folder). }
    constructor CreateFileDialog(const ATitle, StartFolder, Filter: string); virtual;
    destructor Destroy; override;
    { The chosen file, once the dialog ended with OK. }
    property Path: string read FPath;
    { Every file chosen, once OK ended the dialog (Path is the first). }
    property Paths: TNameList read FPaths;
    { The edit box of the file name box. }
    property NameEdit: TEditBox read GetNameEdit;
    { Several files may be chosen (the open dialog). }
    property MultiSelect: Boolean read FMultiSelect write SetMultiSelect;
    { Added (without its dot) to a file name typed without an extension. }
    property DefaultExtension: string read FDefaultExtension write FDefaultExtension;
    property Options: TFileDialogOptions read FOptions write SetOptions;
    { The read-only box was ticked, or "Open as read-only" chosen. }
    property ReadOnlyChosen: Boolean read GetReadOnlyChosen;
    property OnHelp: TCommonDialogEvent read FOnHelp write FOnHelp;
    { The items chosen in the list changed. }
    property OnSelectionChange: TCommonDialogEvent read FOnSelectionChange write FOnSelectionChange;
    { Another filter was chosen in "Files of type". }
    property OnTypeChange: TCommonDialogEvent read FOnTypeChange write FOnTypeChange;
  end;

  TOpenFileDialog = class(TFileDialog)
  protected
    function AcceptFile(const APath: string): Boolean; override;
  public
    constructor CreateFileDialog(const ATitle, StartFolder, Filter: string); override;
  end;

  { Choosing a folder: OK takes the folder shown, or the folder named
    in the name box. }
  TChooseFolderDialog = class(TFileDialog)
  protected
    function Accept: Boolean; override;
    function AcceptFile(const APath: string): Boolean; override;
    procedure ActivateItem(Index: LongInt); override;
  public
    constructor CreateFileDialog(const ATitle, StartFolder, Filter: string); override;
  end;

  TSaveFileDialog = class(TFileDialog)
  protected
    function AcceptFile(const APath: string): Boolean; override;
    function ExtensionAdded(const APath, WithIt: string): Boolean; override;
  public
    constructor CreateFileDialog(const ATitle, StartFolder, Filter: string); override;
  end;

{ Shows an open dialog at StartFolder ('' for where this program last
  chose from) listing the files that fit Filter; True and the file's
  absolute path if one was chosen. }
function ChooseFileToOpen(const Title, StartFolder, Filter: string; out Path: string): Boolean;
{ Shows the folder browser (Controls.FolderBrowser) at StartFolder;
  True and the folder chosen. }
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
  Controls.Text,
  Controls.Dialogs,
  Controls.MessageBoxes,
  Controls.StandardPlaces,
  Controls.NameCompletion,
  Controls.FolderBrowser;

const
  { Any write permission bit. }
  WriteBits = $92;

{ --- Making ---------------------------------------------------------------------------------- }

function StartingFolder(const StartFolder, Remembered: string): string;
var
  Current: string;
begin
  if StartFolder <> '' then
    Exit(CleanPath(StartFolder));
  if (Remembered <> '') and IsDirectory(PChar(Remembered)) then
    Exit(Remembered);
  if (CurrentDirectoryPath(Current) = ErrorNone) and (Current <> '') then
    Exit(CleanPath(Current));
  Result := HomeFolder;
end;

constructor TFileDialog.CreateFileDialog(const ATitle, StartFolder, Filter: string);
begin
  FMemory := RecallFileDialog(FileViewList);
  inherited CreateFileDialogFiles(ATitle, FileDialogWidth, FileDialogHeight);
  if (FMemory.Width >= FileDialogMinimumWidth) and (FMemory.Height >= FileDialogMinimumHeight) then
    SetClientSize(FMemory.Width, FMemory.Height);
  ApplyView(FMemory.View);
  if (Filter <> '') and (Filter <> EveryFileFilter) then
    AddFilterEntry(Filter, Filter);
  AddFilterEntry('All files (*)', EveryFileFilter);
  TypeBox.ItemIndex := 0;
  FileList.MultiSelect := False;
  FileList.OnChange := @ListSelectionChanged;
  NameBox.OnChange := @NameChanged;
  FSuggestions := TSuggestionDropDown.Create(NameBox, NameBox.EditBox);
  FSuggestions.OnAccept := @SuggestionAccepted;
  FSuggestions.OnComplete := @SuggestionCompleted;
  FillNameHistory;
  if not ShowFolder(StartingFolder(StartFolder, FMemory.Folder)) then
    if not ShowFolder(HomeFolder) then
      ShowFolder('/');
end;

destructor TFileDialog.Destroy;
begin
  { The size the user gave it, for the next time. }
  if ((ClientWidth <> FMemory.Width) or (ClientHeight <> FMemory.Height)) and
     ((FMemory.Width <> 0) or (ClientWidth <> FileDialogWidth) or (ClientHeight <> FileDialogHeight)) then
    RememberFileDialogSize(ClientWidth, ClientHeight);
  FSuggestions.Free;
  inherited Destroy;
end;

procedure TFileDialog.FillNameHistory;
var
  Index: LongInt;
begin
  NameBox.Items.Clear;
  for Index := 0 to High(FMemory.Names) do
    NameBox.Items.Add(FMemory.Names[Index]);
end;

function TFileDialog.GetNameEdit: TEditBox;
begin
  Result := NameBox.EditBox;
end;

procedure TFileDialog.SetMultiSelect(Value: Boolean);
begin
  FMultiSelect := Value;
  FileList.MultiSelect := Value;
end;

procedure TFileDialog.SetOptions(Value: TFileDialogOptions);
begin
  FOptions := Value;
  ShowPlacesBar := not (OptionNoPlacesBar in Value);
  ShowReadOnlyBox := OptionReadOnlyBox in Value;
  ReadOnlyBox.Checked := OptionReadOnlyChecked in Value;
  ShowHelpButton := OptionHelpButton in Value;
  ShowOpenMenu := OptionOpenMenu in Value;
  if OptionShowHidden in Value then
    ShowHidden := True;
end;

function TFileDialog.GetReadOnlyChosen: Boolean;
begin
  Result := FReadOnlyByMenu or (ShowReadOnlyBox and ReadOnlyBox.Checked);
end;

procedure TFileDialog.Showing;
begin
  FocusControl(NameEdit);
  NameEdit.SelectAll;
  inherited Showing;
end;

procedure TFileDialog.ApplyView(AView: TFileDialogView);
begin
  inherited ApplyView(AView);
  if (FSuggestions <> nil) and (AView <> FMemory.View) then
  begin
    FMemory.View := AView;
    RememberFileDialogView(AView);
  end;
end;

procedure TFileDialog.HelpRequested;
begin
  if Assigned(FOnHelp) then
    FOnHelp(Self);
end;

procedure TFileDialog.FilterChosen;
begin
  inherited FilterChosen;
  if Assigned(FOnTypeChange) then
    FOnTypeChange(Self);
end;

procedure TFileDialog.OpenAsReadOnlyChosen;
begin
  FReadOnlyByMenu := True;
  if Accept then
    EndModal(ResultOk)
  else
    FReadOnlyByMenu := False;
end;

{ --- The name box -------------------------------------------------------------------------- }

procedure TFileDialog.SetName(const Value: string);
begin
  FSettingName := True;
  try
    NameEdit.Text := Value;
  finally
    FSettingName := False;
  end;
end;

procedure TFileDialog.ListSelectionChanged(Sender: TControl);
var
  Item: TDialogItem;
  Names: TNameList;
begin
  { A file chosen in the list is the one OK will take; choosing a folder
    leaves a typed name alone, and so does the list being read again. }
  if IsRefreshing then
    Exit;
  if Assigned(FOnSelectionChange) then
    FOnSelectionChange(Self);
  if FMultiSelect and (FileList.SelectedCount > 1) then
  begin
    Names := SelectedFileNames;
    if Length(Names) > 1 then
      SetName(JoinQuotedNames(Names))
    else if Length(Names) = 1 then
      SetName(Names[0]);
    Exit;
  end;
  if (FileList.ItemIndex < 0) or not FileList.Selected[FileList.ItemIndex] then
    Exit;
  Item := ItemAt(FileList.ItemIndex);
  if Item.IsFolder <> FoldersOnly then
    Exit;
  { A recent file is not in the folder names are typed relative to. }
  if Place.Kind = PlaceFolder then
    SetName(Item.Name)
  else
    SetName(Item.Path);
end;

procedure TFileDialog.NameChanged(Sender: TControl);
var
  Suggestions: TStringList;
  Index: LongInt;
begin
  if FSettingName or not NameEdit.Focused then
    Exit;
  Suggestions := TStringList.Create;
  try
    CompleteFileName(Folder, NameEdit.Text, FoldersOnly, ShowHidden, Suggestions);
    { A name typed whole adds nothing: no list in the way of OK. }
    Index := Suggestions.IndexOf(NameEdit.Text);
    if Index >= 0 then
      Suggestions.Delete(Index);
    if Suggestions.Count = 0 then
      FSuggestions.Close
    else
      FSuggestions.Show(Suggestions);
  finally
    Suggestions.Free;
  end;
end;

procedure TFileDialog.SuggestionAccepted(Index: LongInt);
var
  Text: string;
begin
  if Index < 0 then
  begin
    { Enter with no suggestion chosen: OK, as without the list. }
    if Accept then
      EndModal(ResultOk);
    Exit;
  end;
  Text := FSuggestions.ChosenText;
  FSuggestions.Close;
  SetName(Text);
  NameEdit.SelectRange(CharacterCountOf(Text), 0);
end;

procedure TFileDialog.SuggestionCompleted(Index: LongInt);
var
  Text: string;
begin
  Text := FSuggestions.ChosenText;
  NameEdit.Text := Text;
  NameEdit.SelectRange(CharacterCountOf(Text), 0);
end;

{ --- Taking a file --------------------------------------------------------------------------- }

procedure TFileDialog.ActivateItem(Index: LongInt);
var
  Item: TDialogItem;
begin
  Item := ItemAt(Index);
  if Item.IsFolder then
  begin
    ShowFolder(Item.Path);
    Exit;
  end;
  if Place.Kind = PlaceFolder then
    SetName(Item.Name)
  else
    SetName(Item.Path);
  if Accept then
    EndModal(ResultOk);
end;

{ The extension a name typed without one gets: the chosen filter's when
  it names one extension ("*.txt"), else DefaultExtension; none
  without a DefaultExtension. }
function TFileDialog.ExtensionToAdd: string;
var
  First: string;
begin
  Result := '';
  if FDefaultExtension = '' then
    Exit;
  Result := FDefaultExtension;
  First := CurrentFilter;
  if Pos(';', First) > 0 then
    First := Copy(First, 1, Pos(';', First) - 1);
  First := Trim(First);
  if (Length(First) > 2) and (Copy(First, 1, 2) = '*.') and not HasWildcards(Copy(First, 3, Length(First))) then
    Result := Copy(First, 3, Length(First));
end;

function TFileDialog.WithExtension(const APath: string): string;
begin
  Result := CombinePath(ParentFolderOf(APath), NameWithDefaultExtension(LastPartOf(APath), ExtensionToAdd));
end;

function TFileDialog.ExtensionAdded(const APath, WithIt: string): Boolean;
begin
  { Open: the name as typed if it is there. }
  Result := not PathExists(PChar(APath)) and PathExists(PChar(WithIt));
end;

{ What was typed, made absolute ("~" the home folder). }
function TypedPath(const AFolder, Typed: string): string;
begin
  if Typed = '~' then
    Result := HomeFolder
  else if Copy(Typed, 1, 2) = '~/' then
    Result := CombinePath(HomeFolder, Copy(Typed, 3, Length(Typed)))
  else
    Result := CombinePath(AFolder, Typed);
end;

procedure TFileDialog.TakePaths(const ChosenPaths: TNameList);
var
  Index: LongInt;
begin
  FPaths := ChosenPaths;
  FPath := ChosenPaths[0];
  RememberFileDialogFolder(ParentFolderOf(FPath));
  if Length(ChosenPaths) = 1 then
    RememberFileDialogName(FPath);
  if not (OptionNoRecentFiles in FOptions) then
    for Index := High(ChosenPaths) downto 0 do
      AddRecentFile(ChosenPaths[Index]);
end;

{ Typed (one name, trimmed) as the file, a folder to open or a filter
  to use; True if it is the file and was accepted. }
function TFileDialog.TakeTyped(const Typed: string): Boolean;
var
  Chosen: string;
  WithIt: string;
  Pattern: string;
  Names: TNameList;
begin
  Result := False;
  if HasWildcards(Typed) then
  begin
    { "docs/*.md": the folder, then the pattern as the filter. }
    Pattern := LastPartOf(TypedPath(Folder, Typed));
    if Pos('/', Typed) > 0 then
      if not ShowFolder(ParentFolderOf(TypedPath(Folder, Typed))) then
        Exit;
    UseFilter(Pattern);
    SetName('');
    Exit;
  end;
  Chosen := TypedPath(Folder, Typed);
  if IsDirectory(PChar(Chosen)) then
  begin
    if ShowFolder(Chosen) then
      SetName('');
    Exit;
  end;
  WithIt := WithExtension(Chosen);
  if (WithIt <> Chosen) and ExtensionAdded(Chosen, WithIt) then
    Chosen := WithIt;
  if not AcceptFile(Chosen) then
    Exit;
  Names := nil;
  SetLength(Names, 1);
  Names[0] := Chosen;
  TakePaths(Names);
  Result := True;
end;

function TFileDialog.Accept: Boolean;
var
  Typed: string;
  Names: TNameList;
  Index: LongInt;
  Item: TDialogItem;
begin
  Result := False;
  FSuggestions.Close;
  Typed := Trim(NameEdit.Text);
  { Several names, each quoted: every one must do. }
  if FMultiSelect and (Pos('"', Typed) > 0) then
  begin
    Names := SplitQuotedNames(Typed);
    if Length(Names) = 0 then
      Exit;
    for Index := 0 to High(Names) do
    begin
      Names[Index] := TypedPath(Folder, Names[Index]);
      if not AcceptFile(Names[Index]) then
        Exit;
    end;
    TakePaths(Names);
    Exit(True);
  end;
  if Typed = '' then
  begin
    { Nothing typed: OK on a folder in the list opens it. }
    if (FileList.ItemIndex >= 0) and FileList.Selected[FileList.ItemIndex] then
    begin
      Item := ItemAt(FileList.ItemIndex);
      if Item.IsFolder then
        ShowFolder(Item.Path);
    end;
    Exit;
  end;
  Result := TakeTyped(Typed);
end;

{ --- The open dialog ------------------------------------------------------------------------- }

constructor TOpenFileDialog.CreateFileDialog(const ATitle, StartFolder, Filter: string);
begin
  inherited CreateFileDialog(ATitle, StartFolder, Filter);
  Options := [OptionFileMustExist, OptionPathMustExist];
end;

function TOpenFileDialog.AcceptFile(const APath: string): Boolean;
begin
  if PathExists(PChar(APath)) then
    Exit(True);
  if (OptionPathMustExist in Options) and not IsDirectory(PChar(ParentFolderOf(APath))) then
  begin
    ShowMessageBox(Title, 'The folder ' + ParentFolderOf(APath) + ' does not exist.'#10 +
      'Check the path and try again.', MessageOk, SignWarning, Self);
    Exit(False);
  end;
  if OptionFileMustExist in Options then
  begin
    ShowMessageBox(Title, 'The file ' + APath + ' does not exist.'#10'Check the file name and try again.', MessageOk,
      SignWarning, Self);
    Exit(False);
  end;
  if OptionCreatePrompt in Options then
    Exit(ShowMessageBox(Title, LastPartOf(APath) + ' does not exist.'#10'Do you want to create it?', MessageYesNo,
      SignQuestion, Self) = ResultYes);
  Result := True;
end;

{ --- The folder dialog ----------------------------------------------------------------------- }

constructor TChooseFolderDialog.CreateFileDialog(const ATitle, StartFolder, Filter: string);
begin
  inherited CreateFileDialog(ATitle, StartFolder, '');
  FoldersOnly := True;
  Options := [OptionPathMustExist];
  SetCaptions('Look &in:', 'Folder &name:', 'Files of &type:', '&OK');
  TypeBox.Items.Clear;
  AddFilterEntry('Folders', EveryFileFilter);
  TypeBox.ItemIndex := 0;
  TypeBox.Enabled := False;
end;

procedure TChooseFolderDialog.ActivateItem(Index: LongInt);
begin
  { A folder is opened, not taken: OK takes it. }
  ShowFolder(ItemAt(Index).Path);
end;

function TChooseFolderDialog.Accept: Boolean;
var
  Typed: string;
  Chosen: string;
  Names: TNameList;
begin
  Typed := Trim(NameEdit.Text);
  if Typed = '' then
  begin
    if Place.Kind <> PlaceFolder then
      Exit(False);
    Chosen := Folder;
  end
  else
    Chosen := TypedPath(Folder, Typed);
  Result := AcceptFile(Chosen);
  if not Result then
    Exit;
  Names := nil;
  SetLength(Names, 1);
  Names[0] := Chosen;
  TakePaths(Names);
end;

function TChooseFolderDialog.AcceptFile(const APath: string): Boolean;
begin
  Result := IsDirectory(PChar(APath));
  if not Result then
    ShowMessageBox(Title, 'The folder ' + APath + ' does not exist.', MessageOk, SignWarning, Self);
end;

{ --- The save dialog ------------------------------------------------------------------------- }

constructor TSaveFileDialog.CreateFileDialog(const ATitle, StartFolder, Filter: string);
begin
  inherited CreateFileDialog(ATitle, StartFolder, Filter);
  Options := [OptionOverwritePrompt, OptionPathMustExist];
  SetCaptions('Save &in:', 'File &name:', 'Save as &type:', '&Save');
end;

function TSaveFileDialog.ExtensionAdded(const APath, WithIt: string): Boolean;
begin
  Result := True;
end;

function TSaveFileDialog.AcceptFile(const APath: string): Boolean;
var
  Information: TFileInformation;
begin
  if not IsDirectory(PChar(ParentFolderOf(APath))) then
  begin
    ShowMessageBox(Title, 'The folder ' + ParentFolderOf(APath) + ' does not exist.', MessageOk, SignWarning, Self);
    Exit(False);
  end;
  if not PathExists(PChar(APath)) then
  begin
    if OptionCreatePrompt in Options then
      Exit(ShowMessageBox(Title, LastPartOf(APath) + ' does not exist.'#10'Do you want to create it?', MessageYesNo,
        SignQuestion, Self) = ResultYes);
    Exit(True);
  end;
  if IsDirectory(PChar(APath)) then
    Exit(False);
  if (OptionNoReadOnlyReturn in Options) and (GetFileInformation(PChar(APath), Information) = ErrorNone) and
     ((Information.Mode and WriteBits) = 0) then
  begin
    ShowMessageBox(Title, LastPartOf(APath) + ' is write-protected.'#10'Save it under another name.', MessageOk,
      SignWarning, Self);
    Exit(False);
  end;
  if not (OptionOverwritePrompt in Options) then
    Exit(True);
  Result := ShowMessageBox(Title, LastPartOf(APath) + ' already exists.'#10'Do you want to replace it?', MessageYesNo,
    SignQuestion, Self) = ResultYes;
end;

{ --- In one call ------------------------------------------------------------------------------ }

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

function ChooseFolder(const Title, StartFolder: string; out Path: string): Boolean;
begin
  Result := BrowseForFolder(Title, StartFolder, Path);
end;

function ChooseFileToSave(const Title, StartFolder, Filter: string; out Path: string;
  const InitialName: string): Boolean;
var
  Dialog: TSaveFileDialog;
begin
  Path := '';
  Dialog := TSaveFileDialog.CreateFileDialog(Title, StartFolder, Filter);
  try
    Dialog.SetName(InitialName);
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
