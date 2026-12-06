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
  P-256 (group 19) as SAE and OWE need it, over libcryptography's curves
  and Montgomery arithmetic: y^2 from x, quadratic residues and square
  roots (p = 3 mod 4: v^((p+1)/4)), points from affine coordinates and
  from bytes, negation, and the 64-byte x || y encoding of elements.
}
unit Wpa.Curve;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Crypto.BigNumbers,
  Crypto.EllipticCurves;

const
  PrimeBytes = 32;

type
  TElementBytes = array[0..2 * PrimeBytes - 1] of Byte;

procedure PrepareGroup19(out Curve: TEllipticCurve);
{ y^2 = x^3 - 3x + b for an ordinary x below p. }
procedure ComputeYSquared(constref Curve: TEllipticCurve; constref X: TBigNumber; out YSquared: TBigNumber);
function IsQuadraticResidue(constref Curve: TEllipticCurve; constref Value: TBigNumber): Boolean;
procedure SquareRoot(constref Curve: TEllipticCurve; constref Value: TBigNumber; out Root: TBigNumber);
procedure PointFromAffine(constref Curve: TEllipticCurve; constref X, Y: TBigNumber; out Point: TCurvePoint);
{ x || y (64 bytes); False for the point at infinity. }
function PointToBytes(constref Curve: TEllipticCurve; constref Point: TCurvePoint; Output: PByte): Boolean;
{ From x || y, checked to lie on the curve. }
function PointFromBytes(constref Curve: TEllipticCurve; Bytes: PByte; out Point: TCurvePoint): Boolean;
{ From x alone (either root for y). False if x is not on the curve. }
function PointFromX(constref Curve: TEllipticCurve; X: PByte; out Point: TCurvePoint): Boolean;
procedure NegatePoint(constref Curve: TEllipticCurve; var Point: TCurvePoint);
{ The field's prime and the group's order as ordinary numbers. }
procedure FieldPrime(constref Curve: TEllipticCurve; out Prime: TBigNumber);
procedure GroupOrder(constref Curve: TEllipticCurve; out Order: TBigNumber);
{ A big number of exactly Count bytes. }
procedure NumberToBytes(constref Number: TBigNumber; Output: PByte; Count: Integer);
procedure NumberFromBytes(Bytes: PByte; Count: Integer; out Number: TBigNumber);
{ (First + Second) mod Modulus, both already below it. }
procedure AddModulo(constref First, Second, Modulus: TBigNumber; out Sum: TBigNumber);

implementation

const
  RootExponent = '3fffffffc0000000400000000000000000000000400000000000000000000000';
  LegendreExponent = '7fffffff800000008000000000000000000000007fffffffffffffffffffffff';

procedure PrepareGroup19(out Curve: TEllipticCurve);
begin
  PrepareCurve(CurveP256, Curve);
end;

procedure FieldPrime(constref Curve: TEllipticCurve; out Prime: TBigNumber);
begin
  Prime := Curve.Field.Modulus;
end;

procedure GroupOrder(constref Curve: TEllipticCurve; out Order: TBigNumber);
begin
  Order := Curve.Order.Modulus;
end;

procedure NumberToBytes(constref Number: TBigNumber; Output: PByte; Count: Integer);
begin
  BigNumberToBytes(Number, Output, Count);
end;

procedure NumberFromBytes(Bytes: PByte; Count: Integer; out Number: TBigNumber);
begin
  BigNumberFromBytes(Number, Bytes, Count);
end;

procedure AddModulo(constref First, Second, Modulus: TBigNumber; out Sum: TBigNumber);
var
  Total, Reduced: TBigNumber;
begin
  AddBigNumbers(Total, First, Second);
  if CompareBigNumbers(Total, Modulus) >= 0 then
  begin
    SubtractBigNumbers(Reduced, Total, Modulus);
    Sum := Reduced;
  end
  else
    Sum := Total;
end;

