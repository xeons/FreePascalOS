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
  The taskbar's options in the user's settings (group Taskbar; the
  values and their names are Desktop.TaskbarOptions):

    Taskbar/Locked = true            Taskbar/Rows = 1
    Taskbar/AutoHide = false         Taskbar/Combine = "when-full"
    Taskbar/SmallIcons = false       Taskbar/Peek = true
    Taskbar/Edge = "bottom"          Taskbar/AllDesktops = false
    Taskbar/DesktopSwitcher = true   Taskbar/DesktopCount = 4
    Taskbar/DesktopNames = ["Work", "", "Music"]
    Taskbar/PinnedPrograms = ["files", "browser", "terminal"]
    Taskbar/ExtraClocks = ["Europe/London<TAB>London"]
    Taskbar/Icons/wintest.1 = "hide"  (a notification icon: its
                                      program and the program's number)

  The taskbar subscribes to the group, so a change made anywhere (its
  properties dialog, another program) is taken at once.
}
unit Desktop.TaskbarSettings;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.TaskbarOptions;

const
  TaskbarSettingsGroup = 'Taskbar';

function ReadTaskbarOptions: TTaskbarOptions;
procedure WriteTaskbarOptions(const Options: TTaskbarOptions);
procedure WritePinnedPrograms(const Pinned: array of string);
procedure WriteDesktopNames(const Options: TTaskbarOptions);
{ The user's choice for the notification icon Key (Program.Number). }
function ReadIconVisibility(const Key: string): TIconVisibility;
procedure WriteIconVisibility(const Key: string; Visibility: TIconVisibility);
{ The key of a notification icon of ProgramName numbered Number by it. }
function NotificationIconKey(const ProgramName: string; Number: LongWord): string;

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Names,
  Configuration.Locations;

function Path(const Key: string): string;
begin
  Result := TaskbarSettingsGroup + SettingsPathSeparator + Key;
end;

function ReadTaskbarOptions: TTaskbarOptions;
var
  Store: TSettings;
  Defaults: TTaskbarOptions;
begin
  Defaults := DefaultTaskbarOptions;
  Store := OpenSettings;
  try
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
  finally
    Store.Free;
  end;
end;

procedure WriteTaskbarOptions(const Options: TTaskbarOptions);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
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
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

procedure WritePinnedPrograms(const Pinned: array of string);
var
  Store: TSettings;
  List: TStringArray;
  Index: LongInt;
begin
  List := nil;
  SetLength(List, Length(Pinned));
  for Index := 0 to High(Pinned) do
    List[Index] := Pinned[Index];
  Store := OpenSettings;
  try
    Store.WriteList(Path('PinnedPrograms'), List);
  finally
    Store.Free;
  end;
end;

procedure WriteDesktopNames(const Options: TTaskbarOptions);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteList(Path('DesktopNames'), Options.DesktopNames);
    Store.WriteInteger(Path('DesktopCount'), Options.DesktopCount);
  finally
    Store.Free;
  end;
end;

function NotificationIconKey(const ProgramName: string; Number: LongWord): string;
begin
  Result := ProgramName + '.' + IntToStr(Number);
end;

function ReadIconVisibility(const Key: string): TIconVisibility;
var
  Store: TSettings;
begin
  if not IsSettingsName(Key) then
    Exit(IconShown);
  Store := OpenSettings;
  try
    Result := IconVisibilityFromName(Store.ReadString(Path('Icons/' + Key), ''), IconShown);
  finally
    Store.Free;
  end;
end;

procedure WriteIconVisibility(const Key: string; Visibility: TIconVisibility);
var
  Store: TSettings;
begin
  if not IsSettingsName(Key) then
    Exit;
  Store := OpenSettings;
  try
    Store.WriteString(Path('Icons/' + Key), IconVisibilityName(Visibility));
  finally
    Store.Free;
  end;
end;

end.
