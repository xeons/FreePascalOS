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
  American checkers' rules, with nothing of the screen in them.

  The board is 8 by 8, played on the 32 dark squares (row and column
  adding up to an odd number), square 0 at the top left. Black starts on
  the top three rows and moves first, down the board; Red starts on the
  bottom three rows and moves up. Squares are numbered 1 to 32 for the
  record of moves, row by row from the top.

  A man moves one square diagonally forward, a king forward or back.
  Capturing is compulsory: when a piece can jump an opposing piece onto
  the empty square beyond, the move must be a capture, and a capture
  goes on jumping while the same piece can (any of several sequences
  may be chosen, not necessarily the longest). Men capture forward only.
  A man reaching the far row is crowned and its move ends there. A side
  with no move (no pieces, or all blocked) has lost; forty moves each
  without a capture or a man moving is a draw.
}
unit Checkers.Rules;

{$mode objfpc}
{$H+}

interface

const
  BoardSize = 8;
  MaximumPath = 12;
  MaximumMoves = 96;
  { Plies without a capture or a man moving that make a draw. }
  DrawPlies = 80;

type
  TSide = (SideBlack, SideRed);
  TPiece = (PieceNone, PieceBlackMan, PieceBlackKing, PieceRedMan, PieceRedKing);
  TSquare = 0..63;

  TCheckersBoard = record
    Squares: array[TSquare] of TPiece;
    ToMove: TSide;
    QuietPlies: LongInt;
  end;

  { The squares the piece stands on in turn (the first where it starts)
    and the squares of the pieces it takes. }
  TCheckersMove = record
    Path: array[0..MaximumPath] of Byte;
    PathLength: Byte;
    Captured: array[0..MaximumPath - 1] of Byte;
    CaptureCount: Byte;
    Crowns: Boolean;
  end;

  TMoveList = record
    Moves: array[0..MaximumMoves - 1] of TCheckersMove;
    Count: LongInt;
  end;

  TGameResult = (ResultPlaying, ResultBlackWins, ResultRedWins, ResultDraw);

