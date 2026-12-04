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
  The desktop's context menus, built for what was right-clicked; each
  item carries its command (Tag: the command, and a number for those that
  have several, as Send to's drives and New's templates).

  The desktop's own (a right click on the wallpaper): View (Large,
  Medium and Small icons, Auto arrange icons, Align icons to grid, Show
  desktop icons), Sort by (Name, Size, Item type, Date modified),
  Refresh, Paste, Paste shortcut, Undo and Redo (with what they undo),
  New (Folder, Shortcut, Text document, Markdown document, Web page and
  the files in ~/Templates), Desktop icon settings, Screen resolution
  and Personalize.

  An item's (the selection's): Open in bold (or Empty recycle bin's
  and the system icons' own), Open with..., Run as administrator for a
  program, Open file location for a shortcut, Send to (Compressed (zipped)
  folder, Desktop (create shortcut), Documents and each removable drive),
  Cut, Copy, Create shortcut, Delete, Rename and Properties; the
  computer's Manage, the recycle bin's Empty recycle bin.
}
unit Desktop.DesktopMenus;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Controls.Menus,
  Desktop.DesktopItems,
  Desktop.IconSettings;

type
  TDesktopCommand = (CommandNone, CommandOpen, CommandOpenWith, CommandRunAsAdministrator, CommandOpenFileLocation,
    CommandSendToCompressed, CommandSendToDesktop, CommandSendToDocuments, CommandSendToVolume, CommandCut,
    CommandCopy, CommandCreateShortcut, CommandDelete, CommandRename, CommandProperties, CommandEmptyTrash,
    CommandManage, CommandViewLarge, CommandViewMedium, CommandViewSmall, CommandAutoArrange, CommandAlignToGrid,
    CommandShowIcons, CommandSortByName, CommandSortBySize, CommandSortByType, CommandSortByDate, CommandRefresh,
    CommandPaste, CommandPasteShortcut, CommandUndo, CommandRedo, CommandNewFolder, CommandNewShortcut,
    CommandNewTextDocument, CommandNewMarkdownDocument, CommandNewWebPage, CommandNewFromTemplate,
    CommandIconSettings, CommandScreenResolution, CommandPersonalize);

  { What the menus need to know of the moment. }
  TMenuState = record
    Options: TDesktopIconOptions;
    CanPaste: Boolean;
    UndoText: string;
    RedoText: string;
    { The selection: how many, and the one right-clicked. }
    Count: LongInt;
    Item: TDesktopItem;
    AllFiles: Boolean;
    { The removable drives' names and the templates' (Send to, New). }
    Volumes: TStringArray;
    Templates: TStringArray;
  end;

const
  { The number in a Tag: Tag div TagNumberStep. }
  TagNumberStep = 256;

