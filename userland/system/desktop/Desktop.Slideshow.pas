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
  The wallpaper slideshow's pictures: those of its folder
  (Image.FolderPictures: the files libimage reads, in natural name
  order), the next one after the picture shown, or with shuffle one
  picked at random that is not the one shown. The choice is checked on
  the host (tools/ShellTest).
}
unit Desktop.Slideshow;

{$mode objfpc}
{$H+}

interface

uses
  Classes;

{ The name to show after Current among Names (sorted picture names):
  the next, wrapping round; with Shuffle the one at RandomIndex (any
  number, taken modulo the count), the one after it if that is Current.
  '' when there are none. }
function ChooseNextSlide(Names: TStrings; const Current: string; Shuffle: Boolean; RandomIndex: LongInt): string;
{ The full path of the picture after CurrentPath in Folder; '' if the
  folder has none. }
function NextSlidePath(const Folder, CurrentPath: string; Shuffle: Boolean): string;

implementation

uses
  SysUtils,
  Image.FolderPictures;

var
  Seeded: Boolean;

function ChooseNextSlide(Names: TStrings; const Current: string; Shuffle: Boolean; RandomIndex: LongInt): string;
var
  Index: LongInt;
begin
  Result := '';
  if Names.Count = 0 then
    Exit;
  if not Shuffle then
    Exit(NeighbourName(Names, Current, 1));
  Index := Abs(RandomIndex) mod Names.Count;
  if (Names.Count > 1) and (Names[Index] = Current) then
    Index := (Index + 1) mod Names.Count;
  Result := Names[Index];
end;

function NextSlidePath(const Folder, CurrentPath: string; Shuffle: Boolean): string;
var
  Names: TStringList;
  Current: string;
  Name: string;
begin
  Result := '';
  if Folder = '' then
    Exit;
  if not Seeded then
  begin
    Randomize;
    Seeded := True;
  end;
  Names := TStringList.Create;
  try
    ListFolderImages(Folder, Names);
    Current := '';
    if ExcludeTrailingPathDelimiter(ExtractFileDir(CurrentPath)) = ExcludeTrailingPathDelimiter(Folder) then
      Current := ExtractFileName(CurrentPath);
    Name := ChooseNextSlide(Names, Current, Shuffle, Random(MaxInt));
    if Name <> '' then
      Result := IncludeTrailingPathDelimiter(Folder) + Name;
  finally
    Names.Free;
  end;
end;

end.
