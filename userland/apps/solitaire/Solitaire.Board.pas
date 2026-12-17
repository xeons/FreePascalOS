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
  Solitaire's table: the piles drawn where Solitaire.Layout puts them,
  and play with the pointer and the keyboard.

  Pointer: a click on the stock draws (or turns the waste back); a card
  or run is dragged by its top card and dropped on the pile it overlaps
  most where it may go (anywhere else it goes back); a double click
  sends a top card to its foundation; the right button sends every card
  that can go to the foundations, one after another.

  Keyboard: the arrows move a cursor (an outline) from pile to pile, and
  up and down a column's face-up cards; Space or Enter on the stock
  draws, on a card picks it (and the cards on it) up, and on another
  pile puts what is held there; Escape puts it back; F sends the card
  under the cursor to its foundation.

  Cards sent to a foundation glide there. When every card is face up
  and the stock and waste are empty the rest go up by themselves (if
  AutoFinish is on). A won game ends with the cards thrown up from the
  foundations (Solitaire.Fountain) until a click or a key.
}
unit Solitaire.Board;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Cards.Deck,
  Cards.Geometry,
  Cards.Dragging,
  Cards.Table,
  Solitaire.Game,
  Solitaire.Layout,
  Solitaire.Fountain;

type
  TBoardEvent = procedure(Sender: TObject) of object;

  TSolitaireBoard = class(TCardTable)
  private
    FGame: TSolitaireGame;
    FLayout: TSolitaireLayout;
    FDrag: TCardDrag;
    FDragPile: TPileNumber;
    FDragIndex: LongInt;
    FCursorPile: TPileNumber;
    FCursorIndex: LongInt;
    FCursorShown: Boolean;
    FHeld: Boolean;
    FHeldPile: TPileNumber;
    FHeldIndex: LongInt;
    FHint: TSolitaireMove;
    FHintUntil: QWord;
    FFlying: Boolean;
    FFlight: TCardFlight;
    FFlightMove: TSolitaireMove;
    FFlightCard: TCard;
    FChaining: Boolean;
    FCelebrating: Boolean;
    FFountain: TFountain;
    FThrown: array[FirstFoundation..LastFoundation] of LongInt;
    FThrowTurn: LongInt;
    FAutoFinish: Boolean;
    FWonText: string;
    FOnChanged: TBoardEvent;
    FOnWon: TBoardEvent;
    procedure UpdateLayout;
    function Busy: Boolean;
    procedure GameChanged;
    procedure AfterMove;
    function PerformMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
    procedure PerformDraw;
    function FindFoundationMove(out Move: TSolitaireMove): Boolean;
    procedure FlyToFoundation(const Move: TSolitaireMove; Duration: LongWord);
    procedure ContinueChain;
    procedure DropDragged;
    procedure ClampCursor;
    procedure MoveCursorAcross(Step: LongInt);
    procedure MoveCursorDown(Step: LongInt);
    procedure ActivateCursor;
    procedure SendCursorCard;
    procedure StepCelebration(Now: QWord);
    procedure PaintPile(var Canvas: TCanvas; Pile: TPileNumber);
    procedure PaintMarks(var Canvas: TCanvas);
    procedure PaintMoving(var Canvas: TCanvas);
    function HiddenFrom(Pile: TPileNumber): LongInt;
  protected
    procedure PaintTable(var Canvas: TCanvas); override;
    procedure AnimationFrame(Now: QWord); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
    procedure PointerCaptureLost; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    { A new game was dealt (or the game changed): forget what was going on. }
    procedure Restart(Game: TSolitaireGame);
    procedure DrawFromStock;
    procedure ShowHint;
    { Sends every card that can go to the foundations, one at a time. }
    procedure AutoPlay;
    procedure UndoMove;
    procedure Celebrate(const Message: string);
    procedure StopCelebrating;
    property AutoFinish: Boolean read FAutoFinish write FAutoFinish;
    property Celebrating: Boolean read FCelebrating;
    { After every change to the game (score, moves, undo). }
    property OnChanged: TBoardEvent read FOnChanged write FOnChanged;
    { The last card reached its foundation. }
    property OnWon: TBoardEvent read FOnWon write FOnWon;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Timers,
  Cards.Random,
  Cards.Images,
  Solitaire.Hints,
  Solitaire.Output;

const
  MaximumCardWidth = 120;
  DragThreshold = 4;
  SendDuration = 200;
  FinishDuration = 110;
  HintDuration = 1600;
  HintColor = $FFFFD54A;

