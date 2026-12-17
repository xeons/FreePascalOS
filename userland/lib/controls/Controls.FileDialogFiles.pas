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
  What a file dialog does to the files in its list, as the file manager
  would: the third layer of the file dialogs (on
  Controls.FileDialogNavigation).

  * The context menu of items: Select (what a double click does: open
    a folder, take a file), Open (with the file's program, through the
    file manager), Cut, Copy, Delete, Rename, Properties; of the list's
    empty space: View, Arrange icons by (name, size, type, date
    modified), Refresh, Paste, New folder, Properties of the folder.
  * Keys in the list: Enter opens a folder (or takes a file), Backspace
    goes up one level, F2 renames in place, F5 reads the folder again
    (anywhere in the dialog), Delete moves the items chosen to the
    recycle bin (Shift+Delete deletes them for good), each after asking;
    Ctrl+X, Ctrl+C and Ctrl+V cut, copy and paste files (the file
    manager's clipboard file list), Alt+Left goes back and Alt+Up up.
  * A new folder is made as "New folder" (numbered if taken), chosen and
    renamed in place at once.
  * Items dragged onto a folder in the list are moved there (copied
    onto another volume; Ctrl copies, Shift moves); files dragged from
    another program are put in the folder shown.

  Deleting, pasting and dropping are the file manager's own operations
  (Controls.ShellCommands: its progress dialog, its recycle bin, its
  question when a name is taken); the list follows through the folder's
  watch. Renaming and making a folder are done here.
}
unit Controls.FileDialogFiles;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.DragData,
  Controls.Menus,
  Controls.ItemView,
  Controls.FileNames,
  Controls.FileDialogPlaces,
  Controls.FileDialogItems,
  Controls.FileDialogNavigation;

type
  TFileDialogFiles = class(TFileDialogNavigation)
  private
    FItemMenu: TMenuItem;
    FSpaceMenu: TMenuItem;
    FNewFolderName: string;
    procedure BuildMenus;
    procedure ListActivated(Sender: TControl);
    procedure ListKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure ListContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
    procedure ListEdited(Sender: TItemView; Index: LongInt; const NewCaption: string; var NameAccepted: Boolean);
    procedure ListStartsDrag(Sender: TItemView; var Data: TDragData);
    procedure ListDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
      var Effect: TDropEffect);
    procedure ListDragLeave(Sender: TControl);
    procedure ListDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
    function DropFolderAt(X, Y: LongInt; out Target: LongInt): string;
    procedure ItemMenuChosen(Item: TMenuItem);
    procedure SpaceMenuChosen(Item: TMenuItem);
    procedure RefreshPressed(Window: TControlWindow);
    procedure BackPressed(Window: TControlWindow);
    procedure UpPressed(Window: TControlWindow);
    function InFolder: Boolean;
  protected
    procedure CreateNewFolder; override;
    procedure PlaceShown; override;
    { What a double click or Enter on item Index does (the dialog's
      own: open a folder, take a file). }
    procedure ActivateItem(Index: LongInt); virtual; abstract;
    procedure RenameChosen;
    procedure DeleteChosen(Permanently: Boolean);
    procedure CutOrCopyChosen(Cut: Boolean);
    procedure PasteFiles;
    procedure ShowProperties;
  public
    constructor CreateFileDialogFiles(const ATitle: string; Width, Height: LongInt);
    destructor Destroy; override;
    { The folder a new folder was last made in as, for tests and
      programs. }
    property NewFolderName: string read FNewFolderName;
  end;

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Windowing.Connection,
  Controls.Keys,
  Controls.Dialogs,
  Controls.MessageBoxes,
  Controls.FileLists,
  Controls.ShellCommands,
  Controls.FileDialogSettings;

