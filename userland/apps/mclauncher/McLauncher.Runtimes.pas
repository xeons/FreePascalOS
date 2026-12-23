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
  Which Java runs a game version.

  The system's JDKs are each in a folder of /usr/local/lib/jvm
  (openjdk-25, openjdk-8) with its release file, whose JAVA_VERSION
  gives the release: "25.0.5" is Java 25, "1.8.0_514" Java 8. A version
  asks for a release (javaVersion.majorVersion; old versions' files do
  not say, and they are Java 8's); the launcher takes

    - the path the user set for that release (MinecraftLauncher/JavaN),
    - else for a release after 8 the path the user set in
      MinecraftLauncher/Java (the one setting before there were two
      JDKs), when it is set,
    - else for Java 8 a Java 8 (a newer one does not run LWJGL 2's
      games), for later releases the oldest JDK of that release or
      newer (Java 25 runs the games made for 16, 17 and 21).

  Builds on the host too (tools/McLauncherTest).
}
unit McLauncher.Runtimes;

{$mode objfpc}
{$H+}

interface

const
  SystemJvmRoot = '/usr/local/lib/jvm';
  { The release of versions whose file names none. }
  OldestJavaMajor = 8;

type
  TJavaRuntime = record
    { 8, 17, 25, ... (0 when the release file names none). }
    Major: Integer;
    { JAVA_VERSION as the release file has it. }
    Version: string;
    Home: string;
    JavaPath: string;
  end;
  TJavaRuntimes = array of TJavaRuntime;

  { A path the user set for a release. }
  TJavaOverride = record
    Major: Integer;
    JavaPath: string;
  end;
  TJavaOverrides = array of TJavaOverride;

  { What was chosen, and how (for the log). }
  TJavaChoice = record
    Major: Integer;
    JavaPath: string;
    Reason: string;
  end;

{ The release of a JAVA_VERSION value: 8 for "1.8.0_514", 25 for
  "25.0.5"; 0 when it is none. }