constructor TSolitaireBoard.Create(AParent: TControl);
begin
  inherited Create(AParent);
  ResetDrag(FDrag);
  FAutoFinish := True;
  FCursorPile := StockPile;
  FCursorIndex := -1;
end;

procedure TSolitaireBoard.Restart(Game: TSolitaireGame);
begin
  FGame := Game;
  ResetDrag(FDrag);
  FHeld := False;
  FFlying := False;
  FChaining := False;
  FHint.Kind := MoveNone;
  FCelebrating := False;
  FFountain.Cards := nil;
  FWonText := '';
  StopAnimation;
  ClampCursor;
  Invalidate;
end;

procedure TSolitaireBoard.UpdateLayout;
begin
  FLayout := SolitaireLayout(TableWidth, TableHeight, Scaled(MaximumCardWidth));
  Images.SetCardWidth(FLayout.CardWidth);
  FLayout.CardHeight := Images.Height;
end;

function TSolitaireBoard.Busy: Boolean;
begin
  Result := (FGame = nil) or FFlying or FCelebrating;
end;

procedure TSolitaireBoard.GameChanged;
begin
  Invalidate;
  if Assigned(FOnChanged) then
    FOnChanged(Self);
end;

{ After a move: the game may be won, or ready to finish by itself. }
procedure TSolitaireBoard.AfterMove;
var
  Move: TSolitaireMove;
begin
  GameChanged;
  if FGame.IsWon then
  begin
    FChaining := False;
    Say('won');
    if Assigned(FOnWon) then
      FOnWon(Self);
    Exit;
  end;
  if FChaining then
    ContinueChain
  else if FAutoFinish and FGame.CanAutoFinish and FindFoundationMove(Move) then
  begin
    Say('finishing');
    FChaining := True;
    FlyToFoundation(Move, FinishDuration);
  end;
end;

function TSolitaireBoard.PerformMove(Source: TPileNumber; Index: LongInt; Target: TPileNumber): Boolean;
begin
  Result := FGame.Move(Source, Index, Target);
  if not Result then
    Exit;
  Say(Format('move %d %d %d score %d', [Source, Index, Target, FGame.Score]));
  FHint.Kind := MoveNone;
  AfterMove;
end;

procedure TSolitaireBoard.PerformDraw;
begin
  if not FGame.Draw then
    Exit;
  Say(Format('draw stock %d waste %d', [FGame.CardCount(StockPile), FGame.CardCount(WastePile)]));
  FHint.Kind := MoveNone;
  AfterMove;
end;

{ The lowest card that can go to a foundation, so finishing goes up in
  order. }
function TSolitaireBoard.FindFoundationMove(out Move: TSolitaireMove): Boolean;
var
  Source: TPileNumber;
  Target: LongInt;
  BestRank: LongInt;
begin
  Result := False;
  BestRank := RankKing + 1;
  for Source := WastePile to LastTableau do
  begin
    if (PileKind(Source) = PileFoundation) or (FGame.CardCount(Source) = 0) then
      Continue;
    Target := FGame.FoundationFor(Source);
    if (Target <> NoPile) and (RankOf(FGame.TopCard(Source)) < BestRank) then
    begin
      BestRank := RankOf(FGame.TopCard(Source));
      Move := CardsMove(Source, FGame.CardCount(Source) - 1, Target);
      Result := True;
    end;
  end;
end;

procedure TSolitaireBoard.FlyToFoundation(const Move: TSolitaireMove; Duration: LongWord);
var
  From, Onto: TCardPlace;
begin
  UpdateLayout;
  From := CardPlace(FLayout, FGame, Move.Source, Move.Index);
  Onto := PileOrigin(FLayout, Move.Target);
  FFlightMove := Move;
  FFlightCard := FGame.TopCard(Move.Source);
  StartFlight(FFlight, From.X, From.Y, Onto.X, Onto.Y, TimerClock, Duration);
  FFlying := True;
  StartAnimation;
  Invalidate;
end;

procedure TSolitaireBoard.ContinueChain;
var
  Move: TSolitaireMove;
begin
  if FindFoundationMove(Move) then
    FlyToFoundation(Move, FinishDuration)
  else
    FChaining := False;
end;

procedure TSolitaireBoard.DrawFromStock;
begin
  if Busy then
    Exit;
  FHeld := False;
  PerformDraw;
end;

