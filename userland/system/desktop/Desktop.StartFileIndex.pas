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
  The user's files for the Start menu's search: the system keeps no
  index of files, so the home folder is walked when the search first
  needs it - at most MostIndexedDepth folders deep, MostIndexedEntries
  names and MostIndexedFolders folders, hidden ones (starting with a
  dot) left out - and the names kept for IndexLifetimeMilliseconds, so
  typing searches them in memory. "See more results" hands the search
  to the file manager, which looks through everything.
}
unit Desktop.StartFileIndex;

{$mode objfpc}
{$H+}

interface

type
  TIndexedFile = record
    Name: string;
    Path: string;
    IsFolder: Boolean;
  end;
  TIndexedFiles = array of TIndexedFile;

const
  MostIndexedDepth = 4;
  MostIndexedEntries = 4000;
  MostIndexedFolders = 600;
  IndexLifetimeMilliseconds = 30000;

{ The files under the home folder, walked again when the last walk is
  older than IndexLifetimeMilliseconds. }
function IndexedFiles: TIndexedFiles;
{ Forgets the walk (the menu closed for long, or files changed). }
procedure ForgetFileIndex;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Time,
  Controls.FileNames,
  Desktop.StartPlaces;

var
  Files: TIndexedFiles;
  FileCount: LongInt;
  FolderCount: LongInt;
  Walked: Boolean;
  WalkedAt: Int64;

procedure AddFile(const Name, Path: string; IsFolder: Boolean);
begin
  if FileCount = Length(Files) then
    SetLength(Files, FileCount * 2 + 64);
  Files[FileCount].Name := Name;
  Files[FileCount].Path := Path;
  Files[FileCount].IsFolder := IsFolder;
  Inc(FileCount);
end;

procedure WalkFolder(const Folder: string; Depth: LongInt);
var
  Handle: Int64;
  Entry: TDirectoryEntry;
  Name: string;
  Path: string;
  Folders: array of string;
  Index: LongInt;
begin
  if (Depth > MostIndexedDepth) or (FolderCount >= MostIndexedFolders) then
    Exit;
  Inc(FolderCount);
  Handle := OpenFile(PChar(Folder), OpenRead);
  if Handle < 0 then
    Exit;
  Folders := nil;
  try
    while (FileCount < MostIndexedEntries) and ReadDirectoryEntry(Handle, Entry) do
    begin
      Name := StrPas(@Entry.Name[0]);
      if (Name = '') or (Name[1] = '.') then
        Continue;
      Path := CombinePath(Folder, Name);
      AddFile(Name, Path, Entry.Kind = KindDirectory);
      if Entry.Kind = KindDirectory then
        Insert(Path, Folders, Length(Folders));
    end;
  finally
    CloseFile(Handle);
  end;
  for Index := 0 to High(Folders) do
    WalkFolder(Folders[Index], Depth + 1);
end;

function IndexedFiles: TIndexedFiles;
var
  Now: Int64;
begin
  Now := Int64(UptimeMilliseconds);
  if not Walked or (Now - WalkedAt > IndexLifetimeMilliseconds) then
  begin
    Files := nil;
    FileCount := 0;
    FolderCount := 0;
    WalkFolder(HomeFolderPath, 1);
    SetLength(Files, FileCount);
    Walked := True;
    WalkedAt := Now;
  end;
  Result := Files;
end;

procedure ForgetFileIndex;
begin
  Walked := False;
  Files := nil;
end;

end.
