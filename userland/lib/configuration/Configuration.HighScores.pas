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
  High scores kept in the user's settings: a game's table
  (Configuration.ScoreTables) as the list <Group>/HighScores, and the
  name last entered for one as <Group>/PlayerName, so the next high
  score offers it.
}
unit Configuration.HighScores;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.ScoreTables;

function ReadHighScores(const Group: string; Capacity: LongInt = DefaultScoreTableCapacity): TScoreTable;
procedure WriteHighScores(const Group: string; const Table: TScoreTable);
{ The table emptied. }
procedure ClearHighScores(const Group: string);
function ReadPlayerName(const Group: string; const Default: string): string;
procedure WritePlayerName(const Group: string; const Name: string);
{ Today, as score tables keep dates (YYYY-MM-DD). }
function ScoreDateToday: string;

implementation

uses
  SysUtils,
  Sys.Time,
  Sys.LocalTime,
  Configuration.Settings,
  Configuration.Locations;

const
  HighScoresKey = '/HighScores';
  PlayerNameKey = '/PlayerName';

function ReadHighScores(const Group: string; Capacity: LongInt): TScoreTable;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    DecodeScoreTable(Store.ReadList(Group + HighScoresKey, nil), Result, Capacity);
  finally
    Store.Free;
  end;
end;

{ Freeing the settings flushes them. }
procedure WriteHighScores(const Group: string; const Table: TScoreTable);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteList(Group + HighScoresKey, EncodeScoreTable(Table));
  finally
    Store.Free;
  end;
end;

procedure ClearHighScores(const Group: string);
var
  Table: TScoreTable;
begin
  ClearScoreTable(Table);
  WriteHighScores(Group, Table);
end;

function ReadPlayerName(const Group: string; const Default: string): string;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := CleanScoreName(Store.ReadString(Group + PlayerNameKey, Default));
  finally
    Store.Free;
  end;
  if Result = '' then
    Result := Default;
end;

procedure WritePlayerName(const Group: string; const Name: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(Group + PlayerNameKey, CleanScoreName(Name));
  finally
    Store.Free;
  end;
end;

function ScoreDateToday: string;
var
  Local: TLocalTime;
begin
  DecodeLocalTime(CurrentTime, Local);
  Result := Format('%.4d-%.2d-%.2d', [Local.DateTime.Year, Local.DateTime.Month, Local.DateTime.Day]);
end;

end.
