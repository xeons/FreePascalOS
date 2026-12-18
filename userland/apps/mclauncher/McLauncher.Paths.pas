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
  Where the game's files go: the folder layout every Minecraft launcher
  shares, so a game folder copied from another computer works as it is.

    GAME/versions/ID/ID.json, ID.jar   a version and its client
    GAME/versions/ID/natives           its native folder (left empty:
                                       the system's LWJGL is used)
    GAME/libraries/PATH                the Java libraries, by Maven path
    GAME/assets/indexes/ID.json        an asset index
    GAME/assets/objects/HH/HASH        the assets, by SHA-1
    GAME/assets/log_configs/FILE       the logging configuration
    GAME/launcher.log                  what the game printed last time

  GAME is ~/.minecraft unless the settings say otherwise. Builds on the
  host too (tools/McLauncherTest).
}
unit McLauncher.Paths;

{$mode objfpc}
{$H+}

interface

const
  ManifestUrl = 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json';
  AssetObjectsUrl = 'https://resources.download.minecraft.net/';
  MavenCentralUrl = 'https://libraries.minecraft.net/';

type
  TGameFolders = record
    Root: string;
  end;

function GameFoldersAt(const Root: string): TGameFolders;
function VersionFolder(constref Folders: TGameFolders; const Id: string): string;
function VersionJsonPath(constref Folders: TGameFolders; const Id: string): string;
function ClientJarPath(constref Folders: TGameFolders; const Id: string): string;
function NativesFolder(constref Folders: TGameFolders; const Id: string): string;
function LibrariesFolder(constref Folders: TGameFolders): string;
function AssetsFolder(constref Folders: TGameFolders): string;
function AssetIndexPath(constref Folders: TGameFolders; const IndexId: string): string;
function AssetObjectPath(constref Folders: TGameFolders; const Hash: string): string;
function LogConfigPath(constref Folders: TGameFolders; const FileName: string): string;
function GameLogPath(constref Folders: TGameFolders): string;

{ An asset's place among the objects: HH/HASH. }
function AssetObjectName(const Hash: string): string;

{ A Maven name (group:artifact:version[:classifier][@extension]) as a
  path: group/as/folders/artifact/version/artifact-version[-classifier].jar;
  '' for a name that is not one. }
function MavenPath(const Name: string): string;

{ Whether a name or path may stand in the game folder: not empty, not
  absolute, no ".." part, no backslash, no control character. }
function IsSafeRelativePath(const Path: string): Boolean;

implementation

uses
  SysUtils;

function GameFoldersAt(const Root: string): TGameFolders;
begin
  Result.Root := ExcludeTrailingPathDelimiter(Root);
end;

function VersionFolder(constref Folders: TGameFolders; const Id: string): string;
begin
  Result := Folders.Root + '/versions/' + Id;
end;

function VersionJsonPath(constref Folders: TGameFolders; const Id: string): string;
begin
  Result := VersionFolder(Folders, Id) + '/' + Id + '.json';
end;

function ClientJarPath(constref Folders: TGameFolders; const Id: string): string;
begin
  Result := VersionFolder(Folders, Id) + '/' + Id + '.jar';
end;

function NativesFolder(constref Folders: TGameFolders; const Id: string): string;
begin
  Result := VersionFolder(Folders, Id) + '/natives';
end;

function LibrariesFolder(constref Folders: TGameFolders): string;
begin
  Result := Folders.Root + '/libraries';
end;

function AssetsFolder(constref Folders: TGameFolders): string;
begin
  Result := Folders.Root + '/assets';
end;

function AssetIndexPath(constref Folders: TGameFolders; const IndexId: string): string;
begin
  Result := AssetsFolder(Folders) + '/indexes/' + IndexId + '.json';
end;

function AssetObjectName(const Hash: string): string;
begin
  Result := Copy(Hash, 1, 2) + '/' + Hash;
end;

function AssetObjectPath(constref Folders: TGameFolders; const Hash: string): string;
begin
  Result := AssetsFolder(Folders) + '/objects/' + AssetObjectName(Hash);
end;

function LogConfigPath(constref Folders: TGameFolders; const FileName: string): string;
begin
  Result := AssetsFolder(Folders) + '/log_configs/' + FileName;
end;

function GameLogPath(constref Folders: TGameFolders): string;
begin
  Result := Folders.Root + '/launcher.log';
end;

function MavenPath(const Name: string): string;
var
  Parts: TStringArray;
  Coordinates: string;
  Extension: string;
  At: Integer;
  FileName: string;
begin
  Result := '';
  Coordinates := Name;
  Extension := 'jar';
  At := Pos('@', Coordinates);
  if At > 0 then
  begin
    Extension := Copy(Coordinates, At + 1, MaxInt);
    Coordinates := Copy(Coordinates, 1, At - 1);
  end;
  Parts := Coordinates.Split([':']);
  if (Length(Parts) < 3) or (Length(Parts) > 4) or (Parts[0] = '') or (Parts[1] = '') or (Parts[2] = '') then
    Exit;
  FileName := Parts[1] + '-' + Parts[2];
  if Length(Parts) = 4 then
    FileName := FileName + '-' + Parts[3];
  Result := StringReplace(Parts[0], '.', '/', [rfReplaceAll]) + '/' + Parts[1] + '/' + Parts[2] + '/' +
    FileName + '.' + Extension;
  if not IsSafeRelativePath(Result) then
    Result := '';
end;

function IsSafeRelativePath(const Path: string): Boolean;
var
  Parts: TStringArray;
  Index: Integer;
begin
  if (Path = '') or (Path[1] = '/') or (Pos('\', Path) > 0) then
    Exit(False);
  for Index := 1 to Length(Path) do
    if Ord(Path[Index]) < 32 then
      Exit(False);
  Parts := Path.Split(['/']);
  for Index := 0 to High(Parts) do
    if (Parts[Index] = '') or (Parts[Index] = '.') or (Parts[Index] = '..') then
      Exit(False);
  Result := True;
end;

end.