function SquareAt(Row, Column: LongInt): TSquare;
function RowOf(Square: TSquare): LongInt;
function ColumnOf(Square: TSquare): LongInt;
function IsPlayable(Row, Column: LongInt): Boolean;
{ The square's number for the record (1 to 32), 0 for a light square. }
function SquareNumber(Square: TSquare): LongInt;
function SideOf(Piece: TPiece): TSide;
function IsKing(Piece: TPiece): Boolean;
function Opponent(Side: TSide): TSide;
function SideName(Side: TSide): string;

procedure SetUpBoard(out Board: TCheckersBoard);
procedure ClearBoard(out Board: TCheckersBoard; ToMove: TSide);
procedure GenerateMoves(const Board: TCheckersBoard; out List: TMoveList);
procedure ApplyMove(var Board: TCheckersBoard; const Move: TCheckersMove);
function MoveStart(const Move: TCheckersMove): TSquare;
function MoveEnd(const Move: TCheckersMove): TSquare;
{ "11-15", or "22x15x6" for captures. }
function MoveText(const Move: TCheckersMove): string;
function SameMove(const First, Second: TCheckersMove): Boolean;
function GameResultOf(const Board: TCheckersBoard): TGameResult;
function PieceCount(const Board: TCheckersBoard; Side: TSide): LongInt;

implementation

uses
  SysUtils;

const
  RowSteps: array[0..3] of LongInt = (-1, -1, 1, 1);
  ColumnSteps: array[0..3] of LongInt = (-1, 1, -1, 1);

function SquareAt(Row, Column: LongInt): TSquare;
begin
  Result := Row * BoardSize + Column;
end;

function RowOf(Square: TSquare): LongInt;
begin
  Result := Square div BoardSize;
end;

function ColumnOf(Square: TSquare): LongInt;
begin
  Result := Square mod BoardSize;
end;

function IsPlayable(Row, Column: LongInt): Boolean;
begin
  Result := (Row >= 0) and (Row < BoardSize) and (Column >= 0) and (Column < BoardSize) and Odd(Row + Column);
end;

function SquareNumber(Square: TSquare): LongInt;
begin
  if not IsPlayable(RowOf(Square), ColumnOf(Square)) then
    Exit(0);
  Result := RowOf(Square) * 4 + ColumnOf(Square) div 2 + 1;
end;

function SideOf(Piece: TPiece): TSide;
begin
  if Piece in [PieceRedMan, PieceRedKing] then
    Result := SideRed
  else
    Result := SideBlack;
end;

function IsKing(Piece: TPiece): Boolean;
begin
  Result := Piece in [PieceBlackKing, PieceRedKing];
end;

function Opponent(Side: TSide): TSide;
begin
  if Side = SideBlack then
    Result := SideRed
  else
    Result := SideBlack;
end;

function SideName(Side: TSide): string;
begin
  if Side = SideBlack then
    Result := 'Black'
  else
    Result := 'Red';
end;

procedure ClearBoard(out Board: TCheckersBoard; ToMove: TSide);
var
  Square: TSquare;
begin
  for Square := Low(TSquare) to High(TSquare) do
    Board.Squares[Square] := PieceNone;
  Board.ToMove := ToMove;
  Board.QuietPlies := 0;
end;

procedure SetUpBoard(out Board: TCheckersBoard);
var
  Row, Column: LongInt;
begin
  ClearBoard(Board, SideBlack);
  for Row := 0 to BoardSize - 1 do
    for Column := 0 to BoardSize - 1 do
      if IsPlayable(Row, Column) then
        if Row <= 2 then
          Board.Squares[SquareAt(Row, Column)] := PieceBlackMan
        else if Row >= 5 then
          Board.Squares[SquareAt(Row, Column)] := PieceRedMan;
end;

{ Whether a piece may go in direction Direction (men only forward). }
function MayGo(Piece: TPiece; Direction: LongInt): Boolean;
begin
  case Piece of
    PieceBlackMan: Result := RowSteps[Direction] > 0;
    PieceRedMan: Result := RowSteps[Direction] < 0;
  else
    Result := Piece <> PieceNone;
  end;
end;

function CrownRow(Side: TSide): LongInt;
begin
  if Side = SideBlack then
    Result := BoardSize - 1
  else
    Result := 0;
end;

procedure AddMove(var List: TMoveList; const Move: TCheckersMove);
begin
  if List.Count >= MaximumMoves then
    Exit;
  List.Moves[List.Count] := Move;
  Inc(List.Count);
end;

function AlreadyTaken(const Move: TCheckersMove; Square: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Move.CaptureCount - 1 do
    if Move.Captured[Index] = Square then
      Exit(True);
  Result := False;
end;

{ Every way of going on jumping from where Move has got to; the moving
  piece's start square counts as empty, taken pieces stay where they
  are (and cannot be jumped twice) until the move is over. }
procedure ExtendJumps(const Board: TCheckersBoard; Piece: TPiece; var Move: TCheckersMove; var List: TMoveList);
var
  Direction: LongInt;
  Here: TSquare;
  Row, Column, OverRow, OverColumn, LandRow, LandColumn: LongInt;
  Over, Land: TSquare;
  Jumped: Boolean;
  Lands: TPiece;
begin
  Here := Move.Path[Move.PathLength - 1];
  Row := RowOf(Here);
  Column := ColumnOf(Here);
  Jumped := False;
  for Direction := 0 to 3 do
  begin
    if not MayGo(Piece, Direction) then
      Continue;
    OverRow := Row + RowSteps[Direction];
    OverColumn := Column + ColumnSteps[Direction];
    LandRow := OverRow + RowSteps[Direction];
    LandColumn := OverColumn + ColumnSteps[Direction];
    if not IsPlayable(LandRow, LandColumn) or (Move.PathLength > MaximumPath) then
      Continue;
    Over := SquareAt(OverRow, OverColumn);
    Land := SquareAt(LandRow, LandColumn);
    if (Board.Squares[Over] = PieceNone) or (SideOf(Board.Squares[Over]) = SideOf(Piece)) or
       AlreadyTaken(Move, Over) then
      Continue;
    Lands := Board.Squares[Land];
    if (Lands <> PieceNone) and (Land <> Move.Path[0]) then
      Continue;
    Jumped := True;
    Move.Path[Move.PathLength] := Land;
    Inc(Move.PathLength);
    Move.Captured[Move.CaptureCount] := Over;
    Inc(Move.CaptureCount);
    if not IsKing(Piece) and (LandRow = CrownRow(SideOf(Piece))) then
    begin
      Move.Crowns := True;
      AddMove(List, Move);
      Move.Crowns := False;
    end
    else
      ExtendJumps(Board, Piece, Move, List);
    Dec(Move.PathLength);
    Dec(Move.CaptureCount);
  end;
  if not Jumped and (Move.CaptureCount > 0) then
    AddMove(List, Move);
end;

procedure GenerateMoves(const Board: TCheckersBoard; out List: TMoveList);
var
  Square: TSquare;
  Piece: TPiece;
  Move: TCheckersMove;
  Direction, Row, Column: LongInt;
begin
  List.Count := 0;
  FillChar(Move, SizeOf(Move), 0);
  for Square := Low(TSquare) to High(TSquare) do
  begin
    Piece := Board.Squares[Square];
    if (Piece = PieceNone) or (SideOf(Piece) <> Board.ToMove) then
      Continue;
    Move.Path[0] := Square;
    Move.PathLength := 1;
    Move.CaptureCount := 0;
    Move.Crowns := False;
    ExtendJumps(Board, Piece, Move, List);
  end;
  if List.Count > 0 then
    Exit;
  for Square := Low(TSquare) to High(TSquare) do
  begin
    Piece := Board.Squares[Square];
    if (Piece = PieceNone) or (SideOf(Piece) <> Board.ToMove) then
      Continue;
    for Direction := 0 to 3 do
    begin
      if not MayGo(Piece, Direction) then
        Continue;
      Row := RowOf(Square) + RowSteps[Direction];
      Column := ColumnOf(Square) + ColumnSteps[Direction];
      if not IsPlayable(Row, Column) or (Board.Squares[SquareAt(Row, Column)] <> PieceNone) then
        Continue;
      Move.Path[0] := Square;
      Move.Path[1] := SquareAt(Row, Column);
      Move.PathLength := 2;
      Move.CaptureCount := 0;
      Move.Crowns := not IsKing(Piece) and (Row = CrownRow(SideOf(Piece)));
      AddMove(List, Move);
    end;
  end;
end;

function MoveStart(const Move: TCheckersMove): TSquare;
begin
  Result := Move.Path[0];
end;

function MoveEnd(const Move: TCheckersMove): TSquare;
begin
  Result := Move.Path[Move.PathLength - 1];
end;

procedure ApplyMove(var Board: TCheckersBoard; const Move: TCheckersMove);
var
  Piece: TPiece;
  Index: LongInt;
begin
  Piece := Board.Squares[MoveStart(Move)];
  Board.Squares[MoveStart(Move)] := PieceNone;
  for Index := 0 to Move.CaptureCount - 1 do
    Board.Squares[Move.Captured[Index]] := PieceNone;
  if Move.Crowns then
    if SideOf(Piece) = SideBlack then
      Piece := PieceBlackKing
    else
      Piece := PieceRedKing;
  Board.Squares[MoveEnd(Move)] := Piece;
  if (Move.CaptureCount > 0) or not IsKing(Board.Squares[MoveEnd(Move)]) or Move.Crowns then
    Board.QuietPlies := 0
  else
    Inc(Board.QuietPlies);
  Board.ToMove := Opponent(Board.ToMove);
end;

function MoveText(const Move: TCheckersMove): string;
var
  Index: LongInt;
  Separator: string;
begin
  if Move.CaptureCount > 0 then
    Separator := 'x'
  else
    Separator := '-';
  Result := IntToStr(SquareNumber(Move.Path[0]));
  for Index := 1 to Move.PathLength - 1 do
    Result := Result + Separator + IntToStr(SquareNumber(Move.Path[Index]));
end;

function SameMove(const First, Second: TCheckersMove): Boolean;
var
  Index: LongInt;
begin
  if (First.PathLength <> Second.PathLength) or (First.CaptureCount <> Second.CaptureCount) then
    Exit(False);
  for Index := 0 to First.PathLength - 1 do
    if First.Path[Index] <> Second.Path[Index] then
      Exit(False);
  Result := True;
end;

function PieceCount(const Board: TCheckersBoard; Side: TSide): LongInt;
var
  Square: TSquare;
begin
  Result := 0;
  for Square := Low(TSquare) to High(TSquare) do
    if (Board.Squares[Square] <> PieceNone) and (SideOf(Board.Squares[Square]) = Side) then
      Inc(Result);
end;

function GameResultOf(const Board: TCheckersBoard): TGameResult;
var
  List: TMoveList;
begin
  GenerateMoves(Board, List);
  if List.Count = 0 then
  begin
    if Board.ToMove = SideBlack then
      Result := ResultRedWins
    else
      Result := ResultBlackWins;
  end
  else if Board.QuietPlies >= DrawPlies then
    Result := ResultDraw
  else
    Result := ResultPlaying;
end;

end.