const
  CommandSelect = 1;
  CommandOpen = 2;
  CommandCut = 3;
  CommandCopy = 4;
  CommandDelete = 5;
  CommandRename = 6;
  CommandProperties = 7;
  CommandRefresh = 10;
  CommandPaste = 11;
  CommandNewFolder = 12;
  CommandFolderProperties = 13;
  CommandViewFirst = 20;
  CommandSortFirst = 40;
  NewFolderBaseName = 'New folder';

constructor TFileDialogFiles.CreateFileDialogFiles(const ATitle: string; Width, Height: LongInt);
begin
  inherited CreateNavigation(ATitle, Width, Height);
  BuildMenus;
  FileList.OnKeyDown := @ListKeyDown;
  FileList.OnActivate := @ListActivated;
  FileList.OnContextMenu := @ListContextMenu;
  FileList.OnEdited := @ListEdited;
  FileList.OnStartDrag := @ListStartsDrag;
  FileList.OnDragOver := @ListDragOver;
  FileList.OnDragLeave := @ListDragLeave;
  FileList.OnDragDrop := @ListDragDrop;
  FileList.DragEnabled := True;
  AddAccelerator(KeyF5, 0, @RefreshPressed);
  AddAccelerator(KeyArrowLeft, ModifierAlt, @BackPressed);
  AddAccelerator(KeyArrowUp, ModifierAlt, @UpPressed);
end;

destructor TFileDialogFiles.Destroy;
begin
  inherited Destroy;
  FItemMenu.Free;
  FSpaceMenu.Free;
end;

procedure TFileDialogFiles.BuildMenus;
var
  EachView: TFileDialogView;
  Submenu: TMenuItem;
  Item: TMenuItem;
  Column: LongInt;
begin
  FItemMenu := TMenuItem.Create('Items');
  Item := FItemMenu.Add('&Select', @ItemMenuChosen);
  Item.Tag := CommandSelect;
  Item.IsDefault := True;
  FItemMenu.Add('&Open', @ItemMenuChosen).Tag := CommandOpen;
  FItemMenu.AddSeparator;
  FItemMenu.Add('Cu&t', @ItemMenuChosen, 'Ctrl+X').Tag := CommandCut;
  FItemMenu.Add('&Copy', @ItemMenuChosen, 'Ctrl+C').Tag := CommandCopy;
  FItemMenu.AddSeparator;
  FItemMenu.Add('&Delete', @ItemMenuChosen, 'Del').Tag := CommandDelete;
  FItemMenu.Add('Rena&me', @ItemMenuChosen, 'F2').Tag := CommandRename;
  FItemMenu.AddSeparator;
  FItemMenu.Add('P&roperties', @ItemMenuChosen).Tag := CommandProperties;

  FSpaceMenu := TMenuItem.Create('Folder');
  Submenu := FSpaceMenu.Add('&View');
  for EachView := Low(TFileDialogView) to High(TFileDialogView) do
  begin
    Item := Submenu.Add(FileDialogViewCaptions[EachView], @SpaceMenuChosen);
    Item.Tag := CommandViewFirst + Ord(EachView);
    Item.CheckMark := MenuCheckDot;
  end;
  Submenu := FSpaceMenu.Add('Arrange &icons by');
  for Column := 0 to DialogColumnCount - 1 do
    Submenu.Add('&' + DialogColumnCaptions[Column], @SpaceMenuChosen).Tag := CommandSortFirst + Column;
  FSpaceMenu.AddSeparator;
  FSpaceMenu.Add('R&efresh', @SpaceMenuChosen, 'F5').Tag := CommandRefresh;
  FSpaceMenu.AddSeparator;
  FSpaceMenu.Add('&Paste', @SpaceMenuChosen, 'Ctrl+V').Tag := CommandPaste;
  FSpaceMenu.AddSeparator;
  Submenu := FSpaceMenu.Add('Ne&w');
  Submenu.Add('&Folder', @SpaceMenuChosen).Tag := CommandNewFolder;
  FSpaceMenu.AddSeparator;
  FSpaceMenu.Add('P&roperties', @SpaceMenuChosen).Tag := CommandFolderProperties;
