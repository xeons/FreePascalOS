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
  blackjack - blackjack against the dealer

  blackjack [-s SEED]

  One player against the dealer, from a shoe of one to eight decks
  shuffled together: hit, stand, double down, split (up to four hands)
  and insurance; blackjack pays 3 to 2; the dealer stands on soft 17 or
  hits it, as chosen. The bankroll is kept in the user's settings
  (group Blackjack) between games.

    -s SEED   seeds the shoe's shuffles

  Prints what happens, a line each:

    table decks N soft17 hit|stand bankroll CENTS
    deal bet CENTS player TOTAL dealer shows CARD   (CARD as "QH")
    hit, stand, double, split, insurance taken|declined, shuffled
    round over dealer TOTAL result CENTS bankroll CENTS
    decks N, bankroll reset, exit

  The units are in userland/apps/blackjack: Blackjack.Hands (totals and
  money), Blackjack.Shoe, Blackjack.Round (the rules of a round),
  Blackjack.TableView, Blackjack.Settings, Blackjack.MainWindow and
  Blackjack.Output.
}
program Blackjack;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Cards.Random,
  Blackjack.MainWindow;

var
  Window: TBlackjackWindow;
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
  Window := TBlackjackWindow.Create(Seed);
  Window.Show;
  RunMessageLoop;
end.
