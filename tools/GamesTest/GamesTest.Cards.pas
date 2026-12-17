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
  libcards' plain parts: the deck (every card once, names and codes),
  the shuffle (a permutation, the same for the same seed), the pip
  layouts and the card geometry.
}
unit GamesTest.Cards;

{$mode objfpc}
{$H+}

interface

procedure TestCards;

implementation

uses
  SysUtils,
  Cards.Random,
  Cards.Deck,
  Cards.PipLayout,
  Cards.Geometry,
  GamesTest.Checks;

function EachCardTimes(const Cards: TCards; Times: LongInt): Boolean;
var
  Counts: array[TCard] of LongInt;
  Index: LongInt;
  Card: TCard;
begin
  for Card := Low(TCard) to High(TCard) do
    Counts[Card] := 0;
  for Index := 0 to High(Cards) do
    Inc(Counts[Cards[Index]]);
  Result := True;
  for Card := Low(TCard) to High(TCard) do
    if Counts[Card] <> Times then
      Result := False;
end;

procedure TestDeck;
var
  Card: TCard;
  RoundTrip: Boolean;
begin
  RoundTrip := True;
  for Card := Low(TCard) to High(TCard) do
    if MakeCard(SuitOf(Card), RankOf(Card)) <> Card then
      RoundTrip := False;
  Check('cards: suit and rank make the card again', RoundTrip);
  CheckText('cards: queen of hearts code', CardCode(MakeCard(SuitHearts, RankQueen)), 'QH');
  CheckText('cards: ten of clubs code', CardCode(MakeCard(SuitClubs, 10)), '10C');
  CheckText('cards: ace of spades name', CardName(MakeCard(SuitSpades, RankAce)), 'ace of spades');
  Check('cards: diamonds are red', IsRedCard(MakeCard(SuitDiamonds, 5)));
  Check('cards: spades are black', not IsRedCard(MakeCard(SuitSpades, 5)));
  CheckNumber('cards: one deck has 52', Length(NewDecks(1)), 52);
  Check('cards: six decks hold each card six times', EachCardTimes(NewDecks(6), 6));
end;

procedure TestShuffle;
var
  First, Second, Third: TCards;
  Generator: TCardRandom;
  Same, Moved: Boolean;
  Index: LongInt;
  Below: Boolean;
begin
  First := NewDecks(1);
  SeedRandom(Generator, 42);
  ShuffleCards(First, Generator);
  Second := NewDecks(1);
  SeedRandom(Generator, 42);
  ShuffleCards(Second, Generator);
  Third := NewDecks(1);
  SeedRandom(Generator, 43);
  ShuffleCards(Third, Generator);
  Check('shuffle: a permutation', EachCardTimes(First, 1));
  Same := True;
  Moved := False;
  for Index := 0 to High(First) do
  begin
    if First[Index] <> Second[Index] then
      Same := False;
    if First[Index] <> Third[Index] then
      Moved := True;
  end;
  Check('shuffle: the same seed, the same order', Same);
  Check('shuffle: another seed, another order', Moved);
  SeedRandom(Generator, 7);
  Below := True;
  for Index := 1 to 1000 do
    if RandomBelow(Generator, 13) >= 13 then
      Below := False;
  Check('random: RandomBelow stays below', Below);
end;

procedure TestPips;
var
  Rank: TRank;
  Counts: Boolean;
begin
  Counts := True;
  for Rank := 2 to 10 do
    if Length(PipPlaces(Rank)) <> Rank then
      Counts := False;
  Check('pips: a number card has its number of pips', Counts);
  CheckNumber('pips: the ace has one', Length(PipPlaces(RankAce)), 1);
  CheckNumber('pips: a king has none', Length(PipPlaces(RankKing)), 0);
end;

procedure TestGeometry;
var
  Flight: TCardFlight;
  X, Y: Double;
begin
  CheckNumber('geometry: a card 100 wide is 140 high', CardHeightFor(100), 140);
  Check('geometry: cards fit seven columns', FitCardWidth(700, 7, 0.1, 200) * 7 <= 700);
  Check('geometry: never below the smallest width', FitCardWidth(10, 7, 0.1, 200) >= SmallestCardWidth);
  StartFlight(Flight, 0, 0, 100, 50, 1000, 200);
  Check('flight: not landed half way', not FlightPosition(Flight, 1100, X, Y));
  Check('flight: eased past the middle at half time', X > 50);
  Check('flight: landed at the end', FlightPosition(Flight, 1200, X, Y));
  CheckNear('flight: lands on the target', X, 100, 0.001);
  CheckNear('flight: lands on the target row', Y, 50, 0.001);
end;

procedure TestCards;
begin
  TestDeck;
  TestShuffle;
  TestPips;
  TestGeometry;
end;

end.
