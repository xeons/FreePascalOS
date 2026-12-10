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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock,
  src/js/trusted-sites.js), Copyright (C) 2014-present Raymond Hill,
  under the GNU General Public License version 3.
}

{
  Trusted sites (uBO's trusted site directives): pages the content
  blocker leaves alone. One directive a line:

    example.com              the site and its subdomains
    example.com/path/page    that URL exactly
    example.com/shop/*       URLs with a match ("*": any run)
    /regex/                  URLs the regular expression matches
    # comment                kept, not applied (bad directives become one)

  Directives are kept in buckets by the hostname they name ("//" for
  regular expressions, "#" for comments); a URL is looked up under its
  hostname and each broader name, then "//".
}
unit ContentBlocking.TrustedSites;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

type
  TTrustedSites = class
  private
    { Directives in their buckets: the bucket's key, a tab, the
      directive (a list kept sorted by key, so a bucket is a run). }
    FKeys: TStringList;
    FDirectives: TStringList;
    procedure AddDirective(const Key, Directive: string);
    function MatchBucket(const Key, Url, Hostname: string): Integer;
    function FindMatch(const Url, Hostname: string; out Index: Integer): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Other: TTrustedSites);
    { Adds one line (a bad directive becomes a comment). }
    procedure AddLine(const Line: string);
    procedure SetText(const Text: string);
    { The directives, sorted. }
    function ToLines: TStringArray;
    function ToText: string;
    { The page at Url is trusted. }
    function IsTrusted(const Url: string): Boolean;
    { Trusts the page (PageOnly: just its URL, else its hostname) or
      stops trusting it: every directive that matches goes (handcrafted
      ones are kept as comments). Returns the change in directives. }
    function Toggle(const Url: string; PageOnly, Trust: Boolean): Integer;
  end;

const
  { uBO's defaults leave its own pages alone; the browser filters only
    what goes over the network, so none is needed. }
  DefaultTrustedSites = '';

{ "*" in Pattern matches any run of characters; Text contains a match. }
function WildcardFound(const Pattern, Text: string): Boolean;

implementation

uses
  ContentBlocking.Hostnames,
  ContentBlocking.RegexFilters;

const
  CommentKey = '#';
  RegexKey = '//';

function WildcardFoundAt(const Pattern: string; PatternIndex: Integer; const Text: string;
  TextIndex: Integer): Boolean;
var
  Next: Integer;
begin
  while PatternIndex <= Length(Pattern) do
  begin
    if Pattern[PatternIndex] = '*' then
    begin
      { A star at the end matches the rest; else try every place. }
      if PatternIndex = Length(Pattern) then
        Exit(True);
      for Next := TextIndex to Length(Text) + 1 do
        if WildcardFoundAt(Pattern, PatternIndex + 1, Text, Next) then
          Exit(True);
      Exit(False);
    end;
    if (TextIndex > Length(Text)) or (Text[TextIndex] <> Pattern[PatternIndex]) then
      Exit(False);
    Inc(PatternIndex);
    Inc(TextIndex);
  end;
  { Unanchored at the end, as uBO's regex test is. }
  Result := True;
end;

function WildcardFound(const Pattern, Text: string): Boolean;
var
  Start: Integer;
begin
  for Start := 1 to Length(Text) + 1 do
    if WildcardFoundAt(Pattern, 1, Text, Start) then
      Exit(True);
  Result := False;
end;

function IsBadHostname(const Hostname: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Hostname) do
    if not (Hostname[Index] in ['a'..'z', '0'..'9', '.', '-', '_', '[', ']', ':']) then
      Exit(True);
  Result := False;
end;

{ uBO's reWhitelistHostnameExtractor:
  ([a-z0-9.\-_[\]]+)(?::[\d*]+)?\/(?:[^\x00-\x20/]|$)[^\x00-\x20]*$ -
  the hostname before the first "/" that is followed by a path. }
function HostnameOfDirective(const Directive: string; out Hostname: string): Boolean;
var
  Index, Start, Slash, Finish: Integer;
begin
  Result := False;
  Hostname := '';
  for Index := 1 to Length(Directive) do
    if Directive[Index] <= ' ' then
      Exit;
  { The match ends at the end; try each "/" as the one after the host. }
  Slash := Pos('/', Directive);
  while Slash > 0 do
  begin
    if (Slash = Length(Directive)) or (Directive[Slash + 1] <> '/') then
    begin
      Finish := Slash - 1;
      { An optional port. }
      Index := Finish;
      while (Index > 0) and (Directive[Index] in ['0'..'9', '*']) do
        Dec(Index);
      if (Index > 0) and (Index < Finish) and (Directive[Index] = ':') then
        Finish := Index - 1;
      Start := Finish;
      while (Start > 0) and (Directive[Start] in ['a'..'z', '0'..'9', '.', '-', '_', '[', ']']) do
        Dec(Start);
      if Start < Finish then
      begin
        Hostname := Copy(Directive, Start + 1, Finish - Start);
        Exit(True);
      end;
    end;
    Slash := Pos('/', Directive, Slash + 1);
  end;
end;

function IsHandcrafted(const Directive: string): Boolean;
begin
  Result := ((Length(Directive) > 1) and (Directive[1] = '/') and (Directive[Length(Directive)] = '/')) or
    ((Pos('/', Directive) > 0) and (Pos('*', Directive) > 0));
end;

function DirectiveMatches(const Directive, Url, Hostname: string): Boolean;
var
  Regex: TCompiledRegex;
begin
  if Pos('/', Directive) = 0 then
  begin
    if (Length(Hostname) < Length(Directive)) or
       (Copy(Hostname, Length(Hostname) - Length(Directive) + 1, Length(Directive)) <> Directive) then
      Exit(False);
    if Length(Hostname) = Length(Directive) then
      Exit(True);
    Exit(Hostname[Length(Hostname) - Length(Directive)] = '.');
  end;
  if Directive[1] = '/' then
  begin
    Regex := TCompiledRegex.Compile(Copy(Directive, 2, Length(Directive) - 2), False);
    if Regex = nil then
      Exit(False);
    try
      Exit(Regex.Test(Url));
    finally
      Regex.Free;
    end;
  end;
  if Pos('*', Directive) = 0 then
    Exit(Url = Directive);
  Result := WildcardFound(Directive, Url);
end;

constructor TTrustedSites.Create;
begin
  inherited Create;
  FKeys := TStringList.Create;
  FDirectives := TStringList.Create;
end;

destructor TTrustedSites.Destroy;
begin
  FKeys.Free;
  FDirectives.Free;
  inherited Destroy;
end;

procedure TTrustedSites.Clear;
begin
  FKeys.Clear;
  FDirectives.Clear;
end;

procedure TTrustedSites.Assign(Other: TTrustedSites);
begin
  FKeys.Assign(Other.FKeys);
  FDirectives.Assign(Other.FDirectives);
end;

procedure TTrustedSites.AddDirective(const Key, Directive: string);
var
  Index: Integer;
begin
  for Index := 0 to FKeys.Count - 1 do
    if (FKeys[Index] = Key) and (FDirectives[Index] = Directive) then
      Exit;
  FKeys.Add(Key);
  FDirectives.Add(Directive);
end;

procedure TTrustedSites.AddLine(const Line: string);
var
  Text, Hostname: string;
  Valid: Boolean;
begin
  Text := Trim(Line);
  if Text = '' then
    Exit;
  if Text[1] = '#' then
  begin
    AddDirective(CommentKey, Text);
    Exit;
  end;
  if Pos('/', Text) = 0 then
  begin
    if IsBadHostname(Text) then
      AddDirective(CommentKey, '# ' + Text)
    else
      AddDirective(Text, Text);
    Exit;
  end;
  if (Length(Text) > 2) and (Text[1] = '/') and (Text[Length(Text)] = '/') then
  begin
    Valid := IsUsableRegex(Copy(Text, 2, Length(Text) - 2), False);
    if Valid then
      AddDirective(RegexKey, Text)
    else
      AddDirective(CommentKey, '# ' + Text);
    Exit;
  end;
  if HostnameOfDirective(Text, Hostname) then
    AddDirective(Hostname, Text)
  else
    AddDirective(CommentKey, '# ' + Text);
end;

procedure TTrustedSites.SetText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
begin
  Clear;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      AddLine(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

function TTrustedSites.ToLines: TStringArray;
var
  Sorted: TStringList;
  Index: Integer;
begin
  Sorted := TStringList.Create;
  try
    Sorted.Assign(FDirectives);
    Sorted.Sort;
    Result := nil;
    SetLength(Result, Sorted.Count);
    for Index := 0 to Sorted.Count - 1 do
      Result[Index] := Sorted[Index];
  finally
    Sorted.Free;
  end;
end;

function TTrustedSites.ToText: string;
var
  Lines: TStringArray;
  Index: Integer;
begin
  Result := '';
  Lines := ToLines;
  for Index := 0 to High(Lines) do
  begin
    if Index > 0 then
      Result := Result + #10;
    Result := Result + Lines[Index];
  end;
end;

function TTrustedSites.MatchBucket(const Key, Url, Hostname: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to FKeys.Count - 1 do
    if (FKeys[Index] = Key) and DirectiveMatches(FDirectives[Index], Url, Hostname) then
      Exit(Index);
  Result := -1;
end;

function TTrustedSites.FindMatch(const Url, Hostname: string; out Index: Integer): Boolean;
var
  Position: Integer;
begin
  Index := -1;
  if FKeys.Count = 0 then
    Exit(False);
  Position := 1;
  while Position <= Length(Hostname) do
  begin
    Index := MatchBucket(Copy(Hostname, Position, Length(Hostname)), Url, Hostname);
    if Index >= 0 then
      Exit(True);
    Position := Pos('.', Hostname, Position);
    if Position = 0 then
      Break;
    Inc(Position);
  end;
  Index := MatchBucket(RegexKey, Url, Hostname);
  Result := Index >= 0;
end;

function TTrustedSites.IsTrusted(const Url: string): Boolean;
var
  Index: Integer;
begin
  Result := FindMatch(Url, HostnameFromUrl(Url), Index);
end;

function TTrustedSites.Toggle(const Url: string; PageOnly, Trust: Boolean): Integer;
var
  Target, Hostname, Directive, Part: string;
  Hash, Index, Position: Integer;
begin
  Result := 0;
  if IsTrusted(Url) = Trust then
    Exit;
  Hash := Pos('#', Url);
  if Hash > 0 then
    Target := Copy(Url, 1, Hash - 1)
  else
    Target := Url;
  Hostname := HostnameFromUrl(Target);
  if Trust then
  begin
    if PageOnly then
      AddDirective(Hostname, Target)
    else
      AddDirective(Hostname, Hostname);
    Exit(1);
  end;
  { Every directive that trusts the page goes, under the hostname and
    each broader name. }
  Position := 1;
  repeat
    Part := Copy(Hostname, Position, Length(Hostname));
    while FindMatch(Target, Part, Index) do
    begin
      Directive := FDirectives[Index];
      FKeys.Delete(Index);
      FDirectives.Delete(Index);
      if IsHandcrafted(Directive) then
        AddDirective(CommentKey, '# ' + Directive);
      Dec(Result);
    end;
    Position := Pos('.', Hostname, Position);
    if Position > 0 then
      Inc(Position);
  until Position = 0;
end;

end.
