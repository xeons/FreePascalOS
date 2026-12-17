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
  The computer's play: a search of the moves ahead (negamax with
  alpha-beta pruning, deepening one ply at a time up to the difficulty's
  depth or a budget of positions, captures searched on past the depth so
  it does not stop in the middle of an exchange) and a judgement of the
  positions it reaches: material (a king worth half again a man), men
  nearer to crowning, men still guarding the back row, pieces in the
  middle of the board.

  The easier levels look less far ahead and add noise to their
  judgement, so they make mistakes a person can punish:

    Beginner  1 ply, much noise
    Easy      2 plies, some noise
    Medium    4 plies
    Hard      6 plies
    Expert    10 plies
}
unit Checkers.Search;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Random,
  Checkers.Rules;

type
  TDifficulty = (DifficultyBeginner, DifficultyEasy, DifficultyMedium, DifficultyHard, DifficultyExpert);

const
  DifficultyNames: array[TDifficulty] of string = ('Beginner', 'Easy', 'Medium', 'Hard', 'Expert');
  DifficultyKeys: array[TDifficulty] of string = ('beginner', 'easy', 'medium', 'hard', 'expert');
  DifficultyDepths: array[TDifficulty] of LongInt = (1, 2, 4, 6, 10);
  DifficultyNoise: array[TDifficulty] of LongInt = (90, 30, 0, 0, 0);
  WinScore = 100000;

{ The judgement of Board for the side to move (positive: better for it). }
function Evaluate(const Board: TCheckersBoard): LongInt;
{ The move the computer chooses at Difficulty; False if there is none.
  Generator gives the noise and breaks ties. }
function ChooseMove(const Board: TCheckersBoard; Difficulty: TDifficulty; var Generator: TCardRandom;
  out Move: TCheckersMove): Boolean;
{ The best move found Depth plies ahead without noise (hints, tests);
  Score is its value for the side to move. }
function BestMove(const Board: TCheckersBoard; Depth: LongInt; out Move: TCheckersMove; out Score: LongInt): Boolean;

implementation

const
  ManValue = 100;
  KingValue = 150;
  AdvanceValue = 3;
  BackRowValue = 6;
  CentreValue = 4;
  PositionBudget = 400000;
  QuiescenceDepth = 8;

var
  PositionsSearched: LongInt;

function Evaluate(const Board: TCheckersBoard): LongInt;
var
  Square: TSquare;
  Piece: TPiece;
  Value, Row, Column: LongInt;
  Pieces: LongInt;
begin
  Result := 0;
  Pieces := PieceCount(Board, SideBlack) + PieceCount(Board, SideRed);
  for Square := Low(TSquare) to High(TSquare) do
  begin
    Piece := Board.Squares[Square];
    if Piece = PieceNone then
      Continue;
    Row := RowOf(Square);
    Column := ColumnOf(Square);
    if IsKing(Piece) then
      Value := KingValue
    else
    begin
      Value := ManValue;
      if SideOf(Piece) = SideBlack then
        Inc(Value, Row * AdvanceValue)
      else
        Inc(Value, (BoardSize - 1 - Row) * AdvanceValue);
      if (Pieces > 12) and (((SideOf(Piece) = SideBlack) and (Row = 0)) or
         ((SideOf(Piece) = SideRed) and (Row = BoardSize - 1))) then
        Inc(Value, BackRowValue);
    end;
    if (Column >= 2) and (Column <= 5) and (Row >= 2) and (Row <= 5) then
      Inc(Value, CentreValue);
    if SideOf(Piece) = Board.ToMove then
      Inc(Result, Value)
    else
      Dec(Result, Value);
  end;
end;

function Search(const Board: TCheckersBoard; Depth, Ply, Alpha, Beta: LongInt): LongInt;
var
  List: TMoveList;
  Index: LongInt;
  Next: TCheckersBoard;
  Score: LongInt;
  Captures: Boolean;
