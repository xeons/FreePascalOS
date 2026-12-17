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

  The algorithms and constants are those of fdlibm (Copyright (C) 1993,
  2004 by Sun Microsystems, Inc. "Developed at SunPro, a Sun
  Microsystems, Inc. business. Permission to use, copy, modify, and
  distribute this software is freely granted, provided that this notice
  is preserved.") as FreeBSD's msun keeps them.
}

{
  Math.exp, Math.expm1, Math.log and Math.log1p as fdlibm computes them,
  which is what both SpiderMonkey and V8 use, so results agree with
  theirs to the last bit (the runtime's x87 versions differ in the last
  place now and then). ScaledExp is exp(X) * 2^Exponent without the
  intermediate overflow, for cosh and sinh near their limits.
}
unit Js.MathExponential;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

function FdlibmExp(X: Double): Double;
function FdlibmExpm1(X: Double): Double;
function FdlibmLog(X: Double): Double;
function FdlibmLog1p(X: Double): Double;
function ScaledExp(X: Double; Exponent: Integer): Double;

implementation

uses
  Js.FloatWords;

const
  OverflowThreshold: Double = 7.09782712893383973096e+02;
  UnderflowThreshold: Double = -7.45133219101941108420e+02;
  Ln2High: Double = 6.93147180369123816490e-01;
  Ln2Low: Double = 1.90821492927058770002e-10;
  InverseLn2: Double = 1.44269504088896338700e+00;
  TwoTo54: Double = 1.80143985094819840000e+16;
  TwoTo1023: Double = 8.98846567431157953865e+307;
  TwoToMinus1000: Double = 9.33263618503218878990e-302;
  Tiny: Double = 1.0e-300;
  NumberE: Double = 2.7182818284590452354;
  OneThird: Double = 0.33333333333333333;
  TwoThirds: Double = 0.66666666666666666;

  P1: Double = 1.66666666666666019037e-01;
  P2: Double = -2.77777777770155933842e-03;
  P3: Double = 6.61375632143793436117e-05;
  P4: Double = -1.65339022054652515390e-06;
  P5: Double = 4.13813679705723846039e-08;

  Q1: Double = -3.33333333333331316428e-02;
  Q2: Double = 1.58730158725481460165e-03;
  Q3: Double = -7.93650757867487942473e-05;
  Q4: Double = 4.00821782732936239552e-06;
  Q5: Double = -2.01099218183624371326e-07;

  Lg1: Double = 6.666666666666735130e-01;
  Lg2: Double = 3.999999999940941908e-01;
  Lg3: Double = 2.857142874366239149e-01;
  Lg4: Double = 2.222219843214978396e-01;
  Lg5: Double = 1.818357216161805012e-01;
  Lg6: Double = 1.531383769920937332e-01;
  Lg7: Double = 1.479819860511658591e-01;

function FdlibmExp(X: Double): Double;
var
  Y, Hi, Lo, C, T, TwoToK: Double;
  K: Integer;
  Negative: Boolean;
  HX: LongWord;
begin
  Hi := 0.0;
  Lo := 0.0;
  K := 0;
  HX := HighWord(X);
  Negative := (HX shr 31) <> 0;
  HX := HX and $7FFFFFFF;
  if HX >= $40862E42 then
  begin
    if HX >= $7FF00000 then
    begin
      if ((HX and $FFFFF) or LowWord(X)) <> 0 then
        Exit(X);
      if Negative then
        Exit(0.0);
      Exit(X);
    end;
    if X > OverflowThreshold then
      Exit(PositiveInfinity);
    if X < UnderflowThreshold then
      Exit(0.0);
  end;
  if HX > $3FD62E42 then
  begin
    if HX < $3FF0A2B2 then
    begin
      if X = 1.0 then
        Exit(NumberE);
      if Negative then
      begin
        Hi := X + Ln2High;
        Lo := -Ln2Low;
        K := -1;
      end
      else
      begin
        Hi := X - Ln2High;
        Lo := Ln2Low;
        K := 1;
      end;
    end
    else
    begin
      if Negative then
        K := Trunc(InverseLn2 * X - 0.5)
      else
        K := Trunc(InverseLn2 * X + 0.5);
      T := K;
      Hi := X - T * Ln2High;
      Lo := T * Ln2Low;
    end;
    X := Hi - Lo;
  end
  else if HX < $3E300000 then
    Exit(1.0 + X)
  else
    K := 0;
  T := X * X;
  if K >= -1021 then
    TwoToK := FromWords(LongWord($3FF + K) shl 20, 0)
  else
    TwoToK := FromWords(LongWord($3FF + K + 1000) shl 20, 0);
  C := X - T * (P1 + T * (P2 + T * (P3 + T * (P4 + T * P5))));
  if K = 0 then
    Exit(1.0 - ((X * C) / (C - 2.0) - X));
  Y := 1.0 - ((Lo - (X * C) / (2.0 - C)) - Hi);
  if K >= -1021 then
  begin
    if K = 1024 then
      Exit(Y * 2.0 * TwoTo1023);
    Exit(Y * TwoToK);
  end;
  Result := Y * TwoToK * TwoToMinus1000;
