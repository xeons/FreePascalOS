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
  "/regex/" filters: JavaScript regular expressions, compiled and run
  by libjavascript's engine (so they mean what they mean in the lists'
  home browsers), checked when a list is compiled, and a token found in
  them where one is certain: a run of token characters the regex can
  only match whole (bounded by literal characters that are no token
  characters, "\b" or "$"). A regex without one is tried for every URL.
}
unit ContentBlocking.RegexFilters;

{$mode objfpc}
{$H+}

interface

uses
  Js.RegExpCompiler,
  Js.RegExpMatcher;

type
  TStringArrayOfRegex = array of string;

  { One compiled regex and a matcher for it (one thread at a time). }
  TCompiledRegex = class
  private
    FProgram: TRxProgram;
    FMatcher: TRxMatcher;
  public
    { nil when Source does not compile. }
    class function Compile(const Source: string; IgnoreCase: Boolean): TCompiledRegex;
    destructor Destroy; override;
    function Test(const Text: string): Boolean;
    function TestRange(Text: PAnsiChar; Count: Integer): Boolean;
    { The first match from StartAt (1-based) on: its groups (0 the whole
      match; '' for one that did not take part), where it starts and how
      long it is. The text is taken byte by byte (URLs are ASCII). }
    function Exec(const Text: string; StartAt: Integer; out Groups: TStringArrayOfRegex; out MatchStart,
      MatchLength: Integer): Boolean;
    { Text with the first match (every match when Global) replaced by
      Replacement, where $1..$9 and $& are the groups and the match, and
      $$ a dollar (String.prototype.replace's patterns). }
    function Replace(const Text, Replacement: string; Global: Boolean): string;
  end;

function IsUsableRegex(const Source: string; IgnoreCase: Boolean): Boolean;
{ The best token of a regex filter, lower case; False when there is none
  to be sure of. }
function TokenFromRegex(const Source: string; out Token: string): Boolean;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing,
  ContentBlocking.TokenChoice;

function IsUsableRegex(const Source: string; IgnoreCase: Boolean): Boolean;
begin
  try
    ValidateRegExp(UnicodeString(Source), IgnoreCase, False);
    Result := True;
  except
    on Exception do
      Result := False;
  end;
end;

class function TCompiledRegex.Compile(const Source: string; IgnoreCase: Boolean): TCompiledRegex;
var
  Compiled: TRxProgram;
begin
  Result := nil;
  try
    Compiled := CompileRegExp(UTF8Decode(Source), IgnoreCase, False, False, False);
  except
    on Exception do
      Exit;
  end;
  Result := TCompiledRegex.Create;
  Result.FProgram := Compiled;
  Result.FMatcher := TRxMatcher.Create(Compiled, nil);
end;

destructor TCompiledRegex.Destroy;
begin
  FMatcher.Free;
  if FProgram <> nil then
    FProgram.Release;
  inherited Destroy;
end;

function TCompiledRegex.TestRange(Text: PAnsiChar; Count: Integer): Boolean;
begin
  Result := FMatcher.SearchLatin1(Text, Count, 0) = roMatch;
end;

function TCompiledRegex.Exec(const Text: string; StartAt: Integer; out Groups: TStringArrayOfRegex; out MatchStart,
  MatchLength: Integer): Boolean;
var
  Index, Count: Integer;
begin
  Groups := nil;
  MatchStart := 0;
  MatchLength := 0;
  Result := (StartAt >= 1) and (StartAt <= Length(Text) + 1) and
    (FMatcher.SearchLatin1(PAnsiChar(Text), Length(Text), StartAt - 1) = roMatch);
  if not Result then
    Exit;
  Count := Length(FMatcher.Captures) div 2;
  SetLength(Groups, Count);
  for Index := 0 to Count - 1 do
    if (FMatcher.Captures[Index * 2] >= 0) and (FMatcher.Captures[Index * 2 + 1] >= 0) then
      Groups[Index] := Copy(Text, FMatcher.Captures[Index * 2] + 1,
        FMatcher.Captures[Index * 2 + 1] - FMatcher.Captures[Index * 2]);
  MatchStart := FMatcher.Captures[0] + 1;
  MatchLength := FMatcher.Captures[1] - FMatcher.Captures[0];
end;

function TCompiledRegex.Replace(const Text, Replacement: string; Global: Boolean): string;
var
  Position, MatchStart, MatchLength, Index, Group: Integer;
  Groups: TStringArrayOfRegex;
  Piece: string;
begin
  Result := '';
  Position := 1;
  while Exec(Text, Position, Groups, MatchStart, MatchLength) do
  begin
    Result := Result + Copy(Text, Position, MatchStart - Position);
    Piece := '';
    Index := 1;
    while Index <= Length(Replacement) do
    begin
      if (Replacement[Index] = '$') and (Index < Length(Replacement)) then
      begin
        if Replacement[Index + 1] = '$' then
        begin
          Piece := Piece + '$';
          Inc(Index, 2);
          Continue;
        end;
        if Replacement[Index + 1] = '&' then
        begin
          Piece := Piece + Groups[0];
          Inc(Index, 2);
          Continue;
        end;
        if Replacement[Index + 1] in ['1'..'9'] then
        begin
          Group := Ord(Replacement[Index + 1]) - Ord('0');
          if Group < Length(Groups) then
          begin
            Piece := Piece + Groups[Group];
            Inc(Index, 2);
            Continue;
          end;
        end;
      end;
      Piece := Piece + Replacement[Index];
      Inc(Index);
    end;
    Result := Result + Piece;
    Position := MatchStart + MatchLength;
    if MatchLength = 0 then
    begin
      if Position <= Length(Text) then
        Result := Result + Text[Position];
      Inc(Position);
    end;
    if not Global or (Position > Length(Text) + 1) then
      Break;
  end;
  if Position <= Length(Text) then
    Result := Result + Copy(Text, Position, MaxInt);
end;

function TCompiledRegex.Test(const Text: string): Boolean;
begin
  Result := TestRange(PAnsiChar(Text), Length(Text));
end;

const
  Unknown = #1;
  Boundary = #0;

{ The regex reduced to its literal characters, #1 where a character is
  not known and #0 where a token surely ends; '' when there is an
  alternation at the top (no character is certain). }
{ The group from Open to Close ends with a character that is surely no
  token character in each of its alternatives ("(.+?\.)", "(a-|b/)"). }
function GroupEndsWithNonToken(const Source: string; Open, Close: Integer): Boolean;
var
  Index, Depth: Integer;

  function EndsBefore(Position: Integer): Boolean;
  begin
    { A literal at Position - 1, maybe escaped, not quantified. }
    if Position - 1 <= Open then
      Exit(False);
    if (Position - 2 > Open) and (Source[Position - 2] = '\') then
      Exit(not IsTokenChar(Source[Position - 1]) and not (Source[Position - 1] in ['b', 'B', 'd', 'D', 'w', 'W',
        's', 'S']));
    Result := not IsTokenChar(Source[Position - 1]) and
      not (Source[Position - 1] in ['.', ')', ']', '}', '*', '+', '?', '^', '$', '|', '(', '\']);
  end;

begin
  Depth := 0;
  Index := Open + 1;
  while Index < Close do
  begin
    case Source[Index] of
      '\': Inc(Index);
      '(': Inc(Depth);
      ')': Dec(Depth);
      '[':
        begin
          Inc(Index);
          while (Index < Close) and (Source[Index] <> ']') do
          begin
            if Source[Index] = '\' then
              Inc(Index);
            Inc(Index);
          end;
        end;
      '|':
        if (Depth = 0) and not EndsBefore(Index) then
          Exit(False);
    end;
    Inc(Index);
  end;
  Result := EndsBefore(Close);
end;

function TokenizableText(const Source: string): string;
var
  Index, Depth, Open: Integer;
  Before: Char;
  C: Char;

  procedure ReplaceLast;
  begin
    if Result <> '' then
      Result[Length(Result)] := Unknown;
  end;

begin
  Result := '';
  Index := 1;
  while Index <= Length(Source) do
  begin
    C := Source[Index];
    case C of
      '\':
        begin
          Inc(Index);
          if Index > Length(Source) then
            Break;
          C := Source[Index];
          case C of
            'b': Result := Result + Boundary;
            'B': ;
            'd', 'D', 'w', 'W', 's', 'S', 'c', 'p', 'P', 'k', '0'..'9', 'f', 'n', 'r', 't', 'v':
              Result := Result + Unknown;
            'x':
              begin
                Result := Result + Unknown;
                Inc(Index, 2);
              end;
            'u':
              begin
                Result := Result + Unknown;
                Inc(Index, 4);
              end;
          else
            Result := Result + C;
          end;
        end;
      '.': Result := Result + Unknown;
      '[':
        begin
          Inc(Index);
          while (Index <= Length(Source)) and (Source[Index] <> ']') do
          begin
            if Source[Index] = '\' then
              Inc(Index);
            Inc(Index);
          end;
          Result := Result + Unknown;
        end;
      '(':
        begin
          Open := Index;
          Depth := 1;
          Inc(Index);
          while (Index <= Length(Source)) and (Depth > 0) do
          begin
            case Source[Index] of
              '\': Inc(Index);
              '(': Inc(Depth);
              ')': Dec(Depth);
              '[':
                begin
                  Inc(Index);
                  while (Index <= Length(Source)) and (Source[Index] <> ']') do
                  begin
                    if Source[Index] = '\' then
                      Inc(Index);
                    Inc(Index);
                  end;
                end;
            end;
            Inc(Index);
          end;
          Dec(Index);
          if (Index <= Length(Source)) and GroupEndsWithNonToken(Source, Open, Index) then
          begin
            { What follows comes after a non-token character, or after
              what came before the group when it may be left out. }
            if Result = '' then
              Before := Unknown
            else
              Before := Result[Length(Result)];
            if (Index < Length(Source)) and (Source[Index + 1] in ['?', '*', '{']) then
            begin
              Inc(Index);
              if Source[Index] = '{' then
                while (Index < Length(Source)) and (Source[Index] <> '}') do
                  Inc(Index);
              if (Index < Length(Source)) and (Source[Index + 1] = '?') then
                Inc(Index);
              if (Before = Unknown) or IsTokenChar(Before) then
                Result := Result + Unknown
              else
                Result := Result + Boundary;
            end
            else
            begin
              if (Index < Length(Source)) and (Source[Index + 1] = '+') then
              begin
                Inc(Index);
                if (Index < Length(Source)) and (Source[Index + 1] = '?') then
                  Inc(Index);
              end;
              Result := Result + Boundary;
            end;
          end
          else
            Result := Result + Unknown;
        end;
      '|': Exit('');
      '*', '+', '?':
        begin
          if (C = '?') and (Index > 1) and (Source[Index - 1] in ['*', '+', '?', '}']) then
          else
            ReplaceLast;
        end;
      '{':
        begin
          while (Index <= Length(Source)) and (Source[Index] <> '}') do
            Inc(Index);
          ReplaceLast;
        end;
      '^': ;
      '$': Result := Result + Boundary;
    else
      Result := Result + C;
    end;
    Inc(Index);
  end;
end;

function TokenFromRegex(const Source: string; out Token: string): Boolean;
var
  Text, Candidate: string;
  Index, Start, BestBadness, Badness: Integer;
begin
  Token := '';
  Result := False;
  Text := LowerAscii(TokenizableText(Source));
  BestBadness := MaxInt;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if not IsTokenChar(Text[Index]) then
    begin
      Inc(Index);
      Continue;
    end;
    Start := Index;
    while (Index <= Length(Text)) and IsTokenChar(Text[Index]) do
      Inc(Index);
    { Certain only after a character that is surely no token character,
      and before one (or after seven characters). }
    if (Start = 1) or (Text[Start - 1] = Unknown) then
      Continue;
    if (Index - Start < MaximumTokenLength) and ((Index > Length(Text)) or (Text[Index] = Unknown)) then
      Continue;
    Candidate := Copy(Text, Start, Index - Start);
    Badness := TokenBadness(Candidate);
    if Badness < BestBadness then
    begin
      Token := Candidate;
      BestBadness := Badness;
      Result := True;
      if Badness = 0 then
        Break;
    end;
  end;
end;

end.
