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
  Where Solitaire's piles and cards go on a table of a given size, in
  pixels: seven columns of cards as wide as fit (up to a largest size),
  the stock, the waste and the four foundations in a row along the top
  (the stock above the first column, the waste the second, the
  foundations the last four), the tableau below. Columns spread their
  cards, face-down ones closer than face-up ones, and draw together when
  a column would run off the bottom. Also which card or pile is at a
  point, and the area a pile takes for dropping onto.
}
unit Solitaire.Layout;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Geometry,
  Solitaire.Game;

type
  TSolitaireLayout = record
    TableWidth: LongInt;
    TableHeight: LongInt;
    CardWidth: LongInt;
    CardHeight: LongInt;
    Gap: LongInt;
    ColumnLeft: array[0..TableauColumns - 1] of LongInt;
    TopRow: LongInt;
    TableauTop: LongInt;
    FaceDownStep: LongInt;
    FaceUpStep: LongInt;
    WasteStep: LongInt;
  end;

  TCardPlace = record
    X: LongInt;
    Y: LongInt;
  end;

{ The layout for a table Width x Height, cards no wider than MaximumWidth. }
function SolitaireLayout(Width, Height, MaximumWidth: LongInt): TSolitaireLayout;
{ Where the pile's first card (or its empty place) is. }
function PileOrigin(const Layout: TSolitaireLayout; Pile: TPileNumber): TCardPlace;
{ Where card Index of Pile is, as Game's piles are now. }
function CardPlace(const Layout: TSolitaireLayout; Game: TSolitaireGame; Pile: TPileNumber;
  Index: LongInt): TCardPlace;
{ The first card of the waste that is spread (the ones under it are
  stacked at the waste's origin). }
function FirstSpreadWasteCard(Game: TSolitaireGame): LongInt;
{ The pile and card under (X, Y), the topmost card first; Index is -1
  over an empty pile's place. False over the baize. }
function HitTest(const Layout: TSolitaireLayout; Game: TSolitaireGame; X, Y: LongInt; out Pile: TPileNumber;
  out Index: LongInt): Boolean;
{ What a pile covers, its empty place included: to drop cards on. }
function PileArea(const Layout: TSolitaireLayout; Game: TSolitaireGame; Pile: TPileNumber): TCardRectangle;

implementation

const
  GapFraction = 0.14;

function SolitaireLayout(Width, Height, MaximumWidth: LongInt): TSolitaireLayout;
var
  Column: LongInt;
  Used: LongInt;
  Margin: LongInt;
  ByHeight: LongInt;
begin
  Result.TableWidth := Width;
  Result.TableHeight := Height;
  Result.CardWidth := FitCardWidth(Width, TableauColumns, GapFraction, MaximumWidth);
  { Room for the top row and a column of a dozen cards, at least. }
  ByHeight := Trunc(Height / (CardAspect * 2 + 1.2));
  if (ByHeight < Result.CardWidth) and (ByHeight >= SmallestCardWidth) then
    Result.CardWidth := ByHeight;
  Result.CardHeight := CardHeightFor(Result.CardWidth);
  Result.Gap := Round(Result.CardWidth * GapFraction);
  if Result.Gap < 2 then
    Result.Gap := 2;
  Used := TableauColumns * Result.CardWidth + (TableauColumns - 1) * Result.Gap;
  Margin := (Width - Used) div 2;
  if Margin < Result.Gap then
    Margin := Result.Gap;
  for Column := 0 to TableauColumns - 1 do
    Result.ColumnLeft[Column] := Margin + Column * (Result.CardWidth + Result.Gap);
  Result.TopRow := Result.Gap;
  Result.TableauTop := Result.TopRow + Result.CardHeight + Result.Gap * 3 div 2;
  Result.FaceDownStep := Result.CardHeight div 10;
  Result.FaceUpStep := Result.CardHeight * 2 div 9;
  Result.WasteStep := Result.CardWidth * 2 div 9;
end;

function PileOrigin(const Layout: TSolitaireLayout; Pile: TPileNumber): TCardPlace;
begin
  case Pile of
    StockPile:
      begin
        Result.X := Layout.ColumnLeft[0];
        Result.Y := Layout.TopRow;
      end;
    WastePile:
      begin
        Result.X := Layout.ColumnLeft[1];
        Result.Y := Layout.TopRow;
      end;
    FirstFoundation..LastFoundation:
      begin
        Result.X := Layout.ColumnLeft[3 + Pile - FirstFoundation];
        Result.Y := Layout.TopRow;
      end;
  else
    Result.X := Layout.ColumnLeft[Pile - FirstTableau];
    Result.Y := Layout.TableauTop;
  end;
end;

{ The steps of a column, drawn together if its cards would run off the
  table. }
procedure ColumnSteps(const Layout: TSolitaireLayout; Game: TSolitaireGame; Pile: TPileNumber;
  out DownStep, UpStep: LongInt);
var
  FaceDown, FaceUp: LongInt;
  Room, Needed: LongInt;
begin
  DownStep := Layout.FaceDownStep;
  UpStep := Layout.FaceUpStep;
  FaceDown := Game.Pile(Pile).FaceDown;
  FaceUp := Game.CardCount(Pile) - FaceDown;
  if FaceUp < 1 then
    Exit;
  Room := Layout.TableHeight - Layout.TableauTop - Layout.CardHeight - Layout.Gap;
  Needed := FaceDown * DownStep + (FaceUp - 1) * UpStep;
  if (Needed <= Room) or (Needed <= 0) then
    Exit;
  if Room < 0 then
    Room := 0;
  DownStep := DownStep * Room div Needed;
  UpStep := UpStep * Room div Needed;
  if DownStep < 2 then
    DownStep := 2;
  if UpStep < Layout.CardHeight div 8 then
    UpStep := Layout.CardHeight div 8;
end;

function FirstSpreadWasteCard(Game: TSolitaireGame): LongInt;
begin
  Result := Game.CardCount(WastePile) - Game.State.WasteFan;
  if Result < 0 then
    Result := 0;
end;

function CardPlace(const Layout: TSolitaireLayout; Game: TSolitaireGame; Pile: TPileNumber;
  Index: LongInt): TCardPlace;
var
  DownStep, UpStep: LongInt;
  FaceDown: LongInt;
  First: LongInt;
begin
  Result := PileOrigin(Layout, Pile);
  case PileKind(Pile) of
    PileWaste:
      begin
        First := FirstSpreadWasteCard(Game);
        if Index > First then
          Inc(Result.X, (Index - First) * Layout.WasteStep);
      end;
    PileTableau:
      begin
        ColumnSteps(Layout, Game, Pile, DownStep, UpStep);
        FaceDown := Game.Pile(Pile).FaceDown;
        if Index <= FaceDown then
          Inc(Result.Y, Index * DownStep)
        else
          Inc(Result.Y, FaceDown * DownStep + (Index - FaceDown) * UpStep);
      end;
  end;
end;

function HitTest(const Layout: TSolitaireLayout; Game: TSolitaireGame; X, Y: LongInt; out Pile: TPileNumber;
  out Index: LongInt): Boolean;
var
  Number: TPileNumber;
  Card: LongInt;
  Place: TCardPlace;
begin
  for Number := Low(TPileNumber) to High(TPileNumber) do
  begin
    Card := Game.CardCount(Number) - 1;
    while Card >= 0 do
    begin
      Place := CardPlace(Layout, Game, Number, Card);
      if RectangleHolds(CardRectangle(Place.X, Place.Y, Layout.CardWidth, Layout.CardHeight), X, Y) then
      begin
        Pile := Number;
        Index := Card;
        Exit(True);
      end;
      Dec(Card);
    end;
    Place := PileOrigin(Layout, Number);
    if RectangleHolds(CardRectangle(Place.X, Place.Y, Layout.CardWidth, Layout.CardHeight), X, Y) then
    begin
      Pile := Number;
      Index := -1;
      Exit(True);
    end;
  end;
  Pile := StockPile;
  Index := -1;
  Result := False;
end;

function PileArea(const Layout: TSolitaireLayout; Game: TSolitaireGame; Pile: TPileNumber): TCardRectangle;
var
  First, Last: TCardPlace;
begin
  First := PileOrigin(Layout, Pile);
  if Game.CardCount(Pile) > 0 then
    Last := CardPlace(Layout, Game, Pile, Game.CardCount(Pile) - 1)
  else
    Last := First;
  Result := CardRectangle(First.X, First.Y, Last.X - First.X + Layout.CardWidth,
    Last.Y - First.Y + Layout.CardHeight);
end;

end.
