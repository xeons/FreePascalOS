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
  desktop - the desktop shell: wallpaper, icons and the taskbar

  desktop [-w IMAGE]

  Becomes the display server's shell (one runs at a time) and shows a
  desktop on every display (the wallpaper the user chose; on the first,
  the system's icons, the files of ~/Desktop and an icon for each
  installed program, with the desktop's menus) and a taskbar along an
  edge of the first display
  (the bottom unless moved): the Start menu (the programs by category,
  Lock, Log off, Suspend and Shut down, through the session manager
  that started it), the pinned programs and the other programs'
  windows grouped by program (a click activates or minimizes; a right
  click opens the program's menu with its recent and pinned items and
  tasks, a Shift+right click the window's menu; the pointer resting on
  a button shows live thumbnails and peeks), the virtual desktops'
  switcher, the notification area with hidden icons behind a chevron,
  programs' notifications and a clock with a calendar, and the
  show-desktop button; on the taskbar itself, its menu (arranging
  windows, the task manager, locking, properties). Maximized windows
  stop beside the taskbar. The Super keys work the taskbar, the windows
  and the virtual desktops (Super+Tab: the overview), Alt+Tab switches
  windows, Ctrl+Shift+Escape opens the task manager (or brings the one
  it opened forward), Super+L and Ctrl+Alt+L lock the screen (the
  session manager shows the lock screen). -w names a wallpaper image,
  kept for when images can be read (libimage); until then the drawn
  design shows. The image is kept in the user's settings
  (Desktop/Wallpaper), so a desktop started without -w shows the one
  chosen last. Its settings are taken at once when they change while it
  runs (Desktop.Settings, Desktop.TaskbarSettings): the clock's format,
  the wallpaper, a new time zone and the taskbar's options. Once ready it
  starts the programs Desktop/StartupPrograms names
  (Desktop.StartupPrograms).

  Prints what happens, a line each:

    place NAME X Y        where NAME is on the screen (pixels): start,
                          pinned-PROGRAM, group-PROGRAM, menu-TEXT,
                          thumbnail-TITLE, desktop-N, show-desktop,
                          start-category-CATEGORY, start-lock,
                          start-logoff, start-suspend and
                          start-shutdown (when the menu opens),
                          start-COMMAND (when its category's submenu
                          opens), icon-COMMAND, task-TITLE,
                          context-ITEM (a button's menu),
                          taskbar-task-manager (the taskbar's menu),
                          clock, notification-N, network-settings (the
                          network pop-up's button), volume-N, volume-mute,
                          volume-settings (the volume control's)
    task N STATE TITLE    a window of another program is new or changed
                          (STATE: shown, active, minimized, hidden)
    task-icon N NAME      its icon is new: the icon theme's NAME
                          (app-text-editor), pictures (its program's
                          own), or none
    task-gone N           that window is gone
    programs N            how many programs it offers (the folders
                          under /app); skipped program folder PATH:
                          WHY for a folder that describes none
    started COMMAND       a program was started (cannot start COMMAND:
                          it is not installed)
    menu TEXT             a Start menu item was chosen
    context ITEM          a task button's menu item was chosen (context
                          task manager: the taskbar's menu's)
    hotkey task manager   Ctrl+Shift+Escape was pressed
    hotkey lock           Super+L or Ctrl+Alt+L was pressed
    locking, suspending   the session manager is asked to lock the
                          screen, or to suspend
    clock HH:MM           the time the clock shows now (clock H:MM AM
                          in twelve hours)
    notification N TEXT   a notification icon is shown (notification-gone N)
    tooltip TEXT          a notification icon's tooltip is shown
                          (the network's: "eth0: 10.0.2.15 - connected",
                          with an em dash)
    network-popup         the network icon's list of interfaces opened,
                          then network-popup-row NAME SUMMARY for each
    asking shut down      Shut down asks first (then shut down cancelled,
                          or shutting down)
    asking log off        Log off asks first (then log off cancelled, or
                          logging off)
    desktop: asked to end (REASON)
                          the desktop was asked to end (log-off,
                          shutdown, ...) and ends
    wallpaper IMAGE       the wallpaper image chosen (-w, or kept, or
                          changed in the settings)

  The units are in userland/system/desktop: Desktop.Shell (putting it
  together, Desktop.ShellKeys), Desktop.DesktopWindow and
  Desktop.Wallpaper (the desktop), its icons (Desktop.IconView,
  Desktop.DesktopItems, Desktop.DesktopFolder, Desktop.IconArrangement,
  Desktop.IconPainting, Desktop.IconSettings, Desktop.DropRules), their
  menus and commands (Desktop.DesktopMenus, Desktop.DesktopCommands,
  Desktop.FileActions, Desktop.ShortcutWizard,
  Desktop.IconSettingsDialog), Desktop.Programs (what it offers and
  starting it), Desktop.Taskbar and its parts (Desktop.TaskBand,
  Desktop.TaskButtons, Desktop.TaskGroups, Desktop.TaskLayout,
  Desktop.TaskbarPreviews, Desktop.ThumbnailPopup, Desktop.ProgramMenu,
  Desktop.WindowMenu, Desktop.TaskbarMenu, Desktop.DesktopSwitcher,
  Desktop.TaskbarTray, Desktop.NotificationArea, Desktop.Balloons,
  Desktop.CalendarFlyout, Desktop.ShowDesktopButton, the dimensions in
  Desktop.TaskbarMetrics, the options in
  Desktop.TaskbarOptions and Desktop.TaskbarSettings), the virtual
  desktops (Desktop.VirtualDesktops, Desktop.TaskView), the window
  switcher (Desktop.WindowSwitcher), Controls.PictureGrid,
  Desktop.ProgramPictures and Desktop.SmallPictures (the pictures),
  Desktop.Locking (locking and suspending), Desktop.Report (what it
  prints).
}
program DesktopShell;

{$mode objfpc}
{$H+}

uses
  Abi.SystemCalls,
  Util.CommandLine,
  Util.Messages,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Desktop.Wallpaper,
  Desktop.Report,
  Desktop.Shell,
  Desktop.Settings,
  Desktop.StartupPrograms;

const
  Usage = 'Usage: desktop [-w IMAGE]'#10 +
    'Show the desktop and the taskbar (the display server''s shell).'#10 +
    '  -w IMAGE  a wallpaper image (shown once images can be read)'#10;
  OptionWallpaper = 1;

procedure ReadOptions;
var
  CommandLine: TCommandLine;
  Code: Integer;
  OptionValue: string;
begin
  CommandLine := TCommandLine.Create([CommandOption('w', 'wallpaper', True, OptionWallpaper)], Usage);
  try
    while CommandLine.NextOption(Code, OptionValue) do
      if Code = OptionWallpaper then
        WallpaperImagePath := OptionValue;
    if CommandLine.OperandCount > 0 then
      FailWithUsageHint('no operands are taken');
  finally
    CommandLine.Free;
  end;
end;

{ A wallpaper named with -w is kept for the next time; without one, the
  one kept last is shown. }
procedure KeepOrTakeWallpaper;
begin
  if WallpaperImagePath <> '' then
    RememberWallpaper(WallpaperImagePath)
  else
    WallpaperImagePath := RememberedWallpaper;
  if WallpaperImagePath <> '' then
    Say('wallpaper ' + WallpaperImagePath);
end;

var
  Error: LongInt;
  Shell: TShell;
begin
  ReadOptions;
  Error := ConnectToDisplay;
  if Error <> ErrorNone then
    FailWithError(1, Error, 'the display server');
  if not RegisterAsShell then
    Fail(1, 'another shell is running');
  KeepOrTakeWallpaper;
  { The desktop's windows never close by themselves; it runs until the
    display server goes. }
  QuitWhenLastWindowCloses := False;
  Shell := TShell.Create;
  Say('desktop: ready');
  StartStartupPrograms;
  RunMessageLoop;
  Shell.Free;
end.