end;

function TFileDialogFiles.InFolder: Boolean;
begin
  Result := Place.Kind = PlaceFolder;
end;

procedure TFileDialogFiles.PlaceShown;
begin
  inherited PlaceShown;
  FileList.DragEnabled := Place.Kind <> PlaceNetwork;
end;

{ --- Keys -------------------------------------------------------------------------------------- }

procedure TFileDialogFiles.ListActivated(Sender: TControl);
begin
  if FileList.ItemIndex >= 0 then
    ActivateItem(FileList.ItemIndex);
end;

procedure TFileDialogFiles.ListKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord;
  var Handled: Boolean);
var
  Held: LongWord;
begin
  if FileList.IsEditing then
    Exit;
  Held := Modifiers and (ModifierShift or ModifierControl or ModifierAlt);
  Handled := True;
  if (Code = KeyBackspace) and (Held = 0) then
    GoUp
  else if (Code = KeyF2) and (Held = 0) then
    RenameChosen
  else if (Code = KeyDelete) and (Held = 0) then
    DeleteChosen(False)
  else if (Code = KeyDelete) and (Held = ModifierShift) then
    DeleteChosen(True)
  else if (Code = KeyX) and (Held = ModifierControl) then
    CutOrCopyChosen(True)
  else if (Code = KeyC) and (Held = ModifierControl) then
    CutOrCopyChosen(False)
  else if (Code = KeyV) and (Held = ModifierControl) then
    PasteFiles
  else
    Handled := False;
end;

procedure TFileDialogFiles.RefreshPressed(Window: TControlWindow);
begin
  RefreshList;
end;

procedure TFileDialogFiles.BackPressed(Window: TControlWindow);
begin
  GoBack;
end;

procedure TFileDialogFiles.UpPressed(Window: TControlWindow);
begin
  GoUp;
end;

{ --- The context menus ---------------------------------------------------------------------- }

procedure TFileDialogFiles.ListContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
var
  Menu: TMenuItem;
  Index: LongInt;
  CanChange: Boolean;
  Action: TFileListAction;
  Paths: TStringList;
begin
  { The right click chose the item under the pointer (or cleared the
    choice over empty space). }
  CanChange := InFolder;
  if FileList.SelectedCount > 0 then
  begin
    Menu := FItemMenu;
    for Index := 0 to Menu.Count - 1 do
      case Menu[Index].Tag of
        CommandOpen, CommandProperties: Menu[Index].Enabled := FileList.SelectedCount = 1;
        CommandRename: Menu[Index].Enabled := CanChange and (FileList.SelectedCount = 1);
        CommandCut, CommandDelete: Menu[Index].Enabled := CanChange or (Place.Kind = PlaceRecent);
      end;
  end
  else
  begin
    Menu := FSpaceMenu;
    Paths := TStringList.Create;
    try
      for Index := 0 to Menu.Count - 1 do
        case Menu[Index].Tag of
          CommandPaste: Menu[Index].Enabled := CanChange and ClipboardFileList(Action, Paths);
          CommandFolderProperties: Menu[Index].Enabled := CanChange;
        end;
    finally
      Paths.Free;
    end;
    { The view chosen, and New only in a folder. }
    for Index := 0 to Menu[0].Count - 1 do
      Menu[0][Index].Checked := Menu[0][Index].Tag = CommandViewFirst + Ord(View);
    for Index := 0 to Menu.Count - 1 do
      if (Menu[Index].Count = 1) and (Menu[Index][0].Tag = CommandNewFolder) then
        Menu[Index].Enabled := CanChange;
  end;
  ShowPopupMenu(Self, Menu, ScreenLeft + Unscaled(FileList.PixelBounds.Left + X),
    ScreenTop + Unscaled(FileList.PixelBounds.Top + Y));