function CommandOfTag(Tag: PtrInt): TDesktopCommand;
function NumberOfTag(Tag: PtrInt): LongInt;
{ The menus; OnChosen is each item's OnClick. }
function BuildDesktopMenu(const State: TMenuState; OnChosen: TMenuItemEvent): TMenuItem;
function BuildItemMenu(const State: TMenuState; OnChosen: TMenuItemEvent): TMenuItem;

implementation

function CommandOfTag(Tag: PtrInt): TDesktopCommand;
begin
  Result := TDesktopCommand(Tag mod TagNumberStep);
end;

function NumberOfTag(Tag: PtrInt): LongInt;
begin
  Result := Tag div TagNumberStep;
end;

function AddCommand(Menu: TMenuItem; const Text: string; Command: TDesktopCommand; OnChosen: TMenuItemEvent;
  Number: LongInt = 0; const Shortcut: string = ''): TMenuItem;
begin
  Result := Menu.Add(Text, OnChosen, Shortcut);
  Result.Tag := Ord(Command) + Number * TagNumberStep;
end;

function BuildDesktopMenu(const State: TMenuState; OnChosen: TMenuItemEvent): TMenuItem;
var
  View: TMenuItem;
  Sort: TMenuItem;
  New: TMenuItem;
  Item: TMenuItem;
  Index: LongInt;
begin
  Result := TMenuItem.Create('');
  View := Result.Add('&View');
  Item := AddCommand(View, '&Large icons', CommandViewLarge, OnChosen);
  Item.Checked := State.Options.IconSize >= 48;
  Item.CheckMark := MenuCheckDot;
  Item := AddCommand(View, '&Medium icons', CommandViewMedium, OnChosen);
  Item.Checked := (State.Options.IconSize >= 24) and (State.Options.IconSize < 48);
  Item.CheckMark := MenuCheckDot;
  Item := AddCommand(View, '&Small icons', CommandViewSmall, OnChosen);
  Item.Checked := State.Options.IconSize < 24;
  Item.CheckMark := MenuCheckDot;
  View.AddSeparator;
  Item := AddCommand(View, '&Auto arrange icons', CommandAutoArrange, OnChosen);
  Item.Checked := State.Options.AutoArrange;
  Item.CheckMark := MenuCheckTick;
  Item := AddCommand(View, 'A&lign icons to grid', CommandAlignToGrid, OnChosen);
  Item.Checked := State.Options.AlignToGrid;
  Item.CheckMark := MenuCheckTick;
  View.AddSeparator;
  Item := AddCommand(View, 'Show &desktop icons', CommandShowIcons, OnChosen);
  Item.Checked := State.Options.ShowIcons;
  Item.CheckMark := MenuCheckTick;
  Sort := Result.Add('S&ort by');
  AddCommand(Sort, '&Name', CommandSortByName, OnChosen);
  AddCommand(Sort, '&Size', CommandSortBySize, OnChosen);
  AddCommand(Sort, '&Item type', CommandSortByType, OnChosen);
  AddCommand(Sort, '&Date modified', CommandSortByDate, OnChosen);
  AddCommand(Result, 'R&efresh', CommandRefresh, OnChosen, 0, 'F5');
  Result.AddSeparator;
  AddCommand(Result, '&Paste', CommandPaste, OnChosen, 0, 'Ctrl+V').Enabled := State.CanPaste;
  AddCommand(Result, 'Paste &shortcut', CommandPasteShortcut, OnChosen).Enabled := State.CanPaste;
  if State.UndoText <> '' then
    AddCommand(Result, '&' + State.UndoText, CommandUndo, OnChosen, 0, 'Ctrl+Z');
  if State.RedoText <> '' then
    AddCommand(Result, State.RedoText, CommandRedo, OnChosen, 0, 'Ctrl+Y');
  Result.AddSeparator;
  New := Result.Add('Ne&w');
  AddCommand(New, '&Folder', CommandNewFolder, OnChosen, 0, 'Ctrl+Shift+N');
  AddCommand(New, '&Shortcut', CommandNewShortcut, OnChosen);
  New.AddSeparator;
  AddCommand(New, '&Text document', CommandNewTextDocument, OnChosen);
  AddCommand(New, '&Markdown document', CommandNewMarkdownDocument, OnChosen);
  AddCommand(New, '&Web page', CommandNewWebPage, OnChosen);
  for Index := 0 to High(State.Templates) do
    AddCommand(New, State.Templates[Index], CommandNewFromTemplate, OnChosen, Index);
  Result.AddSeparator;
  AddCommand(Result, 'Desktop &icon settings', CommandIconSettings, OnChosen);
  AddCommand(Result, 'Screen resol&ution', CommandScreenResolution, OnChosen);
  AddCommand(Result, 'Pe&rsonalize', CommandPersonalize, OnChosen);
end;

function BuildItemMenu(const State: TMenuState; OnChosen: TMenuItemEvent): TMenuItem;
var
  SendTo: TMenuItem;
  Index: LongInt;
  Kind: TDesktopItemKind;
begin
  Result := TMenuItem.Create('');
  Kind := State.Item.Kind;
  AddCommand(Result, '&Open', CommandOpen, OnChosen).IsDefault := True;
  if Kind = DesktopItemTrash then
  begin
    AddCommand(Result, 'Empty recycle &bin', CommandEmptyTrash, OnChosen);
    Exit;
  end;
  if Kind = DesktopItemComputer then
  begin
    AddCommand(Result, 'Mana&ge', CommandManage, OnChosen);
    Result.AddSeparator;
    AddCommand(Result, 'P&roperties', CommandProperties, OnChosen);
    Exit;
  end;
  if IsSystemItem(State.Item) then
  begin
    Result.AddSeparator;
    AddCommand(Result, 'P&roperties', CommandProperties, OnChosen);
    Exit;
  end;
  if (State.Count = 1) and (Kind = DesktopItemFile) and not State.Item.Executable then
    AddCommand(Result, 'Open wit&h...', CommandOpenWith, OnChosen);
  if (State.Count = 1) and ((Kind = DesktopItemProgram) or State.Item.Executable) then
    AddCommand(Result, 'Run as &administrator', CommandRunAsAdministrator, OnChosen);
  if (State.Count = 1) and State.Item.IsLink then
    AddCommand(Result, 'Open file &location', CommandOpenFileLocation, OnChosen);
  if State.AllFiles then
  begin
    Result.AddSeparator;
    SendTo := Result.Add('Se&nd to');
    AddCommand(SendTo, '&Compressed (zipped) folder', CommandSendToCompressed, OnChosen);
    AddCommand(SendTo, '&Desktop (create shortcut)', CommandSendToDesktop, OnChosen);
    AddCommand(SendTo, 'D&ocuments', CommandSendToDocuments, OnChosen);
    for Index := 0 to High(State.Volumes) do
      AddCommand(SendTo, State.Volumes[Index], CommandSendToVolume, OnChosen, Index);
    Result.AddSeparator;
    AddCommand(Result, 'Cu&t', CommandCut, OnChosen, 0, 'Ctrl+X');
    AddCommand(Result, '&Copy', CommandCopy, OnChosen, 0, 'Ctrl+C');
    Result.AddSeparator;
    AddCommand(Result, 'Create &shortcut', CommandCreateShortcut, OnChosen);
    AddCommand(Result, '&Delete', CommandDelete, OnChosen, 0, 'Delete');
    AddCommand(Result, 'Rena&me', CommandRename, OnChosen, 0, 'F2').Enabled := State.Count = 1;
  end;
  Result.AddSeparator;
  AddCommand(Result, 'P&roperties', CommandProperties, OnChosen, 0, 'Alt+Enter');
end;

end.
