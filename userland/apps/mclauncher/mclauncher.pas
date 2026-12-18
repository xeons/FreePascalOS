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

  A window (McLauncher.MainWindow) to sign in, choose a version and play.
  Signing in uses Microsoft's device code sign-in: the launcher shows a
  code, the player enters it at microsoft.com/link in a browser and
  signs in there, never in the launcher; Xbox Live and Minecraft's
  services then give the game's token, after the account is checked to
  own the game. Only the Microsoft refresh token is kept, in the user's
  settings (McLauncher.Settings).

  Play fetches what the version needs from Mojang's servers into
  ~/.minecraft (McLauncher.GameFiles; each file checked by its SHA-1)
  and starts java (the openjdk package) with LWJGL's native libraries
  from the system (the lwjgl package) in place of the Linux ones the
  game lists (McLauncher.Arguments). Versions that use GLFW work
  (LWJGL 3.4.1: up to 26.2); later ones use SDL3, not ported yet.

  Prints what happens, a line each:

    versions N, latest release ID
    code CODE at URI          the code to enter, and where
    signed in as NAME, signed out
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
  Windowing.Windows,
  McLauncher.MainWindow;

var
  Window: TLauncherWindow;
begin
  Window := TLauncherWindow.Create;
  Window.Show;
  RunMessageLoop;
end.
