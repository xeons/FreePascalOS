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
  Stackwell's look: the colours of its pieces and the tiles drawn with
  them.

  A tile is a rounded square of glazed colour: a gradient from a light
  tint at the top to the full colour, a pale glint along the top edge,
  a darker rim. Drawing seven of those smoothly for every cell of every
  frame would cost the frame, so each is drawn once at the cell's size
  into a picture of its own (on the well's ground colour, which its
  rounded corners show) and copied from there.
}
unit Stackwell.Tiles;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Surfaces,
  Stackwell.Pieces;

const
  { The well's ground, and the screen's around it, top and bottom. }
  WellGround = $FF141826;
  WellGridColor = $FF1D2233;
  BackdropTop = $FF262B45;
  BackdropBottom = $FF0E1019;
  PanelGround = $FF181C2C;
  PanelEdge = $FF3A4266;
  LabelColor = $FF8F97C0;
  FigureColor = $FFF2F4FF;
  AccentColor = $FFFFC857;

  PieceColors: array[TPieceKind] of TColor = (
    $FFF2547D,  { rod: rose }
    $FF2EC4B6,  { block: teal }
    $FFF4B942,  { tee: amber }
    $FF7ED957,  { left hook: lime }
    $FF9B6BF2,  { right hook: violet }
    $FF4EA8F5,  { left step: sky }
    $FFFF7A59); { right step: coral }

type
  TTileCache = class
  private
    FTiles: array[TPieceKind] of TSurface;
    FSize: LongInt;
    FWantedSize: LongInt;
    procedure Release;
  public
    destructor Destroy; override;
    { Tiles Size pixels square (drawn again only when the size changes). }
    procedure Prepare(Size: LongInt);
    { Kind's tile with its top left at X, Y. }
    procedure DrawTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y: LongInt);
    property Size: LongInt read FWantedSize;
  end;

{ Kind's tile drawn straight onto Canvas (what the cache keeps). }
procedure PaintTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y, Size: LongInt; Opacity: Byte);
{ The landing place's outline. }
procedure PaintGhostTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y, Size: LongInt);

implementation

uses
  Drawing.Rectangles,
  Drawing.SmoothRoundedRectangles;

function Lighter(Color: TColor; Amount: Byte): TColor;
begin
  Result := MixColors(Color, $FFFFFFFF, Amount);
end;

function Darker(Color: TColor; Amount: Byte): TColor;
begin
  Result := MixColors(Color, $FF000000, Amount);
end;

procedure PaintTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y, Size: LongInt; Opacity: Byte);
var
  Inset: LongInt;
  Radius: Double;
  Bounds: TRectangle;
  Glint: TRectangle;
  Base: TColor;
begin
  Inset := Size div 16;
  if Inset < 1 then
    Inset := 1;
  Radius := Size * 0.22;
  Base := PieceColors[Kind];
  Bounds := MakeRectangle(X + Inset, Y + Inset, Size - 2 * Inset, Size - 2 * Inset);
  FillSmoothRoundedRectangleGradient(Canvas, Bounds, Radius, FadeColor(Lighter(Base, 90), Opacity),
    FadeColor(Darker(Base, 40), Opacity));
  DrawSmoothRoundedRectangleOutline(Canvas, Bounds, Radius, 1, FadeColor(Darker(Base, 110), Opacity));
  Glint := MakeRectangle(Bounds.Left + Size div 5, Bounds.Top + Size div 9, RectangleWidth(Bounds) - 2 * (Size div 5),
    Size div 8 + 1);
  FillSmoothRoundedRectangle(Canvas, Glint, (Size div 8 + 1) / 2, FadeColor(WithAlpha($FFFFFFFF, 120), Opacity));
end;

procedure PaintGhostTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y, Size: LongInt);
var
  Inset: LongInt;
  Bounds: TRectangle;
begin
  Inset := Size div 10 + 1;
  Bounds := MakeRectangle(X + Inset, Y + Inset, Size - 2 * Inset, Size - 2 * Inset);
  FillSmoothRoundedRectangle(Canvas, Bounds, Size * 0.18, WithAlpha(PieceColors[Kind], 40));
  DrawSmoothRoundedRectangleOutline(Canvas, Bounds, Size * 0.18, 1.5, WithAlpha(PieceColors[Kind], 170));
end;

destructor TTileCache.Destroy;
begin
  Release;
  inherited Destroy;
end;

procedure TTileCache.Release;
var
  Kind: TPieceKind;
begin
  if FSize = 0 then
    Exit;
  for Kind := Low(TPieceKind) to High(TPieceKind) do
    FreeSurface(FTiles[Kind]);
  FSize := 0;
end;

procedure TTileCache.Prepare(Size: LongInt);
var
  Kind: TPieceKind;
  Made: TPieceKind;
  Canvas: TCanvas;
begin
  FWantedSize := Size;
  if (Size = FSize) or (Size < 2) then
    Exit;
  Release;
  for Kind := Low(TPieceKind) to High(TPieceKind) do
  begin
    if not CreateSurface(FTiles[Kind], Size, Size, WellGround) then
    begin
      { Out of memory: the tiles are drawn straight away instead. }
      Made := Low(TPieceKind);
      while Made < Kind do
      begin
        FreeSurface(FTiles[Made]);
        Inc(Made);
      end;
      Exit;
    end;
    BeginCanvas(Canvas, FTiles[Kind]);
    PaintTile(Canvas, Kind, 0, 0, Size, 255);
  end;
  FSize := Size;
end;

procedure TTileCache.DrawTile(const Canvas: TCanvas; Kind: TPieceKind; X, Y: LongInt);
begin
  if FSize = 0 then
  begin
    if FWantedSize >= 2 then
      PaintTile(Canvas, Kind, X, Y, FWantedSize, 255);
    Exit;
  end;
  DrawSurface(Canvas, FTiles[Kind], MakeRectangle(0, 0, FSize, FSize), X, Y, False, 255);
end;

end.
