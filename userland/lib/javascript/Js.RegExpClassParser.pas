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
  Regular expressions: character classes and class escapes.

  Without the v flag a class is a union of characters, ranges and class
  escapes (with Annex B's leniency when the u flag is off too). With
  the v flag it is a set expression: nested classes, unions,
  intersections (&&), differences (--), strings (\q and braces) and the
  properties of strings (\p with RGI_Emoji), so it may match strings as
  well as single characters.

  With the i flag a class matches a character when one of its members
  has the same canonical case: the members are closed under case (every
  code point with a member's canonical case added). Without v the
  closure is taken of the whole class before its ^ complements it;
  with v every operand is closed as it is read, so that complements and
  differences work on the case-folded sets as the standard has them.
}
unit Js.RegExpClassParser;

{$mode objfpc}{$H+}

interface

uses
  Js.UnicodeRanges,
  Js.UnicodeProperties,
  Js.RegExpPatternReader;

type
  { What a class (or a class escape) matches: code points and, with the
    v flag, strings of other lengths (empty, or longer). }
  TRxClassContents = record
    Ranges: TUnicodeRanges;
    Strings: TUnicodeStrings;
    { The early-error notion: whether strings might be members (from
      the syntax, not from the members found). }
    MayContainStrings: Boolean;
  end;

  TRxClassParser = class(TRxPatternReader)
  private
    function CaseFoldString(const Text: UnicodeString): UnicodeString;
    function Leaf(const Ranges: TUnicodeRanges): TRxClassContents;
    procedure AddString(var Contents: TRxClassContents; const Text: UnicodeString);
    function ParseClassRanges: TUnicodeRanges;
    procedure ParseClassAtom(var Builder: TUnicodeRangeBuilder; out Single: LongWord; out IsSingle: Boolean);
    function IsReservedDoublePunctuator: Boolean;
    function ParseClassSetCharacter: LongWord;
    function ParseClassStringDisjunction: TRxClassContents;
    function ParseClassSetOperand(out Single: LongWord; out IsSingle: Boolean): TRxClassContents;
    function ParseClassSetExpression: TRxClassContents;
  protected
    { Ranges closed under case when the i flag is in force. }
    function CaseClosed(const Ranges: TUnicodeRanges): TUnicodeRanges;
    { \d \D \w \W \s \S. }
    function CharacterClassEscape(Letter: WideChar): TUnicodeRanges;
    { After \p or \P (u or v flag). }
    function PropertyEscape(Negated: Boolean): TRxClassContents;
    { After [: the class up to and past ], ready to match (closed under
      case with the i flag, complemented for ^). }
    function ParseClass: TRxClassContents;
  end;

{ The number of code points of Text. }
function CodePointLength(const Text: UnicodeString): Integer;

implementation

function CodePointLength(const Text: UnicodeString): Integer;
var
  Index: Integer;
begin
  Result := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Ord(Text[Index]) >= $D800) and (Ord(Text[Index]) <= $DBFF) and (Index < Length(Text)) and
      (Ord(Text[Index + 1]) >= $DC00) and (Ord(Text[Index + 1]) <= $DFFF) then
      Inc(Index);
    Inc(Index);
    Inc(Result);
  end;
end;

{ String sets (sorted, without duplicates) }

function IndexOfString(const Strings: TUnicodeStrings; const Text: UnicodeString): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Strings) do
    if Strings[Index] = Text then
      Exit(Index);
  Result := -1;
end;

function StringUnion(const Left, Right: TUnicodeStrings): TUnicodeStrings;
var
  Index: Integer;
begin
  Result := Copy(Left);
  for Index := 0 to High(Right) do
    if IndexOfString(Result, Right[Index]) < 0 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Right[Index];
    end;
end;

function StringIntersection(const Left, Right: TUnicodeStrings; Keep: Boolean): TUnicodeStrings;
var
  Index, Count: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Left));
  Count := 0;
  for Index := 0 to High(Left) do
    if (IndexOfString(Right, Left[Index]) >= 0) = Keep then
    begin
      Result[Count] := Left[Index];
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

{ TRxClassParser }

function TRxClassParser.CaseClosed(const Ranges: TUnicodeRanges): TUnicodeRanges;
begin
  if FIgnoreCase then
    Result := CaseClosure(Ranges, FUnicode)
  else
    Result := Ranges;
end;

