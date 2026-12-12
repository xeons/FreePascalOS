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
  Unicode BCP 47 locale identifiers (UTS #35): parsing, the structural
  checks of ECMA-402 (IsStructurallyValidLanguageTag: no duplicate
  variants or singletons), canonicalization (case, the CLDR aliases of
  languages, scripts, regions, variants and extension values, sorted
  variants, attributes, keywords and extensions, "true" values dropped)
  and the likely subtags of Intl.Locale maximize and minimize.

  A tag is kept as its parts; the -u- extension as its attributes and
  keywords (a keyword whose value is "true" keeps an empty value), the
  -t- extension as its language (canonical text, lower case) and fields,
  the other extensions and the private use part as text.
}
unit Js.Intl.LanguageTags;

{$mode objfpc}{$H+}

interface

type
  TLocaleKeyword = record
    Key: string;
    Value: string;
  end;
  TLocaleKeywords = array of TLocaleKeyword;

  TLanguageTag = record
    Language: string;
    Script: string;
    Region: string;
    Variants: array of string;
    HasUnicodeExtension: Boolean;
    Attributes: array of string;
    Keywords: TLocaleKeywords;
    HasTransformedExtension: Boolean;
    TransformedLanguage: string;
    TransformedFields: TLocaleKeywords;
    { "a-..." for each other extension. }
    OtherExtensions: array of string;
    { "x-..." or empty. }
    PrivateUse: string;
  end;

{ IsStructurallyValidLanguageTag and the parse of a tag; False when the
  text is not a valid tag. }
function ParseLanguageTag(const Text: string; out Tag: TLanguageTag): Boolean;
{ The parse of a unicode_language_id (language, script, region,
  variants) only. }
function ParseLanguageId(const Text: string; out Tag: TLanguageTag): Boolean;
{ CanonicalizeUnicodeLocaleId. }
procedure CanonicalizeLanguageTag(var Tag: TLanguageTag);
function LanguageTagText(const Tag: TLanguageTag): string;
{ The language, script, region and variants. }
function LanguageIdText(const Tag: TLanguageTag): string;
{ The text of a valid tag in canonical form; False when it is invalid. }
function CanonicalizeTagText(const Text: string; out Canonical: string): Boolean;

{ The value of a -u- keyword; False when the tag has none. }
function FindKeyword(const Tag: TLanguageTag; const Key: string; out Value: string): Boolean;
procedure SetKeyword(var Tag: TLanguageTag; const Key, Value: string);
procedure RemoveKeyword(var Tag: TLanguageTag; const Key: string);
procedure SortKeywords(var Keywords: TLocaleKeywords);

