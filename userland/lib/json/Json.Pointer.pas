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
  JSON Pointer (RFC 6901): '/a/b/0' names a value inside a document, one
  reference token per level, '~1' standing for '/' and '~0' for '~'.
  The URI fragment form ('#/a%20b') is taken too, percent-decoded.
}
unit Json.Pointer;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Json.Errors,
  Json.Values;

type
  TJsonPointerTokens = array of string;

{ The reference tokens of Pointer, unescaped ('' gives none: the whole
  document); EJsonPointerError when it is malformed. }
function ParseJsonPointer(const Pointer: string): TJsonPointerTokens;
{ Tokens joined into a pointer, escaped. }
function FormatJsonPointer(const Tokens: array of string): string;
function EscapeJsonPointerToken(const Token: string): string;
{ An array index token: '0' or digits without a leading zero, in range;
  '-' (past the end) is not one. }
function TryJsonArrayIndex(const Token: string; out Index: Integer): Boolean;
{ The value Pointer names in Root, or nil when there is none;
  EJsonPointerError when Pointer is malformed. }
function ResolveJsonPointer(Root: TJsonValue; const Pointer: string): TJsonValue;
function ResolveJsonPointerTokens(Root: TJsonValue; const Tokens: TJsonPointerTokens; Count: Integer): TJsonValue;

implementation

function HexDigitValue(Character: Char): Integer;
begin
  case Character of
    '0'..'9': Result := Ord(Character) - Ord('0');
    'a'..'f': Result := Ord(Character) - Ord('a') + 10;
    'A'..'F': Result := Ord(Character) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

{ The fragment form's %XX escapes decoded. }
function PercentDecoded(const Text: string): string;
var
  Position, High, Low: Integer;
begin
  Result := '';
  Position := 1;
  while Position <= Length(Text) do
  begin
    if Text[Position] = '%' then
    begin
      if Position + 2 > Length(Text) then
        raise EJsonPointerError.Create('a % escape needs two hexadecimal digits');
      High := HexDigitValue(Text[Position + 1]);
      Low := HexDigitValue(Text[Position + 2]);
      if (High < 0) or (Low < 0) then
        raise EJsonPointerError.Create('a % escape needs two hexadecimal digits');
      Result := Result + Chr(High * 16 + Low);
      Inc(Position, 3);
    end
    else
    begin
      Result := Result + Text[Position];
      Inc(Position);
    end;
  end;
end;

function UnescapeToken(const Token: string): string;
var
  Position: Integer;
begin
  Result := '';
  Position := 1;
  while Position <= Length(Token) do
  begin
    if Token[Position] = '~' then
    begin
      if Position = Length(Token) then
        raise EJsonPointerError.Create('''~'' must be followed by 0 or 1');
      case Token[Position + 1] of
        '0': Result := Result + '~';
        '1': Result := Result + '/';
      else
        raise EJsonPointerError.Create('''~'' must be followed by 0 or 1');
      end;
      Inc(Position, 2);
    end
    else
    begin
      Result := Result + Token[Position];
      Inc(Position);
    end;
  end;
end;

function ParseJsonPointer(const Pointer: string): TJsonPointerTokens;
var
  Text: string;
  Position, Start, Count: Integer;
begin
  Result := nil;
  Text := Pointer;
  if (Text <> '') and (Text[1] = '#') then
    Text := PercentDecoded(Copy(Text, 2, MaxInt));
  if Text = '' then
    Exit;
  if Text[1] <> '/' then
    raise EJsonPointerError.CreateFmt('"%s" is not a JSON Pointer: it must start with ''/''', [Pointer]);
  Count := 0;
  Start := 2;
  for Position := 2 to Length(Text) + 1 do
    if (Position > Length(Text)) or (Text[Position] = '/') then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := UnescapeToken(Copy(Text, Start, Position - Start));
      Inc(Count);
      Start := Position + 1;
    end;
end;

function EscapeJsonPointerToken(const Token: string): string;
begin
  Result := StringReplace(StringReplace(Token, '~', '~0', [rfReplaceAll]), '/', '~1', [rfReplaceAll]);
end;

function FormatJsonPointer(const Tokens: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Tokens) do
    Result := Result + '/' + EscapeJsonPointerToken(Tokens[Index]);
end;

function TryJsonArrayIndex(const Token: string; out Index: Integer): Boolean;
var
  Position: Integer;
  Value: Int64;
begin
  Index := -1;
  Result := False;
  if (Token = '') or (Length(Token) > 10) then
    Exit;
  if (Token[1] = '0') and (Length(Token) > 1) then
    Exit;
  Value := 0;
  for Position := 1 to Length(Token) do
  begin
    if not (Token[Position] in ['0'..'9']) then
      Exit;
    Value := Value * 10 + (Ord(Token[Position]) - Ord('0'));
  end;
  if Value > High(Integer) then
    Exit;
  Index := Value;
  Result := True;
end;

function ResolveJsonPointerTokens(Root: TJsonValue; const Tokens: TJsonPointerTokens; Count: Integer): TJsonValue;
var
  Level, Index: Integer;
begin
  Result := Root;
  for Level := 0 to Count - 1 do
  begin
    if Result = nil then
      Exit;
    case Result.Kind of
      jvkObject:
        Result := TJsonObject(Result).Values[Tokens[Level]];
      jvkArray:
        if TryJsonArrayIndex(Tokens[Level], Index) and (Index < TJsonArray(Result).Count) then
          Result := TJsonArray(Result)[Index]
        else
          Result := nil;
    else
      Result := nil;
    end;
  end;
end;

function ResolveJsonPointer(Root: TJsonValue; const Pointer: string): TJsonValue;
var
  Tokens: TJsonPointerTokens;
begin
  Tokens := ParseJsonPointer(Pointer);
  Result := ResolveJsonPointerTokens(Root, Tokens, Length(Tokens));
end;

end.
