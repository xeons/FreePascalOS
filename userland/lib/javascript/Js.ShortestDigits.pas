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
  The digits Number::toString writes (ECMA-262 6.1.6.1.20): the fewest
  decimal digits that read back as the double, and of those the ones
  closest to its exact value (the even ones on a tie). Found exactly on
  big integers, as Steele and White's and Burger and Dybvig's free-format
  algorithm does it: the double and the halfway points to its neighbours
  are scaled to integers R, S, M+ and M- (value = R / S), and digits are
  produced until the rest falls within the rounding interval.

  The runtime's own float formatting is not usable here: it rounds a
  given number of digits from an 80-bit approximation, so its 16- or
  17-digit texts can be off by one in the last place.
}
unit Js.ShortestDigits;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

{ Value (finite, positive) = 0.Digits * 10^Exponent, Digits the
  shortest closest round-trip digits (no trailing zeros). }
procedure ExactShortestDigits(Value: Double; out Digits: string; out Exponent: Integer);

implementation

type
  { Little-endian base 2^32 natural numbers. }
  TNatural = array of LongWord;

procedure Trim(var A: TNatural);
var
  Count: Integer;
begin
  Count := Length(A);
  while (Count > 0) and (A[Count - 1] = 0) do
    Dec(Count);
  SetLength(A, Count);
end;

function FromQWord(Value: QWord): TNatural;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := LongWord(Value);
  Result[1] := LongWord(Value shr 32);
  Trim(Result);
end;

procedure MultiplySmall(var A: TNatural; Factor: LongWord);
var
  Index: Integer;
  Carry: QWord;
begin
  Carry := 0;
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

procedure ShiftLeft(var A: TNatural; Count: Integer);
var
  Words, Bits, Index: Integer;
  Old: TNatural;
begin
  if (Count <= 0) or (Length(A) = 0) then
    Exit;
  Words := Count div 32;
  Bits := Count mod 32;
  Old := Copy(A);
  A := nil;
  SetLength(A, Length(Old) + Words + 1);
  for Index := 0 to High(Old) do
  begin
    A[Index + Words] := A[Index + Words] or (Old[Index] shl Bits);
    if Bits > 0 then
      A[Index + Words + 1] := Old[Index] shr (32 - Bits);
  end;
  Trim(A);
end;

procedure MultiplyByPowerOfTen(var A: TNatural; Power: Integer);
begin
  while Power >= 9 do
  begin
    MultiplySmall(A, 1000000000);
    Dec(Power, 9);
  end;
  while Power > 0 do
  begin
    MultiplySmall(A, 10);
    Dec(Power);
  end;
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

function Sum(const A, B: TNatural): TNatural;
var
  Index: Integer;
  Carry: QWord;
begin
  Result := nil;
  if Length(A) > Length(B) then
    SetLength(Result, Length(A) + 1)
  else
    SetLength(Result, Length(B) + 1);
  Carry := 0;
  for Index := 0 to High(Result) do
  begin
    if Index < Length(A) then
      Inc(Carry, A[Index]);
    if Index < Length(B) then
      Inc(Carry, B[Index]);
    Result[Index] := LongWord(Carry);
    Carry := Carry shr 32;
  end;
  Trim(Result);
end;

{ A - B, A >= B. }
procedure Subtract(var A: TNatural; const B: TNatural);
var
  Index: Integer;
  Borrow, Difference: Int64;
begin
  Borrow := 0;
  for Index := 0 to High(A) do
  begin
    Difference := Int64(A[Index]) - Borrow;
    if Index < Length(B) then
      Dec(Difference, B[Index]);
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

{ The digit R div S (below 10), R left as R mod S. }
function TakeDigit(var R: TNatural; const S: TNatural): Integer;
begin
  Result := 0;
  while Compare(R, S) >= 0 do
  begin
    Subtract(R, S);
    Inc(Result);
  end;
end;