function TRxClassParser.CaseFoldString(const Text: UnicodeString): UnicodeString;
var
  Index: Integer;
  Code: LongWord;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    Code := Ord(Text[Index]);
    if (Code >= $D800) and (Code <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
      (Ord(Text[Index + 1]) <= $DFFF) then
    begin
      Code := $10000 + ((Code - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
      Inc(Index);
    end;
    Inc(Index);
    AppendCodePoint(Result, SimpleCaseFold(Code));
  end;
end;

{ An operand of a v flag class: closed under case with the i flag. }
function TRxClassParser.Leaf(const Ranges: TUnicodeRanges): TRxClassContents;
begin
  Result := Default(TRxClassContents);
  Result.Ranges := CaseClosed(Ranges);
end;

procedure TRxClassParser.AddString(var Contents: TRxClassContents; const Text: UnicodeString);
var
  Folded: UnicodeString;
begin
  if FIgnoreCase then
    Folded := CaseFoldString(Text)
  else
    Folded := Text;
  if IndexOfString(Contents.Strings, Folded) >= 0 then
    Exit;
  SetLength(Contents.Strings, Length(Contents.Strings) + 1);
  Contents.Strings[High(Contents.Strings)] := Folded;
end;

function TRxClassParser.CharacterClassEscape(Letter: WideChar): TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
begin
  Builder := Default(TUnicodeRangeBuilder);
  case Letter of
    'd', 'D':
      Builder.Add(Ord('0'), Ord('9'));
    'w', 'W':
      begin
        Builder.Add(Ord('a'), Ord('z'));
        Builder.Add(Ord('A'), Ord('Z'));
        Builder.Add(Ord('0'), Ord('9'));
        Builder.Add(Ord('_'), Ord('_'));
      end;
    's', 'S':
      begin
        Builder.Add(9, 13);
        Builder.Add(32, 32);
        Builder.Add($A0, $A0);
        Builder.Add($1680, $1680);
        Builder.Add($2000, $200A);
        Builder.Add($2028, $2029);
        Builder.Add($202F, $202F);
        Builder.Add($205F, $205F);
        Builder.Add($3000, $3000);
        Builder.Add($FEFF, $FEFF);
      end;
  end;
  Result := Builder.Finish;
  { WordCharacters: with u or v and i, the characters whose simple case
    folding is a word character (U+017F, U+212A) as well. }
  if FUnicode and FIgnoreCase then
    Result := CaseClosure(Result, True);
  if Letter in ['D', 'W', 'S'] then
    Result := ComplementOfRanges(Result);
end;

function TRxClassParser.PropertyEscape(Negated: Boolean): TRxClassContents;
var
  Text, Name, Value: UnicodeString;
  EqualsAt, Index: Integer;
  Ranges: TUnicodeRanges;
  Strings: TUnicodeStrings;
  Found: Boolean;
begin
  Result := Default(TRxClassContents);
  if not Accept('{') then
    Fail('Invalid property name');
  Text := '';
  while (not AtEnd) and (FPattern[FPosition] <> '}') do
  begin
    Text := Text + FPattern[FPosition];
    Inc(FPosition);
  end;
  if not Accept('}') then
    Fail('Invalid property name');
  EqualsAt := Pos('=', Text);
  Ranges := nil;
  if EqualsAt > 0 then
  begin
    Name := Copy(Text, 1, EqualsAt - 1);
    Value := Copy(Text, EqualsAt + 1, MaxInt);
    if (Name = 'General_Category') or (Name = 'gc') then
      Found := GeneralCategoryRanges(Value, Ranges)
    else if (Name = 'Script') or (Name = 'sc') then
      Found := ScriptRanges(Value, False, Ranges)
    else if (Name = 'Script_Extensions') or (Name = 'scx') then
      Found := ScriptRanges(Value, True, Ranges)
    else
      Found := False;
    if not Found then
      Fail('Invalid property name');
  end
  else if not GeneralCategoryRanges(Text, Ranges) and not BinaryPropertyRanges(Text, Ranges) then
  begin
    { The properties of strings: v flag, and never complemented. }
    if not FUnicodeSets or not StringPropertyContents(Text, Ranges, Strings) then
      Fail('Invalid property name');
    if Negated then
      Fail('Invalid property name: negated property of strings');
    Result := Leaf(Ranges);
    Result.MayContainStrings := True;
    for Index := 0 to High(Strings) do
      AddString(Result, Strings[Index]);
    Exit;
  end;
  { With v and i the set is closed before it is complemented; without
    v the class it ends up in is closed after. }
  if FUnicodeSets then
    Ranges := CaseClosed(Ranges);
  if Negated then
    Ranges := ComplementOfRanges(Ranges);
  Result.Ranges := Ranges;
end;

{ Without v }

procedure TRxClassParser.ParseClassAtom(var Builder: TUnicodeRangeBuilder; out Single: LongWord; out IsSingle: Boolean);
var
  Character: WideChar;
begin
  IsSingle := False;
  Single := 0;
  if FPattern[FPosition] = '\' then
  begin
    Inc(FPosition);
    if AtEnd then
      Fail('\ at end of pattern');
    Character := FPattern[FPosition];
    if Character in ['d', 'D', 'w', 'W', 's', 'S'] then
    begin
      Inc(FPosition);
      Builder.AddRanges(CharacterClassEscape(Character));
      Exit;
    end;
    if (Character in ['p', 'P']) and FUnicode then
    begin
      Inc(FPosition);
      Builder.AddRanges(PropertyEscape(Character = 'P').Ranges);
      Exit;
    end;
    ParseEscapeCode(True, Single);
    IsSingle := True;
    Exit;
  end;
  Single := NextCodePoint;
  IsSingle := True;
end;

function TRxClassParser.ParseClassRanges: TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
  First, Last: LongWord;
  FirstSingle, LastSingle: Boolean;
begin
  Builder := Default(TUnicodeRangeBuilder);
  while True do
  begin
    if AtEnd then
      Fail('Unterminated character class');
    if FPattern[FPosition] = ']' then
    begin
      Inc(FPosition);
      Break;
    end;
    ParseClassAtom(Builder, First, FirstSingle);
    if (Peek = Ord('-')) and (Peek(1) <> Ord(']')) and (Peek(1) <> NoCharacter) then
    begin
      Inc(FPosition);
      ParseClassAtom(Builder, Last, LastSingle);
      if FirstSingle and LastSingle then
      begin
        if Last < First then
          Fail('Range out of order in character class');
        Builder.Add(First, Last);
        Continue;
      end;
      if FUnicode then
        Fail('Invalid character class');
      { Annex B: a class escape at either end makes the dash literal. }
      if FirstSingle then
        Builder.Add(First, First);
      Builder.Add(Ord('-'), Ord('-'));
      if LastSingle then
        Builder.Add(Last, Last);
      Continue;
    end;
    if FirstSingle then
      Builder.Add(First, First);
  end;
  Result := Builder.Finish;
end;

{ With v }

function TRxClassParser.IsReservedDoublePunctuator: Boolean;
const
  Punctuators = '&!#$%*+,.:;<=>?@^`~';
begin
  Result := (Peek < 128) and (Peek(1) = Peek) and (Pos(Chr(Peek), Punctuators) > 0);
end;

function TRxClassParser.ParseClassSetCharacter: LongWord;
const
  ReservedPunctuators = ['&', '-', '!', '#', '%', ',', ':', ';', '<', '=', '>', '@', '`', '~'];
  SyntaxCharacters = ['(', ')', '[', ']', '{', '}', '/', '-', '\', '|'];
var
  Character: WideChar;
begin
  if AtEnd then
    Fail('Unterminated character class');
  Character := FPattern[FPosition];
  if Character = '\' then
  begin
    Inc(FPosition);
    if AtEnd then
      Fail('\ at end of pattern');
    Character := FPattern[FPosition];
    if Character in ReservedPunctuators then
    begin
      Inc(FPosition);
      Exit(Ord(Character));
    end;
    ParseEscapeCode(True, Result);
    Exit;
  end;
  if IsReservedDoublePunctuator or (Character in SyntaxCharacters) then
    Fail('Invalid set operation in character class');
  Result := NextCodePoint;
end;

{ After \q and the opening brace: strings separated by |, up to and past
  the closing brace. }
function TRxClassParser.ParseClassStringDisjunction: TRxClassContents;
var
  Text: UnicodeString;
  Builder: TUnicodeRangeBuilder;

  procedure FinishString;
  var
    Code: LongWord;
  begin
    if CodePointLength(Text) = 1 then
    begin
      Code := Ord(Text[1]);
      if Length(Text) = 2 then
        Code := $10000 + ((Code - $D800) shl 10) + (Ord(Text[2]) - $DC00);
      Builder.Add(Code, Code);
    end
    else
    begin
      AddString(Result, Text);
      Result.MayContainStrings := True;
    end;
    Text := '';
  end;

begin
  Result := Default(TRxClassContents);
  Builder := Default(TUnicodeRangeBuilder);
  Text := '';
  while True do
  begin
    if AtEnd then
      Fail('Unterminated class string disjunction');
    if Accept('}') then
    begin
      FinishString;
      Break;
    end;
    if Accept('|') then
    begin
      FinishString;
      Continue;
    end;
    AppendCodePoint(Text, ParseClassSetCharacter);
  end;
  Result.Ranges := CaseClosed(Builder.Finish);
end;

function TRxClassParser.ParseClassSetOperand(out Single: LongWord; out IsSingle: Boolean): TRxClassContents;
var
  Negated: Boolean;
  Character: WideChar;
begin
  IsSingle := False;
  Single := 0;
  if Accept('[') then
  begin
    Negated := Accept('^');
    Result := ParseClassSetExpression;
    if not Accept(']') then
      Fail('Unterminated character class');
    if Negated then
    begin
      if Result.MayContainStrings then
        Fail('Negated character class may contain strings');
      Result.Ranges := ComplementOfRanges(Result.Ranges);
    end;
    Exit;
  end;
  if (Peek = Ord('\')) and (Peek(1) <> NoCharacter) then
  begin
    Character := WideChar(Peek(1));
    if Character in ['d', 'D', 'w', 'W', 's', 'S'] then
    begin
      Inc(FPosition, 2);
      Exit(Leaf(CharacterClassEscape(Character)));
    end;
    if Character in ['p', 'P'] then
    begin
      Inc(FPosition, 2);
      Exit(PropertyEscape(Character = 'P'));
    end;
    if Character = 'q' then
    begin
      Inc(FPosition, 2);
      if not Accept('{') then
        Fail('Invalid escape');
      Exit(ParseClassStringDisjunction);
    end;
  end;
  Single := ParseClassSetCharacter;
  IsSingle := True;
  Result := Leaf(SingleRange(Single, Single));
end;

{ A ClassSetExpression up to (not past) its ]: a union, or operands
  joined all by && or all by --. }
function TRxClassParser.ParseClassSetExpression: TRxClassContents;
type
  TOperator = (opNone, opIntersection, opDifference);
var
  Operand: TRxClassContents;
  Single, Last: LongWord;
  IsSingle, LastSingle, IsRange: Boolean;
  Operator_: TOperator;

  function AtOperator: TOperator;
  begin
    if (Peek = Ord('&')) and (Peek(1) = Ord('&')) then
      Result := opIntersection
    else if (Peek = Ord('-')) and (Peek(1) = Ord('-')) then
      Result := opDifference
    else
      Result := opNone;
  end;

  { An operand, or a range when one character is followed by - and
    another. }
  function NextOperand(out WasRange: Boolean): TRxClassContents;
  begin
    WasRange := False;
    Result := ParseClassSetOperand(Single, IsSingle);
    if IsSingle and (Peek = Ord('-')) and (Peek(1) <> Ord('-')) then
    begin
      Inc(FPosition);
      Last := ParseClassSetCharacter;
      LastSingle := True;
      if Last < Single then
        Fail('Range out of order in character class');
      Result := Leaf(SingleRange(Single, Last));
      WasRange := True;
    end;
  end;

begin
  Result := Default(TRxClassContents);
  if Peek = Ord(']') then
    Exit;
  Result := NextOperand(IsRange);
  Operator_ := AtOperator;
  if Operator_ <> opNone then
  begin
    if IsRange then
      Fail('Invalid set operation in character class');
    while AtOperator = Operator_ do
    begin
      Inc(FPosition, 2);
      if (Operator_ = opIntersection) and (Peek = Ord('&')) then
        Fail('Invalid set operation in character class');
      Operand := NextOperand(IsRange);
      if IsRange then
        Fail('Invalid set operation in character class');
      if Operator_ = opIntersection then
      begin
        Result.Ranges := IntersectionOfRanges(Result.Ranges, Operand.Ranges);
        Result.Strings := StringIntersection(Result.Strings, Operand.Strings, True);
        Result.MayContainStrings := Result.MayContainStrings and Operand.MayContainStrings;
      end
      else
      begin
        Result.Ranges := DifferenceOfRanges(Result.Ranges, Operand.Ranges);
        Result.Strings := StringIntersection(Result.Strings, Operand.Strings, False);
      end;
    end;
    if Peek <> Ord(']') then
      Fail('Invalid set operation in character class');
    Exit;
  end;
  { A union. }
  while (Peek <> Ord(']')) and (Peek <> NoCharacter) do
  begin
    if AtOperator <> opNone then
      Fail('Invalid set operation in character class');
    Operand := NextOperand(IsRange);
    Result.Ranges := UnionOfRanges(Result.Ranges, Operand.Ranges);
    Result.Strings := StringUnion(Result.Strings, Operand.Strings);
    Result.MayContainStrings := Result.MayContainStrings or Operand.MayContainStrings;
  end;
end;

function TRxClassParser.ParseClass: TRxClassContents;
var
  Negated: Boolean;
begin
  Negated := Accept('^');
  if FUnicodeSets then
  begin
    Result := ParseClassSetExpression;
    if not Accept(']') then
      Fail('Unterminated character class');
    if Negated then
    begin
      if Result.MayContainStrings then
        Fail('Negated character class may contain strings');
      Result.Ranges := ComplementOfRanges(Result.Ranges);
    end;
    Exit;
  end;
  Result := Default(TRxClassContents);
  Result.Ranges := CaseClosed(ParseClassRanges);
  if Negated then
    Result.Ranges := ComplementOfRanges(Result.Ranges);
end;

end.
