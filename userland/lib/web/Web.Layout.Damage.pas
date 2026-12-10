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
  Where a box draws: the bounds, in document CSS pixels, of the ink of a
  box and everything below it, so that a change of style that touches
  nothing but painting (an animated background or opacity, a colour, a
  spinner turning) repaints only that part of the viewport.

  The walk adds each box's border box at the offset it is drawn at
  (relative positions, the scroll offsets of the scroll containers it
  is in), its in-flow content's extent (the text of its lines), and how
  far its drawing reaches past them: shadows, the outline, glyphs
  overhanging their line by up to the font size. Below a box that clips
  its overflow nothing reaches past its border box. The result goes
  through the paint transforms of the box and its ancestors.

  The answer is "not known" (the whole viewport is repainted) when the
  box or one below or above it is fixed or sticky (drawn at an offset of
  the moment), when one below it has a filter or a paint transform of
  its own, or when the subtree is too large to be worth walking.
}
unit Web.Layout.Damage;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes;

type
  TDamageRectangle = record
    Left, Top, Right, Bottom: Single;
  end;
  TDamageRectangleArray = array of TDamageRectangle;

{ The bounds of Box's ink and its descendants', False when they cannot
  be told (see above). }
function BoxInkBounds(Box: TLayoutBox; out Bounds: TDamageRectangle): Boolean;
{ A rectangle covering both. }
function UniteDamage(const A, B: TDamageRectangle): TDamageRectangle;

implementation

uses
  Math, Css.ComputedStyle, Css.ComputedValues, Css.PropertyIds, Css.Keywords, Css.Values, Web.Layout.Values,
  Web.Layout.Transforms;

const
  { Larger subtrees are not walked: they are repainted whole. }
  MaximumWalkedBoxes = 2000;

type
  TInkWalk = record
    Bounds: TDamageRectangle;
    Visited: Integer;
    Known: Boolean;
  end;

function UniteDamage(const A, B: TDamageRectangle): TDamageRectangle;
begin
  Result.Left := Min(A.Left, B.Left);
  Result.Top := Min(A.Top, B.Top);
  Result.Right := Max(A.Right, B.Right);
  Result.Bottom := Max(A.Bottom, B.Bottom);
end;

{ How far the shadows of a box-shadow or text-shadow list reach past
  what casts them. }
function ShadowReach(Style: TCssComputedStyle; Id: TCssPropertyId): Single;
var
  Value: PCssComputedValue;
  Shadow, Item: TCssValue;
  Index, Part, Lengths: Integer;
  Offsets, Blur, Spread: Single;
begin
  Result := 0;
  Value := Style.Value(Id);
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  for Index := 0 to Value^.Data.Count - 1 do
  begin
    if Value^.Data.Kind = vkList then
      Shadow := Value^.Data.Items[Index]
    else
      Shadow := Value^.Data;
    Offsets := 0;
    Blur := 0;
    Spread := 0;
    Lengths := 0;
    for Part := 0 to Shadow.Count - 1 do
    begin
      Item := Shadow.Items[Part];
      if Item.Kind in [vkDimension, vkNumber] then
      begin
        case Lengths of
          0, 1: Offsets := Max(Offsets, Abs(Item.Number));
          2: Blur := Abs(Item.Number);
          3: Spread := Abs(Item.Number);
        end;
        Inc(Lengths);
      end;
    end;
    Result := Max(Result, Offsets + Blur + Spread);
    if Value^.Data.Kind <> vkList then
      Break;
  end;
end;

function HasFilter(Style: TCssComputedStyle): Boolean;
var
  Value: PCssComputedValue;
begin
  Value := Style.Value(cpFilter);
  Result := (Value^.Kind = cvValue) and (Value^.Data <> nil) and not Value^.Data.IsKeyword(kwNone);
end;

