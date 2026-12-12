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
  CLDR plural rules (UTS #35 part 3, "Language Plural Rules"): the rules
  of Js.IntlData.Plurals are read as they are asked for and evaluated on
  the operands of a formatted number (n, i, v, w, f, t, e, c), and the
  plural ranges pick the category of a range.
}
unit Js.Intl.PluralRules;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TPluralOperands = record
    { The absolute value, its integer digits, the counts of visible
      fraction digits with and without trailing zeros, the fraction
      digits as integers with and without them, the compact exponent. }
    N: Double;
    I: Int64;
    V, W: Integer;
    F, T: Int64;
    E: Integer;
  end;

{ The operands of a number written as its digits (no sign, ".", no
  grouping) and the compact exponent. }
function PluralOperandsOf(const IntegerDigits, FractionDigits: string; Exponent: Integer): TPluralOperands;
{ The category ("zero", "one", "two", "few", "many", "other") of a
  number in a locale. }
function PluralCategory(const Locale: string; Ordinal: Boolean; const Operands: TPluralOperands): string;
{ The categories a locale's rules use, in the order zero, one, two,
  few, many, other. }
function PluralCategories(const Locale: string; Ordinal: Boolean): TStringArray;
{ The category of a range from the categories of its ends. }
function PluralRangeCategory(const Locale, StartCategory, EndCategory: string): string;

implementation

uses
  Js.Intl.Tables,
  Js.IntlData.Plurals;

const
  CategoryOrder: array[0..5] of string = ('zero', 'one', 'two', 'few', 'many', 'other');

function PluralOperandsOf(const IntegerDigits, FractionDigits: string; Exponent: Integer): TPluralOperands;
var
  Trimmed, Whole, Fraction: string;
  Count: Integer;
begin
  Result := Default(TPluralOperands);
  Whole := IntegerDigits;
  Fraction := FractionDigits;
  { The operands are those of the whole value: 1.2c3 is 1200 with e 3. }
  for Count := 1 to Exponent do
  begin
    if Fraction <> '' then
    begin
      Whole := Whole + Fraction[1];
      Delete(Fraction, 1, 1);
    end
    else
      Whole := Whole + '0';
  end;
  while (Length(Whole) > 1) and (Whole[1] = '0') do
    Delete(Whole, 1, 1);
  if Whole = '' then
    Whole := '0';
  if Length(Whole) > 18 then
    Result.I := StrToInt64Def(Copy(Whole, Length(Whole) - 17, 18), 0)
  else
    Result.I := StrToInt64Def(Whole, 0);
  Result.V := Length(Fraction);
  Count := Length(Fraction);
  while (Count > 0) and (Fraction[Count] = '0') do
    Dec(Count);
  Trimmed := Copy(Fraction, 1, Count);
  Result.W := Length(Trimmed);
  Result.F := StrToInt64Def(Copy(Fraction, 1, 18), 0);
  Result.T := StrToInt64Def(Copy(Trimmed, 1, 18), 0);
  if Fraction = '' then
    Result.N := StrToFloatDef(Whole, 0, DefaultFormatSettings)
  else
    Result.N := StrToFloatDef(Whole + '.' + Fraction, 0, DefaultFormatSettings);
  Result.E := Exponent;
end;

function RuleText(const Locale: string; Kind: Char): string;
var
  Candidate: string;
  Split: Integer;
begin
  Candidate := Locale;
  while Candidate <> '' do
  begin
    if FindTableValue(PluralRuleData, Kind + ':' + Candidate, Result) then
      Exit;
    Split := LastDelimiter('-', Candidate);
    if Split = 0 then
      Break;
    Candidate := Copy(Candidate, 1, Split - 1);
  end;
  if not FindTableValue(PluralRuleData, Kind + ':root', Result) then
    Result := 'other:';
end;

{ The rule evaluator: a condition read token by token. }
type
  TRuleReader = record
    Text: string;
    Position: Integer;
    Operands: TPluralOperands;
  end;

procedure SkipSpaces(var Reader: TRuleReader);
begin
  while (Reader.Position <= Length(Reader.Text)) and (Reader.Text[Reader.Position] = ' ') do
    Inc(Reader.Position);
end;

function NextWord(var Reader: TRuleReader): string;
var
  Start: Integer;
begin
  SkipSpaces(Reader);
  Start := Reader.Position;
  if (Reader.Position <= Length(Reader.Text)) and (Reader.Text[Reader.Position] in ['=', '%', ',']) then
  begin
    Inc(Reader.Position);
    Exit(Reader.Text[Start]);
  end;
  if (Reader.Position < Length(Reader.Text)) and (Reader.Text[Reader.Position] = '!') then
  begin
    Inc(Reader.Position, 2);
    Exit('!=');
  end;
  while (Reader.Position <= Length(Reader.Text)) and (Reader.Text[Reader.Position] in ['a'..'z', '0'..'9', '.']) do
  begin
    { "2..5" stays one word; "." alone cannot start one. }
    Inc(Reader.Position);
  end;
  Result := Copy(Reader.Text, Start, Reader.Position - Start);
end;

function PeekWord(var Reader: TRuleReader): string;
var
  Saved: Integer;
begin
  Saved := Reader.Position;
  Result := NextWord(Reader);
  Reader.Position := Saved;
end;

function OperandValue(const Operands: TPluralOperands; const Name: string): Double;
begin
  case Name of
    'n': Result := Operands.N;
    'i': Result := Operands.I;
    'v': Result := Operands.V;
    'w': Result := Operands.W;
    'f': Result := Operands.F;
    't': Result := Operands.T;
    'e', 'c': Result := Operands.E;
  else
    Result := 0;
  end;
