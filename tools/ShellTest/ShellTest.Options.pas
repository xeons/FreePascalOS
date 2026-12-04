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
  The taskbar's options and where it goes (Desktop.TaskbarOptions,
  Desktop.TaskbarGeometry), arranging windows from its menu
  (Desktop.WindowArrangement), and what the settings keep: the options
  and the icons' choices (Desktop.TaskbarOptionStore) and the programs'
  menus (Configuration.ProgramMenuLists, Configuration.ProgramMenuStore,
  Desktop.ProgramMenuRows), in a settings store in memory.
}
unit ShellTest.Options;

{$mode objfpc}
{$H+}

interface

procedure CheckOptions;
procedure CheckGeometry;
procedure CheckMetrics;
procedure CheckArrangement;
procedure CheckOptionStore;
procedure CheckProgramMenus;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Configuration.Scopes,
  Configuration.Settings,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenuStore,
  SettingsTest.MemoryStorage,
  Desktop.TaskbarOptions,
  Desktop.TaskbarGeometry,
  Desktop.TaskbarMetrics,
  Desktop.TaskbarOptionStore,
  Desktop.WindowArrangement,
  Desktop.ProgramMenuRows,
  ShellTest.Checks;

function SameRectangle(const First, Second: TRectangle): Boolean;
begin
  Result := (First.Left = Second.Left) and (First.Top = Second.Top) and (First.Right = Second.Right) and
    (First.Bottom = Second.Bottom);
end;

procedure CheckOptions;
var
  Options: TTaskbarOptions;
begin
  Options := DefaultTaskbarOptions;
  Check('options: locked, at the bottom, combined when full to begin with', Options.Locked and
    (Options.Edge = EdgeBottom) and (Options.Combine = CombineWhenFull));
  CheckNumber('options: four virtual desktops to begin with', Options.DesktopCount, 4);
  Check('options: names read back', (EdgeFromName('left', EdgeBottom) = EdgeLeft) and
    (CombineFromName('never', CombineAlways) = CombineNever) and
    (IconVisibilityFromName('notifications', IconShown) = IconNotificationsOnly));
  Check('options: an unknown name gives the default', EdgeFromName('middle', EdgeTop) = EdgeTop);
  CheckText('options: a desktop without a name', DesktopName(Options, 2), 'Desktop 3');
  SetDesktopName(Options, 2, ' Music ');
  CheckText('options: a desktop with one', DesktopName(Options, 2), 'Music');
  CheckNumber('options: names before it are kept empty', Length(Options.DesktopNames), 3);
  RemoveDesktopName(Options, 0);
  CheckText('options: removing a desktop moves the names after it', DesktopName(Options, 1), 'Music');
  SetDesktopName(Options, 1, '');
  CheckNumber('options: no empty names at the end', Length(Options.DesktopNames), 0);
end;

procedure CheckGeometry;
var
  Options: TTaskbarOptions;
  Display: TRectangle;
begin
  Options := DefaultTaskbarOptions;
  Display := MakeRectangle(0, 0, 1280, 800);
  CheckNumber('taskbar: a row 40 high with large buttons', TaskbarThickness(Options), 40);
  Check('taskbar: along the bottom', SameRectangle(TaskbarRectangle(Display, EdgeBottom, 30, False),
    MakeRectangle(0, 770, 1280, 30)));
  Check('taskbar: hidden, a sliver stays', SameRectangle(TaskbarRectangle(Display, EdgeBottom, 30, True),
    MakeRectangle(0, 798, 1280, 30)));
  Check('taskbar: along the left', SameRectangle(TaskbarRectangle(Display, EdgeLeft, 64, False),
    MakeRectangle(0, 0, 64, 800)));
  Check('taskbar: hidden on the right', SameRectangle(TaskbarRectangle(Display, EdgeRight, 64, True),
    MakeRectangle(1278, 0, 64, 800)));
  Check('taskbar: its strip is not the windows''', SameRectangle(WorkAreaBeside(Display, EdgeTop, 30, False),
    MakeRectangle(0, 30, 1280, 770)));
  Check('taskbar: hiding itself, it keeps nothing', SameRectangle(WorkAreaBeside(Display, EdgeTop, 30, True),
    Display));
  Check('taskbar: dragged near an edge goes there', (NearestEdge(Display, 20, 400) = EdgeLeft) and
    (NearestEdge(Display, 640, 10) = EdgeTop) and (NearestEdge(Display, 1270, 300) = EdgeRight) and
    (NearestEdge(Display, 640, 790) = EdgeBottom));
  CheckNumber('taskbar: dragged to 82 high, two rows', RowsForThickness(Options, 82), 2);
  CheckNumber('taskbar: never more than the most rows', RowsForThickness(Options, 1000), MaximumRows);
  Options.SmallIcons := True;
  CheckNumber('taskbar: small buttons, a row 30 high', TaskbarThickness(Options), 30);
  Check('taskbar: small buttons leave the windows 30 more', SameRectangle(WorkAreaBeside(Display, EdgeBottom,
    TaskbarThickness(Options), False), MakeRectangle(0, 0, 1280, 770)));
  Options.Rows := 2;
  CheckNumber('taskbar: small buttons, two rows', TaskbarThickness(Options), 60);
  Options.Edge := EdgeRight;
  Options.SmallIcons := False;
  Options.Rows := 1;
  CheckNumber('taskbar: a column 62 wide', TaskbarThickness(Options), 62);
  Options.SmallIcons := True;
  CheckNumber('taskbar: a small buttons'' column 46 wide', TaskbarThickness(Options), 46);
