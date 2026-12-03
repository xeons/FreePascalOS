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
  JSON numbers: integers that fit Int64 or UInt64 are kept exactly; any
  other number is a Double, and the text it was read from is kept with
  it, so that a big integer or a long decimal is written back as it came
  even where a Double cannot hold it (1e400 is +Infinity with its text).

  Doubles are written in the shortest form that reads back as the same
  Double, laid out as JavaScript's Number::toString lays it out (the
  approach is libjavascript's Js.Conversions: the first precision whose
  correctly rounded text reads back), except that -0 stays -0.
}
unit Json.Numbers;

{$mode objfpc}
{$H+}

interface

type
  TJsonNumberKind = (jnkSigned, jnkUnsigned, jnkFloat);

  { Signed holds every integer of Int64; Unsigned only those past
    High(Int64); Float the rest. Text is the number as read, or '' when
    it was made from a value; the writer prefers it. }
  TJsonNumberData = record
    Kind: TJsonNumberKind;
    Signed: Int64;
    Unsigned: QWord;
    Float: Double;
    Text: string;
  end;

{ Whether Text is a number by RFC 8259's grammar (with NaN, Infinity and
  -Infinity when NonFinite). }
function IsJsonNumberText(const Text: string; NonFinite: Boolean = False): Boolean;
{ The number Text says; Text must be one (IsJsonNumberText with
  non-finite numbers), else False. }
function JsonNumberFromText(const Text: string; out Number: TJsonNumberData): Boolean;
function JsonNumberFromInt64(Value: Int64): TJsonNumberData;
function JsonNumberFromUInt64(Value: QWord): TJsonNumberData;
function JsonNumberFromDouble(Value: Double): TJsonNumberData;

{ The text to write: what was read when there is that, else the
  integer, else the shortest Double. NaN and the infinities as NaN,
  Infinity and -Infinity (FormatJsonDouble). }
function JsonNumberText(const Number: TJsonNumberData): string;
{ The shortest text that reads back as Value. }
function FormatJsonDouble(Value: Double): string;

function JsonNumberAsDouble(const Number: TJsonNumberData): Double;
{ The number as an Int64 when it is an integer in range (a Double too,
  when it has no fraction). }
function JsonNumberAsInt64(const Number: TJsonNumberData; out Value: Int64): Boolean;
function JsonNumberAsUInt64(const Number: TJsonNumberData; out Value: QWord): Boolean;
{ Equal values, whatever their kinds (1, 1.0 and 1e0 are equal; NaN
  equals NaN, so that equal documents are equal). }
function JsonNumbersEqual(const A, B: TJsonNumberData): Boolean;
{ Whether the number cannot be written as plain JSON: NaN or an
  infinity without text (1e400 has its text). }
function JsonNumberIsNonFinite(const Number: TJsonNumberData): Boolean;

function IsNaNDouble(Value: Double): Boolean;
function IsInfiniteDouble(Value: Double): Boolean;
function IsNegativeDouble(Value: Double): Boolean;

implementation

uses
  SysUtils;

const
  ExponentMask = QWord($7FF0000000000000);
  FractionMask = QWord($000FFFFFFFFFFFFF);
  SignMask = QWord($8000000000000000);

function DoubleBits(Value: Double): QWord; inline;
begin
  Move(Value, Result, SizeOf(Result));
end;

function BitsDouble(Bits: QWord): Double; inline;
begin
  Move(Bits, Result, SizeOf(Result));
end;

function IsNaNDouble(Value: Double): Boolean;
var
  Bits: QWord;
begin
  Bits := DoubleBits(Value);
  Result := ((Bits and ExponentMask) = ExponentMask) and ((Bits and FractionMask) <> 0);
end;

function IsInfiniteDouble(Value: Double): Boolean;
var
  Bits: QWord;
begin
  Bits := DoubleBits(Value);
  Result := ((Bits and ExponentMask) = ExponentMask) and ((Bits and FractionMask) = 0);
end;

function IsNegativeDouble(Value: Double): Boolean;
begin
  Result := (DoubleBits(Value) and SignMask) <> 0;
end;

function PositiveInfinity: Double;
begin
  Result := BitsDouble(ExponentMask);
end;

function NotANumber: Double;
begin
  Result := BitsDouble(ExponentMask or (QWord(1) shl 51));
end;

function SignedZero(Negative: Boolean): Double;
begin
  if Negative then
    Result := BitsDouble(SignMask)
  else
    Result := 0;
end;

