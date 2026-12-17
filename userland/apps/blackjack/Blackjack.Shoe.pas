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
  The shoe: one to eight decks shuffled together and dealt from the
  front. A cut card three quarters of the way in marks when to shuffle:
  once it has come out, the shoe is shuffled before the next round
  (never in the middle of one, unless the shoe runs dry).
}
unit Blackjack.Shoe;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck,
  Cards.Random;

const
  CutCardShare = 0.75;

type
  TBlackjackShoe = class
  private
    FCards: TCards;
    FNext: LongInt;
    FCutCard: LongInt;
    FDecks: LongInt;
    FGenerator: TCardRandom;
    FShuffles: LongInt;
  public
    constructor Create(Decks: LongInt; Seed: QWord);
    procedure Shuffle;
    { The cards to come are Cards, in order, then a shuffled shoe (for
      tests and demonstrations). }
    procedure Arrange(const Cards: TCards);
    { The next card (the shoe is shuffled first if it is empty). }
    function Deal: TCard;
    { The cut card has come out: shuffle before the next round. }
    function CutCardReached: Boolean;
    function CardsLeft: LongInt;
    function CardCount: LongInt;
    property Decks: LongInt read FDecks;
    { How many times it has been shuffled. }
    property Shuffles: LongInt read FShuffles;
  end;

implementation

constructor TBlackjackShoe.Create(Decks: LongInt; Seed: QWord);
begin
  inherited Create;
  if Decks < 1 then
    Decks := 1;
  if Decks > 8 then
    Decks := 8;
  FDecks := Decks;
  SeedRandom(FGenerator, Seed);
  Shuffle;
end;

procedure TBlackjackShoe.Shuffle;
begin
  FCards := NewDecks(FDecks);
  ShuffleCards(FCards, FGenerator);
  FNext := 0;
  FCutCard := Round(Length(FCards) * CutCardShare);
  Inc(FShuffles);
end;

procedure TBlackjackShoe.Arrange(const Cards: TCards);
var
  Rest: TCards;
  Index: LongInt;
begin
  Rest := NewDecks(FDecks);
  ShuffleCards(Rest, FGenerator);
  FCards := Copy(Cards);
  for Index := 0 to High(Rest) do
    AppendCard(FCards, Rest[Index]);
  FNext := 0;
  FCutCard := Length(FCards);
end;

function TBlackjackShoe.Deal: TCard;
begin
  if FNext >= Length(FCards) then
    Shuffle;
  Result := FCards[FNext];
  Inc(FNext);
end;

function TBlackjackShoe.CutCardReached: Boolean;
begin
  Result := FNext >= FCutCard;
end;

function TBlackjackShoe.CardsLeft: LongInt;
begin
  Result := Length(FCards) - FNext;
end;

function TBlackjackShoe.CardCount: LongInt;
begin
  Result := Length(FCards);
end;

end.
