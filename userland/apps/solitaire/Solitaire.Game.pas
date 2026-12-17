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
  Klondike's rules and score, with nothing of the screen in them.

  Thirteen piles: the stock, the waste, four foundations (built up by
  suit from the ace) and seven tableau columns (dealt 1 to 7 cards, the
  top one face up; built down in alternating colours, a space taking
  only a king). Drawing turns one or three cards from the stock onto the
  waste; an empty stock takes the waste back face down, as often as the
  scoring allows (Vegas: not at all drawing one, twice drawing three).
  A tableau card left face down on top turns over by itself.

  Scoring, standard: waste to tableau 5, to a foundation 10, tableau to
  a foundation 10, a card turned over 5, a foundation card back to the
  tableau -15, the waste turned back -100 drawing one or -20 drawing
  three, and in a timed game -2 every ten seconds and a bonus of
  700000 / seconds on winning after 30 seconds or more; never below 0.
  Vegas: the game costs 52 and each card on a foundation pays 5 (taken
  back if it leaves). None: no score.

  Every change can be undone, back to the deal.
}
unit Solitaire.Game;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck;

const
  StockPile = 0;
  WastePile = 1;
  FirstFoundation = 2;
  LastFoundation = 5;
  FirstTableau = 6;
  LastTableau = 12;
  TableauColumns = 7;
  NoPile = -1;

