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
  The desktop's items read from the system: the user's Desktop folder
  (~/Desktop, made if missing; names starting with a dot left out), the
  system's icons the user chose and the installed programs.

  A file is described by what it is (a symbolic link by what it points
  to, as a shortcut): its size, when it was changed, a word for its type
  ("Text document", "PNG picture", "Shortcut") and the icon theme's
  picture for it (Controls.FileTypeIcons).
}
unit Desktop.DesktopFolder;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.DesktopItems;

{ ~/Desktop. }
function DesktopFolderPath: string;
{ The user's home folder. }
function HomeFolder: string;
{ Every item the desktop shows, in no order. }
function ReadDesktopItems(SystemIcons: TSystemIcons): TDesktopItems;
{ Describes the file at Path as a desktop item (False if it is gone). }
function DescribeDesktopFile(const Path: string; out Item: TDesktopItem): Boolean;
{ A word for a file's type. }
function TypeTextOf(const Name: string; IsFolder, IsLink, Executable: Boolean): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Environment,
  Util.Trash,
  Controls.Icons,
  Controls.FileNames,
  Controls.FileTypeIcons,
  Desktop.Programs;

const
  ExecuteBits = $49;

function HomeFolder: string;
begin
  Result := GetVariable('HOME');
  if Result = '' then
    Result := '/';
end;

function DesktopFolderPath: string;
begin
  Result := CombinePath(HomeFolder, 'Desktop');
  if not PathExists(PChar(Result)) then
    CreateDirectory(PChar(Result));
end;

function TypeTextOf(const Name: string; IsFolder, IsLink, Executable: Boolean): string;
var
  Extension: string;
begin
  if IsLink then
    Exit('Shortcut');
  if IsFolder then
    Exit('Folder');
  Extension := LowerCase(ExtractFileExt(Name));
  if (Extension <> '') and (Extension[1] = '.') then
    Delete(Extension, 1, 1);
  case Extension of
    'txt', 'text', 'log': Result := 'Text document';
    'md', 'markdown': Result := 'Markdown document';
    'html', 'htm': Result := 'Web page';
    'png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp', 'tga', 'qoi', 'jxl', 'avif': Result := UpperCase(Extension) + ' picture';
    'svg': Result := 'SVG drawing';
    'zip': Result := 'Compressed folder';
    'tar', 'gz', 'tgz', 'zst': Result := 'Archive';
    'pdf': Result := 'PDF document';
    'wav', 'mp3', 'ogg', 'flac', 'opus': Result := UpperCase(Extension) + ' sound';
    'mp4', 'webm', 'mkv', 'ivf': Result := UpperCase(Extension) + ' video';
    'pas', 'pp', 'inc': Result := 'Pascal source';
    'c', 'h': Result := 'C source';
    'json': Result := 'JSON file';
    'toml', 'ini', 'conf': Result := 'Settings file';
    '':
      if Executable then
        Result := 'Program'
      else
        Result := 'File';
  else
    Result := UpperCase(Extension) + ' file';
  end;
end;

function DescribeDesktopFile(const Path: string; out Item: TDesktopItem): Boolean;
var
  Information: TFileInformation;
  Followed: TFileInformation;
  Target: string;
  IsFolder: Boolean;
begin
  Item := Default(TDesktopItem);
  Item.ProgramIndex := -1;
  Result := GetLinkInformation(PChar(Path), Information) = ErrorNone;
  if not Result then
    Exit;
  Item.Path := Path;
  Item.Caption := LastPartOf(Path);
  Item.Key := FileItemKey(Item.Caption);
  Item.IsLink := Information.Kind = KindSymbolicLink;
  if Item.IsLink then
  begin
    if ReadLinkTarget(Path, Target) = ErrorNone then
      Item.LinkTarget := Target;
    if GetFileInformation(PChar(Path), Followed) = ErrorNone then
      Information := Followed
    else
      Item.IsBrokenLink := True;
  end;
  IsFolder := (Information.Kind = KindDirectory) and not Item.IsBrokenLink;
  if IsFolder then
    Item.Kind := DesktopItemFolder
  else
    Item.Kind := DesktopItemFile;
  Item.Executable := not IsFolder and (Information.Kind = KindFile) and ((Information.Mode and ExecuteBits) <> 0);
  Item.SizeInBytes := Information.SizeInBytes;
  if IsFolder then
    Item.SizeInBytes := 0;
  Item.ModificationTime := Information.ModificationTime;
  Item.TypeText := TypeTextOf(Item.Caption, IsFolder, Item.IsLink, Item.Executable);
  if IsFolder then
    Item.IconName := StockIconNames[IconForFolderName(Item.Caption)]
  else if Item.Executable then
    Item.IconName := StockIconNames[StockIconProgram]
  else if Item.IsLink and (Item.LinkTarget <> '') then
    { A shortcut looks like what it points to. }
    Item.IconName := StockIconNames[IconForFileName(LastPartOf(Item.LinkTarget), StockIconFile)]
  else
    Item.IconName := StockIconNames[IconForFileName(Item.Caption, StockIconFile)];
end;

procedure AddItem(var Items: TDesktopItems; const Item: TDesktopItem);
begin
  Insert(Item, Items, Length(Items));
end;

procedure AddSystemItems(var Items: TDesktopItems; SystemIcons: TSystemIcons);
var
  Icon: TSystemIcon;
  Item: TDesktopItem;
begin
  for Icon := Low(TSystemIcon) to High(TSystemIcon) do
  begin
    if not (Icon in SystemIcons) then
      Continue;
    Item := Default(TDesktopItem);
    Item.Kind := Icon;
    Item.Key := SystemItemKey(Icon);
    Item.Caption := SystemIconCaptions[Icon];
    Item.ProgramIndex := -1;
    Item.TypeText := 'System folder';
    case Icon of
      DesktopItemComputer: Item.IconName := StockIconNames[StockIconComputer];
      DesktopItemHome:
        begin
          Item.IconName := StockIconNames[StockIconHome];
          Item.Path := HomeFolder;
        end;
      DesktopItemNetwork: Item.IconName := StockIconNames[StockIconNetwork];
      DesktopItemTrash:
        if TrashHasItems then
          Item.IconName := StockIconNames[StockIconTrashFull]
        else
          Item.IconName := StockIconNames[StockIconTrash];
      DesktopItemControlPanel:
        begin
          Item.IconName := 'app-control-panel';
          Item.TypeText := 'Program';
        end;
    end;
    AddItem(Items, Item);
  end;
end;

procedure AddFolderItems(var Items: TDesktopItems);
var
  Folder: string;
  Handle: Int64;
  Entry: TDirectoryEntry;
  Name: string;
  Item: TDesktopItem;
begin
  Folder := DesktopFolderPath;
  Handle := OpenFile(PChar(Folder), OpenRead);
  if Handle < 0 then
    Exit;
  try
    while ReadDirectoryEntry(Handle, Entry) do
    begin
      Name := StrPas(@Entry.Name[0]);
      if (Name = '') or (Name[1] = '.') then
        Continue;
      if DescribeDesktopFile(CombinePath(Folder, Name), Item) then
        AddItem(Items, Item);
    end;
  finally
    CloseFile(Handle);
  end;
end;

procedure AddProgramItems(var Items: TDesktopItems);
var
  Index: LongInt;
  Item: TDesktopItem;
begin
  for Index := 0 to DesktopProgramCount - 1 do
  begin
    Item := Default(TDesktopItem);
    Item.Kind := DesktopItemProgram;
    Item.Key := ProgramItemKey(DesktopPrograms[Index].Command);
    Item.Caption := DesktopPrograms[Index].Caption;
    Item.Path := DesktopPrograms[Index].Path;
    Item.ProgramIndex := Index;
    Item.TypeText := 'Program';
    Item.Executable := True;
    AddItem(Items, Item);
  end;
end;

function ReadDesktopItems(SystemIcons: TSystemIcons): TDesktopItems;
begin
  Result := nil;
  AddSystemItems(Result, SystemIcons);
  AddFolderItems(Result);
  AddProgramItems(Result);
end;

end.
