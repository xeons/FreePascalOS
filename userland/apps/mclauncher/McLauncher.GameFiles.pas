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
  Getting a game version ready: its files fetched from Mojang's servers
  into the game folder (McLauncher.Paths), each checked by its SHA-1.

    the version list                     fetched every time (it is small)
    versions/ID/ID.json                  checked against the list's SHA-1
    versions/ID/ID.jar                   the client
    libraries/...                        the Java libraries the rules allow
    assets/indexes/N.json, objects/...   the asset index and every asset
    assets/virtual/N/..., resources/...  old versions' assets by name, copied
                                         from objects (McLauncher.Assets)
    assets/log_configs/...               the logging configuration

  A file there already with the right size and SHA-1 is kept; one that
  is not is fetched again. An asset there with the right size is kept
  without reading it through (its name is its SHA-1, and it was checked
  when it came): there are thousands. Nothing of the game is shipped with the
  system: it all comes from Mojang, for the player who owns it.
}
unit McLauncher.GameFiles;

{$mode objfpc}
{$H+}

interface

uses
  McLauncher.Assets,
  McLauncher.Paths,
  McLauncher.Versions,
  McLauncher.Web;

type
  { Done of Total steps, and what is being done. }
  TProgressReport = procedure(Done, Total: Int64; const What: string) of object;
  TStopRequest = function: Boolean of object;

  TGameFileFetcher = class
  private
    FWeb: TWebClient;
    FFolders: TGameFolders;
    FProgress: TProgressReport;
    FStopped: TStopRequest;
    FProblem: string;
    function Fetch(const Url, Path, Sha1: string; Size: Int64; SizeIsEnough: Boolean = False): Boolean;
    function CheckStop: Boolean;
    function FetchAssets(var Details: TVersionDetails): Boolean;
    function PlaceNamedAssets(const Folder: string; constref Layout: TAssetLayout): Boolean;
  public
    constructor Create(Web: TWebClient; constref Folders: TGameFolders; Progress: TProgressReport;
      Stopped: TStopRequest);
    { The version list from Mojang. }
    function FetchVersionList(out List: TVersionList): Boolean;
    { Everything version Id needs, and what it is. }
    function PrepareVersion(const Id: string; out Details: TVersionDetails): Boolean;
    property Problem: string read FProblem;
  end;

{ Whether Path holds a file of Size bytes (-1: any) and SHA-1 Sha1 (''
  any). }
function FileIsRight(const Path, Sha1: string; Size: Int64): Boolean;

implementation

uses
  Classes,
  SysUtils,
  McLauncher.Rules,
  McLauncher.Arguments;

function FileSizeOf(const Path: string): Int64;
var
  Info: TSearchRec;
begin
  if FindFirst(Path, faAnyFile, Info) = 0 then
    Result := Info.Size
  else
    Result := -1;
  FindClose(Info);
end;

function FileIsRight(const Path, Sha1: string; Size: Int64): Boolean;
var
  Actual: Int64;
begin
  Actual := FileSizeOf(Path);
  if Actual < 0 then
    Exit(False);
  if (Size >= 0) and (Actual <> Size) then
    Exit(False);
  Result := (Sha1 = '') or (FileSha1(Path) = LowerCase(Sha1));
end;

function ReadTextFile(const Path: string): string;
var
  Input: TFileStream;
begin
  Result := '';
  Input := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Input.Size);
    if Length(Result) > 0 then
      Input.ReadBuffer(Result[1], Length(Result));
  finally
    Input.Free;
  end;
end;

constructor TGameFileFetcher.Create(Web: TWebClient; constref Folders: TGameFolders; Progress: TProgressReport;
  Stopped: TStopRequest);
begin
  inherited Create;
  FWeb := Web;
  FFolders := Folders;
  FProgress := Progress;
  FStopped := Stopped;
end;

function TGameFileFetcher.CheckStop: Boolean;
begin
  Result := FStopped();
  if Result then
    FProblem := 'cancelled';
end;

function TGameFileFetcher.Fetch(const Url, Path, Sha1: string; Size: Int64; SizeIsEnough: Boolean): Boolean;
begin
  if SizeIsEnough and (Size >= 0) and (FileSizeOf(Path) = Size) then
    Exit(True);
  if FileIsRight(Path, Sha1, Size) then
    Exit(True);
  if CheckStop then
    Exit(False);
  Result := FWeb.Download(Url, Path, Sha1, Size, FProblem);
end;

function TGameFileFetcher.FetchVersionList(out List: TVersionList): Boolean;
var
  Answer: TWebAnswer;
begin
  List := Default(TVersionList);
  FProgress(0, 1, 'the list of versions');
  Answer := FWeb.Get(ManifestUrl);
  if Answer.Status <> 200 then
  begin
    if Answer.Status = 0 then
      FProblem := 'the version list: ' + Answer.Problem
    else
      FProblem := Format('the version list: the server answered %d', [Answer.Status]);
    Exit(False);
  end;
  Result := ParseVersionList(Answer.Text, List, FProblem);
end;

{ Copies Source to Target (its folders made). }
function CopyFile(const Source, Target: string; out Problem: string): Boolean;
var
  Input: TFileStream;
  Output: TFileStream;
