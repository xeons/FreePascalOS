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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  A parsed network filter put into the image (uBO's compileToFilter):
  a record for it, and an entry in a table under each category it
  belongs to - one per type it names (one for all network types when
  it names them all), the important ones under the block realm too.

    pure hostnames without options  host table, by the hostname
    "*$domain=a|b" and the like     origin table, one record per
                                    document hostname
    the rest                        token table, by the best token of
                                    the pattern (or none)

  "$redirect=" is a block filter and a "$redirect-rule=" filter.
}
unit ContentBlocking.NetworkCompiler;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.NetworkFilters,
  ContentBlocking.ImageBuilder,
  ContentBlocking.StringSets;

{ "$badfilter" works as in uBO, on the units a filter compiles into: one
  per request type it names (with its party), and for "*$domain=a|b"
  one per site too. A bad filter cancels the units of others that it
  shares, so "*$image,css,domain=a.com,badfilter" leaves the script part
  of "*$image,script,css,domain=a.com|b.com" and all of b.com. }
procedure AddBadFilterUnits(BadUnits: TStringSet; Filter: TNetworkFilter);
{ Returns False when bad filters cancelled every unit. BadUnits may be
  nil. }
function CompileNetworkFilter(Builder: TImageBuilder; Filter: TNetworkFilter; ListNumber: Word; Trusted: Boolean;
  BadUnits: TStringSet): Boolean;

implementation

uses
  SysUtils,
  ContentBlocking.RequestTypes,
  ContentBlocking.Hashing,
  ContentBlocking.ImageFormat,
  ContentBlocking.TokenChoice,
  ContentBlocking.RegexFilters,
  ContentBlocking.NetworkMatcher;

function JoinList(const Items: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Items) do
    Result := Result + Items[Index] + '|';
end;

{ What a filter's units share apart from their category (and their site
  for a just-origin filter). }
function UnitShape(constref Filter: TNetworkFilter; JustOrigin: Boolean): string;
begin
  Result := Format('%d %d %d %d %d %d %d %d %d %d', [Ord(Filter.IsException), Ord(Filter.Important),
    Filter.NotTypeBits, Filter.Anchor, Ord(Filter.Flavor), Filter.MethodBits, Filter.NotMethodBits,
    Filter.StrictParty, Ord(Filter.Modifier), Ord(Filter.MatchCase)]) + #9 + Filter.Pattern + #9 +
    JoinList(Filter.ToDomains) + #9 + JoinList(Filter.DenyAllow) + #9 + Filter.ModifierValue + #9 + Filter.HeaderSpec;
  if not JustOrigin then
    Result := Result + #9 + JoinList(Filter.FromDomains);
end;

function UnitKey(const Shape: string; Category: LongWord; const Site: string): string;
begin
  Result := IntToStr(Category) + #9 + Site + #9 + Shape;
end;

type
  TCategoryList = record
    Items: array[0..40] of LongWord;
    Count: Integer;
  end;

procedure AddCategory(var List: TCategoryList; Category: LongWord);
begin
  List.Items[List.Count] := Category;
  Inc(List.Count);
end;

