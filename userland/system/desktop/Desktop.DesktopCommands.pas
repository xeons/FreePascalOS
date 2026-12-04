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
  What the desktop's menus, keys and drops do (Desktop.DesktopMenus has
  the menus).

  Opening: a program starts; a folder, the user's files, the computer,
  the network and the recycle bin open in Files; the Control Panel
  starts; any other file opens with its type's program, which Files
  decides (files --open; Open with... is files --open-with, Properties
  files --properties, Send to's compressed folder files --compress). Run
  as administrator runs the program in a terminal through su, which
  asks for the password. File changes go through Desktop.FileActions
  (undone with Ctrl+Z). Screen resolution opens the Control Panel's
  Display page, Personalize its Appearance page (theme and accent; the
  Desktop background page is next to it).

  It says "context ITEM" for a menu item chosen and where the items of
  an open menu are (place desktop-menu-ITEM X Y).
}
unit Desktop.DesktopCommands;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Controls.Window,
  Controls.Menus,
  Controls.DragData,
  Desktop.DesktopItems,
  Desktop.DesktopMenus,
  Desktop.IconView,
  Desktop.FileActions;

type
  TDesktopCommands = class
  private
    FOwner: TControlWindow;
    FView: TDesktopIconView;
    FActions: TDesktopFileActions;
    FMenu: TMenuItem;
    FVolumePaths: TStringArray;
    FTemplatePaths: TStringArray;
    { Where the desktop's menu was opened (logical, the icon area's): new
      items go there. }
    FMenuX: LongInt;
    FMenuY: LongInt;
    function MenuState(OnItem: Boolean): TMenuState;
    procedure Chosen(Item: TMenuItem);
    procedure SubmenuOpened(List: TMenuList);
    procedure TellMenuPlaces(List: TMenuList);
    procedure ShowMenu(Menu: TMenuItem; X, Y: LongInt);
    procedure SelectedPaths(Paths: TStrings);
    procedure OpenItem(const Item: TDesktopItem);
    procedure ShowProperties(const Item: TDesktopItem);
    procedure DeleteSelection(ForGood: Boolean);
    procedure Paste(AsShortcuts: Boolean);
    procedure PlaceAndRename(const Path: string);
    procedure PlaceMade(Made: TStrings; X, Y: LongInt);
    procedure ChangeOptions(Command: TDesktopCommand);
    procedure NewShortcut;
    procedure SendTo(Command: TDesktopCommand; Number: LongInt);
  public
    constructor Create(AOwner: TControlWindow; AView: TDesktopIconView);
    destructor Destroy; override;
    procedure Run(Command: TDesktopCommand; Number: LongInt = 0);
    { The menu of the selection (OnItem) or of the desktop at (X, Y),
      pixels of the view. }
    procedure OpenMenu(OnItem: Boolean; X, Y: LongInt);
    procedure OpenSelection;
    { A key the view did not take; True if it was a command's. }
    function HandleKey(Code, Modifiers: LongWord): Boolean;
    procedure Renamed(Index: LongInt; const NewName: string);
    procedure DropFiles(Paths: TStrings; Target: LongInt; Effect: TDropEffect; X, Y: LongInt);
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Sys.Volumes,
  Windowing.Theme,
  Windowing.Windows,
  Windowing.Connection,
  Controls.Keys,
  Controls.Text,
  Controls.FileLists,
  Controls.FileNames,
  Controls.Dialogs,
  Controls.MessageBoxes,
  Desktop.DesktopFolder,
  Desktop.IconArrangement,
  Desktop.IconSettings,
  Desktop.IconSettingsDialog,
  Desktop.ShortcutWizard,
  Desktop.Programs,
  Desktop.Report;

const
  { At most this many items open at once (a large selection does not
    start dozens of programs). }
  MostOpened = 8;
  SuPath = '/bin/su';
  TerminalCommand = 'terminal';
  FilesCommand = 'files';
  NewTextName = 'New text document.txt';
  NewMarkdownName = 'New document.md';
  NewWebPageName = 'New web page.html';
  NewWebPageText = '<!DOCTYPE html>'#10'<html>'#10'<head>'#10'<meta charset="utf-8">'#10 +
    '<title>New web page</title>'#10'</head>'#10'<body>'#10'</body>'#10'</html>'#10;

constructor TDesktopCommands.Create(AOwner: TControlWindow; AView: TDesktopIconView);
begin
  inherited Create;
  FOwner := AOwner;
  FView := AView;
  FActions := TDesktopFileActions.Create;
end;

destructor TDesktopCommands.Destroy;
begin
  FMenu.Free;
  FActions.Free;
  inherited Destroy;
end;

procedure TDesktopCommands.SelectedPaths(Paths: TStrings);
begin
  FView.SelectedPaths(Paths);
end;

{ The removable drives (Send to) and ~/Templates' files (New). }
function ListVolumes(out Paths: TStringArray): TStringArray;
var
  Index: LongInt;
  Volume: TVolumeDescription;
  Name: string;
begin
  Result := nil;
  Paths := nil;
  Index := 0;
  while GetVolumeDescription(Index, Volume) do
  begin
    Inc(Index);
    if not Volume.IsRemovable or Volume.IsReadOnly then
      Continue;
    Name := StrPas(@Volume.VolumeLabel[0]);
    if Name = '' then
      Name := StrPas(@Volume.Name[0]);
    Insert(Name, Result, Length(Result));
    Insert(StrPas(@Volume.MountPoint[0]), Paths, Length(Paths));
  end;
end;

function ListTemplates(out Paths: TStringArray): TStringArray;
var
  Folder: string;
  Handle: Int64;
  Entry: TDirectoryEntry;
  Name: string;
begin
  Result := nil;
  Paths := nil;
  Folder := CombinePath(HomeFolder, 'Templates');
  Handle := OpenFile(PChar(Folder), OpenRead);
  if Handle < 0 then
    Exit;
  while ReadDirectoryEntry(Handle, Entry) do
  begin
    Name := StrPas(@Entry.Name[0]);
    if (Name = '') or (Name[1] = '.') or (Entry.Kind <> KindFile) then
      Continue;
    Insert(ChangeFileExt(Name, ''), Result, Length(Result));
    Insert(CombinePath(Folder, Name), Paths, Length(Paths));
  end;
  CloseFile(Handle);
end;

function TDesktopCommands.MenuState(OnItem: Boolean): TMenuState;
var
  Indices: TLongIntArray;
  Index: LongInt;
begin
  Result := Default(TMenuState);
  Result.Options := FView.Options;
  Result.CanPaste := ClipboardHoldsFileList;
  if FActions.CanUndo then
    Result.UndoText := FActions.UndoText;
  if FActions.CanRedo then
    Result.RedoText := FActions.RedoText;
  Result.Volumes := ListVolumes(FVolumePaths);
  Result.Templates := ListTemplates(FTemplatePaths);
  if not OnItem then
    Exit;
  Indices := FView.SelectedIndices;
  Result.Count := Length(Indices);
  if FView.FocusedIndex >= 0 then
    Result.Item := FView.Items[FView.FocusedIndex]
  else if Length(Indices) > 0 then
    Result.Item := FView.Items[Indices[0]];
  Result.AllFiles := Length(Indices) > 0;
  for Index := 0 to High(Indices) do
    if not IsFileItem(FView.Items[Indices[Index]]) then
      Result.AllFiles := False;
end;

function PlaceName(const Text: string): string;
begin
  Result := LowerCase(StringReplace(StringReplace(TextWithoutMnemonic(Text), ' ', '-', [rfReplaceAll]), '.',
    '', [rfReplaceAll]));
end;

procedure TDesktopCommands.TellMenuPlaces(List: TMenuList);
var
  Window: TWindow;
  Index: LongInt;
begin
  Window := TWindow(List.Host.OwnerWindow);
  Window.PrepareToReceive;
  for Index := 0 to List.Menu.Count - 1 do
    if not List.Menu[Index].IsSeparator then
      SayPlace('desktop-menu-' + PlaceName(List.Menu[Index].Text), Window, Scaled(40),
        Scaled(PopupMenuItemTop(List.Menu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TDesktopCommands.SubmenuOpened(List: TMenuList);
begin
  TellMenuPlaces(List);
end;

procedure TDesktopCommands.ShowMenu(Menu: TMenuItem; X, Y: LongInt);
var
  Index: LongInt;
  List: TMenuList;
begin
  FreeAndNil(FMenu);
  FMenu := Menu;
  for Index := 0 to FMenu.AllCount - 1 do
    if FMenu.AllItems[Index].Count > 0 then
      FMenu.AllItems[Index].OnOpened := @SubmenuOpened;
  List := ShowPopupMenu(FOwner, FMenu, FOwner.ScreenLeft + Unscaled(X), FOwner.ScreenTop + Unscaled(Y));
  TellMenuPlaces(List);
end;

procedure TDesktopCommands.OpenMenu(OnItem: Boolean; X, Y: LongInt);
begin
  FMenuX := Unscaled(X) - FView.IconArea.Left;
  FMenuY := Unscaled(Y) - FView.IconArea.Top;
  if OnItem then
  begin
    Say('desktop-menu item');
    ShowMenu(BuildItemMenu(MenuState(True), @Chosen), X, Y);
  end
  else
  begin
    Say('desktop-menu desktop');
    ShowMenu(BuildDesktopMenu(MenuState(False), @Chosen), X, Y);
  end;
end;

procedure TDesktopCommands.Chosen(Item: TMenuItem);
begin
  Say('context ' + PlaceName(Item.Text));
  Run(CommandOfTag(Item.Tag), NumberOfTag(Item.Tag));
end;

{ --- opening --- }

procedure OpenInFiles(const Place: string);
begin
  StartCommand(FilesCommand, Place, 'Files');
end;

procedure TDesktopCommands.OpenItem(const Item: TDesktopItem);
begin
  case Item.Kind of
    DesktopItemComputer: OpenInFiles('Computer');
    DesktopItemHome: OpenInFiles(Item.Path);
    DesktopItemNetwork: OpenInFiles('Network');
    DesktopItemTrash: OpenInFiles('Recycle bin');
    DesktopItemControlPanel: StartCommand('controlpanel', '', 'Control Panel');
    DesktopItemProgram: StartDesktopProgram(Item.ProgramIndex);
    DesktopItemFolder: OpenInFiles(Item.Path);
  else
    if Item.Executable then
      StartCommandWith(Item.Path, [], Item.Caption)
    else
      StartCommandWith(FilesCommand, ['--open', Item.Path], 'Files');
  end;
end;

procedure TDesktopCommands.OpenSelection;
var
  Indices: TLongIntArray;
  Index: LongInt;
begin
  Indices := FView.SelectedIndices;
  for Index := 0 to High(Indices) do
    if Index < MostOpened then
      OpenItem(FView.Items[Indices[Index]]);
end;

procedure TDesktopCommands.ShowProperties(const Item: TDesktopItem);
begin
  case Item.Kind of
    DesktopItemComputer: StartCommand('sysinfo', '', 'System information');
    DesktopItemNetwork: StartCommand('controlpanel', 'network', 'Control Panel');
    DesktopItemTrash, DesktopItemControlPanel: OpenItem(Item);
    DesktopItemHome, DesktopItemProgram, DesktopItemFolder, DesktopItemFile:
      StartCommandWith(FilesCommand, ['--properties', Item.Path], 'Files');
  end;
end;

{ A shortcut's target as an absolute path. }
function TargetOf(const Item: TDesktopItem): string;
begin
  Result := Item.LinkTarget;
  if (Result <> '') and (Result[1] <> '/') then
    Result := CombinePath(ParentFolderOf(Item.Path), Result);
end;

{ --- files --- }

procedure TDesktopCommands.PlaceMade(Made: TStrings; X, Y: LongInt);
var
  Names: TStringList;
  Index: LongInt;
begin
  if X < 0 then
    Exit;
  Names := TStringList.Create;
  try
    for Index := 0 to Made.Count - 1 do
      if ParentFolderOf(Made[Index]) = DesktopFolderPath then
        Names.Add(LastPartOf(Made[Index]));
    if Names.Count > 0 then
      FView.PlaceComing(Names, X, Y);
  finally
    Names.Free;
  end;
end;

procedure TDesktopCommands.PlaceAndRename(const Path: string);
var
  Made: TStringList;
begin
  if Path = '' then
    Exit;
  Made := TStringList.Create;
  try
    Made.Add(Path);
    PlaceMade(Made, FMenuX, FMenuY);
  finally
    Made.Free;
  end;
  FView.Reload;
  FView.SelectKey(FileItemKey(LastPartOf(Path)));
  FView.BeginRename(FView.FocusedIndex);
end;

procedure TDesktopCommands.DeleteSelection(ForGood: Boolean);
var
  Paths: TStringList;
  Question: string;
begin
  Paths := TStringList.Create;
  try
    SelectedPaths(Paths);
    if Paths.Count = 0 then
      Exit;
    if Paths.Count = 1 then
      Question := '"' + LastPartOf(Paths[0]) + '"'
    else
      Question := IntToStr(Paths.Count) + ' items';
    if ForGood then
    begin
      Say('asking delete ' + IntToStr(Paths.Count));
      if ShowMessageBox('Delete', 'Delete ' + Question + ' for good?'#10'This cannot be undone.', MessageYesNo,
        SignWarning) <> ResultYes then
        Exit;
      FActions.DeleteForGood(Paths);
    end
    else
      FActions.Trash(Paths);
  finally
    Paths.Free;
  end;
  FView.Reload;
end;

procedure TDesktopCommands.Paste(AsShortcuts: Boolean);
var
  Paths: TStringList;
  Made: TStringList;
  Action: TFileListAction;
begin
  Paths := TStringList.Create;
  Made := TStringList.Create;
  try
    if not ClipboardFileList(Action, Paths) or (Paths.Count = 0) then
      Exit;
    if AsShortcuts then
      FActions.LinkInto(Paths, DesktopFolderPath, Made)
    else if Action = FileListCut then
    begin
      FActions.MoveInto(Paths, DesktopFolderPath, Made);
      { What was cut is where it goes now: nothing left to paste. }
      SetClipboardFileList(FileListCopy, Made);
      FView.SetCutPaths(nil);
    end
    else
      FActions.CopyInto(Paths, DesktopFolderPath, Made);
    PlaceMade(Made, FMenuX, FMenuY);
  finally
    Made.Free;
    Paths.Free;
  end;
  FView.Reload;
end;

procedure TDesktopCommands.NewShortcut;
var
  Target: string;
  Name: string;
  Path: string;
  Error: LongInt;
begin
  if not AskForShortcut(Target, Name) then
    Exit;
  Path := CombinePath(DesktopFolderPath, FreeNameIn(DesktopFolderPath, Name, True));
  Error := CreateSymbolicLink(PChar(Target), PChar(Path));
  if Error <> ErrorNone then
  begin
    ShowMessageBox('Create shortcut', 'The shortcut could not be made.', MessageOk, SignError);
    Exit;
  end;
  Say('new-shortcut ' + LastPartOf(Path) + ' ' + Target);
  FView.Reload;
end;

procedure TDesktopCommands.SendTo(Command: TDesktopCommand; Number: LongInt);
var
  Paths: TStringList;
  Arguments: array of string;
  Index: LongInt;
begin
  Paths := TStringList.Create;
  try
    SelectedPaths(Paths);
    if Paths.Count = 0 then
      Exit;
    case Command of
      CommandSendToCompressed:
        begin
          Arguments := nil;
          Insert('--compress', Arguments, 0);
          for Index := 0 to Paths.Count - 1 do
            Insert(Paths[Index], Arguments, Length(Arguments));
          StartCommandWith(FilesCommand, Arguments, 'Files');
        end;
      CommandSendToDesktop:
        FActions.LinkInto(Paths, DesktopFolderPath);
      CommandSendToDocuments:
        FActions.CopyInto(Paths, CombinePath(HomeFolder, 'Documents'));
      CommandSendToVolume:
        if (Number >= 0) and (Number <= High(FVolumePaths)) then
          FActions.CopyInto(Paths, FVolumePaths[Number]);
    end;
  finally
    Paths.Free;
  end;
  FView.Reload;
end;

procedure TDesktopCommands.ChangeOptions(Command: TDesktopCommand);
var
  Options: TDesktopIconOptions;
begin
  Options := FView.Options;
  case Command of
    CommandViewLarge: Options.IconSize := LargeDesktopIconSize;
    CommandViewMedium: Options.IconSize := MediumDesktopIconSize;
    CommandViewSmall: Options.IconSize := SmallDesktopIconSize;
    CommandAutoArrange: Options.AutoArrange := not Options.AutoArrange;
    CommandAlignToGrid: Options.AlignToGrid := not Options.AlignToGrid;
    CommandShowIcons: Options.ShowIcons := not Options.ShowIcons;
  end;
  Say('icon-size ' + IntToStr(Options.IconSize));
  FView.SetOptions(Options);
  if Command = CommandAlignToGrid then
    if Options.AlignToGrid then
      FView.AlignNow;
  WriteDesktopIconOptions(Options);
end;

procedure TDesktopCommands.Run(Command: TDesktopCommand; Number: LongInt);
var
  Paths: TStringList;
  Index: LongInt;
  Item: TDesktopItem;
  Options: TDesktopIconOptions;
  Icons: TSystemIcons;
begin
  Index := FView.FocusedIndex;
  if Index >= 0 then
    Item := FView.Items[Index]
  else
    Item := Default(TDesktopItem);
  case Command of
    CommandOpen: OpenSelection;
    CommandOpenWith:
      if Index >= 0 then
        StartCommandWith(FilesCommand, ['--open-with', Item.Path], 'Files');
    CommandRunAsAdministrator:
      if Index >= 0 then
        StartCommandWith(TerminalCommand, ['-e', SuPath, '--', '-c', Item.Path], 'Terminal');
    CommandOpenFileLocation:
      if (Index >= 0) and Item.IsLink then
        OpenInFiles(ParentFolderOf(TargetOf(Item)));
    CommandSendToCompressed, CommandSendToDesktop, CommandSendToDocuments, CommandSendToVolume:
      SendTo(Command, Number);
    CommandCut, CommandCopy:
      begin
        Paths := TStringList.Create;
        try
          SelectedPaths(Paths);
          if Paths.Count = 0 then
            Exit;
          if Command = CommandCut then
          begin
            SetClipboardFileList(FileListCut, Paths);
            FView.SetCutPaths(Paths);
            Say('clipboard cut ' + IntToStr(Paths.Count));
          end
          else
          begin
            SetClipboardFileList(FileListCopy, Paths);
            FView.SetCutPaths(nil);
            Say('clipboard copy ' + IntToStr(Paths.Count));
          end;
        finally
          Paths.Free;
        end;
      end;
    CommandCreateShortcut:
      begin
        Paths := TStringList.Create;
        try
          SelectedPaths(Paths);
          FActions.LinkInto(Paths, DesktopFolderPath);
        finally
          Paths.Free;
        end;
        FView.Reload;
      end;
    CommandDelete: DeleteSelection((HeldModifiers and ModifierShift) <> 0);
    CommandRename: FView.BeginRename(Index);
    CommandProperties:
      if Index >= 0 then
        ShowProperties(Item);
    CommandEmptyTrash:
      begin
        Say('asking empty');
        if ShowMessageBox('Empty recycle bin', 'Delete everything in the recycle bin for good?', MessageYesNo,
          SignWarning) = ResultYes then
        begin
          FActions.EmptyTrash;
          FView.Reload;
        end;
      end;
    CommandManage: StartCommand('taskmanager', '', 'Task Manager');
    CommandViewLarge, CommandViewMedium, CommandViewSmall, CommandAutoArrange, CommandAlignToGrid, CommandShowIcons:
      ChangeOptions(Command);
    CommandSortByName, CommandSortBySize, CommandSortByType, CommandSortByDate:
      begin
        Options := FView.Options;
        Options.SortKey := TDesktopSortKey(Ord(Command) - Ord(CommandSortByName));
        FView.SortNow(Options.SortKey);
        WriteDesktopIconOptions(Options);
        Say('sorted ' + SortKeyNames[Options.SortKey]);
      end;
    CommandRefresh: FView.Reload;
    CommandPaste: Paste(False);
    CommandPasteShortcut: Paste(True);
    CommandUndo:
      begin
        FActions.Undo;
        FView.Reload;
      end;
    CommandRedo:
      begin
        FActions.Redo;
        FView.Reload;
      end;
    CommandNewFolder: PlaceAndRename(FActions.NewFolder(DesktopFolderPath, 'New folder'));
    CommandNewShortcut: NewShortcut;
    CommandNewTextDocument: PlaceAndRename(FActions.NewFile(DesktopFolderPath, NewTextName, ''));
    CommandNewMarkdownDocument: PlaceAndRename(FActions.NewFile(DesktopFolderPath, NewMarkdownName, ''));
    CommandNewWebPage: PlaceAndRename(FActions.NewFile(DesktopFolderPath, NewWebPageName, NewWebPageText));
    CommandNewFromTemplate:
      if (Number >= 0) and (Number <= High(FTemplatePaths)) then
        PlaceAndRename(FActions.NewFromTemplate(DesktopFolderPath, LastPartOf(FTemplatePaths[Number]),
          FTemplatePaths[Number]));
    CommandIconSettings:
      begin
        Options := FView.Options;
        Icons := Options.SystemIcons;
        if AskSystemIcons(Icons) then
        begin
          Options.SystemIcons := Icons;
          FView.SetOptions(Options);
          WriteDesktopIconOptions(Options);
        end;
      end;
    CommandScreenResolution: StartCommand('controlpanel', 'display', 'Control Panel');
    CommandPersonalize: StartCommand('controlpanel', 'appearance', 'Control Panel');
  end;
end;

function TDesktopCommands.HandleKey(Code, Modifiers: LongWord): Boolean;
var
  Control: Boolean;
  Shift: Boolean;
begin
  Result := True;
  Control := (Modifiers and ModifierControl) <> 0;
  Shift := (Modifiers and ModifierShift) <> 0;
  if Code = KeyF2 then
    Run(CommandRename)
  else if Code = KeyDelete then
    DeleteSelection(Shift)
  else if Code = KeyF5 then
    Run(CommandRefresh)
  else if IsEnterKey(Code) and ((Modifiers and ModifierAlt) <> 0) then
    Run(CommandProperties)
  else if Control and Shift and (Code = KeyN) then
  begin
    FMenuX := -1;
    FMenuY := -1;
    Run(CommandNewFolder);
  end
  else if Control and (Code = KeyC) then
    Run(CommandCopy)
  else if Control and (Code = KeyX) then
    Run(CommandCut)
  else if Control and (Code = KeyV) then
    Run(CommandPaste)
  else if Control and (Code = KeyZ) then
    Run(CommandUndo)
  else if Control and (Code = KeyY) then
    Run(CommandRedo)
  else
    Result := False;
end;

procedure TDesktopCommands.Renamed(Index: LongInt; const NewName: string);
var
  Path: string;
  Places: TStringList;
begin
  if (Index < 0) or (Index > High(FView.Items)) then
    Exit;
  Path := FActions.Rename(FView.Items[Index].Path, NewName);
  if Path = '' then
    Exit;
  { The icon stays where it was. }
  Places := TStringList.Create;
  try
    Places.Add(NewName);
    FView.PlaceComing(Places, FView.ItemPoint(Index).X, FView.ItemPoint(Index).Y);
  finally
    Places.Free;
  end;
  FView.Reload;
  FView.SelectKey(FileItemKey(NewName));
end;

procedure TDesktopCommands.DropFiles(Paths: TStrings; Target: LongInt; Effect: TDropEffect; X, Y: LongInt);
var
  Folder: string;
  Made: TStringList;
  Item: TDesktopItem;
  Index: LongInt;
begin
  Folder := DesktopFolderPath;
  if Target >= 0 then
  begin
    Item := FView.Items[Target];
    case Item.Kind of
      DesktopItemTrash:
        begin
          FActions.Trash(Paths);
          FView.Reload;
          Exit;
        end;
      DesktopItemProgram:
        begin
          for Index := 0 to Paths.Count - 1 do
            if Index < 4 then
            begin
              Say('dropped ' + DesktopPrograms[Item.ProgramIndex].Command + ' ' + Paths[Index]);
              StartCommand(DesktopPrograms[Item.ProgramIndex].Command, Paths[Index], Item.Caption);
            end;
          Exit;
        end;
      DesktopItemFolder, DesktopItemHome:
        Folder := Item.Path;
    else
      if Item.Executable then
      begin
        for Index := 0 to Paths.Count - 1 do
          if Index < 4 then
            StartCommandWith(Item.Path, [Paths[Index]], Item.Caption);
        Exit;
      end;
    end;
  end;
  Made := TStringList.Create;
  try
    case Effect of
      DropMove: FActions.MoveInto(Paths, Folder, Made);
      DropCopy: FActions.CopyInto(Paths, Folder, Made);
      DropLink: FActions.LinkInto(Paths, Folder, Made);
    end;
    if Target < 0 then
      PlaceMade(Made, X, Y);
  finally
    Made.Free;
  end;
  FView.Reload;
end;

end.
