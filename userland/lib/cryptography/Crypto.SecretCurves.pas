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
  The NIST prime curves P-256, P-384 and P-521 (the SAE and OWE groups
  19, 20 and 21) for secrets, in constant time: nothing the time taken
  or the memory touched depends on is secret. Crypto.EllipticCurves is
  for public values (signature checks) and branches on its numbers;
  this is what SAE (Wpa.Sae) uses with the password and its random
  scalars. The same method as Crypto.P256, for any of the three sizes:

  - Numbers are fixed arrays of 32-bit limbs, little endian, always the
    curve's whole width (8, 12 or 17 limbs) whatever their value. Field
    and order arithmetic is Montgomery's (CIOS), each result ending with
    a subtraction kept or dropped by a mask, never by a branch.
  - Inverses are a^(m - 2) and square roots a^((p + 1) / 4) (all three
    primes are 3 mod 4), the Legendre symbol a^((p - 1) / 2): the
    exponents are public, so are the squarings and multiplications.
  - Selections ("x1 or x2", "y or -y") are masks over every limb;
    comparisons give masks from borrows.
  - Points are projective and added with the complete formulas for
    a = -3 of Renes, Costello and Batina (2016, algorithm 4): no case
    for the point at infinity or for doubling.
  - k P is a Montgomery ladder over every bit of the order's length,
    the two points swapped by a mask before and after each step.
  - Reducing a hash output modulo p or r goes bit by bit, a conditional
    subtraction per bit.
}
unit Crypto.SecretCurves;

{$mode objfpc}
{$pointermath on}

interface

