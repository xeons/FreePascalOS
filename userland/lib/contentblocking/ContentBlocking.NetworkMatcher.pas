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
  The static network filters of an image matched against a request
  (uBO's matchRequest): the block realm first; when a block filter
  matched and was not important, the allow realm; when an exception
  matched, the important block filters, which override it.

  A realm is looked up under four categories: the realm alone (filters
  for any type and party), with the request's type, with its party,
  and with both - except for behaviour types (popups, the document,
  the hiding switches), which only filters naming them apply to. In
  each, the pure hostname filters are found by the hashes of the
  request's hostname and its parent domains, the others by the URL's
  tokens (then "*$domain=" filters by the document's hostname, then
  filters without a token).
}
unit ContentBlocking.NetworkMatcher;

{$mode objfpc}
{$H+}
{$R-}{$Q-}

interface

uses
  ContentBlocking.RequestTypes,
  ContentBlocking.ImageFormat,
  ContentBlocking.Images,
  ContentBlocking.RequestDetails,
  ContentBlocking.RegexFilters;

type
  TMatchOutcome = (MatchNone, MatchBlock, MatchAllow);
  TLongWordArray = array of LongWord;

  TNetworkMatcher = class
  private
    FImage: TFilterImage;
    { Compiled regexes, by filter number (created when first needed). }
    FRegexes: array of TCompiledRegex;
    FDomainRegexes: array of record
      Offset: LongWord;
      Regex: TCompiledRegex;
    end;
    FLastFilter: LongWord;
    FLastImportant: Boolean;
    FLastFound: Boolean;
    { The last match was a pure hostname filter: its hostname and list
      (it has no filter record). }
    FLastIsHost: Boolean;
    FLastHostname: string;
    FLastHostList: Word;
    FLastHostAllow: Boolean;
    { The response headers while MatchHeaders runs. }
    FHeadersKnown: Boolean;
    FHeaderNames, FHeaderValues: array of string;
    function HeaderSpecPasses(const Spec: string): Boolean;
    function RegexOf(Number: LongWord; Filter: PImageFilter): TCompiledRegex;
    function DomainRegexOf(EntryOffset: LongWord; Entry: PImageDomainEntry): TCompiledRegex;
    function EntryMatches(EntryOffset: LongWord; Entry: PImageDomainEntry; const Hostname: string;
      constref Hosts, Entities: TSuffixHashes; const Entity: string): Boolean;
    function DomainListPasses(ListOffset: LongWord; const Hostname, Entity: string;
      constref Hosts, Entities: TSuffixHashes): Boolean;
    function DenyAllowPasses(ListOffset: LongWord; var Details: TRequestDetails): Boolean;
    function PatternMatches(Number: LongWord; Filter: PImageFilter; var Details: TRequestDetails;
      TokenPosition: Integer): Boolean;
    function OptionsPass(Filter: PImageFilter; var Details: TRequestDetails): Boolean;
    function TryList(constref Items: TSlotItems; var Details: TRequestDetails; TokenPosition: Integer): Boolean;
    function TryHostList(constref Items: TSlotItems; var Details: TRequestDetails; SuffixIndex: Integer): Boolean;
    function TryOriginList(constref Items: TSlotItems; var Details: TRequestDetails; const Hostname: string;
      Start: Integer): Boolean;
    function RealmMatches(Realm: LongWord; var Details: TRequestDetails): Boolean;
  public
    constructor Create(Image: TFilterImage);
    destructor Destroy; override;
    { 0/1/2 as uBO: no filter, blocked, excepted. }
    function MatchRequest(var Details: TRequestDetails): TMatchOutcome;
    { An exception filter applies to the request (whatever blocks it):
      with RequestMainFrame, RequestGenericHide or RequestSpecificHide
      for a document's URL, uBO's "$document", "$generichide" and
      "$specifichide" (or "$elemhide": both) exceptions. }
    function MatchesException(var Details: TRequestDetails): Boolean;
    { Every filter of a realm (a modifier's) that applies to the request,
      for the modifier lookups. }
    function CollectRealm(Realm: LongWord; var Details: TRequestDetails; out Numbers: TLongWordArray): Boolean;
    { uBO's matchHeaders: the "$header=" filters against a response's
      headers (block, then exceptions, then important ones). }
    function MatchHeaders(var Details: TRequestDetails; const Names, Values: array of string): TMatchOutcome;
    { The filter that decided the last match, and whether it was
      important. }
    property LastFilter: LongWord read FLastFilter;
    { The text of the filter that decided the last match ('' for none). }
    function LastFilterText: string;
    { The list that filter came from. }
    function LastListNumber: Integer;
    { A pure hostname filter decided it (LastFilter is not a filter's
      number then). }
    property LastIsHost: Boolean read FLastIsHost;
    property LastImportant: Boolean read FLastImportant;
    property LastFound: Boolean read FLastFound;
    property Image: TFilterImage read FImage;
  end;

function TokenKey(Category, Hash: LongWord): QWord; inline;
function OriginKey(Category, TokenHash: LongWord; HostnameHash: QWord): QWord; inline;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing,
  ContentBlocking.Hostnames,
  ContentBlocking.NetworkFilters,
  ContentBlocking.PatternMatching;

{ A "$header=" value as uBO compiles it: /regex/ with its flags, or a
  pattern where * and ? are wildcards, case-insensitive. }
function HeaderValueRegex(const Wanted: string): TCompiledRegex;
var
  Index: Integer;
  Source: string;
begin
  if (Length(Wanted) > 2) and (Wanted[1] = '/') then
  begin
    if Wanted[Length(Wanted)] = '/' then
      Exit(TCompiledRegex.Compile(Copy(Wanted, 2, Length(Wanted) - 2), False));
    if (Wanted[Length(Wanted)] = 'i') and (Wanted[Length(Wanted) - 1] = '/') then
      Exit(TCompiledRegex.Compile(Copy(Wanted, 2, Length(Wanted) - 3), True));
  end;
  Source := '';
  for Index := 1 to Length(Wanted) do
    case Wanted[Index] of
      '*': Source := Source + '.*';
      '?': Source := Source + '.?';
      '.', '+', '^', '$', '{', '}', '(', ')', '|', '[', ']', #92, '/': Source := Source + #92 + Wanted[Index];
    else
      Source := Source + Wanted[Index];
    end;
  Result := TCompiledRegex.Compile(Source, True);
end;

function TokenKey(Category, Hash: LongWord): QWord;
begin
  Result := (QWord(Category + 1) shl 32) or Hash;
end;

function OriginKey(Category, TokenHash: LongWord; HostnameHash: QWord): QWord;
begin
    { The special token hashes differ only in their top four bits; the
    realm bits stay below bit 16. }
  Result := CategoryKey(Category or ((TokenHash shr 28) shl 16), HostnameHash);
end;

constructor TNetworkMatcher.Create(Image: TFilterImage);
begin
  inherited Create;
  FImage := Image;
  SetLength(FRegexes, Image.Header^.FilterCount);
end;

destructor TNetworkMatcher.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FRegexes) do
    FRegexes[Index].Free;
  for Index := 0 to High(FDomainRegexes) do
    FDomainRegexes[Index].Regex.Free;
  inherited Destroy;
