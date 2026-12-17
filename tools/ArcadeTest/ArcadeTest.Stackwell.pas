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
  ArcadeTest: Stackwell's pieces, well and rules - turning and its
  nudges, fitting, rows found and taken out, scoring, speed, the bag,
  and a game stepped through: moving with the game's own repeat,
  dropping, holding, clearing and the game ending.
}
unit ArcadeTest.Stackwell;

{$mode objfpc}
{$H+}

interface

procedure TestStackwell;

implementation

uses
  SysUtils,
  ArcadeTest.Checks,
  Stackwell.Pieces,
  Stackwell.Well,
  Stackwell.Rules,
  Stackwell.Game;

const
  Frame = 1 / 60;
  { The tee turned right: a column with a knob on its right. }
  TeeTurnedRight: TPieceCells = ((X: 1; Y: 0), (X: 1; Y: 1), (X: 2; Y: 1), (X: 1; Y: 2));
  { The rod turned right: a column at x 2. }
  RodTurnedRight: TPieceCells = ((X: 2; Y: 0), (X: 2; Y: 1), (X: 2; Y: 2), (X: 2; Y: 3));

function SameCells(const A, B: TPieceCells): Boolean;
var
  I: LongInt;
  J: LongInt;
  Found: Boolean;
begin
  for I := 0 to 3 do
  begin
    Found := False;
    for J := 0 to 3 do
      if (A[I].X = B[J].X) and (A[I].Y = B[J].Y) then
        Found := True;
    if not Found then
      Exit(False);
  end;
  Result := True;
end;

procedure TestPieces;
var
  Kind: TPieceKind;
  Turn: TTurn;
  Cells: TPieceCells;
  Index: LongInt;
  Inside: Boolean;
  Bag: TPieceBag;
  Seen: array[TPieceKind] of LongInt;
  Round: LongInt;
  Fair: Boolean;
begin
  for Kind := Low(TPieceKind) to High(TPieceKind) do
    for Turn := 0 to 3 do
    begin
      Cells := PieceCells(Kind, Turn);
      Inside := True;
      for Index := 0 to 3 do
        if (Cells[Index].X < 0) or (Cells[Index].Y < 0) or (Cells[Index].X >= PieceBoxSize(Kind)) or
          (Cells[Index].Y >= PieceBoxSize(Kind)) then
          Inside := False;
      Check(Format('%s turn %d inside its box', [PieceNames[Kind], Turn]), Inside);
      Check(Format('%s turned four times is itself', [PieceNames[Kind]]),
        SameCells(PieceCells(Kind, (Turn + 4) mod 4), Cells));
    end;
  { The tee pointing up, turned clockwise, points right. }
  Check('tee turned right: a column with a knob on the right', SameCells(PieceCells(PieceTee, 1), TeeTurnedRight));
  Check('rod turned right is a column at x 2', SameCells(PieceCells(PieceRod, 1), RodTurnedRight));
  Check('the block does not turn', SameCells(PieceCells(PieceBlock, 1), PieceCells(PieceBlock, 0)));
  CheckNumber('clockwise from 3', TurnClockwise(3), 0);
  CheckNumber('counter-clockwise from 0', TurnCounterClockwise(0), 3);
  { Every seven pieces from the bag are the seven kinds. }
  StartBag(Bag, 12345);
  Fair := True;
  for Round := 1 to 20 do
  begin
    FillChar(Seen, SizeOf(Seen), 0);
    for Index := 1 to PieceKindCount do
      Inc(Seen[TakeFromBag(Bag)]);
    for Kind := Low(TPieceKind) to High(TPieceKind) do
      if Seen[Kind] <> 1 then
        Fair := False;
  end;
  Check('each bag deals every kind once', Fair);
end;

procedure FillRow(var Well: TWell; Row: LongInt; Gap: LongInt);
var
  Column: LongInt;
