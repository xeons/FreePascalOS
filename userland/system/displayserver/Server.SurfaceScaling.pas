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
  A window's client area as it is drawn: its surface, or the picture at
  the surface's top left stretched over a rectangle of the client area
  (RequestSetSurfaceScaling) with a plain colour round it.

  A program whose picture is small (an emulator's frame of 320x224, a
  game drawn at a low resolution) gives it as it is, and the server
  scales it once as it composes, rather than the program (or a software
  OpenGL) filling the whole window with it and the server copying that.
  Only what the clip lets through is worked out.

  Nearest: each pixel is the picture's pixel under its centre (the same
  rule as DrawSurfaceStretched); a line of the window that takes the
  same picture line as the one above is that line copied. Smooth: each
  pixel mixed from the four picture pixels round its centre by how near
  they are (bilinear, 8 bits of weight), the picture's lines scaled
  across once each and the window's lines mixed from two of those; at
  the picture's edges its edge pixels go on. Both work on whole pixels
  with two channels at a time in a 32-bit word.
}
unit Server.SurfaceScaling;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drawing.Rectangles,
  Drawing.Surfaces,
  Drawing.Canvas,
  Server.Windows;

{ RequestSetSurfaceScaling: a Width x Height picture at the surface's
  top left shown over Target (client area pixels), Filter
  SurfaceScalingNearest or SurfaceScalingSmooth, Background ($RRGGBB)
  round it; a Width or Height of 0 or less shows the surface as it is.
  The window is damaged. }
procedure SetSurfaceScaling(Window: TServerWindow; Width, Height: LongInt; const Target: TRectangle;
  Filter, Background: LongWord);
function IsSurfaceScaled(Window: TServerWindow): Boolean;
{ What of the surface is the picture: the part that is scaled, or the
  whole surface (pixels nil if it has none). }
function ShownPicture(Window: TServerWindow): TSurface;
{ What on the desktop shows the surface's pixels Part (the program's
  damage): Part itself on the client area, or for a scaled surface what
  the picture's Part (and its neighbours, which smooth scaling mixes in)
  is stretched over. False if none of it is shown. }
function ShownPartOfSurface(Window: TServerWindow; const Part: TRectangle; out Shown: TRectangle): Boolean;
{ The client area on Canvas at its place on the desktop: the surface
  (blended by its alpha if it has WindowSurfaceAlpha), or its picture
  scaled. }
procedure DrawClientArea(const Canvas: TCanvas; Window: TServerWindow);

implementation

uses
  Drawing.Colors,
  Drawing.Regions,
  Windowing.Protocol,
  Server.Composer;

const
  { 8 bits of weight: two channels of a pixel at a time stay within a
    32-bit word ($FF * $100 per channel). }
  WeightBits = 8;
  WeightUnit = 1 shl WeightBits;

