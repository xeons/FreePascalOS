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
  What Checkers remembers, in the user's settings (libconfiguration),
  group Checkers:

    Opponent = computer | person
    Difficulty = beginner | easy | medium | hard | expert
    PersonSide = black | red       the side played against the computer
    ShowMoves = true | false       dot the squares a chosen piece may go to
    Wins = N, Losses = N, Draws = N    against the computer

  Each is written as soon as it changes.
}
unit Checkers.Settings;

{$mode objfpc}
{$H+}

interface

uses
  Checkers.Rules,
  Checkers.Search,
  Checkers.Game;

type
  TCheckersSettings = record
    Opponent: TOpponent;
    Difficulty: TDifficulty;
    PersonSide: TSide;
    ShowMoves: Boolean;
    Wins: LongInt;
    Losses: LongInt;
    Draws: LongInt;
  end;

const
  OpponentKeys: array[TOpponent] of string = ('computer', 'person');
  SideKeys: array[TSide] of string = ('black', 'red');

function RememberedSettings: TCheckersSettings;
procedure RememberSettings(const Settings: TCheckersSettings);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

function RememberedSettings: TCheckersSettings;
var
  Store: TSettings;
  Name: string;
  Difficulty: TDifficulty;
begin
  Store := OpenSettings;
  try
    Result.Opponent := OpponentComputer;
    if Store.ReadString('Checkers/Opponent', '') = OpponentKeys[OpponentPerson] then
      Result.Opponent := OpponentPerson;
    Name := Store.ReadString('Checkers/Difficulty', DifficultyKeys[DifficultyMedium]);
    Result.Difficulty := DifficultyMedium;
    for Difficulty := Low(TDifficulty) to High(TDifficulty) do
      if DifficultyKeys[Difficulty] = Name then
        Result.Difficulty := Difficulty;
    Result.PersonSide := SideBlack;
    if Store.ReadString('Checkers/PersonSide', '') = SideKeys[SideRed] then
      Result.PersonSide := SideRed;
    Result.ShowMoves := Store.ReadBoolean('Checkers/ShowMoves', True);
    Result.Wins := Store.ReadIntegerWithin('Checkers/Wins', 0, 0, MaxLongInt);
    Result.Losses := Store.ReadIntegerWithin('Checkers/Losses', 0, 0, MaxLongInt);
    Result.Draws := Store.ReadIntegerWithin('Checkers/Draws', 0, 0, MaxLongInt);
  finally
    Store.Free;
  end;
end;

procedure RememberSettings(const Settings: TCheckersSettings);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString('Checkers/Opponent', OpponentKeys[Settings.Opponent]);
    Store.WriteString('Checkers/Difficulty', DifficultyKeys[Settings.Difficulty]);
    Store.WriteString('Checkers/PersonSide', SideKeys[Settings.PersonSide]);
    Store.WriteBoolean('Checkers/ShowMoves', Settings.ShowMoves);
    Store.WriteInteger('Checkers/Wins', Settings.Wins);
    Store.WriteInteger('Checkers/Losses', Settings.Losses);
    Store.WriteInteger('Checkers/Draws', Settings.Draws);
  finally
    Store.Free;
  end;
end;

end.
