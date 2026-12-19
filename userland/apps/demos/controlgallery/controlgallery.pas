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
  controlgallery - every control and common dialog of the controls
  library (libcontrols) in one window, for trying and testing them

  controlgallery [PAGE]

  The categories down the left, each a tab control of pages
  (Gallery.Catalog); every page shows its controls in their states
  (enabled, disabled, checked, ...), options that change their
  properties, and logs what they report in the event log under it.
  PAGE is the id of the page to start on (form, checklist, buttons,
  toggles, editboxes, text, listboxes, trees, listviews, itemviews,
  ranges, dates, panels, layout, tabs, childwindows, menus, toolbars,
  pictures, charts, colors, filedialogs, commondialogs, messages); the
  first, form, without one.

  What it prints, a line each, is the event log's lines and where its
  controls are ("place NAME X Y", for tests to click them):
  Gallery.MainWindow, Gallery.Navigator and each page's unit say which.
  File > Exit ends it.
}
program ControlGallery;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Gallery.Output,
  Gallery.MainWindow;

var
  Window: TGalleryWindow;
begin
  Window := TGalleryWindow.Create;
  if (ParamCount >= 1) and not Window.Navigator.ShowPageById(ParamStr(1)) then
    Say('no page ' + ParamStr(1));
  Window.Show;
  Window.TellPlaces;
  RunMessageLoop;
end.
