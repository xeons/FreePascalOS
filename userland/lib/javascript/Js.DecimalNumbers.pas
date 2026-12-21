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
  Decimal text to the nearest Double, ties to even (ECMA-262
  StringToNumber and numeric literals ask for the correctly rounded
  value; FPC's Val is not, past 15 or so significant digits, and reads
  no more than 255 characters).

  Up to 15 significant digits with a small power of ten are one exact
  multiplication or division. Everything else is done on big integers:
  the value is D * 10^E for the digits D; for E >= 0 the product is
  formed, for E < 0 a 65-bit quotient of D * 2^k by 10^-E is found by
  long division, and the top 64 bits with a sticky bit for whatever lies
  below are rounded to the precision of the result (53 bits, fewer for
  subnormals).
}
unit Js.DecimalNumbers;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

{ Text: digits [. digits] [(e | E) [+ | -] digits], at least one digit
  before the exponent (already checked by the caller). }
function DecimalTextToDouble(const Text: string): Double;

{ The exact decimal expansion of a positive finite double: Value is
  0.Digits * 10^Exponent, Digits without trailing zeros (up to 767 of
  them for the smallest subnormals). }
procedure ExactDecimalDigits(Value: Double; out Digits: string; out Exponent: Integer);
{ Exact digits (as ExactDecimalDigits gives them) rounded half up to
  Count significant digits, zeros added up to Count; a carry out of the
  first digit moves Exponent. Count 0 leaves '1' (Exponent moved) when
  the value rounds up to the next power of ten and '' when it rounds
  to zero; a negative Count rounds to zero. }
