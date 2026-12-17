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
  Solitaire's game (Solitaire.Game, Solitaire.Hints): the deal, drawing
  one or three and turning the waste over, standard and Vegas scores,
  undo, and a game played by following the hints in which the piles
  stay well formed at every step.
}
unit GamesTest.Solitaire;

{$mode objfpc}
{$H+}

interface

procedure TestSolitaire;

implementation

uses
  SysUtils,
  Cards.Deck,
  Solitaire.Game,
  Solitaire.Hints,
  GamesTest.Checks;

function MakeRules(DrawCount: LongInt; Scoring: TScoring): TSolitaireRules;
begin
  Result.DrawCount := DrawCount;
  Result.Scoring := Scoring;
  Result.Timed := False;
end;

function TotalCards(Game: TSolitaireGame): LongInt;
var
  Pile: TPileNumber;
begin
  Result := 0;
  for Pile := Low(TPileNumber) to High(TPileNumber) do
    Inc(Result, Game.CardCount(Pile));
end;

{ Every card once; foundations ace up in one suit; the face-up part of
  each column runs down in alternating colours. }
function WellFormed(Game: TSolitaireGame; out Problem: string): Boolean;
var
  Seen: array[TCard] of Boolean;
  Card: TCard;
  Pile: TPileNumber;
  Index: LongInt;
  Cards: TCards;
begin
  Problem := '';
  for Card := Low(TCard) to High(TCard) do
    Seen[Card] := False;
  for Pile := Low(TPileNumber) to High(TPileNumber) do
  begin
    Cards := Game.Pile(Pile).Cards;
    for Index := 0 to High(Cards) do
    begin
      if Seen[Cards[Index]] then
        Problem := 'card twice: ' + CardCode(Cards[Index]);
      Seen[Cards[Index]] := True;
      if (PileKind(Pile) = PileFoundation) and
         ((RankOf(Cards[Index]) <> Index + 1) or (SuitOf(Cards[Index]) <> SuitOf(Cards[0]))) then
        Problem := 'foundation out of order on pile ' + IntToStr(Pile);
      if (PileKind(Pile) = PileTableau) and (Index > 0) and Game.IsFaceUp(Pile, Index - 1) and
         ((RankOf(Cards[Index]) + 1 <> RankOf(Cards[Index - 1])) or
          (IsRedCard(Cards[Index]) = IsRedCard(Cards[Index - 1]))) then
        Problem := 'column out of order on pile ' + IntToStr(Pile);
    end;
  end;
  if TotalCards(Game) <> CardsInDeck then
    Problem := 'cards lost';
  Result := Problem = '';
end;

procedure TestDeal;
var
  Game: TSolitaireGame;
  Column: LongInt;
  Shape: Boolean;
  Problem: string;
begin
  Game := TSolitaireGame.Create(MakeRules(1, ScoringStandard));
  try
    Game.Deal(11);
    CheckNumber('solitaire: the stock holds 24', Game.CardCount(StockPile), 24);
    CheckNumber('solitaire: the waste is empty', Game.CardCount(WastePile), 0);
    Shape := True;
    for Column := 0 to TableauColumns - 1 do
    begin
      if Game.CardCount(FirstTableau + Column) <> Column + 1 then
        Shape := False;
      if Game.Pile(FirstTableau + Column).FaceDown <> Column then
        Shape := False;
    end;
    Check('solitaire: columns of 1 to 7, the top card face up', Shape);
    Check('solitaire: the deal is well formed', WellFormed(Game, Problem));
    CheckNumber('solitaire: a standard game starts at 0', Game.Score, 0);
    Check('solitaire: nothing to undo yet', not Game.CanUndo);
    Check('solitaire: a draw', Game.Draw);
    CheckNumber('solitaire: draw one turns one card', Game.CardCount(WastePile), 1);
    Check('solitaire: the draw can be undone', Game.CanUndo);
    Game.Undo;
    CheckNumber('solitaire: undo puts it back', Game.CardCount(StockPile), 24);
    Check('solitaire: only an ace starts a foundation',
      not Game.CanMove(FirstTableau, 0, FirstFoundation) or (RankOf(Game.TopCard(FirstTableau)) = RankAce));
  finally
    Game.Free;
  end;