begin
  for Column := 0 to WellColumns - 1 do
    if Column <> Gap then
      Well.Cells[Row][Column] := 1;
end;

procedure TestWell;
var
  Well: TWell;
  Rows: TRowList;
  Column: LongInt;
  Row: LongInt;
  Turn: TTurn;
begin
  ClearWell(Well);
  Check('rod fits flat at the top', PieceFits(Well, PieceRod, 0, 3, 0));
  Check('rod does not fit through the left wall', not PieceFits(Well, PieceRod, 0, -1, 5));
  Check('rod does not fit through the right wall', not PieceFits(Well, PieceRod, 0, 7, 5));
  Check('rod fits against the right wall', PieceFits(Well, PieceRod, 0, 6, 5));
  Check('rod does not fit through the floor', not PieceFits(Well, PieceRod, 1, 0, WellRows - 3));
  Check('rod upright fits on the floor', PieceFits(Well, PieceRod, 1, 0, WellRows - 4));
  Check('a piece may be partly above the top', PieceFits(Well, PieceTee, 0, 3, -1));
  CheckNumber('a flat rod drops to the floor', DropDistance(Well, PieceRod, 0, 3, 0), WellRows - 2);
  Well.Cells[WellRows - 1][4] := 3;
  Check('a filled cell blocks', not PieceFits(Well, PieceBlock, 0, 3, WellRows - 2));
  CheckNumber('a block drops onto a cell', DropDistance(Well, PieceBlock, 0, 3, 0), WellRows - 3);
  { Rows: two full with a partial between. }
  ClearWell(Well);
  FillRow(Well, WellRows - 1, -1);
  FillRow(Well, WellRows - 2, 5);
  FillRow(Well, WellRows - 3, -1);
  Well.Cells[WellRows - 4][0] := 7;
  Rows := FindFullRows(Well);
  CheckNumber('two full rows found', Rows.Count, 2);
  CheckNumber('the upper full row first', Rows.Rows[0], WellRows - 3);
  RemoveRows(Well, Rows);
  Check('the partial row moved to the bottom', (Well.Cells[WellRows - 1][5] = 0) and
    (Well.Cells[WellRows - 1][4] = 1));
  CheckNumber('the cell above moved down two rows', Well.Cells[WellRows - 2][0], 7);
  Check('nothing above it', Well.Cells[WellRows - 3][0] = 0);
  for Column := 0 to WellColumns - 1 do
    Well.Cells[WellRows - 1][Column] := 0;
  Well.Cells[WellRows - 2][0] := 0;
  Check('an emptied well is empty', WellEmpty(Well));
  { Settling above the rim ends the game. }
  ClearWell(Well);
  Check('settling in sight is fine', SettlePiece(Well, PieceBlock, 0, 4, 5));
  Check('settling wholly above the rim is not', not SettlePiece(Well, PieceRod, 0, 3, -1));
  { Turning: nudges off the walls and the floor. }
  ClearWell(Well);
  Column := -1;
  Row := 5;
  { An upright rod hard against the left wall (its column at x 2 of the
    box: box at -2). }
  Column := -2;
  Check('upright rod at the left wall fits', PieceFits(Well, PieceRod, 1, Column, Row));
  Check('rod turns flat off the left wall', TryTurn(Well, PieceRod, 1, TurnRight, Column, Row, Turn));
  CheckNumber('rod turned to flat', Turn, 2);
  Check('rod nudged right to fit', PieceFits(Well, PieceRod, Turn, Column, Row) and (Column >= 0));
  { A tee on the floor turning needs a nudge up. }
  ClearWell(Well);
  Column := 3;
  Row := WellRows - 2;
  Check('tee flat on the floor', PieceFits(Well, PieceTee, 0, Column, Row) and
    not PieceFits(Well, PieceTee, 0, Column, Row + 1));
  Check('tee turns on the floor', TryTurn(Well, PieceTee, 0, TurnRight, Column, Row, Turn));
  Check('tee went up to turn', Row < WellRows - 2);
  { Walled in: no turn. }
  ClearWell(Well);
  for Row := 0 to WellRows - 1 do
    for Column := 0 to WellColumns - 1 do
      Well.Cells[Row][Column] := 1;
  for Column := 3 to 6 do
    Well.Cells[10][Column] := 0;
  Column := 3;
  Row := 9;
  Check('flat rod in a slot', PieceFits(Well, PieceRod, 0, Column, Row));
  Check('rod in a slot cannot turn', not TryTurn(Well, PieceRod, 0, TurnRight, Column, Row, Turn));
  CheckNumber('a refused turn leaves the turn', Turn, 0);
  CheckNumber('and the place', Column, 3);
