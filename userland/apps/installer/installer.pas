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

  installer [--live]           install (--live: started by liveinstaller
                               on the installer image)
  installer --first-boot       set this system up at its first boot

  A wizard (Installer.MainWindow) over libinstallation, asking what
  setup asks: language, region and time zone, keyboard (with a field to
  try it), network (optional), disk (guided: the disk erased; or
  manual partitioning over a map of the disk), user, computer name,
  packages, then a summary to confirm; the installation runs with its
  progress and log, and the last page restarts the computer. Needs
  root (the live session runs it as root). With --first-boot (the
  session manager runs it so on a system not set up yet, Sys.FirstBoot)
  the same wizard without the disk and the packages sets the running
  system up, and its last page ends it for the login window.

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
  Sys.FirstBoot,
  Util.Accounts,
  Util.CommandLine,
  Util.Messages,
  Installer.MainWindow;

const
  Usage = 'Usage: installer [--live | --first-boot]'#10 +
    'Install FreePascalOS on a disk, or set this system up at its first boot.'#10;
  OptionLive = 1;
  OptionFirstBoot = 2;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  FirstBoot: Boolean;
  Window: TInstallerWindow;
begin
  FirstBoot := False;
  CommandLine := TCommandLine.Create([CommandOption(#0, 'live', False, OptionLive),
    CommandOption(#0, Copy(FirstBootModeOption, 3, MaxInt), False, OptionFirstBoot)], Usage);
  while CommandLine.NextOption(Code, Value) do
    if Code = OptionFirstBoot then
      FirstBoot := True;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('the installer takes no operands');
  CommandLine.Free;
  if CurrentUserId <> RootId then
  begin
    ShowMessageBox('Install FreePascalOS', 'The installer needs an administrator: start it as root.', MessageOk,
      SignError);
    Halt(1);
  end;
  Window := TInstallerWindow.Create(FirstBoot);
  Window.Show;
  RunMessageLoop;
end.