begin
  Problem := '';
  try
    ForceDirectories(ExtractFileDir(Target));
    Input := TFileStream.Create(Source, fmOpenRead or fmShareDenyNone);
    try
      Output := TFileStream.Create(Target, fmCreate);
      try
        if Input.Size > 0 then
          Output.CopyFrom(Input, Input.Size);
      finally
        Output.Free;
      end;
    finally
      Input.Free;
    end;
    Result := True;
  except
    on Error: Exception do
    begin
      Problem := Target + ': ' + Error.Message;
      Result := False;
    end;
  end;
end;

function TGameFileFetcher.PlaceNamedAssets(const Folder: string; constref Layout: TAssetLayout): Boolean;
var
  Index: Integer;
  Target: string;
begin
  for Index := 0 to High(Layout.Names) do
  begin
    if Index mod 64 = 0 then
      FProgress(Index, Length(Layout.Names), Format('assets by name (%d of %d)', [Index, Length(Layout.Names)]));
    Target := Folder + '/' + Layout.Names[Index].Name;
    if FileSizeOf(Target) = Layout.Names[Index].Size then
      Continue;
    if CheckStop then
      Exit(False);
    if not CopyFile(AssetObjectPath(FFolders, Layout.Names[Index].Hash), Target, FProblem) then
      Exit(False);
  end;
  Result := True;
end;

function TGameFileFetcher.FetchAssets(var Details: TVersionDetails): Boolean;
var
  Objects: TAssetObjects;
  Layout: TAssetLayout;
  Index: Integer;
  IndexPath: string;
begin
  Result := False;
  IndexPath := AssetIndexPath(FFolders, ChangeFileExt(Details.AssetIndex.Path, ''));
  FProgress(0, 1, 'the asset index');
  if not Fetch(Details.AssetIndex.Url, IndexPath, Details.AssetIndex.Sha1, Details.AssetIndex.Size) then
    Exit;
  if not ParseAssetIndex(ReadTextFile(IndexPath), Objects, FProblem) then
    Exit;
  for Index := 0 to High(Objects) do
  begin
    if Index mod 16 = 0 then
      FProgress(Index, Length(Objects), Format('assets (%d of %d)', [Index, Length(Objects)]));
    if not Fetch(AssetObjectsUrl + AssetObjectName(Objects[Index].Hash), AssetObjectPath(FFolders,
       Objects[Index].Hash), Objects[Index].Hash, Objects[Index].Size, True) then
      Exit;
  end;
  if ParseAssetLayout(ReadTextFile(IndexPath), Layout) then
  begin
    Details.VirtualAssets := Layout.Virtual;
    Details.AssetsInResources := Layout.MapToResources;
    if Layout.MapToResources and not PlaceNamedAssets(FFolders.Root + '/resources', Layout) then
      Exit;
    if Layout.Virtual and not PlaceNamedAssets(AssetsFolder(FFolders) + '/virtual/' + Details.AssetsId, Layout) then
      Exit;
  end;
  Result := True;
end;

function TGameFileFetcher.PrepareVersion(const Id: string; out Details: TVersionDetails): Boolean;
var
  List: TVersionList;
  Entry: Integer;
  JsonPath: string;
  Index: Integer;
  Needed: TDownloadFile;
begin
  Result := False;
  Details := Default(TVersionDetails);
  if not FetchVersionList(List) then
    Exit;
  Entry := FindVersion(List, Id);
  if Entry < 0 then
  begin
    FProblem := 'there is no version ' + Id;
    Exit;
  end;
  JsonPath := VersionJsonPath(FFolders, Id);
  FProgress(0, 1, 'version ' + Id);
  if not Fetch(List.Versions[Entry].Url, JsonPath, List.Versions[Entry].Sha1, -1) then
    Exit;
  if not ParseVersionDetails(ReadTextFile(JsonPath), SystemRuleContext, Details, FProblem) then
    Exit;
  FProblem := UnsupportedBecause(Details, SystemLwjglReleases);
  if FProblem <> '' then
    Exit;
  FProgress(0, 1, 'the game (' + Id + '.jar)');
  if not Fetch(Details.Client.Url, ClientJarPath(FFolders, Id), Details.Client.Sha1, Details.Client.Size) then
    Exit;
  for Index := 0 to High(Details.Libraries) do
  begin
    Needed := Details.Libraries[Index];
    FProgress(Index, Length(Details.Libraries), 'libraries: ' + ExtractFileName(Needed.Path));
    if not Fetch(Needed.Url, LibrariesFolder(FFolders) + '/' + Needed.Path, Needed.Sha1, Needed.Size) then
      Exit;
  end;
  if not FetchAssets(Details) then
    Exit;
  if Details.LoggingArgument <> '' then
  begin
    FProgress(0, 1, 'the logging configuration');
    if not Fetch(Details.LoggingFile.Url, LogConfigPath(FFolders, Details.LoggingFile.Path),
       Details.LoggingFile.Sha1, Details.LoggingFile.Size) then
      Exit;
  end;
  ForceDirectories(NativesFolder(FFolders, Id));
  FProgress(1, 1, 'version ' + Id + ' is ready');
  Result := True;
end;

end.
