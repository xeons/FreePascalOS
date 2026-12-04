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
  Where the desktop's icons stand, in logical units from the top left of
  the part of the display the taskbar leaves (each point is an icon
  cell's top left).

  The cells are a grid in columns from the top left, as tall and wide as
  the icon size needs (a picture over two lines of its caption). With
  Auto arrange the icons fill the cells in their order, one after
  another. Otherwise each keeps the place the user gave it (kept in the
  settings under its key): on the grid's nearest free cell when Align to
  grid is on, exactly where it was put when it is off; icons with no
  place yet take the first free cells. Points outside the area are
  brought back into it.

  Plain logic, checked on the host (make shell-test).
}
unit Desktop.IconArrangement;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TIconPoint = record
    X: LongInt;
    Y: LongInt;
  end;
  TIconPoints = array of TIconPoint;

  TSavedPlace = record
    Key: string;
    X: LongInt;
    Y: LongInt;
  end;
  TSavedPlaces = array of TSavedPlace;

  TIconGrid = record
    { The area's size. }
    Width: LongInt;
    Height: LongInt;
    CellWidth: LongInt;
    CellHeight: LongInt;
    Rows: LongInt;
    Columns: LongInt;
  end;

const
  { Logical units: the room around the grid, a caption line, the icon
    sizes of View (small, medium, large) and the sizes Ctrl with the wheel
    goes through (the icon files' own sizes). }
  GridMargin = 4;
  CaptionLineHeight = 16;
  SmallDesktopIconSize = 16;
  MediumDesktopIconSize = 32;
  LargeDesktopIconSize = 48;
  DesktopIconSizes: array[0..7] of LongInt = (16, 20, 24, 32, 40, 48, 64, 96);

function IconPointOf(X, Y: LongInt): TIconPoint;
{ A cell's size for icons Size units across. }
procedure IconCellSize(Size: LongInt; out Width, Height: LongInt);
function MakeIconGrid(AreaWidth, AreaHeight, IconSize: LongInt): TIconGrid;
{ Cell Index's top left (columns first). }
function CellPoint(const Grid: TIconGrid; Index: LongInt): TIconPoint;
{ The cell nearest Point (its top left), any cell. }
function NearestCell(const Grid: TIconGrid; const Point: TIconPoint): LongInt;
function SnapToGrid(const Grid: TIconGrid; const Point: TIconPoint): TIconPoint;
{ Point moved into the area (a whole cell inside it). }
function KeepInArea(const Grid: TIconGrid; const Point: TIconPoint): TIconPoint;
{ The places of the icons Keys (in their order). }
function ArrangeIcons(const Keys: array of string; const Saved: TSavedPlaces; const Grid: TIconGrid;
  AutoArrange, AlignToGrid: Boolean): TIconPoints;
{ Saved places moved from one grid to another (the icon size changed):
  each keeps its column and row (free places their share of the cell). }
function RemapPlaces(const Saved: TSavedPlaces; const OldGrid, NewGrid: TIconGrid): TSavedPlaces;
{ The size Steps steps (Ctrl with the wheel) from Size among the icon
  files' sizes. }
function NextIconSize(Size, Steps: LongInt): LongInt;
{ Saved places: what is kept for Key (False if nothing), and setting it. }
function FindSavedPlace(const Saved: TSavedPlaces; const Key: string; out Point: TIconPoint): Boolean;
procedure SetSavedPlace(var Saved: TSavedPlaces; const Key: string; const Point: TIconPoint);
{ As a settings list, "X Y KEY" each, and back. }
function SavedPlacesToList(const Saved: TSavedPlaces): TStringArray;
function SavedPlacesFromList(const List: TStringArray): TSavedPlaces;

implementation

function IconPointOf(X, Y: LongInt): TIconPoint;
begin
  Result.X := X;
  Result.Y := Y;
end;

procedure IconCellSize(Size: LongInt; out Width, Height: LongInt);
begin
  Width := Size + 40;
  if Width < 76 then
    Width := 76;
  { The picture with room above and below it, two caption lines. }
  Height := 4 + Size + 4 + 2 * CaptionLineHeight + 4;
end;

function MakeIconGrid(AreaWidth, AreaHeight, IconSize: LongInt): TIconGrid;
begin
  Result.Width := AreaWidth;
  Result.Height := AreaHeight;
  IconCellSize(IconSize, Result.CellWidth, Result.CellHeight);
  Result.Rows := (AreaHeight - 2 * GridMargin) div Result.CellHeight;
  if Result.Rows < 1 then
    Result.Rows := 1;
  Result.Columns := (AreaWidth - 2 * GridMargin) div Result.CellWidth;
  if Result.Columns < 1 then
    Result.Columns := 1;
end;

function CellPoint(const Grid: TIconGrid; Index: LongInt): TIconPoint;
begin
  Result := IconPointOf(GridMargin + (Index div Grid.Rows) * Grid.CellWidth,
    GridMargin + (Index mod Grid.Rows) * Grid.CellHeight);
end;

function NearestCell(const Grid: TIconGrid; const Point: TIconPoint): LongInt;
var
  Column: LongInt;
  Row: LongInt;
begin
  Column := (Point.X - GridMargin + Grid.CellWidth div 2) div Grid.CellWidth;
  Row := (Point.Y - GridMargin + Grid.CellHeight div 2) div Grid.CellHeight;
  if Column < 0 then
    Column := 0;
  if Row < 0 then
    Row := 0;
  if Row >= Grid.Rows then
    Row := Grid.Rows - 1;
  if Column >= Grid.Columns then
    Column := Grid.Columns - 1;
  Result := Column * Grid.Rows + Row;
end;

function SnapToGrid(const Grid: TIconGrid; const Point: TIconPoint): TIconPoint;
begin
  Result := CellPoint(Grid, NearestCell(Grid, Point));
end;

function KeepInArea(const Grid: TIconGrid; const Point: TIconPoint): TIconPoint;
begin
  Result := Point;
  if Result.X > Grid.Width - Grid.CellWidth then
    Result.X := Grid.Width - Grid.CellWidth;
  if Result.Y > Grid.Height - Grid.CellHeight then
    Result.Y := Grid.Height - Grid.CellHeight;
  if Result.X < 0 then
    Result.X := 0;
  if Result.Y < 0 then
    Result.Y := 0;
end;

function FindSavedPlace(const Saved: TSavedPlaces; const Key: string; out Point: TIconPoint): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Saved) do
    if Saved[Index].Key = Key then
    begin
      Point := IconPointOf(Saved[Index].X, Saved[Index].Y);
      Exit(True);
    end;
  Point := IconPointOf(0, 0);
  Result := False;
end;

procedure SetSavedPlace(var Saved: TSavedPlaces; const Key: string; const Point: TIconPoint);
var
  Index: LongInt;
begin
  for Index := 0 to High(Saved) do
    if Saved[Index].Key = Key then
    begin
      Saved[Index].X := Point.X;
      Saved[Index].Y := Point.Y;
      Exit;
    end;
  Index := Length(Saved);
  SetLength(Saved, Index + 1);
  Saved[Index].Key := Key;
  Saved[Index].X := Point.X;
  Saved[Index].Y := Point.Y;
end;

type
  TCellUse = array of Boolean;

{ The free cell nearest Wanted, or the first cell past the grid's when
  every one is taken. }
function NearestFreeCell(const Grid: TIconGrid; const Used: TCellUse; const Wanted: TIconPoint): LongInt;
var
  Index: LongInt;
  Point: TIconPoint;
  Distance: Int64;
  Best: Int64;
begin
  Result := -1;
  Best := High(Int64);
  for Index := 0 to High(Used) do
    if not Used[Index] then
    begin
      Point := CellPoint(Grid, Index);
      Distance := Sqr(Int64(Point.X - Wanted.X)) + Sqr(Int64(Point.Y - Wanted.Y));
      if Distance < Best then
      begin
        Best := Distance;
        Result := Index;
      end;
    end;
  if Result < 0 then
    Result := Length(Used);
end;

function FirstFreeCell(const Used: TCellUse): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Used) do
    if not Used[Index] then
      Exit(Index);
  Result := Length(Used);
end;

procedure UseCell(var Used: TCellUse; Cell: LongInt);
var
  Old: LongInt;
  Index: LongInt;
begin
  if Cell >= Length(Used) then
  begin
    Old := Length(Used);
    SetLength(Used, Cell + 1);
    for Index := Old to Cell do
      Used[Index] := False;
  end;
  Used[Cell] := True;
end;

function ArrangeIcons(const Keys: array of string; const Saved: TSavedPlaces; const Grid: TIconGrid;
  AutoArrange, AlignToGrid: Boolean): TIconPoints;
var
  Used: TCellUse;
  Placed: array of Boolean;
  Index: LongInt;
  Cell: LongInt;
  Point: TIconPoint;
begin
  Result := nil;
  SetLength(Result, Length(Keys));
  if AutoArrange then
  begin
    for Index := 0 to High(Keys) do
      Result[Index] := CellPoint(Grid, Index);
    Exit;
  end;
  Used := nil;
  SetLength(Used, Grid.Rows * Grid.Columns);
  for Index := 0 to High(Used) do
    Used[Index] := False;
  Placed := nil;
  SetLength(Placed, Length(Keys));
  { Those with a place first, in their order. }
  for Index := 0 to High(Keys) do
  begin
    Placed[Index] := FindSavedPlace(Saved, Keys[Index], Point);
    if not Placed[Index] then
      Continue;
    Point := KeepInArea(Grid, Point);
    if AlignToGrid then
    begin
      Cell := NearestCell(Grid, Point);
      if (Cell < Length(Used)) and Used[Cell] then
        Cell := NearestFreeCell(Grid, Used, Point);
      UseCell(Used, Cell);
      Result[Index] := CellPoint(Grid, Cell);
    end
    else
    begin
      Result[Index] := Point;
      UseCell(Used, NearestCell(Grid, Point));
    end;
  end;
  { Then the new ones, in the first free cells. }
  for Index := 0 to High(Keys) do
    if not Placed[Index] then
    begin
      Cell := FirstFreeCell(Used);
      UseCell(Used, Cell);
      Result[Index] := CellPoint(Grid, Cell);
    end;
end;

function RemapPlaces(const Saved: TSavedPlaces; const OldGrid, NewGrid: TIconGrid): TSavedPlaces;
var
  Index: LongInt;
begin
  Result := Copy(Saved, 0, Length(Saved));
  if (OldGrid.CellWidth = NewGrid.CellWidth) and (OldGrid.CellHeight = NewGrid.CellHeight) then
    Exit;
  for Index := 0 to High(Result) do
  begin
    Result[Index].X := GridMargin + Round((Saved[Index].X - GridMargin) / OldGrid.CellWidth * NewGrid.CellWidth);
    Result[Index].Y := GridMargin + Round((Saved[Index].Y - GridMargin) / OldGrid.CellHeight * NewGrid.CellHeight);
  end;
end;

function NextIconSize(Size, Steps: LongInt): LongInt;
var
  Index: LongInt;
  Nearest: LongInt;
begin
  Nearest := 0;
  for Index := 0 to High(DesktopIconSizes) do
    if Abs(DesktopIconSizes[Index] - Size) < Abs(DesktopIconSizes[Nearest] - Size) then
      Nearest := Index;
  Index := Nearest + Steps;
  if Index < 0 then
    Index := 0;
  if Index > High(DesktopIconSizes) then
    Index := High(DesktopIconSizes);
  Result := DesktopIconSizes[Index];
end;

function SavedPlacesToList(const Saved: TSavedPlaces): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Saved));
  for Index := 0 to High(Saved) do
    Result[Index] := IntToStr(Saved[Index].X) + ' ' + IntToStr(Saved[Index].Y) + ' ' + Saved[Index].Key;
end;

function SavedPlacesFromList(const List: TStringArray): TSavedPlaces;
var
  Index: LongInt;
  Text: string;
  First: LongInt;
  Second: LongInt;
  X: LongInt;
  Y: LongInt;
  Count: LongInt;
begin
  Result := nil;
  Count := 0;
  SetLength(Result, Length(List));
  for Index := 0 to High(List) do
  begin
    Text := List[Index];
    First := Pos(' ', Text);
    if First = 0 then
      Continue;
    Second := Pos(' ', Copy(Text, First + 1, Length(Text))) + First;
    if Second = First then
      Continue;
    if not TryStrToInt(Copy(Text, 1, First - 1), X) or
       not TryStrToInt(Copy(Text, First + 1, Second - First - 1), Y) then
      Continue;
    Result[Count].X := X;
    Result[Count].Y := Y;
    Result[Count].Key := Copy(Text, Second + 1, Length(Text));
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

end.
