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
  Exact integer arithmetic for Temporal.

  Epoch nanoseconds reach 8.64e21 and time durations 9.007e24, past 64
  bits: TTemporalInteger is a 128-bit two's complement integer with the
  operations the Temporal algorithms need (sums, products by 64-bit
  factors, truncating division and remainder, comparison, decimal text
  and the correctly rounded Number of a quotient). The rounding modes of
  the specification (ApplyUnsignedRoundingMode, RoundNumberToIncrement)
  are here too, for 64-bit and 128-bit quantities.
}
unit Js.Builtins.Temporal.Numbers;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

type
  TTemporalInteger = record
    Low: QWord;
    High: Int64;
  end;

  TRoundingMode = (rmCeil, rmFloor, rmExpand, rmTrunc, rmHalfCeil, rmHalfFloor, rmHalfExpand, rmHalfTrunc,
    rmHalfEven);
  TUnsignedRoundingMode = (urZero, urInfinity, urHalfZero, urHalfInfinity, urHalfEven);

function WideInteger(Value: Int64): TTemporalInteger; inline;
{ Value must be integral and within about 2^126. }
function WideFromDouble(Value: Double): TTemporalInteger;
function WideToDouble(const Value: TTemporalInteger): Double;
{ The Number nearest to Numerator / Denominator (Denominator not zero). }
function WideDivideToDouble(const Numerator, Denominator: TTemporalInteger): Double;
function WideToInt64(const Value: TTemporalInteger): Int64; inline;
function WideFitsInt64(const Value: TTemporalInteger): Boolean;
function WideToText(const Value: TTemporalInteger): string;

operator + (const A, B: TTemporalInteger) R: TTemporalInteger;
operator - (const A, B: TTemporalInteger) R: TTemporalInteger;
operator - (const A: TTemporalInteger) R: TTemporalInteger;
operator * (const A: TTemporalInteger; B: Int64) R: TTemporalInteger;
operator = (const A, B: TTemporalInteger) R: Boolean;
operator <> (const A, B: TTemporalInteger) R: Boolean;
operator < (const A, B: TTemporalInteger) R: Boolean;
operator <= (const A, B: TTemporalInteger) R: Boolean;
operator > (const A, B: TTemporalInteger) R: Boolean;
operator >= (const A, B: TTemporalInteger) R: Boolean;

