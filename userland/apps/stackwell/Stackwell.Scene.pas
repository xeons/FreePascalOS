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
  Painting a game of Stackwell: the well in the middle with the held
  piece's box on its left above the figures (score, level, rows, best)
  and the next pieces on its right, over a dusky backdrop.

  The cell's size follows the space there is (the well is 20 cells
  high and the whole about 24 wide). What does not move - the backdrop,
  the boxes, the well's ground and grid, the labels - is drawn once for
  a size into a picture of its own and copied each frame; the tiles come
  from the tile cache (Stackwell.Tiles). Over the game come the rows
  being cleared (flashing white, then shrinking away), the falling
  piece's landing place (an outline), a banner for a moment ("Level 4",
  "Four rows!"), and the cards for a game not started, paused or over.
}
unit Stackwell.Scene;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Drawing.Surfaces,
  Font.Faces,
  Stackwell.Pieces,
  Stackwell.Well,
  Stackwell.Game,
  Stackwell.Tiles;

type
  TSceneCard = (CardNone, CardWelcome, CardPaused, CardOver);

  TSceneLayout = record
    Cell: LongInt;
    Well: TRectangle;
    HoldBox: TRectangle;
    FiguresBox: TRectangle;
    NextBox: TRectangle;
  end;

  TStackwellScene = class
  private
    FTiles: TTileCache;
    FBackdrop: TSurface;
    FHasBackdrop: Boolean;
    FWidth: LongInt;
    FHeight: LongInt;
    FLayout: TSceneLayout;
    FBanner: string;
    FBannerSeconds: Double;
    FShowGhost: Boolean;
    procedure Prepare(Width, Height: LongInt);
    procedure PaintBackdrop(const Canvas: TCanvas);
    procedure PaintWell(const Canvas: TCanvas; Game: TStackwellGame);
    procedure PaintPiece(const Canvas: TCanvas; Game: TStackwellGame);
    procedure PaintClearing(const Canvas: TCanvas; Game: TStackwellGame);
    procedure PaintSidePieces(const Canvas: TCanvas; Game: TStackwellGame);
    procedure PaintFigures(const Canvas: TCanvas; Game: TStackwellGame; Best: Int64);
    procedure PaintBanner(const Canvas: TCanvas);
    procedure PaintCard(const Canvas: TCanvas; Card: TSceneCard; Game: TStackwellGame);
    procedure PaintSmallPiece(const Canvas: TCanvas; Kind: TPieceKind; const Box: TRectangle; Cell: LongInt;
      Dimmed: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    { The whole scene, Width x Height pixels; Game nil before the first. }
    procedure Paint(const Canvas: TCanvas; Width, Height: LongInt; Game: TStackwellGame; Card: TSceneCard;
      Best: Int64);
    { A word shown over the well for a moment. }
    procedure ShowBanner(const Text: string);
    { Time passing for the banner. }
    procedure Advance(Seconds: Double);
    { The backdrop drawn again at the next paint (the theme or scale
      changed). }
    procedure Invalidate;
    property ShowGhost: Boolean read FShowGhost write FShowGhost;
  end;

implementation

uses
  SysUtils,
  Drawing.SmoothRoundedRectangles,
  Controls.Text,
  Arcade.Faces;

const
  BannerSeconds = 1.4;
  SideCells = 5;

function ComputeLayout(Width, Height: LongInt): TSceneLayout;
var
  ByHeight: LongInt;
  ByWidth: LongInt;
  Left: LongInt;
  Top: LongInt;
  Side: LongInt;
  Gap: LongInt;
begin
  ByHeight := Height div (VisibleRows + 2);
  ByWidth := Width div (WellColumns + 2 * SideCells + 4);
  Result.Cell := ByHeight;
  if ByWidth < Result.Cell then
    Result.Cell := ByWidth;
  if Result.Cell < 4 then
    Result.Cell := 4;
  Left := (Width - WellColumns * Result.Cell) div 2;
  Top := (Height - VisibleRows * Result.Cell) div 2;
  Result.Well := MakeRectangle(Left, Top, WellColumns * Result.Cell, VisibleRows * Result.Cell);
  Side := SideCells * Result.Cell;
  Gap := Result.Cell;
  Result.HoldBox := MakeRectangle(Left - Gap - Side, Top, Side, 4 * Result.Cell);
  Result.FiguresBox := MakeRectangle(Left - Gap - Side, Top + 5 * Result.Cell, Side, 11 * Result.Cell);
  Result.NextBox := MakeRectangle(Result.Well.Right + Gap, Top, Side, 13 * Result.Cell);
end;

constructor TStackwellScene.Create;
begin
  inherited Create;
  FTiles := TTileCache.Create;
  FShowGhost := True;
end;

destructor TStackwellScene.Destroy;
begin
  if FHasBackdrop then
    FreeSurface(FBackdrop);
  FTiles.Free;
  inherited Destroy;
end;

procedure TStackwellScene.Invalidate;
begin
  if FHasBackdrop then
    FreeSurface(FBackdrop);
  FHasBackdrop := False;
  FWidth := 0;
end;

procedure TStackwellScene.ShowBanner(const Text: string);
begin
  FBanner := Text;
  FBannerSeconds := BannerSeconds;
end;

procedure TStackwellScene.Advance(Seconds: Double);
begin
  if FBannerSeconds > 0 then
    FBannerSeconds := FBannerSeconds - Seconds;
end;

procedure PaintBoxFrame(const Canvas: TCanvas; const Box: TRectangle; const Caption: string; Cell: LongInt);
begin
  FillSmoothRoundedRectangle(Canvas, Box, Cell * 0.4, PanelGround);
  DrawSmoothRoundedRectangleOutline(Canvas, Box, Cell * 0.4, 1, PanelEdge);
  if Caption <> '' then
    DrawTextInBox(Canvas, FaceOfHeight(Cell * 6 div 10, True), Caption, MakeRectangle(Box.Left, Box.Top + Cell div 5,
      RectangleWidth(Box), Cell * 3 div 4), AlignTextCenter, LabelColor);
end;

procedure TStackwellScene.PaintBackdrop(const Canvas: TCanvas);
var
  Row: LongInt;
  Column: LongInt;
  Cell: LongInt;
  Frame: TRectangle;
  Glow: LongInt;
begin
  Cell := FLayout.Cell;
  FillVerticalGradient(Canvas, MakeRectangle(0, 0, FWidth, FHeight), BackdropTop, BackdropBottom);
  { A soft glow round the well, ring by ring. }
  for Glow := 6 downto 1 do
  begin
    Frame := InflateRectangle(FLayout.Well, Glow * Cell div 6);
    FillSmoothRoundedRectangle(Canvas, Frame, Cell * 0.5 + Glow, WithAlpha($FF6C7BFF, 6));
  end;
  Frame := InflateRectangle(FLayout.Well, 3);
  FillSmoothRoundedRectangle(Canvas, Frame, 6, $FF3A4266);
  FillRectangle(Canvas, FLayout.Well, WellGround);
  for Row := 1 to VisibleRows - 1 do
    DrawHorizontalLine(Canvas, FLayout.Well.Left, FLayout.Well.Right, FLayout.Well.Top + Row * Cell, WellGridColor);
  for Column := 1 to WellColumns - 1 do
    DrawVerticalLine(Canvas, FLayout.Well.Left + Column * Cell, FLayout.Well.Top, FLayout.Well.Bottom, WellGridColor);
  PaintBoxFrame(Canvas, FLayout.HoldBox, 'HOLD', Cell);
  PaintBoxFrame(Canvas, FLayout.FiguresBox, '', Cell);
  PaintBoxFrame(Canvas, FLayout.NextBox, 'NEXT', Cell);
end;

procedure TStackwellScene.Prepare(Width, Height: LongInt);
var
  Canvas: TCanvas;
begin
  if FHasBackdrop and (Width = FWidth) and (Height = FHeight) then
    Exit;
  if FHasBackdrop then
    FreeSurface(FBackdrop);
  FWidth := Width;
  FHeight := Height;
  FLayout := ComputeLayout(Width, Height);
  FTiles.Prepare(FLayout.Cell);
  FHasBackdrop := CreateSurface(FBackdrop, Width, Height, BackdropBottom);
  if FHasBackdrop then
  begin
    BeginCanvas(Canvas, FBackdrop);
    PaintBackdrop(Canvas);
  end;
end;

{ The well's cell at Column, Row (rows of the whole well, hidden ones
  included) to the canvas. }
