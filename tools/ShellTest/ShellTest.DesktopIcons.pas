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
  The desktop's icons: sorting (the system's icons first, folders, then
  by the key in natural order), the grid and where icons stand (auto
  arranged, kept places on the grid or free, new icons in free cells,
  collisions, places kept in the settings), the icon sizes Ctrl with
  the wheel steps through, and what a drop does.
}
unit ShellTest.DesktopIcons;

{$mode objfpc}
{$H+}

interface

procedure CheckDesktopSorting;
procedure CheckIconArrangement;
procedure CheckDesktopDrops;

implementation

uses
  SysUtils,
  Classes,
  Controls.DragData,
  Desktop.DesktopItems,
  Desktop.IconArrangement,
  Desktop.DropRules,
  ShellTest.Checks;

function MakeItem(Kind: TDesktopItemKind; const Caption: string; Size: QWord; Time: Int64;
  const TypeText: string): TDesktopItem;
begin
  Result := Default(TDesktopItem);
  Result.Kind := Kind;
  Result.Caption := Caption;
  Result.Key := FileItemKey(Caption);
  if Kind <= High(TSystemIcon) then
    Result.Key := SystemItemKey(Kind);
  Result.SizeInBytes := Size;
  Result.ModificationTime := Time;
  Result.TypeText := TypeText;
end;

function Captions(const Items: TDesktopItems): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Items) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + Items[Index].Caption;
  end;
end;

procedure CheckDesktopSorting;
var
  Items: TDesktopItems;
begin
  Items := nil;
  Insert(MakeItem(DesktopItemFile, 'notes 10.txt', 300, 50, 'Text document'), Items, Length(Items));
  Insert(MakeItem(DesktopItemFile, 'notes 2.txt', 100, 70, 'Text document'), Items, Length(Items));
  Insert(MakeItem(DesktopItemTrash, 'Recycle bin', 0, 0, 'System folder'), Items, Length(Items));
  Insert(MakeItem(DesktopItemFolder, 'Work', 0, 10, 'Folder'), Items, Length(Items));
  Insert(MakeItem(DesktopItemFile, 'Apple.png', 200, 60, 'PNG picture'), Items, Length(Items));
  Insert(MakeItem(DesktopItemComputer, 'Computer', 0, 0, 'System folder'), Items, Length(Items));
  SortDesktopItems(Items, SortByName);
  CheckText('desktop: by name, the system first, folders, natural order', Captions(Items),
    'Computer,Recycle bin,Work,Apple.png,notes 2.txt,notes 10.txt');
  SortDesktopItems(Items, SortBySize);
  CheckText('desktop: by size', Captions(Items), 'Computer,Recycle bin,Work,notes 2.txt,Apple.png,notes 10.txt');
  SortDesktopItems(Items, SortByDate);
  CheckText('desktop: by date, the newest first', Captions(Items),
    'Computer,Recycle bin,Work,notes 2.txt,Apple.png,notes 10.txt');
  SortDesktopItems(Items, SortByType);
  CheckText('desktop: by type, then name', Captions(Items),
    'Computer,Recycle bin,Work,Apple.png,notes 2.txt,notes 10.txt');
  Check('desktop: sort keys by name', (SortKeyOfName('date') = SortByDate) and (SortKeyOfName('junk') = SortByName));
end;

function SamePoint(const Point: TIconPoint; X, Y: LongInt): Boolean;
begin
  Result := (Point.X = X) and (Point.Y = Y);
end;

procedure CheckIconArrangement;
var
  Grid: TIconGrid;
  Points: TIconPoints;
  Saved: TSavedPlaces;
  Back: TSavedPlaces;
  Width: LongInt;
  Height: LongInt;
  Point: TIconPoint;
