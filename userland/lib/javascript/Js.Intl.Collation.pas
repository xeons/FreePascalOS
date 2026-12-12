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
  String comparison for Intl.Collator and localeCompare: a small
  multi-level collation in the manner of the Unicode Collation
  Algorithm (UTS #10), without its full table.

  Texts are compared canonically decomposed (NFD), so canonical
  equivalents are equal. Each character gives collation elements of
  three levels: the primary is the character's group (white space,
  punctuation, symbols, digits, letters, the rest) and its case-folded
  base letter (digit runs by numeric value with numeric collation); the
  secondary is the combining marks that follow it; the tertiary its case.
  The base sensitivity compares primaries only, accent adds the
  secondaries, case the tertiaries, and variant all of them. White space
  and punctuation are skipped when they are ignored. German phone book
  order (and German search) expands a, o and u with umlaut to ae, oe and
  ue; Spanish traditional order keeps ch and ll as letters of their own.
}
unit Js.Intl.Collation;

{$mode objfpc}{$H+}

interface

type
  TCollationOptions = record
    { base, accent, case or variant. }
    Sensitivity: string;
    IgnorePunctuation: Boolean;
    Numeric: Boolean;
    { upper, lower or false. }
    CaseFirst: string;
    { Expand umlauts (German phone book order, German search). }
    ExpandUmlauts: Boolean;
    { ch and ll as letters (Spanish traditional order). }
    TraditionalSpanish: Boolean;
  end;

{ -1, 0 or 1. }
function CompareCollated(const First, Second: UnicodeString; const Options: TCollationOptions): Integer;
procedure DefaultCollationOptions(out Options: TCollationOptions);

implementation

uses
  SysUtils,
  Character,
  Js.Normalization;

type
  TCollationElement = record
    { The group in the high bits, the weight below. }
    Primary: QWord;
    { Digits of a numeric run (without leading zeros), compared by
      length then text. }
    NumberDigits: string;
    Secondary: UnicodeString;
    Tertiary: Integer;
  end;
  TCollationElements = array of TCollationElement;

const
  GroupSpace = 1;
  GroupPunctuation = 2;
  GroupSymbol = 3;
  GroupDigit = 4;
  GroupLetter = 5;
  GroupOther = 6;

procedure DefaultCollationOptions(out Options: TCollationOptions);
begin
  Options := Default(TCollationOptions);
  Options.Sensitivity := 'variant';
  Options.CaseFirst := 'false';
end;

