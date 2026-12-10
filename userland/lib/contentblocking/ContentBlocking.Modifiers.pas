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
  Raymond Hill, under the GNU General Public License version 3
  (static-net-filtering.js, urlskip.js, static-filtering-parser.js).
}

{
  The modifier filters of a request (uBO's matchAndFetchModifiers): the
  filters of one modifier's realm that apply, less the ones exceptions
  cancel ("@@...$csp=x" cancels "$csp=x"; an exception without a value
  cancels them all, but not the important ones). On them:

    redirects     a blocked request is served the resource of the
                  highest ranked "$redirect-rule=" ("name:priority";
                  important ones first, exceptions win over plain ones)
    removeparam   query parameters dropped (a name, ~name, /regex/)
    uritransform  the URL rewritten by /regex/replacement/ (trusted)
    urlskip       the URL a tracker's redirect leads to taken out of it
                  (trusted): ?param, &position, #, /regex/, +https,
                  -base64, -safebase64, -uricomponent, -blocked
    csp           Content-Security-Policy added to documents
    permissions   Permissions-Policy added to documents
    replace       a response body rewritten by /regex/replacement/
                  (trusted; text responses)
}
unit ContentBlocking.Modifiers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.RequestTypes,
  ContentBlocking.ImageFormat,
  ContentBlocking.RequestDetails,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.Resources;

type
  TModifierDirective = record
    Number: LongWord;
    Value: string;
    Allow: Boolean;
    Important: Boolean;
    Trusted: Boolean;
  end;
  TModifierDirectives = array of TModifierDirective;

  { A "/pattern/replacement/flags" value. }
  TRegexReplacement = record
    Pattern: string;
    Replacement: string;
    Flags: string;
  end;

{ The directives of Kind's realm for the request; False when none
  applies. Allow ones are the exceptions that cancelled something. }
function FetchModifiers(Matcher: TNetworkMatcher; var Details: TRequestDetails; Kind: TModifierKind;
  out Directives: TModifierDirectives): Boolean;

{ The resource a blocked request is served instead ("$redirect="); -1:
  none (no rule, an exception, or no such resource). }
function ChooseRedirect(Matcher: TNetworkMatcher; Catalog: TResourceCatalog; var Details: TRequestDetails;
  out Directive: TModifierDirective): Integer;

{ "$removeparam=": the URL without the parameters the filters drop;
  False when nothing changes. }
function FilterQuery(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string;
  out NewUrl: string): Boolean;

{ "$uritransform=": the URL rewritten; False when nothing changes. }
function TransformUrl(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string;
  out NewUrl: string): Boolean;

{ "$urlskip=": where the request really leads; False when it does not
  apply (or the request was blocked without "-blocked"). }
function SkipUrl(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string; Blocked: Boolean;
  out NewUrl: string): Boolean;

{ The values of the "$csp=" (Kind ModifierCsp) or "$permissions="
  filters for a document. }
function PolicyValues(Matcher: TNetworkMatcher; var Details: TRequestDetails; Kind: TModifierKind): TCosmeticStringList;

{ The "$replace=" values for a response. }
function ReplaceValues(Matcher: TNetworkMatcher; var Details: TRequestDetails): TCosmeticStringList;

{ urlskip's steps on Url (uBO's urlSkip); '' when they fail. }
function ApplyUrlSkipSteps(const Url, Steps: string; Blocked: Boolean): string;

{ Splits "/pattern/replacement/flags"; False when it is not one. }
function ParseRegexReplacement(const Value: string; out Parsed: TRegexReplacement): Boolean;

{ Text with a parsed replacement applied (unchanged when the pattern
  does not compile). }
function ApplyRegexReplacement(const Text: string; constref Parsed: TRegexReplacement): string;

function PercentDecode(const Text: string): string;
function Base64Decode(const Text: string; out Data: string): Boolean;

implementation

uses
  ContentBlocking.Images,
  ContentBlocking.RegexFilters;

function ModifierValueOf(Matcher: TNetworkMatcher; Number: LongWord): string;
var
  Extra: PImageFilterExtra;
begin
  Extra := Matcher.Image.Extra(Matcher.Image.Filter(Number));
  if Extra = nil then
    Result := ''
  else
    Result := Matcher.Image.Text(Extra^.Modifier);
end;

function IndexOfValue(const List: TModifierDirectives; const Value: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index].Value = Value then
      Exit(Index);
  Result := -1;
end;

