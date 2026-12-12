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
  position: sticky (CSS Positioned Layout 3, 3.4): the offset that keeps
  a sticky box's border box at its insets from the edges of its scroll
  container's scrollport while its containing block is in view, never
  pushing its margin box out of the containing block.

  The builder (Web.Paint.Builder) gathers each sticky box's constraints
  (Web.Paint.DisplayList's TStickyRun). Inside an inner scroll container
  the scroll offset is known when the list is built and the offset is
  applied then; under the viewport it depends on the scroll offset at
  painting time, so painting, hit testing and the web view compute it
  from the run with StickyOffset (each axis: Web.Paint.StickyAxis).
}
unit Web.Paint.Sticky;

{$mode objfpc}
{$H+}

interface

uses
  Web.Paint.DisplayList;

{ The offset of a sticky box whose border box is at (X, Y, Width,
  Height) in the coordinates of the run, with the scrollport at
  (PortX, PortY, PortWidth, PortHeight) in the same coordinates. }
procedure StickyOffset(constref Run: TStickyRun; X, Y, Width, Height: Single; PortX, PortY, PortWidth,
  PortHeight: Single; out OffsetX, OffsetY: Single);

implementation

uses
  Web.Paint.StickyAxis;

procedure StickyOffset(constref Run: TStickyRun; X, Y, Width, Height: Single; PortX, PortY, PortWidth,
  PortHeight: Single; out OffsetX, OffsetY: Single);
begin
  OffsetX := StickyAxisOffset(X, Width, Run.LimitLeft, Run.LimitRight, Run.HasLeft, Run.HasRight, Run.InsetLeft,
    Run.InsetRight, PortX, PortWidth);
  OffsetY := StickyAxisOffset(Y, Height, Run.LimitTop, Run.LimitBottom, Run.HasTop, Run.HasBottom, Run.InsetTop,
    Run.InsetBottom, PortY, PortHeight);
end;

end.
