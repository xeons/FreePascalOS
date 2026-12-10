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
  A network filter line parsed (Adblock Plus syntax with uBO's
  additions): "@@" exceptions, the options after "$", hosts file lines
  ("0.0.0.0 example.com"), bare hostnames (which act like "||host^"),
  "/regex/" patterns, the "||" and "|" anchors, and the pattern cleaned
  of what changes nothing (leading and trailing "*", "*^" at the end),
  lower case.
}
unit ContentBlocking.NetworkParser;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.NetworkFilters;

{ Line is trimmed and known not to be a comment or a cosmetic filter. }
function ParseNetworkFilter(const Line: string; out Filter: TNetworkFilter): TFilterParseResult;
{ "example.com", "a-b.example": what a hosts file or a bare line names. }
function IsHostnameAscii(const Text: string): Boolean;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing,
  ContentBlocking.FilterOptions,
  ContentBlocking.RegexFilters;

function IsHostnameAscii(const Text: string): Boolean;
var
  Index, LabelStart: Integer;
begin
  Result := False;
  if Length(Text) < 2 then
    Exit;
  LabelStart := 1;
  for Index := 1 to Length(Text) do
  begin
    case Text[Index] of
      'a'..'z', '0'..'9': ;
      '-':
        if Index = LabelStart then
          Exit;
      '_':
        if Index = LabelStart then
          Exit;
      '.':
        begin
          if Index = LabelStart then
            Exit;
          LabelStart := Index + 1;
        end;
    else
      Exit;
    end;
  end;
  { The last label: [\da-z][\da-z-]*[\da-z], so no "_", at least two
    characters, not ending with "-". }
  if Length(Text) - LabelStart + 1 < 2 then
    Exit;
  for Index := LabelStart to Length(Text) do
    if Text[Index] = '_' then
      Exit;
  Result := Text[Length(Text)] <> '-';
end;

