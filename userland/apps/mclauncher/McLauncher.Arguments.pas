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
  The Java command line that starts a game version:

    java -XmxNm -XmsNm  SYSTEM OPTIONS  VERSION'S VM ARGUMENTS
         LOGGING ARGUMENT  MAIN CLASS  VERSION'S GAME ARGUMENTS

  with the version's placeholders (a dollar sign and a name in braces:
  auth_player_name, classpath, ...) filled in. The system's options make LWJGL use the system's
  native libraries:

    -Dos.name=Linux                LWJGL knows Windows, macOS, Linux and
                                   FreeBSD only; the system is a Unix it
                                   treats as Linux
    -Dorg.lwjgl.librarypath=...    /usr/local/lib/lwjgl/RELEASE: the
                                   natives of the version's LWJGL
                                   (the lwjgl and lwjgl343 ports)
    -Dorg.lwjgl.opengl.contextAPI=EGL
                                   OpenGL's functions through Mesa's EGL
    -Dorg.lwjgl.system.allocator=system
                                   the C library's malloc (no jemalloc)
    -Dio.netty.transport.noNative=true
                                   Netty without its Linux-only natives

  A placeholder the launcher does not know is left as it is, as other
  launchers do. Builds on the host too (tools/McLauncherTest).
}
unit McLauncher.Arguments;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  McLauncher.Versions;