procedure RoundDecimalDigits(var Digits: string; var Exponent: Integer; Count: Integer);
{ The shortest digits that read back as a positive finite Value
  (Number::toString's n, k and s: Value is about 0.Digits * 10^Exponent),
  the closest to Value of those, the even one on a tie. }
procedure ShortestDecimalDigits(Value: Double; out Digits: string; out Exponent: Integer);
{ 10^Power as Significand * 2^BinaryExponent, Significand's top bit set,
  rounded to the nearest (the cached powers of Js.ShortestDigits). }
procedure PowerOfTenSignificand(Power: Integer; out Significand: QWord; out BinaryExponent: Integer);

implementation

uses
  SysUtils,
  Js.Values;

type
  TNatural = array of LongWord;

const
  { Significant digits kept: any more become one sticky digit, which is
    enough as halfway points between doubles have at most 767. }
  MaximumDigits = 800;
  SmallPowers: array[0..9] of LongWord = (1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000,
    1000000000);
  ExactPowers: array[0..22] of Double = (1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12,
    1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22);

procedure Trim(var A: TNatural);
var
  Count: Integer;
begin
  Count := Length(A);
  while (Count > 0) and (A[Count - 1] = 0) do
    Dec(Count);
  SetLength(A, Count);
end;

procedure MultiplyAdd(var A: TNatural; Factor, Addend: LongWord);
var
  Index: Integer;
  Carry: QWord;
begin
  Carry := Addend;
  for Index := 0 to High(A) do
  begin
    Carry := QWord(A[Index]) * Factor + Carry;
    A[Index] := LongWord(Carry);
    Carry := Carry shr 32;
  end;
  if Carry <> 0 then
  begin
    SetLength(A, Length(A) + 1);
    A[High(A)] := LongWord(Carry);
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
  Result := High(A) * 32;
  Top := A[High(A)];
  while Top <> 0 do
  begin
    Inc(Result);
    Top := Top shr 1;
  end;
end;

function Bit(const A: TNatural; Position: Integer): Boolean; inline;
begin
  Result := (Position >= 0) and (Position shr 5 <= High(A)) and ((A[Position shr 5] shr (Position and 31)) and 1 <> 0);
end;

function ShiftedLeft(const A: TNatural; Count: Integer): TNatural;
var
  Words, Bits, Index: Integer;
begin
  Words := Count shr 5;
  Bits := Count and 31;
  Result := nil;
  SetLength(Result, Length(A) + Words + 1);
  for Index := 0 to High(Result) do
    Result[Index] := 0;
  for Index := 0 to High(A) do
  begin
    Result[Index + Words] := Result[Index + Words] or (A[Index] shl Bits);
    if Bits <> 0 then
      Result[Index + Words + 1] := A[Index] shr (32 - Bits);
  end;
  Trim(Result);
end;

procedure ShiftRightOne(var A: TNatural);
var
  Index: Integer;
begin
  for Index := 0 to High(A) do
  begin
    A[Index] := A[Index] shr 1;
    if Index < High(A) then
      A[Index] := A[Index] or (A[Index + 1] shl 31);
  end;
  Trim(A);
end;

function Compare(const A, B: TNatural): Integer;
var
  Index: Integer;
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

{ A := A - B, for A >= B. }
procedure Subtract(var A: TNatural; const B: TNatural);
var
  Index: Integer;
  Borrow, Difference: Int64;
begin
  Borrow := 0;
  for Index := 0 to High(A) do
  begin
    Difference := Int64(A[Index]) - Borrow;
    if Index <= High(B) then
      Difference := Difference - B[Index];
    if Difference < 0 then
    begin
      Difference := Difference + $100000000;
      Borrow := 1;
    end
    else
      Borrow := 0;
    A[Index] := LongWord(Difference);
  end;
  Trim(A);
end;

{ Mantissa * 2^Exponent, Mantissa with its top bit set, plus something
  below it when Sticky, rounded to a Double. }
function RoundToDouble(Mantissa: QWord; Exponent: Integer; Sticky: Boolean): Double;
var
  Leading, Precision, Dropped, Biased: Integer;
  Kept, Rest, Half: QWord;
begin
  Leading := Exponent + 63;
  if Leading > 1023 then
    Exit(BitsDouble($7FF0000000000000));
  if Leading >= -1022 then
    Precision := 53
  else
    Precision := 53 - (-1022 - Leading);
  Dropped := 64 - Precision;
  if Dropped > 64 then
    Exit(0);
  if Dropped = 64 then
  begin
    { Below half the smallest subnormal unless above the halfway point. }
    if (Mantissa > QWord($8000000000000000)) or ((Mantissa = QWord($8000000000000000)) and Sticky) then
      Exit(BitsDouble(1));
    Exit(0);
  end;
  Kept := Mantissa shr Dropped;
  Rest := Mantissa and ((QWord(1) shl Dropped) - 1);
  Half := QWord(1) shl (Dropped - 1);
  if (Rest > Half) or ((Rest = Half) and (Sticky or Odd(Kept))) then
    Inc(Kept);
  if Precision < 53 then
    { Subnormal: the bits are the multiple of 2^-1074 (2^52 of them is
      the smallest normal number, which has the same bits). }
    Exit(BitsDouble(Kept));
  Biased := Exponent + Dropped + 52 + 1023;
  if Kept = QWord(1) shl 53 then
  begin
    Kept := Kept shr 1;
    Inc(Biased);
  end;
  if Biased >= 2047 then
    Exit(BitsDouble($7FF0000000000000));
  Result := BitsDouble(QWord(Biased) shl 52 or (Kept and $FFFFFFFFFFFFF));
end;

{ The top 64 bits of A (BitLength > 0) and whether any bit below them
  is set. }
procedure TopBits(const A: TNatural; out Mantissa: QWord; out Exponent: Integer; out Sticky: Boolean);
var
  Length_, Position, Index: Integer;
begin
  Length_ := BitLength(A);
  Mantissa := 0;
  for Position := Length_ - 1 downto Length_ - 64 do
  begin
    Mantissa := Mantissa shl 1;
    if Bit(A, Position) then
      Mantissa := Mantissa or 1;
  end;
  Exponent := Length_ - 64;
  Sticky := False;
  for Index := 0 to Length_ - 65 do
    if Bit(A, Index) then
    begin
      Sticky := True;
      Break;
    end;
end;

{ A divides by Divisor; the remainder is returned. }
function DivideBySmall(var A: TNatural; Divisor: LongWord): LongWord;
var
  Index: Integer;
  Remainder: QWord;
begin
  Remainder := 0;
  for Index := High(A) downto 0 do
  begin
    Remainder := (Remainder shl 32) or A[Index];
    A[Index] := LongWord(Remainder div Divisor);
    Remainder := Remainder mod Divisor;
  end;
  Trim(A);
  Result := LongWord(Remainder);
end;

function NaturalToDecimal(A: TNatural): string;
const
  ChunkDigits = 9;
var
  Chunk: LongWord;
  Position, Index: Integer;
begin
  Trim(A);
  if Length(A) = 0 then
    Exit('0');
  SetLength(Result, Length(A) * 10 + ChunkDigits);
  Position := Length(Result);
  while Length(A) > 0 do
  begin
    Chunk := DivideBySmall(A, SmallPowers[ChunkDigits]);
    for Index := 1 to ChunkDigits do
    begin
      Result[Position] := Chr(Ord('0') + Chunk mod 10);
      Chunk := Chunk div 10;
      Dec(Position);
    end;
  end;
  while Result[Position + 1] = '0' do
    Inc(Position);
  Result := Copy(Result, Position + 1, MaxInt);
end;

procedure ExactDecimalDigits(Value: Double; out Digits: string; out Exponent: Integer);
const
  { The largest power of five in a LongWord: 5^13. }
  FivePowerStep = 13;
  FivePower = 1220703125;
var
  Bits, Mantissa: QWord;
  BinaryExponent, Field, Count, Power: Integer;
  Natural: TNatural;
  Text: string;
begin
  Bits := DoubleBits(Value) and QWord($7FFFFFFFFFFFFFFF);
  Field := Integer(Bits shr 52);
  Mantissa := Bits and QWord($000FFFFFFFFFFFFF);
  if Field = 0 then
    BinaryExponent := -1074
  else
  begin
    Mantissa := Mantissa or QWord($0010000000000000);
    BinaryExponent := Field - 1075;
  end;
  while (Mantissa and 1) = 0 do
  begin
    Mantissa := Mantissa shr 1;
    Inc(BinaryExponent);
  end;
  SetLength(Natural, 2);
  Natural[0] := LongWord(Mantissa);
  Natural[1] := LongWord(Mantissa shr 32);
  Trim(Natural);
  Exponent := 0;
  if BinaryExponent >= 0 then
    Natural := ShiftedLeft(Natural, BinaryExponent)
  else
  begin
    { m / 2^k = m * 5^k / 10^k }
    Power := -BinaryExponent;
    while Power >= FivePowerStep do
    begin
      MultiplyAdd(Natural, FivePower, 0);
      Dec(Power, FivePowerStep);
    end;
    while Power > 0 do
    begin
      MultiplyAdd(Natural, 5, 0);
      Dec(Power);
    end;
    Exponent := BinaryExponent;
  end;
  Text := NaturalToDecimal(Natural);
  Exponent := Exponent + Length(Text);
  Count := Length(Text);
  while (Count > 1) and (Text[Count] = '0') do
    Dec(Count);
  Digits := Copy(Text, 1, Count);
end;

{ Digits cut to Count (at least 1, less than their length), one added
  in the last place when Up. }
function CutDigits(const Digits: string; var Exponent: Integer; Count: Integer; Up: Boolean): string;
var
  Index: Integer;
begin
  Result := Copy(Digits, 1, Count);
  if not Up then
    Exit;
  Index := Count;
  while (Index >= 1) and (Result[Index] = '9') do
  begin
    Result[Index] := '0';
    Dec(Index);
  end;
  if Index >= 1 then
    Result[Index] := Succ(Result[Index])
  else
  begin
    Result := '1' + Copy(Result, 1, Count - 1);
    Inc(Exponent);
  end;
end;

procedure RoundDecimalDigits(var Digits: string; var Exponent: Integer; Count: Integer);
begin
  if Length(Digits) <= Count then
  begin
    Digits := Digits + StringOfChar('0', Count - Length(Digits));
    Exit;
  end;
  if Count < 0 then
  begin
    Digits := '';
    Exit;
  end;
  if Count = 0 then
  begin
    if Digits[1] >= '5' then
    begin
      Digits := '1';
      Inc(Exponent);
    end
    else
      Digits := '';
    Exit;
  end;
  Digits := CutDigits(Digits, Exponent, Count, Digits[Count + 1] >= '5');
end;

procedure PowerOfTenSignificand(Power: Integer; out Significand: QWord; out BinaryExponent: Integer);
var
  Value, Divisor, Shifted: TNatural;
  Bits, Position, StepBit: Integer;
  Quotient: QWord;
  RoundUp: Boolean;
begin
  SetLength(Value, 1);
  Value[0] := 1;
  if Power >= 0 then
  begin
    MultiplyByPowerOfTen(Value, Power);
    Bits := BitLength(Value);
    Significand := 0;
    for Position := Bits - 1 downto Bits - 64 do
      Significand := (Significand shl 1) or QWord(Ord(Bit(Value, Position)));
    BinaryExponent := Bits - 64;
    RoundUp := Bit(Value, Bits - 65);
  end
  else
  begin
    { 2^(b + 64) / 10^-Power, for 10^-Power of b bits, lies in
      (2^64, 2^65): its 65 bits are the significand and the round bit. }
    SetLength(Divisor, 1);
    Divisor[0] := 1;
    MultiplyByPowerOfTen(Divisor, -Power);
    Bits := BitLength(Divisor);
    Value := ShiftedLeft(Value, Bits + 64);
    Shifted := ShiftedLeft(Divisor, 64);
    Quotient := 0;
    RoundUp := False;
    for StepBit := 64 downto 0 do
    begin
      if Compare(Value, Shifted) >= 0 then
      begin
        Subtract(Value, Shifted);
        if StepBit = 0 then
          RoundUp := True
        else
          Quotient := Quotient or (QWord(1) shl (StepBit - 1));
      end;
      ShiftRightOne(Shifted);
    end;
    Significand := Quotient;
    BinaryExponent := -(Bits + 64) + 1;
  end;
  if RoundUp then
  begin
    Inc(Significand);
    if Significand = 0 then
    begin
      Significand := QWord(1) shl 63;
      Inc(BinaryExponent);
    end;
  end;
end;

function ReadsBackAs(const Digits: string; Exponent: Integer; Value: Double): Boolean;
begin
  Result := DecimalTextToDouble(Digits + 'e' + IntToStr(Exponent - Length(Digits))) = Value;
end;

procedure ShortestDecimalDigits(Value: Double; out Digits: string; out Exponent: Integer);
const
  SmallestNormal = 2.2250738585072014e-308;
var
  Exact, Nearest, Other: string;
  ExactExponent, NearestExponent, OtherExponent, Count: Integer;
  Up, Tie: Boolean;
begin
  ExactDecimalDigits(Value, Exact, ExactExponent);
  { Up to 15 digits a round trip exists exactly when the 15-digit
    rounding reads back (half a double's spacing is under a fifth of
    the spacing of 15-digit decimals), and is that rounding; subnormals
    have wider spacing and try every count. }
  if Value >= SmallestNormal then
    Count := 15
  else
    Count := 1;
  while Count < Length(Exact) do
  begin
    Tie := (Length(Exact) = Count + 1) and (Exact[Count + 1] = '5');
    Up := Exact[Count + 1] >= '5';
    if Tie then
      Up := Odd(Ord(Exact[Count]));
    NearestExponent := ExactExponent;
    Nearest := CutDigits(Exact, NearestExponent, Count, Up);
    if ReadsBackAs(Nearest, NearestExponent, Value) then
    begin
      Digits := Nearest;
      Exponent := NearestExponent;
      Break;
    end;
    OtherExponent := ExactExponent;
    Other := CutDigits(Exact, OtherExponent, Count, not Up);
    if ReadsBackAs(Other, OtherExponent, Value) then
    begin
      Digits := Other;
      Exponent := OtherExponent;
      Break;
    end;
    Inc(Count);
  end;
  if Count >= Length(Exact) then
  begin
    Digits := Exact;
    Exponent := ExactExponent;
  end;
  Count := Length(Digits);
  while (Count > 1) and (Digits[Count] = '0') do
    Dec(Count);
  SetLength(Digits, Count);
end;

function DecimalTextToDouble(const Text: string): Double;
var
  Digits: string;
  Position, Exponent10, Significant, Index, Shift, StepBit: Integer;
  ExponentValue: Int64;
  NegativeExponent, Sticky: Boolean;
  Value, Divisor, Shifted: TNatural;
  Mantissa, QuotientLow, QuotientHigh: QWord;
  Exponent2: Integer;
  Small: QWord;
begin
  { Significant digits and the power of ten of the last one. }
  Digits := '';
  Exponent10 := 0;
  Position := 1;
  while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
  begin
    if (Digits <> '') or (Text[Position] <> '0') then
      Digits := Digits + Text[Position];
    Inc(Position);
  end;
  if (Position <= Length(Text)) and (Text[Position] = '.') then
  begin
    Inc(Position);
    while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
    begin
      if (Digits <> '') or (Text[Position] <> '0') then
        Digits := Digits + Text[Position];
      Dec(Exponent10);
      Inc(Position);
    end;
  end;
  ExponentValue := 0;
  if (Position <= Length(Text)) and (Text[Position] in ['e', 'E']) then
  begin
    Inc(Position);
    NegativeExponent := (Position <= Length(Text)) and (Text[Position] = '-');
    if (Position <= Length(Text)) and (Text[Position] in ['+', '-']) then
      Inc(Position);
    while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
    begin
      if ExponentValue < 100000000 then
        ExponentValue := ExponentValue * 10 + Ord(Text[Position]) - Ord('0');
      Inc(Position);
    end;
    if NegativeExponent then
      ExponentValue := -ExponentValue;
  end;
  if Digits = '' then
    Exit(0);
  { Trailing zeros only scale. }
  Index := Length(Digits);
  while Digits[Index] = '0' do
    Dec(Index);
  ExponentValue := ExponentValue + Exponent10 + (Length(Digits) - Index);
  SetLength(Digits, Index);
  { The value lies in [10^(Significant-1), 10^Significant). }
  if ExponentValue + Length(Digits) > 310 then
    Exit(BitsDouble($7FF0000000000000));
  if ExponentValue + Length(Digits) < -330 then
    Exit(0);
  Exponent10 := ExponentValue;
  if Length(Digits) <= 15 then
  begin
    Small := 0;
    for Index := 1 to Length(Digits) do
      Small := Small * 10 + QWord(Ord(Digits[Index]) - Ord('0'));
    if (Exponent10 >= 0) and (Exponent10 <= 22) then
      Exit(Double(Small) * ExactPowers[Exponent10]);
    if (Exponent10 < 0) and (Exponent10 >= -22) then
      Exit(Double(Small) / ExactPowers[-Exponent10]);
  end;
  if Length(Digits) > MaximumDigits then
  begin
    Sticky := False;
    for Index := MaximumDigits to Length(Digits) do
      if Digits[Index] <> '0' then
        Sticky := True;
    Exponent10 := Exponent10 + (Length(Digits) - (MaximumDigits - 1));
    SetLength(Digits, MaximumDigits - 1);
    if Sticky then
    begin
      Digits := Digits + '1';
      Dec(Exponent10);
    end;
  end;
  Significant := Length(Digits);
  Value := nil;
  Index := 1;
  while Index <= Significant do
  begin
    Small := 0;
    Shift := 0;
    while (Index <= Significant) and (Shift < 9) do
    begin
      Small := Small * 10 + QWord(Ord(Digits[Index]) - Ord('0'));
      Inc(Index);
      Inc(Shift);
    end;
    MultiplyAdd(Value, SmallPowers[Shift], LongWord(Small));
  end;
  Trim(Value);
  if Exponent10 >= 0 then
  begin
    MultiplyByPowerOfTen(Value, Exponent10);
    TopBits(Value, Mantissa, Exponent2, Sticky);
    Exit(RoundToDouble(Mantissa, Exponent2, Sticky));
  end;
  SetLength(Divisor, 1);
  Divisor[0] := 1;
  MultiplyByPowerOfTen(Divisor, -Exponent10);
  { Value * 2^Shift / Divisor lies in (2^63, 2^65). }
  Shift := 64 + BitLength(Divisor) - BitLength(Value);
  if Shift >= 0 then
    Value := ShiftedLeft(Value, Shift)
  else
    Divisor := ShiftedLeft(Divisor, -Shift);
  QuotientLow := 0;
  QuotientHigh := 0;
  Shifted := ShiftedLeft(Divisor, 64);
  for StepBit := 64 downto 0 do
  begin
    if Compare(Value, Shifted) >= 0 then
    begin
      Subtract(Value, Shifted);
      if StepBit = 64 then
        QuotientHigh := 1
      else
        QuotientLow := QuotientLow or (QWord(1) shl StepBit);
    end;
    ShiftRightOne(Shifted);
  end;
  Sticky := Length(Value) > 0;
  Exponent2 := -Shift;
  if QuotientHigh <> 0 then
  begin
    Sticky := Sticky or Odd(QuotientLow);
    QuotientLow := (QuotientLow shr 1) or QWord($8000000000000000);
    Inc(Exponent2);
  end;
  Result := RoundToDouble(QuotientLow, Exponent2, Sticky);
end;

end.
