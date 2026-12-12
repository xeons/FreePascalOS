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
  The offset of a sticky box along one axis (CSS Positioned Layout 3,
  3.4), apart from the display list so that whoever moves a sticky
  layer (the browser, from what the renderer told it) works it out the
  same way: the box keeps its insets from the scrollport's edges, never
  leaving the limits of its containing block. The start inset wins over
  the end one.
}
unit Web.Paint.StickyAxis;

{$mode objfpc}
{$H+}

interface

{ The offset of a box at Start, Size long, whose margin box must stay
  between LimitStart and LimitEnd, for a scrollport at PortStart,
  PortSize long; HasStart/HasEnd: the insets that are not auto. }
function StickyAxisOffset(Start, Size, LimitStart, LimitEnd: Double; HasStart, HasEnd: Boolean; InsetStart,
  InsetEnd, PortStart, PortSize: Double): Double;

implementation

function StickyAxisOffset(Start, Size, LimitStart, LimitEnd: Double; HasStart, HasEnd: Boolean; InsetStart,
  InsetEnd, PortStart, PortSize: Double): Double;
var
  Wanted: Double;
begin
  Result := 0;
  if HasEnd then
  begin
    { Keep the end edge at least InsetEnd inside the scrollport's end,
      but not above the limit's start. }
    Wanted := (PortStart + PortSize - InsetEnd) - (Start + Size);
    if Wanted < 0 then
    begin
      if Start + Wanted < LimitStart then
        Wanted := LimitStart - Start;
      if Wanted < 0 then
        Result := Wanted;
    end;
  end;
  if HasStart then
  begin
    Wanted := (PortStart + InsetStart) - Start;
    if Wanted > 0 then
    begin
      if Start + Size + Wanted > LimitEnd then
        Wanted := LimitEnd - (Start + Size);
      if Wanted > 0 then
        Result := Wanted;
    end;
  end;
end;

end.