{ "||host^" with an ASCII hostname (uBO's reHnAnchoredHostnameAscii). }
function IsAnchoredHostname(const Pattern: string): Boolean;
var
  Index, LabelStart: Integer;
begin
  Result := False;
  if (Length(Pattern) < 4) or (Pattern[1] <> '|') or (Pattern[2] <> '|') or (Pattern[Length(Pattern)] <> '^') then
    Exit;
  LabelStart := 3;
  for Index := 3 to Length(Pattern) - 1 do
    case Pattern[Index] of
      'a'..'z', '0'..'9': ;
      '-', '_':
        if Index = LabelStart then
          { only the last label may start with these; checked below }
          ;
      '.':
        begin
          if (Index = LabelStart) or not (Pattern[LabelStart] in ['a'..'z', '0'..'9']) then
            Exit;
          LabelStart := Index + 1;
        end;
    else
      Exit;
    end;
  Result := (LabelStart <= Length(Pattern) - 1) and (Pattern[Length(Pattern) - 1] in ['a'..'z', '0'..'9']);
end;

function HasWhitespace(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if Text[Index] in [' ', #9, #10, #13, #11, #12] then
      Exit(True);
  Result := False;
end;

{ Cuts " # comment" from a line with whitespace. }
function WithoutInlineComment(const Line: string): string;
var
  Index: Integer;
begin
  Result := Line;
  for Index := 2 to Length(Line) do
    if (Line[Index] = '#') and (Line[Index - 1] in [' ', #9]) then
    begin
      Result := TrimRight(Copy(Line, 1, Index - 1));
      Exit;
    end;
end;

{ What follows a hosts file's address is a redirection, not a host to
  block (uBO's reHostsRedirect, searched anywhere). }
function IsHostsRedirect(const Text: string): Boolean;

  function FoundAt(const Word: string): Boolean;
  var
    Start, After: Integer;
  begin
    Start := Pos(Word, Text);
    while Start > 0 do
    begin
      After := Start + Length(Word);
      if (After > Length(Text)) or not (Text[After] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '.', '-']) then
        Exit(True);
      Start := Pos(Word, Text, Start + 1);
    end;
    Result := False;
  end;

var
  Start: Integer;
begin
  if FoundAt('0.0.0.0') or FoundAt('broadcasthost') or FoundAt('localhost.localdomain') or
     FoundAt('localhost') or FoundAt('local') then
    Exit(True);
  Start := Pos('ip6-', Text);
  Result := (Start > 0) and (Start + 4 <= Length(Text)) and
    (Text[Start + 4] in ['a'..'z', 'A'..'Z', '0'..'9', '_']);
end;

{ "^[\w%.:\[\]-]+\s+": the address of a hosts file line; its length with
  the spaces, or 0. }
function HostsAddressLength(const Text: string): Integer;
var
  Index: Integer;
begin
  Index := 1;
  while (Index <= Length(Text)) and (Text[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '%', '.', ':', '[', ']', '-']) do
    Inc(Index);
  if (Index = 1) or (Index > Length(Text)) or not (Text[Index] in [' ', #9]) then
    Exit(0);
  while (Index <= Length(Text)) and (Text[Index] in [' ', #9]) do
    Inc(Index);
  Result := Index - 1;
end;

function PercentEncodeNonAscii(const Text: string): string;
const
  Digits = '0123456789abcdef';
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    if Ord(Text[Index]) >= $80 then
      Result := Result + '%' + Digits[Ord(Text[Index]) shr 4 + 1] + Digits[Ord(Text[Index]) and 15 + 1]
    else
      Result := Result + Text[Index];
end;

function HasNonAscii(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if Ord(Text[Index]) >= $80 then
      Exit(True);
  Result := False;
end;

function IsTokenCharAt(const Text: string; Index: Integer): Boolean; inline;
begin
  Result := (Index >= 1) and (Index <= Length(Text)) and IsTokenChar(Text[Index]);
end;

function ParsePattern(var Filter: TNetworkFilter; Pattern: string; LineHasWhitespace: Boolean): TFilterParseResult;
var
  HasWildcard: Boolean;
  Index, Stars, Skip: Integer;
begin
  Result := ParsedFilter;
  if Pattern = '' then
  begin
    Filter.Pattern := '*';
    Filter.Flavor := PatternAny;
    Exit;
  end;
  HasWildcard := Pos('*', Pattern) > 0;
  if not HasWildcard and IsAnchoredHostname(Pattern) then
  begin
    Filter.Anchor := Filter.Anchor or AnchorHostname;
    Filter.Pattern := Copy(Pattern, 3, Length(Pattern) - 3);
    Filter.Flavor := PatternHostname;
    Exit;
  end;
  if LineHasWhitespace and not Filter.IsException and not Filter.HasOptions then
  begin
    Skip := HostsAddressLength(Pattern);
    if Skip > 0 then
    begin
      Pattern := LowerAscii(Copy(Pattern, Skip + 1, MaxInt));
      if IsHostsRedirect(Pattern) or not IsHostnameAscii(Pattern) then
        Exit(ParsedNothing);
      Filter.Anchor := Filter.Anchor or AnchorHostname;
      Filter.Pattern := Pattern;
      Filter.Flavor := PatternHostname;
      Exit;
    end;
  end;
  if (Length(Pattern) > 2) and (Pattern[1] = '/') and (Pattern[Length(Pattern)] = '/') then
  begin
    Filter.Pattern := Copy(Pattern, 2, Length(Pattern) - 2);
    Filter.Flavor := PatternRegex;
    if not IsUsableRegex(Filter.Pattern, not Filter.MatchCase) then
      Exit(ParsedInvalid);
    Exit;
  end;
  if Pattern[1] = '|' then
  begin
    if (Length(Pattern) >= 2) and (Pattern[2] = '|') then
    begin
      if IsTokenCharAt(Pattern, 3) then
        Filter.Anchor := Filter.Anchor or AnchorHostname;
      Delete(Pattern, 1, 2);
    end
    else
    begin
      if IsTokenCharAt(Pattern, 2) then
        Filter.Anchor := Filter.Anchor or AnchorLeft;
      Delete(Pattern, 1, 1);
    end;
  end;
  if (Pattern <> '') and (Pattern[Length(Pattern)] = '|') then
  begin
    if (Length(Pattern) < 2) or (Pattern[Length(Pattern) - 1] <> '*') then
      Filter.Anchor := Filter.Anchor or AnchorRight;
    Delete(Pattern, Length(Pattern), 1);
  end;
  { Pointless leading wildcards: "*" before a character that is no token
    character. }
  if HasWildcard and (Pattern <> '') and (Pattern[1] = '*') then
  begin
    Stars := 1;
    while (Stars < Length(Pattern)) and (Pattern[Stars + 1] = '*') do
      Inc(Stars);
    if (Stars < Length(Pattern)) and not IsTokenChar(Pattern[Stars + 1]) and (Ord(Pattern[Stars + 1]) < $80) then
      Delete(Pattern, 1, Stars);
  end;
  { Pointless trailing separators: "*^", "*^*" at the end. }
  Index := Length(Pattern);
  while (Index >= 1) and (Pattern[Index] = '*') do
    Dec(Index);
  if (Index >= 2) and (Pattern[Index] = '^') and (Pattern[Index - 1] = '*') then
    SetLength(Pattern, Index - 1);
  { Pointless trailing wildcards, after a non-token character or a token
    of seven characters or more. }
  if HasWildcard and (Pattern <> '') and (Pattern[Length(Pattern)] = '*') then
  begin
    Index := Length(Pattern);
    while (Index >= 1) and (Pattern[Index] = '*') do
      Dec(Index);
    Stars := Length(Pattern) - Index;
    Skip := 0;
    if Index >= 1 then
    begin
      if not IsTokenChar(Pattern[Index]) then
        Skip := Stars
      else
      begin
        Skip := Index;
        while (Skip >= 1) and IsTokenChar(Pattern[Skip]) do
          Dec(Skip);
        if Index - Skip >= 7 then
          Skip := Stars
        else
          Skip := 0;
      end;
    end;
    if Skip > 0 then
    begin
      if (Pattern[1] = '/') and (Index >= 1) and (Pattern[Index] = '/') then
        SetLength(Pattern, Index + 1)
      else
        SetLength(Pattern, Index);
    end;
  end;
  if HasWhitespace(Pattern) then
    Exit(ParsedInvalid);
  for Index := 1 to Length(Pattern) do
    if Ord(Pattern[Index]) < $20 then
      Exit(ParsedInvalid);
  Pattern := LowerAscii(Pattern);
  if HasNonAscii(Pattern) then
    Pattern := PercentEncodeNonAscii(Pattern);
  if (Pattern = '') or (Pattern = '*') then
  begin
    Filter.Pattern := '*';
    Filter.Flavor := PatternAny;
  end
  else
  begin
    Filter.Pattern := Pattern;
    if IsHostnameAscii(Pattern) then
      Filter.Flavor := PatternHostname
    else if (Pos('*', Pattern) > 0) or (Pos('^', Pattern) > 0) then
      Filter.Flavor := PatternGeneric
    else
      Filter.Flavor := PatternPlain;
  end;
end;

function ParseNetworkFilter(const Line: string; out Filter: TNetworkFilter): TFilterParseResult;
var
  Body, PatternText: string;
  Anchor: Integer;
  Options: TStringArray;
  LineHasWhitespace: Boolean;
begin
  Filter := Default(TNetworkFilter);
  Filter.Raw := Line;
  Body := Line;
  LineHasWhitespace := HasWhitespace(Body);
  if LineHasWhitespace then
    Body := WithoutInlineComment(Body);
  if (Length(Body) >= 2) and (Body[1] = '@') and (Body[2] = '@') then
  begin
    Filter.IsException := True;
    Delete(Body, 1, 2);
  end;
  Anchor := FindOptionsAnchor(Body);
  if Anchor < 0 then
    Exit(ParsedInvalid);
  Options := nil;
  if Anchor > 0 then
  begin
    PatternText := Copy(Body, 1, Anchor - 1);
    Options := SplitOptions(Copy(Body, Anchor + 1, MaxInt));
    Filter.HasOptions := True;
    Result := ApplyOptions(Filter, Options);
    if Result <> ParsedFilter then
      Exit;
  end
  else
    PatternText := Body;
  Result := ParsePattern(Filter, PatternText, LineHasWhitespace);
  if Result <> ParsedFilter then
    Exit;
  if (Filter.Flavor = PatternHostname) and not Filter.HasOptions then
    Filter.Anchor := Filter.Anchor or AnchorHostname;
  if Length(Filter.Pattern) > 1024 then
    Exit(ParsedUnsupported);
  if Filter.Important and Filter.IsException then
    Exit(ParsedInvalid);
end;

end.
