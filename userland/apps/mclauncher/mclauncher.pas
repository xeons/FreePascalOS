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
  mclauncher - sign in with a Microsoft account and play Minecraft: Java
  Edition

  mclauncher
  mclauncher --runtimes

  --runtimes prints the JDKs the launcher finds (McLauncher.Runtimes),
  "runtime Java N VERSION HOME" a line, and ends. Otherwise a window (McLauncher.MainWindow) to sign in, choose a version and play.
  Signing in uses Microsoft's device code sign-in: the launcher shows a
  code, the player enters it at microsoft.com/link in a browser and
  signs in there, never in the launcher; Xbox Live and Minecraft's
  services then give the game's token, after the account is checked to
  own the game. Only the Microsoft refresh token is kept, in the user's
  settings (McLauncher.Settings).

  Play fetches what the version needs from Mojang's servers into
  ~/.minecraft (McLauncher.GameFiles; each file checked by its SHA-1)
  and starts the Java the version was made for (McLauncher.Runtimes:
  Java 8, the openjdk8 package, for 1.16.5 and older; Java 25, the
  openjdk package, for the rest) with LWJGL's native libraries from the
  system in place of the Linux ones the game lists (McLauncher.Arguments),
  those of the version's LWJGL: 2.9.4 with its own jars (the lwjgl2
  package: Minecraft 1.12.2 and older), 3.2.2 (lwjgl322: 1.14 to 1.18),
  3.4.1 with GLFW (the lwjgl package: Minecraft 26.1 to 26.2) or 3.4.3 with SDL 3 (the lwjgl343
  package: 26.3 and later).

  Prints what happens, a line each:

    versions N, latest release ID
    code CODE at URI          the code to enter, and where
    signed in as NAME, signed out
    java HOW                  the Java chosen for the version (and why)
    lwjgl NATIVES             its LWJGL and the system's natives used
    started ID                the game is running
    failed: WHY
    exit

  The units are in userland/apps/mclauncher: McLauncher.Rules,
  McLauncher.Paths, McLauncher.Versions, McLauncher.Assets,
  McLauncher.Arguments and McLauncher.Accounts (plain logic, checked on
  the host by tools/McLauncherTest), McLauncher.Web, McLauncher.SignIn,
  McLauncher.GameFiles, McLauncher.Launching, McLauncher.Settings,
  McLauncher.Worker, McLauncher.MainWindow and McLauncher.Output.
}
program MinecraftLauncher;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  McLauncher.Output,
  McLauncher.Runtimes,
  McLauncher.MainWindow;

procedure SayRuntimes;
var
  Runtime: TJavaRuntime;
  Count: Integer;
begin
  Count := 0;
  for Runtime in FindRuntimes(SystemJvmRoot) do
  begin
    Say(Format('runtime Java %d %s %s', [Runtime.Major, Runtime.Version, Runtime.Home]));
    Inc(Count);
  end;
  Say(Format('runtimes %d in %s', [Count, SystemJvmRoot]));
end;

var
  Window: TLauncherWindow;
begin
  if (ParamCount = 1) and (ParamStr(1) = '--runtimes') then
  begin
    SayRuntimes;
    Exit;
  end;
  Window := TLauncherWindow.Create;
  Window.Show;
  RunMessageLoop;
end.
