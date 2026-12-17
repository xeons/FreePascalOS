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
  A game of Stackwell: the well, the falling piece, the next ones, the
  held one, the score, and how they change a frame (a fixed step) at a
  time.

  Each step is given the controls as they are (TStackwellControls: what
  is held, what was pressed since the last step). Left and right move
  at once when pressed and, held, again after AutoShiftDelay and then
  every AutoShiftRepeat (the game times this itself, not the keyboard's
  repeat). Down drops softly; the drop key drops hard (the piece locks
  at once). A piece resting on something locks after LockDelaySeconds
  unless moved or turned (at most MaximumLockResets times). Hold swaps
  the piece with the held one (once per piece).

  Rows filled are shown flashing for ClearSeconds before they go; then
  the next piece comes. A piece that cannot come in, or that settles
  wholly above the rim, ends the game.

  What happened in a step that makes a sound or a flash is kept in
  Events until taken (TakeEvents). Plain logic, tried on the host
  (tools/ArcadeTest).
}
unit Stackwell.Game;

{$mode objfpc}
{$H+}

interface

uses
  Stackwell.Pieces,
  Stackwell.Well,
  Stackwell.Rules;

const
  PreviewCount = 3;
  AutoShiftDelay = 0.17;
  AutoShiftRepeat = 0.05;

type
  TGamePhase = (PhaseFalling, PhaseClearing, PhaseOver);

  TGameEvent = (EventMove, EventTurn, EventLock, EventHardDrop, EventHold, EventClear, EventFourRows,
    EventChain, EventCleanWell, EventLevelUp, EventGameOver, EventTurnRefused);
  TGameEvents = set of TGameEvent;

  TStackwellControls = record
    LeftHeld: Boolean;
    RightHeld: Boolean;
    SoftDropHeld: Boolean;
    LeftPressed: Boolean;
    RightPressed: Boolean;
    TurnRightPressed: Boolean;
    TurnLeftPressed: Boolean;
    HardDropPressed: Boolean;
    HoldPressed: Boolean;
  end;

  TFallingPiece = record
    Kind: TPieceKind;
    Turn: TTurn;
    Column: LongInt;
    Row: LongInt;
  end;

  TStackwellGame = class
  private
    FWell: TWell;
    FBag: TPieceBag;
    FPiece: TFallingPiece;
    FPreview: array[0..PreviewCount - 1] of TPieceKind;
    FHeld: TPieceKind;
    FHasHeld: Boolean;
    FHoldUsed: Boolean;
    FPhase: TGamePhase;
    FScore: Int64;
    FRowsCleared: LongInt;
    FStartLevel: LongInt;
    FLevel: LongInt;
    FChain: LongInt;
    FPiecesPlaced: LongInt;
    FFallTimer: Double;
    FLockTimer: Double;
    FLockResets: LongInt;
    FClearTimer: Double;
    FClearing: TRowList;
    FLastClearRows: LongInt;
    FShiftDirection: LongInt;
    FShiftTimer: Double;
    FEvents: TGameEvents;
    FElapsed: Double;
    procedure DealPiece(Kind: TPieceKind);
    procedure DealNext;
    function Resting: Boolean;
    function MovePiece(DeltaX, DeltaY: LongInt): Boolean;
    procedure NoteMovedWhileResting;
    procedure TurnPiece(Direction: TTurnDirection);
    procedure HoldPiece;
    procedure HardDrop;
    procedure LockPiece;
    procedure FinishClearing;
    procedure HandleShift(const Controls: TStackwellControls; Seconds: Double);
    procedure Fall(const Controls: TStackwellControls; Seconds: Double);
    function GetPreview(Index: LongInt): TPieceKind;
    function GetGhostRow: LongInt;
  public
    constructor Create(StartLevel: LongInt; Seed: LongWord);
    { One fixed step of Seconds. }
    procedure Step(const Controls: TStackwellControls; Seconds: Double);
    function TakeEvents: TGameEvents;
    { For tests: the well as it is, to set up. }
    property Well: TWell read FWell write FWell;
    property Piece: TFallingPiece read FPiece write FPiece;
    property Preview[Index: LongInt]: TPieceKind read GetPreview;
    property Held: TPieceKind read FHeld;
    property HasHeld: Boolean read FHasHeld;
    property HoldUsed: Boolean read FHoldUsed;
    property Phase: TGamePhase read FPhase;
    property Score: Int64 read FScore;
    property RowsCleared: LongInt read FRowsCleared;
    property Level: LongInt read FLevel;
    property Chain: LongInt read FChain;
    property PiecesPlaced: LongInt read FPiecesPlaced;
    { The rows flashing before they go (PhaseClearing), and how far
      through (0 to 1). }
    property Clearing: TRowList read FClearing;
    function ClearingProgress: Double;
    { Where the piece would land. }
    property GhostRow: LongInt read GetGhostRow;
    { Rows cleared by the last piece that cleared any. }
    property LastClearRows: LongInt read FLastClearRows;
    { Seconds played. }
    property Elapsed: Double read FElapsed;
  end;