procedure TSolitaireBoard.ShowHint;
begin
  if Busy then
    Exit;
  if not FindHint(FGame, FHint) then
  begin
    FHint.Kind := MoveNone;
    Say('hint none');
    Exit;
  end;
  if FHint.Kind = MoveDraw then
    Say('hint draw')
  else
    Say(Format('hint %d %d %d', [FHint.Source, FHint.Index, FHint.Target]));
  FHintUntil := TimerClock + HintDuration;
  StartAnimation;
  Invalidate;
end;

procedure TSolitaireBoard.AutoPlay;
var
  Move: TSolitaireMove;
begin
  if Busy or not FindFoundationMove(Move) then
    Exit;
  FHeld := False;
  FChaining := True;
  FlyToFoundation(Move, FinishDuration);
end;

procedure TSolitaireBoard.UndoMove;
begin
  if Busy or not FGame.CanUndo then
    Exit;
  FGame.Undo;
  FHeld := False;
  FHint.Kind := MoveNone;
  ClampCursor;
  Say('undo score ' + IntToStr(FGame.Score));
  GameChanged;
end;

{ --- Celebration ---------------------------------------------------------------------------- }

procedure TSolitaireBoard.Celebrate(const Message: string);
var
  Pile: TPileNumber;
begin
  UpdateLayout;
  FWonText := Message;
  FCelebrating := True;
  for Pile := FirstFoundation to LastFoundation do
    FThrown[Pile] := 0;
  FThrowTurn := 0;
  StartFountain(FFountain, TableWidth, TableHeight, FLayout.CardWidth, TimerClock, ClockSeed);
  StartAnimation;
  Invalidate;
end;

procedure TSolitaireBoard.StopCelebrating;
begin
  if not FCelebrating then
    Exit;
  FCelebrating := False;
  FFountain.Cards := nil;
  Invalidate;
end;

procedure TSolitaireBoard.StepCelebration(Now: QWord);
var
  Pile: TPileNumber;
  Left: LongInt;
  Place: TCardPlace;
  Tries: LongInt;
begin
  StepFountain(FFountain, Now);
  if Now >= FFountain.NextThrow then
  begin
    FFountain.NextThrow := Now + ThrowInterval;
    for Tries := 0 to 3 do
    begin
      Pile := FirstFoundation + (FThrowTurn + Tries) mod 4;
      Left := FGame.CardCount(Pile) - FThrown[Pile];
      if Left > 0 then
      begin
        Place := PileOrigin(FLayout, Pile);
        ThrowCard(FFountain, FGame.Pile(Pile).Cards[Left - 1], Place.X, Place.Y);
        Inc(FThrown[Pile]);
        FThrowTurn := (FThrowTurn + Tries + 1) mod 4;
        Break;
      end;
    end;
  end;
end;

{ --- Animation ----------------------------------------------------------------------------- }

procedure TSolitaireBoard.AnimationFrame(Now: QWord);
var
  X, Y: Double;
begin
  if FFlying and FlightPosition(FFlight, Now, X, Y) then
  begin
    FFlying := False;
    PerformMove(FFlightMove.Source, FFlightMove.Index, FFlightMove.Target);
  end;
  if FCelebrating then
    StepCelebration(Now);
  if (FHint.Kind <> MoveNone) and (Now >= FHintUntil) then
    FHint.Kind := MoveNone;
  if not FFlying and not FCelebrating and (FHint.Kind = MoveNone) then
    StopAnimation;
  Invalidate;
end;

{ --- Pointer ------------------------------------------------------------------------------- }

procedure TSolitaireBoard.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Pile: TPileNumber;
  Index: LongInt;
  Place: TCardPlace;
begin
  SetFocus;
  FCursorShown := False;
  if FCelebrating then
  begin
    StopCelebrating;
    Exit;
  end;
  if Busy then
    Exit;
  UpdateLayout;
  if Button = ButtonRight then
  begin
    AutoPlay;
    Exit;
  end;
  if (Button <> ButtonLeft) or not HitTest(FLayout, FGame, X, Y, Pile, Index) then
    Exit;
  FHeld := False;
  if Pile = StockPile then
  begin
    PerformDraw;
    Exit;
  end;
  if (Index >= 0) and FGame.CanPickUp(Pile, Index) then
  begin
    Place := CardPlace(FLayout, FGame, Pile, Index);
    PressDrag(FDrag, X, Y, Place.X, Place.Y);
    FDragPile := Pile;
    FDragIndex := Index;
  end;
end;

procedure TSolitaireBoard.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if FDrag.State = DragIdle then
    Exit;
  MoveDrag(FDrag, X, Y, Scaled(DragThreshold));
  if FDrag.State = DragMoving then
    Invalidate;