end;

function TNetworkMatcher.RegexOf(Number: LongWord; Filter: PImageFilter): TCompiledRegex;
begin
  Result := FRegexes[Number];
  if Result = nil then
  begin
    Result := TCompiledRegex.Compile(FImage.Text(Filter^.Pattern), (Filter^.Flags and FilterMatchCase) = 0);
    FRegexes[Number] := Result;
  end;
end;

function TNetworkMatcher.DomainRegexOf(EntryOffset: LongWord; Entry: PImageDomainEntry): TCompiledRegex;
var
  Index: Integer;
begin
  for Index := 0 to High(FDomainRegexes) do
    if FDomainRegexes[Index].Offset = EntryOffset then
      Exit(FDomainRegexes[Index].Regex);
  Result := TCompiledRegex.Compile(FImage.Text(Entry^.Text), True);
  Index := Length(FDomainRegexes);
  SetLength(FDomainRegexes, Index + 1);
  FDomainRegexes[Index].Offset := EntryOffset;
  FDomainRegexes[Index].Regex := Result;
end;

function SuffixEquals(Image: TFilterImage; constref Text: TImageString; const Hostname: string;
  Start: Integer): Boolean; inline;
begin
  Result := (LongInt(Text.Length) = Length(Hostname) - Start + 1) and
    (CompareByte(Image.TextPointer(Text)^, Hostname[Start], Text.Length) = 0);