function NoControls: TStackwellControls;

implementation

function NoControls: TStackwellControls;
begin
  FillChar(Result, SizeOf(Result), 0);
end;

constructor TStackwellGame.Create(StartLevel: LongInt; Seed: LongWord);
var
  Index: LongInt;
begin
  inherited Create;
  if StartLevel < 1 then
    StartLevel := 1;
  if StartLevel > MaximumLevel then
    StartLevel := MaximumLevel;
  FStartLevel := StartLevel;
  FLevel := StartLevel;
  ClearWell(FWell);
  StartBag(FBag, Seed);
  for Index := 0 to PreviewCount - 1 do
    FPreview[Index] := TakeFromBag(FBag);
  FPhase := PhaseFalling;
  DealNext;
end;

function TStackwellGame.GetPreview(Index: LongInt): TPieceKind;
begin
  Result := FPreview[Index];
end;

procedure TStackwellGame.DealPiece(Kind: TPieceKind);
begin
  FPiece.Kind := Kind;
  FPiece.Turn := 0;
  FPiece.Column := (WellColumns - PieceBoxSize(Kind)) div 2;
  { Its top row of cells just above the rim. }
  FPiece.Row := HiddenRows - 1;
  if Kind = PieceRod then
    FPiece.Row := HiddenRows - 2;
  FFallTimer := 0;
  FLockTimer := 0;
  FLockResets := 0;
  if not PieceFits(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column, FPiece.Row) then
  begin
    FPhase := PhaseOver;
    Include(FEvents, EventGameOver);
  end;
end;

procedure TStackwellGame.DealNext;
var
  Index: LongInt;
  Kind: TPieceKind;
begin
  Kind := FPreview[0];
  for Index := 0 to PreviewCount - 2 do
    FPreview[Index] := FPreview[Index + 1];
  FPreview[PreviewCount - 1] := TakeFromBag(FBag);
  FHoldUsed := False;
  DealPiece(Kind);
end;

function TStackwellGame.Resting: Boolean;
begin
  Result := not PieceFits(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column, FPiece.Row + 1);
end;

function TStackwellGame.MovePiece(DeltaX, DeltaY: LongInt): Boolean;
begin
  Result := PieceFits(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column + DeltaX, FPiece.Row + DeltaY);
  if Result then
  begin
    Inc(FPiece.Column, DeltaX);
    Inc(FPiece.Row, DeltaY);
  end;
end;

{ A move or turn on the stack puts off locking, a limited number of
  times. }
procedure TStackwellGame.NoteMovedWhileResting;
begin
  if (FLockTimer > 0) and (FLockResets < MaximumLockResets) then
  begin
    FLockTimer := 0;
    Inc(FLockResets);
  end;
end;

procedure TStackwellGame.TurnPiece(Direction: TTurnDirection);
var
  Column: LongInt;
  Row: LongInt;
  NewTurn: TTurn;
begin
  Column := FPiece.Column;
  Row := FPiece.Row;
  if not TryTurn(FWell, FPiece.Kind, FPiece.Turn, Direction, Column, Row, NewTurn) then
  begin
    Include(FEvents, EventTurnRefused);
    Exit;
  end;
  FPiece.Column := Column;
  FPiece.Row := Row;
  FPiece.Turn := NewTurn;
  Include(FEvents, EventTurn);
  NoteMovedWhileResting;
end;

procedure TStackwellGame.HoldPiece;
var
  Kind: TPieceKind;
begin
  if FHoldUsed then
    Exit;
  Include(FEvents, EventHold);
  if FHasHeld then
  begin
    Kind := FHeld;
    FHeld := FPiece.Kind;
    DealPiece(Kind);
  end
  else
  begin
    FHeld := FPiece.Kind;
    FHasHeld := True;
    DealNext;
  end;
  FHoldUsed := True;
end;

procedure TStackwellGame.HardDrop;
var
  Distance: LongInt;
begin
  Distance := DropDistance(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column, FPiece.Row);
  Inc(FPiece.Row, Distance);
  Inc(FScore, 2 * Distance);
  Include(FEvents, EventHardDrop);
  LockPiece;
end;

procedure TStackwellGame.LockPiece;
var
  OldLevel: LongInt;
begin
  Include(FEvents, EventLock);
  Inc(FPiecesPlaced);
  if not SettlePiece(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column, FPiece.Row) then
  begin
    FPhase := PhaseOver;
    Include(FEvents, EventGameOver);
    Exit;
  end;
  FClearing := FindFullRows(FWell);
  if FClearing.Count = 0 then
  begin
    FChain := 0;
    DealNext;
    Exit;
  end;
  Inc(FChain);
  FLastClearRows := FClearing.Count;
  Inc(FScore, RowsScore(FClearing.Count, FLevel) + ChainScore(FChain, FLevel));
  Include(FEvents, EventClear);
  if FClearing.Count = 4 then
    Include(FEvents, EventFourRows);
  if FChain >= 2 then
    Include(FEvents, EventChain);
  OldLevel := FLevel;
  Inc(FRowsCleared, FClearing.Count);
  FLevel := LevelForRows(FStartLevel, FRowsCleared);
  if FLevel > OldLevel then
    Include(FEvents, EventLevelUp);
  FPhase := PhaseClearing;
  FClearTimer := 0;
