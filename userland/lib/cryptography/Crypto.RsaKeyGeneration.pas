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
  New RSA keys (RFC 8017 section 3): two random primes p and q of half
  the modulus's bits each (their top two bits set, so n has exactly the
  bits asked for), found by trial division by small primes and then
  Miller-Rabin rounds; d = e^-1 mod (p - 1)(q - 1), and the CRT values
  dP, dQ and qInv. The public exponent is a prime that fits 32 bits
  (65537 or 3, in practice).
}
unit Crypto.RsaKeyGeneration;

{$mode objfpc}
{$pointermath on}

interface

uses
  Crypto.BigNumbers;

type
  TRsaKeyParts = record
    Modulus: TBigNumber;
    PublicExponent: TBigNumber;
    PrivateExponent: TBigNumber;
    Prime1: TBigNumber;
    Prime2: TBigNumber;
    Exponent1: TBigNumber;
    Exponent2: TBigNumber;
    Coefficient: TBigNumber;
  end;

{ False for a modulus of fewer than 256 or more than 8192 bits, or an
  exponent that is not an odd prime. }
function GenerateRsaKey(ModulusBits: Integer; PublicExponent: LongWord; out Parts: TRsaKeyParts): Boolean;
procedure WipeRsaKeyParts(var Parts: TRsaKeyParts);

{ Miller-Rabin with Rounds random bases, after trial division. }
function IsProbablePrime(constref Candidate: TBigNumber; Rounds: Integer): Boolean;

implementation

uses
  Crypto.Bits,
  Crypto.Random;

const
  SmallPrimeCount = 2048;

var
  SmallPrimes: array[0..SmallPrimeCount - 1] of LongWord;
  SmallPrimesReady: Boolean;

procedure PrepareSmallPrimes;
var
  Count: Integer;
  Candidate, Index: LongWord;
  Composite: Boolean;
begin
  if SmallPrimesReady then
    Exit;
  Count := 0;
  Candidate := 3;
  while Count < SmallPrimeCount do
  begin
    Composite := False;
    Index := 0;
    while (Index < LongWord(Count)) and (SmallPrimes[Index] * SmallPrimes[Index] <= Candidate) do
    begin
      if Candidate mod SmallPrimes[Index] = 0 then
      begin
        Composite := True;
        Break;
      end;
      Inc(Index);
    end;
    if not Composite then
    begin
      SmallPrimes[Count] := Candidate;
      Inc(Count);
    end;
    Inc(Candidate, 2);
  end;
  SmallPrimesReady := True;
end;

procedure TrimLimbs(var Number: TBigNumber);
begin
  while (Number.LimbCount > 0) and (Number.Limbs[Number.LimbCount - 1] = 0) do
    Dec(Number.LimbCount);
end;

function SmallRemainder(constref Number: TBigNumber; Divisor: LongWord): LongWord;
var
  Index: Integer;
  Remainder: QWord;
begin
  Remainder := 0;
  for Index := Number.LimbCount - 1 downto 0 do
    Remainder := ((Remainder shl 32) or Number.Limbs[Index]) mod Divisor;
  Result := LongWord(Remainder);
end;

{ Number := Number * Factor + Addend; False when it does not fit. }
function MultiplySmallAdd(var Number: TBigNumber; Factor, Addend: LongWord): Boolean;
var
  Index: Integer;
  Carry, Product: QWord;
begin
  Carry := Addend;
  for Index := 0 to Number.LimbCount - 1 do
  begin
    Product := QWord(Number.Limbs[Index]) * Factor + Carry;
    Number.Limbs[Index] := LongWord(Product);
    Carry := Product shr 32;
  end;
  if Carry <> 0 then
  begin
    if Number.LimbCount >= BigNumberMaximumLimbs then
      Exit(False);
    Number.Limbs[Number.LimbCount] := LongWord(Carry);
    Inc(Number.LimbCount);
  end;
  Result := True;
end;

{ Number := Number div Divisor; the remainder is returned. }
function DivideSmall(var Number: TBigNumber; Divisor: LongWord): LongWord;
var
  Index: Integer;
  Remainder, Part: QWord;
begin
  Remainder := 0;
  for Index := Number.LimbCount - 1 downto 0 do
  begin
    Part := (Remainder shl 32) or Number.Limbs[Index];
    Number.Limbs[Index] := LongWord(Part div Divisor);
    Remainder := Part mod Divisor;
  end;
  TrimLimbs(Number);
  Result := LongWord(Remainder);
end;