end;

function TNetworkMatcher.EntryMatches(EntryOffset: LongWord; Entry: PImageDomainEntry; const Hostname: string;
  constref Hosts, Entities: TSuffixHashes; const Entity: string): Boolean;
var
  Index: Integer;
  Regex: TCompiledRegex;
begin
  case Entry^.Kind of
    DomainKindHostname:
      for Index := 0 to Hosts.Count - 1 do
        if (Hosts.Hashes[Index] = Entry^.Hash) and SuffixEquals(FImage, Entry^.Text, Hostname, Hosts.Starts[Index]) then
          Exit(True);
    DomainKindEntity:
      for Index := 0 to Entities.Count - 1 do
        if (Entities.Hashes[Index] = Entry^.Hash) and
           SuffixEquals(FImage, Entry^.Text, Entity, Entities.Starts[Index]) then
          Exit(True);
    DomainKindRegex:
      begin
        Regex := DomainRegexOf(EntryOffset, Entry);
        Exit((Regex <> nil) and Regex.Test(Hostname));
      end;
  end;
  Result := False;
end;

function TNetworkMatcher.DomainListPasses(ListOffset: LongWord; const Hostname, Entity: string;
  constref Hosts, Entities: TSuffixHashes): Boolean;
var
  Head: PImageDomainListHead;
  Entry: PImageDomainEntry;
  Index: Int64;
  HasHits, Hit: Boolean;
begin
  Head := FImage.DomainListHead(ListOffset);
  if Head = nil then
    Exit(True);
  HasHits := False;
  Hit := False;
  for Index := 0 to Int64(Head^.Count) - 1 do
  begin
    Entry := FImage.DomainEntry(ListOffset, Index);
    if Entry^.Negated <> 0 then
    begin
      if EntryMatches(ListOffset + Index, Entry, Hostname, Hosts, Entities, Entity) then
        Exit(False);
    end
    else
    begin
      HasHits := True;
      if not Hit and EntryMatches(ListOffset + Index, Entry, Hostname, Hosts, Entities, Entity) then
        Hit := True;
    end;
  end;
  Result := Hit or not HasHits;
end;

function TNetworkMatcher.DenyAllowPasses(ListOffset: LongWord; var Details: TRequestDetails): Boolean;
var
  Head: PImageDomainListHead;
  Index: Int64;
begin
  Head := FImage.DomainListHead(ListOffset);
  if Head = nil then
    Exit(True);
  for Index := 0 to Int64(Head^.Count) - 1 do
    if EntryMatches(ListOffset + Index, FImage.DomainEntry(ListOffset, Index), Details.Hostname,
       Details.HostSuffixes, Details.EntitySuffixes, Details.Entity) then
      Exit(False);
  Result := True;
end;

function TNetworkMatcher.PatternMatches(Number: LongWord; Filter: PImageFilter; var Details: TRequestDetails;
  TokenPosition: Integer): Boolean;
var
  Url: PChar;
  UrlCount, Left, Right, PatternCount: Integer;
  Flags: LongWord;
  Anchor: Byte;
  Regex: TCompiledRegex;
