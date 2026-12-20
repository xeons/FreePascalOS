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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The contents of libwindowing.so: the display server's protocol (and,
  built on it, what programs use to have windows).
}
unit Windowing.Contents;

{$mode objfpc}

interface

uses
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Accents,
  Windowing.ContourTheme,
  Windowing.SunriseTheme,
  Windowing.ClassicTheme,
  Windowing.ThemeSettings,
  Windowing.Connection,
  Windowing.WindowGeometry,
  Windowing.InputMetrics,
  Windowing.CaretSettings,
  Windowing.Displays,
  Windowing.MouseSettings,
  Windowing.TouchpadOptions,
  Windowing.TouchpadSettings,
  Windowing.KeyboardSettings,
  Windowing.LockSettings,
  Windowing.ScreenLock,
  Windowing.Fonts,
  Windowing.FontFamilies,
  Windowing.Messages,
  Windowing.HandleWatches,
  Windowing.SettingsChanges,
  Windowing.Shell,
  Windowing.WindowList,
  Windowing.WindowIcons,
  Windowing.SectionRequests,
  Windowing.PointerPictures,
  Windowing.WindowThumbnails,
  Windowing.TaskbarButtons,
  Windowing.Sessions,
  Windowing.Notifications,
  Windowing.EndRequests,
  Windowing.DataTransfer,
  Windowing.Clipboard,
  Windowing.PrimarySelection,
  Windowing.DragAndDrop,
  Windowing.SurfacePairs,
  Windowing.Windows;

implementation

end.