end;

procedure TStackwellGame.FinishClearing;
begin
  RemoveRows(FWell, FClearing);
  if WellEmpty(FWell) then
  begin
    Inc(FScore, Int64(CleanWellBonus) * FLevel);
    Include(FEvents, EventCleanWell);
  end;
  FClearing.Count := 0;
  FPhase := PhaseFalling;
  DealNext;
end;

function TStackwellGame.ClearingProgress: Double;
begin
  if FPhase <> PhaseClearing then
    Exit(0);
  Result := FClearTimer / ClearSeconds;
  if Result > 1 then
    Result := 1;
end;

function TStackwellGame.GetGhostRow: LongInt;
begin
  Result := FPiece.Row + DropDistance(FWell, FPiece.Kind, FPiece.Turn, FPiece.Column, FPiece.Row);
end;

procedure TStackwellGame.HandleShift(const Controls: TStackwellControls; Seconds: Double);
var
  Direction: LongInt;
begin
  Direction := 0;
  if Controls.LeftPressed then
    Direction := -1
  else if Controls.RightPressed then
    Direction := 1;
  if Direction <> 0 then
  begin
    { A fresh press moves at once and starts the wait to repeat. }
    FShiftDirection := Direction;
    FShiftTimer := 0;
    if MovePiece(Direction, 0) then
    begin
      Include(FEvents, EventMove);
      NoteMovedWhileResting;
    end;
    Exit;
  end;
  if ((FShiftDirection < 0) and not Controls.LeftHeld) or ((FShiftDirection > 0) and not Controls.RightHeld) then
  begin
    { Let go; the other one may still be held. }
    FShiftDirection := 0;
    if Controls.LeftHeld then
      FShiftDirection := -1
    else if Controls.RightHeld then
      FShiftDirection := 1;
    FShiftTimer := AutoShiftDelay - AutoShiftRepeat;
  end;
  if FShiftDirection = 0 then
    Exit;
  FShiftTimer := FShiftTimer + Seconds;
  while FShiftTimer >= AutoShiftDelay do
  begin
    FShiftTimer := FShiftTimer - AutoShiftRepeat;
    if not MovePiece(FShiftDirection, 0) then
    begin
      FShiftTimer := AutoShiftDelay;
      Break;
    end;
    Include(FEvents, EventMove);
    NoteMovedWhileResting;
  end;
end;

procedure TStackwellGame.Fall(const Controls: TStackwellControls; Seconds: Double);
var
  Interval: Double;
  SoftInterval: Double;
  Soft: Boolean;
begin
  Interval := FallSeconds(FLevel);
  SoftInterval := 1 / SoftDropRowsPerSecond;
  Soft := Controls.SoftDropHeld and (SoftInterval < Interval);
  if Soft then
    Interval := SoftInterval;
  if Resting then
  begin
    FFallTimer := 0;
    FLockTimer := FLockTimer + Seconds;
    { Held down on the stack: no reason to wait. }
    if (FLockTimer >= LockDelaySeconds) or (Controls.SoftDropHeld and (FLockTimer >= LockDelaySeconds / 2)) then
      LockPiece;
    Exit;
  end;
  FLockTimer := 0;
  FFallTimer := FFallTimer + Seconds;
  while (FFallTimer >= Interval) and not Resting do
  begin
    FFallTimer := FFallTimer - Interval;
    MovePiece(0, 1);
    if Soft then
      Inc(FScore);
  end;
end;

procedure TStackwellGame.Step(const Controls: TStackwellControls; Seconds: Double);
begin
  case FPhase of
    PhaseOver:
      Exit;
    PhaseClearing:
      begin
        FElapsed := FElapsed + Seconds;
        FClearTimer := FClearTimer + Seconds;
        if FClearTimer >= ClearSeconds then
          FinishClearing;
        Exit;
      end;
  end;
  FElapsed := FElapsed + Seconds;
  if Controls.HoldPressed then
  begin
    HoldPiece;
    if FPhase <> PhaseFalling then
      Exit;
  end;
  if Controls.TurnRightPressed then
    TurnPiece(TurnRight);
  if Controls.TurnLeftPressed then
    TurnPiece(TurnLeft);
  HandleShift(Controls, Seconds);
  if Controls.HardDropPressed then
  begin
    HardDrop;
    Exit;
  end;
  Fall(Controls, Seconds);
end;

function TStackwellGame.TakeEvents: TGameEvents;
begin
  Result := FEvents;
  FEvents := [];
end;

end.
