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
  A card's face, drawn at any size from vectors: ivory paper with
  rounded corners and a fine edge, the rank and a small pip in the top
  left corner and again upside down in the bottom right, and in the
  middle the pips (Cards.PipLayout) or, for an ace, one large pip in a
  ring. Jacks, queens and kings have a framed panel tinted for the suit,
  split corner to corner like a court card, with an emblem of the
  system's own in each half, the lower turned: a shield for the jack, a
  tiara for the queen and a crown for the king, each over the suit's
  pip.
}
unit Cards.Faces;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Cards.Deck;

{ The card's face with its top left at (Left, Top). }
procedure DrawCardFace(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Card: TCard);
{ The paper alone (rounded, edged): what faces and backs are drawn on. }
procedure DrawCardPaper(const Canvas: TCanvas; Left, Top, Width, Height: LongInt);

implementation

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Paths,
  Drawing.Transforms,
  Drawing.SmoothRoundedRectangles,
  Drawing.SmoothShapes,
  Cards.Geometry,
  Cards.Pips,
  Cards.PipLayout,
  Cards.RankGlyphs,
  Cards.VectorPen;

const
  PaperTop: TColor = $FFFFFEFA;
  PaperBottom: TColor = $FFF4F1E8;
  PaperEdge: TColor = $FF8E939C;
  GoldLight: TColor = $FFF6D772;
  GoldDeep: TColor = $FFC38E1E;
  GoldEdge: TColor = $FF6B4A0C;
  RedPanelTop: TColor = $FFFCEDEA;
  RedPanelBottom: TColor = $FFF3D3CF;
  BlackPanelTop: TColor = $FFEEF1F6;
  BlackPanelBottom: TColor = $FFD5DCE8;

procedure DrawCardPaper(const Canvas: TCanvas; Left, Top, Width, Height: LongInt);
var
  Box: TRectangle;
  Radius: Double;
begin
  Box := MakeRectangle(Left, Top, Width, Height);
  Radius := CardCornerRadius(Width);
  FillSmoothRoundedRectangleGradient(Canvas, Box, Radius, PaperTop, PaperBottom);
  DrawSmoothRoundedRectangleOutline(Canvas, Box, Radius, 1.0, PaperEdge);
end;

procedure DrawCorners(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Card: TCard);
var
  GlyphHeight: Double;
  MarginX: Double;
  MarginY: Double;
  PipSize: Double;
  PipX: Double;
  PipY: Double;
  Ink: TColor;
begin
  Ink := SuitInk(SuitOf(Card));
  GlyphHeight := Width * 0.155;
  MarginX := Width * 0.065;
  MarginY := Width * 0.075;
  PipSize := Width * 0.13;
  PipX := MarginX + GlyphWidth * GlyphHeight / 2;
  PipY := MarginY + GlyphHeight + PipSize * 0.75;
  DrawRank(Canvas, RankOf(Card), Left + MarginX, Top + MarginY, GlyphHeight, False, Ink);
  DrawPip(Canvas, SuitOf(Card), Left + PipX, Top + PipY, PipSize, False, Ink);
  DrawRank(Canvas, RankOf(Card), Left + Width - MarginX - GlyphWidth * GlyphHeight, Top + Height - MarginY -
    GlyphHeight, GlyphHeight, True, Ink);
  DrawPip(Canvas, SuitOf(Card), Left + Width - PipX, Top + Height - PipY, PipSize, True, Ink);
end;

procedure DrawNumberPips(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Card: TCard);
var
  Places: TPipPlaces;
  Index: LongInt;
  FieldLeft, FieldTop, FieldWidth, FieldHeight: Double;
  Size: Double;
  Ink: TColor;
  CentreX, CentreY: Double;
begin
  Ink := SuitInk(SuitOf(Card));
  if RankOf(Card) = RankAce then
  begin
    Size := Width * 0.42;
    CentreX := Left + Width / 2;
    CentreY := Top + Height / 2;
    DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(CentreX - Size * 0.78), Round(CentreY - Size * 0.78),
      Round(Size * 1.56), Round(Size * 1.56)), Width * 0.012 + 0.6, WithAlpha(Ink, 150));
    DrawPip(Canvas, SuitOf(Card), CentreX, CentreY, Size, False, Ink);
    Exit;
  end;
  Places := PipPlaces(RankOf(Card));
  FieldLeft := Left + Width * 0.29;
  FieldWidth := Width * 0.42;
  FieldTop := Top + Height * 0.18;
  FieldHeight := Height * 0.64;
  Size := Width * 0.2;
  for Index := 0 to High(Places) do
    DrawPip(Canvas, SuitOf(Card), FieldLeft + Places[Index].X * FieldWidth, FieldTop + Places[Index].Y * FieldHeight,
      Size, Places[Index].UpsideDown, Ink);
end;

{ The emblems, in a space where the emblem's half of the panel is about
  1 wide, centred on the origin. }

procedure AddCrown(var Path: TPath);
begin
  PathMoveTo(Path, -0.38, 0.12);
  PathLineTo(Path, -0.44, -0.28);
  PathLineTo(Path, -0.2, -0.06);
  PathLineTo(Path, 0, -0.4);
  PathLineTo(Path, 0.2, -0.06);
  PathLineTo(Path, 0.44, -0.28);
  PathLineTo(Path, 0.38, 0.12);
  PathClose(Path);
  PathAddRoundedRectangle(Path, -0.4, 0.1, 0.8, 0.16, 0.04, 0.04);
end;

procedure AddCrownBalls(var Path: TPath);
begin
  PathAddEllipse(Path, -0.44, -0.3, 0.06, 0.06);
  PathAddEllipse(Path, 0, -0.43, 0.07, 0.07);
  PathAddEllipse(Path, 0.44, -0.3, 0.06, 0.06);
