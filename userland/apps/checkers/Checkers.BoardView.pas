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
  The checkerboard: squares in cream and deep green in a dark frame,
  as large as the control allows, the pieces as rounded discs (black or
  red, lit from above, a gold crown on a king), the last move's squares
  tinted, the chosen piece ringed in the accent and the squares it may
  go to dotted.

  A move is made by clicking the piece, then the square it goes to (for
  a capture of several jumps, the last square, or each landing in turn),
  or by dragging the piece there. A click on a piece that cannot move
  rings the pieces that can (a capture is compulsory). The keyboard
  moves a cursor over the squares with the arrows; Space or Enter does
  what a click there would; Escape lets go of the chosen piece.

  A move played is shown gliding from square to square, the pieces it
  takes disappearing as it passes; OnMoveShown follows. The view can
  be turned so either side is at the bottom.
}
unit Checkers.BoardView;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Timers,
  Checkers.Rules,
  Checkers.Game;

type
  TMoveEvent = procedure(const Move: TCheckersMove) of object;
  TViewEvent = procedure(Sender: TObject) of object;

  TCheckersBoardView = class(TControl)
  private
    FGame: TCheckersGame;
    FBottomSide: TSide;
    FInputEnabled: Boolean;
    FShowDestinations: Boolean;
    FPrefix: array of Byte;
    FCursor: TSquare;
    FCursorShown: Boolean;
    FPressed: Boolean;
    FDragging: Boolean;
    FPressX, FPressY, FPointerX, FPointerY: LongInt;
    FLastMove: TCheckersMove;
    FHasLastMove: Boolean;
    FHint: TCheckersMove;
    FMarkUntil: QWord;
    FHintShown: Boolean;
    FMovablesShown: Boolean;
    FAnimating: Boolean;
    FAnimationBoard: TCheckersBoard;
    FAnimationMove: TCheckersMove;
    FAnimationStart: QWord;
    FTimer: TTimer;
    FOnMoveChosen: TMoveEvent;
    FOnMoveShown: TViewEvent;
    function SquareSize: LongInt;
    function BoardLeft: LongInt;
    function BoardTop: LongInt;
    function SquareBox(Square: TSquare): TRectangle;
    function SquareAtPoint(X, Y: LongInt; out Square: TSquare): Boolean;
    function Candidates: TMoveList;
    function NextSquares(out Squares: array of Byte): LongInt;
    procedure SquareChosen(Square: TSquare);
    procedure ClearSelection;
    procedure Tick(Sender: TTimer);
    procedure StartTicking;
    function AnimationPlace(Now: QWord; out X, Y: Double; out Hop: LongInt): Boolean;
    procedure PaintSquares(var Canvas: TCanvas);
    procedure PaintPieces(var Canvas: TCanvas);
    procedure PaintMarks(var Canvas: TCanvas);
    procedure SetBottomSide(Value: TSide);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerCaptureLost; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure ShowGame(Game: TCheckersGame);
    { Shows Move (already played) gliding from Before's position. }
    procedure AnimateMove(const Before: TCheckersBoard; const Move: TCheckersMove);
    procedure ShowHint(const Move: TCheckersMove);
    property BottomSide: TSide read FBottomSide write SetBottomSide;
    property InputEnabled: Boolean read FInputEnabled write FInputEnabled;
    property ShowDestinations: Boolean read FShowDestinations write FShowDestinations;
    property Animating: Boolean read FAnimating;
    property OnMoveChosen: TMoveEvent read FOnMoveChosen write FOnMoveChosen;
    property OnMoveShown: TViewEvent read FOnMoveShown write FOnMoveShown;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Paths,
  Drawing.SmoothShapes,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Cards.VectorPen;

const
  LightSquare: TColor = $FFEFE6D2;
  DarkSquare: TColor = $FF3E6F5D;
  FrameColor: TColor = $FF263A33;
  LastMoveTint: TColor = $50F4D35E;
  HintTint: TColor = $90F4D35E;
  BlackTop: TColor = $FF5A606B;
  BlackBottom: TColor = $FF16181D;
  BlackRim: TColor = $FF8A919E;
  RedTop: TColor = $FFF0705A;
  RedBottom: TColor = $FFA01E22;
  RedRim: TColor = $FFFFB2A3;
  CrownTop: TColor = $FFF7DC7A;
  CrownBottom: TColor = $FFC48F1C;
  CrownEdge: TColor = $FF5E400A;
  HopDuration = 170;
  MarkDuration = 1800;
  DragThreshold = 4;
  TickInterval = 16;

constructor TCheckersBoardView.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  StopsAtTab := True;
  FInputEnabled := True;
  FShowDestinations := True;
  FBottomSide := SideRed;
  FCursor := SquareAt(5, 0);
  FTimer := TTimer.Create(Self);
  FTimer.Interval := TickInterval;
  FTimer.OnTimer := @Tick;
  FTimer.Enabled := False;
end;

destructor TCheckersBoardView.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

procedure TCheckersBoardView.ShowGame(Game: TCheckersGame);
begin
  FGame := Game;
  FHasLastMove := False;
  FHintShown := False;
  FMovablesShown := False;
  FAnimating := False;
  ClearSelection;
  Invalidate;
end;

procedure TCheckersBoardView.SetBottomSide(Value: TSide);
begin
  FBottomSide := Value;
  Invalidate;
end;

{ --- Geometry -------------------------------------------------------------------------- }

function TCheckersBoardView.SquareSize: LongInt;
var
  Side: LongInt;
begin
  Side := RectangleWidth(PixelBounds);
  if RectangleHeight(PixelBounds) < Side then
    Side := RectangleHeight(PixelBounds);
  Result := (Side - 2 * Scaled(14)) div BoardSize;
  if Result < 8 then
    Result := 8;
end;

function TCheckersBoardView.BoardLeft: LongInt;
begin
  Result := (RectangleWidth(PixelBounds) - SquareSize * BoardSize) div 2;
end;

function TCheckersBoardView.BoardTop: LongInt;
begin
  Result := (RectangleHeight(PixelBounds) - SquareSize * BoardSize) div 2;
end;

{ Black starts at the top of the board's own rows; with Black at the
  bottom of the view the board is turned half round. }
function TCheckersBoardView.SquareBox(Square: TSquare): TRectangle;
var
  Row, Column: LongInt;
begin
  Row := RowOf(Square);
  Column := ColumnOf(Square);
  if FBottomSide = SideBlack then
  begin
    Row := BoardSize - 1 - Row;
    Column := BoardSize - 1 - Column;
  end;
  Result := MakeRectangle(BoardLeft + Column * SquareSize, BoardTop + Row * SquareSize, SquareSize, SquareSize);
end;

function TCheckersBoardView.SquareAtPoint(X, Y: LongInt; out Square: TSquare): Boolean;
var
  Row, Column: LongInt;
begin
  Square := 0;
  if (X < BoardLeft) or (Y < BoardTop) then
    Exit(False);
  Column := (X - BoardLeft) div SquareSize;
  Row := (Y - BoardTop) div SquareSize;
  if (Column >= BoardSize) or (Row >= BoardSize) then
    Exit(False);
  if FBottomSide = SideBlack then
  begin
    Row := BoardSize - 1 - Row;
    Column := BoardSize - 1 - Column;
  end;
  Square := SquareAt(Row, Column);
  Result := True;
end;

{ --- Choosing a move ------------------------------------------------------------------ }

{ The legal moves that begin with the squares chosen so far. }
function TCheckersBoardView.Candidates: TMoveList;
var
  All: TMoveList;
  Index, Step: LongInt;
  Matches: Boolean;
begin
  Result.Count := 0;
  if (FGame = nil) or (Length(FPrefix) = 0) then
    Exit;
  All := FGame.LegalMoves;
  for Index := 0 to All.Count - 1 do
  begin
    Matches := All.Moves[Index].PathLength > Length(FPrefix);
    Step := 0;
    while Matches and (Step < Length(FPrefix)) do
    begin
      Matches := All.Moves[Index].Path[Step] = FPrefix[Step];
      Inc(Step);
    end;
    if Matches then
    begin
      Result.Moves[Result.Count] := All.Moves[Index];
      Inc(Result.Count);
    end;
  end;
end;

{ Where the chosen piece may go next (its next landing, and the end of
  every move it has). }
function TCheckersBoardView.NextSquares(out Squares: array of Byte): LongInt;
var
  List: TMoveList;
  Index: LongInt;
  procedure AddSquare(Square: Byte);
  var
    Seen: LongInt;
  begin
    for Seen := 0 to Result - 1 do
      if Squares[Seen] = Square then
        Exit;
    if Result <= High(Squares) then
    begin
      Squares[Result] := Square;
      Inc(Result);
    end;
  end;
begin
  Result := 0;
  List := Candidates;
  for Index := 0 to List.Count - 1 do
  begin
    AddSquare(List.Moves[Index].Path[Length(FPrefix)]);
    AddSquare(MoveEnd(List.Moves[Index]));
  end;
end;

procedure TCheckersBoardView.ClearSelection;
begin
  FPrefix := nil;
  FDragging := False;
  FPressed := False;
end;

procedure TCheckersBoardView.SquareChosen(Square: TSquare);
var
  List, All: TMoveList;
  Index: LongInt;
begin
  if (FGame = nil) or not FInputEnabled or FAnimating then
    Exit;
  List := Candidates;
  { The end of a move: play it. }
  for Index := 0 to List.Count - 1 do
    if MoveEnd(List.Moves[Index]) = Square then
    begin
      ClearSelection;
      Invalidate;
      if Assigned(FOnMoveChosen) then
        FOnMoveChosen(List.Moves[Index]);
      Exit;
    end;
  { A landing on the way: go on from there. }
  for Index := 0 to List.Count - 1 do
    if List.Moves[Index].Path[Length(FPrefix)] = Square then
    begin
      SetLength(FPrefix, Length(FPrefix) + 1);
      FPrefix[High(FPrefix)] := Square;
      Invalidate;
      Exit;
    end;
  { A piece of one's own: choose it, or show which pieces can move. }
  FPrefix := nil;
  All := FGame.LegalMoves;
  for Index := 0 to All.Count - 1 do
    if MoveStart(All.Moves[Index]) = Square then
    begin
      SetLength(FPrefix, 1);
      FPrefix[0] := Square;
      Break;
    end;
  if (FPrefix = nil) and (FGame.Board.Squares[Square] <> PieceNone) and
     (SideOf(FGame.Board.Squares[Square]) = FGame.Board.ToMove) then
  begin
    FMovablesShown := True;
    FMarkUntil := TimerClock + MarkDuration;
    StartTicking;
  end;
  Invalidate;
end;

procedure TCheckersBoardView.ShowHint(const Move: TCheckersMove);
begin
  FHint := Move;
  FHintShown := True;
  FMarkUntil := TimerClock + MarkDuration;
  StartTicking;
  Invalidate;
end;

{ --- Animation -------------------------------------------------------------------------- }

procedure TCheckersBoardView.StartTicking;
begin
  if not FTimer.Enabled then
    FTimer.Start;
end;

procedure TCheckersBoardView.AnimateMove(const Before: TCheckersBoard; const Move: TCheckersMove);
begin
  FAnimationBoard := Before;
  FAnimationMove := Move;
  FAnimationStart := TimerClock;
  FAnimating := True;
  FLastMove := Move;
  FHasLastMove := True;
  FHintShown := False;
  ClearSelection;
  StartTicking;
  Invalidate;
end;

{ Where the moving piece is (pixels, its square's top left) and which
  hop it is on; True once it has arrived. }
function TCheckersBoardView.AnimationPlace(Now: QWord; out X, Y: Double; out Hop: LongInt): Boolean;
var
  Elapsed: QWord;
  Progress: Double;
  FromBox, ToBox: TRectangle;
begin
  Elapsed := Now - FAnimationStart;
  Hop := Elapsed div HopDuration;
  Result := Hop >= FAnimationMove.PathLength - 1;
  if Result then
  begin
    Hop := FAnimationMove.PathLength - 2;
    Progress := 1;
  end
  else
    Progress := (Elapsed mod HopDuration) / HopDuration;
  Progress := Progress * Progress * (3 - 2 * Progress);
  FromBox := SquareBox(FAnimationMove.Path[Hop]);
  ToBox := SquareBox(FAnimationMove.Path[Hop + 1]);
  X := FromBox.Left + (ToBox.Left - FromBox.Left) * Progress;
  Y := FromBox.Top + (ToBox.Top - FromBox.Top) * Progress;
end;

procedure TCheckersBoardView.Tick(Sender: TTimer);
var
  X, Y: Double;
  Hop: LongInt;
  Now: QWord;
begin
  Now := TimerClock;
  if FAnimating and AnimationPlace(Now, X, Y, Hop) then
  begin
    FAnimating := False;
    if Assigned(FOnMoveShown) then
      FOnMoveShown(Self);
  end;
  if (FHintShown or FMovablesShown) and (Now >= FMarkUntil) then
  begin
    FHintShown := False;
    FMovablesShown := False;
  end;
  if not FAnimating and not FHintShown and not FMovablesShown then
    FTimer.Stop;
  Invalidate;
end;

{ --- Painting --------------------------------------------------------------------------- }

procedure TCheckersBoardView.PaintSquares(var Canvas: TCanvas);
var
  Frame: TRectangle;
  Row, Column: LongInt;
  Square: TSquare;
  Box: TRectangle;
  Room: LongInt;
begin
  Room := Scaled(8);
  Frame := MakeRectangle(BoardLeft - Room, BoardTop - Room, SquareSize * BoardSize + 2 * Room,
    SquareSize * BoardSize + 2 * Room);
  FillSmoothRoundedRectangle(Canvas, Frame, Scaled(8), FrameColor);
  for Row := 0 to BoardSize - 1 do
    for Column := 0 to BoardSize - 1 do
    begin
      Square := SquareAt(Row, Column);
      Box := SquareBox(Square);
      if IsPlayable(Row, Column) then
        FillRectangle(Canvas, Box, DarkSquare)
      else
        FillRectangle(Canvas, Box, LightSquare);
    end;
  if FHasLastMove and not FAnimating then
  begin
    FillRectangle(Canvas, SquareBox(MoveStart(FLastMove)), LastMoveTint);
    FillRectangle(Canvas, SquareBox(MoveEnd(FLastMove)), LastMoveTint);
  end;
  if FHintShown then
  begin
    FillRectangle(Canvas, SquareBox(MoveStart(FHint)), HintTint);
    FillRectangle(Canvas, SquareBox(MoveEnd(FHint)), HintTint);
  end;
end;

procedure DrawPiece(const Canvas: TCanvas; Piece: TPiece; Left, Top, Size: Double);
var
  Disc: TPath;
  Crown: TPath;
  Inset, Radius, CentreX, CentreY: Double;
  TopColor, BottomColor, Rim: TColor;
begin
  if Piece = PieceNone then
    Exit;
  if SideOf(Piece) = SideBlack then
  begin
    TopColor := BlackTop;
    BottomColor := BlackBottom;
    Rim := BlackRim;
  end
  else
  begin
    TopColor := RedTop;
    BottomColor := RedBottom;
    Rim := RedRim;
  end;
  Inset := Size * 0.12;
  Radius := (Size - 2 * Inset) / 2;
  CentreX := Left + Size / 2;
  CentreY := Top + Size / 2;
  BeginPath(Disc);
  PathAddEllipse(Disc, CentreX + Size * 0.03, CentreY + Size * 0.05, Radius, Radius);
  FillPath(Canvas, Disc, PlaceTransform(0, 0, 1, False), $60000000);
  BeginPath(Disc);
  PathAddEllipse(Disc, CentreX, CentreY, Radius, Radius);
  FillPathGradient(Canvas, Disc, PlaceTransform(0, 0, 1, False), CentreY - Radius, CentreY + Radius, TopColor,
    BottomColor);
  BeginPath(Disc);
  PathAddEllipse(Disc, CentreX, CentreY, Radius * 0.72, Radius * 0.72);
  StrokePath(Canvas, Disc, PlaceTransform(0, 0, 1, False), Size * 0.035 + 0.5, WithAlpha(Rim, 170));
  if IsKing(Piece) then
  begin
    BeginPath(Crown);
    PathMoveTo(Crown, -0.42, 0.22);
    PathLineTo(Crown, -0.5, -0.24);
    PathLineTo(Crown, -0.22, 0.0);
    PathLineTo(Crown, 0, -0.36);
    PathLineTo(Crown, 0.22, 0.0);
    PathLineTo(Crown, 0.5, -0.24);
    PathLineTo(Crown, 0.42, 0.22);
    PathClose(Crown);
    FillPathGradient(Canvas, Crown, PlaceTransform(CentreX, CentreY, Radius * 1.05, False), CentreY - Radius * 0.4,
      CentreY + Radius * 0.25, CrownTop, CrownBottom);
    StrokePath(Canvas, Crown, PlaceTransform(CentreX, CentreY, Radius * 1.05, False), Size * 0.025 + 0.4,
      CrownEdge);
  end;
end;

procedure TCheckersBoardView.PaintPieces(var Canvas: TCanvas);
var
  Square: TSquare;
  Board: TCheckersBoard;
  Box: TRectangle;
  X, Y: Double;
  Hop, Index: LongInt;
  Moving: TPiece;
  Dragged: Boolean;
begin
  if FAnimating then
  begin
    Board := FAnimationBoard;
    AnimationPlace(TimerClock, X, Y, Hop);
    Moving := Board.Squares[MoveStart(FAnimationMove)];
    Board.Squares[MoveStart(FAnimationMove)] := PieceNone;
    { Pieces taken by the hops already made are gone. }
    for Index := 0 to Hop - 1 do
      if Index < FAnimationMove.CaptureCount then
        Board.Squares[FAnimationMove.Captured[Index]] := PieceNone;
  end
  else
    Board := FGame.Board;
  Dragged := FDragging and (Length(FPrefix) > 0);
  for Square := Low(TSquare) to High(TSquare) do
  begin
    if Board.Squares[Square] = PieceNone then
      Continue;
    if Dragged and (Square = FPrefix[0]) then
      Continue;
    Box := SquareBox(Square);
    DrawPiece(Canvas, Board.Squares[Square], Box.Left, Box.Top, SquareSize);
  end;
  if FAnimating then
    DrawPiece(Canvas, Moving, X, Y, SquareSize);
  if Dragged then
    DrawPiece(Canvas, FGame.Board.Squares[FPrefix[0]], FPointerX - SquareSize / 2, FPointerY - SquareSize / 2,
      SquareSize);
end;

procedure TCheckersBoardView.PaintMarks(var Canvas: TCanvas);
var
  Box: TRectangle;
  Squares: array[0..31] of Byte;
  Count, Index: LongInt;
  All: TMoveList;
  Dot: LongInt;
  Ring: TRectangle;
begin
  if FAnimating or (FGame = nil) then
    Exit;
  if Length(FPrefix) > 0 then
  begin
    Box := SquareBox(FPrefix[High(FPrefix)]);
    DrawSmoothEllipseOutline(Canvas, InflateRectangle(Box, -Scaled(2)), Scaled(3), Theme.Accent);
    if FShowDestinations then
    begin
      Count := NextSquares(Squares);
      for Index := 0 to Count - 1 do
      begin
        Box := SquareBox(Squares[Index]);
        Dot := SquareSize div 4;
        FillSmoothEllipse(Canvas, MakeRectangle(Box.Left + (SquareSize - Dot) div 2, Box.Top + (SquareSize - Dot) div 2,
          Dot, Dot), WithAlpha(Theme.Accent, 200));
      end;
    end;
  end;
  if FMovablesShown then
  begin
    All := FGame.LegalMoves;
    for Index := 0 to All.Count - 1 do
    begin
      Ring := InflateRectangle(SquareBox(MoveStart(All.Moves[Index])), -Scaled(2));
      DrawSmoothEllipseOutline(Canvas, Ring, Scaled(3), HintTint);
    end;
  end;
  if FCursorShown and Focused then
  begin
    Box := SquareBox(FCursor);
    DrawSmoothRoundedRectangleOutline(Canvas, InflateRectangle(Box, -1), Scaled(3), Scaled(2), $FFFFFFFF);
  end;
end;

procedure TCheckersBoardView.Paint(var Canvas: TCanvas);
begin
  if FGame = nil then
    Exit;
  PaintSquares(Canvas);
  PaintPieces(Canvas);
  PaintMarks(Canvas);
end;

{ --- Pointer and keys ---------------------------------------------------------------- }

procedure TCheckersBoardView.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Square: TSquare;
begin
  SetFocus;
  FCursorShown := False;
  if (Button <> ButtonLeft) or not SquareAtPoint(X, Y, Square) then
    Exit;
  FPressX := X;
  FPressY := Y;
  FPointerX := X;
  FPointerY := Y;
  SquareChosen(Square);
  FPressed := (Length(FPrefix) = 1) and (FPrefix[0] = Square);
end;

procedure TCheckersBoardView.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if not FPressed then
    Exit;
  FPointerX := X;
  FPointerY := Y;
  if not FDragging and ((Abs(X - FPressX) > Scaled(DragThreshold)) or (Abs(Y - FPressY) > Scaled(DragThreshold))) then
    FDragging := True;
  if FDragging then
    Invalidate;
end;

procedure TCheckersBoardView.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Square: TSquare;
  WasDragging: Boolean;
begin
  WasDragging := FDragging;
  FDragging := False;
  FPressed := False;
  if WasDragging and SquareAtPoint(X, Y, Square) and (Length(FPrefix) > 0) and (Square <> FPrefix[0]) then
    SquareChosen(Square);
  Invalidate;
end;

procedure TCheckersBoardView.PointerCaptureLost;
begin
  FDragging := False;
  FPressed := False;
  Invalidate;
end;

procedure TCheckersBoardView.FocusChanged;
begin
  Invalidate;
end;

function TCheckersBoardView.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Row, Column, Step: LongInt;
begin
  Result := False;
  if (Modifiers and (ModifierControl or ModifierAlt)) <> 0 then
    Exit;
  Row := RowOf(FCursor);
  Column := ColumnOf(FCursor);
  { The arrows go the way they point on the screen. }
  if FBottomSide = SideBlack then
    Step := -1
  else
    Step := 1;
  Result := True;
  if Code = KeyArrowUp then
    Dec(Row, Step)
  else if Code = KeyArrowDown then
    Inc(Row, Step)
  else if Code = KeyArrowLeft then
    Dec(Column, Step)
  else if Code = KeyArrowRight then
    Inc(Column, Step)
  else if (Code = KeySpace) or IsEnterKey(Code) then
  begin
    if FCursorShown then
      SquareChosen(FCursor);
  end
  else if Code = KeyEscape then
    ClearSelection
  else
    Result := False;
  if Result then
  begin
    if (Row >= 0) and (Row < BoardSize) and (Column >= 0) and (Column < BoardSize) then
      FCursor := SquareAt(Row, Column);
    FCursorShown := True;
    Invalidate;
  end;
end;

end.
