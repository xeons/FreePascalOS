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
  checkers - American checkers

  checkers [-s SEED]

  Checkers on an 8 by 8 board, against the computer at five levels
  (Beginner to Expert) or two players at one machine: forced captures,
  jumps of several pieces, kings crowned on the far row, undo, hints,
  and the moves shown gliding across the board. The choices and the
  results against the computer are kept in the user's settings (group
  Checkers).

    -s SEED   seeds the computer's choices between equal moves

  Prints what happens, a line each:

    new game against computer|person, DIFFICULTY, moves N
    move 11-15 (or 22x15x6)  a move played, by either side
    undo, hint MOVE, difficulty D, game over TEXT, exit

  The units are in userland/apps/checkers: Checkers.Rules (the board and
  the moves), Checkers.Search (the computer's play), Checkers.Game,
  Checkers.BoardView, Checkers.Settings, Checkers.MainWindow and
  Checkers.Output.
}
program Checkers;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Cards.Random,
  Checkers.MainWindow;

var
  Window: TCheckersWindow;
  Seed: QWord;
  Index: LongInt;
begin
  Seed := ClockSeed;
  Index := 1;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-s') and (Index < ParamCount) then
    begin
      Seed := StrToQWordDef(ParamStr(Index + 1), Seed);
      Inc(Index);
    end;
    Inc(Index);
  end;
  Window := TCheckersWindow.Create;
  Window.Show;
  Window.NewGame(Seed);
  RunMessageLoop;
end.
