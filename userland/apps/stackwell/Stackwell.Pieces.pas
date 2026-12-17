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
  Stackwell's pieces: the seven shapes of four cells, each in its four
  turns, and the bag they are dealt from.

  A shape is drawn in a square box (the rod 4 wide, the block 2, the
  rest 3); turning it a quarter clockwise maps the cell at column X,
  row Y of a box N wide to column N - 1 - Y, row X. The block does not
  turn. Rows count downwards.

  Pieces are dealt from a bag holding one of each, shuffled; when it is
  empty a new one is shuffled. Shuffling uses a generator of its own
  (xorshift), so a seed deals the same pieces every time (the tests).
}
unit Stackwell.Pieces;

{$mode objfpc}
{$H+}

interface

type
  TPieceKind = (PieceRod, PieceBlock, PieceTee, PieceHookLeft, PieceHookRight, PieceStepLeft, PieceStepRight);
  TTurn = 0..3;

  TCell = record
    X: LongInt;
    Y: LongInt;
  end;

  TPieceCells = array[0..3] of TCell;

  TPieceBag = record
    Kinds: array[0..6] of TPieceKind;
    Left: LongInt;
    Seed: LongWord;
  end;

const
  PieceKindCount = 7;
  PieceNames: array[TPieceKind] of string = ('rod', 'block', 'tee', 'left hook', 'right hook', 'left step',
    'right step');

{ The box the piece turns in: 4, 2 or 3 cells a side. }
function PieceBoxSize(Kind: TPieceKind): LongInt;
{ The four cells of Kind turned Turn quarters clockwise, in its box. }
function PieceCells(Kind: TPieceKind; Turn: TTurn): TPieceCells;
function TurnClockwise(Turn: TTurn): TTurn;
function TurnCounterClockwise(Turn: TTurn): TTurn;

procedure StartBag(out Bag: TPieceBag; Seed: LongWord);
function TakeFromBag(var Bag: TPieceBag): TPieceKind;

implementation

type
  TShapeRows = array[0..3] of string[4];

const
  { The pieces as they come into the well, '#' a cell. }
  Shapes: array[TPieceKind] of TShapeRows = (
    ('....', '####', '....', '....'),
    ('##', '##', '', ''),
    ('.#.', '###', '...', ''),
    ('#..', '###', '...', ''),
    ('..#', '###', '...', ''),
    ('.##', '##.', '...', ''),
    ('##.', '.##', '...', ''));

function PieceBoxSize(Kind: TPieceKind): LongInt;
begin
  case Kind of
    PieceRod: Result := 4;
    PieceBlock: Result := 2;
  else
    Result := 3;
  end;
end;

function PieceCells(Kind: TPieceKind; Turn: TTurn): TPieceCells;
var
  Size: LongInt;
  Row: LongInt;
  Column: LongInt;
  Count: LongInt;
  Step: LongInt;
  X: LongInt;
  Y: LongInt;
  Turned: LongInt;
begin
  Size := PieceBoxSize(Kind);
  Count := 0;
  for Row := 0 to Size - 1 do
    for Column := 0 to Size - 1 do
      if Shapes[Kind][Row][Column + 1] = '#' then
      begin
        X := Column;
        Y := Row;
        if Kind <> PieceBlock then
          for Step := 1 to Turn do
          begin
            Turned := Size - 1 - Y;
            Y := X;
            X := Turned;
          end;
        Result[Count].X := X;
        Result[Count].Y := Y;
        Inc(Count);
      end;
end;

function TurnClockwise(Turn: TTurn): TTurn;
begin
  Result := (Turn + 1) mod 4;
end;

function TurnCounterClockwise(Turn: TTurn): TTurn;
begin
  Result := (Turn + 3) mod 4;
end;

function NextRandom(var Seed: LongWord): LongWord;
begin
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 17);
  Seed := Seed xor (Seed shl 5);
  Result := Seed;
end;

procedure FillBag(var Bag: TPieceBag);
var
  Kind: TPieceKind;
  Index: LongInt;
  Other: LongInt;
  Kept: TPieceKind;
begin
  for Kind := Low(TPieceKind) to High(TPieceKind) do
    Bag.Kinds[Ord(Kind)] := Kind;
  { Fisher-Yates, from the last down to the second. }
  for Index := PieceKindCount - 1 downto 1 do
  begin
    Other := LongInt(NextRandom(Bag.Seed) mod LongWord(Index + 1));
    Kept := Bag.Kinds[Index];
    Bag.Kinds[Index] := Bag.Kinds[Other];
    Bag.Kinds[Other] := Kept;
  end;
  Bag.Left := PieceKindCount;
end;

procedure StartBag(out Bag: TPieceBag; Seed: LongWord);
begin
  if Seed = 0 then
    Seed := $2545F491;
  Bag.Seed := Seed;
  Bag.Left := 0;
end;

function TakeFromBag(var Bag: TPieceBag): TPieceKind;
begin
  if Bag.Left = 0 then
    FillBag(Bag);
  Dec(Bag.Left);
  Result := Bag.Kinds[Bag.Left];
end;

end.