function WideCompare(const A, B: TTemporalInteger): Integer;
function WideSign(const Value: TTemporalInteger): Integer; inline;
function WideIsZero(const Value: TTemporalInteger): Boolean; inline;
function WideAbs(const Value: TTemporalInteger): TTemporalInteger;
{ Truncating division (the quotient rounds toward zero, the remainder
  has the dividend's sign). }
procedure WideDivMod(const Dividend, Divisor: TTemporalInteger; out Quotient, Remainder: TTemporalInteger);
procedure WideDivModInt64(const Dividend: TTemporalInteger; Divisor: Int64; out Quotient: TTemporalInteger;
  out Remainder: Int64);
{ Floor division and its non-negative remainder by a positive divisor. }
procedure WideFloorDivMod(const Dividend: TTemporalInteger; Divisor: Int64; out Quotient: TTemporalInteger;
  out Remainder: Int64);
function WideIsEven(const Value: TTemporalInteger): Boolean; inline;

{ Rounding (ECMA-262 Temporal, "Rounding"). }
function UnsignedRoundingMode(Mode: TRoundingMode; Negative: Boolean): TUnsignedRoundingMode;
{ Chooses R1 or R2 given Comparison (the remainder against half the
  increment: -1 below, 0 at, 1 above) and whether R1 is even. }
function ApplyUnsignedRounding(Comparison: Integer; R1IsEven: Boolean; Mode: TUnsignedRoundingMode): Boolean;
function NegateRoundingMode(Mode: TRoundingMode): TRoundingMode;
{ RoundNumberToIncrement for integers. }
function RoundInt64ToIncrement(Quantity, Increment: Int64; Mode: TRoundingMode): Int64;
function RoundWideToIncrement(const Quantity: TTemporalInteger; const Increment: TTemporalInteger;
  Mode: TRoundingMode): TTemporalInteger;
{ RoundNumberToIncrementAsIfPositive (epoch nanoseconds). }
function RoundWideToIncrementAsIfPositive(const Quantity: TTemporalInteger; Increment: Int64;
  Mode: TRoundingMode): TTemporalInteger;

implementation

uses
  Math;

{ Unsigned 128-bit magnitudes }

type
  TMagnitude = record
    Low, High: QWord;
  end;

function Magnitude(const Value: TTemporalInteger): TMagnitude;
var
  Negated: TTemporalInteger;
begin
  if Value.High < 0 then
  begin
    Negated := -Value;
    Result.Low := Negated.Low;
    Result.High := QWord(Negated.High);
  end
  else
  begin
    Result.Low := Value.Low;
    Result.High := QWord(Value.High);
  end;
end;

function FromMagnitude(const Value: TMagnitude; Negative: Boolean): TTemporalInteger;
begin
  Result.Low := Value.Low;
  Result.High := Int64(Value.High);
  if Negative then
    Result := -Result;
end;

function MagnitudeLess(const A, B: TMagnitude): Boolean; inline;
begin
  if A.High <> B.High then
    Result := A.High < B.High
  else
    Result := A.Low < B.Low;
end;

procedure MagnitudeSubtract(var A: TMagnitude; const B: TMagnitude); inline;
var
  Borrow: QWord;
begin
  Borrow := Ord(A.Low < B.Low);
  A.Low := A.Low - B.Low;
  A.High := A.High - B.High - Borrow;
end;

procedure MagnitudeShiftLeft(var A: TMagnitude); inline;
begin
  A.High := (A.High shl 1) or (A.Low shr 63);
  A.Low := A.Low shl 1;
end;

function MagnitudeIsZero(const A: TMagnitude): Boolean; inline;
begin
  Result := (A.Low = 0) and (A.High = 0);
end;

function MagnitudeBitLength(const A: TMagnitude): Integer;
begin
  if A.High <> 0 then
    Result := 64 + BsrQWord(A.High) + 1
  else if A.Low <> 0 then
    Result := BsrQWord(A.Low) + 1
  else
    Result := 0;
end;

function MagnitudeBit(const A: TMagnitude; Index: Integer): Boolean; inline;
begin
  if Index >= 64 then
    Result := ((A.High shr (Index - 64)) and 1) <> 0
  else
    Result := ((A.Low shr Index) and 1) <> 0;
end;

{ Divides by a divisor below 2^32, limb by limb. }
procedure MagnitudeDivModSmall(const A: TMagnitude; Divisor: QWord; out Quotient: TMagnitude;
  out Remainder: QWord);
var
  Limbs: array[0..3] of QWord;
  Index: Integer;
  Current: QWord;
begin
  Limbs[3] := A.High shr 32;
  Limbs[2] := A.High and $FFFFFFFF;
  Limbs[1] := A.Low shr 32;
  Limbs[0] := A.Low and $FFFFFFFF;
  Remainder := 0;
  for Index := 3 downto 0 do
  begin
    Current := (Remainder shl 32) or Limbs[Index];
    Limbs[Index] := Current div Divisor;
    Remainder := Current mod Divisor;
  end;
  Quotient.High := (Limbs[3] shl 32) or Limbs[2];
  Quotient.Low := (Limbs[1] shl 32) or Limbs[0];
end;

procedure MagnitudeDivMod(const A, B: TMagnitude; out Quotient, Remainder: TMagnitude);
var
  Index: Integer;
  Small: QWord;
begin
  if (B.High = 0) and (B.Low < $100000000) then
  begin
    MagnitudeDivModSmall(A, B.Low, Quotient, Small);
    Remainder.Low := Small;
    Remainder.High := 0;
    Exit;
  end;
  if (A.High = 0) and (B.High = 0) then
  begin
    Quotient.High := 0;
    Quotient.Low := A.Low div B.Low;
    Remainder.High := 0;
    Remainder.Low := A.Low mod B.Low;
    Exit;
  end;
  Quotient.Low := 0;
  Quotient.High := 0;
  Remainder.Low := 0;
  Remainder.High := 0;
  for Index := MagnitudeBitLength(A) - 1 downto 0 do
  begin
    MagnitudeShiftLeft(Remainder);
    if MagnitudeBit(A, Index) then
      Remainder.Low := Remainder.Low or 1;
    MagnitudeShiftLeft(Quotient);
    if not MagnitudeLess(Remainder, B) then
    begin
      MagnitudeSubtract(Remainder, B);
      Quotient.Low := Quotient.Low or 1;
    end;
  end;
end;

{ Conversions }

function WideInteger(Value: Int64): TTemporalInteger;
begin
  Result.Low := QWord(Value);
  if Value < 0 then
    Result.High := -1
  else
    Result.High := 0;
end;

function WideFromDouble(Value: Double): TTemporalInteger;
var
  Negative: Boolean;
  Bits: QWord;
  Exponent: Integer;
  Mantissa: QWord;
  Result_: TMagnitude;
begin
  Negative := Value < 0;
  Value := Abs(Value);
  if Value < 9007199254740992.0 then
    Exit(WideInteger(Trunc(IfThen(Negative, -Value, Value))));
  Bits := PQWord(@Value)^;
  Exponent := Integer((Bits shr 52) and $7FF) - 1075;
  Mantissa := (Bits and $FFFFFFFFFFFFF) or (QWord(1) shl 52);
  { Value = Mantissa * 2^Exponent with Exponent > 0. }
  if Exponent >= 64 then
  begin
    Result_.High := Mantissa shl (Exponent - 64);
    Result_.Low := 0;
  end
  else
  begin
    Result_.Low := Mantissa shl Exponent;
    Result_.High := Mantissa shr (64 - Exponent);
  end;
  Result := FromMagnitude(Result_, Negative);
end;

function WideToInt64(const Value: TTemporalInteger): Int64;
begin
  Result := Int64(Value.Low);
end;

function WideFitsInt64(const Value: TTemporalInteger): Boolean;
begin
  if Value.High = 0 then
    Result := Value.Low < QWord($8000000000000000)
  else if Value.High = -1 then
    Result := Value.Low >= QWord($8000000000000000)
  else
    Result := False;
end;

{ Builds a double from a magnitude with at least 54 significant bits
  already shifted: Bits holds the leading bits (bit 63 set), Exponent is
  the power of two of bit 63, Sticky tells whether anything non-zero was
  dropped below them. }
function AssembleDouble(Bits: QWord; Exponent: Integer; Sticky, Negative: Boolean): Double;
var
  Mantissa, Rest: QWord;
  Half: QWord;
  Encoded: QWord;
begin
  { Keep 53 bits; the 11 below decide the rounding. }
  Mantissa := Bits shr 11;
  Rest := Bits and $7FF;
  Half := $400;
  if (Rest > Half) or ((Rest = Half) and (Sticky or ((Mantissa and 1) <> 0))) then
  begin
    Inc(Mantissa);
    if Mantissa = (QWord(1) shl 53) then
    begin
      Mantissa := Mantissa shr 1;
      Inc(Exponent);
    end;
  end;
  { The value is Mantissa * 2^(Exponent - 52). }
  Encoded := (QWord(Exponent + 1023) shl 52) or (Mantissa and $FFFFFFFFFFFFF);
  if Negative then
    Encoded := Encoded or QWord($8000000000000000);
  Result := PDouble(@Encoded)^;
end;

function WideToDouble(const Value: TTemporalInteger): Double;
var
  Size: TMagnitude;
  Length, Shift: Integer;
  Bits: QWord;
  Sticky: Boolean;
begin
  if WideFitsInt64(Value) and (Abs(WideToInt64(Value)) < (Int64(1) shl 53)) then
    Exit(WideToInt64(Value));
  Size := Magnitude(Value);
  Length := MagnitudeBitLength(Size);
  { Bring the leading bit to bit 63 of Bits. }
  Shift := Length - 64;
  if Shift <= 0 then
  begin
    Bits := Size.Low shl (-Shift);
    Sticky := False;
  end
  else if Shift >= 64 then
  begin
    Bits := Size.High shl (128 - Length);
    Sticky := Size.Low <> 0;
    if Shift > 64 then
      Sticky := Sticky or ((Size.High and ((QWord(1) shl (Shift - 64)) - 1)) <> 0);
  end
  else
  begin
    Bits := (Size.Low shr Shift) or (Size.High shl (64 - Shift));
    Sticky := (Size.Low and ((QWord(1) shl Shift) - 1)) <> 0;
  end;
  Result := AssembleDouble(Bits, Length - 1, Sticky, Value.High < 0);
end;

function WideDivideToDouble(const Numerator, Denominator: TTemporalInteger): Double;
var
  A, B, Quotient, Remainder: TMagnitude;
  Bits: QWord;
  Count, Exponent, Length, Shift: Integer;
  Sticky, Started: Boolean;
begin
  if WideIsZero(Numerator) then
    Exit(0);
  A := Magnitude(Numerator);
  B := Magnitude(Denominator);
  MagnitudeDivMod(A, B, Quotient, Remainder);
  Length := MagnitudeBitLength(Quotient);
  Sticky := False;
  Bits := 0;
  Count := 0;
  if Length >= 64 then
  begin
    { The integer part alone gives 64 bits; what is below them only
      makes the result sticky. }
    Shift := Length - 64;
    if Shift = 0 then
      Bits := Quotient.Low
    else if Shift >= 64 then
    begin
      Bits := Quotient.High shl (128 - Length);
      Sticky := (Quotient.Low <> 0) or
        ((Shift > 64) and ((Quotient.High and ((QWord(1) shl (Shift - 64)) - 1)) <> 0));
    end
    else
    begin
      Bits := (Quotient.Low shr Shift) or (Quotient.High shl (64 - Shift));
      Sticky := (Quotient.Low and ((QWord(1) shl Shift) - 1)) <> 0;
    end;
    Count := 64;
    Exponent := Length - 1;
  end
  else if Length > 0 then
  begin
    Bits := Quotient.Low;
    Count := Length;
    Exponent := Length - 1;
  end
  else
    Exponent := -1;
  Started := Count > 0;
  { Then the binary digits of the fraction Remainder / B. }
  while Count < 64 do
  begin
    MagnitudeShiftLeft(Remainder);
    if not MagnitudeLess(Remainder, B) then
    begin
      MagnitudeSubtract(Remainder, B);
      Bits := (Bits shl 1) or 1;
      Started := True;
      Inc(Count);
    end
    else if Started then
    begin
      Bits := Bits shl 1;
      Inc(Count);
    end
    else
      Dec(Exponent);
  end;
  Sticky := Sticky or not MagnitudeIsZero(Remainder);
  Result := AssembleDouble(Bits, Exponent, Sticky, (Numerator.High < 0) <> (Denominator.High < 0));
end;

function WideToText(const Value: TTemporalInteger): string;
var
  Size, Quotient: TMagnitude;
  Digit: QWord;
begin
  if WideIsZero(Value) then
    Exit('0');
  Size := Magnitude(Value);
  Result := '';
  while not MagnitudeIsZero(Size) do
  begin
    MagnitudeDivModSmall(Size, 10, Quotient, Digit);
    Result := Chr(Ord('0') + Digit) + Result;
    Size := Quotient;
  end;
  if Value.High < 0 then
    Result := '-' + Result;
end;

{ Arithmetic }

operator + (const A, B: TTemporalInteger) R: TTemporalInteger;
begin
  R.Low := A.Low + B.Low;
  R.High := A.High + B.High + Int64(Ord(R.Low < A.Low));
end;

operator - (const A, B: TTemporalInteger) R: TTemporalInteger;
begin
  R.Low := A.Low - B.Low;
  R.High := A.High - B.High - Int64(Ord(A.Low < B.Low));
end;

operator - (const A: TTemporalInteger) R: TTemporalInteger;
begin
  R.Low := not A.Low + 1;
  R.High := not A.High + Int64(Ord(R.Low = 0));
end;

{ The full 128-bit product of two 64-bit unsigned numbers. }
procedure MultiplyUnsigned(A, B: QWord; out Low, High: QWord);
var
  A0, A1, B0, B1, P00, P01, P10, P11, Middle: QWord;
begin
  A0 := A and $FFFFFFFF;
  A1 := A shr 32;
  B0 := B and $FFFFFFFF;
  B1 := B shr 32;
  P00 := A0 * B0;
  P01 := A0 * B1;
  P10 := A1 * B0;
  P11 := A1 * B1;
  Middle := (P00 shr 32) + (P01 and $FFFFFFFF) + (P10 and $FFFFFFFF);
  Low := (Middle shl 32) or (P00 and $FFFFFFFF);
  High := P11 + (P01 shr 32) + (P10 shr 32) + (Middle shr 32);
end;

operator * (const A: TTemporalInteger; B: Int64) R: TTemporalInteger;
var
  Size: TMagnitude;
  Factor, Low, High, CrossLow, CrossHigh: QWord;
  Negative: Boolean;
begin
  Negative := (A.High < 0) <> (B < 0);
  Size := Magnitude(A);
  if B < 0 then
    Factor := QWord(-B)
  else
    Factor := QWord(B);
  MultiplyUnsigned(Size.Low, Factor, Low, High);
  MultiplyUnsigned(Size.High, Factor, CrossLow, CrossHigh);
  Size.Low := Low;
  Size.High := High + CrossLow;
  R := FromMagnitude(Size, Negative);
end;

function WideCompare(const A, B: TTemporalInteger): Integer;
begin
  if A.High <> B.High then
  begin
    if A.High < B.High then
      Exit(-1);
    Exit(1);
  end;
  if A.Low = B.Low then
    Result := 0
  else if A.Low < B.Low then
    Result := -1
  else
    Result := 1;
end;

operator = (const A, B: TTemporalInteger) R: Boolean;
begin
  R := (A.Low = B.Low) and (A.High = B.High);
end;

operator <> (const A, B: TTemporalInteger) R: Boolean;
begin
  R := (A.Low <> B.Low) or (A.High <> B.High);
end;

operator < (const A, B: TTemporalInteger) R: Boolean;
begin
  R := WideCompare(A, B) < 0;
end;

operator <= (const A, B: TTemporalInteger) R: Boolean;
begin
  R := WideCompare(A, B) <= 0;
end;

operator > (const A, B: TTemporalInteger) R: Boolean;
begin
  R := WideCompare(A, B) > 0;
end;

operator >= (const A, B: TTemporalInteger) R: Boolean;
begin
  R := WideCompare(A, B) >= 0;
end;

function WideSign(const Value: TTemporalInteger): Integer;
begin
  if Value.High < 0 then
    Result := -1
  else if (Value.High = 0) and (Value.Low = 0) then
    Result := 0
  else
    Result := 1;
end;

function WideIsZero(const Value: TTemporalInteger): Boolean;
begin
  Result := (Value.High = 0) and (Value.Low = 0);
end;

function WideAbs(const Value: TTemporalInteger): TTemporalInteger;
begin
  if Value.High < 0 then
    Result := -Value
  else
    Result := Value;
end;

function WideIsEven(const Value: TTemporalInteger): Boolean;
begin
  Result := (Value.Low and 1) = 0;
end;

procedure WideDivMod(const Dividend, Divisor: TTemporalInteger; out Quotient, Remainder: TTemporalInteger);
var
  QuotientSize, RemainderSize: TMagnitude;
begin
  MagnitudeDivMod(Magnitude(Dividend), Magnitude(Divisor), QuotientSize, RemainderSize);
  Quotient := FromMagnitude(QuotientSize, (Dividend.High < 0) <> (Divisor.High < 0));
  Remainder := FromMagnitude(RemainderSize, Dividend.High < 0);
end;

procedure WideDivModInt64(const Dividend: TTemporalInteger; Divisor: Int64; out Quotient: TTemporalInteger;
  out Remainder: Int64);
var
  Rest: TTemporalInteger;
begin
  WideDivMod(Dividend, WideInteger(Divisor), Quotient, Rest);
  Remainder := WideToInt64(Rest);
end;

procedure WideFloorDivMod(const Dividend: TTemporalInteger; Divisor: Int64; out Quotient: TTemporalInteger;
  out Remainder: Int64);
begin
  WideDivModInt64(Dividend, Divisor, Quotient, Remainder);
  if Remainder < 0 then
  begin
    Inc(Remainder, Divisor);
    Quotient := Quotient - WideInteger(1);
  end;
end;

{ Rounding }

function UnsignedRoundingMode(Mode: TRoundingMode; Negative: Boolean): TUnsignedRoundingMode;
begin
  case Mode of
    rmCeil:
      if Negative then Result := urZero else Result := urInfinity;
    rmFloor:
      if Negative then Result := urInfinity else Result := urZero;
    rmExpand:
      Result := urInfinity;
    rmTrunc:
      Result := urZero;
    rmHalfCeil:
      if Negative then Result := urHalfZero else Result := urHalfInfinity;
    rmHalfFloor:
      if Negative then Result := urHalfInfinity else Result := urHalfZero;
    rmHalfExpand:
      Result := urHalfInfinity;
    rmHalfTrunc:
      Result := urHalfZero;
  else
    Result := urHalfEven;
  end;
end;

function ApplyUnsignedRounding(Comparison: Integer; R1IsEven: Boolean; Mode: TUnsignedRoundingMode): Boolean;
begin
  { True chooses the larger candidate R2. }
  case Mode of
    urZero: Exit(False);
    urInfinity: Exit(True);
  end;
  if Comparison < 0 then
    Exit(False);
  if Comparison > 0 then
    Exit(True);
  case Mode of
    urHalfZero: Result := False;
    urHalfInfinity: Result := True;
  else
    Result := not R1IsEven;
  end;
end;

function NegateRoundingMode(Mode: TRoundingMode): TRoundingMode;
begin
  case Mode of
    rmCeil: Result := rmFloor;
    rmFloor: Result := rmCeil;
    rmHalfCeil: Result := rmHalfFloor;
    rmHalfFloor: Result := rmHalfCeil;
  else
    Result := Mode;
  end;
end;

function RoundWideToIncrement(const Quantity: TTemporalInteger; const Increment: TTemporalInteger;
  Mode: TRoundingMode): TTemporalInteger;
var
  Quotient, Remainder, R1, Doubled: TTemporalInteger;
  Negative: Boolean;
  Comparison: Integer;
begin
  WideDivMod(Quantity, Increment, Quotient, Remainder);
  Negative := Quantity.High < 0;
  R1 := WideAbs(Quotient);
  if not WideIsZero(Remainder) then
  begin
    Doubled := WideAbs(Remainder) * 2;
    Comparison := WideCompare(Doubled, Increment);
    if ApplyUnsignedRounding(Comparison, WideIsEven(R1), UnsignedRoundingMode(Mode, Negative)) then
      R1 := R1 + WideInteger(1);
  end;
  if Negative then
    R1 := -R1;
  { Multiply by the increment (it fits 64 bits or the product is
    computed in two halves). }
  if WideFitsInt64(Increment) then
    Result := R1 * WideToInt64(Increment)
  else
    Result := Increment * WideToInt64(R1);
end;

function RoundInt64ToIncrement(Quantity, Increment: Int64; Mode: TRoundingMode): Int64;
begin
  Result := WideToInt64(RoundWideToIncrement(WideInteger(Quantity), WideInteger(Increment), Mode));
end;

function RoundWideToIncrementAsIfPositive(const Quantity: TTemporalInteger; Increment: Int64;
  Mode: TRoundingMode): TTemporalInteger;
var
  Quotient, R1: TTemporalInteger;
  Remainder: Int64;
  Comparison: Integer;
begin
  WideFloorDivMod(Quantity, Increment, Quotient, Remainder);
  R1 := Quotient;
  if Remainder <> 0 then
  begin
    if Remainder * 2 < Increment then
      Comparison := -1
    else if Remainder * 2 = Increment then
      Comparison := 0
    else
      Comparison := 1;
    if ApplyUnsignedRounding(Comparison, WideIsEven(R1), UnsignedRoundingMode(Mode, False)) then
      R1 := R1 + WideInteger(1);
  end;
  Result := R1 * Increment;
end;

end.