const
  LauncherName = 'freepascalos-launcher';
  LauncherVersion = '1.0';
  { Where the LWJGL releases' native libraries are, a folder each. }
  SystemLwjglRoot = '/usr/local/lib/lwjgl';
  { The LWJGL releases the system has natives of: 3.4.1 with GLFW (the
    lwjgl port), 3.4.3 with SDL 3, shaderc, SPIRV-Cross and VMA too
    (lwjgl343). }
  SystemLwjglReleases: array[0..1] of TSystemLwjgl = (
    (Release: '3.4.1'; HasSdl: False; Games: 'Minecraft 26.1 to 26.2'),
    (Release: '3.4.3'; HasSdl: True; Games: 'Minecraft 26.3 and later'));

type
  TPlaceholder = record
    Name: string;
    Value: string;
  end;
  TPlaceholders = array of TPlaceholder;

  { What the command line is made from besides the version. }
  TLaunchChoices = record
    GameFolder: string;
    LibrariesFolder: string;
    AssetsFolder: string;
    NativesFolder: string;
    ClientJar: string;
    LoggingConfigPath: string;
    PlayerName: string;
    PlayerId: string;
    AccessToken: string;
    Xuid: string;
    ClientId: string;
    MemoryMegabytes: Integer;
  end;

procedure AddPlaceholder(var Placeholders: TPlaceholders; const Name, Value: string);
// Text with every placeholder of Placeholders (dollar, name in braces) replaced.
function FillPlaceholders(const Text: string; const Placeholders: TPlaceholders): string;

{ The class path: the libraries (in the version's order), then the client. }
function ClassPathOf(constref Details: TVersionDetails; const LibrariesFolder, ClientJar: string): string;

{ The placeholders a version's arguments use. }
function LaunchPlaceholders(constref Details: TVersionDetails; constref Choices: TLaunchChoices): TPlaceholders;

{ The folder of the natives of Details' LWJGL. }
function SystemLwjglFolder(constref Details: TVersionDetails): string;

{ The system's own VM options (above) for Details. }
function SystemJvmOptions(constref Details: TVersionDetails): TStringArray;

{ The arguments after the java program's name. }
function GameCommandLine(constref Details: TVersionDetails; constref Choices: TLaunchChoices): TStringArray;

{ Arguments as one line for a log, the access token hidden. }
function ShownCommandLine(const Arguments: TStringArray; const AccessToken: string): string;

implementation

procedure Append(var Items: TStringArray; const Item: string);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

procedure AddPlaceholder(var Placeholders: TPlaceholders; const Name, Value: string);
begin
  SetLength(Placeholders, Length(Placeholders) + 1);
  Placeholders[High(Placeholders)].Name := Name;
  Placeholders[High(Placeholders)].Value := Value;
end;

function FindPlaceholder(const Placeholders: TPlaceholders; const Name: string; out Value: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Placeholders) do
    if Placeholders[Index].Name = Name then
    begin
      Value := Placeholders[Index].Value;
      Exit(True);
    end;
  Value := '';
  Result := False;
end;

function FillPlaceholders(const Text: string; const Placeholders: TPlaceholders): string;
var
  Position: Integer;
  Closing: Integer;
  Name: string;
  Value: string;
begin
  Result := '';
  Position := 1;
  while Position <= Length(Text) do
  begin
    if (Text[Position] = '$') and (Position < Length(Text)) and (Text[Position + 1] = '{') then
    begin
      Closing := Position + 2;
      while (Closing <= Length(Text)) and (Text[Closing] <> '}') do
        Inc(Closing);
      if Closing <= Length(Text) then
      begin
        Name := Copy(Text, Position + 2, Closing - Position - 2);
        if FindPlaceholder(Placeholders, Name, Value) then
          Result := Result + Value
        else
          Result := Result + Copy(Text, Position, Closing - Position + 1);
        Position := Closing + 1;
        Continue;
      end;
    end;
    Result := Result + Text[Position];
    Inc(Position);
  end;
end;

function ClassPathOf(constref Details: TVersionDetails; const LibrariesFolder, ClientJar: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Details.Libraries) do
    Result := Result + LibrariesFolder + '/' + Details.Libraries[Index].Path + ':';
  Result := Result + ClientJar;
end;

function LaunchPlaceholders(constref Details: TVersionDetails; constref Choices: TLaunchChoices): TPlaceholders;
begin
  Result := nil;
  AddPlaceholder(Result, 'auth_player_name', Choices.PlayerName);
  AddPlaceholder(Result, 'version_name', Details.Id);
  AddPlaceholder(Result, 'game_directory', Choices.GameFolder);
  AddPlaceholder(Result, 'assets_root', Choices.AssetsFolder);
  AddPlaceholder(Result, 'game_assets', Choices.AssetsFolder);
  AddPlaceholder(Result, 'assets_index_name', Details.AssetsId);
  AddPlaceholder(Result, 'auth_uuid', Choices.PlayerId);
  AddPlaceholder(Result, 'auth_access_token', Choices.AccessToken);
  AddPlaceholder(Result, 'auth_session', 'token:' + Choices.AccessToken + ':' + Choices.PlayerId);
  AddPlaceholder(Result, 'auth_xuid', Choices.Xuid);
  AddPlaceholder(Result, 'clientid', Choices.ClientId);
  AddPlaceholder(Result, 'user_type', 'msa');
  AddPlaceholder(Result, 'user_properties', '{}');
  AddPlaceholder(Result, 'version_type', Details.Kind);
  AddPlaceholder(Result, 'natives_directory', Choices.NativesFolder);
  AddPlaceholder(Result, 'library_directory', Choices.LibrariesFolder);
  AddPlaceholder(Result, 'classpath_separator', ':');
  AddPlaceholder(Result, 'launcher_name', LauncherName);
  AddPlaceholder(Result, 'launcher_version', LauncherVersion);
  AddPlaceholder(Result, 'classpath', ClassPathOf(Details, Choices.LibrariesFolder, Choices.ClientJar));
  AddPlaceholder(Result, 'path', Choices.LoggingConfigPath);
end;

function SystemLwjglFolder(constref Details: TVersionDetails): string;
begin
  Result := SystemLwjglRoot + '/' + LwjglRelease(Details.LwjglVersion);
end;

function SystemJvmOptions(constref Details: TVersionDetails): TStringArray;
begin
  Result := nil;
  Append(Result, '-Dos.name=Linux');
  Append(Result, '-Dorg.lwjgl.librarypath=' + SystemLwjglFolder(Details));
  Append(Result, '-Dorg.lwjgl.opengl.contextAPI=EGL');
  Append(Result, '-Dorg.lwjgl.system.allocator=system');
  Append(Result, '-Dio.netty.transport.noNative=true');
end;

function GameCommandLine(constref Details: TVersionDetails; constref Choices: TLaunchChoices): TStringArray;
var
  Placeholders: TPlaceholders;
  Options: TStringArray;
  Index: Integer;
  Memory: Integer;
begin
  Result := nil;
  Placeholders := LaunchPlaceholders(Details, Choices);
  Memory := Choices.MemoryMegabytes;
  if Memory < 512 then
    Memory := 512;
  Append(Result, '-Xmx' + IntToStr(Memory) + 'm');
  Append(Result, '-Xms' + IntToStr(Memory div 4) + 'm');
  Options := SystemJvmOptions(Details);
  for Index := 0 to High(Options) do
    Append(Result, Options[Index]);
  for Index := 0 to High(Details.JvmArguments) do
    Append(Result, FillPlaceholders(Details.JvmArguments[Index], Placeholders));
  if (Details.LoggingArgument <> '') and (Choices.LoggingConfigPath <> '') then
    Append(Result, FillPlaceholders(Details.LoggingArgument, Placeholders));
  Append(Result, Details.MainClass);
  for Index := 0 to High(Details.GameArguments) do
    Append(Result, FillPlaceholders(Details.GameArguments[Index], Placeholders));
end;

function ShownCommandLine(const Arguments: TStringArray; const AccessToken: string): string;
var
  Index: Integer;
  Item: string;
begin
  Result := '';
  for Index := 0 to High(Arguments) do
  begin
    Item := Arguments[Index];
    if AccessToken <> '' then
      Item := StringReplace(Item, AccessToken, '<access token>', [rfReplaceAll]);
    if Index > 0 then
      Result := Result + ' ';
    if (Item = '') or (Pos(' ', Item) > 0) then
      Result := Result + '"' + Item + '"'
    else
      Result := Result + Item;
  end;
end;

end.
