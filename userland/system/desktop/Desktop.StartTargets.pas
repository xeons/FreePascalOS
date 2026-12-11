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
  What the Start menu's entries open, as one line of text (a kind, a
  tab, its fields), so a menu item, a search result or a recent item can
  carry it:

    program<TAB>notepad              starts a program
    file<TAB>/home/a/b.txt           opens a file with its type's
                                     program (files --open)
    folder<TAB>/home/a/Music         shows a folder in the file manager
    page<TAB>Computer                a page of the file manager
    setting<TAB>display              a page of the Control Panel
    document<TAB>pdfviewer<TAB>PATH  a recent item, with the program
                                     that opened it
    search<TAB>TEXT                  the file manager's search of the
                                     home folder (See more results)
}
unit Desktop.StartTargets;

{$mode objfpc}
{$H+}

interface

function ProgramTarget(const Command: string): string;
function FileTarget(const Path: string): string;
function FolderTarget(const Path: string): string;
function FilesPageTarget(const Page: string): string;
function SettingTarget(const Page: string): string;
function DocumentTarget(const ProgramName, Path: string): string;
function SearchTarget(const Text: string): string;

{ Opens Target; False if it is not one. }
function OpenStartTarget(const Target: string): Boolean;
{ The icon of the theme a file or folder target is shown with. }
function FileIconName(const Path: string; IsFolder: Boolean): string;

implementation

uses
  SysUtils,
  Desktop.Programs,
  Desktop.StartSearchModel;

const
  Tab = #9;
  FilesCommand = 'files';

function ProgramTarget(const Command: string): string;
begin
  Result := 'program' + Tab + Command;
end;

function FileTarget(const Path: string): string;
begin
  Result := 'file' + Tab + Path;
end;

function FolderTarget(const Path: string): string;
begin
  Result := 'folder' + Tab + Path;
end;

function FilesPageTarget(const Page: string): string;
begin
  Result := 'page' + Tab + Page;
end;

function SettingTarget(const Page: string): string;
begin
  Result := 'setting' + Tab + Page;
end;

function DocumentTarget(const ProgramName, Path: string): string;
begin
  Result := 'document' + Tab + ProgramName + Tab + Path;
end;

function SearchTarget(const Text: string): string;
begin
  Result := 'search' + Tab + Text;
end;

procedure StartProgramNamed(const Command, Argument: string);
var
  Index: LongInt;
  Caption: string;
begin
  Index := IndexOfDesktopProgram(Command);
  Caption := Command;
  if Index >= 0 then
    Caption := DesktopPrograms[Index].Caption;
  if (Argument = '') and (Index >= 0) then
    StartDesktopProgram(Index)
  else
    StartCommand(Command, Argument, Caption);
end;

function OpenStartTarget(const Target: string): Boolean;
var
  Parts: TStringArray;
begin
  Parts := Target.Split([Tab]);
  Result := Length(Parts) >= 2;
  if not Result then
    Exit;
  case Parts[0] of
    'program':
      StartProgramNamed(Parts[1], '');
    'file':
      StartCommandWith(FilesCommand, ['--open', Parts[1]], 'Files');
    'folder', 'page':
      StartCommand(FilesCommand, Parts[1], 'Files');
    'setting':
      StartCommand('controlpanel', Parts[1], 'Control Panel');
    'document':
      if Length(Parts) >= 3 then
        StartProgramNamed(Parts[1], Parts[2])
      else
        Result := False;
    'search':
      StartCommandWith(FilesCommand, ['--search', Parts[1]], 'Files');
  else
    Result := False;
  end;
end;

function FileIconName(const Path: string; IsFolder: Boolean): string;
begin
  if IsFolder then
    Exit('folder');
  if LowerCase(ExtractFileExt(Path)) = '.pdf' then
    Exit('file-pdf');
  case GroupOfFileName(Path) of
    GroupDocuments:
      Result := 'file-document';
    GroupPictures:
      Result := 'file-image';
    GroupMusic:
      Result := 'file-audio';
    GroupVideos:
      Result := 'file-video';
  else
    Result := 'file';
  end;
end;

end.
