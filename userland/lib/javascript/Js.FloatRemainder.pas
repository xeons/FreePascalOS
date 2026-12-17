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
  The exact remainder of two doubles, as Number::remainder (the %
  operator) asks for it: X - Y * q for the integer q truncated from X/Y,
  computed on the mantissas by shifting and subtracting (as musl's fmod
  does), so it is exact for any X however much larger than Y. The
  runtime's FMod computes X - Int(X/Y) * Y, which is wrong once X/Y has
  more than 53 bits (1e100 % 10 is 4, not 4.86e83).
}
unit Js.FloatRemainder;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

{ X and Y finite, Y not zero; the result has X's sign. }
function ExactRemainder(X, Y: Double): Double;

implementation

const
  HiddenBit = QWord(1) shl 52;
  MantissaMask = HiddenBit - 1;

{ The mantissa with its hidden bit, and the exponent adjusted so that
  subnormals are normalized too. }
procedure Normalize(Bits: QWord; out Mantissa: QWord; out Exponent: Integer);
begin
  Exponent := Integer((Bits shr 52) and $7FF);
  Mantissa := Bits and MantissaMask;
  if Exponent = 0 then
  begin
    Exponent := 1;
    while (Mantissa and HiddenBit) = 0 do
    begin
      Mantissa := Mantissa shl 1;
      Dec(Exponent);
    end;
  end
  else
    Mantissa := Mantissa or HiddenBit;
end;

function ExactRemainder(X, Y: Double): Double;
var
  XBits, YBits, XMantissa, YMantissa, Bits: QWord;
  XExponent, YExponent, Shift: Integer;
  Negative: Boolean;
begin
  XBits := PQWord(@X)^;
  YBits := PQWord(@Y)^;
  Negative := (XBits shr 63) <> 0;
  XBits := XBits and not (QWord(1) shl 63);
  YBits := YBits and not (QWord(1) shl 63);
  if XBits <= YBits then
  begin
    if XBits = YBits then
      Exit(0 * X);
    Exit(X);
  end;
  Normalize(XBits, XMantissa, XExponent);
  Normalize(YBits, YMantissa, YExponent);
  { X = XMantissa * 2^XExponent: reduced modulo YMantissa while the
    exponent comes down to Y's, up to 11 bits a step (the mantissas have
    53 bits, so the shifted value stays below 2^64). }
  XMantissa := XMantissa mod YMantissa;
  while (XExponent > YExponent) and (XMantissa <> 0) do
  begin
    Shift := XExponent - YExponent;
    if Shift > 11 then
      Shift := 11;
    XMantissa := (XMantissa shl Shift) mod YMantissa;
    Dec(XExponent, Shift);
  end;
  if XMantissa = 0 then
    Exit(0 * X);
  XExponent := YExponent;
  while (XMantissa and HiddenBit) = 0 do
  begin
    XMantissa := XMantissa shl 1;
    Dec(XExponent);
  end;
  if XExponent > 0 then
    Bits := (XMantissa - HiddenBit) or (QWord(XExponent) shl 52)
  else
    Bits := XMantissa shr (1 - XExponent);
  if Negative then
    Bits := Bits or (QWord(1) shl 63);
  Result := PDouble(@Bits)^;
end;

end.
