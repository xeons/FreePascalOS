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
  Controls drawn along one direction (a slider, a progress bar) turned
  upright or running the other way, without drawing them twice: such a
  control paints itself as if it lay left to right, Length pixels long
  and Breadth pixels across; PaintOriented has it paint into a picture
  of its own and puts that on the canvas turned (Vertical: its start at
  the top) and mirrored along its length (Flipped: its start at the
  right, or at the bottom), each pixel blended where the canvas's clip
  lets it. Left to right and not flipped it paints straight on the
  canvas, as it always did.

  AlongOf and AcrossOf turn a point of the control into the painting's
  coordinates (where a press falls along the groove), OrientedRectangle
  a rectangle of the painting into the control's (where the focus ring
  goes). The arithmetic is apart (OrientedPoint), so it is checked on
  the host.
}
unit Controls.OrientedPainting;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Orientation;

type
  { Paints the control as if it lay left to right. }
  TOrientedPaintEvent = procedure(var Canvas: TCanvas; Length, Breadth: LongInt) of object;

procedure PaintOriented(var Canvas: TCanvas; Width, Height: LongInt; Vertical, Flipped: Boolean;
  Paint: TOrientedPaintEvent);

implementation

uses
  Drawing.Colors,
  Drawing.Surfaces;

procedure PaintOriented(var Canvas: TCanvas; Width, Height: LongInt; Vertical, Flipped: Boolean;
  Paint: TOrientedPaintEvent);
var
  Length: LongInt;
  Breadth: LongInt;
  Apart: TSurface;
  ApartCanvas: TCanvas;
  Index: LongInt;
  Piece: TRectangle;
  X: LongInt;
  Y: LongInt;
  Source: TPoint;
  Line: PLongWord;
  Pixel: LongWord;
begin
  if not Vertical and not Flipped then
  begin
    Paint(Canvas, Width, Height);
    Exit;
  end;
  OrientedSize(Width, Height, Vertical, Length, Breadth);
  if (Length <= 0) or (Breadth <= 0) or not CreateSurface(Apart, Length, Breadth, ColorTransparent) then
    Exit;
  try
    BeginCanvas(ApartCanvas, Apart);
    Paint(ApartCanvas, Length, Breadth);
    for Index := 0 to Canvas.Clip.Count - 1 do
    begin
      if not IntersectRectangles(Canvas.Clip.Rectangles[Index], MakeRectangle(Canvas.OriginX, Canvas.OriginY, Width,
         Height), Piece) then
        Continue;
      for Y := Piece.Top to Piece.Bottom - 1 do
      begin
        Line := Canvas.Surface.Pixels + PtrInt(Y) * Canvas.Surface.Stride;
        for X := Piece.Left to Piece.Right - 1 do
        begin
          Source := PaintingPoint(X - Canvas.OriginX, Y - Canvas.OriginY, Width, Height, Vertical, Flipped);
          Pixel := (Apart.Pixels + PtrInt(Source.Y) * Apart.Stride + Source.X)^;
          if AlphaOf(Pixel) <> 0 then
            Line[X] := BlendColors(Line[X], Pixel);
        end;
      end;
    end;
  finally
    FreeSurface(Apart);
  end;
end;

end.
