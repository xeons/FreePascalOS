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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Math.sumPrecise: the exact sum of the numbers an iterable gives,
  rounded once. The sum is kept as a fixed-point integer in units of
  2^-1074 (the least subnormal), wide enough for any finite double and
  for 2^53 of them: limbs of 32 bits held in Int64s, so that carries
  can wait.
}
unit Js.Builtins.SumPrecise;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Functions;

function MathSumPrecise(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;

implementation

uses
  Js.Conversions,
  Js.Operations;

const
  LimbCount = 72;
  LimbBits = 32;
  LimbMask = Int64($FFFFFFFF);
  { Additions between two carry propagations (each limb takes less than
    2^32 a time). }
  AdditionsPerNormalize = 1 shl 20;

type
  TJsExactSum = record
    Limbs: array[0..LimbCount - 1] of Int64;
    Pending: Integer;
  end;

procedure Normalize(var Sum: TJsExactSum);
var
  Index: Integer;
  Carry: Int64;
begin
  for Index := 0 to LimbCount - 2 do
  begin
    Carry := SarInt64(Sum.Limbs[Index], LimbBits);
    Sum.Limbs[Index] := Sum.Limbs[Index] - (Carry shl LimbBits);
    Sum.Limbs[Index + 1] := Sum.Limbs[Index + 1] + Carry;
  end;
  Sum.Pending := 0;
end;

{ Adds a finite double. }
procedure AddDouble(var Sum: TJsExactSum; Value: Double);
var
  Bits, Mantissa: QWord;
  Exponent, Shift, Index, Offset: Integer;
  Negative: Boolean;
  Chunk: Int64;
begin
  Bits := DoubleBits(Value);
  Negative := (Bits shr 63) <> 0;
  Exponent := Integer((Bits shr 52) and $7FF);
  Mantissa := Bits and ((QWord(1) shl 52) - 1);
  if Exponent = 0 then
    Shift := 0
  else
  begin
    Mantissa := Mantissa or (QWord(1) shl 52);
    Shift := Exponent - 1;
  end;
  Index := Shift div LimbBits;
  Offset := Shift mod LimbBits;
  Chunk := Int64((Mantissa and (QWord($FFFFFFFF) shr Offset)) shl Offset);
  Mantissa := Mantissa shr (LimbBits - Offset);
  while True do
  begin
    if Negative then
      Sum.Limbs[Index] := Sum.Limbs[Index] - Chunk
    else
      Sum.Limbs[Index] := Sum.Limbs[Index] + Chunk;
    if Mantissa = 0 then
      Break;
    Inc(Index);
    Chunk := Int64(Mantissa and QWord($FFFFFFFF));
    Mantissa := Mantissa shr LimbBits;
  end;
  Inc(Sum.Pending);
  if Sum.Pending >= AdditionsPerNormalize then
    Normalize(Sum);
end;

{ Times 2^Power, in steps that stay exact until the result rounds. }
function ScaleByPowerOfTwo(Value: Double; Power: Integer): Double;
begin
  Result := Value;
  while Power > 512 do
  begin
    Result := Result * BitsDouble(QWord(1023 + 512) shl 52);
    Dec(Power, 512);
  end;
  while Power < -512 do
  begin
    Result := Result * BitsDouble(QWord(1023 - 512) shl 52);
    Inc(Power, 512);
  end;
  Result := Result * BitsDouble(QWord(1023 + Power) shl 52);
end;

{ The sum rounded to the nearest double, ties to even. }
function RoundSum(var Sum: TJsExactSum): Double;
var
  Negative, Guard, Sticky: Boolean;
  Index, Top, Length_, Bit: Integer;
  Mantissa: QWord;

  function BitAt(Position: Integer): Boolean;
  begin
    Result := ((Sum.Limbs[Position div LimbBits] shr (Position mod LimbBits)) and 1) <> 0;
  end;

begin
  Normalize(Sum);
  Negative := Sum.Limbs[LimbCount - 1] < 0;
  if Negative then
  begin
    for Index := 0 to LimbCount - 1 do
      Sum.Limbs[Index] := -Sum.Limbs[Index];
    Normalize(Sum);
  end;
  Top := LimbCount - 1;
  while (Top >= 0) and (Sum.Limbs[Top] = 0) do
    Dec(Top);
  if Top < 0 then
    Exit(0);
  Length_ := Top * LimbBits + BsrQWord(QWord(Sum.Limbs[Top])) + 1;
  Mantissa := 0;
  if Length_ <= 53 then
  begin
    for Bit := Length_ - 1 downto 0 do
      Mantissa := (Mantissa shl 1) or Ord(BitAt(Bit));
    Result := ScaleByPowerOfTwo(Mantissa, -1074);
  end
  else
  begin
    for Bit := Length_ - 1 downto Length_ - 53 do
      Mantissa := (Mantissa shl 1) or Ord(BitAt(Bit));
    Guard := BitAt(Length_ - 54);
    Sticky := False;
    for Bit := Length_ - 55 downto 0 do
      if BitAt(Bit) then
      begin
        Sticky := True;
        Break;
      end;
    if Guard and (Sticky or Odd(Mantissa)) then
      Inc(Mantissa);
    Result := ScaleByPowerOfTwo(Mantissa, Length_ - 53 - 1074);
  end;
  if Negative then
    Result := -Result;
end;

type
  TJsSumState = (ssMinusZero, ssFinite, ssPlusInfinity, ssMinusInfinity, ssNotANumber);

function MathSumPrecise(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsIteratorRecord;
  Value: TJsValue;
  Number: Double;
  State: TJsSumState;
  Sum: TJsExactSum;
  Count: Int64;
begin
  Value := Arg(Args, ArgCount, 0);
  if (Value = JsUndefined) or (Value = JsNull) then
    Exit(R.ThrowTypeError('Math.sumPrecise needs an iterable'));
  if not GetIterator(R, Value, False, Iterator) then
    Exit(JsException);
  State := ssMinusZero;
  FillChar(Sum, SizeOf(Sum), 0);
  Count := 0;
  while IteratorStep(R, Iterator, Value) do
  begin
    Inc(Count);
    if Count >= Int64(1) shl 53 then
    begin
      IteratorClose(R, Iterator.Iterator, True);
      Exit(R.ThrowRangeError('Math.sumPrecise: too many values'));
    end;
    if not JsIsNumber(Value) then
    begin
      IteratorClose(R, Iterator.Iterator, True);
      Exit(R.ThrowTypeError('Math.sumPrecise: ' + ValueToPascal(R, Value) + ' is not a number'));
    end;
    if State = ssNotANumber then
      Continue;
    Number := JsNumberValue(Value);
    if IsNaNDouble(Number) then
      State := ssNotANumber
    else if not IsFiniteDouble(Number) then
    begin
      if Number > 0 then
      begin
        if State = ssMinusInfinity then
          State := ssNotANumber
        else
          State := ssPlusInfinity;
      end
      else if State = ssPlusInfinity then
        State := ssNotANumber
      else
        State := ssMinusInfinity;
    end
    else if (DoubleBits(Number) <> DoubleBits(-0.0)) and (State in [ssMinusZero, ssFinite]) then
    begin
      State := ssFinite;
      AddDouble(Sum, Number);
    end;
  end;
  if R.HasException then
    Exit(JsException);
  case State of
    ssNotANumber: Result := JsNaN;
    ssPlusInfinity: Result := JsNumber(BitsDouble(JsPositiveInfinityBits));
    ssMinusInfinity: Result := JsNumber(BitsDouble(JsNegativeInfinityBits));
    ssMinusZero: Result := JsNumber(-0.0);
  else
    Result := JsNumber(RoundSum(Sum));
  end;
end;

end.
