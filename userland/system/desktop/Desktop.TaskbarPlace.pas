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
  Where the taskbar is, and where what opens from it goes: menus,
  thumbnails, the calendar, the volume control and the other pop-ups
  open on the side of the taskbar facing the screen, next to what they
  open from (above it on a taskbar along the bottom, below it along the
  top, beside it along the left or right), and stay on the display.
  Screen positions are logical units of the desktop.
}
unit Desktop.TaskbarPlace;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Desktop.TaskbarOptions;

var
  { The taskbar's edge and its rectangle on the screen now. }
  TaskbarEdge: TTaskbarEdge = EdgeBottom;
  TaskbarBounds: TRectangle;

{ The top left of a pop-up Width x Height opening from Anchor (the part
  of the taskbar it opens from, screen logical units). }
procedure PlaceNextToTaskbar(const Anchor: TRectangle; Width, Height: LongInt; out Left, Top: LongInt);
{ The same from a point on the taskbar. }
procedure PlaceNextToTaskbarAt(X, Y: LongInt; Width, Height: LongInt; out Left, Top: LongInt);

implementation

uses
  Windowing.Displays;

const
  { Logical units between the taskbar and a pop-up. }
  Spacing = 2;

procedure PlaceNextToTaskbar(const Anchor: TRectangle; Width, Height: LongInt; out Left, Top: LongInt);
var
  Middle: LongInt;
begin
  case TaskbarEdge of
    EdgeBottom, EdgeTop:
      begin
        Middle := (Anchor.Left + Anchor.Right) div 2;
        Left := Middle - Width div 2;
        if TaskbarEdge = EdgeBottom then
          Top := TaskbarBounds.Top - Height - Spacing
        else
          Top := TaskbarBounds.Bottom + Spacing;
      end;
  else
    Middle := (Anchor.Top + Anchor.Bottom) div 2;
    Top := Middle - Height div 2;
    if TaskbarEdge = EdgeLeft then
      Left := TaskbarBounds.Right + Spacing
    else
      Left := TaskbarBounds.Left - Width - Spacing;
  end;
  KeepOnDisplay(Left, Top, Width, Height);
end;

procedure PlaceNextToTaskbarAt(X, Y: LongInt; Width, Height: LongInt; out Left, Top: LongInt);
begin
  PlaceNextToTaskbar(MakeRectangle(X, Y, 1, 1), Width, Height, Left, Top);
end;

end.
