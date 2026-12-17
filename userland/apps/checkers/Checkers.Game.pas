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
  A game of checkers being played: the position, the moves made (for
  the record and undo), who plays which side (a person against the
  computer, or two people taking turns at one machine) and how well the
  computer plays. Undo against the computer goes back to the person's
  previous turn.
}
unit Checkers.Game;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Random,
  Checkers.Rules,
  Checkers.Search;

type
  TOpponent = (OpponentComputer, OpponentPerson);

  TCheckersGame = class
  private
    FBoard: TCheckersBoard;
    FHistory: array of TCheckersBoard;
    FMoves: array of TCheckersMove;
    FOpponent: TOpponent;
    FPersonSide: TSide;
    FDifficulty: TDifficulty;
    FGenerator: TCardRandom;
    function GetMoveCount: LongInt;
    function GetMove(Index: LongInt): TCheckersMove;
  public
    constructor Create(Opponent: TOpponent; PersonSide: TSide; Difficulty: TDifficulty; Seed: QWord);
    procedure Start;
    function LegalMoves: TMoveList;
    function IsLegal(const Move: TCheckersMove): Boolean;
    { Plays Move if it is legal. }
    function Play(const Move: TCheckersMove): Boolean;
    function Outcome: TGameResult;
    { The computer is to move now. }
    function ComputerToMove: Boolean;
    function ChooseComputerMove(out Move: TCheckersMove): Boolean;
    { A good move for the side to move (the medium depth). }
    function Hint(out Move: TCheckersMove): Boolean;
    function CanUndo: Boolean;
    procedure Undo;
    property Board: TCheckersBoard read FBoard;
    property Opponent: TOpponent read FOpponent;
    property PersonSide: TSide read FPersonSide;
    property Difficulty: TDifficulty read FDifficulty write FDifficulty;
    property MoveCount: LongInt read GetMoveCount;
    property Moves[Index: LongInt]: TCheckersMove read GetMove;
  end;

implementation

const
  HintDepth = 6;

constructor TCheckersGame.Create(Opponent: TOpponent; PersonSide: TSide; Difficulty: TDifficulty; Seed: QWord);
begin
  inherited Create;
  FOpponent := Opponent;
  FPersonSide := PersonSide;
  FDifficulty := Difficulty;
  SeedRandom(FGenerator, Seed);
  Start;
end;

procedure TCheckersGame.Start;
begin
  SetUpBoard(FBoard);
  FHistory := nil;
  FMoves := nil;
end;

function TCheckersGame.GetMoveCount: LongInt;
begin
  Result := Length(FMoves);
end;

function TCheckersGame.GetMove(Index: LongInt): TCheckersMove;
begin
  Result := FMoves[Index];
end;

function TCheckersGame.LegalMoves: TMoveList;
begin
  GenerateMoves(FBoard, Result);
end;

function TCheckersGame.IsLegal(const Move: TCheckersMove): Boolean;
var
  List: TMoveList;
  Index: LongInt;
begin
  GenerateMoves(FBoard, List);
  for Index := 0 to List.Count - 1 do
    if SameMove(List.Moves[Index], Move) then
      Exit(True);
  Result := False;
end;

function TCheckersGame.Play(const Move: TCheckersMove): Boolean;
begin
  Result := (Outcome = ResultPlaying) and IsLegal(Move);
  if not Result then
    Exit;
  SetLength(FHistory, Length(FHistory) + 1);
  FHistory[High(FHistory)] := FBoard;
  SetLength(FMoves, Length(FMoves) + 1);
  FMoves[High(FMoves)] := Move;
  ApplyMove(FBoard, Move);
end;

function TCheckersGame.Outcome: TGameResult;
begin
  Result := GameResultOf(FBoard);
end;

function TCheckersGame.ComputerToMove: Boolean;
begin
  Result := (FOpponent = OpponentComputer) and (FBoard.ToMove <> FPersonSide) and (Outcome = ResultPlaying);
end;

function TCheckersGame.ChooseComputerMove(out Move: TCheckersMove): Boolean;
begin
  Result := ChooseMove(FBoard, FDifficulty, FGenerator, Move);
end;

function TCheckersGame.Hint(out Move: TCheckersMove): Boolean;
var
  Score: LongInt;
begin
  Result := (Outcome = ResultPlaying) and BestMove(FBoard, HintDepth, Move, Score);
end;

function TCheckersGame.CanUndo: Boolean;
begin
  if FOpponent = OpponentPerson then
    Result := Length(FHistory) > 0
  else
    { Back to a position where the person was to move. }
    Result := (Length(FHistory) > 1) or ((Length(FHistory) = 1) and (FHistory[0].ToMove = FPersonSide));
end;

procedure TCheckersGame.Undo;
begin
  if not CanUndo then
    Exit;
  repeat
    FBoard := FHistory[High(FHistory)];
    SetLength(FHistory, Length(FHistory) - 1);
    SetLength(FMoves, Length(FMoves) - 1);
  until (FOpponent = OpponentPerson) or (FBoard.ToMove = FPersonSide) or (Length(FHistory) = 0);
end;

end.