procedure ExactShortestDigits(Value: Double; out Digits: string; out Exponent: Integer);
var
  Bits, Mantissa: QWord;
  BinaryExponent, K, Digit, Count: Integer;
  R, S, MPlus, MMinus, Test, Doubled: TNatural;
  Even, Low, High, Unequal: Boolean;
begin
  Bits := PQWord(@Value)^;
  Mantissa := Bits and ((QWord(1) shl 52) - 1);
  BinaryExponent := Integer((Bits shr 52) and $7FF);
  if BinaryExponent = 0 then
    BinaryExponent := -1074
  else
  begin
    Mantissa := Mantissa or (QWord(1) shl 52);
    BinaryExponent := BinaryExponent - 1075;
  end;
  Even := (Mantissa and 1) = 0;
  { The gap below is half as wide when the mantissa is a power of two
    above the smallest exponent. }
  Unequal := (Mantissa = QWord(1) shl 52) and (BinaryExponent > -1074);
  R := FromQWord(Mantissa);
  S := FromQWord(1);
  MPlus := FromQWord(1);
  MMinus := FromQWord(1);
  if BinaryExponent >= 0 then
  begin
    ShiftLeft(R, BinaryExponent + 1);
    ShiftLeft(MPlus, BinaryExponent);
    ShiftLeft(MMinus, BinaryExponent);
    ShiftLeft(S, 1);
  end
  else
  begin
    ShiftLeft(R, 1);
    ShiftLeft(S, 1 - BinaryExponent);
  end;
  if Unequal then
  begin
    ShiftLeft(R, 1);
    ShiftLeft(S, 1);
    ShiftLeft(MPlus, 1);
  end;
  { K: the decimal exponent, estimated from the binary one (never too
    high by more than one), then corrected. }
  K := Trunc((BinaryExponent + 52) * 0.30102999566398114 - 1E-10) + 1;
  if K >= 0 then
    MultiplyByPowerOfTen(S, K)
  else
  begin
    MultiplyByPowerOfTen(R, -K);
    MultiplyByPowerOfTen(MPlus, -K);
    MultiplyByPowerOfTen(MMinus, -K);
  end;
  { R + M+ must be below S (or at it for an odd mantissa): value < 10^K. }
  repeat
    Test := Sum(R, MPlus);
    Digit := Compare(Test, S);
    if (Digit > 0) or (Even and (Digit = 0)) then
    begin
      MultiplySmall(S, 10);
      Inc(K);
    end
    else
      Break;
  until False;
  { And R * 10 + M+ * 10 at least S: the first digit is not zero. }
  repeat
    Test := Sum(R, MPlus);
    MultiplySmall(Test, 10);
    Digit := Compare(Test, S);
    if (Digit < 0) or (not Even and (Digit = 0)) then
    begin
      MultiplySmall(R, 10);
      MultiplySmall(MPlus, 10);
      MultiplySmall(MMinus, 10);
      Dec(K);
    end
    else
      Break;
  until False;
  Exponent := K;
  Digits := '';
  Count := 0;
  repeat
    MultiplySmall(R, 10);
    MultiplySmall(MPlus, 10);
    MultiplySmall(MMinus, 10);
    Trim(R);
    Digit := TakeDigit(R, S);
    if Even then
      Low := Compare(R, MMinus) <= 0
    else
      Low := Compare(R, MMinus) < 0;
    Test := Sum(R, MPlus);
    if Even then
      High := Compare(Test, S) >= 0
    else
      High := Compare(Test, S) > 0;
    if Low and High then
    begin
      { Both digits round-trip: the closer, the even one on a tie. }
      Doubled := Copy(R);
      ShiftLeft(Doubled, 1);
      case Compare(Doubled, S) of
        1: Inc(Digit);
        0: if Odd(Digit) then Inc(Digit);
      end;
    end
    else if High then
      Inc(Digit);
    Digits := Digits + Chr(Ord('0') + Digit);
    Inc(Count);
  until Low or High or (Count >= 17);
  while (Length(Digits) > 1) and (Digits[Length(Digits)] = '0') do
    SetLength(Digits, Length(Digits) - 1);
end;

end.