procedure PutValue(var List: TModifierDirectives; constref Directive: TModifierDirective);
var
  Index: Integer;
begin
  Index := IndexOfValue(List, Directive.Value);
  if Index >= 0 then
    List[Index] := Directive
  else
  begin
    SetLength(List, Length(List) + 1);
    List[High(List)] := Directive;
  end;
end;

procedure DropValue(var List: TModifierDirectives; const Value: string);
var
  Index: Integer;
begin
  Index := IndexOfValue(List, Value);
  if Index < 0 then
    Exit;
  if Index < High(List) then
    List[Index] := List[High(List)];
  SetLength(List, Length(List) - 1);
end;

function FetchModifiers(Matcher: TNetworkMatcher; var Details: TRequestDetails; Kind: TModifierKind;
  out Directives: TModifierDirectives): Boolean;
var
  Numbers: TLongWordArray;
  Index: Integer;
  Directive: TModifierDirective;
  Flags: LongWord;
  ToAdd, ToAddImportant, ToRemove: TModifierDirectives;
  ExceptAll: TModifierDirective;
begin
  Directives := nil;
  Result := False;
  if not Matcher.CollectRealm(ModifierRealm(Kind), Details, Numbers) then
    Exit;
  ToAdd := nil;
  ToAddImportant := nil;
  ToRemove := nil;
  for Index := 0 to High(Numbers) do
  begin
    Flags := Matcher.Image.Filter(Numbers[Index])^.Flags;
    { "$redirect=" and "$redirect-rule=" share a realm; others must be
      of this kind. }
    if (Kind <> ModifierRedirectRule) and
       (TModifierKind((Flags and FilterModifierMask) shr FilterModifierShift) <> Kind) then
      Continue;
    Directive.Number := Numbers[Index];
    Directive.Value := ModifierValueOf(Matcher, Numbers[Index]);
    Directive.Allow := (Flags and FilterException) <> 0;
    Directive.Important := (Flags and FilterImportant) <> 0;
    Directive.Trusted := (Flags and FilterTrustedSource) <> 0;
    if Directive.Allow then
      PutValue(ToRemove, Directive)
    else if Directive.Important then
      PutValue(ToAddImportant, Directive)
    else
      PutValue(ToAdd, Directive);
  end;
  if (Length(ToAdd) = 0) and (Length(ToAddImportant) = 0) then
    Exit;
  for Index := 0 to High(ToAddImportant) do
  begin
    DropValue(ToAdd, ToAddImportant[Index].Value);
    DropValue(ToRemove, ToAddImportant[Index].Value);
  end;
  if Length(ToRemove) > 0 then
  begin
    if IndexOfValue(ToRemove, '') < 0 then
    begin
      for Index := High(ToRemove) downto 0 do
        if IndexOfValue(ToAdd, ToRemove[Index].Value) >= 0 then
          DropValue(ToAdd, ToRemove[Index].Value)
        else
          DropValue(ToRemove, ToRemove[Index].Value);
    end
    else if Length(ToAdd) > 0 then
    begin
      ToAdd := nil;
      ExceptAll := ToRemove[IndexOfValue(ToRemove, '')];
      ToRemove := nil;
      PutValue(ToRemove, ExceptAll);
    end
    else
      ToRemove := nil;
  end;
  Directives := Copy(ToAdd);
  for Index := 0 to High(ToAddImportant) do
  begin
    SetLength(Directives, Length(Directives) + 1);
    Directives[High(Directives)] := ToAddImportant[Index];
  end;
  for Index := 0 to High(ToRemove) do
  begin
    SetLength(Directives, Length(Directives) + 1);
    Directives[High(Directives)] := ToRemove[Index];
  end;
  Result := Length(Directives) > 0;
end;

{ "name:priority" (and uBO's "%name", a data: URL, which every redirect
  here is). }
procedure ParseRedirectValue(const Value: string; out Token: string; out Priority: Integer);
var
  Colon, Index: Integer;
  Digits: Boolean;
begin
  Token := Trim(Value);
  Priority := 0;
  if (Token <> '') and (Token[1] = '%') then
    Delete(Token, 1, 1);
  Colon := 0;
  for Index := Length(Token) downto 1 do
    if Token[Index] = ':' then
    begin
      Colon := Index;
      Break;
    end;
  if (Colon = 0) or (Colon = Length(Token)) then
    Exit;
  Digits := True;
  for Index := Colon + 1 to Length(Token) do
    if not ((Token[Index] in ['0'..'9']) or ((Index = Colon + 1) and (Token[Index] = '-'))) then
      Digits := False;
  if Digits and TryStrToInt(Copy(Token, Colon + 1, MaxInt), Priority) then
    SetLength(Token, Colon - 1)
  else
    Priority := 0;