function CodePointAt(const Text: UnicodeString; Index: Integer; out Size: Integer): LongWord;
begin
  Result := Ord(Text[Index]);
  Size := 1;
  if (Result >= $D800) and (Result <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
    (Ord(Text[Index + 1]) <= $DFFF) then
  begin
    Result := $10000 + ((Result - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
    Size := 2;
  end;
end;

function CategoryOf(CodePoint: LongWord): TUnicodeCategory;
begin
  if CodePoint > $FFFF then
    Result := TCharacter.GetUnicodeCategory(UnicodeString(WideChar($D800 + ((CodePoint - $10000) shr 10)) +
      WideChar($DC00 + ((CodePoint - $10000) and $3FF))), 1)
  else
    Result := TCharacter.GetUnicodeCategory(WideChar(CodePoint));
end;

function IsMark(CodePoint: LongWord): Boolean;
begin
  if CombiningClass(CodePoint) > 0 then
    Exit(True);
  Result := CategoryOf(CodePoint) in [TUnicodeCategory.ucNonSpacingMark, TUnicodeCategory.ucEnclosingMark,
    TUnicodeCategory.ucCombiningMark];
end;

function GroupOf(CodePoint: LongWord): Integer;
begin
  case CategoryOf(CodePoint) of
    TUnicodeCategory.ucSpaceSeparator, TUnicodeCategory.ucLineSeparator, TUnicodeCategory.ucParagraphSeparator,
    TUnicodeCategory.ucControl:
      Result := GroupSpace;
    TUnicodeCategory.ucConnectPunctuation, TUnicodeCategory.ucDashPunctuation, TUnicodeCategory.ucClosePunctuation,
    TUnicodeCategory.ucFinalPunctuation, TUnicodeCategory.ucInitialPunctuation, TUnicodeCategory.ucOtherPunctuation,
    TUnicodeCategory.ucOpenPunctuation:
      Result := GroupPunctuation;
    TUnicodeCategory.ucMathSymbol, TUnicodeCategory.ucCurrencySymbol, TUnicodeCategory.ucModifierSymbol,
    TUnicodeCategory.ucOtherSymbol:
      Result := GroupSymbol;
    TUnicodeCategory.ucDecimalNumber, TUnicodeCategory.ucLetterNumber, TUnicodeCategory.ucOtherNumber:
      Result := GroupDigit;
    TUnicodeCategory.ucUppercaseLetter, TUnicodeCategory.ucLowercaseLetter, TUnicodeCategory.ucTitlecaseLetter,
    TUnicodeCategory.ucModifierLetter, TUnicodeCategory.ucOtherLetter:
      Result := GroupLetter;
  else
    Result := GroupOther;
  end;
end;

function LowerCodePoint(CodePoint: LongWord): LongWord;
var
  Text: UnicodeString;
begin
  if CodePoint > $FFFF then
    Exit(CodePoint);
  Text := UnicodeString(WideChar(CodePoint));
  Text := UnicodeString(TCharacter.ToLower(Text));
  if Length(Text) = 1 then
    Result := Ord(Text[1])
  else
    Result := CodePoint;
end;

function IsUpperCodePoint(CodePoint: LongWord): Boolean;
begin
  Result := CategoryOf(CodePoint) in [TUnicodeCategory.ucUppercaseLetter, TUnicodeCategory.ucTitlecaseLetter];
end;

{ The value of a decimal digit (-1 when it is not one). }
function DigitValue(CodePoint: LongWord): Integer;
begin
  if (CodePoint >= Ord('0')) and (CodePoint <= Ord('9')) then
    Exit(CodePoint - Ord('0'));
  if (CategoryOf(CodePoint) = TUnicodeCategory.ucDecimalNumber) and (CodePoint <= $FFFF) then
    Exit(Trunc(TCharacter.GetNumericValue(WideChar(CodePoint))));
  Result := -1;
end;

procedure AddElement(var Elements: TCollationElements; Primary: QWord; Tertiary: Integer);
begin
  SetLength(Elements, Length(Elements) + 1);
  Elements[High(Elements)].Primary := Primary;
  Elements[High(Elements)].NumberDigits := '';
  Elements[High(Elements)].Secondary := '';
  Elements[High(Elements)].Tertiary := Tertiary;
end;

function LetterPrimary(CodePoint: LongWord): QWord;
begin
  Result := (QWord(GroupLetter) shl 32) or LowerCodePoint(CodePoint);
end;

{ The letters that are two letters (or a letter and a mark) in
  collation; False for the rest. }
function ExpandLetter(var Elements: TCollationElements; CodePoint: LongWord; Tertiary: Integer): Boolean;
var
  Lower: LongWord;
begin
  Result := True;
  Lower := LowerCodePoint(CodePoint);
  case Lower of
    $00DF: { sharp s }
      begin
        AddElement(Elements, LetterPrimary(Ord('s')), Tertiary);
        AddElement(Elements, LetterPrimary(Ord('s')), Tertiary);
        Elements[High(Elements)].Secondary := #$FFFE;
      end;
    $00E6: { ae }
      begin
        AddElement(Elements, LetterPrimary(Ord('a')), Tertiary);
        AddElement(Elements, LetterPrimary(Ord('e')), Tertiary);
        Elements[High(Elements)].Secondary := #$FFFE;
      end;
    $0153: { oe }
      begin
        AddElement(Elements, LetterPrimary(Ord('o')), Tertiary);
        AddElement(Elements, LetterPrimary(Ord('e')), Tertiary);
        Elements[High(Elements)].Secondary := #$FFFE;
      end;
    $00F8, $0111, $0142, $0127, $0180, $0268:
      begin
        case Lower of
          $00F8: AddElement(Elements, LetterPrimary(Ord('o')), Tertiary);
          $0111: AddElement(Elements, LetterPrimary(Ord('d')), Tertiary);
          $0142: AddElement(Elements, LetterPrimary(Ord('l')), Tertiary);
          $0127: AddElement(Elements, LetterPrimary(Ord('h')), Tertiary);
          $0180: AddElement(Elements, LetterPrimary(Ord('b')), Tertiary);
        else
          AddElement(Elements, LetterPrimary(Ord('i')), Tertiary);
        end;
        Elements[High(Elements)].Secondary := WideChar($0335);
      end;
    $0131: { dotless i }
      begin
        AddElement(Elements, LetterPrimary(Ord('i')), Tertiary);
        Elements[High(Elements)].Secondary := #$FFFD;
      end;
  else
    Result := False;
  end;
end;

function CollationElements(const Text: UnicodeString; const Options: TCollationOptions): TCollationElements;
var
  Decomposed: UnicodeString;
  Index, Size, NextSize, Group, Tertiary, Value: Integer;
  CodePoint, NextCodePoint, Lower: LongWord;
  Digits: string;
begin
  Result := nil;
  Decomposed := NormalizeText(Text, nfD);
  Index := 1;
  while Index <= Length(Decomposed) do
  begin
    CodePoint := CodePointAt(Decomposed, Index, Size);
    if IsMark(CodePoint) then
    begin
      if Length(Result) > 0 then
      begin
        { German umlauts: a mark on an expanded vowel goes on its e. }
        Result[High(Result)].Secondary := Result[High(Result)].Secondary + WideChar(CodePoint and $FFFF);
      end
      else
        AddElement(Result, 0, 0);
      Inc(Index, Size);
      Continue;
    end;
    Group := GroupOf(CodePoint);
    if Options.IgnorePunctuation and (Group in [GroupSpace, GroupPunctuation]) then
    begin
      Inc(Index, Size);
      { Its marks go with it. }
      while (Index <= Length(Decomposed)) and IsMark(CodePointAt(Decomposed, Index, NextSize)) do
        Inc(Index, NextSize);
      Continue;
    end;
    if IsUpperCodePoint(CodePoint) then
      Tertiary := 1
    else
      Tertiary := 0;
    if Options.CaseFirst = 'upper' then
      Tertiary := 1 - Tertiary;
    Value := DigitValue(CodePoint);
    if Value >= 0 then
    begin
      if Options.Numeric then
      begin
        Digits := '';
        while Index <= Length(Decomposed) do
        begin
          NextCodePoint := CodePointAt(Decomposed, Index, NextSize);
          Value := DigitValue(NextCodePoint);
          if Value < 0 then
            Break;
          if (Digits <> '') or (Value <> 0) then
            Digits := Digits + Chr(Ord('0') + Value);
          Inc(Index, NextSize);
        end;
        AddElement(Result, QWord(GroupDigit) shl 32, 0);
        Result[High(Result)].NumberDigits := Digits;
        Continue;
      end;
      AddElement(Result, (QWord(GroupDigit) shl 32) or LongWord(Value), 0);
      Inc(Index, Size);
      Continue;
    end;
    if Group = GroupLetter then
    begin
      Lower := LowerCodePoint(CodePoint);
      if Options.TraditionalSpanish and ((Lower = Ord('c')) or (Lower = Ord('l'))) and
        (Index + Size <= Length(Decomposed)) then
      begin
        NextCodePoint := LowerCodePoint(CodePointAt(Decomposed, Index + Size, NextSize));
        if ((Lower = Ord('c')) and (NextCodePoint = Ord('h'))) or ((Lower = Ord('l')) and (NextCodePoint = Ord('l')))
          then
        begin
          { After c (or l) and before the next letter. }
          AddElement(Result, LetterPrimary(Lower) or $80000000, Tertiary);
          Inc(Index, Size + NextSize);
          Continue;
        end;
      end;
      if not ExpandLetter(Result, CodePoint, Tertiary) then
      begin
        AddElement(Result, LetterPrimary(CodePoint), Tertiary);
        if Options.ExpandUmlauts and ((Lower = Ord('a')) or (Lower = Ord('o')) or (Lower = Ord('u'))) and
          (Index + Size <= Length(Decomposed)) and (CodePointAt(Decomposed, Index + Size, NextSize) = $0308) then
        begin
          AddElement(Result, LetterPrimary(Ord('e')), Tertiary);
          Result[High(Result)].Secondary := #$0308;
          Inc(Index, Size + NextSize);
          Continue;
        end;
      end;
      Inc(Index, Size);
      Continue;
    end;
    AddElement(Result, (QWord(Group) shl 32) or CodePoint, 0);
    Inc(Index, Size);
  end;
end;

function CompareNumbers(const First, Second: string): Integer;
begin
  if Length(First) <> Length(Second) then
  begin
    if Length(First) < Length(Second) then
      Exit(-1);
    Exit(1);
  end;
  Result := CompareStr(First, Second);
  if Result < 0 then
    Result := -1
  else if Result > 0 then
    Result := 1;
end;

function ComparePrimaries(const First, Second: TCollationElements): Integer;
var
  I, J: Integer;
begin
  I := 0;
  J := 0;
  while True do
  begin
    { Elements of marks alone have no primary. }
    while (I < Length(First)) and (First[I].Primary = 0) do
      Inc(I);
    while (J < Length(Second)) and (Second[J].Primary = 0) do
      Inc(J);
    if (I >= Length(First)) or (J >= Length(Second)) then
      Break;
    if First[I].Primary <> Second[J].Primary then
    begin
      if First[I].Primary < Second[J].Primary then
        Exit(-1);
      Exit(1);
    end;
    if (First[I].Primary shr 32 = GroupDigit) and ((First[I].Primary and $FFFFFFFF) = 0) then
    begin
      Result := CompareNumbers(First[I].NumberDigits, Second[J].NumberDigits);
      if Result <> 0 then
        Exit;
    end;
    Inc(I);
    Inc(J);
  end;
  if I < Length(First) then
    Exit(1);
  if J < Length(Second) then
    Exit(-1);
  Result := 0;
end;

function CompareSecondaries(const First, Second: TCollationElements): Integer;
var
  Index: Integer;
  A, B: UnicodeString;
begin
  for Index := 0 to High(First) do
  begin
    if Index > High(Second) then
      Break;
    A := First[Index].Secondary;
    B := Second[Index].Secondary;
    if A <> B then
    begin
      if A < B then
        Exit(-1);
      Exit(1);
    end;
  end;
  Result := 0;
  if Length(First) <> Length(Second) then
    if Length(First) < Length(Second) then
      Result := -1
    else
      Result := 1;
end;

function CompareTertiaries(const First, Second: TCollationElements): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(First) do
  begin
    if Index > High(Second) then
      Break;
    if First[Index].Tertiary <> Second[Index].Tertiary then
    begin
      if First[Index].Tertiary < Second[Index].Tertiary then
        Exit(-1);
      Exit(1);
    end;
  end;
  Result := 0;
end;

function CompareCollated(const First, Second: UnicodeString; const Options: TCollationOptions): Integer;
var
  A, B: TCollationElements;
begin
  A := CollationElements(First, Options);
  B := CollationElements(Second, Options);
  Result := ComparePrimaries(A, B);
  if (Result <> 0) or (Options.Sensitivity = 'base') then
    Exit;
  if Options.Sensitivity <> 'case' then
  begin
    Result := CompareSecondaries(A, B);
    if (Result <> 0) or (Options.Sensitivity = 'accent') then
      Exit;
  end;
  Result := CompareTertiaries(A, B);
end;

end.
