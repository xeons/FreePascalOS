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
  values and their names are Desktop.TaskbarOptions', the keys
  Desktop.TaskbarOptionStore's):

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
  Desktop.TaskbarOptions,
  Desktop.TaskbarOptionStore;

function ReadTaskbarOptions: TTaskbarOptions;
procedure WriteTaskbarOptions(const Options: TTaskbarOptions);
procedure WritePinnedPrograms(const Pinned: array of string);
procedure WriteDesktopNames(const Options: TTaskbarOptions);
{ The user's choice for the notification icon Key (Program.Number). }
function ReadIconVisibility(const Key: string): TIconVisibility;
procedure WriteIconVisibility(const Key: string; Visibility: TIconVisibility);

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations;

function ReadTaskbarOptions: TTaskbarOptions;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadTaskbarOptions(Store);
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
    SaveTaskbarOptions(Store, Options);
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

procedure WritePinnedPrograms(const Pinned: array of string);
var
  Options: TTaskbarOptions;
  Index: LongInt;
begin
  Options := ReadTaskbarOptions;
  Options.PinnedPrograms := nil;
  SetLength(Options.PinnedPrograms, Length(Pinned));
  for Index := 0 to High(Pinned) do
    Options.PinnedPrograms[Index] := Pinned[Index];
  WriteTaskbarOptions(Options);
end;

procedure WriteDesktopNames(const Options: TTaskbarOptions);
var
  Kept: TTaskbarOptions;
begin
  Kept := ReadTaskbarOptions;
  Kept.DesktopNames := Options.DesktopNames;
  Kept.DesktopCount := Options.DesktopCount;
  WriteTaskbarOptions(Kept);
end;

function ReadIconVisibility(const Key: string): TIconVisibility;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadIconVisibility(Store, Key);
  finally
    Store.Free;
  end;
end;

procedure WriteIconVisibility(const Key: string; Visibility: TIconVisibility);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    SaveIconVisibility(Store, Key, Visibility);
  finally
    Store.Free;
  end;
end;

end.
