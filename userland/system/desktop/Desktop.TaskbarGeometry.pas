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
  Where the taskbar goes on its display and what it leaves to the
  windows (checked on the host, tools/ShellTest), in logical units.

  Along the bottom or the top it is a row (or rows) thick and the
  display's width; along the left or right it is a column's width (or
  several) and the display's height. Hidden away (auto-hide) all but
  HiddenSliver of it is off the display, and it keeps nothing of the
  work area; otherwise its strip is kept out of it. A drag of the
  taskbar to near another edge of the display moves it there.
}
unit Desktop.TaskbarGeometry;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Desktop.TaskbarOptions;

const
  { Logical units: a row's height, a column's width (small icons and
    not), what stays on the display of a hidden taskbar. }
  RowThickness = 30;
  SmallRowThickness = 24;
  ColumnThickness = 64;
  SmallColumnThickness = 48;
  HiddenSliver = 2;

{ How thick the taskbar is with Options. }
function TaskbarThickness(const Options: TTaskbarOptions): LongInt;
{ The taskbar's rectangle on Display (Hidden: slid away). }
function TaskbarRectangle(const Display: TRectangle; Edge: TTaskbarEdge; Thickness: LongInt;
  Hidden: Boolean): TRectangle;
{ What Display leaves to windows with the taskbar on it (auto-hidden:
  all of it). }
function WorkAreaBeside(const Display: TRectangle; Edge: TTaskbarEdge; Thickness: LongInt;
  AutoHide: Boolean): TRectangle;
{ The edge of Display nearest (X, Y): where a dragged taskbar goes. }
function NearestEdge(const Display: TRectangle; X, Y: LongInt): TTaskbarEdge;
{ The rows (or columns) a taskbar dragged to Size thick has, 1 to
  MaximumRows. }
function RowsForThickness(const Options: TTaskbarOptions; Size: LongInt): LongInt;

implementation

function UnitThickness(const Options: TTaskbarOptions): LongInt;
begin
  if IsHorizontal(Options.Edge) then
  begin
    if Options.SmallIcons then
      Result := SmallRowThickness
    else
      Result := RowThickness;
  end
  else if Options.SmallIcons then
    Result := SmallColumnThickness
  else
    Result := ColumnThickness;
end;

function TaskbarThickness(const Options: TTaskbarOptions): LongInt;
var
  Rows: LongInt;
begin
  Rows := Options.Rows;
  if Rows < 1 then
    Rows := 1;
  if Rows > MaximumRows then
    Rows := MaximumRows;
  Result := Rows * UnitThickness(Options);
end;

function TaskbarRectangle(const Display: TRectangle; Edge: TTaskbarEdge; Thickness: LongInt;
  Hidden: Boolean): TRectangle;
var
  Shown: LongInt;
begin
  Shown := Thickness;
  if Hidden then
    Shown := HiddenSliver;
  case Edge of
    EdgeBottom:
      Result := MakeRectangle(Display.Left, Display.Bottom - Shown, RectangleWidth(Display), Thickness);
    EdgeTop:
      Result := MakeRectangle(Display.Left, Display.Top - Thickness + Shown, RectangleWidth(Display), Thickness);
    EdgeLeft:
      Result := MakeRectangle(Display.Left - Thickness + Shown, Display.Top, Thickness, RectangleHeight(Display));
  else
    Result := MakeRectangle(Display.Right - Shown, Display.Top, Thickness, RectangleHeight(Display));
  end;
end;

function WorkAreaBeside(const Display: TRectangle; Edge: TTaskbarEdge; Thickness: LongInt;
  AutoHide: Boolean): TRectangle;
begin
  Result := Display;
  if AutoHide then
    Exit;
  case Edge of
    EdgeBottom:
      Result.Bottom := Result.Bottom - Thickness;
    EdgeTop:
      Result.Top := Result.Top + Thickness;
    EdgeLeft:
      Result.Left := Result.Left + Thickness;
    EdgeRight:
      Result.Right := Result.Right - Thickness;
  end;
end;

function NearestEdge(const Display: TRectangle; X, Y: LongInt): TTaskbarEdge;
var
  Width: Int64;
  Height: Int64;
  FromLeft: Int64;
  FromTop: Int64;
  Distances: array[TTaskbarEdge] of Int64;
  Edge: TTaskbarEdge;
begin
  Width := RectangleWidth(Display);
  Height := RectangleHeight(Display);
  if (Width <= 0) or (Height <= 0) then
    Exit(EdgeBottom);
  FromLeft := X - Display.Left;
  FromTop := Y - Display.Top;
  { Compared as fractions of the display, so a wide display does not
    favour its top and bottom. }
  Distances[EdgeLeft] := FromLeft * Height;
  Distances[EdgeRight] := (Width - FromLeft) * Height;
  Distances[EdgeTop] := FromTop * Width;
  Distances[EdgeBottom] := (Height - FromTop) * Width;
  Result := EdgeBottom;
  for Edge := Low(TTaskbarEdge) to High(TTaskbarEdge) do
    if Distances[Edge] < Distances[Result] then
      Result := Edge;
end;

function RowsForThickness(const Options: TTaskbarOptions; Size: LongInt): LongInt;
var
  Step: LongInt;
begin
  Step := UnitThickness(Options);
  Result := (Size + Step div 2) div Step;
  if Result < 1 then
    Result := 1;
  if Result > MaximumRows then
    Result := MaximumRows;
end;

end.
