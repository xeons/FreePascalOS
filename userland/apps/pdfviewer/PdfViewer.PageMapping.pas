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
  Between a page's spaces and the view's pixels.

  libpdf gives three kinds of places: page space (PDF's own, y up: links
  and destinations), the text space of Pdf.TextExtraction (the device
  space of PageMatrix at scale 1 and no extra turn: points from the top
  left of the crop box, y down) and the device space a page is rendered
  in (PageMatrix at the view's scale and turn). A TPageMapping holds
  the matrices from the first two to the view, where the page's top
  left is at (Left, Top), and back.
}
unit PdfViewer.PageMapping;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Renderer;

type
  TPageMapping = record
    PageToView: TPdfMatrix;
    ViewToPage: TPdfMatrix;
    TextToView: TPdfMatrix;
    ViewToText: TPdfMatrix;
  end;

function MapPage(Page: TPdfPage; Scale: Double; Rotation, Left, Top: LongInt): TPageMapping;
{ The box round a text quad, in view pixels. }
function TextQuadToView(const Mapping: TPageMapping; const Quad: TGlyphQuad): TRectangle;
{ The box round a page space rectangle, in view pixels. }
function PageRectangleToView(const Mapping: TPageMapping; const Area: TPdfRectangle): TRectangle;
function ViewToPagePoint(const Mapping: TPageMapping; X, Y: LongInt): TPdfPoint;
function ViewToTextPoint(const Mapping: TPageMapping; X, Y: LongInt): TPdfPoint;
function PageToViewPoint(const Mapping: TPageMapping; X, Y: Double): TPdfPoint;

implementation

uses
  Math;

function MapPage(Page: TPdfPage; Scale: Double; Rotation, Left, Top: LongInt): TPageMapping;
var
  Width, Height: LongInt;
  Device, TextDevice, PageFromText: TPdfMatrix;
begin
  Device := PageMatrix(Page, Scale, Rotation, Width, Height);
  Device := MultiplyMatrices(Device, PdfMatrix(1, 0, 0, 1, Left, Top));
  Result.PageToView := Device;
  if not InvertMatrix(Device, Result.ViewToPage) then
    Result.ViewToPage := IdentityMatrix;
  TextDevice := PageMatrix(Page, 1, 0, Width, Height);
  if not InvertMatrix(TextDevice, PageFromText) then
    PageFromText := IdentityMatrix;
  Result.TextToView := MultiplyMatrices(PageFromText, Device);
  if not InvertMatrix(Result.TextToView, Result.ViewToText) then
    Result.ViewToText := IdentityMatrix;
end;

function BoxRound(const Points: array of TPdfPoint): TRectangle;
var
  Index: LongInt;
  MinimumX, MinimumY, MaximumX, MaximumY: Double;
begin
  MinimumX := Points[0].X;
  MaximumX := Points[0].X;
  MinimumY := Points[0].Y;
  MaximumY := Points[0].Y;
  for Index := 1 to High(Points) do
  begin
    MinimumX := Min(MinimumX, Points[Index].X);
    MaximumX := Max(MaximumX, Points[Index].X);
    MinimumY := Min(MinimumY, Points[Index].Y);
    MaximumY := Max(MaximumY, Points[Index].Y);
  end;
  Result.Left := Floor(MinimumX);
  Result.Top := Floor(MinimumY);
  Result.Right := Ceil(MaximumX);
  Result.Bottom := Ceil(MaximumY);
end;

function TextQuadToView(const Mapping: TPageMapping; const Quad: TGlyphQuad): TRectangle;
var
  Points: array[0..3] of TPdfPoint;
  Index: LongInt;
begin
  for Index := 0 to 3 do
    Points[Index] := ApplyMatrix(Mapping.TextToView, Quad[Index].X, Quad[Index].Y);
  Result := BoxRound(Points);
end;

function PageRectangleToView(const Mapping: TPageMapping; const Area: TPdfRectangle): TRectangle;
var
  Points: array[0..3] of TPdfPoint;
begin
  Points[0] := ApplyMatrix(Mapping.PageToView, Area.Left, Area.Bottom);
  Points[1] := ApplyMatrix(Mapping.PageToView, Area.Right, Area.Bottom);
  Points[2] := ApplyMatrix(Mapping.PageToView, Area.Right, Area.Top);
  Points[3] := ApplyMatrix(Mapping.PageToView, Area.Left, Area.Top);
  Result := BoxRound(Points);
end;

function ViewToPagePoint(const Mapping: TPageMapping; X, Y: LongInt): TPdfPoint;
begin
  Result := ApplyMatrix(Mapping.ViewToPage, X + 0.5, Y + 0.5);
end;

function ViewToTextPoint(const Mapping: TPageMapping; X, Y: LongInt): TPdfPoint;
begin
  Result := ApplyMatrix(Mapping.ViewToText, X + 0.5, Y + 0.5);
end;

function PageToViewPoint(const Mapping: TPageMapping; X, Y: Double): TPdfPoint;
begin
  Result := ApplyMatrix(Mapping.PageToView, X, Y);
end;

end.
