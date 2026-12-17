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
  Math.cbrt and two-argument Math.hypot as fdlibm computes them
  (SpiderMonkey uses fdlibm's hypot for exactly two arguments).
}
unit Js.MathRoots;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

function FdlibmCbrt(X: Double): Double;
function FdlibmHypot(X, Y: Double): Double;

implementation

uses
  Js.FloatWords;

const
  B1 = 715094163;
  B2 = 696219795;
  P0: Double = 1.87595182427177009643;
  P1: Double = -1.88497979543377169875;
  P2: Double = 1.621429720105354466140;
  P3: Double = -0.758397934778766047437;
  P4: Double = 0.145996192886612446982;

function FdlibmCbrt(X: Double): Double;
var
  R, S, T, W: Double;
  Sign, HX, High: LongWord;
  Bits: QWord;
begin
  HX := HighWord(X);
  Sign := HX and $80000000;
  HX := HX xor Sign;
  if HX >= $7FF00000 then
    Exit(X + X);
  if HX < $00100000 then
  begin
    if (HX or LowWord(X)) = 0 then
      Exit(X);
    T := FromWords($43500000, 0);
    T := T * X;
    High := HighWord(T);
    T := FromWords(Sign or ((High and $7FFFFFFF) div 3 + B2), 0);
  end
  else
    T := FromWords(Sign or (HX div 3 + B1), 0);
  R := (T * T) * (T / X);
  T := T * ((P0 + R * (P1 + R * P2)) + ((R * R) * R) * (P3 + R * P4));
  Bits := (PQWord(@T)^ + $80000000) and QWord($FFFFFFFFC0000000);
  T := DoubleFromBits(Bits);
  S := T * T;
  R := X / S;
  W := T + T;
  R := (R - T) / (W + R);
  Result := T + T * R;
end;

function FdlibmHypot(X, Y: Double): Double;
var
  A, B, T1, T2, Y1, Y2, W: Double;
  J, K, HA, HB: LongInt;
begin
  HA := LongInt(HighWord(X) and $7FFFFFFF);
  HB := LongInt(HighWord(Y) and $7FFFFFFF);
  if HB > HA then
  begin
    A := Y;
    B := X;
    J := HA;
    HA := HB;
    HB := J;
  end
  else
  begin
    A := X;
    B := Y;
  end;
  A := Abs(A);
  B := Abs(B);
  if HA - HB > $3C00000 then
    Exit(A + B);
  K := 0;
  if HA > $5F300000 then
  begin
    if HA >= $7FF00000 then
    begin
      { An infinity wins over a NaN. }
      W := Abs(X + 0.0) - Abs(Y + 0.0);
      if ((HA and $FFFFF) or LongInt(LowWord(A))) = 0 then
        W := A;
      if ((HB xor $7FF00000) or LongInt(LowWord(B))) = 0 then
        W := B;
      Exit(W);
    end;
    Dec(HA, $25800000);
    Dec(HB, $25800000);
    Inc(K, 600);
    A := WithHighWord(A, LongWord(HA));
    B := WithHighWord(B, LongWord(HB));
  end;
  if HB < $20B00000 then
  begin
    if HB <= $000FFFFF then
    begin
      if (HB or LongInt(LowWord(B))) = 0 then
        Exit(A);
      T1 := FromWords($7FD00000, 0);
      B := B * T1;
      A := A * T1;
      Dec(K, 1022);
    end
    else
    begin
      Inc(HA, $25800000);
      Inc(HB, $25800000);
      Dec(K, 600);
      A := WithHighWord(A, LongWord(HA));
      B := WithHighWord(B, LongWord(HB));
    end;
  end;
  W := A - B;
  if W > B then
  begin
    T1 := FromWords(LongWord(HA), 0);
    T2 := A - T1;
    W := Sqrt(T1 * T1 - (B * (-B) - T2 * (A + T1)));
  end
  else
  begin
    A := A + A;
    Y1 := FromWords(LongWord(HB), 0);
    Y2 := B - Y1;
    T1 := FromWords(LongWord(HA + $00100000), 0);
    T2 := A - T1;
    W := Sqrt(T1 * Y1 - (W * (-W) - (T1 * Y2 + T2 * B)));
  end;
  if K <> 0 then
  begin
    T1 := FromWords(LongWord((1023 + K) shl 20), 0);
    Exit(T1 * W);
  end;
  Result := W;
end;

end.
