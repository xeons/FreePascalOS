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
  Rounded window corners, composed: before a window with round corners
  is drawn, the back buffer's pixels under its four corner squares
  (what is behind it, already composed) are kept; after it is drawn
  (frame, surface and outline), each pixel of those squares becomes
  what was behind mixed with the window by how much of the pixel the
  rounded shape covers (a quarter circle of the radius, sampled 8 by 8
  within each pixel). So a corner's edge is anti-aliased over whatever
  lies behind it, the desktop or another window, and what the window
  drew outside its shape never shows.

  A pixel outside the damage is neither drawn nor changed: the kept
  pixel and the drawn one are the same, and so is their mix.
}
unit Server.WindowCorners;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Server.Windows;

type
  TKeptCorners = record
    Radius: LongInt;
    { Each corner's square on the buffer (top left, top right, bottom
      left, bottom right; buffer pixels, the canvas's origin added)
      and where it was cut to the buffer. }
    Squares: array[0..3] of TRectangle;
    Kept: array[0..3] of TRectangle;
    Pixels: array of LongWord;
  end;

{ Keeps what is behind the window's corners (nothing if they are
  square). }
procedure KeepWindowCorners(const Canvas: TCanvas; Window: TServerWindow; out Corners: TKeptCorners);
{ Mixes the drawn window with what was kept, by the corners' coverage. }
procedure BlendWindowCorners(const Canvas: TCanvas; const Corners: TKeptCorners);

implementation

uses
  Drawing.Colors,
  Drawing.Surfaces,
  Server.WindowShapes;

const
  Samples = 8;
  { Radii up to this have their coverage kept, made once. }
  MaximumKeptRadius = 64;

type
  TCoverage = array of Byte;

var
  CoverageByRadius: array[1..MaximumKeptRadius] of TCoverage;

{ The coverage of the top left corner's square, Radius by Radius pixels:
  how much of each pixel is inside the circle round (Radius, Radius). }
function MakeCoverage(Radius: LongInt): TCoverage;
var
  Row: LongInt;
  Column: LongInt;
  SampleRow: LongInt;
  SampleColumn: LongInt;
  Inside: LongInt;
  X: Double;
  Y: Double;
begin
  Result := nil;
  SetLength(Result, Radius * Radius);
  for Row := 0 to Radius - 1 do
    for Column := 0 to Radius - 1 do
    begin
      Inside := 0;
      for SampleRow := 0 to Samples - 1 do
        for SampleColumn := 0 to Samples - 1 do
        begin
          X := Column + (SampleColumn + 0.5) / Samples - Radius;
          Y := Row + (SampleRow + 0.5) / Samples - Radius;
          if X * X + Y * Y <= Radius * Radius then
            Inc(Inside);
        end;
      Result[Row * Radius + Column] := Byte((Inside * 255 + Samples * Samples div 2) div (Samples * Samples));
    end;
end;

function CoverageFor(Radius: LongInt): TCoverage;
begin
  if Radius > MaximumKeptRadius then
    Exit(MakeCoverage(Radius));
  if CoverageByRadius[Radius] = nil then
    CoverageByRadius[Radius] := MakeCoverage(Radius);
  Result := CoverageByRadius[Radius];
end;

procedure KeepWindowCorners(const Canvas: TCanvas; Window: TServerWindow; out Corners: TKeptCorners);
var
  Frame: TRectangle;
  Radius: LongInt;
  Buffer: TRectangle;
  Corner: LongInt;
  Y: LongInt;
  Width: LongInt;
  Square: TRectangle;
begin
  Corners.Radius := WindowCornerRadius(Window);
  Corners.Pixels := nil;
  if Corners.Radius <= 0 then
    Exit;
  Radius := Corners.Radius;
  Frame := OffsetRectangle(FrameRectangle(Window), Canvas.OriginX, Canvas.OriginY);
  Corners.Squares[0] := MakeRectangle(Frame.Left, Frame.Top, Radius, Radius);
  Corners.Squares[1] := MakeRectangle(Frame.Right - Radius, Frame.Top, Radius, Radius);
  Corners.Squares[2] := MakeRectangle(Frame.Left, Frame.Bottom - Radius, Radius, Radius);
  Corners.Squares[3] := MakeRectangle(Frame.Right - Radius, Frame.Bottom - Radius, Radius, Radius);
  Buffer := MakeRectangle(0, 0, Canvas.Surface.Width, Canvas.Surface.Height);
  SetLength(Corners.Pixels, 4 * Radius * Radius);
  for Corner := 0 to 3 do
  begin
    Square := Corners.Squares[Corner];
    if not IntersectRectangles(Square, Buffer, Corners.Kept[Corner]) then
    begin
      Corners.Kept[Corner] := MakeRectangle(0, 0, 0, 0);
      Continue;
    end;
    Width := RectangleWidth(Corners.Kept[Corner]);
    for Y := Corners.Kept[Corner].Top to Corners.Kept[Corner].Bottom - 1 do
      Move(SurfaceLine(Canvas.Surface, Y)[Corners.Kept[Corner].Left],
        Corners.Pixels[Corner * Radius * Radius + (Y - Square.Top) * Radius + Corners.Kept[Corner].Left - Square.Left],
        Width * SizeOf(LongWord));
  end;
end;

procedure BlendWindowCorners(const Canvas: TCanvas; const Corners: TKeptCorners);
var
  Coverage: TCoverage;
  Radius: LongInt;
  Corner: LongInt;
  X: LongInt;
  Y: LongInt;
  Row: LongInt;
  Column: LongInt;
  Line: PLongWord;
  Weight: Byte;
  Behind: LongWord;
  Square: TRectangle;
begin
  Radius := Corners.Radius;
  if Radius <= 0 then
    Exit;
  Coverage := CoverageFor(Radius);
  for Corner := 0 to 3 do
  begin
    Square := Corners.Squares[Corner];
    for Y := Corners.Kept[Corner].Top to Corners.Kept[Corner].Bottom - 1 do
    begin
      Line := SurfaceLine(Canvas.Surface, Y);
      Row := Y - Square.Top;
      { The bottom corners are the top ones upside down. }
      if Corner >= 2 then
        Row := Radius - 1 - Row;
      for X := Corners.Kept[Corner].Left to Corners.Kept[Corner].Right - 1 do
      begin
        Column := X - Square.Left;
        { The right corners are the left ones mirrored. }
        if Odd(Corner) then
          Column := Radius - 1 - Column;
        Weight := Coverage[Row * Radius + Column];
        if Weight = 255 then
          Continue;
        Behind := Corners.Pixels[Corner * Radius * Radius + (Y - Square.Top) * Radius + X - Square.Left];
        if Weight = 0 then
          Line[X] := Behind
        else
          Line[X] := MixColors(Behind, Line[X], Weight);
      end;
    end;
  end;
end;

end.