{ Add Likely Subtags and Remove Likely Subtags (UTS #35); False when
  no likely subtags are known. }
function MaximizeTag(var Tag: TLanguageTag): Boolean;
procedure MinimizeTag(var Tag: TLanguageTag);

{ Subtag shapes. }
function IsLanguageSubtag(const Text: string): Boolean;
function IsScriptSubtag(const Text: string): Boolean;
function IsRegionSubtag(const Text: string): Boolean;
function IsVariantSubtag(const Text: string): Boolean;
{ type = 3 to 8 alphanumerics, then more after hyphens. }
function IsUnicodeTypeSequence(const Text: string): Boolean;
function IsAsciiAlpha(const Text: string): Boolean;
function IsAsciiAlphanumeric(const Text: string): Boolean;
function TitleCase(const Text: string): string;

implementation

uses
  SysUtils,
  Js.Intl.Tables,
  Js.IntlData.Tags;

function IsAsciiAlpha(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['a'..'z', 'A'..'Z']) then
      Exit(False);
  Result := True;
end;

function IsAsciiDigits(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['0'..'9']) then
      Exit(False);
  Result := True;
end;

function IsAsciiAlphanumeric(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['a'..'z', 'A'..'Z', '0'..'9']) then
      Exit(False);
  Result := True;
end;

function TitleCase(const Text: string): string;
begin
  Result := LowerCase(Text);
  if Result <> '' then
    Result[1] := UpCase(Result[1]);
end;

function IsLanguageSubtag(const Text: string): Boolean;
begin
  Result := (Length(Text) in [2, 3, 5, 6, 7, 8]) and IsAsciiAlpha(Text);
end;

function IsScriptSubtag(const Text: string): Boolean;
begin
  Result := (Length(Text) = 4) and IsAsciiAlpha(Text);
end;

function IsRegionSubtag(const Text: string): Boolean;
begin
  Result := ((Length(Text) = 2) and IsAsciiAlpha(Text)) or ((Length(Text) = 3) and IsAsciiDigits(Text));
end;

function IsVariantSubtag(const Text: string): Boolean;
begin
  Result := (((Length(Text) >= 5) and (Length(Text) <= 8)) or
    ((Length(Text) = 4) and (Text[1] in ['0'..'9']))) and IsAsciiAlphanumeric(Text);
end;

function IsUnicodeTypeSequence(const Text: string): Boolean;
var
  Parts: TStringArray;
  Index: Integer;
begin
  if Text = '' then
    Exit(False);
  Parts := Text.Split(['-']);
  for Index := 0 to High(Parts) do
    if (Length(Parts[Index]) < 3) or (Length(Parts[Index]) > 8) or not IsAsciiAlphanumeric(Parts[Index]) then
      Exit(False);
  Result := True;
end;

function IsUnicodeKey(const Text: string): Boolean;
begin
  Result := (Length(Text) = 2) and IsAsciiAlphanumeric(Text) and (Text[2] in ['a'..'z', 'A'..'Z']);
end;

function IsTransformedKey(const Text: string): Boolean;
begin
  Result := (Length(Text) = 2) and (Text[1] in ['a'..'z', 'A'..'Z']) and (Text[2] in ['0'..'9']);
end;

function IsExtensionValue(const Text: string; Minimum: Integer): Boolean;
begin
  Result := (Length(Text) >= Minimum) and (Length(Text) <= 8) and IsAsciiAlphanumeric(Text);
end;

procedure AddString(var List: TStringArray; const Item: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Item;
end;

function HoldsString(const List: array of string; const Item: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index] = Item then
      Exit(True);
  Result := False;
end;

procedure AddKeyword(var Keywords: TLocaleKeywords; const Key, Value: string);
begin
  SetLength(Keywords, Length(Keywords) + 1);
  Keywords[High(Keywords)].Key := Key;
  Keywords[High(Keywords)].Value := Value;
end;

procedure ClearTag(out Tag: TLanguageTag);
begin
  Tag := Default(TLanguageTag);
end;

{ Parses language, script, region and variants from Parts[Index..];
  Index is left at the first part that is none of them. }
function ParseLanguageIdParts(const Parts: TStringArray; var Index: Integer; var Tag: TLanguageTag): Boolean;
var
  Variant: string;
begin
  Result := False;
  if (Index > High(Parts)) or not IsLanguageSubtag(Parts[Index]) then
    Exit;
  Tag.Language := LowerCase(Parts[Index]);
  Inc(Index);
  if (Index <= High(Parts)) and IsScriptSubtag(Parts[Index]) then
  begin
    Tag.Script := TitleCase(Parts[Index]);
    Inc(Index);
  end;
  if (Index <= High(Parts)) and IsRegionSubtag(Parts[Index]) then
  begin
    Tag.Region := UpperCase(Parts[Index]);
    Inc(Index);
  end;
  while (Index <= High(Parts)) and IsVariantSubtag(Parts[Index]) do
  begin
    Variant := LowerCase(Parts[Index]);
    if HoldsString(Tag.Variants, Variant) then
      Exit;
    AddString(TStringArray(Tag.Variants), Variant);
    Inc(Index);
  end;
  Result := True;
end;

function ParseUnicodeExtension(const Parts: TStringArray; var Index: Integer; var Tag: TLanguageTag): Boolean;
var
  Key, Value: string;
  Count: Integer;
begin
  Result := False;
  Count := 0;
  Tag.HasUnicodeExtension := True;
  while (Index <= High(Parts)) and (Length(Parts[Index]) >= 3) and IsExtensionValue(Parts[Index], 3) do
  begin
    AddString(TStringArray(Tag.Attributes), LowerCase(Parts[Index]));
    Inc(Index);
    Inc(Count);
  end;
  while (Index <= High(Parts)) and IsUnicodeKey(Parts[Index]) do
  begin
    Key := LowerCase(Parts[Index]);
    Inc(Index);
    Value := '';
    while (Index <= High(Parts)) and IsExtensionValue(Parts[Index], 3) do
    begin
      if Value <> '' then
        Value := Value + '-';
      Value := Value + LowerCase(Parts[Index]);
      Inc(Index);
    end;
    AddKeyword(Tag.Keywords, Key, Value);
    Inc(Count);
  end;
  Result := Count > 0;
end;

function ParseTransformedExtension(const Parts: TStringArray; var Index: Integer; var Tag: TLanguageTag): Boolean;
var
  Language: TLanguageTag;
  Key, Value: string;
  Count: Integer;
begin
  Result := False;
  Count := 0;
  Tag.HasTransformedExtension := True;
  if (Index <= High(Parts)) and IsLanguageSubtag(Parts[Index]) then
  begin
    ClearTag(Language);
    if not ParseLanguageIdParts(Parts, Index, Language) then
      Exit;
    Tag.TransformedLanguage := LowerCase(LanguageIdText(Language));
    Inc(Count);
  end;
  while (Index <= High(Parts)) and IsTransformedKey(Parts[Index]) do
  begin
    Key := LowerCase(Parts[Index]);
    Inc(Index);
    Value := '';
    while (Index <= High(Parts)) and IsExtensionValue(Parts[Index], 3) do
    begin
      if Value <> '' then
        Value := Value + '-';
      Value := Value + LowerCase(Parts[Index]);
      Inc(Index);
    end;
    if Value = '' then
      Exit;
    AddKeyword(Tag.TransformedFields, Key, Value);
    Inc(Count);
  end;
  Result := Count > 0;
end;

function ParseLanguageTag(const Text: string; out Tag: TLanguageTag): Boolean;
var
  Parts: TStringArray;
  Index, Start: Integer;
  Singleton: Char;
  Singletons: set of Char;
  Extension: string;
begin
  ClearTag(Tag);
  Result := False;
  if (Text = '') or (Text[1] = '-') or (Text[Length(Text)] = '-') or (Pos('--', Text) > 0) then
    Exit;
  Parts := Text.Split(['-']);
  for Index := 0 to High(Parts) do
    if (Parts[Index] = '') or (Length(Parts[Index]) > 8) or not IsAsciiAlphanumeric(Parts[Index]) then
      Exit;
  Index := 0;
  if not ParseLanguageIdParts(Parts, Index, Tag) then
    Exit;
  Singletons := [];
  while Index <= High(Parts) do
  begin
    if Length(Parts[Index]) <> 1 then
      Exit;
    Singleton := LowerCase(Parts[Index])[1];
    if Singleton in Singletons then
      Exit;
    Include(Singletons, Singleton);
    Inc(Index);
    case Singleton of
      'u':
        if not ParseUnicodeExtension(Parts, Index, Tag) then
          Exit;
      't':
        if not ParseTransformedExtension(Parts, Index, Tag) then
          Exit;
      'x':
        begin
          if Index > High(Parts) then
            Exit;
          Tag.PrivateUse := 'x';
          while Index <= High(Parts) do
          begin
            Tag.PrivateUse := Tag.PrivateUse + '-' + LowerCase(Parts[Index]);
            Inc(Index);
          end;
        end;
    else
      Start := Index;
      Extension := Singleton;
      while (Index <= High(Parts)) and IsExtensionValue(Parts[Index], 2) do
      begin
        Extension := Extension + '-' + LowerCase(Parts[Index]);
        Inc(Index);
      end;
      if Index = Start then
        Exit;
      AddString(TStringArray(Tag.OtherExtensions), Extension);
    end;
  end;
  Result := True;
end;

function ParseLanguageId(const Text: string; out Tag: TLanguageTag): Boolean;
var
  Parts: TStringArray;
  Index: Integer;
begin
  ClearTag(Tag);
  Result := False;
  if (Text = '') or (Text[1] = '-') or (Text[Length(Text)] = '-') or (Pos('--', Text) > 0) then
    Exit;
  Parts := Text.Split(['-']);
  for Index := 0 to High(Parts) do
    if (Length(Parts[Index]) > 8) or not IsAsciiAlphanumeric(Parts[Index]) then
      Exit;
  Index := 0;
  Result := ParseLanguageIdParts(Parts, Index, Tag) and (Index > High(Parts));
end;

{ Text }

function LanguageIdText(const Tag: TLanguageTag): string;
var
  Index: Integer;
begin
  Result := Tag.Language;
  if Tag.Script <> '' then
    Result := Result + '-' + Tag.Script;
  if Tag.Region <> '' then
    Result := Result + '-' + Tag.Region;
  for Index := 0 to High(Tag.Variants) do
    Result := Result + '-' + Tag.Variants[Index];
end;

function KeywordsText(const Keywords: TLocaleKeywords): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Keywords) do
  begin
    Result := Result + '-' + Keywords[Index].Key;
    if Keywords[Index].Value <> '' then
      Result := Result + '-' + Keywords[Index].Value;
  end;
end;

function LanguageTagText(const Tag: TLanguageTag): string;
var
  Extensions: array of string;
  Text: string;
  Index, Other: Integer;
begin
  Result := LanguageIdText(Tag);
  Extensions := nil;
  if Tag.HasUnicodeExtension and ((Length(Tag.Attributes) > 0) or (Length(Tag.Keywords) > 0)) then
  begin
    Text := 'u';
    for Index := 0 to High(Tag.Attributes) do
      Text := Text + '-' + Tag.Attributes[Index];
    Text := Text + KeywordsText(Tag.Keywords);
    AddString(TStringArray(Extensions), Text);
  end;
  if Tag.HasTransformedExtension and ((Tag.TransformedLanguage <> '') or (Length(Tag.TransformedFields) > 0)) then
  begin
    Text := 't';
    if Tag.TransformedLanguage <> '' then
      Text := Text + '-' + Tag.TransformedLanguage;
    Text := Text + KeywordsText(Tag.TransformedFields);
    AddString(TStringArray(Extensions), Text);
  end;
  for Index := 0 to High(Tag.OtherExtensions) do
    AddString(TStringArray(Extensions), Tag.OtherExtensions[Index]);
  { By singleton. }
  for Index := 1 to High(Extensions) do
  begin
    Other := Index;
    Text := Extensions[Index];
    while (Other > 0) and (Extensions[Other - 1][1] > Text[1]) do
    begin
      Extensions[Other] := Extensions[Other - 1];
      Dec(Other);
    end;
    Extensions[Other] := Text;
  end;
  for Index := 0 to High(Extensions) do
    Result := Result + '-' + Extensions[Index];
  if Tag.PrivateUse <> '' then
    Result := Result + '-' + Tag.PrivateUse;
end;

{ Keywords }

function FindKeyword(const Tag: TLanguageTag; const Key: string; out Value: string): Boolean;
var
  Index: Integer;
begin
  Value := '';
  for Index := 0 to High(Tag.Keywords) do
    if Tag.Keywords[Index].Key = Key then
    begin
      Value := Tag.Keywords[Index].Value;
      Exit(True);
    end;
  Result := False;
end;

procedure SetKeyword(var Tag: TLanguageTag; const Key, Value: string);
var
  Index: Integer;
begin
  Tag.HasUnicodeExtension := True;
  for Index := 0 to High(Tag.Keywords) do
    if Tag.Keywords[Index].Key = Key then
    begin
      Tag.Keywords[Index].Value := Value;
      Exit;
    end;
  AddKeyword(Tag.Keywords, Key, Value);
  SortKeywords(Tag.Keywords);
end;

procedure RemoveKeyword(var Tag: TLanguageTag; const Key: string);
var
  Index, Kept: Integer;
begin
  Kept := 0;
  for Index := 0 to High(Tag.Keywords) do
    if Tag.Keywords[Index].Key <> Key then
    begin
      Tag.Keywords[Kept] := Tag.Keywords[Index];
      Inc(Kept);
    end;
  SetLength(Tag.Keywords, Kept);
end;

procedure SortKeywords(var Keywords: TLocaleKeywords);
var
  Index, Other: Integer;
  Item: TLocaleKeyword;
begin
  for Index := 1 to High(Keywords) do
  begin
    Item := Keywords[Index];
    Other := Index;
    while (Other > 0) and (Keywords[Other - 1].Key > Item.Key) do
    begin
      Keywords[Other] := Keywords[Other - 1];
      Dec(Other);
    end;
    Keywords[Other] := Item;
  end;
end;

procedure SortStrings(var List: array of string);
var
  Index, Other: Integer;
  Item: string;
begin
  for Index := 1 to High(List) do
  begin
    Item := List[Index];
    Other := Index;
    while (Other > 0) and (List[Other - 1] > Item) do
    begin
      List[Other] := List[Other - 1];
      Dec(Other);
    end;
    List[Other] := Item;
  end;
end;

{ Likely subtags }

function LikelyFor(const Key: string; out Full: TLanguageTag): Boolean;
var
  Value: string;
begin
  Result := FindTableValue(LikelySubtags, Key, Value) and ParseLanguageId(Value, Full);
end;

{ The likely language, script and region of a language id; the lookup
  order of UTS #35 (language-script-region, language-region,
  language-script, language, then the same with "und"). }
