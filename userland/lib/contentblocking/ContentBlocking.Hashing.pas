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
  The hashes the compiled filters are found by.

  A token is a run of the characters 0-9, %, a-z (A-Z folded); its hash
  covers at most its first seven characters (uBO's djb2 variant), so a
  filter's token and a URL's token agree when their first seven
  characters do. A filter is only looked at for the URL tokens its own
  token hashes like, which is what makes the matcher fast and also why
  a filter's token must be a whole token of the URL (uBO's semantics).

  Hostnames and other keys use 64-bit FNV-1a over their bytes.
}
unit ContentBlocking.Hashing;

{$mode objfpc}
{$H+}
{$R-}{$Q-}

interface

const
  MaximumTokenLength = 7;
  { The special token hashes (above the 28 bits real tokens use). }
  DotTokenHash = $10000000;       { pure hostname filters }
  AnyTokenHash = $20000000;       { tried for every URL }
  AnyHttpsTokenHash = $30000000;  { every https: URL }
  AnyHttpTokenHash = $40000000;   { every http: URL }
  NoTokenHash = $50000000;        { patterns without a usable token }
  { Patterns without a token, found by the sites of their "$domain=". }
  SiteIndexedTokenHash = $60000000;
  EmptyTokenHash = $F0000000;

var
  { 1 + the place of a token character in '0123456789%a-z', else 0;
    upper case letters map like lower case ones. }
  TokenCharValues: array[Byte] of Byte;

function IsTokenChar(C: Char): Boolean; inline;
function TokenHash(const Token: string): LongWord;
function TokenHashOf(Text: PChar; Count: Integer): LongWord;
function HashBytes64(Text: PChar; Count: Integer): QWord;
function HashString64(const Text: string): QWord; inline;
{ A table key for Hash filed under Category: never 0. }
function CategoryKey(Category: LongWord; Hash: QWord): QWord;
function LowerAscii(const Text: string): string;
function HasUpperAscii(const Text: string): Boolean;

implementation

function IsTokenChar(C: Char): Boolean;
begin
  Result := TokenCharValues[Ord(C)] <> 0;
end;

function TokenHashOf(Text: PChar; Count: Integer): LongWord;
var
  Index: Integer;
  Hash: LongWord;
begin
  if Count <= 0 then
    Exit(EmptyTokenHash);
  Hash := TokenCharValues[Ord(Text[0])];
  Index := 1;
  while (Index < MaximumTokenLength) and (Index < Count) do
  begin
    Hash := ((Hash shl 5) + Hash) xor TokenCharValues[Ord(Text[Index])];
    Inc(Index);
  end;
  Result := Hash and $0FFFFFFF;
end;

function TokenHash(const Token: string): LongWord;
begin
  Result := TokenHashOf(PChar(Token), Length(Token));
end;

function HashBytes64(Text: PChar; Count: Integer): QWord;
var
  Index: Integer;
begin
  Result := QWord($CBF29CE484222325);
  for Index := 0 to Count - 1 do
  begin
    Result := Result xor Byte(Text[Index]);
    Result := Result * QWord($100000001B3);
  end;
end;

function HashString64(const Text: string): QWord;
begin
  Result := HashBytes64(PChar(Text), Length(Text));
end;

function CategoryKey(Category: LongWord; Hash: QWord): QWord;
begin
  Result := Hash xor (QWord(Category + 1) * QWord($9E3779B97F4A7C15));
  if Result = 0 then
    Result := 1;
end;

function LowerAscii(const Text: string): string;
var
  Index: Integer;
begin
  Result := Text;
  for Index := 1 to Length(Result) do
    if Result[Index] in ['A'..'Z'] then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
end;

function HasUpperAscii(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if Text[Index] in ['A'..'Z'] then
      Exit(True);
  Result := False;
end;

procedure FillTokenCharValues;
const
  TokenChars = '0123456789%abcdefghijklmnopqrstuvwxyz';
var
  Index: Integer;
begin
  FillChar(TokenCharValues, SizeOf(TokenCharValues), 0);
  for Index := 1 to Length(TokenChars) do
  begin
    TokenCharValues[Ord(TokenChars[Index])] := Index;
    if TokenChars[Index] in ['a'..'z'] then
      TokenCharValues[Ord(TokenChars[Index]) - 32] := Index;
  end;
end;

initialization
  FillTokenCharValues;
end.