{ Text (decimal digits in Val's syntax) read as a Double. Val reads into
  the widest float there is (x87's 80 bits on x86-64) and a value past
  the largest Double would raise an overflow only once it is stored,
  maybe after the reading returned: so the range is checked in the wide
  form first. Past MaxDouble plus half its spacing (2^1024 - 2^970,
  where rounding to even goes up) is infinity. }
function TextToDouble(const Text: string; out Value: Double): Boolean;
var
  Wide: ValReal;
  Code: Integer;
{$ifdef FPC_HAS_TYPE_EXTENDED}
  Threshold: ValReal;
{$endif}
begin
  Value := 0;
  Wide := 0;
  try
    Val(Text, Wide, Code);
  except
    on EOverflow do
      Exit(False);
    on EUnderflow do
      Exit(True);
  end;
  if Code <> 0 then
    Exit(False);
{$ifdef FPC_HAS_TYPE_EXTENDED}
  Threshold := ValReal(BitsDouble(QWord($7FEFFFFFFFFFFFFF))) + ValReal(BitsDouble(QWord(1993) shl 52));
  if Abs(Wide) >= Threshold then
  begin
    Value := PositiveInfinity;
    if Wide < 0 then
      Value := -Value;
    Exit(True);
  end;
{$endif}
  Value := Wide;
  Result := True;
end;

function IsJsonNumberText(const Text: string; NonFinite: Boolean): Boolean;
var
  Position, Count: Integer;

  function Digits: Integer;
  begin
    Result := 0;
    while (Position <= Count) and (Text[Position] in ['0'..'9']) do
    begin
      Inc(Position);
      Inc(Result);
    end;
  end;

begin
  Count := Length(Text);
  if NonFinite and ((Text = 'NaN') or (Text = 'Infinity') or (Text = '-Infinity')) then
    Exit(True);
  Position := 1;
  if (Position <= Count) and (Text[Position] = '-') then
    Inc(Position);
  if Position > Count then
    Exit(False);
  if Text[Position] = '0' then
    Inc(Position)
  else if Digits = 0 then
    Exit(False);
  if (Position <= Count) and (Text[Position] = '.') then
  begin
    Inc(Position);
    if Digits = 0 then
      Exit(False);
  end;
  if (Position <= Count) and (Text[Position] in ['e', 'E']) then
  begin
    Inc(Position);
    if (Position <= Count) and (Text[Position] in ['+', '-']) then
      Inc(Position);
    if Digits = 0 then
      Exit(False);
  end;
  Result := Position > Count;
end;

{ A JSON number with a fraction or an exponent as a Double. Its value is
  0.d1d2... x 10^Order with d1 its first significant digit: past
  10^310 it is infinite, under 10^-330 zero, whatever the digits. In
  between, Val reads the significant digits (at most 40, more than its
  precision) with Order as the exponent, so that neither thousands of
  digits nor an exponent of a billion reach it. }
function FloatFromText(const Text: string): Double;
const
  MostDigits = 40;
var
  Position, Count, IntegerDigits, LeadingZeros: Integer;
  Negative, SawSignificant, ExponentNegative: Boolean;
  Exponent, Order: Int64;
  Significant: string;
  Value: Double;

  procedure TakeDigit(Digit: Char);
  begin
    if not SawSignificant then
    begin
      if Digit = '0' then
      begin
        Inc(LeadingZeros);
        Exit;
      end;
      SawSignificant := True;
    end;
    if Length(Significant) < MostDigits then
      Significant := Significant + Digit;
  end;

begin
  Count := Length(Text);
  Position := 1;
  Negative := Text[1] = '-';
  if Negative then
    Inc(Position);
  IntegerDigits := 0;
  LeadingZeros := 0;
  SawSignificant := False;
  Significant := '';
  while (Position <= Count) and (Text[Position] in ['0'..'9']) do
  begin
    TakeDigit(Text[Position]);
    Inc(IntegerDigits);
    Inc(Position);
  end;
  if (Position <= Count) and (Text[Position] = '.') then
  begin
    Inc(Position);
    while (Position <= Count) and (Text[Position] in ['0'..'9']) do
    begin
      TakeDigit(Text[Position]);
      Inc(Position);
    end;
  end;
  Exponent := 0;
  if (Position <= Count) and (Text[Position] in ['e', 'E']) then
  begin
    Inc(Position);
    ExponentNegative := False;
    if (Position <= Count) and (Text[Position] in ['+', '-']) then
    begin
      ExponentNegative := Text[Position] = '-';
      Inc(Position);
    end;
    while Position <= Count do
    begin
      { Saturated: past a billion the answer no longer changes. }
      if Exponent < 1000000000 then
        Exponent := Exponent * 10 + (Ord(Text[Position]) - Ord('0'));
      Inc(Position);
    end;
    if ExponentNegative then
      Exponent := -Exponent;
  end;
  if not SawSignificant then
    Exit(SignedZero(Negative));
  Order := Int64(IntegerDigits) - LeadingZeros + Exponent;
  if Order > 310 then
  begin
    if Negative then
      Exit(-PositiveInfinity);
    Exit(PositiveInfinity);
  end;
  if Order < -330 then
    Exit(SignedZero(Negative));
  while (Length(Significant) > 1) and (Significant[Length(Significant)] = '0') do
    SetLength(Significant, Length(Significant) - 1);
  if not TextToDouble('0.' + Significant + 'E' + IntToStr(Order), Value) then
    Value := NotANumber;
  if Negative then
    Value := -Value;
  Result := Value;
end;

function JsonNumberFromText(const Text: string; out Number: TJsonNumberData): Boolean;
var
  Position, Count: Integer;
  Negative, Overflow: Boolean;
  Magnitude: QWord;
  Digit: Integer;
begin
  Number := JsonNumberFromInt64(0);
  Result := False;
  if Text = 'NaN' then
  begin
    Number := JsonNumberFromDouble(NotANumber);
    Number.Text := Text;
    Exit(True);
  end;
  if (Text = 'Infinity') or (Text = '-Infinity') then
  begin
    Number := JsonNumberFromDouble(PositiveInfinity);
    if Text[1] = '-' then
      Number.Float := -Number.Float;
    Number.Text := Text;
    Exit(True);
  end;
  if not IsJsonNumberText(Text) then
    Exit;
  Result := True;
  Count := Length(Text);
  Negative := Text[1] = '-';
  Position := 1;
  if Negative then
    Inc(Position);
  { An integer: digits only, read with an overflow check. -0 is not an
    integer, since an integer has no sign of zero to give back. }
  if (Pos('.', Text) = 0) and (Pos('e', Text) = 0) and (Pos('E', Text) = 0) and (Text <> '-0') then
  begin
    Magnitude := 0;
    Overflow := False;
    while Position <= Count do
    begin
      Digit := Ord(Text[Position]) - Ord('0');
      if Magnitude > (High(QWord) - QWord(Digit)) div 10 then
      begin
        Overflow := True;
        Break;
      end;
      Magnitude := Magnitude * 10 + QWord(Digit);
      Inc(Position);
    end;
    if not Overflow then
    begin
      if not Negative then
      begin
        Number := JsonNumberFromUInt64(Magnitude);
        Exit;
      end;
      if Magnitude <= QWord(High(Int64)) + 1 then
      begin
        if Magnitude = QWord(High(Int64)) + 1 then
          Number := JsonNumberFromInt64(Low(Int64))
        else
          Number := JsonNumberFromInt64(-Int64(Magnitude));
        Exit;
      end;
    end;
  end;
  Number.Kind := jnkFloat;
  Number.Signed := 0;
  Number.Unsigned := 0;
  Number.Float := FloatFromText(Text);
  Number.Text := Text;
end;

function JsonNumberFromInt64(Value: Int64): TJsonNumberData;
begin
  Result.Kind := jnkSigned;
  Result.Signed := Value;
  Result.Unsigned := 0;
  Result.Float := 0;
  Result.Text := '';
end;

function JsonNumberFromUInt64(Value: QWord): TJsonNumberData;
begin
  if Value <= QWord(High(Int64)) then
    Exit(JsonNumberFromInt64(Int64(Value)));
  Result.Kind := jnkUnsigned;
  Result.Signed := 0;
  Result.Unsigned := Value;
  Result.Float := 0;
  Result.Text := '';
end;

function JsonNumberFromDouble(Value: Double): TJsonNumberData;
begin
  Result.Kind := jnkFloat;
  Result.Signed := 0;
  Result.Unsigned := 0;
  Result.Float := Value;
  Result.Text := '';
end;

{ Digits (a decimal mantissa, the point after the first digit) rounded
  half up to Count digits; Exponent goes up by one when 9.99 becomes 10. }
function RoundedDigits(const Digits: string; Count: Integer; var Exponent: Integer): string;
var
  Position: Integer;
begin
  Result := Copy(Digits, 1, Count);
  if (Count >= Length(Digits)) or (Digits[Count + 1] < '5') then
    Exit;
  Position := Count;
  while (Position >= 1) and (Result[Position] = '9') do
  begin
    Result[Position] := '0';
    Dec(Position);
  end;
  if Position >= 1 then
    Result[Position] := Succ(Result[Position])
  else
  begin
    Result := '1' + Copy(Result, 1, Count - 1);
    Inc(Exponent);
  end;
end;

{ Whether d.ddd x 10^Exponent reads back as Value. }
function ReadsBackAs(const Digits: string; Exponent: Integer; Value: Double): Boolean;
var
  Check: Double;
  Text: string;
begin
  Text := Digits[1];
  if Length(Digits) > 1 then
    Text := Text + '.' + Copy(Digits, 2, MaxInt);
  Text := Text + 'E' + IntToStr(Exponent);
  Result := TextToDouble(Text, Check) and (Check = Value);
end;

{ The shortest digits of a positive finite Value and its exponent n
  (Value = 0.digits x 10^n). The runtime gives the 17 significant digits
  that always identify a Double; the first rounding of them that reads
  back is the answer. Up to 15 digits there is no need to try each:
  half a Double's spacing is under a fifth of the spacing of 15-digit
  decimals, so a round trip of k <= 15 digits exists exactly when the
  15-digit rounding reads back, and is that rounding without its
  trailing zeros. Only 16 and 17 digits are left to try. Subnormal
  Doubles have fewer bits, wider spacing, and try every precision. }
procedure ShortestDigits(Value: Double; out Digits: string; out Exponent: Integer);
const
  SmallestNormal = 2.2250738585072014e-308;
var
  Text, AllDigits, Candidate: string;
  Position, ExponentPosition, Code, Precision, CandidateExponent: Integer;
begin
  Str(Value: 26, Text);
  Text := Trim(Text);
  { d.ddddddddddddddddE+xxxx }
  ExponentPosition := Pos('E', Text);
  Val(Copy(Text, ExponentPosition + 1, MaxInt), Exponent, Code);
  if Code <> 0 then
    Exponent := 0;
  AllDigits := '';
  for Position := 1 to ExponentPosition - 1 do
    if Text[Position] in ['0'..'9'] then
      AllDigits := AllDigits + Text[Position];
  if Value >= SmallestNormal then
    Precision := 15
  else
    Precision := 1;
  Digits := AllDigits;
  while Precision <= Length(AllDigits) do
  begin
    CandidateExponent := Exponent;
    Candidate := RoundedDigits(AllDigits, Precision, CandidateExponent);
    if ReadsBackAs(Candidate, CandidateExponent, Value) then
    begin
      Digits := Candidate;
      Exponent := CandidateExponent;
      Break;
    end;
    Inc(Precision);
  end;
  Position := Length(Digits);
  while (Position > 1) and (Digits[Position] = '0') do
    Dec(Position);
  SetLength(Digits, Position);
  Inc(Exponent);
end;

function FormatJsonDouble(Value: Double): string;
var
  Digits: string;
  Exponent, Count: Integer;
begin
  if IsNaNDouble(Value) then
    Exit('NaN');
  if IsInfiniteDouble(Value) then
  begin
    if IsNegativeDouble(Value) then
      Exit('-Infinity');
    Exit('Infinity');
  end;
  if Value = 0 then
  begin
    if IsNegativeDouble(Value) then
      Exit('-0');
    Exit('0');
  end;
  if Value < 0 then
    Exit('-' + FormatJsonDouble(-Value));
  ShortestDigits(Value, Digits, Exponent);
  Count := Length(Digits);
  if (Count <= Exponent) and (Exponent <= 21) then
    Result := Digits + StringOfChar('0', Exponent - Count)
  else if (0 < Exponent) and (Exponent <= 21) then
    Result := Copy(Digits, 1, Exponent) + '.' + Copy(Digits, Exponent + 1, MaxInt)
  else if (-6 < Exponent) and (Exponent <= 0) then
    Result := '0.' + StringOfChar('0', -Exponent) + Digits
  else
  begin
    Result := Digits[1];
    if Count > 1 then
      Result := Result + '.' + Copy(Digits, 2, MaxInt);
    if Exponent - 1 >= 0 then
      Result := Result + 'e+' + IntToStr(Exponent - 1)
    else
      Result := Result + 'e-' + IntToStr(1 - Exponent);
  end;
end;

function JsonNumberText(const Number: TJsonNumberData): string;
begin
  if Number.Text <> '' then
    Exit(Number.Text);
  case Number.Kind of
    jnkSigned: Result := IntToStr(Number.Signed);
    jnkUnsigned: Result := IntToStr(Number.Unsigned);
  else
    Result := FormatJsonDouble(Number.Float);
  end;
end;

{ A QWord past Int64's range as the nearest Double. Free Pascal's own
  conversion rounds twice there (13766396799864290000 comes out a step
  too high); halving with the lost bit kept as a sticky bit leaves one
  correctly rounded signed conversion, then an exact doubling. }
function UInt64ToDouble(Value: QWord): Double;
begin
  if Value <= QWord(High(Int64)) then
    Exit(Int64(Value));
  Result := Int64((Value shr 1) or (Value and 1));
  Result := Result * 2;
end;

function JsonNumberAsDouble(const Number: TJsonNumberData): Double;
begin
  case Number.Kind of
    jnkSigned: Result := Number.Signed;
    jnkUnsigned: Result := UInt64ToDouble(Number.Unsigned);
  else
    Result := Number.Float;
  end;
end;

{ A Double with no fraction inside Int64's range, exactly. }
function IntegralDoubleToInt64(Value: Double; out Integer64: Int64): Boolean;
begin
  Result := False;
  Integer64 := 0;
  if IsNaNDouble(Value) or IsInfiniteDouble(Value) then
    Exit;
  if (Value < -9223372036854775808.0) or (Value >= 9223372036854775808.0) then
    Exit;
  if Frac(Value) <> 0 then
    Exit;
  Integer64 := Trunc(Value);
  Result := True;
end;

function IntegralDoubleToUInt64(Value: Double; out Integer64: QWord): Boolean;
begin
  Result := False;
  Integer64 := 0;
  if IsNaNDouble(Value) or IsInfiniteDouble(Value) then
    Exit;
  if (Value < 0) or (Value >= 18446744073709551616.0) then
    Exit;
  if Frac(Value) <> 0 then
    Exit;
  if Value >= 9223372036854775808.0 then
    Integer64 := QWord(Trunc(Value - 9223372036854775808.0)) + QWord($8000000000000000)
  else
    Integer64 := QWord(Trunc(Value));
  Result := True;
end;

function JsonNumberAsInt64(const Number: TJsonNumberData; out Value: Int64): Boolean;
begin
  Value := 0;
  case Number.Kind of
    jnkSigned:
      begin
        Value := Number.Signed;
        Result := True;
      end;
    jnkUnsigned: Result := False;
  else
    Result := IntegralDoubleToInt64(Number.Float, Value);
  end;
end;

function JsonNumberAsUInt64(const Number: TJsonNumberData; out Value: QWord): Boolean;
begin
  Value := 0;
  case Number.Kind of
    jnkSigned:
      begin
        Result := Number.Signed >= 0;
        if Result then
          Value := QWord(Number.Signed);
      end;
    jnkUnsigned:
      begin
        Value := Number.Unsigned;
        Result := True;
      end;
  else
    Result := IntegralDoubleToUInt64(Number.Float, Value);
  end;
end;

function JsonNumbersEqual(const A, B: TJsonNumberData): Boolean;
var
  Integer64: Int64;
  Unsigned64: QWord;
begin
  if (A.Kind = jnkFloat) and (B.Kind = jnkFloat) then
  begin
    if IsNaNDouble(A.Float) or IsNaNDouble(B.Float) then
      Exit(IsNaNDouble(A.Float) and IsNaNDouble(B.Float));
    Exit(A.Float = B.Float);
  end;
  if A.Kind = jnkFloat then
    Exit(JsonNumbersEqual(B, A));
  { A is an integer. }
  case B.Kind of
    jnkSigned: Result := (A.Kind = jnkSigned) and (A.Signed = B.Signed);
    jnkUnsigned: Result := (A.Kind = jnkUnsigned) and (A.Unsigned = B.Unsigned);
  else
    if A.Kind = jnkSigned then
      Result := IntegralDoubleToInt64(B.Float, Integer64) and (Integer64 = A.Signed)
    else
      Result := IntegralDoubleToUInt64(B.Float, Unsigned64) and (Unsigned64 = A.Unsigned);
  end;
end;

function JsonNumberIsNonFinite(const Number: TJsonNumberData): Boolean;
begin
  Result := (Number.Kind = jnkFloat) and (IsNaNDouble(Number.Float) or IsInfiniteDouble(Number.Float)) and
    not IsJsonNumberText(Number.Text);
end;

end.