function LookupLikely(const Language, Script, Region: string; out Full: TLanguageTag): Boolean;
var
  Lang: string;
begin
  Lang := Language;
  if Lang = '' then
    Lang := 'und';
  if (Script <> '') and (Region <> '') and LikelyFor(Lang + '-' + Script + '-' + Region, Full) then
    Exit(True);
  if (Region <> '') and LikelyFor(Lang + '-' + Region, Full) then
    Exit(True);
  if (Script <> '') and LikelyFor(Lang + '-' + Script, Full) then
    Exit(True);
  if LikelyFor(Lang, Full) then
    Exit(True);
  if Lang <> 'und' then
  begin
    if (Script <> '') and (Region <> '') and LikelyFor('und-' + Script + '-' + Region, Full) then
      Exit(True);
    if (Region <> '') and LikelyFor('und-' + Region, Full) then
      Exit(True);
    if (Script <> '') and LikelyFor('und-' + Script, Full) then
      Exit(True);
  end;
  Result := False;
end;

function MaximizeTag(var Tag: TLanguageTag): Boolean;
var
  Full: TLanguageTag;
begin
  Result := LookupLikely(Tag.Language, Tag.Script, Tag.Region, Full);
  if not Result then
    Exit;
  if (Tag.Language = 'und') or (Tag.Language = '') then
    Tag.Language := Full.Language;
  if Tag.Script = '' then
    Tag.Script := Full.Script;
  if Tag.Region = '' then
    Tag.Region := Full.Region;
