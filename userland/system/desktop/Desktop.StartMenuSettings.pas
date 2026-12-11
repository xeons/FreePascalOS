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
  The Start menu's options, pins and counts in the user's settings
  (group StartMenu; the keys are Desktop.StartMenuOptionStore's). The
  menu reads them each time it opens, so a change made anywhere (its
  properties, `settings set`) shows the next time.
}
unit Desktop.StartMenuSettings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Desktop.StartMenuOptions,
  Desktop.ProgramUsage;

function ReadStartMenuOptions: TStartMenuOptions;
procedure WriteStartMenuOptions(const Options: TStartMenuOptions);
function ReadStartPins: TStringArray;
procedure WriteStartPins(const Pins: TStringArray);
function ReadProgramUses: TProgramUses;
{ Command was started from the desktop (counted for the frequent list,
  no longer new). }
procedure NoteProgramStarted(const Command: string);
{ Takes Command off the frequent list (Remove from this list). }
procedure ForgetProgramStarts(const Command: string);
{ The programs the user took off the frequent list. }
function ReadRemovedPrograms: TStringArray;
{ The installed programs (their commands) that are new. }
function ReadNewPrograms(const Installed: TStringArray): TStringArray;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Desktop.StartMenuOptionStore;

function ReadStartMenuOptions: TStartMenuOptions;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadStartMenuOptions(Store);
  finally
    Store.Free;
  end;
end;

procedure WriteStartMenuOptions(const Options: TStartMenuOptions);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    SaveStartMenuOptions(Store, Options);
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

function ReadStartPins: TStringArray;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadStartPins(Store);
  finally
    Store.Free;
  end;
end;

procedure WriteStartPins(const Pins: TStringArray);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    SaveStartPins(Store, Pins);
  finally
    Store.Free;
  end;
end;

function ReadProgramUses: TProgramUses;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadProgramUses(Store);
  finally
    Store.Free;
  end;
end;

procedure NoteProgramStarted(const Command: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    NoteProgramStartedIn(Store, Command);
  finally
    Store.Free;
  end;
end;

procedure ForgetProgramStarts(const Command: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    ForgetProgramIn(Store, Command);
  finally
    Store.Free;
  end;
end;

function ReadRemovedPrograms: TStringArray;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := LoadRemovedPrograms(Store);
  finally
    Store.Free;
  end;
end;

function ReadNewPrograms(const Installed: TStringArray): TStringArray;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := NewProgramsIn(Store, Installed);
  finally
    Store.Free;
  end;
end;

end.