end;

procedure TestRules;
begin
  CheckNumber('one row at level 1', RowsScore(1, 1), 100);
  CheckNumber('two rows at level 3', RowsScore(2, 3), 750);
  CheckNumber('three rows at level 2', RowsScore(3, 2), 900);
  CheckNumber('four rows at level 5', RowsScore(4, 5), 4000);
  CheckNumber('no rows', RowsScore(0, 5), 0);
  CheckNumber('no chain with one clear', ChainScore(1, 4), 0);
  CheckNumber('a chain of three at level 2', ChainScore(3, 2), 200);
  CheckNear('level 1 falls a row a second', FallSeconds(1), 1, 1e-9);
  CheckNear('level 2 falls five sixths', FallSeconds(2), 5 / 6, 1e-9);
  CheckNear('never faster than a frame', FallSeconds(30), 1 / 60, 1e-9);
  Check('each level faster', FallSeconds(7) < FallSeconds(6));
  CheckNumber('level after 9 rows', LevelForRows(1, 9), 1);
  CheckNumber('level after 10 rows', LevelForRows(1, 10), 2);
  CheckNumber('level from 5 after 25 rows', LevelForRows(5, 25), 7);
  CheckNumber('level capped', LevelForRows(25, 200), MaximumLevel);
end;

procedure Run(Game: TStackwellGame; const Controls: TStackwellControls; Frames: LongInt);
var
  Index: LongInt;
begin
  for Index := 1 to Frames do
    Game.Step(Controls, Frame);
end;

procedure TestGame;
var
  Game: TStackwellGame;
  Controls: TStackwellControls;
  Piece: TFallingPiece;
  Start: LongInt;
  Well: TWell;
  Events: TGameEvents;
  Row: LongInt;
  Kind: TPieceKind;
  Score: Int64;