end;

procedure MinimizeTag(var Tag: TLanguageTag);
var
  Maximal, Trial: TLanguageTag;

  function Same(const Candidate: TLanguageTag): Boolean;
  begin
    Result := (Candidate.Language = Maximal.Language) and (Candidate.Script = Maximal.Script) and
      (Candidate.Region = Maximal.Region);
  end;

  function TryWith(const Script, Region: string): Boolean;
  begin
    Trial := Maximal;
    Trial.Script := Script;
    Trial.Region := Region;
    MaximizeTag(Trial);
    Result := Same(Trial);
    if Result then
    begin
      Tag.Language := Maximal.Language;
      Tag.Script := Script;
      Tag.Region := Region;
    end;
  end;

begin
  Maximal := Tag;
  if not MaximizeTag(Maximal) then
    Exit;
  if TryWith('', '') then
    Exit;
  if TryWith('', Maximal.Region) then
    Exit;
  if TryWith(Maximal.Script, '') then
    Exit;
  Tag.Language := Maximal.Language;
  Tag.Script := Maximal.Script;
  Tag.Region := Maximal.Region;
end;

{ Canonicalization }

type
  TAliasRule = record
    Source: TLanguageTag;
    Target: TLanguageTag;
  end;

function ParseRule(Entry: PChar; out Rule: TAliasRule): Boolean;
var
  Key, Value: string;
