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
  Math.cosh, sinh, tanh, acosh, asinh and atanh as fdlibm computes them
  (SpiderMonkey and V8 both do), on Js.MathExponential's exp, expm1,
  log and log1p.
}
unit Js.MathHyperbolic;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

function FdlibmCosh(X: Double): Double;
function FdlibmSinh(X: Double): Double;
function FdlibmTanh(X: Double): Double;
function FdlibmAcosh(X: Double): Double;
function FdlibmAsinh(X: Double): Double;
function FdlibmAtanh(X: Double): Double;

implementation

uses
  Js.FloatWords,
  Js.MathExponential;

const
  Ln2: Double = 6.93147180559945286227e-01;

function FdlibmCosh(X: Double): Double;
var
  T, W: Double;
  IX: LongWord;
begin
  IX := HighWord(X) and $7FFFFFFF;
  if IX >= $7FF00000 then
    Exit(X * X);
  if IX < $3FD62E43 then
  begin
    T := FdlibmExpm1(Abs(X));
    W := 1.0 + T;
    if IX < $3C800000 then
      Exit(W);
    Exit(1.0 + (T * T) / (W + W));
  end;
  if IX < $40360000 then
  begin
    T := FdlibmExp(Abs(X));
    Exit(0.5 * T + 0.5 / T);
  end;
  if IX < $40862E42 then
    Exit(0.5 * FdlibmExp(Abs(X)));
  if IX <= $408633CE then
    Exit(ScaledExp(Abs(X), -1));
  Result := PositiveInfinity;
end;

function FdlibmSinh(X: Double): Double;
var
  T, H: Double;
  JX: LongInt;
  IX: LongWord;
begin
  JX := SignedHighWord(X);
  IX := LongWord(JX) and $7FFFFFFF;
  if IX >= $7FF00000 then
    Exit(X + X);
  H := 0.5;
  if JX < 0 then
    H := -H;
  if IX < $40360000 then
  begin
    if IX < $3E300000 then
      Exit(X);
    T := FdlibmExpm1(Abs(X));
    if IX < $3FF00000 then
      Exit(H * (2.0 * T - T * T / (T + 1.0)));
    Exit(H * (T + T / (T + 1.0)));
  end;
  if IX < $40862E42 then
    Exit(H * FdlibmExp(Abs(X)));
  if IX <= $408633CE then
    Exit(H * 2.0 * ScaledExp(Abs(X), -1));
  if JX < 0 then
    Exit(NegativeInfinity);
  Result := PositiveInfinity;
end;

function FdlibmTanh(X: Double): Double;
var
  T, Z: Double;
  JX: LongInt;
  IX: LongWord;
begin
  JX := SignedHighWord(X);
  IX := LongWord(JX) and $7FFFFFFF;
  if IX >= $7FF00000 then
  begin
    if X <> X then
      Exit(X);
    if JX >= 0 then
      Exit(1.0);
    Exit(-1.0);
  end;
  if IX < $40360000 then
  begin
    if IX < $3E300000 then
      Exit(X);
    if IX >= $3FF00000 then
    begin
      T := FdlibmExpm1(2.0 * Abs(X));
      Z := 1.0 - 2.0 / (T + 2.0);
    end
    else
    begin
      T := FdlibmExpm1(-2.0 * Abs(X));
      Z := -T / (T + 2.0);
    end;
  end
  else
    Z := 1.0;
  if JX >= 0 then
    Exit(Z);
  Result := -Z;
end;

function FdlibmAcosh(X: Double): Double;
var
  T: Double;
  HX: LongInt;
begin
  HX := SignedHighWord(X);
  if HX < $3FF00000 then
    Exit(NotANumber);
  if HX >= $41B00000 then
  begin
    if HX >= $7FF00000 then
      Exit(X + X);
    Exit(FdlibmLog(X) + Ln2);
  end;
  if ((HX - $3FF00000) or LongInt(LowWord(X))) = 0 then
    Exit(0.0);
  if HX > $40000000 then
  begin
    T := X * X;
    Exit(FdlibmLog(2.0 * X - 1.0 / (X + Sqrt(T - 1.0))));
  end;
  T := X - 1.0;
  Result := FdlibmLog1p(T + Sqrt(2.0 * T + T * T));
end;

function FdlibmAsinh(X: Double): Double;
var
  T, W: Double;
  HX: LongInt;
  IX: LongWord;
begin
  HX := SignedHighWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  if IX >= $7FF00000 then
    Exit(X + X);
  if IX < $3E300000 then
    Exit(X);
  if IX > $41B00000 then
    W := FdlibmLog(Abs(X)) + Ln2
  else if IX > $40000000 then
  begin
    T := Abs(X);
    W := FdlibmLog(2.0 * T + 1.0 / (Sqrt(X * X + 1.0) + T));
  end
  else
  begin
    T := X * X;
    W := FdlibmLog1p(Abs(X) + T / (1.0 + Sqrt(1.0 + T)));
  end;
  if HX > 0 then
    Exit(W);
  Result := -W;
end;

function FdlibmAtanh(X: Double): Double;
var
  T: Double;
  HX: LongInt;
  IX: LongWord;
begin
  HX := SignedHighWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  if (IX > $3FF00000) or ((IX = $3FF00000) and (LowWord(X) <> 0)) then
    Exit(NotANumber);
  if IX = $3FF00000 then
  begin
    if HX < 0 then
      Exit(NegativeInfinity);
    Exit(PositiveInfinity);
  end;
  if IX < $3E300000 then
    Exit(X);
  X := WithHighWord(X, IX);
  if IX < $3FE00000 then
  begin
    T := X + X;
    T := 0.5 * FdlibmLog1p(T + T * X / (1.0 - X));
  end
  else
    T := 0.5 * FdlibmLog1p((X + X) / (1.0 - X));
  if HX >= 0 then
    Exit(T);
  Result := -T;
end;

end.