type
  TPileNumber = StockPile..LastTableau;
  TPileKind = (PileStock, PileWaste, PileFoundation, PileTableau);
  TScoring = (ScoringStandard, ScoringVegas, ScoringNone);

  { Cards[0] is at the bottom; the first FaceDown of them are face
    down (the stock's all are). }
  TPile = record
    Cards: TCards;
    FaceDown: LongInt;
  end;

  TSolitaireRules = record
    DrawCount: LongInt;
    Scoring: TScoring;
    Timed: Boolean;
  end;

  TSolitaireState = record
    Piles: array[TPileNumber] of TPile;
    Score: LongInt;
    Recycles: LongInt;
    { How many of the waste's top cards are spread (drawing three). }
    WasteFan: LongInt;
    Moves: LongInt;
  end;

  TMoveKind = (MoveNone, MoveDraw, MoveCards);

  { Draw, or the cards from Index up of Source onto Target. }
  TSolitaireMove = record
    Kind: TMoveKind;
    Source: TPileNumber;
    Index: LongInt;
    Target: TPileNumber;
  end;

  TSolitaireGame = class
  private
    FRules: TSolitaireRules;
    FState: TSolitaireState;
    FHistory: array of TSolitaireState;
    FSeed: QWord;
    procedure Remember;
    procedure AddScore(Points: LongInt);
    procedure TurnOverTop(Pile: TPileNumber);
    function IsRun(Pile: TPileNumber; Index: LongInt): Boolean;
  public
    constructor Create(const Rules: TSolitaireRules);
    { A new game from Seed (Cards.Random): the same seed, the same deal. }
    procedure Deal(Seed: QWord);
    function Pile(Number: TPileNumber): TPile;
    function CardCount(Number: TPileNumber): LongInt;
    function TopCard(Number: TPileNumber): TCard;
    function IsFaceUp(Number: TPileNumber; Index: LongInt): Boolean;
    { How often the waste may go back to the stock (-1: always). }
    function RecyclesAllowed: LongInt;
    function CanDraw: Boolean;
    { Turns cards from the stock, or the waste back over. }
    function Draw: Boolean;
    { Whether the cards from Index up of Source may be lifted (a
      single top card, or a tableau run of face-up cards). }
    function CanPickUp(Source: TPileNumber; Index: LongInt): Boolean;
    function CanMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
    function Move(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
    { The foundation the top card of Source can go on (NoPile if none). }
    function FoundationFor(Source: TPileNumber): LongInt;
    function CanUndo: Boolean;
    procedure Undo;
    function IsWon: Boolean;
    { Every tableau card face up and the stock and waste empty: the rest
      can go to the foundations one after another. }
    function CanAutoFinish: Boolean;
    { Standard timed scoring: Seconds more of play. }
    procedure TimePassed(OldSeconds, NewSeconds: LongInt);
    { The bonus for winning in Seconds (standard timed scoring). }
    function WinBonus(Seconds: LongInt): LongInt;
    procedure AwardBonus(Points: LongInt);
    property Rules: TSolitaireRules read FRules;
    property State: TSolitaireState read FState;
    property Score: LongInt read FState.Score;
    property Seed: QWord read FSeed;
  end;

function PileKind(Number: TPileNumber): TPileKind;
function DrawMove: TSolitaireMove;
function CardsMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): TSolitaireMove;

implementation

uses
  Cards.Random;

const
  VegasCost = 52;
  VegasCardValue = 5;
  TimePenalty = 2;
  TimePenaltyInterval = 10;
  BonusNumerator = 700000;
  BonusMinimumSeconds = 30;

function PileKind(Number: TPileNumber): TPileKind;
begin
  case Number of
    StockPile: Result := PileStock;
    WastePile: Result := PileWaste;
    FirstFoundation..LastFoundation: Result := PileFoundation;
  else
    Result := PileTableau;
  end;
end;

function DrawMove: TSolitaireMove;
begin
  Result.Kind := MoveDraw;
  Result.Source := StockPile;
  Result.Index := 0;
  Result.Target := WastePile;
end;

function CardsMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): TSolitaireMove;
begin
  Result.Kind := MoveCards;
  Result.Source := Source;
  Result.Index := Index;
  Result.Target := Target;
end;

{ Dynamic arrays are shared when a record is copied: a saved state gets
  copies of its own. }
function CopyOfState(const State: TSolitaireState): TSolitaireState;
var
  Number: TPileNumber;
begin
  Result := State;
  for Number := Low(TPileNumber) to High(TPileNumber) do
    Result.Piles[Number].Cards := Copy(State.Piles[Number].Cards);
end;

constructor TSolitaireGame.Create(const Rules: TSolitaireRules);
begin
  inherited Create;
  FRules := Rules;
  if FRules.DrawCount <> 3 then
    FRules.DrawCount := 1;
end;

procedure TSolitaireGame.Deal(Seed: QWord);
var
  Generator: TCardRandom;
  Deck: TCards;
  Number: TPileNumber;
  Column, Row, Next: LongInt;
begin
  FSeed := Seed;
  SeedRandom(Generator, Seed);
  Deck := NewDecks(1);
  ShuffleCards(Deck, Generator);
  for Number := Low(TPileNumber) to High(TPileNumber) do
  begin
    FState.Piles[Number].Cards := nil;
    FState.Piles[Number].FaceDown := 0;
  end;
  Next := 0;
  for Column := 0 to TableauColumns - 1 do
  begin
    for Row := 0 to Column do
    begin
      AppendCard(FState.Piles[FirstTableau + Column].Cards, Deck[Next]);
      Inc(Next);
    end;
    FState.Piles[FirstTableau + Column].FaceDown := Column;
  end;
  while Next < CardsInDeck do
  begin
    AppendCard(FState.Piles[StockPile].Cards, Deck[Next]);
    Inc(Next);
  end;
  FState.Piles[StockPile].FaceDown := Length(FState.Piles[StockPile].Cards);
  FState.Recycles := 0;
  FState.WasteFan := 0;
  FState.Moves := 0;
  if FRules.Scoring = ScoringVegas then
    FState.Score := -VegasCost
  else
    FState.Score := 0;
  FHistory := nil;
end;

function TSolitaireGame.Pile(Number: TPileNumber): TPile;
begin
  Result := FState.Piles[Number];
end;

function TSolitaireGame.CardCount(Number: TPileNumber): LongInt;
begin
  Result := Length(FState.Piles[Number].Cards);
end;

function TSolitaireGame.TopCard(Number: TPileNumber): TCard;
begin
  Result := FState.Piles[Number].Cards[High(FState.Piles[Number].Cards)];
end;

function TSolitaireGame.IsFaceUp(Number: TPileNumber; Index: LongInt): Boolean;
begin
  Result := (Index >= FState.Piles[Number].FaceDown) and (Index < CardCount(Number));
end;

procedure TSolitaireGame.Remember;
begin
  SetLength(FHistory, Length(FHistory) + 1);
  FHistory[High(FHistory)] := CopyOfState(FState);
end;

procedure TSolitaireGame.AddScore(Points: LongInt);
begin
  if FRules.Scoring = ScoringNone then
    Exit;
  Inc(FState.Score, Points);
  if (FRules.Scoring = ScoringStandard) and (FState.Score < 0) then
    FState.Score := 0;
end;

function TSolitaireGame.RecyclesAllowed: LongInt;
begin
  if FRules.Scoring <> ScoringVegas then
    Result := -1
  else if FRules.DrawCount = 3 then
    Result := 2
  else
    Result := 0;
end;

function TSolitaireGame.CanDraw: Boolean;
begin
  Result := (CardCount(StockPile) > 0) or ((CardCount(WastePile) > 0) and
    ((RecyclesAllowed < 0) or (FState.Recycles < RecyclesAllowed)));
end;

function TSolitaireGame.Draw: Boolean;
var
  Count: LongInt;
  Waste: TCards;
begin
  Result := CanDraw;
  if not Result then
    Exit;
  Remember;
  if CardCount(StockPile) = 0 then
  begin
    { The waste goes back over: its top card becomes the stock's bottom. }
    Waste := FState.Piles[WastePile].Cards;
    FState.Piles[WastePile].Cards := nil;
    FState.Piles[StockPile].Cards := nil;
    for Count := High(Waste) downto 0 do
      AppendCard(FState.Piles[StockPile].Cards, Waste[Count]);
    FState.Piles[StockPile].FaceDown := Length(Waste);
    FState.WasteFan := 0;
    Inc(FState.Recycles);
    if FRules.Scoring = ScoringStandard then
      if FRules.DrawCount = 3 then
        AddScore(-20)
      else
        AddScore(-100);
  end
  else
  begin
    Count := 0;
    while (Count < FRules.DrawCount) and (CardCount(StockPile) > 0) do
    begin
      AppendCard(FState.Piles[WastePile].Cards, TakeLastCard(FState.Piles[StockPile].Cards));
      Inc(Count);
    end;
    FState.Piles[StockPile].FaceDown := CardCount(StockPile);
    FState.WasteFan := Count;
  end;
  Inc(FState.Moves);
end;

function TSolitaireGame.IsRun(Pile: TPileNumber; Index: LongInt): Boolean;
var
  Position: LongInt;
  Lower, Upper: TCard;
begin
  for Position := Index to CardCount(Pile) - 2 do
  begin
    Lower := FState.Piles[Pile].Cards[Position];
    Upper := FState.Piles[Pile].Cards[Position + 1];
    if (IsRedCard(Lower) = IsRedCard(Upper)) or (RankOf(Upper) + 1 <> RankOf(Lower)) then
      Exit(False);
  end;
  Result := True;
end;

function TSolitaireGame.CanPickUp(Source: TPileNumber; Index: LongInt): Boolean;
begin
  if (Index < 0) or (Index >= CardCount(Source)) or not IsFaceUp(Source, Index) then
    Exit(False);
  case PileKind(Source) of
    PileStock: Result := False;
    PileWaste, PileFoundation: Result := Index = CardCount(Source) - 1;
  else
    Result := IsRun(Source, Index);
  end;
end;

function TSolitaireGame.CanMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
var
  Moving: TCard;
  Top: TCard;
begin
  Result := False;
  if (Source = Target) or not CanPickUp(Source, Index) then
    Exit;
  Moving := FState.Piles[Source].Cards[Index];
  case PileKind(Target) of
    PileFoundation:
      begin
        if Index <> CardCount(Source) - 1 then
          Exit;
        if CardCount(Target) = 0 then
          Result := RankOf(Moving) = RankAce
        else
        begin
          Top := TopCard(Target);
          Result := (SuitOf(Top) = SuitOf(Moving)) and (RankOf(Moving) = RankOf(Top) + 1);
        end;
      end;
    PileTableau:
      if CardCount(Target) = 0 then
        Result := RankOf(Moving) = RankKing
      else
      begin
        Top := TopCard(Target);
        Result := (IsRedCard(Top) <> IsRedCard(Moving)) and (RankOf(Moving) + 1 = RankOf(Top));
      end;
  end;
end;

procedure TSolitaireGame.TurnOverTop(Pile: TPileNumber);
begin
  if (PileKind(Pile) = PileTableau) and (CardCount(Pile) > 0) and
     (FState.Piles[Pile].FaceDown >= CardCount(Pile)) then
  begin
    FState.Piles[Pile].FaceDown := CardCount(Pile) - 1;
    if FRules.Scoring = ScoringStandard then
      AddScore(5);
  end;
end;

function TSolitaireGame.Move(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
var
  Moving: TCards;
  Position: LongInt;
  SourceKind, TargetKind: TPileKind;
begin
  Result := CanMove(Source, Index, Target);
  if not Result then
    Exit;
  Remember;
  Moving := Copy(FState.Piles[Source].Cards, Index, CardCount(Source) - Index);
  SetLength(FState.Piles[Source].Cards, Index);
  for Position := 0 to High(Moving) do
    AppendCard(FState.Piles[Target].Cards, Moving[Position]);
  SourceKind := PileKind(Source);
  TargetKind := PileKind(Target);
  if SourceKind = PileWaste then
  begin
    Dec(FState.WasteFan);
    if (FState.WasteFan < 1) and (CardCount(WastePile) > 0) then
      FState.WasteFan := 1;
  end;
  case FRules.Scoring of
    ScoringStandard:
      if (SourceKind = PileWaste) and (TargetKind = PileTableau) then
        AddScore(5)
      else if TargetKind = PileFoundation then
        AddScore(10)
      else if (SourceKind = PileFoundation) and (TargetKind = PileTableau) then
        AddScore(-15);
    ScoringVegas:
      if TargetKind = PileFoundation then
        AddScore(VegasCardValue)
      else if SourceKind = PileFoundation then
        AddScore(-VegasCardValue);
  end;
  TurnOverTop(Source);
  Inc(FState.Moves);
end;

function TSolitaireGame.FoundationFor(Source: TPileNumber): LongInt;
var
  Target: TPileNumber;
begin
  Result := NoPile;
  if CardCount(Source) = 0 then
    Exit;
  for Target := FirstFoundation to LastFoundation do
    if CanMove(Source, CardCount(Source) - 1, Target) then
      Exit(Target);
end;

function TSolitaireGame.CanUndo: Boolean;
begin
  Result := Length(FHistory) > 0;
end;

procedure TSolitaireGame.Undo;
begin
  if not CanUndo then
    Exit;
  FState := FHistory[High(FHistory)];
  SetLength(FHistory, Length(FHistory) - 1);
end;

function TSolitaireGame.IsWon: Boolean;
var
  Number: TPileNumber;
begin
  for Number := FirstFoundation to LastFoundation do
    if CardCount(Number) <> RanksInSuit then
      Exit(False);
  Result := True;
end;

function TSolitaireGame.CanAutoFinish: Boolean;
var
  Number: TPileNumber;
begin
  if (CardCount(StockPile) > 0) or (CardCount(WastePile) > 0) or IsWon then
    Exit(False);
  for Number := FirstTableau to LastTableau do
    if FState.Piles[Number].FaceDown > 0 then
      Exit(False);
  Result := True;
end;

procedure TSolitaireGame.TimePassed(OldSeconds, NewSeconds: LongInt);
var
  Steps: LongInt;
begin
  if (FRules.Scoring <> ScoringStandard) or not FRules.Timed then
    Exit;
  Steps := NewSeconds div TimePenaltyInterval - OldSeconds div TimePenaltyInterval;
  if Steps > 0 then
    AddScore(-TimePenalty * Steps);
end;

function TSolitaireGame.WinBonus(Seconds: LongInt): LongInt;
begin
  if (FRules.Scoring <> ScoringStandard) or not FRules.Timed or (Seconds < BonusMinimumSeconds) then
    Result := 0
  else
    Result := BonusNumerator div Seconds;
end;

procedure TSolitaireGame.AwardBonus(Points: LongInt);
begin
  AddScore(Points);
end;

end.
