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
  The number formatter shared by NumberFormat, PluralRules,
  RelativeTimeFormat, DurationFormat and toLocaleString (ECMA-402 15.5):
  rounding (FormatNumericToString), the notations (standard, scientific,
  engineering, compact), the CLDR number patterns of the locale with its
  symbols, grouping and digits, the currency and unit styles, and
  ranges (PartitionNumberRangePattern).

  A formatted number is kept in layers, as ranges need them: the core
  (sign-less digits), the inner affixes (exponent, compact suffix), the
  middle ones (the pattern's: sign, currency, percent sign) and the
  outer ones (the unit or currency name pattern).
}
unit Js.Intl.NumberFormatting;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Js.Intl.Decimals,
  Js.Intl.Objects;

type
  TRoundingType = (rtFractionDigits, rtSignificantDigits, rtMorePrecision, rtLessPrecision);

  TNumberDigitOptions = record
    MinimumIntegerDigits: Integer;
    MinimumFractionDigits, MaximumFractionDigits: Integer;
    MinimumSignificantDigits, MaximumSignificantDigits: Integer;
    RoundingType: TRoundingType;
    { auto, morePrecision or lessPrecision. }
    ComputedRoundingPriority: string;
    RoundingIncrement: Integer;
    RoundingMode: TRoundingMode;
    { auto or stripIfInteger. }
    TrailingZeroDisplay: string;
  end;

  TNumberFormatSettings = record
    DataLocale: string;
    NumberingSystem: string;
    { decimal, percent, currency or unit. }
    Style: string;
    Currency, CurrencyDisplay, CurrencySign: string;
    UnitName, UnitDisplay: string;
    { standard, scientific, engineering or compact; short or long. }
    Notation, CompactDisplay: string;
    { always, auto, min2 or false. }
    UseGrouping: string;
    { auto, never, always, exceptZero or negative. }
    SignDisplay: string;
    Digits: TNumberDigitOptions;
  end;

  { FormatNumericToString's result. }
  TRawNumber = record
    Rounded: TDecimal;
    IntegerDigits: string;
    FractionDigits: string;
  end;

  TFormattedNumber = record
    OuterPrefix, MiddlePrefix, InnerPrefix, Core, InnerSuffix, MiddleSuffix, OuterSuffix: TIntlParts;
    { The rounded value (with the scaling of percent and compact undone
      not: as shown) and its plural operands' digits. }
    Raw: TRawNumber;
    Exponent: Integer;
  end;

{ Defaults: what a NumberFormat with no options has. }
procedure DefaultDigitOptions(out Digits: TNumberDigitOptions; MinimumFractionDefault, MaximumFractionDefault: Integer);
procedure DefaultNumberSettings(out Settings: TNumberFormatSettings; const DataLocale: string);
{ FormatNumericToString (no sign; Rounded keeps it). }
function FormatNumericToString(const Digits: TNumberDigitOptions; const Value: TDecimal): TRawNumber;
function FormatNumber(const Settings: TNumberFormatSettings; const Value: TDecimal): TFormattedNumber;
function FormattedNumberParts(const Formatted: TFormattedNumber): TIntlParts;
function FormatNumberToParts(const Settings: TNumberFormatSettings; const Value: TDecimal): TIntlParts;
function FormatNumberToText(const Settings: TNumberFormatSettings; const Value: TDecimal): string;
function FormatNumberRangeToParts(const Settings: TNumberFormatSettings; const First, Second: TDecimal): TIntlParts;
{ The plural category of a formatted number. }
function FormattedPluralCategory(const Settings: TNumberFormatSettings; const Formatted: TFormattedNumber): string;
{ The digits of a numbering system ("0123456789" for latn). }
function NumberingSystemDigits(const Name: string): string;
{ Digits 0-9 of Text written in the numbering system. }
function TransliterateDigits(const Text, NumberingSystem: string): string;
{ The fraction digits of a currency (ISO 4217 minor unit). }
function CurrencyDigits(const Currency: string): Integer;
{ A number symbol of the locale for the numbering system (n.dec...). }
function NumberSymbol(const DataLocale, NumberingSystem, Name: string): string;

implementation

uses
  Character,
  Js.Intl.Tables,
  Js.Intl.LocaleData,
  Js.Intl.PluralRules,
  Js.IntlData.Values;

procedure DefaultDigitOptions(out Digits: TNumberDigitOptions; MinimumFractionDefault, MaximumFractionDefault: Integer);
begin
  Digits.MinimumIntegerDigits := 1;
  Digits.MinimumFractionDigits := MinimumFractionDefault;
  Digits.MaximumFractionDigits := MaximumFractionDefault;
  Digits.MinimumSignificantDigits := 1;
  Digits.MaximumSignificantDigits := 21;
  Digits.RoundingType := rtFractionDigits;
  Digits.ComputedRoundingPriority := 'auto';
  Digits.RoundingIncrement := 1;
  Digits.RoundingMode := rmHalfExpand;
  Digits.TrailingZeroDisplay := 'auto';
end;

procedure DefaultNumberSettings(out Settings: TNumberFormatSettings; const DataLocale: string);
begin
  Settings := Default(TNumberFormatSettings);
  Settings.DataLocale := DataLocale;
  Settings.NumberingSystem := 'latn';
  Settings.Style := 'decimal';
  Settings.CurrencyDisplay := 'symbol';
  Settings.CurrencySign := 'standard';
  Settings.UnitDisplay := 'short';
  Settings.Notation := 'standard';
  Settings.CompactDisplay := 'short';
  Settings.UseGrouping := 'auto';
  Settings.SignDisplay := 'auto';
  DefaultDigitOptions(Settings.Digits, 0, 3);
end;

function CurrencyDigits(const Currency: string): Integer;
var
  Value: string;
begin
  if FindTableValue(Js.IntlData.Values.CurrencyDigits, Currency, Value) then
    Result := StrToIntDef(Value, 2)
  else
    Result := 2;
end;

function NumberingSystemDigits(const Name: string): string;
begin
  if (Name = 'latn') or not FindTableValue(NumberingSystems, Name, Result) then
    Result := '0123456789';
end;

{ The code points of a UTF-8 text. }
function SplitCodePoints(const Text: string): TStringArray;
var
  Index, Size: Integer;
begin
  Result := nil;
  Index := 1;
  while Index <= Length(Text) do
  begin
    case Ord(Text[Index]) of
      $00..$7F: Size := 1;
      $C0..$DF: Size := 2;
      $E0..$EF: Size := 3;
    else
      Size := 4;
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Copy(Text, Index, Size);
    Inc(Index, Size);
  end;
end;

function TransliterateDigits(const Text, NumberingSystem: string): string;
var
  Digits: TStringArray;
  Index: Integer;
begin
  if (NumberingSystem = '') or (NumberingSystem = 'latn') then
    Exit(Text);
  Digits := SplitCodePoints(NumberingSystemDigits(NumberingSystem));
  if Length(Digits) <> 10 then
    Exit(Text);
  Result := '';
  for Index := 1 to Length(Text) do
    if Text[Index] in ['0'..'9'] then
      Result := Result + Digits[Ord(Text[Index]) - Ord('0')]
    else
      Result := Result + Text[Index];
end;

function NumberSymbol(const DataLocale, NumberingSystem, Name: string): string;
begin
  if (NumberingSystem <> 'latn') and FindLocaleText(DataLocale, 'n.' + NumberingSystem + '.' + Name, Result) then
    Exit;
  Result := LocaleText(DataLocale, 'n.' + Name);
end;

{ Rounding }

function ToRawFixed(const Value: TDecimal; MinimumFraction, MaximumFraction, Increment: Integer;
  Mode: TRoundingMode; out RoundingMagnitude: Integer): TRawNumber;
var
  Count: Integer;
begin
  RoundingMagnitude := -MaximumFraction;
  Result.Rounded := RoundDecimal(Value, -MaximumFraction, Increment, Mode);
  DecimalText(Result.Rounded, MaximumFraction, Result.IntegerDigits, Result.FractionDigits);
  Count := Length(Result.FractionDigits);
  while (Count > MinimumFraction) and (Result.FractionDigits[Count] = '0') do
    Dec(Count);
  SetLength(Result.FractionDigits, Count);
end;

function ToRawPrecision(const Value: TDecimal; MinimumPrecision, MaximumPrecision: Integer; Mode: TRoundingMode;
  out RoundingMagnitude: Integer): TRawNumber;
var
  Magnitude, Count, FractionCount, Significant: Integer;
begin
  Magnitude := DecimalMagnitude(Value);
  RoundingMagnitude := Magnitude - MaximumPrecision + 1;
  Result.Rounded := RoundDecimal(Value, RoundingMagnitude, 1, Mode);
  if Result.Rounded.Digits <> '' then
    Magnitude := DecimalMagnitude(Result.Rounded);
  FractionCount := MaximumPrecision - 1 - Magnitude;
  if FractionCount < 0 then
    FractionCount := 0;
  DecimalText(Result.Rounded, FractionCount, Result.IntegerDigits, Result.FractionDigits);
  { Trailing zeros go down to the minimum precision. }
  Count := Length(Result.FractionDigits);
  if Result.Rounded.Digits = '' then
    Significant := 1 + Count
  else if Magnitude >= 0 then
    Significant := Magnitude + 1 + Count
  else
    Significant := Count - (-Magnitude - 1);
  while (Count > 0) and (Result.FractionDigits[Count] = '0') and (Significant > MinimumPrecision) do
  begin
    Dec(Count);
    Dec(Significant);
  end;
  SetLength(Result.FractionDigits, Count);
end;

function FormatNumericToString(const Digits: TNumberDigitOptions; const Value: TDecimal): TRawNumber;
var
  Fixed, Precise: TRawNumber;
  FixedMagnitude, PreciseMagnitude: Integer;
  Absolute: TDecimal;
begin
  Absolute := Value;
  case Digits.RoundingType of
    rtSignificantDigits:
      Result := ToRawPrecision(Absolute, Digits.MinimumSignificantDigits, Digits.MaximumSignificantDigits,
        Digits.RoundingMode, PreciseMagnitude);
    rtFractionDigits:
      Result := ToRawFixed(Absolute, Digits.MinimumFractionDigits, Digits.MaximumFractionDigits,
        Digits.RoundingIncrement, Digits.RoundingMode, FixedMagnitude);
  else
    Precise := ToRawPrecision(Absolute, Digits.MinimumSignificantDigits, Digits.MaximumSignificantDigits,
      Digits.RoundingMode, PreciseMagnitude);
    Fixed := ToRawFixed(Absolute, Digits.MinimumFractionDigits, Digits.MaximumFractionDigits,
      Digits.RoundingIncrement, Digits.RoundingMode, FixedMagnitude);
    if Digits.RoundingType = rtMorePrecision then
    begin
      if PreciseMagnitude <= FixedMagnitude then
        Result := Precise
      else
        Result := Fixed;
    end
    else if PreciseMagnitude <= FixedMagnitude then
      Result := Fixed
    else
      Result := Precise;
  end;
  if (Digits.TrailingZeroDisplay = 'stripIfInteger') and (StringReplace(Result.FractionDigits, '0', '',
    [rfReplaceAll]) = '') then
    Result.FractionDigits := '';
  while Length(Result.IntegerDigits) < Digits.MinimumIntegerDigits do
    Result.IntegerDigits := '0' + Result.IntegerDigits;
end;

{ Patterns }

type
  { A CLDR number pattern: the affixes of the positive and negative
    subpatterns and the grouping sizes. }
  TNumberPattern = record
    PositivePrefix, PositiveSuffix, NegativePrefix, NegativeSuffix: string;
    HasNegative: Boolean;
    PrimaryGroup, SecondaryGroup: Integer;
  end;

function SplitSubpatterns(const Pattern: string; out Positive, Negative: string): Boolean;
var
  Index: Integer;
  Quoted: Boolean;
begin
  Quoted := False;
  for Index := 1 to Length(Pattern) do
  begin
    if Pattern[Index] = '''' then
      Quoted := not Quoted
    else if (Pattern[Index] = ';') and not Quoted then
    begin
      Positive := Copy(Pattern, 1, Index - 1);
      Negative := Copy(Pattern, Index + 1, MaxInt);
      Exit(True);
    end;
  end;
  Positive := Pattern;
  Negative := '';
  Result := False;
end;

{ The affixes and number part of a subpattern. }
procedure SplitAffixes(const Pattern: string; out Prefix, Number, Suffix: string);
var
  Index, Start, Finish: Integer;
  Quoted: Boolean;
begin
  Start := 0;
  Finish := 0;
  Quoted := False;
  for Index := 1 to Length(Pattern) do
  begin
    if Pattern[Index] = '''' then
    begin
      Quoted := not Quoted;
      Continue;
    end;
    if not Quoted and (Pattern[Index] in ['#', '0'..'9', ',', '.', '@']) then
    begin
      if Start = 0 then
        Start := Index;
      Finish := Index;
    end
    else if not Quoted and (Pattern[Index] = 'E') and (Start > 0) then
      Finish := Index;
  end;
  if Start = 0 then
  begin
    Prefix := Pattern;
    Number := '';
    Suffix := '';
    Exit;
  end;
  { The exponent's digits after the E. }
  while (Finish < Length(Pattern)) and (Pattern[Finish + 1] in ['0', '+']) do
    Inc(Finish);
  Prefix := Copy(Pattern, 1, Start - 1);
  Number := Copy(Pattern, Start, Finish - Start + 1);
  Suffix := Copy(Pattern, Finish + 1, MaxInt);
end;

function ParseNumberPattern(const Pattern: string): TNumberPattern;
var
  Positive, Negative, Number, Integer_, Ignored: string;
  Point, Last, Before: Integer;
begin
  Result := Default(TNumberPattern);
  Result.HasNegative := SplitSubpatterns(Pattern, Positive, Negative);
  SplitAffixes(Positive, Result.PositivePrefix, Number, Result.PositiveSuffix);
  if Result.HasNegative then
    SplitAffixes(Negative, Result.NegativePrefix, Ignored, Result.NegativeSuffix)
  else
  begin
    Result.NegativePrefix := '-' + Result.PositivePrefix;
    Result.NegativeSuffix := Result.PositiveSuffix;
  end;
  Point := Pos('.', Number);
  if Point > 0 then
    Integer_ := Copy(Number, 1, Point - 1)
  else
    Integer_ := Number;
  Point := Pos('E', Integer_);
  if Point > 0 then
    Integer_ := Copy(Integer_, 1, Point - 1);
  Last := LastDelimiter(',', Integer_);
  if Last > 0 then
  begin
    Result.PrimaryGroup := Length(Integer_) - Last;
    Before := LastDelimiter(',', Copy(Integer_, 1, Last - 1));
    if Before > 0 then
      Result.SecondaryGroup := Last - Before - 1
    else
      Result.SecondaryGroup := Result.PrimaryGroup;
  end;
end;

function IsSpaceText(const Text: string): Boolean;
begin
  Result := (Text = ' ') or (Text = #$C2#$A0) or (Text = #$E2#$80#$AF) or (Text = #$E2#$80#$89);
end;

{ The parts of an affix: currency, percent and sign symbols, quoted
  text and literals. }
procedure AffixParts(const Affix: string; const Settings: TNumberFormatSettings; const CurrencyText: string;
  var Parts: TIntlParts);
var
  Index: Integer;
  Literal: string;

  procedure FlushLiteral;
  begin
    if Literal <> '' then
      AddPart(Parts, 'literal', Literal);
    Literal := '';
  end;

begin
  Literal := '';
  Index := 1;
  while Index <= Length(Affix) do
  begin
    case Affix[Index] of
      '''':
        begin
          Inc(Index);
          if (Index <= Length(Affix)) and (Affix[Index] = '''') then
            Literal := Literal + ''''
          else
            while (Index <= Length(Affix)) and (Affix[Index] <> '''') do
            begin
              Literal := Literal + Affix[Index];
              Inc(Index);
            end;
        end;
      '%':
        begin
          FlushLiteral;
          AddPart(Parts, 'percentSign', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'pct'));
        end;
      '-':
        begin
          FlushLiteral;
          AddPart(Parts, 'minusSign', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'minus'));
        end;
      '+':
        begin
          FlushLiteral;
          AddPart(Parts, 'plusSign', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'plus'));
        end;
    else
      if Copy(Affix, Index, 2) = #$C2#$A4 then
      begin
        FlushLiteral;
        while Copy(Affix, Index + 2, 2) = #$C2#$A4 do
          Inc(Index, 2);
        AddPart(Parts, 'currency', CurrencyText);
        Inc(Index);
      end
      else
        Literal := Literal + Affix[Index];
    end;
    Inc(Index);
  end;
  FlushLiteral;
end;

{ Digits and grouping }

procedure GroupedIntegerParts(const Settings: TNumberFormatSettings; const Pattern: TNumberPattern;
  const IntegerDigits: string; var Parts: TIntlParts);
var
  Grouping: Boolean;
  Minimum, Primary, Secondary, Position, Size: Integer;
  Groups: array of string;
  Separator: string;
  Index: Integer;
begin
  Primary := Pattern.PrimaryGroup;
  Secondary := Pattern.SecondaryGroup;
  Grouping := (Primary > 0) and (Settings.UseGrouping <> 'false') and (Settings.UseGrouping <> '');
  if Grouping then
  begin
    Minimum := 1;
    if Settings.UseGrouping = 'min2' then
      Minimum := 2
    else if Settings.UseGrouping = 'auto' then
      Minimum := StrToIntDef(LocaleText(Settings.DataLocale, 'n.mingrp'), 1);
    Grouping := Length(IntegerDigits) >= Primary + Minimum;
  end;
  if not Grouping then
  begin
    AddPart(Parts, 'integer', IntegerDigits);
    Exit;
  end;
  Groups := nil;
  Position := Length(IntegerDigits);
  Size := Primary;
  while Position > 0 do
  begin
    if Position <= Size then
    begin
      SetLength(Groups, Length(Groups) + 1);
      Groups[High(Groups)] := Copy(IntegerDigits, 1, Position);
      Break;
    end;
    SetLength(Groups, Length(Groups) + 1);
    Groups[High(Groups)] := Copy(IntegerDigits, Position - Size + 1, Size);
    Dec(Position, Size);
    Size := Secondary;
  end;
  Separator := NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'grp');
  for Index := High(Groups) downto 0 do
  begin
    AddPart(Parts, 'integer', Groups[Index]);
    if Index > 0 then
      AddPart(Parts, 'group', Separator);
  end;