end;

{ uBO's compareRedirectRequests: < 0 when A ranks below B. }
function CompareRedirects(Catalog: TResourceCatalog; constref A, B: TModifierDirective): Integer;
var
  TokenA, TokenB: string;
  PriorityA, PriorityB: Integer;
begin
  ParseRedirectValue(A.Value, TokenA, PriorityA);
  if not A.Allow and (Catalog.FindRedirect(TokenA) < 0) then
    Exit(-1);
  ParseRedirectValue(B.Value, TokenB, PriorityB);
  if not B.Allow and (Catalog.FindRedirect(TokenB) < 0) then
    Exit(1);
  if (A.Important <> B.Important) or (A.Allow <> B.Allow) then
  begin
    if A.Important then
      Exit(1);
    if B.Important then
      Exit(-1);
    if A.Allow then
      Exit(-1);
    if B.Allow then
      Exit(1);
  end;
  Result := PriorityA - PriorityB;
end;

function ChooseRedirect(Matcher: TNetworkMatcher; Catalog: TResourceCatalog; var Details: TRequestDetails;
  out Directive: TModifierDirective): Integer;
var
  Directives: TModifierDirectives;
  Index, Best: Integer;
  Token: string;
  Priority: Integer;
begin
  Result := -1;
  Directive := Default(TModifierDirective);
  if (Catalog = nil) or not FetchModifiers(Matcher, Details, ModifierRedirectRule, Directives) then
    Exit;
  Best := 0;
  for Index := 1 to High(Directives) do
    if CompareRedirects(Catalog, Directives[Index], Directives[Best]) >= 0 then
      Best := Index;
  Directive := Directives[Best];
  if Directive.Allow then
    Exit;
  ParseRedirectValue(Directive.Value, Token, Priority);
  if Token = 'none' then
    Exit;
  Result := Catalog.FindRedirect(Token);
  { A resource only trusted lists may name. }
  if (Result >= 0) and ((Catalog.Flags(Result) and ResourceRequiresTrust) <> 0) and not Directive.Trusted then
    Result := -1;
end;

function PercentDecode(const Text: string): string;
var
  Index, Place, Code: Integer;
begin
  Result := '';
  SetLength(Result, Length(Text));
  Place := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    Inc(Place);
    if (Text[Index] = '%') and (Index + 2 <= Length(Text)) and TryStrToInt('$' + Copy(Text, Index + 1, 2), Code) then
    begin
      Result[Place] := Chr(Code);
      Inc(Index, 3);
    end
    else
    begin
      Result[Place] := Text[Index];
      Inc(Index);
    end;
  end;
  SetLength(Result, Place);
end;

function FilterQuery(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string;
  out NewUrl: string): Boolean;
var
  Directives: TModifierDirectives;
  Names, Values: array of string;
  QueryStart, HashStart, Index, Pair, Equals, Count, Before: Integer;
  Query, Item, Value, Name: string;
  Negated, Matched, Filtered, AnyApplied: Boolean;
  Regex: TCompiledRegex;
  Keep: array of Boolean;
begin
  NewUrl := '';
  Result := False;
  QueryStart := Pos('?', Url);
  if QueryStart = 0 then
    Exit;
  if not FetchModifiers(Matcher, Details, ModifierRemoveParam, Directives) then
    Exit;
  HashStart := Pos('#', Copy(Url, QueryStart + 1, MaxInt));
  if HashStart = 0 then
    HashStart := Length(Url) + 1
  else
    HashStart := QueryStart + HashStart;
  Query := Copy(Url, QueryStart + 1, HashStart - QueryStart - 1);
  Names := nil;
  Values := nil;
  Index := 1;
  while Index <= Length(Query) + 1 do
  begin
    Pair := Index;
    while (Pair <= Length(Query)) and (Query[Pair] <> '&') do
      Inc(Pair);
    Item := Copy(Query, Index, Pair - Index);
    Index := Pair + 1;
    Equals := Pos('=', Item);
    SetLength(Names, Length(Names) + 1);
    SetLength(Values, Length(Values) + 1);
    if Equals > 0 then
    begin
      Names[High(Names)] := Copy(Item, 1, Equals - 1);
      Values[High(Values)] := Copy(Item, Equals + 1, MaxInt);
    end
    else
      Names[High(Names)] := Item;
    if Pair > Length(Query) then
      Break;
  end;
  Before := Length(Names);
  SetLength(Keep, Before);
  for Index := 0 to Before - 1 do
    Keep[Index] := True;
  AnyApplied := False;
  for Pair := 0 to High(Directives) do
  begin
    Value := Trim(Directives[Pair].Value);
    if Directives[Pair].Allow and (Value = '') then
    begin
      AnyApplied := True;
      Break;
    end;
    if Value = '' then
    begin
      if not Directives[Pair].Allow then
        for Index := 0 to Before - 1 do
          Keep[Index] := False;
      AnyApplied := True;
      Break;
    end;
    Negated := Value[1] = '~';
    if Negated then
      Delete(Value, 1, 1);
    Regex := nil;
    Name := '';
    if (Length(Value) > 2) and (Value[1] = '/') and (Value[Length(Value)] = '/') then
      Regex := TCompiledRegex.Compile(Copy(Value, 2, Length(Value) - 2), False)
    else if (Length(Value) > 3) and (Value[1] = '/') and (Copy(Value, Length(Value) - 1, 2) = '/i') then
      Regex := TCompiledRegex.Compile(Copy(Value, 2, Length(Value) - 3), True)
    else if Value[1] = '|' then
      Regex := TCompiledRegex.Compile('^' + Copy(Value, 2, MaxInt), True)
    else if Pos('|', Value) > 0 then
      Continue
    else
      Name := Value;
    if (Name = '') and (Regex = nil) then
      Continue;
    try
      Filtered := False;
      for Index := Before - 1 downto 0 do
      begin
        if not Keep[Index] then
          Continue;
        if Name <> '' then
          Matched := Names[Index] = Name
        else
          Matched := Regex.Test(Names[Index] + '=' + PercentDecode(Values[Index]));
        if Matched = Negated then
          Continue;
        if not Directives[Pair].Allow then
          Keep[Index] := False;
        Filtered := True;
      end;
      if Filtered then
        AnyApplied := True;
    finally
      Regex.Free;
    end;
  end;
  if not AnyApplied then
    Exit;
  Count := 0;
  for Index := 0 to Before - 1 do
    if Keep[Index] then
      Inc(Count);
  { uBO: no redirect when the number of parameters does not change. }
  if Count = Before then
    Exit;
  NewUrl := Copy(Url, 1, QueryStart - 1);
  Item := '';
  for Index := 0 to Before - 1 do
    if Keep[Index] then
    begin
      if Item <> '' then
        Item := Item + '&';
      if Values[Index] <> '' then
        Item := Item + Names[Index] + '=' + Values[Index]
      else
        Item := Item + Names[Index];
    end;
  if Item <> '' then
    NewUrl := NewUrl + '?' + Item;
  NewUrl := NewUrl + Copy(Url, HashStart, MaxInt);
  Result := True;
end;

{ uBO's ArglistParser over "/": the next argument from Start, with "\/"
  unescaped. }
function NextSlashArgument(const Text: string; var Start: Integer; out Argument: string): Boolean;
var
  Index: Integer;
begin
  Argument := '';
  Index := Start;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = '\') and (Index < Length(Text)) and (Text[Index + 1] = '/') then
    begin
      Argument := Argument + '/';
      Inc(Index, 2);
      Continue;
    end;
    if Text[Index] = '/' then
    begin
      Start := Index + 1;
      Exit(True);
    end;
    Argument := Argument + Text[Index];
    Inc(Index);
  end;
  Start := Index;
  Result := False;
end;

function UnescapeOptionValue(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, '\$', '$', [rfReplaceAll]), '\,', ',', [rfReplaceAll]);
end;