end;

procedure TSolitaireBoard.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if FDrag.State = DragMoving then
    DropDragged;
  ResetDrag(FDrag);
  Invalidate;
end;

procedure TSolitaireBoard.PointerCaptureLost;
begin
  ResetDrag(FDrag);
  Invalidate;
end;

{ The pile the dragged cards overlap most where they may go. }
procedure TSolitaireBoard.DropDragged;
var
  Dragged: TCardRectangle;
  Target, Best: TPileNumber;
  Overlap, BestOverlap: Int64;
begin
  UpdateLayout;
  Dragged := CardRectangle(DraggedLeft(FDrag), DraggedTop(FDrag), FLayout.CardWidth, FLayout.CardHeight);
  BestOverlap := 0;
  Best := StockPile;
  for Target := FirstFoundation to LastTableau do
  begin
    if not FGame.CanMove(FDragPile, FDragIndex, Target) then
      Continue;
    Overlap := OverlapArea(Dragged, PileArea(FLayout, FGame, Target));
    if Overlap > BestOverlap then
    begin
      BestOverlap := Overlap;
      Best := Target;
    end;
  end;
  ResetDrag(FDrag);
  if BestOverlap > 0 then
    PerformMove(FDragPile, FDragIndex, Best);
end;

procedure TSolitaireBoard.DoubleClick(X, Y: LongInt; Button: LongWord);
var
  Pile: TPileNumber;
  Index: LongInt;
  Target: LongInt;
begin
  ResetDrag(FDrag);
  if Busy or (Button <> ButtonLeft) then
    Exit;
  UpdateLayout;
  if not HitTest(FLayout, FGame, X, Y, Pile, Index) or (Index < 0) or (Index <> FGame.CardCount(Pile) - 1) or
     (PileKind(Pile) in [PileStock, PileFoundation]) then
    Exit;
  Target := FGame.FoundationFor(Pile);
  if Target <> NoPile then
    FlyToFoundation(CardsMove(Pile, Index, Target), SendDuration);
end;

{ --- Keyboard ------------------------------------------------------------------------------ }

procedure TSolitaireBoard.ClampCursor;
var
  Count: LongInt;
begin
  if FGame = nil then
    Exit;
  Count := FGame.CardCount(FCursorPile);
  if PileKind(FCursorPile) = PileTableau then
  begin
    if (FCursorIndex < FGame.Pile(FCursorPile).FaceDown) or (FCursorIndex >= Count) then
      FCursorIndex := Count - 1;
  end
  else
    FCursorIndex := Count - 1;
end;

{ Left and right: along the row the cursor is in. }
procedure TSolitaireBoard.MoveCursorAcross(Step: LongInt);
const
  TopRow: array[0..5] of TPileNumber = (StockPile, WastePile, FirstFoundation, FirstFoundation + 1,
    FirstFoundation + 2, LastFoundation);
var
  Position: LongInt;
begin
  if PileKind(FCursorPile) = PileTableau then
  begin
    Position := FCursorPile - FirstTableau + Step;
    if (Position >= 0) and (Position < TableauColumns) then
      FCursorPile := FirstTableau + Position;
    FCursorIndex := FGame.CardCount(FCursorPile) - 1;
    Exit;
  end;
  for Position := 0 to High(TopRow) do
    if TopRow[Position] = FCursorPile then
    begin
      if (Position + Step >= 0) and (Position + Step <= High(TopRow)) then
        FCursorPile := TopRow[Position + Step];
      Break;
    end;
  ClampCursor;
end;

