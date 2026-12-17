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
  Cards drawn once and kept: each face and back is drawn from its
  vectors the first time it is needed at the current size, into a
  picture of its own, and copied from there afterwards, so dragging a
  pile repaints quickly. A new size forgets them all. Also the empty
  places where piles go, a soft shadow under a card and an outline that
  marks a card (picked, a hint).
}
unit Cards.Images;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Surfaces,
  Cards.Deck,
  Cards.Backs;

type
  { An empty place: plain, one to deal again from (a ring), or a
    foundation (an A in it). }
  TCardSlot = (SlotPlain, SlotRedeal, SlotFoundation, SlotNoRedeal);

  TCardImages = class
  private
    FWidth: LongInt;
    FHeight: LongInt;
    FFaces: array[TCard] of TSurface;
    FBacks: array[TCardBack] of TSurface;
    procedure Forget;
    function FaceImage(Card: TCard): TSurface;
    function BackImage(Back: TCardBack): TSurface;
  public
    destructor Destroy; override;
    { Cards Width pixels wide (the height follows, Cards.Geometry). }
    procedure SetCardWidth(Width: LongInt);
    procedure DrawCard(const Canvas: TCanvas; X, Y: LongInt; Card: TCard; FaceUp: Boolean; Back: TCardBack);
    procedure DrawBack(const Canvas: TCanvas; X, Y: LongInt; Back: TCardBack);
    procedure DrawShadow(const Canvas: TCanvas; X, Y: LongInt);
    procedure DrawSlot(const Canvas: TCanvas; X, Y: LongInt; Slot: TCardSlot);
    { An outline Thickness pixels wide just outside the card. }
    procedure DrawMark(const Canvas: TCanvas; X, Y: LongInt; Color: TColor; Thickness: LongInt);
    property Width: LongInt read FWidth;
    property Height: LongInt read FHeight;
  end;

implementation

uses
  Drawing.Rectangles,
  Drawing.Paths,
  Drawing.SmoothRoundedRectangles,
  Drawing.SmoothShapes,
  Cards.Geometry,
  Cards.Faces,
  Cards.RankGlyphs,
  Cards.VectorPen;

const
  SlotInk: TColor = $70FFFFFF;
  SlotFill: TColor = $1E000000;
  ShadowColor: TColor = $38000000;

destructor TCardImages.Destroy;
begin
  Forget;
  inherited Destroy;
end;

procedure TCardImages.Forget;
var
  Card: TCard;
  Back: TCardBack;
begin
  for Card := Low(TCard) to High(TCard) do
    if FFaces[Card].Pixels <> nil then
      FreeSurface(FFaces[Card]);
  for Back := Low(TCardBack) to High(TCardBack) do
    if FBacks[Back].Pixels <> nil then
      FreeSurface(FBacks[Back]);
end;

procedure TCardImages.SetCardWidth(Width: LongInt);
begin
  if Width < SmallestCardWidth then
    Width := SmallestCardWidth;
  if Width = FWidth then
    Exit;
  Forget;
  FWidth := Width;
  FHeight := CardHeightFor(Width);
end;

function TCardImages.FaceImage(Card: TCard): TSurface;
var
  Canvas: TCanvas;
begin
  if (FFaces[Card].Pixels = nil) and CreateSurface(FFaces[Card], FWidth, FHeight, ColorTransparent) then
  begin
    BeginCanvas(Canvas, FFaces[Card]);
    DrawCardFace(Canvas, 0, 0, FWidth, FHeight, Card);
  end;
  Result := FFaces[Card];
end;

function TCardImages.BackImage(Back: TCardBack): TSurface;
var
  Canvas: TCanvas;
begin
  if (FBacks[Back].Pixels = nil) and CreateSurface(FBacks[Back], FWidth, FHeight, ColorTransparent) then
  begin
    BeginCanvas(Canvas, FBacks[Back]);
    DrawCardBack(Canvas, 0, 0, FWidth, FHeight, Back);
  end;
  Result := FBacks[Back];
end;

procedure TCardImages.DrawCard(const Canvas: TCanvas; X, Y: LongInt; Card: TCard; FaceUp: Boolean;
  Back: TCardBack);
var
  Image: TSurface;
begin
  if FWidth = 0 then
    Exit;
  if FaceUp then
    Image := FaceImage(Card)
  else
    Image := BackImage(Back);
  if Image.Pixels <> nil then
    DrawSurface(Canvas, Image, SurfaceBounds(Image), X, Y, True, 255);
end;

procedure TCardImages.DrawBack(const Canvas: TCanvas; X, Y: LongInt; Back: TCardBack);
var
  Image: TSurface;
begin
  if FWidth = 0 then
    Exit;
  Image := BackImage(Back);
  if Image.Pixels <> nil then
    DrawSurface(Canvas, Image, SurfaceBounds(Image), X, Y, True, 255);
end;

procedure TCardImages.DrawShadow(const Canvas: TCanvas; X, Y: LongInt);
var
  Offset: LongInt;
begin
  Offset := FWidth div 40 + 1;
  FillSmoothRoundedRectangle(Canvas, MakeRectangle(X + Offset, Y + Offset, FWidth, FHeight),
    CardCornerRadius(FWidth), ShadowColor);
end;

procedure TCardImages.DrawSlot(const Canvas: TCanvas; X, Y: LongInt; Slot: TCardSlot);
var
  Box: TRectangle;
  Radius: Double;
  Ring: TRectangle;
  Size: LongInt;
  Cross: TPath;
begin
  Box := MakeRectangle(X, Y, FWidth, FHeight);
  Radius := CardCornerRadius(FWidth);
  FillSmoothRoundedRectangle(Canvas, Box, Radius, SlotFill);
  DrawSmoothRoundedRectangleOutline(Canvas, Box, Radius, FWidth / 50 + 1, SlotInk);
  Size := FWidth div 2;
  Ring := MakeRectangle(X + (FWidth - Size) div 2, Y + (FHeight - Size) div 2, Size, Size);
  case Slot of
    SlotRedeal:
      DrawSmoothEllipseOutline(Canvas, Ring, FWidth / 14 + 1, SlotInk);
    SlotNoRedeal:
      begin
        BeginPath(Cross);
        PathMoveTo(Cross, Ring.Left, Ring.Top);
        PathLineTo(Cross, Ring.Right, Ring.Bottom);
        PathMoveTo(Cross, Ring.Right, Ring.Top);
        PathLineTo(Cross, Ring.Left, Ring.Bottom);
        StrokePath(Canvas, Cross, PlaceTransform(0, 0, 1, False), FWidth / 14 + 1, SlotInk);
      end;
    SlotFoundation:
      DrawRank(Canvas, RankAce, X + (FWidth - GlyphWidth * Size) / 2, Y + (FHeight - Size) / 2, Size, False,
        SlotInk);
  end;
end;

procedure TCardImages.DrawMark(const Canvas: TCanvas; X, Y: LongInt; Color: TColor; Thickness: LongInt);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(X - Thickness, Y - Thickness, FWidth + 2 * Thickness, FHeight + 2 * Thickness);
  DrawSmoothRoundedRectangleOutline(Canvas, Box, CardCornerRadius(FWidth) + Thickness, Thickness, Color);
end;

end.
