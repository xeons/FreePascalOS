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
  Where a menu goes on the screen, and how far a long one is scrolled.

  A menu stays inside the work area of the display it opens on (what
  the taskbar leaves of it). It is first moved as menus are: a context
  menu that has no room below its point opens above it, one with no
  room to the right opens to the left; a drop-down that has no room
  below its heading opens above it; a submenu that has no room to the
  right of its parent opens to the left, and one that has no room below
  its item moves up. A menu taller than the room it is given is cut to
  that room and scrolls (Scrolls): its items move under arrows at its
  top and bottom (ClampMenuScroll, ScrollToShow).

  Logical units or pixels alike, as long as they are the same for
  everything. Built on nothing but the runtime and rectangles, so it is
  checked on the host.
}
unit Controls.MenuPlacement;

{$mode objfpc}

interface

uses
  Drawing.Rectangles;

type
  TMenuPlacement = record
    Left: LongInt;
    Top: LongInt;
    { The menu's height: its own, or the room it was cut to. }
    Height: LongInt;
    { It was cut: its items scroll. }
    Scrolls: Boolean;
  end;

{ A menu Width x Height opened at (X, Y), a context menu: its top left
  there, else above or left of the point, else moved to fit. }
function PlaceMenuAtPoint(X, Y, Width, Height: LongInt; const WorkArea: TRectangle): TMenuPlacement;
{ A menu opened from Box (a menu bar's heading, a button): below it, its
  left edge with Box's, else above it (PreferAbove: above first, as a
  menu from a taskbar's button). Without room either way it takes the
  larger side and scrolls. }
function PlaceMenuFromBox(const Box: TRectangle; Width, Height: LongInt; PreferAbove: Boolean;
  const WorkArea: TRectangle): TMenuPlacement;
{ A submenu whose parent menu runs from ParentLeft to ParentRight across,
  its top at Top (its first item level with the item it opened from):
  to the right of its parent, else to the left, moved up to fit below. }
function PlaceSubmenu(ParentLeft, ParentRight, Top, Width, Height: LongInt;
  const WorkArea: TRectangle): TMenuPlacement;

{ Offset (how far the items are scrolled) kept between 0 and as far as
  the last item at the bottom of a view ViewHeight high; ContentHeight is
  all of the items. }
function ClampMenuScroll(Offset, ContentHeight, ViewHeight: LongInt): LongInt;
{ Offset changed as little as shows the item from ItemTop to ItemBottom
  (content coordinates) whole in the view. }
function ScrollToShow(Offset, ItemTop, ItemBottom, ViewHeight: LongInt): LongInt;

implementation

{ Across: Left if the menu fits from there, else ending at FlipRight,
  else moved to fit. }
function PlaceAcross(Left, FlipRight, Width: LongInt; const WorkArea: TRectangle): LongInt;
begin
  if Left + Width <= WorkArea.Right then
    Result := Left
  else if FlipRight - Width >= WorkArea.Left then
    Result := FlipRight - Width
  else
    Result := WorkArea.Right - Width;
  if Result < WorkArea.Left then
    Result := WorkArea.Left;
end;

{ Down, moved up as far as it must be and cut to the work area. }
procedure FitDown(var Placement: TMenuPlacement; const WorkArea: TRectangle);
begin
  if Placement.Height > RectangleHeight(WorkArea) then
  begin
    Placement.Height := RectangleHeight(WorkArea);
    Placement.Scrolls := True;
  end;
  if Placement.Top + Placement.Height > WorkArea.Bottom then
    Placement.Top := WorkArea.Bottom - Placement.Height;
  if Placement.Top < WorkArea.Top then
    Placement.Top := WorkArea.Top;
end;

function PlaceMenuAtPoint(X, Y, Width, Height: LongInt; const WorkArea: TRectangle): TMenuPlacement;
begin
  Result.Left := PlaceAcross(X, X, Width, WorkArea);
  Result.Height := Height;
  Result.Scrolls := False;
  if Y + Height <= WorkArea.Bottom then
    Result.Top := Y
  else if Y - Height >= WorkArea.Top then
    Result.Top := Y - Height
  else
    Result.Top := Y;
  FitDown(Result, WorkArea);
end;

function PlaceMenuFromBox(const Box: TRectangle; Width, Height: LongInt; PreferAbove: Boolean;
  const WorkArea: TRectangle): TMenuPlacement;
var
  RoomBelow: LongInt;
  RoomAbove: LongInt;
  GoesAbove: Boolean;
begin
  Result.Left := PlaceAcross(Box.Left, Box.Right, Width, WorkArea);
  Result.Height := Height;
  Result.Scrolls := False;
  RoomBelow := WorkArea.Bottom - Box.Bottom;
  RoomAbove := Box.Top - WorkArea.Top;
  if PreferAbove then
    GoesAbove := (Height <= RoomAbove) or ((Height > RoomBelow) and (RoomAbove >= RoomBelow))
  else
    GoesAbove := (Height > RoomBelow) and ((Height <= RoomAbove) or (RoomAbove > RoomBelow));
  if GoesAbove then
  begin
    if Height > RoomAbove then
    begin
      Result.Height := RoomAbove;
      Result.Scrolls := True;
    end;
    Result.Top := Box.Top - Result.Height;
  end
  else
  begin
    if Height > RoomBelow then
    begin
      Result.Height := RoomBelow;
      Result.Scrolls := True;
    end;
    Result.Top := Box.Bottom;
  end;
  { A box off the work area (no room either side): inside it anyway. }
  if Result.Height <= 0 then
  begin
    Result.Top := Box.Bottom;
    Result.Height := Height;
    Result.Scrolls := False;
  end;
  FitDown(Result, WorkArea);
end;

function PlaceSubmenu(ParentLeft, ParentRight, Top, Width, Height: LongInt;
  const WorkArea: TRectangle): TMenuPlacement;
begin
  Result.Left := PlaceAcross(ParentRight, ParentLeft, Width, WorkArea);
  Result.Top := Top;
  Result.Height := Height;
  Result.Scrolls := False;
  FitDown(Result, WorkArea);
end;

function ClampMenuScroll(Offset, ContentHeight, ViewHeight: LongInt): LongInt;
begin
  Result := Offset;
  if Result > ContentHeight - ViewHeight then
    Result := ContentHeight - ViewHeight;
  if Result < 0 then
    Result := 0;
end;

function ScrollToShow(Offset, ItemTop, ItemBottom, ViewHeight: LongInt): LongInt;
begin
  Result := Offset;
  if ItemBottom > Result + ViewHeight then
    Result := ItemBottom - ViewHeight;
  if ItemTop < Result then
    Result := ItemTop;
end;

end.