function ParseRegexReplacement(const Value: string; out Parsed: TRegexReplacement): Boolean;
var
  Start: Integer;
begin
  Parsed := Default(TRegexReplacement);
  Result := False;
  if (Value = '') or (Value[1] <> '/') then
    Exit;
  Start := 2;
  if not NextSlashArgument(Value, Start, Parsed.Pattern) then
    Exit;
  if not NextSlashArgument(Value, Start, Parsed.Replacement) then
    Exit;
  Parsed.Pattern := UnescapeOptionValue(Parsed.Pattern);
  Parsed.Replacement := UnescapeOptionValue(Parsed.Replacement);
  Parsed.Flags := Copy(Value, Start, MaxInt);
  Result := Parsed.Pattern <> '';
end;

function ApplyRegexReplacement(const Text: string; constref Parsed: TRegexReplacement): string;
var
  Regex: TCompiledRegex;
begin
  Result := Text;
  Regex := TCompiledRegex.Compile(Parsed.Pattern, Pos('i', Parsed.Flags) > 0);
  if Regex = nil then
    Exit;
  try
    Result := Regex.Replace(Text, Parsed.Replacement, Pos('g', Parsed.Flags) > 0);
  finally
    Regex.Free;
  end;
end;

function TransformUrl(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string;
  out NewUrl: string): Boolean;