function CellLeft(const Layout: TSceneLayout; Column: LongInt): LongInt;
begin
  Result := Layout.Well.Left + Column * Layout.Cell;
end;

function CellTop(const Layout: TSceneLayout; Row: LongInt): LongInt;
begin
  Result := Layout.Well.Top + (Row - HiddenRows) * Layout.Cell;
end;

procedure TStackwellScene.PaintWell(const Canvas: TCanvas; Game: TStackwellGame);
var
  Row: LongInt;
  Column: LongInt;
  Value: Byte;
  Well: TWell;
begin
  Well := Game.Well;
  for Row := HiddenRows to WellRows - 1 do
    for Column := 0 to WellColumns - 1 do
    begin
      Value := Well.Cells[Row][Column];
      if Value <> 0 then
        FTiles.DrawTile(Canvas, TPieceKind(Value - 1), CellLeft(FLayout, Column), CellTop(FLayout, Row));
    end;
end;

procedure TStackwellScene.PaintPiece(const Canvas: TCanvas; Game: TStackwellGame);
var
  Cells: TPieceCells;
  Piece: TFallingPiece;
  Index: LongInt;
  Row: LongInt;
  Ghost: LongInt;
begin
  if Game.Phase <> PhaseFalling then
    Exit;
  Piece := Game.Piece;
  Cells := PieceCells(Piece.Kind, Piece.Turn);
  Ghost := Game.GhostRow;
  if FShowGhost and (Ghost <> Piece.Row) then
    for Index := 0 to 3 do
    begin
      Row := Ghost + Cells[Index].Y;
      if Row >= HiddenRows then
        PaintGhostTile(Canvas, Piece.Kind, CellLeft(FLayout, Piece.Column + Cells[Index].X), CellTop(FLayout, Row),
          FLayout.Cell);
    end;
  for Index := 0 to 3 do
  begin
    Row := Piece.Row + Cells[Index].Y;
    if Row >= HiddenRows then
      FTiles.DrawTile(Canvas, Piece.Kind, CellLeft(FLayout, Piece.Column + Cells[Index].X), CellTop(FLayout, Row));
  end;
