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
  Blackjack's rules (Blackjack.Hands, Blackjack.Shoe, Blackjack.Round):
  hand totals hard and soft, money written out, the shoe and its cut
  card, and whole rounds dealt from arranged cards: blackjack paying 3
  to 2, the dealer on soft 17 both ways, insurance, doubling, splitting
  (aces too) and busting.
}
unit GamesTest.Blackjack;

{$mode objfpc}
{$H+}

interface

procedure TestBlackjack;

implementation

uses
  SysUtils,
  Cards.Deck,
  Blackjack.Hands,
  Blackjack.Shoe,
  Blackjack.Round,
  GamesTest.Checks;

const
  Bankroll = 100000;
  Bet = 1000;

{ Cards from codes: "AS KD 9H TC" (T for ten). }
function CardsOf(const Codes: string): TCards;
var
  Words: TStringArray;
  Index: LongInt;
  Rank: TRank;
  Suit: TSuit;
begin
  Result := nil;
  Words := Codes.Split([' ']);
  for Index := 0 to High(Words) do
  begin
    case Words[Index][1] of
      'A': Rank := RankAce;
      'T': Rank := 10;
      'J': Rank := RankJack;
      'Q': Rank := RankQueen;
      'K': Rank := RankKing;
    else
      Rank := Ord(Words[Index][1]) - Ord('0');
    end;
    case Words[Index][2] of
      'C': Suit := SuitClubs;
      'D': Suit := SuitDiamonds;
      'H': Suit := SuitHearts;
    else
      Suit := SuitSpades;
    end;
    AppendCard(Result, MakeCard(Suit, Rank));
  end;
end;

{ A table whose shoe deals Codes first (player, dealer, player, dealer,
  then in turn). }
function ArrangedTable(const Codes: string; HitsSoft17: Boolean): TBlackjackTable;
var
  Options: TBlackjackOptions;
begin
  Options.Decks := 6;
  Options.DealerHitsSoft17 := HitsSoft17;
  Result := TBlackjackTable.Create(Options, Bankroll, 1);
  Result.Shoe.Arrange(CardsOf(Codes));
end;

procedure PlayDealer(Table: TBlackjackTable);
begin
  while Table.DealerMustDraw do
    Table.DealerDraw;
  Table.Settle;
end;

procedure TestHands;
begin
  CheckNumber('hands: ace and king make 21', HandValue(CardsOf('AS KD')).Total, 21);
  Check('hands: ace and king is blackjack', IsNatural(CardsOf('AS KD')));
  Check('hands: three cards to 21 is not', not IsNatural(CardsOf('7S 7D 7H')));
  Check('hands: ace six is soft', HandValue(CardsOf('AS 6D')).Soft);
  CheckNumber('hands: ace six is 17', HandValue(CardsOf('AS 6D')).Total, 17);
  CheckNumber('hands: ace six ten is hard 17', HandValue(CardsOf('AS 6D TH')).Total, 17);
  Check('hands: and not soft', not HandValue(CardsOf('AS 6D TH')).Soft);
  CheckNumber('hands: two aces are 12', HandValue(CardsOf('AS AD')).Total, 12);
  CheckNumber('hands: two aces and nine are 21', HandValue(CardsOf('AS AD 9C')).Total, 21);
  Check('hands: king queen two is bust', IsBust(CardsOf('KS QD 2C')));
  CheckText('hands: soft total written', HandText(CardsOf('AS 6D'), 2, False), 'Soft 17');
  CheckText('hands: blackjack written', HandText(CardsOf('AS KD'), 2, False), 'Blackjack');
  CheckText('hands: 21 after a split is 21', HandText(CardsOf('AS KD'), 2, True), '21');
  CheckText('hands: bust written', HandText(CardsOf('KS QD 2C'), 3, False), 'Bust');
  CheckText('hands: the first card only', HandText(CardsOf('KS QD'), 1, False), '10');
  CheckText('money: whole dollars', MoneyText(500), '$5');
  CheckText('money: cents and thousands', MoneyText(150050), '$1,500.50');
  CheckText('money: below zero', MoneyText(-2500), '-$25');
