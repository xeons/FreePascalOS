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

  The algorithms and constants are those of fdlibm (Copyright (C) 1993
  by Sun Microsystems, Inc. "Developed at SunPro, a Sun Microsystems,
  Inc. business. Permission to use, copy, modify, and distribute this
  software is freely granted, provided that this notice is preserved.")
  as FreeBSD's msun and musl keep them.
}

{
  Math.sin, Math.cos and Math.tan as the web's engines compute them
  (fdlibm, which SpiderMonkey and V8 both use): the argument reduced by
  pi/2 exactly (the Payne-Hanek method for large arguments, so
  Math.tan(1e300) is a number, not what the processor's instruction
  gives past 2^63), then the kernel polynomials on [-pi/4, pi/4].
}
unit Js.MathTrigonometry;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

function FdlibmSin(X: Double): Double;
function FdlibmCos(X: Double): Double;
function FdlibmTan(X: Double): Double;

implementation

uses
  Js.FloatWords;

type
  TPiOver2Parts = array[0..1] of Double;

{ X * 2^N, exactly (N within the double range's needs here). }
function ScaleByPowerOfTwo(X: Double; N: Integer): Double;
begin
  while N > 1023 do
  begin
    X := X * DoubleFromBits(QWord($7FE0000000000000));
    Dec(N, 1023);
  end;
  while N < -1022 do
  begin
    X := X * DoubleFromBits(QWord($0010000000000000));
    Inc(N, 1022);
  end;
  Result := X * DoubleFromBits(QWord(1023 + N) shl 52);
end;

function FloorOf(X: Double): Double;
begin
  Result := Int(X);
  if Result > X then
    Result := Result - 1;
end;

const
  TwoTo24: Double = 16777216.0;
  TwoToMinus24: Double = 1.0 / 16777216.0;

  { 2/pi in 24-bit pieces (enough for any double). }
  InversePiOver2Bits: array[0..65] of LongInt = (
    $A2F983, $6E4E44, $1529FC, $2757D1, $F534DD, $C0DB62,
    $95993C, $439041, $FE5163, $ABDEBB, $C561B7, $246E3A,
    $424DD2, $E00649, $2EEA09, $D1921C, $FE1DEB, $1CB129,
    $A73EE8, $8235F5, $2EBB44, $84E99C, $7026B4, $5F7E41,
    $3991D6, $398353, $39F49C, $845F8B, $BDF928, $3B1FF8,
    $97FFDE, $05980F, $EF2F11, $8B5A0A, $6D1F6D, $367ECF,
    $27CB09, $B74F46, $3F669E, $5FEA2D, $7527BA, $C7EBE5,
    $F17B3D, $0739F7, $8A5292, $EA6BFB, $5FB11F, $8D5D08,
    $560330, $46FC7B, $6BABF0, $CFBC20, $9AF436, $1DA9E3,
    $91615E, $E61B08, $659985, $5F14A0, $68408D, $FFD880,
    $4D7327, $310606, $1556CA, $73A8C9, $60E27B, $C08C6B);

  { pi/2 in pieces of 24 bits. }
  PiOver2Pieces: array[0..7] of Double = (
    1.57079625129699707031e+00,
    7.54978941586159635335e-08,
    5.39030252995776476554e-15,
    3.28200341580791294123e-22,
    1.27065575308067607349e-29,
    1.22933308981111328932e-36,
    2.73370053816464559624e-44,
    2.16741683877804819444e-51);

{ Payne-Hanek: X (the 24-bit pieces of |x| / 2^E0) reduced modulo pi/2
  into Y[0] + Y[1]; the quotient's low three bits. }
function ReduceLarge(const X: array of Double; out Y: TPiOver2Parts; E0, NX: Integer): Integer;
const
  Terms = 4; { jk for double precision }
var
  JZ, JX, JV, JP, Carry, N, I, J, K, M, Q0, IH: Integer;
  IQ: array[0..19] of LongInt;
  Z, FW: Double;
  F, FQ, Q: array[0..19] of Double;
  Recompute: Boolean;
begin
  JP := Terms;
  JX := NX - 1;
  JV := (E0 - 3) div 24;
  if JV < 0 then
    JV := 0;
  Q0 := E0 - 24 * (JV + 1);
  J := JV - JX;
  M := JX + Terms;
  for I := 0 to M do
  begin
    if J < 0 then
      F[I] := 0.0
    else
      F[I] := InversePiOver2Bits[J];
    Inc(J);
  end;
  for I := 0 to Terms do
  begin
    FW := 0.0;
    for J := 0 to JX do
      FW := FW + X[J] * F[JX + I - J];
    Q[I] := FW;
  end;
  JZ := Terms;
  repeat
    Recompute := False;
    { Distill Q into IQ, reversed. }
    I := 0;
    J := JZ;
    Z := Q[JZ];
    while J > 0 do
    begin
      FW := Trunc(TwoToMinus24 * Z);
      IQ[I] := Trunc(Z - TwoTo24 * FW);
      Z := Q[J - 1] + FW;
      Inc(I);
      Dec(J);
    end;
    Z := ScaleByPowerOfTwo(Z, Q0);
    Z := Z - 8.0 * FloorOf(Z * 0.125);
    N := Trunc(Z);
    Z := Z - N;
    IH := 0;
    if Q0 > 0 then
    begin
      I := IQ[JZ - 1] shr (24 - Q0);
      Inc(N, I);
      Dec(IQ[JZ - 1], I shl (24 - Q0));
      IH := IQ[JZ - 1] shr (23 - Q0);
    end
    else if Q0 = 0 then
      IH := IQ[JZ - 1] shr 23
    else if Z >= 0.5 then
      IH := 2;
    if IH > 0 then
    begin
      Inc(N);
      Carry := 0;
      for I := 0 to JZ - 1 do
      begin
        J := IQ[I];
        if Carry = 0 then
        begin
          if J <> 0 then
          begin
            Carry := 1;
            IQ[I] := $1000000 - J;
          end;
        end
        else
          IQ[I] := $FFFFFF - J;
      end;
      if Q0 > 0 then
        case Q0 of
          1: IQ[JZ - 1] := IQ[JZ - 1] and $7FFFFF;
          2: IQ[JZ - 1] := IQ[JZ - 1] and $3FFFFF;
        end;
      if IH = 2 then
      begin
        Z := 1.0 - Z;
        if Carry <> 0 then
          Z := Z - ScaleByPowerOfTwo(1.0, Q0);
      end;
    end;
    if Z = 0.0 then
    begin
      J := 0;
      for I := JZ - 1 downto Terms do
        J := J or IQ[I];
      if J = 0 then
      begin
        K := 1;
        while IQ[Terms - K] = 0 do
          Inc(K);
        for I := JZ + 1 to JZ + K do
        begin
          F[JX + I] := InversePiOver2Bits[JV + I];
          FW := 0.0;
          for J := 0 to JX do
            FW := FW + X[J] * F[JX + I - J];
          Q[I] := FW;
        end;
        Inc(JZ, K);
        Recompute := True;
      end;
    end;
  until not Recompute;
  if Z = 0.0 then
  begin
    Dec(JZ);
    Dec(Q0, 24);
    while IQ[JZ] = 0 do
    begin
      Dec(JZ);
      Dec(Q0, 24);
    end;
  end
  else
  begin
    Z := ScaleByPowerOfTwo(Z, -Q0);
    if Z >= TwoTo24 then
    begin
      FW := Trunc(TwoToMinus24 * Z);
      IQ[JZ] := Trunc(Z - TwoTo24 * FW);
      Inc(JZ);
      Inc(Q0, 24);
      IQ[JZ] := Trunc(FW);
    end
    else
      IQ[JZ] := Trunc(Z);
  end;
  FW := ScaleByPowerOfTwo(1.0, Q0);
  for I := JZ downto 0 do
  begin
    Q[I] := FW * IQ[I];
    FW := FW * TwoToMinus24;
  end;
  for I := JZ downto 0 do
  begin
    FW := 0.0;
    K := 0;
    while (K <= JP) and (K <= JZ - I) do
    begin
      FW := FW + PiOver2Pieces[K] * Q[I + K];
      Inc(K);
    end;
    FQ[JZ - I] := FW;
  end;
  FW := 0.0;
  for I := JZ downto 0 do
    FW := FW + FQ[I];
  if IH = 0 then
    Y[0] := FW
  else
    Y[0] := -FW;
  FW := FQ[0] - FW;
  for I := 1 to JZ do
    FW := FW + FQ[I];
  if IH = 0 then
    Y[1] := FW
  else
    Y[1] := -FW;
  Result := N and 7;
end;

const
  InversePiOver2: Double = 6.36619772367581382433e-01;
  PiOver2Part1: Double = 1.57079632673412561417e+00;
  PiOver2Part1Tail: Double = 6.07710050650619224932e-11;
  PiOver2Part2: Double = 6.07710050630396597660e-11;
  PiOver2Part2Tail: Double = 2.02226624879595063154e-21;
  PiOver2Part3: Double = 2.02226624871116645580e-21;
  PiOver2Part3Tail: Double = 8.47842766036889956997e-32;

{ X reduced modulo pi/2 into Y[0] + Y[1] (|X| beyond pi/4); the
  quotient (its low bits are what the callers need). }
function ReducePiOver2(X: Double; out Y: TPiOver2Parts): Integer;
var
  Z, W, T, R, FN: Double;
  TX: array[0..2] of Double;
  Bits: QWord;
  IX: LongWord;
  Negative: Boolean;
  N, EX, EY, I: Integer;
  Medium: Boolean;

  procedure Near(Multiple: Integer);
  begin
    if not Negative then
    begin
      Z := X - Multiple * PiOver2Part1;
      Y[0] := Z - Multiple * PiOver2Part1Tail;
      Y[1] := (Z - Y[0]) - Multiple * PiOver2Part1Tail;
    end
    else
    begin
      Z := X + Multiple * PiOver2Part1;
      Y[0] := Z + Multiple * PiOver2Part1Tail;
      Y[1] := (Z - Y[0]) + Multiple * PiOver2Part1Tail;
    end;
  end;

begin
  Bits := PQWord(@X)^;
  Negative := (Bits shr 63) <> 0;
  IX := LongWord(Bits shr 32) and $7FFFFFFF;
  Medium := False;
  if IX <= $400F6A7A then
  begin
    if (IX and $FFFFF) = $921FB then
      Medium := True
    else if IX <= $4002D97C then
    begin
      Near(1);
      if Negative then Exit(-1) else Exit(1);
    end
    else
    begin
      Near(2);
      if Negative then Exit(-2) else Exit(2);
    end;
  end
  else if IX <= $401C463B then
  begin
    if IX <= $4015FDBC then
    begin
      if IX = $4012D97C then
        Medium := True
      else
      begin
        Near(3);
        if Negative then Exit(-3) else Exit(3);
      end;
    end
    else if IX = $401921FB then
      Medium := True
    else
    begin
      Near(4);
      if Negative then Exit(-4) else Exit(4);
    end;
  end;
  if Medium or (IX < $413921FB) then
  begin
    { The nearest integer to X / (pi/2), ties to even (fdlibm adds and
      subtracts 1.5 * 2^52 for the same rounding). }
    N := Round(X * InversePiOver2);
    FN := N;
    R := X - FN * PiOver2Part1;
    W := FN * PiOver2Part1Tail;
    Y[0] := R - W;
    EY := Integer((PQWord(@Y[0])^ shr 52) and $7FF);
    EX := Integer(IX shr 20);
    if EX - EY > 16 then
    begin
      T := R;
      W := FN * PiOver2Part2;
      R := T - W;
      W := FN * PiOver2Part2Tail - ((T - R) - W);
      Y[0] := R - W;
      EY := Integer((PQWord(@Y[0])^ shr 52) and $7FF);
      if EX - EY > 49 then
      begin
        T := R;
        W := FN * PiOver2Part3;
        R := T - W;
        W := FN * PiOver2Part3Tail - ((T - R) - W);
        Y[0] := R - W;
      end;
    end;
    Y[1] := (R - Y[0]) - W;
    Exit(N);
  end;
  if IX >= $7FF00000 then
  begin
    Y[0] := X - X;
    Y[1] := Y[0];
    Exit(0);
  end;
  { Z = |X| scaled to [2^23, 2^24), in three 24-bit pieces. }
  Bits := (PQWord(@X)^ and (QWord($FFFFFFFFFFFFFFFF) shr 12)) or (QWord($3FF + 23) shl 52);
  Z := DoubleFromBits(Bits);
  for I := 0 to 1 do
  begin
    TX[I] := Trunc(Z);
    Z := (Z - TX[I]) * TwoTo24;
  end;
  TX[2] := Z;
  I := 2;
  while TX[I] = 0.0 do
    Dec(I);
  N := ReduceLarge(TX, Y, Integer(IX shr 20) - ($3FF + 23), I + 1);
  if Negative then
  begin
    Y[0] := -Y[0];
    Y[1] := -Y[1];
    Exit(-N);
  end;
  Result := N;
end;

const
  S1: Double = -1.66666666666666324348e-01;
  S2: Double = 8.33333333332248946124e-03;
  S3: Double = -1.98412698298579493134e-04;
  S4: Double = 2.75573137070700676789e-06;
  S5: Double = -2.50507602534068634195e-08;
  S6: Double = 1.58969099521155010221e-10;

  C1: Double = 4.16666666666666019037e-02;
  C2: Double = -1.38888888888741095749e-03;
  C3: Double = 2.48015872894767294178e-05;
  C4: Double = -2.75573143513906633035e-07;
  C5: Double = 2.08757232129817482790e-09;
  C6: Double = -1.13596475577881948265e-11;

  T: array[0..12] of Double = (
    3.33333333333334091986e-01,
    1.33333333333201242699e-01,
    5.39682539762260521377e-02,
    2.18694882948595424599e-02,
    8.86323982359930005737e-03,
    3.59207910759131235356e-03,
    1.45620945432529025516e-03,
    5.88041240820264096874e-04,
    2.46463134818469906812e-04,
    7.81794442939557092300e-05,
    7.14072491382608190305e-05,
    -1.85586374855275456654e-05,
    2.59073051863633712884e-05);
  PiOver4: Double = 7.85398163397448278999e-01;
  PiOver4Low: Double = 3.06161699786838301793e-17;

{ sin on [-pi/4, pi/4]: X + Y the argument, Y = 0 when HasTail is
  False. }
function KernelSin(X, Y: Double; HasTail: Boolean): Double;
var
  Z, R, V, W: Double;
begin
  Z := X * X;
  W := Z * Z;
  R := S2 + Z * (S3 + Z * S4) + Z * W * (S5 + Z * S6);
  V := Z * X;
  if not HasTail then
    Result := X + V * (S1 + Z * R)
  else
    Result := X - ((Z * (0.5 * Y - V * R) - Y) - V * S1);
end;

function KernelCos(X, Y: Double): Double;
var
  HZ, Z, R, W: Double;
begin
  Z := X * X;
  W := Z * Z;
  R := Z * (C1 + Z * (C2 + Z * C3)) + W * W * (C4 + Z * (C5 + Z * C6));
  HZ := 0.5 * Z;
  W := 1.0 - HZ;
  Result := W + (((1.0 - W) - HZ) + (Z * R - X * Y));
end;

{ tan (Odd False) or -1/tan (Odd True) on [-pi/4, pi/4]. }
function KernelTan(X, Y: Double; Odd: Boolean): Double;
var
  Z, R, V, W, S, A, W0, A0: Double;
  HX: LongWord;
  Big, Negative: Boolean;
begin
  HX := HighWord(X);
  Big := (HX and $7FFFFFFF) >= $3FE59428;
  Negative := False;
  if Big then
  begin
    Negative := (HX shr 31) <> 0;
    if Negative then
    begin
      X := -X;
      Y := -Y;
    end;
    X := (PiOver4 - X) + (PiOver4Low - Y);
    Y := 0.0;
  end;
  Z := X * X;
  W := Z * Z;
  R := T[1] + W * (T[3] + W * (T[5] + W * (T[7] + W * (T[9] + W * T[11]))));
  V := Z * (T[2] + W * (T[4] + W * (T[6] + W * (T[8] + W * (T[10] + W * T[12])))));
  S := Z * X;
  R := Y + Z * (S * (R + V) + Y) + S * T[0];
  W := X + R;
  if Big then
  begin
    if Odd then
      S := -1.0
    else
      S := 1.0;
    V := S - 2.0 * (X + (R - W * W / (W + S)));
    if Negative then
      Exit(-V);
    Exit(V);
  end;
  if not Odd then
    Exit(W);
  { -1/(X + R) accurately. }
  W0 := WithLowWord(W, 0);
  V := R - (W0 - X);
  A := -1.0 / W;
  A0 := WithLowWord(A, 0);
  Result := A0 + A * (1.0 + A0 * W0 + A0 * V);
end;

function FdlibmSin(X: Double): Double;
var
  Y: TPiOver2Parts;
  IX: LongWord;
begin
  IX := HighWord(X) and $7FFFFFFF;
  if IX <= $3FE921FB then
  begin
    if IX < $3E500000 then
      Exit(X);
    Exit(KernelSin(X, 0.0, False));
  end;
  if IX >= $7FF00000 then
    Exit(X - X);
  case ReducePiOver2(X, Y) and 3 of
    0: Result := KernelSin(Y[0], Y[1], True);
    1: Result := KernelCos(Y[0], Y[1]);
    2: Result := -KernelSin(Y[0], Y[1], True);
  else
    Result := -KernelCos(Y[0], Y[1]);
  end;
end;

function FdlibmCos(X: Double): Double;
var
  Y: TPiOver2Parts;
  IX: LongWord;
begin
  IX := HighWord(X) and $7FFFFFFF;
  if IX <= $3FE921FB then
  begin
    if IX < $3E46A09E then
      Exit(1.0);
    Exit(KernelCos(X, 0.0));
  end;
  if IX >= $7FF00000 then
    Exit(X - X);
  case ReducePiOver2(X, Y) and 3 of
    0: Result := KernelCos(Y[0], Y[1]);
    1: Result := -KernelSin(Y[0], Y[1], True);
    2: Result := -KernelCos(Y[0], Y[1]);
  else
    Result := KernelSin(Y[0], Y[1], True);
  end;
end;

function FdlibmTan(X: Double): Double;
var
  Y: TPiOver2Parts;
  IX: LongWord;
begin
  IX := HighWord(X) and $7FFFFFFF;
  if IX <= $3FE921FB then
  begin
    if IX < $3E400000 then
      Exit(X);
    Exit(KernelTan(X, 0.0, False));
  end;
  if IX >= $7FF00000 then
    Exit(X - X);
  Result := KernelTan(Y[0], Y[1], Odd(ReducePiOver2(X, Y)));
end;

end.