{ Up and down: through a column's face-up cards, and between the rows. }
procedure TSolitaireBoard.MoveCursorDown(Step: LongInt);
var
  Column: LongInt;
begin
  if PileKind(FCursorPile) = PileTableau then
  begin
    Column := FCursorPile - FirstTableau;
    if (Step < 0) and (FCursorIndex > FGame.Pile(FCursorPile).FaceDown) then
      Dec(FCursorIndex)
    else if (Step > 0) and (FCursorIndex < FGame.CardCount(FCursorPile) - 1) then
      Inc(FCursorIndex)
    else if Step < 0 then
    begin
      case Column of
        0: FCursorPile := StockPile;
        1, 2: FCursorPile := WastePile;
      else
        FCursorPile := FirstFoundation + Column - 3;
      end;
      ClampCursor;
    end;
    Exit;
  end;
  if Step > 0 then
  begin
    case FCursorPile of
      StockPile: Column := 0;
      WastePile: Column := 1;
    else
      Column := FCursorPile - FirstFoundation + 3;
    end;
    FCursorPile := FirstTableau + Column;
    FCursorIndex := FGame.CardCount(FCursorPile) - 1;
  end;
end;

procedure TSolitaireBoard.ActivateCursor;
begin
  if FHeld then
  begin
    if FCursorPile = FHeldPile then
      FHeld := False
    else if FGame.CanMove(FHeldPile, FHeldIndex, FCursorPile) then
    begin
      FHeld := False;
      PerformMove(FHeldPile, FHeldIndex, FCursorPile);
      ClampCursor;
    end;
    Exit;
  end;
  if FCursorPile = StockPile then
    PerformDraw
  else if (FCursorIndex >= 0) and FGame.CanPickUp(FCursorPile, FCursorIndex) then
  begin
    FHeld := True;
    FHeldPile := FCursorPile;
    FHeldIndex := FCursorIndex;
  end;
end;

procedure TSolitaireBoard.SendCursorCard;
var
  Target: LongInt;
begin
  if (FCursorIndex < 0) or (FCursorIndex <> FGame.CardCount(FCursorPile) - 1) or
     (PileKind(FCursorPile) in [PileStock, PileFoundation]) then
    Exit;
  Target := FGame.FoundationFor(FCursorPile);
  if Target <> NoPile then
  begin
    FHeld := False;
    UpdateLayout;
    FlyToFoundation(CardsMove(FCursorPile, FCursorIndex, Target), SendDuration);
  end;
end;

function TSolitaireBoard.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := False;
  if (Modifiers and (ModifierControl or ModifierAlt)) <> 0 then
    Exit;
  if FCelebrating and ((Code = KeyEscape) or (Code = KeySpace) or IsEnterKey(Code)) then
  begin
    StopCelebrating;
    Exit(True);
  end;
  if Busy then
    Exit;
  Result := True;
  if not FCursorShown then
  begin
    FCursorShown := True;
    ClampCursor;
    if (Code = KeyArrowLeft) or (Code = KeyArrowRight) or (Code = KeyArrowUp) or (Code = KeyArrowDown) then
    begin
      Invalidate;
      Exit;
    end;
  end;
  if Code = KeyArrowLeft then
    MoveCursorAcross(-1)
  else if Code = KeyArrowRight then
    MoveCursorAcross(1)
  else if Code = KeyArrowUp then
    MoveCursorDown(-1)
  else if Code = KeyArrowDown then
    MoveCursorDown(1)
  else if (Code = KeySpace) or IsEnterKey(Code) then
    ActivateCursor
  else if (Code = KeyEscape) and FHeld then
    FHeld := False
  else if Code = KeyF then
    SendCursorCard
  else
    Result := False;
  Invalidate;
end;

{ --- Painting ------------------------------------------------------------------------------ }

{ The first card of Pile not drawn in its place (being dragged or
  flying), or its count. }
function TSolitaireBoard.HiddenFrom(Pile: TPileNumber): LongInt;
begin
  Result := FGame.CardCount(Pile);
  if (FDrag.State = DragMoving) and (FDragPile = Pile) then
    Result := FDragIndex;
  if FFlying and (FFlightMove.Source = Pile) then
    Result := FFlightMove.Index;
  if FCelebrating and (PileKind(Pile) = PileFoundation) then
    Result := FGame.CardCount(Pile) - FThrown[Pile];
end;

procedure TSolitaireBoard.PaintPile(var Canvas: TCanvas; Pile: TPileNumber);
var
  Origin, Place: TCardPlace;
  Shown, Index, First, Layer: LongInt;
  Slot: TCardSlot;
begin
  Origin := PileOrigin(FLayout, Pile);
  case PileKind(Pile) of
    PileStock:
      if FGame.CanDraw then
        Slot := SlotRedeal
      else
        Slot := SlotNoRedeal;
    PileFoundation: Slot := SlotFoundation;
  else
    Slot := SlotPlain;
  end;
  Shown := HiddenFrom(Pile);
  if Shown = 0 then
  begin
    Images.DrawSlot(Canvas, Origin.X, Origin.Y, Slot);
    Exit;
  end;
  case PileKind(Pile) of
    PileStock:
      { A stack: an edge for every ten cards under the top one. }
      for Layer := (Shown - 1) div 10 downto 0 do
        Images.DrawCard(Canvas, Origin.X + Layer * 2, Origin.Y + Layer * 2, 0, False, Back);
    PileFoundation:
      Images.DrawCard(Canvas, Origin.X, Origin.Y, FGame.Pile(Pile).Cards[Shown - 1], True, Back);
    PileWaste:
      begin
        First := FirstSpreadWasteCard(FGame);
        if First > Shown - 1 then
          First := Shown - 1;
        for Index := First to Shown - 1 do
        begin
          Place := CardPlace(FLayout, FGame, Pile, Index);
          Images.DrawCard(Canvas, Place.X, Place.Y, FGame.Pile(Pile).Cards[Index], True, Back);
        end;
      end;
  else
    for Index := 0 to Shown - 1 do
    begin
      Place := CardPlace(FLayout, FGame, Pile, Index);
      Images.DrawCard(Canvas, Place.X, Place.Y, FGame.Pile(Pile).Cards[Index], FGame.IsFaceUp(Pile, Index), Back);
    end;
  end;
end;

procedure TSolitaireBoard.PaintMarks(var Canvas: TCanvas);
var
  Place: TCardPlace;
  Thickness: LongInt;
begin
  Thickness := Scaled(3);
  if FHint.Kind = MoveDraw then
  begin
    Place := PileOrigin(FLayout, StockPile);
    Images.DrawMark(Canvas, Place.X, Place.Y, HintColor, Thickness);
  end
  else if FHint.Kind = MoveCards then
  begin
    Place := CardPlace(FLayout, FGame, FHint.Source, FHint.Index);
    Images.DrawMark(Canvas, Place.X, Place.Y, HintColor, Thickness);
    if FGame.CardCount(FHint.Target) > 0 then
      Place := CardPlace(FLayout, FGame, FHint.Target, FGame.CardCount(FHint.Target) - 1)
    else
      Place := PileOrigin(FLayout, FHint.Target);
    Images.DrawMark(Canvas, Place.X, Place.Y, HintColor, Thickness);
  end;
  if FHeld then
  begin
    Place := CardPlace(FLayout, FGame, FHeldPile, FHeldIndex);
    Images.DrawMark(Canvas, Place.X, Place.Y, Theme.Accent, Thickness);
  end;
  if FCursorShown and Focused then
  begin
    if FCursorIndex >= 0 then
      Place := CardPlace(FLayout, FGame, FCursorPile, FCursorIndex)
    else
      Place := PileOrigin(FLayout, FCursorPile);
    Images.DrawMark(Canvas, Place.X, Place.Y, $FFFFFFFF, Scaled(2));
  end;
end;

procedure TSolitaireBoard.PaintMoving(var Canvas: TCanvas);
var
  Index: LongInt;
  Left, Top: LongInt;
  Place, Origin: TCardPlace;
  X, Y: Double;
begin
  if FDrag.State = DragMoving then
  begin
    Left := DraggedLeft(FDrag);
    Top := DraggedTop(FDrag);
    Origin := CardPlace(FLayout, FGame, FDragPile, FDragIndex);
    for Index := FDragIndex to FGame.CardCount(FDragPile) - 1 do
    begin
      Place := CardPlace(FLayout, FGame, FDragPile, Index);
      Images.DrawShadow(Canvas, Left + Place.X - Origin.X, Top + Place.Y - Origin.Y);
      Images.DrawCard(Canvas, Left + Place.X - Origin.X, Top + Place.Y - Origin.Y,
        FGame.Pile(FDragPile).Cards[Index], True, Back);
    end;
  end;
  if FFlying then
  begin
    FlightPosition(FFlight, TimerClock, X, Y);
    Images.DrawShadow(Canvas, Round(X), Round(Y));
    Images.DrawCard(Canvas, Round(X), Round(Y), FFlightCard, True, Back);
  end;
  if FCelebrating then
    for Index := 0 to High(FFountain.Cards) do
      Images.DrawCard(Canvas, Round(FFountain.Cards[Index].X), Round(FFountain.Cards[Index].Y),
        FFountain.Cards[Index].Card, True, Back);
end;

procedure TSolitaireBoard.PaintTable(var Canvas: TCanvas);
var
  Pile: TPileNumber;
begin
  if FGame = nil then
    Exit;
  UpdateLayout;
  for Pile := Low(TPileNumber) to High(TPileNumber) do
    PaintPile(Canvas, Pile);
  PaintMarks(Canvas);
  PaintMoving(Canvas);
  if FWonText <> '' then
    DrawTableBadge(Canvas, FWonText, TableWidth div 2, TableHeight - Scaled(40), 140, $C0103020);
end;

end.
