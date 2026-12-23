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
  What the launcher keeps, in the user's settings (Configuration.Locations:
  $HOME/.settings, the user's alone, 0600), group MinecraftLauncher:

    ClientId = ID          the Azure application signing in (it must be
                           allowed to use Minecraft's services); none is
                           built in
    RefreshToken = TOKEN   the Microsoft account's refresh token, the
                           only secret kept: deleted by Sign Out
    Version = ID           the version last played ('' the latest release)
    Java = PATH            the Java of versions made for Java 9 and
                           later, when set (McLauncher.Runtimes)
    Java8, Java25, ... = PATH
                           the Java of versions made for that release
                           (else the system's JDKs are looked through)
    MemoryMegabytes = N    the Java heap (2048)
    GameFolder = PATH      $HOME/.minecraft unless set
}
unit McLauncher.Settings;

{$mode objfpc}
{$H+}

interface

uses
  McLauncher.Runtimes;

const
  DefaultMemoryMegabytes = 2048;

type
  TLauncherSettings = record
    ClientId: string;
    RefreshToken: string;
    VersionId: string;
    { '' unless the user set it. }
    JavaPath: string;
    JavaOverrides: TJavaOverrides;
    MemoryMegabytes: Integer;
    GameFolder: string;
  end;

function RememberedSettings: TLauncherSettings;
procedure RememberRefreshToken(const Token: string);
procedure RememberVersion(const VersionId: string);

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations;

const
  Group = 'MinecraftLauncher/';
  { The releases a JavaN setting is read for. }
  NewestOverriddenJava = 40;

function RememberedSettings: TLauncherSettings;
var
  Store: TSettings;
  Home: string;
  Major: Integer;
  Path: string;
begin
  Store := OpenSettings;
  try
    Result.ClientId := Trim(Store.ReadString(Group + 'ClientId', ''));
    Result.RefreshToken := Store.ReadString(Group + 'RefreshToken', '');
    Result.VersionId := Store.ReadString(Group + 'Version', '');
    Result.JavaPath := Trim(Store.ReadString(Group + 'Java', ''));
    Result.JavaOverrides := nil;
    for Major := OldestJavaMajor to NewestOverriddenJava do
    begin
      Path := Trim(Store.ReadString(Group + 'Java' + IntToStr(Major), ''));
      if Path = '' then
        Continue;
      SetLength(Result.JavaOverrides, Length(Result.JavaOverrides) + 1);
      Result.JavaOverrides[High(Result.JavaOverrides)].Major := Major;
      Result.JavaOverrides[High(Result.JavaOverrides)].JavaPath := Path;
    end;
    Result.MemoryMegabytes := Store.ReadIntegerWithin(Group + 'MemoryMegabytes', DefaultMemoryMegabytes, 512, 65536);
    Home := CurrentHome;
    if Home = '' then
      Home := '/tmp';
    Result.GameFolder := Store.ReadString(Group + 'GameFolder', ExcludeTrailingPathDelimiter(Home) + '/.minecraft');
  finally
    Store.Free;
  end;
end;

procedure RememberRefreshToken(const Token: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    if Token = '' then
      Store.Delete(Group + 'RefreshToken')
    else
      Store.WriteString(Group + 'RefreshToken', Token);
    Store.Flush;
  finally
    Store.Free;
  end;
end;

procedure RememberVersion(const VersionId: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(Group + 'Version', VersionId);
    Store.Flush;
  finally
    Store.Free;
  end;
end;

end.
