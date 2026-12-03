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
  Where the child windows of an MDI area go (Controls.MdiArea), apart
  from them so it is checked on the host.

  Tiling (TileRectangles) splits the area into a grid of as many cells
  as there are windows: side by side (columns) or one under another
  (rows) first; the last row or column takes what is left so every
  window gets one. Cascading (CascadeRectangles) puts each window a
  title bar's height down and to the right of the one before, starting
  again at the top left when the next would leave the area, each as
  large as the area less the room the cascade needs (and at least a
  minimum). Arranging icons (IconRectangles) lines minimized windows up
  along the bottom of the area, from the left, a row above the last
  when a row is full.
}
unit Controls.MdiArrangement;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles;

type
  TMdiRectangles = array of TRectangle;

{ Count cells of Area; Horizontal: windows side by side first. }
function TileRectangles(const Area: TRectangle; Count: LongInt; Horizontal: Boolean): TMdiRectangles;
{ Count windows cascading from Area's top left by Step pixels, each at
  least MinimumWidth x MinimumHeight. }
function CascadeRectangles(const Area: TRectangle; Count, Step, MinimumWidth, MinimumHeight: LongInt): TMdiRectangles;
{ Count minimized windows IconWidth x IconHeight along Area's bottom. }
function IconRectangles(const Area: TRectangle; Count, IconWidth, IconHeight: LongInt): TMdiRectangles;

implementation

function TileRectangles(const Area: TRectangle; Count: LongInt; Horizontal: Boolean): TMdiRectangles;
var
  Lines: LongInt;
  PerLine: LongInt;
  Line: LongInt;
  InLine: LongInt;
  Index: LongInt;
  LineCount: LongInt;
  Width: LongInt;
  Height: LongInt;
  Cells: LongInt;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  SetLength(Result, Count);
  { As near a square grid as the count allows: so many windows a line,
    the lines that takes. }
  PerLine := 1;
  while PerLine * PerLine < Count do
    Inc(PerLine);
  Lines := (Count + PerLine - 1) div PerLine;
  Width := RectangleWidth(Area);
  Height := RectangleHeight(Area);
  Index := 0;
  for Line := 0 to Lines - 1 do
  begin
    Cells := PerLine;
    if Line = Lines - 1 then
      Cells := Count - Index;
    for InLine := 0 to Cells - 1 do
    begin
      LineCount := Cells;
      if Horizontal then
        { Lines are rows; windows side by side in each. }
        Result[Index] := MakeRectangle(Area.Left + Width * InLine div LineCount, Area.Top + Height * Line div Lines,
          Width * (InLine + 1) div LineCount - Width * InLine div LineCount,
          Height * (Line + 1) div Lines - Height * Line div Lines)
      else
        Result[Index] := MakeRectangle(Area.Left + Width * Line div Lines, Area.Top + Height * InLine div LineCount,
          Width * (Line + 1) div Lines - Width * Line div Lines,
          Height * (InLine + 1) div LineCount - Height * InLine div LineCount);
      Inc(Index);
    end;
  end;
end;

function CascadeRectangles(const Area: TRectangle; Count, Step, MinimumWidth, MinimumHeight: LongInt): TMdiRectangles;
var
  Index: LongInt;
  Room: LongInt;
  Width: LongInt;
  Height: LongInt;
  Offset: LongInt;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  SetLength(Result, Count);
  if Step < 1 then
    Step := 1;
  { How many steps fit before a window would leave the area. }
  Room := Count - 1;
  Width := RectangleWidth(Area) - Room * Step;
  Height := RectangleHeight(Area) - Room * Step;
  if Width < MinimumWidth then
    Width := MinimumWidth;
  if Height < MinimumHeight then
    Height := MinimumHeight;
  Offset := 0;
  for Index := 0 to Count - 1 do
  begin
    if (Area.Left + Offset + Width > Area.Right) or (Area.Top + Offset + Height > Area.Bottom) then
      Offset := 0;
    Result[Index] := MakeRectangle(Area.Left + Offset, Area.Top + Offset, Width, Height);
    Offset := Offset + Step;
  end;
end;

function IconRectangles(const Area: TRectangle; Count, IconWidth, IconHeight: LongInt): TMdiRectangles;
var
  Index: LongInt;
  PerRow: LongInt;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  SetLength(Result, Count);
  PerRow := RectangleWidth(Area) div IconWidth;
  if PerRow < 1 then
    PerRow := 1;
  for Index := 0 to Count - 1 do
    Result[Index] := MakeRectangle(Area.Left + (Index mod PerRow) * IconWidth,
      Area.Bottom - (Index div PerRow + 1) * IconHeight, IconWidth, IconHeight);
end;

end.