end;

function FdlibmExpm1(X: Double): Double;
var
  Y, Hi, Lo, C, T, E, HXS, HFX, R1, TwoToK: Double;
  K: Integer;
  Negative: Boolean;
  HX: LongWord;
begin
  C := 0.0;
  HX := HighWord(X);
  Negative := (HX and $80000000) <> 0;
  HX := HX and $7FFFFFFF;
  if HX >= $4043687A then
  begin
    if HX >= $40862E42 then
    begin
      if HX >= $7FF00000 then
      begin
        if ((HX and $FFFFF) or LowWord(X)) <> 0 then
          Exit(X);
        if Negative then
          Exit(-1.0);
        Exit(X);
      end;
      if X > OverflowThreshold then
        Exit(PositiveInfinity);
    end;
    if Negative and (X + Tiny < 0.0) then
      Exit(Tiny - 1.0);
  end;
  if HX > $3FD62E42 then
  begin
    if HX < $3FF0A2B2 then
    begin
      if not Negative then
      begin
        Hi := X - Ln2High;
        Lo := Ln2Low;
        K := 1;
      end
      else
      begin
        Hi := X + Ln2High;
        Lo := -Ln2Low;
        K := -1;
      end;
    end
    else
    begin
      if Negative then
        K := Trunc(InverseLn2 * X - 0.5)
      else
        K := Trunc(InverseLn2 * X + 0.5);
      T := K;
      Hi := X - T * Ln2High;
      Lo := T * Ln2Low;
    end;
    X := Hi - Lo;
    C := (Hi - X) - Lo;
  end
  else if HX < $3C900000 then
    Exit(X)
  else
    K := 0;
  HFX := 0.5 * X;
  HXS := X * HFX;
  R1 := 1.0 + HXS * (Q1 + HXS * (Q2 + HXS * (Q3 + HXS * (Q4 + HXS * Q5))));
  T := 3.0 - R1 * HFX;
  E := HXS * ((R1 - T) / (6.0 - X * T));
  if K = 0 then
    Exit(X - (X * E - HXS));
  TwoToK := FromWords(LongWord($3FF + K) shl 20, 0);
  E := X * (E - C) - C;
  E := E - HXS;
  if K = -1 then
    Exit(0.5 * (X - E) - 0.5);
  if K = 1 then
  begin
    if X < -0.25 then
      Exit(-2.0 * (E - (X + 0.5)));
    Exit(1.0 + 2.0 * (X - E));
  end;
  if (K <= -2) or (K > 56) then
  begin
    Y := 1.0 - (E - X);
    if K = 1024 then
      Y := Y * 2.0 * TwoTo1023
    else
      Y := Y * TwoToK;
    Exit(Y - 1.0);
  end;
  if K < 20 then
  begin
    T := FromWords(LongWord($3FF00000 - ($200000 shr K)), 0);
    Y := T - (E - X);
    Y := Y * TwoToK;
  end
  else
  begin
    T := FromWords(LongWord(($3FF - K) shl 20), 0);
    Y := X - (E + T);
    Y := Y + 1.0;
    Y := Y * TwoToK;
  end;
  Result := Y;
end;

function FdlibmLog(X: Double): Double;
var
  HFSQ, F, S, Z, R, W, T1, T2, DK: Double;
  K, HX, I, J: LongInt;