end;

procedure TestShoe;
var
  Shoe: TBlackjackShoe;
  Dealt: LongInt;
begin
  Shoe := TBlackjackShoe.Create(6, 3);
  try
    CheckNumber('shoe: six decks are 312 cards', Shoe.CardCount, 312);
    Dealt := 0;
    while not Shoe.CutCardReached do
    begin
      Shoe.Deal;
      Inc(Dealt);
    end;
    CheckNumber('shoe: the cut card is three quarters in', Dealt, 234);
    Shoe.Shuffle;
    CheckNumber('shoe: shuffled full again', Shoe.CardsLeft, 312);
  finally
    Shoe.Free;
  end;
end;

procedure TestNaturals;
var
  Table: TBlackjackTable;
begin
  Table := ArrangedTable('AS 9H KD 7C', False);
  try
    Table.Deal(Bet);
    Check('blackjack: the round is over at once', Table.Phase = PhaseSettled);
    Check('blackjack: the hand is a blackjack', Table.Hands[0].Outcome = OutcomeBlackjack);
    CheckNumber('blackjack: pays 3 to 2', Table.Bankroll, Bankroll + Bet * 3 div 2);
    CheckNumber('blackjack: the round result', Table.RoundResult, Bet * 3 div 2);
  finally
    Table.Free;
  end;
  { The dealer's blackjack under a ten: no insurance offered, the
    player's 19 loses at once. }
  Table := ArrangedTable('TS KH 9D AC', False);
  try
    Table.Deal(Bet);
    Check('dealer blackjack: found under a ten', Table.Phase = PhaseSettled);
    CheckNumber('dealer blackjack: the bet is lost', Table.Bankroll, Bankroll - Bet);
  finally
    Table.Free;
  end;
end;

procedure TestInsurance;
var
  Table: TBlackjackTable;
begin
  Table := ArrangedTable('TH AS 9D KC', False);
  try
    Table.Deal(Bet);
    Check('insurance: offered under an ace', Table.Phase = PhaseInsurance);
    Table.DecideInsurance(True);
    Check('insurance: the dealer had blackjack', Table.Phase = PhaseSettled);
    CheckNumber('insurance: half the bet', Table.Insurance, Bet div 2);
    CheckNumber('insurance: paid 2 to 1, the hand lost: even', Table.Bankroll, Bankroll);
  finally
    Table.Free;
  end;
  Table := ArrangedTable('TH AS 9D 6C 5S', False);
  try
    Table.Deal(Bet);
    Table.DecideInsurance(True);
    Check('insurance: no blackjack, play goes on', Table.Phase = PhasePlayer);
    CheckNumber('insurance: lost', Table.Bankroll, Bankroll - Bet - Bet div 2);
  finally
    Table.Free;
  end;
end;

procedure TestSoft17;
var
  Table: TBlackjackTable;
begin
  { Player 18 against the dealer's ace six, then a five and a nine. }
  Table := ArrangedTable('TH AS 8D 6C 5H 9S', False);
  try
    Table.Deal(Bet);
    Table.DecideInsurance(False);
    Table.Stand;
    Check('soft 17: the dealer''s turn', Table.Phase = PhaseDealer);
    Check('soft 17: standing on it', not Table.DealerMustDraw);
    PlayDealer(Table);
    Check('soft 17: 18 beats it', Table.Hands[0].Outcome = OutcomeWin);
    CheckNumber('soft 17: paid even money', Table.Bankroll, Bankroll + Bet);
  finally
    Table.Free;
  end;
  Table := ArrangedTable('TH AS 8D 6C 5H 9S', True);
  try
    Table.Deal(Bet);
    Table.DecideInsurance(False);
    Table.Stand;
    Check('hit soft 17: the dealer draws', Table.DealerMustDraw);
    PlayDealer(Table);
    CheckNumber('hit soft 17: the dealer reaches 21', Table.DealerValue.Total, 21);
    Check('hit soft 17: 18 loses', Table.Hands[0].Outcome = OutcomeLose);
    CheckNumber('hit soft 17: the bet is lost', Table.Bankroll, Bankroll - Bet);
  finally
    Table.Free;
  end;
end;

procedure TestDoubleAndBust;
var
  Table: TBlackjackTable;
begin
  Table := ArrangedTable('5H 9S 6D 7C TH 8D', False);
  try
    Table.Deal(Bet);
    Check('double: allowed on 11', Table.CanDouble);
    Table.DoubleDown;
    CheckNumber('double: one card only', Length(Table.Hands[0].Cards), 3);
    CheckNumber('double: the bet doubled', Table.Hands[0].Bet, 2 * Bet);
    PlayDealer(Table);
    Check('double: the dealer busts', IsBust(Table.DealerCards));
    CheckNumber('double: wins twice the bet', Table.Bankroll, Bankroll + 2 * Bet);
  finally
    Table.Free;
  end;
  Table := ArrangedTable('TH 9S 6D 7C KS', False);
  try
    Table.Deal(Bet);
    Table.Hit;
    Check('bust: the round ends without the dealer', Table.Phase = PhaseSettled);
    Check('bust: the hand busted', Table.Hands[0].Outcome = OutcomeBust);
    CheckNumber('bust: the dealer drew nothing', Length(Table.DealerCards), 2);
    CheckNumber('bust: the bet is lost', Table.Bankroll, Bankroll - Bet);
  finally
    Table.Free;
  end;
end;

procedure TestSplits;
var
  Table: TBlackjackTable;
begin
  { Eights split; the first becomes 11 and is doubled to 21; the second
    gets a king and stands; the dealer's 16 draws a six and busts. }
  Table := ArrangedTable('8H 9S 8D 7C 3H TS KC 6D', False);
  try
    Table.Deal(Bet);
    Check('split: a pair may be split', Table.CanSplit);
    Table.Split;
    CheckNumber('split: two hands', Table.HandCount, 2);
    CheckNumber('split: the first got its second card', HandValue(Table.Hands[0].Cards).Total, 11);
    Check('split: doubling after a split', Table.CanDouble);
    Table.DoubleDown;
    CheckNumber('split: now on the second hand', Table.Active, 1);
    CheckNumber('split: which got its second card', HandValue(Table.Hands[1].Cards).Total, 18);
    Table.Stand;
    PlayDealer(Table);
    Check('split: both hands win', (Table.Hands[0].Outcome = OutcomeWin) and (Table.Hands[1].Outcome = OutcomeWin));
    CheckNumber('split: paid on three bets', Table.Bankroll, Bankroll + 3 * Bet);
  finally
    Table.Free;
  end;
  { Split aces take one card each; ace and king after a split is 21,
    not blackjack. }
  Table := ArrangedTable('AH 9S AD 7C 5H KS TC', False);
  try
    Table.Deal(Bet);
    Table.Split;
    Check('split aces: both hands are done', Table.Phase = PhaseDealer);
    CheckNumber('split aces: one card each', Length(Table.Hands[0].Cards), 2);
    PlayDealer(Table);
    Check('split aces: 21 wins even money', Table.Hands[1].Outcome = OutcomeWin);
    CheckNumber('split aces: paid 1 to 1', Table.Hands[1].Payout, 2 * Bet);
  finally
    Table.Free;
  end;
  Table := ArrangedTable('KH 9S 5D 7C', False);
  try
    Table.Deal(Bet);
    Check('split: not a king and a five', not Table.CanSplit);
  finally
    Table.Free;
  end;
  Table := ArrangedTable('KH 9S QD 7C', False);
  try
    Table.Deal(Bet);
    Check('split: a king and a queen are a pair of tens', Table.CanSplit);
  finally
    Table.Free;
  end;
end;

procedure TestBlackjack;
begin
  TestHands;
  TestShoe;
  TestNaturals;
  TestInsurance;
  TestSoft17;
  TestDoubleAndBust;
  TestSplits;
end;

end.
