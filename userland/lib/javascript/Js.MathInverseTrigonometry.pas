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
  Math.atan, atan2, asin and acos as fdlibm computes them (SpiderMonkey
  and V8 both do).
}
unit Js.MathInverseTrigonometry;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

function FdlibmAtan(X: Double): Double;
function FdlibmAtan2(Y, X: Double): Double;
function FdlibmAsin(X: Double): Double;
function FdlibmAcos(X: Double): Double;

implementation

uses
  Js.FloatWords;

const
  AtanHigh: array[0..3] of Double = (
    4.63647609000806093515e-01,
    7.85398163397448278999e-01,
    9.82793723247329054082e-01,
    1.57079632679489655800e+00);
  AtanLow: array[0..3] of Double = (
    2.26987774529616870924e-17,
    3.06161699786838301793e-17,
    1.39033110312309984516e-17,
    6.12323399573676603587e-17);
  AT: array[0..10] of Double = (
    3.33333333333329318027e-01,
    -1.99999999998764832476e-01,
    1.42857142725034663711e-01,
    -1.11111104054623557880e-01,
    9.09088713343650656196e-02,
    -7.69187620504482999495e-02,
    6.66107313738753120669e-02,
    -5.83357013379057348645e-02,
    4.97687799461593236017e-02,
    -3.65315727442169155270e-02,
    1.62858201153657823623e-02);

  PiHigh: Double = 3.1415926535897931160E+00;
  PiLow: Double = 1.2246467991473531772E-16;
  PiOver2: Double = 1.5707963267948965580E+00;
  PiOver2Low: Double = 6.12323399573676603587e-17;
  PiOver4: Double = 7.8539816339744827900E-01;
  OnePointFive: Double = 1.5;

  PS0: Double = 1.66666666666666657415e-01;
  PS1: Double = -3.25565818622400915405e-01;
  PS2: Double = 2.01212532134862925881e-01;
  PS3: Double = -4.00555345006794114027e-02;
  PS4: Double = 7.91534994289814532176e-04;
  PS5: Double = 3.47933107596021167570e-05;
  QS1: Double = -2.40339491173441421878e+00;
  QS2: Double = 2.02094576023350569471e+00;
  QS3: Double = -6.88283971605453293030e-01;
  QS4: Double = 7.70381505559019352791e-02;

function FdlibmAtan(X: Double): Double;
var
  W, S1, S2, Z: Double;
  HX: LongInt;
  IX: LongWord;
  Id: Integer;
begin
  HX := SignedHighWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  if IX >= $44100000 then
  begin
    if X <> X then
      Exit(X);
    if HX > 0 then
      Exit(AtanHigh[3] + AtanLow[3]);
    Exit(-AtanHigh[3] - AtanLow[3]);
  end;
  if IX < $3FDC0000 then
  begin
    if IX < $3E400000 then
      Exit(X);
    Id := -1;
  end
  else
  begin
    X := Abs(X);
    if IX < $3FF30000 then
    begin
      if IX < $3FE60000 then
      begin
        Id := 0;
        X := (2.0 * X - 1.0) / (2.0 + X);
      end
      else
      begin
        Id := 1;
        X := (X - 1.0) / (X + 1.0);
      end;
    end
    else if IX < $40038000 then
    begin
      Id := 2;
      X := (X - OnePointFive) / (1.0 + OnePointFive * X);
    end
    else
    begin
      Id := 3;
      X := -1.0 / X;
    end;
  end;
  Z := X * X;
  W := Z * Z;
  S1 := Z * (AT[0] + W * (AT[2] + W * (AT[4] + W * (AT[6] + W * (AT[8] + W * AT[10])))));
  S2 := W * (AT[1] + W * (AT[3] + W * (AT[5] + W * (AT[7] + W * AT[9]))));
  if Id < 0 then
    Exit(X - X * (S1 + S2));
  Z := AtanHigh[Id] - ((X * (S1 + S2) - AtanLow[Id]) - X);
  if HX < 0 then
    Exit(-Z);
  Result := Z;
end;

function FdlibmAtan2(Y, X: Double): Double;
var
  Z: Double;
  K, M, HX, HY: LongInt;
  IX, IY, LX, LY: LongWord;
