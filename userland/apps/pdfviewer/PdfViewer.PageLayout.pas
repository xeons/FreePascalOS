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
  Where the pages go in the PDF viewer's view: plain arithmetic in
  pixels, apart from the control.

  Continuous: every page below the one before, centred across. Single
  page: only the current page. Two-up: pages side by side in pairs
  (1 and 2, 3 and 4...), the pairs below each other. A gap is kept
  round and between the pages; the content is at least as wide as the
  view, so narrow pages stay centred.

  The fits: the zoom (pixels per point) at which the widest page (or
  pair) fills the view's width, or at which the current page (or its
  pair) fits whole in the view.
}
unit PdfViewer.PageLayout;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles;

type
  TPageViewMode = (ViewContinuous, ViewSinglePage, ViewTwoUp);
  TZoomMode = (ZoomFitWidth, ZoomFitPage, ZoomCustom);

  { A page's size in points as shown (turned). }
  TPageExtent = record
    Width: Double;
    Height: Double;
  end;
  TPageExtents = array of TPageExtent;

  TPageRectangles = array of TRectangle;

  TPageArrangement = record
    { Each page's place in the content (empty when not shown). }
    Pages: TPageRectangles;
    ContentWidth: LongInt;
    ContentHeight: LongInt;
  end;

{ Places the pages at Scale pixels per point, Gap pixels apart and from
  the edges; Current is the page shown in single page mode. }
function ArrangePages(const Extents: TPageExtents; Scale: Double; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, Gap: LongInt): TPageArrangement;
{ The scale at which the widest page (pair) fills ViewWidth. }
function FitWidthScale(const Extents: TPageExtents; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, Gap: LongInt): Double;
{ The scale at which page Current (and its pair) fits the view whole. }
function FitPageScale(const Extents: TPageExtents; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, ViewHeight, Gap: LongInt): Double;
{ The first page of the pair Page is in (two-up), or Page. }
function FirstOfRow(Mode: TPageViewMode; Page: LongInt): LongInt;
{ The page shown at content line Y (the nearest when Y is in a gap). }
function PageAtLine(const Arrangement: TPageArrangement; Y: LongInt): LongInt;
{ The page whose place holds (X, Y), -1 if none. }
function PageAtPoint(const Arrangement: TPageArrangement; X, Y: LongInt): LongInt;

implementation

uses
  Math;

const
  SmallestScale = 0.02;

function FirstOfRow(Mode: TPageViewMode; Page: LongInt): LongInt;
begin
  if Mode = ViewTwoUp then
    Result := Page - Page mod 2
  else
    Result := Page;
end;

{ The pages of the row starting at First: one, or two in two-up. }
function RowEnd(const Extents: TPageExtents; Mode: TPageViewMode; First: LongInt): LongInt;
begin
  Result := First;
  if (Mode = ViewTwoUp) and (First + 1 <= High(Extents)) then
    Result := First + 1;
end;

function RowWidth(const Extents: TPageExtents; Mode: TPageViewMode; First: LongInt): Double;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := First to RowEnd(Extents, Mode, First) do
    Result := Result + Extents[Index].Width;
end;

function RowHeight(const Extents: TPageExtents; Mode: TPageViewMode; First: LongInt): Double;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := First to RowEnd(Extents, Mode, First) do
    Result := Max(Result, Extents[Index].Height);
end;

function ArrangePages(const Extents: TPageExtents; Scale: Double; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, Gap: LongInt): TPageArrangement;
var
  First, Last, Index, Top, Left, RowPixels, Widest, Height, Width: LongInt;
  Step: LongInt;
begin
  Result.Pages := nil;
  SetLength(Result.Pages, Length(Extents));
  for Index := 0 to High(Extents) do
    Result.Pages[Index] := MakeRectangle(0, 0, 0, 0);
  Result.ContentWidth := ViewWidth;
  Result.ContentHeight := 0;
  if Length(Extents) = 0 then
    Exit;
  Current := EnsureRange(Current, 0, High(Extents));
  { The widest row first, so every row can be centred. }
  Widest := 0;
  Step := 1;
  if Mode = ViewTwoUp then
    Step := 2;
  First := 0;
  while First <= High(Extents) do
  begin
    if (Mode <> ViewSinglePage) or (First = Current) then
    begin
      RowPixels := 0;
      for Index := First to RowEnd(Extents, Mode, First) do
        RowPixels := RowPixels + Max(1, Round(Extents[Index].Width * Scale));
      RowPixels := RowPixels + (RowEnd(Extents, Mode, First) - First) * Gap;
      Widest := Max(Widest, RowPixels);
    end;
    Inc(First, Step);
  end;
  Result.ContentWidth := Max(ViewWidth, Widest + 2 * Gap);
  Top := Gap;
  First := 0;
  while First <= High(Extents) do
  begin
    if (Mode <> ViewSinglePage) or (First = Current) then
    begin
      Last := RowEnd(Extents, Mode, First);
      RowPixels := 0;
      for Index := First to Last do
        RowPixels := RowPixels + Max(1, Round(Extents[Index].Width * Scale));
      RowPixels := RowPixels + (Last - First) * Gap;
      Left := (Result.ContentWidth - RowPixels) div 2;
      Height := Max(1, Round(RowHeight(Extents, Mode, First) * Scale));
      for Index := First to Last do
      begin
        Width := Max(1, Round(Extents[Index].Width * Scale));
        Result.Pages[Index] := MakeRectangle(Left, Top + (Height - Max(1, Round(Extents[Index].Height * Scale))) div 2,
          Width, Max(1, Round(Extents[Index].Height * Scale)));
        Left := Left + Width + Gap;
      end;
      Top := Top + Height + Gap;
    end;
    Inc(First, Step);
  end;
  Result.ContentHeight := Top;
end;

function FitWidthScale(const Extents: TPageExtents; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, Gap: LongInt): Double;
var
  First, Step: LongInt;
  Widest: Double;
  Room: LongInt;
begin
  Result := 1;
  if Length(Extents) = 0 then
    Exit;
  Widest := 0;
  { A pixel a page spare: each page's width is rounded. }
  Room := ViewWidth - 2 * Gap - 1;
  if Mode = ViewSinglePage then
    Widest := Extents[EnsureRange(Current, 0, High(Extents))].Width
  else
  begin
    Step := 1;
    if Mode = ViewTwoUp then
    begin
      Step := 2;
      Room := Room - Gap - 1;
    end;
    First := 0;
    while First <= High(Extents) do
    begin
      Widest := Max(Widest, RowWidth(Extents, Mode, First));
      Inc(First, Step);
    end;
  end;
  if Widest > 0 then
    Result := Max(SmallestScale, Room / Widest);
end;

function FitPageScale(const Extents: TPageExtents; Mode: TPageViewMode; Current: LongInt;
  ViewWidth, ViewHeight, Gap: LongInt): Double;
var
  First: LongInt;
  Width, Height: Double;
  Room: LongInt;
begin
  Result := 1;
  if Length(Extents) = 0 then
    Exit;
  First := FirstOfRow(Mode, EnsureRange(Current, 0, High(Extents)));
  Width := RowWidth(Extents, Mode, First);
  Height := RowHeight(Extents, Mode, First);
  { A pixel a page spare: each page's width is rounded. }
  Room := ViewWidth - 2 * Gap - (RowEnd(Extents, Mode, First) - First) * (Gap + 1) - 1;
  if (Width <= 0) or (Height <= 0) then
    Exit;
  Result := Max(SmallestScale, Min(Room / Width, (ViewHeight - 2 * Gap - 1) / Height));
end;

function PageAtLine(const Arrangement: TPageArrangement; Y: LongInt): LongInt;
var
  Index: LongInt;
  Distance, Best: Int64;
  Box: TRectangle;
begin
  Result := -1;
  Best := High(Int64);
  for Index := 0 to High(Arrangement.Pages) do
  begin
    Box := Arrangement.Pages[Index];
    if RectangleIsEmpty(Box) then
      Continue;
    if (Y >= Box.Top) and (Y < Box.Bottom) then
      Exit(Index);
    if Y < Box.Top then
      Distance := Box.Top - Y
    else
      Distance := Y - Box.Bottom + 1;
    if Distance < Best then
    begin
      Best := Distance;
      Result := Index;
    end;
  end;
end;

function PageAtPoint(const Arrangement: TPageArrangement; X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Arrangement.Pages) do
    if not RectangleIsEmpty(Arrangement.Pages[Index]) and RectangleContainsPoint(Arrangement.Pages[Index], X, Y) then
      Exit(Index);
  Result := -1;
end;

end.