end;

function FloatModulo(Value, Divisor: Double): Double;
begin
  Result := Value - Int(Value / Divisor) * Divisor;
end;

{ A relation: expr (= | != | in | not in | is | is not | within) ranges. }
function EvaluateRelation(var Reader: TRuleReader): Boolean;
var
  Operand, Operator_, Word_, Low_, High_: string;
  Value, Lowest, Highest: Double;
  Negated, Within, Matched: Boolean;
  Split: Integer;
begin
  Operand := NextWord(Reader);
  Value := OperandValue(Reader.Operands, Operand);
  if (PeekWord(Reader) = '%') or (PeekWord(Reader) = 'mod') then
  begin
    NextWord(Reader);
    Value := FloatModulo(Value, StrToFloatDef(NextWord(Reader), 1, DefaultFormatSettings));
  end;
  Operator_ := NextWord(Reader);
  Negated := False;
  Within := False;
  if Operator_ = 'not' then
  begin
    Negated := True;
    Operator_ := NextWord(Reader);
  end;
  if Operator_ = 'is' then
  begin
    if PeekWord(Reader) = 'not' then
    begin
      NextWord(Reader);
      Negated := not Negated;
    end;
  end
  else if Operator_ = '!=' then
    Negated := not Negated
  else if Operator_ = 'within' then
    Within := True;
  Matched := False;
  while True do
  begin
    Word_ := NextWord(Reader);
    Split := Pos('..', Word_);
    if Split > 0 then
    begin
      Low_ := Copy(Word_, 1, Split - 1);
      High_ := Copy(Word_, Split + 2, MaxInt);
    end
    else
    begin
      Low_ := Word_;
      High_ := Word_;
    end;
    Lowest := StrToFloatDef(Low_, 0, DefaultFormatSettings);
    Highest := StrToFloatDef(High_, 0, DefaultFormatSettings);
    if (Value >= Lowest) and (Value <= Highest) and (Within or (Frac(Value) = 0)) then
      Matched := True;
    if PeekWord(Reader) <> ',' then
      Break;
    NextWord(Reader);
  end;
  Result := Matched <> Negated;
end;

{ A condition: relations joined by "and", those by "or". }
function EvaluateCondition(var Reader: TRuleReader): Boolean;
var
  AndValue, Relation: Boolean;
  Word_: string;
begin
  Result := False;
  AndValue := True;
  while True do
  begin
    SkipSpaces(Reader);
    if Reader.Position > Length(Reader.Text) then
      Break;
    Relation := EvaluateRelation(Reader);
    AndValue := AndValue and Relation;
    Word_ := PeekWord(Reader);
    if Word_ = 'and' then
    begin
      NextWord(Reader);
      Continue;
    end;
    if Word_ = 'or' then
    begin
      NextWord(Reader);
      Result := Result or AndValue;
      AndValue := True;
      Continue;
    end;
    Break;
  end;
  Result := Result or AndValue;
end;

function ConditionHolds(const Condition: string; const Operands: TPluralOperands): Boolean;
var
  Reader: TRuleReader;
begin
  if Trim(Condition) = '' then
    Exit(True);
  Reader.Text := Condition;
  Reader.Position := 1;
  Reader.Operands := Operands;
  Result := EvaluateCondition(Reader);
end;

function PluralCategory(const Locale: string; Ordinal: Boolean; const Operands: TPluralOperands): string;
var
  Rules: TStringArray;
  Index, Split: Integer;
  Kind: Char;
begin
  if Ordinal then
    Kind := 'o'
  else
    Kind := 'c';
  Rules := RuleText(Locale, Kind).Split([';']);
  for Index := 0 to High(Rules) do
  begin
    Split := Pos(':', Rules[Index]);
    if Split = 0 then
      Continue;
    if Copy(Rules[Index], 1, Split - 1) = 'other' then
      Continue;
    if ConditionHolds(Copy(Rules[Index], Split + 1, MaxInt), Operands) then
      Exit(Copy(Rules[Index], 1, Split - 1));
  end;
  Result := 'other';
end;

function PluralCategories(const Locale: string; Ordinal: Boolean): TStringArray;
var
  Rules: TStringArray;
  Index, Order, Split: Integer;
  Kind: Char;
begin
  if Ordinal then
    Kind := 'o'
  else
    Kind := 'c';
  Rules := RuleText(Locale, Kind).Split([';']);
  Result := nil;
  for Order := 0 to High(CategoryOrder) do
    for Index := 0 to High(Rules) do
    begin
      Split := Pos(':', Rules[Index]);
      if (Split > 0) and (Copy(Rules[Index], 1, Split - 1) = CategoryOrder[Order]) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := CategoryOrder[Order];
        Break;
      end;
    end;
end;

function PluralRangeCategory(const Locale, StartCategory, EndCategory: string): string;
var
  Text, Candidate: string;
  Ranges: TStringArray;
  Index, Split: Integer;
begin
  Result := EndCategory;
  Candidate := Locale;
  Text := '';
  while Candidate <> '' do
  begin
    if FindTableValue(PluralRuleData, 'r:' + Candidate, Text) then
      Break;
    Split := LastDelimiter('-', Candidate);
    if Split = 0 then
      Exit;
    Candidate := Copy(Candidate, 1, Split - 1);
  end;
  Ranges := Text.Split([';']);
  for Index := 0 to High(Ranges) do
  begin
    Split := Pos(':', Ranges[Index]);
    if (Split > 0) and (Copy(Ranges[Index], 1, Split - 1) = StartCategory + '+' + EndCategory) then
      Exit(Copy(Ranges[Index], Split + 1, MaxInt));
  end;
end;

end.
