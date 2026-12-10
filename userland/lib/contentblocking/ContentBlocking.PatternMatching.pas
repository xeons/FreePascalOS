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
  Patterns against a URL. A generic pattern means what uBO's regex for
  it means: "*" any run of characters, "^" one separator (anything but
  a letter, a digit or "%.-_") or the end of the URL, "||" the start of
  the hostname or a place after a dot in the authority, "|" the start
  or the end. It is matched here directly, without building a regex.
}
unit ContentBlocking.PatternMatching;

{$mode objfpc}
{$H+}
{$R-}{$Q-}

interface

function IsSeparatorChar(C: Char): Boolean; inline;
{ Pattern (Count characters, "*" and "^" special) against Url from
  Start: True when it matches there (to the end when MustEnd). }
function GlobMatchesAt(Url: PChar; UrlCount, Start: Integer; Pattern: PChar; PatternCount: Integer;
  MustEnd: Boolean): Boolean;
{ A generic pattern with its anchors (AnchorHostname, AnchorLeft and
  AnchorRight bits of ContentBlocking.NetworkFilters) anywhere it may
  start. }
function GenericPatternMatches(Url: PChar; UrlCount: Integer; Pattern: PChar; PatternCount: Integer;
  Anchor: Byte): Boolean;

implementation

uses
  ContentBlocking.NetworkFilters;

function IsSeparatorChar(C: Char): Boolean;
begin
  Result := not (C in ['0'..'9', 'a'..'z', 'A'..'Z', '%', '.', '-', '_']);
end;

function GlobMatchesAt(Url: PChar; UrlCount, Start: Integer; Pattern: PChar; PatternCount: Integer;
  MustEnd: Boolean): Boolean;
var
  UrlIndex, PatternIndex, StarPattern, StarUrl: Integer;
  P: Char;
begin
  UrlIndex := Start;
  PatternIndex := 0;
  StarPattern := -1;
  StarUrl := 0;
  while True do
  begin
    if PatternIndex = PatternCount then
    begin
      if not MustEnd or (UrlIndex = UrlCount) then
        Exit(True);
    end
    else
    begin
      P := Pattern[PatternIndex];
      if P = '*' then
      begin
        while (PatternIndex < PatternCount) and (Pattern[PatternIndex] = '*') do
          Inc(PatternIndex);
        if (PatternIndex = PatternCount) then
          Exit(True);
        StarPattern := PatternIndex;
        StarUrl := UrlIndex;
        Continue;
      end;
      if P = '^' then
      begin
        if UrlIndex = UrlCount then
        begin
          { the end of the URL: "^" matches nothing }
          Inc(PatternIndex);
          Continue;
        end;
        if IsSeparatorChar(Url[UrlIndex]) then
        begin
          Inc(PatternIndex);
          Inc(UrlIndex);
          Continue;
        end;
      end
      else if (UrlIndex < UrlCount) and (Url[UrlIndex] = P) then
      begin
        Inc(PatternIndex);
        Inc(UrlIndex);
        Continue;
      end;
    end;
    { A mismatch: the last "*" takes one character more. }
    if (StarPattern < 0) or (StarUrl >= UrlCount) then
      Exit(False);
    Inc(StarUrl);
    UrlIndex := StarUrl;
    PatternIndex := StarPattern;
  end;
end;

function GenericPatternMatches(Url: PChar; UrlCount: Integer; Pattern: PChar; PatternCount: Integer;
  Anchor: Byte): Boolean;
var
  Index, Authority, AuthorityEnd: Integer;
  MustEnd: Boolean;
begin
  MustEnd := (Anchor and AnchorRight) <> 0;
  { Dangling "*" mean nothing. }
  while (PatternCount > 0) and (Pattern[0] = '*') do
  begin
    Inc(Pattern);
    Dec(PatternCount);
  end;
  while (PatternCount > 0) and (Pattern[PatternCount - 1] = '*') do
    Dec(PatternCount);
  if (Anchor and AnchorHostname) <> 0 then
  begin
    { "^[^:]+://(?:[^/]+\.)?" }
    Index := 0;
    while (Index < UrlCount) and (Url[Index] <> ':') do
      Inc(Index);
    if (Index = 0) or (Index + 2 >= UrlCount) or (Url[Index + 1] <> '/') or (Url[Index + 2] <> '/') then
      Exit(False);
    Authority := Index + 3;
    AuthorityEnd := Authority;
    while (AuthorityEnd < UrlCount) and (Url[AuthorityEnd] <> '/') do
      Inc(AuthorityEnd);
    if GlobMatchesAt(Url, UrlCount, Authority, Pattern, PatternCount, MustEnd) then
      Exit(True);
    for Index := Authority + 1 to AuthorityEnd do
      if ((PatternCount > 0) and (Pattern[0] = '.')) or (Url[Index - 1] = '.') then
        if GlobMatchesAt(Url, UrlCount, Index, Pattern, PatternCount, MustEnd) then
          Exit(True);
    Exit(False);
  end;
  if (Anchor and AnchorLeft) <> 0 then
    Exit(GlobMatchesAt(Url, UrlCount, 0, Pattern, PatternCount, MustEnd));
  for Index := 0 to UrlCount do
    if GlobMatchesAt(Url, UrlCount, Index, Pattern, PatternCount, MustEnd) then
      Exit(True);
  Result := False;
end;

end.