begin
  Flags := Filter^.Flags;
  if (Flags and FilterMatchCase) <> 0 then
    Url := PChar(Details.Url)
  else
    Url := PChar(Details.LowerUrl);
  UrlCount := Length(Details.Url);
  PatternCount := Filter^.Pattern.Length;
  case (Flags and FilterKindMask) shr FilterKindShift of
    KindAny:
      Exit(True);
    KindPlain:
      begin
        Left := TokenPosition - Filter^.TokenStart;
        if (TokenPosition < 0) or (Left < 0) or (Left + PatternCount > UrlCount) then
          Exit(False);
        if CompareByte(Url[Left], FImage.TextPointer(Filter^.Pattern)^, PatternCount) <> 0 then
          Exit(False);
        Right := Left + PatternCount;
        if (Flags and FilterAnchorHostname) <> 0 then
        begin
          if (Details.HostStart < 0) or (Left >= Details.HostEnd) then
            Exit(False);
          if (Left <> Details.HostStart) and ((Left < Details.HostStart) or (Url[Left - 1] <> '.')) then
            Exit(False);
          if ((Flags and FilterHostnameExact) <> 0) and (Right <> Details.HostEnd) then
            Exit(False);
        end
        else if ((Flags and FilterAnchorLeft) <> 0) and (Left <> 0) then
          Exit(False);
        if (Flags and FilterTrailingSeparator) <> 0 then
        begin
          if (Right < UrlCount) and not IsSeparatorChar(Url[Right]) then
            Exit(False);
          if Right < UrlCount then
            Inc(Right);
        end;
        if ((Flags and FilterAnchorRight) <> 0) and (Right <> UrlCount) then
          Exit(False);
        Result := True;
      end;
    KindGeneric:
      begin
        Anchor := 0;
        if (Flags and FilterAnchorHostname) <> 0 then
          Anchor := Anchor or AnchorHostname;
        if (Flags and FilterAnchorLeft) <> 0 then
          Anchor := Anchor or AnchorLeft;
        if (Flags and FilterAnchorRight) <> 0 then
          Anchor := Anchor or AnchorRight;
        Result := GenericPatternMatches(Url, UrlCount, FImage.TextPointer(Filter^.Pattern), PatternCount, Anchor);
      end;
    KindRegex:
      begin
        Regex := RegexOf(Number, Filter);
        Result := (Regex <> nil) and Regex.Test(Details.Url);
      end;
  else
    Result := False;
  end;
end;

function TNetworkMatcher.OptionsPass(Filter: PImageFilter; var Details: TRequestDetails): Boolean;
var
  Extra: PImageFilterExtra;
  Strict: LongWord;
