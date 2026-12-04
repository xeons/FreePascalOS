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
  logviewer - the records of the system's log, in a window

  logviewer [CHANNEL]

  The channels of the log service on the left (System, Security,
  Application, Setup and those sources registered, with how many
  records each holds, and the user's custom views), the records of the
  one chosen in a list - level, time, source, event, user, process and
  message, sorted by any column - and every part of the record chosen
  under it, with a Copy button. Above the list a filter: the levels,
  a source, a time range (the last hour, day or week, or a range of
  one's own), a process or user and a text; a filter is saved as a
  custom view (the user's settings, group LogViewer). New records show
  as they come (Live). Export writes the records shown as text, JSON or
  CSV; administrators clear a channel (asked first) and set how much it
  keeps (Properties). Users see the Application channel and their own
  records of the others; Security is for administrators and the group
  "logreaders".

  Prints what happens, a line each: "logviewer: records N" after each
  query, "chose NAME", "view NAME", "sort KEY ORDER", "live on|off",
  "new records N", "exported N PATH", "saved view NAME", "place NAME X
  Y" (the tree, the list, the search box, the details and the Copy
  button, screen pixels) and "exit".

  The units are in userland/apps/logviewer: LogViewer.MainWindow,
  LogViewer.ChannelTree, LogViewer.FilterBar, LogViewer.RecordList and
  LogViewer.RecordSource (the list of the program's rows, filled a page
  at a time), LogViewer.DetailsPane, LogViewer.SavedViews,
  LogViewer.ViewNameDialog, LogViewer.PropertiesDialog,
  LogViewer.Exporting and LogViewer.Output.
}
program LogViewer;

{$mode objfpc}
{$H+}

uses
  Windowing.Windows,
  LogViewer.MainWindow;

var
  Window: TLogViewerWindow;
begin
  Window := TLogViewerWindow.Create;
  Window.Show;
  Window.Start;
  RunMessageLoop;
  Window.Free;
end.
