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
  The shortest digits of a double by Grisu3 (Florian Loitsch, "Printing
  Floating-Point Numbers Quickly and Accurately with Integers", 2010),
  as double-conversion (BSD) does it: the value and its rounding
  interval are scaled by a cached power of ten into 64-bit fixed point,
  digits are produced until they fall inside the interval, and the last
  is moved towards the value. Grisu3 knows when its imprecision could
  give a wrong answer (about 0.5 % of doubles) and refuses; the caller
  then takes the exact way (Js.DecimalNumbers.ShortestDecimalDigits).
}
unit Js.ShortestDigits;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

{ The shortest digits that read back as a positive finite Value, the
  closest of them (Value is about 0.Digits * 10^Exponent); False when
  Grisu3 cannot be sure of them. }
function TryShortestDigits(Value: Double; out Digits: string; out Exponent: Integer): Boolean;

implementation

uses
  Math,
  Js.Values,
  Js.DecimalNumbers;

type
  { F * 2^E }
  TDiyFp = record
    F: QWord;
    E: Integer;
  end;

  TCachedPower = record
    Significand: QWord;
    BinaryExponent: Integer;
    DecimalExponent: Integer;
  end;

  TCachedPowers = class
  public
    Items: array of TCachedPower;
  end;

const
  { The cached powers are 10^-348, 10^-340, ... 10^340. }
  FirstCachedPower = -348;
  CachedPowerStep = 8;
  CachedPowerCount = 87;
  { The scaled value's binary exponent is kept in this range. }
  MinimalTargetExponent = -60;
  MaximalTargetExponent = -32;
  Log10Of2 = 0.30102999566398114;
  SmallPowersOfTen: array[0..10] of LongWord = (0, 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000,
    100000000, 1000000000);
  HiddenBit = QWord($0010000000000000);
  SignificandMask = QWord($000FFFFFFFFFFFFF);
  DenormalExponent = -1074;

var
  Powers: TCachedPowers;

function GetPowers: TCachedPowers;
var
  Made: TCachedPowers;
  Index: Integer;
begin
  Result := Powers;
  if Result <> nil then
    Exit;
  Made := TCachedPowers.Create;
  SetLength(Made.Items, CachedPowerCount);
  for Index := 0 to CachedPowerCount - 1 do
  begin
    Made.Items[Index].DecimalExponent := FirstCachedPower + Index * CachedPowerStep;
    PowerOfTenSignificand(Made.Items[Index].DecimalExponent, Made.Items[Index].Significand,
      Made.Items[Index].BinaryExponent);
  end;
  Result := TCachedPowers(InterlockedCompareExchange(Pointer(Powers), Pointer(Made), nil));
  if Result = nil then
    Result := Made
  else
    Made.Free;
end;

function DiyFp(F: QWord; E: Integer): TDiyFp; inline;
begin
  Result.F := F;
  Result.E := E;
end;

{ The upper 64 bits of the product, rounded. }
function Multiply(const X, Y: TDiyFp): TDiyFp;
const
  Mask32 = QWord($FFFFFFFF);
var
  A, B, C, D, AC, BC, AD, BD, Middle: QWord;
begin
  A := X.F shr 32;
  B := X.F and Mask32;
  C := Y.F shr 32;
  D := Y.F and Mask32;
  AC := A * C;
  BC := B * C;
  AD := A * D;
  BD := B * D;
  Middle := (BD shr 32) + (AD and Mask32) + (BC and Mask32) + (QWord(1) shl 31);
  Result.F := AC + (AD shr 32) + (BC shr 32) + (Middle shr 32);
  Result.E := X.E + Y.E + 64;
end;

function Normalize(Value: TDiyFp): TDiyFp;
begin
  Result := Value;
  while (Result.F and QWord($FFC0000000000000)) = 0 do
  begin
    Result.F := Result.F shl 10;
    Dec(Result.E, 10);
  end;
  while (Result.F and QWord($8000000000000000)) = 0 do
  begin
    Result.F := Result.F shl 1;
    Dec(Result.E);
  end;
end;

{ The cached power 10^DecimalExponent that brings a value of binary
  exponent ValueExponent into the target range. }
procedure CachedPowerFor(ValueExponent: Integer; out Power: TDiyFp; out DecimalExponent: Integer);
var
  Lowest, K, Index: Integer;
  Cached: TCachedPower;
begin
  Lowest := MinimalTargetExponent - (ValueExponent + 64);
  K := Ceil((Lowest + 64 - 1) * Log10Of2);
  Index := (-FirstCachedPower + K - 1) div CachedPowerStep + 1;
  Cached := GetPowers.Items[Index];
  Power := DiyFp(Cached.Significand, Cached.BinaryExponent);
  DecimalExponent := Cached.DecimalExponent;
end;

{ The largest power of ten not above Number (of NumberBits bits), and
  its count of digits. }
procedure BiggestPowerOfTen(Number: LongWord; NumberBits: Integer; out Power: LongWord; out DigitCount: Integer);
begin
  DigitCount := ((NumberBits + 1) * 1233) shr 12 + 1;
  if Number < SmallPowersOfTen[DigitCount] then
    Dec(DigitCount);
  Power := SmallPowersOfTen[DigitCount];
end;

{ Moves the last digit towards the value while the digits stay in the
  safe interval and come closer; False when the closest cannot be told
  for sure. Distances are in units of the scaled values. }
function RoundWeed(var Digits: string; DistanceTooHighToValue, UnsafeInterval, Rest, TenKappa,
  UnitSize: QWord): Boolean;
var
  SmallDistance, BigDistance: QWord;
  Last: Integer;
begin
  SmallDistance := DistanceTooHighToValue - UnitSize;
  BigDistance := DistanceTooHighToValue + UnitSize;
  Last := Length(Digits);
  while (Rest < SmallDistance) and (UnsafeInterval - Rest >= TenKappa) and
    ((Rest + TenKappa < SmallDistance) or (SmallDistance - Rest >= Rest + TenKappa - SmallDistance)) do
  begin
    Digits[Last] := Pred(Digits[Last]);
    Inc(Rest, TenKappa);
  end;
  if (Rest < BigDistance) and (UnsafeInterval - Rest >= TenKappa) and
    ((Rest + TenKappa < BigDistance) or (BigDistance - Rest > Rest + TenKappa - BigDistance)) then
    Exit(False);
  Result := (2 * UnitSize <= Rest) and (Rest <= UnsafeInterval - 4 * UnitSize);
end;

{ The digits of the scaled value between Low and High (all three of
  one exponent); Kappa is the power of ten of the last digit. }
function GenerateDigits(Low, Value, High: TDiyFp; out Digits: string; out Kappa: Integer): Boolean;
var
  UnitSize, UnsafeInterval, Fractionals, Rest, OneF: QWord;
  TooLow, TooHigh: TDiyFp;
  Integrals, Divisor: LongWord;
  Shift, Digit: Integer;
begin
  Digits := '';
  UnitSize := 1;
  TooLow := DiyFp(Low.F - UnitSize, Low.E);
  TooHigh := DiyFp(High.F + UnitSize, High.E);
  UnsafeInterval := TooHigh.F - TooLow.F;
  Shift := -Value.E;
  OneF := QWord(1) shl Shift;
  Integrals := LongWord(TooHigh.F shr Shift);
  Fractionals := TooHigh.F and (OneF - 1);
  BiggestPowerOfTen(Integrals, 64 - Shift, Divisor, Kappa);
  while Kappa > 0 do
  begin
    Digit := Integrals div Divisor;
    Digits := Digits + Chr(Ord('0') + Digit);
    Integrals := Integrals mod Divisor;
    Dec(Kappa);
    Rest := (QWord(Integrals) shl Shift) + Fractionals;
    if Rest < UnsafeInterval then
      Exit(RoundWeed(Digits, TooHigh.F - Value.F, UnsafeInterval, Rest, QWord(Divisor) shl Shift, UnitSize));
    Divisor := Divisor div 10;
  end;
  while True do
  begin
    Fractionals := Fractionals * 10;
    UnitSize := UnitSize * 10;
    UnsafeInterval := UnsafeInterval * 10;
    Digit := Integer(Fractionals shr Shift);
    Digits := Digits + Chr(Ord('0') + Digit);
    Fractionals := Fractionals and (OneF - 1);
    Dec(Kappa);
    if Fractionals < UnsafeInterval then
      Exit(RoundWeed(Digits, (TooHigh.F - Value.F) * UnitSize, UnsafeInterval, Fractionals, OneF, UnitSize));
  end;
end;

function TryShortestDigits(Value: Double; out Digits: string; out Exponent: Integer): Boolean;
var
  Bits, Significand: QWord;
  BiasedExponent, BinaryExponent, Kappa, DecimalExponent, Count: Integer;
  Scaled, Plus, Minus, Power: TDiyFp;
begin
  Bits := DoubleBits(Value);
  BiasedExponent := Integer((Bits shr 52) and $7FF);
  Significand := Bits and SignificandMask;
  if BiasedExponent = 0 then
    BinaryExponent := DenormalExponent
  else
  begin
    Significand := Significand or HiddenBit;
    BinaryExponent := BiasedExponent - 1075;
  end;
  Scaled := Normalize(DiyFp(Significand, BinaryExponent));
  { The rounding interval's ends, halfway to the neighbours; the lower
    neighbour of a power of two is half as far. }
  Plus := Normalize(DiyFp((Significand shl 1) + 1, BinaryExponent - 1));
  if ((Bits and SignificandMask) = 0) and (BinaryExponent <> DenormalExponent) then
    Minus := DiyFp((Significand shl 2) - 1, BinaryExponent - 2)
  else
    Minus := DiyFp((Significand shl 1) - 1, BinaryExponent - 1);
  Minus.F := Minus.F shl (Minus.E - Plus.E);
  Minus.E := Plus.E;
  CachedPowerFor(Scaled.E, Power, DecimalExponent);
  Result := GenerateDigits(Multiply(Minus, Power), Multiply(Scaled, Power), Multiply(Plus, Power), Digits, Kappa);
  if not Result then
    Exit;
  Count := Length(Digits);
  while (Count > 1) and (Digits[Count] = '0') do
  begin
    Dec(Count);
    Inc(Kappa);
  end;
  SetLength(Digits, Count);
  { Digits * 10^(Kappa - DecimalExponent) }
  Exponent := Kappa - DecimalExponent + Count;
end;

finalization
  Powers.Free;
end.
