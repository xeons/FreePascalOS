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
  Counter styles (CSS Counter Styles 3): the predefined ones (decimal,
  roman, alphabetic, the bullets) and author ones from @counter-style
  rules, with their systems (cyclic, fixed, symbolic, alphabetic,
  numeric, additive, extends), negative signs, padding, ranges,
  prefixes, suffixes and fallbacks.
}
unit Css.CounterStyles;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Values, Css.Keywords, Css.Stylesheets;

type
  TCssCounterSystem = (csCyclic, csFixed, csSymbolic, csAlphabetic, csNumeric, csAdditive, csExtends);

  TCssAdditiveSymbol = record
    Weight: Integer;
    Symbol: string;
  end;

  (* @counter-style name { descriptors } *)
  TCssCounterStyleRule = class(TCssDescriptorRule)
  private
    FResolved: Boolean;
    procedure Resolve;
  public
    System: TCssCounterSystem;
    { fixed: the first symbol's value; extends: the style extended. }
    FirstValue: Integer;
    Extended: string;
    Symbols: array of string;
    AdditiveSymbols: array of TCssAdditiveSymbol;
    NegativePrefix, NegativeSuffix, Prefix, Suffix: string;
    HasNegative, HasPrefix, HasSuffix, HasRange, HasPad, HasSymbols, HasAdditive: Boolean;
    RangeLows, RangeHighs: array of Int64;
    PadLength: Integer;
    PadSymbol: string;
    Fallback: string;
    function Serialize(const Indent: string = ''): string; override;
    { The system and descriptors, read from the declarations once. }
    procedure EnsureResolved;
  end;

  { Finds the @counter-style rule of a name (nil: none). }
  TCssCounterStyleLookup = function(const Name: string): TCssCounterStyleRule of object;

{ The rule from @counter-style's prelude and block, nil when invalid. }
function ParseCounterStyleRule(Prelude, Block: TCssTokenCursor): TCssCounterStyleRule;
{ A value in a predefined style (decimal, lower-roman, disc ...). }
function PredefinedCounterText(Value: Integer; Style: TCssKeyword): string;
{ A counter value in the style named Name (a predefined or an author
  style), its representation without prefix or suffix (counter()). }
function CounterText(Value: Integer; const Name: string; Lookup: TCssCounterStyleLookup): string;
{ A list marker's text: the representation with the style's prefix and
  suffix ('. ' by default; a space after the bullets). }
function CounterMarkerText(Value: Integer; const Name: string; Lookup: TCssCounterStyleLookup): string;

implementation

uses
  SysUtils, Css.Atoms, Css.Tokenizer;

const
  { How far fallbacks and extends chains are followed. }
  MaxChain = 8;
  DescriptorOrder: array[0..9] of string = ('system', 'negative', 'prefix', 'suffix', 'range', 'pad', 'fallback',
    'symbols', 'additive-symbols', 'speak-as');

{ ---- predefined styles ---- }

function ToRoman(Value: Integer; Upper: Boolean): string;
const
  Numbers: array[0..12] of Integer = (1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1);
  Letters: array[0..12] of string = ('m', 'cm', 'd', 'cd', 'c', 'xc', 'l', 'xl', 'x', 'ix', 'v', 'iv', 'i');
var
  Index: Integer;
begin
  Result := '';
  if (Value <= 0) or (Value >= 4000) then
    Exit(IntToStr(Value));
  for Index := 0 to 12 do
    while Value >= Numbers[Index] do
    begin
      Result := Result + Letters[Index];
      Dec(Value, Numbers[Index]);
    end;
  if Upper then
    Result := UpperCase(Result);
end;

function ToAlphabetic(Value: Integer; const Alphabet: array of string): string;
var
  Base: Integer;
begin
  Result := '';
  if Value <= 0 then
    Exit(IntToStr(Value));
  Base := Length(Alphabet);
  while Value > 0 do
  begin
    Dec(Value);
    Result := Alphabet[Value mod Base] + Result;
    Value := Value div Base;
  end;
end;

function PredefinedCounterText(Value: Integer; Style: TCssKeyword): string;
const
  Latin: array[0..25] of string = ('a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o',
    'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z');
  UpperLatin: array[0..25] of string = ('A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N',
    'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z');
  Greek: array[0..23] of string = (#$CE#$B1, #$CE#$B2, #$CE#$B3, #$CE#$B4, #$CE#$B5, #$CE#$B6, #$CE#$B7,
    #$CE#$B8, #$CE#$B9, #$CE#$BA, #$CE#$BB, #$CE#$BC, #$CE#$BD, #$CE#$BE, #$CE#$BF, #$CF#$80, #$CF#$81,
    #$CF#$83, #$CF#$84, #$CF#$85, #$CF#$86, #$CF#$87, #$CF#$88, #$CF#$89);
begin
  case Style of
    kwNone: Result := '';
    kwDisc: Result := #$E2#$80#$A2;
    kwCircle: Result := #$E2#$97#$A6;
    kwSquare: Result := #$E2#$96#$AA;
    kwDisclosureOpen: Result := #$E2#$96#$BE;
    kwDisclosureClosed: Result := #$E2#$96#$B8;
    kwDecimalLeadingZero:
      if (Value >= 0) and (Value < 10) then
        Result := '0' + IntToStr(Value)
      else
        Result := IntToStr(Value);
    kwLowerRoman: Result := ToRoman(Value, False);
    kwUpperRoman: Result := ToRoman(Value, True);
    kwLowerAlpha, kwLowerLatin: Result := ToAlphabetic(Value, Latin);
    kwUpperAlpha, kwUpperLatin: Result := ToAlphabetic(Value, UpperLatin);
    kwLowerGreek: Result := ToAlphabetic(Value, Greek);
  else
    Result := IntToStr(Value);
  end;
end;

function IsBullet(Style: TCssKeyword): Boolean;
begin
  Result := KeywordIn(Style, [kwDisc, kwCircle, kwSquare, kwDisclosureOpen, kwDisclosureClosed]);
end;

function PredefinedKeyword(const Name: string): TCssKeyword;
begin
  Result := KeywordOfAtom(FindAtom(AsciiLowercase(Name)));
  if not KeywordIn(Result, [kwDisc, kwCircle, kwSquare, kwDecimal, kwDecimalLeadingZero, kwLowerRoman,
    kwUpperRoman, kwLowerAlpha, kwUpperAlpha, kwLowerLatin, kwUpperLatin, kwLowerGreek, kwDisclosureOpen,
    kwDisclosureClosed, kwNone]) then
    Result := kwInvalid;
end;

{ ---- @counter-style ---- }

type
  { A descriptor's value as words: symbols (strings, identifiers) and
    integers, in comma separated groups. }
  TWord = record
    IsInteger: Boolean;
    Number: Int64;
    Text: string;
  end;
  TWordGroup = array of TWord;
  TWordGroups = array of TWordGroup;

function DescriptorWords(Rule: TCssCounterStyleRule; const Name: string): TWordGroups;
var
  Index, TokenIndex: Integer;
  Tokens: TCssTokenArray;
  Current: TWord;
begin
  Result := nil;
  for Index := 0 to High(Rule.Descriptors) do
    if Rule.Descriptors[Index].Name = Name then
    begin
      Tokens := TokenizeCss(Rule.Descriptors[Index].Text);
      SetLength(Result, 1);
      for TokenIndex := 0 to High(Tokens) do
      begin
        Current.IsInteger := False;
        Current.Number := 0;
        Current.Text := '';
        case Tokens[TokenIndex].Kind of
          tkComma:
            begin
              SetLength(Result, Length(Result) + 1);
              Continue;
            end;
          tkNumber:
            begin
              Current.IsInteger := tfInteger in Tokens[TokenIndex].Flags;
              Current.Number := Trunc(Tokens[TokenIndex].Number);
              Current.Text := IntToStr(Current.Number);
            end;
          tkString, tkIdent:
            Current.Text := Tokens[TokenIndex].Text;
        else
          Continue;
        end;
        SetLength(Result[High(Result)], Length(Result[High(Result)]) + 1);
        Result[High(Result)][High(Result[High(Result)])] := Current;
      end;
    end;
end;

{ The words of a descriptor with one group. }
function Words(Rule: TCssCounterStyleRule; const Name: string): TWordGroup;
var
  Groups: TWordGroups;
begin
  Groups := DescriptorWords(Rule, Name);
  if Length(Groups) = 1 then
    Result := Groups[0]
  else
    Result := nil;
end;

{ An integer and a symbol in either order (pad, additive tuples). }
function IntegerAndSymbol(const Group: TWordGroup; out Number: Int64; out Symbol: string): Boolean;
begin
  Number := 0;
  Symbol := '';
  Result := Length(Group) = 2;
  if not Result then
    Exit;
  if Group[0].IsInteger and not Group[1].IsInteger then
  begin
    Number := Group[0].Number;
    Symbol := Group[1].Text;
  end
  else if Group[1].IsInteger and not Group[0].IsInteger then
  begin
    Number := Group[1].Number;
    Symbol := Group[0].Text;
  end
  else
    Result := False;
end;

procedure TCssCounterStyleRule.Resolve;
var
  Group: TWordGroup;
  Groups: TWordGroups;
  Index: Integer;
  Lower, Symbol: string;
  Number: Int64;
begin
  System := csSymbolic;
  FirstValue := 1;
  Fallback := 'decimal';
  NegativePrefix := '-';
  NegativeSuffix := '';
  Suffix := '. ';
  Group := Words(Self, 'system');
  if Length(Group) > 0 then
  begin
    Lower := AsciiLowercase(Group[0].Text);
    if Lower = 'cyclic' then System := csCyclic
    else if Lower = 'fixed' then
    begin
      System := csFixed;
      if (Length(Group) > 1) and Group[1].IsInteger then
        FirstValue := Group[1].Number;
    end
    else if Lower = 'symbolic' then System := csSymbolic
    else if Lower = 'alphabetic' then System := csAlphabetic
    else if Lower = 'numeric' then System := csNumeric
    else if Lower = 'additive' then System := csAdditive
    else if (Lower = 'extends') and (Length(Group) > 1) then
    begin
      System := csExtends;
      Extended := Group[1].Text;
    end;
  end;
  Group := Words(Self, 'symbols');
  HasSymbols := Length(Group) > 0;
  SetLength(Symbols, Length(Group));
  for Index := 0 to High(Group) do
    Symbols[Index] := Group[Index].Text;
  Groups := DescriptorWords(Self, 'additive-symbols');
  HasAdditive := Length(Groups) > 0;
  for Index := 0 to High(Groups) do
    if IntegerAndSymbol(Groups[Index], Number, Symbol) then
    begin
      SetLength(AdditiveSymbols, Length(AdditiveSymbols) + 1);
      AdditiveSymbols[High(AdditiveSymbols)].Weight := Number;
      AdditiveSymbols[High(AdditiveSymbols)].Symbol := Symbol;
    end;
  Group := Words(Self, 'negative');
  HasNegative := Length(Group) > 0;
  if HasNegative then
  begin
    NegativePrefix := Group[0].Text;
    if Length(Group) > 1 then
      NegativeSuffix := Group[1].Text;
  end;
  Group := Words(Self, 'prefix');
  HasPrefix := Length(Group) = 1;
  if HasPrefix then
    Prefix := Group[0].Text;
  Group := Words(Self, 'suffix');
  HasSuffix := Length(Group) = 1;
  if HasSuffix then
    Suffix := Group[0].Text;
  HasPad := IntegerAndSymbol(Words(Self, 'pad'), Number, Symbol);
  if HasPad then
  begin
    PadLength := Number;
    PadSymbol := Symbol;
  end;
  Groups := DescriptorWords(Self, 'range');
  HasRange := (Length(Groups) > 0) and not ((Length(Groups) = 1) and (Length(Groups[0]) = 1) and
    (AsciiLowercase(Groups[0][0].Text) = 'auto'));
  if HasRange then
    for Index := 0 to High(Groups) do
    begin
      if Length(Groups[Index]) <> 2 then
        Continue;
      SetLength(RangeLows, Length(RangeLows) + 1);
      SetLength(RangeHighs, Length(RangeHighs) + 1);
      if Groups[Index][0].IsInteger then
        RangeLows[High(RangeLows)] := Groups[Index][0].Number
      else
        RangeLows[High(RangeLows)] := Low(Int64);
      if Groups[Index][1].IsInteger then
        RangeHighs[High(RangeHighs)] := Groups[Index][1].Number
      else
        RangeHighs[High(RangeHighs)] := High(Int64);
    end;
  Group := Words(Self, 'fallback');
  if Length(Group) = 1 then
    Fallback := Group[0].Text;
end;

procedure TCssCounterStyleRule.EnsureResolved;
begin
  if not FResolved then
  begin
    FResolved := True;
    Resolve;
  end;
end;

function TCssCounterStyleRule.Serialize(const Indent: string): string;
begin
  Result := '@counter-style ' + Name + ' {' + SerializeDescriptors(DescriptorOrder) + ' }';
end;

function ParseCounterStyleRule(Prelude, Block: TCssTokenCursor): TCssCounterStyleRule;
var
  Index: Integer;
  Token: PCssToken;
  Lower: string;
begin
  Result := nil;
  Prelude.SkipWhitespace;
  if Prelude.AtEnd then
    Exit;
  Token := Prelude.Next;
  if (Token^.Kind <> tkIdent) or not Prelude.AtEndIgnoringWhitespace then
    Exit;
  Lower := AsciiLowercase(Token^.Text);
  { Not a CSS-wide keyword, none, or a style that cannot be redefined. }
  if (Lower = 'none') or (Lower = 'initial') or (Lower = 'inherit') or (Lower = 'unset') or (Lower = 'revert') or
    (Lower = 'revert-layer') or (Lower = 'default') or (Lower = 'decimal') or (Lower = 'disc') or
    (Lower = 'square') or (Lower = 'circle') or (Lower = 'disclosure-open') or (Lower = 'disclosure-closed') then
    Exit;
  Result := TCssCounterStyleRule.Create(rkCounterStyle);
  Result.Name := Token^.Text;
  Result.Descriptors := ParseDescriptors(Block, DescriptorOrder);
  { Symbols keep their case: the descriptors are written as given. }
  for Index := 0 to High(Result.Descriptors) do
    ReleaseValue(Result.Descriptors[Index].Value);
end;

{ ---- formatting ---- }

function Repeated(const Text: string; Count: Integer): string;
begin
  Result := '';
  while Count > 0 do
  begin
    Result := Result + Text;
    Dec(Count);
  end;
end;

function GlyphCount(const Text: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to Length(Text) do
    if (Ord(Text[Index]) and $C0) <> $80 then
      Inc(Result);
end;

type
  { The rule's own descriptors over those of the styles it extends. }
  TEffectiveStyle = record
    Rule: TCssCounterStyleRule;
    System: TCssCounterSystem;
    FirstValue: Integer;
    Symbols: array of string;
    Additive: array of TCssAdditiveSymbol;
    { A predefined style the chain ends in (extends decimal). }
    Predefined: TCssKeyword;
  end;

function Effective(Rule: TCssCounterStyleRule; Lookup: TCssCounterStyleLookup): TEffectiveStyle;
var
  Depth: Integer;
  Current, Next: TCssCounterStyleRule;
begin
  Result.Rule := Rule;
  Result.Predefined := kwInvalid;
  Current := Rule;
  Depth := 0;
  Current.EnsureResolved;
  while (Current.System = csExtends) and (Depth < MaxChain) do
  begin
    Next := nil;
    if Assigned(Lookup) then
      Next := Lookup(Current.Extended);
    if Next = nil then
    begin
      Result.Predefined := PredefinedKeyword(Current.Extended);
      if Result.Predefined = kwInvalid then
        Result.Predefined := kwDecimal;
      Break;
    end;
    Next.EnsureResolved;
    Current := Next;
    Inc(Depth);
  end;
  if Current.System = csExtends then
    Result.Predefined := kwDecimal;
  Result.System := Current.System;
  Result.FirstValue := Current.FirstValue;
  Result.Symbols := Current.Symbols;
  Result.Additive := Current.AdditiveSymbols;
end;

{ Whether Value is in the style's range (its own or its system's). }
function InRange(const Style: TEffectiveStyle; Value: Integer): Boolean;
var
  Index: Integer;
begin
  if Style.Rule.HasRange then
  begin
    for Index := 0 to High(Style.Rule.RangeLows) do
      if (Value >= Style.Rule.RangeLows[Index]) and (Value <= Style.Rule.RangeHighs[Index]) then
        Exit(True);
    Exit(False);
  end;
  if Style.Predefined <> kwInvalid then
    Exit(True);
  case Style.System of
    csAlphabetic, csSymbolic: Result := Value >= 1;
    csAdditive: Result := Value >= 0;
  else
    Result := True;
  end;
end;

function UsesNegative(const Style: TEffectiveStyle): Boolean;
begin
  if Style.Predefined <> kwInvalid then
    Exit(not IsBullet(Style.Predefined));
  Result := Style.System in [csSymbolic, csAlphabetic, csNumeric, csAdditive];
end;

{ The representation of a non-negative Value (or any for cyclic and
  fixed); False when the system cannot represent it. }
function Represent(const Style: TEffectiveStyle; Value: Integer; out Text: string): Boolean;
var
  Count, Index, Remaining: Integer;
begin
  Text := '';
  if Style.Predefined <> kwInvalid then
  begin
    Text := PredefinedCounterText(Value, Style.Predefined);
    Exit(True);
  end;
  Count := Length(Style.Symbols);
  Result := False;
  case Style.System of
    csCyclic:
      if Count > 0 then
      begin
        Index := (Value - 1) mod Count;
        if Index < 0 then
          Inc(Index, Count);
        Text := Style.Symbols[Index];
        Result := True;
      end;
    csFixed:
      if (Value >= Style.FirstValue) and (Value - Style.FirstValue < Count) then
      begin
        Text := Style.Symbols[Value - Style.FirstValue];
        Result := True;
      end;
    csSymbolic:
      if (Count > 0) and (Value >= 1) then
      begin
        Text := Repeated(Style.Symbols[(Value - 1) mod Count], (Value - 1) div Count + 1);
        Result := True;
      end;
    csAlphabetic:
      if (Count >= 2) and (Value >= 1) then
      begin
        while Value > 0 do
        begin
          Dec(Value);
          Text := Style.Symbols[Value mod Count] + Text;
          Value := Value div Count;
        end;
        Result := True;
      end;
    csNumeric:
      if Count >= 2 then
      begin
        if Value = 0 then
          Text := Style.Symbols[0];
        while Value > 0 do
        begin
          Text := Style.Symbols[Value mod Count] + Text;
          Value := Value div Count;
        end;
        Result := True;
      end;
    csAdditive:
      begin
        if Value = 0 then
        begin
          for Index := 0 to High(Style.Additive) do
            if Style.Additive[Index].Weight = 0 then
            begin
              Text := Style.Additive[Index].Symbol;
              Exit(True);
            end;
          Exit(False);
        end;
        Remaining := Value;
        { The tuples come in descending weight. }
        for Index := 0 to High(Style.Additive) do
        begin
          if Style.Additive[Index].Weight <= 0 then
            Continue;
          while Remaining >= Style.Additive[Index].Weight do
          begin
            Text := Text + Style.Additive[Index].Symbol;
            Dec(Remaining, Style.Additive[Index].Weight);
          end;
        end;
        Result := Remaining = 0;
      end;
  end;
end;

function RuleText(Rule: TCssCounterStyleRule; Value: Integer; Lookup: TCssCounterStyleLookup; Depth: Integer;
  out Used: TCssCounterStyleRule): string; forward;

function StyleText(Value: Integer; const Name: string; Lookup: TCssCounterStyleLookup; Depth: Integer;
  out Used: TCssCounterStyleRule): string;
var
  Rule: TCssCounterStyleRule;
  Keyword: TCssKeyword;
begin
  Used := nil;
  Keyword := PredefinedKeyword(Name);
  Rule := nil;
  if Assigned(Lookup) and KeywordIn(Keyword, [kwInvalid, kwLowerRoman, kwUpperRoman, kwLowerAlpha, kwUpperAlpha,
    kwLowerLatin, kwUpperLatin, kwLowerGreek, kwDecimalLeadingZero]) then
    Rule := Lookup(Name);
  if (Rule <> nil) and (Depth < MaxChain) then
    Exit(RuleText(Rule, Value, Lookup, Depth, Used));
  if Keyword = kwInvalid then
    Keyword := kwDecimal;
  Result := PredefinedCounterText(Value, Keyword);
end;

function RuleText(Rule: TCssCounterStyleRule; Value: Integer; Lookup: TCssCounterStyleLookup; Depth: Integer;
  out Used: TCssCounterStyleRule): string;
var
  Style: TEffectiveStyle;
  Negative: Boolean;
  Text, Pad: string;
  Magnitude: Integer;
begin
  Used := Rule;
  Style := Effective(Rule, Lookup);
  Negative := (Value < 0) and UsesNegative(Style);
  Magnitude := Value;
  if Negative then
    Magnitude := -Value;
  if not InRange(Style, Value) or not Represent(Style, Magnitude, Text) then
    Exit(StyleText(Value, Rule.Fallback, Lookup, Depth + 1, Used));
  if Rule.HasPad and (GlyphCount(Text) < Rule.PadLength) then
  begin
    Pad := Repeated(Rule.PadSymbol, Rule.PadLength - GlyphCount(Text));
    Text := Pad + Text;
  end;
  if Negative then
    Text := Rule.NegativePrefix + Text + Rule.NegativeSuffix;
  Result := Text;
end;

function CounterText(Value: Integer; const Name: string; Lookup: TCssCounterStyleLookup): string;
var
  Used: TCssCounterStyleRule;
begin
  Result := StyleText(Value, Name, Lookup, 0, Used);
end;

{ The prefix or suffix of the rule or of the style it extends. }
function Affix(Rule: TCssCounterStyleRule; Lookup: TCssCounterStyleLookup; WantSuffix: Boolean;
  out Bullet: Boolean): string;
var
  Depth: Integer;
  Keyword: TCssKeyword;
begin
  Bullet := False;
  Depth := 0;
  while Rule <> nil do
  begin
    Rule.EnsureResolved;
    if WantSuffix and Rule.HasSuffix then
      Exit(Rule.Suffix);
    if not WantSuffix and Rule.HasPrefix then
      Exit(Rule.Prefix);
    if (Rule.System <> csExtends) or (Depth >= MaxChain) then
      Break;
    Keyword := PredefinedKeyword(Rule.Extended);
    if Assigned(Lookup) and (Lookup(Rule.Extended) <> nil) then
      Rule := Lookup(Rule.Extended)
    else
    begin
      Bullet := IsBullet(Keyword);
      Break;
    end;
    Inc(Depth);
  end;
  if not WantSuffix then
    Result := ''
  else if Bullet then
    Result := ' '
  else
    Result := '. ';
end;

function CounterMarkerText(Value: Integer; const Name: string; Lookup: TCssCounterStyleLookup): string;
var
  Used: TCssCounterStyleRule;
  Text: string;
  Keyword: TCssKeyword;
  Bullet: Boolean;
begin
  Text := StyleText(Value, Name, Lookup, 0, Used);
  { The prefix and suffix are the named style's, even when a fallback
    gave the representation. }
  if Used <> nil then
    Used := Lookup(Name);
  if Used = nil then
  begin
    Keyword := PredefinedKeyword(Name);
    if Keyword = kwNone then
      Exit('');
    if IsBullet(Keyword) then
      Exit(Text + ' ');
    Exit(Text + '. ');
  end;
  Result := Affix(Used, Lookup, False, Bullet) + Text + Affix(Used, Lookup, True, Bullet);
end;

end.