end;

procedure CheckMetrics;
var
  Large: TTaskbarMetrics;
  Small: TTaskbarMetrics;
begin
  Large := TaskbarMetricsFor(False);
  Small := TaskbarMetricsFor(True);
  CheckNumber('metrics: large, 40 high', Large.RowThickness, 40);
  CheckNumber('metrics: large, a button every 62', Large.ButtonLength + Large.ButtonGap, 62);
  CheckNumber('metrics: large, 32 icons', Large.IconSize, 32);
  Check('metrics: large, the button inside the row', Large.ButtonThickness < Large.RowThickness);
  Check('metrics: large, the date under the clock', Large.ClockShowsDate);
  CheckNumber('metrics: small, 30 high', Small.RowThickness, 30);
  CheckNumber('metrics: small, a button every 46', Small.ButtonLength + Small.ButtonGap, 46);
  CheckNumber('metrics: small, 16 icons', Small.IconSize, 16);
  Check('metrics: small, only the time', not Small.ClockShowsDate);
  CheckNumber('metrics: the Start button''s room', Small.StartLength, Large.StartLength);
  CheckNumber('metrics: notification icons stay 16', Small.NotificationIconSize, Large.NotificationIconSize);
end;

procedure CheckArrangement;
var
  Frames: TFrames;
  Area: TRectangle;
begin
  Area := MakeRectangle(0, 0, 1200, 750);
  Frames := ArrangeWindows(ArrangeSideBySide, 2, Area, 26);
  Check('arrange: side by side, halves', SameRectangle(Frames[0], MakeRectangle(0, 0, 600, 750)) and
    SameRectangle(Frames[1], MakeRectangle(600, 0, 600, 750)));
  Frames := ArrangeWindows(ArrangeStacked, 3, Area, 26);
  Check('arrange: stacked, thirds of the height', SameRectangle(Frames[2], MakeRectangle(0, 500, 1200, 250)));
  Frames := ArrangeWindows(ArrangeStacked, 5, Area, 26);
  Check('arrange: more than three stacked, in two columns', (RectangleWidth(Frames[0]) = 600) and
    (Frames[4].Top > Frames[0].Top));
  Frames := ArrangeWindows(ArrangeCascade, 3, Area, 26);
  Check('arrange: cascaded, each a step on', (Frames[1].Left = 26) and (Frames[2].Top = 52) and
    (RectangleWidth(Frames[0]) = 800));
  CheckNumber('arrange: no windows, no frames', Length(ArrangeWindows(ArrangeCascade, 0, Area, 26)), 0);
end;

function MemorySettings(Storage: TMemoryStorage): TSettings;
begin
  Result := TSettings.Create(TSettingsScope.Create(Storage, False), nil);
end;

procedure CheckOptionStore;
var
  Storage: TMemoryStorage;
  Store: TSettings;
  Options: TTaskbarOptions;
  Back: TTaskbarOptions;
begin
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  Options := LoadTaskbarOptions(Store);
  Check('settings: nothing kept, the defaults', Options.Locked and (Length(Options.PinnedPrograms) = 3));
  Options.Locked := False;
  Options.AutoHide := True;
  Options.Edge := EdgeTop;
  Options.Rows := 3;
  Options.Combine := CombineAlways;
  Options.DesktopCount := 6;
  Options.PinnedPrograms := nil;
  AddText(Options.PinnedPrograms, 'notepad');
  SetDesktopName(Options, 1, 'Work');
  AddText(Options.ExtraClocks, ClockLine('Europe/London', 'London'));
  SaveTaskbarOptions(Store, Options);
  SaveIconVisibility(Store, NotificationIconKey('wintest', 3), IconNotificationsOnly);
  Store.Free;
  Store := MemorySettings(Storage);
  Back := LoadTaskbarOptions(Store);
  Check('settings: the options read back', not Back.Locked and Back.AutoHide and (Back.Edge = EdgeTop) and
    (Back.Rows = 3) and (Back.Combine = CombineAlways) and (Back.DesktopCount = 6));
  Check('settings: pinned programs, names and clocks read back', (Length(Back.PinnedPrograms) = 1) and
    (Back.PinnedPrograms[0] = 'notepad') and (DesktopName(Back, 1) = 'Work') and (Length(Back.ExtraClocks) = 1));
  Check('settings: an icon''s choice read back', LoadIconVisibility(Store, 'wintest.3') = IconNotificationsOnly);
  Check('settings: an icon never chosen is shown', LoadIconVisibility(Store, 'wintest.4') = IconShown);
  Store.WriteInteger('Taskbar/Rows', 99);
  CheckNumber('settings: a hand-edited row count is kept within bounds', LoadTaskbarOptions(Store).Rows, MaximumRows);
  Store.Free;
  Storage.Free;