begin
  Inc(PositionsSearched);
  GenerateMoves(Board, List);
  if List.Count = 0 then
    Exit(-WinScore + Ply);
  if Board.QuietPlies >= DrawPlies then
    Exit(0);
  Captures := List.Moves[0].CaptureCount > 0;
  { At the horizon only captures go on (to the quiescence limit). }
  if (Depth <= 0) and (not Captures or (Depth <= -QuiescenceDepth)) then
    Exit(Evaluate(Board));
  for Index := 0 to List.Count - 1 do
  begin
    Next := Board;
    ApplyMove(Next, List.Moves[Index]);
    Score := -Search(Next, Depth - 1, Ply + 1, -Beta, -Alpha);
    if Score > Alpha then
      Alpha := Score;
    if Alpha >= Beta then
      Break;
  end;
  Result := Alpha;
end;

{ Every root move's value at Depth. }
procedure ScoreRootMoves(const Board: TCheckersBoard; const List: TMoveList; Depth: LongInt;
  var Scores: array of LongInt);
var
  Index: LongInt;
  Next: TCheckersBoard;
begin
  for Index := 0 to List.Count - 1 do
  begin
    Next := Board;
    ApplyMove(Next, List.Moves[Index]);
    Scores[Index] := -Search(Next, Depth - 1, 1, -WinScore - 1, WinScore + 1);
  end;
end;

function PickBest(const List: TMoveList; const Scores: array of LongInt; var Generator: TCardRandom;
  out Move: TCheckersMove; out Score: LongInt): Boolean;
var
  Index, Ties, Chosen: LongInt;
begin
  Result := List.Count > 0;
  if not Result then
    Exit;
  Score := Scores[0];
  for Index := 1 to List.Count - 1 do
    if Scores[Index] > Score then
      Score := Scores[Index];
  Ties := 0;
  for Index := 0 to List.Count - 1 do
    if Scores[Index] = Score then
      Inc(Ties);
  Chosen := RandomBelow(Generator, Ties);
  for Index := 0 to List.Count - 1 do
    if Scores[Index] = Score then
    begin
      if Chosen = 0 then
      begin
        Move := List.Moves[Index];
        Exit;
      end;
      Dec(Chosen);
    end;
end;

function ChooseMove(const Board: TCheckersBoard; Difficulty: TDifficulty; var Generator: TCardRandom;
  out Move: TCheckersMove): Boolean;
var
  List: TMoveList;
  Scores, Completed: array of LongInt;
  Depth, Score: LongInt;
begin
  GenerateMoves(Board, List);
  Result := List.Count > 0;
  if not Result then
    Exit;
  if List.Count = 1 then
  begin
    Move := List.Moves[0];
    Exit;
  end;
  SetLength(Scores, List.Count);
  Completed := nil;
  PositionsSearched := 0;
  for Depth := 1 to DifficultyDepths[Difficulty] do
  begin
    ScoreRootMoves(Board, List, Depth, Scores);
    if (PositionsSearched > PositionBudget) and (Completed <> nil) then
      Break;
    Completed := Copy(Scores);
    if PositionsSearched > PositionBudget then
      Break;
  end;
  if DifficultyNoise[Difficulty] > 0 then
    for Depth := 0 to High(Completed) do
      Inc(Completed[Depth], LongInt(RandomBelow(Generator, 2 * DifficultyNoise[Difficulty] + 1)) -
        DifficultyNoise[Difficulty]);
  Result := PickBest(List, Completed, Generator, Move, Score);
end;

function BestMove(const Board: TCheckersBoard; Depth: LongInt; out Move: TCheckersMove; out Score: LongInt): Boolean;
var
  List: TMoveList;
  Scores: array of LongInt;
  Generator: TCardRandom;
begin
  GenerateMoves(Board, List);
  Result := List.Count > 0;
  if not Result then
    Exit;
  SetLength(Scores, List.Count);
  SeedRandom(Generator, 1);
  ScoreRootMoves(Board, List, Depth, Scores);
  Result := PickBest(List, Scores, Generator, Move, Score);
end;

end.
