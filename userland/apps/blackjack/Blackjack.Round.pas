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
  A blackjack table with one player against the dealer, with nothing of
  the screen in it.

  A round: the bet leaves the bankroll; the player and the dealer get
  two cards each, the dealer's second face down. With an ace showing
  the player may insure for half the bet (paid 2 to 1 if the dealer has
  blackjack). With an ace or a ten-card showing the dealer looks for
  blackjack and, holding one, ends the round at once (a player's
  blackjack pushes). A player's blackjack otherwise pays 3 to 2.

  The player then plays each hand in turn: hit, stand, double down
  (one more card for as much again, on any first two cards, after a
  split too) or split a pair of equal value into two hands (up to four;
  split aces take one card each and cannot be hit or split again, and
  21 made after a split is not blackjack). The dealer then shows the
  hidden card and draws to 17, hitting a soft 17 if the table says so,
  and each hand is settled: a win pays 1 to 1, a push returns the bet.

  Amounts are cents.
}
unit Blackjack.Round;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck,
  Blackjack.Hands,
  Blackjack.Shoe;

const
  MaximumHands = 4;

type
  TPhase = (PhaseBetting, PhaseInsurance, PhasePlayer, PhaseDealer, PhaseSettled);
  THandOutcome = (OutcomeNone, OutcomeWin, OutcomeBlackjack, OutcomePush, OutcomeLose, OutcomeBust);

  TPlayerHand = record
    Cards: TCards;
    Bet: Int64;
    Doubled: Boolean;
    Finished: Boolean;
    FromSplit: Boolean;
    SplitAces: Boolean;
    Outcome: THandOutcome;
    { What it gave back to the bankroll (the bet included). }
    Payout: Int64;
  end;

  TBlackjackOptions = record
    Decks: LongInt;
    DealerHitsSoft17: Boolean;
  end;

  TBlackjackTable = class
  private
    FShoe: TBlackjackShoe;
    FOptions: TBlackjackOptions;
    FBankroll: Int64;
    FPhase: TPhase;
    FDealer: TCards;
    FHoleShown: Boolean;
    FHands: array of TPlayerHand;
    FActive: LongInt;
    FInsurance: Int64;
    FInsurancePayout: Int64;
    FShuffledThisRound: Boolean;
    function GetHand(Index: LongInt): TPlayerHand;
    function GetHandCount: LongInt;
    procedure DealTo(Hand: LongInt);
    procedure LookForNaturals;
    procedure FinishHand;
    procedure Advance;
    procedure SettleHands;
  public
    constructor Create(const Options: TBlackjackOptions; Bankroll: Int64; Seed: QWord);
    destructor Destroy; override;
    { New options shuffle a new shoe (at the next round if one is on). }
    procedure ChangeOptions(const Options: TBlackjackOptions);
    function CanDeal(Bet: Int64): Boolean;
    procedure Deal(Bet: Int64);
    procedure DecideInsurance(Take: Boolean);
    function CanHit: Boolean;
    function CanStand: Boolean;
    function CanDouble: Boolean;
    function CanSplit: Boolean;
    procedure Hit;
    procedure Stand;
    procedure DoubleDown;
    procedure Split;
    { The dealer's turn: whether another card is due, and drawing it. }
    function DealerMustDraw: Boolean;
    procedure DealerDraw;
    { The dealer has finished drawing: settles every hand. }
    procedure Settle;
    { What the round won or lost in all (payouts less stakes). }
    function RoundResult: Int64;
    function DealerValue: THandValue;
    property Shoe: TBlackjackShoe read FShoe;
    property Options: TBlackjackOptions read FOptions;
    property Bankroll: Int64 read FBankroll write FBankroll;
    property Phase: TPhase read FPhase;
    property DealerCards: TCards read FDealer;
    property HoleShown: Boolean read FHoleShown;
    property HandCount: LongInt read GetHandCount;
    property Hands[Index: LongInt]: TPlayerHand read GetHand;
    property Active: LongInt read FActive;
    property Insurance: Int64 read FInsurance;
    property InsurancePayout: Int64 read FInsurancePayout;
    property ShuffledThisRound: Boolean read FShuffledThisRound;
  end;

implementation

constructor TBlackjackTable.Create(const Options: TBlackjackOptions; Bankroll: Int64; Seed: QWord);
begin
  inherited Create;
  FOptions := Options;
  FShoe := TBlackjackShoe.Create(Options.Decks, Seed);
  FBankroll := Bankroll;
  FPhase := PhaseBetting;
end;

destructor TBlackjackTable.Destroy;
begin
  FShoe.Free;
  inherited Destroy;
end;

procedure TBlackjackTable.ChangeOptions(const Options: TBlackjackOptions);
var
  Seed: QWord;
begin
  if Options.Decks <> FOptions.Decks then
  begin
    Seed := QWord(FShoe.CardsLeft) * 7919 + QWord(FBankroll);
    FShoe.Free;
    FShoe := TBlackjackShoe.Create(Options.Decks, Seed);
  end;
  FOptions := Options;
end;

function TBlackjackTable.GetHand(Index: LongInt): TPlayerHand;
begin
  Result := FHands[Index];
end;

function TBlackjackTable.GetHandCount: LongInt;
begin
  Result := Length(FHands);
end;

procedure TBlackjackTable.DealTo(Hand: LongInt);
begin
  AppendCard(FHands[Hand].Cards, FShoe.Deal);
end;

function TBlackjackTable.DealerValue: THandValue;
begin
  Result := HandValue(FDealer);
end;

function TBlackjackTable.CanDeal(Bet: Int64): Boolean;
begin
  Result := (FPhase in [PhaseBetting, PhaseSettled]) and (Bet > 0) and (Bet <= FBankroll);
end;

procedure TBlackjackTable.Deal(Bet: Int64);
begin
  if not CanDeal(Bet) then
    Exit;
  FShuffledThisRound := FShoe.CutCardReached;
  if FShuffledThisRound then
    FShoe.Shuffle;
  Dec(FBankroll, Bet);
  SetLength(FHands, 1);
  FHands[0].Cards := nil;
  FHands[0].Bet := Bet;
  FHands[0].Doubled := False;
  FHands[0].Finished := False;
  FHands[0].FromSplit := False;
  FHands[0].SplitAces := False;
  FHands[0].Outcome := OutcomeNone;
  FHands[0].Payout := 0;
  FActive := 0;
  FDealer := nil;
  FHoleShown := False;
  FInsurance := 0;
  FInsurancePayout := 0;
  DealTo(0);
  AppendCard(FDealer, FShoe.Deal);
  DealTo(0);
  AppendCard(FDealer, FShoe.Deal);
  if (RankOf(FDealer[0]) = RankAce) and (FBankroll >= Bet div 2) and (Bet div 2 > 0) then
    FPhase := PhaseInsurance
  else
    LookForNaturals;
end;

procedure TBlackjackTable.DecideInsurance(Take: Boolean);
begin
  if FPhase <> PhaseInsurance then
    Exit;
  if Take then
  begin
    FInsurance := FHands[0].Bet div 2;
    Dec(FBankroll, FInsurance);
  end;
  LookForNaturals;
end;

{ The dealer looks under an ace or a ten-card; blackjacks end the round. }
procedure TBlackjackTable.LookForNaturals;
var
  DealerNatural, PlayerNatural: Boolean;
begin
  DealerNatural := (CardPoints(FDealer[0]) >= 10) or (RankOf(FDealer[0]) = RankAce);
  DealerNatural := DealerNatural and IsNatural(FDealer);
  PlayerNatural := IsNatural(FHands[0].Cards);
  if FInsurance > 0 then
  begin
    if DealerNatural then
      FInsurancePayout := 3 * FInsurance;
    Inc(FBankroll, FInsurancePayout);
  end;
  if DealerNatural or PlayerNatural then
  begin
    FHoleShown := True;
    FHands[0].Finished := True;
    SettleHands;
    FPhase := PhaseSettled;
  end
  else
    FPhase := PhasePlayer;
end;

function TBlackjackTable.CanHit: Boolean;
begin
  Result := (FPhase = PhasePlayer) and not FHands[FActive].Finished and not FHands[FActive].SplitAces and
    (HandValue(FHands[FActive].Cards).Total < 21);
end;

function TBlackjackTable.CanStand: Boolean;
begin
  Result := (FPhase = PhasePlayer) and not FHands[FActive].Finished;
end;

function TBlackjackTable.CanDouble: Boolean;
begin
  Result := (FPhase = PhasePlayer) and not FHands[FActive].Finished and (Length(FHands[FActive].Cards) = 2) and
    not FHands[FActive].SplitAces and (FBankroll >= FHands[FActive].Bet);
end;

function TBlackjackTable.CanSplit: Boolean;
var
  Cards: TCards;
begin
  Result := False;
  if (FPhase <> PhasePlayer) or FHands[FActive].Finished or (Length(FHands) >= MaximumHands) then
    Exit;
  Cards := FHands[FActive].Cards;
  Result := (Length(Cards) = 2) and (CardPoints(Cards[0]) = CardPoints(Cards[1])) and
    not FHands[FActive].SplitAces and (FBankroll >= FHands[FActive].Bet);
end;

procedure TBlackjackTable.FinishHand;
begin
  FHands[FActive].Finished := True;
  Advance;
end;

{ On to the next hand still to play, or the dealer's turn. }
procedure TBlackjackTable.Advance;
var
  Index: LongInt;
  AnyStanding: Boolean;
begin
  for Index := 0 to High(FHands) do
    if not FHands[Index].Finished then
    begin
      FActive := Index;
      { A split hand gets its second card when it is reached. }
      if Length(FHands[Index].Cards) = 1 then
      begin
        DealTo(Index);
        if FHands[Index].SplitAces or (HandValue(FHands[Index].Cards).Total = 21) then
        begin
          FHands[Index].Finished := True;
          Continue;
        end;
      end;
      Exit;
    end;
  FHoleShown := True;
  AnyStanding := False;
  for Index := 0 to High(FHands) do
    if not IsBust(FHands[Index].Cards) then
      AnyStanding := True;
  if AnyStanding then
    FPhase := PhaseDealer
  else
    Settle;
end;

procedure TBlackjackTable.Hit;
var
  Total: LongInt;
begin
  if not CanHit then
    Exit;
  DealTo(FActive);
  Total := HandValue(FHands[FActive].Cards).Total;
  if Total >= 21 then
    FinishHand;
end;

procedure TBlackjackTable.Stand;
begin
  if CanStand then
    FinishHand;
end;

procedure TBlackjackTable.DoubleDown;
begin
  if not CanDouble then
    Exit;
  Dec(FBankroll, FHands[FActive].Bet);
  FHands[FActive].Bet := 2 * FHands[FActive].Bet;
  FHands[FActive].Doubled := True;
  DealTo(FActive);
  FinishHand;
end;

procedure TBlackjackTable.Split;
var
  NewHand: TPlayerHand;
  Aces: Boolean;
begin
  if not CanSplit then
    Exit;
  Dec(FBankroll, FHands[FActive].Bet);
  Aces := RankOf(FHands[FActive].Cards[0]) = RankAce;
  NewHand := FHands[FActive];
  NewHand.Cards := nil;
  AppendCard(NewHand.Cards, FHands[FActive].Cards[1]);
  SetLength(FHands[FActive].Cards, 1);
  FHands[FActive].FromSplit := True;
  FHands[FActive].SplitAces := Aces;
  NewHand.FromSplit := True;
  NewHand.SplitAces := Aces;
  Insert(NewHand, FHands, FActive + 1);
  DealTo(FActive);
  if Aces or (HandValue(FHands[FActive].Cards).Total = 21) then
    FinishHand;
end;

function TBlackjackTable.DealerMustDraw: Boolean;
var
  Value: THandValue;
begin
  if FPhase <> PhaseDealer then
    Exit(False);
  Value := HandValue(FDealer);
  Result := (Value.Total < 17) or ((Value.Total = 17) and Value.Soft and FOptions.DealerHitsSoft17);
end;

procedure TBlackjackTable.DealerDraw;
begin
  if DealerMustDraw then
    AppendCard(FDealer, FShoe.Deal);
end;

procedure TBlackjackTable.SettleHands;
var
  Index: LongInt;
  Player, Dealer: LongInt;
  DealerNatural: Boolean;
begin
  Dealer := HandValue(FDealer).Total;
  DealerNatural := IsNatural(FDealer);
  for Index := 0 to High(FHands) do
  begin
    Player := HandValue(FHands[Index].Cards).Total;
    if Player > 21 then
      FHands[Index].Outcome := OutcomeBust
    else if IsNatural(FHands[Index].Cards) and not FHands[Index].FromSplit then
    begin
      if DealerNatural then
        FHands[Index].Outcome := OutcomePush
      else
        FHands[Index].Outcome := OutcomeBlackjack;
    end
    else if DealerNatural then
      FHands[Index].Outcome := OutcomeLose
    else if (Dealer > 21) or (Player > Dealer) then
      FHands[Index].Outcome := OutcomeWin
    else if Player = Dealer then
      FHands[Index].Outcome := OutcomePush
    else
      FHands[Index].Outcome := OutcomeLose;
    case FHands[Index].Outcome of
      OutcomeWin: FHands[Index].Payout := 2 * FHands[Index].Bet;
      OutcomeBlackjack: FHands[Index].Payout := FHands[Index].Bet + FHands[Index].Bet * 3 div 2;
      OutcomePush: FHands[Index].Payout := FHands[Index].Bet;
    else
      FHands[Index].Payout := 0;
    end;
    Inc(FBankroll, FHands[Index].Payout);
  end;
end;

procedure TBlackjackTable.Settle;
begin
  if FPhase = PhaseSettled then
    Exit;
  FHoleShown := True;
  SettleHands;
  FPhase := PhaseSettled;
end;

function TBlackjackTable.RoundResult: Int64;
var
  Index: LongInt;
begin
  Result := FInsurancePayout - FInsurance;
  for Index := 0 to High(FHands) do
    Inc(Result, FHands[Index].Payout - FHands[Index].Bet);
end;

end.