var
  { Scratch kept between frames: for each column of the piece drawn,
    the picture's column (and for smooth scaling its weight), and the
    picture's lines scaled across. }
  Columns: array of LongInt;
  ColumnWeights: array of LongWord;
  ScaledLines: array[0..1] of array of LongWord;
  ScaledLineRows: array[0..1] of LongInt;

procedure SetSurfaceScaling(Window: TServerWindow; Width, Height: LongInt; const Target: TRectangle;
  Filter, Background: LongWord);
begin
  if Window.Visible then
    DamageWindow(Window);
  if (Width <= 0) or (Height <= 0) or RectangleIsEmpty(Target) then
  begin
    Window.ScaledWidth := 0;
    Window.ScaledHeight := 0;
    Exit;
  end;
  Window.ScaledWidth := Width;
  Window.ScaledHeight := Height;
  Window.ScaledTarget := Target;
  if Filter = SurfaceScalingSmooth then
    Window.ScaledFilter := SurfaceScalingSmooth
  else
    Window.ScaledFilter := SurfaceScalingNearest;
  Window.ScaledBackground := (Background and $FFFFFF) or $FF000000;
end;

function IsSurfaceScaled(Window: TServerWindow): Boolean;
begin
  Result := (Window.ScaledWidth > 0) and (Window.ScaledHeight > 0) and (Window.Surface.Pixels <> nil);
end;

function ShownPicture(Window: TServerWindow): TSurface;
var
  Width: LongInt;
  Height: LongInt;
begin
  Result := Window.Surface;
  if not IsSurfaceScaled(Window) then
    Exit;
  Width := Window.ScaledWidth;
  Height := Window.ScaledHeight;
  if Width > Result.Width then
    Width := Result.Width;
  if Height > Result.Height then
    Height := Result.Height;
  Result.Width := Width;
  Result.Height := Height;
end;

{ Where picture coordinate Place of Span falls on a target Length long. }
function TargetOf(Place, Span, Length: Int64): LongInt; inline;
begin
  Result := LongInt((Place * Length) div Span);
end;

function ShownPartOfSurface(Window: TServerWindow; const Part: TRectangle; out Shown: TRectangle): Boolean;
var
  Picture: TSurface;
  Grown: TRectangle;
  Target: TRectangle;
begin
  if not IsSurfaceScaled(Window) then
    Exit(IntersectRectangles(OffsetRectangle(Part, Window.ClientLeft, Window.ClientTop), ClientRectangle(Window),
      Shown));
  Picture := ShownPicture(Window);
  Grown := MakeRectangle(Part.Left - 1, Part.Top - 1, RectangleWidth(Part) + 2, RectangleHeight(Part) + 2);
  if not IntersectRectangles(Grown, SurfaceBounds(Picture), Grown) then
    Exit(False);
  Target := Window.ScaledTarget;
  Shown.Left := Target.Left + TargetOf(Grown.Left, Picture.Width, RectangleWidth(Target));
  Shown.Top := Target.Top + TargetOf(Grown.Top, Picture.Height, RectangleHeight(Target));
  Shown.Right := Target.Left + TargetOf(Grown.Right, Picture.Width, RectangleWidth(Target)) + 1;
  Shown.Bottom := Target.Top + TargetOf(Grown.Bottom, Picture.Height, RectangleHeight(Target)) + 1;
  Result := IntersectRectangles(OffsetRectangle(Shown, Window.ClientLeft, Window.ClientTop), ClientRectangle(Window),
    Shown);
end;

{ The picture's line or column under the centre of target pixel Index
  of Length, for a picture Span long: (2 Index + 1) Span / (2 Length). }
function NearestOf(Index, Span, Length: Int64): LongInt; inline;
begin
  Result := LongInt(((2 * Index + 1) * Span) div (2 * Length));
end;

{ Where the centre of target pixel Index of Length falls in a picture
  Span long, in 1/256 picture pixels from the first pixel's centre;
  First the pixel before it (or on it), Weight how far towards the next
  one, both kept on the picture. }
procedure SmoothOf(Index, Span, Length: Int64; out First: LongInt; out Weight: LongWord); inline;
var
  Place: Int64;
begin
  Place := ((2 * Index + 1) * Span * WeightUnit) div (2 * Length) - WeightUnit div 2;
  if Place <= 0 then
  begin
    First := 0;
    Weight := 0;
    Exit;
  end;
  First := LongInt(Place shr WeightBits);
  Weight := LongWord(Place and (WeightUnit - 1));
  if First >= Span - 1 then
  begin
    First := LongInt(Span - 1);
    Weight := 0;
  end;
end;

{ First mixed with Second, Weight/256 of the way. }
function MixPixels(First, Second, Weight: LongWord): LongWord; inline;
var
  Keep: LongWord;
begin
  Keep := WeightUnit - Weight;
  Result := ((((First and $FF00FF) * Keep + (Second and $FF00FF) * Weight) shr WeightBits) and $FF00FF) or
    ((((First shr 8) and $FF00FF) * Keep + ((Second shr 8) and $FF00FF) * Weight) and $FF00FF00);
end;

procedure DrawNearestPiece(const Canvas: TCanvas; const Picture: TSurface; const Target, Piece: TRectangle);
var
  Width: LongInt;
  Index: LongInt;
  Row: LongInt;
  PictureRow: LongInt;
  LastRow: LongInt;
  Source: PLongWord;
  Line: PLongWord;
begin
  Width := RectangleWidth(Piece);
  if Length(Columns) < Width then
    SetLength(Columns, Width);
  for Index := 0 to Width - 1 do
    Columns[Index] := NearestOf(Piece.Left - Target.Left + Index, Picture.Width, RectangleWidth(Target));
  LastRow := -1;
  for Row := Piece.Top to Piece.Bottom - 1 do
  begin
    Line := SurfaceLine(Canvas.Surface, Row) + Piece.Left;
    PictureRow := NearestOf(Row - Target.Top, Picture.Height, RectangleHeight(Target));
    if (PictureRow = LastRow) and (Row > Piece.Top) then
    begin
      Move((SurfaceLine(Canvas.Surface, Row - 1) + Piece.Left)^, Line^, Width * SizeOf(LongWord));
      Continue;
    end;
    Source := SurfaceLine(Picture, PictureRow);
    for Index := 0 to Width - 1 do
      Line[Index] := Source[Columns[Index]] or $FF000000;
    LastRow := PictureRow;
  end;
end;

{ Picture line Row scaled across into scratch line Slot. }
procedure ScaleLineAcross(const Picture: TSurface; Row, Slot, Width: LongInt);
var
  Source: PLongWord;
  Target: PLongWord;
  Index: LongInt;
  Column: LongInt;
  Last: LongInt;
begin
  if Length(ScaledLines[Slot]) < Width then
    SetLength(ScaledLines[Slot], Width);
  Source := SurfaceLine(Picture, Row);
  Target := @ScaledLines[Slot][0];
  Last := Picture.Width - 1;
  for Index := 0 to Width - 1 do
  begin
    Column := Columns[Index];
    if (ColumnWeights[Index] = 0) or (Column >= Last) then
      Target[Index] := Source[Column]
    else
      Target[Index] := MixPixels(Source[Column], Source[Column + 1], ColumnWeights[Index]);
  end;
  ScaledLineRows[Slot] := Row;
end;

{ The scratch slot holding picture line Row scaled across, made if
  neither does (in the slot not holding Keep). }
function ScaledLineFor(const Picture: TSurface; Row, Keep, Width: LongInt): LongInt;
begin
  if ScaledLineRows[0] = Row then
    Exit(0);
  if ScaledLineRows[1] = Row then
    Exit(1);
  if ScaledLineRows[0] = Keep then
    Result := 1
  else
    Result := 0;
  ScaleLineAcross(Picture, Row, Result, Width);
end;

procedure DrawSmoothPiece(const Canvas: TCanvas; const Picture: TSurface; const Target, Piece: TRectangle);
var
  Width: LongInt;
  Index: LongInt;
  Row: LongInt;
  PictureRow: LongInt;
  NextRow: LongInt;
  Weight: LongWord;
  LastRow: LongInt;
  LastWeight: LongWord;
  Upper: PLongWord;
  Lower: PLongWord;
  Line: PLongWord;
begin
  Width := RectangleWidth(Piece);
  if Length(Columns) < Width then
    SetLength(Columns, Width);
  if Length(ColumnWeights) < Width then
    SetLength(ColumnWeights, Width);
  for Index := 0 to Width - 1 do
    SmoothOf(Piece.Left - Target.Left + Index, Picture.Width, RectangleWidth(Target), Columns[Index],
      ColumnWeights[Index]);
  { The scratch lines were scaled for another piece's columns. }
  ScaledLineRows[0] := -1;
  ScaledLineRows[1] := -1;
  LastRow := -1;
  LastWeight := 0;
  for Row := Piece.Top to Piece.Bottom - 1 do
  begin
    Line := SurfaceLine(Canvas.Surface, Row) + Piece.Left;
    SmoothOf(Row - Target.Top, Picture.Height, RectangleHeight(Target), PictureRow, Weight);
    if (PictureRow = LastRow) and (Weight = LastWeight) and (Row > Piece.Top) then
    begin
      Move((SurfaceLine(Canvas.Surface, Row - 1) + Piece.Left)^, Line^, Width * SizeOf(LongWord));
      Continue;
    end;
    LastRow := PictureRow;
    LastWeight := Weight;
    Upper := @ScaledLines[ScaledLineFor(Picture, PictureRow, -1, Width)][0];
    if Weight = 0 then
    begin
      for Index := 0 to Width - 1 do
        Line[Index] := Upper[Index] or $FF000000;
      Continue;
    end;
    NextRow := PictureRow + 1;
    Lower := @ScaledLines[ScaledLineFor(Picture, NextRow, PictureRow, Width)][0];
    { Scaling the lower line may have moved the upper one's slot's
      array: look it up again. }
    if ScaledLineRows[0] = PictureRow then
      Upper := @ScaledLines[0][0]
    else
      Upper := @ScaledLines[1][0];
    for Index := 0 to Width - 1 do
      Line[Index] := MixPixels(Upper[Index], Lower[Index], Weight) or $FF000000;
  end;
end;

procedure DrawScaledPicture(const Canvas: TCanvas; Window: TServerWindow);
var
  Picture: TSurface;
  Client: TRectangle;
  Target: TRectangle;
  Around: TRegion;
  Clip: TRegion;
  Piece: TRectangle;
  Index: LongInt;
  Bounds: TRectangle;
begin
  Picture := ShownPicture(Window);
  { Canvas pixels from here on. }
  Client := OffsetRectangle(ClientRectangle(Window), Canvas.OriginX, Canvas.OriginY);
  Target := OffsetRectangle(Window.ScaledTarget, Window.ClientLeft + Canvas.OriginX,
    Window.ClientTop + Canvas.OriginY);
  CopyRegion(Canvas.Clip, Clip);
  IntersectRegionWithRectangle(Clip, Client);
  CopyRegion(Clip, Around);
  SubtractRectangleFromRegion(Around, Target);
  for Index := 0 to Around.Count - 1 do
    FillRectangle(Canvas, OffsetRectangle(Around.Rectangles[Index], -Canvas.OriginX, -Canvas.OriginY),
      Window.ScaledBackground);
  Bounds := SurfaceBounds(Canvas.Surface);
  for Index := 0 to Clip.Count - 1 do
  begin
    if not IntersectRectangles(Clip.Rectangles[Index], Target, Piece) then
      Continue;
    if not IntersectRectangles(Piece, Bounds, Piece) then
      Continue;
    if Window.ScaledFilter = SurfaceScalingSmooth then
      DrawSmoothPiece(Canvas, Picture, Target, Piece)
    else
      DrawNearestPiece(Canvas, Picture, Target, Piece);
  end;
end;

procedure DrawClientArea(const Canvas: TCanvas; Window: TServerWindow);
begin
  if Window.Surface.Pixels = nil then
    Exit;
  if IsSurfaceScaled(Window) then
    DrawScaledPicture(Canvas, Window)
  else
    DrawSurface(Canvas, Window.Surface, MakeRectangle(0, 0, Window.Surface.Width, Window.Surface.Height),
      Window.ClientLeft, Window.ClientTop, HasSurfaceAlpha(Window), 255);
end;

end.