end;

procedure TStackwellScene.PaintClearing(const Canvas: TCanvas; Game: TStackwellGame);
var
  Rows: TRowList;
  Index: LongInt;
  Progress: Double;
  Band: TRectangle;
  Shrink: LongInt;
  Flash: Byte;
begin
  if Game.Phase <> PhaseClearing then
    Exit;
  Rows := Game.Clearing;
  Progress := Game.ClearingProgress;
  for Index := 0 to Rows.Count - 1 do
  begin
    Band := MakeRectangle(FLayout.Well.Left, CellTop(FLayout, Rows.Rows[Index]), RectangleWidth(FLayout.Well),
      FLayout.Cell);
    if Progress < 0.4 then
    begin
      Flash := Round(230 * (1 - Progress / 0.4 * 0.5));
      FillRectangle(Canvas, Band, WithAlpha($FFFFFFFF, Flash));
    end
    else
    begin
      { The row closing in from both ends to a line, then gone. }
      FillRectangle(Canvas, Band, WellGround);
      Shrink := Round(RectangleWidth(Band) / 2 * (Progress - 0.4) / 0.6);
      Band := MakeRectangle(Band.Left + Shrink, Band.Top + FLayout.Cell * 3 div 8, RectangleWidth(Band) - 2 * Shrink,
        FLayout.Cell div 4 + 1);
      FillSmoothRoundedRectangle(Canvas, Band, FLayout.Cell / 8, WithAlpha(AccentColor, Round(255 * (1 - Progress) +
        60)));
    end;
  end;
end;

procedure TStackwellScene.PaintSmallPiece(const Canvas: TCanvas; Kind: TPieceKind; const Box: TRectangle;
  Cell: LongInt; Dimmed: Boolean);