begin
  if (X <> X) or (Y <> Y) then
    Exit(X + Y);
  HX := SignedHighWord(X);
  LX := LowWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  HY := SignedHighWord(Y);
  LY := LowWord(Y);
  IY := LongWord(HY) and $7FFFFFFF;
  if (LongWord(HX) = $3FF00000) and (LX = 0) then
    Exit(FdlibmAtan(Y));
  M := Ord(HY < 0) or (Ord(HX < 0) shl 1);
  if (IY or LY) = 0 then
    case M of
      0, 1: Exit(Y);
      2: Exit(PiHigh);
      3: Exit(-PiHigh);
    end;
  if (IX or LX) = 0 then
  begin
    if HY < 0 then
      Exit(-PiOver2);
    Exit(PiOver2);
  end;
  if IX = $7FF00000 then
  begin
    if IY = $7FF00000 then
      case M of
        0: Exit(PiOver4);
        1: Exit(-PiOver4);
        2: Exit(3.0 * PiOver4);
        3: Exit(-3.0 * PiOver4);
      end
    else
      case M of
        0: Exit(0.0);
        1: Exit(-0.0);
        2: Exit(PiHigh);
        3: Exit(-PiHigh);
      end;
  end;
  if IY = $7FF00000 then
  begin
    if HY < 0 then
      Exit(-PiOver2);
    Exit(PiOver2);
  end;
  K := SarLongint(LongInt(IY) - LongInt(IX), 20);
  if K > 60 then
  begin
    Z := PiOver2 + 0.5 * PiLow;
    M := M and 1;
  end
  else if (HX < 0) and (K < -60) then
    Z := 0.0
  else
    Z := FdlibmAtan(Abs(Y / X));
  case M of
    0: Result := Z;
    1: Result := -Z;
    2: Result := PiHigh - (Z - PiLow);
  else
    Result := (Z - PiLow) - PiHigh;
  end;
end;

{ The rational approximation of (asin(sqrt(T)) - sqrt(T)) / sqrt(T)^3
  both functions share. }
function AsinRatio(T: Double): Double; inline;
var
  P, Q: Double;
begin
  P := T * (PS0 + T * (PS1 + T * (PS2 + T * (PS3 + T * (PS4 + T * PS5)))));
  Q := 1.0 + T * (QS1 + T * (QS2 + T * (QS3 + T * QS4)));
  Result := P / Q;
end;

function FdlibmAsin(X: Double): Double;
var
  T, W, P, Q, C, R, S: Double;
  HX: LongInt;
  IX: LongWord;
begin
  HX := SignedHighWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  if IX >= $3FF00000 then
  begin
    if ((IX - $3FF00000) or LowWord(X)) = 0 then
      Exit(X * PiOver2 + X * PiOver2Low);
    Exit(NotANumber);
  end;
  if IX < $3FE00000 then
  begin
    if IX < $3E500000 then
      Exit(X);
    T := X * X;
    W := AsinRatio(T);
    Exit(X + X * W);
  end;
  W := 1.0 - Abs(X);
  T := W * 0.5;
  P := T * (PS0 + T * (PS1 + T * (PS2 + T * (PS3 + T * (PS4 + T * PS5)))));
  Q := 1.0 + T * (QS1 + T * (QS2 + T * (QS3 + T * QS4)));
  S := Sqrt(T);
  if IX >= $3FEF3333 then
  begin
    W := P / Q;
    T := PiOver2 - (2.0 * (S + S * W) - PiOver2Low);
  end
  else
  begin
    W := WithLowWord(S, 0);
    C := (T - W * W) / (S + W);
    R := P / Q;
    P := 2.0 * S * R - (PiOver2Low - 2.0 * C);
    Q := PiOver4 - 2.0 * W;
    T := PiOver4 - (P - Q);
  end;
  if HX > 0 then
    Exit(T);
  Result := -T;
end;

function FdlibmAcos(X: Double): Double;
var
  Z, R, W, S, C, DF: Double;
  HX: LongInt;
  IX: LongWord;
begin
  HX := SignedHighWord(X);
  IX := LongWord(HX) and $7FFFFFFF;
  if IX >= $3FF00000 then
  begin
    if ((IX - $3FF00000) or LowWord(X)) = 0 then
    begin
      if HX > 0 then
        Exit(0.0);
      Exit(PiHigh + 2.0 * PiOver2Low);
    end;
    Exit(NotANumber);
  end;
  if IX < $3FE00000 then
  begin
    if IX <= $3C600000 then
      Exit(PiOver2 + PiOver2Low);
    Z := X * X;
    R := AsinRatio(Z);
    Exit(PiOver2 - (X - (PiOver2Low - X * R)));
  end;
  if HX < 0 then
  begin
    Z := (1.0 + X) * 0.5;
    S := Sqrt(Z);
    R := AsinRatio(Z);
    W := R * S - PiOver2Low;
    Exit(PiHigh - 2.0 * (S + W));
  end;
  Z := (1.0 - X) * 0.5;
  S := Sqrt(Z);
  DF := WithLowWord(S, 0);
  C := (Z - DF * DF) / (S + DF);
  R := AsinRatio(Z);
  W := R * S + C;
  Result := 2.0 * (DF + W);
end;

end.