end;

procedure TestDrawThreeAndRecycle;
var
  Game: TSolitaireGame;
  Draws: LongInt;
begin
  Game := TSolitaireGame.Create(MakeRules(3, ScoringStandard));
  try
    Game.Deal(5);
    Game.Draw;
    CheckNumber('solitaire: draw three turns three', Game.CardCount(WastePile), 3);
    Draws := 1;
    while Game.CardCount(StockPile) > 0 do
    begin
      Game.Draw;
      Inc(Draws);
    end;
    CheckNumber('solitaire: eight draws of three go through the stock', Draws, 8);
    Check('solitaire: an empty stock turns the waste over', Game.CanDraw);
    Game.Draw;
    CheckNumber('solitaire: the waste is the stock again', Game.CardCount(StockPile), 24);
    CheckNumber('solitaire: the turn-over penalty stops at zero', Game.Score, 0);
  finally
    Game.Free;
  end;
end;

procedure TestVegas;
var
  Game: TSolitaireGame;
  Draws: LongInt;
begin
  Game := TSolitaireGame.Create(MakeRules(1, ScoringVegas));
  try
    Game.Deal(5);
    CheckNumber('vegas: the ante is 52', Game.Score, -52);
    CheckNumber('vegas: draw one goes through once', Game.RecyclesAllowed, 0);
    for Draws := 1 to 24 do
      Game.Draw;
    Check('vegas: no second pass', not Game.CanDraw);
  finally
    Game.Free;
  end;
  Game := TSolitaireGame.Create(MakeRules(3, ScoringVegas));
  try
    Game.Deal(5);
    CheckNumber('vegas: draw three goes through three times', Game.RecyclesAllowed, 2);
  finally
    Game.Free;
  end;
end;

{ Plays by the hints; checks the piles and the score never go wrong. }
procedure TestHintedGame(Seed: QWord);
var
  Game: TSolitaireGame;
  Move: TSolitaireMove;
  Step: LongInt;
  Problem: string;
  Healthy: Boolean;
  Moved: Boolean;
  Foundation: LongInt;
  Pile: TPileNumber;
begin
  Game := TSolitaireGame.Create(MakeRules(1, ScoringStandard));
  try
    Game.Deal(Seed);
    Healthy := True;
    Problem := '';
    Step := 0;
    while (Step < 600) and not Game.IsWon and FindHint(Game, Move) do
    begin
      if Move.Kind = MoveDraw then
        Moved := Game.Draw
      else
        Moved := Game.Move(Move.Source, Move.Index, Move.Target);
      if not Moved or not WellFormed(Game, Problem) or (Game.Score < 0) then
      begin
        Healthy := False;
        Break;
      end;
      Inc(Step);
    end;
    Check('solitaire: hinted play from seed ' + IntToStr(Seed) + ' stays well formed ' + Problem, Healthy);
    Foundation := 0;
    for Pile := FirstFoundation to LastFoundation do
      Inc(Foundation, Game.CardCount(Pile));
    if Game.IsWon then
      CheckNumber('solitaire: a won game has all 52 home', Foundation, 52);
    while Game.CanUndo do
      Game.Undo;
    CheckNumber('solitaire: undo all the way is the deal again', Game.CardCount(StockPile), 24);
    CheckNumber('solitaire: and its score', Game.Score, 0);
  finally
    Game.Free;
  end;
end;

procedure TestSolitaire;
var
  Seed: QWord;
begin
  TestDeal;
  TestDrawThreeAndRecycle;
  TestVegas;
  for Seed := 1 to 6 do
    TestHintedGame(Seed);
end;

end.
