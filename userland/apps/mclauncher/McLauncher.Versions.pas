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
  The game's versions as Mojang's servers describe them.

  The version manifest (version_manifest_v2.json) lists every version
  with the URL and SHA-1 of its file and names the latest release and
  snapshot. A version's file (versions/ID/ID.json) gives the client jar,
  the libraries (each with its Maven path, URL, SHA-1 and size, some
  with rules), the asset index, the main class, the arguments of the
  game and of the Java VM (strings, or values with rules), the logging
  configuration and the Java release it wants. Old versions give the
  game's arguments as one string (minecraftArguments) and libraries by
  Maven name alone.

  What the rules leave out is left out here (McLauncher.Rules), and so
  is every native library (a "natives-..." classifier, or an old-style
  "natives" entry): the system's own LWJGL stands in for them. Builds on
  the host too (tools/McLauncherTest).
}
unit McLauncher.Versions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  McLauncher.Rules;

type
  TVersionEntry = record
    Id: string;
    { release, snapshot, old_beta, old_alpha. }
    Kind: string;
    Url: string;
    Sha1: string;
  end;

  TVersionList = record
    LatestRelease: string;
    LatestSnapshot: string;
    Versions: array of TVersionEntry;
  end;

  { A file to download: Path is relative to where its kind lives (the
    libraries folder, the version's folder, ...). Sha1 '' and Size -1
    when the version does not say. }
  TDownloadFile = record
    Path: string;
    Url: string;
    Sha1: string;
    Size: Int64;
  end;
  TDownloadFiles = array of TDownloadFile;

  TVersionDetails = record
    Id: string;
    Kind: string;
    MainClass: string;
    { The asset index's id, and the index itself (Path is ID.json). }
    AssetsId: string;
    AssetIndex: TDownloadFile;
    Client: TDownloadFile;
    Libraries: TDownloadFiles;
    // What the rules allow, placeholders (dollar, name in braces) left in.
    GameArguments: TStringArray;
    JvmArguments: TStringArray;
    // The logging configuration's argument (with the path placeholder)
    // and file; '' and an empty file when there is none.
    LoggingArgument: string;
    LoggingFile: TDownloadFile;
    { The Java release it was made for (0 when it does not say). }
    JavaMajor: Integer;
    { The LWJGL it is built on (org.lwjgl:lwjgl's version, or LWJGL 2's
      org.lwjgl.lwjgl:lwjgl; '' none), and whether it uses LWJGL's SDL
      binding (26.3 and later: SDL3 in place of GLFW). }
    LwjglVersion: string;
    UsesSdl: Boolean;
    { What the asset index asks for (McLauncher.GameFiles sets them):
      the assets under their names too, in assets/virtual/INDEX
      (the "legacy" index of 1.6), or in the game folder's resources
      (pre-1.6). }
    VirtualAssets: Boolean;
    AssetsInResources: Boolean;
  end;

  { An LWJGL release whose native libraries the system has: its folder's
    name (/usr/local/lib/lwjgl/RELEASE), the library versions it stands
    in for (Accepts: one release, or every release of a family when it
    ends in a dot: "2.9." for 2.9.0 to 2.9.4), its generation (2: the
    lwjgl2 port's own jars replace Mojang's; 3: Mojang's jars on the
    port's natives), whether SDL 3 is among them, and the games built on
    it, for messages. }
  TSystemLwjgl = record
    Release: string;
    Accepts: string;
    Generation: Integer;
    HasSdl: Boolean;
    Games: string;
  end;

{ The manifest in Text; False and why when it is not one. }
function ParseVersionList(const Text: string; out List: TVersionList; out Problem: string): Boolean;
{ The index of the version Id in List, or -1. }
function FindVersion(constref List: TVersionList; const Id: string): Integer;

{ A version's file in Text, under Context's rules. }
function ParseVersionDetails(const Text: string; constref Context: TRuleContext; out Details: TVersionDetails;
  out Problem: string): Boolean;

{ The LWJGL release a library version is a build of: 3.4.3 for
  Mojang's 3.4.3-mojang, the version itself without a suffix. }
function LwjglRelease(const Version: string): string;

{ The entry of Releases that stands in for Details' LWJGL, or -1. }
function FindSystemLwjgl(constref Details: TVersionDetails; const Releases: array of TSystemLwjgl): Integer;

{ Whether the system's LWJGL releases can run Details ('' or why not). }
function UnsupportedBecause(constref Details: TVersionDetails; const Releases: array of TSystemLwjgl): string;

implementation

uses
  Json.Values,
  Json.Parsing,
  McLauncher.Paths;

function ParseVersionList(const Text: string; out List: TVersionList; out Problem: string): Boolean;
var
  Document: TJsonValue;
  Versions: TJsonArray;
  Index: Integer;
  Entry: TVersionEntry;
  Item: TJsonValue;
begin
  List := Default(TVersionList);
  Problem := '';
  if not TryParseJson(Text, Document) then
  begin
    Problem := 'the version list is not JSON';
    Exit(False);
  end;
  try
    Versions := Document.GetArray('versions');
    if not Document.IsObject or (Versions = nil) then
    begin
      Problem := 'the version list has no versions';
      Exit(False);
    end;
    List.LatestRelease := Document.GetString('latest.release', '');
    List.LatestSnapshot := Document.GetString('latest.snapshot', '');
    for Index := 0 to Versions.Count - 1 do
    begin
      Item := Versions[Index];
      Entry.Id := Item.GetString('id', '');
      Entry.Kind := Item.GetString('type', '');
      Entry.Url := Item.GetString('url', '');
      Entry.Sha1 := LowerCase(Item.GetString('sha1', ''));
      if (Entry.Id = '') or (Entry.Url = '') or not IsSafeRelativePath(Entry.Id) or (Pos('/', Entry.Id) > 0) then
        Continue;
      SetLength(List.Versions, Length(List.Versions) + 1);
      List.Versions[High(List.Versions)] := Entry;
    end;
    Result := Length(List.Versions) > 0;
    if not Result then
      Problem := 'the version list is empty';
  finally
    Document.Free;
  end;
end;

function FindVersion(constref List: TVersionList; const Id: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(List.Versions) do
    if List.Versions[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

{ A download described by an object with path, url, sha1 and size. }
function ReadDownload(Item: TJsonValue; const Path: string): TDownloadFile;
begin
  Result := Default(TDownloadFile);
  Result.Path := Path;
  Result.Size := -1;
  if Item = nil then
    Exit;
  Result.Url := Item.GetString('url', '');
  Result.Sha1 := LowerCase(Item.GetString('sha1', ''));
  Result.Size := Item.GetInteger('size', -1);
end;

procedure AddFile(var Files: TDownloadFiles; constref Download: TDownloadFile);
var
  Index: Integer;
begin
  for Index := 0 to High(Files) do
    if Files[Index].Path = Download.Path then
      Exit;
  SetLength(Files, Length(Files) + 1);
  Files[High(Files)] := Download;
end;

{ Whether a library is native code: a natives classifier, or the old
  "natives" map. }
function IsNativeLibrary(LibraryItem: TJsonValue): Boolean;
var
  Parts: TStringArray;
begin
  if LibraryItem.IsObject and LibraryItem.AsObject.Contains('natives') then
    Exit(True);
  Parts := LibraryItem.GetString('name', '').Split([':']);
  Result := (Length(Parts) >= 4) and (Copy(Parts[3], 1, 8) = 'natives-');
end;

{ What a library's Maven name tells of the LWJGL a version uses. }
procedure NoteLwjgl(const Name: string; var Details: TVersionDetails);
var
  Parts: TStringArray;
begin
  Parts := Name.Split([':']);
  if (Length(Parts) < 3) or ((Parts[0] <> 'org.lwjgl') and (Parts[0] <> 'org.lwjgl.lwjgl')) then
    Exit;
  if Parts[1] = 'lwjgl' then
    Details.LwjglVersion := Parts[2]
  else if Parts[1] = 'lwjgl-sdl' then
    Details.UsesSdl := True;
end;

procedure ReadLibraries(Document: TJsonValue; constref Context: TRuleContext; var Details: TVersionDetails);
var
  Libraries: TJsonArray;
  Index: Integer;
  Item: TJsonValue;
  Artifact: TJsonObject;
  Download: TDownloadFile;
  Base: string;
begin
  Libraries := Document.GetArray('libraries');
  if Libraries = nil then
    Exit;
  for Index := 0 to Libraries.Count - 1 do
  begin
    Item := Libraries[Index];
    if not Item.IsObject or IsNativeLibrary(Item) or not RulesAllow(Item.GetArray('rules'), Context) then
      Continue;
    NoteLwjgl(Item.GetString('name', ''), Details);
    Artifact := Item.GetObject('downloads.artifact');
    if Artifact <> nil then
    begin
      Download := ReadDownload(Artifact, Artifact.GetString('path', ''));
      if Download.Path = '' then
        Download.Path := MavenPath(Item.GetString('name', ''));
    end
    else
    begin
      { Old style: a Maven name and perhaps the repository's URL. }
      Download.Path := MavenPath(Item.GetString('name', ''));
      Base := Item.GetString('url', MavenCentralUrl);
      if (Base <> '') and (Base[Length(Base)] <> '/') then
        Base := Base + '/';
      Download.Url := Base + Download.Path;
      Download.Sha1 := '';
      Download.Size := -1;
    end;
    if not IsSafeRelativePath(Download.Path) or (Download.Url = '') then
      Continue;
    AddFile(Details.Libraries, Download);
  end;
end;

{ Arguments: strings, or objects with rules and a value (a string or an
  array of them). }
function ReadArguments(Arguments: TJsonArray; constref Context: TRuleContext): TStringArray;
var
  Index: Integer;
  Part: Integer;
  Item: TJsonValue;
  Value: TJsonValue;
begin
  Result := nil;
  if Arguments = nil then
    Exit;
  for Index := 0 to Arguments.Count - 1 do
  begin
    Item := Arguments[Index];
    if Item.IsString then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Item.AsString;
      Continue;
    end;
    if not Item.IsObject or not RulesAllow(Item.GetArray('rules'), Context) then
      Continue;
    Value := Item.FindPath('value');
    if Value = nil then
      Continue;
    if Value.IsString then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Value.AsString;
    end
    else if Value.IsArray then
      for Part := 0 to Value.AsArray.Count - 1 do
        if Value.AsArray[Part].IsString then
        begin
          SetLength(Result, Length(Result) + 1);
          Result[High(Result)] := Value.AsArray[Part].AsString;
        end;
  end;
end;

{ The arguments of versions before 1.13: the game's in one string, the
  VM's those every launcher gave. }
procedure ReadOldArguments(Document: TJsonValue; var Details: TVersionDetails);
var
  Words: TStringArray;
  Index: Integer;
begin
  Words := Document.GetString('minecraftArguments', '').Split([' ']);
  Details.GameArguments := nil;
  for Index := 0 to High(Words) do
    if Words[Index] <> '' then
    begin
      SetLength(Details.GameArguments, Length(Details.GameArguments) + 1);
      Details.GameArguments[High(Details.GameArguments)] := Words[Index];
    end;
  Details.JvmArguments := ['-Djava.library.path=${natives_directory}', '-cp', '${classpath}'];
end;

procedure ReadLogging(Document: TJsonValue; var Details: TVersionDetails);
var
  Client: TJsonObject;
  FileId: string;
begin
  Details.LoggingArgument := '';
  Details.LoggingFile := Default(TDownloadFile);
  Details.LoggingFile.Size := -1;
  Client := Document.GetObject('logging.client');
  if Client = nil then
    Exit;
  FileId := Client.GetString('file.id', '');
  if (FileId = '') or (Pos('/', FileId) > 0) or not IsSafeRelativePath(FileId) then
    Exit;
  Details.LoggingArgument := Client.GetString('argument', '');
  Details.LoggingFile := ReadDownload(Client.GetObject('file'), FileId);
end;

function ParseVersionDetails(const Text: string; constref Context: TRuleContext; out Details: TVersionDetails;
  out Problem: string): Boolean;
var
  Document: TJsonValue;
  Downloads: TJsonObject;
  Index: TJsonObject;
begin
  Details := Default(TVersionDetails);
  Problem := '';
  if not TryParseJson(Text, Document) then
  begin
    Problem := 'the version''s file is not JSON';
    Exit(False);
  end;
  try
    if not Document.IsObject then
    begin
      Problem := 'the version''s file is not an object';
      Exit(False);
    end;
    Details.Id := Document.GetString('id', '');
    Details.Kind := Document.GetString('type', 'release');
    Details.MainClass := Document.GetString('mainClass', '');
    Details.JavaMajor := Document.GetInteger('javaVersion.majorVersion', 0);
    if Document.AsObject.Contains('inheritsFrom') then
    begin
      Problem := 'versions made from another (modded ones) are not supported';
      Exit(False);
    end;
    if (Details.Id = '') or (Details.MainClass = '') or not IsSafeRelativePath(Details.Id) or
       (Pos('/', Details.Id) > 0) then
    begin
      Problem := 'the version''s file names no version or main class';
      Exit(False);
    end;
    Downloads := Document.GetObject('downloads');
    if (Downloads = nil) or (Downloads.GetObject('client') = nil) then
    begin
      Problem := 'the version has no client to download';
      Exit(False);
    end;
    Details.Client := ReadDownload(Downloads.GetObject('client'), Details.Id + '.jar');
    Index := Document.GetObject('assetIndex');
    Details.AssetsId := Document.GetString('assets', '');
    if Index <> nil then
    begin
      if Details.AssetsId = '' then
        Details.AssetsId := Index.GetString('id', '');
      Details.AssetIndex := ReadDownload(Index, Index.GetString('id', Details.AssetsId) + '.json');
    end;
    if (Index = nil) or (Details.AssetsId = '') or not IsSafeRelativePath(Details.AssetIndex.Path) then
    begin
      Problem := 'the version has no asset index';
      Exit(False);
    end;
    ReadLibraries(Document, Context, Details);
    if Document.GetObject('arguments') <> nil then
    begin
      Details.GameArguments := ReadArguments(Document.GetArray('arguments.game'), Context);
      Details.JvmArguments := ReadArguments(Document.GetArray('arguments.jvm'), Context);
    end
    else
      ReadOldArguments(Document, Details);
    ReadLogging(Document, Details);
    Result := True;
  finally
    Document.Free;
  end;
end;

function LwjglRelease(const Version: string): string;
var
  Dash: Integer;
begin
  Dash := Pos('-', Version);
  if Dash > 0 then
    Result := Copy(Version, 1, Dash - 1)
  else
    Result := Version;
end;

{ What the system has, for messages: "2.9.4 (Minecraft 1.12.2 and
  older), 3.4.1 (Minecraft 26.1 to 26.2) and 3.4.3 (...)". }
function DescribeReleases(const Releases: array of TSystemLwjgl): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Releases) do
  begin
    if Index > 0 then
      if Index = High(Releases) then
        Result := Result + ' and '
      else
        Result := Result + ', ';
    Result := Result + Releases[Index].Release + ' (' + Releases[Index].Games + ')';
  end;
end;

function AcceptsRelease(constref Entry: TSystemLwjgl; const Release: string): Boolean;
begin
  if (Entry.Accepts <> '') and (Entry.Accepts[Length(Entry.Accepts)] = '.') then
    Result := Copy(Release, 1, Length(Entry.Accepts)) = Entry.Accepts
  else
    Result := Release = Entry.Accepts;
end;

function FindSystemLwjgl(constref Details: TVersionDetails; const Releases: array of TSystemLwjgl): Integer;
var
  Release: string;
  Index: Integer;
begin
  Result := -1;
  if Details.LwjglVersion = '' then
    Exit;
  Release := LwjglRelease(Details.LwjglVersion);
  for Index := 0 to High(Releases) do
    if AcceptsRelease(Releases[Index], Release) then
      Exit(Index);
end;

function UnsupportedBecause(constref Details: TVersionDetails; const Releases: array of TSystemLwjgl): string;
var
  Index: Integer;
begin
  Result := '';
  if Details.LwjglVersion = '' then
    Exit;
  Index := FindSystemLwjgl(Details, Releases);
  if Index >= 0 then
  begin
    if Details.UsesSdl and not Releases[Index].HasSdl then
      Result := Format('Minecraft %s uses SDL3, which the system''s LWJGL %s does not have',
        [Details.Id, Releases[Index].Release]);
    Exit;
  end;
  Result := Format('Minecraft %s is built on LWJGL %s; the system has the native libraries of LWJGL %s',
    [Details.Id, Details.LwjglVersion, DescribeReleases(Releases)]);
end;

end.
