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
  What the file dialogs remember, for each program on its own (group
  FileDialogs, a section named after the program):

    [notepad]
    Width = 620                 the size the user last gave the dialog
    Height = 440
    Folder = /home/user/Notes   the folder last chosen from
    View = list                 thumbnails, tiles, icons, list, details
    Names = notes.txt, ...      the names last typed or chosen (the
                                file name box's drop-down), latest first

  and what the system says for every program: hidden items (names
  starting with a dot) show when the file manager's option shows them
  (Files/Options/ShowHidden).
}
unit Controls.FileDialogSettings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  { The views of the View menu, as the file dialogs name them. }
  TFileDialogView = (FileViewThumbnails, FileViewTiles, FileViewIcons, FileViewList, FileViewDetails);

  TFileDialogMemory = record
    Width: LongInt;
    Height: LongInt;
    Folder: string;
    View: TFileDialogView;
    Names: TStringArray;
  end;

const
  FileDialogViewKeys: array[TFileDialogView] of string = ('thumbnails', 'tiles', 'icons', 'list', 'details');
  FileDialogViewCaptions: array[TFileDialogView] of string = ('T&humbnails', 'Tile&s', 'Ico&ns', '&List',
    '&Details');
  { How many typed names are kept. }
  MostRememberedNames = 12;

{ The section the program's memory is kept in: its file's name, with
  anything a settings name cannot hold left out. }
function ProgramMemoryName: string;
{ What this program's file dialogs remember (Width and Height 0 when
  never resized; Default the view at first). }
function RecallFileDialog(DefaultView: TFileDialogView): TFileDialogMemory;
procedure RememberFileDialogSize(Width, Height: LongInt);
procedure RememberFileDialogFolder(const Folder: string);
procedure RememberFileDialogView(View: TFileDialogView);
{ Puts Name first among the remembered names. }
procedure RememberFileDialogName(const Name: string);
{ Whether hidden items show (the system's setting). }
function ShowsHiddenItems: Boolean;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Configuration.Names;

const
  MemoryGroup = 'FileDialogs/';
  HiddenItemsKey = 'Files/Options/ShowHidden';
  OlderHiddenItemsKey = 'Files/ShowHidden';

function ProgramMemoryName: string;
var
  Name: string;
  Index: LongInt;
begin
  Name := ExtractFileName(ParamStr(0));
  Result := '';
  for Index := 1 to Length(Name) do
    if Name[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.'] then
      Result := Result + Name[Index];
  while (Result <> '') and (Result[1] in ['.', '-']) do
    Delete(Result, 1, 1);
  Result := Copy(Result, 1, MaximumSettingsNameLength);
  if not IsSettingsName(Result) then
    Result := 'program';
end;

function KeyOf(const Name: string): string;
begin
  Result := MemoryGroup + ProgramMemoryName + '/' + Name;
end;

function ViewNamed(const Name: string; Default: TFileDialogView): TFileDialogView;
var
  View: TFileDialogView;
begin
  for View := Low(TFileDialogView) to High(TFileDialogView) do
    if FileDialogViewKeys[View] = Name then
      Exit(View);
  Result := Default;
end;

function RecallFileDialog(DefaultView: TFileDialogView): TFileDialogMemory;
var
  Store: TSettings;
  Empty: TStringArray;
begin
  Empty := nil;
  Store := OpenSettings;
  try
    Result.Width := Store.ReadIntegerWithin(KeyOf('Width'), 0, 0, 8000);
    Result.Height := Store.ReadIntegerWithin(KeyOf('Height'), 0, 0, 8000);
    Result.Folder := Store.ReadString(KeyOf('Folder'), '');
    Result.View := ViewNamed(Store.ReadString(KeyOf('View'), ''), DefaultView);
    Result.Names := Store.ReadList(KeyOf('Names'), Empty);
  finally
    Store.Free;
  end;
end;

procedure RememberFileDialogSize(Width, Height: LongInt);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(KeyOf('Width'), Width);
    Store.WriteInteger(KeyOf('Height'), Height);
  finally
    Store.Free;
  end;
end;

procedure RememberFileDialogFolder(const Folder: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(KeyOf('Folder'), Folder);
  finally
    Store.Free;
  end;
end;

procedure RememberFileDialogView(View: TFileDialogView);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(KeyOf('View'), FileDialogViewKeys[View]);
  finally
    Store.Free;
  end;
end;

procedure RememberFileDialogName(const Name: string);
var
  Store: TSettings;
  Names: TStringArray;
  Kept: TStringArray;
  Empty: TStringArray;
  Index: LongInt;
begin
  if Trim(Name) = '' then
    Exit;
  Empty := nil;
  Store := OpenSettings;
  try
    Names := Store.ReadList(KeyOf('Names'), Empty);
    Kept := nil;
    SetLength(Kept, 1);
    Kept[0] := Name;
    for Index := 0 to High(Names) do
      if (Names[Index] <> Name) and (Length(Kept) < MostRememberedNames) then
      begin
        SetLength(Kept, Length(Kept) + 1);
        Kept[High(Kept)] := Names[Index];
      end;
    Store.WriteList(KeyOf('Names'), Kept);
  finally
    Store.Free;
  end;
end;

function ShowsHiddenItems: Boolean;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := Store.ReadBoolean(HiddenItemsKey, Store.ReadBoolean(OlderHiddenItemsKey, False));
  finally
    Store.Free;
  end;
end;

end.
