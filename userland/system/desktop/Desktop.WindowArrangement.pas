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
  Arranging the windows from the taskbar's menu (checked on the host,
  tools/ShellTest): where each of Count windows' frames goes in a work
  area, logical units.

    cascade         two thirds of the area each, every one a title bar
                    lower and to the right of the one before
    stacked         one above another, the area's width each (a grid
                    with more columns past three)
    side by side    one beside another, the area's height each (a grid
                    with more rows past three)
}
unit Desktop.WindowArrangement;

{$mode objfpc}

interface

uses
  Drawing.Rectangles;

type
  TArrangement = (ArrangeCascade, ArrangeStacked, ArrangeSideBySide);
  TFrames = array of TRectangle;

{ The frames of Count windows arranged so in Area; Step is how far each
  cascaded window is from the one before. }
function ArrangeWindows(Arrangement: TArrangement; Count: LongInt; const Area: TRectangle; Step: LongInt): TFrames;

implementation

function Cascade(Count: LongInt; const Area: TRectangle; Step: LongInt): TFrames;
var
  Index: LongInt;
  Width: LongInt;
  Height: LongInt;
  Offset: LongInt;
  Room: LongInt;
begin
  Result := nil;
  SetLength(Result, Count);
  Width := RectangleWidth(Area) * 2 div 3;
  Height := RectangleHeight(Area) * 2 div 3;
  { The steps start again from the top left when they would leave the
    area. }
  Room := RectangleHeight(Area) - Height;
  if RectangleWidth(Area) - Width < Room then
    Room := RectangleWidth(Area) - Width;
  for Index := 0 to Count - 1 do
  begin
    Offset := Index * Step;
    if (Room > 0) and (Step > 0) then
      Offset := Offset mod (Room div Step * Step + Step);
    Result[Index] := MakeRectangle(Area.Left + Offset, Area.Top + Offset, Width, Height);
  end;
end;

{ Count windows in a grid of Columns x Rows cells filling Area, row by
  row; the last row's cells widen to take what is left. }
function Grid(Count, Columns: LongInt; const Area: TRectangle): TFrames;
var
  Rows: LongInt;
  Index: LongInt;
  Row: LongInt;
  Column: LongInt;
  InRow: LongInt;
  Left: LongInt;
  Top: LongInt;
begin
  Result := nil;
  SetLength(Result, Count);
  if Columns < 1 then
    Columns := 1;
  Rows := (Count + Columns - 1) div Columns;
  for Index := 0 to Count - 1 do
  begin
    Row := Index div Columns;
    Column := Index mod Columns;
    InRow := Columns;
    if Row = Rows - 1 then
      InRow := Count - Row * Columns;
    Left := Area.Left + RectangleWidth(Area) * Column div InRow;
    Top := Area.Top + RectangleHeight(Area) * Row div Rows;
    Result[Index] := MakeRectangle(Left, Top, Area.Left + RectangleWidth(Area) * (Column + 1) div InRow - Left,
      Area.Top + RectangleHeight(Area) * (Row + 1) div Rows - Top);
  end;
end;

function ArrangeWindows(Arrangement: TArrangement; Count: LongInt; const Area: TRectangle; Step: LongInt): TFrames;
var
  Lines: LongInt;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  case Arrangement of
    ArrangeCascade:
      Result := Cascade(Count, Area, Step);
    ArrangeStacked:
      begin
        { One column up to three; then as many columns as rows need. }
        Lines := 1;
        while Count > 3 * Lines do
          Inc(Lines);
        Result := Grid(Count, Lines, Area);
      end;
    ArrangeSideBySide:
      begin
        Lines := 1;
        while Count > 3 * Lines do
          Inc(Lines);
        Result := Grid(Count, (Count + Lines - 1) div Lines, Area);
      end;
  end;
end;

end.