procedure ComputeYSquared(constref Curve: TEllipticCurve; constref X: TBigNumber; out YSquared: TBigNumber);
var
  XMont, Square, Cube, Twice, Thrice, Difference, Total: TBigNumber;
begin
  ToMontgomeryForm(Curve.Field, X, XMont);
  MontgomeryMultiply(Curve.Field, XMont, XMont, Square);
  MontgomeryMultiply(Curve.Field, Square, XMont, Cube);
  ModularAdd(Curve.Field, XMont, XMont, Twice);
  ModularAdd(Curve.Field, Twice, XMont, Thrice);
  ModularSubtract(Curve.Field, Cube, Thrice, Difference);
  ModularAdd(Curve.Field, Difference, Curve.B, Total);
  FromMontgomeryForm(Curve.Field, Total, YSquared);
end;

function IsQuadraticResidue(constref Curve: TEllipticCurve; constref Value: TBigNumber): Boolean;
var
  Exponent, Power, One: TBigNumber;
begin
  if BigNumberIsZero(Value) then
    Exit(True);
  BigNumberFromHex(Exponent, LegendreExponent);
  ModularPower(Curve.Field, Value, Exponent, Power);
  SetBigNumberSmall(One, 1);
  Result := BigNumbersEqual(Power, One);
end;

procedure SquareRoot(constref Curve: TEllipticCurve; constref Value: TBigNumber; out Root: TBigNumber);
var
  Exponent: TBigNumber;
begin
  BigNumberFromHex(Exponent, RootExponent);
  ModularPower(Curve.Field, Value, Exponent, Root);
end;

procedure PointFromAffine(constref Curve: TEllipticCurve; constref X, Y: TBigNumber; out Point: TCurvePoint);
begin
  ToMontgomeryForm(Curve.Field, X, Point.X);
  ToMontgomeryForm(Curve.Field, Y, Point.Y);
  Point.Z := Curve.Field.MontgomeryOne;
  Point.IsInfinity := False;
end;

function PointToBytes(constref Curve: TEllipticCurve; constref Point: TCurvePoint; Output: PByte): Boolean;
var
  Encoded: array[0..2 * PrimeBytes] of Byte;
begin
  Result := EncodeCurvePoint(Curve, Point, @Encoded[0]);
  if Result then
    Move(Encoded[1], Output^, 2 * PrimeBytes);
end;

function PointFromBytes(constref Curve: TEllipticCurve; Bytes: PByte; out Point: TCurvePoint): Boolean;
var
  Encoded: array[0..2 * PrimeBytes] of Byte;
begin
  Encoded[0] := 4;
  Move(Bytes^, Encoded[1], 2 * PrimeBytes);
  Result := DecodeCurvePoint(Curve, @Encoded[0], SizeOf(Encoded), Point);
end;

function PointFromX(constref Curve: TEllipticCurve; X: PByte; out Point: TCurvePoint): Boolean;
var
  XNumber, YSquared, Y, Check: TBigNumber;
  Prime: TBigNumber;
begin
  Result := False;
  NumberFromBytes(X, PrimeBytes, XNumber);
  FieldPrime(Curve, Prime);
  if CompareBigNumbers(XNumber, Prime) >= 0 then
    Exit;
  ComputeYSquared(Curve, XNumber, YSquared);
  if not IsQuadraticResidue(Curve, YSquared) then
    Exit;
  SquareRoot(Curve, YSquared, Y);
  ToMontgomeryForm(Curve.Field, Y, Check);
  PointFromAffine(Curve, XNumber, Y, Point);
  Result := True;
end;

procedure NegatePoint(constref Curve: TEllipticCurve; var Point: TCurvePoint);
var
  Zero, Negated: TBigNumber;
begin
  SetBigNumberZero(Zero);
  ModularSubtract(Curve.Field, Zero, Point.Y, Negated);
  Point.Y := Negated;
end;

end.