end;

procedure CheckProgramMenus;
var
  Items: TProgramMenuItems;
  Item: TProgramMenuItem;
  Storage: TMemoryStorage;
  Store: TSettings;
  Tasks: TProgramTasks;
  Rows: TMenuRows;
  Writes: Integer;
begin
  Items := nil;
  PutFirst(Items, ProgramMenuItem('/a.txt', ''), 3);
  PutFirst(Items, ProgramMenuItem('/b.txt', ''), 3);
  PutFirst(Items, ProgramMenuItem('/a.txt', ''), 3);
  Check('menus: recent, the latest first and each once', (Length(Items) = 2) and (Items[0].Target = '/a.txt'));
  PutFirst(Items, ProgramMenuItem('/c.txt', ''), 2);
  CheckNumber('menus: recent, at most so many', Length(Items), 2);
  Items := nil;
  CountOpened(Items, ProgramMenuItem('/a.txt', 'A'), 5);
  CountOpened(Items, ProgramMenuItem('/b.txt', 'B'), 5);
  CountOpened(Items, ProgramMenuItem('/b.txt', ''), 5);
  Check('menus: frequent, the most opened first, counted', (Items[0].Target = '/b.txt') and (Items[0].Count = 2) and
    (Items[0].Title = 'B'));
  Check('menus: an item read back from its line', DecodeMenuItem(EncodeMenuItem(Items[0]), Item) and
    (Item.Target = '/b.txt') and (Item.Count = 2));
  CheckText('menus: an item without a title shows its name', ShownTitle(ProgramMenuItem('/home/user/notes.txt',
    '')), 'notes.txt');
  CheckText('menus: a folder shows its name', ShownTitle(ProgramMenuItem('/home/user/', '')), 'user');
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  NoteOpenedIn(Store, 'notepad', '/home/user/a.txt', '');
  NoteOpenedIn(Store, 'notepad', '/home/user/b.txt', '');
  NoteOpenedIn(Store, 'notepad', '/home/user/a.txt', '');
  ChangePinnedIn(Store, 'notepad', ProgramMenuItem('/home/user/todo.txt', 'To do'), True);
  Tasks := nil;
  Insert(ProgramTask('New window', '--new-window', 'action-new'), Tasks, 0);
  SetProgramTasksIn(Store, 'notepad', Tasks);
  Store.Free;
  Store := MemorySettings(Storage);
  Items := RecentItemsIn(Store, 'notepad');
  Check('menus: kept, recent items read back', (Length(Items) = 2) and (Items[0].Target = '/home/user/a.txt'));
  Items := FrequentItemsIn(Store, 'notepad');
  Check('menus: kept, frequent items read back', (Length(Items) = 2) and (Items[0].Count = 2));
  Check('menus: kept, pinned items read back', (Length(PinnedItemsIn(Store, 'notepad')) = 1) and
    (PinnedItemsIn(Store, 'notepad')[0].Title = 'To do'));
  Tasks := ProgramTasksIn(Store, 'notepad');
  Check('menus: kept, tasks read back', (Length(Tasks) = 1) and (Tasks[0].Arguments = '--new-window') and
    (Tasks[0].IconName = 'action-new'));
  Writes := Storage.WriteCount;
  SetProgramTasksIn(Store, 'notepad', Tasks);
  Store.Flush;
  CheckNumber('menus: the same tasks again write nothing', Storage.WriteCount, Writes);
  ForgetItemIn(Store, 'notepad', '/home/user/a.txt');
  CheckNumber('menus: a forgotten item leaves the recent list', Length(RecentItemsIn(Store, 'notepad')), 1);
  NoteOpenedIn(Store, 'not a name', '/x', '');
  CheckNumber('menus: a program name that is not a settings name is ignored',
    Length(RecentItemsIn(Store, 'not a name')), 0);
  Rows := BuildMenuRows('Notepad', 'app-notepad', False, 2, PinnedItemsIn(Store, 'notepad'),
    FrequentItemsIn(Store, 'notepad'), RecentItemsIn(Store, 'notepad'), Tasks);
  Check('menus: rows: pinned first', (Rows[0].Kind = RowHeading) and (Rows[1].Kind = RowPinnedItem));
  Check('menus: rows: the program, pinning it and closing its windows last',
    (Rows[High(Rows) - 2].Kind = RowStartProgram) and (Rows[High(Rows) - 1].Kind = RowPinProgram) and
    (Rows[High(Rows)].Text = 'Close all windows'));
  Rows := BuildMenuRows('Notepad', 'app-notepad', True, 0, nil, nil, nil, nil);
  Check('menus: rows: a pinned program without windows can be unpinned', (Length(Rows) = 2) and
    (Rows[1].Kind = RowUnpinProgram));
  Store.Free;
  Storage.Free;
end;

end.