function JavaMajorOfVersion(const Version: string): Integer;
{ The runtime a release file's Text describes, in Home. }
function ParseReleaseFile(const Text, Home: string): TJavaRuntime;
{ The JDKs in Root's folders, by their release files. }
function FindRuntimes(const Root: string): TJavaRuntimes;

{ The release a version's file asks for (JavaMajor 0: Java 8). }
function WantedJavaMajor(JavaMajor: Integer): Integer;

{ The runtime for release Wanted (above); False and why when there is
  none. LegacyPath: MinecraftLauncher/Java when the user set it. }
function ChooseRuntime(Wanted: Integer; const Runtimes: TJavaRuntimes; const Overrides: TJavaOverrides;
  const LegacyPath: string; out Choice: TJavaChoice; out Problem: string): Boolean;

implementation

uses
  SysUtils,
  Classes;

function JavaMajorOfVersion(const Version: string): Integer;
var
  Parts: TStringArray;
begin
  Parts := Version.Split(['.', '_', '-', '+']);
  if Length(Parts) = 0 then
    Exit(0);
  Result := StrToIntDef(Parts[0], 0);
  if (Result = 1) and (Length(Parts) > 1) then
    Result := StrToIntDef(Parts[1], 0);
  if Result < 0 then
    Result := 0;
end;

function ParseReleaseFile(const Text, Home: string): TJavaRuntime;
var
  Lines: TStringArray;
  Index: Integer;
  Line: string;
  Value: string;
begin
  Result := Default(TJavaRuntime);
  Result.Home := ExcludeTrailingPathDelimiter(Home);
  Result.JavaPath := Result.Home + '/bin/java';
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
  begin
    Line := Trim(Lines[Index]);
    if Copy(Line, 1, 13) <> 'JAVA_VERSION=' then
      Continue;
    Value := Copy(Line, 14, Length(Line));
    if (Length(Value) >= 2) and (Value[1] = '"') and (Value[Length(Value)] = '"') then
      Value := Copy(Value, 2, Length(Value) - 2);
    Result.Version := Value;
    Result.Major := JavaMajorOfVersion(Value);
    Exit;
  end;
end;

function ReadSmallFile(const Path: string): string;
var
  Lines: TStringList;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
      Result := Lines.Text;
    except
      Result := '';
    end;
  finally
    Lines.Free;
  end;
end;

function FindRuntimes(const Root: string): TJavaRuntimes;
var
  Search: TSearchRec;
  Home: string;
  Runtime: TJavaRuntime;
begin
  Result := nil;
  if FindFirst(ExcludeTrailingPathDelimiter(Root) + '/*', faDirectory, Search) <> 0 then
    Exit;
  try
    repeat
      if (Search.Name = '.') or (Search.Name = '..') or ((Search.Attr and faDirectory) = 0) then
        Continue;
      Home := ExcludeTrailingPathDelimiter(Root) + '/' + Search.Name;
      if not FileExists(Home + '/release') or not FileExists(Home + '/bin/java') then
        Continue;
      Runtime := ParseReleaseFile(ReadSmallFile(Home + '/release'), Home);
      if Runtime.Major = 0 then
        Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Runtime;
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function WantedJavaMajor(JavaMajor: Integer): Integer;
begin
  if JavaMajor <= 0 then
    Result := OldestJavaMajor
  else
    Result := JavaMajor;
end;

{ The runtime list as "Java 8 (/usr/local/lib/jvm/openjdk-8), ...". }
function DescribeRuntimes(const Runtimes: TJavaRuntimes): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Runtimes) do
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + 'Java ' + IntToStr(Runtimes[Index].Major) + ' (' + Runtimes[Index].Home + ')';
  end;
  if Result = '' then
    Result := 'none in ' + SystemJvmRoot;
end;

function ChooseRuntime(Wanted: Integer; const Runtimes: TJavaRuntimes; const Overrides: TJavaOverrides;
  const LegacyPath: string; out Choice: TJavaChoice; out Problem: string): Boolean;
var
  Index: Integer;
  Best: Integer;
begin
  Choice := Default(TJavaChoice);
  Problem := '';
  for Index := 0 to High(Overrides) do
    if (Overrides[Index].Major = Wanted) and (Overrides[Index].JavaPath <> '') then
    begin
      Choice.Major := Wanted;
      Choice.JavaPath := Overrides[Index].JavaPath;
      Choice.Reason := Format('Java %d as set in the settings (Java%d)', [Wanted, Wanted]);
      Exit(True);
    end;
  if (Wanted > OldestJavaMajor) and (LegacyPath <> '') then
  begin
    Choice.Major := Wanted;
    Choice.JavaPath := LegacyPath;
    Choice.Reason := 'the Java set in the settings (Java)';
    Exit(True);
  end;
  Best := -1;
  for Index := 0 to High(Runtimes) do
  begin
    if Wanted <= OldestJavaMajor then
    begin
      if Runtimes[Index].Major <> Wanted then
        Continue;
    end
    else if Runtimes[Index].Major < Wanted then
      Continue;
    if (Best < 0) or (Runtimes[Index].Major < Runtimes[Best].Major) then
      Best := Index;
  end;
  if Best >= 0 then
  begin
    Choice.Major := Runtimes[Best].Major;
    Choice.JavaPath := Runtimes[Best].JavaPath;
    if Choice.Major = Wanted then
      Choice.Reason := Format('Java %s (%s), the release the version asks for', [Runtimes[Best].Version,
        Runtimes[Best].Home])
    else
      Choice.Reason := Format('Java %s (%s) for a version made for Java %d', [Runtimes[Best].Version,
        Runtimes[Best].Home, Wanted]);
    Exit(True);
  end;
  if Wanted <= OldestJavaMajor then
    Problem := Format('the version needs Java %d (the openjdk8 package); the system has %s',
      [Wanted, DescribeRuntimes(Runtimes)])
  else
    Problem := Format('the version needs Java %d or later (the openjdk package); the system has %s',
      [Wanted, DescribeRuntimes(Runtimes)]);
  Result := False;
end;

end.
