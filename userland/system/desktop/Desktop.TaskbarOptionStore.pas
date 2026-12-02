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
  The taskbar's options in a settings store (the user's:
  Desktop.TaskbarSettings opens it; a test's in memory, tools/ShellTest):
  group Taskbar, a key for each option (the names and values are
  Desktop.TaskbarOptions'), and the user's choice about each
  notification icon in the section Taskbar/Icons, keyed by its program
  and the program's number for it.
}
unit Desktop.TaskbarOptionStore;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings,
  Desktop.TaskbarOptions;

const
  TaskbarSettingsGroup = 'Taskbar';

function LoadTaskbarOptions(Store: TSettings): TTaskbarOptions;
procedure SaveTaskbarOptions(Store: TSettings; const Options: TTaskbarOptions);
function LoadIconVisibility(Store: TSettings; const Key: string): TIconVisibility;
procedure SaveIconVisibility(Store: TSettings; const Key: string; Visibility: TIconVisibility);
{ The key of a notification icon of ProgramName numbered Number by it. }
function NotificationIconKey(const ProgramName: string; Number: LongWord): string;

implementation

uses
  SysUtils,
  Configuration.Names;

function Path(const Key: string): string;
begin
  Result := TaskbarSettingsGroup + SettingsPathSeparator + Key;
end;

function LoadTaskbarOptions(Store: TSettings): TTaskbarOptions;
var
  Defaults: TTaskbarOptions;
begin
  Defaults := DefaultTaskbarOptions;
  Result.Locked := Store.ReadBoolean(Path('Locked'), Defaults.Locked);
  Result.AutoHide := Store.ReadBoolean(Path('AutoHide'), Defaults.AutoHide);
  Result.SmallIcons := Store.ReadBoolean(Path('SmallIcons'), Defaults.SmallIcons);
  Result.Edge := EdgeFromName(Store.ReadString(Path('Edge'), ''), Defaults.Edge);
  Result.Rows := Store.ReadIntegerWithin(Path('Rows'), Defaults.Rows, 1, MaximumRows);
  Result.Combine := CombineFromName(Store.ReadString(Path('Combine'), ''), Defaults.Combine);
  Result.Peek := Store.ReadBoolean(Path('Peek'), Defaults.Peek);
  Result.AllDesktops := Store.ReadBoolean(Path('AllDesktops'), Defaults.AllDesktops);
  Result.DesktopSwitcher := Store.ReadBoolean(Path('DesktopSwitcher'), Defaults.DesktopSwitcher);
  Result.DesktopCount := Store.ReadIntegerWithin(Path('DesktopCount'), Defaults.DesktopCount, 1, MostDesktops);
  Result.DesktopNames := Store.ReadList(Path('DesktopNames'), Defaults.DesktopNames);
  Result.PinnedPrograms := Store.ReadList(Path('PinnedPrograms'), Defaults.PinnedPrograms);
  Result.ExtraClocks := Store.ReadList(Path('ExtraClocks'), Defaults.ExtraClocks);
end;

procedure SaveTaskbarOptions(Store: TSettings; const Options: TTaskbarOptions);
begin
  Store.WriteBoolean(Path('Locked'), Options.Locked);
  Store.WriteBoolean(Path('AutoHide'), Options.AutoHide);
  Store.WriteBoolean(Path('SmallIcons'), Options.SmallIcons);
  Store.WriteString(Path('Edge'), EdgeName(Options.Edge));
  Store.WriteInteger(Path('Rows'), Options.Rows);
  Store.WriteString(Path('Combine'), CombineName(Options.Combine));
  Store.WriteBoolean(Path('Peek'), Options.Peek);
  Store.WriteBoolean(Path('AllDesktops'), Options.AllDesktops);
  Store.WriteBoolean(Path('DesktopSwitcher'), Options.DesktopSwitcher);
  Store.WriteInteger(Path('DesktopCount'), Options.DesktopCount);
  Store.WriteList(Path('DesktopNames'), Options.DesktopNames);
  Store.WriteList(Path('PinnedPrograms'), Options.PinnedPrograms);
  Store.WriteList(Path('ExtraClocks'), Options.ExtraClocks);
end;

function NotificationIconKey(const ProgramName: string; Number: LongWord): string;
begin
  Result := ProgramName + '.' + IntToStr(Number);
end;

function LoadIconVisibility(Store: TSettings; const Key: string): TIconVisibility;
begin
  if not IsSettingsName(Key) then
    Exit(IconShown);
  Result := IconVisibilityFromName(Store.ReadString(Path('Icons/' + Key), ''), IconShown);
end;

procedure SaveIconVisibility(Store: TSettings; const Key: string; Visibility: TIconVisibility);
begin
  if IsSettingsName(Key) then
    Store.WriteString(Path('Icons/' + Key), IconVisibilityName(Visibility));
end;

end.