function MultiplyBigNumbers(out Product: TBigNumber; constref First, Second: TBigNumber): Boolean;
var
  Outer, Inner: Integer;
  Carry, Sum: QWord;
begin
  SetBigNumberZero(Product);
  if First.LimbCount + Second.LimbCount > BigNumberMaximumLimbs then
    Exit(False);
  for Outer := 0 to First.LimbCount - 1 do
  begin
    Carry := 0;
    for Inner := 0 to Second.LimbCount - 1 do
    begin
      Sum := QWord(First.Limbs[Outer]) * Second.Limbs[Inner] + Product.Limbs[Outer + Inner] + Carry;
      Product.Limbs[Outer + Inner] := LongWord(Sum);
      Carry := Sum shr 32;
    end;
    Product.Limbs[Outer + Second.LimbCount] := LongWord(Carry);
  end;
  Product.LimbCount := First.LimbCount + Second.LimbCount;
  TrimLimbs(Product);
  Result := True;
end;

procedure ShiftRightOne(var Number: TBigNumber);
var
  Index: Integer;
begin
  for Index := 0 to Number.LimbCount - 1 do
  begin
    Number.Limbs[Index] := Number.Limbs[Index] shr 1;
    if Index + 1 < Number.LimbCount then
      Number.Limbs[Index] := Number.Limbs[Index] or (Number.Limbs[Index + 1] shl 31);
  end;
  TrimLimbs(Number);
end;

function PowerModSmall(Base, Exponent, Modulus: QWord): QWord;
begin
  Result := 1;
  Base := Base mod Modulus;
  while Exponent > 0 do
  begin
    if Exponent and 1 <> 0 then
      Result := (Result * Base) mod Modulus;
    Base := (Base * Base) mod Modulus;
    Exponent := Exponent shr 1;
  end;
end;

function IsSmallPrime(Value: LongWord): Boolean;
var
  Divisor: LongWord;
begin
  if Value < 2 then
    Exit(False);
  if Value mod 2 = 0 then
    Exit(Value = 2);
  Divisor := 3;
  while QWord(Divisor) * Divisor <= Value do
  begin
    if Value mod Divisor = 0 then
      Exit(False);
    Inc(Divisor, 2);
  end;
  Result := True;
end;

function IsProbablePrime(constref Candidate: TBigNumber; Rounds: Integer): Boolean;
var
  Modulus: TMontgomeryModulus;
  Index, Round, Shifts, Step, Bytes: Integer;
  One, Two, MinusOne, Odd, Base, Value, Squared: TBigNumber;
  Buffer: array[0..BigNumberMaximumBytes - 1] of Byte;
  Witness: Boolean;
begin
  PrepareSmallPrimes;
  if (Candidate.LimbCount = 0) or not BigNumberBit(Candidate, 0) then
    Exit((Candidate.LimbCount = 1) and (Candidate.Limbs[0] = 2));
  if Candidate.LimbCount = 1 then
    Exit(IsSmallPrime(Candidate.Limbs[0]));
  for Index := 0 to SmallPrimeCount - 1 do
    if SmallRemainder(Candidate, SmallPrimes[Index]) = 0 then
      Exit(False);
  if not PrepareMontgomeryModulus(Modulus, Candidate) then
    Exit(False);
  SetBigNumberSmall(One, 1);
  SetBigNumberSmall(Two, 2);
  SubtractBigNumbers(MinusOne, Candidate, One);
  Odd := MinusOne;
  Shifts := 0;
  while not BigNumberBit(Odd, 0) do
  begin
    ShiftRightOne(Odd);
    Inc(Shifts);
  end;
  Bytes := (BigNumberBitLength(Candidate) - 1) div 8;
  for Round := 1 to Rounds do
  begin
    { A base in [2, n - 2]: fewer bytes than n has. }
    repeat
      RandomBytes(@Buffer[0], Bytes);
      BigNumberFromBytes(Base, @Buffer[0], Bytes);
    until (CompareBigNumbers(Base, Two) >= 0) and (CompareBigNumbers(Base, MinusOne) < 0);
    ModularPower(Modulus, Base, Odd, Value);
    if BigNumbersEqual(Value, One) or BigNumbersEqual(Value, MinusOne) then
      Continue;
    Witness := True;
    for Step := 1 to Shifts - 1 do
    begin
      ModularPower(Modulus, Value, Two, Squared);
      Value := Squared;
      if BigNumbersEqual(Value, MinusOne) then
      begin
        Witness := False;
        Break;
      end;
    end;
    if Witness then
      Exit(False);
  end;
  Result := True;
end;