{ How far a box's own drawing reaches past its border box and content. }
function OwnReach(Box: TLayoutBox): Single;
var
  Style: TCssComputedStyle;
begin
  Style := Box.Style;
  Result := Max(ShadowReach(Style, cpBoxShadow), ShadowReach(Style, cpTextShadow));
  if not KeywordIn(Style.Keyword(cpOutlineStyle), [kwNone, kwHidden]) then
    Result := Max(Result, Style.Value(cpOutlineWidth)^.Number + Max(0, LengthOf(Style, cpOutlineOffset, 0)));
  { Glyphs overhang their line boxes; a font size covers them. }
  if Box.Inline <> nil then
    Result := Result + Style.Value(cpFontSize)^.Number;
end;

procedure AddRectangle(var Walk: TInkWalk; Left, Top, Right, Bottom: Single);
var
  Added: TDamageRectangle;
begin
  Added.Left := Left;
  Added.Top := Top;
  Added.Right := Right;
  Added.Bottom := Bottom;
  if Walk.Visited = 1 then
    Walk.Bounds := Added
  else
    Walk.Bounds := UniteDamage(Walk.Bounds, Added);
end;

{ Box's ink and its subtree's; OriginX, OriginY: where the border box of
  the box its position is relative to is drawn. }
procedure WalkInk(var Walk: TInkWalk; Box: TLayoutBox; OriginX, OriginY: Single; IsTop: Boolean);
var
  Child: TLayoutBox;
  X, Y, Reach, Right, Bottom, ChildOriginX, ChildOriginY: Single;
begin
  if not Walk.Known then
    Exit;
  if Box.Kind = bkText then
    Exit;
  Inc(Walk.Visited);
  if (Walk.Visited > MaximumWalkedBoxes) or ([bfFixed, bfSticky] * Box.Flags <> []) or
    ((Box.Style <> nil) and HasFilter(Box.Style)) or
    (not IsTop and (Box.Style <> nil) and HasPaintTransform(Box.Style)) then
  begin
    Walk.Known := False;
    Exit;
  end;
  if Box.Kind = bkInline then
  begin
    { Its fragments are in its container's lines (counted there); the
      boxes inside it are placed relative to that container too. }
    ChildOriginX := OriginX;
    ChildOriginY := OriginY;
  end
  else
  begin
    X := OriginX + Box.X + Box.RelativeX;
    Y := OriginY + Box.Y + Box.RelativeY;
    Reach := 0;
    if Box.Style <> nil then
      Reach := OwnReach(Box);
    Right := X + Box.Width;
    Bottom := Y + Box.Height;
    if not (bfClipsOverflow in Box.Flags) then
    begin
      if Box.ContentRight > NoDescendantExtent then
        Right := Max(Right, X + Box.ContentRight);
      if Box.ContentBottom > NoDescendantExtent then
        Bottom := Max(Bottom, Y + Box.ContentBottom);
    end;
    AddRectangle(Walk, X - Reach, Y - Reach, Right + Reach, Bottom + Reach);
    { What is inside a box that clips (or scrolls) stays within it. }
    if [bfClipsOverflow, bfScrollContainer] * Box.Flags <> [] then
      Exit;
    ChildOriginX := X;
    ChildOriginY := Y;
  end;
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    WalkInk(Walk, Child, ChildOriginX, ChildOriginY, False);
    Child := Child.NextSibling;
  end;
end;

{ Where the border box of the box Box is placed relative to is drawn;
  False when an ancestor is drawn at an offset of the moment (fixed,
  sticky). }
function ParentOrigin(Box: TLayoutBox; out OriginX, OriginY: Single): Boolean;
var
  Current: TLayoutBox;
begin
  OriginX := 0;
  OriginY := 0;
  Current := Box.Parent;
  while Current <> nil do
  begin
    if [bfFixed, bfSticky] * Current.Flags <> [] then
      Exit(False);
    if Current.Kind <> bkInline then
    begin
      OriginX := OriginX + Current.X + Current.RelativeX;
      OriginY := OriginY + Current.Y + Current.RelativeY;
      if (bfScrollContainer in Current.Flags) and (Current.Kind <> bkViewport) then
      begin
        OriginX := OriginX - Current.ScrollX;
        OriginY := OriginY - Current.ScrollY;
      end;
    end;
    Current := Current.Parent;
  end;
  Result := True;
end;

function BoxInkBounds(Box: TLayoutBox; out Bounds: TDamageRectangle): Boolean;
var
  Walk: TInkWalk;
  OriginX, OriginY, X, Y, Width, Height: Single;
begin
  Bounds := Default(TDamageRectangle);
  { An inline box or text is drawn in its container's lines. }
  while (Box <> nil) and (Box.Kind in [bkInline, bkText, bkLineBreak]) do
    Box := Box.Parent;
  if (Box = nil) or (Box.Kind = bkViewport) then
    Exit(False);
  if not ParentOrigin(Box, OriginX, OriginY) then
    Exit(False);
  Walk := Default(TInkWalk);
  Walk.Known := True;
  WalkInk(Walk, Box, OriginX, OriginY, True);
  if not Walk.Known or (Walk.Visited = 0) then
    Exit(False);
  X := Walk.Bounds.Left;
  Y := Walk.Bounds.Top;
  Width := Walk.Bounds.Right - Walk.Bounds.Left;
  Height := Walk.Bounds.Bottom - Walk.Bounds.Top;
  TransformRectangle(Box, X, Y, Width, Height);
  Bounds.Left := X;
  Bounds.Top := Y;
  Bounds.Right := X + Width;
  Bounds.Bottom := Y + Height;
  Result := True;
end;

end.
