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
  Checkers' rules and play (Checkers.Rules, Checkers.Search,
  Checkers.Game): the opening moves, compulsory captures, jumps of
  several pieces, men taking forward only, kings both ways, crowning
  ending a move, the end of a game, the computer taking the most, and
  undo against the computer.
}
unit GamesTest.Checkers;

{$mode objfpc}
{$H+}

interface

procedure TestCheckers;

implementation

uses
  SysUtils,
  Checkers.Rules,
  Checkers.Search,
  Checkers.Game,
  GamesTest.Checks;

function HasMoveText(const List: TMoveList; const Text: string): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to List.Count - 1 do
    if MoveText(List.Moves[Index]) = Text then
      Result := True;
end;

procedure TestOpening;
var
  Board: TCheckersBoard;
  List: TMoveList;
begin
  SetUpBoard(Board);
  CheckNumber('checkers: twelve black pieces', PieceCount(Board, SideBlack), 12);
  CheckNumber('checkers: twelve red pieces', PieceCount(Board, SideRed), 12);
  Check('checkers: black moves first', Board.ToMove = SideBlack);
  GenerateMoves(Board, List);
  CheckNumber('checkers: black has seven opening moves', List.Count, 7);
  Check('checkers: 9-13 is one', HasMoveText(List, '9-13'));
  Check('checkers: 11-15 is one', HasMoveText(List, '11-15'));
  CheckNumber('checkers: square numbers run 1 to 32', SquareNumber(SquareAt(7, 6)), 32);
  CheckNumber('checkers: light squares have no number', SquareNumber(SquareAt(0, 0)), 0);
end;

procedure TestCaptures;
var
  Board: TCheckersBoard;
  List: TMoveList;
begin
  { A capture is compulsory. }
  ClearBoard(Board, SideBlack);
  Board.Squares[SquareAt(2, 1)] := PieceBlackMan;
  Board.Squares[SquareAt(2, 5)] := PieceBlackMan;
  Board.Squares[SquareAt(3, 2)] := PieceRedMan;
  GenerateMoves(Board, List);
  CheckNumber('captures: the jump is the only move', List.Count, 1);
  CheckNumber('captures: it takes one', List.Moves[0].CaptureCount, 1);
  CheckText('captures: written with x', MoveText(List.Moves[0]), '9x18');
  ApplyMove(Board, List.Moves[0]);
  Check('captures: the piece taken is gone', Board.Squares[SquareAt(3, 2)] = PieceNone);
  Check('captures: the man landed', Board.Squares[SquareAt(4, 3)] = PieceBlackMan);
  Check('captures: red to move', Board.ToMove = SideRed);

  { A jump goes on while it can. }
  ClearBoard(Board, SideBlack);
  Board.Squares[SquareAt(2, 1)] := PieceBlackMan;
  Board.Squares[SquareAt(3, 2)] := PieceRedMan;
  Board.Squares[SquareAt(5, 4)] := PieceRedMan;
  GenerateMoves(Board, List);
  CheckNumber('multi-jump: one move', List.Count, 1);
  CheckNumber('multi-jump: takes two', List.Moves[0].CaptureCount, 2);
  CheckNumber('multi-jump: three squares on its path', List.Moves[0].PathLength, 3);

  { Men take forward only; kings take both ways. }
  ClearBoard(Board, SideBlack);
  Board.Squares[SquareAt(4, 3)] := PieceBlackMan;
  Board.Squares[SquareAt(3, 2)] := PieceRedMan;
  GenerateMoves(Board, List);
  Check('captures: a man does not take backwards', (List.Count > 0) and (List.Moves[0].CaptureCount = 0));
  Board.Squares[SquareAt(4, 3)] := PieceBlackKing;
  GenerateMoves(Board, List);
  Check('captures: a king takes backwards', (List.Count = 1) and (List.Moves[0].CaptureCount = 1));

  { Crowning ends the move. }
  ClearBoard(Board, SideBlack);
  Board.Squares[SquareAt(5, 2)] := PieceBlackMan;
  Board.Squares[SquareAt(6, 3)] := PieceRedMan;
  Board.Squares[SquareAt(6, 5)] := PieceRedMan;
  GenerateMoves(Board, List);
  CheckNumber('crowning: one move', List.Count, 1);
  CheckNumber('crowning: the jump stops at the far row', List.Moves[0].CaptureCount, 1);
  Check('crowning: the move crowns', List.Moves[0].Crowns);
  ApplyMove(Board, List.Moves[0]);
  Check('crowning: a king now', Board.Squares[SquareAt(7, 4)] = PieceBlackKing);
end;

procedure TestEnd;
var
  Board: TCheckersBoard;
begin
  ClearBoard(Board, SideRed);
  Board.Squares[SquareAt(2, 1)] := PieceBlackMan;
  Check('end: no red pieces, black wins', GameResultOf(Board) = ResultBlackWins);
  { Red blocked: a man in the corner with black in front, the square
    beyond taken. }
  ClearBoard(Board, SideRed);
  Board.Squares[SquareAt(7, 0)] := PieceRedMan;
  Board.Squares[SquareAt(6, 1)] := PieceBlackMan;
  Board.Squares[SquareAt(5, 2)] := PieceBlackMan;
  Check('end: red cannot move, black wins', GameResultOf(Board) = ResultBlackWins);
  SetUpBoard(Board);
  Check('end: the opening is in play', GameResultOf(Board) = ResultPlaying);
  Board.QuietPlies := DrawPlies;
  Check('end: forty quiet moves each draw', GameResultOf(Board) = ResultDraw);
end;

procedure TestSearch;
var
  Board: TCheckersBoard;
  Move: TCheckersMove;
  Score: LongInt;
begin
  { Two captures on offer: the double is worth more. }
  ClearBoard(Board, SideBlack);
  Board.Squares[SquareAt(2, 1)] := PieceBlackMan;
  Board.Squares[SquareAt(3, 2)] := PieceRedMan;
  Board.Squares[SquareAt(5, 4)] := PieceRedMan;
  Board.Squares[SquareAt(2, 5)] := PieceBlackMan;
  Board.Squares[SquareAt(3, 6)] := PieceRedMan;
  Check('search: finds a move', BestMove(Board, 4, Move, Score));
  CheckNumber('search: takes two rather than one', Move.CaptureCount, 2);
  SetUpBoard(Board);
  Check('search: an even opening scores near zero', Abs(Evaluate(Board)) < 50);
end;

procedure TestGame;
var
  Game: TCheckersGame;
  List: TMoveList;
  Reply: TCheckersMove;
begin
  Game := TCheckersGame.Create(OpponentComputer, SideBlack, DifficultyEasy, 9);
  try
    Check('game: the person (black) starts', not Game.ComputerToMove);
    List := Game.LegalMoves;
    Check('game: a legal move is played', Game.Play(List.Moves[0]));
    Check('game: then the computer', Game.ComputerToMove);
    Check('game: the computer has a reply', Game.ChooseComputerMove(Reply));
    Check('game: and it is legal', Game.IsLegal(Reply));
    Game.Play(Reply);
    CheckNumber('game: two moves made', Game.MoveCount, 2);
    Check('game: undo is possible', Game.CanUndo);
    Game.Undo;
    CheckNumber('game: undo takes back both', Game.MoveCount, 0);
    Check('game: and it is the person''s turn', not Game.ComputerToMove);
    Check('game: an illegal move is refused', not Game.Play(Reply));
  finally
    Game.Free;
  end;
end;

procedure TestCheckers;
begin
  TestOpening;
  TestCaptures;
  TestEnd;
  TestSearch;
  TestGame;
end;

end.
