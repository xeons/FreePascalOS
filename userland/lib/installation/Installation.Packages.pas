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
  Packages added to the new system (pkg -r TARGET install).

  On the installer image the packages it carries are an offline
  repository with its index (/var/cache/installer/packages,
  Installation.LiveSystem): for the installation the new system's
  /etc/pkg/repositories gets it first (unsigned, a local folder), pkg
  takes the names from there with what they need, and the file is put
  back as it was. Elsewhere each name is looked for in the running
  system's package cache (/var/cache/pkg, NAME-VERSION-ARCH.pkg.tar.zst)
  and installed from that file, else by name from the repositories. A
  plan entry that is a file's path is installed from that file.
}
unit Installation.Packages;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Installation.Plan,
  Installation.Progress;

const
  PackageCacheFolder = '/var/cache/pkg';
  PackageFileSuffix = '.pkg.tar.zst';

{ The newest file of package Name in the cache; '' if none. }
function CachedPackageFile(const Name: string): string;
{ The package names the cache offers. }
function CachedPackageNames: TStringArray;
function InstallPackages(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;

implementation

uses
  Classes,
  Util.Directories,
  Installation.Files,
  Installation.LiveSystem,
  Installation.Programs;

const
  RepositoryIndexName = 'INDEX';
  RepositoriesFilePath = '/etc/pkg/repositories';
  OfflineRepositoryName = 'installer';
  { Where pkg update keeps the repository's index (Pkg.Repositories). }
  OfflineIndexCacheFolder = '/var/cache/pkg/repos/' + OfflineRepositoryName;

function ReadTextFile(const Path: string; out Text: string): Boolean;
var
  Lines: TStringList;
begin
  Text := '';
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
      Text := Lines.Text;
      Result := True;
    except
      Result := False;
    end;
  finally
    Lines.Free;
  end;
end;

{ The cached index's folder, its files and itself. }
procedure RemoveCachedIndex(const Folder: string);
var
  Names: TStringList;
  Name: string;
begin
  Names := TStringList.Create;
  try
    if ListDirectory(Folder, Names) <> 0 then
      Names.Clear;
    for Name in Names do
      if (Name <> '.') and (Name <> '..') then
        DeleteFile(Folder + '/' + Name);
  finally
    Names.Free;
  end;
  RemoveDir(Folder);
end;

{ NAME of NAME-VERSION-ARCH.pkg.tar.zst (the name may hold hyphens; the
  last two fields are the version and the architecture). }
function PackageNameOfFile(const FileName: string): string;
var
  Base: string;
  Position, Hyphens: Integer;
begin
  Result := '';
  if not FileName.EndsWith(PackageFileSuffix) then
    Exit;
  Base := Copy(FileName, 1, Length(FileName) - Length(PackageFileSuffix));
  Hyphens := 0;
  for Position := Length(Base) downto 1 do
    if Base[Position] = '-' then
    begin
      Inc(Hyphens);
      if Hyphens = 2 then
        Exit(Copy(Base, 1, Position - 1));
    end;
end;

function FilesOf(const Folder: string): TStringList;
begin
  Result := TStringList.Create;
  if ListDirectory(Folder, Result) <> 0 then
    Result.Clear;
  Result.Sort;
end;

function CachedFiles: TStringList;
begin
  Result := FilesOf(PackageCacheFolder);
end;

function HasOfflineRepository: Boolean;
begin
  Result := FileExists(InstallerPackagesFolder + '/' + RepositoryIndexName);
end;

function CachedPackageFile(const Name: string): string;
var
  Files: TStringList;
  Index: Integer;
begin
  Result := '';
  Files := CachedFiles;
  try
    for Index := 0 to Files.Count - 1 do
      if PackageNameOfFile(Files[Index]) = Name then
        Result := PackageCacheFolder + '/' + Files[Index];
  finally
    Files.Free;
  end;
end;

function CachedPackageNames: TStringArray;
var
  Files: TStringList;
  Index: Integer;
  Name: string;
begin
  Result := nil;
  if HasOfflineRepository then
    Files := FilesOf(InstallerPackagesFolder)
  else
    Files := CachedFiles;
  try
    for Index := 0 to Files.Count - 1 do
    begin
      Name := PackageNameOfFile(Files[Index]);
      if (Name <> '') and ((Length(Result) = 0) or (Result[High(Result)] <> Name)) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Name;
      end;
    end;
  finally
    Files.Free;
  end;
end;

{ The names (or paths) of the plan's packages, from the offline
  repository through the new system's repositories file. }
function InstallFromOfflineRepository(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
var
  ListPath, Saved, Problem: string;
  HadList: Boolean;
  Arguments: array of string;
  Name: string;
  ExitCode: LongInt;
begin
  Result := False;
  ListPath := TargetRoot + RepositoriesFilePath;
  HadList := FileExists(ListPath);
  Saved := '';
  if HadList and not ReadTextFile(ListPath, Saved) then
  begin
    Reporter.Fail('cannot read ' + RepositoriesFilePath + ' of the new system');
    Exit;
  end;
  if not MakeFolders(ExtractFileDir(ListPath)) or
     not WriteTextFile(ListPath, OfflineRepositoryName + ' ' + InstallerPackagesFolder + ' signature=none'#10 +
       Saved, Problem) then
  begin
    Reporter.Fail('cannot write ' + RepositoriesFilePath + ' of the new system: ' + Problem);
    Exit;
  end;
  try
    Reporter.Log('packages from the image''s offline repository (' + InstallerPackagesFolder + ')');
    ExitCode := RunLoggedProgram('pkg', ['-r', TargetRoot, 'update'], Reporter);
    if ExitCode <> 0 then
    begin
      Reporter.Fail('pkg could not read the offline repository (exit status ' + IntToStr(ExitCode) + ')');
      Exit;
    end;
    Arguments := nil;
    SetLength(Arguments, 3);
    Arguments[0] := '-r';
    Arguments[1] := TargetRoot;
    Arguments[2] := 'install';
    for Name in Plan.Packages do
    begin
      SetLength(Arguments, Length(Arguments) + 1);
      Arguments[High(Arguments)] := Name;
    end;
    ExitCode := RunLoggedProgram('pkg', Arguments, Reporter);
    Result := ExitCode = 0;
    if not Result then
      Reporter.Fail('pkg could not install the packages (exit status ' + IntToStr(ExitCode) + ')');
  finally
    { The image's folder is not there on the new system. }
    if HadList then
      WriteTextFile(ListPath, Saved, Problem)
    else
      DeleteFile(ListPath);
    RemoveCachedIndex(TargetRoot + OfflineIndexCacheFolder);
  end;
end;

function InstallPackages(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
var
  Arguments: array of string;
  Name, Source: string;
  ExitCode: LongInt;
begin
  if Length(Plan.Packages) = 0 then
  begin
    Reporter.Log('no packages to add');
    Exit(True);
  end;
  if HasOfflineRepository then
    Exit(InstallFromOfflineRepository(Plan, TargetRoot, Reporter));
  SetLength(Arguments, 3);
  Arguments[0] := '-r';
  Arguments[1] := TargetRoot;
  Arguments[2] := 'install';
  for Name in Plan.Packages do
  begin
    if Pos('/', Name) > 0 then
      Source := Name
    else
    begin
      Source := CachedPackageFile(Name);
      if Source = '' then
      begin
        Source := Name;
        Reporter.Log(Name + ': not in the package cache, from the repositories');
      end;
    end;
    SetLength(Arguments, Length(Arguments) + 1);
    Arguments[High(Arguments)] := Source;
  end;
  ExitCode := RunLoggedProgram('pkg', Arguments, Reporter);
  Result := ExitCode = 0;
  if not Result then
    Reporter.Fail('pkg could not install the packages (exit status ' + IntToStr(ExitCode) + ')');
end;

end.