begin
  Game := TStackwellGame.Create(1, 99);
  try
    Piece := Game.Piece;
    Check('a piece comes in at the top', Piece.Row < HiddenRows);
    Start := Piece.Column;
    { A press moves at once; held, it waits before repeating. }
    Controls := NoControls;
    Controls.LeftPressed := True;
    Controls.LeftHeld := True;
    Game.Step(Controls, Frame);
    CheckNumber('a press moves one column', Game.Piece.Column, Start - 1);
    Controls.LeftPressed := False;
    Run(Game, Controls, 5);
    CheckNumber('held briefly: no repeat yet', Game.Piece.Column, Start - 1);
    Run(Game, Controls, 12);
    Check('held longer: it repeats', Game.Piece.Column < Start - 1);
    Run(Game, Controls, 60);
    Check('held on: it stops at the wall', PieceFits(Game.Well, Game.Piece.Kind, Game.Piece.Turn,
      Game.Piece.Column, Game.Piece.Row) and not PieceFits(Game.Well, Game.Piece.Kind, Game.Piece.Turn,
      Game.Piece.Column - 1, Game.Piece.Row));
    Game.TakeEvents;
    { Gravity: a row a second at level 1. }
    Row := Game.Piece.Row;
    Run(Game, NoControls, 61);
    CheckNumber('a second later it fell one row', Game.Piece.Row, Row + 1);
    { A hard drop locks it at once, scoring two a row. }
    Score := Game.Score;
    Row := Game.GhostRow - Game.Piece.Row;
    Controls := NoControls;
    Controls.HardDropPressed := True;
    Kind := Game.Preview[0];
    Game.Step(Controls, Frame);
    Events := Game.TakeEvents;
    Check('hard drop locks', (EventHardDrop in Events) and (EventLock in Events));
    CheckNumber('hard drop scores two a row', Game.Score - Score, 2 * Row);
    Check('the next piece comes', Game.Piece.Kind = Kind);
    CheckNumber('a piece placed', Game.PiecesPlaced, 1);
    { Hold: the piece goes aside, the next comes; once per piece. }
    Kind := Game.Piece.Kind;
    Controls := NoControls;
    Controls.HoldPressed := True;
    Game.Step(Controls, Frame);
    Check('held', Game.HasHeld and (Game.Held = Kind));
    Kind := Game.Piece.Kind;
    Game.Step(Controls, Frame);
    Check('hold only once per piece', Game.Piece.Kind = Kind);
  finally
    Game.Free;
  end;
  { Clearing: a row with one gap filled by a dropped rod upright. }
  Game := TStackwellGame.Create(1, 7);
  try
    ClearWell(Well);
    FillRow(Well, WellRows - 1, 0);
    FillRow(Well, WellRows - 2, 0);
    FillRow(Well, WellRows - 3, 0);
    FillRow(Well, WellRows - 4, 0);
    Game.Well := Well;
    Piece.Kind := PieceRod;
    Piece.Turn := 1;
    Piece.Column := -2;
    Piece.Row := 2;
    Game.Piece := Piece;
    Row := Game.GhostRow - Game.Piece.Row;
    Controls := NoControls;
    Controls.HardDropPressed := True;
    Game.Step(Controls, Frame);
    Events := Game.TakeEvents;
    Check('four rows clear', (EventClear in Events) and (EventFourRows in Events));
    Check('clearing shows first', Game.Phase = PhaseClearing);
    CheckNumber('four rows flashing', Game.Clearing.Count, 4);
    Run(Game, NoControls, Trunc(ClearSeconds * 60) + 2);
    Check('then play goes on', Game.Phase = PhaseFalling);
    Events := Game.TakeEvents;
    Check('a clean well', EventCleanWell in Events);
    CheckNumber('four rows and the clean well (and the drop)', Game.Score, 800 + 1500 + 2 * Row);
    CheckNumber('rows counted', Game.RowsCleared, 4);
  finally
    Game.Free;
  end;
  { Ten rows: a level up. }
  Game := TStackwellGame.Create(1, 3);
  try
    ClearWell(Well);
    for Row := WellRows - 4 to WellRows - 1 do
      FillRow(Well, Row, 9);
    Game.Well := Well;
    Piece.Kind := PieceRod;
    Piece.Turn := 1;
    Piece.Column := 7;
    Piece.Row := 0;
    Game.Piece := Piece;
    Controls := NoControls;
    Controls.HardDropPressed := True;
    Game.Step(Controls, Frame);
    Run(Game, NoControls, 30);
    CheckNumber('four rows: still level 1', Game.Level, 1);
  finally
    Game.Free;
  end;
  { The well filled to the top: the game ends. }
  Game := TStackwellGame.Create(1, 5);
  try
    ClearWell(Well);
    for Row := 0 to WellRows - 1 do
      FillRow(Well, Row, 0);
    Game.Well := Well;
    Controls := NoControls;
    Controls.HardDropPressed := True;
    Game.Step(Controls, Frame);
    Check('a full well ends the game', Game.Phase = PhaseOver);
    Check('and says so', EventGameOver in Game.TakeEvents);
  finally
    Game.Free;
  end;
end;

procedure TestStackwell;
begin
  TestPieces;
  TestWell;
  TestRules;
  TestGame;
end;

end.
