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
  A network filter's options: where they start (the last "$" followed
  by a known option name), where each ends (a comma followed by
  something that looks like an option, so values may hold commas), and
  what each does to the filter (uBO's option table: $1p/$3p and their
  synonyms, the types, $all, $important, $badfilter, $match-case,
  $from/$domain, $to, $denyallow, $method, $strict1p/$strict3p, the
  modifiers $redirect, $redirect-rule, $removeparam, $csp,
  $permissions, $empty, $mp4, $header and the rest).
}
unit ContentBlocking.FilterOptions;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.RequestTypes,
  ContentBlocking.NetworkFilters;

type
  TStringArray = array of string;

{ The place of the "$" that starts Body's options: 0 when there are none,
  -1 when the line cannot be a network filter (an HTML filter's "$$"). }
function FindOptionsAnchor(const Body: string): Integer;
function SplitOptions(const Text: string): TStringArray;
{ Applies the options; the result says whether the filter is usable. }
function ApplyOptions(var Filter: TNetworkFilter; const Options: TStringArray): TFilterParseResult;
{ A list of hostnames, "x.*" entities, "/regex/" and (when allowed)
  "~" negations split at Separator; False when one is malformed. }
function ParseDomainList(const Value: string; Separator: Char; AllowNegation: Boolean;
  out List: TStringArray): Boolean;
function IsKnownOptionName(const Name: string): Boolean;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing;

const
  KnownOptionNames: array[0..67] of string = ('1p', 'first-party', 'strict1p', 'strict-first-party', '3p',
    'third-party', 'strict3p', 'strict-third-party', 'all', 'badfilter', 'cname', 'csp', 'css', 'stylesheet',
    'denyallow', 'doc', 'document', 'ehide', 'elemhide', 'empty', 'frame', 'subdocument', 'from', 'domain',
    'font', 'genericblock', 'ghide', 'generichide', 'image', 'important', 'inline-font', 'inline-script',
    'ipaddress', 'match-case', 'media', 'method', 'mp4', '_', 'object', 'object-subrequest', 'other',
    'permissions', 'ping', 'beacon', 'popunder', 'popup', 'reason', 'redirect', 'rewrite', 'redirect-rule',
    'removeparam', 'queryprune', 'replace', 'requestheader', 'responseheader', 'header', 'script', 'shide',
    'specifichide', 'to', 'top', 'urlskip', 'uritransform', 'xhr', 'xmlhttprequest', 'webrtc', 'websocket',
    'xml');

function IsKnownOptionName(const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := Low(KnownOptionNames) to High(KnownOptionNames) do
    if KnownOptionNames[Index] = Name then
      Exit(True);
  Result := False;
end;

function IsOptionNameChar(C: Char): Boolean; inline;
begin
  Result := C in ['a'..'z', '0'..'9', '-', '_'];
end;

{ Text from Start starts with "~?" a known option name and a word end. }
function StartsWithKnownOption(const Text: string; Start: Integer): Boolean;
var
  Finish: Integer;
begin
  if (Start <= Length(Text)) and (Text[Start] = '~') then
    Inc(Start);
  Finish := Start;
  while (Finish <= Length(Text)) and IsOptionNameChar(Text[Finish]) do
    Inc(Finish);
  { "\b" after the name: the longest run is tried, then shorter ones that
    end at a word boundary (a "-" or "_" inside a run is no boundary for
    "\b" only at "_"). }
  while Finish > Start do
  begin
    if ((Finish > Length(Text)) or not (Text[Finish] in ['a'..'z', 'A'..'Z', '0'..'9', '_'])) and
       IsKnownOptionName(Copy(Text, Start, Finish - Start)) then
      Exit(True);
    Dec(Finish);
  end;
  Result := False;
end;

function FindOptionsAnchor(const Body: string): Integer;
var
  Index: Integer;
  HtmlFilter: Boolean;
begin
  HtmlFilter := False;
  Index := Length(Body);
  while Index >= 1 do
  begin
    if Body[Index] = '$' then
    begin
      if (Index > 1) and (Body[Index - 1] = '$') then
        HtmlFilter := True;
      if StartsWithKnownOption(Body, Index + 1) then
        Exit(Index);
    end;
    Dec(Index);
  end;
  if HtmlFilter then
    Result := -1
  else
    Result := 0;
end;

{ A comma at Comma ends an option when what follows looks like one:
  "~?[13a-z-]+" then "=", "," or the end, or "_+" then "," or the end. }
function CommaEndsOption(const Text: string; Comma: Integer): Boolean;
var
  Index, Start: Integer;
begin
  Index := Comma + 1;
  if (Index <= Length(Text)) and (Text[Index] = '_') then
  begin
    while (Index <= Length(Text)) and (Text[Index] = '_') do
      Inc(Index);
    Exit((Index > Length(Text)) or (Text[Index] = ','));
  end;
  if (Index <= Length(Text)) and (Text[Index] = '~') then
    Inc(Index);
  Start := Index;
  while (Index <= Length(Text)) and (Text[Index] in ['1', '3', 'a'..'z', '-']) do
    Inc(Index);
  if Index = Start then
    Exit(False);
  Result := (Index > Length(Text)) or (Text[Index] in ['=', ',']);
end;

function SplitOptions(const Text: string): TStringArray;
var
  Start, Index, Count: Integer;
begin
  Result := nil;
  Count := 0;
  Start := 1;
  Index := 1;
  while Index <= Length(Text) + 1 do
  begin
    if (Index > Length(Text)) or ((Text[Index] = ',') and CommaEndsOption(Text, Index)) then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Copy(Text, Start, Index - Start);
      Inc(Count);
      Start := Index + 1;
    end;
    Inc(Index);
  end;
end;

function IsValidHostnameEntry(const Entry: string): Boolean;
var
  Index, Last: Integer;
begin
  if Entry = '' then
    Exit(False);
  Last := Length(Entry);
  if (Last > 2) and (Entry[Last] = '*') and (Entry[Last - 1] = '.') then
    Dec(Last, 2);
  for Index := 1 to Last do
    if Entry[Index] in [#0..#$24, #$26..#$29, #$2B, #$2C, #$2F, #$3B..#$40, #$5C, #$5E, #$60, #$7B..#$7F] then
      Exit(False);
  Result := Last > 0;
end;

function ParseDomainList(const Value: string; Separator: Char; AllowNegation: Boolean;
  out List: TStringArray): Boolean;
var
  Start, Index, Count: Integer;
  Entry, Body: string;
  Negated: Boolean;
begin
  List := nil;
  Count := 0;
  Start := 1;
  Index := 1;
  while Index <= Length(Value) + 1 do
  begin
    { A "/regex/" may hold the separator. }
    if (Index = Start) and (Index <= Length(Value)) and
       ((Value[Index] = '/') or (Value[Index] = '~') and (Index < Length(Value)) and (Value[Index + 1] = '/')) then
    begin
      if Value[Index] = '~' then
        Inc(Index);
      Inc(Index);
      while (Index <= Length(Value)) and not ((Value[Index] = '/') and
            ((Index = Length(Value)) or (Value[Index + 1] = Separator))) do
      begin
        if Value[Index] = '\' then
          Inc(Index);
        Inc(Index);
      end;
      Inc(Index);
      Continue;
    end;
    if (Index > Length(Value)) or (Value[Index] = Separator) then
    begin
      Entry := Trim(Copy(Value, Start, Index - Start));
      Start := Index + 1;
      Inc(Index);
      if Entry = '' then
        Continue;
      Negated := Entry[1] = '~';
      Body := Entry;
      if Negated then
      begin
        if not AllowNegation then
          Exit(False);
        Delete(Body, 1, 1);
      end;
      if (Length(Body) > 2) and (Body[1] = '/') and (Body[Length(Body)] = '/') then
      else
      begin
        Body := LowerAscii(Body);
        if not IsValidHostnameEntry(Body) then
          Exit(False);
      end;
      if Negated then
        Body := '~' + Body;
      SetLength(List, Count + 1);
      List[Count] := Body;
      Inc(Count);
      Continue;
    end;
    Inc(Index);
  end;
  Result := Count > 0;
end;

procedure AddType(var Filter: TNetworkFilter; Bits: LongWord; Negated: Boolean);
begin
  if Negated then
    Filter.NotTypeBits := Filter.NotTypeBits or Bits
  else
    Filter.TypeBits := Filter.TypeBits or Bits;
end;

function SetModifier(var Filter: TNetworkFilter; Kind: TModifierKind; const Value: string): Boolean;
begin
  if Filter.Modifier <> ModifierNone then
    Exit(False);
  Filter.Modifier := Kind;
  Filter.ModifierValue := Value;
  Filter.OptionUnits := Filter.OptionUnits or UnitModify;
  Result := True;
end;

function ParseMethods(var Filter: TNetworkFilter; const Value: string): Boolean;
var
  Names: TStringArray;
  Index: Integer;
  Name: string;
  Bit: LongWord;
begin
  if not ParseDomainList(LowerAscii(Value), '|', True, Names) then
    Exit(False);
  for Index := 0 to High(Names) do
  begin
    Name := Names[Index];
    if Name[1] = '~' then
    begin
      Bit := MethodBitFromName(Copy(Name, 2, MaxInt));
      if Bit = 0 then
        Exit(False);
      Filter.NotMethodBits := Filter.NotMethodBits or Bit;
    end
    else
    begin
      Bit := MethodBitFromName(Name);
      if Bit = 0 then
        Exit(False);
      Filter.MethodBits := Filter.MethodBits or Bit;
    end;
  end;
  Filter.OptionUnits := Filter.OptionUnits or UnitMethod;
  Result := True;
end;

function ApplyOneOption(var Filter: TNetworkFilter; const Option: string): TFilterParseResult;
var
  Name, Value: string;
  Negated, HasValue: Boolean;
  Equals: Integer;
  List: TStringArray;
  RedirectKind: TModifierKind;
begin
  Result := ParsedFilter;
  Name := Option;
  Negated := (Name <> '') and (Name[1] = '~');
  if Negated then
    Delete(Name, 1, 1);
  Equals := Pos('=', Name);
  HasValue := Equals > 0;
  Value := '';
  if HasValue then
  begin
    Value := Copy(Name, Equals + 1, MaxInt);
    Name := Copy(Name, 1, Equals - 1);
  end;
  Name := LowerAscii(Name);
  if Filter.IsException then
    RedirectKind := ModifierRedirectRule
  else
    RedirectKind := ModifierRedirect;
  case Name of
    '1p', 'first-party':
      if Negated then
        Filter.Party := Filter.Party or ThirdPartyRealm
      else
        Filter.Party := Filter.Party or FirstPartyRealm;
    '3p', 'third-party':
      if Negated then
        Filter.Party := Filter.Party or FirstPartyRealm
      else
        Filter.Party := Filter.Party or ThirdPartyRealm;
    'strict1p', 'strict-first-party':
      begin
        if Filter.StrictParty = -1 then Filter.StrictParty := 0 else Filter.StrictParty := 1;
        Filter.OptionUnits := Filter.OptionUnits or UnitStrictParty;
      end;
    'strict3p', 'strict-third-party':
      begin
        if Filter.StrictParty = 1 then Filter.StrictParty := 0 else Filter.StrictParty := -1;
        Filter.OptionUnits := Filter.OptionUnits or UnitStrictParty;
      end;
    'all': AddType(Filter, AllTypeBits, Negated);
    'badfilter': Filter.BadFilter := True;
    'cname': AddType(Filter, TypeBit(RequestCname), Negated);
    'css', 'stylesheet': AddType(Filter, TypeBit(RequestStylesheet), Negated);
    'doc', 'document': AddType(Filter, TypeBit(RequestMainFrame), Negated);
    'font': AddType(Filter, TypeBit(RequestFont), Negated);
    'frame', 'subdocument': AddType(Filter, TypeBit(RequestSubFrame), Negated);
    'genericblock', 'webrtc': AddType(Filter, TypeBit(RequestUnsupported), Negated);
    'ghide', 'generichide': AddType(Filter, TypeBit(RequestGenericHide), Negated);
    'shide', 'specifichide': AddType(Filter, TypeBit(RequestSpecificHide), Negated);
    'ehide', 'elemhide':
      begin
        AddType(Filter, TypeBit(RequestGenericHide), Negated);
        AddType(Filter, TypeBit(RequestSpecificHide), Negated);
      end;
    'image': AddType(Filter, TypeBit(RequestImage), Negated);
    'inline-font': AddType(Filter, TypeBit(RequestInlineFont), Negated);
    'inline-script': AddType(Filter, TypeBit(RequestInlineScript), Negated);
    'media': AddType(Filter, TypeBit(RequestMedia), Negated);
    'object', 'object-subrequest': AddType(Filter, TypeBit(RequestObject), Negated);
    'other', 'xml': AddType(Filter, TypeBit(RequestOther), Negated);
    'ping', 'beacon': AddType(Filter, TypeBit(RequestPing), Negated);
    'popunder': AddType(Filter, TypeBit(RequestPopunder), Negated);
    'popup': AddType(Filter, TypeBit(RequestPopup), Negated);
    'script': AddType(Filter, TypeBit(RequestScript), Negated);
    'xhr', 'xmlhttprequest': AddType(Filter, TypeBit(RequestXhr), Negated);
    'websocket': AddType(Filter, TypeBit(RequestWebSocket), Negated);
    'important':
      begin
        if Filter.IsException then
          Exit(ParsedInvalid);
        Filter.Important := True;
        Filter.OptionUnits := Filter.OptionUnits or UnitImportant;
      end;
    'match-case': Filter.MatchCase := True;
    '_': ;
    'from', 'domain':
      begin
        if not ParseDomainList(Value, '|', True, List) then
          Exit(ParsedInvalid);
        Filter.FromDomains := List;
        Filter.OptionUnits := Filter.OptionUnits or UnitFrom;
      end;
    'to':
      begin
        if not ParseDomainList(Value, '|', True, List) then
          Exit(ParsedInvalid);
        Filter.ToDomains := List;
        Filter.OptionUnits := Filter.OptionUnits or UnitTo;
      end;
    'denyallow':
      begin
        if not ParseDomainList(Value, '|', False, List) then
          Exit(ParsedInvalid);
        Filter.DenyAllow := List;
        Filter.OptionUnits := Filter.OptionUnits or UnitDenyAllow;
      end;
    'method':
      if not ParseMethods(Filter, Value) then
        Exit(ParsedInvalid);
    'csp':
      if not SetModifier(Filter, ModifierCsp, Value) then
        Exit(ParsedInvalid);
    'permissions':
      if not SetModifier(Filter, ModifierPermissions, Value) then
        Exit(ParsedInvalid);
    { An exception without a value cancels every redirect. }
    'redirect', 'rewrite':
      if ((Value = '') and not Filter.IsException) or not SetModifier(Filter, RedirectKind, Value) then
        Exit(ParsedInvalid);
    'redirect-rule':
      if ((Value = '') and not Filter.IsException) or not SetModifier(Filter, ModifierRedirectRule, Value) then
        Exit(ParsedInvalid);
    'empty':
      if not SetModifier(Filter, RedirectKind, 'empty') then
        Exit(ParsedInvalid);
    'mp4':
      begin
        if not SetModifier(Filter, RedirectKind, 'noopmp4-1s') then
          Exit(ParsedInvalid);
        AddType(Filter, TypeBit(RequestMedia), False);
      end;
    'removeparam', 'queryprune':
      if not SetModifier(Filter, ModifierRemoveParam, Value) then
        Exit(ParsedInvalid);
    'replace':
      if not SetModifier(Filter, ModifierReplace, Value) then
        Exit(ParsedInvalid);
    'urlskip':
      if not SetModifier(Filter, ModifierUrlSkip, Value) then
        Exit(ParsedInvalid);
    'uritransform':
      if not SetModifier(Filter, ModifierUrlTransform, Value) then
        Exit(ParsedInvalid);
    'header', 'responseheader':
      begin
        if Value = '' then
          Exit(ParsedInvalid);
        Filter.HeaderSpec := Value;
        Filter.OptionUnits := Filter.OptionUnits or UnitHeader;
      end;
    'requestheader', 'ipaddress', 'top':
      { Not done: the request's own headers and the server's address are
        not known when the request is decided. }
      Exit(ParsedUnsupported);
    'reason':
      Filter.OptionUnits := Filter.OptionUnits or UnitMessage;
  else
    Exit(ParsedUnsupported);
  end;
end;

function ApplyOptions(var Filter: TNetworkFilter; const Options: TStringArray): TFilterParseResult;
var
  Index: Integer;
begin
  { The action is known before the options that depend on it. }
  for Index := 0 to High(Options) do
  begin
    Result := ApplyOneOption(Filter, Options[Index]);
    if Result <> ParsedFilter then
      Exit;
  end;
  if Filter.Party = FirstPartyRealm or ThirdPartyRealm then
    Filter.Party := 0;
  { Negated types are tested when the filter matched (UnitNotType); named
    network types stay filed under their types (uBO keeps them all when
    any type is named). }
  if Filter.NotTypeBits <> 0 then
  begin
    if Filter.TypeBits <> 0 then
      Filter.TypeBits := Filter.TypeBits and (not Filter.NotTypeBits or AllNetworkTypeBits)
    else
      Filter.TypeBits := Filter.TypeBits and not Filter.NotTypeBits;
    Filter.OptionUnits := Filter.OptionUnits or UnitNotType;
  end;
  if (Filter.Modifier in [ModifierCsp, ModifierPermissions]) and (Filter.TypeBits = 0) then
    Filter.TypeBits := TypeBit(RequestMainFrame) or TypeBit(RequestSubFrame);
  if (Filter.TypeBits and TypeBit(RequestUnsupported)) <> 0 then
  begin
    Filter.TypeBits := Filter.TypeBits and not TypeBit(RequestUnsupported);
    if Filter.TypeBits = 0 then
      Exit(ParsedUnsupported);
  end;
  Result := ParsedFilter;
end;

end.