{ The categories of a filter (uBO's compileToAtomicFilter). }
procedure CategoriesOf(Base, TypeBits: LongWord; out List: TCategoryList);
var
  Offset: Integer;
begin
  List.Count := 0;
  if TypeBits = 0 then
  begin
    AddCategory(List, Base);
    Exit;
  end;
  if (TypeBits and AllNetworkTypeBits) = AllNetworkTypeBits then
  begin
    AddCategory(List, Base);
    TypeBits := TypeBits and not AllNetworkTypeBits;
  end;
  Offset := 1;
  while TypeBits <> 0 do
  begin
    if (TypeBits and 1) <> 0 then
      AddCategory(List, Base or (LongWord(Offset) shl TypeRealmOffset));
    Inc(Offset);
    TypeBits := TypeBits shr 1;
  end;
end;

function IsJustOrigin(constref Filter: TNetworkFilter): Boolean;
var
  Index: Integer;
  Pattern: string;
begin
  Result := False;
  if (Filter.OptionUnits <> UnitFrom) or (Filter.Flavor = PatternRegex) then
    Exit;
  for Index := 0 to High(Filter.FromDomains) do
    if (Pos('/', Filter.FromDomains[Index]) > 0) or (Pos('~', Filter.FromDomains[Index]) > 0) then
      Exit;
  if Filter.Pattern = '*' then
    Exit(True);
  if Filter.Anchor <> AnchorLeft then
    Exit;
  Pattern := Filter.Pattern;
  Result := (Pattern = 'http:') or (Pattern = 'https:') or (Pattern = 'http*:') or (Pattern = 'http://') or
    (Pattern = 'https://') or (Pattern = 'http*://');
end;

{ "$domain=" names sites and no "~site" or regex. }
function HasOnlySiteHits(constref Filter: TNetworkFilter): Boolean;
var
  Index: Integer;
begin
  Result := Length(Filter.FromDomains) > 0;
  for Index := 0 to High(Filter.FromDomains) do
    if (Pos('/', Filter.FromDomains[Index]) > 0) or (Filter.FromDomains[Index][1] = '~') then
      Exit(False);
end;

function ModifierFlags(constref Filter: TNetworkFilter): LongWord;
begin
  Result := 0;
  if Filter.IsException then
    Result := Result or FilterAllow or FilterException;
  if Filter.Important then
    Result := Result or FilterImportant;
  if Filter.MatchCase then
    Result := Result or FilterMatchCase;
  if Filter.NotTypeBits <> 0 then
    Result := Result or FilterHasNotTypes;
  if Filter.TrustedSource then
    Result := Result or FilterTrustedSource;
end;

procedure FillRecordOptions(Builder: TImageBuilder; constref Filter: TNetworkFilter; var Rec: TImageFilter;
  ListNumber: Word);
var
  Extra: TImageFilterExtra;
begin
  Extra := Default(TImageFilterExtra);
  Extra.NotTypeBits := Filter.NotTypeBits;
  Extra.MethodBits := Filter.MethodBits;
  Extra.NotMethodBits := Filter.NotMethodBits;
  Extra.ToList := Builder.AddDomainList(Filter.ToDomains);
  Extra.DenyAllowList := Builder.AddDomainList(Filter.DenyAllow);
  Extra.Modifier := Builder.AddString(Filter.ModifierValue);
  Extra.Header := Builder.AddString(Filter.HeaderSpec);
  Rec.Extra := Builder.AddFilterExtra(Extra);
  if Filter.StrictParty > 0 then
    Rec.Flags := Rec.Flags or (1 shl FilterStrictShift)
  else if Filter.StrictParty < 0 then
    Rec.Flags := Rec.Flags or (2 shl FilterStrictShift);
  Rec.Flags := Rec.Flags or (LongWord(Ord(Filter.Modifier)) shl FilterModifierShift);
  Rec.ListNumber := ListNumber;
  Rec.FromList := Builder.AddDomainList(Filter.FromDomains);
  Rec.Raw := Builder.AddLongString(Filter.Raw);
end;

function BaseCategory(constref Filter: TNetworkFilter): LongWord;
begin
  if Filter.IsException then
    Result := AllowRealm
  else if Filter.Important then
    Result := BlockImportantRealm
  else
    Result := BlockRealm;
  Result := Result or Filter.Party;
  if (Filter.OptionUnits and UnitHeader) <> 0 then
    Result := Result or HeadersRealm;
  if Filter.Modifier <> ModifierNone then
    Result := (Result and not ActionRealmMask) or ModifierRealm(Filter.Modifier);
end;

function EmitFilter(Builder: TImageBuilder; constref Filter: TNetworkFilter; ListNumber: Word;
  BadUnits: TStringSet): Boolean;
var
  Rec: TImageFilter;
  Number, Hash, Category: LongWord;
  Categories: TCategoryList;
  Index, DomainIndex, TokenStart: Integer;
  Token, Pattern, Hostname: string;
  HasToken: Boolean;
  Base: LongWord;
  Kind: LongWord;
  JustOrigin: Boolean;
  Shape: string;
  Live: array[0..40] of Boolean;
  LiveCount: Integer;

  function IsBad(Category: LongWord; const Site: string): Boolean;
  begin
    Result := (BadUnits <> nil) and (BadUnits.Count > 0) and BadUnits.Contains(UnitKey(Shape, Category, Site));
  end;

  procedure AddAtom(Category: LongWord; Key: QWord; Table: Integer);
  begin
    case Table of
      0: Builder.AddTokenAtom(Key, Number);
      1: Builder.AddHostAtom(Key, Number);
      2: Builder.AddOriginAtom(Key, Number);
    end;
  end;

begin
  Result := False;
  Base := BaseCategory(Filter);
  CategoriesOf(Base, Filter.TypeBits, Categories);
  JustOrigin := not ((Filter.Flavor = PatternHostname) and (Filter.OptionUnits = 0)) and IsJustOrigin(Filter);
  Shape := UnitShape(Filter, JustOrigin);
  LiveCount := 0;
  for Index := 0 to Categories.Count - 1 do
  begin
    Live[Index] := JustOrigin or not IsBad(Categories.Items[Index], '');
    if Live[Index] then
      Inc(LiveCount);
  end;
  if LiveCount = 0 then
    Exit;
  Result := True;
  Rec := Default(TImageFilter);
  Rec.Flags := ModifierFlags(Filter);
  { Pure hostnames: the host table, whose key (the hostname's hash) is
    the whole test; a small record says what the filter does. }
  if (Filter.Flavor = PatternHostname) and (Filter.OptionUnits = 0) then
  begin
    Number := Builder.AddHostRecord(Rec.Flags and (FilterAllow or FilterImportant), ListNumber);
    Builder.MarkPresent(HashString64(Filter.Pattern));
    for Index := 0 to Categories.Count - 1 do
    begin
      if not Live[Index] then
        Continue;
      Builder.AddHostAtom(CategoryKey(Categories.Items[Index], HashString64(Filter.Pattern)), Number);
      if (Categories.Items[Index] and ActionRealmMask) = BlockImportantRealm then
        Builder.AddHostAtom(CategoryKey(Categories.Items[Index] and not ImportantRealm, HashString64(Filter.Pattern)),
          Number);
    end;
    Exit;
  end;
  { "*$domain=a.com|b.com": a record per hostname, found by it. }
  if JustOrigin then
  begin
    Result := False;
    Pattern := Filter.Pattern;
    if (Pattern = '*') or (Copy(Pattern, 1, 5) = 'http*') then
      Hash := AnyTokenHash
    else if Copy(Pattern, 1, 5) = 'https' then
      Hash := AnyHttpsTokenHash
    else
      Hash := AnyHttpTokenHash;
    for DomainIndex := 0 to High(Filter.FromDomains) do
    begin
      Hostname := Filter.FromDomains[DomainIndex];
      LiveCount := 0;
      for Index := 0 to Categories.Count - 1 do
      begin
        Live[Index] := not IsBad(Categories.Items[Index], Hostname);
        if Live[Index] then
          Inc(LiveCount);
      end;
      if LiveCount = 0 then
        Continue;
      Result := True;
      Rec := Default(TImageFilter);
      Rec.Flags := ModifierFlags(Filter) or (KindAny shl FilterKindShift);
      Rec.ListNumber := ListNumber;
      Rec.Raw := Builder.AddLongString(Filter.Raw);
      Rec.Pattern := Builder.AddStringWithin(Hostname, Rec.Raw, Filter.Raw);
      Number := Builder.AddFilter(Rec);
      Builder.MarkPresent(HashString64(Hostname));
      for Index := 0 to Categories.Count - 1 do
      begin
        if not Live[Index] then
          Continue;
        Category := Categories.Items[Index];
        Builder.AddOriginAtom(OriginKey(Category, Hash, HashString64(Hostname)), Number);
        if (Category and ActionRealmMask) = BlockImportantRealm then
          Builder.AddOriginAtom(OriginKey(Category and not ImportantRealm, Hash, HashString64(Hostname)), Number);
      end;
    end;
    Exit;
  end;
  { The token. }
  Pattern := Filter.Pattern;
  TokenStart := 0;
  Token := '';
  if Filter.Flavor = PatternRegex then
    HasToken := TokenFromRegex(Pattern, Token)
  else if Pattern = '*' then
  begin
    HasToken := False;
    if (Filter.Modifier = ModifierRemoveParam) and (Filter.ModifierValue <> '') and
       (Filter.ModifierValue <> '*') and (Filter.ModifierValue[1] <> '~') and (Filter.ModifierValue[1] <> '/') and
       (Filter.ModifierValue[1] <> '|') then
    begin
      HasToken := BestTokenOfPattern(LowerAscii(Filter.ModifierValue), Token, TokenStart);
      TokenStart := 0;
    end;
  end
  else
    HasToken := BestTokenOfPattern(Pattern, Token, TokenStart);
  if HasToken then
    Hash := TokenHash(Token)
  else
    Hash := NoTokenHash;
  { The pattern's kind. }
  if Filter.Flavor = PatternRegex then
    Kind := KindRegex
  else if Pattern = '*' then
    Kind := KindAny
  else if not HasToken then
    Kind := KindGeneric
  else if Pos('*', Pattern) = 0 then
  begin
    Index := Pos('^', Pattern);
    if Index = 0 then
      Kind := KindPlain
    else if Index = Length(Pattern) then
    begin
      Kind := KindPlain;
      Delete(Pattern, Length(Pattern), 1);
      Rec.Flags := Rec.Flags or FilterTrailingSeparator;
    end
    else
      Kind := KindGeneric;
  end
  else
    Kind := KindGeneric;
  Rec.Flags := Rec.Flags or (Kind shl FilterKindShift);
  if Kind in [KindPlain, KindGeneric] then
  begin
    if (Filter.Anchor and AnchorHostname) <> 0 then
    begin
      Rec.Flags := Rec.Flags or FilterAnchorHostname;
      if (Kind = KindPlain) and (Filter.Flavor = PatternHostname) then
        Rec.Flags := Rec.Flags or FilterHostnameExact;
    end
    else if (Filter.Anchor and AnchorLeft) <> 0 then
      Rec.Flags := Rec.Flags or FilterAnchorLeft;
    if (Filter.Anchor and AnchorRight) <> 0 then
      Rec.Flags := Rec.Flags or FilterAnchorRight;
  end;
  FillRecordOptions(Builder, Filter, Rec, ListNumber);
  Rec.Pattern := Builder.AddStringWithin(Pattern, Rec.Raw, Filter.Raw);
  if HasToken and (Kind = KindPlain) then
    Rec.TokenStart := TokenStart - 1
  else
    Rec.TokenStart := 0;
  Number := Builder.AddFilter(Rec);
  { Without a token, a filter for some sites only is found by them
    rather than tried on every request. }
  if not HasToken and HasOnlySiteHits(Filter) then
  begin
    for Index := 0 to Categories.Count - 1 do
    begin
      if not Live[Index] then
        Continue;
      Category := Categories.Items[Index];
      for DomainIndex := 0 to High(Filter.FromDomains) do
      begin
        Builder.MarkPresent(HashString64(Filter.FromDomains[DomainIndex]));
        Builder.AddOriginAtom(OriginKey(Category, SiteIndexedTokenHash,
          HashString64(Filter.FromDomains[DomainIndex])), Number);
        if (Filter.Modifier = ModifierNone) and ((Category and ActionRealmMask) = BlockImportantRealm) then
          Builder.AddOriginAtom(OriginKey(Category and not ImportantRealm, SiteIndexedTokenHash,
            HashString64(Filter.FromDomains[DomainIndex])), Number);
      end;
    end;
    Exit;
  end;
  if HasToken then
    Builder.MarkPresent(Hash);
  for Index := 0 to Categories.Count - 1 do
  begin
    if not Live[Index] then
      Continue;
    Category := Categories.Items[Index];
    AddAtom(Category, TokenKey(Category, Hash), 0);
    if (Filter.Modifier = ModifierNone) and ((Category and ActionRealmMask) = BlockImportantRealm) then
      AddAtom(Category, TokenKey(Category and not ImportantRealm, Hash), 0);
  end;
end;

{ "$redirect=" is a block filter and a "$redirect-rule=" one. }
function SplitRedirect(var Filter: TNetworkFilter; out BlockPart: TNetworkFilter): Boolean;
begin
  Result := Filter.Modifier = ModifierRedirect;
  if not Result then
    Exit;
  BlockPart := Filter;
  BlockPart.Modifier := ModifierNone;
  BlockPart.ModifierValue := '';
  BlockPart.OptionUnits := BlockPart.OptionUnits and not UnitModify;
  Filter.Modifier := ModifierRedirectRule;
end;

procedure AddUnitsOf(BadUnits: TStringSet; constref Filter: TNetworkFilter);
var
  Categories: TCategoryList;
  JustOrigin: Boolean;
  Shape: string;
  Index, DomainIndex: Integer;
begin
  CategoriesOf(BaseCategory(Filter), Filter.TypeBits, Categories);
  JustOrigin := not ((Filter.Flavor = PatternHostname) and (Filter.OptionUnits = 0)) and IsJustOrigin(Filter);
  Shape := UnitShape(Filter, JustOrigin);
  for Index := 0 to Categories.Count - 1 do
    if JustOrigin then
    begin
      for DomainIndex := 0 to High(Filter.FromDomains) do
        BadUnits.Add(UnitKey(Shape, Categories.Items[Index], Filter.FromDomains[DomainIndex]));
    end
    else
      BadUnits.Add(UnitKey(Shape, Categories.Items[Index], ''));
end;

procedure AddBadFilterUnits(BadUnits: TStringSet; Filter: TNetworkFilter);
var
  BlockPart: TNetworkFilter;
begin
  Filter.BadFilter := False;
  if SplitRedirect(Filter, BlockPart) then
    AddUnitsOf(BadUnits, BlockPart);
  AddUnitsOf(BadUnits, Filter);
end;

function CompileNetworkFilter(Builder: TImageBuilder; Filter: TNetworkFilter; ListNumber: Word; Trusted: Boolean;
  BadUnits: TStringSet): Boolean;
var
  BlockPart: TNetworkFilter;
begin
  Result := False;
  { uBO's trusted-only options: "$replace=", "$urlskip=", "$uritransform="
    from a list that is not trusted are dropped (their exceptions stay). }
  if not Trusted and not Filter.IsException and
     (Filter.Modifier in [ModifierReplace, ModifierUrlSkip, ModifierUrlTransform]) then
    Exit;
  Filter.TrustedSource := Trusted;
  if SplitRedirect(Filter, BlockPart) then
    Result := EmitFilter(Builder, BlockPart, ListNumber, BadUnits);
  if EmitFilter(Builder, Filter, ListNumber, BadUnits) then
    Result := True;
end;

end.
