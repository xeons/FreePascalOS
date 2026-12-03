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
  The arithmetic of turned and mirrored controls, apart from them so it
  is checked on the host.

  A control drawn along one direction is painted as if it lay left to
  right, Length long and Breadth across (Controls.OrientedPainting). In
  a control Width x Height that stands upright (Vertical) the painting's
  length runs down; Flipped, it runs the other way (right to left, or
  bottom up). PaintingPoint turns a point of the control into the
  painting's; ControlRectangle a rectangle of the painting into the
  control's.

  Mirroring for right-to-left reading (MirrorRectangle,
  MirrorHorizontalAlignment) puts a child's place, or a text's
  alignment, at the other side of the space it is in.

  Tabs along a side (TTabSide): the strip of tabs and the pages' place
  in a box (TabStripRectangle, TabPageRectangle), the tabs running
  across the top or the bottom, down the left or the right.
}
unit Controls.Orientation;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles;

type
  TTabSide = (TabSideTop, TabSideBottom, TabSideLeft, TabSideRight);

{ The painting's length and breadth for a control Width x Height. }
procedure OrientedSize(Width, Height: LongInt; Vertical: Boolean; out Length, Breadth: LongInt);
{ Point (X, Y) of the control in the painting (X along, Y across). }
function PaintingPoint(X, Y, Width, Height: LongInt; Vertical, Flipped: Boolean): TPoint;
{ Where Rectangle of the painting lies in the control. }
function ControlRectangle(const Rectangle: TRectangle; Width, Height: LongInt; Vertical, Flipped: Boolean): TRectangle;
{ Rectangle (within Area) moved to the mirror place across Area. }
function MirrorRectangle(const Rectangle, Area: TRectangle): TRectangle;
{ The strip Thickness pixels deep along Side of Box, and what is left. }
function TabStripRectangle(const Box: TRectangle; Side: TTabSide; Thickness: LongInt): TRectangle;
function TabPageRectangle(const Box: TRectangle; Side: TTabSide; Thickness: LongInt): TRectangle;
{ Whether tabs on Side run down rather than across. }
function TabSideIsVertical(Side: TTabSide): Boolean;

implementation

procedure OrientedSize(Width, Height: LongInt; Vertical: Boolean; out Length, Breadth: LongInt);
begin
  if Vertical then
  begin
    Length := Height;
    Breadth := Width;
  end
  else
  begin
    Length := Width;
    Breadth := Height;
  end;
end;

function PaintingPoint(X, Y, Width, Height: LongInt; Vertical, Flipped: Boolean): TPoint;
var
  Length: LongInt;
  Breadth: LongInt;
begin
  OrientedSize(Width, Height, Vertical, Length, Breadth);
  if Vertical then
    Result := MakePoint(Y, X)
  else
    Result := MakePoint(X, Y);
  if Flipped then
    Result.X := Length - 1 - Result.X;
end;

function ControlRectangle(const Rectangle: TRectangle; Width, Height: LongInt; Vertical, Flipped: Boolean): TRectangle;
var
  Length: LongInt;
  Breadth: LongInt;
  Along: TRectangle;
begin
  OrientedSize(Width, Height, Vertical, Length, Breadth);
  Along := Rectangle;
  if Flipped then
  begin
    Along.Left := Length - Rectangle.Right;
    Along.Right := Length - Rectangle.Left;
  end;
  if Vertical then
  begin
    Result.Left := Along.Top;
    Result.Right := Along.Bottom;
    Result.Top := Along.Left;
    Result.Bottom := Along.Right;
  end
  else
    Result := Along;
end;

function MirrorRectangle(const Rectangle, Area: TRectangle): TRectangle;
begin
  Result := Rectangle;
  Result.Left := Area.Left + Area.Right - Rectangle.Right;
  Result.Right := Area.Left + Area.Right - Rectangle.Left;
end;

function TabStripRectangle(const Box: TRectangle; Side: TTabSide; Thickness: LongInt): TRectangle;
begin
  Result := Box;
  case Side of
    TabSideTop: Result.Bottom := Box.Top + Thickness;
    TabSideBottom: Result.Top := Box.Bottom - Thickness;
    TabSideLeft: Result.Right := Box.Left + Thickness;
    TabSideRight: Result.Left := Box.Right - Thickness;
  end;
end;

function TabPageRectangle(const Box: TRectangle; Side: TTabSide; Thickness: LongInt): TRectangle;
begin
  Result := Box;
  case Side of
    TabSideTop: Result.Top := Box.Top + Thickness;
    TabSideBottom: Result.Bottom := Box.Bottom - Thickness;
    TabSideLeft: Result.Left := Box.Left + Thickness;
    TabSideRight: Result.Right := Box.Right - Thickness;
  end;
  if Result.Right < Result.Left then
    Result.Right := Result.Left;
  if Result.Bottom < Result.Top then
    Result.Bottom := Result.Top;
end;

function TabSideIsVertical(Side: TTabSide): Boolean;
begin
  Result := Side in [TabSideLeft, TabSideRight];
end;

end.