begin
  SplitEntry(Entry, Key, Value);
  Result := ParseLanguageId(Key, Rule.Source) and ParseLanguageId(Value, Rule.Target);
end;

function RuleMatches(const Rule: TAliasRule; const Tag: TLanguageTag): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Rule.Source.Language <> 'und') and (Rule.Source.Language <> Tag.Language) then
    Exit;
  if (Rule.Source.Script <> '') and (Rule.Source.Script <> Tag.Script) then
    Exit;
  if (Rule.Source.Region <> '') and (Rule.Source.Region <> Tag.Region) then
    Exit;
  for Index := 0 to High(Rule.Source.Variants) do
    if not HoldsString(Tag.Variants, Rule.Source.Variants[Index]) then
      Exit;
  Result := True;
end;

{ Rules with more variants first, then with a region, a script, then a
  language that is not "und". }
function RuleRank(const Rule: TAliasRule): Integer;
begin
  Result := Length(Rule.Source.Variants) * 16;
  if Rule.Source.Region <> '' then
    Inc(Result, 4);
  if Rule.Source.Script <> '' then
    Inc(Result, 2);
  if Rule.Source.Language <> 'und' then
    Inc(Result);
end;

procedure ApplyRule(const Rule: TAliasRule; var Tag: TLanguageTag);
var
  Variants: array of string;
  Index: Integer;
