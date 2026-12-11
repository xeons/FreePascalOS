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
  ShellTest: the plain logic of the desktop shell's taskbar and of the
  display server's window management, built for the host (make
  shell-test): grouping and laying out buttons, the virtual desktops'
  rules, snapping and shaking, the taskbar's place and options, arranging
  windows, and what the settings keep (the options, the notification
  icons' choices, the programs' menus), the wallpaper's placement,
  settings and slideshow, and the Start menu's ranking, options, pins,
  All Programs, search and recent item lists.

  Prints a line per check and "SHELL TEST: N passed, M failed" at the
  end; exits 1 if any failed.
}
program ShellTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  ShellTest.Checks,
  ShellTest.Server,
  ShellTest.Band,
  ShellTest.Options,
  ShellTest.DesktopIcons,
  ShellTest.Wallpaper,
  ShellTest.StartMenu;

begin
  CheckDesktopRules;
  CheckSnapGeometry;
  CheckShakes;
  CheckGrouping;
  CheckLayout;
  CheckOptions;
  CheckGeometry;
  CheckMetrics;
  CheckArrangement;
  CheckOptionStore;
  CheckProgramMenus;
  CheckDesktopSorting;
  CheckIconArrangement;
  CheckDesktopDrops;
  CheckWallpaperPlacement;
  CheckDesktopBackgroundSettings;
  CheckSlideshowChoice;
  CheckProgramRanking;
  CheckStartMenuOptions;
  CheckStartPinsAndNewPrograms;
  CheckProgramTree;
  CheckStartSearch;
  CheckRecentItemStorage;
  WriteLn(Format('SHELL TEST: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
    Halt(1);
end.