const
  SecretLimbs = 17;
  { The largest coordinate: P-521's 66 bytes. }
  SecretMaximumBytes = 66;

type
  TSecretNumber = array[0..SecretLimbs - 1] of LongWord;

  TSecretModulus = record
    Value: TSecretNumber;
    Width: Integer;
    Bits: Integer;
    { -1 / Value mod 2^32. }
    InverseLimb: LongWord;
    RSquared: TSecretNumber;
    { R mod Value: 1 in Montgomery form. }
    One: TSecretNumber;
  end;

  TSecretCurve = record
    Group: Integer;
    Field: TSecretModulus;
    Order: TSecretModulus;
    { b and the generator in Montgomery form. }
    B: TSecretNumber;
    GeneratorX, GeneratorY: TSecretNumber;
    { Bytes of a coordinate and of the order (32, 48, 66). }
    CoordinateBytes: Integer;
    OrderBytes: Integer;
  end;

  { Projective (X : Y : Z), Montgomery form; Z = 0 is the point at
    infinity. }
  TSecretPoint = record
    X, Y, Z: TSecretNumber;
  end;

{ Group 19 (P-256), 20 (P-384) or 21 (P-521); False for another. }
function PrepareSecretCurve(Group: Integer; out Curve: TSecretCurve): Boolean;

{ Ordinary numbers and bytes (big endian, exactly Count of them). }
procedure SecretNumberFromBytes(Bytes: PByte; Count: Integer; out Number: TSecretNumber);
procedure SecretNumberToBytes(constref Number: TSecretNumber; Bytes: PByte; Count: Integer);
procedure SetSecretSmall(out Number: TSecretNumber; Value: LongWord);

{ Masks: all ones for true, zero for false. }
function SecretLessMask(constref First, Second: TSecretNumber; Width: Integer): LongWord;
function SecretZeroMask(constref Number: TSecretNumber; Width: Integer): LongWord;
function SecretEqualMask(constref First, Second: TSecretNumber; Width: Integer): LongWord;
{ Target := Source where Mask is all ones. }
procedure SecretSelect(var Target: TSecretNumber; constref Source: TSecretNumber; Mask: LongWord);
function MaskOfBit(Bit: LongWord): LongWord; inline;

{ Modular arithmetic; operands below the modulus. }
procedure ModularMultiply(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Product: TSecretNumber);
procedure ModularAdd(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber; out Sum: TSecretNumber);
procedure ModularSubtract(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Difference: TSecretNumber);
procedure ToMontgomery(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Result: TSecretNumber);
procedure FromMontgomery(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Result: TSecretNumber);
{ Base (Montgomery form) to a public exponent (ordinary). }
procedure ModularPower(constref Modulus: TSecretModulus; constref Base, Exponent: TSecretNumber;
  out Power: TSecretNumber);
{ 1 / Value (Montgomery form; 0 gives 0). }
procedure ModularInvert(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Inverse: TSecretNumber);
{ Count big-endian bytes reduced modulo the modulus (an ordinary number),
  in constant time. }
procedure ReduceBytes(constref Modulus: TSecretModulus; Bytes: PByte; Count: Integer; out Remainder: TSecretNumber);
{ (First + Second) mod m for ordinary numbers below m. }
procedure AddReduced(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Sum: TSecretNumber);

{ The field (Montgomery form). }
{ x^3 - 3x + b. }
procedure CurveRightSide(constref Curve: TSecretCurve; constref X: TSecretNumber; out Value: TSecretNumber);
{ All ones when Value is a square (zero included). }
function QuadraticResidueMask(constref Curve: TSecretCurve; constref Value: TSecretNumber): LongWord;
{ A square root of a square. }
procedure FieldSquareRoot(constref Curve: TSecretCurve; constref Value: TSecretNumber; out Root: TSecretNumber);
procedure FieldNegate(constref Curve: TSecretCurve; constref Value: TSecretNumber; out Negated: TSecretNumber);

{ Points. X and Y in Montgomery form. }
procedure SecretPointFromAffine(constref Curve: TSecretCurve; constref X, Y: TSecretNumber; out Point: TSecretPoint);
procedure SecretAddPoints(constref Curve: TSecretCurve; constref First, Second: TSecretPoint; out Sum: TSecretPoint);
procedure SecretNegatePoint(constref Curve: TSecretCurve; var Point: TSecretPoint);
{ Scalar (ordinary, below 2^(order bits)) times Point. }
procedure SecretMultiplyPoint(constref Curve: TSecretCurve; constref Scalar: TSecretNumber; constref Point: TSecretPoint;
  out Product: TSecretPoint);
{ The affine coordinates as ordinary numbers; False for the point at
  infinity (the time does not depend on it). }
function SecretToAffine(constref Curve: TSecretCurve; constref Point: TSecretPoint; out X, Y: TSecretNumber): Boolean;
{ x || y, each CoordinateBytes long; False for the point at infinity. }
function SecretPointToBytes(constref Curve: TSecretCurve; constref Point: TSecretPoint; Output: PByte): Boolean;
{ From x || y: both below p and on the curve (public values). }
function SecretPointFromBytes(constref Curve: TSecretCurve; Bytes: PByte; out Point: TSecretPoint): Boolean;
procedure WipeSecret(var Number: TSecretNumber);

implementation

uses
  Crypto.Bits;

const
  P256Prime = 'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff';
  P256B = '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b';
  P256GeneratorX = '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296';
  P256GeneratorY = '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5';
  P256Order = 'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551';

  P384Prime = 'fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe' +
    'ffffffff0000000000000000ffffffff';
  P384B = 'b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875a' +
    'c656398d8a2ed19d2a85c8edd3ec2aef';
  P384GeneratorX = 'aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a38' +
    '5502f25dbf55296c3a545e3872760ab7';
  P384GeneratorY = '3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c0' +
    '0a60b1ce1d7e819d7a431d7c90ea0e5f';
  P384Order = 'ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf' +
    '581a0db248b0a77aecec196accc52973';

  P521Prime = '01ff' + 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff' +
    'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff';
  P521B = '0051' + '953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e1' +
    '56193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00';
  P521GeneratorX = '00c6' + '858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dba' +
    'a14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66';
  P521GeneratorY = '0118' + '39296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c' +
    '97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650';
  P521Order = '01ff' + 'fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa' +
    '51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409';

{$push}{$Q-}{$R-} { limb arithmetic: borrows, carries and masks are modulo 2^64 by design }
function MaskOfBit(Bit: LongWord): LongWord; inline;
begin
  Result := LongWord(QWord(0) - QWord(Bit and 1));
end;
{$pop}

procedure WipeSecret(var Number: TSecretNumber);
begin
  WipeMemory(@Number[0], SizeOf(Number));
end;

procedure SetSecretSmall(out Number: TSecretNumber; Value: LongWord);
begin
  FillChar(Number, SizeOf(Number), 0);
  Number[0] := Value;
end;

procedure SecretNumberFromBytes(Bytes: PByte; Count: Integer; out Number: TSecretNumber);
var
  Index: Integer;
begin
  FillChar(Number, SizeOf(Number), 0);
  for Index := 0 to Count - 1 do
    if Index < 4 * SecretLimbs then
      Number[Index div 4] := Number[Index div 4] or (LongWord(Bytes[Count - 1 - Index]) shl (8 * (Index mod 4)));
end;

procedure SecretNumberToBytes(constref Number: TSecretNumber; Bytes: PByte; Count: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if Index < 4 * SecretLimbs then
      Bytes[Count - 1 - Index] := Byte(Number[Index div 4] shr (8 * (Index mod 4)))
    else
      Bytes[Count - 1 - Index] := 0;
end;

function HexValue(Character: Char): LongWord;
begin
  case Character of
    '0'..'9': Result := Ord(Character) - Ord('0');
    'a'..'f': Result := Ord(Character) - Ord('a') + 10;
    'A'..'F': Result := Ord(Character) - Ord('A') + 10;
  else
    Result := 0;
  end;
end;

procedure NumberFromHex(const Digits: string; out Number: TSecretNumber);
var
  Index, Position: Integer;
begin
  FillChar(Number, SizeOf(Number), 0);
  for Index := 0 to Length(Digits) - 1 do
  begin
    Position := Index;
    Number[Position div 8] := Number[Position div 8] or
      (HexValue(Digits[Length(Digits) - Index]) shl (4 * (Position mod 8)));
  end;
end;

{ Output := First - Second over Width limbs; the borrow (0 or 1). }
{$push}{$Q-}{$R-} { the borrow propagates through modulo 2^64 differences }
function SubtractLimbs(out Output: TSecretNumber; constref First, Second: TSecretNumber; Width: Integer): LongWord;
var
  Index: Integer;
  Difference: QWord;
begin
  Output := First;
  Result := 0;
  for Index := 0 to Width - 1 do
  begin
    Difference := QWord(First[Index]) - QWord(Second[Index]) - Result;
    Output[Index] := LongWord(Difference);
    Result := LongWord(Difference shr 63);
  end;
end;
{$pop}

{$push}{$Q-}{$R-} { limb arithmetic: borrows, carries and masks are modulo 2^64 by design }
function AddLimbs(out Output: TSecretNumber; constref First, Second: TSecretNumber; Width: Integer): LongWord;
var
  Index: Integer;
  Sum: QWord;
begin
  Output := First;
  Sum := 0;
  for Index := 0 to Width - 1 do
  begin
    Sum := QWord(First[Index]) + QWord(Second[Index]) + (Sum shr 32);
    Output[Index] := LongWord(Sum);
  end;
  Result := LongWord(Sum shr 32);
end;
{$pop}

procedure SecretSelect(var Target: TSecretNumber; constref Source: TSecretNumber; Mask: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to SecretLimbs - 1 do
    Target[Index] := (Source[Index] and Mask) or (Target[Index] and not Mask);
end;

{$push}{$Q-}{$R-} { constant time masks are made modulo 2^64 }
function SecretLessMask(constref First, Second: TSecretNumber; Width: Integer): LongWord;
var
  Scratch: TSecretNumber;
begin
  Result := MaskOfBit(SubtractLimbs(Scratch, First, Second, Width));
end;
{$pop}

{$push}{$Q-}{$R-} { constant time masks are made modulo 2^64 }
function SecretZeroMask(constref Number: TSecretNumber; Width: Integer): LongWord;
var
  Index: Integer;
  Bits: LongWord;
begin
  Bits := 0;
  for Index := 0 to Width - 1 do
    Bits := Bits or Number[Index];
  { Bits = 0 exactly when (Bits - 1) borrows. }
  Result := MaskOfBit(LongWord((QWord(Bits) - 1) shr 63));
end;
{$pop}

{$push}{$Q-}{$R-} { constant time masks are made modulo 2^64 }
function SecretEqualMask(constref First, Second: TSecretNumber; Width: Integer): LongWord;
var
  Index: Integer;
  Bits: LongWord;
begin
  Bits := 0;
  for Index := 0 to Width - 1 do
    Bits := Bits or (First[Index] xor Second[Index]);
  Result := MaskOfBit(LongWord((QWord(Bits) - 1) shr 63));
end;
{$pop}

procedure ShiftRightOne(var Number: TSecretNumber);
var
  Index: Integer;
begin
  for Index := 0 to SecretLimbs - 2 do
    Number[Index] := (Number[Index] shr 1) or (Number[Index + 1] shl 31);
  Number[SecretLimbs - 1] := Number[SecretLimbs - 1] shr 1;
end;

{ Value (with one more limb Top, 0 or 1; below 2 m) reduced below m. }
procedure ReduceOnce(constref Modulus: TSecretModulus; var Value: TSecretNumber; Top: LongWord);
var
  Reduced: TSecretNumber;
  Borrow: LongWord;
begin
  Borrow := SubtractLimbs(Reduced, Value, Modulus.Value, Modulus.Width);
  SecretSelect(Value, Reduced, MaskOfBit(Top or (Borrow xor 1)));
end;

procedure ModularAdd(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber; out Sum: TSecretNumber);
var
  Carry: LongWord;
begin
  Carry := AddLimbs(Sum, First, Second, Modulus.Width);
  ReduceOnce(Modulus, Sum, Carry);
end;

procedure AddReduced(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Sum: TSecretNumber);
begin
  ModularAdd(Modulus, First, Second, Sum);
end;

procedure ModularSubtract(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Difference: TSecretNumber);
var
  Borrow: LongWord;
  Corrected: TSecretNumber;
begin
  Borrow := SubtractLimbs(Difference, First, Second, Modulus.Width);
  AddLimbs(Corrected, Difference, Modulus.Value, Modulus.Width);
  SecretSelect(Difference, Corrected, MaskOfBit(Borrow));
end;

{$push}{$Q-}{$R-} { limb arithmetic: borrows, carries and masks are modulo 2^64 by design }
procedure ModularMultiply(constref Modulus: TSecretModulus; constref First, Second: TSecretNumber;
  out Product: TSecretNumber);
var
  Accumulator: array[0..SecretLimbs + 1] of LongWord;
  Outer, Inner, Width: Integer;
  Carry, Partial: QWord;
  Factor: LongWord;
begin
  Width := Modulus.Width;
  FillChar(Accumulator, SizeOf(Accumulator), 0);
  for Outer := 0 to Width - 1 do
  begin
    Carry := 0;
    for Inner := 0 to Width - 1 do
    begin
      Partial := QWord(Accumulator[Inner]) + QWord(First[Inner]) * Second[Outer] + Carry;
      Accumulator[Inner] := LongWord(Partial);
      Carry := Partial shr 32;
    end;
    Partial := QWord(Accumulator[Width]) + Carry;
    Accumulator[Width] := LongWord(Partial);
    Accumulator[Width + 1] := LongWord(Partial shr 32);
    Factor := LongWord(QWord(Accumulator[0]) * Modulus.InverseLimb);
    Partial := QWord(Accumulator[0]) + QWord(Factor) * Modulus.Value[0];
    Carry := Partial shr 32;
    for Inner := 1 to Width - 1 do
    begin
      Partial := QWord(Accumulator[Inner]) + QWord(Factor) * Modulus.Value[Inner] + Carry;
      Accumulator[Inner - 1] := LongWord(Partial);
      Carry := Partial shr 32;
    end;
    Partial := QWord(Accumulator[Width]) + Carry;
    Accumulator[Width - 1] := LongWord(Partial);
    Accumulator[Width] := Accumulator[Width + 1] + LongWord(Partial shr 32);
  end;
  FillChar(Product, SizeOf(Product), 0);
  for Inner := 0 to Width - 1 do
    Product[Inner] := Accumulator[Inner];
  ReduceOnce(Modulus, Product, Accumulator[Width]);
  WipeMemory(@Accumulator, SizeOf(Accumulator));
end;
{$pop}

procedure ToMontgomery(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Result: TSecretNumber);
begin
  ModularMultiply(Modulus, Value, Modulus.RSquared, Result);
end;

procedure FromMontgomery(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Result: TSecretNumber);
var
  One: TSecretNumber;
begin
  SetSecretSmall(One, 1);
  ModularMultiply(Modulus, Value, One, Result);
end;

procedure ModularPower(constref Modulus: TSecretModulus; constref Base, Exponent: TSecretNumber;
  out Power: TSecretNumber);
var
  Bit: Integer;
  Scratch: TSecretNumber;
begin
  Power := Modulus.One;
  for Bit := 32 * Modulus.Width - 1 downto 0 do
  begin
    ModularMultiply(Modulus, Power, Power, Scratch);
    Power := Scratch;
    { The exponent is public: branching on it reveals nothing. }
    if ((Exponent[Bit div 32] shr (Bit mod 32)) and 1) <> 0 then
    begin
      ModularMultiply(Modulus, Power, Base, Scratch);
      Power := Scratch;
    end;
  end;
end;

procedure ModularInvert(constref Modulus: TSecretModulus; constref Value: TSecretNumber; out Inverse: TSecretNumber);
var
  Exponent, Two: TSecretNumber;
begin
  SetSecretSmall(Two, 2);
  SubtractLimbs(Exponent, Modulus.Value, Two, Modulus.Width);
  ModularPower(Modulus, Value, Exponent, Inverse);
end;

procedure ReduceBytes(constref Modulus: TSecretModulus; Bytes: PByte; Count: Integer; out Remainder: TSecretNumber);
var
  Index, Bit, Limb: Integer;
  Carry, Incoming: LongWord;
begin
  FillChar(Remainder, SizeOf(Remainder), 0);
  for Index := 0 to Count - 1 do
    for Bit := 7 downto 0 do
    begin
      { Remainder := 2 Remainder + bit (below 2 m), then reduced once. }
      Incoming := (Bytes[Index] shr Bit) and 1;
      Carry := Incoming;
      for Limb := 0 to Modulus.Width - 1 do
      begin
        Incoming := Remainder[Limb] shr 31;
        Remainder[Limb] := (Remainder[Limb] shl 1) or Carry;
        Carry := Incoming;
      end;
      ReduceOnce(Modulus, Remainder, Carry);
    end;
end;

{$push}{$Q-}{$R-} { limb arithmetic: borrows, carries and masks are modulo 2^64 by design }
function NegatedInverseLimb(Value: LongWord): LongWord;
var
  Inverse: LongWord;
  Step: Integer;
begin
  Inverse := 1;
  for Step := 1 to 5 do
    Inverse := LongWord(QWord(Inverse) * LongWord(2 - LongWord(QWord(Value) * Inverse)));
  Result := LongWord(QWord(0) - Inverse);
end;
{$pop}

procedure PrepareModulus(out Modulus: TSecretModulus; const Digits: string);
var
  Number: TSecretNumber;
  Step, Index: Integer;
  Carry: LongWord;
begin
  FillChar(Modulus, SizeOf(Modulus), 0);
  NumberFromHex(Digits, Modulus.Value);
  Modulus.Width := SecretLimbs;
  while (Modulus.Width > 1) and (Modulus.Value[Modulus.Width - 1] = 0) do
    Dec(Modulus.Width);
  Modulus.Bits := 32 * Modulus.Width;
  while (Modulus.Bits > 0) and
    (((Modulus.Value[(Modulus.Bits - 1) div 32] shr ((Modulus.Bits - 1) mod 32)) and 1) = 0) do
    Dec(Modulus.Bits);
  Modulus.InverseLimb := NegatedInverseLimb(Modulus.Value[0]);
  { R mod m and R^2 mod m by doubling 1 (public values). }
  SetSecretSmall(Number, 1);
  for Step := 1 to 64 * Modulus.Width do
  begin
    Carry := AddLimbs(Number, Number, Number, Modulus.Width);
    ReduceOnce(Modulus, Number, Carry);
    if Step = 32 * Modulus.Width then
      Modulus.One := Number;
  end;
  Modulus.RSquared := Number;
  for Index := Modulus.Width to SecretLimbs - 1 do
  begin
    Modulus.One[Index] := 0;
    Modulus.RSquared[Index] := 0;
  end;
end;

function PrepareSecretCurve(Group: Integer; out Curve: TSecretCurve): Boolean;
var
  Ordinary: TSecretNumber;
  BDigits, XDigits, YDigits: string;
begin
  FillChar(Curve, SizeOf(Curve), 0);
  Result := True;
  case Group of
    19:
      begin
        PrepareModulus(Curve.Field, P256Prime);
        PrepareModulus(Curve.Order, P256Order);
        BDigits := P256B;
        XDigits := P256GeneratorX;
        YDigits := P256GeneratorY;
      end;
    20:
      begin
        PrepareModulus(Curve.Field, P384Prime);
        PrepareModulus(Curve.Order, P384Order);
        BDigits := P384B;
        XDigits := P384GeneratorX;
        YDigits := P384GeneratorY;
      end;
    21:
      begin
        PrepareModulus(Curve.Field, P521Prime);
        PrepareModulus(Curve.Order, P521Order);
        BDigits := P521B;
        XDigits := P521GeneratorX;
        YDigits := P521GeneratorY;
      end;
  else
    Exit(False);
  end;
  Curve.Group := Group;
  Curve.CoordinateBytes := (Curve.Field.Bits + 7) div 8;
  Curve.OrderBytes := (Curve.Order.Bits + 7) div 8;
  NumberFromHex(BDigits, Ordinary);
  ToMontgomery(Curve.Field, Ordinary, Curve.B);
  NumberFromHex(XDigits, Ordinary);
  ToMontgomery(Curve.Field, Ordinary, Curve.GeneratorX);
  NumberFromHex(YDigits, Ordinary);
  ToMontgomery(Curve.Field, Ordinary, Curve.GeneratorY);
end;

{ --- The field ------------------------------------------------------ }

procedure FieldMultiply(constref Curve: TSecretCurve; constref First, Second: TSecretNumber;
  out Product: TSecretNumber); inline;
begin
  ModularMultiply(Curve.Field, First, Second, Product);
end;

procedure FieldAdd(constref Curve: TSecretCurve; constref First, Second: TSecretNumber; out Sum: TSecretNumber); inline;
begin
  ModularAdd(Curve.Field, First, Second, Sum);
end;

procedure FieldSubtract(constref Curve: TSecretCurve; constref First, Second: TSecretNumber;
  out Difference: TSecretNumber); inline;
begin
  ModularSubtract(Curve.Field, First, Second, Difference);
end;

procedure FieldNegate(constref Curve: TSecretCurve; constref Value: TSecretNumber; out Negated: TSecretNumber);
var
  Zero: TSecretNumber;
begin
  FillChar(Zero, SizeOf(Zero), 0);
  ModularSubtract(Curve.Field, Zero, Value, Negated);
end;

procedure CurveRightSide(constref Curve: TSecretCurve; constref X: TSecretNumber; out Value: TSecretNumber);
var
  Square, Cube, Twice, Thrice, Difference: TSecretNumber;
begin
  FieldMultiply(Curve, X, X, Square);
  FieldMultiply(Curve, Square, X, Cube);
  FieldAdd(Curve, X, X, Twice);
  FieldAdd(Curve, Twice, X, Thrice);
  FieldSubtract(Curve, Cube, Thrice, Difference);
  FieldAdd(Curve, Difference, Curve.B, Value);
end;

function QuadraticResidueMask(constref Curve: TSecretCurve; constref Value: TSecretNumber): LongWord;
var
  Exponent, One, Power: TSecretNumber;
begin
  { (p - 1) / 2. }
  SetSecretSmall(One, 1);
  SubtractLimbs(Exponent, Curve.Field.Value, One, Curve.Field.Width);
  ShiftRightOne(Exponent);
  ModularPower(Curve.Field, Value, Exponent, Power);
  Result := SecretEqualMask(Power, Curve.Field.One, Curve.Field.Width) or
    SecretZeroMask(Value, Curve.Field.Width);
end;

procedure FieldSquareRoot(constref Curve: TSecretCurve; constref Value: TSecretNumber; out Root: TSecretNumber);
var
  Exponent, One: TSecretNumber;
begin
  { (p + 1) / 4: p is 3 mod 4 for all three curves. }
  SetSecretSmall(One, 1);
  AddLimbs(Exponent, Curve.Field.Value, One, Curve.Field.Width);
  ShiftRightOne(Exponent);
  ShiftRightOne(Exponent);
  ModularPower(Curve.Field, Value, Exponent, Root);
end;

{ --- Points ------------------------------------------------------------- }

procedure SecretPointFromAffine(constref Curve: TSecretCurve; constref X, Y: TSecretNumber; out Point: TSecretPoint);
begin
  Point.X := X;
  Point.Y := Y;
  Point.Z := Curve.Field.One;
end;

{ Renes-Costello-Batina algorithm 4: complete addition for a = -3. }
procedure SecretAddPoints(constref Curve: TSecretCurve; constref First, Second: TSecretPoint; out Sum: TSecretPoint);
var
  T0, T1, T2, T3, T4, X3, Y3, Z3, Scratch: TSecretNumber;
begin
  FieldMultiply(Curve, First.X, Second.X, T0);
  FieldMultiply(Curve, First.Y, Second.Y, T1);
  FieldMultiply(Curve, First.Z, Second.Z, T2);
  FieldAdd(Curve, First.X, First.Y, T3);
  FieldAdd(Curve, Second.X, Second.Y, T4);
  FieldMultiply(Curve, T3, T4, Scratch); T3 := Scratch;
  FieldAdd(Curve, T0, T1, T4);
  FieldSubtract(Curve, T3, T4, Scratch); T3 := Scratch;
  FieldAdd(Curve, First.Y, First.Z, T4);
  FieldAdd(Curve, Second.Y, Second.Z, X3);
  FieldMultiply(Curve, T4, X3, Scratch); T4 := Scratch;
  FieldAdd(Curve, T1, T2, X3);
  FieldSubtract(Curve, T4, X3, Scratch); T4 := Scratch;
  FieldAdd(Curve, First.X, First.Z, X3);
  FieldAdd(Curve, Second.X, Second.Z, Y3);
  FieldMultiply(Curve, X3, Y3, Scratch); X3 := Scratch;
  FieldAdd(Curve, T0, T2, Y3);
  FieldSubtract(Curve, X3, Y3, Scratch); Y3 := Scratch;
  FieldMultiply(Curve, Curve.B, T2, Z3);
  FieldSubtract(Curve, Y3, Z3, X3);
  FieldAdd(Curve, X3, X3, Z3);
  FieldAdd(Curve, X3, Z3, Scratch); X3 := Scratch;
  FieldSubtract(Curve, T1, X3, Z3);
  FieldAdd(Curve, T1, X3, Scratch); X3 := Scratch;
  FieldMultiply(Curve, Curve.B, Y3, Scratch); Y3 := Scratch;
  FieldAdd(Curve, T2, T2, T1);
  FieldAdd(Curve, T1, T2, Scratch); T2 := Scratch;
  FieldSubtract(Curve, Y3, T2, Scratch); Y3 := Scratch;
  FieldSubtract(Curve, Y3, T0, Scratch); Y3 := Scratch;
  FieldAdd(Curve, Y3, Y3, T1);
  FieldAdd(Curve, T1, Y3, Scratch); Y3 := Scratch;
  FieldAdd(Curve, T0, T0, T1);
  FieldAdd(Curve, T1, T0, Scratch); T0 := Scratch;
  FieldSubtract(Curve, T0, T2, Scratch); T0 := Scratch;
  FieldMultiply(Curve, T4, Y3, T1);
  FieldMultiply(Curve, T0, Y3, T2);
  FieldMultiply(Curve, X3, Z3, Y3);
  FieldAdd(Curve, Y3, T2, Scratch); Y3 := Scratch;
  FieldMultiply(Curve, T3, X3, Scratch); X3 := Scratch;
  FieldSubtract(Curve, X3, T1, Scratch); X3 := Scratch;
  FieldMultiply(Curve, T4, Z3, Scratch); Z3 := Scratch;
  FieldMultiply(Curve, T3, T0, T1);
  FieldAdd(Curve, Z3, T1, Scratch); Z3 := Scratch;
  Sum.X := X3;
  Sum.Y := Y3;
  Sum.Z := Z3;
end;

procedure SecretNegatePoint(constref Curve: TSecretCurve; var Point: TSecretPoint);
var
  Negated: TSecretNumber;
begin
  FieldNegate(Curve, Point.Y, Negated);
  Point.Y := Negated;
end;

procedure SwapPoints(var First, Second: TSecretPoint; Mask: LongWord);
var
  Index: Integer;
  Difference: LongWord;
begin
  for Index := 0 to SecretLimbs - 1 do
  begin
    Difference := (First.X[Index] xor Second.X[Index]) and Mask;
    First.X[Index] := First.X[Index] xor Difference;
    Second.X[Index] := Second.X[Index] xor Difference;
    Difference := (First.Y[Index] xor Second.Y[Index]) and Mask;
    First.Y[Index] := First.Y[Index] xor Difference;
    Second.Y[Index] := Second.Y[Index] xor Difference;
    Difference := (First.Z[Index] xor Second.Z[Index]) and Mask;
    First.Z[Index] := First.Z[Index] xor Difference;
    Second.Z[Index] := Second.Z[Index] xor Difference;
  end;
end;

procedure SecretMultiplyPoint(constref Curve: TSecretCurve; constref Scalar: TSecretNumber; constref Point: TSecretPoint;
  out Product: TSecretPoint);
var
  Other, Sum, Doubled: TSecretPoint;
  Bit: Integer;
  Mask: LongWord;
begin
  { Product starts as the point at infinity (0 : 1 : 0). }
  FillChar(Product, SizeOf(Product), 0);
  Product.Y := Curve.Field.One;
  Other := Point;
  for Bit := Curve.Order.Bits - 1 downto 0 do
  begin
    Mask := MaskOfBit(Scalar[Bit div 32] shr (Bit mod 32));
    SwapPoints(Product, Other, Mask);
    SecretAddPoints(Curve, Product, Other, Sum);
    SecretAddPoints(Curve, Product, Product, Doubled);
    Other := Sum;
    Product := Doubled;
    SwapPoints(Product, Other, Mask);
  end;
  WipeMemory(@Other, SizeOf(Other));
  WipeMemory(@Sum, SizeOf(Sum));
  WipeMemory(@Doubled, SizeOf(Doubled));
end;

function SecretToAffine(constref Curve: TSecretCurve; constref Point: TSecretPoint; out X, Y: TSecretNumber): Boolean;
var
  Inverse, Coordinate: TSecretNumber;
begin
  Result := SecretZeroMask(Point.Z, Curve.Field.Width) = 0;
  ModularInvert(Curve.Field, Point.Z, Inverse);
  FieldMultiply(Curve, Point.X, Inverse, Coordinate);
  FromMontgomery(Curve.Field, Coordinate, X);
  FieldMultiply(Curve, Point.Y, Inverse, Coordinate);
  FromMontgomery(Curve.Field, Coordinate, Y);
  WipeSecret(Inverse);
  WipeSecret(Coordinate);
end;

function SecretPointToBytes(constref Curve: TSecretCurve; constref Point: TSecretPoint; Output: PByte): Boolean;
var
  X, Y: TSecretNumber;
begin
  Result := SecretToAffine(Curve, Point, X, Y);
  SecretNumberToBytes(X, Output, Curve.CoordinateBytes);
  SecretNumberToBytes(Y, Output + Curve.CoordinateBytes, Curve.CoordinateBytes);
end;

function SecretPointFromBytes(constref Curve: TSecretCurve; Bytes: PByte; out Point: TSecretPoint): Boolean;
var
  X, Y, XMont, YMont, Left, Right: TSecretNumber;
begin
  SecretNumberFromBytes(Bytes, Curve.CoordinateBytes, X);
  SecretNumberFromBytes(Bytes + Curve.CoordinateBytes, Curve.CoordinateBytes, Y);
  Result := (SecretLessMask(X, Curve.Field.Value, Curve.Field.Width) <> 0) and
    (SecretLessMask(Y, Curve.Field.Value, Curve.Field.Width) <> 0);
  ToMontgomery(Curve.Field, X, XMont);
  ToMontgomery(Curve.Field, Y, YMont);
  FieldMultiply(Curve, YMont, YMont, Left);
  CurveRightSide(Curve, XMont, Right);
  Result := Result and (SecretEqualMask(Left, Right, Curve.Field.Width) <> 0);
  SecretPointFromAffine(Curve, XMont, YMont, Point);
end;

end.
