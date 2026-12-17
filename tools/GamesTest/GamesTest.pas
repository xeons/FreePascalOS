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
  GamesTest: the plain logic behind the card and board games, on the
  host.

    GamesTest

  libcards' deck, shuffle, pip layouts and card geometry
  (GamesTest.Cards); Solitaire's deal, drawing, scoring, undo and a
  game played by its hints (GamesTest.Solitaire); Checkers' moves,
  captures, crowning, the end of a game and the computer's choices
  (GamesTest.Checkers); Blackjack's totals, shoe and rounds
  (GamesTest.Blackjack). Every check prints a line; the exit code is 1
  if any failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program GamesTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  GamesTest.Checks,
  GamesTest.Cards,
  GamesTest.Solitaire,
  GamesTest.Checkers,
  GamesTest.Blackjack;

begin
  TestCards;
  TestSolitaire;
  TestCheckers;
  TestBlackjack;
  WriteLn('[games] ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then
    Halt(1);
end.
