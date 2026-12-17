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
  Stackwell's well: WellColumns by WellRows cells, rows counted down
  from the top. The top HiddenRows are above the rim, where pieces come
  in; the player sees the rest.

  A cell is empty (0) or holds the kind of the piece that settled there
  plus one, for its colour. A piece fits where each of its cells is
  inside the walls and the floor and empty (above the top counts as
  inside, so a piece may turn up there). Full rows are found and taken
  out; everything above them moves down.
}
unit Stackwell.Well;

{$mode objfpc}
{$H+}

interface

uses
  Stackwell.Pieces;

const
  WellColumns = 10;
  WellRows = 22;
  HiddenRows = 2;
  VisibleRows = WellRows - HiddenRows;

type
  TWellRow = array[0..WellColumns - 1] of Byte;

  TWell = record
    Cells: array[0..WellRows - 1] of TWellRow;
  end;

  TRowList = record
    Rows: array[0..3] of LongInt;
    Count: LongInt;
  end;

procedure ClearWell(out Well: TWell);
function CellEmpty(const Well: TWell; Column, Row: LongInt): Boolean;
{ Kind turned Turn with its box's top left at Column, Row fits. }
function PieceFits(const Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): Boolean;
{ The piece settles there (cells above the top are lost). Returns
  False if any of its cells stayed above the rim (the well overflowed). }
function SettlePiece(var Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): Boolean;
function RowFull(const Well: TWell; Row: LongInt): Boolean;
{ The full rows, top to bottom. }
function FindFullRows(const Well: TWell): TRowList;
{ Takes Rows out, moving the rows above down. }
procedure RemoveRows(var Well: TWell; const Rows: TRowList);
function WellEmpty(const Well: TWell): Boolean;
{ How far down the piece can drop from Row (0: it rests already). }
function DropDistance(const Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): LongInt;

implementation

procedure ClearWell(out Well: TWell);
begin
  FillChar(Well, SizeOf(Well), 0);
end;

function CellEmpty(const Well: TWell; Column, Row: LongInt): Boolean;
begin
  if (Column < 0) or (Column >= WellColumns) or (Row >= WellRows) then
    Exit(False);
  if Row < 0 then
    Exit(True);
  Result := Well.Cells[Row][Column] = 0;
end;

function PieceFits(const Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): Boolean;
var
  Cells: TPieceCells;
  Index: LongInt;
begin
  Cells := PieceCells(Kind, Turn);
  for Index := 0 to 3 do
    if not CellEmpty(Well, Column + Cells[Index].X, Row + Cells[Index].Y) then
      Exit(False);
  Result := True;
end;

function SettlePiece(var Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): Boolean;
var
  Cells: TPieceCells;
  Index: LongInt;
  X: LongInt;
  Y: LongInt;
begin
  Result := False;
  Cells := PieceCells(Kind, Turn);
  for Index := 0 to 3 do
  begin
    X := Column + Cells[Index].X;
    Y := Row + Cells[Index].Y;
    if (Y >= 0) and (Y < WellRows) and (X >= 0) and (X < WellColumns) then
      Well.Cells[Y][X] := Ord(Kind) + 1;
    if Y >= HiddenRows then
      Result := True;
  end;
end;

function RowFull(const Well: TWell; Row: LongInt): Boolean;
var
  Column: LongInt;
begin
  for Column := 0 to WellColumns - 1 do
    if Well.Cells[Row][Column] = 0 then
      Exit(False);
  Result := True;
end;

function FindFullRows(const Well: TWell): TRowList;
var
  Row: LongInt;
begin
  Result.Count := 0;
  for Row := 0 to WellRows - 1 do
    if RowFull(Well, Row) and (Result.Count < Length(Result.Rows)) then
    begin
      Result.Rows[Result.Count] := Row;
      Inc(Result.Count);
    end;
end;

procedure RemoveRows(var Well: TWell; const Rows: TRowList);
var
  Index: LongInt;
  Row: LongInt;
begin
  { Top to bottom: each removal moves only rows above the next one. }
  for Index := 0 to Rows.Count - 1 do
  begin
    Row := Rows.Rows[Index];
    while Row > 0 do
    begin
      Well.Cells[Row] := Well.Cells[Row - 1];
      Dec(Row);
    end;
    FillChar(Well.Cells[0], SizeOf(TWellRow), 0);
  end;
end;

function WellEmpty(const Well: TWell): Boolean;
var
  Row: LongInt;
  Column: LongInt;
begin
  for Row := 0 to WellRows - 1 do
    for Column := 0 to WellColumns - 1 do
      if Well.Cells[Row][Column] <> 0 then
        Exit(False);
  Result := True;
end;

function DropDistance(const Well: TWell; Kind: TPieceKind; Turn: TTurn; Column, Row: LongInt): LongInt;
begin
  Result := 0;
  while PieceFits(Well, Kind, Turn, Column, Row + Result + 1) do
    Inc(Result);
end;

end.
