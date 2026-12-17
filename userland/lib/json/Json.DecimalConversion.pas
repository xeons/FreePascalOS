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
  Decimal digits to the nearest Double, ties to even, for every input.
  FPC's Val reads into the 80-bit Extended on x86-64 and the value is
  then rounded again to a Double: about one number in ten thousand with
  many digits or a far exponent came out one unit off.

  Digits with a power of ten that are both exact Doubles take one
  correctly rounded multiplication or division (Clinger's fast path).
  The rest is exact on big integers: Digits * 10^Scale is formed for a
  Scale >= 0; for a Scale < 0 a 63-bit quotient of Digits * 2^k by
  10^-Scale is found by long division. The top bits, with a sticky bit
  for anything below them, are rounded to 53 bits (fewer for subnormal
  results), and the Double is built from its bits so that no floating
  point exception can be raised.
}
unit Json.DecimalConversion;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

const
  { Significant digits that matter: halfway points between Doubles have
    at most 767, so any digits past these only tell whether something
    nonzero follows. }
  MostSignificantDigits = 800;

{ The nearest Double to the integer of Count decimal Digits (no leading
  zero; at most MostSignificantDigits) times 10^Scale, Sticky telling
  that nonzero digits followed those given. A Scale far past the range
  of Doubles gives infinity or zero. }
function DecimalDigitsToDouble(Digits: PChar; Count: Integer; Scale: Int64; Sticky: Boolean): Double;

implementation

type
  { Little-endian 32-bit limbs, without high zero limbs. }
  TNatural = array of LongWord;

const
  ExactPowers: array[0..22] of Double = (1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22);
  LargestExactInteger = QWord(1) shl 53;
  { 5^27 is the largest power of five a QWord holds below 2^63. }
  LargestFifthPower = 27;
  { Past these the value is infinite or zero whatever the digits. }
  LargestScale = 310;
  SmallestScale = -(330 + MostSignificantDigits);

procedure Trim(var A: TNatural);
var
  Count: SizeInt;
begin
  Count := Length(A);
  while (Count > 0) and (A[Count - 1] = 0) do
    Dec(Count);
  SetLength(A, Count);
end;

procedure MultiplyAdd(var A: TNatural; Factor, Addend: LongWord);
var
  Index: SizeInt;
  Product: QWord;
  Carry: LongWord;
begin
  Carry := Addend;
  for Index := 0 to High(A) do
  begin
    Product := QWord(A[Index]) * Factor + Carry;
    A[Index] := LongWord(Product);
    Carry := LongWord(Product shr 32);
  end;
  if Carry <> 0 then
  begin
    SetLength(A, Length(A) + 1);
    A[High(A)] := Carry;
  end;
end;

procedure MultiplyByPowerOfTen(var A: TNatural; Power: Integer);
begin
  while Power >= 9 do
  begin
    MultiplyAdd(A, 1000000000, 0);
    Dec(Power, 9);
  end;
  while Power > 0 do
  begin
    MultiplyAdd(A, 10, 0);
    Dec(Power);
  end;
end;

function BitLength(const A: TNatural): Integer;
var
  Top: LongWord;
begin
  if Length(A) = 0 then
    Exit(0);
  Top := A[High(A)];
  Result := High(A) * 32;
  while Top <> 0 do
  begin
    Inc(Result);
    Top := Top shr 1;
  end;
end;

function Bit(const A: TNatural; Position: Integer): Boolean; inline;
begin
  Result := (Position >= 0) and (Position div 32 < Length(A)) and ((A[Position div 32] shr (Position mod 32)) and 1 <> 0);
end;

function ShiftedLeft(const A: TNatural; Count: Integer): TNatural;
var
  Limbs, Bits, Index: Integer;
  Value: QWord;
begin
  Result := nil;
  if Length(A) = 0 then
    Exit;
  Limbs := Count div 32;
  Bits := Count mod 32;
  SetLength(Result, Length(A) + Limbs + 1);
  for Index := 0 to High(Result) do
    Result[Index] := 0;
  for Index := 0 to High(A) do
  begin
    Value := QWord(A[Index]) shl Bits;
    Result[Index + Limbs] := Result[Index + Limbs] or LongWord(Value);
    Result[Index + Limbs + 1] := LongWord(Value shr 32);
  end;
  Trim(Result);
end;

function Compare(const A, B: TNatural): Integer;
var
  Index: SizeInt;
begin
  if Length(A) <> Length(B) then
  begin
    if Length(A) < Length(B) then
      Exit(-1);
    Exit(1);
  end;
  for Index := High(A) downto 0 do
    if A[Index] <> B[Index] then
    begin
      if A[Index] < B[Index] then
        Exit(-1);
      Exit(1);
    end;
  Result := 0;
end;

