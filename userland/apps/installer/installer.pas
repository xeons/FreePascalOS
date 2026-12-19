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
  installer - install the system on this computer, in a window

  installer

  A wizard (Installer.MainWindow) over libinstallation, asking what
  setup asks: language, region and time zone, keyboard (with a field to
  try it), network (optional), disk (guided: the disk erased; or
  manual partitioning over a map of the disk), user, computer name,
  packages, then a summary to confirm; the installation runs with its
  progress and log, and the last page restarts the computer. Needs
  root (the live session runs it as root).

  Prints what happens, a line each (Installer.Output): page NAME,
  place NAME X Y, summary LINE, refused PROBLEM, step TITLE, finished
  ok|failed, exit.
}
program installer;

{$mode objfpc}
{$H+}

uses
  Windowing.Windows,
  Controls.MessageBoxes,
  Util.Accounts,
  Installer.MainWindow;

var
  Window: TInstallerWindow;
begin
  if CurrentUserId <> RootId then
  begin
    ShowMessageBox('Install FreePascalOS', 'The installer needs an administrator: start it as root.', MessageOk,
      SignError);
    Halt(1);
  end;
  Window := TInstallerWindow.Create;
  Window.Show;
  RunMessageLoop;
end.