begin
  if Rule.Target.Language <> 'und' then
    Tag.Language := Rule.Target.Language
  else if Rule.Source.Language <> 'und' then
    Tag.Language := 'und';
  if Rule.Source.Script <> '' then
    Tag.Script := Rule.Target.Script
  else if (Tag.Script = '') and (Rule.Target.Script <> '') then
    Tag.Script := Rule.Target.Script;
  if Rule.Source.Region <> '' then
    Tag.Region := Rule.Target.Region
  else if (Tag.Region = '') and (Rule.Target.Region <> '') then
    Tag.Region := Rule.Target.Region;
  Variants := nil;
  for Index := 0 to High(Tag.Variants) do
    if not HoldsString(Rule.Source.Variants, Tag.Variants[Index]) then
      AddString(TStringArray(Variants), Tag.Variants[Index]);
  for Index := 0 to High(Rule.Target.Variants) do
    if not HoldsString(Variants, Rule.Target.Variants[Index]) then
      AddString(TStringArray(Variants), Rule.Target.Variants[Index]);
  SortStrings(Variants);
  Tag.Variants := Variants;
end;

{ One replacement by the language rules; False when none applies. }
function ReplaceLanguage(var Tag: TLanguageTag): Boolean;
var
  Index, Best, BestRank: Integer;
  Rule, BestRule: TAliasRule;
  Value: string;
begin
  Best := -1;
  BestRank := -1;
  for Index := 0 to High(ComplexLanguageAliases) do
    if ParseRule(ComplexLanguageAliases[Index], Rule) and RuleMatches(Rule, Tag) and (RuleRank(Rule) > BestRank) then
    begin
      Best := Index;
      BestRank := RuleRank(Rule);
      BestRule := Rule;
    end;
  if Best >= 0 then
  begin
    ApplyRule(BestRule, Tag);
    Exit(True);
  end;
  if FindTableValue(LanguageAliases, Tag.Language, Value) and (Value <> Tag.Language) then
  begin
    Tag.Language := Value;
    Exit(True);
  end;
  Result := False;
end;

function ReplaceRegion(var Tag: TLanguageTag): Boolean;
var
  Value: string;
  Choices: TStringArray;
  Likely: TLanguageTag;
  Index: Integer;
begin
  Result := False;
  if (Tag.Region = '') or not FindTableValue(TerritoryAliases, Tag.Region, Value) then
    Exit;
  Choices := Value.Split([' ']);
  Value := Choices[0];
  if (Length(Choices) > 1) and LookupLikely(Tag.Language, Tag.Script, '', Likely) then
    for Index := 0 to High(Choices) do
      if Choices[Index] = Likely.Region then
      begin
        Value := Choices[Index];
        Break;
      end;
  if Value <> Tag.Region then
  begin
    Tag.Region := Value;
    Result := True;
  end;