begin
  Strict := Filter^.Flags and FilterStrictMask;
  if Strict <> 0 then
    if (Strict shr FilterStrictShift) = 1 then
    begin
      if Details.Hostname <> Details.DocumentHostname then
        Exit(False);
    end
    else if Details.Hostname = Details.DocumentHostname then
      Exit(False);
  if (Filter^.FromList <> 0) and not DomainListPasses(Filter^.FromList, Details.DocumentHostname,
     Details.DocumentEntity, Details.DocumentSuffixes, Details.DocumentEntitySuffixes) then
    Exit(False);
  if Filter^.Extra <> 0 then
  begin
    Extra := FImage.Extra(Filter);
    if Extra = nil then
      Exit(False);
    if (Extra^.MethodBits <> 0) and ((Extra^.MethodBits and Details.MethodBit) = 0) then
      Exit(False);
    if (Extra^.NotMethodBits and Details.MethodBit) <> 0 then
      Exit(False);
    if (Extra^.NotTypeBits and TypeBit(Details.RequestType)) <> 0 then
      Exit(False);
    if (Extra^.ToList <> 0) and not DomainListPasses(Extra^.ToList, Details.Hostname, Details.Entity,
       Details.HostSuffixes, Details.EntitySuffixes) then
      Exit(False);
    if (Extra^.DenyAllowList <> 0) and not DenyAllowPasses(Extra^.DenyAllowList, Details) then
      Exit(False);
    { "$header=": only against a response's headers. }
    if Extra^.Header.Length > 0 then
    begin
      if not FHeadersKnown then
        Exit(False);
      if not HeaderSpecPasses(FImage.Text(Extra^.Header)) then
        Exit(False);
    end;
  end;
  Result := True;
end;

function TNetworkMatcher.TryList(constref Items: TSlotItems; var Details: TRequestDetails; TokenPosition: Integer): Boolean;
var
  Matched: Boolean;
  Index: Int64;
  Number: LongWord;
  Filter: PImageFilter;
begin
  for Index := 0 to Int64(Items.Count) - 1 do
  begin
    Number := Items.Get(Index);
    Filter := FImage.Filter(Number);
    { Wildcard and regex patterns cost more than the options (uBO checks
      the sites first for them too). }
    if ((Filter^.Flags and FilterKindMask) shr FilterKindShift) in [KindGeneric, KindRegex] then
      Matched := OptionsPass(Filter, Details) and PatternMatches(Number, Filter, Details, TokenPosition)
    else
      Matched := PatternMatches(Number, Filter, Details, TokenPosition) and OptionsPass(Filter, Details);
    if Matched then
    begin
      FLastIsHost := False;
      FLastFilter := Number;
      FLastImportant := (Filter^.Flags and FilterImportant) <> 0;
      Exit(True);
    end;
  end;
  Result := False;
end;

function TNetworkMatcher.TryHostList(constref Items: TSlotItems; var Details: TRequestDetails; SuffixIndex: Integer): Boolean;
var
  Index: Int64;
  Rec: PImageHostRecord;
begin
  { The hostname's 64-bit hash found it: any of its records is a match;
    an important one wins. }
  Result := False;
  for Index := 0 to Int64(Items.Count) - 1 do
  begin
    Rec := FImage.HostRecord(Items.Get(Index));
    if Rec = nil then
      Continue;
    if not Result or ((Rec^.Flags and FilterImportant) <> 0) then
    begin
      FLastIsHost := True;
      FLastFilter := Items.Get(Index);
      FLastImportant := (Rec^.Flags and FilterImportant) <> 0;
      FLastHostList := Rec^.ListNumber;
      FLastHostAllow := (Rec^.Flags and FilterAllow) <> 0;
      FLastHostname := Copy(Details.Hostname, Details.HostSuffixes.Starts[SuffixIndex], MaxInt);
      Result := True;
    end;
  end;
end;

function TNetworkMatcher.TryOriginList(constref Items: TSlotItems; var Details: TRequestDetails; const Hostname: string;
  Start: Integer): Boolean;
var
  Index: Int64;
  Number: LongWord;
  Filter: PImageFilter;
begin
  for Index := 0 to Int64(Items.Count) - 1 do
  begin
    Number := Items.Get(Index);
    Filter := FImage.Filter(Number);
    { An origin filter's pattern is the document hostname it names. }
    if SuffixEquals(FImage, Filter^.Pattern, Hostname, Start) then
    begin
      FLastIsHost := False;
      FLastFilter := Number;
      FLastImportant := (Filter^.Flags and FilterImportant) <> 0;
      Exit(True);
    end;
  end;
  Result := False;
end;

function TNetworkMatcher.RealmMatches(Realm: LongWord; var Details: TRequestDetails): Boolean;
var
  Categories: array[0..3] of LongWord;
  CategoryCount, CategoryIndex, SuffixIndex, TokenIndex, Index: Integer;
  TypeBits, PartyBits, Category, SpecialHash: LongWord;
  Exact: Boolean;
  Items: TSlotItems;
  Found: Boolean;
begin
  TypeBits := TypeRealm(Details.RequestType);
  Exact := IsBehaviourType(Details.RequestType);
  if Details.ThirdParty then
    PartyBits := ThirdPartyRealm
  else
    PartyBits := FirstPartyRealm;
  CategoryCount := 0;
  if not Exact then
  begin
    Categories[CategoryCount] := Realm;
    Inc(CategoryCount);
  end;
  if Exact or (TypeBits <> 0) then
  begin
    Categories[CategoryCount] := Realm or TypeBits;
    Inc(CategoryCount);
  end;
  if not Exact then
  begin
    Categories[CategoryCount] := Realm or PartyBits;
    Inc(CategoryCount);
  end;
  if Exact or (TypeBits <> 0) then
  begin
    Categories[CategoryCount] := Realm or TypeBits or PartyBits;
    Inc(CategoryCount);
  end;
  { Pure hostname filters. }
  if FImage.Header^.HostSlotCount > 0 then
    for CategoryIndex := 0 to CategoryCount - 1 do
    begin
      Category := Categories[CategoryIndex];
      for SuffixIndex := 0 to Details.HostSuffixes.Count - 1 do
      begin
        if not FImage.MayHave(Details.HostSuffixes.Hashes[SuffixIndex]) then
          Continue;
        Found := FImage.FindItems(SectionHostTable, CategoryKey(Category, Details.HostSuffixes.Hashes[SuffixIndex]), Items);
        if Found and TryHostList(Items, Details, SuffixIndex) then
          Exit(True);
      end;
    end;
  { Filters by the URL's tokens. }
  for TokenIndex := 0 to Details.TokenCount - 1 do
    if FImage.MayHave(Details.Tokens[TokenIndex].Hash) then
    for CategoryIndex := 0 to CategoryCount - 1 do
    begin
      Found := FImage.FindItems(SectionTokenTable, TokenKey(Categories[CategoryIndex], Details.Tokens[TokenIndex].Hash), Items);
      if Found and TryList(Items, Details, Details.Tokens[TokenIndex].Position) then
        Exit(True);
    end;
  { "*$domain=" filters, by the document's hostname and entity. }
  if FImage.Header^.OriginSlotCount > 0 then
    for Index := 0 to 1 do
    begin
      if Index = 0 then
        SpecialHash := AnyTokenHash
      else if Copy(Details.LowerUrl, 1, 8) = 'https://' then
        SpecialHash := AnyHttpsTokenHash
      else if Copy(Details.LowerUrl, 1, 7) = 'http://' then
        SpecialHash := AnyHttpTokenHash
      else
        Break;
      for CategoryIndex := 0 to CategoryCount - 1 do
      begin
        Category := Categories[CategoryIndex];
        for SuffixIndex := 0 to Details.DocumentSuffixes.Count - 1 do
        begin
          if not FImage.MayHave(Details.DocumentSuffixes.Hashes[SuffixIndex]) then
            Continue;
          Found := FImage.FindItems(SectionOriginTable,
            OriginKey(Category, SpecialHash, Details.DocumentSuffixes.Hashes[SuffixIndex]), Items);
          if Found and TryOriginList(Items, Details, Details.DocumentHostname,
             Details.DocumentSuffixes.Starts[SuffixIndex]) then
            Exit(True);
        end;
        for SuffixIndex := 0 to Details.DocumentEntitySuffixes.Count - 1 do
        begin
          if not FImage.MayHave(Details.DocumentEntitySuffixes.Hashes[SuffixIndex]) then
            Continue;
          Found := FImage.FindItems(SectionOriginTable,
            OriginKey(Category, SpecialHash, Details.DocumentEntitySuffixes.Hashes[SuffixIndex]), Items);
          if Found and TryOriginList(Items, Details, Details.DocumentEntity,
             Details.DocumentEntitySuffixes.Starts[SuffixIndex]) then
            Exit(True);
        end;
      end;
    end;
  { Filters without a token, for some sites. }
  if FImage.Header^.OriginSlotCount > 0 then
    for CategoryIndex := 0 to CategoryCount - 1 do
    begin
      Category := Categories[CategoryIndex];
      for SuffixIndex := 0 to Details.DocumentSuffixes.Count - 1 do
      begin
        if not FImage.MayHave(Details.DocumentSuffixes.Hashes[SuffixIndex]) then
          Continue;
        Found := FImage.FindItems(SectionOriginTable,
          OriginKey(Category, SiteIndexedTokenHash, Details.DocumentSuffixes.Hashes[SuffixIndex]), Items);
        if Found and TryList(Items, Details, -1) then
          Exit(True);
      end;
      for SuffixIndex := 0 to Details.DocumentEntitySuffixes.Count - 1 do
      begin
        if not FImage.MayHave(Details.DocumentEntitySuffixes.Hashes[SuffixIndex]) then
          Continue;
        Found := FImage.FindItems(SectionOriginTable,
          OriginKey(Category, SiteIndexedTokenHash, Details.DocumentEntitySuffixes.Hashes[SuffixIndex]), Items);
        if Found and TryList(Items, Details, -1) then
          Exit(True);
      end;
    end;
  { Filters without a token. }
  for CategoryIndex := 0 to CategoryCount - 1 do
  begin
    Found := FImage.FindItems(SectionTokenTable, TokenKey(Categories[CategoryIndex], NoTokenHash), Items);
    if Found and TryList(Items, Details, -1) then
      Exit(True);
  end;
  Result := False;
end;

function TNetworkMatcher.MatchesException(var Details: TRequestDetails): Boolean;
begin
  FLastFound := False;
  FLastIsHost := False;
  Result := RealmMatches(AllowRealm, Details);
  FLastFound := Result;
end;

function TNetworkMatcher.MatchRequest(var Details: TRequestDetails): TMatchOutcome;
var
  Blocked, BlockIsHost: Boolean;
  BlockFilter: LongWord;
  BlockHostname: string;
  BlockHostList: Word;
begin
  FLastFound := False;
  FLastImportant := False;
  FLastIsHost := False;
  Blocked := RealmMatches(BlockRealm, Details);
  if not Blocked then
    Exit(MatchNone);
  FLastFound := True;
  if FLastImportant then
    Exit(MatchBlock);
  BlockFilter := FLastFilter;
  BlockIsHost := FLastIsHost;
  BlockHostname := FLastHostname;
  BlockHostList := FLastHostList;
  if RealmMatches(AllowRealm, Details) then
  begin
    if RealmMatches(BlockImportantRealm, Details) then
    begin
      FLastImportant := True;
      Exit(MatchBlock);
    end;
    Exit(MatchAllow);
  end;
  FLastFilter := BlockFilter;
  FLastIsHost := BlockIsHost;
  FLastHostname := BlockHostname;
  FLastHostList := BlockHostList;
  FLastHostAllow := False;
  Result := MatchBlock;
end;

function TNetworkMatcher.LastFilterText: string;
begin
  if not FLastFound then
    Exit('');
  if not FLastIsHost then
    Exit(FImage.FilterText(FLastFilter));
  Result := '||' + FLastHostname + '^';
  if FLastHostAllow then
    Result := '@@' + Result;
  if FLastImportant then
    Result := Result + '$important';
end;

function TNetworkMatcher.LastListNumber: Integer;
begin
  if not FLastFound then
    Exit(-1);
  if FLastIsHost then
    Exit(FLastHostList);
  Result := FImage.Filter(FLastFilter)^.ListNumber;
end;

function TNetworkMatcher.CollectRealm(Realm: LongWord; var Details: TRequestDetails;
  out Numbers: TLongWordArray): Boolean;
var
  Categories: array[0..3] of LongWord;
  CategoryCount, CategoryIndex, TokenIndex, SuffixIndex: Integer;
  TypeBits, PartyBits: LongWord;
  Items: TSlotItems;
  Found: Boolean;

  procedure Collect(constref Items: TSlotItems; TokenPosition: Integer);
  var
    Index, Existing: Int64;
    Number: LongWord;
    Filter: PImageFilter;
    Known: Boolean;
  begin
    for Index := 0 to Int64(Items.Count) - 1 do
    begin
      Number := Items.Get(Index);
      Known := False;
      for Existing := 0 to High(Numbers) do
        if Numbers[Existing] = Number then
          Known := True;
      if Known then
        Continue;
      Filter := FImage.Filter(Number);
      if PatternMatches(Number, Filter, Details, TokenPosition) and OptionsPass(Filter, Details) then
      begin
        SetLength(Numbers, Length(Numbers) + 1);
        Numbers[High(Numbers)] := Number;
      end;
    end;
  end;

begin
  Numbers := nil;
  TypeBits := TypeRealm(Details.RequestType);
  if Details.ThirdParty then
    PartyBits := ThirdPartyRealm
  else
    PartyBits := FirstPartyRealm;
  Categories[0] := Realm;
  Categories[1] := Realm or TypeBits;
  Categories[2] := Realm or PartyBits;
  Categories[3] := Realm or TypeBits or PartyBits;
  CategoryCount := 4;
  if TypeBits = 0 then
  begin
    Categories[1] := Categories[2];
    CategoryCount := 2;
  end;
  for TokenIndex := 0 to Details.TokenCount - 1 do
    if FImage.MayHave(Details.Tokens[TokenIndex].Hash) then
    for CategoryIndex := 0 to CategoryCount - 1 do
    begin
      Found := FImage.FindItems(SectionTokenTable, TokenKey(Categories[CategoryIndex], Details.Tokens[TokenIndex].Hash), Items);
      if Found then
        Collect(Items, Details.Tokens[TokenIndex].Position);
    end;
  for CategoryIndex := 0 to CategoryCount - 1 do
  begin
    Found := FImage.FindItems(SectionTokenTable, TokenKey(Categories[CategoryIndex], NoTokenHash), Items);
    if Found then
      Collect(Items, -1);
  end;
  { Token-less filters for some sites, by the document's sites. }
  if FImage.Header^.OriginSlotCount > 0 then
    for CategoryIndex := 0 to CategoryCount - 1 do
    begin
      for SuffixIndex := 0 to Details.DocumentSuffixes.Count - 1 do
        if FImage.MayHave(Details.DocumentSuffixes.Hashes[SuffixIndex]) and
           FImage.FindItems(SectionOriginTable, OriginKey(Categories[CategoryIndex], SiteIndexedTokenHash,
           Details.DocumentSuffixes.Hashes[SuffixIndex]), Items) then
          Collect(Items, -1);
      for SuffixIndex := 0 to Details.DocumentEntitySuffixes.Count - 1 do
        if FImage.MayHave(Details.DocumentEntitySuffixes.Hashes[SuffixIndex]) and
           FImage.FindItems(SectionOriginTable, OriginKey(Categories[CategoryIndex], SiteIndexedTokenHash,
           Details.DocumentEntitySuffixes.Hashes[SuffixIndex]), Items) then
          Collect(Items, -1);
    end;
  Result := Length(Numbers) > 0;
end;

function TNetworkMatcher.MatchHeaders(var Details: TRequestDetails; const Names, Values: array of string):
  TMatchOutcome;
var
  Index: Integer;
begin
  SetLength(FHeaderNames, Length(Names));
  SetLength(FHeaderValues, Length(Names));
  for Index := 0 to High(Names) do
  begin
    FHeaderNames[Index] := LowerCase(Names[Index]);
    FHeaderValues[Index] := Values[Index];
  end;
  FHeadersKnown := True;
  try
    FLastFound := False;
    FLastImportant := False;
    FLastIsHost := False;
    Result := MatchNone;
    if not RealmMatches(HeadersRealm or BlockRealm, Details) then
      Exit;
    FLastFound := True;
    Result := MatchBlock;
    if FLastImportant then
      Exit;
    if RealmMatches(HeadersRealm or AllowRealm, Details) or RealmMatches(AllowRealm, Details) then
    begin
      Result := MatchAllow;
      if RealmMatches(HeadersRealm or BlockImportantRealm, Details) then
        Result := MatchBlock;
    end;
  finally
    FHeadersKnown := False;
    FHeaderNames := nil;
    FHeaderValues := nil;
  end;
end;

function TNetworkMatcher.HeaderSpecPasses(const Spec: string): Boolean;
var
  Colon, Index: Integer;
  Name, Wanted: string;
  Negated, Found: Boolean;
  Regex: TCompiledRegex;
  Value: string;
begin
  { uBO's parseHeaderValue: "name", "name:value", "name:~value",
    "name:/regex/i"; a value with * and ? is a wildcard pattern. }
  Colon := Pos(':', Spec);
  if Colon = 0 then
    Colon := Length(Spec) + 1;
  Name := LowerCase(Trim(Copy(Spec, 1, Colon - 1)));
  Wanted := Copy(Spec, Colon + 1, MaxInt);
  Negated := (Wanted <> '') and (Wanted[1] = '~');
  if Negated then
    Delete(Wanted, 1, 1);
  Found := False;
  Value := '';
  for Index := 0 to High(FHeaderNames) do
    if FHeaderNames[Index] = Name then
    begin
      Found := True;
      Value := FHeaderValues[Index];
      Break;
    end;
  if not Found then
    Exit(False);
  if Wanted = '' then
    Exit(True);
  Regex := HeaderValueRegex(Wanted);
  try
    Result := (Regex <> nil) and Regex.Test(Value);
  finally
    Regex.Free;
  end;
  if Negated then
    Result := not Result;
end;

end.
