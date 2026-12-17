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
  Playing cards as numbers: a card is 0 to 51, its suit the quarter it is
  in (clubs, diamonds, hearts, spades) and its rank 1 (ace) to 13 (king)
  within it. Decks, their names, and shuffling with Cards.Random.
}
unit Cards.Deck;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Random;

type
  TSuit = (SuitClubs, SuitDiamonds, SuitHearts, SuitSpades);
  TRank = 1..13;
  TCard = 0..51;
  TCards = array of TCard;

const
  RankAce = 1;
  RankJack = 11;
  RankQueen = 12;
  RankKing = 13;
  CardsInDeck = 52;
  RanksInSuit = 13;

function MakeCard(Suit: TSuit; Rank: TRank): TCard;
function SuitOf(Card: TCard): TSuit;
function RankOf(Card: TCard): TRank;
function IsRedSuit(Suit: TSuit): Boolean;
function IsRedCard(Card: TCard): Boolean;
{ The rank as printed in a card's corner: A, 2 to 10, J, Q, K. }
function RankText(Rank: TRank): string;
{ "ace", "two" ... "king"; "clubs" ... "spades". }
function RankName(Rank: TRank): string;
function SuitName(Suit: TSuit): string;
{ "queen of hearts". }
function CardName(Card: TCard): string;
{ A short name for logs and tests: "QH", "10S", "AC". }
function CardCode(Card: TCard): string;
{ Count decks of 52 in order (clubs ace first). }
function NewDecks(Count: LongInt): TCards;
{ A fair shuffle of Cards (Fisher and Yates). }
procedure ShuffleCards(var Cards: TCards; var Generator: TCardRandom);
{ Cards with Card added at the end; the last card taken off (Cards must
  not be empty). }
procedure AppendCard(var Cards: TCards; Card: TCard);
function TakeLastCard(var Cards: TCards): TCard;

implementation

const
  RankTexts: array[TRank] of string = ('A', '2', '3', '4', '5', '6', '7', '8', '9', '10', 'J', 'Q', 'K');
  RankNames: array[TRank] of string = ('ace', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine',
    'ten', 'jack', 'queen', 'king');
  SuitNames: array[TSuit] of string = ('clubs', 'diamonds', 'hearts', 'spades');
  SuitLetters: array[TSuit] of string = ('C', 'D', 'H', 'S');

function MakeCard(Suit: TSuit; Rank: TRank): TCard;
begin
  Result := Ord(Suit) * RanksInSuit + Rank - 1;
end;

function SuitOf(Card: TCard): TSuit;
begin
  Result := TSuit(Card div RanksInSuit);
end;

function RankOf(Card: TCard): TRank;
begin
  Result := Card mod RanksInSuit + 1;
end;

function IsRedSuit(Suit: TSuit): Boolean;
begin
  Result := Suit in [SuitDiamonds, SuitHearts];
end;

function IsRedCard(Card: TCard): Boolean;
begin
  Result := IsRedSuit(SuitOf(Card));
end;

function RankText(Rank: TRank): string;
begin
  Result := RankTexts[Rank];
end;

function RankName(Rank: TRank): string;
begin
  Result := RankNames[Rank];
end;

function SuitName(Suit: TSuit): string;
begin
  Result := SuitNames[Suit];
end;

function CardName(Card: TCard): string;
begin
  Result := RankNames[RankOf(Card)] + ' of ' + SuitNames[SuitOf(Card)];
end;

function CardCode(Card: TCard): string;
begin
  Result := RankTexts[RankOf(Card)] + SuitLetters[SuitOf(Card)];
end;

function NewDecks(Count: LongInt): TCards;
var
  Deck: LongInt;
  Card: LongInt;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  SetLength(Result, Count * CardsInDeck);
  for Deck := 0 to Count - 1 do
    for Card := 0 to CardsInDeck - 1 do
      Result[Deck * CardsInDeck + Card] := Card;
end;

procedure ShuffleCards(var Cards: TCards; var Generator: TCardRandom);
var
  Index: LongInt;
  Other: LongInt;
  Held: TCard;
begin
  Index := High(Cards);
  while Index > 0 do
  begin
    Other := RandomBelow(Generator, Index + 1);
    Held := Cards[Index];
    Cards[Index] := Cards[Other];
    Cards[Other] := Held;
    Dec(Index);
  end;
end;

procedure AppendCard(var Cards: TCards; Card: TCard);
begin
  SetLength(Cards, Length(Cards) + 1);
  Cards[High(Cards)] := Card;
end;

function TakeLastCard(var Cards: TCards): TCard;
begin
  Result := Cards[High(Cards)];
  SetLength(Cards, Length(Cards) - 1);
end;

end.