var
  Cells: TPieceCells;
  Index: LongInt;
  MinX, MaxX, MinY, MaxY: LongInt;
  Left: LongInt;
  Top: LongInt;
  Opacity: Byte;
begin
  Cells := PieceCells(Kind, 0);
  MinX := 4; MaxX := 0; MinY := 4; MaxY := 0;
  for Index := 0 to 3 do
  begin
    if Cells[Index].X < MinX then MinX := Cells[Index].X;
    if Cells[Index].X > MaxX then MaxX := Cells[Index].X;
    if Cells[Index].Y < MinY then MinY := Cells[Index].Y;
    if Cells[Index].Y > MaxY then MaxY := Cells[Index].Y;
  end;
  Left := Box.Left + (RectangleWidth(Box) - (MaxX - MinX + 1) * Cell) div 2;
  Top := Box.Top + (RectangleHeight(Box) - (MaxY - MinY + 1) * Cell) div 2;
  Opacity := 255;
  if Dimmed then
    Opacity := 90;
  for Index := 0 to 3 do
    PaintTile(Canvas, Kind, Left + (Cells[Index].X - MinX) * Cell, Top + (Cells[Index].Y - MinY) * Cell, Cell, Opacity);
end;

procedure TStackwellScene.PaintSidePieces(const Canvas: TCanvas; Game: TStackwellGame);
var
  Cell: LongInt;
  Slot: TRectangle;
  Index: LongInt;
  Small: LongInt;
begin
  Cell := FLayout.Cell;
  Slot := MakeRectangle(FLayout.HoldBox.Left, FLayout.HoldBox.Top + Cell, RectangleWidth(FLayout.HoldBox), 3 * Cell);
  if Game.HasHeld then
    PaintSmallPiece(Canvas, Game.Held, Slot, Cell * 4 div 5, Game.HoldUsed);
  Slot := MakeRectangle(FLayout.NextBox.Left, FLayout.NextBox.Top + Cell, RectangleWidth(FLayout.NextBox), 3 * Cell);
  PaintSmallPiece(Canvas, Game.Preview[0], Slot, Cell * 4 div 5, False);
  Small := Cell * 3 div 5;
  for Index := 1 to PreviewCount - 1 do
  begin
    Slot := MakeRectangle(FLayout.NextBox.Left, FLayout.NextBox.Top + Cell + Index * 3 * Cell + Cell div 2,
      RectangleWidth(FLayout.NextBox), 3 * Cell);
    PaintSmallPiece(Canvas, Game.Preview[Index], Slot, Small, False);
  end;
end;

procedure TStackwellScene.PaintFigures(const Canvas: TCanvas; Game: TStackwellGame; Best: Int64);
var
  Cell: LongInt;
  Top: LongInt;
  LabelFace: PFontFace;
  FigureFace: PFontFace;
  Box: TRectangle;

  procedure Figure(const Caption, Value: string);
  begin
    DrawTextInBox(Canvas, LabelFace, Caption, MakeRectangle(Box.Left, Top, RectangleWidth(Box), Cell * 3 div 4),
      AlignTextCenter, LabelColor);
    DrawTextInBox(Canvas, FigureFace, Value, MakeRectangle(Box.Left, Top + Cell * 3 div 4, RectangleWidth(Box), Cell),
      AlignTextCenter, FigureColor);
    Inc(Top, Cell * 2 + Cell div 2);
  end;

var
  Score: Int64;
  Level: LongInt;
  Rows: LongInt;
begin
  Cell := FLayout.Cell;
  Box := FLayout.FiguresBox;
  LabelFace := FaceOfHeight(Cell * 6 div 10, True);
  FigureFace := FaceOfHeight(Cell * 9 div 10, True);
  Top := Box.Top + Cell div 2;
  Score := 0;
  Level := 1;
  Rows := 0;
  if Game <> nil then
  begin
    Score := Game.Score;
    Level := Game.Level;
    Rows := Game.RowsCleared;
  end;
  Figure('SCORE', IntToStr(Score));
  Figure('LEVEL', IntToStr(Level));
  Figure('ROWS', IntToStr(Rows));
  if Best < Score then
    Best := Score;
  Figure('BEST', IntToStr(Best));