end;

procedure DigitParts(const Settings: TNumberFormatSettings; const Pattern: TNumberPattern; const Raw: TRawNumber;
  var Parts: TIntlParts);
begin
  GroupedIntegerParts(Settings, Pattern, Raw.IntegerDigits, Parts);
  if Raw.FractionDigits <> '' then
  begin
    AddPart(Parts, 'decimal', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'dec'));
    AddPart(Parts, 'fraction', Raw.FractionDigits);
  end;
end;

{ Compact notation }

{ The plural category that picks a compact pattern or unit name: that of
  the digits shown ("1 million" is one), with the exponent. }
function PluralOf(const Settings: TNumberFormatSettings; const Raw: TRawNumber; Exponent: Integer): string;
var
  Operands: TPluralOperands;
begin
  Operands := PluralOperandsOf(Raw.IntegerDigits, Raw.FractionDigits, 0);
  Operands.E := Exponent;
  Result := PluralCategory(Settings.DataLocale, False, Operands);
end;

function CompactKey(const Settings: TNumberFormatSettings): string;
begin
  if (Settings.Style = 'currency') and (Settings.CurrencyDisplay <> 'name') then
    Result := 'c.c.'
  else if Settings.CompactDisplay = 'long' then
    Result := 'c.l.'
  else
    Result := 'c.s.';
