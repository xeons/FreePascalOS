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
  Packages added to the new system (pkg -r TARGET install): each name
  the plan gives is looked for first in the running system's package
  cache (/var/cache/pkg: a live medium carries the packages it offers
  there, NAME-VERSION-ARCH.pkg.tar.zst), so no network is needed;
  names not there go to pkg as names, for its repositories. A plan
  entry that is a file's path is installed from that file.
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
  Installation.Programs;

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

function CachedFiles: TStringList;
begin
  Result := TStringList.Create;
  if ListDirectory(PackageCacheFolder, Result) <> 0 then
    Result.Clear;
  Result.Sort;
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