end;

procedure TStackwellScene.PaintBanner(const Canvas: TCanvas);
var
  Alpha: LongInt;
  Box: TRectangle;
begin
  if (FBannerSeconds <= 0) or (FBanner = '') then
    Exit;
  Alpha := Round(255 * FBannerSeconds / 0.4);
  if Alpha > 255 then
    Alpha := 255;
  Box := MakeRectangle(FLayout.Well.Left, FLayout.Well.Top + RectangleHeight(FLayout.Well) div 3,
    RectangleWidth(FLayout.Well), FLayout.Cell * 2);
  FillRectangle(Canvas, Box, WithAlpha($FF0B0D16, Alpha * 3 div 5));
  DrawTextInBox(Canvas, FaceOfHeight(FLayout.Cell * 11 div 10, True), FBanner, Box, AlignTextCenter,
    WithAlpha(AccentColor, Alpha));
end;

procedure TStackwellScene.PaintCard(const Canvas: TCanvas; Card: TSceneCard; Game: TStackwellGame);
var
  Box: TRectangle;
  Cell: LongInt;
  Title: string;
  Line1: string;
  Line2: string;
begin
  if Card = CardNone then
    Exit;
  Cell := FLayout.Cell;
  if Card = CardPaused then
    FillRectangle(Canvas, FLayout.Well, WellGround)
  else
    FillRectangle(Canvas, FLayout.Well, WithAlpha($FF0B0D16, 170));
  case Card of
    CardWelcome:
      begin
        Title := 'STACKWELL';
        Line1 := 'Fill rows to clear them';
        Line2 := 'Enter or F2 to start';
      end;
    CardPaused:
      begin
        Title := 'PAUSED';
        Line1 := 'P or Esc to go on';
        Line2 := '';
      end;
  else
    begin
      Title := 'WELL FULL';
      Line1 := 'Final score ' + IntToStr(Game.Score);
      Line2 := 'Enter or F2: new game';
    end;
  end;
  Box := MakeRectangle(FLayout.Well.Left - Cell div 2, FLayout.Well.Top + 6 * Cell, RectangleWidth(FLayout.Well) +
    Cell, 6 * Cell);
  FillSmoothRoundedRectangle(Canvas, Box, Cell * 0.5, WithAlpha(PanelGround, 235));
  DrawSmoothRoundedRectangleOutline(Canvas, Box, Cell * 0.5, 1.5, AccentColor);
  DrawTextInBox(Canvas, FaceOfHeight(Cell * 13 div 10, True), Title, MakeRectangle(Box.Left, Box.Top + Cell div 2,
    RectangleWidth(Box), Cell * 2), AlignTextCenter, AccentColor);
  DrawTextInBox(Canvas, FaceOfHeight(Cell * 7 div 10, False), Line1, MakeRectangle(Box.Left, Box.Top + 3 * Cell,
    RectangleWidth(Box), Cell), AlignTextCenter, FigureColor);
  DrawTextInBox(Canvas, FaceOfHeight(Cell * 7 div 10, False), Line2, MakeRectangle(Box.Left, Box.Top + 4 * Cell,
    RectangleWidth(Box), Cell), AlignTextCenter, LabelColor);
end;

procedure TStackwellScene.Paint(const Canvas: TCanvas; Width, Height: LongInt; Game: TStackwellGame;
  Card: TSceneCard; Best: Int64);
begin
  if (Width < 8) or (Height < 8) then
    Exit;
  Prepare(Width, Height);
  if FHasBackdrop then
    DrawSurface(Canvas, FBackdrop, MakeRectangle(0, 0, Width, Height), 0, 0, False, 255)
  else
    PaintBackdrop(Canvas);
  { Paused, the well is covered: no planning while the clock stops. }
  if (Game <> nil) and (Card <> CardPaused) then
  begin
    PaintWell(Canvas, Game);
    PaintClearing(Canvas, Game);
    PaintPiece(Canvas, Game);
    PaintSidePieces(Canvas, Game);
  end;
  PaintFigures(Canvas, Game, Best);
  PaintBanner(Canvas);
  PaintCard(Canvas, Card, Game);
end;

end.