end;

{ The compact pattern of a magnitude and plural category ('' when none:
  "0" in CLDR also means none). }
function CompactPattern(const Settings: TNumberFormatSettings; Magnitude: Integer; const Category: string): string;
var
  Key: string;
begin
  Key := CompactKey(Settings);
  if Magnitude > 14 then
    Magnitude := 14;
  if not FindLocaleText(Settings.DataLocale, Key + IntToStr(Magnitude) + '.' + Category, Result) and
    not FindLocaleText(Settings.DataLocale, Key + IntToStr(Magnitude) + '.other', Result) then
  begin
    if (Key = 'c.l.') or (Key = 'c.c.') then
    begin
      Key := 'c.s.';
      if not FindLocaleText(Settings.DataLocale, Key + IntToStr(Magnitude) + '.' + Category, Result) and
        not FindLocaleText(Settings.DataLocale, Key + IntToStr(Magnitude) + '.other', Result) then
        Result := '';
    end
    else
      Result := '';
  end;
  if Result = '0' then
    Result := '';
end;

function ZeroCount(const Pattern: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to Length(Pattern) do
    if Pattern[Index] = '0' then
      Inc(Result);
end;

{ ComputeExponentForMagnitude. }
function ExponentForMagnitude(const Settings: TNumberFormatSettings; Magnitude: Integer): Integer;
var
  Pattern: string;
begin
  case Settings.Notation of
    'scientific': Result := Magnitude;
    'engineering':
      if Magnitude >= 0 then
        Result := (Magnitude div 3) * 3
      else
        Result := -(((-Magnitude) + 2) div 3) * 3;
    'compact':
      begin
        if Magnitude < 3 then
          Exit(0);
        Pattern := CompactPattern(Settings, Magnitude, 'other');
        if Pattern = '' then
          Exit(0);
        Result := Magnitude - (ZeroCount(Pattern) - 1);
      end;
  else
    Result := 0;
  end;
end;

{ ComputeExponent: the exponent and the value scaled and rounded. }
function ComputeExponent(const Settings: TNumberFormatSettings; const Value: TDecimal; out Raw: TRawNumber): Integer;
var
  Magnitude, NewMagnitude: Integer;
begin
  if DecimalIsZero(Value) then
  begin
    Raw := FormatNumericToString(Settings.Digits, Value);
    Exit(0);
  end;
  Magnitude := DecimalMagnitude(Value);
  Result := ExponentForMagnitude(Settings, Magnitude);
  Raw := FormatNumericToString(Settings.Digits, ScaleDecimal(Value, -Result));
  if DecimalIsZero(Raw.Rounded) then
    Exit;
  NewMagnitude := DecimalMagnitude(Raw.Rounded);
  if NewMagnitude = Magnitude - Result then
    Exit;
  Result := ExponentForMagnitude(Settings, Magnitude + 1);
  Raw := FormatNumericToString(Settings.Digits, ScaleDecimal(Value, -Result));
end;

{ The parts of a compact pattern's affix ("K", " thousand"): spaces are
  literals, the rest compact. }
procedure CompactAffixParts(const Affix: string; const Settings: TNumberFormatSettings; const CurrencyText: string;
  var Parts: TIntlParts);
var
  Text, Leading, Trailing: string;
  Raw: TIntlParts;
  Index: Integer;
begin
  Raw := nil;
  AffixParts(Affix, Settings, CurrencyText, Raw);
  for Index := 0 to High(Raw) do
  begin
    if Raw[Index].PartType <> 'literal' then
    begin
      AppendParts(Parts, Copy(Raw, Index, 1));
      Continue;
    end;
    Text := Raw[Index].Value;
    Leading := '';
    Trailing := '';
    while (Text <> '') and (Text[1] = ' ') do
    begin
      Leading := Leading + ' ';
      Delete(Text, 1, 1);
    end;
    while (Copy(Text, 1, 2) = #$C2#$A0) do
    begin
      Leading := Leading + #$C2#$A0;
      Delete(Text, 1, 2);
    end;
    while (Text <> '') and (Text[Length(Text)] = ' ') do
    begin
      Trailing := ' ' + Trailing;
      SetLength(Text, Length(Text) - 1);
    end;
    AddPart(Parts, 'literal', Leading);
    AddPart(Parts, 'compact', Text);
    AddPart(Parts, 'literal', Trailing);
  end;
end;

{ Currency }

function CurrencySymbolText(const Settings: TNumberFormatSettings): string;
var
  Key: string;
begin
  case Settings.CurrencyDisplay of
    'code': Exit(Settings.Currency);
    'narrowSymbol': Key := 'nar';
  else
    Key := 'sym';
  end;
  if not FindLocaleText(Settings.DataLocale, 'cur.' + Settings.Currency + '.' + Key, Result) then
    Result := Settings.Currency;
end;

{ Whether the character of Text next to the number (its last when the
  currency comes first) is a letter. }
function LetterNextToNumber(const Text: string; CurrencyFirst: Boolean): Boolean;
var
  Points: TStringArray;
  Point: UnicodeString;
begin
  Points := SplitCodePoints(Text);
  if Length(Points) = 0 then
    Exit(False);
  if CurrencyFirst then
    Point := UnicodeString(Points[High(Points)])
  else
    Point := UnicodeString(Points[0]);
  if Length(Point) <> 1 then
    Exit(False);
  Result := TCharacter.IsLetter(Point[1]);
end;

{ The pattern for the style and notation. }
function StylePattern(const Settings: TNumberFormatSettings; const CurrencyText: string): string;
var
  Base, Key: string;
  Pattern: TNumberPattern;
begin
  if (Settings.Notation = 'scientific') or (Settings.Notation = 'engineering') then
    Exit(LocaleText(Settings.DataLocale, 'p.sci'))
  else if Settings.Style = 'percent' then
    Exit(LocaleText(Settings.DataLocale, 'p.pct'))
  else if (Settings.Style <> 'currency') or (Settings.CurrencyDisplay = 'name') then
    Exit(LocaleText(Settings.DataLocale, 'p.dec'));
  if Settings.CurrencySign = 'accounting' then
    Base := 'p.acc'
  else
    Base := 'p.cur';
  Result := LocaleText(Settings.DataLocale, Base);
  Pattern := ParseNumberPattern(Result);
  if Pos(#$C2#$A4, Pattern.PositivePrefix) > 0 then
  begin
    if LetterNextToNumber(CurrencyText, True) then
    begin
      Key := Base + '.alpha';
      Result := LocaleText(Settings.DataLocale, Key);
    end;
  end
  else if (Pos(#$C2#$A4, Pattern.PositiveSuffix) > 0) and LetterNextToNumber(CurrencyText, False) then
    Result := LocaleText(Settings.DataLocale, Base + '.alpha');
end;

function IsNegativeValue(const Value: TDecimal): Boolean;
begin
  Result := Value.Negative and (Value.Kind <> dkNaN);
end;

{ The sign subpattern (GetNumberFormatPattern): 0 positive (or zero),
  1 negative, 2 with a plus sign. }
function SignChoice(const Settings: TNumberFormatSettings; const Value: TDecimal; IsZero: Boolean): Integer;
var
  Negative: Boolean;
begin
  Negative := IsNegativeValue(Value);
  case Settings.SignDisplay of
    'never': Result := 0;
    'always':
      if Negative then Result := 1 else Result := 2;
    'exceptZero':
      if (Value.Kind = dkNaN) or IsZero then
        Result := 0
      else if Negative then
        Result := 1
      else
        Result := 2;
    'negative':
      if Negative and not IsZero then Result := 1 else Result := 0;
  else
    if Negative then Result := 1 else Result := 0;
  end;
end;

{ Units }

function UnitWidthKey(const Settings: TNumberFormatSettings): string;
begin
  case Settings.UnitDisplay of
    'long': Result := 'u.l.';
    'narrow': Result := 'u.n.';
  else
    Result := 'u.s.';
  end;
end;

function UnitPattern(const Settings: TNumberFormatSettings; const UnitName, Category: string): string;
var
  Key: string;
begin
  Key := UnitWidthKey(Settings);
  if FindLocaleText(Settings.DataLocale, Key + UnitName + '.' + Category, Result) or
    FindLocaleText(Settings.DataLocale, Key + UnitName + '.other', Result) then
    Exit;
  if (Key <> 'u.s.') and (FindLocaleText(Settings.DataLocale, 'u.s.' + UnitName + '.' + Category, Result) or
    FindLocaleText(Settings.DataLocale, 'u.s.' + UnitName + '.other', Result)) then
    Exit;
  Result := '';
end;

{ The pattern of the unit (a compound "-per-" one built from its parts
  when CLDR has none for it). }
function FullUnitPattern(const Settings: TNumberFormatSettings; const Category: string): string;
var
  Split: Integer;
  Numerator, Denominator, Per, Name: string;
begin
  Result := UnitPattern(Settings, Settings.UnitName, Category);
  if Result <> '' then
    Exit;
  Split := Pos('-per-', Settings.UnitName);
  if Split = 0 then
    Exit('{0} ' + Settings.UnitName);
  Numerator := UnitPattern(Settings, Copy(Settings.UnitName, 1, Split - 1), Category);
  if Numerator = '' then
    Numerator := '{0}';
  Denominator := Copy(Settings.UnitName, Split + 5, MaxInt);
  if FindLocaleText(Settings.DataLocale, UnitWidthKey(Settings) + Denominator + '.per', Per) then
    Exit(StringReplace(Per, '{0}', Numerator, []));
  Name := Trim(StringReplace(UnitPattern(Settings, Denominator, 'one'), '{0}', '', []));
  Per := LocaleText(Settings.DataLocale, UnitWidthKey(Settings) + 'per');
  if Per = '' then
    Per := '{0}/{1}';
  Result := StringReplace(StringReplace(Per, '{0}', Numerator, []), '{1}', Name, []);
end;

{ The parts of a pattern's text around the number: spaces as literals, the rest
  of the given type. }
procedure WrapperParts(const Text, PartType: string; var Parts: TIntlParts);
var
  Body, Leading, Trailing: string;
begin
  Body := Text;
  Leading := '';
  Trailing := '';
  while (Body <> '') and (Body[1] = ' ') do
  begin
    Leading := Leading + ' ';
    Delete(Body, 1, 1);
  end;
  while Copy(Body, 1, 2) = #$C2#$A0 do
  begin
    Leading := Leading + #$C2#$A0;
    Delete(Body, 1, 2);
  end;
  while Copy(Body, 1, 3) = #$E2#$80#$AF do
  begin
    Leading := Leading + #$E2#$80#$AF;
    Delete(Body, 1, 3);
  end;
  while (Body <> '') and (Body[Length(Body)] = ' ') do
  begin
    Trailing := ' ' + Trailing;
    SetLength(Body, Length(Body) - 1);
  end;
  while (Length(Body) >= 2) and (Copy(Body, Length(Body) - 1, 2) = #$C2#$A0) do
  begin
    Trailing := #$C2#$A0 + Trailing;
    SetLength(Body, Length(Body) - 2);
  end;
  while (Length(Body) >= 3) and (Copy(Body, Length(Body) - 2, 3) = #$E2#$80#$AF) do
  begin
    Trailing := #$E2#$80#$AF + Trailing;
    SetLength(Body, Length(Body) - 3);
  end;
  AddPart(Parts, 'literal', Leading);
  AddPart(Parts, PartType, Body);
  AddPart(Parts, 'literal', Trailing);
end;

{ Formatting }

function FormatNumber(const Settings: TNumberFormatSettings; const Value: TDecimal): TFormattedNumber;
var
  Scaled: TDecimal;
  Raw: TRawNumber;
  Exponent, Choice, Split, Index: Integer;
  CurrencyText, PatternText, Prefix, Suffix, Category, Wrapper, Compact, CompactPrefix, CompactNumber,
    CompactSuffix, ExponentText: string;
  Pattern: TNumberPattern;
  IsZero: Boolean;
begin
  Result := Default(TFormattedNumber);
  CurrencyText := '';
  if Settings.Style = 'currency' then
    CurrencyText := CurrencySymbolText(Settings);
  PatternText := StylePattern(Settings, CurrencyText);
  Pattern := ParseNumberPattern(PatternText);
  Exponent := 0;
  if Value.Kind = dkNaN then
    AddPart(Result.Core, 'nan', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'nan'))
  else if Value.Kind = dkInfinity then
    AddPart(Result.Core, 'infinity', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'inf'))
  else
  begin
    Scaled := Value;
    if Settings.Style = 'percent' then
      Scaled := ScaleDecimal(Scaled, 2);
    Exponent := ComputeExponent(Settings, Scaled, Raw);
    Result.Raw := Raw;
    Result.Exponent := Exponent;
    if Settings.Notation = 'compact' then
    begin
      Category := PluralOf(Settings, Raw, Exponent);
      Compact := '';
      if Exponent > 0 then
        Compact := CompactPattern(Settings, DecimalMagnitude(Raw.Rounded) + Exponent, Category);
      if Compact <> '' then
      begin
        SplitAffixes(Compact, CompactPrefix, CompactNumber, CompactSuffix);
        if (Pos(#$C2#$A4, Compact) > 0) then
        begin
          { A currency compact pattern holds the currency: the plain
            decimal pattern goes around it. }
          Pattern := ParseNumberPattern(LocaleText(Settings.DataLocale, 'p.dec'));
        end;
        CompactAffixParts(CompactPrefix, Settings, CurrencyText, Result.InnerPrefix);
        CompactAffixParts(CompactSuffix, Settings, CurrencyText, Result.InnerSuffix);
      end;
    end;
    DigitParts(Settings, Pattern, Raw, Result.Core);
    if (Settings.Notation = 'scientific') or (Settings.Notation = 'engineering') then
    begin
      AddPart(Result.InnerSuffix, 'exponentSeparator', NumberSymbol(Settings.DataLocale, Settings.NumberingSystem,
        'exp'));
      if Exponent < 0 then
        AddPart(Result.InnerSuffix, 'exponentMinusSign', NumberSymbol(Settings.DataLocale,
          Settings.NumberingSystem, 'minus'));
      ExponentText := IntToStr(Abs(Exponent));
      AddPart(Result.InnerSuffix, 'exponentInteger', ExponentText);
    end;
  end;
  { The sign and the pattern's affixes. }
  IsZero := (Value.Kind = dkFinite) and DecimalIsZero(Result.Raw.Rounded);
  Choice := SignChoice(Settings, Value, IsZero);
  case Choice of
    1:
      begin
        Prefix := Pattern.NegativePrefix;
        Suffix := Pattern.NegativeSuffix;
      end;
    2:
      begin
        if Pos('-', Pattern.NegativePrefix + Pattern.NegativeSuffix) > 0 then
        begin
          Prefix := StringReplace(Pattern.NegativePrefix, '-', '+', []);
          Suffix := StringReplace(Pattern.NegativeSuffix, '-', '+', []);
        end
        else
        begin
          Prefix := '+' + Pattern.PositivePrefix;
          Suffix := Pattern.PositiveSuffix;
        end;
      end;
  else
    Prefix := Pattern.PositivePrefix;
    Suffix := Pattern.PositiveSuffix;
  end;
  AffixParts(Prefix, Settings, CurrencyText, Result.MiddlePrefix);
  AffixParts(Suffix, Settings, CurrencyText, Result.MiddleSuffix);
  { The outer pattern: units and currency names. }
  Wrapper := '';
  Category := PluralOf(Settings, Result.Raw, Exponent);
  if Value.Kind <> dkFinite then
    Category := 'other';
  if Settings.Style = 'unit' then
    Wrapper := FullUnitPattern(Settings, Category)
  else if (Settings.Style = 'currency') and (Settings.CurrencyDisplay = 'name') then
  begin
    if not FindLocaleText(Settings.DataLocale, 'p.curunit.' + Category, Wrapper) then
      Wrapper := LocaleText(Settings.DataLocale, 'p.curunit.other');
    if not FindLocaleText(Settings.DataLocale, 'cur.' + Settings.Currency + '.' + Category, CurrencyText) and
      not FindLocaleText(Settings.DataLocale, 'cur.' + Settings.Currency + '.other', CurrencyText) then
      CurrencyText := Settings.Currency;
    Wrapper := StringReplace(Wrapper, '{1}', '{1:' + CurrencyText + '}', []);
  end;
  if Wrapper <> '' then
  begin
    Split := Pos('{0}', Wrapper);
    Prefix := Copy(Wrapper, 1, Split - 1);
    Suffix := Copy(Wrapper, Split + 3, MaxInt);
    if Settings.Style = 'unit' then
    begin
      WrapperParts(Prefix, 'unit', Result.OuterPrefix);
      WrapperParts(Suffix, 'unit', Result.OuterSuffix);
    end
    else
    begin
      Index := Pos('{1:', Suffix);
      if Index > 0 then
      begin
        AddPart(Result.OuterSuffix, 'literal', Copy(Suffix, 1, Index - 1));
        AddPart(Result.OuterSuffix, 'currency', CurrencyText);
        AddPart(Result.OuterSuffix, 'literal', Copy(Suffix, Index + Length(CurrencyText) + 4, MaxInt));
      end
      else
      begin
        Index := Pos('{1:', Prefix);
        AddPart(Result.OuterPrefix, 'literal', Copy(Prefix, 1, Index - 1));
        AddPart(Result.OuterPrefix, 'currency', CurrencyText);
        AddPart(Result.OuterPrefix, 'literal', Copy(Prefix, Index + Length(CurrencyText) + 4, MaxInt));
        AddPart(Result.OuterSuffix, 'literal', Suffix);
      end;
    end;
  end;
  { The numbering system's digits. }
  if Settings.NumberingSystem <> 'latn' then
  begin
    for Index := 0 to High(Result.Core) do
      if (Result.Core[Index].PartType = 'integer') or (Result.Core[Index].PartType = 'fraction') then
        Result.Core[Index].Value := TransliterateDigits(Result.Core[Index].Value, Settings.NumberingSystem);
    for Index := 0 to High(Result.InnerSuffix) do
      if Result.InnerSuffix[Index].PartType = 'exponentInteger' then
        Result.InnerSuffix[Index].Value := TransliterateDigits(Result.InnerSuffix[Index].Value,
          Settings.NumberingSystem);
  end;
end;

function FormattedNumberParts(const Formatted: TFormattedNumber): TIntlParts;
begin
  Result := nil;
  AppendParts(Result, Formatted.OuterPrefix);
  AppendParts(Result, Formatted.MiddlePrefix);
  AppendParts(Result, Formatted.InnerPrefix);
  AppendParts(Result, Formatted.Core);
  AppendParts(Result, Formatted.InnerSuffix);
  AppendParts(Result, Formatted.MiddleSuffix);
  AppendParts(Result, Formatted.OuterSuffix);
end;

function FormatNumberToParts(const Settings: TNumberFormatSettings; const Value: TDecimal): TIntlParts;
begin
  Result := FormattedNumberParts(FormatNumber(Settings, Value));
end;

function FormatNumberToText(const Settings: TNumberFormatSettings; const Value: TDecimal): string;
begin
  Result := PartsText(FormatNumberToParts(Settings, Value));
end;

function FormattedPluralCategory(const Settings: TNumberFormatSettings; const Formatted: TFormattedNumber): string;
begin
  Result := PluralOf(Settings, Formatted.Raw, Formatted.Exponent);
end;

{ Ranges }

function SameParts(const First, Second: TIntlParts): Boolean;
begin
  Result := PartsText(First) = PartsText(Second);
end;

function CodePointCount(const Parts: TIntlParts): Integer;
begin
  Result := Length(SplitCodePoints(PartsText(Parts)));
end;

procedure MarkSource(var Parts: TIntlParts; const Source: string);
var
  Index: Integer;
begin
  for Index := 0 to High(Parts) do
    Parts[Index].Source := Source;
end;

function FormatNumberRangeToParts(const Settings: TNumberFormatSettings; const First, Second: TDecimal): TIntlParts;
var
  Start, Finish: TFormattedNumber;
  StartParts, FinishParts, Shared: TIntlParts;
  Pattern, Separator, Approximately: string;
  CollapseOuter, CollapseMiddle, Spaced: Boolean;
  Split: Integer;
begin
  Result := nil;
  Start := FormatNumber(Settings, First);
  Finish := FormatNumber(Settings, Second);
  if PartsText(FormattedNumberParts(Start)) = PartsText(FormattedNumberParts(Finish)) then
  begin
    { FormatApproximately: the approximately sign before the number. }
    Approximately := NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'approx');
    Shared := nil;
    AppendParts(Shared, Start.OuterPrefix);
    AddPart(Shared, 'approximatelySign', Approximately);
    AppendParts(Shared, Start.MiddlePrefix);
    AppendParts(Shared, Start.InnerPrefix);
    AppendParts(Shared, Start.Core);
    AppendParts(Shared, Start.InnerSuffix);
    AppendParts(Shared, Start.MiddleSuffix);
    AppendParts(Shared, Start.OuterSuffix);
    MarkSource(Shared, 'shared');
    Exit(Shared);
  end;
  CollapseOuter := SameParts(Start.OuterPrefix, Finish.OuterPrefix) and
    SameParts(Start.OuterSuffix, Finish.OuterSuffix);
  CollapseMiddle := CollapseOuter and SameParts(Start.MiddlePrefix, Finish.MiddlePrefix) and
    SameParts(Start.MiddleSuffix, Finish.MiddleSuffix) and
    (CodePointCount(Start.MiddlePrefix) + CodePointCount(Start.MiddleSuffix) > 1);
  StartParts := nil;
  FinishParts := nil;
  if not CollapseOuter then
    AppendParts(StartParts, Start.OuterPrefix);
  if not CollapseMiddle then
    AppendParts(StartParts, Start.MiddlePrefix);
  AppendParts(StartParts, Start.InnerPrefix);
  AppendParts(StartParts, Start.Core);
  AppendParts(StartParts, Start.InnerSuffix);
  if not CollapseMiddle then
    AppendParts(StartParts, Start.MiddleSuffix);
  if not CollapseOuter then
    AppendParts(StartParts, Start.OuterSuffix);
  if not CollapseOuter then
    AppendParts(FinishParts, Finish.OuterPrefix);
  if not CollapseMiddle then
    AppendParts(FinishParts, Finish.MiddlePrefix);
  AppendParts(FinishParts, Finish.InnerPrefix);
  AppendParts(FinishParts, Finish.Core);
  AppendParts(FinishParts, Finish.InnerSuffix);
  if not CollapseMiddle then
    AppendParts(FinishParts, Finish.MiddleSuffix);
  if not CollapseOuter then
    AppendParts(FinishParts, Finish.OuterSuffix);
  MarkSource(StartParts, 'startRange');
  MarkSource(FinishParts, 'endRange');
  Pattern := LocaleText(Settings.DataLocale, 'p.range');
  if Pattern = '' then
    Pattern := '{0}–{1}';
  Split := Pos('{0}', Pattern);
  Separator := Copy(Pattern, Split + 3, Pos('{1}', Pattern) - Split - 3);
  { Spaces around the separator when affixes repeat. }
  Spaced := (not CollapseMiddle and (CodePointCount(Start.MiddlePrefix) + CodePointCount(Start.MiddleSuffix) > 0))
    or (not CollapseOuter and (CodePointCount(Start.OuterPrefix) + CodePointCount(Start.OuterSuffix) > 0));
  if Spaced and (Separator <> '') and (Separator[1] <> ' ') then
    Separator := ' ' + Separator + ' ';
  Shared := nil;
  if CollapseOuter then
    AppendParts(Shared, Start.OuterPrefix);
  if CollapseMiddle then
    AppendParts(Shared, Start.MiddlePrefix);
  MarkSource(Shared, 'shared');
  AppendParts(Result, Shared);
  AppendParts(Result, StartParts);
  AddPart(Result, 'literal', Separator, 'shared');
  AppendParts(Result, FinishParts);
  Shared := nil;
  if CollapseMiddle then
    AppendParts(Shared, Start.MiddleSuffix);
  if CollapseOuter then
    AppendParts(Shared, Start.OuterSuffix);
  MarkSource(Shared, 'shared');
  AppendParts(Result, Shared);
end;

end.