begin
  HX := SignedHighWord(X);
  K := 0;
  if HX < $00100000 then
  begin
    if ((HX and $7FFFFFFF) or LongInt(LowWord(X))) = 0 then
      Exit(NegativeInfinity);
    if HX < 0 then
      Exit(NotANumber);
    Dec(K, 54);
    X := X * TwoTo54;
    HX := SignedHighWord(X);
  end;
  if HX >= $7FF00000 then
    Exit(X + X);
  Inc(K, (HX shr 20) - 1023);
  HX := HX and $000FFFFF;
  I := (HX + $95F64) and $100000;
  X := WithHighWord(X, LongWord(HX or (I xor $3FF00000)));
  Inc(K, I shr 20);
  F := X - 1.0;
  if ($000FFFFF and (2 + HX)) < 3 then
  begin
    if F = 0.0 then
    begin
      if K = 0 then
        Exit(0.0);
      DK := K;
      Exit(DK * Ln2High + DK * Ln2Low);
    end;
    R := F * F * (0.5 - OneThird * F);
    if K = 0 then
      Exit(F - R);
    DK := K;
    Exit(DK * Ln2High - ((R - DK * Ln2Low) - F));
  end;
  S := F / (2.0 + F);
  DK := K;
  Z := S * S;
  I := HX - $6147A;
  W := Z * Z;
  J := $6B851 - HX;
  T1 := W * (Lg2 + W * (Lg4 + W * Lg6));
  T2 := Z * (Lg1 + W * (Lg3 + W * (Lg5 + W * Lg7)));
  I := I or J;
  R := T2 + T1;
  if I > 0 then
  begin
    HFSQ := 0.5 * F * F;
    if K = 0 then
      Exit(F - (HFSQ - S * (HFSQ + R)));
    Exit(DK * Ln2High - ((HFSQ - (S * (HFSQ + R) + DK * Ln2Low)) - F));
  end;
  if K = 0 then
    Exit(F - S * (F - R));
  Result := DK * Ln2High - ((S * (F - R) - DK * Ln2Low) - F);
end;

function FdlibmLog1p(X: Double): Double;
var
  HFSQ, F, C, S, Z, R, U: Double;
  K, HX, HU, AX: LongInt;
begin
  F := 0.0;
  C := 0.0;
  HU := 0;
  HX := SignedHighWord(X);
  AX := HX and $7FFFFFFF;
  K := 1;
  if HX < $3FDA827A then
  begin
    if AX >= $3FF00000 then
    begin
      if X = -1.0 then
        Exit(NegativeInfinity);
      Exit(NotANumber);
    end;
    if AX < $3E200000 then
    begin
      if AX < $3C900000 then
        Exit(X);
      Exit(X - X * X * 0.5);
    end;
    if (HX > 0) or (HX <= LongInt($BFD2BEC4)) then
    begin
      K := 0;
      F := X;
      HU := 1;
    end;
  end;
  if HX >= $7FF00000 then
    Exit(X + X);
  if K <> 0 then
  begin
    if HX < $43400000 then
    begin
      U := 1.0 + X;
      HU := SignedHighWord(U);
      K := (HU shr 20) - 1023;
      if K > 0 then
        C := 1.0 - (U - X)
      else
        C := X - (U - 1.0);
      C := C / U;
    end
    else
    begin
      U := X;
      HU := SignedHighWord(U);
      K := (HU shr 20) - 1023;
      C := 0;
    end;
    HU := HU and $000FFFFF;
    if HU < $6A09E then
      U := WithHighWord(U, LongWord(HU or $3FF00000))
    else
    begin
      Inc(K);
      U := WithHighWord(U, LongWord(HU or $3FE00000));
      HU := ($00100000 - HU) shr 2;
    end;
    F := U - 1.0;
  end;
  HFSQ := 0.5 * F * F;
  if HU = 0 then
  begin
    if F = 0.0 then
    begin
      if K = 0 then
        Exit(0.0);
      C := C + K * Ln2Low;
      Exit(K * Ln2High + C);
    end;
    R := HFSQ * (1.0 - TwoThirds * F);
    if K = 0 then
      Exit(F - R);
    Exit(K * Ln2High - ((R - (K * Ln2Low + C)) - F));
  end;
  S := F / (2.0 + F);
  Z := S * S;
  R := Z * (Lg1 + Z * (Lg2 + Z * (Lg3 + Z * (Lg4 + Z * (Lg5 + Z * (Lg6 + Z * Lg7))))));
  if K = 0 then
    Exit(F - (HFSQ - S * (HFSQ + R)));
  Result := K * Ln2High - ((HFSQ - (S * (HFSQ + R) + (K * Ln2Low + C))) - F);
end;

function ScaledExp(X: Double; Exponent: Integer): Double;
const
  Reduction = 1799;
  ReductionLn2: Double = 1246.97177782734161156;
var
  Value, Scale: Double;
  HX: LongWord;
begin
  { exp(X - 1799 ln 2) as a mantissa and an exponent. }
  Value := FdlibmExp(X - ReductionLn2);
  HX := HighWord(Value);
  Inc(Exponent, Integer(HX shr 20) - ($3FF + 1023) + Reduction);
  Value := WithHighWord(Value, (HX and $FFFFF) or (LongWord($3FF + 1023) shl 20));
  Scale := FromWords(LongWord($3FF + Exponent) shl 20, 0);
  Result := Value * Scale;
end;

end.
