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

  The algorithm is that of Arm's optimized-routines (Copyright (c) 2018,
  Arm Limited, MIT licence) as musl 1.2.5 carries it in src/math/pow.c.
}

{
  Math.pow (and **) for finite, non-trivial operands, correctly rounded
  in all but the rarest cases (worst case 0.54 ulp): what glibc, musl
  and the other current libms return, and so what Firefox gives (its
  Math.cpp calls the platform's pow because they agree). The runtime's
  Power goes through x87 logarithms whose error, multiplied by the
  exponent, shows in the last place (10 ** 125 was not 1e125).

  log(x) is computed with about 68 bits (a double and a tail), multiplied
  by y exactly enough, and exp is taken of the pair. The algorithm's
  fused multiply-add form is followed (each FMA there only recovers a
  product's rounding error, found here exactly without one), which is
  what glibc runs on current x86-64 processors and is the more accurate
  of the two: 10 ** 126 is 1e126 by it, an ulp above by the other.
}
unit Js.MathPower;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

{ pow(X, Y) per C99 Annex F (the caller applies ECMAScript's own special
  cases first: a NaN exponent, and +-1 to an infinite power). }
function CorrectlyRoundedPower(X, Y: Double): Double;

implementation

uses
  Js.FloatWords,
  Js.MathPowerTables;

const
  TableSize = 128;
  LogTableBitCount = 7;
  ExpTableBitCount = 7;
  { The start of the interval [OFF, 2 OFF) a mantissa is reduced into. }
  LogReductionOffset = QWord($3FE6955500000000);
  SignBias = QWord($800) shl ExpTableBitCount;
  OneBits = QWord($3FF0000000000000);

function Top12(X: Double): LongWord; inline;
begin
  Result := LongWord(PQWord(@X)^ shr 52);
end;

function Bits(X: Double): QWord; inline;
begin
  Result := PQWord(@X)^;
end;

{ The rounding error of A * B (Product = A * B rounded): exact, as
  Dekker's two-product finds it, which is what the fused multiply-add
  forms of the algorithm (glibc's on processors with FMA) compute. }
function ProductError(A, B, Product: Double): Double;
const
  Splitter: Double = 134217729.0; { 2^27 + 1 }
var
  T, AHigh, ALow, BHigh, BLow: Double;
begin
  T := Splitter * A;
  AHigh := T - (T - A);
  ALow := A - AHigh;
  T := Splitter * B;
  BHigh := T - (T - B);
  BLow := B - BHigh;
  Result := ((AHigh * BHigh - Product) + AHigh * BLow + ALow * BHigh) + ALow * BLow;
end;

{ log(X) as Result + Tail, Tail adding about 15 bits; IX is X's bits, a
  subnormal normalized with the exponent running negative. }
function LogWithTail(IX: QWord; out Tail: Double): Double;
var
  Z, R, KD, Hi, T1, T2, Lo, Lo1, Lo2, P, InvC, LogC, LogCTail: Double;
  Product, AR, AR2, AR3, Lo3, Lo4: Double;
  A0, A1, A2, A3, A4, A5, A6: Double;
  IZ, Reduced: QWord;
  K: Int64;
  Index: Integer;
begin
  Reduced := IX - LogReductionOffset;
  Index := Integer((Reduced shr (52 - LogTableBitCount)) mod TableSize);
  K := SarInt64(Int64(Reduced), 52);
  IZ := IX - (Reduced and (QWord($FFF) shl 52));
  Z := DoubleFromBits(IZ);
  KD := K;
  InvC := DoubleFromBits(LogTableBits[Index, 0]);
  LogC := DoubleFromBits(LogTableBits[Index, 1]);
  LogCTail := DoubleFromBits(LogTableBits[Index, 2]);
  { R = Z * InvC - 1, exact (1/c has few bits and |Z/c - 1| < 1/128);
    the product rounded is within [1/2, 2], so subtracting 1 is exact. }
  Product := Z * InvC;
  R := (Product - 1.0) + ProductError(Z, InvC, Product);
  T1 := KD * DoubleFromBits(Ln2HighBits) + LogC;
  T2 := T1 + R;
  Lo1 := KD * DoubleFromBits(Ln2LowBits) + LogCTail;
  Lo2 := T1 - T2 + R;
  A0 := DoubleFromBits(LogPolynomialBits[0]);
  A1 := DoubleFromBits(LogPolynomialBits[1]);
  A2 := DoubleFromBits(LogPolynomialBits[2]);
  A3 := DoubleFromBits(LogPolynomialBits[3]);
  A4 := DoubleFromBits(LogPolynomialBits[4]);
  A5 := DoubleFromBits(LogPolynomialBits[5]);
  A6 := DoubleFromBits(LogPolynomialBits[6]);
  AR := A0 * R;
  AR2 := R * AR;
  AR3 := R * AR2;
  Hi := T2 + AR2;
  Lo3 := ProductError(AR, R, AR2);
  Lo4 := T2 - Hi + AR2;
  P := AR3 * (A1 + R * A2 + AR2 * (A3 + R * A4 + AR2 * (A5 + R * A6)));
  Lo := Lo1 + Lo2 + Lo3 + Lo4 + P;
  Result := Hi + Lo;
  Tail := Hi - Result + Lo;
end;

{ Scale * (1 + Fraction) where the exponent in ScaleBits may have
  overflowed (K > 0) or needs the subnormal range (K < 0). }
function ExpNearLimits(Fraction: Double; ScaleBits, KI: QWord): Double;
var
  Scale, Y, Hi, Lo, One: Double;
begin
  if (KI and $80000000) = 0 then
  begin
    Dec(ScaleBits, QWord(1009) shl 52);
    Scale := DoubleFromBits(ScaleBits);
    Exit(DoubleFromBits(QWord(1023 + 1009) shl 52) * (Scale + Scale * Fraction));
  end;
  Inc(ScaleBits, QWord(1022) shl 52);
  Scale := DoubleFromBits(ScaleBits);
  Y := Scale + Scale * Fraction;
  if Abs(Y) < 1.0 then
  begin
    { Rounded to the final precision before going subnormal, against
      double rounding. }
    One := 1.0;
    if Y < 0.0 then
      One := -1.0;
    Lo := Scale - Y + Scale * Fraction;
    Hi := One + Y;
    Lo := One - Hi + Y + Lo;
    Y := (Hi + Lo) - One;
    if Y = 0.0 then
      Y := DoubleFromBits(ScaleBits and QWord($8000000000000000));
  end;
  Result := DoubleFromBits(QWord($0010000000000000)) * Y;
end;

{ Sign * exp(X + XTail), the sign set by SignBiasBits (SignBias or 0). }
function ExpWithTail(X, XTail: Double; SignBiasBits: QWord): Double;
var
  AbsTop: LongWord;
  KI, Index, Top, ScaleBits: QWord;
  KD, Z, R, R2, Scale, Tail, Fraction, Shift: Double;
  C2, C3, C4, C5: Double;
begin
  AbsTop := Top12(X) and $7FF;
  if LongWord(AbsTop - $3C9) >= LongWord($408 - $3C9) then
  begin
    if LongWord(AbsTop - $3C9) >= $80000000 then
    begin
      { Tiny: 1 rounded as the sum would be. }
      if SignBiasBits <> 0 then
        Exit(-(1.0 + X));
      Exit(1.0 + X);
    end;
    if AbsTop >= $409 then
    begin
      if (Bits(X) shr 63) <> 0 then
      begin
        if SignBiasBits <> 0 then
          Exit(-0.0);
        Exit(0.0);
      end;
      if SignBiasBits <> 0 then
        Exit(NegativeInfinity);
      Exit(PositiveInfinity);
    end;
    { Large X is handled near the limits below. }
    AbsTop := 0;
  end;
  Shift := DoubleFromBits(RoundingShiftBits);
  Z := DoubleFromBits(InverseLn2TimesNBits) * X;
  KD := Z + Shift;
  KI := Bits(KD);
  KD := KD - Shift;
  R := X + KD * DoubleFromBits(NegativeLn2HighOverNBits) + KD * DoubleFromBits(NegativeLn2LowOverNBits);
  R := R + XTail;
  Index := 2 * (KI mod TableSize);
  Top := (KI + SignBiasBits) shl (52 - ExpTableBitCount);
  Tail := DoubleFromBits(ExpTableBits[Index]);
  ScaleBits := ExpTableBits[Index + 1] + Top;
  C2 := DoubleFromBits(ExpPolynomialBits[0]);
  C3 := DoubleFromBits(ExpPolynomialBits[1]);
  C4 := DoubleFromBits(ExpPolynomialBits[2]);
  C5 := DoubleFromBits(ExpPolynomialBits[3]);
  R2 := R * R;
  Fraction := Tail + R + R2 * (C2 + R * C3) + R2 * R2 * (C4 + R * C5);
  if AbsTop = 0 then
    Exit(ExpNearLimits(Fraction, ScaleBits, KI));
  Scale := DoubleFromBits(ScaleBits);
  Result := Scale + Scale * Fraction;
end;

{ 0 not an integer, 1 an odd integer, 2 an even one (IY finite, not 0). }
function IntegerKind(IY: QWord): Integer;
var
  E: Integer;
begin
  E := Integer((IY shr 52) and $7FF);
  if E < $3FF then
    Exit(0);
  if E > $3FF + 52 then
    Exit(2);
  if (IY and ((QWord(1) shl ($3FF + 52 - E)) - 1)) <> 0 then
    Exit(0);
  if (IY and (QWord(1) shl ($3FF + 52 - E))) <> 0 then
    Exit(1);
  Result := 2;
end;

{ The bits of a zero, an infinity or a NaN. }
function IsZeroInfinityOrNaN(I: QWord): Boolean; inline;
begin
  Result := QWord(2 * I - 1) >= QWord(2 * PositiveInfinityBits - 1);
end;

function CorrectlyRoundedPower(X, Y: Double): Double;
var
  SignBiasBits, IX, IY: QWord;
  TopX, TopY: LongWord;
  Lo, Hi, EHi, ELo, X2: Double;
  Kind: Integer;
begin
  SignBiasBits := 0;
  IX := Bits(X);
  IY := Bits(Y);
  TopX := Top12(X);
  TopY := Top12(Y);
  if (LongWord(TopX - 1) >= LongWord($7FF - 1)) or
    (LongWord((TopY and $7FF) - $3BE) >= LongWord($43E - $3BE)) then
  begin
    { X below 2^-1022, infinite or NaN; or |Y| below 2^-65, at least
      2^63, or NaN. }
    if IsZeroInfinityOrNaN(IY) then
    begin
      if QWord(2 * IY) = 0 then
        Exit(1.0);
      if IX = OneBits then
        Exit(1.0);
      if (QWord(2 * IX) > QWord(2 * PositiveInfinityBits)) or (QWord(2 * IY) > QWord(2 * PositiveInfinityBits)) then
        Exit(X + Y);
      if QWord(2 * IX) = QWord(2 * OneBits) then
        Exit(1.0);
      if (QWord(2 * IX) < QWord(2 * OneBits)) = ((IY shr 63) = 0) then
        Exit(0.0);
      Exit(Y * Y);
    end;
    if IsZeroInfinityOrNaN(IX) then
    begin
      X2 := X * X;
      if ((IX shr 63) <> 0) and (IntegerKind(IY) = 1) then
        X2 := -X2;
      if (IY shr 63) <> 0 then
      begin
        { 1 / X2 without raising the division by zero. }
        if X2 = 0 then
        begin
          if (Bits(X2) shr 63) <> 0 then
            Exit(NegativeInfinity);
          Exit(PositiveInfinity);
        end;
        Exit(1 / X2);
      end;
      Exit(X2);
    end;
    { X and Y finite and not zero. }
    if (IX shr 63) <> 0 then
    begin
      Kind := IntegerKind(IY);
      if Kind = 0 then
        Exit(NotANumber);
      if Kind = 1 then
        SignBiasBits := SignBias;
      IX := IX and QWord($7FFFFFFFFFFFFFFF);
      TopX := TopX and $7FF;
    end;
    if LongWord((TopY and $7FF) - $3BE) >= LongWord($43E - $3BE) then
    begin
      if IX = OneBits then
        Exit(1.0);
      if (TopY and $7FF) < $3BE then
      begin
        { |Y| below 2^-65: 1 + Y log X rounds to 1 +- Y. }
        if IX > OneBits then
          Exit(1.0 + Y);
        Exit(1.0 - Y);
      end;
      if (IX > OneBits) = (TopY < $800) then
        Exit(PositiveInfinity);
      Exit(0.0);
    end;
    if TopX = 0 then
    begin
      { A subnormal X normalized, its exponent going negative. }
      IX := Bits(X * DoubleFromBits(QWord(1023 + 52) shl 52));
      IX := IX and QWord($7FFFFFFFFFFFFFFF);
      Dec(IX, QWord(52) shl 52);
    end;
  end;
  Hi := LogWithTail(IX, Lo);
  { Y * (Hi + Lo) as EHi + ELo. }
  EHi := Y * Hi;
  ELo := Y * Lo + ProductError(Y, Hi, EHi);
  Result := ExpWithTail(EHi, ELo, SignBiasBits);
end;

end.