end;

function ReplaceVariants(var Tag: TLanguageTag): Boolean;
var
  Index: Integer;
  Value: string;
begin
  Result := False;
  for Index := 0 to High(Tag.Variants) do
    if FindTableValue(VariantAliases, Tag.Variants[Index], Value) then
    begin
      Tag.Variants[Index] := Value;
      Result := True;
    end;
  if Result then
    SortStrings(Tag.Variants);
end;

procedure CanonicalizeLanguageId(var Tag: TLanguageTag);
var
  Rounds: Integer;
  Value: string;
  Changed: Boolean;
begin
  SortStrings(Tag.Variants);
  for Rounds := 1 to 16 do
  begin
    Changed := ReplaceLanguage(Tag);
    if (Tag.Script <> '') and FindTableValue(ScriptAliases, Tag.Script, Value) then
    begin
      Tag.Script := Value;
      Changed := True;
    end;
    Changed := ReplaceRegion(Tag) or Changed;
    Changed := ReplaceVariants(Tag) or Changed;
    if not Changed then
      Break;
  end;
end;

function CanonicalValue(const Key, Value: string): string;
var
  Replacement: string;
begin
  Result := Value;
  if FindTableValue(KeywordValueAliases, Key + ':' + Value, Replacement) then
    Result := Replacement;
  if ((Key = 'rg') or (Key = 'sd')) and FindTableValue(SubdivisionAliases, Result, Replacement) then
  begin
    if (Length(Replacement) = 2) and (Replacement[1] in ['A'..'Z']) then
      Result := LowerCase(Replacement) + 'zzzz'
    else
      Result := Replacement;
  end;
end;

procedure CanonicalizeKeywords(var Keywords: TLocaleKeywords; RemoveTrue: Boolean);
var
  Index, Kept, Other: Integer;
  Duplicate: Boolean;
begin
  Kept := 0;
  for Index := 0 to High(Keywords) do
  begin
    Duplicate := False;
    for Other := 0 to Kept - 1 do
      if Keywords[Other].Key = Keywords[Index].Key then
        Duplicate := True;
    if Duplicate then
      Continue;
    Keywords[Kept] := Keywords[Index];
    Keywords[Kept].Value := CanonicalValue(Keywords[Kept].Key, Keywords[Kept].Value);
    if RemoveTrue and (Keywords[Kept].Value = 'true') then
      Keywords[Kept].Value := '';
    Inc(Kept);
  end;
  SetLength(Keywords, Kept);
  SortKeywords(Keywords);
end;

procedure CanonicalizeLanguageTag(var Tag: TLanguageTag);
var
  Attributes: array of string;
  Index: Integer;
  Transformed: TLanguageTag;
begin
  CanonicalizeLanguageId(Tag);
  Attributes := nil;
  for Index := 0 to High(Tag.Attributes) do
    if not HoldsString(Attributes, Tag.Attributes[Index]) then
      AddString(TStringArray(Attributes), Tag.Attributes[Index]);
  SortStrings(Attributes);
  Tag.Attributes := Attributes;
  CanonicalizeKeywords(Tag.Keywords, True);
  if Tag.TransformedLanguage <> '' then
    if ParseLanguageId(Tag.TransformedLanguage, Transformed) then
    begin
      CanonicalizeLanguageId(Transformed);
      Tag.TransformedLanguage := LowerCase(LanguageIdText(Transformed));
    end;
  CanonicalizeKeywords(Tag.TransformedFields, False);
end;

function CanonicalizeTagText(const Text: string; out Canonical: string): Boolean;
var
  Tag: TLanguageTag;
begin
  Canonical := '';
  Result := ParseLanguageTag(Text, Tag);
  if not Result then
    Exit;
  CanonicalizeLanguageTag(Tag);
  Canonical := LanguageTagText(Tag);
end;

end.