end;

procedure TFileDialogFiles.ItemMenuChosen(Item: TMenuItem);
begin
  case Item.Tag of
    CommandSelect:
      if FileList.ItemIndex >= 0 then
        ActivateItem(FileList.ItemIndex);
    CommandOpen:
      if FileList.ItemIndex >= 0 then
      begin
        if ItemAt(FileList.ItemIndex).IsFolder then
          ShowFolder(ItemAt(FileList.ItemIndex).Path)
        else if not OpenWithShell(ItemAt(FileList.ItemIndex).Path) then
          ShowMessageBox(Title, 'The file manager could not be started.', MessageOk, SignWarning, Self);
      end;
    CommandCut: CutOrCopyChosen(True);
    CommandCopy: CutOrCopyChosen(False);
    CommandDelete: DeleteChosen(False);
    CommandRename: RenameChosen;
    CommandProperties: ShowProperties;
  end;
end;

procedure TFileDialogFiles.SpaceMenuChosen(Item: TMenuItem);
begin
  case Item.Tag of
    CommandRefresh: RefreshList;
    CommandPaste: PasteFiles;
    CommandNewFolder: CreateNewFolder;
    CommandFolderProperties: ShowProperties;
  else
    if (Item.Tag >= CommandViewFirst) and (Item.Tag <= CommandViewFirst + Ord(High(TFileDialogView))) then
      ApplyView(TFileDialogView(Item.Tag - CommandViewFirst))
    else if (Item.Tag >= CommandSortFirst) and (Item.Tag < CommandSortFirst + DialogColumnCount) then
      FileList.OnColumnClick(FileList, Item.Tag - CommandSortFirst);
  end;
end;

{ --- Renaming and new folders --------------------------------------------------------------- }

procedure TFileDialogFiles.RenameChosen;
begin
  if not InFolder or (FileList.ItemIndex < 0) or not FileList.Selected[FileList.ItemIndex] then
    Exit;
  FileList.EditItem(FileList.ItemIndex, not ItemAt(FileList.ItemIndex).IsFolder);
end;

procedure TFileDialogFiles.ListEdited(Sender: TItemView; Index: LongInt; const NewCaption: string;
  var NameAccepted: Boolean);
var
  Item: TDialogItem;
  Name: string;
  Target: string;
begin
  Item := ItemAt(Index);
  Name := Trim(NewCaption);
  if Name = Item.Name then
    Exit;
  if (Name = '') or (Name = '.') or (Name = '..') or (Pos('/', Name) > 0) then
  begin
    ShowMessageBox(Title, 'A file name cannot be empty, "." or "..", nor contain "/".', MessageOk, SignWarning,
      Self);
    NameAccepted := False;
    Exit;
  end;
  Target := CombinePath(ParentFolderOf(Item.Path), Name);
  if PathExists(PChar(Target)) then
  begin
    ShowMessageBox(Title, 'There is already a file or folder named ' + Name + ' here.', MessageOk, SignWarning, Self);
    NameAccepted := False;
    Exit;
  end;
  if RenamePath(PChar(Item.Path), PChar(Target)) <> ErrorNone then
  begin
    ShowMessageBox(Title, Item.Name + ' cannot be renamed.', MessageOk, SignWarning, Self);
    NameAccepted := False;
    Exit;
  end;
  { The list is read again by the folder's watch; until then the item
    shows the new name. }
  RefreshList;
  Index := RowOfName(Name);
  if Index >= 0 then
  begin
    FileList.ItemIndex := Index;
    FileList.Selected[Index] := True;
  end;
end;

procedure TFileDialogFiles.CreateNewFolder;
var
  Name: string;
  Number: LongInt;
  Index: LongInt;