end;

procedure AddTiara(var Path: TPath);
begin
  PathMoveTo(Path, -0.44, 0.24);
  PathCubicTo(Path, -0.38, -0.2, 0.38, -0.2, 0.44, 0.24);
  PathLineTo(Path, 0.3, 0.24);
  PathCubicTo(Path, 0.24, 0.02, -0.24, 0.02, -0.3, 0.24);
  PathClose(Path);
end;

procedure AddTiaraBeads(var Path: TPath);
var
  Bead: LongInt;
  Angle: Double;
begin
  for Bead := 0 to 4 do
  begin
    Angle := Pi * (0.15 + 0.175 * Bead);
    PathAddEllipse(Path, -Cos(Angle) * 0.42, 0.22 - Sin(Angle) * 0.44, 0.05, 0.05);
  end;
end;

procedure AddShield(var Path: TPath);
begin
  PathMoveTo(Path, -0.3, -0.4);
  PathLineTo(Path, 0.3, -0.4);
  PathLineTo(Path, 0.3, -0.02);
  PathCubicTo(Path, 0.3, 0.2, 0.1, 0.3, 0, 0.36);
  PathCubicTo(Path, -0.1, 0.3, -0.3, 0.2, -0.3, -0.02);
  PathClose(Path);
end;

procedure DrawEmblem(const Canvas: TCanvas; Card: TCard; const Place: TAffineTransform; Scale: Double);
var
  Shape: TPath;
  Detail: TPath;
  Ink: TColor;
  Bounds: TPathBounds;
  Pip: TAffineTransform;
begin
  Ink := SuitInk(SuitOf(Card));
  BeginPath(Shape);
  BeginPath(Detail);
  case RankOf(Card) of
    RankKing:
      begin
        AddCrown(Shape);
        AddCrownBalls(Detail);
      end;
    RankQueen:
      begin
        AddTiara(Shape);
        AddTiaraBeads(Detail);
      end;
  else
    AddShield(Shape);
  end;
  Bounds := PathBounds(Shape, Place);
  FillPathGradient(Canvas, Shape, Place, Bounds.Top, Bounds.Bottom, GoldLight, GoldDeep);
  StrokePath(Canvas, Shape, Place, Scale * 0.025 + 0.5, GoldEdge);
  if Detail.Count > 0 then
  begin
    FillPath(Canvas, Detail, Place, GoldLight);
    StrokePath(Canvas, Detail, Place, Scale * 0.02 + 0.4, GoldEdge);
  end;
  { The suit's pip: on the shield, in the tiara's arch, under the crown. }
  case RankOf(Card) of
    RankKing, RankQueen: Pip := CombineTransforms(Place, PlaceTransform(0, 0.45, 0.36, False));
  else
    Pip := CombineTransforms(Place, PlaceTransform(0, -0.04, 0.36, False));
  end;
  FillPath(Canvas, SuitPath(SuitOf(Card)), Pip, Ink);
  if RankOf(Card) = RankKing then
    FillPath(Canvas, SuitPath(SuitOf(Card)), CombineTransforms(Place, PlaceTransform(0, 0.18, 0.1, False)), Ink);
end;

procedure DrawCourtPanel(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Card: TCard);
var
  Panel: TPath;
  Divider: TPath;
  PanelLeft, PanelTop, PanelWidth, PanelHeight: Double;
  Scale: Double;
  Ink: TColor;
  TopColor, BottomColor: TColor;
  Identity: TAffineTransform;
begin
  Ink := SuitInk(SuitOf(Card));
  if IsRedCard(Card) then
  begin
    TopColor := RedPanelTop;
    BottomColor := RedPanelBottom;
  end
  else
  begin
    TopColor := BlackPanelTop;
    BottomColor := BlackPanelBottom;
  end;
  PanelLeft := Left + Width * 0.2;
  PanelTop := Top + Height * 0.13;
  PanelWidth := Width * 0.6;
  PanelHeight := Height * 0.74;
  Identity := IdentityTransform;
  BeginPath(Panel);
  PathAddRoundedRectangle(Panel, PanelLeft, PanelTop, PanelWidth, PanelHeight, Width * 0.035, Width * 0.035);
  FillPathGradient(Canvas, Panel, Identity, PanelTop, PanelTop + PanelHeight, TopColor, BottomColor);
  BeginPath(Divider);
  PathMoveTo(Divider, PanelLeft + PanelWidth * 0.06, PanelTop + PanelHeight * 0.94);
  PathLineTo(Divider, PanelLeft + PanelWidth * 0.94, PanelTop + PanelHeight * 0.06);
  StrokePath(Canvas, Divider, Identity, Width * 0.008 + 0.4, WithAlpha(Ink, 110));
  StrokePath(Canvas, Panel, Identity, Width * 0.014 + 0.5, Ink);
  Scale := PanelWidth * 0.7;
  DrawEmblem(Canvas, Card, PlaceTransform(PanelLeft + PanelWidth / 2, PanelTop + PanelHeight * 0.25, Scale, False),
    Scale);
  DrawEmblem(Canvas, Card, PlaceTransform(PanelLeft + PanelWidth / 2, PanelTop + PanelHeight * 0.75, Scale, True),
    Scale);
end;

procedure DrawCardFace(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Card: TCard);
begin
  DrawCardPaper(Canvas, Left, Top, Width, Height);
  if RankOf(Card) >= RankJack then
    DrawCourtPanel(Canvas, Left, Top, Width, Height, Card)
  else
    DrawNumberPips(Canvas, Left, Top, Width, Height, Card);
  DrawCorners(Canvas, Left, Top, Width, Height, Card);
end;

end.
