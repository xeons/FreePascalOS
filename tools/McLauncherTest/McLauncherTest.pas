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
  McLauncherTest: the Minecraft launcher's plain parts on the host, read
  from sample answers written for the test (samples/: the version list,
  a version's file old and new, an asset index, and the answers of
  Microsoft's, Xbox Live's and Minecraft's services, made up in their
  documented shapes; no game file).

    McLauncherTest SAMPLES-FOLDER

  The rules (McLauncher.Rules), Maven paths and the game folder
  (McLauncher.Paths), the version list and files (McLauncher.Versions),
  asset indexes (McLauncher.Assets), the Java command line
  (McLauncher.Arguments), the Java chosen for a version
  (McLauncher.Runtimes), old versions on LWJGL 2 and 3.2 (1.7.10,
  1.12.2, 1.16.5) and the sign-in's requests and answers
  (McLauncher.Accounts). Every check prints a line; the exit code is 1
  if any failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program McLauncherTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Json.Values,
  Json.Parsing,
  McLauncher.Rules,
  McLauncher.Paths,
  McLauncher.Versions,
  McLauncher.Assets,
  McLauncher.Arguments,
  McLauncher.Runtimes,
  McLauncher.Accounts;

var
  Samples: string;
  Passed: LongInt = 0;
  Failed: LongInt = 0;

procedure Check(const Name: string; Condition: Boolean);
begin
  if Condition then
  begin
    Inc(Passed);
    WriteLn('[mclauncher] pass: ', Name);
  end
  else
  begin
    Inc(Failed);
    WriteLn('[mclauncher] FAIL: ', Name);
  end;
end;

procedure CheckText(const Name, Actual, Expected: string);
begin
  if Actual = Expected then
    Check(Name, True)
  else
    Check(Name + ' (got "' + Actual + '", expected "' + Expected + '")', False);
end;

procedure CheckNumber(const Name: string; Actual, Expected: Int64);
begin
  if Actual = Expected then
    Check(Name, True)
  else
    Check(Name + ' (got ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected) + ')', False);
end;