{ A random prime of exactly Bits bits, its top two bits set, with
  p - 1 not a multiple of Exponent. }
procedure GeneratePrime(Bits: Integer; Exponent: LongWord; out Prime: TBigNumber);
var
  Buffer: array[0..BigNumberMaximumBytes - 1] of Byte;
  Bytes, TopBits, Rounds: Integer;
begin
  Bytes := (Bits + 7) div 8;
  TopBits := Bits - 8 * (Bytes - 1);
  if Bits >= 512 then
    Rounds := 6
  else
    Rounds := 12;
  repeat
    RandomBytes(@Buffer[0], Bytes);
    Buffer[0] := Buffer[0] and Byte((1 shl TopBits) - 1);
    if TopBits >= 2 then
      Buffer[0] := Buffer[0] or Byte(3 shl (TopBits - 2))
    else
    begin
      Buffer[0] := Buffer[0] or 1;
      Buffer[1] := Buffer[1] or $80;
    end;
    Buffer[Bytes - 1] := Buffer[Bytes - 1] or 1;
    BigNumberFromBytes(Prime, @Buffer[0], Bytes);
  until (SmallRemainder(Prime, Exponent) <> 1) and IsProbablePrime(Prime, Rounds);
  WipeMemory(@Buffer[0], SizeOf(Buffer));
end;

function GenerateRsaKey(ModulusBits: Integer; PublicExponent: LongWord; out Parts: TRsaKeyParts): Boolean;
var
  One, PrimeLess1, PrimeLess2, Totient, Reduced, Converted, Inverse: TBigNumber;
  Montgomery: TMontgomeryModulus;
  Factor: LongWord;
begin
  FillChar(Parts, SizeOf(Parts), 0);
  if (ModulusBits < 256) or (ModulusBits > 8192) or (PublicExponent < 3) or not IsSmallPrime(PublicExponent) then
    Exit(False);
  SetBigNumberSmall(One, 1);
  repeat
    GeneratePrime(ModulusBits div 2, PublicExponent, Parts.Prime1);
    repeat
      GeneratePrime(ModulusBits - ModulusBits div 2, PublicExponent, Parts.Prime2);
    until not BigNumbersEqual(Parts.Prime1, Parts.Prime2);
    if not MultiplyBigNumbers(Parts.Modulus, Parts.Prime1, Parts.Prime2) then
      Exit(False);
  until BigNumberBitLength(Parts.Modulus) = ModulusBits;
  SetBigNumberSmall(Parts.PublicExponent, PublicExponent);

  { d = (1 + k * phi) / e with k * phi = -1 (mod e): k = -phi^-1 mod e
    (e prime, so the inverse is phi^(e - 2)). }
  SubtractBigNumbers(PrimeLess1, Parts.Prime1, One);
  SubtractBigNumbers(PrimeLess2, Parts.Prime2, One);
  if not MultiplyBigNumbers(Totient, PrimeLess1, PrimeLess2) then
    Exit(False);
  Factor := LongWord(PowerModSmall(SmallRemainder(Totient, PublicExponent), PublicExponent - 2, PublicExponent));
  Factor := (PublicExponent - Factor) mod PublicExponent;
  Parts.PrivateExponent := Totient;
  if not MultiplySmallAdd(Parts.PrivateExponent, Factor, 1) then
    Exit(False);
  if DivideSmall(Parts.PrivateExponent, PublicExponent) <> 0 then
    Exit(False);

  ReduceModulo(Parts.PrivateExponent, PrimeLess1, Parts.Exponent1);
  ReduceModulo(Parts.PrivateExponent, PrimeLess2, Parts.Exponent2);
  { qInv = q^-1 mod p. }
  if not PrepareMontgomeryModulus(Montgomery, Parts.Prime1) then
    Exit(False);
  ReduceModulo(Parts.Prime2, Parts.Prime1, Reduced);
  ToMontgomeryForm(Montgomery, Reduced, Converted);
  MontgomeryInverseForPrime(Montgomery, Converted, Inverse);
  FromMontgomeryForm(Montgomery, Inverse, Parts.Coefficient);
  WipeMemory(@Totient, SizeOf(Totient));
  WipeMemory(@PrimeLess1, SizeOf(PrimeLess1));
  WipeMemory(@PrimeLess2, SizeOf(PrimeLess2));
  WipeMemory(@Montgomery, SizeOf(Montgomery));
  Result := True;
end;

procedure WipeRsaKeyParts(var Parts: TRsaKeyParts);
begin
  WipeMemory(@Parts, SizeOf(Parts));
end;

end.