begin
  if not InFolder then
    Exit;
  Name := NewFolderBaseName;
  Number := 1;
  while PathExists(PChar(CombinePath(Folder, Name))) do
  begin
    Inc(Number);
    Name := NewFolderBaseName + ' (' + IntToStr(Number) + ')';
  end;
  if CreateDirectory(PChar(CombinePath(Folder, Name))) <> ErrorNone then
  begin
    ShowMessageBox(Title, 'A new folder cannot be made in ' + Folder + '.', MessageOk, SignWarning, Self);
    Exit;
  end;
  FNewFolderName := Name;
  RefreshList;
  Index := RowOfName(Name);
  if Index < 0 then
    Exit;
  FileList.ClearSelection;
  FileList.ItemIndex := Index;
  FileList.Selected[Index] := True;
  FileList.EnsureVisible(Index);
  FocusControl(FileList);
  FileList.EditItem(Index, False);
end;

{ --- Deleting, the clipboard, properties ---------------------------------------------------- }

procedure TFileDialogFiles.DeleteChosen(Permanently: Boolean);
var
  Paths: TNameList;
  Question: string;
begin
  Paths := SelectedPaths;
  if Length(Paths) = 0 then
    Exit;
  if Length(Paths) = 1 then
    Question := '"' + LastPartOf(Paths[0]) + '"'
  else
    Question := 'these ' + IntToStr(Length(Paths)) + ' items';
  if Permanently then
    Question := 'Are you sure you want to delete ' + Question + ' for good?'
  else
    Question := 'Are you sure you want to move ' + Question + ' to the recycle bin?';
  if ShowMessageBox(Title, Question, MessageYesNo, SignQuestion, Self) <> ResultYes then
    Exit;
  if not DeleteWithShell(Paths, Permanently) then
    ShowMessageBox(Title, 'The file manager could not be started to delete them.', MessageOk, SignWarning, Self);
end;

procedure TFileDialogFiles.CutOrCopyChosen(Cut: Boolean);
var
  Paths: TNameList;
  List: TStringList;
  Index: LongInt;
begin
  Paths := SelectedPaths;
  if Length(Paths) = 0 then
    Exit;
  List := TStringList.Create;
  try
    for Index := 0 to High(Paths) do
      List.Add(Paths[Index]);
    if Cut then
      SetClipboardFileList(FileListCut, List)
    else
      SetClipboardFileList(FileListCopy, List);
  finally
    List.Free;
  end;
  { Items cut show dimmed until pasted. }
  for Index := 0 to FileList.Count - 1 do
    FileList[Index].Dimmed := (Cut and FileList.Selected[Index]) or ItemAt(Index).Entry.IsHidden;
end;

procedure TFileDialogFiles.PasteFiles;
var
  Action: TFileListAction;
  List: TStringList;
  Paths: array of string;
  Index: LongInt;
begin
  if not InFolder then
    Exit;
  List := TStringList.Create;
  try
    if not ClipboardFileList(Action, List) or (List.Count = 0) then
      Exit;
    Paths := nil;
    SetLength(Paths, List.Count);
    for Index := 0 to List.Count - 1 do
      Paths[Index] := List[Index];
  finally
    List.Free;
  end;
  if not CopyWithShell(Paths, Folder, Action = FileListCut) then
    ShowMessageBox(Title, 'The file manager could not be started to paste them.', MessageOk, SignWarning, Self);
end;

procedure TFileDialogFiles.ShowProperties;
var
  Path: string;
begin
  if FileList.SelectedCount = 1 then
    Path := ItemAt(FileList.ItemIndex).Path
  else if InFolder then
    Path := Folder
  else
    Exit;
  if not ShowShellProperties(Path) then
    ShowMessageBox(Title, 'The file manager could not be started.', MessageOk, SignWarning, Self);
end;

{ --- Dragging ---------------------------------------------------------------------------------- }

procedure TFileDialogFiles.ListStartsDrag(Sender: TItemView; var Data: TDragData);
var
  Paths: TNameList;
  List: TStringList;
  Index: LongInt;
