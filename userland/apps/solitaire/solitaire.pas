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
  solitaire - Klondike patience

  solitaire [-s SEED]

  The classic patience on a green table: seven columns, four
  foundations, the stock and the waste. Draw one or three, standard,
  Vegas or no scoring, a timer, undo, hints, cards dragged with the
  mouse or moved with the keyboard, a double click sending a card to its
  foundation, the rest finishing by itself once every card is face up,
  and the cards thrown up in a fountain when the game is won. The cards'
  faces and the six backs to choose from are drawn by libcards. Options,
  the back, the Vegas total and the statistics are kept in the user's
  settings (group Solitaire).

    -s SEED   deals game SEED (the same number, the same deal)

  Prints what happens, a line each:

    dealt seed N draw D scoring S stock N   a new game
    draw stock N waste N                    cards turned from the stock
    move SOURCE INDEX TARGET score N        cards moved (piles 0 stock,
                                            1 waste, 2-5 foundations,
                                            6-12 columns)
    undo score N, hint ..., finishing, options ..., won score N bonus N
    exit

  The units are in userland/apps/solitaire: Solitaire.Game (the rules
  and the score), Solitaire.Hints, Solitaire.Layout, Solitaire.Fountain,
  Solitaire.Board, Solitaire.OptionsDialog, Solitaire.Settings,
  Solitaire.MainWindow and Solitaire.Output.
}
program Solitaire;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Cards.Random,
  Solitaire.MainWindow;

var
  Window: TSolitaireWindow;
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
  Window := TSolitaireWindow.Create;
  Window.NewGame(Seed);
  Window.Show;
  RunMessageLoop;
end.