begin
  IconCellSize(32, Width, Height);
  CheckNumber('icons: a medium cell 76 wide', Width, 76);
  CheckNumber('icons: a medium cell holds two caption lines', Height, 4 + 32 + 4 + 2 * CaptionLineHeight + 4);
  Grid := MakeIconGrid(1280, 760, 32);
  CheckNumber('icons: rows that fit', Grid.Rows, (760 - 2 * GridMargin) div Height);
  Check('icons: the second cell is under the first', SamePoint(CellPoint(Grid, 1), GridMargin, GridMargin + Height));
  Check('icons: a column filled, the next', SamePoint(CellPoint(Grid, Grid.Rows), GridMargin + Width, GridMargin));
  Points := ArrangeIcons(['a', 'b', 'c'], nil, Grid, True, True);
  Check('icons: auto arranged in order', SamePoint(Points[2], GridMargin, GridMargin + 2 * Height));
  Saved := nil;
  SetSavedPlace(Saved, 'b', IconPointOf(400, 300));
  Points := ArrangeIcons(['a', 'b', 'c'], Saved, Grid, False, True);
  Check('icons: a kept place goes to the nearest cell', SamePoint(Points[1], SnapToGrid(Grid, IconPointOf(400,
    300)).X, SnapToGrid(Grid, IconPointOf(400, 300)).Y));
  Check('icons: new ones take the first free cells', SamePoint(Points[0], GridMargin, GridMargin) and
    SamePoint(Points[2], GridMargin, GridMargin + Height));
  Points := ArrangeIcons(['a', 'b', 'c'], Saved, Grid, False, False);
  Check('icons: off the grid, exactly where put', SamePoint(Points[1], 400, 300));
  SetSavedPlace(Saved, 'c', IconPointOf(402, 301));
  Points := ArrangeIcons(['a', 'b', 'c'], Saved, Grid, False, True);
  Check('icons: two on one cell, the second goes next to it', not SamePoint(Points[1], Points[2].X, Points[2].Y)
    and (Abs(Points[2].X - Points[1].X) + Abs(Points[2].Y - Points[1].Y) <= Width + Height));
  SetSavedPlace(Saved, 'a', IconPointOf(5000, -40));
  Points := ArrangeIcons(['a'], Saved, Grid, False, False);
  Check('icons: a place outside comes back in', (Points[0].X = 1280 - Width) and (Points[0].Y = 0));
  Back := SavedPlacesFromList(SavedPlacesToList(Saved));
  Check('icons: places kept as a list', (Length(Back) = 3) and FindSavedPlace(Back, 'c', Point) and
    SamePoint(Point, 402, 301));
  Back := SavedPlacesFromList(['12 4 file:My notes.txt', 'junk', '1 x file:bad']);
  Check('icons: a key with spaces, broken entries left out', (Length(Back) = 1) and
    (Back[0].Key = 'file:My notes.txt') and (Back[0].X = 12) and (Back[0].Y = 4));
  Saved := nil;
  SetSavedPlace(Saved, 'x', CellPoint(Grid, Grid.Rows + 2));
  Back := RemapPlaces(Saved, Grid, MakeIconGrid(1280, 760, 16));
  Check('icons: another size keeps the column and row', SamePoint(IconPointOf(Back[0].X, Back[0].Y),
    CellPoint(MakeIconGrid(1280, 760, 16),
    1 * MakeIconGrid(1280, 760, 16).Rows + 2).X, CellPoint(MakeIconGrid(1280, 760, 16), 2).Y));
  CheckNumber('icons: Ctrl+wheel up from medium', NextIconSize(32, 1), 40);
  CheckNumber('icons: Ctrl+wheel down from medium', NextIconSize(32, -1), 24);
  CheckNumber('icons: never above the largest file size', NextIconSize(96, 3), 96);
  CheckNumber('icons: never below the smallest', NextIconSize(16, -2), 16);
end;

procedure CheckDesktopDrops;
var
  Paths: TStringList;
begin
  Check('drops: no key, same volume moves', DesktopDropEffect(DropOnDesktop, True, False, False, False) = DropMove);
  Check('drops: no key, another volume copies', DesktopDropEffect(DropOnFolder, False, False, False, False) =
    DropCopy);
  Check('drops: Ctrl copies', DesktopDropEffect(DropOnDesktop, True, True, False, False) = DropCopy);
  Check('drops: Shift moves', DesktopDropEffect(DropOnDesktop, False, False, True, False) = DropMove);
  Check('drops: Ctrl+Shift makes shortcuts', DesktopDropEffect(DropOnDesktop, True, True, True, False) = DropLink);
  Check('drops: Alt makes shortcuts', DesktopDropEffect(DropOnFolder, True, False, False, True) = DropLink);
  Check('drops: the recycle bin takes them', DesktopDropEffect(DropOnTrash, False, True, False, False) = DropMove);
  Check('drops: a program opens them', DesktopDropEffect(DropOnProgram, True, False, False, False) = DropLink);
  Paths := TStringList.Create;
  try
    Paths.Add('/home/user/Desktop/a.txt');
    Check('drops: not into the folder they are in', not CanDropInto(Paths, '/home/user/Desktop'));
    Check('drops: into another folder', CanDropInto(Paths, '/home/user/Documents'));
    Paths.Add('/home/user/Desktop/Work');
    Check('drops: not a folder into itself', not CanDropInto(Paths, '/home/user/Desktop/Work/old'));
  finally
    Paths.Free;
  end;
end;

end.