begin
  Paths := SelectedPaths;
  if Length(Paths) = 0 then
    Exit;
  List := TStringList.Create;
  try
    for Index := 0 to High(Paths) do
      List.Add(Paths[Index]);
    Data := TDragData.Create(DragFormatFileList, EncodeFileList(FileListCopy, List), FileList);
  finally
    List.Free;
  end;
end;

{ The folder a drop at (X, Y) goes into: the folder item there (Target
  its index), or the folder shown (Target -1); '' for none. }
function TFileDialogFiles.DropFolderAt(X, Y: LongInt; out Target: LongInt): string;
begin
  Target := FileList.ItemAt(X, Y);
  if (Target >= 0) and ItemAt(Target).IsFolder then
    Exit(ItemAt(Target).Path);
  Target := -1;
  if InFolder then
    Result := Folder
  else
    Result := '';
end;

{ Whether a drop of Paths may go into TargetFolder: not into one of
  them, nor where they are already. }
function MayDropInto(const Paths: TStrings; const TargetFolder: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Paths.Count - 1 do
    if (Paths[Index] = TargetFolder) or (ParentFolderOf(Paths[Index]) = TargetFolder) or
       (Copy(TargetFolder, 1, Length(Paths[Index]) + 1) = Paths[Index] + '/') then
      Exit(False);
  Result := Paths.Count > 0;
end;

function SameVolume(const First, Second: string): Boolean;
var
  FirstInformation: TFileInformation;
  SecondInformation: TFileInformation;
begin
  Result := (GetFileInformation(PChar(First), FirstInformation) = ErrorNone) and
    (GetFileInformation(PChar(Second), SecondInformation) = ErrorNone) and
    (FirstInformation.VolumeNumber = SecondInformation.VolumeNumber);
end;

procedure TFileDialogFiles.ListDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
  var Effect: TDropEffect);
var
  TargetFolder: string;
  Target: LongInt;
  Action: TFileListAction;
  Paths: TStringList;
begin
  Effect := DropNone;
  FileList.DropTarget := -1;
  if Data.Format <> DragFormatFileList then
    Exit;
  TargetFolder := DropFolderAt(X, Y, Target);
  if TargetFolder = '' then
    Exit;
  Paths := TStringList.Create;
  try
    if not DecodeFileList(Data.Text, Action, Paths) or not MayDropInto(Paths, TargetFolder) then
      Exit;
    if (Modifiers and ModifierControl) <> 0 then
      Effect := DropCopy
    else if ((Modifiers and ModifierShift) <> 0) or SameVolume(Paths[0], TargetFolder) then
      Effect := DropMove
    else
      Effect := DropCopy;
  finally
    Paths.Free;
  end;
  FileList.DropTarget := Target;
end;

procedure TFileDialogFiles.ListDragLeave(Sender: TControl);
begin
  FileList.DropTarget := -1;
end;

procedure TFileDialogFiles.ListDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  TargetFolder: string;
  Target: LongInt;
  Action: TFileListAction;
  List: TStringList;
  Paths: array of string;
  Index: LongInt;
begin
  FileList.DropTarget := -1;
  if (Effect = DropNone) or (Data.Format <> DragFormatFileList) then
    Exit;
  TargetFolder := DropFolderAt(X, Y, Target);
  List := TStringList.Create;
  try
    if (TargetFolder = '') or not DecodeFileList(Data.Text, Action, List) or not MayDropInto(List, TargetFolder) then
      Exit;
    Paths := nil;
    SetLength(Paths, List.Count);
    for Index := 0 to List.Count - 1 do
      Paths[Index] := List[Index];
  finally
    List.Free;
  end;
  if not CopyWithShell(Paths, TargetFolder, Effect = DropMove) then
    ShowMessageBox(Title, 'The file manager could not be started to move them.', MessageOk, SignWarning, Self);
end;

end.
