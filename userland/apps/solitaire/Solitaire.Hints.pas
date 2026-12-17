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
  A useful next move, for the Hint command: first a card that can go to
  a foundation, then a tableau run that uncovers a face-down card (or a
  king leaving a column to a space, only if something is under it),
  then the waste's card onto the tableau, then drawing. Moves that only
  shuffle cards from one column to another without uncovering anything
  are not suggested.
}
unit Solitaire.Hints;

{$mode objfpc}
{$H+}

interface

uses
  Solitaire.Game;

{ False when nothing helps (no move and nothing to draw). }
function FindHint(Game: TSolitaireGame; out Move: TSolitaireMove): Boolean;

implementation

function FoundationMove(Game: TSolitaireGame; out Move: TSolitaireMove): Boolean;
var
  Source: TPileNumber;
  Target: LongInt;
begin
  Result := False;
  for Source := WastePile to LastTableau do
  begin
    if (PileKind(Source) = PileFoundation) or (Game.CardCount(Source) = 0) then
      Continue;
    Target := Game.FoundationFor(Source);
    if Target <> NoPile then
    begin
      Move := CardsMove(Source, Game.CardCount(Source) - 1, Target);
      Exit(True);
    end;
  end;
end;

function UncoveringMove(Game: TSolitaireGame; out Move: TSolitaireMove): Boolean;
var
  Source, Target: TPileNumber;
  Index: LongInt;
begin
  Result := False;
  for Source := FirstTableau to LastTableau do
  begin
    Index := Game.Pile(Source).FaceDown;
    { The lowest face-up card: moving the run from it uncovers a card. }
    if (Index = 0) or (Index >= Game.CardCount(Source)) then
      Continue;
    for Target := FirstTableau to LastTableau do
      if Game.CanMove(Source, Index, Target) then
      begin
        Move := CardsMove(Source, Index, Target);
        Exit(True);
      end;
  end;
end;

function WasteMove(Game: TSolitaireGame; out Move: TSolitaireMove): Boolean;
var
  Target: TPileNumber;
  Index: LongInt;
begin
  Result := False;
  Index := Game.CardCount(WastePile) - 1;
  if Index < 0 then
    Exit;
  for Target := FirstTableau to LastTableau do
    if Game.CanMove(WastePile, Index, Target) then
    begin
      Move := CardsMove(WastePile, Index, Target);
      Exit(True);
    end;
end;

function FindHint(Game: TSolitaireGame; out Move: TSolitaireMove): Boolean;
begin
  Move.Kind := MoveNone;
  Move.Source := StockPile;
  Move.Index := 0;
  Move.Target := StockPile;
  Result := FoundationMove(Game, Move) or UncoveringMove(Game, Move) or WasteMove(Game, Move);
  if not Result and Game.CanDraw then
  begin
    Move := DrawMove;
    Result := True;
  end;
end;

end.