function Sample(const Name: string): string;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Samples + '/' + Name);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function Contains(const Items: TStringArray; const Item: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Item then
      Exit(True);
  Result := False;
end;

function IndexIn(const Items: TStringArray; const Item: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Item then
      Exit(Index);
  Result := -1;
end;

procedure TestRules;
var
  Context: TRuleContext;
  Rules: TJsonValue;
begin
  Context := SystemRuleContext;
  CheckText('the system is freepascalos', Context.OsName, 'freepascalos');
  Check('no rules allow', RulesAllow(nil, Context));
  Rules := ParseJson('[{"action":"allow","os":{"name":"linux"}}]');
  Check('a Linux-only rule does not allow', not RulesAllow(Rules.AsArray, Context));
  Rules.Free;
  Rules := ParseJson('[{"action":"allow"},{"action":"disallow","os":{"name":"osx"}}]');
  Check('allowed but on macOS: allowed', RulesAllow(Rules.AsArray, Context));
  Rules.Free;
  Rules := ParseJson('[{"action":"allow"},{"action":"disallow","os":{"name":"freepascalos"}}]');
  Check('a rule naming the system decides', not RulesAllow(Rules.AsArray, Context));
  Rules.Free;
  Rules := ParseJson('[{"action":"allow","os":{"arch":"x86"}}]');
  Check('a 32-bit x86 rule does not allow', not RulesAllow(Rules.AsArray, Context));
  Rules.Free;
  Rules := ParseJson('[{"action":"allow","features":{"is_demo_user":true}}]');
  Check('a feature that is off does not allow', not RulesAllow(Rules.AsArray, Context));
  Context.Features := ['is_demo_user'];
  Check('a feature that is on allows', RulesAllow(Rules.AsArray, Context));
  Rules.Free;
end;

procedure TestPaths;
var
  Folders: TGameFolders;
begin
  CheckText('a Maven name as a path', MavenPath('com.mojang:brigadier:1.3.10'),
    'com/mojang/brigadier/1.3.10/brigadier-1.3.10.jar');
  CheckText('with a classifier', MavenPath('org.lwjgl:lwjgl:3.4.1:natives-linux'),
    'org/lwjgl/lwjgl/3.4.1/lwjgl-3.4.1-natives-linux.jar');
  CheckText('with an extension', MavenPath('com.example:thing:2.0@zip'), 'com/example/thing/2.0/thing-2.0.zip');
  CheckText('not a Maven name', MavenPath('nothing'), '');
  CheckText('no escaping the folder', MavenPath('..:..:..'), '');
  Check('a relative path is safe', IsSafeRelativePath('a/b/c.jar'));
  Check('an absolute path is not', not IsSafeRelativePath('/etc/passwd'));
  Check('.. is not', not IsSafeRelativePath('a/../../b'));
  Folders := GameFoldersAt('/home/user/.minecraft/');
  CheckText('the client jar', ClientJarPath(Folders, '26.2'), '/home/user/.minecraft/versions/26.2/26.2.jar');
  CheckText('an asset object', AssetObjectPath(Folders, 'f2b1a3e4c5d6e7f8091a2b3c4d5e6f708192a3b4'),
    '/home/user/.minecraft/assets/objects/f2/f2b1a3e4c5d6e7f8091a2b3c4d5e6f708192a3b4');
  CheckText('an asset index', AssetIndexPath(Folders, '29'), '/home/user/.minecraft/assets/indexes/29.json');
end;

procedure TestVersionList;
var
  List: TVersionList;
  Problem: string;
begin
  Check('the version list parses', ParseVersionList(Sample('version_manifest.json'), List, Problem));
  CheckText('the latest release', List.LatestRelease, '26.2');
  CheckText('the latest snapshot', List.LatestSnapshot, '26w51a');
  CheckNumber('versions with unsafe ids left out', Length(List.Versions), 3);
  CheckNumber('26.2 is found', FindVersion(List, '26.2'), 1);
  CheckNumber('../escape is not', FindVersion(List, '../escape'), -1);
  if FindVersion(List, '26.2') = 1 then
  begin
    CheckText('its SHA-1', List.Versions[1].Sha1, '2222222222222222222222222222222222222222');
    CheckText('its kind', List.Versions[1].Kind, 'release');
  end;
  Check('not JSON is refused', not ParseVersionList('{', List, Problem) and (Problem <> ''));
end;

procedure TestVersionDetails;
var
  Details: TVersionDetails;
  Problem: string;
  Index: Integer;
  Paths: TStringArray;
begin
  Check('a version''s file parses', ParseVersionDetails(Sample('version.json'), SystemRuleContext, Details, Problem));
  CheckText('its id', Details.Id, '26.2');
  CheckText('its main class', Details.MainClass, 'net.minecraft.client.main.Main');
  CheckNumber('its Java release', Details.JavaMajor, 25);
  CheckText('its assets', Details.AssetsId, '29');
  CheckText('the asset index file', Details.AssetIndex.Path, '29.json');
  CheckText('the client''s SHA-1', Details.Client.Sha1, '6666666666666666666666666666666666666666');
  CheckNumber('the client''s size', Details.Client.Size, 30000000);
  Paths := nil;
  for Index := 0 to High(Details.Libraries) do
  begin
    SetLength(Paths, Length(Paths) + 1);
    Paths[High(Paths)] := Details.Libraries[Index].Path;
  end;
  CheckNumber('libraries: natives, macOS only, unsafe and repeated ones left out', Length(Paths), 4);
  Check('brigadier is in', Contains(Paths, 'com/mojang/brigadier/1.3.10/brigadier-1.3.10.jar'));
  Check('LWJGL''s jar is in', Contains(Paths, 'org/lwjgl/lwjgl/3.4.1/lwjgl-3.4.1.jar'));
  Check('LWJGL''s Linux natives are not', not Contains(Paths, 'org/lwjgl/lwjgl/3.4.1/lwjgl-3.4.1-natives-linux.jar'));
  Check('natives without rules are not', not Contains(Paths,
    'org/lwjgl/lwjgl-glfw/3.4.1/lwjgl-glfw-3.4.1-natives-windows.jar'));
  Check('the macOS bridge is not', not Contains(Paths, 'ca/weblite/java-objc-bridge/1.1/java-objc-bridge-1.1.jar'));
  Check('allowed but on macOS is in', Contains(Paths, 'com/example/everywhere-but-osx/1.0/everywhere-but-osx-1.0.jar'));
  if Length(Details.Libraries) > 0 then
    CheckText('SHA-1s are lower case', Details.Libraries[0].Sha1, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
  Check('the demo argument is left out', not Contains(Details.GameArguments, '--demo'));
  Check('the resolution is left out', not Contains(Details.GameArguments, '--width'));
  Check('the game''s arguments are there', Contains(Details.GameArguments, '${auth_player_name}'));
  Check('-XstartOnFirstThread is left out', not Contains(Details.JvmArguments, '-XstartOnFirstThread'));
  Check('-Xss1M (32-bit x86) is left out', not Contains(Details.JvmArguments, '-Xss1M'));
  Check('Windows 10''s os.name is left out', not Contains(Details.JvmArguments, '-Dos.name=Windows 10'));
  Check('the class path argument is there', Contains(Details.JvmArguments, '${classpath}'));
  CheckText('the logging argument', Details.LoggingArgument, '-Dlog4j.configurationFile=${path}');
  CheckText('the logging file', Details.LoggingFile.Path, 'client-1.21.2.xml');
  CheckText('its LWJGL', Details.LwjglVersion, '3.4.1');
  CheckText('the system''s LWJGL runs it', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckText('its natives'' folder', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/3.4.1');
  Details.LwjglVersion := '3.3.3';
  Check('another LWJGL does not', Pos('2.9.4 (Minecraft 1.12.2 and older), 3.2.2 (Minecraft 1.14 to 1.18), ' +
    '3.4.1 (Minecraft 26.1 to 26.2) and 3.4.3 (Minecraft 26.3 and later)',
    UnsupportedBecause(Details, SystemLwjglReleases)) > 0);
  Details.LwjglVersion := '3.4.1';
  Details.UsesSdl := True;
  Check('nor SDL3 on 3.4.1, whose natives have no SDL',
    Pos('SDL3', UnsupportedBecause(Details, SystemLwjglReleases)) > 0);
  CheckText('Mojang''s build is its release', LwjglRelease('3.4.3-mojang'), '3.4.3');
  CheckText('a release is itself', LwjglRelease('3.4.1'), '3.4.1');

  Check('an old version''s file parses', ParseVersionDetails(Sample('version_old.json'), SystemRuleContext, Details,
    Problem));
  CheckNumber('old libraries: by Maven name, natives left out', Length(Details.Libraries), 2);
  if Length(Details.Libraries) = 2 then
  begin
    CheckText('a library from its own repository', Details.Libraries[0].Url,
      'https://maven.example.invalid/repo/net/minecraft/launchwrapper/1.12/launchwrapper-1.12.jar');
    CheckText('a library from Mojang''s', Details.Libraries[1].Url,
      'https://libraries.minecraft.net/com/google/guava/guava/21.0/guava-21.0.jar');
  end;
  CheckNumber('old game arguments split at spaces', Length(Details.GameArguments), 10);
  Check('old VM arguments: the class path', Contains(Details.JvmArguments, '${classpath}'));
  Check('a version with LWJGL''s SDL binding parses', ParseVersionDetails('{"id":"26.4","mainClass":"a.B",' +
    '"downloads":{"client":{"url":"https://x.invalid/c.jar","sha1":"","size":1}},"assets":"30",' +
    '"assetIndex":{"id":"30","url":"https://x.invalid/30.json","sha1":"","size":1},"libraries":[' +
    '{"name":"org.lwjgl:lwjgl:3.4.3-mojang","downloads":{"artifact":{"path":' +
    '"org/lwjgl/lwjgl/3.4.3-mojang/lwjgl-3.4.3-mojang.jar","url":"https://x.invalid/l.jar","sha1":"","size":1}}},' +
    '{"name":"org.lwjgl:lwjgl-sdl:3.4.3-mojang","downloads":{"artifact":{"path":' +
    '"org/lwjgl/lwjgl-sdl/3.4.3-mojang/lwjgl-sdl-3.4.3-mojang.jar","url":"https://x.invalid/s.jar","sha1":"",' +
    '"size":1}}}]}', SystemRuleContext, Details, Problem));
  Check('it is seen to use SDL3', Details.UsesSdl);
  CheckText('on LWJGL 3.4.3 (Mojang''s build)', Details.LwjglVersion, '3.4.3-mojang');
  CheckText('the system''s LWJGL 3.4.3 runs it', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckText('with 3.4.3''s natives', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/3.4.3');
  Check('a version on LWJGL 2 parses', ParseVersionDetails('{"id":"1.12.2","mainClass":"a.B",' +
    '"downloads":{"client":{"url":"https://x.invalid/c.jar","sha1":"","size":1}},"assets":"1.12",' +
    '"assetIndex":{"id":"1.12","url":"https://x.invalid/1.12.json","sha1":"","size":1},"libraries":[' +
    '{"name":"org.lwjgl.lwjgl:lwjgl:2.9.4-nightly-20150209","downloads":{"artifact":{"path":' +
    '"org/lwjgl/lwjgl/lwjgl/2.9.4-nightly-20150209/lwjgl-2.9.4-nightly-20150209.jar","url":"https://x.invalid/l.jar",' +
    '"sha1":"","size":1}}}]}', SystemRuleContext, Details, Problem));
  CheckText('and the system''s LWJGL 2 runs it', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckText('with 2.9.4''s natives', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/2.9.4');
  Details.LwjglVersion := '2.4.2';
  Check('an LWJGL 2 before 2.9 is refused', Pos('LWJGL 2.4.2', UnsupportedBecause(Details, SystemLwjglReleases)) > 0);
  Check('a modded version is refused',
    not ParseVersionDetails('{"id":"x","inheritsFrom":"26.2","mainClass":"a.B"}', SystemRuleContext, Details, Problem));
end;

procedure TestAssets;
var
  Objects: TAssetObjects;
  Layout: TAssetLayout;
  Problem: string;
begin
  Check('a layout read', ParseAssetLayout(Sample('asset_index.json'), Layout));
  Check('a new index wants no names', not Layout.Virtual and not Layout.MapToResources and (Length(Layout.Names) = 0));
  Check('the legacy index (1.6) is virtual', ParseAssetLayout('{"virtual":true,"objects":{' +
    '"sounds/step/grass1.ogg":{"hash":"0123456789abcdef0123456789abcdef01234567","size":5},' +
    '"../escape":{"hash":"0123456789abcdef0123456789abcdef01234567","size":5}}}', Layout) and Layout.Virtual);
  CheckNumber('its names, an unsafe one left out', Length(Layout.Names), 1);
  if Length(Layout.Names) = 1 then
    CheckText('a name', Layout.Names[0].Name, 'sounds/step/grass1.ogg');
  Check('pre-1.6 maps to the resources', ParseAssetLayout('{"map_to_resources":true,"objects":{}}', Layout) and
    Layout.MapToResources);

  Check('the asset index parses', ParseAssetIndex(Sample('asset_index.json'), Objects, Problem));
  CheckNumber('an object under two names counted once', Length(Objects), 3);
  if Length(Objects) = 3 then
  begin
    CheckText('sorted by hash', Objects[0].Hash, '0a1b2c3d4e5f60718293a4b5c6d7e8f901234567');
    CheckText('upper case made lower', Objects[1].Hash, 'bd7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d');
    CheckNumber('with its size', Objects[2].Size, 41000);
  end;
  Check('a bad hash is refused', not ParseAssetIndex('{"objects":{"a":{"hash":"../x","size":1}}}', Objects, Problem));
  Check('a SHA-1 text', IsSha1Text('0123456789abcdef0123456789abcdef01234567'));
  Check('not a SHA-1 text', not IsSha1Text('0123'));
end;

procedure TestArguments;
var
  Details: TVersionDetails;
  Choices: TLaunchChoices;
  Problem: string;
  Line: TStringArray;
  Main: Integer;
  Placeholders: TPlaceholders;
begin
  Placeholders := nil;
  AddPlaceholder(Placeholders, 'name', 'Steve');
  CheckText('a placeholder filled', FillPlaceholders('--username ${name}!', Placeholders), '--username Steve!');
  CheckText('an unknown one left', FillPlaceholders('${unknown} ${name}', Placeholders), '${unknown} Steve');
  CheckText('an unclosed one left', FillPlaceholders('${name', Placeholders), '${name');

  ParseVersionDetails(Sample('version.json'), SystemRuleContext, Details, Problem);
  Choices := Default(TLaunchChoices);
  Choices.GameFolder := '/home/user/.minecraft';
  Choices.LibrariesFolder := '/home/user/.minecraft/libraries';
  Choices.AssetsFolder := '/home/user/.minecraft/assets';
  Choices.NativesFolder := '/home/user/.minecraft/versions/26.2/natives';
  Choices.ClientJar := '/home/user/.minecraft/versions/26.2/26.2.jar';
  Choices.LoggingConfigPath := '/home/user/.minecraft/assets/log_configs/client-1.21.2.xml';
  Choices.PlayerName := 'SamplePlayer';
  Choices.PlayerId := '0123456789abcdef0123456789abcdef';
  Choices.AccessToken := 'minecraft-access-token';
  Choices.Xuid := '2535400000000000';
  Choices.ClientId := 'client';
  Choices.MemoryMegabytes := 4096;
  Line := GameCommandLine(Details, Choices);
  CheckText('memory first', Line[0], '-Xmx4096m');
  Check('the system''s os.name', Contains(Line, '-Dos.name=Linux'));
  Check('the system''s LWJGL, 3.4.1''s natives', Contains(Line, '-Dorg.lwjgl.librarypath=/usr/local/lib/lwjgl/3.4.1'));
  Check('OpenGL through EGL', Contains(Line, '-Dorg.lwjgl.opengl.contextAPI=EGL'));
  Check('the natives folder filled in',
    Contains(Line, '-Djava.library.path=/home/user/.minecraft/versions/26.2/natives'));
  Check('the logging configuration',
    Contains(Line, '-Dlog4j.configurationFile=/home/user/.minecraft/assets/log_configs/client-1.21.2.xml'));
  Main := IndexIn(Line, 'net.minecraft.client.main.Main');
  Check('the main class after the VM''s arguments', (Main > IndexIn(Line, '-cp')) and (Main > 0));
  Check('the class path ends with the client', (IndexIn(Line, '-cp') >= 0) and
    (Line[IndexIn(Line, '-cp') + 1] = '/home/user/.minecraft/libraries/com/mojang/brigadier/1.3.10/brigadier-1.3.10.jar:' +
    '/home/user/.minecraft/libraries/org/lwjgl/lwjgl/3.4.1/lwjgl-3.4.1.jar:' +
    '/home/user/.minecraft/libraries/org/lwjgl/lwjgl-glfw/3.4.1/lwjgl-glfw-3.4.1.jar:' +
    '/home/user/.minecraft/libraries/com/example/everywhere-but-osx/1.0/everywhere-but-osx-1.0.jar:' +
    '/home/user/.minecraft/versions/26.2/26.2.jar'));
  Check('the player''s name after --username', (IndexIn(Line, '--username') > Main) and
    (Line[IndexIn(Line, '--username') + 1] = 'SamplePlayer'));
  Check('the user type', Contains(Line, 'msa'));
  Check('the access token', Contains(Line, 'minecraft-access-token'));
  Check('no placeholder left', Pos('${', ShownCommandLine(Line, '')) = 0);
  Check('the shown line hides the token', Pos('minecraft-access-token', ShownCommandLine(Line, Choices.AccessToken)) = 0);
end;

procedure TestRuntimes;
var
  Runtimes: TJavaRuntimes;
  Overrides: TJavaOverrides;
  Choice: TJavaChoice;
  Problem: string;
begin
  CheckNumber('1.8.0_514 is Java 8', JavaMajorOfVersion('1.8.0_514'), 8);
  CheckNumber('25.0.5 is Java 25', JavaMajorOfVersion('25.0.5'), 25);
  CheckNumber('17 is Java 17', JavaMajorOfVersion('17'), 17);
  CheckNumber('nothing is no release', JavaMajorOfVersion('abc'), 0);
  SetLength(Runtimes, 2);
  Runtimes[0] := ParseReleaseFile('IMPLEMENTOR="N/A"' + LineEnding + 'JAVA_VERSION="25.0.5"' + LineEnding,
    '/usr/local/lib/jvm/openjdk-25');
  Runtimes[1] := ParseReleaseFile('JAVA_VERSION="1.8.0_514"' + LineEnding + 'OS_NAME="Linux"' + LineEnding,
    '/usr/local/lib/jvm/openjdk-8');
  CheckNumber('a release file: Java 25', Runtimes[0].Major, 25);
  CheckText('its java', Runtimes[0].JavaPath, '/usr/local/lib/jvm/openjdk-25/bin/java');
  CheckNumber('a release file: Java 8', Runtimes[1].Major, 8);
  CheckNumber('a version that names none wants Java 8', WantedJavaMajor(0), 8);
  Overrides := nil;
  Check('Java 8 for Java 8', ChooseRuntime(8, Runtimes, Overrides, '', Choice, Problem) and
    (Choice.JavaPath = '/usr/local/lib/jvm/openjdk-8/bin/java'));
  Check('Java 25 for Java 17', ChooseRuntime(17, Runtimes, Overrides, '', Choice, Problem) and
    (Choice.JavaPath = '/usr/local/lib/jvm/openjdk-25/bin/java') and (Pos('made for Java 17', Choice.Reason) > 0));
  Check('Java 25 for Java 25', ChooseRuntime(25, Runtimes, Overrides, '', Choice, Problem) and (Choice.Major = 25));
  Check('the Java setting for Java 21', ChooseRuntime(21, Runtimes, Overrides, '/opt/jdk/bin/java', Choice, Problem) and
    (Choice.JavaPath = '/opt/jdk/bin/java'));
  Check('but not for Java 8', ChooseRuntime(8, Runtimes, Overrides, '/opt/jdk/bin/java', Choice, Problem) and
    (Choice.JavaPath = '/usr/local/lib/jvm/openjdk-8/bin/java'));
  SetLength(Overrides, 1);
  Overrides[0].Major := 8;
  Overrides[0].JavaPath := '/opt/jdk8/bin/java';
  Check('a Java8 setting wins', ChooseRuntime(8, Runtimes, Overrides, '', Choice, Problem) and
    (Choice.JavaPath = '/opt/jdk8/bin/java'));
  SetLength(Runtimes, 1);
  Overrides := nil;
  Check('no Java 8: refused, naming openjdk8', not ChooseRuntime(8, Runtimes, Overrides, '', Choice, Problem) and
    (Pos('openjdk8', Problem) > 0));
  Check('Java 25 does not stand in for 8', not ChooseRuntime(8, Runtimes, Overrides, '', Choice, Problem));
  Runtimes := nil;
  Check('no Java at all: refused, naming openjdk', not ChooseRuntime(25, Runtimes, Overrides, '', Choice, Problem) and
    (Pos('openjdk package', Problem) > 0));
end;

procedure TestLegacyVersions;
var
  Details: TVersionDetails;
  Choices: TLaunchChoices;
  Problem: string;
  Line: TStringArray;
  ClassPath: string;
begin
  Choices := Default(TLaunchChoices);
  Choices.GameFolder := '/home/user/.minecraft';
  Choices.LibrariesFolder := '/home/user/.minecraft/libraries';
  Choices.AssetsFolder := '/home/user/.minecraft/assets';
  Choices.NativesFolder := '/home/user/.minecraft/versions/1.12.2/natives';
  Choices.ClientJar := '/home/user/.minecraft/versions/1.12.2/1.12.2.jar';
  Choices.LoggingConfigPath := '/home/user/.minecraft/assets/log_configs/client-1.12.xml';
  Choices.PlayerName := 'SamplePlayer';
  Choices.PlayerId := '0123456789abcdef0123456789abcdef';
  Choices.AccessToken := 'minecraft-access-token';
  Choices.MemoryMegabytes := 2048;

  Check('1.12.2 parses', ParseVersionDetails(Sample('version_1.12.2.json'), SystemRuleContext, Details, Problem));
  CheckNumber('1.12.2 wants Java 8', WantedJavaMajor(Details.JavaMajor), 8);
  CheckText('on LWJGL 2.9.4''s nightly', Details.LwjglVersion, '2.9.4-nightly-20150209');
  CheckText('1.12.2 runs on the system''s LWJGL 2', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckNumber('the generation', SystemLwjglGeneration(Details), 2);
  CheckNumber('libraries: the natives left out', Length(Details.Libraries), 4);
  Line := GameCommandLine(Details, Choices);
  Check('no os.name for LWJGL 2', not Contains(Line, '-Dos.name=Linux'));
  Check('nor LWJGL 3''s options', not Contains(Line, '-Dorg.lwjgl.opengl.contextAPI=EGL'));
  Check('LWJGL 2''s natives', Contains(Line, '-Dorg.lwjgl.librarypath=/usr/local/lib/lwjgl/2.9.4'));
  Check('the old VM arguments', Contains(Line, '-Djava.library.path=/home/user/.minecraft/versions/1.12.2/natives'));
  Check('the logging configuration',
    Contains(Line, '-Dlog4j.configurationFile=/home/user/.minecraft/assets/log_configs/client-1.12.xml'));
  ClassPath := '';
  if IndexIn(Line, '-cp') >= 0 then
    ClassPath := Line[IndexIn(Line, '-cp') + 1];
  CheckText('the system''s LWJGL 2 jars in place of Mojang''s', ClassPath,
    '/home/user/.minecraft/libraries/com/mojang/patchy/1.3.9/patchy-1.3.9.jar:' +
    '/usr/local/lib/lwjgl/2.9.4/lwjgl.jar:/usr/local/lib/lwjgl/2.9.4/lwjgl_util.jar:' +
    '/home/user/.minecraft/libraries/net/java/jinput/jinput/2.0.5/jinput-2.0.5.jar:' +
    '/home/user/.minecraft/versions/1.12.2/1.12.2.jar');
  Check('--versionType filled', (IndexIn(Line, '--versionType') > 0) and
    (Line[IndexIn(Line, '--versionType') + 1] = 'release'));
  Check('no placeholder left in 1.12.2''s', Pos('${', ShownCommandLine(Line, '')) = 0);

  Check('1.7.10 parses', ParseVersionDetails(Sample('version_1.7.10.json'), SystemRuleContext, Details, Problem));
  CheckNumber('1.7.10 names no Java: Java 8', WantedJavaMajor(Details.JavaMajor), 8);
  CheckText('on LWJGL 2.9.1 (the macOS nightly left out)', Details.LwjglVersion, '2.9.1');
  CheckText('2.9.1 runs on 2.9.4''s', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckText('its natives'' folder', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/2.9.4');
  CheckNumber('libraries: the natives and the macOS nightly left out', Length(Details.Libraries), 4);
  Choices.NativesFolder := '/home/user/.minecraft/versions/1.7.10/natives';
  Choices.ClientJar := '/home/user/.minecraft/versions/1.7.10/1.7.10.jar';
  Line := GameCommandLine(Details, Choices);
  Check('1.7.10''s class path has the system''s jars', (IndexIn(Line, '-cp') >= 0) and
    (Pos('/usr/local/lib/lwjgl/2.9.4/lwjgl.jar:/usr/local/lib/lwjgl/2.9.4/lwjgl_util.jar:',
    Line[IndexIn(Line, '-cp') + 1]) > 0) and (Pos('lwjgl-2.9.1', Line[IndexIn(Line, '-cp') + 1]) = 0));
  Check('--userProperties filled', (IndexIn(Line, '--userProperties') > 0) and
    (Line[IndexIn(Line, '--userProperties') + 1] = '{}'));
  Check('no placeholder left in 1.7.10''s', Pos('${', ShownCommandLine(Line, '')) = 0);
  Details.VirtualAssets := True;
  Details.AssetsId := 'legacy';
  CheckText('virtual assets: game_assets', GameAssetsFolder(Details, Choices), '/home/user/.minecraft/assets/virtual/legacy');
  Details.AssetsInResources := True;
  CheckText('pre-1.6: the resources', GameAssetsFolder(Details, Choices), '/home/user/.minecraft/resources');

  Check('1.16.5 parses', ParseVersionDetails(Sample('version_1.16.5.json'), SystemRuleContext, Details, Problem));
  CheckNumber('1.16.5 wants Java 8', WantedJavaMajor(Details.JavaMajor), 8);
  CheckText('on LWJGL 3.2.2', Details.LwjglVersion, '3.2.2');
  CheckNumber('libraries: the natives left out', Length(Details.Libraries), 2);
  Check('-XstartOnFirstThread left out', not Contains(Details.JvmArguments, '-XstartOnFirstThread'));
  CheckText('1.16.5 runs on the system''s LWJGL 3.2', UnsupportedBecause(Details, SystemLwjglReleases), '');
  CheckText('with 3.2.2''s natives', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/3.2.2');
  Choices.NativesFolder := '/home/user/.minecraft/versions/1.16.5/natives';
  Choices.ClientJar := '/home/user/.minecraft/versions/1.16.5/1.16.5.jar';
  Line := GameCommandLine(Details, Choices);
  Check('LWJGL 3''s os.name for 1.16.5', Contains(Line, '-Dos.name=Linux'));
  Check('3.2.2''s natives for 1.16.5', Contains(Line, '-Dorg.lwjgl.librarypath=/usr/local/lib/lwjgl/3.2.2'));
  Check('Mojang''s LWJGL 3.2.2 jar kept', (IndexIn(Line, '-cp') >= 0) and
    (Pos('/home/user/.minecraft/libraries/org/lwjgl/lwjgl/3.2.2/lwjgl-3.2.2.jar', Line[IndexIn(Line, '-cp') + 1]) > 0));
  Details.LwjglVersion := '3.2.1';
  CheckText('3.2.1 (1.14) on 3.2.2''s natives', SystemLwjglFolder(Details), '/usr/local/lib/lwjgl/3.2.2');
  Details.LwjglVersion := '3.1.6';
  Check('3.1.6 (1.13) is refused', Pos('LWJGL 3.1.6', UnsupportedBecause(Details, SystemLwjglReleases)) > 0);
end;

procedure TestAccounts;
var
  Code: TDeviceCode;
  Tokens: TMicrosoftTokens;
  Xbox: TXboxToken;
  Problem: string;
  AccessToken: string;
  Name, Id: string;
  Request: TJsonValue;
begin
  CheckText('the device code request', DeviceCodeRequest('my-client'),
    'client_id=my-client&scope=XboxLive.signin+offline_access');
  CheckText('the device token request', DeviceTokenRequest('my-client', 'abc'),
    'grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&client_id=my-client&device_code=abc');
  CheckText('the refresh request', RefreshTokenRequest('my-client', 'M.C/x'),
    'grant_type=refresh_token&client_id=my-client&refresh_token=M.C%2Fx&scope=XboxLive.signin+offline_access');
  Check('a device code', ParseDeviceCode(Sample('device_code.json'), Code, Problem));
  CheckText('the code to enter', Code.UserCode, 'ABCD-EFGH');
  CheckText('where', Code.VerificationUri, 'https://www.microsoft.com/link');
  CheckNumber('how often to ask', Code.Interval, 5);
  Check('tokens granted', ParseTokenAnswer(Sample('token_granted.json'), Tokens, Problem) = TokenGranted);
  CheckText('the refresh token', Tokens.RefreshToken, 'M.C-refresh-token');
  Check('still pending', ParseTokenAnswer(Sample('token_pending.json'), Tokens, Problem) = TokenPending);
  Check('declined', ParseTokenAnswer(Sample('token_declined.json'), Tokens, Problem) = TokenDeclined);
  Check('garbage refused', ParseTokenAnswer('<html>', Tokens, Problem) = TokenRefused);

  Request := ParseJson(XboxUserRequest('EwB-token'));
  CheckText('Xbox user request: the ticket', Request.GetString('Properties.RpsTicket'), 'd=EwB-token');
  CheckText('Xbox user request: the relying party', Request.GetString('RelyingParty'), 'http://auth.xboxlive.com');
  Request.Free;
  Request := ParseJson(XboxSecurityTokenRequest('xbl-user-token'));
  CheckText('XSTS request: the user token', Request.GetString('Properties.UserTokens[0]'), 'xbl-user-token');
  CheckText('XSTS request: Minecraft''s services', Request.GetString('RelyingParty'), 'rp://api.minecraftservices.com/');
  Request.Free;
  Check('an Xbox user token', ParseXboxToken(Sample('xbox_user.json'), Xbox, Problem));
  CheckText('its user hash', Xbox.UserHash, '1234567890123456789');
  Check('an XSTS token', ParseXboxToken(Sample('xbox_security.json'), Xbox, Problem));
  CheckText('its xuid', Xbox.Xuid, '2535400000000000');
  Request := ParseJson(MinecraftLoginRequest(Xbox));
  CheckText('the Minecraft login', Request.GetString('identityToken'), 'XBL3.0 x=1234567890123456789;xsts-token');
  Request.Free;
  Check('Xbox''s refusal explained', Pos('no Xbox profile', XboxRefusal(Sample('xbox_refused.json'))) > 0);
  Check('a Minecraft token', ParseMinecraftLogin(Sample('minecraft_login.json'), AccessToken, Problem));
  CheckText('its value', AccessToken, 'minecraft-access-token');
  Check('the game owned', OwnsMinecraft(Sample('entitlements.json')));
  Check('the game not owned', not OwnsMinecraft(Sample('entitlements_none.json')));
  Check('a profile', ParseProfile(Sample('profile.json'), Name, Id, Problem));
  CheckText('the player''s name', Name, 'SamplePlayer');
  CheckText('the player''s id', Id, '0123456789abcdef0123456789abcdef');
  Check('no profile yet', not ParseProfile(Sample('profile_missing.json'), Name, Id, Problem) and
    (Pos('player name', Problem) > 0));
end;

begin
  Samples := ParamStr(1);
  if Samples = '' then
    Samples := 'tools/McLauncherTest/samples';
  TestRules;
  TestPaths;
  TestVersionList;
  TestVersionDetails;
  TestAssets;
  TestArguments;
  TestRuntimes;
  TestLegacyVersions;
  TestAccounts;
  WriteLn('[mclauncher] ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then
    Halt(1);
end.
