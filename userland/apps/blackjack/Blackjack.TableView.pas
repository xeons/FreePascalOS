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
  The blackjack table: the dealer's hand at the top, the player's hands
  along the bottom (side by side after a split, the one being played
  outlined in the accent), the shoe at the top right, the table's rules
  printed on the baize, each hand's total, its stake as a stack of chips
  and, when the round is over, what it won or lost.

  The game deals at once (Blackjack.Round); the view catches up a card
  at a time, each gliding from the shoe to its place in the order a
  dealer deals them, the dealer's second card face down until it is
  turned. OnCaughtUp follows the last card.
}
unit Blackjack.TableView;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Cards.Deck,
  Cards.Geometry,
  Cards.Table,
  Blackjack.Round;

type
  TViewEvent = procedure(Sender: TObject) of object;

  TCardPlace = record
    X: LongInt;
    Y: LongInt;
  end;

  TBlackjackView = class(TCardTable)
  private
    FTable: TBlackjackTable;
    FPendingBet: Int64;
    FMessage: string;
    FShownDealer: LongInt;
    FShownHands: array[0..MaximumHands - 1] of LongInt;
    FFlying: Boolean;
    FFlight: TCardFlight;
    FFlightCard: TCard;
    FFlightFaceUp: Boolean;
    FFlightToDealer: Boolean;
    FFlightHand: LongInt;
    FOnCaughtUp: TViewEvent;
    function CardWidthFor: LongInt;
    function Step: LongInt;
    function ShoePlace: TCardPlace;
    function DealerCardPlace(Index, Count: LongInt): TCardPlace;
    function HandCardPlace(Hand, Index, Count: LongInt): TCardPlace;
    function NextMissing(out ToDealer: Boolean; out Hand, Index: LongInt): Boolean;
    procedure PaintRules(var Canvas: TCanvas);
    procedure PaintShoe(var Canvas: TCanvas);
    procedure PaintDealer(var Canvas: TCanvas);
    procedure PaintHands(var Canvas: TCanvas);
    procedure PaintChips(var Canvas: TCanvas; CentreX, Top: LongInt; Amount: Int64);
  protected
    procedure PaintTable(var Canvas: TCanvas); override;
    procedure AnimationFrame(Now: QWord); override;
  public
    procedure ShowTable(Table: TBlackjackTable);
    { Deals what the table has that is not shown yet, a card at a time. }
    procedure CatchUp;
    { The active hand was split: its second card is now the next hand's. }
    procedure HandSplit(Index: LongInt);
    { Everything shown as it is, at once. }
    procedure ShowAll;
    { A round has been dealt: every card comes in from the shoe. }
    procedure DealAfresh;
    function Busy: Boolean;
    property PendingBet: Int64 read FPendingBet write FPendingBet;
    property Message: string read FMessage write FMessage;
    property OnCaughtUp: TViewEvent read FOnCaughtUp write FOnCaughtUp;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.SmoothShapes,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection,
  Font.Faces,
  Windowing.Fonts,
  Controls.Text,
  Controls.Timers,
  Cards.Images,
  Blackjack.Hands;

const
  MaximumCardWidth = 110;
  DealDuration = 230;
  ChipColors: array[0..3] of TColor = ($FFC62F3A, $FF23874F, $FF22252B, $FF6A3FA0);
  ChipValues: array[0..3] of Int64 = (500, 2500, 10000, 50000);
  WinBadge: TColor = $D0187A3C;
  LoseBadge: TColor = $D08A1E24;
  PushBadge: TColor = $D0505862;
  TotalBadge: TColor = $B0101A14;

procedure TBlackjackView.ShowTable(Table: TBlackjackTable);
begin
  FTable := Table;
  ShowAll;
end;

procedure TBlackjackView.ShowAll;
var
  Index: LongInt;
begin
  FFlying := False;
  StopAnimation;
  if FTable = nil then
    Exit;
  FShownDealer := Length(FTable.DealerCards);
  for Index := 0 to MaximumHands - 1 do
    if Index < FTable.HandCount then
      FShownHands[Index] := Length(FTable.Hands[Index].Cards)
    else
      FShownHands[Index] := 0;
  Invalidate;
end;

procedure TBlackjackView.DealAfresh;
var
  Index: LongInt;
begin
  FFlying := False;
  FShownDealer := 0;
  for Index := 0 to MaximumHands - 1 do
    FShownHands[Index] := 0;
  Invalidate;
end;

procedure TBlackjackView.HandSplit(Index: LongInt);
var
  Hand: LongInt;
begin
  for Hand := MaximumHands - 1 downto Index + 2 do
    FShownHands[Hand] := FShownHands[Hand - 1];
  if Index + 1 < MaximumHands then
    FShownHands[Index + 1] := 1;
  FShownHands[Index] := 1;
  Invalidate;
end;

function TBlackjackView.Busy: Boolean;
begin
  Result := FFlying;
end;

{ The next card to deal: round by round, each hand then the dealer. }
function TBlackjackView.NextMissing(out ToDealer: Boolean; out Hand, Index: LongInt): Boolean;
var
  Round, Each: LongInt;
begin
  Result := False;
  ToDealer := False;
  Hand := 0;
  Index := 0;
  if FTable = nil then
    Exit;
  for Round := 0 to 21 do
  begin
    for Each := 0 to FTable.HandCount - 1 do
      if (FShownHands[Each] = Round) and (Length(FTable.Hands[Each].Cards) > Round) then
      begin
        Hand := Each;
        Index := Round;
        Exit(True);
      end;
    if (FShownDealer = Round) and (Length(FTable.DealerCards) > Round) then
    begin
      ToDealer := True;
      Index := Round;
      Exit(True);
    end;
  end;
end;

procedure TBlackjackView.CatchUp;
var
  ToDealer: Boolean;
  Hand, Index: LongInt;
  From, Onto: TCardPlace;
begin
  if FFlying then
    Exit;
  if not NextMissing(ToDealer, Hand, Index) then
  begin
    StopAnimation;
    Invalidate;
    if Assigned(FOnCaughtUp) then
      FOnCaughtUp(Self);
    Exit;
  end;
  Images.SetCardWidth(CardWidthFor);
  From := ShoePlace;
  FFlightToDealer := ToDealer;
  FFlightHand := Hand;
  if ToDealer then
  begin
    Onto := DealerCardPlace(Index, Index + 1);
    FFlightCard := FTable.DealerCards[Index];
    FFlightFaceUp := (Index <> 1) or FTable.HoleShown;
  end
  else
  begin
    Onto := HandCardPlace(Hand, Index, Index + 1);
    FFlightCard := FTable.Hands[Hand].Cards[Index];
    FFlightFaceUp := True;
  end;
  StartFlight(FFlight, From.X, From.Y, Onto.X, Onto.Y, TimerClock, DealDuration);
  FFlying := True;
  StartAnimation;
  Invalidate;
end;

procedure TBlackjackView.AnimationFrame(Now: QWord);
var
  X, Y: Double;
begin
  if FFlying and FlightPosition(FFlight, Now, X, Y) then
  begin
    FFlying := False;
    if FFlightToDealer then
      Inc(FShownDealer)
    else
      Inc(FShownHands[FFlightHand]);
    CatchUp;
  end;
  Invalidate;
end;

{ --- Geometry ---------------------------------------------------------------------------- }

function TBlackjackView.CardWidthFor: LongInt;
begin
  Result := TableWidth div 8;
  if Result > Trunc(TableHeight / 5.0) then
    Result := Trunc(TableHeight / 5.0);
  if Result > Scaled(MaximumCardWidth) then
    Result := Scaled(MaximumCardWidth);
  if Result < SmallestCardWidth then
    Result := SmallestCardWidth;
end;

function TBlackjackView.Step: LongInt;
begin
  Result := Images.Width * 9 div 20;
end;

function TBlackjackView.ShoePlace: TCardPlace;
begin
  Result.X := TableWidth - Images.Width - Scaled(18);
  Result.Y := Scaled(14);
end;

function TBlackjackView.DealerCardPlace(Index, Count: LongInt): TCardPlace;
var
  Width: LongInt;
begin
  if Count < 2 then
    Count := 2;
  Width := Images.Width + (Count - 1) * Step;
  Result.X := (TableWidth - Width) div 2 + Index * Step;
  Result.Y := Scaled(30);
end;

function TBlackjackView.HandCardPlace(Hand, Index, Count: LongInt): TCardPlace;
var
  Slot, Width, Hands: LongInt;
begin
  Hands := 1;
  if FTable <> nil then
    Hands := FTable.HandCount;
  if Hands < 1 then
    Hands := 1;
  Slot := TableWidth div Hands;
  if Count < 2 then
    Count := 2;
  Width := Images.Width + (Count - 1) * Step;
  Result.X := Hand * Slot + (Slot - Width) div 2 + Index * Step;
  Result.Y := TableHeight - Images.Height - Scaled(64);
end;

{ --- Painting ---------------------------------------------------------------------------- }

{ Lettering printed on the baize: white, faint. }
procedure DrawBaizeText(const Canvas: TCanvas; const Caption: string; const Box: TRectangle; PointTenths: LongWord;
  Alpha: Byte);
var
  Face: PFontFace;
begin
  Face := FontFace(PointTenths, True);
  if Face = nil then
    Face := ControlFace;
  DrawTextInBox(Canvas, Face, Caption, Box, AlignTextCenter, (LongWord(Alpha) shl 24) or $FFFFFF);
end;

{ The table's rules printed on the baize; once a round is over, what it
  came to in their place. }
procedure TBlackjackView.PaintRules(var Canvas: TCanvas);
var
  Middle: LongInt;
  Line: string;
begin
  Middle := TableHeight div 2 - Scaled(6);
  if FMessage <> '' then
  begin
    DrawTableBadge(Canvas, FMessage, TableWidth div 2, Middle - Scaled(4), 120, TotalBadge);
    Exit;
  end;
  DrawBaizeText(Canvas, 'BLACKJACK PAYS 3 TO 2', MakeRectangle(0, Middle - Scaled(24), TableWidth, Scaled(24)), 140,
    140);
  if (FTable <> nil) and FTable.Options.DealerHitsSoft17 then
    Line := 'Dealer hits soft 17  -  Insurance pays 2 to 1'
  else
    Line := 'Dealer stands on all 17s  -  Insurance pays 2 to 1';
  DrawBaizeText(Canvas, Line, MakeRectangle(0, Middle, TableWidth, Scaled(18)), 90, 110);
end;

procedure TBlackjackView.PaintShoe(var Canvas: TCanvas);
var
  Place: TCardPlace;
  Layer, Layers: LongInt;
begin
  Place := ShoePlace;
  Layers := 3;
  if FTable <> nil then
    Layers := 1 + FTable.Shoe.CardsLeft div 52;
  for Layer := Layers downto 0 do
    Images.DrawCard(Canvas, Place.X + Layer * 2, Place.Y + Layer * 2, 0, False, Back);
end;

procedure TBlackjackView.PaintDealer(var Canvas: TCanvas);
var
  Index: LongInt;
  Place: TCardPlace;
  FaceUp: Boolean;
  Caption: string;
  Value: THandValue;
begin
  for Index := 0 to FShownDealer - 1 do
  begin
    Place := DealerCardPlace(Index, FShownDealer);
    FaceUp := (Index <> 1) or FTable.HoleShown;
    Images.DrawShadow(Canvas, Place.X, Place.Y);
    Images.DrawCard(Canvas, Place.X, Place.Y, FTable.DealerCards[Index], FaceUp, Back);
  end;
  if FShownDealer = 0 then
    Exit;
  if FTable.HoleShown then
    Caption := HandText(FTable.DealerCards, FShownDealer, False)
  else
  begin
    Value := PartialHandValue(FTable.DealerCards, 1);
    Caption := IntToStr(Value.Total);
  end;
  Place := DealerCardPlace(0, FShownDealer);
  DrawTableBadge(Canvas, 'Dealer  ' + Caption, TableWidth div 2, Place.Y + Images.Height + Scaled(16), 100,
    TotalBadge);
end;

procedure TBlackjackView.PaintChips(var Canvas: TCanvas; CentreX, Top: LongInt; Amount: Int64);
var
  Kind, Count, Drawn: LongInt;
  Size, Y: LongInt;
  Box: TRectangle;
begin
  Size := Scaled(26);
  Y := Top;
  Drawn := 0;
  for Kind := High(ChipValues) downto 0 do
  begin
    Count := Amount div ChipValues[Kind];
    Amount := Amount mod ChipValues[Kind];
    while (Count > 0) and (Drawn < 10) do
    begin
      Box := MakeRectangle(CentreX - Size div 2, Y, Size, Size div 2 + Scaled(4));
      FillSmoothEllipse(Canvas, OffsetRectangle(Box, 0, Scaled(2)), $60000000);
      FillSmoothEllipse(Canvas, Box, ChipColors[Kind]);
      DrawSmoothEllipseOutline(Canvas, InflateRectangle(Box, -Scaled(3)), Scaled(2), $C0FFFFFF);
      Dec(Y, Scaled(5));
      Dec(Count);
      Inc(Drawn);
    end;
  end;
end;

procedure TBlackjackView.PaintHands(var Canvas: TCanvas);
var
  Hand, Index, Shown: LongInt;
  Place, First, Last: TCardPlace;
  Player: TPlayerHand;
  Caption: string;
  Badge: TColor;
  Centre, Below: LongInt;
begin
  for Hand := 0 to FTable.HandCount - 1 do
  begin
    Player := FTable.Hands[Hand];
    Shown := FShownHands[Hand];
    if Shown = 0 then
      Continue;
    First := HandCardPlace(Hand, 0, Shown);
    Last := HandCardPlace(Hand, Shown - 1, Shown);
    Centre := (First.X + Last.X + Images.Width) div 2;
    if (FTable.Phase = PhasePlayer) and (Hand = FTable.Active) and (FTable.HandCount > 1) then
      DrawSmoothRoundedRectangleOutline(Canvas, MakeRectangle(First.X - Scaled(6), First.Y - Scaled(6),
        Last.X - First.X + Images.Width + Scaled(12), Images.Height + Scaled(12)), Scaled(10), Scaled(3),
        Theme.Accent);
    for Index := 0 to Shown - 1 do
    begin
      Place := HandCardPlace(Hand, Index, Shown);
      Images.DrawShadow(Canvas, Place.X, Place.Y);
      Images.DrawCard(Canvas, Place.X, Place.Y, Player.Cards[Index], True, Back);
    end;
    Caption := HandText(Player.Cards, Shown, Player.FromSplit);
    DrawTableBadge(Canvas, Caption, Centre, First.Y - Scaled(16), 100, TotalBadge);
    Below := First.Y + Images.Height + Scaled(10);
    PaintChips(Canvas, Centre - Scaled(46), Below + Scaled(14), Player.Bet);
    DrawTableText(Canvas, MoneyText(Player.Bet), MakeRectangle(Centre - Scaled(28), Below, Scaled(70), Scaled(24)),
      100, True);
    if (FTable.Phase = PhaseSettled) and not Busy then
    begin
      case Player.Outcome of
        OutcomeWin: Caption := 'Win  +' + MoneyText(Player.Payout - Player.Bet);
        OutcomeBlackjack: Caption := 'Blackjack!  +' + MoneyText(Player.Payout - Player.Bet);
        OutcomePush: Caption := 'Push';
        OutcomeBust: Caption := 'Bust  -' + MoneyText(Player.Bet);
      else
        Caption := 'Lose  -' + MoneyText(Player.Bet);
      end;
      if Player.Outcome in [OutcomeWin, OutcomeBlackjack] then
        Badge := WinBadge
      else if Player.Outcome = OutcomePush then
        Badge := PushBadge
      else
        Badge := LoseBadge;
      DrawTableBadge(Canvas, Caption, Centre, First.Y + Images.Height div 2, 120, Badge);
    end;
  end;
end;

procedure TBlackjackView.PaintTable(var Canvas: TCanvas);
var
  X, Y: Double;
  Place: TCardPlace;
begin
  Images.SetCardWidth(CardWidthFor);
  PaintRules(Canvas);
  PaintShoe(Canvas);
  if FTable = nil then
    Exit;
  if (FTable.Phase in [PhaseBetting, PhaseSettled]) and (FTable.HandCount = 0) then
  begin
    Place := HandCardPlace(0, 0, 2);
    PaintChips(Canvas, TableWidth div 2, Place.Y + Images.Height div 2, FPendingBet);
  end;
  PaintDealer(Canvas);
  PaintHands(Canvas);
  if FFlying then
  begin
    FlightPosition(FFlight, TimerClock, X, Y);
    Images.DrawShadow(Canvas, Round(X), Round(Y));
    Images.DrawCard(Canvas, Round(X), Round(Y), FFlightCard, FFlightFaceUp, Back);
  end;
end;

end.