var
  Directives: TModifierDirectives;
  Index: Integer;
  Parsed: TRegexReplacement;
  After: string;
begin
  NewUrl := '';
  Result := False;
  if not FetchModifiers(Matcher, Details, ModifierUrlTransform, Directives) then
    Exit;
  for Index := 0 to High(Directives) do
  begin
    if Directives[Index].Allow or not Directives[Index].Trusted then
      Continue;
    if not ParseRegexReplacement(Directives[Index].Value, Parsed) then
      Continue;
    After := ApplyRegexReplacement(Url, Parsed);
    if (After = Url) or ((Copy(After, 1, 7) <> 'http://') and (Copy(After, 1, 8) <> 'https://')) then
      Continue;
    NewUrl := After;
    Exit(True);
  end;
end;

const
  Base64Letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function Base64Decode(const Text: string; out Data: string): Boolean;
var
  Index, Bits, Value, Count: Integer;
  Letter: Char;
begin
  Data := '';
  Bits := 0;
  Value := 0;
  Count := 0;
  for Index := 1 to Length(Text) do
  begin
    Letter := Text[Index];
    if Letter = '=' then
      Break;
    if Letter in [' ', #9, #10, #13] then
      Continue;
    if Pos(Letter, Base64Letters) = 0 then
      Exit(False);
    Value := (Value shl 6) or (Pos(Letter, Base64Letters) - 1);
    Inc(Bits, 6);
    Inc(Count);
    if Bits >= 8 then
    begin
      Dec(Bits, 8);
      Data := Data + Chr((Value shr Bits) and $FF);
    end;
  end;
  Result := Count > 0;
end;

{ The value of parameter Name in Url's query ('' and False when absent);
  "+" is a space, as URLSearchParams reads it. }
function QueryParameter(const Url, Name: string; out Value: string): Boolean;
var
  Query, Item, ItemName: string;
  Start, Index, Equals: Integer;
begin
  Value := '';
  Result := False;
  Start := Pos('?', Url);
  if Start = 0 then
    Exit;
  Query := Copy(Url, Start + 1, MaxInt);
  Index := Pos('#', Query);
  if Index > 0 then
    SetLength(Query, Index - 1);
  for Item in Query.Split(['&']) do
  begin
    Equals := Pos('=', Item);
    if Equals > 0 then
      ItemName := Copy(Item, 1, Equals - 1)
    else
      ItemName := Item;
    if PercentDecode(StringReplace(ItemName, '+', ' ', [rfReplaceAll])) <> Name then
      Continue;
    if Equals > 0 then
      Value := PercentDecode(StringReplace(Copy(Item, Equals + 1, MaxInt), '+', ' ', [rfReplaceAll]));
    Exit(True);
  end;
end;

function QueryParameterName(const Url: string; Position: Integer; out Name: string): Boolean;
var
  Query: string;
  Items: TStringArray;
  Start, Index, Equals: Integer;
begin
  Name := '';
  Result := False;
  Start := Pos('?', Url);
  if Start = 0 then
    Exit;
  Query := Copy(Url, Start + 1, MaxInt);
  Index := Pos('#', Query);
  if Index > 0 then
    SetLength(Query, Index - 1);
  Items := Query.Split(['&']);
  if (Position < 0) or (Position > High(Items)) then
    Exit;
  Equals := Pos('=', Items[Position]);
  if Equals > 0 then
    Name := Copy(Items[Position], 1, Equals - 1)
  else
    Name := Items[Position];
  Name := PercentDecode(StringReplace(Name, '+', ' ', [rfReplaceAll]));
  Result := True;
end;

function ApplyUrlSkipSteps(const Url, Steps: string; Blocked: Boolean): string;
var
  Step, Current, Next, Decoded: string;
  RedirectBlocked: Boolean;
  Position, Start, Length_: Integer;
  Regex: TCompiledRegex;
  Groups: TStringArrayOfRegex;
begin
  Result := '';
  Current := Url;
  RedirectBlocked := False;
  for Step in Steps.Split([' '], TStringSplitOptions.ExcludeEmpty) do
  begin
    if Step = '#' then
    begin
      Position := Pos('#', Current);
      if Position > 0 then
        Current := Copy(Current, Position + 1, MaxInt)
      else
        Current := '';
    end
    else if Step[1] = '&' then
    begin
      Position := StrToIntDef(Copy(Step, 2, MaxInt), 0) - 1;
      if not QueryParameterName(Current, Position, Next) then
        Exit;
      Current := Next;
    end
    else if Step = '+https' then
    begin
      Next := Current;
      if Copy(LowerCase(Next), 1, 8) = 'https://' then
        Delete(Next, 1, 8)
      else if Copy(LowerCase(Next), 1, 7) = 'http://' then
        Delete(Next, 1, 7);
      Current := 'https://' + Next;
    end
    else if Step = '-base64' then
    begin
      if not Base64Decode(Current, Decoded) then
        Exit;
      Current := Decoded;
    end
    else if Step = '-safebase64' then
    begin
      Next := StringReplace(StringReplace(Current, '-', '+', [rfReplaceAll]), '_', '/', [rfReplaceAll]);
      if not Base64Decode(Next, Decoded) then
        Exit;
      Current := Decoded;
    end
    else if Step = '-uricomponent' then
      Current := PercentDecode(Current)
    else if Step = '-blocked' then
      RedirectBlocked := True
    else if (Step[1] = '/') and (Length(Step) > 2) and (Step[Length(Step)] = '/') then
    begin
      Regex := TCompiledRegex.Compile(Copy(Step, 2, Length(Step) - 2), False);
      if Regex = nil then
        Exit;
      try
        if not Regex.Exec(Current, 1, Groups, Start, Length_) or (Length(Groups) < 2) then
          Exit;
        Current := Groups[1];
      finally
        Regex.Free;
      end;
    end
    else if Step[1] = '?' then
    begin
      if not QueryParameter(Current, Copy(Step, 2, MaxInt), Next) then
        Exit;
      Current := StringReplace(Next, ' ', '%20', [rfReplaceAll]);
    end
    else
      Exit;
  end;
  if (Copy(LowerCase(Current), 1, 8) <> 'https://') and (Copy(LowerCase(Current), 1, 7) <> 'http://') then
    Exit;
  if Blocked and not RedirectBlocked then
    Exit;
  Result := Current;
end;

function SkipUrl(Matcher: TNetworkMatcher; var Details: TRequestDetails; const Url: string; Blocked: Boolean;
  out NewUrl: string): Boolean;
var
  Directives: TModifierDirectives;
  Index: Integer;
  After: string;
begin
  NewUrl := '';
  Result := False;
  if not FetchModifiers(Matcher, Details, ModifierUrlSkip, Directives) then
    Exit;
  for Index := 0 to High(Directives) do
  begin
    if Directives[Index].Allow or not Directives[Index].Trusted then
      Continue;
    After := ApplyUrlSkipSteps(Url, Directives[Index].Value, Blocked);
    if (After = '') or (After = Url) then
      Continue;
    NewUrl := After;
    Exit(True);
  end;
end;

function PolicyValues(Matcher: TNetworkMatcher; var Details: TRequestDetails; Kind: TModifierKind): TCosmeticStringList;
var
  Directives: TModifierDirectives;
  Index: Integer;
begin
  Result := nil;
  if not FetchModifiers(Matcher, Details, Kind, Directives) then
    Exit;
  for Index := 0 to High(Directives) do
    if not Directives[Index].Allow and (Directives[Index].Value <> '') then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Directives[Index].Value;
    end;
end;

function ReplaceValues(Matcher: TNetworkMatcher; var Details: TRequestDetails): TCosmeticStringList;
var
  Directives: TModifierDirectives;
  Index: Integer;
begin
  Result := nil;
  if not FetchModifiers(Matcher, Details, ModifierReplace, Directives) then
    Exit;
  for Index := 0 to High(Directives) do
    if not Directives[Index].Allow and Directives[Index].Trusted and (Directives[Index].Value <> '') then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Directives[Index].Value;
    end;
end;

end.
