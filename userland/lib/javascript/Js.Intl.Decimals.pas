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
  Exact decimal numbers for the number formatters: the "Intl
  mathematical values" of ECMA-402 15.5.16 (a Number's shortest
  round-trip digits, a BigInt's digits, a string's decimal digits exactly
  as written), scaling by powers of ten and the rounding of ToRawFixed
  and ToRawPrecision with every rounding mode and rounding increment.

  A value is 0.Digits x 10^Exponent: Digits has no leading or trailing
  zeros, and is empty for zero.
}
unit Js.Intl.Decimals;

{$mode objfpc}{$H+}

interface

type
  TDecimalKind = (dkFinite, dkNaN, dkInfinity);

  TDecimal = record
    Kind: TDecimalKind;
    Negative: Boolean;
    Digits: string;
    Exponent: Integer;
  end;

  TRoundingMode = (rmCeil, rmFloor, rmExpand, rmTrunc, rmHalfCeil, rmHalfFloor, rmHalfExpand, rmHalfTrunc,
    rmHalfEven);

const
  RoundingModeNames: array[TRoundingMode] of string = ('ceil', 'floor', 'expand', 'trunc', 'halfCeil',
    'halfFloor', 'halfExpand', 'halfTrunc', 'halfEven');

function DecimalFromDouble(Value: Double): TDecimal;
function DecimalFromInteger(Value: Int64): TDecimal;
{ Digits with an optional leading "-" (a BigInt's text). }
function DecimalFromIntegerText(const Text: string): TDecimal;
{ A StringNumericLiteral (white space trimmed; decimal, Infinity, 0x 0o
  0b integers); NaN when it is not one. }
function DecimalFromString(const Text: string): TDecimal;
function DecimalIsZero(const Value: TDecimal): Boolean;
{ floor(log10(|Value|)); 0 for zero. }
function DecimalMagnitude(const Value: TDecimal): Integer;
{ Value x 10^Power. }
function ScaleDecimal(const Value: TDecimal; Power: Integer): TDecimal;
{ The value rounded to a multiple of Increment x 10^Magnitude. }
function RoundDecimal(const Value: TDecimal; Magnitude: Integer; Increment: Integer; Mode: TRoundingMode): TDecimal;
{ The integer digits ("0" for none) and the first Count fraction digits
  (zeros added). }
procedure DecimalText(const Value: TDecimal; FractionCount: Integer; out IntegerDigits, FractionDigits: string);
{ -1, 0 or 1. }
function CompareDecimals(const First, Second: TDecimal): Integer;
function DecimalToDouble(const Value: TDecimal): Double;

implementation

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Conversions;

procedure Normalize(var Value: TDecimal);
var
  Start, Finish: Integer;
begin
  Start := 1;
  while (Start <= Length(Value.Digits)) and (Value.Digits[Start] = '0') do
    Inc(Start);
  Finish := Length(Value.Digits);
  while (Finish >= Start) and (Value.Digits[Finish] = '0') do
    Dec(Finish);
  Value.Exponent := Value.Exponent - (Start - 1);
  Value.Digits := Copy(Value.Digits, Start, Finish - Start + 1);
  if Value.Digits = '' then
    Value.Exponent := 0;
end;

function DecimalFromDouble(Value: Double): TDecimal;
begin
  Result := Default(TDecimal);
  if IsNaNDouble(Value) then
  begin
    Result.Kind := dkNaN;
    Exit;
  end;
  Result.Negative := (Value < 0) or (DoubleBits(Value) = JsNegativeZeroBits);
  if not IsFiniteDouble(Value) then
  begin
    Result.Kind := dkInfinity;
    Exit;
  end;
  if Value = 0 then
    Exit;
  ShortestDigits(Abs(Value), Result.Digits, Result.Exponent);
  Normalize(Result);
end;

function DecimalFromInteger(Value: Int64): TDecimal;
begin
  Result := DecimalFromIntegerText(IntToStr(Value));
end;

function DecimalFromIntegerText(const Text: string): TDecimal;
begin
  Result := Default(TDecimal);
  if (Text <> '') and (Text[1] = '-') then
  begin
    Result.Negative := True;
    Result.Digits := Copy(Text, 2, MaxInt);
  end
  else
    Result.Digits := Text;
  Result.Exponent := Length(Result.Digits);
  Normalize(Result);
end;

{ The digits of a 0x, 0o or 0b integer in decimal. }
function RadixToDecimal(const Text: string; Radix: Integer; out Digits: string): Boolean;
var
  Index, Position, Digit, Carry, Value: Integer;
  Character: Char;
begin
  Digits := '0';
  if Text = '' then
    Exit(False);
  for Index := 1 to Length(Text) do
  begin
    Character := UpCase(Text[Index]);
    case Character of
      '0'..'9': Digit := Ord(Character) - Ord('0');
      'A'..'F': Digit := Ord(Character) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if Digit >= Radix then
      Exit(False);
    Carry := Digit;
    for Position := Length(Digits) downto 1 do
    begin
      Value := (Ord(Digits[Position]) - Ord('0')) * Radix + Carry;
      Digits[Position] := Chr(Ord('0') + Value mod 10);
      Carry := Value div 10;
    end;
    while Carry > 0 do
    begin
      Digits := Chr(Ord('0') + Carry mod 10) + Digits;
      Carry := Carry div 10;
    end;
  end;
  Result := True;
end;

function DecimalFromString(const Text: string): TDecimal;
var
  Body, Mantissa, Digits: string;
  Position, ExponentValue, Code, Point: Integer;
  Negative, ExponentNegative: Boolean;

begin
  Result := Default(TDecimal);
  Result.Kind := dkNaN;
  Body := Trim(Text);
  if Body = '' then
  begin
    Result.Kind := dkFinite;
    Exit;
  end;
  if (Length(Body) > 2) and (Body[1] = '0') and (Body[2] in ['x', 'X', 'o', 'O', 'b', 'B']) then
  begin
    case UpCase(Body[2]) of
      'X': Code := 16;
      'O': Code := 8;
    else
      Code := 2;
    end;
    if not RadixToDecimal(Copy(Body, 3, MaxInt), Code, Digits) then
      Exit;
    Result := DecimalFromIntegerText(Digits);
    Exit;
  end;
  Negative := False;
  Position := 1;
  if Body[1] in ['+', '-'] then
  begin
    Negative := Body[1] = '-';
    Position := 2;
  end;
  Mantissa := Copy(Body, Position, MaxInt);
  if Mantissa = 'Infinity' then
  begin
    Result.Kind := dkInfinity;
    Result.Negative := Negative;
    Exit;
  end;
  ExponentValue := 0;
  Position := Pos('e', LowerCase(Mantissa));
  if Position > 0 then
  begin
    Body := Copy(Mantissa, Position + 1, MaxInt);
    Mantissa := Copy(Mantissa, 1, Position - 1);
    ExponentNegative := False;
    if (Body <> '') and (Body[1] in ['+', '-']) then
    begin
      ExponentNegative := Body[1] = '-';
      Delete(Body, 1, 1);
    end;
    if (Body = '') or (Length(Body) > 9) then
      Exit;
    for Code := 1 to Length(Body) do
      if not (Body[Code] in ['0'..'9']) then
        Exit;
    ExponentValue := StrToInt(Body);
    if ExponentNegative then
      ExponentValue := -ExponentValue;
  end;
  if (Mantissa = '') or (Mantissa = '.') then
    Exit;
  Point := Pos('.', Mantissa);
  if Point > 0 then
    Digits := Copy(Mantissa, 1, Point - 1) + Copy(Mantissa, Point + 1, MaxInt)
  else
  begin
    Digits := Mantissa;
    Point := Length(Mantissa) + 1;
  end;
  for Code := 1 to Length(Digits) do
    if not (Digits[Code] in ['0'..'9']) then
      Exit;
  Result.Kind := dkFinite;
  Result.Negative := Negative;
  Result.Digits := Digits;
  Result.Exponent := Point - 1 + ExponentValue;
  Normalize(Result);
end;

function DecimalIsZero(const Value: TDecimal): Boolean;
begin
  Result := (Value.Kind = dkFinite) and (Value.Digits = '');
end;

function DecimalMagnitude(const Value: TDecimal): Integer;
begin
  if Value.Digits = '' then
    Exit(0);
  Result := Value.Exponent - 1;
end;

function ScaleDecimal(const Value: TDecimal; Power: Integer): TDecimal;
begin
  Result := Value;
  if (Result.Kind = dkFinite) and (Result.Digits <> '') then
    Inc(Result.Exponent, Power);
end;

{ Adds a small number to a string of decimal digits. }
function AddToDigits(const Digits: string; Amount: Integer): string;
var
  Position, Value, Carry: Integer;
begin
  Result := Digits;
  if Result = '' then
    Result := '0';
  Carry := Amount;
  Position := Length(Result);
  while (Carry > 0) and (Position >= 1) do
  begin
    Value := Ord(Result[Position]) - Ord('0') + Carry;
    Result[Position] := Chr(Ord('0') + Value mod 10);
    Carry := Value div 10;
    Dec(Position);
  end;
  while Carry > 0 do
  begin
    Result := Chr(Ord('0') + Carry mod 10) + Result;
    Carry := Carry div 10;
  end;
end;

{ Subtracts a small number no larger than the digits' value. }
function SubtractFromDigits(const Digits: string; Amount: Integer): string;
var
  Position, Value, Borrow: Integer;
begin
  Result := Digits;
  Borrow := Amount;
  Position := Length(Result);
  while (Borrow > 0) and (Position >= 1) do
  begin
    Value := Ord(Result[Position]) - Ord('0') - (Borrow mod 10);
    Borrow := Borrow div 10;
    if Value < 0 then
    begin
      Inc(Value, 10);
      Inc(Borrow);
    end;
    Result[Position] := Chr(Ord('0') + Value);
    Dec(Position);
  end;
end;

function DigitsModulo(const Digits: string; Divisor: Integer): Integer;
var
  Index: Integer;
  Remainder: Int64;
begin
  Remainder := 0;
  for Index := 1 to Length(Digits) do
    Remainder := (Remainder * 10 + Ord(Digits[Index]) - Ord('0')) mod Divisor;
  Result := Remainder;
end;

function RoundDecimal(const Value: TDecimal; Magnitude: Integer; Increment: Integer; Mode: TRoundingMode): TDecimal;
var
  Kept, Remainder, Difference: Integer;
  IntegerPart, Fraction: string;
  Comparison: Integer; { the discarded part against half the increment }
  Exact, Up, Even: Boolean;
  Effective: TRoundingMode;
begin
  Result := Value;
  if (Value.Kind <> dkFinite) or (Value.Digits = '') then
    Exit;
  if Increment < 1 then
    Increment := 1;
  { The value in units of 10^Magnitude: IntegerPart.Fraction. }
  Kept := Value.Exponent - Magnitude;
  if Kept >= Length(Value.Digits) then
  begin
    IntegerPart := Value.Digits + StringOfChar('0', Kept - Length(Value.Digits));
    Fraction := '';
  end
  else if Kept <= 0 then
  begin
    IntegerPart := '0';
    Fraction := StringOfChar('0', -Kept) + Value.Digits;
  end
  else
  begin
    IntegerPart := Copy(Value.Digits, 1, Kept);
    Fraction := Copy(Value.Digits, Kept + 1, MaxInt);
  end;
  Remainder := DigitsModulo(IntegerPart, Increment);
  Exact := (Remainder = 0) and (Fraction = '');
  if Exact then
    Exit;
  IntegerPart := SubtractFromDigits(IntegerPart, Remainder);
  { The discarded part (Remainder + 0.Fraction) against Increment / 2. }
  Difference := Increment - 2 * Remainder;
  if Difference <= 0 then
  begin
    if (Difference = 0) and (Fraction = '') then
      Comparison := 0
    else
      Comparison := 1;
  end
  else if Difference = 1 then
  begin
    if Fraction = '' then
      Comparison := -1
    else if Fraction[1] > '5' then
      Comparison := 1
    else if Fraction[1] < '5' then
      Comparison := -1
    else if Length(Fraction) > 1 then
      Comparison := 1
    else
      Comparison := 0;
  end
  else
    Comparison := -1;
  Effective := Mode;
  case Mode of
    rmCeil: if Value.Negative then Effective := rmTrunc else Effective := rmExpand;
    rmFloor: if Value.Negative then Effective := rmExpand else Effective := rmTrunc;
    rmHalfCeil: if Value.Negative then Effective := rmHalfTrunc else Effective := rmHalfExpand;
    rmHalfFloor: if Value.Negative then Effective := rmHalfExpand else Effective := rmHalfTrunc;
  end;
  case Effective of
    rmExpand: Up := True;
    rmTrunc: Up := False;
    rmHalfExpand: Up := Comparison >= 0;
    rmHalfTrunc: Up := Comparison > 0;
  else
    if Comparison <> 0 then
      Up := Comparison > 0
    else
    begin
      Even := (DigitsModulo(IntegerPart, 2 * Increment) div Increment) = 0;
      Up := not Even;
    end;
  end;
  if Up then
    IntegerPart := AddToDigits(IntegerPart, Increment);
  Result.Digits := IntegerPart;
  Result.Exponent := Length(IntegerPart) + Magnitude;
  Normalize(Result);
end;

procedure DecimalText(const Value: TDecimal; FractionCount: Integer; out IntegerDigits, FractionDigits: string);
var
  Count: Integer;
begin
  if (Value.Digits = '') or (Value.Exponent <= 0) then
  begin
    IntegerDigits := '0';
    if Value.Digits = '' then
      FractionDigits := ''
    else
      FractionDigits := StringOfChar('0', -Value.Exponent) + Value.Digits;
  end
  else if Value.Exponent >= Length(Value.Digits) then
  begin
    IntegerDigits := Value.Digits + StringOfChar('0', Value.Exponent - Length(Value.Digits));
    FractionDigits := '';
  end
  else
  begin
    IntegerDigits := Copy(Value.Digits, 1, Value.Exponent);
    FractionDigits := Copy(Value.Digits, Value.Exponent + 1, MaxInt);
  end;
  Count := Length(FractionDigits);
  if Count < FractionCount then
    FractionDigits := FractionDigits + StringOfChar('0', FractionCount - Count)
  else if Count > FractionCount then
    SetLength(FractionDigits, FractionCount);
end;

function CompareMagnitudes(const First, Second: TDecimal): Integer;
var
  Index: Integer;
  A, B: Char;
begin
  if First.Digits = '' then
  begin
    if Second.Digits = '' then
      Exit(0);
    Exit(-1);
  end;
  if Second.Digits = '' then
    Exit(1);
  if First.Exponent <> Second.Exponent then
  begin
    if First.Exponent > Second.Exponent then
      Exit(1);
    Exit(-1);
  end;
  Index := 1;
  while (Index <= Length(First.Digits)) or (Index <= Length(Second.Digits)) do
  begin
    if Index <= Length(First.Digits) then A := First.Digits[Index] else A := '0';
    if Index <= Length(Second.Digits) then B := Second.Digits[Index] else B := '0';
    if A <> B then
    begin
      if A > B then
        Exit(1);
      Exit(-1);
    end;
    Inc(Index);
  end;
  Result := 0;
end;

function CompareDecimals(const First, Second: TDecimal): Integer;
var
  FirstNegative, SecondNegative: Boolean;
begin
  if First.Kind = dkInfinity then
  begin
    if (Second.Kind = dkInfinity) and (First.Negative = Second.Negative) then
      Exit(0);
    if First.Negative then
      Exit(-1);
    Exit(1);
  end;
  if Second.Kind = dkInfinity then
  begin
    if Second.Negative then
      Exit(1);
    Exit(-1);
  end;
  FirstNegative := First.Negative and (First.Digits <> '');
  SecondNegative := Second.Negative and (Second.Digits <> '');
  if FirstNegative <> SecondNegative then
  begin
    if FirstNegative then
      Exit(-1);
    Exit(1);
  end;
  Result := CompareMagnitudes(First, Second);
  if FirstNegative then
    Result := -Result;
end;

function DecimalToDouble(const Value: TDecimal): Double;
var
  Text: string;
begin
  case Value.Kind of
    dkNaN: Exit(Math.NaN);
    dkInfinity:
      if Value.Negative then
        Exit(Math.NegInfinity)
      else
        Exit(Math.Infinity);
  end;
  if Value.Digits = '' then
    Exit(0);
  Text := '0.' + Value.Digits + 'E' + IntToStr(Value.Exponent);
  Result := StrToFloatDef(Text, 0, DefaultFormatSettings);
  if Value.Negative then
    Result := -Result;
end;

end.
