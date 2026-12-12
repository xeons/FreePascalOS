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
  Absolutely positioned boxes (CSS 2.2 10.3.7, 10.6.4).

  They are laid out after their containing block (the padding box of
  the nearest positioned block ancestor, the viewport for fixed boxes)
  has its size, each by Web.Layout.PositionedPlacement, or, when it is
  anchored (CSS Anchor Positioning 1), by Web.Layout.AnchoredBoxes.
}
unit Web.Layout.Positioned;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

{ Lays out the boxes of List, whose containing block is Container. }
procedure LayoutPositionedBoxes(Container: TLayoutBox; List: TPositionedList; const Input: TLayoutInput);
{ Lays out the boxes of List in a containing block given as a rectangle
  relative to Reference's border box (a positioned inline box's, CSS 2.2
  10.1: from its first fragment's padding edges to its last's). }
procedure LayoutPositionedBoxesInRectangle(Reference: TLayoutBox; RectangleX, RectangleY, RectangleWidth,
  RectangleHeight: Single; List: TPositionedList; const Input: TLayoutInput);

implementation

uses
  Web.Layout.Anchors, Web.Layout.AnchorStyles, Web.Layout.AnchoredBoxes, Web.Layout.PositionedPlacement;

procedure LayoutOne(Container: TLayoutBox; OriginX, OriginY, ContainingWidth, ContainingHeight: Single;
  Box: TLayoutBox; const Input: TLayoutInput);
var
  Containing: TContainingRectangle;
  Insets: TPlacedInsets;
begin
  RestoreElementStyle(Box);
  if UsesAnchorPositioning(Box.Style) then
  begin
    Containing.Container := Container;
    Containing.OriginX := OriginX;
    Containing.OriginY := OriginY;
    Containing.Width := ContainingWidth;
    Containing.Height := ContainingHeight;
    LayoutAnchoredBox(Containing, Box, Input);
  end
  else
  begin
    Exclude(Box.Flags, bfAnchorHidden);
    PlaceBox(Container, OriginX, OriginY, ContainingWidth, ContainingHeight, Box, Input, StyleAlignment(Box.Style),
      Insets);
  end;
end;

procedure LayoutPositionedBoxesInRectangle(Reference: TLayoutBox; RectangleX, RectangleY, RectangleWidth,
  RectangleHeight: Single; List: TPositionedList; const Input: TLayoutInput);
var
  Index: Integer;
begin
  Index := 0;
  { The list can grow while it is worked through (nested boxes). }
  while Index < List.Count do
  begin
    LayoutOne(Reference, RectangleX, RectangleY, RectangleWidth, RectangleHeight, List.Boxes[Index], Input);
    Inc(Index);
  end;
end;

procedure LayoutPositionedBoxes(Container: TLayoutBox; List: TPositionedList; const Input: TLayoutInput);
begin
  if Container.Kind = bkViewport then
    LayoutPositionedBoxesInRectangle(Container, 0, 0, Container.Width, Container.Height, List, Input)
  else
    LayoutPositionedBoxesInRectangle(Container, Container.Border[sideLeft], Container.Border[sideTop],
      Container.Width - Container.Border[sideLeft] - Container.Border[sideRight],
      Container.Height - Container.Border[sideTop] - Container.Border[sideBottom], List, Input);
end;

end.
