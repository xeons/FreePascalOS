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
  The winning celebration: the cards leave the foundations one after
  another, kings first, thrown up and out in arcs that fall away off the
  table under gravity, like a fountain. Only positions are kept here;
  the board draws the cards where they are.
}
unit Solitaire.Fountain;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck,
  Cards.Random;

type
  TFountainCard = record
    Card: TCard;
    X: Double;
    Y: Double;
    VelocityX: Double;
    VelocityY: Double;
  end;

  TFountain = record
    Cards: array of TFountainCard;
    Generator: TCardRandom;
    Width: LongInt;
    Height: LongInt;
    CardWidth: LongInt;
    { Milliseconds of the next throw and of the last step. }
    NextThrow: QWord;
    LastStep: QWord;
  end;

const
  ThrowInterval = 90;

procedure StartFountain(out Fountain: TFountain; Width, Height, CardWidth: LongInt; Now: QWord; Seed: QWord);
{ Throws Card up from (X, Y). }
procedure ThrowCard(var Fountain: TFountain; Card: TCard; X, Y: Double);
{ Moves every card on to Now, dropping those gone off the table. }
procedure StepFountain(var Fountain: TFountain; Now: QWord);

implementation

procedure StartFountain(out Fountain: TFountain; Width, Height, CardWidth: LongInt; Now: QWord; Seed: QWord);
begin
  Fountain.Cards := nil;
  SeedRandom(Fountain.Generator, Seed);
  Fountain.Width := Width;
  Fountain.Height := Height;
  Fountain.CardWidth := CardWidth;
  Fountain.NextThrow := Now;
  Fountain.LastStep := Now;
end;

procedure ThrowCard(var Fountain: TFountain; Card: TCard; X, Y: Double);
var
  Thrown: TFountainCard;
  Side: Double;
begin
  Thrown.Card := Card;
  Thrown.X := X;
  Thrown.Y := Y;
  Side := RandomFraction(Fountain.Generator) * 2 - 1;
  Thrown.VelocityX := Side * Fountain.Width * 0.55;
  Thrown.VelocityY := -Fountain.Height * (0.7 + RandomFraction(Fountain.Generator) * 0.6);
  SetLength(Fountain.Cards, Length(Fountain.Cards) + 1);
  Fountain.Cards[High(Fountain.Cards)] := Thrown;
end;

procedure StepFountain(var Fountain: TFountain; Now: QWord);
var
  Seconds: Double;
  Gravity: Double;
  Index, Kept: LongInt;
begin
  if Now <= Fountain.LastStep then
    Exit;
  Seconds := (Now - Fountain.LastStep) / 1000;
  if Seconds > 0.1 then
    Seconds := 0.1;
  Fountain.LastStep := Now;
  Gravity := Fountain.Height * 2.4;
  Kept := 0;
  for Index := 0 to High(Fountain.Cards) do
  begin
    with Fountain.Cards[Index] do
    begin
      VelocityY := VelocityY + Gravity * Seconds;
      X := X + VelocityX * Seconds;
      Y := Y + VelocityY * Seconds;
    end;
    if (Fountain.Cards[Index].Y < Fountain.Height) and (Fountain.Cards[Index].X > -Fountain.CardWidth) and
       (Fountain.Cards[Index].X < Fountain.Width) then
    begin
      Fountain.Cards[Kept] := Fountain.Cards[Index];
      Inc(Kept);
    end;
  end;
  SetLength(Fountain.Cards, Kept);
end;

end.