{ A - B, A >= B. }
procedure Subtract(var A: TNatural; const B: TNatural);
var
  Index: SizeInt;
  Difference: Int64;
  Borrow: Int64;
begin
  Borrow := 0;
  for Index := 0 to High(A) do
  begin
    Difference := Int64(A[Index]) - Borrow;
    if Index <= High(B) then
      Dec(Difference, Int64(B[Index]));
    if Difference < 0 then
    begin
      Inc(Difference, Int64(1) shl 32);
      Borrow := 1;
    end
    else
      Borrow := 0;
    A[Index] := LongWord(Difference);
  end;
  Trim(A);
end;

function DoubleOfBits(Bits: QWord): Double; inline;
begin
  Move(Bits, Result, SizeOf(Result));
end;

{ Mantissa * 2^Exponent (Mantissa's top bit set), Sticky telling that a
  nonzero fraction of its lowest bit follows, rounded to a Double. }
function RoundToDouble(Mantissa: QWord; Exponent: Integer; Sticky: Boolean): Double;
var
  TopExponent, LowestBit, Shift: Integer;
  Kept, Rest: QWord;
  Half: Boolean;
  Biased: Int64;
begin
  TopExponent := Exponent + 63;
  LowestBit := TopExponent - 52;
  if LowestBit < -1074 then
    LowestBit := -1074;
  Shift := LowestBit - Exponent;
  if Shift > 64 then
    Exit(0);
  if Shift = 64 then
  begin
    Kept := 0;
    Half := (Mantissa shr 63) <> 0;
    Rest := Mantissa and (QWord(High(Int64)));
  end
  else
  begin
    Kept := Mantissa shr Shift;
    Half := ((Mantissa shr (Shift - 1)) and 1) <> 0;
    if Shift >= 2 then
      Rest := Mantissa and ((QWord(1) shl (Shift - 1)) - 1)
    else
      Rest := 0;
  end;
  if Half and ((Rest <> 0) or Sticky or Odd(Kept)) then
  begin
    Inc(Kept);
    if Kept = LargestExactInteger then
    begin
      Kept := Kept shr 1;
      Inc(LowestBit);
    end;
  end;
  if Kept = 0 then
    Exit(0);
  if Kept < QWord(1) shl 52 then
    { Subnormal: LowestBit is -1074. }
    Exit(DoubleOfBits(Kept));
  Biased := Int64(LowestBit) + 1075;
  if Biased >= 2047 then
    Exit(DoubleOfBits(QWord($7FF0000000000000)));
  Result := DoubleOfBits((QWord(Biased) shl 52) or (Kept and ((QWord(1) shl 52) - 1)));
end;

{ The top 64 bits of a nonzero A as Mantissa * 2^Exponent, Sticky for
  any bit set below them. }
procedure TopBits(const A: TNatural; out Mantissa: QWord; out Exponent: Integer; out Sticky: Boolean);
var
  Length_, Position, Index: Integer;
begin
  Length_ := BitLength(A);
  Exponent := Length_ - 64;
  Mantissa := 0;
  for Position := Length_ - 1 downto Length_ - 64 do
  begin
    Mantissa := Mantissa shl 1;
    if Bit(A, Position) then
      Mantissa := Mantissa or 1;
  end;
  Sticky := False;
  if Exponent > 0 then
    for Index := 0 to Exponent - 1 do
      if Bit(A, Index) then
      begin
        Sticky := True;
        Break;
      end;
end;

{ Up to 19 digits (Small) times 10^Scale, |Scale| <= 27 so that 5^|Scale|
  fits a QWord: exact on 128 bits, without big integers. 10^Scale is
  5^Scale * 2^Scale; a product of two QWords is formed for Scale >= 0,
  and for Scale < 0 Small (moved to the top of 128 bits) is divided by
  5^-Scale a bit at a time until 64 bits of quotient are known. }
function SmallDecimalToDouble(Small: QWord; Scale: Integer): Double;
var
  Power, High_, Low_, Product, Remainder, Mantissa, Numerator: QWord;
  Index, LeadingZeros, Position, Gathered: Integer;
begin
  Power := 1;
  for Index := 1 to Abs(Scale) do
    Power := Power * 5;
  LeadingZeros := 0;
  while (Small shr 63) = 0 do
  begin
    Small := Small shl 1;
    Inc(LeadingZeros);
  end;
  if Scale >= 0 then
  begin
    { Small * Power on 128 bits, from 32-bit halves. }
    Product := (Small and $FFFFFFFF) * (Power and $FFFFFFFF);
    Low_ := Product and $FFFFFFFF;
    Product := (Product shr 32) + (Small shr 32) * (Power and $FFFFFFFF);
    High_ := Product shr 32;
    Product := (Product and $FFFFFFFF) + (Small and $FFFFFFFF) * (Power shr 32);
    Low_ := Low_ or (Product shl 32);
    High_ := High_ + (Product shr 32) + (Small shr 32) * (Power shr 32);
    Position := 0;
    while (High_ shr 63) = 0 do
    begin
      High_ := (High_ shl 1) or (Low_ shr 63);
      Low_ := Low_ shl 1;
      Inc(Position);
    end;
    Exit(RoundToDouble(High_, 64 - Position - LeadingZeros + Scale, Low_ <> 0));
  end;
  { Numerator Small * 2^64, bit by bit from the top. }
  Remainder := 0;
  Mantissa := 0;
  Gathered := 0;
  Position := 127;
  Numerator := Small;
  while (Gathered < 64) and (Position >= 0) do
  begin
    { Remainder < Power < 2^63: doubling it cannot overflow. }
    Remainder := Remainder shl 1;
    if Position >= 64 then
      Remainder := Remainder or ((Numerator shr (Position - 64)) and 1);
    if Remainder >= Power then
    begin
      Dec(Remainder, Power);
      Mantissa := (Mantissa shl 1) or 1;
      Inc(Gathered);
    end
    else if Gathered > 0 then
    begin
      Mantissa := Mantissa shl 1;
      Inc(Gathered);
    end;
    Dec(Position);
  end;
  { The last bit gathered stands for 2^(Position + 1) of the numerator,
    which is Small * 2^(64 + LeadingZeros) times the value's 5^Scale. }
  Result := RoundToDouble(Mantissa, Position + 1 - 64 - LeadingZeros + Scale, Remainder <> 0);
end;

function DecimalDigitsToDouble(Digits: PChar; Count: Integer; Scale: Int64; Sticky: Boolean): Double;
var
  Value, Divisor, Shifted, Remainder: TNatural;
  Index, Shift, Normalize, Exponent: Integer;
  Small, Mantissa, Quotient: QWord;
  BigSticky: Boolean;
begin
  while (Count > 0) and (Digits[0] = '0') do
  begin
    Inc(Digits);
    Dec(Count);
  end;
  if Count = 0 then
    Exit(0);
  { Digits * 10^Scale lies in [10^(Count-1+Scale), 10^(Count+Scale)). }
  if Count + Scale > LargestScale then
    Exit(DoubleOfBits(QWord($7FF0000000000000)));
  if Count + Scale < -330 then
    Exit(0);
  if Count <= 19 then
  begin
    Small := 0;
    for Index := 0 to Count - 1 do
      Small := Small * 10 + QWord(Ord(Digits[Index]) - Ord('0'));
    if not Sticky and (Small <= LargestExactInteger) and (Abs(Scale) <= High(ExactPowers)) then
    begin
      if Scale >= 0 then
        Exit(Double(Small) * ExactPowers[Scale]);
      Exit(Double(Small) / ExactPowers[-Scale]);
    end;
    if not Sticky and (Abs(Scale) <= LargestFifthPower) then
      Exit(SmallDecimalToDouble(Small, Scale));
  end;
  { Further nonzero digits: one more digit 1, below every one that
    matters, stands for them. }
  Value := nil;
  for Index := 0 to Count - 1 do
  begin
    if Length(Value) = 0 then
    begin
      SetLength(Value, 1);
      Value[0] := 0;
    end;
    MultiplyAdd(Value, 10, Ord(Digits[Index]) - Ord('0'));
  end;
  if Sticky then
  begin
    MultiplyAdd(Value, 10, 1);
    Dec(Scale);
  end;
  Trim(Value);
  if Scale >= 0 then
  begin
    MultiplyByPowerOfTen(Value, Scale);
    TopBits(Value, Mantissa, Exponent, BigSticky);
    Exit(RoundToDouble(Mantissa, Exponent, BigSticky));
  end;
  if Scale < SmallestScale then
    Exit(0);
  SetLength(Divisor, 1);
  Divisor[0] := 1;
  MultiplyByPowerOfTen(Divisor, -Scale);
  { Value * 2^Shift / Divisor in [2^61, 2^63). }
  Shift := 62 + BitLength(Divisor) - BitLength(Value);
  if Shift >= 0 then
    Remainder := ShiftedLeft(Value, Shift)
  else
  begin
    Remainder := Value;
    Divisor := ShiftedLeft(Divisor, -Shift);
  end;
  Quotient := 0;
  for Index := 63 downto 0 do
  begin
    Shifted := ShiftedLeft(Divisor, Index);
    if Compare(Remainder, Shifted) >= 0 then
    begin
      Subtract(Remainder, Shifted);
      Quotient := Quotient or (QWord(1) shl Index);
    end;
  end;
  Normalize := 0;
  while (Quotient shr 63) = 0 do
  begin
    Quotient := Quotient shl 1;
    Inc(Normalize);
  end;
  Result := RoundToDouble(Quotient, -Shift - Normalize, Length(Remainder) > 0);
end;

end.
